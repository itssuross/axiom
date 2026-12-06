@testable import AxiomTerminal
import Darwin
import Foundation
import XCTest

final class AxiomTerminalTests: XCTestCase {
    private func rowText(_ cells: [TerminalCell]) -> String {
        var scalars: [Unicode.Scalar] = []
        for cell in cells where cell.width > 0 {
            scalars.append(cell.scalar)
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: CharacterSet(charactersIn: " "))
    }

    func testResizePreservesPromptAndPullsHistoryFromAWrappedBuffer() {
        var grid = TerminalGrid(columns: 8, rows: 4, maxScrollbackLines: 3)
        var parser = ANSIVTParser()
        parser.feed(Data("1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8".utf8), into: &grid)
        grid.saveCursor()
        grid.scrollViewport(byDeltaLines: 1)
        grid.resize(columns: 8, rows: 2)
        XCTAssertEqual(grid.visibleRows().map(rowText), ["7", "8"])
        XCTAssertEqual(grid.cursor.row, 1)
        XCTAssertEqual(grid.scrollbackCount, 3)
        XCTAssertEqual(grid.viewportScrollOffset, 3)
        XCTAssertEqual(rowText(grid.visibleRow(at: 0)), "4")

        grid.resize(columns: 8, rows: 4)
        XCTAssertEqual(grid.visibleRows().map(rowText), ["5", "6", "7", "8"])
        XCTAssertEqual(grid.viewportScrollOffset, 1)
        XCTAssertEqual(rowText(grid.visibleRow(at: 0)), "4")
        XCTAssertEqual(grid.scrollbackCount, 1)
        grid.moveCursor(row: 0, column: 0)
        grid.restoreCursor()
        XCTAssertEqual(grid.cursor.row, 3)
        XCTAssertEqual(grid.cursor.column, 1)
    }

    func testRepeatedResizeAndAppendAcrossWrappedHistoryBoundary() {
        var grid = TerminalGrid(columns: 8, rows: 2, maxScrollbackLines: 5)
        var parser = ANSIVTParser()
        parser.feed(Data((1...9).map(String.init).joined(separator: "\r\n").utf8), into: &grid)
        grid.scrollViewport(byDeltaLines: 5)
        XCTAssertEqual(grid.visibleRows(scrollbackOffset: 5).map(rowText), ["3", "4"])

        grid.resize(columns: 8, rows: 5)
        XCTAssertEqual(grid.visibleRows().map(rowText), ["5", "6", "7", "8", "9"])
        XCTAssertEqual(grid.visibleRows(scrollbackOffset: grid.viewportScrollOffset).map(rowText), ["3", "4", "5", "6", "7"])
        XCTAssertEqual(grid.scrollbackCount, 2)
        XCTAssertEqual(grid.cursor.row, 4)

        grid.resize(columns: 8, rows: 2)
        parser.feed(Data("\r\n10\r\n11".utf8), into: &grid)
        XCTAssertEqual(grid.visibleRows(scrollbackOffset: 5).map(rowText), ["5", "6"])
        XCTAssertEqual(grid.visibleRows().map(rowText), ["10", "11"])

        grid.resize(columns: 8, rows: 7)
        XCTAssertEqual(grid.scrollbackCount, 0)
        XCTAssertEqual(grid.viewportScrollOffset, 0)
        XCTAssertEqual(grid.visibleRows().map(rowText), (5...11).map(String.init))
        XCTAssertEqual(grid.cursor.row, 6)

        grid.resize(columns: 8, rows: 6)
        XCTAssertEqual(grid.scrollbackCount, 1)
        XCTAssertEqual(rowText(grid.visibleRow(0, scrollbackOffset: 1)), "5")
    }

