package odin2fm

import "core:fmt"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Diagnostic :: struct {
	file:   string,
	line:   int,
	col:    int,
	kind:   string,
	detail: string,
}

Translate_Stats :: struct {
	files_parsed:     int,
	parse_errors:     int,
	lines_converted:  int,
	assets_copied:    int,
	tests_skipped:    int,
	tests_split:      int,
	rule_counts:      map[string]int,
	unmapped_imports: map[string]int,
	flagged_counts:   map[string]int,
	diagnostics:      [dynamic]Diagnostic,
	owned_strings:    [dynamic]string,
}

Translate_Options :: struct {
	import_map:      map[string]Import_Map_Entry,
	skip_tests:      bool,
	split_tests_dir: string,
}

Source_Input :: struct {
	filename: string,
	src:      string,
}

stats_init :: proc(s: ^Translate_Stats, allocator := context.allocator) {
	s.rule_counts = make(map[string]int, 64, allocator)
	s.unmapped_imports = make(map[string]int, 64, allocator)
	s.flagged_counts = make(map[string]int, 64, allocator)
	s.diagnostics = make([dynamic]Diagnostic, 0, 256, allocator)
	s.owned_strings = make([dynamic]string, 0, 256, allocator)
}

stats_destroy :: proc(s: ^Translate_Stats) {
	delete(s.rule_counts)
	delete(s.unmapped_imports)
	delete(s.flagged_counts)
	delete(s.diagnostics)
	for str in s.owned_strings {
		delete(str)
	}
	delete(s.owned_strings)
}

@(private = "file")
stats_own :: proc(s: ^Translate_Stats, text: string) -> string {
	cloned := strings.clone(text)
	append(&s.owned_strings, cloned)
	return cloned
}

@(private = "file")
inc_rule :: proc(s: ^Translate_Stats, key: string) {
	if s == nil do return
	if key in s.rule_counts {
		s.rule_counts[key] += 1
	} else {
		s.rule_counts[stats_own(s, key)] = 1
	}
}

@(private = "file")
record_flag :: proc(s: ^Translate_Stats, file: string, pos: tokenizer.Pos, kind: string, detail: string) {
	if s == nil do return
	if kind in s.flagged_counts {
		s.flagged_counts[kind] += 1
	} else {
		s.flagged_counts[stats_own(s, kind)] = 1
	}
	append(&s.diagnostics, Diagnostic{
		file   = stats_own(s, file),
		line   = pos.line,
		col    = pos.column,
		kind   = stats_own(s, kind),
		detail = stats_own(s, detail),
	})
}

@(private = "file")
record_unmapped_import :: proc(s: ^Translate_Stats, file: string, pos: tokenizer.Pos, imp_path: string) {
	if s == nil do return
	if imp_path in s.unmapped_imports {
		s.unmapped_imports[imp_path] += 1
	} else {
		s.unmapped_imports[stats_own(s, imp_path)] = 1
	}
	append(&s.diagnostics, Diagnostic{
		file   = stats_own(s, file),
		line   = pos.line,
		col    = pos.column,
		kind   = "unmapped_import",
		detail = stats_own(s, imp_path),
	})
}

@(private = "file")
Rewriter :: struct {
	src:                    string,
	filename:               string,
	opts:                   ^Translate_Options,
	stats:                  ^Translate_Stats,
	pkg:                    ^Package_Symtab,
	scopes:                 Scope_Stack,
	edits:                  Edit_List,
	scratch:                [dynamic]string, // heap strings referenced by edits, freed after apply
	collections_alias:      string,
	has_collections_import: bool,
	used_collections:       bool,
	math_aliases:           map[string]bool,
	runtime_aliases:        map[string]bool,
}

@(private = "file")
rewriter_owned :: proc(r: ^Rewriter, s: string) -> string {
	append(&r.scratch, s)
	return s
}

@(private = "file")
rewriter_destroy :: proc(r: ^Rewriter) {
	edit_list_destroy(&r.edits)
	scope_stack_destroy(&r.scopes)
	delete(r.math_aliases)
	delete(r.runtime_aliases)
	for s in r.scratch {
		delete(s)
	}
	delete(r.scratch)
}

@(private = "file")
is_builtin_unshadowed :: proc(r: ^Rewriter, name: string) -> bool {
	if scope_has_local(&r.scopes, name) do return false
	if r.pkg != nil {
		if name in r.pkg.defined_procs || name in r.pkg.globals {
			return false
		}
	}
	return true
}

@(private = "file")
scan_file_imports :: proc(r: ^Rewriter, file: ^ast.File) {
	r.math_aliases = make(map[string]bool, 4)
	r.runtime_aliases = make(map[string]bool, 4)

	used_aliases := make(map[string]bool, len(file.imports) + 4, context.temp_allocator)

	for imp in file.imports {
		if imp == nil do continue
		raw_path := unquote_string(imp.relpath.text)
		alias := imp.name.text
		if len(alias) == 0 {
			if r.opts != nil {
				if entry, ok := r.opts.import_map[raw_path]; ok && len(entry.default_alias) > 0 {
					alias = entry.default_alias
				} else {
					alias = import_path_default_alias(raw_path)
				}
			} else {
				alias = import_path_default_alias(raw_path)
			}
		}
		used_aliases[alias] = true

		if raw_path == "formula:collections" {
			r.has_collections_import = true
			r.collections_alias = alias
		} else if raw_path == "core:math" {
			r.math_aliases[alias] = true
		} else if raw_path == "base:runtime" {
			r.runtime_aliases[alias] = true
		}
	}

	if !r.has_collections_import {
		candidates := [?]string{"collections", "fm_collections", "fm_collections_"}
		chosen := "fm_collections_"
		for cand in candidates {
			if file.pkg_name == cand do continue
			if cand in used_aliases do continue
			if r.pkg != nil && cand in r.pkg.top_names do continue
			chosen = cand
			break
		}
		r.collections_alias = chosen
	}
}

@(private = "file")
inject_collections_import :: proc(r: ^Rewriter, file: ^ast.File) {
	if !r.used_collections || r.has_collections_import do return

	var_import: string
	if r.collections_alias == "collections" {
		var_import = `import "formula:collections"`
	} else {
		var_import = fmt.tprintf(`import %s "formula:collections"`, r.collections_alias)
	}

	last_imp: ^ast.Import_Decl
	for decl in file.decls {
		if imp, ok := decl.derived_stmt.(^ast.Import_Decl); ok {
			last_imp = imp
		}
	}

	if last_imp != nil {
		_, line_end := line_span_at(r.src, last_imp.end.offset)
		ins: string
		if line_end == len(r.src) && (line_end == 0 || r.src[line_end - 1] != '\n') {
			ins = rewriter_owned(r, fmt.aprintf("\n%s\n", var_import))
		} else {
			ins = rewriter_owned(r, fmt.aprintf("%s\n", var_import))
		}
		edit_open(&r.edits, line_end, ins, 0)
		inc_rule(r.stats, "auto_import_collections")
		return
	}

	if file.pkg_decl != nil {
		_, line_end := line_span_at(r.src, file.pkg_decl.end.offset)
		ins: string
		if line_end == len(r.src) && (line_end == 0 || r.src[line_end - 1] != '\n') {
			ins = rewriter_owned(r, fmt.aprintf("\n\n%s\n", var_import))
		} else {
			ins = rewriter_owned(r, fmt.aprintf("\n%s\n", var_import))
		}
		edit_open(&r.edits, line_end, ins, 0)
		inc_rule(r.stats, "auto_import_collections")
	}
}

@(private = "file")
is_simple_postfix_expr :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch _ in expr.derived_expr {
	case ^ast.Ident, ^ast.Selector_Expr, ^ast.Index_Expr, ^ast.Call_Expr, ^ast.Paren_Expr:
		return true
	}
	return false
}

// Formats an already-visited container expression as a pointer argument (`&a`, or `p` if already a pointer / `p^`).
@(private = "file")
ptr_arg_text :: proc(r: ^Rewriter, expr: ^ast.Expr, ti: Type_Info) -> string {
	if expr == nil do return ""
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return ptr_arg_text(r, e.expr, ti)
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			return edits_apply_range(r.src, expr.pos.offset, expr.end.offset, &r.edits, context.temp_allocator)
		}
	case ^ast.Deref_Expr:
		// `p^` -> `p` directly because `p` is already a pointer to the container.
		return edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
	}
	inner := edits_apply_range(r.src, expr.pos.offset, expr.end.offset, &r.edits, context.temp_allocator)
	if ti.is_ptr {
		return inner
	}
	if is_simple_postfix_expr(expr) {
		return fmt.tprintf("&%s", inner)
	}
	return fmt.tprintf("&(%s)", inner)
}

// Formats an already-visited expression for field access (`x.count` / `x.capacity`).
@(private = "file")
postfix_base_text :: proc(r: ^Rewriter, expr: ^ast.Expr) -> string {
	if expr == nil do return ""
	if d, is_d := expr.derived_expr.(^ast.Deref_Expr); is_d {
		inner := edits_apply_range(r.src, d.expr.pos.offset, d.expr.end.offset, &r.edits, context.temp_allocator)
		if is_simple_postfix_expr(d.expr) {
			return inner
		}
		return fmt.tprintf("(%s)", inner)
	}
	inner := edits_apply_range(r.src, expr.pos.offset, expr.end.offset, &r.edits, context.temp_allocator)
	if is_simple_postfix_expr(expr) {
		return inner
	}
	return fmt.tprintf("(%s)", inner)
}

@(private = "file")
map_math_call :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "floor":  return "floor_f64", true
	case "ceil":   return "ceiling_f64", true
	case "round":  return "round_f64", true
	case "trunc":  return "truncate_f64", true
	case "sqrt":   return "square_root", true
	case "abs":    return "absolute", true
	case "sin":    return "sin_f64", true
	case "cos":    return "cos_f64", true
	case "tan":    return "tan_f64", true
	case "sincos": return "sincos_f64", true
	case "atan":   return "atan_f64", true
	case "atan2":  return "atan2_f64", true
	case "asin":   return "asin_f64", true
	case "acos":   return "acos_f64", true
	case "pow":    return "pow_f64", true
	case "exp":    return "exp_f64", true
	case "ln":     return "log_f64", true
	case "log2":   return "log2_f64", true
	case "log10":  return "log10_f64", true
	}
	return "", false
}

@(private = "file")
is_primitive_type_name :: proc(name: string) -> bool {
	switch name {
	case "bool", "b8", "b16", "b32", "b64",
	     "int", "uint", "uintptr", "byte", "rune", "string", "cstring", "rawptr",
	     "i8", "i16", "i32", "i64", "i128",
	     "u8", "u16", "u32", "u64", "u128",
	     "f16", "f32", "f64":
		return true
	}
	return false
}

// Built-in compiler attributes recognized directly by Formula v0.5.1's parser.
@(private = "file")
is_formula_builtin_attr :: proc(name: string) -> bool {
	switch name {
	case "export", "test", "static", "require_results", "rodata", "private",
	     "cold", "inline", "no_inline", "force_inline", "force_no_inline",
	     "require", "thread_local", "init", "fini":
		return true
	}
	return false
}

