#include <metal_stdlib>
#include "SharedTypes.h"
#include "Noise.h"
using namespace metal;
// For each shape (tube, bend, ball, collar). PipesScene builds its meshes to match.
// More sides than this only make slivers, which are slow to shade.
constant uint sidesOf[4] = { 20, 20, 32, 24 }, ringsOf[4] = { 1, 10, 16, 7 };

constexpr sampler smooth(filter::linear, address::clamp_to_edge);
constexpr sampler inVolume(filter::linear, address::clamp_to_zero);

// MARK: - Geometry

struct Point { float3 position, normal, along; float around, gone; };

// 0 while a pipe is whole, 1 once it has dissolved, in the order the pipes grew.
// `t` runs along the piece, so each one meets the next at the same width.
static float goneAt(PipePiece p, float t, constant PipesUniforms &u) {
    return saturate((u.dissolve * 1.35 - p.extra.z - p.extra.w * t) / 0.33);
}

// Rings per shape match the meshes in PipesScene. `u` runs along, `v` around.
static Point pipePoint(PipePiece p, uint shape, uint id, constant PipesUniforms &u) {
    uint sides = sidesOf[shape], ring = id / (sides + 1), side = id % (sides + 1);
    float a = float(side) / sides * 2 * M_PI_F;
    float grown = saturate((u.time - p.corner.w) / max(p.extra.x, 1e-3));
    // Dissolving thins it ever faster, so nothing lingers as a hairline.
    float gone = goneAt(p, shape < 2 ? float(ring) / ringsOf[shape] : 0.5, u);
    float radius = p.start.w * (1 - gone * gone);

    float3 s = p.start.xyz, e = p.end.xyz, centre, along, bent = 0;
    if (shape == 1) {
        float3 o = s + e - p.corner.xyz;
        float t = float(ring) / ringsOf[1] * grown * M_PI_F / 2;
        centre = o + cos(t) * (s - o) + sin(t) * (e - o);
        along = normalize(-sin(t) * (s - o) + cos(t) * (e - o));
        bent = normalize(cross(s - o, e - o));
    } else if (shape == 2) {
        centre = s;
        along = float3(0, 1, 0);
    } else {
        centre = mix(s, e, float(ring) * grown);
        along = normalize(e - s);
    }
    float3 side1 = shape == 1 ? bent : normalize(cross(along, abs(along.y) > 0.5 ? float3(0, 0, 1) : float3(0, 1, 0)));
    float3 side2 = cross(along, side1);
    float3 out = cos(a) * side1 + sin(a) * side2;

    Point r;
    r.along = along;
    r.around = a;
    r.gone = gone;
    r.normal = out;
    if (shape == 2) {
        // Swells into place with a slight overshoot.
        float g = grown - 1;
        radius *= 1 + 2.2 * g * g * g + 1.2 * g * g;
        float t = (1 - float(ring) / ringsOf[2]) * M_PI_F; // the same way along as a tube, so it faces the same way
        r.normal = sin(t) * out + cos(t) * along;
        r.position = centre + r.normal * radius;
    } else if (shape == 3) {
        // A bevelled band: profile of (along, out, normal along, normal out).
        const float4 profile[8] = {
            { -1.0, 0.70, -1, 0 }, { -1.0, 0.90, -1, 0 }, { -0.97, 0.955, -0.8, 0.6 }, { -0.80, 1.0, 0, 1 },
            { 0.80, 1.0, 0, 1 }, { 0.97, 0.955, 0.8, 0.6 }, { 1.0, 0.90, 1, 0 }, { 1.0, 0.70, 1, 0 } };
        float4 q = profile[ring];
        float open = mix(0.72, 1.0, grown * grown * (3 - 2 * grown));
        r.normal = normalize(q.z * along + q.w * out);
        r.position = (s + e) * 0.5 + along * q.x * length(e - s) * 0.5 + out * radius * q.y * open;
    } else {
        r.position = centre + out * radius;
    }
    return r;
}

