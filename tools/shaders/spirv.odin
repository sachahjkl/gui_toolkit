package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:time"
import "../../src/render"

// The SPIR-V of the Vulkan backend (render.SPIRV_MODULES): each module written by naga into render/shaders/<file>, and the SHA-256
// of its WGSL into <file>.sha256. The same on every system. `check`: only compare. The modules that differ.
write_spirv :: proc(root: string, exe: string, check: bool) -> (stale: int) {
	shaders_dir, _ := filepath.join({root, "src", "render", "shaders"}, context.temp_allocator)
	tmp_dir, _ := filepath.join({root, "build", "tmp"}, context.temp_allocator)
	_ = os.make_directory_all(tmp_dir)
	for desc, m in render.SPIRV_MODULES {
		t0 := time.tick_now()
		src, _ := filepath.join({tmp_dir, fmt.tprintf("%s.wgsl", desc.file)}, context.temp_allocator)
		if werr := os.write_entire_file(src, transmute([]u8)render.spirv_source(m, context.temp_allocator)); werr != nil {
			fmt.eprintln("shaders: cannot write", src, werr)
			os.exit(1)
		}
		out, _ := filepath.join({tmp_dir, desc.file}, context.temp_allocator)
		if !run_naga(exe, "--spirv", out, "--", src) {
			fmt.eprintln("shaders: naga failed on", desc.file)
			os.exit(1)
		}
		code, rerr := os.read_entire_file(out, context.temp_allocator)
		if rerr != nil { fmt.eprintln("shaders: no output for", desc.file); os.exit(1) }
		sum := render.spirv_hash(m, context.temp_allocator)
		if slice.equal(code, desc.spirv) && sum == desc.source {
			fmt.printfln("%s up to date (naga %.1f s)", desc.file, time.duration_seconds(time.tick_since(t0)))
			continue
		}
		stale += 1
		if check { fmt.printfln("%s is stale", desc.file); continue }
		path, _ := filepath.join({shaders_dir, desc.file}, context.temp_allocator)
		if err := os.write_entire_file(path, code); err != nil { fmt.eprintln("shaders: cannot write", path, err); os.exit(1) }
		if err := os.write_entire_file(fmt.tprintf("%s.sha256", path), transmute([]u8)sum); err != nil { fmt.eprintln("shaders: cannot write", path, err); os.exit(1) }
		fmt.printfln("%s written (%d bytes)", desc.file, len(code))
	}
	return
}
