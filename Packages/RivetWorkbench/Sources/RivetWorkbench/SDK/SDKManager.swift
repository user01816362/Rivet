import Darwin
import Foundation
import RivetCore

/// Transactional SDK discovery and atomic staging installer.
/// Validates manifests, SHA-256 digests, and path safety; retains the previous working SDK
/// in `.previous` across atomic swaps; rolls back cleanly on any failure; and explicitly
/// refuses bundling or redistributing proprietary Apple SDKs.
public struct SDKManager: Sendable {
    public let sdksRootURL: URL

    private static let forbiddenProvenanceTokens: [String] = [
        "bundled-apple-sdk",
        "bundled-proprietary",
        "redistributed-apple",
        "redistributed-xcode",
        "embedded-xcode-sdk",
        "repackaged-apple-sdk",
        "unauthorized-sdk"
    ]

    public init(sdksRootURL: URL) {
        self.sdksRootURL = sdksRootURL
    }

    /// Discovers verified installed SDK records whose installation paths remain strictly
    /// inside `sdksRootURL` and still exist on disk.
    public func discoverInstalledSDKs() throws -> [InstalledSDKRecord] {
        guard FileManager.default.fileExists(atPath: registryURL.path) else {
            return []
        }
        let records = try loadRegistry()
        let verified = records.filter { record in
            guard SafePath.isSafeSingleComponent(record.id) else { return false }
            let candidateURL = URL(fileURLWithPath: record.installedPath)
            guard (try? SafePath.validateInsideRoot(candidateURL, root: sdksRootURL)) != nil else {
                return false
            }
            return FileManager.default.fileExists(atPath: candidateURL.path)
        }
        return verified.sorted { lhs, rhs in
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            if lhs.version != rhs.version { return lhs.version < rhs.version }
            return lhs.id < rhs.id
        }
    }

