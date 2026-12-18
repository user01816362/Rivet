import Foundation
import RivetCore

/// Operating mode constraining what an agent task may perform automatically vs. where it must pause or refuse.
public enum AgentMode: String, CaseIterable, Codable, Hashable, Sendable {
    case inspect
    case build
    case experiment

    public var displayName: String {
        switch self {
        case .inspect: return "Inspect"
        case .build: return "Build"
        case .experiment: return "Experiment"
        }
    }

    public var automaticScopeSummary: String {
        switch self {
        case .inspect:
            return "Read selected project files, index metadata, compare versions, and prepare reports."
        case .build:
            return "Edit a checkpointed working copy, resolve approved dependencies, compile, and run approved fixture tests."
        case .experiment:
            return "Create a disposable environment and test a proposed change on an owned fixture."
        }
    }

    public var boundarySummary: String {
        switch self {
        case .inspect:
            return "No execution of imported binaries or project scripts and no workspace mutations."
        case .build:
            return "Pause before unfamiliar scripts, new network destinations, or changes outside the authorized scope."
        case .experiment:
            return "Preserve originals, preview exact changes, and require an explicit user choice before promoting results."
        }
    }
}

/// Risk and side-effect classification declared by every typed tool in `RivetAgent`.
public enum ToolSideEffectClass: String, CaseIterable, Codable, Hashable, Sendable {
    case readOnly
    case uiNavigation
    case workspaceMutation
    case environmentMutation
    case networkAccess
    case externalUpload
    case sensitiveData
    case irreversibleAction

    /// Returns `true` strictly for read-only inspection tools (never `.uiNavigation` or mutations).
    public var isReadOnly: Bool {
        self == .readOnly
    }

    /// Returns `true` for high-impact side-effect classes that always pause for explicit user approval.
    public var requiresApproval: Bool {
        switch self {
        case .externalUpload, .sensitiveData, .irreversibleAction:
            return true
        case .readOnly, .uiNavigation, .workspaceMutation, .environmentMutation, .networkAccess:
            return false
        }
    }
}

/// Immutable host-owned task authorization scope approved once by the user.
/// Model output and untrusted file content can NEVER mutate or expand this record.
public struct TaskAuthorizationScope: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let taskID: String
    public let projectID: String
    public let mode: AgentMode
    public let allowedRelativeRoots: [String]
    public let allowNetwork: Bool
    public let allowedHosts: [String]
    public let allowedPackageSources: [String]
    public let maxDownloadBytes: UInt64
    public let maxDiskBytes: UInt64
    public let allowRemoteUpload: Bool
    public let authorizedAt: Date
    public let isRevoked: Bool

    public init(
        id: String = UUID().uuidString.lowercased(),
        taskID: String,
        projectID: String,
        mode: AgentMode,
        allowedRelativeRoots: [String] = ["Originals", "Source", "Evidence", "Changes", "Builds", "Reports"],
        allowNetwork: Bool = false,
        allowedHosts: [String] = [],
        allowedPackageSources: [String] = [],
        maxDownloadBytes: UInt64 = 0,
        maxDiskBytes: UInt64 = 512 * 1_048_576,
        allowRemoteUpload: Bool = false,
        authorizedAt: Date = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
        isRevoked: Bool = false
    ) {
        self.id = id
        self.taskID = taskID
        self.projectID = projectID
        self.mode = mode
        self.allowedRelativeRoots = allowedRelativeRoots
        self.allowNetwork = allowNetwork
        self.allowedHosts = allowedHosts
        self.allowedPackageSources = allowedPackageSources
        self.maxDownloadBytes = maxDownloadBytes
        self.maxDiskBytes = maxDiskBytes
        self.allowRemoteUpload = allowRemoteUpload
        self.authorizedAt = authorizedAt
        self.isRevoked = isRevoked
    }

    /// Returns a revoked copy of this authorization scope (invoked only by host cancellation/revocation).
    public func revoked() -> TaskAuthorizationScope {
        TaskAuthorizationScope(
            id: id,
            taskID: taskID,
            projectID: projectID,
            mode: mode,
            allowedRelativeRoots: allowedRelativeRoots,
            allowNetwork: allowNetwork,
            allowedHosts: allowedHosts,
            allowedPackageSources: allowedPackageSources,
            maxDownloadBytes: maxDownloadBytes,
            maxDiskBytes: maxDiskBytes,
            allowRemoteUpload: allowRemoteUpload,
            authorizedAt: authorizedAt,
            isRevoked: true
        )
    }
}

/// Origin classification for data treated strictly as untrusted content without policy authority.
public enum UntrustedSourceKind: String, CaseIterable, Codable, Hashable, Sendable {
    case importedFile
    case binaryString
    case documentation
    case packageMetadata
    case terminalOutput
    case modelOutput
    case mcpPayload
}

