import CoreGraphics
import CoreText
import Foundation
import Metal
import simd

public struct GlyphKey: Sendable, Hashable {
    public let text: String
    public let isBold: Bool
    public let isItalic: Bool

    public init(text: String, isBold: Bool = false, isItalic: Bool = false) {
        self.text = text
        self.isBold = isBold
        self.isItalic = isItalic
    }
}

public struct GlyphEntry: Sendable, Equatable {
    public let uvMin: SIMD2<Float>
    public let uvMax: SIMD2<Float>
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let bearingX: Int
    public let bearingY: Int
    public let advanceCells: Int

    public init(
        uvMin: SIMD2<Float>,
        uvMax: SIMD2<Float>,
        pixelWidth: Int,
        pixelHeight: Int,
        bearingX: Int,
        bearingY: Int,
        advanceCells: Int
    ) {
        self.uvMin = uvMin
        self.uvMax = uvMax
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.bearingX = bearingX
        self.bearingY = bearingY
        self.advanceCells = advanceCells
    }
}

@MainActor
public final class GlyphAtlas {
    private static let padding = 1
    private static let bgraBitmapInfo: UInt32 =
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    public private(set) var texture: MTLTexture
    public private(set) var metrics: FontMetrics

    public var cachedGlyphCount: Int {
        cache.count
    }

    private let device: MTLDevice
    private let maxDimension: Int
    private let colorSpace: CGColorSpace
    private let whiteColor: CGColor
    private let measureContext: CGContext?

    private var regularFont: CTFont
    private var boldFont: CTFont
    private var italicFont: CTFont
    private var boldItalicFont: CTFont

    private var cache: [GlyphKey: GlyphEntry] = [:]
    private var cursorX: Int = GlyphAtlas.padding
    private var cursorY: Int = GlyphAtlas.padding
    private var shelfHeight: Int = 0

