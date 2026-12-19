import Crypto
import Foundation
import RivetCore

/// Public metadata for a Keychain-backed Ed25519 SSH keypair ready to copy into `~/.ssh/authorized_keys`.
public struct SSHKeyPairInfo: Codable, Hashable, Sendable {
    public let keyID: String
    public let openSSHPublicKey: String
    public let fingerprintSHA256: String
    public let algorithm: String

    public init(
        keyID: String,
        openSSHPublicKey: String,
        fingerprintSHA256: String,
        algorithm: String = "ssh-ed25519"
    ) {
        self.keyID = keyID
        self.openSSHPublicKey = openSSHPublicKey
        self.fingerprintSHA256 = fingerprintSHA256
        self.algorithm = algorithm
    }
}

/// Manages Ed25519 SSH keypairs and optional SSH passwords exclusively inside `KeychainVault`.
/// Formats RFC 8709 OpenSSH public keys (`ssh-ed25519 AAAA... rivet@ios`) for one-tap copying.
public struct SSHKeyPairManager: Sendable {
    public static let defaultServiceName = "com.rivet.ssh.credentials"
    public static let globalKeyID = "global-ed25519"

    private let vault: any KeychainVault
    private let serviceName: String

    public init(
        vault: any KeychainVault = SystemKeychainVault(),
        serviceName: String = SSHKeyPairManager.defaultServiceName
    ) {
        self.vault = vault
        self.serviceName = serviceName
    }

    public static func keyID(forProfileID profileID: UUID) -> String {
        "profile-\(profileID.uuidString.lowercased())"
    }

    // MARK: - Ed25519 Keypair Lifecycle

