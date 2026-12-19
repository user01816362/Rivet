import Foundation

/// Authentication mode used when dispatching requests to a provider profile.
public enum ProviderAuthMode: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case none
    case bearer
    case xAPIKey
    case customHeader
    case awsSigV4

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None (No Token)"
        case .bearer: return "Bearer Token"
        case .xAPIKey: return "x-api-key Header"
        case .customHeader: return "Custom Header"
        case .awsSigV4: return "AWS SigV4"
        }
    }

    public var requiresSecret: Bool {
        self != .none
    }
}

/// Built-in provider presets spanning Apple On-Device, major cloud providers, and local model servers.
public enum ProviderPreset: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case appleOnDevice
    case openAI
    case anthropic
    case gemini
    case awsBedrock
    case azureOpenAI
    case openRouter
    case deepSeek
    case xAI
    case groq
    case mistral
    case ollama
    case lmStudio
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleOnDevice: return "Apple On-Device"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .awsBedrock: return "AWS Bedrock"
        case .azureOpenAI: return "Azure OpenAI"
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .xAI: return "xAI (Grok)"
        case .groq: return "Groq"
        case .mistral: return "Mistral"
        case .ollama: return "Ollama Local"
        case .lmStudio: return "LM Studio"
        case .custom: return "Custom Endpoint"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .appleOnDevice: return ""
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .awsBedrock: return "https://bedrock-runtime.us-east-1.amazonaws.com"
        case .azureOpenAI: return ""
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .xAI: return "https://api.x.ai/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .lmStudio: return "http://127.0.0.1:1234/v1"
        case .custom: return "http://127.0.0.1:11434/v1"
        }
    }

    public var defaultProtocol: StreamingProtocol {
        switch self {
        case .appleOnDevice: return .appleFoundationModels
        case .anthropic: return .anthropicMessagesSSE
        case .gemini: return .geminiGenerateContentSSE
        case .awsBedrock: return .bedrockConverseEventStream
        case .openAI, .azureOpenAI, .openRouter, .deepSeek, .xAI, .groq, .mistral, .ollama, .lmStudio, .custom:
            return .openAIChatCompletionsSSE
        }
    }

    public var defaultAuthMode: ProviderAuthMode {
        switch self {
        case .appleOnDevice, .ollama, .lmStudio:
            return .none
        case .anthropic:
            return .xAPIKey
        case .gemini, .azureOpenAI:
            return .customHeader
        case .awsBedrock:
            return .awsSigV4
        case .openAI, .openRouter, .deepSeek, .xAI, .groq, .mistral, .custom:
            return .bearer
        }
    }

    public var defaultModelID: String {
        switch self {
        case .appleOnDevice: return "apple-foundation-default"
        case .openAI: return "gpt-4.1"
        case .anthropic: return "claude-sonnet-4-6"
        case .gemini: return "gemini-2.5-pro"
        case .awsBedrock: return "us.anthropic.claude-sonnet-4-6-v1:0"
        case .azureOpenAI: return "gpt-4.1"
        case .openRouter: return "anthropic/claude-sonnet-4.6"
        case .deepSeek: return "deepseek-chat"
        case .xAI: return "grok-4"
        case .groq: return "llama-3.3-70b-versatile"
        case .mistral: return "mistral-large-latest"
        case .ollama: return "llama3.2"
        case .lmStudio: return "qwen2.5-coder-14b-instruct"
        case .custom: return "llama3.2"
        }
    }

    public var symbolName: String {
        switch self {
        case .appleOnDevice: return "apple.intelligence"
        case .openAI: return "sparkles"
        case .anthropic: return "brain.head.profile"
        case .gemini: return "wand.and.stars"
        case .awsBedrock: return "cloud"
        case .azureOpenAI: return "cloud.fill"
        case .openRouter: return "arrow.triangle.branch"
        case .deepSeek: return "magnifyingglass.circle"
        case .xAI: return "bolt.circle"
        case .groq: return "gauge.with.dots.needle.67percent"
        case .mistral: return "wind"
        case .ollama: return "desktopcomputer"
        case .lmStudio: return "macstudio"
        case .custom: return "server.rack"
        }
    }

    public var supportsAPIKey: Bool {
        self != .appleOnDevice
    }

    public var allowsKeylessLocal: Bool {
        switch self {
        case .appleOnDevice, .ollama, .lmStudio, .custom:
            return true
        case .openAI, .anthropic, .gemini, .awsBedrock, .azureOpenAI, .openRouter, .deepSeek, .xAI, .groq, .mistral:
            return false
        }
    }

    public var defaultCustomAuthHeaderName: String {
        switch self {
        case .gemini: return "x-goog-api-key"
        case .azureOpenAI: return "api-key"
        case .anthropic: return "x-api-key"
        default: return "X-API-Key"
        }
    }

    public var mappedProviderID: ProviderID {
        switch self {
        case .appleOnDevice: return .appleOnDevice
        case .openAI: return .openAI
        case .anthropic: return .anthropic
        case .gemini: return .gemini
        case .awsBedrock: return .awsBedrock
        case .azureOpenAI: return .azureOpenAI
        case .openRouter, .deepSeek, .xAI, .groq, .mistral, .ollama, .lmStudio, .custom:
            return .customOpenAICompatible
        }
    }
}

/// Custom HTTP header attached to a provider profile with RFC 7230 name validation
/// and CRLF / forbidden-header rejection.
public struct ProviderExtraHeader: Identifiable, Codable, Hashable, Sendable {
    public static let forbiddenHeaderNames: Set<String> = [
        "host",
        "content-length",
        "transfer-encoding",
        "connection",
        "upgrade",
        "te",
        "trailer",
        "keep-alive",
        "proxy-authorization",
        "cookie",
        "set-cookie"
    ]

    public let id: UUID
    public var name: String
    public var value: String

    public init(id: UUID = UUID(), name: String, value: String) {
        self.id = id
        self.name = name
        self.value = value
    }

    /// Returns `true` iff `name` is a valid non-empty RFC 7230 token containing no CR/LF
    /// and is not in `forbiddenHeaderNames`.
    public static func isValidHeaderName(_ rawName: String) -> Bool {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128 else { return false }
        guard !rawName.contains("\r") && !rawName.contains("\n") else { return false }
        let lower = trimmed.lowercased()
        guard !forbiddenHeaderNames.contains(lower) else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || v == 0x2D || v == 0x5F || v == 0x2E // - _ .
        }
    }

    public static func sanitizeHeaderName(_ rawName: String, fallback: String = "") -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidHeaderName(trimmed) ? trimmed : fallback
    }

    public static func sanitizeHeaderValue(_ rawValue: String) -> String {
        let cleaned = String(
            rawValue.unicodeScalars.filter { scalar in
                scalar != "\r" && scalar != "\n" && !CharacterSet.controlCharacters.contains(scalar)
            }
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        Self.isValidHeaderName(name) && !Self.sanitizeHeaderValue(value).isEmpty
    }
}
