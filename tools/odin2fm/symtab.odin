package odin2fm

import "core:odin/ast"
import "core:strings"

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
}

Type_Info :: struct {
	kind:         Container_Kind,
	is_ptr:       bool,
	is_proc_type: bool,
	type_name:    string, // unqualified local struct/alias name or "Allocator"
	raw_type:     string, // exact declared Odin type text (trimmed)
	elem_type:    string, // raw source text of element type
	key_type:     string, // raw source text of map key type
	val_type:     string, // raw source text of map value type
	elem_expr:    ^ast.Expr,
	key_expr:     ^ast.Expr,
	val_expr:     ^ast.Expr,
	origin_src:   string, // source buffer owning elem_expr/key_expr/val_expr
}

type_info_is_known :: proc(ti: Type_Info) -> bool {
	return ti.kind != .Other || len(ti.type_name) > 0 || len(ti.raw_type) > 0
}

Struct_Info :: struct {
	fields:      map[string]Type_Info,
	using_types: [dynamic]string,
}

Package_Symtab :: struct {
	structs:       map[string]Struct_Info,
	type_aliases:  map[string]Type_Info,
	globals:       map[string]Type_Info,
	proc_returns:  map[string][]Type_Info,
	defined_procs: map[string]bool,
	top_names:     map[string]bool,
}

Scope_Frame :: struct {
	vars:             map[string]Type_Info,
	type_aliases:     map[string]Type_Info,
	is_proc_boundary: bool,
}

Scope_Stack :: struct {
	frames: [dynamic]Scope_Frame,
}

symtab_init :: proc(pkg: ^Package_Symtab, allocator := context.allocator) {
	pkg.structs = make(map[string]Struct_Info, 64, allocator)
	pkg.type_aliases = make(map[string]Type_Info, 32, allocator)
	pkg.globals = make(map[string]Type_Info, 64, allocator)
	pkg.proc_returns = make(map[string][]Type_Info, 64, allocator)
	pkg.defined_procs = make(map[string]bool, 64, allocator)
	pkg.top_names = make(map[string]bool, 128, allocator)
}

symtab_destroy :: proc(pkg: ^Package_Symtab) {
	for _, &si in pkg.structs {
		delete(si.fields)
		delete(si.using_types)
	}
	delete(pkg.structs)
	delete(pkg.type_aliases)
	delete(pkg.globals)
	for _, rets in pkg.proc_returns {
		delete(rets)
	}
	delete(pkg.proc_returns)
	delete(pkg.defined_procs)
	delete(pkg.top_names)
}

