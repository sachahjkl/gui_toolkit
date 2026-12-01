package render

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:strings"

// The shaders are written once, in WGSL (render/*.wgsl), and translated when the toolkit is built by naga (tools/wgsl2hlsl, pinned
// exactly and by Cargo.lock): the Vulkan backend uses the SPIR-V it writes (render/shaders/*.spv), the Direct3D 11 backend the HLSL
// it writes (render/shaders/*.hlsl) compiled ahead of time to DXBC (render/shaders/*.dxbc). Both are embedded: compiling the shaders when the renderer starts took
// about 280 ms of every launch. `odin run tools/shaders` writes the HLSL and the blobs from the WGSL; tests/shaders fails when a
// WGSL source changed and the HLSL (its header names the SHA-256 of the sources it came from) or a blob was not written again.
// -define:RENDER_COMPILE_SHADERS=true compiles the generated HLSL at start-up instead (while experimenting with the compiler flags).

RENDER_COMPILE_SHADERS :: #config(RENDER_COMPILE_SHADERS, false)

WGSL_RECT :: #load("rect.wgsl", string)
WGSL_FILTER :: #load("filter.wgsl", string)
WGSL_SLUG :: #load("slug.wgsl", string)
WGSL_VIDEO :: #load("video.wgsl", string)
WGSL_MIP :: #load("mip.wgsl", string)   // Vulkan only: Direct3D 11 has GenerateMips
WGSL_CANVAS :: #load("canvas.wgsl", string)
WGSL_DUAL_ENABLE :: #load("dual_enable.wgsl", string)
WGSL_RECT_DUAL :: #load("rect_dual.wgsl", string)
WGSL_SLUG_DUAL :: #load("slug_dual.wgsl", string)   // Vulkan only: on Direct3D 11 the text of the atlas has its own (rect_dual.wgsl)

// The Direct3D 11 slots of the resources of the WGSL (group.binding = register): what naga is told when it writes the HLSL, and what
// the backend binds (bind_main, run_pass, slug_bind_inputs). Samplers: s0 atlas (bilinear), s1 images (trilinear), s2 tiled images.
RECT_BINDINGS :: []string{
	"0.0=b0", "0.1=b2", "0.2=t2", "0.3=t3", "0.4=t4", "0.5=t6", "0.6=t7", "0.7=t8", "0.8=t9", "0.9=t10",
	"0.10=s0", "0.11=s1", "0.12=s2", "1.0=t0", "1.1=t1", "1.2=t5",
}
SLUG_BINDINGS :: []string{
	"0.0=b0", "0.1=b2", "0.2=t2", "0.3=t3", "0.4=t4", "0.5=t6", "0.6=t7", "0.7=t8", "0.8=t9", "0.9=t10",
	"0.10=s0", "0.11=s1", "0.12=s2", "1.0=t0", "1.1=t1", "1.2=t5", "1.3=t11", "1.4=t12",
}
FILTER_BINDINGS :: []string{"0.0=b1", "0.1=t0", "0.2=t1", "0.3=s0"}
VIDEO_BINDINGS :: []string{"0.0=b0", "0.1=t0", "0.2=t1", "0.3=t2", "0.4=s0"}
// canvas.wgsl: b0 target constants, t0 shape heap, t1 paints, t2 gradient stops, b1 filter pass; samplers point, linear (mips),
// anisotropic, linear wrap, point wrap; t3 the paint's image (or the source of a filter pass), t4 the clip mask, t5 the backdrop
CANVAS_BINDINGS :: []string{
	"0.0=b0", "0.1=t0", "0.2=t1", "0.3=t2", "0.4=b1", "0.5=s0", "0.6=s1", "0.7=s2", "0.8=s3", "0.9=s4",
	"1.0=t3", "1.1=t4", "1.2=t5",
}

NAGA_VERSION :: "29.0.4"

// A shader module: the WGSL files that make it (concatenated, in order, a newline after each) and the HLSL written from them.
Shader_Module :: enum u8 { Rect, Filter, Slug, Video, Canvas, Rect_Dual }

Module_Desc :: struct {
	file:       string,     // render/shaders/<file>: the generated HLSL
	wgsl_files: []string,   // render/<name>: the sources
	wgsl:       []string,
	bindings:   []string,
	hlsl:       string,     // the HLSL that is embedded
}

