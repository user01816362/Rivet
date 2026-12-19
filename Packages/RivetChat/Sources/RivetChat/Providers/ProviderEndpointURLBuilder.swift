import Foundation

/// Idempotent `URLComponents`-based endpoint URL builders for every supported provider protocol
/// and discovery API (OpenAI Chat/Responses, Azure OpenAI, Anthropic, Gemini, Bedrock, Ollama, LM Studio).
public enum ProviderEndpointURLBuilder {
    // MARK: - OpenAI & Azure OpenAI

    public static func isLegacyAzureDeploymentURL(_ url: URL) -> Bool {
        url.path.lowercased().contains("/openai/deployments/")
    }

    public static func resolveOpenAIBaseURL(
        baseURL: URL,
        preset: ProviderPreset = .openAI
    ) -> URL {
        var components = normalizedBaseComponents(
            from: baseURL,
            stripSuffixes: ["/chat/completions", "/responses", "/models", "/api/tags", "/api/chat", "/api/v0/models"]
        )
        let lowerPath = components.path.lowercased()
        let hasAPIVersion = components.queryItems?.contains(where: { $0.name.lowercased() == "api-version" }) == true
        if preset == .azureOpenAI {
            if lowerPath.isEmpty {
                components.path = "/openai/v1"
            } else if lowerPath == "/openai" && !hasAPIVersion {
                components.path = "/openai/v1"
            }
        } else if components.path.isEmpty {
            components.path = "/v1"
        }
        return components.url ?? baseURL
    }

    public static func resolveOpenAIChatURL(
        baseURL: URL,
        preset: ProviderPreset = .openAI,
        azureAPIVersion: String? = nil
    ) -> URL {
        let normalized = resolveOpenAIBaseURL(baseURL: baseURL, preset: preset)
        guard var components = URLComponents(url: normalized, resolvingAgainstBaseURL: false) else {
            return normalized
        }
        components.path += "/chat/completions"
        applyAzureAPIVersionIfNeeded(to: &components, preset: preset, apiVersion: azureAPIVersion)
        return components.url ?? normalized
    }

    public static func resolveOpenAIResponsesURL(
        baseURL: URL,
        preset: ProviderPreset = .openAI,
        azureAPIVersion: String? = nil
    ) -> URL {
        let normalized = resolveOpenAIBaseURL(baseURL: baseURL, preset: preset)
        guard var components = URLComponents(url: normalized, resolvingAgainstBaseURL: false) else {
            return normalized
        }
        components.path += "/responses"
        applyAzureAPIVersionIfNeeded(to: &components, preset: preset, apiVersion: azureAPIVersion)
        return components.url ?? normalized
    }

    public static func resolveOpenAIModelsURL(
        baseURL: URL,
        preset: ProviderPreset = .openAI,
        azureAPIVersion: String? = nil
    ) -> URL {
        let normalized = resolveOpenAIBaseURL(baseURL: baseURL, preset: preset)
        guard var components = URLComponents(url: normalized, resolvingAgainstBaseURL: false) else {
            return normalized
        }
        components.path += "/models"
        applyAzureAPIVersionIfNeeded(to: &components, preset: preset, apiVersion: azureAPIVersion)
        return components.url ?? normalized
    }

    public static func resolveOpenRouterKeyURL(baseURL: URL) -> URL {
        let normalized = resolveOpenAIBaseURL(baseURL: baseURL, preset: .openRouter)
        guard var components = URLComponents(url: normalized, resolvingAgainstBaseURL: false) else {
            return normalized
        }
        components.path += "/key"
        return components.url ?? normalized
    }

    // MARK: - Anthropic

    public static func resolveAnthropicMessagesURL(baseURL: URL) -> URL {
        var components = resolveAnthropicBaseComponents(baseURL: baseURL)
        components.path += "/messages"
        return components.url ?? baseURL
    }

    public static func resolveAnthropicModelsURL(
        baseURL: URL,
        limit: Int? = 1000,
        afterID: String? = nil
    ) -> URL {
        var components = resolveAnthropicBaseComponents(baseURL: baseURL)
        components.path += "/models"
        var updates: [(String, String?)] = []
        if let limit {
            updates.append(("limit", String(limit)))
        }
        if let afterID, !afterID.isEmpty {
            updates.append(("after_id", afterID))
        } else if limit != nil {
            updates.append(("after_id", nil))
        }
        if !updates.isEmpty {
            components.queryItems = mergeQueryItems(components.queryItems, setting: updates)
        }
        return components.url ?? baseURL
    }

    // MARK: - Gemini

