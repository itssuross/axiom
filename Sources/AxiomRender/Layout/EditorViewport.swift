import AxiomCore
import AxiomLSP
import CoreGraphics
import CoreText
import Foundation
import simd

public struct ViewportRect: Sendable, Equatable {
    public let x: CGFloat
    public let y: CGFloat
    public let width: CGFloat
    public let height: CGFloat

    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var simd4: SIMD4<Float> {
        SIMD4<Float>(Float(x), Float(y), Float(width), Float(height))
    }
}

public struct WrappedLineSegment: Sendable, Equatable {
    public let rowIndexInLine: Int
    public let startVisualColumn: Int
    public let endVisualColumn: Int
    public let startUTF8Offset: Int
    public let endUTF8Offset: Int

    public init(
        rowIndexInLine: Int,
        startVisualColumn: Int,
        endVisualColumn: Int,
        startUTF8Offset: Int,
        endUTF8Offset: Int
    ) {
        self.rowIndexInLine = rowIndexInLine
        self.startVisualColumn = startVisualColumn
        self.endVisualColumn = endVisualColumn
        self.startUTF8Offset = startUTF8Offset
        self.endUTF8Offset = endUTF8Offset
    }
}

public struct EditorViewport: Sendable, Equatable {
    public var inlayHints: [Int: [LSPInlayHint]] = [:]
    public var viewportSize: CGSize
    public var scrollOffset: CGPoint
    public let metrics: FontMetrics
    public let showLineNumbers: Bool
    public var highlightCurrentLine: Bool
    public var wordWrap: WordWrapMode
    public var wordWrapColumn: Int
    public let topPadding: CGFloat
    public var bottomPadding: CGFloat {
        didSet {
            let snapped = snapToPixelGrid(max(0, bottomPadding))
            if bottomPadding != snapped {
                bottomPadding = snapped
            }
        }
    }

    public var isSoftWrapEnabled: Bool {
        wordWrap != .off
    }

    private static let gutterHorizontalPaddingCells = 2

    public init(
        viewportSize: CGSize,
        scrollOffset: CGPoint = .zero,
        metrics: FontMetrics,
        showLineNumbers: Bool = true,
        highlightCurrentLine: Bool = true,
        topPadding: CGFloat = 6.0,
        bottomPadding: CGFloat = 0.0,
        wordWrap: WordWrapMode = .off,
        wordWrapColumn: Int = 80
    ) {
        self.viewportSize = viewportSize
        self.scrollOffset = CGPoint(x: max(0, scrollOffset.x), y: max(0, scrollOffset.y))
        self.metrics = metrics
        self.showLineNumbers = showLineNumbers
        self.highlightCurrentLine = highlightCurrentLine
        self.wordWrap = wordWrap
        self.wordWrapColumn = min(max(wordWrapColumn, 1), 500)
        let scale = metrics.backingScaleFactor
        self.topPadding = round(max(0, topPadding) * scale) / scale
        self.bottomPadding = round(max(0, bottomPadding) * scale) / scale
    }

    public func gutterWidth(lineCount: Int) -> CGFloat {
        guard showLineNumbers else {
            return 0
        }
        let digits = max(3, Self.digitCount(max(1, lineCount)))
        let totalCells = digits + Self.gutterHorizontalPaddingCells
        let rawWidth = CGFloat(totalCells) * metrics.cellWidthPoints
        return snapToPixelGrid(rawWidth)
    }

    public var textAreaOriginX: CGFloat {
        textAreaOriginX(lineCount: 1)
    }

    public func textAreaOriginX(lineCount: Int) -> CGFloat {
        snapToPixelGrid(gutterWidth(lineCount: lineCount) + metrics.cellWidthPoints)
    }

    public func wrapColumnLimit(lineCount: Int) -> Int? {
        switch wordWrap {
        case .off:
            return nil
        case .column:
            return max(1, wordWrapColumn)
        case .viewport:
            let originX = textAreaOriginX(lineCount: lineCount)
            let availableWidth = max(0, viewportSize.width - originX - metrics.cellWidthPoints)
            let cellWidth = max(1.0, metrics.cellWidthPoints)
            return max(1, Int(floor(availableWidth / cellWidth)))
        }
    }

