import CryptoKit
import Foundation
import RivetCore

/// Direct-seeking `LC_CODE_SIGNATURE` SuperBlob / CodeDirectory / XML & DER entitlements
/// extractor and hardening posture calculator.
enum MachOCodeSignatureExtractor {
    private static let maxEntitlementsBlobBytes: UInt64 = 2 * 1024 * 1024
    private static let maxCodeDirectoryHashBytes: UInt64 = 16 * 1024 * 1024

    static func extractCodeSignature(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        dataOffset: UInt64,
        dataSize: UInt64,
        relativePath: String,
        warnings: inout [AnalysisWarning]
    ) -> MachOCodeSignatureInfo? {
        guard dataSize >= 12 else { return nil }
        let (headerEnd, hdrOv) = dataOffset.addingReportingOverflow(12)
        guard !hdrOv, headerEnd <= sliceSize else {
            warnings.append(
                AnalysisWarning(
                    code: "macho.codesig-out-of-bounds",
                    relativePath: relativePath,
                    message: "LC_CODE_SIGNATURE region falls outside slice bounds."
                )
            )
            return nil
        }
        guard let superHeader = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: dataOffset,
            count: 12
        ) else {
            return nil
        }

        guard superHeader.rivetReadUInt32(at: 0, bigEndian: true) == 0xFADE_0CC0,
              let blobCount = superHeader.rivetReadUInt32(at: 8, bigEndian: true) else {
            return MachOCodeSignatureInfo(
                dataOffset: dataOffset,
                dataSize: dataSize,
                isSigned: false,
                isAdHoc: false,
                hasEntitlementsXML: false,
                hasEntitlementsDER: false,
                entitlements: [:],
                codeDirectoryIdentifier: nil
            )
        }

        let safeCount = Int(min(blobCount, 64))
        let indexTableBytes = UInt64(safeCount * 8)
        let (indexEnd, idxOv) = headerEnd.addingReportingOverflow(indexTableBytes)
        guard !idxOv, indexEnd <= sliceSize, 12 + indexTableBytes <= dataSize,
              let indexData = try? source.readSlice(
                  sliceOffset: sliceOffset,
                  sliceSize: sliceSize,
                  relativeOffset: headerEnd,
                  count: Int(indexTableBytes)
              ) else {
            return nil
        }

        var isSigned = false
        var isAdHoc = false
        var hasEntitlementsXML = false
        var hasEntitlementsDER = false
        var entitlements: [String: String] = [:]
        var derEntitlements: [String: String] = [:]
        var codeDirIdentifier: String?
        var teamIdentifier: String?
        var codeDirHashHex: String?
        var hasSHA256CDHash = false

