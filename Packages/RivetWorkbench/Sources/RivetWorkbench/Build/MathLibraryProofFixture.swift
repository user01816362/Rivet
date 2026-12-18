import Foundation
import RivetCore

/// Generated **RivetMath** proof workspace bundle containing Swift library source,
/// companion harness source, `Package.swift`, and an owned Mach-O `.dylib` fixture
/// with a fixed-size version label in `__DATA,__const`.
public struct MathLibraryFixtureBundle: Equatable, Hashable, Sendable {
    public let rootURL: URL
    public let packageManifestURL: URL
    public let mathSourceURL: URL
    public let harnessSourceURL: URL
    public let dylibFixtureURL: URL
    public let dylibSHA256: String
    public let versionLabel: String
    public let versionLabelFileOffset: UInt64

    public init(
        rootURL: URL,
        packageManifestURL: URL,
        mathSourceURL: URL,
        harnessSourceURL: URL,
        dylibFixtureURL: URL,
        dylibSHA256: String,
        versionLabel: String,
        versionLabelFileOffset: UInt64
    ) {
        self.rootURL = rootURL
        self.packageManifestURL = packageManifestURL
        self.mathSourceURL = mathSourceURL
        self.harnessSourceURL = harnessSourceURL
        self.dylibFixtureURL = dylibFixtureURL
        self.dylibSHA256 = dylibSHA256
        self.versionLabel = versionLabel
        self.versionLabelFileOffset = versionLabelFileOffset
    }
}

/// Deterministic generator for Milestone 4's owned **RivetMath** dynamic library workspace
/// and companion Mach-O `.dylib` fixture containing `"RIVET_MATH_VER=1.0.0"` in `__DATA,__const`.
public enum MathLibraryProofFixture {
    public static let defaultVersionLabel = "RIVET_MATH_VER=1.0.0"
    public static let samplePatchedVersionLabel = "RIVET_MATH_VER=1.0.1"

    /// Builds a deterministic 64-bit ARM64 Mach-O dynamic library (`MH_DYLIB`) embedding
    /// `versionLabel` at the start of `__DATA,__const` and exporting `rivetAdd` / `rivetScale` symbols.
    public static func buildMathDylibBinary(
        versionLabel: String = defaultVersionLabel
    ) -> Data {
        AtlasFixtureBuilder.buildTinyMachOBinary(
            versionLabel: versionLabel,
            extraPayloadBytes: 0,
            extraSymbols: [
                "_$s9RivetMath8rivetAddyS2i_SitF",
                "_$s9RivetMath10rivetScaleyS2d_SdtF",
                "_rivet_math_version_label"
            ],
            linkedDylibs: [
                "/usr/lib/libSystem.B.dylib"
            ],
            uuidBytes: [
                0x52, 0x49, 0x56, 0x4D, 0x01, 0x00, 0x50, 0x00,
                0x80, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00
            ],
            fileType: 0x0000_0006 // MH_DYLIB
        )
    }

    /// Writes the full **RivetMath** proof workspace (`Package.swift`, `Sources/RivetMath/RivetMath.swift`,
    /// `Sources/RivetMathHarness/main.swift`, and `Builds/libRivetMath.dylib`) inside `directory`.
    public static func generate(in directory: URL) throws -> MathLibraryFixtureBundle {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw RivetWorkbenchError.buildFixtureGenerationFailed(reason: error.localizedDescription)
        }

        let packageURL = try SafePath.resolve(relativePath: "Package.swift", inside: directory)
        let mathSourceURL = try SafePath.resolve(relativePath: "Sources/RivetMath/RivetMath.swift", inside: directory)
        let harnessSourceURL = try SafePath.resolve(relativePath: "Sources/RivetMathHarness/main.swift", inside: directory)
        let dylibURL = try SafePath.resolve(relativePath: "Builds/libRivetMath.dylib", inside: directory)

        let textFiles: [(url: URL, content: String)] = [
            (packageURL, Self.packageManifestSource),
            (mathSourceURL, Self.rivetMathSource),
            (harnessSourceURL, Self.rivetMathHarnessSource)
        ]

        for entry in textFiles {
            try FileManager.default.createDirectory(
                at: entry.url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(entry.content.utf8).write(to: entry.url, options: [.atomic])
        }

        let dylibData = buildMathDylibBinary(versionLabel: defaultVersionLabel)
        guard let constOffset = MachOPatchInspector.findSectionFileOffset(
            in: dylibData,
            segmentName: "__DATA",
            sectionName: "__const"
        ) else {
            throw RivetWorkbenchError.buildFixtureGenerationFailed(
                reason: "Unable to locate __DATA,__const section offset in generated RivetMath dylib fixture."
            )
        }

        let labelBytes = Data(defaultVersionLabel.utf8)
        guard let observedSlice = dylibData.rivetSlice(offset: Int(constOffset), count: labelBytes.count),
              observedSlice == labelBytes else {
            throw RivetWorkbenchError.buildFixtureGenerationFailed(
                reason: "Generated RivetMath dylib fixture did not contain expected version label at __DATA,__const."
            )
        }

        try FileManager.default.createDirectory(
            at: dylibURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try dylibData.write(to: dylibURL, options: [.atomic])
        let sha256 = try StreamingHasher.sha256Hex(ofFileAt: dylibURL)

        return MathLibraryFixtureBundle(
            rootURL: directory,
            packageManifestURL: packageURL,
            mathSourceURL: mathSourceURL,
            harnessSourceURL: harnessSourceURL,
            dylibFixtureURL: dylibURL,
            dylibSHA256: sha256,
            versionLabel: defaultVersionLabel,
            versionLabelFileOffset: constOffset
        )
    }

    // MARK: - Embedded Owned Sources

    public static let packageManifestSource = """
    // swift-tools-version: 6.0
    import PackageDescription

    let package = Package(
        name: "RivetMath",
        platforms: [
            .iOS("27.0"),
            .macOS("15.0")
        ],
        products: [
            .library(
                name: "RivetMath",
                type: .dynamic,
                targets: ["RivetMath"]
            ),
            .executable(
                name: "RivetMathHarness",
                targets: ["RivetMathHarness"]
            )
        ],
        targets: [
            .target(
                name: "RivetMath",
                swiftSettings: [.swiftLanguageMode(.v6)]
            ),
            .executableTarget(
                name: "RivetMathHarness",
                dependencies: ["RivetMath"],
                swiftSettings: [.swiftLanguageMode(.v6)]
            )
        ]
    )
    """

    public static let rivetMathSource = """
    import Foundation

    /// Fixed-size version label embedded for Milestone 4 library verification.
    public let rivetMathVersionLabel = "RIVET_MATH_VER=1.0.0"

    /// Deterministic integer addition exported by the RivetMath proof library.
    public func rivetAdd(_ lhs: Int, _ rhs: Int) -> Int {
        lhs &+ rhs
    }

    /// Deterministic floating-point scaling exported by the RivetMath proof library.
    public func rivetScale(_ value: Double, by factor: Double) -> Double {
        guard value.isFinite, factor.isFinite else { return 0 }
        return value * factor
    }
    """

    public static let rivetMathHarnessSource = """
    import Foundation
    import RivetMath

    let sum = rivetAdd(20, 22)
    let scaled = rivetScale(3.5, by: 4.0)
    assert(sum == 42, "Expected rivetAdd(20, 22) == 42")
    assert(scaled == 14.0, "Expected rivetScale(3.5, by: 4.0) == 14.0")
    print("\\(rivetMathVersionLabel) sum=\\(sum) scaled=\\(scaled)")
    """
}