scope_stack_destroy :: proc(ss: ^Scope_Stack) {
	for &f in ss.frames {
		delete(f.vars)
		delete(f.type_aliases)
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
	for i := len(ss.frames) - 1; i >= 0; i -= 1 {
		if found_ti, found := ss.frames[i].type_aliases[name]; found {
			return found_ti, true
		}
		if ss.frames[i].is_proc_boundary {
			break
		}
	}
	return {}, false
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

symtab_resolve_alias :: proc(pkg: ^Package_Symtab, ti: Type_Info, ss: ^Scope_Stack = nil) -> Type_Info {
	if pkg == nil && ss == nil do return ti
	cur := ti
	orig_raw := ti.raw_type
	for _ in 0..<8 {
		if cur.kind != .Other || len(cur.type_name) == 0 do break
		target: Type_Info
		ok := false
		if ss != nil {
			target, ok = scope_lookup_type_alias(ss, cur.type_name)
		}
		if !ok && pkg != nil {
			target, ok = pkg.type_aliases[cur.type_name]
		}
		if ok {
			was_ptr := cur.is_ptr
			cur = target
			if was_ptr {
				cur.is_ptr = true
				cur.is_proc_type = false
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

symtab_lookup_struct_field :: proc(pkg: ^Package_Symtab, struct_name: string, field_name: string, depth := 0) -> (ti: Type_Info, ok: bool) {
	if pkg == nil || len(struct_name) == 0 || len(field_name) == 0 || depth > 6 {
		return {}, false
	}
	si, found := pkg.structs[struct_name]
	if !found do return {}, false
	if fti, fok := si.fields[field_name]; fok {
		return symtab_resolve_alias(pkg, fti), true
	}
	for emb in si.using_types {
		if emb == struct_name do continue
		if fti, fok := symtab_lookup_struct_field(pkg, emb, field_name, depth + 1); fok {
			return fti, true
		}
	}
	return {}, false
}

symtab_type_from_expr :: proc(pkg: ^Package_Symtab, src: string, expr: ^ast.Expr, ss: ^Scope_Stack = nil) -> Type_Info {
	if expr == nil do return {}
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return symtab_type_from_expr(pkg, src, e.expr, ss)

	case ^ast.Pointer_Type:
		ti := symtab_type_from_expr(pkg, src, e.elem, ss)
		ti.is_ptr = true
		ti.is_proc_type = false
		ti.raw_type = strings.trim_space(expr_src_slice(src, expr))
		return ti

	case ^ast.Multi_Pointer_Type:
		ti := symtab_type_from_expr(pkg, src, e.elem, ss)
		ti.is_ptr = true
		ti.is_proc_type = false
		ti.elem_type = expr_src_slice(src, e.elem)
		ti.elem_expr = e.elem
		ti.origin_src = src
		ti.raw_type = strings.trim_space(expr_src_slice(src, expr))
		return ti

	case ^ast.Distinct_Type:
		return symtab_type_from_expr(pkg, src, e.type, ss)

	case ^ast.Helper_Type:
		return symtab_type_from_expr(pkg, src, e.type, ss)

	case ^ast.Poly_Type:
		return symtab_type_from_expr(pkg, src, e.specialization, ss)

	case ^ast.Proc_Type:
		return Type_Info{
			raw_type     = strings.trim_space(expr_src_slice(src, expr)),
			is_proc_type = true,
			origin_src   = src,
		}

	case ^ast.Dynamic_Array_Type:
		return Type_Info{
			kind       = .Dynamic_Array,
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
		return Type_Info{
			kind       = kind,
			raw_type   = strings.trim_space(expr_src_slice(src, expr)),
			elem_type  = expr_src_slice(src, e.elem),
			elem_expr  = e.elem,
			origin_src = src,
		}

	case ^ast.Bit_Set_Type, ^ast.Typeid_Type:
		return Type_Info{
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
			switch e.field.name {
			case "Allocator":
				return Type_Info{type_name = "Allocator", raw_type = "Allocator"}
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
				if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && strings.contains(pkg_id.name, "json") {
					return Type_Info{kind = .Json_Array, type_name = "json.Array", raw_type = raw}
				}
			}
		}
		return Type_Info{raw_type = raw}

	case ^ast.Call_Expr:
		// Polymorphic type instantiation like `My_Struct(T)` or `queue.Queue(T)`.
		if id, ok := e.expr.derived_expr.(^ast.Ident); ok {
			ti := Type_Info{type_name = id.name, raw_type = strings.trim_space(expr_src_slice(src, expr))}
			return symtab_resolve_alias(pkg, ti, ss)
		}
		if _, ok := e.expr.derived_expr.(^ast.Selector_Expr); ok {
			return Type_Info{raw_type = strings.trim_space(expr_src_slice(src, expr))}
		}
	}
	return {}
}

// Extracts the element Type_Info of a Dynamic_Array, Slice, or Fixed_Array.
symtab_elem_type :: proc(pkg: ^Package_Symtab, ti: Type_Info) -> Type_Info {
	if ti.elem_expr != nil {
		return symtab_type_from_expr(pkg, ti.origin_src, ti.elem_expr)
	}
	return {}
}

// Extracts the key and value Type_Info of a Map.
symtab_map_kv_types :: proc(pkg: ^Package_Symtab, ti: Type_Info) -> (key_ti, val_ti: Type_Info) {
	if ti.key_expr != nil {
		key_ti = symtab_type_from_expr(pkg, ti.origin_src, ti.key_expr)
	}
	if ti.val_expr != nil {
		val_ti = symtab_type_from_expr(pkg, ti.origin_src, ti.val_expr)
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
	     "scrub", "aprintf", "tprintf", "aprint", "tprint", "aprintln", "tprintln",
	     "sbprintf", "runes_to_string", "rune_to_string", "itoa", "ftoa":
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

symtab_infer_expr :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, expr: ^ast.Expr, file_globals: ^map[string]Type_Info = nil) -> Type_Info {
	if expr == nil do return {}
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals)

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
		return {}

	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals)
			ti.is_ptr = true
			ti.is_proc_type = false
			ti.raw_type = ""
			return ti
		}
		return {}

	case ^ast.Deref_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals)
		ti.is_ptr = false
		if strings.has_prefix(ti.raw_type, "^") && !strings.has_prefix(ti.raw_type, "[^]") {
			ti.raw_type = strings.trim_space(ti.raw_type[1:])
			if strings.has_prefix(ti.raw_type, "proc ") || strings.has_prefix(ti.raw_type, "proc(") || strings.has_prefix(ti.raw_type, "proc\"") {
				ti.is_proc_type = true
			} else if len(ti.type_name) > 0 {
				resolved := symtab_resolve_alias(pkg, Type_Info{type_name = ti.type_name}, ss)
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
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals)
		if e.field != nil {
			if base_ti.kind == .Source_Place && (e.field.name == "file_path" || e.field.name == "file" || e.field.name == "procedure") {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
			if len(base_ti.type_name) > 0 {
				if fti, ok := symtab_lookup_struct_field(pkg, base_ti.type_name, e.field.name); ok {
					return fti
				}
			}
		}
		return {}

	case ^ast.Index_Expr:
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals)
		switch base_ti.kind {
		case .Dynamic_Array, .Slice, .Fixed_Array:
			return symtab_elem_type(pkg, base_ti)
		case .Map:
			_, val_ti := symtab_map_kv_types(pkg, base_ti)
			return val_ti
		case .Other:
			if base_ti.is_ptr && base_ti.elem_expr != nil {
				return symtab_elem_type(pkg, base_ti)
			}
			return {}
		case .String, .Source_Place, .Tick, .RW_Mutex, .Json_Object, .Json_Array:
			return {}
		}

	case ^ast.Slice_Expr:
		base_ti := symtab_infer_expr(pkg, ss, src, e.expr, file_globals)
		if base_ti.kind == .String {
			return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
		}
		if base_ti.elem_expr != nil {
			return Type_Info{
				kind       = .Slice,
				elem_type  = base_ti.elem_type,
				elem_expr  = base_ti.elem_expr,
				origin_src = base_ti.origin_src,
			}
		}
		return Type_Info{kind = .Slice}

	case ^ast.Comp_Lit:
		if e.type != nil {
			return symtab_type_from_expr(pkg, src, e.type, ss)
		}
		return {}

	case ^ast.Type_Cast:
		return symtab_type_from_expr(pkg, src, e.type, ss)

	case ^ast.Type_Assertion:
		return symtab_type_from_expr(pkg, src, e.type, ss)

	case ^ast.Ternary_If_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.x, file_globals)
		if type_info_is_known(ti) {
			return ti
		}
		return symtab_infer_expr(pkg, ss, src, e.y, file_globals)

	case ^ast.Ternary_When_Expr:
		ti := symtab_infer_expr(pkg, ss, src, e.x, file_globals)
		if type_info_is_known(ti) {
			return ti
		}
		return symtab_infer_expr(pkg, ss, src, e.y, file_globals)

	case ^ast.Or_Else_Expr:
		return symtab_infer_expr(pkg, ss, src, e.x, file_globals)

	case ^ast.Or_Return_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals)

	case ^ast.Or_Branch_Expr:
		return symtab_infer_expr(pkg, ss, src, e.expr, file_globals)

	case ^ast.Call_Expr:
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "location" {
			return Type_Info{kind = .Source_Place, type_name = "Source_Place", raw_type = "Source_Place"}
		}
		if id, ok := e.expr.derived_expr.(^ast.Ident); ok {
			if id.name == "string" {
				return Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			}
			if id.name == "make" && len(e.args) >= 1 {
				return symtab_type_from_expr(pkg, src, e.args[0], ss)
			}
			if id.name == "new" && len(e.args) >= 1 {
				ti := symtab_type_from_expr(pkg, src, e.args[0], ss)
				ti.is_ptr = true
				ti.is_proc_type = false
				ti.raw_type = ""
				return ti
			}
			if (id.name == "pop" || id.name == "pop_safe") && len(e.args) == 1 {
				arr_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals)
				if arr_ti.kind == .Dynamic_Array {
					return symtab_elem_type(pkg, arr_ti)
				}
			}
			if pkg != nil {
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
			// Parenthesized pointer/type conversion such as `(^Log)(data)`.
			return symtab_type_from_expr(pkg, src, pe.expr, ss)
		} else if se, sok := e.expr.derived_expr.(^ast.Selector_Expr); sok && se.field != nil {
			switch se.field.name {
			case "builder_make", "builder_make_none", "builder_make_len", "builder_make_len_cap", "allocator_builder_make":
				return Type_Info{type_name = "strings.Builder"}
			case "tick_now":
				return Type_Info{kind = .Tick, type_name = "Tick"}
			case "clone":
				if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && pkg_id.name == "slice" {
					if len(e.args) >= 1 {
						src_ti := symtab_infer_expr(pkg, ss, src, e.args[0], file_globals)
						return Type_Info{
							kind       = .Slice,
							elem_type  = src_ti.elem_type,
							elem_expr  = src_ti.elem_expr,
							origin_src = src_ti.origin_src,
						}
					}
					return Type_Info{kind = .Slice}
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
	}
	return {}
}

// Infers all return-slot Type_Info values for a single RHS expression bound to multiple LHS targets
// (e.g. `points, contours := device_polygons(c, p)` or `arr, ok := cur.(json.Array)`).
symtab_infer_multi_rhs :: proc(
	pkg: ^Package_Symtab,
	ss: ^Scope_Stack,
	src: string,
	expr: ^ast.Expr,
	file_globals: ^map[string]Type_Info = nil,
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
		if call, is_call := cur.derived_expr.(^ast.Call_Expr); is_call && pkg != nil {
			if id, is_id := call.expr.derived_expr.(^ast.Ident); is_id {
				if rets, rok := pkg.proc_returns[id.name]; rok && len(rets) > 0 {
					out := make([]Type_Info, len(rets), allocator)
					for rti, i in rets {
						out[i] = symtab_resolve_alias(pkg, rti, ss)
					}
					return out
				}
			}
		}
	}

	single := symtab_infer_expr(pkg, ss, src, expr, file_globals)
	if !type_info_is_known(single) do return nil
	out := make([]Type_Info, 1, allocator)
	out[0] = single
	return out
}

symtab_is_allocator_expr :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	ti := symtab_infer_expr(pkg, ss, src, expr)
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

@(private = "file")
extract_struct_info :: proc(pkg: ^Package_Symtab, src: string, st: ^ast.Struct_Type) -> Struct_Info {
	si := Struct_Info{
		fields      = make(map[string]Type_Info, 16),
		using_types = make([dynamic]string, 0, 2),
	}
	if st == nil || st.fields == nil do return si
	for field in st.fields.list {
		if field == nil || field.type == nil do continue
		fti := symtab_type_from_expr(pkg, src, field.type)
		is_embedded := .Using in field.flags || .Subtype in field.flags
		if is_embedded && len(fti.type_name) > 0 {
			append(&si.using_types, fti.type_name)
		}
		for name_expr in field.names {
			if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
				si.fields[id.name] = fti
			}
		}
	}
	return si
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
symtab_scan_stmt_pass1 :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt) {
	if stmt == nil do return
	#partial switch s in stmt.derived_stmt {
	case ^ast.When_Stmt:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass1(pkg, src, child)
		} else {
			symtab_scan_stmt_pass1(pkg, src, s.body)
		}
		if s.else_stmt != nil {
			if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
				for child in eblk.stmts do symtab_scan_stmt_pass1(pkg, src, child)
			} else {
				symtab_scan_stmt_pass1(pkg, src, s.else_stmt)
			}
		}

	case ^ast.Foreign_Block_Decl:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass1(pkg, src, child)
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
					new_si := extract_struct_info(pkg, src, v)
					if existing, has := &pkg.structs[id.name]; has {
						// Merge fields across platform-specific files (e.g. *_linux.odin and *_windows.odin).
						for fname, fti in new_si.fields {
							existing.fields[fname] = fti
						}
						for emb in new_si.using_types {
							append(&existing.using_types, emb)
						}
						delete(new_si.fields)
						delete(new_si.using_types)
					} else {
						pkg.structs[id.name] = new_si
					}
				case ^ast.Proc_Lit, ^ast.Proc_Group:
					pkg.defined_procs[id.name] = true
				case:
					if is_type_decl_rhs(val) {
						pkg.type_aliases[id.name] = symtab_type_from_expr(pkg, src, val)
					} else if rhs_id, is_id := val.derived_expr.(^ast.Ident); is_id {
						// Potential type alias `Alias :: Other_Struct` (resolved lazily if Other_Struct is a type).
						pkg.type_aliases[id.name] = Type_Info{type_name = rhs_id.name}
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
proc_return_types :: proc(pkg: ^Package_Symtab, src: string, pt: ^ast.Proc_Type, allocator := context.allocator) -> []Type_Info {
	if pt == nil || pt.results == nil || len(pt.results.list) == 0 do return nil
	slots := make([dynamic]Type_Info, 0, len(pt.results.list), allocator)
	any_known := false
	for field in pt.results.list {
		if field == nil do continue
		if field.type != nil {
			ti := symtab_type_from_expr(pkg, src, field.type)
			if type_info_is_known(ti) do any_known = true
			count := max(1, len(field.names))
			for _ in 0..<count {
				append(&slots, ti)
			}
		} else {
			// Unnamed results are stored in `field.names` by core:odin/parser.
			for name_expr in field.names {
				ti := symtab_type_from_expr(pkg, src, name_expr)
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
symtab_set_proc_returns :: proc(pkg: ^Package_Symtab, name: string, rets: []Type_Info) {
	if len(rets) == 0 do return
	if prev, has_prev := pkg.proc_returns[name]; has_prev {
		delete(prev)
	}
	pkg.proc_returns[name] = rets
}

@(private = "file")
symtab_scan_stmt_pass2 :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt) {
	if stmt == nil do return
	#partial switch s in stmt.derived_stmt {
	case ^ast.When_Stmt:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass2(pkg, src, child)
		} else {
			symtab_scan_stmt_pass2(pkg, src, s.body)
		}
		if s.else_stmt != nil {
			if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
				for child in eblk.stmts do symtab_scan_stmt_pass2(pkg, src, child)
			} else {
				symtab_scan_stmt_pass2(pkg, src, s.else_stmt)
			}
		}

	case ^ast.Foreign_Block_Decl:
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts do symtab_scan_stmt_pass2(pkg, src, child)
		}

	case ^ast.Value_Decl:
		if s.type == nil && len(s.values) == 1 && len(s.names) > 1 {
			rets := symtab_infer_multi_rhs(pkg, nil, src, s.values[0])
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
					rets := proc_return_types(pkg, src, pl.type)
					symtab_set_proc_returns(pkg, id.name, rets)
					continue
				}
				if is_type_decl_rhs(s.values[idx]) {
					continue
				}
			}

			if s.type != nil {
				if pt, is_pt := s.type.derived_expr.(^ast.Proc_Type); is_pt && !s.is_mutable {
					rets := proc_return_types(pkg, src, pt)
					symtab_set_proc_returns(pkg, id.name, rets)
					continue
				}
				ti := symtab_type_from_expr(pkg, src, s.type)
				if type_info_is_known(ti) {
					pkg.globals[id.name] = ti
				}
			} else if idx < len(s.values) && s.values[idx] != nil {
				ti := symtab_infer_expr(pkg, nil, src, s.values[idx])
				if type_info_is_known(ti) {
					pkg.globals[id.name] = ti
				}
			}
		}
	}
}

