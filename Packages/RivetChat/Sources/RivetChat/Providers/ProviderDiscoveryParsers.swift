import Foundation

/// Discovered model metadata returned by live provider model-listing endpoints.
public struct DiscoveredModel: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let contextWindowTokens: Int?
    public let supportsVision: Bool
    public let supportsReasoning: Bool
    public let isLoadedLocally: Bool

    public init(
        id: String,
        displayName: String,
        contextWindowTokens: Int? = nil,
        supportsVision: Bool = false,
        supportsReasoning: Bool = false,
        isLoadedLocally: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.contextWindowTokens = contextWindowTokens
        self.supportsVision = supportsVision
        self.supportsReasoning = supportsReasoning
        self.isLoadedLocally = isLoadedLocally
    }
}

/// Deterministic, side-effect-free JSON parsers and non-chat model filters for live provider model discovery.
public enum ProviderDiscoveryParsers {
    // MARK: - OpenAI-Compatible (`/models` across OpenAI, Azure, OpenRouter, DeepSeek, xAI, Groq, Mistral, Custom)

    public static func parseOpenAICompatibleModels(
        data: Data,
        preset: ProviderPreset
    ) -> [DiscoveredModel] {
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return [] }

        var rawItems: [Any] = []
        if let root = parsed as? [String: Any] {
            if let dataArr = root["data"] as? [Any] {
                rawItems = dataArr
            } else if let modelsArr = root["models"] as? [Any] {
                rawItems = modelsArr
            }
        } else if let arr = parsed as? [Any] {
            rawItems = arr
        }
        guard !rawItems.isEmpty else { return [] }

        struct Entry {
            let model: DiscoveredModel
            let created: Int
        }

        var entries: [Entry] = rawItems.compactMap { element -> Entry? in
            if let idString = element as? String {
                let id = idString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty else { return nil }
                return Entry(
                    model: DiscoveredModel(
                        id: id,
                        displayName: id,
                        contextWindowTokens: inferContextWindow(for: id),
                        supportsVision: inferSupportsVision(for: id),
                        supportsReasoning: inferSupportsReasoning(for: id)
                    ),
                    created: 0
                )
            }
            guard let item = element as? [String: Any] else { return nil }
            let rawID = (item["id"] as? String)
                ?? (item["model"] as? String)
                ?? (item["name"] as? String)
            guard let id = rawID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return nil
            }
            let created = intValue(item["created"]) ?? intValue(item["created_at"]) ?? 0

            if preset == .openRouter {
                let name = (item["name"] as? String) ?? (item["display_name"] as? String) ?? id
                let topProvider = item["top_provider"] as? [String: Any]
                let ctx = intValue(topProvider?["context_length"])
                    ?? intValue(item["context_length"])
                    ?? inferContextWindow(for: id)
                let arch = item["architecture"] as? [String: Any]
                let modalities = (arch?["input_modalities"] as? [String])?.map { $0.lowercased() } ?? []
                let modalityStr = (arch?["modality"] as? String)?.lowercased() ?? ""
                let vision = modalities.contains("image") || modalityStr.contains("image") || inferSupportsVision(for: id)
                let params = (item["supported_parameters"] as? [String])?.map { $0.lowercased() } ?? []
                let reasoning = params.contains("reasoning") || params.contains("include_reasoning") || inferSupportsReasoning(for: id)
                return Entry(
                    model: DiscoveredModel(
                        id: id,
                        displayName: name,
                        contextWindowTokens: ctx,
                        supportsVision: vision,
                        supportsReasoning: reasoning
                    ),
                    created: created
                )
            }

