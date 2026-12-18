import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Navigation entry recorded in `InspectorViewModel`'s Back/Forward hex & disassembly history stack.
struct HexNavigationEntry: Equatable, Hashable, Sendable {
    let relativePath: String
    let offset: UInt64
    let vmAddress: UInt64?
    let includeARM64: Bool
}

/// Cached Mach-O symbol & string lookup tables keyed by binary path for fast ARM64 annotation.
struct CachedMachOAnnotationTables: Sendable {
    let filePath: String
    let fileSize: UInt64
    let report: MachOBinaryReport
    let symbols: [UInt64: String]
    let strings: [UInt64: String]
}

/// Drives all 7 live inspector domains: Evidence Search, Hex & Binary Patch + ARM64 XRefs/Patterns,
/// Source Editor / Diff / Checkpoints / Local Git, Build Preflight & SDKs, Environment Planner
/// & Leases, Multi-Session User Terminal, and dSYM/IPS + Firmware Manifest Comparison.
@MainActor
@Observable
final class InspectorViewModel {
    static let evidencePageSize: Int = 40

    var selection: InspectorSelection?

    // Evidence Search (SQLite FTS5 + streaming JSONL fallback, paginated)
    var evidenceSearchQuery: String = ""
    var evidenceSearchScope: EvidenceScope = .symbol
    var evidenceSearchFilterByScope: Bool = false
    var evidenceSearchResults: [EvidenceRecord] = []
    var evidenceUsedFallback: Bool = false
    var evidenceTotalMatches: Int = 0
    var evidencePageOffset: Int = 0

    // Hex Viewer, Back/Forward Navigation, Pattern/XRef Scans & Reversible Scratch Binary Patching
    var hexRelativePath: String = ""
    var hexOffset: UInt64 = 0
    var hexIncludeARM64: Bool = true
    var hexPage: HexPage?
    var canNavigateHexBack: Bool = false
    var canNavigateHexForward: Bool = false
    var hexPatternMatches: [BinaryPatternMatch] = []
    var arm64XRefMatches: [ARM64XRefMatch] = []
    var isSearchingPattern: Bool = false
    var patchVersionLabel: String = MathLibraryProofFixture.samplePatchedVersionLabel
    var patchPreview: BinaryPatchPreview?
    var lastPatchReceipt: BinaryPatchReceipt?
    var lastPatchRestoreMessage: String?

    // Source Editor, Myers Diff, Checkpoints & Local Git
    var editorRelativePath: String = "Source/Sources/AtlasCore/AtlasConfig.swift"
    var editorContent: String = ""
    var editorOriginalContent: String = ""
    var editorDiff: FileDiffSummary?
    var checkpoints: [CheckpointRecord] = []
    var lastRestoreReceipt: RestoreVerificationReceipt?
    var gitStatus: GitStatusReport?
    var gitCommits: [GitCommitRecord] = []
    var gitBranches: [GitBranchInfo] = []

    // Build Preflight, SDK Manager & Owned Math Library Proof Fixture
    var installedSDKs: [InstalledSDKRecord] = []
    var buildSpec: BuildConfigurationSpec = BuildConfigurationSpec(
        targetKind: .framework,
        languages: ["Swift"],
        sdkName: "iPhoneOS27.0",
        architecture: "arm64",
        targetTriple: "arm64-apple-ios27.0",
        minimumOS: "27.0",
        configuration: .release,
        signingState: "Unsigned (explicit Files handoff to Vela)",
        executionLocation: .localNative,
        dependencyLockSummary: ["AtlasCore (local source)"]
    )
    var lastBuildResult: BuildRunResult?
    var mathFixtureGenerated: Bool = false
    var mathFixtureBundle: MathLibraryFixtureBundle?

    // Environment Planner, Storage Budget & Crash-Recoverable Leases
    var selectedEnvRequirementKind: Int = 0
    var selectedRetention: RetentionPolicy = .autoDeleteOS
    var latestEnvPlan: EnvironmentPlanDecision?
    var linuxCatalog: [VerifiedLinuxImage] = LinuxImageCatalog.curatedImages
    var activeLeases: [EnvironmentLeaseRecord] = []
    var storageEstimateNote: String = ""

