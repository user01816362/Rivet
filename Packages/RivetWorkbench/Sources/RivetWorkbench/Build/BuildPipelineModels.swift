import Foundation

/// Build output target categories supported across Apple and Linux toolchains.
public enum BuildTargetKind: String, CaseIterable, Codable, Hashable, Sendable {
    case swiftUIApp
    case staticLibrary
    case dynamicLibrary
    case framework
    case linuxCLI
}

/// Execution environment where a build job runs.
public enum BuildExecutionLocation: String, CaseIterable, Codable, Hashable, Sendable {
    case localNative
    case linuxGuest
    case remoteRunner
}

/// Build optimization configuration mode.
public enum BuildConfigurationMode: String, CaseIterable, Codable, Hashable, Sendable {
    case debug
    case release
}

/// Full pre-build configuration displayed before executing any build.
public struct BuildConfigurationSpec: Codable, Hashable, Sendable {
    public let targetKind: BuildTargetKind
    public let languages: [String]
    public let sdkName: String
    public let architecture: String
    public let targetTriple: String
    public let minimumOS: String
    public let configuration: BuildConfigurationMode
    public let signingState: String
    public let executionLocation: BuildExecutionLocation
    public let dependencyLockSummary: [String]

    public init(
        targetKind: BuildTargetKind,
        languages: [String],
        sdkName: String,
        architecture: String,
        targetTriple: String,
        minimumOS: String,
        configuration: BuildConfigurationMode,
        signingState: String,
        executionLocation: BuildExecutionLocation,
        dependencyLockSummary: [String]
    ) {
        self.targetKind = targetKind
        self.languages = languages
        self.sdkName = sdkName
        self.architecture = architecture
        self.targetTriple = targetTriple
        self.minimumOS = minimumOS
        self.configuration = configuration
        self.signingState = signingState
        self.executionLocation = executionLocation
        self.dependencyLockSummary = dependencyLockSummary
    }
}

/// Severity of a parsed Swift or Clang compiler diagnostic.
public enum CompilerDiagnosticSeverity: String, Codable, Hashable, Sendable {
    case error
    case warning
    case note
}

/// A real compiler diagnostic parsed from Swift (`swiftc`) or Clang output.
public struct CompilerDiagnostic: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let filePath: String
    public let line: Int
    public let column: Int
    public let severity: CompilerDiagnosticSeverity
    public let message: String

    public init(
        id: String,
        filePath: String,
        line: Int,
        column: Int,
        severity: CompilerDiagnosticSeverity,
        message: String
    ) {
        self.id = id
        self.filePath = filePath
        self.line = line
        self.column = column
        self.severity = severity
        self.message = message
    }
}

/// Distinct build pipeline stages reported independently so compile, link, package,
/// sign, launch, and test outcomes are never conflated.
public enum BuildStageKind: String, CaseIterable, Codable, Hashable, Sendable {
    case compile
    case link
    case package
    case sign
    case launch
    case test
}

/// Status of an individual build pipeline stage.
public enum BuildStageStatus: String, Codable, Hashable, Sendable {
    case passed
    case failed
    case blocked
    case skipped
    case pendingDevice
}

/// Recorded receipt for a single stage in a build run or preflight plan.
public struct BuildStageReceipt: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let stage: BuildStageKind
    public let status: BuildStageStatus
    public let detail: String
    public let elapsedSeconds: Double

    public init(
        id: String,
        stage: BuildStageKind,
        status: BuildStageStatus,
        detail: String,
        elapsedSeconds: Double
    ) {
        self.id = id
        self.stage = stage
        self.status = status
        self.detail = detail
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Complete record of a build preflight or build run with separated stages, parsed diagnostics,
/// honest remote/local labeling, and optional verified output digest.
public struct BuildRunResult: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let spec: BuildConfigurationSpec
    public let stages: [BuildStageReceipt]
    public let diagnostics: [CompilerDiagnostic]
    public let logText: String
    public let outputDigest: String?
    public let isRemote: Bool
    public let createdAt: Date

    public init(
        id: String,
        spec: BuildConfigurationSpec,
        stages: [BuildStageReceipt],
        diagnostics: [CompilerDiagnostic],
        logText: String,
        outputDigest: String?,
        isRemote: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.spec = spec
        self.stages = stages
        self.diagnostics = diagnostics
        self.logText = logText
        self.outputDigest = outputDigest
        self.isRemote = isRemote
        self.createdAt = createdAt
    }
}
