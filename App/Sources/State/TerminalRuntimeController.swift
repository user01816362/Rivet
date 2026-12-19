import Foundation
import Observation
import RivetCore
import RivetEnvironment

/// Metadata for a live interactive VT100 terminal tab managed by `TerminalRuntimeController`.
struct LiveTerminalTab: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    var title: String
    var method: TerminalExecutionMethod
    var statusText: String
    var isConnected: Bool
    var errorMessage: String?
    var cols: Int
    var rows: Int
}

/// `@MainActor @Observable` coordinator for real SwiftTerm VT100 sessions (Native iOS RE CLI &
/// `NIOSSH` remote PTYs), Keychain-backed SSH profiles/Ed25519 keys, customizable CLI shortcuts,
/// and live ARM64 Linux rootfs provisioning.
@MainActor
@Observable
final class TerminalRuntimeController {
    private static let maxReplayBytes = 256 * 1024

    var activeTabID: UUID?
    var tabs: [LiveTerminalTab] = []
    var sshProfiles: [SSHConnectionProfile] = []
    var shortcuts: [TerminalShortcut] = []
    var suggestedShortcuts: [TerminalShortcut] = []
    var sshKeyInfo: SSHKeyPairInfo?

    var linuxProvisionStateByImageID: [String: LinuxRuntimeSupportState] = [:]
    var activeProvisionImageID: String?
    var activeProvisionPhase: LinuxProvisioningPhase?
    var activeProvisionMessage: String?
    var isProvisioningLinux: Bool = false
    var isNetworkOptOut: Bool = false
    var lastError: String?
    var lastStatusMessage: String?

    @ObservationIgnored private var boundLayout: ProjectWorkspaceLayout?
    @ObservationIgnored private var cleanupCoordinator: CleanupTransactionCoordinator?
    @ObservationIgnored private var linuxProvisioner: LinuxRootfsProvisioner?
    @ObservationIgnored private var activeProvisionLeaseID: String?
    @ObservationIgnored private var activeProvisionTask: Task<Void, Never>?
    @ObservationIgnored private var transports: [UUID: any TerminalBackendTransport] = [:]
    @ObservationIgnored private var streamTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var replayBuffers: [UUID: Data] = [:]
    @ObservationIgnored private var outputSinks: [UUID: @MainActor (Data) -> Void] = [:]
    @ObservationIgnored private var sshProfileStore: SSHProfileStore?
    @ObservationIgnored private var shortcutStore: TerminalShortcutStore?
    @ObservationIgnored private let sshKeyManager = SSHKeyPairManager()
    @ObservationIgnored private var nativeSessionCounter: Int = 0

    init() {
        for image in LinuxImageCatalog.curatedImages {
            linuxProvisionStateByImageID[image.id] = .rootfsNotDownloaded
        }
    }

    var activeTab: LiveTerminalTab? {
        if let activeTabID, let match = tabs.first(where: { $0.id == activeTabID }) { return match }
        return tabs.first
    }

    // MARK: - Workspace Binding

    func bind(to layout: ProjectWorkspaceLayout, networkOptOut: Bool, cleanupCoordinator: CleanupTransactionCoordinator?) async {
        let projectChanged = boundLayout?.projectID != layout.projectID
        boundLayout = layout
        isNetworkOptOut = networkOptOut
        self.cleanupCoordinator = cleanupCoordinator
        linuxProvisioner = cleanupCoordinator.map { LinuxRootfsProvisioner(coordinator: $0) }
        if projectChanged {
            for tab in tabs {
                if case .nativeRECLI = tab.method { await closeTab(id: tab.id) }
            }
            nativeSessionCounter = 0
        }
        if sshProfileStore == nil { sshProfileStore = try? SSHProfileStore() }
        if shortcutStore == nil { shortcutStore = try? TerminalShortcutStore() }
        await refreshSSHProfiles()
        await refreshShortcuts()
        sshKeyInfo = try? sshKeyManager.publicKeyInfo()
        refreshLinuxStatesForCatalog()
    }

    // MARK: - Interactive Terminal Sessions

