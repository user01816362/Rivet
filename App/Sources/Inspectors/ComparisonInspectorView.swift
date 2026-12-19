import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Hero-delta side-by-side build comparison inspector built on native `List(.insetGrouped)`.
struct ComparisonInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var selectedTab: ComparisonInspectorTab = .sizes
    @State private var selectedCategoryDetail: CategoryComparisonDetail? = nil
    @State private var inspectedCoordinate: InspectedCoordinateItem? = nil
    @State private var isRunningComparison = false
    @State private var isMetadataExpanded = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var store: WorkspaceStore {
        appState.workspaceStore
    }

    private var comparisonSubtitle: String {
        guard let report = store.latestComparison else {
            return "Select two builds"
        }
        return "\(report.baselineName) → \(report.candidateName)"
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if let report = store.latestComparison {
                comparisonList(report: report, palette: palette)
            } else {
                ContentUnavailableView {
                    Label("No Comparison Yet", systemImage: "arrow.left.arrow.right")
                } description: {
                    Text("Import two owned archives (baseline and candidate) to measure compressed and expanded deltas across matched slices.")
                } actions: {
                    Button {
                        Task { await runComparison() }
                    } label: {
                        if isRunningComparison {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Compare Builds", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .disabled(isRunningComparison)
                }
            }
        }
        .navigationTitle("Build Comparison")
        .navigationSubtitle(comparisonSubtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await runComparison() }
                } label: {
                    if isRunningComparison {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Compare", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(isRunningComparison)
            }

            if let report = store.latestComparison {
                ToolbarOverflowMenu {
                    Button {
                        pinComparisonFinding(report)
                    } label: {
                        Label("Pin Finding", systemImage: "pin")
                    }
                    Button {
                        openCodeEditor()
                    } label: {
                        Label("Open Code Editor", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    Button {
                        appState.presentedSheet = .reportExport
                    } label: {
                        Label("Export Report", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button {
                        appState.openInspector(.machO(artifactDigest: report.baselineDigest))
                    } label: {
                        Label("Inspect Baseline Mach-O", systemImage: "cpu")
                    }
                    Button {
                        appState.openInspector(.machO(artifactDigest: report.candidateDigest))
                    } label: {
                        Label("Inspect Candidate Mach-O", systemImage: "cpu")
                    }
                }
            }
        }
        .sheet(item: $selectedCategoryDetail) { detail in
            CategoryComparisonSheet(detail: detail) { digest in
                appState.openInspector(.machO(artifactDigest: digest))
            }
        }
        .sheet(item: $inspectedCoordinate) { item in
            EvidenceCoordinateDetailSheet(item: item, appState: appState) {
                store.pinFinding(title: item.title, summary: item.detail, coordinate: item.coordinate)
                appState.showToast("Pinned finding to Results")
            }
        }
    }

    // MARK: - Native Inset Grouped List

    @ViewBuilder
    private func comparisonList(report: BuildComparisonReport, palette: RivetPalette) -> some View {
        let baseInventory = store.inventories[report.baselineDigest]
        let candInventory = store.inventories[report.candidateDigest]
        let sizeRows = buildSizeDeltaRows(
            report: report,
            baseline: baseInventory,
            candidate: candInventory
        )

        List {
            Section {
                heroDeltaMetrics(report: report, palette: palette)

                if !sizeRows.isEmpty {
                    ComparisonCategoryGrowthBar(rows: sizeRows)
                }

                Picker("Comparison Section", selection: $selectedTab) {
                    ForEach(ComparisonInspectorTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            }

            if selectedTab == .sizes && !sizeRows.isEmpty {
                Section("Category Breakdown") {
                    ForEach(sizeRows) { row in
                        categoryDeltaRow(
                            row: row,
                            report: report,
                            baseInventory: baseInventory,
                            candInventory: candInventory,
                            palette: palette
                        )
                    }
                }
            }

            ComparisonSectionsBlock(report: report, tab: selectedTab) { item in
                inspectedCoordinate = item
            }

            Section {
                DisclosureGroup("Build Metadata", isExpanded: $isMetadataExpanded) {
                    InspectorKeyValueRow(label: "Parser Version", value: report.parserVersion, isTechnicalLTR: true)
                    InspectorKeyValueRow(
                        label: "Baseline SHA-256",
                        value: InspectorFormatting.shortDigest(report.baselineDigest, prefixLength: 16),
                        isTechnicalLTR: true
                    )
                    InspectorKeyValueRow(
                        label: "Candidate SHA-256",
                        value: InspectorFormatting.shortDigest(report.candidateDigest, prefixLength: 16),
                        isTechnicalLTR: true
                    )
                }
                .tint(palette.accent)
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @ViewBuilder
    private func heroDeltaMetrics(report: BuildComparisonReport, palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                deltaMetricColumn(
                    title: "Expanded Delta",
                    baselineBytes: report.sizeDelta.baselineExpandedBytes,
                    candidateBytes: report.sizeDelta.candidateExpandedBytes,
                    deltaBytes: report.sizeDelta.expandedDeltaBytes,
                    palette: palette
                )
                Divider()
                deltaMetricColumn(
                    title: "Compressed Delta",
                    baselineBytes: report.sizeDelta.baselineCompressedBytes,
                    candidateBytes: report.sizeDelta.candidateCompressedBytes,
                    deltaBytes: report.sizeDelta.compressedDeltaBytes,
                    palette: palette
                )
            }
            VStack(alignment: .leading, spacing: 12) {
                deltaMetricColumn(
                    title: "Expanded Delta",
                    baselineBytes: report.sizeDelta.baselineExpandedBytes,
                    candidateBytes: report.sizeDelta.candidateExpandedBytes,
                    deltaBytes: report.sizeDelta.expandedDeltaBytes,
                    palette: palette
                )
                Divider()
                deltaMetricColumn(
                    title: "Compressed Delta",
                    baselineBytes: report.sizeDelta.baselineCompressedBytes,
                    candidateBytes: report.sizeDelta.candidateCompressedBytes,
                    deltaBytes: report.sizeDelta.compressedDeltaBytes,
                    palette: palette
                )
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func deltaMetricColumn(
        title: String,
        baselineBytes: UInt64,
        candidateBytes: UInt64,
        deltaBytes: Int64,
        palette: RivetPalette
    ) -> some View {
        let deltaTint: Color = deltaBytes > 0
            ? palette.statusWarning
            : (deltaBytes < 0 ? palette.statusVerified : palette.secondaryText)

        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(palette.secondaryText)
            Text(verbatim: InspectorFormatting.formatSignedBytes(deltaBytes, locale: locale))
                .font(.title2.bold())
                .monospacedDigit()
                .foregroundStyle(deltaTint)
            Text(
                verbatim: "\(InspectorFormatting.formatBytes(baselineBytes, locale: locale)) → \(InspectorFormatting.formatBytes(candidateBytes, locale: locale))"
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(palette.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func categoryDeltaRow(
        row: SizeDeltaRow,
        report: BuildComparisonReport,
        baseInventory: ArtifactInventory?,
        candInventory: ArtifactInventory?,
        palette: RivetPalette
    ) -> some View {
        let delta = row.expandedDeltaBytes
        let tint: Color = delta > 0 ? palette.statusWarning : (delta < 0 ? palette.statusVerified : palette.secondaryText)

        Button {
            if let category = ResourceCategory(rawValue: row.id) {
                selectedCategoryDetail = CategoryComparisonDetail(
                    category: category,
                    baselineName: report.baselineName,
                    candidateName: report.candidateName,
                    baselineDigest: report.baselineDigest,
                    candidateDigest: report.candidateDigest,
                    resourceDeltas: report.resourceDeltas.filter { $0.category == category },
                    baselineEntries: baseInventory?.entries.filter { $0.category == category } ?? [],
                    candidateEntries: candInventory?.entries.filter { $0.category == category } ?? []
                )
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    if let subtitle = row.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Text(
                        verbatim: "\(InspectorFormatting.formatBytes(UInt64(max(0, row.baselineExpandedBytes)), locale: locale)) → \(InspectorFormatting.formatBytes(UInt64(max(0, row.candidateExpandedBytes)), locale: locale))"
                    )
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)
                }

                Spacer(minLength: 8)

                InspectorBadgePill(
                    text: InspectorFormatting.formatSignedBytes(delta, locale: locale),
                    tint: tint
                )
                Image(systemName: "chevron.forward")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .tint(palette.primaryText)
    }

    // MARK: - Helpers & Actions

    private func buildSizeDeltaRows(
        report: BuildComparisonReport,
        baseline: ArtifactInventory?,
        candidate: ArtifactInventory?
    ) -> [SizeDeltaRow] {
        let baseByCat = Dictionary(uniqueKeysWithValues: (baseline?.resourceBreakdown ?? []).map { ($0.category, $0) })
        let candByCat = Dictionary(uniqueKeysWithValues: (candidate?.resourceBreakdown ?? []).map { ($0.category, $0) })

        let orderedCategories: [ResourceCategory] = [
            .assetsAndResources,
            .frameworks,
            .executables,
            .localizations,
            .metadata,
            .extensions,
            .other
        ]

        var rows: [SizeDeltaRow] = []
        for category in orderedCategories {
            let baseSummary = baseByCat[category]
            let candSummary = candByCat[category]
            let deltaCount = report.resourceDeltas.filter { $0.category == category }.count

            let baseExp = baseSummary?.expandedBytes ?? 0
            let candExp = candSummary?.expandedBytes ?? 0
            let baseComp = baseSummary?.compressedBytes ?? 0
            let candComp = candSummary?.compressedBytes ?? 0

            if baseExp == 0 && candExp == 0 && baseComp == 0 && candComp == 0 && deltaCount == 0 {
                continue
            }

            let subtitle: String? = deltaCount > 0 ? "\(deltaCount) changed file(s)" : "Unchanged"
            rows.append(
                SizeDeltaRow(
                    id: category.rawValue,
                    title: InspectorFormatting.categoryTitle(category),
                    subtitle: subtitle,
                    baselineCompressedBytes: Int64(clamping: baseComp),
                    candidateCompressedBytes: Int64(clamping: candComp),
                    baselineExpandedBytes: Int64(clamping: baseExp),
                    candidateExpandedBytes: Int64(clamping: candExp),
                    certainty: RivetDesignSystem.EvidenceCertainty.observed
                )
            )
        }
        return rows
    }

    private func pinComparisonFinding(_ report: BuildComparisonReport) {
        let expText = InspectorFormatting.formatSignedBytes(report.sizeDelta.expandedDeltaBytes, locale: locale)
        let compText = InspectorFormatting.formatSignedBytes(report.sizeDelta.compressedDeltaBytes, locale: locale)
        let coord = report.resourceDeltas.first?.candidateCoordinate
            ?? report.sectionDeltas.first?.candidateCoordinate
            ?? EvidenceCoordinate(
                artifactDigest: report.candidateDigest,
                relativePath: report.candidateName,
                certainty: RivetAnalysis.EvidenceCertainty.observed
            )
        store.pinFinding(
            title: "\(report.baselineName) → \(report.candidateName) (\(expText) expanded)",
            summary: "Observed delta: Expanded \(expText), Compressed \(compText). \(report.resourceDeltas.count) resource delta(s), \(report.sectionDeltas.count) section delta(s).",
            coordinate: coord
        )
        appState.showToast("Pinned comparison summary")
    }

    private func openCodeEditor() {
        let currentPath = appState.inspectorViewModel.editorRelativePath
        if !currentPath.isEmpty {
            appState.openInspector(.codeEditor(relativePath: currentPath))
            return
        }
        let firstSource = store.projectFiles.first(where: { $0.folder == .source && !$0.isDirectory })?.relativePath
            ?? "Source/Sources/AtlasCore/AtlasConfig.swift"
        appState.openInspector(.codeEditor(relativePath: firstSource))
    }

    private func runComparison() async {
        isRunningComparison = true
        defer { isRunningComparison = false }
        do {
            _ = try await store.compareSelectedBuilds()
            appState.showToast("Updated build comparison")
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Comparison Unavailable",
                message: error.localizedDescription,
                nextAction: "Import at least two owned archives in Files before comparing."
            )
        }
    }
}
