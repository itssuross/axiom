import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomSyntax
import CoreGraphics
import Foundation
import Metal
import simd

@MainActor
public final class EditorFrameCache {
    private struct CacheHeader: Equatable {
        let metrics: FontMetrics
        let theme: EditorTheme
        let tabWidth: Int
        let fontLigatures: Bool
        let syntaxFontStyles: Bool
        let gutterWidth: CGFloat
        let textOriginX: CGFloat
        let scrollOffsetX: CGFloat
        let viewportWidth: CGFloat
        let topPadding: CGFloat
        let wordWrap: WordWrapMode
        let wrapLimit: Int?
        let showIndentGuides: Bool
        let renderWhitespace: RenderWhitespaceMode
        let rulerColumn: Int?
        let atlasGeneration: UInt64
    }

    private struct CachedLine {
        let text: String
        let hints: [LSPInlayHint]
        let tokens: [SyntaxToken]
        let layout: FrameInstanceBuilder.LineLayout
        let leadingIndentColumns: Int
        let isBlank: Bool
        let usedAtlasPages: [Int]
        var baseVisualRow: Int
        var glyphs: [GlyphInstance]
        var needsTextCheck: Bool
    }

    private struct CachedInlineDiagnostic {
        let diagnostics: [LSPDiagnostic]
        let visualLine: Int
        let lastRowColumns: Int
        let isCompactBadge: Bool
        let pillRect: RectInstance
        var glyphs: [GlyphInstance]
        let usedAtlasPages: [Int]
    }

    private struct TextStyle: Equatable {
        let color: SIMD4<Float>
        let font: EditorTheme.SyntaxFontStyle

        func glyphKey(for text: String) -> GlyphKey {
            GlyphKey(text: text, isBold: font.isBold, isItalic: font.isItalic)
        }
    }

    private static let caretWidthPoints: CGFloat = 2.0
    private static let diagnosticUnderlineHeightPoints: CGFloat = 3.0
    private static let gitDiffBarWidthPoints: CGFloat = 3.0
    private static let gitDeletedMarkerHeightPoints: CGFloat = 4.0
    private static let maxCachedLines = 512

    private var header: CacheHeader?
    private var cachedRope: Rope?
    private var lineCache: [Int: CachedLine] = [:]
    private var inlineDiagnosticCache: [Int: CachedInlineDiagnostic] = [:]

    private var textGlyphsScratch: [GlyphInstance] = []
    private var overlayBadgeGlyphsScratch: [GlyphInstance] = []
    private var gutterGlyphsScratch: [GlyphInstance] = []
    private var backgroundRectsScratch: [RectInstance] = []
    private var overlayBadgeRectsScratch: [RectInstance] = []
    private var gutterRectsScratch: [RectInstance] = []
    private var caretRectsScratch: [RectInstance] = []
    private var rectsScratch: [RectInstance] = []
    private var glyphsScratch: [GlyphInstance] = []

    public private(set) var lastReusedLineCount: Int = 0
    public private(set) var lastRebuiltLineCount: Int = 0
    public private(set) var lastCaretRects: [RectInstance] = []

    public init() {}

    public func invalidate() {
        header = nil
        cachedRope = nil
        lineCache.removeAll(keepingCapacity: true)
        inlineDiagnosticCache.removeAll(keepingCapacity: true)
    }

