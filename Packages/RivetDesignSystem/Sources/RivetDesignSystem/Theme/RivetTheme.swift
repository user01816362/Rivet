import Foundation
import RivetChat
import SwiftUI
import UIKit

/// User-selectable appearance mode supporting live System, Light, and Dark recomputation
/// without restarting chat, analysis, or build sessions.
public enum RivetAppearanceMode: String, CaseIterable, Codable, Hashable, Sendable {
    case system
    case light
    case dark

    /// Resolved SwiftUI color scheme override (`nil` follows the system setting).
    public var colorScheme: ColorScheme? {
        switch self {
        case .system:
            return nil
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    public var localizedTitle: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "System",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Appearance mode that follows the device system setting."
            )
        case .light:
            return LocalizedStringResource(
                "Light",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Light appearance mode."
            )
        case .dark:
            return LocalizedStringResource(
                "Dark",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Dark appearance mode."
            )
        }
    }

    public var systemImage: String {
        switch self {
        case .system:
            return "circle.lefthalf.filled"
        case .light:
            return "sun.max"
        case .dark:
            return "moon"
        }
    }
}

public extension ColorScheme {
    /// Maps SwiftUI's `ColorScheme` to `RivetChat`'s `CodeAppearance` cache key.
    var rivetCodeAppearance: CodeAppearance {
        self == .dark ? .dark : .light
    }
}

/// Consistent baseline layout metrics (outer corner radii equal inner radius + padding).
public enum RivetMetrics {
    public static let cardCornerRadius: CGFloat = 14
    public static let innerCornerRadius: CGFloat = 10
    public static let barCornerRadius: CGFloat = 18
    public static let cardPadding: CGFloat = 12
    public static let compactPadding: CGFloat = 8
}

/// Restrained neutral Graphite palette adapting dynamically to Light, Dark, and Increased Contrast.
public struct RivetPalette: Hashable, Sendable {
    public let colorScheme: ColorScheme
    public let contrast: ColorSchemeContrast

    public let canvas: Color
    public let surface: Color
    public let elevatedSurface: Color
    public let codeSurface: Color
    public let hairline: Color
    public let strongHairline: Color

    public let primaryText: Color
    public let secondaryText: Color
    public let tertiaryText: Color

    public let quietUserBubble: Color
    public let assistantSurface: Color
    public let graphiteAccent: Color
    public let inlineCodeBackground: Color

    public let diffAddBackground: Color
    public let diffAddForeground: Color
    public let diffRemoveBackground: Color
    public let diffRemoveForeground: Color
    public let diffHeaderForeground: Color

    public let statusVerified: Color
    public let statusRunning: Color
    public let statusWaiting: Color
    public let statusWarning: Color
    public let statusError: Color
    public let statusInterrupted: Color
    public let statusQueued: Color
    public let statusCancelled: Color

