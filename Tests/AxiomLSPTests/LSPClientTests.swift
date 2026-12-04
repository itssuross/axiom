import AxiomCore
import AxiomLSP
import AxiomSyntax
import Foundation
import Synchronization
import XCTest

final class LSPClientTests: XCTestCase {
    private static let sharedTempDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("axiom-lsp-client-tests-\(UUID().uuidString)")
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

    func testInitializeHandshakeAndCapabilities() async throws {
        let spec = LSPServerSpec(language: .swift, executableURL: serverURL)
        let client = LSPClient(spec: spec)

        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let capabilities = await client.capabilities
        XCTAssertEqual(capabilities?.textDocumentSync, .full)
        XCTAssertEqual(
            capabilities?.completionProvider,
            LSPCompletionOptions(triggerCharacters: ["."], resolveProvider: false)
        )
        XCTAssertEqual(capabilities?.hoverProvider, true)
        XCTAssertEqual(capabilities?.definitionProvider, true)

        await client.stop()
        let cleared = await client.capabilities
        XCTAssertNil(cleared)
    }

    func testDidOpenAndDidChangePublishDiagnostics() async throws {
        let spec = LSPServerSpec(language: .swift, executableURL: serverURL)
        let client = LSPClient(spec: spec)

        let (stream, continuation) = AsyncStream<PublishDiagnosticsParams>.makeStream()
        await client.setDiagnosticsHandler { params in
            continuation.yield(params)
        }

        try await client.start(rootURL: workspaceURL)
        defer {
            continuation.finish()
            Task { await client.stop() }
        }

        let fileURL = workspaceURL.appendingPathComponent("main.swift")
        let uri = LSPURI.fromFileURL(fileURL)

        try await client.didOpen(uri: uri, languageID: "swift", version: 1, text: "let x = ERROR")
        let first = try await nextElement(from: stream, timeoutSeconds: 5)
        XCTAssertEqual(first.uri, uri)
        XCTAssertEqual(first.diagnostics.count, 1)
        XCTAssertEqual(first.diagnostics[0].severity, .error)
        XCTAssertEqual(first.diagnostics[0].message, "open:v1:let x = ERROR")

        try await client.didChange(uri: uri, version: 2, text: "let x = 42")
        let second = try await nextElement(from: stream, timeoutSeconds: 5)
        XCTAssertEqual(second.uri, uri)
        XCTAssertTrue(second.diagnostics.isEmpty)

        try await client.didSave(uri: uri, text: "let x = 42")
        try await client.didClose(uri: uri)
        await client.stop()
    }

    func testCompletionHoverAndDefinitionRoundTrips() async throws {
        let spec = LSPServerSpec(language: .swift, executableURL: serverURL)
        let client = LSPClient(spec: spec)

        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let fileURL = workspaceURL.appendingPathComponent("app.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        try await client.didOpen(uri: uri, languageID: "swift", version: 1, text: "print(1)")

        let completions = try await client.completion(uri: uri, position: LSPPosition(line: 0, character: 3))
        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(completions[0].label, "print")
        XCTAssertEqual(completions[0].kind, .function)
        XCTAssertEqual(completions[1].label, "println")

        let hover = try await client.hover(uri: uri, position: LSPPosition(line: 0, character: 2))
        XCTAssertEqual(hover?.contents.kind, "markdown")
        XCTAssertEqual(hover?.contents.value, "```swift\nfunc print(_ items: Any...)\n```")
        XCTAssertEqual(
            hover?.range,
            LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 5))
        )

        let linkDefinitions = try await client.definition(uri: uri, position: LSPPosition(line: 0, character: 0))
        XCTAssertEqual(linkDefinitions.count, 1)
        XCTAssertEqual(linkDefinitions[0].uri, uri)
        XCTAssertEqual(
            linkDefinitions[0].range,
            LSPRange(start: LSPPosition(line: 10, character: 2), end: LSPPosition(line: 10, character: 7))
        )

        let singleDefinitions = try await client.definition(uri: uri, position: LSPPosition(line: 1, character: 0))
        XCTAssertEqual(singleDefinitions.count, 1)
        XCTAssertEqual(singleDefinitions[0].range.start, LSPPosition(line: 3, character: 0))

        let nullDefinitions = try await client.definition(uri: uri, position: LSPPosition(line: 2, character: 0))
        XCTAssertTrue(nullDefinitions.isEmpty)

