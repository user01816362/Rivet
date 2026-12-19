import RivetAnalysis
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Native inset-grouped aggregation of verified workspace outputs: Latest Comparison,
/// Pinned Findings (with native swipe-to-unpin), human-readable Checkpoints with 1-tap
/// verified Restore confirmation, Exported Reports, and explicit Files Handoff to Vela.
struct ProjectResultsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var pendingRestoreCheckpoint: CheckpointRecord?

    private var hasAnyResults: Bool {
        let store = appState.workspaceStore
        return store.latestComparison != nil
            || !store.pinnedFindings.isEmpty
            || !appState.inspectorViewModel.checkpoints.isEmpty
            || !store.exportedReports.isEmpty
            || !store.handoffReceipts.isEmpty
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if !hasAnyResults {
                ContentUnavailableView {
                    Label("No Results Yet", systemImage: "chart.bar.doc.horizontal")
                } description: {
                    Text("Compare builds, pin verified findings, snapshot checkpoints, or export reports to see them here.")
                } actions: {
                    Button("Compare Builds", action: runComparison)
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                }
            } else {
                List {
                    latestComparisonSection(palette: palette)
                    pinnedFindingsSection(palette: palette)
                    checkpointsSection(palette: palette)
                    ProjectResultsExportSections(appState: appState)
                }
                .listStyle(.insetGrouped)
            }
        }
        .confirmationDialog(
            "Restore Checkpoint?",
            item: $pendingRestoreCheckpoint,
            titleVisibility: .visible
        ) { checkpoint in
            Button("Restore '\(checkpoint.label)'", role: .destructive) {
                Task {
                    await appState.inspectorViewModel.restoreCheckpoint(checkpoint)
                    await appState.workspaceStore.refreshProjectFiles()
                    appState.showToast("Restored '\(checkpoint.label)'", systemImage: "arrow.uturn.backward.circle.fill")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Rivet creates a 'Before Restore' safety backup of Source/ first, then verifies byte-for-byte SHA-256 identity before completing the restore.")
        }
    }

    // MARK: - 1. Latest Comparison

    @ViewBuilder
    private func latestComparisonSection(palette: RivetPalette) -> some View {
        Section("Latest Comparison") {
            if let comparison = appState.workspaceStore.latestComparison {
                let delta = Int64(clamping: comparison.sizeDelta.expandedDeltaBytes)
                let deltaTint = deltaColor(delta, palette: palette)
                let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
                let baseText = Int64(clamping: comparison.sizeDelta.baselineExpandedBytes).formatted(byteStyle)
                let candText = Int64(clamping: comparison.sizeDelta.candidateExpandedBytes).formatted(byteStyle)

                Button {
                    appState.openInspector(.comparison(comparisonID: comparison.candidateDigest))
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.left.arrow.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(comparison.baselineName) → \(comparison.candidateName)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)

                            Text(verbatim: "\(baseText) → \(candText)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(palette.secondaryText)

                            Text("\(comparison.matchedBinaryPairs) matched slice(s) · \(comparison.sectionDeltas.count) section delta(s)")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }

                        Spacer(minLength: 6)

                        Text(verbatim: formattedSignedBytes(delta))
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(deltaTint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(deltaTint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            }

                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                    .contentShape(.rect)
                }
                .tint(palette.primaryText)
            } else {
                Button(action: runComparison) {
                    Label {
                        Text("Compare Selected Builds")
                            .foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: "arrow.left.arrow.right")
                            .foregroundStyle(palette.accent)
                    }
                }
            }
        }
    }

    // MARK: - 2. Pinned Findings

    @ViewBuilder
    private func pinnedFindingsSection(palette: RivetPalette) -> some View {
        let findings = appState.workspaceStore.pinnedFindings

        Section("Pinned Findings") {
            if findings.isEmpty {
                Text("Pin verified findings from chat replies or inspectors to keep key evidence anchored here.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(findings) { finding in
                    Button {
                        openPinnedFinding(finding)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: "pin.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .accessibilityHidden(true)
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
                                .lineLimit(3)

                            if let coord = finding.coordinate {
                                Text(verbatim: coordinateLabel(coord))
                                    .font(.caption2)
                                    .foregroundStyle(palette.accent)
                                    .rivetTechnicalLTR()
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(.rect)
                    }
                    .tint(palette.primaryText)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            appState.workspaceStore.unpinFinding(id: finding.id)
                            appState.showToast("Finding unpinned", systemImage: "pin.slash")
                        } label: {
                            Label("Unpin", systemImage: "pin.slash")
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Checkpoints

    @ViewBuilder
    private func checkpointsSection(palette: RivetPalette) -> some View {
        let checkpoints = appState.inspectorViewModel.checkpoints

        Section("Checkpoints") {
            if let receipt = appState.inspectorViewModel.lastRestoreReceipt {
                Label {
                    Text(
                        receipt.isByteIdentical
                            ? "Last restore verified byte-identical."
                            : "Last restore verification mismatch."
                    )
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: receipt.isByteIdentical ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(receipt.isByteIdentical ? palette.statusVerified : palette.statusError)
                }
            }

            if checkpoints.isEmpty {
                Text("No checkpoints created yet. Rivet snapshots Source/ automatically before edits.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(checkpoints) { record in
                    checkpointRow(record, palette: palette)
                }
            }

            Button {
                Task {
                    await appState.inspectorViewModel.createCheckpoint(label: "Manual Snapshot")
                    appState.showToast("Checkpoint saved", systemImage: "clock.arrow.circlepath")
                }
            } label: {
                Label {
                    Text("Create Snapshot")
                        .foregroundStyle(palette.primaryText)
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.teal)
                }
            }
        }
    }

    @ViewBuilder
    private func checkpointRow(_ record: CheckpointRecord, palette: RivetPalette) -> some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let sizeString = Int64(clamping: record.logicalBytes).formatted(byteStyle)
        let fileWord = record.fileCount == 1 ? "file" : "files"
        let cloneLabel = record.cloneOutcome == .clonedAPFS ? "APFS Clone" : "Copy"

        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)

                Text("\(record.fileCount) \(fileWord) · \(sizeString) · \(cloneLabel)")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)

                Text(record.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            Spacer(minLength: 6)

            Button("Restore") {
                pendingRestoreCheckpoint = record
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Helpers & Actions

    private func deltaColor(_ delta: Int64, palette: RivetPalette) -> Color {
        if delta > 0 { return palette.statusWarning }
        if delta < 0 { return palette.statusVerified }
        return palette.secondaryText
    }

    private func formattedSignedBytes(_ delta: Int64) -> String {
        let style = ByteCountFormatStyle(style: .file).locale(locale)
        if delta == 0 {
            return Int64(0).formatted(style)
        }
        let magnitude = Int64(clamping: delta.magnitude)
        let formatted = magnitude.formatted(style)
        return delta > 0 ? "+\(formatted)" : "−\(formatted)"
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