    public func wrappedSegments(
        forLineText text: String,
        line: Int,
        wrapLimit: Int,
        tabWidth: Int = 4
    ) -> [WrappedLineSegment] {
        let limit = max(1, wrapLimit)
        if text.isEmpty && inlayHints[line]?.isEmpty != false {
            return [WrappedLineSegment(rowIndexInLine: 0, startVisualColumn: 0, endVisualColumn: 0, startUTF8Offset: 0, endUTF8Offset: 0)]
        }

        let font = metrics.makeCTFont()
        var hints = inlayHints[line, default: []][...]
        var segments: [WrappedLineSegment] = []
        var column = 0
        var virtualColumns = 0
        var utf8Offset = 0
        var utf16Offset = 0
        var segStartCol = 0
        var segStartUTF8 = 0
        var lastBreak: (column: Int, utf8Offset: Int)?

        func consumeHints() {
            while let hint = hints.first, hint.position.character <= utf16Offset {
                hints.removeFirst()
                let hintWidth = visualColumn(in: Self.inlayText(hint))
                if column - segStartCol + hintWidth > limit && column > segStartCol {
                    if let candidate = lastBreak,
                       candidate.column > segStartCol,
                       candidate.column - segStartCol <= limit
                    {
                        segments.append(
                            WrappedLineSegment(
                                rowIndexInLine: segments.count,
                                startVisualColumn: segStartCol,
                                endVisualColumn: candidate.column,
                                startUTF8Offset: segStartUTF8,
                                endUTF8Offset: candidate.utf8Offset
                            )
                        )
                        segStartCol = candidate.column
                        segStartUTF8 = candidate.utf8Offset
                        lastBreak = nil
                    } else {
                        segments.append(
                            WrappedLineSegment(
                                rowIndexInLine: segments.count,
                                startVisualColumn: segStartCol,
                                endVisualColumn: column,
                                startUTF8Offset: segStartUTF8,
                                endUTF8Offset: utf8Offset
                            )
                        )
                        segStartCol = column
                        segStartUTF8 = utf8Offset
                        lastBreak = nil
                    }
                }
                virtualColumns += hintWidth
                column += hintWidth
            }
        }

        for character in text {
            consumeHints()
            let charText = String(character)
            let width = cellAdvance(
                for: charText,
                column: column - virtualColumns,
                tabWidth: tabWidth,
                font: font
            )

            if column - segStartCol + width > limit && column > segStartCol {
                if let candidate = lastBreak,
                   candidate.column > segStartCol,
                   candidate.column - segStartCol <= limit
                {
                    segments.append(
                        WrappedLineSegment(
                            rowIndexInLine: segments.count,
                            startVisualColumn: segStartCol,
                            endVisualColumn: candidate.column,
                            startUTF8Offset: segStartUTF8,
                            endUTF8Offset: candidate.utf8Offset
                        )
                    )
                    segStartCol = candidate.column
                    segStartUTF8 = candidate.utf8Offset
                    lastBreak = nil

                    if column - segStartCol + width > limit && column > segStartCol {
                        segments.append(
                            WrappedLineSegment(
                                rowIndexInLine: segments.count,
                                startVisualColumn: segStartCol,
                                endVisualColumn: column,
                                startUTF8Offset: segStartUTF8,
                                endUTF8Offset: utf8Offset
                            )
                        )
                        segStartCol = column
                        segStartUTF8 = utf8Offset
                    }
                } else {
                    segments.append(
                        WrappedLineSegment(
                            rowIndexInLine: segments.count,
                            startVisualColumn: segStartCol,
                            endVisualColumn: column,
                            startUTF8Offset: segStartUTF8,
                            endUTF8Offset: utf8Offset
                        )
                    )
                    segStartCol = column
                    segStartUTF8 = utf8Offset
                    lastBreak = nil
                }
            }

            column += width
            utf8Offset += charText.utf8.count
            utf16Offset += charText.utf16.count

            if character == " " || character == "\t" {
                lastBreak = (column, utf8Offset)
            }
        }
        consumeHints()

        segments.append(
            WrappedLineSegment(
                rowIndexInLine: segments.count,
                startVisualColumn: segStartCol,
                endVisualColumn: column,
                startUTF8Offset: segStartUTF8,
                endUTF8Offset: utf8Offset
            )
        )
        return segments
    }

