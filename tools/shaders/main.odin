// The renderer's shaders, compiled ahead of time (src/md/infrastructure/shaders.md):
//   * the Bento (render/*.bento) by Shokado, on every system, into one SPIR-V and one DXIL blob per entry point
//     (render/shaders/<entry>.spv, .dxil) and render/shaders/bento.sha256 (render.bento_hash): bento.odin;
//   * on Windows, the Direct3D 11 backend's WGSL by naga into HLSL, then DXBC by D3DCompile (render/shaders/*.hlsl, *.dxbc), until
//     Direct3D 12 replaces it: d3d11_windows.odin.
//   odin run tools/shaders            write what differs from the sources
//   odin run tools/shaders -- -check  only compare (exit code 1 when something is stale)
//   odin run tools/shaders -- app <name> <file.bento> <dir> [-check]
//                                     an application shader (the program's module `app`, docs/shaders.md): <dir>/<name>.spv and
//                                     <name>.dxil (ps_app) and <name>.sha256 (render.app_module_hash of its source)
// tests/shaders fails until the blobs are written again after a source changed.
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import tk "../tk"

main :: proc() {
	// Parse and validate arguments before resolving Shokado so bad flags fail fast without downloading or overwriting blobs.
	is_app := len(os.args) > 1 && os.args[1] == "app"
	name, file, dir: string
	check: bool
	if is_app {
		name, file, dir, check = app_args()
	} else {
		check = renderer_args()
	}
	root := toolkit_root()
	shokado, why := tk.shokado_find(root)
	if why != "" {
		fmt.eprintln("shaders:", why)
		os.exit(1)
	}
	if is_app {
		stale := write_app(root, shokado, name, file, dir, check)
		if stale == 0 { fmt.printfln("%s up to date", name) }
		if check && stale > 0 { os.exit(1) }
		return
	}
	stale := write_renderer(root, shokado, check) + write_d3d11(root, check)
	if check && stale > 0 { os.exit(1) }
	if !check && stale > 0 { fmt.println("(the written files are embedded when the toolkit is built again: run this once more to see them up to date)") }
}

usage :: proc() -> ! {
	fmt.eprintln("usage: odin run tools/shaders [-- -check]")
	fmt.eprintln("       odin run tools/shaders -- app <name> <file.bento> <dir> [-check]")
	os.exit(2)
}

renderer_args :: proc() -> (check: bool) {
	if len(os.args) == 1 { return false }
	if len(os.args) == 2 && os.args[1] == "-check" { return true }
	fmt.eprintfln("shaders: unrecognized argument(s): %s", strings.join(os.args[1:], " ", context.temp_allocator))
	usage()
}

toolkit_root :: proc() -> string {
	joined, _ := filepath.join({filepath.dir(#file), "..", ".."}, context.temp_allocator)
	root, _ := filepath.abs(joined, context.temp_allocator)
	return root
}

// The arguments of `app`: <name> <file.bento> <dir> [-check], the paths made absolute.
app_args :: proc() -> (name, file, dir: string, check: bool) {
	pos: [dynamic]string
	for a in os.args[2:] {
		if a == "-check" {
			check = true
		} else if strings.has_prefix(a, "-") {
			fmt.eprintfln("shaders: unrecognized flag: %s", a)
			usage()
		} else {
			append(&pos, a)
		}
	}
	if len(pos) != 3 {
		usage()
	}
	name = strings.clone(pos[0], context.temp_allocator)
	file, _ = filepath.abs(pos[1], context.temp_allocator)
	dir, _ = filepath.abs(pos[2], context.temp_allocator)
	return
}
