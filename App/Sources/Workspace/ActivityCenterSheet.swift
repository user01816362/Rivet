import RivetAgent
import RivetCore
import RivetDesignSystem
import RivetEnvironment
import SwiftUI

/// Native inset-grouped sheet displaying persisted `DurableAgentTask` records, authorization scope,
/// step receipts, Stop Generation vs. Stop Job controls, Retry Failed Step, and Checkpoint Branching.
struct ActivityCenterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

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
            List {
                executionControlsSection(palette: palette)

                if let pending = activity.pendingApproval {
                    pendingApprovalSection(pending, palette: palette)
                }

                if activity.tasks.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("No Durable Tasks Yet", systemImage: "checklist")
                        } description: {
                            Text("Every investigation persists its scope, inputs, tool versions, and receipts in Sessions/tasks/ before running.")
                        } actions: {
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
                                Label("Run Atlas Investigation", systemImage: "play.fill")
                            }
                            .buttonStyle(.glassProminent)
                            .tint(palette.accent)
                        }
                    }
                } else {
                    ForEach(activity.tasks) { task in
                        durableTaskSection(task, palette: palette)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task {
                            await appState.activityViewModel.refreshTasks()
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Activity Tasks")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
            .refreshable {
                await appState.activityViewModel.refreshTasks()
            }
            .task {
                await appState.activityViewModel.refreshTasks()
            }
        }
        .tint(palette.accent)
    }

    // MARK: - Execution Controls & Pending Approval

    @ViewBuilder
    private func executionControlsSection(palette: RivetPalette) -> some View {
        let chat = appState.chatViewModel
        let activity = appState.activityViewModel
        let hasActiveWork = chat.isGenerating || chat.isJobRunning || activity.activeRunningCount > 0

        Section {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    stopButtons(hasActiveWork: hasActiveWork)
                }
                VStack(alignment: .leading, spacing: 8) {
                    stopButtons(hasActiveWork: hasActiveWork)
                }
            }
            .padding(.vertical, 2)

            if let notice = activity.lastStopNotice, !notice.isEmpty {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            if let branchStatusNote {
                Text(branchStatusNote)
                    .font(.caption)
                    .foregroundStyle(palette.statusVerified)
            }
        } header: {
            Text("Execution Controls")
        } footer: {
            Text("Stop Generation halts streamed reply text while deterministic steps continue. Stop Job cancels active steps and preserves verified receipts.")
        }
    }

    @ViewBuilder
    private func stopButtons(hasActiveWork: Bool) -> some View {
        Button {
            Task {
                await appState.chatViewModel.stopGeneration(activity: appState.activityViewModel)
            }
        } label: {
            Label("Stop Generation", systemImage: "stop.circle")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(!appState.chatViewModel.isGenerating && !hasActiveWork)

        Button(role: .destructive) {
            Task {
                await appState.chatViewModel.stopJob(activity: appState.activityViewModel)
            }
        } label: {
            Label("Stop Job", systemImage: "xmark.octagon")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(!hasActiveWork)
    }

    @ViewBuilder
    private func pendingApprovalSection(_ prompt: PendingApprovalPrompt, palette: RivetPalette) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(prompt.toolName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .rivetTechnicalLTR()
                } icon: {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(palette.statusWaiting)
                }

                Text(prompt.reason)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)

                HStack(spacing: 10) {
                    Button("Approve") {
                        appState.activityViewModel.approvePendingAction()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .controlSize(.small)

                    Button("Deny & Stop", role: .destructive) {
                        appState.activityViewModel.denyPendingAction()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Approval Required")
        }
    }

    // MARK: - Durable Task Section

    @ViewBuilder
    private func durableTaskSection(_ task: DurableAgentTask, palette: RivetPalette) -> some View {
        let stepRows = appState.activityViewModel.stepRows(for: task)
        let pairs = zip(task.steps, stepRows).map { StepReceiptPair(receipt: $0.0, row: $0.1) }
        let scope = task.authorizationScope
        let byteStyle = ByteCountFormatStyle(style: .file).locale(locale)

        Section {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Spacer(minLength: 4)
                    Text(task.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryText)
                }

                HStack(spacing: 6) {
                    Text(task.mode.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.secondaryText)
                    Text(verbatim: "·")
                        .foregroundStyle(palette.tertiaryText)
                        .accessibilityHidden(true)
                    Text(task.status.rawValue.capitalized)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(statusColor(for: task.status, palette: palette))
                    if let branchedStep = task.branchedFromStepIndex {
                        Text("· Branch @ step \(branchedStep)")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
            }

            LabeledContent("Authorized Scope") {
                Text(verbatim: scope.allowedRelativeRoots.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .rivetTechnicalLTR()
            }

            LabeledContent("Policy & Budgets") {
                Text("\(scope.allowNetwork ? "Network" : "Offline") · \(Int64(clamping: scope.maxDiskBytes).formatted(byteStyle))")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            }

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
                            retryFailedStep()
                        } : nil
                    )
                    stepReceiptMetadata(pair.receipt, palette: palette)
                }
            }

            if task.status.isResumable || task.checkpointID != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        taskFooterActions(for: task)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        taskFooterActions(for: task)
                    }
                }
                .padding(.vertical, 2)
            }
        }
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
                retryFailedStep()
            } label: {
                Label("Retry Failed Step", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }

        if task.checkpointID != nil {
            Button {
                branchFromCheckpoint(task: task)
            } label: {
                Label("Branch from Checkpoint", systemImage: "arrow.triangle.branch")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }

    // MARK: - Actions

    private func retryFailedStep() {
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
                branchStatusNote = "Created branched task '\(branched.title)'."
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
