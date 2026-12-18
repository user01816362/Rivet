import Darwin
import Foundation
import RivetCore

/// Manifest validation, TOCTOU-resistant symlink verification, and registry JSON helpers for `SDKManager`.
enum SDKValidationHelper {
    private static let forbiddenProvenanceTokens: [String] = [
        "bundled-apple-sdk",
        "bundled-proprietary",
        "redistributed-apple",
        "redistributed-xcode",
        "embedded-xcode-sdk",
        "repackaged-apple-sdk",
        "unauthorized-sdk"
    ]

    private static let reservedSDKIDs: Set<String> = [
        ".previous",
        "registry.json"
    ]

    static func isValidSDKID(_ id: String) -> Bool {
        guard SafePath.isSafeSingleComponent(id) else { return false }
        guard !id.hasPrefix(".") else { return false }
        guard !reservedSDKIDs.contains(id.lowercased()) else { return false }
        return true
    }

    static func validateManifest(_ manifest: SDKManifestInput) throws {
        if manifest.isProprietaryBundledAttempt {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Rivet does not bundle or redistribute proprietary Apple SDKs. Use an authorized user import instead."
            )
        }

        let loweredProvenance = manifest.provenance.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let loweredName = manifest.name.lowercased()
        for token in forbiddenProvenanceTokens where loweredProvenance.contains(token) {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Provenance '\(manifest.provenance)' indicates bundled or redistributed proprietary Apple SDK content."
            )
        }
        if loweredProvenance.contains("redistribut")
            && (loweredName.contains("ios") || loweredName.contains("apple") || loweredName.contains("xcode")) {
            throw RivetWorkbenchError.sdkProprietaryRedistributionForbidden(
                reason: "Redistributing proprietary Apple SDK '\(manifest.name)' is forbidden."
            )
        }

        guard isValidSDKID(manifest.id) else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "SDK id '\(manifest.id)' is invalid or reserved (dot-prefixed IDs, '.previous', and 'registry.json' are rejected)."
            )
        }
        guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.platform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.targetTriple.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !manifest.minimumOS.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !loweredProvenance.isEmpty,
              !manifest.compilerPairing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "Required SDK manifest metadata fields must be non-empty.")
        }

        let digest = manifest.expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digest.count == 64, digest.unicodeScalars.allSatisfy({ isHexScalar($0) }) else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "expectedSHA256 must be a valid 64-character hexadecimal SHA-256 digest."
            )
        }
    }

    static func validateSourceSafety(at sourceURL: URL) throws -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw RivetWorkbenchError.sdkManifestInvalid(reason: "SDK source path does not exist: '\(sourceURL.path)'.")
        }
        if isDir.boolValue {
            try verifyNoEscapingSymlinks(in: sourceURL, root: sourceURL)
            return true
        }
        _ = try BoundedFileReader(url: sourceURL)
        return false
    }

    /// Re-verifies the cloned/copied staging tree AFTER copy completes, closing TOCTOU symlink races.
    static func verifyStagedSafety(at stagingURL: URL, expectsDirectory: Bool) throws {
        var st = stat()
        guard stagingURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else {
            throw RivetWorkbenchError.sdkInstallFailed(
                stage: "sdk-staging-verify",
                reason: "Staged SDK path vanished before verification.",
                rolledBack: true
            )
        }
        let fileType = st.st_mode & S_IFMT
        if expectsDirectory {
            guard fileType == S_IFDIR else {
                throw RivetWorkbenchError.sdkInstallFailed(
                    stage: "sdk-staging-verify",
                    reason: "Staged SDK directory was replaced with a non-directory entry.",
                    rolledBack: true
                )
            }
            try verifyNoEscapingSymlinks(in: stagingURL, root: stagingURL)
        } else {
            guard fileType == S_IFREG else {
                throw RivetWorkbenchError.sdkInstallFailed(
                    stage: "sdk-staging-verify",
                    reason: "Staged SDK file was replaced with a symlink or non-regular file.",
                    rolledBack: true
                )
            }
        }
    }

    static func verifyNoEscapingSymlinks(in directory: URL, root: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        for name in names {
            guard SafePath.isSafeSingleComponent(name) else {
                throw RivetCoreError.invalidPathComponent(component: name)
            }
            let childURL = directory.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                _ = try SafePath.validateInsideRoot(childURL, root: root)
            } else if fileType == S_IFDIR {
                try verifyNoEscapingSymlinks(in: childURL, root: root)
            }
        }
    }

    static func loadRegistry(at url: URL) throws -> [InstalledSDKRecord] {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([InstalledSDKRecord].self, from: data)
    }

    static func saveRegistry(_ records: [InstalledSDKRecord], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: url, options: [.atomic])
    }

    static func decodeRecordMetadata(at url: URL) throws -> InstalledSDKRecord {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(InstalledSDKRecord.self, from: data)
    }

    static func writeRecordMetadata(_ record: InstalledSDKRecord, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        try data.write(to: url, options: [.atomic])
    }

    private static func isHexScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
    }
}
