import Foundation
import RivetCore

/// Live model discovery and connection-testing client across all 14 `ProviderPreset`s,
/// supporting unsaved `ProviderCredentialOverride`s, 5-minute disk caching, OpenRouter key verification,
/// AWS Bedrock Control Plane listing, Ollama/LM Studio discovery, and minimal chat/Converse fallback probes.
public struct ProviderDiscoveryClient: Sendable {
    public let networkOptOut: Bool
    public let allowLoopbackWhenOptedOut: Bool
    public let cache: ProviderModelCache?
    public let timeoutSeconds: TimeInterval

    public init(
        networkOptOut: Bool = false,
        allowLoopbackWhenOptedOut: Bool = true,
        cache: ProviderModelCache? = nil,
        timeoutSeconds: TimeInterval = 30
    ) {
        self.networkOptOut = networkOptOut
        self.allowLoopbackWhenOptedOut = allowLoopbackWhenOptedOut
        self.cache = cache
        self.timeoutSeconds = max(5, timeoutSeconds)
    }

    /// Discovers available chat models for `profile`, honoring the 5-minute `ProviderModelCache`
    /// unless `forceRefresh == true` or an unsaved `override` is supplied.
    public func discoverModels(
        for profile: ProviderProfile,
        credentialStore: HostPinnedCredentialStore? = nil,
        override: ProviderCredentialOverride? = nil,
        forceRefresh: Bool = false
    ) async throws -> [DiscoveredModel] {
        try Task.checkCancellation()
        let effective = applyOverride(override, to: profile)
        let cacheKey = ProviderModelCache.cacheKey(for: effective)

        if !forceRefresh, override == nil, let cache,
           let cached = await cache.cachedModels(for: cacheKey) {
            return cached
        }

        let models = try await fetchModelsLive(
            profile: effective,
            credentialStore: credentialStore,
            override: override
        )
        if override == nil, let cache, !models.isEmpty {
            await cache.store(models: models, for: cacheKey)
        }
        return models
    }

