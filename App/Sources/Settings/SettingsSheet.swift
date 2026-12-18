import Foundation
import RivetAgent
import RivetChat
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Application settings covering live Appearance, AI Assistant toggle, Project Network Opt-Out,
/// Default Environment Retention, Providers & Keychain link, opt-in Local MCP Bridge status,
/// and the honest 6-milestone Physical Device Verification Matrix from `START-HERE.md`.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var didCopyMCPEndpoint = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var store: WorkspaceStore { appState.workspaceStore }
    private var activity: ActivityViewModel { appState.activityViewModel }

    private var configuredKeyCount: Int {
        appState.chatViewModel.apiKeyStatusByProvider.values.filter { $0 }.count
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    appearanceSection(palette: palette)
                    aiAssistantSection(palette: palette)
                    workspacePrivacyAndRetentionSection(palette: palette)
                    localMCPBridgeSection(palette: palette)
                    physicalDeviceMatrixSection(palette: palette)
                }
                .padding()
            }
            .background { palette.canvas.ignoresSafeArea() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func appearanceSection(palette: RivetPalette) -> some View {
        @Bindable var state = appState

        InspectorSectionCard(
            title: "Appearance",
            subtitle: "Applies live across transcript, editor, terminal, diffs, and inspectors"
        ) {
            Picker("Appearance", selection: $state.appearanceMode) {
                ForEach(RivetAppearanceMode.allCases, id: \.self) { mode in
                    Label {
                        Text(mode.localizedTitle)
                    } icon: {
                        Image(systemName: mode.systemImage)
                    }
                    .tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text("Colors and syntax highlighting recompute immediately without restarting open sessions or jobs.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
    }

    @ViewBuilder
    private func aiAssistantSection(palette: RivetPalette) -> some View {
        @Bindable var state = appState

        InspectorSectionCard(
            title: "AI Assistant & Providers",
            subtitle: "Manual inspection, diffing, hex, editor, terminal, and exports always work with AI off"
        ) {
            Toggle("AI Assistant Enabled", isOn: $state.aiEnabled)
                .font(.footnote.weight(.medium))
                .tint(palette.graphiteAccent)

            Divider().overlay { palette.hairline }

            Button {
                dismiss()
                Task { @MainActor in
                    appState.presentedSheet = .providerSetup
                }
            } label: {
                HStack(spacing: 8) {
                    Label("Providers & Keychain Setup", systemImage: "key.viewfinder")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    Text("\(configuredKeyCount) Key(s)")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.tertiaryText)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Text("API keys remain strictly in host Keychain and are never written to project folders, guest images, or exported reports.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
    }

    @ViewBuilder
    private func workspacePrivacyAndRetentionSection(palette: RivetPalette) -> some View {
        let activeProject = store.activeProject

        InspectorSectionCard(
            title: "Project Privacy & Default Retention",
            subtitle: activeProject.map { "Project: \($0.name)" } ?? "No active project"
        ) {
            Toggle("Project Network Opt-Out", isOn: projectNetworkOptOutBinding)
                .font(.footnote.weight(.medium))
                .tint(palette.graphiteAccent)
                .disabled(activeProject == nil)

            Text("When enabled, Rivet blocks cloud provider calls, Linux image downloads, and remote runners for this project.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)

            Divider().overlay { palette.hairline }

            HStack {
                Text("Default Environment Retention")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 8)
                Picker("Default Retention", selection: defaultRetentionBinding) {
                    Text("Auto-delete OS").tag("autoDeleteAfterVerifiedExport")
                    Text("Save Recipe").tag("saveRecipe")
                    Text("Keep Offline").tag("keepOffline")
                }
                .pickerStyle(.menu)
                .disabled(activeProject == nil)
            }

            Text("Default is Auto-delete OS after verified export. Originals, checkpoints, and saved reports are never removed by environment cleanup.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
    }

    @ViewBuilder
    private func localMCPBridgeSection(palette: RivetPalette) -> some View {
        let toolCount = TypedToolRegistry.default.tools.count
        let liveEndpoint = activity.mcpListenPort.map { "http://127.0.0.1:\($0)/mcp" }

        InspectorSectionCard(
            title: "Opt-In Local MCP Bridge",
            subtitle: "MCP \(MCPPolicyBridge.protocolVersion) · Loopback-only transport"
        ) {
            InspectorBadgePill(
                text: "\(activity.mcpConnectionCount) / \(MCPPolicyBridge.maxConcurrentConnections)",
                tint: activity.mcpBridgeEnabled ? palette.statusVerified : palette.secondaryText,
                systemImage: "network"
            )
        } content: {
            Toggle("Enable Local Loopback MCP Bridge", isOn: mcpEnabledBinding)
                .font(.footnote.weight(.medium))
                .tint(palette.graphiteAccent)

            if activity.mcpBridgeEnabled {
                Divider().overlay { palette.hairline }

                InspectorKeyValueRow(
                    label: "Loopback Endpoint",
                    value: liveEndpoint ?? "Starting loopback listener…",
                    isTechnicalLTR: true
                )

                if let liveEndpoint {
                    Button {
                        InspectorFormatting.copyToPasteboard(liveEndpoint)
                        didCopyMCPEndpoint = true
                    } label: {
                        Label(
                            didCopyMCPEndpoint ? "Copied Endpoint" : "Copy MCP Endpoint",
                            systemImage: didCopyMCPEndpoint ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                InspectorKeyValueRow(
                    label: "Registered Surface",
                    value: "\(toolCount) tools · 6 live JSON resources"
                )
            }

            InspectorKeyValueRow(label: "Allowed Hosts", value: "localhost · 127.0.0.1 · [::1]", isTechnicalLTR: true)
            InspectorKeyValueRow(
                label: "Active Connections",
                value: "\(activity.mcpConnectionCount) / \(MCPPolicyBridge.maxConcurrentConnections)",
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(label: "Policy Inheritance", value: "Enforces workspace mode, budgets & taint guard")

            Text("Loopback-only disclosure: binds strictly to 127.0.0.1 with Host/Origin validation, never listens on LAN/WAN interfaces, and inherits active workspace mode, budgets, host approval gates, and untrusted-input taint guards.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
    }

    @ViewBuilder
    private func physicalDeviceMatrixSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Physical Device Verification Matrix",
            subtitle: "All 6 milestones from START-HERE.md — honest CI vs. hardware status"
        ) {
            ForEach(Self.milestoneMatrix) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(item.summary)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)

                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            InspectorBadgePill(
                                text: item.ciStatus,
                                tint: palette.statusVerified,
                                systemImage: "checkmark.circle"
                            )
                            InspectorBadgePill(
                                text: "Physical iPhone 27: Pending",
                                tint: palette.statusWarning,
                                systemImage: "iphone"
                            )
                            InspectorBadgePill(
                                text: "Physical iPad 27: Pending",
                                tint: palette.statusWarning,
                                systemImage: "ipad"
                            )
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                .padding(.vertical, 2)

                if item.id != Self.milestoneMatrix.last?.id {
                    Divider().overlay { palette.hairline }
                }
            }

            Text("CI validates deterministic parsers, comparison, FTS5 search, binary patch safety, cleanup state machines, and policy guards. Physical device performance, no-JIT Linux execution, and on-device compiler launch remain Pending until measured on real iPhone 27 and iPad 27 hardware.")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
        }
    }

    private var projectNetworkOptOutBinding: Binding<Bool> {
        Binding(
            get: { store.activeProject?.networkOptOut ?? false },
            set: { newValue in
                let retention = store.activeProject?.defaultRetention ?? "autoDeleteAfterVerifiedExport"
                store.updateProjectSettings(networkOptOut: newValue, defaultRetention: retention)
                appState.inspectorViewModel.boundProjectNetworkOptOut = newValue
                Task { await appState.inspectorViewModel.evaluateEnvironmentPlan() }
            }
        )
    }

    private var defaultRetentionBinding: Binding<String> {
        Binding(
            get: { store.activeProject?.defaultRetention ?? "autoDeleteAfterVerifiedExport" },
            set: { newValue in
                let optOut = store.activeProject?.networkOptOut ?? false
                store.updateProjectSettings(networkOptOut: optOut, defaultRetention: newValue)
                switch newValue {
                case "saveRecipe":
                    appState.inspectorViewModel.selectedRetention = .saveRecipe
                case "keepOffline":
                    appState.inspectorViewModel.selectedRetention = .keepOffline
                default:
                    appState.inspectorViewModel.selectedRetention = .autoDeleteOS
                }
                Task { await appState.inspectorViewModel.evaluateEnvironmentPlan() }
            }
        )
    }

    private var mcpEnabledBinding: Binding<Bool> {
        Binding(
            get: { activity.mcpBridgeEnabled },
            set: { newValue in
                Task { await activity.setMCPBridgeEnabled(newValue) }
            }
        )
    }

    private struct MilestoneStatusRow: Identifiable, Hashable, Sendable {
        let id: Int
        let title: String
        let summary: String
        let ciStatus: String
    }

    private static let milestoneMatrix: [MilestoneStatusRow] = [
        MilestoneStatusRow(
            id: 1,
            title: "1 · Evidence",
            summary: "Fixture import, FTS5 dump, evidence coordinates, build comparison, offline report export.",
            ciStatus: "CI Automated"
        ),
        MilestoneStatusRow(
            id: 2,
            title: "2 · Agent",
            summary: "Interrupt & resume durable tasks without duplicates, prompt-injection rejection, checkpoint restore.",
            ciStatus: "CI Automated"
        ),
        MilestoneStatusRow(
            id: 3,
            title: "3 · Build",
            summary: "Authorized SDK staging, compiler diagnostics, 6-stage preflight; on-device launch tracked separately.",
            ciStatus: "CI Automated (Preflight)"
        ),
        MilestoneStatusRow(
            id: 4,
            title: "4 · Library & Editing",
            summary: "RivetMath dylib fixture, fixed-size label patch, stale rejection, byte-identical hash restore.",
            ciStatus: "CI Automated"
        ),
        MilestoneStatusRow(
            id: 5,
            title: "5 · Linux",
            summary: "Pinned ARM64 catalog, storage budgeting, lease retention, 6-step crash-recoverable cleanup.",
            ciStatus: "CI Automated (State Machine)"
        ),
        MilestoneStatusRow(
            id: 6,
            title: "6 · Scale",
            summary: "Bounded streaming archive reads, firmware manifest diffing, reproducible manifest re-opening.",
            ciStatus: "CI Automated"
        )
    ]
}
