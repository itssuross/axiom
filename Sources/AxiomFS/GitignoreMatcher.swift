import Foundation

public struct GitignoreMatcher: Sendable, Equatable {
    private enum GlobToken: Sendable, Equatable {
        case literal(Unicode.Scalar)
        case anyChar
        case star
        case doubleStar
        case doubleStarSlash
        case charClass(negated: Bool, ranges: [ClosedRange<Unicode.Scalar>], singles: [Unicode.Scalar])
    }

    private struct Rule: Sendable, Equatable {
        let baseDirectory: String
        let scopedStart: Int
        let tokens: [GlobToken]
        let isNegated: Bool
        let directoryOnly: Bool
        let isAnchored: Bool
    }

    internal struct ScanScratch: Sendable {
        fileprivate var path: [Unicode.Scalar] = []
        fileprivate var rows = MatchRows()

        var pathLength: Int { path.count }

        mutating func appendComponent(_ name: String) -> Int {
            if !path.isEmpty { path.append("/") }
            let nameStart = path.count
            path.append(contentsOf: name.unicodeScalars)
            return nameStart
        }

        mutating func restorePath(to length: Int) {
            path.removeLast(path.count - length)
        }
    }

    fileprivate struct MatchRows: Sendable {
        var storage: [UInt8] = []

        mutating func prepare(rowLength: Int) {
            let additional = 2 * rowLength - storage.count
            if additional > 0 {
                storage.append(contentsOf: repeatElement(0, count: additional))
            }
        }
    }

    private var rules: [Rule]

    public init(includeDefaults: Bool = true) {
        self.rules = []
        if includeDefaults {
            self = self.addingRules([".git", ".DS_Store"], baseDirectory: "")
        }
    }

    public init(content: String, baseDirectory: String = "", includeDefaults: Bool = true) {
        self.init(includeDefaults: includeDefaults)
        self = self.addingRules(from: content, baseDirectory: baseDirectory)
    }

    public func addingRules(from content: String, baseDirectory: String = "") -> GitignoreMatcher {
        let lines = content.unicodeScalars.split(separator: "\n").map(String.init)
        return addingRules(lines, baseDirectory: baseDirectory)
    }

    public func addingRules(_ lines: [String], baseDirectory: String = "") -> GitignoreMatcher {
        var copy = self
        let normalizedBase = Self.normalizePath(baseDirectory)
        let scopedStart = normalizedBase.isEmpty ? 0 : normalizedBase.unicodeScalars.count + 1
        for line in lines {
            if let rule = Self.parseRule(line, baseDirectory: normalizedBase, scopedStart: scopedStart) {
                copy.rules.append(rule)
            }
        }
        return copy
    }

    public func isIgnored(relativePath: String, isDirectory: Bool) -> Bool {
        let normalized = Self.normalizePath(relativePath)
        guard !normalized.isEmpty else { return false }

        var scratch = ScanScratch()
        var searchIndex = normalized.startIndex
        while let slashIndex = normalized[searchIndex...].firstIndex(of: "/") {
            if evaluateSinglePath(normalized[..<slashIndex], isDirectory: true, scratch: &scratch) {
                return true
            }
            searchIndex = normalized.index(after: slashIndex)
        }

        return evaluateSinglePath(normalized[...], isDirectory: isDirectory, scratch: &scratch)
    }

    internal func isIgnoredInAdmittedDirectory(nameStart: Int, isDirectory: Bool, scratch: inout ScanScratch) -> Bool {
        for rule in rules.reversed() where !rule.directoryOnly || isDirectory {
            let start = rule.isAnchored ? rule.scopedStart : nameStart
            if Self.matches(tokens: rule.tokens, scalars: scratch.path[start...], rows: &scratch.rows) {
                return !rule.isNegated
            }
        }
        return false
    }