// Key-value compiler attributes kept for Formula v0.5.1.
@(private = "file")
is_formula_kept_kv_attr :: proc(name: string) -> bool {
	switch name {
	case "private", "link_name", "link_prefix", "default_calling_convention":
		return true
	}
	return false
}

// Finds the exact byte span of a line starting at offset, including its trailing newline if any.
@(private = "file")
line_span_at :: proc(src: string, offset: int) -> (start, end: int) {
	start = clamp(offset, 0, len(src))
	for start > 0 && src[start - 1] != '\n' {
		start -= 1
	}
	end = clamp(offset, 0, len(src))
	for end < len(src) && src[end] != '\n' {
		end += 1
	}
	if end < len(src) && src[end] == '\n' {
		end += 1
	}
	return start, end
}

// Finds a literal substring inside src[lo:hi], skipping // and /* */ comments and string literals.
@(private = "file")
find_token_in_span :: proc(src: string, lo, hi: int, needle: string) -> int {
	a := clamp(lo, 0, len(src))
	b := clamp(hi, a, len(src))
	if len(needle) == 0 || b - a < len(needle) do return -1

	i := a
	for i + len(needle) <= b {
		ch := src[i]
		if ch == '/' && i + 1 < b && src[i + 1] == '/' {
			i += 2
			for i < b && src[i] != '\n' do i += 1
			continue
		}
		if ch == '/' && i + 1 < b && src[i + 1] == '*' {
			depth := 1
			i += 2
			for i < b && depth > 0 {
				if src[i] == '/' && i + 1 < b && src[i + 1] == '*' {
					depth += 1
					i += 2
				} else if src[i] == '*' && i + 1 < b && src[i + 1] == '/' {
					depth -= 1
					i += 2
				} else {
					i += 1
				}
			}
			continue
		}
		if ch == '"' {
			if needle[0] == '"' && src[i:i + len(needle)] == needle {
				return i
			}
			i += 1
			for i < b && src[i] != '"' {
				if src[i] == '\\' && i + 1 < b {
					i += 2
				} else {
					i += 1
				}
			}
			if i < b do i += 1
			continue
		}
		if ch == '`' {
			i += 1
			for i < b && src[i] != '`' do i += 1
			if i < b do i += 1
			continue
		}
		if src[i:i + len(needle)] == needle {
			// Check identifier boundary when needle starts/ends with an identifier char.
			ok_left := true
			ok_right := true
			if is_ident_char(needle[0]) && i > a && is_ident_char(src[i - 1]) {
				ok_left = false
			}
			end_idx := i + len(needle)
			if is_ident_char(needle[len(needle) - 1]) && end_idx < b && is_ident_char(src[end_idx]) {
				ok_right = false
			}
			if ok_left && ok_right {
				return i
			}
		}
		i += 1
	}
	return -1
}

@(private = "file")
is_ident_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

// Strips a token plus one adjacent space if present, keeping comments intact.
@(private = "file")
strip_token_in_span :: proc(r: ^Rewriter, lo, hi: int, needle: string, depth: int) -> bool {
	idx := find_token_in_span(r.src, lo, hi, needle)
	if idx < 0 do return false
	end := idx + len(needle)
	if end < len(r.src) && (r.src[end] == ' ' || r.src[end] == '\t') {
		end += 1
	} else if idx > lo && (r.src[idx - 1] == ' ' || r.src[idx - 1] == '\t') {
		idx -= 1
	}
	edit_replace(&r.edits, idx, end, "", depth)
	return true
}

@(private = "file")
unquote_string :: proc(raw: string) -> string {
	if len(raw) >= 2 && ((raw[0] == '"' && raw[len(raw) - 1] == '"') || (raw[0] == '`' && raw[len(raw) - 1] == '`')) {
		return raw[1:len(raw) - 1]
	}
	return raw
}

// Parses a simple non-negative integer literal expression (for [?]T{...} keyed index computation).
@(private = "file")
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

// Computes exact array length for `[?]T{...}` when all element indices are statically known from the AST.
@(private = "file")
compute_inferred_array_len :: proc(elems: []^ast.Expr) -> (length: int, ok: bool) {
	cur := 0
	max_len := 0
	for elem in elems {
		if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
			// Check for integer key or integer range key (lo..=hi / lo..<hi).
			if bin, is_bin := fv.field.derived_expr.(^ast.Binary_Expr); is_bin {
				if bin.op.kind == .Range_Full || bin.op.kind == .Range_Half {
					_, lo_ok := eval_simple_int(bin.left)
					hi, hi_ok := eval_simple_int(bin.right)
					if !lo_ok || !hi_ok do return 0, false
					if bin.op.kind == .Range_Full {
						cur = hi + 1
					} else {
						cur = hi
					}
					if cur > max_len do max_len = cur
					continue
				}
			}
			k, k_ok := eval_simple_int(fv.field)
			if !k_ok do return 0, false
			cur = k + 1
			if cur > max_len do max_len = cur
		} else {
			cur += 1
			if cur > max_len do max_len = cur
		}
	}
	return max_len, true
}

@(private = "file")
rewrite_file_tags :: proc(r: ^Rewriter, file: ^ast.File) {
	for tag in file.tags {
		text := strings.trim_space(tag.text)
		if strings.has_prefix(text, "#+vet") || strings.has_prefix(text, "#+feature") {
			ls, le := line_span_at(r.src, tag.pos.offset)
			edit_replace(&r.edits, ls, le, "", 0)
			inc_rule(r.stats, "strip_odin_file_tag")
		} else if strings.has_prefix(text, "#+private") {
			rest := strings.trim_space(text[len("#+private"):])
			if rest == "package" {
				edit_replace(&r.edits, tag.pos.offset, tag.pos.offset + len(tag.text), "#+private", 0)
				inc_rule(r.stats, "normalize_private_package_tag")
			} else {
				inc_rule(r.stats, "keep_private_file_tag")
			}
		} else if strings.has_prefix(text, "#+build") {
			inc_rule(r.stats, "keep_build_tag")
		}
	}
}

@(private = "file")
rewrite_package_decl :: proc(r: ^Rewriter, pkg: ^ast.Package_Decl) {
	if pkg == nil do return
	start := pkg.token.pos.offset
	end := start + len(pkg.token.text)
	if start >= 0 && end <= len(r.src) && r.src[start:end] == "package" {
		edit_replace(&r.edits, start, end, "module", 0)
		inc_rule(r.stats, "package_to_module")
	}
}

@(private = "file")
rewrite_import_decl :: proc(r: ^Rewriter, imp: ^ast.Import_Decl, depth: int) {
	if imp == nil do return

	if imp.is_using {
		// Formula does not support `using import`.
		if strip_token_in_span(r, imp.pos.offset, imp.import_tok.pos.offset, "using", depth) {
			inc_rule(r.stats, "strip_using_import")
			record_flag(r.stats, r.filename, imp.pos, "using_import", imp.fullpath)
		}
	}

	raw_path := unquote_string(imp.relpath.text)
	if r.opts != nil {
		if entry, found := r.opts.import_map[raw_path]; found {
			new_lit := rewriter_owned(r, fmt.aprintf("\"%s\"", entry.formula_path))
			path_start := imp.relpath.pos.offset
			path_end := path_start + len(imp.relpath.text)
			edit_replace(&r.edits, path_start, path_end, new_lit, depth)
			inc_rule(r.stats, "map_import")

			// Preserve implicit Odin package alias when Formula's module folder name differs.
			if len(imp.name.text) == 0 {
				formula_default := import_path_default_alias(entry.formula_path)
				if entry.default_alias != formula_default && len(entry.default_alias) > 0 {
					alias_insert := rewriter_owned(r, fmt.aprintf("%s ", entry.default_alias))
					edit_open(&r.edits, path_start, alias_insert, depth)
					inc_rule(r.stats, "insert_import_alias")
				}
			}
			return
		}
	}

	if !import_is_native_or_local(raw_path) {
		record_unmapped_import(r.stats, r.filename, imp.relpath.pos, raw_path)
	}
}

@(private = "file")
rewrite_attributes :: proc(r: ^Rewriter, attrs: []^ast.Attribute, depth: int) {
	for attr in attrs {
		if attr == nil do continue
		rewrite_single_attribute(r, attr, depth)
	}
}

@(private = "file")
rewrite_single_attribute :: proc(r: ^Rewriter, attr: ^ast.Attribute, depth: int) {
	if len(attr.elems) == 0 do return

	kept := make([dynamic]string, 0, len(attr.elems), context.temp_allocator)
	modified := false

	for elem in attr.elems {
		if elem == nil do continue
		#partial switch e in elem.derived_expr {
		case ^ast.Ident:
			if is_formula_builtin_attr(e.name) {
				append(&kept, e.name)
				inc_rule(r.stats, fmt.tprintf("attr_keep_%s", e.name))
			} else {
				modified = true
				inc_rule(r.stats, "attr_strip_unknown")
				record_flag(r.stats, r.filename, e.pos, "stripped_attribute", e.name)
			}
		case ^ast.Field_Value:
			key_name := ""
			if id, ok := e.field.derived_expr.(^ast.Ident); ok {
				key_name = id.name
			}
			if key_name == "private" {
				if lit, ok := e.value.derived_expr.(^ast.Basic_Lit); ok {
					val := unquote_string(lit.tok.text)
					if val == "package" {
						append(&kept, "private")
						modified = true
						inc_rule(r.stats, "attr_private_package_to_private")
					} else {
						append(&kept, r.src[elem.pos.offset:elem.end.offset])
						inc_rule(r.stats, "attr_keep_private_file")
					}
				} else {
					append(&kept, r.src[elem.pos.offset:elem.end.offset])
				}
			} else if key_name == "default_calling_convention" {
				if lit, ok := e.value.derived_expr.(^ast.Basic_Lit); ok {
					val := unquote_string(lit.tok.text)
					if val == "stdcall" {
						append(&kept, `default_calling_convention = "win64"`)
						modified = true
						inc_rule(r.stats, "calling_conv_stdcall_to_win64")
					} else {
						append(&kept, r.src[elem.pos.offset:elem.end.offset])
						inc_rule(r.stats, "attr_keep_default_cc")
					}
				} else {
					append(&kept, r.src[elem.pos.offset:elem.end.offset])
				}
			} else if is_formula_kept_kv_attr(key_name) {
				append(&kept, r.src[elem.pos.offset:elem.end.offset])
				inc_rule(r.stats, "attr_keep_kv")
			} else {
				// Odin-only key-value attribute (deprecated, optimization_mode, disabled, deferred_*, etc.).
				modified = true
				inc_rule(r.stats, "attr_strip_odin_kv")
				record_flag(r.stats, r.filename, elem.pos, "stripped_attribute", key_name)
			}
		case:
			modified = true
			inc_rule(r.stats, "attr_strip_expr")
			record_flag(r.stats, r.filename, elem.pos, "stripped_attribute", r.src[elem.pos.offset:elem.end.offset])
		}
	}

	if !modified do return

	if len(kept) == 0 {
		// Remove entire attribute, including its own line if nothing else is on the line.
		a_start := attr.pos.offset
		a_end := attr.end.offset
		ls, le := line_span_at(r.src, a_start)
		only_ws_before := len(strings.trim_space(r.src[ls:a_start])) == 0
		after_end := le
		if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
		only_ws_after := a_end <= after_end && len(strings.trim_space(r.src[a_end:after_end])) == 0
		if only_ws_before && only_ws_after {
			edit_replace(&r.edits, ls, le, "", depth)
		} else {
			if a_end < len(r.src) && (r.src[a_end] == ' ' || r.src[a_end] == '\t') {
				a_end += 1
			}
			edit_replace(&r.edits, a_start, a_end, "", depth)
		}
		return
	}

	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "@(")
	for item, idx in kept {
		if idx > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, item)
	}
	strings.write_byte(&b, ')')
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, attr.pos.offset, attr.end.offset, rep, depth)
}

