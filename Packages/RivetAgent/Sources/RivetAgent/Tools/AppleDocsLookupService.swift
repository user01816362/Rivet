import Foundation
import RivetCore

/// Structured result produced by `AppleDocsLookupService` / `docs.apple_lookup`.
public struct AppleDocsLookupResult: Codable, Hashable, Sendable {
    public let normalizedPath: String
    public let sourceURL: String
    public let title: String
    public let markdown: String
    public let byteCount: Int
    public let truncated: Bool
    public let taintInspection: TaintInspectionResult

    public init(
        normalizedPath: String,
        sourceURL: String,
        title: String,
        markdown: String,
        byteCount: Int,
        truncated: Bool,
        taintInspection: TaintInspectionResult
    ) {
        self.normalizedPath = normalizedPath
        self.sourceURL = sourceURL
        self.title = title
        self.markdown = markdown
        self.byteCount = byteCount
        self.truncated = truncated
        self.taintInspection = taintInspection
    }
}

/// Fetches official Apple Developer DocC JSON documentation and converts it into bounded
/// `<= 8 KB` Markdown while strictly enforcing `networkOptOut`, HTTPS host pinning to
/// `developer.apple.com`, and `UntrustedInputTaintGuard` inspection.
public enum AppleDocsLookupService {
    public static let maxMarkdownBytes = 8_192
    public static let minMarkdownBytes = 512
    public static let maxResponseBytes = 524_288
    public static let allowedHost = "developer.apple.com"

    public typealias DataFetcher = @Sendable (URL) async throws -> (Data, Int)

