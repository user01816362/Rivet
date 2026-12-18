import Foundation
import RivetAnalysis
import RivetDesignSystem
import SwiftUI

/// Identifiable payload for presenting rendered `.h` or `SwiftTypes.swift` source in a monospaced sheet.
struct RenderedHeaderSheetItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let sourceText: String

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        subtitle: String,
        sourceText: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sourceText = sourceText
    }
}

/// Routes the deep Mach-O workbench tabs (**ObjC**, **Swift**, **Symbols**, **Strings**, **Deps**, **Security**).
struct MachODeepTabsView: View {
    let tab: MachOInspectorTab
    let inventory: ArtifactInventory
    let binary: MachOBinaryReport
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void
    let onViewRenderedSource: (RenderedHeaderSheetItem) -> Void

    var body: some View {
        switch tab {
        case .objc:
            MachOObjCTabSection(
                binary: binary,
                slice: slice,
                onInspectCoordinate: onInspectCoordinate,
                onViewRenderedSource: onViewRenderedSource
            )
        case .swift:
            MachOSwiftTabSection(
                binary: binary,
                slice: slice,
                onInspectCoordinate: onInspectCoordinate,
                onViewRenderedSource: onViewRenderedSource
            )
        case .symbols:
            MachOSymbolsTabSection(
                binary: binary,
                slice: slice,
                onInspectCoordinate: onInspectCoordinate
            )
        case .strings:
            MachOStringsTabSection(
                binary: binary,
                slice: slice,
                onInspectCoordinate: onInspectCoordinate
            )
        case .deps:
            MachODepsTabSection(slice: slice)
        case .security:
            MachOSecurityTabSection(inventory: inventory, slice: slice)
        case .overview:
            EmptyView()
        }
    }
}

// MARK: - Objective-C Metadata Tab

