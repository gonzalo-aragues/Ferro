/// Metal source for the ferrofluid, compiled at runtime (see `FerroRenderer`).
///
/// Model, after photos of real ferrofluid:
/// - Spikes are cones of revolution with concave flanks, r(y) = R·(1 − y/h)^p, which gives the sharp tips and
///   flared bases. They sit on a hexagonal lattice in three depth rows; back rows are smaller and dimmer.
/// - Spikes only appear above a critical field (Rosensweig instability), and lean toward the magnet.
/// - The liquid is black and mirror-glossy: almost no diffuse light, everything is Fresnel reflection of a
///   studio environment (a big softbox overhead, thin strip lights to the sides, an accent light behind).
/// - The pool in front mirrors the spike bases.
let ferroShaderSource = #"""
#include <metal_stdlib>
using namespace metal;

struct U {
    float2 size;
    float scale;
    float time;
    float energy;
    float magnetX;
    float magnet;
    float corner;
    float4 accent;
    float spread;
};

struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut ferro_vertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

static float hash1(float n) { return fract(sin(n * 12.9898 + 4.1414) * 43758.5453); }

// ---------- Environment ----------

static float rectLight(float3 R, float3 L, float2 halfSize, float soft) {
    float d = dot(R, L);
    if (d <= 0.0) return 0.0;
    float3 T = normalize(cross(float3(0.0, 1.0, 0.0), L));
    float3 B = cross(L, T);
    float2 q = abs(float2(dot(R, T), dot(R, B)) / d) / halfSize;
    return 1.0 - smoothstep(1.0 - soft, 1.0, max(q.x, q.y));
}

static float3 env(float3 R, constant U& u) {
    float3 col = float3(0.008, 0.008, 0.010);
    float3 acc = u.accent.rgb;
    // Dim room above: at grazing angles (Fresnel) it draws the bright rims that make black spikes read as 3D.
    // (Dimmer behind the fluid, where the island itself is dark.)
    col += float3(0.30, 0.31, 0.34) * smoothstep(-0.05, 0.45, R.y) * mix(0.3, 1.0, smoothstep(-0.7, 0.2, R.z));
    // Big softbox overhead, a little toward the viewer.
    col += rectLight(R, normalize(float3(0.0, 0.80, 0.60)), float2(0.50, 0.20), 0.10) * float3(4.4, 4.5, 4.8);
    // Small hard light up and to the right: the sparkle near the tips.
    col += rectLight(R, normalize(float3(0.55, 0.75, 0.35)), float2(0.10, 0.10), 0.3) * float3(5.0);
    // Thin strip lights on both sides: these draw the crisp streaks down the spike flanks.
    col += rectLight(R, normalize(float3(-0.92, 0.32, 0.22)), float2(0.13, 0.95), 0.2) * float3(3.2, 3.3, 3.5);
    col += rectLight(R, normalize(float3(0.90, 0.28, 0.30)), float2(0.10, 0.85), 0.22) * float3(1.8, 1.85, 1.95);
    // The room seen sideways: a faint band at the horizon, tinted by the accent (the cover colour).
    float hz = exp(-R.y * R.y * 26.0);
    col += hz * (float3(0.03) + acc * 0.10) * step(0.0, R.z);   // only the room in front, behind is the dark island
    // A soft accent glow low on the sides: coloured rims on the spike edges, never on the flat pool.
    col += acc * 0.9 * smoothstep(0.80, 0.98, abs(R.x)) * smoothstep(0.35, -0.1, R.y);
    return col;
}

// Overall reflection strength (tuned by eye: slightly darker than a plain dielectric).
constant float REFLECTANCE = 0.58;

static float3 shade(float3 N, constant U& u, float occlusion) {
    float3 E = normalize(float3(0.0, 0.34, 0.94));          // toward the viewer, slightly above
    float3 R = reflect(-E, N);
    float c = saturate(dot(N, E));
    float F = 0.2 + 0.8 * pow(1.0 - c, 5.0);               // Fresnel: glossy black liquid
    return env(R, u) * F * occlusion * REFLECTANCE + float3(0.004);
}

