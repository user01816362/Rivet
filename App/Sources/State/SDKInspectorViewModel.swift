import Foundation
import Observation
import RivetCore
import RivetWorkbench

/// Manages official Apple `.xip` byte-range SDK downloads, local archive/folder imports,
/// open-source `theos/sdks` release browsing, custom HTTPS verified downloads, and
/// installed SDK lifecycle operations (activate, inspect, cache clear, rollback, delete).
@MainActor
@Observable
final class SDKInspectorViewModel {
    var installedSDKs: [InstalledSDKRecord] = []
    var pinnedAppleSDKs: [AppleSDKPin] = AppleSDKCatalog.pinnedSDKs
    var isNetworkOptOut: Bool = false

    var activeInstallProgress: SDKInstallProgress? = nil
    var isDownloadingOrImporting: Bool = false
    var activeInstallDescription: String? = nil
    var installErrorMessage: String? = nil
    var statusMessage: String? = nil

    var isSigningInToApple: Bool = false
    var pendingApplePin: AppleSDKPin? = nil

    var theosReleases: [OpenSourceSDKReleaseAsset] = []
    var isLoadingTheosReleases: Bool = false
    var theosErrorMessage: String? = nil

    var selectedInspection: SDKInspectionSummary? = nil
    var isInspectingSDK: Bool = false

    @ObservationIgnored private var boundLayout: ProjectWorkspaceLayout?
    @ObservationIgnored private var sdkManager: SDKManager?
    @ObservationIgnored private let appleSession = InMemoryAppleSession()
    @ObservationIgnored private var activeInstallTask: Task<Void, Never>?
    @ObservationIgnored private var activeInstallID: UUID?
    @ObservationIgnored private var theosFetchTask: Task<Void, Never>?
    @ObservationIgnored private var inspectTask: Task<Void, Never>?

    init() {}

    // MARK: - Workspace Binding & Discovery

    func bind(
        to layout: ProjectWorkspaceLayout,
        networkOptOut: Bool,
        sdkManager: SDKManager?
    ) async {
        boundLayout = layout
        isNetworkOptOut = networkOptOut
        self.sdkManager = sdkManager ?? SDKManager(sdksRootURL: RivetStorageDirectories.sdksRootURL)
        installErrorMessage = nil
        theosErrorMessage = nil
        statusMessage = nil
        await refreshInstalledSDKs()
    }

    func refreshInstalledSDKs() async {
        let manager = resolvedSDKManager()
        do {
            installedSDKs = try await Task.detached(priority: .userInitiated) {
                try manager.discoverInstalledSDKs()
            }.value
        } catch {
            installErrorMessage = error.localizedDescription
        }
    }

