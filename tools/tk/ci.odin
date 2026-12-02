package tk

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import toolbox "../../src/toolbox"

// What a program's file ends with.
EXE :: ".exe" when ODIN_OS == .Windows else ""

// The toolkit's packages as the collection gt, for what is built beside them (the examples, the tests): they import
// "gt:ui" as a program does, not a path out of their folder.
gt_collection :: proc(root: string) -> string { return fmt.tprintf("-collection:gt=%s", join({root, "src"})) }

// The examples, and the ones the CI builds on each system.
EXAMPLES       :: [?]string{"hello", "fidget", "todo", "smoke", "transforms", "effects", "stream", "panes", "docking", "cursors", "markdown", "whatsnew", "showcase", "plugins", "debug_panel"}
CI_EXAMPLES_WINDOWS :: [?]string{"hello", "fidget", "todo", "smoke", "transforms", "effects", "docking", "showcase", "plugins", "debug_panel"}
CI_EXAMPLES_LINUX   :: [?]string{"hello", "smoke", "todo", "markdown", "panes", "docking", "whatsnew", "showcase", "plugins", "debug_panel"}
// gt:js and its sub-packages, checked for freestanding_wasm32 too (Wren's target for them).
JS_WASM_PACKAGES :: [?]string{"js", "js/bigint", "js/datetime", "js/frontend", "js/numconv", "js/regexp", "js/unicode"}


// The packages of the library: every folder under src/ that holds Odin files (a list written by hand forgot ten).
library_packages :: proc(root: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	walk :: proc(dir, rel: string, out: ^[dynamic]string) {
		entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil { return }
		has_odin := false
		for e in entries {
			if e.type == .Directory {
				walk(e.fullpath, rel == "" ? e.name : fmt.tprintf("%s/%s", rel, e.name), out)
			} else if strings.has_suffix(e.name, ".odin") {
				has_odin = true
			}
		}
		if has_odin && rel != "" { append(out, rel) }
	}
	walk(join({root, "src"}), "", &out)
	slice.sort(out[:])
	return out[:]
}

// A folder of tools/ that holds Odin files: a program, or a package the programs and tests import.
Tool :: struct {
	name:         string,
	windows_only: bool,   // every file is *_windows.odin: nothing to check for another system
}

// The defines a tool needs to compile at all (a check links nothing, so any value will do).
TOOL_DEFINES :: [?][2]string{
	{"console_launcher", "-define:LAUNCHER_MARK=(tk ci)"},
}