private struct MachOObjCTabSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let binary: MachOBinaryReport
    let slice: MachOSliceReport
    let onInspectCoordinate: (InspectedCoordinateItem) -> Void
    let onViewRenderedSource: (RenderedHeaderSheetItem) -> Void

    @State private var filterText = ""
    @State private var showAllClasses = false

    private var dump: ObjCMetadataDump { slice.objcMetadata ?? .empty }
    private var query: String { filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var filteredClasses: [ObjCClassInfo] {
        guard !query.isEmpty else { return dump.classes }
        return dump.classes.filter {
            $0.name.lowercased().contains(query)
                || ($0.superclassName?.lowercased().contains(query) == true)
        }
    }

    private var filteredProtocols: [ObjCProtocolInfo] {
        guard !query.isEmpty else { return dump.protocols }
        return dump.protocols.filter { $0.name.lowercased().contains(query) }
    }

    private var filteredCategories: [ObjCCategoryInfo] {
        guard !query.isEmpty else { return dump.categories }
        return dump.categories.filter {
            $0.name.lowercased().contains(query)
                || ($0.className?.lowercased().contains(query) == true)
        }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: 14) {
            InspectorSectionCard(
                title: "Objective-C Runtime Metadata",
                subtitle: "\(dump.classes.count) classes · \(dump.protocols.count) protocols · \(dump.categories.count) categories"
            ) {
                Button {
                    let rendered = ObjCHeaderRenderer.renderHeader(from: dump, targetName: binary.relativePath)
                    onViewRenderedSource(
                        RenderedHeaderSheetItem(
                            title: "ObjC.h",
                            subtitle: "\(binary.relativePath) (\(slice.architecture))",
                            sourceText: rendered
                        )
                    )
                } label: {
                    Label("View .h Header", systemImage: "doc.plaintext")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)
                .disabled(dump.isEmpty)
            } content: {
                if slice.encryptionInfo?.isEncrypted == true {
                    Text("Slice is encrypted (cryptid != 0). Objective-C runtime sections cannot be decoded statically.")
                        .font(.caption)
                        .foregroundStyle(palette.statusWarning)
                } else if dump.isEmpty {
                    Text("No Objective-C classes, protocols, or categories decoded in this slice.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    MachOTabFilterField(placeholder: "Filter classes, protocols, categories…", text: $filterText)
                }
            }

            if !filteredClasses.isEmpty {
                let visible = showAllClasses ? filteredClasses : Array(filteredClasses.prefix(40))
                InspectorSectionCard(
                    title: "Classes (\(filteredClasses.count))",
                    subtitle: "Tap a class for its Evidence Coordinate or open its .h header"
                ) {
                    ForEach(Array(visible.enumerated()), id: \.offset) { idx, cls in
                        classRow(cls, palette: palette)
                        if idx < visible.count - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                    if filteredClasses.count > 40 {
                        Button(showAllClasses ? "Show Fewer" : "Show All \(filteredClasses.count) Classes") {
                            showAllClasses.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.graphiteAccent)
                    }
                }
            }

            if !filteredProtocols.isEmpty {
                InspectorSectionCard(title: "Protocols (\(filteredProtocols.count))") {
                    ForEach(Array(filteredProtocols.prefix(40).enumerated()), id: \.offset) { idx, proto in
                        protocolRow(proto, palette: palette)
                        if idx < min(filteredProtocols.count, 40) - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }

            if !filteredCategories.isEmpty {
                InspectorSectionCard(title: "Categories (\(filteredCategories.count))") {
                    ForEach(Array(filteredCategories.prefix(40).enumerated()), id: \.offset) { idx, cat in
                        categoryRow(cat, palette: palette)
                        if idx < min(filteredCategories.count, 40) - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func classRow(_ cls: ObjCClassInfo, palette: RivetPalette) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                let coord = EvidenceCoordinate(
                    artifactDigest: binary.artifactDigest,
                    relativePath: binary.relativePath,
                    architecture: slice.architecture,
                    fileOffset: slice.absoluteFileOffset(forVMAddress: cls.vmAddress),
                    virtualAddress: cls.vmAddress,
                    certainty: RivetAnalysis.EvidenceCertainty.observed
                )
                onInspectCoordinate(
                    InspectedCoordinateItem(
                        title: cls.superclassName.map { "\(cls.name) : \($0)" } ?? cls.name,
                        detail: "\(cls.ivars.count) ivar(s), \(cls.properties.count) prop(s), \(cls.instanceMethods.count + cls.classMethods.count) method(s)",
                        coordinate: coord
                    )
                )
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: cls.superclassName.map { "\(cls.name) : \($0)" } ?? cls.name)
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                        if cls.isSwiftClass {
                            InspectorBadgePill(text: "Swift", tint: palette.graphiteAccent)
                        }
                    }
                    Text(
                        verbatim: "vm \(InspectorFormatting.hex(cls.vmAddress)) · \(cls.ivars.count) ivars · \(cls.properties.count) props · \(cls.instanceMethods.count + cls.classMethods.count) methods"
                    )
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            headerQuickButton(title: "\(cls.name).h", subtitle: slice.architecture) {
                ObjCHeaderRenderer.renderClass(cls)
            }
        }
    }

    @ViewBuilder
    private func protocolRow(_ proto: ObjCProtocolInfo, palette: RivetPalette) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                let coord = EvidenceCoordinate(
                    artifactDigest: binary.artifactDigest,
                    relativePath: binary.relativePath,
                    architecture: slice.architecture,
                    fileOffset: slice.absoluteFileOffset(forVMAddress: proto.vmAddress),
                    virtualAddress: proto.vmAddress,
                    certainty: RivetAnalysis.EvidenceCertainty.observed
                )
                onInspectCoordinate(
                    InspectedCoordinateItem(
                        title: "@protocol \(proto.name)",
                        detail: "Adopted: \(proto.adoptedProtocols.isEmpty ? "None" : proto.adoptedProtocols.joined(separator: ", "))",
                        coordinate: coord
                    )
                )
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: proto.name)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                    Text(verbatim: "vm \(InspectorFormatting.hex(proto.vmAddress)) · \(proto.instanceMethods.count + proto.classMethods.count) req · \(proto.optionalInstanceMethods.count + proto.optionalClassMethods.count) opt")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            headerQuickButton(title: "\(proto.name).h", subtitle: "@protocol · \(slice.architecture)") {
                ObjCHeaderRenderer.renderProtocol(proto)
            }
        }
    }

    @ViewBuilder
    private func categoryRow(_ cat: ObjCCategoryInfo, palette: RivetPalette) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Button {
                let coord = EvidenceCoordinate(
                    artifactDigest: binary.artifactDigest,
                    relativePath: binary.relativePath,
                    architecture: slice.architecture,
                    fileOffset: slice.absoluteFileOffset(forVMAddress: cat.vmAddress),
                    virtualAddress: cat.vmAddress,
                    certainty: RivetAnalysis.EvidenceCertainty.observed
                )
                onInspectCoordinate(
                    InspectedCoordinateItem(
                        title: "\(cat.className ?? "NSObject") (\(cat.name))",
                        detail: "\(cat.instanceMethods.count + cat.classMethods.count) method(s), \(cat.properties.count) prop(s)",
                        coordinate: coord
                    )
                )
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(cat.className ?? "NSObject") (\(cat.name))")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                    Text(verbatim: "vm \(InspectorFormatting.hex(cat.vmAddress)) · \(cat.instanceMethods.count + cat.classMethods.count) methods")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.secondaryText)
                        .rivetTechnicalLTR()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            headerQuickButton(title: "\(cat.className ?? "Category")+\(cat.name).h", subtitle: "Category · \(slice.architecture)") {
                ObjCHeaderRenderer.renderCategory(cat)
            }
        }
    }

    @ViewBuilder
    private func headerQuickButton(title: String, subtitle: String, render: @escaping () -> String) -> some View {
        Button {
            onViewRenderedSource(RenderedHeaderSheetItem(title: title, subtitle: subtitle, sourceText: render()))
        } label: {
            Text(verbatim: ".h")
                .font(.caption2.monospaced().weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
    }
}

/// Shared inline filter field for Mach-O workbench tabs.
struct MachOTabFilterField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let placeholder: String
    @Binding var text: String

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .font(.caption)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface)
        }
    }
}

/// Monospaced LTR sheet displaying rendered Objective-C `.h` or `SwiftTypes.swift` source.
struct RenderedSourceHeaderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let item: RenderedHeaderSheetItem

    @State private var didCopy = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: item.sourceText)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.primaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .rivetTechnicalLTR()
            }
            .background { palette.codeSurface.ignoresSafeArea() }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        InspectorFormatting.copyToPasteboard(item.sourceText)
                        didCopy = true
                    } label: {
                        Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
