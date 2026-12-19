import Crypto
import Foundation
import NIOCore
import NIOSSH

/// User authentication delegate supporting Keychain-backed Ed25519 keys and passwords
/// while preventing infinite retry loops on authentication rejection.
final class RivetSSHUserAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let ed25519RawSeed: Data?
    private let password: String?
    private let lock = NSLock()
    private var offeredPrimary = false

    init(username: String, ed25519RawSeed: Data?, password: String?) {
        self.username = username
        self.ed25519RawSeed = ed25519RawSeed
        self.password = password
    }

    func nextAuthenticationType(
        availableMethods available: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let shouldOffer: Bool = lock.withLock {
            if offeredPrimary { return false }
            offeredPrimary = true
            return true
        }
        guard shouldOffer else {
            nextChallengePromise.succeed(nil)
            return
        }

        if let seed = ed25519RawSeed, available.contains(.publicKey) {
            do {
                let curveKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
                let sshKey = NIOSSHPrivateKey(ed25519Key: curveKey)
                nextChallengePromise.succeed(
                    NIOSSHUserAuthenticationOffer(
                        username: username,
                        serviceName: "ssh-connection",
                        offer: .privateKey(.init(privateKey: sshKey))
                    )
                )
            } catch {
                nextChallengePromise.fail(error)
            }
            return
        }

        if let password, available.contains(.password) {
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: password))
                )
            )
            return
        }

        nextChallengePromise.succeed(nil)
    }
}

/// TOFU (Trust-On-First-Use) server host-key validator that computes the SHA-256 OpenSSH
/// fingerprint and rejects silent MITM changes with `SSHError.hostKeyMismatch`.
final class RivetSSHHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let expectedFingerprint: String?
    private let lock = NSLock()
    private var _observedFingerprint: String?
    private var _mismatchError: SSHError?

    init(host: String, expectedFingerprint: String?) {
        self.host = host
        self.expectedFingerprint = expectedFingerprint?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var observedFingerprint: String? {
        lock.withLock { _observedFingerprint }
    }

    var mismatchError: SSHError? {
        lock.withLock { _mismatchError }
    }

    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        let openSSHKey = String(openSSHPublicKey: hostKey)
        let fingerprint = SSHKeyPairManager.sha256Fingerprint(openSSHPublicKey: openSSHKey)
        lock.withLock { _observedFingerprint = fingerprint }

        if let expected = expectedFingerprint, !expected.isEmpty, expected != fingerprint {
            let mismatch = SSHError.hostKeyMismatch(host: host, expected: expected, actual: fingerprint)
            lock.withLock { _mismatchError = mismatch }
            validationCompletePromise.fail(mismatch)
            return
        }

        validationCompletePromise.succeed(())
    }
}

/// Inbound SSH child channel handler forwarding stdout (`.channel`) and stderr (`.stdErr`)
/// chunks into an `AsyncStream<Data>`.
final class RivetSSHSessionInboundHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData

    private let onData: @Sendable (Data) -> Void
    private let onClose: @Sendable () -> Void

    init(
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) {
        self.onData = onData
        self.onClose = onClose
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        switch channelData.type {
        case .channel, .stdErr:
            if case .byteBuffer(let buffer) = channelData.data,
               let bytes = buffer.getBytes(at: buffer.readerIndex, length: buffer.readableBytes),
               !bytes.isEmpty {
                onData(Data(bytes))
            }
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        onClose()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        onData(Data("\r\n[SSH transport error: \(error.localizedDescription)]\r\n".utf8))
        context.close(promise: nil)
    }
}
