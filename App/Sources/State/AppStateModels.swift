import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetEnvironment

/// Typealias preserving seam compatibility for `SmartDumpTreeExporter.export(...)` bundles.
public typealias SmartDumpTreeBundle = SmartDumpTreeReceipt

/// Structured coordinate or selection context chip attached in the chat composer.
public struct AttachedContextChip: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public let coordinate: EvidenceCoordinate?
    public let promptBlock: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        subtitle: String,
        systemImage: String = "scope",
        coordinate: EvidenceCoordinate? = nil,
        promptBlock: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.coordinate = coordinate
        self.promptBlock = promptBlock
    }
}

/// Top-level workspace navigation segments inside an open Rivet project.
public enum WorkspaceSegment: String, CaseIterable, Identifiable, Hashable, Sendable {
    case chat
    case files
    case results

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chat:
            return "Chat"
        case .files:
            return "Files"
        case .results:
            return "Results"
        }
    }

    public var systemImage: String {
        switch self {
        case .chat:
            return "bubble.left.and.text.bubble.right"
        case .files:
            return "folder"
        case .results:
            return "chart.bar.doc.horizontal"
        }
    }
}

/// Modal sheets presented from the workspace chrome.
public enum AppModalSheet: String, Identifiable, Hashable, Sendable {
    case activityCenter
    case settings
    case reportExport
    case retainedContext
    case providerSetup

    public var id: String { rawValue }
}

/// Item-driven alert descriptor for iOS 27 `alert(_:item:actions:message:)`.
public struct AppAlertItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let message: String
    public let nextAction: String?

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        message: String,
        nextAction: String? = nil
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.nextAction = nextAction
    }
}

/// Active full-screen (compact) or trailing detail (regular) inspector selection.
public enum InspectorSelection: Identifiable, Hashable, Sendable {
    case comparison(comparisonID: String)
    case machO(artifactDigest: String)
    case hexPatch(relativePath: String)
    case codeEditor(relativePath: String)
    case buildAndSDK
    case environment
    case terminal
    case report(reportID: String)

    public var id: String {
        switch self {
        case .comparison(let comparisonID):
            return "comparison:\(comparisonID)"
        case .machO(let artifactDigest):
            return "machO:\(artifactDigest)"
        case .hexPatch(let relativePath):
            return "hexPatch:\(relativePath)"
        case .codeEditor(let relativePath):
            return "codeEditor:\(relativePath)"
        case .buildAndSDK:
            return "buildAndSDK"
        case .environment:
            return "environment"
        case .terminal:
            return "terminal"
        case .report(let reportID):
            return "report:\(reportID)"
        }
    }

    public var title: String {
        switch self {
        case .comparison:
            return "Build Comparison"
        case .machO:
            return "Mach-O Inspector"
        case .hexPatch(let relativePath):
            return "Hex & Patch — \((relativePath as NSString).lastPathComponent)"
        case .codeEditor(let relativePath):
            return (relativePath as NSString).lastPathComponent
        case .buildAndSDK:
            return "Build & SDKs"
        case .environment:
            return "Environments & Storage"
        case .terminal:
            return "Terminal"
        case .report:
            return "Evidence Report"
        }
    }

    public var systemImage: String {
        switch self {
        case .comparison:
            return "arrow.left.arrow.right"
        case .machO:
            return "cpu"
        case .hexPatch:
            return "number.square"
        case .codeEditor:
            return "chevron.left.forwardslash.chevron.right"
        case .buildAndSDK:
            return "hammer"
        case .environment:
            return "shippingbox"
        case .terminal:
            return "terminal"
        case .report:
            return "doc.text.magnifyingglass"
        }
    }
}

/// User-pinned verified finding anchored to an optional `EvidenceCoordinate`.
public struct PinnedFindingRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let projectID: String
    public let title: String
    public let summary: String
    public let coordinate: EvidenceCoordinate?
    public let pinnedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        projectID: String,
        title: String,
        summary: String,
        coordinate: EvidenceCoordinate? = nil,
        pinnedAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
    ) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.summary = summary
        self.coordinate = coordinate
        self.pinnedAt = pinnedAt
    }
}