MODULES := [Shader_Module]Module_Desc{
	.Rect   = {"rect.hlsl", {"rect.wgsl"}, {WGSL_RECT}, RECT_BINDINGS, #load("shaders/rect.hlsl", string)},
	.Filter = {"filter.hlsl", {"filter.wgsl"}, {WGSL_FILTER}, FILTER_BINDINGS, #load("shaders/filter.hlsl", string)},
	// the Slug text shaders use the helpers of rect.wgsl (transforms, clips, text correction): one module, rect.wgsl first
	.Slug   = {"slug.hlsl", {"rect.wgsl", "slug.wgsl"}, {WGSL_RECT, WGSL_SLUG}, SLUG_BINDINGS, #load("shaders/slug.hlsl", string)},
	.Video  = {"video.hlsl", {"video.wgsl"}, {WGSL_VIDEO}, VIDEO_BINDINGS, #load("shaders/video.hlsl", string)},
	.Canvas = {"canvas.hlsl", {"canvas.wgsl"}, {WGSL_CANVAS}, CANVAS_BINDINGS, #load("shaders/canvas.hlsl", string)},
	// a module of its own: the extension it enables is the device's to have, and the blob is made only when text asks for it
	.Rect_Dual = {"rect_dual.hlsl", {"dual_enable.wgsl", "rect.wgsl", "rect_dual.wgsl"}, {WGSL_DUAL_ENABLE, WGSL_RECT, WGSL_RECT_DUAL}, RECT_BINDINGS, #load("shaders/rect_dual.hlsl", string)},
}

RECT_ENTRY :: "@fragment fn ps_main(i: PSIn) -> @location(0) float4 {"
RECT_ENTRY_AS_FUNCTION :: "fn rect_shade(i: PSIn) -> float4 {"

// The WGSL of a module as naga reads it (and as the SHA-256 below is taken).
module_source :: proc(m: Shader_Module, allocator := context.allocator) -> string {
	b := make([dynamic]u8, allocator)
	for s in MODULES[m].wgsl {
		append(&b, s)
		append(&b, '\n')
	}
	// rect_dual.wgsl has an entry point of its own around the body of rect.wgsl's
	if m == .Rect_Dual {
		out, _ := strings.replace_all(string(b[:]), RECT_ENTRY, RECT_ENTRY_AS_FUNCTION, allocator)
		delete(b)
		return out
	}
	return string(b[:])
}

// The SHA-256 of the sources of a module, in hex.
module_hash :: proc(m: Shader_Module, allocator := context.allocator) -> string {
	src := module_source(m, context.temp_allocator)
	digest := hash.hash_string(.SHA256, src, context.temp_allocator)
	return string(hex.encode(digest, allocator))
}

// The first line of a generated HLSL file.
module_header :: proc(m: Shader_Module, allocator := context.allocator) -> string {
	return fmt.aprintf("// Generated by tools/shaders (naga %s) from %v: sha256 %s. Do not edit.\n", NAGA_VERSION, MODULES[m].wgsl_files, module_hash(m, context.temp_allocator), allocator = allocator)
}

Shader_Id :: enum u8 {
	Rect_VS,
	Rect_PS,
	Filter_VS,
	Filter_PS,
	Slug_VS,
	Slug_PS,
	Video_VS,
	Video_PS,
	Canvas_VS,
	Canvas_PS,
	Canvas_Full_VS,
	Canvas_Fx_PS,
	Rect_Dual_PS,
}

Shader_Desc :: struct {
	module: Shader_Module,
	name:   cstring,   // the file name the compiler reports errors against
	entry:  cstring,
	target: cstring,
	file:   string,    // render/shaders/<file>: the compiled blob
	blob:   []u8,      // what was compiled ahead of time
}

SHADERS := [Shader_Id]Shader_Desc{
	.Rect_VS   = {.Rect, "rect.hlsl", "vs_main", "vs_5_0", "rect_vs.dxbc", #load("shaders/rect_vs.dxbc")},
	.Rect_PS   = {.Rect, "rect.hlsl", "ps_main", "ps_5_0", "rect_ps.dxbc", #load("shaders/rect_ps.dxbc")},
	.Filter_VS = {.Filter, "filter.hlsl", "vs_fx", "vs_5_0", "filter_vs.dxbc", #load("shaders/filter_vs.dxbc")},
	.Filter_PS = {.Filter, "filter.hlsl", "ps_fx", "ps_5_0", "filter_ps.dxbc", #load("shaders/filter_ps.dxbc")},
	.Slug_VS   = {.Slug, "slug.hlsl", "vs_slug", "vs_5_0", "slug_vs.dxbc", #load("shaders/slug_vs.dxbc")},
	.Slug_PS   = {.Slug, "slug.hlsl", "ps_slug", "ps_5_0", "slug_ps.dxbc", #load("shaders/slug_ps.dxbc")},
	.Video_VS  = {.Video, "video.hlsl", "vs_video", "vs_5_0", "video_vs.dxbc", #load("shaders/video_vs.dxbc")},
	.Video_PS  = {.Video, "video.hlsl", "ps_video", "ps_5_0", "video_ps.dxbc", #load("shaders/video_ps.dxbc")},
	.Canvas_VS = {.Canvas, "canvas.hlsl", "vs_canvas", "vs_5_0", "canvas_vs.dxbc", #load("shaders/canvas_vs.dxbc")},
	.Canvas_PS = {.Canvas, "canvas.hlsl", "ps_canvas", "ps_5_0", "canvas_ps.dxbc", #load("shaders/canvas_ps.dxbc")},
	.Canvas_Full_VS = {.Canvas, "canvas.hlsl", "vs_full", "vs_5_0", "canvas_full_vs.dxbc", #load("shaders/canvas_full_vs.dxbc")},
	.Canvas_Fx_PS = {.Canvas, "canvas.hlsl", "ps_fx", "ps_5_0", "canvas_fx_ps.dxbc", #load("shaders/canvas_fx_ps.dxbc")},
	.Rect_Dual_PS = {.Rect_Dual, "rect_dual.hlsl", "ps_main_dual", "ps_5_0", "rect_dual_ps.dxbc", #load("shaders/rect_dual_ps.dxbc")},
}

// The SPIR-V of the Vulkan backend (vk_*.odin): each module's entry points in one file, render/shaders/<file>, written by
// tools/shaders with naga (the same pinned translator) from the WGSL of the same pipelines. Beside each, <file>.sha256
// names the SHA-256 of the WGSL it was written from (spirv_hash): tests/shaders fails when a source changed and the SPIR-V was not
// written again. No shader compiler runs in a program.
Spirv_Module :: enum u8 { Rect, Rect_Dual, Slug, Slug_Dual, Filter, Mip, Video }

Spirv_Desc :: struct {
	file:   string,   // render/shaders/<file>
	spirv:  []u8,     // what is embedded
	source: string,   // the SHA-256 (hex) of the WGSL it was written from
}

SPIRV_MODULES := [Spirv_Module]Spirv_Desc{
	.Rect      = {"rect.spv", #load("shaders/rect.spv"), #load("shaders/rect.spv.sha256", string)},
	.Rect_Dual = {"rect_dual.spv", #load("shaders/rect_dual.spv"), #load("shaders/rect_dual.spv.sha256", string)},
	.Slug      = {"slug.spv", #load("shaders/slug.spv"), #load("shaders/slug.spv.sha256", string)},
	.Slug_Dual = {"slug_dual.spv", #load("shaders/slug_dual.spv"), #load("shaders/slug_dual.spv.sha256", string)},
	.Filter    = {"filter.spv", #load("shaders/filter.spv"), #load("shaders/filter.spv.sha256", string)},
	.Mip       = {"mip.spv", #load("shaders/mip.spv"), #load("shaders/mip.spv.sha256", string)},
	.Video     = {"video.spv", #load("shaders/video.spv"), #load("shaders/video.spv.sha256", string)},
}

// The WGSL naga reads for a SPIR-V module: the files of the module, each followed by a newline.
spirv_source :: proc(m: Spirv_Module, allocator := context.allocator) -> string {
	switch m {
	case .Rect:      return module_source(.Rect, allocator)
	case .Rect_Dual: return module_source(.Rect_Dual, allocator)
	case .Slug:      return module_source(.Slug, allocator)
	case .Filter:    return module_source(.Filter, allocator)
	case .Slug_Dual: return strings.concatenate({WGSL_DUAL_ENABLE, "\n", WGSL_RECT, "\n", WGSL_SLUG, "\n", WGSL_SLUG_DUAL, "\n"}, allocator)
	case .Mip:       return strings.concatenate({WGSL_MIP, "\n"}, allocator)
	case .Video:     return strings.concatenate({WGSL_VIDEO, "\n"}, allocator)
	}
	return ""
}

// The SHA-256 of a SPIR-V module's WGSL, in hex.
spirv_hash :: proc(m: Spirv_Module, allocator := context.allocator) -> string {
	src := spirv_source(m, context.temp_allocator)
	digest := hash.hash_string(.SHA256, src, context.temp_allocator)
	return string(hex.encode(digest, allocator))
}

// The Direct3D compilation of these shaders (compile_hlsl, shader_compile, shader_code, shader_code_done) lives in
// shaders_d3d.odin: it names d3d11.IBlob and is built on Windows only. The WGSL sources and the module / shader tables
// above are shared (the Vulkan backend, tools/shaders and tests/shaders read them).
