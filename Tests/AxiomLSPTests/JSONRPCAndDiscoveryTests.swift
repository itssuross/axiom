import AxiomCore
import AxiomLSP
import AxiomSyntax
import Foundation
import XCTest

final class JSONRPCAndDiscoveryTests: XCTestCase {
    func testJSONRPCFramerRoundTripMessages() throws {
        let request = JSONRPCMessage.request(
            id: .int(1),
            method: "textDocument/hover",
            params: .object([
                "position": .object(["line": .int(3), "character": .int(12)]),
                "active": .bool(true),
                "ratio": .double(1.5),
            ])
        )
        let notification = JSONRPCMessage.notification(
            method: "initialized",
            params: .object([:])
        )
        let nullResultResponse = JSONRPCMessage.response(
            id: .string("req-2"),
            result: .null
        )
        let errorResponse = JSONRPCMessage.errorResponse(
            id: .int(3),
            error: JSONRPCError(
                code: -32601,
                message: "Method not found",
                data: .array([.string("unknown")])
            )
        )

        var buffer = JSONRPCStreamBuffer()
        for message in [request, notification, nullResultResponse, errorResponse] {
            buffer.append(try JSONRPCFramer.encode(message))
        }

        XCTAssertEqual(try buffer.nextMessage(), request)
        XCTAssertEqual(try buffer.nextMessage(), notification)
        let decodedNull = try buffer.nextMessage()
        XCTAssertEqual(decodedNull, nullResultResponse)
        XCTAssertEqual(decodedNull?.result, .null)
        XCTAssertEqual(try buffer.nextMessage(), errorResponse)
        XCTAssertNil(try buffer.nextMessage())
        XCTAssertEqual(buffer.bufferedByteCount, 0)
    }

    func testJSONRPCStreamBufferTrickleOneByteAtATime() throws {
        let message = JSONRPCMessage.request(
            id: .int(42),
            method: "textDocument/completion",
            params: .object(["triggerCharacter": .string(".")])
        )
        let frame = try JSONRPCFramer.encode(message)

        var buffer = JSONRPCStreamBuffer()
        var decoded: JSONRPCMessage?
        for (index, byte) in frame.enumerated() {
            buffer.append(Data([byte]))
            let next = try buffer.nextMessage()
            if index < frame.count - 1 {
                XCTAssertNil(next)
            } else {
                decoded = next
            }
        }

        XCTAssertEqual(decoded, message)
        XCTAssertEqual(buffer.bufferedByteCount, 0)
    }

