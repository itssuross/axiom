#include <metal_stdlib>
using namespace metal;

struct ViewportUniforms {
    float2 viewportSize;
};

// Layout must match Swift RectInstance (32-byte stride, 16-byte alignment).
struct RectInstance {
    float2 origin;
    float2 size;
    float4 color;
};

// Layout must match Swift GlyphInstance (64-byte stride, 16-byte alignment).
struct GlyphInstance {
    float2 origin;
    float2 size;
    float2 uvMin;
    float2 uvMax;
    float4 color;
    uint32_t isColorGlyph;
    uint32_t _padding0;
    uint32_t _padding1;
    uint32_t _padding2;
};

struct RectVertexOut {
    float4 position [[position]];
    float4 color;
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
    float2 point = instance.origin + corner * instance.size;

    RectVertexOut out;
    out.position = pointToNDC(point, uniforms.viewportSize);
    out.color = instance.color;
    return out;
}

fragment float4 rect_fragment(RectVertexOut in [[stage_in]]) {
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
    float2 point = instance.origin + corner * instance.size;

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

    // GlyphAtlas rasterizes premultiplied BGRA8; pipeline uses sourceAlpha / oneMinusSourceAlpha.
    if (in.isColorGlyph != 0) {
        if (texel.a <= 0.0) {
            return float4(0.0);
        }
        float3 unpremultiplied = texel.rgb / texel.a;
        return float4(unpremultiplied, texel.a * in.color.a);
    }

    return float4(in.color.rgb, in.color.a * texel.a);
}
