package odin2fm

import "core:odin/ast"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

BUILTIN_POSIX_PKG    :: "formula:posix"
BUILTIN_JSON_PKG     :: "formula:json"
BUILTIN_BUILTIN_PKG  :: "base:builtin"
BUILTIN_OS_PKG       :: "formula:os"
BUILTIN_BASE64_PKG   :: "formula:encoding/base64"
BUILTIN_FILEPATH_PKG :: "formula:path"
BUILTIN_DATETIME_PKG   :: "formula:temporal/datetime"
BUILTIN_RUNTIME_PKG    :: "base:runtime"
BUILTIN_IMAGE_PKG      :: "formula:image"
BUILTIN_IMAGE_PNG_PKG  :: "formula:image/png"
BUILTIN_IMAGE_BMP_PKG  :: "formula:image/bmp"
BUILTIN_IMAGE_JPEG_PKG :: "formula:image/jpeg"
BUILTIN_LINUX_PKG      :: "formula:linux"
BUILTIN_DIFF_PKG       :: "core:diff"
BUILTIN_NET_PKG        :: "formula:net"
BUILTIN_IO_PKG         :: "formula:io"
BUILTIN_FMT_PKG        :: "formula:format"
BUILTIN_SYNC_PKG       :: "formula:sync"
BUILTIN_TIME_PKG       :: "formula:temporal"
BUILTIN_VULKAN_PKG     :: "vendor:vulkan"
BUILTIN_REFLECT_PKG    :: "formula:reflect"
BUILTIN_MEM_PKG        :: "formula:memory"
BUILTIN_VIRTUAL_PKG    :: "core:mem/virtual"

OS_Tag :: enum u8 {
	Linux,
	Windows,
	Darwin,
	FreeBSD,
	OpenBSD,
	NetBSD,
	Other,
}

OS_Mask :: bit_set[OS_Tag; u8]

OS_MASK_ALL  :: OS_Mask{.Linux, .Windows, .Darwin, .FreeBSD, .OpenBSD, .NetBSD, .Other}
OS_MASK_UNIX :: OS_Mask{.Linux, .Darwin, .FreeBSD, .OpenBSD, .NetBSD}

Container_Kind :: enum u8 {
	Other = 0,
	Dynamic_Array,
	Map,
	Slice,
	Fixed_Array,
	String,
	Source_Place,
	Tick,
	RW_Mutex,
	Json_Object,
	Json_Array,
	Json_Parse_Error,
	Enum,
	Bool_Ok,
	Bit_Set,
	Union,
	Bit_Field,
}

Type_Info :: struct {
	kind:              Container_Kind,
	is_ptr:            bool,
	is_distinct:       bool,   // true for `distinct T` types
	is_const:          bool,   // true for compile-time local `::` constants (not runtime vars)
	is_proc_type:      bool,
	proc_is_generic:   bool,
	proc_cstring_mask: u64,    // bit i is set when parameter i of a proc type has type `cstring`
	proc_any_mask:     u64,    // bit i is set when parameter i of a proc type has type `any`
	is_enum_indexed:   bool,   // true for Fixed_Array `[Enum]T` indexed by an enum type
	pkg_dir:           string, // canonical package directory key for cross-package types, or BUILTIN_*_PKG
	type_name:         string, // unqualified struct/alias name or "Allocator" / "Logger"
	raw_type:          string, // exact declared Odin type text (trimmed)
	elem_type:         string, // raw source text of element type
	key_type:          string, // raw source text of map key type
	val_type:          string, // raw source text of map value type
	fixed_len:         int,    // statically known element count for Fixed_Array (0 if unknown)
	elem_expr:         ^ast.Expr,
	key_expr:          ^ast.Expr,
	val_expr:          ^ast.Expr,
	proc_type:         ^ast.Proc_Type,
	inline_struct:     ^ast.Struct_Type,
	origin_src:        string, // source buffer owning elem_expr/key_expr/val_expr/proc_type/inline_struct
}

type_info_is_known :: proc(ti: Type_Info) -> bool {
	return ti.kind != .Other || len(ti.type_name) > 0 || len(ti.raw_type) > 0 || ti.inline_struct != nil
}

Bit_Field_Member :: struct {
	name:         string,
	bit_offset:   int,
	bit_width:    int,
	field_type:   Type_Info,
	backing_type: string,
}

Bit_Field_Info :: struct {
	backing_type: string,
	members:      map[string]Bit_Field_Member,
}

Bit_Field_Access :: struct {
	member:        Bit_Field_Member,
	backing_field: string, // empty when base itself is the bit_field value
}

Struct_Using_Field :: struct {
	field_name: string,
	type_name:  string,
	pkg_dir:    string,
}

Struct_Info :: struct {
	fields:           map[string]Type_Info,
	field_order:      [dynamic]string,
	using_types:      [dynamic]string,
	using_fields:     [dynamic]Struct_Using_Field,
	bit_fields:       map[string]Bit_Field_Info,
	using_bit_fields: [dynamic]string,
}

Poly_Typeid_Ret :: struct {
	param_idx: int,
	is_ptr:    bool,
}

// AST-free package summary retained across the whole project for cross-package type lookups.
Exported_Package :: struct {
	dir:                 string,
	structs:             map[string]Struct_Info,
	bit_fields:          map[string]Bit_Field_Info,
	type_aliases:        map[string]Type_Info,
	enums:               map[string][]string,
	globals:             map[string]Type_Info,
	proc_returns:        map[string][]Type_Info,
	proc_params:         map[string][]Type_Info,
	poly_typeid_rets:    map[string]Poly_Typeid_Ret,
	proc_cstring_params: map[string][]int,
	proc_any_params:     map[string][]int,
	generic_procs:       map[string]bool,
	diverging_procs:     map[string]bool,
	string_consts:       map[string]bool,
	optional_ok_procs:   map[string]bool,
	fmt_vararg_procs:    map[string]int,
	renames_pkg_context: bool,
}

Project_Index :: struct {
	root_dir:         string,
	collections:      map[string]string,
	packages_by_dir:  map[string]^Exported_Package,
	packages_by_rel:  map[string]^Exported_Package,
	packages_by_coll: map[string]^Exported_Package,
	owned_strings:    [dynamic]string,
}

Package_Symtab :: struct {
	project:             ^Project_Index,
	pkg_dir:             string,
	structs:             map[string]Struct_Info,
	bit_fields:          map[string]Bit_Field_Info,
	type_aliases:        map[string]Type_Info,
	enums:               map[string][]string,
	globals:             map[string]Type_Info,
	proc_returns:        map[string][]Type_Info,
	proc_params:         map[string][]Type_Info,
	poly_typeid_rets:    map[string]Poly_Typeid_Ret,
	proc_cstring_params: map[string][]int,
	proc_any_params:     map[string][]int,
	generic_procs:       map[string]bool,
	diverging_procs:     map[string]bool,
	string_consts:       map[string]bool,
	optional_ok_procs:   map[string]bool,
	fmt_vararg_procs:    map[string]int,
	defined_procs:       map[string]bool,
	top_names:           map[string]bool,
	owned_strings:       [dynamic]string,
	uses_runtime_context: bool,
	renames_pkg_context: bool,
}

Scope_Frame :: struct {
	vars:             map[string]Type_Info,
	type_aliases:     map[string]Type_Info,
	structs:          map[string]Struct_Info,
	bit_fields:       map[string]Bit_Field_Info,
	renamed_procs:    map[string]string,
	hoisted_consts:   map[string]string,
	is_proc_boundary: bool,
}

Scope_Stack :: struct {
	frames: [dynamic]Scope_Frame,
}

@(private = "file")
struct_info_destroy :: proc(si: ^Struct_Info) {
	delete(si.fields)
	delete(si.field_order)
	delete(si.using_types)
	delete(si.using_fields)
	for _, &bfi in si.bit_fields {
		delete(bfi.members)
	}
	delete(si.bit_fields)
	delete(si.using_bit_fields)
}

symtab_init :: proc(pkg: ^Package_Symtab, allocator := context.allocator) {
	pkg.structs = make(map[string]Struct_Info, 64, allocator)
	pkg.bit_fields = make(map[string]Bit_Field_Info, 8, allocator)
	pkg.type_aliases = make(map[string]Type_Info, 32, allocator)
	pkg.enums = make(map[string][]string, 16, allocator)
	pkg.globals = make(map[string]Type_Info, 64, allocator)
	pkg.proc_returns = make(map[string][]Type_Info, 64, allocator)
	pkg.proc_params = make(map[string][]Type_Info, 64, allocator)
	pkg.poly_typeid_rets = make(map[string]Poly_Typeid_Ret, 8, allocator)
	pkg.proc_cstring_params = make(map[string][]int, 32, allocator)
	pkg.proc_any_params = make(map[string][]int, 8, allocator)
	pkg.generic_procs = make(map[string]bool, 16, allocator)
	pkg.diverging_procs = make(map[string]bool, 4, allocator)
	pkg.string_consts = make(map[string]bool, 32, allocator)
	pkg.optional_ok_procs = make(map[string]bool, 16, allocator)
	pkg.fmt_vararg_procs = make(map[string]int, 8, allocator)
	pkg.defined_procs = make(map[string]bool, 64, allocator)
	pkg.top_names = make(map[string]bool, 128, allocator)
	pkg.owned_strings = make([dynamic]string, 0, 16, allocator)
}

symtab_destroy :: proc(pkg: ^Package_Symtab) {
	for _, &si in pkg.structs {
		struct_info_destroy(&si)
	}
	delete(pkg.structs)
	for _, &bfi in pkg.bit_fields {
		delete(bfi.members)
	}
	delete(pkg.bit_fields)
	delete(pkg.type_aliases)
	for _, variants in pkg.enums {
		delete(variants)
	}
	delete(pkg.enums)
	delete(pkg.globals)
	for _, rets in pkg.proc_returns {
		delete(rets)
	}
	delete(pkg.proc_returns)
	for _, params in pkg.proc_params {
		delete(params)
	}
	delete(pkg.proc_params)
	delete(pkg.poly_typeid_rets)
	for _, idxs in pkg.proc_cstring_params {
		delete(idxs)
	}
	delete(pkg.proc_cstring_params)
	for _, idxs in pkg.proc_any_params {
		delete(idxs)
	}
	delete(pkg.proc_any_params)
	delete(pkg.generic_procs)
	delete(pkg.diverging_procs)
	delete(pkg.string_consts)
	delete(pkg.optional_ok_procs)
	delete(pkg.fmt_vararg_procs)
	delete(pkg.defined_procs)
	delete(pkg.top_names)
	for s in pkg.owned_strings {
		delete(s)
	}
	delete(pkg.owned_strings)
}

scope_stack_destroy :: proc(ss: ^Scope_Stack) {
	for &f in ss.frames {
		delete(f.vars)
		delete(f.type_aliases)
		for _, &si in f.structs {
			struct_info_destroy(&si)
		}
		delete(f.structs)
		for _, &bfi in f.bit_fields {
			delete(bfi.members)
		}
		delete(f.bit_fields)
		delete(f.renamed_procs)
		delete(f.hoisted_consts)
	}
	delete(ss.frames)
}

scope_push :: proc(ss: ^Scope_Stack, is_proc_boundary := false) {
	append(&ss.frames, Scope_Frame{
		vars             = make(map[string]Type_Info, 16),
		is_proc_boundary = is_proc_boundary,
	})
}

scope_pop :: proc(ss: ^Scope_Stack) {
	if len(ss.frames) == 0 do return
	last := pop(&ss.frames)
	delete(last.vars)
	delete(last.type_aliases)
	for _, &si in last.structs {
		struct_info_destroy(&si)
	}
	delete(last.structs)
	for _, &bfi in last.bit_fields {
		delete(bfi.members)
	}
	delete(last.bit_fields)
	delete(last.renamed_procs)
	delete(last.hoisted_consts)
}

scope_set :: proc(ss: ^Scope_Stack, name: string, ti: Type_Info) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	ss.frames[len(ss.frames) - 1].vars[name] = ti
}

scope_update_if_unknown :: proc(ss: ^Scope_Stack, name: string, ti: Type_Info) {
	if ss == nil || len(name) == 0 || name == "_" || !type_info_is_known(ti) do return
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if existing, found := ss.frames[i].vars[name]; found {
			if !type_info_is_known(existing) {
				ss.frames[i].vars[name] = ti
			}
			return
		}
		if ss.frames[i].is_proc_boundary {
			break
		}
	}
}

scope_set_type_alias :: proc(ss: ^Scope_Stack, name: string, ti: Type_Info) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	frame := &ss.frames[len(ss.frames) - 1]
	if frame.type_aliases == nil {
		frame.type_aliases = make(map[string]Type_Info, 4)
	}
	frame.type_aliases[name] = ti
}

scope_lookup_type_alias :: proc(ss: ^Scope_Stack, name: string) -> (ti: Type_Info, ok: bool) {
	if ss == nil || len(name) == 0 do return {}, false
	// Compile-time local type declarations are visible across nested proc boundaries in Odin.
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if found_ti, found := ss.frames[i].type_aliases[name]; found {
			return found_ti, true
		}
	}
	return {}, false
}

scope_set_renamed_proc :: proc(ss: ^Scope_Stack, name, renamed: string) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	frame := &ss.frames[len(ss.frames) - 1]
	if frame.renamed_procs == nil {
		frame.renamed_procs = make(map[string]string, 2)
	}
	frame.renamed_procs[name] = renamed
}

scope_lookup_renamed_proc :: proc(ss: ^Scope_Stack, name: string) -> (renamed: string, ok: bool) {
	if ss == nil || len(name) == 0 do return "", false
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if r, found := ss.frames[i].renamed_procs[name]; found {
			return r, true
		}
	}
	return "", false
}

scope_set_hoisted_const :: proc(ss: ^Scope_Stack, name, hoisted: string) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	frame := &ss.frames[len(ss.frames) - 1]
	if frame.hoisted_consts == nil {
		frame.hoisted_consts = make(map[string]string, 2)
	}
	frame.hoisted_consts[name] = hoisted
}

scope_lookup_hoisted_const :: proc(ss: ^Scope_Stack, name: string) -> (hoisted: string, ok: bool) {
	if ss == nil || len(name) == 0 do return "", false
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if h, found := ss.frames[i].hoisted_consts[name]; found {
			return h, true
		}
		if name in ss.frames[i].vars {
			return "", false
		}
	}
	return "", false
}

scope_set_struct :: proc(ss: ^Scope_Stack, name: string, si: Struct_Info) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	frame := &ss.frames[len(ss.frames) - 1]
	if frame.structs == nil {
		frame.structs = make(map[string]Struct_Info, 4)
	}
	if prev, has_prev := &frame.structs[name]; has_prev {
		struct_info_destroy(prev)
	}
	frame.structs[name] = si
}

scope_set_bit_field :: proc(ss: ^Scope_Stack, name: string, bfi: Bit_Field_Info) {
	if ss == nil || len(ss.frames) == 0 || len(name) == 0 || name == "_" do return
	frame := &ss.frames[len(ss.frames) - 1]
	if frame.bit_fields == nil {
		frame.bit_fields = make(map[string]Bit_Field_Info, 4)
	}
	if prev, has_prev := &frame.bit_fields[name]; has_prev {
		delete(prev.members)
	}
	frame.bit_fields[name] = bfi
}

scope_lookup_bit_field :: proc(ss: ^Scope_Stack, name: string) -> (bfi: ^Bit_Field_Info, ok: bool) {
	if ss == nil || len(name) == 0 do return nil, false
	// Compile-time local bit_field declarations are visible across nested proc boundaries in Odin.
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if found_bf, found := &ss.frames[i].bit_fields[name]; found {
			return found_bf, true
		}
	}
	return nil, false
}

symtab_lookup_bit_field_info :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, type_name: string, pkg_dir := "") -> (bfi: ^Bit_Field_Info, ok: bool) {
	if len(type_name) == 0 do return nil, false
	if len(pkg_dir) > 0 {
		if pkg != nil && pkg.project != nil {
			if epkg, found := pkg.project.packages_by_dir[pkg_dir]; found && epkg != nil {
				if ebf, bfound := &epkg.bit_fields[type_name]; bfound {
					return ebf, true
				}
			}
		}
		return nil, false
	}
	if lbf, lok := scope_lookup_bit_field(ss, type_name); lok {
		return lbf, true
	}
	if pkg != nil {
		if pbf, pfound := &pkg.bit_fields[type_name]; pfound {
			return pbf, true
		}
	}
	return nil, false
}

symtab_lookup_bit_field_access :: proc(
	pkg: ^Package_Symtab,
	ss: ^Scope_Stack,
	base_ti: Type_Info,
	field_name: string,
	depth := 0,
) -> (access: Bit_Field_Access, ok: bool) {
	if len(field_name) == 0 || depth > 6 do return {}, false
	// Case 1: base itself is a bit_field value (either named `Flags` or inline struct field `s.bf`).
	if base_ti.kind == .Bit_Field {
		if len(base_ti.elem_type) > 0 && len(base_ti.type_name) > 0 {
			if si, sok := symtab_lookup_struct_info(pkg, ss, base_ti.type_name, base_ti.pkg_dir); sok && si != nil {
				if bfi, bok := si.bit_fields[base_ti.elem_type]; bok {
					if m, mok := bfi.members[field_name]; mok {
						m.field_type = symtab_resolve_alias(pkg, m.field_type, ss)
						return Bit_Field_Access{member = m, backing_field = ""}, true
					}
				}
			}
		}
		if bfi, bok := symtab_lookup_bit_field_info(pkg, ss, base_ti.type_name, base_ti.pkg_dir); bok && bfi != nil {
			if m, mok := bfi.members[field_name]; mok {
				m.field_type = symtab_resolve_alias(pkg, m.field_type, ss)
				return Bit_Field_Access{member = m, backing_field = ""}, true
			}
		}
		return {}, false
	}
	// Case 2: base is a struct (or pointer to struct) with a `using` bit_field (direct or transitive).
	if len(base_ti.type_name) == 0 do return {}, false
	si, sok := symtab_lookup_struct_info(pkg, ss, base_ti.type_name, base_ti.pkg_dir)
	if !sok || si == nil do return {}, false
	for bf_name in si.using_bit_fields {
		if bfi, bok := si.bit_fields[bf_name]; bok {
			if m, mok := bfi.members[field_name]; mok {
				m.field_type = symtab_resolve_alias(pkg, m.field_type, ss)
				return Bit_Field_Access{member = m, backing_field = bf_name}, true
			}
		}
	}
	for uf in si.using_fields {
		uf_pkg := uf.pkg_dir if len(uf.pkg_dir) > 0 else base_ti.pkg_dir
		if bfi, bok := symtab_lookup_bit_field_info(pkg, ss, uf.type_name, uf_pkg); bok && bfi != nil {
			if m, mok := bfi.members[field_name]; mok {
				m.field_type = symtab_resolve_alias(pkg, m.field_type, ss)
				return Bit_Field_Access{member = m, backing_field = uf.field_name}, true
			}
		}
	}
	for emb in si.using_types {
		if emb == base_ti.type_name do continue
		emb_pkg := base_ti.pkg_dir
		for uf in si.using_fields {
			if uf.type_name == emb && len(uf.pkg_dir) > 0 {
				emb_pkg = uf.pkg_dir
				break
			}
		}
		if sub, sub_ok := symtab_lookup_bit_field_access(pkg, ss, Type_Info{pkg_dir = emb_pkg, type_name = emb}, field_name, depth + 1); sub_ok {
			return sub, true
		}
	}
	return {}, false
}

