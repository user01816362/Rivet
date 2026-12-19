import Foundation
import RivetAnalysis
import RivetCore
import RivetWorkbench

/// Pure-Swift reverse-engineering CLI commands backed by `RivetCore`, `RivetAnalysis`,
/// and `RivetWorkbench`, strictly sandboxed to the active workspace via `SafePath`.
enum NativeRECommands {
    // MARK: - file

    static func runFile(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        let paths = arguments.filter { !$0.hasPrefix("-") }
        guard !paths.isEmpty else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "file: missing path operand")
        }

        var lines: [String] = []
        for raw in paths {
            do {
                let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(raw, context: context)
                let desc = try describeFileMagic(at: resolved.hostURL)
                lines.append("\(resolved.virtualPath): \(desc)")
            } catch {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "file: \(raw): \(error.localizedDescription)")
            }
        }
        return WorkspaceStageOutcome(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    // MARK: - macho / otool

    static func runMachO(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        guard let rawPath = arguments.first(where: { !$0.hasPrefix("-") }) else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "macho: usage: macho <path>")
        }
        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)
            let report = try MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath)
            return WorkspaceStageOutcome(exitCode: 0, stdout: formatMachOSummary(report))
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "macho: \(error.localizedDescription)")
        }
    }

    static func runOtool(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var showHeader = false
        var showLoadCommands = false
        var showLibraries = false
        var showSections = false
        var targetPath: String?

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "h": showHeader = true
                    case "l": showLoadCommands = true
                    case "L": showLibraries = true
                    case "S": showSections = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "otool: unsupported flag '-\(ch)' (use -h, -l, -L, -S)")
                    }
                }
            } else {
                targetPath = arg
            }
        }
        guard let targetPath else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "otool: usage: otool [-h|-l|-L|-S] <path>")
        }
        if !showHeader && !showLoadCommands && !showLibraries && !showSections {
            showHeader = true
        }

        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(targetPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)
            let report = try MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath)
            var out: [String] = ["\(resolved.virtualPath):"]

            for slice in report.slices {
                if report.slices.count > 1 {
                    out.append("  [architecture \(slice.architecture)]")
                }
                if showHeader {
                    let pieFlag = (slice.hardening?.isPIE ?? false) ? "PIE" : "NO_PIE"
                    out.append("Mach header (\(slice.architecture)): filetype=\(slice.fileType) flags=0x\(hex(UInt64(slice.headerFlags), width: 8)) (\(pieFlag))")
                    if let uuid = slice.uuid { out.append("  UUID: \(uuid)") }
                    if let bv = slice.buildVersion {
                        out.append("  Platform: \(bv.platform) minOS=\(bv.minOS) SDK=\(bv.sdkVersion)")
                    }
                }
                if showLibraries {
                    if slice.linkedLibraries.isEmpty {
                        out.append("  (no linked dylibs)")
                    } else {
                        for lib in slice.linkedLibraries {
                            out.append("\t\(lib.path) (compat \(lib.compatibilityVersion), current \(lib.currentVersion)) [\(lib.kind.rawValue)]")
                        }
                    }
                }
                if showLoadCommands {
                    for (idx, cmd) in slice.loadCommands.enumerated() {
                        let detail = cmd.detail.map { " \($0)" } ?? ""
                        out.append("Load command \(idx): \(cmd.name) (cmdsize \(cmd.size))\(detail)")
                    }
                }
                if showSections {
                    for seg in slice.segments {
                        out.append("Segment \(seg.name): vm=0x\(hex(seg.vmAddress, width: 16)) vmsize=0x\(hex(seg.vmSize, width: 8)) fileoff=\(seg.fileOffset) filesize=\(seg.fileSize)")
                        for sec in seg.sections {
                            out.append("  Section \(sec.qualifiedName): addr=0x\(hex(sec.vmAddress, width: 16)) size=\(sec.size) offset=\(sec.fileOffset)")
                        }
                    }
                }
            }
            return WorkspaceStageOutcome(exitCode: 0, stdout: out.joined(separator: "\n") + "\n")
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "otool: \(error.localizedDescription)")
        }
    }

    // MARK: - nm

    static func runNM(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var undefinedOnly = false
        var externalOnly = false
        var demangle = false
        var targetPath: String?

        for arg in arguments {
            if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    switch ch {
                    case "u": undefinedOnly = true
                    case "g": externalOnly = true
                    case "C": demangle = true
                    default:
                        return WorkspaceStageOutcome(exitCode: 2, stderr: "nm: unsupported flag '-\(ch)'")
                    }
                }
            } else {
                targetPath = arg
            }
        }
        guard let targetPath else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "nm: usage: nm [-u|-g|-C] <path>")
        }

        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(targetPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)
            let report = try MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath)
            var lines: [String] = []
            for slice in report.slices {
                if report.slices.count > 1 {
                    lines.append("\(resolved.virtualPath) (for architecture \(slice.architecture)):")
                }
                for sym in slice.symbols where !sym.isDebugStab {
                    if undefinedOnly && sym.isDefined { continue }
                    if externalOnly && !sym.isExternal { continue }
                    let addrStr = sym.isDefined ? hex(sym.address, width: 16) : String(repeating: " ", count: 16)
                    let code: String
                    if !sym.isDefined {
                        code = "U"
                    } else if sym.sectionName?.contains("__text") == true {
                        code = sym.isExternal ? "T" : "t"
                    } else {
                        code = sym.isExternal ? "D" : "d"
                    }
                    let label = demangle ? (sym.demangledName ?? SymbolDemangler.demangle(sym.rawName)) : sym.rawName
                    lines.append("\(addrStr) \(code) \(label)")
                }
            }
            let out = lines.isEmpty ? "(no symbols)\n" : lines.joined(separator: "\n") + "\n"
            return WorkspaceStageOutcome(exitCode: 0, stdout: out)
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "nm: \(error.localizedDescription)")
        }
    }

    // MARK: - disasm

    static func runDisasm(
        arguments: [String],
        context: WorkspaceCommandContext
    ) -> WorkspaceStageOutcome {
        var count = 32
        var positional: [String] = []
        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-n", idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed > 0 {
                count = min(parsed, 512)
                idx += 2
            } else if !arg.hasPrefix("-") {
                positional.append(arg)
                idx += 1
            } else {
                idx += 1
            }
        }

        guard let rawPath = positional.first else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "disasm: usage: disasm <path> [offset] [-n count]")
        }

        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(rawPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)

            var fileOffset: UInt64 = 0
            var baseVM: UInt64 = 0
            var sectionHeader: String?

            if positional.count >= 2, let parsedOff = parseOffset(positional[1]) {
                fileOffset = parsedOff
                baseVM = parsedOff
                if let report = try? MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath),
                   let slice = report.slices.first,
                   let mappedVM = slice.vmAddress(forFileOffset: fileOffset) {
                    baseVM = mappedVM
                }
            } else if let report = try? MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath),
                      let slice = report.slices.first,
                      let textSec = slice.segments.flatMap(\.sections).first(where: { $0.sectionName == "__text" }) {
                let (absOff, ov) = slice.sliceOffset.addingReportingOverflow(textSec.fileOffset)
                if !ov {
                    fileOffset = absOff
                    baseVM = textSec.vmAddress
                    sectionHeader = "; \(resolved.virtualPath) [\(slice.architecture)] \(textSec.qualifiedName) @ 0x\(hex(baseVM, width: 16))"
                }
            }

            let byteCount = min(count * 4, 4_096)
            let bytes = try reader.readUpTo(offset: fileOffset, maxCount: byteCount)
            guard bytes.count >= 4 else {
                return WorkspaceStageOutcome(exitCode: 1, stderr: "disasm: insufficient bytes at offset 0x\(hex(fileOffset, width: 8))")
            }

            let instructions = ARM64DecoderSummary.disassemble(
                bytes: bytes,
                baseVMAddress: baseVM,
                baseFileOffset: fileOffset
            )
            var out: [String] = []
            if let sectionHeader { out.append(sectionHeader) }
            out.append(contentsOf: instructions.prefix(count).map(\.formattedLine))
            return WorkspaceStageOutcome(exitCode: 0, stdout: out.joined(separator: "\n") + "\n")
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "disasm: \(error.localizedDescription)")
        }
    }

    // MARK: - strings

    static func runStrings(
        arguments: [String],
        stdin: String?,
        context: WorkspaceCommandContext
    ) throws -> WorkspaceStageOutcome {
        var minLength = 4
        var targetPath: String?
        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "-n", idx + 1 < arguments.count, let parsed = Int(arguments[idx + 1]), parsed > 0 {
                minLength = min(parsed, 128)
                idx += 2
            } else if !arg.hasPrefix("-") {
                targetPath = arg
                idx += 1
            } else {
                idx += 1
            }
        }

        if targetPath == nil, let stdin {
            let extracted = extractPrintableStrings(from: Data(stdin.utf8), minLength: minLength)
            return WorkspaceStageOutcome(exitCode: 0, stdout: extracted.isEmpty ? "" : extracted.joined(separator: "\n") + "\n")
        }

        guard let targetPath else {
            return WorkspaceStageOutcome(exitCode: 2, stderr: "strings: usage: strings [-n min] <path>")
        }

        do {
            let resolved = try WorkspaceCommandEngine.resolveWorkspacePath(targetPath, context: context)
            let reader = try BoundedFileReader(url: resolved.hostURL)

            if let report = try? MachOBinaryParser.parse(reader: reader, relativePath: resolved.virtualPath),
               let slice = report.slices.first,
               !slice.extractedStrings.isEmpty {
                let lines = slice.extractedStrings
                    .filter { $0.value.count >= minLength }
                    .map { item -> String in
                        let category = BinaryStringExtractor.categorize(item.value).rawValue
                        return "0x\(hex(item.fileOffset, width: 8)) [\(category)] \(item.value)"
                    }
                return WorkspaceStageOutcome(exitCode: 0, stdout: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n")
            }

            let readLimit = Int(min(reader.fileSize, UInt64(WorkspaceCommandEngine.maxOutputBytes)))
            let data = try reader.readUpTo(offset: 0, maxCount: readLimit)
            let found = extractPrintableStrings(from: data, minLength: minLength)
            return WorkspaceStageOutcome(
                exitCode: 0,
                stdout: found.isEmpty ? "" : found.joined(separator: "\n") + "\n",
                wasTruncated: reader.fileSize > UInt64(readLimit)
            )
        } catch {
            return WorkspaceStageOutcome(exitCode: 1, stderr: "strings: \(error.localizedDescription)")
        }
    }

    // MARK: - Shared Helpers

    private static func describeFileMagic(at url: URL) throws -> String {
        let sniff = try FileStructureSniffer.sniff(url: url)
        if sniff.kind != .unknown {
            return "\(sniff.kind.rawValue) (\(sniff.detail))"
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return "directory"
        }
        let reader = try BoundedFileReader(url: url)
        let header = try reader.readUpTo(offset: 0, maxCount: 512)
        if header.count >= 4 {
            let b0 = header.rivetReadUInt8(at: 0) ?? 0
            let b1 = header.rivetReadUInt8(at: 1) ?? 0
            let b2 = header.rivetReadUInt8(at: 2) ?? 0
            let b3 = header.rivetReadUInt8(at: 3) ?? 0
            if b0 == 0x7F && b1 == 0x45 && b2 == 0x4C && b3 == 0x46 { return "ELF executable/object" }
            if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return "PNG image data" }
            if b0 == 0x25 && b1 == 0x50 && b2 == 0x44 && b3 == 0x46 { return "PDF document" }
            if b0 == 0x1F && b1 == 0x8B { return "gzip compressed data" }
            if b0 == 0xFD && b1 == 0x37 && b2 == 0x7A && b3 == 0x58 { return "XZ compressed data" }
        }
        if !header.contains(0), String(data: header, encoding: .utf8) != nil {
            return "UTF-8 text (\(reader.fileSize) bytes)"
        }
        return "data (\(reader.fileSize) bytes)"
    }

    private static func formatMachOSummary(_ report: MachOBinaryReport) -> String {
        var lines = [
            "Mach-O: \(report.relativePath) (\(report.totalBytes) bytes, \(report.isUniversalFat ? "Universal FAT" : "Thin"), \(report.slices.count) slice(s))"
        ]
        for slice in report.slices {
            lines.append("  Slice: \(slice.architecture) \(slice.fileType) (offset=\(slice.sliceOffset), size=\(slice.sliceSize))")
            if let uuid = slice.uuid { lines.append("    UUID: \(uuid)") }
            if let bv = slice.buildVersion {
                lines.append("    Build: \(bv.platform) minOS \(bv.minOS) / SDK \(bv.sdkVersion)")
            }
            if let enc = slice.encryptionInfo {
                lines.append("    Encrypted: \(enc.isEncrypted ? "YES (cryptid=\(enc.cryptID))" : "no")")
            }
            lines.append("    Segments: \(slice.segments.count), Linked Dylibs: \(slice.linkedLibraries.count), Symbols: \(slice.symbols.count)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func extractPrintableStrings(from data: Data, minLength: Int) -> [String] {
        let bytes = Array(data)
        var results: [String] = []
        var run: [UInt8] = []
        for b in bytes {
            if b >= 0x20 && b <= 0x7E {
                run.append(b)
            } else {
                if run.count >= minLength {
                    results.append(String(decoding: run, as: UTF8.self))
                }
                run.removeAll(keepingCapacity: true)
            }
        }
        if run.count >= minLength {
            results.append(String(decoding: run, as: UTF8.self))
        }
        return results
    }

    static func parseOffset(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.lowercased().hasPrefix("0x") {
            return UInt64(trimmed.dropFirst(2), radix: 16)
        }
        return UInt64(trimmed, radix: 10)
    }

    static func hex(_ value: UInt64, width: Int) -> String {
        let raw = String(value, radix: 16, uppercase: false)
        return raw.count < width ? String(repeating: "0", count: width - raw.count) + raw : raw
    }
}
