import Foundation
import SwiftUI

/// Distinguishes directly observed facts from inferred relationships per Rivet's evidence contract.
public enum EvidenceCertainty: String, CaseIterable, Codable, Hashable, Sendable {
    case observed
    case inferred

    public var localizedLabel: LocalizedStringResource {
        switch self {
        case .observed:
            return LocalizedStringResource(
                "Observed",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Evidence certainty label indicating a directly measured or parsed fact."
            )
        case .inferred:
            return LocalizedStringResource(
                "Inferred",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Evidence certainty label indicating a heuristic or suspected relationship."
            )
        }
    }

    public var systemImage: String {
        switch self {
        case .observed:
            return "checkmark.seal"
        case .inferred:
            return "questionmark.circle"
        }
    }
}

/// Model describing a tappable evidence reference shown in chat, diffs, or inspection panels.
public struct EvidenceLinkItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let systemImage: String
    public let location: String?
    public let certainty: EvidenceCertainty
    public let detailSummary: String?

    public init(
        id: String,
        label: String,
        systemImage: String = "doc.text.magnifyingglass",
        location: String? = nil,
        certainty: EvidenceCertainty = .observed,
        detailSummary: String? = nil
    ) {
        self.id = id
        self.label = label
        self.systemImage = systemImage
        self.location = location
        self.certainty = certainty
        self.detailSummary = detailSummary
    }
}

/// Compact tappable evidence pill displaying an icon, label, optional monospaced LTR offset/path,
/// and an explicit Observed vs. Inferred indicator.
public struct EvidenceLinkChip: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @ScaledMetric(relativeTo: .footnote) private var itemSpacing: CGFloat = 6
    @ScaledMetric(relativeTo: .footnote) private var horizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var verticalPadding: CGFloat = 6

    private let item: EvidenceLinkItem
    private let action: () -> Void

    public init(item: EvidenceLinkItem, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    public init(
        label: String,
        systemImage: String = "doc.text.magnifyingglass",
        location: String? = nil,
        certainty: EvidenceCertainty = .observed,
        detailSummary: String? = nil,
        action: @escaping () -> Void
    ) {
        self.item = EvidenceLinkItem(
            id: "\(label)|\(location ?? "")|\(certainty.rawValue)",
            label: label,
            systemImage: systemImage,
            location: location,
            certainty: certainty,
            detailSummary: detailSummary
        )
        self.action = action
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let strokeWidth: CGFloat = contrast == .increased ? 1.25 : 0.75

        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: itemSpacing) {
                    leadingIconAndLabel(palette: palette)
                    if let location = item.location, !location.isEmpty {
                        locationText(location, palette: palette)
                    }
                    certaintyBadge(palette: palette)
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.tertiaryText)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: itemSpacing / 1.5) {
                    HStack(spacing: itemSpacing) {
                        leadingIconAndLabel(palette: palette)
                        Spacer(minLength: itemSpacing)
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    if let location = item.location, !location.isEmpty {
                        locationText(location, palette: palette)
                    }
                    certaintyBadge(palette: palette)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .fill(palette.elevatedSurface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: strokeWidth)
            }
            .clipShape(.rect(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(
            Text("Opens linked evidence record.", bundle: #bundle, comment: "VoiceOver hint for an evidence link chip.")
        )
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func leadingIconAndLabel(palette: RivetPalette) -> some View {
        Image(systemName: item.systemImage)
            .font(.footnote.weight(.medium))
            .foregroundStyle(palette.graphiteAccent)
            .accessibilityHidden(true)

        Text(item.label)
            .font(.footnote.weight(.medium))
            .foregroundStyle(palette.primaryText)
            .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func locationText(_ location: String, palette: RivetPalette) -> some View {
        Text(verbatim: location)
            .font(.caption)
            .foregroundStyle(palette.secondaryText)
            .rivetTechnicalLTR()
    }

    @ViewBuilder
    private func certaintyBadge(palette: RivetPalette) -> some View {
        let tint = item.certainty == .observed ? palette.statusVerified : palette.statusWarning
        HStack(spacing: 3) {
            Image(systemName: item.certainty.systemImage)
                .font(.caption2)
                .accessibilityHidden(true)
            Text(item.certainty.localizedLabel)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background {
            Capsule(style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
        }
    }

    private var accessibilityLabelText: Text {
        let certaintyText = Text(item.certainty.localizedLabel)
        if let location = item.location, !location.isEmpty {
            return Text(
                "\(item.label), \(location), \(certaintyText)",
                bundle: #bundle,
                comment: "VoiceOver label for an evidence chip — first placeholder is label, second is offset or path, third is observed or inferred."
            )
        }
        return Text(
            "\(item.label), \(certaintyText)",
            bundle: #bundle,
            comment: "VoiceOver label for an evidence chip without a location — first placeholder is label, second is observed or inferred."
        )
    }
}
