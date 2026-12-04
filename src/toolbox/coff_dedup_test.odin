package tk_toolbox

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import testkit "../testkit"

@(private = "file")
Test_Member :: struct {
	name: string,
	syms: []string,
	body: string,   // ("": its name)
}

// A COFF-style archive: "!<arch>\n", the first linker member "/", the second (Microsoft's) when asked, the long names
// "//", then members whose bodies are their names, odd and even lengths both (the 2-byte alignment).
@(private = "file")
test_archive :: proc(members: []Test_Member, gnu_longnames := false, second := false) -> []byte {
	longnames := make([dynamic]byte, context.temp_allocator)
	fields := make([]string, len(members), context.temp_allocator)
	for m, i in members {
		if len(m.name) <= 15 { fields[i] = fmt.tprintf("%s/", m.name); continue }
		fields[i] = fmt.tprintf("/%d", len(longnames))
		append(&longnames, m.name)
		if gnu_longnames { append(&longnames, '/', '\n') } else { append(&longnames, 0) }
	}
	count, strings_size := 0, 0
	for m in members { count += len(m.syms); for s in m.syms { strings_size += len(s) + 1 } }
	first_size := 4 + count * 4 + strings_size
	second_size := 4 + 4 * len(members) + 4 + 2 * count + strings_size
	even :: proc(n: int) -> int { return n + (n & 1) }
	pos := 8 + even(60 + first_size)
	if second { pos += even(60 + second_size) }
	if len(longnames) > 0 { pos += even(60 + len(longnames)) }
	offsets := make([]u32, len(members), context.temp_allocator)
	for m, i in members {
		offsets[i] = u32(pos)
		pos += even(60 + len(test_body(m)))
	}
	out := make([dynamic]byte, 0, pos, context.temp_allocator)
	header :: proc(out: ^[dynamic]byte, name: string, size: int) {
		h: [60]byte
		for &c in h { c = ' ' }
		copy(h[0:16], name)
		copy(h[48:58], fmt.tprintf("%d", size))
		h[58], h[59] = '`', '\n'
		append(out, ..h[:])
	}
	u32_of :: proc(out: ^[dynamic]byte, v: u32, order: endian.Byte_Order) {
		b: [4]byte
		endian.put_u32(b[:], order, v)
		append(out, ..b[:])
	}
	pad :: proc(out: ^[dynamic]byte) { if len(out) & 1 != 0 { append(out, '\n') } }
	append(&out, "!<arch>\n")
	header(&out, "/", first_size)
	u32_of(&out, u32(count), .Big)
	for m, i in members { for _ in m.syms { u32_of(&out, offsets[i], .Big) } }
	for m in members { for s in m.syms { append(&out, s); append(&out, 0) } }
	pad(&out)
	if second {
		Entry :: struct { name: string, index: int }
		entries := make([dynamic]Entry, context.temp_allocator)
		for m, i in members { for s in m.syms { append(&entries, Entry{s, i + 1}) } }
		slice.stable_sort_by(entries[:], proc(a, b: Entry) -> bool { return a.name < b.name })
		header(&out, "/", second_size)
		u32_of(&out, u32(len(members)), .Little)
		for o in offsets { u32_of(&out, o, .Little) }
		u32_of(&out, u32(count), .Little)
		for e in entries { b: [2]byte; endian.put_u16(b[:], .Little, u16(e.index)); append(&out, ..b[:]) }
		for e in entries { append(&out, e.name); append(&out, 0) }
		pad(&out)
	}
	if len(longnames) > 0 {
		header(&out, "//", len(longnames))
		append(&out, ..longnames[:])
		pad(&out)
	}
	for m, i in members {
		header(&out, fields[i], len(test_body(m)))
		append(&out, test_body(m))
		pad(&out)
	}
	return out[:]
}

@(private = "file")
test_body :: proc(m: Test_Member) -> string { return m.body != "" ? m.body : m.name }

// A member and its symbols, copied: a literal's slices live in the frame that made them.
@(private = "file")
member :: proc(name: string, syms: ..string) -> Test_Member {
	return {name = name, syms = slice.clone(syms, context.temp_allocator)}
}

