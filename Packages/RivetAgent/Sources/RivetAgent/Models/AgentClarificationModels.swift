import Foundation

/// A single structured clarification question presented by the agent when user input is needed
/// to disambiguate a reverse-engineering or development decision mid-turn.
public struct AgentClarificationQuestion: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let prompt: String
    public let options: [String]
    public let allowsMultipleSelection: Bool
    public let allowsFreeText: Bool

    public init(
        id: String,
        prompt: String,
        options: [String] = [],
        allowsMultipleSelection: Bool = false,
        allowsFreeText: Bool = true
    ) {
        self.id = id
        self.prompt = prompt
        self.options = options
        self.allowsMultipleSelection = allowsMultipleSelection
        self.allowsFreeText = allowsFreeText
    }
}

/// Structured clarification request carrying 1–4 questions emitted by `agent.ask_user`.
public struct AgentClarificationRequest: Identifiable, Codable, Hashable, Sendable {
    public static let minimumQuestionCount = 1
    public static let maximumQuestionCount = 4

    public let id: UUID
    public let title: String
    public let questions: [AgentClarificationQuestion]

    public init(
        id: UUID = UUID(),
        title: String,
        questions: [AgentClarificationQuestion]
    ) {
        self.id = id
        self.title = title
        self.questions = questions
    }

    /// Parses and validates a clarification request from a JSON array string of 1–4 questions.
    public static func parse(
        title: String?,
        questionsJSON: String,
        id: UUID = UUID()
    ) throws -> AgentClarificationRequest {
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmedTitle.isEmpty ? "Clarification Needed" : trimmedTitle

        let trimmedJSON = questionsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedJSON.isEmpty, let data = trimmedJSON.data(using: .utf8) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "agent.ask_user",
                reason: "'questionsJSON' must be a non-empty UTF-8 JSON array of 1 to 4 questions."
            )
        }

        let rawArray: [[String: Any]]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "agent.ask_user",
                    reason: "'questionsJSON' must decode to a JSON array of question objects."
                )
            }
            rawArray = parsed
        } catch let err as RivetAgentError {
            throw err
        } catch {
            throw RivetAgentError.invalidToolArguments(
                toolName: "agent.ask_user",
                reason: "Invalid JSON in 'questionsJSON': \(error.localizedDescription)"
            )
        }

        guard (minimumQuestionCount...maximumQuestionCount).contains(rawArray.count) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "agent.ask_user",
                reason: "Expected between \(minimumQuestionCount) and \(maximumQuestionCount) questions, received \(rawArray.count)."
            )
        }

        var questions: [AgentClarificationQuestion] = []
        var seenIDs: Set<String> = []
        questions.reserveCapacity(rawArray.count)

        for (index, item) in rawArray.enumerated() {
            let rawPrompt = (item["prompt"] as? String ?? item["question"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPrompt.isEmpty else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "agent.ask_user",
                    reason: "Question at index \(index) must have a non-empty 'prompt'."
                )
            }

            let rawID = (item["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedID = rawID.isEmpty ? "q\(index + 1)" : rawID
            guard seenIDs.insert(resolvedID).inserted else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "agent.ask_user",
                    reason: "Duplicate question id '\(resolvedID)' in 'questionsJSON'."
                )
            }

            let rawOptions = (item["options"] as? [Any])?.compactMap { element -> String? in
                guard let text = element as? String else { return nil }
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? nil : clean
            } ?? []

            let allowsMultiple = (item["allowsMultipleSelection"] as? Bool)
                ?? (item["allows_multiple_selection"] as? Bool)
                ?? false
            let allowsFreeText = (item["allowsFreeText"] as? Bool)
                ?? (item["allows_free_text"] as? Bool)
                ?? true

            if rawOptions.isEmpty && !allowsFreeText {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "agent.ask_user",
                    reason: "Question '\(resolvedID)' must provide at least one option or allow free text."
                )
            }

            questions.append(
                AgentClarificationQuestion(
                    id: resolvedID,
                    prompt: rawPrompt,
                    options: rawOptions,
                    allowsMultipleSelection: allowsMultiple,
                    allowsFreeText: allowsFreeText
                )
            )
        }

        return AgentClarificationRequest(id: id, title: resolvedTitle, questions: questions)
    }
}

/// User's structured response to an `AgentClarificationRequest`.
public struct AgentClarificationResponse: Codable, Hashable, Sendable {
    public let requestID: UUID
    public let answers: [String: [String]]
    public let freeTextByQuestionID: [String: String]
    public let wasCancelled: Bool

    public init(
        requestID: UUID,
        answers: [String: [String]] = [:],
        freeTextByQuestionID: [String: String] = [:],
        wasCancelled: Bool = false
    ) {
        self.requestID = requestID
        self.answers = answers
        self.freeTextByQuestionID = freeTextByQuestionID
        self.wasCancelled = wasCancelled
    }

    /// Produces a concise human-readable summary of the user's selections and free-text replies.
    public func formattedSummary(for request: AgentClarificationRequest) -> String {
        if wasCancelled {
            return "User cancelled clarification request '\(request.title)'."
        }
        var lines: [String] = ["User answered '\(request.title)':"]
        for question in request.questions {
            let selected = answers[question.id] ?? []
            let freeText = (freeTextByQuestionID[question.id] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var parts: [String] = []
            if !selected.isEmpty {
                parts.append(selected.joined(separator: ", "))
            }
            if !freeText.isEmpty {
                parts.append(freeText)
            }
            let answerText = parts.isEmpty ? "(no answer)" : parts.joined(separator: " — ")
            lines.append("- \(question.id): \(answerText)")
        }
        return lines.joined(separator: "\n")
    }
}
