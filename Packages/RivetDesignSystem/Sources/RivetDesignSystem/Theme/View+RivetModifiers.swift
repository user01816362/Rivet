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

    /// Applies Rivet's clean, borderless elevated surface card (adds a crisp 1pt stroke only
    /// under Increased Contrast for accessibility).
    func rivetSurfaceCard(cornerRadius: CGFloat = RivetMetrics.cardCornerRadius) -> some View {
        modifier(RivetSurfaceCardModifier(cornerRadius: cornerRadius))
    }

    /// Applies an iOS 27 concentric card surface that optically tracks its parent container's
    /// corners while enforcing `minimumRadius` and showing a hairline only in Increased Contrast.
    func rivetConcentricCard(minimumRadius: CGFloat = 14) -> some View {
        modifier(RivetConcentricCardModifier(minimumRadius: minimumRadius))
    }

    /// Applies native iOS 27 Liquid Glass to floating bars, composers, and chrome overlays.
    func rivetRestrainedGlassBar(cornerRadius: CGFloat = RivetMetrics.composerCornerRadius) -> some View {
        modifier(RivetGlassRectModifier(cornerRadius: cornerRadius, interactive: false, tint: nil))
    }

    /// Applies native iOS 27 Liquid Glass in a capsule shape with optional touch interactivity and tint.
    func rivetGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(RivetGlassCapsuleModifier(interactive: interactive, tint: tint))
    }

    /// Applies native iOS 27 Liquid Glass in a circle shape with optional touch interactivity and tint.
    func rivetGlassCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(RivetGlassCircleModifier(interactive: interactive, tint: tint))
    }

    /// Applies native iOS 27 Liquid Glass in a continuous rounded rectangle with optional touch interactivity and tint.
    func rivetGlassRect(
        cornerRadius: CGFloat = 22,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(RivetGlassRectModifier(cornerRadius: cornerRadius, interactive: interactive, tint: tint))
    }

    /// Applies Rivet's quiet neutral chip styling using a flat borderless input well fill.
    func rivetQuietChip() -> some View {
        modifier(RivetQuietChipModifier())
    }

    /// Applies a live-recomputing `RivetAppearanceMode` without restarting sessions.
    func rivetAppearance(_ mode: RivetAppearanceMode) -> some View {
        preferredColorScheme(mode.colorScheme)
    }
}

// MARK: - Tactile Button Style

/// Responsive spring-free tactile press feedback for cards, chips, and interactive rows.
/// Respects `@Environment(\.accessibilityReduceMotion)` by disabling scale animation when enabled.
public struct RivetTactilePressButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        let configuration: Configuration

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
                .opacity(configuration.isPressed ? 0.88 : 1.0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }
}

public extension ButtonStyle where Self == RivetTactilePressButtonStyle {
    /// Tactile press button style with gentle 0.97 scale response under standard motion.
    static var rivetTactile: RivetTactilePressButtonStyle {
        RivetTactilePressButtonStyle()
    }
}

// MARK: - Private Modifier Implementations

private func resolvedGlass(interactive: Bool, tint: Color?) -> Glass {
    var glass = Glass.regular
    if let tint {
        glass = glass.tint(tint)
    }
    if interactive {
        glass = glass.interactive()
    }
    return glass
}

private struct RivetSurfaceCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .background {
                shape.fill(palette.surface)
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(palette.hairline, lineWidth: 1)
                }
            }
            .clipShape(shape)
    }
}

private struct RivetConcentricCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let minimumRadius: CGFloat

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let shape = ConcentricRectangle(
            corners: .concentric(minimum: .fixed(minimumRadius)),
            isUniform: true
        )

        content
            .background {
                shape.fill(palette.surface)
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(palette.hairline, lineWidth: 1)
                }
            }
            .clipShape(shape)
    }
}

private struct RivetGlassCapsuleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        content
            .glassEffect(resolvedGlass(interactive: interactive, tint: tint), in: .capsule)
            .overlay {
                if contrast == .increased {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.strongHairline, lineWidth: 1)
                }
            }
    }
}

private struct RivetGlassCircleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        content
            .glassEffect(resolvedGlass(interactive: interactive, tint: tint), in: .circle)
            .overlay {
                if contrast == .increased {
                    Circle()
                        .strokeBorder(palette.strongHairline, lineWidth: 1)
                }
            }
    }
}

private struct RivetGlassRectModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let cornerRadius: CGFloat
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content
            .glassEffect(resolvedGlass(interactive: interactive, tint: tint), in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(palette.strongHairline, lineWidth: 1)
                }
            }
    }
}

private struct RivetQuietChipModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var horizontalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var verticalPadding: CGFloat = 5

    func body(content: Content) -> some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                Capsule(style: .continuous)
                    .fill(palette.inputWell)
            }
            .overlay {
                if contrast == .increased {
                    Capsule(style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                }
            }
            .clipShape(.capsule(style: .continuous))
    }
}
