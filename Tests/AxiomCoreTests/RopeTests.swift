import AxiomCore
import Synchronization
import XCTest

private struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(nextUInt64() % span)
    }
}

final class RopeTests: XCTestCase {
    func testSequentialLinesAcrossLeavesAndEmptyFinalLine() {
        let boundaryLine = String(repeating: "a", count: 1023) + "\r"
        let wideLine = String(repeating: "😀é", count: 800)
        let rope = Rope(boundaryLine + "\n\n" + wideLine + "\nend\n")

        XCTAssertEqual(Array(rope.lines(in: 0..<5)), [boundaryLine, "", wideLine, "end", ""])
        XCTAssertEqual(Array(rope.lines(in: 1..<5)), ["", wideLine, "end", ""])
        XCTAssertEqual(Array(rope.lines(in: 2..<3)), [wideLine])
        XCTAssertEqual(Array(rope.lines(in: 4..<5)), [""])
        XCTAssertEqual(Array(rope.lines(in: 5..<5)), [])
        XCTAssertEqual(Array(Rope().lines(in: 0..<1)), [""])
    }

    func testLineRelativeUTF16CoordinatesClampAtScalarAndCRLFBoundaries() {
        let rope = Rope("first\n" + String(repeating: "😀é", count: 20_000) + "\r\nlast")
        let start = 6
        let end = start + 120_000
        XCTAssertEqual(rope.byteOffset(atLine: 1, utf16Column: -1), start)
        XCTAssertEqual(rope.byteOffset(atLine: 1, utf16Column: 1), start + 4)
        XCTAssertEqual(rope.byteOffset(atLine: 1, utf16Column: 59_998), end - 2)
        XCTAssertEqual(rope.byteOffset(atLine: 1, utf16Column: .max), end)
        XCTAssertEqual(rope.utf16Location(forByteOffset: end).column, 60_000)
        XCTAssertEqual(rope.utf16Location(forByteOffset: end + 1).column, 60_000)
        XCTAssertEqual(rope.utf16Location(forByteOffset: end + 2).line, 2)
        XCTAssertEqual(Rope("a\r").byteOffset(atLine: 0, utf16Column: .max), 2)
    }

    func testMeasureUTF16CoordinatesOnLongLines() {
        let rope = Rope(String(repeating: "😀", count: 150_000) + "\r\n")
        measure {
            var checksum = 0
            for column in stride(from: 1, to: 300_000, by: 301) {
                let offset = rope.byteOffset(atLine: 0, utf16Column: column)
                checksum += rope.utf16Location(forByteOffset: offset).column
            }
            XCTAssertGreaterThan(checksum, 0)
        }
    }

    func testEmptyRope() {
        let rope = Rope()
        XCTAssertTrue(rope.isEmpty)
        XCTAssertEqual(rope.byteCount, 0)
        XCTAssertEqual(rope.newlineCount, 0)
        XCTAssertEqual(rope.lineCount, 1)
        XCTAssertEqual(rope.utf16Count, 0)
        XCTAssertEqual(rope.summary, .zero)
        XCTAssertEqual(rope.toString(), "")
        XCTAssertEqual(rope.lineByteRange(at: 0), 0..<0)
        XCTAssertEqual(rope.line(at: 0), "")
        XCTAssertEqual(rope.point(forByteOffset: 0), .zero)
        XCTAssertEqual(rope.byteOffset(for: .zero), 0)
        XCTAssertEqual(rope.utf16Offset(forByteOffset: 0), 0)
        XCTAssertEqual(rope.byteOffset(forUTF16Offset: 0), 0)
        XCTAssertEqual(rope, Rope(""))
    }

    func testTextMetricsArithmeticAndOrdering() {
        let a = TextSummary(utf8Bytes: Array("hi\n🚀".utf8))
        let b = TextSummary(utf8Bytes: Array("é中\n".utf8))
        XCTAssertEqual(a.byteCount, 7)
        XCTAssertEqual(a.newlineCount, 1)
        XCTAssertEqual(a.utf16Count, 5)
        XCTAssertEqual((a + b) - b, a)
        XCTAssertEqual(a - a, .zero)

        let p0 = TextPoint(line: 0, utf8Column: 5)
        let p1 = TextPoint(line: 1, utf8Column: 0)
        let p2 = TextPoint(line: 1, utf8Column: 3)
        XCTAssertLessThan(p0, p1)
        XCTAssertLessThan(p1, p2)
    }

