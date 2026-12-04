// tools/tk in process: its command line, ppm_diff on two small pictures, the font with a table dropped, the stamps that make a second
// build nothing, font/emoji_data.odin from a small emoji-data.txt, the
// board's list and cells, and the logo and the icon (drawn by the paint package).
//   odin test tests/tk -collection:gt=src -vet
package tk_test

import cli "gt:cli"

import "core:encoding/endian"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import tk "../../tools/tk"
import "gt:testkit"
import archive "gt:archive"
import toolbox "gt:toolbox"

@(private = "file") PNG_SIGNATURE :: "\x89PNG\r\n\x1a\n"
@(private = "file") PNG_WIDTH_AT :: 16   // in IHDR, after the signature and the chunk's length and type

@(private = "file") write :: proc(path: string, data: []byte) { _ = os.write_entire_file(path, data) }
@(private = "file") read :: proc(path: string) -> []byte { d, _ := os.read_entire_file(path, context.temp_allocator); return d }

// tk's commands, on the toolbox's dispatcher: each line read against the command's flags and plain arguments.
@(test)
the_command_line :: proc(t: ^testing.T) {
	line := proc(args: []string) -> string {
		c, found := toolbox.command_find(tk.COMMANDS, args[0])
		if !found { return "no such command" }
		return toolbox.args_check(c, args[1:])
	}
	testing.expect_value(t, line({"fetch_emoji", "-dest:build/x", "-unicode"}), "")
	testing.expect_value(t, line({"ppm_diff", "a.ppm", "b.ppm", "-tolerance:5"}), "")
	testing.expect_value(t, line({"fetch_shokado", "-dest:build/x"}), "")
	testing.expect_value(t, line({"fetch_d3d12", "-dest:build/x", "-check"}), "")
	testing.expect_value(t, line({"fetch_d3d12", "-dest:build/x", "-check", "-debug"}), "")
	testing.expect_value(t, line({"build_native", "-profile:ci", "-force"}), "")
	testing.expect_value(t, line({"build_native", "-features:text,mermaid", "-fallback-profile:ci"}), "")
	testing.expect_value(t, line({"native_package", "-out:build/release", "-pack-only"}), "")
	testing.expect_value(t, line({"build", "hello", "-fast"}), "")
	testing.expect_value(t, line({"ci", "-checks", "-jobs:4"}), "")
	testing.expect_value(t, line({"ci", "-examples"}), "")
	testing.expect_value(t, line({"crash_symbolize", "crash-20261113-170300-1.txt", "build/x-5F00000012345.map"}), "")
	testing.expect(t, line({"crash_symbolize", "crash-20261113-170300-1.txt"}) != "", "a report and its symbols")
	testing.expect_value(t, line({"demos", "-out:build/demos"}), "")
	testing.expect(t, line({"demos", "fidget"}) != "", "demos builds them all, it takes no example")
	refused := [][]string{
		{"fetch_fonts"},                       // no such command
		{"fetch_emoji", "-Unicode"},           // the flags are the lower case ones
		{"fetch_emoji", "-unicode:yes"},       // a switch takes no value
		{"fetch_emoji", "-dest"},              // ... and a value flag needs its colon
		{"ppm_diff", "a.ppm"},                 // two pictures
	}
	for r in refused { testing.expectf(t, line(r) != "", "%v is refused", r) }
	testing.expect_value(t, toolbox.dispatch("tk", tk.COMMANDS, {"fetch_fonts"}), cli.Exit.Usage)
	testing.expect_value(t, toolbox.dispatch("tk", tk.COMMANDS, {"ppm_diff", "a.ppm"}), cli.Exit.Usage)
	seen := make(map[string]bool, context.temp_allocator)
	for c in tk.COMMANDS {
		testing.expectf(t, c.name not_in seen, "%s twice", c.name)
		testing.expectf(t, c.usage != "" && (c.run != nil || c.run_with != nil), "%s says what it does", c.name)
		seen[c.name] = true
	}
}

// A demo renamed or removed from examples/ fails here, not in the Release workflow after the release is out.
@(test)
every_demo_is_an_example :: proc(t: ^testing.T) {
	examples, demos := tk.EXAMPLES, tk.DEMOS
	for d in demos { testing.expectf(t, slice.contains(examples[:], d), "the demo %s is not in tk.EXAMPLES", d) }
}

@(private = "file")
ppm :: proc(w, h: int, pixels: []byte) -> []byte {
	head := fmt.tprintf("P6\n%d %d\n255\n", w, h)
	out := make([dynamic]byte, context.temp_allocator)
	append(&out, ..transmute([]byte)head)
	append(&out, ..pixels)
	return out[:]
}

@(test)
ppm_diff_of_two_pictures :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-ppm")
	a, b := fmt.tprintf("%s/a.ppm", dir), fmt.tprintf("%s/b.ppm", dir)
	// 2x1: the first pixel differs by 1, 0, 3 (worst 3), the second by 10, 0, 0 (worst 10)
	write(a, ppm(2, 1, {10, 20, 30, 100, 100, 100}))
	write(b, ppm(2, 1, {11, 20, 27, 110, 100, 100}))
	d, why := tk.ppm_diff_files(a, b, 2)
	testing.expect_value(t, why, "")
	testing.expect_value(t, d.w, 2)
	testing.expect_value(t, d.h, 1)
	testing.expect_value(t, d.max, 10)
	testing.expect_value(t, d.mean, 14.0 / 6.0)
	testing.expect_value(t, d.over, 2)
	d, _ = tk.ppm_diff_files(a, b, 3)
	testing.expect_value(t, d.over, 1)

	c := fmt.tprintf("%s/c.ppm", dir)
	write(c, ppm(1, 2, {0, 0, 0, 0, 0, 0}))
	_, why = tk.ppm_diff_files(a, c, 2)
	testing.expect_value(t, why, "sizes differ: 2x1 vs 1x2")
	write(c, transmute([]byte)string("P6\n4 4\n255\n\x00"))
	_, why = tk.ppm_diff_files(a, c, 2)
	testing.expect(t, strings.contains(why, "not a P6 PPM"), "a picture cut short is refused")
}

