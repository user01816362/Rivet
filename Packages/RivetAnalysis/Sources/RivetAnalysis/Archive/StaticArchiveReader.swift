import Foundation
import RivetCore

/// Single member record parsed from a BSD/Unix `!<arch>\n` `.a` static library archive.
public struct StaticArchiveMemberRecord: Identifiable, Codable, Hashable, Sendable {
    public var id: String { "\(fileOffset):\(name)" }
    public let name: String
    public let fileOffset: UInt64
    public let payloadOffset: UInt64
    public let size: UInt64
    public let isSymdef: Bool
    public let isMachO: Bool
    public let machOReport: MachOBinaryReport?

    public init(
        name: String,
        fileOffset: UInt64,
        payloadOffset: UInt64,
        size: UInt64,
        isSymdef: Bool,
        isMachO: Bool,
        machOReport: MachOBinaryReport? = nil
    ) {
        self.name = name
        self.fileOffset = fileOffset
        self.payloadOffset = payloadOffset
        self.size = size
        self.isSymdef = isSymdef
        self.isMachO = isMachO
        self.machOReport = machOReport
    }
}

/// Complete inspection report of a BSD `ar` `.a` static archive.
public struct StaticArchiveReport: Codable, Hashable, Sendable {
    public let relativePath: String
    public let totalBytes: UInt64
    public let members: [StaticArchiveMemberRecord]
    public let warnings: [AnalysisWarning]

    public init(
        relativePath: String,
        totalBytes: UInt64,
        members: [StaticArchiveMemberRecord],
        warnings: [AnalysisWarning]
    ) {
        self.relativePath = relativePath
        self.totalBytes = totalBytes
        self.members = members
        self.warnings = warnings
    }
}

/// Pure-Swift, overflow-safe BSD/Unix `ar` (`!<arch>\n`) `.a` static library reader.
/// Supports standard 16-byte names, BSD `#1/<len>` extended filenames, `__.SYMDEF` symbol tables,
/// and per-member Mach-O object slice parsing.
public enum StaticArchiveReader {
    private static let archiveMagic = Data("!<arch>\n".utf8)
    private static let memberHeaderSize: UInt64 = 60
    private static let maxMembers = 10_000
    private static let maxInMemoryMemberMachOBytes: UInt64 = 16 * 1024 * 1024

    /// Reads and parses a `.a` static archive from disk via `BoundedFileReader`.
    public static func read(
        url: URL,
        parseMachOSlices: Bool = true
    ) throws -> StaticArchiveReport {
        let reader = try BoundedFileReader(url: url)
        return try read(
            source: .file(reader),
            relativePath: url.lastPathComponent,
            parseMachOSlices: parseMachOSlices
        )
    }

    /// Reads and parses a `.a` static archive from an existing `BoundedFileReader`.
    public static func read(
        reader: BoundedFileReader,
        relativePath: String,
        parseMachOSlices: Bool = true
    ) throws -> StaticArchiveReport {
        try read(
            source: .file(reader),
            relativePath: relativePath,
            parseMachOSlices: parseMachOSlices
        )
    }

    /// Reads and parses a `.a` static archive from in-memory `Data` (safe for non-zero `startIndex`).
    public static func read(
        data: Data,
        relativePath: String = "<memory>.a",
        parseMachOSlices: Bool = true
    ) throws -> StaticArchiveReport {
        try read(
            source: .memory(Data(data)),
            relativePath: relativePath,
            parseMachOSlices: parseMachOSlices
        )
    }

    // MARK: - Core Parser

