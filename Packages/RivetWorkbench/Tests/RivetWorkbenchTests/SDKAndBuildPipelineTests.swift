import Foundation
import os
import RivetCore
import RivetWorkbench
import Testing

@Suite("SDKManager, BuildPipelineEngine, and MathLibraryProofFixture")
struct SDKAndBuildPipelineTests {
    private func makeTempDirectory(prefix: String = "rivet-sdk-build-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url, options: [.atomic])
    }

    @Test("Stages and installs SDK atomically, retains .previous, and rolls back on digest mismatch")
    func sdkAtomicInstallAndRollbackOnDigestMismatch() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sdksRoot = tempRoot.appendingPathComponent("SDKs", isDirectory: true)
        let v1Source = tempRoot.appendingPathComponent("SourceSDK-v1", isDirectory: true)
        try writeText("SDK_VERSION=1.0\n", to: v1Source.appendingPathComponent("SDKSettings.plist"))
        let v1Hash = try StreamingHasher.sha256Hex(ofDirectoryAt: v1Source)

        let manager = SDKManager(sdksRootURL: sdksRoot)
        let phases = OSAllocatedUnfairLock<[SDKStagePhase]>(initialState: [])

        let v1Manifest = SDKManifestInput(
            id: "swift-ios-27",
            name: "iPhoneOS27.0.sdk",
            platform: "iOS",
            version: "27.0",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            provenance: "authorized-user-import",
            expectedSHA256: v1Hash,
            compilerPairing: "swift-6.0"
        )
        let installedV1 = try manager.stageAndInstallImportedSDK(from: v1Source, manifest: v1Manifest) { phase in
            phases.withLock { $0.append(phase) }
        }
        #expect(installedV1.sha256 == v1Hash)
        #expect(installedV1.isActive)
        #expect(phases.withLock { $0 } == [.validatingManifest, .staging, .verifyingDigest, .swappingAtomically, .installed])

        // Attempt upgrade with a bad digest: previous v1 SDK must stay active and intact!
        let badSource = tempRoot.appendingPathComponent("SourceSDK-v2-corrupt", isDirectory: true)
        try writeText("SDK_VERSION=2.0-CORRUPT\n", to: badSource.appendingPathComponent("SDKSettings.plist"))

        let failedPhases = OSAllocatedUnfairLock<[SDKStagePhase]>(initialState: [])
        let badManifest = SDKManifestInput(
            id: "swift-ios-27",
            name: "iPhoneOS27.0.sdk",
            platform: "iOS",
            version: "27.1",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            provenance: "authorized-user-import",
            expectedSHA256: String(repeating: "a", count: 64),
            compilerPairing: "swift-6.0"
        )

