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

    private static let maxRestartAttempts = 3

    public let rootURL: URL
    private var config: AxiomConfig

    private var clients: [SyntaxLanguage: LSPClient] = [:]
    private var startingClients: [SyntaxLanguage: Task<LSPClient?, Never>] = [:]
    private var restartCounts: [SyntaxLanguage: Int] = [:]
    private var openDocuments: [String: OpenDocumentState] = [:]
    private var closedDocumentVersions: [String: Int] = [:]
    private var diagnosticsByURI: [String: [LSPDiagnostic]] = [:]
    private var diagnosticsUpdateHandler: (@Sendable (String, [LSPDiagnostic]) -> Void)?
    private var isShuttingDown = false
    private var lifecycleGeneration: UInt64 = 0

    public init(rootURL: URL, config: AxiomConfig = .default) {
        self.rootURL = rootURL
        self.config = config
    }

    public func setDiagnosticsUpdateHandler(_ handler: (@Sendable (String, [LSPDiagnostic]) -> Void)?) {
        diagnosticsUpdateHandler = handler
    }

    public func updateConfig(_ config: AxiomConfig) {
        self.config = config
    }

    public func documentOpened(url: URL, language: SyntaxLanguage, text: String) async {
        let uri = LSPURI.fromFileURL(url)
        let version = (openDocuments[uri]?.version ?? closedDocumentVersions.removeValue(forKey: uri) ?? 0) + 1
        openDocuments[uri] = OpenDocumentState(language: language, openingVersion: version, version: version, text: text)

        guard let client = await ensureClient(for: language) else {
            return
        }
        guard let currentDoc = openDocuments[uri], currentDoc.openingVersion == version else {
            return
        }
        try? await client.didOpen(
            uri: uri,
            languageID: Self.lspLanguageID(for: language),
            version: currentDoc.version,
            text: currentDoc.text
        )
    }

    public func documentChanged(url: URL, text: String) async {
        let uri = LSPURI.fromFileURL(url)
        guard var doc = openDocuments[uri] else { return }
        doc.version += 1
        doc.text = text
        openDocuments[uri] = doc

        guard let client = await activeClient(for: doc.language) else { return }
        try? await client.didChange(uri: uri, version: doc.version, text: doc.text)
    }

    public func documentSaved(url: URL, text: String?) async {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri] else { return }
        guard let client = await activeClient(for: doc.language) else { return }
        try? await client.didSave(uri: uri, text: text)
    }

    public func documentClosed(url: URL) async {
        let uri = LSPURI.fromFileURL(url)
        let removedDoc = openDocuments.removeValue(forKey: uri)
        if let removedDoc {
            closedDocumentVersions[uri] = removedDoc.version
        }
        diagnosticsByURI.removeValue(forKey: uri)
        diagnosticsUpdateHandler?(uri, [])

        guard let doc = removedDoc, let client = clients[doc.language] else { return }
        try? await client.didClose(uri: uri)
    }

    public func diagnostics(for url: URL) -> [LSPDiagnostic] {
        let uri = LSPURI.fromFileURL(url)
        return diagnosticsByURI[uri] ?? []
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

    public func documentSymbols(for url: URL) async -> [LSPDocumentSymbol] {
        let uri = LSPURI.fromFileURL(url)
        guard let doc = openDocuments[uri],
              let client = await activeClient(for: doc.language)
        else {
            return []
        }
        return (try? await client.documentSymbols(uri: uri)) ?? []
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
            await client.setDiagnosticsHandler { [weak self, weak client] params in
                guard let self, let client else { return }
                Task {
                    await self.handleDiagnostics(params, from: client, language: language)
                }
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
        diagnosticsByURI[uri] = params.diagnostics
        diagnosticsUpdateHandler?(uri, params.diagnostics)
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

        let hasOpenDocuments = openDocuments.values.contains { $0.language == language }
        guard hasOpenDocuments else { return }

        let attempts = restartCounts[language, default: 0]
        guard attempts < Self.maxRestartAttempts else { return }
        restartCounts[language] = attempts + 1

        guard let restartedClient = await ensureClient(for: language) else { return }

        let docsToReplay = openDocuments.filter { $0.value.language == language }
        for (uri, doc) in docsToReplay {
            try? await restartedClient.didOpen(
                uri: uri,
                languageID: Self.lspLanguageID(for: language),
                version: doc.version,
                text: doc.text
            )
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
