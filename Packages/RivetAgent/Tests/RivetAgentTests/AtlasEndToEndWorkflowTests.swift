import Foundation
import RivetAgent
import RivetAnalysis
import RivetCore
import RivetEnvironment
import RivetWorkbench
import Testing

@Suite("Atlas End-to-End Acceptance Workflow & Typed Tools Tests")
struct AtlasEndToEndWorkflowTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Full offline Atlas Build 48 -> 49 investigation measures growth, links evidence, diffs/restores checkpoint, and exports report")
    func fullAtlasEndToEndWorkflow() async throws {
        let rootDir = try makeTempDir(prefix: "rivet-atlas-e2e")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fixtureDir = rootDir.appendingPathComponent("Fixtures", isDirectory: true)
        let fixture = try AtlasFixtureBuilder.generate(in: fixtureDir)

        let workspaceDir = rootDir.appendingPathComponent("Workspace", isDirectory: true)
        let workspace = ProjectWorkspaceLayout(rootURL: workspaceDir, projectID: "atlas")
        try workspace.ensureStructure()
        try AtlasFixtureBuilder.writeSourceTree(at: workspace.url(for: .source))

        let preEditSourceHash = try StreamingHasher.sha256Hex(ofDirectoryAt: workspace.url(for: .source))

        let workflow = AtlasInvestigationWorkflow()
        let result = try await workflow.run(
            workspace: workspace,
            baselineArchiveURL: fixture.build48IPAURL,
            candidateArchiveURL: fixture.build49IPAURL,
            mode: .build,
            applyFixToWorkingCopy: true
        )

        // 1. Originals fingerprinted and immutable
        #expect(result.baselineOriginal.digest == fixture.build48SHA256)
        #expect(result.candidateOriginal.digest == fixture.build49SHA256)
        #expect(!result.versionResolution.isAmbiguous)

        // 2. FTS5 evidence indexes built for both builds
        #expect(result.baselineEvidenceCount > 0)
        #expect(result.candidateEvidenceCount > 0)
        #expect(!result.keyEvidenceLinks.isEmpty)

        // 3. Measured compressed AND expanded growth + resource/section/dependency/symbol deltas
        #expect(result.comparison.sizeDelta.compressedDeltaBytes > 0)
        #expect(result.comparison.sizeDelta.expandedDeltaBytes > 0)
        #expect(result.comparison.sizeDelta.certainty == .observed)
        #expect(result.comparison.resourceDeltas.contains {
            $0.relativePath.contains("DebugSymbolsBlob.bin") && $0.changeKind == .added
        })
        #expect(!result.comparison.sectionDeltas.isEmpty)
        #expect(!result.comparison.dependencyDeltas.isEmpty)
        #expect(!result.comparison.symbolDeltas.isEmpty)

        // 4. Checkpoint, focused diff, working copy edit & byte-identical restore
        let proposedFix = try #require(result.proposedFix)
        #expect(proposedFix.appliedInWorkingCopy == true)
        #expect(proposedFix.diff.addedLines == 1)
        #expect(proposedFix.diff.removedLines == 1)
        #expect(proposedFix.diff.unifiedText.contains("embedDebugSymbolsBlob = false"))
        #expect(proposedFix.originalSHA256 != proposedFix.patchedSHA256)

        let configURL = try SafePath.resolve(relativePath: proposedFix.relativePath, inside: workspace.rootURL)
        let editedConfig = try String(contentsOf: configURL, encoding: .utf8)
        #expect(editedConfig.contains("embedDebugSymbolsBlob = false"))

        // Byte-identical checkpoint restore brings Source/ back to exact pre-edit tree SHA-256!
        let restoreReceipt = try workflow.restoreCheckpoint(workspace: workspace, checkpoint: proposedFix.checkpoint)
        #expect(restoreReceipt.isByteIdentical == true)
        #expect(restoreReceipt.restoredTreeSHA256 == preEditSourceHash)
        let restoredConfig = try String(contentsOf: configURL, encoding: .utf8)
        #expect(restoredConfig.contains("embedDebugSymbolsBlob = true"))

        // 5. Honest build preflight, math proof verification & reproducible report export
        let compileStage = try #require(result.buildPreflight.stages.first { $0.stage == .compile })
        #expect(compileStage.status == .blocked)
        #expect(result.mathProofCheck.verifiedMachOHeader == true)
        #expect(result.mathProofCheck.versionLabel == MathLibraryProofFixture.defaultVersionLabel)

        #expect(FileManager.default.fileExists(atPath: result.reportMarkdownPath))
        #expect(FileManager.default.fileExists(atPath: result.reportEvidenceJSONLPath))
        #expect(FileManager.default.fileExists(atPath: result.reportManifestPath))

        let manifestData = try Data(contentsOf: URL(fileURLWithPath: result.reportManifestPath))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(ReportManifest.self, from: manifestData)
        #expect(manifest.inputArtifacts.map(\.sha256).contains(fixture.build48SHA256))
        #expect(manifest.inputArtifacts.map(\.sha256).contains(fixture.build49SHA256))

        // 6. Durable task persisted in Sessions/tasks/<taskID>.json with 5 unique verified steps
        #expect(result.task.status == .verified)
        #expect(result.task.steps.count == 5)
        #expect(result.task.steps.allSatisfy { $0.status == .verified })
        #expect(result.availableActions.contains("Keep Change"))
        #expect(result.availableActions.contains("Restore"))
        #expect(result.availableActions.contains("Export Report"))

        let persistedStore = DurableTaskStore(workspace: workspace)
        let reloaded = try await persistedStore.loadTask(id: result.task.id)
        #expect(reloaded.id == result.task.id)
        #expect(reloaded.checkpointID == proposedFix.checkpoint.id)
    }

    @Test("Atlas workflow handles absent Source/ honestly without fabricating a source fix")
    func atlasWorkflowWhenSourceAbsent() async throws {
        let rootDir = try makeTempDir(prefix: "rivet-atlas-nosource")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fixture = try AtlasFixtureBuilder.generate(in: rootDir.appendingPathComponent("Fixtures", isDirectory: true))
        let workspace = ProjectWorkspaceLayout(
            rootURL: rootDir.appendingPathComponent("Workspace", isDirectory: true),
            projectID: "atlas-binary-only"
        )
        try workspace.ensureStructure()

        let result = try await AtlasInvestigationWorkflow().run(
            workspace: workspace,
            baselineArchiveURL: fixture.build48IPAURL,
            candidateArchiveURL: fixture.build49IPAURL,
            mode: .inspect
        )

        #expect(result.proposedFix == nil)
        #expect(result.comparison.sizeDelta.expandedDeltaBytes > 0)
        #expect(FileManager.default.fileExists(atPath: result.reportMarkdownPath))
        #expect(result.availableActions.contains("Export Report"))
    }

    @Test("DeterministicToolExecutor runs real binary patch, environment plan, agent terminal, and Vela handoff tools")
    func deterministicToolExecutorEndToEndTools() async throws {
        let rootDir = try makeTempDir(prefix: "rivet-tools-exec")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let workspace = ProjectWorkspaceLayout(rootURL: rootDir.appendingPathComponent("Workspace", isDirectory: true), projectID: "math-tools")
        try workspace.ensureStructure()

        let mathProofDir = try SafePath.resolve(relativePath: "Builds/MathProof", inside: workspace.rootURL)
        let mathFixture = try MathLibraryProofFixture.generate(in: mathProofDir)

        let scope = TaskAuthorizationScope(
            taskID: "task-tools-e2e",
            projectID: workspace.projectID,
            mode: .build
        )
        let context = ToolExecutionContext(
            workspace: workspace,
            taskID: "task-tools-e2e",
            scope: scope
        )
        let executor = DeterministicToolExecutor()

        // 1. Hex page inspection
        let hexResult = await executor.execute(
            toolName: "workbench.hex_page",
            arguments: [
                "relativePath": "Builds/MathProof/Builds/libRivetMath.dylib",
                "offset": String(mathFixture.versionLabelFileOffset),
                "length": "64"
            ],
            context: context
        )
        #expect(hexResult.succeeded == true)
        #expect(!hexResult.evidenceCoordinates.isEmpty)

        // 2. Patch preview + scratch apply + byte-identical restore
        let expectedHex = Data(MathLibraryProofFixture.defaultVersionLabel.utf8)
            .map { String(format: "%02x", $0) }.joined()
        let replacementHex = Data(MathLibraryProofFixture.samplePatchedVersionLabel.utf8)
            .map { String(format: "%02x", $0) }.joined()

        let previewResult = await executor.execute(
            toolName: "workbench.patch_preview",
            arguments: [
                "relativePath": "Builds/MathProof/Builds/libRivetMath.dylib",
                "fileOffset": String(mathFixture.versionLabelFileOffset),
                "expectedHex": expectedHex,
                "replacementHex": replacementHex,
                "expectedSHA256": mathFixture.dylibSHA256
            ],
            context: context
        )
        #expect(previewResult.succeeded == true)
        #expect(previewResult.structuredJSON.contains("\"isValid\":true"))

        let applyResult = await executor.execute(
            toolName: "workbench.patch_apply_scratch",
            arguments: [
                "sourcePath": "Builds/MathProof/Builds/libRivetMath.dylib",
                "scratchDir": "Changes/BinaryScratch",
                "fileOffset": String(mathFixture.versionLabelFileOffset),
                "expectedHex": expectedHex,
                "replacementHex": replacementHex,
                "expectedSHA256": mathFixture.dylibSHA256
            ],
            context: context
        )
        #expect(applyResult.succeeded == true)
        #expect(applyResult.structuredJSON.contains("\"verifiedAfterWrite\":true"))

        // 3. Environment planner selects smallest compatible backend
        let envResult = await executor.execute(
            toolName: "environment.plan",
            arguments: ["requirement": "staticMetadataAnalysis"],
            context: context
        )
        #expect(envResult.succeeded == true)
        #expect(envResult.structuredJSON.contains("nativeIOSWorkspace"))

        // 4. Isolated agent terminal command
        let termResult = await executor.execute(
            toolName: "terminal.run_agent_command",
            arguments: ["command": "pwd"],
            context: context
        )
        #expect(termResult.succeeded == true)

        // 5. Explicit Vela Files handoff (verified digest, zero private keys)
        let handoffResult = await executor.execute(
            toolName: "report.vela_handoff",
            arguments: [
                "artifactPath": "Builds/MathProof/Builds/libRivetMath.dylib",
                "summary": "Verified RivetMath dylib fixture",
                "outputPath": "Reports/VelaHandoff"
            ],
            context: context
        )
        #expect(handoffResult.succeeded == true)
        #expect(handoffResult.structuredJSON.contains("\"containsPrivateKeys\":false"))
        #expect(handoffResult.structuredJSON.contains(mathFixture.dylibSHA256))
    }
}
