#include <metal_stdlib>
using namespace metal;

// Mirrors TestPatternScene.Uniforms.
struct TestUniforms {
    float2 sliceOrigin, sliceSize, canvas, pixels, panelPixels;
    float time, pointsPerMM;
    uint leftNeighbour, rightNeighbour;
    float seedHue, confirmed;
};

// How much of a pixel a stroke of `width` covers, given distance from its centre.
static float stroke(float d, float width, float px) {
    return saturate((width * 0.5 - abs(d)) / px + 0.5);
}

static float segment(float2 p, float2 a, float2 b, float width, float px) {
    float2 ab = b - a;
    float t = saturate(dot(p - a, ab) / dot(ab, ab));
    return stroke(length(p - a - ab * t), width, px);
}

// Box-filtered stripes, one panel pixel on and one off, so both drawing sizes
// ask for the same picture.
static float stripes(float x, float footprint) {
    auto integral = [](float t) { return floor(t / 2) + min(fmod(t, 2.0f), 1.0f); };
    return (integral(x + footprint * 0.5) - integral(x - footprint * 0.5)) / footprint;
}

fragment float4 testPatternFragment(float4 pos [[position]],
                                    constant TestUniforms &u [[buffer(0)]],
                                    texture2d<float> labels [[texture(0)]]) {
    float2 local = pos.xy / u.pixels * u.sliceSize;   // this display, in points
    float2 p = local + u.sliceOrigin;                 // shared canvas, in points
    float px = u.sliceSize.x / u.pixels.x;            // one pixel, in points
    float3 c = float3(0.043, 0.059, 0.078);

    float2 centre = u.canvas * 0.5;
    float2 g = abs(fract((p - centre) / 160 + 0.5) - 0.5) * 160;
    c = mix(c, float3(0.13, 0.17, 0.21), max(stroke(g.x, 1.5, px), stroke(g.y, 1.5, px)));

    c = mix(c, float3(0.91, 0.70, 0.29), stroke(length(p - centre) - 560, 6, px));

    // The line that must cross the gap, corner to corner.
    c = mix(c, float3(1), segment(p, float2(0, u.canvas.y - 60), float2(u.canvas.x, 60), 6, px));

    // One clock: a bar that sweeps the whole canvas every 8 s.
    float sweep = fract(u.time / 8) * (u.canvas.x + 400) - 200;
    c = mix(c, float3(0.31, 0.82, 0.65), stroke(p.x - sweep, 10, px));

    // Level check: these should run straight across.
    for (int i = 0; i < 2; i++) {
        float y = i == 0 ? 40 : u.sliceSize.y - 40;
        bool nearSeam = (u.leftNeighbour && local.x < 200) || (u.rightNeighbour && local.x > u.sliceSize.x - 200);
        if (nearSeam) c = mix(c, float3(0.45, 0.70, 1.0), stroke(local.y - y, 4, px));
    }

    // Gap ruler: line i is straight if the real gap is 2i mm.
    const float3 tints[3] = { float3(1), float3(1.0, 0.80, 0.35), float3(0.45, 0.95, 0.75) };
    bool nearRuler = (u.rightNeighbour && local.x > u.sliceSize.x - 210) || (u.leftNeighbour && local.x < 210);
    for (int i = 0; nearRuler && i < 16; i++) {
        float y = 230 + i * 64;
        if (u.rightNeighbour) {
            float2 end = float2(u.sliceSize.x, y);
            c = mix(c, tints[i % 3], segment(local, end + float2(20, -20), end + float2(-200, 200), 4, px));
        }
        if (u.leftNeighbour) {
            float2 start = float2(0, y - 2 * i * u.pointsPerMM);
            c = mix(c, tints[i % 3], segment(local, start + float2(-20, 20), start + float2(200, -200), 4, px));
        }
    }

    // Sharpness patch: vertical then horizontal stripes, in panel pixels.
    float2 patchOrigin = float2(u.leftNeighbour ? 1650 : 270, 1075);
    float2 q = local - patchOrigin;
    if (all(q >= 0) && q.x < 420 && q.y < 120) {
        float2 panel = pos.xy / u.pixels * u.panelPixels;
        float2 footprint = u.panelPixels / u.pixels;
        c = q.x < 200 ? float3(stripes(panel.x, footprint.x))
          : q.x > 220 ? float3(stripes(panel.y, footprint.y)) : c;
    }

    // A swatch coloured by the shared seed; it must match on both displays.
    float2 s = local - float2(u.leftNeighbour ? 1500 : 120, 175);
    if (all(s >= 0) && s.x < 300 && s.y < 16) c = 0.55 + 0.45 * cos(6.2832 * (u.seedHue + float3(0, 0.33, 0.67)));

    // Green while macOS confirms our frames reach the screen, red when it stops.
    float dot = saturate((24 - length(s - float2(350, 8))) / px + 0.5);
    c = mix(c, u.confirmed > 0 ? float3(0.2, 0.85, 0.4) : float3(1, 0.15, 0.1), dot);

    float text = labels.sample(sampler(filter::linear), pos.xy / u.pixels).r;
    return float4(mix(c, float3(1), text), 1);
}