    public init(
        device: MTLDevice,
        metrics: FontMetrics,
        initialDimension: Int = 1024,
        maxDimension: Int = 4096
    ) {
        let clampedInitial = max(64, initialDimension)
        let clampedMax = max(clampedInitial, maxDimension)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        self.device = device
        self.metrics = metrics
        self.maxDimension = clampedMax
        self.colorSpace = colorSpace
        self.whiteColor = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])
            ?? CGColor(gray: 1.0, alpha: 1.0)
        self.measureContext = CGContext(
            data: nil,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: Self.bgraBitmapInfo
        )
        self.texture = Self.makeTexture(device: device, dimension: clampedInitial)
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)
    }

    public func glyph(for key: GlyphKey) -> GlyphEntry {
        if let cached = cache[key] {
            return cached
        }

        let font = fontForStyle(isBold: key.isBold, isItalic: key.isItalic)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: whiteColor,
        ]
        guard let attributed = CFAttributedStringCreate(
            nil,
            key.text as CFString,
            attributes as CFDictionary
        ) else {
            let empty = GlyphEntry(
                uvMin: .zero,
                uvMax: .zero,
                pixelWidth: 0,
                pixelHeight: 0,
                bearingX: 0,
                bearingY: 0,
                advanceCells: 1
            )
            cache[key] = empty
            return empty
        }

        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let advancePoints = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let advanceCells = advancePoints > metrics.cellWidthPoints * 1.5 ? 2 : 1

        var bounds = CTLineGetImageBounds(line, measureContext)
        if bounds.isNull || bounds.isEmpty {
            let isWhitespace = key.text.isEmpty
                || key.text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
            if isWhitespace {
                let empty = GlyphEntry(
                    uvMin: .zero,
                    uvMax: .zero,
                    pixelWidth: 0,
                    pixelHeight: 0,
                    bearingX: 0,
                    bearingY: 0,
                    advanceCells: advanceCells
                )
                cache[key] = empty
                return empty
            }
            bounds = CGRect(
                x: 0,
                y: -descent,
                width: max(1.0, advancePoints),
                height: max(1.0, ascent + descent)
            )
        }

        let scale = metrics.backingScaleFactor
        let minX = Int(floor(bounds.minX * scale)) - 1
        let minY = Int(floor(bounds.minY * scale)) - 1
        let maxX = Int(ceil(bounds.maxX * scale)) + 1
        let maxY = Int(ceil(bounds.maxY * scale)) + 1
        let pixelWidth = max(1, maxX - minX)
        let pixelHeight = max(1, maxY - minY)

        // CoreText draws Y-up into CGContext, so bitmap row 0 holds the top of the glyph (maxY above baseline),
        // aligning directly with Metal's top-down UV origin (v = 0 at top) with bearingY = maxY.
        let bytesPerRow = pixelWidth * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * pixelHeight)
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                let context = CGContext(
                    data: baseAddress,
                    width: pixelWidth,
                    height: pixelHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: Self.bgraBitmapInfo
                )
            else {
                return
            }
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            context.setAllowsFontSmoothing(true)
            context.setShouldSmoothFonts(true)
            context.scaleBy(x: scale, y: scale)
            context.textPosition = CGPoint(
                x: -CGFloat(minX) / scale,
                y: -CGFloat(minY) / scale
            )
            CTLineDraw(line, context)
        }

        let slot = allocateSlot(width: pixelWidth, height: pixelHeight)
        pixels.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(slot.x, slot.y, pixelWidth, pixelHeight),
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: bytesPerRow
            )
        }

        let invWidth = 1.0 / Float(texture.width)
        let invHeight = 1.0 / Float(texture.height)
        let entry = GlyphEntry(
            uvMin: SIMD2<Float>(Float(slot.x) * invWidth, Float(slot.y) * invHeight),
            uvMax: SIMD2<Float>(
                Float(slot.x + pixelWidth) * invWidth,
                Float(slot.y + pixelHeight) * invHeight
            ),
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            bearingX: minX,
            bearingY: maxY,
            advanceCells: advanceCells
        )
        cache[key] = entry
        return entry
    }

    public func reset(metrics: FontMetrics) {
        self.metrics = metrics
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)
        cache.removeAll(keepingCapacity: true)
        cursorX = Self.padding
        cursorY = Self.padding
        shelfHeight = 0
    }

    private func fontForStyle(isBold: Bool, isItalic: Bool) -> CTFont {
        switch (isBold, isItalic) {
        case (false, false): regularFont
        case (true, false): boldFont
        case (false, true): italicFont
        case (true, true): boldItalicFont
        }
    }

    private func allocateSlot(width: Int, height: Int) -> (x: Int, y: Int) {
        while true {
            if cursorX + width + Self.padding > texture.width {
                cursorX = Self.padding
                cursorY += shelfHeight + Self.padding
                shelfHeight = 0
            }

            if cursorY + height + Self.padding <= texture.height
                && cursorX + width + Self.padding <= texture.width
            {
                let origin = (x: cursorX, y: cursorY)
                cursorX += width + Self.padding
                shelfHeight = max(shelfHeight, height)
                return origin
            }

            if texture.width < maxDimension {
                growAtlas()
            } else {
                cache.removeAll(keepingCapacity: true)
                cursorX = Self.padding
                cursorY = Self.padding
                shelfHeight = 0
                let origin = (x: cursorX, y: cursorY)
                cursorX += width + Self.padding
                shelfHeight = max(shelfHeight, height)
                return origin
            }
        }
    }

    private func growAtlas() {
        let oldWidth = texture.width
        let oldHeight = texture.height
        let newDimension = min(maxDimension, oldWidth * 2)
        let newTexture = Self.makeTexture(device: device, dimension: newDimension)

        let bytesPerRow = oldWidth * 4
        var staging = [UInt8](repeating: 0, count: bytesPerRow * oldHeight)
        staging.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            texture.getBytes(
                baseAddress,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, oldWidth, oldHeight),
                mipmapLevel: 0
            )
            newTexture.replace(
                region: MTLRegionMake2D(0, 0, oldWidth, oldHeight),
                mipmapLevel: 0,
                withBytes: baseAddress,
                bytesPerRow: bytesPerRow
            )
        }

        let scaleX = Float(oldWidth) / Float(newDimension)
        let scaleY = Float(oldHeight) / Float(newDimension)
        let uvScale = SIMD2<Float>(scaleX, scaleY)
        for (key, entry) in cache {
            cache[key] = GlyphEntry(
                uvMin: entry.uvMin * uvScale,
                uvMax: entry.uvMax * uvScale,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                bearingX: entry.bearingX,
                bearingY: entry.bearingY,
                advanceCells: entry.advanceCells
            )
        }

        texture = newTexture
    }

    private static func makeTexture(device: MTLDevice, dimension: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: dimension,
            height: dimension,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            fatalError("Failed to allocate Metal glyph atlas texture (\(dimension)x\(dimension))")
        }
        return texture
    }
}
