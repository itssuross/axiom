public struct TextDocument: Sendable, Equatable {
    public private(set) var rope: Rope
    public var selections: SelectionSet {
        get { storedSelections }
        set {
            if storedSelections != newValue {
                undoHistory.breakCoalescing()
            }
            storedSelections = newValue
        }
    }
    private var storedSelections: SelectionSet
    public private(set) var undoHistory: UndoHistory
    public private(set) var isDirty: Bool
    public var tabWidth: Int
    public var insertSpaces: Bool
    public var autoIndent: Bool

    private var savedRope: Rope

    public init(
        text: String = "",
        tabWidth: Int = 4,
        insertSpaces: Bool = true,
        autoIndent: Bool = true
    ) {
        let initialRope = Rope(text)
        self.rope = initialRope
        self.savedRope = initialRope
        self.storedSelections = .caret(at: 0)
        self.undoHistory = UndoHistory()
        self.isDirty = false
        self.tabWidth = tabWidth
        self.insertSpaces = insertSpaces
        self.autoIndent = autoIndent
    }

    public mutating func insertText(_ text: String, timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection in
            EditOperation(range: selection.range, replacement: text)
        }
        let coalescingKind: UndoHistory.CoalescingKind =
            activeSelections.selections.count == 1
                && activeSelections.primary.isCaret
                && !text.contains("\n")
                && text.unicodeScalars.count == 1
            ? .insert
            : .none
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func deleteBackward(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            let range = graphemeDeletionRange(for: selection, backward: true)
            return EditOperation(range: range, replacement: "")
        }
        let coalescingKind: UndoHistory.CoalescingKind =
            activeSelections.selections.count == 1 && activeSelections.primary.isCaret
            ? .delete
            : .none
        let merged = SelectionSet(
            edits.map { Selection(anchor: $0.range.lowerBound, head: $0.range.upperBound) },
            primaryIndex: activeSelections.primaryIndex
        )
        applyEdits(
            merged.selections.map { EditOperation(range: $0.range, replacement: "") },
            primaryIndex: merged.primaryIndex,
            coalescingKind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func deleteForward(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            let range = graphemeDeletionRange(for: selection, backward: false)
            return EditOperation(range: range, replacement: "")
        }
        let coalescingKind: UndoHistory.CoalescingKind =
            activeSelections.selections.count == 1 && activeSelections.primary.isCaret
            ? .delete
            : .none
        let merged = SelectionSet(
            edits.map { Selection(anchor: $0.range.lowerBound, head: $0.range.upperBound) },
            primaryIndex: activeSelections.primaryIndex
        )
        applyEdits(
            merged.selections.map { EditOperation(range: $0.range, replacement: "") },
            primaryIndex: merged.primaryIndex,
            coalescingKind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func deleteWordBackward(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            if !selection.isCaret {
                return EditOperation(range: selection.range, replacement: "")
            }
            let prev = previousWordBoundary(before: selection.start)
            return EditOperation(range: prev..<selection.start, replacement: "")
        }
        let merged = SelectionSet(
            edits.map { Selection(anchor: $0.range.lowerBound, head: $0.range.upperBound) },
            primaryIndex: activeSelections.primaryIndex
        )
        applyEdits(
            merged.selections.map { EditOperation(range: $0.range, replacement: "") },
            primaryIndex: merged.primaryIndex,
            coalescingKind: .none,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func deleteWordForward(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            if !selection.isCaret {
                return EditOperation(range: selection.range, replacement: "")
            }
            let next = nextWordBoundary(after: selection.end)
            return EditOperation(range: selection.end..<next, replacement: "")
        }
        let merged = SelectionSet(
            edits.map { Selection(anchor: $0.range.lowerBound, head: $0.range.upperBound) },
            primaryIndex: activeSelections.primaryIndex
        )
        applyEdits(
            merged.selections.map { EditOperation(range: $0.range, replacement: "") },
            primaryIndex: merged.primaryIndex,
            coalescingKind: .none,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func insertNewline(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            let indent = autoIndent ? leadingIndent(atByteOffset: selection.start) : ""
            let line = rope.point(forByteOffset: selection.start).line
            return EditOperation(range: selection.range, replacement: lineEnding(forLine: line) + indent)
        }
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: .none,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public var hasMultilineSelection: Bool {
        normalizedSelections().selections.contains { selection in
            !selection.isCaret
                && rope.point(forByteOffset: selection.start).line != rope.point(forByteOffset: selection.end).line
        }
    }

    public mutating func insertTab(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let tabText = insertSpaces ? String(repeating: " ", count: max(0, tabWidth)) : "\t"
        let edits = activeSelections.selections.map { selection in
            EditOperation(range: selection.range, replacement: tabText)
        }
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: .none,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func moveLeft(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            if extendingSelection {
                let head = previousGraphemeBoundary(before: selection.head)
                return graphemeSelection(anchor: selection.anchor, head: head)
            }
            if !selection.isCaret {
                return .caret(at: graphemeBounds(at: selection.start).lowerBound)
            }
            return .caret(at: previousGraphemeBoundary(before: selection.head))
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveRight(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            if extendingSelection {
                let head = nextGraphemeBoundary(after: selection.head)
                return graphemeSelection(anchor: selection.anchor, head: head)
            }
            if !selection.isCaret {
                return .caret(at: graphemeBounds(at: selection.end).upperBound)
            }
            return .caret(at: nextGraphemeBoundary(after: selection.head))
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveWordLeft(extendSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            if extendSelection {
                return Selection(anchor: selection.anchor, head: previousWordBoundary(before: selection.head))
            }
            let origin = selection.isCaret ? selection.head : selection.start
            return .caret(at: previousWordBoundary(before: origin))
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveWordRight(extendSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            if extendSelection {
                return Selection(anchor: selection.anchor, head: nextWordBoundary(after: selection.head))
            }
            let origin = selection.isCaret ? selection.head : selection.end
            return .caret(at: nextWordBoundary(after: origin))
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveUp(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            let point = rope.point(forByteOffset: selection.head)
            let newHead = point.line == 0
                ? 0
                : offsetOnLine(point.line - 1, preferredUTF8Column: point.utf8Column)
            return extendingSelection
                ? Selection(anchor: selection.anchor, head: newHead)
                : .caret(at: newHead)
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveDown(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let lastLine = rope.lineCount - 1
        let updated = active.selections.map { selection -> Selection in
            let point = rope.point(forByteOffset: selection.head)
            let newHead = point.line >= lastLine
                ? rope.byteCount
                : offsetOnLine(point.line + 1, preferredUTF8Column: point.utf8Column)
            return extendingSelection
                ? Selection(anchor: selection.anchor, head: newHead)
                : .caret(at: newHead)
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveToLineStart(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            let line = rope.point(forByteOffset: selection.head).line
            let newHead = rope.lineByteRange(at: line).lowerBound
            return extendingSelection
                ? Selection(anchor: selection.anchor, head: newHead)
                : .caret(at: newHead)
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveToLineEnd(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            let line = rope.point(forByteOffset: selection.head).line
            let newHead = lineContentEnd(at: line)
            return extendingSelection
                ? Selection(anchor: selection.anchor, head: newHead)
                : .caret(at: newHead)
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveToDocumentStart(extendingSelection: Bool = false) {
        if extendingSelection {
            let active = normalizedSelections()
            let updated = active.selections.map { Selection(anchor: $0.anchor, head: 0) }
            selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        } else {
            selections = .caret(at: 0)
        }
        undoHistory.breakCoalescing()
    }

    public mutating func moveToDocumentEnd(extendingSelection: Bool = false) {
        let end = rope.byteCount
        if extendingSelection {
            let active = normalizedSelections()
            let updated = active.selections.map { Selection(anchor: $0.anchor, head: end) }
            selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        } else {
            selections = .caret(at: end)
        }
        undoHistory.breakCoalescing()
    }

    public mutating func selectAll() {
        selections = SelectionSet([Selection(anchor: 0, head: rope.byteCount)], primaryIndex: 0)
        undoHistory.breakCoalescing()
    }

    public mutating func selectNextOccurrence() {
        let active = normalizedSelections()
        let primary = active.primary

        if primary.isCaret {
            guard let range = wordRange(atByteOffset: primary.start) else {
                return
            }
            var updated = active.selections
            updated[active.primaryIndex] = Selection(anchor: range.lowerBound, head: range.upperBound)
            selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
            undoHistory.breakCoalescing()
            return
        }

        let needle = rope.slice(byteRange: primary.range)
        guard !needle.isEmpty else {
            return
        }

        let matches = (try? BufferSearcher.findAll(
            pattern: needle,
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: true)
        )) ?? []

        let isAlreadySelected: (Range<Int>) -> Bool = { range in
            active.selections.contains { existing in
                !existing.isCaret && existing.start < range.upperBound && range.lowerBound < existing.end
            }
        }

        let nextMatch =
            matches.first(where: { $0.byteRange.lowerBound >= primary.end && !isAlreadySelected($0.byteRange) })
            ?? matches.first(where: { $0.byteRange.lowerBound < primary.start && !isAlreadySelected($0.byteRange) })

        guard let match = nextMatch else {
            return
        }

        selections = active.adding(Selection(anchor: match.byteRange.lowerBound, head: match.byteRange.upperBound))
        undoHistory.breakCoalescing()
    }

    public mutating func selectAllOccurrences() {
        let active = normalizedSelections()
        let targetRange: Range<Int>
        if active.primary.isCaret {
            guard let range = wordRange(atByteOffset: active.primary.start) else {
                return
            }
            targetRange = range
        } else {
            targetRange = active.primary.range
        }

        let needle = rope.slice(byteRange: targetRange)
        guard !needle.isEmpty else {
            return
        }

        let matches = (try? BufferSearcher.findAll(
            pattern: needle,
            in: rope,
            options: BufferSearchOptions(isCaseSensitive: true)
        )) ?? []

        guard !matches.isEmpty else {
            return
        }

        let newSelections = matches.map { Selection(anchor: $0.byteRange.lowerBound, head: $0.byteRange.upperBound) }
        let primaryIdx = matches.firstIndex(where: { $0.byteRange == targetRange }) ?? 0
        selections = SelectionSet(newSelections, primaryIndex: primaryIdx)
        undoHistory.breakCoalescing()
    }

    public mutating func toggleLineComment(prefix: String) {
        guard !prefix.isEmpty else {
            return
        }

        let active = normalizedSelections()
        let lines = uniqueTouchedLines(for: active.selections)
        guard !lines.isEmpty else {
            return
        }

        let prefixBytes = prefix.utf8.count
        var nonBlankLines: [(line: Int, indentBytes: Int, hasPrefix: Bool, hasTrailingSpace: Bool)] = []

        for line in lines {
            let content = rope.line(at: line)
            let indentBytes = leadingWhitespaceByteCount(in: content)
            if indentBytes == content.utf8.count {
                continue
            }
            let trimmedStart = content.utf8.index(content.utf8.startIndex, offsetBy: indentBytes)
            let remainder = content[trimmedStart...]
            let hasPrefix = remainder.hasPrefix(prefix)
            var hasTrailingSpace = false
            if hasPrefix {
                let afterPrefix = remainder.utf8.index(remainder.utf8.startIndex, offsetBy: prefixBytes)
                if afterPrefix < remainder.utf8.endIndex, remainder.utf8[afterPrefix] == 0x20 {
                    hasTrailingSpace = true
                }
            }
            nonBlankLines.append((line, indentBytes, hasPrefix, hasTrailingSpace))
        }

        var edits: [EditOperation] = []
        if !nonBlankLines.isEmpty && nonBlankLines.allSatisfy(\.hasPrefix) {
            for info in nonBlankLines {
                let lineStart = rope.lineByteRange(at: info.line).lowerBound
                let removeStart = lineStart + info.indentBytes
                let removeEnd = removeStart + prefixBytes + (info.hasTrailingSpace ? 1 : 0)
                edits.append(EditOperation(range: removeStart..<removeEnd, replacement: ""))
            }
        } else if !nonBlankLines.isEmpty {
            let minIndent = nonBlankLines.map(\.indentBytes).min() ?? 0
            let insertion = prefix + " "
            for info in nonBlankLines {
                let lineStart = rope.lineByteRange(at: info.line).lowerBound
                let insertOffset = lineStart + minIndent
                edits.append(EditOperation(range: insertOffset..<insertOffset, replacement: insertion))
            }
        } else {
            let insertion = prefix + " "
            for line in lines {
                let lineStart = rope.lineByteRange(at: line).lowerBound
                edits.append(EditOperation(range: lineStart..<lineStart, replacement: insertion))
            }
        }

        let updated = active.selections.map { selection in
            Selection(
                anchor: adjustOffset(selection.anchor, after: edits),
                head: adjustOffset(selection.head, after: edits)
            )
        }
        applyLineEdits(edits, selections: SelectionSet(updated, primaryIndex: active.primaryIndex))
    }

    public mutating func moveSelectedLinesUp() {
        moveSelectedLines(up: true)
    }

    public mutating func moveSelectedLinesDown() {
        moveSelectedLines(up: false)
    }

    private mutating func moveSelectedLines(up: Bool) {
        let active = normalizedSelections()
        let blocks = mergedTouchedLineBlocks(for: active.selections).filter {
            up ? $0.lowerBound > 0 : $0.upperBound < rope.lineCount - 1
        }
        var edits: [EditOperation] = []
        var moves: [(lines: ClosedRange<Int>, sourceEnd: Int, contentEnd: Int, delta: Int, destinationEnd: Int)] = []

        for block in blocks {
            let adjacentLine = up ? block.lowerBound - 1 : block.upperBound + 1
            let adjacent = rope.lineByteRange(at: adjacentLine)
            let adjacentEnd = lineContentEnd(at: adjacentLine)
            let blockStart = rope.lineByteRange(at: block.lowerBound).lowerBound
            let blockEnd = lineContentEnd(at: block.upperBound)
            let blockLimit = rope.lineByteRange(at: block.upperBound).upperBound
            let content = rope.slice(byteRange: blockStart..<blockEnd)
            let adjacentContent = rope.slice(byteRange: adjacent.lowerBound..<adjacentEnd)
            let separator = up
                ? rope.slice(byteRange: adjacentEnd..<blockStart)
                : rope.slice(byteRange: blockEnd..<adjacent.lowerBound)
            let delta = up ? adjacent.lowerBound - blockStart : adjacentContent.utf8.count + separator.utf8.count

            edits.append(EditOperation(
                range: up ? adjacent.lowerBound..<blockEnd : blockStart..<adjacentEnd,
                replacement: up ? content + separator + adjacentContent : adjacentContent + separator + content
            ))
            moves.append((
                lines: block,
                sourceEnd: blockLimit,
                contentEnd: blockEnd,
                delta: delta,
                destinationEnd: up ? adjacent.lowerBound + content.utf8.count + separator.utf8.count : adjacent.upperBound
            ))
        }

        let updated = active.selections.map { selection in
            let startLine = rope.point(forByteOffset: selection.start).line
            guard let move = moves.first(where: { $0.lines.contains(startLine) }) else { return selection }
            // A selection ending at the next line start carries the moved block's new separator.
            func shifted(_ offset: Int) -> Int {
                if offset == move.sourceEnd && offset > move.contentEnd {
                    return move.destinationEnd
                }
                return min(offset + move.delta, move.destinationEnd)
            }
            return Selection(anchor: shifted(selection.anchor), head: shifted(selection.head))
        }
        applyLineEdits(edits, selections: SelectionSet(updated, primaryIndex: active.primaryIndex))
    }

    public mutating func duplicateSelectionOrLine() {
        let active = normalizedSelections()
        var insertions: [(edit: EditOperation, selections: [Int])] = []
        var lineInsertions: [Int: Int] = [:]
        for (index, selection) in active.selections.enumerated() {
            if !selection.isCaret {
                insertions.append((
                    EditOperation(range: selection.end..<selection.end, replacement: rope.slice(byteRange: selection.range)),
                    [index]
                ))
                continue
            }

            let line = rope.point(forByteOffset: selection.head).line
            if let existing = lineInsertions[line] {
                insertions[existing].selections.append(index)
                continue
            }
            let range = rope.lineByteRange(at: line)
            let end = lineContentEnd(at: line)
            let separator = line < rope.newlineCount ? rope.slice(byteRange: end..<range.upperBound) : "\n"
            let content = rope.slice(byteRange: range.lowerBound..<end)
            lineInsertions[line] = insertions.count
            insertions.append((EditOperation(range: end..<end, replacement: separator + content), [index]))
        }

        insertions.sort { lhs, rhs in
            if lhs.edit.range.lowerBound == rhs.edit.range.lowerBound {
                return !active.selections[lhs.selections[0]].isCaret && active.selections[rhs.selections[0]].isCaret
            }
            return lhs.edit.range.lowerBound < rhs.edit.range.lowerBound
        }
        var updated = active.selections
        var delta = 0
        for insertion in insertions {
            let length = insertion.edit.replacement.utf8.count
            for index in insertion.selections {
                let selection = active.selections[index]
                updated[index] = Selection(
                    anchor: selection.anchor + delta + length,
                    head: selection.head + delta + length
                )
            }
            delta += length
        }
        applyLineEdits(insertions.map(\.edit), selections: SelectionSet(updated, primaryIndex: active.primaryIndex))
    }

    public mutating func deleteSelectedLines() {
        let active = normalizedSelections()
        let edits = mergedTouchedLineBlocks(for: active.selections).map { block in
            let start = block.upperBound == rope.lineCount - 1 && block.lowerBound > 0
                ? lineContentEnd(at: block.lowerBound - 1)
                : rope.lineByteRange(at: block.lowerBound).lowerBound
            let end = rope.lineByteRange(at: block.upperBound).upperBound
            return EditOperation(range: start..<end, replacement: "")
        }
        applyLineEdits(edits, remapping: active)
    }

    public mutating func joinLines() {
        let active = normalizedSelections()
        let lines = Set(active.selections.map { rope.point(forByteOffset: $0.head).line })
        let edits = lines.sorted().filter { $0 < rope.newlineCount }.map { line in
            let nextStart = rope.lineByteRange(at: line + 1).lowerBound
            let indent = leadingWhitespaceByteCount(in: rope.line(at: line + 1))
            return EditOperation(range: lineContentEnd(at: line)..<(nextStart + indent), replacement: " ")
        }
        applyLineEdits(edits, remapping: active)
    }

    public mutating func indentSelectedLines(tabWidth: Int, insertSpaces: Bool) {
        let active = normalizedSelections()
        let indent = insertSpaces ? String(repeating: " ", count: max(0, tabWidth)) : "\t"
        let edits = uniqueTouchedLines(for: active.selections).map { line in
            let start = rope.lineByteRange(at: line).lowerBound
            return EditOperation(range: start..<start, replacement: indent)
        }
        applyLineEdits(edits, remapping: active)
    }

    public mutating func outdentSelectedLines(tabWidth: Int) {
        guard tabWidth > 0 else { return }
        let active = normalizedSelections()
        let edits = uniqueTouchedLines(for: active.selections).compactMap { line -> EditOperation? in
            let start = rope.lineByteRange(at: line).lowerBound
            var count = 0
            for byte in rope.line(at: line).utf8.prefix(tabWidth) {
                if byte == 0x09 {
                    count += 1
                    break
                }
                guard byte == 0x20 else { break }
                count += 1
            }
            guard count > 0 else { return nil }
            return EditOperation(range: start..<(start + count), replacement: "")
        }
        applyLineEdits(edits, remapping: active)
    }

    public mutating func duplicateSelectedLinesDown() {
        let active = normalizedSelections()
        let primary = active.primary
        let lineRange = touchedLineRange(for: primary)

        let blockStart = rope.lineByteRange(at: lineRange.lowerBound).lowerBound
        let endLineRange = rope.lineByteRange(at: lineRange.upperBound)
        let blockContentEnd = lineRange.upperBound < rope.newlineCount ? endLineRange.upperBound - 1 : endLineRange.upperBound
        let blockContent = rope.slice(byteRange: blockStart..<blockContentEnd)
        let insertion = "\n" + blockContent
        let shift = insertion.utf8.count

        undoHistory.recordBeforeEdit(rope: rope, selections: selections, kind: .none)
        rope.replace(byteRange: blockContentEnd..<blockContentEnd, with: insertion)

        let shiftedPrimary = Selection(
            anchor: primary.anchor + shift,
            head: primary.head + shift
        )
        selections = SelectionSet([shiftedPrimary], primaryIndex: 0).clamped(to: rope.byteCount)
        isDirty = rope != savedRope
    }

    public mutating func replaceMatch(
        _ match: BufferMatch,
        with replacement: String,
        isRegex: Bool = false
    ) throws {
        guard match.byteRange.lowerBound >= 0 && match.byteRange.upperBound <= rope.byteCount else {
            return
        }

        let resolvedReplacement: String
        if isRegex {
            let matchedText = rope.slice(byteRange: match.byteRange)
            resolvedReplacement = expandRegexReplacement(replacement, captures: match.captures ?? [matchedText])
        } else {
            resolvedReplacement = replacement
        }

        undoHistory.recordBeforeEdit(rope: rope, selections: selections, kind: .none)
        rope.replace(byteRange: match.byteRange, with: resolvedReplacement)

        let caretOffset = match.byteRange.lowerBound + resolvedReplacement.utf8.count
        selections = .caret(at: caretOffset)
        isDirty = rope != savedRope
    }

    @discardableResult
    public mutating func replaceAllMatches(
        pattern: String,
        with replacement: String,
        options: BufferSearchOptions = BufferSearchOptions()
    ) throws -> Int {
        guard !pattern.isEmpty else {
            return 0
        }

        let edits: [EditOperation]
        if options.isRegex {
            let text = rope.toString()
            let regex: Regex<AnyRegexOutput>
            do {
                var compiled = try Regex(pattern)
                if !options.isCaseSensitive {
                    compiled = compiled.ignoresCase()
                }
                regex = compiled
            } catch {
                throw BufferSearchError.invalidRegex(String(describing: error))
            }

            var regexEdits: [EditOperation] = []
            for match in text.matches(of: regex) {
                let range = match.range
                if options.isWholeWord {
                    let scalars = text.unicodeScalars
                    if range.lowerBound > scalars.startIndex,
                        BufferSearcher.isWordScalar(scalars[scalars.index(before: range.lowerBound)])
                    {
                        continue
                    }
                    if range.upperBound < scalars.endIndex,
                        BufferSearcher.isWordScalar(scalars[range.upperBound])
                    {
                        continue
                    }
                }
                let lowerByte = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
                let upperByte = text.utf8.distance(from: text.startIndex, to: range.upperBound)
                let captures = match.output.map { element -> String in
                    element.substring.map(String.init) ?? ""
                }
                let expanded = expandRegexReplacement(replacement, captures: captures)
                regexEdits.append(EditOperation(range: lowerByte..<upperByte, replacement: expanded))
            }
            edits = regexEdits
        } else {
            let matches = try BufferSearcher.findAll(pattern: pattern, in: rope, options: options)
            edits = matches.map { EditOperation(range: $0.byteRange, replacement: replacement) }
        }

        guard !edits.isEmpty else {
            return 0
        }

        let active = normalizedSelections()
        undoHistory.recordBeforeEdit(rope: rope, selections: selections, kind: .none)

        // Apply edits in reverse byte order so earlier match byte ranges stay valid.
        for edit in edits.reversed() {
            rope.replace(byteRange: edit.range, with: edit.replacement)
        }

        let updatedSelections = active.selections.map { selection in
            Selection(
                anchor: adjustOffset(selection.anchor, after: edits),
                head: adjustOffset(selection.head, after: edits)
            )
        }
        selections = SelectionSet(updatedSelections, primaryIndex: active.primaryIndex).clamped(to: rope.byteCount)
        isDirty = rope != savedRope
        return edits.count
    }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let snapshot = undoHistory.undo(currentRope: rope, currentSelections: selections) else {
            return false
        }
        rope = snapshot.rope
        selections = snapshot.selections.clamped(to: rope.byteCount)
        isDirty = rope != savedRope
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let snapshot = undoHistory.redo(currentRope: rope, currentSelections: selections) else {
            return false
        }
        rope = snapshot.rope
        selections = snapshot.selections.clamped(to: rope.byteCount)
        isDirty = rope != savedRope
        return true
    }

    public mutating func markSaved() {
        savedRope = rope
        isDirty = false
        undoHistory.breakCoalescing()
    }

    private struct EditOperation {
        let range: Range<Int>
        let replacement: String
    }

    private mutating func applyEdits(
        _ edits: [EditOperation],
        primaryIndex: Int,
        coalescingKind: UndoHistory.CoalescingKind,
        timestampNanoseconds: UInt64
    ) {
        let hasChange = edits.contains { !$0.range.isEmpty || !$0.replacement.isEmpty }
        guard hasChange else {
            return
        }

        undoHistory.recordBeforeEdit(
            rope: rope,
            selections: selections,
            kind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )

        // Apply edits from highest byte offset to lowest so earlier byte offsets remain valid.
        for edit in edits.reversed() where !edit.range.isEmpty || !edit.replacement.isEmpty {
            rope.replace(byteRange: edit.range, with: edit.replacement)
        }

        var cumulativeDelta = 0
        var newCarets: [Selection] = []
        newCarets.reserveCapacity(edits.count)
        for edit in edits {
            let insertedBytes = edit.replacement.utf8.count
            let caretOffset = edit.range.lowerBound + insertedBytes + cumulativeDelta
            newCarets.append(.caret(at: caretOffset))
            cumulativeDelta += insertedBytes - edit.range.count
        }

        storedSelections = SelectionSet(newCarets, primaryIndex: primaryIndex)
        isDirty = rope != savedRope
    }

    private func normalizedSelections() -> SelectionSet {
        let clamped = selections.clamped(to: rope.byteCount)
        let snapped = clamped.selections.map { selection in
            Selection(
                anchor: snapToScalarBoundary(selection.anchor),
                head: snapToScalarBoundary(selection.head)
            )
        }
        return SelectionSet(snapped, primaryIndex: clamped.primaryIndex)
    }

    private func snapToScalarBoundary(_ offset: Int) -> Int {
        var candidate = min(max(offset, 0), rope.byteCount)
        while candidate > 0 && !rope.root.isUTF8Boundary(atByteOffset: candidate) {
            candidate -= 1
        }
        return candidate
    }

    private func graphemeBounds(at offset: Int) -> Range<Int> {
        let line = rope.point(forByteOffset: offset).line
        let range = rope.lineByteRange(at: line)
        var start = range.lowerBound
        for character in rope.slice(byteRange: range) {
            if start == offset { break }
            let end = start + character.utf8.count
            if offset < end { return start..<end }
            start = end
        }
        return offset..<offset
    }

    private func graphemeBoundary(around offset: Int, backward: Bool) -> Int {
        let probe = backward ? max(0, offset - 1) : offset
        let line = rope.point(forByteOffset: snapToScalarBoundary(probe)).line
        let range = rope.lineByteRange(at: line)
        var start = range.lowerBound
        for character in rope.slice(byteRange: range) {
            let end = start + character.utf8.count
            if probe < end { return backward ? start : end }
            start = end
        }
        return offset
    }

    private func previousGraphemeBoundary(before offset: Int) -> Int {
        guard offset > 0 else { return 0 }
        return graphemeBoundary(around: offset, backward: true)
    }

    private func nextGraphemeBoundary(after offset: Int) -> Int {
        graphemeBoundary(around: offset, backward: false)
    }

    private func graphemeSelection(anchor: Int, head: Int) -> Selection {
        let bounds = graphemeBounds(at: anchor)
        return Selection(anchor: head < anchor ? bounds.upperBound : bounds.lowerBound, head: head)
    }

    private func graphemeDeletionRange(for selection: Selection, backward: Bool) -> Range<Int> {
        let start = graphemeBounds(at: selection.start)
        let end = graphemeBounds(at: selection.end)
        if !selection.isCaret || !start.isEmpty {
            return start.lowerBound..<end.upperBound
        }
        if backward {
            return previousGraphemeBoundary(before: selection.start)..<selection.start
        }
        return selection.end..<nextGraphemeBoundary(after: selection.end)
    }

    private func previousScalarBoundary(before offset: Int) -> Int {
        let clamped = min(max(offset, 0), rope.byteCount)
        guard clamped > 0 else {
            return 0
        }
        var candidate = clamped - 1
        while candidate > 0 && !rope.root.isUTF8Boundary(atByteOffset: candidate) {
            candidate -= 1
        }
        return candidate
    }

    private func nextScalarBoundary(after offset: Int) -> Int {
        let maxOffset = rope.byteCount
        let clamped = min(max(offset, 0), maxOffset)
        guard clamped < maxOffset else {
            return maxOffset
        }
        var candidate = clamped + 1
        while candidate < maxOffset && !rope.root.isUTF8Boundary(atByteOffset: candidate) {
            candidate += 1
        }
        return candidate
    }

    private enum WordScalarClass {
        case word
        case whitespace
        case punctuation
    }

    private static func classifyWordScalar(_ scalar: Unicode.Scalar) -> WordScalarClass {
        if BufferSearcher.isWordScalar(scalar) {
            return .word
        }
        if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
            return .whitespace
        }
        return .punctuation
    }

    private func scalarBefore(_ offset: Int) -> (scalar: Unicode.Scalar, prevOffset: Int)? {
        guard offset > 0 else {
            return nil
        }
        let prev = previousScalarBoundary(before: offset)
        guard let scalar = rope.slice(byteRange: prev..<offset).unicodeScalars.first else {
            return nil
        }
        return (scalar, prev)
    }

    private func scalarAt(_ offset: Int) -> (scalar: Unicode.Scalar, nextOffset: Int)? {
        guard offset < rope.byteCount else {
            return nil
        }
        let next = nextScalarBoundary(after: offset)
        guard let scalar = rope.slice(byteRange: offset..<next).unicodeScalars.first else {
            return nil
        }
        return (scalar, next)
    }

    private func previousWordBoundary(before offset: Int) -> Int {
        var cursor = min(max(offset, 0), rope.byteCount)
        while let (scalar, prev) = scalarBefore(cursor), Self.classifyWordScalar(scalar) == .whitespace {
            cursor = prev
        }
        guard let (firstScalar, prev) = scalarBefore(cursor) else {
            return cursor
        }
        let targetClass = Self.classifyWordScalar(firstScalar)
        cursor = prev
        while let (scalar, nextPrev) = scalarBefore(cursor), Self.classifyWordScalar(scalar) == targetClass {
            cursor = nextPrev
        }
        return cursor
    }

    private func nextWordBoundary(after offset: Int) -> Int {
        var cursor = min(max(offset, 0), rope.byteCount)
        while let (scalar, next) = scalarAt(cursor), Self.classifyWordScalar(scalar) == .whitespace {
            cursor = next
        }
        guard let (firstScalar, next) = scalarAt(cursor) else {
            return cursor
        }
        let targetClass = Self.classifyWordScalar(firstScalar)
        cursor = next
        while let (scalar, nextNext) = scalarAt(cursor), Self.classifyWordScalar(scalar) == targetClass {
            cursor = nextNext
        }
        return cursor
    }

    private func offsetOnLine(_ line: Int, preferredUTF8Column: Int) -> Int {
        let range = rope.lineByteRange(at: line)
        let maxColumn = range.count - (line < rope.newlineCount ? 1 : 0)
        let rawOffset = range.lowerBound + min(max(0, preferredUTF8Column), maxColumn)
        return snapToScalarBoundary(rawOffset)
    }

    private func leadingIndent(atByteOffset offset: Int) -> String {
        let line = rope.point(forByteOffset: offset).line
        let lineStart = rope.lineByteRange(at: line).lowerBound
        guard offset > lineStart else {
            return ""
        }
        let prefix = rope.slice(byteRange: lineStart..<offset)
        var indent = ""
        for scalar in prefix.unicodeScalars {
            if scalar == " " || scalar == "\t" {
                indent.unicodeScalars.append(scalar)
            } else {
                break
            }
        }
        return indent
    }

    private func wordRange(atByteOffset offset: Int) -> Range<Int>? {
        guard !rope.isEmpty else {
            return nil
        }

        let point = rope.point(forByteOffset: offset)
        let lineRange = rope.lineByteRange(at: point.line)
        let lineEnd = point.line < rope.newlineCount ? lineRange.upperBound - 1 : lineRange.upperBound
        let lineText = rope.slice(byteRange: lineRange.lowerBound..<lineEnd)
        let scalars = lineText.unicodeScalars
        guard !scalars.isEmpty else {
            return nil
        }

        let relativeByte = min(max(offset - lineRange.lowerBound, 0), lineText.utf8.count)
        let utf8Index = lineText.utf8.index(lineText.utf8.startIndex, offsetBy: relativeByte)
        guard let scalarPos = utf8Index.samePosition(in: scalars) else {
            return nil
        }

        var startIdx: String.UnicodeScalarView.Index
        var endIdx: String.UnicodeScalarView.Index

        if scalarPos < scalars.endIndex && BufferSearcher.isWordScalar(scalars[scalarPos]) {
            startIdx = scalarPos
            endIdx = scalars.index(after: scalarPos)
        } else if scalarPos > scalars.startIndex {
            let prev = scalars.index(before: scalarPos)
            guard BufferSearcher.isWordScalar(scalars[prev]) else {
                return nil
            }
            startIdx = prev
            endIdx = scalarPos
        } else {
            return nil
        }

        while startIdx > scalars.startIndex {
            let prev = scalars.index(before: startIdx)
            if BufferSearcher.isWordScalar(scalars[prev]) {
                startIdx = prev
            } else {
                break
            }
        }

        while endIdx < scalars.endIndex && BufferSearcher.isWordScalar(scalars[endIdx]) {
            endIdx = scalars.index(after: endIdx)
        }

        let startByte = lineRange.lowerBound + lineText.utf8.distance(from: lineText.startIndex, to: startIdx)
        let endByte = lineRange.lowerBound + lineText.utf8.distance(from: lineText.startIndex, to: endIdx)
        return startByte..<endByte
    }

    private func touchedLineRange(for selection: Selection) -> ClosedRange<Int> {
        let startLine = rope.point(forByteOffset: selection.start).line
        var endLine = rope.point(forByteOffset: selection.end).line
        if !selection.isCaret && endLine > startLine && selection.end == rope.lineByteRange(at: endLine).lowerBound {
            endLine -= 1
        }
        return startLine...endLine
    }

    private func uniqueTouchedLines(for selections: [Selection]) -> [Int] {
        var seen: Set<Int> = []
        for selection in selections {
            for line in touchedLineRange(for: selection) {
                seen.insert(line)
            }
        }
        return seen.sorted()
    }

    private func mergedTouchedLineBlocks(for selections: [Selection]) -> [ClosedRange<Int>] {
        let ranges = selections.map { touchedLineRange(for: $0) }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Int>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    public var finalLineEnding: String {
        lineEnding(forLine: rope.newlineCount)
    }

    private func lineEnding(forLine line: Int) -> String {
        guard rope.newlineCount > 0 else { return "\n" }
        let terminatedLine = min(line, rope.newlineCount - 1)
        return rope.slice(byteRange: lineContentEnd(at: terminatedLine)..<rope.lineByteRange(at: terminatedLine).upperBound)
    }

    private func lineContentEnd(at line: Int) -> Int {
        let range = rope.lineByteRange(at: line)
        guard line < rope.newlineCount else { return range.upperBound }
        let lf = range.upperBound - 1
        if lf > range.lowerBound, rope.root.isUTF8Boundary(atByteOffset: lf - 1),
           rope.slice(byteRange: (lf - 1)..<lf) == "\r"
        {
            return lf - 1
        }
        return lf
    }

    private mutating func applyLineEdits(_ edits: [EditOperation], remapping active: SelectionSet) {
        let updated = active.selections.map { selection in
            let start = adjustOffset(selection.start, after: edits)
            let end = adjustOffset(selection.end, after: edits, includeInsertionAtOffset: selection.isCaret)
            return selection.isReversed ? Selection(anchor: end, head: start) : Selection(anchor: start, head: end)
        }
        applyLineEdits(edits, selections: SelectionSet(updated, primaryIndex: active.primaryIndex))
    }

    private mutating func applyLineEdits(_ edits: [EditOperation], selections updated: SelectionSet) {
        guard edits.contains(where: { !$0.range.isEmpty || !$0.replacement.isEmpty }) else { return }
        undoHistory.recordBeforeEdit(rope: rope, selections: selections, kind: .none)
        for edit in edits.reversed() {
            rope.replace(byteRange: edit.range, with: edit.replacement)
        }
        selections = updated.clamped(to: rope.byteCount)
        isDirty = rope != savedRope
    }

    private func leadingWhitespaceByteCount(in line: String) -> Int {
        var count = 0
        for byte in line.utf8 {
            if byte == 0x20 || byte == 0x09 {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private func adjustOffset(_ offset: Int, after edits: [EditOperation], includeInsertionAtOffset: Bool = true) -> Int {
        var delta = 0
        for edit in edits {
            let editDelta = edit.replacement.utf8.count - edit.range.count
            if edit.range.isEmpty {
                if edit.range.lowerBound < offset || (includeInsertionAtOffset && edit.range.lowerBound == offset) {
                    delta += editDelta
                } else {
                    break
                }
            } else if edit.range.upperBound <= offset {
                delta += editDelta
            } else if edit.range.lowerBound < offset {
                return edit.range.lowerBound + edit.replacement.utf8.count + delta
            } else {
                break
            }
        }
        return offset + delta
    }

    private func expandRegexReplacement(_ template: String, captures: [String]) -> String {
        var result = ""
        let scalars = Array(template.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar == "\\", i + 1 < scalars.count {
                let next = scalars[i + 1]
                switch next {
                case "n":
                    result.append("\n")
                    i += 2
                    continue
                case "t":
                    result.append("\t")
                    i += 2
                    continue
                case "\\":
                    result.append("\\")
                    i += 2
                    continue
                case "$":
                    result.append("$")
                    i += 2
                    continue
                default:
                    break
                }
            } else if scalar == "$", i + 1 < scalars.count {
                let next = scalars[i + 1]
                if next.value >= 0x30 && next.value <= 0x39 {
                    var groupIndex = Int(next.value - 0x30)
                    var j = i + 2
                    while j < scalars.count, scalars[j].value >= 0x30 && scalars[j].value <= 0x39 {
                        let candidate = groupIndex * 10 + Int(scalars[j].value - 0x30)
                        if candidate < captures.count {
                            groupIndex = candidate
                            j += 1
                        } else {
                            break
                        }
                    }
                    if groupIndex < captures.count {
                        result.append(captures[groupIndex])
                        i = j
                        continue
                    }
                }
            }
            result.unicodeScalars.append(scalar)
            i += 1
        }
        return result
    }
}
