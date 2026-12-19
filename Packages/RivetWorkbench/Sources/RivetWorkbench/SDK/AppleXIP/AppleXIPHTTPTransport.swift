import Foundation

/// Structured failures for official Apple `.xip` HTTP byte-range SDK installation.
public enum AppleXIPInstallError: Error, LocalizedError, Equatable, Sendable {
    case networkOptOutEnabled
    case offline
    case sessionExpired
    case agreementRequired(URL)
    case rangeUnsupported
    case serverError(Int)
    case unexpectedResponse(Int)
    case insufficientStorage(neededBytes: Int64, availableBytes: Int64)
    case checksumMismatch(path: String, expected: String, actual: String)
    case corruptDownload(String)
    case indexUnavailable(String)
    case cancelled
    case paused
    case writeFailed(String)

    /// True when retrying the individual range request after backoff is safe.
    public var isTransient: Bool {
        switch self {
        case .offline:
            return true
        case .serverError(let code):
            return code == 429 || (500..<600).contains(code)
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .networkOptOutEnabled:
            return "Network access is disabled by Rivet's offline privacy setting."
        case .offline:
            return "Network connection is unavailable. Retry when back online to resume."
        case .sessionExpired:
            return "Apple Developer download session expired. Sign in again to resume."
        case .agreementRequired(let url):
            return "Apple Developer agreement acceptance is required at \(url.absoluteString)."
        case .rangeUnsupported:
            return "Server returned HTTP 200 instead of 206 Partial Content; HTTP byte-range requests are unsupported."
        case .serverError(let code):
            return "Apple download server returned transient HTTP \(code)."
        case .unexpectedResponse(let code):
            return "Unexpected HTTP response \(code) from Apple download server."
        case .insufficientStorage(let needed, let available):
            return "Insufficient free storage: need \(needed) bytes, only \(available) bytes available."
        case .checksumMismatch(let path, let expected, let actual):
            return "SHA-256 verification failed for '\(path)': expected \(expected.prefix(12))..., got \(actual.prefix(12))...."
        case .corruptDownload(let detail):
            return "Corrupt SDK download stream: \(detail)"
        case .indexUnavailable(let detail):
            return "SDK byte-offset index unavailable: \(detail)"
        case .cancelled:
            return "SDK installation was cancelled."
        case .paused:
            return "SDK installation was paused; progress has been saved."
        case .writeFailed(let detail):
            return "Failed to write staged SDK file: \(detail)"
        }
    }
}

/// Sanitized subset of HTTP response metadata used for classification (never captures cookies).
public struct AppleHTTPResponseInfo: Equatable, Sendable {
    public let status: Int
    public let contentRange: String?
    public let location: URL?
    public let contentType: String?

    public init(status: Int, contentRange: String?, location: URL?, contentType: String?) {
        self.status = status
        self.contentRange = contentRange
        self.location = location
        self.contentType = contentType
    }

    public init(_ response: HTTPURLResponse) {
        let loc = response.value(forHTTPHeaderField: "Location")
            .flatMap { URL(string: $0, relativeTo: response.url)?.absoluteURL }
        self.init(
            status: response.statusCode,
            contentRange: response.value(forHTTPHeaderField: "Content-Range"),
            location: loc,
            contentType: response.value(forHTTPHeaderField: "Content-Type")
        )
    }
}

/// Classifies Apple CDN HTTP responses and `URLError`s without ever following 3xx redirects blindly.
public enum AppleHTTPResponseClassifier: Sendable {
    public static let defaultAgreementURL = URL(string: "https://developer.apple.com/account/")!

    private static let signInHosts: [String] = [
        "idmsa.apple.com",
        "appleid.apple.com"
    ]

    private static let offlineCodes: Set<URLError.Code> = [
        .notConnectedToInternet,
        .networkConnectionLost,
        .timedOut,
        .cannotFindHost,
        .cannotConnectToHost,
        .dataNotAllowed,
        .internationalRoamingOff,
        .dnsLookupFailed
    ]