    // Interactive User Terminal (strictly isolated from agent sessions)
    var terminalSessions: [TerminalSession] = []
    var activeTerminalSessionID: String?
    var terminalInput: String = ""
    var terminalSearchQuery: String = ""
    var terminalSearchMatches: [TerminalSearchMatch] = []

    // dSYM/IPS Crash Correlation & Read-Only Firmware Comparison
    var dSYMCorrelation: CrashCorrelationReport?
    var firmwareComparison: FirmwareManifestComparison?

    // User-visible diagnostics
    var lastStatusMessage: String?
    var lastError: String?

    @ObservationIgnored var boundLayout: ProjectWorkspaceLayout?
    @ObservationIgnored var boundProjectNetworkOptOut: Bool = false
    @ObservationIgnored let terminalManager = TerminalSessionManager()
    @ObservationIgnored let environmentPlanner = EnvironmentPlanner()
    @ObservationIgnored var cleanupCoordinator: CleanupTransactionCoordinator?
    @ObservationIgnored let sdkManager: SDKManager

    // Monotonic cancellation tokens & history stacks
    @ObservationIgnored var evidenceSearchGeneration: UInt64 = 0
    @ObservationIgnored var activeEvidenceSearchTask: Task<EvidenceSearchPage, Error>?
    @ObservationIgnored var hexLoadGeneration: UInt64 = 0
    @ObservationIgnored var activeHexLoadTask: Task<(HexPage, UInt64, CachedMachOAnnotationTables?), Error>?
    @ObservationIgnored var patternSearchGeneration: UInt64 = 0
    @ObservationIgnored var activePatternSearchTask: Task<Void, Never>?
    @ObservationIgnored var editorDiffGeneration: UInt64 = 0
    @ObservationIgnored var activeEditorDiffTask: Task<Void, Never>?
    @ObservationIgnored var hexBackStack: [HexNavigationEntry] = []
    @ObservationIgnored var hexForwardStack: [HexNavigationEntry] = []
    @ObservationIgnored var cachedAnnotationTables: CachedMachOAnnotationTables?

    init(
        sdksRootURL: URL = RivetStorageDirectories.sdksRootURL,
        environmentLayout: EnvironmentStorageLayout = RivetStorageDirectories.environmentLayout
    ) {
        self.sdkManager = SDKManager(sdksRootURL: sdksRootURL)
        self.cleanupCoordinator = try? CleanupTransactionCoordinator(layout: environmentLayout)
    }

    // MARK: - Workspace Binding

    /// Binds all inspector panels to `layout` and loads real checkpoints, Git status, SDKs,
    /// storage measurements, and environment leases.
    func bind(to layout: ProjectWorkspaceLayout, networkOptOut: Bool) async {
        cancelInFlightInspectorTasks()
        boundLayout = layout
        boundProjectNetworkOptOut = networkOptOut
        lastError = nil
        lastStatusMessage = nil
        evidenceSearchResults = []
        evidenceTotalMatches = 0
        evidencePageOffset = 0
        evidenceUsedFallback = false
        hexPatternMatches = []
        arm64XRefMatches = []
        isSearchingPattern = false
        clearHexNavigationHistory()
        cachedAnnotationTables = nil
        patchPreview = nil
        lastPatchReceipt = nil
        lastPatchRestoreMessage = nil
        lastRestoreReceipt = nil
        dSYMCorrelation = nil
        firmwareComparison = nil

        await refreshCheckpoints()
        await refreshInstalledSDKs()
        await refreshLocalGitIfPresent()
        await refreshLeasesAndStorageNote()
        await evaluateEnvironmentPlan()

        let defaultSourcePath = "Source/Sources/AtlasCore/AtlasConfig.swift"
        if let defaultURL = try? SafePath.resolve(relativePath: defaultSourcePath, inside: layout.rootURL),
           FileManager.default.fileExists(atPath: defaultURL.path) {
            await openSourceFile(relativePath: defaultSourcePath)
        } else {
            editorRelativePath = ""
            editorContent = ""
            editorOriginalContent = ""
            editorDiff = nil
        }

        let mathDylibRelPath = "Builds/MathProof/Builds/libRivetMath.dylib"
        if let dylibURL = try? SafePath.resolve(relativePath: mathDylibRelPath, inside: layout.rootURL),
           FileManager.default.fileExists(atPath: dylibURL.path) {
            mathFixtureGenerated = true
            hexRelativePath = mathDylibRelPath
            await loadHexPage(relativePath: mathDylibRelPath, offset: 0)
        } else {
            mathFixtureGenerated = false
            mathFixtureBundle = nil
            hexPage = nil
        }
    }

