import Foundation
import RivetCore

/// Bounded pure-Swift decoders for `LC_DYLD_EXPORTS_TRIE` and `LC_FUNCTION_STARTS`.
public enum MachOExportsAndFunctionsParser {
    private static let maxLinkeditBytes = 8 * 1024 * 1024
    private static let maxPrefixBytes = 1_024
    private static let maxTrieDepth = 128
    private static let maxNodesVisited = 200_000
    private static let maxExports = 100_000
    private static let maxFunctions = 500_000

    private static let exportFlagReexport: UInt64 = 0x08
    private static let exportFlagStubAndResolver: UInt64 = 0x10

    // MARK: - LC_DYLD_EXPORTS_TRIE

    static func parseExportsTrie(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        dataOffset: UInt64,
        dataSize: UInt64,
        baseVMAddress: UInt64,
        relativePath: String,
        warnings: inout [AnalysisWarning]
    ) -> [MachOExportedSymbol] {
        guard dataSize > 0 else { return [] }
        let boundedSize = min(dataSize, UInt64(maxLinkeditBytes))
        let (endOff, ov) = dataOffset.addingReportingOverflow(boundedSize)
        guard !ov, endOff <= sliceSize else {
            warnings.append(
                AnalysisWarning(
                    code: "macho.exports-trie-out-of-bounds",
                    relativePath: relativePath,
                    message: "LC_DYLD_EXPORTS_TRIE region falls outside slice bounds."
                )
            )
            return []
        }
        guard let trieData = try? source.readSlice(
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            relativeOffset: dataOffset,
            count: Int(boundedSize)
        ) else {
            return []
        }
        return parseExportsTrie(
            data: trieData,
            baseVMAddress: baseVMAddress,
            relativePath: relativePath,
            warnings: &warnings
        )
    }

    /// Iteratively walks a dyld exports trie with strict prefix, depth, node, and cycle caps.
    public static func parseExportsTrie(
        data: Data,
        baseVMAddress: UInt64,
        relativePath: String = "",
        warnings: inout [AnalysisWarning]
    ) -> [MachOExportedSymbol] {
        let trie = Data(data)
        guard !trie.isEmpty else { return [] }

        struct Frame {
            let offset: Int
            let prefix: Data
            let depth: Int
            let ancestors: Set<Int>
        }

        var stack: [Frame] = [Frame(offset: 0, prefix: Data(), depth: 0, ancestors: [0])]
        var exports: [MachOExportedSymbol] = []
        var visitedNodes = 0
        var truncated = false

        while let frame = stack.popLast() {
            visitedNodes += 1
            if visitedNodes > maxNodesVisited || exports.count >= maxExports {
                truncated = true
                break
            }
            guard frame.offset >= 0, frame.offset < trie.count else { continue }

            var cursor = frame.offset
            guard let terminalSizeU64 = readULEB128(in: trie, offset: &cursor),
                  terminalSizeU64 <= UInt64(trie.count - cursor) else {
                continue
            }
            let terminalSize = Int(terminalSizeU64)
            let childrenCursor = cursor + terminalSize

            if terminalSize > 0 {
                var termCursor = cursor
                if let flags = readULEB128(in: trie, offset: &termCursor) {
                    let isReexport = (flags & exportFlagReexport) != 0
                    let isStub = (flags & exportFlagStubAndResolver) != 0
                    let addrOffset: UInt64
                    if isReexport {
                        _ = readULEB128(in: trie, offset: &termCursor)
                        addrOffset = 0
                    } else if isStub {
                        addrOffset = readULEB128(in: trie, offset: &termCursor) ?? 0
                        _ = readULEB128(in: trie, offset: &termCursor)
                    } else {
                        addrOffset = readULEB128(in: trie, offset: &termCursor) ?? 0
                    }

                    let name = String(decoding: frame.prefix, as: UTF8.self)
                    if !name.isEmpty {
                        let vmAddr: UInt64?
                        if isReexport {
                            vmAddr = nil
                        } else {
                            let (sum, ov) = baseVMAddress.addingReportingOverflow(addrOffset)
                            vmAddr = ov ? nil : sum
                        }
                        exports.append(
                            MachOExportedSymbol(
                                name: name,
                                readableName: SymbolDemangler.demangle(name),
                                flags: flags,
                                addressOffset: addrOffset,
                                vmAddress: vmAddr,
                                isReexport: isReexport,
                                isStubAndResolver: isStub
                            )
                        )
                    }
                }
            }

            guard frame.depth < maxTrieDepth,
                  childrenCursor < trie.count,
                  let childCount = trie.rivetReadUInt8(at: childrenCursor) else {
                continue
            }

            var edgeCursor = childrenCursor + 1
            var pendingChildren: [Frame] = []
            pendingChildren.reserveCapacity(Int(childCount))

            for _ in 0..<Int(childCount) {
                let edgeStart = edgeCursor
                while edgeCursor < trie.count, trie.rivetReadUInt8(at: edgeCursor) != 0 {
                    edgeCursor += 1
                }
                guard edgeCursor < trie.count else { break }
                let edgeLen = edgeCursor - edgeStart
                edgeCursor += 1 // skip NUL

                guard let childOffsetU64 = readULEB128(in: trie, offset: &edgeCursor),
                      childOffsetU64 < UInt64(trie.count) else {
                    break
                }
                let childOffset = Int(childOffsetU64)
                guard !frame.ancestors.contains(childOffset) else { continue }
                guard frame.prefix.count + edgeLen <= maxPrefixBytes else { continue }

                var nextPrefix = frame.prefix
                if edgeLen > 0, let edgeSlice = trie.rivetSlice(offset: edgeStart, count: edgeLen) {
                    nextPrefix.append(edgeSlice)
                }
                var nextAncestors = frame.ancestors
                nextAncestors.insert(childOffset)
                pendingChildren.append(
                    Frame(
                        offset: childOffset,
                        prefix: nextPrefix,
                        depth: frame.depth + 1,
                        ancestors: nextAncestors
                    )
                )
            }

            for child in pendingChildren.reversed() {
                stack.append(child)
            }
        }

        if truncated {
            warnings.append(
                AnalysisWarning(
                    code: "macho.exports-trie-truncated",
                    relativePath: relativePath,
                    message: "Exports trie traversal reached safety cap (\(exports.count) exports)."
                )
            )
        }
        return exports.sorted { $0.name < $1.name }
    }