// A font of three tables: `abcd` (3 bytes), `SVG ` (5) and `head` (54, its checkSumAdjustment not yet right).
@(private = "file")
three_table_font :: proc() -> []byte {
	tags := [3]string{"abcd", "SVG ", "head"}
	sizes := [3]int{3, 5, 54}
	font := make([dynamic]byte, 12 + 16 * 3, context.temp_allocator)
	endian.put_u32(font[0:], .Big, 0x00010000)
	endian.put_u16(font[4:], .Big, 3)
	for tag, i in tags {
		r := font[12 + 16 * i:]
		copy(r, tag)
		endian.put_u32(r[4:], .Big, u32(0x1000 + i))   // a checksum, copied as it is
		endian.put_u32(r[8:], .Big, u32(len(font)))
		endian.put_u32(r[12:], .Big, u32(sizes[i]))
		for k in 0 ..< sizes[i] { append(&font, u8(i * 16 + k)) }
		for len(font) % 4 != 0 { append(&font, 0) }
	}
	return font[:]
}

@(test)
a_font_without_its_svg_table :: proc(t: ^testing.T) {
	src := three_table_font()
	out, why := tk.strip_table(src, "SVG ", context.temp_allocator)
	testing.expect_value(t, why, "")
	be16 :: proc(b: []byte, o: int) -> int { v, _ := endian.get_u16(b[o:], .Big); return int(v) }
	be32 :: proc(b: []byte, o: int) -> int { v, _ := endian.get_u32(b[o:], .Big); return int(v) }
	testing.expect_value(t, be16(out, 4), 2)    // numTables
	testing.expect_value(t, be16(out, 6), 32)   // searchRange: the largest power of 2 <= 2, times 16
	testing.expect_value(t, be16(out, 8), 1)    // entrySelector
	testing.expect_value(t, be16(out, 10), 0)   // rangeShift
	testing.expect_value(t, string(out[12:16]), "abcd")
	testing.expect_value(t, string(out[28:32]), "head")
	testing.expect_value(t, be32(out, 12 + 4), 0x1000)
	testing.expect_value(t, be32(out, 12 + 8), 44)        // right after the directory of two
	testing.expect_value(t, be32(out, 28 + 8), 48)        // 3 bytes padded to 4
	testing.expect_value(t, len(out), 44 + 4 + 56)
	testing.expect(t, slice.equal(out[44:47], []byte{0, 1, 2}), "abcd copied byte for byte")
	testing.expect_value(t, out[48], u8(32))             // head's first byte, as it was
	testing.expect_value(t, tk.sfnt_sum(out), u32(tk.SFNT_CHECKSUM_MAGIC))   // what head.checkSumAdjustment is for

	_, why = tk.strip_table(out, "SVG ", context.temp_allocator)
	testing.expect_value(t, why, "no SVG  table in the source font")
	_, why = tk.strip_table(src[:20], "SVG ", context.temp_allocator)
	testing.expect(t, why != "", "a directory cut short is refused")
}

// The Direct3D 12 runtime of fetch_d3d12: versions with Shader Model 6.9 (the DXIL Shokado writes), and a folder is the pinned
// runtime only with every file in its place and with its SHA-256.
@(test)
the_d3d12_runtime :: proc(t: ^testing.T) {
	testing.expect(t, tk.AGILITY_SDK_VERSION >= tk.AGILITY_MIN_SDK_VERSION, "Agility SDK 1.619 or later: Shader Model 6.9")
	testing.expect(t, strings.has_prefix(tk.AGILITY_VERSION, fmt.tprintf("1.%d.", tk.AGILITY_SDK_VERSION)), "D3D12SDKVersion is the package's minor version")
	testing.expect(t, tk.version_at_least(tk.WARP_VERSION, tk.WARP_MIN_VERSION), "WARP 1.0.18 or later: Shader Model 6.9")
	testing.expect(t, tk.version_at_least("1.0.18", "1.0.18") && tk.version_at_least("1.1", "1.0.23") && !tk.version_at_least("1.0.9", "1.0.18"))
	for f in tk.AGILITY_FILES {
		testing.expectf(t, strings.contains(tk.AGILITY_NUPKG.name, tk.AGILITY_VERSION) && len(f.sha256) == 64, "%s pinned", f.name)
		testing.expect(t, f.name != "d3d12SDKLayers.dll", "debug layer is excluded from retail AGILITY_FILES")
	}
	for f in tk.AGILITY_DEBUG_FILES { testing.expectf(t, len(f.sha256) == 64, "%s pinned", f.name) }
	for f in tk.WARP_FILES { testing.expectf(t, strings.contains(tk.WARP_NUPKG.name, tk.WARP_VERSION) && len(f.sha256) == 64, "%s pinned", f.name) }

	dir := testkit.temp_folder(t, "tk-d3d12")
	why := tk.d3d12_runtime_check(dir)
	testing.expectf(t, strings.contains(why, "D3D12Core.dll is missing"), "an empty folder: %s", why)
	_ = os.make_directory_all(fmt.tprintf("%s/D3D12", dir))
	for f in tk.AGILITY_FILES { write(fmt.tprintf("%s/D3D12/%s", dir, f.name), transmute([]byte)f.name) }
	why = tk.d3d12_runtime_check(dir)
	testing.expectf(t, strings.contains(why, "D3D12Core.dll is not the pinned one"), "another file of that name: %s", why)
	testing.expect(t, tk.fetch_d3d12(dir, check = true) != "", "-check downloads nothing and says why")
	testing.expect(t, tk.fetch_d3d12(dir, check = true, debug = true) != "", "-check -debug downloads nothing and says why")
}

