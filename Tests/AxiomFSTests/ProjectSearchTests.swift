@testable import AxiomFS
import Darwin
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
        let firstFile = root.appending(path: "one.txt")
        let oldModificationDate = Date(timeIntervalSince1970: 1)
        try FileManager.default.setAttributes(
            [.modificationDate: oldModificationDate, .posixPermissions: 0o751],
            ofItemAtPath: firstFile.path
        )

        let index = try DirectoryScanner.scan(rootURL: root)
        let literalReport = try ProjectSearcher.replaceAll(
            query: ProjectSearchQuery(pattern: "foo", isCaseSensitive: true),
            replacement: "qux",
            in: index
        )

        XCTAssertEqual(literalReport.modifiedFileCount, 2)
        XCTAssertEqual(literalReport.replacementCount, 4)
        let attributes = try FileManager.default.attributesOfItem(atPath: firstFile.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o751)
        XCTAssertGreaterThan(try XCTUnwrap(attributes[.modificationDate] as? Date), oldModificationDate)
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
    func testRegexAnchorsUseOriginalFileAndLineBoundaries() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "anchors.txt"
        try writeFile("aaa", at: root, relativePath: path)
        let index = try DirectoryScanner.scan(rootURL: root)
        let startOfLine = ProjectSearchQuery(pattern: "^a", isRegex: true)
        let report = try ProjectSearcher.search(query: startOfLine, in: index)
        XCTAssertEqual(report.fileResults.first?.matches.map(\.matchByteRange), [0..<1])
        XCTAssertEqual(try ProjectSearcher.replaceAll(in: report, replacement: "X").replacementCount, 1)
        XCTAssertEqual(try String(contentsOf: root.appending(path: path), encoding: .utf8), "Xaa")

        try writeFile("aaa\r\nbaa\naaa", at: root, relativePath: path)
        let anchorCases: [(String, [Range<Int>])] = [
            ("^a", [0..<1, 9..<10]),
            ("a$", [2..<3, 7..<8, 11..<12]),
            (#"\Aa"#, [0..<1]),
            (#"a\z"#, [11..<12]),
        ]
        for (pattern, expected) in anchorCases {
            let report = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: pattern, isRegex: true), in: index)
            XCTAssertEqual(report.fileResults.first?.matches.map(\.matchByteRange), expected, pattern)
        }
    }

    func testRegexSearchAndReplaceSupportEmptyFiles() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeFile("", at: root, relativePath: "empty.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let literal = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "x"), in: index)
        XCTAssertEqual(literal.searchedFileCount, 1)
        XCTAssertEqual(literal.totalMatchCount, 0)

        let regex = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "^$", isRegex: true), in: index)
        XCTAssertEqual(regex.totalMatchCount, 1)
        XCTAssertEqual(regex.fileResults.first?.matches.first?.matchByteRange, 0..<0)
        XCTAssertEqual(try ProjectSearcher.replaceAll(in: regex, replacement: "filled").replacementCount, 1)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "empty.txt"), encoding: .utf8), "filled")
    }

    func testCaseEquivalentASCIIAndUnicodeQueriesUseTheSameRanges() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeFile("k K", at: root, relativePath: "unicode.txt")
        try writeFile("k K", at: root, relativePath: "ascii.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let ascii = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "k"), in: index)
        let unicode = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "K"), in: index)
        let expected = [[0..<1, 2..<3], [0..<1, 2..<5]]
        for report in [ascii, unicode] {
            XCTAssertEqual(report.fileResults.map { $0.matches.map(\.matchByteRange) }, expected)
        }
    }

    func testReplaceUsesTheConfirmedCappedResultsEvenWhenAnotherFileWins() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeFile("hit A", at: root, relativePath: "a.txt")
        try writeFile("hit B", at: root, relativePath: "b.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let a = try XCTUnwrap(index.allFiles.first)
        let b = try XCTUnwrap(index.allFiles.last)
        let query = ProjectSearchQuery(pattern: "hit", maxTotalMatches: 1)

        let confirmed = try ProjectSearcher.search(query: query, in: index) { count, work in
            for index in 0..<count { work(index) }
        }
        let later = try ProjectSearcher.search(query: query, in: index) { count, work in
            for index in (0..<count).reversed() { work(index) }
        }
        XCTAssertEqual(confirmed.fileResults.map(\.relativePath), ["a.txt"])
        XCTAssertEqual(later.fileResults.map(\.relativePath), ["b.txt"])
        XCTAssertEqual(try ProjectSearcher.replaceAll(in: confirmed, replacement: "changed").replacementCount, 1)
        XCTAssertEqual(try String(contentsOf: a.url, encoding: .utf8), "changed A")
        XCTAssertEqual(try String(contentsOf: b.url, encoding: .utf8), "hit B")
    }

    func testReplaceRejectsStaleSnapshotEvenWhenMatchRangesAreStillValid() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeFile("hit A", at: root, relativePath: "a.txt")
        try writeFile("hit B", at: root, relativePath: "b.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let report = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "hit"), in: index)
        try writeFile("hit C", at: root, relativePath: "b.txt")

        XCTAssertThrowsError(try ProjectSearcher.replaceAll(in: report, replacement: "changed")) {
            XCTAssertEqual($0 as? ProjectReplaceError, .staleResult("b.txt"))
        }
        XCTAssertEqual(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8), "hit A")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "b.txt"), encoding: .utf8), "hit C")
    }

    func testReplaceRestoresExternalSaveMadeImmediatelyBeforePublication() throws {
        for options: Data.WritingOptions in [[], .atomic] {
            let root = try makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            try writeFile("hit A", at: root, relativePath: "a.txt")
            let index = try DirectoryScanner.scan(rootURL: root)
            let report = try ProjectSearcher.search(query: ProjectSearchQuery(pattern: "hit"), in: index)
            let externalSave = Data("hit B".utf8)

            XCTAssertThrowsError(try ProjectSearcher.replaceAll(in: report, replacement: "changed") { url in
                try externalSave.write(to: url, options: options)
            }) {
                XCTAssertEqual($0 as? ProjectReplaceError, .staleResult("a.txt"))
            }
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "a.txt")), externalSave)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["a.txt"])
        }
    }

    func testShortReadUsesOnlyTheBytesActuallyRead() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let pageSize = Int(getpagesize())
        let firstPage = "hit " + String(repeating: "x", count: pageSize - 4)
        try writeFile(firstPage + firstPage, at: root, relativePath: "shrinking.txt")
        try writeFile("hit", at: root, relativePath: "other.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let shrinking = try XCTUnwrap(index.allFiles.first { $0.name == "shrinking.txt" })
        let other = try XCTUnwrap(index.allFiles.first { $0.name == "other.txt" })
        let query = ProjectSearchQuery(pattern: "hit")
        var readOffsets: [Int] = []
        let outcome = MappedFileScanner.scan(file: shrinking, query: query) { fd, buffer, offset in
            readOffsets.append(offset)
            if offset == 0 {
                XCTAssertEqual(buffer.count, 2 * pageSize)
                let handle = try FileHandle(forWritingTo: shrinking.url)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(pageSize))
            }
            return try MappedFileScanner.readChunk(fd: fd, buffer: buffer, offset: offset)
        }
        XCTAssertEqual(readOffsets, [0, pageSize])
        XCTAssertTrue(outcome.wasSearched)
        XCTAssertEqual(outcome.matches.map(\.matchByteRange), [0..<3])
        XCTAssertEqual(MappedFileScanner.scan(file: other, query: query).matches.map(\.matchByteRange), [0..<3])
    }

    func testSearchCancellationStopsSnapshotReadsAndRejectsPartialResults() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeFile(String(repeating: "hit ", count: 160_000), at: root, relativePath: "first.txt")
        try writeFile("hit", at: root, relativePath: "second.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let file = try XCTUnwrap(index.allFiles.first)
        let query = ProjectSearchQuery(pattern: "hit")
        let readCancellation = ProjectScanCancellation()
        var reads = 0

        let outcome = MappedFileScanner.scan(file: file, query: query, cancellation: readCancellation) { fd, buffer, offset in
            reads += 1
            let count = try MappedFileScanner.readChunk(fd: fd, buffer: buffer, offset: offset)
            readCancellation.cancel()
            return count
        }
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(outcome.wasSearched)
        XCTAssertTrue(outcome.matches.isEmpty)

        let cancellation = ProjectScanCancellation()
        XCTAssertThrowsError(try ProjectSearcher.search(query: query, in: index, cancellation: cancellation) { _, scan in
            scan(0)
            cancellation.cancel()
            scan(1)
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try DirectoryScanner.scan(rootURL: root, cancellation: cancellation)) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

    func testReplacementPreviewBoundsLongLineContextAtUTF8Boundaries() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let padding = String(repeating: "界", count: 175_000)
        let text = padding + "é🙂needle🙂é" + padding
        try writeFile(text + "\r\n", at: root, relativePath: "long.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let query = ProjectSearchQuery(pattern: "needle", isCaseSensitive: true)
        let report = try ProjectSearcher.search(query: query, in: index)
        let preview = ProjectSearcher.previewReplacements(in: report, replacement: "marker")
        let row = try XCTUnwrap(preview.files.first?.matches.first)

        XCTAssertTrue(row.beforeLine.contains("é🙂needle🙂é"))
        XCTAssertEqual(row.afterLine, row.beforeLine.replacingOccurrences(of: "needle", with: "marker"))
        XCTAssertLessThan(row.beforeLine.utf8.count, 260)
        XCTAssertLessThan(row.afterLine.utf8.count, 260)
        XCTAssertFalse(row.beforeLine.contains("\u{FFFD}"))

        let applied = try ProjectSearcher.applyReplacementPreview(preview, includedMatchIDs: [row.id])
        XCTAssertEqual(applied.replacementCount, 1)
        let written = try String(contentsOf: root.appending(path: "long.txt"), encoding: .utf8)
        XCTAssertEqual(written, padding + "é🙂marker🙂é" + padding + "\r\n")
    }

    func testLargeRegexCaptureIsExcerptedInPreviewAndExpandedInFullOnApply() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = String(repeating: "界", count: 2_000)
        try writeFile("start " + capture + " end\r\n", at: root, relativePath: "capture.txt")
        let index = try DirectoryScanner.scan(rootURL: root)
        let query = ProjectSearchQuery(pattern: "(界+) end", isRegex: true)
        let report = try ProjectSearcher.search(query: query, in: index)
        let preview = ProjectSearcher.previewReplacements(in: report, replacement: "[$1]")
        let row = try XCTUnwrap(preview.files.first?.matches.first)

        XCTAssertTrue(row.replacementText.hasPrefix("[界"))
        XCTAssertTrue(row.replacementText.hasSuffix("…"))
        XCTAssertFalse(row.afterLine.contains("\u{FFFD}"))
        XCTAssertLessThan(row.afterLine.utf8.count, 260)

        let result = try ProjectSearcher.applyReplacementPreview(preview, includedMatchIDs: [row.id])
        XCTAssertEqual(result.replacementCount, 1)
        let written = try String(contentsOf: root.appending(path: "capture.txt"), encoding: .utf8)
        XCTAssertEqual(written, "start [" + capture + "]\r\n")
    }

    func testReplacementPreviewExpandsRegexCapturesAppliesSelectedMatchesAndDetectsStaleAndTruncated() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try writeFile("func alpha() {}\nfunc beta() {}\n", at: root, relativePath: "A.swift")
        try writeFile("func gamma() {}\n", at: root, relativePath: "B.swift")
        try writeFile("func delta() {}\n", at: root, relativePath: "C.swift")

        let index = try DirectoryScanner.scan(rootURL: root)
        let query = ProjectSearchQuery(
            pattern: #"func\s+(\w+)\(\)"#,
            isCaseSensitive: true,
            isRegex: true,
            maxTotalMatches: 3
        )
        let report = try ProjectSearcher.search(query: query, in: index) { count, scan in
            for idx in 0..<count {
                scan(idx)
            }
        }
        XCTAssertTrue(report.isTruncated)

        // Modify C.swift (or whichever 2nd/3rd file was included) after search to test stale detection.
        let staleTarget = try XCTUnwrap(report.fileResults.last)
        try writeFile("func modifiedOnDisk() {}\n", at: root, relativePath: staleTarget.relativePath)

        let preview = ProjectSearcher.previewReplacements(in: report, replacement: "static func $1()")
        XCTAssertTrue(preview.isTruncated)
        XCTAssertEqual(preview.staleFileCount, 1)

        let firstFile = try XCTUnwrap(preview.files.first { $0.relativePath == "A.swift" })
        XCTAssertFalse(firstFile.isStale)
        XCTAssertEqual(firstFile.matches.count, 2)
        XCTAssertEqual(firstFile.matches[0].beforeLine, "func alpha() {}")
        XCTAssertEqual(firstFile.matches[0].afterLine, "static func alpha() {}")
        XCTAssertEqual(firstFile.matches[0].replacementText, "static func alpha()")
        XCTAssertEqual(firstFile.matches[1].beforeLine, "func beta() {}")
        XCTAssertEqual(firstFile.matches[1].afterLine, "static func beta() {}")

        let stalePreview = try XCTUnwrap(preview.files.first { $0.relativePath == staleTarget.relativePath })
        XCTAssertTrue(stalePreview.isStale)

        // Apply only the first match in A.swift, excluding the second match and the stale file.
        let selectedIDs: Set<String> = [firstFile.matches[0].id]
        let applied = try ProjectSearcher.applyReplacementPreview(preview, includedMatchIDs: selectedIDs)
        XCTAssertEqual(applied.modifiedFileCount, 1)
        XCTAssertEqual(applied.replacementCount, 1)

        XCTAssertEqual(
            try String(contentsOf: root.appending(path: "A.swift"), encoding: .utf8),
            "static func alpha() {}\nfunc beta() {}\n"
        )
        XCTAssertEqual(
            try String(contentsOf: root.appending(path: staleTarget.relativePath), encoding: .utf8),
            "func modifiedOnDisk() {}\n"
        )

        // Re-applying with a stale snapshot throws staleResult.
        XCTAssertThrowsError(try ProjectSearcher.applyReplacementPreview(preview, includedMatchIDs: [firstFile.matches[1].id])) { error in
            XCTAssertEqual(error as? ProjectReplaceError, .staleResult("A.swift"))
        }
    }

}
