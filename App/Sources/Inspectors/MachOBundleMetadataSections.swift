import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Native `List` sections rendering bundle metadata, encryption/analysis boundary warnings,
/// separate `PlugIns/*.appex` extensions, embedded frameworks, privacy manifests, and localizations.
struct MachOBundleMetadataHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inventory: ArtifactInventory

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let encryptedSlices = inventory.binaries
            .flatMap(\.slices)
            .filter { $0.encryptionInfo?.isEncrypted == true }
            .count

        Section {
            HStack {
                Text(inventory.bundle?.displayName ?? inventory.artifactName)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                Spacer(minLength: 6)
                InspectorBadgePill(
                    text: encryptedSlices > 0 ? "Encrypted (\(encryptedSlices))" : "Readable",
                    tint: encryptedSlices > 0 ? palette.statusWarning : palette.statusVerified,
                    systemImage: encryptedSlices > 0 ? "lock.shield" : "checkmark.seal"
                )
            }

            InspectorKeyValueRow(
                label: "SHA-256",
                value: InspectorFormatting.shortDigest(inventory.artifactDigest, prefixLength: 16),
                isTechnicalLTR: true
            )
            if let bundle = inventory.bundle {
                InspectorKeyValueRow(label: "Bundle ID", value: bundle.bundleIdentifier ?? "Unknown", isTechnicalLTR: true)
                let versionStr = [bundle.shortVersion, bundle.buildVersion.map { "(\($0))" }]
                    .compactMap { $0 }
                    .joined(separator: " ")
                InspectorKeyValueRow(label: "Version", value: versionStr.isEmpty ? "Unknown" : versionStr, isTechnicalLTR: true)
                InspectorKeyValueRow(label: "Minimum OS", value: bundle.minimumOSVersion ?? "Unknown", isTechnicalLTR: true)
                InspectorKeyValueRow(label: "Executable", value: bundle.executableName ?? "Unknown", isTechnicalLTR: true)
            }
            InspectorKeyValueRow(
                label: "Compressed Size",
                value: InspectorFormatting.formatBytes(inventory.compressedBytes, locale: locale)
            )
            InspectorKeyValueRow(
                label: "Expanded Size",
                value: InspectorFormatting.formatBytes(inventory.expandedBytes, locale: locale)
            )
            InspectorKeyValueRow(
                label: "Inventory Totals",
                value: "\(inventory.entries.count) files · \(inventory.binaries.count) binaries · \(inventory.extensions.count) extensions"
            )
        } header: {
            Text("Bundle Summary")
        } footer: {
            Text("\(inventory.artifactKind.rawValue) · Parser \(inventory.parserVersion)")
        }

        if !inventory.warnings.isEmpty {
            let boundaryCount = inventory.warnings.filter(\.isEncryptionBoundary).count
            Section {
                ForEach(inventory.warnings.prefix(20)) { warning in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: warning.code)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(palette.statusWarning)
                                .rivetTechnicalLTR()
                            if warning.isEncryptionBoundary {
                                InspectorBadgePill(text: "Encrypted", tint: palette.statusWarning)
                            }
                        }
                        Text(verbatim: warning.relativePath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                        Text(warning.message)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText)
                    }
                }
            } header: {
                Text("Encryption & Analysis Boundaries (\(inventory.warnings.count))")
            } footer: {
                if boundaryCount > 0 {
                    Text("\(boundaryCount) encrypted boundary reported — readable metadata remains visible.")
                }
            }
        }
    }
}

/// Native `List` sections rendering `PlugIns/*.appex` extensions, embedded frameworks,
/// privacy manifests, and localization tables.
struct MachOBundleCompanionSections: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inventory: ArtifactInventory

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        if !inventory.extensions.isEmpty {
            Section("App Extensions (\(inventory.extensions.count))") {
                ForEach(inventory.extensions) { ext in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: ext.relativePath)
                            .font(.footnote.monospaced().weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        if let bid = ext.bundleIdentifier {
                            InspectorKeyValueRow(label: "Bundle ID", value: bid, isTechnicalLTR: true)
                        }
                        if let point = ext.extensionPointIdentifier {
                            InspectorKeyValueRow(label: "Extension Point", value: point, isTechnicalLTR: true)
                        }
                        InspectorKeyValueRow(
                            label: "Size",
                            value: "Exp \(InspectorFormatting.formatBytes(ext.expandedBytes, locale: locale)) · Comp \(InspectorFormatting.formatBytes(ext.compressedBytes, locale: locale)) · \(ext.binaries.count) bin"
                        )
                    }
                }
            }
        }

        if !inventory.frameworks.isEmpty {
            Section("Embedded Frameworks (\(inventory.frameworks.count))") {
                ForEach(inventory.frameworks, id: \.rootPath) { fw in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: fw.rootPath)
                            .font(.footnote.monospaced().weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        Text(verbatim: "\(fw.bundleIdentifier ?? "Unknown ID") · v\(fw.shortVersion ?? "?")")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }
                }
            }
        }

        if !inventory.privacyManifests.isEmpty {
            Section("Privacy Manifests (\(inventory.privacyManifests.count))") {
                ForEach(inventory.privacyManifests, id: \.relativePath) { manifest in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: manifest.relativePath)
                            .font(.footnote.monospaced().weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        InspectorKeyValueRow(
                            label: "NSPrivacyTracking",
                            value: manifest.trackingEnabled.map { $0 ? "true" : "false" } ?? "Unspecified"
                        )
                        InspectorKeyValueRow(
                            label: "Accessed APIs",
                            value: manifest.accessedAPITypes.isEmpty
                                ? "None declared"
                                : manifest.accessedAPITypes.keys.sorted().joined(separator: ", "),
                            isTechnicalLTR: !manifest.accessedAPITypes.isEmpty
                        )
                        if !manifest.collectedDataTypes.isEmpty {
                            InspectorKeyValueRow(
                                label: "Collected Data",
                                value: manifest.collectedDataTypes.joined(separator: ", "),
                                isTechnicalLTR: true
                            )
                        }
                    }
                }
            }
        }

        if !inventory.localizations.isEmpty {
            Section("Localizations (\(inventory.localizations.count))") {
                ForEach(inventory.localizations, id: \.relativePath) { loc in
                    InspectorKeyValueRow(
                        label: "\(loc.locale) (\(loc.keyCount) keys)",
                        value: InspectorFormatting.formatBytes(loc.expandedBytes, locale: locale),
                        isTechnicalLTR: true
                    )
                }
            }
        }
    }
}
