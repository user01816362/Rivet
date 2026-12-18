import Foundation

#if canImport(FoundationModels)
import FoundationModels

// MARK: - 5 Compact Apple FoundationModels.Tool Adapters (4,096-token budget design)

@available(iOS 26.0, macOS 26.0, *)
public struct RivetDiscoverToolsFMTool: Tool {
    public let name = "rivet_discover_tools"
    public let description = "Discover available Rivet tools by domain/keyword or fetch full schema for one toolName."

    @Generable
    public struct Arguments {
        @Guide(description: "Optional domain filter (app, project, artifact, analysis, workbench, environment, terminal, chat, task, report).")
        public var domain: String?
        @Guide(description: "Optional keyword search across tool names and descriptions.")
        public var query: String?
        @Guide(description: "Optional exact tool name to inspect full parameter schema.")
        public var toolName: String?
    }

    private let executor: DeterministicToolExecutor
    private let context: ToolExecutionContext
    private let state: FoundationModelsToolSessionState

    public init(
        executor: DeterministicToolExecutor,
        context: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) {
        self.executor = executor
        self.context = context
        self.state = state
    }

    public func call(arguments: Arguments) async throws -> String {
        if let target = arguments.toolName, !target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return await FoundationModelsToolDispatcher.invoke(
                toolName: "meta.get_tool_schema",
                arguments: ["toolName": target],
                executor: executor,
                baseContext: context,
                state: state
            )
        }
        var params: [String: String] = [:]
        if let domain = arguments.domain, !domain.isEmpty { params["domain"] = domain }
        if let query = arguments.query, !query.isEmpty { params["query"] = query }
        return await FoundationModelsToolDispatcher.invoke(
            toolName: "meta.discover_tools",
            arguments: params,
            executor: executor,
            baseContext: context,
            state: state
        )
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct RivetRunToolFMTool: Tool {
    public let name = "rivet_run_tool"
    public let description = "Execute any registered Rivet tool by canonical name with a flat JSON object of arguments."

    @Generable
    public struct Arguments {
        @Guide(description: "Canonical dotted Rivet tool name (e.g. artifact.inventory, workbench.git_inspect).")
        public var toolName: String
        @Guide(description: "Flat JSON object string mapping parameter names to scalar values, or '{}'.")
        public var argumentsJSON: String
    }

    private let executor: DeterministicToolExecutor
    private let context: ToolExecutionContext
    private let state: FoundationModelsToolSessionState

    public init(
        executor: DeterministicToolExecutor,
        context: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) {
        self.executor = executor
        self.context = context
        self.state = state
    }

    public func call(arguments: Arguments) async throws -> String {
        guard let parsed = FoundationModelsToolFormatter.decodeScalarArguments(from: arguments.argumentsJSON) else {
            return "Invalid argumentsJSON: provide a flat JSON object mapping parameter names to scalar values."
        }
        return await FoundationModelsToolDispatcher.invoke(
            toolName: arguments.toolName,
            arguments: parsed,
            executor: executor,
            baseContext: context,
            state: state
        )
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct RivetReadFileFMTool: Tool {
    public let name = "project_read_file"
    public let description = "Read a bounded UTF-8 excerpt from a file inside the active Rivet project workspace."

    @Generable
    public struct Arguments {
        @Guide(description: "Workspace-relative file path (e.g. Source/Sources/AtlasCore/AtlasConfig.swift).")
        public var relativePath: String
        @Guide(description: "Optional starting byte offset.")
        public var offset: Int?
        @Guide(description: "Optional maximum byte count to read.")
        public var maxBytes: Int?
    }

    private let executor: DeterministicToolExecutor
    private let context: ToolExecutionContext
    private let state: FoundationModelsToolSessionState

    public init(
        executor: DeterministicToolExecutor,
        context: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) {
        self.executor = executor
        self.context = context
        self.state = state
    }

    public func call(arguments: Arguments) async throws -> String {
        var params: [String: String] = ["relativePath": arguments.relativePath]
        if let offset = arguments.offset, offset >= 0 { params["offset"] = String(offset) }
        if let maxBytes = arguments.maxBytes, maxBytes > 0 { params["maxBytes"] = String(maxBytes) }
        return await FoundationModelsToolDispatcher.invoke(
            toolName: "project.read_file",
            arguments: params,
            executor: executor,
            baseContext: context,
            state: state
        )
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct RivetSearchEvidenceFMTool: Tool {
    public let name = "artifact_search_evidence"
    public let description = "Search an indexed artifact's FTS5/JSONL evidence store by digest, query, and optional scope."

    @Generable
    public struct Arguments {
        @Guide(description: "64-character SHA-256 artifact digest under Evidence/.")
        public var artifactDigest: String
        @Guide(description: "Optional search query keywords.")
        public var query: String?
        @Guide(description: "Optional scope: symbol, string, section, dependency, entitlement, resource, plist, localization.")
        public var scope: String?
    }

    private let executor: DeterministicToolExecutor
    private let context: ToolExecutionContext
    private let state: FoundationModelsToolSessionState

    public init(
        executor: DeterministicToolExecutor,
        context: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) {
        self.executor = executor
        self.context = context
        self.state = state
    }

    public func call(arguments: Arguments) async throws -> String {
        var params: [String: String] = ["artifactDigest": arguments.artifactDigest]
        if let query = arguments.query, !query.isEmpty { params["query"] = query }
        if let scope = arguments.scope, !scope.isEmpty { params["scope"] = scope }
        return await FoundationModelsToolDispatcher.invoke(
            toolName: "artifact.search_evidence",
            arguments: params,
            executor: executor,
            baseContext: context,
            state: state
        )
    }
}

@available(iOS 26.0, macOS 26.0, *)
public struct RivetOpenInspectorFMTool: Tool {
    public let name = "app_open_inspector"
    public let description = "Open a Rivet live inspector panel (machO, comparison, hexPatch, codeEditor, buildAndSDK, environment, terminal, report)."

    @Generable
    public struct Arguments {
        @Guide(description: "Inspector kind: comparison, machO, hexPatch, codeEditor, buildAndSDK, environment, terminal, or report.")
        public var kind: String
        @Guide(description: "Optional target digest, relativePath, or reportID.")
        public var target: String?
    }

    private let executor: DeterministicToolExecutor
    private let context: ToolExecutionContext
    private let state: FoundationModelsToolSessionState

    public init(
        executor: DeterministicToolExecutor,
        context: ToolExecutionContext,
        state: FoundationModelsToolSessionState
    ) {
        self.executor = executor
        self.context = context
        self.state = state
    }

    public func call(arguments: Arguments) async throws -> String {
        var params: [String: String] = ["kind": arguments.kind]
        if let target = arguments.target, !target.isEmpty { params["target"] = target }
        return await FoundationModelsToolDispatcher.invoke(
            toolName: "app.open_inspector",
            arguments: params,
            executor: executor,
            baseContext: context,
            state: state
        )
    }
}
#endif
