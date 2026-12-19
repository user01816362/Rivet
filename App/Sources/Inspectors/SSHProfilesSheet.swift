import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Native `Form` sheet managing Keychain-backed Ed25519 SSH keys, TOFU host-key pinning,
/// connection testing, and Mac/Linux SSH host profiles.
struct SSHProfilesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let runtime: TerminalRuntimeController
    var onOpenSSHTab: ((UUID) -> Void)? = nil

    @State private var didCopyPublicKey: Bool = false
    @State private var isAddingProfile: Bool = false
    @State private var editingProfile: SSHConnectionProfile? = nil
    @State private var testingProfileID: UUID? = nil
    @State private var testResultsByID: [UUID: SSHConnectionTestResult] = [:]
    @State private var profilePendingHostKeyReset: SSHConnectionProfile? = nil
    @State private var isConfirmingKeyRotation: Bool = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            Form {
                if runtime.isNetworkOptOut {
                    Section {
                        Label(
                            "Network opt-out is enabled for this project. Disable it in project settings to open or test remote SSH connections.",
                            systemImage: "wifi.slash"
                        )
                        .font(.footnote)
                        .foregroundStyle(palette.statusWarning)
                    }
                }

                ed25519KeySection(palette: palette)
                savedHostsSection(palette: palette)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("SSH Hosts & Keys")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { isAddingProfile = true } label: { Label("Add Host", systemImage: "plus") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
            .sheet(isPresented: $isAddingProfile) { SSHProfileEditorSheet(runtime: runtime, existingProfile: nil) }
            .sheet(item: $editingProfile) { SSHProfileEditorSheet(runtime: runtime, existingProfile: $0) }
            .confirmationDialog("Reset Trusted Host Key?", item: $profilePendingHostKeyReset) { profile in
                Button("Reset Fingerprint for \(profile.name)", role: .destructive) {
                    Task { await runtime.resetTrustedHostKey(profileID: profile.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { profile in
                Text("Only reset the pinned SHA-256 host key if you verified out-of-band that '\(profile.host)' rotated its SSH host key.")
            }
            .confirmationDialog("Rotate Ed25519 SSH Keypair?", isPresented: $isConfirmingKeyRotation, titleVisibility: .visible) {
                Button("Generate New Keypair", role: .destructive) {
                    Task { await runtime.generateOrLoadSSHKey(regenerate: true) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Replacing the Keychain Ed25519 private key requires updating ~/.ssh/authorized_keys on remote hosts.")
            }
            .task { await runtime.refreshSSHProfiles() }
        }
    }

    // MARK: - Ed25519 Keypair Section

    @ViewBuilder
    private func ed25519KeySection(palette: RivetPalette) -> some View {
        Section {
            if let keyInfo = runtime.sshKeyInfo {
                InspectorKeyValueRow(label: "Algorithm", value: keyInfo.algorithm, isTechnicalLTR: true)
                InspectorKeyValueRow(label: "Fingerprint", value: keyInfo.fingerprintSHA256, isTechnicalLTR: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("OpenSSH Public Key (add to ~/.ssh/authorized_keys)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(verbatim: keyInfo.openSSHPublicKey)
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.primaryText)
                        .textSelection(.enabled)
                        .rivetTechnicalLTR()
                }
                .padding(.vertical, 2)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        copyPublicKeyButton(keyInfo: keyInfo, palette: palette)
                        rotateKeyButton
                    }
                    VStack(spacing: 8) {
                        copyPublicKeyButton(keyInfo: keyInfo, palette: palette)
                        rotateKeyButton
                    }
                }
            } else {
                Text("No Ed25519 SSH keypair exists in Keychain yet. Generate one to authenticate passwordless with Mac build hosts and Linux servers.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)

                Button {
                    Task { await runtime.generateOrLoadSSHKey(regenerate: false) }
                } label: {
                    Label("Generate Ed25519 Keypair", systemImage: "key.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
            }
        } header: { Text("In-App Ed25519 SSH Keypair") } footer: {
            Text("The 32-byte Ed25519 private key lives exclusively in the iOS Keychain and is never written to workspace JSON or sent to AI providers.")
        }
    }

    private func copyPublicKeyButton(keyInfo: SSHKeyPairInfo, palette: RivetPalette) -> some View {
        Button {
            InspectorFormatting.copyToPasteboard(keyInfo.openSSHPublicKey)
            didCopyPublicKey = true
            Task { try? await Task.sleep(for: .seconds(2)); didCopyPublicKey = false }
        } label: {
            Label(didCopyPublicKey ? "Copied Public Key" : "Copy Public Key", systemImage: didCopyPublicKey ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
    }

    private var rotateKeyButton: some View {
        Button(role: .destructive) { isConfirmingKeyRotation = true } label: {
            Label("Rotate Key", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
    }

    // MARK: - Saved SSH Hosts

    @ViewBuilder
    private func savedHostsSection(palette: RivetPalette) -> some View {
        Section {
            if runtime.sshProfiles.isEmpty {
                ContentUnavailableView {
                    Label("No SSH Hosts Configured", systemImage: "server.rack")
                } description: {
                    Text("Add a Mac build host for xcodebuild/swift or a Linux RE server for bash, lldb, and radare2.")
                } actions: {
                    Button {
                        isAddingProfile = true
                    } label: {
                        Label("Add SSH Host", systemImage: "plus")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                }
            } else {
                ForEach(runtime.sshProfiles) { profile in
                    hostRow(profile, palette: palette)
                }
                .onDelete { offsets in
                    let targets = offsets.map { runtime.sshProfiles[$0].id }
                    Task {
                        for id in targets { await runtime.deleteSSHProfile(id: id) }
                    }
                }
            }
        } header: {
            Text("Saved SSH Hosts (\(runtime.sshProfiles.count))")
        } footer: {
            Text("Rivet enforces Trust-On-First-Use (TOFU) SHA-256 host-key pinning on every SSH connection.")
        }
    }

    @ViewBuilder
    private func hostRow(_ profile: SSHConnectionProfile, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(profile.name, systemImage: profile.hostRole.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                InspectorBadgePill(text: profile.hostRole.displayName, tint: palette.accent)
            }

            InspectorKeyValueRow(label: "Endpoint", value: profile.endpointDisplay, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Auth", value: profile.authMethod.displayName)
            InspectorKeyValueRow(
                label: "TOFU Host Key",
                value: profile.trustedHostKeyFingerprint ?? "Pending first connection",
                isTechnicalLTR: profile.trustedHostKeyFingerprint != nil
            )

            if let result = testResultsByID[profile.id] {
                testResultBanner(result, palette: palette)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    hostActions(profile, palette: palette)
                }
                VStack(alignment: .leading, spacing: 6) {
                    hostActions(profile, palette: palette)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func hostActions(_ profile: SSHConnectionProfile, palette: RivetPalette) -> some View {
        Button {
            Task {
                if let tabID = await runtime.openSSHSession(profile: profile) {
                    onOpenSSHTab?(tabID)
                    dismiss()
                }
            }
        } label: { Label("Open SSH Terminal", systemImage: "terminal.fill") }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .controlSize(.small)
        .disabled(runtime.isNetworkOptOut)

        Button {
            Task {
                testingProfileID = profile.id
                testResultsByID[profile.id] = await runtime.testSSHConnection(profile: profile)
                testingProfileID = nil
            }
        } label: {
            if testingProfileID == profile.id { ProgressView().controlSize(.small) }
            else { Label("Test", systemImage: "bolt.horizontal") }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(runtime.isNetworkOptOut || testingProfileID == profile.id)

        Button { editingProfile = profile } label: { Label("Edit", systemImage: "pencil") }
            .buttonStyle(.glass)
            .controlSize(.small)

        if profile.trustedHostKeyFingerprint != nil {
            Button(role: .destructive) { profilePendingHostKeyReset = profile } label: { Label("Reset Key", systemImage: "key.slash") }
                .buttonStyle(.glass)
                .controlSize(.small)
        }
    }

    @ViewBuilder
    private func testResultBanner(_ result: SSHConnectionTestResult, palette: RivetPalette) -> some View {
        let tint = result.succeeded ? palette.statusVerified : palette.statusError
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.message)
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)
                if let ms = result.latencyMilliseconds {
                    Text("Latency: \(ms) ms\(result.isFirstConnection ? " · Pinned TOFU host key" : "")")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.10))
        }
    }
}

// MARK: - Add / Edit SSH Profile Sheet

private struct SSHProfileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let runtime: TerminalRuntimeController
    let existingProfile: SSHConnectionProfile?

    @State private var draftProfileID: UUID = UUID()
    @State private var name: String = ""
    @State private var host: String = ""
    @State private var portText: String = "22"
    @State private var username: String = ""
    @State private var initialDirectory: String = ""
    @State private var hostRole: SSHHostRole = .linuxREHost
    @State private var authMethod: SSHAuthMethod = .ed25519Key
    @State private var passwordInput: String = ""
    @State private var validationError: String? = nil
    @State private var testResult: SSHConnectionTestResult? = nil
    @State private var isTesting: Bool = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Display Name (e.g. Mac Studio)", text: $name)
                    TextField("Hostname or IP", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                        .rivetTechnicalLTR()
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()
                    TextField("Initial Directory (optional)", text: $initialDirectory)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()
                }

                Section("Host Role & Authentication") {
                    Picker("Host Role", selection: $hostRole) {
                        ForEach(SSHHostRole.allCases, id: \.self) { role in
                            Label(role.displayName, systemImage: role.symbolName).tag(role)
                        }
                    }

                    Picker("Authentication", selection: $authMethod) {
                        ForEach(SSHAuthMethod.allCases, id: \.self) { method in
                            Text(method.displayName).tag(method)
                        }
                    }

                    if authMethod == .password {
                        let hasStored = existingProfile.map { runtime.hasSSHPassword(profileID: $0.id) } ?? false
                        SecureField(hasStored ? "Update Keychain Password (saved)" : "SSH Password (stored in Keychain)", text: $passwordInput)
                    } else if runtime.sshKeyInfo == nil {
                        Button {
                            Task { await runtime.generateOrLoadSSHKey() }
                        } label: {
                            Label("Generate Ed25519 Keypair Now", systemImage: "key.fill")
                        }
                    }
                }

                if let validationError {
                    Section {
                        Label(validationError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(palette.statusError)
                    }
                }

                if let testResult {
                    Section("Connection Test") {
                        Label(
                            testResult.message,
                            systemImage: testResult.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testResult.succeeded ? palette.statusVerified : palette.statusError)
                    }
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Label("Test Connection", systemImage: "bolt.horizontal")
                            Spacer()
                            if isTesting { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(runtime.isNetworkOptOut || isTesting)
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle(existingProfile == nil ? "Add SSH Host" : "Edit SSH Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Save") { Task { await save() } }.fontWeight(.semibold) }
            }
            .onAppear {
                guard let existing = existingProfile else { return }
                name = existing.name; host = existing.host; portText = String(existing.port)
                username = existing.username; initialDirectory = existing.initialDirectory ?? ""
                hostRole = existing.hostRole; authMethod = existing.authMethod
            }
        }
    }

    private func buildDraftProfile() throws -> SSHConnectionProfile {
        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(port) else {
            throw SSHError.invalidProfile(reason: "Port must be an integer between 1 and 65535.")
        }
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDir = initialDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = SSHConnectionProfile(
            id: existingProfile?.id ?? draftProfileID,
            name: resolvedName.isEmpty ? resolvedHost : resolvedName,
            host: resolvedHost,
            port: port,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            authMethod: authMethod,
            hostRole: hostRole,
            trustedHostKeyFingerprint: existingProfile?.trustedHostKeyFingerprint,
            initialDirectory: trimmedDir.isEmpty ? nil : trimmedDir,
            lastConnectedAt: existingProfile?.lastConnectedAt
        )
        try profile.validate()
        return profile
    }

    private func save() async {
        do {
            let profile = try buildDraftProfile()
            try await runtime.saveSSHProfile(profile, password: passwordInput.isEmpty ? nil : passwordInput)
            dismiss()
        } catch { validationError = error.localizedDescription }
    }

    private func runTest() async {
        validationError = nil
        do {
            let profile = try buildDraftProfile()
            if !passwordInput.isEmpty { try await runtime.saveSSHPassword(profileID: profile.id, password: passwordInput) }
            isTesting = true
            testResult = await runtime.testSSHConnection(profile: profile)
            isTesting = false
        } catch { validationError = error.localizedDescription }
    }
}
