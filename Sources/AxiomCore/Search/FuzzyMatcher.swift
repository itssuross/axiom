import Foundation

public struct FuzzyMatch: Sendable, Equatable {
    public let score: Int
    public let matchedUTF16Offsets: [Int]

    public init(score: Int, matchedUTF16Offsets: [Int]) {
        self.score = score
        self.matchedUTF16Offsets = matchedUTF16Offsets
    }
}

public struct FuzzyMatcher: Sendable {
    private static let baseMatchScore = 100
    private static let consecutiveBonus = 120
    private static let pathSeparatorBonus = 160
    private static let startOfStringBonus = 140
    private static let wordSeparatorBonus = 110
    private static let camelCaseBonus = 100
    private static let basenameBonus = 150
    private static let exactCaseBonus = 5
    private static let gapPenalty = 2

    public static func match(query: String, candidate: String) -> FuzzyMatch? {
        if query.isEmpty {
            return FuzzyMatch(score: 0, matchedUTF16Offsets: [])
        }
        if candidate.isEmpty {
            return nil
        }

        let queryOrig = Array(query.unicodeScalars)
        let queryLower = queryOrig.map(lowercaseScalar)
        let candOrig = Array(candidate.unicodeScalars)
        let candLower = candOrig.map(lowercaseScalar)

        let m = queryLower.count
        let n = candLower.count
        guard m <= n else { return nil }

        // Fast linear subsequence check before allocating DP tables.
        var qi = 0
        for ci in 0..<n where candLower[ci] == queryLower[qi] {
            qi += 1
            if qi == m { break }
        }
        guard qi == m else { return nil }

        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(n)
        var runningUTF16 = 0
        var basenameStart = 0
        for ci in 0..<n {
            utf16Offsets.append(runningUTF16)
            runningUTF16 += candOrig[ci].utf16.count
            if candOrig[ci] == "/" {
                basenameStart = ci + 1
            }
        }

        var posBonus = [Int](repeating: 0, count: n)
        for j in 0..<n {
            var bonus = 0
            if j >= basenameStart {
                bonus += basenameBonus
            }
            if j == 0 {
                bonus += startOfStringBonus
            } else {
                let prev = candOrig[j - 1]
                if prev == "/" {
                    bonus += pathSeparatorBonus
                } else if isWordSeparator(prev) {
                    bonus += wordSeparatorBonus
                } else if isLowercase(prev) && isUppercase(candOrig[j]) {
                    bonus += camelCaseBonus
                }
            }
            posBonus[j] = bonus
        }

        let negInf = Int.min / 4
        var dp = Array(repeating: Array(repeating: negInf, count: n), count: m)
        var prevIndex = Array(repeating: Array(repeating: -1, count: n), count: m)

        for j in 0..<n where candLower[j] == queryLower[0] {
            let caseBonus = candOrig[j] == queryOrig[0] ? exactCaseBonus : 0
            dp[0][j] = baseMatchScore + posBonus[j] + caseBonus
        }

        if m > 1 {
            for i in 1..<m {
                var bestGapAdjusted = negInf
                var bestGapIdx = -1

                for j in i..<n {
                    if j >= 2 {
                        let k = j - 2
                        let prevScore = dp[i - 1][k]
                        if prevScore > negInf {
                            let adjusted = prevScore + gapPenalty * k
                            if adjusted > bestGapAdjusted {
                                bestGapAdjusted = adjusted
                                bestGapIdx = k
                            }
                        }
                    }

                    guard candLower[j] == queryLower[i] else { continue }

                    var bestPrior = negInf
                    var chosenPrev = -1

                    let adjScore = dp[i - 1][j - 1]
                    if adjScore > negInf {
                        bestPrior = adjScore + consecutiveBonus
                        chosenPrev = j - 1
                    }

                    if bestGapIdx != -1 {
                        let gappedScore = bestGapAdjusted - gapPenalty * (j - 1)
                        if gappedScore > bestPrior {
                            bestPrior = gappedScore
                            chosenPrev = bestGapIdx
                        }
                    }

                    if chosenPrev != -1 {
                        let caseBonus = candOrig[j] == queryOrig[i] ? exactCaseBonus : 0
                        dp[i][j] = bestPrior + baseMatchScore + posBonus[j] + caseBonus
                        prevIndex[i][j] = chosenPrev
                    }
                }
            }
        }

        var bestEndScore = negInf
        var bestEndIdx = -1
        for j in (m - 1)..<n {
            if dp[m - 1][j] > bestEndScore {
                bestEndScore = dp[m - 1][j]
                bestEndIdx = j
            }
        }

        guard bestEndIdx != -1 else { return nil }

        var matchedIndices = [Int](repeating: 0, count: m)
        var curIdx = bestEndIdx
        for i in stride(from: m - 1, through: 0, by: -1) {
            matchedIndices[i] = utf16Offsets[curIdx]
            curIdx = prevIndex[i][curIdx]
        }

        return FuzzyMatch(
            score: bestEndScore - n,
            matchedUTF16Offsets: matchedIndices
        )
    }

    private static func lowercaseScalar(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let v = scalar.value
        if v >= 65 && v <= 90 {
            return Unicode.Scalar(v + 32)!
        }
        if v < 128 {
            return scalar
        }
        return String(scalar).lowercased().unicodeScalars.first ?? scalar
    }

    private static func isWordSeparator(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar == "-" || scalar == "." || scalar == " "
    }

    private static func isLowercase(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v >= 97 && v <= 122 { return true }
        if v < 128 { return false }
        return scalar.properties.isLowercase
    }

    private static func isUppercase(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v >= 65 && v <= 90 { return true }
        if v < 128 { return false }
        return scalar.properties.isUppercase
    }
}