// Shokado lookup via SHOKADO_STD checks std.sbc exists, resolves <std_dir>/../../bin before PATH, ignores directories and
// non-executable files on PATH, and restores +x in files_as_pinned on Unix.
@(test)
shokado_lookup_and_permissions :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-shokado")
	share := fmt.tprintf("%s/share/shokado", dir)
	bin := fmt.tprintf("%s/bin", dir)
	fake_path := fmt.tprintf("%s/fake_path", dir)
	_ = os.make_directory_all(share)
	_ = os.make_directory_all(bin)
	_ = os.make_directory_all(fmt.tprintf("%s/bto-c%s", fake_path, tk.SHOKADO_EXE))   // directory on PATH must be ignored
	write(fmt.tprintf("%s/VERSION", share), transmute([]byte)string(tk.SHOKADO_VERSION))
	std := fmt.tprintf("%s/std.sbc", share)

	// Missing std.sbc must be rejected even if VERSION exists.
	_, why := tk.shokado_from_std(std, fake_path)
	testing.expect(t, why != "", "missing std.sbc is refused")

	// Present std.sbc with only a directory named bto-c on PATH must still fail.
	write(std, transmute([]byte)string("std"))
	_, why_dir := tk.shokado_from_std(std, fake_path)
	testing.expect(t, why_dir != "", "a directory named bto-c on PATH is ignored")

	// With sibling bin/ tools present alongside another PATH entry, sibling bin/ wins.
	other_path := fmt.tprintf("%s/other_path", dir)
	_ = os.make_directory_all(other_path)
	for name in ([3]string{"bto-c", "skd-link", "skd-llc"}) {
		for folder in ([2]string{bin, other_path}) {
			p := fmt.tprintf("%s/%s%s", folder, name, tk.SHOKADO_EXE)
			write(p, transmute([]byte)string("bin"))
			when ODIN_OS != .Windows { _ = os.chmod(p, tk.SHOKADO_TOOL_MODE) }
		}
	}
	found, why2 := tk.shokado_from_std(std, other_path)
	testing.expect_value(t, why2, "")
	got_bin, _ := filepath.clean(filepath.dir(found.compiler), context.temp_allocator)
	want_bin, _ := filepath.clean(bin, context.temp_allocator)
	testing.expect(t, got_bin == want_bin, fmt.tprintf("expected sibling bin %s, got %s", want_bin, found.compiler))
	testing.expect_value(t, found.std, std)

	// On Unix, files_as_pinned restores +x if a cached tool binary lost execute bits.
	when ODIN_OS != .Windows {
		cached := fmt.tprintf("%s/cached", dir)
		_ = os.make_directory_all(cached)
		tool := fmt.tprintf("%s/bto-c", cached)
		write(tool, transmute([]byte)string("tool-bytes"))
		_ = os.chmod(tool, {.Read_User, .Write_User})
		sum := toolbox.sha256_hex(transmute([]byte)string("tool-bytes"))
		pinned := [1]tk.Pinned{{name = "bto-c", sha256 = sum}}
		testing.expect(t, tk.files_as_pinned(cached, pinned[:]), "files_as_pinned restores missing +x")
		fi, serr := os.stat(tool, context.temp_allocator)
		testing.expect(t, serr == nil && .Execute_User in fi.mode, "bto-c is executable after files_as_pinned")
	}
}

