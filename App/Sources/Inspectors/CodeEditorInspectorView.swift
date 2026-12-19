import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Full-height non-nested source code editor for `Source/` files with `.toolbarTitleMenu` file switching,
/// native Liquid Glass toolbar controls, live Myers diff sheet, APFS checkpoints, and local Git sheet.
struct CodeEditorInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let relativePath: String

    @State private var wrapLines = true
    @State private var isShowingDiffSheet = false
    @State private var isShowingCheckpointsSheet = false
    @State private var isShowingLocalGitSheet = false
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

    private var fileName: String {
        inspector.editorRelativePath.isEmpty
            ? "Code Editor"
            : (inspector.editorRelativePath as NSString).lastPathComponent
    }

    private var diffChangeCount: Int {
        guard let diff = inspector.editorDiff else { return 0 }
        return diff.addedLines + diff.removedLines
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        Group {
            if vm.editorRelativePath.isEmpty {
                ContentUnavailableView {
                    Label("No Source File Open", systemImage: "chevron.left.forwardslash.chevron.right")
                } description: {
                    Text("Choose a file from the title menu or the Files tab to edit and track local diffs.")
                }
            } else if wrapLines {
                codeTextEditor(text: $vm.editorContent, palette: palette)
            } else {
                ScrollView(.horizontal) {
                    codeTextEditor(text: $vm.editorContent, palette: palette)
                        .frame(minWidth: 760, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { palette.codeSurface.ignoresSafeArea() }
        .navigationTitle(fileName)
        .navigationSubtitle(hasUnsavedChanges ? "Edited" : "Saved")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            if sourceFiles.isEmpty {
                Text("No files found under Source/")
            } else {
                ForEach(sourceFiles) { entry in
                    Button {
                        Task { await inspector.openSourceFile(relativePath: entry.relativePath) }
                    } label: {
                        if entry.relativePath == inspector.editorRelativePath {
                            Label(entry.relativePath, systemImage: "checkmark")
                        } else {
                            Text(verbatim: entry.relativePath)
                        }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if hasUnsavedChanges && !inspector.editorRelativePath.isEmpty {
                    Button {
                        Task {
                            await inspector.saveSourceFileWithCheckpoint()
                            appState.showToast("Saved with checkpoint")
                        }
                    } label: {
                        Label("Save", systemImage: "checkmark")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                } else {
                    Button {
                        Task { await inspector.saveSourceFileWithCheckpoint() }
                    } label: {
                        Label("Save", systemImage: "checkmark")
                    }
                    .disabled(true)
                }
            }
            .visibilityPriority(.high)

            ToolbarOverflowMenu {
                if hasUnsavedChanges {
                    Button(role: .destructive) {
                        inspector.editorContent = inspector.editorOriginalContent
                        inspector.updateEditorDiff()
                    } label: {
                        Label("Discard Unsaved Buffer", systemImage: "arrow.uturn.backward")
                    }
                }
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

            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    isShowingDiffSheet = true
                } label: {
                    Label(
                        diffChangeCount > 0 ? "Diff (\(diffChangeCount))" : "Diff",
                        systemImage: "plus.forwardslash.minus"
                    )
                }

                Button {
                    isShowingCheckpointsSheet = true
                } label: {
                    Label("Checkpoints", systemImage: "clock.arrow.circlepath")
                }

                Button {
                    isShowingLocalGitSheet = true
                } label: {
                    Label("Local Git", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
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
        .sheet(isPresented: $isShowingDiffSheet) {
            diffSheet(palette: palette)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingCheckpointsSheet) {
            NavigationStack {
                CodeEditorCheckpointsCard(inspector: inspector) { cp in
                    checkpointToRestore = cp
                }
                .navigationTitle("Checkpoints")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { isShowingCheckpointsSheet = false }
                    }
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
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingLocalGitSheet) {
            NavigationStack {
                CodeEditorLocalGitCard(inspector: inspector)
                    .navigationTitle("Local Git")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(role: .close) { isShowingLocalGitSheet = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private func codeTextEditor(text: Binding<String>, palette: RivetPalette) -> some View {
        TextEditor(text: text)
            .font(.footnote.monospaced())
            .foregroundStyle(palette.primaryText)
            .scrollContentBackground(.hidden)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rivetTechnicalLTR()
            .onChange(of: inspector.editorContent) { _, _ in
                inspector.updateEditorDiff()
            }
    }

    @ViewBuilder
    private func diffSheet(palette: RivetPalette) -> some View {
        NavigationStack {
            List {
                if let diff = inspector.editorDiff, diff.addedLines > 0 || diff.removedLines > 0 {
                    let compact = CompactDiffSummary.fromUnifiedDiff(
                        diff.unifiedText,
                        filePath: diff.filePath,
                        maxPreviewLines: 48
                    )
                    Section("Live Changes") {
                        CompactDiffCard(diff: compact)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                    }

                    Section("Full Unified Diff") {
                        ScrollView(.horizontal) {
                            Text(verbatim: diff.unifiedText)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.primaryText)
                                .textSelection(.enabled)
                                .rivetTechnicalLTR()
                        }
                    }
                } else {
                    Section {
                        ContentUnavailableView(
                            "No Unsaved Diff",
                            systemImage: "checkmark.circle",
                            description: Text("The active buffer matches the saved working copy on disk.")
                        )
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("Unified Diff")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { isShowingDiffSheet = false }
                }
            }
        }
    }
}
