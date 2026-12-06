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
    public let isColorGlyph: Bool

    public init(
        uvMin: SIMD2<Float>,
        uvMax: SIMD2<Float>,
        pixelWidth: Int,
        pixelHeight: Int,
        bearingX: Int,
        bearingY: Int,
        advanceCells: Int,
        isColorGlyph: Bool = false
    ) {
        self.uvMin = uvMin
        self.uvMax = uvMax
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.bearingX = bearingX
        self.bearingY = bearingY
        self.advanceCells = advanceCells
        self.isColorGlyph = isColorGlyph
    }
}

@MainActor
public final class GlyphAtlas {
    private static let padding = 1
    private static let bgraBitmapInfo: UInt32 =
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    public var texture: MTLTexture { textures[textures.count - 1] }
    private(set) var textures: [MTLTexture]
    private var atlasReads: [ObjectIdentifier: MTLCommandBuffer] = [:]

    private enum PendingOperation {
        case copy(source: MTLTexture, destination: MTLTexture, width: Int, height: Int)
        case upload(texture: MTLTexture, x: Int, y: Int, width: Int, height: Int, bytesPerRow: Int, pixels: [UInt8])
    }

    private var pendingOperations: [PendingOperation] = []
    private var deferredUploadDepth: Int = 0
    internal private(set) var gpuBlitCopyCount: Int = 0
    internal private(set) var gpuBlitUploadCount: Int = 0
    internal private(set) var atlasGeneration: UInt64 = 0
    internal private(set) var growthGeneration: UInt64 = 0
    internal private(set) var lastGrownPage: Int = 0
    internal private(set) var lastGrowthUVScale: SIMD2<Float> = SIMD2<Float>(1, 1)
    internal var pendingOperationCount: Int { pendingOperations.count }

    public private(set) var metrics: FontMetrics

    public var cachedGlyphCount: Int {
        cache.count
    }

    private let device: MTLDevice
    private let maxDimension: Int
    private let maxPages: Int
    private let colorSpace: CGColorSpace
    private let whiteColor: CGColor
    private let measureContext: CGContext?

    private var regularFont: CTFont
    private var boldFont: CTFont
    private var italicFont: CTFont
    private var boldItalicFont: CTFont

    private enum AtlasKey: Hashable {
        case glyph(GlyphKey)
        case shapedRun(GlyphKey)
    }

    struct ShapedCluster: Equatable {
        let columnOffset: Int
        let cellCount: Int
        let text: String
        let isLigature: Bool
    }

    private var cache: [AtlasKey: (entry: GlyphEntry, page: Int, advance: CGFloat)] = [:]
    private var shapedClusterCache: [GlyphKey: [ShapedCluster]] = [:]
    private var unshapedKeys: Set<GlyphKey> = []
    private var cursorX: Int = GlyphAtlas.padding
    private var cursorY: Int = GlyphAtlas.padding
    private var shelfHeight: Int = 0

