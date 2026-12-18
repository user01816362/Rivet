import Darwin
import Foundation

/// Canonical 8-folder Rivet project workspace structure from `START-HERE.md`.
public enum WorkspaceFolder: String, CaseIterable, Codable, Hashable, Sendable {
    case originals = "Originals"
    case source = "Source"
    case evidence = "Evidence"
    case environments = "Environments"
    case changes = "Changes"
    case builds = "Builds"
    case reports = "Reports"
    case sessions = "Sessions"
}

/// Persistent top-level metadata for a Rivet project workspace.
public struct ProjectDescriptor: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public let createdAt: Date
    public var updatedAt: Date
    public var networkOptOut: Bool
    public var defaultRetention: String
    public var activeBaselineDigest: String?
    public var activeCandidateDigest: String?

    public init(
        id: String,
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        networkOptOut: Bool = false,
        defaultRetention: String = "autoDeleteAfterVerifiedExport",
        activeBaselineDigest: String? = nil,
        activeCandidateDigest: String? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.networkOptOut = networkOptOut
        self.defaultRetention = defaultRetention
        self.activeBaselineDigest = activeBaselineDigest
        self.activeCandidateDigest = activeCandidateDigest
    }
}

/// Immutable original artifact imported into `Originals/<sha256>/<safeFilename>`.
public struct OriginalArtifactRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let digest: String
    public let originalFilename: String
    public let relativePath: String
    public let byteSize: UInt64
    public let importedAt: Date
    public let label: String?

    public init(
        id: String,
        digest: String,
        originalFilename: String,
        relativePath: String,
        byteSize: UInt64,
        importedAt: Date = Date(),
        label: String? = nil
    ) {
        self.id = id
        self.digest = digest
        self.originalFilename = originalFilename
        self.relativePath = relativePath
        self.byteSize = byteSize
        self.importedAt = importedAt
        self.label = label
    }
}

/// Manages the 8-folder workspace tree, project descriptor persistence, and SHA-256-deduplicated
/// immutable original imports (marked POSIX `0o444` read-only).
public struct ProjectWorkspaceLayout: Sendable {
    public let rootURL: URL
    public let projectID: String

    public init(rootURL: URL, projectID: String) {
        self.rootURL = rootURL
        self.projectID = projectID
    }

    public var metadataURL: URL {
        rootURL.appendingPathComponent("project.json", isDirectory: false)
    }

    public var originalsManifestURL: URL {
        url(for: .originals).appendingPathComponent("manifest.json", isDirectory: false)
    }

    public func url(for folder: WorkspaceFolder) -> URL {
        rootURL.appendingPathComponent(folder.rawValue, isDirectory: true)
    }

