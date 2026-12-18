import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Sheet exporting self-contained reproducible evidence reports (`report.md`, `evidence.jsonl`,
/// `manifest.json`) and explicit Files handoff packages for Vela (`HANDOFF-SUMMARY.json` + `SHA256.txt`)
/// with zero Vela runtime dependency and zero shared private keys.
struct ReportExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let isPresentedAsSheet: Bool

    @State private var selectedArtifactDigest: String = ""
    @State private var isExportingReport = false
    @State private var isPreparingHandoff = false
    @State private var exportAlert: AppAlertItem? = nil

    init(appState: RivetAppState, isPresentedAsSheet: Bool = true) {
        self.appState = appState
        self.isPresentedAsSheet = isPresentedAsSheet
    }

    private var store: WorkspaceStore { appState.workspaceStore }

    private var selectedOriginal: OriginalArtifactRecord? {
        store.originals.first { $0.digest == selectedArtifactDigest } ?? store.originals.first
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if isPresentedAsSheet {
                NavigationStack {
                    sheetBodyContent(palette: palette)
                        .navigationTitle("Reports & Handoff")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            } else {
                sheetBodyContent(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func sheetBodyContent(palette: RivetPalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                reproducibleReportSection(palette: palette)
                velaFilesHandoffSection(palette: palette)
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .onAppear {
            if selectedArtifactDigest.isEmpty {
                selectedArtifactDigest = store.activeProject?.activeCandidateDigest
                    ?? store.originals.last?.digest
                    ?? ""
            }
        }
        .alert(
            exportAlert?.title ?? "Export Notice",
            item: $exportAlert
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { item in
            if let next = item.nextAction {
                Text("\(item.message)\n\n\(next)")
            } else {
                Text(item.message)
            }
        }
    }

    @ViewBuilder
    private func reproducibleReportSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Reproducible Evidence Report",
            subtitle: "report.md · evidence.jsonl · manifest.json"
        ) {
            InspectorBadgePill(
                text: RivetAnalysisConstants.parserVersion,
                tint: palette.graphiteAccent
            )
        } content: {
            Text("Exports a self-contained folder recording input artifact SHA-256 digests, parser versions, warnings, omissions, and every coordinate-linked evidence record so another session can reopen it without re-parsing.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            Button {
                Task { await generateReport() }
            } label: {
                if isExportingReport {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                } else {
                    Label("Export Reproducible Report", systemImage: "doc.text.magnifyingglass")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.graphiteAccent)
            .disabled(isExportingReport || store.originals.isEmpty)

            if store.exportedReports.isEmpty {
                Text("No exported reports saved in Reports/ yet.")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
            } else {
                ForEach(store.exportedReports, id: \.directoryURL) { bundle in
                    reportBundleRow(bundle, palette: palette)
                    if bundle.directoryURL != store.exportedReports.last?.directoryURL {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reportBundleRow(_ bundle: ReproducibleReportBundle, palette: RivetPalette) -> some View {
        let manifest = bundle.manifest

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: bundle.directoryURL.lastPathComponent)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                Text(manifest.generatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            InspectorKeyValueRow(label: "Parser Version", value: manifest.parserVersion, isTechnicalLTR: true)
            InspectorKeyValueRow(
                label: "Warnings / Omissions",
                value: "\(manifest.warningCount) warning(s) · \(manifest.omissions.count) omission(s)"
            )

            ForEach(manifest.inputArtifacts, id: \.sha256) { input in
                InspectorKeyValueRow(
                    label: "\(input.role.capitalized) (\(input.name))",
                    value: InspectorFormatting.shortDigest(input.sha256, prefixLength: 16),
                    isTechnicalLTR: true
                )
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ShareLink(item: bundle.markdownURL) {
                        Label("report.md", systemImage: "square.and.arrow.up")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    ShareLink(item: bundle.evidenceJSONLURL) {
                        Label("evidence.jsonl", systemImage: "square.and.arrow.up")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    ShareLink(item: bundle.manifestURL) {
                        Label("manifest.json", systemImage: "square.and.arrow.up")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func velaFilesHandoffSection(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Files Handoff to Vela",
            subtitle: "Zero Vela dependency · Zero shared private keys"
        ) {
            InspectorBadgePill(
                text: "Zero Private Keys",
                tint: palette.statusVerified,
                systemImage: "key.slash"
            )
        } content: {
            Text("Rivet owns analysis, builds, and experiments independently. Package an owned artifact copy with HANDOFF-SUMMARY.json and SHA256.txt to export explicitly via Files when you choose to sign or install in Vela.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            if store.originals.isEmpty {
                Text("Import an owned artifact in Files first to prepare a Files handoff package.")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
            } else {
                HStack {
                    Text("Owned Artifact")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 8)
                    Picker("Owned Artifact", selection: $selectedArtifactDigest) {
                        ForEach(store.originals) { orig in
                            Text(orig.label.map { "\($0) — \(orig.originalFilename)" } ?? orig.originalFilename)
                                .tag(orig.digest)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Button {
                    Task { await prepareVelaHandoff() }
                } label: {
                    if isPreparingHandoff {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else {
                        Label("Prepare Files Handoff Package", systemImage: "shippingbox.and.arrow.backward")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .disabled(isPreparingHandoff || selectedOriginal == nil)
            }

            if !store.handoffReceipts.isEmpty {
                Divider().overlay { palette.hairline }
                ForEach(store.handoffReceipts, id: \.directoryURL) { receipt in
                    handoffReceiptRow(receipt, palette: palette)
                    if receipt.directoryURL != store.handoffReceipts.last?.directoryURL {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func handoffReceiptRow(_ receipt: VelaHandoffReceipt, palette: RivetPalette) -> some View {
        let s = receipt.summary

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: s.artifactFilename)
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: s.containsPrivateKeys ? "Keys Present" : "Verified · No Keys",
                    tint: s.containsPrivateKeys ? palette.statusError : palette.statusVerified
                )
            }

            Text(s.summary)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)

            InspectorKeyValueRow(label: "SHA-256", value: s.copiedSHA256, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Size", value: InspectorFormatting.formatBytes(s.byteSize, locale: locale))
            if let bid = s.bundleIdentifier {
                InspectorKeyValueRow(
                    label: "Bundle",
                    value: "\(bid) \(s.version ?? "") (\(s.buildNumber ?? ""))",
                    isTechnicalLTR: true
                )
            }

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ShareLink(item: receipt.artifactCopyURL) {
                        Label("Share Artifact", systemImage: "square.and.arrow.up")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.graphiteAccent)
                    .controlSize(.small)

                    ShareLink(item: receipt.summaryURL) {
                        Label("HANDOFF-SUMMARY.json", systemImage: "doc.text")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    ShareLink(item: receipt.sha256URL) {
                        Label("SHA256.txt", systemImage: "number")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, 2)
    }

    private func generateReport() async {
        isExportingReport = true
        defer { isExportingReport = false }
        do {
            _ = try await store.exportCurrentReport()
        } catch {
            exportAlert = AppAlertItem(
                title: "Report Export Failed",
                message: error.localizedDescription,
                nextAction: "Ensure at least one artifact is analyzed in the active workspace."
            )
        }
    }

    private func prepareVelaHandoff() async {
        guard let original = selectedOriginal else { return }
        isPreparingHandoff = true
        defer { isPreparingHandoff = false }
        do {
            _ = try await store.createVelaHandoff(for: original)
        } catch {
            exportAlert = AppAlertItem(
                title: "Handoff Preparation Failed",
                message: error.localizedDescription,
                nextAction: "Verify the selected original exists in Originals/."
            )
        }
    }
}
