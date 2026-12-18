import Darwin
import Foundation
import Testing
@testable import RivetCore

@Suite("APFS Storage & ProjectWorkspaceLayout Tests")
struct APFSAndWorkspaceTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetCore-Workspace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("ensureStructure creates the exact 8-folder layout and persists ProjectDescriptor")
    func workspaceStructureAndDescriptorRoundTrip() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = ProjectWorkspaceLayout(rootURL: root, projectID: "atlas-proj")
        try layout.ensureStructure()

        #expect(WorkspaceFolder.allCases.count == 8)
        for folder in WorkspaceFolder.allCases {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(
                atPath: layout.url(for: folder).path,
                isDirectory: &isDir
            )
            #expect(exists && isDir.boolValue)
        }

        let created = Date(timeIntervalSince1970: 1_750_000_000)
        let descriptor = ProjectDescriptor(
            id: "atlas-proj",
            name: "Atlas",
            createdAt: created,
            updatedAt: created,
            networkOptOut: true,
            defaultRetention: "keepOffline",
            activeBaselineDigest: "aaaa",
            activeCandidateDigest: "bbbb"
        )
        try layout.saveDescriptor(descriptor)
        let reloaded = try layout.loadDescriptor()
        #expect(reloaded == descriptor)
    }

    @Test("importImmutableOriginal deduplicates by SHA-256 and sets POSIX 0o444 read-only mode")
    func immutableOriginalImportAndDeduplication() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let workspaceRoot = tempRoot.appendingPathComponent("AtlasWorkspace", isDirectory: true)
        let layout = ProjectWorkspaceLayout(rootURL: workspaceRoot, projectID: "atlas")

        let sourceA = tempRoot.appendingPathComponent("Atlas-48.ipa")
        let sourceB = tempRoot.appendingPathComponent("Atlas-48-duplicate.ipa")
        let payload = Data("immutable-original-payload-bytes".utf8)
        try payload.write(to: sourceA)
        try payload.write(to: sourceB)

        let firstRecord = try layout.importImmutableOriginal(from: sourceA, label: "Build 48")
        let expectedDigest = StreamingHasher.sha256Hex(of: payload)
        #expect(firstRecord.digest == expectedDigest)
        #expect(firstRecord.byteSize == UInt64(payload.count))
        #expect(firstRecord.relativePath == "Originals/\(expectedDigest)/Atlas-48.ipa")

        // Verify read-only mode 0o444 on the stored immutable copy
        let storedURL = try SafePath.resolve(relativePath: firstRecord.relativePath, inside: workspaceRoot)
        let attrs = try FileManager.default.attributesOfItem(atPath: storedURL.path)
        let perms = try #require(attrs[.posixPermissions] as? Int)
        #expect((perms & 0o777) == 0o444)

        // Importing duplicate bytes under a different filename deduplicates cleanly
        let secondRecord = try layout.importImmutableOriginal(from: sourceB, label: "Duplicate")
        #expect(secondRecord == firstRecord)

        let listed = try layout.listOriginals()
        #expect(listed.count == 1)
        #expect(listed.first?.digest == expectedDigest)
    }

    @Test("APFS cloneOrCopy preserves content isolation and surfaces errors without masking")
    func cloneOrCopyAndMeasurement() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("source.bin")
        let destURL = dir.appendingPathComponent("cloned.bin")
        let originalData = MachOFixtureBuilder.deterministicBytes(count: 16_384, seed: 0x1234_5678)
        try originalData.write(to: sourceURL)

        let outcome = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: destURL)
        #expect(outcome == .clonedAPFS || outcome == .copiedFallback)

        let sourceHash = try StreamingHasher.sha256Hex(ofFileAt: sourceURL, chunkSize: 1024)
        let destHash = try StreamingHasher.sha256Hex(ofFileAt: destURL, chunkSize: 1024)
        #expect(sourceHash == destHash)
        #expect(sourceHash == StreamingHasher.sha256Hex(of: originalData))

        // Mutating the clone does not affect the original
        try Data("mutated".utf8).write(to: destURL)
        #expect(try StreamingHasher.sha256Hex(ofFileAt: sourceURL) == sourceHash)

        // Attempting to overwrite an existing destination surfaces EEXIST cleanly
        #expect(throws: RivetCoreError.self) {
            _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: destURL)
        }

        // Backup exclusion attribute round-trip
        try APFSStorageHelper.setExcludedFromBackup(true, at: dir)
        let values = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        // Directory storage measurement reports logical & allocated separately
        let measurement = APFSStorageHelper.measureDirectory(at: dir)
        #expect(measurement.logicalBytes >= UInt64(originalData.count))
        #expect(measurement.allocatedBytes > 0)
        #expect(measurement.isEstimate == true)
    }

    @Test("StreamingHasher directory digest is deterministic and ignores .DS_Store")
    func streamingHasherDirectoryDigest() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("alpha".utf8).write(to: dir.appendingPathComponent("a.txt"))
        try Data("beta".utf8).write(to: sub.appendingPathComponent("b.txt"))

        let digestBefore = try StreamingHasher.sha256Hex(ofDirectoryAt: dir)
        try Data([0x00, 0x01, 0x02]).write(to: dir.appendingPathComponent(".DS_Store"))
        let digestWithDSStore = try StreamingHasher.sha256Hex(ofDirectoryAt: dir)
        #expect(digestBefore == digestWithDSStore)

        try Data("changed".utf8).write(to: sub.appendingPathComponent("b.txt"))
        let digestAfterChange = try StreamingHasher.sha256Hex(ofDirectoryAt: dir)
        #expect(digestAfterChange != digestBefore)
    }
}
