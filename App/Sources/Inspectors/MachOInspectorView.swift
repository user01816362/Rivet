import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Horizontal workbench tabs for deep Mach-O static reverse-engineering.
enum MachOInspectorTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case overview
    case objc
    case swift
    case symbols
    case strings
    case deps
    case security

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Overview"
        case .objc: return "ObjC"
        case .swift: return "Swift"
        case .symbols: return "Symbols"
        case .strings: return "Strings"
        case .deps: return "Deps"
        case .security: return "Security"
        }
    }
}

/// Summary banner payload shown after exporting a Smart Dump tree.
private struct SmartDumpExportNotice: Equatable, Sendable {
    let profileTitle: String
    let skillPath: String
    let manifestPath: String
}

/// Tabbed Pocket-RE Mach-O Workbench for `workspaceStore.inventories[artifactDigest]` featuring
/// Overview, ObjC, Swift, Symbols, Strings, Deps, and Security tabs, true FTS5 pagination,
/// 1-tap Smart Dump export (`SKILL.md` + `manifest.json`), and unpacked IPA binary hex jumps.
struct MachOInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let artifactDigest: String

    @State private var selectedTab: MachOInspectorTab = .overview
    @State private var selectedBinaryPath: String = ""
    @State private var selectedSliceIndex: Int = 0
    @State private var inspectedCoordinate: InspectedCoordinateItem? = nil
    @State private var renderedHeaderSheet: RenderedHeaderSheetItem? = nil
    @State private var exportNotice: SmartDumpExportNotice? = nil
    @State private var isExportingSmartDump = false
    @State private var isResolvingHex = false

    init(appState: RivetAppState, artifactDigest: String) {
        self.appState = appState
        self.artifactDigest = artifactDigest
    }

    private var store: WorkspaceStore { appState.workspaceStore }
    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var inventory: ArtifactInventory? { store.inventories[artifactDigest] }

    private var activeBinary: MachOBinaryReport? {
        guard let binaries = inventory?.binaries, !binaries.isEmpty else { return nil }
        if !selectedBinaryPath.isEmpty,
           let matched = binaries.first(where: { $0.relativePath == selectedBinaryPath }) {
            return matched
        }
        return binaries.first
    }

    private var activeSlice: MachOSliceReport? {
        guard let slices = activeBinary?.slices, !slices.isEmpty else { return nil }
        let clamped = min(max(0, selectedSliceIndex), slices.count - 1)
        return slices[clamped]
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            tabPillStrip(palette: palette)
            Divider().overlay { palette.hairline }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let exportNotice {
                        smartDumpNoticeCard(exportNotice, palette: palette)
                    }

                    if let inventory {
                        if selectedTab == .overview {
                            overviewTabContent(inventory: inventory, palette: palette)
                        } else {
                            deepTabContent(inventory: inventory, palette: palette)
                        }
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
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle(inventory?.artifactName ?? "Mach-O Inspector")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                smartDumpMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await openUnpackedHex(binaryPath: activeBinary?.relativePath) }
                } label: {
                    Label("Hex", systemImage: "number.square")
                }
                .disabled(isResolvingHex || activeBinary == nil)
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
            selectedBinaryPath = inventory?.binaries.first?.relativePath ?? ""
            selectedSliceIndex = 0
            await inspector.searchEvidence(artifactDigest: artifactDigest)
        }
        .sheet(item: $inspectedCoordinate) { item in
            EvidenceCoordinateDetailSheet(item: item, appState: appState) {
                store.pinFinding(title: item.title, summary: item.detail, coordinate: item.coordinate)
            }
        }
        .sheet(item: $renderedHeaderSheet) { sheetItem in
            RenderedSourceHeaderSheet(item: sheetItem)
        }
    }

    // MARK: - Tab Bar & Smart Dump Menu

    @ViewBuilder
    private func tabPillStrip(palette: RivetPalette) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(MachOInspectorTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(tab.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? palette.canvas : palette.primaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(isSelected ? palette.graphiteAccent : palette.elevatedSurface)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .background { palette.surface }
    }

    @ViewBuilder
    private var smartDumpMenu: some View {
        Menu {
            Button {
                Task { await runSmartDump(profile: .quickTriage, label: "Quick Triage") }
            } label: {
                Label("Quick Triage", systemImage: "hare")
            }
            Button {
                Task { await runSmartDump(profile: .standard, label: "Standard") }
            } label: {
                Label("Standard", systemImage: "doc.text.magnifyingglass")
            }
            Button {
                Task { await runSmartDump(profile: .fullBundle, label: "Full Bundle") }
            } label: {
                Label("Full Bundle", systemImage: "archivebox")
            }
        } label: {
            if isExportingSmartDump {
                ProgressView().controlSize(.small)
            } else {
                Label("Smart Dump", systemImage: "square.stack.3d.down.right")
            }
        }
        .disabled(isExportingSmartDump || inventory == nil)
    }

    @ViewBuilder
    private func smartDumpNoticeCard(_ notice: SmartDumpExportNotice, palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Smart Dump Exported",
            subtitle: "Profile: \(notice.profileTitle)"
        ) {
            Button {
                exportNotice = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss export notice")
        } content: {
            InspectorKeyValueRow(label: "SKILL.md", value: notice.skillPath, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "manifest.json", value: notice.manifestPath, isTechnicalLTR: true)
            Button {
                InspectorFormatting.copyToPasteboard("\(notice.skillPath)\n\(notice.manifestPath)")
            } label: {
                Label("Copy Paths", systemImage: "doc.on.doc")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Overview & Deep Tab Content

    @ViewBuilder
    private func overviewTabContent(inventory: ArtifactInventory, palette: RivetPalette) -> some View {
        MachOBundleMetadataHeader(inventory: inventory)
        MachOEvidenceSearchCard(
            inspector: inspector,
            artifactDigest: artifactDigest
        ) { item in
            inspectedCoordinate = item
        }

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
                            Task { await openUnpackedHex(binaryPath: binary.relativePath) }
                        },
                        onInspectCoordinate: { item in
                            inspectedCoordinate = item
                        }
                    )
                }
            }
        }

        MachOBundleCompanionSections(inventory: inventory)
    }

    @ViewBuilder
    private func deepTabContent(inventory: ArtifactInventory, palette: RivetPalette) -> some View {
        if let binary = activeBinary, let slice = activeSlice {
            if inventory.binaries.count > 1 || binary.slices.count > 1 {
                targetSliceSelectorCard(inventory: inventory, binary: binary, palette: palette)
            }
            MachODeepTabsView(
                tab: selectedTab,
                inventory: inventory,
                binary: binary,
                slice: slice,
                onInspectCoordinate: { item in inspectedCoordinate = item },
                onViewRenderedSource: { sheet in renderedHeaderSheet = sheet }
            )
        } else {
            InspectorSectionCard(title: "No Mach-O Slice Available") {
                Text("This artifact contains no readable Mach-O slices to inspect in the \(selectedTab.title) tab.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func targetSliceSelectorCard(
        inventory: ArtifactInventory,
        binary: MachOBinaryReport,
        palette: RivetPalette
    ) -> some View {
        InspectorSectionCard(
            title: "Active Target Slice",
            subtitle: binary.relativePath
        ) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    binaryAndSlicePickers(inventory: inventory, binary: binary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    binaryAndSlicePickers(inventory: inventory, binary: binary)
                }
            }
        }
    }

    @ViewBuilder
    private func binaryAndSlicePickers(inventory: ArtifactInventory, binary: MachOBinaryReport) -> some View {
        if inventory.binaries.count > 1 {
            Menu {
                ForEach(inventory.binaries, id: \.relativePath) { item in
                    Button(item.relativePath) {
                        selectedBinaryPath = item.relativePath
                        selectedSliceIndex = 0
                    }
                }
            } label: {
                Label((binary.relativePath as NSString).lastPathComponent, systemImage: "cpu")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if binary.slices.count > 1 {
            Picker("Slice", selection: $selectedSliceIndex) {
                ForEach(Array(binary.slices.enumerated()), id: \.offset) { idx, sl in
                    Text(sl.architecture).tag(idx)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Actions

    private func openUnpackedHex(binaryPath: String?) async {
        guard let targetBinary = binaryPath ?? inventory?.binaries.first?.relativePath else {
            appState.alertItem = AppAlertItem(
                title: "No Unpacked Binary Available",
                message: "This artifact has no parsed Mach-O binary available for hex inspection.",
                nextAction: "Inspect a Mach-O slice or .ipa containing an app executable."
            )
            return
        }
        isResolvingHex = true
        defer { isResolvingHex = false }

        let opened = await InspectorFormatting.resolveAndOpenHex(
            appState: appState,
            artifactDigest: artifactDigest,
            binaryRelativePath: targetBinary,
            fileOffset: nil,
            vmAddress: nil,
            includeARM64: true
        )
        if !opened {
            appState.alertItem = AppAlertItem(
                title: "Unable to Unpack Binary",
                message: "Could not unpack '\(targetBinary)' for direct hex inspection. Raw compressed .ipa archives are never silently opened as Mach-O bytes.",
                nextAction: "Verify the archive contains an unencrypted Mach-O executable and try again."
            )
        }
    }

    private func runSmartDump(profile: DumpProfile, label: String) async {
        isExportingSmartDump = true
        defer { isExportingSmartDump = false }
        do {
            let receipt = try await store.exportSmartDumpTree(for: artifactDigest, profile: profile)
            exportNotice = SmartDumpExportNotice(
                profileTitle: label,
                skillPath: receipt.skillMarkdownURL.path,
                manifestPath: receipt.manifestURL.path
            )
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Smart Dump Failed",
                message: error.localizedDescription,
                nextAction: "Ensure this artifact is indexed in the active project and try again."
            )
        }
    }
}
