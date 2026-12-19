import Foundation
import RivetCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Honest availability snapshot for Apple's on-device Foundation Models runtime.
public enum LocalModelAvailabilityStatus: Codable, Hashable, Sendable {
    case available(modelDescription: String)
    case unavailable(reason: String, nextStep: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// Safe runtime probe for Apple on-device Foundation Models.
/// Never fabricates availability and never silently falls back to a cloud provider.
public enum AppleOnDeviceAvailability {
    public static func currentStatus() -> LocalModelAvailabilityStatus {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return .available(modelDescription: "Apple Foundation Models (On-Device)")
            case .unavailable(let reason):
                return .unavailable(
                    reason: "On-device model unavailable: \(String(describing: reason)).",
                    nextStep: "Use deterministic offline diagnostics or explicitly configure and choose a cloud provider."
                )
            @unknown default:
                return .unavailable(
                    reason: "On-device model availability state is unrecognized.",
                    nextStep: "Use deterministic offline diagnostics or explicitly configure and choose a cloud provider."
                )
            }
        } else {
            return .unavailable(
                reason: "Apple Foundation Models requires iOS 26.0+ or macOS 26.0+.",
                nextStep: "Use deterministic offline diagnostics or explicitly configure and choose a cloud provider."
            )
        }
        #else
        return .unavailable(
            reason: "Apple Foundation Models framework is not available on this platform.",
            nextStep: "Use deterministic offline diagnostics or explicitly configure and choose a cloud provider."
        )
        #endif
    }
}

/// Enforces same-origin host pinning across HTTP redirects so API keys are never leaked cross-host.
public enum RedirectCredentialPolicy {
    /// Returns `true` ONLY if `redirectURL` preserves scheme (no HTTPS downgrade),
    /// case-insensitive host, and effective port identically to `originalURL`.
    public static func shouldForwardAuthorizationHeader(from originalURL: URL, to redirectURL: URL) -> Bool {
        guard let origScheme = originalURL.scheme?.lowercased(),
              let redirScheme = redirectURL.scheme?.lowercased(),
              let origHost = originalURL.host?.lowercased(),
              let redirHost = redirectURL.host?.lowercased(),
              !origHost.isEmpty else {
            return false
        }
        if origScheme == "https" && redirScheme != "https" {
            return false
        }
        guard origScheme == redirScheme, origHost == redirHost else {
            return false
        }
        return effectivePort(for: originalURL) == effectivePort(for: redirectURL)
    }

    static func effectivePort(for url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    static func isSecureOrLoopback(_ url: URL) -> Bool {
        EndpointURLValidator.isAllowedForCredentials(url)
    }
}

/// Host-pinned Keychain credential manager backed by `RivetCore.KeychainVault`.
/// Refuses to emit a credential to any host, scheme, or port different from the deployment's pinned endpoint,
/// allows private LAN HTTP endpoints validated by `EndpointURLValidator`, and enforces `networkOptOut`.
public struct HostPinnedCredentialStore: Sendable {
    public static let defaultService = "com.rivet.chat.provider-credentials"

    private let vault: any KeychainVault
    private let service: String
    public let networkOptOut: Bool

    public init(
        vault: any KeychainVault,
        service: String = defaultService,
        networkOptOut: Bool = false
    ) {
        self.vault = vault
        self.service = service
        self.networkOptOut = networkOptOut
    }

    /// Stores `apiKey` in Keychain pinned to `deployment`'s exact endpoint host and port.
    public func storeAPIKey(_ apiKey: String, for deployment: ModelDeploymentRecord) throws {
        guard let endpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        try EndpointURLValidator.validate(endpoint)
        let account = try pinnedAccountKey(for: deployment, endpoint: endpoint)
        try vault.setSecretString(apiKey, service: service, account: account)
    }

    /// Removes the pinned credential for `deployment`.
    public func deleteAPIKey(for deployment: ModelDeploymentRecord) throws {
        guard let endpoint = deployment.endpointURL else { return }
        let account = try pinnedAccountKey(for: deployment, endpoint: endpoint)
        try vault.deleteSecret(service: service, account: account)
    }

    /// Retrieves the API key ONLY if `targetURL` strictly matches `deployment.endpointURL`'s host, scheme, and port.
    /// Throws `RivetChatError.crossHostCredentialRefused` if `targetURL` points to a different host,
    /// and blocks non-loopback endpoints when `networkOptOut == true`.
    public func credentialForRequest(
        deployment: ModelDeploymentRecord,
        targetURL: URL
    ) throws -> String? {
        guard let expectedEndpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        try EndpointURLValidator.validate(targetURL)
        try enforceNetworkOptOut(for: targetURL, optOut: networkOptOut)
        guard RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: expectedEndpoint, to: targetURL) else {
            throw RivetChatError.crossHostCredentialRefused(
                expectedHost: expectedEndpoint.host?.lowercased() ?? "<unknown>",
                actualHost: targetURL.host?.lowercased() ?? "<unknown>"
            )
        }
        let account = try pinnedAccountKey(for: deployment, endpoint: expectedEndpoint)
        return try vault.getSecretString(service: service, account: account)
    }

