public struct TextDocument: Sendable, Equatable {
    public private(set) var rope: Rope
    public var selections: SelectionSet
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
        self.selections = .caret(at: 0)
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
            if !selection.isCaret {
                return EditOperation(range: selection.range, replacement: "")
            }
            let prev = previousScalarBoundary(before: selection.start)
            return EditOperation(range: prev..<selection.start, replacement: "")
        }
        let coalescingKind: UndoHistory.CoalescingKind =
            activeSelections.selections.count == 1 && activeSelections.primary.isCaret
            ? .delete
            : .none
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func deleteForward(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            if !selection.isCaret {
                return EditOperation(range: selection.range, replacement: "")
            }
            let next = nextScalarBoundary(after: selection.end)
            return EditOperation(range: selection.end..<next, replacement: "")
        }
        let coalescingKind: UndoHistory.CoalescingKind =
            activeSelections.selections.count == 1 && activeSelections.primary.isCaret
            ? .delete
            : .none
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: coalescingKind,
            timestampNanoseconds: timestampNanoseconds
        )
    }

    public mutating func insertNewline(timestampNanoseconds: UInt64 = 0) {
        let activeSelections = normalizedSelections()
        let edits = activeSelections.selections.map { selection -> EditOperation in
            let indent = autoIndent ? leadingIndent(atByteOffset: selection.start) : ""
            return EditOperation(range: selection.range, replacement: "\n" + indent)
        }
        applyEdits(
            edits,
            primaryIndex: activeSelections.primaryIndex,
            coalescingKind: .none,
            timestampNanoseconds: timestampNanoseconds
        )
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
                return Selection(anchor: selection.anchor, head: previousScalarBoundary(before: selection.head))
            }
            if !selection.isCaret {
                return .caret(at: selection.start)
            }
            return .caret(at: previousScalarBoundary(before: selection.head))
        }
        selections = SelectionSet(updated, primaryIndex: active.primaryIndex)
        undoHistory.breakCoalescing()
    }

    public mutating func moveRight(extendingSelection: Bool = false) {
        let active = normalizedSelections()
        let updated = active.selections.map { selection -> Selection in
            if extendingSelection {
                return Selection(anchor: selection.anchor, head: nextScalarBoundary(after: selection.head))
            }
            if !selection.isCaret {
                return .caret(at: selection.end)
            }
            return .caret(at: nextScalarBoundary(after: selection.head))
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
            let range = rope.lineByteRange(at: line)
            let newHead = line < rope.newlineCount ? range.upperBound - 1 : range.upperBound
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

        selections = SelectionSet(newCarets, primaryIndex: primaryIndex)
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
}