    public func wrappedSegments(forLine line: Int, in rope: Rope, tabWidth: Int = 4) -> [WrappedLineSegment] {
        let clampedLine = max(0, min(max(1, rope.lineCount) - 1, line))
        let text = rope.line(at: clampedLine)
        guard let limit = wrapColumnLimit(lineCount: rope.lineCount) else {
            let totalCols = visualColumn(at: TextPoint(line: clampedLine, utf8Column: text.utf8.count), in: rope, tabWidth: tabWidth)
            return [WrappedLineSegment(
                rowIndexInLine: 0,
                startVisualColumn: 0,
                endVisualColumn: totalCols,
                startUTF8Offset: 0,
                endUTF8Offset: text.utf8.count
            )]
        }
        return wrappedSegments(forLineText: text, line: clampedLine, wrapLimit: limit, tabWidth: tabWidth)
    }

    private func visualRowCount(forLine line: Int, in rope: Rope, wrapLimit: Int, tabWidth: Int) -> Int {
        let range = rope.lineByteRange(at: line)
        if range.isEmpty && inlayHints[line]?.isEmpty != false {
            return 1
        }
        let text = rope.line(at: line)
        if range.count <= wrapLimit && inlayHints[line]?.isEmpty != false && !text.utf8.contains(9) {
            return 1
        }
        return wrappedSegments(forLineText: text, line: line, wrapLimit: wrapLimit, tabWidth: tabWidth).count
    }

    public func totalVisualRows(in rope: Rope, tabWidth: Int = 4) -> Int {
        let lineCount = rope.lineCount
        guard let wrapLimit = wrapColumnLimit(lineCount: lineCount) else {
            return lineCount
        }
        var total = 0
        for line in 0..<lineCount {
            total += visualRowCount(forLine: line, in: rope, wrapLimit: wrapLimit, tabWidth: tabWidth)
        }
        return total
    }

    public func visualRowStart(forLine targetLine: Int, in rope: Rope, tabWidth: Int = 4) -> Int {
        let lineCount = rope.lineCount
        let clamped = max(0, min(lineCount, targetLine))
        guard let wrapLimit = wrapColumnLimit(lineCount: lineCount) else {
            return clamped
        }
        var row = 0
        for line in 0..<clamped {
            row += visualRowCount(forLine: line, in: rope, wrapLimit: wrapLimit, tabWidth: tabWidth)
        }
        return row
    }

    public func visibleWrappedLines(
        in rope: Rope,
        tabWidth: Int = 4
    ) -> (lines: Range<Int>, visualRowStarts: [Int: Int]) {
        let lineCount = rope.lineCount
        guard lineCount > 0, viewportSize.height > 0 else {
            return (0..<0, [:])
        }
        guard let wrapLimit = wrapColumnLimit(lineCount: lineCount) else {
            let range = visibleLineRange(lineCount: lineCount)
            var starts: [Int: Int] = [:]
            starts.reserveCapacity(range.count)
            for line in range {
                starts[line] = line
            }
            return (range, starts)
        }

        let lineHeight = metrics.lineHeightPoints
        let topY = max(0, scrollOffset.y - topPadding)
        let bottomY = max(topY, scrollOffset.y + viewportSize.height - topPadding)
        let firstVisibleRow = max(0, Int(floor(topY / lineHeight)) - 1)
        let lastVisibleRowExclusive = Int(ceil(bottomY / lineHeight)) + 1

        var currentRow = 0
        var firstLine: Int?
        var lastLineExclusive = 0
        var starts: [Int: Int] = [:]

        for line in 0..<lineCount {
            let rows = visualRowCount(forLine: line, in: rope, wrapLimit: wrapLimit, tabWidth: tabWidth)
            let lineEndRow = currentRow + rows
            if lineEndRow > firstVisibleRow && currentRow < lastVisibleRowExclusive {
                if firstLine == nil {
                    firstLine = line
                }
                starts[line] = currentRow
                lastLineExclusive = line + 1
            } else if currentRow >= lastVisibleRowExclusive {
                break
            }
            currentRow = lineEndRow
        }

        guard let firstLine else {
            return (0..<0, [:])
        }
        return (firstLine..<lastLineExclusive, starts)
    }

    public func visibleLineRange(lineCount: Int) -> Range<Int> {
        guard lineCount > 0, viewportSize.height > 0 else {
            return 0..<0
        }
        let lineHeight = metrics.lineHeightPoints
        let topY = max(0, scrollOffset.y - topPadding)
        let bottomY = max(topY, scrollOffset.y + viewportSize.height - topPadding)
        let firstVisible = Int(floor(topY / lineHeight))
        let lastVisibleExclusive = Int(ceil(bottomY / lineHeight))
        let start = max(0, min(lineCount, firstVisible - 1))
        let end = max(start, min(lineCount, lastVisibleExclusive + 1))
        return start..<end
    }

