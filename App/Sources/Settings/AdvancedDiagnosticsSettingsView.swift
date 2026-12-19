import Foundation
import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Standard iOS Settings rounded-square colorful SF Symbol badge.
struct SettingsIconBadge: View {
    let systemImage: String
    let color: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.white)
            .frame(width: 28, height: 28)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color.gradient)
            }
            .accessibilityHidden(true)
    }
}

/// Native Settings push destination managing Apple On-Device availability and host Keychain API keys
/// without presenting a nested `NavigationStack` or double sheet.
struct SettingsProvidersView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var keyDraftByProvider: [ProviderID: String] = [:]

    private var remoteProviders: [ProviderID] {
        ProviderID.allCases.filter { $0 != .appleOnDevice }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let chat = appState.chatViewModel

        Form {
            Section("Apple On-Device") {
                switch chat.localModelStatus {
                case .available(let description):
                    Label(description, systemImage: "checkmark.seal.fill")
                        .font(.body)
                        .foregroundStyle(palette.statusVerified)
                case .unavailable(let reason, _):
                    VStack(alignment: .leading, spacing: 4) {
                        Label("On-Device Model Unavailable", systemImage: "info.circle")
                            .font(.body.weight(.medium))
                            .foregroundStyle(palette.statusWarning)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        Text("Offline analysis, build comparison, FTS5 search, checkpoints, and report export remain 100% available.")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                }

                Button {
                    chat.refreshLocalModelStatus()
                    appState.showToast("Refreshed on-device model status")
                } label: {
                    Label("Refresh Local Availability", systemImage: "arrow.clockwise")
                }
            }

            Section {
                ForEach(remoteProviders, id: \.self) { provider in
                    remoteProviderRow(provider: provider, chat: chat, palette: palette)
                }
            } header: {
                Text("Optional Remote Providers")
            } footer: {
                Text("API keys are stored exclusively in the iOS Keychain and pinned to their configured host. They are never saved to UserDefaults, exported workspaces, or guest environments.")
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("Providers & API Keys")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            chat.refreshLocalModelStatus()
            chat.refreshAPIKeyStatuses()
        }
    }

    @ViewBuilder
    private func remoteProviderRow(
        provider: ProviderID,
        chat: ChatViewModel,
        palette: RivetPalette
    ) -> some View {
        let hasKey = chat.apiKeyStatusByProvider[provider] == true
        let deployment = ProviderCatalog.referenceDeployments.first(where: { $0.provider == provider })
        let draftBinding = Binding<String>(
            get: { keyDraftByProvider[provider] ?? "" },
            set: { keyDraftByProvider[provider] = $0 }
        )
        let trimmedDraft = (keyDraftByProvider[provider] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(ChatProviderDisplay.fullName(for: provider))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Text(hasKey ? "Keychain Stored" : "Not Configured")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(hasKey ? palette.statusVerified : palette.tertiaryText)
            }

            if let deployment {
                Text(verbatim: deployment.exactModel)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
            }

            SecureField("Paste API key for \(ChatProviderDisplay.shortName(for: provider))…", text: draftBinding)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            HStack(spacing: 8) {
                Button("Save to Keychain") {
                    chat.saveAPIKey(trimmedDraft, for: provider)
                    keyDraftByProvider[provider] = ""
                    appState.showToast("Saved \(ChatProviderDisplay.shortName(for: provider)) key")
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .controlSize(.small)
                .disabled(trimmedDraft.isEmpty)

                if hasKey {
                    Button("Remove Key", role: .destructive) {
                        chat.removeAPIKey(for: provider)
                        appState.showToast("Removed \(ChatProviderDisplay.shortName(for: provider)) key")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Advanced Developer & MCP push destination housing the opt-in Local Loopback MCP Bridge
/// and calm Diagnostics / Hardware Verification status rows.
struct AdvancedDiagnosticsSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var didCopyMCPEndpoint = false

    private var activity: ActivityViewModel { appState.activityViewModel }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let toolCount = TypedToolRegistry.default.tools.count
        let liveEndpoint = activity.mcpListenPort.map { "http://127.0.0.1:\($0)/mcp" }

        Form {
            Section {
                Toggle("Local Loopback MCP Bridge", isOn: mcpEnabledBinding)
                    .tint(palette.accent)

                if activity.mcpBridgeEnabled {
                    InspectorKeyValueRow(
                        label: "Loopback Endpoint",
                        value: liveEndpoint ?? "Starting loopback listener…",
                        isTechnicalLTR: true
                    )

                    if let liveEndpoint {
                        Button {
                            InspectorFormatting.copyToPasteboard(liveEndpoint)
                            didCopyMCPEndpoint = true
                            appState.showToast("Copied MCP endpoint")
                        } label: {
                            Label(
                                didCopyMCPEndpoint ? "Copied Endpoint" : "Copy MCP Endpoint",
                                systemImage: didCopyMCPEndpoint ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }

                    InspectorKeyValueRow(
                        label: "Registered Surface",
                        value: "\(toolCount) tools · 6 live resources"
                    )
                }

                InspectorKeyValueRow(label: "Protocol", value: "MCP \(MCPPolicyBridge.protocolVersion)", isTechnicalLTR: true)
                InspectorKeyValueRow(label: "Allowed Hosts", value: "localhost · 127.0.0.1 · [::1]", isTechnicalLTR: true)
                InspectorKeyValueRow(
                    label: "Active Connections",
                    value: "\(activity.mcpConnectionCount) / \(MCPPolicyBridge.maxConcurrentConnections)",
                    isTechnicalLTR: true
                )
            } header: {
                Text("Local MCP Bridge")
            } footer: {
                Text("Binds strictly to 127.0.0.1 with Host/Origin validation, never listens on LAN/WAN interfaces, and inherits active workspace mode, budgets, approval gates, and taint guards.")
            }

            Section {
                ForEach(Self.diagnosticRows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(row.title)
                                .font(.body.weight(.medium))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 4)
                            InspectorBadgePill(
                                text: row.ciStatus,
                                tint: palette.statusVerified,
                                systemImage: "checkmark.circle"
                            )
                        }
                        Text(row.summary)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                        Text("Hardware benchmark: Pending physical iPhone 27 & iPad 27 measurement")
                            .font(.caption2)
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("Diagnostics & Verification Status")
            } footer: {
                Text("Automated CI validates deterministic parsers, comparison, FTS5 search, binary patch safety, cleanup state machines, and policy guards. Physical device performance, no-JIT Linux execution, and on-device compiler launch remain pending until measured on real hardware.")
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("Developer & MCP")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mcpEnabledBinding: Binding<Bool> {
        Binding(
            get: { activity.mcpBridgeEnabled },
            set: { newValue in
                Task { await activity.setMCPBridgeEnabled(newValue) }
            }
        )
    }

    private struct DiagnosticStatusRow: Identifiable, Hashable, Sendable {
        let id: Int
        let title: String
        let summary: String
        let ciStatus: String
    }

    private static let diagnosticRows: [DiagnosticStatusRow] = [
        DiagnosticStatusRow(
            id: 1,
            title: "Evidence & Reports",
            summary: "Fixture import, FTS5 search, evidence coordinates, build comparison, offline report export.",
            ciStatus: "CI Verified"
        ),
        DiagnosticStatusRow(
            id: 2,
            title: "Agent & Checkpoints",
            summary: "Interrupt & resume durable tasks, prompt-injection rejection, byte-identical checkpoint restore.",
            ciStatus: "CI Verified"
        ),
        DiagnosticStatusRow(
            id: 3,
            title: "Build & SDK Preflight",
            summary: "Authorized SDK staging, compiler diagnostics, 6-stage preflight; on-device launch tracked separately.",
            ciStatus: "Preflight Verified"
        ),
        DiagnosticStatusRow(
            id: 4,
            title: "Binary Patching",
            summary: "RivetMath dylib fixture, fixed-size label patch, stale rejection, byte-identical hash restore.",
            ciStatus: "CI Verified"
        ),
        DiagnosticStatusRow(
            id: 5,
            title: "Linux Environments",
            summary: "Pinned ARM64 catalog, storage budgeting, lease retention, 6-step crash-recoverable cleanup.",
            ciStatus: "State Machine"
        ),
        DiagnosticStatusRow(
            id: 6,
            title: "Scale & Streaming",
            summary: "Bounded streaming archive reads, firmware manifest diffing, reproducible manifest reopening.",
            ciStatus: "CI Verified"
        )
    ]
}
