import Foundation
import RivetCore
import RivetDesignSystem
import RivetWorkbench
import SwiftUI

/// Native `.insetGrouped` Checkpoints & byte-identical restore sheet body for `CodeEditorInspectorView`.
struct CodeEditorCheckpointsCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    let inspector: InspectorViewModel
    let onRequestRestore: (CheckpointRecord) -> Void

    @State private var checkpointLabel: String = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        List {
            Section {
                HStack(spacing: 8) {
                    TextField("Checkpoint label (optional)", text: $checkpointLabel)
                        .font(.body)

                    Button("Create") {
                        let trimmed = checkpointLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                        let label = trimmed.isEmpty ? "Manual Checkpoint" : trimmed
                        checkpointLabel = ""
                        Task { await inspector.createCheckpoint(label: label) }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(palette.accent)
                    .controlSize(.small)
                }
            } header: {
                Text("New Checkpoint")
            } footer: {
                Text("APFS clone-first snapshots with deterministic SHA-256 tree verification.")
            }

            if let receipt = inspector.lastRestoreReceipt {
                Section("Last Restore Verification") {
                    restoreReceiptView(receipt, palette: palette)
                }
            }

            Section("Saved Checkpoints (\(inspector.checkpoints.count))") {
                if inspector.checkpoints.isEmpty {
                    Text("No checkpoints recorded yet. Saving creates an automatic checkpoint before writing.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                } else {
                    ForEach(inspector.checkpoints.prefix(16)) { cp in
                        checkpointRow(cp, palette: palette)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    @ViewBuilder
    private func restoreReceiptView(_ receipt: RestoreVerificationReceipt, palette: RivetPalette) -> some View {
        let tint = receipt.isByteIdentical ? palette.statusVerified : palette.statusError
        VStack(alignment: .leading, spacing: 6) {
            Label(
                receipt.isByteIdentical ? "Byte-Identical Restore Verified" : "Restore Verification Mismatch",
                systemImage: receipt.isByteIdentical ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)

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
    }

    @ViewBuilder
    private func checkpointRow(_ cp: CheckpointRecord, palette: RivetPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 8) {
                checkpointInfo(cp, palette: palette)
                Spacer(minLength: 6)
                Button("Restore") { onRequestRestore(cp) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 6) {
                checkpointInfo(cp, palette: palette)
                Button("Restore") { onRequestRestore(cp) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func checkpointInfo(_ cp: CheckpointRecord, palette: RivetPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(cp.label)
                    .font(.subheadline.weight(.semibold))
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

/// Strictly local-only Git status, staging, branching, and commit history built on native `List(.insetGrouped)`.
struct CodeEditorLocalGitCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    let inspector: InspectorViewModel

    @State private var commitMessage: String = ""
    @State private var newBranchName: String = ""

    var body: some View {
        let palette = RivetPalette.resolved(colorScheme: colorScheme, contrast: contrast)

        List {
            if let status = inspector.gitStatus {
                Section {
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
                } header: {
                    Text("Repository Status")
                } footer: {
                    Text("Strictly local to Source/.git — Rivet never auto-pushes to remote hosts.")
                }

                if !status.unstagedEntries.isEmpty {
                    Section("Unstaged Changes (\(status.unstagedEntries.count))") {
                        ForEach(status.unstagedEntries.prefix(20)) { entry in
                            HStack(spacing: 8) {
                                Text(verbatim: "[\(entry.kind.rawValue)] \(entry.relativePath)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Spacer(minLength: 4)
                                Button("Stage") {
                                    Task { await inspector.stageFileInLocalGit(relativePath: entry.relativePath) }
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                if !status.stagedEntries.isEmpty {
                    Section("Staged for Local Commit (\(status.stagedEntries.count))") {
                        ForEach(status.stagedEntries.prefix(20)) { entry in
                            Text(verbatim: "[\(entry.kind.rawValue)] \(entry.relativePath)")
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.statusVerified)
                                .rivetTechnicalLTR()
                        }
                    }
                }

                Section("Commit & Branches") {
                    HStack(spacing: 8) {
                        TextField("Local commit message", text: $commitMessage)
                            .font(.body)
                        Button("Commit") {
                            let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !msg.isEmpty else { return }
                            commitMessage = ""
                            Task { await inspector.commitStagedInLocalGit(message: msg) }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                        .controlSize(.small)
                        .disabled(commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || status.stagedEntries.isEmpty)
                    }

                    HStack(spacing: 8) {
                        TextField("New local branch", text: $newBranchName)
                            .font(.body.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .rivetTechnicalLTR()
                        Button("Branch") {
                            let branch = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !branch.isEmpty else { return }
                            newBranchName = ""
                            Task { await inspector.createLocalGitBranch(name: branch) }
                        }
                        .buttonStyle(.glass)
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
                }

                if !inspector.gitCommits.isEmpty {
                    Section("Recent Local Commits") {
                        ForEach(inspector.gitCommits.prefix(10)) { commit in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "\(InspectorFormatting.shortDigest(commit.id, prefixLength: 8)) · \(commit.message)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(palette.primaryText)
                                    .rivetTechnicalLTR()
                                Text("\(commit.branch) · \(commit.timestamp.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(palette.tertiaryText)
                            }
                        }
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("Local Git Not Initialized", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    } description: {
                        Text("Initialize a strictly local Git repository in Source/ to track staged diffs, branches, and commits without any network push.")
                    } actions: {
                        Button("Initialize Local Git") {
                            Task { await inspector.initOrRefreshLocalGit() }
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.accent)
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}