@(private = "file")
rewrite_calling_convention :: proc(r: ^Rewriter, pt: ^ast.Proc_Type, depth: int) {
	if pt == nil do return
	cc, is_str := pt.calling_convention.(string)
	if !is_str do return
	unq := unquote_string(cc)
	if unq == "stdcall" || unq == "fastcall" {
		search_lo := pt.tok.pos.offset + len(pt.tok.text)
		search_hi := pt.end.offset
		if pt.params != nil && pt.params.open.offset > search_lo {
			search_hi = pt.params.open.offset
		}
		idx := find_token_in_span(r.src, search_lo, search_hi, cc)
		if idx >= 0 {
			edit_replace(&r.edits, idx, idx + len(cc), `"win64"`, depth)
			inc_rule(r.stats, "calling_conv_stdcall_to_win64")
		}
	} else if unq == "c" || unq == "cdecl" || unq == "system" || unq == "contextless" || unq == "sysv" || unq == "win64" {
		// Supported directly by Formula v0.5.1.
	} else if len(unq) > 0 && unq != "odin" {
		record_flag(r.stats, r.filename, pt.pos, "unknown_calling_convention", unq)
	}
}

@(private = "file")
strip_proc_type_tags :: proc(r: ^Rewriter, pt: ^ast.Proc_Type, depth: int) {
	if pt == nil || pt.tags == {} do return
	lo := pt.pos.offset
	if pt.results != nil && pt.results.end.offset > lo {
		lo = pt.results.end.offset
	} else if pt.params != nil && pt.params.close.offset > lo {
		lo = pt.params.close.offset + 1
	}
	hi := pt.end.offset
	if .Optional_Ok in pt.tags {
		if strip_token_in_span(r, lo, hi, "#optional_ok", depth) {
			inc_rule(r.stats, "strip_proc_type_tag")
		}
	}
	if .Optional_Allocator_Error in pt.tags {
		if strip_token_in_span(r, lo, hi, "#optional_allocator_error", depth) {
			inc_rule(r.stats, "strip_proc_type_tag")
		}
	}
	if .Bounds_Check in pt.tags {
		if strip_token_in_span(r, lo, hi, "#bounds_check", depth) {
			inc_rule(r.stats, "strip_proc_type_tag")
		}
	}
	if .No_Bounds_Check in pt.tags {
		if strip_token_in_span(r, lo, hi, "#no_bounds_check", depth) {
			inc_rule(r.stats, "strip_proc_type_tag")
		}
	}
}

// Rewrites an identifier if it collides with a Formula keyword that is not an Odin keyword.
@(private = "file")
check_identifier_collision :: proc(r: ^Rewriter, id: ^ast.Ident, depth: int) {
	if id == nil do return
	// `push_context` is a keyword in Formula but a plain identifier in Odin.
	if id.name == "push_context" {
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "push_context_", depth)
		inc_rule(r.stats, "rename_formula_keyword_ident")
	}
}

// Rewrites float literals that Formula's lexer rejects (e.g. `1.` -> `1.0`, `.5` -> `0.5`).
@(private = "file")
check_basic_lit :: proc(r: ^Rewriter, lit: ^ast.Basic_Lit, depth: int) {
	if lit == nil do return
	if lit.tok.kind == .Float {
		text := lit.tok.text
		if len(text) >= 2 && text[len(text) - 1] == '.' {
			rep := rewriter_owned(r, fmt.aprintf("%s0", text))
			edit_replace(&r.edits, lit.pos.offset, lit.end.offset, rep, depth)
			inc_rule(r.stats, "normalize_trailing_dot_float")
		} else if len(text) >= 2 && text[0] == '.' {
			rep := rewriter_owned(r, fmt.aprintf("0%s", text))
			edit_replace(&r.edits, lit.pos.offset, lit.end.offset, rep, depth)
			inc_rule(r.stats, "normalize_leading_dot_float")
		} else if strings.has_prefix(text, "0h") || strings.has_prefix(text, "0H") {
			// Odin exact-bits hex float literal (`0h7ff8_0000_0000_0000`) -> Formula `transmute(f64)u64(0x...)` or `transmute(f32)u32(0x...)`.
			hex_body := text[2:]
			digit_count := 0
			for i := 0; i < len(hex_body); i += 1 {
				if hex_body[i] != '_' do digit_count += 1
			}
			rep: string
			if digit_count <= 8 {
				rep = rewriter_owned(r, fmt.aprintf("transmute(f32)u32(0x%s)", hex_body))
			} else {
				rep = rewriter_owned(r, fmt.aprintf("transmute(f64)u64(0x%s)", hex_body))
			}
			edit_replace(&r.edits, lit.pos.offset, lit.end.offset, rep, depth)
			inc_rule(r.stats, "hex_float_to_transmute")
		}
	} else if lit.tok.kind == .Imag {
		record_flag(r.stats, r.filename, lit.pos, "imaginary_literal", lit.tok.text)
	}
}

@(private = "file")
visit_field_list :: proc(r: ^Rewriter, fl: ^ast.Field_List, is_struct_fields: bool, open_lo: int, depth: int) {
	if fl == nil do return
	// Field prefix directives (`using`, `#subtype`, `#no_broadcast`, etc.) sit before field.pos.
	prefix_lo := open_lo
	if fl.open.offset > 0 && fl.open.offset + 1 > prefix_lo {
		prefix_lo = fl.open.offset + 1
	}
	for field in fl.list {
		if field == nil do continue
		prefix_hi := field.pos.offset
		if prefix_hi < prefix_lo do prefix_hi = prefix_lo

		// Handle Odin `#subtype` struct field directive -> Formula `using`.
		if .Subtype in field.flags {
			idx := find_token_in_span(r.src, prefix_lo, prefix_hi, "#subtype")
			if idx >= 0 {
				edit_replace(&r.edits, idx, idx + len("#subtype"), "using", depth)
				inc_rule(r.stats, "subtype_to_using")
			}
		}

		// Strip Odin-only parameter directives not recognized by Formula's parse_param_list.
		if .No_Broadcast in field.flags {
			if strip_token_in_span(r, prefix_lo, prefix_hi, "#no_broadcast", depth) {
				inc_rule(r.stats, "strip_field_directive")
			}
		}
		if .No_Capture in field.flags {
			if strip_token_in_span(r, prefix_lo, prefix_hi, "#no_capture", depth) {
				inc_rule(r.stats, "strip_field_directive")
			}
		}
		if .Const in field.flags {
			if strip_token_in_span(r, prefix_lo, prefix_hi, "#const", depth) {
				inc_rule(r.stats, "strip_field_directive")
			}
		}

		// If a struct field uses `using bits: bit_field u8 { ... }`, strip `using` because
		// Formula lowers the field type to the backing integer type (`u8`).
		if is_struct_fields && .Using in field.flags && field.type != nil {
			if _, is_bf := field.type.derived_expr.(^ast.Bit_Field_Type); is_bf {
				if strip_token_in_span(r, prefix_lo, prefix_hi, "using", depth) {
					inc_rule(r.stats, "strip_using_on_bit_field")
				}
			}
		}

		for name in field.names {
			visit_expr(r, name, false, false, depth + 1)
		}
		visit_expr(r, field.type, true, false, depth + 1)
		visit_expr(r, field.default_value, false, false, depth + 1)

		// Annotate untyped procedure default parameters (e.g. `allocator := context.allocator`
		// -> `allocator: Allocator = context.allocator`) so Formula's checker knows the param type.
		if !is_struct_fields && field.type == nil && field.default_value != nil && len(field.names) > 0 {
			annotate_untyped_default_param(r, field, depth)
		}

		if field.end.offset > prefix_lo {
			prefix_lo = field.end.offset
		}
	}
}

@(private = "file")
annotate_untyped_default_param :: proc(r: ^Rewriter, field: ^ast.Field, depth: int) {
	def := field.default_value
	if def == nil || len(field.names) == 0 do return

	inferred_type := ""
	#partial switch d in def.derived_expr {
	case ^ast.Selector_Expr:
		if is_context_expr(d.expr) && d.field != nil {
			if d.field.name == "allocator" || d.field.name == "temp_allocator" {
				inferred_type = "Allocator"
			}
		}
	case ^ast.Basic_Directive:
		if d.name == "caller_location" {
			// Formula v0.5.1 natively supports `loc := #caller_location`.
			inc_rule(r.stats, "keep_caller_location_param")
			return
		}
	case ^ast.Comp_Lit:
		if d.type != nil {
			inferred_type = edits_apply_range(r.src, d.type.pos.offset, d.type.end.offset, &r.edits, context.temp_allocator)
		}
	case ^ast.Basic_Lit:
		#partial switch d.tok.kind {
		case .String:  inferred_type = "string"
		case .Integer: inferred_type = "int"
		case .Float:   inferred_type = "f64"
		case .Rune:    inferred_type = "rune"
		}
	case ^ast.Ident:
		if d.name == "true" || d.name == "false" {
			inferred_type = "bool"
		}
	case ^ast.Call_Expr:
		if id, ok := d.expr.derived_expr.(^ast.Ident); ok && is_primitive_type_name(id.name) {
			inferred_type = id.name
		}
	}

	if len(inferred_type) == 0 do return

	last_name := field.names[len(field.names) - 1]
	search_lo := last_name.end.offset
	search_hi := def.pos.offset
	colon_eq := find_token_in_span(r.src, search_lo, search_hi, ":=")
	if colon_eq < 0 do return

	rep := rewriter_owned(r, fmt.aprintf(": %s =", inferred_type))
	edit_replace(&r.edits, search_lo, colon_eq + 2, rep, depth)
	inc_rule(r.stats, "annotate_default_param")
}

