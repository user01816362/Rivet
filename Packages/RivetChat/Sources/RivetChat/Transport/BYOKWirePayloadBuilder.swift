import Foundation
import RivetCore

/// Prepared BYOK wire request accompanied by its bijective wire-to-original tool name map,
/// secret redaction count, and keyless-local endpoint classification.
public struct BuiltBYOKWireRequest: Codable, Hashable, Sendable {
    public let request: BuiltProviderRequest
    public let toolNameMap: [String: String]
    public let redactionCount: Int
    public let isKeylessLocal: Bool

    public init(
        request: BuiltProviderRequest,
        toolNameMap: [String: String],
        redactionCount: Int,
        isKeylessLocal: Bool
    ) {
        self.request = request
        self.toolNameMap = toolNameMap
        self.redactionCount = redactionCount
        self.isKeylessLocal = isKeylessLocal
    }
}

/// Wire payload serializer for live BYOK and local Ollama / LM Studio providers.
/// Handles bijective `.` <-> `__` tool-name encoding, OpenAI strict nullable optional parameters,
/// orphan `.tool` turn flattening, keyless local endpoint detection, and remote secret redaction.
public enum BYOKWirePayloadBuilder {
    // MARK: - Bijective Dotted Tool-Name Codec (`.` <-> `__`)

    /// Bijectively encodes dotted Rivet tool names (such as `analysis.inspect_macho`) into
    /// provider-safe wire identifiers (`analysis__inspect_macho`) matching `^[A-Za-z0-9_-]+$`.
    public static func encodeToolName(_ name: String) -> String {
        var encoded = name
        encoded = encoded.replacingOccurrences(of: "_r5f", with: "_r5f0")
        encoded = encoded.replacingOccurrences(of: "__", with: "_r5f2")
        encoded = encoded.replacingOccurrences(of: "_.", with: "_r5f1")
        encoded = encoded.replacingOccurrences(of: ".", with: "__")
        return encoded
    }

    /// Exact inverse of `encodeToolName(_:)`, restoring dotted Rivet tool names from wire names.
    public static func decodeToolName(_ wireName: String) -> String {
        var decoded = wireName
        decoded = decoded.replacingOccurrences(of: "__", with: ".")
        decoded = decoded.replacingOccurrences(of: "_r5f1", with: "_.")
        decoded = decoded.replacingOccurrences(of: "_r5f2", with: "__")
        decoded = decoded.replacingOccurrences(of: "_r5f0", with: "_r5f")
        return decoded
    }

    // MARK: - Local / Keyless Endpoint Detection

    /// Returns `true` iff `url` targets an HTTP(S) loopback host (`127.0.0.1`, `localhost`, or `[::1]`).
    public static func isLoopbackEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = stripIPv6Brackets(rawHost)
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Returns `true` for keyless local model servers (Ollama, LM Studio, vLLM) on loopback,
    /// RFC1918 private IPv4 ranges (`10/8`, `172.16/12`, `192.168/16`), or mDNS `.local` hosts.
    public static func isKeylessLocalEndpoint(_ url: URL) -> Bool {
        if isLoopbackEndpoint(url) {
            return true
        }
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.lowercased(),
              !rawHost.isEmpty else {
            return false
        }
        let host = stripIPv6Brackets(rawHost)
        if host.hasSuffix(".local") && host.count > 6 && !host.contains("..") {
            return true
        }
        return isRFC1918IPv4(host)
    }

    // MARK: - OpenAI Strict Nullable Parameter Normalization

    /// Recursively transforms a JSON Schema object into OpenAI strict-mode form:
    /// sets `additionalProperties = false`, lists every property in `required`, and marks
    /// originally optional properties nullable (e.g. `"type": ["string", "null"]`).
    public static func normalizeOpenAIStrictParameters(_ schema: [String: Any]) -> [String: Any] {
        BYOKToolSchemaNormalizer.normalizeOpenAIStrictParameters(schema)
    }

    // MARK: - Orphan `.tool` Turn Flattening