    @discardableResult
    func openNativeRECLISession() async -> UUID? {
        guard let layout = boundLayout else {
            lastError = "Open a project workspace before starting a Native iOS RE CLI session."
            return nil
        }
        nativeSessionCounter += 1
        let title = nativeSessionCounter == 1 ? "Native RE CLI" : "Native RE CLI \(nativeSessionCounter)"
        let transport = NativeRECLITransport(workspaceRoot: layout.rootURL, projectID: layout.projectID)
        return await launchTab(title: title, method: .nativeRECLI, initialStatus: "Starting Native iOS RE CLI…", transport: transport, errorPrefix: nil)
    }

    @discardableResult
    func openSSHSession(profile: SSHConnectionProfile) async -> UUID? {
        guard !isNetworkOptOut else { lastError = SSHError.networkOptOutBlocked.structured.message; return nil }
        let transport = SSHTerminalTransport(profile: profile, profileStore: sshProfileStore, keyManager: sshKeyManager, networkOptOut: isNetworkOptOut)
        let tabID = await launchTab(
            title: "SSH: \(profile.name)",
            method: .remoteSSH(profileID: profile.id, label: profile.endpointDisplay),
            initialStatus: "Connecting to \(profile.endpointDisplay)…",
            transport: transport,
            errorPrefix: "SSH Error"
        )
        await refreshSSHProfiles()
        refreshLinuxStatesForCatalog()
        return tabID
    }

    func closeTab(id: UUID) async {
        streamTasks.removeValue(forKey: id)?.cancel()
        outputSinks.removeValue(forKey: id)
        replayBuffers.removeValue(forKey: id)
        if let transport = transports.removeValue(forKey: id) { await transport.close() }
        tabs.removeAll { $0.id == id }
        if activeTabID == id { activeTabID = tabs.last?.id }
    }

