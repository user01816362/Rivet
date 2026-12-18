import Foundation
import RivetAgent
import RivetAnalysis
import RivetChat
import RivetCore
import RivetWorkbench

extension LiveRivetAppControlBridge {
    // MARK: - Workbench & Chat Controls

    func configureBuildSpec(_ spec: BuildConfigurationSpec) async throws -> BuildConfigurationSpec {
        guard let appState = await MainActor.run(body: { box.appState }) else {
            throw LiveAppBridgeError.appUnavailable
        }
        await MainActor.run {
            appState.inspectorViewModel.buildSpec = spec
        }
        await appState.inspectorViewModel.runBuildPreflight()
        return spec
    }

    func searchTranscript(
        query: String,
        turnStart: Int?,
        turnEnd: Int?
    ) async throws -> [TranscriptSearchHit] {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return appState.chatViewModel.messages.compactMap { message in
                if let start = turnStart, message.turnIndex < start { return nil }
                if let end = turnEnd, message.turnIndex > end { return nil }
                if !trimmed.isEmpty && !message.text.localizedStandardContains(trimmed) {
                    return nil
                }
                let snippet = message.text.count > 220
                    ? String(message.text.prefix(220)) + "..."
                    : message.text
                return TranscriptSearchHit(
                    messageID: message.id,
                    turnIndex: message.turnIndex,
                    role: message.role.rawValue,
                    snippet: snippet
                )
            }
        }
    }

    func recordJournalFact(_ fact: TaskFactRecord) async throws -> TaskFactRecord {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            appState.chatViewModel.journalFacts.append(fact)
            appState.chatViewModel.recomputeContextBudget()
            appState.chatViewModel.persistSession()
            return fact
        }
    }

    func manageAttachments(
        action: String,
        path: String?,
        excerpt: String?
    ) async throws -> AppActionReceipt {
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            let chat = appState.chatViewModel
            switch normalized {
            case "add", "attach":
                if let path = nonEmpty(path), !chat.attachedPaths.contains(path) {
                    chat.attachedPaths.append(path)
                }
                if let excerpt = nonEmpty(excerpt) {
                    chat.selectedContextExcerpt = excerpt
                }
                chat.persistSession()
                return AppActionReceipt(
                    summary: "Updated chat attachments (\(chat.attachedPaths.count) file(s)).",
                    detail: ["attachedCount": "\(chat.attachedPaths.count)"]
                )

            case "remove", "detach":
                if let path = nonEmpty(path) {
                    chat.attachedPaths.removeAll { $0 == path }
                }
                chat.persistSession()
                return AppActionReceipt(
                    summary: "Removed attachment from composer.",
                    detail: ["attachedCount": "\(chat.attachedPaths.count)"]
                )

            case "clear":
                chat.attachedPaths.removeAll()
                chat.contextChips.removeAll()
                chat.selectedContextExcerpt = nil
                chat.persistSession()
                return AppActionReceipt(summary: "Cleared all chat attachments and context excerpts.")

            case "setexcerpt", "set_excerpt", "excerpt":
                chat.selectedContextExcerpt = nonEmpty(excerpt)
                chat.persistSession()
                return AppActionReceipt(summary: "Updated selected context excerpt.")

            case "clearexcerpt", "clear_excerpt":
                chat.selectedContextExcerpt = nil
                chat.persistSession()
                return AppActionReceipt(summary: "Cleared selected context excerpt.")

            default:
                throw LiveAppBridgeError.invalidArgument(parameter: "action", value: action)
            }
        }
    }

    func exportRedactedTranscript() async throws -> String {
        try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            return appState.chatViewModel.exportRedactedTranscript()
        }
    }

    func branchOrResetChat(action: String, messageID: String?) async throws -> AppActionReceipt {
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await MainActor.run {
            guard let appState = box.appState else { throw LiveAppBridgeError.appUnavailable }
            let chat = appState.chatViewModel
            switch normalized {
            case "reset", "fresh", "clear":
                chat.startFreshConversation()
                return AppActionReceipt(summary: "Started a fresh conversation thread.")

            case "branch":
                guard let targetID = nonEmpty(messageID),
                      let existing = chat.messages.first(where: { $0.id == targetID }) else {
                    throw LiveAppBridgeError.invalidArgument(parameter: "messageID", value: messageID ?? "")
                }
                chat.editAndBranch(from: targetID, newText: existing.text)
                return AppActionReceipt(
                    summary: "Branched conversation from message '\(targetID)'.",
                    detail: ["messageID": targetID]
                )

            default:
                throw LiveAppBridgeError.invalidArgument(parameter: "action", value: action)
            }
        }
    }
}
