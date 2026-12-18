import Foundation

/// Parsed Mach-O 64-bit section descriptor (`section_64`).
public struct MachOSectionInfo: Codable, Hashable, Sendable {
    public let segmentName: String
    public let sectionName: String
    public let vmAddress: UInt64
    public let size: UInt64
    public let fileOffset: UInt64
    public let alignmentPower: UInt32
    public let flags: UInt32

    public var qualifiedName: String {
        "\(segmentName),\(sectionName)"
    }

    public init(
        segmentName: String,
        sectionName: String,
        vmAddress: UInt64,
        size: UInt64,
        fileOffset: UInt64,
        alignmentPower: UInt32,
        flags: UInt32
    ) {
        self.segmentName = segmentName
        self.sectionName = sectionName
        self.vmAddress = vmAddress
        self.size = size
        self.fileOffset = fileOffset
        self.alignmentPower = alignmentPower
        self.flags = flags
    }
}

/// Parsed Mach-O 64-bit segment descriptor (`LC_SEGMENT_64`).
public struct MachOSegmentInfo: Codable, Hashable, Sendable {
    public let name: String
    public let vmAddress: UInt64
    public let vmSize: UInt64
    public let fileOffset: UInt64
    public let fileSize: UInt64
    public let maxProtection: Int32
    public let initProtection: Int32
    public let flags: UInt32
    public let sections: [MachOSectionInfo]

    public init(
        name: String,
        vmAddress: UInt64,
        vmSize: UInt64,
        fileOffset: UInt64,
        fileSize: UInt64,
        maxProtection: Int32,
        initProtection: Int32,
        flags: UInt32,
        sections: [MachOSectionInfo]
    ) {
        self.name = name
        self.vmAddress = vmAddress
        self.vmSize = vmSize
        self.fileOffset = fileOffset
        self.fileSize = fileSize
        self.maxProtection = maxProtection
        self.initProtection = initProtection
        self.flags = flags
        self.sections = sections
    }

    public func fileOffset(forVMAddress address: UInt64) -> UInt64? {
        guard vmSize > 0, fileSize > 0, address >= vmAddress else { return nil }
        let delta = address - vmAddress
        guard delta < vmSize, delta < fileSize else { return nil }
        let (result, overflow) = fileOffset.addingReportingOverflow(delta)
        return overflow ? nil : result
    }

    public func vmAddress(forFileOffset offset: UInt64) -> UInt64? {
        guard fileSize > 0, vmSize > 0, offset >= fileOffset else { return nil }
        let delta = offset - fileOffset
        guard delta < fileSize, delta < vmSize else { return nil }
        let (result, overflow) = vmAddress.addingReportingOverflow(delta)
        return overflow ? nil : result
    }
}

/// Parsed `LC_BUILD_VERSION` (or legacy `LC_VERSION_MIN_*`) platform and SDK metadata.
public struct MachOBuildVersionInfo: Codable, Hashable, Sendable {
    public let platform: String
    public let platformCode: UInt32
    public let minOS: String
    public let sdkVersion: String

    public init(platform: String, platformCode: UInt32, minOS: String, sdkVersion: String) {
        self.platform = platform
        self.platformCode = platformCode
        self.minOS = minOS
        self.sdkVersion = sdkVersion
    }
}

/// Parsed `LC_ENCRYPTION_INFO_64` metadata (`cryptid != 0` indicates an encrypted slice).
public struct MachOEncryptionInfo: Codable, Hashable, Sendable {
    public let cryptOffset: UInt64
    public let cryptSize: UInt64
    public let cryptID: UInt32

    public var isEncrypted: Bool {
        cryptID != 0
    }

    public init(cryptOffset: UInt64, cryptSize: UInt64, cryptID: UInt32) {
        self.cryptOffset = cryptOffset
        self.cryptSize = cryptSize
        self.cryptID = cryptID
    }
}

/// Kind of Mach-O dynamic library load command.
public enum MachODylibKind: String, Codable, Hashable, Sendable {
    case load
    case weak
    case reexport
    case lazyLoad
    case upward
}

