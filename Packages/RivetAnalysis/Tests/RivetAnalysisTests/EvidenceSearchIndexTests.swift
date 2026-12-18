import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Evidence Search Index (FTS5 + JSONL Fallback) Tests")
struct EvidenceSearchIndexTests {
    @Test("Indexes Atlas records in batches, supports pagination, filters, and special-char Swift symbol queries")
    func indexesAndQueriesWithSpecialChars() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fixtures = try AtlasFixtureBuilder.generate(in: tempDir)
        let inv49 = try ArtifactInventoryEngine.analyze(url: fixtures.build49IPAURL)
        let records = ArtifactInventoryEngine.buildEvidenceRecords(from: inv49)
        #expect(records.count > 15)

        let indexDir = tempDir.appendingPathComponent("EvidenceIndex", isDirectory: true)
        // Small batch threshold exercises multi-batch COMMIT/BEGIN loop
        let index = EvidenceSearchIndex(directoryURL: indexDir, batchCommitThreshold: 5)
        try index.writeRecords(records)

        #expect(FileManager.default.fileExists(atPath: index.jsonlURL.path))
        #expect(FileManager.default.fileExists(atPath: index.sqliteURL.path))

        // Special-character Swift mangled symbol prefix query
        let swiftPage = try index.search(EvidenceSearchQuery(text: "_$s9AtlasCore", scope: .symbol, architecture: "arm64"))
        #expect(!swiftPage.usedJSONLFallback)
        #expect(swiftPage.totalMatches >= 4)
        #expect(swiftPage.records.allSatisfy { $0.scope == .symbol && $0.coordinate.architecture == "arm64" })

        // Special-character ObjC selector & punctuation queries never throw FTS5 syntax errors
        let objcPage = try index.search(EvidenceSearchQuery(text: "-[AtlasViewController viewDidLoad]", scope: .symbol))
        #expect(!objcPage.usedJSONLFallback)
        #expect(objcPage.totalMatches >= 1)

        let colonQuery = try index.search(EvidenceSearchQuery(text: "foo:bar"))
        #expect(!colonQuery.usedJSONLFallback)

        let operatorQuery = try index.search(EvidenceSearchQuery(text: "\"OR\" NOT (NEAR)"))
        #expect(!operatorQuery.usedJSONLFallback)

        let punctOnly = try index.search(EvidenceSearchQuery(text: "---:::!!!"))
        #expect(!punctOnly.usedJSONLFallback)
        #expect(punctOnly.totalMatches == 0)

        // Pagination check
        let page1 = try index.search(EvidenceSearchQuery(text: "", scope: .symbol, limit: 3, offset: 0))
        let page2 = try index.search(EvidenceSearchQuery(text: "", scope: .symbol, limit: 3, offset: 3))
        #expect(page1.records.count == 3)
        #expect(page2.records.count == 3)
        #expect(page1.totalMatches == page2.totalMatches)
        #expect(Set(page1.records.map(\.id)).isDisjoint(with: Set(page2.records.map(\.id))))
    }

    @Test("Automatically falls back to bounded JSONL streaming when search.sqlite is pruned or corrupt")
    func fallsBackToJSONLWhenSQLitePrunedOrCorrupt() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = EvidenceCoordinate(
            artifactDigest: "digest-abc",
            relativePath: "Payload/Atlas.app/Atlas",
            architecture: "arm64",
            fileOffset: 4096,
            virtualAddress: 0x100001000
        )
        let records = [
            EvidenceRecord(
                id: "sym-1",
                scope: .symbol,
                title: "_$s9AtlasCore18TelemetryCollectorC10flushBatchyyF",
                body: "AtlasCore.TelemetryCollector.flushBatch __TEXT,__text",
                coordinate: coord
            ),
            EvidenceRecord(
                id: "dep-1",
                scope: .dependency,
                title: "/System/Library/Frameworks/MetricKit.framework/MetricKit",
                body: "load compat=1.0 current=1.0",
                coordinate: coord
            )
        ]

        let indexDir = tempDir.appendingPathComponent("Index", isDirectory: true)
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        try index.writeRecords(records)

        // 1. Pruned search.sqlite -> streaming JSONL fallback
        try FileManager.default.removeItem(at: index.sqliteURL)
        let prunedPage = try index.search(EvidenceSearchQuery(text: "_$s9AtlasCore", scope: .symbol))
        #expect(prunedPage.usedJSONLFallback)
        #expect(prunedPage.totalMatches == 1)
        #expect(prunedPage.records.first?.id == "sym-1")

        // 2. Corrupt search.sqlite -> streaming JSONL fallback
        try Data("NOT_A_VALID_SQLITE_DATABASE_HEADER_BYTES".utf8).write(to: index.sqliteURL)
        let corruptPage = try index.search(EvidenceSearchQuery(text: "MetricKit", scope: .dependency))
        #expect(corruptPage.usedJSONLFallback)
        #expect(corruptPage.totalMatches == 1)
        #expect(corruptPage.records.first?.id == "dep-1")

        // 3. Rebuild restores SQLite FTS5 without losing canonical all.jsonl
        try index.rebuildFromJSONL()
        let restoredPage = try index.search(EvidenceSearchQuery(text: "_$s9AtlasCore", scope: .symbol))
        #expect(!restoredPage.usedJSONLFallback)
        #expect(restoredPage.totalMatches == 1)
    }

    @Test("Atomic rebuild failure never destroys canonical all.jsonl or existing valid search.sqlite")
    func atomicRebuildPreservesEvidenceOnFailure() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coord = EvidenceCoordinate(artifactDigest: "abc", relativePath: "Atlas", architecture: "arm64")
        let indexDir = tempDir.appendingPathComponent("AtomicIndex", isDirectory: true)
        let index = EvidenceSearchIndex(directoryURL: indexDir)
        try index.writeRecords([
            EvidenceRecord(id: "r1", scope: .symbol, title: "_main", body: "main", coordinate: coord)
        ])

        let originalJSONL = try Data(contentsOf: index.jsonlURL)
        let badStagingURL = tempDir
            .appendingPathComponent("nonexistent-dir-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("fail.sqlite.staging", isDirectory: false)

        #expect(throws: RivetAnalysisError.self) {
            try index.rebuildFromJSONL(stagingURL: badStagingURL)
        }

        // Canonical evidence and previous working SQLite index remain completely intact
        #expect(try Data(contentsOf: index.jsonlURL) == originalJSONL)
        let page = try index.search(EvidenceSearchQuery(text: "main"))
        #expect(!page.usedJSONLFallback)
        #expect(page.totalMatches == 1)
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-search-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