    func testSingleLineAndMultiLineConventions() {
        let single = Rope("hello world")
        XCTAssertFalse(single.isEmpty)
        XCTAssertEqual(single.byteCount, 11)
        XCTAssertEqual(single.newlineCount, 0)
        XCTAssertEqual(single.lineCount, 1)
        XCTAssertEqual(single.lineByteRange(at: 0), 0..<11)
        XCTAssertEqual(single.line(at: 0), "hello world")

        let noTrailing = Rope("alpha\nbeta\ngamma")
        XCTAssertEqual(noTrailing.newlineCount, 2)
        XCTAssertEqual(noTrailing.lineCount, 3)
        XCTAssertEqual(noTrailing.lineByteRange(at: 0), 0..<6)
        XCTAssertEqual(noTrailing.lineByteRange(at: 1), 6..<11)
        XCTAssertEqual(noTrailing.lineByteRange(at: 2), 11..<16)
        XCTAssertEqual(noTrailing.line(at: 0), "alpha")
        XCTAssertEqual(noTrailing.line(at: 1), "beta")
        XCTAssertEqual(noTrailing.line(at: 2), "gamma")

        let withTrailing = Rope("alpha\nbeta\n")
        XCTAssertEqual(withTrailing.newlineCount, 2)
        XCTAssertEqual(withTrailing.lineCount, 3)
        XCTAssertEqual(withTrailing.lineByteRange(at: 0), 0..<6)
        XCTAssertEqual(withTrailing.lineByteRange(at: 1), 6..<11)
        XCTAssertEqual(withTrailing.lineByteRange(at: 2), 11..<11)
        XCTAssertEqual(withTrailing.line(at: 0), "alpha")
        XCTAssertEqual(withTrailing.line(at: 1), "beta")
        XCTAssertEqual(withTrailing.line(at: 2), "")
        XCTAssertEqual(withTrailing.point(forByteOffset: 11), TextPoint(line: 2, utf8Column: 0))
        XCTAssertEqual(withTrailing.byteOffset(for: TextPoint(line: 2, utf8Column: 0)), 11)
    }

    func testMultiByteUTF8AndCoordinateRoundTrips() {
        let sample = "café\n日本語\n🚀🎉\nAé中🚀"
        let rope = Rope(sample)

        XCTAssertEqual(rope.byteCount, sample.utf8.count)
        XCTAssertEqual(rope.utf16Count, sample.utf16.count)
        XCTAssertEqual(rope.toString(), sample)

        var byteOffset = 0
        var utf16Offset = 0
        var line = 0
        var col = 0

        for scalar in sample.unicodeScalars {
            let point = rope.point(forByteOffset: byteOffset)
            XCTAssertEqual(point, TextPoint(line: line, utf8Column: col))
            XCTAssertEqual(rope.byteOffset(for: point), byteOffset)
            XCTAssertEqual(rope.utf16Offset(forByteOffset: byteOffset), utf16Offset)
            XCTAssertEqual(rope.byteOffset(forUTF16Offset: utf16Offset), byteOffset)

            let scalarUTF8 = scalar.utf8.count
            let scalarUTF16 = scalar.utf16.count
            if scalarUTF16 == 2 {
                XCTAssertEqual(rope.byteOffset(forUTF16Offset: utf16Offset + 1), byteOffset)
            }

            byteOffset += scalarUTF8
            utf16Offset += scalarUTF16
            if scalar == "\n" {
                line += 1
                col = 0
            } else {
                col += scalarUTF8
            }
        }

        XCTAssertEqual(rope.point(forByteOffset: byteOffset), TextPoint(line: line, utf8Column: col))
        XCTAssertEqual(rope.byteOffset(for: TextPoint(line: line, utf8Column: col)), byteOffset)
        XCTAssertEqual(rope.utf16Offset(forByteOffset: byteOffset), utf16Offset)
        XCTAssertEqual(rope.byteOffset(forUTF16Offset: utf16Offset), byteOffset)
    }

