import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Renders the 6 separated build stages (`Compile`, `Link`, `Package`, `Sign`, `Launch`, `Test`),
/// `CollapsibleLogView`, and parsed `CompilerDiagnostic` rows with tap-to-jump into `CodeEditorInspectorView`.
struct BuildPipelineResultSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let result: BuildRunResult
    let parsedDiagnostics: [CompilerDiagnostic]
    let onJumpToDiagnostic: (CompilerDiagnostic) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let combinedDiagnostics = result.diagnostics.isEmpty ? parsedDiagnostics : result.diagnostics

        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(
                title: "Build Pipeline Stages (6 Separate)",
                subtitle: result.isRemote
                    ? "REMOTE RUNNER · Explicit consent required before upload"
                    : "Local preflight · Honest prerequisite tracking"
            ) {
                InspectorBadgePill(
                    text: result.isRemote ? "REMOTE" : "LOCAL",
                    tint: result.isRemote ? palette.statusWarning : palette.graphiteAccent,
                    systemImage: result.isRemote ? "cloud" : "iphone"
                )
            } content: {
                if let digest = result.outputDigest {
                    InspectorKeyValueRow(
                        label: "Output SHA-256",
                        value: InspectorFormatting.shortDigest(digest, prefixLength: 16),
                        isTechnicalLTR: true
                    )
                } else {
                    InspectorKeyValueRow(
                        label: "Output Digest",
                        value: "None produced (preflight / blocked)"
                    )
                }

                Divider().overlay { palette.hairline }

                ForEach(result.stages) { stage in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(stageDisplayName(stage.stage))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 4)
                            InspectorBadgePill(
                                text: statusLabel(stage.status),
                                tint: statusTint(stage.status, palette: palette),
                                systemImage: statusIcon(stage.status)
                            )
                        }
                        Text(stage.detail)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }
                    if stage.id != result.stages.last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
            }

            CollapsibleLogView(
                title: result.isRemote ? "Remote Build Preflight Log" : "Build Preflight Log",
                rawLog: result.logText,
                initiallyExpanded: false
            )

            InspectorSectionCard(
                title: "Compiler Diagnostics (\(combinedDiagnostics.count))",
                subtitle: "Tap any diagnostic to jump into Code Editor"
            ) {
                if combinedDiagnostics.isEmpty {
                    Text("No Swift/Clang file:line diagnostics parsed from the latest log.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(combinedDiagnostics) { diag in
                        Button {
                            onJumpToDiagnostic(diag)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    InspectorBadgePill(
                                        text: diag.severity.rawValue.capitalized,
                                        tint: diagTint(diag.severity, palette: palette)
                                    )
                                    Text(verbatim: "\(diag.filePath):\(diag.line)\(diag.column > 0 ? ":\(diag.column)" : "")")
                                        .font(.caption2.monospaced().weight(.medium))
                                        .foregroundStyle(palette.primaryText)
                                        .rivetTechnicalLTR()
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption2)
                                        .foregroundStyle(palette.tertiaryText)
                                        .accessibilityHidden(true)
                                }
                                Text(diag.message)
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .multilineTextAlignment(.leading)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        if diag.id != combinedDiagnostics.last?.id {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }
        }
    }

    private func stageDisplayName(_ stage: BuildStageKind) -> String {
        switch stage {
        case .compile: return "1. Compile"
        case .link: return "2. Link"
        case .package: return "3. Package"
        case .sign: return "4. Sign"
        case .launch: return "5. Launch"
        case .test: return "6. Test"
        }
    }

    private func statusLabel(_ status: BuildStageStatus) -> String {
        switch status {
        case .passed: return "Passed"
        case .failed: return "Failed"
        case .blocked: return "Blocked"
        case .skipped: return "Skipped"
        case .pendingDevice: return "Pending Device"
        }
    }

    private func statusIcon(_ status: BuildStageStatus) -> String {
        switch status {
        case .passed: return "checkmark.circle"
        case .failed: return "xmark.octagon"
        case .blocked: return "hand.raised"
        case .skipped: return "minus.circle"
        case .pendingDevice: return "clock"
        }
    }

    private func statusTint(_ status: BuildStageStatus, palette: RivetPalette) -> Color {
        switch status {
        case .passed: return palette.statusVerified
        case .failed: return palette.statusError
        case .blocked: return palette.statusWarning
        case .skipped: return palette.tertiaryText
        case .pendingDevice: return palette.secondaryText
        }
    }

    private func diagTint(_ severity: CompilerDiagnosticSeverity, palette: RivetPalette) -> Color {
        switch severity {
        case .error: return palette.statusError
        case .warning: return palette.statusWarning
        case .note: return palette.secondaryText
        }
    }
}

/// SDK Manager card listing verified user-imported SDKs, provenance, SHA-256, compiler pairing, and rollback.
struct BuildSDKManagerCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let installedSDKs: [InstalledSDKRecord]
    let onRefresh: () -> Void
    let onRequestRollback: (InstalledSDKRecord) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "SDK Manager",
            subtitle: "\(installedSDKs.count) verified SDK(s) installed"
        ) {
            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .accessibilityLabel("Refresh SDKs")
        } content: {
            Text("Proprietary Apple SDKs are never bundled or redistributed inside Rivet. Import authorized SDKs with verified SHA-256 manifests; editing and static analysis continue without a compiler.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            if installedSDKs.isEmpty {
                Text("No verified external SDKs installed in Application Support/Rivet/SDKs yet.")
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryText)
            } else {
                ForEach(installedSDKs) { sdk in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("\(sdk.name) \(sdk.version)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 4)
                            InspectorBadgePill(
                                text: sdk.isActive ? "Active" : "Inactive",
                                tint: sdk.isActive ? palette.statusVerified : palette.secondaryText
                            )
                        }
                        InspectorKeyValueRow(label: "Target Triple", value: sdk.targetTriple, isTechnicalLTR: true)
                        InspectorKeyValueRow(label: "Provenance", value: sdk.provenance)
                        InspectorKeyValueRow(label: "Compiler Pairing", value: sdk.compilerPairing, isTechnicalLTR: true)
                        InspectorKeyValueRow(
                            label: "SHA-256",
                            value: InspectorFormatting.shortDigest(sdk.sha256, prefixLength: 16),
                            isTechnicalLTR: true
                        )
                        InspectorKeyValueRow(
                            label: "Size",
                            value: InspectorFormatting.formatBytes(sdk.byteSize, locale: locale)
                        )
                        Button {
                            onRequestRollback(sdk)
                        } label: {
                            Label("Rollback to Previous SDK", systemImage: "arrow.uturn.backward")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    if sdk.id != installedSDKs.last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }
}
