package render

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:strings"

// The Direct3D 11 backend's shaders are still WGSL (render/*.wgsl), until Direct3D 12 replaces it: naga (tools/wgsl2hlsl, pinned
// exactly and by Cargo.lock) writes their HLSL (render/shaders/*.hlsl), compiled ahead of time to DXBC (render/shaders/*.dxbc) and
// embedded: compiling the shaders when the renderer starts took about 280 ms of every launch. The other backends' shaders are
// Bento (below). On Windows `odin run tools/shaders` writes the HLSL and the DXBC from the WGSL too; tests/shaders fails when a
// WGSL source changed and the HLSL (its header names the SHA-256 of the sources it came from) or a blob was not written again.
// -define:RENDER_COMPILE_SHADERS=true compiles the generated HLSL at start-up instead (while experimenting with the compiler flags).

RENDER_COMPILE_SHADERS :: #config(RENDER_COMPILE_SHADERS, false)

WGSL_RECT :: #load("rect.wgsl", string)
WGSL_FILTER :: #load("filter.wgsl", string)
WGSL_SLUG :: #load("slug.wgsl", string)
WGSL_VIDEO :: #load("video.wgsl", string)
WGSL_CANVAS :: #load("canvas.wgsl", string)
WGSL_DUAL_ENABLE :: #load("dual_enable.wgsl", string)
WGSL_RECT_DUAL :: #load("rect_dual.wgsl", string)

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

// The shaders of the Vulkan and Direct3D 12 backends are Bento (render/*.bento), compiled ahead of time by Shokado
// (src/md/infrastructure/shaders.md): `odin run tools/shaders` writes render/shaders/<entry>.spv and <entry>.dxil, one blob
// per entry point (Entry_Desc.blob), and render/shaders/bento.sha256, the SHA-256 of the sources and of Shokado's version they were written from
// (bento_hash). tests/shaders fails when a source changed and the blobs were not written again. No shader compiler runs in a
// program.
SHOKADO_VERSION :: "0.1.0-alpha"
// Flags passed to skd-llc when generating SPIR-V and DXIL: hashed with the sources so a flag change invalidates existing blobs.
SHOKADO_SPIRV_FLAGS :: []string{"--opt", "--target=spirv", "--env=vulkan1.3"}
SHOKADO_DXIL_FLAGS :: []string{"--opt", "--target=dxil"}

// A Bento file: a module others import (`module` names it), or a file of entry points.
Bento_File :: enum u8 { Rect, Slug, Frame, Filter, Mip, Video, Canvas, App }

Bento_Desc :: struct {
	path:   string,   // render/<path>
	module: string,   // the module it declares ("": a file of entry points)
	text:   string,
}

