import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomSyntax
import CoreGraphics
import Foundation
import Metal
import simd

// Layout must match Metal RectInstance (48-byte stride, 16-byte alignment).
public struct RectInstance: Sendable, Equatable {
    public let origin: SIMD2<Float>
    public let size: SIMD2<Float>
    public let color: SIMD4<Float>
    public let flags: SIMD4<UInt32>

    public init(
        origin: SIMD2<Float>,
        size: SIMD2<Float>,
        color: SIMD4<Float>,
        flags: SIMD4<UInt32> = .zero
    ) {
        self.origin = origin
        self.size = size
        self.color = color
        self.flags = flags
    }
}

// Layout must match Metal GlyphInstance (64-byte stride, 16-byte alignment).
public struct GlyphInstance: Sendable, Equatable {
    public let origin: SIMD2<Float>
    public let size: SIMD2<Float>
    public let uvMin: SIMD2<Float>
    public let uvMax: SIMD2<Float>
    public let color: SIMD4<Float>
    public let isColorGlyph: UInt32
    let atlasPage: UInt32
    let flags: UInt32
    private let padding2: UInt32

    public init(
        origin: SIMD2<Float>,
        size: SIMD2<Float>,
        uvMin: SIMD2<Float>,
        uvMax: SIMD2<Float>,
        color: SIMD4<Float>,
        isColorGlyph: UInt32 = 0,
        atlasPage: UInt32 = 0,
        flags: UInt32 = 0
    ) {
        self.origin = origin
        self.size = size
        self.uvMin = uvMin
        self.uvMax = uvMax
        self.color = color
        self.isColorGlyph = isColorGlyph
        self.atlasPage = atlasPage
        self.flags = flags
        self.padding2 = 0
    }

    func scaledUV(by scale: SIMD2<Float>) -> Self {
        Self(
            origin: origin,
            size: size,
            uvMin: uvMin * scale,
            uvMax: uvMax * scale,
            color: color,
            isColorGlyph: isColorGlyph,
            atlasPage: atlasPage,
            flags: flags
        )
    }

    func shiftedY(by deltaY: Float) -> Self {
        Self(
            origin: SIMD2<Float>(origin.x, origin.y + deltaY),
            size: size,
            uvMin: uvMin,
            uvMax: uvMax,
            color: color,
            isColorGlyph: isColorGlyph,
            atlasPage: atlasPage,
            flags: flags
        )
    }
}

public struct FrameInstances: Sendable, Equatable {
    public let rects: [RectInstance]
    public let glyphs: [GlyphInstance]
    public let scrollOffsetY: Float

    @MainActor
    private final class AtlasTextureBox {
        let texture: MTLTexture

        init(_ texture: MTLTexture) {
            self.texture = texture
        }
    }

    private let textureBox: AtlasTextureBox?
    @MainActor var atlasTexture: MTLTexture? { textureBox?.texture }
    internal let backgroundRectCount: Int
    internal let gutterRectCount: Int
    internal let textGlyphCount: Int

    @MainActor
    public init(
        rects: [RectInstance],
        glyphs: [GlyphInstance],
        backgroundRectCount: Int? = nil,
        gutterRectCount: Int = 0,
        textGlyphCount: Int? = nil,
        atlasTexture: MTLTexture? = nil,
        scrollOffsetY: Float = 0
    ) {
        self.rects = rects
        self.glyphs = glyphs
        self.scrollOffsetY = scrollOffsetY
        self.textureBox = atlasTexture.map(AtlasTextureBox.init)
        self.backgroundRectCount = backgroundRectCount ?? rects.count
        self.gutterRectCount = gutterRectCount
        self.textGlyphCount = textGlyphCount ?? glyphs.count
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rects == rhs.rects && lhs.glyphs == rhs.glyphs
            && lhs.scrollOffsetY == rhs.scrollOffsetY
            && lhs.backgroundRectCount == rhs.backgroundRectCount
            && lhs.gutterRectCount == rhs.gutterRectCount
            && lhs.textGlyphCount == rhs.textGlyphCount
    }
}

extension Array where Element == GlyphInstance {
    mutating func rescaleAllUVs(by uvScale: SIMD2<Float>) {
        for index in indices {
            self[index] = self[index].scaledUV(by: uvScale)
        }
    }
}

@MainActor
public struct FrameInstanceBuilder {
    private struct TextStyle: Equatable {
        let color: SIMD4<Float>
        let font: EditorTheme.SyntaxFontStyle

        func glyphKey(for text: String) -> GlyphKey {
            GlyphKey(text: text, isBold: font.isBold, isItalic: font.isItalic)
        }
    }

    private static let caretWidthPoints: CGFloat = 2.0
    private static let diagnosticUnderlineHeightPoints: CGFloat = 3.0
    private static let inlineDiagnosticColumnGap: Int = 2
    private static let gitDiffBarWidthPoints: CGFloat = 3.0
    private static let gitDeletedMarkerHeightPoints: CGFloat = 4.0

    public struct InlineDiagnosticSummary: Sendable, Equatable {
        public let severity: LSPDiagnosticSeverity
        public let text: String
        public let additionalCount: Int
        public let visualColumns: Int
        public let isCompactBadge: Bool

        public init(
            severity: LSPDiagnosticSeverity,
            text: String,
            additionalCount: Int,
            visualColumns: Int? = nil,
            isCompactBadge: Bool = false
        ) {
            self.severity = severity
            self.text = text
            self.additionalCount = additionalCount
            self.visualColumns = visualColumns ?? text.count
            self.isCompactBadge = isCompactBadge
        }
    }

    public struct InlineDiagnosticLayout: Sendable, Equatable {
        public let summary: InlineDiagnosticSummary
        public let pillRect: ViewportRect
        public let textOriginX: CGFloat
        public let clipMinX: CGFloat
        public let clipMaxX: CGFloat

        public init(
            summary: InlineDiagnosticSummary,
            pillRect: ViewportRect,
            textOriginX: CGFloat,
            clipMinX: CGFloat,
            clipMaxX: CGFloat
        ) {
            self.summary = summary
            self.pillRect = pillRect
            self.textOriginX = textOriginX
            self.clipMinX = clipMinX
            self.clipMaxX = clipMaxX
        }
    }

