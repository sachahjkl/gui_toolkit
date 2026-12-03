// tk: the toolkit's tools that build, fetch and draw what the code needs, one program with a command each.
//   odin run tools/tk -- <command> [flags]        (or odin build tools/tk -out:build/tk.exe once, then build/tk <command>)
//
//   build_native [-features:text,mermaid,a11y,webp,pdf,filesearch,jpeg,vt] [-force]
//                                             the native library (native/gt, cargo) with the parts asked (none named: all of this
//                                             system's) -> build/native/gt_native.lib (libgt_native.a); nothing to do when
//                                             build/native/STAMP is the hash of its crates' sources, their Cargo.lock, the parts
//                                             and tools/tk/native.odin. webp: libwebp from its C sources, built into the program.
//                                             vt: libghostty-vt, a library of its own beside it (Zig, pinned Ghostty; native_vt.odin)
//   vt_package [-out:dir]                     libghostty-vt built with Zig, packed as gt-vt-<os>-x64 with VT_STAMP and .sha256
//   gen_vt [-check] [-headers:dir]            src/vt/vt_gen.odin from libghostty-vt's headers (build/vt/ghostty/include/ghostty/vt)
//   fetch_emoji [-dest:dir] [-unicode]        Noto Color Emoji COLR v1 (pinned by commit and SHA-256, its SVG table dropped) and OFL.txt
//                                             -> build/emoji; -unicode: also Unicode 18.0's emoji-test.txt and emoji-data.txt
//                                             -odin: the compiler whose vendor folder it is (default: odin on the PATH)
//   fetch_shokado [-dest:dir]                 Shokado, the shader compiler tools/shaders runs, its release for this system as pinned
//                                             -> build/shokado (the Nix shell has the flake's instead: SHOKADO_STD)
//   fetch_d3d12 [-dest:dir] [-check] [-debug] the Direct3D 12 runtime (Shader Model 6.9): the Agility SDK's D3D12Core.dll
//                                             (plus D3D12Core.dll.zlib that render embeds) -> <dest>/D3D12, WARP's d3d10warp.dll
//                                             -> <dest> (default build/); -debug: also d3d12SDKLayers.dll (development-only);
//                                             -check: only verifies
//   gen_lucide                                src/lucide/lucide.odin from lucide.ttf: a constant per icon, named after its glyph
//   gen_emoji_data [-data:file]               font/emoji_data.odin from Unicode's emoji-data.txt (default build/emoji/emoji-data.txt)
//   gen_js_unicode [-force]                   src/js/unicode/tables_generated.odin from the Unicode Character Database 17.0.0, each
//                                             file pinned by SHA-256 and cached in build/ucd (-force: downloaded again), through
//                                             tools/js_unicode_gen (js.odin)
//   plugin_api [-check]                       from the declarations of src/plugin_api/api.odin: plugin-api/gt.d.ts, the snapshot
//                                             of each level (plugin-api/level-<n>.d.ts), plugin-api/api.json (the site's explorer)
//                                             and docs/plugin-api.md; -check writes nothing and fails on a file that differs (ci)
//   skills [<out>] [-zip:file] [-check]       the agent skills of skills/ with the references their SKILL.md names, copied from
//                                             the repository (skills.odin): <out> an opencode HTTP catalog (index.json, the
//                                             toolkit's version), -zip their folders in a zip; -check writes nothing (ci)
//   js_test262 [-filter:text] [-stride:k] [-jobs:n]
//                                             test262 on gt:js: the suite and QuickJS-ng 0.17.0's test262.conf (toolbox.test262_fetch)
//                                             -> build/test262/run, tools/js_judge built with a 64 MiB main stack, its results
//                                             -> build/test262/jsrt_errors.txt and jsrt_table.md; not part of ci (a download, minutes)
//   make_icon -png:file -out:file             a multi-size .ico (PNG, 16 to 256 px) from the 512 px logo
//   make_logo [-out:file]                     draws the logo, 512 px (default .project/image.png)
//   ppm_diff a.ppm b.ppm [-tolerance:2]       two P6 PPM files (tools/render_probe): the largest and mean difference of a channel, and
//                                             how many pixels differ by more than the tolerance
//   crash_symbolize <report> <symbols>        a crash report (gt:crash) with the program's frames named: <symbols> is the build's
//                                             map (Windows, <exe stem>-<build>.map), a folder of maps, or the executable that
//                                             crashed (Linux, through addr2line); the report's text again, on standard output
//   emoji_board [-size:32] [-scale:1] [-step:37] [-font:ttf] [-out-dir:dir]
//                                             the COLR interpreter against a headless Edge on the same font (tools/colrboard): every
//                                             step-th emoji of emoji-test.txt and a few hard ones -> <out-dir>/side.png and the numbers
//   build [example] [-debug]                 an example (default fidget) -> build/<example>[.exe], optimized or with debug
//                                             information; Windows: no console, its .rc; Linux: the native text backend first
//   file_picker_package [-out:dir]            gt-file-picker (apps/file-picker) packed for this system (file_picker_package.odin):
//                                             <dir>/gt-file-picker-windows-x64.zip, or gt-file-picker-linux-x64.tar.gz with the
//                                             portal's files and the binary's interpreter set to the system's (default build/release)
//   demos [-out:dir]                          Windows: the demo examples (demos.odin) built as build builds them, each alone in
//                                             <dir>/<example>-windows-x64.zip (default build/demos), gt-runtime's zip and
//                                             gt-skills.zip (skills.odin): what the Release workflow attaches
//   ci                                        what the CI checks on this system: odin check of every package and tool (gt:js's also for
//                                             freestanding_wasm32), the examples, the tests (tools/run_tests); every step runs, then the
//                                             failures are said
//   desktop_tests [x11|randr|wayland]       Linux: the backends against real servers on a virtual desktop nobody sees (Xvfb and
//                                             openbox, Xorg's dummy driver with two monitors, headless sway): tests/linux_desktop,
//                                             under Vulkan's validation layer
//   site_build <site> <out>                   the site as published: site_changelog, the plugin API's explorer (<out>/plugins/api/ from
//                                             plugin-api/api.json, which must be there and valid), the skills' catalog (<out>/skills/),
//                                             site_meta, site_docs into <out>, its
//                                             pictures in WebP (cwebp), then its links (site.odin)
//   site_changelog <site> <out>               a copy of <site> with the history from CHANGELOG.md and the classic pages (src/site)
//   site_meta <site> <out>                    what each page says when shared, the feed, the sitemap, the files around the pages
//   site_docs <site> <out>                    every docs/*.md as <out>/docs/<name>/index.html with src/site's menu, search and contents,
//                                             docs/_nav.txt the menu (site_docs.odin); <site>/index.html gives the header and script
//   site_card                                 draws site/img/card.png in a local Chromium, once, by hand
//   site_check [--site folder] [--shot file.png] [--browser program]
//                                             the site's pages in Chrome or Edge with no window, served on 127.0.0.1
//   cdp [--port 9222] <command> [args] [, <command> [args]]...
//                                             drives a toolkit window over the DevTools protocol: tree, find, click, key, type, shot,
//                                             idle, wait-for, record, play, timelines... (cdp.odin lists them)
//   screenshots [-build] [-only:a,b] [-width:1400]
//                                             docs/screenshots/*.png and site/img from the examples, their own frames (shots.odin)
//   theme_shots [-build] [-out:dir] [-page:Find] [-find:the] [-only:a,b]
//                                             examples/whatsnew in every named palette, no window -> build/theme_shots
//   timeline_test [-exe:file] [-out:dir] [-port:n] (0: a free one)
//                                             the timelines of src/cdp against examples/whatsnew --headless over a real socket
//   i18n <language> [-check]                  src/i18n/lang/<language>.txt from the tr calls of src (docs/i18n.md)
//   doc_check [--root folder] [--extra folder]...
//                                             the files, flags and names the documentation cites exist (doc_check.odin)
//   release <patch|minor|major|x.y.z> [-summary:text] [-no-push]
//                                             publishes a version, on Windows or Linux, from any clean checkout (release.odin,
//                                             CONTRIBUTING.md): the next number after the last tag, the CHANGELOG section, the
//                                             version, the commit, the tag, master and the tag pushed at once, the GitHub release
// A relative path given is the working directory's; the defaults are in the toolkit's checkout (two folders above this file), from
// wherever tk runs, except emoji_board's, which runs in the checkout. Every download is checked against its SHA-256 before it is used.
// Exit code 0 when the work is done, 1 when it failed, 2 for a command line it does not understand. tests/tk calls the procedures below.
package tk

