import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Native `List` sections rendering tab-filtered comparison deltas: ambiguous matches, sections,
/// symbols, ObjC/Swift APIs, dependencies, architectures, hardening, Info.plist, and entitlements.
struct ComparisonSectionsBlock: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let report: BuildComparisonReport
    let tab: ComparisonInspectorTab
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var showAllSymbols = false

    init(
        report: BuildComparisonReport,
        tab: ComparisonInspectorTab = .sizes,
        onInspectCoordinate: @escaping (InspectedCoordinateItem) -> Void
    ) {
        self.report = report
        self.tab = tab
        self.onInspectCoordinate = onInspectCoordinate
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        switch tab {
        case .sizes:
            sectionDeltasSection(palette: palette)
            ambiguousMatchesSection(palette: palette)
            warningsSection(palette: palette)
        case .apis:
            ComparisonAPIDeltasSection(report: report, onInspectCoordinate: onInspectCoordinate)
            symbolDeltasSection(palette: palette)
        case .dependencies:
            dependencyDeltasSection(palette: palette)
            architectureChangesSection(palette: palette)
        case .plistAndHardening:
            ComparisonPlistHardeningSection(report: report, onInspectCoordinate: onInspectCoordinate)
            entitlementDriftSection(palette: palette)
        }
    }

    @ViewBuilder
    private func warningsSection(palette: RivetPalette) -> some View {
        if !report.warnings.isEmpty {
            Section("Comparison Warnings (\(report.warnings.count))") {
                ForEach(report.warnings) { warning in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(warning.code) · \(warning.relativePath)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.statusWarning)
                            .rivetTechnicalLTR()
                        Text(warning.message)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryText)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ambiguousMatchesSection(palette: RivetPalette) -> some View {
        Section {
            if report.ambiguousMatches.isEmpty {
                Label(
                    "All \(report.matchedBinaryPairs) binary pair(s) matched unambiguously.",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.subheadline)
                .foregroundStyle(palette.statusVerified)
            } else {
                ForEach(report.ambiguousMatches) { match in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: match.architecture)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(palette.statusWarning)
                                .rivetTechnicalLTR()
                            Spacer(minLength: 4)
                            if match.certainty == RivetAnalysis.EvidenceCertainty.inferred {
                                InspectorBadgePill(text: "Inferred", tint: palette.statusWarning)
                            }
                        }
                        Text(match.reason)
                            .font(.subheadline)
                            .foregroundStyle(palette.primaryText)
                        if !match.baselinePaths.isEmpty {
                            Text(verbatim: "Baseline: \(match.baselinePaths.joined(separator: ", "))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                        if !match.candidatePaths.isEmpty {
                            Text(verbatim: "Candidate: \(match.candidatePaths.joined(separator: ", "))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                }
            }
        } header: {
            Text("Binary Pairing")
        }
    }

    @ViewBuilder
    private func sectionDeltasSection(palette: RivetPalette) -> some View {
        Section("Mach-O Section Deltas (\(report.sectionDeltas.count))") {
            if report.sectionDeltas.isEmpty {
                Text("No Mach-O segment or section size deltas detected.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.sectionDeltas.prefix(40)) { sec in
                    Button {
                        if let coord = sec.candidateCoordinate ?? sec.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: sec.qualifiedSectionName,
                                    detail: "\(sec.binaryRelativePath) (\(sec.architecture)): \(InspectorFormatting.formatSignedBytes(sec.deltaBytes, locale: locale))",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: sec.qualifiedSectionName)
                                    .font(.footnote.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: InspectorFormatting.formatSignedBytes(sec.deltaBytes, locale: locale),
                                    tint: sec.deltaBytes > 0 ? palette.statusWarning : palette.statusVerified
                                )
                            }
                            Text(
                                verbatim: "\(sec.binaryRelativePath) (\(sec.architecture)) · \(InspectorFormatting.formatBytes(sec.baselineBytes, locale: locale)) → \(InspectorFormatting.formatBytes(sec.candidateBytes, locale: locale))"
                            )
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func architectureChangesSection(palette: RivetPalette) -> some View {
        Section("Architecture Changes (\(report.architectureChanges.count))") {
            if report.architectureChanges.isEmpty {
                Text("No added or removed binary architecture slices.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.architectureChanges) { change in
                    Button {
                        if let coord = change.candidateCoordinate ?? change.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: "\(change.architecture) (\(change.changeKind.rawValue))",
                                    detail: change.relativePath,
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: change.relativePath)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Text(verbatim: change.architecture)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            Spacer(minLength: 6)
                            InspectorBadgePill(
                                text: change.changeKind.rawValue.capitalized,
                                tint: deltaKindTint(change.changeKind, palette: palette)
                            )
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func dependencyDeltasSection(palette: RivetPalette) -> some View {
        Section("Dependency Deltas (\(report.dependencyDeltas.count))") {
            if report.dependencyDeltas.isEmpty {
                Text("No linked dynamic library additions, removals, or load-kind changes.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.dependencyDeltas) { dep in
                    Button {
                        if let coord = dep.candidateCoordinate ?? dep.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: dep.libraryPath,
                                    detail: "\(dep.binaryRelativePath) (\(dep.architecture)) · \(dep.changeKind.rawValue)",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: dep.libraryPath)
                                    .font(.footnote.monospaced().weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: dep.changeKind.rawValue.capitalized,
                                    tint: deltaKindTint(dep.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: "\(dep.binaryRelativePath) · \(dep.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }
    }

    @ViewBuilder
    private func symbolDeltasSection(palette: RivetPalette) -> some View {
        let visibleSymbols = showAllSymbols ? report.symbolDeltas : Array(report.symbolDeltas.prefix(30))

        Section("Symbol Deltas (\(report.symbolDeltas.count))") {
            if report.symbolDeltas.isEmpty {
                Text("No symbol additions, removals, or stripped-metadata differences.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(visibleSymbols) { sym in
                    Button {
                        if let coord = sym.candidateCoordinate ?? sym.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: sym.readableName,
                                    detail: "Raw: \(sym.rawName)\nClassification: \(symbolKindLabel(sym.changeKind))",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: sym.readableName)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: symbolKindLabel(sym.changeKind),
                                    tint: symbolKindTint(sym.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: sym.rawName)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                            Text(verbatim: "\(sym.binaryRelativePath) · \(sym.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }

                if report.symbolDeltas.count > 30 {
                    Button(showAllSymbols ? "Show Fewer Symbols" : "Show All \(report.symbolDeltas.count) Symbols") {
                        showAllSymbols.toggle()
                    }
                    .foregroundStyle(palette.accent)
                }
            }
        }
    }

    @ViewBuilder
    private func entitlementDriftSection(palette: RivetPalette) -> some View {
        Section("Entitlement Drift (\(report.entitlementDrift.count))") {
            if report.entitlementDrift.isEmpty {
                Text("No code-signature entitlement differences detected.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.entitlementDrift) { drift in
                    Button {
                        if let coord = drift.candidateCoordinate ?? drift.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: drift.entitlementKey,
                                    detail: "Baseline: \(drift.baselineValue ?? "—") → Candidate: \(drift.candidateValue ?? "—")",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(verbatim: drift.entitlementKey)
                                    .font(.footnote.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 6)
                                InspectorBadgePill(
                                    text: drift.changeKind.rawValue.capitalized,
                                    tint: deltaKindTint(drift.changeKind, palette: palette)
                                )
                            }
                            Text(verbatim: "Baseline: \(drift.baselineValue ?? "—") → Candidate: \(drift.candidateValue ?? "—")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }
    }

    private func deltaKindTint(_ kind: DeltaChangeKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusWarning
        case .removed: return palette.statusError
        case .modified: return palette.accent
        }
    }

    private func symbolKindLabel(_ kind: SymbolDeltaKind) -> String {
        switch kind {
        case .added: return "Added"
        case .removed: return "Removed"
        case .strippedMetadata: return "Stripped · Inferred"
        }
    }

    private func symbolKindTint(_ kind: SymbolDeltaKind, palette: RivetPalette) -> Color {
        switch kind {
        case .added: return palette.statusVerified
        case .removed: return palette.statusError
        case .strippedMetadata: return palette.statusWarning
        }
    }
}
