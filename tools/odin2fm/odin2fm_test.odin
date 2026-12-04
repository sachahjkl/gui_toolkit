package odin2fm

import "core:os"
import "core:strings"
import "core:testing"

@(private = "file")
FORMULA_BIN :: "/nix/store/dcbc4z56v9h07d4vyphxf1criqxdaffx-formula-0.5.1/bin/formula"

@(private = "file")
run_translate :: proc(src: string) -> (out: string, stats: Translate_Stats, ok: bool) {
	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats_init(&stats)
	out, ok = translate_source(src, "test.odin", &opts, &stats)
	return out, stats, ok
}

@(test)
test_comments_and_package_preserved :: proc(t: ^testing.T) {
	src := `// Leading file doc comment.
// Second line with exact indentation.
#+build linux
#+vet unused shadowing
#+private package

package demo // trailing comment on package line

/* Nested /* block */ comment
   with blank lines below. */

// Doc comment for foo.
foo :: proc(a: int /* inline param comment */) -> int {
	// Inside body comment.
	return a + 1 // trailing expression comment
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok, "translation should succeed")
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, "module demo // trailing comment on package line"))
	testing.expect(t, strings.contains(out, "// Leading file doc comment.\n// Second line with exact indentation.\n"))
	testing.expect(t, strings.contains(out, "#+build linux\n"))
	testing.expect(t, !strings.contains(out, "#+vet"))
	testing.expect(t, strings.contains(out, "#+private\n"))
	testing.expect(t, strings.contains(out, "/* Nested /* block */ comment\n   with blank lines below. */"))
	testing.expect(t, strings.contains(out, "a: int /* inline param comment */"))
	testing.expect(t, strings.contains(out, "return a + 1 // trailing expression comment"))
}

@(test)
test_imports_mapping_and_aliases :: proc(t: ^testing.T) {
	src := `package imp_test

import "core:strings"
import "core:time"
import my_fmt "core:fmt"
import "core:slice"
import "vendor:vulkan"
import "base:runtime"
import "base:intrinsics"
import "../ascii"
import "gt:base"
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect(t, strings.contains(out, `import "formula:strings"`))
	testing.expect(t, strings.contains(out, `import time "formula:temporal"`))
	testing.expect(t, strings.contains(out, `import my_fmt "formula:format"`))
	testing.expect(t, strings.contains(out, `import "base:runtime"`))
	testing.expect(t, strings.contains(out, `import "base:intrinsics"`))
	testing.expect(t, strings.contains(out, `import "../ascii"`))
	testing.expect(t, strings.contains(out, `import "gt:base"`))
	testing.expect_value(t, stats.unmapped_imports["core:slice"], 1)
	testing.expect_value(t, stats.unmapped_imports["vendor:vulkan"], 1)
	testing.expect_value(t, len(stats.unmapped_imports), 2)
}

