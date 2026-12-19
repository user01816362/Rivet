import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Native modal sheet hosting `HexPatchEditorPanel` with scratch-copy confirmation dialog.
struct HexPatchSheet: View {
    @Environment(\.dismiss) private var dismiss

    let inspector: InspectorViewModel

    @State private var pendingApplyPreview: BinaryPatchPreview? = nil

    var body: some View {
        NavigationStack {
            HexPatchEditorPanel(inspector: inspector) { validPreview in
                pendingApplyPreview = validPreview
            }
            .navigationTitle("Scratch Binary Patch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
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
    }
}

/// Reversible scratch-copy binary editor built on native `List(.insetGrouped)`, displaying
/// dry-run `BinaryPatchPreview`, code-signature impact warnings, scratch receipts, and restore.
struct HexPatchEditorPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel
    let onRequestApply: (BinaryPatchPreview) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        List {
            Section {
                HStack(spacing: 8) {
                    TextField("Fixed-size replacement label", text: $vm.patchVersionLabel)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()

                    Text("\(vm.patchVersionLabel.utf8.count) B")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        presetChip("RIVET_MATH_VER=1.0.1")
                        presetChip("ATLAS_VER=49.0.1")
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        patchActionButtons(palette: palette)
                    }
                    VStack(spacing: 8) {
                        patchActionButtons(palette: palette)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            } header: {
                Text("Fixed-Size Label Replacement")
            } footer: {
                Text("Writes strictly to a scratch copy in Changes/BinaryScratch/. Originals are never modified; size changes, stale bytes, encrypted slices, and overlapping spans are rejected automatically.")
            }

            if let preview = vm.patchPreview {
                patchPreviewSection(preview, palette: palette)
            }

            if let receipt = vm.lastPatchReceipt {
                patchReceiptSection(receipt, palette: palette)
            }

            if let restoreMessage = vm.lastPatchRestoreMessage {
                Section("Restore Verification") {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(palette.statusVerified)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Byte-Identical Verified")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.statusVerified)
                            Text(restoreMessage)
                                .font(.caption)
                                .foregroundStyle(palette.primaryText)
                                .rivetTechnicalLTR()
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @ViewBuilder
    private func presetChip(_ label: String) -> some View {
        Button {
            inspector.patchVersionLabel = label
        } label: {
            Text(verbatim: label)
                .font(.caption2.monospaced())
                .rivetTechnicalLTR()
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    @ViewBuilder
    private func patchActionButtons(palette: RivetPalette) -> some View {
        Button {
            Task { await inspector.previewFixedSizeVersionPatch() }
        } label: {
            Label("Preview Patch", systemImage: "eye")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)

        Button {
            if let preview = inspector.patchPreview, preview.isValid {
                onRequestApply(preview)
            }
        } label: {
            Label("Apply to Scratch Copy", systemImage: "doc.badge.gearshape")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .disabled(inspector.patchPreview?.isValid != true)
    }

    @ViewBuilder
    private func patchPreviewSection(_ preview: BinaryPatchPreview, palette: RivetPalette) -> some View {
        Section("Patch Preview") {
            HStack {
                Text("Validation")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: preview.isValid ? "Valid Fixed-Size Patch" : "Rejected",
                    tint: preview.isValid ? palette.statusVerified : palette.statusError,
                    systemImage: preview.isValid ? "checkmark.circle" : "xmark.octagon"
                )
            }

            InspectorKeyValueRow(label: "Slice", value: preview.architecture, isTechnicalLTR: true)
            InspectorKeyValueRow(
                label: "Original SHA-256",
                value: InspectorFormatting.shortDigest(preview.originalSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )

            ForEach(preview.entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(entry.label) @ \(InspectorFormatting.hex(entry.fileOffset))")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(verbatim: "Expected:    \(describeBytes(entry.expectedBytes))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.diffRemoveForeground)
                    Text(verbatim: "Replacement: \(describeBytes(entry.replacementBytes))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(palette.diffAddForeground)
                }
                .rivetTechnicalLTR()
            }

            Label(preview.signatureImpactWarning, systemImage: "exclamationmark.shield.fill")
                .font(.caption)
                .foregroundStyle(palette.statusWarning)

            if !preview.isValid, let reason = preview.rejectionReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(palette.statusError)
            }
        }
    }

    @ViewBuilder
    private func patchReceiptSection(_ receipt: BinaryPatchReceipt, palette: RivetPalette) -> some View {
        Section("Scratch Copy Receipt") {
            HStack {
                Text("Code Signature")
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 4)
                InspectorBadgePill(
                    text: receipt.signatureInvalidated ? "Signature Invalidated" : "Verified",
                    tint: palette.statusWarning
                )
            }
            InspectorKeyValueRow(
                label: "Before SHA-256",
                value: InspectorFormatting.shortDigest(receipt.originalSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(
                label: "After SHA-256",
                value: InspectorFormatting.shortDigest(receipt.patchedSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(label: "Scratch File", value: receipt.scratchFileURL.lastPathComponent, isTechnicalLTR: true)
            InspectorKeyValueRow(label: "Immutable Backup", value: receipt.backupFileURL.lastPathComponent, isTechnicalLTR: true)

            Button {
                Task { await inspector.restoreLastBinaryPatch() }
            } label: {
                Label("Restore & Verify Hash", systemImage: "arrow.uturn.backward.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
        }
    }

    private func describeBytes(_ data: Data) -> String {
        let normalized = Array(data)
        let hex = normalized.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ")
        let printable = normalized.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
        if printable, let text = String(bytes: normalized, encoding: .utf8) {
            return "\"\(text)\" [\(hex)]"
        }
        return "[\(hex)]"
    }
}

/// Compact popover surfacing file size, read-only status, offset/page info, and Mach-O slice metadata.
struct HexInfoPopoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let activePath: String
    let page: HexPage?
    let hexOffset: UInt64
    let matchedSlice: MachOSliceReport?

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let totalBytes = page?.totalFileSize ?? 0
        let pageCount = page?.bytes.count ?? 0
        let isOriginal = activePath.hasPrefix("\(WorkspaceFolder.originals.rawValue)/")
        let isUnpacked = activePath.hasPrefix("/")
        let statusLabel = isOriginal ? "Read-Only Original" : (isUnpacked ? "Unpacked Binary" : "Workspace File")

        NavigationStack {
            List {
                Section("Binary Metadata") {
                    InspectorKeyValueRow(label: "Status", value: statusLabel)
                    InspectorKeyValueRow(
                        label: "File Size",
                        value: InspectorFormatting.formatBytes(totalBytes, locale: locale)
                    )
                    InspectorKeyValueRow(
                        label: "File Offset",
                        value: "\(InspectorFormatting.hex(hexOffset)) (\(pageCount) B)",
                        isTechnicalLTR: true
                    )
                    if let baseVM = page?.baseVMAddress {
                        InspectorKeyValueRow(
                            label: "Virtual Address",
                            value: InspectorFormatting.paddedHex(baseVM, width: 8),
                            isTechnicalLTR: true
                        )
                    }
                    if let slice = matchedSlice {
                        InspectorKeyValueRow(label: "Architecture", value: slice.architecture, isTechnicalLTR: true)
                        if let uuid = slice.uuid {
                            InspectorKeyValueRow(label: "LC_UUID", value: uuid, isTechnicalLTR: true)
                        }
                    }
                }

                if isOriginal {
                    Section {
                        Text("Originals/ is immutable. Any binary patch executes strictly inside Changes/BinaryScratch/.")
                            .font(.caption)
                            .foregroundStyle(palette.statusWarning)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Binary Info")
            .navigationBarTitleDisplayMode(.inline)
        }
        .frame(minWidth: 300, minHeight: 280)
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
