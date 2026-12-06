import Foundation

public enum TerminalColor: Sendable, Equatable, Hashable {
    case defaultForeground
    case defaultBackground
    case ansi(UInt8)
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

public struct TerminalCellAttributes: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let bold = TerminalCellAttributes(rawValue: 1 << 0)
    public static let dim = TerminalCellAttributes(rawValue: 1 << 1)
    public static let italic = TerminalCellAttributes(rawValue: 1 << 2)
    public static let underline = TerminalCellAttributes(rawValue: 1 << 3)
    public static let inverse = TerminalCellAttributes(rawValue: 1 << 4)
}

public struct TerminalCell: Sendable, Equatable {
    public var scalar: Unicode.Scalar
    public var foreground: TerminalColor
    public var background: TerminalColor
    public var attributes: TerminalCellAttributes
    public var width: UInt8
    public var hyperlinkID: UInt32

    public static let blank = TerminalCell()

    public init(
        scalar: Unicode.Scalar = " ",
        foreground: TerminalColor = .defaultForeground,
        background: TerminalColor = .defaultBackground,
        attributes: TerminalCellAttributes = [],
        width: UInt8 = 1,
        hyperlinkID: UInt32 = 0
    ) {
        self.scalar = scalar
        self.foreground = foreground
        self.background = background
        self.attributes = attributes
        self.width = width
        self.hyperlinkID = hyperlinkID
    }
}

public enum TerminalPromptMarkKind: UInt8, Sendable, Equatable, Hashable {
    case promptStart
    case commandStart
    case commandExecuted
    case commandFinished
}

public struct TerminalSearchMatch: Sendable, Equatable, Hashable {
    public let historyRow: Int
    public let startColumn: Int
    public let endColumn: Int

    public init(historyRow: Int, startColumn: Int, endColumn: Int) {
        self.historyRow = historyRow
        self.startColumn = startColumn
        self.endColumn = endColumn
    }
}

public struct TerminalCursorState: Sendable, Equatable {
    public var row: Int
    public var column: Int
    public var isVisible: Bool

    public init(row: Int = 0, column: Int = 0, isVisible: Bool = true) {
        self.row = row
        self.column = column
        self.isVisible = isVisible
    }
}

public struct TerminalGrid: Sendable, Equatable {
    private struct SavedCursorState: Sendable, Equatable {
        var row: Int
        var column: Int
        var foreground: TerminalColor
        var background: TerminalColor
        var attributes: TerminalCellAttributes
        var pendingWrap: Bool
    }

    private struct ScreenBackup: Sendable, Equatable {
        var rows: [[TerminalCell]]
        var cursor: TerminalCursorState
        var pendingWrap: Bool
        var savedCursor: SavedCursorState?
        var scrollTop: Int
        var scrollBottom: Int
    }

    public private(set) var columns: Int
    public private(set) var rows: Int
    public let maxScrollbackLines: Int

    public var cursor: TerminalCursorState
    public var currentForeground: TerminalColor
    public var currentBackground: TerminalColor
    public var currentAttributes: TerminalCellAttributes
    public var currentHyperlinkID: UInt32

    public private(set) var isAlternateScreen: Bool
    public private(set) var scrollTop: Int
    public private(set) var scrollBottom: Int

    private var grid: [[TerminalCell]]
    private var scrollback: [[TerminalCell]]
    private var scrollbackStart = 0
    private var historyCount = 0
    private var primaryViewportOffset = 0
    private var primaryLiveRow = 0
    private var hyperlinksByID: [UInt32: String] = [:]
    private var hyperlinkIDsByURL: [String: UInt32] = [:]
    private var nextHyperlinkID: UInt32 = 1
    private var promptStartRows: Set<Int> = []
    private var promptMarksByHistoryRow: [Int: TerminalPromptMarkKind] = [:]

    public var liveRow: Int { isAlternateScreen ? 0 : primaryLiveRow }
    public var allHyperlinks: [UInt32: String] { hyperlinksByID }
    public var promptRows: [Int] {
        guard !isAlternateScreen else { return [] }
        let minRow = primaryLiveRow - historyCount
        let maxRow = primaryLiveRow + rows - 1
        return promptStartRows.filter { $0 >= minRow && $0 <= maxRow }.sorted()
    }
    private var pendingWrap: Bool
    private var savedCursor: SavedCursorState?
    private var primaryBackup: ScreenBackup?

    public var scrollbackCount: Int {
        isAlternateScreen ? 0 : historyCount
    }

    public var viewportScrollOffset: Int {
        isAlternateScreen ? 0 : primaryViewportOffset
    }

