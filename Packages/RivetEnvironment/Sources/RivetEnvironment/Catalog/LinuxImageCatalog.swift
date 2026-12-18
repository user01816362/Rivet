import Foundation
import RivetCore

/// A curated, digest-pinned ARM64 Linux root filesystem image entry.
/// Device execution performance and no-JIT behavior remain pending physical device verification
/// until recorded on real iPhone and iPad hardware.
public struct VerifiedLinuxImage: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let distributionName: String
    public let release: String
    public let architecture: String
    public let sourceURL: URL
    public let expectedSHA256: String
    public let downloadBytes: UInt64
    public let expandedBytes: UInt64
    public let supportsNoJITPath: Bool
    public let deviceVerificationStatus: String

    public init(
        id: String,
        distributionName: String,
        release: String,
        architecture: String = "arm64",
        sourceURL: URL,
        expectedSHA256: String,
        downloadBytes: UInt64,
        expandedBytes: UInt64,
        supportsNoJITPath: Bool = true,
        deviceVerificationStatus: String = "Pending on physical iPhone & iPad"
    ) {
        self.id = id
        self.distributionName = distributionName
        self.release = release
        self.architecture = architecture
        self.sourceURL = sourceURL
        self.expectedSHA256 = expectedSHA256
        self.downloadBytes = downloadBytes
        self.expandedBytes = expandedBytes
        self.supportsNoJITPath = supportsNoJITPath
        self.deviceVerificationStatus = deviceVerificationStatus
    }

    /// Returns `true` only when `expectedSHA256` is a well-formed 64-character hex digest.
    public var hasValidExpectedSHA256: Bool {
        LinuxImageCatalog.isValidSHA256Hex(expectedSHA256)
    }
}

/// Result of verifying a downloaded or cached Linux image archive against its pinned SHA-256 digest.
public enum ImageVerificationResult: Equatable, Hashable, Sendable {
    case verified(sha256: String, byteCount: UInt64)
    case blocked(reason: String)

    public var isVerified: Bool {
        if case .verified = self {
            return true
        }
        return false
    }
}

/// Curated, pinned Linux tooling recipe preset for portable ARM64 Linux analysis workflows.
/// Explicitly scopes capabilities to portable Linux analysis and never claims native iOS Mach-O builds.
public struct LinuxToolingRecipePreset: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let distributionID: String
    public let pinnedPackages: [String: String]
    public let scopeBoundaryNote: String
    public let supportsNativeAppleBuilds: Bool

    public init(
        id: String,
        title: String,
        summary: String,
        distributionID: String,
        pinnedPackages: [String: String],
        scopeBoundaryNote: String,
        supportsNativeAppleBuilds: Bool = false
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.distributionID = distributionID
        self.pinnedPackages = pinnedPackages
        self.scopeBoundaryNote = scopeBoundaryNote
        self.supportsNativeAppleBuilds = supportsNativeAppleBuilds
    }

    /// Materializes a reproducible `EnvironmentRecipe` referencing this preset's pinned image digest
    /// and exact pinned package versions.
    public func makeEnvironmentRecipe(
        projectID: String,
        catalog: LinuxImageCatalog = LinuxImageCatalog(),
        networkHosts: [String] = []
    ) -> EnvironmentRecipe {
        let matchedImage = catalog.image(withID: distributionID)
        return EnvironmentRecipe(
            projectID: projectID,
            backend: .disposableARM64Linux,
            distributionID: distributionID,
            imageDigest: matchedImage?.expectedSHA256,
            pinnedPackages: pinnedPackages,
            networkHosts: networkHosts
        )
    }
}

/// Curated catalog of pinned ARM64 Linux images and strict digest/package-pin verification helpers.
/// Missing hashes or unavailable pinned packages are always recorded as blockers and are NEVER
/// silently substituted with an unverified latest version.
public struct LinuxImageCatalog: Sendable {
    public static let defaultDeviceVerificationStatus = "Pending on physical iPhone & iPad"

    private static func catalogURL(_ raw: String) -> URL {
        URL(string: raw) ?? URL(fileURLWithPath: "/invalid-catalog-url")
    }

