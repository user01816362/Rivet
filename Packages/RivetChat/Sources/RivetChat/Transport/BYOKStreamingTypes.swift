import Foundation
import RivetCore

/// Structured transport errors thrown by `BYOKStreamingClient`.
public enum BYOKStreamingError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case networkOptOutBlocked(url: String)
    case redirectBlocked(from: String, to: String)
    case httpError(statusCode: Int, message: String)
    case unsupportedProtocol(StreamingProtocol)
    case invalidResponse(reason: String)

    public var structured: RivetStructuredError {
        switch self {
        case .networkOptOutBlocked(let url):
            return RivetStructuredError(
                code: "chat.transport.network-opt-out",
                stage: "transport-policy",
                message: "Blocked outbound network request to '\(url)' because offline / networkOptOut mode is enabled.",
                nextAction: "Disable network opt-out or switch to Apple On-Device or a local loopback endpoint."
            )
        case .redirectBlocked(let from, let to):
            return RivetStructuredError(
                code: "chat.transport.redirect-blocked",
                stage: "credential-pinning",
                message: "Blocked unsafe HTTP redirect from '\(from)' to '\(to)' to protect credentials.",
                nextAction: "Configure the exact canonical HTTPS endpoint URL directly."
            )
        case .httpError(let statusCode, let message):
            return RivetStructuredError(
                code: "chat.transport.http-\(statusCode)",
                stage: "transport-http",
                message: "Provider returned HTTP \(statusCode): \(message)",
                nextAction: statusCode == 429
                    ? "Wait before retrying or check your provider rate limit and billing quota."
                    : "Verify your endpoint URL, model ID, and API key configuration."
            )
        case .unsupportedProtocol(let proto):
            return RivetStructuredError(
                code: "chat.transport.unsupported-protocol",
                stage: "transport-dispatch",
                message: "BYOKStreamingClient does not stream protocol '\(proto.rawValue)' over HTTP.",
                nextAction: "Select an OpenAI, Anthropic, Gemini, Bedrock, or OpenAI-compatible local endpoint."
            )
        case .invalidResponse(let reason):
            return RivetStructuredError(
                code: "chat.transport.invalid-response",
                stage: "transport-http",
                message: "Invalid HTTP response from provider: \(reason)",
                nextAction: "Check endpoint connectivity and TLS configuration."
            )
        }
    }

    public var errorDescription: String? { structured.message }
    public var recoverySuggestion: String? { structured.nextAction }
}

/// Custom redirect-blocking delegate enforcing `RedirectCredentialPolicy` on every HTTP redirect
/// so API keys and Authorization headers can NEVER leak cross-host or across HTTPS->HTTP downgrades.
final class BYOKRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let originalURL: URL

    init(originalURL: URL) {
        self.originalURL = originalURL
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: originalURL, to: nextURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
