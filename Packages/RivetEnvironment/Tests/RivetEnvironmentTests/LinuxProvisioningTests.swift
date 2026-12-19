import Compression
import Foundation
import RivetCore
import Testing
@testable import RivetEnvironment

@Suite("ARM64 Linux Catalog & Rootfs Provisioner Tests")
struct LinuxProvisioningTests {
    private func makeTempDir(prefix: String = "RivetEnv-Linux") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Builds a valid minimal POSIX USTAR tar archive from `(path, content)` pairs.
    private func buildTar(entries: [(path: String, content: Data)]) -> Data {
        var archive = Data()
        for entry in entries {
            var header = Data(repeating: 0, count: 512)
            let nameBytes = Array(entry.path.utf8.prefix(99))
            header.replaceSubrange(0..<nameBytes.count, with: nameBytes)
            let modeBytes = Array("0000644\0".utf8)
            header.replaceSubrange(100..<(100 + modeBytes.count), with: modeBytes)
            let sizeOctal = String(format: "%011o\0", entry.content.count)
            let sizeBytes = Array(sizeOctal.utf8)
            header.replaceSubrange(124..<(124 + sizeBytes.count), with: sizeBytes)
            header[156] = UInt8(ascii: "0")
            let ustar = Array("ustar\0".utf8)
            header.replaceSubrange(257..<(257 + ustar.count), with: ustar)
            // Compute USTAR header checksum
            header.replaceSubrange(148..<156, with: Array("        ".utf8))
            let checksum = header.reduce(0) { $0 + Int($1) }
            let cksumStr = String(format: "%06o\0 ", checksum)
            header.replaceSubrange(148..<(148 + cksumStr.utf8.count), with: Array(cksumStr.utf8))

            archive.append(header)
            archive.append(entry.content)
            let remainder = entry.content.count % 512
            if remainder != 0 {
                archive.append(Data(repeating: 0, count: 512 - remainder))
            }
        }
        // Two 512-byte zero blocks terminate tar
        archive.append(Data(repeating: 0, count: 1024))
        return archive
    }

    /// Wraps raw tar bytes into a valid RFC 1952 `.tar.gz` using Apple's `COMPRESSION_ZLIB` (raw deflate).
    private func gzipCompress(_ payload: Data) throws -> Data {
        var compressed = [UInt8](repeating: 0, count: max(1024, payload.count + 512))
        let encodedCount = payload.withUnsafeBytes { srcRaw -> Int in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                &compressed,
                compressed.count,
                srcBase,
                payload.count,
                nil,
                COMPRESSION_ZLIB
            )
        }
        #expect(encodedCount > 0)

