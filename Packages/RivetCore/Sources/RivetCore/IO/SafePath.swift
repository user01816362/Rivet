import Darwin
import Foundation

/// Security-hardened path validation, canonical symlink verification, and deterministic naming helpers.
public enum SafePath {
    private static let maxComponentUTF8Bytes = 255
    private static let maxSlugLength = 80
    private static let maxFilenameUTF8Bytes = 200
    private static let maxSymlinkHops = 32

    /// Returns `true` only if `component` is a safe single filesystem name component.
    /// Rejects empty strings, `.`, `..`, `/`, `\`, NUL bytes, ASCII/C1 control characters,
    /// and components exceeding POSIX `NAME_MAX` (255 UTF-8 bytes).
    public static func isSafeSingleComponent(_ component: String) -> Bool {
        guard !component.isEmpty else { return false }
        guard component != ".", component != ".." else { return false }
        guard component.utf8.count <= maxComponentUTF8Bytes else { return false }

        for scalar in component.unicodeScalars {
            let value = scalar.value
            if value == 0x2F || value == 0x5C { // '/' or '\'
                return false
            }
            if value < 0x20 || value == 0x7F || (value >= 0x80 && value <= 0x9F) {
                return false
            }
        }
        return true
    }

    /// Produces a lowercase, filesystem-safe ASCII slug from arbitrary text.
    public static func sanitizedSlug(_ input: String, fallback: String = "item") -> String {
        let slug = buildSlug(from: input)
        if !slug.isEmpty, isSafeSingleComponent(slug) {
            return slug
        }
        let fallbackSlug = buildSlug(from: fallback)
        if !fallbackSlug.isEmpty, isSafeSingleComponent(fallbackSlug) {
            return fallbackSlug
        }
        return "item"
    }

    /// Sanitizes an arbitrary filename (preserving safe extensions when possible) into a single
    /// safe filesystem component.
    public static func sanitizedFilename(_ input: String, fallback: String = "artifact") -> String {
        let lastSegment = input
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? ""

        var cleaned = String()
        cleaned.reserveCapacity(min(lastSegment.count, maxFilenameUTF8Bytes))
        for scalar in lastSegment.unicodeScalars {
            let v = scalar.value
            let isASCIIAlphaNum =
                (v >= 0x30 && v <= 0x39) ||
                (v >= 0x41 && v <= 0x5A) ||
                (v >= 0x61 && v <= 0x7A)
            if isASCIIAlphaNum || v == 0x2E || v == 0x2D || v == 0x5F {
                cleaned.unicodeScalars.append(scalar)
            } else if v >= 0x20 && v != 0x7F {
                cleaned.append("_")
            }
        }

        // Prevent hidden dotfiles or leading dots/separators like ". _.foo" or "..foo"
        let trimChars = CharacterSet(charactersIn: " _-")
        while true {
            let before = cleaned
            while cleaned.hasPrefix(".") {
                cleaned.removeFirst()
            }
            cleaned = cleaned.trimmingCharacters(in: trimChars)
            if cleaned == before {
                break
            }
        }

        if cleaned.utf8.count > maxFilenameUTF8Bytes {
            cleaned = truncateFilenamePreservingExtension(cleaned, maxBytes: maxFilenameUTF8Bytes)
        }

        if isSafeSingleComponent(cleaned) {
            return cleaned
        }
        if isSafeSingleComponent(fallback) {
            return fallback
        }
        return "artifact"
    }

    /// Resolves `relativePath` inside `root`, rejecting absolute paths, `..` traversal,
    /// backslashes, NUL bytes, control characters, and any symbolic link (existing or dangling)
    /// along any ancestor component that escapes `root`.
    public static func resolve(relativePath: String, inside root: URL) throws -> URL {
        guard !relativePath.isEmpty else {
            throw RivetCoreError.pathTraversal(path: relativePath)
        }
        guard !relativePath.utf8.contains(0), !root.path.utf8.contains(0) else {
            throw RivetCoreError.pathTraversal(path: relativePath)
        }
        guard !relativePath.hasPrefix("/"), !relativePath.hasPrefix("\\") else {
            throw RivetCoreError.pathTraversal(path: relativePath)
        }
        guard !relativePath.contains("\\") else {
            throw RivetCoreError.pathTraversal(path: relativePath)
        }

        var rawSegments = relativePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)

