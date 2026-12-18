import Foundation
import Testing
@testable import RivetCore

@Suite("AtlasFixtureBuilder Tests")
struct AtlasFixtureBuilderTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetCore-AtlasFixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private struct ParsedCentralEntry {
        let path: String
        let method: UInt16
        let crc32: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    /// Minimal independent ZIP central-directory parser used to validate generated archives.
    private func parseZipCentralDirectory(_ archive: Data) throws -> [ParsedCentralEntry] {
        let eocdOffset = archive.count - 22
        #expect(eocdOffset >= 0)
        #expect(archive.rivetReadUInt32(at: eocdOffset) == 0x0605_4B50)

        let totalRecords = try #require(archive.rivetReadUInt16(at: eocdOffset + 10))
        let cdSize = try #require(archive.rivetReadUInt32(at: eocdOffset + 12))
        let cdOffset = try #require(archive.rivetReadUInt32(at: eocdOffset + 16))
        #expect(Int(cdOffset) + Int(cdSize) == eocdOffset)

        var entries: [ParsedCentralEntry] = []
        var cursor = Int(cdOffset)
        for _ in 0..<totalRecords {
            #expect(archive.rivetReadUInt32(at: cursor) == 0x0201_4B50)
            let method = try #require(archive.rivetReadUInt16(at: cursor + 10))
            let crc = try #require(archive.rivetReadUInt32(at: cursor + 16))
            let compSize = try #require(archive.rivetReadUInt32(at: cursor + 20))
            let uncompSize = try #require(archive.rivetReadUInt32(at: cursor + 24))
            let nameLen = try #require(archive.rivetReadUInt16(at: cursor + 28))
            let extraLen = try #require(archive.rivetReadUInt16(at: cursor + 30))
            let commentLen = try #require(archive.rivetReadUInt16(at: cursor + 32))
            let localOffset = try #require(archive.rivetReadUInt32(at: cursor + 42))

            let nameData = try #require(archive.rivetSlice(offset: cursor + 46, count: Int(nameLen)))
            let path = String(decoding: nameData, as: UTF8.self)
            entries.append(
                ParsedCentralEntry(
                    path: path,
                    method: method,
                    crc32: crc,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    localHeaderOffset: localOffset
                )
            )
            cursor += 46 + Int(nameLen) + Int(extraLen) + Int(commentLen)
        }
        #expect(cursor == eocdOffset)
        return entries
    }

    private func extractPayload(of entry: ParsedCentralEntry, from archive: Data) throws -> Data {
        let localOff = Int(entry.localHeaderOffset)
        #expect(archive.rivetReadUInt32(at: localOff) == 0x0403_4B50)
        let nameLen = try #require(archive.rivetReadUInt16(at: localOff + 26))
        let extraLen = try #require(archive.rivetReadUInt16(at: localOff + 28))
        let dataStart = localOff + 30 + Int(nameLen) + Int(extraLen)
        let raw = try #require(archive.rivetSlice(offset: dataStart, count: Int(entry.compressedSize)))

        let uncompressed: Data
        if entry.method == 0 {
            uncompressed = raw
        } else if entry.method == 8 {
            uncompressed = try MinimalZipBuilder.rawInflate(raw, maxOutputBytes: Int(entry.uncompressedSize))
        } else {
            Issue.record("Unexpected ZIP compression method \(entry.method)")
            return Data()
        }

        #expect(uncompressed.count == Int(entry.uncompressedSize))
        #expect(MinimalZipBuilder.crc32(uncompressed) == entry.crc32)
        return uncompressed
    }

