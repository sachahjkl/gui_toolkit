package odin2fm

import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
FORMULA_BIN :: "/home/sacha/Projects/formula/build/fm-selfhost/stage3"
FORMULA_LIB :: "formula=/home/sacha/Projects/formula/library"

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
	testing.expect(t, strings.contains(out, "#module demo // trailing comment on package line"))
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
import "core:strconv"
import "core:unicode"
import "core:unicode/utf16"
import "core:math/bits"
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
	testing.expect(t, strings.contains(out, `#import "formula:strings"`))
	testing.expect(t, strings.contains(out, `time :: #import "formula:temporal"`))
	testing.expect(t, strings.contains(out, `my_fmt :: #import "formula:format"`))
	testing.expect(t, strings.contains(out, `#import "formula:slice"`))
	testing.expect(t, strings.contains(out, `#import "formula:strconv"`))
	testing.expect(t, strings.contains(out, `#import "formula:unicode"`))
	testing.expect(t, strings.contains(out, `utf16 :: #import "formula:unicode"`))
	testing.expect(t, strings.contains(out, `bits :: #import "formula:math"`))
	testing.expect(t, strings.contains(out, `#import "base:runtime"`))
	testing.expect(t, strings.contains(out, `#import "base:intrinsics"`))
	testing.expect(t, strings.contains(out, `#import "../ascii"`))
	testing.expect(t, strings.contains(out, `#import "gt:base"`))
	testing.expect_value(t, stats.unmapped_imports["vendor:vulkan"], 1)
	testing.expect_value(t, len(stats.unmapped_imports), 1)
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
	testing.expect(t, strings.contains(out, `#import "formula:collections"`))
	testing.expect(t, strings.contains(out, "m: collections.Map(string, collections.Map(int, [?]u8))"))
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
	testing.expect(t, strings.contains(out, "math.NAN_F64"))
	testing.expect(t, strings.contains(out, "math.NAN_F32"))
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
			command = {FORMULA_BIN, "--collection", FORMULA_LIB, "check", tmp_path},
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
	testing.expect(t, strings.contains(out, "#module torture"))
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
			command = {FORMULA_BIN, "--collection", FORMULA_LIB, "check", tmp_path},
		},
		context.allocator,
	)
	defer delete(stdout)
	defer delete(stderr)
	testing.expect(t, exec_err == nil, "formula process_exec should succeed")
	testing.expectf(t, state.success, "formula check failed (exit %d):\nstdout: %s\nstderr: %s\nsource:\n%s",
		state.exit_code, string(stdout), string(stderr), out)
}

@(test)
test_pass15_package_aware_dynamic_arrays_and_maps :: proc(t: ^testing.T) {
	types_src := `package demo

import "base:runtime"

Item :: struct {
	tags: [dynamic]string,
}

State :: struct {
	items:     [dynamic]Item,
	by_id:     map[string]int,
	ptr_items: ^[dynamic]int,
	alloc:     runtime.Allocator,
}

g_bytes: [dynamic]u8
`

	ops_src := `package demo

import "core:math"
import "base:runtime"

Flag :: enum { A, B }

work :: proc(s: ^State, sl: []int, bits: bit_set[Flag], allocator := context.allocator, loc := #caller_location) -> f64 {
	_ = loc
	// Dynamic array make variants & temp_allocator lowering.
	a := make([dynamic]int)
	b := make([dynamic]int, 0, 16, allocator)
	c := make([dynamic]u8, context.temp_allocator)
	m := make(map[string]int, 8, context.temp_allocator)

	// Append, reserve, clear, pop, remove, delete.
	append(&a, 10)
	append(&a, ..sl)
	append(&g_bytes, 1, 2, 3)
	reserve(&s.items, 32)
	reserve(&m, 64)
	clear(&s.items)
	clear(&m)
	_ = pop(&a)
	ordered_remove(&a, 0)
	unordered_remove(&a, 0)
	delete_key(&m, "gone")
	delete(a)
	delete(b)
	delete(c)
	delete(m)
	delete(s.ptr_items^)
	delete(sl) // plain slice must NOT become array_alloc_destroy

	// Len, cap, indexing, slicing, for-in.
	n := len(s.items) + len(m) + cap(s.items) + len(sl)
	first_tag := s.items[0].tags[1]
	_ = first_tag
	view := s.items[:]
	sub := s.items[1:n]
	_ = view
	_ = sub
	for item, idx in s.items {
		_ = idx + len(item.tags)
	}
	for v in s.ptr_items^ {
		_ = v
	}

	// Map membership, set, and get (bit_set membership must stay untouched!).
	if .A in bits {
		m["k"] = 42
	}
	if "k" in m && "z" not_in m {
		if val, ok := m["k"]; ok {
			val, ok = m["k"]
			_ = val
		}
	}

	// Math call rewrites.
	x := math.floor(1.5) + math.ceil(1.2) + math.round(2.4) + math.trunc(3.9)
	y := math.sqrt(4.0) + math.abs(-2.0) + math.sin(0.5) + math.cos(0.5) + math.tan(0.5)
	z := math.atan(0.5) + math.atan2(1.0, 2.0) + math.asin(0.2) + math.acos(0.2)
	w := math.pow(2.0, 3.0) + math.exp(1.0) + math.ln(2.0) + math.log2(8.0) + math.log10(100.0)
	if math.is_nan(w) || math.is_inf(w, 0) do return 0.0
	return x + y + z + w
}
`

	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	inputs := [?]Source_Input{
		{filename = "types.odin", src = types_src},
		{filename = "ops.odin", src = ops_src},
	}
	outputs, ok := translate_package_sources(inputs[:], &opts, &stats)
	defer {
		for o in outputs do delete(o)
		delete(outputs)
	}

	testing.expect(t, ok, "package translation should succeed")
	testing.expect_value(t, stats.parse_errors, 0)

	types_out := outputs[0]
	ops_out := outputs[1]

	// types.fm assertions
	testing.expect(t, strings.contains(types_out, `#import "formula:collections"`))
	testing.expect(t, strings.contains(types_out, "tags: collections.Array(string)"))
	testing.expect(t, strings.contains(types_out, "items:     collections.Array(Item)"))
	testing.expect(t, strings.contains(types_out, "by_id:     collections.Map(string, int)"))
	testing.expect(t, strings.contains(types_out, "ptr_items: ^collections.Array(int)"))
	testing.expect(t, strings.contains(types_out, "alloc:     Allocator,"))
	testing.expect(t, strings.contains(types_out, "g_bytes: collections.Array(u8)"))

	// ops.fm assertions
	testing.expect(t, strings.contains(ops_out, `#import "formula:collections"`))
	testing.expect(t, strings.contains(ops_out, "allocator: Allocator = context.allocator, loc := #caller_location"))
	testing.expect(t, strings.contains(ops_out, "a := collections.array_alloc_make(context.allocator, int, 0)"))
	testing.expect(t, strings.contains(ops_out, "b := collections.array_alloc_make(allocator, int, 16)"))
	testing.expect(t, strings.contains(ops_out, "c := collections.array_alloc_make(context.temp_allocator, u8, 0)"))
	testing.expect(t, strings.contains(ops_out, "m := collections.map_alloc_make(context.temp_allocator, string, int, 8)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_append(&a, 10)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_append_slice(&a, sl)"))
	testing.expectf(t, strings.contains(ops_out, "collections.array_alloc_append_slice(&g_bytes, []u8{1, 2, 3})"), "got ops_out:\n%s", ops_out)
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_reserve(&s.items, 32)"))
	testing.expect(t, strings.contains(ops_out, "collections.map_alloc_reserve(&m, 64)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_clear(&s.items)"))
	testing.expect(t, strings.contains(ops_out, "collections.map_alloc_clear(&m)"))
	testing.expect(t, strings.contains(ops_out, "_ = collections.array_alloc_pop_or_zero(&a)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_ordered_remove(&a, 0)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_unordered_remove(&a, 0)"))
	testing.expect(t, strings.contains(ops_out, `collections.map_alloc_delete_key(&m, "gone")`))
	testing.expect(t, strings.contains(ops_out, `#import "formula:memory"`))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_destroy(&a)"))
	testing.expect(t, strings.contains(ops_out, "collections.map_alloc_destroy(&m)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_destroy(s.ptr_items)"))
	testing.expect(t, strings.contains(ops_out, "memory.allocator_free_slice(context.allocator, sl) // plain slice"))
	testing.expect(t, strings.contains(ops_out, "n := s.items.count + m.count + s.items.capacity + len(sl)"))
	testing.expect(t, strings.contains(ops_out, "first_tag := s.items.data[0].tags.data[1]"))
	testing.expect(t, strings.contains(ops_out, "view := collections.array_alloc_slice(&s.items)"))
	testing.expect(t, strings.contains(ops_out, "sub := collections.array_alloc_slice(&s.items)[1:n]"))
	testing.expect(t, strings.contains(ops_out, "for item, idx in collections.array_alloc_slice(&s.items)"))
	testing.expect(t, strings.contains(ops_out, "_ = idx + item.tags.count"))
	testing.expect(t, strings.contains(ops_out, "for v in collections.array_alloc_slice(s.ptr_items)"))
	testing.expect(t, strings.contains(ops_out, "if .A in bits"))
	testing.expect(t, strings.contains(ops_out, `collections.map_alloc_set(&m, "k", 42)`))
	testing.expect(t, strings.contains(ops_out, `if collections.map_alloc_has(&m, "k") && !collections.map_alloc_has(&m, "z")`))
	testing.expect(t, strings.contains(ops_out, `if val, ok := collections.map_alloc_get(&m, "k"); ok`))
	testing.expect(t, strings.contains(ops_out, `val, ok = collections.map_alloc_get(&m, "k")`))
	testing.expect(t, strings.contains(ops_out, "math.floor(1.5) + math.ceiling(1.2) + math.round(2.4) + math.truncate(3.9)"))
	testing.expect(t, strings.contains(ops_out, "math.sqrt(4.0) + math.absolute(-2.0) + math.sin(0.5) + math.cos(0.5) + math.tan(0.5)"))
	testing.expect(t, strings.contains(ops_out, "math.atan(0.5) + math.atan2(1.0, 2.0) + math.asin(0.2) + math.acos(0.2)"))
	testing.expect(t, strings.contains(ops_out, "math.pow(2.0, 3.0) + math.exp(1.0) + math.log(2.0) + math.log2(8.0) + math.log10(100.0)"))
	testing.expect(t, strings.contains(ops_out, "math.is_nan(w) || math.is_inf(w)"))
	testing.expect_value(t, stats.flagged_counts["temp_allocator"], 0)
}

@(test)
test_pass15_collections_alias_collision :: proc(t: ^testing.T) {
	// Case 1: existing `import collections "other:pkg"` forces fallback alias `fm_collections`.
	src_collide := `package collide

import collections "other:pkg"

f :: proc() {
	xs := make([dynamic]int)
	append(&xs, 1)
	_ = collections.foo()
}
`
	out1, stats1, ok1 := run_translate(src_collide)
	defer delete(out1)
	defer stats_destroy(&stats1)
	testing.expect(t, ok1)
	testing.expect(t, strings.contains(out1, `fm_collections :: #import "formula:collections"`))
	testing.expect(t, strings.contains(out1, "fm_collections.array_alloc_make(context.allocator, int, 0)"))
	testing.expect(t, strings.contains(out1, "fm_collections.array_alloc_append(&xs, 1)"))

	// Case 2: already importing `formula:collections` does not inject a duplicate import.
	src_existing := `package existing

import "formula:collections"

xs: [dynamic]int
`
	out2, stats2, ok2 := run_translate(src_existing)
	defer delete(out2)
	defer stats_destroy(&stats2)
	testing.expect(t, ok2)
	testing.expect_value(t, strings.count(out2, `"formula:collections"`), 1)
	testing.expect(t, strings.contains(out2, "xs: collections.Array(int)"))
}

@(test)
test_pass15_skip_tests_and_split_tests :: proc(t: ^testing.T) {
	base := "/tmp/odin2fm_test_split_pkg"
	src_dir := "/tmp/odin2fm_test_split_pkg/src"
	out_skip := "/tmp/odin2fm_test_split_pkg/out_skip"
	out_split := "/tmp/odin2fm_test_split_pkg/out_split"
	out_tests := "/tmp/odin2fm_test_split_pkg/out_tests"

	_ = os.remove_all(base)
	defer _ = os.remove_all(base)

	_ = os.make_directory_all(src_dir)
	lib_src := `package mypkg

Bag :: struct {
	vals: [dynamic]int,
}
`
	test_src := `package mypkg

import "core:testing"

@(test)
test_bag :: proc(t: ^testing.T) {
	b: Bag
	append(&b.vals, 7)
	testing.expect_value(t, len(b.vals), 1)
}
`
	testing.expect(t, os.write_entire_file("/tmp/odin2fm_test_split_pkg/src/lib.odin", transmute([]u8)lib_src) == nil)
	testing.expect(t, os.write_entire_file("/tmp/odin2fm_test_split_pkg/src/lib_test.odin", transmute([]u8)test_src) == nil)

	imap, _ := import_map_build("")
	defer delete(imap)

	// Mode 1: -skip-tests
	opts_skip := Translate_Options{
		import_map = imap,
		skip_tests = true,
	}
	stats_skip: Translate_Stats
	stats_init(&stats_skip)
	defer stats_destroy(&stats_skip)

	testing.expect(t, convert_path(src_dir, out_skip, &opts_skip, &stats_skip))
	testing.expect(t, os.exists("/tmp/odin2fm_test_split_pkg/out_skip/lib.fm"))
	testing.expect(t, !os.exists("/tmp/odin2fm_test_split_pkg/out_skip/lib_test.fm"))
	testing.expect_value(t, stats_skip.tests_skipped, 1)
	testing.expect_value(t, stats_skip.files_parsed, 1)

	// Mode 2: -split-tests
	opts_split := Translate_Options{
		import_map      = imap,
		split_tests_dir = out_tests,
	}
	stats_split: Translate_Stats
	stats_init(&stats_split)
	defer stats_destroy(&stats_split)

	testing.expect(t, convert_path(src_dir, out_split, &opts_split, &stats_split))
	testing.expect(t, os.exists("/tmp/odin2fm_test_split_pkg/out_split/lib.fm"))
	testing.expect(t, !os.exists("/tmp/odin2fm_test_split_pkg/out_split/lib_test.fm"))
	testing.expect(t, os.exists("/tmp/odin2fm_test_split_pkg/out_tests/lib_test.fm"))
	testing.expect_value(t, stats_split.tests_split, 1)
	testing.expect_value(t, stats_split.files_parsed, 2)

	// Verify package-aware lowering crossed from lib.odin into split lib_test.fm.
	split_raw, read_err := os.read_entire_file("/tmp/odin2fm_test_split_pkg/out_tests/lib_test.fm", context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(split_raw)
	split_txt := string(split_raw)
	testing.expect(t, strings.contains(split_txt, "collections.array_alloc_append(&b.vals, 7)"))
	testing.expect(t, strings.contains(split_txt, "testing.expect_value(t, b.vals.count, 1)"))
}

@(test)
test_pass15_soa_and_ptr_cast_resolution :: proc(t: ^testing.T) {
	src := `package soa_cast

Node :: struct {
	id: int,
}

Holder :: struct {
	nodes: #soa[dynamic]Node,
	items: [dynamic]int,
}

drain :: proc(raw: rawptr) {
	h := (^Holder)(raw)
	clear(&h.items)
	_ = len(h.nodes)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect(t, strings.contains(out, "nodes: /* #soa */ collections.Array(Node),"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_clear(&h.items)"))
	testing.expect(t, strings.contains(out, "_ = h.nodes.count"))
	testing.expect_value(t, stats.flagged_counts["soa_dynamic_array"], 1)
}

@(test)
test_wave2_alloc_builtins_and_resize :: proc(t: ^testing.T) {
	src := `package alloc_wave2

import "core:strings"

Record :: struct {
	label: string,
	buf:   []u8,
}

work :: proc(title: string, alloc := context.allocator) {
	sl1 := make([]u8, 16)
	sl2 := make([]int, 32, alloc)
	p1 := new(Record)
	p2 := new(Record, alloc)
	copy_str := strings.clone(title, alloc)

	delete(sl1)
	delete(sl2, alloc)
	delete(title)
	delete(copy_str, alloc)
	delete(p1.label)
	delete(p1.buf, alloc)
	free(p1)
	free(p2, alloc)

	arr := make([dynamic]int)
	resize(&arr, 10)
	non_zero_resize(&arr, 20)
	if resize(&arr, 30) != .None do return
	defer resize(&arr, 0)
	delete(arr)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `#import "formula:collections"`))
	testing.expect(t, strings.contains(out, `#import "formula:memory"`))
	testing.expect(t, strings.contains(out, "sl1 := memory.allocator_make_slice(context.allocator, u8, 16)"))
	testing.expect(t, strings.contains(out, "sl2 := memory.allocator_make_slice(alloc, int, 32)"))
	testing.expect(t, strings.contains(out, "p1 := memory.allocator_new(context.allocator, Record)"))
	testing.expect(t, strings.contains(out, "p2 := memory.allocator_new(alloc, Record)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_slice(context.allocator, sl1)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_slice(alloc, sl2)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_string(context.allocator, title)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_string(alloc, copy_str)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_string(context.allocator, p1.label)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_slice(alloc, p1.buf)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_ptr(context.allocator, p1)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_ptr(alloc, p2)"))
	testing.expect(t, strings.contains(out, "_ = collections.array_alloc_resize(&arr, 10)"))
	testing.expect(t, strings.contains(out, "_ = collections.array_alloc_resize(&arr, 20)"))
	testing.expect(t, strings.contains(out, "if collections.array_alloc_resize(&arr, 30) != .None do return"))
	testing.expect(t, strings.contains(out, "defer _ = collections.array_alloc_resize(&arr, 0)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_destroy(&arr)"))
}

@(test)
test_wave2_memory_alias_collision :: proc(t: ^testing.T) {
	// Local parameter named `memory` must force fallback alias `fm_memory`.
	src := `package mem_collide

f :: proc(memory: int) {
	_ = memory
	sl := make([]u8, 4)
	delete(sl)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect(t, strings.contains(out, `fm_memory :: #import "formula:memory"`))
	testing.expect(t, strings.contains(out, "sl := fm_memory.allocator_make_slice(context.allocator, u8, 4)"))
	testing.expect(t, strings.contains(out, "fm_memory.allocator_free_slice(context.allocator, sl)"))
}

@(test)
test_wave2_map_single_read_and_for_in :: proc(t: ^testing.T) {
	src := `package map_wave2

State :: struct {
	counts: map[string]int,
	nested: map[string]map[int]string,
}

first_proc :: proc(s: ^State, pm: ^map[string]int) -> int {
	a := s.counts["alpha"]
	b := pm["beta"] + pm^["gamma"]
	s.counts["alpha"] = a + b
	if v, ok := s.counts["alpha"]; ok {
		_ = v
	}

	total := 0
	for k, v in s.counts {
		total += len(k) + v
	}
	for k in s.counts {
		total += len(k)
	}
	for _, v in s.counts {
		total += v
	}
	for k, _ in s.counts {
		total += len(k)
	}
	for k1, inner in s.nested {
		for k2, val in inner {
			total += len(k1) + k2 + len(val)
		}
	}
	for _, v in s.counts do total += v
	if x := s.counts["alpha"] if total > 0 else 0; x > 0 {
		total += auto_cast s.counts["alpha"]
	}
	seen := make(map[[2]i32]bool)
	if ([2]i32{1, 2} not_in seen) {
		total += 1
	}
	delete(seen)
	return total
}

second_proc :: proc(s: ^State) -> int {
	sum := 0
	for _, v in s.counts {
		sum += v
	}
	return sum
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `a := collections.map_alloc_get_or_zero(&s.counts, "alpha")`))
	testing.expect(t, strings.contains(out, `b := collections.map_alloc_get_or_zero(pm, "beta") + collections.map_alloc_get_or_zero(pm, "gamma")`))
	testing.expect(t, strings.contains(out, `collections.map_alloc_set(&s.counts, "alpha", a + b)`))
	testing.expect(t, strings.contains(out, `if v, ok := collections.map_alloc_get(&s.counts, "alpha"); ok`))
	testing.expect(t, strings.contains(out, "for _me0 in s.counts.entries { if _me0.state != .Occupied do continue; k := _me0.key; v := _me0.value;"))
	testing.expect(t, strings.contains(out, "for _me1 in s.counts.entries { if _me1.state != .Occupied do continue; k := _me1.key;"))
	testing.expect(t, strings.contains(out, "for _me2 in s.counts.entries { if _me2.state != .Occupied do continue; v := _me2.value;"))
	testing.expect(t, strings.contains(out, "for _me3 in s.counts.entries { if _me3.state != .Occupied do continue; k := _me3.key;"))
	testing.expect(t, strings.contains(out, "for _me4 in s.nested.entries { if _me4.state != .Occupied do continue; k1 := _me4.key; inner := _me4.value;"))
	testing.expect(t, strings.contains(out, "for _me5 in inner.entries { if _me5.state != .Occupied do continue; k2 := _me5.key; val := _me5.value;"))
	testing.expectf(t, strings.contains(out, "for _me6 in s.counts.entries { if _me6.state != .Occupied do continue; v := _me6.value; total += v }"), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `if x := (collections.map_alloc_get_or_zero(&s.counts, "alpha") if total > 0 else 0); x > 0`))
	testing.expect(t, strings.contains(out, `total += auto_cast(collections.map_alloc_get_or_zero(&s.counts, "alpha"))`))
	testing.expect(t, strings.contains(out, `if (!collections.map_alloc_has(&seen, [2]i32{1, 2}))`))
	// Counter resets per procedure so second_proc starts cleanly at _me0.
	testing.expect_value(t, strings.count(out, "for _me0 in s.counts.entries"), 2)
	testing.expect_value(t, stats.flagged_counts["map_single_index_read"], 0)
	testing.expect_value(t, stats.flagged_counts["map_for_in"], 0)
}

@(test)
test_wave2_strings_builder_and_clone :: proc(t: ^testing.T) {
	src := `package str_wave2

import "core:strings"

Holder :: struct {
	b: strings.Builder,
}

build :: proc(bp: ^strings.Builder, s: string, alloc := context.allocator) -> string {
	b1 := strings.builder_make()
	b2 := strings.builder_make(alloc)
	b3 := strings.builder_make_len_cap(0, 64, alloc)
	defer strings.builder_destroy(&b1)
	defer strings.builder_destroy(&b2)
	defer strings.builder_destroy(&b3)

	strings.builder_reset(&b1)
	strings.write_string(&b1, s)
	strings.write_byte(&b1, '!')
	strings.write_bytes(&b1, []u8{65, 66})
	strings.write_rune(&b1, 'x')
	strings.write_int(&b1, 42)
	strings.write_uint(&b1, 7)

	s1 := strings.to_string(b1)
	s2 := strings.to_string(bp)
	c1 := strings.clone(s1)
	c2 := strings.clone(s2, alloc)
	res, err := strings.clone(s, alloc)
	res, err = strings.clone(s, alloc)
	_ = err
	delete(res, alloc)
	return c1 if len(c1) > 0 else c2
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, "b: strings.Allocator_Builder,"))
	testing.expect(t, strings.contains(out, "bp: ^strings.Allocator_Builder"))
	testing.expect(t, strings.contains(out, "b1 := strings.allocator_builder_make(context.allocator)"))
	testing.expect(t, strings.contains(out, "b2 := strings.allocator_builder_make(alloc)"))
	testing.expect(t, strings.contains(out, "b3 := strings.allocator_builder_make(alloc, 64)"))
	testing.expect(t, strings.contains(out, "defer strings.allocator_builder_destroy(&b1)"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_clear(&b1)"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_string(&b1, s)"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_byte(&b1, '!')"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_bytes(&b1, []u8{65, 66})"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_rune(&b1, u32('x'))"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_int(&b1, i64(42))"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_uint(&b1, u64(7))"))
	testing.expect(t, strings.contains(out, "s1 := strings.allocator_builder_to_string(&b1)"))
	testing.expect(t, strings.contains(out, "s2 := strings.allocator_builder_to_string(bp)"))
	testing.expect(t, strings.contains(out, "c1 := strings.clone_or_empty(context.allocator, s1)"))
	testing.expect(t, strings.contains(out, "c2 := strings.clone_or_empty(alloc, s2)"))
	testing.expect(t, strings.contains(out, "res, err := strings.clone(alloc, s)"))
	testing.expect(t, strings.contains(out, "res, err = strings.clone(alloc, s)"))
	testing.expect(t, strings.contains(out, "memory.allocator_free_string(alloc, res)"))
}

@(test)
test_wave2_stdlib_lowering :: proc(t: ^testing.T) {
	src := `package stdlib_wave2

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:math"
import "core:time"

run :: proc(loc: runtime.Source_Code_Location, x: u16, xf: f32, xd: f64) -> (u16, f32, f64) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	_ = loc
	_ = c.int(1)
	h := runtime.heap_allocator()
	_ = h
	t0 := time.tick_now()
	t1 := time.tick_now()
	_ = time.tick_since(t0)
	_ = time.tick_diff(t0, t1)
	rev := intrinsics.reverse_bits(x)
	rf := math.floor(xf) + math.ceil(xf) + math.trunc(xf) + math.sqrt(xf) + math.ln(xf)
	rd := math.floor(xd) + math.ceil(xd) + math.trunc(xd) + math.sqrt(xd) + math.ln(xd)
	return rev, rf, rd
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `#import "formula:c"`))
	testing.expect(t, strings.contains(out, `#import "formula:os"`))
	testing.expect(t, strings.contains(out, "loc: Source_Place"))
	testing.expect(t, strings.contains(out, "/* temp_guard */"))
	testing.expect(t, strings.contains(out, "h := os.heap_allocator()"))
	testing.expect(t, strings.contains(out, "t0 := os.tick_now()"))
	testing.expect(t, strings.contains(out, "_ = os.tick_since(t0)"))
	testing.expect(t, strings.contains(out, "_ = os.tick_diff(t0, t1)"))
	testing.expect(t, strings.contains(out, "rev := math.bit_reverse(x)"))
	testing.expect(t, strings.contains(out, "rf := math.floor(xf) + math.ceiling(xf) + math.truncate(xf) + math.sqrt(xf) + math.log(xf)"))
	testing.expect(t, strings.contains(out, "rd := math.floor(xd) + math.ceiling(xd) + math.truncate(xd) + math.sqrt(xd) + math.log(xd)"))

	// Separate test for os.exit -> os.exit_process and auto-import math without core:math.
	src2 := `package exit_and_bits

import "base:intrinsics"
import "core:os"

die :: proc(x: u32) {
	_ = intrinsics.reverse_bits(x)
	os.exit(1)
}
`
	out2, stats2, ok2 := run_translate(src2)
	defer delete(out2)
	defer stats_destroy(&stats2)

	testing.expect(t, ok2)
	testing.expect(t, strings.contains(out2, `#import "formula:math"`))
	testing.expect(t, strings.contains(out2, "math.bit_reverse(x)"))
	testing.expect(t, strings.contains(out2, "os.exit_process(1)"))
}

@(test)
test_wave3_fmt_printf_lowering :: proc(t: ^testing.T) {
	src := `package fmt_wave3

import "base:runtime"
import "core:fmt"
import "core:strings"

format_all :: proc(b: ^strings.Builder, buf: []u8, items: [dynamic]int, alloc: runtime.Allocator, args: ..any) -> string {
	fmt.sbprintf(b, "plain")
	fmt.sbprintf(b, "n=%d nested=%s", len(items), fmt.tprintf("k=%d", items[0]))

	s1 := fmt.aprintf("hello")
	s2 := fmt.aprintf("hello %d %s", 42, s1)
	s3 := fmt.aprintf("owned %s", s2, allocator = alloc)
	s4 := fmt.aprintf("zero-vararg", allocator = alloc)
	s5 := fmt.aprintf("temp %d", 7, allocator = context.temp_allocator)
	s6 := fmt.aprintf("heap %d", 9, allocator = runtime.heap_allocator())
	s7 := fmt.aprintf("spread", ..args)

	t0 := fmt.tprintf("static")
	t1 := fmt.tprintf("%s=%d", t0, len(items))

	b0 := fmt.bprintf(buf, "empty")
	b1 := fmt.bprintf(buf, "%s:%d", b0, 3)
	b2 := fmt.bprintf(buf, "fwd", ..args)

	_ = s3; _ = s4; _ = s5; _ = s6; _ = s7; _ = t1; _ = b1
	return b2
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `fmt.printf_builder(b, "plain")`))
	testing.expect(t, strings.contains(out, `fmt.printf_builder(b, "n=%d nested=%s", fmt.value(items.count), fmt.value(fmt.printf_alloc(context.temp_allocator, "k=%d", fmt.value(items.data[0]))))`))
	testing.expect(t, strings.contains(out, `s1 := fmt.printf_alloc(context.allocator, "hello")`))
	testing.expect(t, strings.contains(out, `s2 := fmt.printf_alloc(context.allocator, "hello %d %s", fmt.value(42), fmt.value(s1))`))
	testing.expect(t, strings.contains(out, `s3 := fmt.printf_alloc(alloc, "owned %s", fmt.value(s2))`))
	testing.expect(t, strings.contains(out, `s4 := fmt.printf_alloc(alloc, "zero-vararg")`))
	testing.expect(t, strings.contains(out, `s5 := fmt.printf_alloc(context.temp_allocator, "temp %d", fmt.value(7))`))
	testing.expect(t, strings.contains(out, `s6 := fmt.printf_alloc(os.heap_allocator(), "heap %d", fmt.value(9))`))
	testing.expect(t, strings.contains(out, `s7 := fmt.printf_alloc(context.allocator, "spread", ..args)`))
	testing.expect(t, strings.contains(out, `t0 := fmt.printf_alloc(context.temp_allocator, "static")`))
	testing.expect(t, strings.contains(out, `t1 := fmt.printf_alloc(context.temp_allocator, "%s=%d", fmt.value(t0), fmt.value(items.count))`))
	testing.expect(t, strings.contains(out, `b0 := fmt.printf_buffer(buf, "empty")`))
	testing.expect(t, strings.contains(out, `b1 := fmt.printf_buffer(buf, "%s:%d", fmt.value(b0), fmt.value(3))`))
	testing.expect(t, strings.contains(out, `b2 := fmt.printf_buffer(buf, "fwd", ..args)`))

	// Custom import alias for core:fmt.
	src_alias := `package fmt_alias

import f "core:fmt"

say :: proc(x: int) -> string {
	return f.tprintf("%d", x)
}
`
	out_alias, stats_alias, ok_alias := run_translate(src_alias)
	defer delete(out_alias)
	defer stats_destroy(&stats_alias)

	testing.expect(t, ok_alias)
	testing.expect(t, strings.contains(out_alias, `f :: #import "formula:format"`))
	testing.expect(t, strings.contains(out_alias, `return f.printf_alloc(context.temp_allocator, "%d", f.value(x))`))
}

@(test)
test_wave3_flate_raw_data_and_shrink :: proc(t: ^testing.T) {
	src := `package flate_wave3

Holder :: struct {
	items: [dynamic]u8,
}

copy_match :: proc(out: ^[dynamic]u8, h: ^Holder, s: []u8, text: string, at, rest, dist: int) {
	p := raw_data(out^)
	for k in at ..< at + rest { p[k] = p[k - dist] }

	q := out
	q[0] = out[1]

	hp := raw_data(h.items)
	sp := raw_data(s)
	tp := raw_data(text)
	_ = hp; _ = sp; _ = tp

	arr := make([dynamic]int)
	shrink(&arr)
	shrink(&arr, 16)
	shrink(out)
	delete(arr)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, "p := out.data"))
	testing.expect(t, strings.contains(out, "for k in at ..< at + rest { p[k] = p[k - dist] }"))
	testing.expect(t, strings.contains(out, "q.data[0] = out.data[1]"))
	testing.expect(t, strings.contains(out, "hp := h.items.data"))
	testing.expect(t, strings.contains(out, "sp := raw_data(s)"))
	testing.expect(t, strings.contains(out, "tp := raw_data(text)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_shrink(&arr)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_shrink(&arr, 16)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_shrink(out)"))
}

@(test)
test_wave3_layer_lowerings :: proc(t: ^testing.T) {
	src := `package layer_wave3

import "base:runtime"
import "core:mem/virtual"
import "core:simd"
import "core:slice"
import "core:strings"
import "core:sys/linux"

State :: struct {
	va:   virtual.Arena,
	vt:   virtual.Arena_Temp,
	ra:   runtime.Arena,
	fd:   linux.Fd,
	wake: [2]linux.Fd,
}

work :: proc(st: ^State, v: #simd[16]u8, s: string, nums: []int, alloc := context.allocator) -> (int, int) {
	_ = transmute(u16)simd.extract_msbs(v)

	p1 := strings.split(s, ",")
	p2 := strings.split(s, ",", alloc)
	p3 := strings.split(s, ",", context.temp_allocator)
	l1 := strings.split_lines(s)
	l2 := strings.split_lines(s, alloc)
	f1 := strings.fields(s)
	f2 := strings.fields(s, alloc)
	_ = p1; _ = p2; _ = p3; _ = l1; _ = l2; _ = f1; _ = f2

	lo, hi := slice.min(nums), slice.max(nums)

	_ = virtual.arena_init_growing(&st.va)
	va_alloc := virtual.arena_allocator(&st.va)
	tmp := virtual.arena_temp_begin(&st.va)
	virtual.arena_temp_end(tmp)
	virtual.arena_free_all(&st.va)
	virtual.arena_destroy(&st.va)
	_ = va_alloc

	_ = runtime.arena_init(&st.ra, 0, alloc)
	ra_alloc := runtime.arena_allocator(&st.ra)
	rtmp := runtime.arena_temp_begin(&st.ra)
	runtime.arena_temp_end(rtmp)
	runtime.arena_free_all(&st.ra)
	runtime.arena_destroy(&st.ra)
	_ = ra_alloc

	if st.fd >= linux.Fd(0) {
		st.wake[0] = linux.Fd(1)
	}
	return lo, hi
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `virtual :: #import "formula:os"`))
	testing.expect(t, strings.contains(out, `#import "formula:os"`))
	testing.expect(t, strings.contains(out, "va:   virtual.Growing_Arena,"))
	testing.expect(t, strings.contains(out, "vt:   virtual.Growing_Arena_Temp,"))
	testing.expect(t, strings.contains(out, "ra:   os.Growing_Arena,"))
	testing.expect(t, strings.contains(out, "fd:   i32,"))
	testing.expect(t, strings.contains(out, "wake: [2]i32,"))
	testing.expect(t, strings.contains(out, "transmute(u16)simd.mask_u8(v)"))
	testing.expect(t, strings.contains(out, `p1 := strings.split_alloc(context.allocator, s, ",")`))
	testing.expect(t, strings.contains(out, `p2 := strings.split_alloc(alloc, s, ",")`))
	testing.expect(t, strings.contains(out, `p3 := strings.split_alloc(context.temp_allocator, s, ",")`))
	testing.expect(t, strings.contains(out, "l1 := strings.split_lines_alloc(context.allocator, s)"))
	testing.expect(t, strings.contains(out, "l2 := strings.split_lines_alloc(alloc, s)"))
	testing.expect(t, strings.contains(out, "f1 := strings.fields_alloc(context.allocator, s)"))
	testing.expect(t, strings.contains(out, "f2 := strings.fields_alloc(alloc, s)"))
	testing.expect(t, strings.contains(out, "lo, hi := slice.min_value(nums), slice.max_value(nums)"))
	testing.expect(t, strings.contains(out, "_ = virtual.growing_arena_init(&st.va)"))
	testing.expect(t, strings.contains(out, "va_alloc := virtual.growing_arena_allocator(&st.va)"))
	testing.expect(t, strings.contains(out, "tmp := virtual.growing_arena_temp_begin(&st.va)"))
	testing.expect(t, strings.contains(out, "virtual.growing_arena_temp_end(tmp)"))
	testing.expect(t, strings.contains(out, "virtual.growing_arena_free_all(&st.va)"))
	testing.expect(t, strings.contains(out, "virtual.growing_arena_destroy(&st.va)"))
	testing.expect(t, strings.contains(out, "_ = os.growing_arena_init(&st.ra)"))
	testing.expect(t, strings.contains(out, "ra_alloc := os.growing_arena_allocator(&st.ra)"))
	testing.expect(t, strings.contains(out, "rtmp := os.growing_arena_temp_begin(&st.ra)"))
	testing.expect(t, strings.contains(out, "os.growing_arena_temp_end(rtmp)"))
	testing.expect(t, strings.contains(out, "os.growing_arena_free_all(&st.ra)"))
	testing.expect(t, strings.contains(out, "os.growing_arena_destroy(&st.ra)"))
	testing.expect(t, strings.contains(out, "if st.fd >= i32(0)"))
	testing.expect(t, strings.contains(out, "st.wake[0] = i32(1)"))

	// Verify explicit vmem alias preservation for core:mem/virtual.
	src_vmem := `package vmem_test

import vmem "core:mem/virtual"

init :: proc(a: ^vmem.Arena) {
	_ = vmem.arena_init_growing(a)
	vmem.arena_destroy(a)
}
`
	out_vmem, stats_vmem, ok_vmem := run_translate(src_vmem)
	defer delete(out_vmem)
	defer stats_destroy(&stats_vmem)

	testing.expect(t, ok_vmem)
	testing.expect(t, strings.contains(out_vmem, `vmem :: #import "formula:os"`))
	testing.expect(t, strings.contains(out_vmem, "init :: proc(a: ^vmem.Growing_Arena)"))
	testing.expect(t, strings.contains(out_vmem, "_ = vmem.growing_arena_init(a)"))
	testing.expect(t, strings.contains(out_vmem, "vmem.growing_arena_destroy(a)"))
}

