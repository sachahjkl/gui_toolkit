// The whole test suite: every package below, each its own process, side by side. On Windows it all runs on a desktop of its own (desktop_windows.odin):
// what a test opens can take nobody's focus, mouse or keyboard.
//   odin run tools/run_tests                                every test of this system
//   odin run tools/run_tests -- text keyboard               those packages
//   odin run tools/run_tests -- -list                       the names
//   odin run tools/run_tests -- -check:windows_amd64        every package of that system checked (odin check, its defines), not run:
//                                                           Windows' code compiled from Linux
// The Vulkan backend (Linux's, Windows' with -define:TOOLKIT_RENDER=vulkan) runs under its validation layer (a message fails the test
// that made it), on lavapipe where TOOLKIT_TEST_LAVAPIPE names it (nix develop does).
// Other flags: -jobs:N, -timeout:seconds (of one package's run), -define:NAME=value (to every package). (PowerShell 7 splits a `-name:value` typed after
// `--` into `-name:` and `value`: toolbox.args_joined joins them again.) Needs what the CI's steps build first: the native
// library (tools/tk build_native), the emoji font (tools/tk fetch_emoji -unicode). A log of each step
// is left in build/test_logs/.
package run_tests

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import toolbox "../../src/toolbox"

// What a step does.
Kind :: enum {
	Test,    // builds a test program, runs it
	Build,   // builds a program (it must compile, -vet)
	Check,   // odin check for another system
}

Oses :: bit_set[Os]
Os :: enum { Windows, Linux }
WINDOWS_ONLY :: Oses{.Windows}
LINUX_ONLY :: Oses{.Linux}
EVERYWHERE :: Oses{.Windows, .Linux}

// The libraries a step links, which a CI step builds before it.
Need :: enum { None, Native_Lib, Emoji, Vt }   // (Native_Lib: build/native, tools/tk build_native; Vt: its part vt, libghostty-vt)


Step :: struct {
	name:    string,
	path:    string,            // the package ("": tests/<name>)
	kind:    Kind,
	oses:    Oses,              // ({}: WINDOWS_ONLY, the usual one: most pixel tests have only run on WARP)
	one:     bool,              // one test at a time (-define:ODIN_TEST_THREADS=1): it drives the ui package's global state
	defines: []string,
	need:    Need,
	target:  string,            // Check: the system
	text:    bool,              // needs fonts: on Linux that is the native text backend (no system text stack is linked there)
	// draws on offscreen renderers only, and is Windows-only for WARP's sake: Linux runs it too (lavapipe)
	offscreen: bool,
	// left out of a Vulkan run (Linux's, Windows' with -define:TOOLKIT_RENDER=vulkan): it runs when named
	not_vulkan: bool,
	cpu_stage: bool,            // needs render's CPU stage (CPU_FIRST): Linux, and Windows on Direct3D 12
	splits:  int,               // >1: automatically split @(test) procs into N parallel sub-steps via ODIN_TEST_NAMES
	weight:  int,               // relative runtime weight (0 -> default 5) for LPT scheduling and balanced -shard:I/N
	solo:    bool,              // runs alone after the parallel worker pool (e.g. UIA tests that require exclusive desktop focus)
}

