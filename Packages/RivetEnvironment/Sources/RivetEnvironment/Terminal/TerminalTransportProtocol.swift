import Foundation

/// Explicitly identifies which execution backend drives an interactive terminal session.
/// Rivet never obscures whether commands execute locally via pure-Swift tools, over SSH on a
/// remote host, or against a provisioned ARM64 Linux rootfs.
public enum TerminalExecutionMethod: Codable, Hashable, Sendable {
    /// Built-in pure-Swift iOS RE & POSIX CLI — 100% offline, instant, and sandboxed to the project.
    case nativeRECLI
    /// Real interactive SSH PTY to a Mac build host or Linux server via `NIOSSH`.
    case remoteSSH(profileID: UUID, label: String)
    /// Provisioned ARM64 Linux rootfs — explicitly distinguishes extracted rootfs from runtime execution.
    case linuxRootfs(leaseID: String, distroName: String)

    public var displayName: String {
        switch self {
        case .nativeRECLI:
            return "Native iOS RE CLI"
        case .remoteSSH(_, let label):
            return "Remote SSH (\(label))"
        case .linuxRootfs(_, let distroName):
            return "Linux Rootfs (\(distroName))"
        }
    }

    public var subtitle: String {
        switch self {
        case .nativeRECLI:
            return "Built-in Swift POSIX & reverse-engineering tools (100% offline, project-sandboxed)"
        case .remoteSSH(_, let label):
            return "Interactive SSH PTY session to \(label)"
        case .linuxRootfs(let leaseID, let distroName):
            return "Verified ARM64 \(distroName) rootfs (lease \(leaseID.prefix(8)))"
        }
    }

    public var isRemote: Bool {
        if case .remoteSSH = self {
            return true
        }
        return false
    }

    public var isOfflineCapable: Bool {
        switch self {
        case .nativeRECLI, .linuxRootfs:
            return true
        case .remoteSSH:
            return false
        }
    }
}

/// Capabilities advertised by a concrete `TerminalBackendTransport`.
public struct TerminalBackendCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    /// Supports an interactive pseudo-terminal or VT100 line discipline.
    public static let interactivePTY = TerminalBackendCapabilities(rawValue: 1 << 0)
    /// Emits and supports ANSI SGR color escape sequences.
    public static let ansiColor = TerminalBackendCapabilities(rawValue: 1 << 1)
    /// Supports interactive Tab completion.
    public static let tabCompletion = TerminalBackendCapabilities(rawValue: 1 << 2)
    /// Streams output bytes live as they arrive.
    public static let liveStreaming = TerminalBackendCapabilities(rawValue: 1 << 3)
    /// Capable of compiling/linking native Apple targets (e.g., macOS SSH build host).
    public static let appleBuilds = TerminalBackendCapabilities(rawValue: 1 << 4)
    /// Capable of running or inspecting Linux ELF toolchains.
    public static let linuxELF = TerminalBackendCapabilities(rawValue: 1 << 5)
}

/// Control signals forwarded to a running `TerminalBackendTransport`.
public enum TerminalSignal: String, Codable, CaseIterable, Hashable, Sendable {
    case sigint
    case eof
    case sigterm
    case clearScreen
}

/// Unified async transport contract implemented by Native iOS RE CLI, Remote SSH PTY,
/// and provisioned Linux rootfs bridge backends.
public protocol TerminalBackendTransport: Sendable {
    var method: TerminalExecutionMethod { get }
    var capabilities: TerminalBackendCapabilities { get }
    var statusDescription: String { get async }

    func start(columns: UInt16, rows: UInt16) async throws -> AsyncStream<Data>
    func sendInput(_ data: Data) async throws
    func resize(columns: UInt16, rows: UInt16) async throws
    func sendSignal(_ signal: TerminalSignal) async throws
    func close() async
}
