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
}
