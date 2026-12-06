#include <metal_stdlib>
using namespace metal;

struct ViewportUniforms {
    float2 viewportSize;
    float2 scrollOffset;
};

// Layout must match Swift RectInstance (48-byte stride, 16-byte alignment).
struct RectInstance {
    float2 origin;
    float2 size;
    float4 color;
    uint4 flags;
};

// Layout must match Swift GlyphInstance (64-byte stride, 16-byte alignment).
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
    out.atlasPage = instance.atlasPage;
    return out;
}

// Layout must match Swift QuadInstance (64-byte stride, 16-byte alignment).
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

    // GlyphAtlas rasterizes premultiplied BGRA8; pipeline uses sourceAlpha / oneMinusSourceAlpha.
    if (in.kind == 3u) {
        if (texel.a <= 0.0) {
            return float4(0.0);
        }
        float3 unpremultiplied = texel.rgb / texel.a;
        return float4(unpremultiplied, texel.a * in.color.a);
    }

    return float4(in.color.rgb, in.color.a * texel.a);
}

fragment float4 glyph_fragment(
    GlyphVertexOut in [[stage_in]],
    texture2d_array<float> atlasTexture [[texture(0)]]
) {
    constexpr sampler atlasSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float4 texel = atlasTexture.sample(atlasSampler, in.uv, in.atlasPage);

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
