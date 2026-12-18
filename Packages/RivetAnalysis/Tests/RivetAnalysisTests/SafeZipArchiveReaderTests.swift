import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Safe ZIP Archive Reader Tests")
struct SafeZipArchiveReaderTests {
    @Test("Reads Atlas Build 48 and Build 49 IPAs with stored and raw-deflated entries")
    func readsAtlasIPAs() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bundle = try AtlasFixtureBuilder.generate(in: tempDir)

        let reader48 = try SafeZipArchiveReader(url: bundle.build48IPAURL)
        let list48 = try reader48.listEntries()
        #expect(list48.warnings.isEmpty)
        #expect(list48.totalUncompressedBytes == bundle.build48ExpandedBytes)
        #expect(list48.entries.contains { $0.path == "Payload/Atlas.app/Atlas" })
        #expect(list48.entries.contains { $0.path == "Payload/Atlas.app/Info.plist" })

        let plistBytes = try reader48.readEntry(atPath: "Payload/Atlas.app/Info.plist")
        let plistText = String(decoding: plistBytes, as: UTF8.self)
        #expect(plistText.contains("<string>48.0.0</string>"))

        let binaryBytes = try reader48.readEntry(atPath: "Payload/Atlas.app/Atlas")
        #expect(FileStructureSniffer.sniff(data: binaryBytes).kind == .machOThin)

