package tk_toolbox

// What a program's project is to its tool: its name, where it keeps its version, the toolkit's checkout it builds with. The
// tool's commands build their odin commands from it, and the standard commands (changelog.command, release.commands,
// site.command, notices_command) read it.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "../platform"

// What a program of the toolkit links on Linux: the native text backend and a program's own Rust library (Project.crates) both
// carry Rust's standard library, whose few unmangled symbols are the same code; --gc-sections drops unreferenced sections from
// the all-features prebuilt libgt_native.a (matching MSVC /OPT:REF on Windows).
LINUX_LINK      :: "-Wl,--allow-multiple-definition -Wl,--gc-sections"
LINUX_LINK_FLAG :: "-extra-linker-flags:" + LINUX_LINK
// Windows: statically linked DLL imports are resolved from System32 only, never the executable's folder (Windows 10
// 1607+): closes DLL planting beside a downloaded executable before dll_search_restrict runs. Applied to "build" only,
// not "test": test executables run in build/ beside WARP's d3d10warp.dll and do not ship or elevate from a download.
WINDOWS_LOAD_SYSTEM32 :: "/DEPENDENTLOADFLAG:0x800"
// Windows: the C runtime linked in, as Odin links its own (Link.static_vcruntime).
WINDOWS_STATIC_VCRUNTIME :: "/NODEFAULTLIB:vcruntime.lib /DEFAULTLIB:libvcruntime.lib"
// Windows: a symbol two static libraries both define is taken once (Link.force_multiple), as LINUX_LINK does on Linux.
WINDOWS_FORCE_MULTIPLE :: "/FORCE:MULTIPLE"
// The toolkit's checkout in a program's, and the variable that names another one (its root, not its src).
TOOLKIT_DEFAULT :: "ext/gui_toolkit"
TOOLKIT_ENV     :: "GT"
// What a project's tool looks for to find the project's root (tool_main's root_mark).
ROOT_MARK_DEFAULT :: "odin.version"

Project :: struct {
	name:          string,        // the program ("classeur"): its archive's, its commit's, the launcher's answer
	repository:    string,        // https://github.com/<owner>/<repo>
	changelog:     string,        // "CHANGELOG.md" ("": that), its fragments in changelog.d/ beside it
	version_file:  string,        // the source that holds the version ("src/main.odin")
	version_line:  string,        // the start of its line ("APP_VERSION :: "), the version in quotes after it
	program:       string,        // the release build ("build/classeur", "build/classeur.exe")
	src:           string,        // the program's package ("": "src")
	toolkit:       string,        // the toolkit's checkout ("": $GT, else TOOLKIT_DEFAULT)
	collections:   [][2]string,   // more collections than gt: a name and its folder
	defines:       []string,      // what every odin command of the program gets, on every system ("-define:IMAGE_WEBP=true")
	linux_defines: []string,      // what every odin command of the program gets on Linux ("-define:FONT_BACKEND=native")
	link:          Link,          // what the linker gets beyond the toolkit's own (linker_flag)
	launcher:      Launcher,      // Windows: the rules of its console launcher, <name>.com beside the program
	thumbnailer:   string,        // its thumbnail provider's package ("src/thumbnailer"; "": none): Windows builds it as
	                              // thumbnailer_path(p), a DLL the program embeds (GT_THUMBNAIL_DLL, gt:shell_thumbnail)
	licence:       string,        // the program's licence, for its notices ("": "MIT")
	features:      Features,      // what it takes of the toolkit beyond the core: its defines, native builds and crates
	crates:        []string,      // its own Rust libraries, for its notices: their Cargo.toml, relative to its root
	                              // ("native/ocn_native/Cargo.toml")
	works:         []Project_Work,// what else it links or embeds, for its notices (libghostty-vt)
	// one of its own Rust libraries carries the toolkit's native crates: build_native builds none of the toolkit's
	// (native_parts); the program's defines say which crates it carries (FONT_NATIVE_LINK=false...)
	native_carried: bool,
	systems:       Systems,       // the systems it is built for ({}: SYSTEMS_DEFAULT): the check of each other one

	// What Windows shows of the program: its resource (windows_resource.odin) and the group of its windows.
	title:         string,        // the program as people read it ("Papier"; "": name): the file's description, which
	                              // Task Manager shows, and the product's name
	description:   string,        // one line, what it does (the file's comments; "": none)
	publisher:     string,        // "Froment Software": the company's name ("": none)
	copyright:     string,        // "Copyright (c) 2026 Froment Software" ("": none)
	icon:          string,        // the .ico ("": "assets/<name>.ico"): the file's, the shortcuts' and every window's
	// (the AppUserModelID is not written: project_aumid derives it from the publisher and the title, as gt:desktop's
	// Identity does from its vendor and its name)
}