@(private = "file")
vt_sample :: proc() -> []Test_Member {
	out := make([]Test_Member, 2, context.temp_allocator)
	out[0] = member("C:\\zig\\cache\\ghostty-vt-static_zcu.obj", "ghostty_terminal_new")
	out[1] = member("C:\\zig\\cache\\compiler_rt.obj", "__floatuntidf", "__udivti3", "__xmm@80000000000000000000000000000000", ".weak.__floatuntidf.default")
	return out
}

@(private = "file")
rust_sample :: proc() -> []Test_Member {
	out := make([]Test_Member, 4, context.temp_allocator)
	// (a crate's member: never taken out, even with a constant pool libghostty-vt has too)
	out[0] = member("tower_native-abc.cgu.0.rcgu.o", "tower_mermaid_render", "__xmm@80000000000000000000000000000000")
	// (builtins libghostty-vt defines: taken out)
	out[1] = member("compiler_builtins-aaa.cgu.165.rcgu.o", "__floatuntidf", ".weak.__floatuntidf.default")
	out[2] = member("compiler_builtins-aaa.cgu.007.rcgu.o", "__udivti3")
	// (a builtin it does not define, beside a shared constant pool: kept)
	out[3] = member("compiler_builtins-aaa.cgu.042.rcgu.o", "__rust_i128_addo", "__xmm@80000000000000000000000000000000")
	return out
}

// The members of rust_sample a dedup keeps.
@(private = "file")
rust_kept :: proc() -> []Test_Member {
	all := rust_sample()
	out := make([]Test_Member, 2, context.temp_allocator)
	out[0], out[1] = all[0], all[3]
	return out
}

// Tower's rule (its commit 6fea2a4): a compiler_builtins member goes when one of its symbols is libghostty-vt's;
// constant pools, weak records and import thunks do not count; a crate's member never goes.
@(test)
coff_dedup_finds_only_overlapping_compiler_builtins_members :: proc(t: ^testing.T) {
	members, ok := coff_overlapping_builtins(test_archive(rust_sample()), test_archive(vt_sample()), context.temp_allocator)
	testing.expect(t, ok, "both archives read")
	testing.expect(t, slice.equal(members, []string{"compiler_builtins-aaa.cgu.007.rcgu.o", "compiler_builtins-aaa.cgu.165.rcgu.o"}), fmt.tprint(members))
}

@(test)
coff_dedup_handles_gnu_longnames_and_empty_overlap :: proc(t: ^testing.T) {
	vt := test_archive({{name = "compiler_rt.obj", syms = {"__floatuntidf"}}}, gnu_longnames = true)
	rust := test_archive({{name = "compiler_builtins-long-name-gnu-style.rcgu.o", syms = {"__rust_probestack"}}}, gnu_longnames = true)
	members, ok := coff_overlapping_builtins(rust, vt, context.temp_allocator)
	testing.expect(t, ok, "GNU long names read")
	testing.expect_value(t, len(members), 0)
}

// What a linker reads of an archive, as it reads it: the bodies of the objects in order, the first linker member's
// symbols with the body at their offset, and the second's (Microsoft's) with the body its index names, its names sorted.
@(private = "file")
Test_Read :: struct {
	bodies: [dynamic]string,
	first:  [dynamic]string,   // "symbol=body"
	second: [dynamic]string,   // "symbol=body", in the member's order
}