        for idx in 0..<safeCount {
            guard let relBlobOff32 = indexData.rivetReadUInt32(at: idx * 8 + 4, bigEndian: true) else { break }
            let relBlobOff = UInt64(relBlobOff32)
            let (blobHeaderEnd, bhOv) = relBlobOff.addingReportingOverflow(8)
            let (absBlobOff, abOv) = dataOffset.addingReportingOverflow(relBlobOff)
            let (absHeaderEnd, ahOv) = absBlobOff.addingReportingOverflow(8)
            guard !bhOv, !abOv, !ahOv, blobHeaderEnd <= dataSize, absHeaderEnd <= sliceSize,
                  let blobHeader = try? source.readSlice(
                      sliceOffset: sliceOffset,
                      sliceSize: sliceSize,
                      relativeOffset: absBlobOff,
                      count: 8
                  ),
                  let blobMagic = blobHeader.rivetReadUInt32(at: 0, bigEndian: true),
                  let blobLength32 = blobHeader.rivetReadUInt32(at: 4, bigEndian: true),
                  blobLength32 >= 8 else {
                continue
            }

            let blobLength = UInt64(blobLength32)
            let (relBlobEnd, rbeOv) = relBlobOff.addingReportingOverflow(blobLength)
            let (absBlobEnd, abeOv) = absBlobOff.addingReportingOverflow(blobLength)
            guard !rbeOv, !abeOv, relBlobEnd <= dataSize, absBlobEnd <= sliceSize else { continue }

            switch blobMagic {
            case 0xFADE_0C02:
                isSigned = true
                parseCodeDirectory(
                    source: source,
                    sliceOffset: sliceOffset,
                    sliceSize: sliceSize,
                    absBlobOff: absBlobOff,
                    blobLength: blobLength,
                    isAdHoc: &isAdHoc,
                    codeDirIdentifier: &codeDirIdentifier,
                    teamIdentifier: &teamIdentifier,
                    codeDirHashHex: &codeDirHashHex,
                    hasSHA256CDHash: &hasSHA256CDHash
                )
            case 0xFADE_7171:
                hasEntitlementsXML = true
                let xmlLen = Int(min(blobLength - 8, maxEntitlementsBlobBytes))
                if xmlLen > 0,
                   let xmlData = try? source.readSlice(
                       sliceOffset: sliceOffset,
                       sliceSize: sliceSize,
                       relativeOffset: absBlobOff + 8,
                       count: xmlLen
                   ) {
                    entitlements = MachODetailExtractors.flattenPlistToStrings(xmlData)
                }
            case 0xFADE_7172:
                hasEntitlementsDER = true
                let derLen = Int(min(blobLength - 8, maxEntitlementsBlobBytes))
                if derLen > 0,
                   let derData = try? source.readSlice(
                       sliceOffset: sliceOffset,
                       sliceSize: sliceSize,
                       relativeOffset: absBlobOff + 8,
                       count: derLen
                   ) {
                    derEntitlements = DEREntitlementsDecoder.decode(derData)
                }
            default:
                break
            }
        }

        if !hasEntitlementsXML && entitlements.isEmpty && !derEntitlements.isEmpty {
            entitlements = derEntitlements
        }

