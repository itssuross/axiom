import AxiomCore
import AxiomTerminal
import Foundation
import Synchronization
import XCTest

final class TerminalScrollbackAndEnvTests: XCTestCase {
    func testScrollbackViewportAcrossHistoryAndLiveRows() {
        var grid = TerminalGrid(columns: 8, rows: 2, maxScrollbackLines: 3)
        var parser = ANSIVTParser()
        parser.feed(Data("A\r\nB\r\nC".utf8), into: &grid)

        XCTAssertEqual(grid.scrollbackCount, 1)
        XCTAssertEqual(grid.viewportScrollOffset, 0)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "B")

        grid.scrollViewport(byDeltaLines: Int.max)
        XCTAssertEqual(grid.viewportScrollOffset, 1)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "A")
        XCTAssertEqual(grid.visibleRow(at: 1).first?.scalar, "B")

        parser.feed(Data("\r\nD\r\nE".utf8), into: &grid)
        XCTAssertEqual(grid.viewportScrollOffset, 3)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "A")

        parser.feed(Data("\r\nF".utf8), into: &grid)
        XCTAssertEqual(grid.scrollbackCount, 3)
        XCTAssertEqual(grid.viewportScrollOffset, 3)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "B")
        XCTAssertEqual(grid.visibleRow(at: 1).first?.scalar, "C")

        grid.scrollViewport(byDeltaLines: Int.min)
        XCTAssertEqual(grid.viewportScrollOffset, 0)
        XCTAssertEqual(grid.visibleRow(at: 1).first?.scalar, "F")
    }

    func testAlternateScreenExcludesHistoryAndClearReturnsToLiveRows() {
        var grid = TerminalGrid(columns: 8, rows: 2)
        var parser = ANSIVTParser()
        parser.feed(Data("A\r\nB\r\nC".utf8), into: &grid)
        grid.scrollViewport(byDeltaLines: 1)

        parser.feed(Data("\u{1B}[?1049hX\r\nY\r\nZ".utf8), into: &grid)
        grid.scrollViewport(byDeltaLines: 1)
        XCTAssertEqual(grid.scrollbackCount, 0)
        XCTAssertEqual(grid.viewportScrollOffset, 0)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "Y")

        parser.feed(Data("\u{1B}[?1049l".utf8), into: &grid)
        XCTAssertEqual(grid.scrollbackCount, 1)
        XCTAssertEqual(grid.viewportScrollOffset, 1)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "A")
        grid.clearScrollback()
        XCTAssertEqual(grid.scrollbackCount, 0)
        XCTAssertEqual(grid.viewportScrollOffset, 0)
        XCTAssertEqual(grid.visibleRow(at: 0).first?.scalar, "B")
    }

    func testPTYEnvironmentAndShellArguments() throws {
        let script = #"""
        printf '%s\n' "$TERM" "$COLORTERM" "$TERM_PROGRAM" "$TERM_PROGRAM_VERSION" "$AXIOM_CUSTOM" "$1"
        """#
        let session = PTYSession(
            executable: "/bin/sh",
            environment: ["TERM": "inherited", "AXIOM_CUSTOM": "inherited"],
            shellArgs: ["-c", script, "axiom-test", "argument with spaces"],
            extraEnvironment: ["AXIOM_CUSTOM": "custom=value"]
        )
        defer { session.terminate() }

        let exited = expectation(description: "Shell exits successfully")
        session.onExit = { code in
            XCTAssertEqual(code, 0)
            exited.fulfill()
        }
        try session.start()
        wait(for: [exited], timeout: 5)

        let lines = session.snapshot().cells.prefix(6).map { cells in
            String(cells.map { Character($0.scalar) }).trimmingCharacters(in: .whitespaces)
        }
        XCTAssertEqual(lines, [
            "xterm-256color", "truecolor", "Axiom", AxiomVersion.current,
            "custom=value", "argument with spaces",
        ])
    }

    func testPTYEnvironmentOverridesTerminalDefaults() throws {
        let session = PTYSession(
            executable: "/bin/sh",
            shellArgs: ["-c", #"test "$TERM_PROGRAM" = "custom-program""#],
            extraEnvironment: ["TERM_PROGRAM": "custom-program"]
        )
        defer { session.terminate() }

        let exited = expectation(description: "Shell sees the terminal program override")
        session.onExit = { code in
            XCTAssertEqual(code, 0)
            exited.fulfill()
        }
        try session.start()
        wait(for: [exited], timeout: 5)
    }

    func testPTYBurstCoalescesOutputNotificationsAndExposesLightweightMetadata() throws {
        let script = #"""
        printf '\033]0;build-title\007\033[?2004h'
        seq 1 40000
        """#
        let session = PTYSession(
            columns: 80,
            rows: 24,
            executable: "/bin/sh",
            arguments: ["-c", script],
            environment: [:]
        )
        defer { session.terminate() }

        let callbacks = Mutex(0)
        session.onOutput = {
            callbacks.withLock { $0 += 1 }
        }
        let exited = expectation(description: "Burst command finishes")
        session.onExit = { code in
            XCTAssertEqual(code, 0)
            exited.fulfill()
        }

        try session.start()
        wait(for: [exited], timeout: 10)

        let notificationCount = callbacks.withLock { $0 }
        XCTAssertGreaterThanOrEqual(notificationCount, 1)
        XCTAssertLessThan(notificationCount, 200)
        XCTAssertEqual(session.title, "build-title")
        XCTAssertTrue(session.bracketedPasteEnabled)
    }

    func testOSC8HyperlinksOSC133PromptMarksScrollbackSearchAndResizeSafety() throws {
        var grid = TerminalGrid(columns: 40, rows: 4, maxScrollbackLines: 50)
        var parser = ANSIVTParser()

        let stream =
            "\u{1B}]133;A\u{07}$ \u{1B}]133;B\u{07}echo first needle\u{1B}]133;C\u{07}\r\n" +
            "link \u{1B}]8;;https://example.com/docs\u{07}docs\u{1B}]8;;\u{07} end\r\n" +
            "plain https://swift.org/guide. ok\r\n" +
            "\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}$ \u{1B}]133;B\u{07}second\u{1B}]133;C\u{07}\r\n" +
            "漢 needle line\r\n" +
            "\u{1B}]133;D;0\u{07}\u{1B}]133;A\u{07}$ live needle"

        parser.feed(Data(stream.utf8), into: &grid)

        // Ensure no escape bytes leaked into any visible or scrollback cell.
        for offset in 0...grid.scrollbackCount {
            for row in grid.visibleRows(scrollbackOffset: offset) {
                for cell in row {
                    XCTAssertNotEqual(cell.scalar.value, 0x1B)
                    XCTAssertNotEqual(cell.scalar.value, 0x07)
                }
            }
        }

        // Scroll back to row 1 containing the OSC 8 hyperlink and row 2 containing the plain URL.
        XCTAssertGreaterThanOrEqual(grid.scrollbackCount, 2)
        let osc8Row = grid.visibleRow(1, scrollbackOffset: grid.scrollbackCount)
        XCTAssertEqual(
            TerminalGrid.detectURL(in: osc8Row, at: 6, hyperlinks: grid.allHyperlinks),
            URL(string: "https://example.com/docs")
        )
        XCTAssertNil(TerminalGrid.detectURL(in: osc8Row, at: 0, hyperlinks: grid.allHyperlinks))

        let plainURLRow = grid.visibleRow(2, scrollbackOffset: grid.scrollbackCount)
        XCTAssertEqual(
            TerminalGrid.detectURL(in: plainURLRow, at: 10, hyperlinks: grid.allHyperlinks),
            URL(string: "https://swift.org/guide")
        )

        // Search finds matches across both scrollback and live rows with accurate columns (including CJK).
        let matches = grid.search("needle")
        XCTAssertEqual(matches.count, 3)
        XCTAssertEqual(matches[0].historyRow, 0)
        XCTAssertEqual(matches[0].startColumn, 13)
        XCTAssertEqual(matches[0].endColumn, 19)
        XCTAssertEqual(matches[1].historyRow, 4)
        XCTAssertEqual(matches[1].startColumn, 3)
        XCTAssertEqual(matches[1].endColumn, 9)
        XCTAssertEqual(matches[2].historyRow, 5)
        XCTAssertEqual(matches[2].startColumn, 7)
        XCTAssertEqual(matches[2].endColumn, 13)

        // OSC 133 prompt marks record all 3 prompts and survive resize cleanly.
        XCTAssertEqual(grid.promptRows, [0, 3, 5])
        grid.resize(columns: 44, rows: 3)
        XCTAssertEqual(grid.promptRows, [0, 3, 5])

        XCTAssertTrue(grid.jumpToPreviousPrompt())
        XCTAssertEqual(grid.viewportScrollOffset, grid.liveRow - 0)
        XCTAssertTrue(grid.jumpToNextPrompt())
        XCTAssertEqual(grid.viewportScrollOffset, 0)
    }
}
