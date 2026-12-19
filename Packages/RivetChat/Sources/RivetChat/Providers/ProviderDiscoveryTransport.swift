import Foundation
import RivetCore

/// Probe fallback, ephemeral HTTP execution, and credential resolution helpers for `ProviderDiscoveryClient`.
extension ProviderDiscoveryClient {
    func probeMinimalNonStreaming(
        profile: ProviderProfile,
        credentialStore: HostPinnedCredentialStore?,
        override: ProviderCredentialOverride?
    ) async throws {
        let modelID = profile.selectedModelID.isEmpty ? profile.preset.defaultModelID : profile.selectedModelID
        let proto = profile.effectiveStreamingProtocol

        if proto == .bedrockConverseEventStream || profile.preset == .awsBedrock {
            let region = try ProviderEndpointURLBuilder.validateAWSRegion(profile.normalizedAWSRegion)
            let (url, wirePath) = try ProviderEndpointURLBuilder.resolveBedrockConverseURL(region: region, modelID: modelID)
            let auth = try resolveAuth(for: profile, store: credentialStore, override: override, targetURL: url)
            let body: [String: Any] = [
                "messages": [["role": "user", "content": [["text": "Hi"]]]],
                "inferenceConfig": ["maxTokens": 16]
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            _ = try await performRequest(url: url, method: "POST", body: bodyData, profile: profile, auth: auth, region: region, wirePath: wirePath)
            return
        }

        let (baseURL, _) = try EndpointURLValidator.validate(profile.baseURLString)
        let auth = try resolveAuth(for: profile, store: credentialStore, override: override, targetURL: baseURL)

        let url: URL
        let body: [String: Any]
        switch proto {
        case .anthropicMessagesSSE:
            url = ProviderEndpointURLBuilder.resolveAnthropicMessagesURL(baseURL: baseURL)
            body = ["model": modelID, "max_tokens": 16, "stream": false, "messages": [["role": "user", "content": [["type": "text", "text": "Hi"]]]]]
        case .geminiGenerateContentSSE:
            url = try ProviderEndpointURLBuilder.resolveGeminiGenerateURL(baseURL: baseURL, modelID: modelID)
            body = ["contents": [["role": "user", "parts": [["text": "Hi"]]]], "generationConfig": ["maxOutputTokens": 1]]
        case .openAIResponsesSSE:
            url = ProviderEndpointURLBuilder.resolveOpenAIResponsesURL(baseURL: baseURL, preset: profile.preset, azureAPIVersion: profile.azureAPIVersion)
            body = ["model": modelID, "stream": false, "store": false, "max_output_tokens": 16, "input": "Hi"]
        default:
            url = ProviderEndpointURLBuilder.resolveOpenAIChatURL(baseURL: baseURL, preset: profile.preset, azureAPIVersion: profile.azureAPIVersion)
            body = ["model": modelID, "stream": false, "max_completion_tokens": 16, "messages": [["role": "user", "content": "Hi"]]]
        }

        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        _ = try await performRequest(url: url, method: "POST", body: bodyData, profile: profile, auth: auth, region: nil, wirePath: nil)
    }

    func performRequest(
        url: URL,
        method: String,
        body: Data?,
        profile: ProviderProfile,
        auth: ResolvedDiscoveryAuth,
        region: String?,
        wirePath: String?
    ) async throws -> Data {
        try EndpointURLValidator.validate(url)
        if networkOptOut && !(allowLoopbackWhenOptedOut && EndpointURLValidator.isLoopback(url)) {
            throw BYOKStreamingError.networkOptOutBlocked(url: url.absoluteString)
        }

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeoutSeconds

        let redirectGuard = BYOKRedirectGuardDelegate(originalURL: url)
        let session = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if profile.effectiveStreamingProtocol == .anthropicMessagesSSE {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        for (name, value) in profile.sanitizedExtraHeaders() {
            request.setValue(value, forHTTPHeaderField: name)
        }

        switch auth {
        case .none:
            break
        case .bearer(let token):
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .xAPIKey(let key):
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .customHeader(let name, let value):
            request.setValue(value, forHTTPHeaderField: name)
        case .awsSigV4(let creds):
            let validRegion = try ProviderEndpointURLBuilder.validateAWSRegion(region ?? profile.normalizedAWSRegion)
            try AWSSigV4Signer.sign(
                request: &request,
                wirePercentEncodedPath: wirePath,
                body: body ?? Data(),
                region: validRegion,
                service: "bedrock",
                credentials: creds
            )
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BYOKStreamingError.invalidResponse(reason: "Expected HTTPURLResponse.")
        }
        if (300...399).contains(http.statusCode) {
            throw BYOKStreamingError.redirectBlocked(from: url.absoluteString, to: http.value(forHTTPHeaderField: "Location") ?? "<unknown>")
        }
        guard (200...299).contains(http.statusCode) else {
            let rawBody = String(decoding: data.prefix(16_384), as: UTF8.self)
            let formatted = BYOKErrorSanitizer.formatHTTPError(statusCode: http.statusCode, rawBody: rawBody, headers: http.allHeaderFields)
            throw BYOKStreamingError.httpError(statusCode: http.statusCode, message: formatted)
        }
        return data
    }

    func resolveAuth(
        for profile: ProviderProfile,
        store: HostPinnedCredentialStore?,
        override: ProviderCredentialOverride?,
        targetURL: URL
    ) throws -> ResolvedDiscoveryAuth {
        let mode = override?.authMode ?? profile.authMode
        switch mode {
        case .none:
            return .none
        case .awsSigV4:
            if let creds = override?.awsCredentials {
                return .awsSigV4(creds)
            }
            if let stored = try store?.loadAWSSigV4(for: profile, targetURL: targetURL, networkOptOut: networkOptOut) {
                return .awsSigV4(stored)
            }
            throw RivetChatError.missingAPIKey(provider: .awsBedrock, host: targetURL.host?.lowercased() ?? "bedrock")
        case .bearer, .xAPIKey, .customHeader:
            let secret: String?
            if let overrideKey = override?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !overrideKey.isEmpty {
                secret = overrideKey
            } else {
                secret = try store?.loadProfileAPIKey(for: profile, targetURL: targetURL, networkOptOut: networkOptOut)
            }
            guard let secret, !secret.isEmpty else {
                if EndpointURLValidator.isLocalNetworkEndpoint(targetURL) && profile.preset.allowsKeylessLocal {
                    return .none
                }
                throw RivetChatError.missingAPIKey(provider: profile.preset.mappedProviderID, host: targetURL.host?.lowercased() ?? "<unknown>")
            }
            switch mode {
            case .bearer: return .bearer(secret)
            case .xAPIKey: return .xAPIKey(secret)
            case .customHeader:
                let headerName = ProviderExtraHeader.sanitizeHeaderName(
                    override?.customAuthHeaderName ?? profile.customAuthHeaderName,
                    fallback: profile.preset.defaultCustomAuthHeaderName
                )
                return .customHeader(name: headerName, value: secret)
            case .none, .awsSigV4:
                return .none
            }
        }
    }

    func applyOverride(_ override: ProviderCredentialOverride?, to profile: ProviderProfile) -> ProviderProfile {
        guard let override else { return profile }
        var copy = profile
        if let base = override.baseURLString?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            copy.baseURLString = base
        }
        if let mode = override.authMode { copy.authMode = mode }
        if let header = override.customAuthHeaderName?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty {
            copy.customAuthHeaderName = header
        }
        if let region = override.awsRegion?.trimmingCharacters(in: .whitespacesAndNewlines), !region.isEmpty {
            copy.awsRegion = region
        }
        return copy
    }
}