scope_lookup_struct :: proc(ss: ^Scope_Stack, name: string) -> (si: ^Struct_Info, ok: bool) {
	if ss == nil || len(name) == 0 do return nil, false
	// Compile-time local struct declarations are visible across nested proc boundaries in Odin.
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if found_si, found := &ss.frames[i].structs[name]; found {
			return found_si, true
		}
	}
	return nil, false
}

symtab_lookup_struct_info :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, struct_name: string, pkg_dir := "") -> (si: ^Struct_Info, ok: bool) {
	if len(struct_name) == 0 do return nil, false
	if len(pkg_dir) > 0 {
		if pkg != nil && pkg.project != nil {
			if epkg, found := pkg.project.packages_by_dir[pkg_dir]; found && epkg != nil {
				if esi, sfound := &epkg.structs[struct_name]; sfound {
					return esi, true
				}
			}
		}
		return nil, false
	}
	if lsi, lok := scope_lookup_struct(ss, struct_name); lok {
		return lsi, true
	}
	if pkg != nil {
		if psi, pfound := &pkg.structs[struct_name]; pfound {
			return psi, true
		}
	}
	return nil, false
}

scope_lookup :: proc(ss: ^Scope_Stack, name: string) -> (ti: Type_Info, ok: bool) {
	if ss == nil || len(name) == 0 do return {}, false
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if found_ti, found := ss.frames[i].vars[name]; found {
			return found_ti, true
		}
		if ss.frames[i].is_proc_boundary {
			break
		}
	}
	return {}, false
}

scope_has_local :: proc(ss: ^Scope_Stack, name: string) -> bool {
	_, ok := scope_lookup(ss, name)
	return ok
}

@(private = "file")
expr_src_slice :: proc(src: string, expr: ^ast.Expr) -> string {
	if expr == nil do return ""
	lo := clamp(expr.pos.offset, 0, len(src))
	hi := clamp(expr.end.offset, lo, len(src))
	return src[lo:hi]
}

is_context_expr :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	if imp, ok := expr.derived_expr.(^ast.Implicit); ok {
		return imp.tok.kind == .Context || imp.tok.text == "context"
	}
	if id, ok := expr.derived_expr.(^ast.Ident); ok {
		return id.name == "context"
	}
	return false
}

unquote_string :: proc(raw: string) -> string {
	if len(raw) >= 2 && ((raw[0] == '"' && raw[len(raw) - 1] == '"') || (raw[0] == '`' && raw[len(raw) - 1] == '`')) {
		return raw[1:len(raw) - 1]
	}
	return raw
}

// Parses a simple non-negative integer literal expression (for fixed array lengths and [?]T{...}).
eval_simple_int :: proc(expr: ^ast.Expr) -> (val: int, ok: bool) {
	if expr == nil do return 0, false
	#partial switch e in expr.derived_expr {
	case ^ast.Basic_Lit:
		if e.tok.kind == .Integer {
			text := e.tok.text
			cleaned, _ := strings.remove_all(text, "_", context.temp_allocator)
			v, parsed := strconv.parse_int(cleaned)
			return v, parsed
		}
	case ^ast.Paren_Expr:
		return eval_simple_int(e.expr)
	}
	return 0, false
}

project_index_init :: proc(idx: ^Project_Index, root_dir: string, allocator := context.allocator) {
	idx.collections = make(map[string]string, 8, allocator)
	idx.packages_by_dir = make(map[string]^Exported_Package, 128, allocator)
	idx.packages_by_rel = make(map[string]^Exported_Package, 128, allocator)
	idx.packages_by_coll = make(map[string]^Exported_Package, 128, allocator)
	idx.owned_strings = make([dynamic]string, 0, 512, allocator)
	clean_root, _ := filepath.clean(root_dir, allocator)
	append(&idx.owned_strings, clean_root)
	idx.root_dir = clean_root
}

project_index_destroy :: proc(idx: ^Project_Index) {
	if idx == nil do return
	for _, epkg in idx.packages_by_dir {
		if epkg == nil do continue
		for _, &si in epkg.structs {
			struct_info_destroy(&si)
		}
		delete(epkg.structs)
		for _, &bfi in epkg.bit_fields {
			delete(bfi.members)
		}
		delete(epkg.bit_fields)
		delete(epkg.type_aliases)
		for _, variants in epkg.enums {
			delete(variants)
		}
		delete(epkg.enums)
		delete(epkg.globals)
		for _, rets in epkg.proc_returns {
			delete(rets)
		}
		delete(epkg.proc_returns)
		for _, params in epkg.proc_params {
			delete(params)
		}
		delete(epkg.proc_params)
		delete(epkg.poly_typeid_rets)
		for _, idxs in epkg.proc_cstring_params {
			delete(idxs)
		}
		delete(epkg.proc_cstring_params)
		for _, idxs in epkg.proc_any_params {
			delete(idxs)
		}
		delete(epkg.proc_any_params)
		delete(epkg.generic_procs)
		delete(epkg.diverging_procs)
		delete(epkg.string_consts)
		delete(epkg.optional_ok_procs)
		delete(epkg.fmt_vararg_procs)
		free(epkg)
	}
	delete(idx.collections)
	delete(idx.packages_by_dir)
	delete(idx.packages_by_rel)
	delete(idx.packages_by_coll)
	for s in idx.owned_strings {
		delete(s)
	}
	delete(idx.owned_strings)
}

@(private = "file")
project_index_own :: proc(idx: ^Project_Index, s: string) -> string {
	if len(s) == 0 do return ""
	cloned := strings.clone(s)
	append(&idx.owned_strings, cloned)
	return cloned
}

// Clones a Type_Info into AST-free owned storage inside Project_Index.
@(private = "file")
export_type_info :: proc(idx: ^Project_Index, local_pkg: ^Package_Symtab, pkg_dir: string, ti: Type_Info) -> Type_Info {
	out := Type_Info{
		kind              = ti.kind,
		is_ptr            = ti.is_ptr,
		is_distinct       = ti.is_distinct,
		is_proc_type      = ti.is_proc_type,
		proc_is_generic   = ti.proc_is_generic,
		proc_cstring_mask = ti.proc_cstring_mask,
		proc_any_mask     = ti.proc_any_mask,
		is_enum_indexed   = ti.is_enum_indexed,
		fixed_len         = ti.fixed_len,
	}
	resolved_dir := ti.pkg_dir
	if len(resolved_dir) == 0 && local_pkg != nil {
		if len(ti.type_name) > 0 && (ti.type_name in local_pkg.structs || ti.type_name in local_pkg.type_aliases) {
			resolved_dir = pkg_dir
		} else if len(ti.elem_type) > 0 {
			ebase := strings.trim_space(ti.elem_type)
			if strings.has_prefix(ebase, "^") && !strings.has_prefix(ebase, "[^]") {
				ebase = strings.trim_space(ebase[1:])
			}
			if ebase in local_pkg.structs || ebase in local_pkg.type_aliases {
				resolved_dir = pkg_dir
			}
		} else if len(ti.val_type) > 0 {
			vbase := strings.trim_space(ti.val_type)
			if strings.has_prefix(vbase, "^") && !strings.has_prefix(vbase, "[^]") {
				vbase = strings.trim_space(vbase[1:])
			}
			if vbase in local_pkg.structs || vbase in local_pkg.type_aliases {
				resolved_dir = pkg_dir
			}
		}
	}
	if len(resolved_dir) > 0 {
		if resolved_dir == BUILTIN_POSIX_PKG || resolved_dir == BUILTIN_JSON_PKG || resolved_dir == BUILTIN_BUILTIN_PKG ||
		   resolved_dir == BUILTIN_OS_PKG || resolved_dir == BUILTIN_BASE64_PKG || resolved_dir == BUILTIN_FILEPATH_PKG ||
		   resolved_dir == BUILTIN_DATETIME_PKG || resolved_dir == BUILTIN_RUNTIME_PKG ||
		   resolved_dir == BUILTIN_IMAGE_PKG || resolved_dir == BUILTIN_IMAGE_PNG_PKG ||
		   resolved_dir == BUILTIN_IMAGE_BMP_PKG || resolved_dir == BUILTIN_IMAGE_JPEG_PKG ||
		   resolved_dir == BUILTIN_LINUX_PKG || resolved_dir == BUILTIN_DIFF_PKG ||
		   resolved_dir == BUILTIN_NET_PKG || resolved_dir == BUILTIN_IO_PKG ||
		   resolved_dir == BUILTIN_FMT_PKG || resolved_dir == BUILTIN_SYNC_PKG ||
		   resolved_dir == BUILTIN_TIME_PKG || resolved_dir == BUILTIN_VULKAN_PKG ||
		   resolved_dir == BUILTIN_REFLECT_PKG || resolved_dir == BUILTIN_MEM_PKG ||
		   resolved_dir == BUILTIN_VIRTUAL_PKG {
			out.pkg_dir = resolved_dir
		} else {
			out.pkg_dir = project_index_own(idx, resolved_dir)
		}
	}
	out.type_name = project_index_own(idx, ti.type_name)
	out.raw_type = project_index_own(idx, ti.raw_type)
	out.elem_type = project_index_own(idx, ti.elem_type)
	out.key_type = project_index_own(idx, ti.key_type)
	out.val_type = project_index_own(idx, ti.val_type)
	return out
}

// Resolves a single file's import aliases to canonical target package dirs (or BUILTIN_*_PKG tags).
// All values stored in `out` are either static literals, strings owned by `project`, or slices of `owned_out`.
resolve_file_import_dirs :: proc(
	file: ^ast.File,
	project: ^Project_Index,
	opts: ^Translate_Options,
	out: ^map[string]string,
	owned_out: ^[dynamic]string = nil,
) {
	if file == nil || out == nil do return
	file_dir := filepath.dir(file.fullpath)

	for imp in file.imports {
		if imp == nil do continue
		raw_path := unquote_string(imp.relpath.text)
		alias := imp.name.text
		if len(alias) == 0 {
			if opts != nil {
				if entry, ok := opts.import_map[raw_path]; ok && len(entry.default_alias) > 0 {
					alias = entry.default_alias
				} else {
					alias = import_path_default_alias(raw_path)
				}
			} else {
				alias = import_path_default_alias(raw_path)
			}
		}
		if len(alias) == 0 do continue

		switch raw_path {
		case "core:sys/posix", "formula:posix", "core:c/libc":
			out^[alias] = BUILTIN_POSIX_PKG
			continue
		case "core:encoding/json", "formula:json":
			out^[alias] = BUILTIN_JSON_PKG
			continue
		case "base:builtin":
			out^[alias] = BUILTIN_BUILTIN_PKG
			continue
		case "core:os", "formula:os":
			out^[alias] = BUILTIN_OS_PKG
			continue
		case "core:encoding/base64":
			out^[alias] = BUILTIN_BASE64_PKG
			continue
		case "core:path/filepath", "formula:path":
			out^[alias] = BUILTIN_FILEPATH_PKG
			continue
		case "core:time/datetime":
			out^[alias] = BUILTIN_DATETIME_PKG
			continue
		case "base:runtime":
			out^[alias] = BUILTIN_RUNTIME_PKG
			continue
		case "core:image", "formula:image":
			out^[alias] = BUILTIN_IMAGE_PKG
			continue
		case "core:image/png":
			out^[alias] = BUILTIN_IMAGE_PNG_PKG
			continue
		case "core:image/bmp":
			out^[alias] = BUILTIN_IMAGE_BMP_PKG
			continue
		case "core:image/jpeg":
			out^[alias] = BUILTIN_IMAGE_JPEG_PKG
			continue
		case "core:sys/linux", "formula:linux":
			out^[alias] = BUILTIN_LINUX_PKG
			continue
		case "core:diff":
			out^[alias] = BUILTIN_DIFF_PKG
			continue
		case "core:net", "formula:net":
			out^[alias] = BUILTIN_NET_PKG
			continue
		case "core:io", "formula:io":
			out^[alias] = BUILTIN_IO_PKG
			continue
		case "core:fmt", "formula:format":
			out^[alias] = BUILTIN_FMT_PKG
			continue
		case "core:sync", "formula:sync":
			out^[alias] = BUILTIN_SYNC_PKG
			continue
		case "core:time", "formula:temporal":
			out^[alias] = BUILTIN_TIME_PKG
			continue
		case "vendor:vulkan":
			out^[alias] = BUILTIN_VULKAN_PKG
			continue
		case "core:reflect", "formula:reflect":
			out^[alias] = BUILTIN_REFLECT_PKG
			continue
		case "core:mem", "formula:memory":
			out^[alias] = BUILTIN_MEM_PKG
			continue
		case "core:mem/virtual":
			out^[alias] = BUILTIN_VIRTUAL_PKG
			continue
		}

		if project == nil do continue

		if colon := strings.index_byte(raw_path, ':'); colon < 0 {
			// Relative import path (e.g. "../dbus", "wm", "../../src/cdp").
			joined, _ := filepath.join({file_dir, raw_path}, context.temp_allocator)
			clean_dir, _ := filepath.clean(joined, context.temp_allocator)
			if epkg, found := project.packages_by_dir[clean_dir]; found && epkg != nil {
				out^[alias] = epkg.dir
			} else {
				abs_found := false
				if abs_dir, abs_err := os.get_absolute_path(clean_dir, context.temp_allocator); abs_err == nil {
					abs_clean, _ := filepath.clean(abs_dir, context.temp_allocator)
					if aepkg, afound := project.packages_by_dir[abs_clean]; afound && aepkg != nil {
						out^[alias] = aepkg.dir
						abs_found = true
					}
				}
				if !abs_found && owned_out != nil {
					// During Pass 0 the target package may not be indexed yet; record the clean dir string.
					cloned := strings.clone(clean_dir)
					append(owned_out, cloned)
					out^[alias] = cloned
				}
			}
		} else {
			// Collection import path (e.g. "gt:dbus", "gt:capture/wm").
			coll_name := raw_path[:colon]
			sub := raw_path[colon + 1:]
			norm_sub, _ := filepath.clean(sub, context.temp_allocator)
			coll_key := strings.concatenate({coll_name, ":", norm_sub}, context.temp_allocator)
			if epkg, found := project.packages_by_coll[coll_key]; found && epkg != nil {
				out^[alias] = epkg.dir
			} else if rpkg, rfound := project.packages_by_rel[norm_sub]; rfound && rpkg != nil {
				out^[alias] = rpkg.dir
			} else if owned_out != nil {
				base_root := project.root_dir
				if coll_root, has_coll := project.collections[coll_name]; has_coll && len(coll_root) > 0 {
					base_root = coll_root
				}
				if len(base_root) > 0 {
					joined, _ := filepath.join({base_root, norm_sub}, context.temp_allocator)
					clean_dir, _ := filepath.clean(joined, context.temp_allocator)
					cloned := strings.clone(clean_dir)
					append(owned_out, cloned)
					out^[alias] = cloned
				}
			}
		}
	}
}

// Records a package's AST-free struct/alias/global/proc-return summary into Project_Index.
project_index_add_package :: proc(
	idx: ^Project_Index,
	abs_dir: string,
	rel_dir: string,
	files: []^ast.File,
	opts: ^Translate_Options = nil,
	coll_name: string = "",
) {
	if idx == nil || len(files) == 0 do return

	clean_abs_tmp, _ := filepath.clean(abs_dir, context.temp_allocator)
	clean_rel_tmp, _ := filepath.clean(rel_dir, context.temp_allocator)
	if existing, exists := idx.packages_by_dir[clean_abs_tmp]; exists && existing != nil {
		if len(clean_rel_tmp) > 0 && clean_rel_tmp != "." {
			if len(coll_name) > 0 {
				ckey := project_index_own(idx, strings.concatenate({coll_name, ":", clean_rel_tmp}, context.temp_allocator))
				idx.packages_by_coll[ckey] = existing
			} else {
				idx.packages_by_rel[project_index_own(idx, clean_rel_tmp)] = existing
			}
		}
		return
	}
	clean_abs := project_index_own(idx, clean_abs_tmp)
	clean_rel := project_index_own(idx, clean_rel_tmp)

	local_pkg: Package_Symtab
	symtab_init(&local_pkg)
	defer symtab_destroy(&local_pkg)
	local_pkg.project = idx
	local_pkg.pkg_dir = clean_abs
	symtab_build(&local_pkg, files, opts)

	epkg := new(Exported_Package)
	epkg.dir = clean_abs
	epkg.structs = make(map[string]Struct_Info, len(local_pkg.structs))
	epkg.bit_fields = make(map[string]Bit_Field_Info, len(local_pkg.bit_fields))
	epkg.type_aliases = make(map[string]Type_Info, len(local_pkg.type_aliases))
	epkg.enums = make(map[string][]string, len(local_pkg.enums))
	epkg.globals = make(map[string]Type_Info, len(local_pkg.globals))
	epkg.proc_returns = make(map[string][]Type_Info, len(local_pkg.proc_returns))
	epkg.proc_params = make(map[string][]Type_Info, len(local_pkg.proc_params))
	epkg.poly_typeid_rets = make(map[string]Poly_Typeid_Ret, len(local_pkg.poly_typeid_rets))
	epkg.proc_cstring_params = make(map[string][]int, len(local_pkg.proc_cstring_params))
	epkg.proc_any_params = make(map[string][]int, len(local_pkg.proc_any_params))
	epkg.generic_procs = make(map[string]bool, len(local_pkg.generic_procs))
	epkg.diverging_procs = make(map[string]bool, len(local_pkg.diverging_procs))
	epkg.string_consts = make(map[string]bool, len(local_pkg.string_consts))
	epkg.optional_ok_procs = make(map[string]bool, len(local_pkg.optional_ok_procs))
	epkg.fmt_vararg_procs = make(map[string]int, len(local_pkg.fmt_vararg_procs))

	export_bf :: proc(idx: ^Project_Index, local_pkg: ^Package_Symtab, clean_abs: string, bfi: Bit_Field_Info) -> Bit_Field_Info {
		ebfi := Bit_Field_Info{
			backing_type = project_index_own(idx, bfi.backing_type),
			members      = make(map[string]Bit_Field_Member, len(bfi.members)),
		}
		for mname, m in bfi.members {
			own_mname := project_index_own(idx, mname)
			ebfi.members[own_mname] = Bit_Field_Member{
				name         = own_mname,
				bit_offset   = m.bit_offset,
				bit_width    = m.bit_width,
				field_type   = export_type_info(idx, local_pkg, clean_abs, m.field_type),
				backing_type = ebfi.backing_type,
			}
		}
		return ebfi
	}

	for sname, si in local_pkg.structs {
		esi := Struct_Info{
			fields           = make(map[string]Type_Info, len(si.fields)),
			field_order      = make([dynamic]string, 0, len(si.field_order)),
			using_types      = make([dynamic]string, 0, len(si.using_types)),
			using_fields     = make([dynamic]Struct_Using_Field, 0, len(si.using_fields)),
			bit_fields       = make(map[string]Bit_Field_Info, len(si.bit_fields)),
			using_bit_fields = make([dynamic]string, 0, len(si.using_bit_fields)),
		}
		for fname, fti in si.fields {
			esi.fields[project_index_own(idx, fname)] = export_type_info(idx, &local_pkg, clean_abs, fti)
		}
		for fname in si.field_order {
			append(&esi.field_order, project_index_own(idx, fname))
		}
		for emb in si.using_types {
			append(&esi.using_types, project_index_own(idx, emb))
		}
		for uf in si.using_fields {
			append(&esi.using_fields, Struct_Using_Field{
				field_name = project_index_own(idx, uf.field_name),
				type_name  = project_index_own(idx, uf.type_name),
				pkg_dir    = project_index_own(idx, uf.pkg_dir),
			})
		}
		for bfname, bfi in si.bit_fields {
			esi.bit_fields[project_index_own(idx, bfname)] = export_bf(idx, &local_pkg, clean_abs, bfi)
		}
		for ubf in si.using_bit_fields {
			append(&esi.using_bit_fields, project_index_own(idx, ubf))
		}
		epkg.structs[project_index_own(idx, sname)] = esi
	}
	for bfname, bfi in local_pkg.bit_fields {
		epkg.bit_fields[project_index_own(idx, bfname)] = export_bf(idx, &local_pkg, clean_abs, bfi)
	}
	for aname, ati in local_pkg.type_aliases {
		epkg.type_aliases[project_index_own(idx, aname)] = export_type_info(idx, &local_pkg, clean_abs, ati)
	}
	for ename, variants in local_pkg.enums {
		evariants := make([]string, len(variants))
		for vname, i in variants {
			evariants[i] = project_index_own(idx, vname)
		}
		epkg.enums[project_index_own(idx, ename)] = evariants
	}
	for gname, gti in local_pkg.globals {
		epkg.globals[project_index_own(idx, gname)] = export_type_info(idx, &local_pkg, clean_abs, gti)
	}
	for pname, rets in local_pkg.proc_returns {
		erets := make([]Type_Info, len(rets))
		for rti, i in rets {
			erets[i] = export_type_info(idx, &local_pkg, clean_abs, rti)
		}
		epkg.proc_returns[project_index_own(idx, pname)] = erets
	}
	for pname, params in local_pkg.proc_params {
		eparams := make([]Type_Info, len(params))
		for pti, i in params {
			eparams[i] = export_type_info(idx, &local_pkg, clean_abs, pti)
		}
		epkg.proc_params[project_index_own(idx, pname)] = eparams
	}
	for pname, pr in local_pkg.poly_typeid_rets {
		epkg.poly_typeid_rets[project_index_own(idx, pname)] = pr
	}
	for pname, idxs in local_pkg.proc_cstring_params {
		eidxs := make([]int, len(idxs))
		copy(eidxs, idxs)
		epkg.proc_cstring_params[project_index_own(idx, pname)] = eidxs
	}
	for pname, idxs in local_pkg.proc_any_params {
		eidxs := make([]int, len(idxs))
		copy(eidxs, idxs)
		epkg.proc_any_params[project_index_own(idx, pname)] = eidxs
	}
	for pname in local_pkg.generic_procs {
		epkg.generic_procs[project_index_own(idx, pname)] = true
	}
	for pname in local_pkg.diverging_procs {
		epkg.diverging_procs[project_index_own(idx, pname)] = true
	}
	for cname in local_pkg.string_consts {
		epkg.string_consts[project_index_own(idx, cname)] = true
	}
	for pname in local_pkg.optional_ok_procs {
		epkg.optional_ok_procs[project_index_own(idx, pname)] = true
	}
	for pname, va_idx in local_pkg.fmt_vararg_procs {
		epkg.fmt_vararg_procs[project_index_own(idx, pname)] = va_idx
	}
	epkg.renames_pkg_context = local_pkg.renames_pkg_context

	idx.packages_by_dir[clean_abs] = epkg
	if len(clean_rel) > 0 && clean_rel != "." {
		if len(coll_name) > 0 {
			ckey := project_index_own(idx, strings.concatenate({coll_name, ":", clean_rel}, context.temp_allocator))
			idx.packages_by_coll[ckey] = epkg
		} else {
			idx.packages_by_rel[clean_rel] = epkg
		}
	}
}

