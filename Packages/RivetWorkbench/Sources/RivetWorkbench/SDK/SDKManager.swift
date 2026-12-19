import Foundation
import RivetCore

/// Transactional SDK discovery and atomic staging installer.
/// Validates manifests, SHA-256 digests, and post-staging symlink safety; retains the previous
/// working SDK and metadata in `.previous` across atomic swaps; rolls back cleanly on any failure;
/// rebases stored paths across iOS container UUID rotations; and explicitly refuses bundling or
/// redistributing proprietary Apple SDKs.
public struct SDKManager: Sendable {
    public let sdksRootURL: URL

    public init(sdksRootURL: URL) {
        self.sdksRootURL = sdksRootURL
    }

    /// Discovers verified installed SDK records, rebasing `installedPath` from
    /// `installedRelativeFolder` against `sdksRootURL` so installs survive iOS container UUID rotation.
    public func discoverInstalledSDKs() throws -> [InstalledSDKRecord] {
        guard FileManager.default.fileExists(atPath: registryURL.path) else {
            return []
        }
        let records = try SDKValidationHelper.loadRegistry(at: registryURL)
        var verified: [InstalledSDKRecord] = []
        verified.reserveCapacity(records.count)

        for record in records {
            guard SDKValidationHelper.isValidSDKID(record.id) else { continue }
            let relativeFolder = record.installedRelativeFolder.isEmpty ? record.id : record.installedRelativeFolder
            guard let rebasedURL = try? SafePath.resolve(relativePath: relativeFolder, inside: sdksRootURL),
                  (try? SafePath.validateInsideRoot(rebasedURL, root: sdksRootURL)) != nil,
                  FileManager.default.fileExists(atPath: rebasedURL.path) else {
                continue
            }
            if rebasedURL.path != record.installedPath {
                verified.append(record.withRebasedInstalledPath(rebasedURL.path))
            } else {
                verified.append(record)
            }
        }

        return verified.sorted { lhs, rhs in
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            if lhs.version != rhs.version { return lhs.version < rhs.version }
            return lhs.id < rhs.id
        }
    }

    /// Validates, stages, re-verifies symlinks + SHA-256 integrity, and atomically installs an
    /// authorized imported SDK archive or directory. Always preserves the previous working SDK on failure.
    public func stageAndInstallImportedSDK(
        from archiveOrDir: URL,
        manifest: SDKManifestInput,
        onPhaseChange: (@Sendable (SDKStagePhase) -> Void)? = nil
    ) throws -> InstalledSDKRecord {
        onPhaseChange?(.validatingManifest)
        try SDKValidationHelper.validateManifest(manifest)
        let isDirectorySource = try SDKValidationHelper.validateSourceSafety(at: archiveOrDir)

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

        // Post-staging symlink verification eliminates TOCTOU races between pre-check and clone/copy.
        do {
            try SDKValidationHelper.verifyStagedSafety(at: stagingURL, expectsDirectory: isDirectorySource)
        } catch {
            onPhaseChange?(.rolledBack)
            throw error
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
            slotID: manifest.id,
            deactivateOthers: false,
            stagingConsumed: &stagingConsumed,
            onPhaseChange: onPhaseChange,
            makeRecord: { finalURL, measurement in
                InstalledSDKRecord(
                    id: manifest.id,
                    name: manifest.name,
                    platform: manifest.platform,
                    version: manifest.version,
                    targetTriple: manifest.targetTriple,
                    minimumOS: manifest.minimumOS,
                    provenance: manifest.provenance,
                    sha256: computedSHA256,
                    installedPath: finalURL.path,
                    byteSize: measurement.logicalBytes,
                    compilerPairing: manifest.compilerPairing,
                    installedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                    isActive: true,
                    installedRelativeFolder: manifest.id,
                    canonicalName: manifest.name.lowercased(),
                    sourceKind: isDirectorySource ? .localFolder : .localArchive
                )
            }
        )

        onPhaseChange?(.installed)
        return installedRecord
    }

    /// Explicitly rolls back an installed SDK slot to the retained copy stored in `.previous`,
    /// keeping `registry.json` and disk strictly synchronized on both success and failure.
    public func rollbackToPreviousSDK(id: String) throws -> InstalledSDKRecord? {
        guard SDKValidationHelper.isValidSDKID(id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "SDK id '\(id)' is invalid or reserved."
            )
        }
        let previousRoot = try SafePath.resolve(relativePath: ".previous", inside: sdksRootURL)
        let previousSlotURL = try SafePath.resolve(relativePath: id, inside: previousRoot)
        let previousMetaURL = try SafePath.resolve(relativePath: "\(id).json", inside: previousRoot)
        let activeURL = try SafePath.resolve(relativePath: id, inside: sdksRootURL)