    /// Returns `nil` when `info` is a valid HTTP `206` matching `requested`, or a structured error otherwise.
    public static func classify(_ info: AppleHTTPResponseInfo, requested: Range<Int>) -> AppleXIPInstallError? {
        if info.contentType?.lowercased().hasPrefix("text/html") == true {
            return .agreementRequired(defaultAgreementURL)
        }
        switch info.status {
        case 206:
            guard let parsed = info.contentRange.flatMap(parseContentRange), parsed == requested else {
                return .unexpectedResponse(206)
            }
            return nil
        case 200:
            return .rangeUnsupported
        case 401, 403:
            return .sessionExpired
        case 300..<400:
            return classifyRedirect(info.location, status: info.status)
        case 429, 500..<600:
            return .serverError(info.status)
        default:
            return .unexpectedResponse(info.status)
        }
    }

    public static func classifyError(_ error: Error) -> AppleXIPInstallError {
        if let known = error as? AppleXIPInstallError { return known }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return .cancelled }
            if offlineCodes.contains(urlError.code) { return .offline }
            return .unexpectedResponse(urlError.errorCode)
        }
        return .corruptDownload(error.localizedDescription)
    }

    /// Parses `"bytes a-b/total"` into half-open `a..<(b + 1)` with overflow protection.
    public static func parseContentRange(_ header: String) -> Range<Int>? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = trimmed.dropFirst(6).split(separator: "/").first ?? ""
        let bounds = spec.split(separator: "-")
        guard bounds.count == 2,
              let lo = Int(bounds[0]),
              let hi = Int(bounds[1]),
              lo >= 0,
              lo <= hi else {
            return nil
        }
        let (upper, overflow) = hi.addingReportingOverflow(1)
        guard !overflow else { return nil }
        return lo..<upper
    }

    private static func classifyRedirect(_ location: URL?, status: Int) -> AppleXIPInstallError {
        guard let location else { return .sessionExpired }
        let path = location.path.lowercased()
        if path.contains("terms") || path.contains("agree") {
            return .agreementRequired(stripQueryAndFragment(location))
        }
        if let host = location.host?.lowercased(),
           signInHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return .sessionExpired
        }
        if path.contains("/account") || path.contains("signin") || path.contains("login") {
            return .sessionExpired
        }
        return .unexpectedResponse(status)
    }

    private static func stripQueryAndFragment(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? defaultAgreementURL
    }
}

/// Streaming HTTP Range response handle.
public struct AppleRangeStreamResponse: Sendable {
    public let info: AppleHTTPResponseInfo
    public let body: AsyncThrowingStream<Data, Error>
    public let cancel: @Sendable () -> Void

    public init(
        info: AppleHTTPResponseInfo,
        body: AsyncThrowingStream<Data, Error>,
        cancel: @escaping @Sendable () -> Void = {}
    ) {
        self.info = info
        self.body = body
        self.cancel = cancel
    }
}

/// Abstract transport for fetching byte ranges (injectable in unit tests).
public protocol AppleRangeTransport: Sendable {
    func fetchRange(
        url: URL,
        range: Range<Int>,
        cookie: AppleDownloadCookie
    ) async throws -> AppleRangeStreamResponse
}

/// Ephemeral `URLSession`-backed range transport with cookies, credentials, and cache disabled
/// and a strict redirect-blocking delegate so 3xx responses are classified, never blindly followed.
public final class EphemeralAppleRangeTransport: AppleRangeTransport, @unchecked Sendable {
    private let session: URLSession
    private let allowedCookieHost: String?

    public init(allowedCookieHost: String? = nil) {
        self.allowedCookieHost = allowedCookieHost?.lowercased()
        let config = Self.makeEphemeralConfiguration()
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    public static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 4
        return config
    }

