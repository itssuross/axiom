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

    private struct CachedStaticFrame {
        let slot: Int
        let staticQuadCount: Int
        let atlasTexture: MTLTexture
        let scrollOffsetY: Float
        let viewportSize: CGSize
        let atlasGeneration: UInt64
        let theme: EditorTheme
        let caretQuads: [QuadInstance]
    }

    private var cachedStaticFrame: CachedStaticFrame?

    public var canRenderCursorBlinkOnly: Bool {
        guard let cached = cachedStaticFrame else { return false }
        return cached.atlasGeneration == atlas.atlasGeneration
    }

    public func canRenderCursorBlinkOnly(for theme: EditorTheme) -> Bool {
        guard let cached = cachedStaticFrame else { return false }
        return cached.atlasGeneration == atlas.atlasGeneration && cached.theme == theme
    }

    public private(set) var lastUploadedByteCount: Int = 0
    public private(set) var lastDrawCallCount: Int = 0
    public private(set) var lastPipelineSwitchCount: Int = 0
    public private(set) var lastReusedLineCount: Int = 0
    public private(set) var lastRebuiltLineCount: Int = 0
    public private(set) var lastCPUEncodeDurationSeconds: Double = 0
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
        rulerColumn: Int? = nil,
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
            semanticTokens: semanticTokens,
            diagnostics: diagnostics,
            diagnosticIndex: diagnosticIndex,
            gitLineStatuses: gitLineStatuses,
            searchMatchRanges: searchMatchRanges,
            activeSearchMatchRange: activeSearchMatchRange,
            bracketMatch: bracketMatch,
            fontLigatures: fontLigatures,
            syntaxFontStyles: syntaxFontStyles,
            showInlineDiagnostics: showInlineDiagnostics,
            showIndentGuides: showIndentGuides,
            renderWhitespace: renderWhitespace,
            rulerColumn: rulerColumn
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
              cached.theme == theme,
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
        rulerColumn: Int? = nil,
        reusing reusableTarget: MTLTexture? = nil
    ) -> MTLTexture? {
        let scale = viewport.metrics.backingScaleFactor
        let pixelWidth = max(1, Int(round(viewport.viewportSize.width * scale)))
        let pixelHeight = max(1, Int(round(viewport.viewportSize.height * scale)))

        let targetTexture: MTLTexture
        if let reusableTarget,
           reusableTarget.width == pixelWidth,
           reusableTarget.height == pixelHeight
        {
            targetTexture = reusableTarget
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: pixelWidth,
                height: pixelHeight,
                mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let created = device.makeTexture(descriptor: descriptor) else {
                return nil
            }
            targetTexture = created
        }

        let cpuStart = ContinuousClock.now
        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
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
            semanticTokens: semanticTokens,
            diagnostics: diagnostics,
            diagnosticIndex: diagnosticIndex,
            gitLineStatuses: gitLineStatuses,
            searchMatchRanges: searchMatchRanges,
            activeSearchMatchRange: activeSearchMatchRange,
            bracketMatch: bracketMatch,
            fontLigatures: fontLigatures,
            syntaxFontStyles: syntaxFontStyles,
            showInlineDiagnostics: showInlineDiagnostics,
            showIndentGuides: showIndentGuides,
            renderWhitespace: renderWhitespace,
            rulerColumn: rulerColumn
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
        let cpuElapsed = cpuStart.duration(to: .now)
        lastCPUEncodeDurationSeconds = Self.seconds(from: cpuElapsed)
        atlas.recordRead(commandBuffer)
        commandBuffer.waitUntilCompleted()
        lastGPUDurationSeconds = max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
        return targetTexture
    }

    public func renderOffscreenCursorBlinkOnly(
        cursorVisible: Bool,
        viewport: EditorViewport,
        theme: EditorTheme,
        reusing reusableTarget: MTLTexture? = nil
    ) -> MTLTexture? {
        guard let cached = cachedStaticFrame,
              cached.atlasGeneration == atlas.atlasGeneration,
              cached.viewportSize == viewport.viewportSize,
              cached.theme == theme
        else {
            return nil
        }

        let scale = viewport.metrics.backingScaleFactor
        let pixelWidth = max(1, Int(round(viewport.viewportSize.width * scale)))
        let pixelHeight = max(1, Int(round(viewport.viewportSize.height * scale)))

        let targetTexture: MTLTexture
        if let reusableTarget,
           reusableTarget.width == pixelWidth,
           reusableTarget.height == pixelHeight
        {
            targetTexture = reusableTarget
        } else {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: pixelWidth,
                height: pixelHeight,
                mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let created = device.makeTexture(descriptor: descriptor) else {
                return nil
            }
            targetTexture = created
        }

        let cpuStart = ContinuousClock.now
        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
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
        let cpuElapsed = cpuStart.duration(to: .now)
        lastCPUEncodeDurationSeconds = Self.seconds(from: cpuElapsed)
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

        let atlasTexture = frames.atlasTexture ?? atlas.texture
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
            staticQuadCount: staticQuadsScratch.count,
            atlasTexture: atlasTexture,
            scrollOffsetY: frames.scrollOffsetY,
            viewportSize: viewportSize,
            atlasGeneration: atlas.atlasGeneration,
            theme: theme,
            caretQuads: caretQuadsScratch
        )

        let drawCalls = encodeUnifiedQuads(
            encoder: encoder,
            quadBuffer: quadBuffer,
            staticQuadCount: staticQuadsScratch.count,
            atlasTexture: atlasTexture,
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
            staticQuadCount: cached.staticQuadCount,
            atlasTexture: cached.atlasTexture,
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

    private func encodeUnifiedQuads(
        encoder: MTLRenderCommandEncoder,
        quadBuffer: MTLBuffer?,
        staticQuadCount: Int,
        atlasTexture: MTLTexture,
        caretBuffer: MTLBuffer?,
        caretCount: Int,
        viewportSize: CGSize,
        scrollOffsetY: Float
    ) -> Int {
        let hasStatic = quadBuffer != nil && staticQuadCount > 0
        let hasCarets = caretBuffer != nil && caretCount > 0
        guard hasStatic || hasCarets else { return 0 }

        encoder.setRenderPipelineState(context.quadPipeline)
        var uniforms = ViewportUniforms(
            viewportSize: SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height)),
            scrollOffset: SIMD2<Float>(0, scrollOffsetY)
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)
        encoder.setFragmentTexture(atlasTexture, index: 0)

        var drawCalls = 0
        if let quadBuffer, staticQuadCount > 0 {
            encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip,
                vertexStart: 0,
                vertexCount: 4,
                instanceCount: staticQuadCount,
                baseInstance: 0
            )
            drawCalls += 1
        }

        if let caretBuffer, caretCount > 0 {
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

    private static func seconds(from duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }

    private struct ViewportUniforms {
        var viewportSize: SIMD2<Float>
        var scrollOffset: SIMD2<Float>
    }
}
