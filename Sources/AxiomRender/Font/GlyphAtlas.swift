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
    private nonisolated static let padding = 1
    private nonisolated static let uploadRingSlots = 3
    private static let bgraBitmapInfo: UInt32 =
        CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    public var texture: MTLTexture { arrayTexture }
    public var pageCount: Int { arrayTexture.arrayLength }
    private(set) var arrayTexture: MTLTexture
    private var atlasReads: [ObjectIdentifier: MTLCommandBuffer] = [:]

    private struct SliceState {
        var cursorX: Int = GlyphAtlas.padding
        var cursorY: Int = GlyphAtlas.padding
        var shelfHeight: Int = 0
        var lastUsedFrame: UInt64 = 0
    }

    private enum PendingOperation {
        case copySlices(source: MTLTexture, destination: MTLTexture, sliceCount: Int, width: Int, height: Int)
        case clearSlice(texture: MTLTexture, slice: Int, width: Int, height: Int)
        case upload(
            texture: MTLTexture,
            slice: Int,
            x: Int,
            y: Int,
            width: Int,
            height: Int,
            bytesPerRow: Int,
            pixels: [UInt8]
        )
    }

    private var pendingOperations: [PendingOperation] = []
    private var uploadBuffers: [MTLBuffer?] = Array(repeating: nil, count: GlyphAtlas.uploadRingSlots)
    private var uploadSlotCommands: [MTLCommandBuffer?] = Array(repeating: nil, count: GlyphAtlas.uploadRingSlots)
    private var uploadSlotCursor: Int = 0
    private var deferredUploadDepth: Int = 0

    internal private(set) var gpuBlitCopyCount: Int = 0
    internal private(set) var gpuBlitUploadCount: Int = 0
    internal private(set) var evictionCount: Int = 0
    internal private(set) var atlasGeneration: UInt64 = 0
    internal private(set) var growthGeneration: UInt64 = 0
    internal private(set) var lastGrowthUVScale: SIMD2<Float> = SIMD2<Float>(1, 1)
    internal var pendingOperationCount: Int { pendingOperations.count }

    private var evictionLogBase: Int = 0
    private var evictionLog: [Int] = []

    internal func evictedSlices(since previousEvictionCount: Int) -> ArraySlice<Int> {
        let start = max(0, previousEvictionCount - evictionLogBase)
        guard start < evictionLog.count else { return [] }
        return evictionLog[start...]
    }

    internal func markSliceUsed(_ slice: Int) {
        guard sliceStates.indices.contains(slice) else { return }
        sliceStates[slice].lastUsedFrame = currentFrameIndex
    }

    internal func uvScale(fromWidth previousWidth: Int, height previousHeight: Int) -> SIMD2<Float> {
        SIMD2<Float>(
            Float(previousWidth) / Float(arrayTexture.width),
            Float(previousHeight) / Float(arrayTexture.height)
        )
    }

    public private(set) var metrics: FontMetrics

    public var cachedGlyphCount: Int {
        cache.count
    }

    private let device: MTLDevice
    private let initialDimension: Int
    private let maxDimension: Int
    public let maxPages: Int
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
    private var sliceStates: [SliceState] = [SliceState()]
    private var activeSlice: Int = 0
    private var currentFrameIndex: UInt64 = 1

    public init(
        device: MTLDevice,
        metrics: FontMetrics,
        initialDimension: Int = 1024,
        maxDimension: Int = 4096,
        maxPages: Int = 4,
        prewarmASCII: Bool = false
    ) {
        let clampedInitial = max(64, initialDimension)
        let clampedMax = max(clampedInitial, maxDimension)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        self.device = device
        self.metrics = metrics
        self.initialDimension = clampedInitial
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
        self.arrayTexture = Self.makeArrayTexture(device: device, dimension: clampedInitial, arrayLength: 1)
        self.sliceStates = [SliceState(lastUsedFrame: 1)]
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)

        if prewarmASCII {
            self.prewarmASCII()
        }
    }

    public func prewarmASCII() {
        let styles: [(Bool, Bool)] = [(false, false), (true, false), (false, true)]
        for (isBold, isItalic) in styles {
            for scalarValue in 0x20...0x7E {
                guard let scalar = Unicode.Scalar(scalarValue) else { continue }
                _ = rasterizedGlyph(for: GlyphKey(text: String(scalar), isBold: isBold, isItalic: isItalic))
            }
        }
    }

    func beginFrame() {
        pruneCompletedReads()
        currentFrameIndex &+= 1
        evictionLogBase = evictionCount
        evictionLog.removeAll(keepingCapacity: true)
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

        var clearStripBytes = 0
        var totalUploadBytes = 0
        for operation in pendingOperations {
            switch operation {
            case .copySlices:
                break
            case .clearSlice(_, _, let width, let height):
                let bytesPerRow = width * 4
                let stripRows = Self.clearStripRows(bytesPerRow: bytesPerRow, height: height)
                clearStripBytes = max(clearStripBytes, bytesPerRow * stripRows)
            case .upload(_, _, _, _, _, _, _, let pixels):
                totalUploadBytes += pixels.count
            }
        }

        let totalStagingBytes = clearStripBytes + totalUploadBytes
        let stagingBuffer: MTLBuffer?
        if totalStagingBytes > 0 {
            stagingBuffer = acquireUploadBuffer(byteCount: totalStagingBytes, for: commandBuffer)
            if clearStripBytes > 0, let stagingBuffer {
                memset(stagingBuffer.contents(), 0, clearStripBytes)
            }
        } else {
            stagingBuffer = nil
        }

        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            return
        }

        var stagingOffset = clearStripBytes
        for operation in pendingOperations {
            switch operation {
            case .copySlices(let source, let destination, let sliceCount, let width, let height):
                let safeSlices = min(sliceCount, min(source.arrayLength, destination.arrayLength))
                for slice in 0..<safeSlices {
                    blit.copy(
                        from: source,
                        sourceSlice: slice,
                        sourceLevel: 0,
                        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                        sourceSize: MTLSize(width: width, height: height, depth: 1),
                        to: destination,
                        destinationSlice: slice,
                        destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                    )
                }
                gpuBlitCopyCount += 1

            case .clearSlice(let destination, let slice, let width, let height):
                guard let stagingBuffer, slice < destination.arrayLength else { continue }
                let bytesPerRow = width * 4
                let stripRows = Self.clearStripRows(bytesPerRow: bytesPerRow, height: height)
                var row = 0
                while row < height {
                    let rows = min(stripRows, height - row)
                    blit.copy(
                        from: stagingBuffer,
                        sourceOffset: 0,
                        sourceBytesPerRow: bytesPerRow,
                        sourceBytesPerImage: bytesPerRow * rows,
                        sourceSize: MTLSize(width: width, height: rows, depth: 1),
                        to: destination,
                        destinationSlice: slice,
                        destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: 0, y: row, z: 0)
                    )
                    row += rows
                }
                gpuBlitUploadCount += 1

            case .upload(let destination, let slice, let x, let y, let width, let height, let bytesPerRow, let pixels):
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
                    destinationSlice: slice,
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

    private func acquireUploadBuffer(byteCount: Int, for commandBuffer: MTLCommandBuffer) -> MTLBuffer? {
        for offset in 0..<Self.uploadRingSlots {
            let slot = (uploadSlotCursor + offset) % Self.uploadRingSlots
            if let previous = uploadSlotCommands[slot],
               previous.status != .completed && previous.status != .error
            {
                continue
            }
            if uploadBuffers[slot] == nil || (uploadBuffers[slot]?.length ?? 0) < byteCount {
                let capacity = max(65_536, Self.nextPowerOfTwo(byteCount))
                uploadBuffers[slot] = device.makeBuffer(length: capacity, options: .storageModeShared)
            }
            uploadSlotCommands[slot] = commandBuffer
            uploadSlotCursor = (slot + 1) % Self.uploadRingSlots
            return uploadBuffers[slot]
        }

        let capacity = max(65_536, Self.nextPowerOfTwo(byteCount))
        return device.makeBuffer(length: capacity, options: .storageModeShared)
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
        arrayTexture = Self.makeArrayTexture(device: device, dimension: dimension, arrayLength: 1)
        atlasReads.removeAll(keepingCapacity: true)
        pendingOperations.removeAll(keepingCapacity: true)
        cache.removeAll(keepingCapacity: true)
        shapedClusterCache.removeAll(keepingCapacity: true)
        unshapedKeys.removeAll(keepingCapacity: true)
        sliceStates = [SliceState(lastUsedFrame: currentFrameIndex)]
        activeSlice = 0
        evictionLogBase = evictionCount
        evictionLog.removeAll(keepingCapacity: true)
        atlasGeneration &+= 1
    }

    public func glyph(for key: GlyphKey) -> GlyphEntry {
        rasterizedGlyph(for: key).entry
    }

    func rasterizedGlyph(for key: GlyphKey) -> (entry: GlyphEntry, page: Int) {
        let atlasKey = AtlasKey.glyph(key)
        if let cached = cache[atlasKey] {
            if sliceStates.indices.contains(cached.page) {
                sliceStates[cached.page].lastUsedFrame = currentFrameIndex
            }
            return (cached.entry, cached.page)
        }

        let (entry, page) = rasterize(line(for: key, ligatures: nil), text: key.text)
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
        if let cached = cache[atlasKey] {
            if sliceStates.indices.contains(cached.page) {
                sliceStates[cached.page].lastUsedFrame = currentFrameIndex
            }
            return cached
        }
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
            let (entry, page) = rasterize(shaped, text: key.text)
            if entry.pixelWidth > 0 {
                let result = (entry: entry, page: page, advance: CGFloat(advance))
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

    private func rasterize(_ line: CTLine, text: String) -> (entry: GlyphEntry, page: Int) {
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
                return (empty, activeSlice)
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
            return (
                GlyphEntry(
                    uvMin: .zero, uvMax: .zero, pixelWidth: 0, pixelHeight: 0,
                    bearingX: 0, bearingY: 0, advanceCells: advanceCells
                ),
                activeSlice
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
                    texture: arrayTexture,
                    slice: slot.slice,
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
                arrayTexture.replace(
                    region: MTLRegionMake2D(slot.x, slot.y, pixelWidth, pixelHeight),
                    mipmapLevel: 0,
                    slice: slot.slice,
                    withBytes: baseAddress,
                    bytesPerRow: bytesPerRow,
                    bytesPerImage: bytesPerRow * pixelHeight
                )
            }
        }

        let invWidth = 1.0 / Float(arrayTexture.width)
        let invHeight = 1.0 / Float(arrayTexture.height)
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
        return (entry, slot.slice)
    }

    public func reset(metrics: FontMetrics) {
        self.metrics = metrics
        self.regularFont = metrics.makeCTFont(isBold: false, isItalic: false)
        self.boldFont = metrics.makeCTFont(isBold: true, isItalic: false)
        self.italicFont = metrics.makeCTFont(isBold: false, isItalic: true)
        self.boldItalicFont = metrics.makeCTFont(isBold: true, isItalic: true)
        clearAtlas(dimension: initialDimension)
    }

    private func fontForStyle(isBold: Bool, isItalic: Bool) -> CTFont {
        switch (isBold, isItalic) {
        case (false, false): regularFont
        case (true, false): boldFont
        case (false, true): italicFont
        case (true, true): boldItalicFont
        }
    }

    private func allocateSlot(width: Int, height: Int) -> (slice: Int, x: Int, y: Int) {
        let initialWidth = arrayTexture.width
        let initialHeight = arrayTexture.height
        while true {
            var state = sliceStates[activeSlice]
            if state.cursorX + width + Self.padding > arrayTexture.width {
                state.cursorX = Self.padding
                state.cursorY += state.shelfHeight + Self.padding
                state.shelfHeight = 0
            }

            if state.cursorY + height + Self.padding <= arrayTexture.height
                && state.cursorX + width + Self.padding <= arrayTexture.width
            {
                let originX = state.cursorX
                let originY = state.cursorY
                state.cursorX += width + Self.padding
                state.shelfHeight = max(state.shelfHeight, height)
                state.lastUsedFrame = currentFrameIndex
                sliceStates[activeSlice] = state
                if arrayTexture.width != initialWidth || arrayTexture.height != initialHeight {
                    lastGrowthUVScale = uvScale(fromWidth: initialWidth, height: initialHeight)
                }
                return (slice: activeSlice, x: originX, y: originY)
            }

            sliceStates[activeSlice] = state

            if arrayTexture.width < maxDimension {
                growAtlasDimension()
            } else if arrayTexture.arrayLength < maxPages {
                appendAtlasSlice()
            } else {
                evictLeastRecentlyUsedSlice()
            }
        }
    }

    private func growAtlasDimension() {
        let oldTexture = arrayTexture
        let oldWidth = oldTexture.width
        let oldHeight = oldTexture.height
        let oldSliceCount = oldTexture.arrayLength
        let newDimension = min(maxDimension, oldWidth * 2)
        let newTexture = Self.makeArrayTexture(device: device, dimension: newDimension, arrayLength: oldSliceCount)

        copyExistingSlices(from: oldTexture, to: newTexture, sliceCount: oldSliceCount, width: oldWidth, height: oldHeight)

        let scaleX = Float(oldWidth) / Float(newDimension)
        let scaleY = Float(oldHeight) / Float(newDimension)
        let uvScale = SIMD2<Float>(scaleX, scaleY)
        for (key, cached) in cache {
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

        arrayTexture = newTexture
        lastGrowthUVScale = uvScale
        growthGeneration &+= 1
        atlasGeneration &+= 1
    }

    private func appendAtlasSlice() {
        let oldTexture = arrayTexture
        let oldSliceCount = oldTexture.arrayLength
        let newSliceCount = oldSliceCount + 1
        let dimension = oldTexture.width
        let newTexture = Self.makeArrayTexture(device: device, dimension: dimension, arrayLength: newSliceCount)

        copyExistingSlices(
            from: oldTexture,
            to: newTexture,
            sliceCount: oldSliceCount,
            width: dimension,
            height: dimension
        )

        arrayTexture = newTexture
        sliceStates.append(SliceState(lastUsedFrame: currentFrameIndex))
        activeSlice = newSliceCount - 1
        atlasGeneration &+= 1
    }

    private func evictLeastRecentlyUsedSlice() {
        var victim = 0
        var oldestFrame = UInt64.max
        for index in sliceStates.indices {
            let used = sliceStates[index].lastUsedFrame
            if used < oldestFrame || (used == oldestFrame && index != activeSlice && victim == activeSlice) {
                oldestFrame = used
                victim = index
            }
        }

        cache = cache.filter { $0.value.page != victim }
        sliceStates[victim] = SliceState(lastUsedFrame: currentFrameIndex)
        activeSlice = victim
        clearSlice(victim)
        evictionLog.append(victim)
        evictionCount += 1
        atlasGeneration &+= 1
    }

    private func clearSlice(_ slice: Int) {
        let width = arrayTexture.width
        let height = arrayTexture.height
        if shouldDeferGPUWrites {
            pendingOperations.append(
                .clearSlice(texture: arrayTexture, slice: slice, width: width, height: height)
            )
            return
        }

        let bytesPerRow = width * 4
        let stripRows = Self.clearStripRows(bytesPerRow: bytesPerRow, height: height)
        let zeros = [UInt8](repeating: 0, count: bytesPerRow * stripRows)
        zeros.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var row = 0
            while row < height {
                let rows = min(stripRows, height - row)
                arrayTexture.replace(
                    region: MTLRegionMake2D(0, row, width, rows),
                    mipmapLevel: 0,
                    slice: slice,
                    withBytes: baseAddress,
                    bytesPerRow: bytesPerRow,
                    bytesPerImage: bytesPerRow * rows
                )
                row += rows
            }
        }
    }

    private static func clearStripRows(bytesPerRow: Int, height: Int) -> Int {
        guard bytesPerRow > 0 else { return height }
        let maxStripBytes = 256 * 1024
        return min(height, max(1, maxStripBytes / bytesPerRow))
    }

    private func copyExistingSlices(
        from source: MTLTexture,
        to destination: MTLTexture,
        sliceCount: Int,
        width: Int,
        height: Int
    ) {
        if shouldDeferGPUWrites {
            pendingOperations.append(
                .copySlices(
                    source: source,
                    destination: destination,
                    sliceCount: sliceCount,
                    width: width,
                    height: height
                )
            )
        } else {
            let bytesPerRow = width * 4
            let bytesPerImage = bytesPerRow * height
            var staging = [UInt8](repeating: 0, count: bytesPerImage)
            staging.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                for slice in 0..<sliceCount {
                    source.getBytes(
                        baseAddress,
                        bytesPerRow: bytesPerRow,
                        bytesPerImage: bytesPerImage,
                        from: MTLRegionMake2D(0, 0, width, height),
                        mipmapLevel: 0,
                        slice: slice
                    )
                    destination.replace(
                        region: MTLRegionMake2D(0, 0, width, height),
                        mipmapLevel: 0,
                        slice: slice,
                        withBytes: baseAddress,
                        bytesPerRow: bytesPerRow,
                        bytesPerImage: bytesPerImage
                    )
                }
            }
        }
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var result = 1
        while result < value {
            result <<= 1
        }
        return result
    }

    private static func makeArrayTexture(device: MTLDevice, dimension: Int, arrayLength: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DArray
        descriptor.pixelFormat = .bgra8Unorm
        descriptor.width = dimension
        descriptor.height = dimension
        descriptor.arrayLength = max(1, arrayLength)
        descriptor.mipmapLevelCount = 1
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            fatalError("Failed to allocate Metal 2D-array glyph atlas texture (\(dimension)x\(dimension)x\(arrayLength))")
        }
        return texture
    }
}
