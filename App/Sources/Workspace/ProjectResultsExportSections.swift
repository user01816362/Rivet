import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Native `List` sections for Exported Reports and explicit zero-dependency Files Handoff to Vela,
/// composed inside `ProjectResultsView`'s `.insetGrouped` list.
struct ProjectResultsExportSections: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var isExportingReport = false
    @State private var isPreparingHandoff = false
    @State private var copiedDigestID: String?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        reportsSection(palette: palette)
        velaHandoffSection(palette: palette)
    }

    // MARK: - Reports

    @ViewBuilder
    private func reportsSection(palette: RivetPalette) -> some View {
        let reports = appState.workspaceStore.exportedReports

        Section("Reports") {
            if reports.isEmpty {
                Text("Export a reproducible bundle (report.md, evidence.jsonl, manifest.json) for archival or verification.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(reports, id: \.directoryURL) { bundle in
                    reportRow(bundle, palette: palette)
                }
            }

            Button {
                exportNewReport()
            } label: {
                HStack(spacing: 8) {
                    Label {
                        Text("Export Reproducible Report")
                            .foregroundStyle(palette.primaryText)
                    } icon: {
                        Image(systemName: "doc.richtext")
                            .foregroundStyle(.teal)
                    }
                    if isExportingReport {
                        Spacer(minLength: 4)
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isExportingReport)
        }
    }

    @ViewBuilder
    private func reportRow(_ bundle: ReproducibleReportBundle, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: bundle.directoryURL.lastPathComponent)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                Text(bundle.manifest.generatedAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            Text("Parser \(bundle.manifest.parserVersion) · \(bundle.manifest.inputArtifacts.count) artifact(s) · \(bundle.manifest.warningCount) warning(s)")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 8) {
                Button("Inspect") {
                    appState.presentedSheet = .reportExport
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                ShareLink(item: bundle.markdownURL) {
                    Label("Share Markdown", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - Hand Off to Vela

    @ViewBuilder
    private func velaHandoffSection(palette: RivetPalette) -> some View {
        let receipts = appState.workspaceStore.handoffReceipts
        let targetOriginal = preferredHandoffOriginal

        Section {
            if receipts.isEmpty {
                Text("Package an owned artifact with its SHA-256 digest and HANDOFF-SUMMARY.json (zero private keys) for explicit Files transfer.")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(receipts, id: \.directoryURL) { receipt in
                    handoffRow(receipt, palette: palette)
                }
            }

            if let targetOriginal {
                Button {
                    prepareVelaHandoff(for: targetOriginal)
                } label: {
                    HStack(spacing: 8) {
                        Label {
                            Text("Prepare Files Handoff")
                                .foregroundStyle(palette.primaryText)
                        } icon: {
                            Image(systemName: "shippingbox.and.arrow.backward")
                                .foregroundStyle(.blue)
                        }
                        if isPreparingHandoff {
                            Spacer(minLength: 4)
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(isPreparingHandoff)
            }
        } header: {
            Text("Hand Off to Vela")
        } footer: {
            Text("Rivet runs completely independently of Vela and never shares private keys.")
        }
    }

    @ViewBuilder
    private func handoffRow(_ receipt: VelaHandoffReceipt, palette: RivetPalette) -> some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let sizeText = Int64(clamping: receipt.summary.byteSize).formatted(byteStyle)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(receipt.summary.artifactFilename)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Text("Zero Keys")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.statusVerified)
            }

            Text("\(sizeText) · \(receipt.summary.summary)")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(2)

            HStack(spacing: 8) {
                ShareLink(item: receipt.directoryURL) {
                    Label("Hand Off via Files", systemImage: "folder")
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .controlSize(.small)

                Button {
                    UIPasteboard.general.string = receipt.summary.copiedSHA256
                    copiedDigestID = receipt.summary.copiedSHA256
                    appState.showToast("SHA-256 copied", systemImage: "doc.on.doc")
                } label: {
                    Label(
                        copiedDigestID == receipt.summary.copiedSHA256 ? "Copied" : "Copy SHA-256",
                        systemImage: copiedDigestID == receipt.summary.copiedSHA256 ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 3)
    }

    // MARK: - Helpers & Actions

    private var preferredHandoffOriginal: OriginalArtifactRecord? {
        let store = appState.workspaceStore
        if let candDigest = store.activeProject?.activeCandidateDigest,
           let match = store.originals.first(where: { $0.digest == candDigest }) {
            return match
        }
        return store.originals.last
    }

    private func exportNewReport() {
        isExportingReport = true
        Task {
            defer { isExportingReport = false }
            do {
                _ = try await appState.workspaceStore.exportCurrentReport()
                appState.showToast("Report exported", systemImage: "doc.richtext")
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Export Failed",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func prepareVelaHandoff(for original: OriginalArtifactRecord) {
        isPreparingHandoff = true
        Task {
            defer { isPreparingHandoff = false }
            do {
                _ = try await appState.workspaceStore.createVelaHandoff(for: original)
                appState.showToast("Files handoff ready", systemImage: "shippingbox")
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Handoff Failed",
                    message: error.localizedDescription
                )
            }
        }
    }
}
