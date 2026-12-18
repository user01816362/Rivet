import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Expandable Mach-O binary & slice inspector displaying load commands, segments/sections,
/// linked dylibs & rpaths, symbols, code signature entitlements, and an "Open in Hex Viewer" trigger.
struct MachOBinaryDisclosureCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let binary: MachOBinaryReport
    let onOpenHexViewer: () -> Void
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var isExpanded = true

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        InspectorBadgePill(
                            text: binary.isUniversalFat ? (binary.isFat64 ? "Universal FAT64" : "Universal FAT") : "Thin Mach-O",
                            tint: palette.graphiteAccent
                        )
                        InspectorBadgePill(
                            text: "\(binary.slices.count) Slice(s)",
                            tint: palette.secondaryText
                        )
                        Spacer(minLength: 4)
                        Button(action: onOpenHexViewer) {
                            Label("Open in Hex Viewer", systemImage: "number.square")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ForEach(Array(binary.slices.enumerated()), id: \.offset) { _, slice in
                        MachOSliceDetailSection(
                            binaryPath: binary.relativePath,
                            artifactDigest: binary.artifactDigest,
                            slice: slice,
                            onInspectCoordinate: onInspectCoordinate
                        )
                    }
                }
                .padding(.top, 10)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: binary.relativePath)
                        .font(.footnote.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .multilineTextAlignment(.leading)
                        .rivetTechnicalLTR()
                    Text(
                        verbatim: "\(InspectorFormatting.formatBytes(binary.totalBytes, locale: locale)) · \(binary.slices.map(\.architecture).joined(separator: ", "))"
                    )
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
                }
            }
            .tint(palette.graphiteAccent)
            .padding(12)
        }
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }
}

