import AxiomTerminal
import CoreGraphics
import Dispatch
import Foundation
import Metal
import QuartzCore
import simd

@MainActor
public final class MetalTerminalRenderer {
    public let context: MetalRenderContext
    public var device: MTLDevice { context.device }
    public private(set) var glyphAtlas: GlyphAtlas

    private let usesSharedAtlas: Bool

    public var metrics: FontMetrics {
        glyphAtlas.metrics
    }

    private static let ringBufferCount = 3

    private let inFlightSemaphore = DispatchSemaphore(value: MetalTerminalRenderer.ringBufferCount)
    private let frameCache = TerminalFrameCache()
    private var quadBuffers: [MTLBuffer?] = Array(repeating: nil, count: MetalTerminalRenderer.ringBufferCount)
    private var quadsScratch: [QuadInstance] = []
    private var bufferSlot: Int = 0

    public private(set) var lastUploadedByteCount: Int = 0
    public private(set) var lastDrawCallCount: Int = 0
    public private(set) var lastPipelineSwitchCount: Int = 0
    public private(set) var lastReusedRowCount: Int = 0
    public private(set) var lastRebuiltRowCount: Int = 0
    public private(set) var lastGPUDurationSeconds: Double = 0

    public convenience init(device: MTLDevice, metrics: FontMetrics = FontMetrics()) throws {
        let context = try MetalRenderContext.shared(for: device)
        self.init(context: context, metrics: metrics)
    }

    public convenience init(device: MTLDevice, glyphAtlas: GlyphAtlas) throws {
        let context = try MetalRenderContext.shared(for: device)
        self.init(context: context, glyphAtlas: glyphAtlas)
    }

    public init(context: MetalRenderContext, metrics: FontMetrics = FontMetrics()) {
        self.context = context
        self.glyphAtlas = context.glyphAtlas(for: metrics)
        self.usesSharedAtlas = true
    }

    public init(context: MetalRenderContext, glyphAtlas: GlyphAtlas) {
        self.context = context
        self.glyphAtlas = glyphAtlas
        self.usesSharedAtlas = false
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
        applyMetrics(updated)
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
            let commandBuffer = context.commandQueue.makeCommandBuffer()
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
            let commandBuffer = context.commandQueue.makeCommandBuffer()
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
        applyMetrics(updated)
    }

    private func applyMetrics(_ updated: FontMetrics) {
        guard updated != glyphAtlas.metrics else { return }
        if usesSharedAtlas {
            glyphAtlas = context.glyphAtlas(for: updated)
        } else {
            glyphAtlas.reset(metrics: updated)
        }
        frameCache.invalidate()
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

        quadsScratch.removeAll(keepingCapacity: true)
        quadsScratch.reserveCapacity(frames.rects.count + frames.glyphs.count)
        for rect in frames.rects.prefix(frames.backgroundRectCount) {
            quadsScratch.append(QuadInstance(rect: rect))
        }
        for glyph in frames.glyphs {
            quadsScratch.append(QuadInstance(glyph: glyph))
        }
        if frames.backgroundRectCount < frames.rects.count {
            for rect in frames.rects[frames.backgroundRectCount..<frames.rects.count] {
                quadsScratch.append(QuadInstance(rect: rect))
            }
        }

        var uploadedBytes = 0
        let quadBuffer = uploadInstances(quadsScratch, into: &quadBuffers[slot], uploadedBytes: &uploadedBytes)
        var drawCalls = 0

        if let quadBuffer, !quadsScratch.isEmpty {
            encoder.setRenderPipelineState(context.quadPipeline)
            encoder.setVertexBuffer(quadBuffer, offset: 0, index: 0)
            var uniforms = ViewportUniforms(
                viewportSize: SIMD2<Float>(Float(viewportSize.width), Float(viewportSize.height)),
                scrollOffset: .zero
            )
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportUniforms>.stride, index: 1)

            let textures = frames.atlasTextures
            let fallbackTexture = textures.first ?? glyphAtlas.texture
            if textures.count <= 1 {
                encoder.setFragmentTexture(fallbackTexture, index: 0)
                encoder.drawPrimitives(
                    type: .triangleStrip,
                    vertexStart: 0,
                    vertexCount: 4,
                    instanceCount: quadsScratch.count,
                    baseInstance: 0
                )
                drawCalls = 1
            } else {
                var batchStart = 0
                var activePage: Int? = nil
                var boundTexture: MTLTexture?
                for index in quadsScratch.indices {
                    let quad = quadsScratch[index]
                    guard quad.kind >= QuadInstance.kindMonochromeGlyph else { continue }
                    let page = Int(quad.atlasPage)
                    if let current = activePage, current != page {
                        let tex = textures.indices.contains(current) ? textures[current] : fallbackTexture
                        if boundTexture !== tex {
                            encoder.setFragmentTexture(tex, index: 0)
                            boundTexture = tex
                        }
                        encoder.drawPrimitives(
                            type: .triangleStrip,
                            vertexStart: 0,
                            vertexCount: 4,
                            instanceCount: index - batchStart,
                            baseInstance: batchStart
                        )
                        drawCalls += 1
                        batchStart = index
                    }
                    activePage = page
                }
                let finalTex = activePage.flatMap { textures.indices.contains($0) ? textures[$0] : nil } ?? fallbackTexture
                if boundTexture !== finalTex {
                    encoder.setFragmentTexture(finalTex, index: 0)
                }
                encoder.drawPrimitives(
                    type: .triangleStrip,
                    vertexStart: 0,
                    vertexCount: 4,
                    instanceCount: quadsScratch.count - batchStart,
                    baseInstance: batchStart
                )
                drawCalls += 1
            }
        }

        encoder.endEncoding()
        lastUploadedByteCount = uploadedBytes
        lastDrawCallCount = drawCalls
        lastPipelineSwitchCount = 0
        return true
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
