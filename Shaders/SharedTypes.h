// Layouts used by both Swift (as the module SharedTypes) and Metal.
#ifndef SharedTypes_h
#define SharedTypes_h
#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::float2 simd_float2;
typedef metal::float4 simd_float4;
typedef metal::float4x4 simd_float4x4;
typedef metal::int2 simd_int2;
typedef metal::int4 simd_int4;
typedef uint uint32_t;
#else
#include <simd/simd.h>
#endif

// One display's window onto the canvas, in points.
typedef struct {
    simd_float2 origin, size, canvas, pixels;
} SliceUniforms;

// A sheet of characters. Several at different sizes give the rain depth.
typedef struct {
    simd_float2 cell;       // points
    simd_int2 firstCell, count;
    float speed, gain, softness, density;
    float hiddenPull;       // how strongly the hidden scene shapes this sheet
    uint32_t index;
} RainLayer;

typedef struct {
    SliceUniforms slice;
    uint32_t timeSec;
    float timeFrac, hiddenAmount, glyphCount, oddGlyphStart;
    float arriving; // seconds since the hidden scene began to rain in
    float drip;     // seconds since it began to fall away, or below 0
    float bend;     // how far characters still flow over its surface
    uint32_t seed, layerCount;
} RainUniforms;

// Measured from the middle of the canvas, one unit being half a screen height.
typedef struct {
    simd_float2 origin, size; // the part this display covers
    simd_float2 textCentre, machineCentre;
    simd_float2 cityCentre; // the middle of the whole city
    uint32_t withCity, withMachine;
} HiddenUniforms;

// One length of pipe, bend, ball or collar. Never changes once written: the
// vertex shader grows it from its birth time.
typedef struct {
    simd_float4 start;  // position, radius
    simd_float4 end;    // position, finish
    simd_float4 corner; // where the two directions of a bend meet, birth
    simd_float4 extra;  // seconds to grow, distance along the pipe, when it dissolves, how long that runs along it
} PipePiece;

typedef struct {
    simd_float4 colour; // glass: how much light it lets through
    float kind;         // 0 enamel, 1 polished metal, 2 brushed metal, 3 glass
    float roughness;
    simd_float2 pad;
} PipeFinish;

typedef struct {
    simd_float4x4 viewProjection, light;
    simd_float4 camera, lightDirection;
    simd_float4 wall;   // colour, z
    simd_float4 tint;   // colour of the studio's fill light
    simd_int4 grid;
    simd_float2 pixels;
    float time, dissolve, focus, near, far, fade;
} PipesUniforms;

#endif