    public func maxScrollY(lineCount: Int) -> CGFloat {
        let contentHeight = topPadding + CGFloat(max(0, lineCount)) * metrics.lineHeightPoints + bottomPadding
        return max(0, contentHeight - viewportSize.height)
    }

    public func maxScrollY(in rope: Rope, tabWidth: Int = 4) -> CGFloat {
        let rows = totalVisualRows(in: rope, tabWidth: tabWidth)
        return maxScrollY(lineCount: rows)
    }

    public func maxScrollX(maxLineColumns: Int, lineCount: Int = 1) -> CGFloat {
        switch wordWrap {
        case .viewport:
            return 0
        case .column:
            let cappedColumns = min(max(0, maxLineColumns), max(1, wordWrapColumn))
            let contentWidth = textAreaOriginX(lineCount: lineCount)
                + CGFloat(cappedColumns + 4) * metrics.cellWidthPoints
            return max(0, contentWidth - viewportSize.width)
        case .off:
            let extraColumns = inlayHints.values.lazy.map { hints in
                hints.reduce(0) { $0 + visualColumn(in: Self.inlayText($1)) }
            }.max() ?? 0
            let contentWidth = textAreaOriginX(lineCount: lineCount)
                + CGFloat(max(0, maxLineColumns) + extraColumns + 4) * metrics.cellWidthPoints
            return max(0, contentWidth - viewportSize.width)
        }
    }

    public func clampedScrollOffset(
        _ offset: CGPoint,
        lineCount: Int,
        maxLineColumns: Int = 0
    ) -> CGPoint {
        CGPoint(
            x: min(max(0, offset.x), maxScrollX(maxLineColumns: maxLineColumns, lineCount: lineCount)),
            y: min(max(0, offset.y), maxScrollY(lineCount: lineCount))
        )
    }

    public func clampedScrollOffset(
        _ offset: CGPoint,
        in rope: Rope,
        tabWidth: Int = 4,
        maxLineColumns: Int = 0
    ) -> CGPoint {
        let lineCount = rope.lineCount
        return CGPoint(
            x: min(max(0, offset.x), maxScrollX(maxLineColumns: maxLineColumns, lineCount: lineCount)),
            y: min(max(0, offset.y), maxScrollY(in: rope, tabWidth: tabWidth))
        )
    }

    public mutating func ensureVisible(
        point: TextPoint,
        in rope: Rope,
        tabWidth: Int = 4,
        maxLineColumns: Int = 0
    ) {
        let lineCount = rope.lineCount
        guard lineCount > 0 else {
            scrollOffset = .zero
            return
        }

        let clampedLine = max(0, min(lineCount - 1, point.line))
        let targetVisualRow: Int
        let targetVisualColumn: Int
        if let wrapLimit = wrapColumnLimit(lineCount: lineCount) {
            let baseRow = visualRowStart(forLine: clampedLine, in: rope, tabWidth: tabWidth)
            let lineText = rope.line(at: clampedLine)
            let segments = wrappedSegments(forLineText: lineText, line: clampedLine, wrapLimit: wrapLimit, tabWidth: tabWidth)
            let seg = Self.segment(forUTF8Offset: point.utf8Column, in: segments)
            let fullCol = visualColumn(at: TextPoint(line: clampedLine, utf8Column: point.utf8Column), in: rope, tabWidth: tabWidth)
            targetVisualRow = baseRow + seg.rowIndexInLine
            targetVisualColumn = max(0, fullCol - seg.startVisualColumn)
        } else {
            targetVisualRow = clampedLine
            targetVisualColumn = visualColumn(
                at: TextPoint(line: clampedLine, utf8Column: point.utf8Column),
                in: rope,
                tabWidth: tabWidth
            )
        }

        let lineTop = topPadding + CGFloat(targetVisualRow) * metrics.lineHeightPoints
        let lineBottom = lineTop + metrics.lineHeightPoints
        let effectiveBottomInset = min(bottomPadding, max(0, viewportSize.height - metrics.lineHeightPoints))
        let visibleBottom = viewportSize.height - effectiveBottomInset

        var nextOffset = scrollOffset
        if targetVisualRow == 0 && nextOffset.y > 0 && lineTop - topPadding < nextOffset.y {
            nextOffset.y = 0
        } else if lineTop < nextOffset.y {
            nextOffset.y = lineTop
        } else if lineBottom > nextOffset.y + visibleBottom {
            nextOffset.y = lineBottom - visibleBottom
        }

        let originX = textAreaOriginX(lineCount: lineCount)
        let textViewportWidth = max(0, viewportSize.width - originX)
        if textViewportWidth > 0 {
            let caretX = CGFloat(targetVisualColumn) * metrics.cellWidthPoints
            let caretRight = caretX + metrics.cellWidthPoints
            if caretX < nextOffset.x {
                nextOffset.x = caretX
            } else if caretRight > nextOffset.x + textViewportWidth {
                nextOffset.x = caretRight - textViewportWidth
            }
        }

        let effectiveMaxColumns = max(maxLineColumns, targetVisualColumn)
        scrollOffset = clampedScrollOffset(
            nextOffset,
            in: rope,
            tabWidth: tabWidth,
            maxLineColumns: effectiveMaxColumns
        )
    }

