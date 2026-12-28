// 3D Canvas shading (Sources/Canvas/HologramRenderer.swift): lit shapes, glowing ones, the dots on the glass, the ring
// of light on the floor, soft glows and star rays, and text from a texture. One pair of functions; `mode` picks the look.
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
};

struct FrameUniforms {
    float4x4 viewProjection;
    float4 eye;          // xyz: the eye in world space, w: seconds
    float4 lightDir;     // xyz: toward the light
    float4 lightColor;
    float4 sky;          // ambient from above
    float4 ground;       // ambient from below
    float4 grid;         // rgb: the dots, a: their strength
    float4 focus;        // xyz: where the thing stands, w: one show unit in world lengths
    float4 clear;        // rgb: behind everything, w: 1 while drawing the reflection in the floor
};

struct ObjectUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4 color;
    float4 params;       // x: mode, y: cells across or phase, z: strength, w: gloss, or cells down
};

struct VertexOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 uv;
};

vertex VertexOut hologramVertex(VertexIn in [[stage_in]],
                                constant FrameUniforms &frame [[buffer(1)]],
                                constant ObjectUniforms &object [[buffer(2)]]) {
    VertexOut out;
    float4 world = object.model * float4(in.position, 1.0);
    out.world = world.xyz;
    // The reflection: the same thing turned over in the floor, lit as it stands above it.
    if (frame.clear.w > 0.5) { world.y = -world.y; }
    out.position = frame.viewProjection * world;
    out.normal = (object.normalMatrix * float4(in.normal, 0.0)).xyz;
    out.uv = in.uv;
    return out;
}

static float3 film(float3 c) {           // rolls bright colours off instead of cutting them
    return clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
}