    private func evaluateSinglePath(_ path: Substring, isDirectory: Bool, scratch: inout ScanScratch) -> Bool {
        scratch.path.removeAll(keepingCapacity: true)
        scratch.path.append(contentsOf: path.unicodeScalars)
        let nameStart = path.lastIndex(of: "/").map {
            scratch.path.count - path[path.index(after: $0)...].unicodeScalars.count
        }
        for rule in rules.reversed() where !rule.directoryOnly || isDirectory {
            guard let scopedPath = Self.scopedPath(path, baseDirectory: rule.baseDirectory) else { continue }
            let scopedStart = scratch.path.count - scopedPath.unicodeScalars.count
            let start = rule.isAnchored ? scopedStart : max(scopedStart, nameStart ?? 0)
            if Self.matches(tokens: rule.tokens, scalars: scratch.path[start...], rows: &scratch.rows) {
                return !rule.isNegated
            }
        }
        return false
    }

    private static func normalizePath(_ path: String) -> String {
        var start = path.startIndex
        var end = path.endIndex
        while start < end && path[start] == "/" {
            start = path.index(after: start)
        }
        while end > start && path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return String(path[start..<end])
    }

    private static func scopedPath(_ path: Substring, baseDirectory: String) -> Substring? {
        if baseDirectory.isEmpty {
            return path[...]
        }
        guard path.count > baseDirectory.count,
              path.hasPrefix(baseDirectory) else {
            return nil
        }
        let slashIndex = path.index(path.startIndex, offsetBy: baseDirectory.count)
        guard path[slashIndex] == "/" else {
            return nil
        }
        return path[path.index(after: slashIndex)...]
    }

    private static func parseRule(_ rawLine: String, baseDirectory: String, scopedStart: Int) -> Rule? {
        var line = rawLine
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        line = stripTrailingUnescapedSpaces(line)
        guard !line.isEmpty else { return nil }
        if line.first == "#" {
            return nil
        }

        var isNegated = false
        if line.first == "!" {
            isNegated = true
            line.removeFirst()
        }
        guard !line.isEmpty else { return nil }

        var directoryOnly = false
        if line.hasSuffix("/") && !isEscapedSuffix(line) {
            directoryOnly = true
            line.removeLast()
        }
        guard !line.isEmpty else { return nil }

        var isAnchored = false
        if line.first == "/" {
            isAnchored = true
            line.removeFirst()
        } else if line.contains("/") {
            isAnchored = true
        }
        guard !line.isEmpty else { return nil }

        let tokens = compileGlob(line)
        return Rule(
            baseDirectory: baseDirectory,
            scopedStart: scopedStart,
            tokens: tokens,
            isNegated: isNegated,
            directoryOnly: directoryOnly,
            isAnchored: isAnchored
        )
    }

