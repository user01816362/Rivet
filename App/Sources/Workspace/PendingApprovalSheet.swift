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
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "hand.raised.fill")
                            .font(.title2)
                            .foregroundStyle(palette.statusWaiting)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Host Policy Approval Required")
                                .font(.headline)
                                .foregroundStyle(palette.primaryText)
                            Text("Review the requested scope before proceeding.")
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                    .padding(.vertical, 2)

                    LabeledContent("Agent Mode", value: prompt.mode.displayName)
                }

                Section {
                    LabeledContent("Requested Tool") {
                        Text(verbatim: prompt.toolName)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Proposed Action")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Text(verbatim: prompt.expandedAction)
                            .font(.footnote)
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Why Approval Is Needed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Text(prompt.reason)
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                } header: {
                    Text("Action Details")
                } footer: {
                    Text("Permissions are enforced deterministically by Rivet outside any AI model. Denying leaves your workspace untouched.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Approve Action")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(true)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        activity.denyPendingAction()
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        approvalButtons(palette: palette)
                    }
                    VStack(spacing: 10) {
                        approvalButtons(palette: palette)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .presentationDetents([.medium, .large])
        .tint(palette.accent)
    }

    @ViewBuilder
    private func approvalButtons(palette: RivetPalette) -> some View {
        Button(role: .destructive) {
            activity.denyPendingAction()
        } label: {
            Label("Deny & Stop", systemImage: "xmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.large)

        Button {
            activity.approvePendingAction()
        } label: {
            Label("Approve Action", systemImage: "checkmark")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(palette.accent)
        .controlSize(.large)
    }
}
