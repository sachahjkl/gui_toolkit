package tk_toolbox

// Windows, Feature.Vt: the builtins that Rust's compiler_builtins and Zig's compiler_rt (in libghostty-vt) both define
// are weak externals in COFF, which radlink (Error 024) and link.exe (LNK1227) refuse twice, /FORCE:MULTIPLE or not. The
// members of the Rust library that define one of libghostty-vt's are taken out of a copy the program links: libghostty-vt's
// compiler_rt.obj is one object, which it needs whole. The original is never written: a cache of it stays what its
// sources make. The archive is written here, not by lib.exe, so the step and its test run on any system. Intent:
// src/md/infrastructure/native-library.md ("Windows: the program links a copy...").

import "base:runtime"
import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

// libghostty-vt on Windows, in the toolkit's build/native (tk build_native -features:vt).
VT_WINDOWS_LIB :: "build/native/ghostty-vt-static.lib"
// The toolkit's Rust library on Windows, in its build/native.
GT_NATIVE_WINDOWS_LIB :: "build/native/gt_native.lib"
// The folder of the program's copies of its Rust libraries, from its root, and the collection that names it on the odin line.
VT_DEDUP_DIR :: BUILD_DIR + "/vt_dedup"
VT_DEDUP_COLLECTION :: "gt_vt_dedup"
// In every copy's stamp: raise it when the strip rule or the archive written changes, so each copy is written again.
VT_DEDUP_VERSION :: 2

// A symbol of an archive's first linker member and the member that defines it. The strings alias the archive's bytes.
Coff_Symbol :: struct {
	name:   string,
	member: string,
}

@(private = "file")
AR_MAGIC :: "!<arch>\n"
@(private = "file")
AR_HEADER_SIZE :: 60

// One member of an archive: its header, its body, where its header starts, its name (the long name when it has one).
@(private = "file")
Ar_Member :: struct {
	raw_name: string,
	name:     string,
	header:   []byte,
	body:     []byte,
	offset:   int,
}

// The members of an ar archive, in their order. ok = false: not an archive, or a header that does not hold.
@(private = "file")
ar_members :: proc(data: []byte, allocator := context.temp_allocator) -> (members: []Ar_Member, ok: bool) {
	if len(data) < len(AR_MAGIC) || string(data[:len(AR_MAGIC)]) != AR_MAGIC { return }
	out := make([dynamic]Ar_Member, allocator)
	longnames: []byte
	pos := len(AR_MAGIC)
	for {
		if pos & 1 != 0 { pos += 1 }   // (a member starts on an even byte)
		if pos + AR_HEADER_SIZE > len(data) { break }
		header := data[pos:pos + AR_HEADER_SIZE]
		if header[58] != '`' || header[59] != '\n' { return }
		size, size_ok := strconv.parse_int(strings.trim_space(string(header[48:58])))
		if !size_ok || size < 0 || pos + AR_HEADER_SIZE + size > len(data) { return }
		body := data[pos + AR_HEADER_SIZE:pos + AR_HEADER_SIZE + size]
		raw := strings.trim_right(string(header[0:16]), " ")
		if raw == "//" { longnames = body }
		append(&out, Ar_Member{raw_name = raw, name = ar_name(raw, longnames), header = header, body = body, offset = pos})
		pos += AR_HEADER_SIZE + size
	}
	return out[:], true
}

// "/123": the long name at 123 (ended by NUL, Microsoft's, or "/\n", GNU's); "name/": name.
@(private = "file")
ar_name :: proc(raw: string, longnames: []byte) -> string {
	if len(raw) >= 2 && raw[0] == '/' && raw[1] >= '0' && raw[1] <= '9' {
		at, ok := strconv.parse_int(raw[1:])
		if ok && at >= 0 && at < len(longnames) {
			end := at
			for end < len(longnames) && longnames[end] != 0 && longnames[end] != '\n' { end += 1 }
			return strings.trim_right(string(longnames[at:end]), "/")
		}
	}
	if raw == "/" || raw == "//" { return raw }
	return strings.trim_right(raw, "/")
}

// A member the linker reads, not an object: the linker members "/" and the long names "//".
@(private = "file")
ar_special :: proc(m: Ar_Member) -> bool {
	return m.raw_name == "/" || m.raw_name == "//"
}

