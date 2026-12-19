import Foundation
import RivetAgent
import RivetDesignSystem
import SwiftUI

/// Native iOS 27 review sheet displaying independent `FreshEyesReviewResult` findings with
/// severity badges, file/line locations, toggleable checkboxes, and a "Fix Selected" action.
struct FreshEyesReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let result: FreshEyesReviewResult
    let onFixSelected: ([FreshEyesFinding]) -> Void

    @State private var findings: [FreshEyesFinding] = []
    @State private var didSeedFindings = false

    private var selectedFindings: [FreshEyesFinding] {
        findings.filter(\.isSelected)
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            List {
                summarySection(palette: palette)

                if findings.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No Issues Found",
                            systemImage: "checkmark.seal.fill",
                            description: Text(result.summary)
                        )
                    }
                } else {
                    Section("Findings (\(selectedFindings.count) of \(findings.count) selected)") {
                        ForEach($findings) { $finding in
                            findingRow(finding: $finding, palette: palette)
                        }
                    }

                    Section {
                        Button {
                            let chosen = selectedFindings
                            dismiss()
                            onFixSelected(chosen)
                        } label: {
                            Label(
                                "Fix Selected (\(selectedFindings.count))",
                                systemImage: "wrench.and.screwdriver.fill"
                            )
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                        .disabled(selectedFindings.isEmpty)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("Fresh Eyes Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if !didSeedFindings {
                    findings = result.findings
                    didSeedFindings = true
                }
            }
        }
        .tint(palette.accent)
    }

    // MARK: - Sections & Rows

    @ViewBuilder
    private func summarySection(palette: RivetPalette) -> some View {
        let criticalCount = findings.filter { $0.severity == .critical }.count
        let warningCount = findings.filter { $0.severity == .warning }.count
        let suggestionCount = findings.filter { $0.severity == .suggestion }.count

        Section("Review Summary") {
            VStack(alignment: .leading, spacing: 8) {
                Text(result.summary)
                    .font(.subheadline)
                    .foregroundStyle(palette.primaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    ProviderStatusPill(
                        text: "\(result.reviewedFileCount) \(result.reviewedFileCount == 1 ? "file" : "files")",
                        systemImage: "doc.text",
                        tint: palette.secondaryText
                    )
                    if criticalCount > 0 {
                        ProviderStatusPill(text: "\(criticalCount) Critical", systemImage: nil, tint: palette.statusError)
                    }
                    if warningCount > 0 {
                        ProviderStatusPill(text: "\(warningCount) Warning", systemImage: nil, tint: palette.statusWarning)
                    }
                    if suggestionCount > 0 {
                        ProviderStatusPill(text: "\(suggestionCount) Suggestion", systemImage: nil, tint: palette.accent)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func findingRow(
        finding: Binding<FreshEyesFinding>,
        palette: RivetPalette
    ) -> some View {
        let item = finding.wrappedValue
        let sevTint = severityTint(for: item.severity, palette: palette)
        let locationText = item.lineNumber.map { "\(item.filePath):\($0)" } ?? item.filePath

        Button {
            finding.wrappedValue.isSelected.toggle()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isSelected ? palette.accent : palette.tertiaryText)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        ProviderStatusPill(text: item.severity.displayName, systemImage: nil, tint: sevTint)
                        Text(verbatim: locationText)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .rivetTechnicalLTR()
                    }

                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)

                    if !item.explanation.isEmpty {
                        Text(item.explanation)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let fix = item.suggestedFix?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !fix.isEmpty {
                        Text("Fix: \(fix)")
                            .font(.caption)
                            .foregroundStyle(palette.accent)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .tint(palette.primaryText)
        .accessibilityLabel("\(item.severity.displayName): \(item.title)")
        .accessibilityValue(item.isSelected ? "Selected" : "Not selected")
    }

    private func severityTint(for severity: FreshEyesSeverity, palette: RivetPalette) -> Color {
        switch severity {
        case .critical: return palette.statusError
        case .warning: return palette.statusWarning
        case .suggestion: return palette.accent
        }
    }
}
