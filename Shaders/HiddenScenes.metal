#include <metal_stdlib>
#include "SharedTypes.h"
#include "Noise.h"
using namespace metal;

// Scenes the rain hides. Never shown directly: they only steer the characters.
// Output: light, coverage (above 1 shows through more), sideways bend, vertical bend.

static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}
static float smax(float a, float b, float k) { return -smin(-a, -b, k); }

static float ellipsoid(float3 p, float3 r) {
    float k0 = length(p / r), k1 = length(p / (r * r));
    return k0 * (k0 - 1.0) / max(k1, 1e-4);
}
static float capsule(float3 p, float3 a, float3 b, float ra, float rb) {
    float3 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / dot(ba, ba));
    return length(pa - ba * h) - mix(ra, rb, h);
}
static float2 turn(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

static float box(float3 p, float3 half_, float r) {
    float3 q = abs(p) - half_ + r;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

// A curved row of teeth, grooved between each one.
static float teeth(float3 p, float y, float height) {
    float2 e = p.xz - float2(0, 0.26);
    float row = abs(length(e * float2(1.15, 1)) - 0.42) - 0.045;
    float d = max(max(row, abs(p.y - y) - height), 0.34 - p.z);
    float gap = abs(fract(atan2(e.x, e.y) / 0.27 + 0.5) - 0.5);
    return d * 0.8 + 0.035 * smoothstep(0.34, 0.5, gap);
}

constant float3 lens = float3(0.262, 0.035, 0.60);

// A machine's skull facing +z, about 2.2 units tall. `gape` swings the jaw, in radians.
static float skull(float3 p, float gape) {
    float3 q = float3(abs(p.x), p.yz);
    float d = ellipsoid(p - float3(0, 0.40, -0.16), float3(0.69, 0.71, 0.86));
    // Plate seams over the dome, and a raised spine along the middle.
    float top = smoothstep(0.34, 0.50, p.y);
    d += 0.022 * top * smoothstep(0.030, 0.0, abs(q.x - 0.24 - 0.10 * p.z));
    d += 0.022 * top * smoothstep(0.030, 0.0, abs(p.z + 0.12));
    d -= 0.016 * top * smoothstep(0.09, 0.06, q.x);
    d = smax(d, -ellipsoid(q - float3(0.82, 0.14, 0.24), float3(0.22, 0.30, 0.42)), 0.06); // temple
    d = smin(d, box(p - float3(0, -0.12, 0.36), float3(0.36, 0.32, 0.30), 0.12), 0.10);   // face plate
    d = smin(d, capsule(q, float3(0.05, 0.17, 0.80), float3(0.52, 0.32, 0.50), 0.06, 0.065), 0.04); // brow, drawn down
    d = smax(d, -ellipsoid(q - float3(0.265, 0.03, 0.80), float3(0.195, 0.155, 0.38)), 0.04); // socket
    d = smax(d, -ellipsoid(q - float3(0.055, -0.25, 0.74), float3(0.055, 0.125, 0.24)), 0.025); // nose
    d = smin(d, capsule(q, float3(0.34, -0.16, 0.62), float3(0.66, -0.07, 0.06), 0.07, 0.055), 0.03); // cheek strut
    d = smax(d, -ellipsoid(q - float3(0.50, -0.44, 0.34), float3(0.20, 0.20, 0.44)), 0.04); // hollow below it
    d = min(d, teeth(p, -0.525, 0.085));
    d = min(d, length(q - float3(0.63, -0.16, 0.00)) - 0.115);  // jaw hinge
    d = min(d, length(q - lens) - 0.080);

    // The jaw and its rams swing about the hinge.
    float3 j = p;
    j.yz = turn(p.yz - float2(-0.16, 0), -gape) + float2(-0.16, 0);
    float3 k = float3(abs(j.x), j.yz);
    float jaw = capsule(k, float3(0.60, -0.18, 0.00), float3(0.50, -0.78, 0.14), 0.060, 0.070);
    jaw = smin(jaw, capsule(k, float3(0.50, -0.78, 0.14), float3(0.20, -0.96, 0.58), 0.070, 0.075), 0.05);
    jaw = smin(jaw, box(j - float3(0, -0.94, 0.60), float3(0.20, 0.085, 0.10), 0.05), 0.05);
    jaw = min(jaw, teeth(j, -0.725, 0.085));
    jaw = min(jaw, capsule(k, float3(0.49, -0.22, 0.24), float3(0.34, -0.88, 0.42), 0.024, 0.040));
    d = min(d, jaw);

    // Spine of stacked rings, with a ram each side.
    float ring = 0.022 * sin(p.y * 42);
    d = min(d, (capsule(p, float3(0, -0.35, -0.26), float3(0, -1.9, -0.34), 0.15, 0.17) + ring) * 0.8);
    d = min(d, capsule(q, float3(0.34, -0.32, -0.22), float3(0.40, -1.7, -0.10), 0.030, 0.055));
    return d;
}

constant float gape = 0.38;

// From the scene into the skull's own space: turned a little, chin up.
static float3 toSkull(float3 p) {
    p.y -= 0.02;
    p.xz = turn(p.xz, 0.05);
    p.yz = turn(p.yz, 0.05);
    return p;
}

static float distanceTo(float3 p) { return skull(toSkull(p), gape); }

static float3 normalAt(float3 p) {
    const float2 e = float2(1, -1) * 0.004;
    return normalize(e.xyy * distanceTo(p + e.xyy) + e.yyx * distanceTo(p + e.yyx)
                   + e.yxy * distanceTo(p + e.yxy) + e.xxx * distanceTo(p + e.xxx));
}

static float shadow(float3 p, float3 l) {
    float s = 1, d = 0.05;
    for (int i = 0; i < 14 && d < 2.0; i++) {
        float h = distanceTo(p + l * d);
        s = min(s, 8 * h / d);
        if (s < 0.01) break;
        d += clamp(h, 0.04, 0.25);
    }
    return saturate(s);
}

static float4 machine(float2 w) {
    float3 ro = float3(0, 0, 5.2);
    float3 rd = normalize(float3(w.x, -w.y, -3.45));
    float z = 3.4, nearest = 1e3, eye = 1e3;
    bool hit = false;
    for (int i = 0; i < 84 && z < 7.6; i++) {
        float3 p = ro + rd * z;
        float d = distanceTo(p);
        nearest = min(nearest, d);
        float3 h = toSkull(p);
        eye = min(eye, length(float3(abs(h.x), h.yz) - lens));
        if (d < 0.003) { hit = true; break; }
        z += d * 0.85;
    }
    // Closest approach of this ray to either lens: a hot pupil in a dark ring.
    float offAxis = 1e3;
    float3 o = toSkull(ro), dir = normalize(toSkull(ro + rd) - o);
    for (int i = -1; i <= 1; i += 2) {
        float3 c = lens * float3(i, 1, 1) - o;
        offAxis = min(offAxis, length(c - dir * dot(c, dir)));
    }
    float core = max(smoothstep(0.052, 0.030, offAxis), 0.72 * smoothstep(0.012, 0.0, abs(offAxis - 0.072)));
    float glow = (2.6 * smoothstep(0.088, 0.072, eye) * smoothstep(0.55, 1.0, core) + 0.50 * exp(-max(eye - 0.07, 0.0) * 15));
    // Soft falloff past the edge, so there is never an outline.
    if (!hit) return float4(glow, saturate(0.85 * exp(-nearest * 11) + glow), 0, 0);
    float3 p = ro + rd * z, n = normalAt(p);
    float ao = saturate(distanceTo(p + n * 0.12) / 0.12) * 0.5
             + saturate(distanceTo(p + n * 0.35) / 0.35) * 0.5;

    // Bare metal: tight highlights from above, a cold edge, and deep black between.
    float3 key = normalize(float3(-0.42, 0.72, 0.85));
    float3 low = normalize(float3(0.80, -0.35, 0.50));
    float3 r = reflect(rd, n);
    float lit = shadow(p, key);
    float light = (0.42 * pow(saturate(dot(n, key)), 1.3) + 0.75 * pow(saturate(dot(r, key)), 7.0)) * lit;
    light += (0.30 * saturate(dot(n, low)) + 0.50 * pow(saturate(dot(r, low)), 6.0)) * ao;
    light += 0.42 * pow(1 - saturate(dot(n, -rd)), 3.0) * (0.35 + 0.65 * saturate(n.y));
    light = (light + 0.05) * mix(0.10, 1.0, ao * ao);
    // Teeth: pale, with dark gaps the rain's grid can show.
    float3 h = toSkull(p);
    for (int row = 0; row < 2; row++) {
        float3 m = h;
        if (row == 1) m.yz = turn(h.yz - float2(-0.16, 0), -gape) + float2(-0.16, 0);
        float2 e = m.xz - float2(0, 0.26);
        float inside = smoothstep(0.105, 0.080, abs(m.y - (row ? -0.725 : -0.525))) * step(0.33, m.z) * smoothstep(0.50, 0.44, length(e * float2(1.15, 1)) - 0.04);
        float gap = smoothstep(0.26, 0.42, abs(fract(atan2(e.x, e.y) / 0.27 + 0.5) - 0.5));
        light = mix(light, (light * 1.3 + 0.26 * ao) * (1 - 0.92 * gap), inside);
    }
    return float4(light + glow, 1, n.x, n.y);
}

// MARK: - The time

// Text arrives as (letters, soft halo), covering 2 x 1 units.
static float2 words(texture2d<float> text, float2 w) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    return text.sample(s, float2(w.x * 0.5 + 0.5, w.y + 0.5)).rg;
}

// MARK: - Skyline

struct Tower { float mask, light, edge; };

static Tower towers(float2 p, float width, float base, float spread, uint salt) {
    Tower o = { 0, 0, 0 };
    // Two offset rows, so roofs overlap unevenly.
    for (uint k = 0; k < 2; k++) {
        float x = p.x / width + 0.5 * k + rnd(salt, k, 1);
        int id = int(floor(x));
        uint uid = uint(id + 4096);
        float f = fract(x), r = rnd(uid, salt + k, 2), r2 = rnd(uid, salt + k, 3);
        float w = mix(0.55, 0.92, r2);
        float roof = base + spread * (0.15 + 0.85 * r * r) * mix(0.5, 1.15, exp(-p.x * p.x * 0.12));
        float side = (f - 0.5) * 2;
        if (r2 < 0.45 && abs(side) > w * 0.55) roof *= 0.80; // setback
        if (r > 0.72 && abs(side) < 0.06) roof += spread * 0.20; // mast
        if (abs(side) > w || p.y > roof) continue;
        // One face catches light, the other does not. Windows are two characters wide.
        float corner = mix(-0.35, 0.35, rnd(uid, salt + k, 4)) * w;
        bool lit = side > corner;
        int2 pane = int2(floor(float2(p.x / 0.0334, p.y / 0.050)));
        float on = step(0.66, rnd(uint(pane.x + 8192), uint(pane.y + 512), salt + 9) * 0.7 + rnd(uid, uint(pane.y + 512), salt + 7) * 0.4);
        float2 g = abs(fract(float2(p.x / 0.0334, p.y / 0.050)) - 0.5);
        float glass = on * step(g.x, 0.42) * step(g.y, 0.34);
        o.mask = 1;
        o.light = (lit ? 0.08 : 0.0) + glass * (lit ? 1.0 : 0.55) * mix(0.35, 1.0, rnd(uint(pane.x + 8192), uint(pane.y + 512), salt + 11));
        o.edge = smoothstep(0.045, 0.0, roof - p.y) * 0.60 + (lit ? 0.20 : 0.0) * smoothstep(0.5, 1.0, side / w);
    }
    return o;
}

static float4 skylineAbove(float2 p) {
    // Glow behind the city, and something enormous standing in it.
    float glow = exp(-p.y * 0.80) * exp(-p.x * p.x * 0.03) * 0.95;
    float2 g = (p - float2(1.10, 0.0)) / 1.32;
    float head = length((g - float2(0, 0.905)) * float2(1.22, 1)) - 0.108;
    float neck = length(max(abs(g - float2(0, 0.77)) - float2(0.035, 0.06), 0)) - 0.02;
    float chest = length(max(abs(g - float2(0, 0.30)) - float2(0.15 + 0.05 * g.y, 0.36), 0)) - 0.075;
    float arms = length(float2(max(abs(abs(g.x) - 0.275 + 0.02 * g.y) - 0.02, 0.0), max(g.y - 0.60, 0.0))) - 0.035;
    float body = smin(smin(head, neck, 0.05), smin(chest, arms, 0.05), 0.07);
    float giant = smoothstep(0.018, -0.022, body);
    float light = glow * mix(1, 0.05, giant), cover = saturate(glow * 2.6 + giant);
    const float width[3] = { 0.26, 0.38, 0.55 }, base[3] = { 0.22, 0.10, 0.03 }, spread[3] = { 1.00, 0.80, 0.42 };
    float bend = 0;
    for (uint i = 0; i < 3; i++) {
        Tower w = towers(p, width[i], base[i], spread[i], 31 + i * 17);
        if (w.mask > 0) {
            float haze = float(2 - i) * 0.5;
            light = w.light * mix(1.0, 0.45, haze) + glow * 0.14 * haze + w.edge * mix(0.6, 1.2, haze);
            bend = w.edge * 0.6;
            cover = 1;
        }
    }
    return float4(light, cover, bend, 0);
}

static float4 skyline(float2 w) {
    float2 p = float2(w.x, 0.52 - w.y); // up from the waterline
    if (p.y >= 0) return skylineAbove(p);
    // Black water with broken reflections.
    float depth = -p.y;
    float2 r = float2(p.x + (noise(float2(p.x * 3, depth * 40)) - 0.5) * 0.12 * saturate(depth * 6), depth * 1.5);
    float4 c = skylineAbove(r);
    float broken = 0.25 + 0.75 * noise(float2(p.x * 1.6, depth * 40));
    return float4(c.x * 0.85 * broken * exp(-depth * 1.9), 0.94, c.z * 0.4, 0);
}

// Drawn once per appearance, since nothing in it moves. The rain does.
fragment float4 hiddenScene(float4 pos [[position]], constant HiddenUniforms &u [[buffer(0)]],
                            constant float2 &pixels [[buffer(1)]], texture2d<float> text [[texture(0)]]) {
    float2 w = u.origin + pos.xy / pixels * u.size;
    float4 c = 0;
    if (u.withCity) c = skyline(w) * float4(1.2, 1.5, 1, 1);
    float2 m = w - u.machineCentre;
    if (u.withMachine && abs(m.x) < 1.7) c = machine(m);
    // The time sits in front, in a pocket of darkness.
    float2 t = words(text, w - u.textCentre);
    float halo = saturate(t.y * 1.6);
    return float4(max(c.x * (1 - halo), t.x), max(c.y, halo * 1.38), c.zw * (1 - halo));
}

// Smooths the bend, so characters flow over a surface instead of tearing.
fragment float4 hiddenBlur(float4 pos [[position]], constant float2 &texel [[buffer(0)]],
                           constant float2 &stepSize [[buffer(1)]], texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 c = 0;
    float total = 0;
    for (int i = -6; i <= 6; i++) {
        float k = exp(-float(i * i) / 14.0);
        float4 v = src.sample(s, pos.xy * texel + stepSize * i);
        c += k * v;
        total += k;
    }
    return c / total;
}
