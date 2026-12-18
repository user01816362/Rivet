import Darwin
import Foundation
import RivetCore

extension RivetLocalGitRepository {
    struct HeadState: Sendable {
        let branchName: String?
        let commitID: String?
    }

    static func isValidBranchName(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.hasPrefix("-"),
              !name.hasPrefix("/"),
              !name.hasSuffix("/"),
              !name.hasSuffix(".lock"),
              !name.contains(".."),
              !name.contains("//"),
              !name.contains("@{") else {
            return false
        }
        let forbidden: Set<Character> = [" ", "\t", "\n", "\r", "~", "^", ":", "?", "*", "[", "\\"]
        for ch in name where forbidden.contains(ch) {
            return false
        }
        let segments = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty else { return false }
        for segment in segments {
            guard SafePath.isSafeSingleComponent(segment), !segment.hasPrefix(".") else {
                return false
            }
        }
        return true
    }

    func requireInitialized() throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: gitDirURL.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw RivetWorkbenchError.gitRepositoryNotInitialized(path: rootURL.path)
        }
    }

    func ensureRivetStoreDirectories() throws {
        do {
            try FileManager.default.createDirectory(at: headsDirURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: blobsDirURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: commitsDirURL, withIntermediateDirectories: true)
        } catch {
            throw RivetWorkbenchError.gitOperationFailed(
                stage: "git-store-prepare",
                reason: error.localizedDescription
            )
        }
    }

    func normalizeWorkingRelativePath(_ rawPath: String) throws -> String {
        _ = try SafePath.resolve(relativePath: rawPath, inside: rootURL)
        let components = rawPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { $0 != "." }
        guard !components.isEmpty else {
            throw RivetCoreError.pathTraversal(path: rawPath)
        }
        if components[0] == ".git" {
            throw RivetCoreError.pathTraversal(path: rawPath)
        }
        return components.joined(separator: "/")
    }

    func readHeadState() throws -> HeadState {
        guard FileManager.default.fileExists(atPath: headFileURL.path) else {
            return HeadState(branchName: "main", commitID: nil)
        }
        let raw = try readBoundedUTF8(at: headFileURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return HeadState(branchName: "main", commitID: nil)
        }

        if raw.hasPrefix("ref:") {
            let refPath = raw.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
            let branchName: String? = refPath.hasPrefix("refs/heads/")
                ? String(refPath.dropFirst("refs/heads/".count))
                : nil

            guard let refURL = try? SafePath.resolve(relativePath: refPath, inside: gitDirURL),
                  FileManager.default.fileExists(atPath: refURL.path) else {
                return HeadState(branchName: branchName, commitID: nil)
            }
            let target = try readBoundedUTF8(at: refURL).trimmingCharacters(in: .whitespacesAndNewlines)
            return HeadState(branchName: branchName, commitID: target.isEmpty ? nil : target)
        }

        return HeadState(branchName: nil, commitID: raw)
    }

    func loadHeadManifest() throws -> [String: String] {
        let head = try readHeadState()
        return try loadManifest(forCommitID: head.commitID)
    }

    func loadManifest(forCommitID commitID: String?) throws -> [String: String] {
        guard let commitID, let commit = loadCommit(id: commitID) else {
            return [:]
        }
        return commit.fileManifest
    }

    func loadCommit(id commitID: String) -> GitCommitRecord? {
        guard SafePath.isSafeSingleComponent(commitID),
              let url = try? SafePath.resolve(relativePath: "\(commitID).json", inside: commitsDirURL),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(GitCommitRecord.self, from: data)
    }

    func loadIndex() -> [String: GitStagedEntry] {
        guard let data = try? Data(contentsOf: indexFileURL) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: GitStagedEntry].self, from: data)) ?? [:]
    }

    func saveIndex(_ index: [String: GitStagedEntry]) throws {
        try writeJSON(index, to: indexFileURL, stage: "git-index")
    }

    func storeBlob(from sourceURL: URL) throws -> String {
        let sha = try StreamingHasher.sha256Hex(ofFileAt: sourceURL)
        let blobURL = try SafePath.resolve(relativePath: sha, inside: blobsDirURL)
        if FileManager.default.fileExists(atPath: blobURL.path) {
            return sha
        }
        let tempURL = blobsDirURL.appendingPathComponent(".tmp-\(sha.prefix(12))-\(UUID().uuidString.prefix(8))")
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        _ = try APFSStorageHelper.cloneOrCopy(from: sourceURL, to: tempURL)
        do {
            try FileManager.default.moveItem(at: tempURL, to: blobURL)
        } catch {
            if !FileManager.default.fileExists(atPath: blobURL.path) {
                throw RivetWorkbenchError.gitOperationFailed(
                    stage: "git-blob-store",
                    reason: error.localizedDescription
                )
            }
        }
        return sha
    }

    func scanWorkingTreeHashes() throws -> [String: String] {
        var result: [String: String] = [:]
        try collectWorkingTreeFiles(in: rootURL, prefix: "", into: &result)
        return result
    }

    private func collectWorkingTreeFiles(
        in directory: URL,
        prefix: String,
        into map: inout [String: String]
    ) throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.sorted() {
            if name == ".git" || name == ".DS_Store" { continue }
            guard SafePath.isSafeSingleComponent(name) else { continue }
            let childURL = directory.appendingPathComponent(name)
            let relPath = prefix.isEmpty ? name : "\(prefix)/\(name)"

            var st = stat()
            guard childURL.path.withCString({ Darwin.lstat($0, &st) }) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                try collectWorkingTreeFiles(in: childURL, prefix: relPath, into: &map)
            } else if fileType == S_IFREG {
                map[relPath] = try StreamingHasher.sha256Hex(ofFileAt: childURL)
            }
        }
    }

    func collectBranchRefs(
        in directory: URL,
        prefix: String,
        into discovered: inout [String: String?]
    ) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names.sorted() where name != ".DS_Store" {
            let childURL = directory.appendingPathComponent(name)
            let branchName = prefix.isEmpty ? name : "\(prefix)/\(name)"
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: childURL.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                collectBranchRefs(in: childURL, prefix: branchName, into: &discovered)
            } else if let text = try? readBoundedUTF8(at: childURL) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                discovered[branchName] = trimmed.isEmpty ? nil : trimmed
            }
        }
    }

    func readBoundedUTF8(at url: URL) throws -> String {
        let reader = try BoundedFileReader(url: url)
        guard reader.fileSize <= UInt64(Self.maxDiffFileBytes) else {
            throw RivetCoreError.readLimitExceeded(
                requested: Int(min(reader.fileSize, UInt64(Int.max))),
                limit: Self.maxDiffFileBytes
            )
        }
        let data = try reader.readUpTo(offset: 0, maxCount: Self.maxDiffFileBytes)
        return String(decoding: data, as: UTF8.self)
    }

    func makeCommitID(
        parentID: String?,
        branch: String,
        author: String,
        message: String,
        preciseTime: Double,
        manifest: [String: String]
    ) -> String {
        var payload = "parent:\(parentID ?? "none")\nbranch:\(branch)\nauthor:\(author)\ntime:\(preciseTime)\nmessage:\(message)\n"
        for (path, sha) in manifest.sorted(by: { $0.key < $1.key }) {
            payload += "F:\(path)=\(sha)\n"
        }
        return String(StreamingHasher.sha256Hex(of: Data(payload.utf8)).prefix(40))
    }

    func writeJSON<T: Encodable>(_ value: T, to url: URL, stage: String) throws {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(value)
            try data.write(to: url, options: [.atomic])
        } catch {
            throw RivetWorkbenchError.gitOperationFailed(stage: stage, reason: error.localizedDescription)
        }
    }
}
