#+build windows
package render

@(require) import "base:runtime"
@(require) import "core:crypto/hash"
@(require) import "core:encoding/hex"
@(require) import "core:os"
@(require) import "core:path/filepath"
import "core:testing"
@(require) import flate "../flate"

// The device of a test comes from the Agility SDK the test program embeds compressed, through its device factory on the user's
// cache folder (the program has no D3D12Core.dll beside it), and runs shader model 6.9 (WARP 1.0.22 beside the test programs).
@(test)
the_device_comes_from_the_embedded_runtime :: proc(t: ^testing.T) {
	when HAS_D3D12 {
		if !testing.expect(t, len(D12_AGILITY_ZLIB) > 0, "the Agility SDK is embedded compressed (tk fetch_d3d12 before the build)") { return }
		r: Renderer
		if !testing.expect(t, init_offscreen(&r, {8, 8}, software = true), "a device") { return }
		defer destroy(&r)
		if !is_d3d12(&r) { return }
		dir, why, _, _ := d3d12_runtime()
		if !testing.expectf(t, dir != "", "the device factory: %s", why) { return }
		core, _ := filepath.join({dir, D12_CORE_DLL}, context.temp_allocator)
		testing.expect(t, d12_file_sha256_is(core, D12_AGILITY_SHA256), "the cache holds the pinned runtime")
		testing.expect(t, filepath.base(dir) == D12_AGILITY_SHA256, "in the folder its SHA-256 names")
		beside, _ := filepath.join({d12_exe_dir(), D12_CORE_DLL}, context.temp_allocator)
		testing.expect(t, !os.exists(beside), "nothing beside the program")
		highest, fits := d12_shader_model(r.d12.device)
		testing.expectf(t, fits, "shader model %s, the program's %s", d12_model_text(highest), d12_model_text(D12_SHADER_MODEL))
	}
}

// Compressing and decompressing the Agility payload with gt:flate roundtrips identically, rejects corrupt bytes, and shrinks
// the embedded D3D12Core.dll when present in the build.
@(test)
agility_zlib_roundtrip_and_rejection :: proc(t: ^testing.T) {
	when HAS_D3D12 {
		sample := make([]u8, 64 * 1024, context.temp_allocator)
		for i in 0 ..< len(sample) { sample[i] = u8((i * 131 + (i >> 6)) & 0xFF) }
		compressed := flate.deflate(.Zlib, sample, context.temp_allocator)
		testing.expect(t, len(compressed) > 0 && len(compressed) < len(sample), "zlib shrinks compressible payload")
		raw, ok := d12_agility_decompress(compressed, runtime.heap_allocator())
		defer delete(raw, runtime.heap_allocator())
		testing.expect(t, ok && len(raw) == len(sample) && string(raw) == string(sample), "roundtrip matches byte for byte")

		_, empty_ok := d12_agility_decompress(nil, context.temp_allocator)
		testing.expect(t, !empty_ok, "empty payload is refused")
		bad := []u8{0x78, 0x9C, 0xFF, 0xFF, 0x00}
		_, bad_ok := d12_agility_decompress(bad, context.temp_allocator)
		testing.expect(t, !bad_ok, "corrupt payload is refused")

		if len(D12_AGILITY_ZLIB) > 0 {
			dll, dll_ok := d12_agility_decompress(D12_AGILITY_ZLIB, runtime.heap_allocator())
			defer delete(dll, runtime.heap_allocator())
			testing.expect(t, dll_ok && len(dll) > len(D12_AGILITY_ZLIB), "embedded D3D12Core.dll.zlib inflates larger than compressed")
			digest := hash.hash_bytes(.SHA256, dll, context.temp_allocator)
			testing.expect_value(t, string(hex.encode(digest, context.temp_allocator)), D12_AGILITY_SHA256)
		}
	}
}
