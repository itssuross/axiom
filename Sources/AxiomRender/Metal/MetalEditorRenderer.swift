import AxiomCore
import AxiomFS
import AxiomLSP
import AxiomSyntax
import CoreGraphics
import Dispatch
import Foundation
import Metal
import QuartzCore
import simd

public enum MetalRendererError: Error, Sendable {
    case commandQueueUnavailable
    case shaderLibraryUnavailable
    case shaderFunctionMissing(String)
}

@MainActor
public final class MetalEditorRenderer {
    public let context: MetalRenderContext
    public var device: MTLDevice { context.device }
    public private(set) var atlas: GlyphAtlas

    private let usesSharedAtlas: Bool

    private static let ringBufferCount = 3

    private let inFlightSemaphore = DispatchSemaphore(value: MetalEditorRenderer.ringBufferCount)
    private let frameCache = EditorFrameCache()
    private var quadBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalEditorRenderer.ringBufferCount)
    private var caretBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalEditorRenderer.ringBufferCount)
    private var staticQuadsScratch: [QuadInstance] = []
    private var caretQuadsScratch: [QuadInstance] = []
    private var staticSlot: Int = 0
    private var caretSlot: Int = 0

    private struct QuadBatch {
        let range: Range<Int>
        let texture: MTLTexture
    }

    private struct CachedStaticFrame {
        let slot: Int
        let batches: [QuadBatch]
        let scrollOffsetY: Float
        let viewportSize: CGSize
        let atlasGeneration: UInt64
        let caretQuads: [QuadInstance]
    }

    private var cachedStaticFrame: CachedStaticFrame?

    public var canRenderCursorBlinkOnly: Bool {
        guard let cached = cachedStaticFrame else { return false }
        return cached.atlasGeneration == atlas.atlasGeneration
    }

    public private(set) var lastUploadedByteCount: Int = 0
    public private(set) var lastDrawCallCount: Int = 0
    public private(set) var lastPipelineSwitchCount: Int = 0
    public private(set) var lastReusedLineCount: Int = 0
    public private(set) var lastRebuiltLineCount: Int = 0
    public private(set) var lastGPUDurationSeconds: Double = 0
    public private(set) var lastFrameWasCursorBlinkFastPath: Bool = false

    public convenience init(device: MTLDevice, metrics: FontMetrics = FontMetrics()) throws {
        let context = try MetalRenderContext.shared(for: device)
        self.init(context: context, metrics: metrics)
    }

    public convenience init(device: MTLDevice, atlas: GlyphAtlas) throws {
        let context = try MetalRenderContext.shared(for: device)
        self.init(context: context, atlas: atlas)
    }

    public init(context: MetalRenderContext, metrics: FontMetrics = FontMetrics()) {
        self.context = context
        self.atlas = context.glyphAtlas(for: metrics)
        self.usesSharedAtlas = true
    }

    public init(context: MetalRenderContext, atlas: GlyphAtlas) {
        self.context = context
        self.atlas = atlas
        self.usesSharedAtlas = false
    }

    public func updateMetrics(_ metrics: FontMetrics) {
        guard atlas.metrics != metrics else { return }
        if usesSharedAtlas {
            atlas = context.glyphAtlas(for: metrics)
        } else {
            atlas.reset(metrics: metrics)
        }
        invalidateFrameCache()
    }

    public func invalidateFrameCache() {
        frameCache.invalidate()
        cachedStaticFrame = nil
    }

    public func render(
        document: TextDocument,
        viewport: EditorViewport,
        theme: EditorTheme,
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
        to drawable: CAMetalDrawable,
        presentationTimestamp: CFTimeInterval? = nil
    ) {
        atlas.beginDeferredUploads()
        let frames = frameCache.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: cursorVisible,
            syntaxTokens: syntaxTokens,
            diagnostics: diagnostics,
            diagnosticIndex: diagnosticIndex,
            gitLineStatuses: gitLineStatuses,
            searchMatchRanges: searchMatchRanges,
            activeSearchMatchRange: activeSearchMatchRange,
            bracketMatch: bracketMatch,
            fontLigatures: fontLigatures,
            syntaxFontStyles: syntaxFontStyles,
            showInlineDiagnostics: showInlineDiagnostics
        )
        atlas.endDeferredUploads()
        lastReusedLineCount = frameCache.lastReusedLineCount
        lastRebuiltLineCount = frameCache.lastRebuiltLineCount
        lastFrameWasCursorBlinkFastPath = false

        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
            return
        }

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeFrame(
            frames: frames,
            caretRects: frameCache.lastCaretRects,
            cursorVisible: cursorVisible,
            viewportSize: viewport.viewportSize,
            theme: theme,
            targetTexture: drawable.texture,
            commandBuffer: commandBuffer
        )
        guard encoded else {
            semaphore.signal()
            return
        }

        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        if let presentationTimestamp {
            commandBuffer.present(drawable, atTime: presentationTimestamp)
        } else {
            commandBuffer.present(drawable)
        }
        commandBuffer.commit()
        atlas.recordRead(commandBuffer)
    }

    @discardableResult
    public func renderCursorBlinkOnly(
        cursorVisible: Bool,
        viewportSize: CGSize,
        theme: EditorTheme,
        to drawable: CAMetalDrawable,
        presentationTimestamp: CFTimeInterval? = nil
    ) -> Bool {
        guard let cached = cachedStaticFrame,
              cached.atlasGeneration == atlas.atlasGeneration,
              cached.viewportSize == viewportSize,
              let commandBuffer = context.commandQueue.makeCommandBuffer()
        else {
            return false
        }

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeCursorBlinkFrame(
            cached: cached,
            cursorVisible: cursorVisible,
            theme: theme,
            targetTexture: drawable.texture,
            commandBuffer: commandBuffer
        )
        guard encoded else {
            semaphore.signal()
            return false
        }

        lastReusedLineCount = 0
        lastRebuiltLineCount = 0
        lastFrameWasCursorBlinkFastPath = true

        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        if let presentationTimestamp {
            commandBuffer.present(drawable, atTime: presentationTimestamp)
        } else {
            commandBuffer.present(drawable)
        }
        commandBuffer.commit()
        atlas.recordRead(commandBuffer)
        return true
    }

    public func renderOffscreen(
        document: TextDocument,
        viewport: EditorViewport,
        theme: EditorTheme,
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
        showInlineDiagnostics: Bool = true
    ) -> MTLTexture? {
        let scale = viewport.metrics.backingScaleFactor
        let pixelWidth = max(1, Int(round(viewport.viewportSize.width * scale)))
        let pixelHeight = max(1, Int(round(viewport.viewportSize.height * scale)))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pixelWidth,
            height: pixelHeight,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared

        guard let targetTexture = device.makeTexture(descriptor: descriptor),
            let commandBuffer = context.commandQueue.makeCommandBuffer()
        else {
            return nil
        }

        atlas.beginDeferredUploads()
        let frames = frameCache.build(
            document: document,
            viewport: viewport,
            theme: theme,
            atlas: atlas,
            cursorVisible: cursorVisible,
            syntaxTokens: syntaxTokens,
            diagnostics: diagnostics,
            diagnosticIndex: diagnosticIndex,
            gitLineStatuses: gitLineStatuses,
            searchMatchRanges: searchMatchRanges,
            activeSearchMatchRange: activeSearchMatchRange,
            bracketMatch: bracketMatch,
            fontLigatures: fontLigatures,
            syntaxFontStyles: syntaxFontStyles,
            showInlineDiagnostics: showInlineDiagnostics
        )
        atlas.endDeferredUploads()
        lastReusedLineCount = frameCache.lastReusedLineCount
        lastRebuiltLineCount = frameCache.lastRebuiltLineCount
        lastFrameWasCursorBlinkFastPath = false

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeFrame(
            frames: frames,
            caretRects: frameCache.lastCaretRects,
            cursorVisible: cursorVisible,
            viewportSize: viewport.viewportSize,
            theme: theme,
            targetTexture: targetTexture,
            commandBuffer: commandBuffer
        )
        guard encoded else {
            semaphore.signal()
            return nil
        }

        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        commandBuffer.commit()
        atlas.recordRead(commandBuffer)
        commandBuffer.waitUntilCompleted()
        lastGPUDurationSeconds = max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
        return targetTexture
    }

    public func renderOffscreenCursorBlinkOnly(
        cursorVisible: Bool,
        viewport: EditorViewport,
        theme: EditorTheme
    ) -> MTLTexture? {
        guard let cached = cachedStaticFrame,
              cached.atlasGeneration == atlas.atlasGeneration,
              cached.viewportSize == viewport.viewportSize
        else {
            return nil
        }

        let scale = viewport.metrics.backingScaleFactor
        let pixelWidth = max(1, Int(round(viewport.viewportSize.width * scale)))
        let pixelHeight = max(1, Int(round(viewport.viewportSize.height * scale)))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pixelWidth,
            height: pixelHeight,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared

        guard let targetTexture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = context.commandQueue.makeCommandBuffer()
        else {
            return nil
        }

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeCursorBlinkFrame(
            cached: cached,
            cursorVisible: cursorVisible,
            theme: theme,
            targetTexture: targetTexture,
            commandBuffer: commandBuffer
        )
        guard encoded else {
            semaphore.signal()
            return nil
        }

        lastReusedLineCount = 0
        lastRebuiltLineCount = 0
        lastFrameWasCursorBlinkFastPath = true

        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
        }
        commandBuffer.commit()
        atlas.recordRead(commandBuffer)
        commandBuffer.waitUntilCompleted()
        lastGPUDurationSeconds = max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
        return targetTexture
    }

    private func encodeFrame(
        frames: FrameInstances,
        caretRects: [RectInstance],
        cursorVisible: Bool,
        viewportSize: CGSize,
        theme: EditorTheme,
        targetTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        atlas.encodePendingOperations(to: commandBuffer)

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = targetTexture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = theme.background.clearColor

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }

        let currentStaticSlot = staticSlot
        staticSlot = (staticSlot + 1) % Self.ringBufferCount
        let currentCaretSlot = caretSlot
        caretSlot = (caretSlot + 1) % Self.ringBufferCount

        packStaticQuads(from: frames)
        caretQuadsScratch.removeAll(keepingCapacity: true)
        caretQuadsScratch.reserveCapacity(caretRects.count)
        for rect in caretRects {
            caretQuadsScratch.append(QuadInstance(rect: rect))
        }

        let batches = buildQuadBatches(quads: staticQuadsScratch, textures: frames.atlasTextures)

        var uploadedBytes = 0
        let quadBuffer = uploadInstances(staticQuadsScratch, into: &quadBuffers[currentStaticSlot], uploadedBytes: &uploadedBytes)
        let caretBuffer: MTLBuffer?
        if cursorVisible && !caretQuadsScratch.isEmpty {
            caretBuffer = uploadInstances(caretQuadsScratch, into: &caretBuffers[currentCaretSlot], uploadedBytes: &uploadedBytes)
        } else {
            caretBuffer = nil
        }

        cachedStaticFrame = CachedStaticFrame(
            slot: currentStaticSlot,
            batches: batches,
            scrollOffsetY: frames.scrollOffsetY,
            viewportSize: viewportSize,
            atlasGeneration: atlas.atlasGeneration,
            caretQuads: caretQuadsScratch
        )

        let drawCalls = encodeUnifiedQuads(
            encoder: encoder,
            quadBuffer: quadBuffer,
            batches: batches,
            caretBuffer: caretBuffer,
            caretCount: cursorVisible ? caretQuadsScratch.count : 0,
            viewportSize: viewportSize,
            scrollOffsetY: frames.scrollOffsetY
        )

        encoder.endEncoding()
        lastUploadedByteCount = uploadedBytes
        lastDrawCallCount = drawCalls
        lastPipelineSwitchCount = 0
        return true
    }

    private func encodeCursorBlinkFrame(
        cached: CachedStaticFrame,
        cursorVisible: Bool,
        theme: EditorTheme,
        targetTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = targetTexture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = theme.background.clearColor

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }

        let currentCaretSlot = caretSlot
        caretSlot = (caretSlot + 1) % Self.ringBufferCount

        let quadBuffer = quadBuffers[cached.slot]
        var uploadedBytes = 0
        let caretBuffer: MTLBuffer?
        if cursorVisible && !cached.caretQuads.isEmpty {
            caretBuffer = uploadInstances(cached.caretQuads, into: &caretBuffers[currentCaretSlot], uploadedBytes: &uploadedBytes)
        } else {
            caretBuffer = nil
        }

        let drawCalls = encodeUnifiedQuads(
            encoder: encoder,
            quadBuffer: quadBuffer,
            batches: cached.batches,
            caretBuffer: caretBuffer,
            caretCount: cursorVisible ? cached.caretQuads.count : 0,
            viewportSize: cached.viewportSize,
            scrollOffsetY: cached.scrollOffsetY
        )

        encoder.endEncoding()
        lastUploadedByteCount = uploadedBytes
        lastDrawCallCount = drawCalls
        lastPipelineSwitchCount = 0
        return true
    }

    private func packStaticQuads(from frames: FrameInstances) {
        let staticRectCount = frames.backgroundRectCount + frames.gutterRectCount
        staticQuadsScratch.removeAll(keepingCapacity: true)
        staticQuadsScratch.reserveCapacity(staticRectCount + frames.glyphs.count)

        for rect in frames.rects.prefix(frames.backgroundRectCount) {
            staticQuadsScratch.append(QuadInstance(rect: rect))
        }
        for glyph in frames.glyphs.prefix(frames.textGlyphCount) {
            staticQuadsScratch.append(QuadInstance(glyph: glyph))
        }
        let gutterRectEnd = min(frames.rects.count, staticRectCount)
        if frames.backgroundRectCount < gutterRectEnd {
            for rect in frames.rects[frames.backgroundRectCount..<gutterRectEnd] {
                staticQuadsScratch.append(QuadInstance(rect: rect))
            }
        }
        if frames.textGlyphCount < frames.glyphs.count {
            for glyph in frames.glyphs[frames.textGlyphCount..<frames.glyphs.count] {
                staticQuadsScratch.append(QuadInstance(glyph: glyph))
            }
        }
    }

    private func buildQuadBatches(quads: [QuadInstance], textures: [MTLTexture]) -> [QuadBatch] {
        guard !quads.isEmpty else { return [] }
        let fallbackTexture = textures.first ?? atlas.texture
        if textures.count <= 1 {
            return [QuadBatch(range: 0..<quads.count, texture: fallbackTexture)]
        }

        var batches: [QuadBatch] = []
        var batchStart = 0
        var activePage: Int? = nil

        for index in quads.indices {
            let quad = quads[index]
            let isGlyph = quad.kind >= QuadInstance.kindMonochromeGlyph
            guard isGlyph else { continue }
            let page = Int(quad.atlasPage)
            if let current = activePage, current != page {
                let tex = textures.indices.contains(current) ? textures[current] : fallbackTexture
                batches.append(QuadBatch(range: batchStart..<index, texture: tex))
                batchStart = index
            }
            activePage = page
        }

        let finalTexture: MTLTexture
        if let activePage, textures.indices.contains(activePage) {
            finalTexture = textures[activePage]
        } else {
            finalTexture = fallbackTexture
        }
        batches.append(QuadBatch(range: batchStart..<quads.count, texture: finalTexture))
        return batches
    }

    private func encodeUnifiedQuads(
        encoder: MTLRenderCommandEncoder,
        quadBuffer: MTLBuffer?,
        batches: [QuadBatch],
        caretBuffer: MTLBuffer?,
        caretCount: Int,
        viewportSize: CGSize,
        scrollOffsetY: Float
    ) -> Int {
        let hasStatic = quadBuffer != nil && !batches.isEmpty
        let hasCarets = caretBuffer != nil && caretCount > 0
        guard hasStatic || hasCarets else { return 0 }

        encoder.setRenderPipelineState(context.quadPipeline)
        var uniforms = ViewportUniforms(
            viewportSize: SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height)),
            scrollOffset: SIMD2<Float>(0, scrollOffsetY)
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)

        var drawCalls = 0
        var boundTexture: MTLTexture?

        if let quadBuffer, !batches.isEmpty {
            encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            for batch in batches {
                if boundTexture !== batch.texture {
                    encoder.setFragmentTexture(batch.texture, index: 0)
                    boundTexture = batch.texture
                }
                encoder.drawPrimitives(
                    type: .triangleStrip,
                    vertexStart: 0,
                    vertexCount: 4,
                    instanceCount: batch.range.count,
                    baseInstance: batch.range.lowerBound
                )
                drawCalls += 1
            }
        }

        if let caretBuffer, caretCount > 0 {
            if boundTexture == nil {
                encoder.setFragmentTexture(atlas.texture, index: 0)
            }
            encoder.setVertexBuffer(caretBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip,
                vertexStart: 0,
                vertexCount: 4,
                instanceCount: caretCount,
                baseInstance: 0
            )
            drawCalls += 1
        }

        return drawCalls
    }

    private func uploadInstances<T>(
        _ instances: [T],
        into buffer: inout MTLBuffer?,
        uploadedBytes: inout Int
    ) -> MTLBuffer? {
        guard !instances.isEmpty else {
            return nil
        }

        let byteCount = instances.count * MemoryLayout<T>.stride
        if buffer == nil || (buffer?.length ?? 0) < byteCount {
            let capacity = max(4096, Self.nextPowerOfTwo(byteCount))
            buffer = device.makeBuffer(length: capacity, options: .storageModeShared)
        }

        guard let target = buffer else {
            return nil
        }

        instances.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            target.contents().copyMemory(from: baseAddress, byteCount: rawBuffer.count)
        }
        uploadedBytes += byteCount
        return target
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var result = 1
        while result < value {
            result <<= 1
        }
        return result
    }

    private struct ViewportUniforms {
        var viewportSize: SIMD2<Float>
        var scrollOffset: SIMD2<Float>
    }
}
