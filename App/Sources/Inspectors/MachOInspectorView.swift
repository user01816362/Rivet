import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Full smart-dump inspector for `workspaceStore.inventories[artifactDigest]` featuring
/// bundle hierarchy, separate `PlugIns/*.appex` extensions, live FTS5 / JSONL search,
/// privacy manifests, and expandable Mach-O slice inspection.
struct MachOInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let artifactDigest: String

    @State private var inspectedCoordinate: InspectedCoordinateItem? = nil

    init(appState: RivetAppState, artifactDigest: String) {
        self.appState = appState
        self.artifactDigest = artifactDigest
    }

    private var store: WorkspaceStore { appState.workspaceStore }
    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var inventory: ArtifactInventory? { store.inventories[artifactDigest] }
    private var originalRecord: OriginalArtifactRecord? {
        store.originals.first { $0.digest == artifactDigest }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let inventory {
                    MachOBundleMetadataHeader(inventory: inventory)
                    evidenceSearchSection(palette: palette)
                    machOBinariesSection(inventory: inventory, palette: palette)
                    MachOBundleCompanionSections(inventory: inventory)
                } else {
                    InspectorSectionCard(
                        title: "Inventory Not Loaded",
                        subtitle: "Digest \(InspectorFormatting.shortDigest(artifactDigest))"
                    ) {
                        Text("This artifact does not have a cached inventory in the active project yet.")
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle(inventory?.artifactName ?? "Mach-O Inspector")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    openHexViewer(preferredBinaryPath: nil)
                } label: {
                    Label("Hex", systemImage: "number.square")
                }
                .disabled(originalRecord == nil)
            }
            ToolbarOverflowMenu {
                Button {
                    Task { await inspector.rebuildEvidenceIndex(artifactDigest: artifactDigest) }
                } label: {
                    Label("Rebuild FTS5 Index", systemImage: "arrow.clockwise")
                }
                Button {
                    appState.presentedSheet = .reportExport
                } label: {
                    Label("Export Report", systemImage: "square.and.arrow.up")
                }
            }
        }
        .task(id: artifactDigest) {
            await inspector.searchEvidence(artifactDigest: artifactDigest)
        }
        .sheet(item: $inspectedCoordinate) { item in
            EvidenceCoordinateDetailSheet(item: item) {
                store.pinFinding(title: item.title, summary: item.detail, coordinate: item.coordinate)
            }
        }
    }

    @ViewBuilder
    private func evidenceSearchSection(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector

        InspectorSectionCard(
            title: "Evidence Search",
            subtitle: "\(vm.evidenceTotalMatches) match(es)"
        ) {
            InspectorBadgePill(
                text: vm.evidenceUsedFallback ? "JSONL Streaming Fallback" : "SQLite FTS5",
                tint: vm.evidenceUsedFallback ? palette.statusWarning : palette.statusVerified,
                systemImage: vm.evidenceUsedFallback ? "doc.plaintext" : "cylinder.split.1x2"
            )
        } content: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
                TextField("Search symbols, strings, sections, plists…", text: $vm.evidenceSearchQuery)
                    .font(.footnote)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await inspector.searchEvidence(artifactDigest: artifactDigest) }
                    }
                if !vm.evidenceSearchQuery.isEmpty {
                    Button {
                        vm.evidenceSearchQuery = ""
                        Task { await inspector.searchEvidence(artifactDigest: artifactDigest) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
                Button("Search") {
                    Task { await inspector.searchEvidence(artifactDigest: artifactDigest) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.elevatedSurface)
            }

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    scopeChip(title: "All", isSelected: !vm.evidenceSearchFilterByScope, palette: palette) {
                        vm.evidenceSearchFilterByScope = false
                        Task { await inspector.searchEvidence(artifactDigest: artifactDigest, useScopeFilter: false) }
                    }
                    ForEach(EvidenceScope.allCases, id: \.self) { scope in
                        let selected = vm.evidenceSearchFilterByScope && vm.evidenceSearchScope == scope
                        scopeChip(title: scopeLabel(scope), isSelected: selected, palette: palette) {
                            vm.evidenceSearchScope = scope
                            vm.evidenceSearchFilterByScope = true
                            Task { await inspector.searchEvidence(artifactDigest: artifactDigest, useScopeFilter: true) }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            if vm.evidenceSearchResults.isEmpty {
                Text("No indexed evidence records match the current filter.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(vm.evidenceSearchResults.prefix(30)) { record in
                    Button {
                        inspectedCoordinate = InspectedCoordinateItem(
                            id: record.id,
                            title: record.title,
                            detail: "[\(record.scope.rawValue)] \(record.body)",
                            coordinate: record.coordinate
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                InspectorBadgePill(text: record.scope.rawValue.capitalized, tint: palette.graphiteAccent)
                                Text(verbatim: record.title)
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.forward")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryText)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: InspectorFormatting.coordinateSummary(record.coordinate))
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .rivetTechnicalLTR()
                        }
                        .padding(.vertical, 3)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)

                    if record.id != vm.evidenceSearchResults.prefix(30).last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func scopeChip(title: String, isSelected: Bool, palette: RivetPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? palette.canvas : palette.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    Capsule(style: .continuous)
                        .fill(isSelected ? palette.graphiteAccent : palette.elevatedSurface)
                }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func machOBinariesSection(inventory: ArtifactInventory, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mach-O Binaries (\(inventory.binaries.count))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)

            if inventory.binaries.isEmpty {
                InspectorSectionCard(title: "No Mach-O Slices Parsed") {
                    Text("No readable Mach-O binaries were discovered inside this artifact.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            } else {
                ForEach(inventory.binaries, id: \.relativePath) { binary in
                    MachOBinaryDisclosureCard(
                        binary: binary,
                        onOpenHexViewer: {
                            openHexViewer(preferredBinaryPath: binary.relativePath)
                        },
                        onInspectCoordinate: { item in
                            inspectedCoordinate = item
                        }
                    )
                }
            }
        }
    }

    private func openHexViewer(preferredBinaryPath: String?) {
        if let preferred = preferredBinaryPath,
           let layout = store.activeLayout(),
           let candidateURL = try? SafePath.resolve(relativePath: preferred, inside: layout.rootURL),
           FileManager.default.fileExists(atPath: candidateURL.path) {
            appState.openInspector(.hexPatch(relativePath: preferred))
            return
        }
        if let origPath = originalRecord?.relativePath {
            appState.openInspector(.hexPatch(relativePath: origPath))
        }
    }

    private func scopeLabel(_ scope: EvidenceScope) -> String {
        switch scope {
        case .symbol: return "Symbols"
        case .string: return "Strings"
        case .section: return "Sections"
        case .dependency: return "Dependencies"
        case .entitlement: return "Entitlements"
        case .resource: return "Resources"
        case .plist: return "Plist"
        case .localization: return "Localizations"
        }
    }
}