STEPS := []Step{
	// no interface, no device
	{name = "affine"},
	{name = "path_dash"},
	{name = "arena", path = "src/arena"},
	{name = "ascii", path = "src/ascii", oses = EVERYWHERE},
	{name = "utf8", path = "src/utf8", oses = EVERYWHERE},
	{name = "fuzzy", oses = EVERYWHERE},
	{name = "crashsite", oses = EVERYWHERE},   // (a test's crash names its place on Linux: a child faults)
	{name = "timefmt", path = "src/timefmt", oses = EVERYWHERE},
	{name = "undo", path = "src/undo", oses = EVERYWHERE},
	{name = "flowgraph", path = "src/flowgraph", oses = EVERYWHERE},
	{name = "tasks", path = "src/tasks", oses = EVERYWHERE},
	{name = "base", path = "src/base", oses = EVERYWHERE},
	{name = "cdp", path = "src/cdp", oses = EVERYWHERE},
	{name = "site", path = "src/site", oses = EVERYWHERE},
	{name = "config", path = "src/config", oses = EVERYWHERE},
	{name = "dbus", path = "src/dbus", oses = LINUX_ONLY},
	{name = "desktop_pkg", path = "src/desktop", oses = EVERYWHERE},
	{name = "setup_pkg", path = "src/setup", oses = EVERYWHERE},
	{name = "location_pkg", path = "src/location", oses = EVERYWHERE},   // (URIs of shares: pure; Linux: gvfs's folders, a runtime folder of its own)
	{name = "crash_bar", path = "src/crash_bar", oses = EVERYWHERE},
	{name = "instance_pkg", path = "src/instance", oses = LINUX_ONLY},
	{name = "paint", path = "src/paint", oses = EVERYWHERE},
	{name = "png", path = "src/png", oses = EVERYWHERE},
	{name = "qr", path = "src/qr", oses = EVERYWHERE},
	{name = "ink", path = "src/ink", oses = EVERYWHERE},
	{name = "marks", path = "src/marks", oses = EVERYWHERE},
	// (one at a time: several of its tests start children, and os.process_start is not safe from two threads at once,
	// as the plugins' starts know; each_signal_is_its_own twice stopped on an illegal instruction beside another start)
	{name = "process", path = "src/process", oses = EVERYWHERE, one = true},
	{name = "rpc_pkg", path = "src/rpc", oses = EVERYWHERE},   // (framing, messages, the tail: pure)
	{name = "http", path = "src/http", oses = EVERYWHERE},
	{name = "secrets", path = "src/secrets", oses = EVERYWHERE},   // (Linux: the round trip only where a Secret Service answers)
	{name = "toolbox", path = "src/toolbox", oses = EVERYWHERE, weight = 40},
	{name = "release", path = "src/release", oses = EVERYWHERE},
	{name = "update", path = "src/update", oses = EVERYWHERE},
	{name = "licence", path = "src/licence", oses = EVERYWHERE},
	{name = "signing", path = "src/signing", oses = EVERYWHERE},
	{name = "changelog", oses = EVERYWHERE},
	{name = "clipboard", oses = EVERYWHERE},
	{name = "platform_pkg", path = "src/platform", oses = EVERYWHERE},   // (its Linux clipboard pipes; Windows: the file dialog's apartment)
	{name = "prefs_page_pkg", path = "src/prefs_page", oses = EVERYWHERE},   // (what its private procedures own: the changelog's texts freed once)
	{name = "clipboard_station"},
	{name = "clock", oses = EVERYWHERE},
	{name = "dialogs"},
	{name = "print", oses = EVERYWHERE},   // (the pure parts: the layout and the PDF; no dialog opens)
	{name = "dragdrop", oses = EVERYWHERE},
	{name = "flate", oses = EVERYWHERE},
	{name = "flate_pkg", path = "src/flate", oses = EVERYWHERE},
	{name = "archive", oses = EVERYWHERE},
	{name = "syntax", path = "src/syntax", oses = EVERYWHERE},
	// (gt:js: the engine's own unit tests, then two runtimes embedded as a program embeds one)
	{name = "js_pkg", path = "src/js", oses = EVERYWHERE},
	{name = "js_regexp", path = "src/js/regexp", oses = EVERYWHERE},
	{name = "js", oses = EVERYWHERE},
	// (gt:plugins: an endless handler chosen in a headless window's palette, Stop, the states; one window at a time)
	{name = "plugins", one = true, oses = EVERYWHERE, text = true, weight = 51},
	{name = "term", one = true, oses = EVERYWHERE, text = true},   // (the terminal widget on a screen of its own; its rows drawn in a session)
	{name = "remote", oses = EVERYWHERE},
	{name = "deferred", oses = EVERYWHERE},
	{name = "frame_gate"},
	{name = "frame_slots", oses = EVERYWHERE},
	{name = "fsx", oses = EVERYWHERE},
	{name = "store", oses = EVERYWHERE},
	{name = "json", oses = EVERYWHERE},
	{name = "file_request", oses = EVERYWHERE},
	{name = "crash", oses = EVERYWHERE},   // (the crashing process is the test program itself, started again)
	{name = "log", oses = EVERYWHERE},
	{name = "notices", oses = EVERYWHERE},
	{name = "capture", oses = EVERYWHERE},
	{name = "gif", oses = EVERYWHERE},
	{name = "exif", oses = EVERYWHERE},
	// (text = true: watermark_text's test draws the embedded face; WebP: the native library's part webp, built in)
	{name = "image", text = true, need = .Native_Lib, defines = {"IMAGE_WEBP=true", "IMAGE_JPEG=true"}, oses = EVERYWHERE},
	{name = "pdf", need = .Native_Lib, defines = {"GT_PDF=true"}, oses = EVERYWHERE},   // (the native library's part pdf, built in)
	{name = "vt", need = .Vt, text = true, defines = {"GT_VT=true"}, oses = EVERYWHERE},   // (libghostty-vt, the native library's part vt; gt:term links the text backend)
	// (gt:terminal: children on pseudo-terminals shown in a session's grid; one at a time: one session, live() is the process's)
	{name = "terminal", need = .Vt, one = true, text = true, defines = {"GT_VT=true"}, oses = LINUX_ONLY},
	{name = "filesearch", need = .Native_Lib, one = true, text = true, defines = {"GT_FILESEARCH=true"}, oses = EVERYWHERE},   // (the native library's part filesearch, fff-search)
	{name = "h264", oses = EVERYWHERE},
	{name = "mux", oses = EVERYWHERE},
	{name = "shortcuts", oses = EVERYWHERE},
	{name = "ocr", oses = EVERYWHERE},   // (the engine's test passes with a log line where none is installed)
	{name = "globals", oses = EVERYWHERE},
	{name = "turn", oses = EVERYWHERE},
	{name = "angles", oses = EVERYWHERE},
	{name = "unicode_case", oses = EVERYWHERE},
	// (the process restricts itself for good, as an elevated program or a machine copy is: its package alone)
	{name = "restricted", oses = EVERYWHERE, one = true},
	{name = "i18n", oses = EVERYWHERE, one = true},   // (the language in use is one for the process)
	{name = "ime", oses = EVERYWHERE},
	{name = "instance", oses = EVERYWHERE},   // (the launch message's encoding is every system's)
	// (gt:process's children: this test program started again; one at a time: a test counts the process's open handles,
	// and the pipes of another test would be among them)
	{name = "process_start", oses = EVERYWHERE, one = true},
	// (gt:process's trees and gt:rpc's peer: the test program started again as the tree's child, the peer's child)
	{name = "process_tree", oses = EVERYWHERE},
	// (gt:pty's children on pseudo-terminals; one at a time: a test counts the process's open descriptors)
	{name = "pty", oses = LINUX_ONLY, one = true},
	{name = "rpc", oses = EVERYWHERE},
	{name = "hotkey", oses = EVERYWHERE},
	{name = "overlay", oses = EVERYWHERE},   // (the pure parts: no window opens)
	{name = "notify", one = true, oses = EVERYWHERE},   // (Linux: a bus and a notification server of its own)
	{name = "taskbar", one = true, oses = EVERYWHERE},   // (Linux: a bus and a dock of its own; Windows: a hidden window's button)
	{name = "winrt", path = "src/winrt", oses = EVERYWHERE},
	{name = "shell_thumbnail", path = "src/shell_thumbnail", oses = EVERYWHERE},   // (Windows: the COM path the shell takes, in this process)
	{name = "console_launcher", path = "src/console_launcher", oses = EVERYWHERE},
	{name = "key_repeat", oses = EVERYWHERE},
	{name = "pacing", oses = EVERYWHERE},
	{name = "sleep", oses = EVERYWHERE},
	{name = "netif", oses = EVERYWHERE},
	{name = "sigpipe", oses = EVERYWHERE},
	{name = "placement"},
	{name = "placement_text", oses = EVERYWHERE},
	{name = "render_trace", oses = EVERYWHERE},
	{name = "preview", one = true, oses = EVERYWHERE, text = true},
	{name = "markdown", one = true, oses = EVERYWHERE, text = true},
	{name = "svg", text = true, oses = EVERYWHERE},
	{name = "mermaid", one = true, need = .Native_Lib, text = true, oses = EVERYWHERE},   // (Linux: tk ci builds the library first)
	{name = "size_move"},
	{name = "testkit"},
	{name = "tk"},
	{name = "autoscroll", oses = EVERYWHERE},
	// the interface, with no window
	{name = "post", one = true, oses = EVERYWHERE, text = true},
	{name = "drag_autoscroll", one = true, oses = EVERYWHERE, text = true},
	{name = "text_selection", one = true, oses = EVERYWHERE, text = true},
	{name = "machines", one = true, weight = 63},
	{name = "panes", one = true},
	{name = "docking", one = true},
	{name = "tab_out", one = true, oses = EVERYWHERE, text = true},   // (its bar is built with no device: no pixel is read)
	{name = "views", one = true, oses = EVERYWHERE, text = true, splits = 2, weight = 75},
	// (a process of its own: in views', its session left Windows' WARP so that a later test crashed or hung)
	{name = "view_size", one = true, oses = EVERYWHERE, text = true},
	{name = "keyboard", one = true},
	{name = "commands", one = true, oses = EVERYWHERE, text = true},
	{name = "keymap", one = true, oses = EVERYWHERE, text = true},   // (the person's keys: one language for the process)
	{name = "status", one = true, oses = EVERYWHERE},
	{name = "status_line", one = true, oses = EVERYWHERE, text = true},   // (ui.Status_Line on the session's clock)
	{name = "states", one = true, oses = EVERYWHERE, text = true},
	{name = "stepper", one = true, oses = EVERYWHERE, text = true},
	{name = "debug", one = true, oses = EVERYWHERE, text = true, weight = 61},   // (gt:debug: the debug panel, the dense drag field)
	{name = "chrome", oses = EVERYWHERE},
	{name = "ui_robust", one = true},
	{name = "a11y", one = true},
	{name = "a11y_uia", path = "tests/a11y", one = true, defines = {"A11Y_ACCESSKIT=true"}, need = .Native_Lib, weight = 80, solo = true},
	{name = "devtools", one = true},
	{name = "devtools_unit", path = "src/devtools"},
	// the interface with real frames and input: testkit/session
	{name = "session", one = true, oses = EVERYWHERE, text = true},
	{name = "pictures", one = true, oses = EVERYWHERE, text = true},
	// (the check of what waits on the system in a frame: compiled in, as a program's tests have it)
	{name = "session_blocking", path = "tests/session", one = true, oses = EVERYWHERE, text = true, defines = {"TOOLKIT_BLOCKING_CHECK=true", "ODIN_TEST_NAMES=session_test.a_frame_that_waits_on_the_system_is_counted"}},
	{name = "data_views", one = true, oses = EVERYWHERE, text = true, weight = 43},
	{name = "file_browser", one = true, oses = EVERYWHERE, text = true, weight = 26},
	{name = "path_bar", one = true, oses = EVERYWHERE, text = true},
	{name = "tree", one = true, oses = EVERYWHERE, text = true, weight = 44},
	{name = "mark_editor", one = true, oses = EVERYWHERE, text = true, weight = 15},
	{name = "font_picker", one = true, oses = EVERYWHERE, text = true, weight = 19},
	{name = "diff", one = true, oses = EVERYWHERE, text = true},
	{name = "prefs_page", one = true, oses = EVERYWHERE, text = true, splits = 3, weight = 80},
	{name = "licence_card", one = true, oses = EVERYWHERE, text = true, splits = 2, weight = 55},
	{name = "setup", one = true, oses = EVERYWHERE, text = true, weight = 50},
	{name = "scenarios", one = true, oses = EVERYWHERE, text = true, splits = 5, weight = 65},
	// (ui.node_graph and tooltip_near: a process of their own, each frame of a graph is half a second on WARP)
	{name = "node_graph", one = true, oses = EVERYWHERE, text = true, weight = 42},
	{name = "cli", oses = EVERYWHERE},
	{name = "prewarm", oses = EVERYWHERE},
	{name = "edged", one = true, oses = EVERYWHERE, text = true, weight = 20},   // (the edged finish, Kernel, the dashboard's pieces: a process of their own)
	{name = "theme_look", one = true, oses = EVERYWHERE, text = true, weight = 22},   // (a theme's look beside its colours: its values reach the drawing)
	{name = "system_title", one = true, oses = EVERYWHERE, text = true},   // (the system's title bar: a process of its own, the scenarios' is full)
	{name = "resize_grip", one = true, oses = EVERYWHERE, text = true},   // (a dialog's grips and corner control: a process of its own, the scenarios' is full)
	// (ui.tween and ui.swap: a process of its own: the scenarios took 400 s of their 420 with them)
	{name = "transitions", one = true, oses = EVERYWHERE, text = true},
	// (automatic partial redraw: every partial frame drawn whole on the side too, and compared)
	{name = "partial_redraw", one = true, oses = EVERYWHERE, text = true, splits = 2, weight = 75},
	// (what covers a change: a process of its own; its quiet buttons in every finish are one test per finish, in a process
	// per format so that each stays well under WARP's 5-minute limit)
	{name = "partial_redraw_layers", one = true, oses = EVERYWHERE, text = true, weight = 75, defines = {"ODIN_TEST_NAMES=partial_redraw_layers_test.a_change_under_a_dialog_redraws_the_dialog_over_it,partial_redraw_layers_test.text_that_changes_under_an_internal_window_stays_under_it,partial_redraw_layers_test.a_table_with_code_in_striped_rows_is_exact_and_opaque,partial_redraw_layers_test.framed_panels_and_a_dialog_over_them_stay_opaque,partial_redraw_layers_test.an_unseen_dialog_redraws_nothing,partial_redraw_layers_test.the_palette_redraws_nothing_before_it_shows"}},
	{name = "partial_redraw_buttons", path = "tests/partial_redraw_layers", one = true, oses = EVERYWHERE, text = true, weight = 95, defines = {"ODIN_TEST_NAMES=partial_redraw_layers_test.quiet_buttons_flat,partial_redraw_layers_test.quiet_buttons_gradient,partial_redraw_layers_test.quiet_buttons_glass,partial_redraw_layers_test.quiet_buttons_machined,partial_redraw_layers_test.quiet_buttons_edged"}},
	{name = "partial_redraw_buttons_half", path = "tests/partial_redraw_layers", one = true, oses = EVERYWHERE, text = true, weight = 95, defines = {"ODIN_TEST_NAMES=partial_redraw_layers_test.quiet_buttons_half_flat,partial_redraw_layers_test.quiet_buttons_half_gradient,partial_redraw_layers_test.quiet_buttons_half_glass,partial_redraw_layers_test.quiet_buttons_half_machined,partial_redraw_layers_test.quiet_buttons_half_edged"}},
	{name = "examples", one = true, oses = EVERYWHERE, text = true, splits = 3, weight = 80},
	// (each frame also drawn whole on the side: a partial frame must match it byte for byte; a difference ends the program with 1)
	{name = "examples_damage", path = "tests/examples", one = true, weight = 42, defines = {"TOOLKIT_DAMAGE_CHECK=true", "ODIN_TEST_NAMES=examples_test.whatsnew_pages_look_like_their_images,examples_test.whatsnew_lazy_column_after_a_wheel_burst,examples_test.fidget_controls_by_the_mouse,examples_test.fidget_editor_undo_and_redo"}},
	// real windows, hidden, on the runner's own desktop
	{name = "window"},
	{name = "host", one = true, oses = EVERYWHERE, text = true, weight = 37},   // (Linux: its windows without a screen; those of the system are host_test_windows.odin's)
	{name = "film", one = true, oses = EVERYWHERE, text = true},   // (a headless window filmed; with no ffmpeg on the PATH, no film is made)
	// (Linux: a child in a headless sway whose Vulkan has no driver, sway from the flake; Windows: render's faults refuse
	// the graphics devices)
	{name = "no_graphics", oses = Oses{.Linux, .Windows}, text = true, defines = {"TOOLKIT_RENDER_FAULTS=true"}},
	{name = "cursors", one = true},
	{name = "tray", one = true},
	// pixels
	// (Linux: Vulkan on lavapipe; its window tests run where the test desktop gives a window)
	{name = "lifecycle", oses = EVERYWHERE},
	{name = "lifecycle_faults", path = "tests/lifecycle", defines = {"TOOLKIT_RENDER_FAULTS=true"}, oses = EVERYWHERE, weight = 25},
	{name = "canvas"},
	{name = "layers", offscreen = true, weight = 80},
	{name = "planes", offscreen = true, weight = 30},
	{name = "effects", offscreen = true, weight = 75},
	{name = "blend_space", offscreen = true, weight = 15},
	{name = "gradients", offscreen = true},
	{name = "shadows", offscreen = true, weight = 36},
	{name = "retained", offscreen = true, text = true, weight = 15},
	{name = "masks", offscreen = true, weight = 15},
	{name = "gpufx", offscreen = true, weight = 90},
	{name = "shaders", offscreen = true},
	{name = "appshaders", offscreen = true},
	{name = "video", offscreen = true},
	{name = "textures", offscreen = true},
	// (one test at a time: the device made early is the process's, and another test's init_offscreen would take it)
	{name = "render_pkg", path = "src/render", one = true, oses = EVERYWHERE},
	{name = "cpu_first", one = true, oses = EVERYWHERE, text = true, cpu_stage = true, weight = 20},   // (the CPU stage's rasteriser against the GPU)
	{name = "rest", one = true, oses = EVERYWHERE, text = true, cpu_stage = true},   // (the device at rest: the CPU stage's)
	{name = "isolation", oses = LINUX_ONLY},   // (a test process reaches neither the person's display, bus nor graphics card)
	// text
	{name = "text"},
	{name = "subpixel"},
	{name = "subpixel_slug", path = "tests/subpixel", one = true, defines = {"FONT_TEXT_RENDERER=slug"}, oses = EVERYWHERE, text = true},
	{name = "subpixel_system", oses = LINUX_ONLY, text = true},
	{name = "slug"},
	{name = "slug_atlas", oses = EVERYWHERE, text = true},
	{name = "colr", need = .Emoji},
	{name = "color_glyphs"},
	{name = "color_glyphs_builtin", path = "tests/color_glyphs", defines = {"COLR_ENGINE=builtin"}},
	{name = "color_native", oses = LINUX_ONLY, text = true},
	{name = "text_backends"},
	{name = "font_memory", oses = EVERYWHERE},
	{name = "font_default", oses = EVERYWHERE},   // (built with no define: the backend each system gets by default)
	{name = "lucide_subset", oses = EVERYWHERE, text = true},
	{name = "font_features", oses = EVERYWHERE, text = true},   // (Paper Mono's OpenType features: read, applied, stored)
	// (a release's defaults: the debug window, no devtools' endpoint; then neither)
	{name = "lean_build", oses = EVERYWHERE, defines = {"TOOLKIT_DEVTOOLS=false", "FONT_EMBED_FALLBACK=false"}, text = true},
	{name = "lean_build_bare", path = "tests/lean_build", oses = EVERYWHERE, defines = {"TOOLKIT_DEVTOOLS=false", "TOOLKIT_DEBUG_WINDOW=false", "FONT_EMBED_FALLBACK=false"}, text = true},
	{name = "text_backends_native", path = "tests/text_backends", defines = {"FONT_BACKEND=native"}, need = .Native_Lib},
	// what must keep compiling
	{name = "uia_probe", path = "tools/uia_probe", kind = .Build},
	{name = "font_on_linux", path = "src/font", kind = .Check, target = "linux_amd64"},
	{name = "flate_on_linux", path = "src/flate", kind = .Check, target = "linux_amd64"},
	{name = "font_on_darwin", path = "src/font", kind = .Check, target = "darwin_arm64"},
	{name = "flate_on_darwin", path = "src/flate", kind = .Check, target = "darwin_arm64"},
	{name = "png_on_darwin", path = "src/png", kind = .Check, target = "darwin_arm64"},
}

