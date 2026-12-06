import AxiomFS
import Foundation
import XCTest

final class WorkspaceFileOperationsTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("axiom-file-ops-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testCreateFileAndDirectoryAndDuplicateRejection() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let folderURL = try WorkspaceFileOperations.createDirectory(
            named: "Sources",
            in: root,
            workspaceRoot: root
        )
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)

        let fileURL = try WorkspaceFileOperations.createFile(
            named: "Main.swift",
            in: folderURL,
            workspaceRoot: root
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        XCTAssertThrowsError(
            try WorkspaceFileOperations.createFile(named: "Main.swift", in: folderURL, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .alreadyExists)
        }

        XCTAssertThrowsError(
            try WorkspaceFileOperations.createDirectory(named: "Sources", in: root, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .alreadyExists)
        }
    }

    func testRenameItemAndDuplicateTargetRejection() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try WorkspaceFileOperations.createFile(named: "Alpha.swift", in: root, workspaceRoot: root)
        _ = try WorkspaceFileOperations.createFile(named: "Beta.swift", in: root, workspaceRoot: root)
        try "hello".write(to: first, atomically: true, encoding: .utf8)

        XCTAssertThrowsError(
            try WorkspaceFileOperations.renameItem(at: first, to: "Beta.swift", workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .alreadyExists)
        }

        let renamed = try WorkspaceFileOperations.renameItem(at: first, to: "Gamma.swift", workspaceRoot: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
        XCTAssertEqual(try String(contentsOf: renamed, encoding: .utf8), "hello")
    }

    func testTrashItemRemovesFileAndRejectsMissingItem() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = try WorkspaceFileOperations.createFile(named: "Temp.txt", in: root, workspaceRoot: root)
        let trashedURL = try WorkspaceFileOperations.trashItem(at: fileURL, workspaceRoot: root)
        defer {
            if let trashedURL {
                try? FileManager.default.removeItem(at: trashedURL)
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

        XCTAssertThrowsError(
            try WorkspaceFileOperations.trashItem(at: fileURL, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .notFound)
        }
    }

    func testInvalidNamesAreRejected() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let invalidNames = ["", ".", "..", "sub/file.txt", "bad:name.txt"]
        for name in invalidNames {
            XCTAssertThrowsError(
                try WorkspaceFileOperations.createFile(named: name, in: root, workspaceRoot: root)
            ) { error in
                XCTAssertEqual(error as? WorkspaceFileOperationError, .invalidName)
            }
            XCTAssertThrowsError(
                try WorkspaceFileOperations.createDirectory(named: name, in: root, workspaceRoot: root)
            ) { error in
                XCTAssertEqual(error as? WorkspaceFileOperationError, .invalidName)
            }
        }
    }

    func testWorkspaceRootBoundaryAndSymlinkEscapeRejection() throws {
        let root = try makeTempDirectory()
        let outside = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        XCTAssertThrowsError(
            try WorkspaceFileOperations.createFile(named: "escape.txt", in: outside, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }

        XCTAssertThrowsError(
            try WorkspaceFileOperations.renameItem(at: root, to: "Other", workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }

        XCTAssertThrowsError(
            try WorkspaceFileOperations.trashItem(at: root, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }

        let escapeLink = root.appendingPathComponent("escape-link")
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outside)

        XCTAssertThrowsError(
            try WorkspaceFileOperations.createFile(named: "pwn.txt", in: escapeLink, workspaceRoot: root)
        ) { error in
            XCTAssertEqual(error as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }
    }
    func testRenameAndTrashDanglingSymlinkEntries() throws {
        let root = try makeTempDirectory()
        let outside = try makeTempDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }

        let fileManager = FileManager.default
        let broken = root.appendingPathComponent("broken")
        try fileManager.createSymbolicLink(atPath: broken.path, withDestinationPath: "missing")
        let renamed = try WorkspaceFileOperations.renameItem(at: broken, to: "renamed", workspaceRoot: root)
        XCTAssertThrowsError(try fileManager.destinationOfSymbolicLink(atPath: broken.path))
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: renamed.path), "missing")
        let trashed = try WorkspaceFileOperations.trashItem(at: renamed, workspaceRoot: root)
        defer {
            if let trashed { try? fileManager.removeItem(at: trashed) }
        }
        XCTAssertThrowsError(try fileManager.destinationOfSymbolicLink(atPath: renamed.path))
        XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: XCTUnwrap(trashed).path), "missing")

        let escape = root.appendingPathComponent("escape")
        try fileManager.createSymbolicLink(at: escape, withDestinationURL: outside)
        let outsideLink = outside.appendingPathComponent("broken")
        try fileManager.createSymbolicLink(atPath: outsideLink.path, withDestinationPath: "missing")
        let escapedLink = escape.appendingPathComponent("broken")
        XCTAssertThrowsError(try WorkspaceFileOperations.renameItem(at: escapedLink, to: "renamed", workspaceRoot: root)) {
            XCTAssertEqual($0 as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }
        XCTAssertThrowsError(try WorkspaceFileOperations.trashItem(at: escapedLink, workspaceRoot: root)) {
            XCTAssertEqual($0 as? WorkspaceFileOperationError, .outsideWorkspaceRoot)
        }
    }

}