    // MARK: - Per-Profile API Key & AWS SigV4 Credential Helpers

    /// Stores an API key pinned to `profile`'s ID and resolved endpoint host/port.
    public func saveProfileAPIKey(_ apiKey: String, for profile: ProviderProfile) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteProfileAPIKey(for: profile)
            return
        }
        let endpoint = try resolvedValidatedEndpoint(for: profile)
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "api-key")
        try vault.setSecretString(trimmed, service: service, account: account)
    }

    /// Loads a profile's pinned API key, validating `targetURL` host-pinning and `networkOptOut`.
    public func loadProfileAPIKey(
        for profile: ProviderProfile,
        targetURL: URL? = nil,
        networkOptOut optOutOverride: Bool? = nil
    ) throws -> String? {
        let endpoint = try resolvedValidatedEndpoint(for: profile)
        let effectiveTarget = targetURL ?? endpoint
        try EndpointURLValidator.validate(effectiveTarget)
        try enforceNetworkOptOut(for: effectiveTarget, optOut: optOutOverride ?? networkOptOut)
        guard RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: endpoint, to: effectiveTarget) else {
            throw RivetChatError.crossHostCredentialRefused(
                expectedHost: endpoint.host?.lowercased() ?? "<unknown>",
                actualHost: effectiveTarget.host?.lowercased() ?? "<unknown>"
            )
        }
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "api-key")
        return try vault.getSecretString(service: service, account: account)
    }

    /// Deletes a profile's pinned API key from Keychain.
    public func deleteProfileAPIKey(for profile: ProviderProfile) throws {
        guard let endpoint = try? resolvedValidatedEndpoint(for: profile) else { return }
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "api-key")
        try vault.deleteSecret(service: service, account: account)
    }

    /// Returns a redacted preview of the stored API key (e.g. `"sk-a••••90ab"`), or `nil` if absent.
    public func maskedAPIKeyPreview(for profile: ProviderProfile) throws -> String? {
        guard let endpoint = try? resolvedValidatedEndpoint(for: profile) else { return nil }
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "api-key")
        guard let secret = try vault.getSecretString(service: service, account: account),
              !secret.isEmpty else {
            return nil
        }
        return Self.maskSecret(secret)
    }

    /// Stores AWS SigV4 credentials pinned to `profile`'s ID and resolved Bedrock host/port.
    public func saveAWSSigV4(_ credentials: AWSSigV4Credentials, for profile: ProviderProfile) throws {
        let endpoint = try resolvedValidatedEndpoint(for: profile)
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "aws-sigv4")
        let data = try JSONEncoder().encode(credentials)
        try vault.setSecret(data, service: service, account: account)
    }

    /// Loads AWS SigV4 credentials pinned to `profile`'s ID, enforcing host pinning and `networkOptOut`.
    public func loadAWSSigV4(
        for profile: ProviderProfile,
        targetURL: URL? = nil,
        networkOptOut optOutOverride: Bool? = nil
    ) throws -> AWSSigV4Credentials? {
        let endpoint = try resolvedValidatedEndpoint(for: profile)
        let effectiveTarget = targetURL ?? endpoint
        try EndpointURLValidator.validate(effectiveTarget)
        try enforceNetworkOptOut(for: effectiveTarget, optOut: optOutOverride ?? networkOptOut)
        guard RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: endpoint, to: effectiveTarget) else {
            throw RivetChatError.crossHostCredentialRefused(
                expectedHost: endpoint.host?.lowercased() ?? "<unknown>",
                actualHost: effectiveTarget.host?.lowercased() ?? "<unknown>"
            )
        }
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "aws-sigv4")
        guard let data = try vault.getSecret(service: service, account: account) else {
            return nil
        }
        return try JSONDecoder().decode(AWSSigV4Credentials.self, from: data)
    }

    /// Deletes AWS SigV4 credentials for `profile`.
    public func deleteAWSSigV4(for profile: ProviderProfile) throws {
        guard let endpoint = try? resolvedValidatedEndpoint(for: profile) else { return }
        let account = try pinnedProfileAccountKey(profileID: profile.id, endpoint: endpoint, kind: "aws-sigv4")
        try vault.deleteSecret(service: service, account: account)
    }

    /// Formats a masked preview of any secret string without exposing its interior bytes.
    public static func maskSecret(_ secret: String) -> String {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8 else {
            return String(repeating: "•", count: max(4, trimmed.count))
        }
        let prefix = trimmed.prefix(4)
        let suffix = trimmed.suffix(4)
        return "\(prefix)••••\(suffix)"
    }

    // MARK: - Private Pinning & Policy Helpers

    private func enforceNetworkOptOut(for url: URL, optOut: Bool) throws {
        if optOut && !EndpointURLValidator.isLoopback(url) {
            throw BYOKStreamingError.networkOptOutBlocked(url: url.absoluteString)
        }
    }

    private func resolvedValidatedEndpoint(for profile: ProviderProfile) throws -> URL {
        let deployment = try profile.resolvedDeployment()
        guard let endpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        try EndpointURLValidator.validate(endpoint)
        return endpoint
    }

    private func pinnedAccountKey(for deployment: ModelDeploymentRecord, endpoint: URL) throws -> String {
        guard let host = endpoint.host?.lowercased(), !host.isEmpty else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        let port = RedirectCredentialPolicy.effectivePort(for: endpoint) ?? 443
        return "provider:\(deployment.provider.rawValue)|host:\(host)|port:\(port)|deployment:\(deployment.id)"
    }

    private func pinnedProfileAccountKey(profileID: UUID, endpoint: URL, kind: String) throws -> String {
        guard let host = endpoint.host?.lowercased(), !host.isEmpty else {
            throw RivetChatError.missingEndpoint(provider: .customOpenAICompatible)
        }
        let port = RedirectCredentialPolicy.effectivePort(for: endpoint) ?? 443
        return "profile:\(profileID.uuidString.lowercased())|kind:\(kind)|host:\(host)|port:\(port)"
    }
}

