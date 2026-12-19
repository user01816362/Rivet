import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Native `List` sections rendering the 6 separated build stages (`Compile`, `Link`, `Package`,
/// `Sign`, `Launch`, `Test`), `CollapsibleLogView`, and tap-to-jump `CompilerDiagnostic` rows.
struct BuildPipelineResultSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let result: BuildRunResult
    let parsedDiagnostics: [CompilerDiagnostic]
    let onJumpToDiagnostic: (CompilerDiagnostic) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let combinedDiagnostics = result.diagnostics.isEmpty ? parsedDiagnostics : result.diagnostics

        Section {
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

            ForEach(result.stages) { stage in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(stageDisplayName(stage.stage))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer(minLength: 4)
                        InspectorBadgePill(
                            text: statusLabel(stage.status),
                            tint: statusTint(stage.status, palette: palette),
                            systemImage: statusIcon(stage.status)
                        )
                    }
                    Text(stage.detail)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text("Build Pipeline Stages")
                Spacer(minLength: 4)
                Text(result.isRemote ? "REMOTE" : "LOCAL")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(result.isRemote ? palette.statusWarning : palette.accent)
            }
        }

        Section {
            CollapsibleLogView(
                title: result.isRemote ? "Remote Build Preflight Log" : "Build Preflight Log",
                rawLog: result.logText,
                initiallyExpanded: false
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
        }

        Section("Compiler Diagnostics (\(combinedDiagnostics.count))") {
            if combinedDiagnostics.isEmpty {
                Text("No Swift/Clang file:line diagnostics parsed from the latest log.")
                    .font(.subheadline)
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
                                    .font(.caption.monospaced().weight(.medium))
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
                    }
                    .tint(palette.primaryText)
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

/// Native `List` section listing installed verified SDKs with rich capability/provenance badges,
/// inspection navigation, rollback, and direct navigation to the full iOS 27 SDK Manager.
struct BuildSDKManagerCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let installedSDKs: [InstalledSDKRecord]
    let onRefresh: () -> Void
    let onRequestRollback: (InstalledSDKRecord) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Section {
            NavigationLink {
                SDKManagerView(appState: appState)
            } label: {
                Label("Manage & Download iOS 27 SDKs", systemImage: "shippingbox.and.arrow.backward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }

            if installedSDKs.isEmpty {
                Text("No verified external SDKs installed in Application Support/Rivet/SDKs yet.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(installedSDKs) { sdk in
                    VStack(alignment: .leading, spacing: 6) {
                        NavigationLink {
                            SDKDetailInspectorView(appState: appState, sdk: sdk)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(SDKDisplayFormatting.rowTitle(for: sdk))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.primaryText)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(palette.tertiaryText)
                                        .accessibilityHidden(true)
                                }
                                SDKInstalledBadgeStrip(sdk: sdk, palette: palette, includeActiveState: true)
                            }
                        }

                        InspectorKeyValueRow(label: "Target Triple", value: sdk.targetTriple, isTechnicalLTR: true)
                        InspectorKeyValueRow(
                            label: "Deployment Range",
                            value: SDKDisplayFormatting.deploymentRange(for: sdk),
                            isTechnicalLTR: true
                        )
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
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }

            Button(action: onRefresh) {
                Label("Refresh Installed SDKs", systemImage: "arrow.clockwise")
            }
            .foregroundStyle(palette.accent)
        } header: {
            Text("SDK Manager (\(installedSDKs.count))")
        } footer: {
            Text("Proprietary Apple SDKs are never bundled or redistributed inside Rivet. Download official iOS 27 SDK chunks directly via Apple Sign-In or import from your Mac.")
        }
    }
}