@(private = "file")
test_read :: proc(data: []byte) -> (r: Test_Read, ok: bool) {
	r.bodies = make([dynamic]string, context.temp_allocator)
	r.first = make([dynamic]string, context.temp_allocator)
	r.second = make([dynamic]string, context.temp_allocator)
	body_at := make(map[u32]string, 16, context.temp_allocator)
	linkers := make([dynamic][]byte, context.temp_allocator)
	pos := 8
	for pos + 60 <= len(data) {
		h := data[pos:pos + 60]
		size := 0
		for c in h[48:58] { if c >= '0' && c <= '9' { size = size * 10 + int(c - '0') } }
		body := data[pos + 60:pos + 60 + size]
		name := strings.trim_right(string(h[0:16]), " ")
		switch name {
		case "/":  append(&linkers, body)
		case "//":
		case:
			body_at[u32(pos)] = string(body)
			append(&r.bodies, string(body))
		}
		pos += 60 + size
		pos += pos & 1
	}
	if len(linkers) == 0 { return }
	strings_of :: proc(b: []byte, n: int) -> []string {
		out := make([]string, n, context.temp_allocator)
		at := 0
		for i in 0 ..< n {
			end := at
			for b[end] != 0 { end += 1 }
			out[i] = string(b[at:end])
			at = end + 1
		}
		return out
	}
	f := linkers[0]
	n, _ := endian.get_u32(f[0:4], .Big)
	names := strings_of(f[4 + 4 * int(n):], int(n))
	for i in 0 ..< int(n) {
		o, _ := endian.get_u32(f[4 + 4 * i:], .Big)
		append(&r.first, fmt.tprintf("%s=%s", names[i], body_at[o]))
	}
	if len(linkers) > 1 {
		s := linkers[1]
		m, _ := endian.get_u32(s[0:4], .Little)
		k, _ := endian.get_u32(s[4 + 4 * int(m):], .Little)
		at := 8 + 4 * int(m)
		names2 := strings_of(s[at + 2 * int(k):], int(k))
		for i in 0 ..< int(k) {
			index, _ := endian.get_u16(s[at + 2 * i:], .Little)
			o, _ := endian.get_u32(s[4 + 4 * (int(index) - 1):], .Little)
			append(&r.second, fmt.tprintf("%s=%s", names2[i], body_at[o]))
		}
	}
	return r, true
}

// The archive written reads as one an archiver would write from the members kept: the same objects, the same symbols
// at them in both linker members, the second sorted; nothing left to take out.
@(test)
coff_dedup_writes_the_archive_without_them :: proc(t: ^testing.T) {
	for second in ([]bool{false, true}) {
		rust := test_archive(rust_sample(), second = second)
		vt := test_archive(vt_sample())
		remove, _ := coff_overlapping_builtins(rust, vt, context.temp_allocator)
		out, why := coff_archive_without(rust, remove, context.temp_allocator)
		if !testing.expect_value(t, why, "") { continue }
		got, gok := test_read(out)
		want, _ := test_read(test_archive(rust_kept(), second = second))
		if !testing.expect(t, gok, "the archive written reads") { continue }
		testing.expectf(t, slice.equal(got.bodies[:], want.bodies[:]), "%v: the objects kept, in order: %v", second, got.bodies)
		testing.expectf(t, slice.equal(got.first[:], want.first[:]), "%v: the first linker member: %v", second, got.first)
		testing.expectf(t, slice.equal(got.second[:], want.second[:]), "%v: the second linker member: %v", second, got.second)
		testing.expect_value(t, len(got.second), second ? 4 : 0)
		names, ok := coff_archive_symbols(out, context.temp_allocator)
		testing.expect(t, ok && len(names) == 4, "their symbols, at their members")
		left, _ := coff_overlapping_builtins(out, vt, context.temp_allocator)
		testing.expect_value(t, len(left), 0)
		// (the long names stay as they were: a member kept still finds its own)
		testing.expect_value(t, names[0].member, "tower_native-abc.cgu.0.rcgu.o")
	}
}

