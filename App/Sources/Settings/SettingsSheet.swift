import Foundation
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Pure Apple-native grouped Settings form covering Appearance, AI & Providers,
/// Workspace & Privacy, and Advanced Developer & MCP controls.
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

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
        @Bindable var state = appState
        let activeProject = store.activeProject

        NavigationStack {
            Form {
                Section {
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
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Applies live across chat, editor, terminal, diffs, and inspectors without restarting sessions.")
                }

                Section {
                    Toggle(isOn: $state.aiEnabled) {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "sparkles", color: palette.accent)
                            Text("AI Assistant")
                                .font(.body)
                        }
                    }
                    .tint(palette.accent)

                    NavigationLink {
                        SettingsProvidersView(appState: appState)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "key.fill", color: .orange)
                            Text("Providers & API Keys")
                                .font(.body)
                            Spacer(minLength: 4)
                            Text("\(configuredKeyCount) Key(s)")
                                .font(.subheadline)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                } header: {
                    Text("AI & Providers")
                } footer: {
                    Text("Manual inspection, build comparison, hex, editor, terminal, and exports always work with AI off. API keys stay strictly in host Keychain.")
                }

                Section {
                    Toggle(isOn: projectNetworkOptOutBinding) {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "wifi.slash", color: .indigo)
                            Text("Project Network Opt-Out")
                                .font(.body)
                        }
                    }
                    .tint(palette.accent)
                    .disabled(activeProject == nil)

                    Picker(selection: defaultRetentionBinding) {
                        Text("Auto-delete OS").tag("autoDeleteAfterVerifiedExport")
                        Text("Save Recipe").tag("saveRecipe")
                        Text("Keep Offline").tag("keepOffline")
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "internaldrive.fill", color: .teal)
                            Text("Default Retention")
                                .font(.body)
                        }
                    }
                    .disabled(activeProject == nil)

                    Button {
                        appState.replayOnboarding()
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "hand.wave.fill", color: .blue)
                            Text("Replay Welcome Guide")
                                .font(.body)
                                .foregroundStyle(palette.primaryText)
                        }
                    }
                } header: {
                    Text("Workspace & Privacy")
                } footer: {
                    if let activeProject {
                        Text("Applies to \(activeProject.name). Originals, checkpoints, and saved reports are never removed by environment cleanup.")
                    } else {
                        Text("Select or create a project to configure per-project network opt-out and default environment retention.")
                    }
                }

                Section("Advanced") {
                    NavigationLink {
                        AdvancedDiagnosticsSettingsView(appState: appState)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "wrench.and.screwdriver.fill", color: .gray)
                            Text("Developer & MCP")
                                .font(.body)
                            Spacer(minLength: 4)
                            if activity.mcpBridgeEnabled {
                                Text("MCP On")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.statusVerified)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                appState.chatViewModel.refreshAPIKeyStatuses()
            }
        }
    }

    // MARK: - Bindings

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
}
