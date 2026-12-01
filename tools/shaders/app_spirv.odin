package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "../../src/render"

// The SPIR-V of an application shader for the Vulkan backend: rect.wgsl + app.wgsl + <file> by naga into <dir>/<name>.spv, on every
// system (render.create_app_shader takes it as App_Shader_Desc.spirv, checked against the same <name>.sha256 as the DXBC).
// `check`: only compare. The files that differ.
write_app_spirv :: proc(root, exe, name, file_abs, dir_abs: string, check: bool) -> (stale: int) {
	tmp_dir, _ := filepath.join({root, "build", "tmp"}, context.temp_allocator)
	_ = os.make_directory_all(tmp_dir)
	out, _ := filepath.join({tmp_dir, fmt.tprintf("app_%s.spv", name)}, context.temp_allocator)
	rect, _ := filepath.join({root, "src", "render", "rect.wgsl"}, context.temp_allocator)
	app, _ := filepath.join({root, "src", "render", "app.wgsl"}, context.temp_allocator)
	if !run_naga(exe, "--spirv", out, "--", rect, app, file_abs) {
		fmt.eprintln("shaders: naga failed on", file_abs)
		os.exit(1)
	}
	code, rerr := os.read_entire_file(out, context.temp_allocator)
	if rerr != nil { fmt.eprintln("shaders: no SPIR-V for", file_abs); os.exit(1) }
	path, _ := filepath.join({dir_abs, fmt.tprintf("%s.spv", name)}, context.temp_allocator)
	old, _ := os.read_entire_file(path, context.temp_allocator)
	if slice.equal(old, code) { return 0 }
	if check { fmt.printfln("%s is stale", path); return 1 }
	_ = os.make_directory_all(dir_abs)
	if err := os.write_entire_file(path, code); err != nil { fmt.eprintln("shaders: cannot write", path, err); os.exit(1) }
	fmt.printfln("%s written (%d bytes)", path, len(code))
	return 1
}

// The SHA-256 of the module's source into <dir>/<name>.sha256 (what both blobs were written from).
write_app_hash :: proc(source: string, name, dir_abs: string, check: bool) -> (stale: int) {
	hash := render.app_module_hash(source, context.temp_allocator)
	path, _ := filepath.join({dir_abs, fmt.tprintf("%s.sha256", name)}, context.temp_allocator)
	old, _ := os.read_entire_file(path, context.temp_allocator)
	if strings.trim_space(string(old)) == hash { return 0 }
	if check { fmt.printfln("%s is stale", path); return 1 }
	_ = os.make_directory_all(dir_abs)
	if err := os.write_entire_file(path, transmute([]u8)hash); err != nil { fmt.eprintln("shaders: cannot write", path, err); os.exit(1) }
	fmt.printfln("%s written", path)
	return 1
}

// The arguments of `app`: <name> <file.wgsl> <dir> [-check].
app_args :: proc() -> (name, file_abs, dir_abs, source: string, check: bool) {
	pos: [dynamic]string
	for a in os.args[2:] {
		if a == "-check" { check = true } else { append(&pos, a) }
	}
	if len(pos) != 3 {
		fmt.eprintln("usage: odin run tools/shaders -- app <name> <file.wgsl> <dir> [-check]")
		os.exit(2)
	}
	name = pos[0]
	text, rerr := os.read_entire_file(pos[1], context.temp_allocator)
	if rerr != nil { fmt.eprintln("shaders: cannot read", pos[1]); os.exit(1) }
	source = string(text)
	file_abs, _ = filepath.abs(pos[1], context.temp_allocator)
	dir_abs, _ = filepath.abs(pos[2], context.temp_allocator)
	return
}
