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
    public let device: MTLDevice
    public let atlas: GlyphAtlas

    private let commandQueue: MTLCommandQueue
    private let rectPipeline: MTLRenderPipelineState
    private let glyphPipeline: MTLRenderPipelineState

    private static let ringBufferCount = 3

    private let inFlightSemaphore = DispatchSemaphore(value: MetalEditorRenderer.ringBufferCount)
    private let frameCache = EditorFrameCache()
    private var rectBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalEditorRenderer.ringBufferCount)
    private var glyphBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalEditorRenderer.ringBufferCount)
    private var caretBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalEditorRenderer.ringBufferCount)
    private var staticSlot: Int = 0
    private var caretSlot: Int = 0

    private struct CachedStaticFrame {
        let slot: Int
        let backgroundRectCount: Int
        let gutterRectCount: Int
        let textGlyphCount: Int
        let totalGlyphCount: Int
        let scrollOffsetY: Float
        let viewportSize: CGSize
        let atlasGeneration: UInt64
        let textGlyphBatches: [(Range<Int>, MTLTexture)]
        let gutterGlyphBatches: [(Range<Int>, MTLTexture)]
        let caretRects: [RectInstance]
    }

    private var cachedStaticFrame: CachedStaticFrame?

    public var canRenderCursorBlinkOnly: Bool {
        guard let cached = cachedStaticFrame else { return false }
        return cached.atlasGeneration == atlas.atlasGeneration
    }

    public private(set) var lastUploadedByteCount: Int = 0
    public private(set) var lastDrawCallCount: Int = 0
    public private(set) var lastReusedLineCount: Int = 0
    public private(set) var lastRebuiltLineCount: Int = 0
    public private(set) var lastGPUDurationSeconds: Double = 0
    public private(set) var lastFrameWasCursorBlinkFastPath: Bool = false

    public convenience init(device: MTLDevice, metrics: FontMetrics = FontMetrics()) throws {
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        try self.init(device: device, atlas: atlas)
    }

    public init(device: MTLDevice, atlas: GlyphAtlas) throws {
        guard let commandQueue = device.makeCommandQueue() else {
            throw MetalRendererError.commandQueueUnavailable
        }

        let library = try Self.makeShaderLibrary(device: device)
        guard let rectVertex = library.makeFunction(name: "rect_vertex") else {
            throw MetalRendererError.shaderFunctionMissing("rect_vertex")
        }
        guard let rectFragment = library.makeFunction(name: "rect_fragment") else {
            throw MetalRendererError.shaderFunctionMissing("rect_fragment")
        }
        guard let glyphVertex = library.makeFunction(name: "glyph_vertex") else {
            throw MetalRendererError.shaderFunctionMissing("glyph_vertex")
        }
        guard let glyphFragment = library.makeFunction(name: "glyph_fragment") else {
            throw MetalRendererError.shaderFunctionMissing("glyph_fragment")
        }

        self.device = device
        self.atlas = atlas
        self.commandQueue = commandQueue
        self.rectPipeline = try Self.makePipelineState(
            device: device,
            vertexFunction: rectVertex,
            fragmentFunction: rectFragment
        )
        self.glyphPipeline = try Self.makePipelineState(
            device: device,
            vertexFunction: glyphVertex,
            fragmentFunction: glyphFragment
        )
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

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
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
              let commandBuffer = commandQueue.makeCommandBuffer()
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
            let commandBuffer = commandQueue.makeCommandBuffer()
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
              let commandBuffer = commandQueue.makeCommandBuffer()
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

        let staticRectCount = frames.backgroundRectCount + frames.gutterRectCount
        let staticRectsSlice = frames.rects.prefix(staticRectCount)
        var uploadedBytes = 0
        let rectBuffer = uploadSlice(staticRectsSlice, into: &rectBuffers[currentStaticSlot], uploadedBytes: &uploadedBytes)
        let glyphBuffer = uploadInstances(frames.glyphs, into: &glyphBuffers[currentStaticSlot], uploadedBytes: &uploadedBytes)
        let caretBuffer: MTLBuffer?
        if cursorVisible && !caretRects.isEmpty {
            caretBuffer = uploadInstances(caretRects, into: &caretBuffers[currentCaretSlot], uploadedBytes: &uploadedBytes)
        } else {
            caretBuffer = nil
        }

        let textBatches = frames.textGlyphCount > 0 ? frames.glyphBatches(in: 0..<frames.textGlyphCount) : []
        let gutterGlyphCount = frames.glyphs.count - frames.textGlyphCount
        let gutterBatches = gutterGlyphCount > 0 ? frames.glyphBatches(in: frames.textGlyphCount..<frames.glyphs.count) : []

        cachedStaticFrame = CachedStaticFrame(
            slot: currentStaticSlot,
            backgroundRectCount: frames.backgroundRectCount,
            gutterRectCount: frames.gutterRectCount,
            textGlyphCount: frames.textGlyphCount,
            totalGlyphCount: frames.glyphs.count,
            scrollOffsetY: frames.scrollOffsetY,
            viewportSize: viewportSize,
            atlasGeneration: atlas.atlasGeneration,
            textGlyphBatches: textBatches,
            gutterGlyphBatches: gutterBatches,
            caretRects: caretRects
        )

        var uniforms = ViewportUniforms(
            viewportSize: SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height)),
            scrollOffset: SIMD2<Float>(0, frames.scrollOffsetY)
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)

        var drawCalls = 0
        if let rectBuffer, frames.backgroundRectCount > 0 {
            drawRects(encoder: encoder, buffer: rectBuffer, baseInstance: 0, count: frames.backgroundRectCount)
            drawCalls += 1
        }
        if let glyphBuffer, !textBatches.isEmpty {
            for (range, texture) in textBatches {
                drawGlyphs(
                    encoder: encoder,
                    buffer: glyphBuffer,
                    texture: texture,
                    baseInstance: range.lowerBound,
                    count: range.count
                )
                drawCalls += 1
            }
        }
        if let rectBuffer, frames.gutterRectCount > 0 {
            drawRects(
                encoder: encoder,
                buffer: rectBuffer,
                baseInstance: frames.backgroundRectCount,
                count: frames.gutterRectCount
            )
            drawCalls += 1
        }
        if let glyphBuffer, !gutterBatches.isEmpty {
            for (range, texture) in gutterBatches {
                drawGlyphs(
                    encoder: encoder,
                    buffer: glyphBuffer,
                    texture: texture,
                    baseInstance: range.lowerBound,
                    count: range.count
                )
                drawCalls += 1
            }
        }
        if let caretBuffer, cursorVisible && !caretRects.isEmpty {
            drawRects(encoder: encoder, buffer: caretBuffer, baseInstance: 0, count: caretRects.count)
            drawCalls += 1
        }

        encoder.endEncoding()
        lastUploadedByteCount = uploadedBytes
        lastDrawCallCount = drawCalls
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

        let rectBuffer = rectBuffers[cached.slot]
        let glyphBuffer = glyphBuffers[cached.slot]
        var uploadedBytes = 0
        let caretBuffer: MTLBuffer?
        if cursorVisible && !cached.caretRects.isEmpty {
            caretBuffer = uploadInstances(cached.caretRects, into: &caretBuffers[currentCaretSlot], uploadedBytes: &uploadedBytes)
        } else {
            caretBuffer = nil
        }

        var uniforms = ViewportUniforms(
            viewportSize: SIMD2<Float>(Float(cached.viewportSize.width), Float(cached.viewportSize.height)),
            scrollOffset: SIMD2<Float>(0, cached.scrollOffsetY)
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)

        var drawCalls = 0
        if let rectBuffer, cached.backgroundRectCount > 0 {
            drawRects(encoder: encoder, buffer: rectBuffer, baseInstance: 0, count: cached.backgroundRectCount)
            drawCalls += 1
        }
        if let glyphBuffer, !cached.textGlyphBatches.isEmpty {
            for (range, texture) in cached.textGlyphBatches {
                drawGlyphs(
                    encoder: encoder,
                    buffer: glyphBuffer,
                    texture: texture,
                    baseInstance: range.lowerBound,
                    count: range.count
                )
                drawCalls += 1
            }
        }
        if let rectBuffer, cached.gutterRectCount > 0 {
            drawRects(
                encoder: encoder,
                buffer: rectBuffer,
                baseInstance: cached.backgroundRectCount,
                count: cached.gutterRectCount
            )
            drawCalls += 1
        }
        if let glyphBuffer, !cached.gutterGlyphBatches.isEmpty {
            for (range, texture) in cached.gutterGlyphBatches {
                drawGlyphs(
                    encoder: encoder,
                    buffer: glyphBuffer,
                    texture: texture,
                    baseInstance: range.lowerBound,
                    count: range.count
                )
                drawCalls += 1
            }
        }
        if let caretBuffer, cursorVisible && !cached.caretRects.isEmpty {
            drawRects(encoder: encoder, buffer: caretBuffer, baseInstance: 0, count: cached.caretRects.count)
            drawCalls += 1
        }

        encoder.endEncoding()
        lastUploadedByteCount = uploadedBytes
        lastDrawCallCount = drawCalls
        return true
    }

    private func drawRects(
        encoder: MTLRenderCommandEncoder,
        buffer: MTLBuffer,
        baseInstance: Int,
        count: Int
    ) {
        encoder.setRenderPipelineState(rectPipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: 4,
            instanceCount: count,
            baseInstance: baseInstance
        )
    }

    private func drawGlyphs(
        encoder: MTLRenderCommandEncoder,
        buffer: MTLBuffer,
        texture: MTLTexture,
        baseInstance: Int,
        count: Int
    ) {
        encoder.setRenderPipelineState(glyphPipeline)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(
            type: .triangleStrip,
            vertexStart: 0,
            vertexCount: 4,
            instanceCount: count,
            baseInstance: baseInstance
        )
    }

    private func uploadInstances<T>(
        _ instances: [T],
        into buffer: inout MTLBuffer?,
        uploadedBytes: inout Int
    ) -> MTLBuffer? {
        uploadSlice(instances[...], into: &buffer, uploadedBytes: &uploadedBytes)
    }

    private func uploadSlice<T>(
        _ instances: ArraySlice<T>,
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

    private static func makePipelineState(
        device: MTLDevice,
        vertexFunction: MTLFunction,
        fragmentFunction: MTLFunction
    ) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        if let attachment = descriptor.colorAttachments[0] {
            attachment.pixelFormat = .bgra8Unorm
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .sourceAlpha
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func makeShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        if let bundled = try? device.makeDefaultLibrary(bundle: .module) {
            return bundled
        }
        if let url = Bundle.module.url(forResource: "EditorShaders", withExtension: "metal"),
            let source = try? String(contentsOf: url, encoding: .utf8)
        {
            return try device.makeLibrary(source: source, options: nil)
        }
        return try device.makeLibrary(source: embeddedShaderSource, options: nil)
    }

    private struct ViewportUniforms {
        var viewportSize: SIMD2<Float>
        var scrollOffset: SIMD2<Float>
    }

    private static let embeddedShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ViewportUniforms {
        float2 viewportSize;
        float2 scrollOffset;
    };

    struct RectInstance {
        float2 origin;
        float2 size;
        float4 color;
        uint4 flags;
    };

    struct GlyphInstance {
        float2 origin;
        float2 size;
        float2 uvMin;
        float2 uvMax;
        float4 color;
        uint32_t isColorGlyph;
        uint32_t atlasPage;
        uint32_t flags;
        uint32_t _padding2;
    };

    struct RectVertexOut {
        float4 position [[position]];
        float2 localPos;
        float2 quadSize [[flat]];
        float4 color;
        uint4 flags [[flat]];
    };

    struct GlyphVertexOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
        uint32_t isColorGlyph [[flat]];
    };

    constant float2 kQuadCorners[4] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 1.0),
    };

    static inline float4 pointToNDC(float2 point, float2 viewportSize) {
        float2 safeSize = max(viewportSize, float2(1.0, 1.0));
        float x = (point.x / safeSize.x) * 2.0 - 1.0;
        float y = 1.0 - (point.y / safeSize.y) * 2.0;
        return float4(x, y, 0.0, 1.0);
    }

    vertex RectVertexOut rect_vertex(
        uint vertexID [[vertex_id]],
        uint instanceID [[instance_id]],
        constant RectInstance *instances [[buffer(0)]],
        constant ViewportUniforms &uniforms [[buffer(1)]]
    ) {
        RectInstance instance = instances[instanceID];
        float2 corner = kQuadCorners[vertexID];
        float2 origin = instance.origin;
        if (instance.flags.y != 0) {
            origin.y -= uniforms.scrollOffset.y;
        }
        float2 point = origin + corner * instance.size;

        RectVertexOut out;
        out.position = pointToNDC(point, uniforms.viewportSize);
        out.localPos = corner * instance.size;
        out.quadSize = instance.size;
        out.color = instance.color;
        out.flags = instance.flags;
        return out;
    }

    fragment float4 rect_fragment(RectVertexOut in [[stage_in]]) {
        if (in.flags.x == 1) {
            float midY = in.quadSize.y * 0.5;
            float amplitude = max(0.5, in.quadSize.y * 0.3);
            float waveY = midY + sin(in.localPos.x * 1.5707963) * amplitude;
            float dist = abs(in.localPos.y - waveY);
            float halfThickness = 0.55;
            float aa = max(0.35, fwidth(in.localPos.y));
            float alpha = 1.0 - smoothstep(halfThickness - aa * 0.5, halfThickness + aa * 0.5, dist);
            return float4(in.color.rgb, in.color.a * alpha);
        }
        return in.color;
    }

    vertex GlyphVertexOut glyph_vertex(
        uint vertexID [[vertex_id]],
        uint instanceID [[instance_id]],
        constant GlyphInstance *instances [[buffer(0)]],
        constant ViewportUniforms &uniforms [[buffer(1)]]
    ) {
        GlyphInstance instance = instances[instanceID];
        float2 corner = kQuadCorners[vertexID];
        float2 origin = instance.origin;
        if ((instance.flags & 1u) != 0u) {
            origin.y -= uniforms.scrollOffset.y;
        }
        float2 point = origin + corner * instance.size;

        GlyphVertexOut out;
        out.position = pointToNDC(point, uniforms.viewportSize);
        out.uv = mix(instance.uvMin, instance.uvMax, corner);
        out.color = instance.color;
        out.isColorGlyph = instance.isColorGlyph;
        return out;
    }

    fragment float4 glyph_fragment(
        GlyphVertexOut in [[stage_in]],
        texture2d<float> atlasTexture [[texture(0)]]
    ) {
        constexpr sampler atlasSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );
        float4 texel = atlasTexture.sample(atlasSampler, in.uv);

        if (in.isColorGlyph != 0) {
            if (texel.a <= 0.0) {
                return float4(0.0);
            }
            float3 unpremultiplied = texel.rgb / texel.a;
            return float4(unpremultiplied, texel.a * in.color.a);
        }

        return float4(in.color.rgb, in.color.a * texel.a);
    }
    """
}
