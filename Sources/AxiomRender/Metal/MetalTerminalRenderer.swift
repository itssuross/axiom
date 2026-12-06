import AxiomTerminal
import CoreGraphics
import Dispatch
import Foundation
import Metal
import QuartzCore
import simd

@MainActor
public final class MetalTerminalRenderer {
    public let device: MTLDevice
    public private(set) var glyphAtlas: GlyphAtlas

    public var metrics: FontMetrics {
        glyphAtlas.metrics
    }

    private let commandQueue: MTLCommandQueue
    private let rectPipeline: MTLRenderPipelineState
    private let glyphPipeline: MTLRenderPipelineState

    private static let ringBufferCount = 3

    private let inFlightSemaphore = DispatchSemaphore(value: MetalTerminalRenderer.ringBufferCount)
    private let frameCache = TerminalFrameCache()
    private var rectBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalTerminalRenderer.ringBufferCount)
    private var glyphBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalTerminalRenderer.ringBufferCount)
    private var bufferSlot: Int = 0

    public private(set) var lastUploadedByteCount: Int = 0
    public private(set) var lastDrawCallCount: Int = 0
    public private(set) var lastReusedRowCount: Int = 0
    public private(set) var lastRebuiltRowCount: Int = 0
    public private(set) var lastGPUDurationSeconds: Double = 0

    public convenience init(device: MTLDevice, metrics: FontMetrics = FontMetrics()) throws {
        let atlas = GlyphAtlas(device: device, metrics: metrics)
        try self.init(device: device, glyphAtlas: atlas)
    }

    public init(device: MTLDevice, glyphAtlas: GlyphAtlas) throws {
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
        self.glyphAtlas = glyphAtlas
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

    public func updateFont(
        name: String,
        size: CGFloat,
        backingScaleFactor: CGFloat,
        lineHeightMultiplier: CGFloat? = nil
    ) {
        let updated = FontMetrics(
            fontFamily: name,
            pointSize: size,
            lineHeightMultiplier: lineHeightMultiplier ?? glyphAtlas.metrics.lineHeightMultiplier,
            backingScaleFactor: backingScaleFactor
        )
        if updated != glyphAtlas.metrics {
            glyphAtlas.reset(metrics: updated)
        }
    }

    public func gridDimensions(for viewportSize: CGSize, padding: CGFloat = 8.0) -> (columns: Int, rows: Int) {
        let contentWidth = max(0, viewportSize.width - padding * 2.0)
        let contentHeight = max(0, viewportSize.height - padding * 2.0)
        let cols = metrics.cellWidthPoints > 0 ? Int(floor(contentWidth / metrics.cellWidthPoints)) : 2
        let rows = metrics.lineHeightPoints > 0 ? Int(floor(contentHeight / metrics.lineHeightPoints)) : 1
        return (columns: max(2, cols), rows: max(1, rows))
    }

    @discardableResult
    public func render(
        snapshot: TerminalSnapshot,
        scrollbackOffset: Int = 0,
        theme: EditorTheme,
        viewportSize: CGSize,
        backingScaleFactor: CGFloat,
        showCursor: Bool = true,
        selection: TerminalSelectionRange? = nil,
        in layer: CAMetalLayer,
        drawable explicitDrawable: CAMetalDrawable? = nil,
        presentationTimestamp: CFTimeInterval? = nil,
        nextDrawable: ((CAMetalLayer) -> CAMetalDrawable?)? = nil
    ) -> Bool {
        let clampedScale = max(1.0, backingScaleFactor)
        syncBackingScaleFactor(clampedScale)

        if layer.device !== device {
            layer.device = device
        }
        if layer.pixelFormat != .bgra8Unorm {
            layer.pixelFormat = .bgra8Unorm
        }
        if layer.contentsScale != clampedScale {
            layer.contentsScale = clampedScale
        }
        let drawableSize = CGSize(
            width: max(1.0, round(viewportSize.width * clampedScale)),
            height: max(1.0, round(viewportSize.height * clampedScale))
        )
        if layer.drawableSize != drawableSize {
            layer.drawableSize = drawableSize
        }

        let acquiredDrawable: CAMetalDrawable?
        if let explicitDrawable {
            acquiredDrawable = explicitDrawable
        } else if let nextDrawable {
            acquiredDrawable = nextDrawable(layer)
        } else {
            acquiredDrawable = layer.nextDrawable()
        }
        guard let drawable = acquiredDrawable,
            let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return false
        }

        glyphAtlas.beginDeferredUploads()
        let frames = frameCache.build(
            snapshot: snapshot,
            scrollbackOffset: scrollbackOffset,
            glyphAtlas: glyphAtlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: showCursor,
            selection: selection
        )
        glyphAtlas.endDeferredUploads()
        lastReusedRowCount = frameCache.lastReusedRowCount
        lastRebuiltRowCount = frameCache.lastRebuiltRowCount

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeFrame(
            frames: frames,
            viewportSize: viewportSize,
            theme: theme,
            targetTexture: drawable.texture,
            commandBuffer: commandBuffer
        )
        guard encoded else {
            semaphore.signal()
            return false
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
        glyphAtlas.recordRead(commandBuffer)
        return true
    }

    public func renderOffscreen(
        snapshot: TerminalSnapshot,
        scrollbackOffset: Int = 0,
        theme: EditorTheme,
        viewportSize: CGSize,
        backingScaleFactor: CGFloat = 2.0,
        showCursor: Bool = true,
        selection: TerminalSelectionRange? = nil
    ) -> MTLTexture? {
        let clampedScale = max(1.0, backingScaleFactor)
        syncBackingScaleFactor(clampedScale)

        let pixelWidth = max(1, Int(round(viewportSize.width * clampedScale)))
        let pixelHeight = max(1, Int(round(viewportSize.height * clampedScale)))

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

        glyphAtlas.beginDeferredUploads()
        let frames = frameCache.build(
            snapshot: snapshot,
            scrollbackOffset: scrollbackOffset,
            glyphAtlas: glyphAtlas,
            metrics: metrics,
            theme: theme,
            viewportSize: viewportSize,
            showCursor: showCursor,
            selection: selection
        )
        glyphAtlas.endDeferredUploads()
        lastReusedRowCount = frameCache.lastReusedRowCount
        lastRebuiltRowCount = frameCache.lastRebuiltRowCount

        let semaphore = inFlightSemaphore
        semaphore.wait()
        let encoded = encodeFrame(
            frames: frames,
            viewportSize: viewportSize,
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
        glyphAtlas.recordRead(commandBuffer)
        commandBuffer.waitUntilCompleted()
        lastGPUDurationSeconds = max(0, commandBuffer.gpuEndTime - commandBuffer.gpuStartTime)
        return targetTexture
    }

    public func syncBackingScaleFactor(_ backingScaleFactor: CGFloat) {
        let scale = max(1, backingScaleFactor)
        guard glyphAtlas.metrics.backingScaleFactor != scale else {
            return
        }
        let updated = FontMetrics(
            fontFamily: glyphAtlas.metrics.fontFamily,
            pointSize: glyphAtlas.metrics.pointSize,
            lineHeightMultiplier: glyphAtlas.metrics.lineHeightMultiplier,
            backingScaleFactor: scale
        )
        glyphAtlas.reset(metrics: updated)
    }

    private func encodeFrame(
        frames: FrameInstanceData,
        viewportSize: CGSize,
        theme: EditorTheme,
        targetTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> Bool {
        glyphAtlas.encodePendingOperations(to: commandBuffer)

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = targetTexture
        passDescriptor.colorAttachments[0].loadAction = .clear
        passDescriptor.colorAttachments[0].storeAction = .store
        passDescriptor.colorAttachments[0].clearColor = theme.terminalBackground.clearColor

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }

        let slot = bufferSlot
        bufferSlot = (bufferSlot + 1) % Self.ringBufferCount

        var uploadedBytes = 0
        let rectBuffer = uploadInstances(frames.rects, into: &rectBuffers[slot], uploadedBytes: &uploadedBytes)
        let glyphBuffer = uploadInstances(frames.glyphs, into: &glyphBuffers[slot], uploadedBytes: &uploadedBytes)

        var uniforms = ViewportUniforms(
            viewportSize: SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height)),
            scrollOffset: .zero
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)

        var drawCalls = 0
        if let rectBuffer, frames.backgroundRectCount > 0 {
            drawRects(
                encoder: encoder,
                buffer: rectBuffer,
                baseInstance: 0,
                count: frames.backgroundRectCount
            )
            drawCalls += 1
        }

        if let glyphBuffer, !frames.glyphs.isEmpty {
            for (range, texture) in frames.glyphBatches(in: 0..<frames.glyphs.count) {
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

        let overlayCount = frames.rects.count - frames.backgroundRectCount
        if let rectBuffer, overlayCount > 0 {
            drawRects(
                encoder: encoder,
                buffer: rectBuffer,
                baseInstance: frames.backgroundRectCount,
                count: overlayCount
            )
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