    /// Flattens any `.tool` message or tool result whose `callID` has no matching preceding
    /// assistant `toolCall` into readable user context text so providers never reject orphan tool turns.
    public static func flattenOrphanToolTurns(
        _ messages: [OutgoingContextMessage]
    ) -> [OutgoingContextMessage] {
        var declaredCallIDs: Set<String> = []
        var flattened: [OutgoingContextMessage] = []
        flattened.reserveCapacity(messages.count)

        for msg in messages {
            for call in msg.toolCalls {
                declaredCallIDs.insert(call.callID)
            }

            if msg.toolResults.isEmpty {
                if msg.role == .tool {
                    let fallback = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !fallback.isEmpty {
                        flattened.append(OutgoingContextMessage(
                            sourceMessageID: msg.sourceMessageID,
                            role: .user,
                            content: "[Tool output]: \(fallback)",
                            attachments: msg.attachments
                        ))
                    }
                } else {
                    flattened.append(msg)
                }
                continue
            }

            let matched = msg.toolResults.filter { declaredCallIDs.contains($0.callID) }
            let orphans = msg.toolResults.filter { !declaredCallIDs.contains($0.callID) }

            if orphans.isEmpty {
                flattened.append(msg)
                continue
            }

            let orphanNotes = orphans.map { res in
                let status = res.isError ? " (error)" : ""
                return "[Tool output (\(res.toolName))\(status): \(res.output)]"
            }.joined(separator: "\n")

            if !matched.isEmpty {
                flattened.append(OutgoingContextMessage(
                    sourceMessageID: msg.sourceMessageID,
                    role: msg.role,
                    content: msg.content,
                    attachments: msg.attachments,
                    toolCalls: msg.toolCalls,
                    toolResults: matched,
                    opaqueContinuationItems: msg.opaqueContinuationItems
                ))
            }
            let combinedText = (msg.role != .tool && !msg.content.isEmpty)
                ? "\(msg.content)\n\(orphanNotes)"
                : orphanNotes
            flattened.append(OutgoingContextMessage(
                sourceMessageID: msg.sourceMessageID,
                role: .user,
                content: combinedText,
                attachments: matched.isEmpty ? msg.attachments : []
            ))
        }

        return flattened
    }

    // MARK: - Complete Wire Request Builder

    /// Builds a redacted, tool-name-encoded, orphan-safe HTTP streaming request for OpenAI Responses,
    /// OpenAI Chat Completions (including Ollama / LM Studio), Anthropic Messages, or Gemini SSE.
    public static func buildWireRequest(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        apiKey: String?,
        options: ProviderRequestOptions = ProviderRequestOptions()
    ) throws -> BuiltBYOKWireRequest {
        if case .overflowRequiresUserAction(let est, let limit, let suggestion) = payload.status {
            throw RivetChatError.contextOverflowRequiresAction(
                estimatedTokens: est,
                limitTokens: limit,
                suggestion: suggestion
            )
        }
        if payload.requiresUploadReconfirmation && !options.uploadConfirmed {
            throw RivetChatError.uploadReconfirmationRequired(provider: deployment.provider)
        }
        guard let baseURL = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }

        let isKeylessLocal = isKeylessLocalEndpoint(baseURL)
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (trimmedKey?.isEmpty == false) ? trimmedKey : nil

        if effectiveKey != nil {
            guard RedirectCredentialPolicy.isSecureOrLoopback(baseURL) else {
                throw RivetChatError.insecureEndpointScheme(url: baseURL.absoluteString)
            }
        } else if !isKeylessLocal {
            throw RivetChatError.missingAPIKey(
                provider: deployment.provider,
                host: baseURL.host?.lowercased() ?? "<unknown>"
            )
        }

        let shouldRedact = !deployment.isLocal && !isKeylessLocal
        let (preparedPayload, redactionCount, messageToolMap) = preparePayload(
            payload,
            redactSecrets: shouldRedact
        )
        let (encodedSchemas, schemaToolMap) = BYOKToolSchemaNormalizer.encodeToolSchemas(
            options.toolSchemasJSON,
            for: deployment.streamingProtocol
        )
        var toolNameMap = messageToolMap
        for (wire, original) in schemaToolMap {
            toolNameMap[wire] = original
        }