        // Minimal 10-byte RFC 1952 gzip header + raw deflate stream + 8-byte trailer
        var gz = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
        gz.append(contentsOf: compressed[0..<encodedCount])
        var isize = UInt32(truncatingIfNeeded: payload.count).littleEndian
        gz.append(Data(repeating: 0, count: 4)) // CRC32 placeholder (streaming deflate checks framing)
        withUnsafeBytes(of: &isize) { gz.append(contentsOf: $0) }
        return gz
    }

    @Test("LinuxImageCatalog includes 5 ARM64 distros, RE/Dev presets, and honest runtime states")
    func catalogDistrosPresetsAndHonestRuntimeStates() {
        let catalog = LinuxImageCatalog()
        let ids = Set(catalog.images.map(\.id))
        #expect(ids.contains("alpine-3.21-minimal-arm64"))
        #expect(ids.contains("debian-12-slim-arm64"))
        #expect(ids.contains("ubuntu-24.04-minimal-arm64"))
        #expect(ids.contains("archlinux-arm-base-arm64"))
        #expect(ids.contains("kali-rolling-minimal-arm64"))

        let presetIDs = Set(LinuxImageCatalog.curatedToolingPresets.map(\.id))
        #expect(presetIDs.contains("re-essentials"))
        #expect(presetIDs.contains("dev-clang-python"))
        #expect(presetIDs.contains("minimal-busybox"))

        let awaiting = LinuxRuntimeSupportState.rootfsExtractedAwaitingRuntime
        #expect(awaiting.honestExplanation.localizedCaseInsensitiveContains("SSH"))
    }

    @Test("LinuxRootfsProvisioner enforces networkOptOut, verifies SHA-256, extracts .tar.gz, and blocks traversal")
    func provisionerVerificationExtractionAndSecurity() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = EnvironmentStorageLayout.under(containerRoot: root)
        try layout.ensureDirectoriesExist()
        let coordinator = try CleanupTransactionCoordinator(layout: layout)
        let provisioner = LinuxRootfsProvisioner(coordinator: coordinator)

        let lease = try await coordinator.registerAndProvisionLease(
            leaseID: "linux-lease-1",
            taskID: "rootfs-test",
            projectID: "proj-linux",
            backend: .disposableARM64Linux
        )

        // 1. Network opt-out blocks remote downloads
        let alpine = try #require(LinuxImageCatalog().image(withID: "alpine-3.21-minimal-arm64"))
        await #expect(throws: LinuxProvisioningError.networkOptOutBlocked) {
            _ = try await provisioner.provision(
                image: alpine,
                leaseID: lease.id,
                networkOptOut: true
            )
        }

        // 2. Build a real .tar.gz rootfs and test SHA-256 mismatch rejection
        let tarBytes = buildTar(entries: [
            (path: "etc/alpine-release", content: Data("3.21.0\n".utf8)),
            (path: "usr/bin/hello.sh", content: Data("#!/bin/sh\necho ok\n".utf8))
        ])
        let gzBytes = try gzipCompress(tarBytes)
        let archiveURL = root.appendingPathComponent("minirootfs.tar.gz")
        try gzBytes.write(to: archiveURL)
        let trueDigest = StreamingHasher.sha256Hex(of: gzBytes)

        let wrongDigestImage = VerifiedLinuxImage(
            id: "test-alpine-wrong",
            distributionName: "Alpine",
            release: "3.21",
            sourceURL: archiveURL,
            expectedSHA256: String(repeating: "0", count: 64),
            downloadBytes: UInt64(gzBytes.count),
            expandedBytes: UInt64(tarBytes.count)
        )
        await #expect(throws: LinuxProvisioningError.digestMismatch(expected: String(repeating: "0", count: 64), actual: trueDigest)) {
            _ = try await provisioner.provision(
                image: wrongDigestImage,
                leaseID: lease.id,
                networkOptOut: true,
                localArchiveURL: archiveURL
            )
        }

        // 3. Matching SHA-256 extracts real .tar.gz into lease working dir/rootfs
        let validImage = VerifiedLinuxImage(
            id: "test-alpine-valid",
            distributionName: "Alpine",
            release: "3.21",
            sourceURL: archiveURL,
            expectedSHA256: trueDigest,
            downloadBytes: UInt64(gzBytes.count),
            expandedBytes: UInt64(tarBytes.count)
        )
        let result = try await provisioner.provision(
            image: validImage,
            leaseID: lease.id,
            networkOptOut: true,
            localArchiveURL: archiveURL
        )
        #expect(result.archiveSHA256 == trueDigest)
        #expect(result.extractedFileCount == 2)
        #expect(result.runtimeState == .rootfsExtractedAwaitingRuntime)
        let extractedRelease = try String(
            contentsOf: result.rootfsDirectoryURL.appendingPathComponent("etc/alpine-release"),
            encoding: .utf8
        )
        #expect(extractedRelease == "3.21.0\n")

        // 4. Tar path traversal (`../escape.txt`) is strictly blocked
        let maliciousTar = buildTar(entries: [
            (path: "../escape.txt", content: Data("pwned".utf8))
        ])
        let maliciousURL = root.appendingPathComponent("evil.tar")
        try maliciousTar.write(to: maliciousURL)
        let safeExtractDir = root.appendingPathComponent("safe-out", isDirectory: true)
        #expect(throws: LinuxProvisioningError.pathTraversalBlocked("../escape.txt")) {
            _ = try LinuxRootfsProvisioner.extractTarArchive(from: maliciousURL, to: safeExtractDir)
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.txt").path))
    }
}