        await client.stop()
    }

    func testServerToClientRequestsAreAnswered() async throws {
        let spec = LSPServerSpec(language: .swift, executableURL: serverURL)
        let client = LSPClient(spec: spec)

        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let fileURL = workspaceURL.appendingPathComponent("requests.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        try await client.didOpen(uri: uri, languageID: "swift", version: 1, text: "let ok = true")

        // Poll briefly until the mock server has processed both server-to-client replies.
        var ackSummary = ""
        for _ in 0..<25 {
            if let hover = try await client.hover(uri: uri, position: LSPPosition(line: 99, character: 0)) {
                ackSummary = hover.contents.value
                if ackSummary == "acked:progress=true,config=true" {
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(ackSummary, "acked:progress=true,config=true")
        await client.stop()
    }

    func testWorkspaceManagerCrashRecoveryReplaysDidOpen() async throws {
        let toml = """
        [lsp]
        swift = "\(serverURL.path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)

        let (stream, continuation) = AsyncStream<(String, [LSPDiagnostic])>.makeStream()
        await manager.setDiagnosticsUpdateHandler { uri, diagnostics in
            continuation.yield((uri, diagnostics))
        }
        defer {
            continuation.finish()
        }

        let fileURL = workspaceURL.appendingPathComponent("recovery.swift")
        let uri = LSPURI.fromFileURL(fileURL)

        await manager.documentOpened(url: fileURL, language: .swift, text: "REPLAY initial")
        let initialUpdate = try await waitForDiagnostic(
            in: stream,
            matching: { $0.0 == uri && $0.1.first?.message == "open:v1:REPLAY initial" },
            timeoutSeconds: 5
        )
        XCTAssertEqual(initialUpdate.1.count, 1)

        // Triggers an unexpected exit(42) in the mock server on didChange; manager must restart and replay didOpen.
        await manager.documentChanged(url: fileURL, text: "REPLAY TRIGGER_CRASH")

        let replayedUpdate = try await waitForDiagnostic(
            in: stream,
            matching: { $0.0 == uri && $0.1.first?.message == "open:v2:REPLAY TRIGGER_CRASH" },
            timeoutSeconds: 5
        )
        XCTAssertEqual(replayedUpdate.1.count, 1)

        let cachedDiagnostics = await manager.diagnostics(for: fileURL)
        XCTAssertEqual(cachedDiagnostics.first?.message, "open:v2:REPLAY TRIGGER_CRASH")

        let hoverAfterRestart = try await manager.hover(for: fileURL, position: LSPPosition(line: 0, character: 0))
        XCTAssertNotNil(hoverAfterRestart)

        await manager.documentClosed(url: fileURL)
        let afterClose = await manager.diagnostics(for: fileURL)
        XCTAssertTrue(afterClose.isEmpty)

        await manager.shutdownAll()
    }

    private func nextElement<T: Sendable>(
        from stream: AsyncStream<T>,
        timeoutSeconds: UInt64
    ) async throws -> T {
        try await waitForDiagnostic(in: stream, matching: { _ in true }, timeoutSeconds: timeoutSeconds)
    }

    private func waitForDiagnostic<T: Sendable>(
        in stream: AsyncStream<T>,
        matching predicate: @escaping @Sendable (T) -> Bool,
        timeoutSeconds: UInt64
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                for await value in stream {
                    if predicate(value) {
                        return value
                    }
                }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                throw NSError(
                    domain: "LSPClientTests",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for LSP event"]
                )
            }
            defer { group.cancelAll() }
            guard let matched = try await group.next() else {
                throw CancellationError()
            }
            return matched
        }
    }

    private static func ensureCompiledMockServer() throws -> URL {
        if let existing = compiledBinaryLock.withLock({ $0 }),
           FileManager.default.isExecutableFile(atPath: existing.path)
        {
            return existing
        }

        try FileManager.default.createDirectory(at: sharedTempDir, withIntermediateDirectories: true)
        let sourceURL = sharedTempDir.appendingPathComponent("mock-lsp-server.swift")
        let binaryURL = sharedTempDir.appendingPathComponent("mock-lsp-server")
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
                domain: "LSPClientTests",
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

    func publishDiagnostics(uri: String, message: String?, severity: Int = 1) {
        var diagnostics: [[String: Any]] = []
        if let message {
            diagnostics.append([
                "range": [
                    "start": ["line": 0, "character": 0],
                    "end": ["line": 0, "character": 5],
                ],
                "severity": severity,
                "source": "mock-lsp",
                "message": message,
            ])
        }
        sendMessage([
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": [
                "uri": uri,
                "diagnostics": diagnostics,
            ],
        ])
    }

    writeAll(STDERR_FILENO, Data("mock-lsp-server started\n".utf8))

    var ackedProgress = false
    var ackedConfig = false

    while let message = readMessage() {
        let method = message["method"] as? String
        let id = message["id"]
        let params = message["params"] as? [String: Any]

        if method == nil, let responseID = id as? String {
            if responseID == "srv-progress-1", message["result"] is NSNull {
                ackedProgress = true
            } else if responseID == "srv-config-2",
                      let arr = message["result"] as? [Any],
                      arr.count == 2
            {
                ackedConfig = true
            }
            continue
        }

        switch method {
        case "initialize":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    "capabilities": [
                        "textDocumentSync": ["openClose": true, "change": 1],
                        "completionProvider": ["triggerCharacters": ["."], "resolveProvider": false],
                        "hoverProvider": true,
                        "definitionProvider": ["workDoneProgress": true],
                    ],
                ],
            ])

        case "initialized":
            sendMessage([
                "jsonrpc": "2.0",
                "id": "srv-progress-1",
                "method": "window/workDoneProgress/create",
                "params": ["token": "indexing"],
            ])
            sendMessage([
                "jsonrpc": "2.0",
                "id": "srv-config-2",
                "method": "workspace/configuration",
                "params": [
                    "items": [
                        ["section": "axiom"],
                        ["section": "swift"],
                    ],
                ],
            ])

        case "textDocument/didOpen":
            if let doc = params?["textDocument"] as? [String: Any],
               let uri = doc["uri"] as? String,
               let version = doc["version"] as? Int,
               let text = doc["text"] as? String
            {
                if text.contains("ERROR") || text.contains("REPLAY") {
                    publishDiagnostics(uri: uri, message: "open:v\(version):\(text)", severity: 1)
                } else {
                    publishDiagnostics(uri: uri, message: nil)
                }
            }

        case "textDocument/didChange":
            if let doc = params?["textDocument"] as? [String: Any],
               let uri = doc["uri"] as? String,
               let version = doc["version"] as? Int,
               let changes = params?["contentChanges"] as? [[String: Any]],
               let text = changes.first?["text"] as? String
            {
                if text.contains("TRIGGER_CRASH") {
                    Darwin._exit(42)
                }
                if text.contains("ERROR") {
                    publishDiagnostics(uri: uri, message: "change:v\(version):\(text)", severity: 1)
                } else {
                    publishDiagnostics(uri: uri, message: nil)
                }
            }

        case "textDocument/completion":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    "isIncomplete": false,
                    "items": [
                        ["label": "print", "kind": 3, "detail": "func print(_ items: Any...)"],
                        ["label": "println", "kind": 3],
                    ],
                ],
            ])

        case "textDocument/hover":
            let position = params?["position"] as? [String: Any]
            let line = position?["line"] as? Int ?? 0
            if line == 99 {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        "contents": [
                            "kind": "plaintext",
                            "value": "acked:progress=\(ackedProgress),config=\(ackedConfig)",
                        ],
                    ],
                ])
            } else {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        "contents": [
                            "kind": "markdown",
                            "value": "```swift\nfunc print(_ items: Any...)\n```",
                        ],
                        "range": [
                            "start": ["line": 0, "character": 0],
                            "end": ["line": 0, "character": 5],
                        ],
                    ],
                ])
            }

        case "textDocument/definition":
            let doc = params?["textDocument"] as? [String: Any]
            let uri = doc?["uri"] as? String ?? "file:///unknown.swift"
            let position = params?["position"] as? [String: Any]
            let line = position?["line"] as? Int ?? 0
            if line == 0 {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        [
                            "targetUri": uri,
                            "targetRange": [
                                "start": ["line": 10, "character": 0],
                                "end": ["line": 12, "character": 1],
                            ],
                            "targetSelectionRange": [
                                "start": ["line": 10, "character": 2],
                                "end": ["line": 10, "character": 7],
                            ],
                        ],
                    ],
                ])
            } else if line == 1 {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 0,
                    "result": [
                        "uri": uri,
                        "range": [
                            "start": ["line": 3, "character": 0],
                            "end": ["line": 3, "character": 8],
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