    public static func resolveGeminiStreamURL(baseURL: URL, modelID: String) throws -> URL {
        var components = resolveGeminiBaseComponents(baseURL: baseURL)
        let encodedModel = encodedGeminiModelSegment(modelID)
        let basePercentPath = components.percentEncodedPath
        components.percentEncodedPath = "\(basePercentPath)/models/\(encodedModel):streamGenerateContent"
        components.queryItems = mergeQueryItems(components.queryItems, setting: [("alt", "sse")])
        guard let url = components.url else {
            throw RivetChatError.missingEndpoint(provider: .gemini)
        }
        return url
    }

    public static func resolveGeminiGenerateURL(baseURL: URL, modelID: String) throws -> URL {
        var components = resolveGeminiBaseComponents(baseURL: baseURL)
        let encodedModel = encodedGeminiModelSegment(modelID)
        let basePercentPath = components.percentEncodedPath
        components.percentEncodedPath = "\(basePercentPath)/models/\(encodedModel):generateContent"
        components.queryItems = mergeQueryItems(components.queryItems, setting: [("alt", nil)])
        guard let url = components.url else {
            throw RivetChatError.missingEndpoint(provider: .gemini)
        }
        return url
    }

    public static func resolveGeminiModelsURL(
        baseURL: URL,
        pageSize: Int = 1000,
        pageToken: String? = nil
    ) -> URL {
        var components = resolveGeminiBaseComponents(baseURL: baseURL)
        components.path += "/models"
        let token = (pageToken?.isEmpty == false) ? pageToken : nil
        components.queryItems = mergeQueryItems(
            components.queryItems,
            setting: [("pageSize", String(pageSize)), ("pageToken", token), ("alt", nil)]
        )
        return components.url ?? baseURL
    }

    // MARK: - AWS Bedrock

