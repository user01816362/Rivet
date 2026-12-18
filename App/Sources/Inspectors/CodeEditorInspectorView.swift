import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Source code editor for `Source/` files with line wrapping toggle, live `CompactDiffCard`,
/// APFS-first checkpoints with byte-identical restore verification, and strictly local Git controls.
struct CodeEditorInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .body) private var editorMinHeight: CGFloat = 280

    let appState: RivetAppState
    let relativePath: String

    @State private var wrapLines = true
    @State private var showingFullDiffSheet = false
    @State private var checkpointToRestore: CheckpointRecord? = nil

    init(appState: RivetAppState, relativePath: String) {
        self.appState = appState
        self.relativePath = relativePath
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var store: WorkspaceStore { appState.workspaceStore }

    private var sourceFiles: [ProjectFileEntry] {
        store.projectFiles.filter { $0.folder == .source && !$0.isDirectory }
    }

    private var hasUnsavedChanges: Bool {
        inspector.editorContent != inspector.editorOriginalContent
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                fileSelectorAndEditorCard(palette: palette)

                if let diff = inspector.editorDiff, diff.addedLines > 0 || diff.removedLines > 0 {
                    let compact = CompactDiffSummary.fromUnifiedDiff(
                        diff.unifiedText,
                        filePath: diff.filePath,
                        maxPreviewLines: 24
                    )
                    CompactDiffCard(diff: compact) {
                        showingFullDiffSheet = true
                    }
                }

                if let status = inspector.lastStatusMessage, !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(palette.statusVerified)
                        .padding(.horizontal, 4)
                }

                if let error = inspector.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(palette.statusError)
                        .padding(.horizontal, 4)
                }

                CodeEditorCheckpointsCard(inspector: inspector) { cp in
                    checkpointToRestore = cp
                }

                CodeEditorLocalGitCard(inspector: inspector)
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle(
            inspector.editorRelativePath.isEmpty
                ? "Code Editor"
                : (inspector.editorRelativePath as NSString).lastPathComponent
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await inspector.saveSourceFileWithCheckpoint() }
                } label: {
                    Label("Save", systemImage: "checkmark.circle")
                }
                .disabled(!hasUnsavedChanges || inspector.editorRelativePath.isEmpty)
            }

            ToolbarOverflowMenu {
                Button {
                    wrapLines.toggle()
                } label: {
                    Label(wrapLines ? "Disable Line Wrap" : "Enable Line Wrap", systemImage: "text.word.spacing")
                }
                Button {
                    Task { await inspector.initOrRefreshLocalGit() }
                } label: {
                    Label("Refresh Local Git", systemImage: "arrow.clockwise")
                }
                Button {
                    appState.openInspector(.buildAndSDK)
                } label: {
                    Label("Open Build & SDKs", systemImage: "hammer")
                }
            }
        }
        .task(id: relativePath) {
            if !relativePath.isEmpty && inspector.editorRelativePath != relativePath {
                await inspector.openSourceFile(relativePath: relativePath)
            }
            await inspector.refreshCheckpoints()
            await inspector.refreshLocalGitIfPresent()
        }
        .confirmationDialog(
            "Restore Checkpoint?",
            item: $checkpointToRestore
        ) { cp in
            Button("Restore '\(cp.label)'", role: .destructive) {
                Task { await inspector.restoreCheckpoint(cp) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { cp in
            Text("Rivet creates an automatic 'Before Restore' safety checkpoint, restores SHA-256 \(InspectorFormatting.shortDigest(cp.treeSHA256)), and verifies byte-for-byte tree identity.")
        }
        .sheet(isPresented: $showingFullDiffSheet) {
            if let diff = inspector.editorDiff {
                fullDiffSheet(diff: diff, palette: palette)
            }
        }
    }

    @ViewBuilder
    private func fileSelectorAndEditorCard(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector

        InspectorSectionCard(
            title: "Source Editor",
            subtitle: vm.editorRelativePath.isEmpty ? "Select a Source/ file" : vm.editorRelativePath
        ) {
            if hasUnsavedChanges {
                InspectorBadgePill(text: "Unsaved", tint: palette.statusWarning)
            } else {
                InspectorBadgePill(text: "Saved", tint: palette.statusVerified)
            }
        } content: {
            // File selector & line wrap bar
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    fileSelectorMenu(palette: palette)
                    Spacer(minLength: 4)
                    wrapToggleButton(palette: palette)
                }
                VStack(alignment: .leading, spacing: 8) {
                    fileSelectorMenu(palette: palette)
                    wrapToggleButton(palette: palette)
                }
            }

            // Monospaced LTR code editor
            if wrapLines {
                codeTextEditor(text: $vm.editorContent, palette: palette)
                    .frame(minHeight: editorMinHeight)
            } else {
                ScrollView(.horizontal) {
                    codeTextEditor(text: $vm.editorContent, palette: palette)
                        .frame(minWidth: 720, minHeight: editorMinHeight)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    saveControls(palette: palette)
                }
                VStack(spacing: 8) {
                    saveControls(palette: palette)
                }
            }
        }
    }

    @ViewBuilder
    private func fileSelectorMenu(palette: RivetPalette) -> some View {
        Menu {
            if sourceFiles.isEmpty {
                Text("No files found under Source/")
            } else {
                ForEach(sourceFiles) { entry in
                    Button {
                        Task { await inspector.openSourceFile(relativePath: entry.relativePath) }
                    } label: {
                        Text(verbatim: entry.relativePath)
                    }
                }
            }
        } label: {
            Label(
                inspector.editorRelativePath.isEmpty
                    ? "Choose File"
                    : (inspector.editorRelativePath as NSString).lastPathComponent,
                systemImage: "doc.text"
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.primaryText)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func wrapToggleButton(palette: RivetPalette) -> some View {
        Button {
            wrapLines.toggle()
        } label: {
            Label(wrapLines ? "Wrap: On" : "Wrap: Off", systemImage: "text.word.spacing")
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.primaryText)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func codeTextEditor(text: Binding<String>, palette: RivetPalette) -> some View {
        TextEditor(text: text)
            .font(.footnote.monospaced())
            .foregroundStyle(palette.primaryText)
            .scrollContentBackground(.hidden)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.codeSurface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 0.75)
            }
            .rivetTechnicalLTR()
            .onChange(of: inspector.editorContent) { _, _ in
                inspector.updateEditorDiff()
            }
    }

    @ViewBuilder
    private func saveControls(palette: RivetPalette) -> some View {
        Button {
            Task { await inspector.saveSourceFileWithCheckpoint() }
        } label: {
            Label("Save with Checkpoint", systemImage: "checkmark.shield")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
        .disabled(!hasUnsavedChanges || inspector.editorRelativePath.isEmpty)

        Button {
            inspector.editorContent = inspector.editorOriginalContent
            inspector.updateEditorDiff()
        } label: {
            Label("Discard Buffer", systemImage: "arrow.uturn.backward")
                .font(.caption.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(!hasUnsavedChanges)
    }

    @ViewBuilder
    private func fullDiffSheet(diff: FileDiffSummary, palette: RivetPalette) -> some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: diff.unifiedText)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .padding()
                    .rivetTechnicalLTR()
            }
            .background { palette.codeSurface.ignoresSafeArea() }
            .navigationTitle("Full Unified Diff")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showingFullDiffSheet = false }
                }
            }
        }
    }
}
