import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Native `List` sections for the Verified ARM64 Linux catalog and host-owned durable leases / 6-step cleanup.
struct EnvironmentCatalogAndLeasesSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inspector: InspectorViewModel
    let onRequestCleanup: (EnvironmentLeaseRecord) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        linuxCatalogSection(palette: palette)
        activeLeasesSection(palette: palette)
    }

    @ViewBuilder
    private func linuxCatalogSection(palette: RivetPalette) -> some View {
        Section {
            ForEach(inspector.linuxCatalog) { image in
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text("\(image.distributionName) \(image.release)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer(minLength: 4)
                            InspectorBadgePill(
                                text: image.deviceVerificationStatus,
                                tint: palette.statusWarning,
                                systemImage: "iphone.and.ipad"
                            )
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(image.distributionName) \(image.release)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                            InspectorBadgePill(
                                text: image.deviceVerificationStatus,
                                tint: palette.statusWarning,
                                systemImage: "iphone.and.ipad"
                            )
                        }
                    }

                    InspectorKeyValueRow(label: "Arch", value: image.architecture, isTechnicalLTR: true)
                    InspectorKeyValueRow(
                        label: "Pinned SHA-256",
                        value: image.expectedSHA256,
                        isTechnicalLTR: true
                    )
                    InspectorKeyValueRow(
                        label: "Download / Expanded",
                        value: "\(InspectorFormatting.formatBytes(image.downloadBytes, locale: locale)) / \(InspectorFormatting.formatBytes(image.expandedBytes, locale: locale))"
                    )
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Verified ARM64 Linux Catalog")
        } footer: {
            Text("Installing a Linux distribution prepares a private guest environment inside Rivet; it never modifies the device OS, and an ARM64 label never implies native iOS execution.")
        }
    }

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
                HStack(spacing: 8) {
                    leaseActionControls(lease)
                }
                VStack(alignment: .leading, spacing: 6) {
                    leaseActionControls(lease)
                }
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
        case .ready, .retainedOffline, .recipeSaved, .deleted:
            return palette.statusVerified
        case .running, .provisioning, .exportingOutputs, .shuttingDown:
            return palette.accent
        case .recoveryNeeded, .quarantined, .queuedForDeletion:
            return palette.statusWarning
        case .planned:
            return palette.secondaryText
        }
    }
}
