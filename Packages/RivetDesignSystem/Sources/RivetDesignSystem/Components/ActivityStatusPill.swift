import Foundation
import SwiftUI

/// Lifecycle states distinguished across Rivet's durable agent tasks and activity controls.
public enum RivetTaskStepState: String, CaseIterable, Codable, Hashable, Sendable {
    case queued
    case running
    case waiting
    case interrupted
    case failed
    case cancelled
    case verified

    public var isActive: Bool {
        switch self {
        case .queued, .running, .waiting:
            return true
        case .interrupted, .failed, .cancelled, .verified:
            return false
        }
    }

    public var systemImage: String {
        switch self {
        case .queued:
            return "clock"
        case .running:
            return "arrow.trianglehead.2.clockwise"
        case .waiting:
            return "pause.circle"
        case .interrupted:
            return "exclamationmark.triangle"
        case .failed:
            return "xmark.circle"
        case .cancelled:
            return "slash.circle"
        case .verified:
            return "checkmark.circle.fill"
        }
    }

    public var localizedLabel: LocalizedStringResource {
        switch self {
        case .queued:
            return LocalizedStringResource(
                "Queued",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when queued to start."
            )
        case .running:
            return LocalizedStringResource(
                "Running",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when actively executing."
            )
        case .waiting:
            return LocalizedStringResource(
                "Waiting",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when paused awaiting user approval or input."
            )
        case .interrupted:
            return LocalizedStringResource(
                "Interrupted",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when execution stopped unexpectedly and can be resumed."
            )
        case .failed:
            return LocalizedStringResource(
                "Failed",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when execution ended with an error."
            )
        case .cancelled:
            return LocalizedStringResource(
                "Cancelled",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when cancelled by the user."
            )
        case .verified:
            return LocalizedStringResource(
                "Verified",
                bundle: .atURL(#bundle.bundleURL),
                comment: "Task step status when output passed verification."
            )
        }
    }

    public func tintColor(in palette: RivetPalette) -> Color {
        switch self {
        case .queued:
            return palette.statusQueued
        case .running:
            return palette.statusRunning
        case .waiting:
            return palette.statusWaiting
        case .interrupted:
            return palette.statusInterrupted
        case .failed:
            return palette.statusError
        case .cancelled:
            return palette.statusCancelled
        case .verified:
            return palette.statusVerified
        }
    }
}

/// Visible toolbar activity indicator (`Activity 1`) with live progress, semantic status cues,
/// Reduce Motion support, and Large Content Viewer HUD for Accessibility text sizes.
public struct ActivityStatusPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .footnote) private var spacing: CGFloat = 6
    @ScaledMetric(relativeTo: .footnote) private var dotSize: CGFloat = 8

    private let activeCount: Int
    private let status: RivetTaskStepState
    private let action: () -> Void

    public init(
        activeCount: Int,
        status: RivetTaskStepState,
        action: @escaping () -> Void
    ) {
        self.activeCount = max(0, activeCount)
        self.status = status
        self.action = action
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let tint = status.tintColor(in: palette)

        Button(action: action) {
            HStack(spacing: spacing) {
                indicatorView(tint: tint)
                titleLabel(palette: palette)
            }
            .rivetQuietChip()
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer {
            Label {
                titleLabel(palette: palette)
            } icon: {
                Image(systemName: status.systemImage)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func indicatorView(tint: Color) -> some View {
        if status == .running {
            if reduceMotion {
                Circle()
                    .fill(tint)
                    .frame(width: dotSize, height: dotSize)
                    .accessibilityHidden(true)
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint)
                    .accessibilityHidden(true)
            }
        } else {
            Image(systemName: status.systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func titleLabel(palette: RivetPalette) -> some View {
        if activeCount > 0 {
            Text(
                "Activity \(activeCount)",
                bundle: #bundle,
                comment: "Toolbar activity pill title when one or more jobs are active — placeholder is active job count."
            )
            .font(.footnote.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(palette.primaryText)
        } else {
            Text("Activity", bundle: #bundle, comment: "Toolbar activity pill title when no jobs are running.")
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.secondaryText)
        }
    }

    private var accessibilityLabelText: Text {
        let stateText = Text(status.localizedLabel)
        if activeCount > 0 {
            return Text(
                "Activity \(activeCount), \(stateText)",
                bundle: #bundle,
                comment: "VoiceOver label for the activity toolbar pill — first placeholder is active count, second is current status."
            )
        }
        return Text(
            "Activity, \(stateText)",
            bundle: #bundle,
            comment: "VoiceOver label for the idle activity toolbar pill — placeholder is current status."
        )
    }
}
