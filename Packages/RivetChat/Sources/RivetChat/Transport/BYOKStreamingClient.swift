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
                message: "BYOKStreamingClient does not stream protocol '\(proto.rawValue)' over SSE.",
                nextAction: "Select an OpenAI, Anthropic, Gemini, or OpenAI-compatible local endpoint."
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
            // Returning nil aborts the redirect so credentials are never sent to another host/scheme/port.
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Live ephemeral SSE streaming transport for OpenAI Responses, OpenAI Chat Completions
/// (including keyless local Ollama / LM Studio), Anthropic Messages, and Gemini SSE endpoints.
/// Uses `URLSessionConfiguration.ephemeral` (zero disk cache / zero cookies), enforces
/// `RedirectCredentialPolicy` on redirects, respects `networkOptOut`, and emits
/// `StreamProtocolEvent`s feeding directly into `StreamEventReconciler`.
public struct BYOKStreamingClient: Sendable {
    private static let maxSSELineBytes: Int = 1_048_576 // 1 MiB safety cap per line
    private static let maxErrorBodyBytes: Int = 16_384  // 16 KiB bounded error body read

    public let networkOptOut: Bool
    public let allowLoopbackWhenOptedOut: Bool
    public let requestTimeoutSeconds: TimeInterval

    public init(
        networkOptOut: Bool = false,
        allowLoopbackWhenOptedOut: Bool = true,
        requestTimeoutSeconds: TimeInterval = 120
    ) {
        self.networkOptOut = networkOptOut
        self.allowLoopbackWhenOptedOut = allowLoopbackWhenOptedOut
        self.requestTimeoutSeconds = max(5, requestTimeoutSeconds)
    }

    /// Enforces offline / `networkOptOut` policy BEFORE creating any `URLSession`.
    public func validateNetworkPolicy(for url: URL) throws {
        if networkOptOut {
            let allowedLocal = allowLoopbackWhenOptedOut && BYOKWirePayloadBuilder.isLoopbackEndpoint(url)
            if !allowedLocal {
                throw BYOKStreamingError.networkOptOutBlocked(url: url.absoluteString)
            }
        }
    }

    /// Builds a redacted BYOK wire request and streams live SSE events as `StreamProtocolEvent`s.
    public func stream(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions = ProviderRequestOptions()
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error> {
        let wire = try BYOKWirePayloadBuilder.buildWireRequest(
            payload: payload,
            deployment: deployment,
            apiKey: apiKey,
            options: options
        )
        return try stream(wireRequest: wire)
    }

    /// Streams live SSE events from a prebuilt `BuiltBYOKWireRequest` over an ephemeral `URLSession`.
    public func stream(
        wireRequest: BuiltBYOKWireRequest
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error> {
        let built = wireRequest.request
        let proto = built.deployment.streamingProtocol
        switch proto {
        case .openAIResponsesSSE, .openAIChatCompletionsSSE, .anthropicMessagesSSE, .geminiGenerateContentSSE:
            break
        case .bedrockConverseEventStream, .appleFoundationModels:
            throw BYOKStreamingError.unsupportedProtocol(proto)
        }

        // Hard-throw BEFORE touching URLSession when networkOptOut blocks this destination.
        try validateNetworkPolicy(for: built.url)

        let hasCredentialHeader = built.headers.keys.contains { key in
            let lower = key.lowercased()
            return lower == "authorization" || lower == "x-api-key" || lower == "x-goog-api-key" || lower == "api-key"
        }
        if hasCredentialHeader {
            guard RedirectCredentialPolicy.isSecureOrLoopback(built.url) else {
                throw RivetChatError.insecureEndpointScheme(url: built.url.absoluteString)
            }
        } else {
            guard built.url.scheme?.lowercased() == "https"
                    || BYOKWirePayloadBuilder.isKeylessLocalEndpoint(built.url) else {
                throw RivetChatError.insecureEndpointScheme(url: built.url.absoluteString)
            }
        }

        let timeout = requestTimeoutSeconds
        return AsyncThrowingStream { continuation in
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = timeout

            let redirectGuard = BYOKRedirectGuardDelegate(originalURL: built.url)
            let session = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)

            let task = Task {
                defer { session.finishTasksAndInvalidate() }
                do {
                    var urlRequest = URLRequest(url: built.url)
                    urlRequest.httpMethod = built.httpMethod
                    urlRequest.httpBody = built.bodyJSON
                    urlRequest.timeoutInterval = timeout
                    for (header, value) in built.headers {
                        urlRequest.setValue(value, forHTTPHeaderField: header)
                    }
                    if urlRequest.value(forHTTPHeaderField: "Accept") == nil {
                        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    }

                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw BYOKStreamingError.invalidResponse(reason: "Expected HTTPURLResponse.")
                    }

                    if (300...399).contains(httpResponse.statusCode) {
                        let location = httpResponse.value(forHTTPHeaderField: "Location") ?? "<unknown>"
                        throw BYOKStreamingError.redirectBlocked(from: built.url.absoluteString, to: location)
                    }

                    guard (200...299).contains(httpResponse.statusCode) else {
                        let errorText = try await Self.readBoundedErrorBody(from: bytes)
                        let redacted = SecretRedactor.redact(errorText).redacted
                        let message = redacted.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode) : redacted
                        let isQuota = httpResponse.statusCode == 429
                        continuation.yield(.failed(
                            messageID: "http-\(httpResponse.statusCode)",
                            code: "http_\(httpResponse.statusCode)",
                            message: message,
                            isQuotaError: isQuota
                        ))
                        continuation.finish()
                        return
                    }

                    var parser = BYOKSSEProtocolParser(
                        streamingProtocol: proto,
                        toolNameMap: wireRequest.toolNameMap
                    )
                    var lineBuffer: [UInt8] = []
                    lineBuffer.reserveCapacity(1_024)

                    // Read raw bytes directly (Foundation's `bytes.lines` skips empty lines that delimit SSE frames).
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if byte == 0x0A { // '\n'
                            if lineBuffer.last == 0x0D { // trim '\r'
                                lineBuffer.removeLast()
                            }
                            let line = String(decoding: lineBuffer, as: UTF8.self)
                            lineBuffer.removeAll(keepingCapacity: true)
                            for event in parser.feed(line: line) {
                                continuation.yield(event)
                            }
                        } else if lineBuffer.count < Self.maxSSELineBytes {
                            lineBuffer.append(byte)
                        }
                    }

                    if !lineBuffer.isEmpty {
                        if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
                        let trailing = String(decoding: lineBuffer, as: UTF8.self)
                        for event in parser.feed(line: trailing) {
                            continuation.yield(event)
                        }
                    }
                    for event in parser.finish() {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
                session.invalidateAndCancel()
            }
        }
    }

    private static func readBoundedErrorBody(from bytes: URLSession.AsyncBytes) async throws -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(1_024)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= maxErrorBodyBytes {
                break
            }
        }
        return String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
