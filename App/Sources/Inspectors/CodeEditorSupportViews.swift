import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Checkpoints & byte-identical restore card + strictly local Git panel for `CodeEditorInspectorView`.
struct CodeEditorCheckpointsCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inspector: InspectorViewModel
    let onRequestRestore: (CheckpointRecord) -> Void

    @State private var checkpointLabel: String = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "Checkpoints & Restore",
            subtitle: "\(inspector.checkpoints.count) snapshot(s) · APFS clone-first with SHA-256 verification"
        ) {
            HStack(spacing: 8) {
                TextField("Checkpoint label (optional)", text: $checkpointLabel)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                            .fill(palette.elevatedSurface)
                    }

                Button("Create") {
                    let trimmed = checkpointLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = trimmed.isEmpty ? "Manual Checkpoint" : trimmed
                    checkpointLabel = ""
                    Task { await inspector.createCheckpoint(label: label) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let receipt = inspector.lastRestoreReceipt {
                restoreReceiptBanner(receipt, palette: palette)
            }

            if inspector.checkpoints.isEmpty {
                Text("No checkpoints recorded yet. Saving creates an automatic checkpoint before writing.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(inspector.checkpoints.prefix(12)) { cp in
                    checkpointRow(cp, palette: palette)
                    if cp.id != inspector.checkpoints.prefix(12).last?.id {
                        Divider().overlay { palette.hairline }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func restoreReceiptBanner(_ receipt: RestoreVerificationReceipt, palette: RivetPalette) -> some View {
        let tint = receipt.isByteIdentical ? palette.statusVerified : palette.statusError
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: receipt.isByteIdentical ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(receipt.isByteIdentical ? "Byte-Identical Restore Verified" : "Restore Verification Mismatch")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
            }
            InspectorKeyValueRow(
                label: "Expected Tree SHA-256",
                value: InspectorFormatting.shortDigest(receipt.expectedTreeSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )
            InspectorKeyValueRow(
                label: "Restored Tree SHA-256",
                value: InspectorFormatting.shortDigest(receipt.restoredTreeSHA256, prefixLength: 16),
                isTechnicalLTR: true
            )
            if let safetyID = receipt.safetyBackupCheckpointID {
                InspectorKeyValueRow(
                    label: "Before-Restore Backup",
                    value: InspectorFormatting.shortDigest(safetyID, prefixLength: 8),
                    isTechnicalLTR: true
                )
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.16 : 0.10))
        }
    }

    @ViewBuilder
    private func checkpointRow(_ cp: CheckpointRecord, palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 8) {
                checkpointInfo(cp, palette: palette)
                Spacer(minLength: 6)
                Button("Restore") { onRequestRestore(cp) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 6) {
                checkpointInfo(cp, palette: palette)
                Button("Restore") { onRequestRestore(cp) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func checkpointInfo(_ cp: CheckpointRecord, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(cp.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryText)
                InspectorBadgePill(
                    text: cp.cloneOutcome == .clonedAPFS ? "APFS Clone" : "Copy Fallback",
                    tint: cp.cloneOutcome == .clonedAPFS ? palette.statusVerified : palette.secondaryText
                )
            }
            Text(
                verbatim: "SHA-256 \(InspectorFormatting.shortDigest(cp.treeSHA256)) · \(cp.fileCount) file(s) · \(InspectorFormatting.formatBytes(cp.logicalBytes, locale: locale))"
            )
            .font(.caption2.monospaced())
            .foregroundStyle(palette.secondaryText)
            .rivetTechnicalLTR()
            Text(cp.createdAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption2)
                .foregroundStyle(palette.tertiaryText)
        }
    }
}

/// Strictly local-only Git status, staging, branching, and commit history card.
struct CodeEditorLocalGitCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel

    @State private var commitMessage: String = ""
    @State private var newBranchName: String = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        InspectorSectionCard(
            title: "Local Git",
            subtitle: "Strictly local to Source/.git · never auto-pushes"
        ) {
            InspectorBadgePill(text: "Local Only", tint: palette.graphiteAccent, systemImage: "lock.laptopcomputer")
        } content: {
            if let status = inspector.gitStatus {
                InspectorKeyValueRow(label: "Branch", value: status.currentBranch, isTechnicalLTR: true)
                InspectorKeyValueRow(
                    label: "HEAD Commit",
                    value: status.headCommitID.map { InspectorFormatting.shortDigest($0, prefixLength: 10) } ?? "No commits yet",
                    isTechnicalLTR: true
                )
                InspectorKeyValueRow(
                    label: "Working Tree",
                    value: status.isClean
                        ? "Clean"
                        : "\(status.stagedEntries.count) staged · \(status.unstagedEntries.count) unstaged"
                )

                if !status.unstagedEntries.isEmpty {
                    Text("Unstaged Changes")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    ForEach(status.unstagedEntries.prefix(15)) { entry in
                        HStack(spacing: 8) {
                            Text(verbatim: "[\(entry.kind.rawValue)] \(entry.relativePath)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.primaryText)
                                .rivetTechnicalLTR()
                            Spacer(minLength: 4)
                            Button("Stage") {
                                Task { await inspector.stageFileInLocalGit(relativePath: entry.relativePath) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                if !status.stagedEntries.isEmpty {
                    Text("Staged for Local Commit (\(status.stagedEntries.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.statusVerified)
                    ForEach(status.stagedEntries.prefix(15)) { entry in
                        Text(verbatim: "[\(entry.kind.rawValue)] \(entry.relativePath)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(palette.primaryText)
                            .rivetTechnicalLTR()
                    }
                }

                // Local commit bar
                HStack(spacing: 8) {
                    TextField("Local commit message", text: $commitMessage)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                                .fill(palette.elevatedSurface)
                        }
                    Button("Commit Locally") {
                        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !msg.isEmpty else { return }
                        commitMessage = ""
                        Task { await inspector.commitStagedInLocalGit(message: msg) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.graphiteAccent)
                    .controlSize(.small)
                    .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status.stagedEntries.isEmpty)
                }

                // Branches
                HStack(spacing: 8) {
                    TextField("New local branch", text: $newBranchName)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .rivetTechnicalLTR()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            RoundedRectangle(cornerRadius: RivetMetrics.innerCornerRadius, style: .continuous)
                                .fill(palette.elevatedSurface)
                        }
                    Button("Branch") {
                        let branch = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !branch.isEmpty else { return }
                        newBranchName = ""
                        Task { await inspector.createLocalGitBranch(name: branch) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !inspector.gitBranches.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(inspector.gitBranches) { branch in
                                InspectorBadgePill(
                                    text: branch.isCurrent ? "* \(branch.name)" : branch.name,
                                    tint: branch.isCurrent ? palette.statusVerified : palette.secondaryText
                                )
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }

                if !inspector.gitCommits.isEmpty {
                    Divider().overlay { palette.hairline }
                    Text("Recent Local Commits")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    ForEach(inspector.gitCommits.prefix(8)) { commit in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(InspectorFormatting.shortDigest(commit.id, prefixLength: 8)) · \(commit.message)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(palette.primaryText)
                                .rivetTechnicalLTR()
                            Text("\(commit.branch) · \(commit.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                }
            } else {
                Text("Initialize a strictly local Git repository in Source/ to track staged diffs, branches, and commits without any network push.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)

                Button {
                    Task { await inspector.initOrRefreshLocalGit() }
                } label: {
                    Label("Initialize Local Git Repository", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
