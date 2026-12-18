import Foundation
import Testing
@testable import RivetCore

@Suite("SecretRedactor & KeychainVault Tests")
struct SecretRedactorAndKeychainTests {
    @Test("SecretRedactor redacts all supported credential families")
    func redactsAllSecretFamilies() {
        let sampleLog = """
        openai=sk-proj-1234567890abcdef123456
        anthropic=sk-ant-api03-abcdefghijkl123456
        google=AIzaSyA1234567890abcdefghijkLMNOP
        github1=ghp_1234567890abcdefghij1234567890
        github2=gho_abcdefghijklmnopqrst1234567890
        github3=github_pat_11ABCDEFG_1234567890abcdef123456
        aws=AKIAIOSFODNN7EXAMPLE
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.signature
        Authorization: Basic dXNlcjpwYXNzMTIz
        -----BEGIN RSA PRIVATE KEY-----
        MIIEpAIBAAKCAQEA0Z3VS5JJcds3xfn/ygWyF8PbnGy0AHB7M
        -----END RSA PRIVATE KEY-----
        """

        let result = SecretRedactor.redact(sampleLog)
        #expect(result.redactionCount == 10)
        #expect(result.redacted.contains("[REDACTED:OPENAI_KEY]"))
        #expect(result.redacted.contains("[REDACTED:ANTHROPIC_KEY]"))
        #expect(result.redacted.contains("[REDACTED:GOOGLE_KEY]"))
        #expect(result.redacted.contains("[REDACTED:GITHUB_TOKEN]"))
        #expect(result.redacted.contains("[REDACTED:AWS_KEY]"))
        #expect(result.redacted.contains("Authorization: Bearer [REDACTED:BEARER_TOKEN]"))
        #expect(result.redacted.contains("Authorization: Basic [REDACTED:BASIC_AUTH]"))
        #expect(result.redacted.contains("[REDACTED:PEM_PRIVATE_KEY]"))

        // Verify none of the raw secrets survive redaction
        #expect(!result.redacted.contains("sk-proj-123456"))
        #expect(!result.redacted.contains("sk-ant-api03"))
        #expect(!result.redacted.contains("AIzaSyA1234"))
        #expect(!result.redacted.contains("ghp_123456"))
        #expect(!result.redacted.contains("gho_abcdef"))
        #expect(!result.redacted.contains("github_pat_11"))
        #expect(!result.redacted.contains("AKIAIOSFODNN7EXAMPLE"))
        #expect(!result.redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(!result.redacted.contains("dXNlcjpwYXNzMTIz"))
        #expect(!result.redacted.contains("MIIEpAIBAAKCAQEA"))
    }

    @Test("SecretRedactor preserves clean prose and avoids double-counting Bearer + API key")
    func preservesCleanProseAndAvoidsDoubleCounting() {
        let prose = "Basic authentication overview for Atlas Build 48 vs Build 49 comparison."
        let proseResult = SecretRedactor.redact(prose)
        #expect(proseResult.redactionCount == 0)
        #expect(proseResult.redacted == prose)

        let combined = "Authorization: Bearer sk-ant-api03-secretvalue12345"
        let combinedResult = SecretRedactor.redact(combined)
        #expect(combinedResult.redactionCount == 1)
        #expect(combinedResult.redacted == "Authorization: Bearer [REDACTED:ANTHROPIC_KEY]")
    }

    @Test("InMemoryKeychainVault supports CRUD and service/account isolation")
    func inMemoryKeychainCRUD() throws {
        let vault = InMemoryKeychainVault()
        let service = "com.rivet.providers"

        #expect(try vault.getSecret(service: service, account: "openai") == nil)
        #expect(vault.count == 0)

        try vault.setSecretString("sk-test-1", service: service, account: "openai")
        try vault.setSecretString("sk-test-2", service: service, account: "anthropic")
        #expect(vault.count == 2)
        #expect(try vault.getSecretString(service: service, account: "openai") == "sk-test-1")
        #expect(try vault.getSecretString(service: service, account: "anthropic") == "sk-test-2")
        #expect(try vault.getSecretString(service: "other.service", account: "openai") == nil)

        // Update existing entry
        try vault.setSecretString("sk-test-updated", service: service, account: "openai")
        #expect(vault.count == 2)
        #expect(try vault.getSecretString(service: service, account: "openai") == "sk-test-updated")

        // Delete one entry without affecting sibling
        try vault.deleteSecret(service: service, account: "openai")
        #expect(vault.count == 1)
        #expect(try vault.getSecret(service: service, account: "openai") == nil)
        #expect(try vault.getSecretString(service: service, account: "anthropic") == "sk-test-2")

        // Deleting absent entry is a no-op
        try vault.deleteSecret(service: service, account: "missing")
        #expect(vault.count == 1)
    }
}
