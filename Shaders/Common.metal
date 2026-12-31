#include <metal_stdlib>
using namespace metal;

// One triangle that covers the whole target.
vertex float4 fullscreenVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return float4(p * 2 - 1, 0, 1);
}
