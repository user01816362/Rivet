import Foundation
import RivetAnalysis
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Interactive VM-aware ARM64 disassembly card rendering `ARM64InstructionLine` rows
/// with branch target taps, resolved `ADRP+ADD`/symbol comments, and XRef / Copy / Send-to-Chat menus.
struct ARM64DisassemblyInteractiveCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let instructions: [ARM64InstructionLine]
    let fallbackLines: [String]
    let onJumpBranchTarget: (ARM64InstructionLine) -> Void
    let onFindXRefs: (ARM64InstructionLine) -> Void
    let onSendToChat: (ARM64InstructionLine) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let count = instructions.isEmpty ? fallbackLines.count : instructions.count

        InspectorSectionCard(
            title: "ARM64 Disassembly",
            subtitle: "Tap branch targets to jump · Long-press row for XRefs or Chat (\(count) instructions)"
        ) {
            if !instructions.isEmpty {
                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(instructions) { line in
                            instructionRow(line, palette: palette)
                        }
                    }
                    .padding(10)
                }
                .background {
                    RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                        .fill(palette.codeSurface)
                }
                .rivetTechnicalLTR()
            } else if !fallbackLines.isEmpty {
                ScrollView(.horizontal) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(fallbackLines.enumerated()), id: \.offset) { _, line in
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
            }
        }
    }

    @ViewBuilder
    private func instructionRow(_ line: ARM64InstructionLine, palette: RivetPalette) -> some View {
        let hasBranch = line.branchTargetVM != nil
        let comment = line.resolvedComment ?? line.resolvedSymbol

        Button {
            if hasBranch {
                onJumpBranchTarget(line)
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: InspectorFormatting.paddedHex(line.vmAddress, width: 8))
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.tertiaryText)

                Text(verbatim: rawWordHex(line.rawWord))
                    .font(.caption2.monospaced())
                    .foregroundStyle(palette.secondaryText)

                Text(verbatim: line.mnemonic)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(hasBranch ? palette.graphiteAccent : palette.primaryText)

                if !line.operands.isEmpty {
                    Text(verbatim: line.operands)
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.primaryText)
                }

                if hasBranch {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.caption2)
                        .foregroundStyle(palette.graphiteAccent)
                        .accessibilityHidden(true)
                }

                if let comment, !comment.isEmpty {
                    let rendered = comment.hasPrefix(";") ? comment : "; \(comment)"
                    Text(verbatim: rendered)
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.statusVerified)
                }
            }
            .padding(.vertical, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onFindXRefs(line)
            } label: {
                Label("Find XRefs", systemImage: "arrow.triangle.branch")
            }

            Button {
                InspectorFormatting.copyToPasteboard(
                    "\(InspectorFormatting.paddedHex(line.vmAddress, width: 8)) (off \(InspectorFormatting.hex(line.fileOffset))): \(rawWordHex(line.rawWord))  \(line.instructionText)"
                )
            } label: {
                Label("Copy VM + Bytes", systemImage: "doc.on.doc")
            }

            Button {
                onSendToChat(line)
            } label: {
                Label("Send to Chat", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
    }

    private func rawWordHex(_ word: UInt32) -> String {
        let raw = String(word, radix: 16)
        return raw.count >= 8 ? raw : String(repeating: "0", count: 8 - raw.count) + raw
    }
}

/// Sheet presenting static ARM64 cross-references (`BL`, `B`, `ADRP+ADD`, `ADRP+LDR`) discovered by `ARM64XRefScanner`.
struct ARM64XRefMatchesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let target: ARM64XRefSheetTarget
    let matches: [ARM64XRefMatch]
    let isSearching: Bool
    let onJumpToMatch: (ARM64XRefMatch) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    InspectorSectionCard(
                        title: "ARM64 Cross-References",
                        subtitle: "Target \(InspectorFormatting.hex(target.targetVMAddress)) · \(target.label)"
                    ) {
                        InspectorBadgePill(
                            text: "\(matches.count) XRef(s)",
                            tint: palette.graphiteAccent
                        )
                    } content: {
                        if isSearching {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Scanning __TEXT,__text for BL/B and ADRP references…")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                            }
                        } else if matches.isEmpty {
                            Text("No static BL/B or ADRP+ADD/LDR references found pointing to \(InspectorFormatting.hex(target.targetVMAddress)).")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        } else {
                            ForEach(Array(matches.enumerated()), id: \.offset) { idx, match in
                                Button {
                                    onJumpToMatch(match)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            InspectorBadgePill(text: xrefKindLabel(match.kind), tint: palette.graphiteAccent)
                                            Text(verbatim: InspectorFormatting.hex(match.instructionVMAddress))
                                                .font(.caption.monospaced().weight(.semibold))
                                                .foregroundStyle(palette.primaryText)
                                                .rivetTechnicalLTR()
                                            Spacer(minLength: 4)
                                            Image(systemName: "arrow.forward.circle")
                                                .font(.caption)
                                                .foregroundStyle(palette.graphiteAccent)
                                                .accessibilityHidden(true)
                                        }
                                        let fnDesc = match.enclosingFunctionName
                                            ?? match.enclosingFunctionAddress.map { "sub_\(String($0, radix: 16))" }
                                            ?? "unknown function"
                                        Text(verbatim: "in \(fnDesc) · off \(InspectorFormatting.hex(match.fileOffset))")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(palette.secondaryText)
                                            .rivetTechnicalLTR()
                                    }
                                    .padding(.vertical, 3)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)

                                if idx < matches.count - 1 {
                                    Divider().overlay { palette.hairline }
                                }
                            }
                        }
                    }
                }
                .padding()
            }
            .background { palette.canvas.ignoresSafeArea() }
            .navigationTitle("Find XRefs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func xrefKindLabel(_ kind: ARM64XRefKind) -> String {
        switch kind {
        case .branchLink: return "BL"
        case .branch: return "B"
        case .adrpAdd: return "ADRP+ADD"
        case .adrpLoad: return "ADRP+LDR"
        }
    }
}
