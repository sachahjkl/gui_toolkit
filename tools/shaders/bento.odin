package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "../../src/render"
import toolbox "../../src/toolbox"
import tk "../tk"

// The modules an entry file imports (compiled first, linked with it).
IMPORTS := [render.Bento_File][]render.Bento_File{
	.Rect   = {},
	.Slug   = {.Rect},
	.Frame  = {.Rect, .Slug},
	.Filter = {},
	.Mip    = {},
	.Video  = {},
	.Canvas = {},
	.App    = {.Rect},   // and the program's `app` (write_app)
}

// Shokado's tools in a folder of build/tmp: `work`, where every module's bytecode is written as <module>.sbc, what imports
// find along -i.
Compiler :: struct {
	using tools: tk.Shokado,
	work:        string,
}

compiler_make :: proc(root: string, shokado: tk.Shokado, name: string) -> Compiler {
	work, _ := filepath.join({root, "build", "tmp", name}, context.temp_allocator)
	_ = os.remove_all(work)
	if err := os.make_directory_all(work); err != nil { fmt.eprintln("shaders: cannot make", work, err); os.exit(1) }
	return {shokado, work}
}

compiler_run :: proc(c: Compiler, args: ..string) {
	if !toolbox.run(args, {dir = c.work}) {
		fmt.eprintfln("shaders: %s failed", strings.join(args, " ", context.temp_allocator))
		os.exit(1)
	}
}

// Compiles `source` (its text written into the work folder as <name>.bento, so that what is compiled is what is hashed) to
// <out>.sbc.
compile :: proc(c: Compiler, name, text, out: string) {
	src, _ := filepath.join({c.work, fmt.tprintf("%s.bento", name)}, context.temp_allocator)
	if err := os.write_entire_file(src, transmute([]u8)text); err != nil { fmt.eprintln("shaders: cannot write", src, err); os.exit(1) }
	compiler_run(c, c.compiler, "-i", c.work, "-i", filepath.dir(c.std), src, "-o", fmt.tprintf("%s.sbc", out))
}

// Links <entry_file>.sbc with `modules` and the standard library into linked.sbc.
link :: proc(c: Compiler, entry_file: string, modules: []string) {
	args := make([dynamic]string, context.temp_allocator)
	append(&args, c.linker, "-o", "linked.sbc", fmt.tprintf("%s.sbc", entry_file))
	for m in modules { append(&args, fmt.tprintf("%s.sbc", m)) }
	append(&args, c.std)
	compiler_run(c, ..args[:])
}

// An entry point of linked.sbc as SPIR-V (Vulkan 1.3) and DXIL.
generate :: proc(c: Compiler, entry: string) -> (spirv, dxil: []u8) {
	compiler_run(c, c.generator, "linked.sbc", "--opt", "--target=spirv", "--env=vulkan1.3", fmt.tprintf("--entry=%s", entry), "-o", "out.spv")
	compiler_run(c, c.generator, "linked.sbc", "--opt", "--target=dxil", fmt.tprintf("--entry=%s", entry), "-o", "out.dxil")
	read :: proc(c: Compiler, name: string) -> []u8 {
		path, _ := filepath.join({c.work, name}, context.temp_allocator)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil || len(data) == 0 { fmt.eprintln("shaders: no", path); os.exit(1) }
		return data
	}
	return read(c, "out.spv"), read(c, "out.dxil")
}

// Writes `data` to `path` when it differs (`check`: only says so). 1 when it differed.
write_if_stale :: proc(path: string, data: []u8, check: bool) -> int {
	old, _ := os.read_entire_file(path, context.temp_allocator)
	if slice.equal(old, data) { return 0 }
	if check { fmt.printfln("%s is stale", path); return 1 }
	_ = os.make_directory_all(filepath.dir(path))
	if err := os.write_entire_file(path, data); err != nil { fmt.eprintln("shaders: cannot write", path, err); os.exit(1) }
	fmt.printfln("%s written (%d bytes)", path, len(data))
	return 1
}

// The renderer's blobs (render.SHADER_ENTRIES) and bento.sha256. The blobs that differ.
write_renderer :: proc(root: string, shokado: tk.Shokado, check: bool) -> (stale: int) {
	c := compiler_make(root, shokado, "bento")
	shaders_dir, _ := filepath.join({root, "src", "render", "shaders"}, context.temp_allocator)
	for d, f in render.BENTO {
		if f == .App { continue }   // (linked with a program's module: write_app)
		name := d.module != "" ? d.module : strings.trim_suffix(d.path, ".bento")
		compile(c, name, d.text, name)
		if d.module != "" { continue }
		modules := make([dynamic]string, context.temp_allocator)
		for m in IMPORTS[f] { append(&modules, render.BENTO[m].module) }
		link(c, name, modules[:])
		for e in render.SHADER_ENTRIES {
			if e.file != f { continue }
			spirv, dxil := generate(c, string(e.name))
			spv_path, _ := filepath.join({shaders_dir, fmt.tprintf("%s.spv", e.blob)}, context.temp_allocator)
			dxil_path, _ := filepath.join({shaders_dir, fmt.tprintf("%s.dxil", e.blob)}, context.temp_allocator)
			stale += write_if_stale(spv_path, spirv, check) + write_if_stale(dxil_path, dxil, check)
		}
	}
	hash_path, _ := filepath.join({shaders_dir, "bento.sha256"}, context.temp_allocator)
	stale += write_if_stale(hash_path, transmute([]u8)render.bento_hash(context.temp_allocator), check)
	if stale == 0 { fmt.println("the Bento blobs are up to date") }
	return
}

// An application shader: the program's module `app` (file), compiled against rect.bento and linked with app.bento's ps_app,
// into <dir>/<name>.spv, .dxil and .sha256. The files that differ.
write_app :: proc(root: string, shokado: tk.Shokado, name, file, dir: string, check: bool) -> (stale: int) {
	text, err := os.read_entire_file(file, context.temp_allocator)
	if err != nil { fmt.eprintln("shaders: cannot read", file); os.exit(1) }
	c := compiler_make(root, shokado, fmt.tprintf("app_%s", name))
	compile(c, "rect", render.BENTO[.Rect].text, "rect")
	compile(c, "app_module", string(text), "app")
	compile(c, "app_entry", render.BENTO[.App].text, "app_entry")
	link(c, "app_entry", {"app", "rect"})
	spirv, dxil := generate(c, render.APP_PS_ENTRY)
	out :: proc(dir, name, ext: string) -> string { p, _ := filepath.join({dir, fmt.tprintf("%s.%s", name, ext)}, context.temp_allocator); return p }
	stale += write_if_stale(out(dir, name, "spv"), spirv, check)
	stale += write_if_stale(out(dir, name, "dxil"), dxil, check)
	stale += write_if_stale(out(dir, name, "sha256"), transmute([]u8)render.app_module_hash(string(text), context.temp_allocator), check)
	return
}
