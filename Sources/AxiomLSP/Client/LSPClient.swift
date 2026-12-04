import Foundation

public enum LSPClientError: Error, Sendable, Equatable {
    case notInitialized
    case serverError(JSONRPCError)
    case processTerminated(Int32)
    case invalidResponse
}

public actor LSPClient {
    private enum IncomingEvent: Sendable {
        case message(Result<JSONRPCMessage, Error>)
        case exit(Int32)
    }

    private struct LocationLink: Decodable {
        let targetUri: String
        let targetSelectionRange: LSPRange
    }

    public let spec: LSPServerSpec
    public private(set) var capabilities: LSPServerCapabilities?

    private var transport: LSPProcessTransport?
    private var eventTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<IncomingEvent>.Continuation?
    private var nextRequestID = 1
    private var pendingRequests: [JSONRPCID: CheckedContinuation<JSONValue, Error>] = [:]
    private var isInitialized = false
    private var diagnosticsHandler: (@Sendable (PublishDiagnosticsParams) -> Void)?
    private var terminationHandler: (@Sendable (Int32) -> Void)?

    public init(spec: LSPServerSpec) {
        self.spec = spec
    }

    public func setDiagnosticsHandler(_ handler: (@Sendable (PublishDiagnosticsParams) -> Void)?) {
        diagnosticsHandler = handler
    }

    public func setTerminationHandler(_ handler: (@Sendable (Int32) -> Void)?) {
        terminationHandler = handler
    }

    public func start(rootURL: URL) async throws {
        guard transport == nil else { return }

        let (stream, continuation) = AsyncStream<IncomingEvent>.makeStream()
        eventContinuation = continuation

        let processTransport = LSPProcessTransport(
            executableURL: spec.executableURL,
            arguments: spec.arguments,
            currentDirectoryURL: rootURL,
            onMessage: { result in
                continuation.yield(.message(result))
            },
            onExit: { status in
                continuation.yield(.exit(status))
                continuation.finish()
            }
        )

        do {
            try processTransport.start()
        } catch {
            continuation.finish()
            eventContinuation = nil
            throw error
        }

        transport = processTransport
        eventTask = Task { [weak self] in
            for await event in stream {
                guard let self else { break }
                await self.handleEvent(event)
            }
        }

        let initializeParams: JSONValue = .object([
            "processId": .int(Int64(ProcessInfo.processInfo.processIdentifier)),
            "rootUri": .string(LSPURI.fromFileURL(rootURL)),
            "capabilities": .object([
                "textDocument": .object([
                    "synchronization": .object([
                        "didSave": .bool(true),
                    ]),
                    "publishDiagnostics": .object([
                        "relatedInformation": .bool(false),
                    ]),
                    "completion": .object([
                        "completionItem": .object([
                            "snippetSupport": .bool(false),
                        ]),
                    ]),
                    "hover": .object([
                        "contentFormat": .array([.string("markdown"), .string("plaintext")]),
                    ]),
                    "definition": .object([
                        "linkSupport": .bool(true),
                    ]),
                ]),
            ]),
        ])

        do {
            let result = try await sendRequest(
                method: "initialize",
                params: initializeParams,
                requireInitialized: false
            )
            guard let capabilitiesValue = result["capabilities"] else {
                throw LSPClientError.invalidResponse
            }
            let decodedCapabilities = try decodeValue(LSPServerCapabilities.self, from: capabilitiesValue)
            capabilities = decodedCapabilities
            isInitialized = true
            try await sendNotification(
                method: "initialized",
                params: .object([:]),
                requireInitialized: true
            )
        } catch {
            await stop()
            throw error
        }
    }

    public func stop() async {
        let activeTransport = transport
        let wasInitialized = isInitialized
        isInitialized = false

        if wasInitialized, activeTransport != nil {
            _ = try? await sendShutdownWithTimeout(milliseconds: 500)
            try? await activeTransport?.send(.notification(method: "exit"))
        }

        activeTransport?.terminate()
        transport = nil
        capabilities = nil
        eventContinuation?.finish()
        eventContinuation = nil
        eventTask?.cancel()
        eventTask = nil

        failAllPendingRequests(with: LSPClientError.processTerminated(0))
    }

    public func didOpen(uri: String, languageID: String, version: Int, text: String) async throws {
        try await sendNotification(
            method: "textDocument/didOpen",
            params: .object([
                "textDocument": .object([
                    "uri": .string(uri),
                    "languageId": .string(languageID),
                    "version": .int(Int64(version)),
                    "text": .string(text),
                ]),
            ]),
            requireInitialized: true
        )
    }

    public func didChange(uri: String, version: Int, text: String) async throws {
        try await sendNotification(
            method: "textDocument/didChange",
            params: .object([
                "textDocument": .object([
                    "uri": .string(uri),
                    "version": .int(Int64(version)),
                ]),
                "contentChanges": .array([
                    .object(["text": .string(text)]),
                ]),
            ]),
            requireInitialized: true
        )
    }

    public func didSave(uri: String, text: String?) async throws {
        var params: [String: JSONValue] = [
            "textDocument": .object(["uri": .string(uri)]),
        ]
        if let text {
            params["text"] = .string(text)
        }
        try await sendNotification(
            method: "textDocument/didSave",
            params: .object(params),
            requireInitialized: true
        )
    }

    public func didClose(uri: String) async throws {
        try await sendNotification(
            method: "textDocument/didClose",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
            ]),
            requireInitialized: true
        )
    }

    public func completion(uri: String, position: LSPPosition) async throws -> [LSPCompletionItem] {
        let result = try await sendRequest(
            method: "textDocument/completion",
            params: textDocumentPositionParams(uri: uri, position: position),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        if let items = try? decodeValue([LSPCompletionItem].self, from: result) {
            return items
        }
        if let list = try? decodeValue(LSPCompletionList.self, from: result) {
            return list.items
        }
        throw LSPClientError.invalidResponse
    }

    public func hover(uri: String, position: LSPPosition) async throws -> LSPHover? {
        let result = try await sendRequest(
            method: "textDocument/hover",
            params: textDocumentPositionParams(uri: uri, position: position),
            requireInitialized: true
        )
        if result.isNull {
            return nil
        }
        do {
            return try decodeValue(LSPHover.self, from: result)
        } catch {
            throw LSPClientError.invalidResponse
        }
    }

    public func definition(uri: String, position: LSPPosition) async throws -> [LSPLocation] {
        let result = try await sendRequest(
            method: "textDocument/definition",
            params: textDocumentPositionParams(uri: uri, position: position),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        if let location = try? decodeValue(LSPLocation.self, from: result) {
            return [location]
        }
        if let locations = try? decodeValue([LSPLocation].self, from: result) {
            return locations
        }
        if let links = try? decodeValue([LocationLink].self, from: result) {
            return links.map { LSPLocation(uri: $0.targetUri, range: $0.targetSelectionRange) }
        }
        throw LSPClientError.invalidResponse
    }

    private func sendShutdownWithTimeout(milliseconds: UInt64) async throws -> JSONValue {
        try await withThrowingTaskGroup(of: JSONValue.self) { group in
            group.addTask {
                try await self.sendRequest(
                    method: "shutdown",
                    params: nil,
                    requireInitialized: false
                )
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(milliseconds))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            return first
        }
    }

    private func sendRequest(
        method: String,
        params: JSONValue?,
        requireInitialized: Bool
    ) async throws -> JSONValue {
        guard let activeTransport = transport else {
            throw LSPClientError.notInitialized
        }
        if requireInitialized && !isInitialized {
            throw LSPClientError.notInitialized
        }

        let requestID = JSONRPCID.int(nextRequestID)
        nextRequestID += 1
        let message = JSONRPCMessage.request(id: requestID, method: method, params: params)

        return try await withCheckedThrowingContinuation { continuation in
            pendingRequests[requestID] = continuation
            Task {
                do {
                    try await activeTransport.send(message)
                } catch {
                    self.failPendingRequest(id: requestID, error: error)
                }
            }
        }
    }

    private func sendNotification(
        method: String,
        params: JSONValue?,
        requireInitialized: Bool
    ) async throws {
        guard let activeTransport = transport else {
            throw LSPClientError.notInitialized
        }
        if requireInitialized && !isInitialized {
            throw LSPClientError.notInitialized
        }
        let message = JSONRPCMessage.notification(method: method, params: params)
        try await activeTransport.send(message)
    }

    private func handleEvent(_ event: IncomingEvent) {
        switch event {
        case .message(.success(let message)):
            handleIncomingMessage(message)
        case .message(.failure):
            break
        case .exit(let status):
            handleProcessExit(status: status)
        }
    }

    private func handleIncomingMessage(_ message: JSONRPCMessage) {
        if message.isResponse, let id = message.id {
            guard let continuation = pendingRequests.removeValue(forKey: id) else {
                return
            }
            if let error = message.error {
                continuation.resume(throwing: LSPClientError.serverError(error))
            } else {
                continuation.resume(returning: message.result ?? .null)
            }
            return
        }

        if message.isRequest, let id = message.id, let method = message.method {
            handleServerRequest(id: id, method: method, params: message.params)
            return
        }

        if message.isNotification, let method = message.method {
            handleServerNotification(method: method, params: message.params)
        }
    }

    private func handleServerRequest(id: JSONRPCID, method: String, params: JSONValue?) {
        guard let activeTransport = transport else { return }

        let response: JSONRPCMessage
        switch method {
        case "window/workDoneProgress/create", "client/registerCapability", "client/unregisterCapability":
            response = .response(id: id, result: .null)
        case "workspace/configuration":
            let count = params?["items"]?.arrayValue?.count ?? 0
            response = .response(id: id, result: .array(Array(repeating: .null, count: count)))
        default:
            response = .errorResponse(
                id: id,
                error: JSONRPCError(code: -32601, message: "Method not found: \(method)")
            )
        }

        Task {
            try? await activeTransport.send(response)
        }
    }

    private func handleServerNotification(method: String, params: JSONValue?) {
        guard method == "textDocument/publishDiagnostics",
              let params,
              let handler = diagnosticsHandler,
              let decoded = try? decodeValue(PublishDiagnosticsParams.self, from: params)
        else {
            return
        }
        handler(decoded)
    }

    private func handleProcessExit(status: Int32) {
        let wasActive = transport != nil
        transport = nil
        isInitialized = false
        capabilities = nil

        // Fail every awaiting request so callers never hang after an unexpected crash.
        failAllPendingRequests(with: LSPClientError.processTerminated(status))

        if wasActive, let handler = terminationHandler {
            handler(status)
        }
    }

    private func failPendingRequest(id: JSONRPCID, error: Error) {
        guard let continuation = pendingRequests.removeValue(forKey: id) else {
            return
        }
        continuation.resume(throwing: error)
    }

    private func failAllPendingRequests(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        for (_, continuation) in pending {
            continuation.resume(throwing: error)
        }
    }

    private func textDocumentPositionParams(uri: String, position: LSPPosition) -> JSONValue {
        .object([
            "textDocument": .object(["uri": .string(uri)]),
            "position": .object([
                "line": .int(Int64(position.line)),
                "character": .int(Int64(position.character)),
            ]),
        ])
    }

    private func decodeValue<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(type, from: data)
    }
}
