import Foundation
import RivetAnalysis
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Address interpretation mode for the Hex & ARM64 Disassembly jump sheet.
enum HexAddressMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case vmAddress
    case fileOffset

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vmAddress: return "VM Addr"
        case .fileOffset: return "File Offset"
        }
    }
}

/// Sheet item identifying the target VM address queried via `ARM64XRefScanner`.
struct ARM64XRefSheetTarget: Identifiable, Hashable, Sendable {
    let id: String
    let targetVMAddress: UInt64
    let label: String

    init(targetVMAddress: UInt64, label: String) {
        self.id = "xref-\(targetVMAddress)"
        self.targetVMAddress = targetVMAddress
        self.label = label
    }
}

/// Compact native Jump sheet combining VM Addr / File Offset navigation, Mach-O section/function jump,
/// and page size selection.
struct HexJumpSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var addressMode: HexAddressMode
    @Binding var addressInput: String
    @Binding var pageBytes: Int
    @Binding var offsetError: String?

    let matchedSlice: MachOSliceReport?
    let onJumpInput: () -> Void
    let onJumpSectionOrFunction: (UInt64, UInt64?, Bool) -> Void
    let onPageSizeChanged: (Int) -> Void

    private let allowedPageSizes = [256, 512, 1_024, 4_096]

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            Form {
                Section("Jump to Address") {
                    Picker("Address Mode", selection: $addressMode) {
                        ForEach(HexAddressMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        TextField(
                            addressMode == .vmAddress ? "VM Addr (e.g. 0x100004000)" : "Offset (e.g. 0x4000)",
                            text: $addressInput
                        )
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.go)
                        .rivetTechnicalLTR()
                        .onSubmit { onJumpInput() }

                        Button("Jump") {
                            onJumpInput()
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                        .controlSize(.small)
                    }

                    if let offsetError {
                        Text(offsetError)
                            .font(.caption)
                            .foregroundStyle(palette.statusError)
                    }
                }

                Section("Page Size") {
                    Picker("Bytes per Page", selection: $pageBytes) {
                        ForEach(allowedPageSizes, id: \.self) { size in
                            Text("\(size) B").tag(size)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: pageBytes) { _, newSize in
                        onPageSizeChanged(newSize)
                    }
                }

                Section("Mach-O Sections & Functions") {
                    HexSectionFunctionJumpMenu(slice: matchedSlice) { off, vm, includeARM64 in
                        onJumpSectionOrFunction(off, vm, includeARM64)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Jump & Paging")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

/// Jump menu surfacing `LC_MAIN`, key Mach-O sections, and `LC_FUNCTION_STARTS` entries.
struct HexSectionFunctionJumpMenu: View {
    let slice: MachOSliceReport?
    let onJump: (UInt64, UInt64?, Bool) -> Void

    var body: some View {
        Menu {
            if let slice {
                if let entry = slice.entryPoint {
                    let absOff = slice.sliceOffset.addingReportingOverflow(entry.entryOffset)
                    let vm = slice.vmAddress(forFileOffset: entry.entryOffset)
                    Section("Entry Point") {
                        Button("LC_MAIN (\(InspectorFormatting.hex(vm ?? entry.entryOffset)))") {
                            let targetOff = absOff.overflow ? entry.entryOffset : absOff.partialValue
                            onJump(targetOff, vm, true)
                        }
                    }
                }

                let allSections = slice.segments.flatMap(\.sections).filter { $0.size > 0 }
                if !allSections.isEmpty {
                    Section("Sections") {
                        ForEach(Array(allSections.prefix(24).enumerated()), id: \.offset) { _, sec in
                            let absOff = slice.sliceOffset.addingReportingOverflow(sec.fileOffset)
                            let isCode = sec.segmentName == "__TEXT" && (sec.sectionName == "__text" || sec.sectionName == "__stubs")
                            Button("\(sec.qualifiedName) · \(InspectorFormatting.hex(sec.vmAddress))") {
                                let targetOff = absOff.overflow ? sec.fileOffset : absOff.partialValue
                                onJump(targetOff, sec.vmAddress, isCode)
                            }
                        }
                    }
                }

                if !slice.functionStarts.isEmpty {
                    let symMap = Dictionary(
                        slice.symbols.filter { $0.isDefined && $0.address > 0 }
                            .map { ($0.address, $0.demangledName ?? $0.readableName) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    Section("Functions (LC_FUNCTION_STARTS)") {
                        ForEach(Array(slice.functionStarts.prefix(24).enumerated()), id: \.offset) { _, addr in
                            let name = symMap[addr] ?? "sub_\(String(addr, radix: 16))"
                            Button("\(InspectorFormatting.hex(addr)) · \(name)") {
                                if let fileOff = slice.absoluteFileOffset(forVMAddress: addr) {
                                    onJump(fileOff, addr, true)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("No Mach-O slice metadata matched for this file")
            }
        } label: {
            Label("Jump to Section or Function", systemImage: "list.bullet.indent")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.glass)
    }
}

/// Sheet hosting `HexPatternSearchCard` (`find_hex` wildcards) inside native `List(.insetGrouped)`.
struct HexPatternSearchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let inspector: InspectorViewModel
    let activePath: String
    let onSelectMatch: (BinaryPatternMatch) -> Void

    var body: some View {
        NavigationStack {
            HexPatternSearchCard(
                inspector: inspector,
                activePath: activePath,
                onSelectMatch: onSelectMatch
            )
            .navigationTitle("Find Hex Pattern")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

/// Wildcard `find_hex` byte-pattern search (`ff c3 ?? d1`) with native grouped hit list.
struct HexPatternSearchCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel
    let activePath: String
    let onSelectMatch: (BinaryPatternMatch) -> Void

    @State private var patternInput: String = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let trimmed = patternInput.trimmingCharacters(in: .whitespacesAndNewlines)

        List {
            Section {
                HStack(spacing: 8) {
                    TextField("ff c3 ?? d1", text: $patternInput)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .submitLabel(.search)
                        .rivetTechnicalLTR()
                        .onSubmit { runSearch() }

                    Button {
                        runSearch()
                    } label: {
                        if inspector.isSearchingPattern {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Find")
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .controlSize(.small)
                    .disabled(trimmed.isEmpty || inspector.isSearchingPattern || activePath.isEmpty)
                }
            } header: {
                Text("Hex Pattern")
            } footer: {
                Text("Supports ?? byte wildcards (for example, ff c3 ?? d1).")
            }

            if !inspector.hexPatternMatches.isEmpty {
                Section("Matches (\(inspector.hexPatternMatches.count))") {
                    ForEach(Array(inspector.hexPatternMatches.prefix(40).enumerated()), id: \.offset) { _, match in
                        Button {
                            onSelectMatch(match)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        verbatim: "\(match.virtualAddress.map(InspectorFormatting.hex) ?? InspectorFormatting.hex(match.fileOffset)) · off \(InspectorFormatting.hex(match.fileOffset))"
                                    )
                                    .font(.caption.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    Text(verbatim: "\(match.sectionName ?? "binary") · \(match.matchedHex)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(1)
                                }
                                .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.forward.circle")
                                    .foregroundStyle(palette.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .tint(palette.primaryText)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    private func runSearch() {
        let trimmed = patternInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !activePath.isEmpty else { return }
        Task {
            await inspector.runHexPatternSearch(relativePath: activePath, patternHex: trimmed)
        }
    }
}

/// Read-only 16-byte monospaced LTR bounded hex dump surface.
struct BoundedHexDumpCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let page: HexPage?
    let fallbackError: String?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "Hex Dump",
            subtitle: "16-byte columns · LTR monospace"
        ) {
            if let page, !page.formattedLines.isEmpty {
                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(page.formattedLines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.primaryText)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(10)
                }
                .background {
                    RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                        .fill(palette.codeSurface)
                }
                .rivetTechnicalLTR()
            } else {
                Text(fallbackError ?? "No bytes loaded for this file offset.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }
}