    public static func inlineDiagnosticSummary(
        for diagnostics: [LSPDiagnostic],
        maxColumns: Int,
        cellWidth: ((Character) -> Int)? = nil
    ) -> InlineDiagnosticSummary? {
        guard !diagnostics.isEmpty, maxColumns >= 1 else { return nil }
        guard let (primary, additional) = primaryDiagnostic(in: diagnostics) else { return nil }
        let severity = primary.severity ?? .warning
        let cleaned = normalizeInlineMessage(primary.message)
        guard !cleaned.isEmpty else { return nil }

        let measure = cellWidth ?? Self.estimatedCellWidth(for:)
        if maxColumns < 4 {
            return compactDiagnosticSummary(severity: severity, additionalCount: additional, maxColumns: maxColumns)
        }

        let suffix = additional > 0 ? " (+\(additional) more)" : ""
        let full = cleaned + suffix
        let fullColumns = visualWidth(of: full, measure: measure)
        let ellipsisColumns = max(1, measure("…"))

        let truncated: String
        let finalColumns: Int
        if fullColumns <= maxColumns {
            truncated = full
            finalColumns = fullColumns
        } else {
            let suffixColumns = visualWidth(of: suffix, measure: measure)
            if !suffix.isEmpty, suffixColumns + ellipsisColumns + 2 <= maxColumns {
                let prefixBudget = maxColumns - suffixColumns - ellipsisColumns
                let prefix = prefixFittingColumns(cleaned, maxColumns: prefixBudget, measure: measure)
                truncated = prefix.text + "…" + suffix
                finalColumns = prefix.columns + ellipsisColumns + suffixColumns
            } else {
                let prefixBudget = max(0, maxColumns - ellipsisColumns)
                let prefix = prefixFittingColumns(full, maxColumns: prefixBudget, measure: measure)
                truncated = prefix.text + "…"
                finalColumns = prefix.columns + ellipsisColumns
            }
        }

        return InlineDiagnosticSummary(
            severity: severity,
            text: truncated,
            additionalCount: additional,
            visualColumns: finalColumns,
            isCompactBadge: false
        )
    }

    public static func inlineDiagnosticLayout(
        for diagnostics: [LSPDiagnostic],
        line: Int,
        lineColumns: Int,
        lineCount: Int,
        viewport: EditorViewport,
        rightEdgeInset: CGFloat? = nil
    ) -> InlineDiagnosticLayout? {
        guard !diagnostics.isEmpty else { return nil }
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textAreaOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let cellWidth = max(1.0, viewport.metrics.cellWidthPoints)
        let lineHeight = viewport.metrics.lineHeightPoints
        let pillPaddingX = cellWidth * 0.4
        let resolvedRightInset = max(rightEdgeInset ?? max(cellWidth * 2.0, 16.0), cellWidth)
        let rightLimit = max(gutterWidth, viewport.viewportSize.width - resolvedRightInset)
        guard rightLimit > gutterWidth else { return nil }

        let lineTopY = viewport.topPadding + CGFloat(line) * lineHeight - viewport.scrollOffset.y
        let naturalStartX = textAreaOriginX + CGFloat(lineColumns + Self.inlineDiagnosticColumnGap) * cellWidth - viewport.scrollOffset.x
        let availableFromNatural = (rightLimit - pillPaddingX) - naturalStartX
        let maxColumnsFromNatural = Int(floor(availableFromNatural / cellWidth))

        if maxColumnsFromNatural < 4 {
            guard let (primary, additional) = primaryDiagnostic(in: diagnostics) else { return nil }
            let severity = primary.severity ?? .warning
            let badgeBudget = min(6, Int(floor((rightLimit - gutterWidth - pillPaddingX * 2) / cellWidth)))
            guard let badge = compactDiagnosticSummary(
                severity: severity,
                additionalCount: additional,
                maxColumns: badgeBudget
            ) else {
                return nil
            }
            let pillWidth = CGFloat(badge.visualColumns) * cellWidth + pillPaddingX * 2
            let pillX = max(gutterWidth, rightLimit - pillWidth)
            let clippedWidth = min(pillWidth, rightLimit - pillX)
            guard clippedWidth > 0 else { return nil }
            return InlineDiagnosticLayout(
                summary: badge,
                pillRect: ViewportRect(
                    x: pillX,
                    y: lineTopY + 1,
                    width: clippedWidth,
                    height: max(1, lineHeight - 2)
                ),
                textOriginX: pillX + pillPaddingX,
                clipMinX: gutterWidth,
                clipMaxX: rightLimit
            )
        }

        let measure: (Character) -> Int = { character in
            max(1, viewport.visualColumn(in: String(character)))
        }
        guard let summary = inlineDiagnosticSummary(
            for: diagnostics,
            maxColumns: maxColumnsFromNatural,
            cellWidth: measure
        ) else {
            return nil
        }

        let rawPillLeft = naturalStartX - pillPaddingX
        let rawPillRight = naturalStartX + CGFloat(summary.visualColumns) * cellWidth + pillPaddingX
        let clippedLeft = max(gutterWidth, rawPillLeft)
        let clippedRight = min(rightLimit, rawPillRight)
        guard clippedRight > clippedLeft else { return nil }

        return InlineDiagnosticLayout(
            summary: summary,
            pillRect: ViewportRect(
                x: clippedLeft,
                y: lineTopY + 1,
                width: clippedRight - clippedLeft,
                height: max(1, lineHeight - 2)
            ),
            textOriginX: naturalStartX,
            clipMinX: gutterWidth,
            clipMaxX: rightLimit
        )
    }

    private static func primaryDiagnostic(in diagnostics: [LSPDiagnostic]) -> (LSPDiagnostic, Int)? {
        let ordered = diagnostics.enumerated().sorted { lhs, rhs in
            let lhsRank = (lhs.element.severity ?? .warning).rawValue
            let rhsRank = (rhs.element.severity ?? .warning).rawValue
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            if lhs.element.range.start.character != rhs.element.range.start.character {
                return lhs.element.range.start.character < rhs.element.range.start.character
            }
            return lhs.offset < rhs.offset
        }
        guard let primary = ordered.first?.element else { return nil }
        return (primary, ordered.count - 1)
    }

    private static func compactDiagnosticSummary(
        severity: LSPDiagnosticSeverity,
        additionalCount: Int,
        maxColumns: Int
    ) -> InlineDiagnosticSummary? {
        guard maxColumns >= 1 else { return nil }
        let tag: String
        switch severity {
        case .error: tag = "E"
        case .warning: tag = "W"
        case .information: tag = "I"
        case .hint: tag = "H"
        }
        let text: String
        if additionalCount > 0 {
            let expanded = "\(tag)+\(additionalCount)"
            text = expanded.count <= maxColumns ? expanded : tag
        } else {
            text = tag
        }
        return InlineDiagnosticSummary(
            severity: severity,
            text: text,
            additionalCount: additionalCount,
            visualColumns: text.count,
            isCompactBadge: true
        )
    }