@(private = "file")
bind_range_vars :: proc(r: ^Rewriter, vals: []^ast.Expr, container_ti: Type_Info) {
	if len(vals) == 0 do return
	extract_ident_and_ref :: proc(expr: ^ast.Expr) -> (name: string, by_ref: bool) {
		if expr == nil do return "", false
		if u, is_u := expr.derived_expr.(^ast.Unary_Expr); is_u && u.op.kind == .And {
			if id, ok := u.expr.derived_expr.(^ast.Ident); ok {
				return id.name, true
			}
			return "", true
		}
		if id, ok := expr.derived_expr.(^ast.Ident); ok {
			return id.name, false
		}
		return "", false
	}

	switch container_ti.kind {
	case .Dynamic_Array, .Slice, .Fixed_Array:
		name0, ref0 := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			elem_ti := symtab_elem_type(r.pkg, container_ti)
			if ref0 do elem_ti.is_ptr = true
			scope_set(&r.scopes, name0, elem_ti)
		}
	case .Map:
		key_ti, val_ti := symtab_map_kv_types(r.pkg, container_ti)
		name0, ref0 := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			if ref0 do key_ti.is_ptr = true
			scope_set(&r.scopes, name0, key_ti)
		}
		if len(vals) >= 2 {
			name1, ref1 := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				if ref1 do val_ti.is_ptr = true
				scope_set(&r.scopes, name1, val_ti)
			}
		}
	case .Other:
		// Register names with empty Type_Info so shadowing of outer locals/globals is still tracked.
		for v in vals {
			name, _ := extract_ident_and_ref(v)
			if len(name) > 0 {
				scope_set(&r.scopes, name, {})
			}
		}
	}
}

@(private = "file")
visit_stmt :: proc(r: ^Rewriter, stmt: ^ast.Stmt, is_top_level: bool, depth: int, in_control_header := false) {
	if stmt == nil do return

	#partial switch s in stmt.derived_stmt {
	case ^ast.Package_Decl:
		rewrite_package_decl(r, s)

	case ^ast.Import_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		rewrite_import_decl(r, s, depth + 1)

	case ^ast.Foreign_Import_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		for fp in s.fullpaths {
			visit_expr(r, fp, false, false, depth + 1)
		}

	case ^ast.Foreign_Block_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		visit_expr(r, s.foreign_library, false, false, depth + 1)
		// Declarations inside a foreign block are parsed with parse_declaration in Formula (like top-level).
		if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
			for child in blk.stmts {
				visit_stmt(r, child, true, depth + 1)
			}
		} else {
			visit_stmt(r, s.body, true, depth + 1)
		}

	case ^ast.Value_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		visit_value_decl(r, s, is_top_level, in_control_header, depth)

	case ^ast.Expr_Stmt:
		visit_expr(r, s.expr, false, in_control_header, depth + 1)

	case ^ast.Tag_Stmt:
		// Formula skips unknown statement directives transparently, except #bounds_check / #no_bounds_check / #partial / #reverse.
		visit_stmt(r, s.stmt, is_top_level, depth + 1, in_control_header)

	case ^ast.Assign_Stmt:
		// Handle `m[k] = v` -> `collections.map_alloc_set(&m, k, v)` when `m` is a tracked Map.
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if idx, is_idx := s.lhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, idx.expr)
				if ti.kind == .Map {
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, idx.index, false, false, depth + 1)
					visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					ptr_txt := ptr_arg_text(r, idx.expr, ti)
					key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
					val_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
					r.used_collections = true
					edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_set(%s, %s, %s)", r.collections_alias, ptr_txt, key_txt, val_txt))
					edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
					inc_rule(r.stats, "map_set")
					return
				}
			}
		}
		// Flag compound assignment on map index (`m[k] += v`) for Pass 2.
		if s.op.kind != .Eq && len(s.lhs) == 1 {
			if idx, is_idx := s.lhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, idx.expr)
				if ti.kind == .Map {
					record_flag(r.stats, r.filename, s.pos, "map_compound_assign", r.src[s.pos.offset:min(s.end.offset, s.pos.offset + 48)])
				}
			}
		}
		// Handle `v, ok = m[k]` -> `v, ok = collections.map_alloc_get(&m, k)` when `m` is a tracked Map.
		if s.op.kind == .Eq && len(s.lhs) == 2 && len(s.rhs) == 1 {
			if idx, is_idx := s.rhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, idx.expr)
				if ti.kind == .Map {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, idx.index, false, false, depth + 1)
					ptr_txt := ptr_arg_text(r, idx.expr, ti)
					key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
					r.used_collections = true
					edit_discard_range(&r.edits, idx.pos.offset, idx.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_get(%s, %s)", r.collections_alias, ptr_txt, key_txt))
					edit_replace(&r.edits, idx.pos.offset, idx.end.offset, rep, depth)
					inc_rule(r.stats, "map_get")
					return
				}
			}
		}
		for e in s.lhs {
			visit_expr(r, e, false, in_control_header, depth + 1)
		}
		for e in s.rhs {
			visit_expr(r, e, false, in_control_header, depth + 1)
		}

	case ^ast.Block_Stmt:
		if s.label != nil {
			// Formula only supports labels on `for` and `switch`, not bare blocks.
			strip_stmt_label(r, s.label, s.open.offset, depth)
			record_flag(r.stats, r.filename, s.label.pos, "labeled_block", r.src[s.label.pos.offset:s.label.end.offset])
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		for child, idx in s.stmts {
			// Formula's parser greedily treats `{` after an identifier/selector statement on the
			// previous line as a compound literal (`ident { ... }`). Insert `;` before bare blocks.
			if idx > 0 {
				if blk, is_blk := child.derived_stmt.(^ast.Block_Stmt); is_blk && !blk.uses_do && blk.label == nil {
					edit_open(&r.edits, blk.open.offset, "; ", depth + 1)
					inc_rule(r.stats, "semicolon_before_bare_block")
				}
			}
			visit_stmt(r, child, false, depth + 1)
		}

	case ^ast.If_Stmt:
		if s.label != nil {
			strip_stmt_label(r, s.label, s.if_pos.offset, depth)
			record_flag(r.stats, r.filename, s.label.pos, "labeled_if", r.src[s.label.pos.offset:s.label.end.offset])
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		visit_stmt(r, s.body, false, depth + 1)
		visit_stmt(r, s.else_stmt, false, depth + 1)

	case ^ast.When_Stmt:
		visit_expr(r, s.cond, false, true, depth + 1)
		if is_top_level {
			if blk, ok := s.body.derived_stmt.(^ast.Block_Stmt); ok {
				for child in blk.stmts {
					visit_stmt(r, child, true, depth + 1)
				}
			} else {
				visit_stmt(r, s.body, true, depth + 1)
			}
			if s.else_stmt != nil {
				if eblk, ok := s.else_stmt.derived_stmt.(^ast.Block_Stmt); ok {
					for child in eblk.stmts {
						visit_stmt(r, child, true, depth + 1)
					}
				} else {
					visit_stmt(r, s.else_stmt, true, depth + 1)
				}
			}
		} else {
			visit_stmt(r, s.body, false, depth + 1)
			visit_stmt(r, s.else_stmt, false, depth + 1)
		}

	case ^ast.Return_Stmt:
		for res in s.results {
			visit_expr(r, res, false, false, depth + 1)
		}

	case ^ast.Defer_Stmt:
		visit_stmt(r, s.stmt, false, depth + 1)

	case ^ast.For_Stmt:
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		visit_stmt(r, s.post, false, depth + 1, true)
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Range_Stmt:
		if len(s.vals) == 0 {
			// Formula requires a loop binding identifier before `in`: `for in expr` -> `for _ in expr`.
			edit_open(&r.edits, s.in_pos.offset, "_ ", depth)
			inc_rule(r.stats, "for_in_blank_var")
		}
		if len(s.vals) == 2 {
			// Formula supports `for &val, idx in s` (by-ref on first var), not `for k, &v in m` (by-ref on second var).
			if u, is_u := s.vals[1].derived_expr.(^ast.Unary_Expr); is_u && u.op.kind == .And {
				edit_replace(&r.edits, u.op.pos.offset, u.op.pos.offset + len(u.op.text), "", depth)
				inc_rule(r.stats, "strip_for_in_second_ref")
				record_flag(r.stats, r.filename, u.pos, "for_in_second_by_ref", r.src[u.pos.offset:u.end.offset])
			}
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		for v in s.vals {
			visit_expr(r, v, false, false, depth + 1)
		}
		container_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, s.expr)
		visit_expr(r, s.expr, false, true, depth + 1)
		if container_ti.kind == .Dynamic_Array && s.expr != nil {
			ptr_txt := ptr_arg_text(r, s.expr, container_ti)
			r.used_collections = true
			edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", r.collections_alias, ptr_txt))
			edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
			inc_rule(r.stats, "for_in_dynamic_array")
		} else if container_ti.kind == .Map && s.expr != nil {
			record_flag(r.stats, r.filename, s.pos, "map_for_in", r.src[s.expr.pos.offset:min(s.expr.end.offset, s.expr.pos.offset + 48)])
		}
		bind_range_vars(r, s.vals, container_ti)
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Unroll_Range_Stmt:
		// Strip `#unroll(...)` argument list if present; bare `#unroll` is transparent in Formula.
		if len(s.args) > 0 {
			if s.unroll_pos.offset < s.for_pos.offset {
				edit_replace(&r.edits, s.unroll_pos.offset, s.for_pos.offset, "", depth)
				inc_rule(r.stats, "strip_unroll_args")
			}
		}
		if s.val0 == nil {
			edit_open(&r.edits, s.in_pos.offset, "_ ", depth)
			inc_rule(r.stats, "for_in_blank_var")
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_expr(r, s.val0, false, false, depth + 1)
		visit_expr(r, s.val1, false, false, depth + 1)
		container_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, s.expr)
		visit_expr(r, s.expr, false, true, depth + 1)
		if container_ti.kind == .Dynamic_Array && s.expr != nil {
			ptr_txt := ptr_arg_text(r, s.expr, container_ti)
			r.used_collections = true
			edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", r.collections_alias, ptr_txt))
			edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
			inc_rule(r.stats, "for_in_dynamic_array")
		}
		uvals := [2]^ast.Expr{s.val0, s.val1}
		if s.val1 != nil {
			bind_range_vars(r, uvals[:2], container_ti)
		} else if s.val0 != nil {
			bind_range_vars(r, uvals[:1], container_ti)
		}
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Switch_Stmt:
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Type_Switch_Stmt:
		// Detect anonymous `switch in expr` where Odin synthesizes a blank lhs at switch_pos.
		if s.tag != nil {
			if as, ok := s.tag.derived_stmt.(^ast.Assign_Stmt); ok && as.op.kind == .In {
				if len(as.lhs) == 1 && as.lhs[0].pos.offset == s.switch_pos.offset {
					edit_open(&r.edits, as.op.pos.offset, "_ ", depth)
					inc_rule(r.stats, "switch_in_blank_var")
				}
			}
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.tag, false, depth + 1, true)
		visit_expr(r, s.expr, false, true, depth + 1)
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Case_Clause:
		for item in s.list {
			visit_expr(r, item, false, false, depth + 1)
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		for child, idx in s.body {
			if idx > 0 {
				if blk, is_blk := child.derived_stmt.(^ast.Block_Stmt); is_blk && !blk.uses_do && blk.label == nil {
					edit_open(&r.edits, blk.open.offset, "; ", depth + 1)
					inc_rule(r.stats, "semicolon_before_bare_block")
				}
			}
			visit_stmt(r, child, false, depth + 1)
		}

	case ^ast.Using_Stmt:
		for item in s.list {
			ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, item)
			if len(ti.type_name) > 0 {
				scope_bind_struct_using(r.pkg, &r.scopes, ti.type_name)
			}
		}
		if len(s.list) > 1 {
			// Formula `Stmt_Using` accepts one expression per `using` statement; split into separate statements.
			for item in s.list {
				visit_expr(r, item, false, false, depth + 1)
			}
			b := strings.builder_make(context.temp_allocator)
			for item, idx in s.list {
				if idx > 0 do strings.write_string(&b, "; ")
				strings.write_string(&b, "using ")
				item_txt := edits_apply_range(r.src, item.pos.offset, item.end.offset, &r.edits, context.temp_allocator)
				strings.write_string(&b, item_txt)
			}
			edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
			rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
			edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
			inc_rule(r.stats, "split_multi_using")
		} else {
			for item in s.list {
				visit_expr(r, item, false, false, depth + 1)
			}
		}

	case ^ast.Branch_Stmt:
		// break / continue / fallthrough — natively supported by Formula.
	}
}