/// Parsed linked dynamic library dependency.
public struct MachODylibDependency: Codable, Hashable, Sendable {
    public let path: String
    public let kind: MachODylibKind
    public let compatibilityVersion: String
    public let currentVersion: String

    public init(
        path: String,
        kind: MachODylibKind,
        compatibilityVersion: String,
        currentVersion: String
    ) {
        self.path = path
        self.kind = kind
        self.compatibilityVersion = compatibilityVersion
        self.currentVersion = currentVersion
    }
}

/// Parsed `nlist_64` symbol record preserving raw name alongside a readable label.
public struct MachOSymbolRecord: Codable, Hashable, Sendable {
    public let rawName: String
    public let readableName: String
    public let sectionIndex: UInt8
    public let sectionName: String?
    public let address: UInt64
    public let isDefined: Bool
    public let isExternal: Bool
    public let isDebugStab: Bool

    public init(
        rawName: String,
        readableName: String,
        sectionIndex: UInt8,
        sectionName: String?,
        address: UInt64,
        isDefined: Bool,
        isExternal: Bool,
        isDebugStab: Bool = false
    ) {
        self.rawName = rawName
        self.readableName = readableName
        self.sectionIndex = sectionIndex
        self.sectionName = sectionName
        self.address = address
        self.isDefined = isDefined
        self.isExternal = isExternal
        self.isDebugStab = isDebugStab
    }
}

/// Bounded Objective-C, Swift type descriptor, and `__cstring` metadata summary.
public struct MachOMetadataSummary: Codable, Hashable, Sendable {
    public let objcClassCount: Int
    public let objcClassNames: [String]
    public let objcProtocolCount: Int
    public let objcProtocolNames: [String]
    public let swiftTypeDescriptorCount: Int
    public let cstringCount: Int
    public let cstrings: [String]

    public static let empty = MachOMetadataSummary(
        objcClassCount: 0,
        objcClassNames: [],
        objcProtocolCount: 0,
        objcProtocolNames: [],
        swiftTypeDescriptorCount: 0,
        cstringCount: 0,
        cstrings: []
    )

    public init(
        objcClassCount: Int,
        objcClassNames: [String],
        objcProtocolCount: Int,
        objcProtocolNames: [String],
        swiftTypeDescriptorCount: Int,
        cstringCount: Int,
        cstrings: [String]
    ) {
        self.objcClassCount = objcClassCount
        self.objcClassNames = objcClassNames
        self.objcProtocolCount = objcProtocolCount
        self.objcProtocolNames = objcProtocolNames
        self.swiftTypeDescriptorCount = swiftTypeDescriptorCount
        self.cstringCount = cstringCount
        self.cstrings = cstrings
    }
}

/// Parsed `LC_CODE_SIGNATURE` SuperBlob, CodeDirectory, and XML/DER entitlement summary.
public struct MachOCodeSignatureInfo: Codable, Hashable, Sendable {
    public let dataOffset: UInt64
    public let dataSize: UInt64
    public let isSigned: Bool
    public let isAdHoc: Bool
    public let hasEntitlementsXML: Bool
    public let hasEntitlementsDER: Bool
    public let entitlements: [String: String]
    public let codeDirectoryIdentifier: String?

    public init(
        dataOffset: UInt64,
        dataSize: UInt64,
        isSigned: Bool,
        isAdHoc: Bool,
        hasEntitlementsXML: Bool,
        hasEntitlementsDER: Bool,
        entitlements: [String: String],
        codeDirectoryIdentifier: String?
    ) {
        self.dataOffset = dataOffset
        self.dataSize = dataSize
        self.isSigned = isSigned
        self.isAdHoc = isAdHoc
        self.hasEntitlementsXML = hasEntitlementsXML
        self.hasEntitlementsDER = hasEntitlementsDER
        self.entitlements = entitlements
        self.codeDirectoryIdentifier = codeDirectoryIdentifier
    }
}

