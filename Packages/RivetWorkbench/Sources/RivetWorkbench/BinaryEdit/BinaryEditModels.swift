import Foundation

/// A bounded hex/ASCII inspection page optionally paired with VM-address-aware ARM64 disassembly.
public struct HexPage: Codable, Hashable, Sendable {
    public let offset: UInt64
    public let totalFileSize: UInt64
    public let bytes: Data
    public let formattedLines: [String]
    public let arm64Summary: [String]
    public let baseVMAddress: UInt64?
    public let structuredInstructions: [ARM64InstructionLine]

    public init(
        offset: UInt64,
        totalFileSize: UInt64,
        bytes: Data,
        formattedLines: [String],
        arm64Summary: [String],
        baseVMAddress: UInt64? = nil,
        structuredInstructions: [ARM64InstructionLine] = []
    ) {
        self.offset = offset
        self.totalFileSize = totalFileSize
        self.bytes = Data(bytes)
        self.formattedLines = formattedLines
        self.arm64Summary = arm64Summary
        self.baseVMAddress = baseVMAddress
        self.structuredInstructions = structuredInstructions
    }

    private enum CodingKeys: String, CodingKey {
        case offset
        case totalFileSize
        case bytes
        case formattedLines
        case arm64Summary
        case baseVMAddress
        case structuredInstructions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.offset = try container.decode(UInt64.self, forKey: .offset)
        self.totalFileSize = try container.decode(UInt64.self, forKey: .totalFileSize)
        self.bytes = Data(try container.decode(Data.self, forKey: .bytes))
        self.formattedLines = try container.decode([String].self, forKey: .formattedLines)
        self.arm64Summary = try container.decode([String].self, forKey: .arm64Summary)
        self.baseVMAddress = try container.decodeIfPresent(UInt64.self, forKey: .baseVMAddress)
        self.structuredInstructions = try container.decodeIfPresent([ARM64InstructionLine].self, forKey: .structuredInstructions) ?? []
    }
}

/// A fixed-size, expected-bytes-guarded binary patch entry targeting a specific file offset.
public struct BinaryPatchEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let fileOffset: UInt64
    public let expectedBytes: Data
    public let replacementBytes: Data

    public init(
        id: String,
        label: String,
        fileOffset: UInt64,
        expectedBytes: Data,
        replacementBytes: Data
    ) {
        self.id = id
        self.label = label
        self.fileOffset = fileOffset
        self.expectedBytes = Data(expectedBytes)
        self.replacementBytes = Data(replacementBytes)
    }
}

/// Dry-run validation preview produced before applying any reversible scratch binary patch.
public struct BinaryPatchPreview: Codable, Hashable, Sendable {
    public let targetPath: String
    public let architecture: String
    public let originalSHA256: String
    public let entries: [BinaryPatchEntry]
    public let signatureImpactWarning: String
    public let isValid: Bool
    public let rejectionReason: String?

    public init(
        targetPath: String,
        architecture: String,
        originalSHA256: String,
        entries: [BinaryPatchEntry],
        signatureImpactWarning: String,
        isValid: Bool,
        rejectionReason: String?
    ) {
        self.targetPath = targetPath
        self.architecture = architecture
        self.originalSHA256 = originalSHA256
        self.entries = entries
        self.signatureImpactWarning = signatureImpactWarning
        self.isValid = isValid
        self.rejectionReason = rejectionReason
    }
}

/// Receipt proving a binary patch was applied strictly in a scratch copy alongside an immutable backup.
public struct BinaryPatchReceipt: Codable, Hashable, Sendable {
    public let scratchFileURL: URL
    public let backupFileURL: URL
    public let originalSHA256: String
    public let patchedSHA256: String
    public let appliedEntries: [BinaryPatchEntry]
    public let signatureInvalidated: Bool
    public let verifiedAfterWrite: Bool

    public init(
        scratchFileURL: URL,
        backupFileURL: URL,
        originalSHA256: String,
        patchedSHA256: String,
        appliedEntries: [BinaryPatchEntry],
        signatureInvalidated: Bool,
        verifiedAfterWrite: Bool
    ) {
        self.scratchFileURL = scratchFileURL
        self.backupFileURL = backupFileURL
        self.originalSHA256 = originalSHA256
        self.patchedSHA256 = patchedSHA256
        self.appliedEntries = appliedEntries
        self.signatureInvalidated = signatureInvalidated
        self.verifiedAfterWrite = verifiedAfterWrite
    }
}