@(private = "file")
strip_stmt_label :: proc(r: ^Rewriter, label: ^ast.Expr, stmt_start: int, depth: int) {
	if label == nil do return
	lo := label.pos.offset
	hi := stmt_start
	if lo >= 0 && hi > lo && hi <= len(r.src) {
		edit_replace(&r.edits, lo, hi, "", depth)
		inc_rule(r.stats, "strip_unsupported_label")
	}
}

@(private = "file")
visit_value_decl :: proc(r: ^Rewriter, vd: ^ast.Value_Decl, is_top_level: bool, in_control_header: bool, depth: int) {
	if vd == nil do return

	if is_top_level && vd.is_using {
		// Formula does not parse top-level `using` on a value/enum declaration.
		first_name_off := vd.end.offset
		if len(vd.names) > 0 do first_name_off = vd.names[0].pos.offset
		if strip_token_in_span(r, vd.pos.offset, first_name_off, "using", depth) {
			inc_rule(r.stats, "strip_top_level_using")
			record_flag(r.stats, r.filename, vd.pos, "top_level_using", r.src[vd.pos.offset:min(vd.end.offset, vd.pos.offset + 40)])
		}
	}

	for name in vd.names {
		visit_expr(r, name, false, false, depth + 1)
	}
	visit_expr(r, vd.type, true, false, depth + 1)

	// Handle `v, ok := m[k]` -> `v, ok := collections.map_alloc_get(&m, k)` when `m` is a tracked Map.
	handled_map_get := false
	if !is_top_level && vd.is_mutable && len(vd.names) == 2 && len(vd.values) == 1 {
		if idx, is_idx := vd.values[0].derived_expr.(^ast.Index_Expr); is_idx {
			map_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, idx.expr)
			if map_ti.kind == .Map {
				visit_expr(r, idx.expr, false, false, depth + 1)
				visit_expr(r, idx.index, false, false, depth + 1)
				ptr_txt := ptr_arg_text(r, idx.expr, map_ti)
				key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
				r.used_collections = true
				edit_discard_range(&r.edits, idx.pos.offset, idx.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_get(%s, %s)", r.collections_alias, ptr_txt, key_txt))
				edit_replace(&r.edits, idx.pos.offset, idx.end.offset, rep, depth)
				inc_rule(r.stats, "map_get")

				_, val_ti := symtab_map_kv_types(r.pkg, map_ti)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, val_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_map_get = true
			}
		}
	}

	if !handled_map_get {
		// Resolve inferred local types BEFORE visiting values (or from original AST) and bind AFTER visiting values
		// so `x := make([dynamic]int)` or `x := x` resolves RHS in the outer scope.
		inferred_locals: []Type_Info
		if !is_top_level {
			inferred_locals = make([]Type_Info, len(vd.names), context.temp_allocator)
			decl_ti: Type_Info
			if vd.type != nil {
				decl_ti = symtab_type_from_expr(r.pkg, r.src, vd.type)
			}
			for _, i in vd.names {
				if vd.type != nil {
					inferred_locals[i] = decl_ti
				} else if i < len(vd.values) {
					inferred_locals[i] = symtab_infer_expr(r.pkg, &r.scopes, r.src, vd.values[i])
				}
			}
		}

		for val in vd.values {
			// Check whether this is a top-level type alias `Name :: SomeType` or proc/struct/enum/union.
			visit_expr(r, val, false, in_control_header, depth + 1)
		}

		if !is_top_level {
			for name, i in vd.names {
				if id, ok := name.derived_expr.(^ast.Ident); ok {
					scope_set(&r.scopes, id.name, inferred_locals[i])
					if vd.is_using && len(inferred_locals[i].type_name) > 0 {
						scope_bind_struct_using(r.pkg, &r.scopes, inferred_locals[i].type_name)
					}
				}
			}
		}
	}

	// Formula's top-level `parse_declaration_body` expects a single identifier per declaration.
	// Split multi-name top-level declarations (e.g. `a, b: int` or `A, B :: 1, 2`) cleanly.
	if is_top_level && len(vd.names) > 1 {
		// Determine leading indentation from the first name's line.
		first_off := vd.names[0].pos.offset
		ls, _ := line_span_at(r.src, first_off)
		indent := r.src[ls:first_off]
		for i := 0; i < len(indent); i += 1 {
			if indent[i] != ' ' && indent[i] != '\t' {
				indent = ""
				break
			}
		}

		// Render attributes prefix once if present so each split declaration inherits them.
		attr_prefix := ""
		if len(vd.attributes) > 0 {
			ab := strings.builder_make(context.temp_allocator)
			for attr in vd.attributes {
				if attr == nil do continue
				txt := strings.trim_space(edits_apply_range(r.src, attr.pos.offset, attr.end.offset, &r.edits, context.temp_allocator))
				if len(txt) > 0 {
					strings.write_string(&ab, txt)
					strings.write_byte(&ab, ' ')
				}
			}
			attr_prefix = strings.to_string(ab)
		}

		type_txt := ""
		if vd.type != nil {
			type_txt = edits_apply_range(r.src, vd.type.pos.offset, vd.type.end.offset, &r.edits, context.temp_allocator)
		}

		b := strings.builder_make(context.temp_allocator)
		for name, i in vd.names {
			if i > 0 {
				strings.write_byte(&b, '\n')
				strings.write_string(&b, indent)
				strings.write_string(&b, attr_prefix)
			}
			name_txt := edits_apply_range(r.src, name.pos.offset, name.end.offset, &r.edits, context.temp_allocator)
			strings.write_string(&b, name_txt)
			if !vd.is_mutable {
				if len(type_txt) > 0 {
					strings.write_string(&b, ": ")
					strings.write_string(&b, type_txt)
					strings.write_string(&b, " : ")
				} else {
					strings.write_string(&b, " :: ")
				}
				if i < len(vd.values) {
					val_txt := edits_apply_range(r.src, vd.values[i].pos.offset, vd.values[i].end.offset, &r.edits, context.temp_allocator)
					strings.write_string(&b, val_txt)
				}
			} else {
				if len(type_txt) > 0 {
					strings.write_string(&b, ": ")
					strings.write_string(&b, type_txt)
					if i < len(vd.values) {
						strings.write_string(&b, " = ")
						val_txt := edits_apply_range(r.src, vd.values[i].pos.offset, vd.values[i].end.offset, &r.edits, context.temp_allocator)
						strings.write_string(&b, val_txt)
					}
				} else if i < len(vd.values) {
					strings.write_string(&b, " := ")
					val_txt := edits_apply_range(r.src, vd.values[i].pos.offset, vd.values[i].end.offset, &r.edits, context.temp_allocator)
					strings.write_string(&b, val_txt)
				}
			}
		}

		decl_start := vd.names[0].pos.offset
		decl_end := vd.end.offset
		edit_discard_range(&r.edits, decl_start, decl_end)
		rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
		edit_replace(&r.edits, decl_start, decl_end, rep, depth)
		inc_rule(r.stats, "split_top_level_multi_decl")
	}
}

// Finds the leftmost Comp_Lit nested at the start of a Binary_Expr (if any).
@(private = "file")
leftmost_array_comp_lit :: proc(expr: ^ast.Expr) -> ^ast.Comp_Lit {
	cur := expr
	for cur != nil {
		#partial switch e in cur.derived_expr {
		case ^ast.Binary_Expr:
			cur = e.left
		case ^ast.Comp_Lit:
			if e.type != nil {
				if _, is_arr := e.type.derived_expr.(^ast.Array_Type); is_arr {
					return e
				}
			}
			return nil
		case:
			return nil
		}
	}
	return nil
}

