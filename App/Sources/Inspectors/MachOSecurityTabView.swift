import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Native `List` sections rendering the **Security** tab showing `MachOHardeningPosture`, Team ID,
/// SHA-256 CDHash, XML vs DER Entitlements comparison, and `.mobileprovision` summary & drift.
struct MachOSecurityTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inventory: ArtifactInventory
    let slice: MachOSliceReport

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        hardeningSection(palette: palette)
        codeSignatureEntitlementsSection(palette: palette)
        provisioningSection(palette: palette)
    }

    @ViewBuilder
    private func hardeningSection(palette: RivetPalette) -> some View {
        let h = slice.hardening
        let teamID = h?.teamIdentifier ?? slice.codeSignature?.teamIdentifier
        let cdHash = h?.codeDirectoryHashHex ?? slice.codeSignature?.codeDirectoryHashHex

        Section("Binary Hardening Posture") {
            if let enc = slice.encryptionInfo {
                HStack {
                    Text("Encryption")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 4)
                    InspectorBadgePill(
                        text: enc.isEncrypted ? "Encrypted" : "Unencrypted",
                        tint: enc.isEncrypted ? palette.statusWarning : palette.statusVerified,
                        systemImage: enc.isEncrypted ? "lock.fill" : "lock.open"
                    )
                }
            }

            if let h {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        postureBadge("PIE", enabled: h.isPIE, palette: palette)
                        postureBadge("Stack Canary", enabled: h.hasStackCanary, palette: palette)
                        postureBadge("ARC", enabled: h.usesARC, palette: palette)
                        postureBadge("__RESTRICT", enabled: h.hasRestrictSegment, palette: palette)
                        postureBadge("2-Level NS", enabled: h.isTwoLevelNamespace, palette: palette)
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
            } else {
                Text("Hardening posture metadata unavailable for this cached slice.")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }

            InspectorKeyValueRow(label: "Team ID", value: teamID ?? "None", isTechnicalLTR: true)
            InspectorKeyValueRow(label: "SHA-256 CDHash", value: cdHash ?? "Absent", isTechnicalLTR: true)
        }
    }

    @ViewBuilder
    private func codeSignatureEntitlementsSection(palette: RivetPalette) -> some View {
        Section {
            if let sig = slice.codeSignature {
                HStack(spacing: 6) {
                    InspectorBadgePill(
                        text: sig.isSigned ? (sig.isAdHoc ? "Ad-Hoc Signed" : "Signed") : "Unsigned",
                        tint: sig.isSigned ? palette.statusVerified : palette.statusWarning
                    )
                    InspectorBadgePill(
                        text: "XML: \(sig.entitlements.count)",
                        tint: sig.hasEntitlementsXML ? palette.accent : palette.secondaryText
                    )
                    InspectorBadgePill(
                        text: "DER: \(sig.derEntitlements.count)",
                        tint: sig.hasEntitlementsDER ? palette.accent : palette.secondaryText
                    )
                }

                let allKeys = Array(Set(sig.entitlements.keys).union(sig.derEntitlements.keys)).sorted()
                if allKeys.isEmpty {
                    Text("No XML or DER entitlements embedded in LC_CODE_SIGNATURE.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(allKeys, id: \.self) { key in
                        let xmlVal = sig.entitlements[key]
                        let derVal = sig.derEntitlements[key]
                        let matches = xmlVal == derVal
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: key)
                                    .font(.footnote.monospaced().weight(.semibold))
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
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
            }
        } header: {
            Text("Code Signature & Entitlements")
        } footer: {
            if let cdID = slice.codeSignature?.codeDirectoryIdentifier {
                Text("CodeDirectory: \(cdID)")
            }
        }
    }

    @ViewBuilder
    private func provisioningSection(palette: RivetPalette) -> some View {
        if let prov = inventory.provisioningProfile {
            let signedEnts = slice.codeSignature?.entitlements ?? [:]
            let drift = MobileProvisionParser.compareEntitlements(profile: prov, signedEntitlements: signedEnts)
            let expired = prov.isExpired()

            Section {
                HStack {
                    Text(prov.name ?? prov.relativePath ?? "embedded.mobileprovision")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    InspectorBadgePill(
                        text: expired ? "Expired" : "Active",
                        tint: expired ? palette.statusError : palette.statusVerified
                    )
                }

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

                if drift.isEmpty {
                    Label("Signed entitlements match embedded profile.", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.statusVerified)
                } else {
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
            } header: {
                Text("Provisioning Profile")
            }
        } else {
            Section("Provisioning Profile") {
                Text("No embedded .mobileprovision profile present in this artifact.")
                    .font(.subheadline)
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
