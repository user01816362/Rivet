import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Side-by-side detail payload opened when tapping any category row in `SizeDeltaTableCard`.
struct CategoryComparisonDetail: Identifiable, Hashable, Sendable {
    var id: String { category.rawValue }
    let category: ResourceCategory
    let baselineName: String
    let candidateName: String
    let baselineDigest: String
    let candidateDigest: String
    let resourceDeltas: [ResourceDelta]
    let baselineEntries: [InventoryFileEntry]
    let candidateEntries: [InventoryFileEntry]
}

/// Sheet presenting underlying baseline and candidate records side by side for a size category.
struct CategoryComparisonSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let detail: CategoryComparisonDetail
    let onInspectMachO: (String) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            machOButtons(palette: palette)
                        }
                        VStack(spacing: 8) {
                            machOButtons(palette: palette)
                        }
                    }

                    if !detail.resourceDeltas.isEmpty {
                        InspectorSectionCard(
                            title: "Changed Records (\(detail.resourceDeltas.count))",
                            subtitle: "\(detail.baselineName) → \(detail.candidateName)"
                        ) {
                            ForEach(detail.resourceDeltas.prefix(80)) { delta in
                                deltaRecordRow(delta, palette: palette)
                                if delta.id != detail.resourceDeltas.prefix(80).last?.id {
                                    Divider().overlay { palette.hairline }
                                }
                            }
                        }
                    }

                    InspectorSectionCard(
                        title: "Underlying Side-by-Side Records",
                        subtitle: "Baseline: \(detail.baselineEntries.count) · Candidate: \(detail.candidateEntries.count)"
                    ) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                entryColumn(title: detail.baselineName, entries: detail.baselineEntries, palette: palette)
                                Divider().overlay { palette.hairline }
                                entryColumn(title: detail.candidateName, entries: detail.candidateEntries, palette: palette)
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                entryColumn(title: detail.baselineName, entries: detail.baselineEntries, palette: palette)
                                Divider().overlay { palette.hairline }
                                entryColumn(title: detail.candidateName, entries: detail.candidateEntries, palette: palette)
                            }
                        }
                    }
                }
                .padding()
            }
            .background { palette.canvas.ignoresSafeArea() }
            .navigationTitle(InspectorFormatting.categoryTitle(detail.category))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func machOButtons(palette: RivetPalette) -> some View {
        Button {
            dismiss()
            onInspectMachO(detail.baselineDigest)
        } label: {
            Label("Baseline Mach-O", systemImage: "cpu")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            dismiss()
            onInspectMachO(detail.candidateDigest)
        } label: {
            Label("Candidate Mach-O", systemImage: "cpu")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func deltaRecordRow(_ delta: ResourceDelta, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(verbatim: delta.relativePath)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 6)
                InspectorBadgePill(
                    text: delta.changeKind.rawValue.capitalized,
                    tint: changeTint(delta.changeKind, palette: palette)
                )
            }
            Text(
                verbatim: "Expanded: \(InspectorFormatting.formatBytes(delta.baselineExpandedBytes, locale: locale)) → \(InspectorFormatting.formatBytes(delta.candidateExpandedBytes, locale: locale)) (\(InspectorFormatting.formatSignedBytes(delta.expandedDeltaBytes, locale: locale)))"
            )
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(palette.secondaryText)
            Text(
                verbatim: "Compressed: \(InspectorFormatting.formatBytes(delta.baselineCompressedBytes, locale: locale)) → \(InspectorFormatting.formatBytes(delta.candidateCompressedBytes, locale: locale)) (\(InspectorFormatting.formatSignedBytes(delta.compressedDeltaBytes, locale: locale)))"
            )
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(palette.tertiaryText)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func entryColumn(title: String, entries: [InventoryFileEntry], palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
            if entries.isEmpty {
                Text("No records in this category.")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(entries.prefix(40)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.relativePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        Text(
                            verbatim: "Exp \(InspectorFormatting.formatBytes(entry.expandedBytes, locale: locale)) · Comp \(InspectorFormatting.formatBytes(entry.compressedBytes, locale: locale))"
                        )
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func changeTint(_ kind: DeltaChangeKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusWarning
        case .removed: return palette.statusVerified
        case .modified: return palette.graphiteAccent
        }
    }
}
