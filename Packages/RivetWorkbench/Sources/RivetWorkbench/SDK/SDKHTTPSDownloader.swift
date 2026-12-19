import CryptoKit
import Foundation
import RivetCore

/// Metadata for an open-source community SDK archive asset published via `theos/sdks` GitHub releases.
public struct OpenSourceSDKReleaseAsset: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let tagName: String
    public let downloadURL: URL
    public let byteSize: Int64
    public let summary: String
    public let attributionLabel: String

    public init(
        id: String,
        name: String,
        tagName: String,
        downloadURL: URL,
        byteSize: Int64,
        summary: String,
        attributionLabel: String = "Open-Source Community SDK (theos/sdks)"
    ) {
        self.id = id
        self.name = name
        self.tagName = tagName
        self.downloadURL = downloadURL
        self.byteSize = byteSize
        self.summary = summary
        self.attributionLabel = attributionLabel
    }
}

/// HTTPS SDK archive downloader and `theos/sdks` open-source release index fetcher.
/// Strictly respects `networkOptOut`, enforces HTTPS, streams downloads with bounded memory,
/// and supports pinned SHA-256 verification.
public enum SDKHTTPSDownloader: Sendable {
    public static let theosSDKsReleasesURL = URL(string: "https://api.github.com/repos/theos/sdks/releases")!

    /// Streams a `.zip`, `.tar.xz`, or `.tar.gz` SDK archive over HTTPS to `destinationURL`,
    /// verifies optional `expectedSHA256`, and returns the computed lowercase 64-char SHA-256 digest.
    public static func downloadArchive(
        from url: URL,
        to destinationURL: URL,
        expectedSHA256: String? = nil,
        networkOptOut: Bool = false,
        session: URLSession? = nil,
        onProgress: (@Sendable (SDKInstallProgress) -> Void)? = nil
    ) async throws -> String {
        guard !networkOptOut else {
            throw AppleXIPInstallError.networkOptOutEnabled
        }
        guard url.scheme?.lowercased() == "https" else {
            throw RivetWorkbenchError.sdkManifestInvalid(
                reason: "Only HTTPS SDK download URLs are permitted (got '\(url.scheme ?? "none")')."
            )
        }

        let ownsSession = (session == nil)
        let activeSession = session ?? makeEphemeralSession()
        defer { if ownsSession { activeSession.finishTasksAndInvalidate() } }

        onProgress?(SDKInstallProgress(
            phase: .downloading,
            detail: "Connecting to \(url.host ?? url.absoluteString)..."
        ))

        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("RivetWorkbench/1.0", forHTTPHeaderField: "User-Agent")

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await activeSession.bytes(for: request)
        } catch {
            throw AppleHTTPResponseClassifier.classifyError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppleXIPInstallError.unexpectedResponse(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                throw AppleXIPInstallError.serverError(http.statusCode)
            }
            throw AppleXIPInstallError.unexpectedResponse(http.statusCode)
        }

        let expectedLength = http.expectedContentLength > 0 ? http.expectedContentLength : 0
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".dl-\(UUID().uuidString.lowercased()).part")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw AppleXIPInstallError.writeFailed("Could not create temporary download file.")
        }
        let handle = try FileHandle(forWritingTo: tempURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var completedBytes: Int64 = 0
        var lastReported: Int64 = 0

        for try await byte in bytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                completedBytes += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                if completedBytes - lastReported >= 262_144 {
                    lastReported = completedBytes
                    onProgress?(SDKInstallProgress(
                        phase: .downloading,
                        completedBytes: completedBytes,
                        totalBytes: expectedLength,
                        detail: "Downloading \(url.lastPathComponent)..."
                    ))
                }
            }
        }

        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            completedBytes += Int64(buffer.count)
        }
        try handle.close()

        let computedSHA = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if let expectedSHA256 {
            let normalized = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard computedSHA == normalized else {
                throw RivetWorkbenchError.sdkDigestMismatch(expected: normalized, actual: computedSHA)
            }
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)

        onProgress?(SDKInstallProgress(
            phase: .verifying,
            completedBytes: completedBytes,
            totalBytes: max(expectedLength, completedBytes),
            detail: "Archive download verified."
        ))
        return computedSHA
    }

    /// Fetches available iPhoneOS SDK archives from the `theos/sdks` GitHub releases feed,
    /// explicitly labeling every item as an open-source community SDK.
    public static func fetchTheosSDKReleases(
        networkOptOut: Bool = false,
        session: URLSession? = nil
    ) async throws -> [OpenSourceSDKReleaseAsset] {
        guard !networkOptOut else {
            throw AppleXIPInstallError.networkOptOutEnabled
        }

        let ownsSession = (session == nil)
        let activeSession = session ?? makeEphemeralSession()
        defer { if ownsSession { activeSession.finishTasksAndInvalidate() } }

        var request = URLRequest(url: theosSDKsReleasesURL)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("RivetWorkbench/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await activeSession.data(for: request)
        } catch {
            throw AppleHTTPResponseClassifier.classifyError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppleXIPInstallError.unexpectedResponse(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                throw AppleXIPInstallError.serverError(http.statusCode)
            }
            throw AppleXIPInstallError.unexpectedResponse(http.statusCode)
        }

        return try parseTheosReleasesJSON(data)
    }

    /// Parses a GitHub `/releases` JSON payload into filtered iPhoneOS open-source community assets.
    public static func parseTheosReleasesJSON(_ data: Data) throws -> [OpenSourceSDKReleaseAsset] {
        struct GitHubAsset: Decodable {
            let id: Int
            let name: String
            let size: Int64
            let browser_download_url: URL
        }
        struct GitHubRelease: Decodable {
            let tag_name: String
            let name: String?
            let assets: [GitHubAsset]
        }

        let releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
        var assets: [OpenSourceSDKReleaseAsset] = []
        let supportedSuffixes = [".sdk.zip", ".zip", ".tar.xz", ".txz", ".tar.gz", ".tgz"]

        for release in releases {
            for asset in release.assets {
                let lower = asset.name.lowercased()
                guard lower.contains("iphoneos"),
                      !lower.contains("simulator"),
                      supportedSuffixes.contains(where: { lower.hasSuffix($0) }),
                      asset.browser_download_url.scheme?.lowercased() == "https" else {
                    continue
                }
                assets.append(OpenSourceSDKReleaseAsset(
                    id: "\(release.tag_name)-\(asset.id)",
                    name: asset.name,
                    tagName: release.tag_name,
                    downloadURL: asset.browser_download_url,
                    byteSize: asset.size,
                    summary: "Community open-source SDK release \(release.name ?? release.tag_name) from theos/sdks.",
                    attributionLabel: "Open-Source Community SDK (theos/sdks)"
                ))
            }
        }
        return assets
    }

    private static func makeEphemeralSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        return URLSession(configuration: config)
    }
}
