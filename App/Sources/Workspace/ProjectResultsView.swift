import RivetAnalysis
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Aggregates verified workspace outputs: Latest Build Comparison summary, Pinned Findings
/// (with iOS 27 `swipeActionsContainer()` swipe-to-unpin), SHA-256 verified Checkpoints with
/// 1-tap Restore, Exported Reports, and explicit zero-dependency Files Handoff packages for Vela.
struct ProjectResultsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var sectionSpacing: CGFloat = 16

    let appState: RivetAppState

    @State private var pendingRestoreCheckpoint: CheckpointRecord?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            LazyVStack(alignment: .leading, spacing: sectionSpacing) {
                latestComparisonSection(palette: palette)
                pinnedFindingsSection(palette: palette)
                checkpointsSection(palette: palette)
                ProjectResultsExportSections(appState: appState)
            }
            .padding(contentPadding)
        }
        .swipeActionsContainer()
        .background { palette.canvas }
        .confirmationDialog(
            "Restore Checkpoint?",
            item: $pendingRestoreCheckpoint,
            titleVisibility: .visible
        ) { checkpoint in
            Button("Restore '\(checkpoint.label)'", role: .destructive) {
                Task {
                    await appState.inspectorViewModel.restoreCheckpoint(checkpoint)
                    await appState.workspaceStore.refreshProjectFiles()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { checkpoint in
            Text("Rivet automatically creates a 'Before Restore' safety backup of Source/ first, then verifies byte-for-byte SHA-256 identity (\(checkpoint.treeSHA256.prefix(12))).")
        }
    }

    // MARK: - 1. Latest Build Comparison

    @ViewBuilder
    private func latestComparisonSection(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(title: "Latest Build Comparison", systemImage: "arrow.left.arrow.right", palette: palette)

            if let comparison = appState.workspaceStore.latestComparison {
                let totalRow = SizeDeltaRow(
                    id: "summary-\(comparison.candidateDigest)",
                    title: "Archive Total",
                    subtitle: "\(comparison.matchedBinaryPairs) matched slice(s) · \(comparison.sectionDeltas.count) section delta(s)",
                    baselineCompressedBytes: Int64(clamping: comparison.sizeDelta.baselineCompressedBytes),
                    candidateCompressedBytes: Int64(clamping: comparison.sizeDelta.candidateCompressedBytes),
                    baselineExpandedBytes: Int64(clamping: comparison.sizeDelta.baselineExpandedBytes),
                    candidateExpandedBytes: Int64(clamping: comparison.sizeDelta.candidateExpandedBytes),
                    certainty: mapCertainty(comparison.sizeDelta.certainty)
                )

                SizeDeltaTableCard(
                    baselineLabel: comparison.baselineName,
                    candidateLabel: comparison.candidateName,
                    rows: [totalRow]
                ) { _ in
                    appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No build comparison recorded for this workspace yet.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)

                    Button {
                        runComparison()
                    } label: {
                        Label("Compare Selected Builds", systemImage: "arrow.left.arrow.right")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
            }
        }
    }

    // MARK: - 2. Pinned Findings (Swipe-to-Unpin via .swipeActionsContainer)

    @ViewBuilder
    private func pinnedFindingsSection(palette: RivetPalette) -> some View {
        let findings = appState.workspaceStore.pinnedFindings

        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(title: "Pinned Findings (\(findings.count))", systemImage: "pin", palette: palette)

            if findings.isEmpty {
                emptySectionCard(
                    text: "Pin verified findings from chat replies or inspectors to keep key evidence anchored here.",
                    palette: palette
                )
            } else {
                ForEach(findings) { finding in
                    pinnedFindingRow(finding, palette: palette)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                appState.workspaceStore.unpinFinding(id: finding.id)
                            } label: {
                                Label("Unpin", systemImage: "pin.slash")
                            }
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedFindingRow(_ finding: PinnedFindingRecord, palette: RivetPalette) -> some View {
        Button {
            openPinnedFinding(finding)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(finding.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(finding.pinnedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryText)
                }

                Text(finding.summary)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if let coord = finding.coordinate {
                    Text(verbatim: coordinateLabel(coord))
                        .font(.caption2)
                        .foregroundStyle(palette.graphiteAccent)
                        .rivetTechnicalLTR()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. Checkpoints with Verified Restore

    @ViewBuilder
    private func checkpointsSection(palette: RivetPalette) -> some View {
        let checkpoints = appState.inspectorViewModel.checkpoints

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionHeader(title: "Checkpoints (\(checkpoints.count))", systemImage: "clock.arrow.circlepath", palette: palette)
                Spacer(minLength: 4)
                Button("Snapshot") {
                    Task {
                        await appState.inspectorViewModel.createCheckpoint(label: "Manual Snapshot")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let receipt = appState.inspectorViewModel.lastRestoreReceipt {
                HStack(spacing: 8) {
                    Image(systemName: receipt.isByteIdentical ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(receipt.isByteIdentical ? palette.statusVerified : palette.statusError)
                        .accessibilityHidden(true)
                    Text(
                        receipt.isByteIdentical
                            ? "Last restore verified byte-identical (SHA-256 \(receipt.restoredTreeSHA256.prefix(12)))."
                            : "Last restore verification mismatch."
                    )
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
            }

            if checkpoints.isEmpty {
                emptySectionCard(
                    text: "No checkpoints created yet. Rivet creates verified APFS checkpoints before any source edit.",
                    palette: palette
                )
            } else {
                ForEach(checkpoints) { record in
                    checkpointRow(record, palette: palette)
                }
            }
        }
    }

    @ViewBuilder
    private func checkpointRow(_ record: CheckpointRecord, palette: RivetPalette) -> some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let sizeString = Int64(clamping: record.logicalBytes).formatted(byteStyle)

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                checkpointMetadata(record, sizeString: sizeString, palette: palette)
                Spacer(minLength: 6)
                restoreButton(for: record)
            }
            VStack(alignment: .leading, spacing: 8) {
                checkpointMetadata(record, sizeString: sizeString, palette: palette)
                restoreButton(for: record)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func checkpointMetadata(_ record: CheckpointRecord, sizeString: String, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(record.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
            Text(verbatim: "SHA-256 \(record.treeSHA256.prefix(12)) · \(record.fileCount) file(s) · \(sizeString)")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .rivetTechnicalLTR()
            Text(record.createdAt, style: .relative)
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
        }
    }

    @ViewBuilder
    private func restoreButton(for record: CheckpointRecord) -> some View {
        Button {
            pendingRestoreCheckpoint = record
        } label: {
            Label("Restore", systemImage: "arrow.uturn.backward")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - Helpers & Actions

    @ViewBuilder
    private func sectionHeader(title: String, systemImage: String, palette: RivetPalette) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func emptySectionCard(text: String, palette: RivetPalette) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    private func mapCertainty(
        _ certainty: RivetAnalysis.EvidenceCertainty
    ) -> RivetDesignSystem.EvidenceCertainty {
        certainty == .observed ? .observed : .inferred
    }

    private func coordinateLabel(_ coord: EvidenceCoordinate) -> String {
        var parts = [coord.relativePath]
        if let arch = coord.architecture { parts.append(arch) }
        if let off = coord.fileOffset { parts.append("0x\(String(off, radix: 16))") }
        return parts.joined(separator: " · ")
    }

    private func openPinnedFinding(_ finding: PinnedFindingRecord) {
        if let coord = finding.coordinate {
            if coord.relativePath.hasPrefix("Source/") {
                appState.openInspector(.codeEditor(relativePath: coord.relativePath))
                return
            }
            if appState.workspaceStore.originals.contains(where: { $0.digest == coord.artifactDigest }) {
                appState.openInspector(.machO(artifactDigest: coord.artifactDigest))
                return
            }
        }
        if let comparison = appState.workspaceStore.latestComparison {
            appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
        }
    }

    private func runComparison() {
        Task {
            do {
                let report = try await appState.workspaceStore.compareSelectedBuilds()
                appState.openInspector(.comparison(comparisonID: report.candidateDigest))
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Comparison Unavailable",
                    message: error.localizedDescription
                )
            }
        }
    }
}
