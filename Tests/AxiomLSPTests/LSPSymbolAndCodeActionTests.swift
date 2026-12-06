import AxiomCore
import AxiomLSP
import AxiomSyntax
import Foundation
import Synchronization
import XCTest

final class LSPSymbolAndCodeActionTests: XCTestCase {
    private static let sharedTempDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("axiom-lsp-symbol-tests-\(UUID().uuidString)")
    private static let compiledBinaryLock = Mutex<URL?>(nil)

    private var serverURL: URL!
    private var workspaceURL: URL!

    override class func tearDown() {
        try? FileManager.default.removeItem(at: sharedTempDir)
        super.tearDown()
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        serverURL = try Self.ensureCompiledMockServer()
        workspaceURL = Self.sharedTempDir.appendingPathComponent("ws-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspaceURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workspaceURL {
            try? FileManager.default.removeItem(at: workspaceURL)
        }
        try super.tearDownWithError()
    }

    func testInitializeAdvertisesSymbolAndCodeActionCapabilities() async throws {
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let fileURL = workspaceURL.appendingPathComponent("caps.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        let hover = try await client.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
        XCTAssertEqual(
            hover?.contents.value,
            "caps:docSym=true,wsSym=true,codeActionLiteral=true,isPreferred=true"
        )

        await client.stop()
    }

    func testDocumentSymbolsHierarchicalFlatteningAndFlatSymbolInformation() async throws {
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let hierarchicalURL = workspaceURL.appendingPathComponent("nested.swift")
        let hierarchicalSymbols = try await client.documentSymbols(uri: LSPURI.fromFileURL(hierarchicalURL))
        XCTAssertEqual(hierarchicalSymbols.count, 4)

        XCTAssertEqual(hierarchicalSymbols[0].name, "EditorBuffer")
        XCTAssertEqual(hierarchicalSymbols[0].kind, .struct)
        XCTAssertEqual(hierarchicalSymbols[0].kind.shortBadge, "struct")
        XCTAssertEqual(hierarchicalSymbols[0].detail, "Sendable")
        XCTAssertEqual(hierarchicalSymbols[0].depth, 0)
        XCTAssertNil(hierarchicalSymbols[0].containerName)
        XCTAssertEqual(hierarchicalSymbols[0].id, "EditorBuffer:0:7")

        XCTAssertEqual(hierarchicalSymbols[1].name, "insert")
        XCTAssertEqual(hierarchicalSymbols[1].kind, .method)
        XCTAssertEqual(hierarchicalSymbols[1].kind.shortBadge, "fn")
        XCTAssertEqual(hierarchicalSymbols[1].depth, 1)
        XCTAssertEqual(hierarchicalSymbols[1].containerName, "EditorBuffer")

        XCTAssertEqual(hierarchicalSymbols[2].name, "offset")
        XCTAssertEqual(hierarchicalSymbols[2].kind, .variable)
        XCTAssertEqual(hierarchicalSymbols[2].kind.shortBadge, "var")
        XCTAssertEqual(hierarchicalSymbols[2].depth, 2)
        XCTAssertEqual(hierarchicalSymbols[2].containerName, "insert")

        XCTAssertEqual(hierarchicalSymbols[3].name, "length")
        XCTAssertEqual(hierarchicalSymbols[3].kind, .property)
        XCTAssertEqual(hierarchicalSymbols[3].kind.shortBadge, "prop")
        XCTAssertEqual(hierarchicalSymbols[3].depth, 1)
        XCTAssertEqual(hierarchicalSymbols[3].containerName, "EditorBuffer")

        let flatURL = workspaceURL.appendingPathComponent("flat.swift")
        let flatSymbols = try await client.documentSymbols(uri: LSPURI.fromFileURL(flatURL))
        XCTAssertEqual(flatSymbols.count, 2)
        XCTAssertEqual(flatSymbols[0].name, "AppDelegate")
        XCTAssertEqual(flatSymbols[0].kind, .class)
        XCTAssertEqual(flatSymbols[0].depth, 0)
        XCTAssertNil(flatSymbols[0].containerName)
        XCTAssertEqual(flatSymbols[0].range, flatSymbols[0].selectionRange)

        XCTAssertEqual(flatSymbols[1].name, "launch")
        XCTAssertEqual(flatSymbols[1].kind, .function)
        XCTAssertEqual(flatSymbols[1].depth, 0)
        XCTAssertEqual(flatSymbols[1].containerName, "AppDelegate")

        let nullURL = workspaceURL.appendingPathComponent("empty.swift")
        let emptySymbols = try await client.documentSymbols(uri: LSPURI.fromFileURL(nullURL))
        XCTAssertTrue(emptySymbols.isEmpty)

        await client.stop()
    }

    func testWorkspaceSymbolsAcrossMultipleFilesAndManagerMerging() async throws {
        let toml = """
        [lsp]
        swift = "\(serverURL.path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)

        let fileURL = workspaceURL.appendingPathComponent("nested.swift")
        await manager.documentOpened(url: fileURL, language: .swift, text: "struct EditorBuffer {}")

        let docSymbols = await manager.documentSymbols(for: fileURL)
        XCTAssertEqual(docSymbols.count, 4)

        let workspaceSymbols = await manager.workspaceSymbols(query: "Buffer", in: workspaceURL)
        XCTAssertEqual(workspaceSymbols.count, 3)
        XCTAssertEqual(workspaceSymbols[0].uri, "file:///workspace/Sources/Alpha.swift")
        XCTAssertEqual(workspaceSymbols[0].name, "AlphaBuffer")
        XCTAssertEqual(workspaceSymbols[0].kind, .struct)
        XCTAssertEqual(workspaceSymbols[0].containerName, "Alpha")

        XCTAssertEqual(workspaceSymbols[1].uri, "file:///workspace/Sources/Beta.swift")
        XCTAssertEqual(workspaceSymbols[1].name, "BetaBuffer")
        XCTAssertEqual(workspaceSymbols[1].kind, .class)
        XCTAssertEqual(workspaceSymbols[1].range.start, LSPPosition(line: 12, character: 4))

        XCTAssertEqual(workspaceSymbols[2].uri, "file:///workspace/Sources/Gamma.swift")
        XCTAssertEqual(workspaceSymbols[2].name, "GammaProtocol")
        XCTAssertEqual(workspaceSymbols[2].kind, .interface)
        XCTAssertEqual(workspaceSymbols[2].kind.shortBadge, "proto")
        XCTAssertEqual(
            workspaceSymbols[2].range,
            LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 0))
        )

        let unrelatedURL = FileManager.default.temporaryDirectory.appendingPathComponent("other-ws")
        let unrelatedResults = await manager.workspaceSymbols(query: "Buffer", in: unrelatedURL)
        XCTAssertTrue(unrelatedResults.isEmpty)

        await manager.shutdownAll()
    }

    func testDocumentSymbolConsumersShareWorkAndDiscardEditedOrRestartedResults() async throws {
        let config = try AxiomConfig.load(fromTOML: "[lsp]\nswift = \"\(serverURL.path)\"")
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        defer { Task { await manager.shutdownAll() } }
        let fileURL = workspaceURL.appendingPathComponent("delayed.swift")
        await manager.documentOpened(url: fileURL, language: .swift, text: "let first = 1")

        @Sendable func serverCommand(_ line: Int) async -> String? {
            let response = try? await manager.hover(for: fileURL, position: LSPPosition(line: line, character: 0))
            return response?.contents.value
        }

        @Sendable func waitForStats(_ expected: String) async -> Bool {
            for _ in 0..<200 {
                if await serverCommand(2) == expected { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        let primaryFinished = Mutex(false)
        let primary = Task {
            let result = await manager.documentSymbols(for: fileURL, expectedVersion: 1)
            primaryFinished.withLock { $0 = true }
            return result
        }
        let receivedFirst = await waitForStats("requests=1,cancels=0")
        XCTAssertTrue(receivedFirst)

        let secondary = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 1) }
        let palette = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 1) }
        try await Task.sleep(for: .milliseconds(40))
        primary.cancel()
        for _ in 0..<100 where !primaryFinished.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(primaryFinished.withLock { $0 })
        let sharedStats = await serverCommand(3)
        XCTAssertEqual(sharedStats, "requests=1,cancels=0")
        let primaryResult = await primary.value
        let secondaryResult = await secondary.value
        let paletteResult = await palette.value
        XCTAssertTrue(primaryResult.isEmpty)
        XCTAssertEqual(secondaryResult.map(\.name), ["version-1"])
        XCTAssertEqual(paletteResult, secondaryResult)
        let cached = await manager.documentSymbols(for: fileURL, expectedVersion: 1)
        XCTAssertEqual(cached, secondaryResult)

        await manager.documentChanged(url: fileURL, text: "let second = 2")
        let finalWaiter = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 2) }
        let receivedSecond = await waitForStats("requests=2,cancels=0")
        XCTAssertTrue(receivedSecond)
        finalWaiter.cancel()
        let canceledOnWire = await waitForStats("requests=2,cancels=1")
        XCTAssertTrue(canceledOnWire)
        let canceledResult = await finalWaiter.value
        XCTAssertTrue(canceledResult.isEmpty)

        let editedInFlight = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 2) }
        let receivedRetry = await waitForStats("requests=3,cancels=1")
        XCTAssertTrue(receivedRetry)
        await manager.documentChanged(url: fileURL, text: "let third = 3")
        let canceledOnEdit = await waitForStats("requests=3,cancels=2")
        XCTAssertTrue(canceledOnEdit)
        let editedResult = await editedInFlight.value
        let stale = await manager.documentSymbols(for: fileURL, expectedVersion: 2)
        XCTAssertTrue(editedResult.isEmpty)
        XCTAssertTrue(stale.isEmpty)

        let latest = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 3) }
        let receivedThird = await waitForStats("requests=4,cancels=2")
        XCTAssertTrue(receivedThird)
        _ = await serverCommand(3)
        let latestResult = await latest.value
        XCTAssertEqual(latestResult.map(\.name), ["version-3"])

        _ = await serverCommand(4)
        let restarted = await waitForStats("requests=0,cancels=0")
        XCTAssertTrue(restarted)
        let afterRestart = Task { await manager.documentSymbols(for: fileURL, expectedVersion: 3) }
        let receivedAfterRestart = await waitForStats("requests=1,cancels=0")
        XCTAssertTrue(receivedAfterRestart)
        _ = await serverCommand(3)
        let restartedResult = await afterRestart.value
        XCTAssertEqual(restartedResult.map(\.name), ["version-3"])

        await manager.shutdownAll()
    }

    func testCodeActionsChangesDocumentChangesAndExecuteCommand() async throws {
        let toml = """
        [lsp]
        swift = "\(serverURL.path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)

        let fileURL = workspaceURL.appendingPathComponent("actions.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        await manager.documentOpened(url: fileURL, language: .swift, text: "let x = 1")

        let range = LSPRange(
            start: LSPPosition(line: 0, character: 4),
            end: LSPPosition(line: 0, character: 5)
        )
        let diagnostic = LSPDiagnostic(
            range: range,
            severity: .warning,
            source: "swiftc",
            message: "Immutable value 'x' was never used"
        )

        let actions = await manager.codeActions(for: fileURL, range: range, diagnostics: [diagnostic])
        XCTAssertEqual(actions.count, 3)

        let quickFix = actions[0]
        XCTAssertEqual(quickFix.title, "Replace 'x' with '_' (1 diagnostic)")
        XCTAssertEqual(quickFix.kind, "quickfix")
        XCTAssertTrue(quickFix.isPreferred)
        XCTAssertEqual(quickFix.edit?.changesByURI[uri]?.count, 1)
        XCTAssertEqual(quickFix.edit?.changesByURI[uri]?[0].newText, "_")
        XCTAssertNil(quickFix.commandIdentifier)

        let refactor = actions[1]
        XCTAssertEqual(refactor.title, "Extract Helper")
        XCTAssertEqual(refactor.kind, "refactor.extract")
        XCTAssertFalse(refactor.isPreferred)
        XCTAssertEqual(refactor.edit?.changesByURI[uri]?.count, 1)
        XCTAssertEqual(refactor.edit?.changesByURI[uri]?[0].newText, "helper()")
        XCTAssertEqual(refactor.commandIdentifier, "axiom.refactor.finish")
        XCTAssertEqual(refactor.commandArgumentsJSON, ["{\"target\":\"helper\"}", "42"])

        let legacyCommand = actions[2]
        XCTAssertEqual(legacyCommand.title, "Organize Imports")
        XCTAssertNil(legacyCommand.kind)
        XCTAssertFalse(legacyCommand.isPreferred)
        XCTAssertNil(legacyCommand.edit)
        XCTAssertEqual(legacyCommand.commandIdentifier, "axiom.source.organizeImports")
        XCTAssertEqual(legacyCommand.commandArgumentsJSON?.count, 1)
        let decodedLegacyArg = try legacyCommand.commandArgumentsJSON.flatMap { args in
            try JSONDecoder().decode(String.self, from: Data(args[0].utf8))
        }
        XCTAssertEqual(decodedLegacyArg, uri)

        await manager.executeCommand(
            for: fileURL,
            command: refactor.commandIdentifier ?? "",
            argumentsJSON: refactor.commandArgumentsJSON
        )

        let hover = try await manager.hover(for: fileURL, position: LSPPosition(line: 1, character: 0))
        XCTAssertEqual(
            hover?.contents.value,
            "lastCommand=axiom.refactor.finish;args=2;target=helper;count=42"
        )

        await manager.shutdownAll()
    }

    func testEnclosingChainAndChildSymbolsResolveNestedAndFlatHierarchies() {
        let outer = LSPDocumentSymbol(
            name: "Parser",
            kind: .struct,
            range: LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 20, character: 1)),
            selectionRange: LSPRange(start: LSPPosition(line: 0, character: 7), end: LSPPosition(line: 0, character: 13)),
            depth: 0
        )
        let inner = LSPDocumentSymbol(
            name: "parse",
            kind: .method,
            range: LSPRange(start: LSPPosition(line: 2, character: 4), end: LSPPosition(line: 10, character: 5)),
            selectionRange: LSPRange(start: LSPPosition(line: 2, character: 9), end: LSPPosition(line: 2, character: 14)),
            containerName: "Parser",
            depth: 1
        )
        let helper = LSPDocumentSymbol(
            name: "nextToken",
            kind: .function,
            range: LSPRange(start: LSPPosition(line: 4, character: 8), end: LSPPosition(line: 6, character: 9)),
            selectionRange: LSPRange(start: LSPPosition(line: 4, character: 13), end: LSPPosition(line: 4, character: 22)),
            containerName: "parse",
            depth: 2
        )
        let sibling = LSPDocumentSymbol(
            name: "reset",
            kind: .method,
            range: LSPRange(start: LSPPosition(line: 12, character: 4), end: LSPPosition(line: 15, character: 5)),
            selectionRange: LSPRange(start: LSPPosition(line: 12, character: 9), end: LSPPosition(line: 12, character: 14)),
            containerName: "Parser",
            depth: 1
        )

        let symbols = [outer, inner, helper, sibling]

        let nestedChain = LSPDocumentSymbol.enclosingChain(for: LSPPosition(line: 5, character: 10), in: symbols)
        XCTAssertEqual(nestedChain.map(\.name), ["Parser", "parse", "nextToken"])

        let memberChain = LSPDocumentSymbol.enclosingChain(for: LSPPosition(line: 13, character: 6), in: symbols)
        XCTAssertEqual(memberChain.map(\.name), ["Parser", "reset"])

        let outsideChain = LSPDocumentSymbol.enclosingChain(for: LSPPosition(line: 25, character: 0), in: symbols)
        XCTAssertTrue(outsideChain.isEmpty)

        XCTAssertEqual(LSPDocumentSymbol.childSymbols(of: nil, in: symbols).map(\.name), ["Parser"])
        XCTAssertEqual(LSPDocumentSymbol.childSymbols(of: outer, in: symbols).map(\.name), ["parse", "reset"])
        XCTAssertEqual(LSPDocumentSymbol.childSymbols(of: inner, in: symbols).map(\.name), ["nextToken"])
        XCTAssertTrue(LSPDocumentSymbol.childSymbols(of: sibling, in: symbols).isEmpty)
    }

