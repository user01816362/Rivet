import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Environment planner, retention policy controller, verified ARM64 Linux catalog,
/// and crash-recoverable lease/cleanup workbench implementing `AGENT-OS.md`.
struct EnvironmentInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var retentionSelection: Int = 0
    @State private var keepUntilDate: Date = Date().addingTimeInterval(7 * 86_400)
    @State private var leaseToCleanup: EnvironmentLeaseRecord? = nil

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }

    private let requirementLabels: [(id: Int, title: String)] = [
        (0, "Static Metadata"),
        (1, "ARM64 Linux Tools"),
        (2, "Apple Target Build"),
        (3, "Firmware Metadata")
    ]

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                plannerCard(palette: palette)
                retentionControlsCard(palette: palette)

                if let status = inspector.lastStatusMessage, !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(palette.statusVerified)
                }
                if let error = inspector.lastError, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(palette.statusError)
                }

                EnvironmentCatalogAndLeasesSection(inspector: inspector) { lease in
                    leaseToCleanup = lease
                }
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle("Environments & Storage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await inspector.reconcileEnvironmentsOnLaunch() }
                } label: {
                    Label("Reconcile", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }
        .task {
            syncRetentionSelectionFromModel()
            await inspector.evaluateEnvironmentPlan()
        }
        .confirmationDialog(
            "Run 6-Step Cleanup Transaction?",
            item: $leaseToCleanup
        ) { lease in
            Button("Clean '\(lease.workingDirectoryName)'", role: .destructive) {
                Task { await inspector.cleanupLease(leaseID: lease.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { lease in
            Text("Follows AGENT-OS.md's crash-recoverable cleanup for '\(lease.workingDirectoryName)'. Retention policy: \(lease.retentionPolicy.displayName). Originals and verified exports are never removed.")
        }
    }

    @ViewBuilder
    private func plannerCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Minimum Environment Planner",
            subtitle: "Selects the smallest compatible backend without silent substitution"
        ) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(requirementLabels, id: \.id) { option in
                        let selected = inspector.selectedEnvRequirementKind == option.id
                        Button {
                            inspector.selectedEnvRequirementKind = option.id
                            Task { await inspector.evaluateEnvironmentPlan() }
                        } label: {
                            Text(option.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? palette.canvas : palette.primaryText)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background {
                                    Capsule(style: .continuous)
                                        .fill(selected ? palette.graphiteAccent : palette.elevatedSurface)
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)

            if let decision = inspector.latestEnvPlan {
                Divider().overlay { palette.hairline }

                HStack(spacing: 8) {
                    Text(decision.selectedBackend.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    InspectorBadgePill(
                        text: decision.canProceed ? "Ready" : "\(decision.blockers.count) Blocker(s)",
                        tint: decision.canProceed ? palette.statusVerified : palette.statusWarning,
                        systemImage: decision.canProceed ? "checkmark.circle" : "exclamationmark.triangle"
                    )
                }

                Text(decision.oneSentenceRationale)
                    .font(.caption)
                    .foregroundStyle(palette.primaryText)

                InspectorKeyValueRow(
                    label: "Network Required",
                    value: decision.requiresNetwork ? "Yes (subject to project policy)" : "No (100% offline)"
                )
                InspectorKeyValueRow(
                    label: "Required Download",
                    value: decision.requiredDownloadBytes.map { InspectorFormatting.formatBytes($0, locale: locale) } ?? "0 bytes"
                )
                InspectorKeyValueRow(
                    label: "Estimated Peak Storage",
                    value: InspectorFormatting.formatBytes(decision.estimatedPeakBytes, locale: locale)
                )
                Text("Peak formula: Remaining Download + Expanded Staging + Private Copy/Write Growth (full-copy fallback budgeted) + Output Staging + 200 MiB Safety Reserve + Overlapping Jobs.")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)

                if let image = decision.pinnedImage {
                    InspectorKeyValueRow(
                        label: "Pinned Image",
                        value: "\(image.distributionName) \(image.release) (\(InspectorFormatting.shortDigest(image.expectedSHA256)))",
                        isTechnicalLTR: true
                    )
                }

                if !decision.blockers.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Recorded Blockers")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.statusWarning)
                        ForEach(Array(decision.blockers.enumerated()), id: \.offset) { _, blocker in
                            Text("• \(blocker)")
                                .font(.caption2)
                                .foregroundStyle(palette.statusWarning)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                            .fill(palette.statusWarning.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    }
                }

                Button {
                    Task { await inspector.provisionPlannedLease() }
                } label: {
                    Label("Register Durable Lease", systemImage: "shippingbox.and.arrow.backward")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
            }
        }
    }

    @ViewBuilder
    private func retentionControlsCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Retention Controls",
            subtitle: "Default: Auto-delete OS after verified export"
        ) {
            Picker("Retention Policy", selection: $retentionSelection) {
                Text("Auto-delete OS").tag(0)
                Text("Save Recipe").tag(1)
                Text("Keep Offline").tag(2)
                Text("Keep Until").tag(3)
            }
            .pickerStyle(.segmented)
            .onChange(of: retentionSelection) { _, _ in
                applySelectedRetentionPolicy()
            }

            if retentionSelection == 3 {
                DatePicker(
                    "Keep Until Date",
                    selection: $keepUntilDate,
                    in: Date()...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .font(.caption)
                .onChange(of: keepUntilDate) { _, _ in
                    applySelectedRetentionPolicy()
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                InspectorKeyValueRow(
                    label: "Private Task State",
                    value: privateStateEffect(for: retentionSelection)
                )
                InspectorKeyValueRow(
                    label: "Shared Base Cache",
                    value: sharedCacheEffect(for: retentionSelection)
                )
            }
        }
    }

    private func syncRetentionSelectionFromModel() {
        switch inspector.selectedRetention {
        case .autoDeleteOS:
            retentionSelection = 0
        case .saveRecipe:
            retentionSelection = 1
        case .keepOffline:
            retentionSelection = 2
        case .keepUntil(let date):
            retentionSelection = 3
            keepUntilDate = date
        }
    }

    private func applySelectedRetentionPolicy() {
        let policy: RetentionPolicy
        switch retentionSelection {
        case 1:
            policy = .saveRecipe
        case 2:
            policy = .keepOffline
        case 3:
            policy = .keepUntil(keepUntilDate)
        default:
            policy = .autoDeleteOS
        }
        inspector.selectedRetention = policy
        Task { await inspector.evaluateEnvironmentPlan() }
    }

    private func privateStateEffect(for selection: Int) -> String {
        switch selection {
        case 1: return "Removed after export; lockfile recipe retained"
        case 2: return "Pinned in Application Support; verified via offline restart"
        case 3: return "Retained until expiry, then collected at next safe opportunity"
        default: return "Deleted after verified export; unexported work preserved"
        }
    }

    private func sharedCacheEffect(for selection: Int) -> String {
        switch selection {
        case 1: return "Stays in evictable Caches (may need network later)"
        case 2: return "Pinned outside Caches so iOS eviction cannot break offline reuse"
        case 3: return "Released when lease expires if no other project pins it"
        default: return "Released once; collected when no active lease or pin references it"
        }
    }
}
