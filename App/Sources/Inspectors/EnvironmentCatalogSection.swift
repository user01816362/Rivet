import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Native `List` sections for curated Linux tooling presets, the verified 5-distro ARM64 Linux
/// rootfs catalog with live download/SHA-256/extraction progress, and crash-recoverable leases.
struct EnvironmentCatalogAndLeasesSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inspector: InspectorViewModel
    let terminalRuntime: TerminalRuntimeController
    let onRequestCleanup: (EnvironmentLeaseRecord) -> Void

    @State private var selectedPresetID: String = LinuxImageCatalog.portableBinaryAndScriptAnalysisPreset.id

    private var selectedPreset: LinuxToolingRecipePreset? {
        LinuxImageCatalog.curatedToolingPresets.first { $0.id == selectedPresetID }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        presetsSection(palette: palette)
        linuxCatalogSection(palette: palette)
        activeLeasesSection(palette: palette)
    }

    // MARK: - Curated Software Presets

    @ViewBuilder
    private func presetsSection(palette: RivetPalette) -> some View {
        Section {
            Picker("Software Preset", selection: $selectedPresetID) {
                ForEach(LinuxImageCatalog.curatedToolingPresets) { preset in
                    Text(preset.title).tag(preset.id)
                }
            }

            if let preset = selectedPreset {
                Text(preset.summary)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)

                let pinnedSummary = preset.pinnedPackages
                    .sorted(by: { $0.key < $1.key })
                    .map { "\($0.key)==\($0.value)" }
                    .joined(separator: ", ")
                InspectorKeyValueRow(
                    label: "Pinned Packages (\(preset.pinnedPackages.count))",
                    value: pinnedSummary,
                    isTechnicalLTR: true
                )

                Label(preset.scopeBoundaryNote, systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(palette.statusWarning)
            }
        } header: {
            Text("Linux Tooling Presets")
        } footer: {
            Text("Selected preset is embedded into the EnvironmentRecipe lockfile when provisioning a rootfs lease.")
        }
    }

    // MARK: - Verified 5-Distro ARM64 Linux Catalog

    @ViewBuilder
    private func linuxCatalogSection(palette: RivetPalette) -> some View {
        Section {
            ForEach(inspector.linuxCatalog) { image in
                distroRow(image, palette: palette)
            }
        } header: {
            Text("Verified ARM64 Linux Rootfs Catalog (\(inspector.linuxCatalog.count))")
        } footer: {
            Text("Provisioning downloads a pinned ARM64 .tar.gz/.tar.xz archive, verifies SHA-256, and extracts into a host-owned lease. It never modifies iOS and never fakes local ELF execution.")
        }
    }

    @ViewBuilder
    private func distroRow(_ image: VerifiedLinuxImage, palette: RivetPalette) -> some View {
        let state = terminalRuntime.linuxProvisionStateByImageID[image.id] ?? .rootfsNotDownloaded
        let isThisProvisioning = terminalRuntime.isProvisioningLinux && terminalRuntime.activeProvisionImageID == image.id

        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text("\(image.distributionName) \(image.release)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    supportStatePill(state, palette: palette)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(image.distributionName) \(image.release)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    supportStatePill(state, palette: palette)
                }
            }

            InspectorKeyValueRow(label: "Arch", value: image.architecture, isTechnicalLTR: true)
            InspectorKeyValueRow(
                label: "Pinned SHA-256",
                value: InspectorFormatting.shortDigest(image.expectedSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(
                label: "Download / Expanded",
                value: "\(InspectorFormatting.formatBytes(image.downloadBytes, locale: locale)) / \(InspectorFormatting.formatBytes(image.expandedBytes, locale: locale))"
            )

            if isThisProvisioning {
                provisioningProgressView(palette: palette)
            } else {
                if case .rootfsExtractedAwaitingRuntime = state {
                    Text(state.honestExplanation)
                        .font(.caption2)
                        .foregroundStyle(palette.statusWarning)
                } else if case .readyViaSSHBridge = state {
                    Text(state.honestExplanation)
                        .font(.caption2)
                        .foregroundStyle(palette.statusVerified)
                }

                Button {
                    Task {
                        let matchingPreset = selectedPreset?.distributionID == image.id ? selectedPreset : nil
                        await terminalRuntime.provisionLinuxImage(
                            image: image,
                            preset: matchingPreset,
                            retention: inspector.selectedRetention
                        )
                        await inspector.refreshLeasesAndStorageNote()
                    }
                } label: {
                    Label("Download & Extract Rootfs", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(terminalRuntime.isProvisioningLinux || terminalRuntime.isNetworkOptOut)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func provisioningProgressView(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .downloading(let received, let total) = terminalRuntime.activeProvisionPhase,
               let total, total > 0 {
                let fraction = min(1.0, max(0.0, Double(received) / Double(total)))
                ProgressView(value: fraction)
                    .tint(palette.accent)
            } else {
                ProgressView()
                    .tint(palette.accent)
            }

            HStack(spacing: 8) {
                Text(terminalRuntime.activeProvisionMessage ?? "Provisioning ARM64 rootfs…")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                Button(role: .destructive) {
                    Task { await terminalRuntime.cancelLinuxProvisioning() }
                } label: {
                    Label("Cancel", systemImage: "xmark.circle")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.top, 2)
    }

    private func supportStatePill(_ state: LinuxRuntimeSupportState, palette: RivetPalette) -> some View {
        switch state {
        case .rootfsNotDownloaded:
            return InspectorBadgePill(
                text: state.displayTitle,
                tint: palette.secondaryText,
                systemImage: "icloud.and.arrow.down"
            )
        case .downloading:
            return InspectorBadgePill(
                text: state.displayTitle,
                tint: palette.accent,
                systemImage: "arrow.down.circle"
            )
        case .rootfsExtractedAwaitingRuntime:
            return InspectorBadgePill(
                text: state.displayTitle,
                tint: palette.statusWarning,
                systemImage: "shippingbox.fill"
            )
        case .readyViaSSHBridge:
            return InspectorBadgePill(
                text: state.displayTitle,
                tint: palette.statusVerified,
                systemImage: "network"
            )
        }
    }

    // MARK: - Active Leases & 6-Step Cleanup

    @ViewBuilder
    private func activeLeasesSection(palette: RivetPalette) -> some View {
        Section {
            if !inspector.storageEstimateNote.isEmpty {
                Text(inspector.storageEstimateNote)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            if inspector.activeLeases.isEmpty {
                Text("No active task environment leases recorded for this project.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(inspector.activeLeases) { lease in
                    leaseRow(lease, palette: palette)
                }
            }
        } header: {
            Text("Active Leases & 6-Step Cleanup (\(inspector.activeLeases.count))")
        } footer: {
            Text("6-step crash-recoverable cleanup: (1) Host-owned registry → (2) Stop & flush guest → (3) Stage & SHA-256 verify outputs → (4) Durable deletion queue → (5) Delete & release base once → (6) Reconcile & report estimates.")
        }
    }

    @ViewBuilder
    private func leaseRow(_ lease: EnvironmentLeaseRecord, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: lease.workingDirectoryName)
                    .font(.footnote.monospaced().weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: lease.state.rawValue,
                    tint: leaseStateTint(lease.state, palette: palette)
                )
            }

            InspectorKeyValueRow(label: "Backend", value: lease.backend.displayName)
            InspectorKeyValueRow(label: "Retention", value: lease.retentionPolicy.displayName)
            if lease.isPinnedOffline {
                InspectorKeyValueRow(
                    label: "Offline Restart",
                    value: lease.offlineRestartVerified ? "Verified offline" : "Pending network-disabled restart"
                )
            }
            if lease.hasUnexportedChanges {
                Label("Contains unexported work — protected from automatic deletion.", systemImage: "exclamationmark.shield")
                    .font(.caption2)
                    .foregroundStyle(palette.statusWarning)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { leaseActionControls(lease) }
                VStack(alignment: .leading, spacing: 6) { leaseActionControls(lease) }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func leaseActionControls(_ lease: EnvironmentLeaseRecord) -> some View {
        Menu {
            Button("Auto-delete OS") {
                Task { await inspector.updateLeaseRetention(leaseID: lease.id, policy: .autoDeleteOS) }
            }
            Button("Save Recipe") {
                Task { await inspector.updateLeaseRetention(leaseID: lease.id, policy: .saveRecipe) }
            }
            Button("Keep Offline") {
                Task { await inspector.updateLeaseRetention(leaseID: lease.id, policy: .keepOffline) }
            }
            Button("Keep Until (+7 Days)") {
                let target = Date().addingTimeInterval(7 * 86_400)
                Task { await inspector.updateLeaseRetention(leaseID: lease.id, policy: .keepUntil(target)) }
            }
        } label: {
            Label("Retention", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.glass)
        .controlSize(.small)

        Button(role: .destructive) {
            onRequestCleanup(lease)
        } label: {
            Label("Run 6-Step Cleanup", systemImage: "trash")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    private func leaseStateTint(_ state: EnvironmentTaskState, palette: RivetPalette) -> Color {
        switch state {
        case .ready, .retainedOffline, .recipeSaved, .deleted: return palette.statusVerified
        case .running, .provisioning, .exportingOutputs, .shuttingDown: return palette.accent
        case .recoveryNeeded, .quarantined, .queuedForDeletion: return palette.statusWarning
        case .planned: return palette.secondaryText
        }
    }
}
