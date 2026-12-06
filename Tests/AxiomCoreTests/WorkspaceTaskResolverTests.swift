import AxiomCore
import Foundation
import XCTest

final class WorkspaceTaskResolverTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .appending(path: "axiom-task-resolver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testConfigOverridesAutoDetection() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// swift-tools-version: 6.4\n".write(
            to: root.appending(path: "Package.swift"),
            atomically: true,
            encoding: .utf8
        )

        var config = AxiomConfig.default
        config.buildCommand = "  swift build -c release  "
        config.testCommand = "swift test --filter FastTests"

        let buildTask = WorkspaceTaskResolver.resolveTask(.build, config: config, workspaceRoot: root)
        XCTAssertEqual(
            buildTask,
            ResolvedWorkspaceTask(
                kind: .build,
                command: "swift build -c release",
                sourceDescription: "config.toml"
            )
        )

        let testTask = WorkspaceTaskResolver.resolveTask(.test, config: config, workspaceRoot: root)
        XCTAssertEqual(
            testTask,
            ResolvedWorkspaceTask(
                kind: .test,
                command: "swift test --filter FastTests",
                sourceDescription: "config.toml"
            )
        )
    }

    func testWhitespaceOnlyConfigFallsBackToAutoDetection() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "[package]\nname = \"demo\"\n".write(
            to: root.appending(path: "Cargo.toml"),
            atomically: true,
            encoding: .utf8
        )

        var config = AxiomConfig.default
        config.buildCommand = "   \t\n"

        let buildTask = WorkspaceTaskResolver.resolveTask(.build, config: config, workspaceRoot: root)
        XCTAssertEqual(
            buildTask,
            ResolvedWorkspaceTask(kind: .build, command: "cargo build", sourceDescription: "Cargo.toml")
        )
    }

    func testAutoDetectsPackageSwift() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "".write(to: root.appending(path: "Package.swift"), atomically: true, encoding: .utf8)

        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .build, command: "swift build", sourceDescription: "Package.swift")
        )
        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .test, command: "swift test", sourceDescription: "Package.swift")
        )
    }

    func testAutoDetectsCargoToml() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "".write(to: root.appending(path: "Cargo.toml"), atomically: true, encoding: .utf8)

        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .build, command: "cargo build", sourceDescription: "Cargo.toml")
        )
        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .test, command: "cargo test", sourceDescription: "Cargo.toml")
        )
    }

    func testAutoDetectsMakefileAndLowercaseMakefile() throws {
        let upperRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: upperRoot) }
        try "all:\n\t@true\n".write(to: upperRoot.appending(path: "Makefile"), atomically: true, encoding: .utf8)

        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: upperRoot),
            ResolvedWorkspaceTask(kind: .build, command: "make", sourceDescription: "Makefile")
        )
        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: upperRoot),
            ResolvedWorkspaceTask(kind: .test, command: "make test", sourceDescription: "Makefile")
        )

        let lowerRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: lowerRoot) }
        try "all:\n\t@true\n".write(to: lowerRoot.appending(path: "makefile"), atomically: true, encoding: .utf8)

        let lowerBuild = WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: lowerRoot)
        XCTAssertEqual(lowerBuild?.command, "make")
        let lowerTest = WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: lowerRoot)
        XCTAssertEqual(lowerTest?.command, "make test")
    }

    func testAutoDetectsPackageJSONAndReturnsNilForUnknownDirectory() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try "{}\n".write(to: root.appending(path: "package.json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .build, command: "npm run build", sourceDescription: "package.json")
        )
        XCTAssertEqual(
            WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: root),
            ResolvedWorkspaceTask(kind: .test, command: "npm test", sourceDescription: "package.json")
        )

        let emptyRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: emptyRoot) }
        XCTAssertNil(WorkspaceTaskResolver.resolveTask(.build, config: .default, workspaceRoot: emptyRoot))
        XCTAssertNil(WorkspaceTaskResolver.resolveTask(.test, config: .default, workspaceRoot: nil))
    }

    func testExtractFileLineLocationAcrossCompilerAndTestFormats() {
        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(
                from: "Sources/Foo.swift:42:13: error: cannot find 'bar' in scope"
            ),
            FileLineLocation(path: "Sources/Foo.swift", line: 42, column: 13)
        )

        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(from: "   --> src/main.rs:18:5"),
            FileLineLocation(path: "src/main.rs", line: 18, column: 5)
        )

        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(
                from: "/Users/dev/project/include/parser.h:7:1: warning: unused variable"
            ),
            FileLineLocation(path: "/Users/dev/project/include/parser.h", line: 7, column: 1)
        )

        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(
                from: "Test failed at Tests/MyTests.swift:99: XCTAssertEqual failed"
            ),
            FileLineLocation(path: "Tests/MyTests.swift", line: 99, column: nil)
        )

        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(
                from: "  in (./Sources/App/Main.swift:10:2)"
            ),
            FileLineLocation(path: "./Sources/App/Main.swift", line: 10, column: 2)
        )

        XCTAssertNil(WorkspaceTaskResolver.extractFileLineLocation(from: "Listening on https://example.com:8080/health"))
        XCTAssertNil(WorkspaceTaskResolver.extractFileLineLocation(from: "12:34:56 build completed in 0.4s"))
        XCTAssertNil(WorkspaceTaskResolver.extractFileLineLocation(from: "No file references here"))
    }
    func testAbsoluteDiagnosticPathsPreserveSpaces() {
        let path = "/tmp/Example Project/main.swift"
        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(from: "\(path):12:3: error"),
            FileLineLocation(path: path, line: 12, column: 3)
        )
        XCTAssertEqual(
            WorkspaceTaskResolver.extractFileLineLocation(from: "  --> \(path):12"),
            FileLineLocation(path: path, line: 12)
        )
    }

}
