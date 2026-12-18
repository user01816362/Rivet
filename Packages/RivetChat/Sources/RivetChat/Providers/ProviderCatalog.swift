import Foundation

/// Supported local and remote AI model providers evaluated by `RivetChat`.
public enum ProviderID: String, CaseIterable, Codable, Hashable, Sendable {
    case appleOnDevice
    case openAI
    case anthropic
    case gemini
    case azureOpenAI
    case awsBedrock
    case customOpenAICompatible
}

/// User-selectable reasoning effort levels. Unsupported levels are hidden per deployment,
/// and `.max` is never mapped to the same wire value as `.high`.
public enum ReasoningEffort: String, CaseIterable, Codable, Hashable, Sendable {
    case auto
    case low
    case medium
    case high
    case max
}

/// Input modalities declared by a deployment record.
public enum SupportedInputModality: String, CaseIterable, Codable, Hashable, Sendable {
    case text
    case image
    case pdf
    case audio
}

/// Wire streaming protocol spoken by a deployment.
public enum StreamingProtocol: String, Codable, Hashable, Sendable {
    case appleFoundationModels
    case openAIResponsesSSE
    case openAIChatCompletionsSSE
    case anthropicMessagesSSE
    case geminiGenerateContentSSE
    case bedrockConverseEventStream
}

/// Explicit capability record for a specific provider deployment.
/// Limits are treated as dated metadata (`nil` means unknown; never fabricated from an alias).
public struct ModelDeploymentRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let provider: ProviderID
    public let endpointURL: URL?
    public let exactModel: String
    public let region: String?
    public let apiVersion: String?
    public let supportedInputs: [SupportedInputModality]
    public let streamingProtocol: StreamingProtocol
    public let supportsTools: Bool
    public let contextWindowTokens: Int?
    public let maxOutputTokens: Int?
    public let supportedEfforts: [ReasoningEffort]
    public let supportsNativeCompaction: Bool
    public let retentionPolicySummary: String
    public let lastVerifiedDate: String
    public let isLocal: Bool
    public let integrationVerified: Bool

    public init(
        id: String,
        provider: ProviderID,
        endpointURL: URL?,
        exactModel: String,
        region: String? = nil,
        apiVersion: String? = nil,
        supportedInputs: [SupportedInputModality] = [.text],
        streamingProtocol: StreamingProtocol,
        supportsTools: Bool,
        contextWindowTokens: Int?,
        maxOutputTokens: Int?,
        supportedEfforts: [ReasoningEffort],
        supportsNativeCompaction: Bool,
        retentionPolicySummary: String,
        lastVerifiedDate: String,
        isLocal: Bool,
        integrationVerified: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.endpointURL = endpointURL
        self.exactModel = exactModel
        self.region = region
        self.apiVersion = apiVersion
        self.supportedInputs = supportedInputs
        self.streamingProtocol = streamingProtocol
        self.supportsTools = supportsTools
        self.contextWindowTokens = contextWindowTokens
        self.maxOutputTokens = maxOutputTokens
        self.supportedEfforts = supportedEfforts
        self.supportsNativeCompaction = supportsNativeCompaction
        self.retentionPolicySummary = retentionPolicySummary
        self.lastVerifiedDate = lastVerifiedDate
        self.isLocal = isLocal
        self.integrationVerified = integrationVerified
    }
}

/// Resolved reasoning effort mapping showing both requested and effective settings plus wire details.
public struct MappedEffortConfiguration: Codable, Hashable, Sendable {
    public let requestedEffort: ReasoningEffort
    public let effectiveEffort: ReasoningEffort
    public let fellBack: Bool
    public let wireKey: String?
    public let wireValue: String?
    public let latencyAndCostNotice: String?

    public init(
        requestedEffort: ReasoningEffort,
        effectiveEffort: ReasoningEffort,
        fellBack: Bool,
        wireKey: String?,
        wireValue: String?,
        latencyAndCostNotice: String? = nil
    ) {
        self.requestedEffort = requestedEffort
        self.effectiveEffort = effectiveEffort
        self.fellBack = fellBack
        self.wireKey = wireKey
        self.wireValue = wireValue
        self.latencyAndCostNotice = latencyAndCostNotice
    }
}

/// Provider capability catalog and verified distinct reasoning effort mapping rules.
public enum ProviderCatalog {
    public static let referenceVerifiedDate = "2026-12-18"

    /// Returns only the effort levels supported by `deployment` (hiding unsupported choices in UI).
    public static func visibleEffortChoices(for deployment: ModelDeploymentRecord) -> [ReasoningEffort] {
        var seen: Set<ReasoningEffort> = []
        var ordered: [ReasoningEffort] = []
        for effort in deployment.supportedEfforts where seen.insert(effort).inserted {
            ordered.append(effort)
        }
        return ordered.isEmpty ? [.auto] : ordered
    }