@(private = "file")
visit_expr :: proc(r: ^Rewriter, expr: ^ast.Expr, in_type_pos: bool, in_control_header: bool, depth: int) {
	if expr == nil do return

	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		check_identifier_collision(r, e, depth)

	case ^ast.Basic_Lit:
		check_basic_lit(r, e, depth)

	case ^ast.Basic_Directive:
		switch e.name {
		case "directory":
			dir := filepath.dir(r.filename)
			rep := rewriter_owned(r, fmt.aprintf("%q", dir))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rewrite_directory_directive")
			record_flag(r.stats, r.filename, e.pos, "odin_directive", "#directory")
		case "load_hash", "load_directory":
			record_flag(r.stats, r.filename, e.pos, "odin_directive", fmt.tprintf("#%s", e.name))
		case "soa", "sparse", "simd", "caller_location", "location", "file", "line",
		     "procedure", "config", "defined", "load", "assert", "panic", "type", "partial", "reverse":
			// Natively handled by Formula v0.5.1.
		case:
			record_flag(r.stats, r.filename, e.pos, "odin_directive", fmt.tprintf("#%s", e.name))
		}

	case ^ast.Ellipsis:
		visit_expr(r, e.expr, in_type_pos, false, depth + 1)

	case ^ast.Proc_Lit:
		rewrite_calling_convention(r, e.type, depth + 1)
		if e.type != nil {
			visit_field_list(r, e.type.params, false, 0, depth + 2)
			visit_field_list(r, e.type.results, false, 0, depth + 2)
		}
		for wc in e.where_clauses {
			visit_expr(r, wc, false, false, depth + 1)
		}
		scope_push(&r.scopes, true)
		defer scope_pop(&r.scopes)
		scope_bind_proc_sig(r.pkg, &r.scopes, r.src, e.type)
		visit_stmt(r, e.body, false, depth + 1)

	case ^ast.Proc_Type:
		rewrite_calling_convention(r, e, depth)
		if in_type_pos {
			strip_proc_type_tags(r, e, depth)
		}
		visit_field_list(r, e.params, false, 0, depth + 1)
		visit_field_list(r, e.results, false, 0, depth + 1)

	case ^ast.Proc_Group:
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}

	case ^ast.Comp_Lit:
		// Compute exact array length for `[?]T{...}` inferred-length array literals.
		if e.type != nil {
			if arr, is_arr := e.type.derived_expr.(^ast.Array_Type); is_arr && arr.len != nil {
				if u, is_u := arr.len.derived_expr.(^ast.Unary_Expr); is_u && u.op.kind == .Question {
					if exact_len, ok := compute_inferred_array_len(e.elems); ok {
						len_str := rewriter_owned(r, fmt.aprintf("%d", exact_len))
						edit_replace(&r.edits, arr.len.pos.offset, arr.len.end.offset, len_str, depth + 1)
						inc_rule(r.stats, "inferred_array_len")
					} else {
						record_flag(r.stats, r.filename, arr.pos, "inferred_array_symbolic_key", r.src[arr.pos.offset:arr.end.offset])
					}
				}
			}
		}
		visit_expr(r, e.tag, false, false, depth + 1)
		visit_expr(r, e.type, true, false, depth + 1)
		for elem in e.elems {
			visit_expr(r, elem, false, false, depth + 1)
		}

	case ^ast.Tag_Expr:
		visit_expr(r, e.expr, in_type_pos, in_control_header, depth + 1)

	case ^ast.Unary_Expr:
		visit_expr(r, e.expr, in_type_pos, in_control_header, depth + 1)

	case ^ast.Binary_Expr:
		if e.op.kind == .In || e.op.kind == .Not_In {
			rhs_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.right)
			if rhs_ti.kind == .Map {
				visit_expr(r, e.left, false, false, depth + 1)
				visit_expr(r, e.right, false, false, depth + 1)
				key_txt := edits_apply_range(r.src, e.left.pos.offset, e.left.end.offset, &r.edits, context.temp_allocator)
				ptr_txt := ptr_arg_text(r, e.right, rhs_ti)
				r.used_collections = true
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if e.op.kind == .In {
					rep = rewriter_owned(r, fmt.aprintf("%s.map_alloc_has(%s, %s)", r.collections_alias, ptr_txt, key_txt))
					inc_rule(r.stats, "map_in")
				} else {
					rep = rewriter_owned(r, fmt.aprintf("!%s.map_alloc_has(%s, %s)", r.collections_alias, ptr_txt, key_txt))
					inc_rule(r.stats, "map_not_in")
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				return
			}
		}
		visit_expr(r, e.left, false, in_control_header, depth + 1)
		visit_expr(r, e.right, false, in_control_header, depth + 1)

	case ^ast.Paren_Expr:
		// Formula's parse_primary treats `([N]T{...` as a standalone parenthesized compound literal
		// and immediately expects `)` after `}`. Wrap the leftmost array Comp_Lit in `(...)` so
		// `([2]f32{a, b} - p)` becomes `(([2]f32{a, b}) - p)`.
		if e.expr != nil {
			if _, is_bin := e.expr.derived_expr.(^ast.Binary_Expr); is_bin {
				if cl := leftmost_array_comp_lit(e.expr); cl != nil {
					edit_open(&r.edits, cl.pos.offset, "(", depth)
					edit_close(&r.edits, cl.end.offset, ")", depth)
					inc_rule(r.stats, "paren_array_comp_lit_in_binary")
				}
			}
		}
		visit_expr(r, e.expr, in_type_pos, false, depth + 1)

	case ^ast.Selector_Expr:
		// Rewrite `context.temp_allocator` -> `context.allocator` with diagnostic counter for Pass 2.
		if is_context_expr(e.expr) && e.field != nil && e.field.name == "temp_allocator" {
			edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "allocator", depth)
			inc_rule(r.stats, "temp_allocator_to_allocator")
			record_flag(r.stats, r.filename, e.pos, "temp_allocator", "context.temp_allocator")
			return
		}
		// Rewrite `runtime.Allocator` -> `Allocator` (Formula prelude).
		if pkg_id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && e.field != nil && e.field.name == "Allocator" {
			if pkg_id.name in r.runtime_aliases && !scope_has_local(&r.scopes, pkg_id.name) {
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "Allocator", depth)
				inc_rule(r.stats, "runtime_allocator_to_prelude")
				return
			}
		}
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.field, false, false, depth + 1)

	case ^ast.Implicit_Selector_Expr:
		visit_expr(r, e.field, false, false, depth + 1)

	case ^ast.Selector_Call_Expr:
		// Odin `obj->Method(a, b)` -> Formula `obj.Method(obj, a, b)`.
		// In core:odin/parser, e.expr is the `Selector_Expr` (`obj->Method`) whose `se.expr` is `obj`
		// and `se.op` is the `->` token.
		if se, is_se := e.expr.derived_expr.(^ast.Selector_Expr); is_se && e.call != nil {
			// Visit receiver first so nested rewrites inside `obj` are captured in its rendered text.
			visit_expr(r, se.expr, false, false, depth + 1)
			obj_txt := edits_apply_range(r.src, se.expr.pos.offset, se.expr.end.offset, &r.edits, context.temp_allocator)

			if se.op.kind == .Arrow_Right {
				edit_replace(&r.edits, se.op.pos.offset, se.op.pos.offset + len(se.op.text), ".", depth)
			}

			arg_insert: string
			if len(e.call.args) > 0 {
				arg_insert = rewriter_owned(r, fmt.aprintf("%s, ", obj_txt))
			} else {
				arg_insert = rewriter_owned(r, strings.clone(obj_txt))
			}
			edit_open(&r.edits, e.call.open.offset + 1, arg_insert, depth)
			inc_rule(r.stats, "desugar_arrow_call")

			visit_expr(r, se.field, false, false, depth + 1)
			for arg in e.call.args {
				visit_expr(r, arg, false, false, depth + 1)
			}
		} else {
			visit_expr(r, e.expr, false, false, depth + 1)
			visit_expr(r, e.call, false, false, depth + 1)
		}

	case ^ast.Index_Expr:
		base_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.expr)
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.index, false, false, depth + 1)
		if base_ti.kind == .Dynamic_Array && e.expr != nil {
			edit_close(&r.edits, e.expr.end.offset, ".data", depth)
			inc_rule(r.stats, "dynamic_array_index")
		} else if base_ti.kind == .Map {
			record_flag(r.stats, r.filename, e.pos, "map_single_index_read", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		}

	case ^ast.Matrix_Index_Expr:
		record_flag(r.stats, r.filename, e.pos, "matrix_index", r.src[e.pos.offset:e.end.offset])
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.row_index, false, false, depth + 1)
		visit_expr(r, e.column_index, false, false, depth + 1)

	case ^ast.Deref_Expr:
		visit_expr(r, e.expr, false, false, depth + 1)

	case ^ast.Slice_Expr:
		base_ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.expr)
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.low, false, false, depth + 1)
		visit_expr(r, e.high, false, false, depth + 1)
		if base_ti.kind == .Dynamic_Array && e.expr != nil {
			ptr_txt := ptr_arg_text(r, e.expr, base_ti)
			r.used_collections = true
			if e.low == nil && e.high == nil {
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", r.collections_alias, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "dynamic_array_slice")
			} else {
				edit_discard_range(&r.edits, e.expr.pos.offset, e.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", r.collections_alias, ptr_txt))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "dynamic_array_subslice")
			}
		}

	case ^ast.Call_Expr:
		// Rewrite Odin `#exists(path)` -> `false /* #exists(path) */` (not supported by Formula's parser).
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "exists" {
			orig := r.src[e.pos.offset:e.end.offset]
			rep := rewriter_owned(r, fmt.aprintf("false /* %s */", orig))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rewrite_exists_directive")
			record_flag(r.stats, r.filename, e.pos, "odin_directive", "#exists")
			return
		}
		// Strip `#must_tail` call prefix if present (Formula does not support it).
		if e.tailing == .Must_Tail {
			if strip_token_in_span(r, e.pos.offset, e.expr.pos.offset, "#must_tail", depth) {
				inc_rule(r.stats, "strip_must_tail")
				record_flag(r.stats, r.filename, e.pos, "must_tail", "#must_tail")
			}
		}
		if try_rewrite_make_call(r, e, depth) {
			return
		}
		if try_rewrite_collection_builtin(r, e, depth) {
			return
		}
		try_rewrite_math_call(r, e, depth)
		visit_expr(r, e.expr, false, false, depth + 1)
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}

	case ^ast.Field_Value:
		visit_expr(r, e.field, false, false, depth + 1)
		visit_expr(r, e.value, false, false, depth + 1)

	case ^ast.Ternary_If_Expr:
		// Formula disallows postfix `a if cond else b` when allow_compound == false (in if/for/switch headers).
		// Wrapping in `(...)` restores allow_compound == true with identical semantics.
		if in_control_header && e.op1.kind == .If {
			edit_open(&r.edits, e.pos.offset, "(", depth)
			edit_close(&r.edits, e.end.offset, ")", depth)
			inc_rule(r.stats, "paren_ternary_in_control_header")
		}
		visit_expr(r, e.x, false, false, depth + 1)
		visit_expr(r, e.cond, false, false, depth + 1)
		visit_expr(r, e.y, false, false, depth + 1)

	case ^ast.Ternary_When_Expr:
		visit_expr(r, e.x, false, false, depth + 1)
		visit_expr(r, e.cond, false, false, depth + 1)
		visit_expr(r, e.y, false, false, depth + 1)

	case ^ast.Or_Else_Expr:
		visit_expr(r, e.x, false, in_control_header, depth + 1)
		visit_expr(r, e.y, false, in_control_header, depth + 1)

	case ^ast.Or_Return_Expr:
		visit_expr(r, e.expr, false, in_control_header, depth + 1)

	case ^ast.Or_Branch_Expr:
		visit_expr(r, e.expr, false, in_control_header, depth + 1)
		if e.label != nil {
			// Formula's `or_break` / `or_continue` parser does not accept a trailing label.
			tok_end := e.token.pos.offset + len(e.token.text)
			if e.label.end.offset > tok_end {
				edit_replace(&r.edits, tok_end, e.label.end.offset, "", depth)
				inc_rule(r.stats, "strip_or_branch_label")
				record_flag(r.stats, r.filename, e.label.pos, "or_branch_label", r.src[e.label.pos.offset:e.label.end.offset])
			}
		}

	case ^ast.Type_Assertion:
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.type, true, false, depth + 1)

	case ^ast.Type_Cast:
		visit_expr(r, e.type, true, false, depth + 1)
		visit_expr(r, e.expr, false, in_control_header, depth + 1)

	case ^ast.Auto_Cast:
		// Formula does not have an `auto_cast` keyword; rewrite `auto_cast expr` -> `auto_cast(expr)`
		// so Formula's parser accepts it cleanly while flagging it in diagnostics.
		op_start := e.op.pos.offset
		op_end := op_start + len(e.op.text)
		if e.expr != nil {
			if _, already_paren := e.expr.derived_expr.(^ast.Paren_Expr); already_paren {
				// Remove whitespace/newlines between `auto_cast` and `(` so Formula parses it as a call.
				if e.expr.pos.offset > op_end {
					edit_replace(&r.edits, op_end, e.expr.pos.offset, "", depth)
				}
			} else {
				edit_replace(&r.edits, op_start, e.expr.pos.offset, "auto_cast(", depth)
				edit_close(&r.edits, e.expr.end.offset, ")", depth)
			}
			inc_rule(r.stats, "wrap_auto_cast")
			record_flag(r.stats, r.filename, e.pos, "auto_cast", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
			visit_expr(r, e.expr, false, false, depth + 1)
		}

	case ^ast.Typeid_Type:
		visit_expr(r, e.specialization, true, false, depth + 1)

	case ^ast.Helper_Type:
		visit_expr(r, e.type, true, false, depth + 1)

	case ^ast.Distinct_Type:
		visit_expr(r, e.type, true, false, depth + 1)

	case ^ast.Poly_Type:
		visit_expr(r, e.type, false, false, depth + 1)
		visit_expr(r, e.specialization, true, false, depth + 1)

	case ^ast.Pointer_Type:
		visit_expr(r, e.tag, false, false, depth + 1)
		visit_expr(r, e.elem, true, false, depth + 1)

	case ^ast.Multi_Pointer_Type:
		visit_expr(r, e.elem, true, false, depth + 1)

	case ^ast.Array_Type:
		visit_expr(r, e.tag, false, false, depth + 1)
		visit_expr(r, e.len, false, false, depth + 1)
		visit_expr(r, e.elem, true, false, depth + 1)

	case ^ast.Dynamic_Array_Type:
		// Lower `[dynamic]T` -> `collections.Array(T)` with zero-conflict span edits so nesting composes.
		// For `#soa[dynamic]T`, preserve `#soa` in a comment so Formula does not glue `#soa` to `collections`.
		if e.elem != nil {
			r.used_collections = true
			if e.tag != nil {
				tag_txt := r.src[e.tag.pos.offset:e.tag.end.offset]
				open_txt := rewriter_owned(r, fmt.aprintf("/* %s */ %s.Array(", tag_txt, r.collections_alias))
				start_off := min(e.pos.offset, e.tag.pos.offset)
				edit_replace(&r.edits, start_off, e.elem.pos.offset, open_txt, depth)
				edit_close(&r.edits, e.elem.end.offset, ")", depth)
				inc_rule(r.stats, "rewrite_soa_dynamic_array_type")
				record_flag(r.stats, r.filename, e.pos, "soa_dynamic_array", r.src[start_off:min(e.end.offset, start_off + 40)])
			} else {
				open_txt := rewriter_owned(r, fmt.aprintf("%s.Array(", r.collections_alias))
				edit_replace(&r.edits, e.open.offset, e.elem.pos.offset, open_txt, depth)
				edit_close(&r.edits, e.elem.end.offset, ")", depth)
				inc_rule(r.stats, "rewrite_dynamic_array_type")
			}
			visit_expr(r, e.elem, true, false, depth + 1)
		}

	case ^ast.Fixed_Capacity_Dynamic_Array_Type:
		// Formula cannot parse `[dynamic; N]T` (semicolon inside array brackets).
		// Rewrite to `Fixed_Dynamic_Array(N, T)` and flag in diagnostics.
		edit_replace(&r.edits, e.open.offset, e.capacity.pos.offset, "Fixed_Dynamic_Array(", depth)
		edit_replace(&r.edits, e.capacity.end.offset, e.elem.pos.offset, ", ", depth)
		edit_close(&r.edits, e.elem.end.offset, ")", depth)
		inc_rule(r.stats, "rewrite_fixed_dynamic_array")
		record_flag(r.stats, r.filename, e.pos, "fixed_dynamic_array_type", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 40)])
		visit_expr(r, e.capacity, false, false, depth + 1)
		visit_expr(r, e.elem, true, false, depth + 1)

	case ^ast.Map_Type:
		// Lower `map[K]V` -> `collections.Map(K, V)` cleanly with zero-conflict span edits so nesting composes.
		if e.key != nil && e.value != nil {
			r.used_collections = true
			open_txt := rewriter_owned(r, fmt.aprintf("%s.Map(", r.collections_alias))
			edit_replace(&r.edits, e.pos.offset, e.key.pos.offset, open_txt, depth)
			edit_replace(&r.edits, e.key.end.offset, e.value.pos.offset, ", ", depth)
			edit_close(&r.edits, e.value.end.offset, ")", depth)
			inc_rule(r.stats, "rewrite_map_type")
			visit_expr(r, e.key, true, false, depth + 1)
			visit_expr(r, e.value, true, false, depth + 1)
		}

	case ^ast.Matrix_Type:
		// Formula's parser does not accept `matrix[R, C]T`.
		if e.row_count != nil && e.column_count != nil && e.elem != nil {
			edit_replace(&r.edits, e.pos.offset, e.row_count.pos.offset, "Matrix(", depth)
			edit_replace(&r.edits, e.column_count.end.offset, e.elem.pos.offset, ", ", depth)
			edit_close(&r.edits, e.elem.end.offset, ")", depth)
			inc_rule(r.stats, "rewrite_matrix_type")
			record_flag(r.stats, r.filename, e.pos, "matrix_type", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
			visit_expr(r, e.row_count, false, false, depth + 1)
			visit_expr(r, e.column_count, false, false, depth + 1)
			visit_expr(r, e.elem, true, false, depth + 1)
		}

	case ^ast.Bit_Field_Type:
		// Formula does not parse `bit_field T { ... }`.
		// Emit the backing type `T` and preserve the bit-field specification in a block comment.
		if e.backing_type != nil {
			edit_replace(&r.edits, e.pos.offset, e.backing_type.pos.offset, "", depth)
			edit_open(&r.edits, e.open.offset, "/* bit_field ", depth)
			edit_close(&r.edits, e.close.offset + 1, " */", depth)
			inc_rule(r.stats, "rewrite_bit_field")
			record_flag(r.stats, r.filename, e.pos, "bit_field_type", r.src[e.pos.offset:min(e.open.offset, e.pos.offset + 40)])
			visit_expr(r, e.backing_type, true, false, depth + 1)
		}

	case ^ast.Struct_Type:
		mod_lo := e.pos.offset + len("struct")
		mod_hi := e.end.offset
		brace_pos := find_token_in_span(r.src, mod_lo, mod_hi, "{")
		if brace_pos >= 0 {
			mod_hi = brace_pos
		} else if e.fields != nil && e.fields.open.offset > mod_lo {
			mod_hi = e.fields.open.offset
		}
		if e.is_no_copy {
			if strip_token_in_span(r, mod_lo, mod_hi, "#no_copy", depth) {
				inc_rule(r.stats, "strip_struct_modifier")
			}
		}
		if e.is_all_or_none {
			if strip_token_in_span(r, mod_lo, mod_hi, "#all_or_none", depth) {
				inc_rule(r.stats, "strip_struct_modifier")
			}
		}
		if e.is_simple {
			if strip_token_in_span(r, mod_lo, mod_hi, "#simple", depth) {
				inc_rule(r.stats, "strip_struct_modifier")
			}
		}
		if e.min_field_align != nil {
			idx := find_token_in_span(r.src, mod_lo, mod_hi, "#min_field_align")
			if idx >= 0 {
				end := e.min_field_align.end.offset
				if end < len(r.src) && r.src[end] == ')' do end += 1
				edit_replace(&r.edits, idx, end, "", depth)
				inc_rule(r.stats, "strip_struct_modifier")
			}
		}
		if e.max_field_align != nil {
			idx := find_token_in_span(r.src, mod_lo, mod_hi, "#max_field_align")
			if idx >= 0 {
				end := e.max_field_align.end.offset
				if end < len(r.src) && r.src[end] == ')' do end += 1
				edit_replace(&r.edits, idx, end, "", depth)
				inc_rule(r.stats, "strip_struct_modifier")
			}
		}
		visit_field_list(r, e.poly_params, false, mod_lo, depth + 1)
		visit_expr(r, e.align, false, false, depth + 1)
		for wc in e.where_clauses {
			visit_expr(r, wc, false, false, depth + 1)
		}
		fields_open := brace_pos + 1 if brace_pos >= 0 else mod_lo
		visit_field_list(r, e.fields, true, fields_open, depth + 1)

	case ^ast.Union_Type:
		mod_lo := e.pos.offset + len("union")
		mod_hi := e.end.offset
		if e.kind == .shared_nil {
			if strip_token_in_span(r, mod_lo, mod_hi, "#shared_nil", depth) {
				inc_rule(r.stats, "strip_union_modifier")
				record_flag(r.stats, r.filename, e.pos, "union_shared_nil", "#shared_nil")
			}
		} else if e.kind == .maybe {
			if strip_token_in_span(r, mod_lo, mod_hi, "#maybe", depth) {
				inc_rule(r.stats, "strip_union_modifier")
				record_flag(r.stats, r.filename, e.pos, "union_maybe", "#maybe")
			}
		}
		visit_field_list(r, e.poly_params, false, mod_lo, depth + 1)
		visit_expr(r, e.align, false, false, depth + 1)
		for wc in e.where_clauses {
			visit_expr(r, wc, false, false, depth + 1)
		}
		for v in e.variants {
			visit_expr(r, v, true, false, depth + 1)
		}

	case ^ast.Enum_Type:
		visit_expr(r, e.base_type, true, false, depth + 1)
		for f in e.fields {
			visit_expr(r, f, false, false, depth + 1)
		}

	case ^ast.Bit_Set_Type:
		visit_expr(r, e.elem, true, false, depth + 1)
		visit_expr(r, e.underlying, true, false, depth + 1)

	case ^ast.Relative_Type:
		record_flag(r.stats, r.filename, e.pos, "relative_type", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 40)])
		visit_expr(r, e.tag, false, false, depth + 1)
		visit_expr(r, e.type, true, false, depth + 1)
	}
}