// Every tool, so that a tool nobody runs still compiles against the library of today (a list written by hand let seven rot).
tool_packages :: proc(root: string) -> []Tool {
	out := make([dynamic]Tool, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(join({root, "tools"}), context.temp_allocator)
	if err != nil { return nil }
	for e in entries {
		if e.type != .Directory { continue }
		files, _ := os.read_all_directory_by_path(e.fullpath, context.temp_allocator)
		odin, windows := 0, 0
		for f in files {
			if !strings.has_suffix(f.name, ".odin") { continue }
			odin += 1
			if strings.has_suffix(f.name, "_windows.odin") { windows += 1 }
		}
		if odin > 0 { append(&out, Tool{name = e.name, windows_only = windows == odin}) }
	}
	slice.sort_by(out[:], proc(a, b: Tool) -> bool { return a.name < b.name })
	return out[:]
}

// The flags of a tool's check: no entry point (some tools are packages), the collection gt (a tool that films an example
// imports it as a program does), and its defines.
tool_check_flags :: proc(name, root: string) -> []string {
	flags := make([dynamic]string, context.temp_allocator)
	append(&flags, "-no-entry-point", gt_collection(root))
	for d in TOOL_DEFINES { if d[0] == name { append(&flags, d[1]) } }
	return flags[:]
}

// build [example] [-debug]: an example (default fidget) -> build/<example>[.exe], optimized (-o:speed) or with debug information
// (Windows: the Direct3D 12 debug layer with TOOLKIT_D3D12_DEBUG), with the devtools endpoint (TOOLKIT_DEVTOOLS: tk cdp and tk screenshots drive the release
// builds). Windows: no console (-subsystem:windows), and examples/<example>/<example>.rc as its resource when there is one.
// Linux: the native library first (build_native).
run_build :: proc(args: []string) -> string {
	example := len(toolbox.plain_args(args)) > 0 ? toolbox.plain_args(args)[0] : "fidget"
	for a in APPS { if a == example { return build_app(toolkit_root(), example, toolbox.has_flag(args, "debug")) } }
	known := false
	for e in EXAMPLES { known ||= e == example }
	all := EXAMPLES
	if !known { return fmt.tprintf("no example nor program %s (%s, %s)", example, strings.join(all[:], ", ", context.temp_allocator), "gt-runtime") }
	return build_example(toolkit_root(), example, toolbox.has_flag(args, "debug"))
}

// `devtools`: the inspection endpoint the tools and the tests drive; a demo handed to a person goes without it.
build_example :: proc(root, example: string, debug: bool, devtools := true) -> string {
	return build_program(root, "examples", example, debug, devtools)
}

// The programs the toolkit ships (apps/<name>), built as an example is: gt-runtime, which runs one plugin as an
// application (src/md/features/plugins.md), and file-picker, the file picker any program calls (gt-file-picker,
// src/md/features/file-picker.md). Without the devtools endpoint unless asked: a person runs them.
APPS :: [?]string{"gt-runtime", "file-picker"}

// The executable of a program of apps/ (its folder's name, else what its users call).
app_exe :: proc(app: string) -> string { return app == "file-picker" ? "gt-file-picker" : app }

build_app :: proc(root, app: string, debug: bool, devtools := false) -> string {
	return build_program(root, "apps", app, debug, devtools, app_exe(app))
}

// A program of `folder` (examples, apps) -> build/<exe>[.exe] (`exe` "": its name).
build_program :: proc(root, folder, name: string, debug: bool, devtools: bool, exe := "") -> string {
	when ODIN_OS != .Windows {
		if why := build_native_default(root); why != "" { return why }
	}
	out := join({root, "build", fmt.tprintf("%s%s", exe != "" ? exe : name, EXE)})
	_ = os.make_directory_all(join({root, "build"}))
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "odin", "build", join({root, folder, name}), fmt.tprintf("-out:%s", out), "-vet", debug ? "-debug" : "-o:speed", fmt.tprintf("-define:TOOLKIT_DEVTOOLS=%v", devtools), gt_collection(root))
	// (a program that a tool drives over the devtools endpoint runs on a CI runner, an administrator or root: its
	// elevation must not turn the endpoint off. Never a program that ships: those have no endpoint, base.restricted)
	if devtools { append(&cmd, "-define:GT_ELEVATED_UNRESTRICTED=true") }
	when ODIN_OS == .Windows {
		// (the Agility SDK, embedded by the render package from build/D3D12: render/d12_agility.odin)
		if why := fetch_d3d12(join({root, "build"})); why != "" { return why }
		append(&cmd, "-subsystem:windows")
		rc := join({root, folder, name, fmt.tprintf("%s.rc", name)})
		if os.exists(rc) { append(&cmd, fmt.tprintf("-resource:%s", rc)) }
	} else {
		append(&cmd, toolbox.LINUX_LINK_FLAG)   // (the examples link the native text backend themselves)
		// (the picker shows WebP thumbnails and previews: the native library has the part webp here; on Windows the
		// system's thumbnailer reads WebP, and the release builds no native library there)
		if name == "file-picker" { append(&cmd, "-define:IMAGE_WEBP=true") }
	}
	if !toolbox.run(cmd[:]) { return fmt.tprintf("building %s/%s failed", folder, name) }
	fmt.printfln("built %s", out)
	return ""
}

