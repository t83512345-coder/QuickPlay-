#include <metal_stdlib>
using namespace metal;

struct FaceFilterUniforms {
    float smoothing;
    float slimFace;
    float eyeEnlarge;
    float age;          // -1 youthful ... +1 aging
    float babyFace;     // 0...1 extra baby preset strength
    float texelWidth;
    float texelHeight;
    float hasFace;
    float2 faceCenter;
    float2 faceRadius;
    float2 leftEye;
    float2 rightEye;
    float eyeRadius;
    float2 mouth;
    float2 jawLeft;
    float2 jawRight;
    float2 chin;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut faceFilterVertex(uint vid [[vertex_id]]) {
    float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    float2 uvs[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.uv = uvs[vid];
    return out;
}

static float saturatef(float v) {
    return clamp(v, 0.0, 1.0);
}

static float ellipseMask(float2 uv, float2 center, float2 radius) {
    float2 d = (uv - center) / max(radius, float2(0.001));
    float r = length(d);
    return saturatef(1.0 - smoothstep(0.72, 1.08, r));
}

static float2 enlargeEye(float2 uv, float2 center, float radius, float amount) {
    if (amount <= 0.001 || radius <= 0.001) { return uv; }
    float2 delta = uv - center;
    float dist = length(delta);
    float t = saturatef(1.0 - dist / (radius * 2.15));
    float scale = 1.0 - amount * 0.42 * t * t;
    return center + delta * scale;
}

static float2 slimJaw(float2 uv, constant FaceFilterUniforms &u) {
    if (u.slimFace <= 0.001 || u.hasFace < 0.5) { return uv; }
    float2 center = u.faceCenter;
    float leftDist = distance(uv, u.jawLeft);
    float rightDist = distance(uv, u.jawRight);
    float chinDist = distance(uv, u.chin);
    float jawBand = saturatef(1.0 - min(leftDist, rightDist) / max(u.faceRadius.x * 0.95, 0.04));
    float lower = saturatef((uv.y - (center.y - u.faceRadius.y * 0.05)) / max(u.faceRadius.y, 0.04));
    float cheek = jawBand * lower;
    float chinBand = saturatef(1.0 - chinDist / max(u.faceRadius.x * 0.7, 0.03)) * 0.35;
    float influence = saturatef(cheek + chinBand);
    float pull = u.slimFace * 0.085 * influence;
    float dir = uv.x < center.x ? 1.0 : -1.0;
    float2 warped = uv;
    warped.x += dir * pull * u.faceRadius.x;
    warped.y += (center.y - uv.y) * pull * 0.12;
    return warped;
}

static float3 sampleBlur(texture2d<float> tex, sampler s, float2 uv, float2 texel, float radius) {
    float3 acc = tex.sample(s, uv).rgb * 0.28;
    acc += tex.sample(s, uv + float2( texel.x * radius, 0.0)).rgb * 0.12;
    acc += tex.sample(s, uv + float2(-texel.x * radius, 0.0)).rgb * 0.12;
    acc += tex.sample(s, uv + float2(0.0,  texel.y * radius)).rgb * 0.12;
    acc += tex.sample(s, uv + float2(0.0, -texel.y * radius)).rgb * 0.12;
    acc += tex.sample(s, uv + float2( texel.x * radius,  texel.y * radius)).rgb * 0.06;
    acc += tex.sample(s, uv + float2(-texel.x * radius,  texel.y * radius)).rgb * 0.06;
    acc += tex.sample(s, uv + float2( texel.x * radius, -texel.y * radius)).rgb * 0.06;
    acc += tex.sample(s, uv + float2(-texel.x * radius, -texel.y * radius)).rgb * 0.06;
    return acc;
}

static float luma(float3 c) {
    return dot(c, float3(0.299, 0.587, 0.114));
}

fragment float4 faceFilterFragment(
    VertexOut in [[stage_in]],
    texture2d<float> colorTex [[texture(0)]],
    constant FaceFilterUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float2 texel = float2(u.texelWidth, u.texelHeight);

    if (u.hasFace > 0.5) {
        uv = enlargeEye(uv, u.leftEye, u.eyeRadius, u.eyeEnlarge + u.babyFace * 0.35);
        uv = enlargeEye(uv, u.rightEye, u.eyeRadius, u.eyeEnlarge + u.babyFace * 0.35);
        uv = slimJaw(uv, u);
        uv = clamp(uv, float2(0.0), float2(1.0));
    }

    float4 src = colorTex.sample(s, uv);
    float3 color = src.rgb;
    float face = 0.0;
    if (u.hasFace > 0.5) {
        face = ellipseMask(in.uv, u.faceCenter, u.faceRadius * float2(1.05, 1.18));
    }

    float smoothAmount = saturatef(u.smoothing + u.babyFace * 0.35);
    if (smoothAmount > 0.001 && face > 0.01) {
        float3 blurred = sampleBlur(colorTex, s, uv, texel, 1.6 + smoothAmount * 2.4);
        float edge = abs(luma(color) - luma(blurred));
        float preserve = saturatef(1.0 - edge * 6.5);
        float mixAmt = smoothAmount * face * preserve;
        color = mix(color, blurred, mixAmt);
        color += float3(0.035, 0.018, 0.008) * mixAmt;
        color = mix(color, color * float3(1.04, 1.01, 0.98) + 0.02, mixAmt * 0.45);
    }

    if (u.babyFace > 0.001 && face > 0.01) {
        float glow = u.babyFace * face;
        color = mix(color, color + float3(0.06, 0.025, 0.03), glow * 0.55);
        color.r += 0.035 * glow;
    }

    float youth = saturatef(-u.age);
    float aging = saturatef(u.age);
    if (youth > 0.001 && face > 0.01) {
        float3 soft = sampleBlur(colorTex, s, uv, texel, 1.8);
        color = mix(color, mix(color, soft, 0.35), youth * face);
        color += float3(0.03, 0.02, 0.015) * youth * face;
    }

    if (aging > 0.001 && face > 0.01) {
        float3 blur = sampleBlur(colorTex, s, uv, texel, 1.2);
        float3 high = color - blur;
        color += high * (0.55 * aging * face);
        float underEye = 0.0;
        underEye += saturatef(1.0 - distance(in.uv, u.leftEye + float2(0.0, 0.035)) / 0.06);
        underEye += saturatef(1.0 - distance(in.uv, u.rightEye + float2(0.0, 0.035)) / 0.06);
        float naso = saturatef(1.0 - distance(in.uv, mix(u.mouth, u.faceCenter, 0.35)) / 0.08);
        color -= float3(0.05, 0.045, 0.04) * aging * face * saturatef(underEye + naso * 0.6);
        float g = luma(color);
        color = mix(color, float3(g), 0.18 * aging * face);
    }

    return float4(saturate(color), src.a);
}