    private static func stripTrailingUnescapedSpaces(_ line: String) -> String {
        var scalars = Array(line.unicodeScalars)
        while let last = scalars.last, last == " " {
            var backslashCount = 0
            var idx = scalars.count - 2
            while idx >= 0 && scalars[idx] == "\\" {
                backslashCount += 1
                idx -= 1
            }
            if backslashCount % 2 == 1 {
                break
            }
            scalars.removeLast()
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func isEscapedSuffix(_ line: String) -> Bool {
        let scalars = Array(line.unicodeScalars)
        guard scalars.count >= 2 else { return false }
        var backslashCount = 0
        var idx = scalars.count - 2
        while idx >= 0 && scalars[idx] == "\\" {
            backslashCount += 1
            idx -= 1
        }
        return backslashCount % 2 == 1
    }

    private static func compileGlob(_ pattern: String) -> [GlobToken] {
        let scalars = Array(pattern.unicodeScalars)
        let count = scalars.count
        var tokens: [GlobToken] = []
        var i = 0

        while i < count {
            let scalar = scalars[i]
            if scalar == "\\" {
                if i + 1 < count {
                    tokens.append(.literal(scalars[i + 1]))
                    i += 2
                } else {
                    tokens.append(.literal(scalar))
                    i += 1
                }
                continue
            }

            if scalar == "*" {
                let start = i
                repeat { i += 1 } while i < count && scalars[i] == "*"
                let atSegmentStart = tokens.isEmpty || tokens.last == .literal("/")
                if i - start >= 2 && atSegmentStart {
                    if i == count {
                        tokens.append(.doubleStar)
                        continue
                    }
                    if scalars[i] == "/" {
                        tokens.append(.doubleStarSlash)
                        i += 1
                        continue
                    }
                }
                tokens.append(.star)
                continue
            }

            if scalar == "?" {
                tokens.append(.anyChar)
                i += 1
                continue
            }

            if scalar == "[" {
                if let (token, nextIndex) = parseCharClass(scalars, from: i) {
                    tokens.append(token)
                    i = nextIndex
                    continue
                }
            }

            tokens.append(.literal(scalar))
            i += 1
        }

        return tokens
    }

    private static func parseCharClass(
        _ scalars: [Unicode.Scalar],
        from startIndex: Int
    ) -> (GlobToken, Int)? {
        let count = scalars.count
        var i = startIndex + 1
        guard i < count else { return nil }

        var negated = false
        if scalars[i] == "!" || scalars[i] == "^" {
            negated = true
            i += 1
        }

        var ranges: [ClosedRange<Unicode.Scalar>] = []
        var singles: [Unicode.Scalar] = []
        var firstItem = true

        while i < count {
            if scalars[i] == "]" && !firstItem {
                return (.charClass(negated: negated, ranges: ranges, singles: singles), i + 1)
            }
            firstItem = false

            let item: Unicode.Scalar
            if scalars[i] == "\\" && i + 1 < count {
                item = scalars[i + 1]
                i += 2
            } else {
                item = scalars[i]
                i += 1
            }

            if i + 1 < count && scalars[i] == "-" && scalars[i + 1] != "]" {
                i += 1
                let endScalar: Unicode.Scalar
                if scalars[i] == "\\" && i + 1 < count {
                    endScalar = scalars[i + 1]
                    i += 2
                } else {
                    endScalar = scalars[i]
                    i += 1
                }
                if item <= endScalar {
                    ranges.append(item...endScalar)
                }
            } else {
                singles.append(item)
            }
        }

        return nil
    }

    private static func matches(tokens: [GlobToken], scalars: ArraySlice<Unicode.Scalar>, rows: inout MatchRows) -> Bool {
        if case .literal(let first) = tokens.first, scalars.first != first { return false }

        let n = scalars.count
        let start = scalars.startIndex
        let rowLength = n + 1
        rows.prepare(rowLength: rowLength)

        return rows.storage.withUnsafeMutableBufferPointer { storage in
            var current = UnsafeMutableBufferPointer(rebasing: storage[..<rowLength])
            var next = UnsafeMutableBufferPointer(rebasing: storage[rowLength..<(2 * rowLength)])
            for i in 0...n { current[i] = 0 }
            current[0] = 1

            for token in tokens {
                for i in 0...n { next[i] = 0 }
                switch token {
                case .literal(let expected):
                    for i in 0..<n where current[i] != 0 && scalars[start + i] == expected {
                        next[i + 1] = 1
                    }
                case .anyChar:
                    for i in 0..<n where current[i] != 0 && scalars[start + i] != "/" {
                        next[i + 1] = 1
                    }
                case .star:
                    var active = false
                    for i in 0...n {
                        if current[i] != 0 { active = true }
                        if active { next[i] = 1 }
                        if i < n && scalars[start + i] == "/" { active = false }
                    }
                case .doubleStar:
                    var active = false
                    for i in 0...n {
                        if current[i] != 0 { active = true }
                        if active { next[i] = 1 }
                    }
                case .doubleStarSlash:
                    var active = false
                    for i in 0...n {
                        if current[i] != 0 {
                            active = true
                            next[i] = 1
                        }
                        if active && i < n && scalars[start + i] == "/" {
                            next[i + 1] = 1
                        }
                    }
                case .charClass(let negated, let ranges, let singles):
                    for i in 0..<n where current[i] != 0 && scalars[start + i] != "/" {
                        let s = scalars[start + i]
                        let inClass = singles.contains(s) || ranges.contains { $0.contains(s) }
                        if inClass != negated {
                            next[i + 1] = 1
                        }
                    }
                }
                swap(&current, &next)
            }

            return current[n] != 0
        }
    }
}
