import Foundation
import RivetCore

/// Live ephemeral streaming transport for OpenAI Responses, OpenAI Chat Completions
/// (including keyless local Ollama / LM Studio), Anthropic Messages, Gemini SSE,
/// and native AWS Bedrock ConverseStream (`application/vnd.amazon.eventstream`).
///
/// Uses `URLSessionConfiguration.ephemeral` (zero disk cache / zero cookies), enforces
/// `RedirectCredentialPolicy` and `EndpointURLValidator`, respects `networkOptOut`,
/// tracks rate-limit cooldowns via `ModelCooldownCircuitBreaker`, and applies WAIT-vs-STOP
/// zero-delta retries honoring `retry-after-ms` / `Retry-After` up to 60s.
public struct BYOKStreamingClient: Sendable {
    private static let maxSSELineBytes: Int = 1_048_576
    private static let maxErrorBodyBytes: Int = 16_384

    public let networkOptOut: Bool
    public let allowLoopbackWhenOptedOut: Bool
    public let requestTimeoutSeconds: TimeInterval
    public let cooldownBreaker: ModelCooldownCircuitBreaker

    public init(
        networkOptOut: Bool = false,
        allowLoopbackWhenOptedOut: Bool = true,
        requestTimeoutSeconds: TimeInterval = 120,
        cooldownBreaker: ModelCooldownCircuitBreaker = .shared
    ) {
        self.networkOptOut = networkOptOut
        self.allowLoopbackWhenOptedOut = allowLoopbackWhenOptedOut
        self.requestTimeoutSeconds = max(5, requestTimeoutSeconds)
        self.cooldownBreaker = cooldownBreaker
    }

    /// Enforces offline / `networkOptOut` policy BEFORE creating any `URLSession`.
    public func validateNetworkPolicy(for url: URL) throws {
        if networkOptOut {
            let allowedLocal = allowLoopbackWhenOptedOut && EndpointURLValidator.isLoopback(url)
            if !allowedLocal {
                throw BYOKStreamingError.networkOptOutBlocked(url: url.absoluteString)
            }
        }
    }