        return MachOCodeSignatureInfo(
            dataOffset: dataOffset,
            dataSize: dataSize,
            isSigned: isSigned,
            isAdHoc: isAdHoc,
            hasEntitlementsXML: hasEntitlementsXML,
            hasEntitlementsDER: hasEntitlementsDER,
            entitlements: entitlements,
            codeDirectoryIdentifier: codeDirIdentifier,
            derEntitlements: derEntitlements,
            codeDirectoryHashHex: codeDirHashHex,
            teamIdentifier: teamIdentifier
        )
    }

    static func computeHardeningPosture(
        headerFlags: UInt32,
        segments: [MachOSegmentInfo],
        symbols: [MachOSymbolRecord],
        chainedFixups: MachOChainedFixupsSummary?,
        codeSignature: MachOCodeSignatureInfo?
    ) -> MachOHardeningPosture {
        let mhTwoLevel: UInt32 = 0x0000_0080
        let mhPIE: UInt32 = 0x0020_0000

        let canaryNames: Set<String> = [
            "___stack_chk_fail",
            "___stack_chk_guard",
            "_stack_chk_fail",
            "___stack_chk_fail_local"
        ]
        let arcNames: Set<String> = [
            "_objc_release",
            "_objc_retain",
            "_objc_storeStrong",
            "_objc_autoreleaseReturnValue",
            "_swift_retain",
            "_swift_release"
        ]

        var hasCanary = false
        var usesARC = false
        for sym in symbols {
            if canaryNames.contains(sym.rawName) { hasCanary = true }
            if arcNames.contains(sym.rawName) { usesARC = true }
            if hasCanary && usesARC { break }
        }
        if (!hasCanary || !usesARC), let imports = chainedFixups?.imports {
            for imp in imports {
                if canaryNames.contains(imp.symbolName) { hasCanary = true }
                if arcNames.contains(imp.symbolName) { usesARC = true }
                if hasCanary && usesARC { break }
            }
        }

        let hasRestrict = segments.contains { seg in
            seg.name == "__RESTRICT" || seg.sections.contains { $0.sectionName == "__restrict" }
        }

        return MachOHardeningPosture(
            isPIE: (headerFlags & mhPIE) != 0,
            isTwoLevelNamespace: (headerFlags & mhTwoLevel) != 0,
            hasStackCanary: hasCanary,
            usesARC: usesARC,
            hasRestrictSegment: hasRestrict,
            codeDirectoryHashHex: codeSignature?.codeDirectoryHashHex,
            teamIdentifier: codeSignature?.teamIdentifier
        )
    }

    // MARK: - Private Helpers

    private static func parseCodeDirectory(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        absBlobOff: UInt64,
        blobLength: UInt64,
        isAdHoc: inout Bool,
        codeDirIdentifier: inout String?,
        teamIdentifier: inout String?,
        codeDirHashHex: inout String?,
        hasSHA256CDHash: inout Bool
    ) {
        let headReadLen = Int(min(blobLength, 65_536))
        guard let cdHead = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: absBlobOff,
            count: headReadLen
        ), cdHead.count >= 24 else {
            return
        }

        let version = cdHead.rivetReadUInt32(at: 8, bigEndian: true) ?? 0
        let csFlags = cdHead.rivetReadUInt32(at: 12, bigEndian: true) ?? 0
        if (csFlags & 0x0002) != 0 { isAdHoc = true }
        let identOff = Int(cdHead.rivetReadUInt32(at: 20, bigEndian: true) ?? 0)

        if codeDirIdentifier == nil, identOff >= 24, UInt64(identOff) < blobLength {
            codeDirIdentifier = readBoundedString(
                head: cdHead,
                source: source,
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                absBlobOff: absBlobOff,
                blobLength: blobLength,
                fieldOffset: identOff,
                maxLen: 512
            )
        }

        if teamIdentifier == nil, version >= 0x0002_0200, cdHead.count >= 52, (identOff == 0 || identOff >= 52) {
            let teamOff = Int(cdHead.rivetReadUInt32(at: 48, bigEndian: true) ?? 0)
            if teamOff >= 52, UInt64(teamOff) < blobLength, teamOff != identOff,
               let parsedTeam = readBoundedString(
                   head: cdHead,
                   source: source,
                   sliceOffset: sliceOffset,
                   sliceSize: sliceSize,
                   absBlobOff: absBlobOff,
                   blobLength: blobLength,
                   fieldOffset: teamOff,
                   maxLen: 64
               ),
               !parsedTeam.isEmpty {
                teamIdentifier = parsedTeam
            }
        }

        let hashType = cdHead.count >= 38 ? (cdHead.rivetReadUInt8(at: 37) ?? 0) : 0
        if (!hasSHA256CDHash || hashType == 2),
           let digestHex = computeCodeDirectoryHashHex(
               source: source,
               sliceOffset: sliceOffset,
               sliceSize: sliceSize,
               blobOffset: absBlobOff,
               blobLength: blobLength
           ) {
            codeDirHashHex = digestHex
            if hashType == 2 { hasSHA256CDHash = true }
        }
    }

    private static func readBoundedString(
        head: Data,
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        absBlobOff: UInt64,
        blobLength: UInt64,
        fieldOffset: Int,
        maxLen: Int
    ) -> String? {
        if fieldOffset < head.count {
            return head.rivetReadCString(at: fieldOffset, maxLength: min(head.count - fieldOffset, maxLen))
        }
        let available = Int(min(blobLength - UInt64(fieldOffset), UInt64(maxLen)))
        guard available > 0,
              let raw = try? source.readSlice(
                  sliceOffset: sliceOffset,
                  sliceSize: sliceSize,
                  relativeOffset: absBlobOff + UInt64(fieldOffset),
                  count: available
              ) else {
            return nil
        }
        return raw.rivetReadCString(at: 0, maxLength: raw.count)
    }

    private static func computeCodeDirectoryHashHex(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        blobOffset: UInt64,
        blobLength: UInt64
    ) -> String? {
        guard blobLength <= maxCodeDirectoryHashBytes else { return nil }
        var hasher = SHA256()
        var offset: UInt64 = 0
        while offset < blobLength {
            let step = Int(min(blobLength - offset, 65_536))
            guard let chunk = try? source.readSlice(
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativeOffset: blobOffset + offset,
                count: step
            ) else {
                return nil
            }
            hasher.update(data: chunk)
            offset += UInt64(chunk.count)
        }
        let digest = Array(hasher.finalize().prefix(20))
        let hexChars = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(40)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