@(private = "file")
try_rewrite_make_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	id, is_id := e.expr.derived_expr.(^ast.Ident)
	if !is_id || id.name != "make" || len(e.args) < 1 || !is_builtin_unshadowed(r, "make") {
		return false
	}

	if dat, is_da := e.args[0].derived_expr.(^ast.Dynamic_Array_Type); is_da && dat.elem != nil {
		visit_expr(r, dat.elem, true, false, depth + 1)

		pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
		len_expr: ^ast.Expr
		cap_expr: ^ast.Expr
		alloc_expr: ^ast.Expr

		for arg in e.args[1:] {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "allocator": alloc_expr = fv.value
					case "cap", "capacity": cap_expr = fv.value
					case "len": len_expr = fv.value
					}
					continue
				}
			}
			append(&pos_args, arg)
		}

		switch len(pos_args) {
		case 1:
			if alloc_expr == nil && symtab_is_allocator_expr(r.pkg, &r.scopes, r.src, pos_args[0]) {
				alloc_expr = pos_args[0]
			} else if cap_expr == nil {
				len_expr = pos_args[0]
				cap_expr = pos_args[0]
			}
		case 2:
			if alloc_expr == nil && symtab_is_allocator_expr(r.pkg, &r.scopes, r.src, pos_args[1]) {
				len_expr = pos_args[0]
				cap_expr = pos_args[0]
				alloc_expr = pos_args[1]
			} else {
				len_expr = pos_args[0]
				cap_expr = pos_args[1]
			}
		case:
			if len(pos_args) >= 3 {
				len_expr = pos_args[0]
				cap_expr = pos_args[1]
				if alloc_expr == nil {
					alloc_expr = pos_args[2]
				}
			}
		}

		if len_expr != nil {
			if v, ok := eval_simple_int(len_expr); !ok || v != 0 {
				record_flag(r.stats, r.filename, e.pos, "make_dynamic_array_nonzero_len", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 56)])
			}
		}

		if cap_expr != nil {
			visit_expr(r, cap_expr, false, false, depth + 1)
		} else if len_expr != nil {
			visit_expr(r, len_expr, false, false, depth + 1)
			cap_expr = len_expr
		}
		if alloc_expr != nil {
			visit_expr(r, alloc_expr, false, false, depth + 1)
		}

		elem_txt := edits_apply_range(r.src, dat.elem.pos.offset, dat.elem.end.offset, &r.edits, context.temp_allocator)
		cap_txt := "0"
		if cap_expr != nil {
			cap_txt = edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
		}
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}

		r.used_collections = true
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_make(%s, %s, %s)", r.collections_alias, alloc_txt, elem_txt, cap_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "make_dynamic_array")
		return true
	}

	if mt, is_map := e.args[0].derived_expr.(^ast.Map_Type); is_map && mt.key != nil && mt.value != nil {
		visit_expr(r, mt.key, true, false, depth + 1)
		visit_expr(r, mt.value, true, false, depth + 1)

		pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
		cap_expr: ^ast.Expr
		alloc_expr: ^ast.Expr

		for arg in e.args[1:] {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "allocator": alloc_expr = fv.value
					case "cap", "capacity": cap_expr = fv.value
					}
					continue
				}
			}
			append(&pos_args, arg)
		}

		switch len(pos_args) {
		case 1:
			if alloc_expr == nil && symtab_is_allocator_expr(r.pkg, &r.scopes, r.src, pos_args[0]) {
				alloc_expr = pos_args[0]
			} else if cap_expr == nil {
				cap_expr = pos_args[0]
			}
		case:
			if len(pos_args) >= 2 {
				if cap_expr == nil do cap_expr = pos_args[0]
				if alloc_expr == nil do alloc_expr = pos_args[1]
			}
		}

		if cap_expr != nil {
			visit_expr(r, cap_expr, false, false, depth + 1)
		}
		if alloc_expr != nil {
			visit_expr(r, alloc_expr, false, false, depth + 1)
		}

		key_txt := edits_apply_range(r.src, mt.key.pos.offset, mt.key.end.offset, &r.edits, context.temp_allocator)
		val_txt := edits_apply_range(r.src, mt.value.pos.offset, mt.value.end.offset, &r.edits, context.temp_allocator)
		cap_txt := "0"
		if cap_expr != nil {
			cap_txt = edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
		}
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}

		r.used_collections = true
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_make(%s, %s, %s, %s)", r.collections_alias, alloc_txt, key_txt, val_txt, cap_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "make_map")
		return true
	}

	return false
}

