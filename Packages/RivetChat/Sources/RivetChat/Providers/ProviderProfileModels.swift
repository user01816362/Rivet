import Foundation

/// Alias unifying profile-resolved deployments with `ModelDeploymentRecord`.
public typealias ProviderDeployment = ModelDeploymentRecord

/// Persisted provider profile supporting unlimited built-in, custom/local, and multi-account cloud configurations.
public struct ProviderProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var displayName: String
    public var preset: ProviderPreset
    public var baseURLString: String
    public var streamingProtocol: StreamingProtocol
    public var authMode: ProviderAuthMode
    public var customAuthHeaderName: String
    public var selectedModelID: String
    public var supportsTools: Bool
    public var supportsVision: Bool
    public var contextWindowTokens: Int?
    public var openAIUseResponsesAPI: Bool
    public var openAIOrganization: String?
    public var openAIProject: String?
    public var anthropicPromptCaching: Bool
    public var awsRegion: String
    public var azureAPIVersion: String
    public var extraHeaders: [ProviderExtraHeader]
    public var isEnabled: Bool
    public var isBuiltIn: Bool
    public var lastTestedAt: Date?
    public var lastTestLatencyMs: Int?

    public init(
        id: UUID = UUID(),
        displayName: String? = nil,
        preset: ProviderPreset,
        baseURLString: String? = nil,
        streamingProtocol: StreamingProtocol? = nil,
        authMode: ProviderAuthMode? = nil,
        customAuthHeaderName: String? = nil,
        selectedModelID: String? = nil,
        supportsTools: Bool = true,
        supportsVision: Bool = true,
        contextWindowTokens: Int? = nil,
        openAIUseResponsesAPI: Bool = false,
        openAIOrganization: String? = nil,
        openAIProject: String? = nil,
        anthropicPromptCaching: Bool = true,
        awsRegion: String = "us-east-1",
        azureAPIVersion: String = "2025-03-01-preview",
        extraHeaders: [ProviderExtraHeader] = [],
        isEnabled: Bool = true,
        isBuiltIn: Bool = false,
        lastTestedAt: Date? = nil,
        lastTestLatencyMs: Int? = nil
    ) {
        self.id = id
        self.displayName = displayName ?? preset.displayName
        self.preset = preset
        self.baseURLString = baseURLString ?? preset.defaultBaseURL
        self.streamingProtocol = streamingProtocol ?? preset.defaultProtocol
        self.authMode = authMode ?? preset.defaultAuthMode
        self.customAuthHeaderName = customAuthHeaderName ?? preset.defaultCustomAuthHeaderName
        self.selectedModelID = selectedModelID ?? preset.defaultModelID
        self.supportsTools = supportsTools
        self.supportsVision = supportsVision
        self.contextWindowTokens = contextWindowTokens
        self.openAIUseResponsesAPI = openAIUseResponsesAPI
        self.openAIOrganization = openAIOrganization
        self.openAIProject = openAIProject
        self.anthropicPromptCaching = anthropicPromptCaching
        self.awsRegion = awsRegion
        self.azureAPIVersion = azureAPIVersion
        self.extraHeaders = extraHeaders
        self.isEnabled = isEnabled
        self.isBuiltIn = isBuiltIn
        self.lastTestedAt = lastTestedAt
        self.lastTestLatencyMs = lastTestLatencyMs
    }

    public var normalizedAWSRegion: String {
        let trimmed = awsRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "us-east-1" : trimmed
    }

    public var effectiveStreamingProtocol: StreamingProtocol {
        switch preset {
        case .appleOnDevice:
            return .appleFoundationModels
        case .awsBedrock:
            return .bedrockConverseEventStream
        case .openAI, .azureOpenAI:
            if openAIUseResponsesAPI || Self.isOpenAIResponsesOnlyModel(selectedModelID) {
                return .openAIResponsesSSE
            }
            return streamingProtocol
        default:
            return streamingProtocol
        }
    }

    public static func isOpenAIResponsesOnlyModel(_ modelID: String) -> Bool {
        let normalized = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        let prefixes = ["o3-pro", "gpt-5-pro", "gpt-5.2-pro", "gpt-5-codex", "computer-use-preview"]
        if prefixes.contains(where: { normalized == $0 || normalized.hasPrefix($0 + "-") }) {
            return true
        }
        if normalized.contains("-codex") { return true }
        return (normalized.hasPrefix("gpt-5") || normalized.hasPrefix("o3") || normalized.hasPrefix("o4"))
            && normalized.contains("-pro")
    }

    /// Returns validated extra headers plus preset-specific headers (OpenAI org/project, OpenRouter attribution).
    public func sanitizedExtraHeaders() -> [String: String] {
        var result: [String: String] = [:]
        var canonicalKeyByLower: [String: String] = [:]

        if preset == .openAI {
            if let org = openAIOrganization?.trimmingCharacters(in: .whitespacesAndNewlines), !org.isEmpty {
                result["OpenAI-Organization"] = ProviderExtraHeader.sanitizeHeaderValue(org)
                canonicalKeyByLower["openai-organization"] = "OpenAI-Organization"
            }
            if let project = openAIProject?.trimmingCharacters(in: .whitespacesAndNewlines), !project.isEmpty {
                result["OpenAI-Project"] = ProviderExtraHeader.sanitizeHeaderValue(project)
                canonicalKeyByLower["openai-project"] = "OpenAI-Project"
            }
        } else if preset == .openRouter {
            result["HTTP-Referer"] = "https://rivet.app"
            result["X-Title"] = "Rivet"
            canonicalKeyByLower["http-referer"] = "HTTP-Referer"
            canonicalKeyByLower["x-title"] = "X-Title"
        }

        for header in extraHeaders {
            let name = ProviderExtraHeader.sanitizeHeaderName(header.name)
            let value = ProviderExtraHeader.sanitizeHeaderValue(header.value)
            guard !name.isEmpty, !value.isEmpty else { continue }
            let lower = name.lowercased()
            if lower == "anthropic-beta" {
                let key = canonicalKeyByLower[lower] ?? "anthropic-beta"
                canonicalKeyByLower[lower] = key
                result[key] = result[key].map { "\($0),\(value)" } ?? value
            } else {
                let key = canonicalKeyByLower[lower] ?? name
                canonicalKeyByLower[lower] = key
                result[key] = value
            }
        }
        return result
    }

    /// Converts this profile cleanly into a `ProviderDeployment` (`ModelDeploymentRecord`)
    /// with full wire endpoint URL construction and validated scheme/host checks.
    public func resolvedDeployment() throws -> ProviderDeployment {
        let proto = effectiveStreamingProtocol
        let model = selectedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = model.isEmpty ? preset.defaultModelID : model
        let providerID = preset.mappedProviderID

        if proto == .appleFoundationModels || preset == .appleOnDevice {
            return ProviderDeployment(
                id: "profile-\(id.uuidString.lowercased())",
                provider: .appleOnDevice,
                endpointURL: nil,
                exactModel: effectiveModel,
                supportedInputs: [.text],
                streamingProtocol: .appleFoundationModels,
                supportsTools: supportsTools,
                contextWindowTokens: contextWindowTokens,
                maxOutputTokens: nil,
                supportedEfforts: [.auto],
                supportsNativeCompaction: false,
                retentionPolicySummary: "On-device Apple Foundation Models.",
                lastVerifiedDate: ProviderCatalog.referenceVerifiedDate,
                isLocal: true,
                integrationVerified: lastTestedAt != nil
            )
        }

        let endpointURL: URL
        let resolvedRegion: String?
        let resolvedAPIVersion: String?

        if proto == .bedrockConverseEventStream || preset == .awsBedrock {
            let validRegion = try ProviderEndpointURLBuilder.validateAWSRegion(normalizedAWSRegion)
            let built = try ProviderEndpointURLBuilder.resolveBedrockConverseStreamURL(
                region: validRegion,
                modelID: effectiveModel
            )
            endpointURL = built.url
            resolvedRegion = validRegion
            resolvedAPIVersion = nil
        } else {
            let rawBase = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawBase.isEmpty else {
                throw RivetChatError.missingEndpoint(provider: providerID)
            }
            let (validatedBase, _) = try EndpointURLValidator.validate(rawBase)
            resolvedRegion = nil

            switch proto {
            case .openAIChatCompletionsSSE:
                endpointURL = ProviderEndpointURLBuilder.resolveOpenAIChatURL(
                    baseURL: validatedBase,
                    preset: preset,
                    azureAPIVersion: azureAPIVersion
                )
                resolvedAPIVersion = (preset == .azureOpenAI && ProviderEndpointURLBuilder.isLegacyAzureDeploymentURL(validatedBase))
                    ? azureAPIVersion
                    : nil
            case .openAIResponsesSSE:
                endpointURL = ProviderEndpointURLBuilder.resolveOpenAIResponsesURL(
                    baseURL: validatedBase,
                    preset: preset,
                    azureAPIVersion: azureAPIVersion
                )
                resolvedAPIVersion = (preset == .azureOpenAI && ProviderEndpointURLBuilder.isLegacyAzureDeploymentURL(validatedBase))
                    ? azureAPIVersion
                    : nil
            case .anthropicMessagesSSE:
                endpointURL = ProviderEndpointURLBuilder.resolveAnthropicMessagesURL(baseURL: validatedBase)
                resolvedAPIVersion = "2023-06-01"
            case .geminiGenerateContentSSE:
                endpointURL = try ProviderEndpointURLBuilder.resolveGeminiStreamURL(
                    baseURL: validatedBase,
                    modelID: effectiveModel
                )
                resolvedAPIVersion = nil
            case .bedrockConverseEventStream, .appleFoundationModels:
                endpointURL = validatedBase
                resolvedAPIVersion = nil
            }
        }

        let isLocal = EndpointURLValidator.isLocalNetworkEndpoint(endpointURL)
        let inputs: [SupportedInputModality] = supportsVision ? [.text, .image] : [.text]
        let efforts: [ReasoningEffort] = [.auto, .low, .medium, .high, .max]

        return ProviderDeployment(
            id: "profile-\(id.uuidString.lowercased())",
            provider: providerID,
            endpointURL: endpointURL,
            exactModel: effectiveModel,
            region: resolvedRegion,
            apiVersion: resolvedAPIVersion,
            supportedInputs: inputs,
            streamingProtocol: proto,
            supportsTools: supportsTools,
            contextWindowTokens: contextWindowTokens,
            maxOutputTokens: nil,
            supportedEfforts: efforts,
            supportsNativeCompaction: false,
            retentionPolicySummary: isLocal ? "Local network endpoint (\(displayName))." : "Configured provider profile (\(displayName)).",
            lastVerifiedDate: ProviderCatalog.referenceVerifiedDate,
            isLocal: isLocal,
            integrationVerified: lastTestedAt != nil
        )
    }

    /// Builds `ProviderRequestOptions` carrying this profile's prompt caching, auth mode,
    /// custom headers, and Mistral tool-ID remapping flags.
    public func makeRequestOptions(
        reasoningEffort: ReasoningEffort = .auto,
        maxOutputTokens: Int? = nil,
        anthropicThinking: AnthropicThinkingConfiguration = .omitted,
        geminiThinking: GeminiThinkingConfiguration = GeminiThinkingConfiguration(),
        uploadConfirmed: Bool = false,
        toolSchemasJSON: [String] = []
    ) -> ProviderRequestOptions {
        let isMistral = PreFlightMessageNormalizer.isMistralTarget(
            preset: preset,
            modelID: selectedModelID,
            endpointURL: URL(string: baseURLString)
        )
        return ProviderRequestOptions(
            reasoningEffort: reasoningEffort,
            maxOutputTokens: maxOutputTokens,
            anthropicThinking: anthropicThinking,
            geminiThinking: geminiThinking,
            uploadConfirmed: uploadConfirmed,
            toolSchemasJSON: toolSchemasJSON,
            anthropicPromptCaching: anthropicPromptCaching,
            authMode: authMode,
            customAuthHeaderName: customAuthHeaderName,
            extraHeaders: sanitizedExtraHeaders(),
            isMistralTarget: isMistral
        )
    }
}

