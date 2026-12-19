import Foundation
import RivetCore

/// Supported SSH user authentication mechanisms.
public enum SSHAuthMethod: String, Codable, CaseIterable, Hashable, Sendable {
    case ed25519Key
    case password

    public var displayName: String {
        switch self {
        case .ed25519Key:
            return "Ed25519 SSH Key"
        case .password:
            return "Password (Keychain)"
        }
    }
}

/// Explicit role of a configured SSH host so UI and capabilities reflect reality.
public enum SSHHostRole: String, Codable, CaseIterable, Hashable, Sendable {
    case macBuildHost
    case linuxREHost
    case genericServer

    public var displayName: String {
        switch self {
        case .macBuildHost:
            return "Mac Build Host"
        case .linuxREHost:
            return "Linux RE Host"
        case .genericServer:
            return "Generic SSH Server"
        }
    }

    public var symbolName: String {
        switch self {
        case .macBuildHost:
            return "desktopcomputer"
        case .linuxREHost:
            return "server.rack"
        case .genericServer:
            return "terminal"
        }
    }
}

/// Non-secret SSH connection profile persisted in Application Support JSON.
/// Passwords and Ed25519 private keys are NEVER stored in this struct or in JSON;
/// they live exclusively in `KeychainVault`.
public struct SSHConnectionProfile: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: SSHAuthMethod
    public var hostRole: SSHHostRole
    public var trustedHostKeyFingerprint: String?
    public var initialDirectory: String?
    public var lastConnectedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 22,
        username: String,
        authMethod: SSHAuthMethod = .ed25519Key,
        hostRole: SSHHostRole = .genericServer,
        trustedHostKeyFingerprint: String? = nil,
        initialDirectory: String? = nil,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.hostRole = hostRole
        self.trustedHostKeyFingerprint = trustedHostKeyFingerprint
        self.initialDirectory = initialDirectory
        self.lastConnectedAt = lastConnectedAt
    }

    public var endpointDisplay: String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmedUser.isEmpty ? trimmedHost : "\(trimmedUser)@\(trimmedHost)"
        return port == 22 ? base : "\(base):\(port)"
    }

    public func validate() throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw SSHError.invalidProfile(reason: "Host address cannot be empty.")
        }
        guard !trimmedHost.contains(where: { $0.isWhitespace || $0 == "\0" }) else {
            throw SSHError.invalidProfile(reason: "Host address contains invalid whitespace or control characters.")
        }
        guard (1...65_535).contains(port) else {
            throw SSHError.invalidProfile(reason: "Port \(port) must be between 1 and 65535.")
        }
        guard !trimmedUser.isEmpty else {
            throw SSHError.invalidProfile(reason: "Username cannot be empty.")
        }
    }
}

/// Structured errors thrown by Rivet's SSH store, key manager, and PTY transport.
public enum SSHError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case networkOptOutBlocked
    case profileNotFound(id: UUID)
    case invalidProfile(reason: String)
    case missingCredentials(profileID: UUID, method: SSHAuthMethod)
    case hostKeyMismatch(host: String, expected: String, actual: String)
    case authenticationFailed(host: String, username: String)
    case connectionFailed(host: String, port: Int, reason: String)
    case channelNotOpen
    case invalidChannelType
    case keychainError(reason: String)
    case persistenceFailed(path: String, reason: String)

    public var structured: RivetStructuredError {
        switch self {
        case .networkOptOutBlocked:
            return RivetStructuredError(
                code: "env.ssh.network-opt-out",
                stage: "ssh-connect",
                message: "Remote SSH connections are disabled because network opt-out mode is active.",
                nextAction: "Disable network opt-out in project settings or use the offline Native iOS RE CLI."
            )
        case .profileNotFound(let id):
            return RivetStructuredError(
                code: "env.ssh.profile-not-found",
                stage: "ssh-store",
                message: "SSH profile '\(id.uuidString)' was not found.",
                nextAction: "Refresh SSH profiles and choose an existing host."
            )
        case .invalidProfile(let reason):
            return RivetStructuredError(
                code: "env.ssh.invalid-profile",
                stage: "ssh-validate",
                message: "Invalid SSH profile: \(reason)",
                nextAction: "Verify the hostname, port (1-65535), and username."
            )
        case .missingCredentials(_, let method):
            return RivetStructuredError(
                code: "env.ssh.missing-credentials",
                stage: "ssh-auth",
                message: "Missing \(method.displayName) credentials in Keychain for this SSH profile.",
                nextAction: method == .ed25519Key
                    ? "Generate an Ed25519 keypair and add its public key to ~/.ssh/authorized_keys."
                    : "Save the SSH password in Keychain for this profile."
            )
        case .hostKeyMismatch(let host, let expected, let actual):
            return RivetStructuredError(
                code: "env.ssh.host-key-mismatch",
                stage: "ssh-host-verify",
                message: "Host key mismatch for '\(host)'! Expected \(expected), but server presented \(actual).",
                nextAction: "Possible MITM attack or host reinstall. Verify the server fingerprint out-of-band before resetting the trusted fingerprint."
            )
        case .authenticationFailed(let host, let username):
            return RivetStructuredError(
                code: "env.ssh.auth-failed",
                stage: "ssh-auth",
                message: "SSH authentication failed for '\(username)@\(host)'.",
                nextAction: "Check username, ~/.ssh/authorized_keys, or saved Keychain password."
            )
        case .connectionFailed(let host, let port, let reason):
            return RivetStructuredError(
                code: "env.ssh.connection-failed",
                stage: "ssh-connect",
                message: "Failed to connect to \(host):\(port): \(reason)",
                nextAction: "Check host reachability, firewall rules, and SSH daemon status."
            )
        case .channelNotOpen:
            return RivetStructuredError(
                code: "env.ssh.channel-not-open",
                stage: "ssh-session",
                message: "SSH session channel is not open.",
                nextAction: "Reconnect to the SSH host before sending input or resize requests."
            )
        case .invalidChannelType:
            return RivetStructuredError(
                code: "env.ssh.invalid-channel-type",
                stage: "ssh-session",
                message: "SSH server rejected session channel type.",
                nextAction: "Ensure the remote sshd permits interactive shell sessions."
            )
        case .keychainError(let reason):
            return RivetStructuredError(
                code: "env.ssh.keychain-error",
                stage: "ssh-keychain",
                message: "SSH Keychain operation failed: \(reason)",
                nextAction: "Unlock the device and retry the Keychain operation."
            )
        case .persistenceFailed(let path, let reason):
            return RivetStructuredError(
                code: "env.ssh.persistence-failed",
                stage: "ssh-store",
                message: "Failed to persist SSH profiles at '\(path)': \(reason)",
                nextAction: "Check Application Support permissions and available disk space."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Result returned by `SSHTerminalTransport.testConnection(...)`.
public struct SSHConnectionTestResult: Codable, Hashable, Sendable {
    public let succeeded: Bool
    public let hostKeyFingerprint: String?
    public let isFirstConnection: Bool
    public let latencyMilliseconds: Int?
    public let message: String
    public let errorCode: String?

    public init(
        succeeded: Bool,
        hostKeyFingerprint: String? = nil,
        isFirstConnection: Bool = false,
        latencyMilliseconds: Int? = nil,
        message: String,
        errorCode: String? = nil
    ) {
        self.succeeded = succeeded
        self.hostKeyFingerprint = hostKeyFingerprint
        self.isFirstConnection = isFirstConnection
        self.latencyMilliseconds = latencyMilliseconds
        self.message = message
        self.errorCode = errorCode
    }
}
