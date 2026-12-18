import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import UIKit

/// Shared neutral Graphite formatting, path resolution, and unpacked-binary jump helpers
/// for Rivet's inspector surfaces.
enum InspectorFormatting {
    static func formatBytes(_ bytes: UInt64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        return Int64(clamping: bytes).formatted(style)
    }

    static func formatSignedBytes(_ delta: Int64, locale: Locale) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        if delta == 0 {
            return Int64(0).formatted(style)
        }
        let magnitude = Int64(clamping: delta.magnitude)
        let formatted = magnitude.formatted(style)
        return delta > 0 ? "+\(formatted)" : "−\(formatted)"
    }

    static func hex(_ value: UInt64) -> String {
        "0x\(String(value, radix: 16))"
    }

    static func paddedHex(_ value: UInt64, width: Int = 8) -> String {
        let raw = String(value, radix: 16)
        if raw.count >= width {
            return "0x\(raw)"
        }
        return "0x\(String(repeating: "0", count: width - raw.count))\(raw)"
    }

    static func shortDigest(_ digest: String, prefixLength: Int = 12) -> String {
        String(digest.prefix(max(4, prefixLength)))
    }

    static func mapCertainty(
        _ certainty: RivetAnalysis.EvidenceCertainty
    ) -> RivetDesignSystem.EvidenceCertainty {
        switch certainty {
        case .observed:
            return .observed
        case .inferred:
            return .inferred
        }
    }

    static func categoryTitle(_ category: ResourceCategory) -> String {
        switch category {
        case .executables:
            return "Executables"
        case .frameworks:
            return "Frameworks"
        case .assetsAndResources:
            return "Assets & Resources"
        case .localizations:
            return "Localizations"
        case .metadata:
            return "Metadata"
        case .extensions:
            return "Extensions"
        case .other:
            return "Other"
        }
    }

    static func coordinateSummary(_ coord: EvidenceCoordinate) -> String {
        var parts: [String] = [coord.relativePath]
        if let arch = coord.architecture, !arch.isEmpty {
            parts.append(arch)
        }
        if let off = coord.fileOffset {
            parts.append("off \(hex(off))")
        }
        if let vm = coord.virtualAddress {
            parts.append("vm \(hex(vm))")
        }
        if let line = coord.sourceLine {
            parts.append("L\(line)")
        }
        return parts.joined(separator: " · ")
    }

    static func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    static func parseHexOrDecimal(_ raw: String, preferHex: Bool = false) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("0x") {
            return UInt64(trimmed.dropFirst(2), radix: 16)
        }
        if preferHex {
            return UInt64(trimmed, radix: 16)
        }
        return UInt64(trimmed, radix: 10)
    }

    static func workspaceRelativePath(for url: URL, in layout: ProjectWorkspaceLayout) -> String? {
        let candidates: [(root: String, file: String)] = [
            (
                layout.rootURL.standardizedFileURL.resolvingSymlinksInPath().path,
                url.standardizedFileURL.resolvingSymlinksInPath().path
            ),
            (
                layout.rootURL.standardizedFileURL.path,
                url.standardizedFileURL.path
            )
        ]
        for pair in candidates {
            let prefix = pair.root.hasSuffix("/") ? pair.root : pair.root + "/"
            if pair.file.hasPrefix(prefix) {
                let rel = String(pair.file.dropFirst(prefix.count))
                if !rel.isEmpty {
                    return rel
                }
            }
        }
        return nil
    }

    /// Resolves an unpacked binary URL (never silently opening a raw compressed `.ipa` / `.zip` archive),
    /// opens the Hex & Patch inspector, and positions the cursor at the requested offset / VM address.
    @MainActor
    static func resolveAndOpenHex(
        appState: RivetAppState,
        artifactDigest: String,
        binaryRelativePath: String,
        fileOffset: UInt64?,
        vmAddress: UInt64?,
        includeARM64: Bool
    ) async -> Bool {
        guard let layout = appState.workspaceStore.activeLayout() else { return false }

        var resolvedRelPath: String?
        if let unpackedURL = await appState.workspaceStore.resolveUnpackedBinaryURL(
            artifactDigest: artifactDigest,
            binaryRelativePath: binaryRelativePath
        ) {
            resolvedRelPath = workspaceRelativePath(for: unpackedURL, in: layout) ?? unpackedURL.path
        }

        if resolvedRelPath == nil,
           let directURL = try? SafePath.resolve(relativePath: binaryRelativePath, inside: layout.rootURL),
           FileManager.default.fileExists(atPath: directURL.path) {
            let ext = directURL.pathExtension.lowercased()
            if ext != "ipa" && ext != "zip" {
                resolvedRelPath = binaryRelativePath
            }
        }

        guard let targetRelPath = resolvedRelPath else { return false }

        var targetOffset = fileOffset
        if targetOffset == nil, let vm = vmAddress,
           let inventory = appState.workspaceStore.inventories[artifactDigest] {
            for binary in inventory.binaries
            where binary.relativePath == binaryRelativePath || binary.relativePath.hasSuffix(binaryRelativePath) {
                for slice in binary.slices {
                    if let mapped = slice.absoluteFileOffset(forVMAddress: vm) {
                        targetOffset = mapped
                        break
                    }
                }
                if targetOffset != nil { break }
            }
        }

        appState.openInspector(.hexPatch(relativePath: targetRelPath))
        await Task.yield()
        await appState.inspectorViewModel.openHexAt(
            relativePath: targetRelPath,
            offset: targetOffset ?? 0,
            vmAddress: vmAddress,
            includeARM64: includeARM64
        )
        return true
    }
}