// What ends a package that does not end, by default: a hang is a failure that names itself.
RUN_LIMIT_SECONDS :: 300
// How often a run that may not end is looked at.
POLL_INTERVAL :: 20 * time.Millisecond
// Of a failure, the last lines of its log are shown.
FAILURE_LINES :: 40
// Side by side, at most, however many processors there are.
MAX_JOBS :: 12
BUILD_DIR :: "build/tests"

// The toolkit's packages as the collection gt, as a program has them: a test imports "gt:ui", not a path out of its
// folder, so the tests could live in a repository of their own.
gt_collection :: proc(root: string) -> string { return fmt.tprintf("-collection:gt=%s/src", root) }
LOG_DIR :: "build/test_logs"
// The crash reports of a test package (gt:crash's report_dir): build/crashes/<package>, named to it by CRASH_DIR_ENV.
CRASH_DIR :: "build/crashes"
CRASH_DIR_ENV :: "TOOLKIT_TEST_CRASH_DIR"
THIS_OS :: Os.Windows when ODIN_OS == .Windows else Os.Linux
EXE_SUFFIX :: ".exe" when ODIN_OS == .Windows else ""

Run_Options :: struct {
	only:        [dynamic]string,
	defines:     [dynamic]string,
	jobs:        int,
	limit:       int,
	list:        bool,
	check:       string,     // -check:<target>: every step of that system checked for it, nothing run
	shard_index: int,        // -shard:<I>/<N>: 1-based shard index (0: no sharding)
	shard_total: int,        // total shard count
}