    func testMultiByteLeafBoundarySplitting() {
        let repeatedEmoji = String(repeating: "🚀", count: 500)
        var rope = Rope(repeatedEmoji)
        XCTAssertEqual(rope.byteCount, 2000)
        XCTAssertEqual(rope.utf16Count, 1000)
        XCTAssertEqual(rope.toString(), repeatedEmoji)

        rope.insert("中", atByteOffset: 1024)
        XCTAssertEqual(rope.byteCount, 2003)
        XCTAssertEqual(rope.utf16Count, 1001)
        XCTAssertEqual(rope.slice(byteRange: 1020..<1031), "🚀中🚀")
        XCTAssertEqual(rope.utf16Offset(forByteOffset: 1024), 512)
        XCTAssertEqual(rope.byteOffset(forUTF16Offset: 513), 1027)
    }

    func testSnapshotImmutabilityAndEquality() {
        let s0 = Rope("The quick brown fox")
        var s1 = s0
        s1.replace(byteRange: 10..<15, with: "red")
        var s2 = s1
        s2.insert(" jumps", atByteOffset: s2.byteCount)
        var s3 = s2
        s3.delete(byteRange: 0..<4)

        XCTAssertEqual(s0.toString(), "The quick brown fox")
        XCTAssertEqual(s1.toString(), "The quick red fox")
        XCTAssertEqual(s2.toString(), "The quick red fox jumps")
        XCTAssertEqual(s3.toString(), "quick red fox jumps")

        var builtIncrementally = Rope()
        for chunk in ["quick ", "red ", "fox ", "jumps"] {
            builtIncrementally.insert(chunk, atByteOffset: builtIncrementally.byteCount)
        }
        XCTAssertEqual(s3, builtIncrementally)
        XCTAssertNotEqual(s0, s1)
    }

    func testDeterministicFuzzAgainstStringOracle() {
        var rng = SeededGenerator(seed: 0xA110_C0DE_5EED_1234)
        let fragments = [
            "a",
            "hello",
            "\n",
            "line1\nline2\n",
            "é",
            "café\n",
            "日本語",
            "🚀",
            "🎉🔥\n",
            String(repeating: "x", count: 300),
            String(repeating: "中", count: 120),
            String(repeating: "🚀\n", count: 90),
        ]

        var rope = Rope()
        var oracle = ""

        for step in 0..<600 {
            let validOffsets = utf8BoundaryOffsets(of: oracle)
            let op = rng.nextInt(in: 0...2)

            if op == 0 || oracle.isEmpty {
                let offset = validOffsets[rng.nextInt(in: 0...(validOffsets.count - 1))]
                let text = fragments[rng.nextInt(in: 0...(fragments.count - 1))]
                rope.insert(text, atByteOffset: offset)
                let idx = stringIndex(in: oracle, utf8Offset: offset)
                oracle.insert(contentsOf: text, at: idx)
            } else if op == 1 {
                let a = validOffsets[rng.nextInt(in: 0...(validOffsets.count - 1))]
                let b = validOffsets[rng.nextInt(in: 0...(validOffsets.count - 1))]
                let low = min(a, b)
                let high = max(a, b)
                rope.delete(byteRange: low..<high)
                let startIdx = stringIndex(in: oracle, utf8Offset: low)
                let endIdx = stringIndex(in: oracle, utf8Offset: high)
                oracle.removeSubrange(startIdx..<endIdx)
            } else {
                let a = validOffsets[rng.nextInt(in: 0...(validOffsets.count - 1))]
                let b = validOffsets[rng.nextInt(in: 0...(validOffsets.count - 1))]
                let low = min(a, b)
                let high = max(a, b)
                let text = fragments[rng.nextInt(in: 0...(fragments.count - 1))]
                rope.replace(byteRange: low..<high, with: text)
                let startIdx = stringIndex(in: oracle, utf8Offset: low)
                let endIdx = stringIndex(in: oracle, utf8Offset: high)
                oracle.replaceSubrange(startIdx..<endIdx, with: text)
            }

            let expectedNewlines = oracle.utf8.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            XCTAssertEqual(rope.byteCount, oracle.utf8.count, "byteCount mismatch at step \(step)")
            XCTAssertEqual(rope.lineCount, expectedNewlines + 1, "lineCount mismatch at step \(step)")
            XCTAssertEqual(rope.utf16Count, oracle.utf16.count, "utf16Count mismatch at step \(step)")
            XCTAssertEqual(rope.toString(), oracle, "content mismatch at step \(step)")

            if step % 50 == 0 {
                let offsets = utf8BoundaryOffsets(of: oracle)
                let sampleOffset = offsets[rng.nextInt(in: 0...(offsets.count - 1))]
                let pt = rope.point(forByteOffset: sampleOffset)
                XCTAssertEqual(rope.byteOffset(for: pt), sampleOffset, "point round-trip failed at step \(step)")
                let u16 = rope.utf16Offset(forByteOffset: sampleOffset)
                XCTAssertEqual(rope.byteOffset(forUTF16Offset: u16), sampleOffset, "utf16 round-trip failed at step \(step)")
            }
        }
    }

