public struct TOMLParser: Sendable {
    public static func parse(_ source: String) throws -> [String: TOMLValue] {
        var parser = ParserState(source: source)
        return try parser.parseDocument()
    }
}

private struct ParserState {
    private let scalars: [Unicode.Scalar]
    private var index: Int = 0
    private var line: Int = 1
    private var root: [String: TOMLValue] = [:]
    private var currentTablePath: [String] = []
    private var explicitTables: Set<[String]> = []
    private var inlineTables: Set<[String]> = []

    init(source: String) {
        self.scalars = Array(source.unicodeScalars)
    }

    private var isAtEnd: Bool {
        index >= scalars.count
    }

    private var current: Unicode.Scalar? {
        isAtEnd ? nil : scalars[index]
    }

    private mutating func advance() -> Unicode.Scalar? {
        guard !isAtEnd else { return nil }
        let scalar = scalars[index]
        index += 1
        if scalar == "\n" {
            line += 1
        }
        return scalar
    }

    private mutating func skipHorizontalWhitespace() {
        while let scalar = current, scalar == " " || scalar == "\t" {
            index += 1
        }
    }

    private mutating func skipComment() {
        guard current == "#" else { return }
        while let scalar = current, scalar != "\n" && scalar != "\r" {
            index += 1
        }
    }

    private mutating func skipWhitespaceAndComments() {
        while let scalar = current {
            if scalar == " " || scalar == "\t" || scalar == "\r" {
                index += 1
            } else if scalar == "\n" {
                index += 1
                line += 1
            } else if scalar == "#" {
                skipComment()
            } else {
                break
            }
        }
    }

    private mutating func expectEndOfLine() throws {
        skipHorizontalWhitespace()
        skipComment()
        guard let scalar = current else { return }
        if scalar == "\r" {
            index += 1
            if current == "\n" {
                index += 1
                line += 1
            }
        } else if scalar == "\n" {
            index += 1
            line += 1
        } else {
            throw TOMLParseError(line: line, message: "Unexpected trailing character '\(scalar)'")
        }
    }

    mutating func parseDocument() throws -> [String: TOMLValue] {
        while true {
            skipWhitespaceAndComments()
            guard let scalar = current else { break }

            if scalar == "[" {
                try parseTableHeader()
            } else {
                try parseKeyValuePair()
            }
        }
        return root
    }

    private mutating func parseTableHeader() throws {
        let headerLine = line
        _ = advance()
        skipHorizontalWhitespace()
        let path = try parseKeyPath()
        skipHorizontalWhitespace()
        guard current == "]" else {
            throw TOMLParseError(line: headerLine, message: "Expected ']' to close table header")
        }
        _ = advance()
        try expectEndOfLine()

        if explicitTables.contains(path) {
            throw TOMLParseError(line: headerLine, message: "Duplicate table '[\(path.joined(separator: "."))]'")
        }
        try rejectInlineTableExtension(at: path, includingLeaf: true, closedTables: inlineTables, line: headerLine)
        explicitTables.insert(path)
        try ensureTable(at: path, into: &root, line: headerLine)
        currentTablePath = path
    }

    private mutating func parseKeyValuePair() throws {
        let keyLine = line
        let keyPath = try parseKeyPath()
        skipHorizontalWhitespace()
        guard current == "=" else {
            throw TOMLParseError(line: keyLine, message: "Expected '=' after key")
        }
        _ = advance()
        skipHorizontalWhitespace()
        let value = try parseValue()
        try expectEndOfLine()

        let fullPath = currentTablePath + keyPath
        try rejectInlineTableExtension(at: fullPath, closedTables: inlineTables, line: keyLine)
        try insertValue(value, at: fullPath, into: &root, line: keyLine)
        if case .table = value { inlineTables.insert(fullPath) }
    }

    private mutating func parseKeyPath() throws -> [String] {
        var path: [String] = []
        path.append(try parseSingleKey())
        while true {
            skipHorizontalWhitespace()
            guard current == "." else { break }
            _ = advance()
            skipHorizontalWhitespace()
            path.append(try parseSingleKey())
        }
        return path
    }

    private mutating func parseSingleKey() throws -> String {
        guard let scalar = current else {
            throw TOMLParseError(line: line, message: "Expected key")
        }
        if scalar == "\"" {
            return try parseBasicString()
        }
        if scalar == "'" {
            return try parseLiteralString()
        }
        var result = ""
        while let ch = current, Self.isBareKeyScalar(ch) {
            result.unicodeScalars.append(ch)
            index += 1
        }
        guard !result.isEmpty else {
            throw TOMLParseError(line: line, message: "Invalid key character '\(scalar)'")
        }
        return result
    }

