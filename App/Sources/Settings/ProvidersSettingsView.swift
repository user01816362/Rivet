import Foundation
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Compact tinted status pill shared across provider lists and editors.
struct ProviderStatusPill: View {
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    let systemImage: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background {
            Capsule()
                .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
        }
    }
}

/// Unified native iOS 27 multi-profile Providers Settings view managing Apple On-Device,
/// unlimited cloud & local/LAN provider profiles, Keychain credentials, and agent failover defaults.
struct ProvidersSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var newlyAddedProfileID: UUID?
    @State private var fallbackModelDraft = ""

    private var chat: ChatViewModel { appState.chatViewModel }

    private var configurableProfiles: [ProviderProfile] {
        chat.profiles.filter { $0.preset != .appleOnDevice }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Form {
            activeAndAppleOnDeviceSection(palette: palette)
            configuredProvidersSection(palette: palette)
            addProviderSection(palette: palette)
            agentDefaultsSection(palette: palette)
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("Providers & Models")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $newlyAddedProfileID) { profileID in
            ProviderProfileEditorView(appState: appState, profileID: profileID)
        }
        .task {
            await chat.loadProviderProfiles()
            chat.refreshLocalModelStatus()
            fallbackModelDraft = chat.routingConfig.fallbackModelID ?? ""
        }
        .onChange(of: chat.routingConfig.fallbackModelID) { _, newValue in
            let next = newValue ?? ""
            if fallbackModelDraft != next {
                fallbackModelDraft = next
            }
        }
    }

    // MARK: - Section 1: Active Provider & Apple On-Device

    @ViewBuilder
    private func activeAndAppleOnDeviceSection(palette: RivetPalette) -> some View {
        let active = chat.activeProfile
        let isAppleActive = active?.preset == .appleOnDevice

        Section("Active Provider & Apple On-Device") {
            if let active {
                HStack(spacing: 12) {
                    SettingsIconBadge(systemImage: active.preset.symbolName, color: Self.tintColor(for: active.preset))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(active.displayName)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            ProviderStatusPill(text: "Active", systemImage: "checkmark", tint: palette.statusVerified)
                        }
                        Text(verbatim: active.selectedModelID)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }

            switch chat.localModelStatus {
            case .available(let description):
                Label(description, systemImage: "checkmark.seal.fill")
                    .font(.subheadline)
                    .foregroundStyle(palette.statusVerified)
            case .unavailable(let reason, _):
                VStack(alignment: .leading, spacing: 4) {
                    Label("Apple Foundation Models Unavailable", systemImage: "info.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.statusWarning)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            HStack(spacing: 10) {
                if !isAppleActive,
                   let appleProfile = chat.profiles.first(where: { $0.preset == .appleOnDevice }) {
                    Button("Use Apple On-Device") {
                        Task {
                            await chat.selectActiveProfile(id: appleProfile.id)
                            appState.showToast("Switched to Apple On-Device")
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }

                Button {
                    chat.refreshLocalModelStatus()
                    appState.showToast("Refreshed local availability", systemImage: "arrow.clockwise")
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Section 2: Configured Providers

    @ViewBuilder
    private func configuredProvidersSection(palette: RivetPalette) -> some View {
        Section {
            ForEach(configurableProfiles) { profile in
                NavigationLink {
                    ProviderProfileEditorView(appState: appState, profileID: profile.id)
                } label: {
                    providerRow(profile: profile, palette: palette)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !profile.isBuiltIn {
                        Button(role: .destructive) {
                            Task {
                                await chat.deleteProviderProfile(id: profile.id)
                                appState.showToast("Deleted \(profile.displayName)", systemImage: "trash")
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }

                    Button {
                        Task {
                            if let copy = await chat.duplicateProviderProfile(id: profile.id) {
                                appState.showToast("Duplicated \(copy.displayName)", systemImage: "doc.on.doc")
                            }
                        }
                    } label: {
                        Label("Duplicate", systemImage: "doc.on.doc")
                    }
                    .tint(.blue)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if profile.id != chat.routingConfig.activeProfileID {
                        Button {
                            Task {
                                await chat.selectActiveProfile(id: profile.id)
                                appState.showToast("Active: \(profile.displayName)")
                            }
                        } label: {
                            Label("Set Active", systemImage: "checkmark.circle")
                        }
                        .tint(.green)
                    }
                }
            }
        } header: {
            Text("Configured Providers")
        } footer: {
            Text("API keys and AWS SigV4 credentials are stored exclusively in the iOS Keychain, pinned to each profile's host. Swipe left to duplicate or delete custom profiles.")
        }
    }

    @ViewBuilder
    private func providerRow(profile: ProviderProfile, palette: RivetPalette) -> some View {
        let isActive = profile.id == chat.routingConfig.activeProfileID
        let badge = statusBadge(for: profile, palette: palette)

        HStack(spacing: 12) {
            SettingsIconBadge(systemImage: profile.preset.symbolName, color: Self.tintColor(for: profile.preset))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(profile.displayName)
                        .font(.body.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(palette.statusVerified)
                    }
                }

                Text(verbatim: profile.selectedModelID)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .rivetTechnicalLTR()

                HStack(spacing: 6) {
                    ProviderStatusPill(text: badge.title, systemImage: badge.icon, tint: badge.tint)
                    if let latency = profile.lastTestLatencyMs {
                        ProviderStatusPill(text: "\(latency) ms", systemImage: nil, tint: palette.tertiaryText)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Section 3: Add Provider Menu (All 14 Presets + Custom Protocols)

    @ViewBuilder
    private func addProviderSection(palette: RivetPalette) -> some View {
        Section {
            Menu {
                Section("Cloud Providers") {
                    addPresetButton("OpenAI", preset: .openAI)
                    addPresetButton("Anthropic", preset: .anthropic)
                    addPresetButton("Google Gemini", preset: .gemini)
                    addPresetButton("AWS Bedrock", preset: .awsBedrock)
                    addPresetButton("Azure OpenAI", preset: .azureOpenAI)
                    addPresetButton("OpenRouter", preset: .openRouter)
                    addPresetButton("DeepSeek", preset: .deepSeek)
                    addPresetButton("xAI (Grok)", preset: .xAI)
                    addPresetButton("Groq", preset: .groq)
                    addPresetButton("Mistral", preset: .mistral)
                }

                Section("Local & LAN Servers") {
                    addPresetButton("Ollama (Local/LAN)", preset: .ollama)
                    addPresetButton("LM Studio (Local/LAN)", preset: .lmStudio)
                }

                Section("Custom Endpoints") {
                    addPresetButton("Custom OpenAI-Compatible", preset: .custom, protocolOverride: .openAIChatCompletionsSSE)
                    addPresetButton("Custom Anthropic-Compatible", preset: .custom, protocolOverride: .anthropicMessagesSSE)
                    addPresetButton("Custom Gemini-Compatible", preset: .custom, protocolOverride: .geminiGenerateContentSSE)
                }
            } label: {
                Label("Add Provider", systemImage: "plus.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }
        } footer: {
            Text("Add unlimited named accounts, regional endpoints, local LAN servers, or custom API proxies.")
        }
    }

    @ViewBuilder
    private func addPresetButton(
        _ title: String,
        preset: ProviderPreset,
        protocolOverride: StreamingProtocol? = nil
    ) -> some View {
        Button {
            Task {
                let customName: String? = (preset == .custom && protocolOverride != nil) ? title : nil
                if let created = await chat.addProviderProfile(
                    preset: preset,
                    customName: customName,
                    streamingProtocol: protocolOverride
                ) {
                    newlyAddedProfileID = created.id
                }
            }
        } label: {
            Label(title, systemImage: preset.symbolName)
        }
    }

    // MARK: - Section 4: Agent Defaults & Failover

    @ViewBuilder
    private func agentDefaultsSection(palette: RivetPalette) -> some View {
        let fallbackOptions = chat.profiles.filter { $0.id != chat.routingConfig.activeProfileID }
        let fallbackProfileBinding = Binding<UUID?>(
            get: { chat.routingConfig.fallbackProfileID },
            set: { newID in
                Task {
                    await chat.updateRoutingConfig(
                        fallbackProfileID: newID,
                        fallbackModelID: newID == nil ? nil : fallbackModelDraft,
                        maxToolTurns: chat.routingConfig.maxToolTurns,
                        enableAutoCheckpoint: chat.routingConfig.enableAutoCheckpoint
                    )
                }
            }
        )
        let maxTurnsBinding = Binding<Int>(
            get: { max(6, min(100, chat.routingConfig.maxToolTurns)) },
            set: { newTurns in
                Task {
                    await chat.updateRoutingConfig(
                        fallbackProfileID: chat.routingConfig.fallbackProfileID,
                        fallbackModelID: chat.routingConfig.fallbackModelID,
                        maxToolTurns: newTurns,
                        enableAutoCheckpoint: chat.routingConfig.enableAutoCheckpoint
                    )
                }
            }
        )
        let autoCheckpointBinding = Binding<Bool>(
            get: { chat.routingConfig.enableAutoCheckpoint },
            set: { newVal in
                Task {
                    await chat.updateRoutingConfig(
                        fallbackProfileID: chat.routingConfig.fallbackProfileID,
                        fallbackModelID: chat.routingConfig.fallbackModelID,
                        maxToolTurns: chat.routingConfig.maxToolTurns,
                        enableAutoCheckpoint: newVal
                    )
                }
            }
        )

        Section {
            Picker("Fallback Provider", selection: fallbackProfileBinding) {
                Text("None").tag(UUID?.none)
                ForEach(fallbackOptions) { profile in
                    Text(profile.displayName).tag(Optional(profile.id))
                }
            }

            if let fallbackID = chat.routingConfig.fallbackProfileID,
               let fallbackProfile = chat.profiles.first(where: { $0.id == fallbackID }) {
                TextField(
                    "Fallback Model (default: \(fallbackProfile.selectedModelID))",
                    text: $fallbackModelDraft
                )
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .rivetTechnicalLTR()
                .onSubmit {
                    Task {
                        await chat.updateRoutingConfig(
                            fallbackProfileID: fallbackID,
                            fallbackModelID: fallbackModelDraft,
                            maxToolTurns: chat.routingConfig.maxToolTurns,
                            enableAutoCheckpoint: chat.routingConfig.enableAutoCheckpoint
                        )
                    }
                }
            }

            Stepper(value: maxTurnsBinding, in: 6...100) {
                LabeledContent("Max Tool Turns") {
                    Text("\(chat.routingConfig.maxToolTurns)")
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                }
            }

            Toggle("Auto-Checkpoint Before Edits", isOn: autoCheckpointBinding)
                .tint(palette.accent)
        } header: {
            Text("Agent Defaults & Failover")
        } footer: {
            Text("If the active provider fails before streaming output, Rivet can automatically fail over to the selected fallback provider.")
        }
    }

    // MARK: - Status & Icon Helpers

    private func statusBadge(for profile: ProviderProfile, palette: RivetPalette) -> (title: String, icon: String, tint: Color) {
        let classification = EndpointURLValidator.classify(profile.baseURLString)
        if profile.authMode == .none {
            if case .localLANHTTP = classification {
                return ("LAN HTTP", "wifi", palette.statusWarning)
            }
            return ("Keyless Local", "desktopcomputer", palette.accent)
        }
        let hasCred = chat.profileCredentialStatusByID[profile.id] == true
        if case .localLANHTTP = classification, hasCred {
            return ("LAN HTTP", "wifi", palette.statusWarning)
        }
        if hasCred {
            return ("Keychain", "key.fill", palette.statusVerified)
        }
        return ("Needs Key", "exclamationmark.circle", palette.statusWarning)
    }

    static func tintColor(for preset: ProviderPreset) -> Color {
        switch preset {
        case .appleOnDevice: return .blue
        case .openAI: return .teal
        case .anthropic: return .orange
        case .gemini: return .indigo
        case .awsBedrock: return .yellow
        case .azureOpenAI: return .cyan
        case .openRouter: return .purple
        case .deepSeek: return .blue
        case .xAI: return .gray
        case .groq: return .pink
        case .mistral: return .red
        case .ollama, .lmStudio: return .green
        case .custom: return .mint
        }
    }
}
