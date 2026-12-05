import AxiomTerminal
import CoreGraphics
import Foundation
import simd

public typealias FrameInstanceData = FrameInstances

public struct TerminalSelectionRange: Sendable, Equatable {
    public let startRow: Int
    public let startCol: Int
    public let endRow: Int
    public let endCol: Int

    public init(startRow: Int, startCol: Int, endRow: Int, endCol: Int) {
        if (startRow, startCol) <= (endRow, endCol) {
            (self.startRow, self.startCol) = (startRow, startCol)
            (self.endRow, self.endCol) = (endRow, endCol)
        } else {
            (self.startRow, self.startCol) = (endRow, endCol)
            (self.endRow, self.endCol) = (startRow, startCol)
        }
    }

    public func columns(in row: Int, columnCount: Int) -> Range<Int> {
        guard (startRow...endRow).contains(row), columnCount > 0 else { return 0..<0 }
        let start = row == startRow ? min(max(startCol, 0), columnCount) : 0
        let end = row == endRow ? min(max(endCol, -1), columnCount - 1) + 1 : columnCount
        return start..<max(start, end)
    }
}

public struct TerminalFrameBuilder: Sendable {
    private static let cursorWidthPoints: CGFloat = 2.0
    private static let underlineHeightPoints: CGFloat = 1.0
    private static let dimAlphaMultiplier: Float = 0.65

    @MainActor
    public static func build(
        snapshot: TerminalSnapshot,
        scrollbackOffset: Int = 0,
        glyphAtlas: inout GlyphAtlas,
        metrics: FontMetrics,
        theme: EditorTheme,
        viewportSize: CGSize,
        padding: CGFloat = 8.0,
        showCursor: Bool = true,
        selection: TerminalSelectionRange? = nil
    ) -> FrameInstanceData {
        glyphAtlas.beginFrame()
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints
        let scale = metrics.backingScaleFactor

        let contentWidth = max(0, viewportSize.width - padding * 2.0)
        let contentHeight = max(0, viewportSize.height - padding * 2.0)
        guard cellWidth > 0, lineHeight > 0, contentWidth > 0, contentHeight > 0 else {
            return FrameInstanceData(rects: [], glyphs: [])
        }

        let maxVisibleCols = Int(floor(contentWidth / cellWidth))
        let maxVisibleRows = Int(floor(contentHeight / lineHeight))
        let visibleRows = min(snapshot.rows, snapshot.cells.count, maxVisibleRows)
        guard visibleRows > 0, maxVisibleCols > 0 else {
            return FrameInstanceData(rects: [], glyphs: [])
        }

        let verticalPadding = max(0, (lineHeight - (metrics.ascentPoints + metrics.descentPoints)) * 0.5)
        let defaultBackground = theme.terminalBackground

        var backgroundRects: [RectInstance] = []
        var overlayRects: [RectInstance] = []
        var glyphs: [GlyphInstance] = []

        for row in 0..<visibleRows {
            let rowCells = snapshot.cells[row]
            let visibleCols = min(snapshot.columns, rowCells.count, maxVisibleCols)
            guard visibleCols > 0 else { continue }

            let cellY = padding + CGFloat(row) * lineHeight
            let baselineY = cellY + verticalPadding + metrics.ascentPoints

            let selectedColumns = selection?.columns(in: row, columnCount: visibleCols)
            let selectionStart = selectedColumns?.lowerBound ?? 0
            let selectionEnd = selectedColumns?.upperBound ?? 0
            var runStartCol: Int?
            var runColor: RGBAColor?

            func flushBackgroundRun(endCol: Int) {
                guard let startCol = runStartCol, let color = runColor, endCol > startCol else {
                    runStartCol = nil
                    runColor = nil
                    return
                }
                let runX = padding + CGFloat(startCol) * cellWidth
                let runWidth = CGFloat(endCol - startCol) * cellWidth
                backgroundRects.append(
                    RectInstance(
                        origin: SIMD2<Float>(Float(runX), Float(cellY)),
                        size: SIMD2<Float>(Float(runWidth), Float(lineHeight)),
                        color: color.simd
                    )
                )
                runStartCol = nil
                runColor = nil
            }

            for col in 0..<visibleCols {
                let cell = rowCells[col]

                var fg = theme.resolveTerminalColor(cell.foreground, isForeground: true)
                var bg = theme.resolveTerminalColor(cell.background, isForeground: false)
                if cell.attributes.contains(.inverse) {
                    swap(&fg, &bg)
                }
                if cell.attributes.contains(.dim) {
                    fg = RGBAColor(r: fg.r, g: fg.g, b: fg.b, a: fg.a * Self.dimAlphaMultiplier)
                }

                let selected = col >= selectionStart && col < selectionEnd
                let selectedWideContinuation = cell.width == 0 && col == selectionEnd
                    && selectionEnd > selectionStart
                if selected || selectedWideContinuation {
                    bg = theme.selection
                }

                if bg != defaultBackground {
                    if runColor != bg {
                        flushBackgroundRun(endCol: col)
                        runStartCol = col
                        runColor = bg
                    }
                } else if runStartCol != nil {
                    flushBackgroundRun(endCol: col)
                }

                if cell.width == 0 {
                    continue
                }

                let cellX = padding + CGFloat(col) * cellWidth

                if cell.attributes.contains(.underline) {
                    let spanCols = min(max(1, Int(cell.width)), visibleCols - col)
                    let underlineY = cellY + max(0, lineHeight - 2.0)
                    overlayRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(cellX), Float(underlineY)),
                            size: SIMD2<Float>(Float(CGFloat(spanCols) * cellWidth), Float(Self.underlineHeightPoints)),
                            color: fg.simd
                        )
                    )
                }