    public func screenRect(
        forLine line: Int,
        columnRange: Range<Int>,
        lineCount: Int
    ) -> ViewportRect {
        let originX = textAreaOriginX(lineCount: lineCount)
        let x = originX + CGFloat(columnRange.lowerBound) * metrics.cellWidthPoints - scrollOffset.x
        let y = topPadding + CGFloat(line) * metrics.lineHeightPoints - scrollOffset.y
        let width = CGFloat(columnRange.count) * metrics.cellWidthPoints
        let height = metrics.lineHeightPoints
        return ViewportRect(x: x, y: y, width: width, height: height)
    }

    public func screenRect(
        for point: TextPoint,
        in rope: Rope,
        tabWidth: Int = 4
    ) -> ViewportRect {
        let lineCount = rope.lineCount
        let clampedLine = max(0, min(max(1, lineCount) - 1, point.line))
        let fullCol = visualColumn(at: TextPoint(line: clampedLine, utf8Column: point.utf8Column), in: rope, tabWidth: tabWidth)
        guard let wrapLimit = wrapColumnLimit(lineCount: lineCount) else {
            return screenRect(forLine: clampedLine, columnRange: fullCol..<(fullCol + 1), lineCount: lineCount)
        }
        let baseRow = visualRowStart(forLine: clampedLine, in: rope, tabWidth: tabWidth)
        let lineText = rope.line(at: clampedLine)
        let segments = wrappedSegments(forLineText: lineText, line: clampedLine, wrapLimit: wrapLimit, tabWidth: tabWidth)
        let seg = Self.segment(forUTF8Offset: point.utf8Column, in: segments)
        let wrappedCol = max(0, fullCol - seg.startVisualColumn)
        return screenRect(
            forLine: baseRow + seg.rowIndexInLine,
            columnRange: wrappedCol..<(wrappedCol + 1),
            lineCount: lineCount
        )
    }

    public func textPoint(at viewPoint: CGPoint, in rope: Rope, tabWidth: Int = 4) -> TextPoint {
        let lineCount = rope.lineCount
        let rawVisualRow = Int(floor((viewPoint.y + scrollOffset.y - topPadding) / metrics.lineHeightPoints))
        let originX = textAreaOriginX(lineCount: lineCount)
        let textX = viewPoint.x + scrollOffset.x - originX
        let targetColumnInRow = max(0, textX / metrics.cellWidthPoints)

        if let wrapLimit = wrapColumnLimit(lineCount: lineCount) {
            let clampedRow = max(0, rawVisualRow)
            var currentRow = 0
            var resolvedLine = max(0, lineCount - 1)
            var resolvedSegment = WrappedLineSegment(
                rowIndexInLine: 0,
                startVisualColumn: 0,
                endVisualColumn: 0,
                startUTF8Offset: 0,
                endUTF8Offset: rope.line(at: resolvedLine).utf8.count
            )

            for line in 0..<lineCount {
                let text = rope.line(at: line)
                let segments = wrappedSegments(forLineText: text, line: line, wrapLimit: wrapLimit, tabWidth: tabWidth)
                if clampedRow < currentRow + segments.count {
                    resolvedLine = line
                    resolvedSegment = segments[clampedRow - currentRow]
                    break
                }
                if line == lineCount - 1 {
                    resolvedLine = line
                    resolvedSegment = segments.last ?? resolvedSegment
                }
                currentRow += segments.count
            }

            let targetLogicalColumn = CGFloat(resolvedSegment.startVisualColumn) + targetColumnInRow
            let utf8 = utf8Offset(
                forTargetColumn: targetLogicalColumn,
                inSegment: resolvedSegment,
                line: resolvedLine,
                lineText: rope.line(at: resolvedLine),
                tabWidth: tabWidth
            )
            return TextPoint(line: resolvedLine, utf8Column: utf8)
        }

        let line = max(0, min(lineCount - 1, rawVisualRow))
        let lineText = rope.line(at: line)
        var currentColumn = 0
        var utf8Offset = 0
        var utf16Offset = 0
        var virtualColumns = 0
        var hints = inlayHints[line, default: []][...]
        let font = metrics.makeCTFont()
        for character in lineText {
            let text = String(character)
            while let hint = hints.first, hint.position.character <= utf16Offset {
                virtualColumns += visualColumn(in: Self.inlayText(hint))
                hints.removeFirst()
            }
            let width = cellAdvance(for: text, column: currentColumn, tabWidth: tabWidth, font: font)
            if width > 0 && targetColumnInRow <= CGFloat(currentColumn + virtualColumns) + CGFloat(width) / 2 {
                break
            }
            utf8Offset += text.utf8.count
            utf16Offset += text.utf16.count
            currentColumn += width
        }
        return TextPoint(line: line, utf8Column: utf8Offset)
    }

