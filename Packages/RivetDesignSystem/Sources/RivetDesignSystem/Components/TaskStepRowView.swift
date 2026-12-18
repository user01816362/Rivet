import Foundation
import SwiftUI

/// Immutable view model for an individual persisted step in Rivet's visible agent task list.
public struct TaskStepRowModel: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let explanation: String?
    public let state: RivetTaskStepState
    public let elapsedSeconds: TimeInterval?
    public let canStop: Bool
    public let canRetry: Bool

    public init(
        id: String,
        title: String,
        explanation: String? = nil,
        state: RivetTaskStepState,
        elapsedSeconds: TimeInterval? = nil,
        canStop: Bool = false,
        canRetry: Bool = false
    ) {
        self.id = id
        self.title = title
        self.explanation = explanation
        self.state = state
        self.elapsedSeconds = elapsedSeconds
        self.canStop = canStop
        self.canRetry = canRetry
    }
}

/// Renders a single agent task step with semantic state icon, title, concise user-facing explanation,
/// elapsed duration, and adaptive Stop / Retry controls.
public struct TaskStepRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ScaledMetric(relativeTo: .body) private var spacing: CGFloat = 10
    @ScaledMetric(relativeTo: .footnote) private var controlSpacing: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var iconSlotWidth: CGFloat = 20

    private let step: TaskStepRowModel
    private let onStop: (() -> Void)?
    private let onRetry: (() -> Void)?

    public init(
        step: TaskStepRowModel,
        onStop: (() -> Void)? = nil,
        onRetry: (() -> Void)? = nil
    ) {
        self.step = step
        self.onStop = onStop
        self.onRetry = onRetry
    }

    private var hasActions: Bool {
        (step.canStop && onStop != nil) || (step.canRetry && onRetry != nil)
    }

    public var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: spacing) {
                stateIcon(palette: palette)
                stepDetails(palette: palette)
                Spacer(minLength: controlSpacing)
                if hasActions {
                    actionButtons(palette: palette)
                }
            }

            VStack(alignment: .leading, spacing: controlSpacing) {
                HStack(alignment: .top, spacing: spacing) {
                    stateIcon(palette: palette)
                    stepDetails(palette: palette)
                }
                if hasActions {
                    HStack(spacing: controlSpacing) {
                        actionButtons(palette: palette)
                    }
                    .padding(.leading, iconSlotWidth + spacing)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func stateIcon(palette: RivetPalette) -> some View {
        let tint = step.state.tintColor(in: palette)

        ZStack {
            if step.state == .running && !reduceMotion {
                ProgressView()
                    .controlSize(.small)
                    .tint(tint)
            } else {
                Image(systemName: step.state.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: iconSlotWidth, alignment: .center)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func stepDetails(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: controlSpacing) {
                    Text(step.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    statusMetadata(palette: palette)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(step.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)
                    statusMetadata(palette: palette)
                }
            }

            if let explanation = step.explanation, !explanation.isEmpty {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func statusMetadata(palette: RivetPalette) -> some View {
        let tint = step.state.tintColor(in: palette)
        HStack(spacing: 6) {
            Text(step.state.localizedLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)

            if let seconds = step.elapsedSeconds, seconds.isFinite, seconds >= 0 {
                elapsedDurationText(seconds)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(palette.tertiaryText)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(palette: RivetPalette) -> some View {
        if step.canStop, let onStop {
            Button(role: .destructive, action: onStop) {
                Text("Stop", bundle: #bundle, comment: "Action button to stop a running or queued agent task step.")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if step.canRetry, let onRetry {
            Button(action: onRetry) {
                Text("Retry", bundle: #bundle, comment: "Action button to retry a failed or interrupted agent task step.")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func elapsedDurationText(_ seconds: TimeInterval) -> some View {
        let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
        if safeSeconds < 1.0 {
            let millis = Int((safeSeconds * 1000.0).rounded())
            Text(
                Duration.milliseconds(millis),
                format: .units(allowed: [.milliseconds], width: .abbreviated)
            )
        } else {
            let wholeSeconds = Int(min(safeSeconds.rounded(), Double(Int.max / 2)))
            Text(
                Duration.seconds(wholeSeconds),
                format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)
            )
        }
    }
}