@(test)
test_inferred_arrays_and_nested_rewrites :: proc(t: ^testing.T) {
	src := `package arr_test

// Positional inferred array with comments preserved.
NUMS := [?]int{
	10, // first
	20, // second
	30, // third
}

// Keyed integer inferred array.
SPARSE := [?]u8{
	0 = 1,
	4 = 9,
}

// Nested map, auto_cast, and arrow calls.
Table :: struct {
	m: map[string]map[int][?]u8,
	#subtype base: int,
	using flags: bit_field u8 {
		active: bool | 1,
		dirty:  bool | 1,
	},
}

run :: proc "stdcall" (p: rawptr, obj: ^Obj) {
	x := auto_cast auto_cast 42
	y := auto_cast (1 + 2)
	obj->Release()
	obj->Draw(auto_cast 7, [?]u8{1, 2})
	for in 0..<3 {
		_ = x + y
	}
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect(t, strings.contains(out, "NUMS := [3]int{"))
	testing.expect(t, strings.contains(out, "10, // first"))
	testing.expect(t, strings.contains(out, "SPARSE := [5]u8{"))
	testing.expect(t, strings.contains(out, "m: Map(string, Map(int, [?]u8))"))
	testing.expect(t, strings.contains(out, "using base: int,"))
	testing.expect(t, strings.contains(out, "flags: u8 /* bit_field {"))
	testing.expect(t, strings.contains(out, `run :: proc "win64" (`))
	testing.expect(t, strings.contains(out, "x := auto_cast(auto_cast(42))"))
	testing.expect(t, strings.contains(out, "y := auto_cast(1 + 2)"))
	testing.expect(t, strings.contains(out, "obj.Release(obj)"))
	testing.expect(t, strings.contains(out, "obj.Draw(obj, auto_cast(7), [2]u8{1, 2})"))
	testing.expect(t, strings.contains(out, "for _ in 0..<3"))
}

@(test)
test_attributes_and_top_level_multi_decl :: proc(t: ^testing.T) {
	src := `package attr_test

@(private = "file")
a, b: int

@(private = "package", deprecated = "old", require_results)
calc :: proc() -> int {
	return 1
}

@(optimization_mode = "favor_size")
fast :: proc() {}

A, B :: 10, 20
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect(t, strings.contains(out, "@(private = \"file\")\na: int\n@(private = \"file\") b: int"))
	testing.expect(t, strings.contains(out, "@(private, require_results)"))
	testing.expect(t, !strings.contains(out, "deprecated"))
	testing.expect(t, !strings.contains(out, "optimization_mode"))
	testing.expect(t, strings.contains(out, "A :: 10\nB :: 20"))
}

@(test)
test_formula_parser_edge_cases :: proc(t: ^testing.T) {
	src := `package edge_cases

NAN :: f64(0h7ff8_0000_0000_0000)
F32_NAN :: f32(0h7fc0_0000)

Base :: struct {
	id: int,
}

Derived1 :: struct #raw_union {
	#subtype b: Base,
	v: rawptr,
}

Derived2 :: struct #raw_union {
	#subtype b: Base,
	v: rawptr,
}

DIR :: #directory

when #exists("nonexistent.bin") {
	DATA :: 1
} else {
	DATA :: 0
}

work :: proc(xs: []int, cond: bool) -> int {
	n := len(xs)
	{
		inner := n + 1
		_ = inner
	}
	v := ([2]f32{1.0, 2.0} - [2]f32{0.5, 0.5})
	_ = v
	if x := 1 if cond else 2; x > 0 {
		return x
	}
	return 0
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok, "edge-case translation should succeed")
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, "transmute(f64)u64(0x7ff8_0000_0000_0000)"))
	testing.expect(t, strings.contains(out, "transmute(f32)u32(0x7fc0_0000)"))
	testing.expect(t, !strings.contains(out, "#subtype"))
	testing.expect(t, strings.count(out, "using b: Base,") == 2)
	testing.expect(t, !strings.contains(out, "#directory"))
	testing.expect(t, strings.contains(out, `false /* #exists("nonexistent.bin") */`))
	testing.expect(t, strings.contains(out, "; {"))
	testing.expect(t, strings.contains(out, "(([2]f32{1.0, 2.0}) - [2]f32{0.5, 0.5})"))
	testing.expect(t, strings.contains(out, "if x := (1 if cond else 2); x > 0"))

	if !os.exists(FORMULA_BIN) {
		return
	}
	tmp_path := "/tmp/odin2fm_edge_cases_test.fm"
	write_err := os.write_entire_file(tmp_path, transmute([]u8)out)
	testing.expect(t, write_err == nil)
	defer _ = os.remove(tmp_path)

	state, stdout, stderr, exec_err := os.process_exec(
		os.Process_Desc{
			command = {FORMULA_BIN, "check", tmp_path},
		},
		context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	testing.expect(t, exec_err == nil)
	testing.expectf(t, state.success, "formula check failed on edge cases:\nstdout: %s\nstderr: %s\nsource:\n%s",
		string(stdout), string(stderr), out)
}

@(test)
test_torture_and_formula_v051_check :: proc(t: ^testing.T) {
	// Self-contained Odin program with comments, doc comments, attributes, imports,
	// inferred arrays, calling conventions, loops, switches, defer, and struct modifiers.
	// Its Formula output must typecheck cleanly with real `formula check`!
	src := `// Torture test module verifying exact comment preservation and Formula v0.5.1 compilation.
#+build linux
#+vet unused

package torture

import "core:math"
import "core:strings"

// Point stores 2D coordinates.
Point :: struct #packed {
	x: i32, // horizontal coordinate
	y: i32, // vertical coordinate
}

@(private = "file")
WEIGHTS := [?]i32{
	1, // first weight
	2, // second weight
	3, // third weight
}

@(private = "package", deprecated = "legacy note", require_results)
sum_points :: proc(pts: []Point) -> i32 {
	total := i32(0)
	for p, idx in pts {
		total += p.x + p.y + WEIGHTS[idx % len(WEIGHTS)]
	}
	for in 0..<2 {
		total += 1
	}
	return total
}

@(optimization_mode = "favor_size")
helper_cc :: proc "contextless" (v: i32) -> i32 {
	return v * 2
}

A, B :: i32(10), i32(20)

main :: proc() -> int {
	pts := [?]Point{
		Point{x = A, y = B},
		Point{x = 1, y = 2},
	}
	_ = math.floor_f64(-1.0)
	_ = strings.has_prefix("abc", "a")
	res := sum_points(pts[:]) + helper_cc(3)
	return 0 if res > 0 else 1
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok, "torture translation should succeed")
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, "// Torture test module verifying exact comment preservation"))
	testing.expect(t, strings.contains(out, "module torture"))
	testing.expect(t, strings.contains(out, "WEIGHTS := [3]i32{"))
	testing.expect(t, strings.contains(out, "pts := [2]Point{"))
	testing.expect(t, strings.contains(out, "for _ in 0..<2"))
	testing.expect(t, strings.contains(out, "A :: i32(10)\nB :: i32(20)"))

	if !os.exists(FORMULA_BIN) {
		return
	}

	tmp_path := "/tmp/odin2fm_torture_test.fm"
	write_err := os.write_entire_file(tmp_path, transmute([]u8)out)
	testing.expect(t, write_err == nil, "should write temporary .fm file")
	defer _ = os.remove(tmp_path)

	state, stdout, stderr, exec_err := os.process_exec(
		os.Process_Desc{
			command = {FORMULA_BIN, "check", tmp_path},
		},
		context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	testing.expect(t, exec_err == nil, "formula process_exec should succeed")
	testing.expectf(t, state.success, "formula check failed (exit %d):\nstdout: %s\nstderr: %s\nsource:\n%s",
		state.exit_code, string(stdout), string(stderr), out)
}