    public func moveVertically(
        from point: TextPoint,
        direction: Int,
        preferredVisualColumn: Int? = nil,
        in rope: Rope,
        tabWidth: Int = 4
    ) -> (point: TextPoint, visualColumn: Int) {
        let lineCount = max(1, rope.lineCount)
        let clampedLine = max(0, min(lineCount - 1, point.line))
        let segments = wrappedSegments(forLine: clampedLine, in: rope, tabWidth: tabWidth)
        let currentSegment = Self.segment(forUTF8Offset: point.utf8Column, in: segments)
        let currentFullCol = visualColumn(
            at: TextPoint(line: clampedLine, utf8Column: point.utf8Column),
            in: rope,
            tabWidth: tabWidth
        )
        let desiredCol = preferredVisualColumn ?? max(0, currentFullCol - currentSegment.startVisualColumn)

        let targetLine: Int
        let targetSegment: WrappedLineSegment
        if direction < 0 {
            if currentSegment.rowIndexInLine > 0 {
                targetLine = clampedLine
                targetSegment = segments[currentSegment.rowIndexInLine - 1]
            } else if clampedLine > 0 {
                targetLine = clampedLine - 1
                let prevSegments = wrappedSegments(forLine: targetLine, in: rope, tabWidth: tabWidth)
                targetSegment = prevSegments.last ?? currentSegment
            } else {
                return (TextPoint(line: 0, utf8Column: 0), desiredCol)
            }
        } else {
            if currentSegment.rowIndexInLine + 1 < segments.count {
                targetLine = clampedLine
                targetSegment = segments[currentSegment.rowIndexInLine + 1]
            } else if clampedLine + 1 < lineCount {
                targetLine = clampedLine + 1
                let nextSegments = wrappedSegments(forLine: targetLine, in: rope, tabWidth: tabWidth)
                targetSegment = nextSegments.first ?? currentSegment
            } else {
                return (TextPoint(line: lineCount - 1, utf8Column: rope.line(at: lineCount - 1).utf8.count), desiredCol)
            }
        }

        let targetLineText = rope.line(at: targetLine)
        let targetLogicalCol = CGFloat(targetSegment.startVisualColumn + desiredCol)
        let targetUTF8 = utf8Offset(
            forTargetColumn: targetLogicalCol,
            inSegment: targetSegment,
            line: targetLine,
            lineText: targetLineText,
            tabWidth: tabWidth
        )
        return (TextPoint(line: targetLine, utf8Column: targetUTF8), desiredCol)
    }

    public static func segment(forUTF8Offset utf8Offset: Int, in segments: [WrappedLineSegment]) -> WrappedLineSegment {
        guard let first = segments.first else {
            return WrappedLineSegment(rowIndexInLine: 0, startVisualColumn: 0, endVisualColumn: 0, startUTF8Offset: 0, endUTF8Offset: 0)
        }
        for (index, segment) in segments.enumerated() {
            let isLast = index == segments.count - 1
            if utf8Offset < segment.endUTF8Offset || isLast {
                return segment
            }
        }
        return first
    }

