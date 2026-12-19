import Foundation
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Typed parameter specification declared by a registered Rivet agent tool.
public struct RivetToolParameter: Codable, Hashable, Sendable {
    public let name: String
    public let type: String
    public let description: String
    public let isRequired: Bool
    public let enumValues: [String]?

    public init(
        name: String,
        type: String,
        description: String,
        isRequired: Bool,
        enumValues: [String]? = nil
    ) {
        self.name = name
        self.type = type
        self.description = description
        self.isRequired = isRequired
        self.enumValues = enumValues
    }
}

/// Complete typed contract for a deterministic Rivet tool exposed to local workflows, AI models, and MCP.
public struct RivetToolDefinition: Identifiable, Codable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let version: String
    public let domain: String
    public let summary: String
    public let supportedPlatforms: [String]
    public let sideEffect: ToolSideEffectClass
    public let supportsCancellation: Bool
    public let parameters: [RivetToolParameter]
    public let resultSchemaSummary: String

    public init(
        name: String,
        version: String = "1.0.0",
        domain: String,
        summary: String,
        supportedPlatforms: [String] = ["iOS 27+", "iPadOS 27+", "macOS 15+"],
        sideEffect: ToolSideEffectClass,
        supportsCancellation: Bool = true,
        parameters: [RivetToolParameter],
        resultSchemaSummary: String
    ) {
        self.name = name
        self.version = version
        self.domain = domain
        self.summary = summary
        self.supportedPlatforms = supportedPlatforms
        self.sideEffect = sideEffect
        self.supportsCancellation = supportsCancellation
        self.parameters = parameters
        self.resultSchemaSummary = resultSchemaSummary
    }
}

/// Deterministic structured result returned by `DeterministicToolExecutor`.
public struct RivetToolExecutionResult: Codable, Hashable, Sendable {
    public let toolName: String
    public let toolVersion: String
    public let succeeded: Bool
    public let summary: String
    public let structuredJSON: String
    public let evidenceCoordinates: [EvidenceCoordinate]
    public let error: RivetStructuredError?
    public let elapsedSeconds: Double

    public init(
        toolName: String,
        toolVersion: String,
        succeeded: Bool,
        summary: String,
        structuredJSON: String,
        evidenceCoordinates: [EvidenceCoordinate] = [],
        error: RivetStructuredError? = nil,
        elapsedSeconds: Double = 0
    ) {
        self.toolName = toolName
        self.toolVersion = toolVersion
        self.succeeded = succeeded
        self.summary = summary
        self.structuredJSON = structuredJSON
        self.evidenceCoordinates = evidenceCoordinates
        self.error = error
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Execution context injected by the deterministic host outside the model.
public struct ToolExecutionContext: Sendable {
    public let workspace: ProjectWorkspaceLayout
    public let taskID: String
    public let scope: TaskAuthorizationScope
    public let projectNetworkOptOut: Bool
    public let sourceTaint: TaintInspectionResult?
    public let stepIndex: Int
    public let idempotencyKey: String?
    public let installedSDKs: [InstalledSDKRecord]
    public let hasLocalCompilerToolchain: Bool
    public let checkpointStore: CheckpointStore
    public let terminalManager: TerminalSessionManager
    public let taskStore: DurableTaskStore?
    public let sdkManager: SDKManager?
    public let cleanupCoordinator: CleanupTransactionCoordinator?
    public let appBridge: (any RivetAppControlBridge)?
    public let activeBackend: ExecutionBackend
    public let requestClarification: (@Sendable (AgentClarificationRequest) async -> AgentClarificationResponse)?

    public init(
        workspace: ProjectWorkspaceLayout,
        taskID: String,
        scope: TaskAuthorizationScope,
        projectNetworkOptOut: Bool = false,
        sourceTaint: TaintInspectionResult? = nil,
        stepIndex: Int = 0,
        idempotencyKey: String? = nil,
        installedSDKs: [InstalledSDKRecord] = [],
        hasLocalCompilerToolchain: Bool = false,
        checkpointStore: CheckpointStore? = nil,
        terminalManager: TerminalSessionManager = TerminalSessionManager(),
        taskStore: DurableTaskStore? = nil,
        sdkManager: SDKManager? = nil,
        cleanupCoordinator: CleanupTransactionCoordinator? = nil,
        appBridge: (any RivetAppControlBridge)? = nil,
        activeBackend: ExecutionBackend = .nativeIOSWorkspace,
        requestClarification: (@Sendable (AgentClarificationRequest) async -> AgentClarificationResponse)? = nil
    ) {
        self.workspace = workspace
        self.taskID = taskID
        self.scope = scope
        self.projectNetworkOptOut = projectNetworkOptOut
        self.sourceTaint = sourceTaint
        self.stepIndex = stepIndex
        self.idempotencyKey = idempotencyKey
        self.installedSDKs = installedSDKs
        self.hasLocalCompilerToolchain = hasLocalCompilerToolchain
        self.checkpointStore = checkpointStore ?? CheckpointStore(
            checkpointsRootURL: workspace.url(for: .changes).appendingPathComponent("Checkpoints", isDirectory: true)
        )
        self.terminalManager = terminalManager
        self.taskStore = taskStore
        self.sdkManager = sdkManager
        self.cleanupCoordinator = cleanupCoordinator
        self.appBridge = appBridge
        self.activeBackend = activeBackend
        self.requestClarification = requestClarification
    }

    /// Returns a copy of this context with updated `sourceTaint`, `stepIndex`, `idempotencyKey`,
    /// or `requestClarification` while preserving all host-owned stores, managers, and scopes verbatim.
    public func with(
        sourceTaint: TaintInspectionResult? = nil,
        stepIndex: Int? = nil,
        idempotencyKey: String? = nil,
        requestClarification: (@Sendable (AgentClarificationRequest) async -> AgentClarificationResponse)? = nil
    ) -> ToolExecutionContext {
        ToolExecutionContext(
            workspace: workspace,
            taskID: taskID,
            scope: scope,
            projectNetworkOptOut: projectNetworkOptOut,
            sourceTaint: sourceTaint ?? self.sourceTaint,
            stepIndex: stepIndex ?? self.stepIndex,
            idempotencyKey: idempotencyKey ?? self.idempotencyKey,
            installedSDKs: installedSDKs,
            hasLocalCompilerToolchain: hasLocalCompilerToolchain,
            checkpointStore: checkpointStore,
            terminalManager: terminalManager,
            taskStore: taskStore,
            sdkManager: sdkManager,
            cleanupCoordinator: cleanupCoordinator,
            appBridge: appBridge,
            activeBackend: activeBackend,
            requestClarification: requestClarification ?? self.requestClarification
        )
    }
}