/// Pending policy escalation prompt requiring explicit user approval outside the AI model.
public struct PendingApprovalPrompt: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let toolName: String
    public let reason: String
    public let expandedAction: String
    public let mode: AgentMode

    public init(
        id: String = UUID().uuidString.lowercased(),
        toolName: String,
        reason: String,
        expandedAction: String,
        mode: AgentMode
    ) {
        self.id = id
        self.toolName = toolName
        self.reason = reason
        self.expandedAction = expandedAction
        self.mode = mode
    }
}

/// Workspace file browser entry scoped to one of the 8 canonical `WorkspaceFolder` roots.
public struct ProjectFileEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let folder: WorkspaceFolder
    public let relativePath: String
    public let name: String
    public let byteSize: UInt64
    public let isDirectory: Bool
    public let modifiedAt: Date?

    public init(
        id: String? = nil,
        folder: WorkspaceFolder,
        relativePath: String,
        name: String,
        byteSize: UInt64,
        isDirectory: Bool,
        modifiedAt: Date? = nil
    ) {
        self.id = id ?? relativePath
        self.folder = folder
        self.relativePath = relativePath
        self.name = name
        self.byteSize = byteSize
        self.isDirectory = isDirectory
        self.modifiedAt = modifiedAt
    }
}

/// Persisted per-project chat transcript, draft, provider selection, and task journal facts.
struct PersistedChatSession: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var projectID: String
    var messages: [ChatMessage]
    var composerDraft: String
    var queuedFollowUps: [String]
    var attachedPaths: [String]
    var selectedMode: AgentMode
    var selectedProvider: ProviderID
    var selectedDeploymentID: String
    var selectedEffort: ReasoningEffort
    var journalFacts: [TaskFactRecord]
    var totalInputTokens: Int
    var totalOutputTokens: Int
    var scrollAnchorMessageID: String?
    var updatedAt: Date

    init(
        schemaVersion: Int = 1,
        projectID: String,
        messages: [ChatMessage] = [],
        composerDraft: String = "",
        queuedFollowUps: [String] = [],
        attachedPaths: [String] = [],
        selectedMode: AgentMode = .inspect,
        selectedProvider: ProviderID = .appleOnDevice,
        selectedDeploymentID: String = ProviderCatalog.appleOnDevice.id,
        selectedEffort: ReasoningEffort = .auto,
        journalFacts: [TaskFactRecord] = [],
        totalInputTokens: Int = 0,
        totalOutputTokens: Int = 0,
        scrollAnchorMessageID: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.projectID = projectID
        self.messages = messages
        self.composerDraft = composerDraft
        self.queuedFollowUps = queuedFollowUps
        self.attachedPaths = attachedPaths
        self.selectedMode = selectedMode
        self.selectedProvider = selectedProvider
        self.selectedDeploymentID = selectedDeploymentID
        self.selectedEffort = selectedEffort
        self.journalFacts = journalFacts
        self.totalInputTokens = totalInputTokens
        self.totalOutputTokens = totalOutputTokens
        self.scrollAnchorMessageID = scrollAnchorMessageID
        self.updatedAt = updatedAt
    }
}

/// Canonical app-owned storage roots separating exported project workspaces in `Documents/RivetProjects`
/// from non-exported registries, SDKs, caches, and disposable guest environments.
enum RivetStorageDirectories {
    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    static var projectsRootURL: URL {
        documentsURL.appendingPathComponent("RivetProjects", isDirectory: true)
    }

    static var appSupportRootURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Rivet", isDirectory: true)
    }

    static var cachesRootURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Rivet", isDirectory: true)
    }

    static var unpackedBinariesRootURL: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("RivetUnpacked", isDirectory: true)
    }

    static var sdksRootURL: URL {
        appSupportRootURL.appendingPathComponent("SDKs", isDirectory: true)
    }

    static var environmentLayout: EnvironmentStorageLayout {
        EnvironmentStorageLayout(
            applicationSupportRoot: appSupportRootURL.appendingPathComponent("Environments", isDirectory: true),
            cachesRoot: cachesRootURL.appendingPathComponent("Environments", isDirectory: true),
            workingRoot: cachesRootURL.appendingPathComponent("WorkingEnvironments", isDirectory: true),
            exportsRoot: appSupportRootURL.appendingPathComponent("EnvironmentExports", isDirectory: true)
        )
    }
}
