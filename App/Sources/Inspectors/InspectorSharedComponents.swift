import Foundation
import RivetAnalysis
import RivetCore
import RivetDesignSystem
import SwiftUI

/// Clean borderless elevated surface card with optional subtitle and trailing header content.
struct InspectorSectionCard<Trailing: View, Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var padding: CGFloat = 14
    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 10

    private let title: String
    private let subtitle: String?
    private let trailing: Trailing
    private let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(alignment: .leading, spacing: spacing) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: spacing) {
                    headerText(palette: palette)
                    Spacer(minLength: spacing)
                    trailing
                }
                VStack(alignment: .leading, spacing: spacing / 2) {
                    headerText(palette: palette)
                    trailing
                }
            }

            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(padding)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func headerText(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
    }
}

extension InspectorSectionCard where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, subtitle: subtitle, trailing: { EmptyView() }, content: content)
    }
}

/// Compact capsule badge rendered with Rivet's restrained adaptive tint opacity.
struct InspectorBadgePill: View {
    @Environment(\.colorScheme) private var colorScheme

    let text: String
    let tint: Color
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background {
            Capsule(style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.12))
        }
    }
}

/// Adaptive key-value metadata row preserving strict LTR layout for technical identifiers.
struct InspectorKeyValueRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let label: String
    let value: String
    var isTechnicalLTR: Bool = false

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    labelView(palette: palette)
                    valueView(palette: palette, alignment: .leading)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    labelView(palette: palette)
                    Spacer(minLength: 8)
                    valueView(palette: palette, alignment: .trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func labelView(palette: RivetPalette) -> some View {
        Text(label)
            .font(.subheadline)
            .foregroundStyle(palette.secondaryText)
    }

    @ViewBuilder
    private func valueView(palette: RivetPalette, alignment: TextAlignment) -> some View {
        if isTechnicalLTR {
            Text(verbatim: value)
                .font(.footnote.monospaced())
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(alignment)
                .textSelection(.enabled)
                .rivetTechnicalLTR()
        } else {
            Text(value)
                .font(.subheadline)
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(alignment)
        }
    }
}

/// Wrapper making `EvidenceCoordinate` directly usable with `.sheet(item:)`.
struct InspectedCoordinateItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let detail: String
    let coordinate: EvidenceCoordinate

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        detail: String,
        coordinate: EvidenceCoordinate
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.coordinate = coordinate
    }
}