// Built-in Formula `formula:posix` struct field types used when resolving `auto_cast`.
@(private = "file")
symtab_lookup_builtin_posix_field :: proc(struct_name: string, field_name: string) -> (ti: Type_Info, ok: bool) {
	short := struct_name
	if dot := strings.last_index_byte(short, '.'); dot >= 0 {
		short = short[dot + 1:]
	}
	switch short {
	case "cmsghdr":
		switch field_name {
		case "cmsg_len":   return Type_Info{type_name = "uint", raw_type = "uint"}, true
		case "cmsg_level": return Type_Info{type_name = "i32", raw_type = "i32"}, true
		case "cmsg_type":  return Type_Info{type_name = "i32", raw_type = "i32"}, true
		}
	case "msghdr":
		switch field_name {
		case "msg_controllen": return Type_Info{type_name = "uint", raw_type = "uint"}, true
		case "msg_iovlen":     return Type_Info{type_name = "uint", raw_type = "uint"}, true
		case "msg_namelen":    return Type_Info{type_name = "u32", raw_type = "u32"}, true
		case "msg_flags":      return Type_Info{type_name = "i32", raw_type = "i32"}, true
		}
	case "sigaction_t":
		switch field_name {
		case "sa_handler":  return Type_Info{pkg_dir = BUILTIN_POSIX_PKG, type_name = "sa_handler", raw_type = "rawptr"}, true
		case "sa_restorer": return Type_Info{type_name = "rawptr", raw_type = "rawptr"}, true
		case "sa_flags":    return Type_Info{type_name = "i32", raw_type = "i32"}, true
		}
	case "iovec":
		switch field_name {
		case "iov_len": return Type_Info{type_name = "uint", raw_type = "uint"}, true
		}
	}
	return {}, false
}

symtab_resolve_alias :: proc(pkg: ^Package_Symtab, ti: Type_Info, ss: ^Scope_Stack = nil) -> Type_Info {
	if pkg == nil && ss == nil do return ti
	cur := ti
	orig_raw := ti.raw_type
	for _ in 0..<8 {
		if cur.kind != .Other || len(cur.type_name) == 0 do break
		target: Type_Info
		ok := false
		if len(cur.pkg_dir) > 0 {
			if pkg != nil && pkg.project != nil {
				if epkg, found := pkg.project.packages_by_dir[cur.pkg_dir]; found && epkg != nil {
					target, ok = epkg.type_aliases[cur.type_name]
				}
			}
		} else {
			if ss != nil {
				target, ok = scope_lookup_type_alias(ss, cur.type_name)
			}
			if !ok && pkg != nil {
				target, ok = pkg.type_aliases[cur.type_name]
			}
		}
		if ok {
			was_ptr := cur.is_ptr
			was_distinct := cur.is_distinct
			cur = target
			if was_ptr {
				cur.is_ptr = true
				cur.is_proc_type = false
			}
			if was_distinct {
				cur.is_distinct = true
			}
		} else {
			break
		}
	}
	if len(orig_raw) > 0 {
		cur.raw_type = orig_raw
	}
	return cur
}

symtab_lookup_struct_field :: proc(pkg: ^Package_Symtab, struct_name: string, field_name: string, pkg_dir := "", depth := 0, ss: ^Scope_Stack = nil) -> (ti: Type_Info, ok: bool) {
	if len(struct_name) == 0 || len(field_name) == 0 || depth > 6 {
		return {}, false
	}
	if pkg_dir == BUILTIN_POSIX_PKG {
		return symtab_lookup_builtin_posix_field(struct_name, field_name)
	}
	if pkg_dir == BUILTIN_OS_PKG || struct_name == "os.File_Info" {
		if (struct_name == "File_Info" || struct_name == "os.File_Info") && field_name == "type" {
			return Type_Info{kind = .Enum, pkg_dir = BUILTIN_OS_PKG, type_name = "File_Type", raw_type = "os.File_Type"}, true
		}
	}
	if pkg_dir == BUILTIN_MEM_PKG && struct_name == "Tracking_Allocator" {
		switch field_name {
		case "allocation_map":
			return Type_Info{kind = .Map, key_type = "rawptr", val_type = "int"}, true
		case "bad_free_array":
			return Type_Info{kind = .Dynamic_Array, elem_type = "rawptr"}, true
		}
	}
	if pkg_dir == BUILTIN_VULKAN_PKG {
		if struct_name == "PhysicalDeviceProperties" && field_name == "deviceType" {
			return Type_Info{kind = .Enum, pkg_dir = BUILTIN_VULKAN_PKG, type_name = "PhysicalDeviceType", raw_type = "vk.PhysicalDeviceType"}, true
		}
	}
	if len(pkg_dir) > 0 {
		if pkg != nil && pkg.project != nil {
			if epkg, found := pkg.project.packages_by_dir[pkg_dir]; found && epkg != nil {
				if si, sfound := epkg.structs[struct_name]; sfound {
					if fti, fok := si.fields[field_name]; fok {
						return symtab_resolve_alias(pkg, fti), true
					}
					for emb in si.using_types {
						if emb == struct_name do continue
						if fti, fok := symtab_lookup_struct_field(pkg, emb, field_name, pkg_dir, depth + 1, ss); fok {
							return fti, true
						}
					}
				}
			}
		}
		return {}, false
	}
	// Check local struct declarations (e.g. `Errors :: struct { bytes: [dynamic]u8 }` inside a proc) before package structs.
	if lsi, lok := scope_lookup_struct(ss, struct_name); lok && lsi != nil {
		if fti, fok := lsi.fields[field_name]; fok {
			return symtab_resolve_alias(pkg, fti, ss), true
		}
		for emb in lsi.using_types {
			if emb == struct_name do continue
			if fti, fok := symtab_lookup_struct_field(pkg, emb, field_name, "", depth + 1, ss); fok {
				return fti, true
			}
		}
	}
	if pkg != nil {
		if si, found := pkg.structs[struct_name]; found {
			if fti, fok := si.fields[field_name]; fok {
				return symtab_resolve_alias(pkg, fti, ss), true
			}
			for emb in si.using_types {
				if emb == struct_name do continue
				if fti, fok := symtab_lookup_struct_field(pkg, emb, field_name, "", depth + 1, ss); fok {
					return fti, true
				}
			}
		}
	}
	if strings.has_prefix(struct_name, "posix.") {
		return symtab_lookup_builtin_posix_field(struct_name, field_name)
	}
	if depth == 0 {
		if bfa, bf_ok := symtab_lookup_bit_field_access(pkg, ss, Type_Info{pkg_dir = pkg_dir, type_name = struct_name}, field_name); bf_ok {
			return bfa.member.field_type, true
		}
	}
	return {}, false
}

symtab_type_from_expr :: proc(pkg: ^Package_Symtab, src: string, expr: ^ast.Expr, ss: ^Scope_Stack = nil, file_imports: ^map[string]string = nil) -> Type_Info {
	if expr == nil do return {}
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return symtab_type_from_expr(pkg, src, e.expr, ss, file_imports)

	case ^ast.Pointer_Type:
		ti := symtab_type_from_expr(pkg, src, e.elem, ss, file_imports)
		ti.is_ptr = true
		ti.is_proc_type = false
		ti.raw_type = strings.trim_space(expr_src_slice(src, expr))
		return ti

	case ^ast.Multi_Pointer_Type:
		ti := symtab_type_from_expr(pkg, src, e.elem, ss, file_imports)
		ti.is_ptr = true
		ti.is_proc_type = false
		ti.elem_type = expr_src_slice(src, e.elem)
		ti.elem_expr = e.elem
		ti.origin_src = src
		ti.raw_type = strings.trim_space(expr_src_slice(src, expr))
		return ti

	case ^ast.Distinct_Type:
		ti := symtab_type_from_expr(pkg, src, e.type, ss, file_imports)
		ti.is_distinct = true
		return ti

	case ^ast.Helper_Type:
		return symtab_type_from_expr(pkg, src, e.type, ss, file_imports)

	case ^ast.Poly_Type:
		return symtab_type_from_expr(pkg, src, e.specialization, ss, file_imports)

	case ^ast.Proc_Type:
		return Type_Info{
			raw_type          = strings.trim_space(expr_src_slice(src, expr)),
			is_proc_type      = true,
			proc_is_generic   = e.generic,
			proc_cstring_mask = proc_cstring_param_mask(e),
			proc_any_mask     = proc_any_param_mask(e),
			proc_type         = e,
			origin_src        = src,
		}

	case ^ast.Dynamic_Array_Type:
		elem_pkg_dir := ""
		if e.elem != nil && file_imports != nil {
			inner := e.elem
			if pt, is_pt := inner.derived_expr.(^ast.Pointer_Type); is_pt && pt.elem != nil {
				inner = pt.elem
			}
			if se, is_se := inner.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
				if pid, is_pid := se.expr.derived_expr.(^ast.Ident); is_pid {
					elem_pkg_dir = file_imports^[pid.name]
				}
			}
		}
		return Type_Info{
			kind       = .Dynamic_Array,
			pkg_dir    = elem_pkg_dir,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			elem_type  = expr_src_slice(src, e.elem),
			elem_expr  = e.elem,
			origin_src = src,
		}

	case ^ast.Map_Type:
		return Type_Info{
			kind       = .Map,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			key_type   = expr_src_slice(src, e.key),
			val_type   = expr_src_slice(src, e.value),
			key_expr   = e.key,
			val_expr   = e.value,
			origin_src = src,
		}

	case ^ast.Array_Type:
		kind: Container_Kind = .Slice if e.len == nil else .Fixed_Array
		fixed_len := 0
		is_enum_indexed := false
		key_type := ""
		key_expr: ^ast.Expr = nil
		if e.len != nil {
			if n, nok := eval_simple_int(e.len); nok && n > 0 {
				fixed_len = n
			} else {
				len_ti := symtab_type_from_expr(pkg, src, e.len, ss, file_imports)
				if len_ti.kind == .Enum {
					is_enum_indexed = true
					key_type = strings.trim_space(expr_src_slice(src, e.len))
					key_expr = e.len
				}
			}
		}
		elem_pkg_dir := ""
		if e.elem != nil && file_imports != nil {
			inner := e.elem
			if pt, is_pt := inner.derived_expr.(^ast.Pointer_Type); is_pt && pt.elem != nil {
				inner = pt.elem
			}
			if se, is_se := inner.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
				if pid, is_pid := se.expr.derived_expr.(^ast.Ident); is_pid {
					elem_pkg_dir = file_imports^[pid.name]
				}
			}
		}
		return Type_Info{
			kind            = kind,
			is_enum_indexed = is_enum_indexed,
			pkg_dir         = elem_pkg_dir,
			raw_type        = strings.trim_space(expr_src_slice(src, expr)),
			elem_type       = expr_src_slice(src, e.elem),
			key_type        = key_type,
			fixed_len       = fixed_len,
			elem_expr       = e.elem,
			key_expr        = key_expr,
			origin_src      = src,
		}

	case ^ast.Struct_Type:
		return Type_Info{
			inline_struct = e,
			origin_src    = src,
		}

	case ^ast.Enum_Type:
		return Type_Info{
			kind       = .Enum,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			origin_src = src,
		}

	case ^ast.Union_Type:
		return Type_Info{
			kind       = .Union,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			origin_src = src,
		}

	case ^ast.Bit_Field_Type:
		return Type_Info{
			kind       = .Bit_Field,
			raw_type   = strings.trim_space(expr_src_slice(src, e.backing_type)) if e.backing_type != nil else "",
			origin_src = src,
		}

	case ^ast.Bit_Set_Type:
		under := ""
		if e.underlying != nil {
			under = strings.trim_space(expr_src_slice(src, e.underlying))
		}
		bs_elem := ""
		if e.elem != nil {
			bs_elem = strings.trim_space(expr_src_slice(src, e.elem))
		}
		return Type_Info{
			kind       = .Bit_Set,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			elem_type  = under,
			key_type   = bs_elem,
			pkg_dir    = pkg.pkg_dir if pkg != nil else "",
			origin_src = src,
		}

	case ^ast.Typeid_Type:
		return Type_Info{
			type_name  = "typeid",
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			origin_src = src,
		}

	case ^ast.Ident:
		if e.name == "string" {
			return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
		}
		if e.name == "Source_Place" {
			return Type_Info{kind = .Source_Place, type_name = "Source_Place", raw_type = "Source_Place"}
		}
		ti := Type_Info{type_name = e.name, raw_type = e.name}
		return symtab_resolve_alias(pkg, ti, ss)

	case ^ast.Selector_Expr:
		raw := strings.trim_space(expr_src_slice(src, expr))
		if e.field != nil {
			pkg_name := ""
			if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg {
				pkg_name = pkg_id.name
			}
			target_dir := ""
			if file_imports != nil && len(pkg_name) > 0 {
				target_dir = file_imports^[pkg_name]
			}
			is_json_pkg := target_dir == BUILTIN_JSON_PKG || strings.contains(pkg_name, "json")

			switch e.field.name {
			case "Allocator":
				return Type_Info{type_name = "Allocator", raw_type = "Allocator"}
			case "Allocator_Mode":
				return Type_Info{kind = .Enum, type_name = "Allocator_Mode", raw_type = raw}
			case "Allocator_Error":
				return Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = raw}
			case "Logger":
				return Type_Info{type_name = "Logger", raw_type = "Logger"}
			case "Context":
				if target_dir == BUILTIN_RUNTIME_PKG {
					return Type_Info{type_name = "Context", raw_type = "Context"}
				}
			case "Dynamic_Arena":
				if target_dir == BUILTIN_MEM_PKG {
					return Type_Info{pkg_dir = BUILTIN_MEM_PKG, type_name = "Dynamic_Arena", raw_type = raw}
				}
			case "Type_Info":
				if target_dir == BUILTIN_RUNTIME_PKG || target_dir == BUILTIN_REFLECT_PKG {
					return Type_Info{pkg_dir = BUILTIN_REFLECT_PKG, type_name = "Type_Info", raw_type = raw}
				}
			case "Logger_Level":
				return Type_Info{kind = .Enum, type_name = "log.Level", raw_type = raw}
			case "Builder", "Allocator_Builder":
				return Type_Info{type_name = "strings.Builder", raw_type = raw}
			case "Source_Code_Location", "Source_Place":
				return Type_Info{kind = .Source_Place, type_name = "Source_Place", raw_type = "Source_Place"}
			case "Tick":
				return Type_Info{kind = .Tick, type_name = "Tick", raw_type = raw}
			case "RW_Mutex":
				return Type_Info{kind = .RW_Mutex, type_name = "RW_Mutex", raw_type = raw}
			case "Object":
				return Type_Info{kind = .Json_Object, type_name = "json.Object", raw_type = raw}
			case "Array":
				if is_json_pkg {
					return Type_Info{kind = .Json_Array, type_name = "json.Array", raw_type = raw}
				}
			case "Value":
				if is_json_pkg {
					return Type_Info{kind = .Union, type_name = "json.Value", raw_type = raw}
				}
			case "Image":
				if target_dir == BUILTIN_IMAGE_PKG || target_dir == BUILTIN_IMAGE_PNG_PKG ||
				   target_dir == BUILTIN_IMAGE_BMP_PKG || target_dir == BUILTIN_IMAGE_JPEG_PKG {
					return Type_Info{pkg_dir = BUILTIN_IMAGE_PKG, type_name = "Image", raw_type = raw}
				}
			case "Arena":
				if target_dir == BUILTIN_VIRTUAL_PKG {
					return Type_Info{pkg_dir = BUILTIN_VIRTUAL_PKG, type_name = "Arena", raw_type = raw}
				}
			case "Image_Error":
				if target_dir == BUILTIN_IMAGE_PKG || target_dir == BUILTIN_IMAGE_PNG_PKG ||
				   target_dir == BUILTIN_IMAGE_BMP_PKG || target_dir == BUILTIN_IMAGE_JPEG_PKG {
					return Type_Info{kind = .Enum, type_name = "image.Image_Error", raw_type = raw}
				}
			case "Parse_Error", "Error":
				if is_json_pkg {
					return Type_Info{kind = .Json_Parse_Error, type_name = "json.Parse_Error", raw_type = raw}
				}
				if target_dir == BUILTIN_BASE64_PKG {
					return Type_Info{kind = .Enum, type_name = "Encoding_Error", raw_type = raw}
				}
				if target_dir == BUILTIN_OS_PKG {
					return Type_Info{kind = .Enum, type_name = "os.Error", raw_type = raw}
				}
				if target_dir == BUILTIN_IO_PKG {
					return Type_Info{kind = .Enum, type_name = "io.Error", raw_type = raw}
				}
				if target_dir == BUILTIN_IMAGE_PKG || target_dir == BUILTIN_IMAGE_PNG_PKG ||
				   target_dir == BUILTIN_IMAGE_BMP_PKG || target_dir == BUILTIN_IMAGE_JPEG_PKG {
					return Type_Info{kind = .Enum, type_name = "image.Image_Error", raw_type = raw}
				}
			case "Raw_Dynamic_Array":
				if target_dir == BUILTIN_RUNTIME_PKG {
					return Type_Info{pkg_dir = BUILTIN_RUNTIME_PKG, type_name = "Raw_Dynamic_Array", raw_type = raw}
				}
			case "Encoding_Error":
				return Type_Info{kind = .Enum, type_name = "Encoding_Error", raw_type = raw}
			case "Process":
				if target_dir == BUILTIN_OS_PKG {
					return Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "Process", raw_type = raw}
				}
			case "File":
				if target_dir == BUILTIN_OS_PKG {
					return Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "File", raw_type = raw}
				}
			case "File_Info":
				if target_dir == BUILTIN_OS_PKG {
					return Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "File_Info", raw_type = raw}
				}
			case "File_Type":
				if target_dir == BUILTIN_OS_PKG {
					return Type_Info{kind = .Enum, pkg_dir = BUILTIN_OS_PKG, type_name = "File_Type", raw_type = raw}
				}
			case "Duration":
				if target_dir == BUILTIN_TIME_PKG {
					return Type_Info{pkg_dir = BUILTIN_TIME_PKG, type_name = "Duration", raw_type = raw}
				}
			case "TCP_Socket":
				if target_dir == BUILTIN_NET_PKG {
					return Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "TCP_Socket", raw_type = raw}
				}
			case "Endpoint":
				if target_dir == BUILTIN_NET_PKG {
					return Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "Endpoint", raw_type = raw}
				}
			case "Network_Error", "Dial_Error", "Bind_Error", "Listen_Error", "Accept_Error",
			     "TCP_Recv_Error", "TCP_Send_Error", "Shutdown_Error", "Set_Option_Error", "Socket_Error":
				if target_dir == BUILTIN_NET_PKG {
					return Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = raw}
				}
			case "Tracking_Allocator":
				if target_dir == BUILTIN_MEM_PKG {
					return Type_Info{pkg_dir = BUILTIN_MEM_PKG, type_name = "Tracking_Allocator", raw_type = raw}
				}
			case "Odin_OS_Type", "Odin_Arch_Type", "Odin_Endian_Type":
				return Type_Info{kind = .Enum, raw_type = raw}
			}

			if len(target_dir) > 0 {
				if target_dir == BUILTIN_POSIX_PKG {
					return Type_Info{pkg_dir = BUILTIN_POSIX_PKG, type_name = e.field.name, raw_type = raw}
				}
				if target_dir == BUILTIN_LINUX_PKG {
					return Type_Info{pkg_dir = BUILTIN_LINUX_PKG, type_name = e.field.name, raw_type = raw}
				}
				if target_dir == BUILTIN_VULKAN_PKG {
					switch e.field.name {
					case "Result", "Format", "PhysicalDeviceType", "ColorSpaceKHR", "PresentModeKHR",
					     "SharingMode", "ImageLayout", "StructureType", "DescriptorType",
					     "BlendFactor", "BlendOp", "CompareOp", "Filter", "SamplerAddressMode",
					     "PrimitiveTopology", "PolygonMode", "FrontFace", "SampleCountFlagBits":
						return Type_Info{kind = .Enum, pkg_dir = BUILTIN_VULKAN_PKG, type_name = e.field.name, raw_type = raw}
					}
					if strings.has_suffix(e.field.name, "Flags") || strings.has_suffix(e.field.name, "FlagsEXT") ||
					   strings.has_suffix(e.field.name, "FlagsKHR") || strings.has_suffix(e.field.name, "Flags2") {
						return Type_Info{kind = .Bit_Set, pkg_dir = BUILTIN_VULKAN_PKG, type_name = e.field.name, raw_type = raw}
					}
					return Type_Info{pkg_dir = BUILTIN_VULKAN_PKG, type_name = e.field.name, raw_type = raw}
				}
				if target_dir != BUILTIN_JSON_PKG && target_dir != BUILTIN_BUILTIN_PKG &&
				   target_dir != BUILTIN_OS_PKG && target_dir != BUILTIN_BASE64_PKG &&
				   target_dir != BUILTIN_DIFF_PKG && target_dir != BUILTIN_NET_PKG &&
				   target_dir != BUILTIN_IO_PKG && target_dir != BUILTIN_FMT_PKG &&
				   target_dir != BUILTIN_SYNC_PKG && target_dir != BUILTIN_TIME_PKG {
					ti := Type_Info{pkg_dir = target_dir, type_name = e.field.name, raw_type = raw}
					return symtab_resolve_alias(pkg, ti, ss)
				}
			} else if pkg_name == "posix" {
				return Type_Info{pkg_dir = BUILTIN_POSIX_PKG, type_name = e.field.name, raw_type = raw}
			} else if pkg_name == "linux" {
				return Type_Info{pkg_dir = BUILTIN_LINUX_PKG, type_name = e.field.name, raw_type = raw}
			}
		}
		return Type_Info{raw_type = raw}

	case ^ast.Call_Expr:
		// Polymorphic type instantiation like `My_Struct(T)` or `queue.Queue(T)`.
		if id, ok := e.expr.derived_expr.(^ast.Ident); ok {
			ti := Type_Info{type_name = id.name, raw_type = strings.trim_space(expr_src_slice(src, expr))}
			return symtab_resolve_alias(pkg, ti, ss)
		}
		if se, ok := e.expr.derived_expr.(^ast.Selector_Expr); ok && se.field != nil {
			ti := symtab_type_from_expr(pkg, src, se, ss, file_imports)
			ti.raw_type = strings.trim_space(expr_src_slice(src, expr))
			return ti
		}
	}
	return {}
}