    // MARK: - LC_FUNCTION_STARTS

    static func parseFunctionStarts(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        dataOffset: UInt64,
        dataSize: UInt64,
        baseVMAddress: UInt64
    ) -> [UInt64] {
        guard dataSize > 0 else { return [] }
        let boundedSize = min(dataSize, UInt64(maxLinkeditBytes))
        let (endOff, ov) = dataOffset.addingReportingOverflow(boundedSize)
        guard !ov, endOff <= sliceSize,
              let raw = try? source.readSlice(
                  sliceOffset: sliceOffset,
                  sliceSize: sliceSize,
                  relativeOffset: dataOffset,
                  count: Int(boundedSize)
              ) else {
            return []
        }
        return parseFunctionStarts(data: raw, baseVMAddress: baseVMAddress)
    }

    /// Decodes `LC_FUNCTION_STARTS` ULEB128 deltas into ascending function virtual addresses.
    public static func parseFunctionStarts(data: Data, baseVMAddress: UInt64) -> [UInt64] {
        let normalized = Data(data)
        var offset = 0
        var currentAddress = baseVMAddress
        var addresses: [UInt64] = []

        while offset < normalized.count && addresses.count < maxFunctions {
            guard let delta = readULEB128(in: normalized, offset: &offset) else {
                break
            }
            if delta == 0 {
                break
            }
            let (nextAddress, ov) = currentAddress.addingReportingOverflow(delta)
            guard !ov else { break }
            currentAddress = nextAddress
            addresses.append(currentAddress)
        }
        return addresses
    }

    /// Reads an unsigned LEB128 integer capped at 64 bits (max 10 bytes).
    public static func readULEB128(in data: Data, offset: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var bytesRead = 0

        while offset < data.count && bytesRead < 10 {
            guard let byte = data.rivetReadUInt8(at: offset) else { return nil }
            offset += 1
            bytesRead += 1
            let payload = UInt64(byte & 0x7F)
            if shift == 63 && payload > 1 {
                return nil
            }
            result |= payload << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        return nil
    }
}
