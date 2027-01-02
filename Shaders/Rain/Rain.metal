#include <metal_stdlib>
#include "SharedTypes.h"
#include "Noise.h"
using namespace metal;

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

// Everything here depends only on canvas position, time and seed, so both
// displays agree without sharing any state.

// Slow, screen-sized patches of darkness that wander through the rain.
static float shadowMass(float2 p, uint timeSec, float timeFrac, float rate, uint seed) {
    float2 q = p / 900 + float2(rnd(seed, 1, 1), rnd(seed, 2, 1)) * 100;
    float2 v1 = float2(0.021f, -0.034f) * rate, v2 = float2(0.03f, 0.05f) * rate;
    float2 d1 = float(timeSec) * v1 + timeFrac * v1;
    float2 d2 = float(timeSec) * v2 + timeFrac * v2;
    float n = noise(q + d1) * 0.65 + noise(q * 2.3 - d2) * 0.35;
    return smoothstep(0.24, 0.62, n);
}

// Keeps sin() arguments bounded so multi-day runs stay smooth under fast-math.
static float wrappedSin(uint timeSec, float timeFrac, float freq, float phase) {
    uint t1 = timeSec >> 10, t0 = timeSec & 1023u;
    float r1 = fmod(1024.0f * freq, 2.0f * M_PI_F);
    return sin(fmod(float(t1) * r1, 2.0f * M_PI_F) + (float(t0) + timeFrac) * freq + phase);
}

static uint saltOf(constant RainUniforms &u, constant RainLayer &layer) { return u.seed + layer.index * 7919; }

// A hidden scene rains in and later rains away. Each column has its own moment for
// both, and moves in strands of eight characters.
static float moment(int2 cell, uint salt, uint way) {
    uint col = uint(cell.x + 32768);
    float own = rnd(col, salt, way);
    uint strand = uint(cell.y + 32768 + int(own * 97)) / 8;
    return mix(rnd(col, strand, salt + way), own, 0.77);
}
// In seconds. Must fit within fill and drip in RainControls.swift.
constant float arrivalSpan = 4.2, leavingSpan = 3.0, leavingEnd = 5.0;
static float lands(int2 cell, uint salt) { return 0.5 + arrivalSpan * moment(cell, salt, 41); }
static float letsGo(int2 cell, uint salt) { return leavingSpan * moment(cell, salt, 32); }

