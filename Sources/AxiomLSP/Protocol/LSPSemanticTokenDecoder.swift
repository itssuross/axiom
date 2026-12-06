import AxiomCore
import AxiomSyntax

enum LSPSemanticTokenDecoder {
    static func decode(_ data: [UInt32], legend: [String], rope: Rope) -> [Int: [SyntaxToken]] {
        guard data.count.isMultiple(of: 5) else { return [:] }
        var line = 0
        var character = 0
        var lineStart = 0
        var lastEnd = 0
        var result: [Int: [SyntaxToken]] = [:]

        for index in stride(from: 0, to: data.count, by: 5) {
            let deltaLine = Int(data[index])
            if deltaLine > 0 {
                line += deltaLine
                character = 0
                lastEnd = 0
            }
            guard line < rope.lineCount else { break }
            character += Int(data[index + 1])
            let length = Int(data[index + 2])
            let type = Int(data[index + 3])
            guard length > 0, type < legend.count, let kind = kind(for: legend[type]),
                  character >= lastEnd else { continue }
            lineStart = rope.lineByteRange(at: line).lowerBound
            let endCharacter = character + length
            let start = rope.byteOffset(atLine: line, utf16Column: character)
            let end = rope.byteOffset(atLine: line, utf16Column: endCharacter)
            guard end > start,
                  rope.utf16Location(forByteOffset: start).column == character,
                  rope.utf16Location(forByteOffset: end).column == endCharacter else { continue }
            result[line, default: []].append(SyntaxToken(byteRange: (start - lineStart)..<(end - lineStart), kind: kind))
            lastEnd = endCharacter
        }
        return result
    }

    private static func kind(for name: String) -> SyntaxTokenKind? {
        switch name {
        case "namespace", "type", "class", "enum", "interface", "struct", "typeParameter": .type
        case "function", "method": .function
        case "keyword", "modifier": .keyword
        case "macro": .preprocessor
        case "comment": .comment
        case "string", "regexp": .string
        case "number": .number
        case "operator": .operator
        case "decorator": .attribute
        case "enumMember": .label
        default: nil
        }
    }
}