    public mutating func scrollViewport(byDeltaLines delta: Int) {
        let step = max(-viewportScrollOffset, min(delta, scrollbackCount - viewportScrollOffset))
        if !isAlternateScreen {
            primaryViewportOffset += step
        }
    }

    public mutating func scrollToBottom() {
        primaryViewportOffset = 0
    }

    public mutating func clearScrollback() {
        scrollback.removeAll()
        scrollbackStart = 0
        historyCount = 0
        prunePromptMarks()
        scrollToBottom()
    }

    public mutating func setActiveHyperlink(_ url: String?) {
        guard let url, !url.isEmpty else {
            currentHyperlinkID = 0
            return
        }
        if let existing = hyperlinkIDsByURL[url] {
            currentHyperlinkID = existing
            return
        }
        if hyperlinksByID.count >= 4_096 {
            hyperlinksByID.removeAll(keepingCapacity: true)
            hyperlinkIDsByURL.removeAll(keepingCapacity: true)
        }
        let id = nextHyperlinkID
        nextHyperlinkID = nextHyperlinkID == UInt32.max ? 1 : nextHyperlinkID + 1
        hyperlinksByID[id] = url
        hyperlinkIDsByURL[url] = id
        currentHyperlinkID = id
    }

    public func hyperlinkURL(for id: UInt32) -> String? {
        guard id != 0 else { return nil }
        return hyperlinksByID[id]
    }

    public mutating func recordPromptMark(_ kind: TerminalPromptMarkKind) {
        guard !isAlternateScreen else { return }
        let historyRow = primaryLiveRow + cursor.row
        promptMarksByHistoryRow[historyRow] = kind
        if kind == .promptStart {
            promptStartRows.insert(historyRow)
        }
        prunePromptMarks()
    }

    public func promptMark(atHistoryRow historyRow: Int) -> TerminalPromptMarkKind? {
        promptMarksByHistoryRow[historyRow]
    }

    public mutating func scrollToHistoryRow(_ historyRow: Int) {
        guard !isAlternateScreen else { return }
        let desiredOffset = primaryLiveRow - historyRow
        primaryViewportOffset = max(0, min(historyCount, desiredOffset))
    }

    public func previousPromptRow(before currentTopHistoryRow: Int) -> Int? {
        promptRows.last(where: { $0 < currentTopHistoryRow })
    }

    public func nextPromptRow(after currentTopHistoryRow: Int) -> Int? {
        promptRows.first(where: { $0 > currentTopHistoryRow })
    }

    public mutating func jumpToPreviousPrompt() -> Bool {
        guard !isAlternateScreen else { return false }
        let currentTop = primaryLiveRow - primaryViewportOffset
        let anchor = primaryViewportOffset == 0 ? (primaryLiveRow + cursor.row) : currentTop
        guard let target = previousPromptRow(before: anchor) else { return false }
        scrollToHistoryRow(target)
        return true
    }

    public mutating func jumpToNextPrompt() -> Bool {
        guard !isAlternateScreen else { return false }
        let currentTop = primaryLiveRow - primaryViewportOffset
        guard let target = nextPromptRow(after: currentTop) else {
            if primaryViewportOffset > 0 {
                scrollToBottom()
                return true
            }
            return false
        }
        if target >= primaryLiveRow {
            scrollToBottom()
        } else {
            scrollToHistoryRow(target)
        }
        return true
    }

    public func search(_ query: String, caseSensitive: Bool = false) -> [TerminalSearchMatch] {
        guard !query.isEmpty else { return [] }
        let needle = caseSensitive ? query : query.lowercased()
        guard !needle.isEmpty else { return [] }

        var matches: [TerminalSearchMatch] = []
        let totalScrollback = scrollbackCount
        let minHistoryRow = liveRow - totalScrollback
        let totalRows = totalScrollback + rows

        for index in 0..<totalRows {
            let historyRow = minHistoryRow + index
            let rowCells: [TerminalCell]
            if index < totalScrollback {
                let ringIndex = historyIndex(at: index)
                rowCells = scrollback[ringIndex]
            } else {
                rowCells = grid[index - totalScrollback]
            }

            var text = ""
            var colStarts: [Int] = []
            var colEnds: [Int] = []
            text.reserveCapacity(rowCells.count)
            colStarts.reserveCapacity(rowCells.count)
            colEnds.reserveCapacity(rowCells.count)

            for (col, cell) in rowCells.enumerated() where cell.width > 0 {
                text.unicodeScalars.append(cell.scalar)
                colStarts.append(col)
                colEnds.append(col + Int(cell.width))
            }
            guard !text.isEmpty else { continue }

            let haystack = caseSensitive ? text : text.lowercased()
            var searchStart = haystack.startIndex
            while searchStart < haystack.endIndex,
                  let found = haystack.range(of: needle, range: searchStart..<haystack.endIndex)
            {
                let startScalarIndex = haystack.unicodeScalars.distance(from: haystack.startIndex, to: found.lowerBound)
                let endScalarIndex = haystack.unicodeScalars.distance(from: haystack.startIndex, to: found.upperBound)
                if startScalarIndex < colStarts.count, endScalarIndex > startScalarIndex, endScalarIndex <= colEnds.count {
                    matches.append(
                        TerminalSearchMatch(
                            historyRow: historyRow,
                            startColumn: colStarts[startScalarIndex],
                            endColumn: colEnds[endScalarIndex - 1]
                        )
                    )
                }
                searchStart = found.upperBound
            }
        }
        return matches
    }

