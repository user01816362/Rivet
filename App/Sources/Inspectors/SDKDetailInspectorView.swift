import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Shared display formatting helpers for installed iOS SDK rows, badges, and detail views.
enum SDKDisplayFormatting {
    static func rowTitle(for sdk: InstalledSDKRecord) -> String {
        sdk.name.localizedCaseInsensitiveContains("sdk") ? sdk.name : "\(sdk.name) SDK"
    }

    static func provenanceLabel(for kind: SDKImportSourceKind) -> String {
        switch kind {
        case .appleOfficialXIP: return "Apple Official XIP"
        case .localArchive, .localFolder: return "Mac Import"
        case .openSourceRepo: return "Theos SDK"
        case .customHTTPS: return "HTTPS Verified"
        }
    }

    static func provenanceTint(for kind: SDKImportSourceKind, palette: RivetPalette) -> Color {
        switch kind {
        case .appleOfficialXIP: return palette.statusVerified
        case .localArchive, .localFolder: return palette.accent
        case .openSourceRepo: return palette.statusWarning
        case .customHTTPS: return palette.secondaryText
        }
    }

    static func deploymentRange(for sdk: InstalledSDKRecord) -> String {
        if let first = sdk.validDeploymentTargets.first, let last = sdk.validDeploymentTargets.last, first != last {
            return "iOS \(first)–\(last)"
        }
        return sdk.minimumOS == sdk.version ? "iOS \(sdk.version)" : "iOS \(sdk.minimumOS)–\(sdk.version)"
    }

    static func deploymentTargetsSummary(
        _ targets: [String],
        fallbackMin: String,
        version: String
    ) -> String {
        if targets.isEmpty {
            return fallbackMin == version ? version : "\(fallbackMin)–\(version)"
        }
        if targets.count <= 4 {
            return targets.joined(separator: ", ")
        }
        return "\(targets.first ?? fallbackMin)–\(targets.last ?? version) (\(targets.count) versions)"
    }

    static func phaseTitle(_ phase: SDKInstallPhase, isAppleXIP: Bool) -> String {
        switch phase {
        case .idle: return "Idle"
        case .preparing: return "Preparing"
        case .downloading: return isAppleXIP ? "Fetching Apple XIP Chunks" : "Downloading Archive"
        case .extracting: return "Extracting"
        case .normalizingTBDs: return "Normalizing arm64 .tbd"
        case .verifying: return "Verifying SHA-256"
        case .installing: return "Installing Atomically"
        case .paused: return "Paused"
        case .cancelled: return "Cancelled"
        case .installed: return "Installed"
        case .failed: return "Failed"
        }
    }
}

/// Reusable horizontal strip of native SDK capability and provenance pills.
struct SDKInstalledBadgeStrip: View {
    let sdk: InstalledSDKRecord
    let palette: RivetPalette
    var includeActiveState: Bool = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if includeActiveState {
                    InspectorBadgePill(
                        text: sdk.isActive ? "Active" : "Inactive",
                        tint: sdk.isActive ? palette.statusVerified : palette.secondaryText,
                        systemImage: sdk.isActive ? "checkmark.circle.fill" : "circle"
                    )
                }
                InspectorBadgePill(
                    text: SDKDisplayFormatting.provenanceLabel(for: sdk.sourceKind),
                    tint: SDKDisplayFormatting.provenanceTint(for: sdk.sourceKind, palette: palette)
                )
                if sdk.tbdNormalizedForArm64 {
                    InspectorBadgePill(text: "arm64 TBD", tint: palette.accent)
                }
                if sdk.hasSwiftTesting {
                    InspectorBadgePill(text: "Swift Testing", tint: palette.statusVerified)
                }
            }
            .padding(.vertical, 1)
        }
    }
}