/// Outcome of routing an `OutgoingContextPayload` through `ModelProviderRouter`.
public enum PreparedRouteResult: Codable, Hashable, Sendable {
    case localOnDevice(payload: OutgoingContextPayload, mappedEffort: MappedEffortConfiguration)
    case remoteHTTP(BuiltProviderRequest)
}

/// Deterministic provider router coordinating Apple on-device availability checks,
/// host-pinned Keychain credentials, and protocol-specific request building.
public struct ModelProviderRouter: Sendable {
    private let credentialStore: HostPinnedCredentialStore
    private let localAvailabilityProbe: @Sendable () -> LocalModelAvailabilityStatus

    public init(
        vault: any KeychainVault,
        service: String = HostPinnedCredentialStore.defaultService,
        localAvailabilityProbe: @escaping @Sendable () -> LocalModelAvailabilityStatus = AppleOnDeviceAvailability.currentStatus
    ) {
        self.credentialStore = HostPinnedCredentialStore(vault: vault, service: service)
        self.localAvailabilityProbe = localAvailabilityProbe
    }

    /// Prepares a local or remote request without ever silently falling back from on-device to cloud
    /// and without ever forwarding host-pinned credentials to an untrusted or redirected host.
    public func prepareRoute(
        payload: OutgoingContextPayload,
        deployment: ModelDeploymentRecord,
        targetURLOverride: URL? = nil,
        options: ProviderRequestOptions = ProviderRequestOptions()
    ) throws -> PreparedRouteResult {
        if deployment.provider == .appleOnDevice {
            switch localAvailabilityProbe() {
            case .available:
                let mapped = ProviderCatalog.mapEffort(options.reasoningEffort, for: deployment)
                return .localOnDevice(payload: payload, mappedEffort: mapped)
            case .unavailable(let reason, let nextStep):
                throw RivetChatError.localModelUnavailable(reason: reason, nextStep: nextStep)
            }
        }

        guard let configuredEndpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        let targetURL = targetURLOverride ?? configuredEndpoint

        let apiKey = try credentialStore.credentialForRequest(
            deployment: deployment,
            targetURL: targetURL
        )
        guard let apiKey, !apiKey.isEmpty else {
            throw RivetChatError.missingAPIKey(
                provider: deployment.provider,
                host: configuredEndpoint.host?.lowercased() ?? "<unknown>"
            )
        }

        let built = try ProviderRequestBuilder.buildRequest(
            payload: payload,
            deployment: deployment,
            apiKey: apiKey,
            options: options
        )
        return .remoteHTTP(built)
    }

    /// Evaluates whether an HTTP redirect may retain the `Authorization` / API key header.
    public func sanitizeRedirectHeaders(
        _ headers: [String: String],
        from originalURL: URL,
        to redirectURL: URL
    ) -> [String: String] {
        if RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: originalURL, to: redirectURL) {
            return headers
        }
        let sensitiveKeys: Set<String> = ["authorization", "x-api-key", "x-goog-api-key", "api-key"]
        return headers.filter { !sensitiveKeys.contains($0.key.lowercased()) }
    }
}
