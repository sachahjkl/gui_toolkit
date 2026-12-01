package tests_shaders

@(require) import "core:slice"
import "core:strings"
import "core:testing"
import "gt:render"

// The shaders of the Vulkan and Direct3D 12 backends are Bento (render/*.bento), compiled by Shokado into one SPIR-V and one DXIL blob
// per entry point; the Direct3D 11 backend embeds the HLSL naga wrote from its WGSL (render/*.wgsl) and its DXBC. After editing a
// source, `odin run tools/shaders` writes them again (CI also runs it with -check).


// The HLSL names the SHA-256 of the WGSL it was written from: an edited source whose HLSL was not written again fails here.
@(test)
hlsl_matches_wgsl :: proc(t: ^testing.T) {
	for desc, m in render.MODULES {
		want := render.module_header(m, context.temp_allocator)
		testing.expectf(t, strings.has_prefix(desc.hlsl, want),
			"src/render/shaders/%s is stale (it was not written from the current %v): run odin run tools/shaders", desc.file, desc.wgsl_files)
	}
}

// The blobs were written from the current Bento sources and Shokado's version (render/shaders/bento.sha256), and are SPIR-V: its
// magic number, then whole words. On Windows the DXIL is embedded too: a DXBC container (DXIL's), signed (its checksum not zero).
@(test)
blobs_match_bento :: proc(t: ^testing.T) {
	SPIRV_MAGIC :: 0x0723_0203
	testing.expectf(t, render.BENTO_BLOBS_HASH == render.bento_hash(context.temp_allocator),
		"src/render/shaders is stale (it was not written from the current Bento sources): run odin run tools/shaders")
	for e in render.SHADER_ENTRIES {
		if e.spirv == nil { continue }
		magic := len(e.spirv) >= 4 ? u32(e.spirv[0]) | u32(e.spirv[1]) << 8 | u32(e.spirv[2]) << 16 | u32(e.spirv[3]) << 24 : 0
		testing.expectf(t, magic == SPIRV_MAGIC && len(e.spirv) % 4 == 0, "src/render/shaders/%s.spv is not SPIR-V", e.blob)
	}
	when ODIN_OS == .Windows {
		for d, id in render.SHADER_DXIL {
			if d == nil { continue }
			ok := len(d) > 32 && string(d[:4]) == "DXBC" && !slice.all_of(d[4:20], 0)
			testing.expectf(t, ok, "src/render/shaders/%s.dxil is not a signed DXIL container", render.SHADER_ENTRIES[id].blob)
		}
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
