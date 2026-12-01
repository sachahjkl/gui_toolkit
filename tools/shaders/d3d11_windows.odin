// The Direct3D 11 backend's shaders, until Direct3D 12 replaces it: its WGSL (render/*.wgsl) by naga into HLSL (render/shaders/*.hlsl,
// tools/wgsl2hlsl, built by tools/tk build_naga), then each entry point by D3DCompile into DXBC (render/shaders/*.dxbc). tests/shaders
// checks the SHA-256 of the sources named by the header of each HLSL file, and that each blob is what its HLSL compiles to.
package main

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import "../../src/render"
import tk "../tk"

// The Direct3D 11 backend's HLSL (naga) and DXBC (D3DCompile). The files that differ.
write_d3d11 :: proc(root: string, check: bool) -> (stale: int) {
	exe := naga_exe(root)
	shaders_dir, _ := filepath.join({root, "src", "render", "shaders"}, context.temp_allocator)
	tmp_dir, _ := filepath.join({root, "build", "tmp"}, context.temp_allocator)
	build_dir, _ := filepath.join({root, "build"}, context.temp_allocator)
	os.make_directory(build_dir)
	os.make_directory(tmp_dir)
	generated: [render.Shader_Module]string
	for desc, m in render.MODULES {
		t0 := time.tick_now()
		out, _ := filepath.join({tmp_dir, desc.file}, context.temp_allocator)
		cmd := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&cmd, "\"%s\" \"%s\" 50", exe, out)
		for b in desc.bindings { fmt.sbprintf(&cmd, " %s", b) }
		fmt.sbprintf(&cmd, " --")
		// naga reads what module_source says, which is not always the files as they are
		src, _ := filepath.join({tmp_dir, fmt.tprintf("%s.wgsl", desc.file)}, context.temp_allocator)
		if werr := os.write_entire_file(src, transmute([]u8)render.module_source(m, context.temp_allocator)); werr != nil { fmt.eprintln("shaders: cannot write", src, werr); os.exit(1) }
		fmt.sbprintf(&cmd, " \"%s\"", src)
		// cmd.exe strips the outer quotes of a command that starts with one: wrap the whole line
		if libc.system(strings.clone_to_cstring(fmt.tprintf("\"%s\"", strings.to_string(cmd)), context.temp_allocator)) != 0 {
			fmt.eprintln("shaders: naga failed on", desc.file)
			os.exit(1)
		}
		body, rerr := os.read_entire_file(out, context.temp_allocator)
		if rerr != nil { fmt.eprintln("shaders: no output for", desc.file); os.exit(1) }
		text := fmt.tprintf("%s%s", render.module_header(m, context.temp_allocator), string(body))
		text, _ = strings.replace_all(text, "\r\n", "\n", context.temp_allocator)
		generated[m] = text
		path, _ := filepath.join({shaders_dir, desc.file}, context.temp_allocator)
		if text == desc.hlsl {
			fmt.printfln("%s up to date (naga %.1f s)", desc.file, time.duration_seconds(time.tick_since(t0)))
			continue
		}
		stale += 1
		if check { fmt.printfln("%s is stale", desc.file); continue }
		if err := os.write_entire_file(path, transmute([]u8)text); err != nil {
			fmt.eprintln("shaders: cannot write", path, err)
			os.exit(1)
		}
		fmt.printfln("%s written (%d bytes)", desc.file, len(text))
	}
	for d, id in render.SHADERS {
		t0 := time.tick_now()
		code, ok := render.compile_hlsl(generated[d.module], id)
		if !ok {
			fmt.eprintln("shaders:", d.name, d.entry, "does not compile")
			os.exit(1)
		}
		ms := time.duration_milliseconds(time.tick_since(t0))
		if slice.equal(code, d.blob) {
			fmt.printfln("%s up to date (%d bytes, compiled in %.1f ms)", d.file, len(code), ms)
			continue
		}
		stale += 1
		if check {
			fmt.printfln("%s is stale", d.file)
			continue
		}
		path, _ := filepath.join({shaders_dir, d.file}, context.temp_allocator)
		if err := os.write_entire_file(path, code); err != nil {
			fmt.eprintln("shaders: cannot write", path, err)
			os.exit(1)
		}
		fmt.printfln("%s written (%d bytes, compiled in %.1f ms)", d.file, len(code), ms)
	}
	return
}

// The translator (tools/wgsl2hlsl, built on first use by tools/tk build_naga).
naga_exe :: proc(root: string) -> string {
	exe, _ := filepath.join({root, tk.NAGA_OUT, tk.NAGA_EXE}, context.temp_allocator)
	if !os.exists(exe) {
		fmt.println("building naga (tools/tk build_naga)...")
		if why := tk.build_naga(root); why != "" {
			fmt.eprintfln("shaders: building naga failed: %s", why)
			os.exit(1)
		}
	}
	return exe
}
