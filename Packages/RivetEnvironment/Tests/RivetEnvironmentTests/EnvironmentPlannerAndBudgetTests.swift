import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("Environment Planner & Storage Budget Tests")
struct EnvironmentPlannerAndBudgetTests {
    private static let mib: UInt64 = 1_048_576

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetEnv-Planner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Static metadata analysis selects native iOS workspace with zero downloads")
    func staticAnalysisSelectsNativeWorkspace() {
        let planner = EnvironmentPlanner()
        let decision = planner.plan(requirement: .staticMetadataAnalysis)

        #expect(decision.selectedBackend == .nativeIOSWorkspace)
        #expect(decision.requiresNetwork == false)
        #expect(decision.requiredDownloadBytes == nil)
        #expect(decision.pinnedImage == nil)
        #expect(decision.canProceed)
        #expect(!decision.oneSentenceRationale.isEmpty)
        #expect(decision.oneSentenceRationale.filter { $0 == "." }.count == 1)
    }

    @Test("Linux tooling selects disposable ARM64 Linux and reuses cached base without download")
    func linuxToolingSelectionAndCachedBaseReuse() {
        let planner = EnvironmentPlanner()
        let freshDecision = planner.plan(
            requirement: .linuxTooling(packages: ["python3"], requiresNetwork: false),
            context: EnvironmentPlanContext(availableDiskBytes: 4 * 1_073_741_824, networkAllowed: true)
        )

        #expect(freshDecision.selectedBackend == .disposableARM64Linux)
        #expect(freshDecision.canProceed)
        #expect(freshDecision.pinnedImage?.architecture == "arm64")
        #expect(freshDecision.pinnedImage?.deviceVerificationStatus == "Pending on physical iPhone & iPad")
        #expect((freshDecision.requiredDownloadBytes ?? 0) > 0)
        #expect(freshDecision.requiresNetwork == true)

        let cachedDigest = freshDecision.pinnedImage?.expectedSHA256 ?? ""
        let cachedDecision = planner.plan(
            requirement: .linuxTooling(packages: ["python3"], requiresNetwork: false),
            context: EnvironmentPlanContext(
                availableDiskBytes: 4 * 1_073_741_824,
                networkAllowed: false,
                cachedBaseImageDigests: [cachedDigest]
            )
        )

        #expect(cachedDecision.selectedBackend == .disposableARM64Linux)
        #expect(cachedDecision.canProceed)
        #expect(cachedDecision.requiresNetwork == false)
        #expect(cachedDecision.requiredDownloadBytes == nil)
    }

    @Test("Apple target build never lets Linux stand in and requires explicit remote approval")
    func appleTargetBuildRouting() {
        let planner = EnvironmentPlanner()

        // 1. Proven local Apple toolchain -> native workspace
        let localDecision = planner.plan(
            requirement: .appleTargetBuild(hasLocalToolchain: true, hasRemoteRunner: false)
        )
        #expect(localDecision.selectedBackend == .nativeIOSWorkspace)
        #expect(localDecision.canProceed)
        #expect(localDecision.requiresNetwork == false)

        // 2. No local toolchain, remote exists but NOT explicitly approved -> blocked, never Linux or unapproved remote
        let unapprovedRemote = planner.plan(
            requirement: .appleTargetBuild(hasLocalToolchain: false, hasRemoteRunner: true),
            context: EnvironmentPlanContext(remoteRunnerConfiguredAndApproved: false)
        )
        #expect(unapprovedRemote.selectedBackend != .disposableARM64Linux)
        #expect(unapprovedRemote.selectedBackend != .optionalRemoteRunner)
        #expect(!unapprovedRemote.canProceed)
        #expect(!unapprovedRemote.blockers.isEmpty)

        // 3. No local toolchain, remote explicitly configured & approved -> optional remote runner
        let approvedRemote = planner.plan(
            requirement: .appleTargetBuild(hasLocalToolchain: false, hasRemoteRunner: true),
            context: EnvironmentPlanContext(
                networkAllowed: true,
                remoteRunnerConfiguredAndApproved: true
            )
        )
        #expect(approvedRemote.selectedBackend == .optionalRemoteRunner)
        #expect(approvedRemote.requiresNetwork == true)
        #expect(approvedRemote.canProceed)

        // 4. No local toolchain and no remote runner -> blocked, never Linux
        let missingTarget = planner.plan(
            requirement: .appleTargetBuild(hasLocalToolchain: false, hasRemoteRunner: false)
        )
        #expect(missingTarget.selectedBackend == .nativeIOSWorkspace)
        #expect(!missingTarget.canProceed)
    }