        #expect(throws: RivetWorkbenchError.self) {
            _ = try manager.stageAndInstallImportedSDK(from: badSource, manifest: badManifest) { phase in
                failedPhases.withLock { $0.append(phase) }
            }
        }
        #expect(failedPhases.withLock { $0.last } == .rolledBack)

        // Verify previous working v1 SDK is still active and byte-identical on disk.
        let discoveredAfterFailure = try manager.discoverInstalledSDKs()
        #expect(discoveredAfterFailure.count == 1)
        #expect(discoveredAfterFailure[0].version == "27.0")
        #expect(discoveredAfterFailure[0].sha256 == v1Hash)
        let activeOnDiskHash = try StreamingHasher.sha256Hex(ofDirectoryAt: URL(fileURLWithPath: discoveredAfterFailure[0].installedPath))
        #expect(activeOnDiskHash == v1Hash)

        // Valid upgrade to v2 retains v1 in .previous and allows explicit rollback.
        let v2Source = tempRoot.appendingPathComponent("SourceSDK-v2", isDirectory: true)
        try writeText("SDK_VERSION=2.0\n", to: v2Source.appendingPathComponent("SDKSettings.plist"))
        let v2Hash = try StreamingHasher.sha256Hex(ofDirectoryAt: v2Source)

        let v2Manifest = SDKManifestInput(
            id: "swift-ios-27",
            name: "iPhoneOS27.0.sdk",
            platform: "iOS",
            version: "27.1",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            provenance: "authorized-user-import",
            expectedSHA256: v2Hash,
            compilerPairing: "swift-6.1"
        )
        let installedV2 = try manager.stageAndInstallImportedSDK(from: v2Source, manifest: v2Manifest)
        #expect(installedV2.version == "27.1")

        let previousPath = sdksRoot.appendingPathComponent(".previous/swift-ios-27")
        #expect(FileManager.default.fileExists(atPath: previousPath.path))

        let rolledBackRecord = try #require(try manager.rollbackToPreviousSDK(id: "swift-ios-27"))
        #expect(rolledBackRecord.version == "27.0")
        #expect(try StreamingHasher.sha256Hex(ofDirectoryAt: URL(fileURLWithPath: rolledBackRecord.installedPath)) == v1Hash)
    }

    @Test("Refuses proprietary Apple SDK bundling/redistribution")
    func refusesProprietaryAppleSDKRedistribution() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sdksRoot = tempRoot.appendingPathComponent("SDKs", isDirectory: true)
        let sdkDir = tempRoot.appendingPathComponent("FakeAppleSDK", isDirectory: true)
        try writeText("stub\n", to: sdkDir.appendingPathComponent("stub.txt"))
        let digest = try StreamingHasher.sha256Hex(ofDirectoryAt: sdkDir)

        let manager = SDKManager(sdksRootURL: sdksRoot)
        let bundledManifest = SDKManifestInput(
            id: "bundled-ios",
            name: "iPhoneOS.sdk",
            platform: "iOS",
            version: "27.0",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            provenance: "bundled-apple-sdk",
            expectedSHA256: digest,
            compilerPairing: "swift-6.0"
        )

        #expect(throws: RivetWorkbenchError.self) {
            _ = try manager.stageAndInstallImportedSDK(from: sdkDir, manifest: bundledManifest)
        }
    }

    @Test("Parses real Swift and Clang compiler diagnostics accurately")
    func parsesRealCompilerDiagnostics() {
        let compilerLog = """
        Building for debugging...
        Sources/RivetMath/RivetMath.swift:42:13: error: cannot find 'rivetDivide' in scope
        Sources/RivetMath/RivetMath.swift:18:5: warning: immutable value 'unused' was never used
        Sources/RivetMath/RivetMath.swift:12:1: note: did you mean 'rivetAdd'?
        Sources/Bridge/helper.c:77: error: implicit declaration of function 'missing_fn': check headers
        Build failed with 2 errors.
        """

        let diagnostics = BuildPipelineEngine.parseCompilerDiagnostics(from: compilerLog)
        #expect(diagnostics.count == 4)

        #expect(diagnostics[0].filePath == "Sources/RivetMath/RivetMath.swift")
        #expect(diagnostics[0].line == 42)
        #expect(diagnostics[0].column == 13)
        #expect(diagnostics[0].severity == .error)
        #expect(diagnostics[0].message == "cannot find 'rivetDivide' in scope")

        #expect(diagnostics[1].severity == .warning)
        #expect(diagnostics[1].line == 18)
        #expect(diagnostics[1].column == 5)

        #expect(diagnostics[2].severity == .note)
        #expect(diagnostics[2].line == 12)

        #expect(diagnostics[3].filePath == "Sources/Bridge/helper.c")
        #expect(diagnostics[3].line == 77)
        #expect(diagnostics[3].column == 0)
        #expect(diagnostics[3].message == "implicit declaration of function 'missing_fn': check headers")
    }

    @Test("Reports blocked prerequisites honestly, rejects Linux .so for iOS .dylib, and labels remote builds")
    func preflightHonestyAndPlatformGuards() {
        let iosDylibSpec = BuildConfigurationSpec(
            targetKind: .dynamicLibrary,
            languages: ["Swift"],
            sdkName: "iPhoneOS27.0.sdk",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .debug,
            signingState: "ad-hoc",
            executionLocation: .localNative,
            dependencyLockSummary: ["RivetMath 1.0.0"]
        )

        // 1. Missing SDK must be blocked (never faked as passed).
        let noSDKPlan = BuildPipelineEngine.preflightPlan(
            for: iosDylibSpec,
            installedSDKs: [],
            hasLocalCompilerToolchain: true
        )
        #expect(!noSDKPlan.isRemote)
        #expect(noSDKPlan.outputDigest == nil)
        #expect(noSDKPlan.stages.map(\.stage) == [.compile, .link, .package, .sign, .launch, .test])
        #expect(noSDKPlan.stages[0].status == .blocked)
        #expect(noSDKPlan.stages[0].detail.contains("Missing verified SDK"))

        // 2. Installed SDK but missing local compiler toolchain must still block compile honestly.
        let validIOSSDK = InstalledSDKRecord(
            id: "ios27",
            name: "iPhoneOS27.0.sdk",
            platform: "iOS",
            version: "27.0",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            provenance: "authorized-user-import",
            sha256: String(repeating: "f", count: 64),
            installedPath: "/tmp/ios27",
            byteSize: 1024,
            compilerPairing: "swift-6.0",
            installedAt: Date(timeIntervalSince1970: 1_700_000_000),
            isActive: true
        )
        let noCompilerPlan = BuildPipelineEngine.preflightPlan(
            for: iosDylibSpec,
            installedSDKs: [validIOSSDK],
            hasLocalCompilerToolchain: false
        )
        #expect(noCompilerPlan.stages[0].status == .blocked)
        #expect(noCompilerPlan.stages[0].detail.contains("compiler toolchain"))

        // 3. Linux guest / Linux .so cannot stand in for an iOS .dylib.
        let linuxForIOSSpec = BuildConfigurationSpec(
            targetKind: .dynamicLibrary,
            languages: ["Swift"],
            sdkName: "LinuxARM64.sdk",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .debug,
            signingState: "unsigned",
            executionLocation: .linuxGuest,
            dependencyLockSummary: []
        )
        let mismatchPlan = BuildPipelineEngine.preflightPlan(
            for: linuxForIOSSpec,
            installedSDKs: [],
            hasLocalCompilerToolchain: true
        )
        #expect(mismatchPlan.stages[0].status == .blocked)
        #expect(mismatchPlan.stages[0].detail.contains(".so"))

        let artifactRejection = BuildPipelineEngine.validateArtifactCompatibility(
            targetKind: .dynamicLibrary,
            targetTriple: "arm64-apple-ios27.0",
            artifactFilename: "libRivetMath.so"
        )
        #expect(artifactRejection != nil)

        // 4. Remote builds are explicitly flagged with isRemote == true and never claim local pass.
        let remoteSpec = BuildConfigurationSpec(
            targetKind: .swiftUIApp,
            languages: ["Swift"],
            sdkName: "iPhoneOS27.0.sdk",
            architecture: "arm64",
            targetTriple: "arm64-apple-ios27.0",
            minimumOS: "27.0",
            configuration: .release,
            signingState: "handoff-to-vela",
            executionLocation: .remoteRunner,
            dependencyLockSummary: []
        )
        let remotePlan = BuildPipelineEngine.preflightPlan(
            for: remoteSpec,
            installedSDKs: [],
            hasLocalCompilerToolchain: false
        )
        #expect(remotePlan.isRemote)
        #expect(remotePlan.outputDigest == nil)
        #expect(remotePlan.stages.allSatisfy { $0.status == .pendingDevice })
        #expect(remotePlan.logText.contains("[REMOTE]"))
    }

    @Test("Generates owned RivetMath proof workspace and Mach-O dylib fixture with fixed-size version label")
    func generatesMathLibraryProofFixture() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let bundle = try MathLibraryProofFixture.generate(in: tempRoot)
        #expect(bundle.versionLabel == "RIVET_MATH_VER=1.0.0")
        #expect(bundle.dylibSHA256.count == 64)
        #expect(BoundedFileReader.isMachOFile(at: bundle.dylibFixtureURL))

        let mathSource = try String(contentsOf: bundle.mathSourceURL, encoding: .utf8)
        #expect(mathSource.contains("public func rivetAdd"))
        #expect(mathSource.contains("public func rivetScale"))

        let harnessSource = try String(contentsOf: bundle.harnessSourceURL, encoding: .utf8)
        #expect(harnessSource.contains("import RivetMath"))
        #expect(harnessSource.contains("rivetAdd(20, 22)"))

        let reader = try BoundedFileReader(url: bundle.dylibFixtureURL)
        let labelBytes = try reader.readData(
            offset: bundle.versionLabelFileOffset,
            count: bundle.versionLabel.utf8.count
        )
        #expect(String(decoding: labelBytes, as: UTF8.self) == "RIVET_MATH_VER=1.0.0")
    }
}