    public static func detectURL(
        in rowCells: [TerminalCell],
        at column: Int,
        hyperlinks: [UInt32: String] = [:]
    ) -> URL? {
        guard !rowCells.isEmpty else { return nil }
        var resolvedCol = max(0, min(rowCells.count - 1, column))
        if resolvedCol > 0 && rowCells[resolvedCol].width == 0 {
            resolvedCol -= 1
        }
        let cell = rowCells[resolvedCol]
        if cell.hyperlinkID != 0,
           let raw = hyperlinks[cell.hyperlinkID],
           let url = validatedExternalURL(from: raw)
        {
            return url
        }

        var rowText = ""
        var scalarToCol: [Int] = []
        var scalarColWidths: [Int] = []
        rowText.reserveCapacity(rowCells.count)
        for (idx, c) in rowCells.enumerated() where c.width > 0 {
            rowText.unicodeScalars.append(c.scalar)
            scalarToCol.append(idx)
            scalarColWidths.append(Int(c.width))
        }

        let prefixes = ["https://", "http://"]
        var searchStart = rowText.startIndex
        while searchStart < rowText.endIndex {
            var nextRange: Range<String.Index>?
            for prefix in prefixes {
                if let r = rowText.range(of: prefix, range: searchStart..<rowText.endIndex) {
                    if nextRange == nil || r.lowerBound < nextRange!.lowerBound {
                        nextRange = r
                    }
                }
            }
            guard let startRange = nextRange else { break }

            var endIndex = startRange.upperBound
            while endIndex < rowText.endIndex {
                let ch = rowText[endIndex]
                if ch.isWhitespace || ch == "\"" || ch == "'" || ch == "<" || ch == ">" {
                    break
                }
                endIndex = rowText.index(after: endIndex)
            }

            var candidate = String(rowText[startRange.lowerBound..<endIndex])
            while let last = candidate.last {
                if [".", ",", ";", ":", "!", "?"].contains(last) {
                    candidate.removeLast()
                } else if last == ")", candidate.filter({ $0 == ")" }).count > candidate.filter({ $0 == "(" }).count {
                    candidate.removeLast()
                } else if last == "]", candidate.filter({ $0 == "]" }).count > candidate.filter({ $0 == "[" }).count {
                    candidate.removeLast()
                } else {
                    break
                }
            }

            let trimmedEnd = rowText.index(startRange.lowerBound, offsetBy: candidate.count)
            let startScalarIdx = rowText.unicodeScalars.distance(from: rowText.startIndex, to: startRange.lowerBound)
            let endScalarIdx = rowText.unicodeScalars.distance(from: rowText.startIndex, to: trimmedEnd)
            if startScalarIdx < scalarToCol.count, endScalarIdx > startScalarIdx, endScalarIdx <= scalarToCol.count {
                let startCol = scalarToCol[startScalarIdx]
                let endCol = scalarToCol[endScalarIdx - 1] + scalarColWidths[endScalarIdx - 1]
                if resolvedCol >= startCol && resolvedCol < endCol,
                   let url = validatedExternalURL(from: candidate)
                {
                    return url
                }
            }
            searchStart = endIndex
        }
        return nil
    }

