import Foundation
import Observation
import RivetAgent
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench

/// Drives all 7 live inspector domains: Evidence Search, Hex & Binary Patch, Source Editor / Diff /
/// Checkpoints / Local Git, Build Preflight & SDKs, Environment Planner & Leases, Multi-Session
/// User Terminal, and dSYM/IPS + Firmware Manifest Comparison.
@MainActor
@Observable
final class InspectorViewModel {
    var selection: InspectorSelection?

    // Evidence Search (SQLite FTS5 + streaming JSONL fallback)
    var evidenceSearchQuery: String = ""
    var evidenceSearchScope: EvidenceScope = .symbol
    var evidenceSearchFilterByScope: Bool = false
    var evidenceSearchResults: [EvidenceRecord] = []
    var evidenceUsedFallback: Bool = false
    var evidenceTotalMatches: Int = 0

    // Hex Viewer & Reversible Scratch Binary Patching
    var hexRelativePath: String = ""
    var hexOffset: UInt64 = 0
    var hexIncludeARM64: Bool = true
    var hexPage: HexPage?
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
        boundLayout = layout
        boundProjectNetworkOptOut = networkOptOut
        lastError = nil
        lastStatusMessage = nil
        evidenceSearchResults = []
        evidenceTotalMatches = 0
        evidenceUsedFallback = false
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

    // MARK: - Evidence Search (FTS5 + Streaming JSONL Fallback)

    /// Queries the workspace's indexed `Evidence/<digest>/<parserVersion>/` store.
    func searchEvidence(artifactDigest: String, useScopeFilter: Bool? = nil) async {
        guard let layout = boundLayout else { return }
        guard SafePath.isSafeSingleComponent(artifactDigest) else {
            lastError = "Invalid artifact digest for evidence search."
            return
        }

        let queryText = evidenceSearchQuery
        let applyScope = useScopeFilter ?? evidenceSearchFilterByScope
        let scope: EvidenceScope? = applyScope ? evidenceSearchScope : nil
        let parserSlug = SafePath.sanitizedSlug(RivetAnalysisConstants.parserVersion, fallback: "v1")

        do {
            let page = try await Task.detached(priority: .userInitiated) {
                let indexDir = try SafePath.resolve(
                    relativePath: "\(WorkspaceFolder.evidence.rawValue)/\(artifactDigest)/\(parserSlug)",
                    inside: layout.rootURL
                )
                let index = EvidenceSearchIndex(directoryURL: indexDir)
                let query = EvidenceSearchQuery(text: queryText, scope: scope, limit: 100, offset: 0)
                return try index.search(query)
            }.value

            evidenceSearchResults = page.records
            evidenceTotalMatches = page.totalMatches
            evidenceUsedFallback = page.usedJSONLFallback
            lastError = nil
        } catch {
            evidenceSearchResults = []
            evidenceTotalMatches = 0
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
            if didStartScope {
                ipsURL.stopAccessingSecurityScopedResource()
            }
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
}
