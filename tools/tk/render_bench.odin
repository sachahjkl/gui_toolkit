package tk

import "core:fmt"
import "core:os"
import toolbox "../../src/toolbox"

// render_bench [-only:name,name] [-scale:1|2|both] [-frames:N] [-gpu]: builds tools/render_bench
// (optimized, with the native text backend on Linux) and runs it headless at 1x and 2x.
run_render_bench :: proc(args: []string) -> string {
	root := toolkit_root()
	when ODIN_OS != .Windows {
		if why := build_native_default(root); why != "" { return why }
	}
	exe := join({root, "build", fmt.tprintf("render_bench%s", EXE)})
	_ = os.make_directory_all(join({root, "build"}))
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "odin", "build", join({root, "tools", "render_bench"}), fmt.tprintf("-out:%s", exe), "-vet", "-o:speed", gt_collection(root))
	when ODIN_OS != .Windows { append(&cmd, toolbox.LINUX_LINK_FLAG) }
	if !toolbox.run(cmd[:]) { return "building tools/render_bench failed" }
	run := make([dynamic]string, context.temp_allocator)
	append(&run, exe)
	append(&run, ..args)
	if !toolbox.run(run[:], {dir = root}) { return "render_bench failed" }
	return ""
}
