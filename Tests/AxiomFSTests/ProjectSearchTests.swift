import AxiomFS
import Foundation
import XCTest

final class ProjectSearchTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-search-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(_ content: String, at root: URL, relativePath: String) throws {
        let url = root.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(content.utf8).write(to: url)
    }

    private func writeData(_ data: Data, at root: URL, relativePath: String) throws {
        let url = root.appendingPathComponent(relativePath, isDirectory: false)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url)
    }

    func testParallelMultiFileSearchAndDeterministicOrdering() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeFile("alpha\nlet needle = 1\n", at: root, relativePath: "a/first.swift")
        try writeFile("no hit here\n", at: root, relativePath: "b/empty_hit.swift")
        try writeFile("needle one\nsecond line\n  needle two\n", at: root, relativePath: "c/nested/second.swift")
        try writeFile("prefix needle suffix\n", at: root, relativePath: "z.txt")

        let index = try DirectoryScanner.scan(rootURL: root)
        let query = ProjectSearchQuery(pattern: "needle", isCaseSensitive: true)
        let report = try ProjectSearcher.search(query: query, in: index)

        XCTAssertFalse(report.isTruncated)
        XCTAssertEqual(report.searchedFileCount, 4)
        XCTAssertEqual(report.totalMatchCount, 4)
        XCTAssertEqual(
            report.fileResults.map(\.relativePath),
            ["a/first.swift", "c/nested/second.swift", "z.txt"]
        )

        let firstMatch = try XCTUnwrap(report.fileResults[0].matches.first)
        XCTAssertEqual(firstMatch.lineNumber, 2)
        XCTAssertEqual(firstMatch.column, 5)
        XCTAssertEqual(firstMatch.lineByteRange, 6..<20)
        XCTAssertEqual(firstMatch.matchByteRange, 10..<16)
        XCTAssertEqual(firstMatch.linePreview, "let needle = 1")
        XCTAssertEqual(firstMatch.id, "a/first.swift:2:5")

        let secondMatches = report.fileResults[1].matches
        XCTAssertEqual(secondMatches.count, 2)
        XCTAssertEqual(secondMatches[0].lineNumber, 1)
        XCTAssertEqual(secondMatches[0].column, 1)
        XCTAssertEqual(secondMatches[0].matchByteRange, 0..<6)
        XCTAssertEqual(secondMatches[1].lineNumber, 3)
        XCTAssertEqual(secondMatches[1].column, 3)
        XCTAssertEqual(secondMatches[1].linePreview, "  needle two")
    }

    func testCaseSensitivityAndMultiByteUTF8Columns() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let content = "café Café CAFÉ\n🚀 café target\n"
        try writeFile(content, at: root, relativePath: "unicode.txt")

        let index = try DirectoryScanner.scan(rootURL: root)

        let sensitiveReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "Café", isCaseSensitive: true),
            in: index
        )
        XCTAssertEqual(sensitiveReport.totalMatchCount, 1)
        let sensitiveMatch = try XCTUnwrap(sensitiveReport.fileResults.first?.matches.first)
        XCTAssertEqual(sensitiveMatch.lineNumber, 1)
        XCTAssertEqual(sensitiveMatch.column, 6)
        XCTAssertEqual(sensitiveMatch.matchByteRange, 6..<11)

        let insensitiveReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "café", isCaseSensitive: false),
            in: index
        )
        XCTAssertEqual(insensitiveReport.totalMatchCount, 4)
        let secondLineMatch = try XCTUnwrap(insensitiveReport.fileResults.first?.matches.last)
        XCTAssertEqual(secondLineMatch.lineNumber, 2)
        XCTAssertEqual(secondLineMatch.column, 3)
        XCTAssertEqual(secondLineMatch.linePreview, "🚀 café target")

        let asciiAfterEmoji = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "TARGET", isCaseSensitive: false),
            in: index
        )
        XCTAssertEqual(asciiAfterEmoji.totalMatchCount, 1)
        let targetMatch = try XCTUnwrap(asciiAfterEmoji.fileResults.first?.matches.first)
        XCTAssertEqual(targetMatch.lineNumber, 2)
        XCTAssertEqual(targetMatch.column, 8)
    }

    func testWholeWordMatching() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = """
        target()
        let target = 1
        let targets = 2
        let my_target = 3
        """
        try writeFile(source, at: root, relativePath: "words.swift")

        let index = try DirectoryScanner.scan(rootURL: root)
        let report = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "target", isCaseSensitive: true, isWholeWord: true),
            in: index
        )

        XCTAssertEqual(report.totalMatchCount, 2)
        let matches = try XCTUnwrap(report.fileResults.first?.matches)
        XCTAssertEqual(matches.map(\.lineNumber), [1, 2])
        XCTAssertEqual(matches.map(\.column), [1, 5])
    }

    func testRegexMatchingAndErrorHandling() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let source = """
        struct Demo {
            func alpha() {}
            func   beta_2(x: Int) {}
            let notAFunc = 1
        }
        """
        try writeFile(source, at: root, relativePath: "Demo.swift")

        let index = try DirectoryScanner.scan(rootURL: root)

        let report = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: #"func\s+\w+\("#, isCaseSensitive: true, isRegex: true),
            in: index
        )
        XCTAssertEqual(report.totalMatchCount, 2)
        let matches = try XCTUnwrap(report.fileResults.first?.matches)
        XCTAssertEqual(matches.map(\.lineNumber), [2, 3])
        XCTAssertEqual(matches.map(\.column), [5, 5])

        XCTAssertThrowsError(
            try ProjectSearcher.search(
                query: ProjectSearchQuery(pattern: ""),
                in: index
            )
        ) { error in
            XCTAssertEqual(error as? ProjectSearchError, .emptyPattern)
        }

        XCTAssertThrowsError(
            try ProjectSearcher.search(
                query: ProjectSearchQuery(pattern: "[unterminated", isRegex: true),
                in: index
            )
        ) { error in
            guard case .invalidRegex = error as? ProjectSearchError else {
                XCTFail("Expected ProjectSearchError.invalidRegex, got \(error)")
                return
            }
        }
    }

    func testBinaryFileSkippingAndGitignoreFiltering() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeFile("ignored/\n*.log\n", at: root, relativePath: ".gitignore")
        try writeFile("findme in text\n", at: root, relativePath: "visible.txt")
        try writeFile("findme in ignored dir\n", at: root, relativePath: "ignored/hidden.txt")
        try writeFile("findme in log\n", at: root, relativePath: "app.log")

        var binaryPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02])
        binaryPayload.append(Data("findme after null byte".utf8))
        try writeData(binaryPayload, at: root, relativePath: "image.bin")

        let index = try DirectoryScanner.scan(rootURL: root)
        let report = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "findme"),
            in: index
        )

        XCTAssertEqual(report.totalMatchCount, 1)
        XCTAssertEqual(report.fileResults.map(\.relativePath), ["visible.txt"])
    }

    func testReplaceAllLiteralAndRegexCaptureGroups() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeFile("foo and foo and bar\nfoo\n", at: root, relativePath: "one.txt")
        try writeFile("another foo line\n", at: root, relativePath: "nested/two.txt")

        let index = try DirectoryScanner.scan(rootURL: root)
        let literalReport = try ProjectSearcher.replaceAll(
            query: ProjectSearchQuery(pattern: "foo", isCaseSensitive: true),
            replacement: "qux",
            in: index
        )

        XCTAssertEqual(literalReport.modifiedFileCount, 2)
        XCTAssertEqual(literalReport.replacementCount, 4)
        XCTAssertEqual(
            try String(contentsOf: root.appendingPathComponent("one.txt"), encoding: .utf8),
            "qux and qux and bar\nqux\n"
        )
        XCTAssertEqual(
            try String(contentsOf: root.appendingPathComponent("nested/two.txt"), encoding: .utf8),
            "another qux line\n"
        )

        try writeFile("func greet(name: String) {}\nfunc farewell() {}\n", at: root, relativePath: "Functions.swift")
        let regexIndex = try DirectoryScanner.scan(rootURL: root)
        let regexReport = try ProjectSearcher.replaceAll(
            query: ProjectSearchQuery(pattern: #"func\s+(\w+)\("#, isCaseSensitive: true, isRegex: true),
            replacement: "static func $1(",
            in: regexIndex
        )

        XCTAssertEqual(regexReport.modifiedFileCount, 1)
        XCTAssertEqual(regexReport.replacementCount, 2)
        XCTAssertEqual(
            try String(contentsOf: root.appendingPathComponent("Functions.swift"), encoding: .utf8),
            "static func greet(name: String) {}\nstatic func farewell() {}\n"
        )
    }

    func testTruncationLimitsAndMaxFileBytes() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeFile("hit hit hit hit hit\n", at: root, relativePath: "small.txt")
        try writeFile(String(repeating: "hit ", count: 200), at: root, relativePath: "large.txt")

        let index = try DirectoryScanner.scan(rootURL: root)
        let cappedReport = try ProjectSearcher.search(
            query: ProjectSearchQuery(pattern: "hit", maxMatchesPerFile: 2, maxTotalMatches: 10),
            in: index,
            maxFileBytes: 128
        )

        XCTAssertTrue(cappedReport.isTruncated)
        XCTAssertEqual(cappedReport.fileResults.map(\.relativePath), ["small.txt"])
        XCTAssertEqual(cappedReport.totalMatchCount, 2)
    }
}