@(test)
the_stamps_of_the_builds :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-stamp")
	crate := fmt.tprintf("%s/crate", dir)
	_ = os.make_directory_all(fmt.tprintf("%s/src/deep", crate))
	files := []string{"Cargo.toml", "Cargo.lock", "src/lib.rs", "src/deep/more.rs", "src/main.rs"}
	for f in files { write(fmt.tprintf("%s/%s", crate, f), transmute([]byte)f) }
	steps := fmt.tprintf("%s/steps.odin", dir)
	write(steps, transmute([]byte)string("steps"))

	first, ok := tk.rust_stamp({crate}, steps)
	testing.expect(t, ok)
	again, _ := tk.rust_stamp({crate}, steps)
	testing.expect_value(t, again, first)
	lib, stamp := fmt.tprintf("%s/x.lib", dir), fmt.tprintf("%s/STAMP", dir)
	testing.expect(t, !toolbox.stamp_holds(lib, stamp, first), "nothing built yet")
	write(lib, {1})
	write(stamp, transmute([]byte)first)
	testing.expect(t, toolbox.stamp_holds(lib, stamp, first), "built: the second build does nothing")
	write(fmt.tprintf("%s/src/deep/more.rs", crate), transmute([]byte)string("changed"))
	changed, _ := tk.rust_stamp({crate}, steps)
	testing.expect(t, changed != first, "a source changed: built again")
	write(steps, transmute([]byte)string("other steps"))
	moved, _ := tk.rust_stamp({crate}, steps)
	testing.expect(t, moved != changed, "the build steps changed: built again")

	// a stamp PowerShell's Set-Content wrote ends with a line end
	write(stamp, transmute([]byte)fmt.tprintf("%s\r\n", moved))
	testing.expect(t, toolbox.stamp_holds(lib, stamp, moved))

	// empty steps path hashes only the crate sources (matches flake.nix packages.native STAMP)
	src_only, src_ok := tk.rust_stamp({crate}, "", "text")
	testing.expect(t, src_ok && len(src_only) == 64 && src_only != moved)

	// archive_symbol_members finds exact symbol definitions across Windows drive-letter and Unix paths
	nm_sample := "D:\\a\\gui_toolkit\\build\\native\\gt_native.lib:panic_unwind-abc.rcgu.o:0000000000000000 T rust_eh_personality\n" +
		"D:\\a\\gui_toolkit\\build\\native\\gt_native.lib:compiler_builtins-123.rcgu.o:0000000000000000 V DW.ref.rust_eh_personality\n" +
		"D:\\a\\gui_toolkit\\build\\native\\gt_native.lib:panic_unwind-abc.rcgu.o:0000000000000010 T rust_eh_personality\n" +
		"build/native/libgt_native.a:gt_native-xyz.rcgu.o:0000000000000000 T rust_eh_personality\n"
	members := tk.archive_symbol_members(nm_sample, "rust_eh_personality")
	testing.expect_value(t, len(members), 2)
	testing.expect_value(t, members[0], "panic_unwind-abc.rcgu.o")
	testing.expect_value(t, members[1], "gt_native-xyz.rcgu.o")

	// parse_sha256_line accepts standard sha256sum output and bare uppercase/lowercase hashes, and rejects bad text
	hex64 := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	hex64_upper := "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"
	got_sha, sha_ok := tk.parse_sha256_line(fmt.tprintf("%s  gt-native-linux-x64.tar.gz\n", hex64_upper))
	testing.expect(t, sha_ok && got_sha == hex64)
	_, bad_len := tk.parse_sha256_line("012345")
	testing.expect(t, !bad_len)
	_, bad_hex := tk.parse_sha256_line("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	testing.expect(t, !bad_hex)

	// prebuilt_dir_match checks both <dir>/lib/<lib> (Nix layout) and <dir>/<lib> (flat archive layout)
	nix_dir := fmt.tprintf("%s/nix_prebuilt", dir)
	_ = os.make_directory_all(fmt.tprintf("%s/lib", nix_dir))
	write(fmt.tprintf("%s/lib/libgt_native.a", nix_dir), {7, 8, 9})
	write(fmt.tprintf("%s/lib/STAMP", nix_dir), transmute([]byte)fmt.tprintf("%s\n", src_only))
	found_lib, found_ok := tk.prebuilt_dir_match(nix_dir, "libgt_native.a", src_only)
	testing.expect(t, found_ok && strings.has_suffix(found_lib, "libgt_native.a"))
	_, wrong_ok := tk.prebuilt_dir_match(nix_dir, "libgt_native.a", moved)
	testing.expect(t, !wrong_ok, "mismatched STAMP must be rejected")

	// install_verified_native_archive verifies archive SHA-256 and extracted STAMP before installing
	stage := fmt.tprintf("%s/stage", dir)
	_ = os.make_directory_all(stage)
	write(fmt.tprintf("%s/libgt_native.a", stage), {1, 2, 3, 4})
	write(fmt.tprintf("%s/STAMP", stage), transmute([]byte)fmt.tprintf("%s\n", src_only))
	arc := fmt.tprintf("%s/test.tar.gz", dir)
	packed := toolbox.run({toolbox.system_program("tar"), "-czf", arc, "-C", stage, "libgt_native.a", "STAMP"})
	testing.expect(t, packed, "tar creates test archive")
	arc_sha, arc_sha_ok := toolbox.sha256_file(arc)
	testing.expect(t, arc_sha_ok)

	out_dir := fmt.tprintf("%s/out_native", dir)
	out_lib := fmt.tprintf("%s/libgt_native.a", out_dir)
	out_stamp := fmt.tprintf("%s/STAMP", out_dir)
	// Wrong archive SHA-256 is refused and installs nothing
	why_bad_sha := tk.install_verified_native_archive(arc, hex64, src_only, "libgt_native.a", out_dir, out_lib, out_stamp, moved)
	testing.expect(t, strings.contains(why_bad_sha, "SHA-256 mismatch"), why_bad_sha)
	testing.expect(t, !os.exists(out_lib))
	// Right SHA-256 but mismatched STAMP (e.g. local native/ edit) is refused and installs nothing
	why_bad_stamp := tk.install_verified_native_archive(arc, arc_sha, moved, "libgt_native.a", out_dir, out_lib, out_stamp, moved)
	testing.expect(t, strings.contains(why_bad_stamp, "STAMP mismatch"), why_bad_stamp)
	testing.expect(t, !os.exists(out_lib))
	// Right SHA-256 and matching STAMP installs library and writes stamp
	why_ok := tk.install_verified_native_archive(arc, arc_sha, src_only, "libgt_native.a", out_dir, out_lib, out_stamp, moved)
	testing.expect_value(t, why_ok, "")
	testing.expect(t, slice.equal(read(out_lib), []byte{1, 2, 3, 4}))
	testing.expect(t, toolbox.stamp_holds(out_lib, out_stamp, moved))
}