import cli "../../src/cli"

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import toolbox "../../src/toolbox"

COMMANDS := []toolbox.Command {
	{name = "build_native", usage = "[-features:text,mermaid,a11y,webp,pdf,filesearch,jpeg,vt] [-profile:release|ci] [-fallback-profile:ci] [-force]: the native library (native/gt) via GT_NATIVE_PREBUILT, local STAMP, GitHub Release archive, or cargo -> build/native; vt: libghostty-vt beside it the same way, or with Zig", checked = true, flags = {"features:", "profile:", "fallback-profile:", "force"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_build_native(args)) }},
	{name = "native_package", usage = "[-out:dir] [-pack-only]: packs gt-native-<os>-x64 archive (library + source STAMP) and .sha256 for GitHub Releases", checked = true, flags = {"out:", "pack-only"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_native_package(args)) }},
	{name = "vt_package", usage = "[-out:dir]: builds libghostty-vt with Zig and packs gt-vt-<os>-x64 archive (library + VT_STAMP) and .sha256 for GitHub Releases", checked = true, flags = {"out:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_vt_package(args)) }},
	{name = "gen_vt", usage = "[-check] [-headers:dir]: src/vt/vt_gen.odin from the headers of the libghostty-vt build/vt holds; -check: fails when the file differs", checked = true, flags = {"check", "headers:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_gen_vt(args)) }},
	{name = "fetch_emoji", usage = "[-dest:dir] [-unicode]: Noto Color Emoji COLR v1 and OFL.txt -> build/emoji; -unicode: Unicode's emoji files too", checked = true, flags = {"dest:", "unicode"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_fetch_emoji(args)) }},
	{name = "fetch_shokado", usage = "[-dest:dir]: Shokado, the shader compiler, its release for this system as pinned -> build/shokado", checked = true, flags = {"dest:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(fetch_shokado(toolbox.flag_value(args, "dest", join({toolkit_root(), SHOKADO_DEST})))) }},
	{name = "fetch_d3d12", usage = "[-dest:dir] [-check] [-debug]: the Agility SDK (-> <dest>/D3D12) and WARP (-> <dest>) as pinned, default build/; -debug: also d3d12SDKLayers.dll; -check: only checks", checked = true, flags = {"dest:", "check", "debug"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(fetch_d3d12(toolbox.flag_value(args, "dest", join({toolkit_root(), "build"})), toolbox.has_flag(args, "check"), toolbox.has_flag(args, "debug"))) }},
	{name = "gen_emoji_data", usage = "[-data:file]: font/emoji_data.odin from Unicode's emoji-data.txt", checked = true, flags = {"data:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_gen_emoji_data(args)) }},
	{name = "make_icon", usage = "-png:file -out:file: a multi-size .ico (PNG, 16 to 256 px) from the 512 px logo", checked = true, flags = {"png:", "out:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_make_icon(args)) }},
	{name = "make_logo", usage = "[-out:file]: draws the logo, 512 px (default .project/image.png)", checked = true, flags = {"out:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_make_logo(args)) }},
	{name = "ppm_diff", usage = "a.ppm b.ppm [-tolerance:2]: the largest and mean difference of two P6 PPM files, the pixels over the tolerance", checked = true, flags = {"tolerance:"}, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_ppm_diff(args)) }},
	{name = "emoji_board", usage = "[-size:32] [-scale:1] [-step:37] [-font:ttf] [-out-dir:dir]: the COLR interpreter against a headless Edge", checked = true, flags = {"size:", "scale:", "step:", "font:", "out-dir:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_emoji_board(args)) }},
	{name = "crash_symbolize", usage = "<report> <symbols>: a crash report with the program's frames named (a map, a folder of maps, or the executable)", checked = true, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_crash_symbolize(args)) }},
	{name = "gen_lucide", usage = ": src/lucide/lucide.odin from lucide.ttf, a constant per icon", checked = true, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_gen_lucide(args)) }},
	{name = "gen_js_unicode", usage = "[-force]: src/js/unicode/tables_generated.odin from the pinned Unicode Character Database (tools/js_unicode_gen)", checked = true, flags = {"force"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_gen_js_unicode(args)) }},
	{name = "plugin_api", usage = "[-check]: plugin-api/gt.d.ts, its levels, api.json and docs/plugin-api.md from src/plugin_api/api.odin (-check: compares only)", checked = true, flags = {"check"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_plugin_api(args)) }},
	{name = "skills", usage = "[<out>] [-zip:file] [-check]: the agent skills of skills/ and their references, as an opencode catalog in <out>, a zip, or checked only", checked = true, flags = {"zip:", "check"}, positionals = -1, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_skills(args)) }},
	{name = "js_test262", usage = "[-filter:text] [-stride:k] [-jobs:n]: test262 on gt:js with the native judge (tools/js_judge) -> build/test262", checked = true, flags = {"filter:", "stride:", "jobs:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_js_test262(args)) }},
	{name = "release", usage = "<patch|minor|major|x.y.z> [-summary:text] [-no-push]: publishes a version of the toolkit (release.odin)", checked = true, flags = {"summary:", "no-push"}, positionals = 1, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_release(args)) }},
	{name = "build", usage = "[example] [-debug] [-fast]: an example (default fidget) -> build/<example>, optimized (-o:speed), fast (-o:minimal), or with debug information", checked = true, flags = {"debug", "fast"}, positionals = -1, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_build(args)) }},
	{name = "demos", usage = "[-out:dir]: Windows: the demo examples, each in <dir>/<example>-windows-x64.zip (default build/demos)", checked = true, flags = {"out:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_demos(args)) }},
	{name = "file_picker_package", usage = "[-out:dir]: gt-file-picker packed for this system: gt-file-picker-windows-x64.zip or gt-file-picker-linux-x64.tar.gz (default build/release)", checked = true, flags = {"out:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_file_picker_package(args)) }},
	{name = "site_docs", usage = "<site> <out>: every docs/*.md as a page of <out>/docs, docs/_nav.txt the menu", checked = true, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_docs(args)) }},
	{name = "site_build", usage = "<site> <out>: the site as published (site_changelog, the plugin API's explorer, site_meta, site_docs), then its links", checked = true, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_build(args)) }},
	{name = "site_changelog", usage = "<site> <out>: a copy of <site> with the history from CHANGELOG.md and the classic pages", checked = true, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_changelog(args)) }},
	{name = "site_meta", usage = "<site> <out>: what each page says when shared, the feed, the sitemap, the files around the pages", checked = true, positionals = 2, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_meta(args)) }},
	{name = "site_card", usage = ": draws site/img/card.png in a local Chromium, once, by hand", checked = true, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_card(args)) }},
	{name = "site_check", usage = "[--site folder] [--shot file.png] [--browser program]: the site's pages in Chrome or Edge with no window", run = proc(args: []string) -> cli.Exit { return toolbox.done(run_site_check(args)) }},
	{name = "cdp", usage = "[--port 9222] <command> [args] [, <command> [args]]...: drives a toolkit window over the DevTools protocol (cdp.odin)", run = proc(args: []string) -> cli.Exit { return toolbox.done(run_cdp(args)) }},
	{name = "screenshots", usage = "[-build] [-only:a,b] [-width:1400]: docs/screenshots and site/img from the examples, their own frames", checked = true, flags = {"build", "only:", "width:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_screenshots(args)) }},
	{name = "theme_shots", usage = "[-build] [-out:dir] [-page:Find] [-find:the] [-only:a,b]: examples/whatsnew in every named palette", checked = true, flags = {"build", "out:", "page:", "find:", "only:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_theme_shots(args)) }},
	{name = "finish_shots", usage = "[-build] [-out:dir] [-page:0] [-theme:0]: fidget's page in every finish", checked = true, flags = {"build", "out:", "page:", "theme:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_finish_shots(args)) }},
	{name = "film", usage = "[name...] [-out:dir] [-list]: the toolkit's films (tools/film), the showcase driven as a person uses it -> build/films/<name>.mp4", run = proc(args: []string) -> cli.Exit { return toolbox.done(run_film(args)) }},
	{name = "timeline_test", usage = "[-exe:file] [-out:dir] [-port:n] (0: a free one): the timelines of src/cdp against examples/whatsnew --headless", checked = true, flags = {"exe:", "out:", "port:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_timeline_test(args)) }},
	{name = "doc_check", usage = "[--root folder] [--extra folder]...: the files, flags and names the documentation cites exist", run = proc(args: []string) -> cli.Exit { return toolbox.done(run_doc_check(args)) }},
	{name = "ci", usage = "[-checks] [-no-cross-checks] [-examples] [-jobs:n]: what the CI checks on this system: odin check of every package, the examples, the tests (-checks skips local test execution; -no-cross-checks skips run_tests -check:*; -examples builds CI examples only)", checked = true, flags = {"checks", "no-cross-checks", "examples", "jobs:"}, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_ci(args)) }},
	{name = "desktop_tests", usage = "[x11|randr|wayland]: Linux: the backends against real servers on a virtual desktop nobody sees", checked = true, positionals = -1, run = proc(args: []string) -> cli.Exit { return toolbox.done(run_desktop_tests(args)) }},
	{name = "render_bench", usage = "[-only:a,b] [-scale:1|2|both] [-frames:N] [-gpu]: headless render timings, instance counts and upload bytes on showcase and synthetic scenes at 1x and 2x", run = proc(args: []string) -> cli.Exit { return toolbox.done(run_render_bench(args)) }},
}

// (each command's work says why it fails; done turns that into the exit code and says it as "tk <command>: why")
main :: proc() {
	commands := make([dynamic]toolbox.Command)
	append(&commands, ..COMMANDS[:])
	// (the toolkit's own texts: src/i18n/lang, embedded in every program by i18n.TOOLKIT_CATALOGS)
	append(&commands, toolbox.i18n_command({dirs = {"src"}, folder = "src/i18n/lang"}))
	toolbox.tool_main("tk", commands[:])
}

// The toolkit's checkout: two folders above this file.
toolkit_root :: proc() -> string {
	return join({#directory, "..", ".."})
}

join :: proc(parts: []string) -> string {
	p, _ := filepath.join(parts, context.temp_allocator)
	return p
}

read_text :: proc(path: string) -> (string, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	return string(data), err == nil
}

// Unpacks a zip archive into `dir`: the whole archive, or the `members` named (paths in the archive).
unzip :: proc(zip, dir: string, members: ..string) -> bool {
	cmd := make([dynamic]string, context.temp_allocator)
	when ODIN_OS == .Windows {
		append(&cmd, toolbox.system_program("tar"), "-xf", zip, "-C", dir)   // (bsdtar, which reads zip archives)
	} else {
		append(&cmd, "unzip", "-qo", zip, "-d", dir)
	}
	append(&cmd, ..members)
	return toolbox.run(cmd[:])
}

// The first file named `name` under `dir` (a folder named `within` on its path when that is not "").
find_file :: proc(dir, name, within: string) -> string {
	w := os.walker_create_path(dir)
	defer os.walker_destroy(&w)
	for fi in os.walker_walk(&w) {
		if fi.type == .Directory || !strings.equal_fold(fi.name, name) { continue }
		path, _ := strings.replace_all(fi.fullpath, "\\", "/", context.temp_allocator)
		if within != "" && !strings.contains(path, fmt.tprintf("/%s/", within)) { continue }
		return strings.clone(fi.fullpath, context.temp_allocator)
	}
	return ""
}

// The Rust parts with cargo (build_native_lib), then the part vt with Zig (build_vt_lib): two static libraries.
run_build_native :: proc(args: []string) -> string {
	features, why := native_features(toolbox.flag_value(args, "features", NATIVE_DEFAULT))
	if why != "" { return why }
	force := toolbox.has_flag(args, "force")
	rust := features
	vt := len(features) > 0 && features[len(features) - 1] == VT_PART   // (native_features puts it last)
	if vt { rust = features[:len(features) - 1] }
	if len(rust) > 0 {
		if w := build_native_lib(toolkit_root(), rust, force, toolbox.flag_value(args, "profile"), toolbox.flag_value(args, "fallback-profile")); w != "" { return w }
	}
	if vt { return build_vt_lib(toolkit_root(), force) }
	return ""
}

run_fetch_emoji :: proc(args: []string) -> string {
	return fetch_emoji({dest = toolbox.flag_value(args, "dest", join({toolkit_root(), EMOJI_DEST})), unicode = toolbox.has_flag(args, "unicode")})
}

run_gen_emoji_data :: proc(args: []string) -> string {
	root := toolkit_root()
	return gen_emoji_data(root, toolbox.flag_value(args, "data", join({root, EMOJI_DEST, "emoji-data.txt"})))
}

run_make_icon :: proc(args: []string) -> string {
	png, out := toolbox.flag_value(args, "png"), toolbox.flag_value(args, "out")
	if png == "" || out == "" { return "-png:<logo.png> and -out:<icon.ico> are both needed" }
	return make_icon(png, out)
}

run_make_logo :: proc(args: []string) -> string {
	return make_logo(toolbox.flag_value(args, "out", join({toolkit_root(), LOGO_DEFAULT_OUT})))
}

run_ppm_diff :: proc(args: []string) -> string {
	tolerance, why := toolbox.int_flag(args, "tolerance", PPM_TOLERANCE)
	if why != "" { return why }
	d: Ppm_Diff
	d, why = ppm_diff_files(toolbox.plain_args(args)[0], toolbox.plain_args(args)[1], tolerance)
	if why != "" { return why }
	fmt.printfln("%dx%d: max %d, mean %.3f, pixels over %d: %d", d.w, d.h, d.max, d.mean, tolerance, d.over)
	return ""
}

run_emoji_board :: proc(args: []string) -> string {
	o := Board_Options{font = toolbox.flag_value(args, "font"), out_dir = toolbox.flag_value(args, "out-dir")}
	why: string
	if o.size, why = toolbox.int_flag(args, "size", BOARD_SIZE); why != "" { return why }
	if o.scale, why = toolbox.f64_flag(args, "scale", BOARD_SCALE); why != "" { return why }
	if o.step, why = toolbox.int_flag(args, "step", BOARD_STEP); why != "" { return why }
	if o.step < 1 { return "-step: at least 1" }
	return emoji_board(toolkit_root(), o)
}