        let reader49 = try SafeZipArchiveReader(url: bundle.build49IPAURL)
        let list49 = try reader49.listEntries()
        #expect(list49.totalUncompressedBytes == bundle.build49ExpandedBytes)
        #expect(list49.entries.contains {
            $0.path == "Payload/Atlas.app/Frameworks/AtlasCore.framework/Assets/DebugSymbolsBlob.bin"
        })
    }

    @Test("Rejects path traversal entries (../evil, absolute paths, backslashes)")
    func rejectsPathTraversal() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        for badPath in ["../evil.txt", "/etc/passwd", "Payload\\evil.txt"] {
            let zipData = try MinimalZipBuilder.buildArchive(entries: [
                (path: badPath, data: Data("nope".utf8), compress: false)
            ])
            let zipURL = tempDir.appendingPathComponent("\(UUID().uuidString).zip")
            try zipData.write(to: zipURL)

            let reader = try SafeZipArchiveReader(url: zipURL)
            #expect(throws: RivetAnalysisError.unsafeArchivePath(path: badPath)) {
                _ = try reader.listEntries()
            }
        }
    }

    @Test("Allows small high-ratio plist (< 1 MiB) while rejecting > 1 MiB zip bombs and expanded size caps")
    func rejectsZipBombsAndAllowsSmallPlists() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Legitimate small high-ratio XML plist (< 1 MiB, > 100x ratio) MUST pass
        let padding = String(repeating: " ", count: 200 * 1024)
        let smallPlist = Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Pad</key><string>\(padding)</string></dict></plist>".utf8)
        let smallZip = try MinimalZipBuilder.buildArchive(entries: [
            (path: "Payload/App.app/Info.plist", data: smallPlist, compress: true)
        ])
        let smallURL = tempDir.appendingPathComponent("small-plist.ipa")
        try smallZip.write(to: smallURL)

        let smallReader = try SafeZipArchiveReader(url: smallURL)
        let smallListing = try smallReader.listEntries()
        #expect(smallListing.entries.count == 1)
        let readBack = try smallReader.readEntry(atPath: "Payload/App.app/Info.plist")
        #expect(readBack == smallPlist)

        // 2. True > 1 MiB zip bomb (2 MiB of zeros, ~1000x ratio) MUST fail
        let zeros = Data(repeating: 0x00, count: 2 * 1024 * 1024)
        let bombZip = try MinimalZipBuilder.buildArchive(entries: [
            (path: "bomb.bin", data: zeros, compress: true)
        ])
        let bombURL = tempDir.appendingPathComponent("bomb.zip")
        try bombZip.write(to: bombURL)

        let defaultReader = try SafeZipArchiveReader(url: bombURL)
        #expect(throws: RivetAnalysisError.self) {
            _ = try defaultReader.listEntries()
        }

        // 3. Expanded size cap check on normal high-entropy entry
        let payload = MachOFixtureBuilder.deterministicBytes(count: 4_096, seed: 42)
        let normalZip = try MinimalZipBuilder.buildArchive(entries: [
            (path: "data.bin", data: payload, compress: false)
        ])
        let normalURL = tempDir.appendingPathComponent("normal.zip")
        try normalZip.write(to: normalURL)

        let tightLimits = ZipSafetyLimits(maxExpandedBytes: 1_024, maxEntryCount: 100, maxCompressionRatio: 100.0)
        let tightReader = try SafeZipArchiveReader(url: normalURL, limits: tightLimits)
        #expect(throws: RivetAnalysisError.zipExpandedSizeExceeded(expandedBytes: 4_096, limit: 1_024)) {
            _ = try tightReader.listEntries()
        }
    }

    @Test("Streams entries directly to disk with extractEntryToFile and verifies CRC32, symlinks, and duplicates")
    func streamsToFileAndEnforcesHardening() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Multi-chunk (> 64 KiB) deflated and stored entries
        let bigPayload = MachOFixtureBuilder.deterministicBytes(count: 180_000, seed: 0xC0FFEE)
        let storedPayload = MachOFixtureBuilder.deterministicBytes(count: 90_000, seed: 0xBEEF)
        let archiveData = try MinimalZipBuilder.buildArchive(entries: [
            (path: "Payload/App.app/BigBinary", data: bigPayload, compress: true),
            (path: "Payload/App.app/Stored.dat", data: storedPayload, compress: false),
            (path: "Payload/App.app/Dup.txt", data: Data("first".utf8), compress: false),
            (path: "Payload/App.app/Dup.txt", data: Data("second".utf8), compress: false)
        ])
        let zipURL = tempDir.appendingPathComponent("stream.ipa")
        try archiveData.write(to: zipURL)

        let reader = try SafeZipArchiveReader(url: zipURL)
        let listing = try reader.listEntries()
        #expect(listing.warnings.contains { $0.code == "zip.duplicate-entry" && $0.relativePath == "Payload/App.app/Dup.txt" })

        let bigEntry = try #require(listing.entries.first { $0.path == "Payload/App.app/BigBinary" })
        let outBigURL = tempDir.appendingPathComponent("out-big.bin")
        let writtenBig = try reader.extractEntryToFile(bigEntry, destinationURL: outBigURL)
        #expect(writtenBig == UInt64(bigPayload.count))
        #expect(try Data(contentsOf: outBigURL) == bigPayload)

        let storedEntry = try #require(listing.entries.first { $0.path == "Payload/App.app/Stored.dat" })
        let outStoredURL = tempDir.appendingPathComponent("out-stored.bin")
        let writtenStored = try reader.extractEntryToFile(storedEntry, destinationURL: outStoredURL)
        #expect(writtenStored == UInt64(storedPayload.count))
        #expect(try Data(contentsOf: outStoredURL) == storedPayload)

        // Reject symlink entry in readEntry and extractEntryToFile
        let symlinkEntry = ZipEntryRecord(
            path: "Payload/App.app/Link",
            compressedSize: 4,
            uncompressedSize: 4,
            compressionMethod: 0,
            crc32: 0,
            isEncrypted: false,
            isDirectory: false,
            localHeaderOffset: 0,
            externalAttributes: UInt32(0o120777) << 16
        )
        #expect(symlinkEntry.isSymlink)
        #expect(throws: RivetAnalysisError.zipSymlinkEntry(path: "Payload/App.app/Link")) {
            _ = try reader.readEntry(symlinkEntry)
        }
        #expect(throws: RivetAnalysisError.zipSymlinkEntry(path: "Payload/App.app/Link")) {
            _ = try reader.extractEntryToFile(symlinkEntry, destinationURL: tempDir.appendingPathComponent("never.bin"))
        }

        // Verify CRC == 0 bypass is closed (non-empty entry with zeroed CRC must fail)
        let badCRCEntry = ZipEntryRecord(
            path: storedEntry.path,
            compressedSize: storedEntry.compressedSize,
            uncompressedSize: storedEntry.uncompressedSize,
            compressionMethod: storedEntry.compressionMethod,
            crc32: 0,
            isEncrypted: false,
            isDirectory: false,
            localHeaderOffset: storedEntry.localHeaderOffset,
            externalAttributes: storedEntry.externalAttributes,
            generalPurposeFlags: 0
        )
        #expect(throws: RivetAnalysisError.self) {
            _ = try reader.readEntry(badCRCEntry)
        }
    }

    @Test("Detects GP bit-0 encrypted entry as non-crashing warning while keeping sibling entries readable")
    func handlesEncryptedEntryGracefully() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var zipData = try MinimalZipBuilder.buildArchive(entries: [
            (path: "Payload/App.app/Info.plist", data: Data("readable-metadata".utf8), compress: false),
            (path: "Payload/App.app/Secret.bin", data: Data("encrypted-payload".utf8), compress: false)
        ])

        // Flip GP bit 0 (encryption flag) on the second local header and second central directory header
        let secretBytes = Data("Payload/App.app/Secret.bin".utf8)
        let lfhSig = Data([0x50, 0x4B, 0x03, 0x04])
        let cdSig = Data([0x50, 0x4B, 0x01, 0x02])

        // Find second LFH and set bit 0 at offset +6
        if let firstLFH = zipData.range(of: lfhSig),
           let secondLFH = zipData.range(of: lfhSig, in: firstLFH.upperBound..<zipData.endIndex) {
            zipData[secondLFH.lowerBound + 6] |= 0x01
        }
        // Find second CD header matching Secret.bin and set bit 0 at offset +8
        var searchStart = zipData.startIndex
        while let cdRange = zipData.range(of: cdSig, in: searchStart..<zipData.endIndex) {
            let nameStart = cdRange.lowerBound + 46
            let nameEnd = min(nameStart + secretBytes.count, zipData.endIndex)
            if zipData[nameStart..<nameEnd] == secretBytes {
                zipData[cdRange.lowerBound + 8] |= 0x01
                break
            }
            searchStart = cdRange.upperBound
        }

        let zipURL = tempDir.appendingPathComponent("encrypted.ipa")
        try zipData.write(to: zipURL)

        let reader = try SafeZipArchiveReader(url: zipURL)
        let listing = try reader.listEntries()
        #expect(listing.entries.count == 2)
        #expect(listing.warnings.contains { $0.isEncryptionBoundary && $0.relativePath == "Payload/App.app/Secret.bin" })

        let secretEntry = try #require(listing.entries.first { $0.path == "Payload/App.app/Secret.bin" })
        #expect(secretEntry.isEncrypted)
        #expect(throws: RivetAnalysisError.zipEncryptedEntry(path: "Payload/App.app/Secret.bin")) {
            _ = try reader.readEntry(secretEntry)
        }

        let readable = try reader.readEntry(atPath: "Payload/App.app/Info.plist")
        #expect(String(decoding: readable, as: UTF8.self) == "readable-metadata")
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-zip-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