    func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
    }
    func clearError() {
        lastError = nil
        if let id = activeTab?.id { updateTab(id: id) { $0.errorMessage = nil } }
    }
    func updateTabTitle(_ title: String, for tabID: UUID) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateTab(id: tabID) { $0.title = trimmed }
    }

    func attachOutputSink(tabID: UUID, sink: (@MainActor (Data) -> Void)?) {
        if let sink {
            outputSinks[tabID] = sink
            if let buffered = replayBuffers[tabID], !buffered.isEmpty { sink(buffered) }
        } else {
            outputSinks.removeValue(forKey: tabID)
        }
    }

    func sendInput(_ data: Data, tabID: UUID) {
        guard !data.isEmpty, let transport = transports[tabID] else { return }
        let payload = Data(data)
        Task { [weak self] in
            do { try await transport.sendInput(payload) }
            catch { self?.updateTab(id: tabID) { $0.errorMessage = error.localizedDescription } }
        }
    }

    func sendText(_ text: String, tabID: UUID) {
        guard !text.isEmpty else { return }
        sendInput(Data(text.utf8), tabID: tabID)
    }

    func resize(columns: Int, rows: Int, tabID: UUID) {
        let cols = max(20, min(columns, 500))
        let rows = max(5, min(rows, 200))
        updateTab(id: tabID) { $0.cols = cols; $0.rows = rows }
        guard let transport = transports[tabID] else { return }
        Task { try? await transport.resize(columns: UInt16(cols), rows: UInt16(rows)) }
    }

    func sendSignal(_ signal: TerminalSignal, tabID: UUID) {
        if signal == .clearScreen { replayBuffers[tabID] = Data() }
        guard let transport = transports[tabID] else { return }
        Task { try? await transport.sendSignal(signal) }
    }

    // MARK: - SSH Profiles & Ed25519 Keypair

    func refreshSSHProfiles() async {
        guard let store = sshProfileStore else { return }
        sshProfiles = await store.profiles()
        updateSuggestedShortcuts()
        refreshLinuxStatesForCatalog()
    }

    func saveSSHProfile(_ profile: SSHConnectionProfile, password: String? = nil) async throws {
        if sshProfileStore == nil { sshProfileStore = try SSHProfileStore() }
        guard let store = sshProfileStore else { return }
        if await store.profile(id: profile.id) != nil {
            _ = try await store.update(profile)
        } else {
            _ = try await store.add(profile)
        }
        if let password, !password.isEmpty {
            try sshKeyManager.setPassword(password, forProfileID: profile.id)
        }
        await refreshSSHProfiles()
        lastStatusMessage = "Saved SSH host '\(profile.name)'."
        lastError = nil
    }

    func deleteSSHProfile(id: UUID) async {
        guard let store = sshProfileStore else { return }
        do {
            try await store.delete(id: id)
            try? sshKeyManager.deletePassword(forProfileID: id)
            await refreshSSHProfiles()
            lastStatusMessage = "Deleted SSH profile."
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    func saveSSHPassword(profileID: UUID, password: String) async throws {
        try sshKeyManager.setPassword(password, forProfileID: profileID)
        lastStatusMessage = "Saved SSH password securely in Keychain."
    }

    func hasSSHPassword(profileID: UUID) -> Bool {
        ((try? sshKeyManager.loadPassword(forProfileID: profileID)) ?? nil)?.isEmpty == false
    }

    func generateOrLoadSSHKey(regenerate: Bool = false) async {
        do {
            sshKeyInfo = regenerate ? try sshKeyManager.generateEd25519KeyPair() : try sshKeyManager.loadOrGenerateEd25519KeyPair()
            lastStatusMessage = regenerate ? "Generated new Ed25519 SSH keypair." : "Ed25519 SSH keypair ready."
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    func testSSHConnection(profile: SSHConnectionProfile) async -> SSHConnectionTestResult {
        let result = await SSHTerminalTransport.testConnection(profile: profile, profileStore: sshProfileStore, keyManager: sshKeyManager, networkOptOut: isNetworkOptOut)
        await refreshSSHProfiles()
        return result
    }

    func resetTrustedHostKey(profileID: UUID) async {
        guard let store = sshProfileStore else { return }
        do { _ = try await store.clearHostKeyFingerprint(for: profileID); await refreshSSHProfiles(); lastStatusMessage = "Cleared pinned host key fingerprint."; lastError = nil }
        catch { lastError = error.localizedDescription }
    }

    // MARK: - CLI Shortcuts CRUD

    func refreshShortcuts() async {
        guard let store = shortcutStore else { return }
        shortcuts = await store.shortcuts()
        updateSuggestedShortcuts()
    }

    func addShortcut(name: String, command: String, symbolName: String = "terminal") async {
        if shortcutStore == nil { shortcutStore = try? TerminalShortcutStore() }
        guard let store = shortcutStore else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !command.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            _ = try await store.add(TerminalShortcut(name: trimmed, command: command, symbolName: symbolName))
            await refreshShortcuts()
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    func updateShortcut(_ shortcut: TerminalShortcut) async {
        guard let store = shortcutStore else { return }
        do { _ = try await store.update(shortcut); await refreshShortcuts(); lastError = nil }
        catch { lastError = error.localizedDescription }
    }

    func deleteShortcut(id: UUID) async {
        guard let store = shortcutStore else { return }
        do { try await store.delete(id: id); await refreshShortcuts(); lastError = nil }
        catch { lastError = error.localizedDescription }
    }

    func resetShortcuts() async {
        guard let store = shortcutStore else { return }
        do {
            try await store.resetToDefaults()
            await refreshShortcuts()
            lastStatusMessage = "Restored default CLI shortcuts."
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    func runShortcut(_ shortcut: TerminalShortcut) {
        guard let tabID = activeTab?.id else { return }
        sendText(shortcut.command.hasSuffix(" ") ? shortcut.command : shortcut.command + "\r", tabID: tabID)
    }

    // MARK: - ARM64 Linux Rootfs Provisioning

    func provisionLinuxImage(image: VerifiedLinuxImage, preset: LinuxToolingRecipePreset? = nil, retention: RetentionPolicy = .autoDeleteOS) async {
        guard !isProvisioningLinux else { return }
        guard !isNetworkOptOut else {
            let msg = LinuxProvisioningError.networkOptOutBlocked.structured.message
            activeProvisionPhase = .failed(reason: msg); activeProvisionMessage = msg; lastError = msg
            return
        }
        guard let coordinator = cleanupCoordinator, let provisioner = linuxProvisioner, let layout = boundLayout else {
            lastError = "Environment lease coordinator is unavailable for the active workspace."
            return
        }
        isProvisioningLinux = true
        activeProvisionImageID = image.id
        activeProvisionPhase = .downloading(bytesReceived: 0, totalBytes: image.downloadBytes)
        activeProvisionMessage = "Registering durable lease for \(image.distributionName) \(image.release)…"
        linuxProvisionStateByImageID[image.id] = .downloading(progress: 0)
        lastError = nil

        let recipe = preset?.makeEnvironmentRecipe(projectID: layout.projectID)
            ?? EnvironmentRecipe(projectID: layout.projectID, backend: .disposableARM64Linux, distributionID: image.id, imageDigest: image.expectedSHA256)
        let leaseID = UUID().uuidString
        activeProvisionLeaseID = leaseID

        let task = Task<Void, Never> { [weak self] in
            defer { self?.isProvisioningLinux = false; self?.activeProvisionLeaseID = nil; self?.activeProvisionTask = nil }
            do {
                _ = try await coordinator.registerAndProvisionLease(
                    leaseID: leaseID, taskID: "rootfs-\(image.id)", projectID: layout.projectID,
                    backend: .disposableARM64Linux, baseImageDigest: image.expectedSHA256, retentionPolicy: retention, recipe: recipe
                )
                let result = try await provisioner.provision(image: image, leaseID: leaseID, networkOptOut: false) { [weak self] phase in
                    Task { @MainActor [weak self] in self?.handleProvisionPhase(phase, imageID: image.id) }
                }
                self?.linuxProvisionStateByImageID[image.id] = result.runtimeState
                self?.activeProvisionPhase = .completed(rootfsURL: result.rootfsDirectoryURL, sha256: result.archiveSHA256, state: result.runtimeState)
                self?.activeProvisionMessage = "Verified & extracted \(result.extractedFileCount) entries into lease \(result.leaseID.prefix(8))."
                self?.lastStatusMessage = "\(image.distributionName) rootfs extracted (awaiting runtime or SSH bridge)."
            } catch is CancellationError {
                self?.linuxProvisionStateByImageID[image.id] = .rootfsNotDownloaded
                self?.activeProvisionPhase = nil; self?.activeProvisionMessage = "Provisioning cancelled."
            } catch {
                self?.linuxProvisionStateByImageID[image.id] = .rootfsNotDownloaded
                self?.activeProvisionPhase = .failed(reason: error.localizedDescription)
                self?.activeProvisionMessage = error.localizedDescription; self?.lastError = error.localizedDescription
            }
        }
        activeProvisionTask = task
        await task.value
    }

    func cancelLinuxProvisioning() async {
        activeProvisionTask?.cancel(); activeProvisionTask = nil
        if let leaseID = activeProvisionLeaseID { await linuxProvisioner?.cancel(leaseID: leaseID); activeProvisionLeaseID = nil }
        if let imageID = activeProvisionImageID { linuxProvisionStateByImageID[imageID] = .rootfsNotDownloaded }
        isProvisioningLinux = false; activeProvisionPhase = nil; activeProvisionMessage = "Cancelled ARM64 Linux rootfs download."
    }

    // MARK: - Private Helpers

    private func launchTab(
        title: String, method: TerminalExecutionMethod, initialStatus: String,
        transport: any TerminalBackendTransport, errorPrefix: String?
    ) async -> UUID {
        let tabID = UUID()
        tabs.append(LiveTerminalTab(
            id: tabID, title: title, method: method, statusText: initialStatus,
            isConnected: false, errorMessage: nil, cols: 80, rows: 24
        ))
        activeTabID = tabID
        replayBuffers[tabID] = Data()
        transports[tabID] = transport
        do {
            let stream = try await transport.start(columns: 80, rows: 24)
            let status = await transport.statusDescription
            updateTab(id: tabID) { $0.isConnected = true; $0.statusText = status; $0.errorMessage = nil }
            startOutputReader(tabID: tabID, stream: stream)
            lastError = nil
        } catch {
            let msg = error.localizedDescription
            updateTab(id: tabID) { $0.isConnected = false; $0.statusText = "Connection failed"; $0.errorMessage = msg }
            if let errorPrefix { appendOutput(Data("\r\n\u{1B}[31m[\(errorPrefix)] \(msg)\u{1B}[0m\r\n".utf8), tabID: tabID) }
            lastError = msg
        }
        return tabID
    }

    private func startOutputReader(tabID: UUID, stream: AsyncStream<Data>) {
        streamTasks[tabID]?.cancel()
        streamTasks[tabID] = Task { [weak self] in
            for await chunk in stream {
                guard !Task.isCancelled else { break }
                self?.appendOutput(chunk, tabID: tabID)
            }
            self?.updateTab(id: tabID) {
                $0.isConnected = false
                if $0.errorMessage == nil { $0.statusText = "Session closed" }
            }
        }
    }

    private func appendOutput(_ data: Data, tabID: UUID) {
        guard !data.isEmpty else { return }
        var buffer = replayBuffers[tabID] ?? Data()
        buffer.append(data)
        if buffer.count > Self.maxReplayBytes { buffer = Data(buffer.dropFirst(buffer.count - Self.maxReplayBytes)) }
        replayBuffers[tabID] = buffer
        outputSinks[tabID]?(data)
    }

    private func updateTab(id: UUID, mutate: (inout LiveTerminalTab) -> Void) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        var copy = tabs[idx]; mutate(&copy); tabs[idx] = copy
    }

    private func updateSuggestedShortcuts() {
        guard let store = shortcutStore else { suggestedShortcuts = []; return }
        var list = store.suggestedShortcuts(for: sshProfiles)
        list.append(contentsOf: [
            TerminalShortcut(id: UUID(uuidString: "22222222-2222-4222-8222-000000000001")!, name: "otool -L", command: "otool -L ", symbolName: "link"),
            TerminalShortcut(id: UUID(uuidString: "22222222-2222-4222-8222-000000000002")!, name: "Disasm", command: "disasm ", symbolName: "cpu"),
            TerminalShortcut(id: UUID(uuidString: "22222222-2222-4222-8222-000000000003")!, name: "Symbols (nm)", command: "nm ", symbolName: "list.bullet.rectangle"),
            TerminalShortcut(id: UUID(uuidString: "22222222-2222-4222-8222-000000000004")!, name: "Plist Info", command: "plist ", symbolName: "doc.text")
        ])
        let existing = Set(shortcuts.map(\.command))
        suggestedShortcuts = list.filter { !existing.contains($0.command) }
    }

    private func refreshLinuxStatesForCatalog() {
        let hasLinuxSSH = sshProfiles.contains { $0.hostRole == .linuxREHost }
        for image in LinuxImageCatalog.curatedImages {
            let current = linuxProvisionStateByImageID[image.id] ?? .rootfsNotDownloaded
            switch current {
            case .downloading, .rootfsExtractedAwaitingRuntime: break
            case .rootfsNotDownloaded, .readyViaSSHBridge:
                linuxProvisionStateByImageID[image.id] = hasLinuxSSH ? .readyViaSSHBridge : .rootfsNotDownloaded
            }
        }
    }

    private func handleProvisionPhase(_ phase: LinuxProvisioningPhase, imageID: String) {
        activeProvisionPhase = phase
        switch phase {
        case .downloading(let received, let total):
            let progress = (total ?? 0) > 0 ? min(1.0, max(0.0, Double(received) / Double(total ?? 1))) : 0
            linuxProvisionStateByImageID[imageID] = .downloading(progress: progress)
            activeProvisionMessage = "Downloading pinned ARM64 archive (\(Int(progress * 100))%)…"
        case .verifyingDigest: activeProvisionMessage = "Verifying SHA-256 digest…"
        case .extractingRootfs: activeProvisionMessage = "Extracting rootfs into host-owned lease…"
        case .completed(_, _, let state):
            linuxProvisionStateByImageID[imageID] = state
            activeProvisionMessage = state.displayTitle
        case .failed(let reason):
            linuxProvisionStateByImageID[imageID] = .rootfsNotDownloaded
            activeProvisionMessage = reason
        }
    }
}
