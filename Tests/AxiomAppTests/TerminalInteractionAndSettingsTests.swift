import AppKit
@testable import AxiomApp
import AxiomCore
import AxiomRender
import AxiomTerminal
import Metal
import XCTest

@MainActor
final class TerminalInteractionAndSettingsTests: XCTestCase {
    private let metrics = FontMetrics(terminalConfig: .default)

    private final class BackingScaleWindow: NSWindow {
        var simulatedScale: CGFloat = 2
        override var backingScaleFactor: CGFloat { simulatedScale }
    }

    func testBackingScaleChangeResizesSessionBeforeRendering() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let config = AxiomConfig(lineHeightMultiplier: 1.2)
        let scaledMetrics = FontMetrics(terminalConfig: config)
        let renderer = try MetalTerminalRenderer(device: device, metrics: scaledMetrics)
        let size = CGSize(width: 800, height: 1_000)
        let retina = renderer.gridDimensions(for: size)
        renderer.syncBackingScaleFactor(1)
        let standard = renderer.gridDimensions(for: size)
        XCTAssertNotEqual(retina.rows, standard.rows)

        let terminal = TerminalView(config: config, frame: CGRect(origin: .zero, size: size))
        let window = BackingScaleWindow(
            contentRect: terminal.frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = terminal
        let session = PTYSession()
        terminal.session = session
        XCTAssertEqual(session.snapshot().rows, retina.rows)

        window.simulatedScale = 1
        terminal.viewDidChangeBackingProperties()
        XCTAssertEqual(session.snapshot().rows, standard.rows)
        XCTAssertEqual(session.snapshot().columns, standard.columns)
    }

    func testSelectionStaysOnHistoryLineWhilePTYScrolls() throws {
        let terminal = TerminalView(frame: CGRect(
            x: 0, y: 0,
            width: 16 + 20.5 * metrics.cellWidthPoints,
            height: 16 + 3.5 * metrics.lineHeightPoints
        ))
        let session = PTYSession(
            executable: "/bin/sh",
            arguments: ["-c", #"stty -echo; printf 'first\nbeta\nthird\nfourth\nfifth'; read -r line; printf '\nsixth\nseventh'"#],
            environment: [:]
        )
        defer { session.terminate() }
        terminal.session = session
        let initial = expectation(description: "Initial output scrolls the grid")
        terminal.onSessionOutput = {
            if session.snapshot().liveRow >= 2 {
                terminal.onSessionOutput = nil
                initial.fulfill()
            }
        }
        try session.start()
        wait(for: [initial], timeout: 5)
        try scroll(terminal, units: .line, delta: 1)
        terminal.mouseDown(with: try mouse(.leftMouseDown, in: terminal, row: 0, column: 1, clicks: 2))
        XCTAssertEqual(terminal.selectedText(), "beta")

        let exited = expectation(description: "More output arrives and scrolls the grid")
        session.onExit = { _ in exited.fulfill() }
        session.write("\n")
        wait(for: [exited], timeout: 5)
        XCTAssertEqual(session.snapshot().liveRow, 4)
        XCTAssertEqual(terminal.selectedText(), "beta")
    }

    func testWheelClampsAndKeyboardInputReturnsToBottom() throws {
        let terminal = try makeTerminal()
        let session = try XCTUnwrap(terminal.session)
        XCTAssertEqual(session.snapshot().scrollbackCount, 2)

        try scroll(terminal, units: .line, delta: 1)
        XCTAssertEqual(terminal.scrollbackOffset, 1)
        XCTAssertEqual(session.viewportSnapshot().cells[0][2].scalar, "b")
        try scroll(terminal, units: .line, delta: 20)
        XCTAssertEqual(terminal.scrollbackOffset, 2)
        try scroll(terminal, units: .line, delta: -20)
        XCTAssertEqual(terminal.scrollbackOffset, 0)

        try scroll(terminal, units: .pixel, delta: 1)
        XCTAssertEqual(terminal.scrollbackOffset, 0)
        for _ in 1..<Int(ceil(metrics.lineHeightPoints)) {
            try scroll(terminal, units: .pixel, delta: 1)
        }
        XCTAssertEqual(terminal.scrollbackOffset, 1)

        terminal.mouseDown(with: try mouse(.leftMouseDown, in: terminal, row: 0, column: 2, clicks: 2))
        XCTAssertEqual(terminal.selectedText(), "beta")
        let key = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7
        ))
        terminal.keyDown(with: key)
        XCTAssertEqual(terminal.scrollbackOffset, 0)
        XCTAssertNil(terminal.selectedText())

