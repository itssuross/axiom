import AxiomCore
@testable import AxiomLSP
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

    func testSignatureAndInlayRequestsDecodeAndCancel() async throws {
        let log = workspaceURL.appending(path: "inlay-request-log")
        let spec = LSPServerSpec(language: .swift, executableURL: serverURL, arguments: ["--inlay-log", log.path])
        let client = LSPClient(spec: spec)
        try await client.start(rootURL: workspaceURL)
        defer { Task { await client.stop() } }
        let uri = LSPURI.fromFileURL(workspaceURL.appending(path: "call.swift"))
        let position = LSPPosition(line: 0, character: 2)
        let signature = try await client.signatureHelp(uri: uri, position: position, trigger: "(")
        XCTAssertEqual(signature?.signatures.first?.parameters?.first?.label, .offsets(2, 8))
        let unsupported = try await client.signatureHelp(uri: uri, position: position, trigger: "x")
        XCTAssertNil(unsupported)

        let hints = try await client.inlayHints(uri: uri, range: LSPRange(start: position, end: position))
        XCTAssertEqual(hints.first?.label, "value: ")
        XCTAssertEqual(hints.first?.kind, .parameter)
        XCTAssertEqual(hints.first?.paddingLeft, true)
        let pending = Task {
            try await client.inlayHints(uri: uri, range: LSPRange(start: position, end: LSPPosition(line: 1, character: 0)))
        }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: log.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.path))
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Expected request cancellation")
        } catch is CancellationError {}
        for _ in 0..<200 {
            if (try? String(contentsOf: log, encoding: .utf8))?.contains("cancelled") == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "pending\ncancelled\n")
    }

    func testSemanticRequestsUseFullDeltaAndRange() async throws {
        let uri = LSPURI.fromFileURL(workspaceURL.appending(path: "tokens.swift"))
        let position = LSPPosition(line: 0, character: 0)
        let range = LSPRange(start: position, end: LSPPosition(line: 1, character: 0))
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer { Task { await client.stop() } }
        let initial = try await client.semanticTokens(uri: uri, range: range)
        XCTAssertEqual(initial?.data, [0, 0, 1, 0, 0])
        XCTAssertEqual(initial?.isFull, true)
        let delta = try await client.semanticTokens(uri: uri, range: range)
        XCTAssertEqual(delta?.data, [0, 0, 2, 0, 0])

        let rangeClient = LSPClient(spec: LSPServerSpec(
            language: .swift, executableURL: serverURL, arguments: ["--range-only"]
        ))
        try await rangeClient.start(rootURL: workspaceURL)
        defer { Task { await rangeClient.stop() } }
        let ranged = try await rangeClient.semanticTokens(uri: uri, range: range)
        XCTAssertEqual(ranged?.data, [0, 1, 1, 0, 0])
        XCTAssertEqual(ranged?.isFull, false)
    }

    func testSemanticTokensDecodeUTF16BoundariesAndRejectStaleVersion() async throws {
        let rope = Rope("a😀Type\r\n   call\n")
        let tokens = LSPSemanticTokenDecoder.decode(
            [0, 1, 1, 0, 0, 0, 2, 4, 0, 0, 1, 3, 4, 1, 0],
            legend: ["class", "method"], rope: rope
        )
        XCTAssertEqual(tokens[0], [SyntaxToken(byteRange: 5..<9, kind: .type)])
        XCTAssertEqual(tokens[1], [SyntaxToken(byteRange: 3..<7, kind: .function)])

        let config = AxiomConfig(lspServers: ["swift": [serverURL.path]])
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        let url = workspaceURL.appending(path: "tokens.swift")
        await manager.documentOpened(url: url, language: .swift, text: rope.toString())
        await manager.documentChanged(url: url, text: rope.toString() + " ")
        let zero = LSPPosition(line: 0, character: 0)
        let range = LSPRange(start: zero, end: zero)
        let stale = await manager.semanticTokens(for: url, version: 1, range: range, rope: rope)
        XCTAssertNil(stale)
        let current = await manager.semanticTokens(for: url, version: 2, range: range, rope: rope)
        XCTAssertEqual(current?.tokens[0], [SyntaxToken(byteRange: 0..<1, kind: .type)])
        await manager.shutdownAll()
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

    func testCancelledRequestsAndDelayedShutdownReleaseContinuations() async throws {
        let spec = LSPServerSpec(
            language: .swift,
            executableURL: serverURL,
            arguments: ["--delay-shutdown-ms", "1500", "--delay-hover-ms", "1500"]
        )
        let client = LSPClient(spec: spec)
        try await client.start(rootURL: workspaceURL)

        let fileURL = workspaceURL.appendingPathComponent("cancel.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        try await client.didOpen(uri: uri, languageID: "swift", version: 1, text: "let a = 1")

        let hoverClock = ContinuousClock()
        let hoverStart = hoverClock.now
        let hoverTask = Task {
            try await client.hover(uri: uri, position: LSPPosition(line: 77, character: 0))
        }
        try await Task.sleep(for: .milliseconds(50))
        hoverTask.cancel()

        do {
            _ = try await hoverTask.value
            XCTFail("Expected cancelled hover task to throw CancellationError")
        } catch is CancellationError {
            // Expected
        }
        let hoverElapsed = hoverStart.duration(to: hoverClock.now)
        XCTAssertLessThan(hoverElapsed, .milliseconds(800))

        let shortCancelTask = Task {
            try await client.hover(uri: uri, position: LSPPosition(line: 78, character: 0))
        }
        try await Task.sleep(for: .milliseconds(20))
        shortCancelTask.cancel()
        _ = try? await shortCancelTask.value
        try await Task.sleep(for: .milliseconds(200))

        let normalHover = try await client.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
        XCTAssertNotNil(normalHover)

        let stopStart = hoverClock.now
        await client.stop()
        let stopElapsed = stopStart.duration(to: hoverClock.now)
        XCTAssertLessThan(stopElapsed, .seconds(1))
    }

    func testStopMeetsDeadlineWhenServerStdinIsFull() async throws {
        let stalled = workspaceURL.appending(path: "stdin-stalled")
        let client = LSPClient(spec: LSPServerSpec(
            language: .swift, executableURL: serverURL, arguments: ["--stall-stdin", stalled.path]
        ))
        try await client.start(rootURL: workspaceURL)

        let clock = ContinuousClock()
        let readinessDeadline = clock.now.advanced(by: .seconds(2))
        while !FileManager.default.fileExists(atPath: stalled.path), clock.now < readinessDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stalled.path))

        let uri = LSPURI.fromFileURL(workspaceURL.appending(path: "blocked.swift"))
        let text = String(repeating: "x", count: 2 * 1024 * 1024)
        let blockedWrite = Task { try await client.didChange(uri: uri, version: 2, text: text) }
        try await Task.sleep(for: .milliseconds(100))

        let start = clock.now
        await client.stop()
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(1))
        switch await blockedWrite.result {
        case .failure: break
        case .success: XCTFail("The stalled change should fail when the server is terminated")
        }
    }

    func testDocumentSyncOptionsControlOpenCloseAndSaveOnTheWire() async throws {
        let cases: [(options: String, expected: [String], savedText: String?)] = [
            (#"{"openClose":false,"change":0,"save":{"includeText":false}}"#, ["didSave"], nil),
            (#"{"openClose":true,"save":false}"#, ["didOpen", "didClose"], nil),
            (#"{"openClose":true,"save":true}"#, ["didOpen", "didSave", "didClose"], nil),
            (#"{"save":{"includeText":true}}"#, ["didSave"], "saved text"),
            ("{}", [], nil),
            ("0", [], nil),
            ("1", ["didOpen", "didChange", "didSave", "didClose"], nil),
        ]
        for (index, scenario) in cases.enumerated() {
            let wireLog = workspaceURL.appending(path: "sync-wire-\(index).jsonl")
            let client = LSPClient(spec: LSPServerSpec(
                language: .swift, executableURL: serverURL,
                arguments: ["--sync-options", scenario.options, "--record-documents", wireLog.path]
            ))
            try await client.start(rootURL: workspaceURL)
            let uri = LSPURI.fromFileURL(workspaceURL.appending(path: "sync.swift"))
            try await client.didOpen(uri: uri, languageID: "swift", version: 1, text: "original")
            try await client.didChange(uri: uri, version: 2, text: "changed")
            try await client.didSave(uri: uri, text: "saved text")
            try await client.didClose(uri: uri)
            _ = try await client.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
            await client.stop()

            let wireText = (try? String(contentsOf: wireLog, encoding: .utf8)) ?? ""
            let messages = try wireText.split(separator: "\n").map { line in
                try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            }
            XCTAssertEqual(messages.compactMap { $0["method"] as? String }, scenario.expected.map { "textDocument/" + $0 })
            if let save = messages.first(where: { $0["method"] as? String == "textDocument/didSave" }) {
                let params = try XCTUnwrap(save["params"] as? [String: Any])
                XCTAssertEqual((params["textDocument"] as? [String: String])?["uri"], uri)
                XCTAssertEqual(params["text"] as? String, scenario.savedText)
                XCTAssertEqual(Set(params.keys), scenario.savedText == nil ? ["textDocument"] : ["textDocument", "text"])
            }
        }
    }

    func testDocumentSyncModesIncrementalUTF16AndNone() async throws {
        let incrementalLog = workspaceURL.appendingPathComponent("incremental-changes.jsonl")
        let incrementalClient = LSPClient(
            spec: LSPServerSpec(
                language: .swift,
                executableURL: serverURL,
                arguments: ["--sync-mode", "2", "--record-changes", incrementalLog.path]
            )
        )
        try await incrementalClient.start(rootURL: workspaceURL)
        defer {
            Task { await incrementalClient.stop() }
        }

        let capabilities = await incrementalClient.capabilities
        XCTAssertEqual(capabilities?.textDocumentSync, .incremental)

        let fileURL = workspaceURL.appendingPathComponent("sync.swift")
        let uri = LSPURI.fromFileURL(fileURL)

        let states = [
            "abc",
            "abcd",
            "😀ab",
            "😀a!b",
            "😀a!\nline2",
            "😀a!\r\nline2",
            "😀a!\nline2",
            "😀a!\r\nline2",
            "😀a!\rX\nline2",
            "😀a!\rX\nend",
        ]
        try await incrementalClient.didOpen(uri: uri, languageID: "swift", version: 1, text: states[0])
        for index in 1..<states.count {
            try await incrementalClient.didChange(uri: uri, version: index + 1, text: states[index])
        }
        _ = try await incrementalClient.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
        await incrementalClient.stop()

        let rawLog = try String(contentsOf: incrementalLog, encoding: .utf8)
        let lines = rawLog.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, states.count - 1)

        var reconstructed = states[0]
        for (idx, line) in lines.enumerated() {
            let obj = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            )
            let changes = try XCTUnwrap(obj["contentChanges"] as? [[String: Any]])
            XCTAssertEqual(changes.count, 1)
            let rangeDict = try XCTUnwrap(changes[0]["range"] as? [String: Any])
            let startDict = try XCTUnwrap(rangeDict["start"] as? [String: Any])
            let endDict = try XCTUnwrap(rangeDict["end"] as? [String: Any])
            let replacement = try XCTUnwrap(changes[0]["text"] as? String)

            let range = LSPRange(
                start: LSPPosition(
                    line: try XCTUnwrap(startDict["line"] as? Int),
                    character: try XCTUnwrap(startDict["character"] as? Int)
                ),
                end: LSPPosition(
                    line: try XCTUnwrap(endDict["line"] as? Int),
                    character: try XCTUnwrap(endDict["character"] as? Int)
                )
            )

            if idx == 0 {
                XCTAssertEqual(range.start, LSPPosition(line: 0, character: 3))
                XCTAssertEqual(range.end, LSPPosition(line: 0, character: 3))
                XCTAssertEqual(replacement, "d")
            } else if idx == 2 {
                XCTAssertEqual(range.start, LSPPosition(line: 0, character: 3))
                XCTAssertEqual(range.end, LSPPosition(line: 0, character: 3))
                XCTAssertEqual(replacement, "!")
            } else if idx == 5 || idx == 7 {
                XCTAssertEqual(range.start, LSPPosition(line: 0, character: 4))
                XCTAssertEqual(range.end, LSPPosition(line: 1, character: 0))
                XCTAssertEqual(replacement, idx == 5 ? "\n" : "\rX\n")
            } else if idx == 8 {
                XCTAssertEqual(range.start, LSPPosition(line: 2, character: 0))
            }

            reconstructed = applyUTF16RangeEdit(range, replacement: replacement, to: reconstructed)
            XCTAssertEqual(reconstructed, states[idx + 1])
        }

        let noneLog = workspaceURL.appendingPathComponent("none-changes.jsonl")
        let noneClient = LSPClient(
            spec: LSPServerSpec(
                language: .swift,
                executableURL: serverURL,
                arguments: ["--sync-mode", "0", "--record-changes", noneLog.path]
            )
        )
        try await noneClient.start(rootURL: workspaceURL)
        let noneCapabilities = await noneClient.capabilities
        XCTAssertEqual(noneCapabilities?.textDocumentSync, LSPTextDocumentSyncKind.none)
        try await noneClient.didOpen(uri: uri, languageID: "swift", version: 1, text: "abc")
        try await noneClient.didChange(uri: uri, version: 2, text: "abcd")
        _ = try await noneClient.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
        await noneClient.stop()

        XCTAssertFalse(FileManager.default.fileExists(atPath: noneLog.path))
    }

    func testShutdownDuringInitializeStopsOldProcessAndStartsFreshOnNextOpen() async throws {
        let signalFile = workspaceURL.appendingPathComponent("init-seen.txt")
        let startLogFile = workspaceURL.appendingPathComponent("starts.log")
        let toml = """
        [lsp]
        swift = [
          "\(serverURL.path)",
          "--init-signal-file", "\(signalFile.path)",
          "--delay-init-ms", "800",
          "--start-log-file", "\(startLogFile.path)"
        ]
        """
        let config = try AxiomConfig.load(fromTOML: toml)
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)

        let firstFile = workspaceURL.appendingPathComponent("first.swift")
        let openTask = Task {
            await manager.documentOpened(url: firstFile, language: .swift, text: "let a = 1")
        }

        var sawInit = false
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: signalFile.path) {
                sawInit = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(sawInit)

        await manager.shutdownAll()
        await openTask.value

        let registeredAfterShutdown = await manager.registeredClient(for: .swift)
        XCTAssertNil(registeredAfterShutdown)

        let secondFile = workspaceURL.appendingPathComponent("second.swift")
        await manager.documentOpened(url: secondFile, language: .swift, text: "let b = 2")
        let hover = try await manager.hover(for: secondFile, position: LSPPosition(line: 0, character: 0))
        XCTAssertNotNil(hover)

        let startEntries = try String(contentsOf: startLogFile, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(startEntries.count, 2)

        await manager.shutdownAll()
    }

    func testDiagnosticsNormalizeFileURISpellingOnLookupAndClose() async throws {
        let toml = """
        [lsp]
        swift = ["\(serverURL.path)", "--lowercase-diag-uri"]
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

        let fileURL = workspaceURL.appendingPathComponent("café file.swift")
        let canonicalURI = LSPURI.fromFileURL(fileURL)
        await manager.documentOpened(url: fileURL, language: .swift, text: "let x = ERROR")

        let update = try await waitForDiagnostic(
            in: stream,
            matching: { $0.0 == canonicalURI && $0.1.count == 1 },
            timeoutSeconds: 5
        )
        XCTAssertEqual(update.1.count, 1)

        let stored = await manager.diagnostics(for: fileURL)
        XCTAssertEqual(stored.count, 1)

        await manager.documentClosed(url: fileURL)
        let cleared = await manager.diagnostics(for: fileURL)
        XCTAssertTrue(cleared.isEmpty)

        await manager.shutdownAll()
    }

    func testDiagnosticsDiscardOlderDocumentVersionsAndAcceptCurrentVersion() async throws {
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

        let fileURL = workspaceURL.appendingPathComponent("versioned.swift")
        let uri = LSPURI.fromFileURL(fileURL)

        await manager.documentOpened(url: fileURL, language: .swift, text: "let x = 1")
        _ = try await waitForDiagnostic(in: stream, matching: { $0.0 == uri }, timeoutSeconds: 5)

        await manager.documentChanged(url: fileURL, text: "PUBLISH_STALE_V1")
        _ = try await manager.hover(for: fileURL, position: LSPPosition(line: 0, character: 0))
        try await Task.sleep(for: .milliseconds(50))

        let afterStale = await manager.diagnostics(for: fileURL)
        XCTAssertTrue(afterStale.isEmpty)

        await manager.documentChanged(url: fileURL, text: "PUBLISH_CURRENT_VERSION")
        let fresh = try await waitForDiagnostic(
            in: stream,
            matching: { $0.0 == uri && $0.1.first?.message == "versioned:v3" },
            timeoutSeconds: 5
        )
        XCTAssertEqual(fresh.1.count, 1)
        let stored = await manager.diagnostics(for: fileURL)
        XCTAssertEqual(stored.first?.message, "versioned:v3")

        await manager.shutdownAll()
    }

    func testSameVersionDiagnosticsAndClearArePublishedInWireOrder() async throws {
        let config = try AxiomConfig.load(fromTOML: "[lsp]\nswift = \"\(serverURL.path)\"")
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        defer { Task { await manager.shutdownAll() } }

        let fileURL = workspaceURL.appending(path: "ordered.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        let received = Mutex<[[String]]>([])
        let (updates, continuation) = AsyncStream<[String]>.makeStream()
        defer { continuation.finish() }
        await manager.setDiagnosticsUpdateHandler { updatedURI, diagnostics in
            guard updatedURI == uri else { return }
            let messages = diagnostics.map(\.message)
            received.withLock { $0.append(messages) }
            continuation.yield(messages)
        }

        await manager.documentOpened(url: fileURL, language: .swift, text: "ERROR")
        _ = try await nextElement(from: updates, timeoutSeconds: 5)
        await manager.documentChanged(url: fileURL, text: "PUBLISH_AND_CLEAR")
        _ = try await manager.hover(for: fileURL, position: LSPPosition(line: 0, character: 0))

        XCTAssertEqual(received.withLock { $0 }, [["open:v1:ERROR"], ["transient:v2"], []])
        let stored = await manager.diagnostics(for: fileURL)
        XCTAssertTrue(stored.isEmpty)
    }

    func testDiagnosticsFromClosedGenerationStayClearedAfterReopen() async throws {
        let config = try AxiomConfig.load(fromTOML: "[lsp]\nswift = \"\(serverURL.path)\"")
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        defer { Task { await manager.shutdownAll() } }

        let received = Mutex<[String]>([])
        let (stream, continuation) = AsyncStream<String>.makeStream()
        await manager.setDiagnosticsUpdateHandler { _, diagnostics in
            for diagnostic in diagnostics {
                received.withLock { $0.append(diagnostic.message) }
                continuation.yield(diagnostic.message)
            }
        }
        defer { continuation.finish() }

        let fileURL = workspaceURL.appending(path: "reopen.swift")
        await manager.documentOpened(url: fileURL, language: .swift, text: "ERROR")
        _ = try await waitForDiagnostic(in: stream, matching: { $0.hasPrefix("open:") }, timeoutSeconds: 5)
        await manager.documentChanged(url: fileURL, text: "HOLD_DIAGNOSTICS")
        let firstVersion = await manager.documentVersion(for: fileURL)
        XCTAssertEqual(firstVersion, 2)
        await manager.documentClosed(url: fileURL)
        await manager.documentOpened(url: fileURL, language: .swift, text: "REOPEN_DELAYED")
        let reopenedVersion = await manager.documentVersion(for: fileURL)
        XCTAssertEqual(reopenedVersion, 3)

        await manager.documentChanged(url: fileURL, text: "PUBLISH_CURRENT_VERSION")
        _ = try await waitForDiagnostic(in: stream, matching: { $0 == "versioned:v4" }, timeoutSeconds: 5)
        let diagnostics = await manager.diagnostics(for: fileURL)
        XCTAssertEqual(diagnostics.map(\.message), ["versioned:v4"])
        XCTAssertFalse(received.withLock { $0.contains("closed generation") })
        await manager.shutdownAll()
    }

    func testRegisteredClientDeallocatesAfterShutdownAndAfterServerExit() async throws {
        let toml = """
        [lsp]
        swift = "\(serverURL.path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)

        let managerForShutdown = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        let fileURL = workspaceURL.appendingPathComponent("lifecycle.swift")
        await managerForShutdown.documentOpened(url: fileURL, language: .swift, text: "let ok = 1")
        _ = try await managerForShutdown.hover(for: fileURL, position: LSPPosition(line: 0, character: 0))

        weak let weakShutdownClient = await captureWeakClient(from: managerForShutdown)
        XCTAssertNotNil(weakShutdownClient)

        await managerForShutdown.shutdownAll()
        for _ in 0..<50 where weakShutdownClient != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(weakShutdownClient)

        let managerForExit = LSPWorkspaceManager(rootURL: workspaceURL, config: config)
        await managerForExit.documentOpened(url: fileURL, language: .swift, text: "REPLAY start")
        _ = try await managerForExit.hover(for: fileURL, position: LSPPosition(line: 0, character: 0))

        weak let weakExitedClient = await captureWeakClient(from: managerForExit)
        XCTAssertNotNil(weakExitedClient)

        await managerForExit.documentChanged(url: fileURL, text: "REPLAY TRIGGER_CRASH")
        for _ in 0..<100 where weakExitedClient != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(weakExitedClient)

        await managerForExit.shutdownAll()
    }

    private func captureWeakClient(from manager: LSPWorkspaceManager) async -> LSPClient? {
        await manager.registeredClient(for: .swift)
    }

    private func applyUTF16RangeEdit(
        _ range: LSPRange,
        replacement: String,
        to text: String
    ) -> String {
        func utf16Offset(for position: LSPPosition, in value: String) -> String.UTF16View.Index {
            var line = 0
            var col = 0
            var index = value.utf16.startIndex
            while index < value.utf16.endIndex {
                if line == position.line && col == position.character {
                    return index
                }
                let unit = value.utf16[index]
                index = value.utf16.index(after: index)
                if unit == 0x0D {
                    if index < value.utf16.endIndex, value.utf16[index] == 0x0A {
                        index = value.utf16.index(after: index)
                    }
                    line += 1
                    col = 0
                } else if unit == 0x0A {
                    line += 1
                    col = 0
                } else {
                    col += 1
                }
            }
            return index
        }

        let start = utf16Offset(for: range.start, in: text)
        let end = utf16Offset(for: range.end, in: text)
        let prefix = String(text.utf16[..<start]) ?? ""
        let suffix = String(text.utf16[end...]) ?? ""
        return prefix + replacement + suffix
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

    func publishDiagnostics(uri: String, message: String?, severity: Int = 1, version: Int? = nil) {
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
        var params: [String: Any] = [
            "uri": uri,
            "diagnostics": diagnostics,
        ]
        if let version {
            params["version"] = version
        }
        sendMessage([
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": params,
        ])
    }

    func lowercasePercentEscapes(_ value: String) -> String {
        let chars = Array(value)
        var out = ""
        var idx = 0
        while idx < chars.count {
            if chars[idx] == "%", idx + 2 < chars.count {
                out.append("%")
                out.append(String(chars[idx + 1]).lowercased())
                out.append(String(chars[idx + 2]).lowercased())
                idx += 3
            } else {
                out.append(chars[idx])
                idx += 1
            }
        }
        return out
    }

    func appendLine(_ line: String, to path: String) {
        let data = Data((line + "\n").utf8)
        if FileManager.default.fileExists(atPath: path),
           let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path))
        {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    let args = Array(CommandLine.arguments.dropFirst())
    func argValue(_ flag: String) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }
    let syncModeOverride = argValue("--sync-mode").flatMap(Int.init)
    let syncOptions = argValue("--sync-options").flatMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed)
    }
    let recordDocuments = argValue("--record-documents")
    let stalled = argValue("--stall-stdin")
    let recordChangesPath = argValue("--record-changes")
    let delayShutdownMs = argValue("--delay-shutdown-ms").flatMap(Int.init) ?? 0
    let delayHoverMs = argValue("--delay-hover-ms").flatMap(Int.init) ?? 0
    let initSignalFile = argValue("--init-signal-file")
    let delayInitMs = argValue("--delay-init-ms").flatMap(Int.init) ?? 0
    let startLogFile = argValue("--start-log-file")
    let lowercaseDiagURI = args.contains("--lowercase-diag-uri")

    if let startLogFile {
        appendLine("start", to: startLogFile)
    }

    writeAll(STDERR_FILENO, Data("mock-lsp-server started\n".utf8))

    var ackedProgress = false
    var ackedConfig = false
    var pendingInlayID: Int?
    var heldDiagnostics: [String: Int] = [:]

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

        if let recordDocuments, method?.hasPrefix("textDocument/did") == true,
           let payload = try? JSONSerialization.data(withJSONObject: message),
           let line = String(data: payload, encoding: .utf8)
        {
            appendLine(line, to: recordDocuments)
        }

        switch method {
        case "initialize":
            if let initSignalFile {
                let firstStart = !FileManager.default.fileExists(atPath: initSignalFile)
                if firstStart {
                    try? Data("ready".utf8).write(to: URL(fileURLWithPath: initSignalFile))
                    if delayInitMs > 0 {
                        usleep(useconds_t(delayInitMs * 1000))
                    }
                }
            }
            let syncCapability: Any = syncModeOverride.map { $0 as Any }
                ?? syncOptions ?? ["openClose": true, "change": 1]
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 0,
                "result": [
                    "capabilities": [
                        "textDocumentSync": syncCapability,
                        "completionProvider": ["triggerCharacters": ["."], "resolveProvider": false],
                        "signatureHelpProvider": ["triggerCharacters": ["("]],
                        "inlayHintProvider": ["resolveProvider": false],
                        "semanticTokensProvider": [
                            "legend": ["tokenTypes": ["class"], "tokenModifiers": []],
                            "range": true,
                            "full": args.contains("--range-only") ? false as Any : ["delta": true] as Any,
                        ],
                        "hoverProvider": true,
                        "definitionProvider": ["workDoneProgress": true],
                    ],
                ],
            ])

        case "initialized":
            if let stalled {
                try? Data().write(to: URL(fileURLWithPath: stalled))
                sleep(3)
                continue
            }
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
                let diagURI = lowercaseDiagURI ? lowercasePercentEscapes(uri) : uri
                if text == "REOPEN_DELAYED", let held = heldDiagnostics.removeValue(forKey: uri) {
                    publishDiagnostics(uri: uri, message: "closed generation", version: held)
                } else if text.contains("ERROR") || text.contains("REPLAY") {
                    publishDiagnostics(uri: diagURI, message: "open:v\(version):\(text)", severity: 1)
                } else {
                    publishDiagnostics(uri: diagURI, message: nil)
                }
            }

        case "textDocument/didClose":
            if let doc = params?["textDocument"] as? [String: Any], let uri = doc["uri"] as? String,
               let held = heldDiagnostics[uri]
            {
                publishDiagnostics(uri: uri, message: "closed generation", version: held)
            }

        case "textDocument/didChange":
            if let recordChangesPath,
               let params,
               let payload = try? JSONSerialization.data(withJSONObject: params),
               let line = String(data: payload, encoding: .utf8)
            {
                appendLine(line, to: recordChangesPath)
            }
            if let doc = params?["textDocument"] as? [String: Any],
               let uri = doc["uri"] as? String,
               let version = doc["version"] as? Int,
               let changes = params?["contentChanges"] as? [[String: Any]],
               let text = changes.first?["text"] as? String
            {
                let diagURI = lowercaseDiagURI ? lowercasePercentEscapes(uri) : uri
                if text.contains("TRIGGER_CRASH") {
                    Darwin._exit(42)
                }
                if text == "HOLD_DIAGNOSTICS" {
                    heldDiagnostics[uri] = version
                } else if text.contains("PUBLISH_STALE_V1") {
                    publishDiagnostics(uri: diagURI, message: "stale:v1", severity: 1, version: 1)
                } else if text == "PUBLISH_AND_CLEAR" {
                    publishDiagnostics(uri: diagURI, message: "transient:v\(version)", version: version)
                    publishDiagnostics(uri: diagURI, message: nil, version: version)
                } else if text.contains("PUBLISH_CURRENT_VERSION") {
                    publishDiagnostics(uri: diagURI, message: "versioned:v\(version)", severity: 1, version: version)
                } else if text.contains("ERROR") {
                    publishDiagnostics(uri: diagURI, message: "change:v\(version):\(text)", severity: 1)
                } else {
                    publishDiagnostics(uri: diagURI, message: nil)
                }
            }

        case "textDocument/signatureHelp":
            sendMessage(["jsonrpc": "2.0", "id": id ?? 0, "result": [
                "signatures": [["label": "f(value: Int)", "parameters": [["label": [2, 8]]]]],
                "activeParameter": 0,
            ]])
        case "textDocument/inlayHint":
            let range = params?["range"] as? [String: Any]
            let end = range?["end"] as? [String: Int]
            if end?["line"] == 1, let log = argValue("--inlay-log") {
                pendingInlayID = id as? Int
                appendLine("pending", to: log)
            } else {
                sendMessage(["jsonrpc": "2.0", "id": id ?? 0, "result": [[
                    "position": ["line": 0, "character": 2],
                    "label": [["value": "value"], ["value": ": "]],
                    "kind": 2,
                    "paddingLeft": true,
                ]]])
            }
        case "$/cancelRequest":
            if let pendingInlayID, params?["id"] as? Int == pendingInlayID, let log = argValue("--inlay-log") {
                appendLine("cancelled", to: log)
            }
        case "textDocument/semanticTokens/full":
            sendMessage(["jsonrpc": "2.0", "id": id ?? 0, "result": ["resultId": "initial", "data": [0, 0, 1, 0, 0]]])
        case "textDocument/semanticTokens/full/delta":
            let data = params?["previousResultId"] as? String == "initial" ? [2] : [9]
            sendMessage(["jsonrpc": "2.0", "id": id ?? 0, "result": [
                "resultId": "updated", "edits": [["start": 2, "deleteCount": 1, "data": data]],
            ]])
        case "textDocument/semanticTokens/range":
            sendMessage(["jsonrpc": "2.0", "id": id ?? 0, "result": ["data": [0, 1, 1, 0, 0]]])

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
            if line == 77, delayHoverMs > 0 {
                let reqID = id ?? 0
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delayHoverMs)) {
                    sendMessage([
                        "jsonrpc": "2.0",
                        "id": reqID,
                        "result": [
                            "contents": [
                                "kind": "plaintext",
                                "value": "delayed-hover",
                            ],
                        ],
                    ])
                }
            } else if line == 78 {
                let reqID = id ?? 0
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(80)) {
                    sendMessage([
                        "jsonrpc": "2.0",
                        "id": reqID,
                        "result": [
                            "contents": [
                                "kind": "plaintext",
                                "value": "late-hover",
                            ],
                        ],
                    ])
                }
            } else if line == 99 {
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
            if delayShutdownMs > 0 {
                usleep(useconds_t(delayShutdownMs * 1000))
            }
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
