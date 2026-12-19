import Foundation
import RivetCore

/// Rate-limit cooldown circuit breaker (`actor`) tracking temporary 429 cooldown windows
/// per `(provider/profile, modelID)` key so repeated requests fail fast or route to fallback.
public actor ModelCooldownCircuitBreaker {
    public static let shared = ModelCooldownCircuitBreaker()

    private var cooldowns: [String: Date] = [:]

    public init() {}

    public static func cooldownKey(provider: String, modelID: String) -> String {
        "\(provider.lowercased())|\(modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    /// Returns remaining cooldown seconds if the key is currently cooling down, or `nil` if ready.
    public func remainingCooldown(key: String, now: Date = Date()) -> TimeInterval? {
        cooldowns = cooldowns.filter { $0.value > now }
        guard let expiry = cooldowns[key] else { return nil }
        let remaining = expiry.timeIntervalSince(now)
        return remaining > 0 ? remaining : nil
    }

    /// Records a rate-limit cooldown window clamped to `5...600` seconds.
    public func markRateLimited(
        key: String,
        duration: TimeInterval = 60,
        now: Date = Date()
    ) {
        let safeDuration = duration.isFinite ? duration : 60
        let clamped = min(max(safeDuration, 5), 600)
        let expiry = now.addingTimeInterval(clamped)
        if let existing = cooldowns[key], existing > expiry {
            cooldowns[key] = existing
        } else {
            cooldowns[key] = expiry
        }
    }

    public func clear(key: String) {
        cooldowns.removeValue(forKey: key)
    }

    public func clearAll() {
        cooldowns.removeAll()
    }
}

/// WAIT-vs-STOP retry policy honoring `retry-after-ms` and `Retry-After` up to 60 seconds
/// for zero-delta streaming retries.
public enum BYOKRetryPolicy {
    public static let maxZeroDeltaRetries: Int = 3
    public static let maxRetryAfterSeconds: TimeInterval = 60.0
    public static let retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504, 529]
    public static let retryableURLErrorCodes: Set<URLError.Code> = [
        .networkConnectionLost,
        .timedOut,
        .notConnectedToInternet
    ]

    public enum WaitDecision: Equatable, Sendable {
        case wait(TimeInterval?)
        case stopImmediately(message: String, retryAfter: TimeInterval)
    }

    /// Evaluates `retry-after-ms` and `Retry-After` headers against the 60s WAIT-vs-STOP cap.
    public static func evaluateWaitDecision(
        for response: HTTPURLResponse,
        now: Date = Date()
    ) -> WaitDecision {
        guard let requested = parseRetryAfterSeconds(from: response, now: now) else {
            return .wait(nil)
        }
        if requested > maxRetryAfterSeconds {
            return .stopImmediately(
                message: formatLongRetryMessage(seconds: requested),
                retryAfter: requested
            )
        }
        return .wait(max(requested, 0.25))
    }

    /// Parses `retry-after-ms` first, then `Retry-After` (numeric seconds or RFC 7231 HTTP-date).
    public static func parseRetryAfterSeconds(
        from response: HTTPURLResponse,
        now: Date = Date()
    ) -> TimeInterval? {
        if let msHeader = response.value(forHTTPHeaderField: "retry-after-ms") {
            let trimmed = msHeader.trimmingCharacters(in: .whitespacesAndNewlines)
            if let ms = Double(trimmed), ms.isFinite, ms >= 0 {
                return ms / 1_000.0
            }
        }
        if let retryAfterHeader = response.value(forHTTPHeaderField: "Retry-After") {
            return parseRetryAfterValue(retryAfterHeader, now: now)
        }
        return nil
    }

    public static func parseRetryAfterValue(
        _ header: String,
        now: Date = Date()
    ) -> TimeInterval? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = Double(trimmed), seconds.isFinite {
            return max(0, seconds)
        }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy"
        ]
        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let targetDate = formatter.date(from: trimmed) {
                return max(0, targetDate.timeIntervalSince(now))
            }
        }
        return nil
    }

    public static func formatLongRetryMessage(seconds: TimeInterval) -> String {
        let safeSeconds = seconds.isFinite ? max(1, seconds) : 60
        let totalMinutes = max(1, Int(ceil(safeSeconds / 60.0)))
        if totalMinutes >= 120 {
            let hours = max(2, Int(round(safeSeconds / 3_600.0)))
            return "Rate limited — server requested retry after \(hours) hr."
        }
        return "Rate limited — server requested retry after \(totalMinutes) min."
    }

    public static func exponentialBackoff(attempt: Int) -> TimeInterval {
        let base = pow(2.0, Double(max(0, min(attempt, 6))))
        let jitter = Double.random(in: 0.0...0.5)
        return min(base + jitter, maxRetryAfterSeconds)
    }

    public static func reasonDescription(forStatusCode statusCode: Int) -> String {
        switch statusCode {
        case 408: return "Request timeout (HTTP 408)"
        case 429: return "Rate limited (HTTP 429)"
        case 500: return "Provider server error (HTTP 500)"
        case 502: return "Bad gateway (HTTP 502)"
        case 503: return "Service unavailable (HTTP 503)"
        case 504: return "Gateway timeout (HTTP 504)"
        case 529: return "Provider overloaded (HTTP 529)"
        default: return "Transient error (HTTP \(statusCode))"
        }
    }

    public static func reasonDescription(for urlError: URLError) -> String {
        switch urlError.code {
        case .timedOut: return "Connection timed out"
        case .networkConnectionLost: return "Network connection dropped"
        case .notConnectedToInternet: return "Waiting for network"
        default: return "Transient network error"
        }
    }
}

