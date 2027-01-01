#include <metal_stdlib>
#include "Noise.h"
using namespace metal;

// Manhattan from across the East River: downtown on the left, midtown on the right and
// the Brooklyn Bridge over the dip between them. One unit is half a screen's height.

enum Crown : uchar { Flat, Stepped, Empire, Chrysler, Trade, Slant, Gothic, Needle, Taper, Feather };

struct Building {
    float x, half_, height; // the middle, and how far it reaches either side and up
    Crown crown;
    uchar depth;            // 0 is nearest
};

// Back to front. The real order and the real outlines, a little wider than life so that
// each stays readable in characters. The tall ones stand clear of the time, which hangs
// over the middle of each half, 1.78 from the centre.
constant Building city[] = {
    // Pale, in the distance
    { -4.30, 0.14, 0.40, Flat, 2 }, { -3.92, 0.12, 0.52, Flat, 2 }, { -3.60, 0.11, 0.44, Flat, 2 },
    { -3.06, 0.12, 0.62, Flat, 2 }, { -2.62, 0.12, 0.46, Stepped, 2 }, { -2.30, 0.10, 0.36, Flat, 2 },
    { -2.02, 0.11, 0.42, Flat, 2 }, { -1.20, 0.10, 0.40, Flat, 2 }, { -0.98, 0.09, 0.48, Flat, 2 },
    { -0.68, 0.10, 0.70, Flat, 2 }, { -0.26, 0.10, 0.60, Flat, 2 },
    {  0.14, 0.09, 0.44, Flat, 2 }, {  0.76, 0.10, 0.58, Flat, 2 }, {  1.10, 0.10, 0.44, Flat, 2 },
    {  1.86, 0.11, 0.42, Flat, 2 }, {  2.16, 0.12, 0.47, Stepped, 2 }, {  2.48, 0.10, 0.42, Flat, 2 },
    {  2.76, 0.10, 0.60, Flat, 2 }, {  3.20, 0.09, 0.66, Flat, 2 }, {  3.58, 0.10, 0.54, Flat, 2 },
    {  3.90, 0.12, 0.46, Flat, 2 }, {  4.30, 0.14, 0.38, Flat, 2 },
    // The ones with names
    { -3.24, 0.18, 0.92, Needle, 1 },    // 70 Pine
    { -2.84, 0.16, 0.74, Gothic, 1 },    // 40 Wall
    { -0.84, 0.13, 0.60, Gothic, 1 },    // Woolworth
    { -0.48, 0.17, 1.10, Trade, 1 },     // One World Trade Center
    { -0.15, 0.08, 0.62, Flat, 1 },      // 8 Spruce
    {  0.46, 0.25, 1.06, Empire, 1 },    // Empire State
    {  0.94, 0.13, 0.56, Taper, 1 },     // One Vanderbilt
    {  2.62, 0.12, 0.56, Slant, 1 },     // Citigroup
    {  2.98, 0.19, 1.14, Chrysler, 1 },
    {  3.38, 0.055, 1.04, Flat, 1 },     // 432 Park
    // In front
    { -4.10, 0.15, 0.24, Flat, 0 }, { -3.74, 0.13, 0.30, Flat, 0 }, { -3.46, 0.10, 0.36, Flat, 0 },
    { -3.02, 0.09, 0.34, Flat, 0 }, { -2.62, 0.10, 0.28, Flat, 0 }, { -2.38, 0.10, 0.22, Flat, 0 },
    { -2.14, 0.10, 0.30, Stepped, 0 }, { -1.90, 0.10, 0.24, Flat, 0 }, { -1.10, 0.11, 0.26, Flat, 0 },
    { -0.68, 0.09, 0.30, Flat, 0 }, { -0.28, 0.10, 0.24, Flat, 0 }, { -0.04, 0.10, 0.30, Flat, 0 },
    {  0.18, 0.09, 0.22, Flat, 0 }, {  0.72, 0.09, 0.28, Flat, 0 }, {  1.14, 0.10, 0.24, Flat, 0 },
    {  1.90, 0.10, 0.26, Flat, 0 }, {  2.14, 0.10, 0.34, Flat, 0 }, {  2.38, 0.10, 0.26, Stepped, 0 },
    {  2.80, 0.08, 0.32, Flat, 0 }, {  3.20, 0.09, 0.30, Flat, 0 }, {  3.52, 0.10, 0.36, Flat, 0 },
    {  3.80, 0.13, 0.28, Flat, 0 }, {  4.16, 0.15, 0.22, Flat, 0 },
};

// How high the roof is, `u` half-widths from the middle. Height 1 is the top of the
// building proper; masts go above it.
static float roof(Crown crown, float u) {
    float a = abs(u);
    if (a > 1) return -1;
    switch (crown) {
        case Flat: return 1;
        case Stepped: return a < 0.45 ? 1 : a < 0.75 ? 0.90 : 0.76;
        case Empire:
            if (a < 0.060) return 1.22;
            if (a < 0.115) return 1.05;
            if (a < 0.170) return 1.00;
            return a < 0.28 ? 0.90 : a < 0.42 ? 0.86 : a < 0.56 ? 0.79 : a < 0.78 ? 0.30 : 0.16;
        case Chrysler: {
            if (a > 0.62) return 0.26;
            float arch = 0.60 + 0.185 * sqrt(max(1 - a * a / 0.3844, 0.0));
            return max(arch, a < 0.30 ? 0.74 + 0.26 * (1 - a / 0.30) : 0.0);
        }
        case Trade: return a < 0.085 ? 1.27 : a < 0.24 ? 1.02 : a < 0.74 ? 1 : 1 - (a - 0.74) / 0.26 * 0.96;
        case Slant: return 0.86 - 0.14 * u;
        case Gothic: return a < 0.03 ? 1.10 : a < 0.50 ? 0.80 + 0.20 * (1 - a / 0.50) : a < 0.56 ? 0.76 : 0.52;
        case Needle: return a < 0.03 ? 1.16 : a < 0.16 ? 0.90 + 0.10 * (1 - a / 0.16) : a < 0.34 ? 0.84 : a < 0.58 ? 0.72 : 0.44;
        case Taper: return a < 0.03 ? 1.16 : a < 0.30 ? 1 : a < 0.62 ? 0.90 : a < 0.80 ? 0.76 : 0.40;
        case Feather: return u > 0.35 ? 1 : 0.62 + 0.38 * floor((u + 1) / 1.35 * 6) / 6;
    }
    return 1;
}

