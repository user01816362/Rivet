import Foundation
import RivetCore

extension SDKManager {
    /// Imports a local `.zip`/`.sdk.zip`, `.tar.xz`/`.txz`, `.tar.gz`/`.tgz`, `.tar`, or `.sdk`
    /// folder into the Rivet SDK store, auto-parsing `SDKSettings`, rejecting non-iOS-device SDKs,
    /// optionally normalizing `.tbd` files for `arm64-ios`, and swapping atomically.
    public func importLocalSDK(
        from sourceURL: URL,
        expectedArchiveSHA256: String? = nil,
        normalizeTBDs: Bool = true,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)? = nil
    ) throws -> InstalledSDKRecord {
        try importLocalSDKInternal(
            from: sourceURL,
            expectedArchiveSHA256: expectedArchiveSHA256,
            provenanceOverride: nil,
            sourceKindOverride: nil,
            normalizeTBDs: normalizeTBDs,
            onProgress: onProgress
        )
    }

    /// Installs an official pinned Apple iOS SDK directly from Apple's `.xip` CDN via
    /// authenticated HTTP byte-range requests, streaming `.xz`/pbzx/cpio decode, `.tbd`
    /// normalization, per-file SHA-256 verification, and atomic swap.
    public func installFromAppleXIP(
        pin: AppleSDKPin,
        bundle: Bundle = .main,
        session: any AppleSessionProvider,
        networkOptOut: Bool = false,
        transport: (any AppleRangeTransport)? = nil,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)? = nil
    ) async throws -> InstalledSDKRecord {
        guard !networkOptOut else {
            throw AppleXIPInstallError.networkOptOutEnabled
        }
        onProgress?(SDKInstallProgress(phase: .preparing, detail: "Loading verified index for \(pin.displayName)..."))
        let index: AppleXIPSDKIndex
        do {
            index = try AppleSDKCatalog.loadVerifiedIndex(for: pin, in: bundle)
        } catch {
            throw AppleXIPInstallError.indexUnavailable(error.localizedDescription)
        }

        let installer = AppleXIPSDKInstaller(sdkManager: self, transport: transport)
        return try await installer.install(
            index: index,
            pin: pin,
            session: session,
            networkOptOut: networkOptOut,
            onProgress: onProgress
        )
    }

    /// Downloads a `.zip`/`.tar.xz`/`.tar.gz` SDK archive over HTTPS, verifies optional SHA-256,
    /// extracts safely, normalizes `.tbd` stubs, and installs atomically into the SDK store.
    public func downloadAndInstallSDK(
        from url: URL,
        expectedSHA256: String? = nil,
        provenance: String,
        sourceKind: SDKImportSourceKind = .customHTTPS,
        networkOptOut: Bool = false,
        normalizeTBDs: Bool = true,
        session: URLSession? = nil,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)? = nil
    ) async throws -> InstalledSDKRecord {
        guard !networkOptOut else {
            throw AppleXIPInstallError.networkOptOutEnabled
        }
        let fm = FileManager.default
        try fm.createDirectory(at: sdksRootURL, withIntermediateDirectories: true)

        let downloadDir = try SafePath.resolve(
            relativePath: ".https-dl-\(UUID().uuidString.lowercased())",
            inside: sdksRootURL
        )
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: downloadDir) }

        let filename = SafePath.sanitizedFilename(url.lastPathComponent, fallback: "sdk-archive.zip")
        let archiveURL = downloadDir.appendingPathComponent(filename, isDirectory: false)

        let verifiedArchiveSHA = try await SDKHTTPSDownloader.downloadArchive(
            from: url,
            to: archiveURL,
            expectedSHA256: expectedSHA256,
            networkOptOut: networkOptOut,
            session: session,
            onProgress: onProgress
        )

        return try importLocalSDKInternal(
            from: archiveURL,
            expectedArchiveSHA256: verifiedArchiveSHA,
            provenanceOverride: provenance,
            sourceKindOverride: sourceKind,
            normalizeTBDs: normalizeTBDs,
            onProgress: onProgress
        )
    }

    /// Marks `id` as the single active SDK in `registry.json` after verifying it exists inside `sdksRootURL`.
    @discardableResult
    public func setActiveSDK(id: String) throws -> InstalledSDKRecord {
        guard SDKValidationHelper.isValidSDKID(id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK id '\(id)' is invalid or reserved.")
        }
        let discovered = try discoverInstalledSDKs()
        guard discovered.contains(where: { $0.id == id }) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "Installed SDK '\(id)' was not found on disk.")
        }

        var updatedRecord: InstalledSDKRecord?
        let updatedRegistry: [InstalledSDKRecord] = discovered.map { item in
            var copy = item
            copy.isActive = (item.id == id)
            if copy.isActive { updatedRecord = copy }
            return copy
        }
        try SDKValidationHelper.saveRegistry(updatedRegistry, to: registryURL)
        guard let active = updatedRecord else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "Failed to activate SDK '\(id)'.")
        }
        return active
    }

    /// Deletes an installed SDK from disk and `registry.json`, optionally also purging its `.previous` backup.
    public func deleteSDK(id: String, deleteBackup: Bool = false) throws {
        guard SDKValidationHelper.isValidSDKID(id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK id '\(id)' is invalid or reserved.")
        }
        let fm = FileManager.default
        var registry = (try? SDKValidationHelper.loadRegistry(at: registryURL)) ?? []
        let targetRel = registry.first(where: { $0.id == id })?.installedRelativeFolder ?? id
        let safeRel = targetRel.isEmpty ? id : targetRel

        if let slotURL = try? SafePath.resolve(relativePath: safeRel, inside: sdksRootURL),
           fm.fileExists(atPath: slotURL.path) {
            try fm.removeItem(at: slotURL)
        }

        _ = try? clearModuleCache(for: id)

        registry.removeAll { $0.id == id }
        if fm.fileExists(atPath: sdksRootURL.path) {
            try SDKValidationHelper.saveRegistry(registry, to: registryURL)
        }

        if deleteBackup,
           let prevRoot = try? SafePath.resolve(relativePath: ".previous", inside: sdksRootURL) {
            if let prevSlot = try? SafePath.resolve(relativePath: id, inside: prevRoot),
               fm.fileExists(atPath: prevSlot.path) {
                try fm.removeItem(at: prevSlot)
            }
            if let prevMeta = try? SafePath.resolve(relativePath: "\(id).json", inside: prevRoot),
               fm.fileExists(atPath: prevMeta.path) {
                try fm.removeItem(at: prevMeta)
            }
        }
    }

    /// Clears cached Clang/Swift module artifacts for one SDK (`id != nil`) or all SDKs (`id == nil`),
    /// returning the estimated number of logical bytes freed.
    @discardableResult
    public func clearModuleCache(for id: String? = nil) throws -> UInt64 {
        let fm = FileManager.default
        let cacheRoot = try SafePath.resolve(relativePath: ".module-cache", inside: sdksRootURL)
        let targetURL: URL
        if let id {
            guard SDKValidationHelper.isValidSDKID(id) else {
                throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK id '\(id)' is invalid.")
            }
            targetURL = try SafePath.resolve(relativePath: id, inside: cacheRoot)
        } else {
            targetURL = cacheRoot
        }

        guard fm.fileExists(atPath: targetURL.path) else { return 0 }
        let freed = APFSStorageHelper.measureDirectory(at: targetURL).logicalBytes
        try fm.removeItem(at: targetURL)
        return freed
    }

    /// Inspects an installed SDK's frameworks, `.tbd` stubs, Swift Testing availability, and `SDKSettings`.
    public func inspectSDK(id: String) throws -> SDKInspectionSummary {
        guard SDKValidationHelper.isValidSDKID(id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK id '\(id)' is invalid or reserved.")
        }
        let installed = try discoverInstalledSDKs()
        guard let record = installed.first(where: { $0.id == id }) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "Installed SDK '\(id)' was not found.")
        }
        let sdkURL = URL(fileURLWithPath: record.installedPath)
        _ = try SafePath.validateInsideRoot(sdkURL, root: sdksRootURL)
        return try SDKSettingsParser.inspectInstalledSDK(at: sdkURL, sdkID: record.id)
    }

    /// Ready-to-run macOS helper script allowing developers to package their own locally-installed
    /// Xcode `iPhoneOS.sdk` into a verified `.sdk.zip` for AirDrop/Files import into Rivet.
    public static let macXcodeSliceScript: String = """
    #!/bin/zsh
    set -euo pipefail

    SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
    SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
    OUT_ZIP="${HOME}/Desktop/iPhoneOS${SDK_VERSION}.sdk.zip"

    echo "Packaging iPhoneOS ${SDK_VERSION} SDK from: ${SDK_PATH}"
    ditto -c -k --sequesterRsrc --keepParent "${SDK_PATH}" "${OUT_ZIP}"

    SHA256="$(shasum -a 256 "${OUT_ZIP}" | awk '{print $1}')"
    echo "Created: ${OUT_ZIP}"
    echo "SHA-256: ${SHA256}"
    echo "Transfer this .sdk.zip to your iPhone/iPad via AirDrop or Files and import in Rivet SDK Manager."
    """

    // MARK: - Private Local Import Pipeline

    private func importLocalSDKInternal(
        from sourceURL: URL,
        expectedArchiveSHA256: String?,
        provenanceOverride: String?,
        sourceKindOverride: SDKImportSourceKind?,
        normalizeTBDs: Bool,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)?
    ) throws -> InstalledSDKRecord {
        let fm = FileManager.default
        let format = try SDKArchiveExtractor.detectFormat(at: sourceURL)
        let isFolder = (format == .directory)

        onProgress?(SDKInstallProgress(phase: .preparing, detail: "Validating \(sourceURL.lastPathComponent)..."))

        var archiveSHA: String?
        if !isFolder {
            let computed = try StreamingHasher.sha256Hex(ofFileAt: sourceURL)
            archiveSHA = computed
            if let expected = expectedArchiveSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !expected.isEmpty,
               computed != expected {
                throw RivetWorkbenchError.sdkDigestMismatch(expected: expected, actual: computed)
            }
        } else if let expected = expectedArchiveSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !expected.isEmpty {
            let computed = try StreamingHasher.sha256Hex(ofDirectoryAt: sourceURL)
            archiveSHA = computed
            if computed != expected {
                throw RivetWorkbenchError.sdkDigestMismatch(expected: expected, actual: computed)
            }
        }

        try fm.createDirectory(at: sdksRootURL, withIntermediateDirectories: true)
        let extractStagingURL = try SafePath.resolve(
            relativePath: ".import-staging-\(UUID().uuidString.lowercased())",
            inside: sdksRootURL
        )
        defer {
            if fm.fileExists(atPath: extractStagingURL.path) {
                try? fm.removeItem(at: extractStagingURL)
            }
        }

        onProgress?(SDKInstallProgress(phase: .extracting, detail: "Extracting \(sourceURL.lastPathComponent)..."))
        let extraction = try SDKArchiveExtractor.extract(from: sourceURL, to: extractStagingURL) { files, bytes in
            onProgress?(SDKInstallProgress(
                phase: .extracting,
                completedBytes: Int64(min(bytes, UInt64(Int64.max))),
                completedFiles: files,
                detail: "Extracted \(files) files..."
            ))
        }

        onProgress?(SDKInstallProgress(
            phase: .verifying,
            completedBytes: Int64(min(extraction.totalExtractedBytes, UInt64(Int64.max))),
            completedFiles: extraction.extractedFileCount,
            totalFiles: extraction.extractedFileCount,
            detail: "Parsing SDKSettings and validating iPhoneOS platform..."
        ))
        let metadata = try SDKSettingsParser.locateAndParseSDK(in: extractStagingURL)

        var normalizedCount = 0
        if normalizeTBDs {
            onProgress?(SDKInstallProgress(
                phase: .normalizingTBDs,
                detail: "Normalizing .tbd stubs for arm64-ios..."
            ))
            normalizedCount = try SDKTBDNormalizer.normalizeDirectory(at: metadata.sdkRootURL)
        }

        onProgress?(SDKInstallProgress(phase: .installing, detail: "Installing \(metadata.displayName) atomically..."))
        let sourceKind = sourceKindOverride ?? (isFolder ? .localFolder : .localArchive)
        let provenance = provenanceOverride
            ?? (isFolder
                ? "Local .sdk folder import (\(sourceURL.lastPathComponent))"
                : "Local \(format.rawValue) archive import (\(sourceURL.lastPathComponent))")

        let record = try installPreparedSDKDirectory(
            from: metadata.sdkRootURL,
            metadata: metadata,
            provenance: provenance,
            sourceKind: sourceKind,
            sourceArchiveSHA256: archiveSHA,
            tbdNormalizedForArm64: normalizeTBDs && normalizedCount > 0
        )

        onProgress?(SDKInstallProgress(
            phase: .installed,
            completedBytes: Int64(min(record.byteSize, UInt64(Int64.max))),
            totalBytes: Int64(min(record.byteSize, UInt64(Int64.max))),
            completedFiles: extraction.extractedFileCount,
            totalFiles: extraction.extractedFileCount,
            detail: "Installed \(record.name)."
        ))
        return record
    }
}
