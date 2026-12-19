import RivetCore
import RivetDesignSystem
import SwiftUI

/// Native inset-grouped workspace browser for the active project's canonical folders
/// (`Originals`, `Source`, `Evidence`, `Environments`, `Changes`, `Builds`, `Reports`, `Sessions`)
/// with native `.searchable`, `.refreshable`, toolbar folder filter `Menu`, swipe actions,
/// and object-anchored inspector routing.
struct ProjectFilesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let onImportFile: () -> Void

    @State private var selectedFolder: WorkspaceFolder?
    @State private var filterQuery = ""

    private struct FolderGroup: Identifiable {
        let folder: WorkspaceFolder
        let files: [ProjectFileEntry]
        var id: WorkspaceFolder { folder }
    }

    private struct FolderMenuItem: Identifiable {
        let folder: WorkspaceFolder
        let count: Int
        var id: WorkspaceFolder { folder }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let grouped = groupedVisibleFiles
        let trimmedQuery = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        Group {
            if grouped.isEmpty {
                if !trimmedQuery.isEmpty {
                    ContentUnavailableView.search(text: trimmedQuery)
                } else {
                    ContentUnavailableView {
                        Label("No Workspace Files", systemImage: "folder")
                    } description: {
                        Text("Import an owned .ipa, .zip, .dylib, or .ips file into Originals/ to begin.")
                    } actions: {
                        Button("Import File", action: onImportFile)
                            .buttonStyle(.glassProminent)
                            .tint(palette.accent)
                    }
                }
            } else {
                List {
                    ForEach(grouped) { section in
                        Section {
                            ForEach(section.files) { file in
                                ProjectFileRowView(
                                    file: file,
                                    palette: palette,
                                    onInspect: { openFileInMatchingInspector(file) },
                                    onOpenHex: { openFileInHexInspector(file) },
                                    onAttachToChat: { attachFileToChat(file) }
                                )
                            }
                        } header: {
                            folderSectionHeader(
                                folder: section.folder,
                                count: section.files.count,
                                palette: palette
                            )
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await appState.workspaceStore.refreshProjectFiles()
                }
            }
        }
        .searchable(text: $filterQuery, prompt: "Search files")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                folderFilterMenu
                Button(action: onImportFile) {
                    Label("Import File", systemImage: "square.and.arrow.down")
                }
            }
        }
        .task {
            await appState.workspaceStore.refreshProjectFiles()
        }
    }

    // MARK: - Toolbar Filter Menu & Section Header

    @ViewBuilder
    private var folderFilterMenu: some View {
        let nonEmptyFolders = nonEmptyFolderMenuItems
        let allCount = appState.workspaceStore.projectFiles.filter { !$0.isDirectory }.count

        Menu {
            Button {
                selectedFolder = nil
            } label: {
                if selectedFolder == nil {
                    Label("All (\(allCount))", systemImage: "checkmark")
                } else {
                    Text("All (\(allCount))")
                }
            }

            if !nonEmptyFolders.isEmpty {
                Divider()
                ForEach(nonEmptyFolders) { item in
                    Button {
                        selectedFolder = item.folder
                    } label: {
                        if selectedFolder == item.folder {
                            Label("\(item.folder.rawValue) (\(item.count))", systemImage: "checkmark")
                        } else {
                            Label(
                                "\(item.folder.rawValue) (\(item.count))",
                                systemImage: ProjectFileRowView.iconForFolder(item.folder)
                            )
                        }
                    }
                }
            }
        } label: {
            Label(
                selectedFolder?.rawValue ?? "Filter Folders",
                systemImage: selectedFolder == nil
                    ? "line.3.horizontal.decrease.circle"
                    : "line.3.horizontal.decrease.circle.fill"
            )
        }
        .accessibilityLabel(selectedFolder.map { "Folder filter: \($0.rawValue)" } ?? "Filter workspace folders")
    }

    @ViewBuilder
    private func folderSectionHeader(
        folder: WorkspaceFolder,
        count: Int,
        palette: RivetPalette
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ProjectFileRowView.iconForFolder(folder))
                .font(.caption.weight(.semibold))
                .foregroundStyle(ProjectFileRowView.tintForFolder(folder, palette: palette))
                .accessibilityHidden(true)

            Text(folder.rawValue)

            if folder == .originals {
                Label("Immutable", systemImage: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.statusVerified)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule(style: .continuous)
                            .fill(palette.statusVerified.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    }
            }

            Spacer(minLength: 4)

            Text("\(count)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(palette.tertiaryText)
        }
    }

    // MARK: - Filtering & Inspector Routing

    private var nonEmptyFolderMenuItems: [FolderMenuItem] {
        let files = appState.workspaceStore.projectFiles.filter { !$0.isDirectory }
        return WorkspaceFolder.allCases.compactMap { folder in
            let count = files.filter { $0.folder == folder }.count
            return count > 0 ? FolderMenuItem(folder: folder, count: count) : nil
        }
    }

    private var groupedVisibleFiles: [FolderGroup] {
        let query = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let folders = selectedFolder.map { [$0] } ?? WorkspaceFolder.allCases

        return folders.compactMap { folder in
            let matches = appState.workspaceStore.projectFiles.filter { entry in
                guard !entry.isDirectory, entry.folder == folder else { return false }
                if query.isEmpty { return true }
                return entry.name.localizedStandardContains(query)
                    || entry.relativePath.localizedStandardContains(query)
            }
            return matches.isEmpty ? nil : FolderGroup(folder: folder, files: matches)
        }
    }

    private func attachFileToChat(_ file: ProjectFileEntry) {
        if !appState.chatViewModel.attachedPaths.contains(file.relativePath) {
            appState.chatViewModel.attachedPaths.append(file.relativePath)
            appState.chatViewModel.persistSession()
        }
        appState.showToast("Attached \(file.name)", systemImage: "paperclip")
        appState.selectedSegment = .chat
    }

    private func openFileInHexInspector(_ file: ProjectFileEntry) {
        if file.folder == .originals,
           let orig = resolveOriginal(for: file),
           let firstBinary = appState.workspaceStore.inventories[orig.digest]?.binaries.first {
            Task {
                if let unpackedURL = await appState.workspaceStore.resolveUnpackedBinaryURL(
                    artifactDigest: orig.digest,
                    binaryRelativePath: firstBinary.relativePath
                ) {
                    appState.openInspector(.hexPatch(relativePath: unpackedURL.path))
                } else {
                    appState.openInspector(.machO(artifactDigest: orig.digest))
                }
            }
            return
        }
        appState.openInspector(.hexPatch(relativePath: file.relativePath))
    }

    private func openFileInMatchingInspector(_ file: ProjectFileEntry) {
        if file.folder == .originals, let orig = resolveOriginal(for: file) {
            appState.openInspector(.machO(artifactDigest: orig.digest))
            return
        }
        if file.folder == .reports {
            appState.openInspector(.report(reportID: file.id))
            return
        }
        let ext = (file.name as NSString).pathExtension.lowercased()
        let textExts: Set<String> = [
            "swift", "c", "h", "m", "mm", "cpp", "hpp", "json", "jsonl",
            "plist", "md", "txt", "yaml", "yml", "toml", "sh", "xml", "strings"
        ]
        if textExts.contains(ext) {
            appState.openInspector(.codeEditor(relativePath: file.relativePath))
        } else if ext == "log" && file.folder == .builds {
            appState.openInspector(.buildAndSDK)
        } else {
            appState.openInspector(.hexPatch(relativePath: file.relativePath))
        }
    }

    private func resolveOriginal(for file: ProjectFileEntry) -> OriginalArtifactRecord? {
        if let exact = appState.workspaceStore.originals.first(where: { $0.relativePath == file.relativePath }) {
            return exact
        }
        let parts = file.relativePath.split(separator: "/")
        if parts.count >= 2 {
            let digest = String(parts[1])
            return appState.workspaceStore.originals.first(where: { $0.digest == digest })
        }
        return nil
    }
}