    /// Validates, stages, verifies SHA-256 integrity, and atomically installs an authorized
    /// imported SDK archive or directory. Always preserves the previous working SDK on failure.
    public func stageAndInstallImportedSDK(
        from archiveOrDir: URL,
        manifest: SDKManifestInput,
        onPhaseChange: (@Sendable (SDKStagePhase) -> Void)? = nil
    ) throws -> InstalledSDKRecord {
        onPhaseChange?(.validatingManifest)
        try validateManifest(manifest)
        let isDirectorySource = try validateSourceSafety(at: archiveOrDir)

        do {
            try FileManager.default.createDirectory(at: sdksRootURL, withIntermediateDirectories: true)
        } catch {
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-prepare",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }

        let stagingName = ".staging-\(UUID().uuidString.lowercased())"
        let stagingURL = try SafePath.resolve(relativePath: stagingName, inside: sdksRootURL)
        let activeURL = try SafePath.resolve(relativePath: manifest.id, inside: sdksRootURL)

        var stagingConsumed = false
        defer {
            if !stagingConsumed, FileManager.default.fileExists(atPath: stagingURL.path) {
                try? FileManager.default.removeItem(at: stagingURL)
            }
        }

        onPhaseChange?(.staging)
        do {
            _ = try APFSStorageHelper.cloneOrCopy(from: archiveOrDir, to: stagingURL)
        } catch {
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-staging",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }

        onPhaseChange?(.verifyingDigest)
        let computedSHA256: String
        do {
            if isDirectorySource {
                computedSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: stagingURL)
            } else {
                computedSHA256 = try StreamingHasher.sha256Hex(ofFileAt: stagingURL)
            }
        } catch {
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-verify",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }

        let expectedNormalized = manifest.expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard computedSHA256 == expectedNormalized else {
            try? FileManager.default.removeItem(at: stagingURL)
            stagingConsumed = true
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkDigestMismatch(
                expected: expectedNormalized,
                actual: computedSHA256
            )
        }

        onPhaseChange?(.swappingAtomically)
        let installedRecord = try atomicSwapWithRetention(
            stagingURL: stagingURL,
            activeURL: activeURL,
            manifest: manifest,
            verifiedSHA256: computedSHA256,
            stagingConsumed: &stagingConsumed,
            onPhaseChange: onPhaseChange
        )

        onPhaseChange?(.installed)
        return installedRecord
    }

    /// Explicitly rolls back an installed SDK slot to the retained copy stored in `.previous`.
    public func rollbackToPreviousSDK(id: String) throws -> InstalledSDKRecord? {
        guard SafePath.isSafeSingleComponent(id) else {
            throw RivetCoreError.invalidPathComponent(component: id)
        }
        let previousRoot = try SafePath.resolve(relativePath: ".previous", inside: sdksRootURL)
        let previousSlotURL = try SafePath.resolve(relativePath: id, inside: previousRoot)
        let previousMetaURL = try SafePath.resolve(relativePath: "\(id).json", inside: previousRoot)
        let activeURL = try SafePath.resolve(relativePath: id, inside: sdksRootURL)

        guard FileManager.default.fileExists(atPath: previousSlotURL.path) else {
            return nil
        }

        let fm = FileManager.default
        let displacedURL = try SafePath.resolve(
            relativePath: ".rollback-displaced-\(UUID().uuidString.lowercased())",
            inside: sdksRootURL
        )
        defer {
            if fm.fileExists(atPath: displacedURL.path) {
                try? fm.removeItem(at: displacedURL)
            }
        }

        let hadActive = fm.fileExists(atPath: activeURL.path)
        if hadActive {
            try fm.moveItem(at: activeURL, to: displacedURL)
        }

        do {
            try fm.moveItem(at: previousSlotURL, to: activeURL)
        } catch {
            if hadActive {
                try? fm.moveItem(at: displacedURL, to: activeURL)
            }
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-rollback",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }

        let restoredRecord: InstalledSDKRecord?
        if let metaData = try? Data(contentsOf: previousMetaURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            restoredRecord = try? decoder.decode(InstalledSDKRecord.self, from: metaData)
            try? fm.removeItem(at: previousMetaURL)
        } else {
            restoredRecord = nil
        }

        if let restoredRecord {
            var registry = (try? loadRegistry()) ?? []
            registry.removeAll { $0.id == id }
            registry.append(restoredRecord)
            try saveRegistry(registry)
        }
        return restoredRecord
    }

    // MARK: - Private Helpers

    private var registryURL: URL {
        sdksRootURL.appendingPathComponent("registry.json", isDirectory: false)
    }

    private func atomicSwapWithRetention(
        stagingURL: URL,
        activeURL: URL,
        manifest: SDKManifestInput,
        verifiedSHA256: String,
        stagingConsumed: inout Bool,
        onPhaseChange: (@Sendable (SDKStagePhase) -> Void)?
    ) throws -> InstalledSDKRecord {
        let fm = FileManager.default
        let previousRoot = try SafePath.resolve(relativePath: ".previous", inside: sdksRootURL)
        try fm.createDirectory(at: previousRoot, withIntermediateDirectories: true)

        let previousSlotURL = try SafePath.resolve(relativePath: manifest.id, inside: previousRoot)
        let previousMetaURL = try SafePath.resolve(relativePath: "\(manifest.id).json", inside: previousRoot)
        let olderPreviousTemp = try SafePath.resolve(
            relativePath: ".old-prev-\(UUID().uuidString.lowercased())",
            inside: previousRoot
        )

        var existingRegistry = (try? loadRegistry()) ?? []
        let previousRecord = existingRegistry.first { $0.id == manifest.id }
        let hadActive = fm.fileExists(atPath: activeURL.path)
        var movedActiveToPrevious = false
        var stashedOlderPrevious = false

        defer {
            if fm.fileExists(atPath: olderPreviousTemp.path) {
                try? fm.removeItem(at: olderPreviousTemp)
            }
        }

        if hadActive {
            if fm.fileExists(atPath: previousSlotURL.path) {
                try fm.moveItem(at: previousSlotURL, to: olderPreviousTemp)
                stashedOlderPrevious = true
            }
            do {
                try fm.moveItem(at: activeURL, to: previousSlotURL)
                movedActiveToPrevious = true
            } catch {
                if stashedOlderPrevious {
                    try? fm.moveItem(at: olderPreviousTemp, to: previousSlotURL)
                }
                onPhaseChange?(.rolledBack)
                throw RivetWorkbenchError.sdkInstallFailed(
                    stage: "sdk-retain-previous",
                    reason: error.localizedDescription,
                    rolledBack: true
                )
            }
        }

        do {
            try fm.moveItem(at: stagingURL, to: activeURL)
            stagingConsumed = true

            if let previousRecord {
                try writeRecordMetadata(previousRecord, to: previousMetaURL)
            }

            let measurement = APFSStorageHelper.measureDirectory(at: activeURL)
            let newRecord = InstalledSDKRecord(
                id: manifest.id,
                name: manifest.name,
                platform: manifest.platform,
                version: manifest.version,
                targetTriple: manifest.targetTriple,
                minimumOS: manifest.minimumOS,
                provenance: manifest.provenance,
                sha256: verifiedSHA256,
                installedPath: activeURL.path,
                byteSize: measurement.logicalBytes,
                compilerPairing: manifest.compilerPairing,
                installedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                isActive: true
            )

            existingRegistry.removeAll { $0.id == manifest.id }
            existingRegistry.append(newRecord)
            try saveRegistry(existingRegistry)
            return newRecord
        } catch {
            if fm.fileExists(atPath: activeURL.path) {
                try? fm.removeItem(at: activeURL)
            }
            if movedActiveToPrevious {
                try? fm.moveItem(at: previousSlotURL, to: activeURL)
            }
            if stashedOlderPrevious, fm.fileExists(atPath: olderPreviousTemp.path) {
                try? fm.moveItem(at: olderPreviousTemp, to: previousSlotURL)
            }
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-atomic-swap",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }
    }

    private func validateManifest(_ manifest: SDKManifestInput) throws {
        if manifest.isProprietaryBundledAttempt {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Rivet does not bundle or redistribute proprietary Apple SDKs. Use an authorized user import instead."
            )
        }

        let loweredProvenance = manifest.provenance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let loweredName = manifest.name.lowercased()
        for token in Self.forbiddenProvenanceTokens where loweredProvenance.contains(token) {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Provenance '\(manifest.provenance)' indicates bundled or redistributed proprietary Apple SDK content."
            )
        }
        if loweredProvenance.contains("redistribut") && (loweredName.contains("ios") || loweredName.contains("apple") || loweredName.contains("xcode")) {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Redistributing proprietary Apple SDK '\(manifest.name)' is forbidden."
            )
        }

        guard SafePath.isSafeSingleComponent(manifest.id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK id '\(manifest.id)' is not a safe identifier.")
        }
        guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.targetTriple.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.minimumOS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !loweredProvenance.isEmpty,
              !manifest.compilerPairing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "Required SDK manifest metadata fields must be non-empty.")
        }

