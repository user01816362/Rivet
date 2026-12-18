import Foundation
import RivetCore

/// Bounded, chained-fixup-aware Objective-C metadata parser for 64-bit Mach-O slices.
/// Decodes `__objc_classlist`, `__objc_protolist`, and `__objc_catlist`, supporting both
/// classic 24-byte `method_t` lists and 12-byte relative `method_list_t` entries.
public enum ObjCMetadataParser {
    public static let fastDataMask64: UInt64 = 0x0000_7FFF_FFFF_FFF8

    private static let maxClasses = 8_192
    private static let maxProtocols = 4_096
    private static let maxCategories = 4_096

    static func parse(
        source: MachOByteSource,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        segments: [MachOSegmentInfo],
        chainedFixups: MachOChainedFixupsSummary?,
        bigEndian: Bool,
        isEncrypted: Bool
    ) -> ObjCMetadataDump {
        guard !isEncrypted else { return .empty }
        let baseVM = segments.first(where: { $0.name == "__TEXT" })?.vmAddress ?? 0x1_0000_0000
        let ctx = Context(
            source: source,
            sliceOffset: sliceOffset,
            sliceSize: sliceSize,
            segments: segments,
            baseVMAddress: baseVM,
            pointerFormat: chainedFixups?.pointerFormat,
            chainedImports: chainedFixups?.imports ?? [],
            bigEndian: bigEndian
        )
        return ctx.parseAll()
    }

    // MARK: - Parser Context

    struct Context {
        let source: MachOByteSource
        let sliceOffset: UInt64
        let sliceSize: UInt64
        let segments: [MachOSegmentInfo]
        let baseVMAddress: UInt64
        let pointerFormat: UInt16?
        let chainedImports: [MachOChainedImport]
        let bigEndian: Bool

        func parseAll() -> ObjCMetadataDump {
            let sections = segments.flatMap(\.sections)
            var classes: [ObjCClassInfo] = []
            var protocols: [ObjCProtocolInfo] = []
            var categories: [ObjCCategoryInfo] = []

            for section in sections {
                switch section.sectionName {
                case "__objc_classlist":
                    let ptrs = readPointerList(in: section, maxEntries: ObjCMetadataParser.maxClasses)
                    for ptr in ptrs where classes.count < ObjCMetadataParser.maxClasses {
                        if let cls = parseClass(atVM: ptr) {
                            classes.append(cls)
                        }
                    }
                case "__objc_protolist":
                    let ptrs = readPointerList(in: section, maxEntries: ObjCMetadataParser.maxProtocols)
                    for ptr in ptrs where protocols.count < ObjCMetadataParser.maxProtocols {
                        if let proto = parseProtocol(atVM: ptr) {
                            protocols.append(proto)
                        }
                    }
                case "__objc_catlist":
                    let ptrs = readPointerList(in: section, maxEntries: ObjCMetadataParser.maxCategories)
                    for ptr in ptrs where categories.count < ObjCMetadataParser.maxCategories {
                        if let cat = parseCategory(atVM: ptr) {
                            categories.append(cat)
                        }
                    }
                default:
                    break
                }
            }

            return ObjCMetadataDump(
                classes: classes.sorted { $0.name < $1.name },
                protocols: protocols.sorted { $0.name < $1.name },
                categories: categories.sorted { ($0.className ?? "", $0.name) < ($1.className ?? "", $1.name) }
            )
        }

        private func readPointerList(in section: MachOSectionInfo, maxEntries: Int) -> [UInt64] {
            let clamped = min(section.size, sliceSize)
            let count = Int(min(clamped / 8, UInt64(maxEntries)))
            guard count > 0,
                  let raw = try? source.readSlice(
                      sliceOffset: sliceOffset,
                      sliceSize: sliceSize,
                      relativeOffset: section.fileOffset,
                      count: count * 8
                  ) else {
                return []
            }
            var result: [UInt64] = []
            result.reserveCapacity(count)
            for idx in 0..<count {
                guard let ptr = raw.rivetReadUInt64(at: idx * 8, bigEndian: bigEndian),
                      let vm = resolvePointer(ptr) else {
                    continue
                }
                result.append(vm)
            }
            return result
        }