    public static func validateAWSRegion(_ rawRegion: String) throws -> String {
        let candidate = rawRegion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isValid = !candidate.isEmpty
            && candidate.count <= 64
            && !candidate.hasPrefix("-")
            && !candidate.hasSuffix("-")
            && !candidate.contains("--")
            && candidate.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 0x61 && scalar.value <= 0x7A)
                    || (scalar.value >= 0x30 && scalar.value <= 0x39)
                    || scalar.value == 0x2D
            }
        guard isValid else {
            throw RivetChatError.missingRegion(provider: .awsBedrock)
        }
        return candidate
    }

    public static func resolveBedrockConverseStreamURL(
        region: String,
        modelID: String
    ) throws -> (url: URL, wirePath: String) {
        let validRegion = try validateAWSRegion(region)
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw RivetChatError.requestEncodingFailed(reason: "AWS Bedrock model ID cannot be empty.")
        }
        let encodedModel = AWSSigV4Signer.awsURIEncode(trimmedModel, encodeSlash: true)
        let wirePath = "/model/\(encodedModel)/converse-stream"
        let url = try buildBedrockURL(
            host: "bedrock-runtime.\(validRegion).amazonaws.com",
            wirePercentEncodedPath: wirePath,
            queryParameters: []
        )
        return (url, wirePath)
    }

    public static func resolveBedrockConverseURL(
        region: String,
        modelID: String
    ) throws -> (url: URL, wirePath: String) {
        let validRegion = try validateAWSRegion(region)
        let trimmedModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw RivetChatError.requestEncodingFailed(reason: "AWS Bedrock model ID cannot be empty.")
        }
        let encodedModel = AWSSigV4Signer.awsURIEncode(trimmedModel, encodeSlash: true)
        let wirePath = "/model/\(encodedModel)/converse"
        let url = try buildBedrockURL(
            host: "bedrock-runtime.\(validRegion).amazonaws.com",
            wirePercentEncodedPath: wirePath,
            queryParameters: []
        )
        return (url, wirePath)
    }

    public static func buildBedrockURL(
        host: String,
        wirePercentEncodedPath: String,
        queryParameters: [(String, String)]
    ) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.percentEncodedPath = wirePercentEncodedPath
        if !queryParameters.isEmpty {
            let encoded = queryParameters.map { name, value in
                "\(AWSSigV4Signer.awsURIEncode(name, encodeSlash: true))=\(AWSSigV4Signer.awsURIEncode(value, encodeSlash: true))"
            }.joined(separator: "&")
            components.percentEncodedQuery = encoded
        }
        guard let url = components.url else {
            throw RivetChatError.missingEndpoint(provider: .awsBedrock)
        }
        return url
    }

    // MARK: - Ollama & LM Studio

    public static func resolveOllamaTagsURL(baseURL: URL) -> URL {
        var components = normalizedBaseComponents(
            from: baseURL,
            stripSuffixes: ["/chat/completions", "/responses", "/models", "/api/tags", "/api/show", "/api/chat", "/api/v0/models", "/v1"]
        )
        components.path += "/api/tags"
        return components.url ?? baseURL
    }

    public static func resolveLMStudioModelsURL(baseURL: URL) -> URL {
        var components = normalizedBaseComponents(
            from: baseURL,
            stripSuffixes: ["/chat/completions", "/responses", "/models", "/api/tags", "/api/show", "/api/chat", "/api/v0/models", "/v1"]
        )
        components.path += "/api/v0/models"
        return components.url ?? baseURL
    }

    // MARK: - Private Helpers

    private static func applyAzureAPIVersionIfNeeded(
        to components: inout URLComponents,
        preset: ProviderPreset,
        apiVersion: String?
    ) {
        guard preset == .azureOpenAI,
              let apiVersion = apiVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !apiVersion.isEmpty else {
            return
        }
        let isLegacy = components.path.lowercased().contains("/openai/deployments/")
        guard isLegacy else { return }
        if !(components.queryItems?.contains(where: { $0.name.lowercased() == "api-version" }) ?? false) {
            components.queryItems = mergeQueryItems(components.queryItems, setting: [("api-version", apiVersion)])
        }
    }

    private static func normalizedBaseComponents(
        from baseURL: URL,
        stripSuffixes: [String]
    ) -> URLComponents {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var path = components.path
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }

        let orderedSuffixes = stripSuffixes.sorted { $0.count > $1.count }
        var stripped = true
        while stripped {
            stripped = false
            let lower = path.lowercased()
            for suffix in orderedSuffixes {
                if lower.hasSuffix(suffix) {
                    path = String(path.dropLast(suffix.count))
                    while path.hasSuffix("/") { path.removeLast() }
                    stripped = true
                    break
                }
            }
        }
        while let range = path.range(of: "/v1/v1", options: .caseInsensitive) {
            path.replaceSubrange(range, with: "/v1")
        }
        components.path = path
        return components
    }

    private static func resolveAnthropicBaseComponents(baseURL: URL) -> URLComponents {
        var components = normalizedBaseComponents(from: baseURL, stripSuffixes: ["/messages", "/models"])
        if !pathEndsWithVersionSegment(components.path) {
            components.path += "/v1"
        }
        return components
    }

    private static func resolveGeminiBaseComponents(baseURL: URL) -> URLComponents {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        var path = components.path
        while path.contains("//") { path = path.replacingOccurrences(of: "//", with: "/") }
        while path.hasSuffix("/") { path.removeLast() }

        if let modelsRange = path.range(of: "/models/", options: .caseInsensitive) {
            path = String(path[..<modelsRange.lowerBound])
        } else if path.lowercased().hasSuffix("/models") {
            path = String(path.dropLast("/models".count))
        }
        while path.hasSuffix("/") { path.removeLast() }

        let hostLower = components.host?.lowercased() ?? ""
        let pathLower = path.lowercased()
        if hostLower.contains("aiplatform.googleapis.com") || pathLower.contains("/publishers/google") {
            if !pathLower.contains("/publishers/google") {
                path = path.isEmpty ? "/v1/publishers/google" : "\(path)/publishers/google"
            }
        } else if !pathEndsWithGeminiVersionSegment(path) {
            path += "/v1beta"
        }
        components.path = path
        return components
    }

    private static func encodedGeminiModelSegment(_ modelID: String) -> String {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("models/") ? String(trimmed.dropFirst("models/".count)) : trimmed
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/:?#[]@"))
        return bare.addingPercentEncoding(withAllowedCharacters: allowed) ?? bare
    }

    private static func pathEndsWithVersionSegment(_ path: String) -> Bool {
        guard let last = path.split(separator: "/").last?.lowercased(),
              last.hasPrefix("v"),
              last.count >= 2 else { return false }
        return last.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func pathEndsWithGeminiVersionSegment(_ path: String) -> Bool {
        guard let last = path.split(separator: "/").last?.lowercased() else { return false }
        if last == "v1" || last == "v1beta" || last == "v1alpha" { return true }
        guard last.hasPrefix("v"), last.count >= 2 else { return false }
        let rest = last.dropFirst()
        let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
        guard !digits.isEmpty else { return false }
        let tail = rest.dropFirst(digits.count)
        return tail.isEmpty || tail == "beta" || tail == "alpha"
    }

    private static func mergeQueryItems(
        _ existing: [URLQueryItem]?,
        setting updates: [(name: String, value: String?)]
    ) -> [URLQueryItem]? {
        var items = existing ?? []
        for (name, value) in updates {
            items.removeAll { $0.name == name }
            if let value {
                items.append(URLQueryItem(name: name, value: value))
            }
        }
        return items.isEmpty ? nil : items
    }
}
