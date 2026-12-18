import Foundation

/// Source used to resolve a crashing frame's symbol name.
public enum SymbolicationSource: String, Codable, Hashable, Sendable {
    case symtab
    case functionStarts
    case existingFrameSymbol
    case unmatched
}

/// Symbolicated stack frame resolved against a UUID- and slice-matched `MachOSliceReport`.
public struct SymbolicatedCrashFrame: Codable, Hashable, Sendable {
    public let frameIndex: Int
    public let imageName: String?
    public let imageUUID: String?
    public let imageOffset: UInt64?
    public let vmAddress: UInt64?
    public let symbolName: String?
    public let demangledName: String?
    public let byteOffset: UInt64?
    public let source: SymbolicationSource

    public init(
        frameIndex: Int,
        imageName: String?,
        imageUUID: String?,
        imageOffset: UInt64?,
        vmAddress: UInt64?,
        symbolName: String?,
        demangledName: String?,
        byteOffset: UInt64?,
        source: SymbolicationSource
    ) {
        self.frameIndex = frameIndex
        self.imageName = imageName
        self.imageUUID = imageUUID
        self.imageOffset = imageOffset
        self.vmAddress = vmAddress
        self.symbolName = symbolName
        self.demangledName = demangledName
        self.byteOffset = byteOffset
        self.source = source
    }
}

/// Result of symbolicating `.ips` crash frames against matched Mach-O/dSYM slices.
public struct CrashSymbolicationReport: Codable, Hashable, Sendable {
    public let incidentID: String?
    public let appName: String?
    public let frames: [SymbolicatedCrashFrame]
    public let matchedImageCount: Int
    public let symbolicatedFrameCount: Int

    public init(
        incidentID: String?,
        appName: String?,
        frames: [SymbolicatedCrashFrame],
        matchedImageCount: Int,
        symbolicatedFrameCount: Int
    ) {
        self.incidentID = incidentID
        self.appName = appName
        self.frames = frames
        self.matchedImageCount = matchedImageCount
        self.symbolicatedFrameCount = symbolicatedFrameCount
    }
}

/// Symbolicates `.ips` crashing stack frames against matched UUID + architecture Mach-O / dSYM
/// slices using `LC_SYMTAB` and `LC_FUNCTION_STARTS` to resolve the nearest symbol + byte offset.
public enum DSYMSymbolicator {
    private static let maxReasonableSymbolOffset: UInt64 = 16 * 1024 * 1024

    private struct IndexedSymbolTable {
        let textBaseVM: UInt64
        let entries: [(address: UInt64, rawName: String?, demangledName: String?, isFromSymtab: Bool)]
    }

    /// Parses raw `.ips` JSON data and symbolicates crashing frames against `machOReports`.
    public static func symbolicate(
        ipsData: Data,
        machOReports: [MachOBinaryReport]
    ) throws -> CrashSymbolicationReport {
        let correlation = try DSYMAndFirmwareAnalyzer.matchCrashReport(
            ipsData: ipsData,
            machOReports: machOReports
        )
        return symbolicate(crashReport: correlation, machOReports: machOReports)
    }

