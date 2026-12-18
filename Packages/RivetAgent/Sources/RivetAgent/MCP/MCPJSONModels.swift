import Foundation
import RivetCore

/// Strictly `Sendable`, `Codable`, `Hashable` JSON value representation for MCP JSON-RPC 2.0 payloads.
public enum MCPJSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int64.self) {
            self = .int(intValue)
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .double(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([MCPJSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? container.decode([String: MCPJSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value in MCP payload."
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var objectValue: [String: MCPJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [MCPJSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    /// Converts scalar JSON values into string arguments for `DeterministicToolExecutor`.
    public var scalarStringRepresentation: String? {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return d.isFinite ? String(d) : nil
        case .bool(let b): return b ? "true" : "false"
        case .null, .array, .object: return nil
        }
    }
}

/// JSON-RPC 2.0 request envelope for MCP 2026-07-28.
public struct MCPJSONRPCRequest: Codable, Hashable, Sendable {
    public let jsonrpc: String
    public let id: MCPJSONValue?
    public let method: String
    public let params: [String: MCPJSONValue]?

    public init(
        jsonrpc: String = "2.0",
        id: MCPJSONValue? = nil,
        method: String,
        params: [String: MCPJSONValue]? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }
}

/// JSON-RPC 2.0 structured error payload.
public struct MCPJSONRPCError: Codable, Hashable, Sendable {
    public let code: Int
    public let message: String
    public let data: MCPJSONValue?

    public init(code: Int, message: String, data: MCPJSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// JSON-RPC 2.0 response envelope returned by `MCPPolicyBridge`.
public struct MCPJSONRPCResponse: Codable, Hashable, Sendable {
    public let jsonrpc: String
    public let id: MCPJSONValue?
    public let result: MCPJSONValue?
    public let error: MCPJSONRPCError?

    public init(
        jsonrpc: String = "2.0",
        id: MCPJSONValue?,
        result: MCPJSONValue? = nil,
        error: MCPJSONRPCError? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.result = result
        self.error = error
    }

    public static func success(id: MCPJSONValue?, result: MCPJSONValue) -> MCPJSONRPCResponse {
        MCPJSONRPCResponse(jsonrpc: "2.0", id: id, result: result, error: nil)
    }

    public static func failure(id: MCPJSONValue?, code: Int, message: String, data: MCPJSONValue? = nil) -> MCPJSONRPCResponse {
        MCPJSONRPCResponse(jsonrpc: "2.0", id: id, result: nil, error: MCPJSONRPCError(code: code, message: message, data: data))
    }
}

/// Transport metadata validated before any MCP JSON-RPC method executes.
public struct MCPRequestMetadata: Codable, Hashable, Sendable {
    public let connectionID: String
    public let hostHeader: String?
    public let originHeader: String?

    public init(
        connectionID: String,
        hostHeader: String?,
        originHeader: String? = nil
    ) {
        self.connectionID = connectionID
        self.hostHeader = hostHeader
        self.originHeader = originHeader
    }
}

/// Bijective dotted-tool-name codec (`.` <-> `__`) for OpenAI and Anthropic tool-name compatibility.
/// Canonical Rivet tool names contain only single dots `.` and single underscores `_` (never `__`),
/// while encoded wire names contain no dots `.`, making `encode` and `decode` exact inverses.
public enum MCPToolNameCodec {
    public static func isBijectiveCanonicalName(_ canonicalName: String) -> Bool {
        !canonicalName.isEmpty && !canonicalName.contains("__")
    }

    public static func encode(_ canonicalName: String) -> String {
        canonicalName.replacingOccurrences(of: ".", with: "__")
    }

    public static func decode(_ wireName: String) -> String {
        wireName.replacingOccurrences(of: "__", with: ".")
    }
}

/// Strict loopback `Host` and `Origin` header validator allowing ONLY `localhost`, `127.0.0.1`, and `[::1]`.
public enum MCPLoopbackValidator {
    /// Validates both `Host` (required) and `Origin` (optional) headers strictly for loopback binding.
    public static func validate(metadata: MCPRequestMetadata) -> RivetStructuredError? {
        guard let rawHost = metadata.hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return RivetStructuredError(
                code: "mcp.security.missing-host",
                stage: "mcp-transport",
                message: "Rejected MCP request with missing Host header.",
                nextAction: "Send requests strictly to localhost, 127.0.0.1, or [::1]."
            )
        }

        guard isLoopbackAuthority(rawHost) else {
            return RivetStructuredError(
                code: "mcp.security.non-loopback-host",
                stage: "mcp-transport",
                message: "Rejected MCP request with non-loopback Host header '\(rawHost)'.",
                nextAction: "Bind and address the MCP bridge strictly on localhost, 127.0.0.1, or [::1]."
            )
        }

        if let rawOrigin = metadata.originHeader {
            let trimmedOrigin = rawOrigin.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedOrigin.isEmpty, isLoopbackOrigin(trimmedOrigin) else {
                return RivetStructuredError(
                    code: "mcp.security.non-loopback-origin",
                    stage: "mcp-transport",
                    message: "Rejected MCP request with non-loopback Origin header '\(rawOrigin)'.",
                    nextAction: "Only loopback http/https origins (localhost, 127.0.0.1, [::1]) are permitted."
                )
            }
        }

        return nil
    }

    /// Returns `true` iff `authority` is `localhost`, `127.0.0.1`, or `[::1]` with an optional valid TCP port.
    public static func isLoopbackAuthority(_ authority: String) -> Bool {
        let trimmed = authority.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("@"),
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("?"),
              !trimmed.contains("#"),
              !trimmed.contains(where: { $0.isWhitespace }) else {
            return false
        }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("[::1]") {
            let remainder = lower.dropFirst("[::1]".count)
            if remainder.isEmpty { return true }
            guard remainder.hasPrefix(":") else { return false }
            return isValidPort(String(remainder.dropFirst()))
        }

        let parts = lower.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else {
            return false
        }
        let host = String(parts[0])
        guard host == "localhost" || host == "127.0.0.1" else {
            return false
        }
        if parts.count == 2 {
            return isValidPort(String(parts[1]))
        }
        return true
    }

    /// Returns `true` iff `origin` is `http://<loopback>` or `https://<loopback>`.
    public static func isLoopbackOrigin(_ origin: String) -> Bool {
        let trimmed = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let authorityWithRest: String
        if lower.hasPrefix("http://") {
            authorityWithRest = String(trimmed.dropFirst("http://".count))
        } else if lower.hasPrefix("https://") {
            authorityWithRest = String(trimmed.dropFirst("https://".count))
        } else {
            return false
        }

        var authority = authorityWithRest
        if authority.hasSuffix("/") {
            authority.removeLast()
        }
        return isLoopbackAuthority(authority)
    }

    private static func isValidPort(_ rawPort: String) -> Bool {
        guard !rawPort.isEmpty, rawPort.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(rawPort), port >= 1 && port <= 65_535 else {
            return false
        }
        return true
    }
}
