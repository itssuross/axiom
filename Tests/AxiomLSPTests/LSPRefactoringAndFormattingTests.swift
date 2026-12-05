import AxiomCore
import AxiomLSP
import AxiomSyntax
import Foundation
import Synchronization
import XCTest

final class LSPRefactoringAndFormattingTests: XCTestCase {
    private static let sharedTempDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("axiom-lsp-refactor-tests-\(UUID().uuidString)")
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

    func testInitializeAdvertisesRefactoringAndFormattingCapabilities() async throws {
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let uri = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("caps.swift"))
        let hover = try await client.hover(uri: uri, position: LSPPosition(line: 0, character: 0))
        XCTAssertEqual(
            hover?.contents.value,
            "caps:references=true,renamePrepare=true,formatting=true"
        )

        await client.stop()
    }

    func testReferencesLocationsLocationLinksAndNull() async throws {
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let standardURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("refs.swift"))
        let withDecl = try await client.references(
            uri: standardURI,
            line: 4,
            character: 8,
            includeDeclaration: true
        )
        XCTAssertEqual(withDecl.count, 2)
        XCTAssertEqual(withDecl[0].uri, "file:///workspace/Sources/Alpha.swift")
        XCTAssertEqual(withDecl[0].range.start, LSPPosition(line: 4, character: 8))
        XCTAssertEqual(withDecl[0].id, "file:///workspace/Sources/Alpha.swift:4:8")
        XCTAssertEqual(withDecl[1].uri, "file:///workspace/Sources/Beta.swift")
        XCTAssertEqual(withDecl[1].range.start, LSPPosition(line: 12, character: 14))

        let withoutDecl = try await client.references(
            uri: standardURI,
            line: 4,
            character: 8,
            includeDeclaration: false
        )
        XCTAssertEqual(withoutDecl.count, 1)
        XCTAssertEqual(withoutDecl[0].uri, "file:///workspace/Sources/Beta.swift")

        let linksURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("links.swift"))
        let links = try await client.references(uri: linksURI, line: 1, character: 2)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].uri, "file:///workspace/Sources/Target.swift")
        XCTAssertEqual(links[0].range.start, LSPPosition(line: 7, character: 4))
        XCTAssertEqual(links[0].range.end, LSPPosition(line: 7, character: 12))

        let emptyURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("empty.swift"))
        let empty = try await client.references(uri: emptyURI, line: 0, character: 0)
        XCTAssertTrue(empty.isEmpty)

        await client.stop()
    }

    func testPrepareRenamePlaceholderBareRangeAndNull() async throws {
        let client = LSPClient(spec: LSPServerSpec(language: .swift, executableURL: serverURL))
        try await client.start(rootURL: workspaceURL)
        defer {
            Task { await client.stop() }
        }

        let placeholderURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("placeholder.swift"))
        let withPlaceholder = try await client.prepareRename(uri: placeholderURI, line: 3, character: 6)
        XCTAssertEqual(
            withPlaceholder,
            LSPPrepareRenameResult(
                range: LSPRange(
                    start: LSPPosition(line: 3, character: 4),
                    end: LSPPosition(line: 3, character: 12)
                ),
                placeholder: "oldToken"
            )
        )

        let bareRangeURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("barerange.swift"))
        let bareRange = try await client.prepareRename(uri: bareRangeURI, line: 8, character: 2)
        XCTAssertEqual(
            bareRange,
            LSPPrepareRenameResult(
                range: LSPRange(
                    start: LSPPosition(line: 8, character: 0),
                    end: LSPPosition(line: 8, character: 7)
                ),
                placeholder: nil
            )
        )

        let nullURI = LSPURI.fromFileURL(workspaceURL.appendingPathComponent("empty.swift"))
        let none = try await client.prepareRename(uri: nullURI, line: 0, character: 0)
        XCTAssertNil(none)

        await client.stop()
    }

    func testRenameMultiFileWorkspaceEditAndFormattingViaManager() async throws {
        let toml = """
        [lsp]
        swift = "\(serverURL.path)"
        """
        let config = try AxiomConfig.load(fromTOML: toml)
        let manager = LSPWorkspaceManager(rootURL: workspaceURL, config: config)

        let fileURL = workspaceURL.appendingPathComponent("multi.swift")
        await manager.documentOpened(url: fileURL, language: .swift, text: "let oldName = 1\n")

        let refs = await manager.references(for: fileURL, line: 0, character: 4, includeDeclaration: true)
        XCTAssertEqual(refs.count, 2)

        let prepared = await manager.prepareRename(for: fileURL, line: 0, character: 4)
        XCTAssertEqual(prepared?.placeholder, "oldName")

        let workspaceEdit = await manager.rename(for: fileURL, line: 0, character: 4, newName: "newName")
        XCTAssertNotNil(workspaceEdit)
        XCTAssertEqual(workspaceEdit?.changesByURI.count, 2)

        let alphaEdits = workspaceEdit?.changesByURI["file:///workspace/Sources/Alpha.swift"]
        XCTAssertEqual(alphaEdits?.count, 1)
        XCTAssertEqual(alphaEdits?[0].newText, "newName")
        XCTAssertEqual(alphaEdits?[0].range.start, LSPPosition(line: 0, character: 4))

        let betaEdits = workspaceEdit?.changesByURI["file:///workspace/Sources/Beta.swift"]
        XCTAssertEqual(betaEdits?.count, 1)
        XCTAssertEqual(betaEdits?[0].newText, "newName")
        XCTAssertEqual(betaEdits?[0].range.start, LSPPosition(line: 5, character: 10))

        let formatEdits = await manager.formatDocument(for: fileURL, tabSize: 2, insertSpaces: false)
        XCTAssertEqual(formatEdits.count, 1)
        XCTAssertEqual(formatEdits[0].newText, "formatted(tabSize=2,insertSpaces=false)")
        XCTAssertEqual(formatEdits[0].range.start, LSPPosition(line: 0, character: 0))
        XCTAssertEqual(formatEdits[0].range.end, LSPPosition(line: 1, character: 0))

        let unopenedURL = workspaceURL.appendingPathComponent("unopened.swift")
        let unopenedEdits = await manager.formatDocument(for: unopenedURL, tabSize: 4, insertSpaces: true)
        XCTAssertTrue(unopenedEdits.isEmpty)

        await manager.shutdownAll()
    }

    private static func ensureCompiledMockServer() throws -> URL {
        if let existing = compiledBinaryLock.withLock({ $0 }),
           FileManager.default.isExecutableFile(atPath: existing.path)
        {
            return existing
        }

        try FileManager.default.createDirectory(at: sharedTempDir, withIntermediateDirectories: true)
        let sourceURL = sharedTempDir.appendingPathComponent("mock-lsp-refactor-server.swift")
        let binaryURL = sharedTempDir.appendingPathComponent("mock-lsp-refactor-server")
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
                domain: "LSPRefactoringAndFormattingTests",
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

    func makeRange(_ startLine: Int, _ startChar: Int, _ endLine: Int, _ endChar: Int) -> [String: Any] {
        [
            "start": ["line": startLine, "character": startChar],
            "end": ["line": endLine, "character": endChar],
        ]
    }

    var advertisedReferences = false
    var advertisedRenamePrepare = false
    var advertisedFormatting = false

    while let message = readMessage() {
        let method = message["method"] as? String
        let id = message["id"]
        let params = message["params"] as? [String: Any]

        switch method {
        case "initialize":
            if let caps = params?["capabilities"] as? [String: Any],
               let textDocument = caps["textDocument"] as? [String: Any]
            {
                advertisedReferences = textDocument["references"] != nil
                if let rename = textDocument["rename"] as? [String: Any] {
                    advertisedRenamePrepare = (rename["prepareSupport"] as? Bool) == true
                }
                advertisedFormatting = textDocument["formatting"] != nil
            }
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 1,
                "result": [
                    "capabilities": [
                        "textDocumentSync": 1,
                        "hoverProvider": true,
                        "referencesProvider": true,
                        "renameProvider": ["prepareProvider": true],
                        "documentFormattingProvider": true,
                    ],
                ],
            ])

        case "textDocument/hover":
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 1,
                "result": [
                    "contents": [
                        "kind": "plaintext",
                        "value": "caps:references=\(advertisedReferences),renamePrepare=\(advertisedRenamePrepare),formatting=\(advertisedFormatting)",
                    ],
                ],
            ])

        case "textDocument/references":
            let textDoc = params?["textDocument"] as? [String: Any]
            let uri = textDoc?["uri"] as? String ?? ""
            let context = params?["context"] as? [String: Any]
            let includeDecl = (context?["includeDeclaration"] as? Bool) ?? true

            if uri.hasSuffix("empty.swift") {
                sendMessage(["jsonrpc": "2.0", "id": id ?? 1, "result": NSNull()])
            } else if uri.hasSuffix("links.swift") {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 1,
                    "result": [
                        [
                            "targetUri": "file:///workspace/Sources/Target.swift",
                            "targetRange": makeRange(7, 0, 7, 20),
                            "targetSelectionRange": makeRange(7, 4, 7, 12),
                        ],
                    ],
                ])
            } else {
                var locations: [[String: Any]] = []
                if includeDecl {
                    locations.append([
                        "uri": "file:///workspace/Sources/Alpha.swift",
                        "range": makeRange(4, 8, 4, 15),
                    ])
                }
                locations.append([
                    "uri": "file:///workspace/Sources/Beta.swift",
                    "range": makeRange(12, 14, 12, 21),
                ])
                sendMessage(["jsonrpc": "2.0", "id": id ?? 1, "result": locations])
            }

        case "textDocument/prepareRename":
            let textDoc = params?["textDocument"] as? [String: Any]
            let uri = textDoc?["uri"] as? String ?? ""

            if uri.hasSuffix("empty.swift") {
                sendMessage(["jsonrpc": "2.0", "id": id ?? 1, "result": NSNull()])
            } else if uri.hasSuffix("barerange.swift") {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 1,
                    "result": makeRange(8, 0, 8, 7),
                ])
            } else if uri.hasSuffix("multi.swift") {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 1,
                    "result": [
                        "range": makeRange(0, 4, 0, 11),
                        "placeholder": "oldName",
                    ],
                ])
            } else {
                sendMessage([
                    "jsonrpc": "2.0",
                    "id": id ?? 1,
                    "result": [
                        "range": makeRange(3, 4, 3, 12),
                        "placeholder": "oldToken",
                    ],
                ])
            }

        case "textDocument/rename":
            let newName = params?["newName"] as? String ?? ""
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 1,
                "result": [
                    "changes": [
                        "file:///workspace/Sources/Alpha.swift": [
                            [
                                "range": makeRange(0, 4, 0, 11),
                                "newText": newName,
                            ],
                        ],
                    ],
                    "documentChanges": [
                        [
                            "textDocument": [
                                "uri": "file:///workspace/Sources/Beta.swift",
                                "version": 1,
                            ],
                            "edits": [
                                [
                                    "range": makeRange(5, 10, 5, 17),
                                    "newText": newName,
                                ],
                            ],
                        ],
                    ],
                ],
            ])

        case "textDocument/formatting":
            let options = params?["options"] as? [String: Any]
            let tabSize = options?["tabSize"] as? Int ?? 4
            let insertSpaces = options?["insertSpaces"] as? Bool ?? true
            sendMessage([
                "jsonrpc": "2.0",
                "id": id ?? 1,
                "result": [
                    [
                        "range": makeRange(0, 0, 1, 0),
                        "newText": "formatted(tabSize=\(tabSize),insertSpaces=\(insertSpaces))",
                    ],
                ],
            ])

        case "shutdown":
            sendMessage(["jsonrpc": "2.0", "id": id ?? 1, "result": NSNull()])

        case "exit":
            exit(0)

        default:
            if let id {
                sendMessage(["jsonrpc": "2.0", "id": id, "result": NSNull()])
            }
        }
    }
    """#
}
