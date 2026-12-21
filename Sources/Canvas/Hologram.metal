// 3D Canvas shading (Sources/Canvas/HologramRenderer.swift): lit shapes, glowing ones, the floor grid, the back wall,
// soft shadows under the shapes, and text from a texture. One pair of functions; `mode` picks the look.
#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
};

struct FrameUniforms {
    float4x4 viewProjection;
    float4 eye;          // xyz: the eye in world space
    float4 lightDir;     // xyz: toward the light
    float4 lightColor;
    float4 sky;          // ambient from above
    float4 ground;       // ambient from below
    float4 grid;         // rgb: grid lines, a: their strength
};

struct ObjectUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4 color;
    float4 params;       // x: mode, y: grid cells across, z: strength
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
    out.position = frame.viewProjection * world;
    out.world = world.xyz;
    out.normal = (object.normalMatrix * float4(in.normal, 0.0)).xyz;
    out.uv = in.uv;
    return out;
}

static float gridLine(float2 p) {
    float2 g = abs(fract(p - 0.5) - 0.5) / max(fwidth(p), float2(1e-4));
    return 1.0 - min(min(g.x, g.y), 1.0);
}

fragment float4 hologramFragment(VertexOut in [[stage_in]],
                                 bool front [[front_facing]],
                                 constant FrameUniforms &frame [[buffer(1)]],
                                 constant ObjectUniforms &object [[buffer(2)]],
                                 texture2d<float> label [[texture(0)]]) {
    int mode = int(object.params.x + 0.5);
    float3 base = object.color.rgb;
    if (mode == 1) {                       // glowing: not shaded
        return float4(base * 1.15, 1.0);
    }
    if (mode == 2 || mode == 5) {          // floor grid, back wall
        // Floor v=0 and wall v=1 are the same edge. Share spacing, fade and tint there.
        float2 cell = in.uv * float2(object.params.y, mode == 2 ? object.params.y : 6.0);
        float line = gridLine(cell);
        float away = mode == 2 ? in.uv.y : 1.0 - in.uv.y;
        float fade = (1.0 - smoothstep(0.30, 0.5, abs(in.uv.x - 0.5)))
                   * (1.0 - smoothstep(0.65, 1.0, away));
        float a = (line * frame.grid.a + (mode == 2 ? 0.10 : 0.16)) * fade * object.params.z;
        float3 tint = mix(base, frame.grid.rgb, line);
        return float4(tint, a);
    }
    if (mode == 3) {                       // soft shadow under a shape
        float d = length(in.uv - 0.5) * 2.0;
        float a = (1.0 - smoothstep(0.25, 1.0, d)) * object.params.z;
        return float4(0.0, 0.0, 0.0, a);
    }
    if (mode == 4) {                       // text
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float a = label.sample(s, in.uv).a;
        if (a < 0.02) discard_fragment();
        return float4(base, a);
    }
    float3 n = normalize(in.normal) * (front ? 1.0 : -1.0);
    float3 v = normalize(frame.eye.xyz - in.world);
    float3 l = normalize(frame.lightDir.xyz);
    float diffuse = max(dot(n, l), 0.0);
    float3 h = normalize(l + v);
    float spec = pow(max(dot(n, h), 0.0), 48.0) * 0.35;
    float3 ambient = mix(frame.ground.rgb, frame.sky.rgb, n.y * 0.5 + 0.5);
    float rim = pow(1.0 - max(dot(n, v), 0.0), 3.0) * 0.22;
    float3 color = base * (ambient + diffuse * frame.lightColor.rgb) + spec * frame.lightColor.rgb + rim * frame.sky.rgb;
    return float4(color, 1.0);
}
