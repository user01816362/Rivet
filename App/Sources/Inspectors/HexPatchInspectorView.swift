import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Bounded paged hex viewer (max 4,096 B/page) with ARM64 instruction summary and
/// strictly reversible scratch-copy binary version-label editor.
struct HexPatchInspectorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let appState: RivetAppState
    let relativePath: String

    @State private var offsetInput: String = "0x0"
    @State private var pageBytes: Int = 256
    @State private var pendingApplyPreview: BinaryPatchPreview? = nil
    @State private var offsetError: String? = nil

    private let allowedPageSizes = [256, 512, 1_024, 4_096]

    init(appState: RivetAppState, relativePath: String) {
        self.appState = appState
        self.relativePath = relativePath
    }

    private var inspector: InspectorViewModel { appState.inspectorViewModel }
    private var activePath: String {
        inspector.hexRelativePath.isEmpty ? relativePath : inspector.hexRelativePath
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerAndControlsCard(palette: palette)
                hexDumpCard(palette: palette)

                if inspector.hexIncludeARM64,
                   let arm64 = inspector.hexPage?.arm64Summary,
                   !arm64.isEmpty {
                    arm64SummaryCard(lines: arm64, palette: palette)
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
        .task(id: relativePath) {
            if !relativePath.isEmpty {
                await inspector.loadHexPage(relativePath: relativePath, offset: 0, length: pageBytes)
                offsetInput = InspectorFormatting.hex(inspector.hexOffset)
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

    @ViewBuilder
    private func headerAndControlsCard(palette: RivetPalette) -> some View {
        @Bindable var vm = inspector
        let totalBytes = vm.hexPage?.totalFileSize ?? 0
        let pageCount = vm.hexPage?.bytes.count ?? 0
        let isOriginal = activePath.hasPrefix("\(WorkspaceFolder.originals.rawValue)/")

        InspectorSectionCard(
            title: (activePath as NSString).lastPathComponent,
            subtitle: activePath
        ) {
            InspectorBadgePill(
                text: isOriginal ? "Immutable Original" : "Workspace File",
                tint: isOriginal ? palette.statusWarning : palette.graphiteAccent,
                systemImage: isOriginal ? "lock.fill" : "doc"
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
                label: "Current Window",
                value: "\(InspectorFormatting.hex(vm.hexOffset)) (\(pageCount) B / cap \(ReversibleBinaryEditor.maxHexPageBytes) B)",
                isTechnicalLTR: true
            )

            HStack(spacing: 8) {
                TextField("Offset (e.g. 0x4000)", text: $offsetInput)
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
                    .onSubmit { jumpToInputOffset() }

                Button("Jump") { jumpToInputOffset() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
    private func pagingControls(totalBytes: UInt64) -> some View {
        let step = UInt64(pageBytes)
        let (nextCandidate, overflow) = inspector.hexOffset.addingReportingOverflow(step)
        let canAdvance = !overflow && nextCandidate < totalBytes

        Button {
            Task {
                await inspector.pageHexBackward(step: step)
                offsetInput = InspectorFormatting.hex(inspector.hexOffset)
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
                offsetInput = InspectorFormatting.hex(inspector.hexOffset)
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

    @ViewBuilder
    private func hexDumpCard(palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "Bounded Hex Dump",
            subtitle: "Read-only 16-byte columns · LTR monospace"
        ) {
            if let page = inspector.hexPage, !page.formattedLines.isEmpty {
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
                Text(inspector.lastError ?? "No bytes loaded for this file offset.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func arm64SummaryCard(lines: [String], palette: RivetPalette) -> some View {
        InspectorSectionCard(
            title: "ARM64 Instruction Summary",
            subtitle: "Read-only 4-byte word decode (\(lines.count) instructions)"
        ) {
            ScrollView(.horizontal) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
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

    private func jumpToInputOffset() {
        let trimmed = offsetInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parsed: UInt64?
        if trimmed.hasPrefix("0x") {
            parsed = UInt64(trimmed.dropFirst(2), radix: 16)
        } else {
            parsed = UInt64(trimmed, radix: 10)
        }
        guard let targetOffset = parsed else {
            offsetError = "Enter a valid non-negative decimal or 0x hexadecimal byte offset."
            return
        }
        offsetError = nil
        Task {
            await inspector.loadHexPage(offset: targetOffset, length: pageBytes)
            offsetInput = InspectorFormatting.hex(inspector.hexOffset)
        }
    }
}