    /// Normalizes an Apple Developer documentation path or URL into a clean DocC relative path
    /// (e.g. `"swiftui/view"` or `"foundation/urlsession"`). Rejects traversal and invalid hosts.
    public static func normalizePath(_ rawPath: String) throws -> String {
        var working = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "docs.apple_lookup",
                reason: "Parameter 'path' must be a non-empty Apple Developer documentation path (e.g. 'swiftui/view')."
            )
        }

        if let url = URL(string: working), let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            guard scheme == "https" || scheme == "http" else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "docs.apple_lookup",
                    reason: "Unsupported URL scheme '\(scheme)'; provide an Apple Developer documentation path or developer.apple.com URL."
                )
            }
            guard url.host?.lowercased() == allowedHost else {
                throw RivetAgentError.invalidToolArguments(
                    toolName: "docs.apple_lookup",
                    reason: "Only official '\(allowedHost)' documentation URLs are allowed."
                )
            }
            working = url.path
        }

        if let queryIdx = working.firstIndex(of: "?") {
            working = String(working[..<queryIdx])
        }
        if let fragIdx = working.firstIndex(of: "#") {
            working = String(working[..<fragIdx])
        }

        working = working.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let lower = working.lowercased()
        if lower.hasPrefix("tutorials/data/documentation/") {
            working = String(lower.dropFirst("tutorials/data/documentation/".count))
        } else if lower.hasPrefix("documentation/") {
            working = String(lower.dropFirst("documentation/".count))
        } else {
            working = lower
        }

        if working.hasSuffix(".json") {
            working = String(working.dropLast(".json".count))
        }
        working = working.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard !working.isEmpty,
              !working.contains(".."),
              !working.contains("\\"),
              !working.contains("//") else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "docs.apple_lookup",
                reason: "Invalid Apple documentation path '\(rawPath)'."
            )
        }

        let allowedScalars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_./")
        guard working.unicodeScalars.allSatisfy({ allowedScalars.contains($0) }) else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "docs.apple_lookup",
                reason: "Documentation path '\(rawPath)' contains unsupported characters."
            )
        }

        return working
    }

    /// Constructs the canonical Apple Developer DocC JSON endpoint URL for a normalized path.
    public static func canonicalDocCURL(forNormalizedPath normalizedPath: String) throws -> URL {
        let urlString = "https://\(allowedHost)/tutorials/data/documentation/\(normalizedPath).json"
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == allowedHost else {
            throw RivetAgentError.invalidToolArguments(
                toolName: "docs.apple_lookup",
                reason: "Could not construct a valid developer.apple.com DocC URL for '\(normalizedPath)'."
            )
        }
        return url
    }

    /// Fetches and converts an Apple Developer DocC JSON document into bounded Markdown.
    /// Strictly refuses when `networkOptOut == true`.
    public static func lookup(
        path rawPath: String,
        networkOptOut: Bool,
        maxBytes: Int = maxMarkdownBytes,
        fetcher: DataFetcher? = nil
    ) async throws -> AppleDocsLookupResult {
        if networkOptOut {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "network-policy",
                reason: "Refused 'docs.apple_lookup' because project networkOptOut is enabled.",
                nextAction: "Disable project network opt-out in settings to look up official Apple Developer documentation."
            )
        }

        let normalized = try normalizePath(rawPath)
        let url = try canonicalDocCURL(forNormalizedPath: normalized)
        let byteCap = max(minMarkdownBytes, min(maxMarkdownBytes, maxBytes))

        let fetchFn = fetcher ?? defaultFetch
        let (data, statusCode) = try await fetchFn(url)

        guard (200...299).contains(statusCode) else {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "docs-fetch",
                reason: "Apple Developer documentation lookup for '\(normalized)' returned HTTP \(statusCode).",
                nextAction: "Verify the documentation symbol path (e.g. 'swiftui/view' or 'foundation/urlsession')."
            )
        }

        guard data.count <= maxResponseBytes else {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "docs-fetch",
                reason: "Apple DocC payload exceeded \(maxResponseBytes) bytes safety cap.",
                nextAction: "Query a more specific symbol documentation path."
            )
        }

        return try convertDocCJSONToMarkdown(
            data: data,
            normalizedPath: normalized,
            sourceURL: url.absoluteString,
            maxBytes: byteCap
        )
    }

    /// Deterministically converts official Apple DocC JSON bytes into bounded `<= 8 KB` Markdown.
    public static func convertDocCJSONToMarkdown(
        data: Data,
        normalizedPath: String,
        sourceURL: String,
        maxBytes: Int = maxMarkdownBytes
    ) throws -> AppleDocsLookupResult {
        let cap = max(minMarkdownBytes, min(maxMarkdownBytes, maxBytes))
        let normalizedData = Data(data)
        guard let root = try JSONSerialization.jsonObject(with: normalizedData) as? [String: Any] else {
            throw RivetAgentError.workflowPrerequisiteFailed(
                stage: "docs-parse",
                reason: "Apple DocC response for '\(normalizedPath)' was not a JSON object.",
                nextAction: "Verify that the documentation path corresponds to a valid DocC JSON symbol."
            )
        }

        let metadata = root["metadata"] as? [String: Any] ?? [:]
        let title = (metadata["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? normalizedPath
        let roleHeading = (metadata["roleHeading"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let references = root["references"] as? [String: [String: Any]] ?? [:]

        var blocks: [String] = []
        blocks.append("# \(title)")

        var metaParts: [String] = []
        if !roleHeading.isEmpty { metaParts.append(roleHeading) }
        if let platforms = metadata["platforms"] as? [[String: Any]], !platforms.isEmpty {
            let platformStrings = platforms.compactMap { entry -> String? in
                guard let name = entry["name"] as? String else { return nil }
                if let intro = entry["introducedAt"] as? String, !intro.isEmpty {
                    return "\(name) \(intro)+"
                }
                return name
            }
            if !platformStrings.isEmpty {
                metaParts.append(platformStrings.joined(separator: ", "))
            }
        }
        if !metaParts.isEmpty {
            blocks.append("_\(metaParts.joined(separator: " • "))_")
        }

        if let abstractItems = root["abstract"] as? [[String: Any]] {
            let abstractText = AppleDocsMarkdownRenderer.renderInlineContent(abstractItems, references: references)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !abstractText.isEmpty {
                blocks.append(abstractText)
            }
        }

        if let primarySections = root["primaryContentSections"] as? [[String: Any]] {
            for section in primarySections {
                let kind = section["kind"] as? String ?? ""
                switch kind {
                case "declarations":
                    let declText = AppleDocsMarkdownRenderer.renderDeclarations(section)
                    if !declText.isEmpty {
                        blocks.append("## Declaration\n\n\(declText)")
                    }
                case "parameters":
                    let paramsText = AppleDocsMarkdownRenderer.renderParameters(section, references: references)
                    if !paramsText.isEmpty {
                        blocks.append("## Parameters\n\n\(paramsText)")
                    }
                case "content":
                    let body = AppleDocsMarkdownRenderer.renderContentBlocks(
                        section["content"] as? [[String: Any]] ?? [],
                        references: references
                    )
                    if !body.isEmpty {
                        blocks.append("## Discussion\n\n\(body)")
                    }
                default:
                    break
                }
            }
        }

        if let topicSections = root["topicSections"] as? [[String: Any]], !topicSections.isEmpty {
            let topicsText = AppleDocsMarkdownRenderer.renderTopics(topicSections, references: references)
            if !topicsText.isEmpty {
                blocks.append("## Topics\n\n\(topicsText)")
            }
        }

        blocks.append("_Source: \(sourceURL)_")

        let rawMarkdown = blocks.joined(separator: "\n\n")
        let envelope = UntrustedInputTaintGuard.wrap(
            rawMarkdown,
            sourceKind: .documentation,
            sourceLabel: normalizedPath
        )

        let (bounded, wasTruncated) = AppleDocsMarkdownRenderer.truncateUTF8(envelope.sanitizedContent, maxBytes: cap)
        return AppleDocsLookupResult(
            normalizedPath: normalizedPath,
            sourceURL: sourceURL,
            title: title,
            markdown: bounded,
            byteCount: bounded.utf8.count,
            truncated: wasTruncated,
            taintInspection: envelope.inspection
        )
    }

    // MARK: - Private Network Fetcher

    private static let defaultFetch: DataFetcher = { url in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpCookieStorage = nil
        config.urlCache = nil
        let delegate = AppleDocsHostPinningDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Rivet-DocsLookup/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }
}

private final class AppleDocsHostPinningDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if request.url?.scheme?.lowercased() == "https",
           request.url?.host?.lowercased() == AppleDocsLookupService.allowedHost {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
