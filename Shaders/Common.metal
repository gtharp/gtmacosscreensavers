#include <metal_stdlib>
using namespace metal;

// One triangle that covers the whole target.
vertex float4 fullscreenVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return float4(p * 2 - 1, 0, 1);
}

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

// Bloom: halve repeatedly, then add back up.
fragment float4 bloomDown(float4 pos [[position]], constant float2 &texel [[buffer(0)]],
                          texture2d<float> src [[texture(0)]]) {
    float2 uv = pos.xy * texel, o = texel * 0.5;
    float3 c = src.sample(linearClamp, uv).rgb * 4;
    c += src.sample(linearClamp, uv + o).rgb + src.sample(linearClamp, uv - o).rgb;
    c += src.sample(linearClamp, uv + float2(o.x, -o.y)).rgb + src.sample(linearClamp, uv + float2(-o.x, o.y)).rgb;
    return float4(c / 8, 1);
}

fragment float4 bloomUp(float4 pos [[position]], constant float2 &texel [[buffer(0)]],
                        texture2d<float> src [[texture(0)]]) {
    float2 uv = pos.xy * texel, o = texel;
    float3 c = 0;
    c += src.sample(linearClamp, uv + float2(o.x * 2, 0)).rgb + src.sample(linearClamp, uv - float2(o.x * 2, 0)).rgb;
    c += src.sample(linearClamp, uv + float2(0, o.y * 2)).rgb + src.sample(linearClamp, uv - float2(0, o.y * 2)).rgb;
    c += 2 * (src.sample(linearClamp, uv + o).rgb + src.sample(linearClamp, uv - o).rgb);
    c += 2 * (src.sample(linearClamp, uv + float2(o.x, -o.y)).rgb + src.sample(linearClamp, uv + float2(-o.x, o.y)).rgb);
    return float4(c / 12 * 0.80, 1);
}