// An import library's members all bear the DLL's name: the short import objects (windows-sys's raw-dylib, std's) and
// the NULL_IMPORT_DESCRIPTOR and NULL_THUNK_DATA objects. A symbol is its member's by its offset, never by its name:
// by the name, every symbol of kernel32.dll pointed at its first member, and radlink found no __imp_ProcessPrng
// (plume's Windows build, gui_toolkit 0.380.1).
@(test)
coff_dedup_keeps_import_members_of_one_name :: proc(t: ^testing.T) {
	for second in ([]bool{false, true}) {
		all := make([]Test_Member, 6, context.temp_allocator)
		all[0] = member("my_crate-abc.cgu.0.rcgu.o", "crate_fn")
		all[1] = member("compiler_builtins-aaa.cgu.007.rcgu.o", "__udivti3")
		all[2] = member("kernel32.dll", "__imp_ProcessPrng", "ProcessPrng"); all[2].body = "import ProcessPrng"
		all[3] = member("kernel32.dll", "__imp_GetLastError", "GetLastError"); all[3].body = "import GetLastError"
		all[4] = member("kernel32.dll", "__NULL_IMPORT_DESCRIPTOR"); all[4].body = "null import descriptor"
		all[5] = member("kernel32.dll", "\x7fkernel32_NULL_THUNK_DATA"); all[5].body = "null thunk data!"
		kept := make([]Test_Member, 5, context.temp_allocator)
		kept[0] = all[0]
		copy(kept[1:], all[2:])
		rust := test_archive(all, second = second)
		vt := test_archive(vt_sample())
		remove, _ := coff_overlapping_builtins(rust, vt, context.temp_allocator)
		testing.expect(t, slice.equal(remove, []string{"compiler_builtins-aaa.cgu.007.rcgu.o"}), fmt.tprint(remove))
		out, why := coff_archive_without(rust, remove, context.temp_allocator)
		if !testing.expect_value(t, why, "") { continue }
		got, _ := test_read(out)
		want, _ := test_read(test_archive(kept, second = second))
		testing.expectf(t, slice.equal(got.bodies[:], want.bodies[:]), "%v: the members kept: %v", second, got.bodies)
		testing.expectf(t, slice.equal(got.first[:], want.first[:]), "%v: each symbol at its own member: %v", second, got.first)
		testing.expectf(t, slice.equal(got.second[:], want.second[:]), "%v: the second linker member: %v", second, got.second)
	}
}

// What an archiver of today writes and this one does not know is refused, not guessed.
@(test)
coff_dedup_refuses_a_member_it_does_not_know :: proc(t: ^testing.T) {
	data := test_archive({{name = "/<ECSYMBOLS>", syms = {"x"}}})
	_, why := coff_archive_without(data, {"a"}, context.temp_allocator)
	testing.expect(t, strings.contains(why, "<ECSYMBOLS>"), why)
	_, why = coff_archive_without(transmute([]byte)string("not an archive"), {"a"}, context.temp_allocator)
	testing.expect(t, why != "", "not an archive")
}

// On disk: the copy without the builtins, the original byte for byte as it was; a second run with the same libraries
// writes nothing; a changed original makes a new copy.
@(test)
coff_dedup_file_writes_a_copy :: proc(t: ^testing.T) {
	dir := testkit.temp_folder(t, "coff_dedup")
	rust_lib, _ := filepath.join({dir, "rust.lib"}, context.temp_allocator)
	vt_lib, _ := filepath.join({dir, "vt.lib"}, context.temp_allocator)
	copy := vt_dedup_copy(rust_lib, fmt.tprintf("%s/vt_dedup", dir))
	original := test_archive(rust_sample(), second = true)
	vt := test_archive(vt_sample(), second = true)
	_ = os.write_entire_file(rust_lib, original)
	_ = os.write_entire_file(vt_lib, vt)

	removed, written, why := coff_dedup_file(rust_lib, vt_lib, copy)
	testing.expect_value(t, why, "")
	testing.expect_value(t, removed, 2)
	testing.expect(t, written, "the copy written")
	after, _ := os.read_entire_file(rust_lib, context.temp_allocator)
	testing.expect(t, slice.equal(after, original), "the original unchanged, byte for byte")
	data, _ := os.read_entire_file(copy, context.temp_allocator)
	got, _ := test_read(data)
	want, _ := test_read(test_archive(rust_kept(), second = true))
	testing.expect(t, slice.equal(got.bodies[:], want.bodies[:]) && slice.equal(got.second[:], want.second[:]), "the copy written")
	left, lok := coff_overlapping_builtins(data, vt, context.temp_allocator)
	testing.expect(t, lok && len(left) == 0, "no builtin of libghostty-vt left in the copy")
	testing.expect(t, os.exists(vt_dedup_stamp_path(copy)), "its stamp beside it")
	testing.expect(t, !os.exists(fmt.tprintf("%s.next", copy)), "no file left beside it")

	// (a mark in the copy that a rewrite would lose: the second run must not touch it)
	marked := slice.concatenate([][]byte{data, transmute([]byte)string("mark")}, context.temp_allocator)
	_ = os.write_entire_file(copy, marked)
	removed, written, why = coff_dedup_file(rust_lib, vt_lib, copy)
	testing.expect_value(t, why, "")
	testing.expect(t, !written && removed == 0, "the same libraries: nothing written")
	again, _ := os.read_entire_file(copy, context.temp_allocator)
	testing.expect(t, slice.equal(again, marked), "the copy not rewritten")

	changed := make([]Test_Member, 5, context.temp_allocator)
	copy_slice(changed, rust_sample())
	changed[4] = member("other_crate-def.cgu.0.rcgu.o", "other_fn")
	_ = os.write_entire_file(rust_lib, test_archive(changed, second = true))
	removed, written, why = coff_dedup_file(rust_lib, vt_lib, copy)
	testing.expect_value(t, why, "")
	testing.expect(t, written && removed == 2, "a changed original: a new copy")
	data, _ = os.read_entire_file(copy, context.temp_allocator)
	names, _ := coff_archive_symbols(data, context.temp_allocator)
	found := false
	for s in names { if s.name == "other_fn" { found = true } }
	testing.expect(t, found, "the new copy is made of the new original")

	_, _, why = coff_dedup_file(rust_lib, "no/such/vt.lib", copy)
	testing.expect(t, why != "", "a library missing says so")
}

