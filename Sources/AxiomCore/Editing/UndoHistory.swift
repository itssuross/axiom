public struct EditSnapshot: Sendable, Equatable {
    public let rope: Rope
    public let selections: SelectionSet

    public init(rope: Rope, selections: SelectionSet) {
        self.rope = rope
        self.selections = selections
    }
}

public struct UndoHistory: Sendable, Equatable {
    public enum CoalescingKind: Sendable, Equatable {
        case insert
        case delete
        case none
    }

    public static let defaultMaxEntries = 500
    public static let defaultCoalescingWindowNanoseconds: UInt64 = 500_000_000

    public let maxEntries: Int
    public let coalescingWindowNanoseconds: UInt64

    private var undoStack: [EditSnapshot] = []
    private var redoStack: [EditSnapshot] = []
    private var lastCoalescingKind: CoalescingKind?
    private var lastEditTimestamp: UInt64?

    public init(
        maxEntries: Int = UndoHistory.defaultMaxEntries,
        coalescingWindowNanoseconds: UInt64 = UndoHistory.defaultCoalescingWindowNanoseconds
    ) {
        self.maxEntries = max(0, maxEntries)
        self.coalescingWindowNanoseconds = coalescingWindowNanoseconds
    }

    public var canUndo: Bool {
        !undoStack.isEmpty
    }

    public var canRedo: Bool {
        !redoStack.isEmpty
    }

    public mutating func recordBeforeEdit(
        rope: Rope,
        selections: SelectionSet,
        kind: CoalescingKind,
        timestampNanoseconds: UInt64 = 0
    ) {
        redoStack.removeAll()

        if kind != .none,
            !undoStack.isEmpty,
            lastCoalescingKind == kind,
            let previousTimestamp = lastEditTimestamp,
            timestampNanoseconds >= previousTimestamp,
            timestampNanoseconds - previousTimestamp <= coalescingWindowNanoseconds
        {
            lastEditTimestamp = timestampNanoseconds
            return
        }

        guard maxEntries > 0 else {
            breakCoalescing()
            return
        }

        undoStack.append(EditSnapshot(rope: rope, selections: selections))
        if undoStack.count > maxEntries {
            undoStack.removeFirst(undoStack.count - maxEntries)
        }

        if kind == .none {
            breakCoalescing()
        } else {
            lastCoalescingKind = kind
            lastEditTimestamp = timestampNanoseconds
        }
    }

    public mutating func breakCoalescing() {
        lastCoalescingKind = nil
        lastEditTimestamp = nil
    }

    public mutating func undo(
        currentRope: Rope,
        currentSelections: SelectionSet
    ) -> EditSnapshot? {
        guard let previous = undoStack.popLast() else {
            return nil
        }
        redoStack.append(EditSnapshot(rope: currentRope, selections: currentSelections))
        breakCoalescing()
        return previous
    }

    public mutating func redo(
        currentRope: Rope,
        currentSelections: SelectionSet
    ) -> EditSnapshot? {
        guard let next = redoStack.popLast() else {
            return nil
        }
        if maxEntries > 0 {
            undoStack.append(EditSnapshot(rope: currentRope, selections: currentSelections))
            if undoStack.count > maxEntries {
                undoStack.removeFirst(undoStack.count - maxEntries)
            }
        }
        breakCoalescing()
        return next
    }
}
