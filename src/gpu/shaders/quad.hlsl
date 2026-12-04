// Unified 2D UI vertex-pulling + SDF/atlas shader for gt:gpu (Direct3D 12, SM 6.0).

struct GpuQuad {
    float4 rect;   // x, y, w, h in pixel space
    float4 clip;   // clip_x0, clip_y0, clip_x1, clip_y1 in pixel space
    float4 color;  // r, g, b, a in [0, 1] sRGB
    float4 params; // kind, radius, thickness, filter_flags
    float4 aux;    // Text/Image: (u0,v0,u1,v1); Circle: (cx,cy,0,0); Line: (p0x,p0y,p1x,p1y)
};

cbuffer PushConstants : register(b0) {
    float2 viewport;
};

StructuredBuffer<GpuQuad> quads : register(t0);
Texture2D<float4> u_atlas : register(t1);
SamplerState u_sampler : register(s0);

struct VSOut {
    float4 pos    : SV_Position;
    nointerpolation float4 rect   : TEXCOORD0;
    nointerpolation float4 clip   : TEXCOORD1;
    nointerpolation float4 color  : TEXCOORD2;
    nointerpolation float4 params : TEXCOORD3;
    nointerpolation float4 aux    : TEXCOORD4;
    float2 uv     : TEXCOORD5;
};

VSOut vs_main(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    GpuQuad q = quads[iid];
    static const float2 corners[6] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 0.0),
        float2(1.0, 1.0),
        float2(0.0, 1.0),
    };
    float2 c = corners[vid];
    float2 px = q.rect.xy + c * q.rect.zw;
    float2 ndc = float2((px.x / viewport.x) * 2.0 - 1.0, 1.0 - (px.y / viewport.y) * 2.0);

    VSOut o;
    o.pos = float4(ndc, 0.0, 1.0);
    o.rect = q.rect;
    o.clip = q.clip;
    o.color = q.color;
    o.params = q.params;
    o.aux = q.aux;
    o.uv = c;
    return o;
}

float sdf_rounded_box(float2 p, float2 c, float2 h, float rad) {
    float2 q = abs(p - c) - (h - float2(rad, rad));
    return length(max(q, float2(0.0, 0.0))) + min(max(q.x, q.y), 0.0) - rad;
}

float4 ps_main(VSOut i) : SV_Target {
    float2 p = i.pos.xy;
    if (p.x < i.clip.x || p.x >= i.clip.z || p.y < i.clip.y || p.y >= i.clip.w) {
        discard;
    }

    int kind = (int)(i.params.x + 0.5);
    float4 col = i.color;

    if (kind == 0) {
        return col;
    } else if (kind == 1) {
        float2 h = i.rect.zw * 0.5;
        float2 c = i.rect.xy + h;
        float rad = min(i.params.y, min(h.x, h.y));
        float d = sdf_rounded_box(p, c, h, rad);
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        return float4(col.rgb, col.a * cov);
    } else if (kind == 2) {
        float2 h = i.rect.zw * 0.5;
        float2 c = i.rect.xy + h;
        float rad = max(0.0, min(i.params.y, min(h.x, h.y)));
        float thickness = i.params.z;
        float d_outer = sdf_rounded_box(p, c, h, rad);
        float d_inner = -(d_outer + thickness);
        float d_stroke = max(d_outer, d_inner);
        float cov = clamp(0.5 - d_stroke, 0.0, 1.0);
        if (cov <= 0.0) discard;
        return float4(col.rgb, col.a * cov);
    } else if (kind == 3) {
        float2 center = i.aux.xy;
        float rad = i.params.y;
        float d = length(p - center) - rad;
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        return float4(col.rgb, col.a * cov);
    } else if (kind == 4) {
        float2 p0 = i.aux.xy;
        float2 p1 = i.aux.zw;
        float2 v = p1 - p0;
        float len_sq = dot(v, v);
        float t = 0.0;
        if (len_sq > 1e-6) {
            t = clamp(dot(p - p0, v) / len_sq, 0.0, 1.0);
        }
        float d = length((p - p0) - v * t) - (i.params.z * 0.5);
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        return float4(col.rgb, col.a * cov);
    } else if (kind == 5) {
        float2 uv = lerp(i.aux.xy, i.aux.zw, i.uv);
        float cov = u_atlas.Sample(u_sampler, uv).a;
        if (cov <= 0.0) discard;
        return float4(col.rgb, col.a * cov);
    } else if (kind == 6) {
        float2 uv = lerp(i.aux.xy, i.aux.zw, i.uv);
        if (i.params.w < 0.5) {
            uint tw = 0, th = 0;
            u_atlas.GetDimensions(tw, th);
            float2 tex_sz = float2((float)tw, (float)th);
            uv = (floor(uv * tex_sz) + 0.5) / tex_sz;
        }
        float4 s = u_atlas.Sample(u_sampler, uv);
        float eff_a = s.a * col.a;
        if (eff_a <= 0.0) discard;
        return float4(s.rgb, eff_a);
    }
    discard;
    return float4(0.0, 0.0, 0.0, 0.0);
}