@(test)
test_wave4_target_constants :: proc(t: ^testing.T) {
	src := `package target_wave4

BLOCKING_CHECK :: #config(TOOLKIT_BLOCKING_CHECK, ODIN_DEBUG)
DEVTOOLS :: #config(TOOLKIT_DEVTOOLS, ODIN_DEBUG || ODIN_TEST)
SEP :: ";" when ODIN_OS == .Windows else ":"
IS_LE :: ODIN_ENDIAN == .Little

check_target :: proc() -> bool {
	when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
		return IS_LE && !ODIN_DEBUG
	}
	return false
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, strings.contains(out, `#import "base:target"`))
	testing.expect(t, strings.contains(out, "BLOCKING_CHECK :: bool(#config(TOOLKIT_BLOCKING_CHECK, #config(DEBUG, false)))"))
	testing.expect(t, strings.contains(out, "DEVTOOLS :: #config(TOOLKIT_DEVTOOLS, #config(DEBUG, false) || #config(TEST, false))"))
	testing.expect(t, strings.contains(out, "#if target.OS == .Windows {\n\tSEP :: \";\"\n} else {\n\tSEP :: \":\"\n}"))
	testing.expect(t, strings.contains(out, "IS_LE :: target.ENDIAN == .Little"))
	testing.expect(t, strings.contains(out, "#if target.OS == .Linux && target.ARCH == .amd64"))
	testing.expect(t, strings.contains(out, "return IS_LE && !#config(DEBUG, false)"))

	// Collision-safe auto-import when a local/parameter is named `target`.
	src_collide := `package target_collide

draw :: proc(target: int) -> bool {
	return target > 0 && ODIN_OS == .Linux
}
`
	out_col, stats_col, ok_col := run_translate(src_collide)
	defer delete(out_col)
	defer stats_destroy(&stats_col)

	testing.expect(t, ok_col)
	testing.expect(t, strings.contains(out_col, `fm_target :: #import "base:target"`))
	testing.expect(t, strings.contains(out_col, "return target > 0 && fm_target.OS == .Linux"))

	// Reuse existing explicit `base:target` import without duplicating.
	src_existing := `package target_existing

import tgt "base:target"

is_win :: proc() -> bool {
	return ODIN_OS == .Windows && tgt.ARCH == .amd64
}
`
	out_ex, stats_ex, ok_ex := run_translate(src_existing)
	defer delete(out_ex)
	defer stats_destroy(&stats_ex)

	testing.expect(t, ok_ex)
	testing.expect_value(t, strings.count(out_ex, `"base:target"`), 1)
	testing.expect(t, strings.contains(out_ex, "return tgt.OS == .Windows && tgt.ARCH == .amd64"))
}

@(test)
test_wave4_layer_blockers :: proc(t: ^testing.T) {
	src := `package layer_wave4

import "core:mem"
import "core:simd"
import "core:strings"
import "core:sync"

Holder :: struct {
	alloc: mem.Allocator,
	buf:   [dynamic]u8,
	raw:   [dynamic]byte,
	names: [dynamic]string,
	lock:  sync.Mutex,
}

make_alloc :: proc(a: mem.Allocator) -> mem.Allocator {
	return mem.Allocator{data = a.data, procedure = a.procedure}
}

simd_ops :: proc(a, b, c: #simd[16]u8) -> #simd[16]u8 {
	r := simd.lanes_lt(a - b, c) | simd.lanes_gt(a, b) | simd.lanes_le(a, c)
	r |= simd.lanes_ge(b, c) | simd.lanes_eq(a, c) | simd.lanes_ne(b, c)
	return r
}

string_ops :: proc(s, a, b: string, parts: []string, alloc := context.allocator) -> (string, bool) {
	c1 := strings.concatenate({a, "/", b}, context.temp_allocator)
	c2 := strings.concatenate({c1, "!"}, alloc)
	c3 := strings.concatenate(parts)
	c4, c4_ok := strings.concatenate({a, b}, alloc)
	c4, c4_ok = strings.concatenate(parts, alloc)
	c5 := strings.concatenate({a, b}, alloc) or_else "fb"
	_ = c2; _ = c3; _ = c4; _ = c4_ok; _ = c5

	r1, _ := strings.replace_all(s, "\\", "/", context.temp_allocator)
	r1, _ = strings.replace_all(r1, "-", "_")
	r2 := strings.replace_all(r1, "a", "b", alloc) or_else ""
	_ = r2

	i1 := strings.index(s, "needle")
	i2 := strings.last_index(s, "tail")
	_ = i1; _ = i2

	return strings.replace_all(s, "x", "y", alloc)
}

array_and_sync_ops :: proc(h: ^Holder, out: ^[dynamic]u8, kind: string) {
	sync.lock(&h.lock)
	defer sync.unlock(&h.lock)
	if sync.try_lock(&h.lock) {
		sync.unlock(&h.lock)
	}

	remove_range(&h.buf, 0, len(h.buf) - 1)
	remove_range(out, 1, 3)

	append(out, kind)
	append(&h.buf, "IHDR")
	append(&h.raw, kind)
	append(&h.buf, "a", "b")
	append_string(&h.buf, kind)
	append(&h.buf, u8(0))
	append(&h.names, "keep-string-elem")
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// mem.Allocator -> Allocator
	testing.expect(t, strings.contains(out, "alloc: Allocator,"))
	testing.expect(t, strings.contains(out, "make_alloc :: proc(a: Allocator) -> Allocator"))
	testing.expect(t, strings.contains(out, "return Allocator{data = a.data, procedure = a.procedure}"))

	// simd.lanes_* -> comparison operators
	testing.expect(t, strings.contains(out, "r := (a - b < c) | (a > b) | (a <= c)"))
	testing.expect(t, strings.contains(out, "r |= (b >= c) | (a == c) | (b != c)"))

	// strings.concatenate / replace_all / index / last_index
	testing.expect(t, strings.contains(out, `c1 := (strings.concatenate(context.temp_allocator, []string{a, "/", b}) or_else "")`))
	testing.expect(t, strings.contains(out, `c2 := (strings.concatenate(alloc, []string{c1, "!"}) or_else "")`))
	testing.expect(t, strings.contains(out, `c3 := (strings.concatenate(context.allocator, parts) or_else "")`))
	testing.expect(t, strings.contains(out, `c4, c4_ok := strings.concatenate(alloc, []string{a, b})`))
	testing.expect(t, strings.contains(out, `c4, c4_ok = strings.concatenate(alloc, parts)`))
	testing.expect(t, strings.contains(out, `c5 := strings.concatenate(alloc, []string{a, b}) or_else "fb"`))
	testing.expect(t, strings.contains(out, `r1, _ := strings.replace_all(context.temp_allocator, s, "\\", "/")`))
	testing.expect(t, strings.contains(out, `r1, _ = strings.replace_all(context.allocator, r1, "-", "_")`))
	testing.expect(t, strings.contains(out, `r2 := strings.replace_all(alloc, r1, "a", "b") or_else ""`))
	testing.expect(t, strings.contains(out, `i1 := strings.index_string(s, "needle")`))
	testing.expect(t, strings.contains(out, `i2 := strings.last_index_string(s, "tail")`))
	testing.expect(t, strings.contains(out, `return strings.replace_all(alloc, s, "x", "y")`))

	// sync.lock / unlock / try_lock
	testing.expect(t, strings.contains(out, "sync.mutex_lock(&h.lock)"))
	testing.expect(t, strings.contains(out, "defer sync.mutex_unlock(&h.lock)"))
	testing.expect(t, strings.contains(out, "if sync.mutex_try_lock(&h.lock)"))

	// remove_range
	testing.expect(t, strings.contains(out, "collections.array_alloc_remove_range(&h.buf, 0, h.buf.count - 1)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_remove_range(out, 1, 3)"))

	// append(&byte_arr, str_arg) and append_string
	testing.expect(t, strings.contains(out, "collections.array_alloc_append_slice(out, transmute([]u8)(kind))"))
	testing.expect(t, strings.contains(out, `collections.array_alloc_append_slice(&h.buf, transmute([]u8)("IHDR"))`))
	testing.expect(t, strings.contains(out, "collections.array_alloc_append_slice(&h.raw, transmute([]u8)(kind))"))
	testing.expect(t, strings.contains(out, `collections.array_alloc_append_slice(&h.buf, transmute([]u8)("a")); collections.array_alloc_append_slice(&h.buf, transmute([]u8)("b"))`))
	testing.expect(t, strings.contains(out, "collections.array_alloc_append_slice(&h.buf, transmute([]u8)(kind))"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_append(&h.buf, u8(0))"))
	testing.expect(t, strings.contains(out, `collections.array_alloc_append(&h.names, "keep-string-elem")`))
}

@(test)
test_wave4_import_mappings :: proc(t: ^testing.T) {
	src := `package imp_wave4

import "core:sys/posix"
import "core:c/libc"
import "core:container/queue"
import "core:crypto/sha2"
import "core:crypto/hash"
import "core:crypto/ed25519"
import "core:image/png"
import core_png "core:image/png"
import "core:image/bmp"
import "core:image/jpeg"
import "core:math/linalg"
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, len(stats.unmapped_imports), 0)
	testing.expect(t, strings.contains(out, `#import "formula:posix"`))
	testing.expect(t, strings.contains(out, `libc :: #import "formula:posix"`))
	testing.expect(t, strings.contains(out, `queue :: #import "formula:collections"`))
	testing.expect(t, strings.contains(out, `sha2 :: #import "formula:crypto"`))
	testing.expect(t, strings.contains(out, `hash :: #import "formula:crypto"`))
	testing.expect(t, strings.contains(out, `ed25519 :: #import "formula:crypto"`))
	testing.expect(t, strings.contains(out, `png :: #import "formula:image"`))
	testing.expect(t, strings.contains(out, `core_png :: #import "formula:image"`))
	testing.expect(t, strings.contains(out, `bmp :: #import "formula:image"`))
	testing.expect(t, strings.contains(out, `jpeg :: #import "formula:image"`))
	testing.expect(t, strings.contains(out, `linalg :: #import "formula:math"`))
}

