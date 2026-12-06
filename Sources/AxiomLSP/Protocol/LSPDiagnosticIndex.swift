public final class LSPDiagnosticIndex: Sendable {
    private static let leafBit = UInt(1) << (UInt.bitWidth - 1)

    public static let empty = LSPDiagnosticIndex([])
    public let diagnostics: [LSPDiagnostic]

    private let startsByLine: [Int: [LSPDiagnostic]]
    private let indicesByBlock: [UInt: [Int]]
    private let populatedLevels: [Int]

    public init(_ diagnostics: [LSPDiagnostic]) {
        self.diagnostics = diagnostics
        var startsByLine: [Int: [LSPDiagnostic]] = [:]
        var indicesByBlock: [UInt: [Int]] = [:]
        var populatedLevels: Set<Int> = []

        for (index, diagnostic) in diagnostics.enumerated() {
            startsByLine[diagnostic.range.start.line, default: []].append(diagnostic)
            let start = max(0, diagnostic.range.start.line)
            let end = max(start, diagnostic.range.end.line)
            var lower = Self.leafBit | UInt(start)
            var upper = Self.leafBit | UInt(end)
            var level = 0
            while lower <= upper {
                if lower == upper {
                    indicesByBlock[lower, default: []].append(index)
                    populatedLevels.insert(level)
                    break
                }
                if lower & 1 == 1 {
                    indicesByBlock[lower, default: []].append(index)
                    populatedLevels.insert(level)
                    lower += 1
                }
                if upper & 1 == 0 {
                    indicesByBlock[upper, default: []].append(index)
                    populatedLevels.insert(level)
                    upper -= 1
                }
                lower >>= 1
                upper >>= 1
                level += 1
            }
        }

        self.startsByLine = startsByLine
        self.indicesByBlock = indicesByBlock
        self.populatedLevels = populatedLevels.sorted()
    }

    public func starting(on line: Int) -> [LSPDiagnostic] {
        startsByLine[line] ?? []
    }

    public func intersecting(_ lines: Range<Int>) -> [LSPDiagnostic] {
        let first = max(0, lines.lowerBound)
        guard first < lines.upperBound, !diagnostics.isEmpty else { return [] }
        let lower = Self.leafBit | UInt(first)
        let upper = Self.leafBit | UInt(lines.upperBound - 1)
        var hits: Set<Int> = []
        for level in populatedLevels {
            for block in (lower >> level)...(upper >> level) {
                if let indices = indicesByBlock[block] {
                    hits.formUnion(indices)
                }
            }
        }
        return hits.sorted().map { diagnostics[$0] }
    }
}
