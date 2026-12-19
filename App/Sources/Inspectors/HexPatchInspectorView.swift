import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Content-first VM-aware Hex Viewer & interactive ARM64 Disassembler with native iOS 27
/// bottom-bar workbench controls, Hopper-style address history, wildcard `find_hex` sheet,
/// and reversible scratch-copy binary patching.
struct HexPatchInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let relativePath: String

    @State private var addressMode: HexAddressMode = .fileOffset
    @State private var addressInput: String = "0x0"
    @State private var pageBytes: Int = 256
    @State private var offsetError: String? = nil
    @State private var isShowingInfoPopover = false
    @State private var isShowingJumpSheet = false
    @State private var isShowingFindSheet = false
    @State private var isShowingPatchSheet = false
    @State private var xrefSheetTarget: ARM64XRefSheetTarget? = nil

    init(appState: RivetAppState, relativePath: String) {
        self.appState = appState
        self.relativePath = relativePath
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var activePath: String {
        inspector.hexRelativePath.isEmpty ? relativePath : inspector.hexRelativePath
    }

    private var fileName: String {
        let name = (activePath as NSString).lastPathComponent
        return name.isEmpty ? "Hex & Disasm" : name
    }

    private var offsetAndVMSummary: String {
        let offText = InspectorFormatting.hex(inspector.hexOffset)
        if let baseVM = inspector.hexPage?.baseVMAddress {
            return "off \(offText) · vm \(InspectorFormatting.hex(baseVM))"
        }
        return "off \(offText) · \(pageBytes) B"
    }

    private var matchedSlice: MachOSliceReport? {
        HexSliceResolver.matchSlice(
            activePath: activePath,
            inventories: appState.workspaceStore.inventories,
            baseVMAddress: inspector.hexPage?.baseVMAddress
        )
    }

    private var canPageForward: Bool {
        let totalBytes = inspector.hexPage?.totalFileSize ?? 0
        let (nextCandidate, overflow) = inspector.hexOffset.addingReportingOverflow(UInt64(pageBytes))
        return !overflow && nextCandidate < totalBytes
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let offsetError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.statusError)
                            .accessibilityHidden(true)
                        Text(offsetError)
                            .font(.caption)
                            .foregroundStyle(palette.statusError)
                        Spacer(minLength: 4)
                        Button("Dismiss") {
                            self.offsetError = nil
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }
                    .padding(10)
                    .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
                }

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

                BoundedHexDumpCard(page: inspector.hexPage, fallbackError: inspector.lastError)
            }
            .padding()
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .background { palette.canvas.ignoresSafeArea() }
        .navigationTitle(fileName)
        .navigationSubtitle(offsetAndVMSummary)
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

                Button {
                    isShowingInfoPopover = true
                } label: {
                    Label("Binary Info", systemImage: "info.circle")
                }
                .popover(isPresented: $isShowingInfoPopover) {
                    HexInfoPopoverView(
                        activePath: activePath,
                        page: inspector.hexPage,
                        hexOffset: inspector.hexOffset,
                        matchedSlice: matchedSlice
                    )
                }
            }

            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    Task {
                        await inspector.pageHexBackward(step: UInt64(pageBytes))
                        syncAddressInput()
                    }
                } label: {
                    Label("Previous Page", systemImage: "chevron.backward")
                }
                .disabled(inspector.hexOffset == 0)

                Button {
                    Task {
                        await inspector.pageHexForward(step: UInt64(pageBytes))
                        syncAddressInput()
                    }
                } label: {
                    Label("Next Page", systemImage: "chevron.forward")
                }
                .disabled(!canPageForward)
            }

            ToolbarSpacer(.flexible, placement: .bottomBar)

            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    syncAddressInput()
                    isShowingJumpSheet = true
                } label: {
                    Label("Jump", systemImage: "arrow.right.to.line")
                }

                Button {
                    isShowingFindSheet = true
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }

                Button {
                    toggleARM64()
                } label: {
                    Label("ARM64", systemImage: "cpu")
                }
                .tint(inspector.hexIncludeARM64 ? palette.accent : nil)

                Button {
                    isShowingPatchSheet = true
                } label: {
                    Label("Patch", systemImage: "wrench.and.screwdriver")
                }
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
        .sheet(isPresented: $isShowingJumpSheet) {
            HexJumpSheet(
                addressMode: $addressMode,
                addressInput: $addressInput,
                pageBytes: $pageBytes,
                offsetError: $offsetError,
                matchedSlice: matchedSlice,
                onJumpInput: {
                    if jumpToAddressInput() {
                        isShowingJumpSheet = false
                    }
                },
                onJumpSectionOrFunction: { fileOffset, vmAddr, includeARM64 in
                    offsetError = nil
                    isShowingJumpSheet = false
                    Task {
                        await inspector.openHexAt(
                            relativePath: activePath,
                            offset: fileOffset,
                            vmAddress: vmAddr,
                            includeARM64: includeARM64
                        )
                        syncAddressInput()
                    }
                },
                onPageSizeChanged: { newSize in
                    Task {
                        await inspector.loadHexPage(offset: inspector.hexOffset, length: newSize)
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingFindSheet) {
            HexPatternSearchSheet(
                inspector: inspector,
                activePath: activePath
            ) { match in
                isShowingFindSheet = false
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
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isShowingPatchSheet) {
            HexPatchSheet(inspector: inspector)
                .presentationDetents([.medium, .large])
        }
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
    }

    // MARK: - Navigation & Context Actions

    private func toggleARM64() {
        inspector.hexIncludeARM64.toggle()
        Task {
            await inspector.loadHexPage(offset: inspector.hexOffset, length: pageBytes)
        }
    }

    private func syncAddressInput() {
        if addressMode == .vmAddress, let vm = inspector.hexPage?.baseVMAddress {
            addressInput = InspectorFormatting.hex(vm)
        } else {
            addressInput = InspectorFormatting.hex(inspector.hexOffset)
        }
    }

    @discardableResult
    private func jumpToAddressInput() -> Bool {
        let preferHex = addressMode == .vmAddress
        guard let parsed = InspectorFormatting.parseHexOrDecimal(addressInput, preferHex: preferHex) else {
            offsetError = addressMode == .vmAddress
                ? "Enter a valid hexadecimal virtual address (e.g. 0x100004000)."
                : "Enter a valid non-negative decimal or 0x hexadecimal byte offset."
            return false
        }

        if addressMode == .vmAddress {
            guard let targetOffset = resolveFileOffset(forVMAddress: parsed) else {
                offsetError = "VM address \(InspectorFormatting.hex(parsed)) is not mapped inside this slice's segments."
                return false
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
            return true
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
            return true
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
