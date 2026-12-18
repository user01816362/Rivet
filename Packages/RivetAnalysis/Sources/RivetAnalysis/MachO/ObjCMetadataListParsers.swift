import Foundation
import RivetCore

/// Extension on `ObjCMetadataParser.Context` decoding method, ivar, property, and protocol lists.
extension ObjCMetadataParser.Context {
    private static let maxMethodsPerList = 2_048
    private static let maxIvarsPerList = 1_024
    private static let maxPropertiesPerList = 1_024
    private static let maxAdoptedProtocols = 128

    func parseMethodList(atVM listVM: UInt64, isClassMethod: Bool) -> [ObjCMethodInfo] {
        guard let header = readBytes(atVM: listVM, count: 8),
              let entsizeAndFlags = header.rivetReadUInt32(at: 0, bigEndian: bigEndian),
              let countRaw = header.rivetReadUInt32(at: 4, bigEndian: bigEndian) else {
            return []
        }
        let isRelative = (entsizeAndFlags & 0x8000_0000) != 0
        let isDirectSelector = (entsizeAndFlags & 0x4000_0000) != 0
        let rawEntSize = Int(entsizeAndFlags & 0x0000_FFFF)
        let entSize = isRelative ? max(rawEntSize, 12) : max(rawEntSize, 24)
        let count = Int(min(countRaw, UInt32(Self.maxMethodsPerList)))
        guard count > 0, entSize <= 64 else { return [] }

        let (bodyBytes, mulOv) = count.multipliedReportingOverflow(by: entSize)
        guard !mulOv, bodyBytes <= BoundedFileReader.maxSingleReadBytes,
              let body = readBytes(atVM: listVM + 8, count: bodyBytes) else {
            return []
        }

        var methods: [ObjCMethodInfo] = []
        methods.reserveCapacity(count)

        for idx in 0..<count {
            let off = idx * entSize
            if isRelative {
                guard let nameRelRaw = body.rivetReadUInt32(at: off, bigEndian: bigEndian),
                      let typesRelRaw = body.rivetReadUInt32(at: off + 4, bigEndian: bigEndian),
                      let impRelRaw = body.rivetReadUInt32(at: off + 8, bigEndian: bigEndian) else {
                    break
                }
                let entryVM = listVM + 8 + UInt64(off)
                let nameTarget = addSignedOffset(entryVM, Int32(bitPattern: nameRelRaw))
                let typesTarget = addSignedOffset(entryVM + 4, Int32(bitPattern: typesRelRaw))
                let impVM = addSignedOffset(entryVM + 8, Int32(bitPattern: impRelRaw)) ?? 0

                let selName: String? = nameTarget.flatMap { target in
                    if isDirectSelector {
                        return readCString(atVM: target)
                    }
                    if let ptrData = readBytes(atVM: target, count: 8),
                       let selPtr = ptrData.rivetReadUInt64(at: 0, bigEndian: bigEndian),
                       let resolved = readCStringPointer(selPtr), !resolved.isEmpty {
                        return resolved
                    }
                    return readCString(atVM: target)
                }
                guard let selName, !selName.isEmpty else { continue }
                let types = typesTarget.flatMap { readCString(atVM: $0) } ?? ""
                methods.append(
                    ObjCMethodInfo(
                        name: selName,
                        typeEncoding: types,
                        implementationAddress: impVM,
                        isClassMethod: isClassMethod
                    )
                )
            } else {
                guard let selPtr = body.rivetReadUInt64(at: off, bigEndian: bigEndian),
                      let typesPtr = body.rivetReadUInt64(at: off + 8, bigEndian: bigEndian),
                      let impPtr = body.rivetReadUInt64(at: off + 16, bigEndian: bigEndian),
                      let selName = readCStringPointer(selPtr),
                      !selName.isEmpty else {
                    continue
                }
                let types = readCStringPointer(typesPtr) ?? ""
                let impVM = resolvePointer(impPtr) ?? impPtr
                methods.append(
                    ObjCMethodInfo(
                        name: selName,
                        typeEncoding: types,
                        implementationAddress: impVM,
                        isClassMethod: isClassMethod
                    )
                )
            }
        }
        return methods
    }