// ---------- Field and spikes ----------

static float fieldAt(float x, constant U& u) {
    float dx = x - u.magnetX;
    float mag = exp(-dx * dx / (2.0 * u.spread * u.spread)) * u.magnet;
    float w1 = sin(u.time * 1.55 + x * 0.043) * 0.5 + 0.5;
    float w2 = sin(u.time * 0.87 - x * 0.019 + 1.3) * 0.5 + 0.5;
    float music = u.energy * (0.3 + 0.7 * w1 * w2);
    return music * 0.95 + mag * 1.7;
}

// The fluid bunches up under the magnet: a smooth mound that the spikes stand on.
static float mound(float x, constant U& u) {
    float dx = x - u.magnetX;
    float s = u.spread * 1.15;
    return 7.0 * u.magnet * exp(-dx * dx / (2.0 * s * s));
}
static float moundSlope(float x, constant U& u) {
    float dx = x - u.magnetX;
    float s = u.spread * 1.15;
    return mound(x, u) * (-dx / (s * s));
}

constant int ROWS = 3;
constant float ROW_GAP = 6.0;
// Flank shape: small bumps are round (paraboloid, p = 0.5); tall spikes get concave flanks and sharp tips.
static float flankExpo(float h) { return mix(0.5, 1.9, smoothstep(2.5, 14.0, h)); }

struct Hit { float cov; float3 col; };

static float rowScale(int k) { return 1.0 - 0.17 * float(k); }
static float rowSpacing(int k) { return 17.0 * rowScale(k); }
static float rowOffset(int k) { return (k & 1) ? 0.5 * rowSpacing(k) : 0.23 * rowSpacing(k) * float(k); }

static float spikeHeight(float xi, float id, int k, constant U& u) {
    float f = fieldAt(xi, u);
    float h = max(0.0, f - 0.22) * 28.0;                   // critical field: below it the pool stays flat
    h *= 0.8 + 0.4 * hash1(id);
    h *= 1.0 + 0.05 * sin(u.time * 2.3 + hash1(id + 7.0) * 6.283);
    h = min(h, 46.0) * rowScale(k);
    // Back rows only show where real spikes stand: low bumps there would read as stripes across the pool.
    if (k > 0) h *= smoothstep(3.0, 9.0, h);
    return h;
}

// Evaluates row k at point p (points, y down). baseY = this row's base line.
static Hit spikeRow(float2 p, int k, float baseY, constant U& u, bool mirrored) {
    Hit hit; hit.cov = 0.0; hit.col = float3(0.0);
    if (baseY - p.y < -0.5) return hit;                     // below this row's base (the mound only raises it)
    float S = rowSpacing(k);
    float R = S * 0.72;
    float off = rowOffset(k);
    float i0 = floor((p.x - off) / S);
    float bestZ = -1.0;
    float3 N = float3(0.0, 1.0, 0.0);
    float bestT = 0.0;
    for (int j = -2; j <= 2; j++) {
        float i = i0 + float(j);
        float id = i * 3.17 + float(k) * 71.3;
        float xi = (i + 0.5 + (hash1(id + 3.0) - 0.5) * 0.2) * S + off;   // a slightly irregular lattice
        float h = spikeHeight(xi, id, k, u);
        if (h < 0.25) continue;
        float y = (baseY - mound(xi, u)) - p.y;            // height above this spike's base, on the mound
        if (y < -0.5) continue;
        float yy = max(y, 0.0);
        if (yy >= h) continue;
        float t = yy / h;
        float e = flankExpo(h);
        float r = R * pow(max(1.0 - t, 1e-3), e);
        float lean = clamp((u.magnetX - xi) * 0.09, -5.0, 5.0) * u.magnet * min(h / 40.0, 1.0);
        float axis = xi + lean * t * t;
        float du = p.x - axis;
        float d = r - abs(du);                              // horizontal distance inside the silhouette
        float cov = clamp(d * u.scale + 0.5, 0.0, 1.0);
        if (cov <= 0.0) continue;
        float z = sqrt(max(r * r - du * du, 0.0));
        if (z > bestZ) {
            bestZ = z;
            float rr = max(r, 1e-3);
            float slope = min(R * e / h * pow(max(1.0 - t, 1e-3), e - 1.0), 200.0);   // -dr/dy
            N = normalize(float3(du / rr, slope, z / rr));
            // Fillet: near the base the liquid curves smoothly into the pool instead of meeting it at an edge.
            N = normalize(mix(N, float3(0.0, 1.0, 0.0), (1.0 - smoothstep(0.0, 0.25, t)) * 0.9));
            bestT = t;
            hit.cov = max(hit.cov, cov);
        } else {
            hit.cov = max(hit.cov, cov);
        }
    }
    if (hit.cov > 0.0) {
        float occlusion = mix(0.28, 1.0, smoothstep(0.0, 0.6, bestT));   // valleys reflect neighbours, not lights
        occlusion *= 1.0 - 0.16 * float(k);
        if (mirrored) N.y = -N.y;
        hit.col = shade(N, u, occlusion);
    }
    return hit;
}