@(private = "file")
EMOJI_DATA :: `# emoji-data.txt
# Version: 99.1.0
0023          ; Emoji                # E0.0   [1] (#️)
1F600..1F602  ; Emoji                # E1.0   [3]
1f603         ; Emoji                # lower case digits too
1F601..1F610  ; Emoji                # overlaps the one above
1F612         ; Emoji                # a neighbour of nothing
1F611         ; Emoji                # ... now of both
231A..231B    ; Emoji_Presentation   # E0.6   [2]
1F600         ; Extended_Pictographic# another property
1F700         ; Emoji                  no comment mark: not a line of data
`

@(private = "file")
EMOJI_SOURCE :: "package font\n\n// Generated by tools/tk gen_emoji_data from Unicode 99.1.0 emoji-data.txt (the file tools/tk fetch_emoji -unicode pins). Do not edit.\n\n" +
	"// Emoji=Yes: characters that have an emoji presentation (with U+FE0F, or by default).\n@(rodata)\nEMOJI_RANGES := [?][2]rune{\n\t{0x23, 0x23}, {0x1F600, 0x1F612},\n}\n\n" +
	"// Emoji_Presentation=Yes: characters drawn as emoji unless U+FE0E follows.\n@(rodata)\nEMOJI_PRESENTATION_RANGES := [?][2]rune{\n\t{0x231A, 0x231B},\n}\n"

@(test)
emoji_data_from_unicode :: proc(t: ^testing.T) {
	d := tk.emoji_data_source(EMOJI_DATA)
	testing.expect_value(t, d.version, "99.1.0")
	testing.expect_value(t, d.emoji, 6)
	testing.expect_value(t, d.presentation, 1)
	testing.expect_value(t, d.source, EMOJI_SOURCE)

	// a line of ranges ends before 118 bytes
	many := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 20 { fmt.sbprintf(&many, "%X ; Emoji # x\n", 0x10000 + 4 * i) }
	long := tk.emoji_data_source(strings.to_string(many))
	lines := 0
	for l in strings.split_lines(long.source, context.temp_allocator) {
		if strings.has_prefix(l, "\t{") { lines += 1; testing.expectf(t, len(l) <= tk.EMOJI_DATA_LINE, "%d bytes: %q", len(l), l) }
	}
	testing.expect_value(t, lines, 4)   // 5 ranges of 20 bytes a line
}

@(test)
the_emoji_board :: proc(t: ^testing.T) {
	tests := "# group\n1F600 ; fully-qualified # a\n1F601 ; fully-qualified # b\n263A ; unqualified # c\n1F602 ; fully-qualified # d\n1f603 ; fully-qualified # e\n"
	list := tk.board_list(tests, 2)
	testing.expect_value(t, len(list), 2 + len(tk.BOARD_HARD))
	testing.expect_value(t, list[0], "1F600")
	testing.expect_value(t, list[1], "1F602")
	testing.expect_value(t, list[2], tk.BOARD_HARD[0])
	w, h := tk.board_cell(32)
	testing.expect_value(t, w, 60)   // 57.6 -> 58 -> 60
	testing.expect_value(t, h, 52)   // 51.2 -> 51 -> 52
	w, h = tk.board_cell(16)
	testing.expect_value(t, w, 32)
	testing.expect_value(t, h, 28)
	testing.expect_value(t, tk.number_text(1), "1")
	testing.expect_value(t, tk.number_text(1.5), "1.5")
}

@(test)
the_logo_and_its_icon :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-logo")
	logo := fmt.tprintf("%s/logo.png", dir)
	testing.expect_value(t, tk.make_logo(logo), "")
	data := read(logo)
	testing.expect(t, strings.has_prefix(string(data), PNG_SIGNATURE), "a PNG")
	width, _ := endian.get_u32(data[PNG_WIDTH_AT:], .Big)
	testing.expect_value(t, width, u32(tk.LOGO_PIXELS))
	pngs, why := tk.icon_pngs(logo, tk.ICON_SIZES[:])
	testing.expect_value(t, why, "")
	for p, i in pngs {
		testing.expect(t, strings.has_prefix(string(p), PNG_SIGNATURE), "a PNG")
		w, _ := endian.get_u32(p[PNG_WIDTH_AT:], .Big)
		testing.expect_value(t, int(w), tk.ICON_SIZES[i])
		delete(p)
	}
	delete(pngs)
	icon := fmt.tprintf("%s/icon.ico", dir)
	testing.expect_value(t, tk.make_icon(logo, icon), "")
	ico := read(icon)
	count, _ := endian.get_u16(ico[4:], .Little)
	testing.expect_value(t, int(count), len(tk.ICON_SIZES))
}

// site_docs: the toolkit's Docs section, made by src/site's build_docs (its tests: src/site/docs_test.odin) with the home page's
// header and script.
@(private = "file") has :: proc(t: ^testing.T, html, part: string, loc := #caller_location) {
	testing.expect(t, strings.contains(html, part), fmt.tprintf("%q is not in %q", part, html), loc = loc)
}

