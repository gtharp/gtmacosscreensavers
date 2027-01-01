#ifndef Noise_h
#define Noise_h
#include <metal_stdlib>

static inline uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}

static inline float rnd(uint a, uint b, uint c) {
    return float(pcg(a ^ pcg(b ^ pcg(c)))) * (1.0 / 4294967296.0);
}

static inline float noise(float2 p) {
    float2 i = metal::floor(p), f = p - i;
    f = f * f * (3 - 2 * f);
    uint2 k = uint2(int2(i) + 65536);
    return metal::mix(metal::mix(rnd(k.x, k.y, 5), rnd(k.x + 1, k.y, 5), f.x),
                      metal::mix(rnd(k.x, k.y + 1, 5), rnd(k.x + 1, k.y + 1, 5), f.x), f.y);
}

static inline float3 encodeSRGB(float3 c) {
    c = metal::saturate(c);
    return metal::select(1.055 * metal::pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
}

// Triangular noise one 8-bit step wide. Without it dark gradients show bands.
static inline float3 dither(float2 pixel, float time) {
    uint a = pcg(uint(pixel.x) + pcg(uint(pixel.y) + pcg(uint(time * 60)))), b = pcg(a);
    const uint3 shift = uint3(0, 10, 20);
    return (float3((uint3(a) >> shift) & 1023) - float3((uint3(b) >> shift) & 1023)) / (1023 * 255.0);
}

#endif