    @Test("MinimalZipBuilder CRC-32, incremental crc32Update, and exact-cap rawInflate round-trip accurately")
    func crc32AndRawDeflateRoundTrip() throws {
        #expect(MinimalZipBuilder.crc32(Data("123456789".utf8)) == 0xCBF4_3926)

        // Incremental crc32Update matches one-shot crc32 across chunks and non-zero Data slices
        let fullBytes = Data("123456789".utf8)
        let partA = fullBytes[0..<4]
        let partB = fullBytes[4..<9]
        #expect(partB.startIndex == 4)
        var running: UInt32 = 0
        running = MinimalZipBuilder.crc32Update(running, data: partA)
        running = MinimalZipBuilder.crc32Update(running, data: partB)
        #expect(running == 0xCBF4_3926)

        let original = Data(repeating: 0x41, count: 4096) + Data("Atlas-End-Marker".utf8)
        let compressed = try MinimalZipBuilder.rawDeflate(original)
        #expect(compressed.count < original.count)

        // Exact maxOutputBytes succeeds cleanly
        let inflated = try MinimalZipBuilder.rawInflate(compressed, maxOutputBytes: original.count)
        #expect(inflated == original)

        // Exceeding maxOutputBytes by even 1 byte throws instead of silently truncating
        #expect(throws: RivetCoreError.self) {
            _ = try MinimalZipBuilder.rawInflate(compressed, maxOutputBytes: original.count - 1)
        }
    }

    @Test("Atlas Build 48 and 49 generation is deterministic and Build 49 genuinely grows")
    func deterministicBuild48And49Generation() throws {
        let dirA = try makeTempDirectory()
        let dirB = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let bundleA = try AtlasFixtureBuilder.generate(in: dirA)
        let bundleB = try AtlasFixtureBuilder.generate(in: dirB)

        // 100% deterministic bytes across runs
        #expect(bundleA.build48SHA256 == bundleB.build48SHA256)
        #expect(bundleA.build49SHA256 == bundleB.build49SHA256)
        #expect(bundleA.build48SHA256 != bundleA.build49SHA256)
        #expect(
            try StreamingHasher.sha256Hex(ofDirectoryAt: bundleA.sourceRootURL)
            == StreamingHasher.sha256Hex(ofDirectoryAt: bundleB.sourceRootURL)
        )

        // Build 49 grows substantially in BOTH compressed and expanded sizes
        #expect(bundleA.build49CompressedBytes > bundleA.build48CompressedBytes + 20_000)
        #expect(bundleA.build49ExpandedBytes > bundleA.build48ExpandedBytes + 30_000)

        // Verify source package files exist
        let expectedSources = [
            "Package.swift",
            "Sources/AtlasCore/AtlasCore.swift",
            "Sources/AtlasCore/AtlasConfig.swift",
            "Tests/AtlasCoreTests/AtlasCoreTests.swift"
        ]
        for rel in expectedSources {
            let url = try SafePath.resolve(relativePath: rel, inside: bundleA.sourceRootURL)
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test("Generated IPAs contain valid ZIP structures, plists, and ARM64 Mach-O binaries")
    func zipCentralDirectoryAndMachOStructure() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bundle = try AtlasFixtureBuilder.generate(in: dir)
        let ipa48Data = try Data(contentsOf: bundle.build48IPAURL)
        let ipa49Data = try Data(contentsOf: bundle.build49IPAURL)

        let entries48 = try parseZipCentralDirectory(ipa48Data)
        let entries49 = try parseZipCentralDirectory(ipa49Data)

        #expect(entries48.count == 7)
        #expect(entries49.count == 8)

        // Both stored (0) and deflated (8) entries are exercised
        #expect(entries48.contains { $0.method == 0 })
        #expect(entries48.contains { $0.method == 8 })
        #expect(entries49.contains {
            $0.path == "Payload/Atlas.app/Frameworks/AtlasCore.framework/Assets/DebugSymbolsBlob.bin"
        })

        // Validate Info.plist and PrivacyInfo.xcprivacy parse as valid XML plists
        for path in ["Payload/Atlas.app/Info.plist", "Payload/Atlas.app/PrivacyInfo.xcprivacy"] {
            let entry = try #require(entries49.first { $0.path == path })
            let plistData = try extractPayload(of: entry, from: ipa49Data)
            let parsed = try PropertyListSerialization.propertyList(
                from: plistData,
                options: [],
                format: nil
            )
            #expect(parsed is [String: Any])
        }

        // Validate extracted ARM64 Mach-O binary structure and version label inside __DATA,__const
        let appEntry48 = try #require(entries48.first { $0.path == "Payload/Atlas.app/Atlas" })
        let machO48 = try extractPayload(of: appEntry48, from: ipa48Data)

        let extractedURL = dir.appendingPathComponent("Atlas-extracted")
        try machO48.write(to: extractedURL)
        #expect(BoundedFileReader.isMachOFile(at: extractedURL))

        #expect(machO48.rivetReadUInt32(at: 0) == 0xFEED_FACF) // MH_MAGIC_64
        #expect(machO48.rivetReadUInt32(at: 4) == 0x0100_000C) // CPU_TYPE_ARM64
        let ncmds = try #require(machO48.rivetReadUInt32(at: 16))
        #expect(ncmds == 10) // 3 segments + UUID + build version + encryption + symtab + 3 dylibs

        // Walk load commands and verify cryptid == 0 and __DATA,__const version label
        var cursor = 32
        var foundEncryptionZero = false
        var foundVersionLabel = false
        var foundSymtab = false
        for _ in 0..<ncmds {
            let cmd = try #require(machO48.rivetReadUInt32(at: cursor))
            let cmdSize = try #require(machO48.rivetReadUInt32(at: cursor + 4))
            if cmd == 0x2C { // LC_ENCRYPTION_INFO_64
                let cryptID = try #require(machO48.rivetReadUInt32(at: cursor + 16))
                foundEncryptionZero = (cryptID == 0)
            } else if cmd == 0x02 { // LC_SYMTAB
                let nsyms = try #require(machO48.rivetReadUInt32(at: cursor + 12))
                foundSymtab = (nsyms >= 6)
            } else if cmd == 0x19 { // LC_SEGMENT_64
                let segName = machO48.rivetReadCString(at: cursor + 8, maxLength: 16)
                if segName == "__DATA" {
                    let constSecFileOffset = try #require(machO48.rivetReadUInt32(at: cursor + 72 + 48))
                    let label = machO48.rivetReadCString(at: Int(constSecFileOffset), maxLength: 32)
                    foundVersionLabel = (label == "ATLAS_VER=48.0.0")
                }
            }
            cursor += Int(cmdSize)
        }
        #expect(foundEncryptionZero)
        #expect(foundSymtab)
        #expect(foundVersionLabel)
    }
}
