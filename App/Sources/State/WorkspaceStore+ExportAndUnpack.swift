import Foundation
import RivetAnalysis
import RivetCore

extension WorkspaceStore {
    // MARK: - Unpacked Binary Cache & Smart Dump Tree Export (Seam Contract)

    /// Extracts or resolves a cached Mach-O binary under `Caches/RivetUnpacked/<digest>/<safeRelPath>`
    /// marked `isExcludedFromBackup = true` so `HexPatchInspectorView` NEVER falls back to compressed `.ipa` bytes.
    func resolveUnpackedBinaryURL(artifactDigest: String, binaryRelativePath: String) async -> URL? {
        guard let layout = activeLayout(),
              SafePath.isSafeSingleComponent(artifactDigest),
              !binaryRelativePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let matchedOriginal = originals.first { $0.digest == artifactDigest }
        let cacheRoot = unpackedBinariesRootURL

        return await Task.detached(priority: .userInitiated) {
            // 1. Direct non-archive workspace Mach-O file (e.g. Builds/MathProof/Builds/libRivetMath.dylib)
            if let directURL = try? SafePath.resolve(relativePath: binaryRelativePath, inside: layout.rootURL),
               FileManager.default.fileExists(atPath: directURL.path),
               let sniff = try? FileStructureSniffer.sniff(url: directURL),
               sniff.kind == .machOThin || sniff.kind == .machOFat {
                return directURL
            }

            guard let original = matchedOriginal,
                  let origURL = try? SafePath.resolve(relativePath: original.relativePath, inside: layout.rootURL),
                  FileManager.default.fileExists(atPath: origURL.path) else {
                return nil
            }

            // 2. Standalone Mach-O original imported directly into Originals/
            if let origSniff = try? FileStructureSniffer.sniff(url: origURL),
               origSniff.kind == .machOThin || origSniff.kind == .machOFat {
                return origURL
            }

            // 3. Extract requested member from .ipa / .zip archive into backup-excluded Caches/RivetUnpacked
            guard let zipReader = try? SafeZipArchiveReader(url: origURL),
                  let listing = try? zipReader.listEntries(),
                  let safeRelPath = try? SafeZipArchiveReader.validateArchivePath(binaryRelativePath) else {
                return nil
            }

            let entry = listing.entries.first(where: { $0.path == safeRelPath })
                ?? listing.entries.first(where: { $0.path.hasSuffix("/\(safeRelPath)") })
            guard let entry, !entry.isDirectory, !entry.isEncrypted, !entry.isSymlink else {
                return nil
            }

            let safeDigest = SafePath.sanitizedSlug(artifactDigest, fallback: "artifact")
            guard let destURL = try? SafePath.resolve(
                relativePath: "\(safeDigest)/\(entry.path)",
                inside: cacheRoot
            ) else {
                return nil
            }

            let fm = FileManager.default
            if fm.fileExists(atPath: destURL.path),
               let existingReader = try? BoundedFileReader(url: destURL),
               existingReader.fileSize == entry.uncompressedSize,
               existingReader.fileSize > 0 {
                try? APFSStorageHelper.setExcludedFromBackup(true, at: destURL)
                return destURL
            }

            let parentDir = destURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
                try? APFSStorageHelper.setExcludedFromBackup(true, at: cacheRoot)
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                let tempURL = parentDir.appendingPathComponent(
                    ".unpack-\(UUID().uuidString.lowercased().prefix(8))",
                    isDirectory: false
                )
                defer {
                    if fm.fileExists(atPath: tempURL.path) {
                        try? fm.removeItem(at: tempURL)
                    }
                }
                _ = try zipReader.extractEntryToFile(entry, destinationURL: tempURL)
                try? APFSStorageHelper.setExcludedFromBackup(true, at: tempURL)
                if fm.fileExists(atPath: destURL.path) {
                    _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: destURL)
                }
                try? APFSStorageHelper.setExcludedFromBackup(true, at: destURL)
                return destURL
            } catch {
                return nil
            }
        }.value
    }

    /// Exports an `ipsw`-style Smart Dump Tree atomically under `Evidence/<digest>/<parserSlug>/`
    /// while preserving cached `inventory.json` and the SQLite FTS5 / `all.jsonl` evidence index.
    func exportSmartDumpTree(
        for artifactDigest: String,
        profile: DumpProfile = .standard
    ) async throws -> SmartDumpTreeBundle {
        guard let layout = activeLayout() else {
            throw WorkspaceStoreError.noActiveProject
        }
        guard SafePath.isSafeSingleComponent(artifactDigest) else {
            throw WorkspaceStoreError.artifactNotFound(artifactDigest)
        }

        let cachedInv = inventories[artifactDigest]
        let original = originals.first { $0.digest == artifactDigest }
        let unpackedRoot = unpackedBinariesRootURL

        let result = try await Task.detached(priority: .userInitiated) {
            let inventory: ArtifactInventory
            if let original {
                inventory = try Self.ensureInventoryAndIndex(
                    for: original,
                    cached: cachedInv,
                    layout: layout,
                    unpackedRoot: unpackedRoot
                )
            } else if let cachedInv, cachedInv.parserVersion == RivetAnalysisConstants.parserVersion {
                inventory = cachedInv
            } else {
                throw WorkspaceStoreError.artifactNotFound(artifactDigest)
            }

            let receipt = try SmartDumpTreeExporter.export(
                inventory: inventory,
                evidenceRootURL: layout.url(for: .evidence),
                profile: profile
            )
            // Preserve versioned inventory.json and FTS5 index alongside SKILL.md / manifest.json / targets/.
            try? Self.saveInventoryAndIndex(inventory, in: layout)
            return (inventory, receipt)
        }.value

        inventories[artifactDigest] = result.0
        await refreshProjectFiles()
        return result.1
    }
}
