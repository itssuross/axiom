public struct SelectionSet: Sendable, Equatable {
    public let selections: [Selection]
    public let primaryIndex: Int

    public var primary: Selection {
        selections[primaryIndex]
    }

    public init(_ selections: [Selection], primaryIndex: Int? = nil) {
        guard !selections.isEmpty else {
            self.selections = [.caret(at: 0)]
            self.primaryIndex = 0
            return
        }

        let targetPrimary = min(max(primaryIndex ?? (selections.count - 1), 0), selections.count - 1)
        var tagged: [(selection: Selection, isPrimary: Bool)] = selections.enumerated().map {
            ($0.element, $0.offset == targetPrimary)
        }
        tagged.sort { lhs, rhs in
            if lhs.selection.start != rhs.selection.start {
                return lhs.selection.start < rhs.selection.start
            }
            return lhs.selection.end < rhs.selection.end
        }

        // Adjacent selections merge on strict overlap or when a caret touches another boundary.
        var normalized: [Selection] = []
        normalized.reserveCapacity(tagged.count)
        var resolvedPrimaryIndex = 0
        var lastWasPrimary = false

        for entry in tagged {
            let curr = entry.selection
            guard let prev = normalized.last else {
                normalized.append(curr)
                if entry.isPrimary {
                    resolvedPrimaryIndex = 0
                    lastWasPrimary = true
                }
                continue
            }

            let overlaps = curr.start < prev.end
            let caretTouches = curr.start == prev.end && (prev.isCaret || curr.isCaret)
            if overlaps || caretTouches {
                let mergedStart = prev.start
                let mergedEnd = max(prev.end, curr.end)
                let reversed: Bool
                if entry.isPrimary && !curr.isCaret {
                    reversed = curr.isReversed
                } else if lastWasPrimary && !prev.isCaret {
                    reversed = prev.isReversed
                } else if !prev.isCaret {
                    reversed = prev.isReversed
                } else {
                    reversed = curr.isReversed
                }
                let merged = reversed
                    ? Selection(anchor: mergedEnd, head: mergedStart)
                    : Selection(anchor: mergedStart, head: mergedEnd)
                normalized[normalized.count - 1] = merged
                if entry.isPrimary {
                    resolvedPrimaryIndex = normalized.count - 1
                    lastWasPrimary = true
                }
            } else {
                normalized.append(curr)
                if entry.isPrimary {
                    resolvedPrimaryIndex = normalized.count - 1
                    lastWasPrimary = true
                } else {
                    lastWasPrimary = false
                }
            }
        }

        self.selections = normalized
        self.primaryIndex = resolvedPrimaryIndex
    }

    public static func caret(at offset: Int) -> SelectionSet {
        SelectionSet([.caret(at: offset)], primaryIndex: 0)
    }

    public func adding(_ selection: Selection) -> SelectionSet {
        var combined = selections
        combined.append(selection)
        return SelectionSet(combined, primaryIndex: combined.count - 1)
    }

    public func clamped(to maxByteOffset: Int) -> SelectionSet {
        let clampedSelections = selections.map { $0.clamped(to: maxByteOffset) }
        return SelectionSet(clampedSelections, primaryIndex: primaryIndex)
    }
}
