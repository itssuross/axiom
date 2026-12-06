import AppKit
import AxiomCore
import Darwin
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--version") || arguments.contains("-v") {
    print("Axiom \(AxiomVersion.current)")
    exit(0)
}

if arguments.contains("--help") || arguments.contains("-h") {
    print("""
    Axiom \(AxiomVersion.current)
    Usage: axiom [file or folder ...]
      -h, --help     Show this help
      -v, --version  Show the version
    """)
    exit(0)
}

let paths = arguments.filter { !$0.hasPrefix("-") }.map {
    URL(fileURLWithPath: $0).standardizedFileURL
}
let executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath()
let bundleURL = executableURL?.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let launchGuard = "AXIOM_LAUNCHED_BY_LAUNCH_SERVICES"
if let bundleURL, bundleURL.pathExtension == "app",
   Bundle(url: bundleURL)?.executableURL?.resolvingSymlinksInPath() == executableURL,
   getppid() != 1, ProcessInfo.processInfo.environment[launchGuard] != "1"
{
    let launch = Process()
    launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    var options = ["-a", bundleURL.path, "--env", "\(launchGuard)=1"]
    if let path = ProcessInfo.processInfo.environment["PATH"] {
        options += ["--env", "PATH=\(path)"]
    }
    if !paths.isEmpty {
        options += ["-n", "--args"] + paths.map(\.path)
    }
    launch.arguments = options
    do {
        try launch.run()
        launch.waitUntilExit()
        exit(launch.terminationStatus)
    } catch {
        FileHandle.standardError.write(Data("Axiom could not launch: \(error.localizedDescription)\n".utf8))
        exit(EXIT_FAILURE)
    }
}

var initialDirectoryURL: URL?
var initialFileURLs: [URL] = []

for url in paths {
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
