import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Multi-session interactive workspace terminal (`TerminalSessionManager`) with `.toolbarTitleMenu`
/// session switching, `.navigationSubtitle` working directory, native `.searchable` scrollback search,
/// edge-to-edge monospaced output, and a single-row bottom command bar.
struct TerminalInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let appState: RivetAppState

    private let quickCommands = ["ls", "pwd", "find .", "env", "help"]

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }

    private var activeSession: TerminalSession? {
        if let activeID = inspector.activeTerminalSessionID,
           let match = inspector.terminalSessions.first(where: { $0.id == activeID }) {
            return match
        }
        return inspector.terminalSessions.first
    }

    private var matchedLineIDs: Set<UUID> {
        Set(inspector.terminalSearchMatches.map(\.lineID))
    }

    private var titleText: String {
        activeSession?.title ?? "Terminal"
    }

    private var subtitleText: String {
        guard let session = activeSession else { return "Isolated Workspace Shell" }
        return "\(session.currentWorkingDirectory) · \(session.activeBackend.displayName)"
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        Group {
            if let session = activeSession {
                scrollbackViewer(session: session, palette: palette)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        commandInputBar(session: session, palette: palette)
                    }
            } else {
                ContentUnavailableView {
                    Label("No Active Terminal Session", systemImage: "terminal")
                } description: {
                    Text("User shell sessions stay strictly isolated from agent jobs, host Keychain credentials, and unrelated projects.")
                } actions: {
                    Button {
                        Task { await inspector.createTerminalSession() }
                    } label: {
                        Label("Open Workspace Shell", systemImage: "plus")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                }
            }
        }
        .background { palette.codeSurface.ignoresSafeArea() }
        .navigationTitle(titleText)
        .navigationSubtitle(subtitleText)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $vm.terminalSearchQuery,
            prompt: "Search scrollback…"
        )
        .onChange(of: vm.terminalSearchQuery) { _, newValue in
            if newValue.isEmpty {
                vm.terminalSearchMatches = []
            } else {
                Task { await inspector.searchActiveTerminalScrollback() }
            }
        }
        .toolbarTitleMenu {
            if !inspector.terminalSessions.isEmpty {
                Section("Sessions") {
                    ForEach(inspector.terminalSessions) { session in
                        Button {
                            inspector.activeTerminalSessionID = session.id
                            if !inspector.terminalSearchQuery.isEmpty {
                                Task { await inspector.searchActiveTerminalScrollback() }
                            }
                        } label: {
                            if session.id == activeSession?.id {
                                Label(session.title, systemImage: "checkmark")
                            } else {
                                Label(session.title, systemImage: session.isRunningCommand ? "bolt.fill" : "terminal")
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    Task { await inspector.createTerminalSession() }
                } label: {
                    Label("New Session", systemImage: "plus")
                }

                if let session = activeSession {
                    Button(role: .destructive) {
                        Task { await inspector.closeTerminalSession(id: session.id) }
                    } label: {
                        Label("Close \(session.title)", systemImage: "xmark.circle")
                    }
                }
            }
        }
        .toolbar {
            if let session = activeSession, session.isRunningCommand {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await inspector.interruptActiveTerminalCommand() }
                    } label: {
                        Label("Interrupt", systemImage: "stop.circle.fill")
                    }
                    .tint(palette.statusError)
                }
            }

            ToolbarOverflowMenu {
                Button("New Session", systemImage: "plus.rectangle.on.rectangle") {
                    Task { await inspector.createTerminalSession() }
                }
                Button("Interrupt Command", systemImage: "stop.circle") {
                    Task { await inspector.interruptActiveTerminalCommand() }
                }
                Button("Clear Scrollback", systemImage: "trash") {
                    Task { await inspector.executeTerminalCommand("clear") }
                }
            }
        }
        .task {
            await inspector.ensureDefaultTerminalSession()
        }
    }

    // MARK: - Scrollback Canvas

    @ViewBuilder
    private func scrollbackViewer(session: TerminalSession, palette: RivetPalette) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if session.lines.isEmpty {
                        Text("Workspace shell ready (bounded at \(TerminalSession.maxScrollbackLines) lines). Supports pipes (|) and redirection (>, >>) inside this project copy.")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .padding(.vertical, 4)
                    } else {
                        ForEach(session.lines) { line in
                            let isHit = matchedLineIDs.contains(line.id)
                            Text(verbatim: line.text)
                                .font(.caption.monospaced())
                                .foregroundStyle(lineColor(for: line.stream, palette: palette))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background {
                                    if isHit {
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(palette.statusWarning.opacity(colorScheme == .dark ? 0.28 : 0.18))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .textSelection(.enabled)
                                .id(line.id)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rivetTechnicalLTR()
            .onChange(of: session.lines.last?.id) { _, lastID in
                guard let lastID else { return }
                if reduceMotion {
                    proxy.scrollTo(lastID, anchor: .bottom)
                } else {
                    withAnimation(.easeOut(duration: 0.16)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
    }

    // MARK: - Single-Row Command Input Bar

    @ViewBuilder
    private func commandInputBar(session: TerminalSession, palette: RivetPalette) -> some View {
        @Bindable var vm = inspector
        let isInputEmpty = vm.terminalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        HStack(spacing: 8) {
            Menu {
                Section("Quick Commands") {
                    ForEach(quickCommands, id: \.self) { cmd in
                        Button(cmd) {
                            Task { await inspector.executeTerminalCommand(cmd) }
                        }
                    }
                }
                if !session.commandHistory.isEmpty {
                    Section("History") {
                        ForEach(Array(session.commandHistory.reversed().prefix(10).enumerated()), id: \.offset) { _, hist in
                            Button(hist) {
                                vm.terminalInput = hist
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .accessibilityLabel("Commands and History")
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            HStack(spacing: 6) {
                Text(verbatim: "$")
                    .font(.footnote.monospaced().weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)

                TextField("Command (|, >, >>)…", text: $vm.terminalInput)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.send)
                    .rivetTechnicalLTR()
                    .onSubmit {
                        Task { await inspector.executeTerminalCommand() }
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.surface)
            }
            .overlay {
                if contrast == .increased {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                }
            }

            Button {
                Task { await inspector.executeTerminalCommand() }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.footnote.weight(.bold))
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
            .controlSize(.small)
            .disabled(isInputEmpty)
            .accessibilityLabel("Run Command")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            Rectangle()
                .fill(.bar)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private func lineColor(for stream: TerminalLineStream, palette: RivetPalette) -> Color {
        switch stream {
        case .input: return palette.accent
        case .stdout: return palette.primaryText
        case .stderr: return palette.statusError
        case .system: return palette.statusWarning
        }
    }
}