/// Active routing, fallback, and agent turn-budget configuration persisted alongside profiles.
public struct ProviderRoutingConfig: Codable, Hashable, Sendable {
    public static let defaultMaxToolTurns = 25
    public static let minMaxToolTurns = 1
    public static let maxAllowedToolTurns = 100

    public var activeProfileID: UUID
    public var fallbackProfileID: UUID?
    public var fallbackModelID: String?
    public var maxToolTurns: Int
    public var enableAutoCheckpoint: Bool

    public init(
        activeProfileID: UUID,
        fallbackProfileID: UUID? = nil,
        fallbackModelID: String? = nil,
        maxToolTurns: Int = defaultMaxToolTurns,
        enableAutoCheckpoint: Bool = true
    ) {
        self.activeProfileID = activeProfileID
        self.fallbackProfileID = fallbackProfileID
        self.fallbackModelID = fallbackModelID
        self.maxToolTurns = Self.clampToolTurns(maxToolTurns)
        self.enableAutoCheckpoint = enableAutoCheckpoint
    }

    public static func clampToolTurns(_ value: Int) -> Int {
        min(maxAllowedToolTurns, max(minMaxToolTurns, value))
    }

    private enum CodingKeys: String, CodingKey {
        case activeProfileID
        case fallbackProfileID
        case fallbackModelID
        case maxToolTurns
        case enableAutoCheckpoint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.activeProfileID = try container.decode(UUID.self, forKey: .activeProfileID)
        self.fallbackProfileID = try container.decodeIfPresent(UUID.self, forKey: .fallbackProfileID)
        self.fallbackModelID = try container.decodeIfPresent(String.self, forKey: .fallbackModelID)
        let rawTurns = try container.decodeIfPresent(Int.self, forKey: .maxToolTurns) ?? Self.defaultMaxToolTurns
        self.maxToolTurns = Self.clampToolTurns(rawTurns)
        self.enableAutoCheckpoint = try container.decodeIfPresent(Bool.self, forKey: .enableAutoCheckpoint) ?? true
    }
}