                if cell.scalar == " " {
                    continue
                }

                let key = GlyphKey(
                    text: String(cell.scalar),
                    isBold: cell.attributes.contains(.bold),
                    isItalic: cell.attributes.contains(.italic)
                )
                let (entry, page) = glyphAtlas.rasterizedGlyph(for: key)
                let dimension = Float(glyphAtlas.textures[page].width)
                guard entry.pixelWidth > 0 && entry.pixelHeight > 0 else {
                    continue
                }

                let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                let glyphY = snapToPixelGrid(baselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                let glyphW = CGFloat(entry.pixelWidth) / scale
                let glyphH = CGFloat(entry.pixelHeight) / scale
                let isColor: UInt32 = entry.isColorGlyph ? 1 : 0

                glyphs.append(
                    GlyphInstance(
                        origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                        size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                        uvMin: entry.uvMin * dimension,
                        uvMax: entry.uvMax * dimension,
                        color: fg.simd,
                        isColorGlyph: isColor,
                        atlasPage: UInt32(page)
                    )
                )
            }

            flushBackgroundRun(endCol: visibleCols)
        }

        if showCursor && scrollbackOffset == 0 && snapshot.cursor.isVisible {
            let cursorRow = snapshot.cursor.row
            let cursorCol = snapshot.cursor.column
            if cursorRow >= 0 && cursorRow < visibleRows {
                let rowVisibleCols = min(snapshot.columns, snapshot.cells[cursorRow].count, maxVisibleCols)
                if cursorCol >= 0 && cursorCol < rowVisibleCols {
                    let rawX = padding + CGFloat(cursorCol) * cellWidth
                    let cursorX = snapToPixelGrid(rawX, scale: scale)
                    let cursorY = padding + CGFloat(cursorRow) * lineHeight
                    overlayRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(cursorX), Float(cursorY)),
                            size: SIMD2<Float>(Float(Self.cursorWidthPoints), Float(lineHeight)),
                            color: theme.cursor.simd
                        )
                    )
                }
            }
        }

        var rects: [RectInstance] = []
        rects.reserveCapacity(backgroundRects.count + overlayRects.count)
        rects.append(contentsOf: backgroundRects)
        rects.append(contentsOf: overlayRects)

        return FrameInstanceData(
            rects: rects,
            glyphs: glyphs.map { $0.normalized(in: glyphAtlas.textures) },
            backgroundRectCount: backgroundRects.count,
            gutterRectCount: 0,
            textGlyphCount: glyphs.count,
            atlasTextures: glyphAtlas.textures
        )
    }

    private static func snapToPixelGrid(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        round(value * scale) / scale
    }
}