/// Sheet presenting an unambiguous `EvidenceCoordinate` (digest, path, arch, parser, offset vs vmaddr)
/// with 1-tap unpacked binary jump to Hex Viewer or ARM64 Disassembly.
struct EvidenceCoordinateDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let item: InspectedCoordinateItem
    let appState: RivetAppState?
    let onPin: (() -> Void)?

    @State private var didCopy = false
    @State private var didPin = false
    @State private var isResolvingHex = false
    @State private var jumpError: String? = nil

    init(
        item: InspectedCoordinateItem,
        appState: RivetAppState? = nil,
        onPin: (() -> Void)? = nil
    ) {
        self.item = item
        self.appState = appState
        self.onPin = onPin
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let coord = item.coordinate
        let isObserved = coord.certainty == RivetAnalysis.EvidenceCertainty.observed
        let certaintyTint = isObserved ? palette.statusVerified : palette.statusWarning
        let canJumpToBinary = appState != nil && (coord.fileOffset != nil || coord.virtualAddress != nil)

        NavigationStack {
            List {
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.title)
                            .font(.headline)
                            .foregroundStyle(palette.primaryText)
                        Spacer(minLength: 8)
                        InspectorBadgePill(
                            text: isObserved ? "Observed" : "Inferred",
                            tint: certaintyTint,
                            systemImage: isObserved ? "checkmark.seal" : "questionmark.circle"
                        )
                    }

                    if !item.detail.isEmpty {
                        Text(verbatim: item.detail)
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                            .textSelection(.enabled)
                            .rivetTechnicalLTR()
                    }
                } header: {
                    Text("Evidence Summary")
                }

                Section("Coordinate") {
                    InspectorKeyValueRow(label: "Artifact SHA-256", value: coord.artifactDigest, isTechnicalLTR: true)
                    InspectorKeyValueRow(label: "Relative Path", value: coord.relativePath, isTechnicalLTR: true)
                    InspectorKeyValueRow(label: "Architecture", value: coord.architecture ?? "n/a", isTechnicalLTR: true)
                    InspectorKeyValueRow(label: "Parser Version", value: coord.parserVersion, isTechnicalLTR: true)
                    InspectorKeyValueRow(
                        label: "File Offset",
                        value: coord.fileOffset.map(InspectorFormatting.hex) ?? "Not applicable",
                        isTechnicalLTR: true
                    )
                    InspectorKeyValueRow(
                        label: "Virtual Address",
                        value: coord.virtualAddress.map(InspectorFormatting.hex) ?? "Not applicable",
                        isTechnicalLTR: true
                    )
                    if let line = coord.sourceLine {
                        InspectorKeyValueRow(label: "Source Line", value: "Line \(line)", isTechnicalLTR: true)
                    }
                }

                if canJumpToBinary, let appState {
                    Section("Inspect Binary") {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                binaryJumpButtons(coord: coord, appState: appState, palette: palette)
                            }
                            VStack(spacing: 10) {
                                binaryJumpButtons(coord: coord, appState: appState, palette: palette)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                        if let jumpError {
                            Text(jumpError)
                                .font(.caption)
                                .foregroundStyle(palette.statusWarning)
                        }
                    }
                }

                Section {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            coordinateActionButtons(coord: coord, palette: palette)
                        }
                        VStack(spacing: 10) {
                            coordinateActionButtons(coord: coord, palette: palette)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
            .listStyle(.insetGrouped)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("Evidence Coordinate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func binaryJumpButtons(
        coord: EvidenceCoordinate,
        appState: RivetAppState,
        palette: RivetPalette
    ) -> some View {
        Button {
            Task { await performBinaryJump(coord: coord, appState: appState, includeARM64: false) }
        } label: {
            Label("Open in Hex", systemImage: "number.square")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .disabled(isResolvingHex)

        Button {
            Task { await performBinaryJump(coord: coord, appState: appState, includeARM64: true) }
        } label: {
            Label("Disassemble Here", systemImage: "cpu")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .disabled(isResolvingHex)
    }

    @ViewBuilder
    private func coordinateActionButtons(coord: EvidenceCoordinate, palette: RivetPalette) -> some View {
        Button {
            InspectorFormatting.copyToPasteboard(
                "\(item.title)\n\(InspectorFormatting.coordinateSummary(coord))\nsha256=\(coord.artifactDigest)"
            )
            didCopy = true
            appState?.showToast("Copied coordinate")
        } label: {
            Label(didCopy ? "Copied" : "Copy Coordinate", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)

        if let onPin {
            Button {
                onPin()
                didPin = true
                appState?.showToast("Pinned finding")
            } label: {
                Label(didPin ? "Pinned" : "Pin Finding", systemImage: didPin ? "pin.fill" : "pin")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(palette.accent)
        }
    }

    private func performBinaryJump(
        coord: EvidenceCoordinate,
        appState: RivetAppState,
        includeARM64: Bool
    ) async {
        isResolvingHex = true
        jumpError = nil
        defer { isResolvingHex = false }

        let opened = await InspectorFormatting.resolveAndOpenHex(
            appState: appState,
            artifactDigest: coord.artifactDigest,
            binaryRelativePath: coord.relativePath,
            fileOffset: coord.fileOffset,
            vmAddress: coord.virtualAddress,
            includeARM64: includeARM64
        )
        if opened {
            dismiss()
        } else {
            jumpError = "Unable to unpack '\(coord.relativePath)' for direct hex inspection."
        }
    }
}
