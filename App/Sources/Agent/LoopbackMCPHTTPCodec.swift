import Foundation

/// Parsed HTTP/1.1 request extracted by `LoopbackMCPHTTPCodec` for `POST /mcp`.
struct ParsedLoopbackHTTPRequest: Sendable {
    let method: String
    let path: String
    let hostHeader: String?
    let originHeader: String?
    let body: Data
}

/// Serialized HTTP/1.1 JSON response emitted by `LoopbackMCPServer`.
struct LoopbackHTTPResponse: Sendable {
    let statusCode: Int
    let reasonPhrase: String
    let extraHeaders: [String: String]
    let body: Data

    init(
        statusCode: Int,
        reasonPhrase: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.extraHeaders = extraHeaders
        self.body = body
    }

    func serialize() -> Data {
        var headerLines: [String] = [
            "HTTP/1.1 \(statusCode) \(reasonPhrase)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close"
        ]
        for (key, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            headerLines.append("\(key): \(value)")
        }
        headerLines.append("")
        headerLines.append("")
        var payload = Data(headerLines.joined(separator: "\r\n").utf8)
        payload.append(body)
        return payload
    }
}

/// Incremental parse state for bounded HTTP/1.1 request buffers.
enum LoopbackHTTPParseOutcome: Sendable {
    case incomplete
    case parsed(ParsedLoopbackHTTPRequest)
    case rejected(LoopbackHTTPResponse)
}

/// Bounded, overflow-safe, `Data.startIndex`-normalized HTTP/1.1 parser for loopback MCP requests.
enum LoopbackMCPHTTPCodec {
    static let maxHeaderBytes: Int = 16_384
    static let maxBodyBytes: Int = 1_048_576

    static func parseRequest(from raw: Data) -> LoopbackHTTPParseOutcome {
        let normalized = Data(raw)
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let headerRange = normalized.range(of: separator) else {
            if normalized.count > maxHeaderBytes {
                return .rejected(headersTooLarge())
            }
            return .incomplete
        }

        let headerCount = normalized.distance(from: normalized.startIndex, to: headerRange.lowerBound)
        guard headerCount <= maxHeaderBytes else {
            return .rejected(headersTooLarge())
        }

        let headerData = Data(normalized[normalized.startIndex..<headerRange.lowerBound])
        let headerString = String(decoding: headerData, as: UTF8.self)
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .rejected(badRequest("Empty HTTP request line."))
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .rejected(badRequest("Malformed HTTP request line."))
        }

        let method = String(parts[0]).uppercased()
        let path = String(parts[1])
        var hostHeader: String?
        var originHeader: String?
        var contentLength = 0

        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "host":
                hostHeader = value
            case "origin":
                originHeader = value
            case "content-length":
                guard let parsedLen = Int(value), parsedLen >= 0 else {
                    return .rejected(badRequest("Invalid Content-Length header."))
                }
                guard parsedLen <= maxBodyBytes else {
                    return .rejected(payloadTooLarge("Content-Length exceeds 1 MiB limit."))
                }
                contentLength = parsedLen
            default:
                break
            }
        }

        let bodyStart = normalized.distance(from: normalized.startIndex, to: headerRange.upperBound)
        let (expectedTotal, overflow) = bodyStart.addingReportingOverflow(contentLength)
        guard !overflow else {
            return .rejected(badRequest("Content-Length overflow."))
        }
        guard normalized.count >= expectedTotal else {
            return .incomplete
        }

        let startIdx = normalized.index(normalized.startIndex, offsetBy: bodyStart)
        let endIdx = normalized.index(normalized.startIndex, offsetBy: expectedTotal)
        let bodyData = Data(normalized[startIdx..<endIdx])
        return .parsed(
            ParsedLoopbackHTTPRequest(
                method: method,
                path: path,
                hostHeader: hostHeader,
                originHeader: originHeader,
                body: bodyData
            )
        )
    }

    static func badRequest(_ message: String) -> LoopbackHTTPResponse {
        LoopbackHTTPResponse(
            statusCode: 400,
            reasonPhrase: "Bad Request",
            body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32700,\"message\":\"\(message)\"}}".utf8)
        )
    }

    static func payloadTooLarge(_ message: String) -> LoopbackHTTPResponse {
        LoopbackHTTPResponse(
            statusCode: 413,
            reasonPhrase: "Payload Too Large",
            body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"\(message)\"}}".utf8)
        )
    }

    private static func headersTooLarge() -> LoopbackHTTPResponse {
        LoopbackHTTPResponse(
            statusCode: 431,
            reasonPhrase: "Request Header Fields Too Large",
            body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"HTTP headers exceed 16 KiB limit.\"}}".utf8)
        )
    }
}