// What a program takes of the toolkit beyond its core, declared once in its Project: each gives the program's odin
// commands their defines (feature_defines), build_native its steps and the notices their crates (native_crates).
Feature :: enum u8 {
	Native_Text,        // the native text backend on Windows too (FONT_BACKEND=native); elsewhere it is the only one
	Accessibility,      // Windows: screen readers through AccessKit (A11Y_ACCESSKIT=true, native/a11y)
	Mermaid,            // Mermaid diagrams (gt:mermaid, native/mermaid)
	Devtools,           // the CDP endpoint in a release build too (TOOLKIT_DEVTOOLS=true); a -debug build has it anyway
	Lucide_Subset,      // only the Lucide icons the sources name are compiled in (lucide_subset, LUCIDE_SUBSET)
	No_Fallback_Fonts,  // no Roboto or Paper Mono compiled in (FONT_EMBED_FALLBACK=false): the system's fonts only
	Webp,               // WebP read and written (IMAGE_WEBP=true, native/webp): libwebp built into the program, every system
	Pdf,                // PDF files opened, rendered and written (GT_PDF=true, native/pdf): gt:pdf, hayro built into the program
	Filesearch,         // fast file search over directory trees (GT_FILESEARCH=true, native/filesearch): gt:filesearch, fff-search built in
	Jpeg,               // JPEG decoded fast, whole or at 1/2, 1/4, 1/8 (IMAGE_JPEG=true, native/jpeg): zune-jpeg and jpeg-decoder built in
	Vt,                 // a terminal's emulation (GT_VT=true, gt:vt): libghostty-vt, the native part vt, a Zig library of its own
}
Features :: bit_set[Feature; u16]

// The systems a program is built for (Project.systems).
Systems :: bit_set[runtime.Odin_OS_Type]
// What a program that names none is built for: what every program checked before Project.systems.
SYSTEMS_DEFAULT :: Systems{.Windows, .Linux, .Darwin}

// The systems the program is built for: Project.systems, else SYSTEMS_DEFAULT.
project_systems :: proc(p: Project) -> Systems { return card(p.systems) > 0 ? p.systems : SYSTEMS_DEFAULT }

// What the linker gets beyond the toolkit's own flags. Every field is off by default.
Link :: struct {
	static_vcruntime: bool,   // Windows: the C runtime linked in (WINDOWS_STATIC_VCRUNTIME): no vcruntime140.dll to ship
	strip:            bool,   // Linux: a release build has no symbol table (-s): a panic says its place without it
	// Windows: a symbol two static libraries both define is taken once (WINDOWS_FORCE_MULTIPLE). Off by default: two
	// definitions are a mistake to see. Not for Feature.Vt's builtins, which are weak in COFF: vt_dedup links a copy without them.
	force_multiple:   bool,
	// Windows, with native_carried and Feature.Vt: the program's own Rust static libraries, from its root
	// ("build/native/tower_native.lib"). vt_dedup links a copy of each without the builtins libghostty-vt defines: the
	// program's foreign import reads its path from <STEM>_LIB (vt_dedup_define), the original's path by default.
	rust_libs:        []string,
}