fragment float4 ferro_fragment(VOut in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 p = in.uv * u.size;
    float W = u.size.x, H = u.size.y;
    float baseFront = H - 10.0;
    float poolTop = baseFront - ROW_GAP * float(ROWS - 1) - 1.5;

    float3 acc = float3(0.0);
    float a = 0.0;

    // Spikes, front row first.
    for (int k = 0; k < ROWS; k++) {
        Hit h = spikeRow(p, k, baseFront - ROW_GAP * float(k), u, false);
        acc += (1.0 - a) * h.cov * h.col;
        a += (1.0 - a) * h.cov;
    }

    // The pool: a black mirror, with gentle ripples when the music plays.
    float m = mound(p.x, u);
    float poolEdge = poolTop - m;
    float poolCov = clamp((p.y - poolEdge) * u.scale + 0.5, 0.0, 1.0);
    if (poolCov > 0.0 && a < 1.0) {
        float rip = u.energy * 0.05;
        float3 N = normalize(float3(rip * sin(p.x * 0.31 + u.time * 1.7) + 0.6 * rip * sin(p.x * 0.13 - u.time * 1.1)
                                    - moundSlope(p.x, u),
                                    1.0,
                                    0.06 * sin(p.y * 0.7 + u.time)));
        float3 col = shade(N, u, 0.7);
        // Mirror image of the front row's bases.
        float mirrorY = baseFront - m;
        float2 mp = float2(p.x, 2.0 * mirrorY - p.y);
        if (p.y > mirrorY) {
            Hit r = spikeRow(mp, 0, baseFront, u, true);
            col = mix(col, r.col * 0.75, r.cov);
        }
        // Thin highlight where the pool's far edge catches the overhead light.
        col += float3(0.55) * exp(-pow((p.y - poolEdge - 0.9) * 1.6, 2.0));
        acc += (1.0 - a) * poolCov * col;
        a += (1.0 - a) * poolCov;
    }

    // Rounded bottom corners, matching the island.
    float c = u.corner;
    float2 q = float2(p.x < c ? c - p.x : (p.x > W - c ? p.x - (W - c) : 0.0), max(p.y - (H - c), 0.0));
    float outside = length(q) - c;
    float mask = clamp(0.5 - outside * u.scale, 0.0, 1.0);

    float3 col = a > 0.0 ? acc / a : float3(0.0);          // un-premultiply, then filmic tone map
    col = 1.0 - exp(-col * 1.35);
    a *= mask;
    return float4(col * a, a);
}
"""#