/// Cloudflare WAF and HTML error page sanitizer ensuring clean, redacted user-facing diagnostics.
public enum BYOKErrorSanitizer {
    public struct SanitizedErrorBody: Equatable, Hashable, Sendable {
        public let text: String
        public let isHTML: Bool
        public let isWAF: Bool

        public init(text: String, isHTML: Bool, isWAF: Bool) {
            self.text = text
            self.isHTML = isHTML
            self.isWAF = isWAF
        }
    }

    /// Strips `<script>`, `<style>`, and HTML tags while extracting `<title>` and flagging WAF/Cloudflare pages.
    public static func sanitizeErrorBody(_ rawBody: String) -> SanitizedErrorBody {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SanitizedErrorBody(text: "", isHTML: false, isWAF: false)
        }

        let lower = trimmed.lowercased()
        let wafSignals = [
            "cloudflare",
            "cf-ray",
            "just a moment",
            "attention required",
            "access denied",
            "enable javascript and cookies",
            "ray id",
            "ddos-guard",
            "incapsula",
            "akamai",
            "sucuri"
        ]
        let isWAF = wafSignals.contains(where: { lower.contains($0) })
        let isHTML = lower.contains("<!doctype")
            || lower.contains("<html")
            || lower.contains("<title")
            || (lower.contains("<body") && lower.contains("</body>"))

        guard isHTML else {
            return SanitizedErrorBody(text: trimmed, isHTML: false, isWAF: isWAF)
        }

        var extractedTitle = ""
        if let titleRegex = try? NSRegularExpression(pattern: #"(?is)<title[^>]*>(.*?)</title>"#) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = titleRegex.firstMatch(in: trimmed, range: range),
               match.numberOfRanges > 1,
               let titleRange = Range(match.range(at: 1), in: trimmed) {
                extractedTitle = decodeHTMLEntities(String(trimmed[titleRange]))
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var stripped = trimmed
        for pattern in [#"(?is)<script[^>]*>.*?</script>"#, #"(?is)<style[^>]*>.*?</style>"#, #"(?is)<[^>]+>"#] {
            stripped = stripped.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        stripped = decodeHTMLEntities(stripped)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanText = extractedTitle.isEmpty ? stripped : extractedTitle
        return SanitizedErrorBody(text: cleanText, isHTML: true, isWAF: isWAF)
    }

    /// Formats an HTTP error body with JSON error extraction, Cloudflare/WAF detection, and secret redaction.
    public static func formatHTTPError(
        statusCode: Int,
        rawBody: String,
        headers: [AnyHashable: Any]? = nil
    ) -> String {
        let jsonMessage = extractJSONErrorMessage(from: rawBody)
        let sanitized = jsonMessage.map { SanitizedErrorBody(text: $0, isHTML: false, isWAF: false) }
            ?? sanitizeErrorBody(rawBody)

        let redacted = SecretRedactor.redact(sanitized.text).redacted
        let truncated = redacted.count > 1_000 ? String(redacted.prefix(1_000)) + "…" : redacted
        let lower = truncated.lowercased()

        if statusCode == 403 {
            let cfRay = headerValue("cf-ray", in: headers)
            let server = headerValue("server", in: headers)?.lowercased()
            let isCloudflare = (cfRay != nil) || (server?.contains("cloudflare") == true)
            if isCloudflare && (jsonMessage == nil || sanitized.isWAF || sanitized.isHTML || lower.contains("cloudflare")) {
                let rayTag = cfRay.map { " (cf-ray: \($0))" } ?? ""
                return "Blocked by Cloudflare WAF / AI Gateway\(rayTag). Verify your URL, API key, or auth header mode."
            }
            if sanitized.isWAF || sanitized.isHTML {
                return "Blocked by endpoint firewall / WAF (HTTP 403). Verify your URL, API key, or auth header mode."
            }
        }

        if truncated.isEmpty {
            return HTTPURLResponse.localizedString(forStatusCode: statusCode)
        }
        return truncated
    }

    private static func extractJSONErrorMessage(from rawBody: String) -> String? {
        guard let data = rawBody.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let errDict = json["error"] as? [String: Any],
           let message = errDict["message"] as? String, !message.isEmpty {
            return message
        }
        if let errString = json["error"] as? String, !errString.isEmpty {
            return errString
        }
        if let message = json["message"] as? String, !message.isEmpty {
            return message
        }
        if let detail = json["detail"] as? String, !detail.isEmpty {
            return detail
        }
        return nil
    }

    private static func headerValue(_ name: String, in headers: [AnyHashable: Any]?) -> String? {
        guard let headers else { return nil }
        let target = name.lowercased()
        for (key, value) in headers where String(describing: key).lowercased() == target {
            let cleaned = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return nil
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
