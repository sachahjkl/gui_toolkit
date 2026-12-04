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
	testing.expect(t, strings.contains(out, `import "formula:strings"`))
	testing.expect(t, strings.contains(out, `import time "formula:temporal"`))
	testing.expect(t, strings.contains(out, `import my_fmt "formula:format"`))
	testing.expect(t, strings.contains(out, `import "formula:slice"`))
	testing.expect(t, strings.contains(out, `import "formula:strconv"`))
	testing.expect(t, strings.contains(out, `import "formula:unicode"`))
	testing.expect(t, strings.contains(out, `import utf16 "formula:unicode"`))
	testing.expect(t, strings.contains(out, `import bits "formula:math"`))
	testing.expect(t, strings.contains(out, `import "base:runtime"`))
	testing.expect(t, strings.contains(out, `import "base:intrinsics"`))
	testing.expect(t, strings.contains(out, `import "../ascii"`))
	testing.expect(t, strings.contains(out, `import "gt:base"`))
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
	testing.expect(t, strings.contains(out, `import "formula:collections"`))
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
	testing.expect(t, strings.contains(types_out, `import "formula:collections"`))
	testing.expect(t, strings.contains(types_out, "tags: collections.Array(string)"))
	testing.expect(t, strings.contains(types_out, "items:     collections.Array(Item)"))
	testing.expect(t, strings.contains(types_out, "by_id:     collections.Map(string, int)"))
	testing.expect(t, strings.contains(types_out, "ptr_items: ^collections.Array(int)"))
	testing.expect(t, strings.contains(types_out, "alloc:     Allocator,"))
	testing.expect(t, strings.contains(types_out, "g_bytes: collections.Array(u8)"))

	// ops.fm assertions
	testing.expect(t, strings.contains(ops_out, `import "formula:collections"`))
	testing.expect(t, strings.contains(ops_out, "allocator: Allocator = context.allocator, loc := #caller_location"))
	testing.expect(t, strings.contains(ops_out, "a := collections.array_alloc_make(context.allocator, int, 0)"))
	testing.expect(t, strings.contains(ops_out, "b := collections.array_alloc_make(allocator, int, 16)"))
	testing.expect(t, strings.contains(ops_out, "c := collections.array_alloc_make(context.allocator, u8, 0)"))
	testing.expect(t, strings.contains(ops_out, "m := collections.map_alloc_make(context.allocator, string, int, 8)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_append(&a, 10)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_append_slice(&a, sl)"))
	testing.expectf(t, strings.contains(ops_out, "collections.array_alloc_append_slice(&g_bytes, []u8{1, 2, 3})"), "got ops_out:\n%s", ops_out)
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_reserve(&s.items, 32)"))
	testing.expect(t, strings.contains(ops_out, "collections.map_alloc_reserve(&m, 64)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_clear(&s.items)"))
	testing.expect(t, strings.contains(ops_out, "collections.map_alloc_clear(&m)"))
	testing.expect(t, strings.contains(ops_out, "_ = collections.array_alloc_pop(&a)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_ordered_remove(&a, 0)"))
	testing.expect(t, strings.contains(ops_out, "collections.array_alloc_unordered_remove(&a, 0)"))
	testing.expect(t, strings.contains(ops_out, `collections.map_alloc_delete_key(&m, "gone")`))
	testing.expect(t, strings.contains(ops_out, `import "formula:memory"`))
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
	testing.expect(t, strings.contains(ops_out, "math.is_nan(w) || math.is_inf(w, 0)"))
	testing.expect_value(t, stats.flagged_counts["temp_allocator"], 2)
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
	testing.expect(t, strings.contains(out1, `import fm_collections "formula:collections"`))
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
	testing.expect(t, strings.contains(out, `import "formula:collections"`))
	testing.expect(t, strings.contains(out, `import "formula:memory"`))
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
	testing.expect(t, strings.contains(out, `import fm_memory "formula:memory"`))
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
	testing.expect(t, strings.contains(out, "strings.allocator_builder_append_rune(&b1, 'x')"))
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
	testing.expect(t, strings.contains(out, `import "formula:c"`))
	testing.expect(t, strings.contains(out, `import "formula:os"`))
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
	testing.expect(t, strings.contains(out2, `import "formula:math"`))
	testing.expect(t, strings.contains(out2, "math.bit_reverse(x)"))
	testing.expect(t, strings.contains(out2, "os.exit_process(1)"))
}