    /// Convenience entrypoint streaming directly from a `ProviderProfile` and `HostPinnedCredentialStore`.
    public func stream(
        payload: OutgoingContextPayload,
        profile: ProviderProfile,
        credentialStore: HostPinnedCredentialStore?,
        options: ProviderRequestOptions? = nil
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error> {
        let deployment = try profile.resolvedDeployment()
        let effectiveOptions = options ?? profile.makeRequestOptions()
        var apiKey: String?
        var awsCreds: AWSSigV4Credentials?

        if profile.authMode == .awsSigV4 {
            awsCreds = try credentialStore?.loadAWSSigV4(
                for: profile,
                targetURL: deployment.endpointURL,
                networkOptOut: networkOptOut
            )
        } else if profile.authMode != .none {
            apiKey = try credentialStore?.loadProfileAPIKey(
                for: profile,
                targetURL: deployment.endpointURL,
                networkOptOut: networkOptOut
            )
        }

        return try stream(
            payload: payload,
            deployment: deployment,
            apiKey: apiKey,
            options: effectiveOptions,
            awsCredentials: awsCreds
        )
    }

    /// Builds a redacted BYOK wire request and streams live events as `StreamProtocolEvent`s.
    public func stream(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions = ProviderRequestOptions(),
        awsCredentials: AWSSigV4Credentials? = nil
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error> {
        let wire = try BYOKWirePayloadBuilder.buildWireRequest(
            payload: payload,
            deployment: deployment,
            apiKey: apiKey,
            options: options,
            awsCredentials: awsCredentials
        )
        return try stream(wireRequest: wire, awsCredentials: awsCredentials)
    }

    /// Streams live events from a prebuilt `BuiltBYOKWireRequest` over an ephemeral `URLSession`.
    public func stream(
        wireRequest: BuiltBYOKWireRequest,
        awsCredentials: AWSSigV4Credentials? = nil
    ) throws -> AsyncThrowingStream<StreamProtocolEvent, Error> {
        let built = wireRequest.request
        let proto = built.deployment.streamingProtocol
        switch proto {
        case .openAIResponsesSSE, .openAIChatCompletionsSSE, .anthropicMessagesSSE,
             .geminiGenerateContentSSE, .bedrockConverseEventStream:
            break
        case .appleFoundationModels:
            throw BYOKStreamingError.unsupportedProtocol(proto)
        }

        // Hard-throw BEFORE touching URLSession when networkOptOut or URL validation blocks this destination.
        try validateNetworkPolicy(for: built.url)
        try EndpointURLValidator.validate(built.url)

        let timeout = requestTimeoutSeconds
        let breaker = cooldownBreaker
        let cooldownKey = ModelCooldownCircuitBreaker.cooldownKey(
            provider: built.deployment.provider.rawValue,
            modelID: built.deployment.exactModel
        )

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
                    try await Self.runRetryingStream(
                        session: session,
                        wireRequest: wireRequest,
                        proto: proto,
                        timeout: timeout,
                        awsCredentials: awsCredentials,
                        breaker: breaker,
                        cooldownKey: cooldownKey,
                        continuation: continuation
                    )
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

    // MARK: - WAIT-vs-STOP Zero-Delta Retry Loop & Protocol Readers

    private static func runRetryingStream(
        session: URLSession,
        wireRequest: BuiltBYOKWireRequest,
        proto: StreamingProtocol,
        timeout: TimeInterval,
        awsCredentials: AWSSigV4Credentials?,
        breaker: ModelCooldownCircuitBreaker,
        cooldownKey: String,
        continuation: AsyncThrowingStream<StreamProtocolEvent, Error>.Continuation
    ) async throws {
        let built = wireRequest.request
        var retryAttempt = 0

        while true {
            try Task.checkCancellation()
            var emittedVisibleDelta = false

            do {
                var urlRequest = URLRequest(url: built.url)
                urlRequest.httpMethod = built.httpMethod
                urlRequest.httpBody = built.bodyJSON
                urlRequest.timeoutInterval = timeout
                for (header, value) in built.headers {
                    urlRequest.setValue(value, forHTTPHeaderField: header)
                }
                if urlRequest.value(forHTTPHeaderField: "Accept") == nil {
                    let accept = (proto == .bedrockConverseEventStream)
                        ? "application/vnd.amazon.eventstream"
                        : "text/event-stream"
                    urlRequest.setValue(accept, forHTTPHeaderField: "Accept")
                }

                // Re-sign AWS SigV4 with a fresh timestamp on every attempt (including retries).
                if proto == .bedrockConverseEventStream, let awsCredentials {
                    let region = try ProviderEndpointURLBuilder.validateAWSRegion(built.deployment.region ?? "us-east-1")
                    let wirePath = URLComponents(url: built.url, resolvingAgainstBaseURL: false)?.percentEncodedPath
                    try AWSSigV4Signer.sign(
                        request: &urlRequest,
                        wirePercentEncodedPath: wirePath,
                        body: built.bodyJSON,
                        region: region,
                        service: "bedrock",
                        credentials: awsCredentials
                    )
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
                    let rawErrorText = try await readBoundedErrorBody(from: bytes)
                    let message = BYOKErrorSanitizer.formatHTTPError(
                        statusCode: httpResponse.statusCode,
                        rawBody: rawErrorText,
                        headers: httpResponse.allHeaderFields
                    )
                    let isQuota = httpResponse.statusCode == 429

                    if BYOKRetryPolicy.retryableStatusCodes.contains(httpResponse.statusCode) {
                        switch BYOKRetryPolicy.evaluateWaitDecision(for: httpResponse) {
                        case .stopImmediately(let longMessage, let retryAfter):
                            if isQuota {
                                await breaker.markRateLimited(key: cooldownKey, duration: retryAfter)
                            }
                            continuation.yield(.failed(
                                messageID: "http-\(httpResponse.statusCode)",
                                code: "http_\(httpResponse.statusCode)",
                                message: longMessage,
                                isQuotaError: isQuota
                            ))
                            return
                        case .wait(let suggestedDelay):
                            if isQuota {
                                await breaker.markRateLimited(key: cooldownKey, duration: suggestedDelay ?? 60)
                            }
                            if !emittedVisibleDelta && retryAttempt < BYOKRetryPolicy.maxZeroDeltaRetries {
                                retryAttempt += 1
                                let delay = suggestedDelay ?? BYOKRetryPolicy.exponentialBackoff(attempt: retryAttempt - 1)
                                let reason = BYOKRetryPolicy.reasonDescription(forStatusCode: httpResponse.statusCode)
                                continuation.yield(.retryStatus(attempt: retryAttempt, delaySeconds: delay, reason: reason))
                                try await Task.sleep(for: .seconds(delay))
                                continue
                            }
                        }
                    }

                    continuation.yield(.failed(
                        messageID: "http-\(httpResponse.statusCode)",
                        code: "http_\(httpResponse.statusCode)",
                        message: message,
                        isQuotaError: isQuota
                    ))
                    return
                }

                if proto == .bedrockConverseEventStream {
                    try await readBedrockEventStream(
                        bytes: bytes,
                        toolNameMap: wireRequest.toolNameMap,
                        emittedVisibleDelta: &emittedVisibleDelta,
                        continuation: continuation
                    )
                } else {
                    try await readSSEStream(
                        bytes: bytes,
                        proto: proto,
                        toolNameMap: wireRequest.toolNameMap,
                        emittedVisibleDelta: &emittedVisibleDelta,
                        continuation: continuation
                    )
                }
                return
            } catch let urlError as URLError {
                if urlError.code == .cancelled {
                    throw CancellationError()
                }
                if !emittedVisibleDelta,
                   retryAttempt < BYOKRetryPolicy.maxZeroDeltaRetries,
                   BYOKRetryPolicy.retryableURLErrorCodes.contains(urlError.code) {
                    retryAttempt += 1
                    let delay = BYOKRetryPolicy.exponentialBackoff(attempt: retryAttempt - 1)
                    let reason = BYOKRetryPolicy.reasonDescription(for: urlError)
                    continuation.yield(.retryStatus(attempt: retryAttempt, delaySeconds: delay, reason: reason))
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }
                throw urlError
            }
        }
    }

    private static func readSSEStream(
        bytes: URLSession.AsyncBytes,
        proto: StreamingProtocol,
        toolNameMap: [String: String],
        emittedVisibleDelta: inout Bool,
        continuation: AsyncThrowingStream<StreamProtocolEvent, Error>.Continuation
    ) async throws {
        var parser = BYOKSSEProtocolParser(streamingProtocol: proto, toolNameMap: toolNameMap)
        var lineBuffer: [UInt8] = []
        lineBuffer.reserveCapacity(1_024)

        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
                let line = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                for event in parser.feed(line: line) {
                    if isVisibleDelta(event) { emittedVisibleDelta = true }
                    continuation.yield(event)
                }
            } else if lineBuffer.count < maxSSELineBytes {
                lineBuffer.append(byte)
            }
        }
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
            let trailing = String(decoding: lineBuffer, as: UTF8.self)
            for event in parser.feed(line: trailing) {
                if isVisibleDelta(event) { emittedVisibleDelta = true }
                continuation.yield(event)
            }
        }
        for event in parser.finish() {
            if isVisibleDelta(event) { emittedVisibleDelta = true }
            continuation.yield(event)
        }
    }

