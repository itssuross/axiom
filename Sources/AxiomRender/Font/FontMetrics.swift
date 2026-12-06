import AxiomCore
import CoreGraphics
import CoreText
import Foundation

public struct FontMetrics: Sendable, Equatable, Hashable {
    public let fontFamily: String
    public let pointSize: CGFloat
    public let lineHeightMultiplier: CGFloat
    public let backingScaleFactor: CGFloat
    public let cellWidthPoints: CGFloat
    public let lineHeightPoints: CGFloat
    public let ascentPoints: CGFloat
    public let descentPoints: CGFloat
    public let cellWidthPixels: Int
    public let lineHeightPixels: Int

    public init(
        fontFamily: String = "SF Mono",
        pointSize: CGFloat = 13.0,
        lineHeightMultiplier: CGFloat = 1.35,
        backingScaleFactor: CGFloat = 2.0
    ) {
        let clampedPointSize = max(1.0, pointSize)
        let clampedMultiplier = max(1.0, lineHeightMultiplier)
        let scale = max(1.0, backingScaleFactor)
        let font = Self.resolveCTFont(family: fontFamily, pointSize: clampedPointSize)

        var character: UniChar = 0x004D
        var glyph: CGGlyph = 0
        let rawCellWidth: CGFloat
        if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) {
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
            rawCellWidth = advance.width
        } else {
            rawCellWidth = clampedPointSize * 0.6
        }

        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        let rawLineHeight = (ascent + descent + leading) * clampedMultiplier

        let cellWidthPx = max(1, Int(round(rawCellWidth * scale)))
        let lineHeightPx = max(1, Int(ceil(rawLineHeight * scale)))

        self.fontFamily = fontFamily
        self.pointSize = clampedPointSize
        self.lineHeightMultiplier = clampedMultiplier
        self.backingScaleFactor = scale
        self.cellWidthPixels = cellWidthPx
        self.cellWidthPoints = CGFloat(cellWidthPx) / scale
        self.lineHeightPixels = lineHeightPx
        self.lineHeightPoints = CGFloat(lineHeightPx) / scale
        self.ascentPoints = ascent
        self.descentPoints = descent
    }

    public init(config: AxiomConfig, backingScaleFactor: CGFloat = 2.0) {
        self.init(
            fontFamily: config.fontFamily,
            pointSize: CGFloat(config.fontSize),
            lineHeightMultiplier: CGFloat(config.lineHeightMultiplier),
            backingScaleFactor: backingScaleFactor
        )
    }

    public init(terminalConfig config: AxiomConfig, backingScaleFactor: CGFloat = 2.0) {
        self.init(
            fontFamily: config.terminalFontFamily ?? config.fontFamily,
            pointSize: CGFloat(config.terminalFontSize ?? config.fontSize),
            lineHeightMultiplier: CGFloat(config.lineHeightMultiplier),
            backingScaleFactor: backingScaleFactor
        )
    }

    public func makeCTFont(isBold: Bool = false, isItalic: Bool = false) -> CTFont {
        Self.resolveCTFont(
            family: fontFamily,
            pointSize: pointSize,
            isBold: isBold,
            isItalic: isItalic
        )
    }

    static func colorGlyphs(in line: CTLine) -> Bool {
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        return runs.contains { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let font = attributes[kCTFontAttributeName] else { return false }
            return CTFontGetSymbolicTraits(font as! CTFont).contains(.traitColorGlyphs)
        }
    }

    func advanceCells(points: Double, colorGlyph: Bool) -> Int {
        if colorGlyph || points > cellWidthPoints * 1.5 { return 2 }
        return points > 0 ? 1 : 0
    }

    internal static func resolveCTFont(
        family: String,
        pointSize: CGFloat,
        isBold: Bool = false,
        isItalic: Bool = false
    ) -> CTFont {
        let baseFont: CTFont
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if let matched = matchDescriptor(attribute: kCTFontFamilyNameAttribute, value: trimmed)
            ?? matchDescriptor(attribute: kCTFontNameAttribute, value: trimmed)
        {
            baseFont = CTFontCreateWithFontDescriptor(matched, pointSize, nil)
        } else if isSystemMonospacedAlias(trimmed),
            let systemMono = systemMonospacedFont(pointSize: pointSize)
        {
            baseFont = systemMono
        } else if let systemFixed = CTFontCreateUIFontForLanguage(.userFixedPitch, pointSize, nil) {
            baseFont = systemFixed
        } else {
            baseFont = CTFontCreateWithName("Menlo" as CFString, pointSize, nil)
        }

        if isBold && isItalic {
            if let both = CTFontCreateCopyWithSymbolicTraits(
                baseFont, pointSize, nil, [.boldTrait, .italicTrait], [.boldTrait, .italicTrait]
            ) {
                return both
            }
            if let bold = CTFontCreateCopyWithSymbolicTraits(
                baseFont, pointSize, nil, .boldTrait, .boldTrait
            ) {
                return bold
            }
            if let italic = CTFontCreateCopyWithSymbolicTraits(
                baseFont, pointSize, nil, .italicTrait, .italicTrait
            ) {
                return italic
            }
            return baseFont
        }

        var traits: CTFontSymbolicTraits = []
        if isBold { traits.insert(.boldTrait) }
        if isItalic { traits.insert(.italicTrait) }
        guard !traits.isEmpty,
            let styled = CTFontCreateCopyWithSymbolicTraits(baseFont, pointSize, nil, traits, traits)
        else {
            return baseFont
        }
        return styled
    }

    private static func isSystemMonospacedAlias(_ family: String) -> Bool {
        switch family.lowercased() {
        case "", "sf mono", "sfmono", "sf-mono", ".applesystemuifontmonospaced":
            return true
        default:
            return false
        }
    }

    private static func systemMonospacedFont(pointSize: CGFloat) -> CTFont? {
        guard let systemFont = CTFontCreateUIFontForLanguage(.system, pointSize, nil) else {
            return nil
        }
        return CTFontCreateCopyWithSymbolicTraits(
            systemFont,
            pointSize,
            nil,
            .monoSpaceTrait,
            .monoSpaceTrait
        )
    }

    private static func matchDescriptor(attribute: CFString, value: String) -> CTFontDescriptor? {
        guard !value.isEmpty else {
            return nil
        }
        let attributes = [attribute: value] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes)
        return CTFontDescriptorCreateMatchingFontDescriptor(descriptor, nil)
    }
}
