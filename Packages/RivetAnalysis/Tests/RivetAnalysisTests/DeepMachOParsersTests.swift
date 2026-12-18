import Foundation
import RivetCore
import Testing
@testable import RivetAnalysis

@Suite("Deep Mach-O Parsers, Demangler, Pattern & ARM64 XRef Tests")
struct DeepMachOParsersTests {
    @Test("SymbolDemangler demangles real Swift and C++ Itanium symbols via Darwin runtime")
    func demanglesSwiftAndCPPSymbols() {
        let swiftMangled = "_$s9AtlasCore13VersionBannerV7summarySSvg"
        let swiftDemangled = SymbolDemangler.demangle(swiftMangled)
        #expect(swiftDemangled.contains("AtlasCore"))
        #expect(swiftDemangled.contains("VersionBanner"))
        #expect(swiftDemangled.contains("summary"))

        let cppMangled = "__ZN4Test3fooEi"
        let cppDemangled = SymbolDemangler.demangle(cppMangled)
        #expect(cppDemangled == "Test::foo(int)")
    }

    @Test("DEREntitlementsDecoder decodes Apple CoreEntitlements 0x70 ASN.1 DER dictionary")
    func decodesAppleDEREntitlements() {
        let pair1 = derSequence(derUTF8("get-task-allow") + Data([0x01, 0x01, 0xFF]))
        let pair2 = derSequence(derUTF8("application-identifier") + derUTF8("TEAM99.com.rivet.demo"))
        let setNode = derWrap(tag: 0x31, content: pair1 + pair2)
        let root = derWrap(tag: 0x70, content: Data([0x02, 0x01, 0x01]) + setNode)

        let decoded = DEREntitlementsDecoder.decode(root)
        #expect(decoded["get-task-allow"] == "true")
        #expect(decoded["application-identifier"] == "TEAM99.com.rivet.demo")

        let xml = DEREntitlementsDecoder.renderXMLPlist(from: decoded)
        #expect(xml.contains("<key>get-task-allow</key>"))
        #expect(xml.contains("<true/>"))
    }

    @Test("Chained fixups pointer decoder, exports trie walker, and LC_FUNCTION_STARTS decoder")
    func decodesChainedPointersExportsAndFunctionStarts() {
        let baseVM: UInt64 = 0x1_0000_0000

        // DYLD_CHAINED_PTR_64_OFFSET rebase: target offset = 0x4200
        let ptr64Off = MachOChainedFixupsDecoder.decodePointer(
            0x0000_0000_0000_4200,
            pointerFormat: MachOChainedFixupsDecoder.ptr64Offset,
            baseVMAddress: baseVM
        )
        #expect(ptr64Off == .rebase(vmAddress: 0x1_0000_4200, high8: 0, next: 0))

        // DYLD_CHAINED_PTR_64 bind: bit 63 set, ordinal = 7
        let ptr64Bind = MachOChainedFixupsDecoder.decodePointer(
            (UInt64(1) << 63) | 7,
            pointerFormat: MachOChainedFixupsDecoder.ptr64,
            baseVMAddress: baseVM
        )
        #expect(ptr64Bind == .bind(ordinal: 7, addend: 0, next: 0))

        // DYLD_CHAINED_PTR_ARM64E_USERLAND24 auth rebase: bit 63 set, bit 62 clear, offset = 0x8000
        let ptrArm64e = MachOChainedFixupsDecoder.decodePointer(
            (UInt64(1) << 63) | 0x8000,
            pointerFormat: MachOChainedFixupsDecoder.ptrARM64EUserland24,
            baseVMAddress: baseVM
        )
        #expect(ptrArm64e == .rebase(vmAddress: 0x1_0000_8000, high8: 0, next: 0))

        // Synthetic dyld exports trie with one exported symbol "_demo" at offset 0x100
        // Root node (off 0): terminalSize=0, childCount=1, edge="_demo\0", childOff=10
        // Leaf node (off 10): terminalSize=3, flags=0, addrOffset=0x100 (ULEB128: 0x80, 0x02), childCount=0
        var trie = Data([0x00, 0x01])
        trie.append(Data("_demo\0".utf8))
        trie.append(0x0A) // child node offset = 10
        #expect(trie.count == 9)
        trie.append(0x00) // pad byte at offset 9 -> leaf starts at 10
        trie.append(contentsOf: [0x03, 0x00, 0x80, 0x02, 0x00])

        var warnings: [AnalysisWarning] = []
        let exports = MachOExportsAndFunctionsParser.parseExportsTrie(
            data: trie,
            baseVMAddress: baseVM,
            warnings: &warnings
        )
        #expect(exports.count == 1)
        #expect(exports.first?.name == "_demo")
        #expect(exports.first?.vmAddress == 0x1_0000_0100)

        // LC_FUNCTION_STARTS ULEB128 deltas: +0x1000, +0x20, terminator 0
        let funcData = Data([0x80, 0x20, 0x20, 0x00])
        let starts = MachOExportsAndFunctionsParser.parseFunctionStarts(data: funcData, baseVMAddress: baseVM)
        #expect(starts == [0x1_0000_1000, 0x1_0000_1020])
    }

