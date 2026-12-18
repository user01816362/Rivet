import Foundation
import Network
import RivetAgent
import RivetCore

/// Pure `Network.framework` HTTP/1.1 loopback-only server (`127.0.0.1`) exposing `POST /mcp`
/// directly through `MCPPolicyBridge` with max 16 concurrent connections and a 1 MiB body cap.
actor LoopbackMCPServer {
    static let defaultPreferredPort: UInt16 = 49_270
    static let maxConcurrentConnections: Int = MCPPolicyBridge.maxConcurrentConnections

    enum ServerError: Error, LocalizedError, Sendable {
        case invalidPort
        case failedToBind(String)
        case listenerCancelled

        var errorDescription: String? {
            switch self {
            case .invalidPort:
                return "Unable to construct a valid loopback TCP port."
            case .failedToBind(let reason):
                return "Loopback MCP listener failed to bind on 127.0.0.1: \(reason)."
            case .listenerCancelled:
                return "Loopback MCP listener was cancelled before becoming ready."
            }
        }
    }

    private let bridge: MCPPolicyBridge
    private let contextProvider: @Sendable () async -> ToolExecutionContext?
    private let onConnectionCountChanged: (@Sendable (Int) -> Void)?
    private var driver: LoopbackListenerDriver?
    private(set) var listenPort: UInt16?

    init(
        bridge: MCPPolicyBridge,
        contextProvider: @escaping @Sendable () async -> ToolExecutionContext?,
        onConnectionCountChanged: (@Sendable (Int) -> Void)? = nil
    ) {
        self.bridge = bridge
        self.contextProvider = contextProvider
        self.onConnectionCountChanged = onConnectionCountChanged
    }

    /// Binds strictly on `127.0.0.1` (`preferredPort`, falling back to an ephemeral port if busy).
    func start(preferredPort: UInt16 = LoopbackMCPServer.defaultPreferredPort) async throws -> UInt16 {
        if let port = listenPort, driver != nil {
            return port
        }

        let bridgeRef = bridge
        let contextClosure = contextProvider
        let countCallback = onConnectionCountChanged

        let requestHandler: @Sendable (String, ParsedLoopbackHTTPRequest) async -> LoopbackHTTPResponse = {
            connectionID, request in
            await Self.routeRequest(
                connectionID: connectionID,
                request: request,
                bridge: bridgeRef,
                contextProvider: contextClosure
            )
        }
        let closeHandler: @Sendable (String) async -> Void = { connectionID in
            await bridgeRef.closeConnection(id: connectionID)
            let remaining = await bridgeRef.activeConnectionCount()
            countCallback?(remaining)
        }
        let openHandler: @Sendable (String) async -> Bool = { connectionID in
            let opened = await bridgeRef.openConnection(id: connectionID)
            let count = await bridgeRef.activeConnectionCount()
            countCallback?(count)
            return opened
        }

        do {
            let newDriver = LoopbackListenerDriver(
                onOpenConnection: openHandler,
                onRequest: requestHandler,
                onCloseConnection: closeHandler
            )
            let boundPort = try await newDriver.start(port: preferredPort)
            self.driver = newDriver
            self.listenPort = boundPort
            return boundPort
        } catch {
            guard preferredPort != 0 else {
                throw error
            }
            let fallbackDriver = LoopbackListenerDriver(
                onOpenConnection: openHandler,
                onRequest: requestHandler,
                onCloseConnection: closeHandler
            )
            let boundPort = try await fallbackDriver.start(port: 0)
            self.driver = fallbackDriver
            self.listenPort = boundPort
            return boundPort
        }
    }

    /// Stops listening and cancels all active loopback client connections cleanly.
    func stop() async {
        let activeDriver = driver
        driver = nil
        listenPort = nil
        activeDriver?.stop()
        onConnectionCountChanged?(0)
    }

    // MARK: - HTTP -> MCP Routing

    private static func routeRequest(
        connectionID: String,
        request: ParsedLoopbackHTTPRequest,
        bridge: MCPPolicyBridge,
        contextProvider: @Sendable () async -> ToolExecutionContext?
    ) async -> LoopbackHTTPResponse {
        if request.method != "POST" {
            return LoopbackHTTPResponse(
                statusCode: 405,
                reasonPhrase: "Method Not Allowed",
                extraHeaders: ["Allow": "POST"],
                body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"Only POST /mcp is supported.\"}}".utf8)
            )
        }

        let normalizedPath = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        if normalizedPath != "/mcp" {
            return LoopbackHTTPResponse(
                statusCode: 404,
                reasonPhrase: "Not Found",
                body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32600,\"message\":\"Endpoint not found; use POST /mcp.\"}}".utf8)
            )
        }

        guard let context = await contextProvider() else {
            return LoopbackHTTPResponse(
                statusCode: 503,
                reasonPhrase: "Service Unavailable",
                body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32603,\"message\":\"No active Rivet workspace is bound.\"}}".utf8)
            )
        }

        let metadata = MCPRequestMetadata(
            connectionID: connectionID,
            hostHeader: request.hostHeader,
            originHeader: request.originHeader
        )
        let responseBytes = await bridge.handleRawJSON(request.body, metadata: metadata, context: context)
        let rpcErrorCode = Self.extractJSONRPCErrorCode(from: responseBytes)

        if rpcErrorCode == -32001 {
            return LoopbackHTTPResponse(statusCode: 403, reasonPhrase: "Forbidden", body: responseBytes)
        }
        if rpcErrorCode == -32003 {
            return LoopbackHTTPResponse(statusCode: 429, reasonPhrase: "Too Many Requests", body: responseBytes)
        }
        return LoopbackHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: responseBytes)
    }

    private static func extractJSONRPCErrorCode(from data: Data) -> Int? {
        struct ErrorProbe: Decodable {
            struct Inner: Decodable { let code: Int }
            let error: Inner?
        }
        return (try? JSONDecoder().decode(ErrorProbe.self, from: data))?.error?.code
    }
}

