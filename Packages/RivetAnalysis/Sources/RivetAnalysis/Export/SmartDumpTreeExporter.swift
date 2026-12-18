import Darwin
import Foundation
import RivetCore

/// Atomically builds an `ipsw`-style organized reverse-engineering dump tree under
/// `<evidenceRoot>/<artifactDigest>/<parserSlug>/` with a `< 4 KiB` progressive-disclosure
/// `SKILL.md` index, `< 20 KiB` `manifest.json`, bundle metadata, and per-target Mach-O,
/// Objective-C/Swift headers, entitlements, symbols, and categorized strings.
public enum SmartDumpTreeExporter {
    public static let maxSkillMarkdownBytes = 4_096
    public static let maxManifestBytes = 20_480
    private static let maxZipEntryBytes: UInt64 = UInt64(BoundedFileReader.maxSingleReadBytes)

    /// Stages into `.staging-<uuid>` and atomically commits `<evidenceRootURL>/<digest>/<parserSlug>/`.
    public static func export(
        inventory: ArtifactInventory,
        evidenceRootURL: URL,
        profile: DumpProfile = .standard,
        exportZipTo zipDestinationURL: URL? = nil
    ) throws -> SmartDumpTreeReceipt {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: evidenceRootURL, withIntermediateDirectories: true)
        } catch {
            throw RivetAnalysisError.exportFailed(path: evidenceRootURL.path, reason: error.localizedDescription)
        }

        let safeDigest = SafePath.sanitizedSlug(inventory.artifactDigest, fallback: "artifact")
        let parserSlug = SafePath.sanitizedSlug(inventory.parserVersion, fallback: "v1")
        let digestDir = try SafePath.resolve(relativePath: safeDigest, inside: evidenceRootURL)
        try fm.createDirectory(at: digestDir, withIntermediateDirectories: true)

        let finalRoot = try SafePath.resolve(relativePath: "\(safeDigest)/\(parserSlug)", inside: evidenceRootURL)
        let stagingDir = evidenceRootURL.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: stagingDir)
            }
        }

        do {
            let bundleDir = stagingDir.appendingPathComponent("bundle", isDirectory: true)
            try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            try writeBundleMetadata(inventory: inventory, into: bundleDir, profile: profile)

            let targetsDir = stagingDir.appendingPathComponent("targets", isDirectory: true)
            try fm.createDirectory(at: targetsDir, withIntermediateDirectories: true)

            var usedSlugs: Set<String> = []
            var targetSummaries: [SmartDumpTargetSummary] = []
            var targetSlugsByPath: [String: String] = [:]

            for binary in inventory.binaries {
                let slug = uniqueTargetSlug(for: binary.relativePath, used: &usedSlugs)
                targetSlugsByPath[binary.relativePath] = slug
                let targetDir = try SafePath.resolve(relativePath: slug, inside: targetsDir)
                try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let summary = try writeTargetArtifacts(
                    binary: binary,
                    slug: slug,
                    into: targetDir,
                    profile: profile
                )
                targetSummaries.append(summary)
            }

            let manifest = SmartDumpTreeRenderers.buildManifest(
                inventory: inventory,
                parserSlug: parserSlug,
                profile: profile,
                targets: targetSummaries
            )
            let manifestData = try SmartDumpTreeRenderers.encodeBoundedManifest(
                manifest,
                maxBytes: maxManifestBytes
            )
            try manifestData.write(
                to: stagingDir.appendingPathComponent("manifest.json", isDirectory: false),
                options: [.atomic]
            )

            let skillMD = SmartDumpTreeRenderers.renderSkillMarkdown(
                inventory: inventory,
                manifest: manifest,
                profile: profile,
                maxBytes: maxSkillMarkdownBytes
            )
            try Data(skillMD.utf8).write(
                to: stagingDir.appendingPathComponent("SKILL.md", isDirectory: false),
                options: [.atomic]
            )

            if fm.fileExists(atPath: finalRoot.path) {
                _ = try fm.replaceItemAt(finalRoot, withItemAt: stagingDir)
            } else {
                try fm.moveItem(at: stagingDir, to: finalRoot)
            }
            committed = true

            var finalTargetDirs: [String: URL] = [:]
            let finalTargetsRoot = finalRoot.appendingPathComponent("targets", isDirectory: true)
            for (relPath, slug) in targetSlugsByPath {
                finalTargetDirs[relPath] = finalTargetsRoot.appendingPathComponent(slug, isDirectory: true)
            }

            var zipOutURL: URL?
            if let zipDestinationURL {
                try exportCacheExcludedZip(fromDumpDirectory: finalRoot, to: zipDestinationURL)
                zipOutURL = zipDestinationURL
            }

            return SmartDumpTreeReceipt(
                rootDirectoryURL: finalRoot,
                skillMarkdownURL: finalRoot.appendingPathComponent("SKILL.md", isDirectory: false),
                manifestURL: finalRoot.appendingPathComponent("manifest.json", isDirectory: false),
                targetDirectories: finalTargetDirs,
                zipExportURL: zipOutURL,
                manifest: manifest
            )
        } catch {
            throw RivetAnalysisError.exportFailed(path: finalRoot.path, reason: error.localizedDescription)
        }
    }

    /// Exports a committed dump directory into a deterministic, cache-excluded `.zip` archive.
    public static func exportCacheExcludedZip(
        fromDumpDirectory dumpRoot: URL,
        to destinationZipURL: URL
    ) throws {
        var entries: [(path: String, data: Data, compress: Bool)] = []
        try collectZipEntries(in: dumpRoot, rootURL: dumpRoot, prefix: "", into: &entries)
        entries.sort { $0.path < $1.path }

        let zipData = try MinimalZipBuilder.buildArchive(entries: entries)
        let parentDir = destinationZipURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try zipData.write(to: destinationZipURL, options: [.atomic])
        try? APFSStorageHelper.setExcludedFromBackup(true, at: destinationZipURL)
    }

    // MARK: - Bundle & Target Writers

    private static func writeBundleMetadata(
        inventory: ArtifactInventory,
        into bundleDir: URL,
        profile: DumpProfile
    ) throws {
        let infoPlistXML = DEREntitlementsDecoder.renderXMLPlist(
            from: inventory.bundle?.rawInfoPlist ?? [:]
        )
        try Data(infoPlistXML.utf8).write(
            to: bundleDir.appendingPathComponent("Info.plist", isDirectory: false),
            options: [.atomic]
        )

        let encoder = SmartDumpTreeRenderers.makeJSONEncoder()
        let privacyData = try encoder.encode(inventory.privacyManifests)
        try privacyData.write(
            to: bundleDir.appendingPathComponent("PrivacyInfo.xcprivacy", isDirectory: false),
            options: [.atomic]
        )

        let locData = try encoder.encode(inventory.localizations)
        try locData.write(
            to: bundleDir.appendingPathComponent("localizations.json", isDirectory: false),
            options: [.atomic]
        )

        if profile == .fullBundle {
            let entriesData = try encoder.encode(inventory.entries)
            try entriesData.write(
                to: bundleDir.appendingPathComponent("inventory_entries.json", isDirectory: false),
                options: [.atomic]
            )
            if let prov = inventory.provisioningProfile {
                let provData = try encoder.encode(prov)
                try provData.write(
                    to: bundleDir.appendingPathComponent("provisioning_profile.json", isDirectory: false),
                    options: [.atomic]
                )
            }
        }
    }

    private static func writeTargetArtifacts(
        binary: MachOBinaryReport,
        slug: String,
        into targetDir: URL,
        profile: DumpProfile
    ) throws -> SmartDumpTargetSummary {
        let fm = FileManager.default
        let encoder = SmartDumpTreeRenderers.makeJSONEncoder()

        let compactSlices = binary.slices.map { s in
            CompactMachOTargetDump.SliceDump(
                architecture: s.architecture,
                fileType: s.fileType,
                sliceOffset: s.sliceOffset,
                sliceSize: s.sliceSize,
                uuid: s.uuid,
                installName: s.installName,
                sourceVersion: s.sourceVersion,
                buildVersion: s.buildVersion,
                encryptionInfo: s.encryptionInfo,
                hardening: s.hardening,
                rpaths: s.rpaths,
                linkedLibraries: s.linkedLibraries,
                segments: s.segments,
                symbolCount: s.symbols.count,
                exportedSymbolCount: s.exportedSymbols.count,
                functionStartCount: s.functionStarts.count,
                objcClassCount: s.objcMetadata?.classes.count ?? s.metadataSummary.objcClassCount,
                swiftTypeCount: s.swiftMetadata?.types.count ?? s.metadataSummary.swiftTypeDescriptorCount,
                stringCount: max(s.extractedStrings.count, s.metadataSummary.cstringCount)
            )
        }
        let compactDump = CompactMachOTargetDump(
            relativePath: binary.relativePath,
            isUniversalFat: binary.isUniversalFat,
            totalBytes: binary.totalBytes,
            slices: compactSlices
        )
        try encoder.encode(compactDump).write(
            to: targetDir.appendingPathComponent("macho.json", isDirectory: false),
            options: [.atomic]
        )

        try Data(SmartDumpTreeRenderers.renderLoadCommands(for: binary).utf8).write(
            to: targetDir.appendingPathComponent("load_commands.txt", isDirectory: false),
            options: [.atomic]
        )

        var mergedEntitlements: [String: String] = [:]
        var mergedDEREntitlements: [String: String] = [:]
        for slice in binary.slices {
            if let sig = slice.codeSignature {
                for (k, v) in sig.entitlements { mergedEntitlements[k] = v }
                for (k, v) in sig.derEntitlements { mergedDEREntitlements[k] = v }
            }
        }
        try Data(DEREntitlementsDecoder.renderXMLPlist(from: mergedEntitlements).utf8).write(
            to: targetDir.appendingPathComponent("entitlements.plist", isDirectory: false),
            options: [.atomic]
        )
        try Data(DEREntitlementsDecoder.renderXMLPlist(from: mergedDEREntitlements).utf8).write(
            to: targetDir.appendingPathComponent("der_entitlements.xml", isDirectory: false),
            options: [.atomic]
        )

        let stringsDir = targetDir.appendingPathComponent("strings", isDirectory: true)
        try fm.createDirectory(at: stringsDir, withIntermediateDirectories: true)
        let allExtracted = binary.slices.flatMap(\.extractedStrings)
        let grouped = BinaryStringExtractor.groupByCategory(allExtracted)
        try SmartDumpTreeRenderers.writeStringBucket(grouped[.urls] ?? [], to: stringsDir.appendingPathComponent("urls.txt"))
        try SmartDumpTreeRenderers.writeStringBucket(grouped[.schemes] ?? [], to: stringsDir.appendingPathComponent("schemes.txt"))

        if profile != .quickTriage {
            try SmartDumpTreeRenderers.writeStringBucket(grouped[.paths] ?? [], to: stringsDir.appendingPathComponent("paths.txt"))
            try SmartDumpTreeRenderers.writeStringBucket(grouped[.identifiers] ?? [], to: stringsDir.appendingPathComponent("identifiers.txt"))
            try SmartDumpTreeRenderers.writeStringBucket(allExtracted, to: targetDir.appendingPathComponent("strings.txt"))
            try Data(SmartDumpTreeRenderers.renderSymbols(for: binary).utf8).write(
                to: targetDir.appendingPathComponent("symbols.txt", isDirectory: false),
                options: [.atomic]
            )

            let headersDir = targetDir.appendingPathComponent("headers", isDirectory: true)
            try fm.createDirectory(at: headersDir, withIntermediateDirectories: true)

            let mergedObjC = SmartDumpTreeRenderers.mergeObjCMetadata(from: binary.slices)
            let objcHeader = ObjCHeaderRenderer.renderHeader(from: mergedObjC, targetName: binary.relativePath)
            try Data(objcHeader.utf8).write(
                to: headersDir.appendingPathComponent("ObjC.h", isDirectory: false),
                options: [.atomic]
            )

            let mergedSwift = SmartDumpTreeRenderers.mergeSwiftMetadata(from: binary.slices)
            let swiftDecls = SwiftMetadataParser.renderSwiftTypes(from: mergedSwift, targetName: binary.relativePath)
            try Data(swiftDecls.utf8).write(
                to: headersDir.appendingPathComponent("SwiftTypes.swift", isDirectory: false),
                options: [.atomic]
            )
        }

        let isEncrypted = binary.slices.contains { $0.encryptionInfo?.isEncrypted == true }
        return SmartDumpTargetSummary(
            slug: slug,
            relativePath: binary.relativePath,
            architectures: binary.slices.map(\.architecture),
            isEncrypted: isEncrypted,
            symbolCount: binary.slices.reduce(0) { $0 + $1.symbols.count },
            objcClassCount: binary.slices.reduce(0) { $0 + ($1.objcMetadata?.classes.count ?? $1.metadataSummary.objcClassCount) },
            swiftTypeCount: binary.slices.reduce(0) { $0 + ($1.swiftMetadata?.types.count ?? $1.metadataSummary.swiftTypeDescriptorCount) },
            stringCount: max(allExtracted.count, binary.slices.reduce(0) { $0 + $1.metadataSummary.cstringCount })
        )
    }

    // MARK: - Slug & Zip Helpers

    private static func uniqueTargetSlug(for relativePath: String, used: inout Set<String>) -> String {
        let base = SafePath.sanitizedSlug((relativePath as NSString).lastPathComponent, fallback: "target")
        if used.insert(base).inserted {
            return base
        }
        let disambiguated = "\(base)-\(SafePath.fnv1a32Hex(relativePath))"
        used.insert(disambiguated)
        return disambiguated
    }

    private static func collectZipEntries(
        in directory: URL,
        rootURL: URL,
        prefix: String,
        into entries: inout [(path: String, data: Data, compress: Bool)]
    ) throws {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        for name in names {
            if shouldExcludeFromZip(name) { continue }
            guard SafePath.isSafeSingleComponent(name) else { continue }
            let childURL = directory.appendingPathComponent(name)
            let relPath = prefix.isEmpty ? name : "\(prefix)/\(name)"

            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK { continue }
            if mode == S_IFDIR {
                try collectZipEntries(in: childURL, rootURL: rootURL, prefix: relPath, into: &entries)
            } else if mode == S_IFREG, st.st_size >= 0, UInt64(st.st_size) <= maxZipEntryBytes {
                let reader = try BoundedFileReader(url: childURL)
                let data = try reader.readData(offset: 0, count: Int(reader.fileSize))
                entries.append((path: relPath, data: data, compress: data.count > 128))
            }
        }
    }

    private static func shouldExcludeFromZip(_ filename: String) -> Bool {
        let lower = filename.lowercased()
        return lower == ".ds_store"
            || lower.hasPrefix(".staging-")
            || lower.hasSuffix(".sqlite")
            || lower.hasSuffix(".sqlite-wal")
            || lower.hasSuffix(".sqlite-shm")
            || lower.hasSuffix(".cache")
    }
}