// The rules of a program's console launcher (the toolkit's tools/console_launcher). Every program with a window has one
// on Windows: launcher_path(p), its mark launcher_mark(p).
Launcher :: struct {
	default_rule:  string,   // LAUNCHER_DEFAULT: "wait" or "detach" ("": "detach", a command line opens a window)
	others:        string,   // LAUNCHER_OTHERS: the comma-separated commands that do the other ("": LAUNCHER_OTHERS_DEFAULT)
	refuses_exit:  int,      // check_launcher: the exit code of an unknown command, given through (0: not tried, a program
	                         // whose unknown word opens a window)
}

// What waits for a program whose command line opens a window: gt:cli's help and version, which print.
LAUNCHER_OTHERS_DEFAULT :: "help,-h,--help,version,--version"

// The AppUserModelID of the program's windows: its publisher and its title (else its name) in PascalCase ("Froment
// Software", "opencode native": "FromentSoftware.OpencodeNative"; platform.app_user_model_id). gt:desktop's Identity
// derives the same from its vendor and its name, so the taskbar groups the windows with the shortcuts with no string
// written twice. "" without a publisher: an example or a tool, which the taskbar groups by its executable.
project_aumid :: proc(p: Project) -> string {
	if p.publisher == "" { return "" }
	return platform.app_user_model_id(p.publisher, p.title != "" ? p.title : p.name)
}

// The console launcher of the program: <name>.com beside its build ("build/classeur.com").
launcher_path :: proc(p: Project) -> string { return fmt.tprintf("%s/%s.com", dir_of(p.program), p.name) }

// The program's thumbnail provider: <name>_thumbnails.dll beside its build ("build/feuille_thumbnails.dll"), the name
// desktop.thumbnail_dll_file gives it beside the installed executable.
thumbnailer_path :: proc(p: Project) -> string { return fmt.tprintf("%s/%s_thumbnails.dll", dir_of(p.program), p.name) }

// What the launcher carries, by which desktop.install tells it from another file: "(<name> console launcher)". Installed
// launchers carry it: a program keeps its name.
launcher_mark :: proc(p: Project) -> string { return fmt.tprintf("(%s console launcher)", p.name) }

// The version of the sources: the value in quotes after `line` ("" when the line is not there).
version_of :: proc(source, line: string) -> string {
	rest := source
	for l in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(l, line) { continue }
		v := strings.trim_space(l[len(line):])
		if len(v) >= 2 && v[0] == '"' {
			if end := strings.index_byte(v[1:], '"'); end >= 0 { return v[1:end + 1] }
		}
	}
	return ""
}

// The sources with the version set to `version`; ok = false when the line is not there.
version_set :: proc(source, line, version: string, allocator := context.temp_allocator) -> (out: string, ok: bool) {
	old := version_of(source, line)
	if old == "" { return "", false }
	from := fmt.tprintf("%s\"%s\"", line, old)
	to := fmt.tprintf("%s\"%s\"", line, version)
	out, _ = strings.replace(source, from, to, 1, allocator)
	return out, out != source || old == version
}

// The version the project's sources say ("" when it cannot be read).
project_version :: proc(p: Project) -> string {
	source, err := os.read_entire_file(p.version_file, context.temp_allocator)
	return err == nil ? version_of(string(source), p.version_line) : ""
}

// The toolkit's checkout: Project.toolkit, else $GT, else TOOLKIT_DEFAULT.
toolkit_dir :: proc(p: Project) -> string {
	if p.toolkit != "" { return p.toolkit }
	if v := os.get_env(TOOLKIT_ENV, context.temp_allocator); v != "" { return v }
	return TOOLKIT_DEFAULT
}

// The flags every odin command of the project gets: the collections and -vet.
@(private)
collection_flags :: proc(p: Project, out: ^[dynamic]string) {
	append(out, fmt.tprintf("-collection:gt=%s/src", toolkit_dir(p)))
	for c in p.collections { append(out, fmt.tprintf("-collection:%s=%s", c[0], c[1])) }
	append(out, "-vet")
}

