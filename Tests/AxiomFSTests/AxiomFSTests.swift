@testable import AxiomFS
import Dispatch
import Foundation
import Synchronization
import XCTest

final class AxiomFSTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-fs-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testGitignoreDefaultExclusionsAndNegation() {
        let matcher = GitignoreMatcher()
        XCTAssertTrue(matcher.isIgnored(relativePath: ".git", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: ".git/HEAD", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: ".DS_Store", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "nested/.DS_Store", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "README.md", isDirectory: false))

        let negated = matcher.addingRules(from: "!.DS_Store\n")
        XCTAssertFalse(negated.isIgnored(relativePath: ".DS_Store", isDirectory: false))
        XCTAssertTrue(negated.isIgnored(relativePath: ".git", isDirectory: true))
    }

    func testGitignoreWildcardsAnchoredAndComments() {
        let rules = """
        # Comment line
        
        \\#literal-hash.txt
        *.o
        build/
        /root.txt
        temp.log
        file?.txt
        log[0-9].txt
        """
        let matcher = GitignoreMatcher(content: rules)

        XCTAssertTrue(matcher.isIgnored(relativePath: "#literal-hash.txt", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "main.o", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "src/main.o", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "src/main.swift", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "build", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "build/output.o", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "build", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "root.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "sub/root.txt", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "temp.log", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a/b/temp.log", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "file1.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "file12.txt", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "log3.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "loga.txt", isDirectory: false))
    }

    func testGitignoreDoubleStarAndNegation() {
        let rules = """
        **/generated
        docs/**
        a/**/b.txt
        *.log
        !important.log
        """
        let matcher = GitignoreMatcher(content: rules)

        XCTAssertTrue(matcher.isIgnored(relativePath: "generated", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "src/generated", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "src/deep/generated", isDirectory: false))

        XCTAssertFalse(matcher.isIgnored(relativePath: "docs", isDirectory: true))
        XCTAssertTrue(matcher.isIgnored(relativePath: "docs/index.md", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "docs/api/ref.md", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "a/b.txt", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a/x/b.txt", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "a/x/y/b.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "a/x/c.txt", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "debug.log", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "important.log", isDirectory: false))
    }

    func testGitignoreNestedDirectoryScoping() {
        let matcher = GitignoreMatcher(content: "*.tmp\n")
            .addingRules(from: "*.local\n/only-here.txt\n", baseDirectory: "packages/app")

        XCTAssertTrue(matcher.isIgnored(relativePath: "root.tmp", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/app/foo.local", isDirectory: false))
        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/app/sub/bar.local", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/other/foo.local", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "foo.local", isDirectory: false))

        XCTAssertTrue(matcher.isIgnored(relativePath: "packages/app/only-here.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "packages/app/sub/only-here.txt", isDirectory: false))
        XCTAssertFalse(matcher.isIgnored(relativePath: "only-here.txt", isDirectory: false))
    }

    func testDirectoryScannerTreeSortingSymlinksAndNestedGitignore() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("build"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Sources/Beta"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Sources/alpha"), withIntermediateDirectories: true)

        try "HEAD".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try "artifact".write(to: root.appendingPathComponent("build/out.bin"), atomically: true, encoding: .utf8)
        try "build/\n*.o\n".write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try "*.secret\n".write(to: root.appendingPathComponent("Sources/.gitignore"), atomically: true, encoding: .utf8)

        try "root".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "obj".write(to: root.appendingPathComponent("temp.o"), atomically: true, encoding: .utf8)
        try "f2".write(to: root.appendingPathComponent("file2.txt"), atomically: true, encoding: .utf8)
        try "f10".write(to: root.appendingPathComponent("file10.txt"), atomically: true, encoding: .utf8)
        try "a".write(to: root.appendingPathComponent("Sources/alpha/Main.swift"), atomically: true, encoding: .utf8)
        try "s".write(to: root.appendingPathComponent("Sources/alpha/token.secret"), atomically: true, encoding: .utf8)
        try "b".write(to: root.appendingPathComponent("Sources/Beta/Helper.swift"), atomically: true, encoding: .utf8)
        try "ok".write(to: root.appendingPathComponent("root.secret"), atomically: true, encoding: .utf8)

        let symlinkURL = root.appendingPathComponent("link-readme.md")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: root.appendingPathComponent("README.md"))

        let index = try DirectoryScanner.scan(rootURL: root)

        XCTAssertEqual(index.rootURL, root)
        XCTAssertEqual(index.rootNode.relativePath, "")
        XCTAssertEqual(index.rootNode.kind, .directory)

        let topNames = index.rootNode.children.map(\.name)
        XCTAssertEqual(
            topNames,
            ["Sources", ".gitignore", "file2.txt", "file10.txt", "link-readme.md", "README.md", "root.secret"]
        )

        let symlinkNode = try XCTUnwrap(index.rootNode.children.first { $0.name == "link-readme.md" })
        XCTAssertEqual(symlinkNode.kind, .symlink)

        let sourcesNode = try XCTUnwrap(index.rootNode.children.first { $0.name == "Sources" })
        XCTAssertEqual(sourcesNode.kind, .directory)
        XCTAssertEqual(sourcesNode.children.map(\.name), ["alpha", "Beta", ".gitignore"])

        let alphaNode = try XCTUnwrap(sourcesNode.children.first { $0.name == "alpha" })
        XCTAssertEqual(alphaNode.children.map(\.name), ["Main.swift"])

        let allRelativePaths = index.allFiles.map(\.relativePath)
        XCTAssertFalse(allRelativePaths.contains { $0 == ".git" || $0.hasPrefix(".git/") })
        XCTAssertFalse(allRelativePaths.contains { $0 == "build" || $0.hasPrefix("build/") })
        XCTAssertFalse(allRelativePaths.contains("temp.o"))
        XCTAssertFalse(allRelativePaths.contains("Sources/alpha/token.secret"))
        XCTAssertTrue(allRelativePaths.contains(".gitignore"))
        XCTAssertTrue(allRelativePaths.contains("root.secret"))
        XCTAssertTrue(allRelativePaths.contains("link-readme.md"))
        XCTAssertTrue(allRelativePaths.contains("Sources/alpha/Main.swift"))
        XCTAssertTrue(allRelativePaths.contains("Sources/Beta/Helper.swift"))
        XCTAssertTrue(index.allFiles.allSatisfy { $0.kind == .file || $0.kind == .symlink })

        let filteredIndex = try DirectoryScanner.scan(
            rootURL: root,
            additionalIgnoreRules: ["*.md"]
        )
        XCTAssertFalse(filteredIndex.allFiles.contains { $0.relativePath == "README.md" })
        XCTAssertFalse(filteredIndex.allFiles.contains { $0.relativePath == "link-readme.md" })
        XCTAssertTrue(filteredIndex.allFiles.contains { $0.relativePath == "Sources/alpha/Main.swift" })
    }

    func testMeasureDeepDirectoryScanWithScopedIgnoreRules() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fileManager = FileManager.default
        var directory = root
        var keepPaths: Set<String> = []
        for depth in 0..<12 {
            let blocked = directory.appending(path: "blocked", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: blocked, withIntermediateDirectories: true)
            try Data().write(to: blocked.appending(path: "keep.tmp"))
            let rootRules = depth == 0 ? "*.tmp\n!blocked/keep.tmp\n" : ""
            try (rootRules + "!keep.tmp\n/private[0-9].txt\n").write(
                to: directory.appending(path: ".gitignore"), atomically: true, encoding: .utf8
            )
            for entry in 0..<40 {
                try Data().write(to: directory.appending(path: "discard-\(entry).tmp"))
            }
            try Data().write(to: directory.appending(path: "private3.txt"))
            let keep = directory.appending(path: "keep.tmp")
            try Data().write(to: keep)
            keepPaths.insert(String(keep.path.dropFirst(root.path.count + 1)))

            directory = directory.appending(path: "nested", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: directory.appending(path: "private3.txt"))
        keepPaths.insert(String(directory.appending(path: "private3.txt").path.dropFirst(root.path.count + 1)))

        measure(metrics: [XCTClockMetric()]) {
            do {
                let index = try DirectoryScanner.scan(rootURL: root, additionalIgnoreRules: ["blocked/"])
                let visible = Set(index.allFiles.filter { $0.name != ".gitignore" }.map(\.relativePath))
                XCTAssertEqual(visible, keepPaths)
            } catch {
                XCTFail("Directory scan failed: \(error)")
            }
        }
    }

    func testFileSystemWatcherDetectsFileCreationAndModification() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let targetURL = root.appendingPathComponent("watched.txt")
        let expectedPath = targetURL.standardizedFileURL.resolvingSymlinksInPath().path

        let expectation = expectation(description: "FSEvents delivers created/modified file path")
        let fulfilled = Mutex(false)

        let watcher = FileSystemWatcher(rootURL: root, latency: 0.05) { batch in
            let matched = batch.changedPaths.contains { path in
                path == expectedPath || path.hasSuffix("/watched.txt")
            }
            guard matched else { return }
            let shouldFulfill = fulfilled.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
            if shouldFulfill {
                expectation.fulfill()
            }
        }

        watcher.start()
        defer { watcher.stop() }

        try "initial".write(to: targetURL, atomically: true, encoding: .utf8)
        try "updated".write(to: targetURL, atomically: true, encoding: .utf8)

        wait(for: [expectation], timeout: 5.0)
        watcher.stop()
    }
    func testWatcherReportsRootWhenAncestorMoves() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let parent = root.appending(path: "parent")
        let child = parent.appending(path: "child")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let expectedPath = child.standardizedFileURL.resolvingSymlinksInPath().path
        let ready = expectation(description: "FSEvents is observing the child directory")
        ready.assertForOverFulfill = false
        let changed = expectation(description: "FSEvents reports the original watch root")
        changed.assertForOverFulfill = false
        let watcher = FileSystemWatcher(rootURL: child) { batch in
            if batch.changedPaths.contains(where: { $0.hasSuffix("/ready.txt") }) {
                ready.fulfill()
            }
            if batch.requiresFullRescan && batch.changedPaths.contains(expectedPath) {
                changed.fulfill()
            }
        }
        watcher.start()
        defer { watcher.stop() }

        try Data().write(to: child.appending(path: "ready.txt"))
        wait(for: [ready], timeout: 5)

        let move = Process()
        move.executableURL = URL(fileURLWithPath: "/bin/mv")
        move.arguments = [parent.path, root.appending(path: "renamed").path]
        try move.run()
        move.waitUntilExit()
        XCTAssertEqual(move.terminationStatus, 0)
        wait(for: [changed], timeout: 5)
    }

    func testCRLFGitignoreRulesAndDoubleStarPathComponents() {
        let matcher = GitignoreMatcher(content: "*.o\r\n*.tmp\r\na/x**y\r\nb/**/y\r\n")
        for path in ["a.o", "a.tmp", "a/x123y", "b/y", "b/x/sub/y"] {
            XCTAssertTrue(matcher.isIgnored(relativePath: path, isDirectory: false), path)
        }
        XCTAssertFalse(matcher.isIgnored(relativePath: "a/x/sub/y", isDirectory: false))
    }

    func testWatcherSerializesOverlappingStartStopAndStreamGenerations() {
        let lifecycle = WatchStreamLifecycle<Int>()
        let events = Mutex<[String]>([])
        let configuring = DispatchSemaphore(value: 0)
        let finishConfiguring = DispatchSemaphore(value: 0)
        let stopping = DispatchSemaphore(value: 0)
        let overlap = DispatchGroup()
        let queue = DispatchQueue.global()

        let dispose: @Sendable (Int, Bool) -> Void = { id, started in
            events.withLock { log in
                if started { log.append("stop \(id)") }
                log.append(contentsOf: ["invalidate \(id)", "release \(id)"])
            }
        }

        queue.async(group: overlap) {
            lifecycle.start(
                create: {
                    events.withLock { $0.append("create 1") }
                    return 1
                },
                configure: { _ in
                    events.withLock { $0.append("configure 1") }
                    configuring.signal()
                    if finishConfiguring.wait(timeout: .now() + 5) == .timedOut {
                        events.withLock { $0.append("configure timed out") }
                    }
                },
                start: { _ in
                    events.withLock { $0.append("start 1") }
                    return true
                },
                dispose: dispose
            )
        }
        XCTAssertEqual(configuring.wait(timeout: .now() + 5), .success)
        queue.async(group: overlap) {
            stopping.signal()
            lifecycle.stop(dispose: dispose)
        }
        XCTAssertEqual(stopping.wait(timeout: .now() + 5), .success)
        finishConfiguring.signal()
        XCTAssertEqual(overlap.wait(timeout: .now() + 5), .success)

        lifecycle.start(
            create: {
                events.withLock { $0.append("create 2") }
                return 2
            },
            configure: { _ in events.withLock { $0.append("configure 2") } },
            start: { _ in
                events.withLock { $0.append("start 2") }
                return true
            },
            dispose: dispose
        )
        XCTAssertEqual(events.withLock { $0.last }, "start 2")
        lifecycle.stop(dispose: dispose)
        lifecycle.stop(dispose: dispose)
        XCTAssertEqual(events.withLock { $0 }, [
            "create 1", "configure 1", "start 1", "stop 1", "invalidate 1", "release 1",
            "create 2", "configure 2", "start 2", "stop 2", "invalidate 2", "release 2",
        ])
    }

}
