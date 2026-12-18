import Darwin
import Foundation
import RivetCore

/// Low-level, security-hardened filesystem primitives used by `CleanupTransactionCoordinator`
/// for change detection, verified output export, offline pinning, and directory quarantine.
enum CleanupFileOperations {
    /// Inspects `workingDir` without following symlinks outside the root and returns `true`
    /// if any file or uncertain entry exists beyond `scratchSubpaths`, `packageSubpaths`,
    /// and `expectedOutputPaths`.
    static func detectUniqueChanges(
        in workingDir: URL,
        scratchSubpaths: Set<String>,
        packageSubpaths: Set<String>,
        expectedOutputPaths: [String]
    ) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: workingDir.path) else {
            return false
        }

        let normalizedScratch = Set(scratchSubpaths.map(normalizeRelativePrefix))
        let normalizedPackages = Set(packageSubpaths.map(normalizeRelativePrefix))
        let normalizedExpected = Set(expectedOutputPaths.map(normalizeRelativePrefix))

        return scanDirectoryForUniqueChanges(
            directoryURL: workingDir,
            relativePrefix: "",
            scratchPrefixes: normalizedScratch,
            packagePrefixes: normalizedPackages,
            expectedOutputs: normalizedExpected
        )
    }

    /// Stages, SHA-256 verifies, moves, reopens, and manifests every path in `expectedOutputPaths`
    /// into durable `exportsRoot` outside the guest. Any path traversal, escaping symlink,
    /// non-regular file, or digest mismatch throws without committing a manifest.
    static func exportVerifiedOutputs(
        lease: EnvironmentLeaseRecord,
        workingDir: URL,
        exportsRoot: URL
    ) throws -> ExportCommitManifest {
        let fm = FileManager.default
        let projectSlug = SafePath.sanitizedSlug(lease.projectID, fallback: "project")
        let taskSlug = SafePath.sanitizedSlug(
            "\(lease.taskID)-\(SafePath.fnv1a32Hex(lease.id))",
            fallback: "task"
        )
        let taskExportRoot = try SafePath.resolve(
            relativePath: "\(projectSlug)/\(taskSlug)",
            inside: exportsRoot
        )
        try fm.createDirectory(at: taskExportRoot, withIntermediateDirectories: true)

        guard !lease.expectedOutputPaths.isEmpty else {
            let manifest = ExportCommitManifest(
                leaseID: lease.id,
                taskID: lease.taskID,
                projectID: lease.projectID,
                artifacts: []
            )
            try writeManifest(manifest, to: taskExportRoot)
            return manifest
        }

        let stagingName = SafePath.sanitizedSlug("staging-\(lease.id)", fallback: "staging")
        let stagingRoot = taskExportRoot.appendingPathComponent(".\(stagingName)", isDirectory: true)
        if fm.fileExists(atPath: stagingRoot.path) {
            try fm.removeItem(at: stagingRoot)
        }
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: stagingRoot)
        }

        var stagedRecords: [(relativePath: String, stagedURL: URL, finalURL: URL, digest: String, byteCount: UInt64)] = []

        for rawRelPath in lease.expectedOutputPaths {
            // 1. Validate source stays strictly inside guest working directory (rejects `..` and escaping symlinks).
            let sourceURL = try SafePath.resolve(relativePath: rawRelPath, inside: workingDir)
            _ = try SafePath.validateInsideRoot(sourceURL, root: workingDir)

            // 2. Reject any direct symlink at the target location or non-regular file.
            var st = stat()
            guard sourceURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else {
                throw RivetEnvironmentError.exportVerificationFailed(
                    path: rawRelPath,
                    reason: "Output file does not exist or cannot be stat'd (errno \(errno))."
                )
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw RivetEnvironmentError.exportVerificationFailed(
                    path: rawRelPath,
                    reason: "Expected output is not a regular file."
                )
            }

            // 3. Validate staging and final destinations remain strictly inside exportsRoot.
            let stagedURL = try SafePath.resolve(relativePath: rawRelPath, inside: stagingRoot)
            _ = try SafePath.validateInsideRoot(stagedURL, root: stagingRoot)

            let finalURL = try SafePath.resolve(relativePath: rawRelPath, inside: taskExportRoot)
            _ = try SafePath.validateInsideRoot(finalURL, root: exportsRoot)

            // 4. Stream-copy regular file bytes boundedly into staging and verify SHA-256.
            let sourceDigest = try StreamingHasher.sha256Hex(ofFileAt: sourceURL)
            let byteCount = try copyRegularFileBounded(from: sourceURL, to: stagedURL)
            let stagedDigest = try StreamingHasher.sha256Hex(ofFileAt: stagedURL)
            guard stagedDigest == sourceDigest else {
                throw RivetEnvironmentError.exportVerificationFailed(
                    path: rawRelPath,
                    reason: "Staged SHA-256 mismatch (\(stagedDigest) != \(sourceDigest))."
                )
            }

            stagedRecords.append((rawRelPath, stagedURL, finalURL, sourceDigest, byteCount))
        }

        // 5. Promote staged outputs to final destination and REOPEN each file to verify readability & digest.
        var artifacts: [ExportedArtifactRecord] = []
        artifacts.reserveCapacity(stagedRecords.count)

        for item in stagedRecords {
            let finalParent = item.finalURL.deletingLastPathComponent()
            try fm.createDirectory(at: finalParent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: item.finalURL.path) {
                try fm.removeItem(at: item.finalURL)
            }
            try fm.moveItem(at: item.stagedURL, to: item.finalURL)

            let reopenedReader = try BoundedFileReader(url: item.finalURL)
            let reopenedDigest = try StreamingHasher.sha256Hex(ofFileAt: item.finalURL)
            guard reopenedDigest == item.digest, reopenedReader.fileSize == item.byteCount else {
                throw RivetEnvironmentError.exportVerificationFailed(
                    path: item.relativePath,
                    reason: "Reopened output failed readability or digest verification."
                )
            }

            artifacts.append(
                ExportedArtifactRecord(
                    relativePath: item.relativePath,
                    sha256: reopenedDigest,
                    byteCount: reopenedReader.fileSize
                )
            )
        }

        let manifest = ExportCommitManifest(
            leaseID: lease.id,
            taskID: lease.taskID,
            projectID: lease.projectID,
            artifacts: artifacts
        )
        try writeManifest(manifest, to: taskExportRoot)
        return manifest
    }

    /// Re-verifies an already committed manifest on disk during crash replay.
    static func verifyExistingManifest(
        _ manifest: ExportCommitManifest,
        exportsRoot: URL
    ) -> Bool {
        let projectSlug = SafePath.sanitizedSlug(manifest.projectID, fallback: "project")
        let taskSlug = SafePath.sanitizedSlug(
            "\(manifest.taskID)-\(SafePath.fnv1a32Hex(manifest.leaseID))",
            fallback: "task"
        )
        guard let taskExportRoot = try? SafePath.resolve(
            relativePath: "\(projectSlug)/\(taskSlug)",
            inside: exportsRoot
        ) else {
            return false
        }

        for artifact in manifest.artifacts {
            guard let artifactURL = try? SafePath.resolve(
                relativePath: artifact.relativePath,
                inside: taskExportRoot
            ),
                  let reader = try? BoundedFileReader(url: artifactURL),
                  let digest = try? StreamingHasher.sha256Hex(ofFileAt: artifactURL),
                  digest == artifact.sha256,
                  reader.fileSize == artifact.byteCount else {
                return false
            }
        }
        return true
    }

    /// Copies the working directory and any required cached base image into durable Application Support
    /// (`offline-pinned/<workingDirectoryName>`) using staged atomic replacement so existing pinned
    /// offline state is never destroyed if copying fails (such as `ENOSPC`).
    static func pinOfflineEnvironment(
        lease: EnvironmentLeaseRecord,
        layout: EnvironmentStorageLayout,
        copyOperation: (URL, URL) throws -> CloneOutcome = APFSStorageHelper.cloneOrCopy
    ) throws -> URL {
        let fm = FileManager.default
        let pinRoot = try SafePath.resolve(
            relativePath: lease.workingDirectoryName,
            inside: layout.offlinePinnedDirectoryURL
        )
        try fm.createDirectory(at: pinRoot, withIntermediateDirectories: true)

        let workingSrc = try SafePath.resolve(
            relativePath: lease.workingDirectoryName,
            inside: layout.workingRoot
        )
        let workingDst = pinRoot.appendingPathComponent("working", isDirectory: true)
        if fm.fileExists(atPath: workingSrc.path) {
            let txID = UUID().uuidString.lowercased()
            let workingStaging = pinRoot.appendingPathComponent("working.staging-\(txID)", isDirectory: true)
            let workingDisplaced = pinRoot.appendingPathComponent("working.prev-\(txID)", isDirectory: true)
            var stagingConsumed = false
            defer {
                if !stagingConsumed, fm.fileExists(atPath: workingStaging.path) {
                    try? fm.removeItem(at: workingStaging)
                }
            }

            // Stage complete copy BEFORE touching existing `workingDst`.
            _ = try copyOperation(workingSrc, workingStaging)

            if fm.fileExists(atPath: workingDst.path) {
                try fm.moveItem(at: workingDst, to: workingDisplaced)
                do {
                    try fm.moveItem(at: workingStaging, to: workingDst)
                    stagingConsumed = true
                    try? fm.removeItem(at: workingDisplaced)
                } catch {
                    try? fm.moveItem(at: workingDisplaced, to: workingDst)
                    throw error
                }
            } else {
                try fm.moveItem(at: workingStaging, to: workingDst)
                stagingConsumed = true
            }
        } else if !fm.fileExists(atPath: workingDst.path) {
            try fm.createDirectory(at: workingDst, withIntermediateDirectories: true)
        }

        if let digest = lease.baseImageDigest, LinuxImageCatalog.isValidSHA256Hex(digest) {
            let normalized = digest.lowercased()
            let cachedBase = try SafePath.resolve(
                relativePath: normalized,
                inside: layout.cachedBasesDirectoryURL
            )
            let pinnedBaseDir = pinRoot.appendingPathComponent("base", isDirectory: true)
            let pinnedBaseDst = pinnedBaseDir.appendingPathComponent(normalized)
            if fm.fileExists(atPath: cachedBase.path) && !fm.fileExists(atPath: pinnedBaseDst.path) {
                try fm.createDirectory(at: pinnedBaseDir, withIntermediateDirectories: true)
                let baseStaging = pinnedBaseDir.appendingPathComponent(
                    ".base-staging-\(UUID().uuidString.lowercased())"
                )
                var baseMoved = false
                defer {
                    if !baseMoved, fm.fileExists(atPath: baseStaging.path) {
                        try? fm.removeItem(at: baseStaging)
                    }
                }
                _ = try copyOperation(cachedBase, baseStaging)
                try fm.moveItem(at: baseStaging, to: pinnedBaseDst)
                baseMoved = true
            }
        }

        return pinRoot
    }

    // MARK: - Private Helpers

    private static func scanDirectoryForUniqueChanges(
        directoryURL: URL,
        relativePrefix: String,
        scratchPrefixes: Set<String>,
        packagePrefixes: Set<String>,
        expectedOutputs: Set<String>
    ) -> Bool {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        } catch {
            // Treat unreadable / uncertain directory contents as user work per AGENT-OS.md.
            return true
        }

        for name in names {
            if name == ".DS_Store" {
                continue
            }
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            let normalizedRel = normalizeRelativePrefix(relPath)

            if matchesAnyPrefix(normalizedRel, prefixes: scratchPrefixes)
                || matchesAnyPrefix(normalizedRel, prefixes: packagePrefixes) {
                continue
            }

            let childURL = directoryURL.appendingPathComponent(name)
            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else {
                // Uncertain stat result -> conservatively treat as user work.
                return true
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                if scanDirectoryForUniqueChanges(
                    directoryURL: childURL,
                    relativePrefix: relPath,
                    scratchPrefixes: scratchPrefixes,
                    packagePrefixes: packagePrefixes,
                    expectedOutputs: expectedOutputs
                ) {
                    return true
                }
            } else if fileType == S_IFREG {
                if !expectedOutputs.contains(normalizedRel) {
                    return true
                }
            } else {
                // Symlinks or special files outside scratch/packages are treated as uncertain user work.
                return true
            }
        }
        return false
    }

    private static func copyRegularFileBounded(from source: URL, to destination: URL) throws -> UInt64 {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let reader = try BoundedFileReader(url: source)
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw RivetEnvironmentError.cleanupIOFailed(
                stage: "export-stage",
                reason: "Could not create staged file at '\(destination.path)'."
            )
        }

        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        let chunkSize = 1_048_576 // 1 MiB
        var offset: UInt64 = 0
        while offset < reader.fileSize {
            let chunk = try reader.readUpTo(offset: offset, maxCount: chunkSize)
            if chunk.isEmpty {
                break
            }
            try handle.write(contentsOf: chunk)
            offset += UInt64(chunk.count)
        }
        try handle.synchronize()
        return reader.fileSize
    }

    private static func writeManifest(_ manifest: ExportCommitManifest, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
        try data.write(to: manifestURL, options: .atomic)
    }

    private static func normalizeRelativePrefix(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        while cleaned.hasPrefix("./") {
            cleaned.removeFirst(2)
        }
        return cleaned
    }

    private static func matchesAnyPrefix(_ path: String, prefixes: Set<String>) -> Bool {
        for prefix in prefixes where !prefix.isEmpty {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return true
            }
        }
        return false
    }
}