    private static func isBareKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x41 && v <= 0x5A)
            || (v >= 0x61 && v <= 0x7A)
            || (v >= 0x30 && v <= 0x39)
            || v == 0x2D
            || v == 0x5F
    }

    private func hasPrefix(_ scalar: Unicode.Scalar, count: Int) -> Bool {
        guard index + count <= scalars.count else { return false }
        for offset in 0..<count where scalars[index + offset] != scalar {
            return false
        }
        return true
    }

    private mutating func parseValue() throws -> TOMLValue {
        guard let scalar = current else {
            throw TOMLParseError(line: line, message: "Expected value")
        }
        switch scalar {
        case "\"":
            if hasPrefix("\"", count: 3) {
                return .string(try parseMultilineBasicString())
            }
            return .string(try parseBasicString())
        case "'":
            if hasPrefix("'", count: 3) {
                return .string(try parseMultilineLiteralString())
            }
            return .string(try parseLiteralString())
        case "[":
            return try parseArray()
        case "{":
            return try parseInlineTable()
        default:
            return try parsePrimitive()
        }
    }

    private mutating func parseBasicString() throws -> String {
        let startLine = line
        _ = advance()
        var result = ""
        while let scalar = current {
            if scalar == "\"" {
                _ = advance()
                return result
            }
            if scalar == "\n" || scalar == "\r" {
                throw TOMLParseError(line: startLine, message: "Unterminated basic string")
            }
            if scalar == "\\" {
                _ = advance()
                result.unicodeScalars.append(try parseEscapeSequence(startLine: startLine))
            } else {
                result.unicodeScalars.append(scalar)
                index += 1
            }
        }
        throw TOMLParseError(line: startLine, message: "Unterminated basic string")
    }

    private mutating func parseEscapeSequence(startLine: Int) throws -> Unicode.Scalar {
        guard let escaped = advance() else {
            throw TOMLParseError(line: startLine, message: "Unterminated escape sequence")
        }
        switch escaped {
        case "b": return "\u{08}"
        case "t": return "\t"
        case "n": return "\n"
        case "f": return "\u{0C}"
        case "r": return "\r"
        case "\"": return "\""
        case "\\": return "\\"
        case "u": return try parseUnicodeEscape(digits: 4)
        case "U": return try parseUnicodeEscape(digits: 8)
        default:
            throw TOMLParseError(line: line, message: "Invalid escape sequence '\\\(escaped)'")
        }
    }

    private mutating func trimImmediateNewline() {
        if current == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" {
            _ = advance()
            _ = advance()
        } else if current == "\n" {
            _ = advance()
        }
    }

    private mutating func parseMultilineBasicString() throws -> String {
        let startLine = line
        _ = advance()
        _ = advance()
        _ = advance()
        trimImmediateNewline()
        var result = ""
        while let scalar = current {
            if scalar == "\"" {
                var quoteCount = 0
                while current == "\"" {
                    _ = advance()
                    quoteCount += 1
                }
                if quoteCount < 3 {
                    result.append(String(repeating: "\"", count: quoteCount))
                } else if quoteCount <= 5 {
                    result.append(String(repeating: "\"", count: quoteCount - 3))
                    return result
                } else {
                    throw TOMLParseError(line: line, message: "Too many consecutive quotes in multiline basic string")
                }
            } else if scalar == "\\" {
                _ = advance()
                var probe = index
                while probe < scalars.count && (scalars[probe] == " " || scalars[probe] == "\t") {
                    probe += 1
                }
                let isLineEndingBackslash = probe < scalars.count && (
                    scalars[probe] == "\n"
                        || (scalars[probe] == "\r" && probe + 1 < scalars.count && scalars[probe + 1] == "\n")
                )
                if isLineEndingBackslash {
                    while let ws = current {
                        if ws == " " || ws == "\t" || ws == "\n" {
                            _ = advance()
                        } else if ws == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" {
                            _ = advance()
                            _ = advance()
                        } else {
                            break
                        }
                    }
                } else {
                    result.unicodeScalars.append(try parseEscapeSequence(startLine: startLine))
                }
            } else if scalar == "\r" {
                if index + 1 < scalars.count, scalars[index + 1] == "\n" {
                    _ = advance()
                    _ = advance()
                    result.unicodeScalars.append("\r")
                    result.unicodeScalars.append("\n")
                } else {
                    throw TOMLParseError(line: line, message: "Bare carriage return in multiline basic string")
                }
            } else {
                result.unicodeScalars.append(scalar)
                _ = advance()
            }
        }
        throw TOMLParseError(line: startLine, message: "Unterminated multiline basic string")
    }

    private mutating func parseMultilineLiteralString() throws -> String {
        let startLine = line
        _ = advance()
        _ = advance()
        _ = advance()
        trimImmediateNewline()
        var result = ""
        while let scalar = current {
            if scalar == "'" {
                var quoteCount = 0
                while current == "'" {
                    _ = advance()
                    quoteCount += 1
                }
                if quoteCount < 3 {
                    result.append(String(repeating: "'", count: quoteCount))
                } else if quoteCount <= 5 {
                    result.append(String(repeating: "'", count: quoteCount - 3))
                    return result
                } else {
                    throw TOMLParseError(line: line, message: "Too many consecutive quotes in multiline literal string")
                }
            } else if scalar == "\r" {
                if index + 1 < scalars.count, scalars[index + 1] == "\n" {
                    _ = advance()
                    _ = advance()
                    result.unicodeScalars.append("\r")
                    result.unicodeScalars.append("\n")
                } else {
                    throw TOMLParseError(line: line, message: "Bare carriage return in multiline literal string")
                }
            } else {
                result.unicodeScalars.append(scalar)
                _ = advance()
            }
        }
        throw TOMLParseError(line: startLine, message: "Unterminated multiline literal string")
    }

    private mutating func parseUnicodeEscape(digits: Int) throws -> Unicode.Scalar {
        var hex = ""
        hex.reserveCapacity(digits)
        for _ in 0..<digits {
            guard let scalar = advance() else {
                throw TOMLParseError(line: line, message: "Incomplete unicode escape")
            }
            guard scalar.isASCII, Self.isDigit(UInt8(scalar.value), radix: 16) else {
                throw TOMLParseError(line: line, message: "Invalid hexadecimal digit in unicode escape")
            }
            hex.unicodeScalars.append(scalar)
        }
        guard let codePoint = UInt32(hex, radix: 16), let unicodeScalar = Unicode.Scalar(codePoint) else {
            throw TOMLParseError(line: line, message: "Invalid unicode scalar '\\u\(hex)'")
        }
        return unicodeScalar
    }

    private mutating func parseLiteralString() throws -> String {
        let startLine = line
        _ = advance()
        var result = ""
        while let scalar = current {
            if scalar == "'" {
                _ = advance()
                return result
            }
            if scalar == "\n" || scalar == "\r" {
                throw TOMLParseError(line: startLine, message: "Unterminated literal string")
            }
            result.unicodeScalars.append(scalar)
            index += 1
        }
        throw TOMLParseError(line: startLine, message: "Unterminated literal string")
    }

    private mutating func parseArray() throws -> TOMLValue {
        let startLine = line
        _ = advance()
        var elements: [TOMLValue] = []

        while true {
            skipWhitespaceAndComments()
            guard let scalar = current else {
                throw TOMLParseError(line: startLine, message: "Unterminated array")
            }
            if scalar == "]" {
                _ = advance()
                return .array(elements)
            }
            elements.append(try parseValue())
            skipWhitespaceAndComments()
            if current == "," {
                _ = advance()
            } else if current == "]" {
                _ = advance()
                return .array(elements)
            } else {
                throw TOMLParseError(line: line, message: "Expected ',' or ']' in array")
            }
        }
    }

    private mutating func parseInlineTable() throws -> TOMLValue {
        let startLine = line
        _ = advance()
        var table: [String: TOMLValue] = [:]
        var closedTables: Set<[String]> = []

        skipHorizontalWhitespace()
        if current == "}" {
            _ = advance()
            return .table(table)
        }

        while true {
            skipHorizontalWhitespace()
            guard let scalar = current, scalar != "\n" && scalar != "\r" else {
                throw TOMLParseError(line: startLine, message: "Unterminated inline table")
            }
            let keyLine = line
            let keyPath = try parseKeyPath()
            skipHorizontalWhitespace()
            guard current == "=" else {
                throw TOMLParseError(line: keyLine, message: "Expected '=' in inline table")
            }
            _ = advance()
            skipHorizontalWhitespace()
            let value = try parseValue()
            try rejectInlineTableExtension(at: keyPath, closedTables: closedTables, line: keyLine)
            try insertValue(value, at: keyPath, into: &table, line: keyLine)
            if case .table = value { closedTables.insert(keyPath) }
            skipHorizontalWhitespace()
            if current == "," {
                _ = advance()
            } else if current == "}" {
                _ = advance()
                return .table(table)
            } else {
                throw TOMLParseError(line: line, message: "Expected ',' or '}' in inline table")
            }
        }
    }

    private mutating func parsePrimitive() throws -> TOMLValue {
        let valueLine = line
        var token = ""
        while let scalar = current {
            if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r"
                || scalar == "#" || scalar == "," || scalar == "]" || scalar == "}"
            {
                break
            }
            token.unicodeScalars.append(scalar)
            index += 1
        }
        guard !token.isEmpty else {
            throw TOMLParseError(line: valueLine, message: "Expected value")
        }

        if token == "true" {
            return .boolean(true)
        }
        if token == "false" {
            return .boolean(false)
        }
        return try parseNumber(token, line: valueLine)
    }

    private func parseNumber(_ token: String, line: Int) throws -> TOMLValue {
        if token.hasPrefix("0x") {
            let digits = try stripUnderscores(String(token.dropFirst(2)), radix: 16, line: line)
            guard let value = Int64(digits, radix: 16) else {
                throw TOMLParseError(line: line, message: "Invalid hexadecimal integer '\(token)'")
            }
            return .integer(value)
        }
        if token.hasPrefix("0o") {
            let digits = try stripUnderscores(String(token.dropFirst(2)), radix: 8, line: line)
            guard let value = Int64(digits, radix: 8) else {
                throw TOMLParseError(line: line, message: "Invalid octal integer '\(token)'")
            }
            return .integer(value)
        }
        if token.hasPrefix("0b") {
            let digits = try stripUnderscores(String(token.dropFirst(2)), radix: 2, line: line)
            guard let value = Int64(digits, radix: 2) else {
                throw TOMLParseError(line: line, message: "Invalid binary integer '\(token)'")
            }
            return .integer(value)
        }

        let cleaned = try stripUnderscores(token, radix: 10, line: line)
        if cleaned.contains(".") || cleaned.contains("e") || cleaned.contains("E") {
            guard let value = Double(cleaned), value.isFinite else {
                throw TOMLParseError(line: line, message: "Invalid float '\(token)'")
            }
            return .float(value)
        }

        guard let value = Int64(cleaned, radix: 10) else {
            throw TOMLParseError(line: line, message: "Invalid integer '\(token)'")
        }
        return .integer(value)
    }

    private func stripUnderscores(_ raw: String, radix: Int, line: Int) throws -> String {
        guard !raw.isEmpty else {
            throw TOMLParseError(line: line, message: "Empty numeric literal")
        }
        let bytes = Array(raw.utf8)
        for index in bytes.indices where bytes[index] == UInt8(ascii: "_") {
            guard index > 0, index + 1 < bytes.count,
                  Self.isDigit(bytes[index - 1], radix: radix),
                  Self.isDigit(bytes[index + 1], radix: radix)
            else {
                throw TOMLParseError(line: line, message: "Invalid underscore placement in '\(raw)'")
            }
        }
        return String(raw.filter { $0 != "_" })
    }

    private static func isDigit(_ byte: UInt8, radix: Int) -> Bool {
        switch byte {
        case 0x30...0x39: return Int(byte - 0x30) < radix
        case 0x41...0x46, 0x61...0x66: return radix == 16
        default: return false
        }
    }

    private func rejectInlineTableExtension(
        at path: [String],
        includingLeaf: Bool = false,
        closedTables: Set<[String]>,
        line: Int
    ) throws {
        for length in 1..<(path.count + (includingLeaf ? 1 : 0)) {
            let prefix = Array(path.prefix(length))
            if closedTables.contains(prefix) {
                throw TOMLParseError(line: line, message: "Cannot extend inline table '\(prefix.joined(separator: "."))'")
            }
        }
    }

    private func ensureTable(at path: [String], into dict: inout [String: TOMLValue], line: Int) throws {
        guard let first = path.first else { return }
        if path.count == 1 {
            if let existing = dict[first] {
                guard case .table = existing else {
                    throw TOMLParseError(line: line, message: "Key '\(first)' is already defined as a non-table")
                }
            } else {
                dict[first] = .table([:])
            }
            return
        }

        var nested: [String: TOMLValue]
        if let existing = dict[first] {
            guard case .table(let existingTable) = existing else {
                throw TOMLParseError(line: line, message: "Key '\(first)' is already defined as a non-table")
            }
            nested = existingTable
        } else {
            nested = [:]
        }
        try ensureTable(at: Array(path.dropFirst()), into: &nested, line: line)
        dict[first] = .table(nested)
    }

    private func insertValue(
        _ value: TOMLValue,
        at path: [String],
        into dict: inout [String: TOMLValue],
        line: Int
    ) throws {
        guard let first = path.first else { return }
        if path.count == 1 {
            if dict[first] != nil {
                throw TOMLParseError(line: line, message: "Duplicate key '\(first)'")
            }
            dict[first] = value
            return
        }

        var nested: [String: TOMLValue]
        if let existing = dict[first] {
            guard case .table(let existingTable) = existing else {
                throw TOMLParseError(line: line, message: "Key '\(first)' is already defined as a non-table")
            }
            nested = existingTable
        } else {
            nested = [:]
        }
        try insertValue(value, at: Array(path.dropFirst()), into: &nested, line: line)
        dict[first] = .table(nested)
    }
}
