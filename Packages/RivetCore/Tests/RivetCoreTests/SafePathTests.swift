import Foundation
import Testing
@testable import RivetCore

@Suite("SafePath Tests")
struct SafePathTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RivetCore-SafePath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("isSafeSingleComponent accepts clean names and rejects unsafe components")
    func safeSingleComponentValidation() {
        #expect(SafePath.isSafeSingleComponent("Atlas-48.ipa"))
        #expect(SafePath.isSafeSingleComponent("file_name.swift"))
        #expect(SafePath.isSafeSingleComponent("..."))

        #expect(!SafePath.isSafeSingleComponent(""))
        #expect(!SafePath.isSafeSingleComponent("."))
        #expect(!SafePath.isSafeSingleComponent(".."))
        #expect(!SafePath.isSafeSingleComponent("a/b"))
        #expect(!SafePath.isSafeSingleComponent("a\\b"))
        #expect(!SafePath.isSafeSingleComponent("bad\0name"))
        #expect(!SafePath.isSafeSingleComponent("line\nbreak"))
        #expect(!SafePath.isSafeSingleComponent("tab\tchar"))
        #expect(!SafePath.isSafeSingleComponent("del\u{007F}char"))
        #expect(!SafePath.isSafeSingleComponent(String(repeating: "a", count: 256)))
    }

    @Test("sanitizedSlug produces clean slugs and safe fallbacks")
    func slugSanitization() {
        #expect(SafePath.sanitizedSlug("Atlas Build 48 (Release)!") == "atlas-build-48-release")
        #expect(SafePath.sanitizedSlug("   ///...   ", fallback: "Backup Name") == "backup-name")
        #expect(SafePath.sanitizedSlug("!!!", fallback: "...") == "item")
        #expect(SafePath.isSafeSingleComponent(SafePath.sanitizedSlug("../etc/passwd")))
    }

    @Test("sanitizedFilename strips paths, hidden dots, and preserves safe extensions")
    func filenameSanitization() {
        #expect(SafePath.sanitizedFilename("/tmp/dir/Atlas-48.ipa") == "Atlas-48.ipa")
        #expect(SafePath.sanitizedFilename("..hidden.bin") == "hidden.bin")
        #expect(SafePath.sanitizedFilename(". _.foo") == "foo")
        #expect(SafePath.sanitizedFilename("_ . - .bar.plist") == "bar.plist")
        #expect(SafePath.sanitizedFilename(". . .", fallback: "safe.bin") == "safe.bin")
        #expect(SafePath.sanitizedFilename("///", fallback: "artifact.bin") == "artifact.bin")
        #expect(SafePath.isSafeSingleComponent(SafePath.sanitizedFilename("weird name (1).ipa")))
    }

    @Test("resolve accepts safe nested relative paths and rejects traversal vectors")
    func resolveRejectsTraversal() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let safeNested = try SafePath.resolve(relativePath: "Payload/Atlas.app/Atlas", inside: root)
        #expect(safeNested.path.hasSuffix("/Payload/Atlas.app/Atlas"))

        let safeTrailingSlash = try SafePath.resolve(relativePath: "Payload/Atlas.app/", inside: root)
        #expect(safeTrailingSlash.path.hasSuffix("/Payload/Atlas.app"))

        let rejectedPaths = [
            "",
            "/etc/passwd",
            "../outside.txt",
            "Payload/../../outside.txt",
            "Payload/../Atlas.app",
            "Payload\\Atlas.app",
            "Payload/bad\0file",
            "Payload//Atlas.app"
        ]

        for hostile in rejectedPaths {
            #expect(throws: RivetCoreError.self) {
                _ = try SafePath.resolve(relativePath: hostile, inside: root)
            }
        }
    }

    @Test("resolve rejects escaping symlinks, dangling escaping symlinks, and symlink loops")
    func resolveRejectsSymlinkEscapes() throws {
        let container = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: container) }

        let root = container.appendingPathComponent("root", isDirectory: true)
        let outside = container.appendingPathComponent("outside", isDirectory: true)
        let insideSubdir = root.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: insideSubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.txt"))
        try Data("ok".utf8).write(to: insideSubdir.appendingPathComponent("ok.txt"))

        // 1. Existing symlink escaping root
        let escapingLink = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: escapingLink, withDestinationURL: outside)
        #expect(throws: RivetCoreError.self) {
            _ = try SafePath.resolve(relativePath: "escape/secret.txt", inside: root)
        }

        // 2. Dangling symlink pointing outside root
        let danglingLink = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLink.path,
            withDestinationPath: "../outside/does_not_exist"
        )
        #expect(throws: RivetCoreError.self) {
            _ = try SafePath.resolve(relativePath: "dangling/new.txt", inside: root)
        }

        // 3. Symlink loop inside root
        let loopA = root.appendingPathComponent("loopA")
        let loopB = root.appendingPathComponent("loopB")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: "loopB")
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: "loopA")
        #expect(throws: RivetCoreError.self) {
            _ = try SafePath.resolve(relativePath: "loopA/file.txt", inside: root)
        }

        // 4. Safe symlink staying strictly inside root
        let safeLink = root.appendingPathComponent("safeLink")
        try FileManager.default.createSymbolicLink(atPath: safeLink.path, withDestinationPath: "subdir")
        let resolvedSafe = try SafePath.resolve(relativePath: "safeLink/ok.txt", inside: root)
        #expect(resolvedSafe.lastPathComponent == "ok.txt")
    }

    @Test("validateInsideRoot rejects sibling prefix collisions and outside paths")
    func validateInsideRootPrefixBoundary() throws {
        let container = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: container) }

        let root = container.appendingPathComponent("project", isDirectory: true)
        let sibling = container.appendingPathComponent("project2", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        let insideFile = root.appendingPathComponent("data.bin")
        let validated = try SafePath.validateInsideRoot(insideFile, root: root)
        #expect(validated.lastPathComponent == "data.bin")

        let siblingFile = sibling.appendingPathComponent("data.bin")
        #expect(throws: RivetCoreError.self) {
            _ = try SafePath.validateInsideRoot(siblingFile, root: root)
        }
    }

    @Test("fnv1a32Hex matches canonical FNV-1a 32-bit vectors")
    func fnv1a32Vectors() {
        #expect(SafePath.fnv1a32Hex("") == "811c9dc5")
        #expect(SafePath.fnv1a32Hex("a") == "e40c292c")
        #expect(SafePath.fnv1a32Hex("Atlas") == SafePath.fnv1a32Hex("Atlas"))
        #expect(SafePath.fnv1a32Hex("Atlas").count == 8)
    }
}
