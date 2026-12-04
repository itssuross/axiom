import AxiomCore
import XCTest

final class FuzzyMatcherTests: XCTestCase {
    func testEmptyQueryReturnsZeroScoreAndEmptyOffsets() {
        let match = FuzzyMatcher.match(query: "", candidate: "Sources/AxiomCore/Rope.swift")
        XCTAssertEqual(match, FuzzyMatch(score: 0, matchedUTF16Offsets: []))

        let emptyCandidate = FuzzyMatcher.match(query: "", candidate: "")
        XCTAssertEqual(emptyCandidate, FuzzyMatch(score: 0, matchedUTF16Offsets: []))
    }

    func testNonMatchReturnsNil() {
        XCTAssertNil(FuzzyMatcher.match(query: "xyz", candidate: "Sources/AxiomCore/Rope.swift"))
        XCTAssertNil(FuzzyMatcher.match(query: "abc", candidate: ""))
        XCTAssertNil(FuzzyMatcher.match(query: "abcd", candidate: "abc"))
        XCTAssertNil(FuzzyMatcher.match(query: "ba", candidate: "ab"))
    }

    func testCaseInsensitiveSubsequenceMatchingAndOffsets() throws {
        let match = try XCTUnwrap(FuzzyMatcher.match(query: "fzm", candidate: "FuzzyMatcher.swift"))
        XCTAssertEqual(match.matchedUTF16Offsets, [0, 2, 5])
        XCTAssertGreaterThan(match.score, 0)
    }

    func testBasenameMatchRanksHigherThanDirectoryPrefixMatch() throws {
        let basenameMatch = try XCTUnwrap(
            FuzzyMatcher.match(query: "app", candidate: "Sources/Core/App.swift")
        )
        let directoryMatch = try XCTUnwrap(
            FuzzyMatcher.match(query: "app", candidate: "Sources/App/Editor.swift")
        )
        XCTAssertGreaterThan(basenameMatch.score, directoryMatch.score)

        let dualMatch = try XCTUnwrap(
            FuzzyMatcher.match(query: "ed", candidate: "Sources/Editor/EditorView.swift")
        )
        // "Sources/Editor/" is 15 UTF-16 code units; DP should prefer "EditorView.swift".
        XCTAssertEqual(dualMatch.matchedUTF16Offsets, [15, 16])
    }

    func testSeparatorAndCamelCaseBonusesOutrankMidWordMatches() throws {
        let camelMatch = try XCTUnwrap(FuzzyMatcher.match(query: "fm", candidate: "FuzzyMatcher.swift"))
        let snakeMatch = try XCTUnwrap(FuzzyMatcher.match(query: "fm", candidate: "fuzzy_matcher.swift"))
        let midWordMatch = try XCTUnwrap(FuzzyMatcher.match(query: "fm", candidate: "form.swift"))

        XCTAssertGreaterThan(camelMatch.score, midWordMatch.score)
        XCTAssertGreaterThan(snakeMatch.score, midWordMatch.score)
        XCTAssertEqual(camelMatch.matchedUTF16Offsets, [0, 5])
        XCTAssertEqual(snakeMatch.matchedUTF16Offsets, [0, 6])
    }

    func testConsecutiveMatchesAndShorterCandidateTieBreaker() throws {
        let consecutive = try XCTUnwrap(FuzzyMatcher.match(query: "abc", candidate: "abc_xyz.swift"))
        let scattered = try XCTUnwrap(FuzzyMatcher.match(query: "abc", candidate: "a_b_c.swift"))
        XCTAssertGreaterThan(consecutive.score, scattered.score)

        let shorter = try XCTUnwrap(FuzzyMatcher.match(query: "main", candidate: "main.swift"))
        let longer = try XCTUnwrap(FuzzyMatcher.match(query: "main", candidate: "main_controller.swift"))
        XCTAssertGreaterThan(shorter.score, longer.score)
    }

    func testUTF16OffsetsWithSurrogatePairPrefix() throws {
        let candidate = "🔥/App.swift"
        let match = try XCTUnwrap(FuzzyMatcher.match(query: "app", candidate: candidate))
        // "🔥" occupies 2 UTF-16 code units, "/" is at offset 2, "App" is at 3, 4, 5.
        XCTAssertEqual(match.matchedUTF16Offsets, [3, 4, 5])
    }
}