static bool within(constant Building &b, float2 p) {
    return p.y < b.height * roof(b.crown, (p.x - b.x) / b.half_);
}

// A lit window one or two characters wide, in rows and columns that follow the building.
static float windows(constant Building &b, float2 p, uint id) {
    float2 g = float2(p.x - b.x, p.y) / float2(0.0334, 0.0500);
    int2 pane = int2(floor(g));
    uint col = uint(pane.x + 512), row = uint(pane.y + 512);
    float2 f = abs(fract(g) - 0.5);
    float on = step(0.74, rnd(col, row, id + 90));
    return on * step(f.x, 0.30) * step(f.y, 0.28) * mix(0.5, 1.0, rnd(row, col, id + 92));
}

// Dark against a bright sky, paler with distance. Brightness in x, and whether there is
// a building here in y.
static float2 buildings(float2 p, float sky) {
    const float line = 0.0125; // three quarters of a character
    // Low streets along the water close the gaps.
    float2 o = float2(0, p.y < 0.07 + 0.07 * rnd(uint(int(floor(p.x / 0.13)) + 512), 3, 5));
    bool behind = o.y > 0; // something dark
    for (uint i = 0; i < sizeof(city) / sizeof(city[0]); i++) {
        constant Building &b = city[i];
        float u = (p.x - b.x) / b.half_;
        if (abs(u) > 1 || !within(b, p)) continue;
        if (b.depth == 2) {
            if (!behind) o = float2(sky * 0.36, 1);
            continue;
        }
        float h = p.y / b.height, a = abs(u), light = windows(b, p, i);
        if (b.crown == Chrysler && h > 0.60 && h < 0.79) {
            // Sunburst arches, one inside another.
            light = step(0.60, fract(length(float2(u / 0.62, (h - 0.60) / 0.185)) * 2.0 + 0.50)) * 0.8;
        } else if (b.crown == Trade && h > 0.10) {
            // Its edges run from the corners of the base to the middle of the roof.
            light = max(light * 0.5, abs(a - 0.90 * (1 - h)) < 0.075 ? 0.60 : 0.0);
        }
        // Where dark stands in front of dark, a lit edge parts them.
        if (behind) {
            if (!within(b, p + float2(0, line * 1.4))) light = max(light, 0.8);
            else if (!within(b, p - float2(line, 0))) light = max(light, 0.5);
        }
        o = float2(light * (b.depth == 1 ? 0.95 : 0.75), 1);
        behind = true;
    }
    return o;
}

// The Brooklyn Bridge, in front of it all. Its towers stand below the time.
static float2 bridge(float2 p) {
    const float tower = 1.52, deck = 0.120, top = 0.45, half_ = 0.11;
    float a = abs(p.x), side = a - tower;
    float2 o = 0;
    // Cables sag between the towers and run down to the shore outside them.
    float t = side < 0 ? a / tower : 1 - side / 0.95;
    float cable = deck + 0.045 + (top - 0.06 - deck) * t * t;
    if (t > 0 && p.y < cable + 0.010 && p.y > deck) {
        if (abs(fract(p.x / 0.0668) - 0.5) < 0.09) o = float2(0.5, 1);
        if (p.y > cable - 0.012) o = float2(1.1, 1);
    }
    if (side < 1.05 && abs(p.y - deck) < 0.017) o = float2(1.0, 1);
    if (abs(side) < half_ && p.y < top) {
        // Granite, with two pointed arches that the sky shows through.
        float q = abs(abs(side) - 0.046);
        if (q < 0.027 && p.y > deck + 0.017 && p.y < top - 0.09 - q * q * 70) return o;
        o = float2(p.y > top - 0.024 || abs(p.y - deck) < 0.017 ? 1.0 : 0.05, 1);
    }
    return o;
}

/// Light, coverage and no bend, so that edges stay straight.
float4 skyline(float2 w) {
    float2 p = float2(w.x, 0.52 - w.y); // up from the waterline
    float depth = -p.y;
    if (depth > 0) { // drawn out in the water
        p = float2(p.x + (noise(float2(p.x * 3, depth * 40)) - 0.5) * 0.06 * saturate(depth * 8), depth * 1.3);
    }
    // The glow of the streets, brightest low down.
    float sky = 0.90 * exp(-p.y * p.y * 0.60);
    float2 c = buildings(p, sky), b = bridge(p);
    if (b.y > 0) c = b;
    if (depth > 0) {
        float ripple = smoothstep(0.35, 0.65, noise(float2(w.x * 1.6, depth * 46)));
        return float4((c.y > 0 ? c.x : sky) * 0.5 * ripple * exp(-depth * 2.4), 1.4, 0, 0);
    }
    return c.y > 0 ? float4(c.x, 1.8, 0, 0) : float4(sky, 1.8 * sky, 0, 0);
}
