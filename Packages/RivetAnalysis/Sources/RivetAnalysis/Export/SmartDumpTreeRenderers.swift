import Foundation
import RivetCore

/// Bounded manifest, `SKILL.md` (< 4 KiB), load-command, symbol, string-bucket, and metadata
/// merge renderers supporting `SmartDumpTreeExporter`.
enum SmartDumpTreeRenderers {
    static func buildManifest(
        inventory: ArtifactInventory,
        parserSlug: String,
        profile: DumpProfile,
        targets: [SmartDumpTargetSummary]
    ) -> SmartDumpManifest {
        let encCount = inventory.warnings.filter(\.isEncryptionBoundary).count
        return SmartDumpManifest(
            artifactName: inventory.artifactName,
            artifactDigest: inventory.artifactDigest,
            parserVersion: inventory.parserVersion,
            parserSlug: parserSlug,
            profile: profile,
            generatedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
            bundleIdentifier: inventory.bundle?.bundleIdentifier,
            shortVersion: inventory.bundle?.shortVersion,
            warningCount: inventory.warnings.count,
            encryptionBoundaryCount: encCount,
            totalTargetCount: targets.count,
            targets: targets,
            topLevelFiles: [
                "SKILL.md",
                "manifest.json",
                "bundle/Info.plist",
                "bundle/PrivacyInfo.xcprivacy",
                "bundle/localizations.json",
                "targets/"
            ]
        )
    }

    static func encodeBoundedManifest(_ manifest: SmartDumpManifest, maxBytes: Int) throws -> Data {
        let encoder = makeJSONEncoder()
        let full = try encoder.encode(manifest)
        if full.count < maxBytes {
            return full
        }
        var keepCount = min(manifest.targets.count, 32)
        while keepCount >= 0 {
            let trimmed = SmartDumpManifest(
                artifactName: manifest.artifactName,
                artifactDigest: manifest.artifactDigest,
                parserVersion: manifest.parserVersion,
                parserSlug: manifest.parserSlug,
                profile: manifest.profile,
                generatedAt: manifest.generatedAt,
                bundleIdentifier: manifest.bundleIdentifier,
                shortVersion: manifest.shortVersion,
                warningCount: manifest.warningCount,
                encryptionBoundaryCount: manifest.encryptionBoundaryCount,
                totalTargetCount: manifest.totalTargetCount,
                targets: Array(manifest.targets.prefix(keepCount)),
                topLevelFiles: manifest.topLevelFiles
            )
            let compactEncoder = JSONEncoder()
            compactEncoder.outputFormatting = [.sortedKeys]
            compactEncoder.dateEncodingStrategy = .iso8601
            let encoded = try compactEncoder.encode(trimmed)
            if encoded.count < maxBytes {
                return encoded
            }
            if keepCount == 0 { return encoded }
            keepCount /= 2
        }
        return full
    }

    static func renderSkillMarkdown(
        inventory: ArtifactInventory,
        manifest: SmartDumpManifest,
        profile: DumpProfile,
        maxBytes: Int
    ) -> String {
        var lines: [String] = []
        lines.append("# Rivet Smart Dump Index")
        lines.append("")
        lines.append("- **Artifact:** `\(inventory.artifactName)`")
        lines.append("- **SHA-256:** `\(inventory.artifactDigest)`")
        lines.append("- **Parser:** `\(inventory.parserVersion)` · **Profile:** `\(profile.rawValue)`")
        if let bid = inventory.bundle?.bundleIdentifier {
            lines.append("- **Bundle ID:** `\(bid)` (\(inventory.bundle?.shortVersion ?? "n/a"))")
        }
        lines.append("- **Targets:** \(manifest.totalTargetCount) · **Warnings:** \(manifest.warningCount) · **Encryption Boundaries:** \(manifest.encryptionBoundaryCount)")
        lines.append("")
        lines.append("## Targets")
        lines.append("")
        lines.append("| Slug | Arch | Encrypted | Symbols | ObjC | Swift | Strings |")
        lines.append("| --- | --- | --- | ---: | ---: | ---: | ---: |")
        for t in manifest.targets.prefix(16) {
            let arches = t.architectures.joined(separator: ",")
            lines.append("| `\(t.slug)` | `\(arches)` | \(t.isEncrypted ? "yes" : "no") | \(t.symbolCount) | \(t.objcClassCount) | \(t.swiftTypeCount) | \(t.stringCount) |")
        }
        if manifest.targets.count > 16 {
            lines.append("")
            lines.append("_\(manifest.targets.count - 16) additional targets listed in `manifest.json`._")
        }

        let encWarnings = inventory.warnings.filter(\.isEncryptionBoundary)
        if !encWarnings.isEmpty {
            lines.append("")
            lines.append("## Encryption Boundaries")
            for w in encWarnings.prefix(6) {
                lines.append("- `\(w.relativePath)`: \(w.message)")
            }
        }

        lines.append("")
        lines.append("## File Map & Search Recipes")
        lines.append("- `manifest.json` — lightweight digest & target index")
        lines.append("- `bundle/{Info.plist,PrivacyInfo.xcprivacy,localizations.json}`")
        lines.append("- `targets/<slug>/{macho.json,load_commands.txt,entitlements.plist,der_entitlements.xml}`")
        if profile != .quickTriage {
            lines.append("- `targets/<slug>/headers/{ObjC.h,SwiftTypes.swift}`")
            lines.append("- `targets/<slug>/{symbols.txt,strings.txt}` & `strings/{urls,schemes,paths,identifiers}.txt`")
        } else {
            lines.append("- `targets/<slug>/strings/{urls,schemes}.txt`")
        }

        var text = lines.joined(separator: "\n") + "\n"
        let utf8Bytes = Array(text.utf8)
        if utf8Bytes.count >= maxBytes {
            let suffix = "\n...(truncated to <4 KiB; see manifest.json)\n"
            let budget = max(0, maxBytes - 1 - suffix.utf8.count)
            text = String(decoding: utf8Bytes.prefix(budget), as: UTF8.self) + suffix
        }
        return text
    }