    func testAlternateScreenResizePreservesPrimaryPromptAndHistory() {
        var grid = TerminalGrid(columns: 12, rows: 3)
        var parser = ANSIVTParser()
        parser.feed(Data("one\r\ntwo\r\nprompt\u{1B}[?1049hTUI".utf8), into: &grid)
        grid.resize(columns: 10, rows: 1)
        XCTAssertEqual(grid.scrollbackCount, 0)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "TUI")
        parser.feed(Data("\u{1B}[?1049l".utf8), into: &grid)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "prompt")
        XCTAssertEqual(grid.cursor.row, 0)
        XCTAssertEqual(grid.cursor.column, 6)
        XCTAssertEqual(grid.scrollbackCount, 2)
    }

    func testParserReturnsOrderedDeviceRepliesAcrossInputChunks() {
        var grid = TerminalGrid(columns: 20, rows: 10)
        var parser = ANSIVTParser()
        XCTAssertTrue(parser.feed(Data("\u{1B}[4;7H\u{1B}[6".utf8), into: &grid).isEmpty)
        let replies = parser.feed(Data("n\u{1B}[5n\u{1B}[c\u{1B}[0c\u{1B}[>c\u{1B}[>0c".utf8), into: &grid)
        let expected = "\u{1B}[4;7R\u{1B}[0n\u{1B}[?1;2c\u{1B}[?1;2c\u{1B}[>0;0;0c\u{1B}[>0;0;0c"
        XCTAssertEqual(String(decoding: replies, as: UTF8.self), expected)
        XCTAssertTrue(parser.feed(Data("\u{1B}[3c\u{1B}[>1c\u{1B}[?5n".utf8), into: &grid).isEmpty)
    }

    func testPTYReadBatchPublishesProgressBeforeContinuousBurstDrains() {
        let burstBytes = 2 * 1024 * 1024
        var bytesRead = 0
        var bytesParsed = 0
        var progress: [Int] = []
        var result: PTYSession.ReadBatchResult

        repeat {
            result = PTYSession.readBatch { buffer in
                guard bytesRead < burstBytes else {
                    errno = EAGAIN
                    return -1
                }
                bytesRead += buffer.count
                return buffer.count
            } consume: { chunk in
                bytesParsed += chunk.count
            } onProgress: {
                progress.append(bytesParsed)
            }
        } while result == .exhaustedBudget

        XCTAssertEqual(result, .drained)
        XCTAssertEqual(bytesParsed, burstBytes)
        XCTAssertEqual(progress.first, 64 * 1024)
        XCTAssertEqual(progress.last, burstBytes)
        XCTAssertEqual(progress.count, 32)
    }

    func testPTYDeliversTerminalRepliesToForegroundProcess() throws {
        let script = #"""
        stty raw -echo || exit 1
        printf '\033[3;5H\033[6n\033[5n\033[c\033[>c'
        expected=$(printf '\033[3;5R\033[0n\033[?1;2c\033[>0;0;0c')
        received=$(dd bs=1 count="${#expected}" 2>/dev/null)
        [ "$received" = "$expected" ] && printf '\033[1;1Hreplies-ok'
        """#
        let session = PTYSession(executable: "/bin/sh", arguments: ["-c", script])
        defer { session.terminate() }
        let exited = expectation(description: "Foreground command receives terminal replies")
        session.onExit = { _ in exited.fulfill() }
        try session.start()
        wait(for: [exited], timeout: 5)
        XCTAssertEqual(rowText(session.snapshot().cells[0]), "replies-ok")
    }

    func testGridASCIIAndWideScalars() {
        var grid = TerminalGrid(columns: 6, rows: 3)
        for scalar in "A界🚀".unicodeScalars {
            grid.putScalar(scalar)
        }

        let row0 = grid.visibleRow(0)
        XCTAssertEqual(row0[0].scalar, "A")
        XCTAssertEqual(row0[0].width, 1)
        XCTAssertEqual(row0[1].scalar, "界")
        XCTAssertEqual(row0[1].width, 2)
        XCTAssertEqual(row0[2].width, 0)
        XCTAssertEqual(row0[3].scalar, "🚀")
        XCTAssertEqual(row0[3].width, 2)
        XCTAssertEqual(row0[4].width, 0)
        XCTAssertEqual(grid.cursor.row, 0)
        XCTAssertEqual(grid.cursor.column, 5)

        // Writing a wide glyph at the last column wraps to the next line.
        grid.putScalar("漢")
        let row1 = grid.visibleRow(1)
        XCTAssertEqual(row1[0].scalar, "漢")
        XCTAssertEqual(row1[0].width, 2)
        XCTAssertEqual(row1[1].width, 0)
        XCTAssertEqual(grid.cursor.row, 1)
        XCTAssertEqual(grid.cursor.column, 2)
    }

    func testGridPendingWrapAtRightMargin() {
        var grid = TerminalGrid(columns: 4, rows: 2)
        for scalar in "ABCD".unicodeScalars {
            grid.putScalar(scalar)
        }

        XCTAssertEqual(grid.cursor.row, 0)
        XCTAssertEqual(grid.cursor.column, 3)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "ABCD")
        XCTAssertEqual(rowText(grid.visibleRow(1)), "")

        grid.putScalar("E")
        XCTAssertEqual(grid.cursor.row, 1)
        XCTAssertEqual(grid.cursor.column, 1)
        XCTAssertEqual(rowText(grid.visibleRow(1)), "E")
    }

    func testGridScrollbackAndVisibleRowOffsets() {
        var grid = TerminalGrid(columns: 8, rows: 2, maxScrollbackLines: 3)
        for line in 1...6 {
            for scalar in "L\(line)".unicodeScalars {
                grid.putScalar(scalar)
            }
            if line < 6 {
                grid.carriageReturn()
                grid.newline()
            }
        }

        XCTAssertEqual(grid.scrollbackCount, 3)
        XCTAssertEqual(rowText(grid.visibleRow(0, scrollbackOffset: 0)), "L5")
        XCTAssertEqual(rowText(grid.visibleRow(1, scrollbackOffset: 0)), "L6")

        XCTAssertEqual(rowText(grid.visibleRow(0, scrollbackOffset: 2)), "L3")
        XCTAssertEqual(rowText(grid.visibleRow(1, scrollbackOffset: 2)), "L4")

        XCTAssertEqual(rowText(grid.visibleRow(0, scrollbackOffset: 3)), "L2")
        XCTAssertEqual(rowText(grid.visibleRow(1, scrollbackOffset: 3)), "L3")
    }

    func testGridEraseInLineAndDisplay() {
        var grid = TerminalGrid(columns: 6, rows: 3)
        for (r, text) in ["ABCDEF", "GHIJKL", "MNOPQR"].enumerated() {
            grid.moveCursor(row: r, column: 0)
            for scalar in text.unicodeScalars {
                grid.putScalar(scalar)
            }
        }

        grid.moveCursor(row: 1, column: 3)
        grid.eraseInLine(mode: 0)
        XCTAssertEqual(rowText(grid.visibleRow(1)), "GHI")

        grid.moveCursor(row: 0, column: 2)
        grid.eraseInLine(mode: 1)
        XCTAssertEqual(grid.visibleRow(0)[0].scalar, " ")
        XCTAssertEqual(grid.visibleRow(0)[2].scalar, " ")
        XCTAssertEqual(grid.visibleRow(0)[3].scalar, "D")

        grid.moveCursor(row: 1, column: 1)
        grid.eraseInDisplay(mode: 0)
        XCTAssertEqual(rowText(grid.visibleRow(1)), "G")
        XCTAssertEqual(rowText(grid.visibleRow(2)), "")

        grid.eraseInDisplay(mode: 2)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "")
    }

    func testGridScrollRegionDECSTBM() {
        var grid = TerminalGrid(columns: 6, rows: 4)
        var parser = ANSIVTParser()
        parser.feed(Data("TOP\r\nMID1\r\nMID2\r\nBOT".utf8), into: &grid)

        // Set scroll region to rows 2..3 (1-based) => 1..<3 (0-based).
        parser.feed(Data("\u{1B}[2;3r".utf8), into: &grid)
        parser.feed(Data("\u{1B}[3;1H\r\nMID3".utf8), into: &grid)

        XCTAssertEqual(rowText(grid.visibleRow(0)), "TOP")
        XCTAssertEqual(rowText(grid.visibleRow(1)), "MID2")
        XCTAssertEqual(rowText(grid.visibleRow(2)), "MID3")
        XCTAssertEqual(rowText(grid.visibleRow(3)), "BOT")
    }

    func testAlternateScreenSwitching() {
        var grid = TerminalGrid(columns: 10, rows: 3)
        var parser = ANSIVTParser()

        parser.feed(Data("PRIMARY".utf8), into: &grid)
        let savedCursor = grid.cursor

        parser.feed(Data("\u{1B}[?1049hALT".utf8), into: &grid)
        XCTAssertTrue(grid.isAlternateScreen)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "ALT")

        parser.feed(Data("\u{1B}[?1049l".utf8), into: &grid)
        XCTAssertFalse(grid.isAlternateScreen)
        XCTAssertEqual(rowText(grid.visibleRow(0)), "PRIMARY")
        XCTAssertEqual(grid.cursor, savedCursor)
    }

    func testParserSGRColorsAndAttributes() {
        var grid = TerminalGrid(columns: 20, rows: 2)
        var parser = ANSIVTParser()

        parser.feed(Data("\u{1B}[1;3;4;31;44mA".utf8), into: &grid)
        parser.feed(Data("\u{1B}[0;38;5;208;48;5;17mB".utf8), into: &grid)
        parser.feed(Data("\u{1B}[38;2;12;34;56;48:2::78:90:123;7mC".utf8), into: &grid)

        let row0 = grid.visibleRow(0)
        XCTAssertEqual(row0[0].scalar, "A")
        XCTAssertEqual(row0[0].foreground, .ansi(1))
        XCTAssertEqual(row0[0].background, .ansi(4))
        XCTAssertEqual(row0[0].attributes, [.bold, .italic, .underline])

        XCTAssertEqual(row0[1].scalar, "B")
        XCTAssertEqual(row0[1].foreground, .indexed(208))
        XCTAssertEqual(row0[1].background, .indexed(17))
        XCTAssertEqual(row0[1].attributes, [])

        XCTAssertEqual(row0[2].scalar, "C")
        XCTAssertEqual(row0[2].foreground, .rgb(12, 34, 56))
        XCTAssertEqual(row0[2].background, .rgb(78, 90, 123))
        XCTAssertEqual(row0[2].attributes, [.inverse])
    }

    func testParserCursorMovement() {
        var grid = TerminalGrid(columns: 10, rows: 5)
        var parser = ANSIVTParser()

        parser.feed(Data("\u{1B}[3;5HX".utf8), into: &grid)
        XCTAssertEqual(grid.visibleRow(2)[4].scalar, "X")

        parser.feed(Data("\u{1B}[1A\u{1B}[2DY".utf8), into: &grid)
        XCTAssertEqual(grid.visibleRow(1)[3].scalar, "Y")

        parser.feed(Data("\u{1B}[2B\u{1B}[3CZ".utf8), into: &grid)
        XCTAssertEqual(grid.visibleRow(3)[7].scalar, "Z")
    }

    func testParserByteByByteUTF8AndCSIAndMalformedRecovery() {
        var grid = TerminalGrid(columns: 20, rows: 3)
        var parser = ANSIVTParser()

        var stream = Data()
        stream.append(contentsOf: "\u{1B}[38;2;10;20;30mHi 界🚀".utf8)
        stream.append(contentsOf: [0xE2, 0x28, 0xA1])
        stream.append(contentsOf: "\u{1B}[2;1HOK".utf8)

        for byte in stream {
            parser.feed(Data([byte]), into: &grid)
        }

        let row0 = grid.visibleRow(0)
        XCTAssertEqual(row0[0].scalar, "H")
        XCTAssertEqual(row0[0].foreground, .rgb(10, 20, 30))
        XCTAssertEqual(row0[3].scalar, "界")
        XCTAssertEqual(row0[3].width, 2)
        XCTAssertEqual(row0[5].scalar, "🚀")
        XCTAssertEqual(row0[5].width, 2)
        XCTAssertEqual(row0[7].scalar, "\u{FFFD}")
        XCTAssertEqual(row0[8].scalar, "(")
        XCTAssertEqual(row0[9].scalar, "\u{FFFD}")

        XCTAssertEqual(rowText(grid.visibleRow(1)), "OK")
    }

    func testParserOSCTitleAndBracketedPasteAndCursorVisibility() {
        var grid = TerminalGrid(columns: 20, rows: 2)
        var parser = ANSIVTParser()

        parser.feed(Data("\u{1B}]0;Axiom Shell\u{07}".utf8), into: &grid)
        XCTAssertEqual(parser.title, "Axiom Shell")

        parser.feed(Data("\u{1B}]2;Updated Title\u{1B}\\".utf8), into: &grid)
        XCTAssertEqual(parser.title, "Updated Title")

        parser.feed(Data("\u{1B}[?2004h\u{1B}[?25l".utf8), into: &grid)
        XCTAssertTrue(parser.bracketedPasteEnabled)
        XCTAssertFalse(grid.cursor.isVisible)

        parser.feed(Data("\u{1B}[?2004l\u{1B}[?25h".utf8), into: &grid)
        XCTAssertFalse(parser.bracketedPasteEnabled)
        XCTAssertTrue(grid.cursor.isVisible)
    }

    func testParserCancelsOSCTitleAcrossFeeds() {
        for cancel: UInt8 in [0x18, 0x1A] {
            for beforeStringTerminator in [false, true] {
                var grid = TerminalGrid(columns: 20, rows: 2)
                var parser = ANSIVTParser()
                parser.feed(Data("\u{1B}]2;Original\u{07}".utf8), into: &grid)
                parser.feed(Data("\u{1B}]2;scratch".utf8), into: &grid)
                if beforeStringTerminator {
                    parser.feed(Data([0x1B]), into: &grid)
                }
                parser.feed(Data([cancel]), into: &grid)
                parser.feed(Data("OK".utf8), into: &grid)
                XCTAssertEqual(parser.title, "Original")
                XCTAssertEqual(rowText(grid.visibleRow(0)), "OK")
            }
        }
    }

    func testParserRepliesToStandardAndDECCursorPositionQueries() {
        var grid = TerminalGrid(columns: 20, rows: 6)
        var parser = ANSIVTParser()
        parser.feed(Data("\u{1B}[3;5H".utf8), into: &grid)
        XCTAssertEqual(parser.feed(Data("\u{1B}[?6n".utf8), into: &grid), Data("\u{1B}[?3;5R".utf8))
        XCTAssertEqual(parser.feed(Data("\u{1B}[6n".utf8), into: &grid), Data("\u{1B}[3;5R".utf8))
    }

    func testParserConsumesControlStringsAndIntermediateEscapesAcrossFeeds() {
        var grid = TerminalGrid(columns: 20, rows: 2)
        var parser = ANSIVTParser()
        let input = "\u{1B}[31m\u{1B}P+q544e\u{1B}\\\u{1B}_Gf=32;AAAA\u{1B}\\"
            + "\u{1B}^message\u{18}\u{1B}Xtext\u{1A}\u{1B}#8\u{1B}% G\u{1B}[<0mOK"
        for byte in input.utf8 {
            parser.feed(Data([byte]), into: &grid)
        }
        XCTAssertEqual(rowText(grid.visibleRow(0)), "OK")
        XCTAssertEqual(grid.visibleRow(0)[0].foreground, .ansi(1))
    }

    func testPTYTerminationReapsSessionAfterSlaveCloses() throws {
        let session = PTYSession(
            executable: "/bin/sh",
            arguments: ["-c", #"trap '' HUP; sleep 15 </dev/null >/dev/null 2>&1 & printf '%s %s\n' "$$" "$!"; exec </dev/null >/dev/null 2>&1; wait"#],
            environment: [:]
        )
        defer { session.terminate() }
        try session.start()
        let pids = try waitForPTYProcessIDs(in: session)
        XCTAssertEqual(pids.count, 2)
        session.terminate()
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline && pids.contains(where: { kill($0, 0) == 0 }) {
            Thread.sleep(forTimeInterval: 0.025)
        }
        for pid in pids {
            XCTAssertEqual(kill(pid, 0), -1, "Process \(pid) survived terminal shutdown")
            XCTAssertEqual(errno, ESRCH)
        }
    }

    func testPTYWriteReturnsUnderBackpressure() throws {
        let session = PTYSession(
            executable: "/bin/sh",
            arguments: ["-c", #"stty -echo; printf '%s\n' "$$"; kill -STOP "$$""#],
            environment: [:]
        )
        defer { session.terminate() }
        try session.start()
        let pid = try XCTUnwrap(waitForPTYProcessIDs(in: session).first)
        let returned = expectation(description: "Large write returns while the PTY is stalled")
        DispatchQueue.global().async {
            session.write(Data(repeating: 65, count: 1024 * 1024))
            returned.fulfill()
        }
        wait(for: [returned], timeout: 1)
        XCTAssertEqual(kill(pid, 0), 0)
    }

    private func waitForPTYProcessIDs(in session: PTYSession) throws -> [pid_t] {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let output = session.snapshot()
            if output.cursor.row > 0 {
                return output.cells[0].map { String($0.scalar) }.joined()
                    .split(separator: " ").compactMap { pid_t($0) }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return try XCTUnwrap(nil as [pid_t]?, "The PTY did not report its process IDs")
    }

    func testPTYSessionRunsCommandAndCapturesOutput() throws {
        let session = PTYSession(
            columns: 80,
            rows: 24,
            executable: "/bin/sh",
            arguments: ["-c", "printf 'axiom_pty_ok\\n'"]
        )

        let exitExpectation = expectation(description: "PTY process exits cleanly")
        final class Box: @unchecked Sendable {
            var exitCode: Int32 = -1
        }
        let box = Box()

        session.onExit = { code in
            box.exitCode = code
            exitExpectation.fulfill()
        }

        try session.start()
        wait(for: [exitExpectation], timeout: 5.0)

        let snapshot = session.snapshot()
        let renderedLines = snapshot.cells.map { rowText($0) }
        XCTAssertTrue(
            renderedLines.contains(where: { $0.contains("axiom_pty_ok") }),
            "Expected 'axiom_pty_ok' in PTY output, got: \(renderedLines)"
        )
        XCTAssertEqual(box.exitCode, 0)
        session.terminate()
    }

    func testPTYStartsChildWithSizeSetDuringStartup() throws {
        let session = PTYSession(columns: 80, rows: 24, executable: "/bin/stty", arguments: ["size"])
        let exited = expectation(description: "stty reports the starting window size")
        session.onExit = { _ in exited.fulfill() }
        try session.start {
            session.resize(columns: 100, rows: 30)
        }
        wait(for: [exited], timeout: 5)
        let snapshot = session.snapshot()
        XCTAssertEqual(snapshot.rows, 30)
        XCTAssertEqual(snapshot.columns, 100)
        XCTAssertEqual(rowText(snapshot.cells[0]), "30 100")
    }

    func testPTYSessionResizeAndCleanTermination() throws {
        let session = PTYSession(
            columns: 40,
            rows: 12,
            executable: "/bin/sh",
            arguments: ["-c", "cat"]
        )

        let outputExpectation = expectation(description: "PTY echoes interactive input")
        outputExpectation.assertForOverFulfill = false
        session.onOutput = {
            if session.snapshot().cells.contains(where: { row in
                String(row.filter { $0.width > 0 }.map { Character($0.scalar) }).contains("ping_resize")
            }) {
                outputExpectation.fulfill()
            }
        }

        try session.start()
        session.resize(columns: 100, rows: 30)
        let resized = session.snapshot()
        XCTAssertEqual(resized.columns, 100)
        XCTAssertEqual(resized.rows, 30)

        session.write("ping_resize\n")
        wait(for: [outputExpectation], timeout: 5.0)

        session.terminate()
        // Calling terminate() a second time must be idempotent.
        session.terminate()
    }
}