fragment float4 hologramFragment(VertexOut in [[stage_in]],
                                 constant FrameUniforms &frame [[buffer(1)]],
                                 constant ObjectUniforms &object [[buffer(2)]],
                                 texture2d<float> label [[texture(0)]]) {
    int mode = int(object.params.x + 0.5);
    float3 base = object.color.rgb;
    float unit = frame.focus.w;
    if (mode == 2) {                       // dots that lie on the glass
        float2 p = in.uv * float2(object.params.y, object.params.w);
        float2 cell = fract(p) - 0.5, id = floor(p);
        float px = max(fwidth(p.x), 1e-4);
        bool big = fmod(abs(id.x), 5.0) < 0.5 && fmod(abs(id.y), 5.0) < 0.5;
        float r = big ? 0.095 : 0.062;
        float dot0 = 1.0 - smoothstep(r - px, r + px, length(cell));
        float near = exp(-pow(distance(in.world, frame.focus.xyz) / (unit * 0.95), 2.0));
        float a = dot0 * (0.34 + 0.66 * near) * frame.grid.a * (big ? 1.0 : 0.72);
        // A breath of light on the glass round the thing.
        float3 pool = frame.grid.rgb * near * 0.035;
        return float4(frame.grid.rgb * a + pool, 1.0) * object.params.z;
    }
    if (mode == 6) {                       // a soft glow, or a star with rays
        float2 d = (in.uv - 0.5) * 2.0;
        float r = length(d);
        float edge = 1.0 - smoothstep(0.55, 1.0, r);
        float twinkle = 0.62 + 0.38 * sin(frame.eye.w * 2.4 + object.params.y * 6.2832);
        float a = exp(-r * r * 18.0) * 0.75 + exp(-r * 5.0) * 0.22;
        if (object.params.w > 0.5) {       // the star
            twinkle = 0.93 + 0.07 * sin(frame.eye.w * 1.7);
            float2 q = abs(d);
            float cross0 = exp(-q.x * 42.0) * exp(-q.y * 3.2) + exp(-q.y * 42.0) * exp(-q.x * 3.2);
            float2 e = abs(float2(d.x + d.y, d.x - d.y)) * 0.7071;
            float cross1 = exp(-e.x * 60.0) * exp(-e.y * 6.5) + exp(-e.y * 60.0) * exp(-e.x * 6.5);
            a = exp(-r * r * 60.0) * 1.2 + exp(-r * 6.0) * 0.32 + cross0 * 0.85 + cross1 * 0.45;
        }
        return float4(base * a * edge * twinkle * object.params.z, 1.0);
    }
    if (mode == 7) {                       // the ring of light on the floor
        float r = length(in.uv - 0.5) * 2.0;
        float line = exp(-pow((r - 0.80) * 70.0, 2.0)) + 0.55 * exp(-pow((r - 0.86) * 110.0, 2.0));
        float haze = exp(-pow((r - 0.80) * 9.0, 2.0)) * 0.20;
        float inside = (1.0 - smoothstep(0.0, 0.82, r)) * 0.10;
        float a = atan2(in.uv.y - 0.5, in.uv.x - 0.5);
        float run = 0.72 + 0.28 * sin(a * 2.0 - frame.eye.w * 0.9);
        return float4(base * (line * run + haze + inside) * object.params.z, 1.0);
    }
    if (mode == 3) {                       // soft shadow under a shape
        float d = length(in.uv - 0.5) * 2.0;
        return float4(0.0, 0.0, 0.0, (1.0 - smoothstep(0.25, 1.0, d)) * object.params.z);
    }
    if (mode == 4) {                       // text
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float a = label.sample(s, in.uv).a;
        if (a < 0.02) discard_fragment();
        return float4(base, a);
    }
    float3 color;
    if (mode == 1) {                       // glowing: not shaded
        color = base * 1.12;
    } else {
        float gloss = object.params.w;
        float light = object.params.y > 0.5 ? in.uv.y : 1.0;
        float3 v = normalize(frame.eye.xyz - in.world);
        float3 n = normalize(in.normal);
        if (dot(n, v) < 0.0 && frame.clear.w < 0.5) n = -n;
        float3 l = normalize(frame.lightDir.xyz);
        float facing = max(dot(n, v), 0.0);
        float key = max(dot(n, l) * 0.8 + 0.2, 0.0);
        float3 h = normalize(l + v);
        float spec = pow(max(dot(n, h), 0.0), mix(18.0, 140.0, gloss)) * mix(0.10, 1.5, gloss);
        float3 l2 = normalize(float3(0.75, 0.35, -0.55));      // from behind, pink: cuts the shape out of the dark
        float back = pow(max(dot(n, l2), 0.0), 1.5) * 0.55;
        float edge = pow(1.0 - facing, 3.5);
        // What a polished ball would see: a bright strip above, the dark room below.
        float3 rfl = reflect(-v, n);
        float strip = smoothstep(0.55, 0.78, rfl.y) * (1.0 - smoothstep(0.86, 0.98, rfl.y));
        float3 room = mix(frame.ground.rgb, frame.sky.rgb, rfl.y * 0.5 + 0.5) + strip * frame.lightColor.rgb * 1.2;
        float3 ambient = mix(frame.ground.rgb, frame.sky.rgb, n.y * 0.5 + 0.5);
        color = base * light * (ambient * 0.9 + key * frame.lightColor.rgb * 1.05 + back * frame.grid.rgb)
              + spec * frame.lightColor.rgb
              + room * gloss * (0.16 + 0.5 * edge) + edge * frame.sky.rgb * 0.45 * gloss;
        // Darker towards the floor, where less light comes in.
        color *= mix(0.62, 1.0, smoothstep(0.0, 0.16, in.world.y / unit));
        color = film(color * 0.92);
    }
    if (frame.clear.w > 0.5) {             // in the floor: weaker the further it is from the glass
        if (in.world.y < 0.0) discard_fragment();
        float a = 0.34 * exp(-in.world.y / unit * 3.2);
        color = mix(frame.clear.rgb, color, a);
    }
    return float4(color, 1.0);
}
