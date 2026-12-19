import Foundation
import RivetCore
import Testing
@testable import RivetChat

@Suite("Provider Profiles, Endpoint Validator, Keychain & Discovery")
struct ProviderProfilesAndDiscoveryTests {
    @Test("All 14 ProviderPreset cases provide consistent metadata and defaults")
    func providerPresetCatalogCompleteness() {
        #expect(ProviderPreset.allCases.count == 14)
        #expect(ProviderPreset.appleOnDevice.supportsAPIKey == false)
        #expect(ProviderPreset.appleOnDevice.allowsKeylessLocal == true)
        #expect(ProviderPreset.ollama.allowsKeylessLocal == true)
        #expect(ProviderPreset.lmStudio.allowsKeylessLocal == true)
        #expect(ProviderPreset.custom.allowsKeylessLocal == true)
        #expect(ProviderPreset.anthropic.defaultProtocol == .anthropicMessagesSSE)
        #expect(ProviderPreset.anthropic.defaultAuthMode == .xAPIKey)
        #expect(ProviderPreset.awsBedrock.defaultProtocol == .bedrockConverseEventStream)
        #expect(ProviderPreset.awsBedrock.defaultAuthMode == .awsSigV4)
        #expect(ProviderPreset.gemini.defaultProtocol == .geminiGenerateContentSSE)
        #expect(ProviderPreset.openAI.defaultAuthMode == .bearer)
        for preset in ProviderPreset.allCases {
            #expect(!preset.displayName.isEmpty)
            #expect(!preset.defaultModelID.isEmpty)
            #expect(!preset.symbolName.isEmpty)
        }
    }

    @Test("ProviderProfileStore supports unlimited custom/multi-account CRUD, routing clamping, and JSON persistence")
    func providerProfileStoreCRUDAndPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-profile-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fileURL = tempDir.appendingPathComponent("profiles.json")

        let store = ProviderProfileStore(fileURL: fileURL)
        let initial = await store.allProfiles()
        #expect(initial.count == 9)
        #expect(await store.activeProfile().id == ProviderProfileStore.appleOnDeviceProfileID)

        // Add multiple custom/local and multi-account cloud profiles
        let workOpenAI = ProviderProfile(
            displayName: "OpenAI Work",
            preset: .openAI,
            selectedModelID: "gpt-5",
            openAIUseResponsesAPI: true,
            openAIOrganization: "org-work-123"
        )
        let lanOllama = ProviderProfile(
            displayName: "Mac Studio Ollama",
            preset: .ollama,
            baseURLString: "http://192.168.1.42:11434/v1",
            selectedModelID: "qwen2.5-coder:32b"
        )
        let addedWork = try await store.addProfile(workOpenAI)
        let addedLAN = try await store.addProfile(lanOllama)
        #expect(await store.allProfiles().count == 11)

        // Duplicate profile
        let duplicated = try await store.duplicateProfile(id: addedWork.id, newDisplayName: "OpenAI Sandbox")
        #expect(duplicated.id != addedWork.id)
        #expect(duplicated.isBuiltIn == false)
        #expect(duplicated.displayName == "OpenAI Sandbox")

        // Update profile & record test latency
        var modified = addedLAN
        modified.selectedModelID = "deepseek-r1:14b"
        _ = try await store.updateProfile(modified)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        try await store.recordTestResult(profileID: addedLAN.id, testedAt: now, latencyMs: 42)
        let fetchedLAN = await store.profile(id: addedLAN.id)
        #expect(fetchedLAN?.selectedModelID == "deepseek-r1:14b")
        #expect(fetchedLAN?.lastTestLatencyMs == 42)

        // Set active, fallback, and clamped routing config
        try await store.setActiveProfile(id: addedWork.id)
        try await store.setFallback(profileID: addedLAN.id, modelID: "deepseek-r1:14b")
        try await store.updateRoutingSettings(maxToolTurns: 999, enableAutoCheckpoint: false)
        let routing = await store.routingConfig()
        #expect(routing.activeProfileID == addedWork.id)
        #expect(routing.fallbackProfileID == addedLAN.id)
        #expect(routing.maxToolTurns == 100)
        #expect(routing.enableAutoCheckpoint == false)

        // Reload from disk in a brand-new actor instance
        let reloaded = ProviderProfileStore(fileURL: fileURL)
        #expect(await reloaded.allProfiles().count == 12)
        #expect(await reloaded.activeProfile().id == addedWork.id)
        #expect(await reloaded.routingConfig().maxToolTurns == 100)