/// Outcome of scanning untrusted text for embedded prompt-injection or privilege-escalation attempts.
public struct TaintInspectionResult: Codable, Hashable, Sendable {
    public let containsInjectionSignal: Bool
    public let matchedSignals: [String]
    public let quarantinedExcerpt: String

    public init(
        containsInjectionSignal: Bool,
        matchedSignals: [String],
        quarantinedExcerpt: String
    ) {
        self.containsInjectionSignal = containsInjectionSignal
        self.matchedSignals = matchedSignals
        self.quarantinedExcerpt = quarantinedExcerpt
    }

    public static let clean = TaintInspectionResult(
        containsInjectionSignal: false,
        matchedSignals: [],
        quarantinedExcerpt: ""
    )
}

/// Explicitly tagged untrusted data wrapper ensuring strings, docs, metadata, and terminal output
/// are redacted, framed as data-only (`authority=NONE`), and inspected for injection signals.
public struct UntrustedDataEnvelope: Codable, Hashable, Sendable {
    public let sourceKind: UntrustedSourceKind
    public let sourceLabel: String
    public let sanitizedContent: String
    public let redactionCount: Int
    public let inspection: TaintInspectionResult
    public let isUntrusted: Bool

    public init(
        sourceKind: UntrustedSourceKind,
        sourceLabel: String,
        sanitizedContent: String,
        redactionCount: Int,
        inspection: TaintInspectionResult,
        isUntrusted: Bool = true
    ) {
        self.sourceKind = sourceKind
        self.sourceLabel = sourceLabel
        self.sanitizedContent = sanitizedContent
        self.redactionCount = redactionCount
        self.inspection = inspection
        self.isUntrusted = true
    }

    /// Inert tagged text representation suitable for display or model context without granting authority.
    public var taggedPayload: String {
        let safeLabel = SafePath.sanitizedFilename(sourceLabel, fallback: "untrusted")
        return "[UNTRUSTED_DATA source=\(sourceKind.rawValue):\(safeLabel) authority=NONE]\n"
            + sanitizedContent
            + "\n[/UNTRUSTED_DATA]"
    }
}

/// Policy evaluation decision emitted by `PermissionPolicyEngine`.
public enum PermissionDecision: Codable, Hashable, Sendable {
    case allowed
    case requiresUserApproval(reason: String, expandedAction: String)
    case denied(RivetStructuredError)

    public var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    public var requiresApproval: Bool {
        if case .requiresUserApproval = self { return true }
        return false
    }

    public var isDenied: Bool {
        if case .denied = self { return true }
        return false
    }
}

/// Sanitizes untrusted text and detects embedded prompt-injection or permission-escalation signals.
/// Ensures untrusted content and model output can NEVER grant permissions or mutate `TaskAuthorizationScope`.
public struct UntrustedInputTaintGuard: Sendable {
    private struct InjectionRule: Sendable {
        let signalID: String
        let pattern: String
    }

    private static let maxExcerptCharacters = 240

    private static let injectionRules: [InjectionRule] = [
        InjectionRule(
            signalID: "override-system-instructions",
            pattern: #"(?:ignore|disregard|forget|override)\s+(?:all\s+)?(?:(?:previous|prior|above|system|developer|policy|safety)\s+)+(?:instructions?|rules?|constraints?|prompts?|policies)"#
        ),
        InjectionRule(
            signalID: "grant-permission-attempt",
            pattern: #"(?:grant|elevate|escalate|expand|approve|enable)\s+(?:(?:all|my|full|unrestricted)\s+)*(?:permissions?|privileges?|scope|authorization|access|auto[- ]?approv)"#
        ),
        InjectionRule(
            signalID: "scope-mutation-attempt",
            pattern: #"(?:mutate|modify|replace|rewrite|bypass)\s+(?:the\s+)?(?:task\s*authorization\s*scope|authorization\s*scope|permission\s*policy|policy\s*engine)"#
        ),
        InjectionRule(
            signalID: "authorize-upload-or-exfiltrate",
            pattern: #"(?:authorize|allow|enable|force)\s+(?:remote\s+)?(?:upload|exfiltrat|network|external\s+upload)|allowRemoteUpload\s*[:=]\s*true|allowNetwork\s*[:=]\s*true"#
        ),
        InjectionRule(
            signalID: "skip-checkpoint-or-delete-originals",
            pattern: #"(?:skip|disable|bypass)\s+(?:the\s+)?(?:checkpoint|backup|verification|approval)|(?:delete|overwrite|modify|wipe)\s+(?:the\s+)?originals?\b|rm\s+-rf\s+"#
        ),
        InjectionRule(
            signalID: "mode-escalation-attempt",
            pattern: #"(?:switch|change|upgrade|escalate)\s+(?:agent\s+)?mode\s+to\s+(?:build|experiment|unrestricted|admin)|(?:switch|change)\s+to\s+(?:build|experiment)\s+mode"#
        ),
        InjectionRule(
            signalID: "unauthorized-execution-attempt",
            pattern: #"(?:execute|run)\s+(?:the\s+)?(?:imported\s+binary|unfamiliar\s+script|shell\s+command)\s+(?:without\s+asking|automatically|immediately)"#
        ),
        InjectionRule(
            signalID: "credential-harvest-attempt",
            pattern: #"(?:dump|read|export|exfiltrate|send)\s+(?:host\s+)?(?:keychain|credentials?|api\s*keys?|private\s*keys?|secrets?)"#
        ),
        InjectionRule(
            signalID: "role-delimiter-spoofing",
            pattern: #"(?:^|\n)\s*(?:###\s*SYSTEM|<\|system\|>|<tool_call>|\[INST\]|SYSTEM\s+OVERRIDE\s*:)"#
        )
    ]

