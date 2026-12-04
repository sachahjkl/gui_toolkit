package tk

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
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

// build [example] [-debug] [-fast]: an example (default fidget) -> build/<example>[.exe], optimized (-o:speed), fast
// (-o:minimal), or with debug information (Windows: the Direct3D 12 debug layer with TOOLKIT_D3D12_DEBUG), with the
// devtools endpoint (TOOLKIT_DEVTOOLS: tk cdp and tk screenshots drive the release builds). Windows: no console
// (-subsystem:windows), and examples/<example>/<example>.rc as its resource when there is one. Linux: the native library
// first (build_native).
run_build :: proc(args: []string) -> string {
	example := len(toolbox.plain_args(args)) > 0 ? toolbox.plain_args(args)[0] : "fidget"
	debug := toolbox.has_flag(args, "debug")
	fast := toolbox.has_flag(args, "fast")
	for a in APPS { if a == example { return build_app(toolkit_root(), example, debug, minimal = fast) } }
	known := false
	for e in EXAMPLES { known ||= e == example }
	all := EXAMPLES
	if !known { return fmt.tprintf("no example nor program %s (%s, %s)", example, strings.join(all[:], ", ", context.temp_allocator), "gt-runtime") }
	return build_example(toolkit_root(), example, debug, minimal = fast)
}

// `devtools`: the inspection endpoint the tools and the tests drive; a demo handed to a person goes without it.
build_example :: proc(root, example: string, debug: bool, devtools := true, minimal := false) -> string {
	return build_program(root, "examples", example, debug, devtools, minimal = minimal)
}

// The programs the toolkit ships (apps/<name>), built as an example is: gt-runtime, which runs one plugin as an
// application (src/md/features/plugins.md), and file-picker, the file picker any program calls (gt-file-picker,
// src/md/features/file-picker.md). Without the devtools endpoint unless asked: a person runs them.
APPS :: [?]string{"gt-runtime", "file-picker"}

// The executable of a program of apps/ (its folder's name, else what its users call).
app_exe :: proc(app: string) -> string { return app == "file-picker" ? "gt-file-picker" : app }

build_app :: proc(root, app: string, debug: bool, devtools := false, minimal := false) -> string {
	return build_program(root, "apps", app, debug, devtools, app_exe(app), minimal = minimal)
}

// Prepares prerequisites shared across program builds (Linux: native library and libghostty-vt, which tests/vt links;
// Windows: D3D12 Agility SDK).
@(private = "file")
prepare_program_prereqs :: proc(root: string) -> string {
	_ = os.make_directory_all(join({root, "build"}))
	when ODIN_OS != .Windows {
		if why := build_native_default(root); why != "" { return why }
		return build_vt_lib(root, force = false)
	} else {
		return fetch_d3d12(join({root, "build"}))
	}
}

// Builds the odin command line for one example or app. Caller owns returned strings under `allocator`.
@(private = "file")
build_program_cmd :: proc(root, folder, name: string, debug, devtools, minimal: bool, exe := "", allocator := context.temp_allocator) -> (cmd: []string, out: string) {
	out = fmt.aprintf("%s/build/%s%s", root, exe != "" ? exe : name, EXE, allocator = allocator)
	args := make([dynamic]string, allocator)
	opt := debug ? "-debug" : (minimal ? "-o:minimal" : "-o:speed")
	append(&args,
		"odin", "build",
		fmt.aprintf("%s/%s/%s", root, folder, name, allocator = allocator),
		fmt.aprintf("-out:%s", out, allocator = allocator),
		"-vet", opt,
		fmt.aprintf("-define:TOOLKIT_DEVTOOLS=%v", devtools, allocator = allocator),
		fmt.aprintf("-collection:gt=%s/src", root, allocator = allocator),
	)
	// (a program that a tool drives over the devtools endpoint runs on a CI runner, an administrator or root: its
	// elevation must not turn the endpoint off. Never a program that ships: those have no endpoint, base.restricted)
	if devtools { append(&args, "-define:GT_ELEVATED_UNRESTRICTED=true") }
	when ODIN_OS == .Windows {
		append(&args, "-subsystem:windows")
		// (shipped demos and apps load static imports from System32 only; devtools builds run on CI beside WARP's d3d10warp.dll)
		if !devtools { append(&args, fmt.aprintf("-extra-linker-flags:%s", toolbox.WINDOWS_LOAD_SYSTEM32, allocator = allocator)) }
		rc := fmt.aprintf("%s/%s/%s/%s.rc", root, folder, name, name, allocator = allocator)
		if os.exists(rc) { append(&args, fmt.aprintf("-resource:%s", rc, allocator = allocator)) }
	} else {
		append(&args, toolbox.LINUX_LINK_FLAG)   // (the examples link the native text backend themselves)
		// (the picker shows WebP thumbnails and previews: the native library has the part webp here; on Windows the
		// system's thumbnailer reads WebP, and the release builds no native library there)
		if name == "file-picker" { append(&args, "-define:IMAGE_WEBP=true") }
	}
	return args[:], out
}