/// Detailed single-architecture Mach-O slice readout (UUID, Build Version, Encryption, Segments, Dylibs, Symbols, Entitlements).
private struct MachOSliceDetailSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let binaryPath: String
    let artifactDigest: String
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var showAllSymbols = false
    @State private var showSections = true
    @State private var showLibraries = true
    @State private var showSymbols = false
    @State private var showEntitlements = true

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 10) {
            sliceHeaderView(palette: palette)
            loadCommandsSummaryView(palette: palette)
            Divider().overlay { palette.hairline }
            segmentsDisclosureView(palette: palette)
            librariesDisclosureView(palette: palette)
            symbolsDisclosureView(palette: palette)
            if let sig = slice.codeSignature {
                entitlementsDisclosureView(sig: sig, palette: palette)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface.opacity(0.65))
        }
    }

    @ViewBuilder
    private func sliceHeaderView(palette: RivetPalette) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(slice.architecture) · \(slice.fileType)")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .rivetTechnicalLTR()
            Spacer(minLength: 4)
            if let enc = slice.encryptionInfo {
                InspectorBadgePill(
                    text: enc.isEncrypted ? "Encrypted (cryptid=\(enc.cryptID))" : "Unencrypted (cryptid=0)",
                    tint: enc.isEncrypted ? palette.statusWarning : palette.statusVerified,
                    systemImage: enc.isEncrypted ? "lock.fill" : "lock.open"
                )
            }
        }
    }

    @ViewBuilder
    private func loadCommandsSummaryView(palette: RivetPalette) -> some View {
        let objcCount = slice.objcMetadata?.classes.count ?? slice.metadataSummary.objcClassCount
        let swiftCount = slice.swiftMetadata?.types.count ?? slice.metadataSummary.swiftTypeDescriptorCount
        VStack(alignment: .leading, spacing: 5) {
            InspectorKeyValueRow(
                label: "Slice Bounds",
                value: "off \(InspectorFormatting.hex(slice.sliceOffset)) · \(InspectorFormatting.formatBytes(slice.sliceSize, locale: locale))",
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(
                label: "LC_UUID",
                value: slice.uuid ?? "Absent",
                isTechnicalLTR: true
            )
            if let bv = slice.buildVersion {
                InspectorKeyValueRow(
                    label: "LC_BUILD_VERSION",
                    value: "\(bv.platform) · minOS \(bv.minOS) · SDK \(bv.sdkVersion)",
                    isTechnicalLTR: true
                )
            }
            if let enc = slice.encryptionInfo {
                InspectorKeyValueRow(
                    label: "LC_ENCRYPTION_INFO_64",
                    value: "cryptid=\(enc.cryptID) off=\(InspectorFormatting.hex(enc.cryptOffset)) size=\(InspectorFormatting.hex(enc.cryptSize))",
                    isTechnicalLTR: true
                )
            }
            InspectorKeyValueRow(
                label: "Metadata Summary",
                value: "ObjC \(objcCount) cls · Swift \(swiftCount) · Exports \(slice.exportedSymbols.count) · Fn \(slice.functionStarts.count)"
            )
            if let hardening = slice.hardening {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        InspectorBadgePill(
                            text: hardening.isPIE ? "PIE" : "No PIE",
                            tint: hardening.isPIE ? palette.statusVerified : palette.statusWarning
                        )
                        InspectorBadgePill(
                            text: hardening.hasStackCanary ? "Canary" : "No Canary",
                            tint: hardening.hasStackCanary ? palette.statusVerified : palette.secondaryText
                        )
                        InspectorBadgePill(
                            text: hardening.usesARC ? "ARC" : "No ARC",
                            tint: hardening.usesARC ? palette.statusVerified : palette.secondaryText
                        )
                        if hardening.hasRestrictSegment {
                            InspectorBadgePill(text: "__RESTRICT", tint: palette.statusVerified)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private func segmentsDisclosureView(palette: RivetPalette) -> some View {
        DisclosureGroup("Segments & Sections (\(slice.segments.count))", isExpanded: $showSections) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(slice.segments.enumerated()), id: \.offset) { _, seg in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            verbatim: "\(seg.name)  vm=\(InspectorFormatting.hex(seg.vmAddress))  fileoff=\(InspectorFormatting.hex(seg.fileOffset))  filesize=\(seg.fileSize)"
                        )
                        .font(.caption2.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()

                        ForEach(Array(seg.sections.enumerated()), id: \.offset) { _, sec in
                            sectionRowButton(sec: sec, palette: palette)
                        }
                    }
                }
            }
            .padding(.top, 4)
        }
        .font(.caption.weight(.semibold))
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func sectionRowButton(sec: MachOSectionInfo, palette: RivetPalette) -> some View {
        Button {
            let absOff = slice.sliceOffset.addingReportingOverflow(sec.fileOffset)
            let coord = EvidenceCoordinate(
                artifactDigest: artifactDigest,
                relativePath: binaryPath,
                architecture: slice.architecture,
                fileOffset: absOff.overflow ? nil : absOff.partialValue,
                virtualAddress: sec.vmAddress,
                certainty: RivetAnalysis.EvidenceCertainty.observed
            )
            onInspectCoordinate(
                InspectedCoordinateItem(
                    title: sec.qualifiedName,
                    detail: "Size \(sec.size) B · vmaddr \(InspectorFormatting.hex(sec.vmAddress)) · fileoff \(InspectorFormatting.hex(sec.fileOffset))",
                    coordinate: coord
                )
            )
        } label: {
            Text(
                verbatim: "  \(sec.qualifiedName)  vm=\(InspectorFormatting.hex(sec.vmAddress))  off=\(InspectorFormatting.hex(sec.fileOffset))  sz=\(sec.size)"
            )
            .font(.caption2.monospaced())
            .foregroundStyle(palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetTechnicalLTR()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func librariesDisclosureView(palette: RivetPalette) -> some View {
        DisclosureGroup(
            "Linked Dylibs (\(slice.linkedLibraries.count)) & Rpaths (\(slice.rpaths.count))",
            isExpanded: $showLibraries
        ) {
            VStack(alignment: .leading, spacing: 4) {
                if !slice.rpaths.isEmpty {
                    Text("LC_RPATH")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    ForEach(Array(slice.rpaths.enumerated()), id: \.offset) { _, rpath in
                        Text(verbatim: rpath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }
                }
                if slice.linkedLibraries.isEmpty {
                    Text("No linked dynamic libraries declared.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(Array(slice.linkedLibraries.enumerated()), id: \.offset) { _, dep in
                        Text(verbatim: "[\(dep.kind.rawValue)] \(dep.path) (\(dep.currentVersion))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }
                }
            }
            .padding(.top, 4)
        }
        .font(.caption.weight(.semibold))
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func symbolsDisclosureView(palette: RivetPalette) -> some View {
        DisclosureGroup(
            "Symbols (\(slice.symbols.count) parsed / \(slice.declaredSymbolCount) declared)",
            isExpanded: $showSymbols
        ) {
            VStack(alignment: .leading, spacing: 4) {
                if !slice.hasSymtab {
                    Text("LC_SYMTAB absent or stripped.")
                        .font(.caption2)
                        .foregroundStyle(palette.statusWarning)
                } else if slice.symbols.isEmpty {
                    Text("No non-empty symbol entries in LC_SYMTAB.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    let visible = showAllSymbols ? slice.symbols : Array(slice.symbols.prefix(40))
                    ForEach(Array(visible.enumerated()), id: \.offset) { _, sym in
                        symbolRowButton(sym: sym, palette: palette)
                    }
                    if slice.symbols.count > 40 {
                        Button(showAllSymbols ? "Show Fewer" : "Show All \(slice.symbols.count) Symbols") {
                            showAllSymbols.toggle()
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.graphiteAccent)
                    }
                }
            }
            .padding(.top, 4)
        }
        .font(.caption.weight(.semibold))
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func symbolRowButton(sym: MachOSymbolRecord, palette: RivetPalette) -> some View {
        Button {
            let coord = EvidenceCoordinate(
                artifactDigest: artifactDigest,
                relativePath: binaryPath,
                architecture: slice.architecture,
                fileOffset: slice.absoluteFileOffset(forVMAddress: sym.address),
                virtualAddress: sym.address,
                certainty: RivetAnalysis.EvidenceCertainty.observed
            )
            onInspectCoordinate(
                InspectedCoordinateItem(
                    title: sym.readableName,
                    detail: "Raw: \(sym.rawName)\nSection: \(sym.sectionName ?? "external")",
                    coordinate: coord
                )
            )
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: sym.readableName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                    .rivetTechnicalLTR()
                Text(
                    verbatim: "\(sym.rawName) · vm \(InspectorFormatting.hex(sym.address)) · \(sym.sectionName ?? "undef")"
                )
                .font(.caption2.monospaced())
                .foregroundStyle(palette.secondaryText)
                .rivetTechnicalLTR()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func entitlementsDisclosureView(sig: MachOCodeSignatureInfo, palette: RivetPalette) -> some View {
        DisclosureGroup(
            "Code Signature & Entitlements (\(sig.entitlements.count))",
            isExpanded: $showEntitlements
        ) {
            VStack(alignment: .leading, spacing: 4) {
                InspectorKeyValueRow(
                    label: "Signature",
                    value: sig.isSigned ? (sig.isAdHoc ? "Signed (Ad-Hoc)" : "Signed") : "Unsigned"
                )
                if let cdID = sig.codeDirectoryIdentifier {
                    InspectorKeyValueRow(label: "CodeDirectory ID", value: cdID, isTechnicalLTR: true)
                }
                if let team = sig.teamIdentifier {
                    InspectorKeyValueRow(label: "Team ID", value: team, isTechnicalLTR: true)
                }
                if let cdHash = sig.codeDirectoryHashHex {
                    InspectorKeyValueRow(
                        label: "SHA-256 CDHash",
                        value: InspectorFormatting.shortDigest(cdHash, prefixLength: 16),
                        isTechnicalLTR: true
                    )
                }
                InspectorKeyValueRow(
                    label: "Format",
                    value: "XML: \(sig.hasEntitlementsXML ? "\(sig.entitlements.count)" : "No") · DER: \(sig.hasEntitlementsDER ? "\(sig.derEntitlements.count)" : "No")"
                )
                ForEach(sig.entitlements.keys.sorted(), id: \.self) { key in
                    InspectorKeyValueRow(
                        label: key,
                        value: sig.entitlements[key] ?? "",
                        isTechnicalLTR: true
                    )
                }
            }
            .padding(.top, 4)
        }
        .font(.caption.weight(.semibold))
        .tint(palette.graphiteAccent)
    }
}