Result :: struct {
	step:    ^Step,
	ok:      bool,
	skipped: string,      // why it did not run
	why:     string,
	seconds: f64,
}

Pool :: struct {
	steps:   []^Step,
	results: []Result,
	next:    int,
	o:       ^Run_Options,
	print:   sync.Mutex,
}

main :: proc() {
	code := 0
	if on_own_desktop(&code) { os.exit(code) }
	o := Run_Options{limit = RUN_LIMIT_SECONDS}
	for a in toolbox.args_joined(os.args[1:]) {
		switch {
		case a == "-list": o.list = true
		case strings.has_prefix(a, "-define:"): append(&o.defines, a[len("-define:"):])
		case strings.has_prefix(a, "-jobs:"): o.jobs, _ = strconv.parse_int(a[len("-jobs:"):])
		case strings.has_prefix(a, "-check:"): o.check = a[len("-check:"):]
		case strings.has_prefix(a, "-timeout:"): o.limit, _ = strconv.parse_int(a[len("-timeout:"):])
		case strings.has_prefix(a, "-shard:"):
			spec := a[len("-shard:"):]
			slash := strings.index_byte(spec, '/')
			idx, ok1 := strconv.parse_int(slash > 0 ? spec[:slash] : "")
			tot, ok2 := strconv.parse_int(slash > 0 ? spec[slash + 1:] : "")
			if !ok1 || !ok2 || tot < 1 || idx < 1 || idx > tot {
				fmt.eprintfln("bad -shard:%s (expected I/N with 1 <= I <= N)", spec)
				os.exit(2)
			}
			o.shard_index, o.shard_total = idx, tot
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("unknown flag %s", a)
			os.exit(2)
		case: append(&o.only, a)
		}
	}
	chosen := choose(&o)
	if o.list {
		for s in chosen { fmt.printfln("%-28s %v", s.name, s.kind) }
		return
	}
	if len(chosen) == 0 { fmt.eprintln("nothing to run"); os.exit(2) }
	_ = os.make_directory_all(BUILD_DIR)
	_ = os.make_directory_all(LOG_DIR)
	if o.check == "" && !on_vulkan(&o) {
		here, _ := os.get_working_directory(context.temp_allocator)
		if !d3d12_runtime_prepare(here) { os.exit(2) }
	}
	parallel_steps := make([dynamic]^Step, 0, len(chosen))
	solo_steps := make([dynamic]^Step)
	for s in chosen {
		if s.solo && o.check == "" {
			append(&solo_steps, s)
		} else {
			append(&parallel_steps, s)
		}
	}
	began := time.tick_now()
	all_results := make([dynamic]Result, 0, len(chosen))
	// Run solo steps (e.g. Windows UIA focus tests) FIRST on the pristine hidden desktop before any other test opens a window.
	if len(solo_steps) > 0 {
		solo_pool := Pool{steps = solo_steps[:], results = make([]Result, len(solo_steps)), o = &o}
		worker(&solo_pool)
		for r in solo_pool.results { append(&all_results, r) }
	}
	if len(parallel_steps) > 0 {
		pool := Pool{steps = parallel_steps[:], results = make([]Result, len(parallel_steps)), o = &o}
		jobs := o.jobs > 0 ? o.jobs : clamp(os.get_processor_core_count() * 3 / 4, 1, MAX_JOBS)
		workers := make([]^thread.Thread, min(jobs, len(parallel_steps)))
		for &w in workers { w = thread.create_and_start_with_poly_data(&pool, worker) }
		for w in workers { thread.join(w) }
		for r in pool.results { append(&all_results, r) }
	}
	failed, skipped := 0, 0
	slice.sort_by(all_results[:], proc(a, b: Result) -> bool { return a.seconds > b.seconds })
	fmt.println("\nthe slowest:")
	for r, i in all_results { if i < 8 && r.skipped == "" { fmt.printfln("  %6s s  %s", fmt.tprintf("%.1f", r.seconds), r.step.name) } }
	for r in all_results {
		if r.skipped != "" { skipped += 1; continue }
		if !r.ok { failed += 1; fmt.printfln("FAIL %s: %s", r.step.name, r.why) }
	}
	fmt.printfln("%d steps, %d failed, %d skipped, in %.0f s", len(all_results), failed, skipped, time.duration_seconds(time.tick_since(began)))
	os.exit(failed > 0 ? 1 : 0)
}

