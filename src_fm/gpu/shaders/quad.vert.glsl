#version 450

// Unified 2D UI quad vertex-pulling shader for gt:gpu (Vulkan 1.3).
// Reads Gpu_Quad instances directly from an SSBO via gl_InstanceIndex; zero vertex buffers.

struct GpuQuad {
    vec4 rect;   // x, y, w, h in pixel space
    vec4 clip;   // clip_x0, clip_y0, clip_x1, clip_y1 in pixel space
    vec4 color;  // r, g, b, a in [0, 1] sRGB
    vec4 params; // kind, radius, thickness, filter_flags
    vec4 aux;    // Text/Image: (u0,v0,u1,v1); Circle: (cx,cy,0,0); Line: (p0x,p0y,p1x,p1y)
};

layout(std430, set = 0, binding = 0) readonly buffer QuadBuffer {
    GpuQuad quads[];
};

layout(push_constant) uniform PushConstants {
    vec2 viewport;
} pc;

layout(location = 0) flat out vec4 v_rect;
layout(location = 1) flat out vec4 v_clip;
layout(location = 2) flat out vec4 v_color;
layout(location = 3) flat out vec4 v_params;
layout(location = 4) flat out vec4 v_aux;
layout(location = 5) out vec2 v_uv;

void main() {
    GpuQuad q = quads[gl_InstanceIndex];
    const vec2 corners[6] = vec2[6](
        vec2(0.0, 0.0),
        vec2(1.0, 0.0),
        vec2(0.0, 1.0),
        vec2(1.0, 0.0),
        vec2(1.0, 1.0),
        vec2(0.0, 1.0)
    );
    vec2 c = corners[gl_VertexIndex];
    vec2 px = q.rect.xy + c * q.rect.zw;
    vec2 ndc = (px / pc.viewport) * 2.0 - 1.0;
    gl_Position = vec4(ndc, 0.0, 1.0);

    v_rect = q.rect;
    v_clip = q.clip;
    v_color = q.color;
    v_params = q.params;
    v_aux = q.aux;
    v_uv = c;
}