        if relativePath.hasSuffix("/"), rawSegments.count > 1, rawSegments.last == "" {
            rawSegments.removeLast()
        }

        var validatedComponents: [String] = []
        validatedComponents.reserveCapacity(rawSegments.count)

        for segment in rawSegments {
            if segment == ".." {
                throw RivetCoreError.pathTraversal(path: relativePath)
            }
            if segment == "." {
                continue
            }
            if segment.isEmpty {
                throw RivetCoreError.pathTraversal(path: relativePath)
            }
            guard isSafeSingleComponent(segment) else {
                throw RivetCoreError.invalidPathComponent(component: segment)
            }
            validatedComponents.append(segment)
        }

        let canonicalRoot = try canonicalizePath(root.path, rootForErrors: root.path).path

        if validatedComponents.isEmpty {
            if relativePath == "." || relativePath == "./" {
                return URL(fileURLWithPath: canonicalRoot)
            }
            throw RivetCoreError.pathTraversal(path: relativePath)
        }

        var currentPath = canonicalRoot
        for component in validatedComponents {
            let nextPath = joinPOSIXPath(currentPath, component)
            var st = stat()
            let statResult = nextPath.withCString { Darwin.lstat($0, &st) }

            if statResult == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                let resolved = try canonicalizePath(nextPath, rootForErrors: canonicalRoot)
                guard isPath(resolved.path, insideRoot: canonicalRoot) else {
                    throw RivetCoreError.symlinkEscape(
                        path: relativePath,
                        resolvedPath: resolved.path,
                        rootPath: canonicalRoot
                    )
                }
                currentPath = resolved.path
            } else {
                guard isPath(nextPath, insideRoot: canonicalRoot) else {
                    throw RivetCoreError.pathTraversal(path: relativePath)
                }
                currentPath = nextPath
            }
        }

        guard isPath(currentPath, insideRoot: canonicalRoot) else {
            throw RivetCoreError.pathTraversal(path: relativePath)
        }
        return URL(fileURLWithPath: currentPath)
    }

    /// Canonicalizes `candidate` and `root` (following all existing and dangling symlinks)
    /// and verifies `candidate` resides within `root`.
    public static func validateInsideRoot(_ candidate: URL, root: URL) throws -> URL {
        guard !candidate.path.utf8.contains(0), !root.path.utf8.contains(0) else {
            throw RivetCoreError.pathTraversal(path: candidate.path)
        }
        let canonicalRoot = try canonicalizePath(root.path, rootForErrors: root.path).path
        let canonicalCandidate = try canonicalizePath(candidate.path, rootForErrors: canonicalRoot)

        guard isPath(canonicalCandidate.path, insideRoot: canonicalRoot) else {
            if canonicalCandidate.resolvedSymlink {
                throw RivetCoreError.symlinkEscape(
                    path: candidate.path,
                    resolvedPath: canonicalCandidate.path,
                    rootPath: canonicalRoot
                )
            }
            throw RivetCoreError.pathTraversal(path: candidate.path)
        }
        return URL(fileURLWithPath: canonicalCandidate.path)
    }

    /// Computes a deterministic 32-bit FNV-1a hash of `input` as an 8-character lowercase hex string.
    public static func fnv1a32Hex(_ input: String) -> String {
        var hash: UInt32 = 0x811C_9DC5
        for byte in input.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let raw = String(hash, radix: 16, uppercase: false)
        if raw.count < 8 {
            return String(repeating: "0", count: 8 - raw.count) + raw
        }
        return raw
    }

    // MARK: - Private Helpers

    private struct CanonicalResult {
        let path: String
        let resolvedSymlink: Bool
    }

    /// Performs POSIX-accurate symlink resolution across existing AND dangling symlinks
    /// without relying on lexical-first collapse (which mis-handles `symlink/..`).
    private static func canonicalizePath(
        _ rawPath: String,
        rootForErrors: String
    ) throws -> CanonicalResult {
        let absolutePath: String
        if rawPath.hasPrefix("/") {
            absolutePath = rawPath
        } else {
            absolutePath = joinPOSIXPath(FileManager.default.currentDirectoryPath, rawPath)
        }

        var stack: [String] = []
        var queue: [String] = absolutePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        var queueIndex = 0
        var symlinkHops = 0
        var resolvedSymlink = false

        while queueIndex < queue.count {
            let part = queue[queueIndex]
            queueIndex += 1

            if part.isEmpty || part == "." {
                continue
            }
            if part == ".." {
                if !stack.isEmpty {
                    stack.removeLast()
                }
                continue
            }

            stack.append(part)
            let probePath = "/" + stack.joined(separator: "/")

            var st = stat()
            let rc = probePath.withCString { Darwin.lstat($0, &st) }
            if rc == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                symlinkHops += 1
                if symlinkHops > maxSymlinkHops {
                    throw RivetCoreError.symlinkEscape(
                        path: rawPath,
                        resolvedPath: probePath,
                        rootPath: rootForErrors
                    )
                }
                resolvedSymlink = true
                stack.removeLast()

                guard let linkTarget = readSymbolicLink(atPath: probePath) else {
                    throw RivetCoreError.symlinkEscape(
                        path: rawPath,
                        resolvedPath: probePath,
                        rootPath: rootForErrors
                    )
                }

                if linkTarget.hasPrefix("/") {
                    stack.removeAll(keepingCapacity: true)
                }

                let targetParts = linkTarget
                    .split(separator: "/", omittingEmptySubsequences: true)
                    .map(String.init)
                let remaining = Array(queue[queueIndex..<queue.count])
                queue = targetParts + remaining
                queueIndex = 0
            }
        }

        let canonical = stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        return CanonicalResult(path: canonical, resolvedSymlink: resolvedSymlink)
    }

    private static func readSymbolicLink(atPath path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let length = path.withCString { cPath in
            Darwin.readlink(cPath, &buffer, buffer.count - 1)
        }
        guard length >= 0 else { return nil }
        buffer[length] = 0
        return buffer.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return nil }
            return String(cString: base)
        }
    }

    private static func joinPOSIXPath(_ base: String, _ component: String) -> String {
        if base == "/" {
            return "/" + component
        }
        if base.hasSuffix("/") {
            return base + component
        }
        return base + "/" + component
    }

    private static func isPath(_ candidate: String, insideRoot root: String) -> Bool {
        let normalizedRoot = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        let normalizedCandidate = candidate.count > 1 && candidate.hasSuffix("/")
            ? String(candidate.dropLast())
            : candidate

        if normalizedCandidate == normalizedRoot {
            return true
        }
        if normalizedRoot == "/" {
            return normalizedCandidate.hasPrefix("/")
        }
        return normalizedCandidate.hasPrefix(normalizedRoot + "/")
    }

    private static func buildSlug(from input: String) -> String {
        var result = String()
        result.reserveCapacity(min(input.count, maxSlugLength))
        var lastWasDash = false

        for scalar in input.lowercased().unicodeScalars {
            let v = scalar.value
            let isAllowed =
                (v >= 0x30 && v <= 0x39) || // 0-9
                (v >= 0x61 && v <= 0x7A) || // a-z
                v == 0x5F                   // _

            if isAllowed {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
            if result.count >= maxSlugLength {
                break
            }
        }

        return result.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
    }

    private static func truncateFilenamePreservingExtension(
        _ name: String,
        maxBytes: Int
    ) -> String {
        let nsName = name as NSString
        let ext = nsName.pathExtension
        if !ext.isEmpty, ext.utf8.count < maxBytes - 4 {
            let suffix = "." + ext
            let stemBudget = maxBytes - suffix.utf8.count
            let stem = nsName.deletingPathExtension
            let clippedStem = String(decoding: stem.utf8.prefix(stemBudget), as: UTF8.self)
            return clippedStem + suffix
        }
        return String(decoding: name.utf8.prefix(maxBytes), as: UTF8.self)
    }
}