// Whether the tests draw with Vulkan: Linux's always, Windows' when a define asks for it.
on_vulkan :: proc(o: ^Run_Options) -> bool {
	return THIS_OS == .Linux || slice.contains(o.defines[:], "TOOLKIT_RENDER=vulkan")
}

// Relative weight of a step for LPT scheduling and balanced sharding.
step_weight :: proc(s: ^Step) -> int {
	return s.weight > 0 ? s.weight : 5
}

// Whether an Odin source file compiles on `target_os`, checking filename OS suffixes and leading `#+build` tags.
file_matches_os :: proc(name, text: string, target_os: Os) -> bool {
	if strings.has_suffix(name, "_windows.odin") && target_os != .Windows { return false }
	if (strings.has_suffix(name, "_linux.odin") || strings.has_suffix(name, "_unix.odin")) && target_os != .Linux { return false }
	for suffix in ([?]string{"_darwin.odin", "_freebsd.odin", "_openbsd.odin", "_netbsd.odin", "_wasm.odin", "_js.odin"}) {
		if strings.has_suffix(name, suffix) { return false }
	}
	rest := text
	for raw in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw)
		if line == "" { continue }
		if !strings.has_prefix(line, "#+") { break }
		if !strings.has_prefix(line, "#+build ") { continue }
		tags := strings.fields(line[len("#+build "):], context.temp_allocator)
		has_win, has_not_win, has_lin, has_not_lin, has_other := false, false, false, false, false
		for tag in tags {
			t := strings.trim_right(tag, ",")
			switch t {
			case "windows":  has_win = true
			case "!windows": has_not_win = true
			case "linux":    has_lin = true
			case "!linux":   has_not_lin = true
			case "darwin", "freebsd", "openbsd", "netbsd", "wasm32", "wasm64p32", "js": has_other = true
			}
		}
		if has_not_win && target_os == .Windows { return false }
		if has_not_lin && target_os == .Linux { return false }
		if (has_win || has_lin || has_other) {
			matched := (has_win && target_os == .Windows) || (has_lin && target_os == .Linux)
			if !matched { return false }
		}
	}
	return true
}

