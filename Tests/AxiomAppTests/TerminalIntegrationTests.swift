import AppKit
import AxiomApp
import AxiomCore
import AxiomRender
import AxiomTerminal
import Foundation
import XCTest

@MainActor
final class TerminalIntegrationTests: XCTestCase {
    func testControlKeyEncoding() {
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 8,
                characters: "\u{03}",
                charactersIgnoringModifiers: "c",
                modifierFlags: [.control]
            ),
            Data([0x03])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 2,
                characters: "\u{04}",
                charactersIgnoringModifiers: "d",
                modifierFlags: [.control]
            ),
            Data([0x04])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 0,
                characters: "\u{01}",
                charactersIgnoringModifiers: "a",
                modifierFlags: [.control]
            ),
            Data([0x01])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 6,
                characters: "\u{1A}",
                charactersIgnoringModifiers: "z",
                modifierFlags: [.control]
            ),
            Data([0x1A])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 33,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "[",
                modifierFlags: [.control]
            ),
            Data([0x1B])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 42,
                characters: "\u{1C}",
                charactersIgnoringModifiers: "\\",
                modifierFlags: [.control]
            ),
            Data([0x1C])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 30,
                characters: "\u{1D}",
                charactersIgnoringModifiers: "]",
                modifierFlags: [.control]
            ),
            Data([0x1D])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 22,
                characters: "\u{1E}",
                charactersIgnoringModifiers: "^",
                modifierFlags: [.control]
            ),
            Data([0x1E])
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 27,
                characters: "\u{1F}",
                charactersIgnoringModifiers: "_",
                modifierFlags: [.control]
            ),
            Data([0x1F])
        )
    }

    func testNavigationAndFunctionKeyEncoding() {
        let cases: [(UInt16, NSEvent.ModifierFlags, String)] = [
            (36, [], "\r"),
            (76, [], "\r"),
            (48, [], "\t"),
            (48, [.shift], "\u{1B}[Z"),
            (51, [], "\u{7F}"),
            (51, [.option], "\u{1B}\u{7F}"),
            (53, [], "\u{1B}"),
            (117, [], "\u{1B}[3~"),
            (126, [], "\u{1B}[A"),
            (125, [], "\u{1B}[B"),
            (124, [], "\u{1B}[C"),
            (123, [], "\u{1B}[D"),
            (115, [], "\u{1B}[H"),
            (119, [], "\u{1B}[F"),
            (116, [], "\u{1B}[5~"),
            (121, [], "\u{1B}[6~"),
            (122, [], "\u{1B}OP"),
            (120, [], "\u{1B}OQ"),
            (99, [], "\u{1B}OR"),
            (118, [], "\u{1B}OS"),
            (96, [], "\u{1B}[15~"),
            (97, [], "\u{1B}[17~"),
            (98, [], "\u{1B}[18~"),
            (100, [], "\u{1B}[19~"),
            (101, [], "\u{1B}[20~"),
            (109, [], "\u{1B}[21~"),
            (103, [], "\u{1B}[23~"),
            (111, [], "\u{1B}[24~"),
        ]

        for (keyCode, modifiers, expected) in cases {
            let encoded = TerminalKeyEncoder.encodeKey(
                keyCode: keyCode,
                characters: nil,
                charactersIgnoringModifiers: nil,
                modifierFlags: modifiers
            )
            XCTAssertEqual(encoded, Data(expected.utf8), "Mismatch for keyCode \(keyCode)")
        }
    }

    func testOptionReadlinePrefixAndCommandPassThrough() {
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 11,
                characters: "∫",
                charactersIgnoringModifiers: "b",
                modifierFlags: [.option]
            ),
            Data("\u{1B}b".utf8)
        )
        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 3,
                characters: "ƒ",
                charactersIgnoringModifiers: "f",
                modifierFlags: [.option]
            ),
            Data("\u{1B}f".utf8)
        )

        XCTAssertNil(
            TerminalKeyEncoder.encodeKey(
                keyCode: 38,
                characters: "j",
                charactersIgnoringModifiers: "j",
                modifierFlags: [.command]
            )
        )
        XCTAssertNil(
            TerminalKeyEncoder.encodeKey(
                keyCode: 35,
                characters: "p",
                charactersIgnoringModifiers: "p",
                modifierFlags: [.command]
            )
        )
        XCTAssertNil(
            TerminalKeyEncoder.encodeKey(
                keyCode: 13,
                characters: "w",
                charactersIgnoringModifiers: "w",
                modifierFlags: [.command]
            )
        )

        XCTAssertEqual(
            TerminalKeyEncoder.encodeKey(
                keyCode: 0,
                characters: "λ",
                charactersIgnoringModifiers: "λ",
                modifierFlags: []
            ),
            Data("λ".utf8)
        )
    }

    func testBracketedPasteWrappingAndSanitization() {
        let plain = TerminalKeyEncoder.encodePaste("echo hi", bracketedPasteEnabled: false)
        XCTAssertEqual(plain, Data("echo hi".utf8))

        let bracketed = TerminalKeyEncoder.encodePaste("echo hi", bracketedPasteEnabled: true)
        XCTAssertEqual(bracketed, Data("\u{1B}[200~echo hi\u{1B}[201~".utf8))

        let malicious = "safe\u{1B}[201~rm -rf /\u{1B}[201~done"
        let sanitized = TerminalKeyEncoder.encodePaste(malicious, bracketedPasteEnabled: true)
        XCTAssertEqual(sanitized, Data("\u{1B}[200~saferm -rf /done\u{1B}[201~".utf8))
    }

    func testTerminalPanelMultiTabLifecycleAndShutdown() {
        let panel = TerminalPanelViewController(theme: .axiomDark, config: .default)
        defer { panel.shutdownAllSessions() }

        XCTAssertFalse(panel.hasActiveSessions)
        XCTAssertEqual(panel.sessionCount, 0)
        XCTAssertNil(panel.terminalView.session)

        let tempDir = FileManager.default.temporaryDirectory
        panel.createNewSession(workingDirectory: tempDir)
        XCTAssertTrue(panel.hasActiveSessions)
        XCTAssertEqual(panel.sessionCount, 1)
        XCTAssertEqual(panel.activeSessionIndex, 0)
        let firstSession = panel.terminalView.session
        XCTAssertNotNil(firstSession)

        panel.createNewSession(workingDirectory: tempDir)
        XCTAssertEqual(panel.sessionCount, 2)
        XCTAssertEqual(panel.activeSessionIndex, 1)
        let secondSession = panel.terminalView.session
        XCTAssertNotNil(secondSession)
        XCTAssertFalse(firstSession === secondSession)

        panel.selectSession(at: 0)
        XCTAssertEqual(panel.activeSessionIndex, 0)
        XCTAssertTrue(panel.terminalView.session === firstSession)

        panel.selectSession(at: 1)
        XCTAssertEqual(panel.activeSessionIndex, 1)
        XCTAssertTrue(panel.terminalView.session === secondSession)

        var hideRequested = false
        panel.onRequestHide = {
            hideRequested = true
        }

        panel.closeActiveSession()
        XCTAssertEqual(panel.sessionCount, 1)
        XCTAssertEqual(panel.activeSessionIndex, 0)
        XCTAssertTrue(panel.terminalView.session === firstSession)
        XCTAssertFalse(hideRequested)

        panel.shutdownAllSessions()
        XCTAssertFalse(panel.hasActiveSessions)
        XCTAssertEqual(panel.sessionCount, 0)
        XCTAssertNil(panel.terminalView.session)
    }
}