    func testChildSymbolsSweepLineHandlesLargeFlatHierarchiesAndSharedEndRanges() {
        var flatSymbols: [LSPDocumentSymbol] = []
        flatSymbols.reserveCapacity(2_400)
        for group in 0..<400 {
            let base = group * 10
            let container = LSPDocumentSymbol(
                name: "Type\(group)",
                kind: .struct,
                range: LSPRange(start: LSPPosition(line: base, character: 0), end: LSPPosition(line: base + 8, character: 1)),
                selectionRange: LSPRange(start: LSPPosition(line: base, character: 7), end: LSPPosition(line: base, character: 12)),
                depth: 0
            )
            flatSymbols.append(container)
            for member in 0..<5 {
                let startLine = base + 1 + member
                let endLine = member == 4 ? base + 8 : startLine
                let endChar = member == 4 ? 1 : 10
                flatSymbols.append(LSPDocumentSymbol(
                    name: "member\(group)_\(member)",
                    kind: .method,
                    range: LSPRange(start: LSPPosition(line: startLine, character: 4), end: LSPPosition(line: endLine, character: endChar)),
                    selectionRange: LSPRange(start: LSPPosition(line: startLine, character: 9), end: LSPPosition(line: startLine, character: 15)),
                    depth: 0
                ))
            }
        }

        let topLevel = LSPDocumentSymbol.childSymbols(of: nil, in: flatSymbols)
        XCTAssertEqual(topLevel.count, 400)
        XCTAssertEqual(topLevel.first?.name, "Type0")
        XCTAssertEqual(topLevel.last?.name, "Type399")

        let children = LSPDocumentSymbol.childSymbols(of: flatSymbols[0], in: flatSymbols)
        XCTAssertEqual(children.map(\.name), ["member0_0", "member0_1", "member0_2", "member0_3", "member0_4"])
    }