    func testJSONRPCStreamBufferCoalescedFramesAndCaseInsensitiveHeader() throws {
        let firstBody = Data(#"{"jsonrpc":"2.0","method":"exit"}"#.utf8)
        let secondBody = Data(#"{"jsonrpc":"2.0","id":7,"result":{"ok":true}}"#.utf8)

        var combined = Data("content-length: \(firstBody.count)\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n".utf8)
        combined.append(firstBody)
        combined.append(Data("CONTENT-LENGTH: \(secondBody.count)\r\n\r\n".utf8))
        combined.append(secondBody)
        combined.append(Data("Content-Length: 99".utf8))

        var buffer = JSONRPCStreamBuffer()
        buffer.append(combined)

        let first = try buffer.nextMessage()
        XCTAssertEqual(first, .notification(method: "exit"))

        let second = try buffer.nextMessage()
        XCTAssertEqual(second, .response(id: .int(7), result: .object(["ok": .bool(true)])))

        XCTAssertNil(try buffer.nextMessage())
        XCTAssertEqual(buffer.bufferedByteCount, "Content-Length: 99".utf8.count)
    }

    func testJSONRPCFramerMultibyteUTF8ByteCount() throws {
        let text = "Hello 🌍 日本語 café"
        let message = JSONRPCMessage.notification(
            method: "window/logMessage",
            params: .object(["message": .string(text)])
        )
        let frame = try JSONRPCFramer.encode(message)
        let frameString = try XCTUnwrap(String(data: frame, encoding: .utf8))
        let parts = frameString.components(separatedBy: "\r\n\r\n")
        XCTAssertEqual(parts.count, 2)

        let bodyBytes = Data(parts[1].utf8)
        XCTAssertGreaterThan(bodyBytes.count, parts[1].count)
        XCTAssertEqual(parts[0], "Content-Length: \(bodyBytes.count)")

        var buffer = JSONRPCStreamBuffer()
        buffer.append(frame)
        let decoded = try buffer.nextMessage()
        XCTAssertEqual(decoded, message)
        XCTAssertEqual(decoded?.params?["message"]?.stringValue, text)
    }

    func testJSONRPCFramingErrors() {
        var invalidHeaderBuffer = JSONRPCStreamBuffer()
        invalidHeaderBuffer.append(Data("MalformedHeaderWithoutColon\r\n\r\n{}".utf8))
        XCTAssertThrowsError(try invalidHeaderBuffer.nextMessage()) { error in
            XCTAssertEqual(error as? JSONRPCFramingError, .invalidHeader)
        }

        var missingLengthBuffer = JSONRPCStreamBuffer()
        missingLengthBuffer.append(Data("Content-Type: application/json\r\n\r\n{}".utf8))
        XCTAssertThrowsError(try missingLengthBuffer.nextMessage()) { error in
            XCTAssertEqual(error as? JSONRPCFramingError, .missingContentLength)
        }

        var invalidLengthBuffer = JSONRPCStreamBuffer()
        invalidLengthBuffer.append(Data("Content-Length: -5\r\n\r\n{}".utf8))
        XCTAssertThrowsError(try invalidLengthBuffer.nextMessage()) { error in
            XCTAssertEqual(error as? JSONRPCFramingError, .invalidContentLength)
        }

        var invalidUTF8Buffer = JSONRPCStreamBuffer()
        invalidUTF8Buffer.append(Data([0xFF, 0xFE, 0x0D, 0x0A, 0x0D, 0x0A]))
        XCTAssertThrowsError(try invalidUTF8Buffer.nextMessage()) { error in
            XCTAssertEqual(error as? JSONRPCFramingError, .invalidUTF8)
        }
    }

    func testPublishDiagnosticsAndCompletionDecoding() throws {
        let diagnosticsJSON = Data(#"""
        {
          "uri": "file:///tmp/main.swift",
          "version": 4,
          "diagnostics": [
            {
              "range": {
                "start": { "line": 10, "character": 4 },
                "end": { "line": 10, "character": 12 }
              },
              "severity": 1,
              "code": "E001",
              "source": "sourcekit-lsp",
              "message": "Cannot find 'foo' in scope"
            }
          ]
        }
        """#.utf8)

        let decodedDiagnostics = try JSONDecoder().decode(PublishDiagnosticsParams.self, from: diagnosticsJSON)
        XCTAssertEqual(decodedDiagnostics.uri, "file:///tmp/main.swift")
        XCTAssertEqual(decodedDiagnostics.version, 4)
        XCTAssertEqual(decodedDiagnostics.diagnostics.count, 1)
        XCTAssertEqual(decodedDiagnostics.diagnostics[0].severity, .error)
        XCTAssertEqual(decodedDiagnostics.diagnostics[0].code, .string("E001"))
        XCTAssertEqual(decodedDiagnostics.diagnostics[0].source, "sourcekit-lsp")

        let reencoded = try JSONEncoder().encode(decodedDiagnostics)
        XCTAssertEqual(try JSONDecoder().decode(PublishDiagnosticsParams.self, from: reencoded), decodedDiagnostics)

        let completionListJSON = Data(#"""
        {
          "isIncomplete": true,
          "items": [
            {
              "label": "append",
              "kind": 2,
              "detail": "mutating func append(_ newElement: Element)",
              "insertText": "append(",
              "filterText": "append",
              "sortText": "0001"
            }
          ]
        }
        """#.utf8)
        let list = try JSONDecoder().decode(LSPCompletionList.self, from: completionListJSON)
        XCTAssertTrue(list.isIncomplete)
        XCTAssertEqual(list.items.count, 1)
        XCTAssertEqual(list.items[0].kind, .method)
        XCTAssertEqual(list.items[0].insertText, "append(")

        let completionArrayJSON = Data(#"""
        [
          { "label": "String", "kind": 22 }
        ]
        """#.utf8)
        let items = try JSONDecoder().decode([LSPCompletionItem].self, from: completionArrayJSON)
        XCTAssertEqual(items, [LSPCompletionItem(label: "String", kind: .struct)])
    }

    func testLSPHoverDecodingVariants() throws {
        let markupJSON = Data(#"""
        {
          "contents": { "kind": "markdown", "value": "**Int**" },
          "range": { "start": { "line": 0, "character": 0 }, "end": { "line": 0, "character": 3 } }
        }
        """#.utf8)
        let markupHover = try JSONDecoder().decode(LSPHover.self, from: markupJSON)
        XCTAssertEqual(markupHover.contents, LSPMarkupContent(kind: "markdown", value: "**Int**"))
        XCTAssertEqual(
            markupHover.range,
            LSPRange(start: LSPPosition(line: 0, character: 0), end: LSPPosition(line: 0, character: 3))
        )

        let plainStringJSON = Data(#"{ "contents": "Plain hover doc" }"#.utf8)
        let plainHover = try JSONDecoder().decode(LSPHover.self, from: plainStringJSON)
        XCTAssertEqual(plainHover.contents.value, "Plain hover doc")
        XCTAssertNil(plainHover.range)

        let arrayMarkedStringJSON = Data(#"""
        {
          "contents": [
            { "language": "swift", "value": "let x: Int" },
            "An integer constant."
          ]
        }
        """#.utf8)
        let arrayHover = try JSONDecoder().decode(LSPHover.self, from: arrayMarkedStringJSON)
        XCTAssertEqual(arrayHover.contents.kind, "markdown")
        XCTAssertEqual(arrayHover.contents.value, "```swift\nlet x: Int\n```\n\nAn integer constant.")
    }

    func testLSPServerCapabilitiesDecoding() throws {
        let intSyncJSON = Data(#"""
        {
          "textDocumentSync": 2,
          "completionProvider": { "triggerCharacters": [".", ":"], "resolveProvider": true },
          "hoverProvider": true,
          "definitionProvider": { "workDoneProgress": true }
        }
        """#.utf8)
        let intCapabilities = try JSONDecoder().decode(LSPServerCapabilities.self, from: intSyncJSON)
        XCTAssertEqual(intCapabilities.textDocumentSync, .incremental)
        XCTAssertEqual(
            intCapabilities.completionProvider,
            LSPCompletionOptions(triggerCharacters: [".", ":"], resolveProvider: true)
        )
        XCTAssertTrue(intCapabilities.hoverProvider)
        XCTAssertTrue(intCapabilities.definitionProvider)

        let objectSyncJSON = Data(#"""
        {
          "textDocumentSync": { "openClose": true, "change": 1 },
          "hoverProvider": { "workDoneProgress": false },
          "definitionProvider": false
        }
        """#.utf8)
        let objCapabilities = try JSONDecoder().decode(LSPServerCapabilities.self, from: objectSyncJSON)
        XCTAssertEqual(objCapabilities.textDocumentSync, .full)
        XCTAssertNil(objCapabilities.completionProvider)
        XCTAssertTrue(objCapabilities.hoverProvider)
        XCTAssertFalse(objCapabilities.definitionProvider)
    }

    func testLSPURIConversion() {
        let fileURL = URL(fileURLWithPath: "/tmp/My Project/hello world.swift")
        let uri = LSPURI.fromFileURL(fileURL)
        XCTAssertEqual(uri, "file:///tmp/My%20Project/hello%20world.swift")
        XCTAssertEqual(LSPURI.toFileURL(uri)?.path, "/tmp/My Project/hello world.swift")
        XCTAssertNil(LSPURI.toFileURL("https://example.com/file.swift"))
    }

    func testLSPServerDiscoveryConfigOverridesAndValidation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("axiom-lsp-discovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customSwiftLSP = tempDir.appendingPathComponent("custom-sourcekit-lsp")
        try makeExecutable(at: customSwiftLSP)

        let customClangd = tempDir.appendingPathComponent("custom-clangd")
        try makeExecutable(at: customClangd)

        let nonExecutable = tempDir.appendingPathComponent("not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: nonExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExecutable.path)

        let toml = """
        [lsp]
        swift = ["\(customSwiftLSP.path)", "--log-level", "error"]
        c = "\(customClangd.path)"
        rust = "\(nonExecutable.path)"
        cpp = "\(tempDir.appendingPathComponent("missing-binary").path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)

        let swiftSpec = LSPServerDiscovery.discover(for: .swift, config: config, environment: [:])
        XCTAssertEqual(
            swiftSpec,
            LSPServerSpec(
                language: .swift,
                executableURL: customSwiftLSP.standardizedFileURL,
                arguments: ["--log-level", "error"]
            )
        )

        let cSpec = LSPServerDiscovery.discover(for: .c, config: config, environment: [:])
        XCTAssertEqual(
            cSpec,
            LSPServerSpec(
                language: .c,
                executableURL: customClangd.standardizedFileURL,
                arguments: []
            )
        )

        XCTAssertNil(LSPServerDiscovery.discover(for: .rust, config: config, environment: [:]))
        XCTAssertNil(LSPServerDiscovery.discover(for: .cpp, config: config, environment: [:]))
        XCTAssertNil(LSPServerDiscovery.discover(for: .markdown, config: config, environment: [:]))
    }

    func testLSPServerDiscoveryCustomPATHAndCargoFallback() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("axiom-lsp-path-\(UUID().uuidString)")
        let binDir = tempDir.appendingPathComponent("bin")
        let fakeHome = tempDir.appendingPathComponent("home")
        let cargoBinDir = fakeHome.appendingPathComponent(".cargo/bin")

        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cargoBinDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pathRustAnalyzer = binDir.appendingPathComponent("rust-analyzer")
        try makeExecutable(at: pathRustAnalyzer)

        let pathSpec = LSPServerDiscovery.discover(
            for: .rust,
            config: .default,
            environment: ["PATH": binDir.path, "HOME": fakeHome.path]
        )
        XCTAssertEqual(
            pathSpec,
            LSPServerSpec(language: .rust, executableURL: pathRustAnalyzer.standardizedFileURL)
        )

        let cargoRustAnalyzer = cargoBinDir.appendingPathComponent("rust-analyzer")
        try makeExecutable(at: cargoRustAnalyzer)

        let cargoSpec = LSPServerDiscovery.discover(
            for: .rust,
            config: .default,
            environment: ["PATH": "", "HOME": fakeHome.path]
        )
        XCTAssertEqual(
            cargoSpec,
            LSPServerSpec(language: .rust, executableURL: cargoRustAnalyzer.standardizedFileURL)
        )
    }

    private func makeExecutable(at url: URL) throws {
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