// An entry of the first linker member: a symbol and the offset of the member that defines it.
@(private = "file")
Ar_Entry :: struct {
	name:   string,
	offset: int,
}

// The entries of the first linker member, in its order (none without one). The member is found by its offset: the
// members of an import library all bear the DLL's name.
@(private = "file")
first_linker_entries :: proc(members: []Ar_Member) -> (entries: []Ar_Entry, ok: bool) {
	first: []byte
	found := false
	for m in members { if m.raw_name == "/" { first, found = m.body, true; break } }
	if !found { return nil, true }
	if len(first) < 4 { return }
	count := int(endian.get_u32(first[0:4], .Big) or_else 0)
	strings_at := 4 + count * 4
	if strings_at > len(first) { return }
	out := make([]Ar_Entry, count, context.temp_allocator)
	at := strings_at
	for i in 0 ..< count {
		if at >= len(first) { return }
		end := at
		for end < len(first) && first[end] != 0 { end += 1 }
		out[i] = {string(first[at:end]), int(endian.get_u32(first[4 + i * 4:8 + i * 4], .Big) or_else 0)}
		at = end + 1
	}
	return out, true
}

// The symbol count of the second linker member (Microsoft's), -1 without one.
@(private = "file")
second_linker_count :: proc(members: []Ar_Member) -> (count: int, ok: bool) {
	seen := 0
	for m in members {
		if m.raw_name != "/" { continue }
		seen += 1
		if seen < 2 { continue }
		if len(m.body) < 4 { return }
		n := int(endian.get_u32(m.body[0:4], .Little) or_else 0)
		at := 4 + 4 * n
		if at + 4 > len(m.body) { return }
		return int(endian.get_u32(m.body[at:at + 4], .Little) or_else 0), true
	}
	return -1, true
}

// The symbols of the first linker member of a COFF (or GNU) archive and the members that define them. An archive
// without a linker member has none (ok).
coff_archive_symbols :: proc(data: []byte, allocator := context.allocator) -> (symbols: []Coff_Symbol, ok: bool) {
	members := ar_members(data) or_return
	entries := first_linker_entries(members) or_return
	by_offset := make(map[int]string, len(members), context.temp_allocator)
	for m in members { if !ar_special(m) { by_offset[m.offset] = m.name } }
	out := make([dynamic]Coff_Symbol, 0, len(entries), allocator)
	for e in entries {
		if member, found := by_offset[e.offset]; found { append(&out, Coff_Symbol{name = e.name, member = member}) }
	}
	return out[:], true
}

@(private = "file")
is_compiler_builtins :: proc(member: string) -> bool {
	base := member
	if i := strings.last_index_any(base, "/\\"); i >= 0 { base = base[i + 1:] }
	return strings.has_prefix(base, "compiler_builtins-")
}

// Constant pools (COMDAT, the same bytes wherever they are), the weak aliases' records and import thunks: not builtins
// that collide.
@(private = "file")
is_ignorable_symbol :: proc(name: string) -> bool {
	for prefix in ([]string{"__xmm@", "__ymm@", "__zmm@", "__real@", ".weak.", "__imp_"}) {
		if strings.has_prefix(name, prefix) { return true }
	}
	return false
}

// The compiler_builtins-* members of `rust` that define a symbol `vt` defines too (constant pools, weak records and
// import thunks aside), sorted.
coff_overlapping_builtins :: proc(rust, vt: []byte, allocator := context.allocator) -> (members: []string, ok: bool) {
	vt_symbols := coff_archive_symbols(vt, context.temp_allocator) or_return
	rust_symbols := coff_archive_symbols(rust, context.temp_allocator) or_return
	in_vt := make(map[string]struct{}, len(vt_symbols), context.temp_allocator)
	for s in vt_symbols { if !is_ignorable_symbol(s.name) { in_vt[s.name] = {} } }
	seen := make(map[string]struct{}, 64, context.temp_allocator)
	out := make([dynamic]string, 0, 64, allocator)
	for s in rust_symbols {
		if !is_compiler_builtins(s.member) || is_ignorable_symbol(s.name) || s.name not_in in_vt || s.member in seen { continue }
		seen[s.member] = {}
		append(&out, s.member)
	}
	slice.sort(out[:])
	return out[:], true
}

