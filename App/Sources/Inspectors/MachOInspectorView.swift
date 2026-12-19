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

/// Tabbed Mach-O Workbench built on native `List(.insetGrouped)`, `.toolbarTitleMenu` slice selection,
/// native `.searchable` FTS5 indexing, and native Liquid Glass tab & toolbar controls.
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

    private var sliceSubtitle: String {
        if let binary = activeBinary, let slice = activeSlice {
            let name = (binary.relativePath as NSString).lastPathComponent
            return "\(name) · \(slice.architecture)"
        }
        if let inventory {
            return "\(inventory.artifactKind.rawValue) · \(inventory.binaries.count) binary(ies)"
        }
        return "Digest \(InspectorFormatting.shortDigest(artifactDigest))"
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        Group {
            if let inventory {
                List {
                    if let exportNotice {
                        smartDumpNoticeSection(exportNotice, palette: palette)
                    }

                    if !vm.evidenceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedTab == .overview {
                        MachOEvidenceSearchCard(
                            inspector: inspector,
                            artifactDigest: artifactDigest
                        ) { item in
                            inspectedCoordinate = item
                        }
                    }

                    if selectedTab == .overview {
                        MachOBundleMetadataHeader(inventory: inventory)

                        Section("Mach-O Binaries (\(inventory.binaries.count))") {
                            if inventory.binaries.isEmpty {
                                Text("No readable Mach-O binaries were discovered inside this artifact.")
                                    .font(.subheadline)
                                    .foregroundStyle(palette.secondaryText)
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
                    } else if let binary = activeBinary, let slice = activeSlice {
                        MachODeepTabsView(
                            tab: selectedTab,
                            inventory: inventory,
                            binary: binary,
                            slice: slice,
                            onInspectCoordinate: { item in inspectedCoordinate = item },
                            onViewRenderedSource: { sheet in renderedHeaderSheet = sheet }
                        )
                    } else {
                        Section {
                            ContentUnavailableView(
                                "No Mach-O Slice Available",
                                systemImage: "cpu",
                                description: Text("This artifact contains no readable Mach-O slices to inspect in the \(selectedTab.title) tab.")
                            )
                            .listRowBackground(Color.clear)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollEdgeEffectStyle(.soft, for: .all)
                .safeAreaInset(edge: .top, spacing: 0) {
                    tabPillStrip(palette: palette)
                }
            } else {
                ContentUnavailableView(
                    "Inventory Not Loaded",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("This artifact (\(InspectorFormatting.shortDigest(artifactDigest))) does not have a cached inventory in the active project yet.")
                )
            }
        }
        .navigationTitle(inventory?.artifactName ?? "Mach-O Inspector")
        .navigationSubtitle(sliceSubtitle)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $vm.evidenceSearchQuery,
            prompt: "Search symbols, strings, entitlements…"
        )
        .onSubmit(of: .search) {
            Task { await inspector.searchEvidence(artifactDigest: artifactDigest) }
        }
        .onChange(of: vm.evidenceSearchQuery) { _, newValue in
            if newValue.isEmpty {
                Task { await inspector.searchEvidence(artifactDigest: artifactDigest) }
            }
        }
        .toolbarTitleMenu {
            if let inventory, !inventory.binaries.isEmpty {
                Section("Target Binary") {
                    ForEach(inventory.binaries, id: \.relativePath) { binary in
                        Button {
                            selectedBinaryPath = binary.relativePath
                            selectedSliceIndex = 0
                        } label: {
                            if binary.relativePath == activeBinary?.relativePath {
                                Label(binary.relativePath, systemImage: "checkmark")
                            } else {
                                Text(verbatim: binary.relativePath)
                            }
                        }
                    }
                }

                if let binary = activeBinary, binary.slices.count > 1 {
                    Section("Architecture Slice") {
                        ForEach(Array(binary.slices.enumerated()), id: \.offset) { idx, slice in
                            Button {
                                selectedSliceIndex = idx
                            } label: {
                                if idx == selectedSliceIndex {
                                    Label(slice.architecture, systemImage: "checkmark")
                                } else {
                                    Text(slice.architecture)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("No Mach-O slices available")
            }
        }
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
                    Task {
                        await inspector.rebuildEvidenceIndex(artifactDigest: artifactDigest)
                        appState.showToast("Rebuilt FTS5 index")
                    }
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

    // MARK: - Native Tab Strip & Smart Dump Controls

    @ViewBuilder
    private func tabPillStrip(palette: RivetPalette) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(MachOInspectorTab.allCases) { tab in
                    if selectedTab == tab {
                        Button(tab.title) {
                            selectedTab = tab
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                        .controlSize(.small)
                    } else {
                        Button(tab.title) {
                            selectedTab = tab
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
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
    private func smartDumpNoticeSection(_ notice: SmartDumpExportNotice, palette: RivetPalette) -> some View {
        Section {
            HStack {
                Label("Smart Dump Exported (\(notice.profileTitle))", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.statusVerified)
                Spacer(minLength: 4)
                Button("Dismiss") {
                    exportNotice = nil
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
            InspectorKeyValueRow(label: "SKILL.md", value: notice.skillPath, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "manifest.json", value: notice.manifestPath, isTechnicalLTR: true)
            Button {
                InspectorFormatting.copyToPasteboard("\(notice.skillPath)\n\(notice.manifestPath)")
                appState.showToast("Copied Smart Dump paths")
            } label: {
                Label("Copy Paths", systemImage: "doc.on.doc")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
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
            appState.showToast("Exported \(label) Smart Dump")
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Smart Dump Failed",
                message: error.localizedDescription,
                nextAction: "Ensure this artifact is indexed in the active project and try again."
            )
        }
    }
}
