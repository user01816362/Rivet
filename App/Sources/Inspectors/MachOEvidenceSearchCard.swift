import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Native `List` section rendering paginated SQLite FTS5 / streaming JSONL evidence search
/// driven by `MachOInspectorView`'s `.searchable` bar.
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

        Section {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    scopeButton(title: "All", isSelected: !vm.evidenceSearchFilterByScope, palette: palette) {
                        vm.evidenceSearchFilterByScope = false
                        Task { await inspector.searchEvidence(artifactDigest: artifactDigest, useScopeFilter: false) }
                    }
                    ForEach(EvidenceScope.allCases, id: \.self) { scope in
                        let selected = vm.evidenceSearchFilterByScope && vm.evidenceSearchScope == scope
                        scopeButton(title: scopeLabel(scope), isSelected: selected, palette: palette) {
                            vm.evidenceSearchScope = scope
                            vm.evidenceSearchFilterByScope = true
                            Task { await inspector.searchEvidence(artifactDigest: artifactDigest, useScopeFilter: true) }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)

            if vm.evidenceSearchResults.isEmpty {
                Text("No indexed evidence records match the current filter.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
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
                                    tint: palette.accent
                                )
                                Text(verbatim: record.title)
                                    .font(.footnote.monospaced().weight(.medium))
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
                    }
                    .tint(palette.primaryText)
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
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(isLoadingMore)
                }
            }
        } header: {
            HStack {
                Text("Evidence Search (\(vm.evidenceSearchResults.count)/\(vm.evidenceTotalMatches))")
                Spacer(minLength: 4)
                Text(vm.evidenceUsedFallback ? "JSONL Fallback" : "FTS5")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(vm.evidenceUsedFallback ? palette.statusWarning : palette.statusVerified)
            }
        }
    }

    @ViewBuilder
    private func scopeButton(
        title: String,
        isSelected: Bool,
        palette: RivetPalette,
        action: @escaping () -> Void
    ) -> some View {
        if isSelected {
            Button(title, action: action)
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .controlSize(.mini)
        } else {
            Button(title, action: action)
                .buttonStyle(.glass)
                .controlSize(.mini)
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
