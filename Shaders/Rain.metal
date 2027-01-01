#include <metal_stdlib>
#include "SharedTypes.h"
#include "Noise.h"
using namespace metal;

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

// Everything here depends only on canvas position, time and seed, so both
// displays agree without sharing any state.

// Slow, screen-sized patches of darkness that wander through the rain.
static float shadowMass(float2 p, float t, uint seed) {
    float2 q = p / 900 + float2(rnd(seed, 1, 1), rnd(seed, 2, 1)) * 100;
    float n = noise(q + float2(t * 0.021, -t * 0.034)) * 0.65 + noise(q * 2.3 - float2(t * 0.03, t * 0.05)) * 0.35;
    return smoothstep(0.24, 0.62, n);
}

// One pass per sheet: brightness, head, character for every cell.
kernel void rainCells(uint2 id [[thread_position_in_grid]],
                      constant RainUniforms &u [[buffer(0)]], constant RainLayer &layer [[buffer(1)]],
                      texture2d_array<float, access::write> cells [[texture(0)]],
                      texture2d<float> hidden [[texture(1)]]) {
    int2 cell = layer.firstCell + int2(id);
    float2 p = (float2(cell) + 0.5) * layer.cell;
    // Never drawn while nothing is showing, so it must not be read then.
    float4 h = u.hiddenAmount > 0 ? hidden.sample(linearClamp, (p - u.slice.origin) / u.slice.size) : 0;
    float pull = saturate(u.hiddenAmount * h.y) * layer.hiddenPull;
    float light = saturate(h.x);

    uint col = uint(cell.x + 32768), row = uint(cell.y + 32768);
    uint salt = u.seed + layer.index * 7919;
    // Lit surfaces hold the rain longer; dark ones let it die.
    float trailScale = mix(1.0, mix(0.35, 2.4, light), pull);
    float density = mix(layer.density, mix(0.30, 1.0, light), pull * 0.8);

    float b = 0, head = 0;
    for (uint k = 0; k < 2; k++) {
        uint s = salt + k * 104729;
        float r = rnd(col, s, 1);
        float speed = layer.speed * mix(0.30, 1.55, r * r);
        float gap = mix(46, 120, rnd(col, s, 2));
        float d = u.time * speed + rnd(col, s, 3) * gap * 9 + 2000 - float(cell.y);
        float n = floor(d / gap), behind = d - n * gap;
        if (rnd(col, uint(int(n) + 4096), s + 4) > density) continue;
        float len = mix(10, 54, pow(rnd(col, uint(int(n) + 4096), s + 5), 1.6)) * trailScale;
        float trail = pow(saturate(1 - behind / len), 1.35) * smoothstep(0.0, 0.35, behind);
        b = max(b, trail * mix(0.35, 1.0, rnd(col, uint(int(n) + 4096), s + 6)));
        // Only some streams have a burning head. The rest just arrive.
        float burn = step(0.66, rnd(col, uint(int(n) + 4096), s + 8));
        head = max(head, smoothstep(0.0, 0.25, behind) * smoothstep(2.0, 0.6, behind) * mix(0.16, 1.0, burn));
    }

    // Uneven character brightness, with a slow flicker.
    float grain = rnd(col, row, salt + 21);
    b *= mix(0.55, 1.15, grain) * (0.88 + 0.12 * sin(u.time * (1.5 + 5 * grain) + grain * 40));
    float mass = shadowMass(p, u.time, u.seed);
    b *= mix(0.22, 1.35, mix(mass, 1.0, pull * 0.7));
    head *= mix(0.45, 1.0, mass);

    // The hidden scene: dim what is in shadow, feed what is lit.
    float shimmer = 0.62 + 0.38 * sin(u.time * (0.7 + 1.6 * grain) + grain * 60);
    b *= mix(1.0, 0.04 + 1.65 * light, pull);
    b = max(b, pull * light * 0.62 * shimmer * mix(0.55, 1.0, grain));
    head *= mix(1.0, 0.10 + 1.1 * light, pull);
    // Anything brighter than lit, such as an eye, burns white.
    head = max(head, pull * saturate(h.x - 1.0) * mix(0.55, 1.0, shimmer));

    // Characters change now and then, faster near a head.
    float rate = mix(0.12, 1.6, pow(rnd(col, row, salt + 22), 3.0)) + head * 9;
    uint tick = uint(u.time * rate + rnd(col, row, salt + 23) * 16);
    float pick = rnd(col, row, salt + 1000 + tick), odd = rnd(row, col, salt + 5000 + tick);
    float glyph = odd < 0.05 ? mix(u.oddGlyphStart, u.glyphCount, pick) : pick * u.oddGlyphStart;
    // The background's haze rides along, since it is far too soft to need every pixel.
    float haze = layer.index == 0 ? shadowMass(p * 1.4 + 500, u.time * 0.8, u.seed + 3) : 0;
    cells.write(float4(b, head, floor(glyph), haze), id, layer.index);
}