    private func utf8Offset(
        forTargetColumn targetLogicalColumn: CGFloat,
        inSegment segment: WrappedLineSegment,
        line: Int,
        lineText: String,
        tabWidth: Int
    ) -> Int {
        var currentColumn = 0
        var utf8Offset = 0
        var utf16Offset = 0
        var virtualColumns = 0
        var hints = inlayHints[line, default: []][...]
        let font = metrics.makeCTFont()
        let isLastSegment = segment.endUTF8Offset >= lineText.utf8.count
        var lastValidUTF8 = segment.startUTF8Offset

        for character in lineText {
            let text = String(character)
            while let hint = hints.first, hint.position.character <= utf16Offset {
                virtualColumns += visualColumn(in: Self.inlayText(hint))
                hints.removeFirst()
            }
            let width = cellAdvance(for: text, column: currentColumn, tabWidth: tabWidth, font: font)
            let charStartCol = currentColumn + virtualColumns
            let charUTF8End = utf8Offset + text.utf8.count

            if utf8Offset >= segment.startUTF8Offset {
                if utf8Offset >= segment.endUTF8Offset {
                    return isLastSegment ? segment.endUTF8Offset : lastValidUTF8
                }
                if width > 0 && targetLogicalColumn <= CGFloat(charStartCol) + CGFloat(width) / 2 {
                    return utf8Offset
                }
                if charUTF8End < segment.endUTF8Offset || isLastSegment {
                    lastValidUTF8 = charUTF8End
                } else {
                    lastValidUTF8 = utf8Offset
                }
            }

            utf8Offset = charUTF8End
            utf16Offset += text.utf16.count
            currentColumn += width
        }

        return isLastSegment ? segment.endUTF8Offset : lastValidUTF8
    }

    static func inlayText(_ hint: LSPInlayHint) -> String {
        let label = hint.label.prefix(128)
        guard label.contains(where: { !$0.isWhitespace }) else { return "" }
        let singleLine = String(label.map { $0.isWhitespace ? " " : $0 })
        return (hint.paddingLeft ? " " : "") + singleLine + (hint.paddingRight ? " " : "")
    }

    public func visualColumn(at point: TextPoint, in rope: Rope, tabWidth: Int = 4) -> Int {
        let text = rope.line(at: point.line)
        let column = visualColumn(in: text, utf8Offset: point.utf8Column, tabWidth: tabWidth)
        guard let hints = inlayHints[point.line], !hints.isEmpty else { return column }
        let start = rope.lineByteRange(at: point.line).lowerBound
        let offset = rope.utf16Location(forByteOffset: start + min(point.utf8Column, text.utf8.count)).column
        return hints.reduce(column) { result, hint in
            result + (hint.position.character <= offset ? visualColumn(in: Self.inlayText(hint)) : 0)
        }
    }

    public func visualColumn(in line: String, utf8Offset: Int = .max, tabWidth: Int = 4) -> Int {
        if line.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) {
            return max(0, min(line.utf8.count, utf8Offset))
        }
        var column = 0
        var offset = 0
        let font = metrics.makeCTFont()
        for character in line {
            let text = String(character)
            offset += text.utf8.count
            guard offset <= utf8Offset else { break }
            column += cellAdvance(for: text, column: column, tabWidth: tabWidth, font: font)
        }
        return column
    }

    private func cellAdvance(for text: String, column: Int, tabWidth: Int, font: CTFont) -> Int {
        if text == "\t" {
            let width = max(1, tabWidth)
            return width - column % width
        }
        if text.utf8.count == 1, let byte = text.utf8.first, (0x20...0x7E).contains(byte) {
            return 1
        }
        let attributed = NSAttributedString(
            string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let line = CTLineCreateWithAttributedString(attributed)
        return metrics.advanceCells(
            points: CTLineGetTypographicBounds(line, nil, nil, nil),
            colorGlyph: FontMetrics.colorGlyphs(in: line)
        )
    }

    private func snapToPixelGrid(_ value: CGFloat) -> CGFloat {
        let scale = metrics.backingScaleFactor
        return round(value * scale) / scale
    }

    private static func digitCount(_ value: Int) -> Int {
        var remaining = max(1, value)
        var digits = 0
        while remaining > 0 {
            remaining /= 10
            digits += 1
        }
        return digits
    }
}
