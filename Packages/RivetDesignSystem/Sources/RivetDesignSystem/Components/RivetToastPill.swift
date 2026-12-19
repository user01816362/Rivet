import Foundation
import SwiftUI

/// Transient status notification displayed in Rivet's floating Liquid Glass toast pill.
public struct RivetToastMessage: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let isError: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        systemImage: String = "checkmark.circle.fill",
        isError: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isError = isError
    }
}

/// Edge alignment for presenting `RivetToastOverlay`.
public enum RivetToastEdge: Hashable, Sendable {
    case top
    case bottom
}

/// Floating iOS 27 Liquid Glass toast pill with sensory feedback, Reduce Motion crossfade,
/// and optional tap-to-dismiss support.
public struct RivetToastOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .subheadline) private var horizontalPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .subheadline) private var verticalPadding: CGFloat = 10
    @ScaledMetric(relativeTo: .subheadline) private var iconSpacing: CGFloat = 8

    private let message: RivetToastMessage?
    private let edge: RivetToastEdge
    private let onDismiss: (() -> Void)?

    public init(
        message: RivetToastMessage?,
        edge: RivetToastEdge = .top,
        onDismiss: (() -> Void)? = nil
    ) {
        self.message = message
        self.edge = edge
        self.onDismiss = onDismiss
    }

    private var successTrigger: String? {
        guard let message, !message.isError else { return nil }
        return message.id
    }

    private var errorTrigger: String? {
        guard let message, message.isError else { return nil }
        return message.id
    }

    private var pillTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let moveEdge: Edge = edge == .top ? .top : .bottom
        return .move(edge: moveEdge).combined(with: .opacity)
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        VStack(spacing: 0) {
            if edge == .bottom {
                Spacer(minLength: 0)
            }

            if let message {
                toastPill(message, palette: palette)
                    .transition(pillTransition)
                    .padding(.horizontal, 16)
                    .padding(edge == .top ? .top : .bottom, 10)
            }

            if edge == .top {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(
            reduceMotion ? .easeOut(duration: 0.16) : .snappy(duration: 0.28, extraBounce: 0.06),
            value: message
        )
        .sensoryFeedback(.success, trigger: successTrigger) { _, newValue in
            newValue != nil
        }
        .sensoryFeedback(.error, trigger: errorTrigger) { _, newValue in
            newValue != nil
        }
        .allowsHitTesting(message != nil && onDismiss != nil)
    }

    @ViewBuilder
    private func toastPill(_ message: RivetToastMessage, palette: RivetPalette) -> some View {
        let iconTint = message.isError ? palette.statusError : palette.statusVerified
        let glassTint: Color? = message.isError ? palette.statusError.opacity(0.18) : nil

        let labelContent = HStack(spacing: iconSpacing) {
            Image(systemName: message.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(iconTint)
                .accessibilityHidden(true)

            Text(message.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .rivetGlassCapsule(interactive: onDismiss != nil, tint: glassTint)
        .accessibilityElement(children: .combine)

        if let onDismiss {
            Button(action: onDismiss) {
                labelContent
            }
            .buttonStyle(.rivetTactile)
            .accessibilityHint(
                Text(
                    "Dismiss notification",
                    bundle: #bundle,
                    comment: "VoiceOver hint indicating tapping the floating toast pill dismisses it."
                )
            )
        } else {
            labelContent
        }
    }
}

public extension View {
    /// Overlays a floating iOS 27 Liquid Glass toast pill at the specified vertical edge.
    func rivetToastOverlay(
        _ message: RivetToastMessage?,
        edge: RivetToastEdge = .top,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        overlay {
            RivetToastOverlay(message: message, edge: edge, onDismiss: onDismiss)
        }
    }
}