    func inspectSDK(id: String) async {
        inspectTask?.cancel()
        isInspectingSDK = true
        let manager = resolvedSDKManager()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try manager.inspectSDK(id: id)
                }.value
                guard !Task.isCancelled else { return }
                self.selectedInspection = summary
                self.isInspectingSDK = false
            } catch is CancellationError {
                self.isInspectingSDK = false
            } catch {
                self.installErrorMessage = error.localizedDescription
                self.isInspectingSDK = false
            }
        }
        inspectTask = task
        await task.value
    }

    // MARK: - Official Apple XIP Download

    func beginAppleOfficialDownload(for pin: AppleSDKPin) {
        guard !isDownloadingOrImporting else { return }
        guard !isNetworkOptOut else {
            installErrorMessage = AppleXIPInstallError.networkOptOutEnabled.localizedDescription
            return
        }
        installErrorMessage = nil
        statusMessage = nil
        pendingApplePin = pin
        isSigningInToApple = true
    }

    func dismissAppleSignIn() {
        isSigningInToApple = false
        if !isDownloadingOrImporting {
            pendingApplePin = nil
        }
    }

    func handleAppleSignedIn(cookie: AppleDownloadCookie) {
        appleSession.store(cookie)
        isSigningInToApple = false

        guard let pin = pendingApplePin else { return }
        guard !isNetworkOptOut else {
            installErrorMessage = AppleXIPInstallError.networkOptOutEnabled.localizedDescription
            return
        }

        let manager = resolvedSDKManager()
        let session = appleSession
        let optOut = isNetworkOptOut
        runTransfer(
            description: "Official Apple \(pin.displayName) SDK",
            initialProgress: SDKInstallProgress(
                phase: .preparing,
                totalBytes: pin.downloadBytesEstimate,
                detail: "Starting authenticated range transfer for Xcode \(pin.xcodeVersion)..."
            ),
            onSuccessPrefix: "Installed",
            clearPendingPinOnSuccess: true
        ) { progressHandler in
            try await manager.installFromAppleXIP(
                pin: pin,
                bundle: .main,
                session: session,
                networkOptOut: optOut,
                onProgress: progressHandler
            )
        }
    }

    // MARK: - Local Import & HTTPS Downloads

    func importLocalSDK(
        from url: URL,
        expectedArchiveSHA256: String?,
        normalizeTBDs: Bool
    ) {
        guard !isDownloadingOrImporting else { return }
        let manager = resolvedSDKManager()
        let normalizedSHA = normalizedOptionalSHA(expectedArchiveSHA256)
        let filename = url.lastPathComponent

        runTransfer(
            description: "Importing \(filename)",
            initialProgress: SDKInstallProgress(phase: .preparing, detail: "Validating \(filename)..."),
            onSuccessPrefix: "Imported"
        ) { progressHandler in
            try await Task.detached(priority: .userInitiated) {
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                try Task.checkCancellation()
                return try manager.importLocalSDK(
                    from: url,
                    expectedArchiveSHA256: normalizedSHA,
                    normalizeTBDs: normalizeTBDs,
                    onProgress: progressHandler
                )
            }.value
        }
    }

    func loadTheosReleases() async {
        guard !isNetworkOptOut else {
            theosErrorMessage = AppleXIPInstallError.networkOptOutEnabled.localizedDescription
            return
        }
        theosFetchTask?.cancel()
        isLoadingTheosReleases = true
        theosErrorMessage = nil

        let optOut = isNetworkOptOut
        theosFetchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let assets = try await SDKHTTPSDownloader.fetchTheosSDKReleases(networkOptOut: optOut)
                guard !Task.isCancelled else { return }
                self.theosReleases = assets
                self.isLoadingTheosReleases = false
                if assets.isEmpty {
                    self.theosErrorMessage = "No compatible iPhoneOS archives found in theos/sdks releases."
                }
            } catch is CancellationError {
                self.isLoadingTheosReleases = false
            } catch {
                self.theosErrorMessage = error.localizedDescription
                self.isLoadingTheosReleases = false
            }
        }
        await theosFetchTask?.value
    }

    func downloadHTTPSDK(
        url: URL,
        expectedSHA256: String?,
        provenance: String,
        sourceKind: SDKImportSourceKind = .customHTTPS,
        normalizeTBDs: Bool = true
    ) {
        guard !isDownloadingOrImporting else { return }
        guard !isNetworkOptOut else {
            installErrorMessage = AppleXIPInstallError.networkOptOutEnabled.localizedDescription
            return
        }
        let manager = resolvedSDKManager()
        let normalizedSHA = normalizedOptionalSHA(expectedSHA256)
        let optOut = isNetworkOptOut
        let filename = url.lastPathComponent.isEmpty ? (url.host ?? "SDK archive") : url.lastPathComponent

        runTransfer(
            description: "Downloading \(filename)",
            initialProgress: SDKInstallProgress(
                phase: .downloading,
                detail: "Connecting to \(url.host ?? url.absoluteString)..."
            ),
            onSuccessPrefix: "Installed"
        ) { progressHandler in
            try await manager.downloadAndInstallSDK(
                from: url,
                expectedSHA256: normalizedSHA,
                provenance: provenance,
                sourceKind: sourceKind,
                networkOptOut: optOut,
                normalizeTBDs: normalizeTBDs,
                onProgress: progressHandler
            )
        }
    }

    // MARK: - Transfer Control & Store Actions

    func cancelActiveInstall() {
        activeInstallTask?.cancel()
        activeInstallTask = nil
        activeInstallID = nil
        isDownloadingOrImporting = false
        activeInstallDescription = nil
        activeInstallProgress = SDKInstallProgress(phase: .cancelled, detail: "Transfer cancelled.")
    }

    func clearTransferBanner() {
        installErrorMessage = nil
        if !isDownloadingOrImporting {
            activeInstallProgress = nil
        }
    }

    @discardableResult
    func setActiveSDK(id: String) async -> InstalledSDKRecord? {
        let manager = resolvedSDKManager()
        do {
            let record = try await Task.detached(priority: .userInitiated) {
                try manager.setActiveSDK(id: id)
            }.value
            await refreshInstalledSDKs()
            statusMessage = "Activated \(record.name) (\(record.version))."
            installErrorMessage = nil
            return record
        } catch {
            installErrorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func deleteSDK(id: String, deleteBackup: Bool = false) async -> Bool {
        let manager = resolvedSDKManager()
        do {
            try await Task.detached(priority: .userInitiated) {
                try manager.deleteSDK(id: id, deleteBackup: deleteBackup)
            }.value
            if selectedInspection?.sdkID == id {
                selectedInspection = nil
            }
            await refreshInstalledSDKs()
            statusMessage = deleteBackup ? "Deleted SDK and retained backup." : "Deleted SDK."
            installErrorMessage = nil
            return true
        } catch {
            installErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func rollbackSDK(id: String) async -> InstalledSDKRecord? {
        let manager = resolvedSDKManager()
        do {
            let restored = try await Task.detached(priority: .userInitiated) {
                try manager.rollbackToPreviousSDK(id: id)
            }.value
            await refreshInstalledSDKs()
            if let restored {
                statusMessage = "Rolled back '\(restored.name)' to previous copy."
                installErrorMessage = nil
                if selectedInspection?.sdkID == id {
                    await inspectSDK(id: id)
                }
            } else {
                installErrorMessage = "No retained .previous backup found for SDK '\(id)'."
            }
            return restored
        } catch {
            installErrorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func clearModuleCache(for id: String? = nil) async -> UInt64 {
        let manager = resolvedSDKManager()
        do {
            let freed = try await Task.detached(priority: .userInitiated) {
                try manager.clearModuleCache(for: id)
            }.value
            statusMessage = freed > 0 ? "Cleared module cache." : "Module cache was already empty."
            installErrorMessage = nil
            return freed
        } catch {
            installErrorMessage = error.localizedDescription
            return 0
        }
    }

    // MARK: - Private Helpers

    private func resolvedSDKManager() -> SDKManager {
        if let sdkManager { return sdkManager }
        let fallback = SDKManager(sdksRootURL: RivetStorageDirectories.sdksRootURL)
        self.sdkManager = fallback
        return fallback
    }

    private func normalizedOptionalSHA(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func runTransfer(
        description: String,
        initialProgress: SDKInstallProgress,
        onSuccessPrefix: String,
        clearPendingPinOnSuccess: Bool = false,
        operation: @escaping @Sendable (@escaping @Sendable (SDKInstallProgress) -> Void) async throws -> InstalledSDKRecord
    ) {
        activeInstallTask?.cancel()
        let installID = UUID()
        activeInstallID = installID
        isDownloadingOrImporting = true
        activeInstallDescription = description
        activeInstallProgress = initialProgress
        installErrorMessage = nil
        statusMessage = nil

        activeInstallTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let record = try await operation { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeInstallID == installID else { return }
                        self.activeInstallProgress = progress
                    }
                }
                guard self.activeInstallID == installID else { return }
                let message = "\(onSuccessPrefix) \(record.name) (\(record.version))."
                self.isDownloadingOrImporting = false
                self.activeInstallDescription = nil
                self.activeInstallTask = nil
                self.activeInstallID = nil
                self.installErrorMessage = nil
                self.statusMessage = message
                if clearPendingPinOnSuccess { self.pendingApplePin = nil }
                let bytes = Int64(min(record.byteSize, UInt64(Int64.max)))
                self.activeInstallProgress = SDKInstallProgress(
                    phase: .installed,
                    completedBytes: bytes,
                    totalBytes: bytes,
                    detail: message
                )
                await self.refreshInstalledSDKs()
            } catch {
                guard self.activeInstallID == installID else { return }
                if let xipError = error as? AppleXIPInstallError, xipError == .sessionExpired {
                    self.appleSession.clear()
                }
                self.isDownloadingOrImporting = false
                self.activeInstallDescription = nil
                self.activeInstallTask = nil
                self.activeInstallID = nil
                let isCancel = (error is CancellationError) || ((error as? AppleXIPInstallError) == .cancelled)
                if isCancel {
                    self.activeInstallProgress = SDKInstallProgress(phase: .cancelled, detail: "Transfer cancelled.")
                } else {
                    self.activeInstallProgress = SDKInstallProgress(phase: .failed, detail: error.localizedDescription)
                    self.installErrorMessage = error.localizedDescription
                }
            }
        }
    }
}
