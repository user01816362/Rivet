import Darwin
import Foundation
import RivetCore

/// Inventory-first orchestrator that inspects an IPA/ZIP archive, `.app` bundle directory,
/// or standalone Mach-O binary, continuing through encrypted boundaries to report all readable metadata.
public enum ArtifactInventoryEngine {
    public static let parserVersion = RivetAnalysisConstants.parserVersion
    private static let maxInMemoryMetadataBytes = 4 * 1024 * 1024
    private static let maxInMemoryBinaryBytes = 16 * 1024 * 1024
    private static let maxStreamedBinaryBytes: UInt64 = 512 * 1024 * 1024

    /// Analyzes an `.ipa`, `.zip`, `.app` directory, or standalone Mach-O binary on disk.
    /// When `unpackedBinaryCacheRoot` is supplied, large IPA Mach-O binaries (> 16 MiB) are
    /// stream-extracted into that cache (marked backup-excluded) instead of a temporary file.
    public static func analyze(
        url: URL,
        zipLimits: ZipSafetyLimits = .default,
        unpackedBinaryCacheRoot: URL? = nil
    ) throws -> ArtifactInventory {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw RivetCoreError.fileOpenFailed(path: url.path, errnoCode: ENOENT)
        }

        if isDir.boolValue {
            return try ArtifactDirectoryScanner.analyzeAppDirectory(at: url)
        }