// Whether a line has an `@(test)` attribute (alone or with other attributes like `@(test, ...)`).
is_test_attr_line :: proc(line: string) -> bool {
	if !strings.has_prefix(line, "@(") { return false }
	close := strings.index_byte(line, ')')
	if close < 0 { return false }
	inner := line[2:close]
	for part in strings.split_iterator(&inner, ",") {
		if strings.trim_space(part) == "test" { return true }
	}
	return false
}

// Discovers all `@(test)` procedure names (`pkg.proc_name`) in `dir` matching `target_os`, in deterministic sorted order.
discover_tests :: proc(dir: string, target_os: Os) -> []string {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil { return nil }
	files := make([dynamic]string, context.temp_allocator)
	for e in entries {
		if e.type != .Directory && strings.has_suffix(e.name, ".odin") {
			append(&files, strings.clone(e.name, context.temp_allocator))
		}
	}
	slice.sort(files[:])
	out := make([dynamic]string)
	for name in files {
		full := fmt.tprintf("%s/%s", dir, name)
		data, rerr := os.read_entire_file(full, context.temp_allocator)
		if rerr != nil { continue }
		text := string(data)
		if !file_matches_os(name, text, target_os) { continue }
		pkg := ""
		rest := text
		for raw in strings.split_lines_iterator(&rest) {
			l := strings.trim_space(raw)
			if strings.has_prefix(l, "package ") {
				fields := strings.fields(l, context.temp_allocator)
				if len(fields) >= 2 { pkg = fields[1]; break }
			}
		}
		if pkg == "" { continue }
		saw_test := false
		rest = text
		for raw in strings.split_lines_iterator(&rest) {
			l := strings.trim_space(raw)
			if l == "" || strings.has_prefix(l, "//") { continue }
			if is_test_attr_line(l) {
				saw_test = true
				continue
			}
			if !saw_test { continue }
			if strings.has_prefix(l, "@") { continue }
			if sep := strings.index(l, "::"); sep > 0 {
				ident := strings.trim_space(l[:sep])
				if ident != "" { append(&out, fmt.aprintf("%s.%s", pkg, ident)) }
			}
			saw_test = false
		}
	}
	return out[:]
}

// Splits `s` into `s.splits` sub-steps via round-robin partitioning of discovered `@(test)` names.
expand_split_step :: proc(s: ^Step, target_os: Os) -> []^Step {
	tests := discover_tests(s.path, target_os)
	if len(tests) < 2 {
		one := make([]^Step, 1)
		one[0] = s
		return one
	}
	n := min(s.splits, len(tests))
	buckets := make([][dynamic]string, n, context.temp_allocator)
	for t, i in tests { append(&buckets[i % n], t) }
	out := make([]^Step, n)
	for b in 0 ..< n {
		sub := new(Step)
		sub^ = s^
		sub.name = fmt.aprintf("%s_%d", s.name, b + 1)
		sub.splits = 0
		defs := make([dynamic]string, 0, len(s.defines) + 1)
		for d in s.defines { append(&defs, d) }
		append(&defs, fmt.aprintf("ODIN_TEST_NAMES=%s", strings.join(buckets[b][:], ",", context.temp_allocator)))
		sub.defines = defs[:]
		out[b] = sub
	}
	return out
}