    public func makeRequest(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let host = url.host?.lowercased(), shouldAttachCookie(to: host, scheme: url.scheme) {
            request.setValue(cookie.cookieHeaderValue, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    public func fetchRange(
        url: URL,
        range: Range<Int>,
        cookie: AppleDownloadCookie
    ) async throws -> AppleRangeStreamResponse {
        let handler = RedirectBlockingRangeTaskDelegate()
        let task = session.dataTask(with: makeRequest(url: url, range: range, cookie: cookie))
        task.delegate = handler
        let info = try await handler.start(task)
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let readerTask = Task {
                do {
                    while let chunk = try await handler.nextChunk() {
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                readerTask.cancel()
                task.cancel()
            }
        }
        return AppleRangeStreamResponse(info: info, body: stream, cancel: { task.cancel() })
    }

    private func shouldAttachCookie(to host: String, scheme: String?) -> Bool {
        if let allowedCookieHost {
            return host == allowedCookieHost
        }
        return scheme?.lowercased() == "https" && AppleDownloadCookie.isAppleDomain(host)
    }
}

/// Per-task delegate enforcing backpressure and blocking ALL 3xx redirects so
/// `AppleHTTPResponseClassifier` classifies them without ever forwarding cookies.
private final class RedirectBlockingRangeTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let highWaterBytes = 4 * 1024 * 1024
    private static let lowWaterBytes = 1 * 1024 * 1024

    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var responseWaiter: CheckedContinuation<AppleHTTPResponseInfo, Error>?
    private var bodyWaiter: CheckedContinuation<Data?, Error>?
    private var queue: [Data] = []
    private var head = 0
    private var bufferedBytes = 0
    private var isSuspended = false
    private var finished = false
    private var terminalError: Error?

    func start(_ task: URLSessionDataTask) async throws -> AppleHTTPResponseInfo {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                self.task = task
                self.responseWaiter = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func nextChunk() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                lock.lock()
                if let piece = popLocked() {
                    lock.unlock()
                    continuation.resume(returning: piece)
                    return
                }
                if finished {
                    let err = terminalError
                    lock.unlock()
                    if let err {
                        continuation.resume(throwing: err)
                    } else {
                        continuation.resume(returning: nil)
                    }
                    return
                }
                bodyWaiter = continuation
                lock.unlock()
            }
        } onCancel: { [weak self] in
            self?.cancelTask()
        }
    }

    private func cancelTask() {
        lock.lock()
        let active = task
        lock.unlock()
        active?.cancel()
    }

    private func popLocked() -> Data? {
        guard head < queue.count else { return nil }
        let piece = queue[head]
        head += 1
        if head > 64 {
            queue.removeFirst(head)
            head = 0
        }
        bufferedBytes -= piece.count
        if isSuspended, bufferedBytes < Self.lowWaterBytes {
            isSuspended = false
            task?.resume()
        }
        return piece
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        // Never blindly follow redirects with cookies; let caller classify the 3xx response.
        nil
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let waiter = responseWaiter
        responseWaiter = nil
        lock.unlock()
        if let http = response as? HTTPURLResponse {
            waiter?.resume(returning: AppleHTTPResponseInfo(http))
        } else {
            waiter?.resume(throwing: URLError(.badServerResponse))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if let waiter = bodyWaiter {
            bodyWaiter = nil
            lock.unlock()
            waiter.resume(returning: data)
            return
        }
        queue.append(data)
        bufferedBytes += data.count
        if !isSuspended, bufferedBytes > Self.highWaterBytes {
            isSuspended = true
            dataTask.suspend()
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let rWaiter = responseWaiter
        responseWaiter = nil
        finished = true
        terminalError = error
        let bWaiter = bodyWaiter
        bodyWaiter = nil
        lock.unlock()

        rWaiter?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error {
            bWaiter?.resume(throwing: error)
        } else {
            bWaiter?.resume(returning: nil)
        }
    }
}
