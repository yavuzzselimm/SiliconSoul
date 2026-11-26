// Metal shaders, compiled at runtime from source so the package builds with
// plain `swift build` (no .metallib step).
//
// Every visible quantity below is driven by a CoreParams/Globals field; the
// only free-running inputs are hash/noise functions used as *texture*, whose
// strength is always scaled by a measured signal.

let shaderSource = #"""
#include <metal_stdlib>
using namespace metal;

#define HARMONICS 16
#define TAU 6.2831853

struct Globals {
    float time; float dt; float aspect; float pixelSize;
    float totalLoad; float energy; float coherence; float spike;
    float memoryUsed; float memoryTraffic; float loadPerCore; float thermal;
    float contextSwitches; float fade; float lineWidth; float exposure;
    uint coreCount; uint strands; uint segments; uint particleCount;
    uint activeParticles; uint linkCount; uint seed; float drift;
    float deposit;
};

struct CoreParams {
    float load; float velocity; float systemShare; float frequency;
    float poweredDown; float volatility; float spike; float complexity;
    float harmonics[HARMONICS];
    float colorR; float colorG; float colorB; float baseY;
    float phase; float pad0; float pad1; float pad2;
};

struct Particle {
    float2 position;
    float2 velocity;
    float age;
    float life;
    uint core;
    float seed;
};

constant float3 ORANGE = float3(1.0, 0.46, 0.10);

// ---- hashing and noise (texture only) -------------------------------------