    public func build(
        document: TextDocument,
        viewport: EditorViewport,
        theme: EditorTheme,
        atlas: GlyphAtlas,
        cursorVisible: Bool = true,
        syntaxTokens: [Int: [SyntaxToken]] = [:],
        semanticTokens: [Int: [SyntaxToken]] = [:],
        diagnostics: [LSPDiagnostic] = [],
        diagnosticIndex: LSPDiagnosticIndex? = nil,
        gitLineStatuses: [Int: GitLineStatus] = [:],
        searchMatchRanges: [AxiomCore.TextRange] = [],
        activeSearchMatchRange: AxiomCore.TextRange? = nil,
        bracketMatch: BracketPairMatch? = nil,
        fontLigatures: Bool = false,
        syntaxFontStyles: Bool = true,
        showInlineDiagnostics: Bool = true,
        showIndentGuides: Bool = true,
        renderWhitespace: RenderWhitespaceMode = .none,
        rulerColumn: Int? = nil
    ) -> FrameInstances {
        atlas.beginFrame()
        let rope = document.rope
        let lineCount = rope.lineCount
        let tabWidth = max(1, document.tabWidth)
        let wrapLimit = viewport.wrapColumnLimit(lineCount: lineCount)
        let visibleRange: Range<Int>
        let visualRowStarts: [Int: Int]
        if wrapLimit == nil {
            visibleRange = viewport.visibleLineRange(lineCount: lineCount)
            visualRowStarts = [:]
        } else {
            let wrappedVisible = viewport.visibleWrappedLines(in: rope, tabWidth: tabWidth)
            visibleRange = wrappedVisible.lines
            visualRowStarts = wrappedVisible.visualRowStarts
        }
        let metrics = viewport.metrics
        let scale = metrics.backingScaleFactor
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let verticalPadding = max(0, (lineHeight - (metrics.ascentPoints + metrics.descentPoints)) * 0.5)

        let nextHeader = CacheHeader(
            metrics: metrics,
            theme: theme,
            tabWidth: tabWidth,
            fontLigatures: fontLigatures,
            syntaxFontStyles: syntaxFontStyles,
            gutterWidth: gutterWidth,
            textOriginX: textOriginX,
            scrollOffsetX: viewport.scrollOffset.x,
            viewportWidth: viewport.viewportSize.width,
            topPadding: viewport.topPadding,
            wordWrap: viewport.wordWrap,
            wrapLimit: wrapLimit,
            showIndentGuides: showIndentGuides,
            renderWhitespace: renderWhitespace,
            rulerColumn: rulerColumn,
            atlasGeneration: atlas.atlasGeneration
        )
        if header != nextHeader {
            lineCache.removeAll(keepingCapacity: true)
            inlineDiagnosticCache.removeAll(keepingCapacity: true)
            cachedRope = nil
            header = nextHeader
        } else if let previousRope = cachedRope, !previousRope.sharesStorage(with: rope) {
            remapLineCache(from: previousRope, to: rope, lineHeight: Float(lineHeight))
            inlineDiagnosticCache.removeAll(keepingCapacity: true)
        }
        cachedRope = rope

        let clampedSelections = document.selections.clamped(to: rope.byteCount).selections
        var activeLines: Set<Int> = []
        var caretHeads: [(line: Int, utf8Column: Int)] = []
        caretHeads.reserveCapacity(clampedSelections.count)
        for selection in clampedSelections {
            let headPoint = rope.point(forByteOffset: selection.head)
            activeLines.insert(headPoint.line)
            caretHeads.append((headPoint.line, headPoint.utf8Column))
        }

        textGlyphsScratch.removeAll(keepingCapacity: true)
        overlayBadgeGlyphsScratch.removeAll(keepingCapacity: true)
        gutterGlyphsScratch.removeAll(keepingCapacity: true)
        backgroundRectsScratch.removeAll(keepingCapacity: true)
        overlayBadgeRectsScratch.removeAll(keepingCapacity: true)
        gutterRectsScratch.removeAll(keepingCapacity: true)
        caretRectsScratch.removeAll(keepingCapacity: true)

        var reusedLines = 0
        var rebuiltLines = 0
        var visibleLayouts: [Int: FrameInstanceBuilder.LineLayout] = [:]
        visibleLayouts.reserveCapacity(visibleRange.count)
        var visibleIndents: [Int: (columns: Int, isBlank: Bool)] = [:]
        if showIndentGuides {
            visibleIndents.reserveCapacity(visibleRange.count)
        }
        var ephemeralLineGlyphs: [Int: [GlyphInstance]] = [:]
        var syncedAtlasWidth = atlas.texture.width
        var syncedAtlasHeight = atlas.texture.height
        var syncedEvictionCount = atlas.evictionCount

        @discardableResult
        func syncAtlasGrowth(from previousGeneration: UInt64) -> (uvScale: SIMD2<Float>?, evictedSlices: [Int]) {
            var appliedScale: SIMD2<Float>?
            var evictedSlices: [Int] = []
            if atlas.growthGeneration != previousGeneration {
                let uvScale = atlas.uvScale(fromWidth: syncedAtlasWidth, height: syncedAtlasHeight)
                syncedAtlasWidth = atlas.texture.width
                syncedAtlasHeight = atlas.texture.height
                textGlyphsScratch.rescaleAllUVs(by: uvScale)
                overlayBadgeGlyphsScratch.rescaleAllUVs(by: uvScale)
                gutterGlyphsScratch.rescaleAllUVs(by: uvScale)
                for key in lineCache.keys {
                    lineCache[key]?.glyphs.rescaleAllUVs(by: uvScale)
                }
                for key in inlineDiagnosticCache.keys {
                    inlineDiagnosticCache[key]?.glyphs.rescaleAllUVs(by: uvScale)
                }
                for key in ephemeralLineGlyphs.keys {
                    ephemeralLineGlyphs[key]?.rescaleAllUVs(by: uvScale)
                }
                appliedScale = uvScale
            }
            if atlas.evictionCount != syncedEvictionCount {
                evictedSlices = Array(atlas.evictedSlices(since: syncedEvictionCount))
                syncedEvictionCount = atlas.evictionCount
                for slice in evictedSlices {
                    let page = UInt32(slice)
                    textGlyphsScratch.removeAll { $0.atlasPage == page }
                    overlayBadgeGlyphsScratch.removeAll { $0.atlasPage == page }
                    gutterGlyphsScratch.removeAll { $0.atlasPage == page }
                    for key in Array(lineCache.keys) {
                        if lineCache[key]?.usedAtlasPages.contains(slice) == true {
                            lineCache.removeValue(forKey: key)
                        }
                    }
                    for key in Array(inlineDiagnosticCache.keys) {
                        if inlineDiagnosticCache[key]?.usedAtlasPages.contains(slice) == true {
                            inlineDiagnosticCache.removeValue(forKey: key)
                        }
                    }
                    for key in Array(ephemeralLineGlyphs.keys) {
                        ephemeralLineGlyphs[key]?.removeAll { $0.atlasPage == page }
                    }
                }
            }
            if appliedScale != nil || !evictedSlices.isEmpty, let current = header {
                header = CacheHeader(
                    metrics: current.metrics,
                    theme: current.theme,
                    tabWidth: current.tabWidth,
                    fontLigatures: current.fontLigatures,
                    syntaxFontStyles: current.syntaxFontStyles,
                    gutterWidth: current.gutterWidth,
                    textOriginX: current.textOriginX,
                    scrollOffsetX: current.scrollOffsetX,
                    viewportWidth: current.viewportWidth,
                    topPadding: current.topPadding,
                    wordWrap: current.wordWrap,
                    wrapLimit: current.wrapLimit,
                    showIndentGuides: current.showIndentGuides,
                    renderWhitespace: current.renderWhitespace,
                    rulerColumn: current.rulerColumn,
                    atlasGeneration: atlas.atlasGeneration
                )
            }
            return (appliedScale, evictedSlices)
        }

        var missingLines: [(line: Int, text: String, tokens: [SyntaxToken])] = []
        missingLines.reserveCapacity(visibleRange.count)
        for line in visibleRange {
            let lineTokens = SyntaxToken.overlay(semanticTokens[line, default: []], on: syntaxTokens[line, default: []])
            let currentBaseRow = visualRowStarts[line] ?? line
            if var cached = lineCache[line], cached.tokens == lineTokens, cached.hints == viewport.inlayHints[line, default: []] {
                if !cached.needsTextCheck {
                    if cached.baseVisualRow != currentBaseRow {
                        let deltaY = Float(currentBaseRow - cached.baseVisualRow) * Float(lineHeight)
                        for index in cached.glyphs.indices {
                            cached.glyphs[index] = cached.glyphs[index].shiftedY(by: deltaY)
                        }
                        cached.baseVisualRow = currentBaseRow
                        lineCache[line] = cached
                    }
                    for page in cached.usedAtlasPages {
                        atlas.markSliceUsed(page)
                    }
                    visibleLayouts[line] = cached.layout
                    if showIndentGuides {
                        visibleIndents[line] = (cached.leadingIndentColumns, cached.isBlank)
                    }
                    reusedLines += 1
                    continue
                }
                let lineText = rope.line(at: line)
                if cached.text.utf8.elementsEqual(lineText.utf8) {
                    if cached.baseVisualRow != currentBaseRow {
                        let deltaY = Float(currentBaseRow - cached.baseVisualRow) * Float(lineHeight)
                        for index in cached.glyphs.indices {
                            cached.glyphs[index] = cached.glyphs[index].shiftedY(by: deltaY)
                        }
                        cached.baseVisualRow = currentBaseRow
                    }
                    cached.needsTextCheck = false
                    lineCache[line] = cached
                    for page in cached.usedAtlasPages {
                        atlas.markSliceUsed(page)
                    }
                    visibleLayouts[line] = cached.layout
                    if showIndentGuides {
                        visibleIndents[line] = (cached.leadingIndentColumns, cached.isBlank)
                    }
                    reusedLines += 1
                    continue
                }
                missingLines.append((line, lineText, lineTokens))
            } else {
                missingLines.append((line, rope.line(at: line), lineTokens))
            }
        }

        for (line, lineText, lineTokens) in missingLines {
            let baseVisualRow = visualRowStarts[line] ?? line
            let wrappedSegments: [WrappedLineSegment]
            if let wrapLimit {
                wrappedSegments = viewport.wrappedSegments(
                    forLineText: lineText,
                    line: line,
                    wrapLimit: wrapLimit,
                    tabWidth: tabWidth
                )
            } else {
                wrappedSegments = []
            }

            var tokenIndex = 0
            var column = 0
            var utf8Offset = 0
            var utf16Offset = 0
            var columnOffsets: [FrameInstanceBuilder.ColumnOffset] = []
            columnOffsets.reserveCapacity(lineText.utf8.count + 1)
            var lineGlyphs: [GlyphInstance] = []
            lineGlyphs.reserveCapacity(lineText.utf8.count)
            var lineAffectedByEviction = false

            func visualPosition(for logicalColumn: Int) -> (row: Int, column: Int) {
                guard !wrappedSegments.isEmpty else {
                    return (baseVisualRow, logicalColumn)
                }
                for (index, segment) in wrappedSegments.enumerated() {
                    let isLast = index == wrappedSegments.count - 1
                    if logicalColumn < segment.endVisualColumn || isLast {
                        return (baseVisualRow + segment.rowIndexInLine, max(0, logicalColumn - segment.startVisualColumn))
                    }
                }
                return (baseVisualRow, logicalColumn)
            }

            func appendLineGlyph(
                _ entry: GlyphEntry, page: Int, at column: Int, color: SIMD4<Float>, xOffset: CGFloat = 0
            ) {
                guard entry.pixelWidth > 0, entry.pixelHeight > 0 else { return }
                let pos = visualPosition(for: column)
                let docLineTopY = viewport.topPadding + CGFloat(pos.row) * lineHeight
                let docBaselineY = docLineTopY + verticalPadding + metrics.ascentPoints
                let cellX = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x + xOffset
                let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                let glyphY = snapToPixelGrid(docBaselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                let glyphW = CGFloat(entry.pixelWidth) / scale
                let glyphH = CGFloat(entry.pixelHeight) / scale
                guard glyphX + glyphW >= gutterWidth, glyphX <= viewport.viewportSize.width else { return }

                lineGlyphs.append(GlyphInstance(
                    origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                    size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                    uvMin: entry.uvMin,
                    uvMax: entry.uvMax,
                    color: color,
                    isColorGlyph: entry.isColorGlyph ? 1 : 0,
                    atlasPage: UInt32(page),
                    flags: 1
                ))
            }

            func syncLocalAtlasGrowth(from previousGeneration: UInt64) {
                let change = syncAtlasGrowth(from: previousGeneration)
                if let uvScale = change.uvScale {
                    lineGlyphs.rescaleAllUVs(by: uvScale)
                }
                for slice in change.evictedSlices {
                    let page = UInt32(slice)
                    let beforeCount = lineGlyphs.count
                    lineGlyphs.removeAll { $0.atlasPage == page }
                    if lineGlyphs.count != beforeCount {
                        lineAffectedByEviction = true
                    }
                }
            }

            var run = ""
            var runColumn = 0
            var runStyle = TextStyle(color: theme.foreground.simd, font: .init())

            func flushRun() {
                guard !run.isEmpty else { return }
                if run.utf8.count > 1, let clusters = atlas.shapedClusters(for: runStyle.glyphKey(for: run)) {
                    for cluster in clusters {
                        if cluster.isLigature {
                            let growthBefore = atlas.growthGeneration
                            if let shaped = atlas.shapedGlyph(for: runStyle.glyphKey(for: cluster.text)) {
                                syncLocalAtlasGrowth(from: growthBefore)
                                let slotWidth = CGFloat(cluster.cellCount) * cellWidth
                                let xOffset = max(0, (slotWidth - shaped.advance) * 0.5)
                                appendLineGlyph(
                                    shaped.entry,
                                    page: shaped.page,
                                    at: runColumn + cluster.columnOffset,
                                    color: runStyle.color,
                                    xOffset: xOffset
                                )
                            } else {
                                syncLocalAtlasGrowth(from: growthBefore)
                                for (offset, character) in cluster.text.enumerated() {
                                    let charGrowthBefore = atlas.growthGeneration
                                    let (entry, page) = atlas.rasterizedGlyph(
                                        for: runStyle.glyphKey(for: String(character))
                                    )
                                    syncLocalAtlasGrowth(from: charGrowthBefore)
                                    appendLineGlyph(
                                        entry,
                                        page: page,
                                        at: runColumn + cluster.columnOffset + offset,
                                        color: runStyle.color
                                    )
                                }
                            }
                        } else {
                            for (offset, character) in cluster.text.enumerated() {
                                let growthBefore = atlas.growthGeneration
                                let (entry, page) = atlas.rasterizedGlyph(
                                    for: runStyle.glyphKey(for: String(character))
                                )
                                syncLocalAtlasGrowth(from: growthBefore)
                                appendLineGlyph(
                                    entry,
                                    page: page,
                                    at: runColumn + cluster.columnOffset + offset,
                                    color: runStyle.color
                                )
                            }
                        }
                    }
                } else {
                    for (offset, character) in run.enumerated() {
                        let growthBefore = atlas.growthGeneration
                        let (entry, page) = atlas.rasterizedGlyph(for: runStyle.glyphKey(for: String(character)))
                        syncLocalAtlasGrowth(from: growthBefore)
                        appendLineGlyph(entry, page: page, at: runColumn + offset, color: runStyle.color)
                    }
                }
                run.removeAll(keepingCapacity: true)
            }

            var hints = viewport.inlayHints[line, default: []][...]
            var virtualColumns = 0
            var hintColumns: [Range<Int>] = []
            func appendHints() {
                while let hint = hints.first, hint.position.character <= utf16Offset {
                    hints.removeFirst()
                    flushRun()
                    let start = column
                    for character in EditorViewport.inlayText(hint) {
                        let text = String(character)
                        let growthBefore = atlas.growthGeneration
                        let (entry, page) = atlas.rasterizedGlyph(for: GlyphKey(text: text))
                        syncLocalAtlasGrowth(from: growthBefore)
                        appendLineGlyph(entry, page: page, at: column, color: theme.lineNumber.simd)
                        let advance = viewport.visualColumn(in: text)
                        virtualColumns += advance
                        column += advance
                    }
                    if column > start { hintColumns.append(start..<column) }
                }
            }

            for character in lineText {
                appendHints()
                let text = String(character)
                columnOffsets.append(
                    FrameInstanceBuilder.ColumnOffset(utf8: utf8Offset, utf16: utf16Offset, column: column)
                )
                while tokenIndex < lineTokens.count && lineTokens[tokenIndex].byteRange.upperBound <= utf8Offset {
                    tokenIndex += 1
                }
                let kind = tokenIndex < lineTokens.count && lineTokens[tokenIndex].byteRange.contains(utf8Offset)
                    ? lineTokens[tokenIndex].kind : .plain
                let style = TextStyle(
                    color: theme.color(for: kind).simd,
                    font: (syntaxFontStyles ? theme.syntaxFontStyles[kind] : nil) ?? .init()
                )
                let ascii = text.utf8.count == 1 && text.utf8.first.map { (0x20...0x7E).contains($0) } == true
                if character == "\t" {
                    flushRun()
                    column = (((column - virtualColumns) / tabWidth) + 1) * tabWidth + virtualColumns
                } else if fontLigatures && ascii && character != " " {
                    let runRow = visualPosition(for: runColumn).row
                    let currentRow = visualPosition(for: column).row
                    if runStyle != style || run.utf8.count >= 64 || (!run.isEmpty && runRow != currentRow) {
                        flushRun()
                    }
                    if run.isEmpty {
                        runColumn = column
                        runStyle = style
                    }
                    run.append(character)
                    column += 1
                } else {
                    flushRun()
                    let growthBefore = atlas.growthGeneration
                    let (entry, page) = atlas.rasterizedGlyph(for: style.glyphKey(for: text))
                    syncLocalAtlasGrowth(from: growthBefore)
                    appendLineGlyph(entry, page: page, at: column, color: style.color)
                    if ascii {
                        column += 1
                    } else if style.font.isBold || style.font.isItalic {
                        column += viewport.visualColumn(in: text)
                    } else {
                        column += entry.advanceCells
                    }
                }
                utf8Offset += text.utf8.count
                utf16Offset += text.utf16.count
            }
            appendHints()
            flushRun()
            columnOffsets.append(
                FrameInstanceBuilder.ColumnOffset(utf8: utf8Offset, utf16: utf16Offset, column: column)
            )
            let resolvedSegments = wrappedSegments.isEmpty
                ? [WrappedLineSegment(
                    rowIndexInLine: 0,
                    startVisualColumn: 0,
                    endVisualColumn: column,
                    startUTF8Offset: 0,
                    endUTF8Offset: utf8Offset
                )]
                : wrappedSegments
            let layout = FrameInstanceBuilder.LineLayout(
                columnOffsets: columnOffsets,
                totalColumns: column,
                hintColumns: hintColumns,
                wrappedSegments: resolvedSegments
            )
            let indentInfo = FrameInstanceBuilder.leadingIndentColumns(lineText, tabWidth: tabWidth)
            if showIndentGuides {
                visibleIndents[line] = indentInfo
            }
            if lineAffectedByEviction {
                lineCache.removeValue(forKey: line)
                ephemeralLineGlyphs[line] = lineGlyphs
            } else {
                lineCache[line] = CachedLine(
                    text: lineText,
                    hints: viewport.inlayHints[line, default: []],
                    tokens: lineTokens,
                    layout: layout,
                    leadingIndentColumns: indentInfo.columns,
                    isBlank: indentInfo.isBlank,
                    usedAtlasPages: distinctAtlasPages(in: lineGlyphs),
                    baseVisualRow: baseVisualRow,
                    glyphs: lineGlyphs,
                    needsTextCheck: false
                )
            }
            visibleLayouts[line] = layout
            rebuiltLines += 1
        }

        for line in visibleRange {
            if let cached = lineCache[line] {
                textGlyphsScratch.append(contentsOf: cached.glyphs)
            } else if let ephemeral = ephemeralLineGlyphs[line] {
                textGlyphsScratch.append(contentsOf: ephemeral)
            }
        }

        pruneLineCache(around: visibleRange)
        lastReusedLineCount = reusedLines
        lastRebuiltLineCount = rebuiltLines

        let scrollFlag = SIMD4<UInt32>(0, 1, 0, 0)
        let wavyScrollFlag = SIMD4<UInt32>(1, 1, 0, 0)

        for line in visibleRange {
            guard let layout = visibleLayouts[line], !layout.hintColumns.isEmpty else { continue }
            let baseRow = visualRowStarts[line] ?? line
            for hintRange in layout.hintColumns {
                for slice in layout.wrappedColumnRanges(for: hintRange) {
                    let y = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight
                    backgroundRectsScratch.append(contentsOf: FrameInstanceBuilder.inlayBackgrounds(
                        [slice.columnRange], viewport: viewport, lineCount: lineCount, y: y,
                        color: theme.lineNumber.simd, flags: scrollFlag
                    ))
                }
            }
        }

        let sortedActiveLines = viewport.highlightCurrentLine
            ? activeLines.filter { visibleRange.contains($0) }.sorted()
            : []
        let contentHighlightWidth = max(0, viewport.viewportSize.width - gutterWidth)
        for line in sortedActiveLines where contentHighlightWidth > 0 {
            let baseRow = visualRowStarts[line] ?? line
            let rowCount = max(1, visibleLayouts[line]?.wrappedSegments.count ?? 1)
            let docY = viewport.topPadding + CGFloat(baseRow) * lineHeight
            backgroundRectsScratch.append(
                RectInstance(
                    origin: SIMD2<Float>(Float(gutterWidth), Float(docY)),
                    size: SIMD2<Float>(Float(contentHighlightWidth), Float(CGFloat(rowCount) * lineHeight)),
                    color: theme.currentLineHighlight.simd,
                    flags: scrollFlag
                )
            )
        }

        if let rulerRect = FrameInstanceBuilder.columnRulerRect(
            rulerColumn: rulerColumn,
            viewport: viewport,
            lineCount: lineCount,
            theme: theme
        ) {
            backgroundRectsScratch.append(rulerRect)
        }

        if showIndentGuides && !visibleRange.isEmpty {
            let primaryHeadByte = min(max(document.selections.primary.head, 0), rope.byteCount)
            let primaryCaretLine = rope.point(forByteOffset: primaryHeadByte).line
            backgroundRectsScratch.append(contentsOf: FrameInstanceBuilder.indentGuideRects(
                visibleRange: visibleRange,
                visualRowStarts: visualRowStarts,
                layouts: visibleLayouts,
                rope: rope,
                tabWidth: tabWidth,
                primaryCaretLine: primaryCaretLine,
                viewport: viewport,
                lineCount: lineCount,
                theme: theme,
                flags: scrollFlag,
                applyVerticalScroll: false,
                cachedIndents: visibleIndents
            ))
        }

        if let bracketMatch, !visibleRange.isEmpty {
            let points = [bracketMatch.openPoint, bracketMatch.closePoint]
            for point in points where visibleRange.contains(point.line) {
                guard let layout = visibleLayouts[point.line] else { continue }
                let baseRow = visualRowStarts[point.line] ?? point.line
                let pos = layout.wrappedPosition(forUTF8Offset: point.utf8Column)
                let x = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x
                let docY = viewport.topPadding + CGFloat(baseRow + pos.rowOffset) * lineHeight
                backgroundRectsScratch.append(
                    RectInstance(
                        origin: SIMD2<Float>(Float(x), Float(docY)),
                        size: SIMD2<Float>(Float(cellWidth), Float(lineHeight)),
                        color: theme.bracketMatchHighlight.simd,
                        flags: scrollFlag
                    )
                )
            }
        }

        if !searchMatchRanges.isEmpty && !visibleRange.isEmpty {
            for matchRange in searchMatchRanges {
                let firstLine = max(visibleRange.lowerBound, matchRange.start.line)
                let lastLine = min(visibleRange.upperBound - 1, matchRange.end.line)
                guard firstLine <= lastLine else { continue }

                let color = (activeSearchMatchRange == matchRange)
                    ? theme.activeSearchMatchHighlight.simd
                    : theme.searchMatchHighlight.simd

                for line in firstLine...lastLine {
                    guard let layout = visibleLayouts[line] else { continue }
                    let baseRow = visualRowStarts[line] ?? line
                    let startCol = line == matchRange.start.line
                        ? layout.visualColumn(forUTF8Offset: matchRange.start.utf8Column)
                        : 0
                    let extendsPastLine = line != matchRange.end.line
                    let endCol = extendsPastLine
                        ? layout.totalColumns + 1
                        : layout.visualColumn(forUTF8Offset: matchRange.end.utf8Column, roundUp: true)
                    guard endCol > startCol else { continue }

                    for slice in layout.wrappedColumnRanges(for: startCol..<endCol, includeTrailingCell: extendsPastLine) {
                        let x = textOriginX + CGFloat(slice.columnRange.lowerBound) * cellWidth - viewport.scrollOffset.x
                        let width = CGFloat(slice.columnRange.count) * cellWidth
                        let docY = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight
                        backgroundRectsScratch.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(x), Float(docY)),
                                size: SIMD2<Float>(Float(width), Float(lineHeight)),
                                color: color,
                                flags: scrollFlag
                            )
                        )
                    }
                }
            }
        }

        for selection in clampedSelections where !selection.isCaret {
            let startPoint = rope.point(forByteOffset: selection.start)
            let endPoint = rope.point(forByteOffset: selection.end)
            let firstLine = max(visibleRange.lowerBound, startPoint.line)
            let lastLine = min(visibleRange.upperBound - 1, endPoint.line)
            guard firstLine <= lastLine else { continue }

            for line in firstLine...lastLine {
                guard let layout = visibleLayouts[line] else { continue }
                let baseRow = visualRowStarts[line] ?? line
                let startCol = line == startPoint.line
                    ? layout.visualColumn(forUTF8Offset: startPoint.utf8Column)
                    : 0
                let extendsPastLine = line != endPoint.line
                let endCol = extendsPastLine
                    ? layout.totalColumns + 1
                    : layout.visualColumn(forUTF8Offset: endPoint.utf8Column, roundUp: true)
                guard endCol > startCol else { continue }

                for slice in layout.wrappedColumnRanges(for: startCol..<endCol, includeTrailingCell: extendsPastLine) {
                    let x = textOriginX + CGFloat(slice.columnRange.lowerBound) * cellWidth - viewport.scrollOffset.x
                    let width = CGFloat(slice.columnRange.count) * cellWidth
                    let docY = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight
                    backgroundRectsScratch.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(x), Float(docY)),
                            size: SIMD2<Float>(Float(width), Float(lineHeight)),
                            color: theme.selection.simd,
                            flags: scrollFlag
                        )
                    )
                }
            }
        }

        if renderWhitespace != .none && !visibleRange.isEmpty {
            backgroundRectsScratch.append(contentsOf: FrameInstanceBuilder.whitespaceIndicatorRects(
                visibleRange: visibleRange,
                visualRowStarts: visualRowStarts,
                layouts: visibleLayouts,
                rope: rope,
                selections: clampedSelections,
                mode: renderWhitespace,
                viewport: viewport,
                lineCount: lineCount,
                theme: theme,
                flags: scrollFlag,
                applyVerticalScroll: false
            ))
        }

        let index = diagnosticIndex ?? (diagnostics.isEmpty ? .empty : LSPDiagnosticIndex(diagnostics))
        let underlineHeight = Self.diagnosticUnderlineHeightPoints
        for diagnostic in index.intersecting(visibleRange) {
            let startLine = max(0, diagnostic.range.start.line)
            let endLine = max(startLine, diagnostic.range.end.line)
            let firstLine = max(visibleRange.lowerBound, startLine)
            let lastLine = min(visibleRange.upperBound - 1, endLine)
            let color = diagnostic.severity == .error
                ? theme.diagnosticError.simd
                : theme.diagnosticWarning.simd

            for line in firstLine...lastLine {
                guard let layout = visibleLayouts[line] else { continue }
                let baseRow = visualRowStarts[line] ?? line
                let startCol = line == startLine
                    ? layout.visualColumn(forUTF16Offset: max(0, diagnostic.range.start.character))
                    : 0
                let rawEndCol = line == endLine
                    ? layout.visualColumn(forUTF16Offset: max(0, diagnostic.range.end.character), roundUp: true)
                    : layout.totalColumns
                let endCol = max(startCol + 1, rawEndCol)

                for slice in layout.wrappedColumnRanges(for: startCol..<endCol, includeTrailingCell: endCol > layout.totalColumns) {
                    let x = textOriginX + CGFloat(slice.columnRange.lowerBound) * cellWidth - viewport.scrollOffset.x
                    let width = CGFloat(slice.columnRange.count) * cellWidth
                    let docY = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight + max(0, lineHeight - underlineHeight)
                    backgroundRectsScratch.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(x), Float(docY)),
                            size: SIMD2<Float>(Float(width), Float(underlineHeight)),
                            color: color,
                            flags: wavyScrollFlag
                        )
                    )
                }
            }
        }

        if showInlineDiagnostics && !index.diagnostics.isEmpty {
            for line in visibleRange {
                let lineDiagnostics = index.starting(on: line)
                guard !lineDiagnostics.isEmpty, let layout = visibleLayouts[line] else { continue }
                let baseRow = visualRowStarts[line] ?? line
                let lastSegment = layout.wrappedSegments.last
                let visualLine = baseRow + (lastSegment?.rowIndexInLine ?? 0)
                let lastRowColumns = lastSegment.map { max(0, $0.endVisualColumn - $0.startVisualColumn) } ?? layout.totalColumns

                if let cached = inlineDiagnosticCache[line],
                   cached.visualLine == visualLine,
                   cached.lastRowColumns == lastRowColumns,
                   cached.diagnostics == lineDiagnostics
                {
                    for page in cached.usedAtlasPages {
                        atlas.markSliceUsed(page)
                    }
                    if cached.isCompactBadge {
                        overlayBadgeRectsScratch.append(cached.pillRect)
                        overlayBadgeGlyphsScratch.append(contentsOf: cached.glyphs)
                    } else {
                        backgroundRectsScratch.append(cached.pillRect)
                        textGlyphsScratch.append(contentsOf: cached.glyphs)
                    }
                    continue
                }

                guard let inlineLayout = FrameInstanceBuilder.inlineDiagnosticLayout(
                          for: lineDiagnostics,
                          line: visualLine,
                          lineColumns: lastRowColumns,
                          lineCount: lineCount,
                          viewport: viewport
                      )
                else {
                    inlineDiagnosticCache.removeValue(forKey: line)
                    continue
                }

                let summary = inlineLayout.summary
                let severityColor = FrameInstanceBuilder.inlineDiagnosticColor(for: summary.severity, theme: theme)
                let docLineTopY = viewport.topPadding + CGFloat(visualLine) * lineHeight
                let docBaselineY = docLineTopY + verticalPadding + metrics.ascentPoints
                let pillRect = inlineLayout.pillRect
                let docPillY = docLineTopY + 1

                let pillInstance: RectInstance
                if summary.isCompactBadge {
                    let bg = theme.background
                    let tint: Float = 0.22
                    let badgeBg = SIMD4<Float>(
                        bg.r * (1 - tint) + severityColor.r * tint,
                        bg.g * (1 - tint) + severityColor.g * tint,
                        bg.b * (1 - tint) + severityColor.b * tint,
                        0.96
                    )
                    pillInstance = RectInstance(
                        origin: SIMD2<Float>(Float(pillRect.x), Float(docPillY)),
                        size: SIMD2<Float>(Float(pillRect.width), Float(pillRect.height)),
                        color: badgeBg,
                        flags: scrollFlag
                    )
                } else {
                    let pillColor = SIMD4<Float>(severityColor.r, severityColor.g, severityColor.b, 0.11)
                    pillInstance = RectInstance(
                        origin: SIMD2<Float>(Float(pillRect.x), Float(docPillY)),
                        size: SIMD2<Float>(Float(pillRect.width), Float(pillRect.height)),
                        color: pillColor,
                        flags: scrollFlag
                    )
                }

                var diagGlyphs: [GlyphInstance] = []
                diagGlyphs.reserveCapacity(summary.text.count)
                var diagAffectedByEviction = false
                var colOffset = 0
                for character in summary.text {
                    let text = String(character)
                    let key = GlyphKey(
                        text: text,
                        isBold: summary.isCompactBadge,
                        isItalic: !summary.isCompactBadge && syntaxFontStyles
                    )
                    let growthBefore = atlas.growthGeneration
                    let (entry, page) = atlas.rasterizedGlyph(for: key)
                    let change = syncAtlasGrowth(from: growthBefore)
                    if let uvScale = change.uvScale {
                        diagGlyphs.rescaleAllUVs(by: uvScale)
                    }
                    for slice in change.evictedSlices {
                        let evictedPage = UInt32(slice)
                        let before = diagGlyphs.count
                        diagGlyphs.removeAll { $0.atlasPage == evictedPage }
                        if diagGlyphs.count != before {
                            diagAffectedByEviction = true
                        }
                    }
                    if entry.pixelWidth > 0 && entry.pixelHeight > 0 {
                        let cellX = inlineLayout.textOriginX + CGFloat(colOffset) * cellWidth
                        let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                        let glyphY = snapToPixelGrid(docBaselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                        let glyphW = CGFloat(entry.pixelWidth) / scale
                        let glyphH = CGFloat(entry.pixelHeight) / scale
                        if glyphX >= inlineLayout.clipMinX && glyphX + glyphW <= inlineLayout.clipMaxX {
                            diagGlyphs.append(
                                GlyphInstance(
                                    origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                                    size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                                    uvMin: entry.uvMin,
                                    uvMax: entry.uvMax,
                                    color: severityColor.simd,
                                    isColorGlyph: entry.isColorGlyph ? 1 : 0,
                                    atlasPage: UInt32(page),
                                    flags: 1
                                )
                            )
                        }
                    }
                    colOffset += max(1, viewport.visualColumn(in: text))
                }

                if summary.isCompactBadge {
                    overlayBadgeRectsScratch.append(pillInstance)
                    overlayBadgeGlyphsScratch.append(contentsOf: diagGlyphs)
                } else {
                    backgroundRectsScratch.append(pillInstance)
                    textGlyphsScratch.append(contentsOf: diagGlyphs)
                }
                if diagAffectedByEviction {
                    inlineDiagnosticCache.removeValue(forKey: line)
                } else {
                    inlineDiagnosticCache[line] = CachedInlineDiagnostic(
                        diagnostics: lineDiagnostics,
                        visualLine: visualLine,
                        lastRowColumns: lastRowColumns,
                        isCompactBadge: summary.isCompactBadge,
                        pillRect: pillInstance,
                        glyphs: diagGlyphs,
                        usedAtlasPages: distinctAtlasPages(in: diagGlyphs)
                    )
                }
            }
        }

        if !overlayBadgeRectsScratch.isEmpty {
            gutterRectsScratch.append(contentsOf: overlayBadgeRectsScratch)
            gutterGlyphsScratch.append(contentsOf: overlayBadgeGlyphsScratch)
        }
        if viewport.showLineNumbers && gutterWidth > 0 {
            gutterRectsScratch.append(
                RectInstance(
                    origin: SIMD2<Float>(0, 0),
                    size: SIMD2<Float>(Float(gutterWidth), Float(viewport.viewportSize.height)),
                    color: theme.gutterBackground.simd
                )
            )
            let separatorWidth = 1.0 / scale
            let separatorX = max(0, gutterWidth - separatorWidth)
            gutterRectsScratch.append(
                RectInstance(
                    origin: SIMD2<Float>(Float(separatorX), 0),
                    size: SIMD2<Float>(Float(separatorWidth), Float(viewport.viewportSize.height)),
                    color: theme.gutterSeparator.simd
                )
            )

            let diffBarX = max(0, gutterWidth - 4.0)
            let diffBarWidth = Self.gitDiffBarWidthPoints
            let deletedMarkerHeight = Self.gitDeletedMarkerHeightPoints

            for line in visibleRange {
                let label = String(line + 1)
                let color = activeLines.contains(line)
                    ? theme.activeLineNumber.simd
                    : theme.lineNumber.simd
                let baseRow = visualRowStarts[line] ?? line
                let lineRowCount = max(1, visibleLayouts[line]?.wrappedSegments.count ?? 1)
                let lineBlockHeight = CGFloat(lineRowCount) * lineHeight
                let docLineTopY = viewport.topPadding + CGFloat(baseRow) * lineHeight
                let docBaselineY = docLineTopY + verticalPadding + metrics.ascentPoints
                let startX = gutterWidth - cellWidth - CGFloat(label.count) * cellWidth

                if let lineStatus = gitLineStatuses[line] {
                    switch lineStatus {
                    case .added:
                        gutterRectsScratch.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(docLineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(lineBlockHeight)),
                                color: theme.gitAdded.simd,
                                flags: scrollFlag
                            )
                        )
                    case .modified:
                        gutterRectsScratch.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(docLineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(lineBlockHeight)),
                                color: theme.gitModified.simd,
                                flags: scrollFlag
                            )
                        )
                    case .deletedBelow:
                        let markerY = docLineTopY + max(0, lineBlockHeight - deletedMarkerHeight)
                        gutterRectsScratch.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(markerY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(deletedMarkerHeight)),
                                color: theme.gitDeleted.simd,
                                flags: scrollFlag
                            )
                        )
                    case .deletedAbove:
                        gutterRectsScratch.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(docLineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(deletedMarkerHeight)),
                                color: theme.gitDeleted.simd,
                                flags: scrollFlag
                            )
                        )
                    }
                }

                for (index, character) in label.enumerated() {
                    let growthBefore = atlas.growthGeneration
                    let (entry, page) = atlas.rasterizedGlyph(for: GlyphKey(text: String(character)))
                    syncAtlasGrowth(from: growthBefore)
                    guard entry.pixelWidth > 0 && entry.pixelHeight > 0 else { continue }
                    let cellX = startX + CGFloat(index) * cellWidth
                    let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                    let glyphY = snapToPixelGrid(docBaselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                    let glyphW = CGFloat(entry.pixelWidth) / scale
                    let glyphH = CGFloat(entry.pixelHeight) / scale
                    gutterGlyphsScratch.append(
                        GlyphInstance(
                            origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                            size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                            uvMin: entry.uvMin,
                            uvMax: entry.uvMax,
                            color: color,
                            atlasPage: UInt32(page),
                            flags: 1
                        )
                    )
                }
            }
        }

        for head in caretHeads where visibleRange.contains(head.line) {
            guard let layout = visibleLayouts[head.line] else { continue }
            let baseRow = visualRowStarts[head.line] ?? head.line
            let pos = layout.wrappedPosition(forUTF8Offset: head.utf8Column)
            let rawX = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x
            let x = snapToPixelGrid(rawX, scale: scale)
            guard x + Self.caretWidthPoints > gutterWidth && x < viewport.viewportSize.width else {
                continue
            }
            let docY = viewport.topPadding + CGFloat(baseRow + pos.rowOffset) * lineHeight
            caretRectsScratch.append(
                RectInstance(
                    origin: SIMD2<Float>(Float(x), Float(docY)),
                    size: SIMD2<Float>(Float(Self.caretWidthPoints), Float(lineHeight)),
                    color: theme.cursor.simd,
                    flags: scrollFlag
                )
            )
        }
        lastCaretRects = caretRectsScratch

        rectsScratch.removeAll(keepingCapacity: true)
        rectsScratch.reserveCapacity(
            backgroundRectsScratch.count + gutterRectsScratch.count + (cursorVisible ? caretRectsScratch.count : 0)
        )
        rectsScratch.append(contentsOf: backgroundRectsScratch)
        rectsScratch.append(contentsOf: gutterRectsScratch)
        if cursorVisible {
            rectsScratch.append(contentsOf: caretRectsScratch)
        }

        glyphsScratch.removeAll(keepingCapacity: true)
        glyphsScratch.reserveCapacity(textGlyphsScratch.count + gutterGlyphsScratch.count)
        glyphsScratch.append(contentsOf: textGlyphsScratch)
        glyphsScratch.append(contentsOf: gutterGlyphsScratch)

        return FrameInstances(
            rects: rectsScratch,
            glyphs: glyphsScratch,
            backgroundRectCount: backgroundRectsScratch.count,
            gutterRectCount: gutterRectsScratch.count,
            textGlyphCount: textGlyphsScratch.count,
            atlasTexture: atlas.texture,
            scrollOffsetY: Float(viewport.scrollOffset.y)
        )
    }

    private func remapLineCache(from previousRope: Rope, to rope: Rope, lineHeight: Float) {
        guard !lineCache.isEmpty else { return }
        let sharedPrefix = previousRope.sharedPrefixLineCount(with: rope)
        let sharedSuffix = previousRope.sharedSuffixLineCount(with: rope)
        let oldLineCount = previousRope.lineCount
        let newLineCount = rope.lineCount
        let lineDelta = newLineCount - oldLineCount
        let oldSuffixStart = max(sharedPrefix, oldLineCount - sharedSuffix)
        let deltaY = Float(lineDelta) * lineHeight

        var remapped: [Int: CachedLine] = [:]
        remapped.reserveCapacity(lineCache.count)
        for (oldLine, var cached) in lineCache {
            if oldLine < sharedPrefix {
                remapped[oldLine] = cached
            } else if oldLine >= oldSuffixStart {
                let newLine = oldLine + lineDelta
                if newLine >= sharedPrefix && newLine < newLineCount {
                    if deltaY != 0 {
                        for index in cached.glyphs.indices {
                            cached.glyphs[index] = cached.glyphs[index].shiftedY(by: deltaY)
                        }
                        cached.baseVisualRow += lineDelta
                    }
                    remapped[newLine] = cached
                }
            } else if lineDelta == 0 && oldLine < newLineCount {
                cached.needsTextCheck = true
                remapped[oldLine] = cached
            }
        }
        lineCache = remapped
    }

    private func pruneLineCache(around visibleRange: Range<Int>) {
        if lineCache.count > Self.maxCachedLines {
            let margin = max(64, visibleRange.count * 2)
            let keepLower = max(0, visibleRange.lowerBound - margin)
            let keepUpper = visibleRange.upperBound + margin
            lineCache = lineCache.filter { $0.key >= keepLower && $0.key < keepUpper }
        }
        if inlineDiagnosticCache.count > Self.maxCachedLines {
            let margin = max(64, visibleRange.count * 2)
            let keepLower = max(0, visibleRange.lowerBound - margin)
            let keepUpper = visibleRange.upperBound + margin
            inlineDiagnosticCache = inlineDiagnosticCache.filter { $0.key >= keepLower && $0.key < keepUpper }
        }
    }

    private func distinctAtlasPages(in glyphs: [GlyphInstance]) -> [Int] {
        var pages: [Int] = []
        pages.reserveCapacity(2)
        for glyph in glyphs {
            let page = Int(glyph.atlasPage)
            if !pages.contains(page) {
                pages.append(page)
            }
        }
        return pages
    }

    private func snapToPixelGrid(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        round(value * scale) / scale
    }
}