BENTO := [Bento_File]Bento_Desc{
	.Rect   = {"rect.bento", "rect", #load("rect.bento", string)},
	.Slug   = {"slug.bento", "slug", #load("slug.bento", string)},
	.Frame  = {"frame.bento", "", #load("frame.bento", string)},
	.Filter = {"filter.bento", "", #load("filter.bento", string)},
	.Mip    = {"mip.bento", "", #load("mip.bento", string)},
	.Video  = {"video.bento", "", #load("video.bento", string)},
	.Canvas = {"canvas.bento", "", #load("canvas.bento", string)},
	// the entry point of an application shader: compiled with the program's module `app` (app_shader.odin)
	.App    = {"app.bento", "", #load("app.bento", string)},
}

// An entry point the backends draw with, and the file it is in.
Shader_Entry :: enum u8 {
	Vs_Main, Ps_Main, Ps_Main_Dual, Vs_Slug, Ps_Slug, Ps_Slug_Dual,
	Vs_Fx, Ps_Fx, Vs_Mip, Ps_Mip, Ps_Copy, Vs_Video, Ps_Video,
	Vs_Canvas, Ps_Canvas, Vs_Full, Ps_Canvas_Fx,
}

Entry_Desc :: struct {
	file:  Bento_File,
	name:  cstring,   // the entry point's name in the source and in the blobs
	blob:  string,    // render/shaders/<blob>.spv and .dxil
	spirv: []u8,      // nil: no backend loads it
}

SHADER_ENTRIES := [Shader_Entry]Entry_Desc{
	.Vs_Main      = {.Frame, "vs_main", "vs_main", #load("shaders/vs_main.spv")},
	.Ps_Main      = {.Frame, "ps_main", "ps_main", #load("shaders/ps_main.spv")},
	.Ps_Main_Dual = {.Frame, "ps_main_dual", "ps_main_dual", #load("shaders/ps_main_dual.spv")},
	.Vs_Slug      = {.Frame, "vs_slug", "vs_slug", #load("shaders/vs_slug.spv")},
	.Ps_Slug      = {.Frame, "ps_slug", "ps_slug", #load("shaders/ps_slug.spv")},
	.Ps_Slug_Dual = {.Frame, "ps_slug_dual", "ps_slug_dual", #load("shaders/ps_slug_dual.spv")},
	.Vs_Fx        = {.Filter, "vs_fx", "vs_fx", #load("shaders/vs_fx.spv")},
	.Ps_Fx        = {.Filter, "ps_fx", "ps_fx", #load("shaders/ps_fx.spv")},
	.Vs_Mip       = {.Mip, "vs_mip", "vs_mip", #load("shaders/vs_mip.spv")},
	.Ps_Mip       = {.Mip, "ps_mip", "ps_mip", #load("shaders/ps_mip.spv")},
	.Ps_Copy      = {.Mip, "ps_copy", "ps_copy", #load("shaders/ps_copy.spv")},
	.Vs_Video     = {.Video, "vs_video", "vs_video", #load("shaders/vs_video.spv")},
	.Ps_Video     = {.Video, "ps_video", "ps_video", #load("shaders/ps_video.spv")},
	// the canvas (canvas.odin) draws on Direct3D 11 only: these are written and checked, and no backend loads them yet
	.Vs_Canvas    = {.Canvas, "vs_canvas", "vs_canvas", nil},
	.Ps_Canvas    = {.Canvas, "ps_canvas", "ps_canvas", nil},
	.Vs_Full      = {.Canvas, "vs_full", "canvas_vs_full", nil},
	.Ps_Canvas_Fx = {.Canvas, "ps_fx", "canvas_ps_fx", nil},
}

// The DXIL of the same entry points (render/shaders/<blob>.dxil), embedded on Windows only: the Direct3D 12 backend's.
when ODIN_OS == .Windows {
	SHADER_DXIL := [Shader_Entry][]u8{
		.Vs_Main      = #load("shaders/vs_main.dxil"),
		.Ps_Main      = #load("shaders/ps_main.dxil"),
		.Ps_Main_Dual = #load("shaders/ps_main_dual.dxil"),
		.Vs_Slug      = #load("shaders/vs_slug.dxil"),
		.Ps_Slug      = #load("shaders/ps_slug.dxil"),
		.Ps_Slug_Dual = #load("shaders/ps_slug_dual.dxil"),
		.Vs_Fx        = #load("shaders/vs_fx.dxil"),
		.Ps_Fx        = #load("shaders/ps_fx.dxil"),
		.Vs_Mip       = #load("shaders/vs_mip.dxil"),
		.Ps_Mip       = #load("shaders/ps_mip.dxil"),
		.Ps_Copy      = #load("shaders/ps_copy.dxil"),
		.Vs_Video     = #load("shaders/vs_video.dxil"),
		.Ps_Video     = #load("shaders/ps_video.dxil"),
		.Vs_Canvas    = nil,
		.Ps_Canvas    = nil,
		.Vs_Full      = nil,
		.Ps_Canvas_Fx = nil,
	}
}

// What render/shaders/bento.sha256 says: the SHA-256 the blobs were written from.
BENTO_BLOBS_HASH :: #load("shaders/bento.sha256", string)

// Writes Shokado's version and skd-llc flags into a hash builder so renderer and app hashes record the exact codegen settings.
@(private)
write_shokado_flags :: proc(b: ^strings.Builder) {
	strings.write_string(b, SHOKADO_VERSION)
	for flag in SHOKADO_SPIRV_FLAGS {
		strings.write_byte(b, '\n')
		strings.write_string(b, flag)
	}
	for flag in SHOKADO_DXIL_FLAGS {
		strings.write_byte(b, '\n')
		strings.write_string(b, flag)
	}
}

// The SHA-256 (hex) of Shokado's version, skd-llc flags, and every renderer Bento source in BENTO's order.
bento_hash_sources :: proc(texts: [Bento_File]string, allocator := context.allocator) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_shokado_flags(&b)
	for d, f in BENTO {
		strings.write_byte(&b, '\n')
		strings.write_string(&b, d.path)
		strings.write_byte(&b, '\n')
		strings.write_string(&b, texts[f])
	}
	digest := hash.hash_string(.SHA256, strings.to_string(b), context.temp_allocator)
	return string(hex.encode(digest, allocator))
}

// The SHA-256 (hex) of every embedded Bento source of the renderer, in BENTO's order, with Shokado's version and skd-llc flags.
bento_hash :: proc(allocator := context.allocator) -> string {
	texts: [Bento_File]string
	for d, f in BENTO { texts[f] = d.text }
	return bento_hash_sources(texts, allocator)
}

// The Direct3D compilation of these shaders (compile_hlsl, shader_compile, shader_code, shader_code_done) lives in
// shaders_d3d.odin: it names d3d11.IBlob and is built on Windows only. The tables above are shared (the backends,
// tools/shaders and tests/shaders read them).