uint hashu(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

float rand01(uint a, uint b) {
    return float(hashu(a ^ hashu(b + 0x9e3779b9u))) * (1.0 / 4294967296.0);
}

float2 gradientAt(int2 cell, uint seed) {
    float angle = rand01(uint(cell.x) * 73856093u ^ uint(cell.y) * 19349663u, seed) * TAU;
    return float2(cos(angle), sin(angle));
}

float gradientNoise(float2 p, uint seed) {
    int2 i = int2(floor(p));
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dot(gradientAt(i, seed), f);
    float b = dot(gradientAt(i + int2(1, 0), seed), f - float2(1, 0));
    float c = dot(gradientAt(i + int2(0, 1), seed), f - float2(0, 1));
    float d = dot(gradientAt(i + int2(1, 1), seed), f - float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Divergence-free flow: particles swirl instead of bunching up.
float2 curl(float2 p, uint seed) {
    const float e = 0.02;
    float dy = gradientNoise(p + float2(0, e), seed) - gradientNoise(p - float2(0, e), seed);
    float dx = gradientNoise(p + float2(e, 0), seed) - gradientNoise(p - float2(e, 0), seed);
    return float2(dy, -dx) / (2.0 * e);
}

// ---- the core curves --------------------------------------------------------

float3 coreColor(constant CoreParams& c) {
    float3 base = float3(c.colorR, c.colorG, c.colorB);
    float3 color = mix(base, float3(1.0), c.systemShare * 0.2);   // kernel time whitens
    return mix(color, ORANGE, saturate(c.spike * 1.3) * 0.85);     // sudden jumps flash orange
}

// Harmonic weights (from the FFT of this core's load) define the shape;
// frequency stretches it into more cycles across the screen.
float wave(constant CoreParams& c, float u, float phase) {
    float cycles = 0.8 + 1.6 * c.frequency;
    float w = 0.0;
    for (int k = 0; k < HARMONICS; k++) {
        float h = c.harmonics[k];
        if (h < 0.002) continue;
        float n = float(k + 1);
        w += h * sin(TAU * n * cycles * u + n * phase);
    }
    return w;
}

// u runs 0…1 across the screen. Load sets amplitude, volatility fans the
// strands apart, energy bends the whole composition.
float2 curvePoint(constant CoreParams& c, float strandOffset, float u, constant Globals& g) {
    float spread = 0.05 + c.volatility * 2.0;
    float phase = c.phase + strandOffset * spread;
    // sqrt: light and moderate load still visibly moves; brightness (not shape) keeps idle dark.
    float amplitude = (0.012 + 0.2 * sqrt(c.load)) * (1.0 - 0.1 * abs(strandOffset));
    float x = mix(-1.08, 1.08, u);
    float warp = g.energy * 0.06 * sin(u * 3.1 + g.drift + c.phase * 0.3);
    float y = c.baseY + amplitude * wave(c, u, phase) + warp + strandOffset * 0.003;
    return float2(x, y);
}

struct LineOut {
    float4 position [[position]];
    float across;
    float3 color;
};

LineOut lineVertex(float2 p, float2 q, float side, float3 color, constant Globals& g) {
    float2 d = (q - p) * float2(g.aspect, 1.0);
    float len = length(d);
    float2 dir = len > 1e-6 ? d / len : float2(1, 0);
    float2 offset = float2(-dir.y, dir.x) * (g.lineWidth * g.pixelSize * 0.5 * side);
    offset.x /= g.aspect;
    LineOut out;
    out.position = float4(p + offset, 0, 1);
    out.across = side;
    out.color = color;
    return out;
}

vertex LineOut strandVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            constant Globals& g [[buffer(0)]],
                            constant CoreParams* cores [[buffer(1)]]) {
    constant CoreParams& c = cores[iid / g.strands];
    float strandOffset = float(iid % g.strands) - 0.5 * float(g.strands - 1);
    float u = float(vid / 2) / float(g.segments - 1);
    float side = (vid & 1) ? 1.0 : -1.0;
    float2 p = curvePoint(c, strandOffset, u, g);
    float2 q = curvePoint(c, strandOffset, u + 0.5 / float(g.segments), g);

    // Power-gated cores lose even their faint ghost line.
    float ghost = 0.025 * (1.0 - c.poweredDown);
    float brightness = g.deposit * (ghost + pow(c.load, 1.1) * 1.5)
                     * (1.0 - 0.12 * abs(strandOffset))
                     * (1.0 + 1.5 * c.spike);
    return lineVertex(p, q, side, coreColor(c) * brightness, g);
}

float2 bezier(float2 a, float2 b, float2 c, float t) {
    float s = 1.0 - t;
    return s * s * a + 2.0 * s * t * b + t * t * c;
}

// Arcs between cores whose load moves together (link strength from the engine).
vertex LineOut linkVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant Globals& g [[buffer(0)]],
                          constant CoreParams* cores [[buffer(1)]],
                          constant float* links [[buffer(2)]],
                          constant uint2* pairs [[buffer(3)]]) {
    uint2 pair = pairs[iid];
    float strength = links[iid];
    float t = float(vid / 2) / 63.0;
    float side = (vid & 1) ? 1.0 : -1.0;
    float h = rand01(pair.x * 31u + pair.y, g.seed);
    float u0 = 0.1 + 0.8 * (0.5 + 0.5 * sin(h * TAU + g.drift));
    float2 a = curvePoint(cores[pair.x], 0.0, u0, g);
    float2 b = curvePoint(cores[pair.y], 0.0, u0 + 0.03, g);
    float2 mid = 0.5 * (a + b) + float2((h - 0.5) * 0.3, 0.0);
    float2 p = bezier(a, mid, b, t);
    float2 q = bezier(a, mid, b, min(t + 1.0 / 64.0, 1.0));
    float brightness = strength > 0.02 ? g.deposit * strength * strength * 1.2 * sin(3.1415926 * t) : 0.0;
    return lineVertex(p, q, side, float3(0.78, 0.7, 1.0) * brightness, g);
}

fragment float4 lineFragment(LineOut in [[stage_in]]) {
    // Gaussian falloff across the line: a thin bright core with a soft edge.
    return float4(in.color * exp(-in.across * in.across * 2.5), 1.0);
}

// ---- particles ----------------------------------------------------------------

// Particles are born on a core's curve and drift away through a curl-noise
// field. Their brightness and speed come from that core's load, so idle
// cores emit invisible particles.
kernel void updateParticles(device Particle* particles [[buffer(0)]],
                            constant Globals& g [[buffer(1)]],
                            constant CoreParams* cores [[buffer(2)]],
                            uint id [[thread_position_in_grid]]) {
    if (id >= g.particleCount) return;
    Particle p = particles[id];
    p.age += g.dt;
    if (p.age >= p.life) {
        uint salt = uint(g.time * 60.0);
        uint core = id % g.coreCount;
        float u = rand01(id, salt ^ g.seed);
        float r2 = rand01(id * 7u + 3u, salt);
        float r3 = rand01(id * 13u + 5u, salt + 17u);
        p.position = curvePoint(cores[core], (r2 - 0.5) * float(g.strands - 1), u, g);
        p.velocity = float2(0.0);
        p.age = 0.0;
        p.life = 0.6 + r3 * 2.4;
        p.core = core;
        p.seed = r2;
    }
    constant CoreParams& c = cores[p.core];
    float2 flowPoint = p.position * float2(g.aspect, 1.0) * 1.7 + float2(g.time * 0.03, 0.0);
    float2 flow = curl(flowPoint, g.seed);
    float agitation = 0.4 + g.memoryTraffic + 0.6 * g.contextSwitches;
    float speed = (0.015 + 0.12 * c.load) * agitation * (1.0 + 2.0 * c.spike);
    p.velocity = mix(p.velocity, flow * speed, 1.0 - exp(-g.dt * 4.0));
    p.position += p.velocity * g.dt * float2(1.0 / g.aspect, 1.0);
    particles[id] = p;
}

struct PointOut {
    float4 position [[position]];
    float size [[point_size]];
    float3 color;
};

vertex PointOut particleVertex(uint vid [[vertex_id]],
                               constant Globals& g [[buffer(0)]],
                               constant CoreParams* cores [[buffer(1)]],
                               device const Particle* particles [[buffer(2)]]) {
    Particle p = particles[vid];
    PointOut out;
    // Memory use decides how many particles are alive at all.
    if (vid >= g.activeParticles || p.life <= 0.0) {
        out.position = float4(2.0, 2.0, 0.0, 1.0);
        out.size = 1.0;
        out.color = float3(0.0);
        return out;
    }
    constant CoreParams& c = cores[p.core];
    float life = p.age / p.life;
    float fade = smoothstep(0.0, 0.1, life) * (1.0 - smoothstep(0.6, 1.0, life));
    float brightness = g.deposit * pow(c.load, 1.3) * fade * 0.22 * (1.0 + 2.0 * c.spike);
    out.position = float4(p.position, 0.0, 1.0);
    out.size = g.lineWidth * (1.2 + p.seed * 1.4);
    out.color = coreColor(c) * brightness;
    return out;
}

fragment float4 particleFragment(PointOut in [[stage_in]], float2 pc [[point_coord]]) {
    float d = length(pc - 0.5) * 2.0;
    return float4(in.color * exp(-d * d * 3.0), 1.0);
}

// ---- full-screen passes ------------------------------------------------------

struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    FullscreenOut out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(corner.x, 1.0 - corner.y);
    return out;
}

