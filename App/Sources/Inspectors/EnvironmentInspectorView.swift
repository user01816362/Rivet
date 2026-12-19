import Foundation
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Environment planner, execution methods overview (Native iOS RE CLI, Remote SSH PTY,
/// ARM64 Linux Rootfs), retention policy controller, verified ARM64 Linux catalog,
/// and crash-recoverable lease/cleanup workbench built on native `List(.insetGrouped)`.
struct EnvironmentInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState

    @State private var retentionSelection: Int = 0
    @State private var keepUntilDate: Date = Date().addingTimeInterval(7 * 86_400)
    @State private var leaseToCleanup: EnvironmentLeaseRecord? = nil
    @State private var isSSHProfilesPresented: Bool = false

    init(appState: RivetAppState) {
        self.appState = appState
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var runtime: TerminalRuntimeController { appState.terminalRuntime }

    private let requirementLabels: [(id: Int, title: String)] = [
        (0, "Static Metadata"),
        (1, "ARM64 Linux Tools"),
        (2, "Apple Target Build"),
        (3, "Firmware Metadata")
    ]

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        List {
            executionMethodsSection(palette: palette)
            plannerSection(palette: palette)
            retentionControlsSection(palette: palette)

            if let status = inspector.lastStatusMessage ?? runtime.lastStatusMessage, !status.isEmpty {
                Section {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(palette.statusVerified)
                }
            }

            if let error = inspector.lastError ?? runtime.lastError, !error.isEmpty {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(palette.statusError)
                }
            }

            EnvironmentCatalogAndLeasesSection(
                inspector: inspector,
                terminalRuntime: runtime
            ) { lease in
                leaseToCleanup = lease
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .navigationTitle("Environments & Storage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await inspector.reconcileEnvironmentsOnLaunch()
                        appState.showToast("Reconciled environment leases")
                    }
                } label: {
                    Label("Reconcile", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }
        .sheet(isPresented: $isSSHProfilesPresented) {
            SSHProfilesSheet(runtime: runtime) { tabID in
                runtime.selectTab(id: tabID)
                appState.openInspector(.terminal)
            }
        }
        .task {
            syncRetentionSelectionFromModel()
            await inspector.evaluateEnvironmentPlan()
            await runtime.refreshSSHProfiles()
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

    // MARK: - Execution Methods & Runtimes (Transparent 3-Way Comparison)

    @ViewBuilder
    private func executionMethodsSection(palette: RivetPalette) -> some View {
        Section {
            // 1. Native iOS RE CLI
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("Native iOS RE CLI", systemImage: "apple.terminal")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    InspectorBadgePill(text: "Offline · Instant", tint: palette.statusVerified, systemImage: "bolt.fill")
                }
                Text("Built-in pure-Swift Mach-O & POSIX CLI sandboxed to your project: macho, otool, nm, disasm, strings, xxd, plist, git, diff, and core file tools.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Button {
                    Task {
                        _ = await runtime.openNativeRECLISession()
                        appState.openInspector(.terminal)
                    }
                } label: {
                    Label("Open CLI", systemImage: "apple.terminal")
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
                .controlSize(.small)
            }
            .padding(.vertical, 2)

            // 2. Remote SSH (Mac Build Host / Linux Server)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("Remote SSH (Mac / Linux)", systemImage: "server.rack")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    InspectorBadgePill(
                        text: "\(runtime.sshProfiles.count) Saved",
                        tint: runtime.sshProfiles.isEmpty ? palette.secondaryText : palette.accent,
                        systemImage: "network"
                    )
                }
                Text("Real interactive bash, zsh, xcodebuild, lldb, and radare2 PTY sessions via NIOSSH with Keychain Ed25519 keys and TOFU host-key pinning.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                Button {
                    isSSHProfilesPresented = true
                } label: {
                    Label(
                        "Configure SSH Hosts (\(runtime.sshProfiles.count))",
                        systemImage: "server.rack"
                    )
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .padding(.vertical, 2)

            // 3. On-Device ARM64 Linux Rootfs
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Label("On-Device ARM64 Linux Rootfs", systemImage: "shippingbox")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        Spacer(minLength: 4)
                        rootfsHonestyBadge(palette: palette)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Label("On-Device ARM64 Linux Rootfs", systemImage: "shippingbox")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                        rootfsHonestyBadge(palette: palette)
                    }
                }
                Text("Real HTTPS download, mandatory SHA-256 verification, and .tar.gz/.tar.xz extraction into a crash-recoverable lease. iOS does not ship a native Linux kernel; attach an ARM64 runtime or SSH Linux host to execute ELF binaries.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.vertical, 2)
        } header: {
            Text("Execution Methods & Runtimes")
        } footer: {
            Text("Rivet always shows exactly which OS and backend runs each command or build.")
        }
    }

    private func rootfsHonestyBadge(palette: RivetPalette) -> some View {
        InspectorBadgePill(
            text: "Rootfs Provisioning — Attach ARM64 Runtime or SSH Bridge",
            tint: palette.statusWarning,
            systemImage: "exclamationmark.shield"
        )
    }

    // MARK: - Minimum Environment Planner

    @ViewBuilder
    private func plannerSection(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector

        Section {
            Picker("Task Requirement", selection: $vm.selectedEnvRequirementKind) {
                ForEach(requirementLabels, id: \.id) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .onChange(of: vm.selectedEnvRequirementKind) { _, _ in
                Task { await inspector.evaluateEnvironmentPlan() }
            }

            if let decision = inspector.latestEnvPlan {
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
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)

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

                if let image = decision.pinnedImage {
                    InspectorKeyValueRow(
                        label: "Pinned Image",
                        value: "\(image.distributionName) \(image.release) (\(InspectorFormatting.shortDigest(image.expectedSHA256)))",
                        isTechnicalLTR: true
                    )
                }

                if !decision.blockers.isEmpty {
                    ForEach(Array(decision.blockers.enumerated()), id: \.offset) { _, blocker in
                        Label(blocker, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(palette.statusWarning)
                    }
                }

                Button {
                    Task {
                        await inspector.provisionPlannedLease()
                        appState.showToast("Registered durable lease")
                    }
                } label: {
                    Label("Register Durable Lease", systemImage: "shippingbox.and.arrow.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(palette.accent)
            }
        } header: {
            Text("Minimum Environment Planner")
        } footer: {
            Text("Peak formula: Remaining Download + Expanded Staging + Private Copy/Write Growth + Output Staging + 200 MiB Safety Reserve + Overlapping Jobs.")
        }
    }

    // MARK: - Retention Controls

    @ViewBuilder
    private func retentionControlsSection(palette: RivetPalette) -> some View {
        Section {
            Picker("Retention Policy", selection: $retentionSelection) {
                Text("Auto-delete").tag(0)
                Text("Recipe").tag(1)
                Text("Offline").tag(2)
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
                .onChange(of: keepUntilDate) { _, _ in
                    applySelectedRetentionPolicy()
                }
            }

            InspectorKeyValueRow(label: "Private Task State", value: privateStateEffect(for: retentionSelection))
            InspectorKeyValueRow(label: "Shared Base Cache", value: sharedCacheEffect(for: retentionSelection))
        } header: {
            Text("Retention Controls")
        } footer: {
            Text("Default is Auto-delete OS after verified export.")
        }
    }

    private func syncRetentionSelectionFromModel() {
        switch inspector.selectedRetention {
        case .autoDeleteOS: retentionSelection = 0
        case .saveRecipe: retentionSelection = 1
        case .keepOffline: retentionSelection = 2
        case .keepUntil(let date):
            retentionSelection = 3
            keepUntilDate = date
        }
    }

    private func applySelectedRetentionPolicy() {
        let policy: RetentionPolicy
        switch retentionSelection {
        case 1: policy = .saveRecipe
        case 2: policy = .keepOffline
        case 3: policy = .keepUntil(keepUntilDate)
        default: policy = .autoDeleteOS
        }
        inspector.selectedRetention = policy
        Task { await inspector.evaluateEnvironmentPlan() }
    }

    private func privateStateEffect(for selection: Int) -> String {
        switch selection {
        case 1: return "Removed after export; lockfile recipe retained"
        case 2: return "Pinned in Application Support; verified via offline restart"
        case 3: return "Retained until expiry, then collected safely"
        default: return "Deleted after verified export; unexported work preserved"
        }
    }

    private func sharedCacheEffect(for selection: Int) -> String {
        switch selection {
        case 1: return "Stays in evictable Caches (may need network later)"
        case 2: return "Pinned outside Caches so iOS eviction cannot break offline reuse"
        case 3: return "Released when lease expires if no other project pins it"
        default: return "Released once; collected when no active lease references it"
        }
    }
}
