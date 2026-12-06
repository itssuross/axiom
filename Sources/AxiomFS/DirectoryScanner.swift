import Darwin
import Foundation

public enum DirectoryScannerError: Error, Sendable, Equatable {
    case failedToOpenDirectory(path: String, errno: Int32)
    case getattrlistbulkFailed(path: String, errno: Int32)
}

public struct DirectoryScanner: Sendable {
    private static let bulkBufferSize = 64 * 1024

    private struct RawEntry {
        let name: String
        let kind: FileNodeKind
    }

    public static func scan(
        rootURL: URL,
        additionalIgnoreRules: [String] = [],
        cancellation: ProjectScanCancellation? = nil
    ) throws -> ProjectIndex {
        try cancellation?.check()
        let standardizedRoot = rootURL.standardizedFileURL
        var baseMatcher = GitignoreMatcher(includeDefaults: true)
        if !additionalIgnoreRules.isEmpty {
            baseMatcher = baseMatcher.addingRules(additionalIgnoreRules, baseDirectory: "")
        }

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bulkBufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var allFiles: [FileNode] = []
        var ignoreScratch = GitignoreMatcher.ScanScratch()
        let children = try scanDirectory(
            url: standardizedRoot,
            relativePath: "",
            matcher: baseMatcher,
            ignoreScratch: &ignoreScratch,
            buffer: buffer,
            allFiles: &allFiles,
            isRoot: true,
            cancellation: cancellation
        )

        try cancellation?.check()
        allFiles.sort { lhs, rhs in
            switch lhs.relativePath.localizedStandardCompare(rhs.relativePath) {
            case .orderedAscending:
                return true
            case .orderedDescending:
                return false
            case .orderedSame:
                return lhs.relativePath < rhs.relativePath
            }
        }

        try cancellation?.check()
        let rootNode = FileNode(
            name: standardizedRoot.lastPathComponent,
            relativePath: "",
            url: standardizedRoot,
            kind: .directory,
            children: children
        )

        return ProjectIndex(
            rootURL: standardizedRoot,
            rootNode: rootNode,
            allFiles: allFiles
        )
    }

    private static func scanDirectory(
        url: URL,
        relativePath: String,
        matcher: GitignoreMatcher,
        ignoreScratch: inout GitignoreMatcher.ScanScratch,
        buffer: UnsafeMutableRawPointer,
        allFiles: inout [FileNode],
        isRoot: Bool,
        cancellation: ProjectScanCancellation?
    ) throws -> [FileNode] {
        try cancellation?.check()
        let path = url.path
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 {
            if isRoot {
                throw DirectoryScannerError.failedToOpenDirectory(path: path, errno: errno)
            }
            return []
        }
        defer { close(fd) }

        let entries = try readEntriesBulk(fd: fd, path: path, buffer: buffer, cancellation: cancellation)

        var localMatcher = matcher
        if entries.contains(where: { $0.name == ".gitignore" && $0.kind != .directory }) {
            let gitignoreURL = url.appendingPathComponent(".gitignore", isDirectory: false)
            if let content = try? String(contentsOf: gitignoreURL, encoding: .utf8) {
                localMatcher = localMatcher.addingRules(from: content, baseDirectory: relativePath)
            }
        }

        var nodes: [FileNode] = []
        nodes.reserveCapacity(entries.count)

        let parentPathLength = ignoreScratch.pathLength
        for entry in entries {
            try cancellation?.check()
            let nameStart = ignoreScratch.appendComponent(entry.name)
            defer { ignoreScratch.restorePath(to: parentPathLength) }
            let isDir = entry.kind == .directory
            if localMatcher.isIgnoredInAdmittedDirectory(nameStart: nameStart, isDirectory: isDir, scratch: &ignoreScratch) {
                continue
            }

            let entryRelPath = relativePath.isEmpty ? entry.name : "\(relativePath)/\(entry.name)"
            let entryURL = url.appendingPathComponent(entry.name, isDirectory: isDir)
            if isDir {
                let childNodes = try scanDirectory(
                    url: entryURL,
                    relativePath: entryRelPath,
                    matcher: localMatcher,
                    ignoreScratch: &ignoreScratch,
                    buffer: buffer,
                    allFiles: &allFiles,
                    isRoot: false,
                    cancellation: cancellation
                )
                nodes.append(
                    FileNode(
                        name: entry.name,
                        relativePath: entryRelPath,
                        url: entryURL,
                        kind: .directory,
                        children: childNodes
                    )
                )
            } else {
                let node = FileNode(
                    name: entry.name,
                    relativePath: entryRelPath,
                    url: entryURL,
                    kind: entry.kind,
                    children: []
                )
                nodes.append(node)
                allFiles.append(node)
            }
        }

        nodes.sort(by: FileNode.sortOrder)
        return nodes
    }

    private static func readEntriesBulk(
        fd: Int32,
        path: String,
        buffer: UnsafeMutableRawPointer,
        cancellation: ProjectScanCancellation?
    ) throws -> [RawEntry] {
        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE)

        var entries: [RawEntry] = []

        while true {
            try cancellation?.check()
            let count = getattrlistbulk(fd, &attrList, buffer, bulkBufferSize, 0)
            if count == 0 {
                break
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                throw DirectoryScannerError.getattrlistbulkFailed(path: path, errno: errno)
            }

            // Kernel layout per entry: [UInt32 length][attribute_set_t returned][attrreference_t name][fsobj_type_t objtype][...variable data]
            var entryPtr = buffer
            for _ in 0..<count {
                let entryLength = Int(entryPtr.loadUnaligned(as: UInt32.self))
                var fieldPtr = entryPtr.advanced(by: MemoryLayout<UInt32>.size)

                let returnedAttrs = fieldPtr.loadUnaligned(as: attribute_set_t.self)
                fieldPtr = fieldPtr.advanced(by: MemoryLayout<attribute_set_t>.size)

                if (returnedAttrs.commonattr & attrgroup_t(ATTR_CMN_ERROR)) != 0 {
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<UInt32>.size)
                }

                var entryName: String?
                if (returnedAttrs.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                    let nameRef = fieldPtr.loadUnaligned(as: attrreference_t.self)
                    let namePtr = fieldPtr.advanced(by: Int(nameRef.attr_dataoffset))
                    entryName = String(cString: namePtr.assumingMemoryBound(to: CChar.self))
                    fieldPtr = fieldPtr.advanced(by: MemoryLayout<attrreference_t>.size)
                }

                var entryKind: FileNodeKind?
                if (returnedAttrs.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                    let objType = fieldPtr.loadUnaligned(as: fsobj_type_t.self)
                    switch objType {
                    case fsobj_type_t(VREG.rawValue):
                        entryKind = .file
                    case fsobj_type_t(VDIR.rawValue):
                        entryKind = .directory
                    case fsobj_type_t(VLNK.rawValue):
                        entryKind = .symlink
                    default:
                        entryKind = nil
                    }
                }

                if let name = entryName,
                   let kind = entryKind,
                   name != ".",
                   name != ".." {
                    entries.append(RawEntry(name: name, kind: kind))
                }

                entryPtr = entryPtr.advanced(by: entryLength)
            }
        }

        return entries
    }
}