@(private = "file")
Ar_Symbol :: struct {
	name:   string,
	member: int,   // the index of its member among those kept
}

// The archive `data` without the members named in `remove`: the members kept as they are, in their order; the first
// linker member (big-endian offsets, in the members' order) and the second (little-endian, its symbols sorted by name)
// written again; the long names as they were. why != "": not done (an archive it cannot read, or with a member it does
// not know, such as "/<ECSYMBOLS>/").
coff_archive_without :: proc(data: []byte, remove: []string, allocator := context.allocator) -> (out: []byte, why: string) {
	members, ok := ar_members(data)
	if !ok { return nil, "not an archive" }
	first_seen, has_second := false, false
	longnames := -1
	for m, i in members {
		switch {
		case m.raw_name == "/":
			if first_seen { has_second = true }
			first_seen = true
		case m.raw_name == "//":
			longnames = i
		case strings.has_prefix(m.raw_name, "/") && !(len(m.raw_name) >= 2 && m.raw_name[1] >= '0' && m.raw_name[1] <= '9'):
			return nil, fmt.tprintf("a member it does not know: %s", m.raw_name)
		}
	}
	if !first_seen || members[0].raw_name != "/" { return nil, "no linker member first" }
	entries, eok := first_linker_entries(members)
	if !eok { return nil, "a first linker member it cannot read" }
	// (the second linker member names the same symbols: one that does not is an archive it does not know)
	if n, nok := second_linker_count(members); !nok || (n >= 0 && n != len(entries)) {
		return nil, fmt.tprintf("the linker members disagree: %d symbols in the first, %d in the second", len(entries), n)
	}
	gone := make(map[string]struct{}, len(remove), context.temp_allocator)
	for r in remove { gone[r] = {} }

	// Every entry of the original table is kept but those of a member taken out, its offset moved to where its
	// member now starts. By offset: an import library's members all bear the DLL's name, so a member's name does not
	// say which member a symbol is (the short import objects, NULL_IMPORT_DESCRIPTOR, NULL_THUNK_DATA).
	kept := make([dynamic]Ar_Member, context.temp_allocator)
	index_at := make(map[int]int, len(members), context.temp_allocator)
	for m in members {
		if ar_special(m) || m.name in gone { continue }
		index_at[m.offset] = len(kept)
		append(&kept, m)
	}
	table := make([dynamic]Ar_Symbol, context.temp_allocator)
	strings_size := 0
	for e in entries {
		at, found := index_at[e.offset]
		if !found { continue }   // (its member taken out)
		append(&table, Ar_Symbol{e.name, at})
		strings_size += len(e.name) + 1
	}
	if len(kept) > int(max(u16)) { return nil, "more members than the second linker member can name" }

	padded :: proc(n: int) -> int { return n + (n & 1) }
	first_size := 4 + 4 * len(table) + strings_size
	second_size := 4 + 4 * len(kept) + 4 + 2 * len(table) + strings_size
	pos := len(AR_MAGIC) + padded(AR_HEADER_SIZE + first_size)
	if has_second { pos += padded(AR_HEADER_SIZE + second_size) }
	if longnames >= 0 { pos += padded(AR_HEADER_SIZE + len(members[longnames].body)) }
	offsets := make([]u32, len(kept), context.temp_allocator)
	for m, i in kept {
		offsets[i] = u32(pos)
		pos += padded(AR_HEADER_SIZE + len(m.body))
	}

	b := make([dynamic]byte, 0, pos, allocator)
	append(&b, AR_MAGIC)
	first_header := members[0].header
	put_header(&b, first_header, first_size)
	put_u32(&b, u32(len(table)), .Big)
	for s in table { put_u32(&b, offsets[s.member], .Big) }
	for s in table { append(&b, s.name); append(&b, 0) }
	pad(&b)
	if has_second {
		sorted := slice.clone(table[:], context.temp_allocator)
		slice.stable_sort_by(sorted, proc(a, b: Ar_Symbol) -> bool { return a.name < b.name })
		put_header(&b, first_header, second_size)
		put_u32(&b, u32(len(kept)), .Little)
		for o in offsets { put_u32(&b, o, .Little) }
		put_u32(&b, u32(len(sorted)), .Little)
		for s in sorted {
			two: [2]byte
			endian.put_u16(two[:], .Little, u16(s.member + 1))   // (1-based)
			append(&b, ..two[:])
		}
		for s in sorted { append(&b, s.name); append(&b, 0) }
		pad(&b)
	}
	if longnames >= 0 {
		m := members[longnames]
		append(&b, ..m.header)
		append(&b, ..m.body)
		pad(&b)
	}
	for m in kept {
		append(&b, ..m.header)
		append(&b, ..m.body)
		pad(&b)
	}
	return b[:], ""
}