        private func parseClass(atVM classVM: UInt64) -> ObjCClassInfo? {
            guard let clsData = readBytes(atVM: classVM, count: 40),
                  let isaRaw = clsData.rivetReadUInt64(at: 0, bigEndian: bigEndian),
                  let superRaw = clsData.rivetReadUInt64(at: 8, bigEndian: bigEndian),
                  let bitsRaw = clsData.rivetReadUInt64(at: 32, bigEndian: bigEndian) else {
                return nil
            }
            let isSwiftClass = (bitsRaw & 0x03) != 0
            guard let roVM = resolveClassROPointer(bitsRaw),
                  let roData = readBytes(atVM: roVM, count: 72),
                  let namePtr = roData.rivetReadUInt64(at: 24, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                return nil
            }

            let superName = resolveClassName(fromClassPointer: superRaw)
            let baseMethodsPtr = roData.rivetReadUInt64(at: 32, bigEndian: bigEndian) ?? 0
            let baseProtocolsPtr = roData.rivetReadUInt64(at: 40, bigEndian: bigEndian) ?? 0
            let ivarsPtr = roData.rivetReadUInt64(at: 48, bigEndian: bigEndian) ?? 0
            let propsPtr = roData.rivetReadUInt64(at: 64, bigEndian: bigEndian) ?? 0

            let instanceMethods = resolvePointer(baseMethodsPtr).map {
                parseMethodList(atVM: $0, isClassMethod: false)
            } ?? []
            let adoptedProtocols = resolvePointer(baseProtocolsPtr).map {
                parseProtocolNameList(atVM: $0)
            } ?? []
            let ivars = resolvePointer(ivarsPtr).map { parseIvarList(atVM: $0) } ?? []
            let properties = resolvePointer(propsPtr).map { parsePropertyList(atVM: $0) } ?? []

            var classMethods: [ObjCMethodInfo] = []
            if let metaVM = resolvePointer(isaRaw), metaVM != classVM,
               let metaData = readBytes(atVM: metaVM, count: 40),
               let metaBits = metaData.rivetReadUInt64(at: 32, bigEndian: bigEndian),
               let metaROVM = resolveClassROPointer(metaBits),
               let metaRO = readBytes(atVM: metaROVM, count: 40),
               let metaMethodsPtr = metaRO.rivetReadUInt64(at: 32, bigEndian: bigEndian),
               let metaMethodsVM = resolvePointer(metaMethodsPtr) {
                classMethods = parseMethodList(atVM: metaMethodsVM, isClassMethod: true)
            }

            return ObjCClassInfo(
                name: name,
                superclassName: superName,
                isSwiftClass: isSwiftClass,
                vmAddress: classVM,
                protocols: adoptedProtocols,
                ivars: ivars,
                properties: properties,
                instanceMethods: instanceMethods,
                classMethods: classMethods
            )
        }

        private func parseProtocol(atVM protoVM: UInt64) -> ObjCProtocolInfo? {
            guard let data = readBytes(atVM: protoVM, count: 64),
                  let namePtr = data.rivetReadUInt64(at: 8, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                return nil
            }
            let protosPtr = data.rivetReadUInt64(at: 16, bigEndian: bigEndian) ?? 0
            let instMethodsPtr = data.rivetReadUInt64(at: 24, bigEndian: bigEndian) ?? 0
            let clsMethodsPtr = data.rivetReadUInt64(at: 32, bigEndian: bigEndian) ?? 0
            let optInstPtr = data.rivetReadUInt64(at: 40, bigEndian: bigEndian) ?? 0
            let optClsPtr = data.rivetReadUInt64(at: 48, bigEndian: bigEndian) ?? 0
            let propsPtr = data.rivetReadUInt64(at: 56, bigEndian: bigEndian) ?? 0

            return ObjCProtocolInfo(
                name: name,
                vmAddress: protoVM,
                adoptedProtocols: resolvePointer(protosPtr).map { parseProtocolNameList(atVM: $0) } ?? [],
                instanceMethods: resolvePointer(instMethodsPtr).map { parseMethodList(atVM: $0, isClassMethod: false) } ?? [],
                classMethods: resolvePointer(clsMethodsPtr).map { parseMethodList(atVM: $0, isClassMethod: true) } ?? [],
                optionalInstanceMethods: resolvePointer(optInstPtr).map { parseMethodList(atVM: $0, isClassMethod: false) } ?? [],
                optionalClassMethods: resolvePointer(optClsPtr).map { parseMethodList(atVM: $0, isClassMethod: true) } ?? [],
                properties: resolvePointer(propsPtr).map { parsePropertyList(atVM: $0) } ?? []
            )
        }