    private static func validatedExternalURL(from raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "file"].contains(scheme)
        else {
            return nil
        }
        if (scheme == "http" || scheme == "https"), (url.host ?? "").isEmpty {
            return nil
        }
        return url
    }

    private mutating func prunePromptMarks() {
        let minRow = primaryLiveRow - historyCount
        promptStartRows = promptStartRows.filter { $0 >= minRow }
        promptMarksByHistoryRow = promptMarksByHistoryRow.filter { $0.key >= minRow }
    }

    public func visibleRow(at viewportRow: Int) -> [TerminalCell] {
        visibleRow(viewportRow, scrollbackOffset: viewportScrollOffset)
    }

    public init(columns: Int = 80, rows: Int = 24, maxScrollbackLines: Int = 5_000) {
        let clampedColumns = max(2, columns)
        let clampedRows = max(1, rows)
        self.columns = clampedColumns
        self.rows = clampedRows
        self.maxScrollbackLines = max(0, maxScrollbackLines)
        self.cursor = TerminalCursorState()
        self.currentForeground = .defaultForeground
        self.currentBackground = .defaultBackground
        self.currentAttributes = []
        self.currentHyperlinkID = 0
        self.isAlternateScreen = false
        self.scrollTop = 0
        self.scrollBottom = clampedRows
        self.grid = Self.makeBlankGrid(columns: clampedColumns, rows: clampedRows)
        self.scrollback = []
        self.pendingWrap = false
        self.savedCursor = nil
        self.primaryBackup = nil
    }

    public mutating func resetStyle() {
        currentForeground = .defaultForeground
        currentBackground = .defaultBackground
        currentAttributes = []
    }

    public mutating func reset() {
        isAlternateScreen = false
        primaryBackup = nil
        scrollToBottom()
        grid = Self.makeBlankGrid(columns: columns, rows: rows)
        cursor = TerminalCursorState()
        resetStyle()
        currentHyperlinkID = 0
        hyperlinksByID.removeAll(keepingCapacity: true)
        hyperlinkIDsByURL.removeAll(keepingCapacity: true)
        promptStartRows.removeAll(keepingCapacity: true)
        promptMarksByHistoryRow.removeAll(keepingCapacity: true)
        scrollTop = 0
        scrollBottom = rows
        pendingWrap = false
        savedCursor = nil
    }

    public mutating func saveCursor() {
        savedCursor = SavedCursorState(
            row: cursor.row,
            column: cursor.column,
            foreground: currentForeground,
            background: currentBackground,
            attributes: currentAttributes,
            pendingWrap: pendingWrap
        )
    }

    public mutating func restoreCursor() {
        guard let saved = savedCursor else {
            return
        }
        cursor.row = clampRow(saved.row)
        cursor.column = clampColumn(saved.column)
        currentForeground = saved.foreground
        currentBackground = saved.background
        currentAttributes = saved.attributes
        pendingWrap = saved.pendingWrap && cursor.column == columns - 1
    }

    public mutating func setScrollRegion(top: Int, bottom: Int) {
        let clampedTop = max(0, min(top, rows - 1))
        let clampedBottom = max(clampedTop + 1, min(bottom, rows))
        scrollTop = clampedTop
        scrollBottom = clampedBottom
        cursor.row = 0
        cursor.column = 0
        pendingWrap = false
    }

    public mutating func useAlternateScreen(enabled: Bool) {
        if enabled == isAlternateScreen {
            return
        }
        if enabled {
            primaryBackup = ScreenBackup(
                rows: grid,
                cursor: cursor,
                pendingWrap: pendingWrap,
                savedCursor: savedCursor,
                scrollTop: scrollTop,
                scrollBottom: scrollBottom
            )
            grid = Self.makeBlankGrid(columns: columns, rows: rows)
            cursor = TerminalCursorState(row: 0, column: 0, isVisible: cursor.isVisible)
            pendingWrap = false
            savedCursor = nil
            scrollTop = 0
            scrollBottom = rows
            isAlternateScreen = true
        } else {
            isAlternateScreen = false
            if let backup = primaryBackup {
                grid = Self.resizeRows(backup.rows, columns: columns, rows: rows)
                let visible = cursor.isVisible
                cursor = TerminalCursorState(
                    row: clampRow(backup.cursor.row),
                    column: clampColumn(backup.cursor.column),
                    isVisible: visible
                )
                pendingWrap = backup.pendingWrap && cursor.column == columns - 1
                savedCursor = backup.savedCursor
                scrollTop = max(0, min(backup.scrollTop, rows - 1))
                scrollBottom = max(scrollTop + 1, min(backup.scrollBottom, rows))
            } else {
                grid = Self.makeBlankGrid(columns: columns, rows: rows)
                scrollTop = 0
                scrollBottom = rows
                pendingWrap = false
            }
            primaryBackup = nil
        }
    }

    public mutating func putScalar(_ scalar: Unicode.Scalar) {
        let cellWidth = Self.displayWidth(of: scalar)
        if cellWidth == 0 {
            return
        }

        // VT100 pending-wrap: writing at the right margin holds the cursor on the last column
        // until the next printable scalar arrives, so line-filling output does not scroll early.
        if pendingWrap {
            pendingWrap = false
            cursor.column = 0
            advanceLine()
        }

        if cellWidth == 2 && cursor.column == columns - 1 {
            clearWideOverlap(row: cursor.row, column: cursor.column)
            grid[cursor.row][cursor.column] = eraseCell()
            cursor.column = 0
            advanceLine()
        }

        let row = cursor.row
        let col = cursor.column

        clearWideOverlap(row: row, column: col)
        if cellWidth == 2, col + 1 < columns {
            clearWideOverlap(row: row, column: col + 1)
        }

        grid[row][col] = TerminalCell(
            scalar: scalar,
            foreground: currentForeground,
            background: currentBackground,
            attributes: currentAttributes,
            width: cellWidth,
            hyperlinkID: currentHyperlinkID
        )

        if cellWidth == 2, col + 1 < columns {
            grid[row][col + 1] = TerminalCell(
                scalar: " ",
                foreground: currentForeground,
                background: currentBackground,
                attributes: currentAttributes,
                width: 0,
                hyperlinkID: currentHyperlinkID
            )
            if col + 2 >= columns {
                cursor.column = columns - 1
                pendingWrap = true
            } else {
                cursor.column = col + 2
            }
        } else {
            if col + 1 >= columns {
                cursor.column = columns - 1
                pendingWrap = true
            } else {
                cursor.column = col + 1
            }
        }
    }

    public mutating func newline() {
        pendingWrap = false
        advanceLine()
    }

    public mutating func carriageReturn() {
        pendingWrap = false
        cursor.column = 0
    }

    public mutating func backspace() {
        pendingWrap = false
        if cursor.column > 0 {
            cursor.column -= 1
        }
    }

    public mutating func tab(width: Int = 8) {
        pendingWrap = false
        let step = max(1, width)
        let nextStop = ((cursor.column / step) + 1) * step
        cursor.column = min(columns - 1, nextStop)
    }

    public mutating func reverseIndex() {
        pendingWrap = false
        if cursor.row == scrollTop {
            scrollDown(lines: 1)
        } else if cursor.row > 0 {
            cursor.row -= 1
        }
    }

    public mutating func moveCursor(row: Int, column: Int) {
        pendingWrap = false
        cursor.row = clampRow(row)
        cursor.column = clampColumn(column)
    }

    public mutating func moveCursorRelative(dRow: Int, dColumn: Int) {
        pendingWrap = false
        cursor.row = clampRow(cursor.row + dRow)
        cursor.column = clampColumn(cursor.column + dColumn)
    }

    public mutating func eraseInDisplay(mode: Int) {
        pendingWrap = false
        let fill = eraseCell()
        switch mode {
        case 0:
            eraseRow(cursor.row, from: cursor.column, to: columns, fill: fill)
            if cursor.row + 1 < rows {
                for r in (cursor.row + 1)..<rows {
                    grid[r] = Array(repeating: fill, count: columns)
                }
            }
        case 1:
            if cursor.row > 0 {
                for r in 0..<cursor.row {
                    grid[r] = Array(repeating: fill, count: columns)
                }
            }
            eraseRow(cursor.row, from: 0, to: min(columns, cursor.column + 1), fill: fill)
        case 2:
            for r in 0..<rows {
                grid[r] = Array(repeating: fill, count: columns)
            }
        case 3:
            for r in 0..<rows {
                grid[r] = Array(repeating: fill, count: columns)
            }
            if !isAlternateScreen {
                clearScrollback()
            }
        default:
            break
        }
    }

    public mutating func eraseInLine(mode: Int) {
        pendingWrap = false
        let fill = eraseCell()
        switch mode {
        case 0:
            eraseRow(cursor.row, from: cursor.column, to: columns, fill: fill)
        case 1:
            eraseRow(cursor.row, from: 0, to: min(columns, cursor.column + 1), fill: fill)
        case 2:
            grid[cursor.row] = Array(repeating: fill, count: columns)
        default:
            break
        }
    }

    public mutating func scrollUp(lines: Int) {
        let count = max(0, lines)
        guard count > 0, scrollTop < scrollBottom else {
            return
        }
        let regionHeight = scrollBottom - scrollTop
        let effectiveCount = min(count, regionHeight)

        if !isAlternateScreen && scrollTop == 0 {
            appendHistory(grid.prefix(effectiveCount))
        }

        if effectiveCount < regionHeight {
            for r in scrollTop..<(scrollBottom - effectiveCount) {
                grid[r] = grid[r + effectiveCount]
            }
        }
        let blankRow = Array(repeating: eraseCell(), count: columns)
        for r in (scrollBottom - effectiveCount)..<scrollBottom {
            grid[r] = blankRow
        }
    }

    public mutating func scrollDown(lines: Int) {
        let count = max(0, lines)
        guard count > 0, scrollTop < scrollBottom else {
            return
        }
        let regionHeight = scrollBottom - scrollTop
        let effectiveCount = min(count, regionHeight)

        if effectiveCount < regionHeight {
            for r in stride(from: scrollBottom - 1, through: scrollTop + effectiveCount, by: -1) {
                grid[r] = grid[r - effectiveCount]
            }
        }
        let blankRow = Array(repeating: eraseCell(), count: columns)
        for r in scrollTop..<(scrollTop + effectiveCount) {
            grid[r] = blankRow
        }
    }

    public mutating func insertLines(_ count: Int) {
        pendingWrap = false
        guard count > 0, cursor.row >= scrollTop, cursor.row < scrollBottom else {
            return
        }
        let effective = min(count, scrollBottom - cursor.row)
        if cursor.row + effective < scrollBottom {
            for r in stride(from: scrollBottom - 1, through: cursor.row + effective, by: -1) {
                grid[r] = grid[r - effective]
            }
        }
        let blankRow = Array(repeating: eraseCell(), count: columns)
        for r in cursor.row..<(cursor.row + effective) {
            grid[r] = blankRow
        }
        cursor.column = 0
    }

    public mutating func deleteLines(_ count: Int) {
        pendingWrap = false
        guard count > 0, cursor.row >= scrollTop, cursor.row < scrollBottom else {
            return
        }
        let effective = min(count, scrollBottom - cursor.row)
        if cursor.row + effective < scrollBottom {
            for r in cursor.row..<(scrollBottom - effective) {
                grid[r] = grid[r + effective]
            }
        }
        let blankRow = Array(repeating: eraseCell(), count: columns)
        for r in (scrollBottom - effective)..<scrollBottom {
            grid[r] = blankRow
        }
        cursor.column = 0
    }

    public mutating func insertCharacters(_ count: Int) {
        pendingWrap = false
        guard count > 0 else {
            return
        }
        let row = cursor.row
        let col = cursor.column
        let effective = min(count, columns - col)
        clearWideOverlap(row: row, column: col)

        if col + effective < columns {
            for c in stride(from: columns - 1, through: col + effective, by: -1) {
                grid[row][c] = grid[row][c - effective]
            }
        }
        let fill = eraseCell()
        for c in col..<(col + effective) {
            grid[row][c] = fill
        }
        if grid[row][columns - 1].width == 2 {
            grid[row][columns - 1] = fill
        }
    }

    public mutating func deleteCharacters(_ count: Int) {
        pendingWrap = false
        guard count > 0 else {
            return
        }
        let row = cursor.row
        let col = cursor.column
        let effective = min(count, columns - col)
        clearWideOverlap(row: row, column: col)
        if col + effective < columns {
            clearWideOverlap(row: row, column: col + effective)
        }

        if col + effective < columns {
            for c in col..<(columns - effective) {
                grid[row][c] = grid[row][c + effective]
            }
        }
        let fill = eraseCell()
        for c in (columns - effective)..<columns {
            grid[row][c] = fill
        }
    }

    public mutating func resize(columns newColumns: Int, rows newRows: Int) {
        let clampedColumns = max(2, newColumns)
        let clampedRows = max(1, newRows)
        guard clampedColumns != columns || clampedRows != rows else {
            return
        }
        if isAlternateScreen {
            grid = Self.resizeRows(grid, columns: clampedColumns, rows: clampedRows)
            if var backup = primaryBackup {
                let (resized, shift) = resizePrimary(
                    backup.rows, cursorRow: backup.cursor.row, columns: clampedColumns, rows: clampedRows
                )
                backup.rows = resized
                backup.cursor.row += shift
                backup.cursor.column = min(backup.cursor.column, clampedColumns - 1)
                backup.savedCursor = Self.shiftSavedCursor(
                    backup.savedCursor, by: shift, columns: clampedColumns, rows: clampedRows
                )
                backup.pendingWrap = backup.pendingWrap && clampedColumns == columns
                backup.scrollTop = 0
                backup.scrollBottom = clampedRows
                primaryBackup = backup
            }
        } else {
            let (resized, shift) = resizePrimary(
                grid, cursorRow: cursor.row, columns: clampedColumns, rows: clampedRows
            )
            grid = resized
            cursor.row += shift
            savedCursor = Self.shiftSavedCursor(savedCursor, by: shift, columns: clampedColumns, rows: clampedRows)
        }
        pendingWrap = pendingWrap && clampedColumns == columns
        columns = clampedColumns
        rows = clampedRows
        scrollTop = 0
        scrollBottom = clampedRows
        cursor.row = clampRow(cursor.row)
        cursor.column = clampColumn(cursor.column)
    }

    private mutating func appendHistory(_ lines: ArraySlice<[TerminalCell]>) {
        primaryLiveRow += lines.count
        guard maxScrollbackLines > 0 else { return }
        for line in lines {
            let index = historyIndex(at: historyCount)
            if index == scrollback.count {
                scrollback.append(line)
            } else {
                scrollback[index] = line
            }

            if historyCount == maxScrollbackLines {
                scrollbackStart = historyIndex(at: 1)
            } else {
                historyCount += 1
            }
        }
        if primaryViewportOffset > 0 {
            primaryViewportOffset = min(historyCount, primaryViewportOffset + lines.count)
        }
        prunePromptMarks()
    }

    private func historyIndex(at offset: Int) -> Int {
        (scrollbackStart + offset) % maxScrollbackLines
    }

    private mutating func resizePrimary(
        _ source: [[TerminalCell]], cursorRow: Int, columns: Int, rows: Int
    ) -> (rows: [[TerminalCell]], cursorShift: Int) {
        if rows < source.count {
            let removed = min(cursorRow, source.count - rows)
            appendHistory(source.prefix(removed))
            return (Self.resizeRows(Array(source.dropFirst(removed)), columns: columns, rows: rows), -removed)
        }
        let restored = min(rows - source.count, historyCount)
        guard restored > 0 else {
            return (Self.resizeRows(source, columns: columns, rows: rows), 0)
        }
        let remaining = historyCount - restored
        var prefix: [[TerminalCell]] = []
        prefix.reserveCapacity(restored)
        for offset in remaining..<historyCount {
            let index = historyIndex(at: offset)
            prefix.append(scrollback[index])
            scrollback[index] = []
        }
        historyCount = remaining
        if historyCount == 0 { scrollbackStart = 0 }
        primaryLiveRow -= restored
        primaryViewportOffset = max(0, primaryViewportOffset - restored)
        return (Self.resizeRows(prefix + source, columns: columns, rows: rows), restored)
    }

    private static func shiftSavedCursor(
        _ saved: SavedCursorState?, by shift: Int, columns: Int, rows: Int
    ) -> SavedCursorState? {
        guard var saved else { return nil }
        saved.row = min(max(0, saved.row + shift), rows - 1)
        saved.column = min(saved.column, columns - 1)
        saved.pendingWrap = saved.pendingWrap && saved.column == columns - 1
        return saved
    }

    public func visibleRow(_ row: Int, scrollbackOffset: Int = 0) -> [TerminalCell] {
        let offset = max(0, min(scrollbackOffset, scrollbackCount))
        let relativeRow = clampRow(row) - offset
        if relativeRow < 0 {
            let index = historyIndex(at: historyCount + relativeRow)
            return Self.normalizeRow(scrollback[index], columns: columns)
        }
        return grid[relativeRow]
    }

    public func visibleRows(scrollbackOffset: Int = 0) -> [[TerminalCell]] {
        (0..<rows).map { visibleRow($0, scrollbackOffset: scrollbackOffset) }
    }

    private mutating func advanceLine() {
        if cursor.row == scrollBottom - 1 {
            scrollUp(lines: 1)
        } else if cursor.row < rows - 1 {
            cursor.row += 1
        }
    }

    private mutating func eraseRow(_ row: Int, from start: Int, to end: Int, fill: TerminalCell) {
        let clampedStart = max(0, min(start, columns))
        let clampedEnd = max(clampedStart, min(end, columns))
        guard clampedStart < clampedEnd else {
            return
        }
        if clampedStart > 0 && grid[row][clampedStart].width == 0 {
            grid[row][clampedStart - 1] = fill
        }
        if clampedEnd < columns && grid[row][clampedEnd].width == 0 {
            grid[row][clampedEnd] = fill
        }
        for c in clampedStart..<clampedEnd {
            grid[row][c] = fill
        }
    }

    private mutating func clearWideOverlap(row: Int, column: Int) {
        let existing = grid[row][column]
        if existing.width == 0, column > 0 {
            grid[row][column - 1] = eraseCell()
            grid[row][column] = eraseCell()
        } else if existing.width == 2, column + 1 < columns {
            grid[row][column] = eraseCell()
            grid[row][column + 1] = eraseCell()
        }
    }

    private func eraseCell() -> TerminalCell {
        TerminalCell(
            scalar: " ",
            foreground: .defaultForeground,
            background: currentBackground,
            attributes: [],
            width: 1
        )
    }

    private func clampRow(_ row: Int) -> Int {
        max(0, min(row, rows - 1))
    }

    private func clampColumn(_ column: Int) -> Int {
        max(0, min(column, columns - 1))
    }

    private static func makeBlankGrid(columns: Int, rows: Int) -> [[TerminalCell]] {
        Array(repeating: Array(repeating: TerminalCell.blank, count: columns), count: rows)
    }

    private static func normalizeRow(_ row: [TerminalCell], columns: Int) -> [TerminalCell] {
        if row.count == columns {
            return row
        }
        if row.count > columns {
            var truncated = Array(row.prefix(columns))
            if truncated[columns - 1].width == 2 {
                truncated[columns - 1] = .blank
            }
            return truncated
        }
        var padded = row
        padded.append(contentsOf: repeatElement(TerminalCell.blank, count: columns - row.count))
        return padded
    }

    private static func resizeRows(_ source: [[TerminalCell]], columns: Int, rows: Int) -> [[TerminalCell]] {
        var result: [[TerminalCell]] = []
        result.reserveCapacity(rows)
        let copyCount = min(source.count, rows)
        for r in 0..<copyCount {
            result.append(normalizeRow(source[r], columns: columns))
        }
        if copyCount < rows {
            let blankRow = Array(repeating: TerminalCell.blank, count: columns)
            for _ in copyCount..<rows {
                result.append(blankRow)
            }
        }
        return result
    }

    public static func displayWidth(of scalar: Unicode.Scalar) -> UInt8 {
        let v = scalar.value
        if v >= 0x20 && v < 0x7F {
            return 1
        }
        if v < 0x20 || (v >= 0x7F && v < 0xA0) {
            return 0
        }
        if (v >= 0x0300 && v <= 0x036F)
            || (v >= 0x1AB0 && v <= 0x1AFF)
            || (v >= 0x1DC0 && v <= 0x1DFF)
            || (v >= 0x20D0 && v <= 0x20FF)
            || (v >= 0xFE00 && v <= 0xFE0F)
            || (v >= 0xFE20 && v <= 0xFE2F)
            || v == 0x200B
            || v == 0x200C
            || v == 0x200D
            || v == 0xFEFF
        {
            return 0
        }
        if (v >= 0x1100 && v <= 0x115F)
            || v == 0x2329 || v == 0x232A
            || (v >= 0x231A && v <= 0x231B)
            || (v >= 0x23E9 && v <= 0x23EC)
            || v == 0x23F0 || v == 0x23F3
            || (v >= 0x25FD && v <= 0x25FE)
            || (v >= 0x2614 && v <= 0x2615)
            || (v >= 0x2648 && v <= 0x2653)
            || v == 0x267F || v == 0x2693 || v == 0x26A1
            || (v >= 0x26AA && v <= 0x26AB)
            || (v >= 0x26BD && v <= 0x26BE)
            || (v >= 0x26C4 && v <= 0x26C5)
            || v == 0x26CE || v == 0x26D4 || v == 0x26EA
            || (v >= 0x26F2 && v <= 0x26F3)
            || v == 0x26F5 || v == 0x26FA || v == 0x26FD
            || v == 0x2705 || (v >= 0x270A && v <= 0x270B)
            || v == 0x2728 || v == 0x274C || v == 0x274E
            || (v >= 0x2753 && v <= 0x2755) || v == 0x2757
            || (v >= 0x2795 && v <= 0x2797)
            || v == 0x27B0 || v == 0x27BF
            || (v >= 0x2B1B && v <= 0x2B1C)
            || v == 0x2B50 || v == 0x2B55
            || (v >= 0x2E80 && v <= 0x303E)
            || (v >= 0x3040 && v <= 0xA4CF)
            || (v >= 0xA960 && v <= 0xA97C)
            || (v >= 0xAC00 && v <= 0xD7A3)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0xFE10 && v <= 0xFE19)
            || (v >= 0xFE30 && v <= 0xFE6F)
            || (v >= 0xFF00 && v <= 0xFF60)
            || (v >= 0xFFE0 && v <= 0xFFE6)
            || (v >= 0x1F300 && v <= 0x1F9FF)
            || (v >= 0x1FA00 && v <= 0x1FAFF)
            || (v >= 0x20000 && v <= 0x2FFFD)
            || (v >= 0x30000 && v <= 0x3FFFD)
        {
            return 2
        }
        return 1
    }
}
