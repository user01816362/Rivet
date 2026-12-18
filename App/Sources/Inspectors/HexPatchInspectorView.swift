import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Interactive VM-aware Hex Viewer, ARM64 Disassembler, wildcard `find_hex` scanner,
/// Hopper-style address history stack, and reversible scratch-copy binary patcher.
struct HexPatchInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let relativePath: String

    @State private var addressMode: HexAddressMode = .fileOffset
    @State private var addressInput: String = "0x0"
    @State private var pageBytes: Int = 256
    @State private var pendingApplyPreview: BinaryPatchPreview? = nil
    @State private var offsetError: String? = nil
    @State private var xrefSheetTarget: ARM64XRefSheetTarget? = nil

    private let allowedPageSizes = [256, 512, 1_024, 4_096]
    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var activePath: String {
        inspector.hexRelativePath.isEmpty ? relativePath : inspector.hexRelativePath
    }

    private var matchedSlice: MachOSliceReport? {
        HexSliceResolver.matchSlice(
            activePath: activePath,
            inventories: appState.workspaceStore.inventories,
            baseVMAddress: inspector.hexPage?.baseVMAddress
        )
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerAndControlsCard(palette: palette)

                HexPatternSearchCard(
                    inspector: inspector,
                    activePath: activePath
                ) { match in
                    Task {
                        await inspector.openHexAt(
                            relativePath: activePath,
                            offset: match.fileOffset,
                            vmAddress: match.virtualAddress,
                            includeARM64: inspector.hexIncludeARM64
                        )
                        syncAddressInput()
                    }
                }

                BoundedHexDumpCard(page: inspector.hexPage, fallbackError: inspector.lastError)

                if inspector.hexIncludeARM64,
                   let page = inspector.hexPage,
                   !page.structuredInstructions.isEmpty || !page.arm64Summary.isEmpty {
                    ARM64DisassemblyInteractiveCard(
                        instructions: page.structuredInstructions,
                        fallbackLines: page.arm64Summary,
                        onJumpBranchTarget: { line in
                            jumpToBranchTarget(line)
                        },
                        onFindXRefs: { line in
                            triggerXRefSearch(for: line)
                        },
                        onSendToChat: { line in
                            sendInstructionToChat(line)
                        }
                    )
                }

                HexPatchEditorPanel(inspector: inspector) { validPreview in
                    pendingApplyPreview = validPreview
                }
            }
            .padding()
        }
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle("Hex & Patch")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await inspector.navigateHexBack(); syncAddressInput() }
                } label: {
                    Label("Back", systemImage: "arrow.backward")
                }
                .disabled(!inspector.canNavigateHexBack)
                .accessibilityLabel("Navigate Back")

                Button {
                    Task { await inspector.navigateHexForward(); syncAddressInput() }
                } label: {
                    Label("Forward", systemImage: "arrow.forward")
                }
                .disabled(!inspector.canNavigateHexForward)
                .accessibilityLabel("Navigate Forward")
            }
        }
        .task(id: relativePath) {
            if !relativePath.isEmpty {
                if inspector.hexRelativePath != relativePath || inspector.hexPage == nil {
                    await inspector.loadHexPage(relativePath: relativePath, offset: 0, length: pageBytes)
                }
                syncAddressInput()
            }
        }
        .onChange(of: inspector.hexOffset) { _, _ in syncAddressInput() }
        .onChange(of: addressMode) { _, _ in syncAddressInput() }
        .sheet(item: $xrefSheetTarget) { target in
            ARM64XRefMatchesSheet(
                target: target,
                matches: inspector.arm64XRefMatches,
                isSearching: inspector.isSearchingPattern
            ) { match in
                Task {
                    await inspector.openHexAt(
                        relativePath: activePath,
                        offset: match.fileOffset,
                        vmAddress: match.instructionVMAddress,
                        includeARM64: true
                    )
                    syncAddressInput()
                }
            }
        }
        .confirmationDialog(
            "Apply Patch to Scratch Copy?",
            item: $pendingApplyPreview
        ) { _ in
            Button("Write Scratch Copy") {
                Task { await inspector.applyScratchBinaryPatch() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { preview in
            Text("Writes strictly to Changes/BinaryScratch/ with an immutable .rivet_backup. \(preview.signatureImpactWarning)")
        }
    }

    // MARK: - Controls & Dump Cards

    @ViewBuilder
    private func headerAndControlsCard(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector
        let totalBytes = vm.hexPage?.totalFileSize ?? 0
        let pageCount = vm.hexPage?.bytes.count ?? 0
        let isOriginal = activePath.hasPrefix("\(WorkspaceFolder.originals.rawValue)/")
        let isUnpacked = activePath.hasPrefix("/")
        let badgeText = isOriginal ? "Immutable Original" : (isUnpacked ? "Unpacked Binary" : "Workspace File")
        let badgeIcon = isOriginal ? "lock.fill" : (isUnpacked ? "archivebox" : "doc")
        let displaySubtitle = isUnpacked
            ? (matchedSlice.map { "\($0.architecture) · Unpacked Binary" } ?? "Unpacked Binary")
            : activePath

        InspectorSectionCard(
            title: (activePath as NSString).lastPathComponent,
            subtitle: displaySubtitle
        ) {
            InspectorBadgePill(
                text: badgeText,
                tint: isOriginal ? palette.statusWarning : palette.graphiteAccent,
                systemImage: badgeIcon
            )
        } content: {
            if isOriginal {
                Text("Originals/ is read-only. Any binary patch executes strictly inside a scratch copy under Changes/BinaryScratch/.")
                    .font(.caption)
                    .foregroundStyle(palette.statusWarning)
            }

            InspectorKeyValueRow(
                label: "File Size",
                value: InspectorFormatting.formatBytes(totalBytes, locale: locale)
            )
            InspectorKeyValueRow(
                label: "File Offset",
                value: "\(InspectorFormatting.hex(vm.hexOffset)) (\(pageCount) B / cap \(ReversibleBinaryEditor.maxHexPageBytes) B)",
                isTechnicalLTR: true
            )
            if let baseVM = vm.hexPage?.baseVMAddress {
                InspectorKeyValueRow(
                    label: "Virtual Address",
                    value: InspectorFormatting.paddedHex(baseVM, width: 8),
                    isTechnicalLTR: true
                )
            }

            Picker("Address Mode", selection: $addressMode) {
                ForEach(HexAddressMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    addressJumpBar(palette: palette)
                }
                VStack(alignment: .leading, spacing: 8) {
                    addressJumpBar(palette: palette)
                }
            }

            if let offsetError {
                Text(offsetError)
                    .font(.caption2)
                    .foregroundStyle(palette.statusError)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    pagingControls(totalBytes: totalBytes)
                }
                VStack(alignment: .leading, spacing: 8) {
                    pagingControls(totalBytes: totalBytes)
                }
            }

            Toggle("ARM64 Instruction Summary", isOn: $vm.hexIncludeARM64)
                .font(.footnote)
                .tint(palette.graphiteAccent)
                .onChange(of: vm.hexIncludeARM64) { _, _ in
                    Task {
                        await inspector.loadHexPage(offset: inspector.hexOffset, length: pageBytes)
                    }
                }
        }
    }

    @ViewBuilder
    private func addressJumpBar(palette: RivetPalette) -> some View {
        TextField(
            addressMode == .vmAddress ? "VM Addr (e.g. 0x100004000)" : "Offset (e.g. 0x4000)",
            text: $addressInput
        )
        .font(.caption.monospaced())
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled(true)
        .rivetTechnicalLTR()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface)
        }
        .onSubmit { jumpToAddressInput() }

        HStack(spacing: 6) {
            Button("Jump") { jumpToAddressInput() }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)

            HexSectionFunctionJumpMenu(slice: matchedSlice) { fileOffset, vmAddr, includeARM64 in
                offsetError = nil
                Task {
                    await inspector.openHexAt(
                        relativePath: activePath,
                        offset: fileOffset,
                        vmAddress: vmAddr,
                        includeARM64: includeARM64
                    )
                    syncAddressInput()
                }
            }
        }
    }

    @ViewBuilder
    private func pagingControls(totalBytes: UInt64) -> some View {
        let step = UInt64(pageBytes)
        let (nextCandidate, overflow) = inspector.hexOffset.addingReportingOverflow(step)
        let canAdvance = !overflow && nextCandidate < totalBytes

        Button {
            Task {
                await inspector.pageHexBackward(step: step)
                syncAddressInput()
            }
        } label: {
            Label("Previous Page", systemImage: "chevron.backward")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(inspector.hexOffset == 0)

        Button {
            Task {
                await inspector.pageHexForward(step: step)
                syncAddressInput()
            }
        } label: {
            Label("Next Page", systemImage: "chevron.forward")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!canAdvance)

        Spacer(minLength: 4)

        Picker("Page Size", selection: $pageBytes) {
            ForEach(allowedPageSizes, id: \.self) { size in
                Text("\(size) B").tag(size)
            }
        }
        .pickerStyle(.menu)
        .onChange(of: pageBytes) { _, newSize in
            Task {
                await inspector.loadHexPage(offset: inspector.hexOffset, length: newSize)
            }
        }
    }

    // MARK: - Navigation & Context Actions

    private func syncAddressInput() {
        if addressMode == .vmAddress, let vm = inspector.hexPage?.baseVMAddress {
            addressInput = InspectorFormatting.hex(vm)
        } else {
            addressInput = InspectorFormatting.hex(inspector.hexOffset)
        }
    }

    private func jumpToAddressInput() {
        let preferHex = addressMode == .vmAddress
        guard let parsed = InspectorFormatting.parseHexOrDecimal(addressInput, preferHex: preferHex) else {
            offsetError = addressMode == .vmAddress
                ? "Enter a valid hexadecimal virtual address (e.g. 0x100004000)."
                : "Enter a valid non-negative decimal or 0x hexadecimal byte offset."
            return
        }

        if addressMode == .vmAddress {
            guard let targetOffset = resolveFileOffset(forVMAddress: parsed) else {
                offsetError = "VM address \(InspectorFormatting.hex(parsed)) is not mapped inside this slice's segments."
                return
            }
            offsetError = nil
            Task {
                await inspector.openHexAt(
                    relativePath: activePath,
                    offset: targetOffset,
                    vmAddress: parsed,
                    includeARM64: inspector.hexIncludeARM64
                )
                syncAddressInput()
            }
        } else {
            offsetError = nil
            let mappedVM: UInt64? = matchedSlice.flatMap { slice in
                guard parsed >= slice.sliceOffset else { return nil }
                return slice.vmAddress(forFileOffset: parsed - slice.sliceOffset)
            }
            Task {
                await inspector.openHexAt(
                    relativePath: activePath,
                    offset: parsed,
                    vmAddress: mappedVM,
                    includeARM64: inspector.hexIncludeARM64
                )
                syncAddressInput()
            }
        }
    }

    private func jumpToBranchTarget(_ line: ARM64InstructionLine) {
        guard let targetVM = line.branchTargetVM else { return }
        guard let targetOffset = resolveFileOffset(forVMAddress: targetVM) else {
            offsetError = "Branch target \(InspectorFormatting.hex(targetVM)) is outside mapped local file segments."
            return
        }
        offsetError = nil
        Task {
            await inspector.openHexAt(
                relativePath: activePath,
                offset: targetOffset,
                vmAddress: targetVM,
                includeARM64: true
            )
            syncAddressInput()
        }
    }

    private func triggerXRefSearch(for line: ARM64InstructionLine) {
        let targetVM = line.branchTargetVM ?? line.vmAddress
        let label = line.resolvedSymbol ?? line.instructionText
        xrefSheetTarget = ARM64XRefSheetTarget(targetVMAddress: targetVM, label: label)
        Task {
            await inspector.runARM64XRefSearch(relativePath: activePath, targetVMAddress: targetVM)
        }
    }

    private func sendInstructionToChat(_ line: ARM64InstructionLine) {
        let snippet = "Analyze ARM64 instruction in `\(activePath)` at `\(InspectorFormatting.hex(line.vmAddress))` (off `\(InspectorFormatting.hex(line.fileOffset))`):\n```asm\n\(line.formattedLine)\n```"
        let chat = appState.chatViewModel
        chat.selectedContextExcerpt = line.formattedLine
        if chat.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chat.composerText = snippet
        } else {
            chat.composerText += "\n\n\(snippet)"
        }
        appState.selectedSegment = .chat
    }

    private func resolveFileOffset(forVMAddress targetVM: UInt64) -> UInt64? {
        HexSliceResolver.resolveFileOffset(
            forVMAddress: targetVM,
            slice: matchedSlice,
            page: inspector.hexPage
        )
    }
}
