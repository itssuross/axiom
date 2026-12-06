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
        selection: TerminalSelectionRange? = nil,
        searchMatches: [TerminalSearchMatch] = [],
        activeSearchMatch: TerminalSearchMatch? = nil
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
        var syncedAtlasWidth = glyphAtlas.texture.width
        var syncedAtlasHeight = glyphAtlas.texture.height
        var syncedEvictionCount = glyphAtlas.evictionCount

        for row in 0..<visibleRows {
            let rowCells = snapshot.cells[row]
            let visibleCols = min(snapshot.columns, rowCells.count, maxVisibleCols)
            guard visibleCols > 0 else { continue }

            let cellY = padding + CGFloat(row) * lineHeight
            let baselineY = cellY + verticalPadding + metrics.ascentPoints

            let selectedColumns = selection?.columns(in: row, columnCount: visibleCols)
            let selectionStart = selectedColumns?.lowerBound ?? 0
            let selectionEnd = selectedColumns?.upperBound ?? 0
            let historyRow = snapshot.liveRow + row - scrollbackOffset
            let rowMatches = searchMatches.filter { $0.historyRow == historyRow }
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
                } else if !rowMatches.isEmpty {
                    if let activeSearchMatch,
                       activeSearchMatch.historyRow == historyRow,
                       col >= activeSearchMatch.startColumn && col < activeSearchMatch.endColumn
                    {
                        bg = theme.activeSearchMatchHighlight
                    } else if rowMatches.contains(where: { col >= $0.startColumn && col < $0.endColumn }) {
                        bg = theme.searchMatchHighlight
                    }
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
                let growthBefore = glyphAtlas.growthGeneration
                let (entry, page) = glyphAtlas.rasterizedGlyph(for: key)
                if glyphAtlas.growthGeneration != growthBefore {
                    let uvScale = glyphAtlas.uvScale(fromWidth: syncedAtlasWidth, height: syncedAtlasHeight)
                    syncedAtlasWidth = glyphAtlas.texture.width
                    syncedAtlasHeight = glyphAtlas.texture.height
                    glyphs.rescaleAllUVs(by: uvScale)
                }
                if glyphAtlas.evictionCount != syncedEvictionCount {
                    let evicted = glyphAtlas.evictedSlices(since: syncedEvictionCount)
                    syncedEvictionCount = glyphAtlas.evictionCount
                    for slice in evicted {
                        let pageToDrop = UInt32(slice)
                        glyphs.removeAll { $0.atlasPage == pageToDrop }
                    }
                }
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
                        uvMin: entry.uvMin,
                        uvMax: entry.uvMax,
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
            glyphs: glyphs,
            backgroundRectCount: backgroundRects.count,
            gutterRectCount: 0,
            textGlyphCount: glyphs.count,
            atlasTexture: glyphAtlas.texture
        )
    }

    private static func snapToPixelGrid(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        round(value * scale) / scale
    }
}

@MainActor
public final class TerminalFrameCache {
    private struct CacheHeader: Equatable {
        let metrics: FontMetrics
        let theme: EditorTheme
        let viewportSize: CGSize
        let padding: CGFloat
        let atlasGeneration: UInt64
    }

    private struct RowMatchHighlight: Equatable {
        let startColumn: Int
        let endColumn: Int
        let isActive: Bool
    }

    private struct CachedRow {
        let cells: [TerminalCell]
        let selectionRange: Range<Int>
        let matchHighlights: [RowMatchHighlight]
        let backgroundRects: [RectInstance]
        let overlayRects: [RectInstance]
        var glyphs: [GlyphInstance]
    }

    private static let cursorWidthPoints: CGFloat = 2.0
    private static let underlineHeightPoints: CGFloat = 1.0
    private static let dimAlphaMultiplier: Float = 0.65

    private var header: CacheHeader?
    private var rows: [Int: CachedRow] = [:]
    private var backgroundRectsScratch: [RectInstance] = []
    private var overlayRectsScratch: [RectInstance] = []
    private var rectsScratch: [RectInstance] = []
    private var glyphsScratch: [GlyphInstance] = []

    public private(set) var lastReusedRowCount: Int = 0
    public private(set) var lastRebuiltRowCount: Int = 0

    public init() {}

    public func invalidate() {
        header = nil
        rows.removeAll(keepingCapacity: true)
    }

