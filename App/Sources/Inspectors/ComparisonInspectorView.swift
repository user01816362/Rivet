import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Side-by-side build comparison inspector for `workspaceStore.latestComparison`.
struct ComparisonInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var selectedTab: ComparisonInspectorTab = .sizes
    @State private var selectedCategoryDetail: CategoryComparisonDetail? = nil
    @State private var inspectedCoordinate: InspectedCoordinateItem? = nil
    @State private var isRunningComparison = false
    @State private var statusBanner: String? = nil

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var store: WorkspaceStore {
        appState.workspaceStore
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .foregroundStyle(palette.statusVerified)
                            .accessibilityHidden(true)
                        Text(statusBanner)
                            .font(.caption)
                            .foregroundStyle(palette.primaryText)
                        Spacer(minLength: 4)
                    }
                    .padding(10)
                    .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
                }

                if let report = store.latestComparison {
                    comparisonContent(report: report, palette: palette)
                } else {
                    emptyComparisonState(palette: palette)
                }
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle("Build Comparison")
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
                statusBanner = "Pinned '\(item.title)' to Results."
            }
        }
    }

    @ViewBuilder
    private func comparisonContent(report: BuildComparisonReport, palette: RivetPalette) -> some View {
        let baseInventory = store.inventories[report.baselineDigest]
        let candInventory = store.inventories[report.candidateDigest]

        // Header summary & digests
        InspectorSectionCard(
            title: "\(report.baselineName) → \(report.candidateName)",
            subtitle: "Parser \(report.parserVersion)"
        ) {
            InspectorBadgePill(
                text: "Observed",
                tint: palette.statusVerified,
                systemImage: "checkmark.seal"
            )
        } content: {
            InspectorKeyValueRow(
                label: "Baseline SHA-256",
                value: InspectorFormatting.shortDigest(report.baselineDigest),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(
                label: "Candidate SHA-256",
                value: InspectorFormatting.shortDigest(report.candidateDigest),
                isTechnicalLTR: true
            )
        }

        // Separate Compressed vs Expanded total size delta cards
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                totalSizeDeltaCard(
                    title: "Compressed Size",
                    baselineBytes: report.sizeDelta.baselineCompressedBytes,
                    candidateBytes: report.sizeDelta.candidateCompressedBytes,
                    deltaBytes: report.sizeDelta.compressedDeltaBytes,
                    certainty: report.sizeDelta.certainty,
                    palette: palette
                )
                totalSizeDeltaCard(
                    title: "Expanded Size",
                    baselineBytes: report.sizeDelta.baselineExpandedBytes,
                    candidateBytes: report.sizeDelta.candidateExpandedBytes,
                    deltaBytes: report.sizeDelta.expandedDeltaBytes,
                    certainty: report.sizeDelta.certainty,
                    palette: palette
                )
            }
            VStack(spacing: 12) {
                totalSizeDeltaCard(
                    title: "Compressed Size",
                    baselineBytes: report.sizeDelta.baselineCompressedBytes,
                    candidateBytes: report.sizeDelta.candidateCompressedBytes,
                    deltaBytes: report.sizeDelta.compressedDeltaBytes,
                    certainty: report.sizeDelta.certainty,
                    palette: palette
                )
                totalSizeDeltaCard(
                    title: "Expanded Size",
                    baselineBytes: report.sizeDelta.baselineExpandedBytes,
                    candidateBytes: report.sizeDelta.candidateExpandedBytes,
                    deltaBytes: report.sizeDelta.expandedDeltaBytes,
                    certainty: report.sizeDelta.certainty,
                    palette: palette
                )
            }
        }

        // Quick action bar
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                quickActionButtons(report: report, palette: palette)
            }
            VStack(spacing: 8) {
                quickActionButtons(report: report, palette: palette)
            }
        }

        // Segmented comparison tabs (Sizes · ObjC & Swift APIs · Dependencies · Plist & Hardening)
        ComparisonTabPillStrip(report: report, selectedTab: $selectedTab)

        if selectedTab == .sizes {
            let rows = buildSizeDeltaRows(
                report: report,
                baseline: baseInventory,
                candidate: candInventory
            )
            if !rows.isEmpty {
                ComparisonCategoryGrowthBar(rows: rows)

                SizeDeltaTableCard(
                    baselineLabel: report.baselineName,
                    candidateLabel: report.candidateName,
                    rows: rows
                ) { selectedRow in
                    if let category = ResourceCategory(rawValue: selectedRow.id) {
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
                }
            }
        }

        ComparisonSectionsBlock(report: report, tab: selectedTab) { item in
            inspectedCoordinate = item
        }
    }

    @ViewBuilder
    private func totalSizeDeltaCard(
        title: String,
        baselineBytes: UInt64,
        candidateBytes: UInt64,
        deltaBytes: Int64,
        certainty: RivetAnalysis.EvidenceCertainty,
        palette: RivetPalette
    ) -> some View {
        let deltaTint: Color = deltaBytes > 0
            ? palette.statusWarning
            : (deltaBytes < 0 ? palette.statusVerified : palette.secondaryText)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: certainty == .observed ? "Observed" : "Inferred",
                    tint: certainty == .observed ? palette.statusVerified : palette.statusWarning,
                    systemImage: certainty == .observed ? "checkmark.seal" : "questionmark.circle"
                )
            }

            Text(verbatim: InspectorFormatting.formatSignedBytes(deltaBytes, locale: locale))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(deltaTint)

            Text(
                verbatim: "\(InspectorFormatting.formatBytes(baselineBytes, locale: locale)) → \(InspectorFormatting.formatBytes(candidateBytes, locale: locale))"
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(palette.primaryText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func quickActionButtons(report: BuildComparisonReport, palette: RivetPalette) -> some View {
        Button {
            pinComparisonFinding(report)
        } label: {
            Label("Pin Finding", systemImage: "pin")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            openCodeEditor()
        } label: {
            Label("Open Code Editor", systemImage: "chevron.left.forwardslash.chevron.right")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            appState.presentedSheet = .reportExport
        } label: {
            Label("Export Report", systemImage: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func emptyComparisonState(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "No Comparison Computed Yet",
            subtitle: "Import two owned archives (baseline and candidate) to measure deltas."
        ) {
            Text("Rivet compares compressed and expanded bytes separately, matches binaries by (path, architecture), and flags ambiguous pairings.")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)

            Button {
                Task { await runComparison() }
            } label: {
                Label("Compare Selected Builds", systemImage: "arrow.left.arrow.right")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.graphiteAccent)
            .disabled(isRunningComparison)
        }
    }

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
        statusBanner = "Pinned comparison summary to Results."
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
            statusBanner = "Updated build comparison."
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Comparison Unavailable",
                message: error.localizedDescription,
                nextAction: "Import at least two owned archives in Files before comparing."
            )
        }
    }
}