        let fm = FileManager.default
        guard fm.fileExists(atPath: previousSlotURL.path) else {
            return nil
        }

        let restoredRecord: InstalledSDKRecord
        do {
            restoredRecord = try SDKValidationHelper.decodeRecordMetadata(at: previousMetaURL)
                .withRebasedInstalledPath(activeURL.path)
        } catch {
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-rollback",
                reason: "Rollback metadata missing or unreadable for SDK '\(id)': \(error.localizedDescription)",
                rolledBack: true
            )
        }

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
            var registry = (try? SDKValidationHelper.loadRegistry(at: registryURL)) ?? []
            registry.removeAll { $0.id == id }
            registry.append(restoredRecord)
            try SDKValidationHelper.saveRegistry(registry, to: registryURL)
            try? fm.removeItem(at: previousMetaURL)
            return restoredRecord
        } catch {
            if fm.fileExists(atPath: activeURL.path) {
                try? fm.moveItem(at: activeURL, to: previousSlotURL)
            }
            if hadActive, fm.fileExists(atPath: displacedURL.path) {
                try? fm.moveItem(at: displacedURL, to: activeURL)
            }
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-rollback",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }
    }

    // MARK: - Internal Shared Helpers

    internal var registryURL: URL {
        sdksRootURL.appendingPathComponent("registry.json", isDirectory: false)
    }

    /// Commits a parsed, verified SDK directory atomically into `sdksRootURL`, preserving any
    /// previous version of the same slot in `.previous` and updating `registry.json`.
    internal func installPreparedSDKDirectory(
        from sdkRootURL: URL,
        metadata: SDKParsedMetadata,
        provenance: String,
        sourceKind: SDKImportSourceKind,
        sourceArchiveSHA256: String?,
        tbdNormalizedForArm64: Bool
    ) throws -> InstalledSDKRecord {
        try FileManager.default.createDirectory(at: sdksRootURL, withIntermediateDirectories: true)
        try SDKValidationHelper.verifyStagedSafety(at: sdkRootURL, expectsDirectory: true)

        let rawID = SafePath.sanitizedSlug(metadata.canonicalName, fallback: "iphoneos-\(metadata.version)")
        let slotID = SDKValidationHelper.isValidSDKID(rawID) ? rawID : "iphoneos-\(UUID().uuidString.prefix(8).lowercased())"

        let commitStagingName = ".commit-\(UUID().uuidString.lowercased())"
        let commitStagingURL = try SafePath.resolve(relativePath: commitStagingName, inside: sdksRootURL)
        let activeURL = try SafePath.resolve(relativePath: slotID, inside: sdksRootURL)

        var stagingConsumed = false
        defer {
            if !stagingConsumed, FileManager.default.fileExists(atPath: commitStagingURL.path) {
                try? FileManager.default.removeItem(at: commitStagingURL)
            }
        }

        _ = try APFSStorageHelper.cloneOrCopy(from: sdkRootURL, to: commitStagingURL)
        try SDKValidationHelper.verifyStagedSafety(at: commitStagingURL, expectsDirectory: true)
        let treeSHA256 = try StreamingHasher.sha256Hex(ofDirectoryAt: commitStagingURL)

        return try atomicSwapWithRetention(
            stagingURL: commitStagingURL,
            activeURL: activeURL,
            slotID: slotID,
            deactivateOthers: true,
            stagingConsumed: &stagingConsumed,
            onPhaseChange: nil,
            makeRecord: { finalURL, measurement in
                InstalledSDKRecord(
                    id: slotID,
                    name: metadata.displayName,
                    platform: metadata.platform,
                    version: metadata.version,
                    targetTriple: "arm64-apple-ios\(metadata.version)",
                    minimumOS: metadata.minimumOS,
                    provenance: provenance,
                    sha256: treeSHA256,
                    installedPath: finalURL.path,
                    byteSize: measurement.logicalBytes,
                    compilerPairing: "Swift 6 / Apple Clang (iOS \(metadata.version))",
                    installedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                    isActive: true,
                    installedRelativeFolder: slotID,
                    canonicalName: metadata.canonicalName,
                    productBuildVersion: metadata.productBuildVersion,
                    validDeploymentTargets: metadata.validDeploymentTargets,
                    hasSwiftTesting: metadata.hasSwiftTesting,
                    frameworkCount: metadata.frameworkCount,
                    tbdNormalizedForArm64: tbdNormalizedForArm64,
                    sourceKind: sourceKind,
                    sourceArchiveSHA256: sourceArchiveSHA256
                )
            }
        )
    }

    internal func atomicSwapWithRetention(
        stagingURL: URL,
        activeURL: URL,
        slotID: String,
        deactivateOthers: Bool,
        stagingConsumed: inout Bool,
        onPhaseChange: (@Sendable (SDKStagePhase) -> Void)?,
        makeRecord: (URL, StorageMeasurement) -> InstalledSDKRecord
    ) throws -> InstalledSDKRecord {
        let fm = FileManager.default
        let previousRoot = try SafePath.resolve(relativePath: ".previous", inside: sdksRootURL)
        try fm.createDirectory(at: previousRoot, withIntermediateDirectories: true)

        let previousSlotURL = try SafePath.resolve(relativePath: slotID, inside: previousRoot)
        let previousMetaURL = try SafePath.resolve(relativePath: "\(slotID).json", inside: previousRoot)
        let opID = UUID().uuidString.lowercased()
        let olderPreviousTemp = try SafePath.resolve(relativePath: ".old-prev-\(opID)", inside: previousRoot)
        let olderMetaTemp = try SafePath.resolve(relativePath: ".old-meta-\(opID).json", inside: previousRoot)

        var existingRegistry = (try? SDKValidationHelper.loadRegistry(at: registryURL)) ?? []
        let previousRecord = existingRegistry.first { $0.id == slotID }
        let hadActive = fm.fileExists(atPath: activeURL.path)
        var movedActiveToPrevious = false
        var stashedOlderPrevious = false
        var stashedOlderMeta = false

        defer {
            if fm.fileExists(atPath: olderPreviousTemp.path) { try? fm.removeItem(at: olderPreviousTemp) }
            if fm.fileExists(atPath: olderMetaTemp.path) { try? fm.removeItem(at: olderMetaTemp) }
        }

        if hadActive {
            if fm.fileExists(atPath: previousSlotURL.path) {
                try fm.moveItem(at: previousSlotURL, to: olderPreviousTemp)
                stashedOlderPrevious = true
            }
            if fm.fileExists(atPath: previousMetaURL.path) {
                try fm.moveItem(at: previousMetaURL, to: olderMetaTemp)
                stashedOlderMeta = true
            }
            do {
                try fm.moveItem(at: activeURL, to: previousSlotURL)
                movedActiveToPrevious = true
            } catch {
                if stashedOlderPrevious { try? fm.moveItem(at: olderPreviousTemp, to: previousSlotURL) }
                if stashedOlderMeta { try? fm.moveItem(at: olderMetaTemp, to: previousMetaURL) }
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

            if movedActiveToPrevious, let previousRecord {
                try SDKValidationHelper.writeRecordMetadata(previousRecord, to: previousMetaURL)
            }

            let measurement = APFSStorageHelper.measureDirectory(at: activeURL)
            let newRecord = makeRecord(activeURL, measurement)

            existingRegistry.removeAll { $0.id == slotID }
            if deactivateOthers {
                existingRegistry = existingRegistry.map { item in
                    var copy = item
                    copy.isActive = false
                    return copy
                }
            }
            existingRegistry.append(newRecord)
            try SDKValidationHelper.saveRegistry(existingRegistry, to: registryURL)
            return newRecord
        } catch {
            if fm.fileExists(atPath: activeURL.path) { try? fm.removeItem(at: activeURL) }
            if movedActiveToPrevious { try? fm.moveItem(at: previousSlotURL, to: activeURL) }
            if fm.fileExists(atPath: previousMetaURL.path) { try? fm.removeItem(at: previousMetaURL) }
            if stashedOlderPrevious, fm.fileExists(atPath: olderPreviousTemp.path) {
                try? fm.moveItem(at: olderPreviousTemp, to: previousSlotURL)
            }
            if stashedOlderMeta, fm.fileExists(atPath: olderMetaTemp.path) {
                try? fm.moveItem(at: olderMetaTemp, to: previousMetaURL)
            }
            onPhaseChange?(.rolledBack)
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-atomic-swap",
                reason: error.localizedDescription,
                rolledBack: true
            )
        }
    }
}