@(private = "file")
try_rewrite_collection_builtin :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	id, is_id := e.expr.derived_expr.(^ast.Ident)
	if !is_id || len(e.args) < 1 || !is_builtin_unshadowed(r, id.name) {
		return false
	}

	switch id.name {
	case "append", "append_elem", "append_elems":
		if len(e.args) < 2 do return false
		if len(e.args) == 2 {
			if e.ellipsis.kind == .Ellipsis {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				r.used_collections = true
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice", r.collections_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				edit_replace(&r.edits, e.ellipsis.pos.offset, e.ellipsis.pos.offset + len(e.ellipsis.text), "", depth)
				inc_rule(r.stats, "append_slice")
				return true
			}
			if el, is_el := e.args[1].derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, el.expr, false, false, depth + 1)
				r.used_collections = true
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice", r.collections_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				edit_replace(&r.edits, el.pos.offset, el.expr.pos.offset, "", depth)
				inc_rule(r.stats, "append_slice")
				return true
			}
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			r.used_collections = true
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append", r.collections_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "append_elem")
			return true
		}
		// Multi-argument `append(&a, x, y, ...)`: lower to `array_alloc_append_slice(&a, []T{x, y, ...})` when elem type is known.
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}
		r.used_collections = true
		if ti.kind == .Dynamic_Array && len(ti.elem_type) > 0 && !strings.contains(ti.elem_type, "[dynamic]") && !strings.contains(ti.elem_type, "map[") {
			arg0_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s.array_alloc_append_slice(%s, []%s", r.collections_alias, arg0_txt, ti.elem_type)
			strings.write_byte(&b, '{')
			for arg, i in e.args[1:] {
				if i > 0 do strings.write_string(&b, ", ")
				atxt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
				strings.write_string(&b, atxt)
			}
			strings.write_string(&b, "})")
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "append_multi_to_slice")
			return true
		}
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append", r.collections_alias))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "append_elem")
		record_flag(r.stats, r.filename, e.pos, "append_multi_arg", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 56)])
		return true

	case "clear":
		if len(e.args) != 1 do return false
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		if ti.kind == .Dynamic_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			r.used_collections = true
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_clear", r.collections_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "clear_dynamic_array")
			return true
		}
		if ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			r.used_collections = true
			callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_clear", r.collections_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "clear_map")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_clear", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "reserve":
		if len(e.args) != 2 do return false
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		if ti.kind == .Dynamic_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			r.used_collections = true
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_reserve", r.collections_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "reserve_dynamic_array")
			return true
		}
		if ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			r.used_collections = true
			callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_reserve", r.collections_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "reserve_map")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_reserve", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "pop":
		if len(e.args) != 1 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		r.used_collections = true
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_pop", r.collections_alias))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "pop_dynamic_array")
		return true

	case "ordered_remove":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		r.used_collections = true
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_ordered_remove", r.collections_alias))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "ordered_remove_dynamic_array")
		return true

	case "unordered_remove":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		r.used_collections = true
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_unordered_remove", r.collections_alias))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "unordered_remove_dynamic_array")
		return true

	case "delete_key":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		r.used_collections = true
		callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_delete_key", r.collections_alias))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "delete_key_map")
		return true

	case "delete":
		if len(e.args) != 1 do return false
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			ptr_txt := ptr_arg_text(r, e.args[0], ti)
			r.used_collections = true
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if ti.kind == .Dynamic_Array {
				rep = rewriter_owned(r, fmt.aprintf("%s.array_alloc_destroy(%s)", r.collections_alias, ptr_txt))
				inc_rule(r.stats, "delete_dynamic_array")
			} else {
				rep = rewriter_owned(r, fmt.aprintf("%s.map_alloc_destroy(%s)", r.collections_alias, ptr_txt))
				inc_rule(r.stats, "delete_map")
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			return true
		}

	case "len":
		if len(e.args) != 1 do return false
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			base_txt := postfix_base_text(r, e.args[0])
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.count", base_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "len_container")
			return true
		}

	case "cap":
		if len(e.args) != 1 do return false
		ti := symtab_infer_expr(r.pkg, &r.scopes, r.src, e.args[0])
		if ti.kind == .Dynamic_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			base_txt := postfix_base_text(r, e.args[0])
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.capacity", base_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "cap_dynamic_array")
			return true
		}
	}

	return false
}

@(private = "file")
try_rewrite_math_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) {
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || !(pkg_id.name in r.math_aliases) || scope_has_local(&r.scopes, pkg_id.name) {
		return
	}
	if mapped, ok := map_math_call(se.field.name); ok {
		edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, mapped, depth)
		inc_rule(r.stats, "rewrite_math_call")
	}
}

// Translates an already-parsed Odin AST file using the complete package symbol table.
translate_parsed_file :: proc(
	file: ^ast.File,
	pkg: ^Package_Symtab,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
	allocator := context.allocator,
) -> string {
	r := Rewriter{
		src      = file.src,
		filename = file.fullpath,
		opts     = opts,
		stats    = stats,
		pkg      = pkg,
	}
	defer rewriter_destroy(&r)

	scan_file_imports(&r, file)
	rewrite_file_tags(&r, file)
	rewrite_package_decl(&r, file.pkg_decl)
	for decl in file.decls {
		visit_stmt(&r, decl, true, 1)
	}
	inject_collections_import(&r, file)

	return edits_apply(file.src, &r.edits, allocator)
}

// Parses a slice of Odin source files belonging to the same package together, builds the
// per-package AST symbol table, and translates each file using that shared table.
translate_package_sources :: proc(
	inputs: []Source_Input,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
	allocator := context.allocator,
) -> (outputs: []string, all_ok: bool) {
	outputs = make([]string, len(inputs), allocator)
	all_ok = true
	if len(inputs) == 0 do return outputs, true

	ast_arena: virtual.Arena
	if arena_err := virtual.arena_init_growing(&ast_arena); arena_err != .None {
		for inp, i in inputs {
			outputs[i] = strings.clone(inp.src, allocator)
		}
		return outputs, false
	}
	defer virtual.arena_destroy(&ast_arena)

	files := make([]ast.File, len(inputs))
	defer delete(files)
	file_ptrs := make([dynamic]^ast.File, 0, len(inputs))
	defer delete(file_ptrs)
	parsed_ok := make([]bool, len(inputs))
	defer delete(parsed_ok)

	p := parser.default_parser()
	p.err = proc(pos: tokenizer.Pos, msg: string, args: ..any) {}
	p.warn = proc(pos: tokenizer.Pos, msg: string, args: ..any) {}

	for inp, i in inputs {
		files[i] = ast.File{
			src      = inp.src,
			fullpath = inp.filename,
		}
		parsed: bool
		{
			context.allocator = virtual.arena_allocator(&ast_arena)
			parsed = parser.parse_file(&p, &files[i])
		}
		if stats != nil {
			stats.files_parsed += 1
			if !parsed || files[i].syntax_error_count > 0 {
				stats.parse_errors += 1
				record_flag(stats, inp.filename, tokenizer.Pos{line = 1, column = 1}, "odin_parse_error", inp.filename)
			}
			lines := 1
			for j := 0; j < len(inp.src); j += 1 {
				if inp.src[j] == '\n' do lines += 1
			}
			stats.lines_converted += lines
		}
		if parsed && files[i].syntax_error_count == 0 {
			parsed_ok[i] = true
			append(&file_ptrs, &files[i])
		} else {
			all_ok = false
		}
	}

	pkg: Package_Symtab
	symtab_init(&pkg)
	defer symtab_destroy(&pkg)
	symtab_build(&pkg, file_ptrs[:])

	for inp, i in inputs {
		if !parsed_ok[i] {
			outputs[i] = strings.clone(inp.src, allocator)
			continue
		}
		outputs[i] = translate_parsed_file(&files[i], &pkg, opts, stats, allocator)
	}

	return outputs, all_ok
}

// Translates a single Odin source string to Formula v0.5.1 source using Odin's official AST parser.
// Preserves all comments, doc comments, blank lines, and formatting verbatim between rewritten spans.
translate_source :: proc(
	src: string,
	filename: string,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
	allocator := context.allocator,
) -> (out: string, ok: bool) {
	inputs := [1]Source_Input{{filename = filename, src = src}}
	outputs, all_ok := translate_package_sources(inputs[:], opts, stats, allocator)
	defer delete(outputs)
	return outputs[0], all_ok
}
