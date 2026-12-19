import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Renders Binary Hardening Posture deltas and `Info.plist` key/value drift as native `List` sections.
struct ComparisonPlistHardeningSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let report: BuildComparisonReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Section("Hardening Posture Deltas (\(report.hardeningDeltas.count))") {
            if report.hardeningDeltas.isEmpty {
                Text("No binary hardening posture regressions or changes detected across matched slices.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.hardeningDeltas) { delta in
                    Button {
                        if let coord = delta.candidateCoordinate ?? delta.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: "\(delta.attribute) (\(delta.architecture))",
                                    detail: "\(delta.binaryRelativePath): \(delta.baselineValue) → \(delta.candidateValue)",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: delta.attribute)
                                    .font(.footnote.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                InspectorBadgePill(
                                    text: delta.isRegression ? "Regression" : "Changed",
                                    tint: delta.isRegression ? palette.statusError : palette.statusVerified,
                                    systemImage: delta.isRegression ? "exclamationmark.shield" : "checkmark.shield"
                                )
                            }
                            Text(verbatim: "\(delta.baselineValue) → \(delta.candidateValue)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(delta.isRegression ? palette.statusError : palette.secondaryText)
                                .rivetTechnicalLTR()
                            Text(verbatim: "\(delta.binaryRelativePath) · \(delta.architecture)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }

        Section("Info.plist Drift (\(report.plistDrift.count))") {
            if report.plistDrift.isEmpty {
                Text("No bundle or framework Info.plist key/value differences detected.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.plistDrift) { drift in
                    Button {
                        if let coord = drift.candidateCoordinate ?? drift.baselineCoordinate {
                            onInspectCoordinate(
                                InspectedCoordinateItem(
                                    title: drift.key,
                                    detail: "\(drift.plistPath)\nBaseline: \(drift.baselineValue ?? "—")\nCandidate: \(drift.candidateValue ?? "—")",
                                    coordinate: coord
                                )
                            )
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: drift.key)
                                    .font(.footnote.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                InspectorBadgePill(
                                    text: drift.changeKind.rawValue.capitalized,
                                    tint: drift.changeKind == .removed ? palette.statusError : palette.statusWarning
                                )
                            }
                            Text(verbatim: "\(drift.baselineValue ?? "—") → \(drift.candidateValue ?? "—")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                            Text(verbatim: drift.plistPath)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.tertiaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                    .tint(palette.primaryText)
                }
            }
        }
    }
}