/// Detailed inspector for an installed iOS SDK showing `SDKSettings` metadata,
/// SHA-256 provenance, `arm64-ios` TBD normalization & Swift Testing status,
/// searchable `System/Library/Frameworks` browser, and lifecycle actions.
struct SDKDetailInspectorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let sdk: InstalledSDKRecord

    @State private var frameworkSearchText = ""
    @State private var showSDKSettings = false
    @State private var pendingDeleteSDK: InstalledSDKRecord? = nil
    @State private var pendingRollbackSDK: InstalledSDKRecord? = nil

    private var sdkVM: SDKInspectorViewModel { appState.sdkViewModel }

    private var currentSDK: InstalledSDKRecord {
        sdkVM.installedSDKs.first(where: { $0.id == sdk.id }) ?? sdk
    }

    private var activeSummary: SDKInspectionSummary? {
        guard let summary = sdkVM.selectedInspection, summary.sdkID == sdk.id else { return nil }
        return summary
    }

    private var filteredFrameworks: [SDKFrameworkInfo] {
        guard let frameworks = activeSummary?.frameworks else { return [] }
        let query = frameworkSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? frameworks : frameworks.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let record = currentSDK

        List {
            metadataSection(record: record, palette: palette)
            sdkSettingsSection(palette: palette)
            frameworksSection(palette: palette)
            actionsSection(record: record, palette: palette)
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .searchable(text: $frameworkSearchText, prompt: "Filter frameworks")
        .navigationTitle(SDKDisplayFormatting.rowTitle(for: record))
        .navigationSubtitle(record.canonicalName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sdk.id) {
            await sdkVM.inspectSDK(id: sdk.id)
        }
        .confirmationDialog("Delete Installed SDK?", item: $pendingDeleteSDK) { target in
            Button("Delete \(target.name)", role: .destructive) {
                Task {
                    if await sdkVM.deleteSDK(id: target.id, deleteBackup: false) {
                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                        appState.showToast("Deleted \(target.name)")
                        dismiss()
                    }
                }
            }
            Button("Delete SDK & Backup", role: .destructive) {
                Task {
                    if await sdkVM.deleteSDK(id: target.id, deleteBackup: true) {
                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                        appState.showToast("Deleted \(target.name) & backup")
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Removes '\(target.name)' (\(target.targetTriple)) from Rivet's SDK store and clears its module cache.")
        }
        .confirmationDialog("Rollback Installed SDK?", item: $pendingRollbackSDK) { target in
            Button("Rollback \(target.name)", role: .destructive) {
                Task {
                    if let restored = await sdkVM.rollbackSDK(id: target.id) {
                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                        appState.showToast("Rolled back \(restored.name)")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Restores the retained .previous copy of '\(target.name)' archived during the last atomic swap.")
        }
    }

    @ViewBuilder
    private func metadataSection(record: InstalledSDKRecord, palette: RivetPalette) -> some View {
        let targets = activeSummary?.validDeploymentTargets ?? record.validDeploymentTargets
        let productBuild = activeSummary?.productBuildVersion ?? record.productBuildVersion
        let hasTesting = activeSummary?.hasSwiftTesting ?? record.hasSwiftTesting
        let byteSize = activeSummary?.totalByteSize ?? record.byteSize

        Section("SDK Metadata") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    InspectorBadgePill(
                        text: record.isActive ? "Active" : "Inactive",
                        tint: record.isActive ? palette.statusVerified : palette.secondaryText,
                        systemImage: record.isActive ? "checkmark.circle.fill" : "circle"
                    )
                    InspectorBadgePill(
                        text: SDKDisplayFormatting.provenanceLabel(for: record.sourceKind),
                        tint: SDKDisplayFormatting.provenanceTint(for: record.sourceKind, palette: palette)
                    )
                    InspectorBadgePill(
                        text: record.tbdNormalizedForArm64 ? "arm64 TBD" : "Original TBDs",
                        tint: record.tbdNormalizedForArm64 ? palette.statusVerified : palette.secondaryText
                    )
                    InspectorBadgePill(
                        text: hasTesting ? "Swift Testing" : "No Swift Testing",
                        tint: hasTesting ? palette.statusVerified : palette.secondaryText
                    )
                }
                .padding(.vertical, 2)
            }

            InspectorKeyValueRow(label: "Canonical Name", value: activeSummary?.canonicalName ?? record.canonicalName, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Version", value: activeSummary?.version ?? record.version, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Product Build", value: productBuild ?? "Not specified", isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Target Triple", value: record.targetTriple, isTechnicalLTR: true)
            InspectorKeyValueRow(
                label: "Deployment Targets",
                value: SDKDisplayFormatting.deploymentTargetsSummary(targets, fallbackMin: record.minimumOS, version: record.version),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(label: "Disk Size", value: InspectorFormatting.formatBytes(byteSize, locale: locale))
            if let summary = activeSummary {
                InspectorKeyValueRow(label: "usr/lib Stubs", value: "\(summary.usrLibStubCount) .tbd files")
            }
            InspectorKeyValueRow(label: "Installed SHA-256", value: record.sha256, isTechnicalLTR: true)
            if let archiveSHA = record.sourceArchiveSHA256, !archiveSHA.isEmpty {
                InspectorKeyValueRow(label: "Archive SHA-256", value: archiveSHA, isTechnicalLTR: true)
            }
            InspectorKeyValueRow(label: "Provenance", value: record.provenance)
            InspectorKeyValueRow(label: "Compiler Pairing", value: record.compilerPairing, isTechnicalLTR: true)
        }
    }

    @ViewBuilder
    private func sdkSettingsSection(palette: RivetPalette) -> some View {
        let sortedSettings = (activeSummary?.sdkSettings ?? [:]).sorted { $0.key < $1.key }

        Section {
            DisclosureGroup("SDKSettings Keys (\(sortedSettings.count))", isExpanded: $showSDKSettings) {
                if sdkVM.isInspectingSDK && activeSummary == nil {
                    ProgressView("Parsing SDKSettings…")
                        .font(.subheadline)
                } else if sortedSettings.isEmpty {
                    Text("No flat SDKSettings properties parsed for this SDK.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(sortedSettings, id: \.key) { pair in
                        InspectorKeyValueRow(label: pair.key, value: pair.value, isTechnicalLTR: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func frameworksSection(palette: RivetPalette) -> some View {
        let totalCount = activeSummary?.frameworks.count ?? currentSDK.frameworkCount

        Section {
            if sdkVM.isInspectingSDK && activeSummary == nil {
                ProgressView("Scanning System/Library/Frameworks…")
                    .font(.subheadline)
            } else if filteredFrameworks.isEmpty {
                Text(frameworkSearchText.isEmpty
                     ? "No frameworks discovered inside System/Library/Frameworks."
                     : "No frameworks match '\(frameworkSearchText)'.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(filteredFrameworks) { framework in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: framework.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        HStack(spacing: 6) {
                            if framework.hasTBD {
                                InspectorBadgePill(text: ".tbd", tint: palette.accent)
                            }
                            if framework.hasHeaders {
                                InspectorBadgePill(text: "Headers", tint: palette.statusVerified)
                            }
                            if framework.hasSwiftModule {
                                InspectorBadgePill(text: ".swiftmodule", tint: palette.statusWarning)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text(frameworkSearchText.isEmpty
                 ? "System/Library/Frameworks (\(totalCount))"
                 : "Frameworks (\(filteredFrameworks.count) of \(totalCount))")
        }
    }

    @ViewBuilder
    private func actionsSection(record: InstalledSDKRecord, palette: RivetPalette) -> some View {
        Section("Actions") {
            Button {
                Task {
                    if let updated = await sdkVM.setActiveSDK(id: record.id) {
                        appState.inspectorViewModel.installedSDKs = sdkVM.installedSDKs
                        appState.showToast("Activated \(updated.name)")
                    }
                }
            } label: {
                Label(
                    record.isActive ? "Active SDK" : "Set Active SDK",
                    systemImage: record.isActive ? "checkmark.seal.fill" : "checkmark.circle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
            .disabled(record.isActive)

            Button {
                Task {
                    let freed = await sdkVM.clearModuleCache(for: record.id)
                    let msg = freed > 0
                        ? "Cleared \(InspectorFormatting.formatBytes(freed, locale: locale)) module cache"
                        : "Module cache already empty"
                    appState.showToast(msg)
                }
            } label: {
                Label("Clear Module Cache", systemImage: "internaldrive")
            }

            Button {
                pendingRollbackSDK = record
            } label: {
                Label("Rollback to .previous", systemImage: "arrow.uturn.backward")
            }

            Button(role: .destructive) {
                pendingDeleteSDK = record
            } label: {
                Label("Delete SDK", systemImage: "trash")
            }
        }
    }
}