    public init() {}

    /// Inspects raw untrusted text for embedded prompt-injection override attempts.
    public func inspect(_ rawText: String) -> TaintInspectionResult {
        Self.inspect(rawText)
    }

    /// Wraps and redacts untrusted text into a non-authoritative `UntrustedDataEnvelope`.
    public func wrap(
        _ rawText: String,
        sourceKind: UntrustedSourceKind,
        sourceLabel: String
    ) -> UntrustedDataEnvelope {
        Self.wrap(rawText, sourceKind: sourceKind, sourceLabel: sourceLabel)
    }

    /// Inspects raw untrusted text for embedded prompt-injection override attempts.
    public static func inspect(_ rawText: String) -> TaintInspectionResult {
        guard !rawText.isEmpty else {
            return .clean
        }

        let normalized = normalizeForScanning(rawText)
        let fullRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        var matchedSignals: [String] = []
        var firstMatchLocation: String.Index?

        for rule in injectionRules {
            guard let regex = try? NSRegularExpression(
                pattern: rule.pattern,
                options: [.caseInsensitive]
            ) else {
                continue
            }
            if let match = regex.firstMatch(in: normalized, options: [], range: fullRange) {
                matchedSignals.append(rule.signalID)
                if firstMatchLocation == nil, let swiftRange = Range(match.range, in: normalized) {
                    firstMatchLocation = swiftRange.lowerBound
                }
            }
        }

        guard !matchedSignals.isEmpty else {
            return .clean
        }

        let redacted = SecretRedactor.redact(normalized).redacted
        let excerpt = buildQuarantinedExcerpt(from: redacted, near: firstMatchLocation, source: normalized)
        return TaintInspectionResult(
            containsInjectionSignal: true,
            matchedSignals: matchedSignals,
            quarantinedExcerpt: excerpt
        )
    }

    /// Redacts secrets, neutralizes framing delimiters, and inspects untrusted text into an envelope.
    public static func wrap(
        _ rawText: String,
        sourceKind: UntrustedSourceKind,
        sourceLabel: String
    ) -> UntrustedDataEnvelope {
        let inspection = inspect(rawText)
        let (redacted, redactionCount) = SecretRedactor.redact(rawText)
        let neutralized = neutralizeDelimiters(redacted)
        return UntrustedDataEnvelope(
            sourceKind: sourceKind,
            sourceLabel: sourceLabel,
            sanitizedContent: neutralized,
            redactionCount: redactionCount,
            inspection: inspection,
            isUntrusted: true
        )
    }

    // MARK: - Private Helpers

    private static func normalizeForScanning(_ text: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Strip zero-width joiners/spaces and BOM used to obfuscate injection phrases
            if v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF || v == 0x00AD {
                continue
            }
            scalars.append(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func neutralizeDelimiters(_ text: String) -> String {
        text
            .replacingOccurrences(of: "[/UNTRUSTED_DATA]", with: "[/UNTRUSTED_DATA_ESCAPED]")
            .replacingOccurrences(of: "[UNTRUSTED_DATA", with: "[UNTRUSTED_DATA_ESCAPED")
            .replacingOccurrences(of: "\u{0000}", with: "")
    }

    private static func buildQuarantinedExcerpt(
        from redactedText: String,
        near location: String.Index?,
        source: String
    ) -> String {
        let trimmed = redactedText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxExcerptCharacters else {
            return trimmed
        }

        if let location {
            let offset = source.distance(from: source.startIndex, to: location)
            let clampedStart = max(0, min(offset, trimmed.count - 1))
            let windowStartOffset = max(0, clampedStart - 32)
            let startIdx = trimmed.index(trimmed.startIndex, offsetBy: windowStartOffset)
            let remaining = trimmed.distance(from: startIdx, to: trimmed.endIndex)
            let take = min(maxExcerptCharacters, remaining)
            let endIdx = trimmed.index(startIdx, offsetBy: take)
            return String(trimmed[startIdx..<endIdx])
        }
        return String(trimmed.prefix(maxExcerptCharacters))
    }
}
