import AxiomCore
import AxiomSyntax
import Foundation

public actor LSPWorkspaceManager {
    private struct OpenDocumentState: Sendable {
        let language: SyntaxLanguage
        let openingVersion: Int
        var version: Int
        var text: String
    }

    private struct SymbolKey: Equatable, Sendable {
        let client: ObjectIdentifier
        let version: Int
    }

    private struct SymbolRequest {
        let key: SymbolKey
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<[LSPDocumentSymbol], Never>]
    }

    private static let maxRestartAttempts = 3

    public let rootURL: URL
    private var config: AxiomConfig

    private var clients: [SyntaxLanguage: LSPClient] = [:]
    private var startingClients: [SyntaxLanguage: Task<LSPClient?, Never>] = [:]
    private var restartCounts: [SyntaxLanguage: Int] = [:]
    private var openDocuments: [String: OpenDocumentState] = [:]
    private var closedDocumentVersions: [String: Int] = [:]
    private var diagnosticsByURI: [String: LSPDiagnosticIndex] = [:]
    private var clientInvalidationHandler: (@Sendable () -> Void)?
    private var diagnosticsUpdateHandler: (@Sendable (String, LSPDiagnosticIndex) -> Void)?
    private var documentSync: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private var restartingClients: [SyntaxLanguage: Task<Void, Never>] = [:]
    private var symbolRequests: [String: SymbolRequest] = [:]
    private var symbolResults: [String: (key: SymbolKey, symbols: [LSPDocumentSymbol])] = [:]
    private var isShuttingDown = false
    private var lifecycleGeneration: UInt64 = 0

    public init(rootURL: URL, config: AxiomConfig = .default) {
        self.rootURL = rootURL
        self.config = config
    }

    public func setDiagnosticsUpdateHandler(_ handler: (@Sendable (String, [LSPDiagnostic]) -> Void)?) {
        guard let handler else {
            diagnosticsUpdateHandler = nil
            return
        }
        diagnosticsUpdateHandler = { uri, index in handler(uri, index.diagnostics) }
    }

    package func setDiagnosticIndexUpdateHandler(_ handler: @escaping @Sendable (String, LSPDiagnosticIndex) -> Void) {
        diagnosticsUpdateHandler = handler
    }

    package func setClientInvalidationHandler(_ handler: @escaping @Sendable () -> Void) {
        clientInvalidationHandler = handler
    }

    public func updateConfig(_ config: AxiomConfig) {
        self.config = config
    }

    public func documentOpened(url: URL, language: SyntaxLanguage, text: String) async {
        let uri = LSPURI.fromFileURL(url)
        let version = (openDocuments[uri]?.version ?? closedDocumentVersions.removeValue(forKey: uri) ?? 0) + 1
        openDocuments[uri] = OpenDocumentState(language: language, openingVersion: version, version: version, text: text)

        invalidateSymbols(for: uri)
        await synchronizeDocument(uri) { manager in
            if let restart = manager.restartingClients[language] { await restart.value }
            guard !Task.isCancelled, manager.openDocuments[uri]?.openingVersion == version,
                  let client = await manager.ensureClient(for: language),
                  manager.openDocuments[uri]?.openingVersion == version
            else { return }
            try? await client.didOpen(
                uri: uri,
                languageID: Self.lspLanguageID(for: language),
                version: version,
                text: text
            )
        }
    }

    public func documentChanged(url: URL, text: String) async {
        let uri = LSPURI.fromFileURL(url)
        guard var doc = openDocuments[uri] else { return }
        doc.version += 1
        doc.text = text
        openDocuments[uri] = doc
        invalidateSymbols(for: uri)

        let language = doc.language
        let version = doc.version
        await synchronizeDocument(uri) { manager in
            if let restart = manager.restartingClients[language] { await restart.value }
            guard !Task.isCancelled, let client = await manager.activeClient(for: language),
                  manager.openDocuments[uri]?.version == version
            else { return }
            try? await client.didChange(uri: uri, version: version, text: text)
        }
    }

    private func synchronizeDocument(
        _ uri: String,
        operation: @escaping @Sendable (isolated LSPWorkspaceManager) async -> Void
    ) async {
        let previous = documentSync[uri]?.task
        let id = UUID()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await operation(self)
        }
        documentSync[uri] = (id, task)
        await task.value
        if documentSync[uri]?.id == id {
            documentSync.removeValue(forKey: uri)
        }
    }

    public func documentSaved(url: URL, text: String?) async {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri] else { return }
        await documentSync[uri]?.task.value
        guard openDocuments[uri]?.openingVersion == doc.openingVersion,
              let client = await activeClient(for: doc.language)
        else { return }
        try? await client.didSave(uri: uri, text: text)
    }

    public func documentClosed(url: URL) async {
        let uri = LSPURI.fromFileURL(url)
        let removedDoc = openDocuments.removeValue(forKey: uri)
        invalidateSymbols(for: uri)
        if let removedDoc {
            closedDocumentVersions[uri] = removedDoc.version
        }
        diagnosticsByURI.removeValue(forKey: uri)
        diagnosticsUpdateHandler?(uri, .empty)

        guard let doc = removedDoc else { return }
        await synchronizeDocument(uri) { manager in
            if let restart = manager.restartingClients[doc.language] { await restart.value }
            guard !Task.isCancelled, let client = manager.clients[doc.language] else { return }
            try? await client.didClose(uri: uri)
        }
    }

    public func diagnostics(for url: URL) -> [LSPDiagnostic] {
        diagnosticIndex(for: url).diagnostics
    }

    public func diagnosticIndex(for url: URL) -> LSPDiagnosticIndex {
        diagnosticsByURI[LSPURI.fromFileURL(url)] ?? .empty
    }

    public func documentVersion(for url: URL) -> Int? {
        openDocuments[LSPURI.fromFileURL(url)]?.version
    }

    func registeredClient(for language: SyntaxLanguage) -> LSPClient? {
        clients[language]
    }

    public func completion(for url: URL, position: LSPPosition) async throws -> [LSPCompletionItem] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return try await client.completion(uri: uri, position: position)
    }

    public func hover(for url: URL, position: LSPPosition) async throws -> LSPHover? {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return nil
        }
        return try await client.hover(uri: uri, position: position)
    }

    public func definition(for url: URL, position: LSPPosition) async throws -> [LSPLocation] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return try await client.definition(uri: uri, position: position)
    }

    private func synchronizedClient(
        for uri: String,
        version: Int
    ) async -> (LSPClient, SyntaxLanguage)? {
        guard let doc = openDocuments[uri], doc.version == version else { return nil }
        await documentSync[uri]?.task.value
        if let restart = restartingClients[doc.language] { await restart.value }
        guard let client = await activeClient(for: doc.language),
              isCurrent(client, language: doc.language, uri: uri, version: version) else { return nil }
        return (client, doc.language)
    }

    private func isCurrent(_ client: LSPClient, language: SyntaxLanguage, uri: String, version: Int) -> Bool {
        !Task.isCancelled && clients[language] === client && openDocuments[uri]?.version == version
    }

    public func signatureHelp(
        for url: URL, version: Int, position: LSPPosition, trigger: String?, isRetrigger: Bool
    ) async -> LSPSignatureHelp? {
        let uri = LSPURI.fromFileURL(url)
        guard let (client, language) = await synchronizedClient(for: uri, version: version) else { return nil }
        let result = try? await client.signatureHelp(
            uri: uri, position: position, trigger: trigger, isRetrigger: isRetrigger
        )
        return isCurrent(client, language: language, uri: uri, version: version) ? result : nil
    }

    public func inlayHints(for url: URL, version: Int, range: LSPRange) async -> [LSPInlayHint] {
        let uri = LSPURI.fromFileURL(url)
        guard let (client, language) = await synchronizedClient(for: uri, version: version) else { return [] }
        let result = (try? await client.inlayHints(uri: uri, range: range)) ?? []
        return isCurrent(client, language: language, uri: uri, version: version) ? result : []
    }

    public func semanticTokens(
        for url: URL, version: Int, range: LSPRange, rope: Rope
    ) async -> (tokens: [Int: [SyntaxToken]], isFull: Bool)? {
        let uri = LSPURI.fromFileURL(url)
        guard let (client, language) = await synchronizedClient(for: uri, version: version),
              let provider = await client.capabilities?.semanticTokensProvider,
              let result = try? await client.semanticTokens(uri: uri, range: range),
              isCurrent(client, language: language, uri: uri, version: version)
        else { return nil }
        return (LSPSemanticTokenDecoder.decode(result.data, legend: provider.legend.tokenTypes, rope: rope), result.isFull)
    }

    public func documentSymbols(for url: URL, expectedVersion: Int? = nil) async -> [LSPDocumentSymbol] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri], expectedVersion == nil || expectedVersion == doc.version else { return [] }
        if let restart = restartingClients[doc.language] { await restart.value }
        if clients[doc.language] == nil && startingClients[doc.language] == nil {
            await documentSync[uri]?.task.value
        }
        guard let client = await activeClient(for: doc.language),
              clients[doc.language] === client,
              openDocuments[uri]?.version == doc.version,
              !Task.isCancelled
        else { return [] }

        let key = SymbolKey(client: ObjectIdentifier(client), version: doc.version)
        if let cached = symbolResults[uri], cached.key == key { return cached.symbols }
        let waiter = UUID()
        let symbols: [LSPDocumentSymbol] = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: [])
                    return
                }
                if symbolRequests[uri]?.key == key {
                    symbolRequests[uri]?.waiters[waiter] = continuation
                } else {
                    cancelSymbolRequest(for: uri)
                    let requestID = UUID()
                    let sync = documentSync[uri]?.task
                    let task = Task {
                        await sync?.value
                        guard !Task.isCancelled else { return }
                        let result = try? await client.documentSymbols(uri: uri)
                        self.finishSymbolRequest(for: uri, id: requestID, result: result)
                    }
                    symbolRequests[uri] = SymbolRequest(
                        key: key, id: requestID, task: task, waiters: [waiter: continuation]
                    )
                }
            }
        } onCancel: {
            Task { await self.cancelSymbolWaiter(waiter, uri: uri) }
        }
        guard !Task.isCancelled, clients[doc.language] === client, openDocuments[uri]?.version == doc.version else {
            return []
        }
        return symbols
    }

    private func finishSymbolRequest(for uri: String, id: UUID, result: [LSPDocumentSymbol]?) {
        guard let request = symbolRequests[uri], request.id == id else { return }
        symbolRequests.removeValue(forKey: uri)
        if let result { symbolResults[uri] = (request.key, result) }
        for continuation in request.waiters.values {
            continuation.resume(returning: result ?? [])
        }
    }

    private func cancelSymbolWaiter(_ waiter: UUID, uri: String) {
        guard let continuation = symbolRequests[uri]?.waiters.removeValue(forKey: waiter) else { return }
        if symbolRequests[uri]?.waiters.isEmpty == true {
            symbolRequests.removeValue(forKey: uri)?.task.cancel()
        }
        continuation.resume(returning: [])
    }

    private func invalidateSymbols(for uri: String) {
        cancelSymbolRequest(for: uri)
        symbolResults.removeValue(forKey: uri)
    }

    private func cancelSymbolRequest(for uri: String) {
        guard let request = symbolRequests.removeValue(forKey: uri) else { return }
        request.task.cancel()
        for continuation in request.waiters.values {
            continuation.resume(returning: [])
        }
    }

    public func workspaceSymbols(query: String, in workspaceURL: URL?) async -> [LSPWorkspaceSymbol] {
        if let workspaceURL {
            let requested = workspaceURL.standardizedFileURL.path
            let current = rootURL.standardizedFileURL.path
            if requested != current && !requested.hasPrefix(current + "/") {
                return []
            }
        }

        let orderedClients = clients
            .sorted { Self.lspLanguageID(for: $0.key) < Self.lspLanguageID(for: $1.key) }
            .map(\.value)

        var merged: [LSPWorkspaceSymbol] = []
        var seenIDs: Set<String> = []

        for client in orderedClients {
            let symbols = (try? await client.workspaceSymbols(query: query)) ?? []
            for symbol in symbols where seenIDs.insert(symbol.id).inserted {
                merged.append(symbol)
            }
        }

        return merged.sorted { lhs, rhs in
            if lhs.uri != rhs.uri {
                return lhs.uri < rhs.uri
            }
            if lhs.range.start.line != rhs.range.start.line {
                return lhs.range.start.line < rhs.range.start.line
            }
            if lhs.range.start.character != rhs.range.start.character {
                return lhs.range.start.character < rhs.range.start.character
            }
            return lhs.name < rhs.name
        }
    }

    public func codeActions(
        for url: URL,
        range: LSPRange,
        diagnostics: [LSPDiagnostic] = []
    ) async -> [LSPCodeAction] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return (try? await client.codeActions(uri: uri, range: range, diagnostics: diagnostics)) ?? []
    }

    public func executeCommand(for url: URL, command: String, argumentsJSON: [String]?) async {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return
        }
        try? await client.executeCommand(command: command, argumentsJSON: argumentsJSON)
    }

    public func references(
        for url: URL,
        line: Int,
        character: Int,
        includeDeclaration: Bool = true
    ) async -> [LSPLocation] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return (try? await client.references(
            uri: uri,
            line: line,
            character: character,
            includeDeclaration: includeDeclaration
        )) ?? []
    }

    public func prepareRename(
        for url: URL,
        line: Int,
        character: Int
    ) async -> LSPPrepareRenameResult? {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return nil
        }
        do {
            return try await client.prepareRename(uri: uri, line: line, character: character)
        } catch {
            return nil
        }
    }

    public func rename(
        for url: URL,
        line: Int,
        character: Int,
        newName: String
    ) async -> LSPWorkspaceEdit? {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return nil
        }
        do {
            return try await client.rename(
                uri: uri,
                line: line,
                character: character,
                newName: newName
            )
        } catch {
            return nil
        }
    }

    public func formatDocument(
        for url: URL,
        tabSize: Int,
        insertSpaces: Bool
    ) async -> [LSPTextEdit] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return (try? await client.formatDocument(
            uri: uri,
            tabSize: tabSize,
            insertSpaces: insertSpaces
        )) ?? []
    }

    public func shutdownAll() async {
        isShuttingDown = true
        lifecycleGeneration &+= 1
        defer { isShuttingDown = false }

        for uri in Array(symbolRequests.keys) { cancelSymbolRequest(for: uri) }
        symbolResults.removeAll()
        for sync in documentSync.values { sync.task.cancel() }
        documentSync.removeAll()
        for restart in restartingClients.values { restart.cancel() }
        restartingClients.removeAll()

        let activeClients = Array(clients.values)
        clients.removeAll()

        let inFlight = Array(startingClients.values)
        startingClients.removeAll()
        for task in inFlight {
            task.cancel()
        }

        openDocuments.removeAll()
        closedDocumentVersions.removeAll()
        diagnosticsByURI.removeAll()
        restartCounts.removeAll()

        for client in activeClients {
            await client.stop()
        }

        for task in inFlight {
            _ = await task.value
        }
    }

    private func activeClient(for language: SyntaxLanguage) async -> LSPClient? {
        if let client = clients[language] {
            return client
        }
        if let task = startingClients[language] {
            return await task.value
        }
        return nil
    }

    private func ensureClient(for language: SyntaxLanguage) async -> LSPClient? {
        if let existing = clients[language] {
            return existing
        }
        if let inFlight = startingClients[language] {
            return await inFlight.value
        }

        guard let spec = LSPServerDiscovery.discover(for: language, config: config) else {
            return nil
        }

        let generation = lifecycleGeneration
        let startTask = Task<LSPClient?, Never> { [weak self] in
            guard let self else { return nil }
            let client = LSPClient(spec: spec)
            await client.setOrderedDiagnosticsHandler { [weak self, weak client] params in
                guard let self, let client else { return }
                await self.handleDiagnostics(params, from: client, language: language)
            }
            await client.setTerminationHandler { [weak self, weak client] _ in
                guard let self, let client else { return }
                Task {
                    await self.handleClientTermination(
                        for: language,
                        terminatedClient: client,
                        generation: generation
                    )
                }
            }

            do {
                try Task.checkCancellation()
                try await client.start(rootURL: self.rootURL)
                if Task.isCancelled {
                    await client.stop()
                    await self.clearStartingClient(for: language, generation: generation)
                    return nil
                }
                let registered = await self.registerStartedClient(
                    client,
                    for: language,
                    generation: generation
                )
                if !registered {
                    await client.stop()
                    return nil
                }
                return client
            } catch {
                await client.stop()
                await self.clearStartingClient(for: language, generation: generation)
                return nil
            }
        }

        startingClients[language] = startTask
        return await startTask.value
    }

    private func registerStartedClient(
        _ client: LSPClient,
        for language: SyntaxLanguage,
        generation: UInt64
    ) -> Bool {
        guard !isShuttingDown, generation == lifecycleGeneration else {
            return false
        }
        startingClients.removeValue(forKey: language)
        clients[language] = client
        return true
    }

    private func clearStartingClient(for language: SyntaxLanguage, generation: UInt64) {
        guard generation == lifecycleGeneration else { return }
        startingClients.removeValue(forKey: language)
    }

    private func handleDiagnostics(_ params: PublishDiagnosticsParams, from client: LSPClient, language: SyntaxLanguage) {
        let uri = LSPURI.normalize(params.uri)
        guard clients[language] === client, closedDocumentVersions[uri] == nil else { return }
        if let openDoc = openDocuments[uri] {
            guard openDoc.language == language, params.version == nil || params.version == openDoc.version else { return }
        }
        let index = params.diagnostics.isEmpty ? .empty : LSPDiagnosticIndex(params.diagnostics)
        diagnosticsByURI[uri] = index
        diagnosticsUpdateHandler?(uri, index)
    }

    private func handleClientTermination(
        for language: SyntaxLanguage,
        terminatedClient: LSPClient,
        generation: UInt64
    ) async {
        guard !isShuttingDown, generation == lifecycleGeneration else { return }
        guard let currentClient = clients[language], currentClient === terminatedClient else {
            return
        }
        clients.removeValue(forKey: language)
        clientInvalidationHandler?()
        let clientID = ObjectIdentifier(terminatedClient)
        let pendingURIs = symbolRequests.compactMap { uri, request in request.key.client == clientID ? uri : nil }
        for uri in pendingURIs { cancelSymbolRequest(for: uri) }
        symbolResults = symbolResults.filter { $0.value.key.client != clientID }

        let documentsToReplay = openDocuments.filter { $0.value.language == language }
        guard !documentsToReplay.isEmpty else { return }

        let attempts = restartCounts[language, default: 0]
        guard attempts < Self.maxRestartAttempts else { return }
        restartCounts[language] = attempts + 1

        let restart = Task {
            guard let client = await self.ensureClient(for: language), !Task.isCancelled else { return }
            for (uri, doc) in documentsToReplay {
                guard !Task.isCancelled, self.clients[language] === client else { return }
                guard self.openDocuments[uri]?.openingVersion == doc.openingVersion else { continue }
                try? await client.didOpen(
                    uri: uri,
                    languageID: Self.lspLanguageID(for: language),
                    version: doc.version,
                    text: doc.text
                )
            }
        }
        restartingClients[language] = restart
        await restart.value
        if generation == lifecycleGeneration, restartCounts[language] == attempts + 1 {
            restartingClients.removeValue(forKey: language)
        }
    }

    private static func lspLanguageID(for language: SyntaxLanguage) -> String {
        switch language {
        case .swift:
            return "swift"
        case .rust:
            return "rust"
        case .c:
            return "c"
        case .cpp:
            return "cpp"
        case .arm64Assembly:
            return "arm64"
        case .toml:
            return "toml"
        case .json:
            return "json"
        case .markdown:
            return "markdown"
        case .plainText:
            return "plaintext"
        }
    }
}