        try scroll(terminal, units: .line, delta: 1)
        terminal.insertText(NSAttributedString(string: "λ"))
        XCTAssertEqual(terminal.scrollbackOffset, 0)
    }

    func testWheelLeavesAlternateScreenAtBottom() throws {
        let terminal = try makeTerminal(suffix: "\u{1B}[?1049hALT")
        let session = try XCTUnwrap(terminal.session)
        XCTAssertTrue(session.viewportSnapshot().isAlternateScreen)

        try scroll(terminal, units: .line, delta: 2)
        try scroll(terminal, units: .pixel, delta: 200)
        XCTAssertEqual(terminal.scrollbackOffset, 0)
        XCTAssertEqual(session.viewportSnapshot().cells[0][0].scalar, "A")
    }

    func testReverseDragSelectsHistoryAndLiveText() throws {
        let terminal = try makeTerminal()
        try scroll(terminal, units: .line, delta: 1)
        let copy = NSMenuItem(title: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        XCTAssertFalse(terminal.validateUserInterfaceItem(copy))

        terminal.mouseDown(with: try mouse(.leftMouseDown, in: terminal, row: 2, column: 3))
        XCTAssertNil(terminal.selectedText())
        terminal.mouseDragged(with: try mouse(.leftMouseDragged, in: terminal, row: 0, column: 1))
        terminal.mouseUp(with: try mouse(.leftMouseUp, in: terminal, row: 0, column: 1))
        XCTAssertEqual(terminal.selectedText(), " beta\n界 word\nlive")
        XCTAssertTrue(terminal.validateUserInterfaceItem(copy))

        try scroll(terminal, units: .line, delta: -1)
        XCTAssertEqual(terminal.scrollbackOffset, 0)
        XCTAssertEqual(terminal.selectedText(), " beta\n界 word\nlive")
    }

    func testWordAndRowSelectionAndClearScrollback() throws {
        let terminal = try makeTerminal()
        let session = try XCTUnwrap(terminal.session)
        let live = session.snapshot()

        try scroll(terminal, units: .line, delta: 1)
        terminal.mouseDown(with: try mouse(.leftMouseDown, in: terminal, row: 1, column: 1, clicks: 2))
        XCTAssertEqual(terminal.selectedText(), "界")
        terminal.mouseDown(with: try mouse(.leftMouseDown, in: terminal, row: 0, column: 3, clicks: 3))
        XCTAssertEqual(terminal.selectedText(), "  beta")

        terminal.clearScrollback()
        XCTAssertNil(terminal.selectedText())
        XCTAssertEqual(terminal.scrollbackOffset, 0)
        XCTAssertEqual(session.snapshot().scrollbackCount, 0)
        XCTAssertEqual(session.snapshot().cells, live.cells)
        XCTAssertEqual(session.snapshot().cursor, live.cursor)
        try scroll(terminal, units: .line, delta: 20)
        XCTAssertEqual(terminal.scrollbackOffset, 0)
    }

    func testFrameHighlightsBothColumnsOfSelectedWideCharacter() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var atlas = GlyphAtlas(device: device, metrics: metrics)
        let terminal = try makeTerminal()
        let snapshot = try XCTUnwrap(terminal.session).snapshot()
        let theme = EditorTheme.axiomDark

        let frame = TerminalFrameBuilder.build(
            snapshot: snapshot,
            glyphAtlas: &atlas,
            metrics: metrics,
            theme: theme,
            viewportSize: terminal.bounds.size,
            showCursor: false,
            selection: TerminalSelectionRange(startRow: 0, startCol: 0, endRow: 0, endCol: 0)
        )
        XCTAssertEqual(frame.rects.count, 1)
        let highlight = try XCTUnwrap(frame.rects.first)
        XCTAssertEqual(highlight.color, theme.selection.simd)
        XCTAssertEqual(highlight.size.x, Float(2 * metrics.cellWidthPoints), accuracy: 0.01)
        XCTAssertEqual(highlight.size.y, Float(metrics.lineHeightPoints), accuracy: 0.01)
    }

    func testTerminalSettingsRoundTripAndExternalSync() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("config.toml")
        let settings = SettingsWindowController(
            configFileURL: configURL,
            themesDirectory: root.appendingPathComponent("themes")
        )
        settings.selectPane(.terminal)
        XCTAssertEqual(settings.activePane, .terminal)
        XCTAssertEqual(settings.terminalFontFamilyField.placeholderString, AxiomConfig.default.fontFamily)
        XCTAssertEqual(settings.terminalShellArgsField.placeholderString, "-l (default login shell)")

        var notifications = 0
        settings.onConfigChanged = { _ in notifications += 1 }
        settings.terminalFontFamilyField.stringValue = "  Berkeley Mono "
        try commit(settings.terminalFontFamilyField)
        settings.terminalShellArgsField.stringValue = "  -l\t  -i  "
        try commit(settings.terminalShellArgsField)

        let persisted = try String(contentsOf: configURL, encoding: .utf8)
        let config = try AxiomConfig.load(fromTOML: persisted)
        XCTAssertEqual(config.terminalFontFamily, "Berkeley Mono")
        XCTAssertEqual(config.terminalShellArgs, ["-l", "-i"])
        XCTAssertEqual(config, settings.currentConfig)
        XCTAssertEqual(settings.terminalShellArgsField.stringValue, "-l -i")
        XCTAssertEqual(notifications, 2)

        var external = AxiomConfig.default
        external.fontFamily = "Menlo"
        external.terminalFontFamily = "Monaco"
        external.terminalShellArgs = ["--login", "--interactive"]
        settings.applyExternalConfig(external)
        XCTAssertEqual(settings.terminalFontFamilyField.stringValue, "Monaco")
        XCTAssertEqual(settings.terminalFontFamilyField.placeholderString, "Menlo")
        XCTAssertEqual(settings.terminalShellArgsField.stringValue, "--login --interactive")
        XCTAssertEqual(notifications, 2)
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), persisted)

        settings.terminalFontFamilyField.stringValue = " "
        try commit(settings.terminalFontFamilyField)
        XCTAssertNil(settings.currentConfig.terminalFontFamily)
        XCTAssertEqual(settings.terminalFontFamilyField.placeholderString, "Menlo")

        try commit(settings.resetDefaultsButton)
        XCTAssertEqual(notifications, 4)
        XCTAssertEqual(settings.terminalFontFamilyField.stringValue, "")
        XCTAssertEqual(settings.terminalFontFamilyField.placeholderString, AxiomConfig.default.fontFamily)
        XCTAssertEqual(settings.terminalShellArgsField.stringValue, "")
        let reset = try AxiomConfig.load(fromTOML: String(contentsOf: configURL, encoding: .utf8))
        XCTAssertEqual(reset, .default)
    }

    func testClearScrollbackIsTheOnlyDefaultCommandUsingCommandK() throws {
        let registry = CommandRegistry()
        let binding = try XCTUnwrap(KeystrokeBinding.parse("Cmd+K"))
        let matches = registry.allCommands().filter { $0.defaultBinding == binding }
        XCTAssertEqual(matches.map(\.id), ["terminal.clearScrollback"])
        XCTAssertEqual(matches.first?.title, "Clear Scrollback")
        XCTAssertEqual(matches.first?.category, "Terminal")
    }

    func testTerminalFindBarCmdClickLinksAndOSC133PromptNavigation() throws {
        let registry = CommandRegistry()
        XCTAssertEqual(
            registry.command(withID: "terminal.previousPrompt")?.defaultBinding,
            KeystrokeBinding.parse("Cmd+Up")
        )
        XCTAssertEqual(
            registry.command(withID: "terminal.nextPrompt")?.defaultBinding,
            KeystrokeBinding.parse("Cmd+Down")
        )

        let panel = TerminalPanelViewController(theme: .axiomDark, config: .default)
        let frame = NSRect(x: 0, y: 0, width: 640, height: 220)
        panel.view.frame = frame
        let window = NSWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = panel.view
        panel.view.layoutSubtreeIfNeeded()
        defer { window.close() }

        let terminal = panel.terminalView
        let dims = terminal.currentGridDimensions()
        let session = PTYSession(columns: dims.columns, rows: max(4, dims.rows))
        terminal.session = session

        var output = ""
        for idx in 0..<25 {
            output += "\u{1B}]133;A\u{07}prompt-\(idx)> \u{1B}]133;B\u{07}echo item-\(idx)\u{1B}]133;C\u{07}\r\n"
            if idx == 2 {
                output += "scrollback match token\r\n"
            }
            if idx == 24 {
                output += "see \u{1B}]8;;https://axiom.example/osc8\u{07}osc8link\u{1B}]8;;\u{07} and https://axiom.example/plain token\r\n"
            }
        }
        session.injectOutputForTesting(Data(output.utf8))

        // Focus terminal and trigger Cmd+F to open the find bar.
        XCTAssertTrue(window.makeFirstResponder(terminal))
        let cmdF = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        XCTAssertTrue(terminal.performKeyEquivalent(with: cmdF))
        XCTAssertTrue(panel.isFindBarVisible)

        panel.updateSearchQuery("token")
        XCTAssertEqual(panel.searchMatches.count, 2)
        XCTAssertEqual(panel.findMatchCountLabel.stringValue, "2/2")
        XCTAssertEqual(terminal.searchMatches.count, 2)

        // Stepping to next wraps to match 1 (in scrollback) and scrolls the terminal viewport up.
        panel.findNextMatch()
        XCTAssertEqual(panel.activeSearchMatchIndex, 0)
        XCTAssertEqual(panel.findMatchCountLabel.stringValue, "1/2")
        XCTAssertGreaterThan(terminal.scrollbackOffset, 0)

        // Dismissing find bar hides it and clears highlights.
        panel.dismissFindBar()
        XCTAssertFalse(panel.isFindBarVisible)
        XCTAssertTrue(terminal.searchMatches.isEmpty)
        XCTAssertNil(terminal.activeSearchMatch)

        // Scroll back to bottom and verify Cmd+Click opens both OSC 8 and plain HTTPS URLs.
        session.scrollToBottom()
        let snapshot = session.viewportSnapshot()
        let linkRow = try XCTUnwrap(snapshot.cells.firstIndex { cells in
            String(cells.filter { $0.width > 0 }.map { Character($0.scalar) }).contains("osc8link")
        })

        var openedURLs: [URL] = []
        terminal.onOpenURL = { openedURLs.append($0) }

        let osc8ClickPoint = NSPoint(
            x: 8 + (4.5) * metrics.cellWidthPoints,
            y: terminal.bounds.maxY - 8 - (CGFloat(linkRow) + 0.5) * metrics.lineHeightPoints
        )
        let osc8Event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: terminal.convert(osc8ClickPoint, to: nil),
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        terminal.mouseDown(with: osc8Event)
        XCTAssertEqual(openedURLs.last, URL(string: "https://axiom.example/osc8"))

        let plainURLCol = try XCTUnwrap(
            String(snapshot.cells[linkRow].filter { $0.width > 0 }.map { Character($0.scalar) })
                .range(of: "https://axiom.example/plain")
                .map { range in
                    String(snapshot.cells[linkRow].filter { $0.width > 0 }.map { Character($0.scalar) })
                        .distance(from: String(snapshot.cells[linkRow].filter { $0.width > 0 }.map { Character($0.scalar) }).startIndex, to: range.lowerBound)
                }
        )
        let plainClickPoint = NSPoint(
            x: 8 + (CGFloat(plainURLCol) + 2.5) * metrics.cellWidthPoints,
            y: terminal.bounds.maxY - 8 - (CGFloat(linkRow) + 0.5) * metrics.lineHeightPoints
        )
        let plainEvent = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: terminal.convert(plainClickPoint, to: nil),
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        terminal.mouseDown(with: plainEvent)
        XCTAssertEqual(openedURLs.last, URL(string: "https://axiom.example/plain"))

        // Verify Cmd+Up and Cmd+Down jump between OSC 133 prompts in scrollback.
        XCTAssertTrue(window.makeFirstResponder(terminal))
        let upKey = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let downKey = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let cmdUp = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: upKey,
            charactersIgnoringModifiers: upKey, isARepeat: false, keyCode: 126
        ))
        let cmdDown = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: downKey,
            charactersIgnoringModifiers: downKey, isARepeat: false, keyCode: 125
        ))
        let initialOffset = terminal.scrollbackOffset
        XCTAssertTrue(terminal.performKeyEquivalent(with: cmdUp))
        let afterUpOffset = terminal.scrollbackOffset
        XCTAssertGreaterThan(afterUpOffset, initialOffset)
        XCTAssertTrue(terminal.performKeyEquivalent(with: cmdUp))
        XCTAssertGreaterThan(terminal.scrollbackOffset, afterUpOffset)
        XCTAssertTrue(terminal.performKeyEquivalent(with: cmdDown))
        XCTAssertLessThan(terminal.scrollbackOffset, afterUpOffset + 50)
    }

    func testTerminalPausesRenderingWhileHiddenAndResumesWhenUnhidden() async throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 180)
        let host = NSView(frame: frame)
        let terminal = TerminalView(theme: .axiomDark, config: .default, frame: frame)
        host.addSubview(terminal)

        let window = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        terminal.layout()
        let initialDeadline = ContinuousClock.now + .seconds(2)
        while terminal.renderedFrameCount < 1 && ContinuousClock.now < initialDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(terminal.renderedFrameCount, 1)
        let renderedBeforeHide = terminal.renderedFrameCount

        terminal.isHidden = true
        terminal.requestRender()
        terminal.layout()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(terminal.renderedFrameCount, renderedBeforeHide)
        XCTAssertTrue(terminal.hasPendingRender)

        terminal.isHidden = false
        let deadline = ContinuousClock.now + .seconds(2)
        while terminal.renderedFrameCount <= renderedBeforeHide && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(terminal.renderedFrameCount, renderedBeforeHide)

        let beforeAncestorHide = terminal.renderedFrameCount
        host.isHidden = true
        terminal.requestRender()
        terminal.layout()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(terminal.renderedFrameCount, beforeAncestorHide)

        host.isHidden = false
        let resumeDeadline = ContinuousClock.now + .seconds(2)
        while terminal.renderedFrameCount <= beforeAncestorHide && ContinuousClock.now < resumeDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(terminal.renderedFrameCount, beforeAncestorHide)
    }

    private func makeTerminal(suffix: String = "") throws -> TerminalView {
        let terminal = TerminalView(frame: CGRect(
            x: 0, y: 0,
            width: 16 + 20.5 * metrics.cellWidthPoints,
            height: 16 + 3.5 * metrics.lineHeightPoints
        ))
        let session = PTYSession(
            columns: 20,
            rows: 3,
            executable: "/usr/bin/printf",
            arguments: ["%s", "first  \n  beta  \n界 word \nlive tail\nfinal" + suffix],
            environment: [:]
        )
        let exited = expectation(description: "Fixture writes its terminal output and exits")
        session.onExit = { code in
            XCTAssertEqual(code, 0)
            exited.fulfill()
        }
        try session.start()
        wait(for: [exited], timeout: 5)
        terminal.session = session
        return terminal
    }

    private func scroll(_ terminal: TerminalView, units: CGScrollEventUnit, delta: Int32) throws {
        let wheel = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: units, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0
        ))
        let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
        XCTAssertEqual(event.hasPreciseScrollingDeltas, units == .pixel)
        terminal.scrollWheel(with: event)
    }

    private func mouse(
        _ type: NSEvent.EventType,
        in terminal: TerminalView,
        row: Int,
        column: Int,
        clicks: Int = 1
    ) throws -> NSEvent {
        let point = NSPoint(
            x: 8 + (CGFloat(column) + 0.5) * metrics.cellWidthPoints,
            y: terminal.bounds.maxY - 8 - (CGFloat(row) + 0.5) * metrics.lineHeightPoints
        )
        return try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: terminal.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
        ))
    }

    private func commit(_ control: NSControl) throws {
        let action = try XCTUnwrap(control.action)
        let target = try XCTUnwrap(control.target)
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: target, from: control))
    }
}