// Phosphor persistence: darken what is already on the canvas a little each frame.
fragment float4 fadeFragment(FullscreenOut in [[stage_in]], constant Globals& g [[buffer(0)]]) {
    return float4(0.0, 0.0, 0.0, g.fade);
}

// Half-size copy of the canvas: four bilinear taps average a 4×4 block.
fragment float4 downsampleFragment(FullscreenOut in [[stage_in]],
                                   texture2d<float> source [[texture(0)]],
                                   sampler s [[sampler(0)]]) {
    float2 texel = 1.0 / float2(source.get_width(), source.get_height());
    float3 c = source.sample(s, in.uv + texel * float2(-1, -1)).rgb
             + source.sample(s, in.uv + texel * float2( 1, -1)).rgb
             + source.sample(s, in.uv + texel * float2(-1,  1)).rgb
             + source.sample(s, in.uv + texel * float2( 1,  1)).rgb;
    return float4(c * 0.25, 1.0);
}

// One direction of a separable 9-tap Gaussian, taps spread 1.6 texels apart.
fragment float4 blurFragment(FullscreenOut in [[stage_in]],
                             texture2d<float> source [[texture(0)]],
                             sampler s [[sampler(0)]],
                             constant float2& direction [[buffer(0)]]) {
    const float weights[5] = { 0.2270270270, 0.1945945946, 0.1216216216, 0.0540540541, 0.0162162162 };
    float2 step = direction * 1.6 / float2(source.get_width(), source.get_height());
    float3 c = source.sample(s, in.uv).rgb * weights[0];
    for (int i = 1; i < 5; i++) {
        c += (source.sample(s, in.uv + step * float(i)).rgb + source.sample(s, in.uv - step * float(i)).rgb) * weights[i];
    }
    return float4(c, 1.0);
}

fragment float4 compositeFragment(FullscreenOut in [[stage_in]],
                                  texture2d<float> canvas [[texture(0)]],
                                  texture2d<float> bloom [[texture(1)]],
                                  sampler s [[sampler(0)]],
                                  constant Globals& g [[buffer(0)]]) {
    float3 color = canvas.sample(s, in.uv).rgb + bloom.sample(s, in.uv).rgb * 0.9;
    float3 mapped = 1.0 - exp(-color * g.exposure);                     // soft HDR tone map
    mapped *= mix(float3(1.0), float3(1.1, 0.96, 0.85), g.thermal * 0.6); // thermal pressure warms the image
    float2 centered = (in.uv - 0.5) * float2(g.aspect, 1.0);
    mapped *= mix(1.0, 0.7, smoothstep(0.3, 1.2, length(centered)));
    float noise = rand01(uint(in.position.x) * 1973u + uint(in.position.y) * 9277u, uint(g.time * 60.0)) - 0.5;
    mapped += noise / 255.0;                                             // dither against banding
    return float4(max(mapped, 0.0), 1.0);
}
"""#