    @Test("ObjCHeaderRenderer & SwiftMetadataParser render clean ObjC .h and SwiftTypes.swift outputs")
    func rendersObjCHeaderAndSwiftTypes() {
        let cls = ObjCClassInfo(
            name: "AtlasController",
            superclassName: "UIViewController",
            isSwiftClass: false,
            vmAddress: 0x1_0000_8000,
            protocols: ["AtlasDelegate"],
            ivars: [ObjCIvarInfo(name: "_title", typeEncoding: "@\"NSString\"", offset: 16, size: 8)],
            properties: [ObjCPropertyInfo(name: "title", attributes: "T@\"NSString\",C,N,V_title")],
            instanceMethods: [
                ObjCMethodInfo(name: "loadURL:animated:", typeEncoding: "v32@0:8@\"NSURL\"16B24", implementationAddress: 0x1_0000_1200, isClassMethod: false)
            ],
            classMethods: [
                ObjCMethodInfo(name: "sharedInstance", typeEncoding: "@16@0:8", implementationAddress: 0x1_0000_1100, isClassMethod: true)
            ]
        )
        let header = ObjCHeaderRenderer.renderHeader(
            from: ObjCMetadataDump(classes: [cls], protocols: [], categories: []),
            targetName: "Atlas"
        )
        #expect(header.contains("@interface AtlasController : UIViewController <AtlasDelegate>"))
        #expect(header.contains("@property (copy, nonatomic) NSString *title;"))
        #expect(header.contains("- (void)loadURL:(NSURL *)arg1 animated:(BOOL)arg2; // IMP=0x100001200"))
        #expect(header.contains("+ (id)sharedInstance; // IMP=0x100001100"))

        let swiftDump = SwiftMetadataDump(
            types: [
                SwiftTypeInfo(
                    name: "SessionActor",
                    qualifiedName: "AtlasCore.SessionActor",
                    kind: .actor,
                    vmAddress: 0x1_0000_9000,
                    fields: [SwiftFieldInfo(name: "token", readableTypeName: "Swift.String", isVar: true)],
                    conformances: ["Sendable"]
                )
            ],
            protocols: [
                SwiftProtocolInfo(name: "Identifiable", qualifiedName: "AtlasCore.Identifiable", vmAddress: 0x1_0000_9100, associatedTypeNames: ["ID"])
            ],
            conformances: []
        )
        let swiftSrc = SwiftMetadataParser.renderSwiftTypes(from: swiftDump, targetName: "Atlas")
        #expect(swiftSrc.contains("protocol AtlasCore.Identifiable"))
        #expect(swiftSrc.contains("associatedtype ID"))
        #expect(swiftSrc.contains("actor AtlasCore.SessionActor: Sendable"))
        #expect(swiftSrc.contains("var token: Swift.String"))
    }