            let topProvider = item["top_provider"] as? [String: Any]
            let ctx = intValue(item["context_length"])
                ?? intValue(item["context_window"])
                ?? intValue(item["max_model_len"])
                ?? intValue(item["max_context_length"])
                ?? intValue(topProvider?["context_length"])
                ?? inferContextWindow(for: id)
            let name = (item["display_name"] as? String)
                ?? (item["displayName"] as? String)
                ?? (item["name"] as? String)
                ?? id
            return Entry(
                model: DiscoveredModel(
                    id: id,
                    displayName: name,
                    contextWindowTokens: ctx,
                    supportsVision: inferSupportsVision(for: id),
                    supportsReasoning: inferSupportsReasoning(for: id)
                ),
                created: created
            )
        }

        let filtered = entries.filter { !isNonChatModel($0.model.id, preset: preset) }
        if !filtered.isEmpty {
            entries = filtered
        }
        if preset == .openAI || preset == .azureOpenAI {
            entries.sort { lhs, rhs in
                if lhs.created != rhs.created { return lhs.created > rhs.created }
                return lhs.model.id < rhs.model.id
            }
        }
        return deduplicate(entries.map(\.model))
    }

    /// Filters out non-chat models (embeddings, whisper, TTS, image generation, moderation, OCR, etc.).
    public static func isNonChatModel(_ modelID: String, preset: ProviderPreset) -> Bool {
        let lower = modelID.lowercased()
        switch preset {
        case .openAI, .azureOpenAI:
            let excluded = [
                "embedding", "whisper", "tts", "dall-e", "moderation",
                "omni-moderation", "babbage", "davinci", "realtime",
                "transcribe", "sora", "audio-preview", "gpt-image"
            ]
            return excluded.contains(where: { lower.contains($0) })
        case .groq:
            let excluded = ["whisper", "playai-tts", "guard", "prompt-guard"]
            return excluded.contains(where: { lower.contains($0) })
        case .mistral:
            let excluded = ["embed", "moderation", "ocr"]
            return excluded.contains(where: { lower.contains($0) })
        case .xAI:
            let excluded = ["grok-2-image", "imagine"]
            return excluded.contains(where: { lower.contains($0) })
        case .awsBedrock:
            let excluded = [
                "embed", "rerank", "nova-canvas", "nova-reel", "nova-sonic",
                "stable-", "sdxl", "titan-image", "twelvelabs"
            ]
            return excluded.contains(where: { lower.contains($0) })
        default:
            return false
        }
    }

    // MARK: - Anthropic Paginated `/v1/models`

    public static func parseAnthropicModels(
        data: Data
    ) -> (models: [DiscoveredModel], hasMore: Bool, lastID: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            return ([], false, nil)
        }
        let models: [DiscoveredModel] = items.compactMap { item in
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return nil }
            let displayName = (item["display_name"] as? String) ?? id
            let ctx = intValue(item["max_input_tokens"])
                ?? intValue(item["context_window"])
                ?? inferContextWindow(for: id)
            return DiscoveredModel(
                id: id,
                displayName: displayName,
                contextWindowTokens: ctx,
                supportsVision: inferSupportsVision(for: id),
                supportsReasoning: inferSupportsReasoning(for: id)
            )
        }
        let hasMore = (root["has_more"] as? Bool) == true
        let lastID = (root["last_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (deduplicate(models), hasMore, lastID?.isEmpty == false ? lastID : nil)
    }

    // MARK: - Gemini Paginated `/v1beta/models` (filtering `generateContent`)

    public static func parseGeminiModels(
        data: Data
    ) -> (models: [DiscoveredModel], nextPageToken: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["models"] as? [[String: Any]] else {
            return ([], nil)
        }
        let models: [DiscoveredModel] = items.compactMap { item in
            guard let fullName = item["name"] as? String else { return nil }
            if let methods = item["supportedGenerationMethods"] as? [String],
               !methods.contains("generateContent") {
                return nil
            }
            let cleanID = fullName.hasPrefix("models/")
                ? String(fullName.dropFirst("models/".count))
                : fullName
            guard !cleanID.isEmpty else { return nil }
            let displayName = (item["displayName"] as? String) ?? cleanID
            let ctx = intValue(item["inputTokenLimit"]) ?? inferContextWindow(for: cleanID)
            let jsonThinking = (item["thinking"] as? Bool) == true
            return DiscoveredModel(
                id: cleanID,
                displayName: displayName,
                contextWindowTokens: ctx,
                supportsVision: inferSupportsVision(for: cleanID),
                supportsReasoning: jsonThinking || inferSupportsReasoning(for: cleanID)
            )
        }
        let token = (root["nextPageToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (deduplicate(models), token?.isEmpty == false ? token : nil)
    }

    // MARK: - AWS Bedrock Control Plane (`inference-profiles` + `foundation-models`)

    public static func parseBedrockInferenceProfiles(
        data: Data
    ) -> (models: [DiscoveredModel], nextToken: String?) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let summaries = root["inferenceProfileSummaries"] as? [[String: Any]] else {
            return ([], nil)
        }
        let models: [DiscoveredModel] = summaries.compactMap { item in
            if let status = item["status"] as? String,
               status.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "ACTIVE" {
                return nil
            }
            guard let id = (item["inferenceProfileId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  !isNonChatModel(id, preset: .awsBedrock) else {
                return nil
            }
            let rawName = (item["inferenceProfileName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (rawName?.isEmpty == false) ? (rawName ?? id) : id
            return DiscoveredModel(
                id: id,
                displayName: displayName,
                contextWindowTokens: inferContextWindow(for: id),
                supportsVision: inferSupportsVision(for: id),
                supportsReasoning: inferSupportsReasoning(for: id)
            )
        }
        let token = (root["nextToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (deduplicate(models), token?.isEmpty == false ? token : nil)
    }

    public static func parseBedrockFoundationModels(data: Data) -> [DiscoveredModel] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let summaries = root["modelSummaries"] as? [[String: Any]] else {
            return []
        }
        let models: [DiscoveredModel] = summaries.compactMap { item in
            guard let id = (item["modelId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  !isNonChatModel(id, preset: .awsBedrock) else {
                return nil
            }
            let inferenceTypes = (item["inferenceTypesSupported"] as? [String] ?? []).map { $0.uppercased() }
            guard inferenceTypes.contains("ON_DEMAND") else { return nil }
            if let streaming = item["responseStreamingSupported"] as? Bool, !streaming {
                return nil
            }
            let providerName = (item["providerName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let modelName = (item["modelName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName: String
            if !modelName.isEmpty && !providerName.isEmpty && !modelName.lowercased().hasPrefix(providerName.lowercased()) {
                displayName = "\(providerName) \(modelName)"
            } else if !modelName.isEmpty {
                displayName = modelName
            } else {
                displayName = id
            }
            let modalities = (item["inputModalities"] as? [String] ?? []).map { $0.uppercased() }
            let vision = modalities.contains("IMAGE") || inferSupportsVision(for: id)
            return DiscoveredModel(
                id: id,
                displayName: displayName,
                contextWindowTokens: inferContextWindow(for: id),
                supportsVision: vision,
                supportsReasoning: inferSupportsReasoning(for: id)
            )
        }
        return deduplicate(models)
    }

    // MARK: - Ollama (`/api/tags`) & LM Studio (`/api/v0/models`)

    public static func parseOllamaTags(data: Data) -> [DiscoveredModel] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return []
        }
        let parsed: [DiscoveredModel] = models.compactMap { item in
            let rawID = (item["name"] as? String) ?? (item["model"] as? String)
            guard let id = rawID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return nil
            }
            let details = item["details"] as? [String: Any]
            let paramSize = (details?["parameter_size"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName: String
            if let paramSize, !paramSize.isEmpty, !id.lowercased().contains(paramSize.lowercased()) {
                displayName = "\(id) (\(paramSize))"
            } else {
                displayName = id
            }
            let ctx = intValue(item["context_length"]) ?? intValue(details?["context_length"])
            return DiscoveredModel(
                id: id,
                displayName: displayName,
                contextWindowTokens: ctx,
                supportsVision: inferSupportsVision(for: id),
                supportsReasoning: inferSupportsReasoning(for: id),
                isLoadedLocally: true
            )
        }
        return deduplicate(parsed)
    }

    public static func parseLMStudioModels(data: Data) -> [DiscoveredModel] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else {
            return []
        }
        let parsed: [DiscoveredModel] = items.compactMap { item in
            guard let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else {
                return nil
            }
            let modelType = (item["type"] as? String)?.lowercased() ?? ""
            if modelType == "embeddings" || modelType == "embedding" { return nil }
            let ctx = intValue(item["max_context_length"])
                ?? intValue(item["loaded_context_length"])
                ?? intValue(item["context_length"])
            let state = (item["state"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let loaded = (state == "loaded")
            return DiscoveredModel(
                id: id,
                displayName: loaded ? "\(id) (Loaded)" : id,
                contextWindowTokens: ctx,
                supportsVision: (modelType == "vlm") || inferSupportsVision(for: id),
                supportsReasoning: inferSupportsReasoning(for: id),
                isLoadedLocally: loaded
            )
        }
        return deduplicate(parsed)
    }

    // MARK: - Helpers

    public static func deduplicate(_ models: [DiscoveredModel]) -> [DiscoveredModel] {
        var seen: Set<String> = []
        var unique: [DiscoveredModel] = []
        unique.reserveCapacity(models.count)
        for model in models where seen.insert(model.id).inserted {
            unique.append(model)
        }
        return unique
    }

    private static func inferContextWindow(for id: String) -> Int? {
        let lower = id.lowercased()
        if lower.contains("gemini") { return 1_048_576 }
        if lower.contains("gpt-4.1") || lower.contains("nova-premier") || lower.contains("llama4") { return 1_000_000 }
        if lower.contains("gpt-5") { return 400_000 }
        if lower.contains("nova-pro") || lower.contains("nova-lite") || lower.contains("nova-2") { return 300_000 }
        if lower.contains("grok-4") || lower.contains("codestral") { return 256_000 }
        if lower.contains("claude") || lower.contains("o3") || lower.contains("o4") { return 200_000 }
        if lower.contains("deepseek") || lower.contains("llama") || lower.contains("mistral") { return 128_000 }
        return nil
    }

    private static func inferSupportsVision(for id: String) -> Bool {
        let lower = id.lowercased()
        return lower.contains("claude-3") || lower.contains("claude-sonnet-4")
            || lower.contains("claude-opus-4") || lower.contains("claude-haiku-4")
            || lower.contains("gpt-4") || lower.contains("gpt-5")
            || lower.contains("o3") || lower.contains("o4")
            || lower.contains("gemini") || lower.contains("grok-4")
            || lower.contains("pixtral") || lower.contains("nova")
            || lower.contains("vision") || lower.contains("llava") || lower.contains("-vl")
    }

    private static func inferSupportsReasoning(for id: String) -> Bool {
        let lower = id.lowercased()
        return lower.contains("o1") || lower.contains("o3") || lower.contains("o4")
            || lower.contains("gpt-5") || lower.contains("reasoner") || lower.contains("-r1")
            || lower.contains("claude-sonnet-4") || lower.contains("claude-opus-4")
            || lower.contains("claude-haiku-4") || lower.contains("claude-3-7")
            || lower.contains("gemini-2.5") || lower.contains("thinking")
            || lower.contains("qwq") || lower.contains("magistral") || lower.contains("qwen3")
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let d = raw as? Double, d.isFinite, d >= Double(Int.min), d < Double(Int.max) { return Int(d) }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