@(test)
site_docs_writes_pages_in_the_sites_header :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-site-docs")
	site, docs, out := fmt.tprintf("%s/site", dir), fmt.tprintf("%s/docs", dir), fmt.tprintf("%s/out", dir)
	_ = os.make_directory_all(site)
	_ = os.make_directory_all(fmt.tprintf("%s/screenshots", docs))
	write(fmt.tprintf("%s/index.html", site), transmute([]byte)string(`<header class="bar"><a href="#features">F</a> <a href="changelog.html">C</a> <img src="img/l.png"> <a href="https://x.y/z">G</a></header><script>var menu = 1</script>`))
	write(fmt.tprintf("%s/_nav.txt", docs), transmute([]byte)string("Start\n  getting-started.md  Getting started\nDrawing\n  draw.md\n"))
	write(fmt.tprintf("%s/getting-started.md", docs), transmute([]byte)string("# Getting started\n\nSee [the draw page](draw.md) and ![a](screenshots/a.png).\n"))
	write(fmt.tprintf("%s/draw.md", docs), transmute([]byte)string("# Drawing\n\nText.\n"))
	write(fmt.tprintf("%s/screenshots/a.png", docs), transmute([]byte)string("PNG"))
	testing.expect_value(t, tk.build_docs(docs, site, out), "")

	page := string(read(fmt.tprintf("%s/docs/getting-started/index.html", out)))
	has(t, page, "<title>Getting started · gui_toolkit docs</title>")
	has(t, page, `<header class="bar"><a href="../../#features">F</a> <a href="../../changelog.html">C</a> <img src="../../img/l.png"> <a href="https://x.y/z">G</a></header>`)
	has(t, page, `<label class="doc-nav-open" for="doc-nav"><span></span><span></span><span></span> Documentation</label>`)
	has(t, page, `<a href="../../docs/getting-started/" aria-current="page" class="active">Getting started</a>`)
	has(t, page, `<a href="../../docs/draw/">the draw page</a>`)
	has(t, page, `<img src="../../docs/screenshots/a.png"`)
	has(t, page, `<a class="doc-next" href="../../docs/draw/">`)
	has(t, page, "<script>var menu = 1</script>")
	testing.expect_value(t, string(read(fmt.tprintf("%s/docs/screenshots/a.png", out))), "PNG")
	// the old address goes on to the page; the documentation's home lists the pages
	has(t, string(read(fmt.tprintf("%s/docs/draw.html", out))), `<meta http-equiv="refresh" content="0; url=draw/">`)
	index := string(read(fmt.tprintf("%s/docs/index.html", out)))
	start, drawing := strings.index(index, `<h2 id="start">`), strings.index(index, `<h2 id="drawing">`)
	testing.expect(t, 0 <= start && start < drawing, "the sections are in the menu's order")
	css := string(read(fmt.tprintf("%s/docs/docs.css", out)))
	has(t, css, "--surface: var(--bg1);")
	has(t, css, ".table-box { overflow-x: auto;")
}

// The plugin API's explorer (site_explorer.odin): a page per site from api.json, its anchors the names a doc links
// (#views.register, #node.field), its signatures in TypeScript; a missing or malformed file stops the site.
@(private = "file")
EXPLORER_FIXTURE :: `{
	"level": 2,
	"oldest": 1,
	"modules": [
		{"name": "toast", "calls": [
			{"name": "show", "doc": "Shows a <message>.", "level": 1, "capability": "None", "result": "void", "arguments": [{"name": "text", "type": "string", "optional": false, "doc": "What it says."}, {"name": "options", "type": "Toast_Options", "optional": true, "doc": ""}]}
		]},
		{"name": "views", "calls": [
			{"name": "register", "doc": "Registers a view.", "level": 2, "capability": "Files", "result": "void", "arguments": [{"name": "id", "type": "string", "optional": false, "doc": ""}, {"name": "render", "type": "() => Node", "optional": false, "doc": ""}]}
		]}
	],
	"types": [
		{"name": "Toast_Kind", "doc": "How a toast looks.", "kind": "enum", "values": ["info", "bad"]},
		{"name": "Toast_Options", "doc": "A toast's options.", "kind": "object", "fields": [{"name": "kind", "type": "Toast_Kind", "optional": true, "doc": ""}]}
	],
	"nodes": [
		{"name": "field", "type": "Field_Node", "doc": "A line of text.", "level": 2, "container": false, "future": 1, "fields": [{"name": "value", "type": "string", "optional": true, "state": true, "doc": ""}, {"name": "placeholder", "type": "string", "optional": true, "state": false, "doc": ""}]}
	]
}`