@(private = "file")
put_header :: proc(b: ^[dynamic]byte, like: []byte, size: int) {
	h: [AR_HEADER_SIZE]byte
	copy(h[:], like)
	for &c in h[48:58] { c = ' ' }
	copy(h[48:58], fmt.tprintf("%d", size))
	append(b, ..h[:])
}

@(private = "file")
put_u32 :: proc(b: ^[dynamic]byte, v: u32, order: endian.Byte_Order) {
	four: [4]byte
	endian.put_u32(four[:], order, v)
	append(b, ..four[:])
}

@(private = "file")
pad :: proc(b: ^[dynamic]byte) { if len(b) & 1 != 0 { append(b, '\n') } }

// The copy of the Rust library at `rust_lib` without its compiler_builtins members that define what `vt_lib` defines,
// at `copy`, with its stamp beside it (vt_dedup_stamp_path). `rust_lib` is only read. written = false: the stamp says
// the copy is made of these two libraries by this VT_DEDUP_VERSION already (removed is then 0).
coff_dedup_file :: proc(rust_lib, vt_lib, copy: string) -> (removed: int, written: bool, why: string) {
	rust, rerr := os.read_entire_file(rust_lib, context.temp_allocator)
	if rerr != nil { return 0, false, fmt.tprintf("%s cannot be read: %v", rust_lib, rerr) }
	vt, verr := os.read_entire_file(vt_lib, context.temp_allocator)
	if verr != nil { return 0, false, fmt.tprintf("%s cannot be read: %v", vt_lib, verr) }
	stamp_file := vt_dedup_stamp_path(copy)
	stamp := sha256_hex(transmute([]u8)fmt.tprintf("vt_dedup %d\n%s\n%s\n", VT_DEDUP_VERSION, sha256_hex(rust), sha256_hex(vt)))
	if stamp_holds(copy, stamp_file, stamp) { return 0, false, "" }
	remove, ok := coff_overlapping_builtins(rust, vt, context.temp_allocator)
	if !ok { return 0, false, fmt.tprintf("%s or %s is not an archive it can read", rust_lib, vt_lib) }
	out := rust
	if len(remove) > 0 {
		stripped, swhy := coff_archive_without(rust, remove, context.temp_allocator)
		if swhy != "" { return 0, false, fmt.tprintf("%s: %s", rust_lib, swhy) }
		left, lok := coff_overlapping_builtins(stripped, vt, context.temp_allocator)
		if !lok || len(left) > 0 { return 0, false, fmt.tprintf("%s: the archive written still holds %d of them", rust_lib, len(left)) }
		out = stripped
	}
	_ = os.make_directory_all(filepath.dir(copy))
	// (the stamp goes first and comes back last: a build stopped halfway leaves a copy without a stamp, written again
	// next time, never a stamp beside a copy it does not describe)
	next := fmt.tprintf("%s.next", copy)
	if err := os.write_entire_file(next, out); err != nil { return 0, false, fmt.tprintf("%s cannot be written: %v", next, err) }
	if os.exists(stamp_file) {
		if err := os.remove(stamp_file); err != nil { return 0, false, fmt.tprintf("%s cannot be removed: %v", stamp_file, err) }
	}
	if err := os.rename(next, copy); err != nil { return 0, false, fmt.tprintf("%s cannot replace %s: %v", next, copy, err) }
	if !write_stamp(stamp_file, stamp) { return 0, false, fmt.tprintf("%s cannot be written", stamp_file) }
	return len(remove), true, ""
}

