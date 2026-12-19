import Foundation

/// Severity level assigned to an independent Fresh Eyes review finding.
public enum FreshEyesSeverity: String, CaseIterable, Codable, Hashable, Sendable {
    case critical
    case warning
    case suggestion

    public var displayName: String {
        switch self {
        case .critical: return "Critical"
        case .warning: return "Warning"
        case .suggestion: return "Suggestion"
        }
    }

    init(looseString raw: String) {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "critical", "error", "high", "blocker", "bug":
            self = .critical
        case "warning", "warn", "medium", "moderate":
            self = .warning
        default:
            self = .suggestion
        }
    }
}

/// A single actionable code or binary-patch review finding produced by `FreshEyesReviewService`.
public struct FreshEyesFinding: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let severity: FreshEyesSeverity
    public let filePath: String
    public let lineNumber: Int?
    public let title: String
    public let explanation: String
    public let suggestedFix: String?
    public var isSelected: Bool

    public init(
        id: UUID = UUID(),
        severity: FreshEyesSeverity,
        filePath: String,
        lineNumber: Int? = nil,
        title: String,
        explanation: String,
        suggestedFix: String? = nil,
        isSelected: Bool = true
    ) {
        self.id = id
        self.severity = severity
        self.filePath = filePath
        self.lineNumber = lineNumber
        self.title = title
        self.explanation = explanation
        self.suggestedFix = suggestedFix
        self.isSelected = isSelected
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case severity
        case filePath
        case file_path
        case lineNumber
        case line_number
        case line
        case title
        case explanation
        case suggestedFix
        case suggested_fix
        case isSelected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        let rawSeverity = (try? container.decode(String.self, forKey: .severity)) ?? "suggestion"
        let parsedSeverity = FreshEyesSeverity(looseString: rawSeverity)
        self.severity = parsedSeverity
        self.filePath = (try? container.decode(String.self, forKey: .filePath))
            ?? (try? container.decode(String.self, forKey: .file_path))
            ?? "workspace"
        self.lineNumber = (try? container.decode(Int.self, forKey: .lineNumber))
            ?? (try? container.decode(Int.self, forKey: .line_number))
            ?? (try? container.decode(Int.self, forKey: .line))
        self.title = (try? container.decode(String.self, forKey: .title)) ?? "Review Finding"
        self.explanation = (try? container.decode(String.self, forKey: .explanation)) ?? ""
        self.suggestedFix = (try? container.decode(String.self, forKey: .suggestedFix))
            ?? (try? container.decode(String.self, forKey: .suggested_fix))
        self.isSelected = (try? container.decode(Bool.self, forKey: .isSelected))
            ?? (parsedSeverity != .suggestion)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(severity, forKey: .severity)
        try container.encode(filePath, forKey: .filePath)
        try container.encodeIfPresent(lineNumber, forKey: .lineNumber)
        try container.encode(title, forKey: .title)
        try container.encode(explanation, forKey: .explanation)
        try container.encodeIfPresent(suggestedFix, forKey: .suggestedFix)
        try container.encode(isSelected, forKey: .isSelected)
    }
}

/// Complete parsed result of an isolated Fresh Eyes review pass.
public struct FreshEyesReviewResult: Codable, Hashable, Sendable {
    public let findings: [FreshEyesFinding]
    public let summary: String
    public let reviewedFileCount: Int

    public init(
        findings: [FreshEyesFinding],
        summary: String,
        reviewedFileCount: Int
    ) {
        self.findings = findings
        self.summary = summary
        self.reviewedFileCount = max(0, reviewedFileCount)
    }
}
