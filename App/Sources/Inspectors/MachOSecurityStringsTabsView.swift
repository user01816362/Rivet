import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Renders the **Strings** tab with `BinaryStringCategory` filtering and true `fileOffset` + `virtualAddress` display.
struct MachOStringsTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let binary: MachOBinaryReport
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void

    @State private var selectedCategory: BinaryStringCategory? = nil
    @State private var filterText = ""
    @State private var showAll = false

    private let primaryCategories: [BinaryStringCategory] = [.urls, .schemes, .paths, .identifiers]

    private var query: String { filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var filteredStrings: [ExtractedBinaryString] {
        slice.extractedStrings.filter { item in
            if let selectedCategory, item.category != selectedCategory { return false }
            if !query.isEmpty {
                return item.value.lowercased().contains(query)
                    || item.sectionName.lowercased().contains(query)
            }
            return true
        }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "Binary Strings",
            subtitle: "\(filteredStrings.count) shown · \(slice.extractedStrings.count) extracted"
        ) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    categoryChip(title: "All", isSelected: selectedCategory == nil, palette: palette) {
                        selectedCategory = nil
                    }
                    ForEach(primaryCategories, id: \.self) { category in
                        categoryChip(
                            title: categoryTitle(category),
                            isSelected: selectedCategory == category,
                            palette: palette
                        ) {
                            selectedCategory = category
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            MachOTabFilterField(placeholder: "Filter strings or sections…", text: $filterText)

            if slice.extractedStrings.isEmpty && !slice.metadataSummary.cstrings.isEmpty {
                ForEach(Array(slice.metadataSummary.cstrings.prefix(40).enumerated()), id: \.offset) { _, str in
                    Text(verbatim: str)
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                }
            } else if filteredStrings.isEmpty {
                Text("No binary strings match the selected category and filter.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                let visible = showAll ? filteredStrings : Array(filteredStrings.prefix(50))
                ForEach(Array(visible.enumerated()), id: \.offset) { idx, item in
                    Button {
                        let coord = EvidenceCoordinate(
                            artifactDigest: binary.artifactDigest,
                            relativePath: binary.relativePath,
                            architecture: slice.architecture,
                            fileOffset: item.fileOffset,
                            virtualAddress: item.virtualAddress,
                            certainty: RivetAnalysis.EvidenceCertainty.observed
                        )
                        onInspectCoordinate(
                            InspectedCoordinateItem(
                                title: item.value,
                                detail: "Category: \(categoryTitle(item.category))\nSection: \(item.sectionName)",
                                coordinate: coord
                            )
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                InspectorBadgePill(text: categoryTitle(item.category), tint: palette.graphiteAccent)
                                Text(verbatim: item.sectionName)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.tertiaryText)
                                    .rivetTechnicalLTR()
                            }
                            Text(verbatim: item.value)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(2)
                                .rivetTechnicalLTR()
                            Text(
                                verbatim: "off \(InspectorFormatting.hex(item.fileOffset)) · vm \(InspectorFormatting.hex(item.virtualAddress))"
                            )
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
                if filteredStrings.count > 50 {
                    Button(showAll ? "Show Fewer" : "Show All \(filteredStrings.count) Strings") {
                        showAll.toggle()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.graphiteAccent)
                }
            }
        }
    }

    @ViewBuilder
    private func categoryChip(title: String, isSelected: Bool, palette: RivetPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? palette.canvas : palette.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    Capsule(style: .continuous)
                        .fill(isSelected ? palette.graphiteAccent : palette.elevatedSurface)
                }
        }
        .buttonStyle(.plain)
    }

    private func categoryTitle(_ category: BinaryStringCategory) -> String {
        switch category {
        case .urls: return "URLs"
        case .schemes: return "Schemes"
        case .paths: return "Paths"
        case .identifiers: return "Identifiers"
        case .general: return "General"
        }
    }
}

/// Renders the **Deps** tab covering linked dylibs, rpaths, install name, chained fixups, and load commands.
struct MachODepsTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let slice: MachOSliceReport

    @State private var showLoadCommands = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(title: "Binary Identity & Load Metadata") {
                if let installName = slice.installName {
                    InspectorKeyValueRow(label: "LC_ID_DYLIB", value: installName, isTechnicalLTR: true)
                }
                if let srcVer = slice.sourceVersion {
                    InspectorKeyValueRow(label: "LC_SOURCE_VERSION", value: srcVer, isTechnicalLTR: true)
                }
                if let entry = slice.entryPoint {
                    InspectorKeyValueRow(
                        label: "LC_MAIN Entry",
                        value: "off \(InspectorFormatting.hex(entry.entryOffset)) · stack \(entry.stackSize)",
                        isTechnicalLTR: true
                    )
                }
                if let fixups = slice.chainedFixups {
                    InspectorKeyValueRow(
                        label: "LC_DYLD_CHAINED_FIXUPS",
                        value: "v\(fixups.fixupsVersion) · \(fixups.segmentCount) seg(s) · \(fixups.imports.count) imports",
                        isTechnicalLTR: true
                    )
                }
            }

            InspectorSectionCard(
                title: "Linked Libraries (\(slice.linkedLibraries.count))",
                subtitle: "\(slice.rpaths.count) LC_RPATH entries"
            ) {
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
                    Divider().overlay { palette.hairline }
                }

                if slice.linkedLibraries.isEmpty {
                    Text("No linked dynamic libraries declared.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(Array(slice.linkedLibraries.enumerated()), id: \.offset) { idx, dep in
                        HStack(spacing: 8) {
                            InspectorBadgePill(text: dep.kind.rawValue, tint: palette.graphiteAccent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: dep.path)
                                    .font(.caption2.monospaced().weight(.medium))
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Text(verbatim: "cur \(dep.currentVersion) · compat \(dep.compatibilityVersion)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.secondaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                        if idx < slice.linkedLibraries.count - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }

            if !slice.loadCommands.isEmpty {
                InspectorSectionCard(title: "Load Commands (\(slice.loadCommands.count))") {
                    DisclosureGroup(showLoadCommands ? "Hide Load Commands" : "Inspect All Load Commands", isExpanded: $showLoadCommands) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(slice.loadCommands.enumerated()), id: \.offset) { idx, lc in
                                let detail = lc.detail.map { " · \($0)" } ?? ""
                                Text(verbatim: "[\(idx)] \(lc.name) (\(lc.size) B)\(detail)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption.weight(.semibold))
                    .tint(palette.graphiteAccent)
                }
            }
        }
    }
}