    /// Tests live connectivity for `profile` (with optional unsaved `override`).
    /// Falls back to a minimal non-streaming chat / Converse probe on HTTP `403`, `404`, `405`, or `501`.
    public func testConnection(
        for profile: ProviderProfile,
        credentialStore: HostPinnedCredentialStore? = nil,
        override: ProviderCredentialOverride? = nil
    ) async -> ProviderConnectionTestResult {
        let startedAt = Date()
        func elapsedMs() -> Int {
            max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))
        }

        let effective = applyOverride(override, to: profile)
        if effective.preset == .appleOnDevice || effective.effectiveStreamingProtocol == .appleFoundationModels {
            switch AppleOnDeviceAvailability.currentStatus() {
            case .available(let desc):
                return ProviderConnectionTestResult(
                    isSuccess: true,
                    latencyMs: elapsedMs(),
                    models: [DiscoveredModel(id: effective.preset.defaultModelID, displayName: desc, isLoadedLocally: true)],
                    message: desc
                )
            case .unavailable(let reason, _):
                return ProviderConnectionTestResult(isSuccess: false, latencyMs: elapsedMs(), message: reason)
            }
        }

        do {
            if effective.preset == .openRouter {
                let (baseURL, _) = try EndpointURLValidator.validate(effective.baseURLString)
                let keyURL = ProviderEndpointURLBuilder.resolveOpenRouterKeyURL(baseURL: baseURL)
                let auth = try resolveAuth(for: effective, store: credentialStore, override: override, targetURL: keyURL)
                _ = try await performRequest(url: keyURL, method: "GET", body: nil, profile: effective, auth: auth, region: nil, wirePath: nil)
                let models = (try? await fetchModelsLive(profile: effective, credentialStore: credentialStore, override: override)) ?? []
                return ProviderConnectionTestResult(
                    isSuccess: true,
                    latencyMs: elapsedMs(),
                    models: models,
                    message: models.isEmpty
                        ? "Connected to OpenRouter (API key verified)."
                        : "Connected to OpenRouter (\(models.count) models available)."
                )
            }

            if effective.preset == .azureOpenAI,
               let baseURL = URL(string: effective.baseURLString),
               ProviderEndpointURLBuilder.isLegacyAzureDeploymentURL(baseURL) {
                try await probeMinimalNonStreaming(profile: effective, credentialStore: credentialStore, override: override)
                return ProviderConnectionTestResult(
                    isSuccess: true,
                    latencyMs: elapsedMs(),
                    usedProbeFallback: true,
                    message: "Connected to Azure OpenAI deployment."
                )
            }

            let models = try await fetchModelsLive(
                profile: effective,
                credentialStore: credentialStore,
                override: override
            )
            if override == nil, let cache, !models.isEmpty {
                await cache.store(models: models, for: ProviderModelCache.cacheKey(for: effective))
            }
            let msg = models.isEmpty
                ? "Connected to \(effective.displayName)."
                : "Connected to \(effective.displayName) (\(models.count) models available)."
            return ProviderConnectionTestResult(
                isSuccess: true,
                latencyMs: elapsedMs(),
                models: models,
                message: msg
            )
        } catch let error as BYOKStreamingError {
            if case .httpError(let code, _) = error, [403, 404, 405, 501].contains(code) {
                do {
                    try await probeMinimalNonStreaming(profile: effective, credentialStore: credentialStore, override: override)
                    return ProviderConnectionTestResult(
                        isSuccess: true,
                        latencyMs: elapsedMs(),
                        usedProbeFallback: true,
                        message: "Connected to \(effective.displayName) via minimal probe (model list returned HTTP \(code))."
                    )
                } catch {
                    return ProviderConnectionTestResult(
                        isSuccess: false,
                        latencyMs: elapsedMs(),
                        usedProbeFallback: true,
                        message: SecretRedactor.redact(error.localizedDescription).redacted
                    )
                }
            }
            return ProviderConnectionTestResult(
                isSuccess: false,
                latencyMs: elapsedMs(),
                message: SecretRedactor.redact(error.localizedDescription).redacted
            )
        } catch {
            return ProviderConnectionTestResult(
                isSuccess: false,
                latencyMs: elapsedMs(),
                message: SecretRedactor.redact(error.localizedDescription).redacted
            )
        }
    }

    // MARK: - Live Discovery Dispatch

    enum ResolvedDiscoveryAuth: Sendable {
        case none
        case bearer(String)
        case xAPIKey(String)
        case customHeader(name: String, value: String)
        case awsSigV4(AWSSigV4Credentials)
    }

    func fetchModelsLive(
        profile: ProviderProfile,
        credentialStore: HostPinnedCredentialStore?,
        override: ProviderCredentialOverride?
    ) async throws -> [DiscoveredModel] {
        let proto = profile.effectiveStreamingProtocol
        if proto == .appleFoundationModels || profile.preset == .appleOnDevice {
            return [DiscoveredModel(id: profile.preset.defaultModelID, displayName: "Apple Foundation Models", isLoadedLocally: true)]
        }
        if proto == .bedrockConverseEventStream || profile.preset == .awsBedrock {
            return try await fetchBedrockControlPlaneModels(profile: profile, store: credentialStore, override: override)
        }

        let (baseURL, _) = try EndpointURLValidator.validate(profile.baseURLString)
        let auth = try resolveAuth(for: profile, store: credentialStore, override: override, targetURL: baseURL)

        switch proto {
        case .anthropicMessagesSSE:
            return try await fetchAnthropicModels(baseURL: baseURL, profile: profile, auth: auth)
        case .geminiGenerateContentSSE:
            return try await fetchGeminiModels(baseURL: baseURL, profile: profile, auth: auth)
        case .openAIChatCompletionsSSE, .openAIResponsesSSE:
            return try await fetchOpenAICompatibleModels(baseURL: baseURL, profile: profile, auth: auth)
        case .bedrockConverseEventStream, .appleFoundationModels:
            return []
        }
    }

    private func fetchAnthropicModels(
        baseURL: URL,
        profile: ProviderProfile,
        auth: ResolvedDiscoveryAuth
    ) async throws -> [DiscoveredModel] {
        var collected: [DiscoveredModel] = []
        var afterID: String?
        var seenCursors: Set<String> = []
        for _ in 0..<5 {
            try Task.checkCancellation()
            let url = ProviderEndpointURLBuilder.resolveAnthropicModelsURL(baseURL: baseURL, limit: 1000, afterID: afterID)
            let data = try await performRequest(url: url, method: "GET", body: nil, profile: profile, auth: auth, region: nil, wirePath: nil)
            let page = ProviderDiscoveryParsers.parseAnthropicModels(data: data)
            collected.append(contentsOf: page.models)
            guard page.hasMore, let next = page.lastID, seenCursors.insert(next).inserted else { break }
            afterID = next
        }
        return ProviderDiscoveryParsers.deduplicate(collected)
    }

    private func fetchGeminiModels(
        baseURL: URL,
        profile: ProviderProfile,
        auth: ResolvedDiscoveryAuth
    ) async throws -> [DiscoveredModel] {
        var collected: [DiscoveredModel] = []
        var pageToken: String?
        var seenTokens: Set<String> = []
        for _ in 0..<5 {
            try Task.checkCancellation()
            let url = ProviderEndpointURLBuilder.resolveGeminiModelsURL(baseURL: baseURL, pageSize: 1000, pageToken: pageToken)
            let data = try await performRequest(url: url, method: "GET", body: nil, profile: profile, auth: auth, region: nil, wirePath: nil)
            let page = ProviderDiscoveryParsers.parseGeminiModels(data: data)
            collected.append(contentsOf: page.models)
            guard let next = page.nextPageToken, seenTokens.insert(next).inserted else { break }
            pageToken = next
        }
        return ProviderDiscoveryParsers.deduplicate(collected)
    }

    private func fetchOpenAICompatibleModels(
        baseURL: URL,
        profile: ProviderProfile,
        auth: ResolvedDiscoveryAuth
    ) async throws -> [DiscoveredModel] {
        if profile.preset == .ollama {
            let tagsURL = ProviderEndpointURLBuilder.resolveOllamaTagsURL(baseURL: baseURL)
            if let data = try? await performRequest(url: tagsURL, method: "GET", body: nil, profile: profile, auth: auth, region: nil, wirePath: nil) {
                let tags = ProviderDiscoveryParsers.parseOllamaTags(data: data)
                if !tags.isEmpty { return tags }
            }
        }
        if profile.preset == .lmStudio {
            let lmURL = ProviderEndpointURLBuilder.resolveLMStudioModelsURL(baseURL: baseURL)
            if let data = try? await performRequest(url: lmURL, method: "GET", body: nil, profile: profile, auth: auth, region: nil, wirePath: nil) {
                let lm = ProviderDiscoveryParsers.parseLMStudioModels(data: data)
                if !lm.isEmpty { return lm }
            }
        }

        let modelsURL = ProviderEndpointURLBuilder.resolveOpenAIModelsURL(
            baseURL: baseURL,
            preset: profile.preset,
            azureAPIVersion: profile.azureAPIVersion
        )
        let data = try await performRequest(url: modelsURL, method: "GET", body: nil, profile: profile, auth: auth, region: nil, wirePath: nil)
        return ProviderDiscoveryParsers.parseOpenAICompatibleModels(data: data, preset: profile.preset)
    }

    private func fetchBedrockControlPlaneModels(
        profile: ProviderProfile,
        store: HostPinnedCredentialStore?,
        override: ProviderCredentialOverride?
    ) async throws -> [DiscoveredModel] {
        let region = try ProviderEndpointURLBuilder.validateAWSRegion(profile.normalizedAWSRegion)
        let controlHost = "bedrock.\(region).amazonaws.com"
        let runtimeEndpoint = try ProviderEndpointURLBuilder.resolveBedrockConverseURL(
            region: region,
            modelID: profile.selectedModelID.isEmpty ? profile.preset.defaultModelID : profile.selectedModelID
        ).url
        let auth = try resolveAuth(for: profile, store: store, override: override, targetURL: runtimeEndpoint)

        var profileModels: [DiscoveredModel] = []
        var foundationModels: [DiscoveredModel] = []
        var firstError: Error?

        do {
            var nextToken: String?
            var seen: Set<String> = []
            for _ in 0..<3 {
                var query: [(String, String)] = [("maxResults", "100")]
                if let nextToken { query.append(("nextToken", nextToken)) }
                let url = try ProviderEndpointURLBuilder.buildBedrockURL(host: controlHost, wirePercentEncodedPath: "/inference-profiles", queryParameters: query)
                let data = try await performRequest(url: url, method: "GET", body: nil, profile: profile, auth: auth, region: region, wirePath: "/inference-profiles")
                let page = ProviderDiscoveryParsers.parseBedrockInferenceProfiles(data: data)
                profileModels.append(contentsOf: page.models)
                guard let token = page.nextToken, seen.insert(token).inserted else { break }
                nextToken = token
            }
        } catch {
            firstError = error
        }

        do {
            let url = try ProviderEndpointURLBuilder.buildBedrockURL(
                host: controlHost,
                wirePercentEncodedPath: "/foundation-models",
                queryParameters: [("byOutputModality", "TEXT")]
            )
            let data = try await performRequest(url: url, method: "GET", body: nil, profile: profile, auth: auth, region: region, wirePath: "/foundation-models")
            foundationModels = ProviderDiscoveryParsers.parseBedrockFoundationModels(data: data)
        } catch {
            if firstError == nil { firstError = error }
        }

        let merged = ProviderDiscoveryParsers.deduplicate(profileModels + foundationModels)
        if merged.isEmpty, let firstError { throw firstError }
        return merged
    }
}
