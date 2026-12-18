import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Renders bundle hierarchy header, encryption/analysis boundary warnings, separate `PlugIns/*.appex`
/// extensions, embedded frameworks, privacy manifests, and localization tables for `MachOInspectorView`.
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

        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(
                title: inventory.bundle?.displayName ?? inventory.artifactName,
                subtitle: "\(inventory.artifactKind.rawValue) · Parser \(inventory.parserVersion)"
            ) {
                InspectorBadgePill(
                    text: encryptedSlices > 0 ? "Encrypted Slice(s): \(encryptedSlices)" : "Readable",
                    tint: encryptedSlices > 0 ? palette.statusWarning : palette.statusVerified,
                    systemImage: encryptedSlices > 0 ? "lock.shield" : "checkmark.seal"
                )
            } content: {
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
            }

            if !inventory.warnings.isEmpty {
                warningsCard(warnings: inventory.warnings, palette: palette)
            }
        }
    }

    @ViewBuilder
    private func warningsCard(warnings: [AnalysisWarning], palette: RivetPalette) -> some View {
        let boundaryCount = warnings.filter(\.isEncryptionBoundary).count
        InspectorSectionCard(
            title: "Encryption & Analysis Boundaries (\(warnings.count))",
            subtitle: boundaryCount > 0
                ? "\(boundaryCount) encrypted boundary reported — readable metadata remains visible below"
                : "Non-fatal parser boundaries recorded individually"
        ) {
            InspectorBadgePill(text: "Boundary", tint: palette.statusWarning, systemImage: "exclamationmark.triangle")
        } content: {
            ForEach(warnings.prefix(20)) { warning in
                VStack(alignment: .leading, spacing: 2) {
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
                        .font(.caption)
                        .foregroundStyle(palette.primaryText)
                }
            }
        }
    }
}

/// Renders separate `PlugIns/*.appex` extensions, frameworks, privacy manifests, and localizations.
struct MachOBundleCompanionSections: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inventory: ArtifactInventory

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            if !inventory.extensions.isEmpty {
                InspectorSectionCard(
                    title: "App Extensions (PlugIns/*.appex)",
                    subtitle: "\(inventory.extensions.count) extension(s) recorded separately"
                ) {
                    ForEach(inventory.extensions) { ext in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: ext.relativePath)
                                .font(.caption.monospaced().weight(.semibold))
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
                        if ext.id != inventory.extensions.last?.id {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }

            if !inventory.frameworks.isEmpty {
                InspectorSectionCard(title: "Embedded Frameworks (\(inventory.frameworks.count))") {
                    ForEach(inventory.frameworks, id: \.rootPath) { fw in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: fw.rootPath)
                                .font(.caption.monospaced().weight(.medium))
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
                InspectorSectionCard(title: "Privacy Manifests (\(inventory.privacyManifests.count))") {
                    ForEach(inventory.privacyManifests, id: \.relativePath) { manifest in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: manifest.relativePath)
                                .font(.caption.monospaced().weight(.semibold))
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
                InspectorSectionCard(title: "Localizations (\(inventory.localizations.count))") {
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
}
