import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
import NIOPosix
import NIOSSH
import RivetCore
#if canImport(Network)
import NIOTransportServices
#endif

/// Real interactive SSH PTY transport powered by `NIOSSH` and `NIOTransportServices`
/// (with `NIOPosix` `ClientBootstrap` fallback), supporting Ed25519 + Keychain password auth,
/// TOFU SHA-256 host-key pinning, PTY resize, control signals, and `networkOptOut` enforcement.
public actor SSHTerminalTransport: TerminalBackendTransport {
    public let profile: SSHConnectionProfile
    public let networkOptOut: Bool
    public let connectTimeoutSeconds: Int

    private let profileStore: SSHProfileStore?
    private let keyManager: SSHKeyPairManager

    private var eventLoopGroup: (any EventLoopGroup)?
    private var parentChannel: (any Channel)?
    private var sessionChannel: (any Channel)?
    private var outputContinuation: AsyncStream<Data>.Continuation?
    private var currentStatus: String = "Disconnected"
    private var observedHostFingerprint: String?

    public init(
        profile: SSHConnectionProfile,
        profileStore: SSHProfileStore? = nil,
        keyManager: SSHKeyPairManager = SSHKeyPairManager(),
        networkOptOut: Bool = false,
        connectTimeoutSeconds: Int = 15
    ) {
        self.profile = profile
        self.profileStore = profileStore
        self.keyManager = keyManager
        self.networkOptOut = networkOptOut
        self.connectTimeoutSeconds = max(3, connectTimeoutSeconds)
    }

    nonisolated public var method: TerminalExecutionMethod {
        .remoteSSH(profileID: profile.id, label: profile.endpointDisplay)
    }

    nonisolated public var capabilities: TerminalBackendCapabilities {
        var caps: TerminalBackendCapabilities = [
            .interactivePTY,
            .ansiColor,
            .tabCompletion,
            .liveStreaming
        ]
        switch profile.hostRole {
        case .macBuildHost:
            caps.insert(.appleBuilds)
        case .linuxREHost:
            caps.insert(.linuxELF)
        case .genericServer:
            break
        }
        return caps
    }

    public var statusDescription: String {
        currentStatus
    }

    public func latestHostFingerprint() -> String? {
        observedHostFingerprint ?? profile.trustedHostKeyFingerprint
    }

    // MARK: - TerminalBackendTransport

    public func start(columns: UInt16, rows: UInt16) async throws -> AsyncStream<Data> {
        guard !networkOptOut else {
            currentStatus = "Blocked (network opt-out)"
            throw SSHError.networkOptOutBlocked
        }
        try profile.validate()

        let effectiveProfile: SSHConnectionProfile
        if let profileStore, let fresh = await profileStore.profile(id: profile.id) {
            effectiveProfile = fresh
        } else {
            effectiveProfile = profile
        }

        let authDelegate = try makeUserAuthDelegate(for: effectiveProfile)
        let hostValidator = RivetSSHHostKeyValidator(
            host: effectiveProfile.host,
            expectedFingerprint: effectiveProfile.trustedHostKeyFingerprint
        )

        await close()
        currentStatus = "Connecting to \(effectiveProfile.endpointDisplay)..."

        let group = Self.makeEventLoopGroup()
        self.eventLoopGroup = group

        let (outputStream, streamContinuation) = AsyncStream<Data>.makeStream(
            bufferingPolicy: .bufferingNewest(512)
        )
        self.outputContinuation = streamContinuation

        do {
            let parent = try await Self.connectParentChannel(
                group: group,
                host: effectiveProfile.host,
                port: effectiveProfile.port,
                timeoutSeconds: connectTimeoutSeconds,
                userAuthDelegate: authDelegate,
                serverAuthDelegate: hostValidator
            )
            self.parentChannel = parent

            let child = try await Self.openSessionChannel(
                on: parent,
                onData: { data in
                    streamContinuation.yield(data)
                },
                onClose: {
                    streamContinuation.finish()
                }
            )
            self.sessionChannel = child

            // Record TOFU host key fingerprint & last connected timestamp once handshake succeeds.
            if let fp = hostValidator.observedFingerprint {
                self.observedHostFingerprint = fp
                if let profileStore {
                    _ = try? await profileStore.verifyOrTrustHostKey(fingerprint: fp, for: effectiveProfile.id)
                    _ = try? await profileStore.recordConnected(profileID: effectiveProfile.id)
                }
            }

            // Allocate interactive PTY and launch remote shell.
            let cols = max(1, Int(columns))
            let rowsCount = max(1, Int(rows))
            try await child.eventLoop.flatSubmit {
                let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
                    wantReply: true,
                    term: "xterm-256color",
                    terminalCharacterWidth: cols,
                    terminalRowHeight: rowsCount,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0,
                    terminalModes: .init([:])
                )
                return child.triggerUserOutboundEvent(ptyRequest)
            }.get()

            try await child.eventLoop.flatSubmit {
                let shellRequest = SSHChannelRequestEvent.ShellRequest(wantReply: true)
                return child.triggerUserOutboundEvent(shellRequest)
            }.get()

            currentStatus = "Connected to \(effectiveProfile.endpointDisplay)"

            if let initialDir = effectiveProfile.initialDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
               !initialDir.isEmpty {
                let escaped = initialDir.replacingOccurrences(of: "'", with: "'\\''")
                try? await sendInput(Data("cd '\(escaped)'\n".utf8))
            }

            return outputStream
        } catch {
            currentStatus = "Connection failed"
            await close()
            if let sshError = error as? SSHError {
                throw sshError
            }
            if let mismatch = hostValidator.mismatchError {
                throw mismatch
            }
            throw SSHError.connectionFailed(
                host: effectiveProfile.host,
                port: effectiveProfile.port,
                reason: error.localizedDescription
            )
        }
    }

    public func sendInput(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        guard let channel = sessionChannel, channel.isActive else {
            throw SSHError.channelNotOpen
        }
        let payloadBytes = Data(data)
        try await channel.eventLoop.flatSubmit {
            var buffer = channel.allocator.buffer(capacity: payloadBytes.count)
            buffer.writeBytes(payloadBytes)
            let sshData = SSHChannelData(type: .channel, data: .byteBuffer(buffer))
            return channel.writeAndFlush(sshData)
        }.get()
    }

    public func resize(columns: UInt16, rows: UInt16) async throws {
        guard let channel = sessionChannel, channel.isActive else {
            return
        }
        let cols = max(1, Int(columns))
        let rowsCount = max(1, Int(rows))
        try await channel.eventLoop.flatSubmit {
            let event = SSHChannelRequestEvent.WindowChangeRequest(
                terminalCharacterWidth: cols,
                terminalRowHeight: rowsCount,
                terminalPixelWidth: 0,
                terminalPixelHeight: 0
            )
            return channel.triggerUserOutboundEvent(event)
        }.get()
    }

    public func sendSignal(_ signal: TerminalSignal) async throws {
        switch signal {
        case .sigint:
            try await sendInput(Data([0x03]))
        case .eof:
            try await sendInput(Data([0x04]))
        case .sigterm:
            try await sendInput(Data([0x03]))
            await close()
        case .clearScreen:
            try await sendInput(Data([0x0C]))
        }
    }

    public func close() async {
        let child = sessionChannel
        sessionChannel = nil
        let parent = parentChannel
        parentChannel = nil
        let continuation = outputContinuation
        outputContinuation = nil
        let group = eventLoopGroup
        eventLoopGroup = nil

        if let child {
            try? await child.close().get()
        }
        if let parent {
            try? await parent.close().get()
        }
        continuation?.finish()
        if let group {
            try? await group.shutdownGracefully()
        }
        if currentStatus.hasPrefix("Connected") {
            currentStatus = "Disconnected"
        }
    }

    // MARK: - Quick Connection Test Helper

    /// Performs a bounded SSH handshake + authentication + session-open verification test
    /// without leaving a lingering shell open, honoring `networkOptOut` and TOFU pinning.
    public static func testConnection(
        profile: SSHConnectionProfile,
        profileStore: SSHProfileStore? = nil,
        keyManager: SSHKeyPairManager = SSHKeyPairManager(),
        networkOptOut: Bool = false,
        timeoutSeconds: Int = 10
    ) async -> SSHConnectionTestResult {
        if networkOptOut {
            return SSHConnectionTestResult(
                succeeded: false,
                message: SSHError.networkOptOutBlocked.structured.message,
                errorCode: SSHError.networkOptOutBlocked.structured.code
            )
        }

        do {
            try profile.validate()
        } catch let err as SSHError {
            return SSHConnectionTestResult(
                succeeded: false,
                message: err.structured.message,
                errorCode: err.structured.code
            )
        } catch {
            return SSHConnectionTestResult(
                succeeded: false,
                message: error.localizedDescription,
                errorCode: "env.ssh.invalid-profile"
            )
        }

        let startTime = Date()
        let transport = SSHTerminalTransport(
            profile: profile,
            profileStore: profileStore,
            keyManager: keyManager,
            networkOptOut: networkOptOut,
            connectTimeoutSeconds: timeoutSeconds
        )
        let hadFingerprintBefore = !(profile.trustedHostKeyFingerprint?.isEmpty ?? true)

        do {
            _ = try await transport.start(columns: 80, rows: 24)
            let elapsedMs = max(1, Int(Date().timeIntervalSince(startTime) * 1000.0))
            let fingerprint = await transport.latestHostFingerprint()
            await transport.close()
            return SSHConnectionTestResult(
                succeeded: true,
                hostKeyFingerprint: fingerprint,
                isFirstConnection: !hadFingerprintBefore,
                latencyMilliseconds: elapsedMs,
                message: "Connected and authenticated to \(profile.endpointDisplay) in \(elapsedMs) ms."
            )
        } catch let sshError as SSHError {
            await transport.close()
            return SSHConnectionTestResult(
                succeeded: false,
                message: sshError.structured.message,
                errorCode: sshError.structured.code
            )
        } catch {
            await transport.close()
            return SSHConnectionTestResult(
                succeeded: false,
                message: error.localizedDescription,
                errorCode: "env.ssh.connection-failed"
            )
        }
    }

    // MARK: - Private NIO Bootstrap Helpers

    private func makeUserAuthDelegate(for target: SSHConnectionProfile) throws -> RivetSSHUserAuthDelegate {
        switch target.authMethod {
        case .ed25519Key:
            guard let privateKey = try keyManager.resolveEd25519PrivateKey(forProfileID: target.id) else {
                throw SSHError.missingCredentials(profileID: target.id, method: .ed25519Key)
            }
            return RivetSSHUserAuthDelegate(
                username: target.username,
                ed25519RawSeed: privateKey.rawRepresentation,
                password: nil
            )
        case .password:
            guard let password = try keyManager.loadPassword(forProfileID: target.id),
                  !password.isEmpty else {
                throw SSHError.missingCredentials(profileID: target.id, method: .password)
            }
            return RivetSSHUserAuthDelegate(
                username: target.username,
                ed25519RawSeed: nil,
                password: password
            )
        }
    }

    private static func makeEventLoopGroup() -> any EventLoopGroup {
        #if canImport(Network)
        return NIOTSEventLoopGroup(loopCount: 1)
        #else
        return MultiThreadedEventLoopGroup(numberOfThreads: 1)
        #endif
    }

    private static func connectParentChannel(
        group: any EventLoopGroup,
        host: String,
        port: Int,
        timeoutSeconds: Int,
        userAuthDelegate: RivetSSHUserAuthDelegate,
        serverAuthDelegate: RivetSSHHostKeyValidator
    ) async throws -> any Channel {
        let timeout = TimeAmount.seconds(Int64(timeoutSeconds))
        #if canImport(Network)
        let bootstrap = NIOTSConnectionBootstrap(group: group)
            .connectTimeout(timeout)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let clientConfig = SSHClientConfiguration(
                        userAuthDelegate: userAuthDelegate,
                        serverAuthDelegate: serverAuthDelegate
                    )
                    let sshHandler = NIOSSHHandler(
                        role: .client(clientConfig),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(sshHandler)
                }
            }
        return try await bootstrap.connect(host: host, port: port).get()
        #else
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(timeout)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let clientConfig = SSHClientConfiguration(
                        userAuthDelegate: userAuthDelegate,
                        serverAuthDelegate: serverAuthDelegate
                    )
                    let sshHandler = NIOSSHHandler(
                        role: .client(clientConfig),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(sshHandler)
                }
            }
        return try await bootstrap.connect(host: host, port: port).get()
        #endif
    }

    private static func openSessionChannel(
        on parentChannel: any Channel,
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) async throws -> any Channel {
        try await parentChannel.eventLoop.flatSubmit { () -> EventLoopFuture<any Channel> in
            do {
                let sshHandler = try parentChannel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                let promise = parentChannel.eventLoop.makePromise(of: (any Channel).self)
                sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                    guard case .session = channelType else {
                        return childChannel.eventLoop.makeFailedFuture(SSHError.invalidChannelType)
                    }
                    return childChannel.eventLoop.makeCompletedFuture {
                        let handler = RivetSSHSessionInboundHandler(onData: onData, onClose: onClose)
                        try childChannel.pipeline.syncOperations.addHandler(handler)
                    }
                }
                return promise.futureResult
            } catch {
                return parentChannel.eventLoop.makeFailedFuture(error)
            }
        }.get()
    }
}