    private static func visualWidth(of text: String, measure: (Character) -> Int) -> Int {
        text.reduce(0) { $0 + max(1, measure($1)) }
    }

    private static func prefixFittingColumns(
        _ text: String,
        maxColumns: Int,
        measure: (Character) -> Int
    ) -> (text: String, columns: Int) {
        var result = ""
        var used = 0
        for character in text {
            let width = max(1, measure(character))
            if used + width > maxColumns {
                break
            }
            result.append(character)
            used += width
        }
        return (result, used)
    }

    private static func estimatedCellWidth(for character: Character) -> Int {
        let text = String(character)
        if text.utf8.count == 1, let byte = text.utf8.first, (0x20...0x7E).contains(byte) {
            return 1
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isEmojiPresentation {
                return 2
            }
            let v = scalar.value
            if (0x1100...0x115F).contains(v)
                || (0x2E80...0xA4CF).contains(v)
                || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE10...0xFE6F).contains(v)
                || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v)
                || (0x20000...0x3FFFD).contains(v)
            {
                return 2
            }
        }
        return 1
    }

    public static func inlineDiagnosticColor(
        for severity: LSPDiagnosticSeverity,
        theme: EditorTheme
    ) -> RGBAColor {
        switch severity {
        case .error:
            return theme.diagnosticError
        case .warning:
            return theme.diagnosticWarning
        case .information:
            return theme.cursor
        case .hint:
            return theme.lineNumber
        }
    }

    public static func build(
        document: TextDocument,
        viewport: EditorViewport,
        theme: EditorTheme,
        atlas: GlyphAtlas,
        cursorVisible: Bool = true,
        syntaxTokens: [Int: [SyntaxToken]] = [:],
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
        let wrappedVisible = viewport.visibleWrappedLines(in: rope, tabWidth: max(1, document.tabWidth))
        let visibleRange = wrappedVisible.lines
        let visualRowStarts = wrappedVisible.visualRowStarts
        let wrapLimit = viewport.wrapColumnLimit(lineCount: lineCount)
        let metrics = viewport.metrics
        let scale = metrics.backingScaleFactor
        let cellWidth = metrics.cellWidthPoints
        let lineHeight = metrics.lineHeightPoints
        let tabWidth = max(1, document.tabWidth)
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let verticalPadding = max(0, (lineHeight - (metrics.ascentPoints + metrics.descentPoints)) * 0.5)

        let clampedSelections = document.selections.clamped(to: rope.byteCount).selections

        var activeLines: Set<Int> = []
        var caretHeads: [(line: Int, utf8Column: Int)] = []
        caretHeads.reserveCapacity(clampedSelections.count)
        for selection in clampedSelections {
            let headPoint = rope.point(forByteOffset: selection.head)
            activeLines.insert(headPoint.line)
            caretHeads.append((headPoint.line, headPoint.utf8Column))
        }

        var lineLayouts: [Int: LineLayout] = [:]
        lineLayouts.reserveCapacity(visibleRange.count)
        var textGlyphs: [GlyphInstance] = []
        var overlayBadgeGlyphs: [GlyphInstance] = []
        var gutterGlyphs: [GlyphInstance] = []
        var syncedAtlasWidth = atlas.texture.width
        var syncedAtlasHeight = atlas.texture.height
        var syncedEvictionCount = atlas.evictionCount

        func syncAtlasGrowth(from previousGeneration: UInt64) {
            if atlas.growthGeneration != previousGeneration {
                let uvScale = atlas.uvScale(fromWidth: syncedAtlasWidth, height: syncedAtlasHeight)
                syncedAtlasWidth = atlas.texture.width
                syncedAtlasHeight = atlas.texture.height
                textGlyphs.rescaleAllUVs(by: uvScale)
                overlayBadgeGlyphs.rescaleAllUVs(by: uvScale)
                gutterGlyphs.rescaleAllUVs(by: uvScale)
            }
            if atlas.evictionCount != syncedEvictionCount {
                let evicted = atlas.evictedSlices(since: syncedEvictionCount)
                syncedEvictionCount = atlas.evictionCount
                for slice in evicted {
                    let page = UInt32(slice)
                    textGlyphs.removeAll { $0.atlasPage == page }
                    overlayBadgeGlyphs.removeAll { $0.atlasPage == page }
                    gutterGlyphs.removeAll { $0.atlasPage == page }
                }
            }
        }

        for (line, lineText) in zip(visibleRange, rope.lines(in: visibleRange)) {
            let lineTokens = syntaxTokens[line] ?? []
            var tokenIndex = 0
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

            var column = 0
            var utf8Offset = 0
            var utf16Offset = 0
            var columnOffsets: [ColumnOffset] = []
            columnOffsets.reserveCapacity(lineText.utf8.count + 1)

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

            func appendGlyph(
                _ entry: GlyphEntry, page: Int, at column: Int, color: SIMD4<Float>, xOffset: CGFloat = 0
            ) {
                guard entry.pixelWidth > 0, entry.pixelHeight > 0 else { return }
                let pos = visualPosition(for: column)
                let lineTopY = viewport.topPadding + CGFloat(pos.row) * lineHeight - viewport.scrollOffset.y
                let baselineY = lineTopY + verticalPadding + metrics.ascentPoints
                let cellX = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x + xOffset
                let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                let glyphY = snapToPixelGrid(baselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                let glyphW = CGFloat(entry.pixelWidth) / scale
                let glyphH = CGFloat(entry.pixelHeight) / scale
                guard glyphX + glyphW >= gutterWidth, glyphX <= viewport.viewportSize.width else { return }

                textGlyphs.append(GlyphInstance(
                    origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                    size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                    uvMin: entry.uvMin,
                    uvMax: entry.uvMax,
                    color: color,
                    isColorGlyph: entry.isColorGlyph ? 1 : 0,
                    atlasPage: UInt32(page)
                ))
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
                                syncAtlasGrowth(from: growthBefore)
                                let slotWidth = CGFloat(cluster.cellCount) * cellWidth
                                let xOffset = max(0, (slotWidth - shaped.advance) * 0.5)
                                appendGlyph(
                                    shaped.entry,
                                    page: shaped.page,
                                    at: runColumn + cluster.columnOffset,
                                    color: runStyle.color,
                                    xOffset: xOffset
                                )
                            } else {
                                syncAtlasGrowth(from: growthBefore)
                                for (offset, character) in cluster.text.enumerated() {
                                    let charGrowthBefore = atlas.growthGeneration
                                    let (entry, page) = atlas.rasterizedGlyph(
                                        for: runStyle.glyphKey(for: String(character))
                                    )
                                    syncAtlasGrowth(from: charGrowthBefore)
                                    appendGlyph(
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
                                syncAtlasGrowth(from: growthBefore)
                                appendGlyph(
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
                        syncAtlasGrowth(from: growthBefore)
                        appendGlyph(entry, page: page, at: runColumn + offset, color: runStyle.color)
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
                        syncAtlasGrowth(from: growthBefore)
                        appendGlyph(entry, page: page, at: column, color: theme.lineNumber.simd)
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
                columnOffsets.append(ColumnOffset(utf8: utf8Offset, utf16: utf16Offset, column: column))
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
                    syncAtlasGrowth(from: growthBefore)
                    appendGlyph(entry, page: page, at: column, color: style.color)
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
            columnOffsets.append(ColumnOffset(utf8: utf8Offset, utf16: utf16Offset, column: column))
            let resolvedSegments = wrappedSegments.isEmpty
                ? [WrappedLineSegment(
                    rowIndexInLine: 0,
                    startVisualColumn: 0,
                    endVisualColumn: column,
                    startUTF8Offset: 0,
                    endUTF8Offset: utf8Offset
                )]
                : wrappedSegments
            lineLayouts[line] = LineLayout(
                columnOffsets: columnOffsets,
                totalColumns: column,
                hintColumns: hintColumns,
                wrappedSegments: resolvedSegments
            )
        }

        var backgroundRects: [RectInstance] = []
        let sortedActiveLines = viewport.highlightCurrentLine
            ? activeLines.filter { visibleRange.contains($0) }.sorted()
            : []
        let contentHighlightWidth = max(0, viewport.viewportSize.width - gutterWidth)
        for line in sortedActiveLines where contentHighlightWidth > 0 {
            let baseRow = visualRowStarts[line] ?? line
            let rowCount = max(1, lineLayouts[line]?.wrappedSegments.count ?? 1)
            let y = viewport.topPadding + CGFloat(baseRow) * lineHeight - viewport.scrollOffset.y
            backgroundRects.append(
                RectInstance(
                    origin: SIMD2<Float>(Float(gutterWidth), Float(y)),
                    size: SIMD2<Float>(Float(contentHighlightWidth), Float(CGFloat(rowCount) * lineHeight)),
                    color: theme.currentLineHighlight.simd
                )
            )
        }

        if let rulerRect = Self.columnRulerRect(
            rulerColumn: rulerColumn,
            viewport: viewport,
            lineCount: lineCount,
            theme: theme
        ) {
            backgroundRects.append(rulerRect)
        }

        if showIndentGuides && !visibleRange.isEmpty {
            let primaryHeadByte = min(max(document.selections.primary.head, 0), rope.byteCount)
            let primaryCaretLine = rope.point(forByteOffset: primaryHeadByte).line
            backgroundRects.append(contentsOf: Self.indentGuideRects(
                visibleRange: visibleRange,
                visualRowStarts: visualRowStarts,
                layouts: lineLayouts,
                rope: rope,
                tabWidth: tabWidth,
                primaryCaretLine: primaryCaretLine,
                viewport: viewport,
                lineCount: lineCount,
                theme: theme,
                flags: .zero,
                applyVerticalScroll: true
            ))
        }

        for line in visibleRange {
            guard let layout = lineLayouts[line], !layout.hintColumns.isEmpty else { continue }
            let baseRow = visualRowStarts[line] ?? line
            for hintRange in layout.hintColumns {
                for slice in layout.wrappedColumnRanges(for: hintRange) {
                    let y = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight - viewport.scrollOffset.y
                    backgroundRects.append(contentsOf: Self.inlayBackgrounds(
                        [slice.columnRange], viewport: viewport, lineCount: lineCount, y: y,
                        color: theme.lineNumber.simd
                    ))
                }
            }
        }

        // Emit bracket and search highlights in backgroundRects so Metal draws them before text glyphs.
        if let bracketMatch, !visibleRange.isEmpty {
            let points = [bracketMatch.openPoint, bracketMatch.closePoint]
            for point in points where visibleRange.contains(point.line) {
                guard let layout = lineLayouts[point.line] else { continue }
                let baseRow = visualRowStarts[point.line] ?? point.line
                let pos = layout.wrappedPosition(forUTF8Offset: point.utf8Column)
                let x = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x
                let y = viewport.topPadding + CGFloat(baseRow + pos.rowOffset) * lineHeight - viewport.scrollOffset.y
                backgroundRects.append(
                    RectInstance(
                        origin: SIMD2<Float>(Float(x), Float(y)),
                        size: SIMD2<Float>(Float(cellWidth), Float(lineHeight)),
                        color: theme.bracketMatchHighlight.simd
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
                    guard let layout = lineLayouts[line] else { continue }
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
                        let y = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight - viewport.scrollOffset.y
                        backgroundRects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(x), Float(y)),
                                size: SIMD2<Float>(Float(width), Float(lineHeight)),
                                color: color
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
                guard let layout = lineLayouts[line] else { continue }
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
                    let y = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight - viewport.scrollOffset.y
                    backgroundRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(x), Float(y)),
                            size: SIMD2<Float>(Float(width), Float(lineHeight)),
                            color: theme.selection.simd
                        )
                    )
                }
            }
        }

        if renderWhitespace != .none && !visibleRange.isEmpty {
            backgroundRects.append(contentsOf: Self.whitespaceIndicatorRects(
                visibleRange: visibleRange,
                visualRowStarts: visualRowStarts,
                layouts: lineLayouts,
                rope: rope,
                selections: clampedSelections,
                mode: renderWhitespace,
                viewport: viewport,
                lineCount: lineCount,
                theme: theme,
                flags: .zero,
                applyVerticalScroll: true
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
                guard let layout = lineLayouts[line] else { continue }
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
                    let y = viewport.topPadding + CGFloat(baseRow + slice.rowOffset) * lineHeight - viewport.scrollOffset.y
                        + max(0, lineHeight - underlineHeight)
                    backgroundRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(x), Float(y)),
                            size: SIMD2<Float>(Float(width), Float(underlineHeight)),
                            color: color,
                            flags: SIMD4<UInt32>(1, 0, 0, 0)
                        )
                    )
                }
            }
        }

        var overlayBadgeRects: [RectInstance] = []

        if showInlineDiagnostics && !index.diagnostics.isEmpty {
            for line in visibleRange {
                let lineDiagnostics = index.starting(on: line)
                guard let layout = lineLayouts[line] else { continue }
                let baseRow = visualRowStarts[line] ?? line
                let lastSegment = layout.wrappedSegments.last
                let visualLine = baseRow + (lastSegment?.rowIndexInLine ?? 0)
                let lastRowColumns = lastSegment.map { max(0, $0.endVisualColumn - $0.startVisualColumn) } ?? layout.totalColumns
                guard let inlineLayout = Self.inlineDiagnosticLayout(
                          for: lineDiagnostics,
                          line: visualLine,
                          lineColumns: lastRowColumns,
                          lineCount: lineCount,
                          viewport: viewport
                      )
                else {
                    continue
                }

                let summary = inlineLayout.summary
                let severityColor = Self.inlineDiagnosticColor(for: summary.severity, theme: theme)
                let lineTopY = viewport.topPadding + CGFloat(visualLine) * lineHeight - viewport.scrollOffset.y
                let baselineY = lineTopY + verticalPadding + metrics.ascentPoints

                let pillRect = inlineLayout.pillRect
                if summary.isCompactBadge {
                    let bg = theme.background
                    let tint: Float = 0.22
                    let badgeBg = SIMD4<Float>(
                        bg.r * (1 - tint) + severityColor.r * tint,
                        bg.g * (1 - tint) + severityColor.g * tint,
                        bg.b * (1 - tint) + severityColor.b * tint,
                        0.96
                    )
                    overlayBadgeRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(pillRect.x), Float(pillRect.y)),
                            size: SIMD2<Float>(Float(pillRect.width), Float(pillRect.height)),
                            color: badgeBg
                        )
                    )
                } else {
                    let pillColor = SIMD4<Float>(severityColor.r, severityColor.g, severityColor.b, 0.11)
                    backgroundRects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(pillRect.x), Float(pillRect.y)),
                            size: SIMD2<Float>(Float(pillRect.width), Float(pillRect.height)),
                            color: pillColor
                        )
                    )
                }

                var colOffset = 0
                for character in summary.text {
                    let text = String(character)
                    let key = GlyphKey(text: text, isBold: summary.isCompactBadge, isItalic: !summary.isCompactBadge && syntaxFontStyles)
                    let growthBefore = atlas.growthGeneration
                    let (entry, page) = atlas.rasterizedGlyph(for: key)
                    syncAtlasGrowth(from: growthBefore)
                    if entry.pixelWidth > 0 && entry.pixelHeight > 0 {
                        let cellX = inlineLayout.textOriginX + CGFloat(colOffset) * cellWidth
                        let glyphX = snapToPixelGrid(cellX + CGFloat(entry.bearingX) / scale, scale: scale)
                        let glyphY = snapToPixelGrid(baselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                        let glyphW = CGFloat(entry.pixelWidth) / scale
                        let glyphH = CGFloat(entry.pixelHeight) / scale
                        if glyphX >= inlineLayout.clipMinX && glyphX + glyphW <= inlineLayout.clipMaxX {
                            let instance = GlyphInstance(
                                origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                                size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                                uvMin: entry.uvMin,
                                uvMax: entry.uvMax,
                                color: severityColor.simd,
                                isColorGlyph: entry.isColorGlyph ? 1 : 0,
                                atlasPage: UInt32(page)
                            )
                            if summary.isCompactBadge {
                                overlayBadgeGlyphs.append(instance)
                            } else {
                                textGlyphs.append(instance)
                            }
                        }
                    }
                    colOffset += max(1, viewport.visualColumn(in: text))
                }
            }
        }

        var gutterRects: [RectInstance] = []
        if !overlayBadgeRects.isEmpty {
            gutterRects.append(contentsOf: overlayBadgeRects)
            gutterGlyphs.append(contentsOf: overlayBadgeGlyphs)
        }
        if viewport.showLineNumbers && gutterWidth > 0 {
            gutterRects.append(
                RectInstance(
                    origin: SIMD2<Float>(0, 0),
                    size: SIMD2<Float>(Float(gutterWidth), Float(viewport.viewportSize.height)),
                    color: theme.gutterBackground.simd
                )
            )
            let separatorWidth = 1.0 / scale
            let separatorX = max(0, gutterWidth - separatorWidth)
            gutterRects.append(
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
                let lineRowCount = max(1, lineLayouts[line]?.wrappedSegments.count ?? 1)
                let lineBlockHeight = CGFloat(lineRowCount) * lineHeight
                let lineTopY = viewport.topPadding + CGFloat(baseRow) * lineHeight - viewport.scrollOffset.y
                let baselineY = lineTopY + verticalPadding + metrics.ascentPoints
                let startX = gutterWidth - cellWidth - CGFloat(label.count) * cellWidth

                if let lineStatus = gitLineStatuses[line] {
                    switch lineStatus {
                    case .added:
                        gutterRects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(lineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(lineBlockHeight)),
                                color: theme.gitAdded.simd
                            )
                        )
                    case .modified:
                        gutterRects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(lineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(lineBlockHeight)),
                                color: theme.gitModified.simd
                            )
                        )
                    case .deletedBelow:
                        let markerY = lineTopY + max(0, lineBlockHeight - deletedMarkerHeight)
                        gutterRects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(markerY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(deletedMarkerHeight)),
                                color: theme.gitDeleted.simd
                            )
                        )
                    case .deletedAbove:
                        gutterRects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(diffBarX), Float(lineTopY)),
                                size: SIMD2<Float>(Float(diffBarWidth), Float(deletedMarkerHeight)),
                                color: theme.gitDeleted.simd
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
                    let glyphY = snapToPixelGrid(baselineY - CGFloat(entry.bearingY) / scale, scale: scale)
                    let glyphW = CGFloat(entry.pixelWidth) / scale
                    let glyphH = CGFloat(entry.pixelHeight) / scale
                    gutterGlyphs.append(
                        GlyphInstance(
                            origin: SIMD2<Float>(Float(glyphX), Float(glyphY)),
                            size: SIMD2<Float>(Float(glyphW), Float(glyphH)),
                            uvMin: entry.uvMin,
                            uvMax: entry.uvMax,
                            color: color,
                            atlasPage: UInt32(page)
                        )
                    )
                }
            }
        }

        var caretRects: [RectInstance] = []
        if cursorVisible {
            caretRects.reserveCapacity(caretHeads.count)
            for head in caretHeads where visibleRange.contains(head.line) {
                guard let layout = lineLayouts[head.line] else { continue }
                let baseRow = visualRowStarts[head.line] ?? head.line
                let pos = layout.wrappedPosition(forUTF8Offset: head.utf8Column)
                let rawX = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x
                let x = snapToPixelGrid(rawX, scale: scale)
                guard x + Self.caretWidthPoints > gutterWidth && x < viewport.viewportSize.width else {
                    continue
                }
                let y = viewport.topPadding + CGFloat(baseRow + pos.rowOffset) * lineHeight - viewport.scrollOffset.y
                caretRects.append(
                    RectInstance(
                        origin: SIMD2<Float>(Float(x), Float(y)),
                        size: SIMD2<Float>(Float(Self.caretWidthPoints), Float(lineHeight)),
                        color: theme.cursor.simd
                    )
                )
            }
        }

        var rects: [RectInstance] = []
        rects.reserveCapacity(backgroundRects.count + gutterRects.count + caretRects.count)
        rects.append(contentsOf: backgroundRects)
        rects.append(contentsOf: gutterRects)
        rects.append(contentsOf: caretRects)

        var glyphs: [GlyphInstance] = []
        glyphs.reserveCapacity(textGlyphs.count + gutterGlyphs.count)
        glyphs.append(contentsOf: textGlyphs)
        glyphs.append(contentsOf: gutterGlyphs)

        return FrameInstances(
            rects: rects,
            glyphs: glyphs,
            backgroundRectCount: backgroundRects.count,
            gutterRectCount: gutterRects.count,
            textGlyphCount: textGlyphs.count,
            atlasTexture: atlas.texture
        )
    }

    private static func normalizeInlineMessage(_ message: String) -> String {
        let singleLine = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        return singleLine
            .split(whereSeparator: { $0 == " " })
            .joined(separator: " ")
    }

    private static func snapToPixelGrid(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        round(value * scale) / scale
    }

    internal struct ColumnOffset {
        let utf8: Int
        let utf16: Int
        let column: Int
    }

    internal struct LineLayout {
        let columnOffsets: [ColumnOffset]
        let totalColumns: Int
        let hintColumns: [Range<Int>]
        let wrappedSegments: [WrappedLineSegment]

        init(
            columnOffsets: [ColumnOffset],
            totalColumns: Int,
            hintColumns: [Range<Int>],
            wrappedSegments: [WrappedLineSegment] = []
        ) {
            self.columnOffsets = columnOffsets
            self.totalColumns = totalColumns
            self.hintColumns = hintColumns
            if wrappedSegments.isEmpty {
                let endUTF8 = columnOffsets.last?.utf8 ?? 0
                self.wrappedSegments = [
                    WrappedLineSegment(
                        rowIndexInLine: 0,
                        startVisualColumn: 0,
                        endVisualColumn: totalColumns,
                        startUTF8Offset: 0,
                        endUTF8Offset: endUTF8
                    )
                ]
            } else {
                self.wrappedSegments = wrappedSegments
            }
        }

        func visualColumn(forUTF8Offset targetOffset: Int, roundUp: Bool = false) -> Int {
            visualColumn(at: targetOffset, roundUp: roundUp) { $0.utf8 }
        }

        func visualColumn(forUTF16Offset targetOffset: Int, roundUp: Bool = false) -> Int {
            visualColumn(at: targetOffset, roundUp: roundUp) { $0.utf16 }
        }

        func wrappedPosition(forUTF8Offset utf8Offset: Int) -> (rowOffset: Int, column: Int) {
            let fullCol = visualColumn(forUTF8Offset: utf8Offset)
            let seg = EditorViewport.segment(forUTF8Offset: utf8Offset, in: wrappedSegments)
            return (seg.rowIndexInLine, max(0, fullCol - seg.startVisualColumn))
        }

        func wrappedColumnRanges(
            for logicalRange: Range<Int>,
            includeTrailingCell: Bool = false
        ) -> [(rowOffset: Int, columnRange: Range<Int>)] {
            guard logicalRange.upperBound > logicalRange.lowerBound else { return [] }
            if wrappedSegments.count <= 1 {
                return [(0, logicalRange)]
            }
            var result: [(rowOffset: Int, columnRange: Range<Int>)] = []
            result.reserveCapacity(wrappedSegments.count)
            for (index, segment) in wrappedSegments.enumerated() {
                let isLast = index == wrappedSegments.count - 1
                let segEnd = segment.endVisualColumn + ((isLast && includeTrailingCell) ? 1 : 0)
                let start = max(logicalRange.lowerBound, segment.startVisualColumn)
                let end = min(logicalRange.upperBound, segEnd)
                if end > start {
                    let localStart = start - segment.startVisualColumn
                    let localEnd = end - segment.startVisualColumn
                    result.append((segment.rowIndexInLine, localStart..<localEnd))
                }
            }
            return result
        }

        private func visualColumn(at target: Int, roundUp: Bool, offset: (ColumnOffset) -> Int) -> Int {
            var low = 0
            var high = columnOffsets.count - 1
            while low < high {
                let mid = (low + high) / 2
                if offset(columnOffsets[mid]) < target {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            if !roundUp && low > 0 && offset(columnOffsets[low]) > target {
                return columnOffsets[low - 1].column
            }
            return columnOffsets[low].column
        }
    }
}


extension FrameInstanceBuilder {
    static func inlayBackgrounds(
        _ columns: [Range<Int>], viewport: EditorViewport, lineCount: Int, y: CGFloat,
        color: SIMD4<Float>, flags: SIMD4<UInt32> = .zero
    ) -> [RectInstance] {
        let cellWidth = viewport.metrics.cellWidthPoints
        let textOrigin = viewport.textAreaOriginX(lineCount: lineCount) - viewport.scrollOffset.x
        let gutter = viewport.gutterWidth(lineCount: lineCount)
        return columns.compactMap { range in
            let left = max(gutter, textOrigin + CGFloat(range.lowerBound) * cellWidth)
            let right = min(viewport.viewportSize.width, textOrigin + CGFloat(range.upperBound) * cellWidth)
            guard right > left else { return nil }
            return RectInstance(
                origin: SIMD2(Float(left), Float(y + 1)),
                size: SIMD2(Float(right - left), Float(max(0, viewport.metrics.lineHeightPoints - 2))),
                color: SIMD4(color.x, color.y, color.z, color.w * 0.14),
                flags: flags
            )
        }
    }

    static func columnRulerRect(
        rulerColumn: Int?,
        viewport: EditorViewport,
        lineCount: Int,
        theme: EditorTheme
    ) -> RectInstance? {
        guard let rulerColumn, rulerColumn >= 1, viewport.viewportSize.height > 0 else {
            return nil
        }
        let scale = viewport.metrics.backingScaleFactor
        let rulerWidth = 1.0 / scale
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let rawX = textOriginX + CGFloat(rulerColumn) * viewport.metrics.cellWidthPoints - viewport.scrollOffset.x
        let rulerX = snapToPixelGrid(rawX, scale: scale)
        guard rulerX + rulerWidth >= gutterWidth, rulerX <= viewport.viewportSize.width else {
            return nil
        }
        return RectInstance(
            origin: SIMD2<Float>(Float(rulerX), 0),
            size: SIMD2<Float>(Float(rulerWidth), Float(viewport.viewportSize.height)),
            color: theme.ruler.simd,
            flags: .zero
        )
    }

    static func indentGuideRects(
        visibleRange: Range<Int>,
        visualRowStarts: [Int: Int],
        layouts: [Int: LineLayout],
        rope: Rope,
        tabWidth: Int,
        primaryCaretLine: Int,
        viewport: EditorViewport,
        lineCount: Int,
        theme: EditorTheme,
        flags: SIMD4<UInt32>,
        applyVerticalScroll: Bool,
        cachedIndents: [Int: (columns: Int, isBlank: Bool)] = [:]
    ) -> [RectInstance] {
        guard !visibleRange.isEmpty, tabWidth > 0 else { return [] }
        let scale = viewport.metrics.backingScaleFactor
        let guideWidth = 1.0 / scale
        let cellWidth = viewport.metrics.cellWidthPoints
        let lineHeight = viewport.metrics.lineHeightPoints
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let verticalOffset = applyVerticalScroll ? viewport.scrollOffset.y : 0

        var visibleRaw: [(columns: Int, isBlank: Bool)] = []
        visibleRaw.reserveCapacity(visibleRange.count)
        var hasIndentedOrBlankVisible = false
        if cachedIndents.isEmpty {
            for lineText in rope.lines(in: visibleRange) {
                let info = leadingIndentColumns(lineText, tabWidth: tabWidth)
                if info.columns > 0 || info.isBlank {
                    hasIndentedOrBlankVisible = true
                }
                visibleRaw.append(info)
            }
        } else {
            for line in visibleRange {
                let info = cachedIndents[line] ?? leadingIndentColumns(rope.line(at: line), tabWidth: tabWidth)
                if info.columns > 0 || info.isBlank {
                    hasIndentedOrBlankVisible = true
                }
                visibleRaw.append(info)
            }
        }
        guard hasIndentedOrBlankVisible else { return [] }

        let scanMargin = 16
        let maxScanStart = max(0, visibleRange.lowerBound - scanMargin)
        let maxScanEnd = min(lineCount, visibleRange.upperBound + scanMargin)
        let caretNearViewport = (maxScanStart..<maxScanEnd).contains(primaryCaretLine)
        let scanStart = (visibleRaw.first?.isBlank == true || caretNearViewport) ? maxScanStart : visibleRange.lowerBound
        let scanEnd = (visibleRaw.last?.isBlank == true || caretNearViewport) ? maxScanEnd : visibleRange.upperBound
        let scannedCount = scanEnd - scanStart

        let rawIndents: [(columns: Int, isBlank: Bool)]
        if scanStart == visibleRange.lowerBound && scanEnd == visibleRange.upperBound {
            rawIndents = visibleRaw
        } else {
            var combined: [(columns: Int, isBlank: Bool)] = []
            combined.reserveCapacity(scannedCount)
            if scanStart < visibleRange.lowerBound {
                for lineText in rope.lines(in: scanStart..<visibleRange.lowerBound) {
                    combined.append(leadingIndentColumns(lineText, tabWidth: tabWidth))
                }
            }
            combined.append(contentsOf: visibleRaw)
            if visibleRange.upperBound < scanEnd {
                for lineText in rope.lines(in: visibleRange.upperBound..<scanEnd) {
                    combined.append(leadingIndentColumns(lineText, tabWidth: tabWidth))
                }
            }
            rawIndents = combined
        }

        func effectiveIndent(for line: Int) -> Int {
            let idx = line - scanStart
            guard idx >= 0 && idx < scannedCount else { return 0 }
            let info = rawIndents[idx]
            if !info.isBlank {
                return info.columns
            }
            var above = 0
            var probe = idx - 1
            while probe >= 0 {
                if !rawIndents[probe].isBlank {
                    above = rawIndents[probe].columns
                    break
                }
                probe -= 1
            }
            var below = 0
            probe = idx + 1
            while probe < scannedCount {
                if !rawIndents[probe].isBlank {
                    below = rawIndents[probe].columns
                    break
                }
                probe += 1
            }
            return min(above, below)
        }

        var activeStop: Int?
        var activeScopeRange: ClosedRange<Int>?
        if (scanStart..<scanEnd).contains(primaryCaretLine) {
            let caretIndent = effectiveIndent(for: primaryCaretLine)
            var nextNonBlankIndent = 0
            var probe = primaryCaretLine + 1
            while probe < scanEnd {
                let info = rawIndents[probe - scanStart]
                if !info.isBlank {
                    nextNonBlankIndent = info.columns
                    break
                }
                probe += 1
            }

            let scopeAnchorLine: Int
            if nextNonBlankIndent > caretIndent {
                activeStop = (caretIndent / tabWidth) * tabWidth
                scopeAnchorLine = probe
            } else if caretIndent >= tabWidth {
                activeStop = ((caretIndent - 1) / tabWidth) * tabWidth
                scopeAnchorLine = primaryCaretLine
            } else {
                scopeAnchorLine = primaryCaretLine
            }

            if let stop = activeStop {
                var scopeStart = scopeAnchorLine
                while scopeStart > scanStart && effectiveIndent(for: scopeStart - 1) > stop {
                    scopeStart -= 1
                }
                var scopeEnd = scopeAnchorLine
                while scopeEnd + 1 < scanEnd && effectiveIndent(for: scopeEnd + 1) > stop {
                    scopeEnd += 1
                }
                if effectiveIndent(for: scopeAnchorLine) > stop {
                    activeScopeRange = scopeStart...scopeEnd
                }
            }
        }

        var rects: [RectInstance] = []
        for line in visibleRange {
            let indentCols = effectiveIndent(for: line)
            guard indentCols > 0 else { continue }
            let baseRow = visualRowStarts[line] ?? line
            let rowCount = max(1, layouts[line]?.wrappedSegments.count ?? 1)
            let y = viewport.topPadding + CGFloat(baseRow) * lineHeight - verticalOffset
            let blockHeight = CGFloat(rowCount) * lineHeight

            var stop = 0
            while stop < indentCols {
                let rawX = textOriginX + CGFloat(stop) * cellWidth - viewport.scrollOffset.x
                let guideX = snapToPixelGrid(rawX, scale: scale)
                if guideX + guideWidth >= gutterWidth && guideX <= viewport.viewportSize.width {
                    let isActive = activeStop == stop && activeScopeRange?.contains(line) == true
                    rects.append(
                        RectInstance(
                            origin: SIMD2<Float>(Float(guideX), Float(y)),
                            size: SIMD2<Float>(Float(guideWidth), Float(blockHeight)),
                            color: isActive ? theme.activeIndentGuide.simd : theme.indentGuide.simd,
                            flags: flags
                        )
                    )
                }
                stop += tabWidth
            }
        }
        return rects
    }

    static func whitespaceIndicatorRects(
        visibleRange: Range<Int>,
        visualRowStarts: [Int: Int],
        layouts: [Int: LineLayout],
        rope: Rope,
        selections: [Selection],
        mode: RenderWhitespaceMode,
        viewport: EditorViewport,
        lineCount: Int,
        theme: EditorTheme,
        flags: SIMD4<UInt32>,
        applyVerticalScroll: Bool
    ) -> [RectInstance] {
        guard mode != .none, !visibleRange.isEmpty else { return [] }
        let nonCaretSelections = mode == .selection ? selections.filter { !$0.isCaret } : []
        if mode == .selection && nonCaretSelections.isEmpty {
            return []
        }

        let scale = viewport.metrics.backingScaleFactor
        let cellWidth = viewport.metrics.cellWidthPoints
        let lineHeight = viewport.metrics.lineHeightPoints
        let gutterWidth = viewport.gutterWidth(lineCount: lineCount)
        let textOriginX = viewport.textAreaOriginX(lineCount: lineCount)
        let verticalOffset = applyVerticalScroll ? viewport.scrollOffset.y : 0
        let color = theme.whitespaceIndicator.simd
        let dotSize = snapToPixelGrid(max(1.5, min(2.5, cellWidth * 0.25)), scale: scale)
        let tabStrokeHeight = max(1.0, 1.0 / scale)

        var rects: [RectInstance] = []
        for line in visibleRange {
            guard let layout = layouts[line] else { continue }
            let lineByteRange = rope.lineByteRange(at: line)
            if lineByteRange.isEmpty { continue }

            if mode == .selection {
                let intersects = nonCaretSelections.contains { sel in
                    sel.end > lineByteRange.lowerBound && sel.start < lineByteRange.upperBound
                }
                if !intersects { continue }
            }

            let lineText = rope.line(at: line)
            let trailingStartUTF8: Int
            if mode == .trailing {
                var lastNonWhitespaceEnd = 0
                var offset = 0
                for character in lineText {
                    let byteLen = String(character).utf8.count
                    if character != " " && character != "\t" {
                        lastNonWhitespaceEnd = offset + byteLen
                    }
                    offset += byteLen
                }
                trailingStartUTF8 = lastNonWhitespaceEnd
                if trailingStartUTF8 >= lineText.utf8.count { continue }
            } else {
                trailingStartUTF8 = 0
            }

            let baseRow = visualRowStarts[line] ?? line
            var utf8Offset = 0
            for character in lineText {
                let byteLen = String(character).utf8.count
                defer { utf8Offset += byteLen }
                guard character == " " || character == "\t" else { continue }

                let shouldRender: Bool
                switch mode {
                case .none:
                    shouldRender = false
                case .all:
                    shouldRender = true
                case .trailing:
                    shouldRender = utf8Offset >= trailingStartUTF8
                case .selection:
                    let byteIndex = lineByteRange.lowerBound + utf8Offset
                    shouldRender = nonCaretSelections.contains { $0.range.contains(byteIndex) }
                }
                guard shouldRender else { continue }

                let pos = layout.wrappedPosition(forUTF8Offset: utf8Offset)
                let cellX = textOriginX + CGFloat(pos.column) * cellWidth - viewport.scrollOffset.x
                let rowY = viewport.topPadding + CGFloat(baseRow + pos.rowOffset) * lineHeight - verticalOffset

                if character == " " {
                    let dotX = snapToPixelGrid(cellX + (cellWidth - dotSize) * 0.5, scale: scale)
                    let dotY = snapToPixelGrid(rowY + (lineHeight - dotSize) * 0.5, scale: scale)
                    if dotX + dotSize >= gutterWidth && dotX <= viewport.viewportSize.width {
                        rects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(dotX), Float(dotY)),
                                size: SIMD2<Float>(Float(dotSize), Float(dotSize)),
                                color: color,
                                flags: flags
                            )
                        )
                    }
                } else {
                    let startCol = layout.visualColumn(forUTF8Offset: utf8Offset)
                    let endCol = layout.visualColumn(forUTF8Offset: utf8Offset + byteLen)
                    let spanCols = max(1, endCol - startCol)
                    let inset = min(2.0, cellWidth * 0.25)
                    let lineX = snapToPixelGrid(cellX + inset, scale: scale)
                    let lineW = max(2.0, CGFloat(spanCols) * cellWidth - inset * 2.0)
                    let lineY = snapToPixelGrid(rowY + (lineHeight - tabStrokeHeight) * 0.5, scale: scale)
                    if lineX + lineW >= gutterWidth && lineX <= viewport.viewportSize.width {
                        rects.append(
                            RectInstance(
                                origin: SIMD2<Float>(Float(lineX), Float(lineY)),
                                size: SIMD2<Float>(Float(lineW), Float(tabStrokeHeight)),
                                color: color,
                                flags: flags
                            )
                        )
                    }
                }
            }
        }
        return rects
    }

    internal static func leadingIndentColumns(_ line: String, tabWidth: Int) -> (columns: Int, isBlank: Bool) {
        var columns = 0
        for byte in line.utf8 {
            if byte == 0x20 {
                columns += 1
            } else if byte == 0x09 {
                let width = max(1, tabWidth)
                columns = ((columns / width) + 1) * width
            } else {
                return (columns, false)
            }
        }
        return (columns, true)
    }
}