    @Test("BinaryStringExtractor computes exact coordinates and categorizes URLs, schemes, paths, identifiers")
    func extractsCategorizedStringsWithCoordinates() throws {
        let binary = AtlasFixtureBuilder.buildTinyMachOBinary(versionLabel: "https://api.rivet.dev/v1")
        let report = try MachOBinaryParser.parse(data: binary, relativePath: "Atlas")
        let slice = try #require(report.slices.first)

        let urlStr = try #require(slice.extractedStrings.first { $0.value == "https://api.rivet.dev/v1" })
        #expect(urlStr.category == .urls)
        #expect(urlStr.sectionName == "__TEXT,__cstring")
        #expect(urlStr.fileOffset > 0)
        #expect(urlStr.virtualAddress == slice.vmAddress(forFileOffset: urlStr.fileOffset))

        let idStr = try #require(slice.extractedStrings.first { $0.value == "com.rivet.fixtures.atlas" })
        #expect(idStr.category == .identifiers)

        #expect(BinaryStringExtractor.categorize("rivet://inspect/1") == .schemes)
        #expect(BinaryStringExtractor.categorize("@rpath/AtlasCore.framework/AtlasCore") == .paths)
    }

    @Test("BinaryPatternScanner matches exact hex and ?? wildcards across chunk boundaries")
    func scansHexPatternWithWildcardsAcrossChunks() throws {
        var payload = Data(repeating: 0x11, count: 14)
        payload.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF, 0x13, 0x37]) // bytes 14..19 straddle 16-byte chunk!
        payload.append(Data(repeating: 0x22, count: 44))

        let slice = makeSyntheticSlice(textBytes: payload, functionStarts: [0x1_0000_1000])
        let fullBin = Data(repeating: 0, count: 0x1000) + payload

        // Force small 16-byte chunk size so match spans boundary [14..19] across chunks [0..<16] and [11..<27]
        let matches = try BinaryPatternScanner.scan(
            data: fullBin,
            slice: slice,
            pattern: "DE AD ?? EF 13 37",
            segmentName: "__TEXT",
            sectionName: "__text",
            chunkSize: 16
        )
        #expect(matches.count == 1)
        let match = try #require(matches.first)
        #expect(match.fileOffset == 0x100E)
        #expect(match.virtualAddress == 0x1_0000_100E)
        #expect(match.sectionName == "__TEXT,__text")
        #expect(match.matchedHex == "DE AD BE EF 13 37")
    }

    @Test("ARM64XRefScanner locates synthetic BL and ADRP+ADD references attributed to enclosing functions")
    func scansARM64BLAndADRPAddXRefs() throws {
        var textBytes = Data()
        // 0x100001000: ADRP X0, #1      -> page 0x100002000 (0xB0000000)
        appendUInt32LE(0xB000_0000, to: &textBytes)
        // 0x100001004: ADD X0, X0, #0x40 -> target 0x100002040 (0x91010000)
        appendUInt32LE(0x9101_0000, to: &textBytes)
        // 0x100001008: BL +0x18         -> target 0x100001020 (0x94000006)
        appendUInt32LE(0x9400_0006, to: &textBytes)
        // 0x10000100C: RET
        appendUInt32LE(0xD65F_03C0, to: &textBytes)
        // 0x100001010..0x10000101F: NOP padding
        for _ in 0..<4 { appendUInt32LE(0xD503_201F, to: &textBytes) }
        // 0x100001020: callee RET
        appendUInt32LE(0xD65F_03C0, to: &textBytes)

        let slice = makeSyntheticSlice(
            textBytes: textBytes,
            functionStarts: [0x1_0000_1000, 0x1_0000_1020],
            symbols: [
                MachOSymbolRecord(
                    rawName: "_caller_entry",
                    readableName: "caller_entry",
                    sectionIndex: 1,
                    sectionName: "__TEXT,__text",
                    address: 0x1_0000_1000,
                    isDefined: true,
                    isExternal: true
                )
            ]
        )
        let fullBin = Data(repeating: 0, count: 0x1000) + textBytes

        // Also exercise chunk boundary (chunkSize = 4 splits ADRP and ADD across chunks!)
        let refs = try ARM64XRefScanner.scan(
            data: fullBin,
            slice: slice,
            targetVMAddresses: [0x1_0000_2040, 0x1_0000_1020],
            chunkSize: 4
        )
        #expect(refs.count == 2)

        let adrpRef = try #require(refs.first { $0.kind == .adrpAdd })
        #expect(adrpRef.instructionVMAddress == 0x1_0000_1004)
        #expect(adrpRef.targetVMAddress == 0x1_0000_2040)
        #expect(adrpRef.enclosingFunctionAddress == 0x1_0000_1000)
        #expect(adrpRef.enclosingFunctionName == "caller_entry")

        let blRef = try #require(refs.first { $0.kind == .branchLink })
        #expect(blRef.instructionVMAddress == 0x1_0000_1008)
        #expect(blRef.targetVMAddress == 0x1_0000_1020)
        #expect(blRef.enclosingFunctionAddress == 0x1_0000_1000)
    }

    @Test("DSYMSymbolicator symbolicates .ips crashing frames via LC_SYMTAB and LC_FUNCTION_STARTS")
    func symbolicatesIPSFrames() throws {
        let uuidBytes: [UInt8] = [
            0xAA, 0xBB, 0xCC, 0xDD, 0x11, 0x22, 0x33, 0x44,
            0x88, 0x99, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55
        ]
        let binary = AtlasFixtureBuilder.buildTinyMachOBinary(uuidBytes: uuidBytes)
        let report = try MachOBinaryParser.parse(data: binary, relativePath: "Atlas")
        let slice = try #require(report.slices.first)
        let mainSym = try #require(slice.symbols.first { $0.rawName == "_main" })
        let textBase = try #require(slice.segments.first { $0.name == "__TEXT" }?.vmAddress)
        let frameOffset = (mainSym.address - textBase) + 8

        let ipsJSON = """
        {"app_name":"Atlas","bug_type":"309","incident_id":"SYM-TEST-1"}
        {"faultingThread":0,"threads":[{"triggered":true,"frames":[{"imageOffset":\(frameOffset),"imageIndex":0}]}],"usedImages":[{"name":"Atlas","arch":"arm64","base":\(textBase),"size":16384,"uuid":"AABBCCDD-1122-3344-8899-001122334455"}]}
        """

        let symReport = try DSYMSymbolicator.symbolicate(ipsData: Data(ipsJSON.utf8), machOReports: [report])
        #expect(symReport.matchedImageCount == 1)
        #expect(symReport.symbolicatedFrameCount == 1)
        let frame = try #require(symReport.frames.first)
        #expect(frame.symbolName == "_main")
        #expect(frame.byteOffset == 8)
        #expect(frame.source == .symtab)
    }

    // MARK: - Helpers

    private func makeSyntheticSlice(
        textBytes: Data,
        functionStarts: [UInt64],
        symbols: [MachOSymbolRecord] = []
    ) -> MachOSliceReport {
        let textSection = MachOSectionInfo(
            segmentName: "__TEXT",
            sectionName: "__text",
            vmAddress: 0x1_0000_1000,
            size: UInt64(textBytes.count),
            fileOffset: 0x1000,
            alignmentPower: 2,
            flags: 0x8000_0400
        )
        let textSegment = MachOSegmentInfo(
            name: "__TEXT",
            vmAddress: 0x1_0000_0000,
            vmSize: UInt64(0x1000 + textBytes.count),
            fileOffset: 0,
            fileSize: UInt64(0x1000 + textBytes.count),
            maxProtection: 5,
            initProtection: 5,
            flags: 0,
            sections: [textSection]
        )
        return MachOSliceReport(
            architecture: "arm64",
            cpuType: 0x0100_000C,
            cpuSubtype: 0,
            fileType: "execute",
            fileTypeCode: 2,
            sliceOffset: 0,
            sliceSize: UInt64(0x1000 + textBytes.count),
            uuid: nil,
            buildVersion: nil,
            encryptionInfo: nil,
            segments: [textSegment],
            linkedLibraries: [],
            rpaths: [],
            symbols: symbols,
            hasSymtab: !symbols.isEmpty,
            declaredSymbolCount: symbols.count,
            metadataSummary: .empty,
            codeSignature: nil,
            warnings: [],
            functionStarts: functionStarts
        )
    }

    private func derWrap(tag: UInt8, content: Data) -> Data {
        var out = Data([tag, UInt8(content.count)])
        out.append(content)
        return out
    }

    private func derSequence(_ content: Data) -> Data {
        derWrap(tag: 0x30, content: content)
    }

    private func derUTF8(_ text: String) -> Data {
        derWrap(tag: 0x0C, content: Data(text.utf8))
    }

    private func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }
}
