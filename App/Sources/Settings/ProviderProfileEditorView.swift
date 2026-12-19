import Foundation
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Full native iOS 27 Form editor for any `ProviderProfile`: endpoint URL validation,
/// wire protocol, auth mode, Keychain API key / AWS SigV4 credentials, provider-specific
/// options, collapsible extra HTTP headers, live unsaved connection testing, and model picker.
struct ProviderProfileEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let profileID: UUID

    @State private var draft = ProviderProfile(preset: .openAI)
    @State private var didLoadDraft = false
    @State private var secretDraft = ""
    @State private var isSecretVisible = false
    @State private var maskedKeyPreview: String?
    @State private var awsAccessKeyID = ""
    @State private var awsSecretAccessKey = ""
    @State private var awsSessionToken = ""
    @State private var isAWSSecretVisible = false
    @State private var hasStoredAWSCreds = false
    @State private var isExtraHeadersExpanded = false
    @State private var isTestingConnection = false
    @State private var isFetchingModels = false
    @State private var modelFetchError: String?
    @State private var testResult: ProviderConnectionTestResult?
    @State private var isModelPickerPresented = false
    @State private var pendingRemoveKey: RemoveKeyToken?
    @State private var pendingDeleteProfile: DeleteProfileToken?

    private struct RemoveKeyToken: Identifiable, Hashable { let id = "remove-key" }
    private struct DeleteProfileToken: Identifiable, Hashable { let id = "delete-profile" }

    private static let selectableProtocols: [(StreamingProtocol, String)] = [
        (.openAIChatCompletionsSSE, "OpenAI Chat"),
        (.openAIResponsesSSE, "OpenAI Responses"),
        (.anthropicMessagesSSE, "Anthropic Messages"),
        (.geminiGenerateContentSSE, "Gemini Native"),
        (.bedrockConverseEventStream, "AWS Bedrock Converse")
    ]
    private static let awsRegionPresets = [
        "us-east-1", "us-west-2", "eu-west-1", "eu-central-1", "ap-northeast-1", "ap-southeast-1"
    ]

    private var chat: ChatViewModel { appState.chatViewModel }
    private var networkOptOut: Bool { appState.workspaceStore.activeProject?.networkOptOut ?? false }
    private var isActiveProfile: Bool { chat.routingConfig.activeProfileID == profileID }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Form {
            identityAndEndpointSection(palette: palette)
            if draft.authMode != .none { credentialsSection(palette: palette) }
            providerOptionsSection(palette: palette)
            ProviderExtraHeadersSection(headers: $draft.extraHeaders, isExpanded: $isExtraHeadersExpanded, palette: palette)
            connectionAndModelsSection(palette: palette)
            profileActionsSection(palette: palette)
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle(draft.displayName.isEmpty ? "Edit Provider" : draft.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    Task {
                        await persistDraft()
                        appState.showToast("Saved \(draft.displayName)")
                    }
                }
                .disabled(draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task(id: profileID) { await loadInitialState() }
        .sheet(isPresented: $isModelPickerPresented) {
            ModelPickerSheet(
                profile: draft,
                models: chat.discoveredModelsByProfileID[profileID] ?? [],
                fetchedAt: chat.modelsFetchedAtByProfileID[profileID],
                selectedModelID: draft.selectedModelID,
                isRefreshing: isFetchingModels,
                refreshError: modelFetchError,
                onRefresh: { Task { await refreshModels(forceRefresh: true) } },
                onSelectModel: { model in
                    draft.selectedModelID = model.id
                    draft.supportsVision = model.supportsVision
                    if let ctx = model.contextWindowTokens { draft.contextWindowTokens = ctx }
                    Task { await persistDraft() }
                },
                onSelectCustomID: { customID in
                    draft.selectedModelID = customID
                    Task { await persistDraft() }
                }
            )
        }
        .confirmationDialog("Remove Stored Credentials?", item: $pendingRemoveKey, titleVisibility: .visible) { _ in
            Button("Remove from Keychain", role: .destructive) { Task { await removeStoredCredentials() } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Deletes the host-pinned credential for \(draft.displayName) from the iOS Keychain.")
        }
        .confirmationDialog("Delete Provider Profile?", item: $pendingDeleteProfile, titleVisibility: .visible) { _ in
            Button("Delete Profile", role: .destructive) {
                Task {
                    await chat.deleteProviderProfile(id: profileID)
                    appState.showToast("Deleted \(draft.displayName)", systemImage: "trash")
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Removes \(draft.displayName) and its stored Keychain credentials.")
        }
    }

    // MARK: - Identity & Endpoint

    @ViewBuilder
    private func identityAndEndpointSection(palette: RivetPalette) -> some View {
        let classification = EndpointURLValidator.classify(draft.baseURLString)
        Section("Identity & Endpoint") {
            TextField("Profile Name", text: $draft.displayName).autocorrectionDisabled(true)
            LabeledContent("Preset") {
                Label(draft.preset.displayName, systemImage: draft.preset.symbolName)
                    .font(.subheadline).foregroundStyle(palette.secondaryText)
            }
            if draft.preset == .awsBedrock || draft.streamingProtocol == .bedrockConverseEventStream {
                LabeledContent("Endpoint") {
                    Text(verbatim: "https://bedrock-runtime.\(draft.normalizedAWSRegion).amazonaws.com")
                        .font(.caption).foregroundStyle(palette.secondaryText).rivetTechnicalLTR()
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    technicalTextField("Base URL (https://… or http://127.0.0.1:…)", text: $draft.baseURLString)
                        .keyboardType(.URL)
                    EndpointClassificationStatusView(classification: classification, palette: palette)
                }
            }
            Picker("Wire Format", selection: $draft.streamingProtocol) {
                ForEach(Self.selectableProtocols, id: \.0) { proto, label in Text(label).tag(proto) }
            }
            Picker("Auth Mode", selection: $draft.authMode) {
                ForEach(ProviderAuthMode.allCases) { mode in
                    Text(mode == .none ? "None (Keyless)" : mode.displayName).tag(mode)
                }
            }
            if draft.authMode == .customHeader {
                technicalTextField("Custom Header Name (e.g. api-key)", text: $draft.customAuthHeaderName)
            }
        }
    }

    // MARK: - Credentials

    @ViewBuilder
    private func credentialsSection(palette: RivetPalette) -> some View {
        Section {
            if draft.authMode == .awsSigV4 {
                awsSigV4Fields(palette: palette)
            } else {
                apiKeyFields(palette: palette)
            }
        } header: {
            Text(draft.authMode == .awsSigV4 ? "AWS SigV4 Credentials (Keychain)" : "API Key (Keychain)")
        } footer: {
            Text("Stored exclusively in the iOS Keychain and pinned to the configured host and port.")
        }
    }

    @ViewBuilder
    private func apiKeyFields(palette: RivetPalette) -> some View {
        if let maskedKeyPreview {
            LabeledContent("Stored Key") {
                Text(verbatim: maskedKeyPreview).font(.caption.monospaced())
                    .foregroundStyle(palette.statusVerified).rivetTechnicalLTR()
            }
        }
        ProviderSecretInputRow(placeholder: "Paste API key…", text: $secretDraft, isVisible: $isSecretVisible, palette: palette)

        let trimmed = secretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        HStack(spacing: 10) {
            Button("Save to Keychain") {
                Task {
                    await persistDraft()
                    await chat.saveProfileAPIKey(profile: draft, secret: trimmed)
                    secretDraft = ""
                    maskedKeyPreview = await chat.maskedKeyPreview(for: draft)
                    appState.showToast("Saved API key to Keychain", systemImage: "key.fill")
                }
            }
            .buttonStyle(.glassProminent).tint(palette.accent).controlSize(.small).disabled(trimmed.isEmpty)

            if maskedKeyPreview != nil {
                Button("Remove Key", role: .destructive) { pendingRemoveKey = RemoveKeyToken() }
                    .buttonStyle(.glass).controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func awsSigV4Fields(palette: RivetPalette) -> some View {
        awsRegionField(palette: palette)
        if hasStoredAWSCreds {
            LabeledContent("Keychain Status") {
                Text("AWS Credentials Stored").font(.caption.weight(.medium)).foregroundStyle(palette.statusVerified)
            }
        }
        technicalTextField("AWS Access Key ID", text: $awsAccessKeyID)
        ProviderSecretInputRow(placeholder: "AWS Secret Access Key", text: $awsSecretAccessKey, isVisible: $isAWSSecretVisible, palette: palette)
        SecureField("STS Session Token (Optional)", text: $awsSessionToken)
            .font(.subheadline).textInputAutocapitalization(.never).autocorrectionDisabled(true)

        let canSaveAWS = !awsAccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !awsSecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 10) {
            Button("Save AWS Credentials") {
                Task {
                    await persistDraft()
                    let token = awsSessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
                    let creds = AWSSigV4Credentials(
                        accessKeyID: awsAccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
                        secretAccessKey: awsSecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines),
                        sessionToken: token.isEmpty ? nil : token
                    )
                    await chat.saveProfileAWSSigV4(profile: draft, credentials: creds)
                    hasStoredAWSCreds = true; awsSecretAccessKey = ""; awsSessionToken = ""
                    appState.showToast("Saved AWS SigV4 credentials", systemImage: "key.fill")
                }
            }
            .buttonStyle(.glassProminent).tint(palette.accent).controlSize(.small).disabled(!canSaveAWS)

            if hasStoredAWSCreds {
                Button("Remove Key", role: .destructive) { pendingRemoveKey = RemoveKeyToken() }
                    .buttonStyle(.glass).controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func awsRegionField(palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            technicalTextField("AWS Region (e.g. us-east-1)", text: $draft.awsRegion)
            Menu("Regions") {
                ForEach(Self.awsRegionPresets, id: \.self) { region in Button(region) { draft.awsRegion = region } }
            }
            .font(.caption.weight(.medium)).tint(palette.accent)
        }
    }

    // MARK: - Provider Options & Extra Headers

    @ViewBuilder
    private func providerOptionsSection(palette: RivetPalette) -> some View {
        Section("Provider Options") {
            if draft.preset == .openAI {
                Toggle("Use Responses API", isOn: $draft.openAIUseResponsesAPI)
                technicalTextField("Organization ID (Optional)", text: optionalStringBinding(\.openAIOrganization))
                technicalTextField("Project ID (Optional)", text: optionalStringBinding(\.openAIProject))
            } else if draft.preset == .anthropic || draft.streamingProtocol == .anthropicMessagesSSE {
                Toggle("Prompt Caching", isOn: $draft.anthropicPromptCaching)
            } else if draft.preset == .azureOpenAI {
                technicalTextField("Azure API Version", text: $draft.azureAPIVersion)
                Toggle("Use Responses API", isOn: $draft.openAIUseResponsesAPI)
            } else if draft.preset == .awsBedrock && draft.authMode != .awsSigV4 {
                awsRegionField(palette: palette)
            }
            Toggle("Supports Tool Calling", isOn: $draft.supportsTools)
            Toggle("Supports Vision", isOn: $draft.supportsVision)
        }
    }

    // MARK: - Connection, Models & Actions

    @ViewBuilder
    private func connectionAndModelsSection(palette: RivetPalette) -> some View {
        let discoveredCount = chat.discoveredModelsByProfileID[profileID]?.count ?? 0

        Section("Connection & Model Discovery") {
            Button { Task { await runConnectionTest() } } label: {
                HStack(spacing: 8) {
                    if isTestingConnection { ProgressView().controlSize(.small) }
                    else { Image(systemName: "antenna.radiowaves.left.and.right") }
                    Text(isTestingConnection ? "Testing Connection…" : "Test Connection & Fetch Models")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).tint(palette.accent).disabled(isTestingConnection)

            if let testResult {
                ProviderConnectionResultBanner(result: testResult, palette: palette)
            }

            Button {
                isModelPickerPresented = true
                if discoveredCount == 0 { Task { await refreshModels(forceRefresh: false) } }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Active Model").font(.subheadline).foregroundStyle(palette.primaryText)
                        Text(verbatim: draft.selectedModelID.isEmpty ? draft.preset.defaultModelID : draft.selectedModelID)
                            .font(.caption).foregroundStyle(palette.secondaryText).rivetTechnicalLTR()
                    }
                    Spacer(minLength: 4)
                    if discoveredCount > 0 { ProviderStatusPill(text: "\(discoveredCount)", systemImage: nil, tint: palette.accent) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(palette.tertiaryText)
                }
            }

            technicalTextField("Custom Model ID", text: $draft.selectedModelID)
        }
    }

    @ViewBuilder
    private func profileActionsSection(palette: RivetPalette) -> some View {
        Section {
            if isActiveProfile {
                Label("Active Provider", systemImage: "checkmark.seal.fill").foregroundStyle(palette.statusVerified)
            } else {
                Button {
                    Task {
                        await persistDraft()
                        await chat.selectActiveProfile(id: profileID)
                        appState.showToast("Active provider: \(draft.displayName)")
                    }
                } label: {
                    Label("Set as Active Provider", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(palette.accent)
            }
            if !draft.isBuiltIn {
                Button(role: .destructive) { pendingDeleteProfile = DeleteProfileToken() } label: {
                    Label("Delete Custom Profile", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Helpers & Async Actions

    private func technicalTextField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .font(.subheadline).textInputAutocapitalization(.never).autocorrectionDisabled(true).rivetTechnicalLTR()
    }

    private func optionalStringBinding(_ keyPath: WritableKeyPath<ProviderProfile, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        )
    }

    private func loadInitialState() async {
        guard let stored = chat.profiles.first(where: { $0.id == profileID }) else { return }
        draft = stored; didLoadDraft = true; isExtraHeadersExpanded = !stored.extraHeaders.isEmpty
        maskedKeyPreview = await chat.maskedKeyPreview(for: stored)
        if stored.authMode == .awsSigV4 {
            let creds = await chat.loadProfileAWSSigV4(for: stored, networkOptOut: false)
            hasStoredAWSCreds = creds != nil
            if let creds { awsAccessKeyID = creds.accessKeyID }
        }
    }

    private func makeCredentialOverride() -> ProviderCredentialOverride {
        let typedSecret = secretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let access = awsAccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = awsSecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = awsSessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let awsOverride = (!access.isEmpty && !secret.isEmpty)
            ? AWSSigV4Credentials(accessKeyID: access, secretAccessKey: secret, sessionToken: token.isEmpty ? nil : token) : nil
        return ProviderCredentialOverride(
            apiKey: typedSecret.isEmpty ? nil : typedSecret, awsCredentials: awsOverride,
            authMode: draft.authMode, customAuthHeaderName: draft.customAuthHeaderName,
            baseURLString: draft.baseURLString, awsRegion: draft.awsRegion
        )
    }

    private func runConnectionTest() async {
        isTestingConnection = true
        defer { isTestingConnection = false }
        let override = makeCredentialOverride()
        let result = await chat.testProviderConnection(profile: draft, override: override, networkOptOut: networkOptOut)
        testResult = result
        guard result.isSuccess else { return }
        await persistDraft()
        if let key = override.apiKey, !key.isEmpty {
            await chat.saveProfileAPIKey(profile: draft, secret: key)
            secretDraft = ""; maskedKeyPreview = await chat.maskedKeyPreview(for: draft)
        }
        if let aws = override.awsCredentials {
            await chat.saveProfileAWSSigV4(profile: draft, credentials: aws)
            hasStoredAWSCreds = true; awsSecretAccessKey = ""; awsSessionToken = ""
        }
        if draft.selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = result.models.first {
            draft.selectedModelID = first.id; await persistDraft()
        }
        appState.showToast("Connected (\(result.latencyMs) ms)")
    }

    private func refreshModels(forceRefresh: Bool) async {
        isFetchingModels = true; modelFetchError = nil
        defer { isFetchingModels = false }
        do {
            _ = try await chat.fetchModels(for: draft, override: makeCredentialOverride(), forceRefresh: forceRefresh, networkOptOut: networkOptOut)
        } catch {
            modelFetchError = SecretRedactor.redact(error.localizedDescription).redacted
        }
    }

    private func persistDraft() async {
        guard didLoadDraft else { return }
        draft.extraHeaders = draft.extraHeaders.filter {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        await chat.saveProviderProfile(draft)
    }

    private func removeStoredCredentials() async {
        if draft.authMode == .awsSigV4 {
            await chat.deleteProfileAWSSigV4(profile: draft)
            hasStoredAWSCreds = false; awsAccessKeyID = ""; awsSecretAccessKey = ""; awsSessionToken = ""
        } else {
            await chat.deleteProfileAPIKey(profile: draft)
            maskedKeyPreview = nil
        }
        appState.showToast("Removed Keychain credentials", systemImage: "trash")
    }
}