// ci: what the CI checks on this system, every step run whatever an earlier one said, then the failures. odin check -vet of every
// package and of every tool under tools/ (Linux: for Linux, with the native text backend, and for Windows), Windows' render,
// platform and host packages on the Vulkan backend, gt:js's packages for freestanding_wasm32, doc_check, the CI's examples built, and the tests of
// tools/run_tests (its list says which run here; Linux's pixels: lavapipe, Mesa's software Vulkan, under the validation layer).
run_ci :: proc(args: []string) -> string {
	root := toolkit_root()
	failed := make([dynamic]string, context.temp_allocator)
	when ODIN_OS != .Windows {
		if why := build_native_default(root); why != "" { return why }
	}
	packages := library_packages(root)
	for p in packages {
		cmd := make([dynamic]string, context.temp_allocator)
		append(&cmd, "odin", "check", join({root, "src", p}), "-no-entry-point", "-vet")
		when ODIN_OS != .Windows { append(&cmd, "-target:linux_amd64") }
		if toolbox.run(cmd[:]) {   // (the compiler says what is wrong, and nothing when all is well)
			fmt.printfln("check ok   %s", p)
		} else {
			fmt.printfln("check FAIL %s", p)
			append(&failed, fmt.tprintf("check %s", p))
		}
	}
	// (Windows single-backend overrides, beside the default dual-backend "auto" build checked below)
	for mode in ([?]string{"vulkan", "d3d12"}) {
		define := fmt.tprintf("-define:TOOLKIT_RENDER=%s", mode)
		for p in ([?]string{"render", "platform", "host"}) {
			if toolbox.odin_check(join({root, "src", p}), "windows_amd64", {"-no-entry-point", define}) {
				fmt.printfln("check ok   %s (windows, %s)", p, mode)
			} else {
				fmt.printfln("check FAIL %s (windows, %s)", p, mode)
				append(&failed, fmt.tprintf("check %s (windows, %s)", p, mode))
			}
		}
	}
	if toolbox.odin_check(join({root, "tools", "shaders"}), "windows_amd64", {"-define:TOOLKIT_RENDER=vulkan", gt_collection(root)}) {
		fmt.printfln("check ok   tools/shaders (windows, vulkan)")
	} else {
		fmt.printfln("check FAIL tools/shaders (windows, vulkan)")
		append(&failed, "check tools/shaders (windows, vulkan)")
	}
	when ODIN_OS != .Windows {
		// (the Windows code, which only a Windows job compiled before: every package checked for it from here)
		for p in packages {
			if toolbox.odin_check(join({root, "src", p}), "windows_amd64", {"-no-entry-point"}) {
				fmt.printfln("check ok   %s (windows)", p)
			} else {
				fmt.printfln("check FAIL %s (windows)", p)
				append(&failed, fmt.tprintf("check %s (windows)", p))
			}
		}
	}
	// (Wren builds gt:js into its engine's image for wasm32: without this a change to config, fsx, i18n or base, which
	// gt:js imports, breaks Wren's image and no check of the toolkit sees it)
	for p in JS_WASM_PACKAGES {
		if toolbox.odin_check(join({root, "src", p}), "freestanding_wasm32", {"-no-entry-point"}) {
			fmt.printfln("check ok   %s (wasm32)", p)
		} else {
			fmt.printfln("check FAIL %s (wasm32)", p)
			append(&failed, fmt.tprintf("check %s (wasm32)", p))
		}
	}
	for t in tool_packages(root) {
		path := join({root, "tools", t.name})
		if !t.windows_only || ODIN_OS == .Windows {
			cmd := make([dynamic]string, context.temp_allocator)
			append(&cmd, "odin", "check", path, "-vet")
			append(&cmd, ..tool_check_flags(t.name, root))
			if toolbox.run(cmd[:]) {
				fmt.printfln("check ok   tools/%s", t.name)
			} else {
				fmt.printfln("check FAIL tools/%s", t.name)
				append(&failed, fmt.tprintf("check tools/%s", t.name))
			}
		}
		when ODIN_OS != .Windows {
			if toolbox.odin_check(path, "windows_amd64", tool_check_flags(t.name, root)) {
				fmt.printfln("check ok   tools/%s (windows)", t.name)
			} else {
				fmt.printfln("check FAIL tools/%s (windows)", t.name)
				append(&failed, fmt.tprintf("check tools/%s (windows)", t.name))
			}
		}
	}
	// (a generated file as its source makes it)
	if ttf, err := os.read_entire_file(join({root, "src", "lucide", "lucide.ttf"}), context.temp_allocator); err == nil {
		icons, why := lucide_icons(ttf)
		have, _ := os.read_entire_file(join({root, "src", "lucide", "lucide.odin"}), context.temp_allocator)
		if why != "" || string(have) != lucide_source(icons) { append(&failed, "src/lucide/lucide.odin is not what gen_lucide makes of lucide.ttf") }
	}
	// (the plugin API's files as its declarations make them: a call changed without its .d.ts, or an old level broken)
	if why := run_plugin_api({"-check"}); why != "" { append(&failed, fmt.tprintf("plugin_api: %s", why)) }
	// (the skills as the release and the site will publish them: a reference renamed in docs/, or a level the skill no
	// longer names, fails here and not in the Release workflow)
	if why := run_skills({"-check"}); why != "" { append(&failed, fmt.tprintf("skills: %s", why)) }
	// (the renderer and app shaders as Shokado compiles them from the Bento sources on disk)
	_ = os.make_directory_all(join({root, "build"}))
	shaders_exe := join({root, "build", fmt.tprintf("shaders_tool%s", EXE)})
	if !toolbox.run({"odin", "build", join({root, "tools", "shaders"}), "-vet", fmt.tprintf("-out:%s", shaders_exe)}, {dir = root}) {
		append(&failed, "build tools/shaders")
	} else {
		if !toolbox.run({shaders_exe, "-check"}, {dir = root}) { append(&failed, "shaders -check") }
		if !toolbox.run({shaders_exe, "app", "licence_card", "src/ui/licence_card.bento", "src/ui/shaders", "-check"}, {dir = root}) { append(&failed, "shaders app licence_card -check") }
		if !toolbox.run({shaders_exe, "app", "test", "tests/appshaders/test.bento", "tests/appshaders/shaders", "-check"}, {dir = root}) { append(&failed, "shaders app test -check") }
	}
	// (the GitHub job's Documentation step: without it here, a name the docs lost passed locally and failed there)
	if problems, why := doc_check(root, nil); why != "" {
		append(&failed, fmt.tprintf("doc_check: %s", why))
	} else if len(problems) > 0 {
		for p in problems { fmt.println(p) }
		append(&failed, fmt.tprintf("doc_check: %d names not found", len(problems)))
	} else {
		fmt.println("doc_check ok")
	}
	examples := CI_EXAMPLES_WINDOWS when ODIN_OS == .Windows else CI_EXAMPLES_LINUX
	for e in examples {
		if why := build_example(root, e, false); why != "" { append(&failed, why) }
	}
	for a in APPS {
		if why := build_app(root, a, false); why != "" { append(&failed, why) }
		// (the other systems' build of a shipped program, checked from here: run_tests -check reads no apps/)
		other := "linux_amd64" when ODIN_OS == .Windows else "windows_amd64"
		if toolbox.odin_check(join({root, "apps", a}), other, {gt_collection(root)}) {
			fmt.printfln("check ok   apps/%s (%s)", a, other)
		} else {
			fmt.printfln("check FAIL apps/%s (%s)", a, other)
			append(&failed, fmt.tprintf("check apps/%s (%s)", a, other))
		}
	}
	if !toolbox.run({"odin", "run", join({root, "tools", "run_tests"}), "-vet", "-keep-executable", fmt.tprintf("-out:%s", join({root, "build", fmt.tprintf("run_tests%s", EXE)}))}, {dir = root}) {
		append(&failed, "tools/run_tests")
	}
	when ODIN_OS != .Windows {
		// (the Windows tests and programs, compiled for Windows from here: their own defines, nothing run)
		if !toolbox.run({join({root, "build", fmt.tprintf("run_tests%s", EXE)}), "-check:windows_amd64"}, {dir = root}) {
			append(&failed, "tools/run_tests -check:windows_amd64")
		}
	}
	// (macOS: every package that names it compiled for it, nothing run: the platforms stay pluggable, no portable file
	// grows a system's code unseen)
	if !toolbox.run({join({root, "build", fmt.tprintf("run_tests%s", EXE)}), "-check:darwin_arm64"}, {dir = root}) {
		append(&failed, "tools/run_tests -check:darwin_arm64")
	}
	if len(failed) > 0 { return fmt.tprintf("failed: %s", strings.join(failed[:], ", ", context.temp_allocator)) }
	fmt.println("ci: all passed")
	return ""
}