// Extracts the element Type_Info of a Dynamic_Array, Slice, or Fixed_Array.
symtab_elem_type :: proc(pkg: ^Package_Symtab, ti: Type_Info, file_imports: ^map[string]string = nil) -> Type_Info {
	if ti.elem_expr != nil {
		return symtab_type_from_expr(pkg, ti.origin_src, ti.elem_expr, nil, file_imports)
	}
	// Cross-package AST-free fallback: reconstruct element Type_Info from `elem_type` and `pkg_dir`.
	elem := strings.trim_space(ti.elem_type)
	if len(elem) == 0 do return {}
	is_ptr := false
	if strings.has_prefix(elem, "^") && !strings.has_prefix(elem, "[^]") {
		is_ptr = true
		elem = strings.trim_space(elem[1:])
	}
	if elem == "string" {
		return Type_Info{kind = .String, is_ptr = is_ptr, type_name = "string", raw_type = ti.elem_type}
	}
	if elem == "f16" {
		return Type_Info{is_ptr = is_ptr, type_name = "f16", raw_type = ti.elem_type}
	}
	if elem == "cstring" {
		return Type_Info{is_ptr = is_ptr, type_name = "cstring", raw_type = ti.elem_type}
	}
	if strings.has_prefix(elem, "[") {
		if close_b := strings.index_byte(elem, ']'); close_b > 1 {
			len_str := strings.trim_space(elem[1:close_b])
			if flen, fok := strconv.parse_int(len_str); fok && flen > 0 {
				return Type_Info{
					kind      = .Fixed_Array,
					is_ptr    = is_ptr,
					pkg_dir   = ti.pkg_dir,
					elem_type = strings.trim_space(elem[close_b + 1:]),
					fixed_len = flen,
					raw_type  = ti.elem_type,
				}
			}
		}
	}
	if strings.has_prefix(elem, "[dynamic]") {
		return Type_Info{
			kind      = .Dynamic_Array,
			is_ptr    = is_ptr,
			pkg_dir   = ti.pkg_dir,
			elem_type = strings.trim_space(elem[len("[dynamic]"):]),
			raw_type  = ti.elem_type,
		}
	}
	if strings.has_prefix(elem, "[]") {
		return Type_Info{
			kind      = .Slice,
			is_ptr    = is_ptr,
			pkg_dir   = ti.pkg_dir,
			elem_type = strings.trim_space(elem[2:]),
			raw_type  = ti.elem_type,
		}
	}
	if dot := strings.index_byte(elem, '.'); dot > 0 {
		mod_alias := strings.trim_space(elem[:dot])
		tname := strings.trim_space(elem[dot + 1:])
		if file_imports != nil {
			if tdir, ok := file_imports^[mod_alias]; ok && len(tdir) > 0 {
				eti := Type_Info{pkg_dir = tdir, type_name = tname, is_ptr = is_ptr, raw_type = ti.elem_type}
				return symtab_resolve_alias(pkg, eti)
			}
		}
		if len(ti.pkg_dir) > 0 {
			eti := Type_Info{pkg_dir = ti.pkg_dir, type_name = tname, is_ptr = is_ptr, raw_type = ti.elem_type}
			return symtab_resolve_alias(pkg, eti)
		}
	}
	if len(ti.pkg_dir) > 0 {
		if ti.pkg_dir == BUILTIN_POSIX_PKG || ti.pkg_dir == BUILTIN_LINUX_PKG {
			return Type_Info{pkg_dir = ti.pkg_dir, type_name = elem, is_ptr = is_ptr, raw_type = ti.elem_type}
		}
		if pkg != nil && pkg.project != nil {
			if epkg, found := pkg.project.packages_by_dir[ti.pkg_dir]; found && epkg != nil {
				if elem in epkg.structs || elem in epkg.type_aliases {
					eti := Type_Info{pkg_dir = ti.pkg_dir, type_name = elem, is_ptr = is_ptr, raw_type = ti.elem_type}
					return symtab_resolve_alias(pkg, eti)
				}
			}
		}
	} else if pkg != nil {
		if elem in pkg.structs || elem in pkg.type_aliases {
			eti := Type_Info{type_name = elem, is_ptr = is_ptr, raw_type = ti.elem_type}
			return symtab_resolve_alias(pkg, eti)
		}
	}
	return {}
}

// Extracts the key and value Type_Info of a Map.
symtab_map_kv_types :: proc(pkg: ^Package_Symtab, ti: Type_Info, file_imports: ^map[string]string = nil) -> (key_ti, val_ti: Type_Info) {
	if ti.key_expr != nil {
		key_ti = symtab_type_from_expr(pkg, ti.origin_src, ti.key_expr)
	} else if len(ti.key_type) > 0 {
		key_ti = symtab_elem_type(pkg, Type_Info{elem_type = ti.key_type, pkg_dir = ti.pkg_dir}, file_imports)
		if !type_info_is_known(key_ti) {
			key_ti = Type_Info{type_name = ti.key_type, raw_type = ti.key_type, pkg_dir = ti.pkg_dir}
		}
	}
	if ti.val_expr != nil {
		val_ti = symtab_type_from_expr(pkg, ti.origin_src, ti.val_expr)
	} else if len(ti.val_type) > 0 {
		val_ti = symtab_elem_type(pkg, Type_Info{elem_type = ti.val_type, pkg_dir = ti.pkg_dir}, file_imports)
		if !type_info_is_known(val_ti) {
			val_ti = Type_Info{type_name = ti.val_type, raw_type = ti.val_type, pkg_dir = ti.pkg_dir}
		}
	}
	return key_ti, val_ti
}

@(private = "file")
is_known_string_returning_call :: proc(pkg_expr: ^ast.Expr, field_name: string) -> bool {
	if id, ok := pkg_expr.derived_expr.(^ast.Ident); ok && id.name == "slice" {
		return false
	}
	switch field_name {
	case "clone", "clone_or_empty", "to_string", "allocator_builder_to_string",
	     "concatenate", "to_lower", "to_upper", "trim", "trim_space",
	     "trim_prefix", "trim_suffix", "trim_left", "trim_right",
	     "trim_left_space", "trim_right_space", "repeat", "replace", "replace_all",
	     "scrub", "aprintf", "tprintf", "tprintfln", "aprint", "tprint", "aprintln", "tprintln",
	     "sbprintf", "sbprintfln", "bprintf", "runes_to_string", "rune_to_string", "itoa", "ftoa":
		return true
	}
	if id, ok := pkg_expr.derived_expr.(^ast.Ident); ok {
		switch id.name {
		case "filepath", "path":
			switch field_name {
			case "join", "clean", "dir", "base", "ext", "rel", "abs", "short_stem", "stem":
				return true
			}
		case "strings", "str":
			switch field_name {
			case "join", "cut", "substr", "substring":
				return true
			}
		}
	}
	return false
}