    private static func read(
        source: MachOByteSource,
        relativePath: String,
        parseMachOSlices: Bool
    ) throws -> StaticArchiveReport {
        guard source.totalSize >= 8 else {
            throw RivetAnalysisError.invalidStaticArchive(reason: "file shorter than 8-byte ar magic")
        }
        let magic = try source.read(offset: 0, count: 8)
        guard magic == archiveMagic else {
            throw RivetAnalysisError.invalidStaticArchive(reason: "missing '!<arch>\\n' header")
        }

        var members: [StaticArchiveMemberRecord] = []
        var warnings: [AnalysisWarning] = []
        var cursor: UInt64 = 8

        while cursor < source.totalSize {
            guard members.count < maxMembers else {
                warnings.append(
                    AnalysisWarning(
                        code: "ar.member-limit-reached",
                        relativePath: relativePath,
                        message: "Static archive exceeded \(maxMembers) members; stopped scanning."
                    )
                )
                break
            }

            let (headerEnd, hdrOv) = cursor.addingReportingOverflow(memberHeaderSize)
            guard !hdrOv, headerEnd <= source.totalSize else {
                throw RivetAnalysisError.invalidStaticArchive(reason: "truncated member header at offset \(cursor)")
            }

            let header = try source.read(offset: cursor, count: Int(memberHeaderSize))
            guard header.rivetReadUInt8(at: 58) == 0x60,
                  header.rivetReadUInt8(at: 59) == 0x0A else {
                throw RivetAnalysisError.invalidStaticArchive(reason: "invalid member header trailer at offset \(cursor)")
            }

            guard let rawNameSlice = header.rivetSlice(offset: 0, count: 16),
                  let rawSizeSlice = header.rivetSlice(offset: 48, count: 10) else {
                throw RivetAnalysisError.invalidStaticArchive(reason: "unable to slice member header fields")
            }

            let sizeText = String(decoding: rawSizeSlice, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawMemberSize = UInt64(sizeText) else {
                throw RivetAnalysisError.invalidStaticArchive(reason: "non-numeric member size '\(sizeText)'")
            }

            let (memberEnd, endOv) = headerEnd.addingReportingOverflow(rawMemberSize)
            guard !endOv, memberEnd <= source.totalSize else {
                throw RivetAnalysisError.invalidStaticArchive(reason: "member payload out of bounds at offset \(cursor)")
            }

            var memberName = String(decoding: rawNameSlice, as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            var payloadOffset = headerEnd
            var payloadSize = rawMemberSize

            // BSD extended filename (`#1/<length>`) stored at the start of the member payload
            if memberName.hasPrefix("#1/") {
                let lenText = String(memberName.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if let extLen = UInt64(lenText), extLen <= rawMemberSize, extLen <= 4_096 {
                    let nameData = try source.read(offset: headerEnd, count: Int(extLen))
                    if let nulIdx = nameData.firstIndex(of: 0) {
                        memberName = String(decoding: nameData[nameData.startIndex..<nulIdx], as: UTF8.self)
                    } else {
                        memberName = String(decoding: nameData, as: UTF8.self)
                    }
                    payloadOffset = headerEnd + extLen
                    payloadSize = rawMemberSize - extLen
                }
            } else if memberName.count > 1, memberName.hasSuffix("/") {
                memberName = String(memberName.dropLast())
            }

            let isSymdef = memberName.hasPrefix("__.SYMDEF") || memberName == "/" || memberName == "//"
            var isMachO = false
            var machOReport: MachOBinaryReport?

            if !isSymdef, payloadSize >= 28 {
                let sniffBytes = try source.read(offset: payloadOffset, count: Int(min(payloadSize, 512)))
                let sniff = FileStructureSniffer.sniff(
                    data: sniffBytes,
                    filename: memberName,
                    totalFileSize: payloadSize
                )
                if sniff.kind == .machOThin || sniff.kind == .machOFat {
                    isMachO = true
                    if parseMachOSlices, payloadSize <= maxInMemoryMemberMachOBytes {
                        do {
                            let memberBytes = try source.read(offset: payloadOffset, count: Int(payloadSize))
                            let memberPath = "\(relativePath)(\(memberName))"
                            machOReport = try MachOBinaryParser.parse(data: memberBytes, relativePath: memberPath)
                        } catch {
                            warnings.append(
                                AnalysisWarning(
                                    code: "ar.member-macho-failed",
                                    relativePath: "\(relativePath)(\(memberName))",
                                    message: "Failed to parse Mach-O member '\(memberName)': \(error.localizedDescription)"
                                )
                            )
                        }
                    }
                }
            }

            members.append(
                StaticArchiveMemberRecord(
                    name: memberName,
                    fileOffset: cursor,
                    payloadOffset: payloadOffset,
                    size: payloadSize,
                    isSymdef: isSymdef,
                    isMachO: isMachO,
                    machOReport: machOReport
                )
            )

            // Members are 2-byte aligned; odd sizes are followed by a single '\n' pad byte.
            let pad: UInt64 = (rawMemberSize % 2 == 1) ? 1 : 0
            let (nextCursor, nextOv) = memberEnd.addingReportingOverflow(pad)
            guard !nextOv else { break }
            cursor = min(nextCursor, source.totalSize)
        }

        return StaticArchiveReport(
            relativePath: relativePath,
            totalBytes: source.totalSize,
            members: members,
            warnings: warnings
        )
    }
}
