import Foundation

extension ProviderCatalog {
    public static let appleOnDevice = ModelDeploymentRecord(
        id: "apple-on-device-default",
        provider: .appleOnDevice,
        endpointURL: nil,
        exactModel: "com.apple.foundationmodels.system-language-model",
        supportedInputs: [.text],
        streamingProtocol: .appleFoundationModels,
        supportsTools: false,
        contextWindowTokens: nil,
        maxOutputTokens: nil,
        supportedEfforts: [.auto],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Processed on-device; no prompts or attachments leave the device.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: true,
        integrationVerified: false
    )

    public static let openAIResponses = ModelDeploymentRecord(
        id: "openai-responses-gpt52",
        provider: .openAI,
        endpointURL: URL(string: "https://api.openai.com/v1/responses"),
        exactModel: "gpt-5.2",
        supportedInputs: [.text, .image],
        streamingProtocol: .openAIResponsesSSE,
        supportsTools: true,
        contextWindowTokens: 200_000,
        maxOutputTokens: 32_768,
        supportedEfforts: [.auto, .low, .medium, .high],
        supportsNativeCompaction: true,
        retentionPolicySummary: "Remote OpenAI API; subject to your OpenAI API organization data retention policy.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let openAIResponsesExtended = ModelDeploymentRecord(
        id: "openai-responses-gpt52-pro",
        provider: .openAI,
        endpointURL: URL(string: "https://api.openai.com/v1/responses"),
        exactModel: "gpt-5.2-pro",
        supportedInputs: [.text, .image],
        streamingProtocol: .openAIResponsesSSE,
        supportsTools: true,
        contextWindowTokens: 200_000,
        maxOutputTokens: 32_768,
        supportedEfforts: [.auto, .low, .medium, .high, .max],
        supportsNativeCompaction: true,
        retentionPolicySummary: "Remote OpenAI API; subject to your OpenAI API organization data retention policy.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let openAIChatCompletions = ModelDeploymentRecord(
        id: "openai-chat-gpt41",
        provider: .openAI,
        endpointURL: URL(string: "https://api.openai.com/v1/chat/completions"),
        exactModel: "gpt-4.1",
        supportedInputs: [.text, .image],
        streamingProtocol: .openAIChatCompletionsSSE,
        supportsTools: true,
        contextWindowTokens: 128_000,
        maxOutputTokens: 16_384,
        supportedEfforts: [.auto],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote OpenAI Chat Completions API; subject to your OpenAI organization policy.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let anthropicOpus = ModelDeploymentRecord(
        id: "anthropic-claude-opus-4-6",
        provider: .anthropic,
        endpointURL: URL(string: "https://api.anthropic.com/v1/messages"),
        exactModel: "claude-opus-4-6",
        apiVersion: "2023-06-01",
        supportedInputs: [.text, .image, .pdf],
        streamingProtocol: .anthropicMessagesSSE,
        supportsTools: true,
        contextWindowTokens: 200_000,
        maxOutputTokens: 32_000,
        supportedEfforts: [.auto, .low, .medium, .high, .max],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote Anthropic Messages API; subject to your Anthropic API retention settings.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let anthropicSonnet = ModelDeploymentRecord(
        id: "anthropic-claude-sonnet-4-6",
        provider: .anthropic,
        endpointURL: URL(string: "https://api.anthropic.com/v1/messages"),
        exactModel: "claude-sonnet-4-6",
        apiVersion: "2023-06-01",
        supportedInputs: [.text, .image, .pdf],
        streamingProtocol: .anthropicMessagesSSE,
        supportsTools: true,
        contextWindowTokens: 200_000,
        maxOutputTokens: 16_000,
        supportedEfforts: [.auto, .low, .medium, .high],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote Anthropic Messages API; subject to your Anthropic API retention settings.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let geminiPro = ModelDeploymentRecord(
        id: "gemini-2-5-pro",
        provider: .gemini,
        endpointURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent"),
        exactModel: "gemini-2.5-pro",
        apiVersion: "v1beta",
        supportedInputs: [.text, .image, .pdf, .audio],
        streamingProtocol: .geminiGenerateContentSSE,
        supportsTools: true,
        contextWindowTokens: 1_000_000,
        maxOutputTokens: 65_536,
        supportedEfforts: [.auto, .low, .medium, .high],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote Google Gemini API; retention depends on paid vs free API tier.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let azureOpenAIReference = ModelDeploymentRecord(
        id: "azure-openai-deployment",
        provider: .azureOpenAI,
        endpointURL: URL(string: "https://example-resource.openai.azure.com/openai/v1/responses"),
        exactModel: "your-azure-deployment-name",
        region: "eastus2",
        apiVersion: "2025-03-01-preview",
        supportedInputs: [.text],
        streamingProtocol: .openAIResponsesSSE,
        supportsTools: true,
        contextWindowTokens: nil,
        maxOutputTokens: nil,
        supportedEfforts: [.auto, .low, .medium, .high],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote Azure OpenAI deployment; governed by your Azure subscription data policy.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let awsBedrockConverse = ModelDeploymentRecord(
        id: "aws-bedrock-converse",
        provider: .awsBedrock,
        endpointURL: URL(string: "https://bedrock-runtime.us-east-1.amazonaws.com/model/anthropic.claude-sonnet-4-6-v1:0/converse-stream"),
        exactModel: "anthropic.claude-sonnet-4-6-v1:0",
        region: "us-east-1",
        supportedInputs: [.text, .image],
        streamingProtocol: .bedrockConverseEventStream,
        supportsTools: true,
        contextWindowTokens: 200_000,
        maxOutputTokens: 16_000,
        supportedEfforts: [.auto, .low, .medium, .high],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Remote AWS Bedrock ConverseStream in your configured AWS region.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    public static let customEndpointConservative = ModelDeploymentRecord(
        id: "custom-openai-compatible",
        provider: .customOpenAICompatible,
        endpointURL: URL(string: "https://custom.example.com/v1/chat/completions"),
        exactModel: "custom-model",
        supportedInputs: [.text],
        streamingProtocol: .openAIChatCompletionsSSE,
        supportsTools: false,
        contextWindowTokens: nil,
        maxOutputTokens: nil,
        supportedEfforts: [.auto],
        supportsNativeCompaction: false,
        retentionPolicySummary: "Custom endpoint; data retention depends entirely on the host operator.",
        lastVerifiedDate: referenceVerifiedDate,
        isLocal: false,
        integrationVerified: false
    )

    /// Reference routes to evaluate. All default to `integrationVerified == false` until live fixtures pass.
    public static let referenceDeployments: [ModelDeploymentRecord] = [
        appleOnDevice,
        openAIResponses,
        openAIResponsesExtended,
        openAIChatCompletions,
        anthropicOpus,
        anthropicSonnet,
        geminiPro,
        azureOpenAIReference,
        awsBedrockConverse,
        customEndpointConservative
    ]
}
