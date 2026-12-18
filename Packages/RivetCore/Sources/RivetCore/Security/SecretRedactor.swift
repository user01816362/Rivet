import Foundation

/// Deterministic secret redactor for outgoing model context, logs, and exported reports.
/// Redacts PEM private keys, Anthropic, OpenAI, Google, GitHub, AWS, Bearer, and Basic credentials.
public enum SecretRedactor {
    private struct RuleSpec: Sendable {
        let pattern: String
        let options: UInt
        let replacement: String
    }

    /// Ordered from most-specific to generic so specialized API keys (e.g. `sk-ant-...`)
    /// are classified accurately before generic `sk-...` or `Bearer ...` rules.
    private static let ruleSpecs: [RuleSpec] = [
        // 1. PEM private key blocks (RSA, EC, OPENSSH, PKCS#8, etc.)
        RuleSpec(
            pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            options: NSRegularExpression.Options.dotMatchesLineSeparators.rawValue,
            replacement: "[REDACTED:PEM_PRIVATE_KEY]"
        ),
        // 2. Anthropic API keys (must precede OpenAI `sk-...`)
        RuleSpec(
            pattern: #"(?<![A-Za-z0-9_-])sk-ant-[A-Za-z0-9_-]{12,}(?![A-Za-z0-9_-])"#,
            options: 0,
            replacement: "[REDACTED:ANTHROPIC_KEY]"
        ),
        // 3. OpenAI API keys (legacy `sk-...` and scoped `sk-proj-...` / `sk-svcacct-...`)
        RuleSpec(
            pattern: #"(?<![A-Za-z0-9_-])sk-(?:proj-|svcacct-|live-|test-)?[A-Za-z0-9_-]{16,}(?![A-Za-z0-9_-])"#,
            options: 0,
            replacement: "[REDACTED:OPENAI_KEY]"
        ),
        // 4. Google API keys (`AIza...`)
        RuleSpec(
            pattern: #"(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{20,}(?![A-Za-z0-9_-])"#,
            options: 0,
            replacement: "[REDACTED:GOOGLE_KEY]"
        ),
        // 5. GitHub classic & fine-grained personal access / OAuth tokens
        RuleSpec(
            pattern: #"(?<![A-Za-z0-9_-])(?:ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|ghu_[A-Za-z0-9]{20,}|ghs_[A-Za-z0-9]{20,}|ghr_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})(?![A-Za-z0-9_-])"#,
            options: 0,
            replacement: "[REDACTED:GITHUB_TOKEN]"
        ),
        // 6. AWS access key IDs (`AKIA...` / `ASIA...`)
        RuleSpec(
            pattern: #"(?<![A-Za-z0-9_-])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9_-])"#,
            options: 0,
            replacement: "[REDACTED:AWS_KEY]"
        ),
        // 7. Authorization: Bearer <token>
        RuleSpec(
            pattern: #"\bAuthorization[ \t]*:[ \t]*Bearer[ \t]+[A-Za-z0-9._~+/=-]{6,}"#,
            options: NSRegularExpression.Options.caseInsensitive.rawValue,
            replacement: "Authorization: Bearer [REDACTED:BEARER_TOKEN]"
        ),
        // 8. Standalone Bearer <token>
        RuleSpec(
            pattern: #"\bBearer[ \t]+[A-Za-z0-9._~+/=-]{12,}"#,
            options: NSRegularExpression.Options.caseInsensitive.rawValue,
            replacement: "Bearer [REDACTED:BEARER_TOKEN]"
        ),
        // 9. Authorization: Basic <base64>
        RuleSpec(
            pattern: #"\bAuthorization[ \t]*:[ \t]*Basic[ \t]+[A-Za-z0-9+/=]{6,}"#,
            options: NSRegularExpression.Options.caseInsensitive.rawValue,
            replacement: "Authorization: Basic [REDACTED:BASIC_AUTH]"
        ),
        // 10. Standalone Basic <base64-like token> (avoids redacting normal prose like "Basic authentication")
        RuleSpec(
            pattern: #"\bBasic[ \t]+(?=[A-Za-z0-9+/=]*(?:[0-9+/=]|[a-z][A-Z]))[A-Za-z0-9+/]{8,}={0,2}\b"#,
            options: 0,
            replacement: "Basic [REDACTED:BASIC_AUTH]"
        )
    ]

    /// Redacts recognized credentials and private keys from `input`, returning both
    /// the sanitized string and the total count of redacted secret spans.
    public static func redact(_ input: String) -> (redacted: String, redactionCount: Int) {
        guard !input.isEmpty else {
            return (input, 0)
        }

        var current = input
        var totalRedactions = 0

        for spec in ruleSpecs {
            let regexOptions = NSRegularExpression.Options(rawValue: spec.options)
            guard let regex = try? NSRegularExpression(pattern: spec.pattern, options: regexOptions) else {
                continue
            }
            let fullRange = NSRange(current.startIndex..<current.endIndex, in: current)
            let matchCount = regex.numberOfMatches(in: current, options: [], range: fullRange)
            if matchCount > 0 {
                totalRedactions += matchCount
                let escapedReplacement = NSRegularExpression.escapedTemplate(for: spec.replacement)
                current = regex.stringByReplacingMatches(
                    in: current,
                    options: [],
                    range: fullRange,
                    withTemplate: escapedReplacement
                )
            }
        }

        return (current, totalRedactions)
    }
}
