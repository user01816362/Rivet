import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("SSH Profiles, Keypairs, Transport & Terminal Shortcuts Tests")
struct SSHAndShortcutsTests {
    private func makeTempDir(prefix: String = "RivetEnv-SSH") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("SSHProfileStore persists CRUD operations and enforces TOFU host-key pinning against MITM")
    func sshProfileStoreCRUDAndTOFU() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("ssh-profiles.json")
        let store = try SSHProfileStore(fileURL: fileURL)

        let macProfile = SSHConnectionProfile(
            name: "Studio Mac",
            host: "192.168.1.50",
            port: 22,
            username: "builder",
            authMethod: .ed25519Key,
            hostRole: .macBuildHost,
            initialDirectory: "~/Projects/Rivet"
        )
        try await store.add(macProfile)

        // Reload from disk in a fresh actor instance
        let reloadedStore = try SSHProfileStore(fileURL: fileURL)
        let loaded = try #require(await reloadedStore.profile(id: macProfile.id))
        #expect(loaded.name == "Studio Mac")
        #expect(loaded.host == "192.168.1.50")
        #expect(loaded.hostRole == .macBuildHost)
        #expect(loaded.trustedHostKeyFingerprint == nil)

        // TOFU first connect trusts and persists fingerprint
        let fp1 = "SHA256:abcdef0123456789ABCDEF0123456789abcdef01234"
        let isFirst = try await reloadedStore.verifyOrTrustHostKey(fingerprint: fp1, for: macProfile.id)
        #expect(isFirst == true)

        // Subsequent matching fingerprint passes without re-trusting
        let isSecondFirst = try await reloadedStore.verifyOrTrustHostKey(fingerprint: fp1, for: macProfile.id)
        #expect(isSecondFirst == false)

