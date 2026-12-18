import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Paginated SQLite FTS5 / streaming JSONL evidence search card for `MachOInspectorView`.
struct MachOEvidenceSearchCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel
    let artifactDigest: String
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var isLoadingMore = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        InspectorSectionCard(
            title: "Evidence Search",
            subtitle: "Showing \(vm.evidenceSearchResults.count) of \(vm.evidenceTotalMatches) match(es)"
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
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(vm.evidenceSearchResults) { record in
                        Button {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    id: record.id,
                                    title: record.title,
                                    detail: "[\(record.scope.rawValue)] \(record.body)",
                                    coordinate: record.coordinate
                                )
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    InspectorBadgePill(
                                        text: record.scope.rawValue.capitalized,
                                        tint: palette.graphiteAccent
                                    )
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

                        if record.id != vm.evidenceSearchResults.last?.id {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }

                if vm.evidenceSearchResults.count < vm.evidenceTotalMatches {
                    Button {
                        Task {
                            isLoadingMore = true
                            defer { isLoadingMore = false }
                            await inspector.loadMoreEvidence(artifactDigest: artifactDigest)
                        }
                    } label: {
                        if isLoadingMore {
                            ProgressView()
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                        } else {
                            Label(
                                "Load More (\(vm.evidenceTotalMatches - vm.evidenceSearchResults.count) remaining)",
                                systemImage: "arrow.down.circle"
                            )
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isLoadingMore)
                }
            }
        }
    }

    @ViewBuilder
    private func scopeChip(
        title: String,
        isSelected: Bool,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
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