@(test)
test_wave5_pop_and_context_assign :: proc(t: ^testing.T) {
	src := `package wave5_pop_ctx

import "base:runtime"

Scope :: struct {
	children: [dynamic]^Scope,
}

pop_ops :: proc(s: ^Scope) -> (int, bool) {
	nums := make([dynamic]int)
	c := pop(&s.children)
	_ = c
	n := pop(&nums)
	_ = n
	v, ok := pop_safe(&nums)
	return v, ok
}

ctx_ops :: proc(a, b: Allocator, cond: bool) {
	saved := context.allocator
	defer context.allocator = saved
	defer { context.allocator = saved }
	context.allocator = a
	context.temp_allocator = runtime.heap_allocator()
	if cond do context.allocator = b
	else do context.allocator = a
	if cond { context.allocator = b }
	for i := 0; i < 1; i += 1 do context.allocator = a
}

ctx_ops_second_proc :: proc(a: Allocator) {
	context.allocator = a
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// pop vs pop_safe
	testing.expect(t, strings.contains(out, "c := collections.array_alloc_pop_or_zero(&s.children)"))
	testing.expect(t, strings.contains(out, "n := collections.array_alloc_pop_or_zero(&nums)"))
	testing.expect(t, strings.contains(out, "v, ok := collections.array_alloc_pop(&nums)"))

	// context.<field> = <rhs>
	testing.expectf(t, strings.contains(out, "defer { _ctx_0 := context; _ctx_0.allocator = saved; context = _ctx_0 }"), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "defer { _ctx_1 := context; _ctx_1.allocator = saved; context = _ctx_1 }"))
	testing.expect(t, strings.contains(out, "_ctx_2 := context; _ctx_2.allocator = a; context = _ctx_2"))
	testing.expect(t, strings.contains(out, "_ctx_3 := context; _ctx_3.temp_allocator = os.heap_allocator(); context = _ctx_3"))
	testing.expect(t, strings.contains(out, "if cond do { _ctx_4 := context; _ctx_4.allocator = b; context = _ctx_4 }"))
	testing.expect(t, strings.contains(out, "else do { _ctx_5 := context; _ctx_5.allocator = a; context = _ctx_5 }"))
	testing.expect(t, strings.contains(out, "if cond { _ctx_6 := context; _ctx_6.allocator = b; context = _ctx_6 }"))
	testing.expect(t, strings.contains(out, "for i := 0; i < 1; i += 1 do { _ctx_7 := context; _ctx_7.allocator = a; context = _ctx_7 }"))
	// Per-proc counter resets cleanly in the second proc.
	testing.expect(t, strings.contains(out, "ctx_ops_second_proc :: proc(a: Allocator) {\n\t_ctx_0 := context; _ctx_0.allocator = a; context = _ctx_0\n}"))
}

@(test)
test_wave5_source_place_tick_runtime_os_sync_encoding :: proc(t: ^testing.T) {
	src := `package wave5_stdlib

import "base:runtime"
import "core:encoding/base64"
import b64 "core:encoding/base64"
import "core:io"
import "core:os"
import "core:sync"
import "core:time"

Doc :: struct {
	file_path: string,
	stamp:     time.Tick,
	rw:        sync.RW_Mutex,
	mu:        sync.Mutex,
	ctx:       runtime.Context,
}

g_origin: time.Tick

loc_ops :: proc(doc: ^Doc, location: runtime.Source_Code_Location, loc := #caller_location) -> string {
	here := #location()
	lit := runtime.Source_Code_Location{file_path = "a.odin"}
	_ = lit.file_path
	_ = here.file_path
	_ = doc.file_path // non-Source_Place field must stay untouched
	if len(location.file_path) > 0 {
		return location.file_path
	}
	return loc.file_path
}

tick_ops :: proc(doc: ^Doc, other_t: time.Time) -> i64 {
	now := time.tick_now()
	now2 := os.tick_now()
	lit := time.Tick{_nsec = now._nsec - g_origin._nsec}
	_ = lit._nsec + now2._nsec + doc.stamp._nsec + other_t._nsec
	return time.tick_now()._nsec + os.tick_now()._nsec
}

runtime_and_os_ops :: proc() -> runtime.Context {
	env, _ := os.environ(context.temp_allocator)
	_ = env
	c := runtime.default_context()
	context = runtime.default_context()
	return c
}

sync_rw_ops :: proc(doc: ^Doc, rwp: ^sync.RW_Mutex) {
	local_rw: sync.RW_Mutex
	sync.shared_lock(&doc.rw)
	defer sync.shared_unlock(&doc.rw)
	if sync.try_shared_lock(&local_rw) {
		sync.shared_unlock(&local_rw)
	}
	sync.lock(&doc.rw)
	defer sync.unlock(&doc.rw)
	if sync.try_lock(rwp) {
		sync.unlock(rwp)
	}
	sync.lock(&local_rw)
	sync.unlock(&local_rw)
	sync.lock(&doc.mu)
	defer sync.unlock(&doc.mu)
	if sync.try_lock(&doc.mu) {
		sync.unlock(&doc.mu)
	}
}

encoding_and_io_ops :: proc(w: io.Writer) -> (base64.Error, b64.Error) {
	_ = w
	return .None, .None
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// Source_Place .file_path -> .file
	testing.expectf(t, strings.contains(out, `lit := Source_Place{file = "a.odin"}`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "_ = lit.file"))
	testing.expect(t, strings.contains(out, "_ = here.file"))
	testing.expect(t, strings.contains(out, "_ = doc.file_path // non-Source_Place field must stay untouched"))
	testing.expect(t, strings.contains(out, "if len(location.file) > 0"))
	testing.expect(t, strings.contains(out, "return location.file"))
	testing.expect(t, strings.contains(out, "return loc.file"))

	// Tick ._nsec -> .nanoseconds
	testing.expect(t, strings.contains(out, "now := os.tick_now()"))
	testing.expect(t, strings.contains(out, "lit := time.Tick{nanoseconds = now.nanoseconds - g_origin.nanoseconds}"))
	testing.expect(t, strings.contains(out, "_ = lit.nanoseconds + now2.nanoseconds + doc.stamp.nanoseconds + other_t._nsec"))
	testing.expect(t, strings.contains(out, "return os.tick_now().nanoseconds + os.tick_now().nanoseconds"))

	// runtime.Context -> Context & runtime.default_context() -> Context{allocator = os.heap_allocator()}
	testing.expect(t, strings.contains(out, "ctx:       Context,"))
	testing.expect(t, strings.contains(out, "runtime_and_os_ops :: proc() -> Context"))
	testing.expect(t, strings.contains(out, "c := Context{allocator = os.heap_allocator(), temp_allocator = os.heap_allocator()}"))
	testing.expect(t, strings.contains(out, "context = Context{allocator = os.heap_allocator(), temp_allocator = os.heap_allocator()}"))

	// os.environ -> os.environ_list
	testing.expect(t, strings.contains(out, "env, _ := os.environ_list(context.temp_allocator)"))

	// sync.RW_Mutex vs sync.Mutex
	testing.expect(t, strings.contains(out, "sync.rw_mutex_shared_lock(&doc.rw)"))
	testing.expect(t, strings.contains(out, "defer sync.rw_mutex_shared_unlock(&doc.rw)"))
	testing.expect(t, strings.contains(out, "if sync.rw_mutex_try_shared_lock(&local_rw)"))
	testing.expect(t, strings.contains(out, "sync.rw_mutex_shared_unlock(&local_rw)"))
	testing.expect(t, strings.contains(out, "sync.rw_mutex_lock(&doc.rw)"))
	testing.expect(t, strings.contains(out, "defer sync.rw_mutex_unlock(&doc.rw)"))
	testing.expect(t, strings.contains(out, "if sync.rw_mutex_try_lock(rwp)"))
	testing.expect(t, strings.contains(out, "sync.rw_mutex_unlock(rwp)"))
	testing.expect(t, strings.contains(out, "sync.rw_mutex_lock(&local_rw)"))
	testing.expect(t, strings.contains(out, "sync.rw_mutex_unlock(&local_rw)"))
	testing.expect(t, strings.contains(out, "sync.mutex_lock(&doc.mu)"))
	testing.expect(t, strings.contains(out, "defer sync.mutex_unlock(&doc.mu)"))
	testing.expect(t, strings.contains(out, "if sync.mutex_try_lock(&doc.mu)"))
	testing.expect(t, strings.contains(out, "sync.mutex_unlock(&doc.mu)"))

	// base64.Error -> base64.Encoding_Error & io.Writer flagged
	testing.expect(t, strings.contains(out, "encoding_and_io_ops :: proc(w: io.Writer) -> (base64.Encoding_Error, b64.Encoding_Error)"))
	testing.expect_value(t, stats.flagged_counts["io_writer_unmapped"], 1)
}

@(test)
test_wave6_endian_put_arg_swap :: proc(t: ^testing.T) {
	src := `package wave6_endian

import "core:encoding/endian"
import end "core:encoding/endian"

put_u16 :: proc(buf: []u8, val: u16) {
	_ = buf
	_ = val
}

write_all :: proc(buf: []u8, order: endian.Byte_Order, a: [dynamic]u8) {
	endian.put_u16(buf[0:], .Little, u16(len(a))) // keep comment
	endian.put_u32(buf[2:], .Big, u32(123))
	endian.put_u64(buf[6:], order, 456)
	endian.put_i16(buf[14:], .Little, -1)
	endian.put_i32(buf[16:], .Little, -2)
	endian.put_i64(buf[20:], .Big, -3)
	end.put_f32(buf[28:], .Little, 1.5)
	end.put_f64(buf[32:], .Big, 2.5)
	put_u16(buf[0:], 7) // local proc must stay untouched
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["endian_put_swap_args"], 8)
	testing.expectf(t, strings.contains(out, "endian.put_u16(buf[0:], u16(a.count), .Little) // keep comment"), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "endian.put_u32(buf[2:], u32(123), .Big)"))
	testing.expect(t, strings.contains(out, "endian.put_u64(buf[6:], 456, order)"))
	testing.expect(t, strings.contains(out, "endian.put_i16(buf[14:], -1, .Little)"))
	testing.expect(t, strings.contains(out, "endian.put_i32(buf[16:], -2, .Little)"))
	testing.expect(t, strings.contains(out, "endian.put_i64(buf[20:], -3, .Big)"))
	testing.expect(t, strings.contains(out, "end.put_f32(buf[28:], 1.5, .Little)"))
	testing.expect(t, strings.contains(out, "end.put_f64(buf[32:], 2.5, .Big)"))
	testing.expect(t, strings.contains(out, "put_u16(buf[0:], 7) // local proc must stay untouched"))
}

@(test)
test_wave6_auto_cast_resolution :: proc(t: ^testing.T) {
	file_a := `package wave6_ac

import "core:sys/posix"

Wl_Interface :: struct { name: cstring }

Callback :: #type proc "c" (code: i32) -> i32

Lib :: struct {
	create:             proc "c" () -> rawptr,
	win_fn:             proc "stdcall" (x: u32) -> i32,
	cb:                 Callback,
	registry_interface: ^Wl_Interface,
	count:              u32,
}

g_lib: Lib
`
	file_b := `package wave6_ac

import "core:sys/posix"

load_lib :: proc(h: posix.Symbol_Table, l: ^Lib, raw_val: i64) -> u16 {
	t := &g_lib
	t.create = auto_cast posix.dlsym(h, "create")
	l.win_fn = auto_cast posix.dlsym(h, "win_fn")
	l.cb = auto_cast posix.dlsym(h, "cb")
	l.registry_interface = auto_cast posix.dlsym(h, "wl_registry_interface")
	l.count = auto_cast (raw_val + 1)

	Local_Proc :: #type proc "system" (n: u32) -> u32
	fn: Local_Proc = auto_cast posix.dlsym(h, "local_proc")
	fn = auto_cast posix.dlsym(h, "local_proc_2")
	_ = fn

	typed_n: i32 = auto_cast raw_val
	typed_n = auto_cast (raw_val * 2)
	_ = typed_n

	lit := Lib{count = auto_cast raw_val}
	_ = lit

	// Unknown target stays unresolved and is counted separately.
	unknown := auto_cast raw_val
	_ = unknown

	return auto_cast raw_val
}

return_proc_ptr :: proc(h: posix.Symbol_Table) -> proc "c" () -> rawptr {
	return auto_cast posix.dlsym(h, "create")
}
`
	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)

	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	inputs := [?]Source_Input{
		{filename = "a.odin", src = file_a},
		{filename = "b.odin", src = file_b},
	}
	outputs, ok := translate_package_sources(inputs[:], &opts, &stats)
	defer {
		for o in outputs do delete(o)
		delete(outputs)
	}

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	out := outputs[1]
	testing.expectf(t, strings.contains(out, `t.create = transmute(proc "c" () -> rawptr)(posix.dlsym(h, "create"))`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `l.win_fn = transmute(proc "win64" (x: u32) -> i32)(posix.dlsym(h, "win_fn"))`))
	testing.expect(t, strings.contains(out, `l.cb = transmute(Callback)(posix.dlsym(h, "cb"))`))
	testing.expect(t, strings.contains(out, `l.registry_interface = cast(^Wl_Interface)(posix.dlsym(h, "wl_registry_interface"))`))
	testing.expect(t, strings.contains(out, `l.count = cast(u32)(raw_val + 1)`))
	testing.expect(t, strings.contains(out, `fn: Local_Proc = transmute(Local_Proc)(posix.dlsym(h, "local_proc"))`))
	testing.expect(t, strings.contains(out, `fn = transmute(Local_Proc)(posix.dlsym(h, "local_proc_2"))`))
	testing.expect(t, strings.contains(out, `typed_n: i32 = cast(i32)(raw_val)`))
	testing.expect(t, strings.contains(out, `typed_n = cast(i32)(raw_val * 2)`))
	testing.expect(t, strings.contains(out, `lit := Lib{count = cast(u32)(raw_val)}`))
	testing.expect(t, strings.contains(out, `unknown := auto_cast(raw_val)`))
	testing.expect(t, strings.contains(out, `return cast(u16)(raw_val)`))
	testing.expect(t, strings.contains(out, `return transmute(proc "c" () -> rawptr)(posix.dlsym(h, "create"))`))

	testing.expect_value(t, stats.rule_counts["auto_cast_resolved"], 12)
	testing.expect_value(t, stats.rule_counts["auto_cast_unresolved"], 1)
	testing.expect_value(t, stats.flagged_counts["auto_cast_unresolved"], 1)
}

@(test)
test_wave6_f16_filepath_abs_logger_level_and_clone_to_cstring :: proc(t: ^testing.T) {
	src := `package wave6_quick

import "base:runtime"
import "core:path/filepath"
import "core:strings"

Elem :: enum u8 { f16, f32 }

Atlas :: struct {
	curves: [][4]f16,
	dyn:    [dynamic][4]f16,
	level:  runtime.Logger_Level,
}

quick_ops :: proc(p: string, ptr: rawptr, level: runtime.Logger_Level) -> cstring {
	buf := make([][4]f16, 8)
	_ = buf
	_ = size_of(f16)
	_ = transmute(f16)u16(0)
	_ = (^f16)(ptr)^
	e := Elem.f16
	if e == .f16 { _ = level }

	a1, _ := filepath.abs(p)
	a2, _ := filepath.abs(p, context.temp_allocator)
	_ = a1
	_ = a2

	c1 := strings.clone_to_cstring(p)
	_ = c1
	return strings.clone_to_cstring(p, context.temp_allocator)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// Collision-safe auto-imports
	testing.expectf(t, strings.contains(out, `#import "formula:math"`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `#import "formula:os"`))
	testing.expect(t, strings.contains(out, `#import "formula:log"`))

	// f16 -> math.Float16 without touching enum member f16 / .f16
	testing.expect(t, strings.contains(out, "Elem :: enum u8 { f16, f32 }"))
	testing.expect(t, strings.contains(out, "curves: [][4]math.Float16,"))
	testing.expect(t, strings.contains(out, "dyn:    collections.Array([4]math.Float16),"))
	testing.expect(t, strings.contains(out, "buf := memory.allocator_make_slice(context.allocator, [4]math.Float16, 8)"))
	testing.expect(t, strings.contains(out, "_ = size_of(math.Float16)"))
	testing.expect(t, strings.contains(out, "_ = transmute(math.Float16)u16(0)"))
	testing.expect(t, strings.contains(out, "_ = (^math.Float16)(ptr)^"))
	testing.expect(t, strings.contains(out, "e := Elem.f16"))
	testing.expect(t, strings.contains(out, "if e == .f16"))

	// runtime.Logger_Level -> log.Level
	testing.expect(t, strings.contains(out, "level:  log.Level,"))
	testing.expect(t, strings.contains(out, "level: log.Level) -> cstring"))

	// filepath.abs -> os.path_abs
	testing.expect(t, strings.contains(out, "a1, _ := os.path_abs(context.allocator, p)"))
	testing.expect(t, strings.contains(out, "a2, _ := os.path_abs(context.temp_allocator, p)"))

	// strings.clone_to_cstring -> strings.clone_to_cstring(alloc, s), cstring preserved
	testing.expect(t, strings.contains(out, "c1 := strings.clone_to_cstring(context.allocator, p)"))
	testing.expect(t, strings.contains(out, "return strings.clone_to_cstring(context.temp_allocator, p)"))
}

@(test)
test_wave6_auto_import_collision_safety :: proc(t: ^testing.T) {
	src := `package wave6_collide

import "base:runtime"
import "core:path/filepath"

collide :: proc(math: int, os: int, log: int, p: string, lvl: runtime.Logger_Level) -> [4]f16 {
	_ = math + os + log
	_ = lvl
	abs, _ := filepath.abs(p)
	_ = abs
	return {}
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `fm_math :: #import "formula:math"`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `fm_os :: #import "formula:os"`))
	testing.expect(t, strings.contains(out, `fm_log :: #import "formula:log"`))
	testing.expect(t, strings.contains(out, "lvl: fm_log.Level) -> [4]fm_math.Float16"))
	testing.expect(t, strings.contains(out, "abs, _ := fm_os.path_abs(context.allocator, p)"))
}

@(test)
test_wave7_os_env_and_slice_clone :: proc(t: ^testing.T) {
	src := `package wave7_os_slice

import "core:os"
import "core:slice"
import "base:runtime"

env_and_slice :: proc(alloc: runtime.Allocator, items: []int) -> []int {
	a := os.get_env("HOME")
	b := os.get_env("PATH", context.temp_allocator)
	c := os.get_env(key = "USER", allocator = alloc)
	v1, ok1 := os.lookup_env("CI")
	v2, ok2 := os.lookup_env("TERM", alloc)
	_, _, _, _, _, _, _ = a, b, c, v1, ok1, v2, ok2

	s1 := slice.clone(items)
	s2 := slice.clone(items, alloc)
	s3, err3 := slice.clone(items, alloc)
	s4: []int
	err4: runtime.Allocator_Error
	s4, err4 = slice.clone(items, context.temp_allocator)
	s5 := slice.clone(items, alloc) or_else nil
	delete(s1)
	_, _, _, _, _, _ = s2, s3, err3, s4, err4, s5
	return slice.clone(items, alloc)
}

clone_two_ret :: proc(items: []int, alloc: runtime.Allocator) -> ([]int, bool) {
	return slice.clone(items, alloc)
}

clone_or_return :: proc(items: []int, alloc: runtime.Allocator) -> (out: []int, ok: bool) {
	out = slice.clone(items, alloc) or_return
	return out, true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	testing.expectf(t, strings.contains(out, `a := os.get_env(context.allocator, "HOME")`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `b := os.get_env(context.temp_allocator, "PATH")`))
	testing.expect(t, strings.contains(out, `c := os.get_env(alloc, "USER")`))
	testing.expect(t, strings.contains(out, `v1, ok1 := os.lookup_env(context.allocator, "CI")`))
	testing.expect(t, strings.contains(out, `v2, ok2 := os.lookup_env(alloc, "TERM")`))

	testing.expect(t, strings.contains(out, `s1 := slice.clone_or_nil(context.allocator, items)`))
	testing.expect(t, strings.contains(out, `s2 := slice.clone_or_nil(alloc, items)`))
	testing.expect(t, strings.contains(out, `s3, err3 := slice.clone(alloc, items)`))
	testing.expect(t, strings.contains(out, `s4, err4 = slice.clone(context.temp_allocator, items)`))
	testing.expect(t, strings.contains(out, `s5 := slice.clone(alloc, items) or_else nil`))
	testing.expect(t, strings.contains(out, `memory.allocator_free_slice(context.allocator, s1)`))
	testing.expect(t, strings.contains(out, `return slice.clone_or_nil(alloc, items)`))
	testing.expect(t, strings.contains(out, `return slice.clone(alloc, items)`))
	testing.expect(t, strings.contains(out, `out = slice.clone(alloc, items) or_return`))
}

@(test)
test_wave7_clear_strings_write_and_time :: proc(t: ^testing.T) {
	src := `package wave7_misc

import "base:runtime"
import "core:strings"
import "core:time"

misc :: proc(a: ^[dynamic]int, b: ^strings.Builder, now: time.Time) -> i64 {
	clear_dynamic_array(a)
	runtime.clear_dynamic_array(a)
	strings.write_u64(b, 42)
	strings.write_i64(b, -7)
	return time.time_to_unix(now)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `#import "formula:collections"`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "collections.array_alloc_clear(a)"))
	testing.expect_value(t, strings.count(out, "collections.array_alloc_clear(a)"), 2)
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_uint(b, u64(42))"))
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_int(b, i64(-7))"))
	testing.expect(t, strings.contains(out, "return time.time_unix_seconds(now)"))
}

@(test)
test_wave7_json_parse_and_object_tracking :: proc(t: ^testing.T) {
	src := `package wave7_json

import "core:encoding/json"
import "base:runtime"

Holder :: struct {
	obj: json.Object,
}

read_json :: proc(raw: string, bytes: []u8, alloc: runtime.Allocator, p: json.Object, h: ^Holder) -> (val: json.Value, ok: bool) {
	v1, _ := json.parse_string(raw)
	v2, _ := json.parse_string(raw, parse_integers = true, allocator = alloc)
	v3, _ := json.parse_string(raw, .JSON, true, alloc)
	v4, _ := json.parse(bytes, parse_integers = true, allocator = context.temp_allocator)
	_, _, _ = v2, v3, v4

	obj, is_obj := v1.(json.Object)
	if !is_obj { return nil, false }
	cur := obj["a"] or_else nil
	got, found := obj["b"]
	has_c := "c" in obj
	no_d := "d" not_in p
	n := len(obj)
	sub, has_sub := h.obj["nested"].(json.Object)
	if has_sub {
		_ = sub["leaf"]
	}
	root := v1.(json.Object) or_return
	nodes := root["nodes"].(json.Object) or_return
	_ = nodes["first"]

	switch x in v1 {
	case json.Object:
		for k, item in x {
			_, _ = k, item
		}
		_ = x["inside_switch"] or_else nil
	}

	_, _, _, _, _ = cur, got, found, has_c, no_d
	_ = n
	return obj["ret"] or_return, true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	testing.expectf(t, strings.contains(out, `v1, _ := json.parse_value(context.allocator, transmute([]u8)(raw))`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, `v2, _ := json.parse_value(alloc, transmute([]u8)(raw))`))
	testing.expect(t, strings.contains(out, `v3, _ := json.parse_value(alloc, transmute([]u8)(raw))`))
	testing.expect(t, strings.contains(out, `v4, _ := json.parse_value(context.temp_allocator, bytes)`))

	testing.expect(t, strings.contains(out, `cur := json.object_get(&obj, "a") or_else nil`))
	testing.expect(t, strings.contains(out, `got, found := json.object_get(&obj, "b")`))
	testing.expect(t, strings.contains(out, `has_c := json.object_has(&obj, "c")`))
	testing.expect(t, strings.contains(out, `no_d := !json.object_has(&p, "d")`))
	testing.expect(t, strings.contains(out, `n := obj.count`))
	testing.expect(t, strings.contains(out, `sub, has_sub := (json.object_get(&h.obj, "nested") or_else nil).(json.Object)`))
	testing.expect(t, strings.contains(out, `_ = (json.object_get(&sub, "leaf") or_else nil)`))
	testing.expect(t, strings.contains(out, `nodes := (json.object_get(&root, "nodes") or_else nil).(json.Object) or_return`))
	testing.expect(t, strings.contains(out, `_ = (json.object_get(&nodes, "first") or_else nil)`))
	testing.expect(t, strings.contains(out, `for _me0 in x.entries { if _me0.state != .Occupied do continue; k := _me0.key; item := _me0.value;`))
	testing.expect(t, strings.contains(out, `_ = json.object_get(&x, "inside_switch") or_else nil`))
	testing.expect(t, strings.contains(out, `return json.object_get(&obj, "ret") or_return, true`))
}

@(test)
test_wave7_mem_dynamic_arena_and_top_level_when :: proc(t: ^testing.T) {
	src := `package wave7_arena_when

import "core:mem"

SYSTEM_RASTERIZER :: false
@(private = "file") FONT_BACKEND_DEFAULT :: "dwrite" when SYSTEM_RASTERIZER else "native"
DEFAULT_TEXT_RENDERER :: #config(FONT_TEXT_RENDERER, "atlas" when SYSTEM_RASTERIZER else "slug") // preserve comment
@(private) ARCH_STR :: "x86_64" when ODIN_ARCH == .amd64 else "aarch64" when ODIN_ARCH == .arm64 else ""

use_arena :: proc(os: int, heap: mem.Allocator) {
	_ = os
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, heap, heap, 4096, 2048, 16)
	defer mem.dynamic_arena_destroy(&arena)
	a := mem.dynamic_arena_allocator(&arena)
	_ = a
	mem.dynamic_arena_reset(&arena)
	mem.dynamic_arena_free_all(&arena)

	small: mem.Dynamic_Arena
	mem.dynamic_arena_init(&small, heap, heap)
	mem.dynamic_arena_destroy(&small)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// Collision-safe auto-import of formula:os because param is named `os`.
	testing.expectf(t, strings.contains(out, `fm_os :: #import "formula:os"`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "arena: fm_os.Growing_Arena"))
	testing.expect(t, strings.contains(out, "fm_os.growing_arena_init(&arena, 4096)"))
	testing.expect(t, strings.contains(out, "defer fm_os.growing_arena_destroy(&arena)"))
	testing.expect(t, strings.contains(out, "a := fm_os.growing_arena_allocator(&arena)"))
	testing.expect(t, strings.contains(out, "fm_os.growing_arena_free_all(&arena)"))
	testing.expect_value(t, strings.count(out, "fm_os.growing_arena_free_all(&arena)"), 2)
	testing.expect(t, strings.contains(out, "fm_os.growing_arena_init(&small)"))

	// Top-level const ternary when expansion with comment preservation.
	testing.expect(t, strings.contains(out, "#if SYSTEM_RASTERIZER {\n\t@(private = \"file\") FONT_BACKEND_DEFAULT :: \"dwrite\"\n} else {\n\t@(private = \"file\") FONT_BACKEND_DEFAULT :: \"native\"\n}"))
	testing.expect(t, strings.contains(out, "#if SYSTEM_RASTERIZER {\n\tDEFAULT_TEXT_RENDERER :: #config(FONT_TEXT_RENDERER, \"atlas\")\n} else {\n\tDEFAULT_TEXT_RENDERER :: #config(FONT_TEXT_RENDERER, \"slug\")\n} // preserve comment"))
	testing.expect(t, strings.contains(out, "#if target.ARCH == .amd64 {\n\t@(private) ARCH_STR :: \"x86_64\"\n} else #if target.ARCH == .arm64 {\n\t@(private) ARCH_STR :: \"aarch64\"\n} else {\n\t@(private) ARCH_STR :: \"\"\n}"))
}

@(test)
test_wave8_multi_return_container_tracking :: proc(t: ^testing.T) {
	src := `package wave8_multi_ret

Contour :: struct {
	start: int,
}

make_both :: proc() -> (points: [dynamic][2]f32, contours: [dynamic]Contour) {
	points = make([dynamic][2]f32)
	contours = make([dynamic]Contour)
	return
}

make_pair :: proc() -> ([dynamic]u8, map[string]int, bool) {
	return make([dynamic]u8), make(map[string]int), true
}

make_grouped :: proc() -> (a, b: [dynamic]int) {
	return make([dynamic]int), make([dynamic]int)
}

use_all :: proc() -> (ok: bool) {
	points, contours := make_both()
	ps := points[:]
	cs := contours[:]
	p0 := points[0]
	c0 := contours[0]
	n := len(points) + len(contours)
	for c in contours {
		_ = c
	}
	delete(points)
	delete(contours)

	buf, tbl := make_pair() or_return
	nb := len(buf)
	tbl["k"] = 7
	v, found := tbl["k"]
	delete(buf)
	delete(tbl)

	x, y := make_grouped()
	_ = x[0] + y[0]

	_, _, _, _, _, _, _ = ps, cs, p0, c0, n, nb, v
	_ = found
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	testing.expectf(t, strings.contains(out, "ps := collections.array_alloc_slice(&points)"), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "cs := collections.array_alloc_slice(&contours)"))
	testing.expect(t, strings.contains(out, "p0 := points.data[0]"))
	testing.expect(t, strings.contains(out, "c0 := contours.data[0]"))
	testing.expect(t, strings.contains(out, "n := points.count + contours.count"))
	testing.expect(t, strings.contains(out, "for c in collections.array_alloc_slice(&contours)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_destroy(&points)"))
	testing.expect(t, strings.contains(out, "collections.array_alloc_destroy(&contours)"))
	testing.expect(t, strings.contains(out, "nb := buf.count"))
	testing.expect(t, strings.contains(out, `collections.map_alloc_set(&tbl, "k", 7)`))
	testing.expect(t, strings.contains(out, `v, found := collections.map_alloc_get(&tbl, "k")`))
	testing.expect(t, strings.contains(out, "collections.array_alloc_destroy(&buf)"))
	testing.expect(t, strings.contains(out, "collections.map_alloc_destroy(&tbl)"))
	testing.expect(t, strings.contains(out, "_ = x.data[0] + y.data[0]"))
}

@(test)
test_wave8_json_array_tracking :: proc(t: ^testing.T) {
	src := `package wave8_json_array

import "core:encoding/json"

Other_Array :: struct {
	data: []int,
}

read_arr :: proc(v: json.Value, o: json.Object) {
	arr, ok := v.(json.Array)
	if ok {
		first := arr[0]
		all := arr[:]
		sub := arr[1:3]
		n := len(arr)
		for m in arr {
			_ = m
		}
		for m, i in arr {
			_, _ = m, i
		}
		_, _, _, _ = first, all, sub, n
	}

	nodes, _ := o["nodes"].(json.Array)
	for n, idx in nodes {
		_, _ = n, idx
	}
	_ = nodes[0]
	_ = len(nodes)

	for group in ([2]json.Array{arr, nodes}) {
		_ = len(group)
		for elem in group {
			_ = elem
		}
	}

	switch cur in v {
	case json.Array:
		_ = cur[0]
		_ = cur[:]
		_ = len(cur)
		for item, k in cur {
			_, _ = item, k
		}
	}

	switch &cur_ref in v {
	case json.Array:
		_ = cur_ref[0]
		_ = cur_ref[:]
		_ = len(cur_ref)
		for item in cur_ref {
			_ = item
		}
	}
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	testing.expectf(t, strings.contains(out, "first := arr.data[0]"), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "all := json.array_slice(&arr)"))
	testing.expect(t, strings.contains(out, "sub := json.array_slice(&arr)[1:3]"))
	testing.expect(t, strings.contains(out, "n := arr.count"))
	testing.expect(t, strings.contains(out, "for m in json.array_slice(&arr)"))
	testing.expect(t, strings.contains(out, "for m, i in json.array_slice(&arr)"))
	testing.expect(t, strings.contains(out, `nodes, _ := (json.object_get(&o, "nodes") or_else nil).(json.Array)`))
	testing.expect(t, strings.contains(out, "for n, idx in json.array_slice(&nodes)"))
	testing.expect(t, strings.contains(out, "_ = nodes.data[0]"))
	testing.expect(t, strings.contains(out, "_ = nodes.count"))
	testing.expect(t, strings.contains(out, "_ = group.count"))
	testing.expect(t, strings.contains(out, "for elem in json.array_slice(&group)"))
	testing.expect(t, strings.contains(out, "_ = cur.data[0]"))
	testing.expect(t, strings.contains(out, "_ = json.array_slice(&cur)"))
	testing.expect(t, strings.contains(out, "_ = cur.count"))
	testing.expect(t, strings.contains(out, "for item, k in json.array_slice(&cur)"))
	testing.expect(t, strings.contains(out, "_ = cur_ref.data[0]"))
	testing.expect(t, strings.contains(out, "_ = json.array_slice(cur_ref)"))
	testing.expect(t, strings.contains(out, "_ = cur_ref.count"))
	testing.expect(t, strings.contains(out, "for item in json.array_slice(cur_ref)"))
}

@(test)
test_wave8_os_queue_logger_mem_and_vpp_reserved :: proc(t: ^testing.T) {
	src := `package log

import "core:os"
import "core:container/queue"
import "core:mem"
import "base:runtime"

@(private) VPP_RESERVED :: 16 when size_of(rawptr) == 8 else 19
@(private) STR_CONST :: "a" when size_of(rawptr) == 8 else "b"

VA_Buf :: struct {
	va_reserved: [VPP_RESERVED]u32,
}

Holder :: struct {
	q: queue.Queue(int),
}

run_ops :: proc(dir: string, alloc: runtime.Allocator, opts: runtime.Logger_Options, dst, src: rawptr, n: int, h: ^Holder, qp: ^queue.Queue(int)) -> bool {
	_ = opts
	if !os.exists(dir) {
		return false
	}
	e1, _ := os.read_all_directory_by_path(dir)
	e2, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	e3, _ := os.read_all_directory_by_path(dir, alloc)
	e4, _ := os.read_all_directory_by_path(dir, allocator = alloc)
	_, _, _, _ = e1, e2, e3, e4

	q1: queue.Queue(int)
	queue.init(&q1)
	queue.init(&q1, 32)
	queue.init(&q1, alloc)
	queue.init(&h.q, 64, alloc)
	queue.push_back(&h.q, 42)
	v := queue.pop_front(&h.q)
	n1 := queue.len(h.q)
	n2 := queue.len(qp)
	n3 := queue.len(&q1)
	queue.clear(&q1)
	queue.destroy(&h.q)
	queue.destroy(&q1)

	mem.copy(dst, src, n)
	_, _, _, _ = v, n1, n2, n3
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	// Collision-safe auto-import of formula:log because package is named `log`.
	testing.expectf(t, strings.contains(out, `fm_log :: #import "formula:log"`), "got:\n%s", out)
	testing.expect(t, strings.contains(out, "opts: fm_log.Options"))

	// Integer ternary when constant stays Pass-1 constant; string ternary when still expands.
	testing.expect(t, strings.contains(out, "@(private) VPP_RESERVED :: 16 #if size_of(rawptr) == 8 else 19"))
	testing.expect(t, strings.contains(out, "va_reserved: [VPP_RESERVED]u32,"))
	testing.expect(t, strings.contains(out, "#if size_of(rawptr) == 8 {\n\t@(private) STR_CONST :: \"a\"\n} else {\n\t@(private) STR_CONST :: \"b\"\n}"))

	// os.exists and os.read_all_directory_by_path.
	testing.expect(t, strings.contains(out, "if !os.path_exists(dir)"))
	testing.expect(t, strings.contains(out, "e1, _ := os.read_directory_entries_err(context.allocator, dir)"))
	testing.expect(t, strings.contains(out, "e2, _ := os.read_directory_entries_err(context.temp_allocator, dir)"))
	testing.expect(t, strings.contains(out, "e3, _ := os.read_directory_entries_err(alloc, dir)"))
	testing.expect(t, strings.contains(out, "e4, _ := os.read_directory_entries_err(alloc, dir)"))

	// queue.* lowering.
	testing.expect(t, strings.contains(out, `queue :: #import "formula:collections"`))
	testing.expect(t, strings.contains(out, "queue.queue_init(&q1, context.allocator)"))
	testing.expect(t, strings.contains(out, "queue.queue_init(&q1, context.allocator, 32)"))
	testing.expect(t, strings.contains(out, "queue.queue_init(&q1, alloc)"))
	testing.expect(t, strings.contains(out, "queue.queue_init(&h.q, alloc, 64)"))
	testing.expect(t, strings.contains(out, "queue.queue_push_back(&h.q, 42)"))
	testing.expect(t, strings.contains(out, "v := queue.queue_pop_front_or_zero(&h.q)"))
	testing.expect(t, strings.contains(out, "n1 := queue.queue_len(&h.q)"))
	testing.expect(t, strings.contains(out, "n2 := queue.queue_len(qp)"))
	testing.expect(t, strings.contains(out, "n3 := queue.queue_len(&q1)"))
	testing.expect(t, strings.contains(out, "queue.queue_clear(&q1)"))
	testing.expect(t, strings.contains(out, "queue.queue_destroy(&h.q)"))
	testing.expect(t, strings.contains(out, "queue.queue_destroy(&q1)"))

	// mem.copy -> mem.copy_mem.
	testing.expect(t, strings.contains(out, "mem.copy_mem(dst, src, n)"))
}

@(test)
test_wave9_imports_and_builtin_strip :: proc(t: ^testing.T) {
	src := `package img_test

import "base:builtin"
import "core:crypto/legacy/sha1"
import "core:crypto/legacy/md5"
import "core:odin/tokenizer"

State :: struct {
	body: [dynamic]u8,
}

resize :: proc(x: int) -> int { return x }

work :: proc(s: ^State, a, b: int) -> int {
	_ = builtin.resize(&s.body, a)
	return builtin.min(a, b)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_builtin_import"], 1)
	testing.expect_value(t, stats.rule_counts["strip_builtin_qualifier"], 1)
	testing.expect_value(t, len(stats.unmapped_imports), 0)

	testing.expect(t, !strings.contains(out, `base:builtin`))
	testing.expect(t, strings.contains(out, `sha1 :: #import "formula:crypto"`))
	testing.expect(t, strings.contains(out, `md5 :: #import "formula:crypto"`))
	testing.expect(t, !strings.contains(out, `core:odin/tokenizer`))
	testing.expect(t, !strings.contains(out, `formula:lexer`))
	testing.expect(t, strings.contains(out, `_ = collections.array_alloc_resize(&s.body, a)`))
	testing.expect(t, strings.contains(out, `return min(a, b)`))
}

@(test)
test_wave9_logger_queue_front_and_json_parse_error :: proc(t: ^testing.T) {
	src := `package wave9_demo

import "base:runtime"
import "core:container/queue"
import "core:encoding/json"

make_logger :: proc(l: runtime.Logger) -> runtime.Logger {
	return runtime.Logger{procedure = l.procedure, data = l.data}
}

peek_queue :: proc(q: ^queue.Queue(int)) -> int {
	return queue.front(q)
}

parse_checks :: proc(text: string, raw: []u8) -> bool {
	root, err := json.parse_string(text, parse_integers = true, allocator = context.temp_allocator)
	if err != .None { return false }
	if err == .None { _ = root }
	v, perr := json.parse(raw, allocator = context.temp_allocator)
	if perr != nil { return false }
	if nil == perr { _ = v }
	if .None != perr { return false }
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["runtime_logger_to_prelude"], 3)
	testing.expect_value(t, stats.rule_counts["json_parse_error_cmp"], 5)

	testing.expect(t, strings.contains(out, "make_logger :: proc(l: Logger) -> Logger"))
	testing.expect(t, strings.contains(out, "return Logger{procedure = l.procedure, data = l.data}"))
	testing.expect(t, strings.contains(out, "return queue.queue_front(q)"))
	testing.expect(t, strings.contains(out, "if err.kind != .None"))
	testing.expect(t, strings.contains(out, "if err.kind == .None"))
	testing.expect(t, strings.contains(out, "if perr.kind != .None"))
	testing.expect(t, strings.contains(out, "if .None == perr.kind"))
	testing.expect(t, strings.contains(out, "if .None != perr.kind"))
}

@(test)
test_wave9_posix_auto_cast_and_proc_field_return :: proc(t: ^testing.T) {
	src := `package wave9_posix

import "core:sys/posix"

Quad :: struct {
	p: [3][2]f32,
}

Outline :: struct {
	quads: [dynamic]Quad,
}

Colr_Source :: struct {
	outline: proc(user: rawptr, gid: u16) -> ^Outline,
	user:    rawptr,
}

Walk :: struct {
	src: Colr_Source,
}

fill_glyph :: proc(w: ^Walk, gid: u16) -> int {
	o := w.src.outline(w.src.user, gid)
	total := 0
	if o != nil && len(o.quads) > 0 {
		for q in o.quads {
			total += len(q.p)
		}
	}
	return total
}

send_and_signals :: proc(payload: int) {
	control: [8]u64
	cmsg := (^posix.cmsghdr)(&control[0])
	cmsg.cmsg_len = auto_cast (size_of(posix.cmsghdr) + payload)
	msg := posix.msghdr{msg_control = &control[0], msg_controllen = auto_cast ((size_of(posix.cmsghdr) + payload + 7) &~ 7)}
	_ = msg
	old: posix.sigaction_t
	if old.sa_handler == auto_cast posix.SIG_DFL {
		posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	}
	dfl: posix.sigaction_t
	dfl.sa_handler = auto_cast posix.SIG_DFL
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["auto_cast_unresolved"], 0)
	testing.expect_value(t, stats.rule_counts["auto_cast_resolved"], 5)

	testing.expect(t, strings.contains(out, "o.quads.count > 0"))
	testing.expect(t, strings.contains(out, "for q in collections.array_alloc_slice(&o.quads)"))
	testing.expect(t, strings.contains(out, "cmsg.cmsg_len = cast(uint)(size_of(posix.cmsghdr) + payload)"))
	testing.expect(t, strings.contains(out, "msg_controllen = cast(uint)((size_of(posix.cmsghdr) + payload + 7) &~ 7)"))
	testing.expect(t, strings.contains(out, "old.sa_handler == cast(rawptr)(posix.SIG_DFL)"))
	testing.expect(t, strings.contains(out, "posix.signal(.SIGPIPE, cast(rawptr)(posix.SIG_IGN))"))
	testing.expect(t, strings.contains(out, "dfl.sa_handler = cast(rawptr)(posix.SIG_DFL)"))
}

@(test)
test_wave9_vector_swizzles :: proc(t: ^testing.T) {
	src := `package paint_test

Palette :: struct {
	rgb: [256][3]u8,
}

resample_pixel :: proc(rect: [4]f32, a: f32, rgb: [3]f32, pal: ^Palette) -> ([4]f32, [2]f32) {
	sum: [4]f32
	sum.a = clamp(sum.a, 0, 1)
	sum.rgb = {clamp(sum.r, 0, sum.a), clamp(sum.g, 0, sum.a), clamp(sum.b, 0, sum.a)}
	c := (rect.xy + rect.zw) * 0.5
	sum.rgb = rgb * a + sum.rgb * (1 - a)
	pal.rgb[0] = {1, 2, 3}
	return sum, c
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["swizzle_assign_comp_lit"], 1)
	testing.expect_value(t, stats.rule_counts["swizzle_assign_expr"], 1)
	testing.expect_value(t, stats.rule_counts["swizzle_read"], 3)

	testing.expect(t, strings.contains(out, "sum.a = clamp(sum.a, 0, 1)"))
	testing.expect(t, strings.contains(out, "sum[0], sum[1], sum[2] = clamp(sum.r, 0, sum.a), clamp(sum.g, 0, sum.a), clamp(sum.b, 0, sum.a)"))
	testing.expect(t, strings.contains(out, "c := (([2]f32{rect[0], rect[1]}) + ([2]f32{rect[2], rect[3]})) * 0.5"))
	testing.expect(t, strings.contains(out, "_sw_0 := rgb * a + ([3]f32{sum[0], sum[1], sum[2]}) * (1 - a); sum[0], sum[1], sum[2] = _sw_0[0], _sw_0[1], _sw_0[2]"))
	// Struct field named `rgb` must remain untouched.
	testing.expect(t, strings.contains(out, "pal.rgb[0] = {1, 2, 3}"))
}

@(test)
test_wave9_cross_package_struct_fields :: proc(t: ^testing.T) {
	tmp_base, tmp_err := os.temp_dir(context.allocator)
	testing.expect(t, tmp_err == nil)
	defer delete(tmp_base)
	root, _ := filepath.join({tmp_base, "odin2fm_wave9_cross_pkg_test"}, context.allocator)
	defer delete(root)
	_ = os.remove_all(root)
	defer _ = os.remove_all(root)

	src_root, _ := filepath.join({root, "src"}, context.allocator)
	defer delete(src_root)
	dst_root, _ := filepath.join({root, "out"}, context.allocator)
	defer delete(dst_root)
	dbus_dir, _ := filepath.join({src_root, "dbus"}, context.allocator)
	defer delete(dbus_dir)
	secrets_dir, _ := filepath.join({src_root, "secrets"}, context.allocator)
	defer delete(secrets_dir)

	testing.expect(t, os.make_directory_all(dbus_dir) == nil)
	testing.expect(t, os.make_directory_all(secrets_dir) == nil)

	dbus_src := `package dbus

Writer :: struct {
	buf:  [dynamic]u8,
	base: int,
}

body_writer :: proc() -> Writer {
	return Writer{buf = make([dynamic]u8)}
}
`
	secrets_src := `package tk_secrets

import "../dbus"

use_writer :: proc(p: ^dbus.Writer) -> ([]u8, int) {
	w := dbus.body_writer()
	return w.buf[:], len(p.buf)
}
`
	dbus_file, _ := filepath.join({dbus_dir, "marshal.odin"}, context.allocator)
	defer delete(dbus_file)
	secrets_file, _ := filepath.join({secrets_dir, "secrets.odin"}, context.allocator)
	defer delete(secrets_file)

	testing.expect(t, os.write_entire_file(dbus_file, transmute([]u8)dbus_src) == nil)
	testing.expect(t, os.write_entire_file(secrets_file, transmute([]u8)secrets_src) == nil)

	imap, imap_ok := import_map_build("")
	defer delete(imap)
	testing.expect(t, imap_ok)

	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	ok := convert_path(src_root, dst_root, &opts, &stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)

	out_secrets_file, _ := filepath.join({dst_root, "secrets", "secrets.fm"}, context.allocator)
	defer delete(out_secrets_file)
	raw_out, read_err := os.read_entire_file(out_secrets_file, context.allocator)
	defer delete(raw_out)
	testing.expect(t, read_err == nil)

	out_str := string(raw_out)
	testing.expectf(t, strings.contains(out_str, "collections.array_alloc_slice(&w.buf)"), "got:\n%s", out_str)
	testing.expectf(t, strings.contains(out_str, "p.buf.count"), "got:\n%s", out_str)
}

@(test)
test_wave10_is_test_odin_file_platform_suffixes :: proc(t: ^testing.T) {
	testing.expect(t, is_test_odin_file("foo_test.odin"))
	testing.expect(t, is_test_odin_file("isolation_test_linux.odin"))
	testing.expect(t, is_test_odin_file("trust_test_windows.odin"))
	testing.expect(t, is_test_odin_file("foo_test_darwin.odin"))
	testing.expect(t, is_test_odin_file("foo_test_unix.odin"))
	testing.expect(t, is_test_odin_file("foo_test_other.odin"))
	testing.expect(t, !is_test_odin_file("test_helper.odin"))
	testing.expect(t, !is_test_odin_file("testing.odin"))
	testing.expect(t, !is_test_odin_file("latest.odin"))
	testing.expect(t, !is_test_odin_file("foo_test.txt"))
}

@(test)
test_wave10_inject_at_queue_pop_and_make_err :: proc(t: ^testing.T) {
	src := `package wave10_a

import "base:runtime"
import "core:container/queue"

Stop :: struct {
	t: f32,
}

work :: proc(alloc: runtime.Allocator, n: int, q: ^queue.Queue(int), hdr: []u8) -> bool {
	order := make([dynamic]int, 0, n, alloc)
	inject_at(&order, 0, 7)
	raw := make([dynamic]u8, 0, 8, alloc)
	inject_at(&raw, 0, ..hdr)

	a := queue.pop_front(q)
	b, ok := queue.pop_front_safe(q)
	_, _, _ = a, b, ok

	stops, err := make([dynamic]Stop, 0, n, alloc)
	if err != nil { return false }
	stops, err = make([dynamic]Stop, n, alloc)
	if nil != err { return false }
	_ = stops
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["inject_at_dynamic_array"], 1)
	testing.expect_value(t, stats.flagged_counts["inject_at_spread"], 1)
	testing.expect_value(t, stats.rule_counts["make_dynamic_array_err"], 2)
	testing.expect_value(t, stats.rule_counts["allocator_error_nil_to_none"], 2)

	testing.expectf(t, strings.contains(out, "collections.array_alloc_inject_at(&order, 0, 7)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "a := queue.queue_pop_front_or_zero(q)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "b, ok := queue.queue_pop_front(q)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "stops, err := collections.array_alloc_make_err(alloc, Stop, 0, n)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err != .None { return false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "stops, err = collections.array_alloc_make_err(alloc, Stop, n)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if .None != err { return false }"), "got:\n%s", out)
}

@(test)
test_wave10_strings_bytes_builder_and_target_os :: proc(t: ^testing.T) {
	src := `package wave10_b

import "base:runtime"
import "core:bytes"
import "core:strings"

Systems :: bit_set[runtime.Odin_OS_Type]

check_target :: proc(target: runtime.Odin_OS_Type, p: string, cs: cstring, data: []u8, boundary: string, alloc: runtime.Allocator) -> ([]u8, string, []string, bool) {
	t := strings.trim(p, "/")
	s := strings.clone_from_cstring(cs, alloc)
	parts := strings.split_n(t, "/", 2, context.temp_allocator)
	b := strings.builder_make(0, 16, alloc)
	strings.write_string(&b, s)
	has_b := len(b.buf) > 0 && bytes.contains(data, transmute([]u8)boundary) && bytes.index_byte(data, 0) >= 0
	_ = target
	return b.buf[:], s, parts, has_b
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	// Parameter is named `target`, so base:target must auto-import as `fm_target`.
	testing.expectf(t, strings.contains(out, `fm_target :: #import "base:target"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "Systems :: bit_set[fm_target.Os]"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "target: fm_target.Os"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `t := strings.trim_cutset(p, "/")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s := strings.clone_or_empty(alloc, string(cs))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `parts := strings.split_n_alloc(context.temp_allocator, t, "/", 2)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "b.length > 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "strings.contains(transmute(string)(data), boundary)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "strings.index_byte(transmute(string)(data), 0)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return strings.allocator_builder_to_bytes(&b), s, parts, has_b"), "got:\n%s", out)
}

@(test)
test_wave10_fmt_value_enum_json_error_and_rvalue_range :: proc(t: ^testing.T) {
	src := `package wave10_c

import "core:encoding/json"
import "core:fmt"
import "core:strings"

Gradient_Kind :: enum u8 {
	Linear,
	Radial,
}

Gradient :: struct {
	kind: Gradient_Kind,
}

make_items :: proc() -> [dynamic]int {
	return make([dynamic]int)
}

dump :: proc(text: string, g: Gradient, sb: ^strings.Builder, mode: u8) -> string {
	root, err := json.parse_string(text, allocator = context.temp_allocator)
	if err != .None { return fmt.tprintf("not JSON: %v", err) }
	_ = root
	fmt.sbprintf(sb, "%v %v", g.kind, Gradient_Kind(mode))
	for x in make_items() {
		_ = x
	}
	return ""
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["fmt_value_json_parse_error"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_enum"], 2)
	testing.expect_value(t, stats.rule_counts["for_in_dynamic_array_rvalue"], 1)

	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.temp_allocator, "not JSON: %v", fmt.value(int(err.kind)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_builder(sb, "%v %v", fmt.value((proc "contextless" (_v: Gradient_Kind) -> string { #partial switch _v { case .Linear: return "Linear"; case .Radial: return "Radial"; }; return "" })(g.kind)), fmt.value((proc "contextless" (_v: Gradient_Kind) -> string { #partial switch _v { case .Linear: return "Linear"; case .Radial: return "Radial"; }; return "" })(Gradient_Kind(mode))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ra_0 := make_items(); for x in collections.array_alloc_slice(&_ra_0)"), "got:\n%s", out)
}

@(test)
test_wave10_vulkan_platform_imports_and_subtarget :: proc(t: ^testing.T) {
	src := `package vulkan

import "core:c"

import win32 "core:sys/windows"
_ :: win32

import "vendor:x11/xlib"
_ :: xlib

import android "core:sys/android"
_ :: android

when ODIN_OS == .Windows {
	DWORD :: win32.DWORD
} else {
	DWORD :: u32
}

when xlib.IS_SUPPORTED {
	XlibDisplay :: xlib.Display
} else {
	XlibDisplay :: struct {}
}

when ODIN_PLATFORM_SUBTARGET == .Android {
	ANativeWindow :: android.ANativeWindow
} else {
	ANativeWindow :: struct {}
}

IS_NOT_ANDROID :: ODIN_PLATFORM_SUBTARGET != .Android
IS_DEFAULT     :: ODIN_PLATFORM_SUBTARGET == .Default

Accel_Inst :: struct {
	using _: bit_field u32 { a: u32 | 24, b: u32 | 8 },
	using _: bit_field u32 { c: u32 | 24, d: u32 | 8 },
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_unsupported_platform_import"], 2)
	testing.expect_value(t, stats.rule_counts["strip_dropped_import_discard"], 2)
	testing.expect_value(t, stats.rule_counts["xlib_is_supported_false"], 1)
	testing.expect_value(t, stats.rule_counts["odin_platform_subtarget_cmp"], 3)
	testing.expect_value(t, stats.rule_counts["disambiguate_blank_struct_field"], 1)

	testing.expectf(t, !strings.contains(out, "vendor:x11/xlib"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "core:sys/android"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "_ :: xlib"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "_ :: android"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `win32 :: #import "formula:windows"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ :: win32"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `#import "base:target"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "#if target.OS == .Windows"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "#if false {\n\tXlibDisplay :: xlib.Display"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "#if false {\n\tANativeWindow :: android.ANativeWindow"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "IS_NOT_ANDROID :: true"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "IS_DEFAULT     :: true"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_pad_1: u32 /* bit_field"), "got:\n%s", out)
}

@(test)
test_wave11_dynlib_xxhash_and_simd_shuffle :: proc(t: ^testing.T) {
	src := `package wave11_a

import "core:dynlib"
import "core:hash/xxhash"
import "core:simd"

load_and_hash :: proc(name: string, row: []u8, a, b: simd.u8x16) -> (u64, simd.u8x16, simd.u8x16) {
	lib, ok := dynlib.load_library(name)
	_ = lib
	_ = ok
	h := xxhash.XXH3_64_default(row)
	s := simd.shuffle(a, b, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)
	w := simd.swizzle(a, 2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15)
	return h, s, w
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, len(stats.unmapped_imports), 0)
	testing.expect_value(t, stats.rule_counts["simd_shuffle_to_intrinsics"], 1)
	testing.expect_value(t, stats.rule_counts["simd_swizzle_to_intrinsics"], 1)
	testing.expect_value(t, stats.rule_counts["auto_import_intrinsics"], 1)

	testing.expectf(t, strings.contains(out, `#import "formula:dynlib"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `xxhash :: #import "formula:hash"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `#import "base:intrinsics"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "h := xxhash.XXH3_64_default(row)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s := intrinsics.simd_shuffle(a, b, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "w := intrinsics.simd_shuffle(a, a, 2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15)"), "got:\n%s", out)
}

@(test)
test_wave11_fmt_print_and_strings_join :: proc(t: ^testing.T) {
	src := `package wave11_b

import "core:fmt"
import "core:strings"

Mode :: enum { Fast, Slow }

report :: proc(what: string, m: Mode, parts: []string, allocator := context.allocator) -> string {
	fmt.printfln("perf: skipped (%s), mode=%v", what, m)
	fmt.eprintfln("err: %s", what)
	fmt.printf("raw=%s", what)
	fmt.eprintf("eraw=%s", what)
	fmt.println("done")
	fmt.eprintln("failed")
	fmt.print(what)
	fmt.eprint(what, m)
	a := strings.join(parts, "+", allocator)
	b := strings.join({a, what}, "\n", context.temp_allocator)
	c := strings.join(parts, ",")
	d, ok := strings.join(parts, " ", allocator)
	_ = ok
	_ = c
	_ = d
	return b
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["auto_import_os"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_printfln"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_eprintfln"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_printf"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_eprintf"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_println"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_eprintln"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_print"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_eprint"], 1)
	testing.expect_value(t, stats.rule_counts["strings_join"], 3)
	testing.expect_value(t, stats.rule_counts["strings_join_two_value"], 1)

	testing.expectf(t, strings.contains(out, `#import "formula:os"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_output(fmt.printf_alloc(context.allocator, "perf: skipped (%s), mode=%v\n", fmt.value(what), fmt.value((proc "contextless" (_v: Mode) -> string { #partial switch _v { case .Fast: return "Fast"; case .Slow: return "Slow"; }; return "" })(m))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_error(fmt.printf_alloc(context.allocator, "err: %s\n", fmt.value(what)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_output("done\n")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_error("failed\n")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_output(what)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_ = os.write_standard_error(fmt.printf_alloc(context.allocator, "%v %v", fmt.value(what), fmt.value((proc "contextless" (_v: Mode) -> string { #partial switch _v { case .Fast: return "Fast"; case .Slow: return "Slow"; }; return "" })(m))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `a := (strings.join(allocator, parts, "+") or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `b := (strings.join(context.temp_allocator, []string{a, what}, "\n") or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `c := (strings.join(context.allocator, parts, ",") or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `d, ok := strings.join(allocator, parts, " ")`), "got:\n%s", out)
}

@(test)
test_wave11_strconv_and_os_entire_file :: proc(t: ^testing.T) {
	src := `package wave11_c

import "core:os"
import "core:strconv"

format_and_io :: proc(path: string, f: f64, u: u64, n: i64, text: string) -> (string, bool) {
	fbuf: [64]u8
	ibuf: [32]u8
	s1 := strconv.write_float(fbuf[:], f, 'g', -1, 64, nil)
	s2 := strconv.write_float(fbuf[:], f, 'f', 3, 64)
	s3 := strconv.write_uint(ibuf[:], u, 10)
	s4 := strconv.write_int(ibuf[:], n, 16)
	_ = s1; _ = s2; _ = s3; _ = s4

	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return "", false }
	if os.write_entire_file(path, data) != nil { return "", false }
	if werr := os.write_entire_file(path, text, os.perm(0o600)); werr != nil { return "", false }
	return string(data), os.write_entire_file(path, data) == nil
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strconv_write_float_to_format"], 2)
	testing.expect_value(t, stats.rule_counts["strconv_write_int_to_format"], 2)
	testing.expect_value(t, stats.rule_counts["os_read_entire_file"], 1)
	testing.expect_value(t, stats.rule_counts["os_write_entire_file"], 3)
	testing.expect_value(t, stats.rule_counts["os_write_bool_nil_cmp"], 3)
	testing.expect_value(t, stats.rule_counts["allocator_error_nil_to_none"], 1)

	testing.expectf(t, strings.contains(out, `s1 := (strconv.format_float(fbuf[:], f, -1) or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s2 := (strconv.format_float(fbuf[:], f, 3) or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s3 := (strconv.format_uint(ibuf[:], u, 10) or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s4 := (strconv.format_int(ibuf[:], n, 16) or_else "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `os.file_open_handle(path, {.Read})`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if err != .None { return "", false }`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if !os.write_entire_file(path, data) { return "", false }`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if werr := os.write_entire_file(path, transmute([]u8)(text)); !werr { return "", false }`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `return string(data), os.write_entire_file(path, data)`), "got:\n%s", out)
}

@(test)
test_wave11_sync_guard_base64_sha1_and_pollfd :: proc(t: ^testing.T) {
	src := `package wave11_d

import "core:crypto/legacy/sha1"
import "core:crypto/legacy/md5"
import "core:encoding/base64"
import "core:sync"
import "core:sys/posix"

lock: sync.Mutex
rw: sync.RW_Mutex

b64_decode :: proc(s: string) -> ([]byte, base64.Error) {
	return base64.decode(s, base64.DEC_URL_TABLE, allocator = context.temp_allocator, options = {.Strict, .No_Padding})
}

exercise :: proc(s: string, payload: []u8, fd: posix.FD, write: bool) -> (string, bool) {
	sync.guard(&lock)
	if sync.guard(&rw) {
		sync.mutex_guard(&lock)
	}

	b, err := b64_decode(s)
	if err != nil { return "", false }
	enc := base64.ENC_URL_TABLE
	t1 := base64.encode(payload, enc, context.temp_allocator, {.No_Padding})
	t2, e2 := base64.encode(b, allocator = context.temp_allocator)
	if e2 != nil { return "", false }
	_ = t1

	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, payload)
	sum: [sha1.DIGEST_SIZE]u8
	sha1.final(&ctx, sum[:])

	mctx: md5.Context
	md5.init(&mctx)
	md5.update(&mctx, payload)
	msum: [md5.DIGEST_SIZE]u8
	md5.final(&mctx, msum[:])

	p := posix.pollfd{fd = fd, events = {.IN}}
	fds := [2]posix.pollfd{
		{fd = fd, events = write ? {.OUT} : {.IN}},
		{fd = fd, events = {.IN}},
	}
	if p.revents & {.HUP, .ERR, .NVAL} != {} && .IN not_in p.revents { return "", false }
	if .IN in fds[1].revents { return t2, true }
	return t2, true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["sync_guard"], 3)
	testing.expect_value(t, stats.rule_counts["base64_decode"], 1)
	testing.expect_value(t, stats.rule_counts["base64_encode"], 1)
	testing.expect_value(t, stats.rule_counts["base64_encode_two_value"], 1)
	testing.expect_value(t, stats.rule_counts["base64_table_const"], 1)
	testing.expect_value(t, stats.rule_counts["sha1_symbol"], 2)
	testing.expect_value(t, stats.rule_counts["sha1_call"], 3)
	testing.expect_value(t, stats.rule_counts["md5_symbol"], 2)
	testing.expect_value(t, stats.rule_counts["md5_call"], 3)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_events_mask"], 4)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_revents_in"], 2)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_revents_mask"], 1)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_revents_zero"], 1)

	testing.expectf(t, strings.contains(out, "sync.mutex_lock(&lock); defer sync.mutex_unlock(&lock)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "{ sync.rw_mutex_lock(&rw); defer sync.rw_mutex_unlock(&rw);"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err != .None { return \"\", false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if e2 != .None { return \"\", false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "enc := true"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "base64.base64url_decode(buf, text)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "base64.base64_encode(buf, src)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ctx: sha1.Sha1_State"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ctx = sha1.sha1_init()"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sha1.sha1_update(&ctx, payload)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sum: [sha1.SHA1_DIGEST_SIZE]u8"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_digest_0 := sha1.sha1_final(&ctx); _ = memory.bytes_copy(sum[:], _digest_0[:])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mctx: md5.Md5_State"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mctx = md5.md5_init()"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "md5.md5_update(&mctx, payload)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_digest_1 := md5.md5_final(&mctx); _ = memory.bytes_copy(msum[:], _digest_1[:])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "p := posix.pollfd{fd = fd, events = posix.POLLIN}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "{fd = fd, events = write ? posix.POLLOUT : posix.POLLIN}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if p.revents & (posix.POLLHUP | posix.POLLERR | i16(0x0020)) != 0 && ((p.revents & posix.POLLIN) == 0)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if ((fds[1].revents & posix.POLLIN) != 0)"), "got:\n%s", out)
}

@(test)
test_wave12_map_ops_and_nil_cmp :: proc(t: ^testing.T) {
	src := `package wave12_maps

Status :: struct {
	code: int,
}

State :: struct {
	pending:  map[string]int,
	statuses: map[string]Status,
	items:    [dynamic]int,
}

exercise :: proc(s: ^State, pmap: ^map[string]int, id: string, rest: int) -> int {
	if s.pending == nil {
		s.pending = make(map[string]int, 8)
	}
	if s.pending != nil && nil != s.items {
		delete_key(&s.pending, id)
	}
	if pmap == nil {
		return 0
	}
	k, v := delete_key(&s.pending, id)
	delete(k)
	_ = v

	st, ok := &s.statuses[id]
	if ok {
		st.code = 1
	}
	st2 := &s.statuses[id]
	_ = st2

	st3 := &s.statuses[id] or_else nil
	_ = st3

	for _ in 0 ..< 1 {
		x := s.pending[id] or_continue
		_ = x
	}

	return s.pending[id] or_else rest
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["map_nil_cmp"], 2)
	testing.expect_value(t, stats.rule_counts["dynamic_array_nil_cmp"], 1)
	testing.expect_value(t, stats.rule_counts["delete_key_map"], 1)
	testing.expect_value(t, stats.rule_counts["delete_key_map_kv"], 1)
	testing.expect_value(t, stats.rule_counts["delete_string"], 1)
	testing.expect_value(t, stats.rule_counts["map_get_ptr"], 2)
	testing.expect_value(t, stats.rule_counts["map_get_ptr_or_nil"], 1)
	testing.expect_value(t, stats.rule_counts["map_get"], 2)

	testing.expectf(t, strings.contains(out, "if (s.pending.entries == nil)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if (s.pending.entries != nil) && (s.items.data != nil)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if pmap == nil"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.map_alloc_delete_key(&s.pending, id)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "k, v := collections.map_alloc_delete_key_kv(&s.pending, id)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_string(context.allocator, k)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "st, ok := collections.map_alloc_get_ptr(&s.statuses, id)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "st2 := (collections.map_alloc_get_ptr(&s.statuses, id) or_else nil)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "st3 := collections.map_alloc_get_ptr(&s.statuses, id) or_else nil"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "x := collections.map_alloc_get(&s.pending, id) or_continue"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return collections.map_alloc_get(&s.pending, id) or_else rest"), "got:\n%s", out)
}

@(test)
test_wave12_alloc_new_make_clone_free_all :: proc(t: ^testing.T) {
	src := `package wave12_alloc

import "base:runtime"

Surface :: struct {
	px: [][4]f32,
	w:  int,
}

Bc_Out :: [dynamic]u8

make_surface :: proc(w, h: int, alloc: runtime.Allocator) -> ^Surface {
	s, err := new(Surface, alloc)
	if err != nil { return nil }
	s.px, err = make([][4]f32, w * h, alloc)
	if err != nil { return nil }
	out, e2 := make([]f32, w, alloc)
	if e2 != nil { return nil }
	_ = out
	bc := make(Bc_Out, 0, 64, alloc)
	_ = bc
	copy := new_clone(s^)
	_ = copy
	free_all(context.temp_allocator)
	return s
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["new_ptr_err"], 1)
	testing.expect_value(t, stats.rule_counts["make_slice_err"], 2)
	testing.expect_value(t, stats.rule_counts["make_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["new_clone"], 1)
	testing.expect_value(t, stats.rule_counts["free_all"], 1)
	testing.expect_value(t, stats.rule_counts["allocator_error_nil_to_none"], 3)

	testing.expectf(t, strings.contains(out, "s, err := memory.allocator_new_err(alloc, Surface)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err != .None { return nil }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s.px, err = memory.allocator_make_slice_err(alloc, [4]f32, w * h)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "out, e2 := memory.allocator_make_slice_err(alloc, f32, w)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if e2 != .None { return nil }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "bc := collections.array_alloc_make(alloc, u8, 64)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
	testing.expectf(t, strings.contains(out, "copy := (proc(_alloc: Allocator, _val: Surface) -> ^Surface { _p := memory.allocator_new(_alloc, Surface); if _p != nil do _p^ = _val; return _p })(context.allocator, s^)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_all(context.temp_allocator)"), "got:\n%s", out)
}

@(test)
test_wave12_strconv_filepath_ed25519_os_sync :: proc(t: ^testing.T) {
	src := `package wave12_stdlib

import "core:crypto/ed25519"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:sync"

flag: u8

exercise :: proc(dir, name, text: string, seed, msg, sig_in: []u8, alloc := context.allocator) -> bool {
	n, nok := strconv.parse_i64_of_base(text, 10)
	u, uok := strconv.parse_u64_of_base(text, 16)
	_ = n; _ = nok; _ = u; _ = uok

	p, jerr := filepath.join({dir, name}, alloc)
	if jerr != nil { return false }
	d := filepath.dir(p)
	b := filepath.base(p)
	e := filepath.ext(p)
	a := filepath.is_abs(p)
	_ = d; _ = b; _ = e; _ = a

	entries, derr := os.read_directory_by_path(dir, 0, context.temp_allocator)
	if derr != nil { return false }
	_ = entries

	old := sync.atomic_load(&flag)
	if old != 0 || sync.atomic_compare_exchange_strong(&flag, old, u8(1)) == old { return false }
	_ = sync.atomic_compare_exchange_strong(&flag, old, u8(2))

	priv: ed25519.Private_Key
	if !ed25519.private_key_set_bytes(&priv, seed) { return false }
	defer ed25519.private_key_clear(&priv)
	pub_bytes: [ed25519.PUBLIC_KEY_SIZE]u8
	ed25519.private_key_public_bytes(&priv, pub_bytes[:])
	sig: [ed25519.SIGNATURE_SIZE]u8
	ed25519.sign(&priv, msg, sig[:])
	pk: ed25519.Public_Key
	if !ed25519.public_key_set_bytes(&pk, pub_bytes[:]) { return false }
	return ed25519.verify(&pk, msg, sig_in)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strconv_parse_of_base"], 2)
	testing.expect_value(t, stats.rule_counts["filepath_join_two_value"], 1)
	testing.expect_value(t, stats.rule_counts["filepath_call"], 4)
	testing.expect_value(t, stats.rule_counts["os_read_all_directory_by_path"], 1)
	testing.expect_value(t, stats.rule_counts["os_write_bool_nil_cmp"], 1)
	testing.expect_value(t, stats.rule_counts["sync_atomic_cas_single_val"], 1)
	testing.expect_value(t, stats.rule_counts["sync_atomic_cas_discard"], 1)
	testing.expect_value(t, stats.rule_counts["ed25519_symbol"], 4)
	testing.expect_value(t, stats.rule_counts["ed25519_call"], 6)

	testing.expectf(t, strings.contains(out, "n, nok := strconv.parse_i64(text, 10)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "u, uok := strconv.parse_u64(text, 16)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `p, jerr := strings.join(alloc, []string{dir, name}, "/")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if !jerr { return false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "d := filepath.parent(p)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "b := filepath.base_name(p)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "e := filepath.extension(p)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "a := filepath.is_absolute(p)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "entries, derr := os.read_directory_entries_err(context.temp_allocator, dir)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if derr != .None { return false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_, _ = sync.atomic_compare_exchange_strong(&flag, old, u8(2))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "priv: ed25519.Ed25519_Seed"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "pub_bytes: [ed25519.ED25519_PUBLIC_KEY_SIZE]u8"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sig: [ed25519.ED25519_SIGNATURE_SIZE]u8"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "pk: ed25519.Ed25519_Public_Key"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ed25519.ed25519_public_key(_k^)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ed25519.ed25519_sign(_k^, _msg)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
	testing.expectf(t, strings.contains(out, "ed25519.ed25519_verify(_k^, _msg, _s)"), "got:\n%s", out)
}

@(test)
test_wave13_self_alias_strings_case_and_runtime :: proc(t: ^testing.T) {
	src := `package wave13_basic

import "base:runtime"
import "core:strings"

Allocator :: runtime.Allocator

Item :: struct {
	x: int,
}

exercise :: proc(s: string, item: ^Item, blk: rawptr, alloc: Allocator) -> string {
	tree: runtime.Arena
	if runtime.arena_init(&tree, 0, alloc) != nil { return "" }
	defer runtime.arena_destroy(&tree)

	w := context
	w.logger = runtime.default_logger()
	_ = w

	runtime.mem_free_with_size(item, size_of(Item), alloc)
	runtime.mem_free_with_size(blk, 4096, alloc)

	a := strings.to_lower(s, context.temp_allocator)
	b := strings.to_upper(s)
	c := strings.to_lower(s, allocator = alloc)
	_ = b
	_ = c
	return a
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_self_alias"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_arena_init_to_os"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_default_logger_to_lit"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_mem_free_with_size"], 2)
	testing.expect_value(t, stats.rule_counts["strings_to_lower_alloc"], 2)
	testing.expect_value(t, stats.rule_counts["strings_to_upper_alloc"], 1)

	testing.expectf(t, !strings.contains(out, "Allocator :: Allocator"), "cyclic alias remained:\n%s", out)
	testing.expectf(t, strings.contains(out, "if !os.growing_arena_init(&tree)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "w.logger = Logger{}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_ptr(alloc, item)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_bytes(alloc, ([^]u8)(blk)[:4096])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "a := strings.to_lower_alloc(context.temp_allocator, s)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "b := strings.to_upper_alloc(context.allocator, s)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "c := strings.to_lower_alloc(alloc, s)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave13_sha2_and_crypto_hash :: proc(t: ^testing.T) {
	src := `package wave13_crypto

import "core:crypto/sha2"
import "core:crypto/hash"

digest_both :: proc(data: []u8, text: string, alloc := context.allocator) -> []u8 {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	out: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, out[:])
	_ = out

	hctx: hash.Context
	hash.init(&hctx, .SHA256)
	hash.update(&hctx, data)
	hout: [32]u8
	hash.final(&hctx, hout[:])
	_ = hout

	d1 := hash.hash_bytes(.SHA256, data, alloc)
	_ = d1
	return hash.hash_string(.SHA256, text, context.temp_allocator)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["sha2_symbol"], 2)
	testing.expect_value(t, stats.rule_counts["sha2_call"], 3)
	testing.expect_value(t, stats.rule_counts["crypto_hash_symbol"], 1)
	testing.expect_value(t, stats.rule_counts["crypto_hash_call"], 5)

	testing.expectf(t, strings.contains(out, "ctx: sha2.Sha256_State"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ctx = sha2.sha256_init()"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sha2.sha256_update(&ctx, data)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "out: [sha2.SHA256_DIGEST_SIZE]u8"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sha2.sha256_final(&ctx)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hctx: hash.Sha256_State"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hctx = hash.sha256_init()"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hash.sha256_update(&hctx, data)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hash.sha256_hash_bytes(_in)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hash.sha256_hash_string(_in)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave13_optional_ok_posix_time_and_os_read_link :: proc(t: ^testing.T) {
	src := `package wave13_sys

import "core:os"
import "core:sys/posix"
import "core:time"
import "core:time/datetime"

read_be16 :: proc "contextless" (d: []u8, at: int) -> (v: int, ok: bool) #optional_ok {
	if at < 0 || at > len(d) - 2 { return }
	return int(d[at]) << 8 | int(d[at + 1]), true
}

use_opt :: proc(d: []u8) -> (res: int, ok: bool) {
	a, b := read_be16(d, 0), read_be16(d, 2)
	v, vok := read_be16(d, 4)
	c := read_be16(d, 6) or_return
	if !vok { return 0, false }
	return a + b + v + c, true
}

use_sys :: proc(fd: posix.FD, prev: posix.sigaction_t, sig: posix.Signal, path: string) -> i64 {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK { return -1 }
	flags := posix.fcntl(fd, .GETFL)
	if flags >= 0 { _ = posix.fcntl(fd, .SETFL, flags) }

	h := prev.sa_handler
	h(sig)

	to, rerr := os.read_link(path, context.temp_allocator)
	if rerr != nil || to == "" { return -1 }
	td, terr := os.temp_directory(context.temp_allocator)
	_ = terr == nil ? td : ""
	if os.remove(path) == nil { _ = os.rename(path, to) }
	_ = os.remove_all(path)

	now := time.now()
	y, mo, day := time.date(now)
	hr, mn, sc := time.clock_from_time(now)
	_ = y + mo + day + hr + mn + sc
	_ = time.to_unix_nanoseconds(now)
	_ = time.diff(now, time.unix(10, 5))
	_ = time.since(now)
	time.sleep(5 * time.Millisecond)

	dt, derr := datetime.components_to_datetime(2026, 1, 2, 3, 4, 5)
	if derr != nil { return 0 }
	ts, tok := time.datetime_to_time(dt)
	return tok ? time.to_unix_nanoseconds(ts) : 0
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["optional_ok_unwrap"], 2)
	testing.expect_value(t, stats.rule_counts["posix_pipe_ok_to_zero"], 1)
	testing.expect_value(t, stats.rule_counts["posix_fcntl_call"], 2)
	testing.expect_value(t, stats.rule_counts["posix_sa_handler_call"], 1)
	testing.expect_value(t, stats.rule_counts["time_sleep_to_threads"], 1)
	testing.expect_value(t, stats.rule_counts["time_date_clock"], 2)
	testing.expect_value(t, stats.rule_counts["time_diff"], 1)
	testing.expect_value(t, stats.rule_counts["time_since"], 1)
	testing.expect_value(t, stats.rule_counts["time_unix"], 1)
	testing.expect_value(t, stats.rule_counts["time_to_unix_nanoseconds"], 2)
	testing.expect_value(t, stats.rule_counts["datetime_components_to_datetime"], 1)
	testing.expect_value(t, stats.rule_counts["time_datetime_to_time"], 1)
	testing.expect_value(t, stats.rule_counts["os_rename_err"], 1)
	testing.expect_value(t, stats.rule_counts["os_remove_all_to_remove_tree"], 1)

	testing.expectf(t, strings.contains(out, `a, b := (proc "contextless" (_v: int, _ok: bool) -> int { return _v })(read_be16(d, 0)), (proc "contextless" (_v: int, _ok: bool) -> int { return _v })(read_be16(d, 2))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "v, vok := read_be16(d, 4)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "c := read_be16(d, 6) or_return"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if posix.pipe(&fds) != 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "flags := posix.fcntl(fd, posix.F_GETFL)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "posix.fcntl(fd, posix.F_SETFL, int(flags))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `(transmute(proc "c" (posix.Signal))(h))(sig)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if rerr != .None || to == \"\""), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ = terr == .None ? td : \"\""), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if os.remove(path) == .None { _ = os.rename_err(path, to) }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ = os.remove_tree(path)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "threads.sleep_milliseconds(i64(5 * time.Millisecond) / 1_000_000)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `datetime :: #import "formula:temporal"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if !derr { return 0 }"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave14_make_count_cstring_const_and_bits :: proc(t: ^testing.T) {
	src := `package wave14_a

import "core:c"
import "core:fmt"
import "core:math/bits"

Fc_Pattern :: struct {}
FC_SENTINEL :: "gui-toolkit-sentinel"

foreign libfc {
	FcPatternAddString :: proc(p: ^Fc_Pattern, object: cstring, s: cstring) -> c.int ---
}

get_n :: proc() -> i32 { return 4 }

work :: proc(p: ^Fc_Pattern, count: u32, cap_u16: u16, n: int, w: u64, hdr: []u8) {
	guids := make([]u32, count, context.temp_allocator)
	profs := make([]i32, max(get_n(), 1), context.temp_allocator)
	buf := make([dynamic]u8, 0, count, context.temp_allocator)
	m := make(map[string]int, cap_u16, context.temp_allocator)
	plain := make([]u8, n)
	lit := make([]u8, 16)
	inject_at(&buf, 0, ..hdr)
	_ = fmt.ctprintf("/dev/dri/renderD%d", 128)
	FcPatternAddString(p, "family", FC_SENTINEL)
	_ = int(bits.count_ones(w)) + int(bits.log2(count))
	_, _, _, _, _ = guids, profs, m, plain, lit
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["make_count_int_cast"], 4)
	testing.expect_value(t, stats.rule_counts["cstring_const_arg_cast"], 1)
	testing.expect_value(t, stats.rule_counts["bits_to_intrinsics"], 1)
	testing.expect_value(t, stats.rule_counts["bits_log2_to_intrinsics"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_ctprintf"], 1)
	testing.expect_value(t, stats.rule_counts["inject_at_spread_dynamic_array"], 1)

	testing.expectf(t, strings.contains(out, "guids := memory.allocator_make_slice(context.temp_allocator, u32, int(count))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "profs := memory.allocator_make_slice(context.temp_allocator, i32, int(max(get_n(), 1)))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "buf := collections.array_alloc_make(context.temp_allocator, u8, int(count))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "m := collections.map_alloc_make(context.temp_allocator, string, int, int(cap_u16))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "plain := memory.allocator_make_slice(context.allocator, u8, n)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "lit := memory.allocator_make_slice(context.allocator, u8, 16)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `FcPatternAddString(p, "family", cstring(raw_data(FC_SENTINEL)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.count_ones(w)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.count_leading_zeros(_v)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `strings.clone_to_cstring(context.temp_allocator, fmt.printf_alloc(context.temp_allocator, "/dev/dri/renderD%d", fmt.value(128)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_inject_at(_arr, _idx + _k, _item)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave14_temp_allocator_logger_image_and_os_errors :: proc(t: ^testing.T) {
	src := `package wave14_b

import "base:runtime"
import core_image "core:image"
import "core:image/bmp"
import core_png "core:image/png"
import "core:os"
import "core:path/filepath"
import "core:simd"

MAX_PX :: core_image.MAX_DIMENSIONS

Session :: struct {
	ctx:  runtime.Context,
	temp: runtime.Default_Temp_Allocator,
}

my_log :: proc(data: rawptr, level: runtime.Logger_Level, text: string, opts: runtime.Logger_Options, loc := #caller_location) {}
my_alloc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, runtime.Allocator_Error) { return nil, nil }

level_str :: proc(level: runtime.Logger_Level) -> string {
	if level < .Fatal { return "ERROR" }
	return "FATAL"
}

setup :: proc(s: ^Session, data: []u8, path: string, f: ^os.File) -> (runtime.Logger, runtime.Allocator, bool) {
	runtime.default_temp_allocator_init(&s.temp, 0, context.allocator)
	defer runtime.default_temp_allocator_destroy(&s.temp)
	s.ctx = context
	s.ctx.temp_allocator = {runtime.default_temp_allocator_proc, &s.temp}
	ta := runtime.default_temp_allocator(&s.temp)
	_ = ta
	when !runtime.NO_DEFAULT_TEMP_ALLOCATOR {
		_ = 1
	}

	heap := runtime.heap_allocator()
	img, perr := core_png.load_from_bytes(data, {.alpha_add_if_missing}, heap)
	defer core_image.destroy(img, heap)
	if perr != nil || img == nil || img.channels != 4 || img.depth != 8 { return {}, {}, false }

	bimg: ^core_image.Image
	berr: core_image.Error
	bimg, berr = bmp.load_from_bytes(data, {}, heap)
	if berr != nil || bimg == nil { return {}, {}, false }

	v := #simd[16]u8(1)
	_ = simd.shr(v, #simd[16]u8(1))
	_ = simd.reduce_add_ordered(cast(#simd[16]u16)simd.min(v, v))
	_ = simd.select(v < v, simd.max(v, v), simd.saturating_add(v, v))

	buf: [64]u8
	k, rerr := os.read_at(f, buf[:], 0)
	if rerr != nil || k <= 0 { return {}, {}, false }
	n, werr := os.write(f, buf[:])
	if werr != nil || n <= 0 { return {}, {}, false }
	sz, serr := os.file_size(f)
	if serr != nil || sz < 0 { return {}, {}, false }
	if os.sync(f) != nil || os.close(f) != nil || os.chmod(path, {}) != nil { return {}, {}, false }
	if env, eerr := os.environ(context.temp_allocator); eerr != nil { _ = env }
	if abs, aerr := filepath.abs(path, context.temp_allocator); aerr == nil { _ = abs }

	lg := runtime.Logger{procedure = my_log, data = s, lowest_level = .Info, options = {}}
	al := runtime.Allocator{procedure = my_alloc, data = s}
	return lg, al, true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["runtime_default_temp_allocator_to_os"], 2)
	testing.expect_value(t, stats.rule_counts["runtime_default_temp_allocator_init_to_os"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_default_temp_allocator_destroy_to_os"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_default_temp_allocator_lit_to_os"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_no_default_temp_allocator_true"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_logger_lit_to_prelude"], 1)
	testing.expect_value(t, stats.rule_counts["allocator_lit_procedure_rawptr"], 1)
	testing.expect_value(t, stats.rule_counts["log_level_fatal_to_silent"], 1)
	testing.expect_value(t, stats.rule_counts["image_max_dimensions"], 1)
	testing.expect_value(t, stats.rule_counts["image_png_load_from_bytes"], 1)
	testing.expect_value(t, stats.rule_counts["image_bmp_load_from_bytes"], 1)
	testing.expect_value(t, stats.rule_counts["image_destroy"], 1)
	testing.expect_value(t, stats.rule_counts["image_error_type"], 1)
	testing.expect_value(t, stats.rule_counts["image_channels_const"], 1)
	testing.expect_value(t, stats.rule_counts["image_depth_const"], 1)
	testing.expect_value(t, stats.rule_counts["simd_op_to_intrinsics"], 6)

	testing.expectf(t, strings.contains(out, "MAX_PX :: (core_image.MAX_IMAGE_BYTES / 4)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "temp: os.Growing_Arena,"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "os.growing_arena_init(&s.temp)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "defer os.growing_arena_destroy(&s.temp)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s.ctx.temp_allocator = os.growing_arena_allocator(&s.temp)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ta := os.growing_arena_allocator(&s.temp)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "#if !true {"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if level < .Silent { return \"ERROR\" }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if perr != .None || img == nil || 4 != 4 || 8 != 8"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "berr: core_image.Image_Error"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if berr != .None || bimg == nil"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.simd_shr(v,"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.simd_reduce_add_ordered("), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.simd_min(v, v)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.simd_select("), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if rerr != .None || k <= 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if werr != .None || n <= 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if serr != .None || sz < 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if os.sync(f) != .None || os.close(f) != .None || os.chmod(path, {}) != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if env, eerr := os.environ_list(context.temp_allocator); !eerr"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if abs, aerr := os.path_abs(context.temp_allocator, path); aerr"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "lg := Logger{procedure = transmute(rawptr)my_log, data = s}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "al := Allocator{procedure = transmute(rawptr)(proc(_d: rawptr, _m: memory.Allocator_Mode, _sz, _al: int, _old: rawptr, _osz: int) -> ([]u8, bool) { _b, _e := my_alloc(_d, _m, _sz, _al, _old, _osz); return _b, _e == .None }), data = s}"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave15_lowering_rules :: proc(t: ^testing.T) {
	src := `package wave15_a

import "base:runtime"
import cdiff "core:diff"
import "core:encoding/hex"
import "core:fmt"
import "core:image"
import "core:image/jpeg"
import "core:os"
import "core:strings"
import si "core:sys/info"
import "core:sys/linux"
import "core:sys/posix"

Outcome :: enum u8 { None, Done, Failed }

Stream :: struct {
	impl:      rawptr,
	allocator: runtime.Allocator,
}

Tree :: struct {
	process: os.Process,
}

@(private = "file")
u16le :: proc(b: []u8, at: int) -> u16 { return u16(b[at]) | u16(b[at + 1]) << 8 }
@(private = "file")
u32le :: proc(b: []u8, at: int) -> u32 { return u32(u16le(b, at)) | u32(u16le(b, at + 2)) << 16 }

run_all :: proc(
	path: string,
	digest: []u8,
	n: int,
	win_size: [2]int,
	outcome: Outcome,
	s: ^Stream,
	tr: ^Tree,
	fd: linux.Fd,
	pfd: posix.FD,
	a, b: []string,
	allocator := context.allocator,
) -> (ok: bool) {
	// 1. os.remove returns os.Error
	rerr := os.remove(path)
	if rerr != nil && rerr != .Not_Exist { return false }

	// 3. hex.encode / hex.decode
	h1 := string(hex.encode(digest, allocator))
	h2 := string(hex.encode(digest))
	dec, dok := hex.decode(digest, allocator)
	_ = h1; _ = h2; _ = dec; _ = dok

	// 4. strings.repeat
	rep1 := strings.repeat("\u2022", n, context.temp_allocator)
	rep2 := strings.repeat("x", n)
	_ = rep1; _ = rep2

	// 5. fmt.aprint / fmt.tprint / fmt.sbprint + fixed array + ODIN_OS
	s1 := fmt.aprint(path, allocator = allocator)
	s2 := fmt.tprint(n + 1)
	s3 := fmt.tprint(outcome)
	s4 := fmt.tprintf("window (%v) os=%v", win_size, ODIN_OS)
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprint(&sb, outcome, n)
	_ = s1; _ = s2; _ = s3; _ = s4

	// 6. linux.Poll_Fd vs posix.pollfd in the same file
	lfds := [2]linux.Poll_Fd{{fd = fd, events = {.IN}}, {fd = fd, events = {.OUT}}}
	if .IN in lfds[0].revents { _ = lfds }
	pfds := [1]posix.pollfd{{fd = pfd, events = {.IN}}}
	if .IN in pfds[0].revents { _ = pfds }

	// 7. jpeg.load_from_bytes
	jimg, jerr := jpeg.load_from_bytes(digest, {}, allocator)
	defer image.destroy(jimg, allocator)
	if jerr != nil { return false }

	// 8a. core:diff inline
	d, derr := cdiff.diff(a, b, context.temp_allocator, context.temp_allocator)
	if derr != nil || d.n < 0 { return false }

	// 8b. core:sys/info inline
	if ver, vok := si.os_version(context.allocator); vok {
		_ = ver.full
		si.destroy_os_version(ver, context.allocator)
	}

	// 9a. proc shadowing builtin endian type
	v16 := u16le(digest, 0)
	v32 := u32le(digest, 0)
	_ = v16; _ = v32

	// 9b. free on rawptr
	if s.impl != nil { free(s.impl, s.allocator) }

	// 9c. os.Process.handle read & write
	h := tr.process.handle
	tr.process.handle = h
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, len(stats.unmapped_imports), 0)
	testing.expect_value(t, stats.rule_counts["os_remove_to_remove_file"], 0)
	testing.expect_value(t, stats.rule_counts["hex_encode"], 2)
	testing.expect_value(t, stats.rule_counts["hex_decode"], 1)
	testing.expect_value(t, stats.rule_counts["strings_repeat_alloc"], 2)
	testing.expect_value(t, stats.rule_counts["fmt_aprint"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_tprint"], 2)
	testing.expect_value(t, stats.rule_counts["fmt_sbprint"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_fixed_array"], 1)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_events_mask"], 1)
	testing.expect_value(t, stats.rule_counts["posix_pollfd_revents_in"], 1)
	testing.expect_value(t, stats.rule_counts["image_jpeg_load_from_bytes"], 1)
	testing.expect_value(t, stats.rule_counts["strip_inlined_stdlib_import"], 2)
	testing.expect_value(t, stats.rule_counts["diff_inline"], 1)
	testing.expect_value(t, stats.rule_counts["sys_info_os_version"], 1)
	testing.expect_value(t, stats.rule_counts["sys_info_destroy_os_version"], 1)
	testing.expect_value(t, stats.rule_counts["rename_builtin_shadow_proc"], 2)
	testing.expect_value(t, stats.rule_counts["free_rawptr"], 1)
	testing.expect_value(t, stats.rule_counts["os_process_handle_read"], 1)
	testing.expect_value(t, stats.rule_counts["os_process_handle_write"], 1)

	testing.expectf(t, strings.contains(out, "rerr := os.remove(path)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if rerr != .None && rerr != .Not_Exist"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hex.hex_encode(_dst, _src)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "hex.hex_decode(_dst, _src)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `rep1 := strings.repeat_alloc(context.temp_allocator, "\u2022", n)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `rep2 := strings.repeat_alloc(context.allocator, "x", n)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s1 := fmt.printf_alloc(allocator, "%s", fmt.value(path))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s2 := fmt.printf_alloc(context.temp_allocator, "%v", fmt.value(n + 1))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s3 := fmt.printf_alloc(context.temp_allocator, "%v", fmt.value((proc "contextless" (_v: Outcome) -> string { #partial switch _v { case .None: return "None"; case .Done: return "Done"; case .Failed: return "Failed"; }; return "" })(outcome)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(fmt.printf_alloc(context.allocator, "[%v, %v]", fmt.value(win_size[0]), fmt.value(win_size[1])))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(int(target.OS))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_builder(&sb, "%v %v", fmt.value((proc "contextless" (_v: Outcome) -> string { #partial switch _v { case .None: return "None"; case .Done: return "Done"; case .Failed: return "Failed"; }; return "" })(outcome)), fmt.value(n))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `lfds := [2]linux.Poll_Fd{{fd = fd, events = {.IN}}, {fd = fd, events = {.OUT}}}`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if .IN in lfds[0].revents`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `pfds := [1]posix.pollfd{{fd = pfd, events = posix.POLLIN}}`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if ((pfds[0].revents & posix.POLLIN) != 0)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `jpeg.jpeg_decode(&_arena, _data)`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, `"core:diff"`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, `"core:sys/info"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if derr != .None || d.n < 0`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.allocator_free_string(context.allocator, (ver).full)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_fn_u16le :: proc`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `v16 := _fn_u16le(digest, 0)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `v32 := _fn_u32le(digest, 0)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.allocator_free_ptr(s.allocator, (^u8)(s.impl))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `h := uintptr(tr.process.handle)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `tr.process.handle = rawptr(uintptr(h))`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave15_for_ref_cross_pkg_and_delete :: proc(t: ^testing.T) {
	crash_src := `package tk_crash

Frame :: struct {
	offset: u64,
	symbol: string,
}

Thread :: struct {
	id:     u64,
	frames: [dynamic]Frame,
}

Report :: struct {
	threads: [dynamic]Thread,
}

report_parse :: proc(text: string) -> (r: Report, ok: bool) { return {}, true }
`
	caller_src := `package tk_toolbox

import crash "../crash"

Ring :: struct {
	buffers: [2][dynamic]u8,
}

walk :: proc(text: string, ring: ^Ring) -> int {
	r, ok := crash.report_parse(text)
	if !ok { return 0 }
	count := 0
	for &t in r.threads {
		for &f, i in t.frames {
			if i >= 0 && f.symbol == "" {
				f.symbol = "named"
				count += 1
			}
		}
	}
	for &b in ring.buffers { delete(b) }
	return count
}
`
	imap, _ := import_map_build("")
	defer delete(imap)

	idx: Project_Index
	project_index_init(&idx, "/proj/src")
	defer project_index_destroy(&idx)

	opts := Translate_Options{import_map = imap, project = &idx}
	p := parser.default_parser()
	p.err = proc(pos: tokenizer.Pos, msg: string, args: ..any) {}
	p.warn = proc(pos: tokenizer.Pos, msg: string, args: ..any) {}

	crash_file := ast.File{src = crash_src, fullpath = "/proj/src/crash/report.odin"}
	{
		context.allocator = context.temp_allocator
		testing.expect(t, parser.parse_file(&p, &crash_file))
	}
	defer free_all(context.temp_allocator)
	crash_ptrs := [1]^ast.File{&crash_file}
	project_index_add_package(&idx, "/proj/src/crash", "crash", crash_ptrs[:], &opts)

	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(caller_src, "/proj/src/toolbox/symbolize.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, "for &t in collections.array_alloc_slice(&r.threads)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "for &f, i in collections.array_alloc_slice(&t.frames)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "for &b in ring.buffers { collections.array_alloc_destroy(&b) }"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave16_odin_version_raw_slice_and_runtime_mem :: proc(t: ^testing.T) {
	src := `package sample

import "base:runtime"
import "core:fmt"
import "core:strings"

Color :: [4]u8

about :: proc(b: ^strings.Builder) {
	fmt.sbprintf(b, "Compiler: %s %s\n", ODIN_COMPILER, ODIN_VERSION)
}

words :: proc "contextless" (pixels: []Color, w, h: int) -> []u32 {
	return transmute([]u32)runtime.Raw_Slice{data = raw_data(pixels), len = w * h}
}

pos_slice :: proc "contextless" (ptr: rawptr, n: int) -> []u8 {
	return transmute([]u8)runtime.Raw_Slice{ptr, n}
}

mem_ops :: proc(dst, src: [^]u8, a, b: []u8, n: int) -> bool {
	runtime.mem_copy_non_overlapping(dst, src, n)
	runtime.mem_copy(dst, src, n)
	runtime.mem_zero(dst, n)
	return len(a) == len(b) && runtime.memory_compare(raw_data(a), raw_data(b), len(a)) == 0
}
`
	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(src, "sample.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `#import "formula:memory"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_builder(b, "Compiler: %s %s\n", fmt.value("formula"), fmt.value("formula-0.5"))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `return ([^]u32)(raw_data(pixels))[:w * h]`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `return ([^]u8)(ptr)[:n]`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.copy_mem(dst, src, n)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.set(dst, 0, n)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.bytes_compare(([^]u8)(raw_data(a))[:len(a)], ([^]u8)(raw_data(b))[:len(a)]) == 0`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave16_struct_proc_cstring_time_weekday_and_expectf :: proc(t: ^testing.T) {
	src := `package sample

import "core:testing"
import "core:time"

CURSOR_FONT_NAME :: "cursor"

X11_Cursor_Lib :: struct {
	open_font: proc "c" (fid: u32, name_len: u16, name: cstring) -> u32,
}

xc: X11_Cursor_Lib

open_cursor :: proc() -> u32 {
	return xc.open_font(1, len(CURSOR_FONT_NAME), CURSOR_FONT_NAME)
}

day_of :: proc(ts: time.Time) -> time.Weekday {
	return time.weekday(ts)
}

check_it :: proc(t: ^testing.T, what: string, n: int, pos: [2]int, loc := #caller_location) {
	testing.expectf(t, n == 0, "%s: %d at %v", what, n, pos, loc = loc)
	testing.expectf(t, n == 0, "no args")
}
`
	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(src, "sample.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `fmt :: #import "formula:format"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `xc.open_font(1, len(CURSOR_FONT_NAME), cstring(raw_data(CURSOR_FONT_NAME)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `time.weekday(time.plain_date_from_epoch_days(time.floor_divide_i64(time.time_to_unix_nano(ts), time.NANOSECONDS_PER_DAY)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `testing.expectf(t, n == 0, "%s: %d at %v", fmt.value(what), fmt.value(n), fmt.value(fmt.printf_alloc(context.allocator, "[%v, %v]", fmt.value(pos[0]), fmt.value(pos[1]))), loc = loc)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `testing.expectf(t, n == 0, "no args")`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave16_reflect_enum_string_and_import_drop :: proc(t: ^testing.T) {
	enum_src := `package sample

Opcode :: enum u8 {
	invalid = 0,
	push_i32 = 1,
	alias_push = 1,
	add = 2,
}
`
	only_enum_src := `package sample

import "core:reflect"

fmt_op :: proc(op: Opcode, code: []u8) -> (string, string) {
	a := reflect.enum_string(op)
	b := reflect.enum_string(Opcode(code[0]))
	return a, b
}
`
	mixed_reflect_src := `package sample

import "core:reflect"

Foo :: struct { x: int }

mixed :: proc(op: Opcode) -> (string, int) {
	return reflect.enum_string(op), reflect.struct_field_count(Foo)
}
`
	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}

	// Case 1: all reflect.* calls lowered -> import "core:reflect" is dropped cleanly.
	{
		stats: Translate_Stats
		stats_init(&stats)
		defer stats_destroy(&stats)
		inputs := [2]Source_Input{
			{filename = "opcodes.odin", src = enum_src},
			{filename = "interp.odin", src = only_enum_src},
		}
		outs, all_ok := translate_package_sources(inputs[:], &opts, &stats)
		defer {
			for s in outs do delete(s)
			delete(outs)
		}
		out := outs[1]
		testing.expect(t, all_ok)
		testing.expect_value(t, stats.parse_errors, 0)
		testing.expect_value(t, len(stats.unmapped_imports), 0)
		testing.expectf(t, !strings.contains(out, `"core:reflect"`), "expected core:reflect dropped:\n%s", out)
		testing.expectf(t, strings.contains(out, `(proc "contextless" (_v: Opcode) -> string { #partial switch _v { case .invalid: return "invalid"; case .push_i32: return "push_i32"; case .add: return "add"; }; return "" })(op)`), "got:\n%s", out)
		testing.expectf(t, strings.contains(out, `})(Opcode(code[0]))`), "got:\n%s", out)
		testing.expectf(t, !strings.contains(out, `alias_push`), "duplicate enum value should be deduplicated:\n%s", out)
	}

	// Case 2: unlowered reflect.* remains -> import "core:reflect" maps to "formula:reflect".
	{
		stats: Translate_Stats
		stats_init(&stats)
		defer stats_destroy(&stats)
		inputs := [2]Source_Input{
			{filename = "opcodes.odin", src = enum_src},
			{filename = "mixed.odin", src = mixed_reflect_src},
		}
		outs, all_ok := translate_package_sources(inputs[:], &opts, &stats)
		defer {
			for s in outs do delete(s)
			delete(outs)
		}
		out := outs[1]
		testing.expect(t, all_ok)
		testing.expect_value(t, stats.parse_errors, 0)
		testing.expect_value(t, len(stats.unmapped_imports), 0)
		testing.expectf(t, strings.contains(out, `#import "formula:reflect"`), "expected formula:reflect mapped:\n%s", out)
		testing.expectf(t, strings.contains(out, `reflect.struct_field_count(Foo)`), "got:\n%s", out)
	}
}

@(test)
test_wave17_fsx_mem_alloc_os_slice_allocator :: proc(t: ^testing.T) {
	src := `package wave17_core

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:sys/posix"

Mode_Bits :: intrinsics.type_bit_set_underlying_type(posix.mode_t)
My_Flag :: enum { A, B }
My_Flags :: bit_set[My_Flag; u16]
My_Bits :: intrinsics.type_bit_set_underlying_type(My_Flags)

Color_Model :: enum { Rgb, Hsl }
COLOR_NAMES := [Color_Model]string{.Rgb = "RGB", .Hsl = "HSL"}

Pending :: struct {
	output: ^os.File,
	path:   string,
}

RT :: struct {
	allocator:  runtime.Allocator,
	heap_bytes: i64,
}

rt_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	rt := cast(^RT)allocator_data
	res, err := rt.allocator.procedure(rt.allocator.data, mode, size, alignment, old_memory, old_size, location)
	if err == nil {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			rt.heap_bytes += i64(size)
		case .Free:
			rt.heap_bytes -= i64(old_size)
		}
	}
	return res, err
}

work :: proc(p: ^Pending, ptr_names: ^[Color_Model]string, dir, from, to: string, a: runtime.Allocator) -> string {
	block, merr := runtime.mem_alloc(64, 16, a)
	if merr != nil { return "oom" }
	_ = block
	block2, merr2 := runtime.mem_alloc(32)
	if merr2 != nil { return "oom2" }
	_ = block2
	nz, nz_err := runtime.mem_alloc_non_zeroed(128, 8, a)
	if nz_err != nil { return "nz" }
	_ = nz

	if derr := os.make_directory_all(dir); derr != nil && derr != .Exist {
		return fmt.tprintf("mkdir %s: %v", dir, derr)
	}
	_ = os.make_directory_all(dir, os.Permissions_Default_Dir)

	if cerr := os.copy_file(to, from); cerr != nil {
		return fmt.tprintf("copy %s: %v", from, cerr)
	}

	out_handle, _ := os.read_entire_file(p.output, a)
	out_path, _ := os.read_entire_file(p.path, a)
	_ = out_handle
	_ = out_path

	s1 := slice.enumerated_array(&COLOR_NAMES)
	s2 := slice.enumerated_array(ptr_names)
	_ = s1
	_ = s2
	return ""
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["intrinsics_type_bit_set_underlying_type"], 2)
	testing.expect_value(t, stats.rule_counts["runtime_mem_alloc"], 2)
	testing.expect_value(t, stats.rule_counts["runtime_mem_alloc_non_zeroed"], 1)
	testing.expect_value(t, stats.rule_counts["os_make_directory_all_err"], 2)
	testing.expect_value(t, stats.rule_counts["slice_enumerated_array"], 2)
	testing.expect_value(t, stats.rule_counts["runtime_allocator_mode_to_memory"], 1)
	testing.expect_value(t, stats.rule_counts["runtime_allocator_error_to_memory"], 1)
	testing.expect_value(t, stats.rule_counts["allocator_procedure_call"], 1)
	testing.expect_value(t, stats.rule_counts["os_read_entire_file_handle"], 1)
	testing.expect_value(t, stats.rule_counts["os_read_entire_file"], 1)

	testing.expectf(t, strings.contains(out, "Mode_Bits :: u32"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "My_Bits :: u16"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `#import "formula:memory"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mode: memory.Allocator_Mode,"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "-> ([]byte, memory.Allocator_Error)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "transmute(memory.Allocator_Proc)_p"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err == .None {"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "case .Allocate, .Allocate_Non_Zeroed:"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "block, merr := memory.allocator_allocate_bytes_err(a, 64, 16)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if merr != .None { return \"oom\" }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "block2, merr2 := memory.allocator_allocate_bytes_err(context.allocator, 32, 8)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "nz, nz_err := memory.allocator_allocate_bytes_non_zeroed(a, 128, 8)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if !nz_err { return \"nz\" }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if derr := os.make_directory_all_err(dir); derr != .None && derr != .Exist"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(int(derr))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ = os.make_directory_all_err(dir)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if cerr := os.copy_file(to, from); cerr != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(int(cerr))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(proc(allocator: Allocator, f: ^os.File) -> ([]u8, os.Error)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(proc(allocator: Allocator, path: string) -> ([]u8, os.Error)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s1 := (COLOR_NAMES)[:]"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s2 := (ptr_names)^[:]"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave17_bit_set_fmt_cross_package :: proc(t: ^testing.T) {
	tmp_root := "/tmp/odin2fm_test_w17_bitset"
	ui_dir := "/tmp/odin2fm_test_w17_bitset/ui"
	sess_dir := "/tmp/odin2fm_test_w17_bitset/session"
	out_dir := "/tmp/odin2fm_test_w17_bitset_out"
	_ = os.remove_all(tmp_root)
	_ = os.remove_all(out_dir)
	defer {
		_ = os.remove_all(tmp_root)
		_ = os.remove_all(out_dir)
	}
	testing.expect(t, os.make_directory_all(ui_dir) == nil)
	testing.expect(t, os.make_directory_all(sess_dir) == nil)

	ui_src := `package ui

Box_Flag :: enum { Clickable, Focusable }
Box_Flags :: bit_set[Box_Flag; u64]

Box :: struct {
	name:  string,
	flags: Box_Flags,
}
`
	sess_src := `package session

import "core:fmt"
import "core:strings"
import ui "../ui"

write_box :: proc(sb: ^strings.Builder, b: ^ui.Box) {
	fmt.sbprintf(sb, "%q %v\n", b.name, b.flags)
}
`
	testing.expect(t, os.write_entire_file("/tmp/odin2fm_test_w17_bitset/ui/types.odin", transmute([]u8)ui_src) == nil)
	testing.expect(t, os.write_entire_file("/tmp/odin2fm_test_w17_bitset/session/input.odin", transmute([]u8)sess_src) == nil)

	imap, _ := import_map_build("")
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	ok := convert_path(tmp_root, out_dir, &opts, &stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["fmt_value_bit_set"], 1)

	raw_out, read_err := os.read_entire_file("/tmp/odin2fm_test_w17_bitset_out/session/input.fm", context.allocator)
	testing.expect(t, read_err == nil)
	defer delete(raw_out)
	out := string(raw_out)
	testing.expectf(t, strings.contains(out, "fmt.value(u64(b.flags))"), "got:\n%s", out)
}

@(test)
test_wave17_json_marshal_unmarshal_and_net_tcp :: proc(t: ^testing.T) {
	src := `package wave17_net_json

import "core:encoding/json"
import "core:net"
import "core:time"

Server :: struct {
	listener: net.TCP_Socket,
	port:     int,
}

targets :: proc(body: string, n: f64, label: string) -> (string, string, bool) {
	Listed :: struct {
		webSocketDebuggerUrl, devtoolsFrontendUrl: string,
	}
	listed: []Listed
	if json.unmarshal(transmute([]byte)body, &listed, allocator = context.temp_allocator) != nil { return "", "", false }
	num_data, nerr := json.marshal(n, allocator = context.temp_allocator)
	num_str := nerr == nil ? string(num_data) : "null"
	str_data, _ := json.marshal(label, {}, context.temp_allocator)
	return num_str, string(str_data), len(listed) > 0
}

serve_once :: proc(raw_path: string) -> (int, bool) {
	dec, dec_ok := net.percent_decode(raw_path, context.temp_allocator)
	if !dec_ok { return 0, false }
	_ = dec

	listener, err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if err != nil { return 0, false }
	defer net.close(listener)

	at, bound := net.bound_endpoint(listener)
	if bound != nil { return 0, false }

	if wake, derr := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Loopback, port = at.port}); derr == nil {
		net.close(wake)
	}

	client, _, aerr := net.accept_tcp(listener)
	if aerr != nil { return 0, false }
	defer net.close(client)
	_ = net.set_option(client, .Receive_Timeout, 5 * time.Second)
	buf: [64]byte
	n, rerr := net.recv_tcp(client, buf[:])
	if rerr != nil || n == 0 { return 0, false }
	if _, serr := net.send_tcp(client, buf[:n]); serr != nil { return 0, false }
	return at.port, true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["json_unmarshal_slice_struct"], 1)
	testing.expect_value(t, stats.rule_counts["json_marshal_float"], 1)
	testing.expect_value(t, stats.rule_counts["json_marshal_string"], 1)
	testing.expect_value(t, stats.rule_counts["net_tcp_socket_to_socket_handle"], 1)
	testing.expect_value(t, stats.rule_counts["net_endpoint_type"], 1)
	testing.expect_value(t, stats.rule_counts["net_ip_const"], 2)
	testing.expect_value(t, stats.rule_counts["net_listen_tcp"], 1)
	testing.expect_value(t, stats.rule_counts["net_bound_endpoint"], 1)
	testing.expect_value(t, stats.rule_counts["net_dial_tcp"], 1)
	testing.expect_value(t, stats.rule_counts["net_accept_tcp"], 1)
	testing.expect_value(t, stats.rule_counts["net_close"], 3)
	testing.expect_value(t, stats.rule_counts["net_set_option_timeout"], 1)
	testing.expect_value(t, stats.rule_counts["net_recv_tcp"], 1)
	testing.expect_value(t, stats.rule_counts["net_send_tcp"], 1)
	testing.expect_value(t, stats.rule_counts["net_percent_decode"], 1)

	testing.expectf(t, strings.contains(out, `#import "formula:socket"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "listener: socket.Socket_Handle,"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "json.parse_value(_alloc, _data)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `"webSocketDebuggerUrl"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `"devtoolsFrontendUrl"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, ").kind != .None { return"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "nerr.kind == .None ? string(num_data)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err != .None { return 0, false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if bound != .None { return 0, false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "derr == .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if aerr != .None { return 0, false }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if rerr != .None || n == 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "serr != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "socket.tcp_set_timeout_ms(socket.Tcp_Stream{handle = client}, i32(i64(5 * time.Second) / 1_000_000))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "socket.tcp_read(socket.Tcp_Stream{handle = client}, buf[:])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "socket.tcp_write(socket.Tcp_Stream{handle = client}, buf[:n])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "net.percent_decode(_buf, _s)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave18_fsx_os_mask_and_read_dir_err :: proc(t: ^testing.T) {
	watch_common := `package fsx
Watch :: struct {
	native: Watch_Native,
}
`
	watch_linux := `package fsx
import "core:os"
import "core:sys/linux"
Watch_Native :: struct {
	paths: map[linux.Wd]string,
}
close_linux :: proc(w: ^Watch) {
	n := &w.native
	for wd, p in w.native.paths {
		_ = wd
		delete(p)
	}
	delete(w.native.paths)
	if old, ok := n.paths[0]; ok { _ = old }
	n.paths[1] = "a"
}
read_dir :: proc(dir: string) -> ([]os.File_Info, os.Error) {
	infos, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil { return nil, err }
	return infos, nil
}
`
	watch_windows := `package fsx
Watch_Native :: struct {
	paths: [dynamic]string,
}
close_windows :: proc(w: ^Watch) {
	for p in w.native.paths { delete(p) }
	delete(w.native.paths)
}
`
	watch_other := `#+build !windows
#+build !linux
package fsx
Watch_Native :: struct {}
`
	inputs := [?]Source_Input{
		{filename = "src/fsx/watch.odin",         src = watch_common},
		{filename = "src/fsx/watch_linux.odin",   src = watch_linux},
		{filename = "src/fsx/watch_other.odin",   src = watch_other},
		{filename = "src/fsx/watch_windows.odin", src = watch_windows},
	}
	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	outs, all_ok := translate_package_sources(inputs[:], &opts, &stats)
	defer {
		for o in outs do delete(o)
		delete(outs)
	}

	testing.expect(t, all_ok)
	linux_out := outs[1]
	win_out := outs[3]
	testing.expectf(t, strings.contains(linux_out, "for _me0 in w.native.paths.entries"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "memory.allocator_free_string(context.allocator, p)"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "collections.map_alloc_destroy(&w.native.paths)"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "if old, ok := collections.map_alloc_get(&n.paths, 0); ok"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, `collections.map_alloc_set(&n.paths, 1, "a")`), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "os.read_directory_entries_err(context.allocator, dir)"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "if err != .None { return nil, err }"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(linux_out, "return infos, .None"), "linux:\n%s", linux_out)
	testing.expectf(t, strings.contains(win_out, "collections.array_alloc_slice(&w.native.paths)"), "win:\n%s", win_out)
	testing.expectf(t, strings.contains(win_out, "collections.array_alloc_destroy(&w.native.paths)"), "win:\n%s", win_out)
}

@(test)
test_wave18_raw_layout_f16_strings_compare :: proc(t: ^testing.T) {
	src := `package wave18_core

import "base:runtime"
import "core:strings"

Holder :: struct {
	props:  [dynamic]int,
	curves: [dynamic][4]f16,
}

OFF_LEN :: u32(offset_of(runtime.Raw_Dynamic_Array, len))
OFF_CAP :: u32(offset_of(runtime.Raw_Dynamic_Array, cap))
OFF_DATA :: u32(offset_of(runtime.Raw_Dynamic_Array, data))
SZ_DYN :: u32(size_of(runtime.Raw_Dynamic_Array))
OFF_SLICE_DATA :: u32(offset_of(runtime.Raw_Slice, data))
OFF_SLICE_LEN :: u32(offset_of(runtime.Raw_Slice, len))
SZ_SLICE :: u32(size_of(runtime.Raw_Slice))

touch :: proc(h: ^Holder, raw_ptr: rawptr, a, b: string) -> bool {
	r := (^runtime.Raw_Dynamic_Array)(&h.props)
	if r.len < r.cap { r.len += 1 }
	(cast(^runtime.Raw_Dynamic_Array)&h.props).len = 0
	r.allocator = runtime.Allocator{procedure = runtime.panic_allocator_proc}
	x := f16(1.5)
	append(&h.curves, [4]f16{f16(2.0), x, 0, 0})
	t0 := h.curves[0]
	v0 := f32(t0[0])
	v1 := f32(transmute(f16)u16(0x3c00))
	v2 := f64((^f16)(raw_ptr)^)
	_ = v0; _ = v1; _ = v2
	return strings.compare(a, b) < 0
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["offset_of_raw_dynamic_array"], 3)
	testing.expect_value(t, stats.rule_counts["size_of_raw_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["offset_of_raw_slice"], 2)
	testing.expect_value(t, stats.rule_counts["size_of_raw_slice"], 1)
	testing.expect_value(t, stats.rule_counts["raw_dynamic_array_cast_unwrap"], 2)
	testing.expect_value(t, stats.rule_counts["raw_dynamic_array_field"], 4)
	testing.expect_value(t, stats.rule_counts["runtime_panic_allocator_proc"], 1)
	testing.expect_value(t, stats.rule_counts["f16_cast_to_f32_to_f16"], 2)
	testing.expect_value(t, stats.rule_counts["f16_to_f32_cast"], 2)
	testing.expect_value(t, stats.rule_counts["f16_to_f64_cast"], 1)
	testing.expect_value(t, stats.rule_counts["strings_compare"], 1)

	testing.expectf(t, strings.contains(out, "OFF_LEN :: u32(offset_of(collections.Array(u8), count))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "OFF_CAP :: u32(offset_of(collections.Array(u8), capacity))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "OFF_DATA :: u32(offset_of(collections.Array(u8), data))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "SZ_DYN :: u32(size_of(collections.Array(u8)))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "OFF_SLICE_DATA :: u32(0)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "OFF_SLICE_LEN :: u32(size_of(rawptr))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "SZ_SLICE :: u32(size_of([]u8))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "r := &h.props"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if r.count < r.capacity { r.count += 1 }"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(&h.props).count = 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "x := math.f32_to_f16(f32(1.5))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "v0 := math.f16_to_f32(t0[0])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "v1 := math.f16_to_f32(transmute(math.Float16)u16(0x3c00))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "v2 := f64(math.f16_to_f32((^math.Float16)(raw_ptr)^))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `((proc "contextless" (_a, _b: string) -> int { if _a < _b do return -1; if _a > _b do return 1; return 0 })(a, b)) < 0`), "got:\n%s", out)
}

@(test)
test_wave18_platform_swizzles_and_soa_builtins :: proc(t: ^testing.T) {
	src := `package wave18_ui

import "core:fmt"
import "core:io"
import "core:unicode/utf8"

Pdf_Out :: struct { w: io.Writer, ok: bool }

pdf_put :: proc(p: ^Pdf_Out, bytes: []u8) {
	n, err := io.write(p.w, bytes)
	if err != nil || n != len(bytes) { p.ok = false }
}

pdf_putf :: proc(p: ^Pdf_Out, format: string, args: ..any) {
	buf: [64]u8
	pdf_put(p, transmute([]u8)fmt.bprintf(buf[:], format, ..args))
}

status_say :: proc(format: string, args: ..any, shown_ms := 3000) {
	_ = fmt.aprintf(format, ..args)
	_ = shown_ms
}

my_stream :: proc(data: rawptr, mode: io.Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From) -> (n: i64, err: io.Error) {
	return i64(len(p)), nil
}

Node :: struct { x: int }
Dock :: struct { nodes: #soa[dynamic]Node }

get_vec :: proc() -> [4]f32 { return {1, 2, 3, 4} }

exercise :: proc(p: ^Pdf_Out, d: ^Dock, raw: []u8, src_rect: [4]f32, tex: f32) {
	pdf_putf(p, "%d 0 obj\n", 42)
	pdf_putf(p, "endobj\n")
	status_say("item %d", 7, shown_ms = 500)

	s := string(raw)
	r1, _ := utf8.decode_rune(s)
	r2, _ := utf8.decode_rune(string(raw))
	r3, _ := utf8.decode_rune(raw)
	_ = r1; _ = r2; _ = r3

	srcn := src_rect / tex
	s0 := srcn.xy * tex
	s1 := srcn.zw * tex
	p3 := get_vec().xy - s0
	_ = s1; _ = p3

	tmp := make_soa(#soa[dynamic]Node, 0, 8)
	reserve_soa(&tmp, 16)
	append_soa(&tmp, Node{x = 1})
	resize_soa(&tmp, 2)
	clear_soa(&d.nodes)
	delete_soa(d.nodes)
	delete_soa(tmp)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["fmt_vararg_proc_param"], 2)
	testing.expect_value(t, stats.rule_counts["fmt_vararg_call_wrap"], 2)
	testing.expect_value(t, stats.rule_counts["return_nil_to_enum_none"], 1)
	testing.expect_value(t, stats.rule_counts["utf8_decode_rune_in_string"], 2)
	testing.expect_value(t, stats.rule_counts["swizzle_read"], 3)

	testing.expectf(t, strings.contains(out, "if err != .None || n != len(bytes)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "pdf_putf :: proc(p: ^Pdf_Out, format: string, args: ..fmt.Value)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "status_say :: proc(format: string, args: ..fmt.Value, shown_ms: int = 3000)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `pdf_putf(p, "%d 0 obj\n", fmt.value(42))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `pdf_putf(p, "endobj\n")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `status_say("item %d", fmt.value(7), shown_ms = 500)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return i64(len(p)), .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "r1, _ := utf8.decode_rune_in_string(s)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "r2, _ := utf8.decode_rune_in_string(string(raw))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "r3, _ := utf8.decode_rune(raw)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s0 := ([2]f32{srcn[0], srcn[1]}) * tex"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s1 := ([2]f32{srcn[2], srcn[3]}) * tex"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `p3 := ((proc "contextless" (_v: [4]f32) -> [2]f32 { return {_v[0], _v[1]} })(get_vec())) - s0`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "tmp := collections.array_alloc_make(context.allocator, Node, 8)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_reserve(&tmp, 16)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_append(&tmp, Node{x = 1})"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_ = collections.array_alloc_resize(&tmp, 2)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_clear(&d.nodes)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_destroy(&d.nodes)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_destroy(&tmp)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave19_labeled_blocks_and_if :: proc(t: ^testing.T) {
	src := `package sample

run :: proc(cond: bool) -> int {
	x := 0
	recording: {
		if !cond { x = 1; break recording }
		for i in 0 ..< 3 {
			if i == 2 { break recording }
			x += 1
		}
	}
	reading: if cond {
		if x > 0 { break reading }
		x = 99
	}
	return x
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["labeled_block_to_for"], 1)
	testing.expect_value(t, stats.rule_counts["labeled_if_to_for"], 1)
	testing.expectf(t, strings.contains(out, "recording: for _ in 0 ..< 1 {"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "break recording"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "reading: for _ in 0 ..< 1 { if cond {"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "break reading"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave19_process_and_local_structs :: proc(t: ^testing.T) {
	src := `package sample

import "core:io"
import "core:os"
import "core:strings"

start_child :: proc(allowed: bool) -> (p: os.Process, err: os.Error) {
	if !allowed { return {}, io.Error.Permission_Denied }
	return {}, nil
}

capture :: proc(p: os.Process) -> (int, []u8, cstring) {
	Errors :: struct {
		bytes: [dynamic]u8,
	}
	errors := new(Errors)
	s := errors.bytes[:]
	delete(errors.bytes)
	free(errors)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "/proc/self/exe")
	c := strings.to_cstring(&b) or_else ""
	return p.pid, s, c
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["io_error_to_os_error"], 1)
	testing.expect_value(t, stats.rule_counts["strings_to_cstring"], 1)
	testing.expect_value(t, stats.rule_counts["os_process_pid_read"], 1)
	testing.expectf(t, strings.contains(out, "return {}, os.Error.Permission_Denied"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "s := collections.array_alloc_slice(&errors.bytes)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_destroy(&errors.bytes)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.Allocator_Error"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return int(p.pid), s, c"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave19_render_atomics_and_fmt :: proc(t: ^testing.T) {
	src := `package sample

import "core:fmt"
import "core:log"
import "core:mem"
import "core:slice"
import "core:sync"
import "core:time"

State :: enum { Not_Started, Creating, Ready, Failed }
Flag :: enum u32 { A, B }
Flags :: distinct bit_set[Flag; u32]
Preload :: struct { state: State }
Item :: struct { a, b: int }

exercise :: proc(p: ^Preload, a, b: ^Item, ok: bool, bound: time.Duration, name: cstring, h: [^]f16, loc := #caller_location) -> (int, []u8, string) {
	F :: Flags{.A}
	_ = .A in F
	st := sync.atomic_load(&p.state)
	sync.atomic_store(&p.state, ok ? .Ready : .Failed)
	log.errorf("bad %s", name, location = loc)
	log.warnf("slow %v", bound)
	cmp := mem.compare_ptrs(a, b, size_of(Item))
	raw := mem.ptr_to_bytes(a)
	slice.ptr_swap_non_overlapping(a, b, size_of(Item))
	msg := fmt.tprintf("%v %s %v %v", st, name, bound, h[0])
	return cmp, raw, msg
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_distinct_bit_set"], 1)
	testing.expect_value(t, stats.rule_counts["local_const_comp_lit_to_var"], 1)
	testing.expect_value(t, stats.rule_counts["qualify_atomic_enum_dot"], 2)
	testing.expect_value(t, stats.rule_counts["log_fmt_call"], 2)
	testing.expect_value(t, stats.rule_counts["mem_compare_ptrs"], 1)
	testing.expect_value(t, stats.rule_counts["mem_ptr_to_bytes"], 1)
	testing.expect_value(t, stats.rule_counts["slice_ptr_swap_non_overlapping"], 1)
	testing.expectf(t, strings.contains(out, "Flags :: bit_set[Flag; u32]"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "F := Flags{.A}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "sync.atomic_store(&p.state, ok ? State.Ready : State.Failed)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `log.error(fmt.printf_alloc(context.allocator, "bad %s", fmt.value(string(name))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `log.warning(fmt.printf_alloc(context.allocator, "slow %v", fmt.value(i64(bound))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mem.bytes_compare(([^]u8)(a)[:int(size_of(Item))], ([^]u8)(b)[:int(size_of(Item))])"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "([^]u8)(a)[:size_of((a)^)]"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value((proc "contextless" (_v: State) -> string {`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(string(name))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(i64(bound))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(math.f16_to_f32(h[0]))"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave19_stdlib_os_slice_strings_posix :: proc(t: ^testing.T) {
	src := `package sample

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

Outcome :: enum { None, Ok }

is_space :: proc(r: rune) -> bool { return r == ' ' }
on_sig :: proc "c" (sig: posix.Signal) {}

exercise :: proc(rec: map[string]string, a, b: []string, fi: os.File_Info, mode: linux.Mode) -> (bool, string, []string, string) {
	has := os.is_file("/tmp/a")
	tmp, _ := os.temp_dir(context.temp_allocator)
	switch fi.type {
	case .Regular:
	case .Directory:
	case .Undetermined, .Symlink, .Named_Pipe, .Socket, .Block_Device, .Character_Device:
	}
	posix.signal(.SIGTERM, on_sig)
	keys, _ := slice.map_keys(rec, context.temp_allocator)
	_ = keys
	joined := slice.concatenate([][]string{a, b}, context.temp_allocator)
	trimmed := strings.trim_right_proc(strings.trim_left_proc(" hi ", is_space), is_space)
	for x in Outcome {
		_ = fmt.tprintf("%v", x)
	}
	lnk := linux.S_ISLNK(mode)
	return has && lnk, tmp, joined, trimmed
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["os_is_file"], 1)
	testing.expect_value(t, stats.rule_counts["os_temp_dir_to_temp_directory"], 1)
	testing.expect_value(t, stats.rule_counts["os_file_type_case_variant"], 1)
	testing.expect_value(t, stats.rule_counts["posix_signal_handler_rawptr"], 1)
	testing.expect_value(t, stats.rule_counts["slice_map_keys"], 1)
	testing.expect_value(t, stats.rule_counts["slice_concatenate"], 1)
	testing.expect_value(t, stats.rule_counts["strings_trim_proc"], 2)
	testing.expect_value(t, stats.rule_counts["fmt_value_enum"], 1)
	testing.expect_value(t, stats.rule_counts["linux_s_islnk"], 1)
	testing.expectf(t, strings.contains(out, "os.path_exists(_p) && !os.is_directory(_p)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "os.temp_directory(context.temp_allocator)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "case .Other, .Symlink:"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "posix.signal(.SIGTERM, transmute(rawptr)(on_sig))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.Map(string, string)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "utf8.decode_rune_string"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "utf8.decode_last_rune_string"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value((proc "contextless" (_v: Outcome) -> string { #partial switch _v { case .None: return "None"; case .Ok: return "Ok"; }; return "" })(x))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(transmute(u32)(mode) & linux.S_IFMT) == u32(0o120000)"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave20_fmt_value_struct_slice_and_union :: proc(t: ^testing.T) {
	src := `package wave20_fmt

import "core:encoding/json"
import "core:fmt"

Damage_Rect :: struct {
	x0, y0, x1, y1: i32,
}

Big_Struct :: struct {
	a, b, c, d, e: int,
}

Payload :: union {
	int,
	string,
}

Holder :: struct {
	rects: [16]Damage_Rect,
}

report :: proc(h: ^Holder, which: int, b: []u8, pids: []int, dyn: [dynamic]int, big: Big_Struct, pay: Payload, root: json.Object) -> string {
	s1 := fmt.tprintf("bytes=%v rect=%v pids=%v dyn=%v big=%v pay=%v", b, h.rects[which], pids, dyn, big, pay)
	if e, has := root["error"]; has {
		return fmt.tprintf("%s err=%v", s1, e)
	}
	return s1
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["fmt_value_struct_fields"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_slice"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_struct"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_value_union"], 2)
	testing.expectf(t, strings.contains(out, "fmt.value(b)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.allocator, "{x0=%v, y0=%v, x1=%v, y1=%v}", fmt.value(h.rects[which].x0), fmt.value(h.rects[which].y0), fmt.value(h.rects[which].x1), fmt.value(h.rects[which].y1))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.allocator, "[len=%d]", fmt.value(len(pids)))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.allocator, "[len=%d]", fmt.value(dyn.count))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value("<Big_Struct>")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value("<Payload>")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value("<json.Value>")`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "%!("), "format error in:\n%s", out)
}

@(test)
test_wave20_soa_removes_and_os_make_dir_rename_err :: proc(t: ^testing.T) {
	src := `package wave20_ui

import "core:os"

Panel :: struct { id: u32, node: i32 }

Dock :: struct {
	panels: #soa[dynamic]Panel,
}

take_err :: proc(e: os.Error) {}

run_ops :: proc(d: ^Dock, dir, src, dst: string) -> os.Error {
	ordered_remove_soa(&d.panels, 0)
	unordered_remove_soa(&d.panels, 1)
	inject_at_soa(&d.panels, 0, Panel{id = 7})
	last := pop_soa(&d.panels)
	prev, ok := pop_safe_soa(&d.panels)
	remove_range_soa(&d.panels, 0, 1)
	_ = last; _ = prev; _ = ok

	if err := os.make_directory(dir); err != nil {
		take_err(err)
		return err
	}
	if err := os.rename(src, dst); err != nil {
		take_err(err)
		return err
	}
	if os.rename(dst, src) == nil {
		return nil
	}
	return nil
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["ordered_remove_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["unordered_remove_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["inject_at_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["pop_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["pop_safe_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["remove_range_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["os_make_directory_err"], 1)
	testing.expect_value(t, stats.rule_counts["os_rename_err"], 2)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_ordered_remove(&d.panels, 0)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_unordered_remove(&d.panels, 1)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_inject_at(&d.panels, 0, Panel{id = 7})"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_pop_or_zero(&d.panels)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_pop(&d.panels)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_remove_range(&d.panels, 0, 1)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err := os.make_directory_err(dir); err != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if err := os.rename_err(src, dst); err != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if os.rename_err(dst, src) == .None"), "got:\n%s", out)
}

@(test)
test_wave20_bit_field_read_write_using_and_comp_lit :: proc(t: ^testing.T) {
	src := `package wave20_bf

Cell_Kind :: enum u8 {
	string,
	object,
}

Flags :: bit_field u8 {
	a:   bool | 1,
	val: u8 | 3,
}

Cell :: struct {
	size:     u32,
	using gc: bit_field u8 {
		kind:   Cell_Kind | 4,
		pinned: bool | 1,
		in_ext: bool | 1,
		flags:  u8 | 2,
	},
}

Object :: struct {
	using cell: Cell,
	using bits: bit_field u8 {
		extensible:     bool | 1,
		is_constructor: bool | 1,
	},
}

Named_Holder :: struct {
	using f: Flags,
	raw:     bit_field u16 { lo: u8 | 8, hi: u8 | 8 },
}

cell_new :: proc($T: typeid, kind: Cell_Kind) -> ^T {
	c: ^Cell = nil
	c.kind = kind
	return cast(^T)c
}

as_obj :: proc(p: rawptr) -> ^Object { return cast(^Object)p }

use_bf :: proc(p: rawptr, target: ^Object, nh: ^Named_Holder) -> bool {
	o := cell_new(Object, .object)
	o.pinned = true
	o.in_ext = false
	o.kind = .string
	o.is_constructor = target.is_constructor
	o.extensible = true
	as_obj(p).flags |= 1

	f := Flags{a = true, val = 5}
	_ = f.a && f.val == 5
	c := Cell{size = 16, kind = .object, pinned = true}
	_ = c.size

	nh.a = true
	nh.raw.hi = 7
	return o.pinned && o.kind == .string && !o.in_ext && o.flags & 1 != 0 && nh.raw.hi == 7
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect(t, stats.rule_counts["bit_field_read"] >= 7)
	testing.expect(t, stats.rule_counts["bit_field_write"] >= 8)
	testing.expect_value(t, stats.rule_counts["bit_field_comp_lit"], 1)
	testing.expect_value(t, stats.rule_counts["bit_field_struct_comp_lit"], 1)
	testing.expectf(t, strings.contains(out, "c.gc = (c.gc & ~u8(15)) | (u8(kind) & 15)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "o.gc |= u8(1 << 4)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "o.gc &= ~u8(1 << 5)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "o.gc = (o.gc & ~u8(15)) | (u8(Cell_Kind.string) & 15)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "o.bits = (o.bits & ~u8(1 << 1)) | (u8((((((target.bits >> 1) & 1) != 0)) ? 1 : 0)) << 1)") || strings.contains(out, "o.bits = (o.bits & ~u8(1 << 1)) | (u8(((((target.bits >> 1) & 1) != 0)) ? 1 : 0) << 1)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "o.bits |= u8(1)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "as_obj(p).gc |= ((u8(1) & 3) << 6)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "f := u8(u8(1) | ((u8(5) & 7) << 1))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "c := Cell{size = 16, gc = u8((u8(Cell_Kind.object) & 15) | (u8(1) << 4))}"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "nh.f |= u8(1)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "nh.raw = (nh.raw & ~u16(255 << 8)) | ((u16(7) & 255) << 8)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "Cell_Kind(o.gc & 15) == .string"), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, "using f: Flags"), "should strip using on named bit_field:\n%s", out)
}

@(test)
test_wave20_polymorphic_proc_cstring_literal_arg :: proc(t: ^testing.T) {
	src := `package wave20_svg

load :: proc(h: rawptr, fn: ^proc "c" (rawptr)) -> bool {
	sym :: proc(h: rawptr, name: cstring, to: ^$T) -> bool {
		_ = h; _ = name; _ = to
		return true
	}
	return sym(h, "rsvg_handle_new_from_data", fn)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["cstring_poly_lit_arg_cast"], 1)
	testing.expectf(t, strings.contains(out, `return sym(h, cstring("rsvg_handle_new_from_data"), fn)`), "got:\n%s", out)
}

@(test)
test_wave21_desktop_thread_data_and_name :: proc(t: ^testing.T) {
	src := `package wave21_desktop

import "core:thread"

Watch_State :: struct { fd: int }

thread_name :: proc() -> Maybe(string) { return "watch" }
worker :: proc(data: rawptr) { _ = data }

start :: proc(st: ^Watch_State, raw: rawptr) -> ^thread.Thread {
	_ = thread.create_and_start_with_data(raw, worker, name = nil)
	return thread.create_and_start_with_data(st, worker, priority = .Low, name = thread_name())
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["thread_data_rawptr"], 1)
	testing.expect_value(t, stats.rule_counts["thread_name_maybe_unwrap"], 2)
	testing.expectf(t, strings.contains(out, `thread.create_and_start_with_data(raw, worker, name = "")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `thread.create_and_start_with_data(rawptr(st), worker, priority = .Low, name = ((thread_name()).? or_else ""))`), "got:\n%s", out)
}

@(test)
test_wave21_ui_memory_slice_map_inject :: proc(t: ^testing.T) {
	src := `package wave21_ui_a

import "base:runtime"
import "core:mem"
import "core:slice"

Feature :: struct { tag: [4]u8, value: u32 }
Binding :: struct { code: int }
Keymap  :: struct { bindings: map[string]Binding }
Edit    :: struct { buf: [dynamic]u8 }

free_items :: proc(p: rawptr, typed: ^int, text: string, a: mem.Allocator) {
	mem.free(p, a)
	mem.free(typed)
	free(rawptr(raw_data(text)), runtime.heap_allocator())
}

toggle :: proc(list: []Feature, tag: [4]u8) -> []Feature {
	out := slice.clone_to_dynamic(list, context.temp_allocator)
	for &f in out {
		if f.tag == tag { f.value = 1; return out[:] }
	}
	append(&out, Feature{tag = tag, value = 1})
	return out[:]
}

bound :: proc(km: ^Keymap, id: string) -> (b: Binding, ok: bool) {
	return km.bindings[id]
}

insert_txt :: proc(e: ^Edit, idx: int, text: string) {
	inject_at_elems(&e.buf, idx, ..transmute([]u8)text)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["free_rawptr"], 2)
	testing.expect_value(t, stats.rule_counts["free_ptr"], 1)
	testing.expect_value(t, stats.rule_counts["slice_clone_to_dynamic"], 1)
	testing.expect_value(t, stats.rule_counts["inject_at_spread_dynamic_array"], 1)
	testing.expectf(t, strings.contains(out, "mem.allocator_free_ptr(a, (^u8)(p))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mem.allocator_free_ptr(context.allocator, typed)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mem.allocator_free_ptr(os.heap_allocator(), (^u8)(rawptr(raw_data(text))))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(proc(_a: Allocator, _s: []Feature) -> collections.Array(Feature)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "for &f in collections.array_alloc_slice(&out)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return collections.array_alloc_slice(&out)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return collections.map_alloc_get(&km.bindings, id)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "collections.array_alloc_inject_at(_arr, _idx + _k, _item)"), "got:\n%s", out)
}

@(test)
test_wave21_ui_structs_math_switch_and_shadow_proc :: proc(t: ^testing.T) {
	src := `package wave21_ui_b

import "base:runtime"
import "core:math"
import "core:math/linalg"

Vec2 :: [2]f32
Mod  :: enum { Ctrl, Shift }
Mods :: bit_set[Mod]

Palette :: struct {
	go: struct { id, act: string, due: bool },
}

Table_Data :: struct {
	groups: [dynamic]int,
}

cleanup :: proc(p: ^Palette, d: ^Table_Data, target: string) {
	delete(p.go.id)
	delete(p.go.act)

	Open :: struct { target: string }
	o := new(Open, runtime.heap_allocator())
	o.target = target
	work :: proc(raw: rawptr) {
		o := (^Open)(raw)
		delete(o.target, runtime.heap_allocator())
		free(o, runtime.heap_allocator())
	}
	work(o)

	Group_Ctx :: struct { d: ^Table_Data }
	cmp :: proc(raw: rawptr, a, b: int) -> bool {
		x := (^Group_Ctx)(raw)
		return x.d.groups[a] < x.d.groups[b]
	}
	_ = cmp
}

rgb_of :: proc(r, g, b: f32) -> u32 {
	byte :: proc(l: f32) -> u32 { return u32(math.round(l * 255)) }
	return byte(r) << 16 | byte(g) << 8 | byte(b)
}

clamp_and_dist :: proc(a, b: Vec2, x, y: f32) -> f32 {
	if math.is_inf(x, 0) { return 0 }
	return math.max(math.min(x, y), linalg.length(a - b))
}

handle_mods :: proc(mods: Mods) -> int {
	ctrl := Mods{.Ctrl}
	shift := Mods{.Shift}
	switch mods {
	case {}:    return 0
	case ctrl:  return 1
	case shift: return 2
	case:       return -1
	}
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["delete_string"], 3)
	testing.expect_value(t, stats.rule_counts["rename_builtin_shadow_proc"], 1)
	testing.expect_value(t, stats.rule_counts["math_min_max_to_builtin"], 2)
	testing.expect_value(t, stats.rule_counts["math_is_inf_sign"], 1)
	testing.expect_value(t, stats.rule_counts["linalg_length_array"], 1)
	testing.expect_value(t, stats.rule_counts["switch_runtime_case_to_tagless"], 1)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_string(context.allocator, p.go.id)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_string(context.allocator, p.go.act)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "memory.allocator_free_string(os.heap_allocator(), o.target)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return x.d.groups.data[a] < x.d.groups.data[b]"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_fn_byte :: proc(l: f32) -> u32"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "return _fn_byte(r) << 16 | _fn_byte(g) << 8 | _fn_byte(b)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if math.is_inf(x)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "max(min(x, y),"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `linalg.sqrt(_v[0] * _v[0] + _v[1] * _v[1])`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "case mods == {}:"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "case mods == ctrl:"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "case mods == shift:"), "got:\n%s", out)
}

@(test)
test_wave21_site_and_js :: proc(t: ^testing.T) {
	src := `package wave21_site_js

import "core:fmt"
import "core:mem"
import "core:os"
import "core:simd"
import "core:strings"

NAN :: f64(0h7ff8_0000_0000_0000)
INF :: f64(0h7ff0_0000_0000_0000)

site_ops :: proc() -> bool {
	made, made_err := os.make_directory_temp("", "tmp-", context.allocator)
	if made_err != nil { fmt.eprintfln("err: %v", made_err); return false }
	b := strings.builder_make()
	ws := strings.write_string
	wb := strings.write_byte
	ws(&b, made)
	wb(&b, '\n')
	return true
}

js_ops :: proc(a, b: #simd[16]u8, arr: ^[dynamic]u8, mode: mem.Allocator_Mode) -> (mem.Allocator_Error, mem.Allocator_Mode) {
	Jit_Fn :: #type proc "c" (x: int) -> u64
	fn := transmute(Jit_Fn)uintptr(0)
	_ = fn
	if simd.reduce_or(simd.lanes_ne(a, b)) != 0 {
		return .Out_Of_Memory, .Free
	}
	err: mem.Allocator_Error
	err = reserve(arr, 16)
	m := mode == .Resize ? .Alloc : .Alloc_Non_Zeroed
	return err, m
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_helper_type"], 1)
	testing.expectf(t, strings.contains(out, "NAN :: f64(math.NAN_F64)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "INF :: f64(math.INF_F64)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "if made_err != .None"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "fmt.value(int(made_err))"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "ws := strings.allocator_builder_append_string"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "wb := strings.allocator_builder_append_byte"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `Jit_Fn :: proc "c" (x: int) -> u64`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "intrinsics.simd_reduce_or(intrinsics.simd_lanes_ne(a, b)) != 0"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "(mem.Allocator_Error.None if collections.array_alloc_reserve(arr, 16) else mem.Allocator_Error.Out_Of_Memory)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "mode == .Resize ? .Allocate : .Allocate_Non_Zeroed"), "got:\n%s", out)
}

@(test)
test_wave21_odin_tokenizer_inline :: proc(t: ^testing.T) {
	src := `package wave21_tok

import "core:odin/tokenizer"

scan_idents :: proc(text: string) -> int {
	t: tokenizer.Tokenizer
	tokenizer.init(&t, text, "a.odin", proc(pos: tokenizer.Pos, msg: string, args: ..any) {})
	toks := make([dynamic]tokenizer.Token, context.temp_allocator)
	for {
		tok := tokenizer.scan(&t)
		if tok.kind == .EOF { break }
		if tok.kind == .Ident { append(&toks, tok) }
	}
	return len(toks)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["strip_inlined_stdlib_import"], 1)
	testing.expect(t, stats.rule_counts["odin_tokenizer_inline"] >= 4)
	testing.expect(t, !strings.contains(out, "core:odin/tokenizer"))
	testing.expect(t, !strings.contains(out, "formula:lexer"))
	testing.expectf(t, strings.contains(out, "t: _Odin_Tokenizer"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_odin_tok_init(&t, text, "a.odin")`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "tok := _odin_tok_scan(&t)"), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, "_Odin_Token :: struct"), "got:\n%s", out)
}

@(test)
test_wave22_reflect_type_info_and_any :: proc(t: ^testing.T) {
	// File without core:reflect import: auto-imports formula:reflect for Type_Info, type_info_of, and standalone any.
	src := `package wave22_reflect

import "base:runtime"
import "core:fmt"

Point :: struct {
	x, y: f32,
}

inspect_any :: proc(v: any) -> string {
	any_flag := false
	_ = any_flag
	ti := type_info_of(v.id)
	if ptr, ok := runtime.type_info_base(ti).variant.(runtime.Type_Info_Pointer); ok && ptr.elem != nil {
		return fmt.tprint(any{v.data, ti.id})
	}
	if _, ok := ti.variant.(runtime.Type_Info_Slice); ok {
		s := (^runtime.Raw_Slice)(v.data)
		return fmt.tprintf("%d", s.len)
	}
	return fmt.tprint(ti.id)
}

inspect_generic :: proc(p: ^$T, id: typeid) -> (^runtime.Type_Info, ^runtime.Type_Info, ^runtime.Type_Info, ^runtime.Type_Info) {
	_ = p
	return type_info_of(T), type_info_of(f32), type_info_of([]Point), type_info_of(id)
}

log_fmt :: proc(format: string, args: ..any) -> string {
	return fmt.tprintf(format, ..args)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, len(stats.unmapped_imports), 0)
	testing.expectf(t, strings.contains(out, `#import "formula:reflect"`), "expected auto-import formula:reflect:\n%s", out)
	testing.expectf(t, strings.contains(out, `inspect_any :: proc(v: reflect.Any) -> string`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `ti := reflect.type_info_of(v.id)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `reflect.type_info_base(ti).variant.(reflect.Type_Info_Pointer)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value((reflect.Any{v.data, ti.id}).data)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `s := (^_Raw_Slice)(v.data)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `_Raw_Slice :: struct`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `case typeid_of(string): return "string"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `reflect.type_info_of(typeid_of(T)), reflect.type_info_of(typeid_of(f32)), reflect.type_info_of(typeid_of([]Point)), reflect.type_info_of(id)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `log_fmt :: proc(format: string, args: ..fmt.Value) -> string`), "vararg ..any must stay fmt.Value:\n%s", out)
}

@(test)
test_wave22_js_vmem_context_arena_and_mem_alloc :: proc(t: ^testing.T) {
	src := `package wave22_js

import "base:runtime"
import "core:mem"
import vmem "core:mem/virtual"

Context :: struct {
	id: int,
}

Runtime :: struct {
	caller_context: runtime.Context,
	contexts:       [dynamic]^Context,
	scratch:        mem.Dynamic_Arena,
}

runtime_ctx :: proc(rt: ^Runtime) -> runtime.Context {
	return rt.caller_context
}

open_ctx :: proc(rt: ^Runtime, size: int) -> ^Context {
	rt.contexts = make([dynamic]^Context, context.allocator)
	data, err := vmem.reserve(uint(size))
	if err != nil || data == nil { return nil }
	if vmem.commit(raw_data(data), uint(size)) != nil {
		vmem.release(raw_data(data), uint(size))
		return nil
	}
	p, aerr := mem.alloc(size, 16, context.allocator)
	if aerr != nil || p == nil { return nil }
	return new(Context, context.allocator)
}

arena_ops :: proc(rt: ^Runtime, a: ^mem.Dynamic_Arena) -> int {
	s := &rt.scratch
	mem.dynamic_arena_reset(s)
	for len(s.unused_blocks) > 1 {
		mem.free(pop(&s.unused_blocks), s.block_allocator)
	}
	n := len(a.used_blocks) + len(a.unused_blocks)
	if a.current_block != nil { n += 1 }
	return n * a.block_size
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["rename_pkg_context"], 1)
	testing.expect_value(t, stats.rule_counts["virtual_vmem_to_os"], 3)
	testing.expect_value(t, stats.rule_counts["mem_alloc_to_allocator_bytes"], 1)
	testing.expect_value(t, stats.rule_counts["strip_dynamic_arena_unused_blocks_loop"], 1)
	testing.expect_value(t, stats.rule_counts["dynamic_arena_used_blocks_len"], 1)
	testing.expect_value(t, stats.rule_counts["dynamic_arena_unused_blocks_len"], 1)
	testing.expect_value(t, stats.rule_counts["dynamic_arena_current_block"], 1)
	testing.expectf(t, strings.contains(out, `_Pkg_Context :: struct`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `caller_context: Context,`), "prelude Context preserved:\n%s", out)
	testing.expectf(t, strings.contains(out, `runtime_ctx :: proc(rt: ^Runtime) -> Context`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `open_ctx :: proc(rt: ^Runtime, size: int) -> ^_Pkg_Context`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `collections.array_alloc_make(context.allocator, ^_Pkg_Context, 0)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.allocator_new(context.allocator, _Pkg_Context)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `data, err := vmem.vmem_reserve(uint(size))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if err != .None || data == nil`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if vmem.vmem_commit(raw_data(data), uint(size)) != .None`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `vmem.vmem_release(raw_data(data), uint(size))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.allocator_allocate_bytes_err(_a, _sz, _al)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if aerr != .None || p == nil`), "got:\n%s", out)
	testing.expectf(t, !strings.contains(out, `unused_blocks`), "unused_blocks must be lowered:\n%s", out)
	testing.expectf(t, strings.contains(out, `if a.current != nil`), "got:\n%s", out)
}

@(test)
test_wave22_toolbox_and_site_os_errors :: proc(t: ^testing.T) {
	src := `package wave22_os

import "core:fmt"
import "core:os"

ops :: proc(root, dst, src_dir: string) -> bool {
	if os.set_working_directory(root) != nil { return false }
	abs, err := os.get_absolute_path(root, context.temp_allocator)
	if err != nil { fmt.eprintfln("abs: %v", err); return false }
	if cerr := os.copy_directory_all(dst, src_dir); cerr != nil {
		fmt.eprintfln("copy: %v", cerr)
		return false
	}
	w: os.Walker
	os.walker_init_path(&w, abs)
	defer os.walker_destroy(&w)
	for info in os.walker_walk(&w) {
		if path, werr := os.walker_error(&w); werr != nil {
			fmt.eprintfln("walk %s: %v", path, werr)
			return false
		}
		_ = info
	}
	pids, perr := os.process_list(context.temp_allocator)
	if perr != nil { return false }
	for pid in pids {
		info, ierr := os.process_info_by_pid(pid, {.Command_Line}, context.temp_allocator)
		if ierr == nil { _ = info }
	}
	return true
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `if os.set_working_directory(root) != .None`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if err != .None { _ = os.write_standard_error(fmt.printf_alloc(context.allocator, "abs: %v\n", fmt.value(int(err))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if cerr := os.copy_directory_all(dst, src_dir); cerr != .None`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(int(cerr))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `w = os.walker_create_path(abs)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `werr != .None`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(int(werr))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if perr != .None`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if ierr == .None`), "got:\n%s", out)
}

@(test)
test_wave23_any_param_wrapping :: proc(t: ^testing.T) {
	src := `package wave23_any

import "core:fmt"

State :: struct {
	build_index: u64,
}

boxes_built :: proc(s: ^State) -> int { return int(s.build_index) }

watch :: proc(label: string, value: any) { _ = label; _ = value }

forward :: proc(label: string, value: any) {
	watch(label, value)
}

view :: proc(s: ^State) {
	watch("build", s.build_index)
	watch("boxes", boxes_built(s))
	watch("focus", fmt.tprintf("%x", s.build_index))
	watch("empty", nil)
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["any_param_wrap"], 4)
	testing.expectf(t, strings.contains(out, `#import "formula:reflect"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `#import "formula:memory"`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `watch(label, value)`), "existing any must not double-wrap:\n%s", out)
	testing.expectf(t, strings.contains(out, `watch("build", reflect.Any{data = &(s.build_index), id = typeid_of(u64)})`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `watch("boxes", ((proc(_v: int) -> reflect.Any { _p := memory.allocator_new(context.allocator, int); _p^ = _v; return reflect.Any{data = _p, id = typeid_of(int)} })(boxes_built(s))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `watch("focus", ((proc(_v: string) -> reflect.Any { _p := memory.allocator_new(context.allocator, string); _p^ = _v; return reflect.Any{data = _p, id = typeid_of(string)} })(fmt.printf_alloc(context.temp_allocator, "%x", fmt.value(s.build_index)))))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `watch("empty", reflect.Any{})`), "got:\n%s", out)
}

@(test)
test_wave23_intrinsics_mem_and_mem_resize :: proc(t: ^testing.T) {
	src := `package wave23_mem

import "base:intrinsics"
import "core:mem"

grow :: proc(p: rawptr, old_size, new_size: int, alloc: mem.Allocator) -> (rawptr, mem.Allocator_Error) {
	if new_size < old_size {
		intrinsics.mem_zero(rawptr(uintptr(p) + uintptr(new_size)), old_size - new_size)
	}
	np, err := mem.resize(p, old_size, new_size, 16, alloc)
	if err != nil {
		intrinsics.mem_copy_non_overlapping(np, p, min(old_size, new_size))
		intrinsics.mem_copy(np, p, min(old_size, new_size))
	}
	return np, err
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["intrinsics_mem_copy_to_memory"], 2)
	testing.expect_value(t, stats.rule_counts["intrinsics_mem_zero_to_memory"], 1)
	testing.expect_value(t, stats.rule_counts["mem_resize_to_allocator_bytes"], 1)
	testing.expectf(t, strings.contains(out, `mem.set(rawptr(uintptr(p) + uintptr(new_size)), 0, old_size - new_size)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.copy_mem(np, p, min(old_size, new_size))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.allocator_resize_bytes(_a, ([^]u8)(_p)[:_old], _new, _al)`), "got:\n%s", out)
}

@(test)
test_wave23_plugins_and_sync_and_strings :: proc(t: ^testing.T) {
	src := `package wave23_plugins

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "base:intrinsics"

Icon_Name :: distinct string

Queue :: struct {
	lock:     sync.Mutex,
	came:     sync.Cond,
	messages: [dynamic]int,
}

take :: proc(q: ^Queue, icon: Icon_Name, rel: string) -> (int, []string) {
	sync.lock(&q.lock)
	defer sync.unlock(&q.lock)
	for len(q.messages) == 0 { sync.wait(&q.came, &q.lock) }
	sync.signal(&q.came)
	sync.broadcast(&q.came)
	fmt.assertf(icon != "", "bad icon: %s", string(icon))
	parts := strings.split_multi(rel, {"/", "\\"}, context.temp_allocator)
	_ = intrinsics.syscall(linux.SYS_landlock_create_ruleset, 0, 0, 0)
	_ = intrinsics.syscall(linux.SYS_close, 0)
	return pop_front(&q.messages), parts
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["pop_front_dynamic_array"], 1)
	testing.expect_value(t, stats.rule_counts["sync_cond_op"], 3)
	testing.expect_value(t, stats.rule_counts["strings_split_multi"], 1)
	testing.expect_value(t, stats.rule_counts["fmt_assertf"], 1)
	testing.expect_value(t, stats.rule_counts["distinct_string_lit_cmp"], 1)
	testing.expect_value(t, stats.rule_counts["linux_sys_const"], 2)
	testing.expectf(t, strings.contains(out, `sync.cond_wait(&q.came, &q.lock)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `sync.cond_signal(&q.came)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `sync.cond_broadcast(&q.came)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `collections.array_alloc_pop_front_or_zero(&q.messages)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if !(string(icon) != "") { panic(fmt.printf_alloc(context.allocator, "bad icon: %s", fmt.value(string(icon)))) }`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `[]string{"/", "\\"}`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `intrinsics.syscall(uintptr(444), 0, 0, 0)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `intrinsics.syscall(linux.SYS_CLOSE, 0)`), "got:\n%s", out)
}

@(test)
test_wave23_devtools_site_and_local_proc_order :: proc(t: ^testing.T) {
	src := `package wave23_devtools

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strings"

Reason :: enum { No, Resize, Theme }

marshal_val :: proc(v: json.Value) -> (string, bool) {
	data, err := json.marshal(v, allocator = context.temp_allocator)
	return string(data), err == nil
}

clone_and_destroy :: proc(p: json.Object) {
	h := context.allocator
	c := json.clone_value(p, h)
	json.destroy_value(c, h)
}

enum_array_iter :: proc(sb: ^strings.Builder, sock: net.TCP_Socket) -> bool {
	whole: [Reason]int
	for n, why in whole {
		fmt.sbprintf(sb, "%v:%d", why, n)
	}
	net.shutdown(sock, .Both)
	return len(sb.buf) > 0 && sb.buf[len(sb.buf) - 1] != '-'
}

run_local :: proc() -> bool {
	first :: proc() -> bool {
		return second()
	}
	second :: proc() -> bool {
		return true
	}
	return first()
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["json_marshal_value"], 1)
	testing.expect_value(t, stats.rule_counts["json_clone_value"], 1)
	testing.expect_value(t, stats.rule_counts["json_destroy_value"], 1)
	testing.expect_value(t, stats.rule_counts["net_shutdown"], 1)
	testing.expect_value(t, stats.rule_counts["strings_builder_buf_index"], 1)
	testing.expect_value(t, stats.rule_counts["reorder_local_proc_decls"], 1)
	testing.expectf(t, strings.contains(out, `json.marshal_value(v, context.temp_allocator)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `json.clone_value(json.Value(p), h)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `json.destroy_value(h, c)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value((proc "contextless" (_v: Reason) -> string { #partial switch _v { case .No: return "No"; case .Resize: return "Resize"; case .Theme: return "Theme"; }; return "" })(why))`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `socket.shutdown(socket.TCP_Socket{handle = sock}, .Both)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `sb.data[sb.length - 1] != '-'`), "got:\n%s", out)
	second_pos := strings.index(out, "second :: proc()")
	first_pos := strings.index(out, "first :: proc()")
	testing.expectf(t, second_pos >= 0 && first_pos > second_pos, "second must precede first:\n%s", out)
}

@(test)
test_wave23_collection_index_and_enum_variant :: proc(t: ^testing.T) {
	lib_src := `package config
Unit :: enum { None, Px, Em }
Holder :: struct { items: [dynamic]int }
`
	app_src := `package app
import "core:fmt"
import "gt:config"

show :: proc(h: ^config.Holder) -> string {
	unit := config.Unit.None
	x := h.items[0]
	return fmt.tprintf("%v:%d", unit, x)
}
`
	idx: Project_Index
	project_index_init(&idx, "/app")
	defer project_index_destroy(&idx)

	lib_file := ast.File{src = lib_src, fullpath = "/lib/config/config.odin"}
	p := parser.default_parser()
	{
		context.allocator = context.temp_allocator
		testing.expect(t, parser.parse_file(&p, &lib_file))
	}
	defer free_all(context.temp_allocator)

	lib_files := [1]^ast.File{&lib_file}
	project_index_add_package(&idx, "/lib/config", "config", lib_files[:], nil, "gt")

	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)

	opts := Translate_Options{
		import_map = imap,
		project    = &idx,
	}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(app_src, "/app/main.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `h.items.data[0]`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value((proc "contextless" (_v: config.Unit) -> string { #partial switch _v { case .None: return "None"; case .Px: return "Px"; case .Em: return "Em"; }; return "" })(unit))`), "got:\n%s", out)
}

@(test)
test_wave24_poly_hoist_array_len_math_const_and_string_from_ptr :: proc(t: ^testing.T) {
	src := `package demo
import "core:math"
import "core:strings"

names := [?]string{"Eng", "Design", "Sales"}

State :: struct {
	counts: [len(names)]int,
}

panel :: proc(build: proc(data: ^$T), data: ^T) {
	_ = build
	_ = data
}

calc :: proc(i: int, p: ^u8, n: int) -> (f32, string) {
	a := -math.PI / 2 + f32(i) * math.TAU / 5
	s := strings.string_from_ptr(p, n)
	return a, s
}
`
	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(src, "demo.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["poly_hoist_from_proc_param"], 1)
	testing.expect_value(t, stats.rule_counts["array_len_const_fold"], 1)
	testing.expect_value(t, stats.rule_counts["math_untyped_const"], 2)
	testing.expect_value(t, stats.rule_counts["strings_string_from_ptr"], 1)
	testing.expectf(t, strings.contains(out, `panel :: proc(build: proc(data: ^T), data: ^$T)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `counts: [3]int`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `3.14159265358979323846`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `6.28318530717958647692`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `string(([^]u8)(rawptr(p))[:n])`), "got:\n%s", out)
}

@(test)
test_wave24_tk_os_process_filepath_clean_linux_rlimit_and_json_marshal_struct :: proc(t: ^testing.T) {
	src := `package tkdemo
import "core:encoding/json"
import "core:os"
import "core:path/filepath"
import "core:sys/linux"

Entry :: struct {
	name:  string,
	files: []string,
}

Catalog :: struct {
	entries: []Entry,
}

run_all :: proc(p: string, cmd: []string, entries: []Entry) -> bool {
	cleaned, _ := filepath.clean(p, context.temp_allocator)
	_ = cleaned
	fi, ferr := os.stat(p, context.temp_allocator)
	if ferr == nil && fi.mode & os.Permissions_Execute_All != {} {}
	lim: linux.RLimit
	if linux.getrlimit(.STACK, &lim) != nil { return false }
	st, _, _, err := os.process_exec({command = cmd}, context.temp_allocator)
	if err == nil && st.exited {}
	proc_h, serr := os.process_start({command = cmd})
	if serr != nil { return false }
	_ = proc_h
	bytes, merr := json.marshal(Catalog{entries = entries}, {pretty = true}, context.temp_allocator)
	return merr == nil && len(bytes) > 0
}
`
	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(src, "tkdemo.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["filepath_clean_two_value"], 1)
	testing.expect_value(t, stats.rule_counts["os_permissions_const"], 1)
	testing.expect_value(t, stats.rule_counts["linux_getrlimit"], 1)
	testing.expect_value(t, stats.rule_counts["linux_errno_nil_to_none"], 1)
	testing.expect_value(t, stats.rule_counts["os_process_exec"], 1)
	testing.expect_value(t, stats.rule_counts["os_process_start"], 1)
	testing.expect_value(t, stats.rule_counts["json_marshal_struct"], 1)
	testing.expectf(t, strings.contains(out, `filepath.normalize(&_ar, _p)`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `os.Permissions{.Execute_User, .Execute_Group, .Execute_Other}`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `!= .NONE`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `os.run_process_capture_with_options`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `if err == .None && st.exited`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.process_fork()`), "got:\n%s", out)
	testing.expectf(t, strings.contains(out, `"entries"`), "got:\n%s", out)
}

@(test)
test_wave24_cross_pkg_forward_enum_alias :: proc(t: ^testing.T) {
	draw_src := `package draw
import "../render"
Blend_Mode :: render.Blend_Mode
`
	render_src := `package render
Blend_Mode :: enum u8 { Normal, Multiply }
`
	app_src := `package app
import "core:fmt"
import "gt:draw"

label :: proc(i: int) -> string {
	return fmt.tprintf("%v", draw.Blend_Mode(i))
}
`
	idx: Project_Index
	project_index_init(&idx, "/app")
	defer project_index_destroy(&idx)

	p := parser.default_parser()
	draw_file := ast.File{src = draw_src, fullpath = "/lib/draw/effects.odin"}
	render_file := ast.File{src = render_src, fullpath = "/lib/render/render.odin"}
	{
		context.allocator = context.temp_allocator
		testing.expect(t, parser.parse_file(&p, &draw_file))
		testing.expect(t, parser.parse_file(&p, &render_file))
	}
	defer free_all(context.temp_allocator)

	// Index `draw` BEFORE `render` to verify `owned_strings` lifetime in `symtab_build`.
	draw_files := [1]^ast.File{&draw_file}
	render_files := [1]^ast.File{&render_file}
	project_index_add_package(&idx, "/lib/draw", "draw", draw_files[:], nil, "gt")
	project_index_add_package(&idx, "/lib/render", "render", render_files[:], nil, "gt")

	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap, project = &idx}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(app_src, "/app/main.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `fmt.value((proc "contextless" (_v: draw.Blend_Mode) -> string { #partial switch _v { case .Normal: return "Normal"; case .Multiply: return "Multiply"; }; return "" })(draw.Blend_Mode(i)))`), "got:\n%s", out)
}

@(test)
test_wave25_deferred_proc_attributes :: proc(t: ^testing.T) {
	src := `package demo

import "gt:ui"

Box_Flags :: distinct u32
Cross_Align :: enum { Start, Center }
Pass :: struct {}
Renderer :: struct {}
Surface :: struct {}
Cell_Range :: struct {}
Cell_Row :: struct {}
Cell_Row_Options :: struct {}
Dock :: struct {}
Lazy :: struct {}

@(require_results, deferred_none = ui.pop_parent)
row :: proc(cross := Cross_Align.Start, flags: Box_Flags = {}, id: string = "") -> bool {
	return true
}

@(deferred_in = surface_use)
surface_scope :: proc(r: ^Renderer, s: ^Surface) {
	surface_use(r, s)
}

@(require_results, deferred_in = well_end)
well :: proc(id: string, edge := true) -> bool {
	return edge
}

@(private, require_results, deferred_out = row_end)
sub_row :: proc(p: ^Pass, label, id: string) -> bool {
	return true
}

@(deferred_out = cell_row_end)
cell_row :: proc(id: string, st: ^Cell_Row, count: int, o: Cell_Row_Options) -> (cells: Cell_Range, ok: bool) {
	return {}, true
}

@(deferred_out = lazy_end)
lazy_begin :: proc(all := false) -> (lz: ^Lazy) {
	return nil
}

@(require_results, deferred_in_out = dock_panel_end)
dock_panel :: proc(d: ^Dock, panel: u32) -> bool {
	return true
}

@(private = "file", deferred_in_by_ptr = finish_ptr)
begin_ptr :: proc(a: int, b: string) -> (int, bool) {
	return a, true
}

@(deferred_none = pop_tags)
tags :: proc(names: ..string) -> bool {
	return len(names) > 0
}

@(deferred_in = tags_end)
tags_in :: proc(names: ..string) {
	_ = names
}

@(private = "file")
@(deferred_out = mixed_end)
// comment between attribute and proc
mixed_ret :: proc(_: int, _: ^Pass) -> (first: int, _: bool) {
	return 1, true
}

@(deferred_in = anon_end)
anon_params :: proc(int, ^Pass) -> bool {
	return true
}
`
	imap, imap_ok := import_map_build("")
	testing.expect(t, imap_ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	out, ok := translate_source(src, "deferred_demo.odin", &opts, &stats)
	defer delete(out)

	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expect_value(t, stats.rule_counts["lower_deferred_proc"], 12)
	testing.expect_value(t, stats.flagged_counts["stripped_attribute"], 0)

	// 1. deferred_none with qualified callee + defaults + stripped require_results
	testing.expectf(t, strings.contains(out,
`row :: proc(cross: Cross_Align = Cross_Align.Start, flags: Box_Flags = {}, id: string = "") -> bool #expand {
	__deferred_r0 := __row_impl(cross, flags, id)
	defer ui.pop_parent()
	return __deferred_r0
}

@(private = "file")
__row_impl :: proc(cross: Cross_Align = Cross_Align.Start, flags: Box_Flags = {}, id: string = "") -> bool {`), "row mismatch:\n%s", out)

	// 2. deferred_in with void return
	testing.expectf(t, strings.contains(out,
`surface_scope :: proc(r: ^Renderer, s: ^Surface) #expand {
	__surface_scope_impl(r, s)
	defer surface_use(r, s)
}

@(private = "file")
__surface_scope_impl :: proc(r: ^Renderer, s: ^Surface) {`), "surface_scope mismatch:\n%s", out)

	// 3. deferred_in with non-void return and default param
	testing.expectf(t, strings.contains(out,
`well :: proc(id: string, edge: bool = true) -> bool #expand {
	__deferred_r0 := __well_impl(id, edge)
	defer well_end(id, edge)
	return __deferred_r0
}

@(private = "file")
__well_impl :: proc(id: string, edge: bool = true) -> bool {`), "well mismatch:\n%s", out)

	// 4. deferred_out with @(private) + grouped parameters
	testing.expectf(t, strings.contains(out,
`@(private)
sub_row :: proc(p: ^Pass, label, id: string) -> bool #expand {
	__deferred_r0 := __sub_row_impl(p, label, id)
	defer row_end(__deferred_r0)
	return __deferred_r0
}

@(private = "file")
__sub_row_impl :: proc(p: ^Pass, label, id: string) -> bool {`), "sub_row mismatch:\n%s", out)

	// 5. deferred_out with multi named returns
	testing.expectf(t, strings.contains(out,
`cell_row :: proc(id: string, st: ^Cell_Row, count: int, o: Cell_Row_Options) -> (cells: Cell_Range, ok: bool) #expand {
	cells, ok = __cell_row_impl(id, st, count, o)
	defer cell_row_end(cells, ok)
	return
}

@(private = "file")
__cell_row_impl :: proc(id: string, st: ^Cell_Row, count: int, o: Cell_Row_Options) -> (cells: Cell_Range, ok: bool) {`), "cell_row mismatch:\n%s", out)

	// 6. deferred_out with single named return
	testing.expectf(t, strings.contains(out,
`lazy_begin :: proc(all: bool = false) -> (lz: ^Lazy) #expand {
	lz = __lazy_begin_impl(all)
	defer lazy_end(lz)
	return
}

@(private = "file")
__lazy_begin_impl :: proc(all: bool = false) -> (lz: ^Lazy) {`), "lazy_begin mismatch:\n%s", out)

	// 7. deferred_in_out
	testing.expectf(t, strings.contains(out,
`dock_panel :: proc(d: ^Dock, panel: u32) -> bool #expand {
	__deferred_r0 := __dock_panel_impl(d, panel)
	defer dock_panel_end(d, panel, __deferred_r0)
	return __deferred_r0
}

@(private = "file")
__dock_panel_impl :: proc(d: ^Dock, panel: u32) -> bool {`), "dock_panel mismatch:\n%s", out)

	// 8. deferred_in_by_ptr with @(private = "file") + multi unnamed returns
	testing.expectf(t, strings.contains(out,
`@(private = "file")
begin_ptr :: proc(a: int, b: string) -> (int, bool) #expand {
	__deferred_r0, __deferred_r1 := __begin_ptr_impl(a, b)
	defer finish_ptr(&a, &b)
	return __deferred_r0, __deferred_r1
}

@(private = "file")
__begin_ptr_impl :: proc(a: int, b: string) -> (int, bool) {`), "begin_ptr mismatch:\n%s", out)

	// 9. variadic parameter forwarding
	testing.expectf(t, strings.contains(out,
`tags :: proc(names: ..string) -> bool #expand {
	__deferred_r0 := __tags_impl(..names)
	defer pop_tags()
	return __deferred_r0
}

@(private = "file")
__tags_impl :: proc(names: ..string) -> bool {`), "tags mismatch:\n%s", out)

	testing.expectf(t, strings.contains(out,
`tags_in :: proc(names: ..string) #expand {
	__tags_in_impl(..names)
	defer tags_end(..names)
}

@(private = "file")
__tags_in_impl :: proc(names: ..string) {`), "tags_in mismatch:\n%s", out)

	// 10. separate attribute lines + comment between + blank params + mixed/blank returns
	testing.expectf(t, strings.contains(out,
`@(private = "file")
mixed_ret :: proc(__deferred_p0: int, __deferred_p1: ^Pass) -> (first: int, _: bool) #expand {
	__deferred_r0, __deferred_r1 := __mixed_ret_impl(__deferred_p0, __deferred_p1)
	defer mixed_end(__deferred_r0, __deferred_r1)
	return __deferred_r0, __deferred_r1
}

@(private = "file")
// comment between attribute and proc
__mixed_ret_impl :: proc(__deferred_p0: int, __deferred_p1: ^Pass) -> (first: int, _: bool) {`), "mixed_ret mismatch:\n%s", out)

	// 11. completely unnamed parameters
	testing.expectf(t, strings.contains(out,
`anon_params :: proc(__deferred_p0: int, __deferred_p1: ^Pass) -> bool #expand {
	__deferred_r0 := __anon_params_impl(__deferred_p0, __deferred_p1)
	defer anon_end(__deferred_p0, __deferred_p1)
	return __deferred_r0
}

@(private = "file")
__anon_params_impl :: proc(__deferred_p0: int, __deferred_p1: ^Pass) -> bool {`), "anon_params mismatch:\n%s", out)
}

@(test)
test_wave25_fmt_printf_brace_unescape :: proc(t: ^testing.T) {
	src := `package fmt_brace

import "core:fmt"
import "core:strings"

f :: proc(b: ^strings.Builder, buf: []u8, id: int) {
	fmt.sbprintf(b, ` + "`" + `{{"id":%d,"ok":true}}` + "`" + `, id)
	_ = fmt.bprintf(buf, "[{{\"x\":%d}}]", id)
	_ = fmt.tprintf("{{%s}}", "hi")
	fmt.printf("plain %d", id)
	_ = fmt.tprintf("%d %v", Kind.Beta, Kind.Alpha)
}
`
	src = strings.concatenate({"package fmt_brace\nKind :: enum { Alpha, Beta }\n", src[len("package fmt_brace\n"):]}, context.temp_allocator)
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, "`{\"id\":%d,\"ok\":true}`"), "sbprintf raw string mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `"[{\"x\":%d}]"`), "bprintf quoted string mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `"{%s}"`), "tprintf brace mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `"plain %d"`), "plain printf mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(int(Kind.Beta))`), "int verb on enum mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `case .Alpha: return "Alpha"; case .Beta: return "Beta";`), "v verb on enum mismatch:\n%s", out)
}

@(test)
test_wave26_runtime_lowering_fixes :: proc(t: ^testing.T) {
	src := `package wave26_rt

import "core:encoding/base64"
import "core:fmt"

f :: proc(n: int, c: int, text: string) {
	a := make([dynamic]int, n)
	b := make([dynamic]int, n, c, context.temp_allocator)
	z := make([dynamic]int, 0, c)
	_, _ = base64.decode(text, base64.DEC_URL_TABLE, allocator = context.temp_allocator, options = {.Strict, .No_Padding})
	_ = fmt.aprintf(` + "`" + `{{"schema":%d}}` + "`" + ` + "\n", n)
	_ = a; _ = b; _ = z
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, "array_alloc_resize(&_arr, _n)"), "make non-zero len should resize:\n%s", out)
	testing.expectf(t, strings.contains(out, "proc(_a: Allocator, _n: int, _c: int)"), "3-arg make non-zero len should pass cap:\n%s", out)
	testing.expectf(t, strings.contains(out, "z := collections.array_alloc_make(context.allocator, int, c)"), "0-len make should stay array_alloc_make:\n%s", out)
	testing.expectf(t, strings.contains(out, "strings.index_byte(text, '=') >= 0 do return nil, .Invalid_Padding"), "base64 No_Padding should reject '=':\n%s", out)
	testing.expectf(t, strings.contains(out, "`{\"schema\":%d}` + \"\\n\""), "printf string concat brace unescape mismatch:\n%s", out)
}

@(test)
test_wave26_src_test_packages_lowering :: proc(t: ^testing.T) {
	src := `package wave26_tests

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:net"
import "core:os"
import "core:sync"
import "core:sys/linux"
import "core:sys/posix"
import "core:testing"
import "core:time"

SAMPLE :: "a" + "b"

f :: proc(t: ^testing.T, s: net.TCP_Socket, sema: ^sync.Sema, pid: posix.pid_t) {
	T :: struct { x: string }
	item := T{"hi"}
	testing.expect_value(t, item.x, "hi")
	testing.expect_value(t, os.symlink("a", "b"), nil)
	_ = fmt.tprintf("%s", os.temp_dir(context.temp_allocator))
	tmp, _ := os.temp_dir(context.temp_allocator)
	_ = tmp
	_ = os.get_uid()
	_ = os.change_times("a", time.now(), time.now()) == nil
	old, _ := os.lookup_env("PATH", context.allocator)
	delete(old)
	_ = sync.sema_wait_with_timeout(sema, time.Second)
	err: net.Network_Error
	if err == nil { net.send_tcp(s, transmute([]u8)string("ok")) }
	start := time.tick_now()
	testing.expectf(t, true, "%v", time.tick_since(start))
	_ = math.DEG_PER_RAD
	q: [4][2]f32
	testing.expectf(t, true, "%v", q)
	state, _ := os.process_wait(os.Process{})
	testing.expectf(t, true, "%v", state)
	r := rand.create(7)
	gen := rand.default_random_generator(&r)
	_ = rand.int_max(10, gen)
	halves := [2][2]f16{{0.25, 0.5}, {1, -2}}
	_ = halves
	_, jerr := json.parse_string("{}", allocator = context.temp_allocator)
	testing.expect_value(t, jerr, json.Error.None)
	_ = os.write_entire_file("out", SAMPLE)
	if posix.kill(pid, .NONE) != .OK {}
	mem.free_all(context.temp_allocator)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	_ = mem.tracking_allocator(&track)
	_ = len(track.allocation_map)
	_ = len(track.bad_free_array)
	pair: [2]linux.Fd
	_ = linux.socketpair(.UNIX, .STREAM, .HOPOPT, &pair)
	linux.unlink(SAMPLE)
	linux.rmdir("d")
	linux.chmod("d", {.IRUSR})
	linux.symlink("a", "b")
	msg: posix.msghdr
	_ = posix.recvmsg(0, &msg, {})
	_ = posix.accept(0, nil, nil)
	_ = posix.bind(0, nil, 0)
	_ = posix.listen(0, 1)
	posix.setenv("K", "V", true)
	posix.unsetenv("K")
	_ = posix.symlink("a", "b")
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `_odin2fm_expect_value(t, item.x, "hi")`), "shadowed T expect_value mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `os.symlink("a", "b"), .None`), "expect_value nil->.None mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `tmp, _ := os.temp_directory(context.temp_allocator)`), "2-val temp_dir mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_d, _ := os.temp_directory(_a); return _d`), "1-val temp_dir mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.getuid()`), "os.get_uid mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `uintptr(280)`), "os.change_times mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `allocator_free_string(context.allocator, old)`), "lookup_env delete string mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.FUTEX_WAIT`), "sema_wait_with_timeout mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `err: socket.Socket_Error`), "Network_Error mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_, _ = socket.tcp_write`), "bare send_tcp mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(i64(os.tick_since(start)))`), "tick_since fmt.value mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `57.2957795130823208767981548141051703`), "DEG_PER_RAD mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.value(q[0][0])`), "nested fixed array fmt.value mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `{pid=%d, exit_code=%d, exited=%v}`), "Process_State fmt.value mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `rand.random_from_seed(7)`), "rand.create mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `math.f32_to_f16(f32(0.25))`), "f16 comp lit elem mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `json.Parse_Error{}`), "json.Error.None mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `os.write_entire_file("out", transmute([]u8)(SAMPLE))`), "string concat const write_entire_file mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `posix.kill(pid, .NONE) != 0`), "posix.kill != .OK mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.allocator_free_all(context.temp_allocator)`), "mem.free_all mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_Odin2fm_Tracking_Allocator`), "Tracking_Allocator mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `track.allocation_map.count`), "tracking allocation_map.count mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `track.bad_free_array.count`), "tracking bad_free_array.count mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.file_mode_set`), "linux.chmod mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.SYS_RECVMSG`), "posix.recvmsg mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `linux.socket_accept`), "posix.accept mismatch:\n%s", out)
}

@(test)
test_wave27_runtime_lowering_fixes :: proc(t: ^testing.T) {
	src := `package p
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/posix"

f_isolated :: proc(f: f64, p: os.Process) {
	buf: [64]byte
	_ = strconv.write_float(buf[:], f, 'g', -1, 64)
	_ = strconv.write_float(buf[:], f, 'f', 3, 64)
	_ = fmt.tprintf("v=%v", f)
	_ = context.temp_allocator
	free_all(context.temp_allocator)
	_, _ = os.process_wait(p)
	_ = posix.dlopen("libx.so", posix.RTLD_LOCAL + {.NOW})
	_ = posix.dlopen("liby.so", {.NOW})
	_ = runtime.default_context()
}

f_reassigned :: proc() {
	context.temp_allocator = context.allocator
	_ = fmt.tprintf("x")
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `strconv.format_float(buf[:], f, -1)`), "write_float -1 mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `strconv.format_float(buf[:], f, 3)`), "write_float 3 mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.temp_allocator, "v=%v"`), "isolated tprintf mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `memory.allocator_free_all(context.temp_allocator)`), "free_all temp mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_st.exit_code > 128 && _st.exit_code < 192`), "process_wait signal norm mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `posix.RTLD_LOCAL | posix.RTLD_NOW`), "dlopen RTLD_LOCAL+{.NOW} mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `posix.dlopen("liby.so", posix.RTLD_NOW)`), "dlopen {.NOW} mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `Context{allocator = os.heap_allocator(), temp_allocator = os.heap_allocator()}`), "default_context mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fmt.printf_alloc(context.temp_allocator, "x")`), "reassigned temp_allocator mismatch:\n%s", out)
}

@(test)
test_wave29_tests_parity :: proc(t: ^testing.T) {
	src := `package p
import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:mem"
import "core:sync"
import "core:time"

Color :: distinct [4]u8
Style :: struct { link: string, bold: bool }
Run :: struct { text: string, using style: Style }
Mode :: enum { A, B }

take_runs :: proc(runs: []Run, alloc: mem.Allocator, bound: time.Duration) {}
fail_now :: proc(msg: string) -> ! { panic(msg) }

diverging_caller :: proc() -> [2]f32 {
	fail_now("boom")
}

shadow_param :: proc(read := true) -> int {
	if read {
		read :: proc(x: int) -> int { return x + 1 }
		return read(5)
	}
	return 0
}

f :: proc(p: rawptr, alloc_proc: mem.Allocator_Proc, found: bit_set[Mode]) {
	c: Color
	_ = c.r
	runtime.memset(p, 0xAB, 16)
	take_runs({{text = "hi", link = "u"}, {text = "b", bold = true}}, {alloc_proc, p}, 20e9)
	b: sync.Barrier
	sync.barrier_init(&b, 2)
	sync.barrier_wait(&b)
	_ = libc.system("true")
	_ = Maybe(int)(42)
	for m in found {
		_ = fmt.tprintf("%v", m)
	}
	LINES :: [?]string{"a", "b"}
	helper :: proc() -> int {
		x := LINES
		return len(x)
	}
	_ = helper()
}
`
	out, stats, ok := run_translate(src)
	defer delete(out)
	defer stats_destroy(&stats)
	testing.expect(t, ok)
	testing.expect_value(t, stats.parse_errors, 0)
	testing.expectf(t, strings.contains(out, `c[0]`), "distinct swizzle mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `mem.set(p, 0xAB, 16)`), "runtime.memset mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `{text = "hi", style = {link = "u"}}`), "using comp lit group mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `{transmute(rawptr)(proc(_d: rawptr, _m: mem.Allocator_Mode, _sz, _al: int, _old: rawptr, _osz: int) -> ([]u8, bool) { _b, _e := alloc_proc(_d, _m, _sz, _al, _old, _osz); return _b, _e == .None }), p}`), "positional Allocator arg mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `20000000000`), "sci float Duration mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `fail_now("boom"); return {}`), "diverging trailing return mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_fn_read :: proc`), "shadow param proc rename mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `return _fn_read(5)`), "shadow param call rename mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_Odin2fm_Barrier`), "sync.Barrier mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_odin2fm_c_system`), "libc.system mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `proc(_v: int) -> Maybe(int)`), "Maybe cast mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_odin2fm_lc_0_LINES`), "hoisted local const comp lit mismatch:\n%s", out)
}

@(test)
test_linux_integration_lowerings :: proc(t: ^testing.T) {
	src := `package sample

import "core:mem"
import vmem "core:mem/virtual"
import "core:strings"
import "core:testing"
import core_image "core:image"
import "core:image/bmp"

READ_BYTES :: 64 * mem.Kilobyte
MAX_BYTES :: 16 * mem.Megabyte

block_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	if mode == .Free || mode == .Free_All { return nil, nil }
	return vmem.arena_allocator_proc(data, mode, size, alignment, old_memory, old_size, loc)
}

check_arena :: proc() -> (int, bool) {
	block: vmem.Arena
	_ = vmem.arena_init_static(&block, 4096)
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, mem.Allocator{block_proc, &block})
	tracker.clear_on_free_all = false
	ok := context.allocator.procedure == mem.tracking_allocator_proc
	used := block.total_used
	return used, ok
}

make_writer :: proc() {
	b := strings.builder_make(context.temp_allocator)
	w := strings.to_writer(&b)
	_ = w
}

make_bmp :: proc(w, h: int, pixels: []u8) {
	rgb := core_image.Image{width = w, height = h, channels = 3, depth = 8}
	rgb.pixels = make([dynamic]u8, w * h * 3, context.temp_allocator)
	file := make([dynamic]u8, context.temp_allocator)
	if err := bmp.save_to_buffer(&file, &rgb, {}, context.temp_allocator); err != nil {
		return
	}
}

@(test)
needs_assert :: proc(t: ^testing.T) {
	testing.expect_assert_message(t, "must fail")
	assert(false, "must fail")
}
`
	imap, ok := import_map_build("")
	testing.expect(t, ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)
	out, translated := translate_source(src, "sample.odin", &opts, &stats)
	defer delete(out)
	testing.expect(t, translated)
	testing.expectf(t, strings.contains(out, `READ_BYTES :: 64 * 1024`), "mem.Kilobyte mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `MAX_BYTES :: 16 * (1024 * 1024)`), "mem.Megabyte mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `vmem.growing_arena_allocator((^vmem.Growing_Arena)(_d))`), "arena_allocator_proc mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `vmem.growing_arena_init(&block, 4096)`), "arena_init_static mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `clear_on_free_all:      bool`), "Tracking_Allocator clear_on_free_all mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `transmute(rawptr)_odin2fm_tracking_allocator_proc`), "tracking_allocator_proc mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `rawptr((block).current)`), "arena.total_used mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `io.Writer{procedure = proc`), "strings.to_writer mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `core_image.Image{width = w, height = h}`), "core_image.Image strip mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `rgb.pixels = mem.allocator_make_slice(context.temp_allocator, u8, w * h * 3)`), "image pixels make_slice mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `bmp.bmp_encode(&_arena, _src, _bpp)`), "bmp.save_to_buffer mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `err != .None`), "bmp.save_to_buffer err nil mismatch:\n%s", out)
	testing.expectf(t, strings.contains(out, `_odin2fm_pid := i64(intrinsics.syscall(uintptr(57)))`), "expect_assert_message mismatch:\n%s", out)
}

@(test)
test_len_arg_uint_cast :: proc(t: ^testing.T) {
	src := `package sample

Compile_Fn :: #type proc "c" (src: [^]u8, src_len: uint, err: [^]u8, err_cap: uint) -> i32
qjsc_compile: Compile_Fn

call_it :: proc(source: string) -> i32 {
	err: [512]u8
	return qjsc_compile(raw_data(source), len(source), raw_data(err[:]), len(err))
}
`
	imap, ok := import_map_build("")
	testing.expect(t, ok)
	defer delete(imap)
	opts := Translate_Options{import_map = imap}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)
	out, translated := translate_source(src, "sample.odin", &opts, &stats)
	defer delete(out)
	testing.expect(t, translated)
	testing.expect_value(t, stats.rule_counts["len_arg_uint_cast"], 2)
	testing.expectf(t, strings.contains(out, `qjsc_compile(raw_data(source), uint(len(source)), raw_data(err[:]), uint(len(err)))`), "len_arg_uint_cast mismatch:\n%s", out)
}
