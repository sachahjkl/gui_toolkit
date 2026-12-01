package main

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import tk "../tk"

// The toolkit's root and the translator (built on first use).
toolchain :: proc() -> (root, exe: string) {
	joined, _ := filepath.join({filepath.dir(#file), "..", ".."}, context.temp_allocator)
	root, _ = filepath.abs(joined, context.temp_allocator)
	exe, _ = filepath.join({root, tk.NAGA_OUT, tk.NAGA_EXE}, context.temp_allocator)
	if !os.exists(exe) {
		fmt.println("building naga (tools/tk build_naga)...")
		if why := tk.build_naga(root); why != "" {
			fmt.eprintfln("shaders: building naga failed: %s", why)
			os.exit(1)
		}
	}
	return
}

// Runs the translator with `args` (each quoted). False: it failed.
run_naga :: proc(exe: string, args: ..string) -> bool {
	cmd := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&cmd, "\"%s\"", exe)
	for a in args { fmt.sbprintf(&cmd, a == "--" ? " %s" : " \"%s\"", a) }
	line := strings.to_string(cmd)
	// (cmd.exe strips the outer quotes of a command that starts with one: the whole line is wrapped)
	when ODIN_OS == .Windows { line = fmt.tprintf("\"%s\"", line) }
	return libc.system(strings.clone_to_cstring(line, context.temp_allocator)) == 0
}