// The steps asked for, on this system, expanded, weight-sorted (longest first), and optionally sharded.
choose :: proc(o: ^Run_Options) -> []^Step {
	out: [dynamic]^Step
	for &s in STEPS {
		if s.path == "" { s.path = fmt.aprintf("tests/%s", s.name) }
		oses := s.oses == {} ? WINDOWS_ONLY : s.oses
		if o.check != "" {
			// (a check of another system: its tests and programs, compiled for it)
			target_os := strings.has_prefix(o.check, "windows") ? Os.Windows : Os.Linux
			if s.kind == .Check || target_os not_in oses { continue }
			if len(o.only) > 0 && !slice.contains(o.only[:], s.name) { continue }
			append(&out, &s)
			continue
		}
		if s.kind != .Test && THIS_OS == .Linux { continue }   // (what compiles for Linux is the Linux job's own check: tk ci)
		if THIS_OS not_in oses && !(THIS_OS == .Linux && s.offscreen) { continue }
		if on_vulkan(o) && s.not_vulkan && len(o.only) == 0 { continue }
		if s.cpu_stage && THIS_OS == .Windows && on_vulkan(o) { continue }   // (Windows' stage is Direct3D 12's)
		if s.splits > 1 && s.kind == .Test {
			base_selected := len(o.only) == 0 || slice.contains(o.only[:], s.name)
			for sub in expand_split_step(&s, THIS_OS) {
				if base_selected || slice.contains(o.only[:], sub.name) { append(&out, sub) }
			}
			continue
		}
		if len(o.only) > 0 && !slice.contains(o.only[:], s.name) { continue }
		append(&out, &s)
	}
	// Longest Processing Time (LPT) first: eliminates straggler tails and enables greedy balanced sharding.
	slice.sort_by(out[:], proc(a, b: ^Step) -> bool {
		wa, wb := step_weight(a), step_weight(b)
		if wa != wb { return wa > wb }
		return a.name < b.name
	})
	if o.shard_total <= 1 { return out[:] }
	loads := make([]int, o.shard_total, context.temp_allocator)
	sharded: [dynamic]^Step
	for s in out {
		best := 0
		for k in 1 ..< o.shard_total {
			if loads[k] < loads[best] { best = k }
		}
		loads[best] += step_weight(s)
		if best == o.shard_index - 1 { append(&sharded, s) }
	}
	if !o.list {
		fmt.printfln("shard %d/%d: %d steps (weight %d)", o.shard_index, o.shard_total, len(sharded), loads[o.shard_index - 1])
	}
	return sharded[:]
}

worker :: proc(p: ^Pool) {
	for {
		i := sync.atomic_add(&p.next, 1)
		if i >= len(p.steps) { return }
		s := p.steps[i]
		r := run_step(s, p.o)
		r.why = strings.clone(r.why)   // (the rest is this thread's temporary memory)
		p.results[i] = r
		sync.lock(&p.print)
		switch {
		case r.skipped != "": fmt.printfln("SKIP %-24s %s", s.name, r.skipped)
		case r.ok: fmt.printfln("PASS %-24s %6s s", s.name, fmt.tprintf("%.1f", r.seconds))
		case:
			fmt.printfln("FAIL %-24s %6s s  %s", s.name, fmt.tprintf("%.1f", r.seconds), r.why)
			print_tail(log_path(s))
		}
		sync.unlock(&p.print)
		free_all(context.temp_allocator)
	}
}

log_path :: proc(s: ^Step) -> string { return fmt.tprintf("%s/%s.log", LOG_DIR, s.name) }

missing_need :: proc(n: Need) -> string {
	file: string
	switch n {
	case .None: return ""
	case .Native_Lib: file = ODIN_OS == .Windows ? "build/native/gt_native.lib" : "build/native/libgt_native.a"
	case .Emoji: file = "build/emoji/NotoColorEmoji-COLRv1.ttf"
	case .Vt: file = ODIN_OS == .Windows ? "build/native/ghostty-vt-static.lib" : "build/native/libghostty-vt.a"
	}
	return os.exists(file) ? "" : fmt.tprintf("%s is not there: build it first", file)
}

run_step :: proc(s: ^Step, o: ^Run_Options) -> Result {
	began := time.tick_now()
	r := Result{step = s}
	need := s.need
	if s.text && ODIN_OS == .Linux && need == .None { need = .Native_Lib }
	if o.check != "" { need = .None }   // (a check links nothing)
	why := missing_need(need)
	// (a step of its own library that draws text links the native one too)
	if why == "" && need == .Vt && s.text && ODIN_OS == .Linux { why = missing_need(.Native_Lib) }
	if why != "" {
		r.why = why
	} else {
		carry_out(s, o, &r)
	}
	r.seconds = time.duration_seconds(time.tick_since(began))
	return r
}

