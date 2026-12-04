// tk's part vt: the parts of -features: with vt, and tk gen_vt on a small header (Tower's tests of the generator it
// had before the toolkit took it).
package tk_test

import "core:slice"
import "core:strings"
import "core:testing"
import tk "../../tools/tk"

// vt is a part of the native library's line, after the Rust ones, and only when asked.
@(test)
vt_is_a_part_of_its_own :: proc(t: ^testing.T) {
	parts, why := tk.native_features("vt,text")
	testing.expect_value(t, why, "")
	testing.expect(t, slice.equal(parts, []string{"text", "vt"}), "the Rust parts first, vt last")
	only, _ := tk.native_features("vt")
	testing.expect(t, slice.equal(only, []string{"vt"}), "vt alone: no cargo")
	defaults, _ := tk.native_features(tk.NATIVE_DEFAULT)
	testing.expect(t, !slice.contains(defaults, "vt"), "not in the default: Zig is built only when asked")
	_, bad := tk.native_features("vtx")
	testing.expect(t, strings.contains(bad, "vtx"), bad)
	testing.expect(t, strings.contains(tk.VT_STAMP, tk.GHOSTTY_COMMIT) && strings.contains(tk.VT_STAMP, tk.ZIG_VERSION), "the stamp is the pin")
}

// libghostty-vt's packages are all fetched before its build: Zig 0.17.0's build runner crashed at random fetching lazy
// packages during a build on a cold cache.
@(test)
the_vt_packages_are_fetched_before_its_build :: proc(t: ^testing.T) {
	fetch := tk.vt_fetch_command("zig")
	testing.expect(t, fetch[0] == "zig" && slice.contains(fetch, "--fetch=all"), "every package fetched")
	build := tk.vt_build_command("zig")
	testing.expect(t, slice.contains(build, "-Doptimize=ReleaseFast") && slice.contains(build, "-Demit-lib-vt=true"), "the lib, optimised")
	testing.expect(t, !slice.contains(build, "--fetch=all"), "the build fetches nothing of its own")
}

@(private = "file")
VT_SAMPLE :: `
/* a comment with typedef enum { NOT_ONE = 9 } in it */
#define SHIFT 8
#define MASK \
  ((GhosttyStyleFlags)(0x7u << SHIFT))
#define FLAG ((GhosttyStyleFlags)(1u << 3))
#define PASTE (ghostty_mode_new(2004, false))
#define ANSI (ghostty_mode_new(4, true))
typedef uint16_t GhosttyMods;
typedef enum GHOSTTY_ENUM_TYPED {
  KEY_NONE = 0,   // the first
  KEY_B,
  KEY_C,
  KEY_TEN = 10,
  KEY_ELEVEN,
  KEY_MAX_VALUE = GHOSTTY_ENUM_MAX_VALUE,
} GhosttyKey;
GHOSTTY_API GhosttyResult ghostty_a(const GhosttyAllocator* allocator, GhosttyTerminal* out,
                                    uint16_t cols);
GHOSTTY_API void ghostty_b(GhosttyTerminal terminal, const uint8_t *data, size_t len);
GHOSTTY_API bool ghostty_c(GhosttyKey key, GhosttyMods mods, GhosttyString map, void* out);
GHOSTTY_API void ghostty_d(void);
GHOSTTY_API void ghostty_e(GhosttyUnknown thing);
`

@(private = "file")
vt_sample :: proc() -> ^tk.Vt_Headers {
	h := new(tk.Vt_Headers, context.temp_allocator)
	h.numbers = make(map[string]i64, context.temp_allocator)
	h.defines = make(map[string]string, context.temp_allocator)
	h.enums = make(map[string]bool, context.temp_allocator)
	h.scalars = make(map[string]string, context.temp_allocator)
	h.calls = make(map[string]string, context.temp_allocator)
	tk.vt_read(h, VT_SAMPLE)
	return h
}

@(test)
an_enumerator_follows_the_last :: proc(t: ^testing.T) {
	h := vt_sample()
	testing.expect_value(t, h.numbers["KEY_NONE"], 0)
	testing.expect_value(t, h.numbers["KEY_C"], 2)
	testing.expect_value(t, h.numbers["KEY_ELEVEN"], 11)
	testing.expect(t, "NOT_ONE" not_in h.numbers, "what is in a comment is not read")
	testing.expect(t, "KEY_MAX_VALUE" not_in h.numbers, "nor the size of an enum")
}

@(test)
a_define_is_worked_out :: proc(t: ^testing.T) {
	h := vt_sample()
	mask, has_mask := tk.vt_eval(h, h.defines["MASK"])
	testing.expect(t, has_mask, "over two lines, naming another")
	testing.expect_value(t, mask, 0x700)
	flag, _ := tk.vt_eval(h, h.defines["FLAG"])
	testing.expect_value(t, flag, 8)
	paste, _ := tk.vt_eval(h, h.defines["PASTE"])
	testing.expect_value(t, paste, 2004)
	ansi, _ := tk.vt_eval(h, h.defines["ANSI"])
	testing.expect_value(t, ansi, 4 | 1 << tk.VT_ANSI_BIT)
	minus, _ := tk.vt_eval(h, "-3")
	testing.expect_value(t, minus, -3)   // (an error's result)
	_, known := tk.vt_eval(h, "NOBODY")
	testing.expect(t, !known, "a name nobody defines is no number")
}

@(test)
a_call_is_said_in_odin :: proc(t: ^testing.T) {
	h := vt_sample()
	a, a_ok := tk.vt_call(h, "ghostty_a", h.calls["ghostty_a"])
	testing.expect(t, a_ok)
	testing.expect_value(t, a, "\tghostty_a :: proc(allocator: rawptr, out: ^Vt_Terminal, cols: u16) -> i32 ---")
	b, _ := tk.vt_call(h, "ghostty_b", h.calls["ghostty_b"])
	testing.expect_value(t, b, "\tghostty_b :: proc(terminal: Vt_Terminal, data: [^]u8, len: uint) ---")
	c, _ := tk.vt_call(h, "ghostty_c", h.calls["ghostty_c"])
	testing.expect_value(t, c, "\tghostty_c :: proc(key: i32, mods: u16, map_: Vt_String, out: rawptr) -> bool ---")
	d, _ := tk.vt_call(h, "ghostty_d", h.calls["ghostty_d"])
	testing.expect_value(t, d, "\tghostty_d :: proc() ---")
	_, known := tk.vt_call(h, "ghostty_e", h.calls["ghostty_e"])
	testing.expect(t, !known, "a type nobody named stops it: its layout would be a guess")
}

@(test)
what_went_stops_the_file :: proc(t: ^testing.T) {
	_, problems := tk.vt_generate(vt_sample(), "c0ffee")
	testing.expect(t, len(problems) > 0)
	joined := strings.join(problems, "\n", context.temp_allocator)
	testing.expect(t, strings.contains(joined, "no number GHOSTTY_SUCCESS"), joined)
	testing.expect(t, strings.contains(joined, "no call ghostty_terminal_new"), joined)
	testing.expect(t, strings.contains(joined, "do not follow each other"), joined)
}
