import Foundation
import RivetCore

/// Pinned official Xcode `.xip` byte-offset SDK index entry.
/// Contains zero Apple SDK bytes — only public URL metadata and the expected SHA-256
/// of the bundled byte-offset index JSON.
public struct AppleSDKPin: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { "\(sdkName)-\(sdkVersion)" }

    public let sdkName: String
    public let sdkVersion: String
    public let displayName: String
    public let xcodeVersion: String
    public let resourceName: String
    public let expectedIndexSHA256: String
    public let xipDownloadURL: URL
    public let downloadBytesEstimate: Int64
    public let installedBytesEstimate: Int64

    public init(
        sdkName: String = "iphoneos",
        sdkVersion: String,
        displayName: String? = nil,
        xcodeVersion: String,
        resourceName: String,
        expectedIndexSHA256: String,
        xipDownloadURL: URL,
        downloadBytesEstimate: Int64,
        installedBytesEstimate: Int64
    ) {
        self.sdkName = sdkName
        self.sdkVersion = sdkVersion
        self.displayName = displayName ?? "iOS \(sdkVersion)"
        self.xcodeVersion = xcodeVersion
        self.resourceName = resourceName
        self.expectedIndexSHA256 = expectedIndexSHA256.lowercased()
        self.xipDownloadURL = xipDownloadURL
        self.downloadBytesEstimate = downloadBytesEstimate
        self.installedBytesEstimate = installedBytesEstimate
    }
}

/// Catalog of pinned official zero-Apple-bytes SDK byte-offset indexes.
public enum AppleSDKCatalog: Sendable {
    public static let iphoneos27_3 = AppleSDKPin(
        sdkName: "iphoneos",
        sdkVersion: "27.3",
        displayName: "iOS 27.3",
        xcodeVersion: "27.3",
        resourceName: "iphoneos-27.3",
        expectedIndexSHA256: "10dcfe1270079fcac19bcdf2ccc79159dc0fde1e0cec00a1f839bc5a94b0f116",
        xipDownloadURL: URL(string: "https://download.developer.apple.com/Developer_Tools/Xcode_27.3/Xcode_27.3.xip")!,
        downloadBytesEstimate: 310_000_772,
        installedBytesEstimate: 83_310_262
    )

    public static let iphoneos27_2 = AppleSDKPin(
        sdkName: "iphoneos",
        sdkVersion: "27.2",
        displayName: "iOS 27.2",
        xcodeVersion: "27.2",
        resourceName: "iphoneos-27.2",
        expectedIndexSHA256: "340309026235772f644e24ea68c282059c2bbbbcc23e7fe6713134b20eed7bd6",
        xipDownloadURL: URL(string: "https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!,
        downloadBytesEstimate: 302_000_000,
        installedBytesEstimate: 82_000_000
    )

    /// Available pinned official iOS device SDKs, newest first.
    public static let pinnedSDKs: [AppleSDKPin] = [
        iphoneos27_3,
        iphoneos27_2
    ]

    public static func newestPin() -> AppleSDKPin {
        iphoneos27_3
    }

    public static func pin(forVersion sdkVersion: String) -> AppleSDKPin? {
        pinnedSDKs.first { $0.sdkVersion == sdkVersion }
    }

    public static func pin(resourceName: String) -> AppleSDKPin? {
        pinnedSDKs.first { $0.resourceName == resourceName }
    }

    /// Locates a bundled index JSON file, checking both `SDKIndex/` and the bundle root.
    public static func locateIndexURL(resourceName: String, in bundle: Bundle) -> URL? {
        if let nested = bundle.url(forResource: resourceName, withExtension: "json", subdirectory: "SDKIndex") {
            return nested
        }
        return bundle.url(forResource: resourceName, withExtension: "json", subdirectory: nil)
    }

    /// Locates the bundled index JSON file for `pin`, checking both `SDKIndex/` and the bundle root.
    public static func locateIndexURL(for pin: AppleSDKPin, in bundle: Bundle) -> URL? {
        locateIndexURL(resourceName: pin.resourceName, in: bundle)
    }

    /// Loads, SHA-256 verifies against `pin.expectedIndexSHA256`, decodes, and validates
    /// the pinned `AppleXIPSDKIndex` from `bundle`.
    public static func loadVerifiedIndex(for pin: AppleSDKPin, in bundle: Bundle) throws -> AppleXIPSDKIndex {
        guard let url = locateIndexURL(for: pin, in: bundle) else {
            throw AppleXIPIndexError.indexNotFound(pin.resourceName)
        }
        let data = try Data(contentsOf: url)
        let actualSHA = StreamingHasher.sha256Hex(of: data)
        let expectedSHA = pin.expectedIndexSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualSHA == expectedSHA else {
            throw AppleXIPIndexError.indexDigestMismatch(expected: expectedSHA, actual: actualSHA)
        }
        return try AppleXIPSDKIndex.decode(data)
    }
}
