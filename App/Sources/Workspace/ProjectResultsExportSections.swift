import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI
import UIKit

/// Exported Reproducible Report bundles and explicit zero-dependency Files Handoff cards for Vela.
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

        VStack(alignment: .leading, spacing: 16) {
            exportedReportsSection(palette: palette)
            velaHandoffSection(palette: palette)
        }
    }

    // MARK: - Exported Reports

    @ViewBuilder
    private func exportedReportsSection(palette: RivetPalette) -> some View {
        let reports = appState.workspaceStore.exportedReports

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Exported Reports (\(reports.count))", systemImage: "doc.text.magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                Button {
                    exportNewReport()
                } label: {
                    if isExportingReport {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isExportingReport)
            }

            if reports.isEmpty {
                emptyCard(
                    "Export a reproducible report bundle (report.md, evidence.jsonl, manifest.json) for offline archival or verification.",
                    palette: palette
                )
            } else {
                ForEach(reports, id: \.directoryURL) { bundle in
                    reportCard(bundle, palette: palette)
                }
            }
        }
    }

    @ViewBuilder
    private func reportCard(_ bundle: ReproducibleReportBundle, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(verbatim: bundle.directoryURL.lastPathComponent)
                    .font(.footnote.weight(.semibold))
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

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    reportActionButtons(bundle)
                }
                VStack(alignment: .leading, spacing: 6) {
                    reportActionButtons(bundle)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func reportActionButtons(_ bundle: ReproducibleReportBundle) -> some View {
        Button("Inspect Report") {
            appState.presentedSheet = .reportExport
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        ShareLink(item: bundle.markdownURL) {
            Label("Share Markdown", systemImage: "square.and.arrow.up")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - Explicit Files Handoff to Vela

    @ViewBuilder
    private func velaHandoffSection(palette: RivetPalette) -> some View {
        let receipts = appState.workspaceStore.handoffReceipts
        let targetOriginal = preferredHandoffOriginal

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Files Handoff to Vela (\(receipts.count))", systemImage: "tray.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                if let targetOriginal {
                    Button {
                        prepareVelaHandoff(for: targetOriginal)
                    } label: {
                        if isPreparingHandoff {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Prepare Handoff", systemImage: "shippingbox")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isPreparingHandoff)
                }
            }

            if receipts.isEmpty {
                emptyCard(
                    "Rivet runs completely independently of Vela. Package a finished owned artifact with its SHA-256 digest and HANDOFF-SUMMARY.json (zero private keys) for explicit handoff via Files.",
                    palette: palette
                )
            } else {
                ForEach(receipts, id: \.directoryURL) { receipt in
                    handoffCard(receipt, palette: palette)
                }
            }
        }
    }

    @ViewBuilder
    private func handoffCard(_ receipt: VelaHandoffReceipt, palette: RivetPalette) -> some View {
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)
        let sizeText = Int64(clamping: receipt.summary.byteSize).formatted(byteStyle)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(receipt.summary.artifactFilename)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 4)
                Text("Files Channel · Zero Keys")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.statusVerified)
            }

            Text(receipt.summary.summary)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: "SHA-256 \(receipt.summary.copiedSHA256.prefix(16)) · \(sizeText)")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
                .rivetTechnicalLTR()

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    handoffActionButtons(receipt)
                }
                VStack(alignment: .leading, spacing: 6) {
                    handoffActionButtons(receipt)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func handoffActionButtons(_ receipt: VelaHandoffReceipt) -> some View {
        ShareLink(item: receipt.directoryURL) {
            Label("Hand Off via Files", systemImage: "folder")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button {
            UIPasteboard.general.string = receipt.summary.copiedSHA256
            copiedDigestID = receipt.summary.copiedSHA256
        } label: {
            Label(
                copiedDigestID == receipt.summary.copiedSHA256 ? "Digest Copied" : "Copy SHA-256",
                systemImage: copiedDigestID == receipt.summary.copiedSHA256 ? "checkmark" : "doc.on.doc"
            )
            .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - Helpers & Actions

    @ViewBuilder
    private func emptyCard(_ text: String, palette: RivetPalette) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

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
                let bundle = try await appState.workspaceStore.exportCurrentReport()
                appState.alertItem = AppAlertItem(
                    title: "Report Exported",
                    message: "Saved reproducible bundle '\(bundle.directoryURL.lastPathComponent)' with report.md, evidence.jsonl, and manifest.json."
                )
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
                let receipt = try await appState.workspaceStore.createVelaHandoff(for: original)
                appState.alertItem = AppAlertItem(
                    title: "Files Handoff Ready",
                    message: "Prepared '\(receipt.summary.artifactFilename)' with SHA-256 \(receipt.summary.copiedSHA256.prefix(12)) and HANDOFF-SUMMARY.json.",
                    nextAction: "Tap 'Hand Off via Files' to transfer explicitly to Vela."
                )
            } catch {
                appState.alertItem = AppAlertItem(
                    title: "Handoff Failed",
                    message: error.localizedDescription
                )
            }
        }
    }
}