    /// Generates a fresh Ed25519 keypair, stores the 32-byte raw private key in Keychain,
    /// and returns its RFC 8709 OpenSSH public key + SHA-256 fingerprint.
    @discardableResult
    public func generateEd25519KeyPair(
        forKeyID keyID: String = SSHKeyPairManager.globalKeyID,
        comment: String = "rivet@ios"
    ) throws -> SSHKeyPairInfo {
        let privateKey = Curve25519.Signing.PrivateKey()
        let rawSeed = privateKey.rawRepresentation
        do {
            try vault.setSecret(rawSeed, service: serviceName, account: keyAccount(for: keyID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
        return makeInfo(keyID: keyID, publicKey: privateKey.publicKey, comment: comment)
    }

    /// Loads an existing Ed25519 private key from Keychain, or returns `nil` if absent.
    public func loadEd25519PrivateKey(
        forKeyID keyID: String = SSHKeyPairManager.globalKeyID
    ) throws -> Curve25519.Signing.PrivateKey? {
        let rawSeed: Data?
        do {
            rawSeed = try vault.getSecret(service: serviceName, account: keyAccount(for: keyID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
        guard let rawSeed else { return nil }
        do {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: rawSeed)
        } catch {
            throw SSHError.keychainError(reason: "Stored Ed25519 private key is malformed: \(error.localizedDescription)")
        }
    }

    /// Resolves the private key for a profile, checking per-profile key first then falling back to the global key.
    public func resolveEd25519PrivateKey(forProfileID profileID: UUID) throws -> Curve25519.Signing.PrivateKey? {
        if let perProfile = try loadEd25519PrivateKey(forKeyID: Self.keyID(forProfileID: profileID)) {
            return perProfile
        }
        return try loadEd25519PrivateKey(forKeyID: Self.globalKeyID)
    }

    /// Loads an existing Ed25519 keypair's public metadata or generates a new keypair if none exists.
    public func loadOrGenerateEd25519KeyPair(
        forKeyID keyID: String = SSHKeyPairManager.globalKeyID,
        comment: String = "rivet@ios"
    ) throws -> SSHKeyPairInfo {
        if let existing = try loadEd25519PrivateKey(forKeyID: keyID) {
            return makeInfo(keyID: keyID, publicKey: existing.publicKey, comment: comment)
        }
        return try generateEd25519KeyPair(forKeyID: keyID, comment: comment)
    }

    /// Returns the public key info for an existing stored keypair, or `nil` if not generated yet.
    public func publicKeyInfo(
        forKeyID keyID: String = SSHKeyPairManager.globalKeyID,
        comment: String = "rivet@ios"
    ) throws -> SSHKeyPairInfo? {
        guard let privateKey = try loadEd25519PrivateKey(forKeyID: keyID) else {
            return nil
        }
        return makeInfo(keyID: keyID, publicKey: privateKey.publicKey, comment: comment)
    }

    /// Deletes a stored Ed25519 keypair from Keychain.
    public func deleteKeyPair(forKeyID keyID: String = SSHKeyPairManager.globalKeyID) throws {
        do {
            try vault.deleteSecret(service: serviceName, account: keyAccount(for: keyID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
    }

    // MARK: - Password Credentials (Keychain Only)

    public func setPassword(_ password: String, forProfileID profileID: UUID) throws {
        do {
            try vault.setSecretString(password, service: serviceName, account: passwordAccount(for: profileID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
    }

    public func loadPassword(forProfileID profileID: UUID) throws -> String? {
        do {
            return try vault.getSecretString(service: serviceName, account: passwordAccount(for: profileID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
    }

    public func deletePassword(forProfileID profileID: UUID) throws {
        do {
            try vault.deleteSecret(service: serviceName, account: passwordAccount(for: profileID))
        } catch {
            throw SSHError.keychainError(reason: error.localizedDescription)
        }
    }

    // MARK: - RFC 8709 OpenSSH Formatting & SHA-256 Fingerprints

    /// Encodes a `Curve25519.Signing.PublicKey` into RFC 8709 OpenSSH wire format:
    /// `uint32(11) || "ssh-ed25519" || uint32(32) || rawPublicKeyBytes`
    public static func encodeOpenSSHWireBlob(_ publicKey: Curve25519.Signing.PublicKey) -> Data {
        let keyType = Data("ssh-ed25519".utf8)
        let rawKey = publicKey.rawRepresentation
        var blob = Data()
        blob.reserveCapacity(4 + keyType.count + 4 + rawKey.count)
        appendSSHString(keyType, to: &blob)
        appendSSHString(rawKey, to: &blob)
        return blob
    }

    /// Formats a `Curve25519.Signing.PublicKey` as an RFC 8709 `authorized_keys` line:
    /// `ssh-ed25519 AAAA... rivet@ios`
    public static func formatOpenSSHPublicKey(
        _ publicKey: Curve25519.Signing.PublicKey,
        comment: String = "rivet@ios"
    ) -> String {
        let blob = encodeOpenSSHWireBlob(publicKey)
        let b64 = blob.base64EncodedString()
        let trimmedComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedComment.isEmpty {
            return "ssh-ed25519 \(b64)"
        }
        return "ssh-ed25519 \(b64) \(trimmedComment)"
    }

    /// Computes OpenSSH's standard `SHA256:<base64-no-padding>` fingerprint from an OpenSSH public key line.
    public static func sha256Fingerprint(openSSHPublicKey: String) -> String {
        let parts = openSSHPublicKey
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
        let keyMaterial: Data
        if parts.count >= 2, let decoded = Data(base64Encoded: String(parts[1])) {
            keyMaterial = decoded
        } else {
            keyMaterial = Data(openSSHPublicKey.utf8)
        }
        return sha256Fingerprint(ofWireBlob: keyMaterial)
    }

    /// Computes OpenSSH's standard `SHA256:<base64-no-padding>` fingerprint from a Curve25519 public key.
    public static func sha256Fingerprint(of publicKey: Curve25519.Signing.PublicKey) -> String {
        sha256Fingerprint(ofWireBlob: encodeOpenSSHWireBlob(publicKey))
    }

    /// Computes OpenSSH's standard `SHA256:<base64-no-padding>` fingerprint from raw SSH key wire bytes.
    public static func sha256Fingerprint(ofWireBlob blob: Data) -> String {
        let digest = SHA256.hash(data: blob)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:\(b64)"
    }

    // MARK: - Private Helpers

    private func makeInfo(
        keyID: String,
        publicKey: Curve25519.Signing.PublicKey,
        comment: String
    ) -> SSHKeyPairInfo {
        SSHKeyPairInfo(
            keyID: keyID,
            openSSHPublicKey: Self.formatOpenSSHPublicKey(publicKey, comment: comment),
            fingerprintSHA256: Self.sha256Fingerprint(of: publicKey),
            algorithm: "ssh-ed25519"
        )
    }

    private func keyAccount(for keyID: String) -> String {
        "ed25519-key:\(keyID)"
    }

    private func passwordAccount(for profileID: UUID) -> String {
        "password:\(profileID.uuidString.lowercased())"
    }

    private static func appendSSHString(_ bytes: Data, to buffer: inout Data) {
        var lengthBE = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { raw in
            buffer.append(contentsOf: raw)
        }
        buffer.append(bytes)
    }
}
