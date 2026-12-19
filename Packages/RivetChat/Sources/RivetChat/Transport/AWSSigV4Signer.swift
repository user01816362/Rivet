import CryptoKit
import Foundation

/// AWS Signature Version 4 credentials persisted per profile in `HostPinnedCredentialStore`.
public struct AWSSigV4Credentials: Codable, Hashable, Sendable {
    public let accessKeyID: String
    public let secretAccessKey: String
    public let sessionToken: String?

    public init(
        accessKeyID: String,
        secretAccessKey: String,
        sessionToken: String? = nil
    ) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = sessionToken
    }
}

/// Pure-Swift CryptoKit AWS Signature Version 4 (`AWS4-HMAC-SHA256`) signer supporting
/// AWS Bedrock double-URI-encoding, canonical query sorting, and optional `X-Amz-Security-Token`.
public enum AWSSigV4Signer {
    private static let uppercaseHexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)
    private static let lowercaseHexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    /// Strict RFC 3986 URI encoding required by AWS SigV4.
    /// Keeps unreserved bytes (`A-Z`, `a-z`, `0-9`, `-`, `_`, `.`, `~`) unencoded
    /// (and `/` when `encodeSlash == false`); encodes all other UTF-8 bytes as uppercase `%XX`.
    public static func awsURIEncode(_ value: String, encodeSlash: Bool = true) -> String {
        var encodedBytes: [UInt8] = []
        encodedBytes.reserveCapacity(value.utf8.count)

        for byte in value.utf8 {
            let isUnreserved =
                (byte >= 0x41 && byte <= 0x5A) // A-Z
                || (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D // -
                || byte == 0x5F // _
                || byte == 0x2E // .
                || byte == 0x7E // ~
                || (!encodeSlash && byte == 0x2F) // /

            if isUnreserved {
                encodedBytes.append(byte)
            } else {
                encodedBytes.append(0x25) // %
                encodedBytes.append(uppercaseHexDigits[Int(byte >> 4)])
                encodedBytes.append(uppercaseHexDigits[Int(byte & 0x0F)])
            }
        }

        return String(decoding: encodedBytes, as: UTF8.self)
    }

    /// Computes AWS SigV4 `CanonicalURI` from a wire-percent-encoded path.
    /// When `doubleEncode == true` (required for AWS Bedrock and non-S3 services), each path segment
    /// is URI-encoded again (e.g. `%3A` on the wire becomes `%253A` in CanonicalURI).
    public static func canonicalURI(
        fromWirePercentEncodedPath wirePath: String,
        doubleEncode: Bool = true
    ) -> String {
        guard !wirePath.isEmpty else { return "/" }
        let normalized = wirePath.hasPrefix("/") ? wirePath : "/" + wirePath
        guard doubleEncode else {
            return normalized
        }
        let segments = normalized.split(separator: "/", omittingEmptySubsequences: false)
        return segments
            .map { awsURIEncode(String($0), encodeSlash: true) }
            .joined(separator: "/")
    }

    /// Computes the AWS SigV4 `CanonicalQueryString` from `url`:
    /// URI-encodes each name and value with `awsURIEncode(..., encodeSlash: true)`,
    /// sorts lexicographically by `(encodedName, encodedValue)`, and joins with `&`.
    public static func canonicalQueryString(from url: URL) -> String {
        guard let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              !queryItems.isEmpty else {
            return ""
        }

        let encodedPairs: [(String, String)] = queryItems.map { item in
            (
                awsURIEncode(item.name, encodeSlash: true),
                awsURIEncode(item.value ?? "", encodeSlash: true)
            )
        }

        let sorted = encodedPairs.sorted { lhs, rhs in
            if lhs.0 != rhs.0 {
                return lhs.0.utf8.lexicographicallyPrecedes(rhs.0.utf8)
            }
            return lhs.1.utf8.lexicographicallyPrecedes(rhs.1.utf8)
        }

        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    /// Returns the lowercase hexadecimal SHA-256 digest of `data`.
    public static func sha256Hex(_ data: Data) -> String {
        hexEncodeLowercase(SHA256.hash(data: data))
    }

    /// Signs `request` in-place using `AWS4-HMAC-SHA256` and returns the computed headers.
    @discardableResult
    public static func sign(
        request: inout URLRequest,
        wirePercentEncodedPath: String? = nil,
        body: Data,
        region: String,
        service: String = "bedrock",
        credentials: AWSSigV4Credentials,
        date: Date = Date(),
        doubleEncodeURI: Bool = true
    ) throws -> [String: String] {
        let accessKeyID = credentials.accessKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretAccessKey = credentials.secretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessKeyID.isEmpty, !secretAccessKey.isEmpty else {
            throw RivetChatError.missingAPIKey(
                provider: .awsBedrock,
                host: request.url?.host?.lowercased() ?? "bedrock-runtime"
            )
        }

        let normalizedRegion = region.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedService = service.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedRegion.isEmpty else {
            throw RivetChatError.missingRegion(provider: .awsBedrock)
        }
        guard !normalizedService.isEmpty else {
            throw RivetChatError.requestEncodingFailed(reason: "AWS SigV4 service name cannot be empty.")
        }

        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw RivetChatError.missingEndpoint(provider: .awsBedrock)
        }

        let hostHeader = formattedHostHeader(
            rawHost: rawHost,
            scheme: components.scheme?.lowercased(),
            port: components.port
        )
        let (amzDate, dateStamp) = formatAWSDates(date)
        let payloadHash = sha256Hex(body)
        let trimmedSessionToken = credentials.sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines)

        request.setValue(hostHeader, forHTTPHeaderField: "Host")
        request.setValue(amzDate, forHTTPHeaderField: "X-Amz-Date")
        request.setValue(payloadHash, forHTTPHeaderField: "X-Amz-Content-Sha256")
        if let token = trimmedSessionToken, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Amz-Security-Token")
        } else {
            request.setValue(nil, forHTTPHeaderField: "X-Amz-Security-Token")
        }

        var headersToSign: [(String, String)] = [
            ("host", normalizeHeaderValue(hostHeader)),
            ("x-amz-content-sha256", payloadHash),
            ("x-amz-date", amzDate)
        ]
        if let token = trimmedSessionToken, !token.isEmpty {
            headersToSign.append(("x-amz-security-token", normalizeHeaderValue(token)))
        }
        headersToSign.sort { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }

        let canonicalHeaders = headersToSign.map { "\($0.0):\($0.1)\n" }.joined()
        let signedHeaders = headersToSign.map(\.0).joined(separator: ";")

        let method = (request.httpMethod ?? "GET")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let effectiveWirePath = wirePercentEncodedPath ?? components.percentEncodedPath
        let resolvedCanonicalURI = canonicalURI(
            fromWirePercentEncodedPath: effectiveWirePath,
            doubleEncode: doubleEncodeURI
        )
        let resolvedCanonicalQuery = canonicalQueryString(from: url)

        let canonicalRequest = [
            method,
            resolvedCanonicalURI,
            resolvedCanonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash
        ].joined(separator: "\n")

        let credentialScope = "\(dateStamp)/\(normalizedRegion)/\(normalizedService)/aws4_request"
        let canonicalRequestHash = sha256Hex(Data(canonicalRequest.utf8))
        let stringToSign = [
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            canonicalRequestHash
        ].joined(separator: "\n")

        let kDate = hmacSHA256(key: Data(("AWS4" + secretAccessKey).utf8), message: Data(dateStamp.utf8))
        let kRegion = hmacSHA256(key: kDate, message: Data(normalizedRegion.utf8))
        let kService = hmacSHA256(key: kRegion, message: Data(normalizedService.utf8))
        let kSigning = hmacSHA256(key: kService, message: Data("aws4_request".utf8))
        let signatureBytes = hmacSHA256(key: kSigning, message: Data(stringToSign.utf8))
        let signature = hexEncodeLowercase(signatureBytes)

        let authorization = "AWS4-HMAC-SHA256 Credential=\(accessKeyID)/\(credentialScope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        var applied: [String: String] = [
            "Host": hostHeader,
            "X-Amz-Date": amzDate,
            "X-Amz-Content-Sha256": payloadHash,
            "Authorization": authorization
        ]
        if let token = trimmedSessionToken, !token.isEmpty {
            applied["X-Amz-Security-Token"] = token
        }
        return applied
    }

    // MARK: - Private Helpers

    private static func formattedHostHeader(rawHost: String, scheme: String?, port: Int?) -> String {
        let lowerHost = rawHost.lowercased()
        let bracketedHost = (lowerHost.contains(":") && !lowerHost.hasPrefix("["))
            ? "[\(lowerHost)]"
            : lowerHost
        guard let port else { return bracketedHost }
        if (scheme == "https" && port == 443) || (scheme == "http" && port == 80) {
            return bracketedHost
        }
        return "\(bracketedHost):\(port)"
    }

    private static func formatAWSDates(_ date: Date) -> (amzDate: String, dateStamp: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let dateStamp = "\(pad4(c.year ?? 1970))\(pad2(c.month ?? 1))\(pad2(c.day ?? 1))"
        let amzDate = "\(dateStamp)T\(pad2(c.hour ?? 0))\(pad2(c.minute ?? 0))\(pad2(c.second ?? 0))Z"
        return (amzDate: amzDate, dateStamp: dateStamp)
    }

    private static func pad2(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func pad4(_ value: Int) -> String {
        if value < 10 { return "000\(value)" }
        if value < 100 { return "00\(value)" }
        if value < 1000 { return "0\(value)" }
        return "\(value)"
    }

    private static func normalizeHeaderValue(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        result.reserveCapacity(trimmed.count)
        var previousWasSpace = false
        for character in trimmed {
            if character == " " || character == "\t" {
                if !previousWasSpace {
                    result.append(" ")
                    previousWasSpace = true
                }
            } else {
                result.append(character)
                previousWasSpace = false
            }
        }
        return result
    }

    private static func hmacSHA256(key: Data, message: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: symmetricKey))
    }

    private static func hexEncodeLowercase<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var output: [UInt8] = []
        output.reserveCapacity(64)
        for byte in bytes {
            output.append(lowercaseHexDigits[Int(byte >> 4)])
            output.append(lowercaseHexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}