    public func build(
        snapshot: TerminalSnapshot,
        scrollbackOffset: Int = 0,
        glyphAtlas: GlyphAtlas,
        metrics: FontMetrics,
        theme: EditorTheme,
        viewportSize: CGSize,
        padding: CGFloat = 8.0,
        showCursor: Bool = true,
        selection: TerminalSelectionRange? = nil,
        searchMatches: [TerminalSearchMatch] = [],
        activeSearchMatch: TerminalSearchMatch? = nil
    ) -> FrameInstanceData {
        glyphAtlas.beginFrame()
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints
        let scale = metrics.backingScaleFactor

        let contentWidth = max(0, viewportSize.width - padding * 2.0)
        let contentHeight = max(0, viewportSize.height - padding * 2.0)
        guard cellWidth > 0, lineHeight > 0, contentWidth > 0, contentHeight > 0 else {
            lastReusedRowCount = 0
            lastRebuiltRowCount = 0
            return FrameInstanceData(rects: [], glyphs: [])
        }

        let maxVisibleCols = Int(floor(contentWidth / cellWidth))
        let maxVisibleRows = Int(floor(contentHeight / lineHeight))
        let visibleRows = min(snapshot.rows, snapshot.cells.count, maxVisibleRows)
        guard visibleRows > 0, maxVisibleCols > 0 else {
            lastReusedRowCount = 0
            lastRebuiltRowCount = 0
            return FrameInstanceData(rects: [], glyphs: [])
        }

        let nextHeader = CacheHeader(
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            padding: padding,
            atlasGeneration: glyphAtlas.atlasGeneration
        )
        if header != nextHeader {
            rows.removeAll(keepingCapacity: true)
            header = nextHeader
        }

        let verticalPadding = max(0, (lineHeight - (metrics.ascentPoints + metrics.descentPoints)) * 0.5)
        let defaultBackground = theme.terminalBackground

        backgroundRectsScratch.removeAll(keepingCapacity: true)
        overlayRectsScratch.removeAll(keepingCapacity: true)
        glyphsScratch.removeAll(keepingCapacity: true)

        var reusedCount = 0
        var rebuiltCount = 0
        var syncedAtlasWidth = glyphAtlas.texture.width
        var syncedAtlasHeight = glyphAtlas.texture.height
        var syncedEvictionCount = glyphAtlas.evictionCount

        var matchesByHistoryRow: [Int: [RowMatchHighlight]] = [:]
        if !searchMatches.isEmpty {
            let minVisibleHistoryRow = snapshot.liveRow - scrollbackOffset
            let maxVisibleHistoryRow = minVisibleHistoryRow + visibleRows - 1
            for match in searchMatches where match.historyRow >= minVisibleHistoryRow && match.historyRow <= maxVisibleHistoryRow {
                let isActive = activeSearchMatch == match
                matchesByHistoryRow[match.historyRow, default: []].append(
                    RowMatchHighlight(
                        startColumn: match.startColumn,
                        endColumn: match.endColumn,
                        isActive: isActive
                    )
                )
            }
        }

        for row in 0..<visibleRows {
            let rowCells = snapshot.cells[row]
            let visibleCols = min(snapshot.columns, rowCells.count, maxVisibleCols)
            guard visibleCols > 0 else { continue }
            let selectedColumns = selection?.columns(in: row, columnCount: visibleCols) ?? 0..<0
            let slicedCells = visibleCols == rowCells.count ? rowCells : Array(rowCells.prefix(visibleCols))
            let rowHighlights = matchesByHistoryRow[snapshot.liveRow + row - scrollbackOffset] ?? []
            if let cached = rows[row],
               cached.selectionRange == selectedColumns,
               cached.matchHighlights == rowHighlights,
               cached.cells == slicedCells
            {
                for glyph in cached.glyphs {
                    glyphAtlas.markSliceUsed(Int(glyph.atlasPage))
                }
            }
        }

        func syncAtlasGrowth(
            from previousGeneration: UInt64,
            rowGlyphs: inout [GlyphInstance],
            rowAffectedByEviction: inout Bool
        ) {
            var atlasChanged = false
            if glyphAtlas.growthGeneration != previousGeneration {
                let uvScale = glyphAtlas.uvScale(fromWidth: syncedAtlasWidth, height: syncedAtlasHeight)
                syncedAtlasWidth = glyphAtlas.texture.width
                syncedAtlasHeight = glyphAtlas.texture.height
                rowGlyphs.rescaleAllUVs(by: uvScale)
                glyphsScratch.rescaleAllUVs(by: uvScale)
                for key in rows.keys {
                    rows[key]?.glyphs.rescaleAllUVs(by: uvScale)
                }
                atlasChanged = true
            }
            if glyphAtlas.evictionCount != syncedEvictionCount {
                let evicted = Array(glyphAtlas.evictedSlices(since: syncedEvictionCount))
                syncedEvictionCount = glyphAtlas.evictionCount
                for slice in evicted {
                    let page = UInt32(slice)
                    let beforeCount = rowGlyphs.count
                    rowGlyphs.removeAll { $0.atlasPage == page }
                    if rowGlyphs.count != beforeCount {
                        rowAffectedByEviction = true
                    }
                    glyphsScratch.removeAll { $0.atlasPage == page }
                    for key in Array(rows.keys) {
                        if rows[key]?.glyphs.contains(where: { $0.atlasPage == page }) == true {
                            rows.removeValue(forKey: key)
                        }
                    }
                }
                atlasChanged = true
            }
            if atlasChanged, let current = header {
                header = CacheHeader(
                    metrics: current.metrics,
                    theme: current.theme,
                    viewportSize: current.viewportSize,
                    padding: current.padding,
                    atlasGeneration: glyphAtlas.atlasGeneration
                )
            }
        }

        for row in 0..<visibleRows {
            let rowCells = snapshot.cells[row]
            let visibleCols = min(snapshot.columns, rowCells.count, maxVisibleCols)
            guard visibleCols > 0 else {
                rows.removeValue(forKey: row)
                continue
            }

            let selectedColumns = selection?.columns(in: row, columnCount: visibleCols) ?? 0..<0
            let slicedCells = visibleCols == rowCells.count ? rowCells : Array(rowCells.prefix(visibleCols))
            let rowHighlights = matchesByHistoryRow[snapshot.liveRow + row - scrollbackOffset] ?? []

            if let cached = rows[row],
               cached.selectionRange == selectedColumns,
               cached.matchHighlights == rowHighlights,
               cached.cells == slicedCells
            {
                backgroundRectsScratch.append(contentsOf: cached.backgroundRects)
                overlayRectsScratch.append(contentsOf: cached.overlayRects)
                glyphsScratch.append(contentsOf: cached.glyphs)
                reusedCount += 1
                continue
            }

            let cellY = padding + CGFloat(row) * lineHeight
            let baselineY = cellY + verticalPadding + metrics.ascentPoints
            let selectionStart = selectedColumns.lowerBound
            let selectionEnd = selectedColumns.upperBound

            var rowBgRects: [RectInstance] = []
            var rowOverlayRects: [RectInstance] = []
            var rowGlyphs: [GlyphInstance] = []
            rowGlyphs.reserveCapacity(visibleCols)
            var rowAffectedByEviction = false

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
                rowBgRects.append(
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
                let cell = slicedCells[col]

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
                } else if !rowHighlights.isEmpty {
                    if rowHighlights.contains(where: { $0.isActive && col >= $0.startColumn && col < $0.endColumn }) {
                        bg = theme.activeSearchMatchHighlight
                    } else if rowHighlights.contains(where: { col >= $0.startColumn && col < $0.endColumn }) {
                        bg = theme.searchMatchHighlight
                    }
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
                    rowOverlayRects.append(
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
                let growthBefore = glyphAtlas.growthGeneration
                let (entry, page) = glyphAtlas.rasterizedGlyph(for: key)
                syncAtlasGrowth(
                    from: growthBefore,
                    rowGlyphs: &rowGlyphs,
                    rowAffectedByEviction: &rowAffectedByEviction
                )
                guard entry.pixelWidth > 0 && entry.pixelHeight > 0 else {
                    continue
                }

                let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                let glyphY = snapToPixelGrid(baselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                let glyphW = CGFloat(entry.pixelWidth) / scale
                let glyphH = CGFloat(entry.pixelHeight) / scale
                let isColor: UInt32 = entry.isColorGlyph ? 1 : 0

                rowGlyphs.append(
                    GlyphInstance(
                        origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                        size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                        uvMin: entry.uvMin,
                        uvMax: entry.uvMax,
                        color: fg.simd,
                        isColorGlyph: isColor,
                        atlasPage: UInt32(page)
                    )
                )
            }

            flushBackgroundRun(endCol: visibleCols)
            if rowAffectedByEviction {
                rows.removeValue(forKey: row)
            } else {
                rows[row] = CachedRow(
                    cells: slicedCells,
                    selectionRange: selectedColumns,
                    matchHighlights: rowHighlights,
                    backgroundRects: rowBgRects,
                    overlayRects: rowOverlayRects,
                    glyphs: rowGlyphs
                )
            }
            backgroundRectsScratch.append(contentsOf: rowBgRects)
            overlayRectsScratch.append(contentsOf: rowOverlayRects)
            glyphsScratch.append(contentsOf: rowGlyphs)
            rebuiltCount += 1
        }

        if rows.count > visibleRows {
            rows = rows.filter { $0.key < visibleRows }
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
                    overlayRectsScratch.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(cursorX), Float(cursorY)),
                            size: SIMD2<Float>(Float(Self.cursorWidthPoints), Float(lineHeight)),
                            color: theme.cursor.simd
                        )
                    )
                }
            }
        }

        rectsScratch.removeAll(keepingCapacity: true)
        rectsScratch.reserveCapacity(backgroundRectsScratch.count + overlayRectsScratch.count)
        rectsScratch.append(contentsOf: backgroundRectsScratch)
        rectsScratch.append(contentsOf: overlayRectsScratch)

        lastReusedRowCount = reusedCount
        lastRebuiltRowCount = rebuiltCount

        return FrameInstanceData(
            rects: rectsScratch,
            glyphs: glyphsScratch,
            backgroundRectCount: backgroundRectsScratch.count,
            gutterRectCount: 0,
            textGlyphCount: glyphsScratch.count,
            atlasTexture: glyphAtlas.texture
        )
    }

    private func snapToPixelGrid(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        round(value * scale) / scale
    }
}
