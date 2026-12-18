import CryptoKit
import Darwin
import Foundation

/// Streaming SHA-256 hashing utilities for files, in-memory `Data`, and deterministic directory trees.
public enum StreamingHasher {
    /// Streams a regular file in bounded chunks and returns its 64-character lowercase SHA-256 hex digest.
    public static func sha256Hex(ofFileAt url: URL, chunkSize: Int = 1_048_576) throws -> String {
        guard chunkSize > 0 else {
            throw RivetCoreError.hashFailed(path: url.path, reason: "chunkSize must be greater than zero")
        }
        let reader = try BoundedFileReader(url: url)
        let step = Swift.min(chunkSize, BoundedFileReader.maxSingleReadBytes)

        var hasher = SHA256()
        var offset: UInt64 = 0
        while offset < reader.fileSize {
            let chunk = try reader.readUpTo(offset: offset, maxCount: step)
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
            offset += UInt64(chunk.count)
        }
        return hexString(from: hasher.finalize())
    }

    /// Computes the 64-character lowercase SHA-256 hex digest of `data`.
    public static func sha256Hex(of data: Data) -> String {
        hexString(from: SHA256.hash(data: data))
    }

    /// Computes a deterministic SHA-256 tree digest over all regular files (and symlinks without
    /// traversing outside the root) inside `root`, sorted by UTF-8 relative path and skipping `.DS_Store`.
    public static func sha256Hex(ofDirectoryAt root: URL) throws -> String {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw RivetCoreError.hashFailed(path: root.path, reason: "directory does not exist")
        }

        var entries: [(relativePath: String, record: String)] = []
        try collectTreeEntries(directoryURL: root, relativePrefix: "", into: &entries)

        entries.sort { lhs, rhs in
            lhs.relativePath.utf8.lexicographicallyPrecedes(rhs.relativePath.utf8)
        }

        var hasher = SHA256()
        for entry in entries {
            if let bytes = entry.record.data(using: .utf8) {
                hasher.update(data: bytes)
            }
        }
        return hexString(from: hasher.finalize())
    }

    // MARK: - Private Helpers

    private static func collectTreeEntries(
        directoryURL: URL,
        relativePrefix: String,
        into entries: inout [(relativePath: String, record: String)]
    ) throws {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directoryURL.path)
        } catch {
            throw RivetCoreError.hashFailed(
                path: directoryURL.path,
                reason: error.localizedDescription
            )
        }

        let sortedNames = names.sorted { lhs, rhs in
            lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        }

        for name in sortedNames {
            if name == ".DS_Store" {
                continue
            }
            let childURL = directoryURL.appendingPathComponent(name)
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"

            var st = stat()
            let rc = childURL.path.withCString { Darwin.lstat($0, &st) }
            guard rc == 0 else {
                throw RivetCoreError.hashFailed(
                    path: childURL.path,
                    reason: "lstat failed with errno \(errno)"
                )
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFDIR {
                try collectTreeEntries(
                    directoryURL: childURL,
                    relativePrefix: relPath,
                    into: &entries
                )
            } else if fileType == S_IFREG {
                let digest = try sha256Hex(ofFileAt: childURL)
                entries.append((relPath, "F\0\(relPath)\0\(digest)\n"))
            } else if fileType == S_IFLNK {
                let target = (try? FileManager.default.destinationOfSymbolicLink(atPath: childURL.path)) ?? ""
                entries.append((relPath, "L\0\(relPath)\0\(target)\n"))
            }
        }
    }

    private static func hexString(from digest: SHA256.Digest) -> String {
        let hexChars = Array("0123456789abcdef".utf8)
        var output = [UInt8]()
        output.reserveCapacity(64)
        for byte in digest {
            output.append(hexChars[Int(byte >> 4)])
            output.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