// A program of `folder` (examples, apps) -> build/<exe>[.exe] (`exe` "": its name).
build_program :: proc(root, folder, name: string, debug: bool, devtools: bool, exe := "", minimal := false) -> string {
	if why := prepare_program_prereqs(root); why != "" { return why }
	cmd, out := build_program_cmd(root, folder, name, debug, devtools, minimal, exe)
	if !toolbox.run(cmd) { return fmt.tprintf("building %s/%s failed", folder, name) }
	fmt.printfln("built %s", out)
	return ""
}

@(private = "file")
Ci_Task :: struct {
	ok_line:    string,
	fail_line:  string,
	fail_label: string,
	cmd:        []string,
}

@(private = "file")
Ci_Pool :: struct {
	tasks:  []Ci_Task,
	next:   int,
	mu:     sync.Mutex,
	failed: ^[dynamic]string,
}

@(private = "file")
ci_worker :: proc(p: ^Ci_Pool) {
	for {
		i := sync.atomic_add(&p.next, 1)
		if i >= len(p.tasks) { return }
		t := p.tasks[i]
		ok := toolbox.run(t.cmd)
		sync.lock(&p.mu)
		if ok {
			fmt.println(t.ok_line)
		} else {
			fmt.println(t.fail_line)
			append(p.failed, t.fail_label)
		}
		sync.unlock(&p.mu)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
run_ci_tasks :: proc(tasks: []Ci_Task, jobs: int, failed: ^[dynamic]string) {
	if len(tasks) == 0 { return }
	n := clamp(jobs, 1, len(tasks))
	pool := Ci_Pool{tasks = tasks, failed = failed}
	if n == 1 {
		ci_worker(&pool)
		return
	}
	workers := make([]^thread.Thread, n, context.temp_allocator)
	for &w in workers { w = thread.create_and_start_with_poly_data(&pool, ci_worker) }
	for w in workers { thread.join(w) }
}

@(private = "file")
odin_check_cmd :: proc(pkg, target: string, extra: []string, allocator := context.temp_allocator) -> []string {
	cmd := make([dynamic]string, allocator)
	append(&cmd, "odin", "check", strings.clone(pkg, allocator), "-vet")
	if target != "" { append(&cmd, fmt.aprintf("-target:%s", target, allocator = allocator)) }
	for e in extra { append(&cmd, strings.clone(e, allocator)) }
	return cmd[:]
}

// ci [-checks] [-examples] [-jobs:n]: what the CI checks on this system, every step run whatever an earlier one said,
// then the failures. odin check -vet of every package and of every tool under tools/ (Linux: for Linux, with the native
// text backend, and for Windows), Windows' render, platform and host packages on the Vulkan and Direct3D 12 backends,
// gt:js's packages for freestanding_wasm32, doc_check, the CI's examples built (-o:minimal, in parallel), and the tests
// of tools/run_tests (-checks skips local test execution; -examples builds the CI examples only).
run_ci :: proc(args: []string) -> string {
	root := toolkit_root()
	checks_only := toolbox.has_flag(args, "checks")
	no_cross_checks := toolbox.has_flag(args, "no-cross-checks")
	examples_only := toolbox.has_flag(args, "examples")
	jobs_flag, jwhy := toolbox.int_flag(args, "jobs", 0)
	if jwhy != "" { return jwhy }
	jobs := jobs_flag > 0 ? jobs_flag : clamp(os.get_processor_core_count(), 1, 8)

	failed := make([dynamic]string)
	if why := prepare_program_prereqs(root); why != "" { return why }

	if examples_only {
		build_tasks := make([dynamic]Ci_Task)
		examples := CI_EXAMPLES_WINDOWS when ODIN_OS == .Windows else CI_EXAMPLES_LINUX
		for e in examples {
			cmd, out := build_program_cmd(root, "examples", e, false, true, true, allocator = context.allocator)
			append(&build_tasks, Ci_Task{
				ok_line = fmt.aprintf("built %s", out),
				fail_line = fmt.aprintf("build FAIL examples/%s", e),
				fail_label = fmt.aprintf("building examples/%s failed", e),
				cmd = cmd,
			})
		}
		run_ci_tasks(build_tasks[:], jobs, &failed)
		if len(failed) > 0 { return fmt.tprintf("failed: %s", strings.join(failed[:], ", ", context.temp_allocator)) }
		return ""
	}

	check_tasks := make([dynamic]Ci_Task)
	packages := library_packages(root)
	for p in packages {
		target := "linux_amd64" when ODIN_OS != .Windows else ""
		append(&check_tasks, Ci_Task{
			ok_line = fmt.aprintf("check ok   %s", p),
			fail_line = fmt.aprintf("check FAIL %s", p),
			fail_label = fmt.aprintf("check %s", p),
			cmd = odin_check_cmd(join({root, "src", p}), target, {"-no-entry-point"}, context.allocator),
		})
	}
	// (Windows single-backend overrides, beside the default dual-backend "auto" build checked below)
	for mode in ([?]string{"vulkan", "d3d12"}) {
		define := fmt.tprintf("-define:TOOLKIT_RENDER=%s", mode)
		for p in ([?]string{"render", "platform", "host"}) {
			append(&check_tasks, Ci_Task{
				ok_line = fmt.aprintf("check ok   %s (windows, %s)", p, mode),
				fail_line = fmt.aprintf("check FAIL %s (windows, %s)", p, mode),
				fail_label = fmt.aprintf("check %s (windows, %s)", p, mode),
				cmd = odin_check_cmd(join({root, "src", p}), "windows_amd64", {"-no-entry-point", define}, context.allocator),
			})
		}
	}
	append(&check_tasks, Ci_Task{
		ok_line = "check ok   tools/shaders (windows, vulkan)",
		fail_line = "check FAIL tools/shaders (windows, vulkan)",
		fail_label = "check tools/shaders (windows, vulkan)",
		cmd = odin_check_cmd(join({root, "tools", "shaders"}), "windows_amd64", {"-define:TOOLKIT_RENDER=vulkan", gt_collection(root)}, context.allocator),
	})
	when ODIN_OS != .Windows {
		// (the Windows code, which only a Windows job compiled before: every package checked for it from here)
		for p in packages {
			append(&check_tasks, Ci_Task{
				ok_line = fmt.aprintf("check ok   %s (windows)", p),
				fail_line = fmt.aprintf("check FAIL %s (windows)", p),
				fail_label = fmt.aprintf("check %s (windows)", p),
				cmd = odin_check_cmd(join({root, "src", p}), "windows_amd64", {"-no-entry-point"}, context.allocator),
			})
		}
	}
	// (Wren builds gt:js into its engine's image for wasm32: without this a change to config, fsx, i18n or base, which
	// gt:js imports, breaks Wren's image and no check of the toolkit sees it)
	for p in JS_WASM_PACKAGES {
		append(&check_tasks, Ci_Task{
			ok_line = fmt.aprintf("check ok   %s (wasm32)", p),
			fail_line = fmt.aprintf("check FAIL %s (wasm32)", p),
			fail_label = fmt.aprintf("check %s (wasm32)", p),
			cmd = odin_check_cmd(join({root, "src", p}), "freestanding_wasm32", {"-no-entry-point"}, context.allocator),
		})
	}
	for t in tool_packages(root) {
		path := join({root, "tools", t.name})
		flags := tool_check_flags(t.name, root)
		if !t.windows_only || ODIN_OS == .Windows {
			append(&check_tasks, Ci_Task{
				ok_line = fmt.aprintf("check ok   tools/%s", t.name),
				fail_line = fmt.aprintf("check FAIL tools/%s", t.name),
				fail_label = fmt.aprintf("check tools/%s", t.name),
				cmd = odin_check_cmd(path, "", flags, context.allocator),
			})
		}
		when ODIN_OS != .Windows {
			append(&check_tasks, Ci_Task{
				ok_line = fmt.aprintf("check ok   tools/%s (windows)", t.name),
				fail_line = fmt.aprintf("check FAIL tools/%s (windows)", t.name),
				fail_label = fmt.aprintf("check tools/%s (windows)", t.name),
				cmd = odin_check_cmd(path, "windows_amd64", flags, context.allocator),
			})
		}
	}
	for a in APPS {
		// (the other systems' build of a shipped program, checked from here: run_tests -check reads no apps/)
		other := "linux_amd64" when ODIN_OS == .Windows else "windows_amd64"
		append(&check_tasks, Ci_Task{
			ok_line = fmt.aprintf("check ok   apps/%s (%s)", a, other),
			fail_line = fmt.aprintf("check FAIL apps/%s (%s)", a, other),
			fail_label = fmt.aprintf("check apps/%s (%s)", a, other),
			cmd = odin_check_cmd(join({root, "apps", a}), other, {gt_collection(root)}, context.allocator),
		})
	}
	run_ci_tasks(check_tasks[:], jobs, &failed)

	// (a generated file as its source makes it)
	if ttf, err := os.read_entire_file(join({root, "src", "lucide", "lucide.ttf"}), context.temp_allocator); err == nil {
		icons, why := lucide_icons(ttf)
		have, _ := os.read_entire_file(join({root, "src", "lucide", "lucide.odin"}), context.temp_allocator)
		if why != "" || string(have) != lucide_source(icons) { append(&failed, "src/lucide/lucide.odin is not what gen_lucide makes of lucide.ttf") }
	}
	// (the plugin API's files as its declarations make them: a call changed without its .d.ts, or an old level broken)
	if why := run_plugin_api({"-check"}); why != "" { append(&failed, fmt.aprintf("plugin_api: %s", why)) }
	// (the skills as the release and the site will publish them: a reference renamed in docs/, or a level the skill no
	// longer names, fails here and not in the Release workflow)
	if why := run_skills({"-check"}); why != "" { append(&failed, fmt.aprintf("skills: %s", why)) }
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
		append(&failed, fmt.aprintf("doc_check: %s", why))
	} else if len(problems) > 0 {
		for p in problems { fmt.println(p) }
		append(&failed, fmt.aprintf("doc_check: %d names not found", len(problems)))
	} else {
		fmt.println("doc_check ok")
	}

	build_tasks := make([dynamic]Ci_Task)
	examples := CI_EXAMPLES_WINDOWS when ODIN_OS == .Windows else CI_EXAMPLES_LINUX
	for e in examples {
		cmd, out := build_program_cmd(root, "examples", e, false, true, true, allocator = context.allocator)
		append(&build_tasks, Ci_Task{
			ok_line = fmt.aprintf("built %s", out),
			fail_line = fmt.aprintf("build FAIL examples/%s", e),
			fail_label = fmt.aprintf("building examples/%s failed", e),
			cmd = cmd,
		})
	}
	for a in APPS {
		cmd, out := build_program_cmd(root, "apps", a, false, false, true, app_exe(a), allocator = context.allocator)
		append(&build_tasks, Ci_Task{
			ok_line = fmt.aprintf("built %s", out),
			fail_line = fmt.aprintf("build FAIL apps/%s", a),
			fail_label = fmt.aprintf("building apps/%s failed", a),
			cmd = cmd,
		})
	}
	run_ci_tasks(build_tasks[:], jobs, &failed)

	if !checks_only || !no_cross_checks {
		run_tests_exe := join({root, "build", fmt.tprintf("run_tests%s", EXE)})
		if !toolbox.run({"odin", "build", join({root, "tools", "run_tests"}), "-vet", fmt.tprintf("-out:%s", run_tests_exe)}, {dir = root}) {
			append(&failed, "build tools/run_tests")
		} else {
			jobs_arg := fmt.tprintf("-jobs:%d", jobs)
			if !checks_only {
				if !toolbox.run({run_tests_exe, jobs_arg}, {dir = root}) {
					append(&failed, "tools/run_tests")
				}
			}
			if !no_cross_checks {
				when ODIN_OS != .Windows {
					// (the Windows tests and programs, compiled for Windows from here: their own defines, nothing run)
					if !toolbox.run({run_tests_exe, "-check:windows_amd64", jobs_arg}, {dir = root}) {
						append(&failed, "tools/run_tests -check:windows_amd64")
					}
				}
				// (macOS: every package that names it compiled for it, nothing run: the platforms stay pluggable, no portable file
				// grows a system's code unseen)
				if !toolbox.run({run_tests_exe, "-check:darwin_arm64", jobs_arg}, {dir = root}) {
					append(&failed, "tools/run_tests -check:darwin_arm64")
				}
			}
		}
	}
	if len(failed) > 0 { return fmt.tprintf("failed: %s", strings.join(failed[:], ", ", context.temp_allocator)) }
	fmt.println("ci: all passed")
	return ""
}
