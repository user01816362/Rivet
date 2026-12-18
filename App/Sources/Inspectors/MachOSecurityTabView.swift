import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Renders the **Security** tab showing `MachOHardeningPosture`, Team ID, SHA-256 CDHash,
/// XML vs DER Entitlements comparison, and `.mobileprovision` summary & drift.
struct MachOSecurityTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inventory: ArtifactInventory
    let slice: MachOSliceReport

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            hardeningCard(palette: palette)
            codeSignatureEntitlementsCard(palette: palette)
            provisioningCard(palette: palette)
        }
    }

    @ViewBuilder
    private func hardeningCard(palette: RivetPalette) -> some View {
        let h = slice.hardening
        let teamID = h?.teamIdentifier ?? slice.codeSignature?.teamIdentifier
        let cdHash = h?.codeDirectoryHashHex ?? slice.codeSignature?.codeDirectoryHashHex

        InspectorSectionCard(
            title: "Binary Hardening Posture",
            subtitle: "Header flags, imports & CodeDirectory metadata"
        ) {
            if let enc = slice.encryptionInfo {
                InspectorBadgePill(
                    text: enc.isEncrypted ? "Encrypted" : "Unencrypted",
                    tint: enc.isEncrypted ? palette.statusWarning : palette.statusVerified,
                    systemImage: enc.isEncrypted ? "lock.fill" : "lock.open"
                )
            }
        } content: {
            if let h {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        postureBadge("PIE", enabled: h.isPIE, palette: palette)
                        postureBadge("Stack Canary", enabled: h.hasStackCanary, palette: palette)
                        postureBadge("ARC", enabled: h.usesARC, palette: palette)
                        postureBadge("__RESTRICT", enabled: h.hasRestrictSegment, palette: palette)
                        postureBadge("2-Level NS", enabled: h.isTwoLevelNamespace, palette: palette)
                    }
                }
                .scrollIndicators(.hidden)
            } else {
                Text("Hardening posture metadata unavailable for this cached slice.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            Divider().overlay { palette.hairline }
            InspectorKeyValueRow(label: "Team ID", value: teamID ?? "None", isTechnicalLTR: true)
            InspectorKeyValueRow(label: "SHA-256 CDHash", value: cdHash ?? "Absent", isTechnicalLTR: true)
        }
    }

    @ViewBuilder
    private func codeSignatureEntitlementsCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Code Signature & XML vs DER Entitlements",
            subtitle: slice.codeSignature?.codeDirectoryIdentifier ?? "No CodeDirectory"
        ) {
            if let sig = slice.codeSignature {
                HStack(spacing: 6) {
                    InspectorBadgePill(
                        text: sig.isSigned ? (sig.isAdHoc ? "Ad-Hoc Signed" : "Signed") : "Unsigned",
                        tint: sig.isSigned ? palette.statusVerified : palette.statusWarning
                    )
                    InspectorBadgePill(
                        text: "XML: \(sig.entitlements.count)",
                        tint: sig.hasEntitlementsXML ? palette.graphiteAccent : palette.secondaryText
                    )
                    InspectorBadgePill(
                        text: "DER: \(sig.derEntitlements.count)",
                        tint: sig.hasEntitlementsDER ? palette.graphiteAccent : palette.secondaryText
                    )
                }

                let allKeys = Array(Set(sig.entitlements.keys).union(sig.derEntitlements.keys)).sorted()
                if allKeys.isEmpty {
                    Text("No XML or DER entitlements embedded in LC_CODE_SIGNATURE.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(allKeys, id: \.self) { key in
                        let xmlVal = sig.entitlements[key]
                        let derVal = sig.derEntitlements[key]
                        let matches = xmlVal == derVal
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: key)
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                if sig.hasEntitlementsXML && sig.hasEntitlementsDER && !matches {
                                    InspectorBadgePill(text: "XML/DER Drift", tint: palette.statusWarning)
                                }
                            }
                            if let xmlVal {
                                Text(verbatim: "XML: \(xmlVal)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                            if let derVal, derVal != xmlVal {
                                Text(verbatim: "DER: \(derVal)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.statusWarning)
                                    .rivetTechnicalLTR()
                            }
                        }
                    }
                }
            } else {
                Text("No LC_CODE_SIGNATURE load command present in this slice.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func provisioningCard(palette: RivetPalette) -> some View {
        if let prov = inventory.provisioningProfile {
            let signedEnts = slice.codeSignature?.entitlements ?? [:]
            let drift = MobileProvisionParser.compareEntitlements(profile: prov, signedEntitlements: signedEnts)
            let expired = prov.isExpired()

            InspectorSectionCard(
                title: "Provisioning Profile (.mobileprovision)",
                subtitle: prov.name ?? prov.relativePath ?? "embedded.mobileprovision"
            ) {
                InspectorBadgePill(
                    text: expired ? "Expired" : "Active",
                    tint: expired ? palette.statusError : palette.statusVerified
                )
            } content: {
                if let team = prov.teamName {
                    InspectorKeyValueRow(label: "Team", value: team)
                }
                if !prov.teamIdentifiers.isEmpty {
                    InspectorKeyValueRow(label: "Team IDs", value: prov.teamIdentifiers.joined(separator: ", "), isTechnicalLTR: true)
                }
                if let exp = prov.expirationDate {
                    InspectorKeyValueRow(label: "Expires", value: exp.formatted(date: .abbreviated, time: .shortened))
                }
                InspectorKeyValueRow(
                    label: "Devices",
                    value: prov.provisionsAllDevices ? "All Devices (Enterprise)" : "\(prov.provisionedDeviceCount) provisioned"
                )

                Divider().overlay { palette.hairline }

                if drift.isEmpty {
                    Text("Signed entitlements match embedded .mobileprovision with zero drift.")
                        .font(.caption)
                        .foregroundStyle(palette.statusVerified)
                } else {
                    Text("Profile vs. Signed Entitlement Drift (\(drift.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.statusWarning)
                    ForEach(drift) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: item.entitlementKey)
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                InspectorBadgePill(text: item.changeKind.rawValue.capitalized, tint: palette.statusWarning)
                            }
                            Text(verbatim: "Profile: \(item.provisionedValue ?? "—") · Signed: \(item.signedValue ?? "—")")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                }
            }
        } else {
            InspectorSectionCard(title: "Provisioning Profile") {
                Text("No embedded .mobileprovision profile present in this artifact.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func postureBadge(_ title: String, enabled: Bool, palette: RivetPalette) -> some View {
        InspectorBadgePill(
            text: title,
            tint: enabled ? palette.statusVerified : palette.secondaryText,
            systemImage: enabled ? "checkmark.shield" : "minus.circle"
        )
    }
}