// `odin <verb> <package> <collections> -vet`, the defines of the project's features (feature_defines), the project's
// defines, on Windows the program's own (windows_flags), on Linux the project's Linux defines, the linker flag
// (linker_flag; `release`: of a release build), then `extra`. `pkg` "": the program's.
odin_command :: proc(p: Project, verb: string, pkg := "", extra: []string = nil, release := false) -> []string {
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "odin", verb, pkg != "" ? pkg : project_src(p))
	collection_flags(p, &cmd)
	append(&cmd, ..feature_defines(p.features, ODIN_OS, verb != "check" ? lucide_subset_path() : ""))
	append(&cmd, ..p.defines)
	system_odin_flags(p, verb, pkg, &cmd)   // (project_windows.odin, project_linux.odin, project_other.odin)
	if flag := linker_flag(p, ODIN_OS, verb, release); flag != "" { append(&cmd, flag) }
	// (the tests say a call that waits on the system in a frame: a session's test fails for it, testkit/session)
	if verb == "test" { append(&cmd, "-define:TOOLKIT_BLOCKING_CHECK=true") }
	append(&cmd, ..extra)
	return cmd[:]
}

// The one -extra-linker-flags of an odin command of the program built for `target` ("": none). Odin keeps only the
// last such flag, so every source of a linker flag goes in this one: on Linux LINUX_LINK (the native text backend and
// a program's own Rust library carry the same Rust standard library) and, in a release with Link.strip, -s; on Windows
// WINDOWS_LOAD_SYSTEM32 on "build" (not "test": tests run in build/ beside WARP's d3d10warp.dll), the static C runtime
// with Link.static_vcruntime, /FORCE:MULTIPLE with Link.force_multiple (not for Feature.Vt: vt_dedup). check links nothing: none.
linker_flag :: proc(p: Project, target: runtime.Odin_OS_Type, verb: string, release: bool) -> string {
	if verb == "check" { return "" }
	parts := make([dynamic]string, context.temp_allocator)
	#partial switch target {
	case .Linux:
		append(&parts, LINUX_LINK)
		if release && p.link.strip { append(&parts, "-s") }
	case .Windows:
		// (build only, not test: tests run in build/ beside WARP's d3d10warp.dll and do not ship or elevate)
		if verb == "build" { append(&parts, WINDOWS_LOAD_SYSTEM32) }
		if p.link.static_vcruntime { append(&parts, WINDOWS_STATIC_VCRUNTIME) }
		if p.link.force_multiple { append(&parts, WINDOWS_FORCE_MULTIPLE) }
	}
	if len(parts) == 0 { return "" }
	return fmt.tprintf("-extra-linker-flags:%s", strings.join(parts[:], " ", context.temp_allocator))
}

// What an odin command of the program gets on Windows from what build_windows made: the console launcher it embeds
// (-define:GT_CONSOLE_LAUNCHER=<file>, GT_CONSOLE_LAUNCHER_MARK: desktop.install writes it beside the program with the
// PATH entry), its thumbnail provider (-define:GT_THUMBNAIL_DLL=<file>, build_thumbnailer: desktop.install writes it with
// the Thumbnails part), the AppUserModelID of its windows (GT_AUMID), the copies of its Rust libraries vt_dedup made
// (vt_dedup_flags) and, for the program's executable (`linked`), its resource.
// A file not made yet is not given: a check from Linux has none, and builds without them. Public for a tool that builds
// the program with its own odin command: opencode native's ocntools, until it builds through the toolbox's commands.
windows_flags :: proc(p: Project, linked: bool) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if launcher := absolute_slashed(launcher_path(p)); launcher != "" {
		append(&out, fmt.tprintf("-define:GT_CONSOLE_LAUNCHER=%s", launcher), fmt.tprintf("-define:GT_CONSOLE_LAUNCHER_MARK=%s", launcher_mark(p)))
	}
	if p.thumbnailer != "" {
		if dll := absolute_slashed(thumbnailer_path(p)); dll != "" { append(&out, fmt.tprintf("-define:GT_THUMBNAIL_DLL=%s", dll)) }
	}
	if aumid := project_aumid(p); aumid != "" { append(&out, fmt.tprintf("-define:GT_AUMID=%s", aumid)) }
	append(&out, ..vt_dedup_flags(p, .Windows))
	if linked && os.exists(windows_resource_path(p)) { append(&out, fmt.tprintf("-resource:%s", windows_resource_path(p))) }
	return out[:]
}

