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
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1" || host == "::1") {
            return true
        }
        return false
    }
}

/// Host-pinned Keychain credential manager backed by `RivetCore.KeychainVault`.
/// Refuses to emit a credential to any host, scheme, or port different from the deployment's pinned endpoint.
public struct HostPinnedCredentialStore: Sendable {
    public static let defaultService = "com.rivet.chat.provider-credentials"

    private let vault: any KeychainVault
    private let service: String

    public init(vault: any KeychainVault, service: String = defaultService) {
        self.vault = vault
        self.service = service
    }

    /// Stores `apiKey` in Keychain pinned to `deployment`'s exact endpoint host and port.
    public func storeAPIKey(_ apiKey: String, for deployment: ModelDeploymentRecord) throws {
        guard let endpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        guard RedirectCredentialPolicy.isSecureOrLoopback(endpoint) else {
            throw RivetChatError.insecureEndpointScheme(url: endpoint.absoluteString)
        }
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
    /// Throws `RivetChatError.crossHostCredentialRefused` if `targetURL` points to a different host.
    public func credentialForRequest(
        deployment: ModelDeploymentRecord,
        targetURL: URL
    ) throws -> String? {
        guard let expectedEndpoint = deployment.endpointURL else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        guard RedirectCredentialPolicy.isSecureOrLoopback(targetURL) else {
            throw RivetChatError.insecureEndpointScheme(url: targetURL.absoluteString)
        }
        guard RedirectCredentialPolicy.shouldForwardAuthorizationHeader(from: expectedEndpoint, to: targetURL) else {
            throw RivetChatError.crossHostCredentialRefused(
                expectedHost: expectedEndpoint.host?.lowercased() ?? "<unknown>",
                actualHost: targetURL.host?.lowercased() ?? "<unknown>"
            )
        }
        let account = try pinnedAccountKey(for: deployment, endpoint: expectedEndpoint)
        return try vault.getSecretString(service: service, account: account)
    }

    private func pinnedAccountKey(for deployment: ModelDeploymentRecord, endpoint: URL) throws -> String {
        guard let host = endpoint.host?.lowercased(), !host.isEmpty else {
            throw RivetChatError.missingEndpoint(provider: deployment.provider)
        }
        let port = RedirectCredentialPolicy.effectivePort(for: endpoint) ?? 443
        return "provider:\(deployment.provider.rawValue)|host:\(host)|port:\(port)|deployment:\(deployment.id)"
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