    func testIncrementalLineWidthsReuseSharedNodesThroughEditsAndSnapshots() {
        let calls = Atomic(0)
        let measurer = RopeLineWidthMeasurer { line in
            calls.wrappingAdd(1, ordering: .relaxed)
            return line.count
        }
        let longest = String(repeating: "e\u{301}界", count: 1_200)
        let last = String(repeating: "z", count: 1_100)
        let ordinary = String(repeating: "short line\n", count: 5_000)
        let original = Rope(ordinary + longest + "\n" + ordinary + last)
        var rope = original

        XCTAssertEqual(measurer.maximum(in: rope), longest.count)
        XCTAssertEqual(calls.load(ordering: .relaxed), rope.lineCount)

        let editedLine = rope.lineByteRange(at: 2_000)
        calls.store(0, ordering: .relaxed)
        rope.replace(byteRange: editedLine, with: "changed\ninserted\n")
        XCTAssertEqual(measurer.maximum(in: rope), longest.count)
        XCTAssertLessThan(calls.load(ordering: .relaxed), 350)

        calls.store(0, ordering: .relaxed)
        rope.replace(byteRange: rope.lineByteRange(at: 5_001), with: "shorter\n")
        XCTAssertEqual(measurer.maximum(in: rope), last.count)
        XCTAssertLessThan(calls.load(ordering: .relaxed), 350)

        let penultimate = rope.lineByteRange(at: rope.lineCount - 2)
        rope.delete(byteRange: (penultimate.upperBound - 1)..<penultimate.upperBound)
        XCTAssertEqual(measurer.maximum(in: rope), last.count + "short line".count)

        calls.store(0, ordering: .relaxed)
        XCTAssertEqual(measurer.maximum(in: original), longest.count)
        XCTAssertEqual(calls.load(ordering: .relaxed), 0)
    }

    func testLargeDocumentOperations() {
        let totalLines = 60_000
        var builder = ""
        builder.reserveCapacity(totalLines * 24)
        for i in 0..<totalLines {
            builder.append("line-\(i): café 🚀\n")
        }

        var rope = Rope(builder)
        XCTAssertEqual(rope.lineCount, totalLines + 1)
        XCTAssertEqual(rope.line(at: 0), "line-0: café 🚀")
        XCTAssertEqual(rope.line(at: 29_999), "line-29999: café 🚀")
        XCTAssertEqual(rope.line(at: 59_999), "line-59999: café 🚀")
        XCTAssertEqual(rope.line(at: 60_000), "")

        let midRange = rope.lineByteRange(at: 30_000)
        rope.replace(byteRange: midRange, with: "edited-middle-line\n")
        XCTAssertEqual(rope.line(at: 30_000), "edited-middle-line")
        XCTAssertEqual(rope.line(at: 30_001), "line-30001: café 🚀")

        let targetOffset = rope.lineByteRange(at: 45_000).lowerBound + 5
        let pt = rope.point(forByteOffset: targetOffset)
        XCTAssertEqual(pt, TextPoint(line: 45_000, utf8Column: 5))
        XCTAssertEqual(rope.byteOffset(for: pt), targetOffset)

        let u16 = rope.utf16Offset(forByteOffset: targetOffset)
        XCTAssertEqual(rope.byteOffset(forUTF16Offset: u16), targetOffset)
    }

    private func utf8BoundaryOffsets(of string: String) -> [Int] {
        var offsets: [Int] = [0]
        var cursor = 0
        for scalar in string.unicodeScalars {
            cursor += scalar.utf8.count
            offsets.append(cursor)
        }
        return offsets
    }

    private func stringIndex(in string: String, utf8Offset: Int) -> String.Index {
        string.utf8.index(string.utf8.startIndex, offsetBy: utf8Offset)
    }
}
