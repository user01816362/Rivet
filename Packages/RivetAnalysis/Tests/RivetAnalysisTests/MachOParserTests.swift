import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Mach-O Parser & Structure Sniffer Tests")
struct MachOParserTests {
    @Test("Parses Atlas thin 64-bit Mach-O from Data, non-zero Data slice, and BoundedFileReader")
    func parsesAtlasThinMachO() throws {
        let uuidBytes: [UInt8] = [
            0x41, 0x54, 0x4C, 0x48, 0x00, 0x48, 0x50, 0x00,
            0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x48
        ]
        let binary = AtlasFixtureBuilder.buildTinyMachOBinary(
            versionLabel: "ATLAS_VER=48.0.0",
            extraPayloadBytes: 128,
            extraSymbols: ["_$s9AtlasCore14ArchiveCatalogV10entryCountSivg"],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib",
                "/System/Library/Frameworks/Foundation.framework/Foundation",
                "@rpath/AtlasCore.framework/AtlasCore"
            ],
            uuidBytes: uuidBytes,
            fileType: 0x0000_0002
        )

        // Verify non-zero startIndex Data slice safety
        var padded = Data(repeating: 0xAA, count: 37)
        padded.append(binary)
        let sliced = padded[37..<(37 + binary.count)]
        #expect(sliced.startIndex == 37)

        let reportFromSlice = try MachOBinaryParser.parse(data: sliced, relativePath: "Atlas")
        #expect(!reportFromSlice.isUniversalFat)
        #expect(reportFromSlice.slices.count == 1)

        let slice = try #require(reportFromSlice.slices.first)
        #expect(slice.architecture == "arm64")
        #expect(slice.fileType == "execute")
        #expect(slice.uuid == "41544C48-0048-5000-8000-000000000048")
        #expect(slice.buildVersion?.platform == "iOS")
        #expect(slice.buildVersion?.minOS == "27.0")
        #expect(slice.buildVersion?.sdkVersion == "27.0")
        #expect(slice.encryptionInfo?.cryptID == 0)
        #expect(slice.encryptionInfo?.isEncrypted == false)

        // Segments, sections, and vmaddr <-> fileOffset round-trip
        #expect(slice.segments.map(\.name) == ["__TEXT", "__DATA", "__LINKEDIT"])
        let textSeg = try #require(slice.segments.first(where: { $0.name == "__TEXT" }))
        let textSec = try #require(textSeg.sections.first(where: { $0.sectionName == "__text" }))
        #expect(slice.fileOffset(forVMAddress: textSec.vmAddress) == textSec.fileOffset)
        #expect(slice.vmAddress(forFileOffset: textSec.fileOffset) == textSec.vmAddress)

        // Linked dylibs
        let dylibPaths = slice.linkedLibraries.map(\.path)
        #expect(dylibPaths.contains("/usr/lib/libSystem.B.dylib"))
        #expect(dylibPaths.contains("@rpath/AtlasCore.framework/AtlasCore"))

        // Symbols with raw + readable names
        let swiftSym = try #require(slice.symbols.first { $0.rawName == "_$s9AtlasCore13VersionBannerV7summarySSvg" })
        #expect(swiftSym.readableName == "AtlasCore.VersionBanner.summary")
        #expect(swiftSym.isDefined)
        #expect(swiftSym.isExternal)
        #expect(swiftSym.sectionName == "__TEXT,__text")

        // Metadata summary (__cstring & ObjC class name)
        #expect(slice.metadataSummary.cstrings.contains("ATLAS_VER=48.0.0"))
        #expect(slice.metadataSummary.objcClassNames.contains("AtlasViewController"))

