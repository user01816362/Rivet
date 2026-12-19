import Foundation
import RivetCore

/// Transparent runtime support state for an ARM64 Linux rootfs on iOS.
/// Always distinguishes downloaded/verified rootfs files from the execution host
/// (local hypervisor/runtime vs SSH bridge), never faking Linux execution.
public enum LinuxRuntimeSupportState: Codable, Hashable, Sendable {
    case rootfsNotDownloaded
    case downloading(progress: Double)
    case rootfsExtractedAwaitingRuntime
    case readyViaSSHBridge

    public var displayTitle: String {
        switch self {
        case .rootfsNotDownloaded:
            return "Rootfs Not Downloaded"
        case .downloading(let progress):
            let pct = Int(max(0, min(1, progress)) * 100)
            return "Downloading (\(pct)%)"
        case .rootfsExtractedAwaitingRuntime:
            return "Rootfs Verified & Extracted (Awaiting Runtime)"
        case .readyViaSSHBridge:
            return "Ready via SSH Bridge"
        }
    }

    public var honestExplanation: String {
        switch self {
        case .rootfsNotDownloaded:
            return "No ARM64 Linux root filesystem is downloaded locally yet."
        case .downloading(let progress):
            let pct = Int(max(0, min(1, progress)) * 100)
            return "Downloading pinned ARM64 Linux rootfs archive (\(pct)%) before mandatory SHA-256 verification."
        case .rootfsExtractedAwaitingRuntime:
            return "ARM64 rootfs archive is SHA-256 verified and extracted inside the lease workspace. iOS does not expose a native Linux kernel/VM; attach a Linux runtime or use a Remote SSH Linux host to execute ELF binaries."
        case .readyViaSSHBridge:
            return "Connected to a verified remote Linux host via interactive SSH PTY for full ELF execution."
        }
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

extension LinuxImageCatalog {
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

    /// Reverse-engineering essentials preset (`re-essentials`).
    public static let reEssentialsPreset = LinuxToolingRecipePreset(
        id: "re-essentials",
        title: "RE Essentials (ELF, Objdump, Python)",
        summary: "Alpine 3.21 ARM64 rootfs pinned with binutils, radare2, python3, file, and xxd for authorized ELF & firmware analysis.",
        distributionID: "alpine-3.21-minimal-arm64",
        pinnedPackages: [
            "binutils": "2.43.1-r1",
            "python3": "3.12.8-r0",
            "file": "5.46-r0",
            "xxd": "9.1.0707-r0",
            "radare2": "5.9.8-r0"
        ],
        scopeBoundaryNote: "Portable Linux ELF/script analysis only; never builds native Apple Mach-O targets or removes DRM.",
        supportsNativeAppleBuilds: false
    )

    /// Portable C/Clang + Python development preset (`dev-clang-python`).
    public static let devClangPythonPreset = LinuxToolingRecipePreset(
        id: "dev-clang-python",
        title: "Dev Clang & Python (Debian 12)",
        summary: "Debian 12 ARM64 slim rootfs pinned with clang, lld, cmake, python3, and git for portable Linux tools and scripts.",
        distributionID: "debian-12-slim-arm64",
        pinnedPackages: [
            "clang": "14.0-55.7~deb12u1",
            "lld": "14.0-55.7~deb12u1",
            "cmake": "3.25.1-1",
            "python3": "3.11.2-1+b1",
            "git": "1:2.39.5-0+deb12u1"
        ],
        scopeBoundaryNote: "Portable Linux ARM64 compilation only; Apple iOS/macOS builds require a macOS SSH build host.",
        supportsNativeAppleBuilds: false
    )

    /// Ultra-lightweight BusyBox shell preset (`minimal-busybox`).
    public static let minimalBusyboxPreset = LinuxToolingRecipePreset(
        id: "minimal-busybox",
        title: "Minimal BusyBox (Alpine 3.21)",
        summary: "Smallest 3.5 MiB Alpine 3.21 ARM64 minirootfs with busybox and ca-certificates for fast offline rootfs inspection.",
        distributionID: "alpine-3.21-minimal-arm64",
        pinnedPackages: [
            "busybox": "1.37.0-r8",
            "ca-certificates": "20241121-r1"
        ],
        scopeBoundaryNote: "Minimal POSIX userland rootfs; requires an attached Linux runtime or SSH bridge to execute ELF binaries.",
        supportsNativeAppleBuilds: false
    )

    /// Curated pinned tooling recipe presets available in Rivet's Linux environment catalog.
    public static let curatedToolingPresets: [LinuxToolingRecipePreset] = [
        portableBinaryAndScriptAnalysisPreset,
        reEssentialsPreset,
        devClangPythonPreset,
        minimalBusyboxPreset
    ]
}