    /// Symbolicates frames in an already-parsed `CrashCorrelationReport` against `machOReports`.
    public static func symbolicate(
        crashReport: CrashCorrelationReport,
        machOReports: [MachOBinaryReport]
    ) -> CrashSymbolicationReport {
        var slicesByUUID: [String: [MachOSliceReport]] = [:]
        for report in machOReports {
            for slice in report.slices {
                if let uuid = slice.uuid, !uuid.isEmpty {
                    slicesByUUID[normalizeUUID(uuid), default: []].append(slice)
                }
            }
        }

        let imagesByIndex: [Int: CrashBinaryImage] = Dictionary(
            uniqueKeysWithValues: crashReport.usedImages.enumerated().map { ($0.offset, $0.element) }
        )

        var tablesBySliceKey: [String: IndexedSymbolTable] = [:]
        var matchedUUIDs: Set<String> = []

        func tableFor(uuid: String, preferredArch: String?) -> IndexedSymbolTable? {
            let norm = normalizeUUID(uuid)
            guard let candidates = slicesByUUID[norm], !candidates.isEmpty else { return nil }
            let slice: MachOSliceReport = {
                if let arch = preferredArch, let exact = candidates.first(where: { $0.architecture == arch }) {
                    return exact
                }
                return candidates[0]
            }()
            matchedUUIDs.insert(norm)
            let cacheKey = "\(norm):\(slice.architecture):\(slice.sliceOffset)"
            if let existing = tablesBySliceKey[cacheKey] {
                return existing
            }
            let built = buildSymbolTable(for: slice)
            tablesBySliceKey[cacheKey] = built
            return built
        }

        var symbolicatedFrames: [SymbolicatedCrashFrame] = []
        symbolicatedFrames.reserveCapacity(crashReport.crashingFrames.count)
        var symbolicatedCount = 0

        for frame in crashReport.crashingFrames {
            let image = frame.imageIndex.flatMap { imagesByIndex[$0] }
            let uuid = frame.imageUUID ?? image?.uuid

            if let uuid,
               let imageOffset = frame.imageOffset,
               let table = tableFor(uuid: uuid, preferredArch: image?.architecture) {
                let (vmAddr, ov) = table.textBaseVM.addingReportingOverflow(imageOffset)
                if !ov, let nearest = findNearestEntry(for: vmAddr, in: table.entries) {
                    let byteOffset = vmAddr - nearest.address
                    if byteOffset <= maxReasonableSymbolOffset {
                        let symName = nearest.rawName ?? "sub_\(String(nearest.address, radix: 16))"
                        let demangled = nearest.demangledName ?? symName
                        symbolicatedCount += 1
                        symbolicatedFrames.append(
                            SymbolicatedCrashFrame(
                                frameIndex: frame.frameIndex,
                                imageName: frame.imageName ?? image?.name,
                                imageUUID: normalizeUUID(uuid),
                                imageOffset: imageOffset,
                                vmAddress: vmAddr,
                                symbolName: symName,
                                demangledName: demangled,
                                byteOffset: byteOffset,
                                source: nearest.isFromSymtab ? .symtab : .functionStarts
                            )
                        )
                        continue
                    }
                }
            }

            if let existingSym = frame.symbol, !existingSym.isEmpty {
                symbolicatedCount += 1
                symbolicatedFrames.append(
                    SymbolicatedCrashFrame(
                        frameIndex: frame.frameIndex,
                        imageName: frame.imageName ?? image?.name,
                        imageUUID: uuid.map(normalizeUUID),
                        imageOffset: frame.imageOffset,
                        vmAddress: nil,
                        symbolName: existingSym,
                        demangledName: SymbolDemangler.demangle(existingSym),
                        byteOffset: frame.symbolLocation,
                        source: .existingFrameSymbol
                    )
                )
            } else {
                symbolicatedFrames.append(
                    SymbolicatedCrashFrame(
                        frameIndex: frame.frameIndex,
                        imageName: frame.imageName ?? image?.name,
                        imageUUID: uuid.map(normalizeUUID),
                        imageOffset: frame.imageOffset,
                        vmAddress: nil,
                        symbolName: nil,
                        demangledName: nil,
                        byteOffset: nil,
                        source: .unmatched
                    )
                )
            }
        }

        return CrashSymbolicationReport(
            incidentID: crashReport.incidentID,
            appName: crashReport.appName,
            frames: symbolicatedFrames,
            matchedImageCount: matchedUUIDs.count,
            symbolicatedFrameCount: symbolicatedCount
        )
    }

    // MARK: - Helpers

    private static func buildSymbolTable(for slice: MachOSliceReport) -> IndexedSymbolTable {
        let textBase = slice.segments.first(where: { $0.name == "__TEXT" })?.vmAddress ?? 0x1_0000_0000
        var byAddress: [UInt64: (rawName: String?, demangledName: String?, isFromSymtab: Bool)] = [:]

        for fnAddr in slice.functionStarts where fnAddr > 0 {
            byAddress[fnAddr] = (nil, nil, false)
        }
        for sym in slice.symbols where sym.isDefined && !sym.isDebugStab && sym.address > 0 {
            byAddress[sym.address] = (
                sym.rawName,
                sym.demangledName ?? SymbolDemangler.demangle(sym.rawName),
                true
            )
        }

        let sorted = byAddress.keys.sorted().compactMap { addr -> (address: UInt64, rawName: String?, demangledName: String?, isFromSymtab: Bool)? in
            guard let item = byAddress[addr] else { return nil }
            return (address: addr, rawName: item.rawName, demangledName: item.demangledName, isFromSymtab: item.isFromSymtab)
        }
        return IndexedSymbolTable(textBaseVM: textBase, entries: sorted)
    }

    private static func findNearestEntry(
        for vmAddress: UInt64,
        in entries: [(address: UInt64, rawName: String?, demangledName: String?, isFromSymtab: Bool)]
    ) -> (address: UInt64, rawName: String?, demangledName: String?, isFromSymtab: Bool)? {
        guard !entries.isEmpty else { return nil }
        var low = 0
        var high = entries.count - 1
        var best: Int?

        while low <= high {
            let mid = low + ((high - low) / 2)
            if entries[mid].address <= vmAddress {
                best = mid
                low = mid + 1
            } else {
                if mid == 0 { break }
                high = mid - 1
            }
        }
        return best.map { entries[$0] }
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let hex = raw.uppercased().filter { $0.isHexDigit }
        guard hex.count == 32 else { return raw.uppercased() }
        let chars = Array(hex)
        return "\(String(chars[0..<8]))-\(String(chars[8..<12]))-\(String(chars[12..<16]))-\(String(chars[16..<20]))-\(String(chars[20..<32]))"
    }
}