@(test)
site_explorer_renders_api_json :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "tk-site-explorer")
	site, api_dir, out := fmt.tprintf("%s/site", dir), fmt.tprintf("%s/plugin-api", dir), fmt.tprintf("%s/out", dir)
	_ = os.make_directory_all(site)
	_ = os.make_directory_all(api_dir)
	write(fmt.tprintf("%s/index.html", site), transmute([]byte)string(`<header class="bar"><a href="docs/">Docs</a> <a href="#start">S</a></header><script>var menu = 1</script>`))

	// no api.json: no page
	testing.expect(t, tk.build_api_explorer(api_dir, site, out) != "", "a missing api.json stops the build")
	testing.expect(t, !os.exists(fmt.tprintf("%s/plugins/api/index.html", out)), "and writes nothing")

	write(fmt.tprintf("%s/gt.d.ts", api_dir), transmute([]byte)string("declare module \"gt\" {}\n"))
	write(fmt.tprintf("%s/api.json", api_dir), transmute([]byte)string(EXPLORER_FIXTURE))
	testing.expect_value(t, tk.build_api_explorer(api_dir, site, out), "")
	page := string(read(fmt.tprintf("%s/plugins/api/index.html", out)))
	has(t, page, `<header class="bar"><a href="../../docs/">Docs</a> <a href="../../#start">S</a></header>`)
	has(t, page, "<script>var menu = 1</script>")
	has(t, page, `<article class="api-item" id="views.register">`)
	has(t, page, `<code>views.register(id: string, render: () =&gt; <a href="#nodes">Node</a>): void</code>`)
	has(t, page, `<span class="pill cap">needs Files</span>`)
	has(t, page, `<code>toast.show(text: string, options?: <a href="#type.Toast_Options">Toast_Options</a>): void</code>`)
	has(t, page, "<p>Shows a &lt;message&gt;.</p>")
	has(t, page, `<article class="api-item" id="node.field">`)
	has(t, page, "  kind: &quot;field&quot;;\n  key?: string | number;\n  value?: string;\n")
	has(t, page, `<td><code>value</code> <span class="pill">optional</span> <span class="pill state"`)
	testing.expect(t, !strings.contains(page, `<td><code>placeholder</code> <span class="pill">optional</span> <span class="pill state"`), "placeholder is no state")
	has(t, page, `<article class="api-type" id="type.Toast_Kind">`)
	has(t, page, `type <a href="#type.Toast_Kind">Toast_Kind</a> = &quot;info&quot; | &quot;bad&quot;;`)
	has(t, page, `<li id="level.2"><strong>Level 2</strong> <span class="pill now">current</span>`)
	has(t, page, `<li id="level.1"><strong>Level 1</strong> <span class="pill">oldest</span> <span class="api-added"><a href="#toast.show">`)
	has(t, page, `<span class="small" id="api-count">2 calls, 1 nodes</span>`)
	has(t, page, `href="gt.d.ts" download="gt.d.ts"`)
	has(t, page, `href="../../docs/gt-runtime/"`)
	testing.expect(t, !strings.contains(page, ` href="/`), "every link of the site is relative")
	testing.expect_value(t, string(read(fmt.tprintf("%s/plugins/api/api.json", out))), EXPLORER_FIXTURE)
	testing.expect_value(t, string(read(fmt.tprintf("%s/plugins/api/gt.d.ts", out))), "declare module \"gt\" {}\n")

	// a malformed file names what is wrong, and stops the build
	broken := [][2]string{
		{"{", "not JSON"},
		{`[]`, "not an object"},
		{`{"level": 2, "oldest": 3, "modules": [], "types": [], "nodes": []}`, "not two levels"},
		{`{"level": 1, "oldest": 1, "modules": [], "types": [], "nodes": []}`, "no module"},
		{`{"level": 1, "oldest": 1, "modules": [{"name": "a", "calls": [{"name": "b", "doc": "", "level": 2, "capability": "None", "result": "void", "arguments": []}]}], "types": [], "nodes": []}`, "a.b: level 2"},
		{`{"level": 1, "oldest": 1, "modules": [{"name": "a", "calls": [{"name": "b", "doc": "", "level": 1, "capability": "None", "result": "void"}]}], "types": [], "nodes": []}`, `no array "arguments"`},
		{`{"level": 1, "oldest": 1, "modules": [{"name": "a", "calls": [{"name": "b", "doc": "", "level": 1, "capability": "None", "result": "void", "arguments": []}, {"name": "b", "doc": "", "level": 1, "capability": "None", "result": "void", "arguments": []}]}], "types": [], "nodes": []}`, "a.b twice"},
	}
	for b in broken {
		_, why := tk.explorer_read(b[0])
		testing.expectf(t, strings.contains(why, b[1]), "%s: %q, not %q", b[0], why, b[1])
	}
	write(fmt.tprintf("%s/api.json", api_dir), transmute([]byte)string(`{"level": 1}`))
	testing.expect(t, tk.build_api_explorer(api_dir, site, out) != "", "a malformed api.json stops the build")
}