    public init(
        device: MTLDevice,
        metrics: FontMetrics,
        initialDimension: Int = 1024,
        maxDimension: Int = 4096,
        maxPages: Int = 4
    ) {
        let clampedInitial = max(64, initialDimension)
        let clampedMax = max(clampedInitial, maxDimension)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        self.device = device
        self.metrics = metrics
        self.maxDimension = clampedMax
        self.maxPages = max(1, maxPages)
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
        self.textures = [Self.makeTexture(device: device, dimension: clampedInitial)]
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)
    }

    func beginFrame() {
        pruneCompletedReads()
        if textures.count > maxPages {
            clearAtlas(dimension: maxDimension)
        }
    }

    func beginDeferredUploads() {
        deferredUploadDepth += 1
    }

    func endDeferredUploads() {
        deferredUploadDepth = max(0, deferredUploadDepth - 1)
    }

    func recordRead(_ commandBuffer: MTLCommandBuffer) {
        atlasReads[ObjectIdentifier(commandBuffer.commandQueue)] = commandBuffer
    }

    func encodePendingOperations(to commandBuffer: MTLCommandBuffer) {
        guard !pendingOperations.isEmpty else { return }

        var totalStagingBytes = 0
        for operation in pendingOperations {
            if case .upload(_, _, _, _, _, _, let pixels) = operation {
                totalStagingBytes += pixels.count
            }
        }

        let stagingBuffer: MTLBuffer?
        if totalStagingBytes > 0 {
            stagingBuffer = device.makeBuffer(length: totalStagingBytes, options: .storageModeShared)
        } else {
            stagingBuffer = nil
        }

        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            return
        }

        var stagingOffset = 0
        for operation in pendingOperations {
            switch operation {
            case .copy(let source, let destination, let width, let height):
                blit.copy(
                    from: source,
                    sourceSlice: 0,
                    sourceLevel: 0,
                    sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                    sourceSize: MTLSize(width: width, height: height, depth: 1),
                    to: destination,
                    destinationSlice: 0,
                    destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                )
                gpuBlitCopyCount += 1

            case .upload(let destination, let x, let y, let width, let height, let bytesPerRow, let pixels):
                guard let stagingBuffer else { continue }
                pixels.withUnsafeBytes { rawBuffer in
                    guard let baseAddress = rawBuffer.baseAddress else { return }
                    stagingBuffer.contents()
                        .advanced(by: stagingOffset)
                        .copyMemory(from: baseAddress, byteCount: rawBuffer.count)
                }
                blit.copy(
                    from: stagingBuffer,
                    sourceOffset: stagingOffset,
                    sourceBytesPerRow: bytesPerRow,
                    sourceBytesPerImage: bytesPerRow * height,
                    sourceSize: MTLSize(width: width, height: height, depth: 1),
                    to: destination,
                    destinationSlice: 0,
                    destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: x, y: y, z: 0)
                )
                stagingOffset += pixels.count
                gpuBlitUploadCount += 1
            }
        }

        blit.endEncoding()
        pendingOperations.removeAll(keepingCapacity: true)
    }

    private func pruneCompletedReads() {
        atlasReads = atlasReads.filter { _, commandBuffer in
            commandBuffer.status != .completed && commandBuffer.status != .error
        }
    }

    private var hasInFlightReads: Bool {
        atlasReads.values.contains { commandBuffer in
            commandBuffer.status != .completed && commandBuffer.status != .error
        }
    }

    private var shouldDeferGPUWrites: Bool {
        deferredUploadDepth > 0 || !pendingOperations.isEmpty || hasInFlightReads
    }

    private func clearAtlas(dimension: Int) {
        textures = [Self.makeTexture(device: device, dimension: dimension)]
        atlasReads.removeAll(keepingCapacity: true)
        pendingOperations.removeAll(keepingCapacity: true)
        cache.removeAll(keepingCapacity: true)
        shapedClusterCache.removeAll(keepingCapacity: true)
        unshapedKeys.removeAll(keepingCapacity: true)
        atlasGeneration &+= 1
        resetShelf()
    }

    private func resetShelf() {
        cursorX = Self.padding
        cursorY = Self.padding
        shelfHeight = 0
    }

    public func glyph(for key: GlyphKey) -> GlyphEntry {
        rasterizedGlyph(for: key).entry
    }

    func rasterizedGlyph(for key: GlyphKey) -> (entry: GlyphEntry, page: Int) {
        let atlasKey = AtlasKey.glyph(key)
        if let cached = cache[atlasKey] {
            return (cached.entry, cached.page)
        }

        let entry = rasterize(line(for: key, ligatures: nil), text: key.text)
        let page = textures.count - 1
        cache[atlasKey] = (entry, page, 0)
        return (entry, page)
    }

    func shapedClusters(for key: GlyphKey) -> [ShapedCluster]? {
        if let cached = shapedClusterCache[key] { return cached }
        guard !unshapedKeys.contains(key) else { return nil }

        let utf16 = Array(key.text.utf16)
        guard utf16.count > 1 else { return nil }
        let shaped = line(for: key, ligatures: 2)
        let font = fontForStyle(isBold: key.isBold, isItalic: key.isItalic)
        var nominal = [CGGlyph](repeating: 0, count: utf16.count)
        guard CTFontGetGlyphsForCharacters(font, utf16, &nominal, utf16.count) else {
            recordUnshaped(key)
            return nil
        }

        let runs = CTLineGetGlyphRuns(shaped) as! [CTRun]
        var glyphEntries: [(glyph: CGGlyph, index: Int)] = []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for i in 0..<count {
                glyphEntries.append((glyphs[i], indices[i]))
            }
        }

        guard !glyphEntries.isEmpty else {
            recordUnshaped(key)
            return nil
        }
        let substituted = glyphEntries.map(\.glyph)
        guard substituted != nominal else {
            recordUnshaped(key)
            return nil
        }

        var groups: [(startIndex: Int, glyphs: [CGGlyph])] = []
        for entry in glyphEntries {
            guard entry.index >= 0 && entry.index < utf16.count else {
                recordUnshaped(key)
                return nil
            }
            if let last = groups.last {
                if entry.index < last.startIndex {
                    recordUnshaped(key)
                    return nil
                }
                if entry.index == last.startIndex {
                    groups[groups.count - 1].glyphs.append(entry.glyph)
                } else {
                    groups.append((entry.index, [entry.glyph]))
                }
            } else {
                groups.append((entry.index, [entry.glyph]))
            }
        }

        guard let firstGroup = groups.first, firstGroup.startIndex == 0 else {
            recordUnshaped(key)
            return nil
        }

        let bytes = Array(key.text.utf8)
        guard bytes.count == utf16.count else {
            recordUnshaped(key)
            return nil
        }

        var clusters: [ShapedCluster] = []
        var pendingLigatureStart: Int?

        func flushPendingLigature(upTo end: Int) {
            guard let start = pendingLigatureStart else { return }
            let slice = String(decoding: bytes[start..<end], as: UTF8.self)
            clusters.append(
                ShapedCluster(
                    columnOffset: start,
                    cellCount: end - start,
                    text: slice,
                    isLigature: end - start > 1
                )
            )
            pendingLigatureStart = nil
        }

        for i in groups.indices {
            let start = groups[i].startIndex
            let end = i + 1 < groups.count ? groups[i + 1].startIndex : utf16.count
            let isPlain = (end - start == 1)
                && groups[i].glyphs.count == 1
                && groups[i].glyphs[0] == nominal[start]
            if isPlain {
                flushPendingLigature(upTo: start)
                let slice = String(decoding: bytes[start..<end], as: UTF8.self)
                clusters.append(
                    ShapedCluster(columnOffset: start, cellCount: 1, text: slice, isLigature: false)
                )
            } else if pendingLigatureStart == nil {
                pendingLigatureStart = start
            }
        }
        flushPendingLigature(upTo: utf16.count)

        guard clusters.contains(where: \.isLigature) else {
            recordUnshaped(key)
            return nil
        }

        if shapedClusterCache.count >= 4_096 {
            shapedClusterCache.removeAll(keepingCapacity: true)
        }
        shapedClusterCache[key] = clusters
        return clusters
    }

    func shapedGlyph(for key: GlyphKey) -> (entry: GlyphEntry, page: Int, advance: CGFloat)? {
        let atlasKey = AtlasKey.shapedRun(key)
        if let cached = cache[atlasKey] { return cached }
        guard !unshapedKeys.contains(key) else { return nil }

        let shaped = line(for: key, ligatures: 2)
        let advance = CTLineGetTypographicBounds(shaped, nil, nil, nil)
        let font = fontForStyle(isBold: key.isBold, isItalic: key.isItalic)
        let characters = Array(key.text.utf16)
        var nominal = [CGGlyph](repeating: 0, count: characters.count)
        let nominalAvailable = CTFontGetGlyphsForCharacters(font, characters, &nominal, characters.count)
        let runs = CTLineGetGlyphRuns(shaped) as! [CTRun]
        let substituted = runs.flatMap { run in
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            return glyphs
        }

        if advance > 0, nominalAvailable, nominal != substituted {
            let entry = rasterize(shaped, text: key.text)
            if entry.pixelWidth > 0 {
                let result = (entry: entry, page: textures.count - 1, advance: CGFloat(advance))
                cache[atlasKey] = result
                return result
            }
        }

        recordUnshaped(key)
        return nil
    }

    private func recordUnshaped(_ key: GlyphKey) {
        if unshapedKeys.count >= 4_096 {
            unshapedKeys.removeAll(keepingCapacity: true)
        }
        unshapedKeys.insert(key)
    }

    private func line(for key: GlyphKey, ligatures: Int?) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): fontForStyle(
                isBold: key.isBold, isItalic: key.isItalic
            ),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): whiteColor,
        ]
        if let ligatures {
            attributes[NSAttributedString.Key(kCTLigatureAttributeName as String)] = ligatures
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: key.text, attributes: attributes))
    }

    private func rasterize(_ line: CTLine, text: String) -> GlyphEntry {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let advancePoints = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let isColorGlyph = FontMetrics.colorGlyphs(in: line)
        let advanceCells = metrics.advanceCells(points: advancePoints, colorGlyph: isColorGlyph)

        var bounds = CTLineGetImageBounds(line, measureContext)
        if bounds.isNull || bounds.isEmpty {
            let isWhitespace = text.isEmpty
                || text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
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

        guard pixelWidth <= maxDimension - 2 * Self.padding,
              pixelHeight <= maxDimension - 2 * Self.padding else {
            return GlyphEntry(
                uvMin: .zero, uvMax: .zero, pixelWidth: 0, pixelHeight: 0,
                bearingX: 0, bearingY: 0, advanceCells: advanceCells
            )
        }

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
        if shouldDeferGPUWrites {
            pendingOperations.append(
                .upload(
                    texture: texture,
                    x: slot.x,
                    y: slot.y,
                    width: pixelWidth,
                    height: pixelHeight,
                    bytesPerRow: bytesPerRow,
                    pixels: pixels
                )
            )
        } else {
            pixels.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                texture.replace(
                    region: MTLRegionMake2D(slot.x, slot.y, pixelWidth, pixelHeight),
                    mipmapLevel: 0,
                    withBytes: baseAddress,
                    bytesPerRow: bytesPerRow
                )
            }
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
            advanceCells: advanceCells,
            isColorGlyph: isColorGlyph
        )
        return entry
    }

    public func reset(metrics: FontMetrics) {
        self.metrics = metrics
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)
        clearAtlas(dimension: texture.width)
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
                textures.append(Self.makeTexture(device: device, dimension: maxDimension))
                resetShelf()
            }
        }
    }

    private func growAtlas() {
        let oldTexture = texture
        let oldWidth = oldTexture.width
        let oldHeight = oldTexture.height
        let newDimension = min(maxDimension, oldWidth * 2)
        let newTexture = Self.makeTexture(device: device, dimension: newDimension)

        if shouldDeferGPUWrites {
            pendingOperations.append(
                .copy(
                    source: oldTexture,
                    destination: newTexture,
                    width: oldWidth,
                    height: oldHeight
                )
            )
        } else {
            let bytesPerRow = oldWidth * 4
            var staging = [UInt8](repeating: 0, count: bytesPerRow * oldHeight)
            staging.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                oldTexture.getBytes(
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
        }

        let scaleX = Float(oldWidth) / Float(newDimension)
        let scaleY = Float(oldHeight) / Float(newDimension)
        let uvScale = SIMD2<Float>(scaleX, scaleY)
        for (key, cached) in cache where cached.page == textures.count - 1 {
            let entry = cached.entry
            cache[key] = (GlyphEntry(
                uvMin: entry.uvMin * uvScale,
                uvMax: entry.uvMax * uvScale,
                pixelWidth: entry.pixelWidth,
                pixelHeight: entry.pixelHeight,
                bearingX: entry.bearingX,
                bearingY: entry.bearingY,
                advanceCells: entry.advanceCells,
                isColorGlyph: entry.isColorGlyph
            ), cached.page, cached.advance)
        }

        textures[textures.count - 1] = newTexture
        lastGrownPage = textures.count - 1
        lastGrowthUVScale = uvScale
        growthGeneration &+= 1
        atlasGeneration &+= 1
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
