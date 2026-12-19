import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore

extension ChatViewModel {
    // MARK: - Multi-Profile Store CRUD & Routing Configuration

    /// Reloads all persisted provider profiles and routing config from `ProviderProfileStore`.
    func loadProviderProfiles() async {
        await syncProfilesFromStore()
    }

    /// Creates and persists a new named provider profile for any preset (and optional wire format).
    @discardableResult
    func addProviderProfile(
        preset: ProviderPreset,
        customName: String? = nil,
        streamingProtocol: StreamingProtocol? = nil
    ) async -> ProviderProfile? {
        let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingCount = profiles.filter { $0.preset == preset }.count
        let resolvedName = (trimmed?.isEmpty == false)
            ? (trimmed ?? preset.displayName)
            : (existingCount == 0 ? preset.displayName : "\(preset.displayName) \(existingCount + 1)")

        var resolvedAuth = preset.defaultAuthMode
        var resolvedHeader = preset.defaultCustomAuthHeaderName
        if preset == .custom, let proto = streamingProtocol {
            if proto == .anthropicMessagesSSE {
                resolvedAuth = .xAPIKey
                resolvedHeader = "x-api-key"
            } else if proto == .geminiGenerateContentSSE {
                resolvedAuth = .customHeader
                resolvedHeader = "x-goog-api-key"
            }
        }

        let profile = ProviderProfile(
            displayName: resolvedName,
            preset: preset,
            streamingProtocol: streamingProtocol ?? preset.defaultProtocol,
            authMode: resolvedAuth,
            customAuthHeaderName: resolvedHeader,
            supportsTools: true,
            supportsVision: preset != .deepSeek && preset != .appleOnDevice,
            isBuiltIn: false
        )
        do {
            let added = try await profileStore.addProfile(profile)
            await syncProfilesFromStore()
            return added
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func saveProviderProfile(_ profile: ProviderProfile) async {
        do { _ = try await profileStore.updateProfile(profile); await syncProfilesFromStore() }
        catch { lastError = error.localizedDescription }
    }

    @discardableResult
    func duplicateProviderProfile(id: UUID) async -> ProviderProfile? {
        do { let copy = try await profileStore.duplicateProfile(id: id); await syncProfilesFromStore(); return copy }
        catch { lastError = error.localizedDescription; return nil }
    }

    func deleteProviderProfile(id: UUID) async {
        let removed = profiles.first(where: { $0.id == id })
        do {
            try await profileStore.deleteProfile(id: id)
            if let removed {
                await deleteProfileAPIKey(profile: removed)
                await deleteProfileAWSSigV4(profile: removed)
            }
            discoveredModelsByProfileID.removeValue(forKey: id)
            modelsFetchedAtByProfileID.removeValue(forKey: id)
            await syncProfilesFromStore()
        } catch { lastError = error.localizedDescription }
    }

    func selectActiveProfile(id: UUID) async {
        do { try await profileStore.setActiveProfile(id: id); await syncProfilesFromStore(); persistSession() }
        catch { lastError = error.localizedDescription }
    }

    func updateRoutingConfig(fallbackProfileID: UUID?, fallbackModelID: String?, maxToolTurns: Int, enableAutoCheckpoint: Bool) async {
        do {
            try await profileStore.setFallback(profileID: fallbackProfileID, modelID: fallbackModelID)
            try await profileStore.updateRoutingSettings(maxToolTurns: maxToolTurns, enableAutoCheckpoint: enableAutoCheckpoint)
            await syncProfilesFromStore()
        } catch { lastError = error.localizedDescription }
    }

    private func syncProfilesFromStore() async {
        let snapshot = await profileStore.snapshot()
        profiles = snapshot.profiles
        routingConfig = snapshot.routing
        syncSelectionFromActiveProfile()
        clampSelectedEffortToDeployment()
        refreshProfileCredentialStatuses()
        recomputeContextBudget()
    }

    // MARK: - Per-Profile Keychain API Keys & AWS SigV4 Credentials

    func saveProfileAPIKey(profile: ProviderProfile, secret: String) async {
        await runProfileKeychainMutation { try $0.saveProfileAPIKey(secret, for: profile) }
    }

    func deleteProfileAPIKey(profile: ProviderProfile) async {
        await runProfileKeychainMutation { try $0.deleteProfileAPIKey(for: profile) }
    }

    func saveProfileAWSSigV4(profile: ProviderProfile, credentials: AWSSigV4Credentials) async {
        await runProfileKeychainMutation { try $0.saveAWSSigV4(credentials, for: profile) }
    }

    func deleteProfileAWSSigV4(profile: ProviderProfile) async {
        await runProfileKeychainMutation { try $0.deleteAWSSigV4(for: profile) }
    }

    private func runProfileKeychainMutation(
        _ work: @Sendable @escaping (HostPinnedCredentialStore) throws -> Void
    ) async {
        let service = keychainService
        let err = await Task.detached(priority: .userInitiated) { () -> String? in
            let store = HostPinnedCredentialStore(vault: SystemKeychainVault(), service: service)
            do {
                try work(store)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        if let err { lastError = err }
        refreshProfileCredentialStatuses()
    }

    func maskedKeyPreview(for profile: ProviderProfile) async -> String? {
        let service = keychainService
        let preview = await Task.detached(priority: .userInitiated) { () -> String? in
            let store = HostPinnedCredentialStore(vault: SystemKeychainVault(), service: service)
            return try? store.maskedAPIKeyPreview(for: profile)
        }.value
        if let preview {
            profileMaskedKeyByID[profile.id] = preview
        } else {
            profileMaskedKeyByID.removeValue(forKey: profile.id)
        }
        return preview
    }

    func loadProfileAPIKey(for profile: ProviderProfile, networkOptOut: Bool = false) async -> String? {
        guard profile.preset != .appleOnDevice, profile.authMode != .none else { return nil }
        let service = keychainService
        return await Task.detached(priority: .userInitiated) { () -> String? in
            let vault = SystemKeychainVault()
            let store = HostPinnedCredentialStore(vault: vault, service: service, networkOptOut: networkOptOut)
            if let key = try? store.loadProfileAPIKey(for: profile, networkOptOut: networkOptOut), !key.isEmpty {
                return key
            }
            guard profile.isBuiltIn,
                  profile.preset.mappedProviderID != .customOpenAICompatible,
                  let endpoint = (try? profile.resolvedDeployment())?.endpointURL,
                  (!networkOptOut || EndpointURLValidator.isLoopback(endpoint)) else {
                return nil
            }
            return try? vault.getSecretString(service: service, account: "provider.\(profile.preset.mappedProviderID.rawValue)")
        }.value
    }

    func loadProfileAWSSigV4(for profile: ProviderProfile, networkOptOut: Bool = false) async -> AWSSigV4Credentials? {
        let service = keychainService
        return await Task.detached(priority: .userInitiated) { () -> AWSSigV4Credentials? in
            let store = HostPinnedCredentialStore(vault: SystemKeychainVault(), service: service, networkOptOut: networkOptOut)
            return try? store.loadAWSSigV4(for: profile, networkOptOut: networkOptOut)
        }.value
    }

    func refreshProfileCredentialStatuses() {
        profileCredentialProbeTask?.cancel()
        profileCredentialProbeGeneration &+= 1
        let generation = profileCredentialProbeGeneration
        let service = keychainService
        let snapshot = profiles

        profileCredentialProbeTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { () -> ([UUID: Bool], [UUID: String]) in
                let vault = SystemKeychainVault()
                let store = HostPinnedCredentialStore(vault: vault, service: service)
                var hasCred: [UUID: Bool] = [:]
                var masked: [UUID: String] = [:]
                for profile in snapshot {
                    if profile.preset == .appleOnDevice || profile.authMode == .none {
                        hasCred[profile.id] = false
                        continue
                    }
                    if profile.authMode == .awsSigV4 {
                        let creds = try? store.loadAWSSigV4(for: profile, networkOptOut: false)
                        let valid = creds.map { !$0.accessKeyID.isEmpty && !$0.secretAccessKey.isEmpty } ?? false
                        hasCred[profile.id] = valid
                        if let accessID = creds?.accessKeyID, valid {
                            masked[profile.id] = HostPinnedCredentialStore.maskSecret(accessID)
                        }
                    } else if let preview = try? store.maskedAPIKeyPreview(for: profile) {
                        hasCred[profile.id] = true
                        masked[profile.id] = preview
                    } else if profile.isBuiltIn,
                              profile.preset.mappedProviderID != .customOpenAICompatible,
                              let legacy = try? vault.getSecretString(service: service, account: "provider.\(profile.preset.mappedProviderID.rawValue)"),
                              !legacy.isEmpty {
                        hasCred[profile.id] = true
                        masked[profile.id] = HostPinnedCredentialStore.maskSecret(legacy)
                    } else {
                        hasCred[profile.id] = false
                    }
                }
                return (hasCred, masked)
            }.value

            guard let self, !Task.isCancelled, self.profileCredentialProbeGeneration == generation else { return }
            self.profileCredentialStatusByID = result.0
            self.profileMaskedKeyByID = result.1
        }
    }

    // MARK: - Live Connection Testing & Model Discovery

    func testProviderConnection(
        profile: ProviderProfile,
        override: ProviderCredentialOverride? = nil,
        networkOptOut: Bool = false
    ) async -> ProviderConnectionTestResult {
        let client = ProviderDiscoveryClient(networkOptOut: networkOptOut, cache: modelCache)
        let store = HostPinnedCredentialStore(vault: keychainVault, service: keychainService, networkOptOut: networkOptOut)
        let result = await client.testConnection(for: profile, credentialStore: store, override: override)
        if result.isSuccess {
            if !result.models.isEmpty {
                discoveredModelsByProfileID[profile.id] = result.models
                modelsFetchedAtByProfileID[profile.id] = result.checkedAt
            }
            if profiles.contains(where: { $0.id == profile.id }) {
                try? await profileStore.recordTestResult(profileID: profile.id, testedAt: result.checkedAt, latencyMs: result.latencyMs)
                await syncProfilesFromStore()
            }
        }
        return result
    }

    func fetchModels(
        for profile: ProviderProfile,
        override: ProviderCredentialOverride? = nil,
        forceRefresh: Bool = false,
        networkOptOut: Bool = false
    ) async throws -> [DiscoveredModel] {
        let client = ProviderDiscoveryClient(networkOptOut: networkOptOut, cache: modelCache)
        let store = HostPinnedCredentialStore(vault: keychainVault, service: keychainService, networkOptOut: networkOptOut)
        let models = try await client.discoverModels(
            for: profile,
            credentialStore: store,
            override: override,
            forceRefresh: forceRefresh
        )
        discoveredModelsByProfileID[profile.id] = models
        modelsFetchedAtByProfileID[profile.id] = Date()
        return models
    }

    // MARK: - Legacy Provider Keychain Compatibility

    func saveAPIKey(_ key: String, for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { removeAPIKey(for: provider); return }
        runLegacyKeychainMutation(provider: provider) { vault, pinned, service, account in
            try vault.setSecretString(trimmed, service: service, account: account)
            for dep in ProviderCatalog.referenceDeployments where dep.provider == provider && dep.endpointURL != nil {
                try? pinned.storeAPIKey(trimmed, for: dep)
            }
        }
    }

    func removeAPIKey(for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        runLegacyKeychainMutation(provider: provider) { vault, pinned, service, account in
            try vault.deleteSecret(service: service, account: account)
            for dep in ProviderCatalog.referenceDeployments where dep.provider == provider {
                try? pinned.deleteAPIKey(for: dep)
            }
        }
    }

    private func runLegacyKeychainMutation(
        provider: ProviderID,
        _ work: @Sendable @escaping (SystemKeychainVault, HostPinnedCredentialStore, String, String) throws -> Void
    ) {
        let service = keychainService
        let account = "provider.\(provider.rawValue)"
        Task { @MainActor [weak self] in
            self?.lastError = await Task.detached(priority: .userInitiated) { () -> String? in
                let vault = SystemKeychainVault()
                let pinned = HostPinnedCredentialStore(vault: vault, service: service)
                do { try work(vault, pinned, service, account); return nil } catch { return error.localizedDescription }
            }.value
            self?.refreshAPIKeyStatuses()
            self?.refreshProfileCredentialStatuses()
        }
    }

    func refreshAPIKeyStatuses() {
        apiKeyProbeTask?.cancel()
        apiKeyProbeGeneration &+= 1
        let generation = apiKeyProbeGeneration
        let service = keychainService

        apiKeyProbeTask = Task { @MainActor [weak self] in
            let statuses = await Task.detached(priority: .utility) { () -> [ProviderID: Bool] in
                let vault = SystemKeychainVault()
                var map: [ProviderID: Bool] = [:]
                for provider in ProviderID.allCases {
                    if provider == .appleOnDevice { map[provider] = false; continue }
                    let stored = try? vault.getSecretString(service: service, account: "provider.\(provider.rawValue)")
                    map[provider] = (stored?.isEmpty == false)
                }
                return map
            }.value
            guard let self, !Task.isCancelled, self.apiKeyProbeGeneration == generation else { return }
            self.apiKeyStatusByProvider = statuses
        }
    }

    func loadAPIKeyOffMain(for provider: ProviderID) async -> String? {
        guard provider != .appleOnDevice else { return nil }
        let service = keychainService
        return await Task.detached(priority: .userInitiated) {
            try? SystemKeychainVault().getSecretString(service: service, account: "provider.\(provider.rawValue)")
        }.value
    }

    // MARK: - Context Chips, Voice Dictation, Branching, Redacted Export & Fresh Thread

    func addContextChip(_ chip: AttachedContextChip) {
        let exists = contextChips.contains { $0.id == chip.id || ($0.title == chip.title && $0.subtitle == chip.subtitle) }
        if !exists { contextChips.append(chip) }
    }

    func removeContextChip(id: String) { contextChips.removeAll { $0.id == id } }

    func startVoiceDictation(workspace: WorkspaceStore, inspector: InspectorViewModel) async {
        isDictating = true
        var binaryNames = workspace.originals.map(\.originalFilename)
        var topSymbols: [String] = []
        for inv in workspace.inventories.values {
            for binary in inv.binaries {
                binaryNames.append((binary.relativePath as NSString).lastPathComponent)
                for slice in binary.slices {
                    for sym in slice.symbols.prefix(20) where sym.isDefined && !sym.isDebugStab {
                        topSymbols.append(sym.demangledName ?? sym.readableName)
                    }
                }
            }
        }
        if !inspector.hexRelativePath.isEmpty {
            binaryNames.append((inspector.hexRelativePath as NSString).lastPathComponent)
        }
        await voiceDictation.startRecording(
            networkOptOut: workspace.activeProject?.networkOptOut ?? false,
            projectName: workspace.activeProject?.name,
            binaryNames: binaryNames,
            topSymbols: topSymbols
        )
    }

    func stopVoiceDictation() { voiceDictation.stopRecording() }

    func editAndBranch(from messageID: String, newText: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages = Array(messages[..<index])
        pendingBranchParentID = messageID
        composerText = newText
        scrollAnchorMessageID = messages.last?.id
        recomputeContextBudget()
        persistSession()
    }

    func applyDictationDraftToComposer() {
        voiceDictation.stopRecording(preserveStatus: false)
        let candidate = voiceDictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = dictationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToInsert = candidate.isEmpty ? fallback : candidate
        if !textToInsert.isEmpty {
            composerText = composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? textToInsert
                : "\(composerText) \(textToInsert)"
        }
        voiceDictation.reset()
        dictationDraft = ""
        isDictating = false
        dictationStatusNote = "Dictation added to composer — review and tap Send when ready."
        persistSession()
    }

    func cancelDictation() {
        voiceDictation.reset()
        dictationDraft = ""
        isDictating = false
        dictationStatusNote = nil
    }

    func exportRedactedTranscript() -> String {
        var lines: [String] = ["# Rivet Conversation Transcript", ""]
        for message in messages {
            lines.append("## \(message.role.rawValue.capitalized)")
            lines.append(message.text)
            for card in message.inlineCards {
                lines.append("- [\(card.kind.rawValue)] **\(card.title)**: \(card.summary)")
            }
            lines.append("")
        }
        return SecretRedactor.redact(lines.joined(separator: "\n")).redacted
    }

    func startFreshConversation() {
        activeGenerationTask?.cancel()
        activeGenerationTask = nil
        cancelClarificationRequest()
        if let cancelController = activeTurnCancellation {
            activeTurnCancellation = nil
            Task { await cancelController.stopJob() }
        }
        isGenerating = false; isJobRunning = false
        messages = []; queuedFollowUps = []; attachedPaths = []; contextChips = []
        selectedContextExcerpt = nil
        liveStreamingMarkdown = ""; liveStreamingBlocks = []
        liveToolActivityNote = nil; activeToolInputPreview = nil; activeRetryNotice = nil
        journalFacts = []; totalInputTokensAccumulated = 0; totalOutputTokensAccumulated = 0
        retainedContextReport = nil; scrollAnchorMessageID = nil; pendingBranchParentID = nil
        lastFailedPrompt = nil; previousTurnProvider = nil
        recomputeContextBudget()
        persistSession(immediate: true)
    }
}