    @Test("Firmware metadata comparison uses read-only native workspace and discloses full archive fallback")
    func firmwareComparisonRouting() {
        let planner = EnvironmentPlanner()

        let partial = planner.plan(
            requirement: .firmwareMetadataComparison,
            context: EnvironmentPlanContext(
                supportsPartialFirmwareFetch: true,
                firmwareComponentBytes: 12 * Self.mib
            )
        )
        #expect(partial.selectedBackend == .nativeIOSWorkspace)
        #expect(partial.requiredDownloadBytes == 12 * Self.mib)
        #expect(partial.canProceed)

        let undisclosedFallback = planner.plan(
            requirement: .firmwareMetadataComparison,
            context: EnvironmentPlanContext(
                supportsPartialFirmwareFetch: false,
                firmwareFullArchiveBytes: nil
            )
        )
        #expect(undisclosedFallback.selectedBackend == .nativeIOSWorkspace)
        #expect(!undisclosedFallback.canProceed)
    }

    @Test("Peak demand formula matches AGENT-OS.md 2,600 MiB illustrative example exactly")
    func peakDemandMatchesAgentOSExample() {
        let input = StorageBudgetInput(
            remainingDownloadBytes: 300 * Self.mib,
            expandedStagingBytes: 900 * Self.mib,
            privateCopyBytes: 900 * Self.mib,
            writeGrowthBytes: 200 * Self.mib,
            cloneFallbackPossible: true,
            outputStagingBytes: 100 * Self.mib,
            safetyReserveBytes: 200 * Self.mib,
            overlappingJobsReservedBytes: 0
        )

        let breakdown = StorageBudgetCalculator.calculatePeakDemand(input)
        #expect(breakdown.peakBytes == 2_600 * Self.mib)
        #expect(breakdown.includesFullCopyFallback == true)
        #expect(breakdown.privateCopyOrWriteGrowthBytes == 1_100 * Self.mib)
        #expect(breakdown.didOverflow == false)

        // Verify overlapping jobs are added into peak demand.
        let overlapped = StorageBudgetInput(
            remainingDownloadBytes: 300 * Self.mib,
            expandedStagingBytes: 900 * Self.mib,
            privateCopyBytes: 900 * Self.mib,
            writeGrowthBytes: 200 * Self.mib,
            cloneFallbackPossible: true,
            outputStagingBytes: 100 * Self.mib,
            safetyReserveBytes: 200 * Self.mib,
            overlappingJobsReservedBytes: 400 * Self.mib
        )
        #expect(StorageBudgetCalculator.calculatePeakDemand(overlapped).peakBytes == 3_000 * Self.mib)
    }

