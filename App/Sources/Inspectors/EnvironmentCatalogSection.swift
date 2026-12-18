import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Verified ARM64 Linux distribution catalog and host-owned durable leases / 6-step cleanup section.
struct EnvironmentCatalogAndLeasesSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inspector: InspectorViewModel
    let onRequestCleanup: (EnvironmentLeaseRecord) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            linuxCatalogCard(palette: palette)
            activeLeasesCard(palette: palette)
        }
    }

    @ViewBuilder
    private func linuxCatalogCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Verified ARM64 Linux Catalog",
            subtitle: "Pinned SHA-256 rootfs images · no unverified latest substitution"
        ) {
            InspectorBadgePill(
                text: "No-JIT Baseline",
                tint: palette.graphiteAccent,
                systemImage: "cpu"
            )
        } content: {
            Text("Installing a Linux distribution prepares a private guest environment inside Rivet; it never modifies the device OS, and an ARM64 label never implies native iOS execution.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            ForEach(inspector.linuxCatalog) { image in
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Text("\(image.distributionName) \(image.release)")
                                .font(.caption.weight(.semibold))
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
                                .font(.caption.weight(.semibold))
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
                if image.id != inspector.linuxCatalog.last?.id {
                    Divider().overlay { palette.hairline }
                }
            }
        }
    }

    @ViewBuilder
    private func activeLeasesCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Active Leases & 6-Step Cleanup",
            subtitle: "\(inspector.activeLeases.count) durable lease(s) registered in Application Support"
        ) {
            Button {
                Task { await inspector.reconcileEnvironmentsOnLaunch() }
            } label: {
                Label("Reconcile", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        } content: {
            if !inspector.storageEstimateNote.isEmpty {
                Text(inspector.storageEstimateNote)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                            .fill(palette.elevatedSurface)
                    }
            }

            Text("6-step crash-recoverable cleanup: (1) Host-owned registry → (2) Stop & flush guest → (3) Stage & SHA-256 verify outputs → (4) Durable deletion queue → (5) Delete & release base once → (6) Reconcile & report estimates.")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)

            if inspector.activeLeases.isEmpty {
                Text("No active task environment leases recorded for this project.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(inspector.activeLeases) { lease in
                    leaseRow(lease, palette: palette)
                    if lease.id != inspector.activeLeases.last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func leaseRow(_ lease: EnvironmentLeaseRecord, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: lease.workingDirectoryName)
                    .font(.caption.monospaced().weight(.semibold))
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
                Text("Contains unexported work — protected from automatic deletion.")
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
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)

        Button(role: .destructive) {
            onRequestCleanup(lease)
        } label: {
            Label("Run 6-Step Cleanup", systemImage: "trash")
                .font(.caption2.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func leaseStateTint(_ state: EnvironmentTaskState, palette: RivetPalette) -> Color {
        switch state {
        case .ready, .retainedOffline, .recipeSaved, .deleted:
            return palette.statusVerified
        case .running, .provisioning, .exportingOutputs, .shuttingDown:
            return palette.graphiteAccent
        case .recoveryNeeded, .quarantined, .queuedForDeletion:
            return palette.statusWarning
        case .planned:
            return palette.secondaryText
        }
    }
}
