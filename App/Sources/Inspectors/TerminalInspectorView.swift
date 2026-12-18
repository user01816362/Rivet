import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Multi-session interactive workspace terminal (`TerminalSessionManager`) keeping user shell
/// sessions strictly isolated from agent jobs, host Keychain credentials, and unrelated projects.
struct TerminalInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var scrollbackMinHeight: CGFloat = 260

    let appState: RivetAppState

    @State private var isShowingSearchBar = false

    private let quickCommands = ["ls", "pwd", "find .", "env", "help"]

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var projectName: String {
        appState.workspaceStore.activeProject?.name ?? "Workspace"
    }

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

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            sessionTabStrip(palette: palette)
            Divider().overlay { palette.hairline }

            if let session = activeSession {
                activeSessionHeader(session: session, palette: palette)
                Divider().overlay { palette.hairline }
                if isShowingSearchBar {
                    searchScrollbackBar(palette: palette)
                    Divider().overlay { palette.hairline }
                }
                scrollbackViewer(session: session, palette: palette)
                Divider().overlay { palette.hairline }
                commandInputBar(session: session, palette: palette)
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "terminal").font(.largeTitle).foregroundStyle(palette.secondaryText).accessibilityHidden(true)
                    Text("No Active User Terminal Session").font(.subheadline.weight(.semibold)).foregroundStyle(palette.primaryText)
                    Button { Task { await inspector.createTerminalSession() } } label: { Label("Open Workspace Shell", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).tint(palette.graphiteAccent)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isShowingSearchBar.toggle()
                    if !isShowingSearchBar {
                        inspector.terminalSearchQuery = ""
                        inspector.terminalSearchMatches = []
                    }
                } label: {
                    Label("Search Scrollback", systemImage: "magnifyingglass")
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

    @ViewBuilder
    private func sessionTabStrip(palette: RivetPalette) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(inspector.terminalSessions) { session in
                    let isSelected = session.id == activeSession?.id
                    HStack(spacing: 6) {
                        Button {
                            inspector.activeTerminalSessionID = session.id
                            if !inspector.terminalSearchQuery.isEmpty {
                                Task { await inspector.searchActiveTerminalScrollback() }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: session.isRunningCommand ? "bolt.fill" : "terminal")
                                    .font(.caption2)
                                    .accessibilityHidden(true)
                                Text(session.title)
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(isSelected ? palette.canvas : palette.primaryText)
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task { await inspector.closeTerminalSession(id: session.id) }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isSelected ? palette.canvas.opacity(0.8) : palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close \(session.title)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        Capsule(style: .continuous)
                            .fill(isSelected ? palette.graphiteAccent : palette.elevatedSurface)
                    }
                }

                Button {
                    Task { await inspector.createTerminalSession() }
                } label: {
                    Label("New Session", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background { Capsule(style: .continuous).fill(palette.surface) }
                        .overlay { Capsule(style: .continuous).strokeBorder(palette.hairline, lineWidth: 0.75) }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .background { palette.surface }
    }

    @ViewBuilder
    private func activeSessionHeader(session: TerminalSession, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    environmentLabels(session: session, palette: palette)
                    Spacer(minLength: 6)
                    headerActions(session: session, palette: palette)
                }
                VStack(alignment: .leading, spacing: 6) {
                    environmentLabels(session: session, palette: palette)
                    HStack(spacing: 8) {
                        headerActions(session: session, palette: palette)
                    }
                }
            }

            HStack(spacing: 6) {
                Text("CWD")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Text(verbatim: session.currentWorkingDirectory)
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                Text("User Shell · Isolated from Agent")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { palette.elevatedSurface.opacity(0.6) }
    }

    @ViewBuilder
    private func environmentLabels(session: TerminalSession, palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            InspectorBadgePill(text: session.activeBackend.displayName, tint: palette.graphiteAccent, systemImage: "cpu")
            InspectorBadgePill(text: projectName, tint: palette.secondaryText, systemImage: "folder")
        }
    }

    @ViewBuilder
    private func headerActions(session: TerminalSession, palette: RivetPalette) -> some View {
        Button { Task { await inspector.interruptActiveTerminalCommand() } } label: {
            Label("Interrupt", systemImage: "stop.fill").font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(session.isRunningCommand ? palette.statusError : palette.secondaryText)
        .controlSize(.mini)

        Button { Task { await inspector.executeTerminalCommand("clear") } } label: {
            Label("Clear", systemImage: "eraser").font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }

    @ViewBuilder
    private func searchScrollbackBar(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector

        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            TextField("Search bounded scrollback…", text: $vm.terminalSearchQuery)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .onChange(of: vm.terminalSearchQuery) { _, _ in
                    Task { await inspector.searchActiveTerminalScrollback() }
                }
            if !vm.terminalSearchQuery.isEmpty {
                Text("\(vm.terminalSearchMatches.count) hit(s)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                Button {
                    vm.terminalSearchQuery = ""
                    vm.terminalSearchMatches = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { palette.surface }
    }

    @ViewBuilder
    private func scrollbackViewer(session: TerminalSession, palette: RivetPalette) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if session.lines.isEmpty {
                        Text("Workspace shell ready (bounded at \(TerminalSession.maxScrollbackLines) lines). Supports pipes (|) and redirection (>, >>) inside this project copy.")
                            .font(.caption.monospaced())
                            .foregroundStyle(palette.secondaryText)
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
                                            .fill(palette.statusWarning.opacity(colorScheme == .dark ? 0.25 : 0.18))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .textSelection(.enabled)
                                .id(line.id)
                        }
                    }
                }
                .padding(12)
            }
            .frame(minHeight: scrollbackMinHeight, maxHeight: .infinity)
            .background { palette.codeSurface }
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

    @ViewBuilder
    private func commandInputBar(session: TerminalSession, palette: RivetPalette) -> some View {
        @Bindable var vm = inspector

        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(quickCommands, id: \.self) { cmd in
                        Button {
                            Task { await inspector.executeTerminalCommand(cmd) }
                        } label: {
                            Text(verbatim: cmd)
                                .font(.caption2.monospaced().weight(.medium))
                                .foregroundStyle(palette.primaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background {
                                    Capsule(style: .continuous)
                                        .fill(palette.elevatedSurface)
                                }
                                .rivetTechnicalLTR()
                        }
                        .buttonStyle(.plain)
                    }

                    if !session.commandHistory.isEmpty {
                        Menu {
                            ForEach(Array(session.commandHistory.reversed().prefix(10).enumerated()), id: \.offset) { _, hist in
                                Button(hist) {
                                    vm.terminalInput = hist
                                }
                            }
                        } label: {
                            Label("History", systemImage: "clock.arrow.circlepath")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background {
                                    Capsule(style: .continuous)
                                        .fill(palette.elevatedSurface)
                                }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 8) {
                Text(verbatim: "$")
                    .font(.footnote.monospaced().weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)

                TextField("Command (supports |, >, >>)…", text: $vm.terminalInput)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.send)
                    .rivetTechnicalLTR()
                    .onSubmit {
                        Task { await inspector.executeTerminalCommand() }
                    }

                Button("Run") {
                    Task { await inspector.executeTerminalCommand() }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)
                .disabled(vm.terminalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.elevatedSurface)
            }
        }
        .padding(12)
        .background { palette.surface }
    }

    private func lineColor(for stream: TerminalLineStream, palette: RivetPalette) -> Color {
        switch stream {
        case .input: return palette.graphiteAccent
        case .stdout: return palette.primaryText
        case .stderr: return palette.statusError
        case .system: return palette.statusWarning
        }
    }
}