symtab_build :: proc(pkg: ^Package_Symtab, files: []^ast.File) {
	// Pass 1: collect structs, type aliases, top-level names, and defined procedures across all package files.
	for file in files {
		if file == nil do continue
		for decl in file.decls {
			symtab_scan_stmt_pass1(pkg, file.src, decl)
		}
	}

	// Pass 2: resolve globals and procedure return types using the complete package type table.
	for file in files {
		if file == nil do continue
		for decl in file.decls {
			symtab_scan_stmt_pass2(pkg, file.src, decl)
		}
	}
}

// Binds all fields of a struct (including its embedded `using` structs) into the current scope.
scope_bind_struct_using :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, struct_name: string, depth := 0) {
	if pkg == nil || ss == nil || len(struct_name) == 0 || depth > 6 do return
	si, ok := pkg.structs[struct_name]
	if !ok do return
	for fname, fti in si.fields {
		scope_set(ss, fname, symtab_resolve_alias(pkg, fti))
	}
	for emb in si.using_types {
		if emb == struct_name do continue
		scope_bind_struct_using(pkg, ss, emb, depth + 1)
	}
}

// Collects top-level globals declared in a single file so platform-specific files
// that share a global name (e.g. `sys: Linux_State` vs `sys: Windows_State`) resolve locally first.
symtab_scan_file_globals :: proc(pkg: ^Package_Symtab, file: ^ast.File, out: ^map[string]Type_Info) {
	if file == nil || out == nil do return
	scan_stmt :: proc(pkg: ^Package_Symtab, src: string, stmt: ^ast.Stmt, out: ^map[string]Type_Info) {
		if stmt == nil do return
		#partial switch s in stmt.derived_stmt {
		case ^ast.When_Stmt:
			if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
				for child in blk.stmts do scan_stmt(pkg, src, child, out)
			} else {
				scan_stmt(pkg, src, s.body, out)
			}
			if s.else_stmt != nil {
				if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
					for child in eblk.stmts do scan_stmt(pkg, src, child, out)
				} else {
					scan_stmt(pkg, src, s.else_stmt, out)
				}
			}
		case ^ast.Value_Decl:
			if s.type == nil && len(s.values) == 1 && len(s.names) > 1 {
				rets := symtab_infer_multi_rhs(pkg, nil, src, s.values[0], out)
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
					ti := symtab_type_from_expr(pkg, src, s.type)
					if type_info_is_known(ti) {
						out^[id.name] = ti
					}
				} else if idx < len(s.values) && s.values[idx] != nil {
					ti := symtab_infer_expr(pkg, nil, src, s.values[idx], out)
					if type_info_is_known(ti) {
						out^[id.name] = ti
					}
				}
			}
		}
	}
	for decl in file.decls {
		scan_stmt(pkg, file.src, decl, out)
	}
}

// Binds procedure parameters and named results into the current scope frame.
scope_bind_proc_sig :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, pt: ^ast.Proc_Type) {
	if pt == nil do return
	bind_fl :: proc(pkg: ^Package_Symtab, ss: ^Scope_Stack, src: string, fl: ^ast.Field_List) {
		if fl == nil do return
		for field in fl.list {
			if field == nil do continue
			ti: Type_Info
			if field.type != nil {
				ti = symtab_type_from_expr(pkg, src, field.type, ss)
			} else if field.default_value != nil {
				ti = symtab_infer_expr(pkg, ss, src, field.default_value)
			}
			if !type_info_is_known(ti) do continue
			for name_expr in field.names {
				if id, ok := name_expr.derived_expr.(^ast.Ident); ok {
					scope_set(ss, id.name, ti)
				}
			}
			if .Using in field.flags && len(ti.type_name) > 0 {
				scope_bind_struct_using(pkg, ss, ti.type_name)
			}
		}
	}
	bind_fl(pkg, ss, src, pt.params)
	bind_fl(pkg, ss, src, pt.results)
}