    func parseIvarList(atVM listVM: UInt64) -> [ObjCIvarInfo] {
        guard let header = readBytes(atVM: listVM, count: 8),
              let rawEnt = header.rivetReadUInt32(at: 0, bigEndian: bigEndian),
              let countRaw = header.rivetReadUInt32(at: 4, bigEndian: bigEndian) else {
            return []
        }
        let entSize = max(Int(rawEnt & 0xFFFF), 32)
        let count = Int(min(countRaw, UInt32(Self.maxIvarsPerList)))
        guard count > 0, entSize <= 64 else { return [] }
        let (bodyBytes, ov) = count.multipliedReportingOverflow(by: entSize)
        guard !ov, bodyBytes <= BoundedFileReader.maxSingleReadBytes,
              let body = readBytes(atVM: listVM + 8, count: bodyBytes) else {
            return []
        }

        var ivars: [ObjCIvarInfo] = []
        ivars.reserveCapacity(count)
        for idx in 0..<count {
            let off = idx * entSize
            guard let offsetPtr = body.rivetReadUInt64(at: off, bigEndian: bigEndian),
                  let namePtr = body.rivetReadUInt64(at: off + 8, bigEndian: bigEndian),
                  let typePtr = body.rivetReadUInt64(at: off + 16, bigEndian: bigEndian),
                  let size = body.rivetReadUInt32(at: off + 28, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                continue
            }
            let ivarOffset: UInt32? = resolvePointer(offsetPtr)
                .flatMap { readBytes(atVM: $0, count: 4) }
                .flatMap { $0.rivetReadUInt32(at: 0, bigEndian: bigEndian) }
            let typeEnc = readCStringPointer(typePtr) ?? ""
            ivars.append(ObjCIvarInfo(name: name, typeEncoding: typeEnc, offset: ivarOffset, size: size))
        }
        return ivars
    }

    func parsePropertyList(atVM listVM: UInt64) -> [ObjCPropertyInfo] {
        guard let header = readBytes(atVM: listVM, count: 8),
              let rawEnt = header.rivetReadUInt32(at: 0, bigEndian: bigEndian),
              let countRaw = header.rivetReadUInt32(at: 4, bigEndian: bigEndian) else {
            return []
        }
        let entSize = max(Int(rawEnt & 0xFFFF), 16)
        let count = Int(min(countRaw, UInt32(Self.maxPropertiesPerList)))
        guard count > 0, entSize <= 64 else { return [] }
        let (bodyBytes, ov) = count.multipliedReportingOverflow(by: entSize)
        guard !ov, bodyBytes <= BoundedFileReader.maxSingleReadBytes,
              let body = readBytes(atVM: listVM + 8, count: bodyBytes) else {
            return []
        }

        var props: [ObjCPropertyInfo] = []
        props.reserveCapacity(count)
        for idx in 0..<count {
            let off = idx * entSize
            guard let namePtr = body.rivetReadUInt64(at: off, bigEndian: bigEndian),
                  let attrPtr = body.rivetReadUInt64(at: off + 8, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                continue
            }
            let attrs = readCStringPointer(attrPtr) ?? ""
            props.append(ObjCPropertyInfo(name: name, attributes: attrs))
        }
        return props
    }

    func parseProtocolNameList(atVM listVM: UInt64) -> [String] {
        guard let countData = readBytes(atVM: listVM, count: 8),
              let countRaw = countData.rivetReadUInt64(at: 0, bigEndian: bigEndian) else {
            return []
        }
        let count = Int(min(countRaw, UInt64(Self.maxAdoptedProtocols)))
        guard count > 0, let body = readBytes(atVM: listVM + 8, count: count * 8) else {
            return []
        }
        var names: [String] = []
        for idx in 0..<count {
            guard let protoPtr = body.rivetReadUInt64(at: idx * 8, bigEndian: bigEndian),
                  let protoVM = resolvePointer(protoPtr),
                  let protoHeader = readBytes(atVM: protoVM, count: 16),
                  let namePtr = protoHeader.rivetReadUInt64(at: 8, bigEndian: bigEndian),
                  let name = readCStringPointer(namePtr),
                  !name.isEmpty else {
                continue
            }
            names.append(name)
        }
        return names
    }
}