// Which libraries: only on Windows with Feature.Vt; the program's own when it carries the crates, else the toolkit's
// gt_native.lib when it links a Rust part (libghostty-vt alone has nothing to strip).
@(test)
vt_dedup_names_the_rust_libraries :: proc(t: ^testing.T) {
	p := Project{toolkit = "ext/gui_toolkit", features = {.Mermaid}}
	testing.expect_value(t, len(vt_dedup_libs(p, .Windows)), 0)
	p.features += {.Vt}
	testing.expect_value(t, len(vt_dedup_libs(p, .Linux)), 0)
	testing.expect(t, slice.equal(vt_dedup_libs(p, .Windows), []string{"ext/gui_toolkit/" + GT_NATIVE_WINDOWS_LIB}))
	p.native_carried = true
	testing.expect_value(t, len(vt_dedup_libs(p, .Windows)), 0)
	p.link.rust_libs = {"build/native/tower_native.lib"}
	testing.expect(t, slice.equal(vt_dedup_libs(p, .Windows), []string{"build/native/tower_native.lib"}))
	testing.expect_value(t, len(vt_dedup_libs(p, .Linux)), 0)
}

// The link names each copy made through the collection gt_vt_dedup and the define <STEM>_LIB its foreign import reads;
// a copy not made yet is not named (the original links), and nothing off Windows.
@(test)
vt_dedup_flags_name_the_copies :: proc(t: ^testing.T) {
	testing.expect_value(t, vt_dedup_copy("ext/gui_toolkit/" + GT_NATIVE_WINDOWS_LIB), "build/vt_dedup/gt_native.lib")
	testing.expect_value(t, vt_dedup_stamp_path("build/vt_dedup/gt_native.lib"), "build/vt_dedup/gt_native.stamp")
	testing.expect_value(t, vt_dedup_define("ext/gui_toolkit/" + GT_NATIVE_WINDOWS_LIB), "GT_NATIVE_LIB")
	testing.expect_value(t, vt_dedup_define("build/native/tower_native.lib"), "TOWER_NATIVE_LIB")

	dir := testkit.temp_folder(t, "vt_dedup_flags")
	p := Project{toolkit = "ext/gui_toolkit", features = {.Mermaid, .Vt}}
	testing.expect_value(t, len(vt_dedup_flags(p, .Windows, dir)), 0)
	_ = os.write_entire_file(vt_dedup_copy(GT_NATIVE_WINDOWS_LIB, dir), transmute([]byte)string("!<arch>\n"))
	flags := vt_dedup_flags(p, .Windows, dir)
	want := []string{
		fmt.tprintf("-collection:%s=%s", VT_DEDUP_COLLECTION, absolute_slashed(dir)),
		fmt.tprintf("-define:GT_NATIVE_LIB=%s:gt_native.lib", VT_DEDUP_COLLECTION),
	}
	testing.expect(t, slice.equal(flags, want), fmt.tprint(flags))
	testing.expect_value(t, len(vt_dedup_flags(p, .Linux, dir)), 0)
	p.features -= {.Vt}
	testing.expect_value(t, len(vt_dedup_flags(p, .Windows, dir)), 0)
}