import RivetCore
import RivetDesignSystem
import SwiftUI

/// Browses the active project's canonical 8 workspace folders (`Originals`, `Source`, `Evidence`,
/// `Environments`, `Changes`, `Builds`, `Reports`, `Sessions`) with folder filter chips,
/// immutable `Originals/` indicators, search, iOS 27 `swipeActionsContainer()` quick actions,
/// and object-anchored inspector routing.
struct ProjectFilesView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var contentPadding: CGFloat = 14

    let appState: RivetAppState
    let onImportFile: () -> Void

    @State private var selectedFolder: WorkspaceFolder?
    @State private var filterQuery = ""

    private struct FolderGroup: Identifiable {
        let folder: WorkspaceFolder
        let files: [ProjectFileEntry]
        var id: WorkspaceFolder { folder }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            topControlsBar(palette: palette)

            Divider()
                .overlay { palette.hairline }

            folderFilterStrip(palette: palette)

            Divider()
                .overlay { palette.hairline }

            filesListContent(palette: palette)
        }
        .background { palette.canvas }
        .task {
            await appState.workspaceStore.refreshProjectFiles()
        }
    }

    // MARK: - Controls & Folder Chips

    @ViewBuilder
    private func topControlsBar(palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                searchField(palette: palette)
                actionButtons(palette: palette)
            }
            VStack(alignment: .leading, spacing: 8) {
                searchField(palette: palette)
                HStack(spacing: 8) {
                    actionButtons(palette: palette)
                }
            }
        }
        .padding(.horizontal, contentPadding)
        .padding(.vertical, 8)
        .background { palette.surface }
    }

    @ViewBuilder
    private func searchField(palette: RivetPalette) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)

            TextField("Filter workspace files…", text: $filterQuery)
                .font(.footnote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)

            if !filterQuery.isEmpty {
                Button {
                    filterQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear file filter")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface)
        }
    }

    @ViewBuilder
    private func actionButtons(palette: RivetPalette) -> some View {
        Button(action: onImportFile) {
            Label("Import", systemImage: "square.and.arrow.down")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button {
            Task { await appState.workspaceStore.refreshProjectFiles() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityLabel("Refresh workspace files")
    }

    @ViewBuilder
    private func folderFilterStrip(palette: RivetPalette) -> some View {
        let allFiles = appState.workspaceStore.projectFiles.filter { !$0.isDirectory }

        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                folderChip(
                    title: "All",
                    count: allFiles.count,
                    isSelected: selectedFolder == nil,
                    isImmutable: false,
                    palette: palette
                ) {
                    selectedFolder = nil
                }

                ForEach(WorkspaceFolder.allCases, id: \.self) { folder in
                    let count = allFiles.filter { $0.folder == folder }.count
                    folderChip(
                        title: folder.rawValue,
                        count: count,
                        isSelected: selectedFolder == folder,
                        isImmutable: folder == .originals,
                        palette: palette
                    ) {
                        selectedFolder = (selectedFolder == folder) ? nil : folder
                    }
                }
            }
            .padding(.horizontal, contentPadding)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .background { palette.surface }
    }

    @ViewBuilder
    private func folderChip(
        title: String,
        count: Int,
        isSelected: Bool,
        isImmutable: Bool,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isImmutable {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? palette.primaryText : palette.tertiaryText)
            }
            .foregroundStyle(isSelected ? palette.primaryText : palette.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                Capsule(style: .continuous)
                    .fill(isSelected ? palette.quietUserBubble : palette.elevatedSurface)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected ? palette.strongHairline : palette.hairline,
                        lineWidth: contrast == .increased ? 1.25 : 0.75
                    )
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - File List (with iOS 27 .swipeActionsContainer())

    @ViewBuilder
    private func filesListContent(palette: RivetPalette) -> some View {
        let grouped = groupedVisibleFiles

        if grouped.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Files in Selection")
                        .font(.headline)
                        .foregroundStyle(palette.primaryText)
                    Text("Import an owned .ipa, .zip, .dylib, or .ips file into Originals/, or select a different workspace folder.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                    Button("Import Artifact…", action: onImportFile)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(contentPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
                .padding(contentPadding)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(grouped) { section in
                        folderSectionView(folder: section.folder, files: section.files, palette: palette)
                    }
                }
                .padding(contentPadding)
            }
            .swipeActionsContainer()
        }
    }

    @ViewBuilder
    private func folderSectionView(
        folder: WorkspaceFolder,
        files: [ProjectFileEntry],
        palette: RivetPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: ProjectFileRowView.iconForFolder(folder))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)

                Text(folder.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .accessibilityAddTraits(.isHeader)

                if folder == .originals {
                    Label("Immutable", systemImage: "lock.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.statusVerified)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background {
                            Capsule(style: .continuous)
                                .fill(palette.statusVerified.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        }
                }

                Spacer(minLength: 4)

                Text("\(files.count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background { palette.elevatedSurface.opacity(0.6) }

            Divider()
                .overlay { palette.hairline }

            ForEach(files) { file in
                ProjectFileRowView(
                    file: file,
                    palette: palette,
                    onInspect: { openFileInMatchingInspector(file) },
                    onOpenHex: { openFileInHexInspector(file) },
                    onAttachToChat: { attachFileToChat(file) }
                )

                if file.id != files.last?.id {
                    Divider()
                        .overlay { palette.hairline }
                }
            }
        }
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    // MARK: - Filtering & Inspector Routing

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
