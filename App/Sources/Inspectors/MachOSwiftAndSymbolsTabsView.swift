import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Renders the **Swift** binary metadata tab (`__swift5_types`, fields, conformances, protocols)
/// with 1-tap `SwiftTypes.swift` sheet rendering.
struct MachOSwiftTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let binary: MachOBinaryReport
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void
    let onViewRenderedSource: (RenderedHeaderSheetItem) -> Void

    @State private var filterText = ""
    @State private var showAllTypes = false

    private var dump: SwiftMetadataDump { slice.swiftMetadata ?? .empty }
    private var query: String { filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var filteredTypes: [SwiftTypeInfo] {
        guard !query.isEmpty else { return dump.types }
        return dump.types.filter {
            $0.qualifiedName.lowercased().contains(query)
                || $0.conformances.contains(where: { $0.lowercased().contains(query) })
                || $0.fields.contains(where: { $0.name.lowercased().contains(query) })
        }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(
                title: "Swift 5/6 Binary Metadata",
                subtitle: "\(dump.types.count) types · \(dump.protocols.count) protocols · \(dump.conformances.count) conformances"
            ) {
                Button {
                    let rendered = SwiftMetadataParser.renderSwiftTypes(from: dump, targetName: binary.relativePath)
                    onViewRenderedSource(
                        RenderedHeaderSheetItem(
                            title: "SwiftTypes.swift",
                            subtitle: "\(binary.relativePath) (\(slice.architecture))",
                            sourceText: rendered
                        )
                    )
                } label: {
                    Label("View SwiftTypes.swift", systemImage: "swift")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)
                .disabled(dump.isEmpty)
            } content: {
                if slice.encryptionInfo?.isEncrypted == true {
                    Text("Slice is encrypted (cryptid != 0). Swift metadata sections cannot be decoded statically.")
                        .font(.caption)
                        .foregroundStyle(palette.statusWarning)
                } else if dump.isEmpty {
                    Text("No Swift nominal types, protocols, or conformances decoded in this slice.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    MachOTabFilterField(placeholder: "Filter Swift types, fields, conformances…", text: $filterText)
                }
            }

            if !filteredTypes.isEmpty {
                let visible = showAllTypes ? filteredTypes : Array(filteredTypes.prefix(40))
                InspectorSectionCard(title: "Nominal Types (\(filteredTypes.count))") {
                    ForEach(Array(visible.enumerated()), id: \.offset) { idx, typeInfo in
                        swiftTypeRow(typeInfo, palette: palette)
                        if idx < visible.count - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                    if filteredTypes.count > 40 {
                        Button(showAllTypes ? "Show Fewer" : "Show All \(filteredTypes.count) Types") {
                            showAllTypes.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.graphiteAccent)
                    }
                }
            }

            if !dump.protocols.isEmpty {
                InspectorSectionCard(title: "Swift Protocols (\(dump.protocols.count))") {
                    ForEach(Array(dump.protocols.prefix(40).enumerated()), id: \.offset) { idx, proto in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "protocol \(proto.qualifiedName)")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .rivetTechnicalLTR()
                            if !proto.associatedTypeNames.isEmpty {
                                Text(verbatim: "associatedtype: \(proto.associatedTypeNames.joined(separator: ", "))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                        if idx < min(dump.protocols.count, 40) - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func swiftTypeRow(_ typeInfo: SwiftTypeInfo, palette: RivetPalette) -> some View {
        Button {
            let coord = EvidenceCoordinate(
                artifactDigest: binary.artifactDigest,
                relativePath: binary.relativePath,
                architecture: slice.architecture,
                fileOffset: slice.absoluteFileOffset(forVMAddress: typeInfo.vmAddress),
                virtualAddress: typeInfo.vmAddress,
                certainty: RivetAnalysis.EvidenceCertainty.observed
            )
            let fieldsSummary = typeInfo.fields.prefix(8).map { field in
                "\(field.name): \(field.readableTypeName ?? "Any")"
            }.joined(separator: ", ")
            onInspectCoordinate(
                InspectedCoordinateItem(
                    title: "\(typeInfo.kind.rawValue) \(typeInfo.qualifiedName)",
                    detail: fieldsSummary.isEmpty ? "Conformances: \(typeInfo.conformances.joined(separator: ", "))" : fieldsSummary,
                    coordinate: coord
                )
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    InspectorBadgePill(text: typeInfo.kind.rawValue, tint: palette.graphiteAccent)
                    Text(verbatim: typeInfo.qualifiedName)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                }
                if !typeInfo.conformances.isEmpty {
                    Text(verbatim: ": \(typeInfo.conformances.joined(separator: ", "))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                }
                if !typeInfo.fields.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(typeInfo.fields.prefix(6).enumerated()), id: \.offset) { _, field in
                            let prefix = typeInfo.kind == .enum ? "case" : (field.isVar ? "var" : "let")
                            let typeSuffix = field.readableTypeName.map { ": \($0)" } ?? ""
                            Text(verbatim: "  \(prefix) \(field.name)\(typeSuffix)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.secondaryText)
                                .rivetTechnicalLTR()
                        }
                        if typeInfo.fields.count > 6 {
                            Text("+\(typeInfo.fields.count - 6) more field(s)")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                }
                Text(verbatim: "vm \(InspectorFormatting.hex(typeInfo.vmAddress))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.tertiaryText)
                    .rivetTechnicalLTR()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Renders the **Symbols** tab covering `LC_SYMTAB`, `LC_DYLD_EXPORTS_TRIE`,
/// `LC_DYLD_CHAINED_FIXUPS` imports, and `LC_FUNCTION_STARTS`.
struct MachOSymbolsTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let binary: MachOBinaryReport
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var selectedMode: Int = 0
    @State private var filterText = ""
    @State private var showAll = false

    private var query: String { filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let imports = slice.chainedFixups?.imports ?? []

        InspectorSectionCard(
            title: "Symbols, Exports & Functions",
            subtitle: "\(slice.symbols.count) symtab · \(slice.exportedSymbols.count) exports · \(imports.count) imports · \(slice.functionStarts.count) fn starts"
        ) {
            Picker("Symbol Source", selection: $selectedMode) {
                Text("Symtab").tag(0)
                Text("Exports").tag(1)
                Text("Imports").tag(2)
                Text("Functions").tag(3)
            }
            .pickerStyle(.segmented)

            MachOTabFilterField(placeholder: "Filter symbols or addresses…", text: $filterText)

            if selectedMode == 0 {
                symtabList(palette: palette)
            } else if selectedMode == 1 {
                exportsList(palette: palette)
            } else if selectedMode == 2 {
                importsList(imports, palette: palette)
            } else {
                functionStartsList(palette: palette)
            }
        }
    }

    @ViewBuilder
    private func symtabList(palette: RivetPalette) -> some View {
        let filtered = query.isEmpty ? slice.symbols : slice.symbols.filter {
            $0.readableName.lowercased().contains(query)
                || $0.rawName.lowercased().contains(query)
                || ($0.demangledName?.lowercased().contains(query) == true)
        }
        if filtered.isEmpty {
            Text(slice.hasSymtab ? "No symbols match the filter." : "LC_SYMTAB absent or stripped.")
                .font(.caption)
                .foregroundStyle(slice.hasSymtab ? palette.secondaryText : palette.statusWarning)
        } else {
            let visible = showAll ? filtered : Array(filtered.prefix(50))
            ForEach(Array(visible.enumerated()), id: \.offset) { idx, sym in
                Button {
                    let coord = EvidenceCoordinate(
                        artifactDigest: binary.artifactDigest,
                        relativePath: binary.relativePath,
                        architecture: slice.architecture,
                        fileOffset: slice.absoluteFileOffset(forVMAddress: sym.address),
                        virtualAddress: sym.address > 0 ? sym.address : nil,
                        certainty: RivetAnalysis.EvidenceCertainty.observed
                    )
                    onInspectCoordinate(
                        InspectedCoordinateItem(
                            title: sym.demangledName ?? sym.readableName,
                            detail: "Raw: \(sym.rawName)\nSection: \(sym.sectionName ?? "external")",
                            coordinate: coord
                        )
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: sym.demangledName ?? sym.readableName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        Text(verbatim: "\(sym.rawName) · vm \(InspectorFormatting.hex(sym.address)) · \(sym.sectionName ?? "undef")")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if idx < visible.count - 1 {
                    Divider().overlay { palette.hairline }
                }
            }
            if filtered.count > 50 {
                Button(showAll ? "Show Fewer" : "Show All \(filtered.count) Symbols") { showAll.toggle() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)
            }
        }
    }

    @ViewBuilder
    private func exportsList(palette: RivetPalette) -> some View {
        let filtered = query.isEmpty ? slice.exportedSymbols : slice.exportedSymbols.filter {
            $0.readableName.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }
        if filtered.isEmpty {
            Text("No LC_DYLD_EXPORTS_TRIE symbols decoded.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        } else {
            ForEach(Array(filtered.prefix(60).enumerated()), id: \.offset) { idx, exp in
                Button {
                    let absOff = slice.sliceOffset.addingReportingOverflow(exp.addressOffset)
                    let coord = EvidenceCoordinate(
                        artifactDigest: binary.artifactDigest,
                        relativePath: binary.relativePath,
                        architecture: slice.architecture,
                        fileOffset: absOff.overflow ? nil : absOff.partialValue,
                        virtualAddress: exp.vmAddress,
                        certainty: RivetAnalysis.EvidenceCertainty.observed
                    )
                    onInspectCoordinate(
                        InspectedCoordinateItem(
                            title: exp.readableName,
                            detail: "Exported raw: \(exp.name)",
                            coordinate: coord
                        )
                    )
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: exp.readableName)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        Text(verbatim: "off \(InspectorFormatting.hex(exp.addressOffset)) · vm \(exp.vmAddress.map(InspectorFormatting.hex) ?? "n/a")")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                            .rivetTechnicalLTR()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if idx < min(filtered.count, 60) - 1 {
                    Divider().overlay { palette.hairline }
                }
            }
        }
    }

    @ViewBuilder
    private func importsList(_ imports: [MachOChainedImport], palette: RivetPalette) -> some View {
        let filtered = query.isEmpty ? imports : imports.filter {
            $0.readableName.lowercased().contains(query)
                || ($0.libraryPath?.lowercased().contains(query) == true)
        }
        if filtered.isEmpty {
            Text("No LC_DYLD_CHAINED_FIXUPS imports decoded.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        } else {
            ForEach(Array(filtered.prefix(60).enumerated()), id: \.offset) { idx, imp in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: imp.readableName)
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                    Text(verbatim: "\(imp.libraryPath ?? "ordinal \(imp.libraryOrdinal)")\(imp.isWeak ? " · weak" : "")")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                }
                if idx < min(filtered.count, 60) - 1 {
                    Divider().overlay { palette.hairline }
                }
            }
        }
    }

    @ViewBuilder
    private func functionStartsList(palette: RivetPalette) -> some View {
        let symByVM = Dictionary(
            slice.symbols.filter { $0.isDefined && $0.address > 0 }.map { ($0.address, $0.demangledName ?? $0.readableName) },
            uniquingKeysWith: { first, _ in first }
        )
        let filtered = query.isEmpty ? slice.functionStarts : slice.functionStarts.filter { addr in
            InspectorFormatting.hex(addr).lowercased().contains(query)
                || (symByVM[addr]?.lowercased().contains(query) == true)
        }
        if filtered.isEmpty {
            Text("No LC_FUNCTION_STARTS entries decoded.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        } else {
            ForEach(Array(filtered.prefix(60).enumerated()), id: \.offset) { idx, addr in
                let label = symByVM[addr] ?? "sub_\(String(addr, radix: 16))"
                Button {
                    let coord = EvidenceCoordinate(
                        artifactDigest: binary.artifactDigest,
                        relativePath: binary.relativePath,
                        architecture: slice.architecture,
                        fileOffset: slice.absoluteFileOffset(forVMAddress: addr),
                        virtualAddress: addr,
                        certainty: RivetAnalysis.EvidenceCertainty.observed
                    )
                    onInspectCoordinate(
                        InspectedCoordinateItem(
                            title: label,
                            detail: "LC_FUNCTION_STARTS entry at \(InspectorFormatting.hex(addr))",
                            coordinate: coord
                        )
                    )
                } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: InspectorFormatting.hex(addr))
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.secondaryText)
                        Text(verbatim: label)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .rivetTechnicalLTR()
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if idx < min(filtered.count, 60) - 1 {
                    Divider().overlay { palette.hairline }
                }
            }
        }
    }
}
