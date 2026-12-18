import Foundation
import RivetCore

/// Plist, privacy manifest, `.strings` localization, category classification, and evidence-record
/// extraction helpers supporting `ArtifactInventoryEngine`.
enum ArtifactInventoryParsers {
    static func parseBundleMetadata(from data: Data, rootPath: String) -> (metadata: BundleMetadata, extensionPoint: String?)? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return nil
        }

        let flat = MachODetailExtractors.flattenPlistToStrings(data)
        let displayName = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String)

        var extPoint: String?
        if let nsExt = dict["NSExtension"] as? [String: Any] {
            extPoint = nsExt["NSExtensionPointIdentifier"] as? String
        }
        if extPoint == nil, let exAttrs = dict["EXAppExtensionAttributes"] as? [String: Any] {
            extPoint = exAttrs["EXExtensionPointIdentifier"] as? String
        }

        let metadata = BundleMetadata(
            rootPath: rootPath,
            bundleIdentifier: dict["CFBundleIdentifier"] as? String,
            displayName: displayName,
            executableName: dict["CFBundleExecutable"] as? String,
            shortVersion: dict["CFBundleShortVersionString"] as? String,
            buildVersion: dict["CFBundleVersion"] as? String,
            minimumOSVersion: dict["MinimumOSVersion"] as? String,
            packageType: dict["CFBundlePackageType"] as? String,
            rawInfoPlist: flat
        )
        return (metadata, extPoint)
    }

    static func parsePrivacyManifest(
        from data: Data,
        relativePath: String,
        artifactDigest: String
    ) -> PrivacyManifestSummary? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else {
            return nil
        }

        let tracking = dict["NSPrivacyTracking"] as? Bool
        let domains = (dict["NSPrivacyTrackingDomains"] as? [String])?.sorted() ?? []

        var dataTypes: [String] = []
        if let collected = dict["NSPrivacyCollectedDataTypes"] as? [[String: Any]] {
            for item in collected {
                if let typeName = item["NSPrivacyCollectedDataType"] as? String {
                    dataTypes.append(typeName)
                }
            }
        }

        var apiTypes: [String: [String]] = [:]
        if let accessed = dict["NSPrivacyAccessedAPITypes"] as? [[String: Any]] {
            for item in accessed {
                if let apiType = item["NSPrivacyAccessedAPIType"] as? String {
                    let reasons = (item["NSPrivacyAccessedAPITypeReasons"] as? [String])?.sorted() ?? []
                    apiTypes[apiType] = reasons
                }
            }
        }

        return PrivacyManifestSummary(
            relativePath: relativePath,
            trackingEnabled: tracking,
            trackingDomains: domains,
            collectedDataTypes: Array(Set(dataTypes)).sorted(),
            accessedAPITypes: apiTypes,
            coordinate: EvidenceCoordinate(
                artifactDigest: artifactDigest,
                relativePath: relativePath,
                certainty: .observed
            )
        )
    }

    /// Parses `.strings` files supporting binary/XML property lists and standard Apple ASCII `"k" = "v";` tables.
    static func parseStringsKeys(from data: Data) -> [String] {
        // 1. Try PropertyListSerialization first (handles binary plist, XML plist, and OpenStep `.strings`!)
        if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let dict = obj as? [String: Any] {
            return dict.keys.sorted()
        }

        // 2. Deterministic fallback parser for UTF-8 / UTF-16 `"key" = "value";` files
        let text: String
        if data.count >= 2,
           let b0 = data.rivetReadUInt8(at: 0),
           let b1 = data.rivetReadUInt8(at: 1),
           (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
            text = String(data: data, encoding: .utf16) ?? String(decoding: data, as: UTF8.self)
        } else {
            text = String(decoding: data, as: UTF8.self)
        }

        var keys: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.hasPrefix("/*") {
                continue
            }
            if let eqRange = line.range(of: "=") {
                var keyPart = String(line[..<eqRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                if keyPart.hasPrefix("\""), keyPart.hasSuffix("\""), keyPart.count >= 2 {
                    keyPart = String(keyPart.dropFirst().dropLast())
                }
                if !keyPart.isEmpty {
                    keys.append(keyPart)
                }
            }
        }
        return Array(Set(keys)).sorted()
    }

    static func classifyCategory(
        relativePath: String,
        fileKind: ArtifactFileKind,
        mainExecutableRelativePath: String?
    ) -> ResourceCategory {
        if relativePath.contains("/PlugIns/") || relativePath.hasPrefix("PlugIns/") {
            return .extensions
        }
        if let mainExec = mainExecutableRelativePath, relativePath == mainExec {
            return .executables
        }
        if relativePath.contains("/Frameworks/") || relativePath.hasPrefix("Frameworks/") {
            return .frameworks
        }
        if relativePath.contains(".lproj/") {
            return .localizations
        }
        let lower = relativePath.lowercased()
        if lower.hasSuffix("info.plist")
            || lower.hasSuffix("privacyinfo.xcprivacy")
            || lower.hasSuffix(".mobileprovision")
            || lower.contains("/_codesignature/")
            || lower.hasPrefix("_codesignature/")
            || lower.hasSuffix("pkginfo") {
            return .metadata
        }
        if fileKind == .machOThin || fileKind == .machOFat {
            return .executables
        }
        let ext = (lower as NSString).pathExtension
        let assetExts: Set<String> = [
            "car", "png", "jpg", "jpeg", "webp", "pdf", "svg", "heic",
            "nib", "storyboardc", "momd", "mom", "json", "bin", "dat",
            "mp3", "m4a", "wav", "caf", "mp4", "mov", "ttf", "otf", "metallib"
        ]
        if assetExts.contains(ext) || lower.contains("/assets/") {
            return .assetsAndResources
        }
        return .other
    }

    static func localeName(from relativePath: String) -> String? {
        for component in relativePath.split(separator: "/") {
            if component.hasSuffix(".lproj") {
                return String(component.dropLast(".lproj".count))
            }
        }
        return nil
    }

    static func appExtensionRoot(for relativePath: String) -> String? {
        let components = relativePath.split(separator: "/").map(String.init)
        for (idx, comp) in components.enumerated() where comp.hasSuffix(".appex") {
            return components[0...idx].joined(separator: "/")
        }
        return nil
    }

    static func frameworkRoot(for relativePath: String) -> String? {
        let components = relativePath.split(separator: "/").map(String.init)
        for (idx, comp) in components.enumerated() where comp.hasSuffix(".framework") {
            return components[0...idx].joined(separator: "/")
        }
        return nil
    }

    static func buildResourceBreakdown(from entries: [InventoryFileEntry]) -> [ResourceCategorySummary] {
        var counts: [ResourceCategory: Int] = [:]
        var compBytes: [ResourceCategory: UInt64] = [:]
        var expBytes: [ResourceCategory: UInt64] = [:]

        for entry in entries {
            counts[entry.category, default: 0] += 1
            let (cSum, cOv) = compBytes[entry.category, default: 0].addingReportingOverflow(entry.compressedBytes)
            compBytes[entry.category] = cOv ? UInt64.max : cSum
            let (eSum, eOv) = expBytes[entry.category, default: 0].addingReportingOverflow(entry.expandedBytes)
            expBytes[entry.category] = eOv ? UInt64.max : eSum
        }

        return ResourceCategory.allCases.compactMap { category in
            let count = counts[category, default: 0]
            guard count > 0 else { return nil }
            return ResourceCategorySummary(
                category: category,
                fileCount: count,
                compressedBytes: compBytes[category, default: 0],
                expandedBytes: expBytes[category, default: 0]
            )
        }
    }

    /// Converts an `ArtifactInventory` into structured `EvidenceRecord`s ready for `EvidenceSearchIndex`.
    static func buildEvidenceRecords(from inventory: ArtifactInventory) -> [EvidenceRecord] {
        var records: [EvidenceRecord] = []
        let digest = inventory.artifactDigest

        for entry in inventory.entries {
            records.append(
                EvidenceRecord(
                    id: "resource:\(digest.prefix(12)):\(entry.relativePath)",
                    scope: .resource,
                    title: (entry.relativePath as NSString).lastPathComponent,
                    body: "\(entry.category.rawValue) \(entry.fileKind.rawValue) expanded=\(entry.expandedBytes) compressed=\(entry.compressedBytes)",
                    coordinate: entry.coordinate
                )
            )
        }

        if let bundle = inventory.bundle {
            for key in bundle.rawInfoPlist.keys.sorted() {
                let value = bundle.rawInfoPlist[key] ?? ""
                let plistPath = bundle.rootPath.isEmpty ? "Info.plist" : "\(bundle.rootPath)/Info.plist"
                records.append(
                    EvidenceRecord(
                        id: "plist:\(digest.prefix(12)):\(plistPath):\(key)",
                        scope: .plist,
                        title: key,
                        body: value,
                        coordinate: EvidenceCoordinate(artifactDigest: digest, relativePath: plistPath)
                    )
                )
            }
        }

        for loc in inventory.localizations {
            records.append(
                EvidenceRecord(
                    id: "loc:\(digest.prefix(12)):\(loc.relativePath)",
                    scope: .localization,
                    title: "\(loc.locale) (\(loc.keyCount) keys)",
                    body: loc.keys.prefix(64).joined(separator: " "),
                    coordinate: loc.coordinate
                )
            )
        }

        for binary in inventory.binaries {
            for slice in binary.slices {
                let arch = slice.architecture
                for seg in slice.segments {
                    for sec in seg.sections {
                        records.append(
                            EvidenceRecord(
                                id: "sec:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(sec.qualifiedName)",
                                scope: .section,
                                title: sec.qualifiedName,
                                body: "size=\(sec.size) vmaddr=0x\(String(sec.vmAddress, radix: 16))",
                                coordinate: EvidenceCoordinate(
                                    artifactDigest: digest,
                                    relativePath: binary.relativePath,
                                    architecture: arch,
                                    fileOffset: slice.sliceOffset.addingReportingOverflow(sec.fileOffset).overflow
                                        ? nil
                                        : slice.sliceOffset + sec.fileOffset,
                                    virtualAddress: sec.vmAddress
                                )
                            )
                        )
                    }
                }
                for dep in slice.linkedLibraries {
                    records.append(
                        EvidenceRecord(
                            id: "dep:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(dep.path)",
                            scope: .dependency,
                            title: dep.path,
                            body: "\(dep.kind.rawValue) compat=\(dep.compatibilityVersion) current=\(dep.currentVersion)",
                            coordinate: EvidenceCoordinate(
                                artifactDigest: digest,
                                relativePath: binary.relativePath,
                                architecture: arch,
                                fileOffset: slice.sliceOffset
                            )
                        )
                    )
                }
                for sym in slice.symbols {
                    let mappedOffset = slice.absoluteFileOffset(forVMAddress: sym.address)
                    records.append(
                        EvidenceRecord(
                            id: "sym:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(sym.rawName):\(sym.address)",
                            scope: .symbol,
                            title: sym.rawName,
                            body: "\(sym.readableName) \(sym.sectionName ?? "")",
                            coordinate: EvidenceCoordinate(
                                artifactDigest: digest,
                                relativePath: binary.relativePath,
                                architecture: arch,
                                fileOffset: mappedOffset,
                                virtualAddress: sym.address
                            )
                        )
                    )
                }
                if !slice.extractedStrings.isEmpty {
                    for (idx, item) in slice.extractedStrings.enumerated() {
                        records.append(
                            EvidenceRecord(
                                id: "str:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(idx)",
                                scope: .string,
                                title: item.value,
                                body: "\(item.sectionName) [\(item.category.rawValue)]",
                                coordinate: EvidenceCoordinate(
                                    artifactDigest: digest,
                                    relativePath: binary.relativePath,
                                    architecture: arch,
                                    fileOffset: item.fileOffset,
                                    virtualAddress: item.virtualAddress
                                )
                            )
                        )
                    }
                } else {
                    for (idx, cstr) in slice.metadataSummary.cstrings.enumerated() {
                        records.append(
                            EvidenceRecord(
                                id: "str:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(idx)",
                                scope: .string,
                                title: cstr,
                                body: "__TEXT,__cstring",
                                coordinate: EvidenceCoordinate(
                                    artifactDigest: digest,
                                    relativePath: binary.relativePath,
                                    architecture: arch,
                                    fileOffset: slice.sliceOffset
                                )
                            )
                        )
                    }
                }
                if let sig = slice.codeSignature {
                    for key in sig.entitlements.keys.sorted() {
                        records.append(
                            EvidenceRecord(
                                id: "ent:\(digest.prefix(12)):\(binary.relativePath):\(arch):\(key)",
                                scope: .entitlement,
                                title: key,
                                body: sig.entitlements[key] ?? "",
                                coordinate: EvidenceCoordinate(
                                    artifactDigest: digest,
                                    relativePath: binary.relativePath,
                                    architecture: arch,
                                    fileOffset: slice.sliceOffset.addingReportingOverflow(sig.dataOffset).overflow
                                        ? nil
                                        : slice.sliceOffset + sig.dataOffset
                                )
                            )
                        )
                    }
                }
            }
        }

        return records
    }
}
