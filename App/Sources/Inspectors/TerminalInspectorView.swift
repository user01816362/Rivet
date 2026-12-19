import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Real `SwiftTerm` VT100 multi-session terminal inspector supporting both Rivet's offline
/// Native iOS RE CLI and interactive `NIOSSH` PTY sessions to Mac build hosts & Linux servers.
struct TerminalInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState

    @State private var isSSHProfilesPresented: Bool = false
    @State private var isShortcutsPresented: Bool = false
    @State private var tabPendingClose: LiveTerminalTab? = nil

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var runtime: TerminalRuntimeController { appState.terminalRuntime }
    private var activeTab: LiveTerminalTab? { runtime.activeTab }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            if let errorBanner = activeErrorBanner {
                errorStrip(message: errorBanner, palette: palette)
            }

            if let tab = activeTab {
                RivetTerminalSurfaceView(
                    tabID: tab.id,
                    controller: runtime,
                    shortcuts: runtime.shortcuts,
                    colorScheme: colorScheme
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .bottom)
                .rivetTechnicalLTR()
            } else {
                emptyBackendPicker(palette: palette)
            }
        }
        .background { palette.codeSurface.ignoresSafeArea() }
        .navigationTitle(activeTab?.title ?? "Terminal")
        .navigationSubtitle(activeTab?.statusText ?? "Choose Execution Backend")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            titleMenuContent
        }
        .toolbar {
            if let tab = activeTab {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        runtime.sendSignal(.sigint, tabID: tab.id)
                    } label: {
                        Label("Interrupt (^C)", systemImage: "stop.circle")
                    }
                }
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isSSHProfilesPresented = true
                } label: {
                    Label("SSH Hosts", systemImage: "server.rack")
                }
            }

            ToolbarOverflowMenu {
                Button("New Native iOS RE CLI", systemImage: "apple.terminal") {
                    Task { await runtime.openNativeRECLISession() }
                }
                Button("SSH Hosts", systemImage: "server.rack") {
                    isSSHProfilesPresented = true
                }
                Button("CLI Shortcuts", systemImage: "command.square") {
                    isShortcutsPresented = true
                }
                if let tab = activeTab {
                    Button("Clear Screen", systemImage: "eraser") {
                        runtime.sendSignal(.clearScreen, tabID: tab.id)
                    }
                    Button("Close Session", systemImage: "xmark.circle", role: .destructive) {
                        tabPendingClose = tab
                    }
                }
            }
        }
        .sheet(isPresented: $isSSHProfilesPresented) {
            SSHProfilesSheet(runtime: runtime) { tabID in
                runtime.selectTab(id: tabID)
            }
        }
        .sheet(isPresented: $isShortcutsPresented) {
            ManageTerminalShortcutsSheet(runtime: runtime)
        }
        .confirmationDialog(
            "Close Terminal Session?",
            item: $tabPendingClose
        ) { tab in
            Button("Close \(tab.title)", role: .destructive) {
                Task { await runtime.closeTab(id: tab.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { tab in
            Text("Terminates the active '\(tab.title)' session and closes its transport.")
        }
        .task {
            await runtime.refreshSSHProfiles()
            await runtime.refreshShortcuts()
        }
    }

    // MARK: - Title Menu (Explicit Backend & Session Switcher)

    @ViewBuilder
    private var titleMenuContent: some View {
        if !runtime.tabs.isEmpty {
            Section("Active Sessions") {
                ForEach(runtime.tabs) { tab in
                    Button {
                        runtime.selectTab(id: tab.id)
                    } label: {
                        if tab.id == activeTab?.id {
                            Label(tab.title, systemImage: "checkmark")
                        } else {
                            Label(tab.title, systemImage: symbolName(for: tab.method))
                        }
                    }
                }
            }
        }

        Section("New Session") {
            Button {
                Task { await runtime.openNativeRECLISession() }
            } label: {
                Label("Native iOS RE CLI (Offline)", systemImage: "apple.terminal")
            }

            ForEach(runtime.sshProfiles) { profile in
                Button {
                    Task { await runtime.openSSHSession(profile: profile) }
                } label: {
                    Label("SSH: \(profile.name)", systemImage: profile.hostRole.symbolName)
                }
                .disabled(runtime.isNetworkOptOut)
            }

            Button {
                isSSHProfilesPresented = true
            } label: {
                Label("Manage SSH Hosts…", systemImage: "server.rack")
            }

            Button {
                isShortcutsPresented = true
            } label: {
                Label("Manage CLI Shortcuts…", systemImage: "command.square")
            }
        }
    }

    // MARK: - Empty State & Error Strip

    @ViewBuilder
    private func emptyBackendPicker(palette: RivetPalette) -> some View {
        ContentUnavailableView {
            Label("Interactive VT100 Terminal", systemImage: "apple.terminal")
        } description: {
            Text("Launch Rivet's built-in offline Swift RE CLI (macho, otool, nm, disasm, strings, xxd, plist, git) or open a real SSH PTY to your Mac build host or Linux server.")
        } actions: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    emptyActionButtons(palette: palette)
                }
                VStack(spacing: 10) {
                    emptyActionButtons(palette: palette)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func emptyActionButtons(palette: RivetPalette) -> some View {
        Button {
            Task { await runtime.openNativeRECLISession() }
        } label: {
            Label("Open Native iOS RE CLI", systemImage: "apple.terminal")
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)

        Button {
            isSSHProfilesPresented = true
        } label: {
            Label("Connect via SSH (Mac / Linux)", systemImage: "server.rack")
        }
        .buttonStyle(.glass)
    }

    @ViewBuilder
    private func errorStrip(message: String, palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.statusError)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                runtime.clearError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.secondaryText)
            .accessibilityLabel("Dismiss Error")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            palette.statusError.opacity(colorScheme == .dark ? 0.18 : 0.10)
        }
    }

    private var activeErrorBanner: String? {
        if let tabErr = activeTab?.errorMessage, !tabErr.isEmpty {
            return tabErr
        }
        if let err = runtime.lastError, !err.isEmpty {
            return err
        }
        return nil
    }

    private func symbolName(for method: TerminalExecutionMethod) -> String {
        switch method {
        case .nativeRECLI:
            return "apple.terminal"
        case .remoteSSH:
            return "network"
        case .linuxRootfs:
            return "shippingbox"
        }
    }
}