    /// Synchronizes inspector panels after `AtlasInvestigationWorkflow` writes checkpoints,
    /// build preflight results, and Milestone 4 math proof fixtures.
    func syncAfterAtlasWorkflow(result: AtlasInvestigationResult, layout: ProjectWorkspaceLayout) async {
        boundLayout = layout
        lastBuildResult = result.buildPreflight
        mathFixtureGenerated = result.mathProofCheck.verifiedMachOHeader
        await refreshCheckpoints()
        await refreshLocalGitIfPresent()
        if let fix = result.proposedFix {
            await openSourceFile(relativePath: fix.relativePath)
        }
        let mathDylibRelPath = "Builds/MathProof/Builds/libRivetMath.dylib"
        if let dylibURL = try? SafePath.resolve(relativePath: mathDylibRelPath, inside: layout.rootURL),
           FileManager.default.fileExists(atPath: dylibURL.path) {
            await loadHexPage(relativePath: mathDylibRelPath, offset: result.mathProofCheck.versionLabelFileOffset)
        }
    }

    // MARK: - Paginated Evidence Search (FTS5 + Streaming JSONL Fallback)

    /// Queries the first page (`limit: 40, offset: 0`) of `Evidence/<digest>/<parserSlug>/`
    /// with a monotonic cancellation token so stale queries never overwrite newer results.
    func searchEvidence(artifactDigest: String, useScopeFilter: Bool? = nil) async {
        guard let layout = boundLayout else { return }
        guard SafePath.isSafeSingleComponent(artifactDigest) else {
            lastError = "Invalid artifact digest for evidence search."
            return
        }

        activeEvidenceSearchTask?.cancel()
        evidenceSearchGeneration &+= 1
        let generation = evidenceSearchGeneration

        let queryText = evidenceSearchQuery
        let applyScope = useScopeFilter ?? evidenceSearchFilterByScope
        let scope: EvidenceScope? = applyScope ? evidenceSearchScope : nil
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let pageSize = Self.evidencePageSize

        let searchTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let indexDir = try SafePath.resolve(
                relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(artifactDigest)/\(parserSlug)",
                inside: layout.rootURL
            )
            let index = EvidenceSearchIndex(directoryURL: indexDir)
            let query = EvidenceSearchQuery(text: queryText, scope: scope, limit: pageSize, offset: 0)
            return try index.search(query)
        }
        activeEvidenceSearchTask = searchTask

