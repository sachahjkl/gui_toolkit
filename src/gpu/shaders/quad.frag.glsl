#version 450

// Unified 2D UI SDF + atlas fragment shader for gt:gpu (Vulkan 1.3).
// Matches gt:render software rasterizer SDF formulas and half-open clip semantics.

layout(set = 0, binding = 1) uniform sampler2D u_atlas;

layout(location = 0) flat in vec4 v_rect;
layout(location = 1) flat in vec4 v_clip;
layout(location = 2) flat in vec4 v_color;
layout(location = 3) flat in vec4 v_params;
layout(location = 4) flat in vec4 v_aux;
layout(location = 5) in vec2 v_uv;

layout(location = 0) out vec4 out_color;

float sdf_rounded_box(vec2 p, vec2 c, vec2 h, float rad) {
    vec2 q = abs(p - c) - (h - vec2(rad));
    return length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - rad;
}

void main() {
    vec2 p = gl_FragCoord.xy;
    if (p.x < v_clip.x || p.x >= v_clip.z || p.y < v_clip.y || p.y >= v_clip.w) {
        discard;
    }

    int kind = int(v_params.x + 0.5);
    vec4 col = v_color;

    if (kind == 0) {
        // Fill_Rect
        out_color = col;
        return;
    } else if (kind == 1) {
        // Rounded_Rect
        vec2 h = v_rect.zw * 0.5;
        vec2 c = v_rect.xy + h;
        float rad = min(v_params.y, min(h.x, h.y));
        float d = sdf_rounded_box(p, c, h, rad);
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        out_color = vec4(col.rgb, col.a * cov);
        return;
    } else if (kind == 2) {
        // Border_Rect
        vec2 h = v_rect.zw * 0.5;
        vec2 c = v_rect.xy + h;
        float rad = max(0.0, min(v_params.y, min(h.x, h.y)));
        float thickness = v_params.z;
        float d_outer = sdf_rounded_box(p, c, h, rad);
        float d_inner = -(d_outer + thickness);
        float d_stroke = max(d_outer, d_inner);
        float cov = clamp(0.5 - d_stroke, 0.0, 1.0);
        if (cov <= 0.0) discard;
        out_color = vec4(col.rgb, col.a * cov);
        return;
    } else if (kind == 3) {
        // Circle
        vec2 center = v_aux.xy;
        float rad = v_params.y;
        float d = length(p - center) - rad;
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        out_color = vec4(col.rgb, col.a * cov);
        return;
    } else if (kind == 4) {
        // Line
        vec2 p0 = v_aux.xy;
        vec2 p1 = v_aux.zw;
        vec2 v = p1 - p0;
        float len_sq = dot(v, v);
        float t = 0.0;
        if (len_sq > 1e-6) {
            t = clamp(dot(p - p0, v) / len_sq, 0.0, 1.0);
        }
        float d = length((p - p0) - v * t) - (v_params.z * 0.5);
        float cov = clamp(0.5 - d, 0.0, 1.0);
        if (cov <= 0.0) discard;
        out_color = vec4(col.rgb, col.a * cov);
        return;
    } else if (kind == 5) {
        // Text_Glyph: atlas RGBA stores (1, 1, 1, cov)
        vec2 uv = mix(v_aux.xy, v_aux.zw, v_uv);
        float cov = texture(u_atlas, uv).a;
        if (cov <= 0.0) discard;
        out_color = vec4(col.rgb, col.a * cov);
        return;
    } else if (kind == 6) {
        // Image_Blit: atlas RGBA stores straight RGBA8
        vec2 uv = mix(v_aux.xy, v_aux.zw, v_uv);
        if (v_params.w < 0.5) {
            vec2 tex_sz = vec2(textureSize(u_atlas, 0));
            uv = (floor(uv * tex_sz) + 0.5) / tex_sz;
        }
        vec4 s = texture(u_atlas, uv);
        float eff_a = s.a * col.a;
        if (eff_a <= 0.0) discard;
        out_color = vec4(s.rgb, eff_a);
        return;
    }
    discard;
}