        let wireOptions = ProviderRequestOptions(
            reasoningEffort: options.reasoningEffort,
            maxOutputTokens: options.maxOutputTokens,
            anthropicThinking: options.anthropicThinking,
            geminiThinking: options.geminiThinking,
            uploadConfirmed: options.uploadConfirmed,
            toolSchemasJSON: encodedSchemas
        )

        var built = try ProviderRequestBuilder.buildRequest(
            payload: preparedPayload,
            deployment: deployment,
            apiKey: effectiveKey,
            options: wireOptions
        )

        if deployment.streamingProtocol == .geminiGenerateContentSSE {
            built = try BYOKToolSchemaNormalizer.finalizeGeminiStreamingRequest(
                built,
                encodedToolSchemas: encodedSchemas,
                supportsTools: deployment.supportsTools
            )
        }

        return BuiltBYOKWireRequest(
            request: built,
            toolNameMap: toolNameMap,
            redactionCount: redactionCount,
            isKeylessLocal: isKeylessLocal
        )
    }

    // MARK: - Private Helpers

    private static func preparePayload(
        _ payload: OutgoingContextPayload,
        redactSecrets: Bool
    ) -> (payload: OutgoingContextPayload, redactionCount: Int, toolMap: [String: String]) {
        var totalRedactions = 0
        func sanitize(_ text: String) -> String {
            guard redactSecrets else { return text }
            let result = SecretRedactor.redact(text)
            totalRedactions += result.redactionCount
            return result.redacted
        }

        let flattened = flattenOrphanToolTurns(payload.messages)
        var toolMap: [String: String] = [:]

        let sanitizedMessages: [OutgoingContextMessage] = flattened.map { msg in
            let encodedCalls = msg.toolCalls.map { call -> ToolCallRecord in
                let wire = encodeToolName(call.name)
                toolMap[wire] = call.name
                return ToolCallRecord(
                    callID: call.callID,
                    name: wire,
                    argumentsJSON: sanitize(call.argumentsJSON)
                )
            }
            let encodedResults = msg.toolResults.map { res -> ToolResultRecord in
                let wire = encodeToolName(res.toolName)
                toolMap[wire] = res.toolName
                return ToolResultRecord(
                    callID: res.callID,
                    toolName: wire,
                    output: sanitize(res.output),
                    isError: res.isError,
                    evidenceID: res.evidenceID
                )
            }
            return OutgoingContextMessage(
                sourceMessageID: msg.sourceMessageID,
                role: msg.role,
                content: sanitize(msg.content),
                attachments: msg.attachments,
                toolCalls: encodedCalls,
                toolResults: encodedResults,
                opaqueContinuationItems: msg.opaqueContinuationItems
            )
        }

        let updated = OutgoingContextPayload(
            targetProvider: payload.targetProvider,
            modelID: payload.modelID,
            systemInstructions: sanitize(payload.systemInstructions),
            messages: sanitizedMessages,
            breakdown: payload.breakdown,
            usage: payload.usage,
            retainedReport: payload.retainedReport,
            status: payload.status,
            redactionCount: payload.redactionCount + totalRedactions,
            requiresUploadReconfirmation: payload.requiresUploadReconfirmation,
            invalidatedAuthorizationIDs: payload.invalidatedAuthorizationIDs,
            sideEffectsRetried: payload.sideEffectsRetried
        )
        return (updated, totalRedactions, toolMap)
    }

    private static func stripIPv6Brackets(_ host: String) -> String {
        if host.hasPrefix("[") && host.hasSuffix("]") && host.count >= 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    private static func isRFC1918IPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), let value = Int(part), (0...255).contains(value) else {
                return false
            }
            octets.append(value)
        }
        if octets[0] == 10 { return true }
        if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
        if octets[0] == 192 && octets[1] == 168 { return true }
        return false
    }
}
