import AxiomCore
import Foundation
import XCTest

final class RecentWorkspacesStoreTests: XCTestCase {
    func testRecordingPersistsMostRecentFirstAndDeduplicatesStandardizedPaths() throws {
        try withTemporaryDirectory { root in
            let file = root.appending(path: "state/recent-workspaces.json")
            let store = RecentWorkspacesStore(fileURL: file)
            let first = try makeFolder("First", in: root)
            let second = try makeFolder("Second", in: root)
            let start = Date(timeIntervalSince1970: 100)
            let reopened = start.addingTimeInterval(2)

            try store.recordWorkspace(at: first, openedAt: start)
            try store.recordWorkspace(at: second, openedAt: start.addingTimeInterval(1))
            XCTAssertEqual(store.loadEntries().map(\.name), ["Second", "First"])

            let alternate = URL(fileURLWithPath: "\(root.path)/Second/../First", isDirectory: true)
            XCTAssertNotEqual(alternate.path, first.path)
            try store.recordWorkspace(at: alternate, openedAt: reopened)

            let entries = RecentWorkspacesStore(fileURL: file).loadEntries()
            XCTAssertEqual(entries.map(\.id), [first.standardizedFileURL.path, second.standardizedFileURL.path])
            XCTAssertEqual(entries.map(\.name), ["First", "Second"])
            XCTAssertEqual(entries.first?.lastOpenedISO8601, reopened.ISO8601Format())
        }
    }

    func testTruncatesToMaximumEntries() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"), maxEntries: 2)
            for name in ["First", "Second", "Third"] {
                try store.recordWorkspace(at: makeFolder(name, in: root))
            }
            XCTAssertEqual(store.loadEntries().map(\.name), ["Third", "Second"])
        }
    }

    func testPruningSkipsDeletedFoldersAndPathsReplacedByFiles() throws {
        try withTemporaryDirectory { root in
            let store = RecentWorkspacesStore(fileURL: root.appending(path: "recent.json"))
            let existing = try makeFolder("Existing", in: root)
            let replaced = try makeFolder("Replaced", in: root)
            let deleted = try makeFolder("Deleted", in: root)
            for folder in [existing, replaced, deleted] {
                try store.recordWorkspace(at: folder)
            }
            try FileManager.default.removeItem(at: deleted)
            try FileManager.default.removeItem(at: replaced)
            try Data().write(to: replaced)

            XCTAssertEqual(store.loadEntries().map(\.name), ["Existing"])
            XCTAssertEqual(store.loadEntries(pruningMissing: false).map(\.name), ["Deleted", "Replaced", "Existing"])
        }
    }

    func testRecoversFromCorruptJSONAndClearsToAnEmptyArray() throws {
        try withTemporaryDirectory { root in
            let file = root.appending(path: "recent.json")
            let store = RecentWorkspacesStore(fileURL: file)
            XCTAssertTrue(store.loadEntries().isEmpty)
            try Data("invalid JSON".utf8).write(to: file)
            XCTAssertTrue(store.loadEntries(pruningMissing: false).isEmpty)

            try store.recordWorkspace(at: makeFolder("Recovered", in: root))
            XCTAssertEqual(store.loadEntries().map(\.name), ["Recovered"])
            try store.clear()
            let entries = try JSONDecoder().decode([RecentWorkspaceEntry].self, from: Data(contentsOf: file))
            XCTAssertEqual(entries, [])
        }
    }

    func testConcurrentRecordsFromStoreCopiesPreserveBothEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "recent.json")
        let first = try makeFolder("First", in: root)
        let second = try makeFolder("Second", in: root)

        async let firstRecord: Void = RecentWorkspacesStore(fileURL: file).recordWorkspace(at: first)
        async let secondRecord: Void = RecentWorkspacesStore(fileURL: file).recordWorkspace(at: second)
        _ = try await (firstRecord, secondRecord)

        XCTAssertEqual(Set(RecentWorkspacesStore(fileURL: file).loadEntries().map(\.name)), ["First", "Second"])
    }

    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func makeFolder(_ name: String, in root: URL) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}
