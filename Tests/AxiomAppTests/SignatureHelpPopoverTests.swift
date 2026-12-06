import AppKit
@testable import AxiomApp
import AxiomLSP
import XCTest

@MainActor
final class SignatureHelpPopoverTests: XCTestCase {
    func testSignatureHighlightAndPopoverDismissal() throws {
        let help = try JSONDecoder().decode(LSPSignatureHelp.self, from: Data(
            #"{"signatures":[{"label":"f(😀, next: Int)","parameters":[{"label":[2,4]},{"label":"next: Int"}],"activeParameter":0},{"label":"f()"}],"activeParameter":1}"#.utf8
        ))
        let signature = try XCTUnwrap(help.signatures.first)
        let active = try XCTUnwrap(SignatureHelpPopoverController.activeParameterRange(in: signature, fallback: 1))
        XCTAssertEqual((signature.label as NSString).substring(with: active), "😀")

        let editor = EditorView(controller: EditorController())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 280),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = editor
        window.orderFront(nil)
        let controller = SignatureHelpPopoverController()
        controller.show(help, in: editor)
        XCTAssertTrue(controller.isShown)
        controller.cycle(by: 1)
        XCTAssertTrue(controller.isShown)
        controller.dismiss()
        XCTAssertFalse(controller.isShown)
    }
}
