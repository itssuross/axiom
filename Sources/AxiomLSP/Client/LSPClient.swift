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

    private struct PendingRequest {
        let continuation: CheckedContinuation<JSONValue, Error>
        let wireSend: Task<Bool, Never>
        let sendsCancellation: Bool
    }

    private struct LocationLink: Decodable {
        let targetUri: String
        let targetSelectionRange: LSPRange
    }

    private struct WireDocumentSymbol: Decodable {
        let name: String
        let detail: String?
        let kind: Int
        let range: LSPRange
        let selectionRange: LSPRange
        let children: [WireDocumentSymbol]?
    }

    private struct WireSymbolLocation: Decodable {
        let uri: String
        let range: LSPRange?
    }

    private struct WireSymbolInformation: Decodable {
        let name: String
        let kind: Int
        let location: WireSymbolLocation
        let containerName: String?
    }

    private struct WireCommand: Decodable {
        let title: String
        let command: String
        let arguments: [JSONValue]?
    }

    private struct WireVersionedTextDocumentIdentifier: Decodable {
        let uri: String
        let version: Int?
    }

    private struct WireTextDocumentEdit: Decodable {
        let textDocument: WireVersionedTextDocumentIdentifier
        let edits: [LSPTextEdit]
    }

    private struct WireWorkspaceEdit: Decodable {
        let changes: [String: [LSPTextEdit]]?
        let documentChanges: [JSONValue]?
    }

    private struct WireCodeAction: Decodable {
        let title: String
        let kind: String?
        let isPreferred: Bool?
        let edit: WireWorkspaceEdit?
        let command: WireCommand?
    }

    private struct WirePrepareRename: Decodable {
        let range: LSPRange
        let placeholder: String?
    }

    public let spec: LSPServerSpec
    private struct SemanticTokenSnapshot: Decodable {
        let resultId: String?
        let data: [UInt32]
    }

    private struct SemanticTokenDelta: Decodable {
        struct Edit: Decodable {
            let start: Int
            let deleteCount: Int
            let data: [UInt32]?
        }

        let resultId: String?
        let edits: [Edit]
    }

    private var semanticSnapshots: [String: SemanticTokenSnapshot] = [:]
    public private(set) var capabilities: LSPServerCapabilities?

    private var transport: LSPProcessTransport?
    private var eventTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<IncomingEvent>.Continuation?
    private var nextRequestID = 1
    private var pendingRequests: [JSONRPCID: PendingRequest] = [:]
    private var openDocumentTexts: [String: String] = [:]
    private var isInitialized = false
    private var isStopping = false
    private var diagnosticsHandler: (@Sendable (PublishDiagnosticsParams) async -> Void)?
    private var terminationHandler: (@Sendable (Int32) -> Void)?

    public init(spec: LSPServerSpec) {
        self.spec = spec
    }

    public func setDiagnosticsHandler(_ handler: (@Sendable (PublishDiagnosticsParams) -> Void)?) {
        guard let handler else {
            diagnosticsHandler = nil
            return
        }
        diagnosticsHandler = { handler($0) }
    }

    func setOrderedDiagnosticsHandler(_ handler: @escaping @Sendable (PublishDiagnosticsParams) async -> Void) {
        diagnosticsHandler = handler
    }

    public func setTerminationHandler(_ handler: (@Sendable (Int32) -> Void)?) {
        terminationHandler = handler
    }

    public func start(rootURL: URL) async throws {
        guard transport == nil, !isStopping else { return }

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
                        "versionSupport": .bool(true),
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
                    "references": .object([
                        "dynamicRegistration": .bool(false),
                    ]),
                    "signatureHelp": .object([
                        "signatureInformation": .object([
                            "activeParameterSupport": .bool(true),
                            "parameterInformation": .object(["labelOffsetSupport": .bool(true)]),
                        ]),
                    ]),
                    "inlayHint": .object(["dynamicRegistration": .bool(false)]),
                    "semanticTokens": .object([
                        "requests": .object([
                            "range": .bool(true),
                            "full": .object(["delta": .bool(true)]),
                        ]),
                        "tokenTypes": .array(LSPSemanticTokensOptions.tokenTypes.map(JSONValue.string)),
                        "tokenModifiers": .array(LSPSemanticTokensOptions.tokenModifiers.map(JSONValue.string)),
                        "formats": .array([.string("relative")]),
                        "overlappingTokenSupport": .bool(false),
                        "multilineTokenSupport": .bool(false),
                        "augmentsSyntaxTokens": .bool(true),
                    ]),
                    "documentSymbol": .object([
                        "hierarchicalDocumentSymbolSupport": .bool(true),
                    ]),
                    "rename": .object([
                        "dynamicRegistration": .bool(false),
                        "prepareSupport": .bool(true),
                    ]),
                    "formatting": .object([
                        "dynamicRegistration": .bool(false),
                    ]),
                    "codeAction": .object([
                        "codeActionLiteralSupport": .object([
                            "codeActionKind": .object([
                                "valueSet": .array([
                                    .string(""),
                                    .string("quickfix"),
                                    .string("refactor"),
                                    .string("refactor.extract"),
                                    .string("refactor.inline"),
                                    .string("refactor.rewrite"),
                                    .string("source"),
                                    .string("source.organizeImports"),
                                    .string("source.fixAll"),
                                ]),
                            ]),
                        ]),
                        "isPreferredSupport": .bool(true),
                    ]),
                ]),
                "workspace": .object([
                    "symbol": .object([
                        "dynamicRegistration": .bool(false),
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
        guard !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        let activeTransport = transport
        let wasInitialized = isInitialized
        isInitialized = false

        if wasInitialized, let activeTransport {
            try? await sendShutdownWithTimeout(on: activeTransport)
        }

        activeTransport?.terminate()
        transport = nil
        capabilities = nil
        semanticSnapshots.removeAll()
        openDocumentTexts.removeAll()
        diagnosticsHandler = nil
        terminationHandler = nil
        eventContinuation?.finish()
        eventContinuation = nil
        eventTask?.cancel()
        eventTask = nil

        failAllPendingRequests(with: LSPClientError.processTerminated(0))
    }

    public func didOpen(uri: String, languageID: String, version: Int, text: String) async throws {
        guard transport != nil, isInitialized else {
            throw LSPClientError.notInitialized
        }
        openDocumentTexts[LSPURI.normalize(uri)] = text
        guard capabilities?.synchronizesOpenClose == true else { return }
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
        guard transport != nil, isInitialized else {
            throw LSPClientError.notInitialized
        }
        let normalizedURI = LSPURI.normalize(uri)
        let syncKind = capabilities?.textDocumentSync ?? .none

        switch syncKind {
        case .none:
            if openDocumentTexts[normalizedURI] != nil {
                openDocumentTexts[normalizedURI] = text
            }
            return

        case .full:
            openDocumentTexts[normalizedURI] = text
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

        case .incremental:
            let contentChange: JSONValue
            if let previousText = openDocumentTexts[normalizedURI] {
                let delta = Self.incrementalChange(from: previousText, to: text)
                contentChange = .object([
                    "range": encodeRange(delta.range),
                    "text": .string(delta.text),
                ])
            } else {
                contentChange = .object(["text": .string(text)])
            }
            openDocumentTexts[normalizedURI] = text
            try await sendNotification(
                method: "textDocument/didChange",
                params: .object([
                    "textDocument": .object([
                        "uri": .string(uri),
                        "version": .int(Int64(version)),
                    ]),
                    "contentChanges": .array([contentChange]),
                ]),
                requireInitialized: true
            )
        }
    }

    public func didSave(uri: String, text: String?) async throws {
        guard transport != nil, isInitialized else { throw LSPClientError.notInitialized }
        guard capabilities?.synchronizesSave == true else { return }
        var params: [String: JSONValue] = [
            "textDocument": .object(["uri": .string(uri)]),
        ]
        if capabilities?.includesTextOnSave == true, let text = text ?? openDocumentTexts[LSPURI.normalize(uri)] {
            params["text"] = .string(text)
        }
        try await sendNotification(
            method: "textDocument/didSave",
            params: .object(params),
            requireInitialized: true
        )
    }

    public func didClose(uri: String) async throws {
        semanticSnapshots.removeValue(forKey: LSPURI.normalize(uri))
        guard transport != nil, isInitialized else { throw LSPClientError.notInitialized }
        openDocumentTexts.removeValue(forKey: LSPURI.normalize(uri))
        guard capabilities?.synchronizesOpenClose == true else { return }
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

    public func signatureHelp(
        uri: String,
        position: LSPPosition,
        trigger: String? = nil,
        isRetrigger: Bool = false
    ) async throws -> LSPSignatureHelp? {
        guard let provider = capabilities?.signatureHelpProvider else { return nil }
        let recognizedTrigger = trigger.flatMap {
            provider.triggerCharacters?.contains($0) == true ||
                (isRetrigger && provider.retriggerCharacters?.contains($0) == true) ? $0 : nil
        }
        if trigger != nil, recognizedTrigger == nil, !isRetrigger { return nil }
        var params = textDocumentPositionParams(uri: uri, position: position).objectValue ?? [:]
        var context: [String: JSONValue] = [
            "triggerKind": .int(recognizedTrigger == nil ? (isRetrigger ? 3 : 1) : 2),
            "isRetrigger": .bool(isRetrigger),
        ]
        if let recognizedTrigger { context["triggerCharacter"] = .string(recognizedTrigger) }
        params["context"] = .object(context)
        let result = try await sendRequest(
            method: "textDocument/signatureHelp", params: .object(params), requireInitialized: true,
            sendsCancellation: true
        )
        return result.isNull ? nil : try decodeValue(LSPSignatureHelp.self, from: result)
    }

    public func inlayHints(uri: String, range: LSPRange) async throws -> [LSPInlayHint] {
        guard capabilities?.inlayHintProvider == true else { return [] }
        let result = try await sendRequest(
            method: "textDocument/inlayHint",
            params: .object(["textDocument": .object(["uri": .string(uri)]), "range": encodeRange(range)]),
            requireInitialized: true, sendsCancellation: true
        )
        return result.isNull ? [] : try decodeValue([LSPInlayHint].self, from: result)
    }

    func semanticTokens(uri: String, range: LSPRange) async throws -> (data: [UInt32], isFull: Bool)? {
        guard let provider = capabilities?.semanticTokensProvider else { return nil }
        let uri = LSPURI.normalize(uri)
        var params: [String: JSONValue] = ["textDocument": .object(["uri": .string(uri)])]
        if !provider.supportsFull {
            guard provider.supportsRange else { return nil }
            params["range"] = encodeRange(range)
            let result = try await sendRequest(
                method: "textDocument/semanticTokens/range", params: .object(params),
                requireInitialized: true, sendsCancellation: true
            )
            let data = result.isNull ? [] : try decodeValue(SemanticTokenSnapshot.self, from: result).data
            return (data, false)
        }

        if provider.supportsDelta, let previous = semanticSnapshots[uri], let id = previous.resultId {
            params["previousResultId"] = .string(id)
            do {
                let result = try await sendRequest(
                    method: "textDocument/semanticTokens/full/delta", params: .object(params),
                    requireInitialized: true, sendsCancellation: true
                )
                try Task.checkCancellation()
                let snapshot: SemanticTokenSnapshot
                if result.isNull {
                    snapshot = SemanticTokenSnapshot(resultId: nil, data: [])
                } else if let full = try? decodeValue(SemanticTokenSnapshot.self, from: result) {
                    snapshot = full
                } else {
                    let delta = try decodeValue(SemanticTokenDelta.self, from: result)
                    var data = previous.data
                    var upperBound = data.count
                    for edit in delta.edits.reversed() {
                        guard edit.start >= 0, edit.start <= upperBound,
                              edit.deleteCount >= 0, edit.deleteCount <= upperBound - edit.start
                        else { throw LSPClientError.invalidResponse }
                        data.replaceSubrange(edit.start..<(edit.start + edit.deleteCount), with: edit.data ?? [])
                        upperBound = edit.start
                    }
                    guard data.count.isMultiple(of: 5) else { throw LSPClientError.invalidResponse }
                    snapshot = SemanticTokenSnapshot(resultId: delta.resultId, data: data)
                }
                semanticSnapshots[uri] = snapshot
                return (snapshot.data, true)
            } catch {
                try Task.checkCancellation()
                params.removeValue(forKey: "previousResultId")
            }
        }

        let result = try await sendRequest(
            method: "textDocument/semanticTokens/full", params: .object(params),
            requireInitialized: true, sendsCancellation: true
        )
        try Task.checkCancellation()
        let snapshot = result.isNull
            ? SemanticTokenSnapshot(resultId: nil, data: [])
            : try decodeValue(SemanticTokenSnapshot.self, from: result)
        if provider.supportsDelta { semanticSnapshots[uri] = snapshot }
        return (snapshot.data, true)
    }

    public func documentSymbols(uri: String) async throws -> [LSPDocumentSymbol] {
        let result = try await sendRequest(
            method: "textDocument/documentSymbol",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
            ]),
            requireInitialized: true,
            sendsCancellation: true
        )
        if result.isNull {
            return []
        }
        // Hierarchical DocumentSymbol items require selectionRange, whereas legacy
        // SymbolInformation items carry a location object instead.
        if let hierarchical = try? decodeValue([WireDocumentSymbol].self, from: result) {
            var flattened: [LSPDocumentSymbol] = []
            for symbol in hierarchical {
                flattenDocumentSymbol(symbol, containerName: nil, depth: 0, into: &flattened)
            }
            return flattened
        }
        if let flat = try? decodeValue([WireSymbolInformation].self, from: result) {
            let zeroRange = LSPRange(
                start: LSPPosition(line: 0, character: 0),
                end: LSPPosition(line: 0, character: 0)
            )
            return flat.map { item in
                let symbolRange = item.location.range ?? zeroRange
                return LSPDocumentSymbol(
                    name: item.name,
                    detail: nil,
                    kind: LSPSymbolKind(rawValue: item.kind) ?? .variable,
                    range: symbolRange,
                    selectionRange: symbolRange,
                    containerName: item.containerName,
                    depth: 0
                )
            }
        }
        throw LSPClientError.invalidResponse
    }

    public func workspaceSymbols(query: String) async throws -> [LSPWorkspaceSymbol] {
        let result = try await sendRequest(
            method: "workspace/symbol",
            params: .object([
                "query": .string(query),
            ]),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        guard let items = try? decodeValue([WireSymbolInformation].self, from: result) else {
            throw LSPClientError.invalidResponse
        }
        let zeroRange = LSPRange(
            start: LSPPosition(line: 0, character: 0),
            end: LSPPosition(line: 0, character: 0)
        )
        return items.map { item in
            LSPWorkspaceSymbol(
                name: item.name,
                kind: LSPSymbolKind(rawValue: item.kind) ?? .variable,
                uri: item.location.uri,
                range: item.location.range ?? zeroRange,
                containerName: item.containerName
            )
        }
    }

    public func codeActions(
        uri: String,
        range: LSPRange,
        diagnostics: [LSPDiagnostic] = []
    ) async throws -> [LSPCodeAction] {
        let encodedDiagnostics = try diagnostics.map(encodeValue)
        let result = try await sendRequest(
            method: "textDocument/codeAction",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
                "range": encodeRange(range),
                "context": .object([
                    "diagnostics": .array(encodedDiagnostics),
                ]),
            ]),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        guard let entries = result.arrayValue else {
            throw LSPClientError.invalidResponse
        }
        return try entries.map(parseCodeActionEntry)
    }

    public func executeCommand(command: String, argumentsJSON: [String]?) async throws {
        var params: [String: JSONValue] = [
            "command": .string(command),
        ]
        if let argumentsJSON {
            params["arguments"] = .array(argumentsJSON.map(decodeArgumentJSON))
        }
        _ = try await sendRequest(
            method: "workspace/executeCommand",
            params: .object(params),
            requireInitialized: true
        )
    }

    public func references(
        uri: String,
        line: Int,
        character: Int,
        includeDeclaration: Bool = true
    ) async throws -> [LSPLocation] {
        let result = try await sendRequest(
            method: "textDocument/references",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
                "position": .object([
                    "line": .int(Int64(line)),
                    "character": .int(Int64(character)),
                ]),
                "context": .object([
                    "includeDeclaration": .bool(includeDeclaration),
                ]),
            ]),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        if let locations = try? decodeValue([LSPLocation].self, from: result) {
            return locations
        }
        if let links = try? decodeValue([LocationLink].self, from: result) {
            return links.map { LSPLocation(uri: $0.targetUri, range: $0.targetSelectionRange) }
        }
        throw LSPClientError.invalidResponse
    }

    public func prepareRename(
        uri: String,
        line: Int,
        character: Int
    ) async throws -> LSPPrepareRenameResult? {
        let result = try await sendRequest(
            method: "textDocument/prepareRename",
            params: textDocumentPositionParams(
                uri: uri,
                position: LSPPosition(line: line, character: character)
            ),
            requireInitialized: true
        )
        if result.isNull {
            return nil
        }
        // LSP servers may reply with either `{ range, placeholder }` or a bare `Range`.
        if let wire = try? decodeValue(WirePrepareRename.self, from: result) {
            return LSPPrepareRenameResult(range: wire.range, placeholder: wire.placeholder)
        }
        if let range = try? decodeValue(LSPRange.self, from: result) {
            return LSPPrepareRenameResult(range: range, placeholder: nil)
        }
        throw LSPClientError.invalidResponse
    }

    public func rename(
        uri: String,
        line: Int,
        character: Int,
        newName: String
    ) async throws -> LSPWorkspaceEdit? {
        let result = try await sendRequest(
            method: "textDocument/rename",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
                "position": .object([
                    "line": .int(Int64(line)),
                    "character": .int(Int64(character)),
                ]),
                "newName": .string(newName),
            ]),
            requireInitialized: true
        )
        if result.isNull {
            return nil
        }
        guard let wireEdit = try? decodeValue(WireWorkspaceEdit.self, from: result) else {
            throw LSPClientError.invalidResponse
        }
        return convertWorkspaceEdit(wireEdit)
    }

    public func formatDocument(
        uri: String,
        tabSize: Int,
        insertSpaces: Bool
    ) async throws -> [LSPTextEdit] {
        let result = try await sendRequest(
            method: "textDocument/formatting",
            params: .object([
                "textDocument": .object(["uri": .string(uri)]),
                "options": .object([
                    "tabSize": .int(Int64(tabSize)),
                    "insertSpaces": .bool(insertSpaces),
                ]),
            ]),
            requireInitialized: true
        )
        if result.isNull {
            return []
        }
        guard let edits = try? decodeValue([LSPTextEdit].self, from: result) else {
            throw LSPClientError.invalidResponse
        }
        return edits
    }

    private func sendShutdownWithTimeout(on activeTransport: LSPProcessTransport) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await self.sendRequest(
                    method: "shutdown",
                    params: nil,
                    requireInitialized: false
                )
                try await activeTransport.send(.notification(method: "exit"))
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(500))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    private func sendRequest(
        method: String,
        params: JSONValue?,
        requireInitialized: Bool,
        sendsCancellation: Bool = false
    ) async throws -> JSONValue {
        try Task.checkCancellation()
        guard let activeTransport = transport else {
            throw LSPClientError.notInitialized
        }
        if requireInitialized && !isInitialized {
            throw LSPClientError.notInitialized
        }

        let requestID = JSONRPCID.int(nextRequestID)
        nextRequestID += 1
        let message = JSONRPCMessage.request(id: requestID, method: method, params: params)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let wireSend = Task {
                    guard self.pendingRequests[requestID] != nil else { return false }
                    do {
                        try await activeTransport.send(message)
                        return true
                    } catch {
                        self.failPendingRequest(id: requestID, error: error)
                        return false
                    }
                }
                pendingRequests[requestID] = PendingRequest(
                    continuation: continuation,
                    wireSend: wireSend,
                    sendsCancellation: sendsCancellation
                )
            }
        } onCancel: {
            Task {
                await self.cancelPendingRequest(id: requestID)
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

    private func handleEvent(_ event: IncomingEvent) async {
        switch event {
        case .message(.success(let message)):
            await handleIncomingMessage(message)
        case .message(.failure):
            break
        case .exit(let status):
            handleProcessExit(status: status)
        }
    }

    private func handleIncomingMessage(_ message: JSONRPCMessage) async {
        if message.isResponse, let id = message.id {
            guard let request = pendingRequests.removeValue(forKey: id) else {
                return
            }
            if let error = message.error {
                request.continuation.resume(throwing: LSPClientError.serverError(error))
            } else {
                request.continuation.resume(returning: message.result ?? .null)
            }
            return
        }

        if message.isRequest, let id = message.id, let method = message.method {
            handleServerRequest(id: id, method: method, params: message.params)
            return
        }

        if message.isNotification, let method = message.method {
            await handleServerNotification(method: method, params: message.params)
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

    private func handleServerNotification(method: String, params: JSONValue?) async {
        guard method == "textDocument/publishDiagnostics",
              let params,
              let handler = diagnosticsHandler,
              let decoded = try? decodeValue(PublishDiagnosticsParams.self, from: params)
        else {
            return
        }
        await handler(decoded)
    }

    private func handleProcessExit(status: Int32) {
        let wasActive = transport != nil
        let handler = terminationHandler
        transport = nil
        isInitialized = false
        capabilities = nil
        semanticSnapshots.removeAll()
        openDocumentTexts.removeAll()
        diagnosticsHandler = nil
        terminationHandler = nil
        eventContinuation?.finish()
        eventContinuation = nil
        eventTask = nil

        failAllPendingRequests(with: LSPClientError.processTerminated(status))

        if wasActive, let handler {
            handler(status)
        }
    }

    private func cancelPendingRequest(id: JSONRPCID) {
        guard let request = pendingRequests.removeValue(forKey: id) else {
            return
        }
        request.continuation.resume(throwing: CancellationError())
        guard request.sendsCancellation, case .int(let number) = id, let transport else { return }
        Task {
            guard await request.wireSend.value else { return }
            let message = JSONRPCMessage.notification(
                method: "$/cancelRequest",
                params: .object(["id": .int(Int64(number))])
            )
            try? await transport.send(message)
        }
    }

    private func failPendingRequest(id: JSONRPCID, error: Error) {
        guard let request = pendingRequests.removeValue(forKey: id) else {
            return
        }
        request.continuation.resume(throwing: error)
    }

    private func failAllPendingRequests(with error: Error) {
        let pending = pendingRequests
        pendingRequests.removeAll()
        for request in pending.values {
            request.continuation.resume(throwing: error)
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

    private func encodeValue<T: Encodable>(_ value: T) throws -> JSONValue {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private func encodeRange(_ range: LSPRange) -> JSONValue {
        .object([
            "start": .object([
                "line": .int(Int64(range.start.line)),
                "character": .int(Int64(range.start.character)),
            ]),
            "end": .object([
                "line": .int(Int64(range.end.line)),
                "character": .int(Int64(range.end.character)),
            ]),
        ])
    }

    private func flattenDocumentSymbol(
        _ symbol: WireDocumentSymbol,
        containerName: String?,
        depth: Int,
        into output: inout [LSPDocumentSymbol]
    ) {
        output.append(
            LSPDocumentSymbol(
                name: symbol.name,
                detail: symbol.detail,
                kind: LSPSymbolKind(rawValue: symbol.kind) ?? .variable,
                range: symbol.range,
                selectionRange: symbol.selectionRange,
                containerName: containerName,
                depth: depth
            )
        )
        if let children = symbol.children {
            for child in children {
                flattenDocumentSymbol(
                    child,
                    containerName: symbol.name,
                    depth: depth + 1,
                    into: &output
                )
            }
        }
    }

    private func parseCodeActionEntry(_ entry: JSONValue) throws -> LSPCodeAction {
        if entry["command"]?.stringValue != nil {
            let command = try decodeValue(WireCommand.self, from: entry)
            return LSPCodeAction(
                title: command.title,
                kind: nil,
                isPreferred: false,
                edit: nil,
                commandIdentifier: command.command,
                commandArgumentsJSON: encodeCommandArguments(command.arguments)
            )
        }

        guard let action = try? decodeValue(WireCodeAction.self, from: entry) else {
            throw LSPClientError.invalidResponse
        }

        let workspaceEdit = action.edit.flatMap(convertWorkspaceEdit)
        return LSPCodeAction(
            title: action.title,
            kind: action.kind,
            isPreferred: action.isPreferred ?? false,
            edit: workspaceEdit,
            commandIdentifier: action.command?.command,
            commandArgumentsJSON: encodeCommandArguments(action.command?.arguments)
        )
    }

    private func convertWorkspaceEdit(_ wireEdit: WireWorkspaceEdit) -> LSPWorkspaceEdit? {
        var documentChanges: [LSPTextDocumentEdit] = []
        if let wireDocumentChanges = wireEdit.documentChanges {
            for change in wireDocumentChanges {
                if let textDocEdit = try? decodeValue(WireTextDocumentEdit.self, from: change) {
                    documentChanges.append(
                        LSPTextDocumentEdit(
                            uri: textDocEdit.textDocument.uri,
                            version: textDocEdit.textDocument.version,
                            edits: textDocEdit.edits
                        )
                    )
                }
            }
        }
        let workspaceEdit = LSPWorkspaceEdit(
            changesByURI: wireEdit.changes ?? [:],
            documentChanges: documentChanges
        )
        guard !workspaceEdit.changesByURI.isEmpty else {
            return nil
        }
        return workspaceEdit
    }

    static func incrementalChange(
        from previousText: String,
        to newText: String
    ) -> (range: LSPRange, text: String) {
        let oldScalars = Array(previousText.unicodeScalars)
        let newScalars = Array(newText.unicodeScalars)
        let oldCount = oldScalars.count
        let newCount = newScalars.count

        var prefix = 0
        let minCount = min(oldCount, newCount)
        while prefix < minCount && oldScalars[prefix] == newScalars[prefix] {
            prefix += 1
        }

        func splitsCRLF(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
            index > 0 && index < scalars.count && scalars[index - 1] == "\r" && scalars[index] == "\n"
        }
        if splitsCRLF(oldScalars, at: prefix) || splitsCRLF(newScalars, at: prefix) {
            prefix -= 1
        }

        let maxSuffix = min(oldCount - prefix, newCount - prefix)
        var suffix = 0
        while suffix < maxSuffix
            && oldScalars[oldCount - 1 - suffix] == newScalars[newCount - 1 - suffix]
        {
            suffix += 1
        }
        if splitsCRLF(oldScalars, at: oldCount - suffix) || splitsCRLF(newScalars, at: newCount - suffix) {
            suffix -= 1
        }

        let oldChangeEnd = oldCount - suffix
        let newChangeEnd = newCount - suffix
        var line = 0
        var character = 0

        func advancePosition(over range: Range<Int>) {
            for idx in range {
                let scalar = oldScalars[idx]
                if scalar == "\n" && idx > 0 && oldScalars[idx - 1] == "\r" {
                    continue
                }
                if scalar == "\r" || scalar == "\n" {
                    line += 1
                    character = 0
                } else {
                    character += scalar.utf16.count
                }
            }
        }

        advancePosition(over: 0..<prefix)
        let start = LSPPosition(line: line, character: character)
        advancePosition(over: prefix..<oldChangeEnd)
        let end = LSPPosition(line: line, character: character)

        let replacement = String(String.UnicodeScalarView(newScalars[prefix..<newChangeEnd]))
        return (LSPRange(start: start, end: end), replacement)
    }

    private func encodeCommandArguments(_ arguments: [JSONValue]?) -> [String]? {
        guard let arguments else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return arguments.compactMap { value in
            guard let data = try? encoder.encode(value) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    private func decodeArgumentJSON(_ raw: String) -> JSONValue {
        if let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)) {
            return decoded
        }
        return .string(raw)
    }
}