        let digest = manifest.expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digest.count == 64, digest.unicodeScalars.allSatisfy({ Self.isHexScalar($0) }) else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "expectedSHA256 must be a valid 64-character hexadecimal SHA-256 digest."
            )
        }
    }

    private func validateSourceSafety(at sourceURL: URL) throws -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK source path does not exist: '\(sourceURL.path)'.")
        }
        if isDir.boolValue {
            try verifyNoEscapingSymlinks(in: sourceURL, root: sourceURL)
            return true
        }
        _ = try BoundedFileReader(url: sourceURL)
        return false
    }

    private func verifyNoEscapingSymlinks(in directory: URL, root: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for name in names {
            guard SafePath.isSafeSingleComponent(name) else {
                throw RivetCoreError.invalidPathComponent(component: name)
            }
            let childURL = directory.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                _ = try SafePath.validateInsideRoot(childURL, root: root)
            } else if fileType == S_IFDIR {
                try verifyNoEscapingSymlinks(in: childURL, root: root)
            }
        }
    }

    private func loadRegistry() throws -> [InstalledSDKRecord] {
        let data = try Data(contentsOf: registryURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([InstalledSDKRecord].self, from: data)
    }

    private func saveRegistry(_ records: [InstalledSDKRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: registryURL, options: [.atomic])
    }

    private func writeRecordMetadata(_ record: InstalledSDKRecord, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        try data.write(to: url, options: [.atomic])
    }

    private static func isHexScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }
}