// How firmly a character holds its place in the scene. It lands faintly, then
// clears as more rain runs over it.
static float held(int2 cell, uint salt, constant RainUniforms &u) {
    float here = u.arriving - lands(cell, salt);
    if (here <= 0) return 0;
    float k = 0.45 * smoothstep(0.0, 0.15, here) + 0.55 * smoothstep(0.1, 1.6, here);
    return u.drip < 0 ? k : k * (1 - smoothstep(0.0, 0.15, u.drip - letsGo(cell, salt)));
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
    float light = saturate(h.x);

    uint col = uint(cell.x + 32768), row = uint(cell.y + 32768);
    uint salt = saltOf(u, layer);
    float pull = saturate(u.hiddenAmount * h.y) * layer.hiddenPull * (u.hiddenAmount > 0 ? held(cell, salt, u) : 0);
    // Lit surfaces hold the rain longer; dark ones let it die.
    float trailScale = mix(1.0, mix(0.35, 2.4, light), pull);
    float density = mix(layer.density, mix(0.30, 1.0, light), pull * 0.8);

    float b = 0, head = 0;
    uint t2 = u.timeSec >> 20, t1 = (u.timeSec >> 10) & 1023u, t0 = u.timeSec & 1023u;
    float tLo = float(t0) + u.timeFrac;
    for (uint k = 0; k < 2; k++) {
        uint s = salt + k * 104729;
        float r = rnd(col, s, 1);
        float speed = layer.speed * mix(0.30, 1.55, r * r);
        float gap = mix(46, 120, rnd(col, s, 2));
        // Reduce elapsed time in 1024 s blocks so multi-day runs keep full sub-cell precision.
        float step1 = 1024.0f * speed;
        float q1 = floor(step1 / gap), r1 = step1 - q1 * gap;
        float step2 = 1024.0f * r1;
        float q2 = floor(step2 / gap), r2 = step2 - q2 * gap;
        uint nBase = t2 * (uint(q1) * 1024u + uint(q2)) + t1 * uint(q1);
        float d = float(t2) * r2 + float(t1) * r1 + tLo * speed + rnd(col, s, 3) * gap * 9 + 2000 - float(cell.y);
        int nExtra = int(floor(d / gap));
        float behind = d - float(nExtra) * gap;
        uint streamId = nBase + uint(nExtra + 4096);
        if (rnd(col, streamId, s + 4) > density) continue;
        float len = mix(10, 54, pow(rnd(col, streamId, s + 5), 1.6)) * trailScale;
        float trail = pow(saturate(1 - behind / len), 1.35) * smoothstep(0.0, 0.35, behind);
        b = max(b, trail * mix(0.35, 1.0, rnd(col, streamId, s + 6)));
        // Only some streams have a burning head. The rest just arrive.
        float burn = step(0.66, rnd(col, streamId, s + 8));
        head = max(head, smoothstep(0.0, 0.25, behind) * smoothstep(2.0, 0.6, behind) * mix(0.16, 1.0, burn));
    }

    // Uneven character brightness, with a slow flicker.
    float grain = rnd(col, row, salt + 21);
    b *= mix(0.55, 1.15, grain) * (0.88 + 0.12 * wrappedSin(u.timeSec, u.timeFrac, 1.5 + 5 * grain, grain * 40));
    float mass = shadowMass(p, u.timeSec, u.timeFrac, 1.0, u.seed);
    b *= mix(0.22, 1.35, mix(mass, 1.0, pull * 0.7));
    head *= mix(0.45, 1.0, mass);

    // The hidden scene: dim what is in shadow, feed what is lit.
    float shimmer = 0.62 + 0.38 * wrappedSin(u.timeSec, u.timeFrac, 0.7 + 1.6 * grain, grain * 60);
    b *= mix(1.0, 0.04 + 1.65 * light, pull);
    b = max(b, pull * light * 0.62 * shimmer * mix(0.55, 1.0, grain));
    head *= mix(1.0, 0.10 + 1.1 * light, pull);
    // Anything brighter than lit, such as an eye, burns white.
    head = max(head, pull * saturate(h.x - 1.0) * mix(0.55, 1.0, shimmer));

    // Characters on their way down through this cell, to their place in the scene or
    // from it. Found by looking along the column, so nothing is stored between frames.
    bool leaving = u.drip > 0, coming = u.hiddenAmount > 0 && u.arriving < arrivalSpan + 0.5;
    if ((leaving || coming) && layer.hiddenPull > 0) {
        float speed = layer.speed * mix(0.9, 1.9, rnd(col, salt, 33));
        // One that is arriving has its place below here. One that is leaving had it above.
        int reach = leaving ? min(int(speed * u.drip) + 1, 72) : int(speed * 1.9) + 1;
        for (int k = 0; k <= reach; k++) {
            int2 place = cell + int2(0, leaving ? -k : k);
            float behind, strength; // how many rows past this cell it is, and how bright
            if (leaving) {
                float since = u.drip - letsGo(place, salt);
                if (since <= 0) continue;
                behind = speed * since * since / (since + 0.4) - k; // gathers pace
                strength = saturate(1.5 - since / 1.9) * saturate((leavingEnd - u.drip) / 0.8);
            } else {
                float left = lands(place, salt) - u.arriving;
                // Its trail keeps running down for a moment after it lands.
                if (left < -0.5 || left > 1.9) continue;
                behind = k - speed * max(left, 0.0);
                strength = saturate((1.9 - left) / 0.8) * saturate(1 + left * 2);
            }
            if (behind < 0 || behind > 10) continue;
            float2 at = (float2(place) + 0.5) * layer.cell - u.slice.origin;
            if (at.y < 0 || at.y > u.slice.size.y) break;
            float4 f = hidden.sample(linearClamp, at / u.slice.size);
            float lit = saturate(u.hiddenAmount * f.y) * saturate(f.x) * layer.hiddenPull * strength;
            b = max(b, lit * pow(1 - behind / 10, 1.5) * mix(0.55, 1.1, grain));
            float tip = step(0.94, rnd(col, uint(place.y + 32768), salt + 34));
            head = max(head, lit * tip * smoothstep(1.4, 0.4, behind));
        }
    }

    // Characters change now and then, faster near a head.
    float rate = mix(0.12, 1.6, pow(rnd(col, row, salt + 22), 3.0)) + head * 9;
    float stepT = 1024.0f * rate;
    float qT = floor(stepT), rT = stepT - qT;
    uint tick = (u.timeSec >> 10) * uint(qT) + uint(float(u.timeSec >> 10) * rT + tLo * rate + rnd(col, row, salt + 23) * 16);
    float pick = rnd(col, row, salt + 1000 + tick), odd = rnd(row, col, salt + 5000 + tick);
    float glyph = odd < 0.05 ? mix(u.oddGlyphStart, u.glyphCount, pick) : pick * u.oddGlyphStart;
    // The background's haze rides along, since it is far too soft to need every pixel.
    float haze = layer.index == 0 ? shadowMass(p * 1.4 + 500, u.timeSec, u.timeFrac, 0.8, u.seed + 3) : 0;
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
    float2 flow = showing ? bend.sample(linearClamp, uv).zw * float2(-17, 9) * u.bend : 0;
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
        float shade = mix(1.0, 0.25 + 1.25 * saturate(h.x), saturate(u.hiddenAmount * h.y) * layer.hiddenPull * 0.85 * (showing ? held(cell, saltOf(u, layer), u) : 0));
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
    haze *= mix(1.0, saturate(h.x * 1.6), saturate(u.bend * h.y));
    c += float3(0.0007, 0.0030, 0.0020) * haze;
    // Darker at the top and bottom of the canvas and at its far ends.
    float2 e = abs(p / u.slice.canvas * 2 - 1);
    c *= mix(1.0, 0.42, smoothstep(0.45, 1.0, e.y)) * mix(1.0, 0.55, smoothstep(0.70, 1.0, e.x));
    c = 1 - exp(-c * 1.35);
    return float4(encodeSRGB(c) + dither(pos.xy, u.timeSec * 60u + uint(u.timeFrac * 60.0f)), 1);
}