struct PipeVarying {
    float4 clip [[position]];
    float3 position, normal, along;
    float around, distance;
    uint finish [[flat]];
    float shade [[flat]];
    float left; // how much is left while dissolving
};

vertex PipeVarying pipeVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                              constant PipesUniforms &u [[buffer(0)]], const device PipePiece *pieces [[buffer(1)]],
                              constant uint &shape [[buffer(3)]]) {
    PipePiece piece = pieces[instance];
    Point p = pipePoint(piece, shape, id, u);
    PipeVarying v;
    v.position = p.position;
    v.normal = p.normal;
    v.along = p.along;
    v.around = p.around;
    v.distance = piece.extra.y + dot(p.position - piece.start.xyz, p.along);
    v.finish = uint(piece.end.w);
    v.shade = shape == 2 ? 1 : 0;
    v.left = 1 - smoothstep(0.86, 0.985, p.gone);
    v.clip = u.time < piece.corner.w || goneAt(piece, 1, u) > 0.985 ? float4(0, 0, -1, 1) : u.viewProjection * float4(p.position, 1);
    return v;
}

vertex float4 pipeShadowVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                               constant PipesUniforms &u [[buffer(0)]], const device PipePiece *pieces [[buffer(1)]],
                               constant uint &shape [[buffer(3)]]) {
    PipePiece piece = pieces[instance];
    Point p = pipePoint(piece, shape, id, u);
    return u.time < piece.corner.w || goneAt(piece, 1, u) > 0.985 ? float4(0, 0, -1, 1) : u.light * float4(p.position, 1);
}
fragment void pipeShadowFragment() {}

// Which grid cells hold pipe, and its colour, eased in as each cell fills.
kernel void pipeVolume(uint3 id [[thread_position_in_grid]], constant PipesUniforms &u [[buffer(0)]],
                       const device float4 *cells [[buffer(1)]], texture3d<float, access::write> out [[texture(0)]]) {
    float4 c = cells[id.x + uint(u.grid.x) * (id.y + uint(u.grid.y) * id.z)];
    float filled = c.w < 0 ? 0 : saturate((u.time - c.w) * 3);
    filled *= 1 - saturate((u.dissolve * 1.35 - c.w / 62) / 0.35);
    out.write(float4(c.rgb * filled, filled), id);
}

// MARK: - Studio

static float softbox(float3 d, float3 facing, float3 right, float2 halfSize, float blur) {
    float t = dot(d, facing);
    if (t < 0.02) return 0;
    float3 up = cross(facing, right);
    float2 p = float2(dot(d, right), dot(d, up)) / t;
    float2 e = smoothstep(halfSize + blur, halfSize - blur, abs(p));
    // Spread light keeps its total as the edges soften.
    return e.x * e.y * mix(1.0, 0.55, saturate(blur));
}

// What a surface sees of the room: large softboxes in near-darkness.
static float3 studio(float3 d, float roughness, float3 tint) {
    float blur = 0.035 + roughness * 1.3;
    float3 c = mix(float3(0.030), float3(0.105), smoothstep(-0.7, 0.9, d.y)) * tint;
    c += float3(1.0, 0.975, 0.94) * 5.2 * softbox(d, normalize(float3(-0.42, 0.78, 0.62)), normalize(float3(0.83, 0.45, 0)), float2(0.78, 0.36), blur);
    c += tint * 2.6 * softbox(d, normalize(float3(0.93, 0.12, 0.42)), normalize(float3(0.42, 0, -0.93)), float2(0.16, 0.95), blur);
    c += tint * 1.5 * softbox(d, normalize(float3(-0.95, -0.05, 0.22)), normalize(float3(0.22, 0, 0.95)), float2(0.12, 1.1), blur);
    c += float3(0.55) * softbox(d, normalize(float3(0.15, -0.72, 0.68)), float3(1, 0, 0), float2(1.6, 0.16), blur);
    return c;
}