// The defines `features` give a program built for `target`. lucide: the subset's absolute path ("": none given, the
// whole font: a check reads no font, and builds before build_native made it).
feature_defines :: proc(features: Features, target: runtime.Odin_OS_Type, lucide: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if .Native_Text in features && target == .Windows { append(&out, "-define:FONT_BACKEND=native") }
	if .Accessibility in features && target == .Windows { append(&out, "-define:A11Y_ACCESSKIT=true") }
	if .Devtools in features { append(&out, "-define:TOOLKIT_DEVTOOLS=true") }
	if .Lucide_Subset in features && lucide != "" { append(&out, fmt.tprintf("-define:LUCIDE_SUBSET=%s", lucide)) }
	if .No_Fallback_Fonts in features { append(&out, "-define:FONT_EMBED_FALLBACK=false") }
	if .Webp in features { append(&out, "-define:IMAGE_WEBP=true") }
	if .Pdf in features { append(&out, "-define:GT_PDF=true") }
	if .Filesearch in features { append(&out, "-define:GT_FILESEARCH=true") }
	if .Jpeg in features { append(&out, "-define:IMAGE_JPEG=true") }
	if .Vt in features { append(&out, "-define:GT_VT=true") }
	return out[:]
}

// The absolute path of LUCIDE_SUBSET_FILE, with forward slashes ("": it is not there yet).
@(private)
lucide_subset_path :: proc() -> string { return absolute_slashed(LUCIDE_SUBSET_FILE) }

// The absolute path of a file, with forward slashes, for a #load in a define ("": it is not there yet).
@(private)
absolute_slashed :: proc(path: string) -> string {
	if !os.exists(path) { return "" }
	abs, err := os.get_absolute_path(path, context.temp_allocator)
	if err != nil { return "" }
	slashed, _ := strings.replace_all(abs, "\\", "/", context.temp_allocator)
	return slashed
}

// The toolkit's crates a program of `features` links, for its notices: the native text backend's always (it is the text
// on Linux), and those of its features.
native_crates :: proc(features: Features) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	append(&out, "native/text")
	if .Accessibility in features { append(&out, "native/a11y") }
	if .Mermaid in features { append(&out, "native/mermaid") }
	if .Webp in features { append(&out, "native/webp") }
	if .Pdf in features { append(&out, "native/pdf") }
	if .Filesearch in features { append(&out, "native/filesearch") }
	if .Jpeg in features { append(&out, "native/jpeg") }
	return out[:]
}

@(private)
project_src :: proc(p: Project) -> string { return p.src != "" ? p.src : "src" }

// What the program needs built before an odin command of it: on Windows its resource and console launcher
// (build_windows); by the toolkit's own tool in the project's checkout of it: the toolkit's native library with native_parts
// (nothing when it is up to date, or with no part), and on Windows the Direct3D 12 runtime the render package embeds (tk
// fetch_d3d12 into the toolkit's build folder: nothing beside the program); the Lucide subset (lucide_subset); last, on
// Windows, its thumbnail provider (build_thumbnailer: it links the native library), optimised for a `release`.
build_native :: proc(p: Project, release := false) -> bool {
	if !build_windows(p) { return false }
	gt := toolkit_dir(p)
	parts := native_parts(p, ODIN_OS)
	if len(parts) > 0 || ODIN_OS == .Windows {
		_ = os.make_directory_all(fmt.tprintf("%s/build", gt))   // (a fresh checkout has none: the linker writes tk there)
		root, err := os.get_absolute_path(gt, context.temp_allocator)
		if err != nil { fmt.eprintfln("%s: no such folder", gt); return false }
		tk := fmt.tprintf("%s/build/tk%s", root, EXE_SUFFIX)
		if !run({"odin", "build", "tools/tk", fmt.tprintf("-out:%s", tk)}, {dir = gt, echo = true}) { return false }
		if len(parts) > 0 {
			features := fmt.tprintf("-features:%s", strings.join(parts, ",", context.temp_allocator))
			cmd := make([dynamic]string, 0, 4, context.temp_allocator)
			append(&cmd, tk, "build_native", features)
			if !release { append(&cmd, "-fallback-profile:ci") }
			if !run(cmd[:], {dir = gt, echo = true}) { return false }
		}
		if ODIN_OS == .Windows && !run({tk, "fetch_d3d12"}, {dir = gt, echo = true}) { return false }
	}
	if .Lucide_Subset in p.features {
		if _, why := lucide_subset(p); why != "" { fmt.eprintln(why); return false }
	}
	return build_thumbnailer(p, release)   // (project_windows.odin; nothing elsewhere: Linux runs the program itself)
}