carry_out :: proc(s: ^Step, o: ^Run_Options, r: ^Result) {
	log_file, err := os.open(log_path(s), os.O_WRONLY + os.O_CREATE + os.O_TRUNC + os.O_INHERITABLE)
	if err != nil { r.why = "cannot write its log"; return }
	defer os.close(log_file)

	cmd := make([dynamic]string, context.temp_allocator)
	vulkan := on_vulkan(o)
	exe := fmt.tprintf("%s/%s%s", BUILD_DIR, s.name, EXE_SUFFIX)
	here, _ := os.get_working_directory(context.temp_allocator)
	exe_path := fmt.tprintf("%s/%s", here, exe)
	if o.check != "" {
		append(&cmd, "odin", "check", s.path, "-vet", fmt.tprintf("-target:%s", o.check), gt_collection(here))
		// (odin check has no test mode, so ODIN_TEST is false: the hooks a test build turns on, turned on by name)
		if s.kind == .Test { append(&cmd, "-no-entry-point", "-ignore-unused-defineables", "-define:FONT_FAILURE_HOOKS=true", "-define:DRAW_FAILURE_HOOKS=true") }
		if s.one { append(&cmd, "-define:ODIN_TEST_THREADS=1") }
		for d in s.defines { append(&cmd, fmt.tprintf("-define:%s", d)) }
		for d in o.defines { append(&cmd, fmt.tprintf("-define:%s", d)) }
		if !run_to_log(cmd[:], log_file, 0, r) {
			if r.why == "" { r.why = "it does not compile" }
			return
		}
		r.ok = true
		return
	}
	switch s.kind {
	case .Test:
		append(&cmd, "odin", "build", s.path, "-build-mode:test", "-vet", "-debug", fmt.tprintf("-out:%s", exe))
		append(&cmd, "-define:ODIN_TEST_FANCY=false", "-define:ODIN_TEST_LOG_STATE_CHANGES=true")
		if s.one { append(&cmd, "-define:ODIN_TEST_THREADS=1") }
		when ODIN_OS == .Linux {
			if !s.one { append(&cmd, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true") }
			if s.text { append(&cmd, toolbox.LINUX_LINK_FLAG) }
		}
	case .Build:
		append(&cmd, "odin", "build", s.path, "-vet", fmt.tprintf("-out:%s", exe))
	case .Check:
		append(&cmd, "odin", "check", s.path, "-no-entry-point", "-vet", fmt.tprintf("-target:%s", s.target))
	}
	append(&cmd, gt_collection(here))
	for d in s.defines { append(&cmd, fmt.tprintf("-define:%s", d)) }
	for d in o.defines { append(&cmd, fmt.tprintf("-define:%s", d)) }
	if !run_to_log(cmd[:], log_file, 0, r) {
		if r.why == "" { r.why = "it does not compile" }
		return
	}
	if s.kind == .Test {
		// (a test package that installs gt:crash writes its reports there: a crash's stack then reaches the log, which
		// is all a CI run keeps)
		crash_dir := fmt.tprintf("%s/%s/%s", here, CRASH_DIR, s.name)
		_ = os.remove_all(crash_dir)
		_ = os.make_directory_all(crash_dir)
		env, _ := os.environ(context.temp_allocator)
		env_crash := make([dynamic]string, 0, len(env) + 1, context.temp_allocator)
		lvp := vulkan ? os.get_env("TOOLKIT_TEST_LAVAPIPE", context.temp_allocator) : ""
		for e in env {
			// (lavapipe replaces the driver files the environment names)
			if e == "" || (lvp != "" && (strings.has_prefix(e, "VK_DRIVER_FILES=") || strings.has_prefix(e, "VK_ICD_FILENAMES="))) { continue }
			append(&env_crash, e)
		}
		append(&env_crash, fmt.tprintf("%s=%s", CRASH_DIR_ENV, crash_dir))
		if vulkan { append(&env_crash, "TOOLKIT_VULKAN_VALIDATION=1") }
		if lvp != "" { append(&env_crash, fmt.tprintf("VK_DRIVER_FILES=%s", lvp), fmt.tprintf("VK_ICD_FILENAMES=%s", lvp)) }
		if !run_to_log({exe_path}, log_file, o.limit, r, env_crash[:]) {
			if r.why == "" { r.why = "a test failed" }
			reports_to_log(crash_dir, log_file)
			return
		}
		text, _ := os.read_entire_file(log_path(s), context.temp_allocator)
		if !strings.contains(string(text), "successful") { r.why = "it ended without saying that its tests passed"; return }
	}
	r.ok = true
}

// Runs a command, its output in the log. `limit`: seconds, 0 none. False: it failed; `r.why` when it says more than its exit code does.
run_to_log :: proc(cmd: []string, log: ^os.File, limit: int, r: ^Result, env: []string = nil) -> bool {
	p, err := os.process_start({command = cmd, stdout = log, stderr = log, env = env})
	if err != nil { r.why = fmt.tprintf("%s cannot start: %v", cmd[0], err); return false }
	began := time.tick_now()
	for {
		st, werr := os.process_wait(p, POLL_INTERVAL)
		if st.exited {
			if st.exit_code != 0 {
				// (0xC0000005 an access violation, 0xC000001D an assertion's trap that nothing caught, 0xC00000FD a stack overflow)
				r.why = fmt.tprintf("exit code 0x%08X", u32(st.exit_code))
				return false
			}
			return true
		}
		if werr != nil && werr != .Timeout { r.why = fmt.tprintf("waiting for it: %v", werr); return false }
		if limit > 0 && time.duration_seconds(time.tick_since(began)) > f64(limit) {
			_ = os.process_kill(p)
			_, _ = os.process_wait(p)
			r.why = fmt.tprintf("no end after %d s", limit)
			return false
		}
	}
}

// The crash reports a failed test package left, at the end of its log (the stack's symbols come last in a report, so
// the log's tail shows them).
reports_to_log :: proc(dir: string, log: ^os.File) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil { return }
	for e in entries {
		if e.type == .Directory || !strings.has_suffix(e.name, ".txt") { continue }
		data, rerr := os.read_entire_file(e.fullpath, context.temp_allocator)
		if rerr != nil { continue }
		fmt.fprintfln(log, "\n---- crash report %s ----", e.name)
		_, _ = os.write(log, data)
	}
}

// The end of a log: what failed, and for a hang which test it was in (ODIN_TEST_LOG_STATE_CHANGES).
print_tail :: proc(path: string) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return }
	lines := strings.split_lines(string(data), context.temp_allocator)
	report := -1
	for l, i in lines { if strings.has_prefix(l, "---- crash report") { report = i; break } }
	if report < 0 {
		// (a failed wait's words: on Windows its test ends as "Test timed out", far below them)
		first := max(len(lines) - FAILURE_LINES, 0)
		for l in lines[:first] { if strings.contains(l, "[ERROR]") { fmt.println(l) } }
		for l in lines[first:] { fmt.println(l) }
		return
	}
	// a crash: what the runtime said before it (an assertion's or a bounds check's words come before its trap), the
	// tests that had started, then the reports without their list of modules
	for l in lines[:report] {
		if strings.contains(l, "changed state to Running") || is_runtime_words(l) { fmt.println(l) }
	}
	for l in lines[report:] {
		if strings.has_prefix(l, "  0x") && (strings.contains(l, ".so") || strings.contains(l, ".dll") || strings.contains(l, ".exe")) { continue }
		fmt.println(l)
	}
}

// The words of Odin's runtime when it stops the process: an assertion, a bounds check, a panic, a bad free.
is_runtime_words :: proc(l: string) -> bool {
	for w in ([]string{"assertion", "Index ", "out of bounds", "panic", "Panic", "Invalid slice", "unreachable"}) {
		if strings.contains(l, w) { return true }
	}
	return false
}