    private static func ensureCompiledMockServer() throws -> URL {
        if let existing = compiledBinaryLock.withLock({ $0 }),
           FileManager.default.isExecutableFile(atPath: existing.path)
        {
            return existing
        }

        try FileManager.default.createDirectory(at: sharedTempDir, withIntermediateDirectories: true)
        let sourceURL = sharedTempDir.appendingPathComponent("mock-lsp-symbols-server.swift")
        let binaryURL = sharedTempDir.appendingPathComponent("mock-lsp-symbols-server")
        try Data(mockServerSource.utf8).write(to: sourceURL)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        process.arguments = ["-O", sourceURL.path, "-o", binaryURL.path]

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let output = String(data: stderrData, encoding: .utf8) ?? ""
            throw NSError(
                domain: "LSPSymbolAndCodeActionTests",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Failed to compile mock LSP server: \(output)"]
            )
        }

        compiledBinaryLock.withLock { $0 = binaryURL }
        return binaryURL
    }

    private static let mockServerSource = #"""
    import Darwin
    import Foundation

    func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    func sendMessage(_ object: [String: Any]) {
        guard let payload = try? JSONSerialization.data(withJSONObject: object) else { return }
        let header = Data("Content-Length: \(payload.count)\r\n\r\n".utf8)
        var frame = header
        frame.append(payload)
        writeAll(STDOUT_FILENO, frame)
    }

    func readExact(_ count: Int) -> Data? {
        var result = Data(count: count)
        var offset = 0
        while offset < count {
            let n = result.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(STDIN_FILENO, base.advanced(by: offset), count - offset)
            }
            if n > 0 {
                offset += n
            } else if n == 0 {
                return nil
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return result
    }

    func readMessage() -> [String: Any]? {
        var headerBytes = Data()
        let terminator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        while headerBytes.suffix(4) != terminator {
            var byte: UInt8 = 0
            let n = Darwin.read(STDIN_FILENO, &byte, 1)
            if n == 1 {
                headerBytes.append(byte)
            } else if n == 0 {
                return nil
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        guard let headerString = String(data: headerBytes, encoding: .utf8) else { return nil }
        var contentLength: Int?
        for line in headerString.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        guard let length = contentLength, let body = readExact(length) else { return nil }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    var advertisedDocSym = false
    var advertisedWsSym = false
    var advertisedCodeActionLiteral = false
    var advertisedIsPreferred = false
    var lastCommandSummary = "none"

    var documentVersion = 0
    var delayedRequests = 0
    var delayedCancellations = 0
    var delayedResponses: [Int: Int] = [:]

    while let message = readMessage() {
        let method = message["method"] as? String
        let id = message["id"]
        let params = message["params"] as? [String: Any]

        switch method {
        case "initialize":
            if let caps = params?["capabilities"] as? [String: Any] {
                if let textDoc = caps["textDocument"] as? [String: Any] {
                    if let docSym = textDoc["documentSymbol"] as? [String: Any],
                       let hierarchical = docSym["hierarchicalDocumentSymbolSupport"] as? Bool
                    {
                        advertisedDocSym = hierarchical
                    }
                    if let codeAction = textDoc["codeAction"] as? [String: Any] {
                        advertisedCodeActionLiteral = codeAction["codeActionLiteralSupport"] != nil
                        advertisedIsPreferred = (codeAction["isPreferredSupport"] as? Bool) == true
                    }
                }
                if let workspace = caps["workspace"] as? [String: Any] {
                    advertisedWsSym = workspace["symbol"] != nil
                }
            }

            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    "capabilities": [
                        "textDocumentSync": 1,
                        "hoverProvider": true,
                        "documentSymbolProvider": true,
                        "workspaceSymbolProvider": true,
                        "codeActionProvider": true,
                    ],
                ],
            ])

        case "textDocument/didOpen", "textDocument/didChange":
            let doc = params?["textDocument"] as? [String: Any]
            documentVersion = doc?["version"] as? Int ?? 0

        case "$/cancelRequest":
            if let requestID = params?["id"] as? Int, delayedResponses.removeValue(forKey: requestID) != nil {
                delayedCancellations += 1
            }

        case "textDocument/hover":
            let position = params?["position"] as? [String: Any]
            let line = position?["line"] as? Int ?? 0
            let text: String
            if line == 1 {
                text = lastCommandSummary
            } else if line == 2 || line == 3 {
                text = "requests=\(delayedRequests),cancels=\(delayedCancellations)"
                if line == 3 {
                    for (requestID, version) in delayedResponses {
                        let position = ["line": 0, "character": 0]
                        let range = ["start": position, "end": position]
                        sendMessage([
                            "jsonrpc": "2.0",
                            "id": requestID,
                            "result": [[
                                "name": "version-\(version)",
                                "kind": 13,
                                "range": range,
                                "selectionRange": range,
                            ]],
                        ])
                    }
                    delayedResponses.removeAll()
                }
            } else if line == 4 {
                Darwin._exit(1)
            } else {
                text = "caps:docSym=\(advertisedDocSym),wsSym=\(advertisedWsSym),codeActionLiteral=\(advertisedCodeActionLiteral),isPreferred=\(advertisedIsPreferred)"
            }
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    "contents": [
                        "kind": "plaintext",
                        "value": text,
                    ],
                ],
            ])

        case "textDocument/documentSymbol":
            let doc = params?["textDocument"] as? [String: Any]
            let uri = doc?["uri"] as? String ?? ""
            if uri.hasSuffix("delayed.swift"), let requestID = id as? Int {
                delayedRequests += 1
                delayedResponses[requestID] = documentVersion
            } else if uri.hasSuffix("nested.swift") {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        [
                            "name": "EditorBuffer",
                            "detail": "Sendable",
                            "kind": 23,
                            "range": [
                                "start": ["line": 0, "character": 0],
                                "end": ["line": 20, "character": 1],
                            ],
                            "selectionRange": [
                                "start": ["line": 0, "character": 7],
                                "end": ["line": 0, "character": 19],
                            ],
                            "children": [
                                [
                                    "name": "insert",
                                    "detail": "(String) -> Void",
                                    "kind": 6,
                                    "range": [
                                        "start": ["line": 2, "character": 4],
                                        "end": ["line": 8, "character": 5],
                                    ],
                                    "selectionRange": [
                                        "start": ["line": 2, "character": 9],
                                        "end": ["line": 2, "character": 15],
                                    ],
                                    "children": [
                                        [
                                            "name": "offset",
                                            "kind": 13,
                                            "range": [
                                                "start": ["line": 3, "character": 8],
                                                "end": ["line": 3, "character": 20],
                                            ],
                                            "selectionRange": [
                                                "start": ["line": 3, "character": 12],
                                                "end": ["line": 3, "character": 18],
                                            ],
                                        ],
                                    ],
                                ],
                                [
                                    "name": "length",
                                    "kind": 7,
                                    "range": [
                                        "start": ["line": 10, "character": 4],
                                        "end": ["line": 10, "character": 20],
                                    ],
                                    "selectionRange": [
                                        "start": ["line": 10, "character": 8],
                                        "end": ["line": 10, "character": 14],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ])
            } else if uri.hasSuffix("flat.swift") {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        [
                            "name": "AppDelegate",
                            "kind": 5,
                            "location": [
                                "uri": uri,
                                "range": [
                                    "start": ["line": 0, "character": 0],
                                    "end": ["line": 10, "character": 1],
                                ],
                            ],
                        ],
                        [
                            "name": "launch",
                            "kind": 12,
                            "containerName": "AppDelegate",
                            "location": [
                                "uri": uri,
                                "range": [
                                    "start": ["line": 2, "character": 4],
                                    "end": ["line": 4, "character": 5],
                                ],
                            ],
                        ],
                    ],
                ])
            } else {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": NSNull(),
                ])
            }

        case "workspace/symbol":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    [
                        "name": "BetaBuffer",
                        "kind": 5,
                        "location": [
                            "uri": "file:///workspace/Sources/Beta.swift",
                            "range": [
                                "start": ["line": 12, "character": 4],
                                "end": ["line": 12, "character": 14],
                            ],
                        ],
                    ],
                    [
                        "name": "AlphaBuffer",
                        "kind": 23,
                        "containerName": "Alpha",
                        "location": [
                            "uri": "file:///workspace/Sources/Alpha.swift",
                            "range": [
                                "start": ["line": 1, "character": 0],
                                "end": ["line": 1, "character": 11],
                            ],
                        ],
                    ],
                    [
                        "name": "GammaProtocol",
                        "kind": 11,
                        "location": [
                            "uri": "file:///workspace/Sources/Gamma.swift",
                        ],
                    ],
                ],
            ])

        case "textDocument/codeAction":
            let doc = params?["textDocument"] as? [String: Any]
            let uri = doc?["uri"] as? String ?? "file:///unknown.swift"
            let context = params?["context"] as? [String: Any]
            let diagnostics = context?["diagnostics"] as? [[String: Any]] ?? []

            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    [
                        "title": "Replace 'x' with '_' (\(diagnostics.count) diagnostic)",
                        "kind": "quickfix",
                        "isPreferred": true,
                        "edit": [
                            "changes": [
                                uri: [
                                    [
                                        "range": [
                                            "start": ["line": 0, "character": 4],
                                            "end": ["line": 0, "character": 5],
                                        ],
                                        "newText": "_",
                                    ],
                                ],
                            ],
                        ],
                    ],
                    [
                        "title": "Extract Helper",
                        "kind": "refactor.extract",
                        "isPreferred": false,
                        "edit": [
                            "documentChanges": [
                                [
                                    "kind": "create",
                                    "uri": "file:///workspace/Ignored.swift",
                                ],
                                [
                                    "textDocument": [
                                        "uri": uri,
                                        "version": 1,
                                    ],
                                    "edits": [
                                        [
                                            "range": [
                                                "start": ["line": 0, "character": 8],
                                                "end": ["line": 0, "character": 9],
                                            ],
                                            "newText": "helper()",
                                        ],
                                    ],
                                ],
                            ],
                        ],
                        "command": [
                            "title": "Finish Extract",
                            "command": "axiom.refactor.finish",
                            "arguments": [
                                ["target": "helper"],
                                42,
                            ],
                        ],
                    ],
                    [
                        "title": "Organize Imports",
                        "command": "axiom.source.organizeImports",
                        "arguments": [uri],
                    ],
                ],
            ])

        case "workspace/executeCommand":
            let cmd = params?["command"] as? String ?? ""
            let args = params?["arguments"] as? [Any] ?? []
            let target = (args.first as? [String: Any])?["target"] as? String ?? ""
            let count = (args.count > 1 ? args[1] as? Int : nil) ?? -1
            lastCommandSummary = "lastCommand=\(cmd);args=\(args.count);target=\(target);count=\(count)"
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": NSNull(),
            ])

        case "shutdown":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": NSNull(),
            ])

        case "exit":
            Darwin._exit(0)

        default:
            break
        }
    }
    """#
}