        // Verify zero-full-load BoundedFileReader path matches in-memory parse
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-macho-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("Atlas")
        try binary.write(to: fileURL)
        let reader = try BoundedFileReader(url: fileURL)
        let reportFromReader = try MachOBinaryParser.parse(reader: reader, relativePath: "Atlas")
        #expect(reportFromReader == reportFromSlice)
    }

    @Test("Rejects FAT64 bit-63 overflow, truncated inputs, and disambiguates Java .class files")
    func guardsAgainstFat64AndJavaClass() throws {
        // 1. Java .class file (`CAFEBABE`, minor=0, major=52 Java 8)
        var javaClass = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x34])
        javaClass.append(Data(repeating: 0x00, count: 64))
        let sniffJava = FileStructureSniffer.sniff(data: javaClass, filename: "Hello.class")
        #expect(sniffJava.kind == .unknown)
        #expect(sniffJava.detail == "java-class-bytecode")

        // 2. FAT64 with bit 63 set on slice offset
        var badFat64 = Data()
        appendUInt32BE(0xCAFE_BABF, to: &badFat64) // FAT_MAGIC_64
        appendUInt32BE(1, to: &badFat64)           // nfat_arch = 1
        appendUInt32BE(0x0100_000C, to: &badFat64) // CPU_TYPE_ARM64
        appendUInt32BE(0, to: &badFat64)           // subtype
        appendUInt64BE(0x8000_0000_0000_1000, to: &badFat64) // bit-63 set!
        appendUInt64BE(4096, to: &badFat64)
        appendUInt32BE(12, to: &badFat64)
        appendUInt32BE(0, to: &badFat64)

        #expect(throws: RivetAnalysisError.self) {
            _ = try MachOBinaryParser.parse(data: badFat64, relativePath: "bad_fat64")
        }

        // 3. Truncated binary
        let truncated = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00])
        #expect(throws: RivetAnalysisError.truncatedMachO(context: "mach_header_64")) {
            _ = try MachOBinaryParser.parse(data: truncated, relativePath: "trunc")
        }

        // 4. Valid Universal FAT wrapping thin arm64 slice
        let thin = AtlasFixtureBuilder.buildTinyMachOBinary()
        let sliceOffset: UInt32 = 4096
        var fat = Data()
        appendUInt32BE(0xCAFE_BABE, to: &fat)
        appendUInt32BE(1, to: &fat)
        appendUInt32BE(0x0100_000C, to: &fat)
        appendUInt32BE(0, to: &fat)
        appendUInt32BE(sliceOffset, to: &fat)
        appendUInt32BE(UInt32(thin.count), to: &fat)
        appendUInt32BE(12, to: &fat)
        fat.append(Data(count: Int(sliceOffset) - fat.count))
        fat.append(thin)

        #expect(FileStructureSniffer.sniff(data: fat).kind == .machOFat)
        let fatReport = try MachOBinaryParser.parse(data: fat, relativePath: "UniversalAtlas")
        #expect(fatReport.isUniversalFat)
        #expect(!fatReport.isFat64)
        #expect(fatReport.slices.count == 1)
        #expect(fatReport.slices.first?.sliceOffset == 4096)
    }

    @Test("Parses LC_CODE_SIGNATURE SuperBlob, ad-hoc flag, XML entitlements, and DER presence")
    func parsesCodeSignatureAndEntitlements() throws {
        let entitlementsXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>application-identifier</key>
            <string>TEAM123.com.rivet.fixtures.atlas</string>
            <key>get-task-allow</key>
            <true/>
        </dict>
        </plist>
        """
        let synthetic = buildMinimalSignedMachO(entitlementsXML: entitlementsXML)
        let report = try MachOBinaryParser.parse(data: synthetic, relativePath: "SignedBinary")
        let sig = try #require(report.slices.first?.codeSignature)
        #expect(sig.isSigned)
        #expect(sig.isAdHoc)
        #expect(sig.hasEntitlementsXML)
        #expect(sig.hasEntitlementsDER)
        #expect(sig.codeDirectoryIdentifier == "com.rivet.fixtures.atlas")
        #expect(sig.entitlements["application-identifier"] == "TEAM123.com.rivet.fixtures.atlas")
        #expect(sig.entitlements["get-task-allow"] == "true")
    }

    // MARK: - Helpers

    private func buildMinimalSignedMachO(entitlementsXML: String) -> Data {
        // Build CodeDirectory blob (0xFADE0C02) with CS_ADHOC (0x0002) and identifier
        let ident = Data("com.rivet.fixtures.atlas\0".utf8)
        let cdLen = UInt32(36 + ident.count)
        var cdBlob = Data()
        appendUInt32BE(0xFADE_0C02, to: &cdBlob)
        appendUInt32BE(cdLen, to: &cdBlob)
        appendUInt32BE(0x0002_0400, to: &cdBlob) // version
        appendUInt32BE(0x0000_0002, to: &cdBlob) // CS_ADHOC
        appendUInt32BE(0, to: &cdBlob)           // hashOffset
        appendUInt32BE(36, to: &cdBlob)          // identOffset
        appendUInt32BE(0, to: &cdBlob)
        appendUInt32BE(0, to: &cdBlob)
        appendUInt32BE(0, to: &cdBlob)
        cdBlob.append(ident)

        // XML entitlements blob (0xFADE7171)
        let xmlBytes = Data(entitlementsXML.utf8)
        var xmlBlob = Data()
        appendUInt32BE(0xFADE_7171, to: &xmlBlob)
        appendUInt32BE(UInt32(8 + xmlBytes.count), to: &xmlBlob)
        xmlBlob.append(xmlBytes)

        // DER entitlements stub blob (0xFADE7172)
        var derBlob = Data()
        appendUInt32BE(0xFADE_7172, to: &derBlob)
        appendUInt32BE(12, to: &derBlob)
        derBlob.append(Data([0x30, 0x02, 0x05, 0x00]))

        let headerSize = 12 + 3 * 8
        let cdOff = UInt32(headerSize)
        let xmlOff = cdOff + UInt32(cdBlob.count)
        let derOff = xmlOff + UInt32(xmlBlob.count)
        let superLen = derOff + UInt32(derBlob.count)

        var superBlob = Data()
        appendUInt32BE(0xFADE_0CC0, to: &superBlob)
        appendUInt32BE(superLen, to: &superBlob)
        appendUInt32BE(3, to: &superBlob)
        appendUInt32BE(0, to: &superBlob); appendUInt32BE(cdOff, to: &superBlob)
        appendUInt32BE(5, to: &superBlob); appendUInt32BE(xmlOff, to: &superBlob)
        appendUInt32BE(7, to: &superBlob); appendUInt32BE(derOff, to: &superBlob)
        superBlob.append(cdBlob)
        superBlob.append(xmlBlob)
        superBlob.append(derBlob)

        // Minimal mach_header_64 (32 bytes) + 1 LC_CODE_SIGNATURE (16 bytes) + superBlob at offset 64
        var bin = Data()
        appendUInt32LE(0xFEED_FACF, to: &bin)
        appendUInt32LE(0x0100_000C, to: &bin)
        appendUInt32LE(0, to: &bin)
        appendUInt32LE(2, to: &bin)
        appendUInt32LE(1, to: &bin)  // ncmds
        appendUInt32LE(16, to: &bin) // sizeofcmds
        appendUInt32LE(0, to: &bin)
        appendUInt32LE(0, to: &bin)

        // LC_CODE_SIGNATURE (0x1D, size 16)
        appendUInt32LE(0x0000_001D, to: &bin)
        appendUInt32LE(16, to: &bin)
        appendUInt32LE(64, to: &bin)
        appendUInt32LE(UInt32(superBlob.count), to: &bin)

        bin.append(Data(count: 64 - bin.count))
        bin.append(superBlob)
        return bin
    }

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private func appendUInt64BE(_ value: UInt64, to data: inout Data) {
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
    }
}
