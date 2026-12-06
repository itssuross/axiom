import Foundation
import Metal
import simd

// Layout must match Metal QuadInstance (64-byte stride, 16-byte alignment).
public struct QuadInstance: Sendable, Equatable {
    public let origin: SIMD2<Float>
    public let size: SIMD2<Float>
    public let uvMin: SIMD2<Float>
    public let uvMax: SIMD2<Float>
    public let color: SIMD4<Float>
    public let kind: UInt32
    public let atlasPage: UInt32
    public let flags: UInt32
    private let padding: UInt32

    public static let kindSolidRect: UInt32 = 0
    public static let kindWavyRect: UInt32 = 1
    public static let kindMonochromeGlyph: UInt32 = 2
    public static let kindColorGlyph: UInt32 = 3

    public init(
        origin: SIMD2<Float>,
        size: SIMD2<Float>,
        uvMin: SIMD2<Float> = .zero,
        uvMax: SIMD2<Float> = .zero,
        color: SIMD4<Float>,
        kind: UInt32,
        atlasPage: UInt32 = 0,
        flags: UInt32 = 0
    ) {
        self.origin = origin
        self.size = size
        self.uvMin = uvMin
        self.uvMax = uvMax
        self.color = color
        self.kind = kind
        self.atlasPage = atlasPage
        self.flags = flags
        self.padding = 0
    }

    public init(rect: RectInstance) {
        self.init(
            origin: rect.origin,
            size: rect.size,
            color: rect.color,
            kind: rect.flags.x == 1 ? Self.kindWavyRect : Self.kindSolidRect,
            atlasPage: 0,
            flags: rect.flags.y != 0 ? 1 : 0
        )
    }

    public init(glyph: GlyphInstance) {
        self.init(
            origin: glyph.origin,
            size: glyph.size,
            uvMin: glyph.uvMin,
            uvMax: glyph.uvMax,
            color: glyph.color,
            kind: glyph.isColorGlyph != 0 ? Self.kindColorGlyph : Self.kindMonochromeGlyph,
            atlasPage: glyph.atlasPage,
            flags: glyph.flags
        )
    }
}

@MainActor
public final class MetalRenderContext {
    public enum ShaderLibrarySource: Sendable, Equatable {
        case precompiledMetallib
        case moduleMetalSource
        case embeddedFallback
    }

    private static let maxCachedAtlases = 16
    private static var sharedContexts: [ObjectIdentifier: MetalRenderContext] = [:]