        let sniffed = try FileStructureSniffer.sniff(url: url)
        switch sniffed.kind {
        case .ipa, .zip:
            return try analyzeZipArtifact(
                at: url,
                kind: sniffed.kind,
                limits: zipLimits,
                unpackedBinaryCacheRoot: unpackedBinaryCacheRoot
            )
        case .machOThin, .machOFat:
            return try analyzeStandaloneMachO(at: url, kind: sniffed.kind)
        default:
            throw RivetAnalysisError.unsupportedArtifact(
                path: url.path,
                reason: "Detected format '\(sniffed.kind.rawValue)' (\(sniffed.detail)) is not an IPA, ZIP, .app bundle, or Mach-O binary"
            )
        }
    }

    /// Generates `EvidenceRecord` items from a completed `ArtifactInventory` for `EvidenceSearchIndex`.
    public static func buildEvidenceRecords(from inventory: ArtifactInventory) -> [EvidenceRecord] {
        ArtifactInventoryParsers.buildEvidenceRecords(from: inventory)
    }

    // MARK: - IPA / ZIP Analysis

    private static func analyzeZipArtifact(
        at url: URL,
        kind: ArtifactFileKind,
        limits: ZipSafetyLimits,
        unpackedBinaryCacheRoot: URL?
    ) throws -> ArtifactInventory {
        let digest = try StreamingHasher.sha256Hex(ofFileAt: url)
        let zipReader = try SafeZipArchiveReader(url: url, limits: limits)
        let archiveFileBytes = zipReader.reader.fileSize
        let listing = try zipReader.listEntries()

        var acc = InventoryAccumulator()
        acc.warnings = listing.warnings
        let fileEntries = listing.entries.filter { !$0.isDirectory }
        let mainAppRoot = ArtifactDirectoryScanner.detectMainAppRoot(paths: fileEntries.map(\.path))
        var parsedMainInfoPath: String?

        if let appRoot = mainAppRoot {
            let mainPlistPath = "\(appRoot)/Info.plist"
            if let plistEntry = fileEntries.first(where: { $0.path == mainPlistPath }),
               !plistEntry.isEncrypted,
               !plistEntry.isSymlink,
               let data = try? zipReader.readEntry(plistEntry, maxBytes: maxInMemoryMetadataBytes),
               let parsed = ArtifactInventoryParsers.parseBundleMetadata(from: data, rootPath: appRoot) {
                acc.bundleMetadata = parsed.metadata
                parsedMainInfoPath = mainPlistPath
            }
        }
        let mainExecPath: String? = {
            guard let appRoot = mainAppRoot, let exec = acc.bundleMetadata?.executableName else { return nil }
            return "\(appRoot)/\(exec)"
        }()

        var inventoryEntries: [InventoryFileEntry] = []
        inventoryEntries.reserveCapacity(fileEntries.count)

        for entry in fileEntries {
            acc.accumulateExtensionSize(
                relativePath: entry.path,
                compressed: entry.compressedSize,
                expanded: entry.uncompressedSize
            )

            let coord = EvidenceCoordinate(
                artifactDigest: digest,
                relativePath: entry.path,
                fileOffset: entry.localHeaderOffset,
                certainty: .observed
            )

            if entry.isEncrypted || entry.isSymlink {
                let category = ArtifactInventoryParsers.classifyCategory(
                    relativePath: entry.path,
                    fileKind: .unknown,
                    mainExecutableRelativePath: mainExecPath
                )
                inventoryEntries.append(
                    InventoryFileEntry(
                        relativePath: entry.path,
                        category: category,
                        fileKind: .unknown,
                        compressedBytes: entry.compressedSize,
                        expandedBytes: entry.uncompressedSize,
                        isEncrypted: entry.isEncrypted,
                        coordinate: coord
                    )
                )
                continue
            }

            let isCandidateBinary = ArtifactDirectoryScanner.isPotentialMachOPath(
                entry.path,
                mainExecPath: mainExecPath
            )
            let shouldInspect = ArtifactDirectoryScanner.shouldReadForMetadataOrBinary(
                path: entry.path,
                mainExecPath: mainExecPath
            )

            var entryKind: ArtifactFileKind = .unknown
            if let parsedMainInfoPath, entry.path == parsedMainInfoPath {
                entryKind = .plist
            } else if shouldInspect, entry.uncompressedSize <= UInt64(maxInMemoryBinaryBytes) {
                do {
                    let cap = isCandidateBinary ? maxInMemoryBinaryBytes : maxInMemoryMetadataBytes
                    if entry.uncompressedSize <= UInt64(cap) {
                        let payload = try zipReader.readEntry(entry, maxBytes: cap)
                        let sniff = FileStructureSniffer.sniff(
                            data: payload,
                            filename: (entry.path as NSString).lastPathComponent
                        )
                        entryKind = sniff.kind
                        acc.processPayload(
                            payload: payload,
                            relativePath: entry.path,
                            entryKind: entryKind,
                            artifactDigest: digest,
                            mainAppRoot: mainAppRoot
                        )
                    } else {
                        acc.warnings.append(
                            AnalysisWarning(
                                code: "inventory.entry-exceeds-cap",
                                relativePath: entry.path,
                                message: "Entry '\(entry.path)' (\(entry.uncompressedSize) bytes) exceeds metadata inspection cap (\(cap) bytes)."
                            )
                        )
                    }
                } catch {
                    acc.warnings.append(
                        AnalysisWarning(
                            code: "inventory.entry-read-skipped",
                            relativePath: entry.path,
                            message: "Skipped reading '\(entry.path)': \(error.localizedDescription)"
                        )
                    )
                }
            } else if isCandidateBinary, entry.uncompressedSize > UInt64(maxInMemoryBinaryBytes) {
                entryKind = inspectStreamedZipBinary(
                    zipReader: zipReader,
                    entry: entry,
                    artifactDigest: digest,
                    cacheRoot: unpackedBinaryCacheRoot,
                    acc: &acc
                )
            } else if shouldInspect {
                acc.warnings.append(
                    AnalysisWarning(
                        code: "inventory.entry-exceeds-cap",
                        relativePath: entry.path,
                        message: "Entry '\(entry.path)' (\(entry.uncompressedSize) bytes) exceeds in-memory inspection cap (\(maxInMemoryBinaryBytes) bytes)."
                    )
                )
            }

            let category = ArtifactInventoryParsers.classifyCategory(
                relativePath: entry.path,
                fileKind: entryKind,
                mainExecutableRelativePath: mainExecPath
            )
            inventoryEntries.append(
                InventoryFileEntry(
                    relativePath: entry.path,
                    category: category,
                    fileKind: entryKind,
                    compressedBytes: entry.compressedSize,
                    expandedBytes: entry.uncompressedSize,
                    isEncrypted: false,
                    coordinate: coord
                )
            )
        }

        return ArtifactInventory(
            artifactName: url.lastPathComponent,
            artifactDigest: digest,
            artifactKind: kind,
            parserVersion: parserVersion,
            compressedBytes: archiveFileBytes,
            expandedBytes: listing.totalUncompressedBytes,
            bundle: acc.bundleMetadata,
            extensions: acc.assembleExtensions(digest: digest),
            frameworks: acc.frameworks.sorted { $0.rootPath < $1.rootPath },
            privacyManifests: acc.privacyManifests.sorted { $0.relativePath < $1.relativePath },
            localizations: acc.localizations.sorted { $0.relativePath < $1.relativePath },
            resourceBreakdown: ArtifactInventoryParsers.buildResourceBreakdown(from: inventoryEntries),
            entries: inventoryEntries.sorted { $0.relativePath < $1.relativePath },
            binaries: acc.binaries.sorted { $0.relativePath < $1.relativePath },
            warnings: acc.warnings,
            provisioningProfile: acc.provisioningProfile
        )
    }

    private static func inspectStreamedZipBinary(
        zipReader: SafeZipArchiveReader,
        entry: ZipEntryRecord,
        artifactDigest: String,
        cacheRoot: URL?,
        acc: inout InventoryAccumulator
    ) -> ArtifactFileKind {
        let shouldCleanup: Bool
        let targetURL: URL
        if let cacheRoot {
            let safeDigest = SafePath.sanitizedSlug(artifactDigest, fallback: "artifact")
            let pathHash = SafePath.fnv1a32Hex(entry.path)
            let safeName = SafePath.sanitizedFilename((entry.path as NSString).lastPathComponent, fallback: "binary")
            let cacheDir = cacheRoot.appendingPathComponent(safeDigest, isDirectory: true)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            try? APFSStorageHelper.setExcludedFromBackup(true, at: cacheDir)
            targetURL = cacheDir.appendingPathComponent("\(pathHash)-\(safeName)", isDirectory: false)
            shouldCleanup = false
        } else {
            let safeName = SafePath.sanitizedFilename((entry.path as NSString).lastPathComponent, fallback: "binary")
            targetURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("rivet-stage-\(UUID().uuidString)-\(safeName)", isDirectory: false)
            shouldCleanup = true
        }

        defer {
            if shouldCleanup {
                try? FileManager.default.removeItem(at: targetURL)
            }
        }

        do {
            _ = try zipReader.extractEntryToFile(
                entry,
                destinationURL: targetURL,
                maxUncompressedBytes: maxStreamedBinaryBytes
            )
            if !shouldCleanup {
                try? APFSStorageHelper.setExcludedFromBackup(true, at: targetURL)
            }
            let sniff = try FileStructureSniffer.sniff(url: targetURL)
            if sniff.kind == .machOThin || sniff.kind == .machOFat {
                let reader = try BoundedFileReader(url: targetURL)
                let report = try MachOBinaryParser.parse(
                    reader: reader,
                    relativePath: entry.path,
                    artifactDigest: artifactDigest
                )
                acc.binaries.append(report)
                acc.warnings.append(contentsOf: report.warnings)
                if let extRoot = ArtifactInventoryParsers.appExtensionRoot(for: entry.path) {
                    acc.extensionBinaries[extRoot, default: []].append(report)
                }
            }
            return sniff.kind
        } catch {
            acc.warnings.append(
                AnalysisWarning(
                    code: "inventory.streamed-binary-failed",
                    relativePath: entry.path,
                    message: "Streamed inspection failed for '\(entry.path)': \(error.localizedDescription)"
                )
            )
            return .unknown
        }
    }

    // MARK: - Standalone Mach-O Analysis

    private static func analyzeStandaloneMachO(at url: URL, kind: ArtifactFileKind) throws -> ArtifactInventory {
        let digest = try StreamingHasher.sha256Hex(ofFileAt: url)
        let reader = try BoundedFileReader(url: url)
        let name = url.lastPathComponent
        let report = try MachOBinaryParser.parse(reader: reader, relativePath: name, artifactDigest: digest)
        let entry = InventoryFileEntry(
            relativePath: name,
            category: .executables,
            fileKind: kind,
            compressedBytes: reader.fileSize,
            expandedBytes: reader.fileSize,
            isEncrypted: report.slices.contains { $0.encryptionInfo?.isEncrypted == true },
            coordinate: EvidenceCoordinate(artifactDigest: digest, relativePath: name, fileOffset: 0)
        )

        return ArtifactInventory(
            artifactName: name,
            artifactDigest: digest,
            artifactKind: kind,
            parserVersion: parserVersion,
            compressedBytes: reader.fileSize,
            expandedBytes: reader.fileSize,
            bundle: nil,
            extensions: [],
            frameworks: [],
            privacyManifests: [],
            localizations: [],
            resourceBreakdown: ArtifactInventoryParsers.buildResourceBreakdown(from: [entry]),
            entries: [entry],
            binaries: [report],
            warnings: report.warnings
        )
    }
}
