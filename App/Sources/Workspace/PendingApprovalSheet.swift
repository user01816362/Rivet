import RivetAgent
import RivetDesignSystem
import SwiftUI

/// Interactive host-owned approval sheet presented when a tool attempts to expand scope,
/// access network/external uploads, or execute a sensitive/irreversible operation.
struct PendingApprovalSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let prompt: PendingApprovalPrompt
    let activity: ActivityViewModel

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.raised.fill")
                            .font(.title3)
                            .foregroundStyle(palette.statusWaiting)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Host Policy Approval Required")
                                .font(.headline)
                                .foregroundStyle(palette.primaryText)
                            Text("Mode: \(prompt.mode.displayName)")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Requested Tool")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Text(verbatim: prompt.toolName)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()

                        Text("Proposed Action")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.top, 4)
                        Text(verbatim: prompt.expandedAction)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()

                        Text("Why Approval Is Needed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.top, 4)
                        Text(prompt.reason)
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)

                    Text("Permissions are enforced deterministically by Rivet outside any AI model. Denying leaves your workspace untouched.")
                        .font(.caption)
                        .foregroundStyle(palette.tertiaryText)

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            approvalButtons(palette: palette)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            approvalButtons(palette: palette)
                        }
                    }
                }
                .padding(16)
            }
            .background { palette.canvas }
            .navigationTitle("Approve Action")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(true)
        }
        .presentationDetents([.medium, .large])
        .tint(palette.graphiteAccent)
    }

    @ViewBuilder
    private func approvalButtons(palette: RivetPalette) -> some View {
        Button(role: .destructive) {
            activity.denyPendingAction()
        } label: {
            Label("Deny", systemImage: "xmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)

        Button {
            activity.approvePendingAction()
        } label: {
            Label("Approve Action", systemImage: "checkmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.graphiteAccent)
    }
}