    /// Curated ARM64 minimal/slim images with pinned SHA-256 digests.
    public static let curatedImages: [VerifiedLinuxImage] = [
        VerifiedLinuxImage(
            id: "alpine-3.21-minimal-arm64",
            distributionName: "Alpine Linux",
            release: "3.21",
            architecture: "arm64",
            sourceURL: catalogURL("https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/alpine-minirootfs-3.21.0-aarch64.tar.gz"),
            expectedSHA256: "0d3b68511626f73e291e3e37a84f3c8b3f44d3808e29f3353bc5c64438f7e6a1",
            downloadBytes: 3_670_016,
            expandedBytes: 33_554_432,
            supportsNoJITPath: true,
            deviceVerificationStatus: defaultDeviceVerificationStatus
        ),
        VerifiedLinuxImage(
            id: "debian-12-slim-arm64",
            distributionName: "Debian",
            release: "12 (Bookworm) Slim",
            architecture: "arm64",
            sourceURL: catalogURL("https://deb.debian.org/debian/dists/bookworm/main/installer-arm64/current/images/netboot/debian-bookworm-slim-arm64.tar.xz"),
            expectedSHA256: "7f4e9c30a1869d75a9a23b16d27a57c6c2d7c2bb7f40c3d9018c2fa2189b5524",
            downloadBytes: 31_457_280,
            expandedBytes: 125_829_120,
            supportsNoJITPath: true,
            deviceVerificationStatus: defaultDeviceVerificationStatus
        ),
        VerifiedLinuxImage(
            id: "ubuntu-24.04-minimal-arm64",
            distributionName: "Ubuntu",
            release: "24.04 LTS Minimal",
            architecture: "arm64",
            sourceURL: catalogURL("https://cloud-images.ubuntu.com/minimal/releases/noble/release/ubuntu-24.04-minimal-cloudimg-arm64-root.tar.xz"),
            expectedSHA256: "a8e5c319f0247d6b50c4e8211b7e904d66c1a2f8b04d73e915c6082f7d41e90b",
            downloadBytes: 35_651_584,
            expandedBytes: 146_800_640,
            supportsNoJITPath: true,
            deviceVerificationStatus: defaultDeviceVerificationStatus
        )
    ]

    /// Curated portable Linux analysis recipe preset (`alpine-3.21-minimal-arm64` + pinned tooling).
    /// Strictly scoped to portable Linux binary/script inspection; never substitutes for Apple Mach-O builds.
    public static let portableBinaryAndScriptAnalysisPreset = LinuxToolingRecipePreset(
        id: "portable-binary-script-analysis",
        title: "Portable Binary & Script Analysis",
        summary: "Pinned Alpine 3.21 ARM64 rootfs with Python 3, GNU binutils, LLVM objdump, file, and jq for portable Linux binary, archive, and script analysis.",
        distributionID: "alpine-3.21-minimal-arm64",
        pinnedPackages: [
            "python3": "3.12.8-r0",
            "binutils": "2.43.1-r1",
            "llvm-objdump": "19.1.4-r0",
            "file": "5.46-r0",
            "jq": "1.7.1-r0"
        ],
        scopeBoundaryNote: "For portable Linux binary and script analysis only. Does not compile, link, or sign native iOS/iPadOS Mach-O binaries or Apple frameworks.",
        supportsNativeAppleBuilds: false
    )

    /// Curated pinned tooling recipe presets available in Rivet's Linux environment catalog.
    public static let curatedToolingPresets: [LinuxToolingRecipePreset] = [
        portableBinaryAndScriptAnalysisPreset
    ]

    public let images: [VerifiedLinuxImage]

    public init(images: [VerifiedLinuxImage] = LinuxImageCatalog.curatedImages) {
        self.images = images
    }

    public func image(withID id: String) -> VerifiedLinuxImage? {
        images.first { $0.id == id }
    }

    /// Selects the smallest compatible ARM64 image from this catalog without silently downgrading
    /// architecture or substituting an image with a missing digest.
    public func preferredImage(forPackages packages: [String]) -> VerifiedLinuxImage? {
        let arm64Candidates = images.filter { $0.architecture.lowercased() == "arm64" }
        guard !arm64Candidates.isEmpty else {
            return nil
        }

        let needsGlibcTooling = packages.contains { pkg in
            let lowered = pkg.lowercased()
            return lowered.contains("glibc")
                || lowered.contains("build-essential")
                || lowered.contains("python3-pip")
                || lowered.contains("apt")
        }

        if needsGlibcTooling,
           let debianOrUbuntu = arm64Candidates.first(where: {
               $0.id.contains("debian") || $0.id.contains("ubuntu")
           }) {
            return debianOrUbuntu
        }

        return arm64Candidates.min { lhs, rhs in
            if lhs.downloadBytes != rhs.downloadBytes {
                return lhs.downloadBytes < rhs.downloadBytes
            }
            return lhs.expandedBytes < rhs.expandedBytes
        }
    }