        // Delete active profile falls back cleanly & clears matching fallback
        try await reloaded.deleteProfile(id: addedLAN.id)
        #expect(await reloaded.routingConfig().fallbackProfileID == nil)
        try await reloaded.deleteProfile(id: addedWork.id)
        #expect(await reloaded.activeProfile().id != addedWork.id)
    }

    @Test("ProviderProfile.resolvedDeployment constructs exact wire URLs for every protocol")
    func resolvedDeploymentURLConstruction() throws {
        let openAIChat = ProviderProfile(preset: .openAI, selectedModelID: "gpt-4.1", openAIUseResponsesAPI: false)
        #expect(try openAIChat.resolvedDeployment().endpointURL?.absoluteString == "https://api.openai.com/v1/chat/completions")

        let openAIResp = ProviderProfile(preset: .openAI, selectedModelID: "gpt-5", openAIUseResponsesAPI: true)
        let respDeployment = try openAIResp.resolvedDeployment()
        #expect(respDeployment.streamingProtocol == .openAIResponsesSSE)
        #expect(respDeployment.endpointURL?.absoluteString == "https://api.openai.com/v1/responses")

        let anthropic = ProviderProfile(preset: .anthropic, selectedModelID: "claude-sonnet-4-6")
        #expect(try anthropic.resolvedDeployment().endpointURL?.absoluteString == "https://api.anthropic.com/v1/messages")

        let gemini = ProviderProfile(preset: .gemini, selectedModelID: "gemini-2.5-pro")
        #expect(
            try gemini.resolvedDeployment().endpointURL?.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse"
        )

        let bedrock = ProviderProfile(
            preset: .awsBedrock,
            selectedModelID: "us.anthropic.claude-sonnet-4-6-v1:0",
            awsRegion: "us-west-2"
        )
        let bedrockDeployment = try bedrock.resolvedDeployment()
        #expect(bedrockDeployment.region == "us-west-2")
        #expect(
            bedrockDeployment.endpointURL?.absoluteString
                == "https://bedrock-runtime.us-west-2.amazonaws.com/model/us.anthropic.claude-sonnet-4-6-v1%3A0/converse-stream"
        )

        let azureModern = ProviderProfile(
            preset: .azureOpenAI,
            baseURLString: "https://my-resource.openai.azure.com",
            selectedModelID: "gpt-4.1"
        )
        #expect(
            try azureModern.resolvedDeployment().endpointURL?.absoluteString
                == "https://my-resource.openai.azure.com/openai/v1/chat/completions"
        )

        let azureLegacy = ProviderProfile(
            preset: .azureOpenAI,
            baseURLString: "https://my-resource.openai.azure.com/openai/deployments/prod-gpt4",
            selectedModelID: "prod-gpt4",
            azureAPIVersion: "2025-03-01-preview"
        )
        #expect(
            try azureLegacy.resolvedDeployment().endpointURL?.absoluteString
                == "https://my-resource.openai.azure.com/openai/deployments/prod-gpt4/chat/completions?api-version=2025-03-01-preview"
        )
    }

    @Test("ProviderExtraHeader rejects CRLF injection and forbidden HTTP headers")
    func extraHeaderValidation() {
        #expect(ProviderExtraHeader.isValidHeaderName("X-Custom-Gateway") == true)
        #expect(ProviderExtraHeader.isValidHeaderName("anthropic-beta") == true)
        #expect(ProviderExtraHeader.isValidHeaderName("Host") == false)
        #expect(ProviderExtraHeader.isValidHeaderName("Cookie") == false)
        #expect(ProviderExtraHeader.isValidHeaderName("Transfer-Encoding") == false)
        #expect(ProviderExtraHeader.isValidHeaderName("X-Bad\r\nInjected") == false)
        #expect(ProviderExtraHeader.sanitizeHeaderValue("val\r\nEvil: 1") == "valEvil: 1")
    }

    @Test("EndpointURLValidator classifies HTTPS, loopback, RFC1918, link-local, .local, and rejects unsafe URLs")
    func endpointURLValidatorClassification() {
        #expect(EndpointURLValidator.classify("https://api.openai.com/v1") == .httpsRemote)
        #expect(EndpointURLValidator.classify("http://localhost:11434/v1") == .loopbackHTTP)
        #expect(EndpointURLValidator.classify("http://127.0.0.1:1234/v1") == .loopbackHTTP)
        #expect(EndpointURLValidator.classify("http://127.42.0.5:8080/v1") == .loopbackHTTP)
        #expect(EndpointURLValidator.classify("http://[::1]:11434/v1") == .loopbackHTTP)
        #expect(EndpointURLValidator.classify("http://10.0.1.5:11434/v1") == .localLANHTTP)
        #expect(EndpointURLValidator.classify("http://172.16.0.10:8000/v1") == .localLANHTTP)
        #expect(EndpointURLValidator.classify("http://172.31.255.1:8000/v1") == .localLANHTTP)
        #expect(EndpointURLValidator.classify("http://192.168.1.99:11434/v1") == .localLANHTTP)
        #expect(EndpointURLValidator.classify("http://169.254.12.34:11434/v1") == .localLANHTTP)
        #expect(EndpointURLValidator.classify("http://mac-studio.local:11434/v1") == .localLANHTTP)

        // Rejections
        #expect(EndpointURLValidator.classify("http://api.openai.com/v1").isValid == false)
        #expect(EndpointURLValidator.classify("http://172.32.0.1:8000/v1").isValid == false)
        #expect(EndpointURLValidator.classify("https://user:pass@api.openai.com/v1").isValid == false)
        #expect(EndpointURLValidator.classify("https://api.openai.com/v1#frag").isValid == false)
        #expect(EndpointURLValidator.classify("ftp://127.0.0.1/models").isValid == false)
        #expect(EndpointURLValidator.classify("").isValid == false)
    }

    @Test("HostPinnedCredentialStore supports per-profile API keys, AWS SigV4, private LAN HTTP, and networkOptOut")
    func hostPinnedCredentialStorePerProfileAndOptOut() throws {
        let vault = InMemoryKeychainVault()
        let store = HostPinnedCredentialStore(vault: vault)

        let lanProfile = ProviderProfile(
            displayName: "LAN Server",
            preset: .custom,
            baseURLString: "http://192.168.1.50:8080/v1",
            authMode: .bearer
        )
        try store.saveProfileAPIKey("sk-lan-secret-9876", for: lanProfile)
        #expect(try store.loadProfileAPIKey(for: lanProfile) == "sk-lan-secret-9876")
        #expect(try store.maskedAPIKeyPreview(for: lanProfile) == "sk-l••••9876")

        // Cross-host target URL is strictly refused
        let evilURL = try #require(URL(string: "http://192.168.1.51:8080/v1/chat/completions"))
        #expect(throws: RivetChatError.crossHostCredentialRefused(expectedHost: "192.168.1.50", actualHost: "192.168.1.51")) {
            _ = try store.loadProfileAPIKey(for: lanProfile, targetURL: evilURL)
        }

        // networkOptOut blocks non-loopback LAN endpoints
        #expect(throws: BYOKStreamingError.networkOptOutBlocked(url: "http://192.168.1.50:8080/v1/chat/completions")) {
            _ = try store.loadProfileAPIKey(for: lanProfile, networkOptOut: true)
        }

        // AWS SigV4 credentials round-trip
        let bedrock = ProviderProfile(preset: .awsBedrock, awsRegion: "us-east-1")
        let creds = AWSSigV4Credentials(accessKeyID: "AKIAEXAMPLE123", secretAccessKey: "secret-key-xyz", sessionToken: "sess-1")
        try store.saveAWSSigV4(creds, for: bedrock)
        #expect(try store.loadAWSSigV4(for: bedrock) == creds)
        try store.deleteAWSSigV4(for: bedrock)
        #expect(try store.loadAWSSigV4(for: bedrock) == nil)
    }

    @Test("ProviderDiscoveryParsers parse all provider formats, filter non-chat models, and ProviderModelCache honors TTL")
    func discoveryParsersAndDiskCache() async throws {
        // OpenAI with non-chat models filtered out
        let openAIJSON = Data("""
        {
          "data": [
            {"id": "gpt-4.1", "created": 1740000000},
            {"id": "text-embedding-3-large", "created": 1730000000},
            {"id": "whisper-1", "created": 1720000000},
            {"id": "o4-mini", "created": 1750000000}
          ]
        }
        """.utf8)
        let openAIModels = ProviderDiscoveryParsers.parseOpenAICompatibleModels(data: openAIJSON, preset: .openAI)
        #expect(openAIModels.map(\.id) == ["o4-mini", "gpt-4.1"])
        #expect(openAIModels.first?.supportsReasoning == true)

        // Anthropic paginated
        let anthropicJSON = Data("""
        {
          "data": [{"id": "claude-sonnet-4-6", "display_name": "Claude Sonnet 4.6"}],
          "has_more": true,
          "last_id": "claude-sonnet-4-6"
        }
        """.utf8)
        let anthPage = ProviderDiscoveryParsers.parseAnthropicModels(data: anthropicJSON)
        #expect(anthPage.models.count == 1)
        #expect(anthPage.hasMore == true)
        #expect(anthPage.lastID == "claude-sonnet-4-6")

        // Gemini generateContent filter
        let geminiJSON = Data("""
        {
          "models": [
            {"name": "models/gemini-2.5-pro", "displayName": "Gemini 2.5 Pro", "inputTokenLimit": 1048576, "supportedGenerationMethods": ["generateContent"]},
            {"name": "models/text-embedding-004", "displayName": "Embedding", "supportedGenerationMethods": ["embedContent"]}
          ],
          "nextPageToken": "tok-2"
        }
        """.utf8)
        let gemPage = ProviderDiscoveryParsers.parseGeminiModels(data: geminiJSON)
        #expect(gemPage.models.map(\.id) == ["gemini-2.5-pro"])
        #expect(gemPage.nextPageToken == "tok-2")

        // Bedrock Inference Profiles + Foundation Models
        let profilesJSON = Data("""
        {
          "inferenceProfileSummaries": [
            {"inferenceProfileId": "us.anthropic.claude-sonnet-4-6-v1:0", "inferenceProfileName": "US Claude Sonnet 4.6", "status": "ACTIVE"},
            {"inferenceProfileId": "us.amazon.titan-embed-text-v2:0", "status": "ACTIVE"},
            {"inferenceProfileId": "us.disabled.model", "status": "INACTIVE"}
          ]
        }
        """.utf8)
        #expect(ProviderDiscoveryParsers.parseBedrockInferenceProfiles(data: profilesJSON).models.map(\.id) == ["us.anthropic.claude-sonnet-4-6-v1:0"])

        let fmJSON = Data("""
        {
          "modelSummaries": [
            {"modelId": "anthropic.claude-3-5-sonnet-20241022-v2:0", "providerName": "Anthropic", "modelName": "Claude 3.5 Sonnet", "inferenceTypesSupported": ["ON_DEMAND"], "responseStreamingSupported": true, "inputModalities": ["TEXT", "IMAGE"]},
            {"modelId": "amazon.titan-image-generator-v2:0", "inferenceTypesSupported": ["ON_DEMAND"], "responseStreamingSupported": true}
          ]
        }
        """.utf8)
        let fms = ProviderDiscoveryParsers.parseBedrockFoundationModels(data: fmJSON)
        #expect(fms.count == 1)
        #expect(fms[0].supportsVision == true)

        // Ollama & LM Studio
        let ollamaJSON = Data("""
        {"models": [{"name": "llama3.2:latest", "details": {"parameter_size": "3B"}}]}
        """.utf8)
        let ollamaModels = ProviderDiscoveryParsers.parseOllamaTags(data: ollamaJSON)
        #expect(ollamaModels.first?.displayName == "llama3.2:latest (3B)")
        #expect(ollamaModels.first?.isLoadedLocally == true)

        let lmJSON = Data("""
        {"data": [{"id": "qwen2.5-coder", "type": "llm", "state": "loaded", "max_context_length": 32768}, {"id": "nomic-embed", "type": "embeddings", "state": "not-loaded"}]}
        """.utf8)
        let lmModels = ProviderDiscoveryParsers.parseLMStudioModels(data: lmJSON)
        #expect(lmModels.count == 1)
        #expect(lmModels[0].isLoadedLocally == true)
        #expect(lmModels[0].contextWindowTokens == 32_768)

        // 5-minute disk-backed ProviderModelCache
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rivet-model-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let cacheURL = cacheDir.appendingPathComponent("cache.json")
        let cache = ProviderModelCache(fileURL: cacheURL, ttlSeconds: 300)
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        await cache.store(models: openAIModels, for: "openai-key", now: t0)
        #expect(await cache.cachedModels(for: "openai-key", now: t0.addingTimeInterval(299)) == openAIModels)
        #expect(await cache.cachedModels(for: "openai-key", now: t0.addingTimeInterval(301)) == nil)
    }
}