symtab_infer_expr :: proc(
	pkg: ^Package_Symtab,
	ss: ^Scope_Stack,
	src: string,
	expr: ^ast.Expr,
	file_globals: ^map[string]Type_Info = nil,
	file_imports: ^map[string]string = nil,
) -> Type_Info {
	if expr == nil do return {}
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)

	case ^ast.Basic_Lit:
		if e.tok.kind == .String {
			return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
		}
		return {}

	case ^ast.Basic_Directive:
		if e.name == "caller_location" || e.name == "location" {
			return Type_Info{kind = .Source_Place, type_name = "Source_Place", raw_type = "Source_Place"}
		}
		return {}

	case ^ast.Implicit:
		if e.tok.kind == .Context || e.tok.text == "context" {
			return Type_Info{type_name = "Context", raw_type = "Context"}
		}
		return {}

	case ^ast.Ident:
		if ti, ok := scope_lookup(ss, e.name); ok {
			return symtab_resolve_alias(pkg, ti, ss)
		}
		if file_globals != nil {
			if ti, ok := file_globals^[e.name]; ok {
				return symtab_resolve_alias(pkg, ti, ss)
			}
		}
		if pkg != nil {
			if ti, ok := pkg.globals[e.name]; ok {
				return symtab_resolve_alias(pkg, ti, ss)
			}
		}
		if e.name == "ODIN_OS" || e.name == "ODIN_ARCH" || e.name == "ODIN_ENDIAN" {
			return Type_Info{kind = .Enum, raw_type = e.name}
		}
		if e.name == "ODIN_VERSION" || e.name == "ODIN_COMPILER" {
			return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
		}
		return {}

	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
			ti.is_ptr = true
			ti.is_proc_type = false
			ti.raw_type = ""
			return ti
		}
		if e.op.kind == .Add || e.op.kind == .Sub || e.op.kind == .Xor {
			ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
			if ti.kind == .Fixed_Array && ti.fixed_len > 0 {
				return ti
			}
		}
		return {}

	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Add, .Sub, .Mul, .Quo, .Mod, .Mod_Mod, .And, .Or, .Xor, .And_Not, .Shl, .Shr:
			lt := symtab_infer_expr(pkg, ss, src, e.left, file_globals, file_imports)
			if lt.kind == .Fixed_Array && lt.fixed_len > 0 {
				return lt
			}
			rt := symtab_infer_expr(pkg, ss, src, e.right, file_globals, file_imports)
			if rt.kind == .Fixed_Array && rt.fixed_len > 0 {
				return rt
			}
			if lt.pkg_dir == BUILTIN_TIME_PKG && lt.type_name == "Duration" {
				return lt
			}
			if rt.pkg_dir == BUILTIN_TIME_PKG && rt.type_name == "Duration" {
				return rt
			}
			if e.op.kind == .Add && (lt.kind == .String || rt.kind == .String) {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
		}
		return {}

	case ^ast.Deref_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
		ti.is_ptr = false
		if strings.has_prefix(ti.raw_type, "^") && !strings.has_prefix(ti.raw_type, "[^]") {
			ti.raw_type = strings.trim_space(ti.raw_type[1:])
			if strings.has_prefix(ti.raw_type, "proc ") || strings.has_prefix(ti.raw_type, "proc(") || strings.has_prefix(ti.raw_type, "proc\"") {
				ti.is_proc_type = true
			} else if len(ti.type_name) > 0 {
				resolved := symtab_resolve_alias(pkg, Type_Info{pkg_dir = ti.pkg_dir, type_name = ti.type_name}, ss)
				ti.is_proc_type = resolved.is_proc_type
			}
		} else {
			ti.raw_type = ""
		}
		return ti

	case ^ast.Selector_Expr:
		if is_context_expr(e.expr) && e.field != nil {
			if e.field.name == "allocator" || e.field.name == "temp_allocator" {
				return Type_Info{type_name = "Allocator", raw_type = "Allocator"}
			}
		}
		if e.field != nil && file_imports != nil {
			if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(ss, pkg_id.name) {
				if target_dir, has_dir := file_imports^[pkg_id.name]; has_dir {
					if target_dir == BUILTIN_OS_PKG && (e.field.name == "stdin" || e.field.name == "stdout" || e.field.name == "stderr") {
						return Type_Info{is_ptr = true, pkg_dir = BUILTIN_OS_PKG, type_name = "File", raw_type = "^os.File"}
					}
					if target_dir == BUILTIN_TIME_PKG {
						switch e.field.name {
						case "Nanosecond", "Microsecond", "Millisecond", "Second", "Minute", "Hour":
							return Type_Info{pkg_dir = BUILTIN_TIME_PKG, type_name = "Duration", raw_type = "time.Duration"}
						}
					}
					if pkg != nil && pkg.project != nil {
						if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if gti, gok := epkg.globals[e.field.name]; gok {
								return symtab_resolve_alias(pkg, gti, ss)
							}
						}
					}
				}
			}
		}
		if e.field != nil {
			if enum_id, is_eid := e.expr.derived_expr.(^ast.Ident); is_eid && !scope_has_local(ss, enum_id.name) && pkg != nil {
				if ati, aok := pkg.type_aliases[enum_id.name]; aok {
					resolved := symtab_resolve_alias(pkg, ati, ss)
					if resolved.kind == .Enum {
						resolved.raw_type = enum_id.name
						return resolved
					}
				}
			}
			// Cross-package enum literal `pkg.Enum.Variant` (e.g. `config.Unit.None`).
			if inner_se, is_ise := e.expr.derived_expr.(^ast.Selector_Expr); is_ise && inner_se.field != nil && file_imports != nil && pkg != nil && pkg.project != nil {
				if pkg_id, is_pid := inner_se.expr.derived_expr.(^ast.Ident); is_pid && !scope_has_local(ss, pkg_id.name) {
					if target_dir, has_dir := file_imports^[pkg_id.name]; has_dir {
						if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if _, is_enum := epkg.enums[inner_se.field.name]; is_enum {
								raw := strings.trim_space(expr_src_slice(src, e.expr))
								return Type_Info{kind = .Enum, pkg_dir = target_dir, type_name = inner_se.field.name, raw_type = raw}
							}
							if ati, aok := epkg.type_aliases[inner_se.field.name]; aok {
								resolved := symtab_resolve_alias(pkg, ati, ss)
								if resolved.kind == .Enum {
									resolved.raw_type = strings.trim_space(expr_src_slice(src, e.expr))
									return resolved
								}
							}
						}
					}
				}
			}
		}
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
		if e.field != nil {
			if base_ti.kind == .Source_Place && (e.field.name == "file_path" || e.field.name == "file" || e.field.name == "procedure") {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
			if e.field.name == "id" && (base_ti.type_name == "any" || (base_ti.pkg_dir == BUILTIN_REFLECT_PKG && base_ti.type_name == "Type_Info")) {
				return Type_Info{type_name = "typeid", raw_type = "typeid"}
			}
			if base_ti.kind == .Fixed_Array && base_ti.fixed_len > 0 && len(e.field.name) >= 2 && len(e.field.name) <= 4 {
				if _, sw_len, is_sw := parse_multi_swizzle(e.field.name, base_ti.fixed_len); is_sw {
					return Type_Info{
						kind       = .Fixed_Array,
						pkg_dir    = base_ti.pkg_dir,
						elem_type  = base_ti.elem_type,
						fixed_len  = sw_len,
						elem_expr  = base_ti.elem_expr,
						origin_src = base_ti.origin_src,
					}
				}
			}
			if base_ti.kind == .Bit_Field {
				if bfa, bf_ok := symtab_lookup_bit_field_access(pkg, ss, base_ti, e.field.name); bf_ok {
					return bfa.member.field_type
				}
			}
			if base_ti.inline_struct != nil && base_ti.inline_struct.fields != nil {
				st_src := base_ti.origin_src if len(base_ti.origin_src) > 0 else src
				for field in base_ti.inline_struct.fields.list {
					if field == nil || field.type == nil do continue
					for name_expr in field.names {
						if fid, fok := name_expr.derived_expr.(^ast.Ident); fok && fid.name == e.field.name {
							return symtab_type_from_expr(pkg, st_src, field.type, ss, file_imports)
						}
					}
				}
			}
			if len(base_ti.type_name) > 0 {
				if si, sok := symtab_lookup_struct_info(pkg, ss, base_ti.type_name, base_ti.pkg_dir); sok && si != nil {
					if bfi, bok := si.bit_fields[e.field.name]; bok {
						return Type_Info{
							kind      = .Bit_Field,
							pkg_dir   = base_ti.pkg_dir,
							type_name = base_ti.type_name,
							elem_type = e.field.name,
							raw_type  = bfi.backing_type,
						}
					}
				}
				if fti, ok := symtab_lookup_struct_field(pkg, base_ti.type_name, e.field.name, base_ti.pkg_dir, 0, ss); ok {
					return fti
				}
			}
		}
		return {}

	case ^ast.Index_Expr:
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
		switch base_ti.kind {
		case .Dynamic_Array, .Slice, .Fixed_Array:
			return symtab_elem_type(pkg, base_ti, file_imports)
		case .Map:
			_, val_ti := symtab_map_kv_types(pkg, base_ti)
			return val_ti
		case .Json_Object, .Json_Array:
			return Type_Info{kind = .Union, type_name = "json.Value", raw_type = "json.Value"}
		case .Other:
			if base_ti.is_ptr && (base_ti.elem_expr != nil || len(base_ti.elem_type) > 0) {
				return symtab_elem_type(pkg, base_ti, file_imports)
			}
			return {}
		case .String, .Source_Place, .Tick, .RW_Mutex, .Json_Parse_Error, .Enum, .Bool_Ok, .Bit_Set, .Union, .Bit_Field:
			return {}
		}

	case ^ast.Slice_Expr:
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
		if base_ti.kind == .String {
			return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
		}
		if base_ti.elem_expr != nil || len(base_ti.elem_type) > 0 {
			return Type_Info{
				kind       = .Slice,
				pkg_dir    = base_ti.pkg_dir,
				elem_type  = base_ti.elem_type,
				elem_expr  = base_ti.elem_expr,
				origin_src = base_ti.origin_src,
			}
		}
		return Type_Info{kind = .Slice}

	case ^ast.Comp_Lit:
		if e.type != nil {
			ti := symtab_type_from_expr(pkg, src, e.type, ss, file_imports)
			if ti.kind == .Fixed_Array && ti.fixed_len == 0 {
				if arr, is_arr := e.type.derived_expr.(^ast.Array_Type); is_arr && arr.len != nil {
					if u, is_u := arr.len.derived_expr.(^ast.Unary_Expr); is_u && u.op.kind == .Question {
						if exact_len, ok := compute_inferred_array_len(e.elems); ok && exact_len > 0 {
							ti.fixed_len = exact_len
						}
					}
				}
			}
			return ti
		}
		return {}

	case ^ast.Proc_Lit:
		if e.type != nil {
			return Type_Info{
				raw_type          = strings.trim_space(expr_src_slice(src, e.type)),
				is_proc_type      = true,
				proc_is_generic   = e.type.generic,
				proc_cstring_mask = proc_cstring_param_mask(e.type),
				proc_any_mask     = proc_any_param_mask(e.type),
				proc_type         = e.type,
				origin_src        = src,
			}
		}
		return {}

	case ^ast.Type_Cast:
		return symtab_type_from_expr(pkg, src, e.type, ss, file_imports)

	case ^ast.Type_Assertion:
		return symtab_type_from_expr(pkg, src, e.type, ss, file_imports)

	case ^ast.Ternary_If_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.x, file_globals, file_imports)
		if type_info_is_known(ti) {
			return ti
		}
		return symtab_infer_expr(pkg, ss, src, e.y, file_globals, file_imports)

	case ^ast.Ternary_When_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.x, file_globals, file_imports)
		if type_info_is_known(ti) {
			return ti
		}
		return symtab_infer_expr(pkg, ss, src, e.y, file_globals, file_imports)

	case ^ast.Or_Else_Expr:
		return symtab_infer_expr(pkg, ss, src, e.x, file_globals, file_imports)

	case ^ast.Or_Return_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)

	case ^ast.Or_Branch_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)

	case ^ast.Call_Expr:
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "location" {
			return Type_Info{kind = .Source_Place, type_name = "Source_Place", raw_type = "Source_Place"}
		}
		if id, ok := e.expr.derived_expr.(^ast.Ident); ok {
			if id.name == "string" {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
			if id.name == "rawptr" {
				return Type_Info{type_name = "rawptr", raw_type = "rawptr"}
			}
			if id.name == "type_info_of" {
				return Type_Info{is_ptr = true, pkg_dir = BUILTIN_REFLECT_PKG, type_name = "Type_Info", raw_type = "^reflect.Type_Info"}
			}
			if id.name == "reserve" || id.name == "reserve_soa" {
				return Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
			}
			if (id.name == "make" || id.name == "make_soa") && len(e.args) >= 1 {
				return symtab_type_from_expr(pkg, src, e.args[0], ss, file_imports)
			}
			if id.name == "new" && len(e.args) >= 1 {
				ti := symtab_type_from_expr(pkg, src, e.args[0], ss, file_imports)
				ti.is_ptr = true
				ti.is_proc_type = false
				ti.raw_type = ""
				return ti
			}
			if id.name == "new_clone" && len(e.args) >= 1 {
				ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
				ti.is_ptr = true
				ti.is_proc_type = false
				ti.raw_type = ""
				return ti
			}
			if (id.name == "pop" || id.name == "pop_safe" || id.name == "pop_soa" || id.name == "pop_safe_soa") && len(e.args) == 1 {
				arr_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
				if arr_ti.kind == .Dynamic_Array {
					return symtab_elem_type(pkg, arr_ti, file_imports)
				}
			}
			if pkg != nil {
				if pr, prok := pkg.poly_typeid_rets[id.name]; prok && pr.param_idx >= 0 && pr.param_idx < len(e.args) {
					arg_expr := e.args[pr.param_idx]
					if fv, is_fv := arg_expr.derived_expr.(^ast.Field_Value); is_fv {
						arg_expr = fv.value
					}
					ti := symtab_type_from_expr(pkg, src, arg_expr, ss, file_imports)
					if pr.is_ptr {
						ti.is_ptr = true
						ti.is_proc_type = false
						ti.raw_type = ""
					}
					return ti
				}
				if rets, rok := pkg.proc_returns[id.name]; rok && len(rets) > 0 {
					return symtab_resolve_alias(pkg, rets[0], ss)
				}
				if _, sok := pkg.structs[id.name]; sok {
					return Type_Info{type_name = id.name, raw_type = id.name}
				}
				if _, aok := pkg.type_aliases[id.name]; aok {
					return symtab_resolve_alias(pkg, Type_Info{type_name = id.name, raw_type = id.name}, ss)
				}
			}
		} else if pe, pok := e.expr.derived_expr.(^ast.Paren_Expr); pok {
			// Parenthesized pointer/type conversion such as `(^Log)(data)` or `(^posix.cmsghdr)(&control[0])`.
			return symtab_type_from_expr(pkg, src, pe.expr, ss, file_imports)
		} else if se, sok := e.expr.derived_expr.(^ast.Selector_Expr); sok && se.field != nil {
			if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(ss, pkg_id.name) {
				target_dir := file_imports^[pkg_id.name] if file_imports != nil else ""
				if target_dir == BUILTIN_BUILTIN_PKG {
					switch se.field.name {
					case "string":
						return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
					case "make", "make_soa":
						if len(e.args) >= 1 do return symtab_type_from_expr(pkg, src, e.args[0], ss, file_imports)
					case "new":
						if len(e.args) >= 1 {
							ti := symtab_type_from_expr(pkg, src, e.args[0], ss, file_imports)
							ti.is_ptr = true
							ti.is_proc_type = false
							ti.raw_type = ""
							return ti
						}
					case "new_clone":
						if len(e.args) >= 1 {
							ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
							ti.is_ptr = true
							ti.is_proc_type = false
							ti.raw_type = ""
							return ti
						}
					case "pop", "pop_safe", "pop_soa", "pop_safe_soa":
						if len(e.args) == 1 {
							arr_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
							if arr_ti.kind == .Dynamic_Array {
								return symtab_elem_type(pkg, arr_ti, file_imports)
							}
						}
					}
				}
				if target_dir == BUILTIN_OS_PKG {
					switch se.field.name {
					case "write_entire_file", "remove_all",
					     "set_env", "unset_env":
						return Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
					case "close", "sync", "flush", "chmod", "symlink", "link", "truncate", "change_times",
					     "process_kill", "process_close", "chdir", "change_directory", "set_working_directory", "remove",
					     "make_directory", "make_directory_all", "rename", "copy_file", "copy_directory_all":
						return Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
					}
				}
				if target_dir == BUILTIN_TIME_PKG {
					switch se.field.name {
					case "tick_since", "tick_diff", "diff", "since":
						return Type_Info{pkg_dir = BUILTIN_TIME_PKG, type_name = "Duration", raw_type = "time.Duration"}
					}
				}
				if target_dir == BUILTIN_LINUX_PKG {
					switch se.field.name {
					case "getrlimit", "setrlimit":
						return Type_Info{kind = .Enum, pkg_dir = BUILTIN_LINUX_PKG, type_name = "Errno", raw_type = "linux.Errno"}
					}
				}
				if target_dir == BUILTIN_VIRTUAL_PKG {
					switch se.field.name {
					case "commit", "decommit", "protect":
						return Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
					case "arena_init_growing", "arena_init_static", "arena_init_buffer":
						return Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
					}
				}
				if (target_dir == BUILTIN_IMAGE_PKG || target_dir == BUILTIN_IMAGE_PNG_PKG ||
				    target_dir == BUILTIN_IMAGE_BMP_PKG || target_dir == BUILTIN_IMAGE_JPEG_PKG) &&
				   se.field.name == "save_to_buffer" {
					return Type_Info{kind = .Enum, type_name = "image.Image_Error", raw_type = "image.Image_Error"}
				}
				if target_dir == BUILTIN_REFLECT_PKG {
					switch se.field.name {
					case "type_info_of", "type_info_base":
						return Type_Info{is_ptr = true, pkg_dir = BUILTIN_REFLECT_PKG, type_name = "Type_Info", raw_type = "^reflect.Type_Info"}
					case "enum_field_names":
						return Type_Info{kind = .Slice, elem_type = "string", raw_type = "[]string"}
					case "enum_field_values":
						return Type_Info{kind = .Slice, elem_type = "reflect.Type_Info_Enum_Value", raw_type = "[]reflect.Type_Info_Enum_Value"}
					case "struct_field_count":
						return Type_Info{type_name = "int", raw_type = "int"}
					case "struct_field_at":
						return Type_Info{pkg_dir = BUILTIN_REFLECT_PKG, type_name = "Struct_Field", raw_type = "reflect.Struct_Field"}
					case "is_struct":
						return Type_Info{type_name = "bool", raw_type = "bool"}
					}
				}
				if target_dir == BUILTIN_RUNTIME_PKG && se.field.name == "type_info_base" {
					return Type_Info{is_ptr = true, pkg_dir = BUILTIN_REFLECT_PKG, type_name = "Type_Info", raw_type = "^reflect.Type_Info"}
				}
				if target_dir == BUILTIN_JSON_PKG && se.field.name == "unmarshal" {
					return Type_Info{kind = .Json_Parse_Error, type_name = "json.Parse_Error", raw_type = "json.Parse_Error"}
				}
				if target_dir == BUILTIN_NET_PKG && se.field.name == "set_option" {
					return Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = "socket.Socket_Error"}
				}
				if target_dir == BUILTIN_IO_PKG {
					switch se.field.name {
					case "write_byte", "flush", "close", "destroy":
						return Type_Info{kind = .Enum, type_name = "io.Error", raw_type = "io.Error"}
					}
				}
				if target_dir == BUILTIN_RUNTIME_PKG && se.field.name == "arena_init" {
					return Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
				}
				if target_dir == BUILTIN_BASE64_PKG && se.field.name == "encode" {
					return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
				}
				if target_dir == BUILTIN_SYNC_PKG {
					switch se.field.name {
					case "atomic_load", "atomic_load_explicit",
					     "atomic_exchange", "atomic_exchange_explicit",
					     "atomic_add", "atomic_add_explicit",
					     "atomic_sub", "atomic_sub_explicit":
						if len(e.args) >= 1 {
							arg0 := e.args[0]
							if ue, is_ue := arg0.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
								return symtab_infer_expr(pkg, ss, src, ue.expr, file_globals, file_imports)
							}
							pti := symtab_infer_expr(pkg, ss, src, arg0, file_globals, file_imports)
							pti.is_ptr = false
							return pti
						}
					}
				}
				if target_dir == BUILTIN_VULKAN_PKG {
					switch se.field.name {
					case "CreateInstance", "CreateDevice", "CreateSwapchainKHR", "AcquireNextImageKHR",
					     "QueueSubmit", "QueueSubmit2", "QueuePresentKHR", "WaitForFences", "ResetFences",
					     "DeviceWaitIdle", "QueueWaitIdle", "AllocateMemory", "BindBufferMemory", "BindImageMemory",
					     "MapMemory", "CreateBuffer", "CreateImage", "CreateImageView", "CreateSampler",
					     "CreateShaderModule", "CreatePipelineCache", "CreateGraphicsPipelines", "CreateComputePipelines",
					     "CreateDescriptorSetLayout", "CreatePipelineLayout", "CreateDescriptorPool",
					     "CreateCommandPool", "AllocateCommandBuffers", "BeginCommandBuffer", "EndCommandBuffer",
					     "CreateFence", "CreateSemaphore", "CreateQueryPool", "GetQueryPoolResults",
					     "GetPhysicalDeviceSurfaceSupportKHR", "GetPhysicalDeviceSurfaceCapabilitiesKHR",
					     "GetPhysicalDeviceSurfaceFormatsKHR", "GetPhysicalDeviceSurfacePresentModesKHR",
					     "EnumerateInstanceVersion", "EnumerateInstanceExtensionProperties",
					     "EnumerateInstanceLayerProperties", "EnumeratePhysicalDevices",
					     "EnumerateDeviceExtensionProperties", "CreateDebugUtilsMessengerEXT",
					     "CreateWaylandSurfaceKHR", "CreateXcbSurfaceKHR", "CreateWin32SurfaceKHR",
					     "GetFenceStatus", "GetPipelineCacheData", "FlushMappedMemoryRanges", "InvalidateMappedMemoryRanges":
						return Type_Info{kind = .Enum, pkg_dir = BUILTIN_VULKAN_PKG, type_name = "Result", raw_type = "vk.Result"}
					}
				}
				if len(target_dir) > 0 && pkg != nil && pkg.project != nil {
					if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
						if pr, prok := epkg.poly_typeid_rets[se.field.name]; prok && pr.param_idx >= 0 && pr.param_idx < len(e.args) {
							arg_expr := e.args[pr.param_idx]
							if fv, is_fv := arg_expr.derived_expr.(^ast.Field_Value); is_fv {
								arg_expr = fv.value
							}
							ti := symtab_type_from_expr(pkg, src, arg_expr, ss, file_imports)
							if pr.is_ptr {
								ti.is_ptr = true
								ti.is_proc_type = false
								ti.raw_type = ""
							}
							return ti
						}
						if rets, rok := epkg.proc_returns[se.field.name]; rok && len(rets) > 0 {
							return symtab_resolve_alias(pkg, rets[0], ss)
						}
						if se.field.name in epkg.structs {
							return Type_Info{pkg_dir = target_dir, type_name = se.field.name, raw_type = strings.trim_space(expr_src_slice(src, se))}
						}
						if se.field.name in epkg.type_aliases {
							return symtab_resolve_alias(pkg, Type_Info{pkg_dir = target_dir, type_name = se.field.name, raw_type = strings.trim_space(expr_src_slice(src, se))}, ss)
						}
					}
				}
			}
			switch se.field.name {
			case "builder_make", "builder_make_none", "builder_make_len", "builder_make_len_cap", "allocator_builder_make":
				return Type_Info{type_name = "strings.Builder"}
			case "tick_now":
				return Type_Info{kind = .Tick, type_name = "Tick"}
			case "clone":
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && pkg_id.name == "slice" {
					if len(e.args) >= 1 {
						src_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
						return Type_Info{
							kind       = .Slice,
							pkg_dir    = src_ti.pkg_dir,
							elem_type  = src_ti.elem_type,
							elem_expr  = src_ti.elem_expr,
							origin_src = src_ti.origin_src,
						}
					}
					return Type_Info{kind = .Slice}
				}
			case "clone_to_dynamic":
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && pkg_id.name == "slice" {
					if len(e.args) >= 1 {
						src_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals, file_imports)
						return Type_Info{
							kind       = .Dynamic_Array,
							pkg_dir    = src_ti.pkg_dir,
							elem_type  = src_ti.elem_type,
							elem_expr  = src_ti.elem_expr,
							origin_src = src_ti.origin_src,
						}
					}
					return Type_Info{kind = .Dynamic_Array}
				}
			case "object":
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && strings.contains(pkg_id.name, "json") {
					return Type_Info{kind = .Json_Object, type_name = "json.Object"}
				}
			case "array":
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && strings.contains(pkg_id.name, "json") {
					return Type_Info{kind = .Json_Array, type_name = "json.Array"}
				}
			}
			if is_known_string_returning_call(se.expr, se.field.name) {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
			if strings.contains(se.field.name, "allocator") {
				return Type_Info{type_name = "Allocator", raw_type = "Allocator"}
			}
		}
		// Indirect call through a proc-typed variable, parameter, or struct field (e.g. `w.src.outline(...)`).
		callee_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals, file_imports)
		if callee_ti.is_proc_type && callee_ti.proc_type != nil {
			rets := proc_return_types(pkg, callee_ti.origin_src, callee_ti.proc_type, file_imports, context.temp_allocator)
			if len(rets) > 0 {
				return symtab_resolve_alias(pkg, rets[0], ss)
			}
		}
	}
	return {}
}