    private static func readBedrockEventStream(
        bytes: URLSession.AsyncBytes,
        toolNameMap: [String: String],
        emittedVisibleDelta: inout Bool,
        continuation: AsyncThrowingStream<StreamProtocolEvent, Error>.Continuation
    ) async throws {
        var decoder = BedrockEventStreamDecoder()
        var mapper = BedrockConverseStreamMapper(toolNameMap: toolNameMap)

        for try await byte in bytes {
            try Task.checkCancellation()
            if let frame = try decoder.append(byte) {
                for event in mapper.map(frame: frame) {
                    if isVisibleDelta(event) { emittedVisibleDelta = true }
                    continuation.yield(event)
                }
            }
        }
        if !mapper.sawMessageStop {
            try decoder.finish()
        }
    }

    private static func isVisibleDelta(_ event: StreamProtocolEvent) -> Bool {
        switch event {
        case .textDelta, .reasoningSummaryDelta, .toolCallDelta, .toolCallFinal:
            return true
        case .opaqueContinuation, .toolResultMatched, .usage, .retryStatus, .completed, .failed, .disconnected:
            return false
        }
    }

    private static func readBoundedErrorBody(from bytes: URLSession.AsyncBytes) async throws -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(1_024)
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= maxErrorBodyBytes { break }
        }
        return String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