    @Test("Low-disk preflight refuses provisioning with exact shortfall and planner records blocker")
    func lowDiskRefusal() {
        let input = StorageBudgetInput(
            remainingDownloadBytes: 300 * Self.mib,
            expandedStagingBytes: 900 * Self.mib,
            privateCopyBytes: 900 * Self.mib,
            writeGrowthBytes: 200 * Self.mib,
            cloneFallbackPossible: true,
            outputStagingBytes: 100 * Self.mib,
            safetyReserveBytes: 200 * Self.mib
        )

        let (breakdown, verdict) = StorageBudgetCalculator.evaluatePreflight(
            input: input,
            availableVolumeBytes: 2_000 * Self.mib
        )
        #expect(breakdown.peakBytes == 2_600 * Self.mib)
        if case .insufficient(let shortfall, let recommendation) = verdict {
            #expect(shortfall == 600 * Self.mib)
            #expect(recommendation.contains("600 MiB"))
        } else {
            Issue.record("Expected insufficient storage verdict when available < peak.")
        }

        let planner = EnvironmentPlanner()
        let lowDiskPlan = planner.plan(
            requirement: .linuxTooling(packages: ["jq"], requiresNetwork: false),
            context: EnvironmentPlanContext(availableDiskBytes: 64 * Self.mib, networkAllowed: true)
        )
        #expect(!lowDiskPlan.canProceed)
        #expect(lowDiskPlan.blockers.contains { $0.localizedCaseInsensitiveContains("disk") })
    }

    @Test("Storage delta report distinguishes logical, allocated, and observed delta as estimates")
    func storageDeltaReportHonesty() {
        let before = StorageMeasurement(
            logicalBytes: 1_000_000,
            allocatedBytes: 1_048_576,
            volumeAvailableBytes: 50_000_000_000,
            isEstimate: true
        )
        let after = StorageMeasurement(
            logicalBytes: 0,
            allocatedBytes: 0,
            volumeAvailableBytes: 50_000_262_144,
            isEstimate: true
        )

        let report = StorageBudgetCalculator.computeDeltaReport(
            before: before,
            after: after,
            sharedReferencesRemaining: 1
        )
        #expect(report.isEstimate == true)
        #expect(report.logicalBytes == 0)
        #expect(report.allocatedBytes == 0)
        #expect(report.observedVolumeDeltaBytes == 262_144)
        #expect(report.sharedReferencesRemaining == 1)
        #expect(report.explanation.localizedCaseInsensitiveContains("shared"))
    }

    @Test("Missing image hash or unavailable pinned package is always a blocker without substitution")
    func missingHashAndPinnedPackageBlockers() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let archiveURL = root.appendingPathComponent("rootfs.tar.gz")
        let payload = Data("verified-arm64-rootfs-bytes".utf8)
        try payload.write(to: archiveURL)
        let realDigest = StreamingHasher.sha256Hex(of: payload)

        // Matching hash passes
        let verified = LinuxImageCatalog.verifyImageDigest(at: archiveURL, expected: realDigest)
        #expect(verified == .verified(sha256: realDigest, byteCount: UInt64(payload.count)))

        // Empty/missing hash is blocked
        let missingHash = LinuxImageCatalog.verifyImageDigest(at: archiveURL, expected: "")
        #expect(!missingHash.isVerified)

        // Wrong hash is blocked
        let wrongHash = LinuxImageCatalog.verifyImageDigest(
            at: archiveURL,
            expected: String(repeating: "a", count: 64)
        )
        #expect(!wrongHash.isVerified)

        // Planner with an unhashed catalog entry records a blocker and refuses substitution
        let unhashedImage = VerifiedLinuxImage(
            id: "alpine-unhashed",
            distributionName: "Alpine",
            release: "3.21",
            architecture: "arm64",
            sourceURL: URL(fileURLWithPath: "/alpine.tar.gz"),
            expectedSHA256: "",
            downloadBytes: 4 * Self.mib,
            expandedBytes: 32 * Self.mib
        )
        let customPlanner = EnvironmentPlanner(catalog: LinuxImageCatalog(images: [unhashedImage]))
        let decision = customPlanner.plan(
            requirement: .linuxTooling(packages: ["python3"], requiresNetwork: false),
            context: EnvironmentPlanContext(
                availableDiskBytes: 4 * 1_073_741_824,
                pinnedPackageVersions: ["python3": "latest"]
            )
        )
        #expect(!decision.canProceed)
        #expect(decision.pinnedImage == nil)
        #expect(decision.blockers.count >= 2)
    }
}