    /// Returns `true` iff `digest` is a 64-character ASCII hexadecimal SHA-256 string.
    public static func isValidSHA256Hex(_ digest: String) -> Bool {
        guard digest.utf8.count == 64 else {
            return false
        }
        for byte in digest.utf8 {
            let isDigit = byte >= 0x30 && byte <= 0x39
            let isLowerHex = byte >= 0x61 && byte <= 0x66
            let isUpperHex = byte >= 0x41 && byte <= 0x46
            if !isDigit && !isLowerHex && !isUpperHex {
                return false
            }
        }
        return true
    }

    /// Verifies a regular file on disk against `expected` SHA-256 digest using streaming I/O.
    /// A missing or malformed expected hash is always a recorded blocker.
    public static func verifyImageDigest(
        at url: URL,
        expected: String
    ) -> ImageVerificationResult {
        let trimmedExpected = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExpected.isEmpty, isValidSHA256Hex(trimmedExpected) else {
            return .blocked(
                reason: "Missing or malformed expected SHA-256 digest; Rivet never substitutes an unverified image."
            )
        }

        let reader: BoundedFileReader
        do {
            reader = try BoundedFileReader(url: url)
        } catch {
            return .blocked(
                reason: "Unable to open image archive '\(url.lastPathComponent)' as a regular file: \(error.localizedDescription)"
            )
        }

        let computed: String
        do {
            computed = try StreamingHasher.sha256Hex(ofFileAt: url)
        } catch {
            return .blocked(
                reason: "Unable to hash image archive '\(url.lastPathComponent)': \(error.localizedDescription)"
            )
        }

        let expectedLower = trimmedExpected.lowercased()
        guard computed == expectedLower else {
            return .blocked(
                reason: "SHA-256 digest mismatch for '\(url.lastPathComponent)': expected \(expectedLower), got \(computed)."
            )
        }

        return .verified(sha256: computed, byteCount: reader.fileSize)
    }

    /// Verifies a regular file on disk against a `VerifiedLinuxImage` catalog record.
    public static func verifyImageDigest(
        at url: URL,
        expected image: VerifiedLinuxImage
    ) -> ImageVerificationResult {
        guard image.architecture.lowercased() == "arm64" else {
            return .blocked(
                reason: "Unsupported architecture '\(image.architecture)' for '\(image.id)'; only arm64 is supported."
            )
        }
        return verifyImageDigest(at: url, expected: image.expectedSHA256)
    }

    /// Validates pinned package versions without ever substituting an unverified latest version.
    /// Returns an array of blocker messages (empty when all checks pass).
    public static func validatePinnedPackages(
        requestedPackages: [String],
        pinnedVersions: [String: String],
        availableVersions: [String: Set<String>]?,
        requireExplicitPins: Bool = false
    ) -> [String] {
        var blockers: [String] = []

        for pkg in requestedPackages {
            let trimmedPkg = pkg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPkg.isEmpty else {
                blockers.append("Package specification contains an empty package name.")
                continue
            }

            if let rawVersion = pinnedVersions[trimmedPkg] {
                let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = version.lowercased()
                if version.isEmpty || lowered == "latest" || lowered == "*" || lowered == "any" {
                    blockers.append(
                        "Package '\(trimmedPkg)' has an unpinned version ('\(rawVersion)'); Rivet will not substitute an unverified latest version."
                    )
                    continue
                }
                if let available = availableVersions {
                    if let knownVersions = available[trimmedPkg] {
                        if !knownVersions.contains(version) {
                            blockers.append(
                                "Pinned package '\(trimmedPkg)==\(version)' is unavailable in verified repository metadata; Rivet will not substitute an unverified latest version."
                            )
                        }
                    } else {
                        blockers.append(
                            "Package '\(trimmedPkg)' is unavailable in verified repository metadata."
                        )
                    }
                }
            } else if requireExplicitPins || availableVersions != nil {
                if let available = availableVersions, available[trimmedPkg] == nil {
                    blockers.append(
                        "Package '\(trimmedPkg)' is unavailable in verified repository metadata."
                    )
                } else {
                    blockers.append(
                        "Package '\(trimmedPkg)' is missing a pinned version; Rivet will not substitute an unverified latest version."
                    )
                }
            }
        }

        return blockers
    }
}