// MARK: - Serial DispatchQueue Driver (Isolates Non-Sendable NWListener / NWConnection)

private final class UncheckedConnectionBox: @unchecked Sendable {
    let connection: NWConnection

    init(_ connection: NWConnection) {
        self.connection = connection
    }
}

private final class LoopbackListenerDriver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.rivet.mcp.loopback", qos: .userInitiated)
    private let onOpenConnection: @Sendable (String) async -> Bool
    private let onRequest: @Sendable (String, ParsedLoopbackHTTPRequest) async -> LoopbackHTTPResponse
    private let onCloseConnection: @Sendable (String) async -> Void

    private var listener: NWListener?
    private var connections: [String: NWConnection] = [:]
    private var buffers: [String: Data] = [:]
    private var handledConnections: Set<String> = []
    private var startContinuation: CheckedContinuation<UInt16, Error>?

    init(
        onOpenConnection: @escaping @Sendable (String) async -> Bool,
        onRequest: @escaping @Sendable (String, ParsedLoopbackHTTPRequest) async -> LoopbackHTTPResponse,
        onCloseConnection: @escaping @Sendable (String) async -> Void
    ) {
        self.onOpenConnection = onOpenConnection
        self.onRequest = onRequest
        self.onCloseConnection = onCloseConnection
    }

    func start(port: UInt16) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LoopbackMCPServer.ServerError.listenerCancelled)
                    return
                }
                self.startContinuation = continuation

                let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
                let params = NWParameters.tcp
                params.acceptLocalOnly = true
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = NWEndpoint.hostPort(
                    host: .ipv4(.loopback),
                    port: nwPort
                )

                do {
                    let newListener = try NWListener(using: params)
                    self.listener = newListener

                    newListener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            if let bound = self.listener?.port?.rawValue {
                                self.finishStart(.success(bound))
                            } else {
                                self.finishStart(.failure(LoopbackMCPServer.ServerError.invalidPort))
                            }
                        case .failed(let err):
                            self.finishStart(.failure(LoopbackMCPServer.ServerError.failedToBind(err.localizedDescription)))
                            self.listener?.cancel()
                        case .cancelled:
                            self.finishStart(.failure(LoopbackMCPServer.ServerError.listenerCancelled))
                        default:
                            break
                        }
                    }

                    newListener.newConnectionHandler = { [weak self] connection in
                        self?.acceptConnection(connection)
                    }
                    newListener.start(queue: self.queue)
                } catch {
                    self.finishStart(.failure(LoopbackMCPServer.ServerError.failedToBind(error.localizedDescription)))
                }
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.finishStart(.failure(LoopbackMCPServer.ServerError.listenerCancelled))
            self.listener?.cancel()
            self.listener = nil
            let activeIDs = Array(self.connections.keys)
            for (_, conn) in self.connections {
                conn.cancel()
            }
            self.connections.removeAll()
            self.buffers.removeAll()
            self.handledConnections.removeAll()
            let closeCallback = self.onCloseConnection
            Task {
                for id in activeIDs {
                    await closeCallback(id)
                }
            }
        }
    }

    private func finishStart(_ result: Result<UInt16, Error>) {
        guard let continuation = startContinuation else { return }
        startContinuation = nil
        continuation.resume(with: result)
    }

    private func acceptConnection(_ connection: NWConnection) {
        let connID = "mcp-\(UUID().uuidString.lowercased().prefix(12))"
        guard connections.count < LoopbackMCPServer.maxConcurrentConnections else {
            let busy = LoopbackHTTPResponse(
                statusCode: 403,
                reasonPhrase: "Forbidden",
                body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32003,\"message\":\"Maximum 16 concurrent loopback connections reached.\"}}".utf8)
            )
            let box = UncheckedConnectionBox(connection)
            connection.start(queue: queue)
            connection.send(content: busy.serialize(), completion: .contentProcessed { _ in
                box.connection.cancel()
            })
            return
        }

        connections[connID] = connection
        buffers[connID] = Data()

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.cleanupConnection(id: connID)
            default:
                break
            }
        }
        connection.start(queue: queue)

        let openCallback = onOpenConnection
        Task { [weak self] in
            let allowed = await openCallback(connID)
            guard let self else { return }
            self.queue.async {
                if allowed {
                    self.receiveNextChunk(connID: connID)
                } else {
                    let denied = LoopbackHTTPResponse(
                        statusCode: 403,
                        reasonPhrase: "Forbidden",
                        body: Data("{\"jsonrpc\":\"2.0\",\"error\":{\"code\":-32003,\"message\":\"Connection cap exceeded.\"}}".utf8)
                    )
                    self.sendAndClose(connID: connID, response: denied)
                }
            }
        }
    }

    private func receiveNextChunk(connID: String) {
        guard let connection = connections[connID], !handledConnections.contains(connID) else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.cleanupConnection(id: connID)
                return
            }
            if let data, !data.isEmpty {
                var current = self.buffers[connID] ?? Data()
                let maxAllowed = LoopbackMCPHTTPCodec.maxHeaderBytes + LoopbackMCPHTTPCodec.maxBodyBytes
                if current.count + data.count > maxAllowed {
                    self.sendAndClose(
                        connID: connID,
                        response: LoopbackMCPHTTPCodec.payloadTooLarge("Request body exceeds 1 MiB limit.")
                    )
                    return
                }
                current.append(data)
                self.buffers[connID] = current
            }

            let snapshot = self.buffers[connID] ?? Data()
            switch LoopbackMCPHTTPCodec.parseRequest(from: snapshot) {
            case .incomplete:
                if isComplete {
                    self.sendAndClose(connID: connID, response: LoopbackMCPHTTPCodec.badRequest("Incomplete HTTP request."))
                } else {
                    self.receiveNextChunk(connID: connID)
                }

            case .rejected(let response):
                self.sendAndClose(connID: connID, response: response)

            case .parsed(let parsed):
                self.handledConnections.insert(connID)
                let handler = self.onRequest
                Task { [weak self] in
                    let response = await handler(connID, parsed)
                    self?.queue.async {
                        self?.sendAndClose(connID: connID, response: response)
                    }
                }
            }
        }
    }

    private func sendAndClose(connID: String, response: LoopbackHTTPResponse) {
        handledConnections.insert(connID)
        guard let connection = connections[connID] else {
            cleanupConnection(id: connID)
            return
        }
        let wire = response.serialize()
        connection.send(content: wire, completion: .contentProcessed { [weak self] _ in
            self?.cleanupConnection(id: connID)
        })
    }

    private func cleanupConnection(id connID: String) {
        let removed = connections.removeValue(forKey: connID)
        buffers.removeValue(forKey: connID)
        handledConnections.remove(connID)
        removed?.cancel()
        if removed != nil {
            let closeCallback = onCloseConnection
            Task { await closeCallback(connID) }
        }
    }
}