// The toolkit's own api.json is one the explorer reads (tk plugin_api writes it; ci checks that it is current).
@(test)
site_explorer_reads_the_toolkits_api :: proc(t: ^testing.T) {
	text, ok := tk.read_text(fmt.tprintf("%s/../../plugin-api/api.json", #directory))
	testing.expect(t, ok, "plugin-api/api.json is there")
	api, why := tk.explorer_read(text)
	testing.expect_value(t, why, "")
	testing.expect(t, len(api.calls) > 0 && api.level >= 1, "it has calls and a level")
}

// The guide shows the demos as they are: a demo changed and its page not is a failure here, not a stale page.
@(test)
the_guide_shows_the_js_demos :: proc(t: ^testing.T) {
	root := fmt.tprintf("%s/../..", #directory)
	guide, ok := tk.read_text(fmt.tprintf("%s/docs/gt-runtime.md", root))
	testing.expect(t, ok, "docs/gt-runtime.md is there")
	for demo in ([?]string{"examples/js/counter/main.js", "examples/js/todo/plugin.json", "examples/js/todo/main.js"}) {
		source, found := tk.read_text(fmt.tprintf("%s/%s", root, demo))
		testing.expectf(t, found, "%s is there", demo)
		source, _ = strings.replace_all(source, "\r\n", "\n", context.temp_allocator)
		testing.expectf(t, strings.contains(guide, strings.trim_space(source)), "docs/gt-runtime.md shows %s as it is", demo)
	}
}

// The agent skills (skills.odin): the catalog opencode reads names both skills at the toolkit's version, every file it
// lists is there, the zip holds the same folders; a SKILL.md broken in a copy is refused by the check.
@(private = "file")
Skills_Index :: struct {
	skills: []struct {
		name, version: string,
		files:         []string,
	},
}

@(test)
the_skills_catalog :: proc(t: ^testing.T) {
	root := fmt.tprintf("%s/../..", #directory)
	dir := testkit.temp_folder(t, "tk-skills")
	out := fmt.tprintf("%s/out", dir)
	testing.expect_value(t, tk.skills_catalog(root, out), "")
	version, vwhy := tk.toolkit_version(root)
	testing.expect_value(t, vwhy, "")

	index: Skills_Index
	testing.expect(t, json.unmarshal(read(fmt.tprintf("%s/index.json", out)), &index, allocator = context.temp_allocator) == nil, "index.json is JSON")
	names := make([dynamic]string, context.temp_allocator)
	for s in index.skills {
		append(&names, s.name)
		testing.expectf(t, s.version == version, "%s: version %q, the toolkit's is %q", s.name, s.version, version)
		testing.expectf(t, len(s.files) > 1 && s.files[0] == "SKILL.md", "%s: SKILL.md and its references", s.name)
		for f in s.files { testing.expectf(t, os.exists(fmt.tprintf("%s/%s/%s", out, s.name, f)), "%s/%s is written", s.name, f) }
	}
	testing.expect_value(t, strings.join(names[:], ",", context.temp_allocator), "gt-plugin,gui-toolkit")
	testing.expect_value(t, string(read(fmt.tprintf("%s/gt-plugin/references/gt.d.ts", out))), string(read(fmt.tprintf("%s/plugin-api/gt.d.ts", root))))

	zip := fmt.tprintf("%s/gt-skills.zip", dir)
	testing.expect_value(t, tk.skills_zip(root, zip), "")
	idx, zerr := archive.open(zip, context.temp_allocator)
	testing.expect_value(t, zerr, archive.Error.None)
	for s in index.skills {
		for f in s.files { testing.expectf(t, archive.find(&idx, fmt.tprintf("%s/%s", s.name, f)) != nil, "the zip holds %s/%s", s.name, f) }
	}
	archive.index_destroy(&idx)

	// a copy of skills/ with one SKILL.md broken at a time
	copy_skills := proc(root, to: string) {
		for name in ([?]string{"gt-plugin", "gui-toolkit"}) {
			_ = os.make_directory_all(fmt.tprintf("%s/%s", to, name))
			write(fmt.tprintf("%s/%s/SKILL.md", to, name), read(fmt.tprintf("%s/skills/%s/SKILL.md", root, name)))
		}
	}
	plugin := string(read(fmt.tprintf("%s/skills/gt-plugin/SKILL.md", root)))
	level, lwhy := tk.plugin_api_level(root)
	testing.expect_value(t, lwhy, "")
	named := fmt.tprintf("API level %d", level)
	testing.expect(t, strings.contains(plugin, named), "gt-plugin names the API's level")
	no_description, _ := strings.replace(plugin, "\ndescription:", "\nsummary:", 1, context.temp_allocator)
	other_level, _ := strings.replace_all(plugin, named, fmt.tprintf("API level %d", level + 1), context.temp_allocator)
	broken := [][2]string{
		{fmt.tprintf("%s\nRead `references/no-such-page.md`.\n", plugin), "references/no-such-page.md has no source"},
		{no_description, "no description"},
		{other_level, "the API is at level"},
	}
	for b, i in broken {
		skills := fmt.tprintf("%s/skills-%d", dir, i)
		copy_skills(root, skills)
		_, _, why := tk.skills_read(root, skills)
		testing.expectf(t, why == "", "the copy as it is passes: %q", why)
		write(fmt.tprintf("%s/gt-plugin/SKILL.md", skills), transmute([]byte)b[0])
		_, _, why = tk.skills_read(root, skills)
		testing.expectf(t, strings.contains(why, b[1]), "%q, not %q", why, b[1])
	}
	// a folder that SKILLS does not name is no skill published by accident
	extra := fmt.tprintf("%s/skills-extra", dir)
	copy_skills(root, extra)
	_ = os.make_directory_all(fmt.tprintf("%s/draft", extra))
	_, _, why := tk.skills_read(root, extra)
	testing.expect(t, strings.contains(why, "not a skill of SKILLS"), why)

	refs := tk.skill_references("See `references/a.md`, references/b.d.ts. Then references/a.md again; x/references/c.md is another's.")
	testing.expect_value(t, strings.join(refs, ",", context.temp_allocator), "a.md,b.d.ts")
}

// A command that reads its own arguments (cdp, doc_check, site_check) gets them all, its "--name value" ones too.
@(test)
a_raw_command_gets_every_argument :: proc(t: ^testing.T) {
	cdp, _ := toolbox.command_find(tk.COMMANDS, "cdp")
	testing.expect_value(t, toolbox.args_check(cdp, {"--port", "9300", "click", "--name", "nav0", ",", "idle"}), "")
	shots, _ := toolbox.command_find(tk.COMMANDS, "screenshots")
	testing.expect(t, toolbox.args_check(shots, {"--only", "about"}) != "", "the others still read their flags")
}

// theme_shots: the themes' names, from the toolkit's one list of them.
@(test)
the_themes_are_named_by_the_source :: proc(t: ^testing.T) {
	names := tk.theme_names("x := 1\nTHEMES := [?]Theme_Def{\n\t// a comment\n\t{\"Midnight\",\n\t\t{{0x0}},\n\t{\"Rosé Pine\", {},\n}\nOTHER := {\n\t{\"No\",\n}\n")
	testing.expect_value(t, strings.join(names, "|", context.temp_allocator), "Midnight|Rosé Pine")
	source, ok := tk.read_text(fmt.tprintf("%s/../../src/ui/themes.odin", #directory))
	testing.expect(t, ok && len(tk.theme_names(source)) > 20, "the toolkit's list is read")
}