    public static func shared(for device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws -> MetalRenderContext {
        guard let device else {
            throw MetalRendererError.commandQueueUnavailable
        }
        let key = ObjectIdentifier(device)
        if let existing = sharedContexts[key] {
            return existing
        }
        let created = try MetalRenderContext(device: device)
        sharedContexts[key] = created
        return created
    }

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let shaderLibrary: MTLLibrary
    public let shaderLibrarySource: ShaderLibrarySource
    public let quadPipeline: MTLRenderPipelineState

    private var atlases: [FontMetrics: GlyphAtlas] = [:]
    private var atlasAccessOrder: [FontMetrics] = []

    public var cachedAtlasCount: Int {
        atlases.count
    }

    public init(device: MTLDevice, metallibURL: URL? = nil) throws {
        guard let commandQueue = device.makeCommandQueue() else {
            throw MetalRendererError.commandQueueUnavailable
        }

        let (library, source) = try Self.loadShaderLibrary(device: device, metallibURL: metallibURL)
        guard let quadVertex = library.makeFunction(name: "quad_vertex") else {
            throw MetalRendererError.shaderFunctionMissing("quad_vertex")
        }
        guard let quadFragment = library.makeFunction(name: "quad_fragment") else {
            throw MetalRendererError.shaderFunctionMissing("quad_fragment")
        }

        self.device = device
        self.commandQueue = commandQueue
        self.shaderLibrary = library
        self.shaderLibrarySource = source
        self.quadPipeline = try Self.makePipelineState(
            device: device,
            vertexFunction: quadVertex,
            fragmentFunction: quadFragment
        )
    }

    public func glyphAtlas(for metrics: FontMetrics) -> GlyphAtlas {
        if let existing = atlases[metrics] {
            touchAtlas(metrics)
            return existing
        }
        let created = GlyphAtlas(device: device, metrics: metrics, prewarmASCII: true)
        atlases[metrics] = created
        touchAtlas(metrics)
        if atlases.count > Self.maxCachedAtlases, let evicted = atlasAccessOrder.first, evicted != metrics {
            atlasAccessOrder.removeFirst()
            atlases.removeValue(forKey: evicted)
        }
        return created
    }

    private func touchAtlas(_ metrics: FontMetrics) {
        if let index = atlasAccessOrder.firstIndex(of: metrics) {
            atlasAccessOrder.remove(at: index)
        }
        atlasAccessOrder.append(metrics)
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

    private static func loadShaderLibrary(
        device: MTLDevice,
        metallibURL: URL?
    ) throws -> (MTLLibrary, ShaderLibrarySource) {
        if let metallibURL {
            return (try device.makeLibrary(URL: metallibURL), .precompiledMetallib)
        }
        if let mainURL = Bundle.main.url(forResource: "AxiomShaders", withExtension: "metallib"),
           let library = try? device.makeLibrary(URL: mainURL)
        {
            return (library, .precompiledMetallib)
        }
        if let moduleURL = Bundle.module.url(forResource: "AxiomShaders", withExtension: "metallib"),
           let library = try? device.makeLibrary(URL: moduleURL)
        {
            return (library, .precompiledMetallib)
        }
        if let defaultBundled = try? device.makeDefaultLibrary(bundle: .module),
           defaultBundled.makeFunction(name: "quad_vertex") != nil
        {
            return (defaultBundled, .precompiledMetallib)
        }
        if let sourceURL = Bundle.module.url(forResource: "EditorShaders", withExtension: "metal"),
           let source = try? String(contentsOf: sourceURL, encoding: .utf8)
        {
            return (try device.makeLibrary(source: source, options: nil), .moduleMetalSource)
        }
        return (try device.makeLibrary(source: embeddedShaderSource, options: nil), .embeddedFallback)
    }

    private static let embeddedShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct ViewportUniforms {
        float2 viewportSize;
        float2 scrollOffset;
    };

    struct QuadInstance {
        float2 origin;
        float2 size;
        float2 uvMin;
        float2 uvMax;
        float4 color;
        uint32_t kind;
        uint32_t atlasPage;
        uint32_t flags;
        uint32_t _padding;
    };

    struct QuadVertexOut {
        float4 position [[position]];
        float2 localPos;
        float2 quadSize [[flat]];
        float2 uv;
        float4 color;
        uint32_t kind [[flat]];
        uint32_t atlasPage [[flat]];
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

    vertex QuadVertexOut quad_vertex(
        uint vertexID [[vertex_id]],
        uint instanceID [[instance_id]],
        constant QuadInstance *instances [[buffer(0)]],
        constant ViewportUniforms &uniforms [[buffer(1)]]
    ) {
        QuadInstance instance = instances[instanceID];
        float2 corner = kQuadCorners[vertexID];
        float2 origin = instance.origin;
        if ((instance.flags & 1u) != 0u) {
            origin.y -= uniforms.scrollOffset.y;
        }
        float2 point = origin + corner * instance.size;

        QuadVertexOut out;
        out.position = pointToNDC(point, uniforms.viewportSize);
        out.localPos = corner * instance.size;
        out.quadSize = instance.size;
        out.uv = mix(instance.uvMin, instance.uvMax, corner);
        out.color = instance.color;
        out.kind = instance.kind;
        out.atlasPage = instance.atlasPage;
        return out;
    }

    fragment float4 quad_fragment(
        QuadVertexOut in [[stage_in]],
        texture2d_array<float> atlasTexture [[texture(0)]]
    ) {
        if (in.kind == 0u) {
            return in.color;
        }
        if (in.kind == 1u) {
            float midY = in.quadSize.y * 0.5;
            float amplitude = max(0.5, in.quadSize.y * 0.3);
            float waveY = midY + sin(in.localPos.x * 1.5707963) * amplitude;
            float dist = abs(in.localPos.y - waveY);
            float halfThickness = 0.55;
            float aa = max(0.35, fwidth(in.localPos.y));
            float alpha = 1.0 - smoothstep(halfThickness - aa * 0.5, halfThickness + aa * 0.5, dist);
            return float4(in.color.rgb, in.color.a * alpha);
        }

        constexpr sampler atlasSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );
        float4 texel = atlasTexture.sample(atlasSampler, in.uv, in.atlasPage);

        if (in.kind == 3u) {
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
