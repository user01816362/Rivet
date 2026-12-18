import Foundation
import RivetCore

/// Structured errors thrown by `RivetChat` routing, credential pinning,
/// context budgeting, and request encoding.
public enum RivetChatError: Error, LocalizedError, Equatable, Hashable, Sendable {
    case localModelUnavailable(reason: String, nextStep: String)
    case crossHostCredentialRefused(expectedHost: String, actualHost: String)
    case insecureEndpointScheme(url: String)
    case missingEndpoint(provider: ProviderID)
    case missingRegion(provider: ProviderID)
    case missingAPIKey(provider: ProviderID, host: String)
    case contextOverflowRequiresAction(estimatedTokens: Int, limitTokens: Int, suggestion: String)
    case uploadReconfirmationRequired(provider: ProviderID)
    case accountScopeMismatch(expectedScope: String, actualScope: String)
    case invalidThinkingConfiguration(reason: String)
    case requestEncodingFailed(reason: String)

    /// Converts this error into a `RivetStructuredError` suitable for task logs and inline cards.
    public var structured: RivetStructuredError {
        switch self {
        case .localModelUnavailable(let reason, let nextStep):
            return RivetStructuredError(
                code: "chat.provider.local-unavailable",
                stage: "provider-routing",
                message: reason,
                nextAction: nextStep
            )
        case .crossHostCredentialRefused(let expectedHost, let actualHost):
            return RivetStructuredError(
                code: "chat.security.cross-host-credential-refused",
                stage: "credential-pinning",
                message: "Refused to send credential pinned to '\(expectedHost)' to different host '\(actualHost)'.",
                nextAction: "Verify the deployment endpoint URL and never forward API keys across redirects."
            )
        case .insecureEndpointScheme(let url):
            return RivetStructuredError(
                code: "chat.security.insecure-endpoint",
                stage: "credential-pinning",
                message: "Refused non-HTTPS endpoint '\(url)' for remote provider credentials.",
                nextAction: "Configure an https:// endpoint (or explicit loopback URL for local testing)."
            )
        case .missingEndpoint(let provider):
            return RivetStructuredError(
                code: "chat.provider.missing-endpoint",
                stage: "request-building",
                message: "Provider '\(provider.rawValue)' requires a configured endpoint URL.",
                nextAction: "Set the provider endpoint URL in model deployment settings."
            )
        case .missingRegion(let provider):
            return RivetStructuredError(
                code: "chat.provider.missing-region",
                stage: "request-building",
                message: "Provider '\(provider.rawValue)' requires an explicit region.",
                nextAction: "Specify the target cloud region in the deployment record."
            )
        case .missingAPIKey(let provider, let host):
            return RivetStructuredError(
                code: "chat.security.missing-api-key",
                stage: "credential-pinning",
                message: "No Keychain credential stored for provider '\(provider.rawValue)' on host '\(host)'.",
                nextAction: "Save an API key for this deployment host in Keychain before sending."
            )
        case .contextOverflowRequiresAction(let estimatedTokens, let limitTokens, let suggestion):
            return RivetStructuredError(
                code: "chat.context.overflow",
                stage: "context-budget",
                message: "Outgoing context (\(estimatedTokens) estimated tokens) exceeds model input limit (\(limitTokens) tokens) even after compaction.",
                nextAction: suggestion
            )
        case .uploadReconfirmationRequired(let provider):
            return RivetStructuredError(
                code: "chat.privacy.upload-reconfirmation-required",
                stage: "provider-handoff",
                message: "Switching to remote provider '\(provider.rawValue)' requires explicit upload confirmation.",
                nextAction: "Review the redacted portable context and confirm upload before sending."
            )
        case .accountScopeMismatch(let expectedScope, let actualScope):
            return RivetStructuredError(
                code: "chat.security.account-scope-mismatch",
                stage: "context-isolation",
                message: "Refused to mix transcript scope '\(actualScope)' with active account scope '\(expectedScope)'.",
                nextAction: "Start a fresh conversation under the active account."
            )
        case .invalidThinkingConfiguration(let reason):
            return RivetStructuredError(
                code: "chat.provider.invalid-thinking-config",
                stage: "request-building",
                message: "Invalid reasoning or thinking configuration: \(reason)",
                nextAction: "Choose a supported reasoning effort or reset reasoning to Auto."
            )
        case .requestEncodingFailed(let reason):
            return RivetStructuredError(
                code: "chat.provider.request-encoding-failed",
                stage: "request-building",
                message: "Failed to encode provider request JSON: \(reason)",
                nextAction: "Inspect attachment and message contents for invalid payloads."
            )
        }
    }

    public var errorDescription: String? {
        structured.message
    }

    public var recoverySuggestion: String? {
        structured.nextAction
    }
}