// The odin command that builds the program's thumbnail provider: its package as a DLL, with the collections and the
// defines of the program's features (it renders as the program does), optimised for a `release`, else the fastest.
// Not the program's own flags (windows_flags): the DLL embeds nothing and has no resource.
thumbnailer_command :: proc(p: Project, release: bool) -> []string {
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "odin", "build", p.thumbnailer)
	collection_flags(p, &cmd)
	append(&cmd, ..feature_defines(p.features, .Windows, ""))
	append(&cmd, ..p.defines)
	append(&cmd, "-build-mode:dll", fmt.tprintf("-out:%s", thumbnailer_path(p)))
	if release { append(&cmd, "-o:speed") } else { append(&cmd, "-debug", "-o:none") }
	return cmd[:]
}

// The parts of the toolkit's native library (tk build_native -features:) a program built for `target` links: the text
// backend (on Windows only with Native_Text: DirectWrite is the default there), AccessKit on Windows, Mermaid, WebP, PDF,
// file search, JPEG, and vt (libghostty-vt). None of the Rust ones with Project.native_carried: the program's own Rust
// library carries them. A procedure of the target, not of
// ODIN_OS: the test reads every system's from one.
native_parts :: proc(p: Project, target: runtime.Odin_OS_Type) -> []string {
	parts := make([dynamic]string, context.temp_allocator)
	// (libghostty-vt is Zig's, never in a program's Rust library: native_carried does not carry it)
	if p.native_carried {
		if .Vt in p.features { append(&parts, "vt") }
		return parts[:]
	}
	if target != .Windows || .Native_Text in p.features { append(&parts, "text") }
	if target == .Windows && .Accessibility in p.features { append(&parts, "a11y") }
	if .Mermaid in p.features { append(&parts, "mermaid") }
	if .Webp in p.features { append(&parts, "webp") }
	if .Pdf in p.features { append(&parts, "pdf") }
	if .Filesearch in p.features { append(&parts, "filesearch") }
	if .Jpeg in p.features { append(&parts, "jpeg") }
	if .Vt in p.features { append(&parts, "vt") }
	return parts[:]
}

// `odin check` of the program for Windows, from any system.
check_windows :: proc(p: Project) -> bool { return check_other(p, "windows_amd64") }

// `odin check` of the program for macOS (arm64), from any system.
check_darwin :: proc(p: Project) -> bool { return check_other(p, "darwin_arm64") }

@(private = "file")
check_other :: proc(p: Project, target: string) -> bool {
	extra := make([dynamic]string, context.temp_allocator)
	collection_flags(p, &extra)
	ordered_remove(&extra, len(extra) - 1)   // (odin_check passes -vet itself)
	// (a define changes what compiles: the other system's check sees the program's)
	append(&extra, ..p.defines)
	if !odin_check(project_src(p), target, extra[:], o = {echo = true}) { return false }
	// (the thumbnail provider is built for Windows alone; a DLL has no main: -no-entry-point)
	if p.thumbnailer != "" && strings.has_prefix(target, "windows") {
		append(&extra, ..feature_defines(p.features, .Windows, ""))
		append(&extra, "-no-entry-point")
		return odin_check(p.thumbnailer, target, extra[:], o = {echo = true})
	}
	return true
}

@(private)
dir_of :: proc(path: string) -> string {
	i := strings.last_index_any(path, "/\\")
	return i > 0 ? path[:i] : "."
}
