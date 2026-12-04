import AppKit
import AxiomCore
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") || arguments.contains("-v") {
    print("Axiom \(AxiomVersion.current)")
    exit(0)
}

let initialFileURLs = arguments
    .filter { !$0.hasPrefix("-") }
    .map { URL(fileURLWithPath: $0).standardizedFileURL }

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let delegate = AppDelegate(initialFileURLs: initialFileURLs)
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