static float4 neighbourhood(texture3d<half> volume, float3 p, constant PipesUniforms &u) {
    return float4(volume.sample(inVolume, p / float3(u.grid.xyz) + 0.5));
}

// How open the space around a point is.
static float openness(texture3d<half> volume, float3 p, float3 n, constant PipesUniforms &u) {
    float hidden = 0;
    hidden += neighbourhood(volume, p + n * 0.75, u).a * 0.42;
    hidden += neighbourhood(volume, p + n * 1.30, u).a * 0.34;
    hidden += neighbourhood(volume, p + n * 2.20, u).a * 0.24;
    return saturate(1 - hidden * 0.95);
}

// Nearby pipes as soft shapes in a reflection, and how much of the room is left behind them.
static float4 nearby(texture3d<half> volume, float3 p, float3 d, constant PipesUniforms &u) {
    float3 seen = 0;
    float clear = 1;
    for (int i = 0; i < 6 && clear > 0.05; i++) {
        float4 v = neighbourhood(volume, p + d * (0.95 + i * 0.72), u);
        float a = saturate(v.a * 0.75);
        seen += clear * a * (v.rgb / max(v.a, 0.01));
        clear *= 1 - a;
    }
    // Neighbours are roughly lit from above.
    return float4(seen * (0.22 + 0.26 * saturate(0.8 - d.y * 0.5)), clear);
}
static float3 room(float3 p, float3 d, float roughness, constant PipesUniforms &u) {
    float q = p.y + d.y * 6, wall = smoothstep(0.0, -0.5, d.z);
    return mix(studio(d, roughness, u.tint.rgb), u.wall.rgb * (0.8 + 0.5 * saturate(q * 0.1)), wall * 0.85);
}
static float3 reflection(texture3d<half> volume, float3 p, float3 d, float roughness, constant PipesUniforms &u) {
    float4 s = nearby(volume, p, d, u);
    return s.rgb + s.a * room(p, d, roughness, u);
}

// Soft shadow: wider the further the thing casting it is.
static float sunlight(depth2d<float> map, float3 p, float2 pixel, constant PipesUniforms &u) {
    float4 c = u.light * float4(p, 1);
    float2 uv = c.xy * float2(0.5, -0.5) + 0.5;
    if (any(uv < 0) || any(uv > 1)) return 1;
    constexpr sampler point(filter::nearest, address::clamp_to_edge);
    constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float2 perUnit = float2(length(float3(u.light[0][0], u.light[1][0], u.light[2][0])),
                            length(float3(u.light[0][1], u.light[1][1], u.light[2][1]))) * 0.5;
    float depthPerUnit = length(float3(u.light[0][2], u.light[1][2], u.light[2][2]));
    float spin = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) * 2 * M_PI_F;
    float blockers = 0, count = 0;
    for (int i = 0; i < 6; i++) {
        float r = sqrt((i + 0.5) / 6), a = i * 2.39996 + spin;
        float d = map.sample(point, uv + float2(cos(a), sin(a)) * r * 0.75 * perUnit);
        if (d < c.z - 0.0008) { blockers += d; count += 1; }
    }
    if (count == 0) return 1;
    float gap = (c.z - blockers / count) / depthPerUnit;
    float width = clamp(gap * 0.085, 0.03, 0.6);
    float lit = 0;
    for (int i = 0; i < 10; i++) {
        float r = sqrt((i + 0.5) / 10), a = i * 2.39996 + spin;
        lit += map.sample_compare(compare, uv + float2(cos(a), sin(a)) * r * width * perUnit, c.z - 0.0006);
    }
    return lit / 10;
}

static float schlick(float f0, float cosine) { return f0 + (1 - f0) * pow(1 - saturate(cosine), 5.0); }