    public static func resolved(
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> RivetPalette {
        RivetPalette(colorScheme: colorScheme, contrast: contrast)
    }

    public init(colorScheme: ColorScheme, contrast: ColorSchemeContrast = .standard) {
        self.colorScheme = colorScheme
        self.contrast = contrast

        let isDark = colorScheme == .dark
        let isIncreased = contrast == .increased

        self.canvas = isDark
            ? Color(uiColor: .systemBackground)
            : Color(uiColor: .systemGroupedBackground)
        self.surface = Color(uiColor: .secondarySystemGroupedBackground)
        self.elevatedSurface = Color(uiColor: .tertiarySystemGroupedBackground)

        self.codeSurface = isDark
            ? (isIncreased
                ? Color(red: 0.115, green: 0.120, blue: 0.132)
                : Color(red: 0.088, green: 0.092, blue: 0.102))
            : (isIncreased
                ? Color(red: 0.925, green: 0.929, blue: 0.938)
                : Color(red: 0.955, green: 0.958, blue: 0.964))

        self.hairline = isDark
            ? Color.white.opacity(isIncreased ? 0.34 : 0.12)
            : Color.black.opacity(isIncreased ? 0.28 : 0.09)
        self.strongHairline = isDark
            ? Color.white.opacity(isIncreased ? 0.52 : 0.22)
            : Color.black.opacity(isIncreased ? 0.45 : 0.16)

        self.primaryText = Color(uiColor: .label)
        self.secondaryText = isIncreased
            ? Color(uiColor: .label).opacity(0.84)
            : Color(uiColor: .secondaryLabel)
        self.tertiaryText = isIncreased
            ? Color(uiColor: .secondaryLabel)
            : Color(uiColor: .tertiaryLabel)

        self.quietUserBubble = isDark
            ? (isIncreased
                ? Color(red: 0.195, green: 0.203, blue: 0.220)
                : Color(red: 0.142, green: 0.148, blue: 0.162))
            : (isIncreased
                ? Color(red: 0.865, green: 0.873, blue: 0.888)
                : Color(red: 0.916, green: 0.921, blue: 0.931))
        self.assistantSurface = Color(uiColor: .secondarySystemGroupedBackground)

        self.graphiteAccent = isDark
            ? (isIncreased
                ? Color(red: 0.94, green: 0.95, blue: 0.97)
                : Color(red: 0.81, green: 0.83, blue: 0.87))
            : (isIncreased
                ? Color(red: 0.10, green: 0.11, blue: 0.14)
                : Color(red: 0.22, green: 0.24, blue: 0.28))

        self.inlineCodeBackground = isDark
            ? Color.white.opacity(isIncreased ? 0.17 : 0.10)
            : Color.black.opacity(isIncreased ? 0.11 : 0.06)

        self.diffAddBackground = isDark
            ? Color(red: 0.14, green: 0.36, blue: 0.22).opacity(isIncreased ? 0.46 : 0.28)
            : Color(red: 0.15, green: 0.56, blue: 0.28).opacity(isIncreased ? 0.22 : 0.13)
        self.diffAddForeground = isDark
            ? (isIncreased
                ? Color(red: 0.58, green: 0.95, blue: 0.69)
                : Color(red: 0.46, green: 0.86, blue: 0.59))
            : (isIncreased
                ? Color(red: 0.05, green: 0.34, blue: 0.14)
                : Color(red: 0.09, green: 0.46, blue: 0.21))

        self.diffRemoveBackground = isDark
            ? Color(red: 0.45, green: 0.15, blue: 0.17).opacity(isIncreased ? 0.48 : 0.30)
            : Color(red: 0.72, green: 0.16, blue: 0.18).opacity(isIncreased ? 0.21 : 0.12)
        self.diffRemoveForeground = isDark
            ? (isIncreased
                ? Color(red: 1.00, green: 0.64, blue: 0.64)
                : Color(red: 0.95, green: 0.52, blue: 0.52))
            : (isIncreased
                ? Color(red: 0.52, green: 0.06, blue: 0.08)
                : Color(red: 0.66, green: 0.13, blue: 0.15))

        self.diffHeaderForeground = isDark
            ? Color(red: 0.68, green: 0.73, blue: 0.80)
            : Color(red: 0.30, green: 0.35, blue: 0.42)

        self.statusVerified = self.diffAddForeground
        self.statusRunning = self.graphiteAccent
        self.statusWaiting = isDark
            ? (isIncreased
                ? Color(red: 0.98, green: 0.80, blue: 0.42)
                : Color(red: 0.92, green: 0.72, blue: 0.34))
            : (isIncreased
                ? Color(red: 0.48, green: 0.30, blue: 0.02)
                : Color(red: 0.62, green: 0.40, blue: 0.05))
        self.statusWarning = self.statusWaiting
        self.statusError = self.diffRemoveForeground
        self.statusInterrupted = isDark
            ? (isIncreased
                ? Color(red: 0.97, green: 0.72, blue: 0.46)
                : Color(red: 0.90, green: 0.64, blue: 0.39))
            : (isIncreased
                ? Color(red: 0.52, green: 0.24, blue: 0.04)
                : Color(red: 0.66, green: 0.34, blue: 0.08))
        self.statusQueued = self.secondaryText
        self.statusCancelled = self.tertiaryText
    }

    /// Adaptive syntax token color for `SyntaxTokenKind` across Light, Dark, and Increased Contrast.
    public func syntaxColor(for kind: SyntaxTokenKind) -> Color {
        let isDark = colorScheme == .dark
        let isIncreased = contrast == .increased

        switch kind {
        case .plain:
            return primaryText
        case .keyword:
            if isDark {
                return isIncreased
                    ? Color(red: 0.96, green: 0.64, blue: 0.84)
                    : Color(red: 0.89, green: 0.55, blue: 0.77)
            }
            return isIncreased
                ? Color(red: 0.45, green: 0.07, blue: 0.33)
                : Color(red: 0.58, green: 0.14, blue: 0.43)
        case .typeName:
            if isDark {
                return isIncreased
                    ? Color(red: 0.66, green: 0.88, blue: 0.91)
                    : Color(red: 0.54, green: 0.79, blue: 0.83)
            }
            return isIncreased
                ? Color(red: 0.08, green: 0.30, blue: 0.36)
                : Color(red: 0.15, green: 0.40, blue: 0.46)
        case .string:
            if isDark {
                return isIncreased
                    ? Color(red: 0.99, green: 0.64, blue: 0.58)
                    : Color(red: 0.93, green: 0.54, blue: 0.48)
            }
            return isIncreased
                ? Color(red: 0.54, green: 0.10, blue: 0.08)
                : Color(red: 0.68, green: 0.17, blue: 0.14)
        case .comment:
            if isDark {
                return isIncreased
                    ? Color(red: 0.74, green: 0.77, blue: 0.82)
                    : Color(red: 0.56, green: 0.60, blue: 0.65)
            }
            return isIncreased
                ? Color(red: 0.27, green: 0.30, blue: 0.34)
                : Color(red: 0.41, green: 0.44, blue: 0.49)
        case .number:
            if isDark {
                return isIncreased
                    ? Color(red: 0.95, green: 0.84, blue: 0.56)
                    : Color(red: 0.87, green: 0.75, blue: 0.47)
            }
            return isIncreased
                ? Color(red: 0.35, green: 0.24, blue: 0.04)
                : Color(red: 0.47, green: 0.33, blue: 0.08)
        case .attribute:
            if isDark {
                return isIncreased
                    ? Color(red: 0.83, green: 0.74, blue: 0.97)
                    : Color(red: 0.75, green: 0.65, blue: 0.91)
            }
            return isIncreased
                ? Color(red: 0.32, green: 0.17, blue: 0.46)
                : Color(red: 0.42, green: 0.26, blue: 0.56)
        case .directive:
            if isDark {
                return isIncreased
                    ? Color(red: 0.96, green: 0.72, blue: 0.52)
                    : Color(red: 0.89, green: 0.63, blue: 0.43)
            }
            return isIncreased
                ? Color(red: 0.43, green: 0.19, blue: 0.05)
                : Color(red: 0.55, green: 0.27, blue: 0.10)
        case .diffAdded:
            return diffAddForeground
        case .diffRemoved:
            return diffRemoveForeground
        case .diffHeader:
            return diffHeaderForeground
        }
    }
}
