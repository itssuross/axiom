import AppKit
import AxiomCore
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") || arguments.contains("-v") {
    print("Axiom \(AxiomVersion.current)")
    exit(0)
}

var initialDirectoryURL: URL?
var initialFileURLs: [URL] = []

for arg in arguments where !arg.hasPrefix("-") {
    let url = URL(fileURLWithPath: arg).standardizedFileURL
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
        if initialDirectoryURL == nil {
            initialDirectoryURL = url
        }
    } else {
        initialFileURLs.append(url)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let delegate = AppDelegate(
    initialDirectoryURL: initialDirectoryURL,
    initialFileURLs: initialFileURLs
)
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