static float2 wallHalf(constant PipesUniforms &u) { return float2(float(u.grid.x) / 2 + 8, 12); }
static float wallPool(float2 at, constant PipesUniforms &u) {
    float2 p = at / float2(u.grid.x * 0.5, 9) * float2(0.75, 0.85) + float2(0.12, -0.25);
    return exp(-dot(p, p));
}
// The wall with its shadows. Pipes fade into this as they dissolve.
static float3 wallColour(texture2d<float> light, float2 at, constant PipesUniforms &u) {
    float lit = light.sample(smooth, at / wallHalf(u) * 0.5 + 0.5).r;
    return u.wall.rgb * (0.30 + 2.1 * wallPool(at, u) * mix(0.22, 1.0, lit));
}

fragment float4 pipeFragment(PipeVarying v [[stage_in]], constant PipesUniforms &u [[buffer(0)]],
                             constant PipeFinish *finishes [[buffer(2)]],
                             texture3d<half> volume [[texture(0)]], depth2d<float> shadows [[texture(1)]],
                             texture2d<float> wallLight [[texture(2)]]) {
    PipeFinish f = finishes[v.finish];
    float3 n = normalize(v.normal), e = normalize(u.camera.xyz - v.position), l = u.lightDirection.xyz;
    float open = openness(volume, v.position, n, u);
    float lit = dot(n, l) <= 0 ? 0 : sunlight(shadows, v.position + n * 0.02, v.clip.xy, u);
    float facing = saturate(dot(n, e));
    float3 base = f.colour.rgb, c;
    float3 sun = float3(1.0, 0.975, 0.94) * 2.5 * saturate(dot(n, l)) * lit;

    if (f.kind < 0.5) {
        // Enamel: coloured body under a clear glossy coat.
        float3 fill = studio(n, 1.0, u.tint.rgb) * 0.42 + float3(0.10) * u.tint.rgb;
        c = base * (sun * 0.75 + fill * open);
        float coat = schlick(0.045, facing);
        float3 r = reflect(-e, n);
        c = mix(c, reflection(volume, v.position, r, 0.05, u) * mix(0.35, 1.0, open), coat);
        // The coat still catches the key light where it is not shadowed.
    } else {
        float3 r = 0;
        if (f.kind < 1.5) {
            r = reflection(volume, v.position, reflect(-e, n), f.roughness, u);
        } else {
            // Brushed along its length: highlights smear around the pipe.
            float3 across = normalize(cross(n, normalize(v.along)));
            float scratch = v.shade > 0 ? noise(v.position.xz * float2(90, 90)) : noise(float2(v.around * 46, v.distance * 1.6));
            scratch = mix(0.5, scratch, saturate(1.6 - length(fwidth(v.position)) * 40));
            for (int i = -2; i <= 2; i++) {
                float3 m = normalize(n + across * (i * 0.15 + (scratch - 0.5) * 0.18));
                r += reflection(volume, v.position, reflect(-e, m), f.roughness * 0.55, u) * (i == 0 ? 0.28 : abs(i) == 1 ? 0.22 : 0.14);
            }
            r *= 0.82 + 0.36 * scratch;
        }
        float3 tint = mix(base, float3(1), pow(1 - facing, 5.0) * 0.9);
        c = tint * (r * mix(0.30, 1.0, open) * mix(0.62, 1.0, lit) + sun * 0.05);
    }
    if (v.left < 1) c = mix(wallColour(wallLight, v.position.xy, u), c, v.left);
    return float4(c * u.fade, 1);
}

struct GlassOut {
    float4 light [[color(0), index(0)]];
    float4 through [[color(0), index(1)]];
};

