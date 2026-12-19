import Foundation
import RivetAgent
import RivetCore
import RivetWorkbench
import SQLite3
import Testing

@Suite("Authorized RE Tools: project.notes, analysis.sqlite_query, docs.apple_lookup & arm64_patch_preset")
struct AuthorizedREToolsTests {
    private func makeWorkspace() throws -> (URL, ProjectWorkspaceLayout) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-re-tools-\(UUID().uuidString.lowercased())", isDirectory: true)
        let workspace = ProjectWorkspaceLayout(rootURL: dir, projectID: "re-tools-tests")
        try workspace.ensureStructure()
        return (dir, workspace)
    }

    private func makeScope(
        mode: AgentMode,
        projectID: String = "re-tools-tests",
        allowNetwork: Bool = false
    ) -> TaskAuthorizationScope {
        TaskAuthorizationScope(
            taskID: "task-re-tools",
            projectID: projectID,
            mode: mode,
            allowNetwork: allowNetwork
        )
    }

    private func createSampleSQLiteDB(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            throw RivetCoreError.workspaceLayoutError(path: url.path, reason: "Failed to create test SQLite DB")
        }
        defer { sqlite3_close(db) }

        let setupSQL = """
        CREATE TABLE findings (
            id INTEGER PRIMARY KEY,
            label TEXT,
            payload BLOB,
            note TEXT
        );
        INSERT INTO findings (id, label, payload, note) VALUES (1, 'entry_one', X'DEADBEEFCAFE', NULL);
        INSERT INTO findings (id, label, payload, note) VALUES (2, 'entry_two', X'01020304', 'ok');
        INSERT INTO findings (id, label, payload, note) VALUES (3, 'entry_three', X'AABB', '\(String(repeating: "Z", count: 700))');
        """
        guard sqlite3_exec(db, setupSQL, nil, nil, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw RivetCoreError.workspaceLayoutError(path: url.path, reason: msg)
        }
    }

    // MARK: - 1. project.notes + loadProjectNotesSnippet

    @Test("project.notes supports read/write/append/clear round-trip, Inspect read-only guard, and dynamic snippet loader")
    func verifiesProjectNotesRoundTripAndSnippet() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let executor = DeterministicToolExecutor()
        let buildCtx = ToolExecutionContext(workspace: workspace, taskID: "t-notes", scope: makeScope(mode: .build))
        let inspectCtx = ToolExecutionContext(workspace: workspace, taskID: "t-notes-ro", scope: makeScope(mode: .inspect))

        // Initial snippet is nil and Inspect read succeeds
        #expect(loadProjectNotesSnippet(layout: workspace) == nil)
        let initialRead = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "read"],
            context: inspectCtx
        )
        #expect(initialRead.succeeded)
        #expect(initialRead.structuredJSON.contains("\"exists\":false"))

        // Inspect mode denies writing notes
        let deniedWrite = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "write", "content": "Blocked in inspect"],
            context: inspectCtx
        )
        #expect(!deniedWrite.succeeded)
        #expect(deniedWrite.error?.code == "agent.policy.inspect-read-only")

        // Build mode write -> append -> read -> snippet -> clear
        let writeRes = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "write", "content": "# Atlas Notes\n- Verified Build 49 delta"],
            context: buildCtx
        )
        #expect(writeRes.succeeded)

        let appendRes = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "append", "content": "- Next: inspect __TEXT,__const"],
            context: buildCtx
        )
        #expect(appendRes.succeeded)

        let readRes = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "read"],
            context: inspectCtx
        )
        #expect(readRes.succeeded)
        #expect(readRes.structuredJSON.contains("Verified Build 49 delta"))
        #expect(readRes.structuredJSON.contains("inspect __TEXT,__const"))

        let snippet = try #require(loadProjectNotesSnippet(layout: workspace))
        #expect(snippet.contains("Atlas Notes"))
        #expect(snippet.contains("inspect __TEXT,__const"))

        let clearRes = await executor.execute(
            toolName: "project.notes",
            arguments: ["action": "clear"],
            context: buildCtx
        )
        #expect(clearRes.succeeded)
        #expect(loadProjectNotesSnippet(layout: workspace) == nil)
    }

    // MARK: - 2. analysis.sqlite_query

    @Test("analysis.sqlite_query reads tables/schema/rows with BLOB & cell caps and strictly blocks DDL/DML/semicolons")
    func verifiesSQLiteReadOnlyEnforcementAndInspection() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbRel = "Evidence/sample.sqlite"
        let dbURL = try SafePath.resolve(relativePath: dbRel, inside: workspace.rootURL)
        try createSampleSQLiteDB(at: dbURL)

        let executor = DeterministicToolExecutor()
        let inspectCtx = ToolExecutionContext(workspace: workspace, taskID: "t-sql", scope: makeScope(mode: .inspect))

        // 1. List tables
        let tablesRes = await executor.execute(
            toolName: "analysis.sqlite_query",
            arguments: ["relativePath": dbRel, "action": "tables"],
            context: inspectCtx
        )
        #expect(tablesRes.succeeded)
        #expect(tablesRes.structuredJSON.contains("findings"))

        // 2. Read schema filtered by table
        let schemaRes = await executor.execute(
            toolName: "analysis.sqlite_query",
            arguments: ["relativePath": dbRel, "action": "schema", "table": "findings"],
            context: inspectCtx
        )
        #expect(schemaRes.succeeded)
        #expect(schemaRes.structuredJSON.contains("CREATE TABLE findings"))

        // 3. Query with row cap + BLOB hex preview + NULL + 512-char cell truncation
        let queryRes = await executor.execute(
            toolName: "analysis.sqlite_query",
            arguments: [
                "relativePath": dbRel,
                "action": "query",
                "sql": "SELECT id, label, payload, note FROM findings ORDER BY id",
                "maxRows": "2"
            ],
            context: inspectCtx
        )
        #expect(queryRes.succeeded)
        #expect(queryRes.structuredJSON.contains("\"rowCount\":2"))
        #expect(queryRes.structuredJSON.contains("\"truncated\":true"))
        #expect(queryRes.structuredJSON.contains("0xDEADBEEFCAFE"))
        #expect(queryRes.structuredJSON.contains("\"NULL\""))

        let longCellRes = await executor.execute(
            toolName: "analysis.sqlite_query",
            arguments: [
                "relativePath": dbRel,
                "action": "query",
                "sql": "SELECT note FROM findings WHERE id = 3"
            ],
            context: inspectCtx
        )
        #expect(longCellRes.succeeded)
        #expect(longCellRes.structuredJSON.contains("...[truncated]"))

        // 4. Strictly block DDL, DML, mutating PRAGMA, and semicolons!
        let forbiddenStatements = [
            "DROP TABLE findings",
            "INSERT INTO findings (id, label) VALUES (99, 'bad')",
            "UPDATE findings SET label = 'hacked' WHERE id = 1",
            "DELETE FROM findings WHERE id = 1",
            "ALTER TABLE findings ADD COLUMN x TEXT",
            "ATTACH DATABASE '/tmp/x.db' AS x",
            "PRAGMA user_version = 42",
            "SELECT * FROM findings; DROP TABLE findings"
        ]
        for badSQL in forbiddenStatements {
            let blocked = await executor.execute(
                toolName: "analysis.sqlite_query",
                arguments: ["relativePath": dbRel, "action": "query", "sql": badSQL],
                context: inspectCtx
            )
            #expect(!blocked.succeeded)
        }

        // 5. Never creates nonexistent DB files
        let missingRel = "Evidence/does_not_exist.sqlite"
        let missingURL = try SafePath.resolve(relativePath: missingRel, inside: workspace.rootURL)
        let missingRes = await executor.execute(
            toolName: "analysis.sqlite_query",
            arguments: ["relativePath": missingRel, "action": "tables"],
            context: inspectCtx
        )
        #expect(!missingRes.succeeded)
        #expect(!FileManager.default.fileExists(atPath: missingURL.path))
    }

    // MARK: - 3. docs.apple_lookup

    @Test("docs.apple_lookup refuses when networkOptOut is enabled and converts DocC JSON to bounded <= 8 KB Markdown")
    func verifiesAppleDocsLookupOptOutAndDocCConversion() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let executor = DeterministicToolExecutor()
        let optOutCtx = ToolExecutionContext(
            workspace: workspace,
            taskID: "t-docs-optout",
            scope: makeScope(mode: .inspect, allowNetwork: true),
            projectNetworkOptOut: true
        )

        // 1. Hard-refused when projectNetworkOptOut == true
        let blocked = await executor.execute(
            toolName: "docs.apple_lookup",
            arguments: ["path": "swiftui/view"],
            context: optOutCtx
        )
        #expect(!blocked.succeeded)
        #expect(blocked.error?.code == "agent.policy.network-opt-out")

        // 2. Path normalization & SSRF/traversal rejection
        #expect(try AppleDocsLookupService.normalizePath("https://developer.apple.com/documentation/SwiftUI/View") == "swiftui/view")
        #expect(try AppleDocsLookupService.normalizePath("/documentation/foundation/urlsession.json") == "foundation/urlsession")
        #expect(throws: RivetAgentError.self) {
            _ = try AppleDocsLookupService.normalizePath("https://evil.example/documentation/swiftui/view")
        }
        #expect(throws: RivetAgentError.self) {
            _ = try AppleDocsLookupService.normalizePath("../etc/passwd")
        }

        // 3. DocC JSON -> bounded <= 8 KB Markdown conversion
        let hugeDiscussion = String(repeating: "SwiftUI renders views declaratively with value semantics. ", count: 250)
        let sampleDocC: [String: Any] = [
            "metadata": [
                "title": "View",
                "roleHeading": "Protocol",
                "platforms": [
                    ["name": "iOS", "introducedAt": "13.0"],
                    ["name": "macOS", "introducedAt": "10.15"]
                ]
            ],
            "abstract": [
                ["type": "text", "text": "A type that represents part of your app's user interface."]
            ],
            "primaryContentSections": [
                [
                    "kind": "declarations",
                    "declarations": [
                        [
                            "tokens": [
                                ["text": "protocol "],
                                ["text": "View"]
                            ]
                        ]
                    ]
                ],
                [
                    "kind": "content",
                    "content": [
                        ["type": "heading", "level": 2, "text": "Overview"],
                        ["type": "paragraph", "inlineContent": [["type": "text", "text": hugeDiscussion]]]
                    ]
                ]
            ],
            "topicSections": [
                [
                    "title": "Essentials",
                    "identifiers": ["doc://com.apple.SwiftUI/documentation/SwiftUI/View/body"]
                ]
            ],
            "references": [
                "doc://com.apple.SwiftUI/documentation/SwiftUI/View/body": [
                    "title": "body",
                    "abstract": [["type": "text", "text": "The content and behavior of the view."]]
                ]
            ]
        ]
        let docData = try JSONSerialization.data(withJSONObject: sampleDocC)
        let converted = try AppleDocsLookupService.convertDocCJSONToMarkdown(
            data: docData,
            normalizedPath: "swiftui/view",
            sourceURL: "https://developer.apple.com/tutorials/data/documentation/swiftui/view.json"
        )
        #expect(converted.title == "View")
        #expect(converted.markdown.contains("# View"))
        #expect(converted.markdown.contains("protocol View"))
        #expect(converted.markdown.contains("A type that represents part of your app's user interface."))
        #expect(converted.byteCount <= AppleDocsLookupService.maxMarkdownBytes)
        #expect(converted.truncated == true)
    }

    // MARK: - 4. workbench.arm64_patch_preset

    @Test("workbench.arm64_patch_preset enforces dry_run, expected_hex, LC_UUID, Originals block, and pre-patch checkpoint restore")
    func verifiesARM64PatchPresetAndCheckpointRestore() async throws {
        let (tempDir, workspace) = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mathProofDir = try SafePath.resolve(relativePath: "Builds/MathProof", inside: workspace.rootURL)
        let fixture = try MathLibraryProofFixture.generate(in: mathProofDir)
        let dylibRel = "Builds/MathProof/Builds/libRivetMath.dylib"
        let dylibURL = fixture.dylibFixtureURL
        let originalSHA = fixture.dylibSHA256

        // Read exact 4-byte aligned expected bytes at versionLabelFileOffset ("RIVE" = 52 49 56 45)
        let patchOffset = fixture.versionLabelFileOffset
        #expect(patchOffset.isMultiple(of: 4))
        let reader = try BoundedFileReader(url: dylibURL)
        let orig4Bytes = try reader.readData(offset: patchOffset, count: 4)
        let expectedHex = orig4Bytes.map { String(format: "%02X", $0) }.joined(separator: " ")

        let executor = DeterministicToolExecutor()
        let expCtx = ToolExecutionContext(workspace: workspace, taskID: "t-arm64", scope: makeScope(mode: .experiment))

        // 1. Originals/ is strictly refused!
        let originalsBlocked = await executor.execute(
            toolName: "workbench.arm64_patch_preset",
            arguments: [
                "relativePath": "Originals/deadbeef/Atlas",
                "fileOffset": "0",
                "preset": "nop",
                "expected_hex": "00 00 00 00",
                "dry_run": "false"
            ],
            context: expCtx
        )
        #expect(!originalsBlocked.succeeded)
        #expect(originalsBlocked.error?.code == "agent.policy.immutable-originals")

        // 2. expected_hex mismatch is strictly rejected without modifying file!
        let mismatchRes = await executor.execute(
            toolName: "workbench.arm64_patch_preset",
            arguments: [
                "relativePath": dylibRel,
                "fileOffset": String(patchOffset),
                "preset": "nop",
                "expected_hex": "FF FF FF FF",
                "dry_run": "false"
            ],
            context: expCtx
        )
        #expect(!mismatchRes.succeeded)
        #expect(try StreamingHasher.sha256Hex(ofFileAt: dylibURL) == originalSHA)

        // 3. expected_lc_uuid mismatch is rejected; matching LC_UUID succeeds in default dry_run=true!
        let badUUID = await executor.execute(
            toolName: "workbench.arm64_patch_preset",
            arguments: [
                "relativePath": dylibRel,
                "fileOffset": String(patchOffset),
                "preset": "nop",
                "expected_hex": expectedHex,
                "expected_lc_uuid": "00000000-0000-0000-0000-000000000000"
            ],
            context: expCtx
        )
        #expect(!badUUID.succeeded)

        let dryRunRes = await executor.execute(
            toolName: "workbench.arm64_patch_preset",
            arguments: [
                "relativePath": dylibRel,
                "fileOffset": String(patchOffset),
                "preset": "nop",
                "expected_hex": expectedHex,
                "expected_lc_uuid": "5249564D-0100-5000-8000-000000010000"
            ],
            context: expCtx
        )
        #expect(dryRunRes.succeeded)
        #expect(dryRunRes.structuredJSON.contains("\"dryRun\":true"))
        #expect(dryRunRes.structuredJSON.contains("\"applied\":false"))
        #expect(try StreamingHasher.sha256Hex(ofFileAt: dylibURL) == originalSHA)

        // 4. Real nop patch (dry_run=false) writes 1F 20 03 D5 and creates pre-patch checkpoint!
        let applyRes = await executor.execute(
            toolName: "workbench.arm64_patch_preset",
            arguments: [
                "relativePath": dylibRel,
                "fileOffset": String(patchOffset),
                "preset": "nop",
                "expected_hex": expectedHex,
                "expected_lc_uuid": "5249564D-0100-5000-8000-000000010000",
                "dry_run": "false"
            ],
            context: expCtx
        )
        #expect(applyRes.succeeded)
        #expect(applyRes.structuredJSON.contains("\"applied\":true"))
        #expect(applyRes.structuredJSON.contains("1F 20 03 D5"))

        let patchedBytes = try BoundedFileReader(url: dylibURL).readData(offset: patchOffset, count: 4)
        #expect(patchedBytes == ARM64PatchPreset.nop.replacementBytes)
        #expect(try StreamingHasher.sha256Hex(ofFileAt: dylibURL) != originalSHA)

        // 5. Restore automatic pre-patch checkpoint via workbench.restore_checkpoint -> byte-identical!
        let checkpoints = expCtx.checkpointStore.listCheckpoints(projectID: workspace.projectID)
        let prePatchCP = try #require(checkpoints.first)
        let restoreRes = await executor.execute(
            toolName: "workbench.restore_checkpoint",
            arguments: [
                "checkpointID": prePatchCP.id,
                "targetPath": "Builds/MathProof/Builds"
            ],
            context: expCtx
        )
        #expect(restoreRes.succeeded)
        #expect(restoreRes.structuredJSON.contains("\"isByteIdentical\":true"))
        #expect(try StreamingHasher.sha256Hex(ofFileAt: dylibURL) == originalSHA)
    }
}