// Infers all return-slot Type_Info values for a single RHS expression bound to multiple LHS targets
// (e.g. `points, contours := device_polygons(c, p)` or `root, err := json.parse_string(text)`).
symtab_infer_multi_rhs :: proc(
	pkg: ^Package_Symtab,
	ss: ^Scope_Stack,
	src: string,
	expr: ^ast.Expr,
	file_globals: ^map[string]Type_Info = nil,
	file_imports: ^map[string]string = nil,
	allocator := context.temp_allocator,
) -> []Type_Info {
	if expr == nil do return nil

	cur := expr
	for cur != nil {
		#partial switch e in cur.derived_expr {
		case ^ast.Paren_Expr:
			cur = e.expr
			continue
		case ^ast.Or_Return_Expr:
			cur = e.expr
			continue
		case ^ast.Or_Branch_Expr:
			cur = e.expr
			continue
		case ^ast.Or_Else_Expr:
			cur = e.x
			continue
		}
		break
	}

	if cur != nil {
		if idx, is_idx := cur.derived_expr.(^ast.Index_Expr); is_idx {
			base_ti := symtab_infer_expr(pkg, ss, src, idx.expr, file_globals, file_imports)
			if base_ti.kind == .Json_Object {
				out := make([]Type_Info, 2, allocator)
				out[0] = Type_Info{kind = .Union, type_name = "json.Value", raw_type = "json.Value"}
				out[1] = Type_Info{type_name = "bool", raw_type = "bool"}
				return out
			}
			if base_ti.kind == .Map {
				_, val_ti := symtab_map_kv_types(pkg, base_ti)
				out := make([]Type_Info, 2, allocator)
				out[0] = val_ti
				out[1] = Type_Info{type_name = "bool", raw_type = "bool"}
				return out
			}
		}
		if call, is_call := cur.derived_expr.(^ast.Call_Expr); is_call {
			if id, is_id := call.expr.derived_expr.(^ast.Ident); is_id && pkg != nil {
				if id.name == "make" && len(call.args) >= 1 {
					ti := symtab_type_from_expr(pkg, src, call.args[0], ss, file_imports)
					if ti.kind == .Dynamic_Array || ti.kind == .Slice {
						out := make([]Type_Info, 2, allocator)
						out[0] = ti
						out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
						return out
					}
				}
				if id.name == "new" && len(call.args) >= 1 {
					ti := symtab_type_from_expr(pkg, src, call.args[0], ss, file_imports)
					ti.is_ptr = true
					ti.is_proc_type = false
					ti.raw_type = ""
					out := make([]Type_Info, 2, allocator)
					out[0] = ti
					out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
					return out
				}
				if id.name == "delete_key" && len(call.args) == 2 {
					map_ti := symtab_infer_expr(pkg, ss, src, call.args[0], file_globals, file_imports)
					if map_ti.kind == .Map {
						key_ti, val_ti := symtab_map_kv_types(pkg, map_ti)
						out := make([]Type_Info, 2, allocator)
						out[0] = key_ti
						out[1] = val_ti
						return out
					}
				}
				if rets, rok := pkg.proc_returns[id.name]; rok && len(rets) > 0 {
					out := make([]Type_Info, len(rets), allocator)
					for rti, i in rets {
						out[i] = symtab_resolve_alias(pkg, rti, ss)
					}
					return out
				}
			} else if se, is_se := call.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(ss, pkg_id.name) {
					target_dir := file_imports^[pkg_id.name] if file_imports != nil else ""
					is_json_pkg := target_dir == BUILTIN_JSON_PKG || strings.contains(pkg_id.name, "json")
					if is_json_pkg && (se.field.name == "parse" || se.field.name == "parse_string" || se.field.name == "parse_value") {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Union, type_name = "json.Value", raw_type = "json.Value"}
						out[1] = Type_Info{kind = .Json_Parse_Error, type_name = "json.Parse_Error", raw_type = "json.Parse_Error"}
						return out
					}
					if is_json_pkg && se.field.name == "marshal" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Json_Parse_Error, type_name = "json.Parse_Error", raw_type = "json.Parse_Error"}
						return out
					}
					if target_dir == BUILTIN_RUNTIME_PKG && se.field.name == "mem_alloc" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
						return out
					}
					if target_dir == BUILTIN_RUNTIME_PKG && se.field.name == "mem_alloc_non_zeroed" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
						return out
					}
					if target_dir == BUILTIN_OS_PKG && (se.field.name == "read_entire_file" || se.field.name == "read_entire_file_from_path" || se.field.name == "read_entire_file_from_file") {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
						return out
					}
					if target_dir == BUILTIN_OS_PKG {
						switch se.field.name {
						case "read_link", "temp_directory", "temp_dir", "get_working_directory", "get_executable_path",
						     "user_home_dir", "user_config_dir", "user_cache_dir", "get_absolute_path",
						     "make_directory_temp", "walker_error":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "walker_walk":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "File_Info", raw_type = "os.File_Info"}
							out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
							return out
						case "process_list":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{kind = .Slice, elem_type = "int", raw_type = "[]int"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "process_info_by_pid":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "Process_Info", raw_type = "os.Process_Info"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "open", "create":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{is_ptr = true, type_name = "os.File", raw_type = "^os.File"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "stat", "lstat", "fstat":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "File_Info", raw_type = "os.File_Info"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "read", "read_at", "read_full", "write", "write_at", "write_string", "write_byte":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{type_name = "int", raw_type = "int"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "file_size", "seek":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{type_name = "i64", raw_type = "i64"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "process_start":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_OS_PKG, type_name = "Process", raw_type = "os.Process"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "process_exec":
							out := make([]Type_Info, 4, allocator)
							out[0] = Type_Info{type_name = "os.Process_State", raw_type = "os.Process_State"}
							out[1] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
							out[2] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
							out[3] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "process_wait":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{type_name = "os.Process_State", raw_type = "os.Process_State"}
							out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "pipe":
							out := make([]Type_Info, 3, allocator)
							out[0] = Type_Info{is_ptr = true, type_name = "os.File", raw_type = "^os.File"}
							out[1] = Type_Info{is_ptr = true, type_name = "os.File", raw_type = "^os.File"}
							out[2] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
							return out
						case "environ":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{kind = .Slice, elem_type = "string", raw_type = "[]string"}
							out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
							return out
						case "lookup_env":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
							out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
							return out
						}
					}
					if target_dir == BUILTIN_VIRTUAL_PKG && se.field.name == "reserve" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
						return out
					}
					if target_dir == BUILTIN_MEM_PKG && se.field.name == "alloc" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{type_name = "rawptr", raw_type = "rawptr"}
						out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
						return out
					}
					if target_dir == BUILTIN_REFLECT_PKG && se.field.name == "struct_tag_lookup" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
						out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
						return out
					}
					if (target_dir == BUILTIN_IMAGE_PKG || target_dir == BUILTIN_IMAGE_PNG_PKG ||
					    target_dir == BUILTIN_IMAGE_BMP_PKG || target_dir == BUILTIN_IMAGE_JPEG_PKG) &&
					   se.field.name == "load_from_bytes" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{is_ptr = true, pkg_dir = BUILTIN_IMAGE_PKG, type_name = "Image", raw_type = "^image.Image"}
						out[1] = Type_Info{kind = .Enum, type_name = "image.Image_Error", raw_type = "image.Image_Error"}
						return out
					}
					if target_dir == BUILTIN_DATETIME_PKG && se.field.name == "components_to_datetime" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{type_name = "Plain_Date_Time", raw_type = "Plain_Date_Time"}
						out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
						return out
					}
					if target_dir == BUILTIN_OS_PKG && (se.field.name == "read_all_directory_by_path" || se.field.name == "read_directory_by_path") {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "os.File_Info", raw_type = "[]os.File_Info"}
						out[1] = Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"}
						return out
					}
					if target_dir == BUILTIN_IO_PKG {
						switch se.field.name {
						case "write", "read", "write_string", "write_full", "read_full",
						     "read_at_least", "stream_write", "stream_read", "copy", "copy_n":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{type_name = "int", raw_type = "int"}
							out[1] = Type_Info{kind = .Enum, type_name = "io.Error", raw_type = "io.Error"}
							return out
						}
					}
					if target_dir == BUILTIN_FILEPATH_PKG && (se.field.name == "join" || se.field.name == "abs") {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
						out[1] = Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"}
						return out
					}
					if pkg_id.name == "slice" && se.field.name == "map_keys" && len(call.args) >= 1 {
						map_ti := symtab_infer_expr(pkg, ss, src, call.args[0], file_globals, file_imports)
						if map_ti.kind == .Map {
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{
								kind       = .Slice,
								pkg_dir    = map_ti.pkg_dir,
								elem_type  = map_ti.key_type,
								elem_expr  = map_ti.key_expr,
								origin_src = map_ti.origin_src,
							}
							out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
							return out
						}
					}
					if target_dir == BUILTIN_BASE64_PKG && se.field.name == "decode" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
						out[1] = Type_Info{kind = .Enum, type_name = "Encoding_Error", raw_type = "Encoding_Error"}
						return out
					}
					if target_dir == BUILTIN_BASE64_PKG && se.field.name == "encode" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
						out[1] = Type_Info{kind = .Enum, type_name = "Encoding_Error", raw_type = "Encoding_Error"}
						return out
					}
					if target_dir == BUILTIN_DIFF_PKG && se.field.name == "diff" {
						out := make([]Type_Info, 2, allocator)
						out[0] = Type_Info{type_name = "Diff_Result", raw_type = "Diff_Result"}
						out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
						return out
					}
					if target_dir == BUILTIN_NET_PKG {
						switch se.field.name {
						case "listen_tcp", "dial_tcp_from_endpoint", "dial_tcp":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "TCP_Socket", raw_type = "socket.Socket_Handle"}
							out[1] = Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = "socket.Socket_Error"}
							return out
						case "accept_tcp":
							out := make([]Type_Info, 3, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "TCP_Socket", raw_type = "socket.Socket_Handle"}
							out[1] = Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "Endpoint", raw_type = "net.Endpoint"}
							out[2] = Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = "socket.Socket_Error"}
							return out
						case "bound_endpoint":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{pkg_dir = BUILTIN_NET_PKG, type_name = "Endpoint", raw_type = "net.Endpoint"}
							out[1] = Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = "socket.Socket_Error"}
							return out
						case "recv_tcp", "send_tcp":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{type_name = "int", raw_type = "int"}
							out[1] = Type_Info{kind = .Enum, type_name = "socket.Socket_Error", raw_type = "socket.Socket_Error"}
							return out
						case "percent_decode":
							out := make([]Type_Info, 2, allocator)
							out[0] = Type_Info{kind = .String, type_name = "string", raw_type = "string"}
							out[1] = Type_Info{type_name = "bool", raw_type = "bool"}
							return out
						}
					}
					if len(target_dir) > 0 && pkg != nil && pkg.project != nil {
						if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if rets, rok := epkg.proc_returns[se.field.name]; rok && len(rets) > 0 {
								out := make([]Type_Info, len(rets), allocator)
								for rti, i in rets {
									out[i] = symtab_resolve_alias(pkg, rti, ss)
								}
								return out
							}
						}
					}
				}
			}
			if se, is_se := call.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "procedure" {
				recv_ti := symtab_infer_expr(pkg, ss, src, se.expr, file_globals, file_imports)
				if recv_ti.type_name == "Allocator" {
					out := make([]Type_Info, 2, allocator)
					out[0] = Type_Info{kind = .Slice, elem_type = "u8", raw_type = "[]u8"}
					out[1] = Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"}
					return out
				}
			}
			callee_ti := symtab_infer_expr(pkg, ss, src, call.expr, file_globals, file_imports)
			if callee_ti.is_proc_type && callee_ti.proc_type != nil {
				rets := proc_return_types(pkg, callee_ti.origin_src, callee_ti.proc_type, file_imports, allocator)
				if len(rets) > 0 {
					for rti, i in rets {
						rets[i] = symtab_resolve_alias(pkg, rti, ss)
					}
					return rets
				}
			}
		}
	}

	single := symtab_infer_expr(pkg, ss, src, expr, file_globals, file_imports)
	if !type_info_is_known(single) do return nil
	out := make([]Type_Info, 1, allocator)
	out[0] = single
	return out
}

symtab_is_allocator_expr :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, expr: ^ast.Expr, file_globals: ^map[string]Type_Info = nil, file_imports: ^map[string]string = nil) -> bool {
	if expr == nil do return false
	ti := symtab_infer_expr(pkg, ss, src, expr, file_globals, file_imports)
	if ti.type_name == "Allocator" {
		return true
	}
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return symtab_is_allocator_expr(pkg, ss, src, e.expr)
	case ^ast.Ident:
		switch e.name {
		case "allocator", "alloc", "temp_allocator":
			return true
		}
	case ^ast.Selector_Expr:
		if e.field != nil {
			if e.field.name == "allocator" || e.field.name == "temp_allocator" || strings.has_suffix(e.field.name, "_allocator") {
				return true
			}
		}
	case ^ast.Call_Expr:
		if id, ok := e.expr.derived_expr.(^ast.Ident); ok {
			if id.name == "heap" || strings.contains(id.name, "allocator") {
				return true
			}
		} else if se, sok := e.expr.derived_expr.(^ast.Selector_Expr); sok && se.field != nil {
			if strings.contains(se.field.name, "allocator") {
				return true
			}
		}
	}
	return false
}

extract_bit_field_info :: proc(pkg: ^Package_Symtab, src: string, bf: ^ast.Bit_Field_Type, file_imports: ^map[string]string = nil) -> Bit_Field_Info {
	bfi := Bit_Field_Info{
		members = make(map[string]Bit_Field_Member, len(bf.fields) if bf != nil else 4),
	}
	if bf == nil do return bfi
	bfi.backing_type = strings.trim_space(expr_src_slice(src, bf.backing_type))
	cur_offset := 0
	for field in bf.fields {
		if field == nil || field.bit_size == nil do break
		width, wok := eval_simple_int(field.bit_size)
		if !wok || width <= 0 do break
		if field.name != nil {
			if id, ok := field.name.derived_expr.(^ast.Ident); ok && id.name != "_" {
				fti := symtab_type_from_expr(pkg, src, field.type, nil, file_imports)
				bfi.members[id.name] = Bit_Field_Member{
					name         = id.name,
					bit_offset   = cur_offset,
					bit_width    = width,
					field_type   = fti,
					backing_type = bfi.backing_type,
				}
			}
		}
		cur_offset += width
	}
	return bfi
}

@(private = "file")
clone_bit_field_info :: proc(bfi: Bit_Field_Info) -> Bit_Field_Info {
	out := Bit_Field_Info{
		backing_type = bfi.backing_type,
		members      = make(map[string]Bit_Field_Member, len(bfi.members)),
	}
	for k, v in bfi.members {
		out.members[k] = v
	}
	return out
}

extract_struct_info :: proc(pkg: ^Package_Symtab, src: string, st: ^ast.Struct_Type, file_imports: ^map[string]string = nil) -> Struct_Info {
	si := Struct_Info{
		fields           = make(map[string]Type_Info, 16),
		field_order      = make([dynamic]string, 0, 16),
		using_types      = make([dynamic]string, 0, 2),
		using_fields     = make([dynamic]Struct_Using_Field, 0, 2),
		bit_fields       = make(map[string]Bit_Field_Info, 2),
		using_bit_fields = make([dynamic]string, 0, 2),
	}
	if st == nil || st.fields == nil do return si
	pad_names := [8]string{"_", "_pad_1", "_pad_2", "_pad_3", "_pad_4", "_pad_5", "_pad_6", "_pad_7"}
	blank_count := 0
	for field in st.fields.list {
		if field == nil || field.type == nil do continue
		is_embedded := .Using in field.flags || .Subtype in field.flags
		if bft, is_bft := field.type.derived_expr.(^ast.Bit_Field_Type); is_bft {
			bfi := extract_bit_field_info(pkg, src, bft, file_imports)
			assigned := false
			for name_expr in field.names {
				if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
					fname := id.name
					if fname == "_" {
						if blank_count < len(pad_names) {
							fname = pad_names[blank_count]
						}
						blank_count += 1
					}
					if prev, has_prev := &si.bit_fields[fname]; has_prev {
						delete(prev.members)
					}
					si.bit_fields[fname] = clone_bit_field_info(bfi) if assigned else bfi
					assigned = true
					if is_embedded {
						append(&si.using_bit_fields, fname)
					}
					if !(fname in si.fields) {
						append(&si.field_order, fname)
					}
					si.fields[fname] = Type_Info{kind = .Bit_Field, type_name = fname, raw_type = bfi.backing_type}
				}
			}
			if !assigned {
				delete(bfi.members)
			}
			continue
		}
		fti := symtab_type_from_expr(pkg, src, field.type, nil, file_imports)
		if is_embedded && len(fti.type_name) > 0 {
			append(&si.using_types, fti.type_name)
		}
		for name_expr in field.names {
			if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
				fname := id.name
				if fname == "_" {
					if blank_count < len(pad_names) {
						fname = pad_names[blank_count]
					}
					blank_count += 1
				}
				if !(fname in si.fields) {
					append(&si.field_order, fname)
				}
				si.fields[fname] = fti
				if is_embedded && len(fti.type_name) > 0 {
					append(&si.using_fields, Struct_Using_Field{
						field_name = fname,
						type_name  = fti.type_name,
						pkg_dir    = fti.pkg_dir,
					})
				}
			}
		}
	}
	return si
}

@(private = "file")
extract_enum_variants :: proc(et: ^ast.Enum_Type, allocator := context.allocator) -> []string {
	if et == nil || len(et.fields) == 0 do return nil
	variants := make([dynamic]string, 0, len(et.fields), allocator)
	seen_names := make(map[string]bool, len(et.fields), context.temp_allocator)
	seen_vals := make(map[int]bool, len(et.fields), context.temp_allocator)
	next_val := 0
	has_next_val := true
	for field in et.fields {
		if field == nil do continue
		name := ""
		val := 0
		has_val := false
		#partial switch f in field.derived_expr {
		case ^ast.Ident:
			name = f.name
			if has_next_val {
				val = next_val
				has_val = true
				next_val += 1
			}
		case ^ast.Field_Value:
			if fid, fok := f.field.derived_expr.(^ast.Ident); fok {
				name = fid.name
			}
			if v, vok := eval_simple_int(f.value); vok {
				val = v
				has_val = true
				next_val = v + 1
				has_next_val = true
			} else {
				has_next_val = false
			}
		}
		if len(name) == 0 || name in seen_names do continue
		if has_val {
			if val in seen_vals do continue
			seen_vals[val] = true
		}
		seen_names[name] = true
		append(&variants, name)
	}
	if len(variants) == 0 {
		delete(variants)
		return nil
	}
	return variants[:]
}

