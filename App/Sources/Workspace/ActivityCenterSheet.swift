import RivetAgent
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Displays persisted `DurableAgentTask` records with visible authorization scope, network policy,
/// disk/download budgets, step-by-step receipts, distinct Stop Generation vs. Stop Job controls,
/// Retry Failed Step, and Branch from Checkpoint actions.
struct ActivityCenterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    @ScaledMetric(relativeTo: .body) private var contentPadding: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var cardSpacing: CGFloat = 12

    let appState: RivetAppState

    @State private var branchStatusNote: String?

    private struct StepReceiptPair: Identifiable {
        let receipt: AgentTaskStepReceipt
        let row: TaskStepRowModel
        var id: String { receipt.id }
    }

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)
        let activity = appState.activityViewModel

        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: cardSpacing) {
                    stopControlsCard(palette: palette)

                    if let notice = activity.lastStopNotice, !notice.isEmpty {
                        statusBanner(notice, tint: palette.secondaryText, palette: palette)
                    }

                    if let branchStatusNote {
                        statusBanner(branchStatusNote, tint: palette.statusVerified, palette: palette)
                    }

                    if let pending = activity.pendingApproval {
                        pendingApprovalBanner(pending, palette: palette)
                    }

                    if activity.tasks.isEmpty {
                        emptyTasksCard(palette: palette)
                    } else {
                        ForEach(activity.tasks) { task in
                            durableTaskCard(task, palette: palette)
                        }
                    }
                }
                .padding(contentPadding)
            }
            .background { palette.canvas }
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task {
                            await appState.activityViewModel.refreshTasks()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Activity Tasks")
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .task {
                await appState.activityViewModel.refreshTasks()
            }
        }
        .tint(palette.graphiteAccent)
    }

    // MARK: - Stop Generation vs. Stop Job

    @ViewBuilder
    private func stopControlsCard(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel
        let hasActiveWork = chat.isGenerating || chat.isJobRunning || appState.activityViewModel.activeRunningCount > 0

        VStack(alignment: .leading, spacing: 8) {
            Text("Execution Controls")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .accessibilityAddTraits(.isHeader)

            Text("Stop Generation halts streamed reply text while deterministic steps keep running. Stop Job cancels active steps, preserves verified receipts, and releases reservations.")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    stopActionButtons(hasActiveWork: hasActiveWork)
                }
                VStack(alignment: .leading, spacing: 6) {
                    stopActionButtons(hasActiveWork: hasActiveWork)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func stopActionButtons(hasActiveWork: Bool) -> some View {
        Button {
            Task {
                await appState.chatViewModel.stopGeneration(activity: appState.activityViewModel)
            }
        } label: {
            Label("Stop Generation", systemImage: "stop.circle")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!appState.chatViewModel.isGenerating && !hasActiveWork)

        Button(role: .destructive) {
            Task {
                await appState.chatViewModel.stopJob(activity: appState.activityViewModel)
            }
        } label: {
            Label("Stop Job", systemImage: "xmark.octagon")
                .font(.caption.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!hasActiveWork)
    }

    // MARK: - Banners & Empty State

    @ViewBuilder
    private func statusBanner(_ message: String, tint: Color, palette: RivetPalette) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(tint)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rivetSurfaceCard(cornerRadius: RivetMetrics.innerCornerRadius)
    }

    @ViewBuilder
    private func pendingApprovalBanner(_ prompt: PendingApprovalPrompt, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Approval Required: \(prompt.toolName)", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.statusWaiting)

            Text(prompt.reason)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            HStack(spacing: 8) {
                Button("Approve") {
                    appState.activityViewModel.approvePendingAction()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.graphiteAccent)
                .controlSize(.small)

                Button("Deny", role: .destructive) {
                    appState.activityViewModel.denyPendingAction()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func emptyTasksCard(palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No Durable Tasks Yet")
                .font(.headline)
                .foregroundStyle(palette.primaryText)
            Text("Every investigation persists its authorization scope, step inputs, tool versions, environment backend, and receipts in Sessions/tasks/ before execution begins.")
                .font(.footnote)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                dismiss()
                Task {
                    await appState.chatViewModel.runAtlasAcceptanceScenario(
                        workspace: appState.workspaceStore,
                        activity: appState.activityViewModel,
                        inspector: appState.inspectorViewModel
                    )
                }
            } label: {
                Label("Run Atlas Build 48 → 49 Investigation", systemImage: "play")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    // MARK: - Durable Task Card & Receipts

    @ViewBuilder
    private func durableTaskCard(_ task: DurableAgentTask, palette: RivetPalette) -> some View {
        let stepRows = appState.activityViewModel.stepRows(for: task)
        let pairs = zip(task.steps, stepRows).map { StepReceiptPair(receipt: $0.0, row: $0.1) }
        let scope = task.authorizationScope
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    HStack(spacing: 6) {
                        Text(task.mode.displayName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Text(verbatim: "·")
                            .foregroundStyle(palette.tertiaryText)
                            .accessibilityHidden(true)
                        Text(task.status.rawValue.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(statusColor(for: task.status, palette: palette))
                        if let branchedStep = task.branchedFromStepIndex {
                            Text("Branch @ step \(branchedStep)")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                }
                Spacer(minLength: 4)
                Text(task.updatedAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Authorized Scope")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                Text(verbatim: "Roots: \(scope.allowedRelativeRoots.joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
                Text("Network: \(scope.allowNetwork ? "Allowed" : "Offline") · Remote Upload: \(scope.allowRemoteUpload ? "Allowed" : "Blocked") · Disk: \(Int64(clamping: scope.maxDiskBytes).formatted(byteStyle)) · Download: \(Int64(clamping: scope.maxDownloadBytes).formatted(byteStyle))")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: RivetMetrics.compactPadding, style: .continuous)
                    .fill(palette.elevatedSurface)
            }

            Divider()
                .overlay { palette.hairline }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(pairs) { pair in
                    VStack(alignment: .leading, spacing: 4) {
                        TaskStepRowView(
                            step: pair.row,
                            onStop: pair.row.canStop ? {
                                Task {
                                    await appState.chatViewModel.stopJob(activity: appState.activityViewModel)
                                }
                            } : nil,
                            onRetry: pair.row.canRetry ? {
                                retryTask(task)
                            } : nil
                        )
                        stepReceiptMetadata(pair.receipt, palette: palette)
                    }
                }
            }

            if task.status.isResumable || task.checkpointID != nil {
                Divider()
                    .overlay { palette.hairline }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        taskFooterActions(for: task)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        taskFooterActions(for: task)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rivetSurfaceCard(cornerRadius: RivetMetrics.cardCornerRadius)
    }

    @ViewBuilder
    private func stepReceiptMetadata(_ receipt: AgentTaskStepReceipt, palette: RivetPalette) -> some View {
        let inputsText = receipt.inputsSummary
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ", ")

        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(receipt.toolName) \(receipt.toolVersion) · \(receipt.environment.displayName)")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
                .rivetTechnicalLTR()

            if !inputsText.isEmpty {
                Text(verbatim: "Inputs: \(inputsText)")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryText)
                    .lineLimit(2)
                    .rivetTechnicalLTR()
            }
        }
        .padding(.leading, 30)
    }

    @ViewBuilder
    private func taskFooterActions(for task: DurableAgentTask) -> some View {
        if task.status.isResumable {
            Button {
                retryTask(task)
            } label: {
                Label("Retry Failed Step", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }

        if task.checkpointID != nil {
            Button {
                branchFromCheckpoint(task: task)
            } label: {
                Label("Branch from Checkpoint", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Actions

    private func retryTask(_ task: DurableAgentTask) {
        dismiss()
        Task {
            await appState.chatViewModel.retryFailedStep(
                workspace: appState.workspaceStore,
                activity: appState.activityViewModel,
                inspector: appState.inspectorViewModel
            )
        }
    }

    private func branchFromCheckpoint(task: DurableAgentTask) {
        guard let store = appState.activityViewModel.currentTaskStore() else { return }
        let verifiedIndex = task.steps.last(where: { $0.status == .verified })?.stepIndex ?? 0
        Task {
            do {
                let branched = try await store.branchFromCheckpoint(
                    taskID: task.id,
                    atStepIndex: verifiedIndex,
                    newGoal: "Branch from checkpoint (\(task.checkpointID?.prefix(8) ?? "cp")): \(task.goalPrompt)"
                )
                await appState.activityViewModel.refreshTasks()
                branchStatusNote = "Created branched task '\(branched.title)' anchored at checkpoint \(branched.checkpointID?.prefix(8) ?? "")."
            } catch {
                branchStatusNote = "Unable to branch: \(error.localizedDescription)"
            }
        }
    }

    private func statusColor(for status: AgentTaskStatus, palette: RivetPalette) -> Color {
        switch status {
        case .queued: return palette.statusQueued
        case .running: return palette.statusRunning
        case .waiting: return palette.statusWaiting
        case .interrupted: return palette.statusInterrupted
        case .failed: return palette.statusError
        case .cancelled: return palette.statusCancelled
        case .verified: return palette.statusVerified
        }
    }
}
