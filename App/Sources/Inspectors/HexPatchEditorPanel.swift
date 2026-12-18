import Foundation
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Reversible scratch-copy binary editor panel displaying dry-run `BinaryPatchPreview`,
/// explicit code-signature impact warnings, scratch apply receipts, and byte-identical restore.
struct HexPatchEditorPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel
    let onRequestApply: (BinaryPatchPreview) -> Void

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        @Bindable var vm = inspector

        InspectorSectionCard(
            title: "Reversible Scratch Binary Editor",
            subtitle: "Fixed-size version label edit in scratch copy · Originals untouched"
        ) {
            Text("Inspect and validate a fixed-size label replacement (e.g. RIVET_MATH_VER=1.0.0 → 1.0.1 or ATLAS_VER=49.0.0 → 49.0.1). Size changes, stale bytes, encrypted slices, and overlapping spans are rejected automatically.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    TextField("Fixed-size replacement label", text: $vm.patchVersionLabel)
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

                    Text("\(vm.patchVersionLabel.utf8.count) B")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }

                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        presetChip("RIVET_MATH_VER=1.0.1", palette: palette)
                        presetChip("ATLAS_VER=49.0.1", palette: palette)
                    }
                }
                .scrollIndicators(.hidden)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    patchActionButtons(palette: palette)
                }
                VStack(spacing: 8) {
                    patchActionButtons(palette: palette)
                }
            }

            if let preview = vm.patchPreview {
                patchPreviewBlock(preview, palette: palette)
            }

            if let receipt = vm.lastPatchReceipt {
                patchReceiptBlock(receipt, palette: palette)
            }

            if let restoreMessage = vm.lastPatchRestoreMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(palette.statusVerified)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Byte-Identical Verified")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.statusVerified)
                        Text(restoreMessage)
                            .font(.caption2)
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                        .fill(palette.statusVerified.opacity(colorScheme == .dark ? 0.16 : 0.10))
                }
            }
        }
    }

    @ViewBuilder
    private func presetChip(_ label: String, palette: RivetPalette) -> some View {
        Button {
            inspector.patchVersionLabel = label
        } label: {
            Text(verbatim: label)
                .font(.caption2.monospaced())
                .foregroundStyle(palette.primaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    Capsule(style: .continuous)
                        .fill(palette.elevatedSurface)
                }
                .rivetTechnicalLTR()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func patchActionButtons(palette: RivetPalette) -> some View {
        Button {
            Task { await inspector.previewFixedSizeVersionPatch() }
        } label: {
            Label("Preview Patch", systemImage: "eye")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            if let preview = inspector.patchPreview, preview.isValid {
                onRequestApply(preview)
            }
        } label: {
            Label("Apply to Scratch Copy", systemImage: "doc.badge.gearshape")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
        .disabled(inspector.patchPreview?.isValid != true)
    }

    @ViewBuilder
    private func patchPreviewBlock(_ preview: BinaryPatchPreview, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Patch Preview")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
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
                        .font(.caption2.monospaced().weight(.semibold))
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

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(palette.statusWarning)
                    .accessibilityHidden(true)
                Text(preview.signatureImpactWarning)
                    .font(.caption2)
                    .foregroundStyle(palette.statusWarning)
            }

            if !preview.isValid, let reason = preview.rejectionReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(palette.statusError)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface.opacity(0.7))
        }
    }

    @ViewBuilder
    private func patchReceiptBlock(_ receipt: BinaryPatchReceipt, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Scratch Copy Receipt")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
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
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(palette.elevatedSurface.opacity(0.7))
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
