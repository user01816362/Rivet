import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore

extension ChatViewModel {
    // MARK: - Off-Main Keychain Credentials

    /// Stores a provider API key strictly in host Keychain off `@MainActor`.
    func saveAPIKey(_ key: String, for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeAPIKey(for: provider)
            return
        }
        let service = keychainService
        Task { @MainActor [weak self] in
            let saveError = await Task.detached(priority: .userInitiated) { () -> String? in
                let vault = SystemKeychainVault()
                do {
                    try vault.setSecretString(trimmed, service: service, account: "provider.\(provider.rawValue)")
                    let pinnedStore = HostPinnedCredentialStore(vault: vault, service: service)
                    for deployment in ProviderCatalog.referenceDeployments where deployment.provider == provider {
                        if deployment.endpointURL != nil {
                            try? pinnedStore.storeAPIKey(trimmed, for: deployment)
                        }
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            self?.lastError = saveError
            self?.refreshAPIKeyStatuses()
        }
    }

    /// Deletes a provider API key from host Keychain off `@MainActor`.
    func removeAPIKey(for provider: ProviderID) {
        guard provider != .appleOnDevice else { return }
        let service = keychainService
        Task { @MainActor [weak self] in
            let deleteError = await Task.detached(priority: .userInitiated) { () -> String? in
                let vault = SystemKeychainVault()
                do {
                    try vault.deleteSecret(service: service, account: "provider.\(provider.rawValue)")
                    let pinnedStore = HostPinnedCredentialStore(vault: vault, service: service)
                    for deployment in ProviderCatalog.referenceDeployments where deployment.provider == provider {
                        try? pinnedStore.deleteAPIKey(for: deployment)
                    }
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            self?.lastError = deleteError
            self?.refreshAPIKeyStatuses()
        }
    }

    /// Probes Keychain provider credentials off `@MainActor` via `Task.detached`.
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
                    if provider == .appleOnDevice {
                        map[provider] = false
                        continue
                    }
                    let stored = try? vault.getSecretString(
                        service: service,
                        account: "provider.\(provider.rawValue)"
                    )
                    map[provider] = (stored?.isEmpty == false)
                }
                return map
            }.value

            guard let self, !Task.isCancelled, self.apiKeyProbeGeneration == generation else { return }
            self.apiKeyStatusByProvider = statuses
        }
    }

    /// Loads a stored Keychain API key for `provider` off `@MainActor`.
    func loadAPIKeyOffMain(for provider: ProviderID) async -> String? {
        guard provider != .appleOnDevice else { return nil }
        let service = keychainService
        return await Task.detached(priority: .userInitiated) {
            let vault = SystemKeychainVault()
            return try? vault.getSecretString(service: service, account: "provider.\(provider.rawValue)")
        }.value
    }

    // MARK: - Context Chips, Voice Dictation, Branching, Redacted Export & Fresh Thread

    func addContextChip(_ chip: AttachedContextChip) {
        let alreadyPresent = contextChips.contains {
            $0.id == chip.id || ($0.title == chip.title && $0.subtitle == chip.subtitle)
        }
        if !alreadyPresent {
            contextChips.append(chip)
        }
    }

    func removeContextChip(id: String) {
        contextChips.removeAll { $0.id == id }
    }

    func startVoiceDictation(workspace: WorkspaceStore, inspector: InspectorViewModel) async {
        isDictating = true
        let projectName = workspace.activeProject?.name
        let networkOptOut = workspace.activeProject?.networkOptOut ?? false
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
            networkOptOut: networkOptOut,
            projectName: projectName,
            binaryNames: binaryNames,
            topSymbols: topSymbols
        )
    }

    func stopVoiceDictation() {
        voiceDictation.stopRecording()
    }

    func editAndBranch(from messageID: String, newText: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let prefixMessages = Array(messages[..<index])
        messages = prefixMessages
        pendingBranchParentID = messageID
        composerText = newText
        scrollAnchorMessageID = prefixMessages.last?.id
        recomputeContextBudget()
        persistSession()
    }

    /// Copies the editable voice dictation transcript into the composer without auto-sending.
    func applyDictationDraftToComposer() {
        voiceDictation.stopRecording(preserveStatus: false)
        let candidate = voiceDictation.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = dictationDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let textToInsert = candidate.isEmpty ? fallback : candidate

        if !textToInsert.isEmpty {
            if composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                composerText = textToInsert
            } else {
                composerText = "\(composerText) \(textToInsert)"
            }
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
        let cancelController = activeTurnCancellation
        activeTurnCancellation = nil
        if let cancelController {
            Task { await cancelController.stopJob() }
        }
        isGenerating = false
        isJobRunning = false
        messages = []
        queuedFollowUps = []
        attachedPaths = []
        contextChips = []
        selectedContextExcerpt = nil
        liveStreamingMarkdown = ""
        liveStreamingBlocks = []
        liveToolActivityNote = nil
        journalFacts = []
        totalInputTokensAccumulated = 0
        totalOutputTokensAccumulated = 0
        retainedContextReport = nil
        scrollAnchorMessageID = nil
        pendingBranchParentID = nil
        lastFailedPrompt = nil
        previousTurnProvider = nil
        recomputeContextBudget()
        persistSession(immediate: true)
    }
}