/// Parsed single-architecture Mach-O slice with `vmaddr <-> fileOffset` translation helpers.
public struct MachOSliceReport: Codable, Hashable, Sendable {
    public let architecture: String
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let fileType: String
    public let fileTypeCode: UInt32
    public let sliceOffset: UInt64
    public let sliceSize: UInt64
    public let uuid: String?
    public let buildVersion: MachOBuildVersionInfo?
    public let encryptionInfo: MachOEncryptionInfo?
    public let segments: [MachOSegmentInfo]
    public let linkedLibraries: [MachODylibDependency]
    public let rpaths: [String]
    public let symbols: [MachOSymbolRecord]
    public let hasSymtab: Bool
    public let declaredSymbolCount: Int
    public let metadataSummary: MachOMetadataSummary
    public let codeSignature: MachOCodeSignatureInfo?
    public let warnings: [AnalysisWarning]

    public init(
        architecture: String,
        cpuType: UInt32,
        cpuSubtype: UInt32,
        fileType: String,
        fileTypeCode: UInt32,
        sliceOffset: UInt64,
        sliceSize: UInt64,
        uuid: String?,
        buildVersion: MachOBuildVersionInfo?,
        encryptionInfo: MachOEncryptionInfo?,
        segments: [MachOSegmentInfo],
        linkedLibraries: [MachODylibDependency],
        rpaths: [String],
        symbols: [MachOSymbolRecord],
        hasSymtab: Bool,
        declaredSymbolCount: Int,
        metadataSummary: MachOMetadataSummary,
        codeSignature: MachOCodeSignatureInfo?,
        warnings: [AnalysisWarning]
    ) {
        self.architecture = architecture
        self.cpuType = cpuType
        self.cpuSubtype = cpuSubtype
        self.fileType = fileType
        self.fileTypeCode = fileTypeCode
        self.sliceOffset = sliceOffset
        self.sliceSize = sliceSize
        self.uuid = uuid
        self.buildVersion = buildVersion
        self.encryptionInfo = encryptionInfo
        self.segments = segments
        self.linkedLibraries = linkedLibraries
        self.rpaths = rpaths
        self.symbols = symbols
        self.hasSymtab = hasSymtab
        self.declaredSymbolCount = declaredSymbolCount
        self.metadataSummary = metadataSummary
        self.codeSignature = codeSignature
        self.warnings = warnings
    }

    /// Translates a virtual memory address to a slice-relative file offset.
    public func fileOffset(forVMAddress vmAddress: UInt64) -> UInt64? {
        for segment in segments {
            if let mapped = segment.fileOffset(forVMAddress: vmAddress) {
                return mapped
            }
        }
        return nil
    }

    /// Translates a virtual memory address to an absolute file offset (adding `sliceOffset`).
    public func absoluteFileOffset(forVMAddress vmAddress: UInt64) -> UInt64? {
        guard let relOffset = fileOffset(forVMAddress: vmAddress) else { return nil }
        let (absOffset, overflow) = sliceOffset.addingReportingOverflow(relOffset)
        return overflow ? nil : absOffset
    }

    /// Translates a slice-relative file offset to its mapped virtual memory address.
    public func vmAddress(forFileOffset fileOffset: UInt64) -> UInt64? {
        for segment in segments {
            if let mapped = segment.vmAddress(forFileOffset: fileOffset) {
                return mapped
            }
        }
        return nil
    }

    public var hasDWARFSections: Bool {
        segments.contains { $0.name == "__DWARF" }
    }
}

/// Complete Mach-O inspection report covering a thin binary or Universal FAT container.
public struct MachOBinaryReport: Codable, Hashable, Sendable {
    public let relativePath: String
    public let artifactDigest: String
    public let isUniversalFat: Bool
    public let isFat64: Bool
    public let totalBytes: UInt64
    public let slices: [MachOSliceReport]
    public let warnings: [AnalysisWarning]

    public init(
        relativePath: String,
        artifactDigest: String,
        isUniversalFat: Bool,
        isFat64: Bool,
        totalBytes: UInt64,
        slices: [MachOSliceReport],
        warnings: [AnalysisWarning]
    ) {
        self.relativePath = relativePath
        self.artifactDigest = artifactDigest
        self.isUniversalFat = isUniversalFat
        self.isFat64 = isFat64
        self.totalBytes = totalBytes
        self.slices = slices
        self.warnings = warnings
    }
}