// Cold, slightly sick green: black, bottle green, phosphor, then bone white.
static float3 phosphor(float b, float head) {
    float3 c = mix(float3(0.004, 0.10, 0.052), float3(0.055, 0.74, 0.33), smoothstep(0.0, 0.8, b)) * b * 1.5;
    return c + float3(0.62, 1.05, 0.80) * head * 1.25;
}

static float3 glyphs(float2 pos, float2 pixels, constant RainUniforms &u, constant RainLayer *layers,
                     texture2d_array<float> cells, texture2d_array<float> atlas,
                     texture2d<float> hidden, texture2d<float> bend) {
    float2 uv = pos / pixels;
    float2 p = u.slice.origin + uv * u.slice.size;
    float scale = pixels.x / u.slice.size.x; // pixels per point
    bool showing = u.hiddenAmount > 0;
    float4 h = showing ? hidden.sample(linearClamp, uv) : 0;
    float2 flow = showing ? bend.sample(linearClamp, uv).zw * float2(-17, 9) * u.hiddenAmount : 0;
    float3 c = 0;
    for (uint i = 0; i < u.layerCount; i++) {
        constant RainLayer &layer = layers[i];
        float2 q = (p + flow * layer.hiddenPull) / layer.cell;
        int2 cell = int2(floor(q));
        int2 at = clamp(cell - layer.firstCell, int2(0), layer.count - 1);
        float4 s = cells.read(uint2(at), i);
        if (s.x + s.y < 0.004) continue;
        // Distance to the character's edge, in screen pixels.
        float d = (atlas.sample(linearClamp, fract(q), uint(s.z)).r - 0.5) * 16 * layer.cell.x * scale / 48;
        float soft = 0.5 + layer.softness * scale / 1.5; // set for a native 4K panel
        float ink = smoothstep(-soft, soft, d);
        // Shade within the character too, so forms are finer than the grid.
        float shade = mix(1.0, 0.25 + 1.25 * saturate(h.x), saturate(u.hiddenAmount * h.y) * layer.hiddenPull * 0.85);
        c += phosphor(s.x, s.y) * ink * layer.gain * shade;
    }
    return c;
}

// The source for the bloom, drawn directly at half size.
fragment float4 rainGlow(float4 pos [[position]],
                         constant RainUniforms &u [[buffer(0)]], constant RainLayer *layers [[buffer(1)]],
                         texture2d_array<float> cells [[texture(0)]], texture2d_array<float> atlas [[texture(1)]],
                         texture2d<float> hidden [[texture(2)]], texture2d<float> bend [[texture(3)]]) {
    return float4(glyphs(pos.xy, floor(u.slice.pixels / 2), u, layers, cells, atlas, hidden, bend), 1);
}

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

// The only full-size pass: characters, bloom and grading straight to the screen.
fragment float4 rainFinish(float4 pos [[position]],
                           constant RainUniforms &u [[buffer(0)]], constant RainLayer *layers [[buffer(1)]],
                           texture2d_array<float> cells [[texture(0)]], texture2d_array<float> atlas [[texture(1)]],
                           texture2d<float> hidden [[texture(2)]], texture2d<float> bend [[texture(3)]],
                           texture2d<float> bloom [[texture(4)]]) {
    float2 uv = pos.xy / u.slice.pixels;
    float2 p = u.slice.origin + uv * u.slice.size;
    float3 c = glyphs(pos.xy, u.slice.pixels, u, layers, cells, atlas, hidden, bend) + bloom.sample(linearClamp, uv).rgb * 0.34;
    // A trace of haze in the dark, thinner where something stands in it.
    float2 q = p / layers[0].cell - float2(layers[0].firstCell);
    float haze = cells.sample(linearClamp, q / float2(cells.get_width(), cells.get_height()), 0).w;
    float2 h = u.hiddenAmount > 0 ? bend.sample(linearClamp, uv).xy : 0;
    haze *= mix(1.0, saturate(h.x * 1.6), saturate(u.hiddenAmount * h.y));
    c += float3(0.0007, 0.0030, 0.0020) * haze;
    // Darker at the top and bottom of the canvas and at its far ends.
    float2 e = abs(p / u.slice.canvas * 2 - 1);
    c *= mix(1.0, 0.42, smoothstep(0.45, 1.0, e.y)) * mix(1.0, 0.55, smoothstep(0.70, 1.0, e.x));
    c = 1 - exp(-c * 1.35);
    return float4(encodeSRGB(c) + dither(pos.xy, u.time), 1);
}
