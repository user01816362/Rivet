import SwiftUI

// MARK: - View Modifiers

public extension View {
    /// Forces technical tokens (hex addresses, file paths, symbols, diffs, commands, and code)
    /// to render left-to-right in a Dynamic Type-scaled monospaced face even inside Arabic RTL.
    func rivetTechnicalLTR() -> some View {
        self
            .monospaced()
            .environment(\.layoutDirection, .leftToRight)
    }

    /// Applies Rivet's neutral Graphite card surface with an adaptive hairline border.
    func rivetSurfaceCard(cornerRadius: CGFloat = RivetMetrics.cardCornerRadius) -> some View {
        modifier(RivetSurfaceCardModifier(cornerRadius: cornerRadius))
    }

    /// Applies a restrained translucent material surface with a crisp neutral hairline
    /// for navigation controls, floating composer bars, and overlays.
    func rivetRestrainedGlassBar(cornerRadius: CGFloat = RivetMetrics.barCornerRadius) -> some View {
        modifier(RivetRestrainedGlassBarModifier(cornerRadius: cornerRadius))
    }

    /// Applies Rivet's quiet neutral graphite chip styling.
    func rivetQuietChip() -> some View {
        modifier(RivetQuietChipModifier())
    }

    /// Applies a live-recomputing `RivetAppearanceMode` without restarting sessions.
    func rivetAppearance(_ mode: RivetAppearanceMode) -> some View {
        preferredColorScheme(mode.colorScheme)
    }
}

// MARK: - Private Modifier Implementations

private struct RivetSurfaceCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let strokeWidth: CGFloat = contrast == .increased ? 1.25 : 0.75

        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(palette.surface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: strokeWidth)
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct RivetRestrainedGlassBarModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let isIncreased = contrast == .increased
        let strokeWidth: CGFloat = isIncreased ? 1.25 : 0.75
        let material: AnyShapeStyle = isIncreased
            ? AnyShapeStyle(.regularMaterial)
            : AnyShapeStyle(.ultraThinMaterial)

        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(material)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.strongHairline, lineWidth: strokeWidth)
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .shadow(
                color: colorScheme == .dark
                    ? Color.black.opacity(0.28)
                    : Color.black.opacity(0.06),
                radius: 8,
                x: 0,
                y: 2
            )
    }
}

private struct RivetQuietChipModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var horizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var verticalPadding: CGFloat = 5

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let strokeWidth: CGFloat = contrast == .increased ? 1.25 : 0.75

        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.elevatedSurface)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: strokeWidth)
            }
            .clipShape(.capsule(style: .continuous))
    }
}