    static func renderLoadCommands(for binary: MachOBinaryReport) -> String {
        var lines: [String] = []
        for slice in binary.slices {
            lines.append("=== Slice \(slice.architecture) (offset=0x\(String(slice.sliceOffset, radix: 16))) ===")
            for (idx, lc) in slice.loadCommands.enumerated() {
                let detail = lc.detail.map { "  \($0)" } ?? ""
                lines.append("[\(idx)] \(lc.name) (size=\(lc.size))\(detail)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func renderSymbols(for binary: MachOBinaryReport) -> String {
        var lines: [String] = []
        for slice in binary.slices {
            lines.append("# Slice \(slice.architecture)")
            for sym in slice.symbols where !sym.isDebugStab {
                let rawHex = String(sym.address, radix: 16)
                let paddedHex = rawHex.count < 16 ? String(repeating: "0", count: 16 - rawHex.count) + rawHex : rawHex
                let sec = sym.sectionName ?? "UNDEF"
                let readable = sym.demangledName ?? sym.readableName
                lines.append("0x\(paddedHex) [\(sec)] \(sym.rawName)  // \(readable)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func writeStringBucket(_ items: [ExtractedBinaryString], to url: URL) throws {
        let content = items.map { item in
            let vmHex = String(item.virtualAddress, radix: 16)
            let offHex = String(item.fileOffset, radix: 16)
            return "0x\(vmHex) (off=0x\(offHex)) [\(item.sectionName)] \(item.value)"
        }.joined(separator: "\n") + (items.isEmpty ? "" : "\n")
        try Data(content.utf8).write(to: url, options: [.atomic])
    }

    static func mergeObjCMetadata(from slices: [MachOSliceReport]) -> ObjCMetadataDump {
        let dumps = slices.compactMap(\.objcMetadata)
        guard !dumps.isEmpty else { return .empty }
        if dumps.count == 1 { return dumps[0] }
        return ObjCMetadataDump(
            classes: Array(Set(dumps.flatMap(\.classes))).sorted { $0.name < $1.name },
            protocols: Array(Set(dumps.flatMap(\.protocols))).sorted { $0.name < $1.name },
            categories: Array(Set(dumps.flatMap(\.categories))).sorted { ($0.className ?? "", $0.name) < ($1.className ?? "", $1.name) }
        )
    }

    static func mergeSwiftMetadata(from slices: [MachOSliceReport]) -> SwiftMetadataDump {
        let dumps = slices.compactMap(\.swiftMetadata)
        guard !dumps.isEmpty else { return .empty }
        if dumps.count == 1 { return dumps[0] }
        return SwiftMetadataDump(
            types: Array(Set(dumps.flatMap(\.types))).sorted { $0.qualifiedName < $1.qualifiedName },
            protocols: Array(Set(dumps.flatMap(\.protocols))).sorted { $0.qualifiedName < $1.qualifiedName },
            conformances: Array(Set(dumps.flatMap(\.conformances))).sorted { ($0.typeName, $0.protocolName) < ($1.typeName, $1.protocolName) },
            associatedTypeRecordCount: dumps.reduce(0) { $0 + $1.associatedTypeRecordCount }
        )
    }

    static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