is_type_decl_rhs :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch _ in expr.derived_expr {
	case ^ast.Struct_Type, ^ast.Union_Type, ^ast.Enum_Type, ^ast.Dynamic_Array_Type,
	     ^ast.Map_Type, ^ast.Array_Type, ^ast.Pointer_Type, ^ast.Multi_Pointer_Type,
	     ^ast.Distinct_Type, ^ast.Helper_Type, ^ast.Bit_Set_Type, ^ast.Bit_Field_Type, ^ast.Proc_Type:
		return true
	}
	return false
}

@(private = "file")
symtab_scan_stmt_pass1 :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt, file_imports: ^map[string]string = nil) {
	if stmt == nil do return
	#partial switch s in stmt.derived_stmt {
	case ^ast.When_Stmt:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass1(pkg, src, child, file_imports)
		} else {
			symtab_scan_stmt_pass1(pkg, src, s.body, file_imports)
		}
		if s.else_stmt != nil {
			if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
				for child in eblk.stmts do symtab_scan_stmt_pass1(pkg, src, child, file_imports)
			} else {
				symtab_scan_stmt_pass1(pkg, src, s.else_stmt, file_imports)
			}
		}

	case ^ast.Foreign_Block_Decl:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass1(pkg, src, child, file_imports)
		}

	case ^ast.Value_Decl:
		for name_expr, idx in s.names {
			id, ok := name_expr.derived_expr.(^ast.Ident)
			if !ok do continue
			pkg.top_names[id.name] = true

			if !s.is_mutable && idx < len(s.values) {
				val := s.values[idx]
				if val == nil do continue
				#partial switch v in val.derived_expr {
				case ^ast.Struct_Type:
					new_si := extract_struct_info(pkg, src, v, file_imports)
					if existing, has := &pkg.structs[id.name]; has {
						// Merge fields across platform-specific files (e.g. *_linux.odin and *_windows.odin).
						for fname, fti in new_si.fields {
							if !(fname in existing.fields) {
								append(&existing.field_order, fname)
							}
							existing.fields[fname] = fti
						}
						for emb in new_si.using_types {
							append(&existing.using_types, emb)
						}
						for uf in new_si.using_fields {
							append(&existing.using_fields, uf)
						}
						for bfname, bfi in new_si.bit_fields {
							if prev_bf, has_bf := &existing.bit_fields[bfname]; has_bf {
								delete(prev_bf.members)
							}
							existing.bit_fields[bfname] = bfi
						}
						clear(&new_si.bit_fields)
						for ubf in new_si.using_bit_fields {
							append(&existing.using_bit_fields, ubf)
						}
						struct_info_destroy(&new_si)
					} else {
						pkg.structs[id.name] = new_si
					}
				case ^ast.Union_Type:
					pkg.type_aliases[id.name] = Type_Info{
						kind       = .Union,
						type_name  = id.name,
						raw_type   = id.name,
						origin_src = src,
					}
				case ^ast.Bit_Field_Type:
					if prev_bf, has_bf := &pkg.bit_fields[id.name]; has_bf {
						delete(prev_bf.members)
					}
					pkg.bit_fields[id.name] = extract_bit_field_info(pkg, src, v, file_imports)
					pkg.type_aliases[id.name] = Type_Info{
						kind       = .Bit_Field,
						type_name  = id.name,
						raw_type   = id.name,
						origin_src = src,
					}
				case ^ast.Enum_Type:
					pkg.type_aliases[id.name] = Type_Info{
						kind       = .Enum,
						type_name  = id.name,
						raw_type   = id.name,
						origin_src = src,
					}
					if variants := extract_enum_variants(v); len(variants) > 0 {
						if prev, has_prev := pkg.enums[id.name]; has_prev {
							delete(prev)
						}
						pkg.enums[id.name] = variants
					}
				case ^ast.Proc_Lit:
					pkg.defined_procs[id.name] = true
					if va_idx, is_fmt_va := proc_fmt_vararg_index(v, src, file_imports); is_fmt_va {
						pkg.fmt_vararg_procs[id.name] = va_idx
					}
				case ^ast.Proc_Group:
					pkg.defined_procs[id.name] = true
				case:
					if is_type_decl_rhs(val) {
						pkg.type_aliases[id.name] = symtab_type_from_expr(pkg, src, val, nil, file_imports)
					} else if rhs_id, is_id := val.derived_expr.(^ast.Ident); is_id {
						// Potential type alias `Alias :: Other_Struct` (resolved lazily if Other_Struct is a type).
						pkg.type_aliases[id.name] = Type_Info{type_name = rhs_id.name}
					} else if rhs_se, is_se := val.derived_expr.(^ast.Selector_Expr); is_se {
						// Potential cross-package type alias `Alias :: other_pkg.Struct` or `Vec2 :: draw.Vec2`.
						ati := symtab_type_from_expr(pkg, src, rhs_se, nil, file_imports)
						if type_info_is_known(ati) && (len(ati.type_name) > 0 || ati.kind != .Other) {
							pkg.type_aliases[id.name] = ati
						}
					} else if s.type == nil {
						if bl, is_bl := val.derived_expr.(^ast.Basic_Lit); is_bl && bl.tok.kind == .String {
							pkg.string_consts[id.name] = true
						}
					}
				}
			} else if !s.is_mutable && s.type != nil {
				// Foreign proc declaration like `foo :: proc "c" (...)`.
				if _, is_pt := s.type.derived_expr.(^ast.Proc_Type); is_pt {
					pkg.defined_procs[id.name] = true
				}
			}
		}
	}
}

@(private = "file")
proc_return_types :: proc(pkg: ^Package_Symtab, src: string, pt: ^ast.Proc_Type, file_imports: ^map[string]string = nil, allocator := context.allocator) -> []Type_Info {
	if pt == nil || pt.results == nil || len(pt.results.list) == 0 do return nil
	slots := make([dynamic]Type_Info, 0, len(pt.results.list), allocator)
	any_known := false
	for field in pt.results.list {
		if field == nil do continue
		if field.type != nil {
			ti := symtab_type_from_expr(pkg, src, field.type, nil, file_imports)
			if type_info_is_known(ti) do any_known = true
			count := max(1, len(field.names))
			for _ in 0..<count {
				append(&slots, ti)
			}
		} else {
			// Unnamed results are stored in `field.names` by core:odin/parser.
			for name_expr in field.names {
				ti := symtab_type_from_expr(pkg, src, name_expr, nil, file_imports)
				if type_info_is_known(ti) do any_known = true
				append(&slots, ti)
			}
		}
	}
	if !any_known || len(slots) == 0 {
		delete(slots)
		return nil
	}
	return slots[:]
}

@(private = "file")
proc_poly_typeid_return :: proc(pt: ^ast.Proc_Type) -> (ret: Poly_Typeid_Ret, ok: bool) {
	if pt == nil || !pt.generic || pt.params == nil || pt.results == nil || len(pt.results.list) == 0 do return {}, false
	first_res := pt.results.list[0]
	if first_res == nil do return {}, false
	res_expr := first_res.type
	if res_expr == nil && len(first_res.names) > 0 {
		res_expr = first_res.names[0]
	}
	if res_expr == nil do return {}, false
	is_ptr := false
	if pe, is_pe := res_expr.derived_expr.(^ast.Pointer_Type); is_pe && pe.elem != nil {
		is_ptr = true
		res_expr = pe.elem
	}
	ret_id, is_ret_id := res_expr.derived_expr.(^ast.Ident)
	if !is_ret_id do return {}, false

	param_idx := 0
	for field in pt.params.list {
		if field == nil do continue
		is_typeid := field.type != nil
		if is_typeid {
			_, is_typeid = field.type.derived_expr.(^ast.Typeid_Type)
		}
		for name_expr in field.names {
			if is_typeid && name_expr != nil {
				if poly, is_poly := name_expr.derived_expr.(^ast.Poly_Type); is_poly && poly.type != nil {
					if poly.type.name == ret_id.name {
						return Poly_Typeid_Ret{param_idx = param_idx, is_ptr = is_ptr}, true
					}
				}
			}
			param_idx += 1
		}
		if len(field.names) == 0 {
			param_idx += 1
		}
	}
	return {}, false
}

@(private = "file")
symtab_set_proc_returns :: proc(pkg: ^Package_Symtab, name: string, rets: []Type_Info) {
	if len(rets) == 0 do return
	if prev, has_prev := pkg.proc_returns[name]; has_prev {
		delete(prev)
	}
	pkg.proc_returns[name] = rets
}

@(private = "file")
proc_param_types :: proc(
	pkg: ^Package_Symtab,
	src: string,
	pt: ^ast.Proc_Type,
	file_imports: ^map[string]string = nil,
	allocator := context.allocator,
) -> []Type_Info {
	if pt == nil || pt.params == nil || len(pt.params.list) == 0 do return nil
	out := make([dynamic]Type_Info, 0, len(pt.params.list), allocator)
	for field in pt.params.list {
		if field == nil do continue
		if field.type != nil {
			ti := symtab_type_from_expr(pkg, src, field.type, nil, file_imports)
			count := max(1, len(field.names))
			for _ in 0..<count {
				append(&out, ti)
			}
		} else if field.default_value != nil {
			ti := symtab_infer_expr(pkg, nil, src, field.default_value, nil, file_imports)
			count := max(1, len(field.names))
			for _ in 0..<count {
				append(&out, ti)
			}
		} else {
			for name_expr in field.names {
				ti := symtab_type_from_expr(pkg, src, name_expr, nil, file_imports)
				append(&out, ti)
			}
		}
	}
	if len(out) == 0 {
		delete(out)
		return nil
	}
	return out[:]
}

@(private = "file")
symtab_set_proc_params :: proc(pkg: ^Package_Symtab, name: string, params: []Type_Info) {
	if len(params) == 0 do return
	if prev, has_prev := pkg.proc_params[name]; has_prev {
		delete(prev)
	}
	pkg.proc_params[name] = params
}

symtab_lookup_proc_params :: proc(
	pkg: ^Package_Symtab,
	callee: ^ast.Expr,
	file_imports: ^map[string]string,
) -> []Type_Info {
	if pkg == nil || callee == nil do return nil
	#partial switch e in callee.derived_expr {
	case ^ast.Ident:
		if params, ok := pkg.proc_params[e.name]; ok {
			return params
		}
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pkg_id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && file_imports != nil {
				if target_dir, has_dir := file_imports^[pkg_id.name]; has_dir && pkg.project != nil {
					if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
						if params, ok := epkg.proc_params[e.field.name]; ok {
							return params
						}
					}
				}
			}
		}
	}
	return nil
}

symtab_is_diverging_proc :: proc(
	pkg: ^Package_Symtab,
	callee: ^ast.Expr,
	file_imports: ^map[string]string,
) -> bool {
	if pkg == nil || callee == nil do return false
	#partial switch e in callee.derived_expr {
	case ^ast.Ident:
		return e.name in pkg.diverging_procs
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pkg_id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && file_imports != nil {
				if target_dir, has_dir := file_imports^[pkg_id.name]; has_dir && pkg.project != nil {
					if epkg, found := pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
						return e.field.name in epkg.diverging_procs
					}
				}
			}
		}
	}
	return false
}

@(private = "file")
proc_cstring_param_mask :: proc(pt: ^ast.Proc_Type) -> u64 {
	if pt == nil || pt.params == nil || len(pt.params.list) == 0 do return 0
	mask: u64 = 0
	param_idx := 0
	for field in pt.params.list {
		if field == nil do continue
		count := max(1, len(field.names))
		is_cstring := false
		if field.type != nil {
			if id, is_id := field.type.derived_expr.(^ast.Ident); is_id && id.name == "cstring" {
				is_cstring = true
			}
		} else {
			for name_expr in field.names {
				if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "cstring" && param_idx < 64 {
					mask |= u64(1) << u64(param_idx)
				}
				param_idx += 1
			}
			continue
		}
		for _ in 0..<count {
			if is_cstring && param_idx < 64 {
				mask |= u64(1) << u64(param_idx)
			}
			param_idx += 1
		}
	}
	return mask
}

@(private = "file")
proc_cstring_param_indices :: proc(pt: ^ast.Proc_Type, allocator := context.allocator) -> []int {
	if pt == nil || pt.params == nil || len(pt.params.list) == 0 do return nil
	idxs := make([dynamic]int, 0, 4, allocator)
	param_idx := 0
	for field in pt.params.list {
		if field == nil do continue
		count := max(1, len(field.names))
		is_cstring := false
		if field.type != nil {
			if id, is_id := field.type.derived_expr.(^ast.Ident); is_id && id.name == "cstring" {
				is_cstring = true
			}
		} else {
			for name_expr in field.names {
				if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "cstring" {
					append(&idxs, param_idx)
				}
				param_idx += 1
			}
			continue
		}
		for _ in 0..<count {
			if is_cstring {
				append(&idxs, param_idx)
			}
			param_idx += 1
		}
	}
	if len(idxs) == 0 {
		delete(idxs)
		return nil
	}
	return idxs[:]
}

@(private = "file")
symtab_set_proc_cstring_params :: proc(pkg: ^Package_Symtab, name: string, idxs: []int) {
	if len(idxs) == 0 do return
	if prev, has_prev := pkg.proc_cstring_params[name]; has_prev {
		delete(prev)
	}
	pkg.proc_cstring_params[name] = idxs
}

@(private = "file")
proc_any_param_mask :: proc(pt: ^ast.Proc_Type) -> u64 {
	if pt == nil || pt.params == nil || len(pt.params.list) == 0 do return 0
	mask: u64 = 0
	param_idx := 0
	for field in pt.params.list {
		if field == nil do continue
		count := max(1, len(field.names))
		is_any := false
		if field.type != nil {
			if id, is_id := field.type.derived_expr.(^ast.Ident); is_id && id.name == "any" {
				is_any = true
			}
		} else {
			for name_expr in field.names {
				if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "any" && param_idx < 64 {
					mask |= u64(1) << u64(param_idx)
				}
				param_idx += 1
			}
			continue
		}
		for _ in 0..<count {
			if is_any && param_idx < 64 {
				mask |= u64(1) << u64(param_idx)
			}
			param_idx += 1
		}
	}
	return mask
}

@(private = "file")
proc_any_param_indices :: proc(pt: ^ast.Proc_Type, allocator := context.allocator) -> []int {
	if pt == nil || pt.params == nil || len(pt.params.list) == 0 do return nil
	idxs := make([dynamic]int, 0, 4, allocator)
	param_idx := 0
	for field in pt.params.list {
		if field == nil do continue
		count := max(1, len(field.names))
		is_any := false
		if field.type != nil {
			if id, is_id := field.type.derived_expr.(^ast.Ident); is_id && id.name == "any" {
				is_any = true
			}
		} else {
			for name_expr in field.names {
				if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "any" {
					append(&idxs, param_idx)
				}
				param_idx += 1
			}
			continue
		}
		for _ in 0..<count {
			if is_any {
				append(&idxs, param_idx)
			}
			param_idx += 1
		}
	}
	if len(idxs) == 0 {
		delete(idxs)
		return nil
	}
	return idxs[:]
}

@(private = "file")
symtab_set_proc_any_params :: proc(pkg: ^Package_Symtab, name: string, idxs: []int) {
	if len(idxs) == 0 do return
	if prev, has_prev := pkg.proc_any_params[name]; has_prev {
		delete(prev)
	}
	pkg.proc_any_params[name] = idxs
}

@(private = "file")
symtab_scan_stmt_pass2 :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt, file_imports: ^map[string]string = nil) {
	if stmt == nil do return
	#partial switch s in stmt.derived_stmt {
	case ^ast.When_Stmt:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass2(pkg, src, child, file_imports)
		} else {
			symtab_scan_stmt_pass2(pkg, src, s.body, file_imports)
		}
		if s.else_stmt != nil {
			if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
				for child in eblk.stmts do symtab_scan_stmt_pass2(pkg, src, child, file_imports)
			} else {
				symtab_scan_stmt_pass2(pkg, src, s.else_stmt, file_imports)
			}
		}

	case ^ast.Foreign_Block_Decl:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass2(pkg, src, child, file_imports)
		}

	case ^ast.Value_Decl:
		if s.type == nil && len(s.values) == 1 && len(s.names) > 1 {
			rets := symtab_infer_multi_rhs(pkg, nil, src, s.values[0], nil, file_imports)
			for name_expr, idx in s.names {
				id, ok := name_expr.derived_expr.(^ast.Ident)
				if !ok || idx >= len(rets) do continue
				if type_info_is_known(rets[idx]) {
					pkg.globals[id.name] = rets[idx]
				}
			}
			return
		}
		for name_expr, idx in s.names {
			id, ok := name_expr.derived_expr.(^ast.Ident)
			if !ok do continue

			if !s.is_mutable && idx < len(s.values) && s.values[idx] != nil {
				if pl, is_pl := s.values[idx].derived_expr.(^ast.Proc_Lit); is_pl {
					rets := proc_return_types(pkg, src, pl.type, file_imports)
					symtab_set_proc_returns(pkg, id.name, rets)
					symtab_set_proc_params(pkg, id.name, proc_param_types(pkg, src, pl.type, file_imports))
					symtab_set_proc_cstring_params(pkg, id.name, proc_cstring_param_indices(pl.type))
					symtab_set_proc_any_params(pkg, id.name, proc_any_param_indices(pl.type))
					if pr, prok := proc_poly_typeid_return(pl.type); prok {
						pkg.poly_typeid_rets[id.name] = pr
					}
					if pl.type != nil && pl.type.generic {
						pkg.generic_procs[id.name] = true
					}
					if pl.type != nil && pl.type.diverging {
						pkg.diverging_procs[id.name] = true
					}
					if pl.type != nil && .Optional_Ok in pl.type.tags && len(rets) == 2 {
						pkg.optional_ok_procs[id.name] = true
					}
					continue
				}
				if is_type_decl_rhs(s.values[idx]) {
					continue
				}
			}

			if s.type != nil {
				if pt, is_pt := s.type.derived_expr.(^ast.Proc_Type); is_pt && !s.is_mutable {
					rets := proc_return_types(pkg, src, pt, file_imports)
					symtab_set_proc_returns(pkg, id.name, rets)
					symtab_set_proc_params(pkg, id.name, proc_param_types(pkg, src, pt, file_imports))
					symtab_set_proc_cstring_params(pkg, id.name, proc_cstring_param_indices(pt))
					symtab_set_proc_any_params(pkg, id.name, proc_any_param_indices(pt))
					if pr, prok := proc_poly_typeid_return(pt); prok {
						pkg.poly_typeid_rets[id.name] = pr
					}
					if pt.generic {
						pkg.generic_procs[id.name] = true
					}
					if pt.diverging {
						pkg.diverging_procs[id.name] = true
					}
					if .Optional_Ok in pt.tags && len(rets) == 2 {
						pkg.optional_ok_procs[id.name] = true
					}
					continue
				}
				ti := symtab_type_from_expr(pkg, src, s.type, nil, file_imports)
				if type_info_is_known(ti) {
					pkg.globals[id.name] = ti
				}
				if ti.is_proc_type && ti.proc_type != nil {
					pt_src := ti.origin_src if len(ti.origin_src) > 0 else src
					symtab_set_proc_params(pkg, id.name, proc_param_types(pkg, pt_src, ti.proc_type, file_imports))
				}
			} else if idx < len(s.values) && s.values[idx] != nil {
				ti := symtab_infer_expr(pkg, nil, src, s.values[idx], nil, file_imports)
				if type_info_is_known(ti) {
					pkg.globals[id.name] = ti
				}
			}
		}
	}
}

