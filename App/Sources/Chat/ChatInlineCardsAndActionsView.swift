import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Renders an inspectable inline card embedded in an assistant message (`SizeDeltaTableCard`,
/// `CompactDiffCard`, or `EvidenceLinkChip`) and routes taps directly to the matching inspector.
struct ChatInlineCardView: View {
    let appState: RivetAppState
    let card: ChatInlineCard
    let onBeforeNavigate: () -> Void

    var body: some View {
        switch card.kind {
        case .sizeComparison:
            sizeComparisonCard
        case .diff:
            compactDiffCard
        case .evidence, .diagnostic, .taskReceipt:
            EvidenceLinkChip(
                label: card.title,
                systemImage: chipSystemImage(for: card.kind),
                location: card.relativePath ?? card.summary,
                certainty: RivetDesignSystem.EvidenceCertainty.observed,
                detailSummary: card.summary
            ) {
                openCard()
            }
        }
    }

    @ViewBuilder
    private var sizeComparisonCard: some View {
        if let comparison = appState.workspaceStore.latestComparison {
            let rows = buildSizeDeltaRows(from: comparison)
            SizeDeltaTableCard(
                baselineLabel: comparison.baselineName,
                candidateLabel: comparison.candidateName,
                rows: rows
            ) { _ in
                onBeforeNavigate()
                appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
            }
        } else {
            EvidenceLinkChip(
                label: card.title,
                systemImage: "arrow.left.arrow.right",
                location: card.summary,
                certainty: RivetDesignSystem.EvidenceCertainty.observed
            ) {
                openCard()
            }
        }
    }

    @ViewBuilder
    private var compactDiffCard: some View {
        let targetPath = card.relativePath ?? card.title
        if let unifiedText = matchingUnifiedDiffText(for: targetPath) {
            let summary = CompactDiffSummary.fromUnifiedDiff(
                unifiedText,
                filePath: targetPath,
                maxPreviewLines: 14
            )
            CompactDiffCard(diff: summary) {
                onBeforeNavigate()
                appState.openInspector(.codeEditor(relativePath: targetPath))
            }
        } else {
            EvidenceLinkChip(
                label: card.title,
                systemImage: "chevron.left.forwardslash.chevron.right",
                location: card.summary,
                certainty: RivetDesignSystem.EvidenceCertainty.observed
            ) {
                onBeforeNavigate()
                appState.openInspector(.codeEditor(relativePath: targetPath))
            }
        }
    }

    // MARK: - Helpers

    private func buildSizeDeltaRows(from comparison: BuildComparisonReport) -> [SizeDeltaRow] {
        var rows: [SizeDeltaRow] = [
            SizeDeltaRow(
                id: "total-\(comparison.candidateDigest)",
                title: "Total Archive Size",
                subtitle: "\(comparison.matchedBinaryPairs) matched slice(s)",
                baselineCompressedBytes: Int64(clamping: comparison.sizeDelta.baselineCompressedBytes),
                candidateCompressedBytes: Int64(clamping: comparison.sizeDelta.candidateCompressedBytes),
                baselineExpandedBytes: Int64(clamping: comparison.sizeDelta.baselineExpandedBytes),
                candidateExpandedBytes: Int64(clamping: comparison.sizeDelta.candidateExpandedBytes),
                certainty: mapCertainty(comparison.sizeDelta.certainty)
            )
        ]

        let topSections = comparison.sectionDeltas
            .sorted { $0.deltaBytes.magnitude > $1.deltaBytes.magnitude }
            .prefix(2)
        for sec in topSections {
            rows.append(
                SizeDeltaRow(
                    id: "sec-\(sec.id)",
                    title: sec.qualifiedSectionName,
                    subtitle: "\(sec.binaryRelativePath) (\(sec.architecture))",
                    baselineExpandedBytes: Int64(clamping: sec.baselineBytes),
                    candidateExpandedBytes: Int64(clamping: sec.candidateBytes),
                    certainty: mapCertainty(sec.certainty)
                )
            )
        }

        let topResources = comparison.resourceDeltas
            .sorted { $0.expandedDeltaBytes.magnitude > $1.expandedDeltaBytes.magnitude }
            .prefix(2)
        for res in topResources {
            rows.append(
                SizeDeltaRow(
                    id: "res-\(res.id)",
                    title: (res.relativePath as NSString).lastPathComponent,
                    subtitle: res.relativePath,
                    baselineCompressedBytes: Int64(clamping: res.baselineCompressedBytes),
                    candidateCompressedBytes: Int64(clamping: res.candidateCompressedBytes),
                    baselineExpandedBytes: Int64(clamping: res.baselineExpandedBytes),
                    candidateExpandedBytes: Int64(clamping: res.candidateExpandedBytes),
                    certainty: mapCertainty(res.certainty)
                )
            )
        }
        return rows
    }

    private func mapCertainty(
        _ certainty: RivetAnalysis.EvidenceCertainty
    ) -> RivetDesignSystem.EvidenceCertainty {
        certainty == .observed ? .observed : .inferred
    }

    private func matchingUnifiedDiffText(for relativePath: String) -> String? {
        if let fix = appState.workspaceStore.atlasResult?.proposedFix,
           fix.relativePath == relativePath,
           !fix.diff.unifiedText.isEmpty {
            return fix.diff.unifiedText
        }
        if appState.inspectorViewModel.editorRelativePath == relativePath,
           let diff = appState.inspectorViewModel.editorDiff,
           !diff.unifiedText.isEmpty {
            return diff.unifiedText
        }
        return nil
    }

    private func chipSystemImage(for kind: InlineCardKind) -> String {
        switch kind {
        case .evidence: return "cpu"
        case .diff: return "chevron.left.forwardslash.chevron.right"
        case .sizeComparison: return "arrow.left.arrow.right"
        case .diagnostic: return "exclamationmark.triangle"
        case .taskReceipt: return "doc.text.magnifyingglass"
        }
    }

    private func openCard() {
        onBeforeNavigate()
        if card.kind == .sizeComparison {
            let id = card.evidenceID ?? appState.workspaceStore.latestComparison?.candidateDigest ?? card.id
            appState.openInspector(.comparison(comparisonID: id))
            return
        }
        if let path = card.relativePath {
            if path.hasPrefix("Source/") {
                appState.openInspector(.codeEditor(relativePath: path))
                return
            }
            if path.hasSuffix(".dylib") || path.hasSuffix(".bin") {
                appState.openInspector(.hexPatch(relativePath: path))
                return
            }
            if card.kind == .taskReceipt && card.title.localizedStandardContains("Report") {
                appState.openInspector(.report(reportID: card.id))
                return
            }
        }
        if let digest = card.evidenceID,
           appState.workspaceStore.originals.contains(where: { $0.digest == digest }) {
            appState.openInspector(.machO(artifactDigest: digest))
            return
        }
        if let comparison = appState.workspaceStore.latestComparison {
            appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
        } else {
            appState.presentedSheet = .activityCenter
        }
    }
}

/// Quick action strip surfaced beneath Atlas investigation replies (Keep Change, Restore,
/// Export Report, Open Comparison, and Pin Finding).
struct ChatQuickActionsBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let appState: RivetAppState
    let onBeforeNavigate: () -> Void
    let onPinFinding: () -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if let atlasResult = appState.workspaceStore.atlasResult {
                    actionChip(title: "Keep Change", systemImage: "checkmark.circle", palette: palette) {
                        keepAtlasChange(result: atlasResult)
                    }
                }

                actionChip(title: "Restore", systemImage: "arrow.uturn.backward", palette: palette) {
                    Task {
                        await appState.chatViewModel.restoreLastCheckpoint(
                            workspace: appState.workspaceStore,
                            inspector: appState.inspectorViewModel
                        )
                    }
                }

                actionChip(title: "Export Report", systemImage: "square.and.arrow.up", palette: palette) {
                    onBeforeNavigate()
                    appState.presentedSheet = .reportExport
                }

                if let comparison = appState.workspaceStore.latestComparison {
                    actionChip(title: "Open Comparison", systemImage: "arrow.left.arrow.right", palette: palette) {
                        onBeforeNavigate()
                        appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
                    }
                }

                actionChip(title: "Pin Finding", systemImage: "pin", palette: palette) {
                    onPinFinding()
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func actionChip(
        title: String,
        systemImage: String,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .rivetQuietChip()
        }
        .buttonStyle(.plain)
    }

    private func keepAtlasChange(result: AtlasInvestigationResult) {
        guard let layout = appState.workspaceStore.activeLayout() else { return }
        do {
            let updated = try AtlasInvestigationWorkflow().keepChange(workspace: layout, result: result)
            appState.workspaceStore.activeProject = updated
            appState.workspaceStore.upsertProjectInList(updated)
            appState.alertItem = AppAlertItem(
                title: "Change Kept",
                message: "Recorded active baseline/candidate digests and preserved working copy changes for \(updated.name).",
                nextAction: "Checkpoints remain available in Results for instant SHA-256 verified restore."
            )
        } catch {
            appState.alertItem = AppAlertItem(
                title: "Unable to Record Decision",
                message: error.localizedDescription
            )
        }
    }
}