        do {
            let page = try await searchTask.value
            guard generation == evidenceSearchGeneration, !Task.isCancelled else { return }
            evidenceSearchResults = page.records
            evidencePageOffset = page.records.count
            evidenceTotalMatches = page.totalMatches
            evidenceUsedFallback = page.usedJSONLFallback
            lastError = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == evidenceSearchGeneration else { return }
            evidenceSearchResults = []
            evidencePageOffset = 0
            evidenceTotalMatches = 0
            lastError = error.localizedDescription
        }
    }

    /// Appends the next page (`offset: evidencePageOffset, limit: 40`) of evidence search hits.
    func loadMoreEvidence(artifactDigest: String) async {
        guard let layout = boundLayout,
              SafePath.isSafeSingleComponent(artifactDigest),
              evidencePageOffset < evidenceTotalMatches else {
            return
        }

        let generation = evidenceSearchGeneration
        let queryText = evidenceSearchQuery
        let scope: EvidenceScope? = evidenceSearchFilterByScope ? evidenceSearchScope : nil
        let offset = evidencePageOffset
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        let pageSize = Self.evidencePageSize

        do {
            let page = try await Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let indexDir = try SafePath.resolve(
                    relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(artifactDigest)/\(parserSlug)",
                    inside: layout.rootURL
                )
                let index = EvidenceSearchIndex(directoryURL: indexDir)
                let query = EvidenceSearchQuery(text: queryText, scope: scope, limit: pageSize, offset: offset)
                return try index.search(query)
            }.value

            guard generation == evidenceSearchGeneration, !Task.isCancelled else { return }
            let existingIDs = Set(evidenceSearchResults.map(\.id))
            let fresh = page.records.filter { !existingIDs.contains($0.id) }
            evidenceSearchResults.append(contentsOf: fresh)
            evidencePageOffset = max(offset + page.records.count, evidenceSearchResults.count)
            evidenceTotalMatches = page.totalMatches
            evidenceUsedFallback = page.usedJSONLFallback
            lastError = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == evidenceSearchGeneration else { return }
            lastError = error.localizedDescription
        }
    }

    /// Rebuilds `search.sqlite` atomically from canonical `all.jsonl` without losing evidence.
    func rebuildEvidenceIndex(artifactDigest: String) async {
        guard let layout = boundLayout, SafePath.isSafeSingleComponent(artifactDigest) else { return }
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")
        do {
            try await Task.detached(priority: .userInitiated) {
                let indexDir = try SafePath.resolve(
                    relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(artifactDigest)/\(parserSlug)",
                    inside: layout.rootURL
                )
                let index = EvidenceSearchIndex(directoryURL: indexDir)
                try index.rebuildFromJSONL()
            }.value
            lastStatusMessage = "Rebuilt SQLite FTS5 index from canonical all.jsonl."
            lastError = nil
            await searchEvidence(artifactDigest: artifactDigest)
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - dSYM / IPS Crash Correlation & Read-Only Firmware Comparison

    /// Parses an Apple `.ips` crash report and correlates binary UUIDs + slices against parsed Mach-O reports.
    func correlateCrashReport(ipsURL: URL, machOReports: [MachOBinaryReport]) async {
        let didStartScope = ipsURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope { ipsURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                let data = try Data(contentsOf: ipsURL)
                return try DSYMAndFirmwareAnalyzer.matchCrashReport(ipsData: data, machOReports: machOReports)
            }.value
            dSYMCorrelation = report
            let matchedCount = report.matches.filter(\.isMatched).count
            lastStatusMessage = "Correlated crash report: \(matchedCount)/\(report.matches.count) image UUID(s) matched."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Compares two read-only IPSW `BuildManifest.plist` files across product types, boards, and components.
    func compareFirmwareManifests(baselineURL: URL, candidateURL: URL) async {
        let baseScope = baselineURL.startAccessingSecurityScopedResource()
        let candScope = candidateURL.startAccessingSecurityScopedResource()
        defer {
            if baseScope { baselineURL.stopAccessingSecurityScopedResource() }
            if candScope { candidateURL.stopAccessingSecurityScopedResource() }
        }
        do {
            let comparison = try await Task.detached(priority: .userInitiated) {
                let baseSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(url: baselineURL)
                let candSummary = try DSYMAndFirmwareAnalyzer.parseFirmwareManifest(url: candidateURL)
                return DSYMAndFirmwareAnalyzer.compareFirmwareManifests(baseline: baseSummary, candidate: candSummary)
            }.value
            firmwareComparison = comparison
            lastStatusMessage = "Compared read-only firmware manifests (\(comparison.componentDeltas.count) component delta(s))."
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func cancelInFlightInspectorTasks() {
        activeEvidenceSearchTask?.cancel()
        activeEvidenceSearchTask = nil
        activeHexLoadTask?.cancel()
        activeHexLoadTask = nil
        activePatternSearchTask?.cancel()
        activePatternSearchTask = nil
        activeEditorDiffTask?.cancel()
        activeEditorDiffTask = nil
    }
}
