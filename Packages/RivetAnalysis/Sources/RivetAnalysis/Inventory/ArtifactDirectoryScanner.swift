import Darwin
import Foundation
import RivetCore

/// Internal shared payload processor and `.app` directory scanner for `ArtifactInventoryEngine`.
struct InventoryAccumulator {
    var bundleMetadata: BundleMetadata?
    var frameworks: [BundleMetadata] = []
    var privacyManifests: [PrivacyManifestSummary] = []
    var localizations: [LocalizationSummary] = []
    var binaries: [MachOBinaryReport] = []
    var extensionMetaByRoot: [String: (BundleMetadata, String?)] = [:]
    var extensionSizes: [String: (compressed: UInt64, expanded: UInt64)] = [:]
    var extensionBinaries: [String: [MachOBinaryReport]] = [:]
    var warnings: [AnalysisWarning] = []
    var provisioningProfile: MobileProvisionSummary?

    mutating func accumulateExtensionSize(relativePath: String, compressed: UInt64, expanded: UInt64) {
        guard let extRoot = ArtifactInventoryParsers.appExtensionRoot(for: relativePath) else { return }
        let prev = extensionSizes[extRoot] ?? (0, 0)
        let (nextComp, compOverflow) = prev.compressed.addingReportingOverflow(compressed)
        let (nextExp, expOverflow) = prev.expanded.addingReportingOverflow(expanded)
        extensionSizes[extRoot] = (
            compOverflow ? UInt64.max : nextComp,
            expOverflow ? UInt64.max : nextExp
        )
    }

    mutating func processPayload(
        payload: Data,
        relativePath: String,
        entryKind: ArtifactFileKind,
        artifactDigest: String,
        mainAppRoot: String?
    ) {
        let fileName = (relativePath as NSString).lastPathComponent

        if fileName == "Info.plist" {
            let parentDir = (relativePath as NSString).deletingLastPathComponent
            if let parsed = ArtifactInventoryParsers.parseBundleMetadata(from: payload, rootPath: parentDir) {
                if let appRoot = mainAppRoot, parentDir == appRoot {
                    bundleMetadata = parsed.metadata
                } else if let extRoot = ArtifactInventoryParsers.appExtensionRoot(for: relativePath), parentDir == extRoot {
                    extensionMetaByRoot[extRoot] = parsed
                } else if let fwRoot = ArtifactInventoryParsers.frameworkRoot(for: relativePath), parentDir == fwRoot {
                    frameworks.append(parsed.metadata)
                }
            }
        } else if fileName == "PrivacyInfo.xcprivacy" {
            if let summary = ArtifactInventoryParsers.parsePrivacyManifest(
                from: payload,
                relativePath: relativePath,
                artifactDigest: artifactDigest
            ) {
                privacyManifests.append(summary)
            }
        } else if relativePath.contains(".lproj/"), fileName.hasSuffix(".strings") {
            let locale = ArtifactInventoryParsers.localeName(from: relativePath) ?? "unknown"
            let keys = ArtifactInventoryParsers.parseStringsKeys(from: payload)
            localizations.append(
                LocalizationSummary(
                    locale: locale,
                    relativePath: relativePath,
                    keyCount: keys.count,
                    keys: keys,
                    expandedBytes: UInt64(payload.count),
                    coordinate: EvidenceCoordinate(artifactDigest: artifactDigest, relativePath: relativePath)
                )
            )
        } else if fileName.lowercased().hasSuffix(".mobileprovision") {
            if provisioningProfile == nil,
               let parsed = try? MobileProvisionParser.parse(data: payload, relativePath: relativePath) {
                provisioningProfile = parsed
            }
        } else if entryKind == .machOThin || entryKind == .machOFat {
            do {
                let report = try MachOBinaryParser.parse(
                    data: payload,
                    relativePath: relativePath,
                    artifactDigest: artifactDigest
                )
                binaries.append(report)
                warnings.append(contentsOf: report.warnings)
                if let extRoot = ArtifactInventoryParsers.appExtensionRoot(for: relativePath) {
                    extensionBinaries[extRoot, default: []].append(report)
                }
            } catch {
                warnings.append(
                    AnalysisWarning(
                        code: "macho.parse-failed",
                        relativePath: relativePath,
                        message: "Mach-O parsing failed: \(error.localizedDescription)"
                    )
                )
            }
        }
    }