    /// Maps `requested` effort to the provider's exact wire parameter, falling back transparently
    /// when `requested` is unsupported. Distinct supported efforts ALWAYS produce distinct wire settings.
    public static func mapEffort(
        _ requested: ReasoningEffort,
        for deployment: ModelDeploymentRecord
    ) -> MappedEffortConfiguration {
        let supported = visibleEffortChoices(for: deployment)
        let effective: ReasoningEffort
        let fellBack: Bool

        if supported.contains(requested) {
            effective = requested
            fellBack = false
        } else {
            effective = fallbackEffort(for: requested, supported: supported)
            fellBack = true
        }

        let wire = wireParameter(for: effective, deployment: deployment)
        let notice: String? = (effective == .high || effective == .max)
            ? "Higher reasoning effort (\(effective.rawValue)) may increase response latency and token cost."
            : nil

        return MappedEffortConfiguration(
            requestedEffort: requested,
            effectiveEffort: effective,
            fellBack: fellBack,
            wireKey: wire.key,
            wireValue: wire.value,
            latencyAndCostNotice: notice
        )
    }

    /// Verifies that every distinct effort in `deployment.supportedEfforts` maps to a strictly distinct wire setting.
    public static func hasDistinctEffortMappings(for deployment: ModelDeploymentRecord) -> Bool {
        let supported = visibleEffortChoices(for: deployment)
        var seenPairs: Set<String> = []
        for effort in supported {
            let mapped = mapEffort(effort, for: deployment)
            let token = "\(mapped.wireKey ?? "<omit>")=\(mapped.wireValue ?? "<omit>")"
            if !seenPairs.insert(token).inserted {
                return false
            }
        }
        return true
    }

    private static func fallbackEffort(
        for requested: ReasoningEffort,
        supported: [ReasoningEffort]
    ) -> ReasoningEffort {
        let preferenceOrder: [ReasoningEffort]
        switch requested {
        case .max:
            preferenceOrder = [.high, .medium, .low, .auto]
        case .high:
            preferenceOrder = [.medium, .low, .auto]
        case .medium:
            preferenceOrder = [.low, .high, .auto]
        case .low:
            preferenceOrder = [.auto, .medium]
        case .auto:
            preferenceOrder = [.low, .medium, .high, .max]
        }
        for candidate in preferenceOrder where supported.contains(candidate) {
            return candidate
        }
        return supported.first ?? .auto
    }

    private static func wireParameter(
        for effort: ReasoningEffort,
        deployment: ModelDeploymentRecord
    ) -> (key: String?, value: String?) {
        if effort == .auto {
            return (nil, nil)
        }

        switch deployment.streamingProtocol {
        case .appleFoundationModels:
            return (nil, nil)

        case .openAIResponsesSSE:
            switch effort {
            case .auto: return (nil, nil)
            case .low: return ("reasoning.effort", "low")
            case .medium: return ("reasoning.effort", "medium")
            case .high: return ("reasoning.effort", "high")
            case .max: return ("reasoning.effort", "xhigh")
            }

        case .openAIChatCompletionsSSE:
            switch effort {
            case .auto: return (nil, nil)
            case .low: return ("reasoning_effort", "low")
            case .medium: return ("reasoning_effort", "medium")
            case .high: return ("reasoning_effort", "high")
            case .max: return ("reasoning_effort", "xhigh")
            }

        case .anthropicMessagesSSE:
            switch effort {
            case .auto: return (nil, nil)
            case .low: return ("output_config.effort", "low")
            case .medium: return ("output_config.effort", "medium")
            case .high: return ("output_config.effort", "high")
            case .max: return ("output_config.effort", "max")
            }

        case .geminiGenerateContentSSE:
            switch effort {
            case .auto: return (nil, nil)
            case .low: return ("generationConfig.thinkingConfig.thinkingLevel", "LOW")
            case .medium: return ("generationConfig.thinkingConfig.thinkingLevel", "MEDIUM")
            case .high: return ("generationConfig.thinkingConfig.thinkingLevel", "HIGH")
            case .max: return ("generationConfig.thinkingConfig.thinkingLevel", "MAX")
            }

        case .bedrockConverseEventStream:
            switch effort {
            case .auto: return (nil, nil)
            case .low: return ("additionalModelRequestFields.reasoning_effort", "low")
            case .medium: return ("additionalModelRequestFields.reasoning_effort", "medium")
            case .high: return ("additionalModelRequestFields.reasoning_effort", "high")
            case .max: return ("additionalModelRequestFields.reasoning_effort", "max")
            }
        }
    }
}