// Glass is cheaper than the rest: one shadow read, and no neighbours in its far wall.
fragment GlassOut glassFragment(PipeVarying v [[stage_in]], bool front [[front_facing]],
                                constant PipesUniforms &u [[buffer(0)]], constant PipeFinish *finishes [[buffer(2)]],
                                texture3d<half> volume [[texture(0)]], depth2d<float> shadows [[texture(1)]]) {
    PipeFinish f = finishes[v.finish];
    float3 n = normalize(v.normal), e = normalize(u.camera.xyz - v.position);
    if (dot(n, e) < 0) n = -n;
    float facing = saturate(dot(n, e));
    float open = openness(volume, v.position, n, u);
    // The wall of the tube is thicker to look through near its edge.
    float path = min(0.55 / max(facing, 0.12), 3.2);
    float3 through = pow(f.colour.rgb, float3(path)) * (1 - 0.5 * pow(1 - facing, 3.0));
    float mirror = schlick(0.05, facing);
    float3 d = reflect(-e, n), r = front ? reflection(volume, v.position, d, 0.03, u) : room(v.position, d, 0.03, u) * 0.8;
    float4 at = u.light * float4(v.position + n * 0.05, 1);
    constexpr sampler compare(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float lit = shadows.sample_compare(compare, at.xy * float2(0.5, -0.5) + 0.5, at.z - 0.0006);
    GlassOut o;
    // A little light caught inside the tint gives it body.
    float3 glow = f.colour.rgb * f.colour.rgb * (0.05 + 0.10 * lit * saturate(dot(n, u.lightDirection.xyz) * 0.5 + 0.5)) * open;
    o.light = float4((r * mirror * mix(0.4, 1.0, open) * (front ? 1.0 : 0.5) + glow * 0.6) * u.fade * v.left, 1);
    o.through = float4(mix(float3(1), through * (1 - mirror), v.left), 1);
    return o;
}

// MARK: - Backdrop

struct WallVarying { float4 clip [[position]]; float3 position; };

vertex WallVarying wallVertex(uint id [[vertex_id]], constant PipesUniforms &u [[buffer(0)]]) {
    const float2 corner[6] = { { -1, -1 }, { 1, -1 }, { -1, 1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } };
    WallVarying v;
    v.position = float3(corner[id] * float2(u.grid.x, 24), u.wall.w);
    v.clip = u.viewProjection * float4(v.position, 1);
    return v;
}

// Shadows on the wall are wide and soft, so they are worked out once per small
// patch of wall instead of for every pixel.
fragment float wallLightFragment(float4 pos [[position]], constant PipesUniforms &u [[buffer(0)]],
                                 constant float2 &texel [[buffer(1)]], depth2d<float> shadows [[texture(0)]]) {
    float2 p = (pos.xy * texel * 2 - 1) * wallHalf(u);
    return sunlight(shadows, float3(p, u.wall.w), pos.xy, u);
}

fragment float4 wallFragment(WallVarying v [[stage_in]], constant PipesUniforms &u [[buffer(0)]],
                             texture3d<half> volume [[texture(0)]], depth2d<float> shadows [[texture(1)]],
                             texture2d<float> wallLight [[texture(2)]]) {
    // Pipes close to the wall darken it and lend it their colour.
    float4 near = neighbourhood(volume, v.position + float3(0, 0, 2.4), u) * 0.6 + neighbourhood(volume, v.position + float3(0, 0, 3.8), u) * 0.4;
    float pool = wallPool(v.position.xy, u);
    float3 c = wallColour(wallLight, v.position.xy, u) * (1 - 0.35 * near.a);
    c += near.rgb * u.wall.rgb * 0.8 * pool;
    return float4(c * u.fade, 1);
}

// MARK: - Finishing

static float viewDistance(float depth, constant PipesUniforms &u) {
    return u.near * u.far / (u.far - depth * (u.far - u.near));
}

// Blur radius in full-size pixels. Kept small: just enough to give depth.
static float blurAt(float depth, constant PipesUniforms &u) {
    float d = viewDistance(depth, u);
    return min(abs(d - u.focus) / d * 34, 7.0) * u.pixels.y / 2160;
}

// Half-size colour with each pixel's blur beside it, so the blur reads one texture.
fragment float4 pipesPack(float4 pos [[position]], constant PipesUniforms &u [[buffer(0)]],
                          texture2d<float> colour [[texture(0)]], depth2d<float> depth [[texture(1)]]) {
    float2 uv = pos.xy * 2 / u.pixels;
    return float4(min(colour.sample(smooth, uv).rgb, 12.0), blurAt(depth.sample(smooth, uv), u));
}

fragment float4 pipesSoft(float4 pos [[position]], constant PipesUniforms &u [[buffer(0)]],
                          texture2d<float> packed [[texture(0)]]) {
    float scale = u.pixels.y / 2160;
    float2 texel = 1 / u.pixels, uv = pos.xy * 2 * texel;
    float4 here = packed.sample(smooth, uv);
    float own = here.a;
    if (own < 0.5 * scale) return here; // in focus: the sharp picture is used here
    float4 c = float4(here.rgb, 1);
    for (int i = 0; i < 16; i++) {
        float r = sqrt((i + 0.5) / 16) * 7.0 * scale, a = i * 2.39996;
        float4 t = packed.sample(smooth, uv + float2(cos(a), sin(a)) * r * texel);
        // A sample only spreads as far as its own blur, so sharp edges stay put.
        float k = smoothstep(r - 1.2, r + 0.6, min(t.a, max(own, 0.5) * 1.6));
        c += float4(t.rgb, 1) * k;
    }
    return float4(c.rgb / c.a, own);
}

// Khronos PBR Neutral: keeps paint colours true and only rolls off highlights.
static float3 neutral(float3 c) {
    const float start = 0.8 - 0.04, desaturation = 0.15;
    float x = min(c.r, min(c.g, c.b));
    c -= x < 0.08 ? x - 6.25 * x * x : 0.04;
    float peak = max(c.r, max(c.g, c.b));
    if (peak < start) return c;
    float d = 1 - start, limited = 1 - d * d / (peak + d - start);
    c *= limited / peak;
    return mix(c, float3(limited), 1 - 1 / (desaturation * (peak - limited) + 1));
}

// Catmull-Rom in five reads. Keeps edges crisp when drawing below full size.
static float3 enlarge(texture2d<float> t, float2 uv, float2 size) {
    float2 p = uv * size, m = floor(p - 0.5) + 0.5, f = p - m;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f), w = w1 + w2;
    float2 a = (m - 1) / size, b = (m + w2 / w) / size, c = (m + 2) / size;
    float4 s = float4(t.sample(smooth, b).rgb, 1) * w.x * w.y;
    s += float4(t.sample(smooth, float2(b.x, a.y)).rgb, 1) * w.x * w0.y + float4(t.sample(smooth, float2(b.x, c.y)).rgb, 1) * w.x * w3.y;
    s += float4(t.sample(smooth, float2(a.x, b.y)).rgb, 1) * w0.x * w.y + float4(t.sample(smooth, float2(c.x, b.y)).rgb, 1) * w3.x * w.y;
    return max(s.rgb / s.a, 0.0);
}

fragment float4 pipesFinish(float4 pos [[position]], constant PipesUniforms &u [[buffer(0)]],
                            texture2d<float> colour [[texture(0)]], texture2d<float> soft [[texture(1)]],
                            texture2d<float> bloom [[texture(2)]], depth2d<float> depth [[texture(3)]],
                            constant float2 &screen [[buffer(1)]]) {
    float2 uv = pos.xy / screen;
    float4 blurred = soft.sample(smooth, uv);
    float own = blurAt(depth.sample(smooth, uv), u) * 2160 / u.pixels.y;
    float k = smoothstep(0.8, 2.4, own);
    float3 c = k < 1 ? mix(enlarge(colour, uv, u.pixels), blurred.rgb, k) : blurred.rgb;
    c = mix(c, bloom.sample(smooth, uv).rgb / 3.2, 0.055);
    return float4(encodeSRGB(neutral(c * 1.25)) + dither(pos.xy, u.time), 1);
}
