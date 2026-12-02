package tests_shaders

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "gt:render"

// The shaders of the Vulkan and Direct3D 12 backends are Bento (render/*.bento), compiled by Shokado into one SPIR-V and one DXIL blob
// per entry point; the Direct3D 11 backend embeds the HLSL naga wrote from its WGSL (render/*.wgsl) and its DXBC. After editing a
// source, `odin run tools/shaders` writes them again (CI also runs it with -check).

@(private = "file")
SPIRV_MAGIC :: 0x0723_0203

@(private = "file")
is_spirv :: proc(blob: []u8) -> bool {
	if len(blob) < 4 || len(blob) % 4 != 0 { return false }
	magic := u32(blob[0]) | u32(blob[1]) << 8 | u32(blob[2]) << 16 | u32(blob[3]) << 24
	return magic == SPIRV_MAGIC
}

@(private = "file")
is_signed_dxil :: proc(blob: []u8) -> bool {
	if len(blob) <= 32 || string(blob[:4]) != "DXBC" { return false }
	if slice.all_of(blob[4:20], 0) { return false }
	size := int(blob[24]) | int(blob[25]) << 8 | int(blob[26]) << 16 | int(blob[27]) << 24
	return size == len(blob)
}

@(private = "file")
repo_root :: proc() -> string {
	return fmt.tprintf("%s/../..", #directory)
}

// The HLSL names the SHA-256 of the WGSL it was written from: an edited source whose HLSL was not written again fails here.
@(test)
hlsl_matches_wgsl :: proc(t: ^testing.T) {
	for desc, m in render.MODULES {
		want := render.module_header(m, context.temp_allocator)
		testing.expectf(t, strings.has_prefix(desc.hlsl, want),
			"src/render/shaders/%s is stale (it was not written from the current %v): run odin run tools/shaders", desc.file, desc.wgsl_files)
	}
}

// The blobs were written from the current Bento sources, Shokado's version, and skd-llc flags (render/shaders/bento.sha256).
// Every entry point—including the canvas shaders not yet loaded by a backend—has valid SPIR-V and a signed DXIL container.
@(test)
blobs_match_bento :: proc(t: ^testing.T) {
	testing.expectf(t, render.BENTO_BLOBS_HASH == render.bento_hash(context.temp_allocator),
		"src/render/shaders is stale (it was not written from the current Bento sources): run odin run tools/shaders")
	shaders_dir := fmt.tprintf("%s/src/render/shaders", repo_root())
	for e in render.SHADER_ENTRIES {
		if e.spirv != nil {
			testing.expectf(t, is_spirv(e.spirv), "embedded src/render/shaders/%s.spv is not SPIR-V", e.blob)
		}
		// Check on-disk .spv and .dxil for every entry, including canvas blobs (where e.spirv is nil) and Linux DXIL.
		spv, spv_err := os.read_entire_file(fmt.tprintf("%s/%s.spv", shaders_dir, e.blob), context.temp_allocator)
		testing.expectf(t, spv_err == nil && is_spirv(spv), "src/render/shaders/%s.spv is missing or not SPIR-V", e.blob)
		dxil, dxil_err := os.read_entire_file(fmt.tprintf("%s/%s.dxil", shaders_dir, e.blob), context.temp_allocator)
		testing.expectf(t, dxil_err == nil && is_signed_dxil(dxil), "src/render/shaders/%s.dxil is missing or not a signed DXIL container", e.blob)
	}
	when ODIN_OS == .Windows {
		for d, id in render.SHADER_DXIL {
			if d == nil { continue }
			testing.expectf(t, is_signed_dxil(d), "embedded src/render/shaders/%s.dxil is not a signed DXIL container", render.SHADER_ENTRIES[id].blob)
		}
	}
}

// Application shaders shipped in the repository (licence_card and tests/appshaders/test) match their current Bento sources,
// rect.bento, app.bento, Shokado version, and skd-llc flags, and hold valid SPIR-V and signed DXIL containers.
@(test)
app_shaders_match_bento :: proc(t: ^testing.T) {
	App_Case :: struct {
		name, src, dir: string,
	}
	root := repo_root()
	cases := [?]App_Case{
		{"licence_card", "src/ui/licence_card.bento", "src/ui/shaders"},
		{"test", "tests/appshaders/test.bento", "tests/appshaders/shaders"},
	}
	for c in cases {
		src, src_err := os.read_entire_file(fmt.tprintf("%s/%s", root, c.src), context.temp_allocator)
		testing.expectf(t, src_err == nil, "%s cannot be read", c.src)
		if src_err != nil { continue }
		got_hash, hash_err := os.read_entire_file(fmt.tprintf("%s/%s/%s.sha256", root, c.dir, c.name), context.temp_allocator)
		want_hash := render.app_module_hash(string(src), context.temp_allocator)
		testing.expectf(t, hash_err == nil && strings.trim_space(string(got_hash)) == want_hash,
			"%s/%s.sha256 is stale: run odin run tools/shaders -- app %s %s %s", c.dir, c.name, c.name, c.src, c.dir)
		spv, spv_err := os.read_entire_file(fmt.tprintf("%s/%s/%s.spv", root, c.dir, c.name), context.temp_allocator)
		testing.expectf(t, spv_err == nil && is_spirv(spv), "%s/%s.spv is missing or not SPIR-V", c.dir, c.name)
		dxil, dxil_err := os.read_entire_file(fmt.tprintf("%s/%s/%s.dxil", root, c.dir, c.name), context.temp_allocator)
		testing.expectf(t, dxil_err == nil && is_signed_dxil(dxil), "%s/%s.dxil is missing or not a signed DXIL container", c.dir, c.name)
	}
}

// The embedded blobs are what the embedded HLSL compiles to (FXC, on the Direct3D 11 backend).
@(test)
blobs_match_sources :: proc(t: ^testing.T) {
	when render.USE_D3D11 {
		for d, id in render.SHADERS {
			code, ok := render.shader_compile(id, context.temp_allocator)
			testing.expectf(t, ok, "%s %s does not compile", d.name, d.entry)
			testing.expectf(t, len(d.blob) > 0 && slice.equal(code, d.blob), "src/render/shaders/%s is stale: run odin run tools/shaders", d.file)
		}
	}
}

// What is embedded is compiled shader code (DXBC container: its magic, then the size it says it has).
@(test)
blobs_are_dxbc :: proc(t: ^testing.T) {
	for d in render.SHADERS {
		ok := len(d.blob) > 32 && string(d.blob[:4]) == "DXBC"
		if ok {
			size := int(d.blob[24]) | int(d.blob[25]) << 8 | int(d.blob[26]) << 16 | int(d.blob[27]) << 24
			ok = size == len(d.blob)
		}
		testing.expectf(t, ok, "src/render/shaders/%s is not a DXBC container", d.file)
	}
}