@(private = "file")
file_uses_runtime_context :: proc(file: ^ast.File, file_imports: ^map[string]string) -> bool {
	if file == nil || file_imports == nil do return false
	has_runtime := false
	for _, dir in file_imports^ {
		if dir == BUILTIN_RUNTIME_PKG {
			has_runtime = true
			break
		}
	}
	if !has_runtime do return false

	State :: struct {
		file_imports: ^map[string]string,
		found:        bool,
	}
	state := State{file_imports = file_imports}
	visit_fn :: proc(visitor: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
		if node == nil do return nil
		st := (^State)(visitor.data)
		if st.found do return nil
		if se, is_se := node.derived.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "Context" {
			if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg {
				if dir, ok := st.file_imports^[pkg_id.name]; ok && dir == BUILTIN_RUNTIME_PKG {
					st.found = true
					return nil
				}
			}
		}
		return visitor
	}
	v := ast.Visitor{visit = visit_fn, data = &state}
	for decl in file.decls {
		if state.found do break
		ast.walk(&v, decl)
	}
	return state.found
}

symtab_build :: proc(pkg: ^Package_Symtab, files: []^ast.File, opts: ^Translate_Options = nil) {
	file_imports_list := make([]map[string]string, len(files))
	defer {
		for &m in file_imports_list {
			delete(m)
		}
		delete(file_imports_list)
	}

	for file, i in files {
		if file == nil do continue
		file_imports_list[i] = make(map[string]string, len(file.imports) + 4)
		resolve_file_import_dirs(file, pkg.project, opts, &file_imports_list[i], &pkg.owned_strings)
	}

	// Pass 1: collect structs, type aliases, top-level names, and defined procedures across all package files.
	for file, i in files {
		if file == nil do continue
		for decl in file.decls {
			symtab_scan_stmt_pass1(pkg, file.src, decl, &file_imports_list[i])
		}
		if !pkg.uses_runtime_context && file_uses_runtime_context(file, &file_imports_list[i]) {
			pkg.uses_runtime_context = true
		}
	}
	if pkg.uses_runtime_context && ("Context" in pkg.structs || "Context" in pkg.type_aliases) {
		pkg.renames_pkg_context = true
	}

	// Pass 2: resolve globals and procedure return types using the complete package type table.
	for file, i in files {
		if file == nil do continue
		for decl in file.decls {
			symtab_scan_stmt_pass2(pkg, file.src, decl, &file_imports_list[i])
		}
	}

	// Pass 3: propagate return types from Proc_Group members to the group name.
	for file in files {
		if file == nil do continue
		for decl in file.decls {
			vd, is_vd := decl.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd.is_mutable do continue
			for name_expr, idx in vd.names {
				id, ok := name_expr.derived_expr.(^ast.Ident)
				if !ok || idx >= len(vd.values) || vd.values[idx] == nil do continue
				pg, is_pg := vd.values[idx].derived_expr.(^ast.Proc_Group)
				if !is_pg || id.name in pkg.proc_returns do continue
				for member in pg.args {
					mid, mok := member.derived_expr.(^ast.Ident)
					if !mok do continue
					if mrets, found := pkg.proc_returns[mid.name]; found && len(mrets) > 0 {
						cloned := make([]Type_Info, len(mrets))
						copy(cloned, mrets)
						symtab_set_proc_returns(pkg, id.name, cloned)
						break
					}
				}
			}
		}
	}
}

// Binds all fields of a struct (including its embedded `using` structs) into the current scope.
scope_bind_struct_using :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, struct_name: string, pkg_dir := "", depth := 0) {
	if pkg == nil || ss == nil || len(struct_name) == 0 || depth > 6 do return
	if len(pkg_dir) > 0 {
		if pkg.project != nil {
			if epkg, found := pkg.project.packages_by_dir[pkg_dir]; found && epkg != nil {
				if si, ok := epkg.structs[struct_name]; ok {
					for fname, fti in si.fields {
						scope_set(ss, fname, symtab_resolve_alias(pkg, fti))
					}
					for emb in si.using_types {
						if emb == struct_name do continue
						scope_bind_struct_using(pkg, ss, emb, pkg_dir, depth + 1)
					}
				}
			}
		}
		return
	}
	si, ok := pkg.structs[struct_name]
	if !ok do return
	for fname, fti in si.fields {
		scope_set(ss, fname, symtab_resolve_alias(pkg, fti))
	}
	for emb in si.using_types {
		if emb == struct_name do continue
		scope_bind_struct_using(pkg, ss, emb, "", depth + 1)
	}
}

// Collects top-level globals declared in a single file so platform-specific files
// that share a global name (e.g. `sys: Linux_State` vs `sys: Windows_State`) resolve locally first.
symtab_scan_file_globals :: proc(pkg: ^Package_Symtab, file: ^ast.File, out: ^map[string]Type_Info, file_imports: ^map[string]string = nil) {
	if file == nil || out == nil do return
	scan_stmt :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt, out: ^map[string]Type_Info, file_imports: ^map[string]string) {
		if stmt == nil do return
		#partial switch s in stmt.derived_stmt {
		case ^ast.When_Stmt:
			if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
				for child in blk.stmts do scan_stmt(pkg, src, child, out, file_imports)
			} else {
				scan_stmt(pkg, src, s.body, out, file_imports)
			}
			if s.else_stmt != nil {
				if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
					for child in eblk.stmts do scan_stmt(pkg, src, child, out, file_imports)
				} else {
					scan_stmt(pkg, src, s.else_stmt, out, file_imports)
				}
			}
		case ^ast.Value_Decl:
			if s.type == nil && len(s.values) == 1 && len(s.names) > 1 {
				rets := symtab_infer_multi_rhs(pkg, nil, src, s.values[0], out, file_imports)
				for name_expr, idx in s.names {
					id, ok := name_expr.derived_expr.(^ast.Ident)
					if !ok || idx >= len(rets) do continue
					if type_info_is_known(rets[idx]) {
						out^[id.name] = rets[idx]
					}
				}
				return
			}
			for name_expr, idx in s.names {
				id, ok := name_expr.derived_expr.(^ast.Ident)
				if !ok do continue
				if !s.is_mutable && idx < len(s.values) && s.values[idx] != nil {
					if _, is_pl := s.values[idx].derived_expr.(^ast.Proc_Lit); is_pl do continue
					if is_type_decl_rhs(s.values[idx]) do continue
				}
				if s.type != nil {
					if _, is_pt := s.type.derived_expr.(^ast.Proc_Type); is_pt && !s.is_mutable do continue
					ti := symtab_type_from_expr(pkg, src, s.type, nil, file_imports)
					if type_info_is_known(ti) {
						out^[id.name] = ti
					}
				} else if idx < len(s.values) && s.values[idx] != nil {
					ti := symtab_infer_expr(pkg, nil, src, s.values[idx], out, file_imports)
					if type_info_is_known(ti) {
						out^[id.name] = ti
					}
				}
			}
		}
	}
	for decl in file.decls {
		scan_stmt(pkg, file.src, decl, out, file_imports)
	}
}

// Binds procedure parameters and named results into the current scope frame.
scope_bind_proc_sig :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, pt: ^ast.Proc_Type, file_imports: ^map[string]string = nil) {
	if pt == nil do return
	bind_fl :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, fl: ^ast.Field_List, file_imports: ^map[string]string) {
		if fl == nil do return
		for field in fl.list {
			if field == nil do continue
			ti: Type_Info
			if field.type != nil {
				ti = symtab_type_from_expr(pkg, src, field.type, ss, file_imports)
			} else if field.default_value != nil {
				ti = symtab_infer_expr(pkg, ss, src, field.default_value, nil, file_imports)
			} else {
				continue
			}
			for name_expr in field.names {
				if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
					scope_set(ss, id.name, ti)
				}
			}
			if .Using in field.flags && len(ti.type_name) > 0 {
				scope_bind_struct_using(pkg, ss, ti.type_name, ti.pkg_dir)
			}
		}
	}
	bind_fl(pkg, ss, src, pt.params, file_imports)
	bind_fl(pkg, ss, src, pt.results, file_imports)
}

// Parses a 2..4 component vector/array swizzle (e.g. "xy", "zw", "rgb", "xyz") valid for `[arr_len]T`.
parse_multi_swizzle :: proc(name: string, arr_len: int) -> (indices: [4]int, count: int, ok: bool) {
	n := len(name)
	if n < 2 || n > 4 || arr_len < 2 || arr_len > 4 do return {}, 0, false
	mode := u8(0) // 1 = xyzw, 2 = rgba
	for i := 0; i < n; i += 1 {
		ch := name[i]
		idx := -1
		ch_mode := u8(0)
		switch ch {
		case 'x': idx = 0; ch_mode = 1
		case 'y': idx = 1; ch_mode = 1
		case 'z': idx = 2; ch_mode = 1
		case 'w': idx = 3; ch_mode = 1
		case 'r': idx = 0; ch_mode = 2
		case 'g': idx = 1; ch_mode = 2
		case 'b': idx = 2; ch_mode = 2
		case 'a': idx = 3; ch_mode = 2
		case: return {}, 0, false
		}
		if mode == 0 {
			mode = ch_mode
		} else if mode != ch_mode {
			return {}, 0, false
		}
		if idx >= arr_len do return {}, 0, false
		indices[i] = idx
	}
	return indices, n, true
}

os_mask_popcount :: proc(m: OS_Mask) -> int {
	n := 0
	for tag in OS_Tag {
		if tag in m do n += 1
	}
	return n
}

@(private = "file")
os_tag_mask_from_name :: proc(name: string) -> (mask: OS_Mask, ok: bool) {
	switch name {
	case "linux":   return {.Linux}, true
	case "windows": return {.Windows}, true
	case "darwin":  return {.Darwin}, true
	case "freebsd": return {.FreeBSD}, true
	case "openbsd": return {.OpenBSD}, true
	case "netbsd":  return {.NetBSD}, true
	case "unix":    return OS_MASK_UNIX, true
	}
	return {}, false
}

// Computes the set of target OSes on which an Odin source file compiles, from its
// filename suffix (`*_linux.odin`, `*_windows.odin`, `*_unix.odin`, ...) and leading `#+build` tags.
file_os_mask :: proc(filename: string, src: string) -> OS_Mask {
	mask := OS_MASK_ALL

	// 1. Filename OS suffix (supports both `foo_linux.odin`, `foo_linux_test.odin`, and `foo_test_linux.odin`).
	base := filepath.base(filename)
	stem := strings.trim_suffix(base, ".odin")
	check_suffix :: proc(s: string) -> (m: OS_Mask, ok: bool) {
		if strings.has_suffix(s, "_linux")   do return {.Linux}, true
		if strings.has_suffix(s, "_windows") do return {.Windows}, true
		if strings.has_suffix(s, "_darwin")  do return {.Darwin}, true
		if strings.has_suffix(s, "_freebsd") do return {.FreeBSD}, true
		if strings.has_suffix(s, "_openbsd") do return {.OpenBSD}, true
		if strings.has_suffix(s, "_netbsd")  do return {.NetBSD}, true
		if strings.has_suffix(s, "_unix")    do return OS_MASK_UNIX, true
		return {}, false
	}
	if sm, sok := check_suffix(stem); sok {
		mask &= sm
	} else if strings.has_suffix(stem, "_test") {
		if sm2, sok2 := check_suffix(strings.trim_suffix(stem, "_test")); sok2 {
			mask &= sm2
		}
	}

	// 2. Leading `#+build` directives before `package`.
	rest := src
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 do continue
		if strings.has_prefix(trimmed, "package ") || strings.has_prefix(trimmed, "package\t") ||
		   strings.has_prefix(trimmed, "#module ") || strings.has_prefix(trimmed, "#module\t") {
			break
		}
		if !strings.has_prefix(trimmed, "#+build") do continue
		body := strings.trim_space(trimmed[len("#+build"):])
		if cmt := strings.index(body, "//"); cmt >= 0 {
			body = strings.trim_space(body[:cmt])
		}
		line_mask: OS_Mask
		has_os_term := false
		for part in strings.split_iterator(&body, ",") {
			tok := strings.trim_space(part)
			if len(tok) == 0 do continue
			neg := false
			if tok[0] == '!' {
				neg = true
				tok = strings.trim_space(tok[1:])
			}
			if tm, ok := os_tag_mask_from_name(tok); ok {
				has_os_term = true
				if neg {
					line_mask |= (OS_MASK_ALL - tm)
				} else {
					line_mask |= tm
				}
			}
		}
		if has_os_term {
			mask &= line_mask
		}
	}

	if mask == {} do return OS_MASK_ALL
	return mask
}

@(private = "file")
is_fmt_printf_proc_name :: proc(name: string) -> bool {
	switch name {
	case "bprintf", "sbprintf", "aprintf", "tprintf", "printf", "eprintf",
	     "printfln", "eprintfln", "fprintf", "wprintf",
	     "tprint", "tprintln", "aprint", "aprintln", "print", "println", "eprint", "eprintln",
	     "printf_buffer", "printf_builder", "printf_alloc":
		return true
	}
	return false
}

@(private = "file")
stmt_forwards_vararg_to_fmt :: proc(stmt: ^ast.Stmt, vname: string, file_imports: ^map[string]string) -> bool {
	if stmt == nil do return false
	#partial switch s in stmt.derived_stmt {
	case ^ast.Block_Stmt:
		for child in s.stmts {
			if stmt_forwards_vararg_to_fmt(child, vname, file_imports) do return true
		}
	case ^ast.Expr_Stmt:
		return expr_forwards_vararg_to_fmt(s.expr, vname, file_imports)
	case ^ast.Assign_Stmt:
		for e in s.rhs {
			if expr_forwards_vararg_to_fmt(e, vname, file_imports) do return true
		}
	case ^ast.Value_Decl:
		for e in s.values {
			if expr_forwards_vararg_to_fmt(e, vname, file_imports) do return true
		}
	case ^ast.Return_Stmt:
		for e in s.results {
			if expr_forwards_vararg_to_fmt(e, vname, file_imports) do return true
		}
	case ^ast.Defer_Stmt:
		return stmt_forwards_vararg_to_fmt(s.stmt, vname, file_imports)
	case ^ast.If_Stmt:
		if stmt_forwards_vararg_to_fmt(s.init, vname, file_imports) do return true
		if expr_forwards_vararg_to_fmt(s.cond, vname, file_imports) do return true
		if stmt_forwards_vararg_to_fmt(s.body, vname, file_imports) do return true
		if stmt_forwards_vararg_to_fmt(s.else_stmt, vname, file_imports) do return true
	case ^ast.When_Stmt:
		if stmt_forwards_vararg_to_fmt(s.body, vname, file_imports) do return true
		if stmt_forwards_vararg_to_fmt(s.else_stmt, vname, file_imports) do return true
	case ^ast.For_Stmt:
		if stmt_forwards_vararg_to_fmt(s.body, vname, file_imports) do return true
	case ^ast.Range_Stmt:
		if stmt_forwards_vararg_to_fmt(s.body, vname, file_imports) do return true
	case ^ast.Switch_Stmt:
		if stmt_forwards_vararg_to_fmt(s.body, vname, file_imports) do return true
	case ^ast.Case_Clause:
		for child in s.body {
			if stmt_forwards_vararg_to_fmt(child, vname, file_imports) do return true
		}
	}
	return false
}

@(private = "file")
expr_forwards_vararg_to_fmt :: proc(expr: ^ast.Expr, vname: string, file_imports: ^map[string]string) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return expr_forwards_vararg_to_fmt(e.expr, vname, file_imports)
	case ^ast.Type_Cast:
		return expr_forwards_vararg_to_fmt(e.expr, vname, file_imports)
	case ^ast.Auto_Cast:
		return expr_forwards_vararg_to_fmt(e.expr, vname, file_imports)
	case ^ast.Unary_Expr:
		return expr_forwards_vararg_to_fmt(e.expr, vname, file_imports)
	case ^ast.Binary_Expr:
		return expr_forwards_vararg_to_fmt(e.left, vname, file_imports) || expr_forwards_vararg_to_fmt(e.right, vname, file_imports)
	case ^ast.Ternary_If_Expr:
		return expr_forwards_vararg_to_fmt(e.x, vname, file_imports) || expr_forwards_vararg_to_fmt(e.y, vname, file_imports)
	case ^ast.Call_Expr:
		if se, is_se := e.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && is_fmt_printf_proc_name(se.field.name) {
			if pid, is_pid := se.expr.derived_expr.(^ast.Ident); is_pid {
				is_fmt := false
				if file_imports != nil {
					is_fmt = file_imports^[pid.name] == BUILTIN_FMT_PKG
				} else {
					is_fmt = pid.name == "fmt"
				}
				if is_fmt {
					if e.ellipsis.kind == .Ellipsis && len(e.args) > 0 {
						for arg in e.args {
							if _, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv do continue
							if aid, is_aid := arg.derived_expr.(^ast.Ident); is_aid && aid.name == vname {
								return true
							}
						}
					}
					for arg in e.args {
						if el, is_el := arg.derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
							if aid, is_aid := el.expr.derived_expr.(^ast.Ident); is_aid && aid.name == vname {
								return true
							}
						}
					}
				}
			}
		}
		for arg in e.args {
			if expr_forwards_vararg_to_fmt(arg, vname, file_imports) do return true
		}
	}
	return false
}

// Detects a procedure with a non-#c_vararg `..any` parameter that forwards `..args`
// directly into a `fmt.*printf*` call, returning its positional parameter index and the `any` type expr.
proc_fmt_vararg_info :: proc(lit: ^ast.Proc_Lit, src: string, file_imports: ^map[string]string = nil) -> (va_idx: int, any_expr: ^ast.Expr, ok: bool) {
	if lit == nil || lit.type == nil || lit.type.params == nil || lit.body == nil do return 0, nil, false
	pos := 0
	for field in lit.type.params.list {
		if field == nil do continue
		count := max(len(field.names), 1)
		if field.type != nil {
			if el, is_el := field.type.derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
				if tid, is_tid := el.expr.derived_expr.(^ast.Ident); is_tid && tid.name == "any" && len(field.names) == 1 {
					lo := clamp(field.pos.offset, 0, len(src))
					hi := clamp(field.end.offset, lo, len(src))
					if !strings.contains(src[lo:hi], "#c_vararg") {
						if nid, is_nid := field.names[0].derived_expr.(^ast.Ident); is_nid {
							if stmt_forwards_vararg_to_fmt(lit.body, nid.name, file_imports) {
								return pos, el.expr, true
							}
						}
					}
				}
			}
		}
		pos += count
	}
	return 0, nil, false
}

proc_fmt_vararg_index :: proc(lit: ^ast.Proc_Lit, src: string, file_imports: ^map[string]string = nil) -> (va_idx: int, ok: bool) {
	idx, _, found := proc_fmt_vararg_info(lit, src, file_imports)
	return idx, found
}
