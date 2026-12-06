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

public struct EditorViewport: Sendable, Equatable {
    public var inlayHints: [Int: [LSPInlayHint]] = [:]
    public var viewportSize: CGSize
    public var scrollOffset: CGPoint
    public let metrics: FontMetrics
    public let showLineNumbers: Bool
    public var highlightCurrentLine: Bool
    public let topPadding: CGFloat
    public var bottomPadding: CGFloat {
        didSet {
            let snapped = snapToPixelGrid(max(0, bottomPadding))
            if bottomPadding != snapped {
                bottomPadding = snapped
            }
        }
    }

    private static let gutterHorizontalPaddingCells = 2

    public init(
        viewportSize: CGSize,
        scrollOffset: CGPoint = .zero,
        metrics: FontMetrics,
        showLineNumbers: Bool = true,
        highlightCurrentLine: Bool = true,
        topPadding: CGFloat = 6.0,
        bottomPadding: CGFloat = 0.0
    ) {
        self.viewportSize = viewportSize
        self.scrollOffset = CGPoint(x: max(0, scrollOffset.x), y: max(0, scrollOffset.y))
        self.metrics = metrics
        self.showLineNumbers = showLineNumbers
        self.highlightCurrentLine = highlightCurrentLine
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

    public func maxScrollX(maxLineColumns: Int, lineCount: Int = 1) -> CGFloat {
        let extraColumns = inlayHints.values.lazy.map { hints in
            hints.reduce(0) { $0 + visualColumn(in: Self.inlayText($1)) }
        }.max() ?? 0
        let contentWidth = textAreaOriginX(lineCount: lineCount)
            + CGFloat(max(0, maxLineColumns) + extraColumns + 4) * metrics.cellWidthPoints
        return max(0, contentWidth - viewportSize.width)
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
        let lineTop = topPadding + CGFloat(clampedLine) * metrics.lineHeightPoints
        let lineBottom = lineTop + metrics.lineHeightPoints
        let effectiveBottomInset = min(bottomPadding, max(0, viewportSize.height - metrics.lineHeightPoints))
        let visibleBottom = viewportSize.height - effectiveBottomInset

        var nextOffset = scrollOffset
        if clampedLine == 0 && nextOffset.y > 0 && lineTop - topPadding < nextOffset.y {
            nextOffset.y = 0
        } else if lineTop < nextOffset.y {
            nextOffset.y = lineTop
        } else if lineBottom > nextOffset.y + visibleBottom {
            nextOffset.y = lineBottom - visibleBottom
        }

        let caretColumn = visualColumn(at: TextPoint(line: clampedLine, utf8Column: point.utf8Column), in: rope, tabWidth: tabWidth)
        let originX = textAreaOriginX(lineCount: lineCount)
        let textViewportWidth = max(0, viewportSize.width - originX)
        if textViewportWidth > 0 {
            let caretX = CGFloat(caretColumn) * metrics.cellWidthPoints
            let caretRight = caretX + metrics.cellWidthPoints
            if caretX < nextOffset.x {
                nextOffset.x = caretX
            } else if caretRight > nextOffset.x + textViewportWidth {
                nextOffset.x = caretRight - textViewportWidth
            }
        }

        let effectiveMaxColumns = max(maxLineColumns, caretColumn)
        scrollOffset = clampedScrollOffset(
            nextOffset,
            lineCount: lineCount,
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

    public func textPoint(at viewPoint: CGPoint, in rope: Rope, tabWidth: Int = 4) -> TextPoint {
        let lineCount = rope.lineCount
        let rawLine = Int(floor((viewPoint.y + scrollOffset.y - topPadding) / metrics.lineHeightPoints))
        let line = max(0, min(lineCount - 1, rawLine))

        let originX = textAreaOriginX(lineCount: lineCount)
        let textX = viewPoint.x + scrollOffset.x - originX
        let targetColumn = max(0, textX / metrics.cellWidthPoints)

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
            if width > 0 && targetColumn <= CGFloat(currentColumn + virtualColumns) + CGFloat(width) / 2 {
                break
            }
            utf8Offset += text.utf8.count
            utf16Offset += text.utf16.count
            currentColumn += width
        }
        return TextPoint(line: line, utf8Column: utf8Offset)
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
