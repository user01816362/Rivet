import Foundation
import RivetAnalysis
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Address interpretation mode for the Hex & ARM64 Disassembly jump bar.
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

/// Jump menu surfacing `LC_MAIN`, key Mach-O sections (`__TEXT,__text`, `__TEXT,__cstring`, etc.),
/// and `LC_FUNCTION_STARTS` entries for instant VM-aware navigation.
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
            Label("Jump To", systemImage: "list.bullet.indent")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

/// Inline `find_hex` wildcard byte-pattern search card (`ff c3 ?? d1`) with 1-tap hit navigation.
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

        InspectorSectionCard(
            title: "Hex Pattern Search",
            subtitle: "Supports ?? byte wildcards (e.g. ff c3 ?? d1)"
        ) {
            if !inspector.hexPatternMatches.isEmpty {
                InspectorBadgePill(
                    text: "\(inspector.hexPatternMatches.count) hit(s)",
                    tint: palette.graphiteAccent
                )
            }
        } content: {
            HStack(spacing: 8) {
                TextField("ff c3 ?? d1", text: $patternInput)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.search)
                    .rivetTechnicalLTR()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                            .fill(palette.elevatedSurface)
                    }
                    .onSubmit { runSearch() }

                Button {
                    runSearch()
                } label: {
                    if inspector.isSearchingPattern {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Find Hex")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)
                .disabled(trimmed.isEmpty || inspector.isSearchingPattern || activePath.isEmpty)
            }

            if !inspector.hexPatternMatches.isEmpty {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(inspector.hexPatternMatches.prefix(40).enumerated()), id: \.offset) { idx, match in
                        Button {
                            onSelectMatch(match)
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        verbatim: "\(match.virtualAddress.map(InspectorFormatting.hex) ?? InspectorFormatting.hex(match.fileOffset)) · off \(InspectorFormatting.hex(match.fileOffset))"
                                    )
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(palette.primaryText)
                                    Text(verbatim: "\(match.sectionName ?? "binary") · \(match.matchedHex)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(1)
                                }
                                .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.forward.circle")
                                    .font(.caption)
                                    .foregroundStyle(palette.graphiteAccent)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 3)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        if idx < min(inspector.hexPatternMatches.count, 40) - 1 {
                            Divider().overlay { palette.hairline }
                        }
                    }
                }
            }
        }
    }

    private func runSearch() {
        let trimmed = patternInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !activePath.isEmpty else { return }
        Task {
            await inspector.runHexPatternSearch(relativePath: activePath, patternHex: trimmed)
        }
    }
}

/// Read-only 16-byte monospaced LTR bounded hex dump card.
struct BoundedHexDumpCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let page: HexPage?
    let fallbackError: String?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "Bounded Hex Dump",
            subtitle: "Read-only 16-byte columns · LTR monospace"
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

/// Pure helpers locating Mach-O slice metadata and mapping virtual addresses for Hex & Disasm navigation.
enum HexSliceResolver {
    static func matchSlice(
        activePath: String,
        inventories: [String: ArtifactInventory],
        baseVMAddress: UInt64?
    ) -> MachOSliceReport? {
        let filename = (activePath as NSString).lastPathComponent
        if let scopedEntry = inventories.first(where: { digest, _ in
            !digest.isEmpty && activePath.contains("/\(digest)/")
        }) {
            let scopedBinaries = scopedEntry.value.binaries
            if let suffixMatch = scopedBinaries.first(where: {
                activePath.hasSuffix("/\($0.relativePath)") || $0.relativePath == activePath
            }), let slice = suffixMatch.slices.first {
                return slice
            }
            if let byName = scopedBinaries.first(where: {
                ($0.relativePath as NSString).lastPathComponent == filename
            }), let slice = byName.slices.first {
                return slice
            }
        }
        let allBinaries = inventories.values.flatMap(\.binaries)
        if let exact = allBinaries.first(where: {
            $0.relativePath == activePath || activePath.hasSuffix("/\($0.relativePath)")
        }), let slice = exact.slices.first {
            return slice
        }
        if let byName = allBinaries.first(where: {
            ($0.relativePath as NSString).lastPathComponent == filename
        }), let slice = byName.slices.first {
            return slice
        }
        if let baseVM = baseVMAddress {
            for binary in allBinaries {
                if let slice = binary.slices.first(where: { $0.fileOffset(forVMAddress: baseVM) != nil }) {
                    return slice
                }
            }
        }
        return nil
    }

    static func resolveFileOffset(
        forVMAddress targetVM: UInt64,
        slice: MachOSliceReport?,
        page: HexPage?
    ) -> UInt64? {
        if let mapped = slice?.absoluteFileOffset(forVMAddress: targetVM) {
            return mapped
        }
        if let page, let baseVM = page.baseVMAddress {
            let delta = Int64(bitPattern: targetVM) &- Int64(bitPattern: baseVM)
            let (candidate, overflow) = Int64(bitPattern: page.offset).addingReportingOverflow(delta)
            if !overflow, candidate >= 0, UInt64(candidate) < page.totalFileSize {
                return UInt64(candidate)
            }
        }
        return nil
    }
}