        // Different fingerprint MUST be rejected with hostKeyMismatch (MITM guard)
        let spoofedFP = "SHA256:9999999999999999999999999999999999999999999"
        await #expect(throws: SSHError.hostKeyMismatch(host: "192.168.1.50", expected: fp1, actual: spoofedFP)) {
            _ = try await reloadedStore.verifyOrTrustHostKey(fingerprint: spoofedFP, for: macProfile.id)
        }

        // Update + recordConnected + delete
        var updated = loaded
        updated.port = 2222
        updated.trustedHostKeyFingerprint = fp1
        try await reloadedStore.update(updated)
        try await reloadedStore.recordConnected(profileID: macProfile.id)
        let afterConn = try #require(await reloadedStore.profile(id: macProfile.id))
        #expect(afterConn.port == 2222)
        #expect(afterConn.lastConnectedAt != nil)

        try await reloadedStore.delete(id: macProfile.id)
        #expect(await reloadedStore.profiles().isEmpty)
    }

    @Test("SSHKeyPairManager generates Keychain-backed Ed25519 keys with valid RFC 8709 OpenSSH wire format")
    func sshKeyPairManagerEd25519AndPassword() throws {
        let vault = InMemoryKeychainVault()
        let manager = SSHKeyPairManager(vault: vault)

        let info = try manager.generateEd25519KeyPair(comment: "rivet@ios")
        #expect(info.algorithm == "ssh-ed25519")
        #expect(info.openSSHPublicKey.hasPrefix("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI"))
        #expect(info.openSSHPublicKey.hasSuffix(" rivet@ios"))
        #expect(info.fingerprintSHA256.hasPrefix("SHA256:"))
        #expect(!info.fingerprintSHA256.hasSuffix("="))

        // Verify exact RFC 8709 wire blob layout: uint32(11) + "ssh-ed25519" + uint32(32) + 32-byte key = 51 bytes
        let parts = info.openSSHPublicKey.split(separator: " ")
        #expect(parts.count == 3)
        let wireBlob = try #require(Data(base64Encoded: String(parts[1])))
        #expect(wireBlob.count == 51)
        #expect(wireBlob.rivetReadUInt32(at: 0, bigEndian: true) == 11)
        #expect(wireBlob.rivetSlice(offset: 4, count: 11) == Data("ssh-ed25519".utf8))
        #expect(wireBlob.rivetReadUInt32(at: 15, bigEndian: true) == 32)

        // Fingerprint calculation is deterministic
        #expect(SSHKeyPairManager.sha256Fingerprint(openSSHPublicKey: info.openSSHPublicKey) == info.fingerprintSHA256)

        // Reloading existing key returns identical public key & resolves fallback for profiles
        let reloaded = try manager.loadOrGenerateEd25519KeyPair(comment: "rivet@ios")
        #expect(reloaded.openSSHPublicKey == info.openSSHPublicKey)

        let profileID = UUID()
        let resolvedGlobal = try manager.resolveEd25519PrivateKey(forProfileID: profileID)
        #expect(resolvedGlobal != nil)

        // Password Keychain storage
        try manager.setPassword("s3cr3t-pass", forProfileID: profileID)
        #expect(try manager.loadPassword(forProfileID: profileID) == "s3cr3t-pass")
        try manager.deletePassword(forProfileID: profileID)
        #expect(try manager.loadPassword(forProfileID: profileID) == nil)

        // Delete keypair clears Keychain
        try manager.deleteKeyPair()
        #expect(try manager.publicKeyInfo() == nil)
    }

    @Test("SSHTerminalTransport enforces networkOptOut and reports honest role capabilities")
    func sshTransportNetworkOptOutAndCapabilities() async {
        let macProfile = SSHConnectionProfile(
            name: "Mac Mini",
            host: "10.0.0.2",
            username: "dev",
            authMethod: .ed25519Key,
            hostRole: .macBuildHost
        )
        let linuxProfile = SSHConnectionProfile(
            name: "ARM64 RE Box",
            host: "10.0.0.3",
            username: "analyst",
            authMethod: .password,
            hostRole: .linuxREHost
        )

        let macTransport = SSHTerminalTransport(
            profile: macProfile,
            keyManager: SSHKeyPairManager(vault: InMemoryKeychainVault()),
            networkOptOut: true
        )
        #expect(macTransport.capabilities.contains(.interactivePTY))
        #expect(macTransport.capabilities.contains(.appleBuilds))
        #expect(!macTransport.capabilities.contains(.linuxELF))

        let linuxTransport = SSHTerminalTransport(
            profile: linuxProfile,
            keyManager: SSHKeyPairManager(vault: InMemoryKeychainVault()),
            networkOptOut: true
        )
        #expect(linuxTransport.capabilities.contains(.linuxELF))
        #expect(!linuxTransport.capabilities.contains(.appleBuilds))

        // Refuses connection when networkOptOut == true
        await #expect(throws: SSHError.networkOptOutBlocked) {
            _ = try await macTransport.start(columns: 80, rows: 24)
        }

        let testResult = await SSHTerminalTransport.testConnection(
            profile: macProfile,
            keyManager: SSHKeyPairManager(vault: InMemoryKeychainVault()),
            networkOptOut: true
        )
        #expect(testResult.succeeded == false)
        #expect(testResult.errorCode == "env.ssh.network-opt-out")
    }

    @Test("TerminalShortcutStore provides RE defaults, persists custom CRUD, and suggests SSH profile shortcuts")
    func terminalShortcutStoreDefaultsCRUDAndSuggestions() async throws {
        let dir = try makeTempDir(prefix: "RivetEnv-Shortcuts")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("terminal-shortcuts.json")
        let store = try TerminalShortcutStore(fileURL: fileURL)

        let defaults = await store.shortcuts()
        let defaultCommands = Set(defaults.map { $0.command.trimmingCharacters(in: .whitespaces) })
        #expect(defaultCommands.contains("macho"))
        #expect(defaultCommands.contains("strings"))
        #expect(defaultCommands.contains("git status"))
        #expect(defaultCommands.contains("ls -la"))
        #expect(defaultCommands.contains("clear"))

        let custom = TerminalShortcut(name: "Disasm", command: "disasm -n 16 ", symbolName: "chevron.left.forwardslash.chevron.right")
        try await store.add(custom)

        let reloaded = try TerminalShortcutStore(fileURL: fileURL)
        #expect(await reloaded.shortcuts().contains(where: { $0.id == custom.id && $0.name == "Disasm" }))

        var edited = custom
        edited.name = "ARM64 Disasm"
        try await reloaded.update(edited)
        #expect(await reloaded.shortcuts().contains(where: { $0.name == "ARM64 Disasm" }))

        try await reloaded.delete(id: custom.id)
        let afterDelete = await reloaded.shortcuts()
        #expect(!afterDelete.contains(where: { $0.id == custom.id }))

        // Auto-suggestions from configured SSH profiles
        let profile = SSHConnectionProfile(
            name: "Lab Mac",
            host: "mac.local",
            port: 2222,
            username: "ci",
            hostRole: .macBuildHost
        )
        let suggestions = reloaded.suggestedShortcuts(for: [profile])
        #expect(suggestions.count == 1)
        #expect(suggestions.first?.command == "ssh -p 2222 ci@mac.local")
        #expect(suggestions.first?.name == "SSH: Lab Mac")
    }
}