    /// Creates `rootURL` and all 8 standard workspace folders if they do not exist.
    public func ensureStructure() throws {
        do {
            try FileManager.default.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true
            )
            for folder in WorkspaceFolder.allCases {
                try FileManager.default.createDirectory(
                    at: url(for: folder),
                    withIntermediateDirectories: true
                )
            }
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: rootURL.path,
                reason: error.localizedDescription
            )
        }
    }

    /// Fingerprints `sourceURL` with SHA-256 first, deduplicates against existing immutable
    /// originals without overwriting existing bytes, stores new imports under
    /// `Originals/<digest>/<safeFilename>`, and sets POSIX mode `0o444` (read-only).
    public func importImmutableOriginal(
        from sourceURL: URL,
        label: String? = nil
    ) throws -> OriginalArtifactRecord {
        try ensureStructure()

        // Verify source is a regular readable file and capture its exact byte size.
        let reader = try BoundedFileReader(url: sourceURL)
        let byteSize = reader.fileSize
        let digest = try StreamingHasher.sha256Hex(ofFileAt: sourceURL)

        var manifest = try loadOriginalsManifest()

        // Deduplicate against manifest entry if file still exists on disk.
        if let existing = manifest.first(where: { $0.digest == digest }) {
            let existingURL = try SafePath.resolve(relativePath: existing.relativePath, inside: rootURL)
            if FileManager.default.fileExists(atPath: existingURL.path) {
                return existing
            }
        }

        let digestRelativeDir = "\(WorkspaceFolder.originals.rawValue)/\(digest)"
        let digestDirURL = try SafePath.resolve(relativePath: digestRelativeDir, inside: rootURL)

        // Also guard against overwriting an existing file on disk for the same digest
        // even if manifest.json was absent or rebuilt.
        if let existingDiskRecord = try findExistingOnDiskOriginal(
            in: digestDirURL,
            digest: digest,
            byteSize: byteSize,
            originalFilename: sourceURL.lastPathComponent,
            label: label
        ) {
            manifest.removeAll { $0.digest == digest }
            manifest.append(existingDiskRecord)
            try saveOriginalsManifest(manifest)
            return existingDiskRecord
        }

        do {
            try FileManager.default.createDirectory(
                at: digestDirURL,
                withIntermediateDirectories: true
            )
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: digestDirURL.path,
                reason: error.localizedDescription
            )
        }

        let safeFilename = SafePath.sanitizedFilename(
            sourceURL.lastPathComponent,
            fallback: "artifact.bin"
        )
        let relativePath = "\(digestRelativeDir)/\(safeFilename)"
        let destinationURL = try SafePath.resolve(relativePath: relativePath, inside: rootURL)

        _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: destinationURL)

        let chmodResult = destinationURL.path.withCString { cPath in
            Darwin.chmod(cPath, mode_t(0o444))
        }
        guard chmodResult == 0 else {
            throw RivetCoreError.workspaceLayoutError(
                path: destinationURL.path,
                reason: "Failed to mark immutable original read-only (errno \(errno))"
            )
        }

        let record = OriginalArtifactRecord(
            id: digest,
            digest: digest,
            originalFilename: sourceURL.lastPathComponent,
            relativePath: relativePath,
            byteSize: byteSize,
            importedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
            label: label
        )
        manifest.removeAll { $0.digest == digest }
        manifest.append(record)
        try saveOriginalsManifest(manifest)
        return record
    }

    /// Lists all imported immutable original records in deterministic order.
    public func listOriginals() throws -> [OriginalArtifactRecord] {
        let records = try loadOriginalsManifest()
        return records.sorted { lhs, rhs in
            if lhs.importedAt != rhs.importedAt {
                return lhs.importedAt < rhs.importedAt
            }
            return lhs.digest < rhs.digest
        }
    }

    /// Atomically persists `ProjectDescriptor` to `project.json`.
    public func saveDescriptor(_ descriptor: ProjectDescriptor) throws {
        do {
            try FileManager.default.createDirectory(
                at: rootURL,
                withIntermediateDirectories: true
            )
            let encoder = makeJSONEncoder()
            let data = try encoder.encode(descriptor)
            try data.write(to: metadataURL, options: [.atomic])
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: metadataURL.path,
                reason: error.localizedDescription
            )
        }
    }

    /// Loads `ProjectDescriptor` from `project.json`.
    public func loadDescriptor() throws -> ProjectDescriptor {
        do {
            let data = try Data(contentsOf: metadataURL)
            let decoder = makeJSONDecoder()
            return try decoder.decode(ProjectDescriptor.self, from: data)
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: metadataURL.path,
                reason: error.localizedDescription
            )
        }
    }

    // MARK: - Private Helpers

    private func findExistingOnDiskOriginal(
        in digestDirURL: URL,
        digest: String,
        byteSize: UInt64,
        originalFilename: String,
        label: String?
    ) throws -> OriginalArtifactRecord? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: digestDirURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            return nil
        }
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: digestDirURL.path)) ?? []
        let sorted = contents.filter { $0 != ".DS_Store" }.sorted()
        for entry in sorted {
            guard SafePath.isSafeSingleComponent(entry) else { continue }
            let candidateURL = digestDirURL.appendingPathComponent(entry, isDirectory: false)
            if let existingHash = try? StreamingHasher.sha256Hex(ofFileAt: candidateURL),
               existingHash == digest {
                let relPath = "\(WorkspaceFolder.originals.rawValue)/\(digest)/\(entry)"
                return OriginalArtifactRecord(
                    id: digest,
                    digest: digest,
                    originalFilename: originalFilename,
                    relativePath: relPath,
                    byteSize: byteSize,
                    importedAt: Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)),
                    label: label
                )
            }
        }
        return nil
    }

    private func loadOriginalsManifest() throws -> [OriginalArtifactRecord] {
        guard FileManager.default.fileExists(atPath: originalsManifestURL.path) else {
            return []
        }
        do {
            let data = try Data(contentsOf: originalsManifestURL)
            let decoder = makeJSONDecoder()
            return try decoder.decode([OriginalArtifactRecord].self, from: data)
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: originalsManifestURL.path,
                reason: error.localizedDescription
            )
        }
    }

    private func saveOriginalsManifest(_ records: [OriginalArtifactRecord]) throws {
        do {
            let encoder = makeJSONEncoder()
            let data = try encoder.encode(records)
            try data.write(to: originalsManifestURL, options: [.atomic])
        } catch {
            throw RivetCoreError.workspaceLayoutError(
                path: originalsManifestURL.path,
                reason: error.localizedDescription
            )
        }
    }

    private func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