// The stamp beside a copy: build/vt_dedup/gt_native.lib -> build/vt_dedup/gt_native.stamp.
vt_dedup_stamp_path :: proc(copy: string) -> string {
	return fmt.tprintf("%s/%s.stamp", filepath.dir(copy), filepath.stem(copy))
}

// The copy the program links of the Rust library `lib`: VT_DEDUP_DIR/<its file name> (`dir`: another folder, a test's).
vt_dedup_copy :: proc(lib: string, dir := VT_DEDUP_DIR) -> string { return fmt.tprintf("%s/%s", dir, filepath.base(lib)) }

// The define a foreign import of the Rust library `lib` reads its path from: <STEM>_LIB ("gt_native.lib": GT_NATIVE_LIB,
// "tower_native.lib": TOWER_NATIVE_LIB). Its default in the import is the original's relative path.
vt_dedup_define :: proc(lib: string) -> string {
	return fmt.tprintf("%s_LIB", strings.to_upper(filepath.stem(lib), context.temp_allocator))
}

// What an odin command of the program built for `target` gets to link the copies vt_dedup made in place of the
// originals: -collection:gt_vt_dedup=<absolute VT_DEDUP_DIR> and -define:<STEM>_LIB=gt_vt_dedup:<file> for each. A
// foreign import refuses an absolute path, and a collection path resolves the same from every package. A copy not made
// yet is not given (a check from another system): the original links. Part of windows_flags. `dir`: as vt_dedup_copy.
vt_dedup_flags :: proc(p: Project, target: runtime.Odin_OS_Type, dir := VT_DEDUP_DIR) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	libs := vt_dedup_libs(p, target)
	if len(libs) == 0 { return out[:] }
	absolute := absolute_slashed(dir)
	if absolute == "" { return out[:] }
	for lib in libs {
		if !os.exists(vt_dedup_copy(lib, dir)) { continue }
		if len(out) == 0 { append(&out, fmt.tprintf("-collection:%s=%s", VT_DEDUP_COLLECTION, absolute)) }
		append(&out, fmt.tprintf("-define:%s=%s:%s", vt_dedup_define(lib), VT_DEDUP_COLLECTION, filepath.base(lib)))
	}
	return out[:]
}

// The Rust libraries vt_dedup strips for a build for `target`: none off Windows or without Feature.Vt; the program's
// own (Link.rust_libs) when it carries the toolkit's crates; else the toolkit's gt_native.lib when it links a Rust part.
vt_dedup_libs :: proc(p: Project, target: runtime.Odin_OS_Type) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	if target != .Windows || .Vt not_in p.features { return out[:] }
	if p.native_carried {
		append(&out, ..p.link.rust_libs)
		return out[:]
	}
	for part in native_parts(p, target) {
		if part == "vt" { continue }
		append(&out, fmt.tprintf("%s/%s", toolkit_dir(p), GT_NATIVE_WINDOWS_LIB))
		break
	}
	return out[:]
}

// Before an odin command of a program with Feature.Vt, on Windows: a copy of each of its Rust libraries without the
// builtins libghostty-vt defines (coff_dedup_file, vt_dedup_copy), which windows_flags makes the link name. The
// originals are not written. Nothing elsewhere. program_prepare runs it after the program's own prepare, which builds a
// carried library.
vt_dedup :: proc(p: Project) -> bool {
	libs := vt_dedup_libs(p, ODIN_OS)
	if len(libs) == 0 { return true }
	vt := fmt.tprintf("%s/%s", toolkit_dir(p), VT_WINDOWS_LIB)
	copies := make(map[string]string, len(libs), context.temp_allocator)
	for lib in libs {
		copy := vt_dedup_copy(lib)
		// (one folder, one define per file name: two libraries of one name would take each other's place)
		if other, seen := copies[copy]; seen { fmt.eprintfln("vt_dedup: %s and %s have one name", other, lib); return false }
		copies[copy] = lib
		removed, written, why := coff_dedup_file(lib, vt, copy)
		if why != "" { fmt.eprintfln("vt_dedup: %s", why); return false }
		if written { fmt.printfln("%s: %s without %d compiler_builtins members (libghostty-vt defines them)", copy, lib, removed) }
	}
	return true
}