        private func parseCategory(atVM catVM: UInt64) -> ObjCCategoryInfo? {
            guard let data = readBytes(atVM: catVM, count: 48),
                  let namePtr = data.rivetReadUInt64(at: 0, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                return nil
            }
            let clsPtr = data.rivetReadUInt64(at: 8, bigEndian: bigEndian) ?? 0
            let instMethodsPtr = data.rivetReadUInt64(at: 16, bigEndian: bigEndian) ?? 0
            let clsMethodsPtr = data.rivetReadUInt64(at: 24, bigEndian: bigEndian) ?? 0
            let protosPtr = data.rivetReadUInt64(at: 32, bigEndian: bigEndian) ?? 0
            let propsPtr = data.rivetReadUInt64(at: 40, bigEndian: bigEndian) ?? 0

            return ObjCCategoryInfo(
                name: name,
                className: resolveClassName(fromClassPointer: clsPtr),
                vmAddress: catVM,
                protocols: resolvePointer(protosPtr).map { parseProtocolNameList(atVM: $0) } ?? [],
                instanceMethods: resolvePointer(instMethodsPtr).map { parseMethodList(atVM: $0, isClassMethod: false) } ?? [],
                classMethods: resolvePointer(clsMethodsPtr).map { parseMethodList(atVM: $0, isClassMethod: true) } ?? [],
                properties: resolvePointer(propsPtr).map { parsePropertyList(atVM: $0) } ?? []
            )
        }

        // MARK: - Pointer & VM Reading Helpers

        func resolveClassROPointer(_ bitsRaw: UInt64) -> UInt64? {
            let masked = bitsRaw & ObjCMetadataParser.fastDataMask64
            if fileOffset(forVM: masked) != nil {
                return masked
            }
            if let resolved = resolvePointer(bitsRaw & ~UInt64(0x7)) {
                let aligned = resolved & ObjCMetadataParser.fastDataMask64
                if fileOffset(forVM: aligned) != nil {
                    return aligned
                }
                return resolved
            }
            return nil
        }

        func resolveClassName(fromClassPointer rawPtr: UInt64) -> String? {
            guard rawPtr != 0 else { return nil }
            if let targetVM = resolvePointer(rawPtr),
               let clsData = readBytes(atVM: targetVM, count: 40),
               let bits = clsData.rivetReadUInt64(at: 32, bigEndian: bigEndian),
               let roVM = resolveClassROPointer(bits),
               let roData = readBytes(atVM: roVM, count: 32),
               let namePtr = roData.rivetReadUInt64(at: 24, bigEndian: bigEndian),
               let name = readCStringPointer(namePtr),
               !name.isEmpty {
                return name
            }
            if let fmt = pointerFormat,
               case .bind(let ordinal, _, _) = MachOChainedFixupsDecoder.decodePointer(
                   rawPtr,
                   pointerFormat: fmt,
                   baseVMAddress: baseVMAddress
               ),
               Int(ordinal) < chainedImports.count {
                let sym = chainedImports[Int(ordinal)].symbolName
                if sym.hasPrefix("_OBJC_CLASS_$_") {
                    return String(sym.dropFirst("_OBJC_CLASS_$_".count))
                }
                return sym
            }
            return nil
        }

        func resolvePointer(_ raw: UInt64) -> UInt64? {
            MachOChainedFixupsDecoder.resolvePointerToVMAddress(
                raw,
                pointerFormat: pointerFormat,
                baseVMAddress: baseVMAddress,
                segments: segments
            )
        }

        func fileOffset(forVM vm: UInt64) -> UInt64? {
            for seg in segments {
                if let off = seg.fileOffset(forVMAddress: vm) {
                    return off
                }
            }
            return nil
        }

        func readBytes(atVM vm: UInt64, count: Int) -> Data? {
            guard count >= 0, let off = fileOffset(forVM: vm) else { return nil }
            return try? source.readSlice(
                sliceOffset: sliceOffset,
                sliceSize: sliceSize,
                relativeOffset: off,
                count: count
            )
        }

        func readCStringPointer(_ rawPtr: UInt64) -> String? {
            guard let vm = resolvePointer(rawPtr) else { return nil }
            return readCString(atVM: vm)
        }

        func readCString(atVM vm: UInt64, maxLength: Int = 512) -> String? {
            guard let off = fileOffset(forVM: vm), off < sliceSize else { return nil }
            let available = Int(min(sliceSize - off, UInt64(maxLength)))
            guard available > 0,
                  let raw = try? source.readSlice(
                      sliceOffset: sliceOffset,
                      sliceSize: sliceSize,
                      relativeOffset: off,
                      count: available
                  ) else {
                return nil
            }
            return raw.rivetReadCString(at: 0, maxLength: available)
        }

        func addSignedOffset(_ base: UInt64, _ delta: Int32) -> UInt64? {
            let (sum, ov) = Int64(bitPattern: base).addingReportingOverflow(Int64(delta))
            guard !ov, sum >= 0 else { return nil }
            return UInt64(bitPattern: sum)
        }
    }
}