    func assembleExtensions(digest: String) -> [ExtensionInventoryRecord] {
        let allRoots = Set(extensionMetaByRoot.keys).union(extensionSizes.keys).sorted()
        return allRoots.map { root in
            let meta = extensionMetaByRoot[root]
            let sizes = extensionSizes[root] ?? (0, 0)
            return ExtensionInventoryRecord(
                relativePath: root,
                bundleIdentifier: meta?.0.bundleIdentifier,
                displayName: meta?.0.displayName,
                executableName: meta?.0.executableName,
                extensionPointIdentifier: meta?.1,
                compressedBytes: sizes.compressed,
                expandedBytes: sizes.expanded,
                binaries: (extensionBinaries[root] ?? []).sorted { $0.relativePath < $1.relativePath },
                coordinate: EvidenceCoordinate(artifactDigest: digest, relativePath: root)
            )
        }
    }
}

enum ArtifactDirectoryScanner {
    static let maxInMemoryMetadataBytes = 4 * 1024 * 1024

    static func analyzeAppDirectory(at rootURL: URL) throws -> ArtifactInventory {
        let digest = try StreamingHasher.sha256Hex(ofDirectoryAt: rootURL)
        var acc = InventoryAccumulator()
        let rootPrefix = rootURL.lastPathComponent

        let rootInfoURL = rootURL.appendingPathComponent("Info.plist", isDirectory: false)
        let rootInfoRelativePath = "\(rootPrefix)/Info.plist"
        var parsedRootInfoPlist = false
        if let safeInfoURL = try? SafePath.validateInsideRoot(rootInfoURL, root: rootURL),
           let infoReader = try? BoundedFileReader(url: safeInfoURL),
           infoReader.fileSize <= UInt64(maxInMemoryMetadataBytes),
           let data = try? infoReader.readData(offset: 0, count: Int(infoReader.fileSize)),
           let parsed = ArtifactInventoryParsers.parseBundleMetadata(from: data, rootPath: rootPrefix) {
            acc.bundleMetadata = parsed.metadata
            parsedRootInfoPlist = true
        }
        let mainExecPath = acc.bundleMetadata?.executableName.map { "\(rootPrefix)/\($0)" }

        var collectedFiles: [(relativePath: String, fileURL: URL, size: UInt64)] = []
        collectSafeFiles(
            in: rootURL,
            rootURL: rootURL,
            prefix: rootPrefix,
            into: &collectedFiles,
            warnings: &acc.warnings
        )

        var inventoryEntries: [InventoryFileEntry] = []
        var totalExpanded: UInt64 = 0

        for file in collectedFiles {
            let (nextTotal, ov) = totalExpanded.addingReportingOverflow(file.size)
            totalExpanded = ov ? UInt64.max : nextTotal
            acc.accumulateExtensionSize(relativePath: file.relativePath, compressed: file.size, expanded: file.size)

            let sniff = (try? FileStructureSniffer.sniff(url: file.fileURL))
                ?? SniffResult(kind: .unknown, detail: "unreadable", certainty: .inferred)

            if sniff.kind == .machOThin || sniff.kind == .machOFat {
                do {
                    let reader = try BoundedFileReader(url: file.fileURL)
                    let report = try MachOBinaryParser.parse(
                        reader: reader,
                        relativePath: file.relativePath,
                        artifactDigest: digest
                    )
                    acc.binaries.append(report)
                    acc.warnings.append(contentsOf: report.warnings)
                    if let extRoot = ArtifactInventoryParsers.appExtensionRoot(for: file.relativePath) {
                        acc.extensionBinaries[extRoot, default: []].append(report)
                    }
                } catch {
                    acc.warnings.append(
                        AnalysisWarning(
                            code: "macho.parse-failed",
                            relativePath: file.relativePath,
                            message: "Mach-O parsing failed: \(error.localizedDescription)"
                        )
                    )
                }
            } else if shouldReadForMetadataOrBinary(path: file.relativePath, mainExecPath: mainExecPath),
                      !(parsedRootInfoPlist && file.relativePath == rootInfoRelativePath),
                      file.size <= UInt64(maxInMemoryMetadataBytes),
                      let metaReader = try? BoundedFileReader(url: file.fileURL),
                      let data = try? metaReader.readData(offset: 0, count: Int(metaReader.fileSize)) {
                acc.processPayload(
                    payload: data,
                    relativePath: file.relativePath,
                    entryKind: sniff.kind,
                    artifactDigest: digest,
                    mainAppRoot: rootPrefix
                )
            }

            let category = ArtifactInventoryParsers.classifyCategory(
                relativePath: file.relativePath,
                fileKind: sniff.kind,
                mainExecutableRelativePath: mainExecPath
            )
            inventoryEntries.append(
                InventoryFileEntry(
                    relativePath: file.relativePath,
                    category: category,
                    fileKind: sniff.kind,
                    compressedBytes: file.size,
                    expandedBytes: file.size,
                    isEncrypted: false,
                    coordinate: EvidenceCoordinate(artifactDigest: digest, relativePath: file.relativePath)
                )
            )
        }

        return ArtifactInventory(
            artifactName: rootURL.lastPathComponent,
            artifactDigest: digest,
            artifactKind: .sourceTree,
            parserVersion: RivetAnalysisConstants.parserVersion,
            compressedBytes: totalExpanded,
            expandedBytes: totalExpanded,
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

    static func detectMainAppRoot(paths: [String]) -> String? {
        for path in paths.sorted() {
            let parts = path.split(separator: "/").map(String.init)
            if parts.count >= 2, parts[0] == "Payload", parts[1].hasSuffix(".app") {
                return "Payload/\(parts[1])"
            }
            if let first = parts.first, first.hasSuffix(".app") {
                return first
            }
        }
        return nil
    }

    static func shouldReadForMetadataOrBinary(path: String, mainExecPath: String?) -> Bool {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        if name == "Info.plist" || name == "PrivacyInfo.xcprivacy" || ext == "mobileprovision" { return true }
        if path.contains(".lproj/") && ext == "strings" { return true }
        if let mainExecPath, path == mainExecPath { return true }
        if ext == "dylib" || ext == "so" || ext == "o" { return true }
        return ext.isEmpty && (path.contains(".app/") || path.contains(".framework/") || path.contains(".appex/"))
    }

    static func isPotentialMachOPath(_ path: String, mainExecPath: String?) -> Bool {
        if let mainExecPath, path == mainExecPath { return true }
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "dylib" || ext == "so" || ext == "o" { return true }
        return ext.isEmpty && (path.contains(".app/") || path.contains(".framework/") || path.contains(".appex/"))
    }

    private static func collectSafeFiles(
        in directory: URL,
        rootURL: URL,
        prefix: String,
        into results: inout [(relativePath: String, fileURL: URL, size: UInt64)],
        warnings: inout [AnalysisWarning]
    ) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        for name in names where name != ".DS_Store" {
            guard SafePath.isSafeSingleComponent(name) else { continue }
            let childURL = directory.appendingPathComponent(name)
            let relPath = "\(prefix)/\(name)"

            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let mode = st.st_mode & S_IFMT

            if mode == S_IFLNK {
                if (try? SafePath.validateInsideRoot(childURL, root: rootURL)) == nil {
                    warnings.append(
                        AnalysisWarning(
                            code: "inventory.escaping-symlink",
                            relativePath: relPath,
                            message: "Skipped symbolic link '\(relPath)' that resolves outside bundle root."
                        )
                    )
                }
                continue
            }
            if mode == S_IFDIR {
                collectSafeFiles(in: childURL, rootURL: rootURL, prefix: relPath, into: &results, warnings: &warnings)
            } else if mode == S_IFREG, st.st_size >= 0 {
                results.append((relPath, childURL, UInt64(st.st_size)))
            }
        }
    }
}
