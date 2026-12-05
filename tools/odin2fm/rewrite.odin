package odin2fm

import "core:fmt"
import "core:mem/virtual"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:path/filepath"
import "core:slice"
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
	collections:     map[string]string,
	skip_tests:      bool,
	split_tests_dir: string,
	dst_dir:         string,
	project:         ^Project_Index,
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
Auto_Import_Kind :: enum u8 {
	Collections,
	Memory,
	Os,
	Math,
	Target,
	Log,
	Json,
	Strings,
	Intrinsics,
	Threads,
	Format,
	Socket,
	Utf8,
	Reflect,
	Linux,
	Temporal,
	Io,
}

@(private = "file")
Auto_Import_Spec :: struct {
	formula_path: string,
	default_name: string,
	candidates:   [3]string,
	stat_key:     string,
}

@(private = "file")
AUTO_IMPORT_SPECS := [Auto_Import_Kind]Auto_Import_Spec{
	.Collections = {
		formula_path = "formula:collections",
		default_name = "collections",
		candidates   = {"collections", "fm_collections", "fm_collections_"},
		stat_key     = "auto_import_collections",
	},
	.Memory = {
		formula_path = "formula:memory",
		default_name = "memory",
		candidates   = {"memory", "fm_memory", "fm_memory_"},
		stat_key     = "auto_import_memory",
	},
	.Os = {
		formula_path = "formula:os",
		default_name = "os",
		candidates   = {"os", "fm_os", "fm_os_"},
		stat_key     = "auto_import_os",
	},
	.Math = {
		formula_path = "formula:math",
		default_name = "math",
		candidates   = {"math", "fm_math", "fm_math_"},
		stat_key     = "auto_import_math",
	},
	.Target = {
		formula_path = "base:target",
		default_name = "target",
		candidates   = {"target", "fm_target", "fm_target_"},
		stat_key     = "auto_import_target",
	},
	.Log = {
		formula_path = "formula:log",
		default_name = "log",
		candidates   = {"log", "fm_log", "fm_log_"},
		stat_key     = "auto_import_log",
	},
	.Json = {
		formula_path = "formula:json",
		default_name = "json",
		candidates   = {"json", "fm_json", "fm_json_"},
		stat_key     = "auto_import_json",
	},
	.Strings = {
		formula_path = "formula:strings",
		default_name = "strings",
		candidates   = {"strings", "fm_strings", "fm_strings_"},
		stat_key     = "auto_import_strings",
	},
	.Intrinsics = {
		formula_path = "base:intrinsics",
		default_name = "intrinsics",
		candidates   = {"intrinsics", "fm_intrinsics", "fm_intrinsics_"},
		stat_key     = "auto_import_intrinsics",
	},
	.Threads = {
		formula_path = "formula:threads",
		default_name = "threads",
		candidates   = {"threads", "fm_threads", "fm_threads_"},
		stat_key     = "auto_import_threads",
	},
	.Format = {
		formula_path = "formula:format",
		default_name = "format",
		candidates   = {"fmt", "fm_format", "fm_format_"},
		stat_key     = "auto_import_format",
	},
	.Socket = {
		formula_path = "formula:socket",
		default_name = "socket",
		candidates   = {"socket", "fm_socket", "fm_socket_"},
		stat_key     = "auto_import_socket",
	},
	.Utf8 = {
		formula_path = "formula:utf8",
		default_name = "utf8",
		candidates   = {"utf8", "fm_utf8", "fm_utf8_"},
		stat_key     = "auto_import_utf8",
	},
	.Reflect = {
		formula_path = "formula:reflect",
		default_name = "reflect",
		candidates   = {"reflect", "fm_reflect", "fm_reflect_"},
		stat_key     = "auto_import_reflect",
	},
	.Linux = {
		formula_path = "formula:linux",
		default_name = "linux",
		candidates   = {"linux", "fm_linux", "fm_linux_"},
		stat_key     = "auto_import_linux",
	},
	.Temporal = {
		formula_path = "formula:temporal",
		default_name = "temporal",
		candidates   = {"temporal", "fm_temporal", "fm_temporal_"},
		stat_key     = "auto_import_temporal",
	},
	.Io = {
		formula_path = "formula:io",
		default_name = "io",
		candidates   = {"io", "fm_io", "fm_io_"},
		stat_key     = "auto_import_io",
	},
}

@(private = "file")
Auto_Cast_Target :: struct {
	type_str:      string,
	is_proc:       bool,
	is_enum_error: bool,
	is_os_error:   bool,
}

@(private = "file")
Auto_Import_Slot :: struct {
	alias:      string,
	has_import: bool,
	used:       bool,
}

@(private = "file")
Rewriter :: struct {
	src:                  string,
	filename:             string,
	opts:                 ^Translate_Options,
	stats:                ^Translate_Stats,
	pkg:                  ^Package_Symtab,
	file_globals:         map[string]Type_Info,
	scopes:               Scope_Stack,
	edits:                Edit_List,
	scratch:              [dynamic]string, // heap strings referenced by edits, freed after apply
	auto_imports:         [Auto_Import_Kind]Auto_Import_Slot,
	math_aliases:         map[string]bool,
	linalg_aliases:       map[string]bool,
	thread_aliases:       map[string]bool,
	tokenizer_aliases:    map[string]bool,
	runtime_aliases:      map[string]bool,
	strings_aliases:      map[string]bool,
	os_aliases:           map[string]bool,
	intrinsics_aliases:   map[string]bool,
	time_aliases:         map[string]bool,
	fmt_aliases:          map[string]bool,
	simd_aliases:         map[string]bool,
	slice_aliases:        map[string]bool,
	virtual_aliases:      map[string]bool,
	linux_aliases:        map[string]bool,
	mem_aliases:          map[string]bool,
	sync_aliases:         map[string]bool,
	base64_aliases:       map[string]bool,
	io_aliases:           map[string]bool,
	endian_aliases:       map[string]bool,
	filepath_aliases:     map[string]bool,
	json_aliases:           map[string]bool,
	queue_aliases:          map[string]bool,
	builtin_aliases:        map[string]bool,
	posix_aliases:          map[string]bool,
	bytes_aliases:          map[string]bool,
	xlib_aliases:           map[string]bool,
	strconv_aliases:        map[string]bool,
	xxhash_aliases:         map[string]bool,
	sha1_aliases:           map[string]bool,
	md5_aliases:            map[string]bool,
	sha2_aliases:           map[string]bool,
	crypto_hash_aliases:    map[string]bool,
	datetime_aliases:       map[string]bool,
	ed25519_aliases:        map[string]bool,
	bits_aliases:           map[string]bool,
	image_aliases:          map[string]bool,
	image_png_aliases:      map[string]bool,
	image_bmp_aliases:      map[string]bool,
	image_jpeg_aliases:     map[string]bool,
	hex_aliases:            map[string]bool,
	diff_aliases:            map[string]bool,
	sys_info_aliases:        map[string]bool,
	testing_aliases:         map[string]bool,
	net_aliases:             map[string]bool,
	utf8_aliases:            map[string]bool,
	log_aliases:             map[string]bool,
	rand_aliases:            map[string]bool,
	reflect_aliases:         map[string]bool,
	reflect_lowered_aliases: map[string]bool,
	reflect_still_used:      map[string]bool,
	dropped_import_aliases:  map[string]bool,
	renamed_builtin_procs:  map[string]string,
	import_pkg_dirs:        map[string]string,
	enclosing_comp_elem_ti: Type_Info,
	current_return_types:   []Auto_Cast_Target,
	map_iter_counter:       int,
	ctx_assign_counter:     int,
	swizzle_assign_counter: int,
	range_tmp_counter:      int,
	digest_tmp_counter:     int,
	switch_tmp_counter:     int,
	used_odin_tokenizer:        bool,
	used_raw_slice:             bool,
	used_tracking_allocator:     bool,
	used_sync_barrier:           bool,
	used_libc_system:            bool,
	used_default_rng:            bool,
	used_expect_value_helper:    bool,
	expect_value_testing_alias:  string,
	proc_assigns_temp_allocator: bool,
	proc_has_rng_local:          bool,
	proc_has_nested_proc:        bool,
	in_non_value_ident:          bool,
	hoisted_const_counter:       int,
	hoisted_const_decls:         [dynamic]string,
	map_compound_counter:        int,
}

@(private = "file")
use_auto_import :: proc(r: ^Rewriter, kind: Auto_Import_Kind) -> string {
	r.auto_imports[kind].used = true
	if kind == .Reflect && r.auto_imports[.Reflect].has_import {
		r.reflect_still_used[r.auto_imports[.Reflect].alias] = true
	}
	return r.auto_imports[kind].alias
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
	delete(r.file_globals)
	delete(r.math_aliases)
	delete(r.linalg_aliases)
	delete(r.thread_aliases)
	delete(r.tokenizer_aliases)
	delete(r.runtime_aliases)
	delete(r.strings_aliases)
	delete(r.os_aliases)
	delete(r.intrinsics_aliases)
	delete(r.time_aliases)
	delete(r.fmt_aliases)
	delete(r.simd_aliases)
	delete(r.slice_aliases)
	delete(r.virtual_aliases)
	delete(r.linux_aliases)
	delete(r.mem_aliases)
	delete(r.sync_aliases)
	delete(r.base64_aliases)
	delete(r.io_aliases)
	delete(r.endian_aliases)
	delete(r.filepath_aliases)
	delete(r.json_aliases)
	delete(r.queue_aliases)
	delete(r.builtin_aliases)
	delete(r.posix_aliases)
	delete(r.bytes_aliases)
	delete(r.xlib_aliases)
	delete(r.strconv_aliases)
	delete(r.xxhash_aliases)
	delete(r.sha1_aliases)
	delete(r.md5_aliases)
	delete(r.sha2_aliases)
	delete(r.crypto_hash_aliases)
	delete(r.datetime_aliases)
	delete(r.ed25519_aliases)
	delete(r.bits_aliases)
	delete(r.image_aliases)
	delete(r.image_png_aliases)
	delete(r.image_bmp_aliases)
	delete(r.image_jpeg_aliases)
	delete(r.hex_aliases)
	delete(r.diff_aliases)
	delete(r.sys_info_aliases)
	delete(r.testing_aliases)
	delete(r.net_aliases)
	delete(r.utf8_aliases)
	delete(r.log_aliases)
	delete(r.rand_aliases)
	delete(r.reflect_aliases)
	delete(r.reflect_lowered_aliases)
	delete(r.reflect_still_used)
	delete(r.dropped_import_aliases)
	delete(r.renamed_builtin_procs)
	delete(r.import_pkg_dirs)
	delete(r.hoisted_const_decls)
	for s in r.scratch {
		delete(s)
	}
	delete(r.scratch)
}

@(private = "file")
infer_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> Type_Info {
	return symtab_infer_expr(r.pkg, &r.scopes, r.src, expr, &r.file_globals, &r.import_pkg_dirs)
}

@(private = "file")
type_from_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> Type_Info {
	return symtab_type_from_expr(r.pkg, r.src, expr, &r.scopes, &r.import_pkg_dirs)
}

@(private = "file")
is_allocator_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	return symtab_is_allocator_expr(r.pkg, &r.scopes, r.src, expr, &r.file_globals, &r.import_pkg_dirs)
}

@(private = "file")
unwrap_auto_cast :: proc(expr: ^ast.Expr) -> (ac: ^ast.Auto_Cast, ok: bool) {
	cur := expr
	for cur != nil {
		if pe, is_pe := cur.derived_expr.(^ast.Paren_Expr); is_pe {
			cur = pe.expr
			continue
		}
		if a, is_ac := cur.derived_expr.(^ast.Auto_Cast); is_ac && a.expr != nil {
			return a, true
		}
		break
	}
	return nil, false
}

@(private = "file")
is_proc_type_text :: proc(t: string) -> bool {
	return strings.has_prefix(t, "proc ") || strings.has_prefix(t, "proc(") || strings.has_prefix(t, "proc\"")
}

@(private = "file")
normalize_auto_cast_type :: proc(r: ^Rewriter, ti: Type_Info) -> (target: Auto_Cast_Target, ok: bool) {
	raw := strings.trim_space(ti.raw_type)
	if len(raw) == 0 do return {}, false
	if strings.has_prefix(raw, "#type ") {
		raw = strings.trim_space(raw[len("#type "):])
	}
	if len(raw) == 0 do return {}, false
	if strings.contains(raw, "\n") || strings.contains(raw, "//") || strings.contains(raw, "/*") {
		return {}, false
	}
	if strings.contains(raw, "[dynamic]") || strings.contains(raw, "map[") || strings.contains(raw, "bit_field") {
		return {}, false
	}
	if strings.has_prefix(raw, "struct ") || strings.has_prefix(raw, "struct{") ||
	   strings.has_prefix(raw, "union ") || strings.has_prefix(raw, "union{") ||
	   strings.has_prefix(raw, "enum ") || strings.has_prefix(raw, "enum{") {
		return {}, false
	}

	norm := raw
	if strings.contains(norm, `"stdcall"`) {
		norm, _ = strings.replace_all(norm, `"stdcall"`, `"win64"`, context.temp_allocator)
	}
	if strings.contains(norm, `"fastcall"`) {
		norm, _ = strings.replace_all(norm, `"fastcall"`, `"win64"`, context.temp_allocator)
	}
	for tag in ([?]string{"#optional_ok", "#optional_allocator_error", "#bounds_check", "#no_bounds_check", "#no_broadcast", "#no_capture", "#const"}) {
		if strings.contains(norm, tag) {
			norm, _ = strings.replace_all(norm, tag, "", context.temp_allocator)
		}
	}
	norm = strings.trim_space(norm)
	if len(norm) == 0 do return {}, false

	switch norm {
	case "f16":
		math_alias := use_auto_import(r, .Math)
		norm = fmt.tprintf("%s.Float16", math_alias)
	case "runtime.Allocator", "mem.Allocator":
		norm = "Allocator"
	case "runtime.Logger":
		norm = "Logger"
	case "runtime.Context":
		norm = "Context"
	case "runtime.Source_Code_Location":
		norm = "Source_Place"
	case "runtime.Logger_Level":
		log_alias := use_auto_import(r, .Log)
		norm = fmt.tprintf("%s.Level", log_alias)
	case "runtime.Logger_Options":
		log_alias := use_auto_import(r, .Log)
		norm = fmt.tprintf("%s.Options", log_alias)
	case "linux.Fd":
		norm = "i32"
	case "runtime.Odin_OS_Type":
		tgt := use_auto_import(r, .Target)
		norm = fmt.tprintf("%s.Os", tgt)
	case "runtime.Odin_Arch_Type":
		tgt := use_auto_import(r, .Target)
		norm = fmt.tprintf("%s.Arch", tgt)
	case "runtime.Odin_Endian_Type":
		tgt := use_auto_import(r, .Target)
		norm = fmt.tprintf("%s.Endian", tgt)
	}

	return Auto_Cast_Target{
		type_str = norm,
		is_proc  = ti.is_proc_type || is_proc_type_text(norm),
	}, true
}

@(private = "file")
rewrite_auto_cast_with_target :: proc(r: ^Rewriter, ac: ^ast.Auto_Cast, target: Auto_Cast_Target, depth: int) {
	if ac == nil || ac.expr == nil do return
	// Visit inner expression first so child rewrites (e.g. map index reads) never discard our closing `)`.
	visit_expr(r, ac.expr, false, false, depth + 1)
	kw := "transmute" if target.is_proc else "cast"
	if _, already_paren := ac.expr.derived_expr.(^ast.Paren_Expr); already_paren {
		prefix := rewriter_owned(r, fmt.aprintf("%s(%s)", kw, target.type_str))
		edit_replace(&r.edits, ac.op.pos.offset, ac.expr.pos.offset, prefix, depth)
	} else {
		prefix := rewriter_owned(r, fmt.aprintf("%s(%s)(", kw, target.type_str))
		edit_replace(&r.edits, ac.op.pos.offset, ac.expr.pos.offset, prefix, depth)
		edit_close(&r.edits, ac.expr.end.offset, ")", depth)
	}
	inc_rule(r.stats, "auto_cast_resolved")
}

@(private = "file")
build_proc_return_targets :: proc(r: ^Rewriter, pt: ^ast.Proc_Type) -> []Auto_Cast_Target {
	if pt == nil || pt.results == nil || len(pt.results.list) == 0 do return nil
	targets := make([dynamic]Auto_Cast_Target, 0, len(pt.results.list), context.temp_allocator)
	for field in pt.results.list {
		if field == nil do continue
		type_expr: ^ast.Expr
		count := 1
		if field.type != nil {
			type_expr = field.type
			if len(field.names) > 1 {
				count = len(field.names)
			}
		} else if len(field.names) == 1 {
			type_expr = field.names[0]
		}
		target: Auto_Cast_Target
		if type_expr != nil {
			ti := type_from_expr(r, type_expr)
			rendered := strings.trim_space(edits_apply_range(r.src, type_expr.pos.offset, type_expr.end.offset, &r.edits, context.temp_allocator))
			if len(rendered) > 0 && !strings.contains(rendered, "\n") {
				target = Auto_Cast_Target{
					type_str      = rendered,
					is_proc       = ti.is_proc_type || is_proc_type_text(rendered),
					is_enum_error = is_nil_compared_enum(ti),
					is_os_error   = ti.type_name == "os.Error",
				}
			} else if is_nil_compared_enum(ti) {
				target.is_enum_error = true
				target.is_os_error = ti.type_name == "os.Error"
			}
		}
		for _ in 0..<count {
			append(&targets, target)
		}
	}
	return targets[:]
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
collect_ident_name :: proc(expr: ^ast.Expr, names: ^map[string]bool) {
	if expr == nil do return
	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		if len(e.name) > 0 && e.name != "_" {
			names[e.name] = true
		}
	case ^ast.Unary_Expr:
		if e.op.kind == .And {
			collect_ident_name(e.expr, names)
		}
	}
}

@(private = "file")
collect_field_list_names :: proc(fl: ^ast.Field_List, names: ^map[string]bool) {
	if fl == nil do return
	for field in fl.list {
		if field == nil do continue
		for n in field.names {
			collect_ident_name(n, names)
		}
	}
}

// Collects local variable, parameter, and loop variable names declared anywhere in the file
// so synthesized auto-import aliases never get shadowed by a local binding (e.g. a `memory` param).
@(private = "file")
collect_local_bind_names_stmt :: proc(stmt: ^ast.Stmt, names: ^map[string]bool) {
	if stmt == nil do return
	#partial switch s in stmt.derived_stmt {
	case ^ast.Value_Decl:
		for n in s.names do collect_ident_name(n, names)
		for v in s.values {
			if pl, ok := v.derived_expr.(^ast.Proc_Lit); ok {
				if pl.type != nil {
					collect_field_list_names(pl.type.params, names)
					collect_field_list_names(pl.type.results, names)
				}
				collect_local_bind_names_stmt(pl.body, names)
			}
		}
	case ^ast.Block_Stmt:
		for c in s.stmts do collect_local_bind_names_stmt(c, names)
	case ^ast.If_Stmt:
		collect_local_bind_names_stmt(s.init, names)
		collect_local_bind_names_stmt(s.body, names)
		collect_local_bind_names_stmt(s.else_stmt, names)
	case ^ast.When_Stmt:
		collect_local_bind_names_stmt(s.body, names)
		collect_local_bind_names_stmt(s.else_stmt, names)
	case ^ast.For_Stmt:
		collect_local_bind_names_stmt(s.init, names)
		collect_local_bind_names_stmt(s.post, names)
		collect_local_bind_names_stmt(s.body, names)
	case ^ast.Range_Stmt:
		collect_local_bind_names_stmt(s.init, names)
		for v in s.vals do collect_ident_name(v, names)
		collect_local_bind_names_stmt(s.body, names)
	case ^ast.Unroll_Range_Stmt:
		collect_ident_name(s.val0, names)
		collect_ident_name(s.val1, names)
		collect_local_bind_names_stmt(s.body, names)
	case ^ast.Switch_Stmt:
		collect_local_bind_names_stmt(s.init, names)
		collect_local_bind_names_stmt(s.body, names)
	case ^ast.Type_Switch_Stmt:
		if as, ok := s.tag.derived_stmt.(^ast.Assign_Stmt); ok {
			for lhs in as.lhs do collect_ident_name(lhs, names)
		}
		collect_local_bind_names_stmt(s.body, names)
	case ^ast.Case_Clause:
		for c in s.body do collect_local_bind_names_stmt(c, names)
	case ^ast.Defer_Stmt:
		collect_local_bind_names_stmt(s.stmt, names)
	case ^ast.Tag_Stmt:
		collect_local_bind_names_stmt(s.stmt, names)
	}
}

@(private = "file")
scan_file_imports :: proc(r: ^Rewriter, file: ^ast.File) {
	r.math_aliases = make(map[string]bool, 4)
	r.linalg_aliases = make(map[string]bool, 2)
	r.thread_aliases = make(map[string]bool, 2)
	r.tokenizer_aliases = make(map[string]bool, 2)
	r.runtime_aliases = make(map[string]bool, 4)
	r.strings_aliases = make(map[string]bool, 4)
	r.os_aliases = make(map[string]bool, 4)
	r.intrinsics_aliases = make(map[string]bool, 4)
	r.time_aliases = make(map[string]bool, 4)
	r.fmt_aliases = make(map[string]bool, 4)
	r.simd_aliases = make(map[string]bool, 4)
	r.slice_aliases = make(map[string]bool, 4)
	r.virtual_aliases = make(map[string]bool, 4)
	r.linux_aliases = make(map[string]bool, 4)
	r.mem_aliases = make(map[string]bool, 4)
	r.sync_aliases = make(map[string]bool, 4)
	r.base64_aliases = make(map[string]bool, 4)
	r.io_aliases = make(map[string]bool, 4)
	r.endian_aliases = make(map[string]bool, 4)
	r.filepath_aliases = make(map[string]bool, 4)
	r.json_aliases = make(map[string]bool, 4)
	r.queue_aliases = make(map[string]bool, 4)
	r.builtin_aliases = make(map[string]bool, 2)
	r.posix_aliases = make(map[string]bool, 2)
	r.bytes_aliases = make(map[string]bool, 2)
	r.xlib_aliases = make(map[string]bool, 2)
	r.strconv_aliases = make(map[string]bool, 2)
	r.xxhash_aliases = make(map[string]bool, 2)
	r.sha1_aliases = make(map[string]bool, 2)
	r.md5_aliases = make(map[string]bool, 2)
	r.sha2_aliases = make(map[string]bool, 2)
	r.crypto_hash_aliases = make(map[string]bool, 2)
	r.datetime_aliases = make(map[string]bool, 2)
	r.ed25519_aliases = make(map[string]bool, 2)
	r.bits_aliases = make(map[string]bool, 2)
	r.image_aliases = make(map[string]bool, 2)
	r.image_png_aliases = make(map[string]bool, 2)
	r.image_bmp_aliases = make(map[string]bool, 2)
	r.image_jpeg_aliases = make(map[string]bool, 2)
	r.hex_aliases = make(map[string]bool, 2)
	r.diff_aliases = make(map[string]bool, 2)
	r.sys_info_aliases = make(map[string]bool, 2)
	r.testing_aliases = make(map[string]bool, 2)
	r.net_aliases = make(map[string]bool, 2)
	r.utf8_aliases = make(map[string]bool, 2)
	r.log_aliases = make(map[string]bool, 2)
	r.rand_aliases = make(map[string]bool, 2)
	r.reflect_aliases = make(map[string]bool, 2)
	r.reflect_lowered_aliases = make(map[string]bool, 2)
	r.reflect_still_used = make(map[string]bool, 2)
	r.dropped_import_aliases = make(map[string]bool, 2)
	r.renamed_builtin_procs = make(map[string]string, 4)
	r.import_pkg_dirs = make(map[string]string, len(file.imports) + 4)

	proj := r.pkg.project if r.pkg != nil else nil
	resolve_file_import_dirs(file, proj, r.opts, &r.import_pkg_dirs)

	used_aliases := make(map[string]bool, len(file.imports) + 8, context.temp_allocator)
	local_names := make(map[string]bool, 32, context.temp_allocator)
	for decl in file.decls {
		collect_local_bind_names_stmt(decl, &local_names)
	}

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

		switch raw_path {
		case "formula:collections":
			r.auto_imports[.Collections].has_import = true
			r.auto_imports[.Collections].alias = alias
		case "formula:memory":
			r.mem_aliases[alias] = true
			r.auto_imports[.Memory].has_import = true
			r.auto_imports[.Memory].alias = alias
		case "core:mem":
			r.mem_aliases[alias] = true
			if !r.auto_imports[.Memory].has_import {
				r.auto_imports[.Memory].has_import = true
				r.auto_imports[.Memory].alias = alias
			}
		case "base:target":
			r.auto_imports[.Target].has_import = true
			r.auto_imports[.Target].alias = alias
		case "core:os", "formula:os":
			r.os_aliases[alias] = true
			r.auto_imports[.Os].has_import = true
			r.auto_imports[.Os].alias = alias
		case "core:math", "formula:math":
			r.math_aliases[alias] = true
			r.auto_imports[.Math].has_import = true
			r.auto_imports[.Math].alias = alias
		case "core:math/bits":
			r.bits_aliases[alias] = true
			if !r.auto_imports[.Math].has_import {
				r.auto_imports[.Math].has_import = true
				r.auto_imports[.Math].alias = alias
			}
		case "core:math/linalg":
			r.linalg_aliases[alias] = true
			if !r.auto_imports[.Math].has_import {
				r.auto_imports[.Math].has_import = true
				r.auto_imports[.Math].alias = alias
			}
		case "core:log", "formula:log":
			r.log_aliases[alias] = true
			r.auto_imports[.Log].has_import = true
			r.auto_imports[.Log].alias = alias
		case "core:encoding/endian":
			r.endian_aliases[alias] = true
		case "core:path/filepath", "formula:path":
			r.filepath_aliases[alias] = true
		case "core:strings", "formula:strings":
			r.strings_aliases[alias] = true
			r.auto_imports[.Strings].has_import = true
			r.auto_imports[.Strings].alias = alias
		case "core:bytes", "formula:bytes":
			r.bytes_aliases[alias] = true
		case "vendor:x11/xlib":
			r.xlib_aliases[alias] = true
			r.dropped_import_aliases[alias] = true
		case "core:sys/android":
			r.dropped_import_aliases[alias] = true
		case "base:runtime":
			r.runtime_aliases[alias] = true
		case "base:intrinsics":
			r.intrinsics_aliases[alias] = true
			r.auto_imports[.Intrinsics].has_import = true
			r.auto_imports[.Intrinsics].alias = alias
		case "core:time", "formula:temporal":
			r.time_aliases[alias] = true
			r.auto_imports[.Temporal].has_import = true
			r.auto_imports[.Temporal].alias = alias
		case "core:math/rand", "formula:random":
			r.rand_aliases[alias] = true
		case "core:time/datetime":
			r.datetime_aliases[alias] = true
		case "core:thread", "formula:threads":
			r.thread_aliases[alias] = true
			r.auto_imports[.Threads].has_import = true
			r.auto_imports[.Threads].alias = alias
		case "core:encoding/json", "formula:json":
			r.json_aliases[alias] = true
			r.auto_imports[.Json].has_import = true
			r.auto_imports[.Json].alias = alias
		case "core:fmt", "formula:format":
			r.fmt_aliases[alias] = true
			r.auto_imports[.Format].has_import = true
			r.auto_imports[.Format].alias = alias
		case "core:testing", "formula:testing":
			r.testing_aliases[alias] = true
		case "core:reflect", "formula:reflect":
			r.reflect_aliases[alias] = true
			r.auto_imports[.Reflect].has_import = true
			r.auto_imports[.Reflect].alias = alias
		case "core:simd", "formula:simd":
			r.simd_aliases[alias] = true
		case "core:slice", "formula:slice":
			r.slice_aliases[alias] = true
		case "core:mem/virtual":
			r.virtual_aliases[alias] = true
		case "core:sys/linux", "formula:linux":
			r.linux_aliases[alias] = true
			r.auto_imports[.Linux].has_import = true
			r.auto_imports[.Linux].alias = alias
		case "core:sync", "formula:sync":
			r.sync_aliases[alias] = true
		case "core:encoding/base64":
			r.base64_aliases[alias] = true
		case "core:io", "formula:io":
			r.io_aliases[alias] = true
			r.auto_imports[.Io].has_import = true
			r.auto_imports[.Io].alias = alias
		case "core:container/queue":
			r.queue_aliases[alias] = true
		case "base:builtin":
			r.builtin_aliases[alias] = true
		case "core:sys/posix", "formula:posix", "core:c/libc":
			r.posix_aliases[alias] = true
		case "core:strconv", "formula:strconv":
			r.strconv_aliases[alias] = true
		case "core:hash/xxhash":
			r.xxhash_aliases[alias] = true
		case "core:crypto/legacy/sha1":
			r.sha1_aliases[alias] = true
		case "core:crypto/legacy/md5":
			r.md5_aliases[alias] = true
		case "core:crypto/sha2":
			r.sha2_aliases[alias] = true
		case "core:crypto/hash":
			r.crypto_hash_aliases[alias] = true
		case "core:crypto/ed25519":
			r.ed25519_aliases[alias] = true
		case "core:image", "formula:image":
			r.image_aliases[alias] = true
		case "core:image/png":
			r.image_png_aliases[alias] = true
		case "core:image/bmp":
			r.image_bmp_aliases[alias] = true
		case "core:image/jpeg":
			r.image_jpeg_aliases[alias] = true
		case "core:encoding/hex":
			r.hex_aliases[alias] = true
		case "core:diff":
			r.diff_aliases[alias] = true
			r.dropped_import_aliases[alias] = true
		case "core:sys/info":
			r.sys_info_aliases[alias] = true
			r.dropped_import_aliases[alias] = true
		case "core:odin/tokenizer":
			r.tokenizer_aliases[alias] = true
			r.dropped_import_aliases[alias] = true
		case "core:net", "formula:net":
			r.net_aliases[alias] = true
		case "core:unicode/utf8", "formula:utf8":
			r.utf8_aliases[alias] = true
			r.auto_imports[.Utf8].has_import = true
			r.auto_imports[.Utf8].alias = alias
		case "formula:socket":
			r.auto_imports[.Socket].has_import = true
			r.auto_imports[.Socket].alias = alias
		}
	}

	// Collect top-level procs whose names shadow Formula's built-in types (`u16le`, `u32le`, `byte`, ...).
	for decl in file.decls {
		if vd, is_vd := decl.derived_stmt.(^ast.Value_Decl); is_vd && !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 {
			if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && is_formula_builtin_type_name(nid.name) {
				if _, is_pl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Proc_Lit); is_pl {
					r.renamed_builtin_procs[nid.name] = rewriter_owned(r, fmt.aprintf("_fn_%s", nid.name))
				}
			}
		}
	}

	for kind in Auto_Import_Kind {
		if r.auto_imports[kind].has_import do continue
		spec := AUTO_IMPORT_SPECS[kind]
		chosen := spec.candidates[len(spec.candidates) - 1]
		for cand in spec.candidates {
			if file.pkg_name == cand do continue
			if cand in used_aliases do continue
			if cand in local_names do continue
			if r.pkg != nil && cand in r.pkg.top_names do continue
			chosen = cand
			break
		}
		r.auto_imports[kind].alias = chosen
		used_aliases[chosen] = true
	}
}

@(private = "file")
inject_auto_imports :: proc(r: ^Rewriter, file: ^ast.File) {
	lines := strings.builder_make(context.temp_allocator)
	any_needed := false

	for kind in Auto_Import_Kind {
		slot := r.auto_imports[kind]
		if !slot.used || slot.has_import do continue
		spec := AUTO_IMPORT_SPECS[kind]
		if slot.alias == spec.default_name {
			fmt.sbprintf(&lines, "#import \"%s\"\n", spec.formula_path)
		} else {
			fmt.sbprintf(&lines, "%s :: #import \"%s\"\n", slot.alias, spec.formula_path)
		}
		inc_rule(r.stats, spec.stat_key)
		any_needed = true
	}

	if !any_needed do return
	block := strings.to_string(lines)

	last_imp: ^ast.Import_Decl
	for decl in file.decls {
		if imp, ok := decl.derived_stmt.(^ast.Import_Decl); ok {
			raw_path := unquote_string(imp.relpath.text)
			if raw_path == "base:builtin" || raw_path == "vendor:x11/xlib" || raw_path == "core:sys/android" {
				continue
			}
			last_imp = imp
		}
	}

	if last_imp != nil {
		_, line_end := line_span_at(r.src, last_imp.end.offset)
		ins: string
		if line_end == len(r.src) && (line_end == 0 || r.src[line_end - 1] != '\n') {
			ins = rewriter_owned(r, fmt.aprintf("\n%s", block))
		} else {
			ins = rewriter_owned(r, strings.clone(block))
		}
		edit_open(&r.edits, line_end, ins, 0)
		return
	}

	if file.pkg_decl != nil {
		_, line_end := line_span_at(r.src, file.pkg_decl.end.offset)
		ins: string
		if line_end == len(r.src) && (line_end == 0 || r.src[line_end - 1] != '\n') {
			ins = rewriter_owned(r, fmt.aprintf("\n\n%s", block))
		} else {
			ins = rewriter_owned(r, fmt.aprintf("\n%s", block))
		}
		edit_open(&r.edits, line_end, ins, 0)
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

@(private = "file")
is_addressable_lvalue :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return is_addressable_lvalue(r, e.expr)
	case ^ast.Ident, ^ast.Deref_Expr:
		return true
	case ^ast.Selector_Expr:
		return is_addressable_lvalue(r, e.expr) || infer_expr(r, e.expr).is_ptr
	case ^ast.Index_Expr:
		ti := infer_expr(r, e.expr)
		return ti.kind == .Slice || ti.kind == .Dynamic_Array || ti.is_ptr || is_addressable_lvalue(r, e.expr)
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

// Maps Odin core:math names to Formula's polymorphic formula:math names.
// Functions whose names already match polymorphic formula:math (floor, round, sqrt, sin, cos,
// tan, sincos, atan, atan2, asin, acos, pow, exp, log2, log10, is_nan, is_inf) stay untouched.
@(private = "file")
map_math_call :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "ceil":  return "ceiling", true
	case "trunc": return "truncate", true
	case "abs":   return "absolute", true
	case "ln":    return "log", true
	}
	return "", false
}

@(private = "file")
map_virtual_arena_name :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "Arena":              return "Growing_Arena", true
	case "Arena_Temp":         return "Growing_Arena_Temp", true
	case "arena_init_growing": return "growing_arena_init", true
	case "arena_init_static":  return "growing_arena_init", true
	case "arena_allocator":    return "growing_arena_allocator", true
	case "arena_free_all":     return "growing_arena_free_all", true
	case "arena_destroy":      return "growing_arena_destroy", true
	case "arena_temp_begin":   return "growing_arena_temp_begin", true
	case "arena_temp_end":     return "growing_arena_temp_end", true
	}
	return "", false
}

@(private = "file")
map_virtual_vmem_name :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "reserve":  return "vmem_reserve", true
	case "commit":   return "vmem_commit", true
	case "decommit": return "vmem_decommit", true
	case "release":  return "vmem_release", true
	case "protect":  return "vmem_protect", true
	}
	return "", false
}

@(private = "file")
map_runtime_arena_name :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "Arena":            return "Growing_Arena", true
	case "Arena_Temp":       return "Growing_Arena_Temp", true
	case "arena_init":       return "growing_arena_init", true
	case "arena_allocator":  return "growing_arena_allocator", true
	case "arena_destroy":    return "growing_arena_destroy", true
	case "arena_free_all":   return "growing_arena_free_all", true
	case "arena_temp_begin": return "growing_arena_temp_begin", true
	case "arena_temp_end":   return "growing_arena_temp_end", true
	}
	return "", false
}

@(private = "file")
map_mem_dynamic_arena_name :: proc(name: string) -> (mapped: string, ok: bool) {
	switch name {
	case "Dynamic_Arena":           return "Growing_Arena", true
	case "dynamic_arena_init":      return "growing_arena_init", true
	case "dynamic_arena_allocator": return "growing_arena_allocator", true
	case "dynamic_arena_destroy":   return "growing_arena_destroy", true
	case "dynamic_arena_reset", "dynamic_arena_free_all":
		return "growing_arena_free_all", true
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

// Computes exact array length for `[?]T{...}` when all element indices are statically known from the AST.
@(private)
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
	has_build_tag := false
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
			has_build_tag = true
			inc_rule(r.stats, "keep_build_tag")
		}
	}
	// Odin enforces OS suffixes (`*_windows.odin`, `*_windows_test.odin`, `*_linux.odin`, `*_linux_test.odin`)
	// automatically without an explicit `#+build` directive; Formula requires an explicit `#+build` tag.
	if !has_build_tag && len(r.filename) > 0 {
		base := filepath.base(r.filename)
		if strings.has_suffix(base, "_windows.odin") || strings.has_suffix(base, "_windows_test.odin") {
			edit_open(&r.edits, 0, "#+build windows\n", 0)
			inc_rule(r.stats, "inject_os_build_tag")
		} else if strings.has_suffix(base, "_linux.odin") || strings.has_suffix(base, "_linux_test.odin") {
			edit_open(&r.edits, 0, "#+build linux\n", 0)
			inc_rule(r.stats, "inject_os_build_tag")
		}
	}
}

@(private = "file")
rewrite_package_decl :: proc(r: ^Rewriter, pkg: ^ast.Package_Decl) {
	if pkg == nil do return
	start := pkg.token.pos.offset
	end := start + len(pkg.token.text)
	if start >= 0 && end <= len(r.src) && r.src[start:end] == "package" {
		edit_replace(&r.edits, start, end, "#module", 0)
		inc_rule(r.stats, "package_to_module")
	}
}

@(private = "file")
rewrite_import_prefix :: proc(r: ^Rewriter, imp: ^ast.Import_Decl, extra_alias: string, depth: int) {
	imp_start := imp.import_tok.pos.offset
	imp_end := imp_start + len(imp.import_tok.text)
	path_start := imp.relpath.pos.offset
	alias := imp.name.text if len(imp.name.text) > 0 else extra_alias
	if len(alias) > 0 {
		rep := rewriter_owned(r, fmt.aprintf("%s :: #import ", alias))
		edit_replace(&r.edits, imp_start, path_start, rep, depth)
		if len(imp.name.text) == 0 {
			inc_rule(r.stats, "insert_import_alias")
		}
	} else {
		edit_replace(&r.edits, imp_start, imp_end, "#import", depth)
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
	if raw_path == "base:builtin" || raw_path == "vendor:x11/xlib" || raw_path == "core:sys/android" ||
	   raw_path == "core:diff" || raw_path == "core:sys/info" || raw_path == "core:odin/tokenizer" {
		// Formula's prelude provides builtins; vendor:x11/xlib and core:sys/android fall back to portable branches;
		// core:diff, core:sys/info, and core:odin/tokenizer are lowered inline without a Formula module import.
		ls, le := line_span_at(r.src, imp.pos.offset)
		only_ws_before := len(strings.trim_space(r.src[ls:imp.pos.offset])) == 0
		after_end := le
		if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
		only_ws_after := imp.end.offset <= after_end && len(strings.trim_space(r.src[imp.end.offset:after_end])) == 0
		if only_ws_before && only_ws_after {
			edit_replace(&r.edits, ls, le, "", depth)
		} else {
			edit_replace(&r.edits, imp.pos.offset, imp.end.offset, "", depth)
		}
		if raw_path == "base:builtin" {
			inc_rule(r.stats, "strip_builtin_import")
		} else if raw_path == "core:diff" || raw_path == "core:sys/info" || raw_path == "core:odin/tokenizer" {
			inc_rule(r.stats, "strip_inlined_stdlib_import")
		} else {
			inc_rule(r.stats, "strip_unsupported_platform_import")
		}
		return
	}
	if r.opts != nil {
		if entry, found := r.opts.import_map[raw_path]; found {
			new_lit := rewriter_owned(r, fmt.aprintf("\"%s\"", entry.formula_path))
			path_start := imp.relpath.pos.offset
			path_end := path_start + len(imp.relpath.text)
			edit_replace(&r.edits, path_start, path_end, new_lit, depth)
			inc_rule(r.stats, "map_import")

			extra_alias := ""
			if len(imp.name.text) == 0 {
				formula_default := import_path_default_alias(entry.formula_path)
				if entry.default_alias != formula_default && len(entry.default_alias) > 0 {
					extra_alias = entry.default_alias
				}
			}
			rewrite_import_prefix(r, imp, extra_alias, depth)
			return
		}
	}

	if raw_path == "core:reflect" {
		// Deferred until after body walk: dropped if all `reflect.*` calls (e.g. `reflect.enum_string`) were lowered.
		return
	}
	rewrite_import_prefix(r, imp, "", depth)
	if !import_is_native_or_local(raw_path) {
		record_unmapped_import(r.stats, r.filename, imp.relpath.pos, raw_path)
	}
}

@(private = "file")
finalize_reflect_imports :: proc(r: ^Rewriter, file: ^ast.File) {
	if len(r.reflect_aliases) == 0 do return
	for imp in file.imports {
		if imp == nil do continue
		raw_path := unquote_string(imp.relpath.text)
		if raw_path != "core:reflect" do continue
		alias := imp.name.text if len(imp.name.text) > 0 else import_path_default_alias(raw_path)
		if alias in r.reflect_lowered_aliases && !(alias in r.reflect_still_used) {
			ls, le := line_span_at(r.src, imp.pos.offset)
			only_ws_before := len(strings.trim_space(r.src[ls:imp.pos.offset])) == 0
			after_end := le
			if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
			only_ws_after := imp.end.offset <= after_end && len(strings.trim_space(r.src[imp.end.offset:after_end])) == 0
			if only_ws_before && only_ws_after {
				edit_replace(&r.edits, ls, le, "", 1)
			} else {
				edit_replace(&r.edits, imp.pos.offset, imp.end.offset, "", 1)
			}
			inc_rule(r.stats, "strip_inlined_reflect_import")
		} else {
			path_start := imp.relpath.pos.offset
			path_end := path_start + len(imp.relpath.text)
			edit_replace(&r.edits, path_start, path_end, "\"formula:reflect\"", 1)
			rewrite_import_prefix(r, imp, "", 1)
			inc_rule(r.stats, "map_import")
		}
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
Deferred_Attr_Kind :: enum u8 {
	None,
	Deferred_None,
	Deferred_In,
	Deferred_Out,
	Deferred_In_Out,
	Deferred_In_By_Ptr,
}

@(private = "file")
Deferred_Proc_Info :: struct {
	kind:        Deferred_Attr_Kind,
	callee_expr: ^ast.Expr,
	proc_lit:    ^ast.Proc_Lit,
	name_ident:  ^ast.Ident,
}

@(private = "file")
deferred_attr_kind_of :: proc(name: string) -> Deferred_Attr_Kind {
	switch name {
	case "deferred_none":      return .Deferred_None
	case "deferred_in":        return .Deferred_In
	case "deferred_out":       return .Deferred_Out
	case "deferred_in_out":    return .Deferred_In_Out
	case "deferred_in_by_ptr": return .Deferred_In_By_Ptr
	}
	return .None
}

@(private = "file")
extract_deferred_proc_attr :: proc(vd: ^ast.Value_Decl, is_top_level: bool) -> (info: Deferred_Proc_Info, ok: bool) {
	if !is_top_level || vd == nil || vd.is_mutable || vd.type != nil do return {}, false
	if len(vd.names) != 1 || len(vd.values) != 1 || len(vd.attributes) == 0 do return {}, false
	nid, is_id := vd.names[0].derived_expr.(^ast.Ident)
	if !is_id || nid.name == "_" do return {}, false
	pl, is_pl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Proc_Lit)
	if !is_pl || pl.type == nil || pl.body == nil do return {}, false

	for attr in vd.attributes {
		if attr == nil do continue
		for elem in attr.elems {
			if elem == nil do continue
			fv, is_fv := elem.derived_expr.(^ast.Field_Value)
			if !is_fv || fv.field == nil || fv.value == nil do continue
			fid, is_fid := fv.field.derived_expr.(^ast.Ident)
			if !is_fid do continue
			dk := deferred_attr_kind_of(fid.name)
			if dk != .None {
				return Deferred_Proc_Info{
					kind        = dk,
					callee_expr = fv.value,
					proc_lit    = pl,
					name_ident  = nid,
				}, true
			}
		}
	}
	return {}, false
}

// Lowers a top-level procedure carrying Odin's `@(deferred_*)` attribute into a Formula `#expand`
// wrapper (preserving the original name, visibility, parameters, and returns) plus a file-private
// `__<name>_impl` holding the original body so internal returns/defers remain intact.
@(private = "file")
lower_deferred_proc_decl :: proc(r: ^Rewriter, vd: ^ast.Value_Decl, info: Deferred_Proc_Info, depth: int) {
	visit_expr(r, info.callee_expr, false, false, depth + 2)
	callee_txt := strings.trim_space(edits_apply_range(r.src, info.callee_expr.pos.offset, info.callee_expr.end.offset, &r.edits, context.temp_allocator))

	Param_Forward :: struct {
		name:        string,
		is_variadic: bool,
	}
	params := make([dynamic]Param_Forward, 0, 8, context.temp_allocator)
	synth_param_idx := 0
	if info.proc_lit.type.params != nil {
		for field in info.proc_lit.type.params.list {
			if field == nil do continue
			is_var := false
			if field.type != nil {
				_, is_var = field.type.derived_expr.(^ast.Ellipsis)
			}
			has_names := len(field.names) > 0 && (field.type != nil || field.default_value != nil)
			if has_names {
				for raw_name_expr in field.names {
					if raw_name_expr == nil do continue
					name_expr := raw_name_expr
					if pt_expr, is_pt := name_expr.derived_expr.(^ast.Poly_Type); is_pt && pt_expr.type != nil {
						name_expr = pt_expr.type
					}
					if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "_" {
						syn := rewriter_owned(r, fmt.aprintf("__deferred_p%d", synth_param_idx))
						synth_param_idx += 1
						// Odin's parser synthesizes an `Ident("_")` at `field.type.pos` for unnamed parameters (`proc(int, ^T)`).
						// Only replace in place when the source actually has an explicit `_` before the type.
						is_explicit_blank := id.pos.offset >= 0 && id.end.offset <= len(r.src) && r.src[id.pos.offset:id.end.offset] == "_" && (field.type == nil || id.end.offset <= field.type.pos.offset)
						if is_explicit_blank {
							edit_discard_range(&r.edits, id.pos.offset, id.end.offset)
							edit_replace(&r.edits, id.pos.offset, id.end.offset, syn, depth + 2)
						} else if field.type != nil {
							prefix := rewriter_owned(r, fmt.aprintf("%s: ", syn))
							edit_open(&r.edits, field.type.pos.offset, prefix, depth + 1)
						}
						append(&params, Param_Forward{name = syn, is_variadic = is_var})
					} else {
						pname := strings.trim_space(edits_apply_range(r.src, name_expr.pos.offset, name_expr.end.offset, &r.edits, context.temp_allocator))
						append(&params, Param_Forward{name = pname, is_variadic = is_var})
					}
				}
			} else if field.type != nil {
				syn := rewriter_owned(r, fmt.aprintf("__deferred_p%d", synth_param_idx))
				synth_param_idx += 1
				prefix := rewriter_owned(r, fmt.aprintf("%s: ", syn))
				edit_open(&r.edits, field.type.pos.offset, prefix, depth + 1)
				append(&params, Param_Forward{name = syn, is_variadic = is_var})
			} else {
				for type_expr in field.names {
					if type_expr == nil do continue
					_, expr_var := type_expr.derived_expr.(^ast.Ellipsis)
					syn := rewriter_owned(r, fmt.aprintf("__deferred_p%d", synth_param_idx))
					synth_param_idx += 1
					prefix := rewriter_owned(r, fmt.aprintf("%s: ", syn))
					edit_open(&r.edits, type_expr.pos.offset, prefix, depth + 1)
					append(&params, Param_Forward{name = syn, is_variadic = expr_var})
				}
			}
		}
	}

	ret_count := 0
	all_named_returns := true
	named_returns := make([dynamic]string, 0, 4, context.temp_allocator)
	if info.proc_lit.type.results != nil && len(info.proc_lit.type.results.list) > 0 {
		for field in info.proc_lit.type.results.list {
			if field == nil do continue
			has_names := len(field.names) > 0 && (field.type != nil || field.default_value != nil)
			if has_names {
				for name_expr in field.names {
					if name_expr == nil do continue
					ret_count += 1
					if id, is_id := name_expr.derived_expr.(^ast.Ident); is_id && id.name == "_" {
						all_named_returns = false
					} else {
						rname := strings.trim_space(edits_apply_range(r.src, name_expr.pos.offset, name_expr.end.offset, &r.edits, context.temp_allocator))
						if len(rname) == 0 || rname == "_" {
							all_named_returns = false
						} else {
							append(&named_returns, rname)
						}
					}
				}
			} else {
				all_named_returns = false
				ret_count += max(1, len(field.names))
			}
		}
	}
	if ret_count == 0 {
		all_named_returns = false
	}

	ret_vars := make([dynamic]string, 0, ret_count, context.temp_allocator)
	if ret_count > 0 {
		if all_named_returns {
			for rname in named_returns {
				append(&ret_vars, rname)
			}
		} else {
			for i := 0; i < ret_count; i += 1 {
				append(&ret_vars, fmt.tprintf("__deferred_r%d", i))
			}
		}
	}

	pt := info.proc_lit.type
	sig_end := pt.end.offset
	if pt.tags != {} {
		if pt.results != nil && pt.results.end.offset > 0 {
			sig_end = pt.results.end.offset
		} else if pt.params != nil && pt.params.close.offset > 0 {
			sig_end = pt.params.close.offset + 1
		}
	}
	if pt.results != nil && pt.results.close.offset > pt.results.open.offset {
		if pt.results.close.offset + 1 > sig_end {
			sig_end = pt.results.close.offset + 1
		}
	} else if pt.results == nil && pt.params != nil && pt.params.close.offset > pt.params.open.offset {
		if pt.params.close.offset + 1 > sig_end {
			sig_end = pt.params.close.offset + 1
		}
	}
	if len(info.proc_lit.where_clauses) > 0 {
		last_wc := info.proc_lit.where_clauses[len(info.proc_lit.where_clauses) - 1]
		if last_wc != nil && last_wc.end.offset > sig_end {
			sig_end = last_wc.end.offset
		}
	}
	sig_txt := strings.trim_space(edits_apply_range(r.src, pt.pos.offset, sig_end, &r.edits, context.temp_allocator))

	orig_name := strings.trim_space(edits_apply_range(r.src, info.name_ident.pos.offset, info.name_ident.end.offset, &r.edits, context.temp_allocator))
	impl_name := rewriter_owned(r, fmt.aprintf("__%s_impl", orig_name))
	edit_discard_range(&r.edits, info.name_ident.pos.offset, info.name_ident.end.offset)
	edit_replace(&r.edits, info.name_ident.pos.offset, info.name_ident.end.offset, impl_name, depth)

	kept_attrs := make([dynamic]string, 0, 4, context.temp_allocator)
	first_attr: ^ast.Attribute
	for attr in vd.attributes {
		if attr == nil do continue
		if first_attr == nil || attr.pos.offset < first_attr.pos.offset {
			first_attr = attr
		}
		for elem in attr.elems {
			if elem == nil do continue
			#partial switch e in elem.derived_expr {
			case ^ast.Ident:
				if e.name == "require_results" {
					inc_rule(r.stats, "attr_strip_require_results_on_expand")
				} else if is_formula_builtin_attr(e.name) {
					append(&kept_attrs, e.name)
					inc_rule(r.stats, fmt.tprintf("attr_keep_%s", e.name))
				} else {
					inc_rule(r.stats, "attr_strip_unknown")
					record_flag(r.stats, r.filename, e.pos, "stripped_attribute", e.name)
				}
			case ^ast.Field_Value:
				key_name := ""
				if id, ok := e.field.derived_expr.(^ast.Ident); ok {
					key_name = id.name
				}
				if deferred_attr_kind_of(key_name) != .None {
					// Lowered into an #expand wrapper below.
				} else if key_name == "private" {
					if lit, ok := e.value.derived_expr.(^ast.Basic_Lit); ok {
						val := unquote_string(lit.tok.text)
						if val == "package" {
							append(&kept_attrs, "private")
							inc_rule(r.stats, "attr_private_package_to_private")
						} else {
							append(&kept_attrs, r.src[elem.pos.offset:elem.end.offset])
							inc_rule(r.stats, "attr_keep_private_file")
						}
					} else {
						append(&kept_attrs, r.src[elem.pos.offset:elem.end.offset])
					}
				} else if key_name == "default_calling_convention" {
					if lit, ok := e.value.derived_expr.(^ast.Basic_Lit); ok {
						val := unquote_string(lit.tok.text)
						if val == "stdcall" {
							append(&kept_attrs, `default_calling_convention = "win64"`)
							inc_rule(r.stats, "calling_conv_stdcall_to_win64")
						} else {
							append(&kept_attrs, r.src[elem.pos.offset:elem.end.offset])
							inc_rule(r.stats, "attr_keep_default_cc")
						}
					} else {
						append(&kept_attrs, r.src[elem.pos.offset:elem.end.offset])
					}
				} else if is_formula_kept_kv_attr(key_name) {
					append(&kept_attrs, r.src[elem.pos.offset:elem.end.offset])
					inc_rule(r.stats, "attr_keep_kv")
				} else {
					inc_rule(r.stats, "attr_strip_odin_kv")
					record_flag(r.stats, r.filename, elem.pos, "stripped_attribute", key_name)
				}
			case:
				inc_rule(r.stats, "attr_strip_expr")
				record_flag(r.stats, r.filename, elem.pos, "stripped_attribute", r.src[elem.pos.offset:elem.end.offset])
			}
		}
	}
	if first_attr == nil do return

	ls, _ := line_span_at(r.src, first_attr.pos.offset)
	indent := r.src[ls:first_attr.pos.offset]
	for i := 0; i < len(indent); i += 1 {
		if indent[i] != ' ' && indent[i] != '\t' {
			indent = ""
			break
		}
	}

	b := strings.builder_make(context.temp_allocator)
	if len(kept_attrs) > 0 {
		strings.write_string(&b, "@(")
		for item, idx in kept_attrs {
			if idx > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, item)
		}
		strings.write_string(&b, ")\n")
		strings.write_string(&b, indent)
	}
	strings.write_string(&b, orig_name)
	strings.write_string(&b, " :: ")
	strings.write_string(&b, sig_txt)
	strings.write_string(&b, " #expand {\n")

	strings.write_string(&b, indent)
	strings.write_byte(&b, '\t')
	if ret_count > 0 {
		for rv, idx in ret_vars {
			if idx > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, rv)
		}
		if all_named_returns {
			strings.write_string(&b, " = ")
		} else {
			strings.write_string(&b, " := ")
		}
	}
	strings.write_string(&b, impl_name)
	strings.write_byte(&b, '(')
	for p, idx in params {
		if idx > 0 do strings.write_string(&b, ", ")
		if p.is_variadic do strings.write_string(&b, "..")
		strings.write_string(&b, p.name)
	}
	strings.write_string(&b, ")\n")

	strings.write_string(&b, indent)
	strings.write_string(&b, "\tdefer ")
	strings.write_string(&b, callee_txt)
	strings.write_byte(&b, '(')
	defer_arg_count := 0
	switch info.kind {
	case .None, .Deferred_None:
		// No arguments.
	case .Deferred_In:
		for p in params {
			if defer_arg_count > 0 do strings.write_string(&b, ", ")
			if p.is_variadic do strings.write_string(&b, "..")
			strings.write_string(&b, p.name)
			defer_arg_count += 1
		}
	case .Deferred_Out:
		for rv in ret_vars {
			if defer_arg_count > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, rv)
			defer_arg_count += 1
		}
	case .Deferred_In_Out:
		for p in params {
			if defer_arg_count > 0 do strings.write_string(&b, ", ")
			if p.is_variadic do strings.write_string(&b, "..")
			strings.write_string(&b, p.name)
			defer_arg_count += 1
		}
		for rv in ret_vars {
			if defer_arg_count > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, rv)
			defer_arg_count += 1
		}
	case .Deferred_In_By_Ptr:
		for p in params {
			if defer_arg_count > 0 do strings.write_string(&b, ", ")
			strings.write_byte(&b, '&')
			strings.write_string(&b, p.name)
			defer_arg_count += 1
		}
	}
	strings.write_string(&b, ")\n")

	if ret_count > 0 {
		strings.write_string(&b, indent)
		strings.write_string(&b, "\treturn")
		if !all_named_returns {
			strings.write_byte(&b, ' ')
			for rv, idx in ret_vars {
				if idx > 0 do strings.write_string(&b, ", ")
				strings.write_string(&b, rv)
			}
		}
		strings.write_byte(&b, '\n')
	}

	strings.write_string(&b, indent)
	strings.write_string(&b, "}\n\n")
	strings.write_string(&b, indent)
	strings.write_string(&b, `@(private = "file")`)

	for attr in vd.attributes {
		if attr == nil do continue
		edit_discard_range(&r.edits, attr.pos.offset, attr.end.offset)
	}
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, first_attr.pos.offset, first_attr.end.offset, rep, depth)

	for attr in vd.attributes {
		if attr == nil || attr == first_attr do continue
		a_start := attr.pos.offset
		a_end := attr.end.offset
		a_ls, a_le := line_span_at(r.src, a_start)
		only_ws_before := len(strings.trim_space(r.src[a_ls:a_start])) == 0
		after_end := a_le
		if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
		only_ws_after := a_end <= after_end && len(strings.trim_space(r.src[a_end:after_end])) == 0
		if only_ws_before && only_ws_after {
			edit_replace(&r.edits, a_ls, a_le, "", depth)
		} else {
			if a_start > first_attr.end.offset && (r.src[a_start - 1] == ' ' || r.src[a_start - 1] == '\t') {
				a_start -= 1
			} else if a_end < len(r.src) && (r.src[a_end] == ' ' || r.src[a_end] == '\t') {
				a_end += 1
			}
			edit_replace(&r.edits, a_start, a_end, "", depth)
		}
	}

	inc_rule(r.stats, "lower_deferred_proc")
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
	// `push_context` and `is` are keywords in Formula but plain identifiers in Odin.
	if id.name == "push_context" {
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "push_context_", depth)
		inc_rule(r.stats, "rename_formula_keyword_ident")
	} else if id.name == "is" {
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "is_", depth)
		inc_rule(r.stats, "rename_formula_keyword_ident")
	}
}

// Rewrites Odin compile-time target constants (`ODIN_OS`, `ODIN_ARCH`, `ODIN_ENDIAN`, `ODIN_DEBUG`, `ODIN_TEST`).
@(private = "file")
try_rewrite_odin_target_const :: proc(r: ^Rewriter, id: ^ast.Ident, depth: int) -> bool {
	if id == nil do return false
	if !is_builtin_unshadowed(r, id.name) do return false
	if r.pkg != nil && id.name in r.pkg.top_names do return false

	switch id.name {
	case "ODIN_OS":
		tgt := use_auto_import(r, .Target)
		rep := rewriter_owned(r, fmt.aprintf("%s.OS", tgt))
		edit_replace(&r.edits, id.pos.offset, id.end.offset, rep, depth)
		inc_rule(r.stats, "odin_target_const")
		return true
	case "ODIN_ARCH":
		tgt := use_auto_import(r, .Target)
		rep := rewriter_owned(r, fmt.aprintf("%s.ARCH", tgt))
		edit_replace(&r.edits, id.pos.offset, id.end.offset, rep, depth)
		inc_rule(r.stats, "odin_target_const")
		return true
	case "ODIN_ENDIAN":
		tgt := use_auto_import(r, .Target)
		rep := rewriter_owned(r, fmt.aprintf("%s.ENDIAN", tgt))
		edit_replace(&r.edits, id.pos.offset, id.end.offset, rep, depth)
		inc_rule(r.stats, "odin_target_const")
		return true
	case "ODIN_DEBUG":
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "#config(DEBUG, false)", depth)
		inc_rule(r.stats, "odin_debug_to_config")
		return true
	case "ODIN_TEST":
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "#config(TEST, false)", depth)
		inc_rule(r.stats, "odin_test_to_config")
		return true
	case "ODIN_VERSION":
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "\"formula-0.5\"", depth)
		inc_rule(r.stats, "odin_version_const")
		return true
	case "ODIN_COMPILER":
		edit_replace(&r.edits, id.pos.offset, id.end.offset, "\"formula\"", depth)
		inc_rule(r.stats, "odin_compiler_const")
		return true
	}
	return false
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
			// Odin exact-bits hex float literal (`0h7ff8_0000_0000_0000`): lower IEEE NaN/Inf bit patterns
			// to compile-time `math.NAN_F64`/`math.INF_F64` constants (Formula's `transmute` is not const-eval).
			hex_body := text[2:]
			digit_count := 0
			bits: u64 = 0
			valid_hex := true
			for i := 0; i < len(hex_body); i += 1 {
				ch := hex_body[i]
				if ch == '_' do continue
				digit_count += 1
				v: u64
				if ch >= '0' && ch <= '9' {
					v = u64(ch - '0')
				} else if ch >= 'a' && ch <= 'f' {
					v = u64(ch - 'a' + 10)
				} else if ch >= 'A' && ch <= 'F' {
					v = u64(ch - 'A' + 10)
				} else {
					valid_hex = false
				}
				bits = (bits << 4) | v
			}
			rep: string
			if valid_hex && digit_count <= 8 {
				if bits == 0x7f80_0000 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.INF_F32", m))
				} else if bits == 0xff80_0000 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.NEG_INF_F32", m))
				} else if (bits & 0x7f80_0000) == 0x7f80_0000 && (bits & 0x007f_ffff) != 0 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.NAN_F32", m))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("transmute(f32)u32(0x%s)", hex_body))
				}
			} else if valid_hex {
				if bits == 0x7ff0_0000_0000_0000 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.INF_F64", m))
				} else if bits == 0xfff0_0000_0000_0000 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.NEG_INF_F64", m))
				} else if (bits & 0x7ff0_0000_0000_0000) == 0x7ff0_0000_0000_0000 && (bits & 0x000f_ffff_ffff_ffff) != 0 {
					m := use_auto_import(r, .Math)
					rep = rewriter_owned(r, fmt.aprintf("%s.NAN_F64", m))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("transmute(f64)u64(0x%s)", hex_body))
				}
			} else if digit_count <= 8 {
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
	blank_field_count := 0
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

		// If a struct field uses `using bits: bit_field u8 { ... }` (or a named `bit_field` type),
		// strip `using` because Formula lowers the field type to the backing integer type (`u8`).
		if is_struct_fields && .Using in field.flags && field.type != nil {
			_, is_bf := field.type.derived_expr.(^ast.Bit_Field_Type)
			if !is_bf {
				fti := type_from_expr(r, field.type)
				is_bf = fti.kind == .Bit_Field
			}
			if is_bf {
				if strip_token_in_span(r, prefix_lo, prefix_hi, "using", depth) {
					inc_rule(r.stats, "strip_using_on_bit_field")
				}
			}
		}

		saved_non_val := r.in_non_value_ident
		r.in_non_value_ident = field.type != nil
		for name in field.names {
			if is_struct_fields {
				if id, is_id := name.derived_expr.(^ast.Ident); is_id && id.name == "_" {
					blank_field_count += 1
					if blank_field_count > 1 {
						rep := rewriter_owned(r, fmt.aprintf("_pad_%d", blank_field_count - 1))
						edit_replace(&r.edits, id.pos.offset, id.end.offset, rep, depth + 1)
						inc_rule(r.stats, "disambiguate_blank_struct_field")
						continue
					}
				}
			}
			visit_expr(r, name, false, false, depth + 1)
		}
		r.in_non_value_ident = saved_non_val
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
		} else if d.field != nil {
			if eid, is_eid := d.expr.derived_expr.(^ast.Ident); is_eid && len(eid.name) > 0 && eid.name[0] >= 'A' && eid.name[0] <= 'Z' {
				inferred_type = eid.name
			} else if dse, is_dse := d.expr.derived_expr.(^ast.Selector_Expr); is_dse && dse.field != nil && len(dse.field.name) > 0 && dse.field.name[0] >= 'A' && dse.field.name[0] <= 'Z' {
				inferred_type = edits_apply_range(r.src, d.expr.pos.offset, d.expr.end.offset, &r.edits, context.temp_allocator)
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
		name0, _ := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			// In both Odin and Formula, `for &v in slice` binds `v` as a mutable element reference (value type, not `^T`).
			elem_ti := symtab_elem_type(r.pkg, container_ti, &r.import_pkg_dirs)
			scope_set(&r.scopes, name0, elem_ti)
		}
		if len(vals) >= 2 {
			name1, _ := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				if container_ti.kind == .Fixed_Array && container_ti.is_enum_indexed {
					scope_set(&r.scopes, name1, Type_Info{kind = .Enum, type_name = container_ti.key_type, raw_type = container_ti.key_type})
				} else {
					scope_set(&r.scopes, name1, Type_Info{type_name = "int", raw_type = "int"})
				}
			}
		}
	case .Map:
		key_ti, val_ti := symtab_map_kv_types(r.pkg, container_ti, &r.import_pkg_dirs)
		name0, _ := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			scope_set(&r.scopes, name0, key_ti)
		}
		if len(vals) >= 2 {
			name1, _ := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				scope_set(&r.scopes, name1, val_ti)
			}
		}
	case .Bit_Set:
		name0, _ := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			bs_ti := Type_Info{}
			if len(container_ti.key_type) > 0 {
				bs_name := container_ti.key_type
				bs_pkg := container_ti.pkg_dir
				if dot := strings.index_byte(bs_name, '.'); dot > 0 {
					alias := bs_name[:dot]
					tname := bs_name[dot + 1:]
					if target_dir, ok := r.import_pkg_dirs[alias]; ok {
						bs_pkg = target_dir
					}
					bs_name = tname
				}
				bs_ti = Type_Info{kind = .Enum, type_name = bs_name, raw_type = container_ti.key_type, pkg_dir = bs_pkg}
			}
			scope_set(&r.scopes, name0, bs_ti)
		}
		if len(vals) >= 2 {
			name1, _ := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				scope_set(&r.scopes, name1, Type_Info{type_name = "int", raw_type = "int"})
			}
		}
	case .Json_Object:
		name0, _ := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			key_ti := Type_Info{kind = .String, type_name = "string", raw_type = "string"}
			scope_set(&r.scopes, name0, key_ti)
		}
		if len(vals) >= 2 {
			name1, _ := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				scope_set(&r.scopes, name1, {})
			}
		}
	case .Enum:
		name0, _ := extract_ident_and_ref(vals[0])
		if len(name0) > 0 {
			scope_set(&r.scopes, name0, container_ti)
		}
		if len(vals) >= 2 {
			name1, _ := extract_ident_and_ref(vals[1])
			if len(name1) > 0 {
				if container_ti.kind == .Fixed_Array && container_ti.is_enum_indexed {
					scope_set(&r.scopes, name1, Type_Info{kind = .Enum, type_name = container_ti.key_type, raw_type = container_ti.key_type})
				} else {
					scope_set(&r.scopes, name1, Type_Info{type_name = "int", raw_type = "int"})
				}
			}
		}
	case .String, .Source_Place, .Tick, .RW_Mutex, .Json_Array, .Json_Parse_Error, .Bool_Ok, .Union, .Bit_Field, .Other:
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
extract_range_var_ident :: proc(expr: ^ast.Expr) -> (name: string, by_ref: bool) {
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

@(private = "file")
safe_formula_ident :: proc(name: string) -> string {
	if name == "push_context" do return "push_context_"
	return name
}

@(private = "file")
Strings_Two_Val_Kind :: enum u8 {
	None,
	Clone,
	Clone_From_Cstring,
	Concatenate,
	Replace_All,
	Join,
}

@(private = "file")
classify_strings_two_val_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> Strings_Two_Val_Kind {
	if e == nil do return .None
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return .None
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || !(pkg_id.name in r.strings_aliases) || scope_has_local(&r.scopes, pkg_id.name) {
		return .None
	}
	switch se.field.name {
	case "clone":
		if len(e.args) >= 1 && len(e.args) <= 2 do return .Clone
	case "clone_from_cstring":
		if len(e.args) >= 1 && len(e.args) <= 2 do return .Clone_From_Cstring
	case "concatenate":
		if len(e.args) >= 1 && len(e.args) <= 2 do return .Concatenate
	case "replace_all":
		if len(e.args) >= 3 && len(e.args) <= 4 do return .Replace_All
	case "join":
		if len(e.args) >= 2 && len(e.args) <= 3 do return .Join
	}
	return .None
}

@(private = "file")
rewrite_strings_clone_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	str_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "s":         str_expr = fv.value
				}
				continue
			}
		}
		if str_expr == nil {
			str_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if str_expr == nil do return

	visit_expr(r, str_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	str_txt := edits_apply_range(r.src, str_expr.pos.offset, str_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	fn_name := "clone" if two_value else "clone_or_empty"
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s)", pkg_id.name, fn_name, alloc_txt, str_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	if two_value {
		inc_rule(r.stats, "strings_clone_two_value")
	} else {
		inc_rule(r.stats, "strings_clone_or_empty")
	}
}

@(private = "file")
rewrite_strings_concatenate_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	parts_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "a", "parts": parts_expr = fv.value
				}
				continue
			}
		}
		if parts_expr == nil {
			parts_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if parts_expr == nil do return

	visit_expr(r, parts_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	parts_txt := edits_apply_range(r.src, parts_expr.pos.offset, parts_expr.end.offset, &r.edits, context.temp_allocator)
	// Wrap untyped compound literal `{a, b}` as `[]string{a, b}` because Formula requires explicit slice type.
	unwrapped := parts_expr
	for {
		if pe, is_pe := unwrapped.derived_expr.(^ast.Paren_Expr); is_pe {
			unwrapped = pe.expr
			continue
		}
		break
	}
	if cl, is_cl := unwrapped.derived_expr.(^ast.Comp_Lit); is_cl && cl.type == nil {
		cl_txt := edits_apply_range(r.src, cl.pos.offset, cl.end.offset, &r.edits, context.temp_allocator)
		parts_txt = fmt.tprintf("[]string%s", cl_txt)
	}

	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.concatenate(%s, %s)", pkg_id.name, alloc_txt, parts_txt))
		inc_rule(r.stats, "strings_concatenate_two_value")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.concatenate(%s, %s) or_else \"\")", pkg_id.name, alloc_txt, parts_txt))
		inc_rule(r.stats, "strings_concatenate")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
}

@(private = "file")
rewrite_strings_replace_all_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	s_expr: ^ast.Expr
	old_expr: ^ast.Expr
	new_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "s":         s_expr = fv.value
				case "old":       old_expr = fv.value
				case "new":       new_expr = fv.value
				}
				continue
			}
		}
		if s_expr == nil {
			s_expr = arg
		} else if old_expr == nil {
			old_expr = arg
		} else if new_expr == nil {
			new_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if s_expr == nil || old_expr == nil || new_expr == nil do return

	visit_expr(r, s_expr, false, false, depth + 1)
	visit_expr(r, old_expr, false, false, depth + 1)
	visit_expr(r, new_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
	old_txt := edits_apply_range(r.src, old_expr.pos.offset, old_expr.end.offset, &r.edits, context.temp_allocator)
	new_txt := edits_apply_range(r.src, new_expr.pos.offset, new_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.replace_all(%s, %s, %s, %s)", pkg_id.name, alloc_txt, s_txt, old_txt, new_txt))
		inc_rule(r.stats, "strings_replace_all")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.replace_all(%s, %s, %s, %s) or_else \"\")", pkg_id.name, alloc_txt, s_txt, old_txt, new_txt))
		inc_rule(r.stats, "strings_replace_all_one_value")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
}

@(private = "file")
rewrite_strings_clone_from_cstring_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	cstr_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "ptr", "s":  cstr_expr = fv.value
				}
				continue
			}
		}
		if cstr_expr == nil {
			cstr_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if cstr_expr == nil do return

	visit_expr(r, cstr_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	cstr_txt := edits_apply_range(r.src, cstr_expr.pos.offset, cstr_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	fn_name := "clone" if two_value else "clone_or_empty"
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s, string(%s))", pkg_id.name, fn_name, alloc_txt, cstr_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strings_clone_from_cstring")
}

@(private = "file")
rewrite_strings_join_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	parts_expr: ^ast.Expr
	sep_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":          alloc_expr = fv.value
				case "a", "parts", "elems": parts_expr = fv.value
				case "sep", "separator":   sep_expr = fv.value
				}
				continue
			}
		}
		if parts_expr == nil {
			parts_expr = arg
		} else if sep_expr == nil {
			sep_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if parts_expr == nil || sep_expr == nil do return

	visit_expr(r, parts_expr, false, false, depth + 1)
	visit_expr(r, sep_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	parts_txt := edits_apply_range(r.src, parts_expr.pos.offset, parts_expr.end.offset, &r.edits, context.temp_allocator)
	unwrapped := unwrap_parens(parts_expr)
	if cl, is_cl := unwrapped.derived_expr.(^ast.Comp_Lit); is_cl && cl.type == nil {
		cl_txt := edits_apply_range(r.src, cl.pos.offset, cl.end.offset, &r.edits, context.temp_allocator)
		parts_txt = fmt.tprintf("[]string%s", cl_txt)
	}
	sep_txt := edits_apply_range(r.src, sep_expr.pos.offset, sep_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.join(%s, %s, %s)", pkg_id.name, alloc_txt, parts_txt, sep_txt))
		inc_rule(r.stats, "strings_join_two_value")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.join(%s, %s, %s) or_else \"\")", pkg_id.name, alloc_txt, parts_txt, sep_txt))
		inc_rule(r.stats, "strings_join")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
}

@(private = "file")
rewrite_strings_two_val_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, kind: Strings_Two_Val_Kind, two_value: bool, depth: int) {
	switch kind {
	case .None:
	case .Clone:
		rewrite_strings_clone_call(r, e, two_value, depth)
	case .Clone_From_Cstring:
		rewrite_strings_clone_from_cstring_call(r, e, two_value, depth)
	case .Concatenate:
		rewrite_strings_concatenate_call(r, e, two_value, depth)
	case .Replace_All:
		rewrite_strings_replace_all_call(r, e, two_value, depth)
	case .Join:
		rewrite_strings_join_call(r, e, two_value, depth)
	}
}

@(private = "file")
is_base64_encode_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 || len(e.args) > 4 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "encode" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || !(pkg_id.name in r.base64_aliases) || scope_has_local(&r.scopes, pkg_id.name) {
		return false
	}
	return true
}

@(private = "file")
base64_table_mode :: proc(r: ^Rewriter, table_expr: ^ast.Expr) -> (url_safe: bool, is_dynamic: bool) {
	if table_expr == nil do return false, false
	u := unwrap_parens(table_expr)
	if se, is_se := u.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
		if pkg_id, is_id := se.expr.derived_expr.(^ast.Ident); is_id && pkg_id.name in r.base64_aliases {
			switch se.field.name {
			case "ENC_URL_TABLE", "DEC_URL_TABLE":
				return true, false
			case "ENC_TABLE", "DEC_TABLE":
				return false, false
			}
		}
	}
	return false, true
}

@(private = "file")
base64_options_has_no_padding :: proc(opt_expr: ^ast.Expr) -> bool {
	if opt_expr == nil do return false
	u := unwrap_parens(opt_expr)
	cl, is_cl := u.derived_expr.(^ast.Comp_Lit)
	if !is_cl do return false
	for elem in cl.elems {
		if ise, ok := unwrap_parens(elem).derived_expr.(^ast.Implicit_Selector_Expr); ok && ise.field != nil {
			if ise.field.name == "No_Padding" do return true
		}
	}
	return false
}

@(private = "file")
rewrite_base64_encode_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) -> bool {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	data_expr: ^ast.Expr
	table_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	opt_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "data":                        data_expr = fv.value
				case "coding_table", "table":       table_expr = fv.value
				case "allocator":                   alloc_expr = fv.value
				case "options":                     opt_expr = fv.value
				}
				continue
			}
		}
		if data_expr == nil {
			data_expr = arg
		} else if table_expr == nil {
			table_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		} else if opt_expr == nil {
			opt_expr = arg
		}
	}
	if data_expr == nil do return false

	url_safe, is_dyn := base64_table_mode(r, table_expr)
	no_pad := base64_options_has_no_padding(opt_expr)
	url_padded := "false" if no_pad else "true"

	visit_expr(r, data_expr, false, false, depth + 1)
	if is_dyn && table_expr != nil {
		visit_expr(r, table_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem_alias := use_auto_import(r, .Memory)
	pkg := pkg_id.name

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_dyn {
		tbl_txt := edits_apply_range(r.src, table_expr.pos.offset, table_expr.end.offset, &r.edits, context.temp_allocator)
		if two_value {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8, url_safe: bool) -> (string, %s.Encoding_Error) {{ if url_safe {{ n := %s.base64url_encoded_len(len(src), %s); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\", .Buffer_Too_Small; written, err := %s.base64url_encode(buf, src, %s); if err != .None do return \"\", err; return transmute(string)written, .None }}; n := %s.base64_encoded_len(len(src), true); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\", .Buffer_Too_Small; written, err := %s.base64_encode(buf, src); if err != .None do return \"\", err; return transmute(string)written, .None }})(%s, %s, %s)",
				pkg, pkg, url_padded, mem_alias, pkg, url_padded, pkg, mem_alias, pkg, alloc_txt, data_txt, tbl_txt,
			))
		} else {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8, url_safe: bool) -> string {{ if url_safe {{ n := %s.base64url_encoded_len(len(src), %s); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\"; written, err := %s.base64url_encode(buf, src, %s); if err != .None do return \"\"; return transmute(string)written }}; n := %s.base64_encoded_len(len(src), true); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\"; written, err := %s.base64_encode(buf, src); if err != .None do return \"\"; return transmute(string)written }})(%s, %s, %s)",
				pkg, url_padded, mem_alias, pkg, url_padded, pkg, mem_alias, pkg, alloc_txt, data_txt, tbl_txt,
			))
		}
	} else if url_safe {
		if two_value {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8) -> (string, %s.Encoding_Error) {{ n := %s.base64url_encoded_len(len(src), %s); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\", .Buffer_Too_Small; written, err := %s.base64url_encode(buf, src, %s); if err != .None do return \"\", err; return transmute(string)written, .None }})(%s, %s)",
				pkg, pkg, url_padded, mem_alias, pkg, url_padded, alloc_txt, data_txt,
			))
		} else {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8) -> string {{ n := %s.base64url_encoded_len(len(src), %s); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\"; written, err := %s.base64url_encode(buf, src, %s); if err != .None do return \"\"; return transmute(string)written }})(%s, %s)",
				pkg, url_padded, mem_alias, pkg, url_padded, alloc_txt, data_txt,
			))
		}
	} else {
		if two_value {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8) -> (string, %s.Encoding_Error) {{ n := %s.base64_encoded_len(len(src), true); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\", .Buffer_Too_Small; written, err := %s.base64_encode(buf, src); if err != .None do return \"\", err; return transmute(string)written, .None }})(%s, %s)",
				pkg, pkg, mem_alias, pkg, alloc_txt, data_txt,
			))
		} else {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(allocator: Allocator, src: []u8) -> string {{ n := %s.base64_encoded_len(len(src), true); buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return \"\"; written, err := %s.base64_encode(buf, src); if err != .None do return \"\"; return transmute(string)written }})(%s, %s)",
				pkg, mem_alias, pkg, alloc_txt, data_txt,
			))
		}
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "base64_encode_two_value" if two_value else "base64_encode")
	return true
}

@(private = "file")
rewrite_base64_decode_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	data_expr: ^ast.Expr
	table_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	opt_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "data", "s":                    data_expr = fv.value
				case "decoding_table", "table":      table_expr = fv.value
				case "allocator":                    alloc_expr = fv.value
				case "options":                      opt_expr = fv.value
				}
				continue
			}
		}
		if data_expr == nil {
			data_expr = arg
		} else if table_expr == nil {
			table_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		} else if opt_expr == nil {
			opt_expr = arg
		}
	}
	if data_expr == nil do return false

	url_safe, is_dyn := base64_table_mode(r, table_expr)
	no_padding := base64_options_has_no_padding(opt_expr)

	visit_expr(r, data_expr, false, false, depth + 1)
	if is_dyn && table_expr != nil {
		visit_expr(r, table_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem_alias := use_auto_import(r, .Memory)
	no_pad_guard := ""
	if no_padding {
		str_alias := use_auto_import(r, .Strings)
		no_pad_guard = fmt.tprintf("if %s.index_byte(text, '=') >= 0 do return nil, .Invalid_Padding; ", str_alias)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_dyn {
		tbl_txt := edits_apply_range(r.src, table_expr.pos.offset, table_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(allocator: Allocator, text: string, url_safe: bool) -> ([]u8, %s.Encoding_Error) {{ %sif url_safe {{ n, n_err := %s.base64url_decoded_len(transmute([]u8)text); if n_err != .None do return nil, n_err; buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return nil, .Buffer_Too_Small; return %s.base64url_decode(buf, text) }}; n, n_err := %s.base64_decoded_len(transmute([]u8)text); if n_err != .None do return nil, n_err; buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return nil, .Buffer_Too_Small; return %s.base64_decode(buf, text) }})(%s, %s, %s)",
			pkg_alias, no_pad_guard, pkg_alias, mem_alias, pkg_alias, pkg_alias, mem_alias, pkg_alias, alloc_txt, data_txt, tbl_txt,
		))
	} else if url_safe {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(allocator: Allocator, text: string) -> ([]u8, %s.Encoding_Error) {{ %sn, n_err := %s.base64url_decoded_len(transmute([]u8)text); if n_err != .None do return nil, n_err; buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return nil, .Buffer_Too_Small; return %s.base64url_decode(buf, text) }})(%s, %s)",
			pkg_alias, no_pad_guard, pkg_alias, mem_alias, pkg_alias, alloc_txt, data_txt,
		))
	} else {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(allocator: Allocator, text: string) -> ([]u8, %s.Encoding_Error) {{ %sn, n_err := %s.base64_decoded_len(transmute([]u8)text); if n_err != .None do return nil, n_err; buf, ok := %s.allocator_allocate_bytes_non_zeroed(allocator, n, 1); if !ok do return nil, .Buffer_Too_Small; return %s.base64_decode(buf, text) }})(%s, %s)",
			pkg_alias, no_pad_guard, pkg_alias, mem_alias, pkg_alias, alloc_txt, data_txt,
		))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "base64_decode")
	return true
}

@(private = "file")
first_posix_alias :: proc(r: ^Rewriter) -> (alias: string, ok: bool) {
	if "posix" in r.posix_aliases do return "posix", true
	for k in r.posix_aliases {
		return k, true
	}
	return "", false
}

@(private = "file")
poll_flag_text :: proc(posix_alias, name: string) -> (text: string, ok: bool) {
	switch name {
	case "IN":    return fmt.tprintf("%s.POLLIN", posix_alias), true
	case "OUT":   return fmt.tprintf("%s.POLLOUT", posix_alias), true
	case "ERR":   return fmt.tprintf("%s.POLLERR", posix_alias), true
	case "HUP":   return fmt.tprintf("%s.POLLHUP", posix_alias), true
	case "PRI":   return "i16(0x0002)", true
	case "NVAL":  return "i16(0x0020)", true
	case "RDHUP": return "i16(0x2000)", true
	}
	return "", false
}

@(private = "file")
poll_comp_lit_to_mask :: proc(cl: ^ast.Comp_Lit, posix_alias: string) -> (mask: string, ok: bool) {
	if cl == nil || cl.type != nil do return "", false
	if len(cl.elems) == 0 do return "0", true
	b := strings.builder_make(context.temp_allocator)
	if len(cl.elems) > 1 do strings.write_byte(&b, '(')
	for elem, i in cl.elems {
		ise, is_ise := unwrap_parens(elem).derived_expr.(^ast.Implicit_Selector_Expr)
		if !is_ise || ise.field == nil do return "", false
		ft, fok := poll_flag_text(posix_alias, ise.field.name)
		if !fok do return "", false
		if i > 0 do strings.write_string(&b, " | ")
		strings.write_string(&b, ft)
	}
	if len(cl.elems) > 1 do strings.write_byte(&b, ')')
	return strings.to_string(b), true
}

@(private = "file")
rtld_flag_text :: proc(posix_alias, name: string) -> (text: string, ok: bool) {
	switch name {
	case "LAZY":   return fmt.tprintf("%s.RTLD_LAZY", posix_alias), true
	case "NOW":    return fmt.tprintf("%s.RTLD_NOW", posix_alias), true
	case "LOCAL":  return fmt.tprintf("%s.RTLD_LOCAL", posix_alias), true
	case "GLOBAL": return fmt.tprintf("%s.RTLD_GLOBAL", posix_alias), true
	}
	return "", false
}

@(private = "file")
rtld_expr_to_mask :: proc(r: ^Rewriter, expr: ^ast.Expr, posix_alias: string) -> (mask: string, ok: bool) {
	u := unwrap_parens(expr)
	if u == nil do return "", false
	#partial switch e in u.derived_expr {
	case ^ast.Comp_Lit:
		if e.type != nil do return "", false
		if len(e.elems) == 0 do return "i32(0)", true
		b := strings.builder_make(context.temp_allocator)
		if len(e.elems) > 1 do strings.write_byte(&b, '(')
		for elem, i in e.elems {
			ise, is_ise := unwrap_parens(elem).derived_expr.(^ast.Implicit_Selector_Expr)
			if !is_ise || ise.field == nil do return "", false
			ft, fok := rtld_flag_text(posix_alias, ise.field.name)
			if !fok do return "", false
			if i > 0 do strings.write_string(&b, " | ")
			strings.write_string(&b, ft)
		}
		if len(e.elems) > 1 do strings.write_byte(&b, ')')
		return strings.to_string(b), true
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pid, is_pid := e.expr.derived_expr.(^ast.Ident); is_pid && pid.name in r.posix_aliases {
				switch e.field.name {
				case "RTLD_LAZY", "RTLD_NOW", "RTLD_LOCAL", "RTLD_GLOBAL":
					return fmt.tprintf("%s.%s", posix_alias, e.field.name), true
				}
			}
		}
	case ^ast.Binary_Expr:
		if e.op.kind == .Add || e.op.kind == .Or {
			lm, lok := rtld_expr_to_mask(r, e.left, posix_alias)
			rm, rok := rtld_expr_to_mask(r, e.right, posix_alias)
			if lok && rok {
				return fmt.tprintf("(%s | %s)", lm, rm), true
			}
		}
	}
	return "", false
}

@(private = "file")
stmt_assigns_context_temp_allocator :: proc(stmt: ^ast.Stmt) -> bool {
	if stmt == nil do return false
	#partial switch s in stmt.derived_stmt {
	case ^ast.Assign_Stmt:
		for lhs in s.lhs {
			if lhs == nil do continue
			if se, is_se := unwrap_parens(lhs).derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "temp_allocator" && is_context_expr(se.expr) {
				return true
			}
		}
	case ^ast.Block_Stmt:
		for st in s.stmts {
			if stmt_assigns_context_temp_allocator(st) do return true
		}
	case ^ast.If_Stmt:
		return stmt_assigns_context_temp_allocator(s.init) ||
			stmt_assigns_context_temp_allocator(s.body) ||
			stmt_assigns_context_temp_allocator(s.else_stmt)
	case ^ast.When_Stmt:
		return stmt_assigns_context_temp_allocator(s.body) ||
			stmt_assigns_context_temp_allocator(s.else_stmt)
	case ^ast.For_Stmt:
		return stmt_assigns_context_temp_allocator(s.init) ||
			stmt_assigns_context_temp_allocator(s.post) ||
			stmt_assigns_context_temp_allocator(s.body)
	case ^ast.Range_Stmt:
		return stmt_assigns_context_temp_allocator(s.body)
	case ^ast.Switch_Stmt:
		return stmt_assigns_context_temp_allocator(s.init) ||
			stmt_assigns_context_temp_allocator(s.body)
	case ^ast.Type_Switch_Stmt:
		return stmt_assigns_context_temp_allocator(s.body)
	case ^ast.Case_Clause:
		for st in s.body {
			if stmt_assigns_context_temp_allocator(st) do return true
		}
	case ^ast.Defer_Stmt:
		return stmt_assigns_context_temp_allocator(s.stmt)
	case ^ast.Tag_Stmt:
		return stmt_assigns_context_temp_allocator(s.stmt)
	}
	return false
}

@(private = "file")
temp_allocator_expr_text :: proc(r: ^Rewriter) -> string {
	_ = use_auto_import(r, .Os)
	return "context.temp_allocator"
}

@(private = "file")
is_formula_builtin_endian_type :: proc(name: string) -> bool {
	switch name {
	case "u16le", "u32le", "u64le", "i16le", "i32le", "i64le",
	     "u16be", "u32be", "u64be", "i16be", "i32be", "i64be":
		return true
	}
	return false
}

@(private = "file")
is_formula_builtin_type_name :: proc(name: string) -> bool {
	return is_formula_builtin_endian_type(name) || is_primitive_type_name(name)
}

@(private = "file")
is_rawptr_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	u := unwrap_parens(expr)
	if u == nil do return false
	ti := infer_expr(r, u)
	if ti.type_name == "rawptr" || ti.raw_type == "rawptr" {
		return true
	}
	if call, is_call := u.derived_expr.(^ast.Call_Expr); is_call && call.expr != nil {
		if cid, is_cid := unwrap_parens(call.expr).derived_expr.(^ast.Ident); is_cid && cid.name == "rawptr" {
			return true
		}
	}
	if tc, is_tc := u.derived_expr.(^ast.Type_Cast); is_tc && tc.type != nil {
		if tid, is_tid := unwrap_parens(tc.type).derived_expr.(^ast.Ident); is_tid && tid.name == "rawptr" {
			return true
		}
	}
	return false
}

@(private = "file")
is_os_process_type :: proc(ti: Type_Info) -> bool {
	return (ti.pkg_dir == BUILTIN_OS_PKG && ti.type_name == "Process") || ti.type_name == "os.Process"
}

@(private = "file")
is_pollfd_revents_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	u := unwrap_parens(expr)
	if u == nil do return false
	if se, is_se := u.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
		if se.field.name != "revents" do return false
		base_ti := infer_expr(r, se.expr)
		if base_ti.pkg_dir == BUILTIN_LINUX_PKG || base_ti.type_name == "Poll_Fd" || strings.has_suffix(base_ti.raw_type, "Poll_Fd") {
			return false
		}
		return true
	}
	if be, is_be := u.derived_expr.(^ast.Binary_Expr); is_be && be.op.kind == .And {
		return is_pollfd_revents_expr(r, be.left) || is_pollfd_revents_expr(r, be.right)
	}
	return false
}

@(private = "file")
is_empty_comp_lit :: proc(expr: ^ast.Expr) -> bool {
	u := unwrap_parens(expr)
	if u == nil do return false
	cl, is_cl := u.derived_expr.(^ast.Comp_Lit)
	return is_cl && cl.type == nil && len(cl.elems) == 0
}

@(private = "file")
rewrite_poll_events_expr :: proc(r: ^Rewriter, expr: ^ast.Expr, posix_alias: string, depth: int) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	#partial switch e in u.derived_expr {
	case ^ast.Comp_Lit:
		if mask, ok := poll_comp_lit_to_mask(e, posix_alias); ok {
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rewriter_owned(r, strings.clone(mask)), depth)
			inc_rule(r.stats, "posix_pollfd_events_mask")
			return true
		}
	case ^ast.Ternary_If_Expr:
		visit_expr(r, e.cond, false, false, depth + 1)
		if !rewrite_poll_events_expr(r, e.x, posix_alias, depth + 1) {
			visit_expr(r, e.x, false, false, depth + 1)
		}
		if !rewrite_poll_events_expr(r, e.y, posix_alias, depth + 1) {
			visit_expr(r, e.y, false, false, depth + 1)
		}
		return true
	}
	return false
}

@(private = "file")
match_sync_guard_call :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (pkg_alias, lock_fn, unlock_fn: string, arg: ^ast.Expr, ok: bool) {
	if expr == nil do return "", "", "", nil, false
	call, is_call := unwrap_parens(expr).derived_expr.(^ast.Call_Expr)
	if !is_call || len(call.args) != 1 do return "", "", "", nil, false
	se, is_se := call.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return "", "", "", nil, false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || !(pkg_id.name in r.sync_aliases) || scope_has_local(&r.scopes, pkg_id.name) {
		return "", "", "", nil, false
	}
	switch se.field.name {
	case "guard", "mutex_guard":
		if infer_expr(r, call.args[0]).kind == .RW_Mutex {
			return pkg_id.name, "rw_mutex_lock", "rw_mutex_unlock", call.args[0], true
		}
		return pkg_id.name, "mutex_lock", "mutex_unlock", call.args[0], true
	case "rw_mutex_guard":
		return pkg_id.name, "rw_mutex_lock", "rw_mutex_unlock", call.args[0], true
	case "shared_guard", "rw_mutex_shared_guard":
		return pkg_id.name, "rw_mutex_shared_lock", "rw_mutex_shared_unlock", call.args[0], true
	}
	return "", "", "", nil, false
}

@(private = "file")
is_nil_compared_enum :: proc(ti: Type_Info) -> bool {
	if ti.kind != .Enum do return false
	return ti.type_name == "Allocator_Error" || ti.type_name == "Encoding_Error" || ti.type_name == "os.Error" || ti.type_name == "io.Error" || ti.type_name == "image.Image_Error" || ti.type_name == "socket.Socket_Error"
}

@(private = "file")
is_os_file_ptr_type :: proc(ti: Type_Info) -> bool {
	if !ti.is_ptr do return false
	return (ti.pkg_dir == BUILTIN_OS_PKG && ti.type_name == "File") || ti.type_name == "os.File"
}

@(private = "file")
rewrite_allocator_mode_variant :: proc(r: ^Rewriter, expr: ^ast.Expr, depth: int) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	if u == nil do return false
	if ise, is_ise := u.derived_expr.(^ast.Implicit_Selector_Expr); is_ise && ise.field != nil {
		if ise.field.name == "Alloc" {
			edit_replace(&r.edits, ise.field.pos.offset, ise.field.end.offset, "Allocate", depth)
			inc_rule(r.stats, "allocator_mode_variant")
			return true
		}
		if ise.field.name == "Alloc_Non_Zeroed" {
			edit_replace(&r.edits, ise.field.pos.offset, ise.field.end.offset, "Allocate_Non_Zeroed", depth)
			inc_rule(r.stats, "allocator_mode_variant")
			return true
		}
	}
	return false
}

@(private = "file")
is_definitely_int_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return true
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return is_definitely_int_expr(r, e.expr)
	case ^ast.Basic_Lit:
		return e.tok.kind == .Integer
	case ^ast.Unary_Expr:
		if e.op.kind == .Add || e.op.kind == .Sub || e.op.kind == .Xor {
			return is_definitely_int_expr(r, e.expr)
		}
		return false
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Add, .Sub, .Mul, .Quo, .Mod, .Mod_Mod, .And, .Or, .Xor, .And_Not, .Shl, .Shr:
			return is_definitely_int_expr(r, e.left) && is_definitely_int_expr(r, e.right)
		}
		return false
	case ^ast.Ternary_If_Expr:
		return is_definitely_int_expr(r, e.x) && is_definitely_int_expr(r, e.y)
	case ^ast.Ternary_When_Expr:
		return is_definitely_int_expr(r, e.x) && is_definitely_int_expr(r, e.y)
	case ^ast.Type_Cast:
		if e.type != nil {
			if id, is_id := e.type.derived_expr.(^ast.Ident); is_id && id.name == "int" {
				return true
			}
		}
		return false
	case ^ast.Call_Expr:
		if id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && !scope_has_local(&r.scopes, id.name) {
			switch id.name {
			case "int", "len", "cap", "size_of", "align_of", "offset_of":
				return true
			case "min", "max", "clamp", "abs":
				if len(e.args) == 0 do return false
				for arg in e.args {
					if !is_definitely_int_expr(r, arg) do return false
				}
				return true
			}
		}
		ti := infer_expr(r, expr)
		return !ti.is_ptr && (ti.raw_type == "int" || ti.type_name == "int")
	}
	ti := infer_expr(r, expr)
	return !ti.is_ptr && (ti.raw_type == "int" || ti.type_name == "int")
}

@(private = "file")
ensure_int_count_txt :: proc(r: ^Rewriter, expr: ^ast.Expr, txt: string) -> string {
	if expr == nil || is_definitely_int_expr(r, expr) {
		return txt
	}
	inc_rule(r.stats, "make_count_int_cast")
	return fmt.aprintf("int(%s)", txt, allocator = context.temp_allocator)
}

@(private = "file")
is_runtime_default_temp_proc_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	if se, is_se := unwrap_parens(expr).derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "default_temp_allocator_proc" {
		if pkg_id, is_id := se.expr.derived_expr.(^ast.Ident); is_id && pkg_id.name in r.runtime_aliases && !scope_has_local(&r.scopes, pkg_id.name) {
			return true
		}
	}
	return false
}

@(private = "file")
is_string_const_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	#partial switch e in u.derived_expr {
	case ^ast.Ident:
		if scope_has_local(&r.scopes, e.name) do return false
		if r.pkg != nil && e.name in r.pkg.string_consts {
			return true
		}
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(&r.scopes, pkg_id.name) {
				if target_dir, has := r.import_pkg_dirs[pkg_id.name]; has {
					if target_dir == BUILTIN_VULKAN_PKG && strings.has_suffix(e.field.name, "_NAME") {
						return true
					}
					if r.pkg != nil && r.pkg.project != nil {
						if epkg, found := r.pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if e.field.name in epkg.string_consts {
								return true
							}
						}
					}
				}
			}
		}
	}
	return false
}

@(private = "file")
cstring_indices_to_mask :: proc(idxs: []int) -> u64 {
	mask: u64 = 0
	for ci in idxs {
		if ci >= 0 && ci < 64 {
			mask |= u64(1) << u64(ci)
		}
	}
	return mask
}

@(private = "file")
lookup_call_cstring_mask :: proc(r: ^Rewriter, callee: ^ast.Expr) -> (mask: u64, is_generic: bool) {
	if callee == nil || r.pkg == nil do return 0, false
	#partial switch e in callee.derived_expr {
	case ^ast.Ident:
		if !scope_has_local(&r.scopes, e.name) {
			if idxs, ok := r.pkg.proc_cstring_params[e.name]; ok {
				return cstring_indices_to_mask(idxs), e.name in r.pkg.generic_procs
			}
		}
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(&r.scopes, pkg_id.name) {
				if target_dir, has := r.import_pkg_dirs[pkg_id.name]; has {
					if target_dir == BUILTIN_VULKAN_PKG {
						switch e.field.name {
						case "EnumerateInstanceExtensionProperties":
							return u64(1) << 0, false
						case "EnumerateDeviceExtensionProperties":
							return u64(1) << 1, false
						}
					}
					if r.pkg.project != nil {
						if epkg, found := r.pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if idxs, ok := epkg.proc_cstring_params[e.field.name]; ok {
								return cstring_indices_to_mask(idxs), e.field.name in epkg.generic_procs
							}
						}
					}
				}
			}
		}
	}
	ti := infer_expr(r, callee)
	return ti.proc_cstring_mask, ti.proc_is_generic
}

@(private = "file")
lookup_call_any_mask :: proc(r: ^Rewriter, callee: ^ast.Expr) -> u64 {
	if callee == nil || r.pkg == nil do return 0
	#partial switch e in callee.derived_expr {
	case ^ast.Ident:
		if !scope_has_local(&r.scopes, e.name) {
			if idxs, ok := r.pkg.proc_any_params[e.name]; ok {
				return cstring_indices_to_mask(idxs)
			}
		}
	case ^ast.Selector_Expr:
		if e.field != nil {
			if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(&r.scopes, pkg_id.name) {
				if target_dir, has := r.import_pkg_dirs[pkg_id.name]; has {
					if r.pkg.project != nil {
						if epkg, found := r.pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
							if idxs, ok := epkg.proc_any_params[e.field.name]; ok {
								return cstring_indices_to_mask(idxs)
							}
						}
					}
				}
			}
		}
	}
	ti := infer_expr(r, callee)
	return ti.proc_any_mask
}

@(private = "file")
infer_any_arg_type_str :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (type_str: string, ok: bool) {
	if expr == nil do return "", false
	u := unwrap_parens(expr)
	if bl, is_bl := u.derived_expr.(^ast.Basic_Lit); is_bl {
		#partial switch bl.tok.kind {
		case .Integer: return "int", true
		case .Float:   return "f64", true
		case .String:  return "string", true
		case .Rune:    return "rune", true
		}
	}
	if id, is_id := u.derived_expr.(^ast.Ident); is_id {
		if id.name == "true" || id.name == "false" {
			return "bool", true
		}
	}
	if ue, is_ue := u.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
		if inner_t, iok := infer_any_arg_type_str(r, ue.expr); iok && len(inner_t) > 0 {
			return fmt.tprintf("^%s", inner_t), true
		}
	}
	if tc, is_tc := u.derived_expr.(^ast.Type_Cast); is_tc && tc.type != nil {
		t_txt := strings.trim_space(edits_apply_range(r.src, tc.type.pos.offset, tc.type.end.offset, &r.edits, context.temp_allocator))
		if len(t_txt) > 0 {
			return t_txt, true
		}
	}
	return infer_concrete_type_str(r, u)
}

@(private = "file")
is_addressable_any_lvalue :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	#partial switch e in u.derived_expr {
	case ^ast.Deref_Expr:
		return true
	case ^ast.Selector_Expr:
		if e.expr == nil || e.field == nil do return false
		owner_ti := infer_expr(r, e.expr)
		if !owner_ti.is_ptr do return false
		// Exclude bit_field members, which cannot be addressed directly.
		if _, is_bf := symtab_lookup_bit_field_access(r.pkg, &r.scopes, owner_ti, e.field.name); is_bf {
			return false
		}
		return true
	}
	return false
}

@(private = "file")
is_already_any_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	if cl, is_cl := u.derived_expr.(^ast.Comp_Lit); is_cl && cl.type != nil {
		if id, is_id := cl.type.derived_expr.(^ast.Ident); is_id && id.name == "any" {
			return true
		}
		if se, is_se := cl.type.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "Any" {
			return true
		}
	}
	ti := infer_expr(r, u)
	return ti.raw_type == "any" || ti.type_name == "any" || ti.type_name == "Any" || ti.raw_type == "reflect.Any"
}

@(private = "file")
is_ident_word_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
}

@(private = "file")
src_mentions_ident_call :: proc(text: string, name: string) -> bool {
	if len(name) == 0 || len(text) < len(name) do return false
	i := 0
	for i + len(name) <= len(text) {
		idx := strings.index(text[i:], name)
		if idx < 0 do break
		pos := i + idx
		end_pos := pos + len(name)
		prev_ok := pos == 0 || (!is_ident_word_char(text[pos - 1]) && text[pos - 1] != '.')
		next_ok := end_pos >= len(text) || !is_ident_word_char(text[end_pos])
		if prev_ok && next_ok do return true
		i = pos + 1
	}
	return false
}

@(private = "file")
extract_local_proc_decl_name :: proc(stmt: ^ast.Stmt) -> (name: string, ok: bool) {
	if stmt == nil do return "", false
	vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
	if !is_vd || vd.is_mutable || len(vd.names) != 1 || len(vd.values) != 1 do return "", false
	nid, is_id := vd.names[0].derived_expr.(^ast.Ident)
	if !is_id || len(nid.name) == 0 do return "", false
	if _, is_pl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Proc_Lit); !is_pl do return "", false
	return nid.name, true
}

@(private = "file")
reorder_local_proc_runs :: proc(r: ^Rewriter, stmts: []^ast.Stmt, depth: int) {
	i := 0
	for i < len(stmts) {
		if _, ok := extract_local_proc_decl_name(stmts[i]); !ok {
			i += 1
			continue
		}
		j := i + 1
		for j < len(stmts) {
			if _, ok := extract_local_proc_decl_name(stmts[j]); !ok do break
			j += 1
		}
		n := j - i
		if n >= 2 {
			names := make([]string, n, context.temp_allocator)
			for k in 0..<n {
				names[k], _ = extract_local_proc_decl_name(stmts[i + k])
			}
			// dep[a * n + b] is true when proc a calls proc b (so b must precede a).
			dep := make([]bool, n * n, context.temp_allocator)
			has_forward := false
			for a in 0..<n {
				body_src := r.src[stmts[i + a].pos.offset:stmts[i + a].end.offset]
				for b in 0..<n {
					if a == b do continue
					if src_mentions_ident_call(body_src, names[b]) {
						dep[a * n + b] = true
						if b > a do has_forward = true
					}
				}
			}
			if has_forward {
				order := make([dynamic]int, 0, n, context.temp_allocator)
				placed := make([]bool, n, context.temp_allocator)
				for len(order) < n {
					picked := -1
					for a in 0..<n {
						if placed[a] do continue
						ready := true
						for b in 0..<n {
							if dep[a * n + b] && !placed[b] {
								ready = false
								break
							}
						}
						if ready {
							picked = a
							break
						}
					}
					if picked < 0 do break // cycle: abort reorder
					placed[picked] = true
					append(&order, picked)
				}
				if len(order) == n {
					texts := make([]string, n, context.temp_allocator)
					for k in 0..<n {
						st := stmts[i + k]
						texts[k] = edits_apply_range(r.src, st.pos.offset, st.end.offset, &r.edits, context.temp_allocator)
					}
					sep := r.src[stmts[i].end.offset:stmts[i + 1].pos.offset]
					span_start := stmts[i].pos.offset
					span_end := stmts[j - 1].end.offset
					edit_discard_range(&r.edits, span_start, span_end)
					b := strings.builder_make(context.temp_allocator)
					for idx_in_run, pos_idx in order {
						if pos_idx > 0 do strings.write_string(&b, sep)
						strings.write_string(&b, texts[idx_in_run])
					}
					edit_replace(&r.edits, span_start, span_end, rewriter_owned(r, strings.clone(strings.to_string(b))), depth)
					inc_rule(r.stats, "reorder_local_proc_decls")
				}
			}
		}
		i = j
	}
}

@(private = "file")
is_dot_fatal_expr :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	if isel, ok := unwrap_parens(expr).derived_expr.(^ast.Implicit_Selector_Expr); ok && isel.field != nil {
		return isel.field.name == "Fatal"
	}
	return false
}

@(private = "file")
is_already_rawptr_proc_expr :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil || is_nil_ident_expr(expr) do return true
	u := unwrap_parens(expr)
	if se, is_se := u.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "procedure" {
		owner := infer_expr(r, se.expr)
		if owner.type_name == "Allocator" || owner.type_name == "Logger" {
			return true
		}
	}
	ti := infer_expr(r, u)
	if ti.raw_type == "rawptr" || ti.type_name == "rawptr" {
		return true
	}
	return false
}

@(private = "file")
is_make_dynamic_array_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 do return false
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	if !bok || bname != "make" do return false
	if dat, is_da := e.args[0].derived_expr.(^ast.Dynamic_Array_Type); is_da && dat.elem != nil {
		return true
	}
	ti := type_from_expr(r, e.args[0])
	return ti.kind == .Dynamic_Array && len(ti.elem_type) > 0
}

@(private = "file")
is_make_slice_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 do return false
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	if !bok || bname != "make" do return false
	if at, is_arr := e.args[0].derived_expr.(^ast.Array_Type); is_arr && at.len == nil && at.tag == nil && at.elem != nil {
		return true
	}
	ti := type_from_expr(r, e.args[0])
	return ti.kind == .Slice && len(ti.elem_type) > 0
}

@(private = "file")
is_new_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 || len(e.args) > 2 do return false
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	return bok && bname == "new"
}

@(private = "file")
is_delete_key_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) != 2 do return false
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	return bok && bname == "delete_key"
}

@(private = "file")
is_filepath_join_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 || len(e.args) > 2 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "join" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	return is_id && pkg_id.name in r.filepath_aliases && !scope_has_local(&r.scopes, pkg_id.name)
}

@(private = "file")
is_filepath_clean_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 || len(e.args) > 2 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "clean" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	return is_id && pkg_id.name in r.filepath_aliases && !scope_has_local(&r.scopes, pkg_id.name)
}

@(private = "file")
is_sync_atomic_cas_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) != 3 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return false
	if se.field.name != "atomic_compare_exchange_strong" && se.field.name != "atomic_compare_exchange_weak" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	return is_id && pkg_id.name in r.sync_aliases && !scope_has_local(&r.scopes, pkg_id.name)
}

@(private = "file")
extract_map_addr_index :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (idx: ^ast.Index_Expr, map_ti: Type_Info, ok: bool) {
	if expr == nil do return nil, {}, false
	ue, is_ue := unwrap_parens(expr).derived_expr.(^ast.Unary_Expr)
	if !is_ue || ue.op.kind != .And || ue.expr == nil do return nil, {}, false
	ie, is_ie := unwrap_parens(ue.expr).derived_expr.(^ast.Index_Expr)
	if !is_ie || ie.expr == nil || ie.index == nil do return nil, {}, false
	ti := infer_expr(r, ie.expr)
	if ti.kind != .Map do return nil, {}, false
	return ie, ti, true
}

@(private = "file")
rewrite_map_index_get :: proc(r: ^Rewriter, idx: ^ast.Index_Expr, map_ti: Type_Info, depth: int) {
	if idx == nil || idx.expr == nil || idx.index == nil do return
	visit_expr(r, idx.expr, false, false, depth + 1)
	visit_expr(r, idx.index, false, false, depth + 1)
	ptr_txt := ptr_arg_text(r, idx.expr, map_ti)
	key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
	coll := use_auto_import(r, .Collections)
	edit_discard_range(&r.edits, idx.pos.offset, idx.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_get(%s, %s)", coll, ptr_txt, key_txt))
	edit_replace(&r.edits, idx.pos.offset, idx.end.offset, rep, depth)
	inc_rule(r.stats, "map_get")
}

@(private = "file")
rewrite_map_addr_index :: proc(r: ^Rewriter, full_expr: ^ast.Expr, idx: ^ast.Index_Expr, map_ti: Type_Info, two_value: bool, depth: int) {
	if full_expr == nil || idx == nil || idx.expr == nil || idx.index == nil do return
	visit_expr(r, idx.expr, false, false, depth + 1)
	visit_expr(r, idx.index, false, false, depth + 1)
	ptr_txt := ptr_arg_text(r, idx.expr, map_ti)
	key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
	coll := use_auto_import(r, .Collections)
	edit_discard_range(&r.edits, full_expr.pos.offset, full_expr.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.map_alloc_get_ptr(%s, %s)", coll, ptr_txt, key_txt))
		inc_rule(r.stats, "map_get_ptr")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.map_alloc_get_ptr(%s, %s) or_else nil)", coll, ptr_txt, key_txt))
		inc_rule(r.stats, "map_get_ptr_or_nil")
	}
	edit_replace(&r.edits, full_expr.pos.offset, full_expr.end.offset, rep, depth)
}

@(private = "file")
rewrite_delete_key_two_val :: proc(r: ^Rewriter, call: ^ast.Call_Expr, depth: int) {
	visit_expr(r, call.args[0], false, false, depth + 1)
	visit_expr(r, call.args[1], false, false, depth + 1)
	coll := use_auto_import(r, .Collections)
	callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_delete_key_kv", coll))
	edit_replace(&r.edits, call.expr.pos.offset, call.expr.end.offset, callee, depth)
	inc_rule(r.stats, "delete_key_map_kv")
}

@(private = "file")
rewrite_filepath_join_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) -> bool {
	elems_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "elems":     elems_expr = fv.value
				}
				continue
			}
		}
		if elems_expr == nil {
			elems_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if elems_expr == nil do return false

	visit_expr(r, elems_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	parts_txt := edits_apply_range(r.src, elems_expr.pos.offset, elems_expr.end.offset, &r.edits, context.temp_allocator)
	unwrapped := unwrap_parens(elems_expr)
	if cl, is_cl := unwrapped.derived_expr.(^ast.Comp_Lit); is_cl && cl.type == nil {
		cl_txt := edits_apply_range(r.src, cl.pos.offset, cl.end.offset, &r.edits, context.temp_allocator)
		parts_txt = fmt.tprintf("[]string%s", cl_txt)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	str_alias := use_auto_import(r, .Strings)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.join(%s, %s, \"/\")", str_alias, alloc_txt, parts_txt))
		inc_rule(r.stats, "filepath_join_two_value")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.join(%s, %s, \"/\") or_else \"\")", str_alias, alloc_txt, parts_txt))
		inc_rule(r.stats, "filepath_join")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_filepath_clean_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) -> bool {
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se do return false
	pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident)
	if !is_pkg do return false

	path_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "path", "p": path_expr = fv.value
				}
				continue
			}
		}
		if path_expr == nil {
			path_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if path_expr == nil do return false

	visit_expr(r, path_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	path_txt := edits_apply_range(r.src, path_expr.pos.offset, path_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(_p: string, _a: Allocator) -> (string, %s.Allocator_Error) {{ _buf := %s.allocator_make_slice(_a, u8, len(_p) + 64); _ar := %s.arena_make(_buf); _s, _ok := %s.normalize(&_ar, _p); if !_ok do return \"\", .Out_Of_Memory; return _s, .None }})(%s, %s)",
			mem, mem, mem, pkg_id.name, path_txt, alloc_txt,
		))
		inc_rule(r.stats, "filepath_clean_two_value")
	} else {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(_p: string, _a: Allocator) -> string {{ _buf := %s.allocator_make_slice(_a, u8, len(_p) + 64); _ar := %s.arena_make(_buf); _s, _ok := %s.normalize(&_ar, _p); return _ok ? _s : _p }})(%s, %s)",
			mem, mem, pkg_id.name, path_txt, alloc_txt,
		))
		inc_rule(r.stats, "filepath_clean")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
is_slice_clone_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) < 1 || len(e.args) > 3 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "clone" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || !(pkg_id.name in r.slice_aliases) || scope_has_local(&r.scopes, pkg_id.name) {
		return false
	}
	return true
}

@(private = "file")
rewrite_slice_clone_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) -> (src_expr: ^ast.Expr) {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	pkg_id := se.expr.derived_expr.(^ast.Ident)

	slice_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "a", "s", "slice", "source": slice_expr = fv.value
				case "loc": // drop Odin caller location arg
				}
				continue
			}
		}
		if slice_expr == nil {
			slice_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if slice_expr == nil do return nil

	visit_expr(r, slice_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	slice_txt := edits_apply_range(r.src, slice_expr.pos.offset, slice_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	fn_name := "clone" if two_value else "clone_or_nil"
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s)", pkg_id.name, fn_name, alloc_txt, slice_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	if two_value {
		inc_rule(r.stats, "slice_clone_two_value")
	} else {
		inc_rule(r.stats, "slice_clone_or_nil")
	}
	return slice_expr
}

@(private = "file")
rewrite_slice_clone_to_dynamic_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	slice_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "a", "s", "slice", "source": slice_expr = fv.value
				case "loc": // drop Odin caller location arg
				}
				continue
			}
		}
		if slice_expr == nil {
			slice_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if slice_expr == nil do return false

	src_ti := infer_expr(r, slice_expr)
	elem_txt := strings.trim_space(src_ti.elem_type)
	if len(elem_txt) == 0 && src_ti.kind == .String {
		elem_txt = "u8"
	}
	if len(elem_txt) == 0 do return false

	visit_expr(r, slice_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	slice_txt := edits_apply_range(r.src, slice_expr.pos.offset, slice_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	coll := use_auto_import(r, .Collections)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_a: Allocator, _s: []%s) -> %s.Array(%s) {{ _out := %s.array_alloc_make(_a, %s, len(_s)); _ = %s.array_alloc_append_slice(&_out, _s); return _out }})(%s, %s)",
		elem_txt, coll, elem_txt, coll, elem_txt, coll, alloc_txt, slice_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "slice_clone_to_dynamic")
	return true
}

@(private = "file")
rewrite_json_object_index :: proc(r: ^Rewriter, idx: ^ast.Index_Expr, obj_ti: Type_Info, two_value: bool, depth: int) {
	if idx == nil || idx.expr == nil || idx.index == nil do return
	visit_expr(r, idx.expr, false, false, depth + 1)
	visit_expr(r, idx.index, false, false, depth + 1)
	ptr_txt := ptr_arg_text(r, idx.expr, obj_ti)
	key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
	json_alias := use_auto_import(r, .Json)
	edit_discard_range(&r.edits, idx.pos.offset, idx.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.object_get(%s, %s)", json_alias, ptr_txt, key_txt))
		inc_rule(r.stats, "json_object_get")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.object_get(%s, %s) or_else nil)", json_alias, ptr_txt, key_txt))
		inc_rule(r.stats, "json_object_get_or_nil")
	}
	edit_replace(&r.edits, idx.pos.offset, idx.end.offset, rep, depth)
}

// Returns true when repeating `expr` across swizzle components cannot duplicate side effects.
@(private = "file")
is_pure_swizzle_base :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		return true
	case ^ast.Paren_Expr:
		return is_pure_swizzle_base(e.expr)
	case ^ast.Deref_Expr:
		return is_pure_swizzle_base(e.expr)
	case ^ast.Selector_Expr:
		return is_pure_swizzle_base(e.expr)
	case ^ast.Index_Expr:
		if !is_pure_swizzle_base(e.expr) || e.index == nil do return false
		#partial switch _ in e.index.derived_expr {
		case ^ast.Ident, ^ast.Basic_Lit:
			return true
		}
	}
	return false
}

@(private = "file")
swizzle_elem_type_str :: proc(r: ^Rewriter, elem_type: string) -> string {
	trimmed := strings.trim_space(elem_type)
	if trimmed == "f16" {
		math_alias := use_auto_import(r, .Math)
		return fmt.tprintf("%s.Float16", math_alias)
	}
	return trimmed
}

@(private = "file")
extract_builtin_callee_name :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (name: string, is_explicit: bool, ok: bool) {
	if expr == nil do return "", false, false
	if id, is_id := expr.derived_expr.(^ast.Ident); is_id {
		if !is_builtin_unshadowed(r, id.name) do return "", false, false
		return id.name, false, true
	}
	if se, is_se := expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
		if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && pkg_id.name in r.builtin_aliases && !scope_has_local(&r.scopes, pkg_id.name) {
			return se.field.name, true, true
		}
	}
	return "", false, false
}

@(private = "file")
is_dot_none_expr :: proc(expr: ^ast.Expr) -> bool {
	cur := unwrap_parens(expr)
	if cur == nil do return false
	if ise, ok := cur.derived_expr.(^ast.Implicit_Selector_Expr); ok && ise.field != nil {
		return ise.field.name == "None"
	}
	return false
}

@(private = "file")
is_dot_ok_expr :: proc(expr: ^ast.Expr) -> bool {
	cur := unwrap_parens(expr)
	if cur == nil do return false
	if ise, ok := cur.derived_expr.(^ast.Implicit_Selector_Expr); ok && ise.field != nil {
		return ise.field.name == "OK"
	}
	return false
}

@(private = "file")
is_posix_pipe_call :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	cur := unwrap_parens(expr)
	if cur == nil do return false
	call, is_call := cur.derived_expr.(^ast.Call_Expr)
	if !is_call do return false
	se, is_se := call.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || (se.field.name != "pipe" && se.field.name != "kill") do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || scope_has_local(&r.scopes, pkg_id.name) do return false
	return pkg_id.name in r.posix_aliases
}

@(private = "file")
is_os_temp_dir_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr) -> bool {
	if e == nil || len(e.args) > 1 do return false
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "temp_dir" do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || scope_has_local(&r.scopes, pkg_id.name) do return false
	return pkg_id.name in r.os_aliases
}

@(private = "file")
rewrite_os_temp_dir_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, two_value: bool, depth: int) -> bool {
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id do return false
	for arg in e.args {
		visit_expr(r, arg, false, false, depth + 1)
	}
	alloc_txt := "context.allocator"
	if len(e.args) == 1 {
		alloc_expr := e.args[0]
		if fv, is_fv := alloc_expr.derived_expr.(^ast.Field_Value); is_fv && fv.value != nil {
			alloc_expr = fv.value
		}
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.temp_directory(%s)", pkg_id.name, alloc_txt))
		inc_rule(r.stats, "os_temp_dir_to_temp_directory")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(proc(_a: Allocator) -> string {{ _d, _ := %s.temp_directory(_a); return _d }})(%s)", pkg_id.name, alloc_txt))
		inc_rule(r.stats, "os_temp_dir_to_temp_directory")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
lookup_optional_ok_first_type :: proc(r: ^Rewriter, call: ^ast.Call_Expr) -> (type_str: string, first_ti: Type_Info, ok: bool) {
	if call == nil || call.expr == nil || r.pkg == nil do return "", {}, false
	rets: []Type_Info
	pkg_prefix := ""
	if id, is_id := call.expr.derived_expr.(^ast.Ident); is_id && !scope_has_local(&r.scopes, id.name) {
		if id.name not_in r.pkg.optional_ok_procs do return "", {}, false
		rets = r.pkg.proc_returns[id.name]
	} else if se, is_se := call.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
		pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident)
		if !is_pkg || scope_has_local(&r.scopes, pkg_id.name) do return "", {}, false
		target_dir := r.import_pkg_dirs[pkg_id.name]
		if len(target_dir) == 0 || r.pkg.project == nil do return "", {}, false
		epkg, found := r.pkg.project.packages_by_dir[target_dir]
		if !found || epkg == nil || se.field.name not_in epkg.optional_ok_procs do return "", {}, false
		rets = epkg.proc_returns[se.field.name]
		pkg_prefix = pkg_id.name
	} else {
		return "", {}, false
	}
	if len(rets) != 2 do return "", {}, false
	fti := symtab_resolve_alias(r.pkg, rets[0], &r.scopes)
	if target, tok := normalize_auto_cast_type(r, fti); tok && len(target.type_str) > 0 {
		ts := target.type_str
		if len(pkg_prefix) > 0 && len(fti.pkg_dir) > 0 && !strings.contains_any(ts, ".[*^(") && !is_odin_builtin_type_name(ts) {
			ts = fmt.tprintf("%s.%s", pkg_prefix, ts)
		}
		return ts, fti, true
	}
	return "", {}, false
}

@(private = "file")
is_odin_builtin_type_name :: proc(name: string) -> bool {
	switch name {
	case "bool", "b8", "b16", "b32", "b64",
	     "i8", "i16", "i32", "i64", "i128", "int",
	     "u8", "u16", "u32", "u64", "u128", "uint", "uintptr", "byte",
	     "f16", "f32", "f64", "rune", "string", "cstring", "rawptr", "any", "typeid",
	     "Allocator", "Logger", "Context", "Source_Place":
		return true
	}
	return false
}

@(private = "file")
visit_optional_ok_call_unwrapped :: proc(r: ^Rewriter, call: ^ast.Call_Expr, depth: int) {
	visit_expr(r, call.expr, false, false, depth + 1)
	for arg in call.args {
		visit_expr(r, arg, false, false, depth + 1)
	}
}

@(private = "file")
is_nil_ident_expr :: proc(expr: ^ast.Expr) -> bool {
	cur := unwrap_parens(expr)
	if cur == nil do return false
	if id, ok := cur.derived_expr.(^ast.Ident); ok {
		return id.name == "nil"
	}
	return false
}

@(private = "file")
is_cmp_binary_op :: proc(k: tokenizer.Token_Kind) -> bool {
	#partial switch k {
	case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq:
		return true
	}
	return false
}

@(private = "file")
visit_stmt :: proc(r: ^Rewriter, stmt: ^ast.Stmt, is_top_level: bool, depth: int, in_control_header := false, in_single_stmt := false) {
	if stmt == nil do return

	#partial switch s in stmt.derived_stmt {
	case ^ast.Package_Decl:
		rewrite_package_decl(r, s)

	case ^ast.Import_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		rewrite_import_decl(r, s, depth + 1)

	case ^ast.Foreign_Import_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		fstart := s.foreign_tok.pos.offset
		if s.name != nil && len(s.name.name) > 0 {
			rep := rewriter_owned(r, fmt.aprintf("%s :: #foreign", s.name.name))
			edit_replace(&r.edits, fstart, s.name.end.offset, rep, depth + 1)
		} else {
			iend := s.import_tok.pos.offset + len(s.import_tok.text)
			edit_replace(&r.edits, fstart, iend, "#foreign", depth + 1)
		}
		for fp in s.fullpaths {
			visit_expr(r, fp, false, false, depth + 1)
		}

	case ^ast.Foreign_Block_Decl:
		rewrite_attributes(r, s.attributes[:], depth + 1)
		edit_replace(&r.edits, s.tok.pos.offset, s.tok.pos.offset + len(s.tok.text), "#foreign", depth + 1)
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
		if deferred_info, has_def := extract_deferred_proc_attr(s, is_top_level); has_def {
			visit_value_decl(r, s, is_top_level, in_control_header, depth)
			lower_deferred_proc_decl(r, s, deferred_info, depth)
		} else {
			rewrite_attributes(r, s.attributes[:], depth + 1)
			visit_value_decl(r, s, is_top_level, in_control_header, depth)
		}

	case ^ast.Expr_Stmt:
		visit_expr(r, s.expr, false, in_control_header, depth + 1, true)

	case ^ast.Tag_Stmt:
		// Formula skips unknown statement directives transparently, except #bounds_check / #no_bounds_check / #partial / #reverse.
		visit_stmt(r, s.stmt, is_top_level, depth + 1, in_control_header, in_single_stmt)

	case ^ast.Assign_Stmt:
		// Lower `context.<field> = <rhs>` -> `_ctx_N := context; _ctx_N.<field> = <rhs>; context = _ctx_N`
		// because Formula forbids direct assignment to fields of `context`.
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if se, is_se := s.lhs[0].derived_expr.(^ast.Selector_Expr); is_se && is_context_expr(se.expr) && se.field != nil {
				if se.field.name == "random_generator" && !in_control_header {
					visit_expr(r, s.rhs[0], false, false, depth + 1)
					rhs_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
					rep: string
					if r.proc_has_rng_local {
						rep = rewriter_owned(r, fmt.aprintf("_odin2fm_rng = %s", rhs_txt))
					} else {
						r.proc_has_rng_local = true
						rep = rewriter_owned(r, fmt.aprintf("_odin2fm_rng := %s", rhs_txt))
					}
					edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
					inc_rule(r.stats, "context_random_generator_local")
					return
				}
				if in_control_header {
					record_flag(r.stats, r.filename, s.pos, "context_field_assign_in_header", r.src[s.pos.offset:min(s.end.offset, s.pos.offset + 48)])
				} else {
					visit_expr(r, s.lhs[0], false, false, depth + 1)
					visit_expr(r, s.rhs[0], false, false, depth + 1)
					field_txt := edits_apply_range(r.src, se.field.pos.offset, se.field.end.offset, &r.edits, context.temp_allocator)
					rhs_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
					ctx_var := fmt.tprintf("_ctx_%d", r.ctx_assign_counter)
					r.ctx_assign_counter += 1
					edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
					rep: string
					if in_single_stmt {
						rep = rewriter_owned(r, fmt.aprintf("{{ %s := context; %s.%s = %s; context = %s }}", ctx_var, ctx_var, field_txt, rhs_txt, ctx_var))
					} else {
						rep = rewriter_owned(r, fmt.aprintf("%s := context; %s.%s = %s; context = %s", ctx_var, ctx_var, field_txt, rhs_txt, ctx_var))
					}
					edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
					inc_rule(r.stats, "context_field_assign")
					return
				}
			}
		}
		// Lower `<core_image>.pixels = make([dynamic]u8, n[, alloc])` -> `<core_image>.pixels = memory.allocator_make_slice(alloc, u8, n)`
		// because Formula's `image.Image.pixels` is `[]u8` rather than `[dynamic]u8`.
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if se, is_se := s.lhs[0].derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "pixels" {
				base_ti := infer_expr(r, se.expr)
				if base_ti.pkg_dir == BUILTIN_IMAGE_PKG && base_ti.type_name == "Image" {
					if ce, is_ce := unwrap_parens(s.rhs[0]).derived_expr.(^ast.Call_Expr); is_ce && len(ce.args) >= 2 && len(ce.args) <= 3 {
						if cid, is_cid := ce.expr.derived_expr.(^ast.Ident); is_cid && cid.name == "make" {
							if _, is_da := ce.args[0].derived_expr.(^ast.Dynamic_Array_Type); is_da {
								visit_expr(r, se.expr, false, false, depth + 1)
								visit_expr(r, ce.args[1], false, false, depth + 1)
								alloc_txt := "context.allocator"
								if len(ce.args) == 3 {
									alloc_expr := ce.args[2]
									if fv, is_fv := alloc_expr.derived_expr.(^ast.Field_Value); is_fv {
										alloc_expr = fv.value
									}
									visit_expr(r, alloc_expr, false, false, depth + 1)
									alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
								}
								len_txt := edits_apply_range(r.src, ce.args[1].pos.offset, ce.args[1].end.offset, &r.edits, context.temp_allocator)
								mem := use_auto_import(r, .Memory)
								edit_discard_range(&r.edits, s.rhs[0].pos.offset, s.rhs[0].end.offset)
								rep := rewriter_owned(r, fmt.aprintf("%s.allocator_make_slice(%s, u8, %s)", mem, alloc_txt, len_txt))
								edit_replace(&r.edits, s.rhs[0].pos.offset, s.rhs[0].end.offset, rep, depth)
								inc_rule(r.stats, "image_pixels_make_slice")
								return
							}
						}
					}
				}
			}
		}
		// Lower multi-component vector/array swizzle assignments (e.g. `sum.rgb = {r, g, b}` or `dst.rgb = expr`).
		if len(s.lhs) == 1 && len(s.rhs) == 1 {
			if se, is_se := s.lhs[0].derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && is_pure_swizzle_base(se.expr) {
				base_ti := infer_expr(r, se.expr)
				if base_ti.kind == .Fixed_Array {
					if indices, sw_len, is_sw := parse_multi_swizzle(se.field.name, base_ti.fixed_len); is_sw {
						rhs_unwrapped := unwrap_parens(s.rhs[0])
						if cl, is_cl := rhs_unwrapped.derived_expr.(^ast.Comp_Lit); is_cl && s.op.kind == .Eq && len(cl.elems) == sw_len {
							all_positional := true
							for elem in cl.elems {
								if _, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
									all_positional = false
									break
								}
							}
							if all_positional {
								visit_expr(r, se.expr, false, false, depth + 1)
								for elem in cl.elems {
									visit_expr(r, elem, false, false, depth + 1)
								}
								base_txt := postfix_base_text(r, se.expr)
								b := strings.builder_make(context.temp_allocator)
								for i in 0..<sw_len {
									if i > 0 do strings.write_string(&b, ", ")
									fmt.sbprintf(&b, "%s[%d]", base_txt, indices[i])
								}
								strings.write_string(&b, " = ")
								for elem, i in cl.elems {
									if i > 0 do strings.write_string(&b, ", ")
									etxt := edits_apply_range(r.src, elem.pos.offset, elem.end.offset, &r.edits, context.temp_allocator)
									strings.write_string(&b, etxt)
								}
								edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
								rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
								edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
								inc_rule(r.stats, "swizzle_assign_comp_lit")
								return
							}
						}
						if !in_control_header && (s.op.kind == .Eq || s.op.kind == .Add_Eq || s.op.kind == .Sub_Eq || s.op.kind == .Mul_Eq || s.op.kind == .Quo_Eq) {
							visit_expr(r, se.expr, false, false, depth + 1)
							visit_expr(r, s.rhs[0], false, false, depth + 1)
							base_txt := postfix_base_text(r, se.expr)
							rhs_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
							sw_var := fmt.tprintf("_sw_%d", r.swizzle_assign_counter)
							r.swizzle_assign_counter += 1
							b := strings.builder_make(context.temp_allocator)
							if in_single_stmt do strings.write_string(&b, "{ ")
							fmt.sbprintf(&b, "%s := %s; ", sw_var, rhs_txt)
							if s.op.kind == .Eq {
								for i in 0..<sw_len {
									if i > 0 do strings.write_string(&b, ", ")
									fmt.sbprintf(&b, "%s[%d]", base_txt, indices[i])
								}
								strings.write_string(&b, " = ")
								for i in 0..<sw_len {
									if i > 0 do strings.write_string(&b, ", ")
									fmt.sbprintf(&b, "%s[%d]", sw_var, i)
								}
							} else {
								for i in 0..<sw_len {
									if i > 0 do strings.write_string(&b, "; ")
									fmt.sbprintf(&b, "%s[%d] %s %s[%d]", base_txt, indices[i], s.op.text, sw_var, i)
								}
							}
							if in_single_stmt do strings.write_string(&b, " }")
							edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
							rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
							edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
							inc_rule(r.stats, "swizzle_assign_expr")
							return
						}
					}
				}
			}
		}
		// Handle `m[k] = v` -> `collections.map_alloc_set(&m, k, v)` when `m` is a tracked Map.
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if idx, is_idx := s.lhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := infer_expr(r, idx.expr)
				if ti.kind == .Map {
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, idx.index, false, false, depth + 1)
					if ac, is_ac := unwrap_auto_cast(s.rhs[0]); is_ac {
						_, val_ti := symtab_map_kv_types(r.pkg, ti)
						if target, tok := normalize_auto_cast_type(r, val_ti); tok {
							rewrite_auto_cast_with_target(r, ac, target, depth + 1)
						} else {
							visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
						}
					} else {
						visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					}
					ptr_txt := ptr_arg_text(r, idx.expr, ti)
					key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
					val_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
					coll := use_auto_import(r, .Collections)
					edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_set(%s, %s, %s)", coll, ptr_txt, key_txt, val_txt))
					edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
					inc_rule(r.stats, "map_set")
					return
				}
				if ti.kind == .Json_Object {
					// Avoid rewriting an LHS `obj[k] = v` into an rvalue `object_get` call.
					record_flag(r.stats, r.filename, s.pos, "json_object_assign", r.src[s.pos.offset:min(s.end.offset, s.pos.offset + 48)])
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, idx.index, false, false, depth + 1)
					visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					return
				}
			}
		}
		// Lower `sigset[0] = expr` on `linux.Sig_Set` (Formula defines `Sig_Set :: distinct u64`).
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if idx, is_idx := s.lhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := infer_expr(r, idx.expr)
				if ti.pkg_dir == BUILTIN_LINUX_PKG && ti.type_name == "Sig_Set" {
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					base_txt := edits_apply_range(r.src, idx.expr.pos.offset, idx.expr.end.offset, &r.edits, context.temp_allocator)
					rhs_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
					lin := use_auto_import(r, .Linux)
					edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s = %s.Sig_Set(%s)", base_txt, lin, rhs_txt))
					edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
					inc_rule(r.stats, "linux_sig_set_assign")
					return
				}
			}
		}
		// Lower compound assignment on map index (`m[k] += v`) into get-or-zero + set.
		if s.op.kind != .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if idx, is_idx := s.lhs[0].derived_expr.(^ast.Index_Expr); is_idx {
				ti := infer_expr(r, idx.expr)
				if ti.kind == .Map {
					bin_op := ""
					#partial switch s.op.kind {
					case .Add_Eq: bin_op = "+"
					case .Sub_Eq: bin_op = "-"
					case .Mul_Eq: bin_op = "*"
					case .Quo_Eq: bin_op = "/"
					case .Mod_Eq: bin_op = "%"
					case .And_Eq: bin_op = "&"
					case .Or_Eq:  bin_op = "|"
					case .Xor_Eq: bin_op = "~"
					}
					if len(bin_op) > 0 && !in_control_header {
						visit_expr(r, idx.expr, false, false, depth + 1)
						visit_expr(r, idx.index, false, false, depth + 1)
						visit_expr(r, s.rhs[0], false, false, depth + 1)
						ptr_txt := ptr_arg_text(r, idx.expr, ti)
						key_txt := edits_apply_range(r.src, idx.index.pos.offset, idx.index.end.offset, &r.edits, context.temp_allocator)
						rhs_txt := edits_apply_range(r.src, s.rhs[0].pos.offset, s.rhs[0].end.offset, &r.edits, context.temp_allocator)
						coll := use_auto_import(r, .Collections)
						kvar := fmt.tprintf("_mk_%d", r.map_compound_counter)
						r.map_compound_counter += 1
						edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
						rep: string
						if in_single_stmt {
							rep = rewriter_owned(r, fmt.aprintf("{{ %s := (%s); _ = %s.map_alloc_set(%s, %s, %s.map_alloc_get_or_zero(%s, %s) %s (%s)) }}",
								kvar, key_txt, coll, ptr_txt, kvar, coll, ptr_txt, kvar, bin_op, rhs_txt))
						} else {
							rep = rewriter_owned(r, fmt.aprintf("%s := (%s); _ = %s.map_alloc_set(%s, %s, %s.map_alloc_get_or_zero(%s, %s) %s (%s))",
								kvar, key_txt, coll, ptr_txt, kvar, coll, ptr_txt, kvar, bin_op, rhs_txt))
						}
						edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
						inc_rule(r.stats, "map_compound_assign")
						return
					}
				}
				if ti.kind == .Map || ti.kind == .Json_Object {
					record_flag(r.stats, r.filename, s.pos, "map_compound_assign", r.src[s.pos.offset:min(s.end.offset, s.pos.offset + 48)])
					visit_expr(r, idx.expr, false, false, depth + 1)
					visit_expr(r, idx.index, false, false, depth + 1)
					for e in s.rhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					return
				}
			}
		}
		// Lower bit-field writes (`s.pinned = true`, `c.kind = .string`, `s.flags |= STR_NUMBER`).
		if try_rewrite_bit_field_assign(r, s, in_control_header, depth) {
			return
		}
		// Handle `p.handle = expr` and `p.pid = expr` on `os.Process`
		// (Formula's `os.Process.handle` is `rawptr`, `pid` is `i32`; Odin's are `uintptr` and `int`).
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if se, is_se := s.lhs[0].derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
				if se.field.name == "handle" && is_os_process_type(infer_expr(r, se.expr)) {
					visit_expr(r, se.expr, false, in_control_header, depth + 1)
					visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					edit_open(&r.edits, s.rhs[0].pos.offset, "rawptr(uintptr(", depth)
					edit_close(&r.edits, s.rhs[0].end.offset, "))", depth)
					inc_rule(r.stats, "os_process_handle_write")
					return
				}
				if se.field.name == "pid" && is_os_process_type(infer_expr(r, se.expr)) {
					visit_expr(r, se.expr, false, in_control_header, depth + 1)
					visit_expr(r, s.rhs[0], false, in_control_header, depth + 1)
					edit_open(&r.edits, s.rhs[0].pos.offset, "i32(", depth)
					edit_close(&r.edits, s.rhs[0].end.offset, ")", depth)
					inc_rule(r.stats, "os_process_pid_cast")
					return
				}
			}
		}
		// Handle `_ = sync.atomic_compare_exchange_strong(...)` -> `_, _ = ...` (Formula returns 2 values).
		if s.op.kind == .Eq && len(s.lhs) == 1 && len(s.rhs) == 1 {
			if id, is_id := s.lhs[0].derived_expr.(^ast.Ident); is_id && id.name == "_" {
				if call, is_call := unwrap_parens(s.rhs[0]).derived_expr.(^ast.Call_Expr); is_call && is_sync_atomic_cas_call(r, call) {
					edit_replace(&r.edits, id.pos.offset, id.end.offset, "_, _", depth)
					for arg in call.args do visit_expr(r, arg, false, false, depth + 1)
					inc_rule(r.stats, "sync_atomic_cas_discard")
					return
				}
			}
		}
		// Handle `v, ok = m[k]` -> `v, ok = collections.map_alloc_get(&m, k)` when `m` is a tracked Map.
		if s.op.kind == .Eq && len(s.lhs) == 2 && len(s.rhs) == 1 {
			if idx, map_ti, is_ptr_idx := extract_map_addr_index(r, s.rhs[0]); is_ptr_idx {
				for e in s.lhs {
					visit_expr(r, e, false, in_control_header, depth + 1)
				}
				rewrite_map_addr_index(r, s.rhs[0], idx, map_ti, true, depth)
				return
			}
			if idx, is_idx := unwrap_parens(s.rhs[0]).derived_expr.(^ast.Index_Expr); is_idx {
				ti := infer_expr(r, idx.expr)
				if ti.kind == .Map {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					rewrite_map_index_get(r, idx, ti, depth)
					return
				}
				if ti.kind == .Json_Object {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					rewrite_json_object_index(r, idx, ti, true, depth)
					return
				}
			}
			// Handle 2-value `res, err = strings.{clone,concatenate,replace_all}(...)`, `slice.clone(...)`,
			// `delete_key(&m, k)`, `new(T, alloc)`, `make([]T, n, alloc)`, `filepath.join(...)`, and `sync.atomic_compare_exchange_*`.
			if call, is_call := s.rhs[0].derived_expr.(^ast.Call_Expr); is_call {
				if sk := classify_strings_two_val_call(r, call); sk != .None {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					rewrite_strings_two_val_call(r, call, sk, true, depth + 1)
					return
				}
				if is_slice_clone_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					rewrite_slice_clone_call(r, call, true, depth + 1)
					return
				}
				if is_delete_key_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					rewrite_delete_key_two_val(r, call, depth + 1)
					return
				}
				if is_new_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = rewrite_new_call(r, call, depth + 1, true)
					if id1, ok1 := s.lhs[1].derived_expr.(^ast.Ident); ok1 {
						scope_update_if_unknown(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
					}
					return
				}
				if is_make_dynamic_array_call(r, call) || is_make_slice_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = try_rewrite_make_call(r, call, depth + 1, true)
					if id1, ok1 := s.lhs[1].derived_expr.(^ast.Ident); ok1 {
						scope_update_if_unknown(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
					}
					return
				}
				if is_filepath_join_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = rewrite_filepath_join_call(r, call, true, depth + 1)
					if id1, ok1 := s.lhs[1].derived_expr.(^ast.Ident); ok1 {
						scope_update_if_unknown(&r.scopes, id1.name, Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"})
					}
					return
				}
				if is_filepath_clean_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = rewrite_filepath_clean_call(r, call, true, depth + 1)
					if id1, ok1 := s.lhs[1].derived_expr.(^ast.Ident); ok1 {
						scope_update_if_unknown(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
					}
					return
				}
				if is_os_temp_dir_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = rewrite_os_temp_dir_call(r, call, true, depth + 1)
					if id1, ok1 := s.lhs[1].derived_expr.(^ast.Ident); ok1 {
						scope_update_if_unknown(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"})
					}
					return
				}
				if is_base64_encode_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					_ = rewrite_base64_encode_call(r, call, true, depth + 1)
					return
				}
				if is_sync_atomic_cas_call(r, call) {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					for arg in call.args {
						visit_expr(r, arg, false, false, depth + 1)
					}
					return
				}
				if _, _, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
					for e in s.lhs {
						visit_expr(r, e, false, in_control_header, depth + 1)
					}
					visit_optional_ok_call_unwrapped(r, call, depth + 1)
					return
				}
			}
		}
		for e in s.lhs {
			visit_expr(r, e, false, in_control_header, depth + 1)
		}
		for e, idx in s.rhs {
			if s.op.kind == .Eq && len(s.lhs) == len(s.rhs) {
				lhs_ti := infer_expr(r, s.lhs[idx])
				if ac, is_ac := unwrap_auto_cast(e); is_ac {
					if target, tok := normalize_auto_cast_type(r, lhs_ti); tok {
						rewrite_auto_cast_with_target(r, ac, target, depth + 1)
						continue
					}
				}
				if (lhs_ti.type_name == "cstring" || lhs_ti.raw_type == "cstring") && is_string_const_expr(r, e) {
					visit_expr(r, e, false, in_control_header, depth + 1)
					edit_open(&r.edits, e.pos.offset, "cstring(raw_data(", depth + 1)
					edit_close(&r.edits, e.end.offset, "))", depth + 1)
					inc_rule(r.stats, "cstring_const_assign_cast")
					continue
				}
			}
			visit_expr(r, e, false, in_control_header, depth + 1)
		}
		if s.op.kind == .Eq && len(s.lhs) > 1 && len(s.rhs) == 1 {
			rets := symtab_infer_multi_rhs(r.pkg, &r.scopes, r.src, s.rhs[0], &r.file_globals, &r.import_pkg_dirs)
			for lhs_expr, i in s.lhs {
				if i >= len(rets) || !type_info_is_known(rets[i]) do continue
				if id, ok := lhs_expr.derived_expr.(^ast.Ident); ok {
					scope_update_if_unknown(&r.scopes, id.name, rets[i])
				}
			}
		}

	case ^ast.Block_Stmt:
		if s.label != nil {
			// Formula only supports labels on `for` and `switch`, not bare blocks.
			// Lower `label: { ... }` to `label: for _ in 0 ..< 1 { ... }` so `break label` works cleanly.
			edit_open(&r.edits, s.open.offset, "for _ in 0 ..< 1 ", depth)
			inc_rule(r.stats, "labeled_block_to_for")
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		// Pre-register local procs whose names shadow Formula built-in types (e.g. `byte :: proc(...)`).
		for child in s.stmts {
			if vd, is_vd := child.derived_stmt.(^ast.Value_Decl); is_vd && !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 {
				if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && is_formula_builtin_type_name(nid.name) {
					if _, is_pl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Proc_Lit); is_pl {
						scope_set_renamed_proc(&r.scopes, nid.name, rewriter_owned(r, fmt.aprintf("_fn_%s", nid.name)))
					}
				}
			}
		}
		// Lower `testing.expect_assert_message(t, expected)` by running the remainder of the test block
		// in a forked child on Linux and asserting that it traps (Formula has no `context.assertion_failure_proc`).
		assert_idx := -1
		assert_pkg := ""
		assert_call: ^ast.Call_Expr
		if !s.uses_do {
			for child, idx in s.stmts {
				if es, is_es := child.derived_stmt.(^ast.Expr_Stmt); is_es && es.expr != nil {
					if ce, is_ce := es.expr.derived_expr.(^ast.Call_Expr); is_ce && len(ce.args) == 2 {
						if se, is_se := ce.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "expect_assert_message" {
							if pid, is_pid := se.expr.derived_expr.(^ast.Ident); is_pid && pid.name in r.testing_aliases && !scope_has_local(&r.scopes, pid.name) {
								assert_idx = idx
								assert_pkg = pid.name
								assert_call = ce
								break
							}
						}
					}
				}
			}
		}
		if assert_idx >= 0 {
			for idx in 0 ..< assert_idx {
				visit_stmt(r, s.stmts[idx], false, depth + 1, false, s.uses_do)
			}
			visit_expr(r, assert_call.args[0], false, false, depth + 1)
			visit_expr(r, assert_call.args[1], false, false, depth + 1)
			t_txt := edits_apply_range(r.src, assert_call.args[0].pos.offset, assert_call.args[0].end.offset, &r.edits, context.temp_allocator)
			msg_txt := edits_apply_range(r.src, assert_call.args[1].pos.offset, assert_call.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, s.stmts[assert_idx].pos.offset, s.stmts[assert_idx].end.offset)
			if assert_idx + 1 < len(s.stmts) {
				for idx in assert_idx + 1 ..< len(s.stmts) {
					visit_stmt(r, s.stmts[idx], false, depth + 1, false, s.uses_do)
				}
				tgt := use_auto_import(r, .Target)
				intr := use_auto_import(r, .Intrinsics)
				open_rep := rewriter_owned(r, fmt.aprintf(
					"#if %s.OS == .Linux {{ _odin2fm_expected_assert := %s; _ = _odin2fm_expected_assert; _odin2fm_pid := i64(%s.syscall(uintptr(57))); if _odin2fm_pid < 0 {{ %s.expect(%s, false, \"fork failed\"); return }}; if _odin2fm_pid == 0 {{",
					tgt, msg_txt, intr, assert_pkg, t_txt,
				))
				close_rep := rewriter_owned(r, fmt.aprintf(
					"; _ = %s.syscall(uintptr(231), uintptr(0)); for {{}} }}; _odin2fm_status: i32; _ = %s.syscall(uintptr(61), uintptr(i64(_odin2fm_pid)), uintptr(&_odin2fm_status), uintptr(0), uintptr(0)); %s.expect(%s, (_odin2fm_status & 0x7f) != 0, \"expected assertion failure\"); return }}",
					intr, intr, assert_pkg, t_txt,
				))
				edit_replace(&r.edits, s.stmts[assert_idx].pos.offset, s.stmts[assert_idx].end.offset, open_rep, depth + 1)
				edit_close(&r.edits, s.stmts[len(s.stmts) - 1].end.offset, close_rep, depth + 1)
			} else {
				noop_rep := rewriter_owned(r, fmt.aprintf("_ = %s; _ = %s", t_txt, msg_txt))
				edit_replace(&r.edits, s.stmts[assert_idx].pos.offset, s.stmts[assert_idx].end.offset, noop_rep, depth + 1)
			}
			inc_rule(r.stats, "testing_expect_assert_message")
			break
		}
		for child, idx in s.stmts {
			// Formula's parser greedily treats `{` after an identifier/selector statement on the
			// previous line as a compound literal (`ident { ... }`). Insert `;` before bare blocks.
			if idx > 0 {
				if blk, is_blk := child.derived_stmt.(^ast.Block_Stmt); is_blk && !blk.uses_do && blk.label == nil {
					edit_open(&r.edits, blk.open.offset, "; ", depth + 1)
					inc_rule(r.stats, "semicolon_before_bare_block")
				}
			}
			visit_stmt(r, child, false, depth + 1, false, s.uses_do)
		}
		// Formula resolves local sibling `name :: proc(...)` in declaration order (unlike Odin).
		// Reorder contiguous runs of local `:: proc` declarations when an earlier proc calls a later sibling.
		if !s.uses_do && len(s.stmts) >= 2 {
			reorder_local_proc_runs(r, s.stmts, depth)
		}

	case ^ast.If_Stmt:
		if s.label != nil {
			// Lower `label: if ...` to `label: for _ in 0 ..< 1 { if ... }` so `break label` works cleanly.
			edit_open(&r.edits, s.if_pos.offset, "for _ in 0 ..< 1 { ", depth)
			edit_close(&r.edits, s.end.offset, " }", depth)
			inc_rule(r.stats, "labeled_if_to_for")
		}
		if s.label == nil && s.init == nil && s.else_stmt == nil {
			if pkg_alias, lock_fn, unlock_fn, lock_arg, gok := match_sync_guard_call(r, s.cond); gok {
				if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk && !blk.uses_do {
					visit_expr(r, lock_arg, false, false, depth + 1)
					arg_txt := edits_apply_range(r.src, lock_arg.pos.offset, lock_arg.end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, s.if_pos.offset, blk.open.offset + 1)
					head := rewriter_owned(r, fmt.aprintf("{{ %s.%s(%s); defer %s.%s(%s);", pkg_alias, lock_fn, arg_txt, pkg_alias, unlock_fn, arg_txt))
					edit_replace(&r.edits, s.if_pos.offset, blk.open.offset + 1, head, depth)
					inc_rule(r.stats, "sync_guard")
					scope_push(&r.scopes)
					defer scope_pop(&r.scopes)
					for child in blk.stmts {
						visit_stmt(r, child, false, depth + 1)
					}
					return
				}
			}
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		visit_stmt(r, s.body, false, depth + 1, false, true)
		visit_stmt(r, s.else_stmt, false, depth + 1, false, true)

	case ^ast.When_Stmt:
		edit_replace(&r.edits, s.when_pos.offset, s.when_pos.offset + 4, "#if", depth + 1)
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
			visit_stmt(r, s.body, false, depth + 1, false, true)
			visit_stmt(r, s.else_stmt, false, depth + 1, false, true)
		}

	case ^ast.Return_Stmt:
		if len(s.results) == 1 {
			if len(r.current_return_types) == 2 {
				if idx, is_idx := unwrap_parens(s.results[0]).derived_expr.(^ast.Index_Expr); is_idx {
					map_ti := infer_expr(r, idx.expr)
					if map_ti.kind == .Map {
						rewrite_map_index_get(r, idx, map_ti, depth + 1)
						return
					}
				}
			}
			if call, is_call := s.results[0].derived_expr.(^ast.Call_Expr); is_call {
				if classify_strings_two_val_call(r, call) == .Replace_All {
					rewrite_strings_replace_all_call(r, call, true, depth + 1)
					return
				}
				if len(r.current_return_types) == 2 && is_slice_clone_call(r, call) {
					rewrite_slice_clone_call(r, call, true, depth + 1)
					return
				}
				if len(r.current_return_types) == 2 && is_base64_encode_call(r, call) {
					_ = rewrite_base64_encode_call(r, call, true, depth + 1)
					return
				}
				if len(r.current_return_types) == 2 {
					if _, _, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
						visit_optional_ok_call_unwrapped(r, call, depth + 1)
						return
					}
				}
			}
		}
		for res, idx in s.results {
			if len(s.results) == len(r.current_return_types) {
				if r.current_return_types[idx].is_enum_error && is_nil_ident_expr(res) {
					edit_replace(&r.edits, res.pos.offset, res.end.offset, ".None", depth + 1)
					inc_rule(r.stats, "return_nil_to_enum_none")
					continue
				}
				if r.current_return_types[idx].is_os_error {
					if mapped, ok := match_io_error_to_os_error(r, res); ok {
						os_alias := use_auto_import(r, .Os)
						rep := rewriter_owned(r, fmt.aprintf("%s.Error.%s", os_alias, mapped))
						edit_replace(&r.edits, res.pos.offset, res.end.offset, rep, depth + 1)
						inc_rule(r.stats, "io_error_to_os_error")
						continue
					}
				}
				if len(r.current_return_types[idx].type_str) > 0 {
					if ac, is_ac := unwrap_auto_cast(res); is_ac {
						rewrite_auto_cast_with_target(r, ac, r.current_return_types[idx], depth + 1)
						continue
					}
				}
			}
			visit_expr(r, res, false, false, depth + 1)
		}

	case ^ast.Defer_Stmt:
		visit_stmt(r, s.stmt, false, depth + 1, false, true)

	case ^ast.For_Stmt:
		// Lower `for len(a.unused_blocks) > 1 { ... }` on `mem.Dynamic_Arena` (`os.Growing_Arena`),
		// where `growing_arena_free_all` already releases extra blocks while keeping one base block warm.
		if s.init == nil && s.post == nil && s.cond != nil && cond_uses_dynamic_arena_unused_blocks(r, s.cond) {
			rep := "{}" if in_single_stmt else ""
			edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
			inc_rule(r.stats, "strip_dynamic_arena_unused_blocks_loop")
			return
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		visit_stmt(r, s.post, false, depth + 1, true)
		visit_stmt(r, s.body, false, depth + 1, false, true)

	case ^ast.Range_Stmt:
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		container_ti := infer_expr(r, s.expr)
		if !type_info_is_known(container_ti) && s.expr != nil {
			if tti := type_from_expr(r, s.expr); tti.kind == .Enum {
				container_ti = tti
			}
		}

		if (container_ti.kind == .Map || container_ti.kind == .Json_Object) && s.expr != nil {
			ent_var := fmt.tprintf("_me%d", r.map_iter_counter)
			r.map_iter_counter += 1

			key_name := ""
			val_name := ""
			if len(s.vals) >= 1 {
				k, _ := extract_range_var_ident(s.vals[0])
				key_name = safe_formula_ident(k)
			}
			if len(s.vals) >= 2 {
				v, v_ref := extract_range_var_ident(s.vals[1])
				val_name = safe_formula_ident(v)
				if v_ref {
					record_flag(r.stats, r.filename, s.vals[1].pos, "for_in_second_by_ref", r.src[s.vals[1].pos.offset:s.vals[1].end.offset])
				}
			}

			if len(s.vals) == 0 {
				edit_open(&r.edits, s.in_pos.offset, rewriter_owned(r, fmt.aprintf("%s ", ent_var)), depth)
			} else {
				edit_replace(&r.edits, s.vals[0].pos.offset, s.vals[len(s.vals) - 1].end.offset, rewriter_owned(r, strings.clone(ent_var)), depth)
			}

			visit_expr(r, s.expr, false, true, depth + 1)
			base_txt := postfix_base_text(r, s.expr)
			edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
			rep_expr := rewriter_owned(r, fmt.aprintf("%s.entries", base_txt))
			edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep_expr, depth)

			pb := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&pb, "if %s.state != .Occupied do continue;", ent_var)
			if len(key_name) > 0 && key_name != "_" {
				fmt.sbprintf(&pb, " %s := %s.key;", key_name, ent_var)
			}
			if len(val_name) > 0 && val_name != "_" {
				fmt.sbprintf(&pb, " %s := %s.value;", val_name, ent_var)
			}
			preamble := strings.to_string(pb)

			bind_range_vars(r, s.vals, container_ti)
			visit_stmt(r, s.body, false, depth + 1, false, true)

			if s.body != nil {
				if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk {
					if !blk.uses_do {
						edit_open(&r.edits, blk.open.offset + 1, rewriter_owned(r, fmt.aprintf(" %s", preamble)), depth)
					} else {
						do_off := find_token_in_span(r.src, s.expr.end.offset, blk.end.offset, "do")
						if do_off >= 0 {
							edit_replace(&r.edits, do_off, do_off + 2, rewriter_owned(r, fmt.aprintf("{{ %s", preamble)), depth)
							edit_close(&r.edits, blk.end.offset, " }", depth)
						}
					}
				} else {
					do_off := find_token_in_span(r.src, s.expr.end.offset, s.body.pos.offset, "do")
					if do_off >= 0 {
						edit_replace(&r.edits, do_off, do_off + 2, rewriter_owned(r, fmt.aprintf("{{ %s", preamble)), depth)
						edit_close(&r.edits, s.body.end.offset, " }", depth)
					}
				}
			}
			inc_rule(r.stats, "for_in_map")
			return
		}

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
		for v in s.vals {
			visit_expr(r, v, false, false, depth + 1)
		}
		visit_expr(r, s.expr, false, true, depth + 1)
		if container_ti.kind == .Dynamic_Array && s.expr != nil {
			coll := use_auto_import(r, .Collections)
			if !container_ti.is_ptr && !is_addressable_lvalue(r, s.expr) {
				tmp_var := fmt.tprintf("_ra_%d", r.range_tmp_counter)
				r.range_tmp_counter += 1
				expr_txt := edits_apply_range(r.src, s.expr.pos.offset, s.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				prefix := rewriter_owned(r, fmt.aprintf("%s%s := %s; ", "{ " if in_single_stmt else "", tmp_var, expr_txt))
				edit_open(&r.edits, s.pos.offset, prefix, depth)
				if in_single_stmt {
					edit_close(&r.edits, s.end.offset, " }", depth)
				}
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(&%s)", coll, tmp_var))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_dynamic_array_rvalue")
			} else {
				ptr_txt := ptr_arg_text(r, s.expr, container_ti)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", coll, ptr_txt))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_dynamic_array")
			}
		} else if container_ti.kind == .Json_Array && s.expr != nil {
			json_alias := use_auto_import(r, .Json)
			if !container_ti.is_ptr && !is_addressable_lvalue(r, s.expr) {
				tmp_var := fmt.tprintf("_ra_%d", r.range_tmp_counter)
				r.range_tmp_counter += 1
				expr_txt := edits_apply_range(r.src, s.expr.pos.offset, s.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				prefix := rewriter_owned(r, fmt.aprintf("%s%s := %s; ", "{ " if in_single_stmt else "", tmp_var, expr_txt))
				edit_open(&r.edits, s.pos.offset, prefix, depth)
				if in_single_stmt {
					edit_close(&r.edits, s.end.offset, " }", depth)
				}
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(&%s)", json_alias, tmp_var))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_json_array_rvalue")
			} else {
				ptr_txt := ptr_arg_text(r, s.expr, container_ti)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(%s)", json_alias, ptr_txt))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_json_array")
			}
		}
		bind_range_vars(r, s.vals, container_ti)
		visit_stmt(r, s.body, false, depth + 1, false, true)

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
		container_ti := infer_expr(r, s.expr)
		visit_expr(r, s.expr, false, true, depth + 1)
		if container_ti.kind == .Dynamic_Array && s.expr != nil {
			coll := use_auto_import(r, .Collections)
			if !container_ti.is_ptr && !is_addressable_lvalue(r, s.expr) {
				tmp_var := fmt.tprintf("_ra_%d", r.range_tmp_counter)
				r.range_tmp_counter += 1
				expr_txt := edits_apply_range(r.src, s.expr.pos.offset, s.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				prefix := rewriter_owned(r, fmt.aprintf("%s%s := %s; ", "{ " if in_single_stmt else "", tmp_var, expr_txt))
				edit_open(&r.edits, s.pos.offset, prefix, depth)
				if in_single_stmt {
					edit_close(&r.edits, s.end.offset, " }", depth)
				}
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(&%s)", coll, tmp_var))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_dynamic_array_rvalue")
			} else {
				ptr_txt := ptr_arg_text(r, s.expr, container_ti)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", coll, ptr_txt))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_dynamic_array")
			}
		} else if container_ti.kind == .Json_Array && s.expr != nil {
			json_alias := use_auto_import(r, .Json)
			if !container_ti.is_ptr && !is_addressable_lvalue(r, s.expr) {
				tmp_var := fmt.tprintf("_ra_%d", r.range_tmp_counter)
				r.range_tmp_counter += 1
				expr_txt := edits_apply_range(r.src, s.expr.pos.offset, s.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				prefix := rewriter_owned(r, fmt.aprintf("%s%s := %s; ", "{ " if in_single_stmt else "", tmp_var, expr_txt))
				edit_open(&r.edits, s.pos.offset, prefix, depth)
				if in_single_stmt {
					edit_close(&r.edits, s.end.offset, " }", depth)
				}
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(&%s)", json_alias, tmp_var))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_json_array_rvalue")
			} else {
				ptr_txt := ptr_arg_text(r, s.expr, container_ti)
				edit_discard_range(&r.edits, s.expr.pos.offset, s.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(%s)", json_alias, ptr_txt))
				edit_replace(&r.edits, s.expr.pos.offset, s.expr.end.offset, rep, depth)
				inc_rule(r.stats, "for_in_json_array")
			}
		}
		uvals := [2]^ast.Expr{s.val0, s.val1}
		if s.val1 != nil {
			bind_range_vars(r, uvals[:2], container_ti)
		} else if s.val0 != nil {
			bind_range_vars(r, uvals[:1], container_ti)
		}
		visit_stmt(r, s.body, false, depth + 1, false, true)

	case ^ast.Switch_Stmt:
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.init, false, depth + 1, true)
		visit_expr(r, s.cond, false, true, depth + 1)
		if s.cond != nil && s.body != nil {
			cond_ti := infer_expr(r, s.cond)
			if cond_ti.type_name == "Allocator_Mode" {
				if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk {
					if blk.label != nil {
						edit_open(&r.edits, blk.open.offset, "for _ in 0 ..< 1 ", depth + 1)
						inc_rule(r.stats, "labeled_block_to_for")
					}
					for child in blk.stmts {
						if cc, is_cc := child.derived_stmt.(^ast.Case_Clause); is_cc {
							for item in cc.list {
								if !rewrite_allocator_mode_variant(r, item, depth + 2) {
									visit_expr(r, item, false, false, depth + 2)
								}
							}
							scope_push(&r.scopes)
							for body_stmt in cc.body {
								visit_stmt(r, body_stmt, false, depth + 2)
							}
							scope_pop(&r.scopes)
						} else {
							visit_stmt(r, child, false, depth + 2)
						}
					}
					return
				}
			}
			if cond_ti.pkg_dir == BUILTIN_OS_PKG && cond_ti.type_name == "File_Type" {
				if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk {
					for child in blk.stmts {
						if cc, is_cc := child.derived_stmt.(^ast.Case_Clause); is_cc {
							rewrite_os_file_type_case_list(r, cc, depth + 2)
							scope_push(&r.scopes)
							for body_stmt in cc.body {
								visit_stmt(r, body_stmt, false, depth + 2)
							}
							scope_pop(&r.scopes)
						} else {
							visit_stmt(r, child, false, depth + 2)
						}
					}
					return
				}
			}
			if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk {
				// Formula treats bare non-const identifiers in a value-switch `case` as variable bindings.
				// When any case item is a runtime local variable, lower `switch x { ... }` to tagless `switch { case x == ...: ... }`.
				has_runtime_var_case := false
				for child in blk.stmts {
					if cc, is_cc := child.derived_stmt.(^ast.Case_Clause); is_cc {
						for item in cc.list {
							if cid, is_cid := unwrap_parens(item).derived_expr.(^ast.Ident); is_cid {
								if ti, found := scope_lookup(&r.scopes, cid.name); found && !ti.is_const {
									has_runtime_var_case = true
									break
								}
							}
						}
					}
					if has_runtime_var_case do break
				}
				if has_runtime_var_case {
					if blk.label != nil {
						edit_open(&r.edits, blk.open.offset, "for _ in 0 ..< 1 ", depth + 1)
						inc_rule(r.stats, "labeled_block_to_for")
					}
					cond_txt := edits_apply_range(r.src, s.cond.pos.offset, s.cond.end.offset, &r.edits, context.temp_allocator)
					lhs_txt := cond_txt
					edit_discard_range(&r.edits, s.cond.pos.offset, s.cond.end.offset)
					if _, is_ident_cond := unwrap_parens(s.cond).derived_expr.(^ast.Ident); is_ident_cond {
						edit_replace(&r.edits, s.cond.pos.offset, s.cond.end.offset, "", depth + 1)
					} else if s.init == nil {
						sw_name := rewriter_owned(r, fmt.aprintf("_sw_%d", r.switch_tmp_counter))
						r.switch_tmp_counter += 1
						lhs_txt = sw_name
						init_rep := rewriter_owned(r, fmt.aprintf("%s := %s;", sw_name, cond_txt))
						edit_replace(&r.edits, s.cond.pos.offset, s.cond.end.offset, init_rep, depth + 1)
					} else {
						edit_replace(&r.edits, s.cond.pos.offset, s.cond.end.offset, "", depth + 1)
						lhs_txt = rewriter_owned(r, fmt.aprintf("(%s)", cond_txt))
					}
					for child in blk.stmts {
						if cc, is_cc := child.derived_stmt.(^ast.Case_Clause); is_cc {
							if len(cc.list) > 0 {
								for item in cc.list {
									visit_expr(r, item, false, false, depth + 2)
								}
								cb := strings.builder_make(context.temp_allocator)
								for item, ci in cc.list {
									if ci > 0 do strings.write_string(&cb, " || ")
									u := unwrap_parens(item)
									if be, is_be := u.derived_expr.(^ast.Binary_Expr); is_be && (be.op.kind == .Range_Half || be.op.kind == .Range_Full) {
										lo_txt := edits_apply_range(r.src, be.left.pos.offset, be.left.end.offset, &r.edits, context.temp_allocator)
										hi_txt := edits_apply_range(r.src, be.right.pos.offset, be.right.end.offset, &r.edits, context.temp_allocator)
										hi_op := "<" if be.op.kind == .Range_Half else "<="
										fmt.sbprintf(&cb, "(%s >= (%s) && %s %s (%s))", lhs_txt, lo_txt, lhs_txt, hi_op, hi_txt)
									} else {
										it_txt := edits_apply_range(r.src, item.pos.offset, item.end.offset, &r.edits, context.temp_allocator)
										#partial switch _ in u.derived_expr {
										case ^ast.Binary_Expr, ^ast.Ternary_If_Expr, ^ast.Ternary_When_Expr:
											fmt.sbprintf(&cb, "%s == (%s)", lhs_txt, it_txt)
										case:
											fmt.sbprintf(&cb, "%s == %s", lhs_txt, it_txt)
										}
									}
								}
								lo_off := cc.list[0].pos.offset
								hi_off := cc.list[len(cc.list) - 1].end.offset
								edit_discard_range(&r.edits, lo_off, hi_off)
								edit_replace(&r.edits, lo_off, hi_off, rewriter_owned(r, strings.clone(strings.to_string(cb))), depth + 2)
							}
							scope_push(&r.scopes)
							for body_stmt in cc.body {
								visit_stmt(r, body_stmt, false, depth + 2)
							}
							scope_pop(&r.scopes)
						} else {
							visit_stmt(r, child, false, depth + 2)
						}
					}
					inc_rule(r.stats, "switch_runtime_case_to_tagless")
					return
				}
			}
		}
		visit_stmt(r, s.body, false, depth + 1)

	case ^ast.Type_Switch_Stmt:
		// Detect anonymous `switch in expr` where Odin synthesizes a blank lhs at switch_pos,
		// and extract any named tag variable so single-type cases narrow its type in scope.
		tag_name := ""
		tag_by_ref := false
		if s.tag != nil {
			if as, ok := s.tag.derived_stmt.(^ast.Assign_Stmt); ok && as.op.kind == .In {
				if len(as.lhs) == 1 && as.lhs[0].pos.offset == s.switch_pos.offset {
					edit_open(&r.edits, as.op.pos.offset, "_ ", depth)
					inc_rule(r.stats, "switch_in_blank_var")
				} else if len(as.lhs) == 1 {
					tag_name, tag_by_ref = extract_range_var_ident(as.lhs[0])
				}
			}
		}
		scope_push(&r.scopes)
		defer scope_pop(&r.scopes)
		visit_stmt(r, s.tag, false, depth + 1, true)
		visit_expr(r, s.expr, false, true, depth + 1)
		if s.body != nil {
			if blk, is_blk := s.body.derived_stmt.(^ast.Block_Stmt); is_blk {
				if blk.label != nil {
					strip_stmt_label(r, blk.label, blk.open.offset, depth + 1)
					record_flag(r.stats, r.filename, blk.label.pos, "labeled_block", r.src[blk.label.pos.offset:blk.label.end.offset])
				}
				for child in blk.stmts {
					if cc, is_cc := child.derived_stmt.(^ast.Case_Clause); is_cc {
						for item in cc.list {
							visit_expr(r, item, true, false, depth + 2)
						}
						scope_push(&r.scopes)
						if len(tag_name) > 0 && len(cc.list) == 1 {
							case_ti := type_from_expr(r, cc.list[0])
							if tag_by_ref do case_ti.is_ptr = true
							scope_set(&r.scopes, tag_name, case_ti)
						}
						for stmt_child, idx in cc.body {
							if idx > 0 {
								if cblk, is_cblk := stmt_child.derived_stmt.(^ast.Block_Stmt); is_cblk && !cblk.uses_do && cblk.label == nil {
									edit_open(&r.edits, cblk.open.offset, "; ", depth + 2)
									inc_rule(r.stats, "semicolon_before_bare_block")
								}
							}
							visit_stmt(r, stmt_child, false, depth + 2)
						}
						scope_pop(&r.scopes)
					} else {
						visit_stmt(r, child, false, depth + 2)
					}
				}
			} else {
				visit_stmt(r, s.body, false, depth + 1)
			}
		}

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
			ti := infer_expr(r, item)
			if len(ti.type_name) > 0 {
				scope_bind_struct_using(r.pkg, &r.scopes, ti.type_name, ti.pkg_dir)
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

	// Strip top-level blank discards (`_ :: xlib`, `_ :: android`) whose import was dropped.
	if is_top_level && !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 && vd.type == nil {
		if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && nid.name == "_" {
			if vid, vok := vd.values[0].derived_expr.(^ast.Ident); vok && vid.name in r.dropped_import_aliases {
				ls, le := line_span_at(r.src, vd.pos.offset)
				only_ws_before := len(strings.trim_space(r.src[ls:vd.pos.offset])) == 0
				after_end := le
				if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
				only_ws_after := vd.end.offset <= after_end && len(strings.trim_space(r.src[vd.end.offset:after_end])) == 0
				if only_ws_before && only_ws_after {
					edit_replace(&r.edits, ls, le, "", depth)
				} else {
					edit_replace(&r.edits, vd.pos.offset, vd.end.offset, "", depth)
				}
				inc_rule(r.stats, "strip_dropped_import_discard")
				return
			}
		}
	}

	if is_top_level && vd.is_using {
		// Formula does not parse top-level `using` on a value/enum declaration.
		first_name_off := vd.end.offset
		if len(vd.names) > 0 do first_name_off = vd.names[0].pos.offset
		if strip_token_in_span(r, vd.pos.offset, first_name_off, "using", depth) {
			inc_rule(r.stats, "strip_top_level_using")
			record_flag(r.stats, r.filename, vd.pos, "top_level_using", r.src[vd.pos.offset:min(vd.end.offset, vd.pos.offset + 40)])
		}
	}

	// Rename top-level or local procs whose names shadow Formula's built-in types (`u16le`, `byte`, ...).
	if !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 {
		if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok {
			if _, is_pl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Proc_Lit); is_pl {
				if is_top_level {
					if renamed, has_ren := r.renamed_builtin_procs[nid.name]; has_ren {
						edit_replace(&r.edits, nid.pos.offset, nid.end.offset, renamed, depth)
						inc_rule(r.stats, "rename_builtin_shadow_proc")
					}
				} else if is_formula_builtin_type_name(nid.name) || scope_has_local(&r.scopes, nid.name) {
					renamed, has_ren := scope_lookup_renamed_proc(&r.scopes, nid.name)
					if !has_ren {
						renamed = rewriter_owned(r, fmt.aprintf("_fn_%s", nid.name))
						scope_set_renamed_proc(&r.scopes, nid.name, renamed)
					}
					edit_replace(&r.edits, nid.pos.offset, nid.end.offset, renamed, depth)
					inc_rule(r.stats, "rename_builtin_shadow_proc")
				}
			}
		}
	}

	// Rename top-level `Context :: struct` (or type alias) when the package also uses `runtime.Context`
	// so it does not shadow Formula's prelude `Context`.
	if is_top_level && !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 && r.pkg != nil && r.pkg.renames_pkg_context {
		if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && nid.name == "Context" && is_type_decl_rhs(vd.values[0]) {
			edit_replace(&r.edits, nid.pos.offset, nid.end.offset, "_Pkg_Context", depth)
			inc_rule(r.stats, "rename_pkg_context")
		}
	}

	saved_decl_nv := r.in_non_value_ident
	r.in_non_value_ident = true
	for name in vd.names {
		visit_expr(r, name, false, false, depth + 1)
	}
	r.in_non_value_ident = saved_decl_nv
	visit_expr(r, vd.type, true, false, depth + 1)

	// Handle `v, ok := m[k]`, `p, ok := &m[k]`, 2-value `delete_key`, `new`, `make`, `filepath.join`, etc.
	handled_special_rhs := false
	if !is_top_level && vd.is_mutable && len(vd.names) == 2 && len(vd.values) == 1 {
		if ptr_idx, ptr_map_ti, is_ptr_idx := extract_map_addr_index(r, vd.values[0]); is_ptr_idx {
			rewrite_map_addr_index(r, vd.values[0], ptr_idx, ptr_map_ti, true, depth)
			_, val_ti := symtab_map_kv_types(r.pkg, ptr_map_ti)
			ptr_val_ti := val_ti
			ptr_val_ti.is_ptr = true
			ptr_val_ti.raw_type = ""
			if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
				scope_set(&r.scopes, id0.name, ptr_val_ti)
			}
			if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
				scope_set(&r.scopes, id1.name, {})
			}
			handled_special_rhs = true
		} else if idx, is_idx := unwrap_parens(vd.values[0]).derived_expr.(^ast.Index_Expr); is_idx {
			map_ti := infer_expr(r, idx.expr)
			if map_ti.kind == .Map {
				rewrite_map_index_get(r, idx, map_ti, depth)

				_, val_ti := symtab_map_kv_types(r.pkg, map_ti)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, val_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			} else if map_ti.kind == .Json_Object {
				rewrite_json_object_index(r, idx, map_ti, true, depth)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .Union, type_name = "json.Value", raw_type = "json.Value"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			}
		} else if call, is_call := vd.values[0].derived_expr.(^ast.Call_Expr); is_call {
			if sk := classify_strings_two_val_call(r, call); sk != .None {
				rewrite_strings_two_val_call(r, call, sk, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .String, type_name = "string"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			} else if is_slice_clone_call(r, call) {
				src_expr := rewrite_slice_clone_call(r, call, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					slice_ti := Type_Info{kind = .Slice}
					if src_expr != nil {
						src_ti := infer_expr(r, src_expr)
						slice_ti.elem_type = src_ti.elem_type
						slice_ti.elem_expr = src_ti.elem_expr
						slice_ti.origin_src = src_ti.origin_src
					}
					scope_set(&r.scopes, id0.name, slice_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			} else if is_delete_key_call(r, call) {
				map_ti := infer_expr(r, call.args[0])
				rewrite_delete_key_two_val(r, call, depth + 1)
				key_ti, val_ti := symtab_map_kv_types(r.pkg, map_ti)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, key_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, val_ti)
				}
				handled_special_rhs = true
			} else if is_new_call(r, call) {
				ptr_ti := infer_expr(r, call)
				_ = rewrite_new_call(r, call, depth + 1, true)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, ptr_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
				}
				handled_special_rhs = true
			} else if is_make_dynamic_array_call(r, call) || is_make_slice_call(r, call) {
				res_ti := infer_expr(r, call)
				_ = try_rewrite_make_call(r, call, depth + 1, true)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, res_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
				}
				handled_special_rhs = true
			} else if is_filepath_join_call(r, call) {
				_ = rewrite_filepath_join_call(r, call, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .String, type_name = "string"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Bool_Ok, type_name = "bool", raw_type = "bool"})
				}
				handled_special_rhs = true
			} else if is_filepath_clean_call(r, call) {
				_ = rewrite_filepath_clean_call(r, call, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .String, type_name = "string"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Allocator_Error", raw_type = "Allocator_Error"})
				}
				handled_special_rhs = true
			} else if is_os_temp_dir_call(r, call) {
				_ = rewrite_os_temp_dir_call(r, call, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .String, type_name = "string"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "os.Error", raw_type = "os.Error"})
				}
				handled_special_rhs = true
			} else if is_base64_encode_call(r, call) {
				_ = rewrite_base64_encode_call(r, call, true, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, Type_Info{kind = .String, type_name = "string"})
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, Type_Info{kind = .Enum, type_name = "Encoding_Error", raw_type = "Encoding_Error"})
				}
				handled_special_rhs = true
			} else if is_sync_atomic_cas_call(r, call) {
				for arg in call.args {
					visit_expr(r, arg, false, false, depth + 1)
				}
				val_ti := infer_expr(r, call.args[1])
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, val_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			} else if _, first_ti, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
				visit_optional_ok_call_unwrapped(r, call, depth + 1)
				if id0, ok0 := vd.names[0].derived_expr.(^ast.Ident); ok0 {
					scope_set(&r.scopes, id0.name, first_ti)
				}
				if id1, ok1 := vd.names[1].derived_expr.(^ast.Ident); ok1 {
					scope_set(&r.scopes, id1.name, {})
				}
				handled_special_rhs = true
			}
		}
	}

	if !handled_special_rhs {
		// Resolve inferred local types BEFORE visiting values (or from original AST) and bind AFTER visiting values
		// so `x := make([dynamic]int)` or `x := x` resolves RHS in the outer scope.
		inferred_locals: []Type_Info
		decl_ti: Type_Info
		decl_target: Auto_Cast_Target
		if vd.type != nil {
			decl_ti = type_from_expr(r, vd.type)
			type_txt := strings.trim_space(edits_apply_range(r.src, vd.type.pos.offset, vd.type.end.offset, &r.edits, context.temp_allocator))
			if len(type_txt) > 0 && !strings.contains(type_txt, "\n") {
				decl_target = Auto_Cast_Target{
					type_str = type_txt,
					is_proc  = decl_ti.is_proc_type || is_proc_type_text(type_txt),
				}
			}
		}

		if !is_top_level {
			inferred_locals = make([]Type_Info, len(vd.names), context.temp_allocator)
			if vd.type != nil {
				for _, i in vd.names {
					inferred_locals[i] = decl_ti
				}
			} else if len(vd.values) == 1 && len(vd.names) > 1 {
				rets := symtab_infer_multi_rhs(r.pkg, &r.scopes, r.src, vd.values[0], &r.file_globals, &r.import_pkg_dirs)
				for _, i in vd.names {
					if i < len(rets) {
						inferred_locals[i] = rets[i]
					}
				}
			} else {
				for _, i in vd.names {
					if i < len(vd.values) {
						inferred_locals[i] = infer_expr(r, vd.values[i])
					}
				}
			}
		}

		for val in vd.values {
			if len(decl_target.type_str) > 0 {
				if ac, is_ac := unwrap_auto_cast(val); is_ac {
					rewrite_auto_cast_with_target(r, ac, decl_target, depth + 1)
					continue
				}
			}
			// Check whether this is a top-level type alias `Name :: SomeType` or proc/struct/enum/union.
			visit_expr(r, val, false, in_control_header, depth + 1)
			if (decl_ti.type_name == "cstring" || decl_ti.raw_type == "cstring") && is_string_const_expr(r, val) {
				edit_open(&r.edits, val.pos.offset, "cstring(raw_data(", depth + 1)
				edit_close(&r.edits, val.end.offset, "))", depth + 1)
				inc_rule(r.stats, "cstring_const_decl_cast")
			}
		}

		// Drop self-referential constant aliases produced by type rewrites (e.g. `Allocator :: runtime.Allocator` -> `Allocator :: Allocator`).
		if !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 && vd.type == nil {
			if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && nid.name != "_" {
				rhs_txt := strings.trim_space(edits_apply_range(r.src, vd.values[0].pos.offset, vd.values[0].end.offset, &r.edits, context.temp_allocator))
				if rhs_txt == nid.name {
					decl_start := vd.pos.offset
					if len(vd.attributes) > 0 && vd.attributes[0].pos.offset < decl_start {
						decl_start = vd.attributes[0].pos.offset
					}
					ls, le := line_span_at(r.src, decl_start)
					only_ws_before := len(strings.trim_space(r.src[ls:decl_start])) == 0
					after_end := le
					if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
					only_ws_after := vd.end.offset <= after_end && len(strings.trim_space(r.src[vd.end.offset:after_end])) == 0
					if only_ws_before && only_ws_after {
						edit_discard_range(&r.edits, ls, le)
						edit_replace(&r.edits, ls, le, "", depth)
					} else {
						edit_discard_range(&r.edits, decl_start, vd.end.offset)
						edit_replace(&r.edits, decl_start, vd.end.offset, "", depth)
					}
					inc_rule(r.stats, "strip_self_alias")
					return
				}
			}
		}

		// Formula does not allow compound literals in compile-time `::` declarations (`unsupported compound literal in #run`).
		// When the enclosing proc contains a nested proc and the literal is pure, hoist it to a file-private variable so
		// nested procs can still reference it; otherwise lower local `NAME :: CompLit{...}` to `NAME := CompLit{...}`.
		lowered_const_to_var := false
		hoisted_const_name := ""
		if !is_top_level && !vd.is_mutable && vd.type == nil && len(vd.names) == 1 && len(vd.values) == 1 {
			if _, is_cl := unwrap_parens(vd.values[0]).derived_expr.(^ast.Comp_Lit); is_cl {
				if nid, nok := vd.names[0].derived_expr.(^ast.Ident); nok && r.proc_has_nested_proc && comp_lit_is_hoistable(r, vd.values[0]) {
					rhs_txt := strings.trim_space(edits_apply_range(r.src, vd.values[0].pos.offset, vd.values[0].end.offset, &r.edits, context.temp_allocator))
					hname := rewriter_owned(r, fmt.aprintf("_odin2fm_lc_%d_%s", r.hoisted_const_counter, nid.name))
					r.hoisted_const_counter += 1
					decl_txt := rewriter_owned(r, fmt.aprintf("\n@(private = \"file\") %s := %s\n", hname, rhs_txt))
					append(&r.hoisted_const_decls, decl_txt)
					hoisted_const_name = hname
					decl_start := vd.pos.offset
					ls, le := line_span_at(r.src, decl_start)
					only_ws_before := len(strings.trim_space(r.src[ls:decl_start])) == 0
					after_end := le
					if after_end > 0 && r.src[after_end - 1] == '\n' do after_end -= 1
					only_ws_after := vd.end.offset <= after_end && len(strings.trim_space(r.src[vd.end.offset:after_end])) == 0
					if only_ws_before && only_ws_after {
						edit_discard_range(&r.edits, ls, le)
						edit_replace(&r.edits, ls, le, "", depth)
					} else {
						edit_discard_range(&r.edits, decl_start, vd.end.offset)
						edit_replace(&r.edits, decl_start, vd.end.offset, "", depth)
					}
					inc_rule(r.stats, "hoist_local_const_comp_lit")
				} else {
					lo := vd.names[0].end.offset
					hi := vd.values[0].pos.offset
					if lo >= 0 && hi > lo && hi <= len(r.src) {
						if rel := strings.index(r.src[lo:hi], "::"); rel >= 0 {
							edit_replace(&r.edits, lo + rel, lo + rel + 2, ":=", depth)
							inc_rule(r.stats, "local_const_comp_lit_to_var")
							lowered_const_to_var = true
						}
					}
				}
			}
		}

		if !is_top_level {
			for name, i in vd.names {
				if id, ok := name.derived_expr.(^ast.Ident); ok {
					if !vd.is_mutable && vd.type == nil && i < len(vd.values) && is_type_decl_rhs(vd.values[i]) {
						if st, is_st := vd.values[i].derived_expr.(^ast.Struct_Type); is_st {
							scope_set_struct(&r.scopes, id.name, extract_struct_info(r.pkg, r.src, st, &r.import_pkg_dirs))
						} else if bft, is_bft := vd.values[i].derived_expr.(^ast.Bit_Field_Type); is_bft {
							scope_set_bit_field(&r.scopes, id.name, extract_bit_field_info(r.pkg, r.src, bft, &r.import_pkg_dirs))
							scope_set_type_alias(&r.scopes, id.name, Type_Info{kind = .Bit_Field, type_name = id.name, raw_type = id.name, origin_src = r.src})
						} else {
							scope_set_type_alias(&r.scopes, id.name, type_from_expr(r, vd.values[i]))
						}
						continue
					}
					local_ti := inferred_locals[i]
					if !vd.is_mutable && !lowered_const_to_var {
						local_ti.is_const = true
					}
					scope_set(&r.scopes, id.name, local_ti)
					if len(hoisted_const_name) > 0 && i == 0 {
						scope_set_hoisted_const(&r.scopes, id.name, hoisted_const_name)
					}
					if vd.is_using && len(local_ti.type_name) > 0 {
						scope_bind_struct_using(r.pkg, &r.scopes, local_ti.type_name, local_ti.pkg_dir)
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

	// Lower top-level constant `NAME :: a when cond else b` and `NAME :: #config(K, a when cond else b)`
	// into top-level `when cond { NAME :: a } else { NAME :: b }` because Formula's `eval_const_string`
	// does not fold ternary `when` expressions inside string constants (e.g. font/backend.fm, font/font.fm).
	if is_top_level && !vd.is_mutable && len(vd.names) == 1 && len(vd.values) == 1 {
		try_rewrite_top_level_const_ternary_when(r, vd, depth)
	}
}

@(private = "file")
unwrap_parens :: proc(expr: ^ast.Expr) -> ^ast.Expr {
	cur := expr
	for cur != nil {
		if pe, is_pe := cur.derived_expr.(^ast.Paren_Expr); is_pe {
			cur = pe.expr
			continue
		}
		break
	}
	return cur
}

@(private = "file")
emit_const_ternary_when :: proc(
	r: ^Rewriter,
	b: ^strings.Builder,
	tw: ^ast.Ternary_When_Expr,
	indent: string,
	decl_lhs: string,
	config_key_txt: string,
	is_else_chain: bool,
) {
	cond_txt := edits_apply_range(r.src, tw.cond.pos.offset, tw.cond.end.offset, &r.edits, context.temp_allocator)
	if is_else_chain {
		strings.write_string(b, " else #if ")
	} else {
		strings.write_string(b, "#if ")
	}
	strings.write_string(b, cond_txt)
	strings.write_string(b, " {\n")

	then_expr := unwrap_parens(tw.x)
	if inner_tw, is_inner := then_expr.derived_expr.(^ast.Ternary_When_Expr); is_inner {
		inner_indent := fmt.tprintf("%s\t", indent)
		strings.write_string(b, inner_indent)
		emit_const_ternary_when(r, b, inner_tw, inner_indent, decl_lhs, config_key_txt, false)
		strings.write_byte(b, '\n')
	} else {
		x_txt := edits_apply_range(r.src, tw.x.pos.offset, tw.x.end.offset, &r.edits, context.temp_allocator)
		strings.write_string(b, indent)
		strings.write_byte(b, '\t')
		strings.write_string(b, decl_lhs)
		if len(config_key_txt) > 0 {
			fmt.sbprintf(b, "#config(%s, %s)\n", config_key_txt, x_txt)
		} else {
			strings.write_string(b, x_txt)
			strings.write_byte(b, '\n')
		}
	}

	strings.write_string(b, indent)
	strings.write_byte(b, '}')

	else_expr := unwrap_parens(tw.y)
	if next_tw, is_next := else_expr.derived_expr.(^ast.Ternary_When_Expr); is_next {
		emit_const_ternary_when(r, b, next_tw, indent, decl_lhs, config_key_txt, true)
	} else {
		y_txt := edits_apply_range(r.src, tw.y.pos.offset, tw.y.end.offset, &r.edits, context.temp_allocator)
		strings.write_string(b, " else {\n")
		strings.write_string(b, indent)
		strings.write_byte(b, '\t')
		strings.write_string(b, decl_lhs)
		if len(config_key_txt) > 0 {
			fmt.sbprintf(b, "#config(%s, %s)\n", config_key_txt, y_txt)
		} else {
			strings.write_string(b, y_txt)
			strings.write_byte(b, '\n')
		}
		strings.write_string(b, indent)
		strings.write_byte(b, '}')
	}
}

@(private = "file")
expr_is_or_contains_string_branch :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	cur := unwrap_parens(expr)
	if cur == nil do return false
	#partial switch e in cur.derived_expr {
	case ^ast.Basic_Lit:
		return e.tok.kind == .String
	case ^ast.Ternary_When_Expr:
		return expr_is_or_contains_string_branch(r, e.x) || expr_is_or_contains_string_branch(r, e.y)
	}
	return infer_expr(r, cur).kind == .String
}

@(private = "file")
try_rewrite_top_level_const_ternary_when :: proc(r: ^Rewriter, vd: ^ast.Value_Decl, depth: int) {
	val := unwrap_parens(vd.values[0])
	if val == nil do return

	tw: ^ast.Ternary_When_Expr
	config_key_expr: ^ast.Expr
	if direct_tw, is_tw := val.derived_expr.(^ast.Ternary_When_Expr); is_tw {
		tw = direct_tw
	} else if call, is_call := val.derived_expr.(^ast.Call_Expr); is_call && len(call.args) == 2 {
		if bd, is_bd := call.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "config" {
			arg1 := unwrap_parens(call.args[1])
			if inner_tw, is_inner_tw := arg1.derived_expr.(^ast.Ternary_When_Expr); is_inner_tw {
				tw = inner_tw
				config_key_expr = call.args[0]
			}
		}
	}
	if tw == nil do return

	// Formula's `eval_const_int` natively evaluates ternary `when` expressions during Pass 1/2a
	// (needed for `[VPP_RESERVED]u32` struct array lengths), whereas `eval_const_string` does not
	// and top-level `when` blocks expand only in Pass 2b.5. Expand only string constants here.
	is_string_const := false
	if vd.type != nil && type_from_expr(r, vd.type).kind == .String {
		is_string_const = true
	} else if expr_is_or_contains_string_branch(r, tw) {
		is_string_const = true
	}
	if !is_string_const do return

	decl_start := vd.names[0].pos.offset
	attr_prefix := ""
	if len(vd.attributes) > 0 {
		first_attr_off := vd.attributes[0].pos.offset
		if first_attr_off >= 0 && first_attr_off < decl_start {
			between := r.src[first_attr_off:decl_start]
			if !strings.contains(between, "//") && !strings.contains(between, "/*") {
				decl_start = first_attr_off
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
		}
	}
	decl_end := vd.end.offset

	ls, _ := line_span_at(r.src, decl_start)
	indent := r.src[ls:decl_start]
	for i := 0; i < len(indent); i += 1 {
		if indent[i] != ' ' && indent[i] != '\t' {
			indent = ""
			break
		}
	}

	name_txt := edits_apply_range(r.src, vd.names[0].pos.offset, vd.names[0].end.offset, &r.edits, context.temp_allocator)
	lhs_b := strings.builder_make(context.temp_allocator)
	strings.write_string(&lhs_b, attr_prefix)
	strings.write_string(&lhs_b, name_txt)
	if vd.type != nil {
		type_txt := edits_apply_range(r.src, vd.type.pos.offset, vd.type.end.offset, &r.edits, context.temp_allocator)
		strings.write_string(&lhs_b, ": ")
		strings.write_string(&lhs_b, type_txt)
		strings.write_string(&lhs_b, " : ")
	} else {
		strings.write_string(&lhs_b, " :: ")
	}
	decl_lhs := strings.to_string(lhs_b)

	config_key_txt := ""
	if config_key_expr != nil {
		config_key_txt = edits_apply_range(r.src, config_key_expr.pos.offset, config_key_expr.end.offset, &r.edits, context.temp_allocator)
	}

	b := strings.builder_make(context.temp_allocator)
	emit_const_ternary_when(r, &b, tw, indent, decl_lhs, config_key_txt, false)

	edit_discard_range(&r.edits, decl_start, decl_end)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, decl_start, decl_end, rep, depth)
	inc_rule(r.stats, "top_level_const_ternary_when")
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
visit_expr :: proc(r: ^Rewriter, expr: ^ast.Expr, in_type_pos: bool, in_control_header: bool, depth: int, is_expr_stmt := false) {
	if expr == nil do return

	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		if e.name in r.reflect_aliases && !scope_has_local(&r.scopes, e.name) {
			r.reflect_still_used[e.name] = true
		}
		if in_type_pos && e.name == "f16" && is_builtin_unshadowed(r, "f16") && !(r.pkg != nil && "f16" in r.pkg.top_names) {
			math_alias := use_auto_import(r, .Math)
			rep := rewriter_owned(r, fmt.aprintf("%s.Float16", math_alias))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "f16_to_math_float16")
			return
		}
		if in_type_pos && e.name == "any" && is_builtin_unshadowed(r, "any") && !(r.pkg != nil && "any" in r.pkg.top_names) {
			ref_alias := use_auto_import(r, .Reflect)
			rep := rewriter_owned(r, fmt.aprintf("%s.Any", ref_alias))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "any_to_reflect_any")
			return
		}
		if in_type_pos && e.name == "Context" && r.pkg != nil && r.pkg.renames_pkg_context && !scope_has_local(&r.scopes, "Context") {
			edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Pkg_Context", depth)
			inc_rule(r.stats, "rename_pkg_context_ref")
			return
		}
		if !in_type_pos && try_rewrite_odin_target_const(r, e, depth) {
			return
		}
		if !in_type_pos && !r.in_non_value_ident {
			if hname, hok := scope_lookup_hoisted_const(&r.scopes, e.name); hok {
				edit_replace(&r.edits, e.pos.offset, e.end.offset, hname, depth)
				return
			}
		}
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
		// Preserve `..any` variadic params (handled by `fmt_vararg_proc_param`, not `reflect.Any`).
		if in_type_pos && e.expr != nil {
			if id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && id.name == "any" {
				return
			}
		}
		visit_expr(r, e.expr, in_type_pos, false, depth + 1)

	case ^ast.Proc_Lit:
		rewrite_calling_convention(r, e.type, depth + 1)
		if e.type != nil {
			hoist_poly_from_proc_params(r, e.type, depth + 1)
			visit_field_list(r, e.type.params, false, 0, depth + 2)
			visit_field_list(r, e.type.results, false, 0, depth + 2)
		}
		if _, any_expr, is_fmt_va := proc_fmt_vararg_info(e, r.src, &r.import_pkg_dirs); is_fmt_va && any_expr != nil {
			fmt_alias := use_auto_import(r, .Format)
			rep := rewriter_owned(r, fmt.aprintf("%s.Value", fmt_alias))
			edit_replace(&r.edits, any_expr.pos.offset, any_expr.end.offset, rep, depth + 2)
			inc_rule(r.stats, "fmt_vararg_proc_param")
		}
		for wc in e.where_clauses {
			visit_expr(r, wc, false, false, depth + 1)
		}
		saved_map_iter := r.map_iter_counter
		r.map_iter_counter = 0
		defer r.map_iter_counter = saved_map_iter
		saved_ctx_assign := r.ctx_assign_counter
		r.ctx_assign_counter = 0
		defer r.ctx_assign_counter = saved_ctx_assign
		saved_swizzle_assign := r.swizzle_assign_counter
		r.swizzle_assign_counter = 0
		defer r.swizzle_assign_counter = saved_swizzle_assign
		saved_range_tmp := r.range_tmp_counter
		r.range_tmp_counter = 0
		defer r.range_tmp_counter = saved_range_tmp
		saved_ret_types := r.current_return_types
		r.current_return_types = build_proc_return_targets(r, e.type)
		defer r.current_return_types = saved_ret_types
		saved_assigns_temp := r.proc_assigns_temp_allocator
		r.proc_assigns_temp_allocator = stmt_assigns_context_temp_allocator(e.body)
		defer r.proc_assigns_temp_allocator = saved_assigns_temp
		saved_rng_local := r.proc_has_rng_local
		r.proc_has_rng_local = false
		defer r.proc_has_rng_local = saved_rng_local
		saved_has_nested := r.proc_has_nested_proc
		r.proc_has_nested_proc = stmt_contains_proc_lit(e.body)
		defer r.proc_has_nested_proc = saved_has_nested
		saved_map_cmp := r.map_compound_counter
		r.map_compound_counter = 0
		defer r.map_compound_counter = saved_map_cmp
		scope_push(&r.scopes, true)
		defer scope_pop(&r.scopes)
		scope_bind_proc_sig(r.pkg, &r.scopes, r.src, e.type, &r.import_pkg_dirs)
		visit_stmt(r, e.body, false, depth + 1)
		// Formula's return-path checker does not treat calls to `-> !` diverging procs as terminating.
		if e.type != nil && e.type.results != nil && len(e.type.results.list) > 0 && !e.type.diverging && e.body != nil {
			if blk, is_blk := e.body.derived_stmt.(^ast.Block_Stmt); is_blk && len(blk.stmts) > 0 {
				last_stmt := blk.stmts[len(blk.stmts) - 1]
				if es, is_es := last_stmt.derived_stmt.(^ast.Expr_Stmt); is_es && es.expr != nil {
					if ce, is_ce := unwrap_parens(es.expr).derived_expr.(^ast.Call_Expr); is_ce && symtab_is_diverging_proc(r.pkg, ce.expr, &r.import_pkg_dirs) {
						has_named := false
						ret_count := 0
						for rf in e.type.results.list {
							if rf == nil do continue
							if rf.type != nil && len(rf.names) > 0 {
								has_named = true
								ret_count += len(rf.names)
							} else {
								ret_count += max(1, len(rf.names))
							}
						}
						if has_named {
							edit_close(&r.edits, last_stmt.end.offset, "; return", depth + 2)
						} else {
							rb := strings.builder_make(context.temp_allocator)
							strings.write_string(&rb, "; return ")
							for ri in 0..<max(1, ret_count) {
								if ri > 0 do strings.write_string(&rb, ", ")
								strings.write_string(&rb, "{}")
							}
							rep := rewriter_owned(r, strings.clone(strings.to_string(rb)))
							edit_close(&r.edits, last_stmt.end.offset, rep, depth + 2)
						}
						inc_rule(r.stats, "diverging_call_trailing_return")
					}
				}
			}
		}

	case ^ast.Proc_Type:
		rewrite_calling_convention(r, e, depth)
		if in_type_pos {
			strip_proc_type_tags(r, e, depth)
		}
		hoist_poly_from_proc_params(r, e, depth)
		visit_field_list(r, e.params, false, 0, depth + 1)
		visit_field_list(r, e.results, false, 0, depth + 1)

	case ^ast.Proc_Group:
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}

	case ^ast.Comp_Lit:
		// Lower `{runtime.default_temp_allocator_proc, &arena}` -> `os.growing_arena_allocator(&arena)`.
		if len(e.elems) == 2 {
			proc_expr: ^ast.Expr
			data_expr: ^ast.Expr
			fv0, is_fv0 := e.elems[0].derived_expr.(^ast.Field_Value)
			fv1, is_fv1 := e.elems[1].derived_expr.(^ast.Field_Value)
			if is_fv0 && is_fv1 {
				id0, ok0 := fv0.field.derived_expr.(^ast.Ident)
				id1, ok1 := fv1.field.derived_expr.(^ast.Ident)
				if ok0 && ok1 {
					if id0.name == "procedure" && id1.name == "data" {
						proc_expr, data_expr = fv0.value, fv1.value
					} else if id0.name == "data" && id1.name == "procedure" {
						data_expr, proc_expr = fv0.value, fv1.value
					}
				}
			} else if !is_fv0 && !is_fv1 {
				proc_expr, data_expr = e.elems[0], e.elems[1]
			}
			if proc_expr != nil && data_expr != nil && is_runtime_default_temp_proc_expr(r, proc_expr) {
				visit_expr(r, data_expr, false, false, depth + 1)
				data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
				os_alias := use_auto_import(r, .Os)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.growing_arena_allocator(%s)", os_alias, data_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_default_temp_allocator_lit_to_os")
				return
			}
		}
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
		cl_ti := type_from_expr(r, e.type) if e.type != nil else Type_Info{}
		// Formula's prelude `Logger` has only `{procedure: rawptr, data: rawptr}`.
		if cl_ti.type_name == "Logger" && len(e.elems) > 0 {
			proc_expr: ^ast.Expr
			data_expr: ^ast.Expr
			dropped := false
			for elem, elem_idx in e.elems {
				if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
					if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
						switch fid.name {
						case "procedure": proc_expr = fv.value
						case "data":      data_expr = fv.value
						case:             dropped = true
						}
						continue
					}
				}
				switch elem_idx {
				case 0: proc_expr = elem
				case 1: data_expr = elem
				case:   dropped = true
				}
			}
			needs_proc_cast := proc_expr != nil && !is_already_rawptr_proc_expr(r, proc_expr)
			if dropped || needs_proc_cast {
				visit_expr(r, e.tag, false, false, depth + 1)
				visit_expr(r, e.type, true, false, depth + 1)
				if proc_expr != nil do visit_expr(r, proc_expr, false, false, depth + 1)
				if data_expr != nil do visit_expr(r, data_expr, false, false, depth + 1)
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, "Logger{")
				wrote := false
				if proc_expr != nil {
					ptxt := strings.trim_space(edits_apply_range(r.src, proc_expr.pos.offset, proc_expr.end.offset, &r.edits, context.temp_allocator))
					if !needs_proc_cast || strings.has_prefix(ptxt, "transmute(") {
						fmt.sbprintf(&b, "procedure = %s", ptxt)
					} else {
						fmt.sbprintf(&b, "procedure = transmute(rawptr)%s", ptxt)
					}
					wrote = true
				}
				if data_expr != nil {
					if wrote do strings.write_string(&b, ", ")
					dtxt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
					fmt.sbprintf(&b, "data = %s", dtxt)
				}
				strings.write_byte(&b, '}')
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_logger_lit_to_prelude")
				if dropped {
					record_flag(r.stats, r.filename, e.pos, "logger_lit_dropped_fields", "Logger{...}")
				}
				return
			}
		}
		// Formula's `image.Image` has only `{width, height, pixels}` (strip Odin-only `channels`, `depth`, etc.).
		if cl_ti.pkg_dir == BUILTIN_IMAGE_PKG && cl_ti.type_name == "Image" && len(e.elems) > 0 {
			has_extra := false
			for elem in e.elems {
				if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
					if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
						if fid.name != "width" && fid.name != "height" && fid.name != "pixels" {
							has_extra = true
							break
						}
					}
				}
			}
			if has_extra {
				visit_expr(r, e.tag, false, false, depth + 1)
				visit_expr(r, e.type, true, false, depth + 1)
				type_txt := edits_apply_range(r.src, e.type.pos.offset, e.type.end.offset, &r.edits, context.temp_allocator)
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, type_txt)
				strings.write_byte(&b, '{')
				wrote := false
				for elem in e.elems {
					fv, is_fv := elem.derived_expr.(^ast.Field_Value)
					if !is_fv do continue
					fid, is_fid := fv.field.derived_expr.(^ast.Ident)
					if !is_fid do continue
					if fid.name != "width" && fid.name != "height" && fid.name != "pixels" do continue
					visit_expr(r, fv.value, false, false, depth + 1)
					vtxt := edits_apply_range(r.src, fv.value.pos.offset, fv.value.end.offset, &r.edits, context.temp_allocator)
					if wrote do strings.write_string(&b, ", ")
					fmt.sbprintf(&b, "%s = %s", fid.name, vtxt)
					wrote = true
				}
				strings.write_byte(&b, '}')
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "image_struct_lit_strip_fields")
				return
			}
		}
		visit_expr(r, e.tag, false, false, depth + 1)
		visit_expr(r, e.type, true, false, depth + 1)
		eff_ti := cl_ti
		if e.type == nil && !type_info_is_known(eff_ti) {
			eff_ti = r.enclosing_comp_elem_ti
		}
		if try_rewrite_bit_field_comp_lit(r, e, eff_ti, depth) {
			return
		}
		if try_rewrite_using_struct_comp_lit(r, e, eff_ti, depth) {
			return
		}
		is_linux_pollfd := (eff_ti.pkg_dir == BUILTIN_LINUX_PKG && eff_ti.type_name == "Poll_Fd") ||
		                   strings.has_suffix(eff_ti.raw_type, "Poll_Fd")
		is_pollfd_lit := eff_ti.pkg_dir == BUILTIN_POSIX_PKG && eff_ti.type_name == "pollfd"
		posix_alias_for_poll, has_posix_alias := first_posix_alias(r)
		if !is_pollfd_lit && !is_linux_pollfd && !type_info_is_known(eff_ti) && has_posix_alias && e.type == nil {
			has_fd := false
			has_events := false
			for elem in e.elems {
				if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
					if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
						if fid.name == "fd" do has_fd = true
						if fid.name == "events" do has_events = true
					}
				}
			}
			is_pollfd_lit = has_fd && has_events
		}
		prev_comp_elem := r.enclosing_comp_elem_ti
		defer r.enclosing_comp_elem_ti = prev_comp_elem
		if eff_ti.kind == .Fixed_Array || eff_ti.kind == .Slice || eff_ti.kind == .Dynamic_Array {
			r.enclosing_comp_elem_ti = symtab_elem_type(r.pkg, eff_ti, &r.import_pkg_dirs)
		} else {
			r.enclosing_comp_elem_ti = {}
		}
		for elem, elem_idx in e.elems {
			if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
				if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
					if is_pollfd_lit && has_posix_alias && fid.name == "events" {
						visit_expr(r, fv.field, false, false, depth + 2)
						if rewrite_poll_events_expr(r, fv.value, posix_alias_for_poll, depth + 2) {
							continue
						}
						visit_expr(r, fv.value, false, false, depth + 2)
						continue
					}
					if is_os_process_type(eff_ti) && fid.name == "handle" && fv.value != nil {
						visit_expr(r, fv.field, false, false, depth + 2)
						visit_expr(r, fv.value, false, false, depth + 2)
						edit_open(&r.edits, fv.value.pos.offset, "rawptr(uintptr(", depth + 2)
						edit_close(&r.edits, fv.value.end.offset, "))", depth + 2)
						inc_rule(r.stats, "os_process_handle_write")
						continue
					}
					if is_os_process_type(eff_ti) && fid.name == "pid" && fv.value != nil {
						visit_expr(r, fv.field, false, false, depth + 2)
						visit_expr(r, fv.value, false, false, depth + 2)
						edit_open(&r.edits, fv.value.pos.offset, "i32(", depth + 2)
						edit_close(&r.edits, fv.value.end.offset, ")", depth + 2)
						inc_rule(r.stats, "os_process_pid_cast")
						continue
					}
					if eff_ti.type_name == "Allocator" && fid.name == "procedure" && fv.value != nil && !is_already_rawptr_proc_expr(r, fv.value) {
						visit_expr(r, fv.field, false, false, depth + 2)
						visit_expr(r, fv.value, false, false, depth + 2)
						ptxt := strings.trim_space(edits_apply_range(r.src, fv.value.pos.offset, fv.value.end.offset, &r.edits, context.temp_allocator))
						if !strings.has_prefix(ptxt, "transmute(") {
							if strings.contains(ptxt, "-> ([]u8, bool)") {
								edit_open(&r.edits, fv.value.pos.offset, "transmute(rawptr)", depth + 2)
							} else {
								mem_alias := use_auto_import(r, .Memory)
								edit_discard_range(&r.edits, fv.value.pos.offset, fv.value.end.offset)
								rep := rewriter_owned(r, fmt.aprintf("transmute(rawptr)(proc(_d: rawptr, _m: %s.Allocator_Mode, _sz, _al: int, _old: rawptr, _osz: int) -> ([]u8, bool) {{ _b, _e := %s(_d, _m, _sz, _al, _old, _osz); return _b, _e == .None }})", mem_alias, ptxt))
								edit_replace(&r.edits, fv.value.pos.offset, fv.value.end.offset, rep, depth + 2)
							}
							inc_rule(r.stats, "allocator_lit_procedure_rawptr")
						}
						continue
					}
					if len(eff_ti.type_name) > 0 {
						if fti, fok := symtab_lookup_struct_field(r.pkg, eff_ti.type_name, fid.name, eff_ti.pkg_dir, 0, &r.scopes); fok {
							if ac, is_ac := unwrap_auto_cast(fv.value); is_ac {
								if target, tok := normalize_auto_cast_type(r, fti); tok {
									visit_expr(r, fv.field, false, false, depth + 2)
									rewrite_auto_cast_with_target(r, ac, target, depth + 2)
									continue
								}
							}
							saved_field_elem := r.enclosing_comp_elem_ti
							r.enclosing_comp_elem_ti = fti
							visit_expr(r, elem, false, false, depth + 1)
							r.enclosing_comp_elem_ti = saved_field_elem
							if (fti.type_name == "cstring" || fti.raw_type == "cstring") && fv.value != nil && is_string_const_expr(r, fv.value) {
								edit_open(&r.edits, fv.value.pos.offset, "cstring(raw_data(", depth + 2)
								edit_close(&r.edits, fv.value.end.offset, "))", depth + 2)
								inc_rule(r.stats, "cstring_const_field_cast")
							}
							if eff_ti.kind == .Tick && fid.name == "_nsec" {
								edit_replace(&r.edits, fid.pos.offset, fid.end.offset, "nanoseconds", depth + 2)
								inc_rule(r.stats, "tick_nsec_to_nanoseconds")
							} else if eff_ti.kind == .Source_Place && fid.name == "file_path" {
								edit_replace(&r.edits, fid.pos.offset, fid.end.offset, "file", depth + 2)
								inc_rule(r.stats, "source_place_file_path_to_file")
							}
							continue
						}
					}
					visit_expr(r, elem, false, false, depth + 1)
					if eff_ti.pkg_dir == BUILTIN_VULKAN_PKG && fv.value != nil {
						if is_string_const_expr(r, fv.value) {
							switch fid.name {
							case "pLayerName", "pSettingName", "pApplicationName", "pEngineName", "pName":
								edit_open(&r.edits, fv.value.pos.offset, "cstring(raw_data(", depth + 2)
								edit_close(&r.edits, fv.value.end.offset, "))", depth + 2)
								inc_rule(r.stats, "cstring_const_field_cast")
							}
						} else if is_bool_expr(fv.value) {
							switch fid.name {
							case "depthTestEnable", "depthWriteEnable", "depthBoundsTestEnable", "stencilTestEnable",
							     "primitiveRestartEnable", "rasterizerDiscardEnable", "depthClampEnable", "depthBiasEnable",
							     "blendEnable", "logicOpEnable", "sampleShadingEnable", "alphaToCoverageEnable",
							     "alphaToOneEnable", "anisotropyEnable", "compareEnable", "unnormalizedCoordinates":
								edit_open(&r.edits, fv.value.pos.offset, "b32(", depth + 2)
								edit_close(&r.edits, fv.value.end.offset, ")", depth + 2)
								inc_rule(r.stats, "vk_bool_field_to_b32")
							}
						}
					}
					if eff_ti.kind == .Tick && fid.name == "_nsec" {
						edit_replace(&r.edits, fid.pos.offset, fid.end.offset, "nanoseconds", depth + 2)
						inc_rule(r.stats, "tick_nsec_to_nanoseconds")
					} else if eff_ti.kind == .Source_Place && fid.name == "file_path" {
						edit_replace(&r.edits, fid.pos.offset, fid.end.offset, "file", depth + 2)
						inc_rule(r.stats, "source_place_file_path_to_file")
					}
					continue
				}
			}
			visit_expr(r, elem, false, false, depth + 1)
			if is_f16_type_info(r.enclosing_comp_elem_ti) && !is_f16_type_info(infer_expr(r, elem)) {
				u_el := unwrap_parens(elem)
				is_num_lit := false
				if bl, is_bl := u_el.derived_expr.(^ast.Basic_Lit); is_bl && (bl.tok.kind == .Integer || bl.tok.kind == .Float) {
					is_num_lit = true
				} else if ue, is_ue := u_el.derived_expr.(^ast.Unary_Expr); is_ue && (ue.op.kind == .Sub || ue.op.kind == .Add) && ue.expr != nil {
					if ubl, is_ubl := unwrap_parens(ue.expr).derived_expr.(^ast.Basic_Lit); is_ubl && (ubl.tok.kind == .Integer || ubl.tok.kind == .Float) {
						is_num_lit = true
					}
				}
				if is_num_lit {
					math_alias := use_auto_import(r, .Math)
					open_s := rewriter_owned(r, fmt.aprintf("%s.f32_to_f16(f32(", math_alias))
					edit_open(&r.edits, elem.pos.offset, open_s, depth + 2)
					edit_close(&r.edits, elem.end.offset, "))", depth + 2)
					inc_rule(r.stats, "f16_comp_lit_elem")
				}
			}
			if is_string_const_expr(r, elem) {
				need_cstr := r.enclosing_comp_elem_ti.type_name == "cstring" || r.enclosing_comp_elem_ti.raw_type == "cstring"
				if !need_cstr && len(eff_ti.type_name) > 0 {
					if si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, eff_ti.type_name, eff_ti.pkg_dir); sok && si != nil {
						has_cstr, has_str := false, false
						for _, fti in si.fields {
							if fti.type_name == "cstring" || fti.raw_type == "cstring" do has_cstr = true
							if fti.kind == .String do has_str = true
						}
						if has_cstr && !has_str do need_cstr = true
					}
				}
				if need_cstr {
					edit_open(&r.edits, elem.pos.offset, "cstring(raw_data(", depth + 2)
					edit_close(&r.edits, elem.end.offset, "))", depth + 2)
					inc_rule(r.stats, "cstring_const_elem_cast")
				}
			}
			if eff_ti.type_name == "Allocator" && elem_idx == 0 && !is_already_rawptr_proc_expr(r, elem) {
				ptxt := strings.trim_space(edits_apply_range(r.src, elem.pos.offset, elem.end.offset, &r.edits, context.temp_allocator))
				if !strings.has_prefix(ptxt, "transmute(") {
					if strings.contains(ptxt, "-> ([]u8, bool)") {
						edit_open(&r.edits, elem.pos.offset, "transmute(rawptr)", depth + 2)
					} else {
						mem_alias := use_auto_import(r, .Memory)
						edit_discard_range(&r.edits, elem.pos.offset, elem.end.offset)
						rep := rewriter_owned(r, fmt.aprintf("transmute(rawptr)(proc(_d: rawptr, _m: %s.Allocator_Mode, _sz, _al: int, _old: rawptr, _osz: int) -> ([]u8, bool) {{ _b, _e := %s(_d, _m, _sz, _al, _old, _osz); return _b, _e == .None }})", mem_alias, ptxt))
						edit_replace(&r.edits, elem.pos.offset, elem.end.offset, rep, depth + 2)
					}
					inc_rule(r.stats, "allocator_lit_procedure_rawptr")
				}
			}
		}

	case ^ast.Tag_Expr:
		visit_expr(r, e.expr, in_type_pos, in_control_header, depth + 1)

	case ^ast.Unary_Expr:
		if idx, map_ti, is_ptr_idx := extract_map_addr_index(r, e); is_ptr_idx {
			rewrite_map_addr_index(r, e, idx, map_ti, false, depth)
			return
		}
		visit_expr(r, e.expr, in_type_pos, in_control_header, depth + 1)

	case ^ast.Binary_Expr:
		if e.op.kind == .In || e.op.kind == .Not_In {
			rhs_ti := infer_expr(r, e.right)
			if rhs_ti.kind == .Map {
				visit_expr(r, e.left, false, false, depth + 1)
				visit_expr(r, e.right, false, false, depth + 1)
				key_txt := edits_apply_range(r.src, e.left.pos.offset, e.left.end.offset, &r.edits, context.temp_allocator)
				ptr_txt := ptr_arg_text(r, e.right, rhs_ti)
				coll := use_auto_import(r, .Collections)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if e.op.kind == .In {
					rep = rewriter_owned(r, fmt.aprintf("%s.map_alloc_has(%s, %s)", coll, ptr_txt, key_txt))
					inc_rule(r.stats, "map_in")
				} else {
					rep = rewriter_owned(r, fmt.aprintf("!%s.map_alloc_has(%s, %s)", coll, ptr_txt, key_txt))
					inc_rule(r.stats, "map_not_in")
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				return
			}
			if rhs_ti.kind == .Json_Object {
				visit_expr(r, e.left, false, false, depth + 1)
				visit_expr(r, e.right, false, false, depth + 1)
				key_txt := edits_apply_range(r.src, e.left.pos.offset, e.left.end.offset, &r.edits, context.temp_allocator)
				ptr_txt := ptr_arg_text(r, e.right, rhs_ti)
				json_alias := use_auto_import(r, .Json)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if e.op.kind == .In {
					rep = rewriter_owned(r, fmt.aprintf("%s.object_has(%s, %s)", json_alias, ptr_txt, key_txt))
					inc_rule(r.stats, "json_object_in")
				} else {
					rep = rewriter_owned(r, fmt.aprintf("!%s.object_has(%s, %s)", json_alias, ptr_txt, key_txt))
					inc_rule(r.stats, "json_object_not_in")
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				return
			}
			if posix_alias, has_posix := first_posix_alias(r); has_posix && is_pollfd_revents_expr(r, e.right) {
				if ise, is_ise := unwrap_parens(e.left).derived_expr.(^ast.Implicit_Selector_Expr); is_ise && ise.field != nil {
					if flag_txt, fok := poll_flag_text(posix_alias, ise.field.name); fok {
						visit_expr(r, e.right, false, false, depth + 1)
						rhs_txt := edits_apply_range(r.src, e.right.pos.offset, e.right.end.offset, &r.edits, context.temp_allocator)
						edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
						cmp_op := "!=" if e.op.kind == .In else "=="
						rep := rewriter_owned(r, fmt.aprintf("((%s & %s) %s 0)", rhs_txt, flag_txt, cmp_op))
						edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
						inc_rule(r.stats, "posix_pollfd_revents_in")
						return
					}
				}
			}
		}
		if e.op.kind == .And {
			if posix_alias, has_posix := first_posix_alias(r); has_posix && is_pollfd_revents_expr(r, e.left) {
				if cl, is_cl := unwrap_parens(e.right).derived_expr.(^ast.Comp_Lit); is_cl {
					if mask, mok := poll_comp_lit_to_mask(cl, posix_alias); mok {
						visit_expr(r, e.left, false, in_control_header, depth + 1)
						edit_replace(&r.edits, cl.pos.offset, cl.end.offset, rewriter_owned(r, strings.clone(mask)), depth + 1)
						inc_rule(r.stats, "posix_pollfd_revents_mask")
						return
					}
				}
			}
		}
		// Rewrite `ODIN_PLATFORM_SUBTARGET == .Android` / `!= .Android` (and `.Default`) cleanly
		// because desktop Linux/Windows Formula targets always have the default platform subtarget.
		if e.op.kind == .Cmp_Eq || e.op.kind == .Not_Eq {
			is_subtarget_ident :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
				id, ok := unwrap_parens(expr).derived_expr.(^ast.Ident)
				if !ok || id.name != "ODIN_PLATFORM_SUBTARGET" do return false
				if !is_builtin_unshadowed(r, id.name) do return false
				return !(r.pkg != nil && id.name in r.pkg.top_names)
			}
			peer: ^ast.Expr
			if is_subtarget_ident(r, e.left) {
				peer = e.right
			} else if is_subtarget_ident(r, e.right) {
				peer = e.left
			}
			if peer != nil {
				is_default := false
				if isel, is_isel := unwrap_parens(peer).derived_expr.(^ast.Implicit_Selector_Expr); is_isel && isel.field != nil {
					is_default = isel.field.name == "Default"
				}
				res := is_default if e.op.kind == .Cmp_Eq else !is_default
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "true" if res else "false", depth)
				inc_rule(r.stats, "odin_platform_subtarget_cmp")
				return
			}
		}
		// Rewrite `err != .None` / `err == .None` / `err != nil` / `err == nil` on tracked `json.Parse_Error`
		// because Formula's `json.Parse_Error` is a struct whose enum status is `.kind`.
		// Also rewrite `err != nil` / `err == nil` on tracked `Allocator_Error` enum -> `.None`.
		if e.op.kind == .Cmp_Eq || e.op.kind == .Not_Eq {
			lhs_ti := infer_expr(r, e.left)
			if lhs_ti.kind == .Json_Parse_Error && (is_dot_none_expr(e.right) || is_nil_ident_expr(e.right)) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				edit_close(&r.edits, e.left.end.offset, ".kind", depth)
				if is_nil_ident_expr(e.right) {
					edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, ".None", depth)
				} else {
					visit_expr(r, e.right, false, in_control_header, depth + 1)
				}
				inc_rule(r.stats, "json_parse_error_cmp")
				return
			}
			if is_nil_compared_enum(lhs_ti) && is_nil_ident_expr(e.right) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, ".None", depth)
				inc_rule(r.stats, "allocator_error_nil_to_none")
				return
			}
			if lhs_ti.pkg_dir == BUILTIN_LINUX_PKG && lhs_ti.type_name == "Errno" && is_nil_ident_expr(e.right) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, ".NONE", depth)
				inc_rule(r.stats, "linux_errno_nil_to_none")
				return
			}
			if lhs_ti.kind == .Bool_Ok && is_nil_ident_expr(e.right) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				ok_txt := edits_apply_range(r.src, e.left.pos.offset, e.left.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(ok_txt) if e.op.kind == .Cmp_Eq else fmt.aprintf("!%s", ok_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_write_bool_nil_cmp")
				return
			}
			// Lower `ODIN_OPTIMIZATION_MODE == .Speed` -> `false`, `!= .Speed` -> `true` (default unoptimized).
			if lid, is_lid := unwrap_parens(e.left).derived_expr.(^ast.Ident); is_lid && lid.name == "ODIN_OPTIMIZATION_MODE" && is_builtin_unshadowed(r, "ODIN_OPTIMIZATION_MODE") {
				if rise, is_rise := unwrap_parens(e.right).derived_expr.(^ast.Implicit_Selector_Expr); is_rise && rise.field != nil {
					is_none := rise.field.name == "None"
					res_b := is_none if e.op.kind == .Cmp_Eq else !is_none
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "true" if res_b else "false", depth)
					inc_rule(r.stats, "odin_optimization_mode_cmp")
					return
				}
			}
			// Lower `err == .Timeout` / `err != .Timeout` on `socket.Socket_Error` (net.* returns) -> `.Timed_Out`.
			if lhs_ti.type_name == "socket.Socket_Error" || (lhs_ti.pkg_dir == BUILTIN_NET_PKG && (lhs_ti.type_name == "TCP_Recv_Error" || lhs_ti.type_name == "TCP_Send_Error" || lhs_ti.type_name == "Network_Error" || lhs_ti.type_name == "Dial_Error" || lhs_ti.type_name == "Accept_Error")) {
				if rise, is_rise := unwrap_parens(e.right).derived_expr.(^ast.Implicit_Selector_Expr); is_rise && rise.field != nil && rise.field.name == "Timeout" {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					edit_replace(&r.edits, rise.field.pos.offset, rise.field.end.offset, "Timed_Out", depth)
					inc_rule(r.stats, "net_error_timeout_to_timed_out")
					return
				}
			}
			if !lhs_ti.is_ptr && (lhs_ti.kind == .Map || lhs_ti.kind == .Dynamic_Array || lhs_ti.kind == .Json_Object) && is_nil_ident_expr(e.right) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				base_txt := postfix_base_text(r, e.left)
				field_name := "entries" if (lhs_ti.kind == .Map || lhs_ti.kind == .Json_Object) else "data"
				op_txt := "==" if e.op.kind == .Cmp_Eq else "!="
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s.%s %s nil)", base_txt, field_name, op_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "map_nil_cmp" if lhs_ti.kind != .Dynamic_Array else "dynamic_array_nil_cmp")
				return
			}
			if !lhs_ti.is_ptr && lhs_ti.kind == .String && lhs_ti.is_distinct {
				if rbl, is_rbl := unwrap_parens(e.right).derived_expr.(^ast.Basic_Lit); is_rbl && rbl.tok.kind == .String {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					visit_expr(r, e.right, false, in_control_header, depth + 1)
					edit_open(&r.edits, e.left.pos.offset, "string(", depth)
					edit_close(&r.edits, e.left.end.offset, ")", depth)
					inc_rule(r.stats, "distinct_string_lit_cmp")
					return
				}
			}
			rhs_ti := infer_expr(r, e.right)
			if !rhs_ti.is_ptr && rhs_ti.kind == .String && rhs_ti.is_distinct {
				if lbl, is_lbl := unwrap_parens(e.left).derived_expr.(^ast.Basic_Lit); is_lbl && lbl.tok.kind == .String {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					visit_expr(r, e.right, false, in_control_header, depth + 1)
					edit_open(&r.edits, e.right.pos.offset, "string(", depth)
					edit_close(&r.edits, e.right.end.offset, ")", depth)
					inc_rule(r.stats, "distinct_string_lit_cmp")
					return
				}
			}
			if rhs_ti.kind == .Json_Parse_Error && (is_dot_none_expr(e.left) || is_nil_ident_expr(e.left)) {
				if is_nil_ident_expr(e.left) {
					edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, ".None", depth)
				} else {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
				}
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				edit_close(&r.edits, e.right.end.offset, ".kind", depth)
				inc_rule(r.stats, "json_parse_error_cmp")
				return
			}
			if is_nil_compared_enum(rhs_ti) && is_nil_ident_expr(e.left) {
				edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, ".None", depth)
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				inc_rule(r.stats, "allocator_error_nil_to_none")
				return
			}
			if rhs_ti.pkg_dir == BUILTIN_LINUX_PKG && rhs_ti.type_name == "Errno" && is_nil_ident_expr(e.left) {
				edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, ".NONE", depth)
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				inc_rule(r.stats, "linux_errno_nil_to_none")
				return
			}
			if rhs_ti.kind == .Bool_Ok && is_nil_ident_expr(e.left) {
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				ok_txt := edits_apply_range(r.src, e.right.pos.offset, e.right.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(ok_txt) if e.op.kind == .Cmp_Eq else fmt.aprintf("!%s", ok_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_write_bool_nil_cmp")
				return
			}
			if !rhs_ti.is_ptr && (rhs_ti.kind == .Map || rhs_ti.kind == .Dynamic_Array) && is_nil_ident_expr(e.left) {
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				base_txt := postfix_base_text(r, e.right)
				field_name := "entries" if rhs_ti.kind == .Map else "data"
				op_txt := "==" if e.op.kind == .Cmp_Eq else "!="
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s.%s %s nil)", base_txt, field_name, op_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "map_nil_cmp" if rhs_ti.kind == .Map else "dynamic_array_nil_cmp")
				return
			}
			if len(r.posix_aliases) > 0 {
				if is_posix_pipe_call(r, e.left) && is_dot_ok_expr(e.right) {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, "0", depth)
					inc_rule(r.stats, "posix_pipe_ok_to_zero")
					return
				}
				if is_posix_pipe_call(r, e.right) && is_dot_ok_expr(e.left) {
					edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, "0", depth)
					visit_expr(r, e.right, false, in_control_header, depth + 1)
					inc_rule(r.stats, "posix_pipe_ok_to_zero")
					return
				}
				if is_pollfd_revents_expr(r, e.left) && is_empty_comp_lit(e.right) {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, "0", depth)
					inc_rule(r.stats, "posix_pollfd_revents_zero")
					return
				}
				if is_pollfd_revents_expr(r, e.right) && is_empty_comp_lit(e.left) {
					edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, "0", depth)
					visit_expr(r, e.right, false, in_control_header, depth + 1)
					inc_rule(r.stats, "posix_pollfd_revents_zero")
					return
				}
			}
		}
		// Resolve `auto_cast` in comparisons using the peer operand's inferred type
		// (e.g. `old.sa_handler == auto_cast posix.SIG_DFL`), and map `log.Level` `.Fatal` -> `.Silent`.
		if is_cmp_binary_op(e.op.kind) {
			if infer_expr(r, e.left).type_name == "Allocator_Mode" && rewrite_allocator_mode_variant(r, e.right, depth) {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				return
			}
			if infer_expr(r, e.right).type_name == "Allocator_Mode" && rewrite_allocator_mode_variant(r, e.left, depth) {
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				return
			}
			if is_dot_fatal_expr(e.right) && infer_expr(r, e.left).type_name == "log.Level" {
				visit_expr(r, e.left, false, in_control_header, depth + 1)
				edit_replace(&r.edits, e.right.pos.offset, e.right.end.offset, ".Silent", depth)
				inc_rule(r.stats, "log_level_fatal_to_silent")
				return
			}
			if is_dot_fatal_expr(e.left) && infer_expr(r, e.right).type_name == "log.Level" {
				edit_replace(&r.edits, e.left.pos.offset, e.left.end.offset, ".Silent", depth)
				visit_expr(r, e.right, false, in_control_header, depth + 1)
				inc_rule(r.stats, "log_level_fatal_to_silent")
				return
			}
			if ac, is_ac := unwrap_auto_cast(e.right); is_ac {
				lhs_ti := infer_expr(r, e.left)
				if target, tok := normalize_auto_cast_type(r, lhs_ti); tok {
					visit_expr(r, e.left, false, in_control_header, depth + 1)
					rewrite_auto_cast_with_target(r, ac, target, depth + 1)
					return
				}
			}
			if ac, is_ac := unwrap_auto_cast(e.left); is_ac {
				rhs_ti := infer_expr(r, e.right)
				if target, tok := normalize_auto_cast_type(r, rhs_ti); tok {
					rewrite_auto_cast_with_target(r, ac, target, depth + 1)
					visit_expr(r, e.right, false, in_control_header, depth + 1)
					return
				}
			}
		}
		visit_expr(r, e.left, false, in_control_header, depth + 1)
		visit_expr(r, e.right, false, in_control_header, depth + 1)

	case ^ast.Paren_Expr:
		// Formula's parse_primary treats `([N]T{...` as a standalone parenthesized compound literal
		// and immediately expects `)` after `}`. Visit children first so inner `edit_discard_range`
		// never removes the outer wrapper, then wrap the leftmost array Comp_Lit in `(...)`
		// unless the binary expression itself was rewritten to a map membership call.
		visit_expr(r, e.expr, in_type_pos, false, depth + 1)
		if e.expr != nil {
			if bin, is_bin := e.expr.derived_expr.(^ast.Binary_Expr); is_bin {
				rhs_kind := infer_expr(r, bin.right).kind
				rewritten_map_in := (bin.op.kind == .In || bin.op.kind == .Not_In) &&
					(rhs_kind == .Map || rhs_kind == .Json_Object)
				if !rewritten_map_in {
					if cl := leftmost_array_comp_lit(e.expr); cl != nil {
						edit_open(&r.edits, cl.pos.offset, "(", depth)
						edit_close(&r.edits, cl.end.offset, ")", depth)
						inc_rule(r.stats, "paren_array_comp_lit_in_binary")
					}
				}
			}
		}

	case ^ast.Selector_Expr:
		// Rewrite `runtime.global_default_temp_allocator_data.arena.total_used` -> `0`,
		// and `<vmem_arena>.total_used` -> sum of `used` across `Growing_Arena_Block` chain.
		if e.field != nil && e.field.name == "total_used" {
			if se1, ok1 := e.expr.derived_expr.(^ast.Selector_Expr); ok1 && se1.field != nil && se1.field.name == "arena" {
				if se2, ok2 := se1.expr.derived_expr.(^ast.Selector_Expr); ok2 && se2.field != nil && se2.field.name == "global_default_temp_allocator_data" {
					if pid, ok3 := se2.expr.derived_expr.(^ast.Ident); ok3 && pid.name in r.runtime_aliases && !scope_has_local(&r.scopes, pid.name) {
						edit_replace(&r.edits, e.pos.offset, e.end.offset, "0", depth)
						inc_rule(r.stats, "runtime_temp_allocator_total_used")
						return
					}
				}
			}
			base_ti := infer_expr(r, e.expr)
			if base_ti.pkg_dir == BUILTIN_VIRTUAL_PKG && base_ti.type_name == "Arena" {
				visit_expr(r, e.expr, false, false, depth + 1)
				base_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_p: rawptr) -> int {{ _B :: struct {{ prev: rawptr, cap: int, used: int }}; _tot := 0; _cur := _p; for _cur != nil {{ _b := (^_B)(_cur); _tot += _b.used; _cur = _b.prev }}; return _tot }})(rawptr((%s).current))",
					base_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "virtual_arena_total_used")
				return
			}
		}
		// Rewrite `json.Error.None` -> `json.Parse_Error{}` (Formula's `json.parse_value` returns `Parse_Error` struct).
		if e.field != nil && e.field.name == "None" {
			if inner_se, is_ise := e.expr.derived_expr.(^ast.Selector_Expr); is_ise && inner_se.field != nil && inner_se.field.name == "Error" {
				if pkg_id, is_pid := inner_se.expr.derived_expr.(^ast.Ident); is_pid && pkg_id.name in r.json_aliases && !scope_has_local(&r.scopes, pkg_id.name) {
					rep := rewriter_owned(r, fmt.aprintf("%s.Parse_Error{{}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "json_error_none")
					return
				}
			}
		}
		// Keep `context.temp_allocator` / `ctx.temp_allocator` intact (provided via `#add_context temp_allocator: Allocator` in `formula:os`).
		if e.field != nil && e.field.name == "temp_allocator" {
			if is_context_expr(e.expr) {
				_ = use_auto_import(r, .Os)
				return
			}
			if infer_expr(r, e.expr).type_name == "Context" {
				visit_expr(r, e.expr, false, false, depth + 1)
				_ = use_auto_import(r, .Os)
				return
			}
		}
		if pkg_id, is_id := e.expr.derived_expr.(^ast.Ident); is_id && e.field != nil && !scope_has_local(&r.scopes, pkg_id.name) {
			if pkg_id.name in r.xlib_aliases && e.field.name == "IS_SUPPORTED" {
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "false", depth)
				inc_rule(r.stats, "xlib_is_supported_false")
				return
			}
			if pkg_id.name in r.builtin_aliases {
				edit_replace(&r.edits, e.pos.offset, e.field.pos.offset, "", depth)
				inc_rule(r.stats, "strip_builtin_qualifier")
				check_identifier_collision(r, e.field, depth + 1)
				return
			}
			if pkg_id.name in r.runtime_aliases {
				if e.field.name == "Allocator" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "Allocator", depth)
					inc_rule(r.stats, "runtime_allocator_to_prelude")
					return
				}
				if e.field.name == "Logger" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "Logger", depth)
					inc_rule(r.stats, "runtime_logger_to_prelude")
					return
				}
				if e.field.name == "Context" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "Context", depth)
					inc_rule(r.stats, "runtime_context_to_prelude")
					return
				}
				if e.field.name == "Allocator_Mode" {
					mem_alias := use_auto_import(r, .Memory)
					rep := rewriter_owned(r, fmt.aprintf("%s.Allocator_Mode", mem_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_allocator_mode_to_memory")
					return
				}
				if e.field.name == "Allocator_Error" {
					mem_alias := use_auto_import(r, .Memory)
					rep := rewriter_owned(r, fmt.aprintf("%s.Allocator_Error", mem_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_allocator_error_to_memory")
					return
				}
				if e.field.name == "Source_Code_Location" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "Source_Place", depth)
					inc_rule(r.stats, "runtime_source_loc_to_source_place")
					return
				}
				if e.field.name == "Logger_Level" {
					log_alias := use_auto_import(r, .Log)
					rep := rewriter_owned(r, fmt.aprintf("%s.Level", log_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_logger_level_to_log")
					return
				}
				if e.field.name == "Logger_Options" {
					log_alias := use_auto_import(r, .Log)
					rep := rewriter_owned(r, fmt.aprintf("%s.Options", log_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_logger_options_to_log")
					return
				}
				if e.field.name == "Odin_OS_Type" {
					tgt := use_auto_import(r, .Target)
					rep := rewriter_owned(r, fmt.aprintf("%s.Os", tgt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_odin_os_type_to_target")
					return
				}
				if e.field.name == "Odin_Arch_Type" {
					tgt := use_auto_import(r, .Target)
					rep := rewriter_owned(r, fmt.aprintf("%s.Arch", tgt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_odin_arch_type_to_target")
					return
				}
				if e.field.name == "Odin_Endian_Type" {
					tgt := use_auto_import(r, .Target)
					rep := rewriter_owned(r, fmt.aprintf("%s.Endian", tgt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_odin_endian_type_to_target")
					return
				}
				if e.field.name == "Raw_Dynamic_Array" && in_type_pos {
					coll := use_auto_import(r, .Collections)
					rep := rewriter_owned(r, fmt.aprintf("%s.Array(u8)", coll))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_raw_dynamic_array_type")
					return
				}
				if e.field.name == "Raw_Slice" && in_type_pos {
					r.used_raw_slice = true
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Raw_Slice", depth)
					inc_rule(r.stats, "runtime_raw_slice_type")
					return
				}
				if e.field.name == "type_info_base" {
					ref_alias := use_auto_import(r, .Reflect)
					rep := rewriter_owned(r, fmt.aprintf("%s.type_info_base", ref_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_type_info_base_to_reflect")
					return
				}
				if e.field.name == "Type_Info" || strings.has_prefix(e.field.name, "Type_Info_") {
					ref_alias := use_auto_import(r, .Reflect)
					rep := rewriter_owned(r, fmt.aprintf("%s.%s", ref_alias, e.field.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_type_info_to_reflect")
					return
				}
				if e.field.name == "panic_allocator_proc" {
					mem := use_auto_import(r, .Memory)
					rep := rewriter_owned(r, fmt.aprintf("(proc(_: rawptr, _: %s.Allocator_Mode, _: int, _: int, _: rawptr, _: int) -> ([]u8, bool) {{ assert(false, \"panic allocator\"); return nil, false }})", mem))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_panic_allocator_proc")
					return
				}
				if e.field.name == "Default_Temp_Allocator" {
					os_alias := use_auto_import(r, .Os)
					rep := rewriter_owned(r, fmt.aprintf("%s.Growing_Arena", os_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_default_temp_allocator_to_os")
					return
				}
				if e.field.name == "default_temp_allocator_proc" {
					os_alias := use_auto_import(r, .Os)
					rep := rewriter_owned(r, fmt.aprintf("transmute(rawptr)%s.growing_arena_allocator_proc", os_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_default_temp_allocator_proc_to_os")
					return
				}
				if e.field.name == "NO_DEFAULT_TEMP_ALLOCATOR" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "true", depth)
					inc_rule(r.stats, "runtime_no_default_temp_allocator_true")
					return
				}
				if mapped, ok := map_runtime_arena_name(e.field.name); ok {
					os_alias := use_auto_import(r, .Os)
					rep := rewriter_owned(r, fmt.aprintf("%s.%s", os_alias, mapped))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "runtime_arena_to_os")
					return
				}
			}
			if pkg_id.name in r.mem_aliases {
				if e.field.name == "Allocator" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "Allocator", depth)
					inc_rule(r.stats, "mem_allocator_to_prelude")
					return
				}
				if e.field.name == "Tracking_Allocator" {
					r.used_tracking_allocator = true
					_ = use_auto_import(r, .Collections)
					_ = use_auto_import(r, .Memory)
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin2fm_Tracking_Allocator", depth)
					inc_rule(r.stats, "mem_tracking_allocator")
					return
				}
				if e.field.name == "tracking_allocator_bad_free_callback_add_to_array" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "nil", depth)
					inc_rule(r.stats, "mem_tracking_allocator")
					return
				}
				if e.field.name == "tracking_allocator_proc" {
					r.used_tracking_allocator = true
					_ = use_auto_import(r, .Collections)
					_ = use_auto_import(r, .Memory)
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "transmute(rawptr)_odin2fm_tracking_allocator_proc", depth)
					inc_rule(r.stats, "mem_tracking_allocator")
					return
				}
				switch e.field.name {
				case "Byte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "1", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Kilobyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "1024", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Megabyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1024 * 1024)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Gigabyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1024 * 1024 * 1024)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Terabyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1024 * 1024 * 1024 * 1024)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Petabyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1024 * 1024 * 1024 * 1024 * 1024)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Exabyte":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1024 * 1024 * 1024 * 1024 * 1024 * 1024)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Kilobyte_SI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "1000", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Megabyte_SI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1000 * 1000)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Gigabyte_SI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1000 * 1000 * 1000)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				case "Terabyte_SI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "(1000 * 1000 * 1000 * 1000)", depth)
					inc_rule(r.stats, "mem_size_const")
					return
				}
				if mapped, ok := map_mem_dynamic_arena_name(e.field.name); ok {
					os_alias := use_auto_import(r, .Os)
					rep := rewriter_owned(r, fmt.aprintf("%s.%s", os_alias, mapped))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "mem_dynamic_arena_to_os")
					return
				}
			}
			if pkg_id.name in r.sync_aliases && e.field.name == "Barrier" {
				r.used_sync_barrier = true
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin2fm_Barrier", depth)
				inc_rule(r.stats, "sync_barrier")
				return
			}
			if pkg_id.name in r.rand_aliases && e.field.name == "Default_Random_State" {
				edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Generator", depth)
				inc_rule(r.stats, "rand_state_to_generator")
				return
			}
			if pkg_id.name in r.filepath_aliases && e.field.name == "SEPARATOR_STRING" {
				tgt := use_auto_import(r, .Target)
				rep := rewriter_owned(r, fmt.aprintf("(\"\\\\\" #if %s.OS == .Windows else \"/\")", tgt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "filepath_separator_string")
				return
			}
			if pkg_id.name in r.log_aliases && e.field.name == "Logger" {
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "Logger", depth)
				inc_rule(r.stats, "runtime_logger_to_prelude")
				return
			}
			if pkg_id.name in r.base64_aliases {
				switch e.field.name {
				case "Error":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Encoding_Error", depth)
					inc_rule(r.stats, "base64_error_to_encoding_error")
					return
				case "ENC_URL_TABLE", "DEC_URL_TABLE":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "true", depth)
					inc_rule(r.stats, "base64_table_const")
					return
				case "ENC_TABLE", "DEC_TABLE":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "false", depth)
					inc_rule(r.stats, "base64_table_const")
					return
				}
			}
			if pkg_id.name in r.sha1_aliases {
				switch e.field.name {
				case "Context":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Sha1_State", depth)
					inc_rule(r.stats, "sha1_symbol")
					return
				case "DIGEST_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SHA1_DIGEST_SIZE", depth)
					inc_rule(r.stats, "sha1_symbol")
					return
				case "BLOCK_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SHA1_BLOCK_SIZE", depth)
					inc_rule(r.stats, "sha1_symbol")
					return
				}
			}
			if pkg_id.name in r.md5_aliases {
				switch e.field.name {
				case "Context":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Md5_State", depth)
					inc_rule(r.stats, "md5_symbol")
					return
				case "DIGEST_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "MD5_DIGEST_SIZE", depth)
					inc_rule(r.stats, "md5_symbol")
					return
				case "BLOCK_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "MD5_BLOCK_SIZE", depth)
					inc_rule(r.stats, "md5_symbol")
					return
				}
			}
			if pkg_id.name in r.sha2_aliases {
				switch e.field.name {
				case "Context_256":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Sha256_State", depth)
					inc_rule(r.stats, "sha2_symbol")
					return
				case "DIGEST_SIZE_256":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SHA256_DIGEST_SIZE", depth)
					inc_rule(r.stats, "sha2_symbol")
					return
				case "BLOCK_SIZE_256":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SHA256_BLOCK_SIZE", depth)
					inc_rule(r.stats, "sha2_symbol")
					return
				}
			}
			if pkg_id.name in r.crypto_hash_aliases {
				if e.field.name == "Context" {
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Sha256_State", depth)
					inc_rule(r.stats, "crypto_hash_symbol")
					return
				}
			}
			if pkg_id.name in r.ed25519_aliases {
				switch e.field.name {
				case "Private_Key":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Ed25519_Seed", depth)
					inc_rule(r.stats, "ed25519_symbol")
					return
				case "Public_Key":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Ed25519_Public_Key", depth)
					inc_rule(r.stats, "ed25519_symbol")
					return
				case "PUBLIC_KEY_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "ED25519_PUBLIC_KEY_SIZE", depth)
					inc_rule(r.stats, "ed25519_symbol")
					return
				case "PRIVATE_KEY_SIZE", "SEED_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "ED25519_SEED_SIZE", depth)
					inc_rule(r.stats, "ed25519_symbol")
					return
				case "SIGNATURE_SIZE":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "ED25519_SIGNATURE_SIZE", depth)
					inc_rule(r.stats, "ed25519_symbol")
					return
				}
			}
			if pkg_id.name in r.io_aliases && e.field.name == "Writer" {
				record_flag(r.stats, r.filename, e.pos, "io_writer_unmapped", r.src[e.pos.offset:e.end.offset])
			}
			if pkg_id.name in r.virtual_aliases {
				if mapped, ok := map_virtual_arena_name(e.field.name); ok {
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, mapped, depth)
					inc_rule(r.stats, "virtual_arena_to_growing")
					return
				}
				if mapped, ok := map_virtual_vmem_name(e.field.name); ok {
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, mapped, depth)
					inc_rule(r.stats, "virtual_vmem_to_os")
					return
				}
			}
			if e.field.name == "Context" && r.pkg != nil && r.pkg.project != nil {
				if target_dir, has_dir := r.import_pkg_dirs[pkg_id.name]; has_dir {
					if epkg, has_epkg := r.pkg.project.packages_by_dir[target_dir]; has_epkg && epkg != nil && epkg.renames_pkg_context {
						edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "_Pkg_Context", depth)
						inc_rule(r.stats, "rename_pkg_context_ref")
						return
					}
				}
			}
			if pkg_id.name in r.math_aliases {
				switch e.field.name {
				case "PI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "3.14159265358979323846", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "TAU":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "6.28318530717958647692", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "HALF_PI":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "1.57079632679489661923", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "E":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "2.71828182845904523536028747135266250", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "LN2":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "0.693147180559945309417232121458176568", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "LN10":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "2.30258509299404568401799145468436421", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "DEG_PER_RAD":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "57.2957795130823208767981548141051703", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				case "RAD_PER_DEG":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "0.0174532925199432957692369076848861271", depth)
					inc_rule(r.stats, "math_untyped_const")
					return
				}
			}
			if pkg_id.name in r.json_aliases && e.field.name == "Error" {
				edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Parse_Error", depth)
				inc_rule(r.stats, "json_error_type")
				return
			}
			if pkg_id.name in r.os_aliases {
				switch e.field.name {
				case "Permissions_Execute_All":
					rep := rewriter_owned(r, fmt.aprintf("%s.Permissions{{.Execute_User, .Execute_Group, .Execute_Other}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_permissions_const")
					return
				case "Permissions_Read_All":
					rep := rewriter_owned(r, fmt.aprintf("%s.Permissions{{.Read_User, .Read_Group, .Read_Other}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_permissions_const")
					return
				case "Permissions_Write_All":
					rep := rewriter_owned(r, fmt.aprintf("%s.Permissions{{.Write_User, .Write_Group, .Write_Other}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_permissions_const")
					return
				case "Permissions_Read_Write_All":
					rep := rewriter_owned(r, fmt.aprintf("%s.Permissions{{.Read_User, .Write_User, .Read_Group, .Write_Group, .Read_Other, .Write_Other}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_permissions_const")
					return
				case "O_RDONLY":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Read}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_WRONLY":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Write}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_RDWR":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Read, .Write}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_CREATE":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Create}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_TRUNC":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Trunc}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_APPEND":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Append}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_EXCL":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Excl}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_NONBLOCK":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Non_Blocking}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				case "O_INHERITABLE":
					rep := rewriter_owned(r, fmt.aprintf("%s.File_Flags{{.Inheritable}}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "os_file_flag_const")
					return
				}
			}
			if pkg_id.name in r.linux_aliases {
				if e.field.name == "Fd" {
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "i32", depth)
					inc_rule(r.stats, "linux_fd_to_i32")
					return
				}
				switch e.field.name {
				case "SYS_close":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SYS_CLOSE", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_socket":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SYS_SOCKET", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_openat":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SYS_OPENAT", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_prctl":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SYS_PRCTL", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_setrlimit":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "SYS_SETRLIMIT", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_socketpair":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "uintptr(53)", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_unlinkat":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "uintptr(263)", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_io_uring_setup":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "uintptr(425)", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_landlock_create_ruleset":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "uintptr(444)", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				case "SYS_landlock_restrict_self":
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "uintptr(446)", depth)
					inc_rule(r.stats, "linux_sys_const")
					return
				}
			}
			if pkg_id.name in r.tokenizer_aliases {
				switch e.field.name {
				case "Tokenizer":
					r.used_odin_tokenizer = true
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin_Tokenizer", depth)
					inc_rule(r.stats, "odin_tokenizer_inline")
					return
				case "Token":
					r.used_odin_tokenizer = true
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin_Token", depth)
					inc_rule(r.stats, "odin_tokenizer_inline")
					return
				case "Pos":
					r.used_odin_tokenizer = true
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin_Tok_Pos", depth)
					inc_rule(r.stats, "odin_tokenizer_inline")
					return
				case "Token_Kind":
					r.used_odin_tokenizer = true
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "_Odin_Token_Kind", depth)
					inc_rule(r.stats, "odin_tokenizer_inline")
					return
				}
			}
			if pkg_id.name in r.strings_aliases {
				switch e.field.name {
				case "Builder":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Allocator_Builder", depth)
					inc_rule(r.stats, "strings_builder_type")
					return
				case "write_string":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "allocator_builder_append_string", depth)
					inc_rule(r.stats, "strings_builder_op")
					return
				case "write_byte":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "allocator_builder_append_byte", depth)
					inc_rule(r.stats, "strings_builder_op")
					return
				case "write_bytes":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "allocator_builder_append_bytes", depth)
					inc_rule(r.stats, "strings_builder_op")
					return
				}
			}
			if pkg_id.name in r.net_aliases {
				switch e.field.name {
				case "TCP_Socket":
					sock_alias := use_auto_import(r, .Socket)
					rep := rewriter_owned(r, fmt.aprintf("%s.Socket_Handle", sock_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "net_tcp_socket_to_socket_handle")
					return
				case "Endpoint":
					rep := rewriter_owned(r, fmt.aprintf("struct {{ address: %s.Ip_Address, port: int }}", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "net_endpoint_type")
					return
				case "Network_Error", "Dial_Error", "Bind_Error", "Listen_Error", "Accept_Error",
				     "TCP_Recv_Error", "TCP_Send_Error", "Shutdown_Error", "Set_Option_Error", "Socket_Error":
					sock_alias := use_auto_import(r, .Socket)
					rep := rewriter_owned(r, fmt.aprintf("%s.Socket_Error", sock_alias))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "net_error_to_socket_error")
					return
				case "IP4_Loopback":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "IP4_LOOPBACK", depth)
					inc_rule(r.stats, "net_ip_const")
					return
				case "IP4_Any":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "IP4_UNSPECIFIED", depth)
					inc_rule(r.stats, "net_ip_const")
					return
				case "IP6_Loopback":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "IP6_LOOPBACK", depth)
					inc_rule(r.stats, "net_ip_const")
					return
				case "IP6_Any":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "IP6_UNSPECIFIED", depth)
					inc_rule(r.stats, "net_ip_const")
					return
				}
			}
			if pkg_id.name in r.image_aliases || pkg_id.name in r.image_png_aliases || pkg_id.name in r.image_bmp_aliases || pkg_id.name in r.image_jpeg_aliases {
				switch e.field.name {
				case "Error":
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "Image_Error", depth)
					inc_rule(r.stats, "image_error_type")
					return
				case "MAX_DIMENSIONS":
					rep := rewriter_owned(r, fmt.aprintf("(%s.MAX_IMAGE_BYTES / 4)", pkg_id.name))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "image_max_dimensions")
					return
				}
			}
		}
		if e.field != nil {
			if e.field.name == "Alloc" || e.field.name == "Alloc_Non_Zeroed" {
				if inner_se, is_ise := e.expr.derived_expr.(^ast.Selector_Expr); is_ise && inner_se.field != nil && inner_se.field.name == "Allocator_Mode" {
					visit_expr(r, e.expr, false, false, depth + 1)
					rep := "Allocate" if e.field.name == "Alloc" else "Allocate_Non_Zeroed"
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, rep, depth)
					inc_rule(r.stats, "allocator_mode_variant")
					return
				}
			}
			if e.field.name == "channels" || e.field.name == "depth" {
				base_ti := infer_expr(r, e.expr)
				if base_ti.pkg_dir == BUILTIN_IMAGE_PKG && base_ti.type_name == "Image" {
					rep := "4" if e.field.name == "channels" else "8"
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "image_channels_const" if e.field.name == "channels" else "image_depth_const")
					return
				}
			}
			if e.field.name == "file_path" {
				base_ti := infer_expr(r, e.expr)
				if base_ti.kind == .Source_Place {
					visit_expr(r, e.expr, false, false, depth + 1)
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "file", depth)
					inc_rule(r.stats, "source_place_file_path_to_file")
					return
				}
			}
			if e.field.name == "_nsec" {
				base_ti := infer_expr(r, e.expr)
				if base_ti.kind == .Tick {
					visit_expr(r, e.expr, false, false, depth + 1)
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "nanoseconds", depth)
					inc_rule(r.stats, "tick_nsec_to_nanoseconds")
					return
				}
			}
			if e.field.name == "current_block" {
				base_ti := infer_expr(r, e.expr)
				if base_ti.pkg_dir == BUILTIN_MEM_PKG && base_ti.type_name == "Dynamic_Arena" {
					visit_expr(r, e.expr, false, false, depth + 1)
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, "current", depth)
					inc_rule(r.stats, "dynamic_arena_current_block")
					return
				}
			}
			if !in_type_pos && e.field.name == "Permission_Denied" {
				if mapped, ok := match_io_error_to_os_error(r, e); ok {
					os_alias := use_auto_import(r, .Os)
					rep := rewriter_owned(r, fmt.aprintf("%s.Error.%s", os_alias, mapped))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "io_error_to_os_error")
					return
				}
			}
			if !in_type_pos && e.field.name == "handle" {
				base_ti := infer_expr(r, e.expr)
				if is_os_process_type(base_ti) {
					visit_expr(r, e.expr, false, false, depth + 1)
					edit_open(&r.edits, e.pos.offset, "uintptr(", depth)
					edit_close(&r.edits, e.end.offset, ")", depth)
					inc_rule(r.stats, "os_process_handle_read")
					return
				}
			}
			if !in_type_pos && e.field.name == "pid" {
				base_ti := infer_expr(r, e.expr)
				if is_os_process_type(base_ti) {
					visit_expr(r, e.expr, false, false, depth + 1)
					edit_open(&r.edits, e.pos.offset, "int(", depth)
					edit_close(&r.edits, e.end.offset, ")", depth)
					inc_rule(r.stats, "os_process_pid_read")
					return
				}
			}
			if !in_type_pos {
				if bf_access, is_bf := lookup_bit_field_access(r, e); is_bf {
					visit_expr(r, e.expr, false, false, depth + 1)
					base_txt := postfix_base_text(r, e.expr)
					backing_txt := bit_field_backing_expr(base_txt, bf_access.backing_field)
					rep := rewriter_owned(r, format_bit_field_read(bf_access.member, backing_txt))
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "bit_field_read")
					return
				}
			}
			if !in_type_pos && (e.field.name == "len" || e.field.name == "cap") {
				base_ti := infer_expr(r, e.expr)
				if base_ti.pkg_dir == BUILTIN_RUNTIME_PKG && base_ti.type_name == "Raw_Dynamic_Array" {
					visit_expr(r, e.expr, false, false, depth + 1)
					rep := "count" if e.field.name == "len" else "capacity"
					edit_replace(&r.edits, e.field.pos.offset, e.field.end.offset, rep, depth)
					inc_rule(r.stats, "raw_dynamic_array_field")
					return
				}
			}
			// Lower single-component swizzle on `distinct` fixed arrays (e.g. `session.Color :: distinct [4]u8`, `c.r` -> `c[0]`),
			// because Formula only supports `.r/.g/.b/.a/.x/.y/.z/.w` on non-distinct fixed arrays.
			if !in_type_pos && len(e.field.name) == 1 {
				base_ti := infer_expr(r, e.expr)
				if base_ti.kind == .Fixed_Array && base_ti.is_distinct && base_ti.fixed_len >= 1 && base_ti.fixed_len <= 4 {
					idx := -1
					switch e.field.name[0] {
					case 'x', 'r': idx = 0
					case 'y', 'g': idx = 1
					case 'z', 'b': idx = 2
					case 'w', 'a': idx = 3
					}
					if idx >= 0 && idx < base_ti.fixed_len {
						visit_expr(r, e.expr, false, false, depth + 1)
						rep := rewriter_owned(r, fmt.aprintf("^[%d]", idx) if base_ti.is_ptr else fmt.aprintf("[%d]", idx))
						edit_replace(&r.edits, e.expr.end.offset, e.end.offset, rep, depth)
						inc_rule(r.stats, "swizzle_read")
						return
					}
				}
			}
			// Lower multi-component vector/array swizzle reads (`c.rgb` -> `([3]f32{c[0], c[1], c[2]})`,
			// or an IIFE when the base expression could have side effects such as a call).
			if !in_type_pos && len(e.field.name) >= 2 && len(e.field.name) <= 4 {
				base_ti := infer_expr(r, e.expr)
				if base_ti.kind == .Fixed_Array && len(base_ti.elem_type) > 0 {
					if indices, sw_len, is_sw := parse_multi_swizzle(e.field.name, base_ti.fixed_len); is_sw {
						visit_expr(r, e.expr, false, false, depth + 1)
						elem_txt := swizzle_elem_type_str(r, base_ti.elem_type)
						b := strings.builder_make(context.temp_allocator)
						if is_pure_swizzle_base(e.expr) {
							base_txt := postfix_base_text(r, e.expr)
							fmt.sbprintf(&b, "([%d]%s{{", sw_len, elem_txt)
							for i in 0..<sw_len {
								if i > 0 do strings.write_string(&b, ", ")
								fmt.sbprintf(&b, "%s[%d]", base_txt, indices[i])
							}
							strings.write_string(&b, "})")
						} else {
							base_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
							fmt.sbprintf(&b, "((proc \"contextless\" (_v: [%d]%s) -> [%d]%s {{ return {{", base_ti.fixed_len, elem_txt, sw_len, elem_txt)
							for i in 0..<sw_len {
								if i > 0 do strings.write_string(&b, ", ")
								fmt.sbprintf(&b, "_v[%d]", indices[i])
							}
							fmt.sbprintf(&b, "}} }})(%s))", base_txt)
						}
						edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
						rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
						edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
						inc_rule(r.stats, "swizzle_read")
						return
					}
				}
			}
		}
		visit_expr(r, e.expr, false, false, depth + 1)
		check_identifier_collision(r, e.field, depth + 1)

	case ^ast.Implicit_Selector_Expr:
		check_identifier_collision(r, e.field, depth + 1)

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
		// Lower `b.buf[idx]` on a tracked `strings.Builder` -> `b.data[idx]`.
		if e.expr != nil {
			if se, is_se := e.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "buf" {
				owner_ti := infer_expr(r, se.expr)
				if owner_ti.type_name == "strings.Builder" {
					visit_expr(r, se.expr, false, false, depth + 1)
					visit_expr(r, e.index, false, false, depth + 1)
					edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "data", depth)
					inc_rule(r.stats, "strings_builder_buf_index")
					return
				}
			}
		}
		base_ti := infer_expr(r, e.expr)
		if base_ti.kind == .Json_Object && e.expr != nil && e.index != nil {
			rewrite_json_object_index(r, e, base_ti, false, depth)
			return
		}
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.index, false, false, depth + 1)
		if (base_ti.kind == .Dynamic_Array || base_ti.kind == .Json_Array) && e.expr != nil {
			edit_close(&r.edits, e.expr.end.offset, ".data", depth)
			if base_ti.kind == .Json_Array {
				inc_rule(r.stats, "json_array_index")
			} else {
				inc_rule(r.stats, "dynamic_array_index")
			}
		} else if base_ti.kind == .Map && e.expr != nil && e.index != nil {
			ptr_txt := ptr_arg_text(r, e.expr, base_ti)
			key_txt := edits_apply_range(r.src, e.index.pos.offset, e.index.end.offset, &r.edits, context.temp_allocator)
			coll := use_auto_import(r, .Collections)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_get_or_zero(%s, %s)", coll, ptr_txt, key_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "map_get_or_zero")
		}

	case ^ast.Matrix_Index_Expr:
		record_flag(r.stats, r.filename, e.pos, "matrix_index", r.src[e.pos.offset:e.end.offset])
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.row_index, false, false, depth + 1)
		visit_expr(r, e.column_index, false, false, depth + 1)

	case ^ast.Deref_Expr:
		visit_expr(r, e.expr, false, false, depth + 1)

	case ^ast.Slice_Expr:
		// Lower `b.buf[:]` / `b.buf[lo:hi]` on a tracked `strings.Builder` -> `strings.allocator_builder_to_bytes(&b)`.
		if e.expr != nil {
			if se, is_se := e.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "buf" {
				owner_ti := infer_expr(r, se.expr)
				if owner_ti.type_name == "strings.Builder" {
					visit_expr(r, se.expr, false, false, depth + 1)
					visit_expr(r, e.low, false, false, depth + 1)
					visit_expr(r, e.high, false, false, depth + 1)
					ptr_txt := ptr_arg_text(r, se.expr, owner_ti)
					str_alias := use_auto_import(r, .Strings)
					if e.low == nil && e.high == nil {
						edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
						rep := rewriter_owned(r, fmt.aprintf("%s.allocator_builder_to_bytes(%s)", str_alias, ptr_txt))
						edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
						inc_rule(r.stats, "strings_builder_buf_slice")
					} else {
						edit_discard_range(&r.edits, e.expr.pos.offset, e.expr.end.offset)
						rep := rewriter_owned(r, fmt.aprintf("%s.allocator_builder_to_bytes(%s)", str_alias, ptr_txt))
						edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
						inc_rule(r.stats, "strings_builder_buf_subslice")
					}
					return
				}
			}
		}
		base_ti := infer_expr(r, e.expr)
		visit_expr(r, e.expr, false, false, depth + 1)
		visit_expr(r, e.low, false, false, depth + 1)
		visit_expr(r, e.high, false, false, depth + 1)
		if base_ti.kind == .Dynamic_Array && e.expr != nil {
			ptr_txt := ptr_arg_text(r, e.expr, base_ti)
			coll := use_auto_import(r, .Collections)
			if e.low == nil && e.high == nil {
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", coll, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "dynamic_array_slice")
			} else {
				edit_discard_range(&r.edits, e.expr.pos.offset, e.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_slice(%s)", coll, ptr_txt))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "dynamic_array_subslice")
			}
		} else if base_ti.kind == .Json_Array && e.expr != nil {
			ptr_txt := ptr_arg_text(r, e.expr, base_ti)
			json_alias := use_auto_import(r, .Json)
			if e.low == nil && e.high == nil {
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(%s)", json_alias, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "json_array_slice")
			} else {
				edit_discard_range(&r.edits, e.expr.pos.offset, e.expr.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_slice(%s)", json_alias, ptr_txt))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "json_array_subslice")
			}
		}

	case ^ast.Call_Expr:
		// Wrap `#config(NAME, ODIN_TEST)` / `#config(NAME, ODIN_DEBUG)` in `bool(...)` because
		// Formula's checker infers `#config` as `int` unless its default argument is a literal bool.
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "config" && len(e.args) == 2 {
			if def_id, is_did := unwrap_parens(e.args[1]).derived_expr.(^ast.Ident); is_did &&
			   (def_id.name == "ODIN_TEST" || def_id.name == "ODIN_DEBUG") &&
			   is_builtin_unshadowed(r, def_id.name) {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				edit_open(&r.edits, e.pos.offset, "bool(", depth)
				edit_close(&r.edits, e.end.offset, ")", depth)
				inc_rule(r.stats, "config_bool_default_wrap")
				return
			}
		}
		// Rewrite Odin `#exists(path)` -> `false /* #exists(path) */` (not supported by Formula's parser).
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "exists" {
			orig := r.src[e.pos.offset:e.end.offset]
			rep := rewriter_owned(r, fmt.aprintf("false /* %s */", orig))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rewrite_exists_directive")
			record_flag(r.stats, r.filename, e.pos, "odin_directive", "#exists")
			return
		}
		// Adjust `#load("../...")` relative paths when the target file lives outside the converted directory.
		if bd, is_bd := e.expr.derived_expr.(^ast.Basic_Directive); is_bd && bd.name == "load" && len(e.args) >= 1 {
			if r.opts != nil && len(r.opts.dst_dir) > 0 && len(r.filename) > 0 {
				if bl, is_bl := unwrap_parens(e.args[0]).derived_expr.(^ast.Basic_Lit); is_bl && bl.tok.kind == .String {
					rel_path := unquote_string(bl.tok.text)
					src_target := ""
					if colon := strings.index_byte(rel_path, ':'); colon > 0 && r.opts.collections != nil {
						cname := rel_path[:colon]
						sub := rel_path[colon + 1:]
						if cdir, has_c := r.opts.collections[cname]; has_c && len(cdir) > 0 {
							src_target, _ = filepath.join({cdir, sub}, context.temp_allocator)
						}
					} else if strings.contains(rel_path, "..") {
						src_dir := filepath.dir(r.filename)
						src_target, _ = filepath.join({src_dir, rel_path}, context.temp_allocator)
					}
					if len(src_target) > 0 {
						dst_target, _ := filepath.join({r.opts.dst_dir, rel_path}, context.temp_allocator)
						if os.exists(src_target) && (strings.index_byte(rel_path, ':') > 0 || !os.exists(dst_target)) {
							abs_target, terr := os.get_absolute_path(src_target, context.temp_allocator)
							abs_dst, derr := os.get_absolute_path(r.opts.dst_dir, context.temp_allocator)
							if terr == nil && derr == nil {
								if new_rel, rerr := filepath.rel(abs_dst, abs_target, context.temp_allocator); rerr == .None && len(new_rel) > 0 {
									norm_rel, _ := strings.replace_all(new_rel, "\\", "/", context.temp_allocator)
									rep := rewriter_owned(r, fmt.aprintf("%q", norm_rel))
									edit_replace(&r.edits, e.args[0].pos.offset, e.args[0].end.offset, rep, depth)
									inc_rule(r.stats, "load_relpath_adjust")
									for arg in e.args[1:] {
										visit_expr(r, arg, true, false, depth + 1)
									}
									return
								}
							}
						}
					}
				}
			}
		}
		// Lower `Maybe(T)(val)` cast -> `(proc(_v: T) -> Maybe(T) { return _v })(val)` because Formula does not support `Maybe(T)(x)`.
		if !in_type_pos && len(e.args) == 1 {
			if inner_call, is_ic := unwrap_parens(e.expr).derived_expr.(^ast.Call_Expr); is_ic && len(inner_call.args) == 1 {
				if mid, is_mid := inner_call.expr.derived_expr.(^ast.Ident); is_mid && mid.name == "Maybe" {
					visit_expr(r, inner_call.args[0], true, false, depth + 1)
					visit_expr(r, e.args[0], false, false, depth + 1)
					t_txt := edits_apply_range(r.src, inner_call.args[0].pos.offset, inner_call.args[0].end.offset, &r.edits, context.temp_allocator)
					v_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(proc(_v: %s) -> Maybe(%s) {{ return _v }})(%s)", t_txt, t_txt, v_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "maybe_type_cast")
					return
				}
			}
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
		if try_rewrite_runtime_raw_layout_builtin(r, e, depth) {
			return
		}
		if try_rewrite_raw_dyn_array_cast_call(r, e, depth) {
			return
		}
		if try_rewrite_f16_cast_call(r, e, depth) {
			return
		}
		if try_rewrite_collection_builtin(r, e, is_expr_stmt, depth) {
			return
		}
		if try_rewrite_stdlib_call(r, e, is_expr_stmt, depth) {
			return
		}
		// Lower `alloc.procedure(data, mode, size, align, old_mem, old_size[, loc])` on Formula's `Allocator`
		// whose `.procedure` field is `rawptr` and whose callback takes 6 args returning `([]u8, bool)`.
		if se, is_se := e.expr.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil && se.field.name == "procedure" && len(e.args) >= 6 && len(e.args) <= 7 {
			if infer_expr(r, se.expr).type_name == "Allocator" {
				visit_expr(r, se.expr, false, false, depth + 1)
				for i in 0..<6 {
					if i == 1 && rewrite_allocator_mode_variant(r, e.args[i], depth + 1) {
						continue
					}
					visit_expr(r, e.args[i], false, false, depth + 1)
				}
				proc_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
				a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				a2 := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				a3 := edits_apply_range(r.src, e.args[3].pos.offset, e.args[3].end.offset, &r.edits, context.temp_allocator)
				a4 := edits_apply_range(r.src, e.args[4].pos.offset, e.args[4].end.offset, &r.edits, context.temp_allocator)
				a5 := edits_apply_range(r.src, e.args[5].pos.offset, e.args[5].end.offset, &r.edits, context.temp_allocator)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_p: rawptr, _d: rawptr, _m: %s.Allocator_Mode, _sz: int, _al: int, _om: rawptr, _os: int) -> ([]u8, %s.Allocator_Error) {{ if _p == nil do return nil, .Invalid_Argument; _cb := transmute(%s.Allocator_Proc)_p; _res, _ok := _cb(_d, _m, _sz, _al, _om, _os); return _res, .None if _ok else .Out_Of_Memory }})(%s, %s, %s, %s, %s, %s, %s)",
					mem, mem, mem, proc_txt, a0, a1, a2, a3, a4, a5,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "allocator_procedure_call")
				return
			}
		}
		// Formula's `posix.sigaction_t.sa_handler` has type `rawptr`; cast before calling.
		if len(r.posix_aliases) > 0 {
			callee_ti := infer_expr(r, e.expr)
			if callee_ti.pkg_dir == BUILTIN_POSIX_PKG && callee_ti.type_name == "sa_handler" {
				if posix_alias, pok := first_posix_alias(r); pok {
					visit_expr(r, e.expr, false, false, depth + 1)
					for arg in e.args {
						visit_expr(r, arg, false, false, depth + 1)
					}
					callee_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.expr.pos.offset, e.expr.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(transmute(proc \"c\" (%s.Signal))(%s))", posix_alias, callee_txt))
					edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
					inc_rule(r.stats, "posix_sa_handler_call")
					return
				}
			}
		}
		// Unwrap `#optional_ok` 2-return calls in single-value contexts (Formula keeps the 2-tuple).
		if !is_expr_stmt {
			if first_type, _, is_opt := lookup_optional_ok_first_type(r, e); is_opt {
				visit_expr(r, e.expr, false, false, depth + 1)
				for arg in e.args {
					visit_expr(r, arg, false, false, depth + 1)
				}
				call_txt := edits_apply_range(r.src, e.pos.offset, e.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc \"contextless\" (_v: %s, _ok: bool) -> %s {{ return _v }})(%s)", first_type, first_type, call_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "optional_ok_unwrap")
				return
			}
		}
		if cid, is_cid := e.expr.derived_expr.(^ast.Ident); is_cid {
			if lren, has_lren := scope_lookup_renamed_proc(&r.scopes, cid.name); has_lren {
				edit_replace(&r.edits, cid.pos.offset, cid.end.offset, lren, depth)
			} else if !scope_has_local(&r.scopes, cid.name) {
				if renamed, has_ren := r.renamed_builtin_procs[cid.name]; has_ren {
					edit_replace(&r.edits, cid.pos.offset, cid.end.offset, renamed, depth)
				}
			}
		}
		visit_expr(r, e.expr, false, false, depth + 1)
		is_type_query_builtin := false
		if bname, _, bok := extract_builtin_callee_name(r, e.expr); bok && len(e.args) == 1 {
			if bname == "size_of" || bname == "align_of" || bname == "typeid_of" {
				is_type_query_builtin = true
			}
		}
		cstring_mask, callee_is_generic := lookup_call_cstring_mask(r, e.expr)
		any_mask := lookup_call_any_mask(r, e.expr)
		fmt_va_idx, has_fmt_va := lookup_fmt_vararg_proc(r, e.expr)
		param_types := symtab_lookup_proc_params(r.pkg, e.expr, &r.import_pkg_dirs)
		is_wait_duration_call := false
		if wse, is_wse := e.expr.derived_expr.(^ast.Selector_Expr); is_wse && wse.field != nil {
			switch wse.field.name {
			case "wait_until", "wait_idle", "wait_box", "wait_text", "wait_gone":
				is_wait_duration_call = true
			}
		}
		fmt_val_open := ""
		for arg, arg_idx in e.args {
			arg_in_type := is_type_query_builtin && arg_idx == 0
			saved_arg_comp := r.enclosing_comp_elem_ti
			has_param_ti := !arg_in_type && arg_idx < len(param_types)
			if has_param_ti {
				if _, is_fv := arg.derived_expr.(^ast.Field_Value); !is_fv {
					r.enclosing_comp_elem_ti = param_types[arg_idx]
				}
			}
			visit_expr(r, arg, arg_in_type, false, depth + 1)
			r.enclosing_comp_elem_ti = saved_arg_comp
			if !arg_in_type {
				expects_int_or_dur := is_wait_duration_call
				if !expects_int_or_dur && has_param_ti {
					pti := param_types[arg_idx]
					if pti.type_name == "Duration" || strings.has_suffix(pti.raw_type, "Duration") || is_scalar_int_type_name(pti.type_name) {
						expects_int_or_dur = true
					}
				}
				if expects_int_or_dur {
					val_expr := arg
					if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
						val_expr = fv.value
					}
					if val_expr != nil {
						if int_txt, ok_sci := exact_sci_float_to_int_lit(val_expr); ok_sci {
							rep := rewriter_owned(r, int_txt)
							edit_replace(&r.edits, val_expr.pos.offset, val_expr.end.offset, rep, depth + 1)
							inc_rule(r.stats, "sci_float_to_int_lit")
						}
					}
				}
				if has_param_ti {
					pti := param_types[arg_idx]
					cast_ty := ""
					switch pti.type_name {
					case "uint", "uintptr", "u64", "u32", "u16", "u8":
						cast_ty = pti.type_name
					case "size_t":
						cast_ty = "uint"
					}
					if len(cast_ty) > 0 {
						val_expr := arg
						if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
							val_expr = fv.value
						}
						if val_expr != nil {
							if inner_call, is_ce := unwrap_parens(val_expr).derived_expr.(^ast.Call_Expr); is_ce {
								if bname, _, bok := extract_builtin_callee_name(r, inner_call.expr); bok && (bname == "len" || bname == "cap") {
									open_txt := rewriter_owned(r, fmt.aprintf("%s(", cast_ty))
									edit_open(&r.edits, val_expr.pos.offset, open_txt, depth)
									edit_close(&r.edits, val_expr.end.offset, ")", depth)
									inc_rule(r.stats, "len_arg_uint_cast")
								}
							}
						}
					}
				}
			}
			if any_mask != 0 && !arg_in_type && arg_idx < 64 && ((any_mask & (u64(1) << u64(arg_idx))) != 0) {
				val_expr := arg
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					val_expr = fv.value
				}
				if val_expr != nil && !is_already_any_expr(r, val_expr) {
					if is_nil_ident_expr(val_expr) {
						ref_alias := use_auto_import(r, .Reflect)
						edit_discard_range(&r.edits, val_expr.pos.offset, val_expr.end.offset)
						rep := rewriter_owned(r, fmt.aprintf("%s.Any{{}}", ref_alias))
						edit_replace(&r.edits, val_expr.pos.offset, val_expr.end.offset, rep, depth + 1)
						inc_rule(r.stats, "any_param_wrap")
					} else if type_str, tok := infer_any_arg_type_str(r, val_expr); tok && len(type_str) > 0 {
						arg_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
						ref_alias := use_auto_import(r, .Reflect)
						edit_discard_range(&r.edits, val_expr.pos.offset, val_expr.end.offset)
						rep: string
						if is_addressable_any_lvalue(r, val_expr) {
							rep = rewriter_owned(r, fmt.aprintf("%s.Any{{data = &(%s), id = typeid_of(%s)}}", ref_alias, arg_txt, type_str))
						} else {
							mem_alias := use_auto_import(r, .Memory)
							rep = rewriter_owned(r, fmt.aprintf(
								"((proc(_v: %s) -> %s.Any {{ _p := %s.allocator_new(context.allocator, %s); _p^ = _v; return %s.Any{{data = _p, id = typeid_of(%s)}} }})(%s))",
								type_str, ref_alias, mem_alias, type_str, ref_alias, type_str, arg_txt,
							))
						}
						edit_replace(&r.edits, val_expr.pos.offset, val_expr.end.offset, rep, depth + 1)
						inc_rule(r.stats, "any_param_wrap")
					}
				}
			}
			if cstring_mask != 0 && !arg_in_type && arg_idx < 64 && ((cstring_mask & (u64(1) << u64(arg_idx))) != 0) {
				val_expr := arg
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					val_expr = fv.value
				}
				if is_string_const_expr(r, val_expr) {
					edit_open(&r.edits, val_expr.pos.offset, "cstring(raw_data(", depth + 1)
					edit_close(&r.edits, val_expr.end.offset, "))", depth + 1)
					inc_rule(r.stats, "cstring_const_arg_cast")
				} else if callee_is_generic && val_expr != nil {
					if bl, is_bl := unwrap_parens(val_expr).derived_expr.(^ast.Basic_Lit); is_bl && bl.tok.kind == .String {
						edit_open(&r.edits, val_expr.pos.offset, "cstring(", depth + 1)
						edit_close(&r.edits, val_expr.end.offset, ")", depth + 1)
						inc_rule(r.stats, "cstring_poly_lit_arg_cast")
					}
				}
			}
			if has_fmt_va && !arg_in_type && arg_idx >= fmt_va_idx {
				_, is_fv := arg.derived_expr.(^ast.Field_Value)
				_, is_el := arg.derived_expr.(^ast.Ellipsis)
				is_spread_last := e.ellipsis.kind == .Ellipsis && arg_idx == len(e.args) - 1
				if !is_fv && !is_el && !is_spread_last {
					if len(fmt_val_open) == 0 {
						fmt_alias := use_auto_import(r, .Format)
						fmt_val_open = rewriter_owned(r, fmt.aprintf("%s.value(", fmt_alias))
					}
					edit_open(&r.edits, arg.pos.offset, fmt_val_open, depth)
					edit_close(&r.edits, arg.end.offset, ")", depth)
					inc_rule(r.stats, "fmt_vararg_call_wrap")
				}
			}
		}

	case ^ast.Field_Value:
		saved_fv_nv := r.in_non_value_ident
		if e.field != nil {
			if _, is_fid := e.field.derived_expr.(^ast.Ident); is_fid {
				r.in_non_value_ident = true
			}
		}
		visit_expr(r, e.field, false, false, depth + 1)
		r.in_non_value_ident = saved_fv_nv
		visit_expr(r, e.value, false, false, depth + 1)

	case ^ast.Ternary_If_Expr:
		// Visit children first so inner full-span rewrites (e.g. map index reads at the same start offset)
		// cannot capture or discard the outer parentheses.
		is_alloc_mode_branch := false
		if ise_x, okx := unwrap_parens(e.x).derived_expr.(^ast.Implicit_Selector_Expr); okx && ise_x.field != nil && ise_x.field.name == "Alloc_Non_Zeroed" {
			is_alloc_mode_branch = true
		}
		if ise_y, oky := unwrap_parens(e.y).derived_expr.(^ast.Implicit_Selector_Expr); oky && ise_y.field != nil && ise_y.field.name == "Alloc_Non_Zeroed" {
			is_alloc_mode_branch = true
		}
		if !(is_alloc_mode_branch && rewrite_allocator_mode_variant(r, e.x, depth + 1)) {
			visit_expr(r, e.x, false, false, depth + 1)
		}
		visit_expr(r, e.cond, false, false, depth + 1)
		if !(is_alloc_mode_branch && rewrite_allocator_mode_variant(r, e.y, depth + 1)) {
			visit_expr(r, e.y, false, false, depth + 1)
		}
		// Formula disallows postfix `a if cond else b` when allow_compound == false (in if/for/switch headers).
		// Wrapping in `(...)` restores allow_compound == true with identical semantics.
		if in_control_header && e.op1.kind == .If {
			edit_open(&r.edits, e.pos.offset, "(", depth)
			edit_close(&r.edits, e.end.offset, ")", depth)
			inc_rule(r.stats, "paren_ternary_in_control_header")
		}

	case ^ast.Ternary_When_Expr:
		edit_replace(&r.edits, e.op1.pos.offset, e.op1.pos.offset + len(e.op1.text), "#if", depth + 1)
		visit_expr(r, e.x, false, false, depth + 1)
		visit_expr(r, e.cond, false, false, depth + 1)
		visit_expr(r, e.y, false, false, depth + 1)

	case ^ast.Or_Else_Expr:
		if idx, map_ti, is_ptr_idx := extract_map_addr_index(r, e.x); is_ptr_idx {
			rewrite_map_addr_index(r, e.x, idx, map_ti, true, depth + 1)
			visit_expr(r, e.y, false, in_control_header, depth + 1)
			return
		}
		if call, is_call := unwrap_parens(e.x).derived_expr.(^ast.Call_Expr); is_call {
			if sk := classify_strings_two_val_call(r, call); sk != .None {
				rewrite_strings_two_val_call(r, call, sk, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_slice_clone_call(r, call) {
				rewrite_slice_clone_call(r, call, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_new_call(r, call) {
				_ = rewrite_new_call(r, call, depth + 1, true)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_make_dynamic_array_call(r, call) || is_make_slice_call(r, call) {
				_ = try_rewrite_make_call(r, call, depth + 1, true)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_filepath_join_call(r, call) {
				_ = rewrite_filepath_join_call(r, call, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_filepath_clean_call(r, call) {
				_ = rewrite_filepath_clean_call(r, call, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_os_temp_dir_call(r, call) {
				_ = rewrite_os_temp_dir_call(r, call, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if is_base64_encode_call(r, call) {
				_ = rewrite_base64_encode_call(r, call, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if _, _, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
				visit_optional_ok_call_unwrapped(r, call, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
		} else if idx, is_idx := unwrap_parens(e.x).derived_expr.(^ast.Index_Expr); is_idx {
			obj_ti := infer_expr(r, idx.expr)
			if obj_ti.kind == .Map {
				rewrite_map_index_get(r, idx, obj_ti, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
			if obj_ti.kind == .Json_Object {
				rewrite_json_object_index(r, idx, obj_ti, true, depth + 1)
				visit_expr(r, e.y, false, in_control_header, depth + 1)
				return
			}
		}
		visit_expr(r, e.x, false, in_control_header, depth + 1)
		visit_expr(r, e.y, false, in_control_header, depth + 1)

	case ^ast.Or_Return_Expr:
		if idx, map_ti, is_ptr_idx := extract_map_addr_index(r, e.expr); is_ptr_idx {
			rewrite_map_addr_index(r, e.expr, idx, map_ti, true, depth + 1)
			return
		}
		if call, is_call := unwrap_parens(e.expr).derived_expr.(^ast.Call_Expr); is_call {
			if sk := classify_strings_two_val_call(r, call); sk != .None {
				rewrite_strings_two_val_call(r, call, sk, true, depth + 1)
				return
			}
			if is_slice_clone_call(r, call) {
				rewrite_slice_clone_call(r, call, true, depth + 1)
				return
			}
			if is_new_call(r, call) {
				_ = rewrite_new_call(r, call, depth + 1, true)
				return
			}
			if is_make_dynamic_array_call(r, call) || is_make_slice_call(r, call) {
				_ = try_rewrite_make_call(r, call, depth + 1, true)
				return
			}
			if is_filepath_join_call(r, call) {
				_ = rewrite_filepath_join_call(r, call, true, depth + 1)
				return
			}
			if is_filepath_clean_call(r, call) {
				_ = rewrite_filepath_clean_call(r, call, true, depth + 1)
				return
			}
			if is_os_temp_dir_call(r, call) {
				_ = rewrite_os_temp_dir_call(r, call, true, depth + 1)
				return
			}
			if is_base64_encode_call(r, call) {
				_ = rewrite_base64_encode_call(r, call, true, depth + 1)
				return
			}
			if _, _, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
				visit_optional_ok_call_unwrapped(r, call, depth + 1)
				return
			}
		} else if idx, is_idx := unwrap_parens(e.expr).derived_expr.(^ast.Index_Expr); is_idx {
			obj_ti := infer_expr(r, idx.expr)
			if obj_ti.kind == .Map {
				rewrite_map_index_get(r, idx, obj_ti, depth + 1)
				return
			}
			if obj_ti.kind == .Json_Object {
				rewrite_json_object_index(r, idx, obj_ti, true, depth + 1)
				return
			}
		}
		visit_expr(r, e.expr, false, in_control_header, depth + 1)

	case ^ast.Or_Branch_Expr:
		if ptr_idx, ptr_map_ti, is_ptr_idx := extract_map_addr_index(r, e.expr); is_ptr_idx {
			rewrite_map_addr_index(r, e.expr, ptr_idx, ptr_map_ti, true, depth + 1)
		} else if call, is_call := unwrap_parens(e.expr).derived_expr.(^ast.Call_Expr); is_call {
			if sk := classify_strings_two_val_call(r, call); sk != .None {
				rewrite_strings_two_val_call(r, call, sk, true, depth + 1)
			} else if is_slice_clone_call(r, call) {
				rewrite_slice_clone_call(r, call, true, depth + 1)
			} else if is_new_call(r, call) {
				_ = rewrite_new_call(r, call, depth + 1, true)
			} else if is_make_dynamic_array_call(r, call) || is_make_slice_call(r, call) {
				_ = try_rewrite_make_call(r, call, depth + 1, true)
			} else if is_filepath_join_call(r, call) {
				_ = rewrite_filepath_join_call(r, call, true, depth + 1)
			} else if is_filepath_clean_call(r, call) {
				_ = rewrite_filepath_clean_call(r, call, true, depth + 1)
			} else if is_os_temp_dir_call(r, call) {
				_ = rewrite_os_temp_dir_call(r, call, true, depth + 1)
			} else if is_base64_encode_call(r, call) {
				_ = rewrite_base64_encode_call(r, call, true, depth + 1)
			} else if _, _, is_opt := lookup_optional_ok_first_type(r, call); is_opt {
				visit_optional_ok_call_unwrapped(r, call, depth + 1)
			} else {
				visit_expr(r, e.expr, false, in_control_header, depth + 1)
			}
		} else if idx, is_idx := unwrap_parens(e.expr).derived_expr.(^ast.Index_Expr); is_idx {
			obj_ti := infer_expr(r, idx.expr)
			if obj_ti.kind == .Map {
				rewrite_map_index_get(r, idx, obj_ti, depth + 1)
			} else if obj_ti.kind == .Json_Object {
				rewrite_json_object_index(r, idx, obj_ti, true, depth + 1)
			} else {
				visit_expr(r, e.expr, false, in_control_header, depth + 1)
			}
		} else {
			visit_expr(r, e.expr, false, in_control_header, depth + 1)
		}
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
		if try_rewrite_transmute_raw_slice(r, e, depth) {
			return
		}
		if try_rewrite_raw_dyn_array_type_cast(r, e, depth) {
			return
		}
		if try_rewrite_f16_type_cast(r, e, depth) {
			return
		}
		visit_expr(r, e.type, true, false, depth + 1)
		visit_expr(r, e.expr, false, in_control_header, depth + 1)

	case ^ast.Auto_Cast:
		// Fallback when target type is unknown: Formula does not have an `auto_cast` keyword;
		// rewrite `auto_cast expr` -> `auto_cast(expr)` so Formula's parser accepts it cleanly.
		op_start := e.op.pos.offset
		op_end := op_start + len(e.op.text)
		if e.expr != nil {
			// Visit child first so inner full-span rewrites (e.g. `auto_cast m[k]`) do not discard `)`.
			visit_expr(r, e.expr, false, false, depth + 1)
			if _, already_paren := e.expr.derived_expr.(^ast.Paren_Expr); already_paren {
				// Remove whitespace/newlines between `auto_cast` and `(` so Formula parses it as a call.
				if e.expr.pos.offset > op_end {
					edit_replace(&r.edits, op_end, e.expr.pos.offset, "", depth)
				}
			} else {
				edit_replace(&r.edits, op_start, e.expr.pos.offset, "auto_cast(", depth)
				edit_close(&r.edits, e.expr.end.offset, ")", depth)
			}
			inc_rule(r.stats, "auto_cast_unresolved")
			record_flag(r.stats, r.filename, e.pos, "auto_cast_unresolved", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		}

	case ^ast.Typeid_Type:
		visit_expr(r, e.specialization, true, false, depth + 1)

	case ^ast.Helper_Type:
		if e.type != nil {
			edit_replace(&r.edits, e.pos.offset, e.type.pos.offset, "", depth)
			inc_rule(r.stats, "strip_helper_type")
		}
		visit_expr(r, e.type, true, false, depth + 1)

	case ^ast.Distinct_Type:
		if e.type != nil {
			if _, is_bs := e.type.derived_expr.(^ast.Bit_Set_Type); is_bs {
				// Formula's `in` / `not_in` requires a plain `bit_set`, not `distinct bit_set[...]`.
				edit_replace(&r.edits, e.pos.offset, e.type.pos.offset, "", depth)
				inc_rule(r.stats, "strip_distinct_bit_set")
			}
		}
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
		folded_len := false
		if e.len != nil {
			if call, is_call := unwrap_parens(e.len).derived_expr.(^ast.Call_Expr); is_call && len(call.args) == 1 {
				if cid, is_cid := call.expr.derived_expr.(^ast.Ident); is_cid && cid.name == "len" {
					arg_ti := infer_expr(r, call.args[0])
					if arg_ti.kind == .Fixed_Array && arg_ti.fixed_len > 0 {
						rep := rewriter_owned(r, fmt.aprintf("%d", arg_ti.fixed_len))
						edit_replace(&r.edits, e.len.pos.offset, e.len.end.offset, rep, depth)
						inc_rule(r.stats, "array_len_const_fold")
						folded_len = true
					}
				}
			}
		}
		if !folded_len {
			visit_expr(r, e.len, false, false, depth + 1)
		}
		visit_expr(r, e.elem, true, false, depth + 1)

	case ^ast.Dynamic_Array_Type:
		// Lower `[dynamic]T` -> `collections.Array(T)` with zero-conflict span edits so nesting composes.
		// For `#soa[dynamic]T`, preserve `#soa` in a comment so Formula does not glue `#soa` to `collections`.
		if e.elem != nil {
			coll := use_auto_import(r, .Collections)
			if e.tag != nil {
				tag_txt := r.src[e.tag.pos.offset:e.tag.end.offset]
				open_txt := rewriter_owned(r, fmt.aprintf("/* %s */ %s.Array(", tag_txt, coll))
				start_off := min(e.pos.offset, e.tag.pos.offset)
				edit_replace(&r.edits, start_off, e.elem.pos.offset, open_txt, depth)
				edit_close(&r.edits, e.elem.end.offset, ")", depth)
				inc_rule(r.stats, "rewrite_soa_dynamic_array_type")
				record_flag(r.stats, r.filename, e.pos, "soa_dynamic_array", r.src[start_off:min(e.end.offset, start_off + 40)])
			} else {
				open_txt := rewriter_owned(r, fmt.aprintf("%s.Array(", coll))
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
			coll := use_auto_import(r, .Collections)
			open_txt := rewriter_owned(r, fmt.aprintf("%s.Map(", coll))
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
unwrap_allocator_arg :: proc(arg: ^ast.Expr) -> (expr: ^ast.Expr, ok: bool) {
	if arg == nil do return nil, false
	if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
		if fid, fok := fv.field.derived_expr.(^ast.Ident); fok && fid.name == "allocator" {
			return fv.value, true
		}
		return nil, false
	}
	return arg, true
}

@(private = "file")
rewrite_new_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int, two_value := false) -> bool {
	if len(e.args) < 1 || len(e.args) > 2 do return false
	type_expr := e.args[0]
	alloc_expr: ^ast.Expr
	if len(e.args) == 2 {
		a, ok := unwrap_allocator_arg(e.args[1])
		if !ok do return false
		alloc_expr = a
	}

	visit_expr(r, type_expr, true, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	type_txt := edits_apply_range(r.src, type_expr.pos.offset, type_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if two_value {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_new_err(%s, %s)", mem, alloc_txt, type_txt))
		inc_rule(r.stats, "new_ptr_err")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_new(%s, %s)", mem, alloc_txt, type_txt))
		inc_rule(r.stats, "new_ptr")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
infer_concrete_type_str :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (type_str: string, ok: bool) {
	if expr == nil do return "", false
	u := unwrap_parens(expr)
	if call, is_call := u.derived_expr.(^ast.Call_Expr); is_call && len(call.args) == 1 {
		if id, is_id := call.expr.derived_expr.(^ast.Ident); is_id {
			switch id.name {
			case "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64", "int", "uint", "uintptr", "rawptr", "bool", "f32", "f64", "string", "byte":
				return id.name, true
			}
		}
	}
	ti := infer_expr(r, u)
	if target, tok := normalize_auto_cast_type(r, ti); tok && len(target.type_str) > 0 {
		return target.type_str, true
	}
	if !ti.is_ptr && len(ti.type_name) > 0 && !strings.contains(ti.type_name, ".") {
		return ti.type_name, true
	}
	if ti.is_ptr && len(ti.type_name) > 0 && !strings.contains(ti.type_name, ".") {
		return fmt.tprintf("^%s", ti.type_name), true
	}
	return "", false
}

@(private = "file")
rewrite_new_clone_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) < 1 || len(e.args) > 2 do return false
	val_expr := e.args[0]
	alloc_expr: ^ast.Expr
	if len(e.args) == 2 {
		a, ok := unwrap_allocator_arg(e.args[1])
		if !ok do return false
		alloc_expr = a
	}

	type_str, tok := infer_concrete_type_str(r, val_expr)
	if !tok || len(type_str) == 0 do return false

	visit_expr(r, val_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("(proc(_alloc: Allocator, _val: %s) -> ^%s {{ _p := %s.allocator_new(_alloc, %s); if _p != nil do _p^ = _val; return _p }})(%s, %s)",
		type_str, type_str, mem, type_str, alloc_txt, val_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "new_clone")
	return true
}

@(private = "file")
rewrite_free_all_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) > 1 do return false
	alloc_expr: ^ast.Expr
	if len(e.args) == 1 {
		a, ok := unwrap_allocator_arg(e.args[0])
		if !ok do return false
		alloc_expr = a
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.allocator_free_all(%s)", mem, alloc_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "free_all")
	return true
}

@(private = "file")
rewrite_free_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) < 1 || len(e.args) > 2 do return false
	ptr_expr := e.args[0]
	alloc_expr: ^ast.Expr
	if len(e.args) == 2 {
		a, ok := unwrap_allocator_arg(e.args[1])
		if !ok do return false
		alloc_expr = a
	}

	is_raw := is_rawptr_expr(r, ptr_expr)
	visit_expr(r, ptr_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	ptr_txt := edits_apply_range(r.src, ptr_expr.pos.offset, ptr_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_raw {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_ptr(%s, (^u8)(%s))", mem, alloc_txt, ptr_txt))
		inc_rule(r.stats, "free_rawptr")
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_ptr(%s, %s)", mem, alloc_txt, ptr_txt))
		inc_rule(r.stats, "free_ptr")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_resize_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, is_expr_stmt: bool, depth: int) -> bool {
	if len(e.args) != 2 do return false
	ti := infer_expr(r, e.args[0])
	if ti.kind != .Dynamic_Array do return false

	visit_expr(r, e.args[0], false, false, depth + 1)
	visit_expr(r, e.args[1], false, false, depth + 1)

	ptr_txt := ptr_arg_text(r, e.args[0], ti)
	n_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
	coll := use_auto_import(r, .Collections)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_expr_stmt {
		rep = rewriter_owned(r, fmt.aprintf("_ = %s.array_alloc_resize(%s, %s)", coll, ptr_txt, n_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.array_alloc_resize(%s, %s)", coll, ptr_txt, n_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "resize_dynamic_array")
	return true
}

@(private = "file")
try_rewrite_make_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int, two_value := false) -> bool {
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	if !bok || (bname != "make" && bname != "make_soa") || len(e.args) < 1 {
		return false
	}

	is_da_make := false
	da_elem_expr: ^ast.Expr
	da_elem_fallback := ""
	if dat, is_da := e.args[0].derived_expr.(^ast.Dynamic_Array_Type); is_da && dat.elem != nil {
		is_da_make = true
		da_elem_expr = dat.elem
	} else {
		ti := type_from_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array && len(ti.elem_type) > 0 {
			is_da_make = true
			da_elem_fallback = ti.elem_type
		}
	}

	if is_da_make {
		if da_elem_expr != nil {
			visit_expr(r, da_elem_expr, true, false, depth + 1)
		}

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
			if alloc_expr == nil && is_allocator_expr(r, pos_args[0]) {
				alloc_expr = pos_args[0]
			} else if cap_expr == nil {
				len_expr = pos_args[0]
				cap_expr = pos_args[0]
			}
		case 2:
			if alloc_expr == nil && is_allocator_expr(r, pos_args[1]) {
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

		has_nonzero_len := false
		if !two_value && len_expr != nil {
			if v, ok := eval_simple_int(len_expr); !ok || v != 0 {
				has_nonzero_len = true
			}
		}

		if two_value {
			if len_expr != nil {
				visit_expr(r, len_expr, false, false, depth + 1)
			}
			if cap_expr != nil && cap_expr != len_expr {
				visit_expr(r, cap_expr, false, false, depth + 1)
			}
			if alloc_expr != nil {
				visit_expr(r, alloc_expr, false, false, depth + 1)
			}

			elem_txt := da_elem_fallback
			if da_elem_expr != nil {
				elem_txt = edits_apply_range(r.src, da_elem_expr.pos.offset, da_elem_expr.end.offset, &r.edits, context.temp_allocator)
			}
			len_txt := "0"
			if len_expr != nil {
				len_txt = edits_apply_range(r.src, len_expr.pos.offset, len_expr.end.offset, &r.edits, context.temp_allocator)
				len_txt = ensure_int_count_txt(r, len_expr, len_txt)
			}
			alloc_txt := "context.allocator"
			if alloc_expr != nil {
				alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
			}

			coll := use_auto_import(r, .Collections)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if cap_expr != nil && cap_expr != len_expr {
				cap_txt := edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
				cap_txt = ensure_int_count_txt(r, cap_expr, cap_txt)
				rep = rewriter_owned(r, fmt.aprintf("%s.array_alloc_make_err(%s, %s, %s, %s)", coll, alloc_txt, elem_txt, len_txt, cap_txt))
			} else {
				rep = rewriter_owned(r, fmt.aprintf("%s.array_alloc_make_err(%s, %s, %s)", coll, alloc_txt, elem_txt, len_txt))
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "make_dynamic_array_err")
			return true
		}

		if has_nonzero_len {
			visit_expr(r, len_expr, false, false, depth + 1)
			if cap_expr != nil && cap_expr != len_expr {
				visit_expr(r, cap_expr, false, false, depth + 1)
			}
			if alloc_expr != nil {
				visit_expr(r, alloc_expr, false, false, depth + 1)
			}

			elem_txt := da_elem_fallback
			if da_elem_expr != nil {
				elem_txt = edits_apply_range(r.src, da_elem_expr.pos.offset, da_elem_expr.end.offset, &r.edits, context.temp_allocator)
			}
			len_txt := edits_apply_range(r.src, len_expr.pos.offset, len_expr.end.offset, &r.edits, context.temp_allocator)
			len_txt = ensure_int_count_txt(r, len_expr, len_txt)
			alloc_txt := "context.allocator"
			if alloc_expr != nil {
				alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
			}

			coll := use_auto_import(r, .Collections)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if cap_expr != nil && cap_expr != len_expr {
				cap_txt := edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
				cap_txt = ensure_int_count_txt(r, cap_expr, cap_txt)
				rep = rewriter_owned(r, fmt.aprintf(
					"(proc(_a: Allocator, _n: int, _c: int) -> %s.Array(%s) {{ _arr := %s.array_alloc_make(_a, %s, _c); _ = %s.array_alloc_resize(&_arr, _n); return _arr }})(%s, %s, %s)",
					coll, elem_txt, coll, elem_txt, coll, alloc_txt, len_txt, cap_txt,
				))
			} else {
				rep = rewriter_owned(r, fmt.aprintf(
					"(proc(_a: Allocator, _n: int) -> %s.Array(%s) {{ _arr := %s.array_alloc_make(_a, %s, _n); _ = %s.array_alloc_resize(&_arr, _n); return _arr }})(%s, %s)",
					coll, elem_txt, coll, elem_txt, coll, alloc_txt, len_txt,
				))
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "make_dynamic_array_len")
			return true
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

		elem_txt := da_elem_fallback
		if da_elem_expr != nil {
			elem_txt = edits_apply_range(r.src, da_elem_expr.pos.offset, da_elem_expr.end.offset, &r.edits, context.temp_allocator)
		}
		cap_txt := "0"
		if cap_expr != nil {
			cap_txt = edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
			cap_txt = ensure_int_count_txt(r, cap_expr, cap_txt)
		}
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}

		coll := use_auto_import(r, .Collections)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_make(%s, %s, %s)", coll, alloc_txt, elem_txt, cap_txt))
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
			if alloc_expr == nil && is_allocator_expr(r, pos_args[0]) {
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
			cap_txt = ensure_int_count_txt(r, cap_expr, cap_txt)
		}
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}

		coll := use_auto_import(r, .Collections)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.map_alloc_make(%s, %s, %s, %s)", coll, alloc_txt, key_txt, val_txt, cap_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "make_map")
		return true
	}

	is_slice_make := false
	slice_elem_expr: ^ast.Expr
	slice_elem_fallback := ""
	if at, is_arr := e.args[0].derived_expr.(^ast.Array_Type); is_arr && at.len == nil && at.tag == nil && at.elem != nil {
		is_slice_make = true
		slice_elem_expr = at.elem
	} else {
		ti := type_from_expr(r, e.args[0])
		if ti.kind == .Slice && len(ti.elem_type) > 0 {
			is_slice_make = true
			slice_elem_fallback = ti.elem_type
		}
	}

	if is_slice_make {
		if slice_elem_expr != nil {
			visit_expr(r, slice_elem_expr, true, false, depth + 1)
		}

		pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
		len_expr: ^ast.Expr
		alloc_expr: ^ast.Expr

		for arg in e.args[1:] {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "allocator": alloc_expr = fv.value
					case "len":       len_expr = fv.value
					}
					continue
				}
			}
			append(&pos_args, arg)
		}

		if len(pos_args) >= 1 && len_expr == nil {
			len_expr = pos_args[0]
		}
		if len(pos_args) >= 2 && alloc_expr == nil {
			alloc_expr = pos_args[1]
		}

		if len_expr != nil {
			visit_expr(r, len_expr, false, false, depth + 1)
		}
		if alloc_expr != nil {
			visit_expr(r, alloc_expr, false, false, depth + 1)
		}

		elem_txt := slice_elem_fallback
		if slice_elem_expr != nil {
			elem_txt = edits_apply_range(r.src, slice_elem_expr.pos.offset, slice_elem_expr.end.offset, &r.edits, context.temp_allocator)
		}
		len_txt := "0"
		if len_expr != nil {
			len_txt = edits_apply_range(r.src, len_expr.pos.offset, len_expr.end.offset, &r.edits, context.temp_allocator)
			len_txt = ensure_int_count_txt(r, len_expr, len_txt)
		}
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}

		mem := use_auto_import(r, .Memory)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep: string
		if two_value {
			rep = rewriter_owned(r, fmt.aprintf("%s.allocator_make_slice_err(%s, %s, %s)", mem, alloc_txt, elem_txt, len_txt))
			inc_rule(r.stats, "make_slice_err")
		} else {
			rep = rewriter_owned(r, fmt.aprintf("%s.allocator_make_slice(%s, %s, %s)", mem, alloc_txt, elem_txt, len_txt))
			inc_rule(r.stats, "make_slice")
		}
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		return true
	}

	return false
}

@(private = "file")
is_byte_dynamic_array :: proc(pkg: ^Package_Symtab, ti: Type_Info) -> bool {
	if ti.kind != .Dynamic_Array do return false
	elem := strings.trim_space(ti.elem_type)
	if elem == "u8" || elem == "byte" do return true
	elem_ti := symtab_elem_type(pkg, ti)
	return elem_ti.type_name == "u8" || elem_ti.type_name == "byte"
}

@(private = "file")
try_rewrite_collection_builtin :: proc(r: ^Rewriter, e: ^ast.Call_Expr, is_expr_stmt: bool, depth: int) -> bool {
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	if !bok {
		return false
	}
	if bname == "free_all" {
		return rewrite_free_all_call(r, e, depth)
	}
	if len(e.args) < 1 {
		return false
	}

	switch bname {
	case "append_string", "append_strings":
		if len(e.args) < 2 do return false
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}
		coll := use_auto_import(r, .Collections)
		arg0_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		if len(e.args) == 2 {
			arg1_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice(%s, transmute([]u8)(%s))", coll, arg0_txt, arg1_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "append_string_to_bytes")
			return true
		}
		if is_expr_stmt {
			b := strings.builder_make(context.temp_allocator)
			for arg, i in e.args[1:] {
				if i > 0 do strings.write_string(&b, "; ")
				atxt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
				fmt.sbprintf(&b, "%s.array_alloc_append_slice(%s, transmute([]u8)(%s))", coll, arg0_txt, atxt)
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "append_string_to_bytes")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "append_multi_string_expr", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 56)])
		return false

	case "append", "append_elem", "append_elems", "append_soa":
		if len(e.args) < 2 do return false
		if len(e.args) == 2 {
			if e.ellipsis.kind == .Ellipsis {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				coll := use_auto_import(r, .Collections)
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice", coll))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				edit_replace(&r.edits, e.ellipsis.pos.offset, e.ellipsis.pos.offset + len(e.ellipsis.text), "", depth)
				inc_rule(r.stats, "append_slice")
				return true
			}
			if el, is_el := e.args[1].derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, el.expr, false, false, depth + 1)
				coll := use_auto_import(r, .Collections)
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice", coll))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				edit_replace(&r.edits, el.pos.offset, el.expr.pos.offset, "", depth)
				inc_rule(r.stats, "append_slice")
				return true
			}
			arr_ti := infer_expr(r, e.args[0])
			arg1_ti := infer_expr(r, e.args[1])
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			if is_byte_dynamic_array(r.pkg, arr_ti) && arg1_ti.kind == .String {
				arg0_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				arg1_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append_slice(%s, transmute([]u8)(%s))", coll, arg0_txt, arg1_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "append_string_to_bytes")
				return true
			}
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "append_elem")
			return true
		}
		// Multi-argument `append(&a, x, y, ...)`: handle string args into byte arrays, or lower to `array_alloc_append_slice(&a, []T{x, y, ...})`.
		ti := infer_expr(r, e.args[0])
		has_string_arg := false
		if is_byte_dynamic_array(r.pkg, ti) {
			for arg in e.args[1:] {
				if infer_expr(r, arg).kind == .String {
					has_string_arg = true
					break
				}
			}
		}
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}
		coll := use_auto_import(r, .Collections)
		if has_string_arg && is_expr_stmt {
			arg0_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			for arg, i in e.args[1:] {
				if i > 0 do strings.write_string(&b, "; ")
				atxt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
				if infer_expr(r, arg).kind == .String {
					fmt.sbprintf(&b, "%s.array_alloc_append_slice(%s, transmute([]u8)(%s))", coll, arg0_txt, atxt)
				} else {
					fmt.sbprintf(&b, "%s.array_alloc_append(%s, %s)", coll, arg0_txt, atxt)
				}
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "append_string_to_bytes")
			return true
		}
		if ti.kind == .Dynamic_Array && len(ti.elem_type) > 0 && !strings.contains(ti.elem_type, "[dynamic]") && !strings.contains(ti.elem_type, "map[") {
			arg0_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			elem_type_txt := ti.elem_type
			if !strings.contains_rune(elem_type_txt, '.') {
				if cl1, is_cl1 := unwrap_parens(e.args[1]).derived_expr.(^ast.Comp_Lit); is_cl1 && cl1.type != nil {
					elem_type_txt = strings.trim_space(edits_apply_range(r.src, cl1.type.pos.offset, cl1.type.end.offset, &r.edits, context.temp_allocator))
				} else if len(ti.pkg_dir) > 0 {
					for imp_alias, imp_dir in r.import_pkg_dirs {
						if imp_dir == ti.pkg_dir {
							elem_type_txt = fmt.tprintf("%s.%s", imp_alias, elem_type_txt)
							break
						}
					}
				}
			}
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s.array_alloc_append_slice(%s, []%s", coll, arg0_txt, elem_type_txt)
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
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_append", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "append_elem")
		record_flag(r.stats, r.filename, e.pos, "append_multi_arg", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 56)])
		return true

	case "clear_dynamic_array", "clear_soa":
		if len(e.args) != 1 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		coll := use_auto_import(r, .Collections)
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_clear", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "clear_dynamic_array")
		return true

	case "clear":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_clear", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "clear_dynamic_array")
			return true
		}
		if ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_clear", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "clear_map")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_clear", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "reserve", "reserve_soa":
		if len(e.args) != 2 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || bname == "reserve_soa" {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			if is_expr_stmt {
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_reserve", coll))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			} else {
				a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s.Allocator_Error.None if %s.array_alloc_reserve(%s, %s) else %s.Allocator_Error.Out_Of_Memory)", mem, coll, a0, a1, mem))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			}
			inc_rule(r.stats, "reserve_dynamic_array")
			return true
		}
		if ti.kind == .Map {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			if is_expr_stmt {
				callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_reserve", coll))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			} else {
				a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s.Allocator_Error.None if %s.map_alloc_reserve(%s, %s) else %s.Allocator_Error.Out_Of_Memory)", mem, coll, a0, a1, mem))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			}
			inc_rule(r.stats, "reserve_map")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_reserve", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "resize", "non_zero_resize", "resize_soa", "non_zero_resize_soa":
		return rewrite_resize_call(r, e, is_expr_stmt, depth)

	case "shrink", "shrink_soa":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || bname == "shrink_soa" {
			for arg in e.args {
				visit_expr(r, arg, false, false, depth + 1)
			}
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_shrink", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "shrink_dynamic_array")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_shrink", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "raw_data":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Json_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			base_txt := postfix_base_text(r, e.args[0])
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.data", base_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "raw_data_dynamic_array")
			return true
		}

	case "pop", "pop_soa":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Other || bname == "pop_soa" {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_pop_or_zero", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "pop_dynamic_array")
			return true
		}

	case "pop_safe", "pop_safe_soa":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Other || bname == "pop_safe_soa" {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_pop", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "pop_safe_dynamic_array")
			return true
		}

	case "pop_front", "pop_front_soa":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Other || bname == "pop_front_soa" {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_pop_front_or_zero", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "pop_front_dynamic_array")
			return true
		}

	case "pop_front_safe", "pop_front_safe_soa":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Other || bname == "pop_front_safe_soa" {
			visit_expr(r, e.args[0], false, false, depth + 1)
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_pop_front", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "pop_front_safe_dynamic_array")
			return true
		}

	case "inject_at", "inject_at_elem", "inject_at_elems", "inject_at_soa":
		if len(e.args) != 3 do return false
		is_spread := e.ellipsis.kind == .Ellipsis
		slice_expr := e.args[2]
		if el, is_el := e.args[2].derived_expr.(^ast.Ellipsis); is_el {
			is_spread = true
			if el.expr != nil {
				slice_expr = el.expr
			}
		}
		if is_spread {
			record_flag(r.stats, r.filename, e.pos, "inject_at_spread", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 56)])
			arr_ti := infer_expr(r, e.args[0])
			if arr_ti.kind == .Dynamic_Array && len(arr_ti.elem_type) > 0 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				visit_expr(r, slice_expr, false, false, depth + 1)
				arr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				idx_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				slice_txt := edits_apply_range(r.src, slice_expr.pos.offset, slice_expr.end.offset, &r.edits, context.temp_allocator)
				coll := use_auto_import(r, .Collections)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_arr: ^%s.Array(%s), _idx: int, _src: []%s) {{ for _item, _k in _src {{ %s.array_alloc_inject_at(_arr, _idx + _k, _item) }} }})(%s, %s, %s)",
					coll, arr_ti.elem_type, arr_ti.elem_type, coll, arr_txt, idx_txt, slice_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "inject_at_spread_dynamic_array")
				return true
			}
			return false
		}
		for arg in e.args {
			visit_expr(r, arg, false, false, depth + 1)
		}
		coll := use_auto_import(r, .Collections)
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_inject_at", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "inject_at_dynamic_array")
		return true

	case "ordered_remove", "ordered_remove_soa":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		coll := use_auto_import(r, .Collections)
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_ordered_remove", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "ordered_remove_dynamic_array")
		return true

	case "unordered_remove", "unordered_remove_soa":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		coll := use_auto_import(r, .Collections)
		callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_unordered_remove", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "unordered_remove_dynamic_array")
		return true

	case "remove_range", "remove_range_soa":
		if len(e.args) != 3 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || bname == "remove_range_soa" {
			for arg in e.args {
				visit_expr(r, arg, false, false, depth + 1)
			}
			coll := use_auto_import(r, .Collections)
			callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_remove_range", coll))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "remove_range_dynamic_array")
			return true
		}
		record_flag(r.stats, r.filename, e.pos, "untracked_remove_range", r.src[e.pos.offset:min(e.end.offset, e.pos.offset + 48)])
		return false

	case "delete_key":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		coll := use_auto_import(r, .Collections)
		callee := rewriter_owned(r, fmt.aprintf("%s.map_alloc_delete_key", coll))
		edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
		inc_rule(r.stats, "delete_key_map")
		return true

	case "new":
		return rewrite_new_call(r, e, depth)

	case "new_clone":
		return rewrite_new_clone_call(r, e, depth)

	case "free":
		return rewrite_free_call(r, e, depth)

	case "delete", "delete_soa":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		ti := infer_expr(r, e.args[0])
		if len(e.args) == 1 && (ti.kind == .Dynamic_Array || ti.kind == .Map || bname == "delete_soa") {
			visit_expr(r, e.args[0], false, false, depth + 1)
			ptr_txt := ptr_arg_text(r, e.args[0], ti)
			coll := use_auto_import(r, .Collections)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if ti.kind == .Map {
				rep = rewriter_owned(r, fmt.aprintf("%s.map_alloc_destroy(%s)", coll, ptr_txt))
				inc_rule(r.stats, "delete_map")
			} else {
				rep = rewriter_owned(r, fmt.aprintf("%s.array_alloc_destroy(%s)", coll, ptr_txt))
				inc_rule(r.stats, "delete_dynamic_array")
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			return true
		}

		// Non-dynamic-array, non-map `delete(x)` / `delete(x, alloc)` -> `memory.allocator_free_string` or `allocator_free_slice`.
		alloc_expr: ^ast.Expr
		if len(e.args) == 2 {
			a, ok := unwrap_allocator_arg(e.args[1])
			if !ok do return false
			alloc_expr = a
		}
		visit_expr(r, e.args[0], false, false, depth + 1)
		if alloc_expr != nil {
			visit_expr(r, alloc_expr, false, false, depth + 1)
		}
		val_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}
		mem := use_auto_import(r, .Memory)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep: string
		if ti.kind == .String {
			rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_string(%s, %s)", mem, alloc_txt, val_txt))
			inc_rule(r.stats, "delete_string")
		} else {
			rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_slice(%s, %s)", mem, alloc_txt, val_txt))
			inc_rule(r.stats, "delete_slice")
		}
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		return true

	case "len":
		if len(e.args) != 1 do return false
		if se, is_se := e.args[0].derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
			if se.field.name == "buf" && infer_expr(r, se.expr).type_name == "strings.Builder" {
				visit_expr(r, se.expr, false, false, depth + 1)
				base_txt := postfix_base_text(r, se.expr)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.length", base_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "len_strings_builder_buf")
				return true
			}
			if (se.field.name == "used_blocks" || se.field.name == "unused_blocks") &&
			   infer_expr(r, se.expr).pkg_dir == BUILTIN_MEM_PKG &&
			   infer_expr(r, se.expr).type_name == "Dynamic_Arena" {
				if se.field.name == "unused_blocks" {
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					edit_replace(&r.edits, e.pos.offset, e.end.offset, "0", depth)
					inc_rule(r.stats, "dynamic_arena_unused_blocks_len")
					return true
				}
				visit_expr(r, se.expr, false, false, depth + 1)
				base_txt := postfix_base_text(r, se.expr)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("((%s.total_reserved / %s.block_size - 1) if %s.block_size > 0 && %s.total_reserved >= %s.block_size else 0)", base_txt, base_txt, base_txt, base_txt, base_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "dynamic_arena_used_blocks_len")
				return true
			}
		}
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Map || ti.kind == .Json_Object || ti.kind == .Json_Array {
			visit_expr(r, e.args[0], false, false, depth + 1)
			base_txt := postfix_base_text(r, e.args[0])
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.count", base_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "len_container")
			return true
		}

	case "type_info_of":
		if len(e.args) != 1 do return false
		arg := e.args[0]
		ref_alias := use_auto_import(r, .Reflect)
		if is_type_expr_for_type_info_of(r, arg) {
			visit_expr(r, arg, true, false, depth + 1)
			arg_txt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.type_info_of(typeid_of(%s))", ref_alias, arg_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "type_info_of_type")
			return true
		}
		visit_expr(r, arg, false, false, depth + 1)
		arg_txt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.type_info_of(%s)", ref_alias, arg_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "type_info_of_value")
		return true

	case "cap":
		if len(e.args) != 1 do return false
		ti := infer_expr(r, e.args[0])
		if ti.kind == .Dynamic_Array || ti.kind == .Json_Array {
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
rewrite_strings_builder_make :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, is_len_cap: bool, depth: int) -> bool {
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	cap_expr: ^ast.Expr
	alloc_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":       alloc_expr = fv.value
				case "cap", "capacity": cap_expr = fv.value
				case "len":
					if cap_expr == nil do cap_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}

	if is_len_cap {
		// `strings.builder_make_len_cap(len, cap[, alloc])`
		if len(pos_args) >= 2 && cap_expr == nil {
			cap_expr = pos_args[1]
		}
		if len(pos_args) >= 3 && alloc_expr == nil {
			alloc_expr = pos_args[2]
		}
	} else {
		switch len(pos_args) {
		case 0:
		case 1:
			if alloc_expr == nil {
				if _, is_int := eval_simple_int(pos_args[0]); is_int {
					if cap_expr == nil do cap_expr = pos_args[0]
				} else {
					alloc_expr = pos_args[0]
				}
			} else if cap_expr == nil {
				cap_expr = pos_args[0]
			}
		case 2:
			if alloc_expr == nil && is_allocator_expr(r, pos_args[1]) {
				if cap_expr == nil do cap_expr = pos_args[0]
				alloc_expr = pos_args[1]
			} else if cap_expr == nil {
				cap_expr = pos_args[1]
			}
		case:
			if len(pos_args) >= 3 {
				if cap_expr == nil do cap_expr = pos_args[1]
				if alloc_expr == nil do alloc_expr = pos_args[2]
			}
		}
	}

	if cap_expr != nil {
		visit_expr(r, cap_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if cap_expr != nil {
		cap_txt := edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_builder_make(%s, %s)", pkg_alias, alloc_txt, cap_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_builder_make(%s)", pkg_alias, alloc_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strings_builder_make")
	return true
}

@(private = "file")
rewrite_strings_clone_to_cstring_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	str_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "s":         str_expr = fv.value
				}
				continue
			}
		}
		if str_expr == nil {
			str_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if str_expr == nil do return false

	visit_expr(r, str_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	str_txt := edits_apply_range(r.src, str_expr.pos.offset, str_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.clone_to_cstring(%s, %s)", pkg_alias, alloc_txt, str_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strings_clone_to_cstring")
	return true
}

@(private = "file")
rewrite_filepath_abs_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	path_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":  alloc_expr = fv.value
				case "path", "p":  path_expr = fv.value
				}
				continue
			}
		}
		if path_expr == nil {
			path_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if path_expr == nil do return false

	visit_expr(r, path_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	path_txt := edits_apply_range(r.src, path_expr.pos.offset, path_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	os_alias := use_auto_import(r, .Os)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.path_abs(%s, %s)", os_alias, alloc_txt, path_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "filepath_abs_to_os")
	return true
}

@(private = "file")
rewrite_strings_split_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, fn_name: string, has_sep: bool, depth: int) -> bool {
	s_expr: ^ast.Expr
	sep_expr: ^ast.Expr
	alloc_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "s":         s_expr = fv.value
				case "sep":       sep_expr = fv.value
				}
				continue
			}
		}
		if s_expr == nil {
			s_expr = arg
		} else if has_sep && sep_expr == nil {
			sep_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}

	if s_expr == nil do return false
	if has_sep && sep_expr == nil do return false

	visit_expr(r, s_expr, false, false, depth + 1)
	if sep_expr != nil {
		visit_expr(r, sep_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if has_sep {
		sep_txt := edits_apply_range(r.src, sep_expr.pos.offset, sep_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s, %s)", pkg_alias, fn_name, alloc_txt, s_txt, sep_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s)", pkg_alias, fn_name, alloc_txt, s_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, fmt.tprintf("strings_%s", fn_name))
	return true
}

@(private = "file")
rewrite_strings_split_n_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	s_expr: ^ast.Expr
	sep_expr: ^ast.Expr
	n_expr: ^ast.Expr
	alloc_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "s":         s_expr = fv.value
				case "sep":       sep_expr = fv.value
				case "n":         n_expr = fv.value
				}
				continue
			}
		}
		if s_expr == nil {
			s_expr = arg
		} else if sep_expr == nil {
			sep_expr = arg
		} else if n_expr == nil {
			n_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}

	if s_expr == nil || sep_expr == nil || n_expr == nil do return false

	visit_expr(r, s_expr, false, false, depth + 1)
	visit_expr(r, sep_expr, false, false, depth + 1)
	visit_expr(r, n_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
	sep_txt := edits_apply_range(r.src, sep_expr.pos.offset, sep_expr.end.offset, &r.edits, context.temp_allocator)
	n_txt := edits_apply_range(r.src, n_expr.pos.offset, n_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.split_n_alloc(%s, %s, %s, %s)", pkg_alias, alloc_txt, s_txt, sep_txt, n_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strings_split_n_alloc")
	return true
}

@(private = "file")
Fmt_Printf_Kind :: enum u8 {
	Sbprintf,
	Sbprintfln,
	Aprintf,
	Tprintf,
	Tprintfln,
	Ctprintf,
	Bprintf,
	Printf,
	Printfln,
	Eprintf,
	Eprintfln,
}

@(private = "file")
append_newline_to_double_quoted_lit :: proc(expr: ^ast.Expr, rendered: string) -> (out: string, ok: bool) {
	u := unwrap_parens(expr)
	if lit, is_lit := u.derived_expr.(^ast.Basic_Lit); is_lit && lit.tok.kind == .String {
		if len(rendered) >= 2 && rendered[0] == '"' && rendered[len(rendered) - 1] == '"' {
			return fmt.tprintf("%s\\n\"", rendered[:len(rendered) - 1]), true
		}
	}
	return "", false
}

@(private = "file")
is_fmt_scalar_field :: proc(ti: Type_Info) -> bool {
	if ti.is_ptr do return false
	#partial switch ti.kind {
	case .String, .Enum, .Bit_Set, .Json_Parse_Error:
		return true
	case .Slice:
		return strings.trim_space(ti.elem_type) == "u8" || strings.trim_space(ti.raw_type) == "[]u8"
	case .Other:
		if ti.pkg_dir == BUILTIN_TIME_PKG && ti.type_name == "Duration" do return true
		name := ti.type_name if len(ti.type_name) > 0 else strings.trim_space(ti.raw_type)
		switch name {
		case "bool", "int", "uint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64",
		     "uintptr", "f16", "f32", "f64", "rune", "cstring", "rawptr":
			return true
		}
	}
	return false
}

@(private = "file")
emit_fmt_scalar_field_arg :: proc(r: ^Rewriter, b: ^strings.Builder, pkg_alias: string, field_expr_txt: string, fti: Type_Info) {
	if fti.kind == .Json_Parse_Error {
		fmt.sbprintf(b, ", %s.value(int(%s.kind))", pkg_alias, field_expr_txt)
	} else if fti.kind == .Enum {
		fmt.sbprintf(b, ", %s.value(int(%s))", pkg_alias, field_expr_txt)
	} else if fti.kind == .Bit_Set {
		fmt.sbprintf(b, ", %s.value(u64(%s))", pkg_alias, field_expr_txt)
	} else if fti.pkg_dir == BUILTIN_TIME_PKG && fti.type_name == "Duration" {
		fmt.sbprintf(b, ", %s.value(i64(%s))", pkg_alias, field_expr_txt)
	} else if fti.type_name == "f16" || fti.raw_type == "f16" {
		math_alias := use_auto_import(r, .Math)
		fmt.sbprintf(b, ", %s.value(%s.f16_to_f32(%s))", pkg_alias, math_alias, field_expr_txt)
	} else if fti.type_name == "cstring" || fti.raw_type == "cstring" {
		fmt.sbprintf(b, ", %s.value(string(%s))", pkg_alias, field_expr_txt)
	} else {
		fmt.sbprintf(b, ", %s.value(%s)", pkg_alias, field_expr_txt)
	}
}

@(private = "file")
extract_printf_verbs :: proc(pat_txt: string, allocator := context.temp_allocator) -> []u8 {
	verbs := make([dynamic]u8, 0, 8, allocator)
	i := 0
	for i < len(pat_txt) {
		if pat_txt[i] != '%' {
			i += 1
			continue
		}
		if i + 1 < len(pat_txt) && pat_txt[i + 1] == '%' {
			i += 2
			continue
		}
		i += 1
		// Skip flags, width, precision (`-`, `+`, ` `, `#`, `0`..`9`, `.`, `*`).
		for i < len(pat_txt) {
			c := pat_txt[i]
			if c == '*' {
				append(&verbs, u8('d'))
				i += 1
				continue
			}
			if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
				append(&verbs, c)
				i += 1
				break
			}
			if c == '-' || c == '+' || c == ' ' || c == '#' || c == '.' || (c >= '0' && c <= '9') {
				i += 1
				continue
			}
			break
		}
	}
	return verbs[:]
}

@(private = "file")
is_string_lit_concat :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	if u == nil do return false
	#partial switch e in u.derived_expr {
	case ^ast.Basic_Lit:
		return e.tok.kind == .String
	case ^ast.Binary_Expr:
		return e.op.kind == .Add && is_string_lit_concat(e.left) && is_string_lit_concat(e.right)
	}
	return false
}

@(private = "file")
emit_fmt_fixed_array_arg :: proc(r: ^Rewriter, b: ^strings.Builder, pkg_alias: string, base_txt: string, arr_ti: Type_Info, depth: int) {
	elem_ti := symtab_elem_type(r.pkg, arr_ti, &r.import_pkg_dirs)
	fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"[", pkg_alias, pkg_alias)
	for fi in 0 ..< arr_ti.fixed_len {
		if fi > 0 do strings.write_string(b, ", ")
		strings.write_string(b, "%v")
	}
	strings.write_string(b, "]\"")
	for fi in 0 ..< arr_ti.fixed_len {
		elem_txt := fmt.tprintf("%s[%d]", base_txt, fi)
		if elem_ti.kind == .Fixed_Array && !elem_ti.is_ptr && elem_ti.fixed_len >= 1 && elem_ti.fixed_len <= 4 && depth < 3 {
			emit_fmt_fixed_array_arg(r, b, pkg_alias, elem_txt, elem_ti, depth + 1)
		} else if elem_ti.kind == .Enum && !elem_ti.is_ptr {
			fmt.sbprintf(b, ", %s.value(int(%s))", pkg_alias, elem_txt)
		} else if is_f16_type_info(elem_ti) && !elem_ti.is_ptr {
			math_alias := use_auto_import(r, .Math)
			fmt.sbprintf(b, ", %s.value(%s.f16_to_f32(%s))", pkg_alias, math_alias, elem_txt)
		} else {
			fmt.sbprintf(b, ", %s.value(%s)", pkg_alias, elem_txt)
		}
	}
	strings.write_string(b, "))")
}

@(private = "file")
emit_fmt_value_arg :: proc(r: ^Rewriter, b: ^strings.Builder, pkg_alias: string, expr: ^ast.Expr, is_spread: bool, verb: u8 = 0) {
	val_txt := edits_apply_range(r.src, expr.pos.offset, expr.end.offset, &r.edits, context.temp_allocator)
	if is_spread {
		fmt.sbprintf(b, ", ..%s", val_txt)
		return
	}
	va_ti := infer_expr(r, expr)
	if va_ti.kind == .Json_Parse_Error && !va_ti.is_ptr {
		base_txt := postfix_base_text(r, expr)
		fmt.sbprintf(b, ", %s.value(int(%s.kind))", pkg_alias, base_txt)
		inc_rule(r.stats, "fmt_value_json_parse_error")
	} else if va_ti.kind == .Enum && !va_ti.is_ptr {
		want_name := verb == 0 || verb == 'v' || verb == 's' || verb == 'q' || verb == 'w'
		if want_name {
			if variants, type_str, ok := lookup_enum_info(r, va_ti); ok && len(variants) > 0 {
				fmt.sbprintf(b, ", %s.value((proc \"contextless\" (_v: %s) -> string {{ #partial switch _v {{", pkg_alias, type_str)
				for vname in variants {
					fmt.sbprintf(b, " case .%s: return %q;", vname, vname)
				}
				fmt.sbprintf(b, " }}; return \"\" }})(%s))", val_txt)
				inc_rule(r.stats, "fmt_value_enum")
				return
			}
		}
		fmt.sbprintf(b, ", %s.value(int(%s))", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_enum")
	} else if va_ti.kind == .Bit_Set && !va_ti.is_ptr {
		fmt.sbprintf(b, ", %s.value(u64(%s))", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_bit_set")
	} else if va_ti.pkg_dir == BUILTIN_TIME_PKG && va_ti.type_name == "Duration" && !va_ti.is_ptr {
		fmt.sbprintf(b, ", %s.value(i64(%s))", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_duration")
	} else if va_ti.type_name == "f16" && !va_ti.is_ptr {
		math_alias := use_auto_import(r, .Math)
		fmt.sbprintf(b, ", %s.value(%s.f16_to_f32(%s))", pkg_alias, math_alias, val_txt)
		inc_rule(r.stats, "fmt_value_f16")
	} else if (va_ti.type_name == "cstring" || va_ti.raw_type == "cstring") && !va_ti.is_ptr {
		fmt.sbprintf(b, ", %s.value(string(%s))", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_cstring")
	} else if (va_ti.type_name == "any" && !va_ti.is_ptr) || is_any_comp_lit(expr) {
		fmt.sbprintf(b, ", %s.value((%s).data)", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_any")
	} else if (va_ti.type_name == "typeid" || va_ti.raw_type == "typeid") && !va_ti.is_ptr {
		fmt.sbprintf(
			b,
			", %s.value((proc \"contextless\" (_id: typeid) -> string {{ switch _id {{ case typeid_of(bool): return \"bool\"; case typeid_of(string): return \"string\"; case typeid_of(cstring): return \"cstring\"; case typeid_of(rune): return \"rune\"; case typeid_of(rawptr): return \"rawptr\"; case typeid_of(int): return \"int\"; case typeid_of(uint): return \"uint\"; case typeid_of(uintptr): return \"uintptr\"; case typeid_of(i8): return \"i8\"; case typeid_of(i16): return \"i16\"; case typeid_of(i32): return \"i32\"; case typeid_of(i64): return \"i64\"; case typeid_of(u8): return \"u8\"; case typeid_of(u16): return \"u16\"; case typeid_of(u32): return \"u32\"; case typeid_of(u64): return \"u64\"; case typeid_of(f32): return \"f32\"; case typeid_of(f64): return \"f64\"; }}; return \"typeid\" }})(%s))",
			pkg_alias,
			val_txt,
		)
		inc_rule(r.stats, "fmt_value_typeid")
	} else if va_ti.kind == .Fixed_Array && !va_ti.is_ptr && va_ti.fixed_len >= 1 && va_ti.fixed_len <= 4 {
		base_txt := postfix_base_text(r, expr)
		emit_fmt_fixed_array_arg(r, b, pkg_alias, base_txt, va_ti, 0)
		inc_rule(r.stats, "fmt_value_fixed_array")
	} else if va_ti.kind == .Fixed_Array && !va_ti.is_ptr {
		fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"[len=%%d]\", %s.value(len(%s))))", pkg_alias, pkg_alias, pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_fixed_array_len")
	} else if va_ti.kind == .Slice && !va_ti.is_ptr && strings.trim_space(va_ti.elem_type) != "u8" && strings.trim_space(va_ti.raw_type) != "[]u8" {
		fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"[len=%%d]\", %s.value(len(%s))))", pkg_alias, pkg_alias, pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_slice")
	} else if va_ti.kind == .Dynamic_Array && !va_ti.is_ptr {
		base_txt := postfix_base_text(r, expr)
		fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"[len=%%d]\", %s.value(%s.count)))", pkg_alias, pkg_alias, pkg_alias, base_txt)
		inc_rule(r.stats, "fmt_value_dynamic_array")
	} else if !va_ti.is_ptr && (va_ti.type_name == "Maybe" || strings.has_prefix(va_ti.raw_type, "Maybe(")) {
		fmt.sbprintf(b, ", %s.value(\"<Maybe>\")", pkg_alias)
		inc_rule(r.stats, "fmt_value_union")
	} else if va_ti.is_distinct && !va_ti.is_ptr && va_ti.kind == .String {
		fmt.sbprintf(b, ", %s.value(string(%s))", pkg_alias, val_txt)
		inc_rule(r.stats, "fmt_value_distinct_scalar")
	} else if va_ti.is_distinct && !va_ti.is_ptr && va_ti.kind == .Other && is_primitive_type_name(va_ti.type_name) {
		fmt.sbprintf(b, ", %s.value(%s(%s))", pkg_alias, va_ti.type_name, val_txt)
		inc_rule(r.stats, "fmt_value_distinct_scalar")
	} else if va_ti.kind == .Union && !va_ti.is_ptr {
		label := va_ti.type_name if len(va_ti.type_name) > 0 else "union"
		fmt.sbprintf(b, ", %s.value(\"<%s>\")", pkg_alias, label)
		inc_rule(r.stats, "fmt_value_union")
	} else if !va_ti.is_ptr && (va_ti.type_name == "os.Process_State" || va_ti.raw_type == "os.Process_State") {
		if is_pure_swizzle_base(expr) {
			base_txt := postfix_base_text(r, expr)
			fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"{{pid=%%d, exit_code=%%d, exited=%%v}}\", %s.value(%s.pid), %s.value(%s.exit_code), %s.value(%s.exited)))",
				pkg_alias, pkg_alias, pkg_alias, base_txt, pkg_alias, base_txt, pkg_alias, base_txt)
		} else {
			fmt.sbprintf(b, ", %s.value(\"<Process_State>\")", pkg_alias)
		}
		inc_rule(r.stats, "fmt_value_struct")
	} else if !va_ti.is_ptr && len(va_ti.type_name) > 0 {
		if si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, va_ti.type_name, va_ti.pkg_dir); sok && si != nil {
			can_expand := is_pure_swizzle_base(expr) && len(si.field_order) >= 1 && len(si.field_order) <= 4 && len(si.using_types) == 0 && len(si.bit_fields) == 0
			if can_expand {
				for fname in si.field_order {
					fti, has_f := si.fields[fname]
					if !has_f {
						can_expand = false
						break
					}
					rfti := symtab_resolve_alias(r.pkg, fti, &r.scopes)
					if !is_fmt_scalar_field(rfti) {
						can_expand = false
						break
					}
				}
			}
			if can_expand {
				base_txt := postfix_base_text(r, expr)
				fmt.sbprintf(b, ", %s.value(%s.printf_alloc(context.allocator, \"{{", pkg_alias, pkg_alias)
				for fname, fi in si.field_order {
					if fi > 0 do strings.write_string(b, ", ")
					fmt.sbprintf(b, "%s=%%v", fname)
				}
				strings.write_string(b, "}\"")
				for fname in si.field_order {
					fti := symtab_resolve_alias(r.pkg, si.fields[fname], &r.scopes)
					field_expr_txt := fmt.tprintf("%s.%s", base_txt, fname)
					emit_fmt_scalar_field_arg(r, b, pkg_alias, field_expr_txt, fti)
				}
				strings.write_string(b, "))")
				inc_rule(r.stats, "fmt_value_struct_fields")
			} else {
				fmt.sbprintf(b, ", %s.value(\"<%s>\")", pkg_alias, va_ti.type_name)
				inc_rule(r.stats, "fmt_value_struct")
			}
		} else {
			fmt.sbprintf(b, ", %s.value(%s)", pkg_alias, val_txt)
		}
	} else {
		fmt.sbprintf(b, ", %s.value(%s)", pkg_alias, val_txt)
	}
}

@(private = "file")
try_rewrite_transmute_raw_slice :: proc(r: ^Rewriter, e: ^ast.Type_Cast, depth: int) -> bool {
	if e == nil || e.tok.kind != .Transmute || e.type == nil || e.expr == nil do return false
	arr, is_arr := e.type.derived_expr.(^ast.Array_Type)
	if !is_arr || arr.len != nil || arr.elem == nil do return false
	cl, is_cl := unwrap_parens(e.expr).derived_expr.(^ast.Comp_Lit)
	if !is_cl || cl.type == nil || len(cl.elems) != 2 do return false
	se, is_se := cl.type.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != "Raw_Slice" do return false
	pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident)
	if !is_pkg || !(pkg_id.name in r.runtime_aliases) || scope_has_local(&r.scopes, pkg_id.name) do return false

	data_expr: ^ast.Expr
	len_expr: ^ast.Expr
	pos_idx := 0
	for elem in cl.elems {
		if elem == nil do return false
		if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
			fid, fok := fv.field.derived_expr.(^ast.Ident)
			if !fok do return false
			switch fid.name {
			case "data": data_expr = fv.value
			case "len":  len_expr = fv.value
			case:        return false
			}
		} else {
			if pos_idx == 0 {
				data_expr = elem
			} else if pos_idx == 1 {
				len_expr = elem
			} else {
				return false
			}
			pos_idx += 1
		}
	}
	if data_expr == nil || len_expr == nil do return false

	visit_expr(r, arr.elem, true, false, depth + 1)
	visit_expr(r, data_expr, false, false, depth + 1)
	visit_expr(r, len_expr, false, false, depth + 1)
	elem_txt := edits_apply_range(r.src, arr.elem.pos.offset, arr.elem.end.offset, &r.edits, context.temp_allocator)
	data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
	len_txt := edits_apply_range(r.src, len_expr.pos.offset, len_expr.end.offset, &r.edits, context.temp_allocator)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("([^]%s)(%s)[:%s]", elem_txt, data_txt, len_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "transmute_raw_slice")
	return true
}

@(private = "file")
is_runtime_raw_type_sel :: proc(r: ^Rewriter, expr: ^ast.Expr, want_name: string) -> bool {
	u := unwrap_parens(expr)
	if u == nil do return false
	se, is_se := u.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil || se.field.name != want_name do return false
	pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident)
	if !is_pkg || !(pkg_id.name in r.runtime_aliases) || scope_has_local(&r.scopes, pkg_id.name) do return false
	return true
}

@(private = "file")
is_runtime_raw_dyn_array_ptr_type :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	u := unwrap_parens(expr)
	if u == nil do return false
	pt, is_pt := u.derived_expr.(^ast.Pointer_Type)
	if !is_pt || pt.elem == nil do return false
	return is_runtime_raw_type_sel(r, pt.elem, "Raw_Dynamic_Array")
}

// Lowers `offset_of`/`size_of`/`align_of` on `runtime.Raw_Dynamic_Array` and `runtime.Raw_Slice`
// to Formula's `collections.Array(u8)` and slice layout.
@(private = "file")
try_rewrite_runtime_raw_layout_builtin :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	bname, _, bok := extract_builtin_callee_name(r, e.expr)
	if !bok do return false

	switch bname {
	case "offset_of":
		if len(e.args) != 2 do return false
		fid, fok := e.args[1].derived_expr.(^ast.Ident)
		if !fok do return false
		if is_runtime_raw_type_sel(r, e.args[0], "Raw_Dynamic_Array") {
			mapped_field := ""
			switch fid.name {
			case "len":       mapped_field = "count"
			case "cap":       mapped_field = "capacity"
			case "data":      mapped_field = "data"
			case "allocator": mapped_field = "allocator"
			case:             return false
			}
			coll := use_auto_import(r, .Collections)
			rep := rewriter_owned(r, fmt.aprintf("offset_of(%s.Array(u8), %s)", coll, mapped_field))
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "offset_of_raw_dynamic_array")
			return true
		}
		if is_runtime_raw_type_sel(r, e.args[0], "Raw_Slice") {
			rep := ""
			switch fid.name {
			case "data": rep = "0"
			case "len":  rep = "size_of(rawptr)"
			case:        return false
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "offset_of_raw_slice")
			return true
		}
	case "size_of", "align_of":
		if len(e.args) != 1 do return false
		if is_runtime_raw_type_sel(r, e.args[0], "Raw_Dynamic_Array") {
			coll := use_auto_import(r, .Collections)
			rep := rewriter_owned(r, fmt.aprintf("%s(%s.Array(u8))", bname, coll))
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "size_of_raw_dynamic_array")
			return true
		}
		if is_runtime_raw_type_sel(r, e.args[0], "Raw_Slice") {
			rep := rewriter_owned(r, fmt.aprintf("%s([]u8)", bname))
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "size_of_raw_slice")
			return true
		}
	}
	return false
}

// Lowers `(^runtime.Raw_Dynamic_Array)(dyn_ptr)` -> `dyn_ptr` when `dyn_ptr` is already a `^collections.Array(T)`.
@(private = "file")
try_rewrite_raw_dyn_array_cast_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) != 1 do return false
	if !is_runtime_raw_dyn_array_ptr_type(r, e.expr) do return false
	arg_ti := infer_expr(r, e.args[0])
	if arg_ti.kind != .Dynamic_Array do return false
	visit_expr(r, e.args[0], false, false, depth + 1)
	arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(arg_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "raw_dynamic_array_cast_unwrap")
	return true
}

// Lowers `cast(^runtime.Raw_Dynamic_Array)dyn_ptr` -> `dyn_ptr` when `dyn_ptr` is already a `^collections.Array(T)`.
@(private = "file")
try_rewrite_raw_dyn_array_type_cast :: proc(r: ^Rewriter, e: ^ast.Type_Cast, depth: int) -> bool {
	if e == nil || e.tok.kind != .Cast || e.type == nil || e.expr == nil do return false
	if !is_runtime_raw_dyn_array_ptr_type(r, e.type) do return false
	arg_ti := infer_expr(r, e.expr)
	if arg_ti.kind != .Dynamic_Array do return false
	visit_expr(r, e.expr, false, false, depth + 1)
	arg_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(arg_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "raw_dynamic_array_cast_unwrap")
	return true
}

@(private = "file")
is_f16_type_info :: proc(ti: Type_Info) -> bool {
	if ti.is_ptr do return false
	return ti.type_name == "f16" || ti.raw_type == "f16"
}

// Lowers `f16(expr)` -> `math.f32_to_f16(f32(expr))` and `f32(f16_val)` / `f64(f16_val)` -> `math.f16_to_f32(...)`.
@(private = "file")
try_rewrite_f16_cast_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) != 1 do return false
	id, is_id := e.expr.derived_expr.(^ast.Ident)
	if !is_id do return false
	if !is_builtin_unshadowed(r, id.name) || (r.pkg != nil && id.name in r.pkg.top_names) do return false

	if id.name == "f16" {
		visit_expr(r, e.args[0], false, false, depth + 1)
		arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		math_alias := use_auto_import(r, .Math)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.f32_to_f16(f32(%s))", math_alias, arg_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "f16_cast_to_f32_to_f16")
		return true
	}
	if id.name == "f32" || id.name == "f64" {
		if is_f16_type_info(infer_expr(r, e.args[0])) {
			visit_expr(r, e.args[0], false, false, depth + 1)
			arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			math_alias := use_auto_import(r, .Math)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if id.name == "f32" {
				rep = rewriter_owned(r, fmt.aprintf("%s.f16_to_f32(%s)", math_alias, arg_txt))
				inc_rule(r.stats, "f16_to_f32_cast")
			} else {
				rep = rewriter_owned(r, fmt.aprintf("f64(%s.f16_to_f32(%s))", math_alias, arg_txt))
				inc_rule(r.stats, "f16_to_f64_cast")
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			return true
		}
	}
	return false
}

// Lowers `cast(f16)expr`, `cast(f32)f16_val`, and `cast(f64)f16_val`.
@(private = "file")
try_rewrite_f16_type_cast :: proc(r: ^Rewriter, e: ^ast.Type_Cast, depth: int) -> bool {
	if e == nil || e.tok.kind != .Cast || e.type == nil || e.expr == nil do return false
	id, is_id := unwrap_parens(e.type).derived_expr.(^ast.Ident)
	if !is_id do return false
	if !is_builtin_unshadowed(r, id.name) || (r.pkg != nil && id.name in r.pkg.top_names) do return false

	if id.name == "f16" {
		visit_expr(r, e.expr, false, false, depth + 1)
		arg_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
		math_alias := use_auto_import(r, .Math)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.f32_to_f16(f32(%s))", math_alias, arg_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "f16_cast_to_f32_to_f16")
		return true
	}
	if id.name == "f32" || id.name == "f64" {
		if is_f16_type_info(infer_expr(r, e.expr)) {
			visit_expr(r, e.expr, false, false, depth + 1)
			arg_txt := edits_apply_range(r.src, e.expr.pos.offset, e.expr.end.offset, &r.edits, context.temp_allocator)
			math_alias := use_auto_import(r, .Math)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if id.name == "f32" {
				rep = rewriter_owned(r, fmt.aprintf("%s.f16_to_f32(%s)", math_alias, arg_txt))
				inc_rule(r.stats, "f16_to_f32_cast")
			} else {
				rep = rewriter_owned(r, fmt.aprintf("f64(%s.f16_to_f32(%s))", math_alias, arg_txt))
				inc_rule(r.stats, "f16_to_f64_cast")
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			return true
		}
	}
	return false
}

// Looks up whether a callee is a printf-forwarding proc whose `..any` parameter was lowered to `..fmt.Value`.
@(private = "file")
lookup_fmt_vararg_proc :: proc(r: ^Rewriter, callee: ^ast.Expr) -> (va_idx: int, ok: bool) {
	if callee == nil || r.pkg == nil do return 0, false
	if id, is_id := callee.derived_expr.(^ast.Ident); is_id && !scope_has_local(&r.scopes, id.name) {
		if idx, found := r.pkg.fmt_vararg_procs[id.name]; found {
			return idx, true
		}
	} else if se, is_se := callee.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
		if pkg_id, is_pkg := se.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(&r.scopes, pkg_id.name) {
			if target_dir, has_dir := r.import_pkg_dirs[pkg_id.name]; has_dir && r.pkg.project != nil {
				if epkg, found := r.pkg.project.packages_by_dir[target_dir]; found && epkg != nil {
					if idx, vfound := epkg.fmt_vararg_procs[se.field.name]; vfound {
						return idx, true
					}
				}
			}
		}
	}
	return 0, false
}

@(private = "file")
rewrite_testing_expectf_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	Vararg_Entry :: struct {
		expr:      ^ast.Expr,
		is_spread: bool,
	}

	t_expr: ^ast.Expr
	cond_expr: ^ast.Expr
	pat_expr: ^ast.Expr
	loc_expr: ^ast.Expr
	varargs := make([dynamic]Vararg_Entry, 0, len(e.args), context.temp_allocator)

	for arg, idx in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "t", "state":
					if t_expr == nil do t_expr = fv.value
				case "condition", "cond":
					if cond_expr == nil do cond_expr = fv.value
				case "format", "fmt":
					if pat_expr == nil do pat_expr = fv.value
				case "loc":
					loc_expr = fv.value
				}
				continue
			}
		}
		if t_expr == nil {
			t_expr = arg
		} else if cond_expr == nil {
			cond_expr = arg
		} else if pat_expr == nil {
			pat_expr = arg
		} else if el, is_el := arg.derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
			append(&varargs, Vararg_Entry{expr = el.expr, is_spread = true})
		} else {
			is_spread := e.ellipsis.kind == .Ellipsis && idx == len(e.args) - 1
			append(&varargs, Vararg_Entry{expr = arg, is_spread = is_spread})
		}
	}

	if t_expr == nil || cond_expr == nil || pat_expr == nil || len(varargs) == 0 do return false

	visit_expr(r, t_expr, false, false, depth + 1)
	visit_expr(r, cond_expr, false, false, depth + 1)
	visit_expr(r, pat_expr, false, false, depth + 1)
	for va in varargs {
		visit_expr(r, va.expr, false, false, depth + 1)
	}
	if loc_expr != nil {
		visit_expr(r, loc_expr, false, false, depth + 1)
	}

	t_txt := edits_apply_range(r.src, t_expr.pos.offset, t_expr.end.offset, &r.edits, context.temp_allocator)
	cond_txt := edits_apply_range(r.src, cond_expr.pos.offset, cond_expr.end.offset, &r.edits, context.temp_allocator)
	pat_txt := edits_apply_range(r.src, pat_expr.pos.offset, pat_expr.end.offset, &r.edits, context.temp_allocator)
	fmt_alias := use_auto_import(r, .Format)

	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s.expectf(%s, %s, %s", pkg_alias, t_txt, cond_txt, pat_txt)
	for va in varargs {
		emit_fmt_value_arg(r, &b, fmt_alias, va.expr, va.is_spread)
	}
	if loc_expr != nil {
		loc_txt := edits_apply_range(r.src, loc_expr.pos.offset, loc_expr.end.offset, &r.edits, context.temp_allocator)
		fmt.sbprintf(&b, ", loc = %s", loc_txt)
	}
	strings.write_byte(&b, ')')

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "testing_expectf")
	return true
}

@(private = "file")
lookup_enum_info :: proc(r: ^Rewriter, ti: Type_Info) -> (variants: []string, type_str: string, ok: bool) {
	if r.pkg == nil || ti.kind != .Enum || ti.is_ptr || len(ti.type_name) == 0 do return nil, "", false
	is_cross_pkg := len(ti.pkg_dir) > 0 && ti.pkg_dir != r.pkg.pkg_dir
	if is_cross_pkg {
		if r.pkg.project == nil do return nil, "", false
		epkg, found := r.pkg.project.packages_by_dir[ti.pkg_dir]
		if !found || epkg == nil do return nil, "", false
		vs, has := epkg.enums[ti.type_name]
		if !has || len(vs) == 0 do return nil, "", false
		for alias, dir in r.import_pkg_dirs {
			if dir == ti.pkg_dir {
				return vs, fmt.tprintf("%s.%s", alias, ti.type_name), true
			}
		}
		if len(ti.raw_type) > 0 && strings.contains_rune(ti.raw_type, '.') {
			return vs, ti.raw_type, true
		}
		return nil, "", false
	}
	vs, has := r.pkg.enums[ti.type_name]
	if !has || len(vs) == 0 do return nil, "", false
	return vs, ti.type_name, true
}

@(private = "file")
rewrite_reflect_enum_string_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	if len(e.args) != 1 do return false
	arg_ti := infer_expr(r, e.args[0])
	variants, type_str, ok := lookup_enum_info(r, arg_ti)
	if !ok || len(variants) == 0 do return false

	visit_expr(r, e.args[0], false, false, depth + 1)
	arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)

	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "(proc \"contextless\" (_v: %s) -> string {{ #partial switch _v {{", type_str)
	for vname in variants {
		fmt.sbprintf(&b, " case .%s: return %q;", vname, vname)
	}
	fmt.sbprintf(&b, " }}; return \"\" }})(%s)", arg_txt)

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	r.reflect_lowered_aliases[pkg_alias] = true
	inc_rule(r.stats, "reflect_enum_string")
	return true
}

@(private = "file")
rewrite_fmt_printf_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, kind: Fmt_Printf_Kind, is_expr_stmt: bool, depth: int) -> bool {
	Vararg_Entry :: struct {
		expr:      ^ast.Expr,
		is_spread: bool,
	}

	has_target := kind == .Sbprintf || kind == .Sbprintfln || kind == .Bprintf
	add_newline := kind == .Sbprintfln || kind == .Tprintfln || kind == .Printfln || kind == .Eprintfln
	is_stream := kind == .Printf || kind == .Printfln || kind == .Eprintf || kind == .Eprintfln
	to_stderr := kind == .Eprintf || kind == .Eprintfln

	target_expr: ^ast.Expr
	pat_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	varargs := make([dynamic]Vararg_Entry, 0, len(e.args), context.temp_allocator)

	for arg, idx in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":
					if kind == .Aprintf {
						alloc_expr = fv.value
					}
				case "buf", "b":
					if has_target && target_expr == nil {
						target_expr = fv.value
					}
				case "fmt", "format":
					if pat_expr == nil {
						pat_expr = fv.value
					}
				}
				continue
			}
		}
		if has_target && target_expr == nil {
			target_expr = arg
		} else if pat_expr == nil {
			pat_expr = arg
		} else if el, is_el := arg.derived_expr.(^ast.Ellipsis); is_el && el.expr != nil {
			append(&varargs, Vararg_Entry{expr = el.expr, is_spread = true})
		} else {
			is_spread := e.ellipsis.kind == .Ellipsis && idx == len(e.args) - 1
			append(&varargs, Vararg_Entry{expr = arg, is_spread = is_spread})
		}
	}

	if has_target && target_expr == nil do return false
	if pat_expr == nil do return false

	if target_expr != nil {
		visit_expr(r, target_expr, false, false, depth + 1)
	}
	visit_expr(r, pat_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}
	for va in varargs {
		visit_expr(r, va.expr, false, false, depth + 1)
	}

	pat_txt := edits_apply_range(r.src, pat_expr.pos.offset, pat_expr.end.offset, &r.edits, context.temp_allocator)
	// Odin `fmt.*printf` escapes literal braces as `{{` / `}}`, while Formula `format.printf` emits braces literally.
	pat_verbs: []u8
	if is_string_lit_concat(pat_expr) {
		pat_verbs = extract_printf_verbs(pat_txt, context.temp_allocator)
		if strings.contains(pat_txt, "{{") || strings.contains(pat_txt, "}}") {
			unesc, _ := strings.replace_all(pat_txt, "{{", "{", context.temp_allocator)
			unesc, _ = strings.replace_all(unesc, "}}", "}", context.temp_allocator)
			pat_txt = unesc
		}
	}
	wrap_nl := false
	if add_newline {
		if nl_pat, nl_ok := append_newline_to_double_quoted_lit(pat_expr, pat_txt); nl_ok {
			pat_txt = nl_pat
		} else {
			wrap_nl = true
		}
	}

	b := strings.builder_make(context.temp_allocator)
	if is_stream {
		os_alias := use_auto_import(r, .Os)
		stream_fn := "write_standard_error" if to_stderr else "write_standard_output"
		if is_expr_stmt do strings.write_string(&b, "_ = ")
		fmt.sbprintf(&b, "%s.%s(", os_alias, stream_fn)
		if wrap_nl {
			fmt.sbprintf(&b, "%s.printf_alloc(context.allocator, \"%%s\\n\", %s.value(", pkg_alias, pkg_alias)
		}
		fmt.sbprintf(&b, "%s.printf_alloc(context.allocator, %s", pkg_alias, pat_txt)
		for va, vi in varargs {
			verb := pat_verbs[vi] if vi < len(pat_verbs) else u8(0)
			emit_fmt_value_arg(r, &b, pkg_alias, va.expr, va.is_spread, verb)
		}
		strings.write_byte(&b, ')')
		if wrap_nl {
			strings.write_string(&b, "))")
		}
		strings.write_byte(&b, ')')
		switch kind {
		case .Printf:    inc_rule(r.stats, "fmt_printf")
		case .Printfln:  inc_rule(r.stats, "fmt_printfln")
		case .Eprintf:   inc_rule(r.stats, "fmt_eprintf")
		case .Eprintfln: inc_rule(r.stats, "fmt_eprintfln")
		case .Sbprintf, .Sbprintfln, .Aprintf, .Tprintf, .Tprintfln, .Ctprintf, .Bprintf:
		}
	} else {
		switch kind {
		case .Sbprintf, .Sbprintfln:
			target_txt := edits_apply_range(r.src, target_expr.pos.offset, target_expr.end.offset, &r.edits, context.temp_allocator)
			if wrap_nl {
				fmt.sbprintf(&b, "%s.printf_builder(%s, \"%%s\\n\", %s.value(%s.printf_alloc(context.allocator, %s", pkg_alias, target_txt, pkg_alias, pkg_alias, pat_txt)
			} else {
				fmt.sbprintf(&b, "%s.printf_builder(%s, %s", pkg_alias, target_txt, pat_txt)
			}
			inc_rule(r.stats, "fmt_sbprintf")
		case .Bprintf:
			target_txt := edits_apply_range(r.src, target_expr.pos.offset, target_expr.end.offset, &r.edits, context.temp_allocator)
			fmt.sbprintf(&b, "%s.printf_buffer(%s, %s", pkg_alias, target_txt, pat_txt)
			inc_rule(r.stats, "fmt_bprintf")
		case .Aprintf:
			alloc_txt := "context.allocator"
			if alloc_expr != nil {
				alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
			}
			fmt.sbprintf(&b, "%s.printf_alloc(%s, %s", pkg_alias, alloc_txt, pat_txt)
			inc_rule(r.stats, "fmt_aprintf")
		case .Tprintf, .Tprintfln:
			temp_alloc := temp_allocator_expr_text(r)
			if wrap_nl {
				fmt.sbprintf(&b, "%s.printf_alloc(%s, \"%%s\\n\", %s.value(%s.printf_alloc(%s, %s", pkg_alias, temp_alloc, pkg_alias, pkg_alias, temp_alloc, pat_txt)
			} else {
				fmt.sbprintf(&b, "%s.printf_alloc(%s, %s", pkg_alias, temp_alloc, pat_txt)
			}
			inc_rule(r.stats, "fmt_tprintf")
		case .Ctprintf:
			str_alias := use_auto_import(r, .Strings)
			temp_alloc := temp_allocator_expr_text(r)
			fmt.sbprintf(&b, "%s.clone_to_cstring(%s, %s.printf_alloc(%s, %s", str_alias, temp_alloc, pkg_alias, temp_alloc, pat_txt)
			inc_rule(r.stats, "fmt_ctprintf")
		case .Printf, .Printfln, .Eprintf, .Eprintfln:
		}
		for va, vi in varargs {
			verb := pat_verbs[vi] if vi < len(pat_verbs) else u8(0)
			emit_fmt_value_arg(r, &b, pkg_alias, va.expr, va.is_spread, verb)
		}
		strings.write_byte(&b, ')')
		if wrap_nl {
			strings.write_string(&b, "))")
		} else if kind == .Ctprintf {
			strings.write_byte(&b, ')')
		}
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_fmt_print_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, to_stderr, with_newline, is_expr_stmt: bool, depth: int) -> bool {
	args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				if fid.name == "flush" || fid.name == "sep" do continue
			}
		}
		append(&args, arg)
	}

	for a in args {
		visit_expr(r, a, false, false, depth + 1)
	}

	os_alias := use_auto_import(r, .Os)
	stream_fn := "write_standard_error" if to_stderr else "write_standard_output"
	prefix := "_ = " if is_expr_stmt else ""

	b := strings.builder_make(context.temp_allocator)
	if len(args) == 0 {
		lit := `"\\n"` if with_newline else `""`
		if with_newline {
			fmt.sbprintf(&b, `%s%s.%s("\n")`, prefix, os_alias, stream_fn)
		} else {
			fmt.sbprintf(&b, `%s%s.%s("")`, prefix, os_alias, stream_fn)
		}
		_ = lit
	} else if len(args) == 1 {
		a0 := args[0]
		a0_txt := edits_apply_range(r.src, a0.pos.offset, a0.end.offset, &r.edits, context.temp_allocator)
		if nl_lit, is_dq := append_newline_to_double_quoted_lit(a0, a0_txt); is_dq {
			lit_txt := nl_lit if with_newline else a0_txt
			fmt.sbprintf(&b, "%s%s.%s(%s)", prefix, os_alias, stream_fn, lit_txt)
		} else if !with_newline && infer_expr(r, a0).kind == .String {
			fmt.sbprintf(&b, "%s%s.%s(%s)", prefix, os_alias, stream_fn, a0_txt)
		} else {
			pat := `"%v\n"` if with_newline else `"%v"`
			fmt.sbprintf(&b, "%s%s.%s(%s.printf_alloc(context.allocator, %s", prefix, os_alias, stream_fn, pkg_alias, pat)
			emit_fmt_value_arg(r, &b, pkg_alias, a0, false)
			strings.write_string(&b, "))")
		}
	} else {
		pat_b := strings.builder_make(context.temp_allocator)
		strings.write_byte(&pat_b, '"')
		for _, i in args {
			if i > 0 do strings.write_byte(&pat_b, ' ')
			strings.write_string(&pat_b, "%v")
		}
		if with_newline do strings.write_string(&pat_b, `\n`)
		strings.write_byte(&pat_b, '"')
		fmt.sbprintf(&b, "%s%s.%s(%s.printf_alloc(context.allocator, %s", prefix, os_alias, stream_fn, pkg_alias, strings.to_string(pat_b))
		for a in args {
			emit_fmt_value_arg(r, &b, pkg_alias, a, false)
		}
		strings.write_string(&b, "))")
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	if to_stderr {
		inc_rule(r.stats, "fmt_eprintln" if with_newline else "fmt_eprint")
	} else {
		inc_rule(r.stats, "fmt_println" if with_newline else "fmt_print")
	}
	return true
}

@(private = "file")
Fmt_Alloc_Print_Kind :: enum u8 {
	Aprint,
	Aprintln,
	Tprint,
	Tprintln,
	Sbprint,
	Sbprintln,
}

@(private = "file")
rewrite_fmt_alloc_print_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, kind: Fmt_Alloc_Print_Kind, depth: int) -> bool {
	has_target := kind == .Sbprint || kind == .Sbprintln
	with_newline := kind == .Aprintln || kind == .Tprintln || kind == .Sbprintln
	takes_alloc := kind == .Aprint || kind == .Aprintln

	target_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	vals := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":
					if takes_alloc do alloc_expr = fv.value
					continue
				case "buf", "b":
					if has_target && target_expr == nil {
						target_expr = fv.value
						continue
					}
				case "sep", "flush":
					continue
				}
			}
		}
		if has_target && target_expr == nil {
			target_expr = arg
		} else {
			append(&vals, arg)
		}
	}

	if has_target && target_expr == nil do return false

	if target_expr != nil do visit_expr(r, target_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
	for v in vals do visit_expr(r, v, false, false, depth + 1)

	b := strings.builder_make(context.temp_allocator)
	if has_target {
		target_txt := edits_apply_range(r.src, target_expr.pos.offset, target_expr.end.offset, &r.edits, context.temp_allocator)
		pat_b := strings.builder_make(context.temp_allocator)
		strings.write_byte(&pat_b, '"')
		for _, i in vals {
			if i > 0 do strings.write_byte(&pat_b, ' ')
			strings.write_string(&pat_b, "%v")
		}
		if with_newline do strings.write_string(&pat_b, `\n`)
		strings.write_byte(&pat_b, '"')
		fmt.sbprintf(&b, "%s.printf_builder(%s, %s", pkg_alias, target_txt, strings.to_string(pat_b))
		for v in vals {
			emit_fmt_value_arg(r, &b, pkg_alias, v, false)
		}
		strings.write_byte(&b, ')')
		inc_rule(r.stats, "fmt_sbprintln" if with_newline else "fmt_sbprint")
	} else {
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		} else if kind == .Tprint || kind == .Tprintln {
			alloc_txt = temp_allocator_expr_text(r)
		}
		if len(vals) == 1 && !with_newline && infer_expr(r, vals[0]).kind == .String {
			fmt.sbprintf(&b, `%s.printf_alloc(%s, "%%s"`, pkg_alias, alloc_txt)
			emit_fmt_value_arg(r, &b, pkg_alias, vals[0], false)
			strings.write_byte(&b, ')')
		} else if len(vals) == 1 {
			spread_expr: ^ast.Expr
			if ell, is_ell := vals[0].derived_expr.(^ast.Ellipsis); is_ell && ell.expr != nil {
				spread_expr = ell.expr
			} else if e.ellipsis.kind == .Ellipsis {
				spread_expr = vals[0]
			}
			if spread_expr != nil {
				spread_txt := edits_apply_range(r.src, spread_expr.pos.offset, spread_expr.end.offset, &r.edits, context.temp_allocator)
				str_alias := use_auto_import(r, .Strings)
				fmt.sbprintf(&b, `(proc(_a: Allocator, _vs: ..%s.Value) -> string {{ _sb := %s.allocator_builder_make(_a); for _v in _vs {{ %s.printf_builder(&_sb, "%%v", _v) }}; return %s.allocator_builder_to_string(&_sb) }})(%s, ..%s)`,
					pkg_alias, str_alias, pkg_alias, str_alias, alloc_txt, spread_txt)
			} else {
				pat_b := strings.builder_make(context.temp_allocator)
				strings.write_byte(&pat_b, '"')
				strings.write_string(&pat_b, "%v")
				if with_newline do strings.write_string(&pat_b, `\n`)
				strings.write_byte(&pat_b, '"')
				fmt.sbprintf(&b, "%s.printf_alloc(%s, %s", pkg_alias, alloc_txt, strings.to_string(pat_b))
				emit_fmt_value_arg(r, &b, pkg_alias, vals[0], false)
				strings.write_byte(&b, ')')
			}
		} else {
			pat_b := strings.builder_make(context.temp_allocator)
			strings.write_byte(&pat_b, '"')
			for _, i in vals {
				if i > 0 do strings.write_byte(&pat_b, ' ')
				strings.write_string(&pat_b, "%v")
			}
			if with_newline do strings.write_string(&pat_b, `\n`)
			strings.write_byte(&pat_b, '"')
			fmt.sbprintf(&b, "%s.printf_alloc(%s, %s", pkg_alias, alloc_txt, strings.to_string(pat_b))
			for v in vals {
				emit_fmt_value_arg(r, &b, pkg_alias, v, false)
			}
			strings.write_byte(&b, ')')
		}
		switch kind {
		case .Aprint:    inc_rule(r.stats, "fmt_aprint")
		case .Aprintln:  inc_rule(r.stats, "fmt_aprintln")
		case .Tprint:    inc_rule(r.stats, "fmt_tprint")
		case .Tprintln:  inc_rule(r.stats, "fmt_tprintln")
		case .Sbprint, .Sbprintln:
		}
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_strings_repeat_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	s_expr: ^ast.Expr
	count_expr: ^ast.Expr
	alloc_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "s":         s_expr = fv.value
				case "count":     count_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if s_expr == nil {
			s_expr = arg
		} else if count_expr == nil {
			count_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}

	if s_expr == nil || count_expr == nil do return false

	visit_expr(r, s_expr, false, false, depth + 1)
	visit_expr(r, count_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
	count_txt := edits_apply_range(r.src, count_expr.pos.offset, count_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.repeat_alloc(%s, %s, %s)", pkg_alias, alloc_txt, s_txt, count_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strings_repeat_alloc")
	return true
}

@(private = "file")
rewrite_hex_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, field: string, depth: int) -> bool {
	if field != "encode" && field != "decode" do return false
	if len(e.args) < 1 || len(e.args) > 2 do return false

	src_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "src":       src_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if src_expr == nil {
			src_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if src_expr == nil do return false

	visit_expr(r, src_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	src_txt := edits_apply_range(r.src, src_expr.pos.offset, src_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if field == "encode" {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(_src: []u8, _alloc: Allocator) -> []u8 {{ _dst, _ok := %s.allocator_allocate_bytes_non_zeroed(_alloc, len(_src) * 2, 1); if !_ok do return nil; _out, _err := %s.hex_encode(_dst, _src); if _err != .None {{ %s.allocator_free_bytes(_alloc, _dst); return nil }}; return _out }})(%s, %s)",
			mem, pkg_alias, mem, src_txt, alloc_txt,
		))
		inc_rule(r.stats, "hex_encode")
	} else {
		rep = rewriter_owned(r, fmt.aprintf(
			"(proc(_src: []u8, _alloc: Allocator) -> ([]u8, bool) {{ _n, _lerr := %s.hex_decoded_len(len(_src)); if _lerr != .None do return nil, false; _dst, _ok := %s.allocator_allocate_bytes_non_zeroed(_alloc, _n, 1); if !_ok do return nil, false; _out, _err := %s.hex_decode(_dst, _src); if _err != .None {{ %s.allocator_free_bytes(_alloc, _dst); return nil, false }}; return _out, true }})(%s, %s)",
			pkg_alias, mem, pkg_alias, mem, src_txt, alloc_txt,
		))
		inc_rule(r.stats, "hex_decode")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_diff_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, field: string, depth: int) -> bool {
	if field != "diff" || len(e.args) < 2 || len(e.args) > 4 do return false

	a_expr: ^ast.Expr
	b_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	temp_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "a":              a_expr = fv.value
				case "b":              b_expr = fv.value
				case "allocator":      alloc_expr = fv.value
				case "temp_allocator": temp_expr = fv.value
				}
				continue
			}
		}
		if a_expr == nil {
			a_expr = arg
		} else if b_expr == nil {
			b_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		} else if temp_expr == nil {
			temp_expr = arg
		}
	}
	if a_expr == nil || b_expr == nil do return false

	elem_type := "string"
	a_ti := infer_expr(r, a_expr)
	if len(a_ti.elem_type) > 0 {
		elem_type = strings.trim_space(a_ti.elem_type)
	}

	visit_expr(r, a_expr, false, false, depth + 1)
	visit_expr(r, b_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
	if temp_expr != nil do visit_expr(r, temp_expr, false, false, depth + 1)

	a_txt := edits_apply_range(r.src, a_expr.pos.offset, a_expr.end.offset, &r.edits, context.temp_allocator)
	b_txt := edits_apply_range(r.src, b_expr.pos.offset, b_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	temp_txt := "context.allocator"
	if temp_expr != nil {
		temp_txt = edits_apply_range(r.src, temp_expr.pos.offset, temp_expr.end.offset, &r.edits, context.temp_allocator)
	}

	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_a: []%s, _b: []%s, _alloc: Allocator, _temp: Allocator) -> (struct {{ n: int, m: int, bits: []u64 }}, %s.Allocator_Error) {{ _n := len(_a); _m := len(_b); _wa := (_n + 63) / 64; _wb := (_m + 63) / 64; _bits, _err := %s.allocator_make_slice_err(_alloc, u64, _wa + _wb); if _err != .None do return {{}}, _err; if _n == 0 && _m == 0 do return {{n = 0, m = 0, bits = _bits}}, .None; _dp, _derr := %s.allocator_make_slice_err(_temp, i32, (_n + 1) * (_m + 1)); if _derr != .None do return {{}}, _derr; defer %s.allocator_free_slice(_temp, _dp); _stride := _m + 1; for _i := _n - 1; _i >= 0; _i -= 1 {{ for _j := _m - 1; _j >= 0; _j -= 1 {{ if _a[_i] == _b[_j] {{ _dp[_i * _stride + _j] = _dp[(_i + 1) * _stride + (_j + 1)] + 1 }} else {{ _x := _dp[(_i + 1) * _stride + _j]; _y := _dp[_i * _stride + (_j + 1)]; _dp[_i * _stride + _j] = _x >= _y ? _x : _y }} }} }}; _i := 0; _j := 0; for _i < _n && _j < _m {{ if _a[_i] == _b[_j] {{ _i += 1; _j += 1 }} else if _dp[(_i + 1) * _stride + _j] >= _dp[_i * _stride + (_j + 1)] {{ _bits[_i / 64] |= u64(1) << uint(_i %% 64); _i += 1 }} else {{ _bits[_wa + _j / 64] |= u64(1) << uint(_j %% 64); _j += 1 }} }}; for _i < _n {{ _bits[_i / 64] |= u64(1) << uint(_i %% 64); _i += 1 }}; for _j < _m {{ _bits[_wa + _j / 64] |= u64(1) << uint(_j %% 64); _j += 1 }}; return {{n = _n, m = _m, bits = _bits}}, .None }})(%s, %s, %s, %s)",
		elem_type, elem_type, mem, mem, mem, mem, a_txt, b_txt, alloc_txt, temp_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "diff_inline")
	return true
}

@(private = "file")
rewrite_sys_info_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, field: string, depth: int) -> bool {
	switch field {
	case "os_version":
		if len(e.args) > 1 do return false
		alloc_expr: ^ast.Expr
		if len(e.args) == 1 {
			if fv, is_fv := e.args[0].derived_expr.(^ast.Field_Value); is_fv {
				alloc_expr = fv.value
			} else {
				alloc_expr = e.args[0]
			}
		}
		if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}
		tgt := use_auto_import(r, .Target)
		os_alias := use_auto_import(r, .Os)
		str_alias := use_auto_import(r, .Strings)
		mem := use_auto_import(r, .Memory)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_alloc: Allocator) -> (struct {{ full: string }}, bool) {{ #if %s.OS == .Linux {{ _f, _fok := %s.file_open_handle(\"/etc/os-release\", {{.Read}}); if _fok {{ defer _ = %s.file_close_handle(&_f); _buf: [4096]u8; _n, _rok := %s.file_read_handle(&_f, _buf[:]); if _rok && _n > 0 {{ _s := transmute(string)_buf[:_n]; _lines := %s.split_lines_alloc(_alloc, _s); defer %s.allocator_free_slice(_alloc, _lines); for _line in _lines {{ if %s.has_prefix(_line, \"PRETTY_NAME=\") {{ _v := %s.trim_cutset(_line[12:], \"\\\"'\"); if len(_v) > 0 do return {{full = %s.clone_or_empty(_alloc, _v)}}, true }} }} }} }}; return {{full = %s.clone_or_empty(_alloc, \"Linux\")}}, true }} else #if %s.OS == .Windows {{ return {{full = %s.clone_or_empty(_alloc, \"Windows\")}}, true }} else {{ return {{full = %s.clone_or_empty(_alloc, \"Unknown\")}}, true }} }})(%s)",
			tgt, os_alias, os_alias, os_alias, str_alias, mem, str_alias, str_alias, str_alias, str_alias, tgt, str_alias, str_alias, alloc_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "sys_info_os_version")
		return true
	case "destroy_os_version":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		ver_expr: ^ast.Expr
		alloc_expr: ^ast.Expr
		for arg in e.args {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "os_version", "ver": ver_expr = fv.value
					case "allocator":         alloc_expr = fv.value
					}
					continue
				}
			}
			if ver_expr == nil {
				ver_expr = arg
			} else if alloc_expr == nil {
				alloc_expr = arg
			}
		}
		if ver_expr == nil do return false
		visit_expr(r, ver_expr, false, false, depth + 1)
		if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
		ver_txt := edits_apply_range(r.src, ver_expr.pos.offset, ver_expr.end.offset, &r.edits, context.temp_allocator)
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}
		mem := use_auto_import(r, .Memory)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.allocator_free_string(%s, (%s).full)", mem, alloc_txt, ver_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "sys_info_destroy_os_version")
		return true
	}
	return false
}

@(private = "file")
rewrite_runtime_mem_alloc_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, non_zeroed: bool, depth: int) -> bool {
	size_expr: ^ast.Expr
	align_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "size":      size_expr = fv.value
				case "alignment": align_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if size_expr == nil && len(pos_args) >= 1 do size_expr = pos_args[0]
	if align_expr == nil && len(pos_args) >= 2 do align_expr = pos_args[1]
	if alloc_expr == nil && len(pos_args) >= 3 do alloc_expr = pos_args[2]
	if size_expr == nil do return false

	visit_expr(r, size_expr, false, false, depth + 1)
	if align_expr != nil do visit_expr(r, align_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	size_txt := edits_apply_range(r.src, size_expr.pos.offset, size_expr.end.offset, &r.edits, context.temp_allocator)
	align_txt := "8"
	if align_expr != nil {
		align_txt = edits_apply_range(r.src, align_expr.pos.offset, align_expr.end.offset, &r.edits, context.temp_allocator)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	fn_name := "allocator_allocate_bytes_non_zeroed" if non_zeroed else "allocator_allocate_bytes_err"
	rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s, %s)", mem, fn_name, alloc_txt, size_txt, align_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "runtime_mem_alloc_non_zeroed" if non_zeroed else "runtime_mem_alloc")
	return true
}

@(private = "file")
rewrite_json_unmarshal_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	data_expr: ^ast.Expr
	ptr_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "data":      data_expr = fv.value
				case "ptr":       ptr_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if data_expr == nil && len(pos_args) >= 1 do data_expr = pos_args[0]
	if ptr_expr == nil && len(pos_args) >= 2 do ptr_expr = pos_args[1]
	if alloc_expr == nil {
		if len(pos_args) >= 4 {
			alloc_expr = pos_args[3]
		} else if len(pos_args) == 3 && is_allocator_expr(r, pos_args[2]) {
			alloc_expr = pos_args[2]
		}
	}
	if data_expr == nil || ptr_expr == nil do return false

	slice_ti: Type_Info
	u_ptr := unwrap_parens(ptr_expr)
	if ue, is_ue := u_ptr.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
		slice_ti = infer_expr(r, ue.expr)
	} else {
		pti := infer_expr(r, ptr_expr)
		if pti.is_ptr && pti.kind == .Slice {
			slice_ti = pti
			slice_ti.is_ptr = false
		}
	}
	if slice_ti.kind != .Slice do return false

	elem_ti := symtab_elem_type(r.pkg, slice_ti, &r.import_pkg_dirs)
	if len(elem_ti.type_name) == 0 do return false
	si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, elem_ti.type_name, elem_ti.pkg_dir)
	if !sok || si == nil || len(si.fields) == 0 do return false

	field_names := make([dynamic]string, 0, len(si.fields), context.temp_allocator)
	for fname, fti in si.fields {
		is_supported := fti.kind == .String || fti.raw_type == "bool" || fti.raw_type == "int" || fti.raw_type == "i64" || fti.raw_type == "f64"
		if !is_supported do return false
		append(&field_names, fname)
	}
	slice.sort(field_names[:])

	elem_type_str := strings.trim_space(slice_ti.elem_type)
	if len(elem_type_str) == 0 do elem_type_str = elem_ti.type_name

	visit_expr(r, data_expr, false, false, depth + 1)
	visit_expr(r, ptr_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
	ptr_txt := edits_apply_range(r.src, ptr_expr.pos.offset, ptr_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)

	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b,
		"(proc(_data: []u8, _dst: ^[]%s, _alloc: Allocator) -> %s.Parse_Error {{ _root, _err := %s.parse_value(_alloc, _data); if _err.kind != .None do return _err; _arr, _is_arr := _root.(%s.Array); if !_is_arr do return %s.Parse_Error{{kind = .Unexpected_Character}}; _items := %s.array_slice(&_arr); _out := %s.allocator_make_slice(_alloc, %s, len(_items)); for _elem, _idx in _items {{ if _obj, _is_obj := _elem.(%s.Object); _is_obj {{ ",
		elem_type_str, pkg_alias, pkg_alias, pkg_alias, pkg_alias, pkg_alias, mem, elem_type_str, pkg_alias,
	)
	for fname in field_names {
		fti := si.fields[fname]
		if fti.kind == .String {
			fmt.sbprintf(&b, "if _v, _ok := %s.object_get(&_obj, %q); _ok {{ if _s, _is_s := _v.(string); _is_s {{ _out[_idx].%s = _s }} }}; ", pkg_alias, fname, fname)
		} else if fti.raw_type == "bool" {
			fmt.sbprintf(&b, "if _v, _ok := %s.object_get(&_obj, %q); _ok {{ if _bv, _is_b := _v.(bool); _is_b {{ _out[_idx].%s = _bv }} }}; ", pkg_alias, fname, fname)
		} else if fti.raw_type == "i64" {
			fmt.sbprintf(&b, "if _v, _ok := %s.object_get(&_obj, %q); _ok {{ if _iv, _is_i := _v.(i64); _is_i {{ _out[_idx].%s = _iv }} }}; ", pkg_alias, fname, fname)
		} else if fti.raw_type == "int" {
			fmt.sbprintf(&b, "if _v, _ok := %s.object_get(&_obj, %q); _ok {{ if _iv, _is_i := _v.(i64); _is_i {{ _out[_idx].%s = int(_iv) }} }}; ", pkg_alias, fname, fname)
		} else if fti.raw_type == "f64" {
			fmt.sbprintf(&b, "if _v, _ok := %s.object_get(&_obj, %q); _ok {{ if _fv, _is_f := _v.(f64); _is_f {{ _out[_idx].%s = _fv }} else if _iv, _is_i := _v.(i64); _is_i {{ _out[_idx].%s = f64(_iv) }} }}; ", pkg_alias, fname, fname, fname)
		}
	}
	fmt.sbprintf(&b, "}} }}; _dst^ = _out; return %s.Parse_Error{{}} }})(%s, %s, %s)", pkg_alias, data_txt, ptr_txt, alloc_txt)

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "json_unmarshal_slice_struct")
	return true
}

@(private = "file")
rewrite_json_marshal_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	val_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "v":         val_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if val_expr == nil && len(pos_args) >= 1 do val_expr = pos_args[0]
	if alloc_expr == nil {
		if len(pos_args) >= 3 {
			alloc_expr = pos_args[2]
		} else if len(pos_args) == 2 && is_allocator_expr(r, pos_args[1]) {
			alloc_expr = pos_args[1]
		}
	}
	if val_expr == nil do return false

	val_ti := infer_expr(r, val_expr)
	is_float := val_ti.raw_type == "f64" || val_ti.type_name == "f64" || val_ti.raw_type == "f32" || val_ti.type_name == "f32"
	is_str := val_ti.kind == .String
	is_json_val := val_ti.type_name == "json.Value" || val_ti.kind == .Json_Object || val_ti.kind == .Json_Array
	is_struct := false
	if !is_float && !is_str && !is_json_val && len(val_ti.type_name) > 0 && !val_ti.is_ptr {
		if si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, val_ti.type_name, val_ti.pkg_dir); sok && si != nil && len(si.field_order) > 0 {
			is_struct = true
		}
	}
	if !is_float && !is_str && !is_json_val && !is_struct do return false

	visit_expr(r, val_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	if is_struct {
		type_str := strings.trim_space(val_ti.raw_type)
		if len(type_str) == 0 do type_str = val_ti.type_name
		str_alias := use_auto_import(r, .Strings)
		fmt_alias := use_auto_import(r, .Format)
		sb := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&sb,
			"(proc(_val: %s, _a: Allocator) -> ([]u8, %s.Parse_Error) {{ _b := %s.allocator_builder_make(_a); _q :: proc(_bb: ^%s.Allocator_Builder, _aa: Allocator, _s: string) {{ %s.allocator_builder_append_byte(_bb, '\"'); for _i := 0; _i < len(_s); _i += 1 {{ _c := _s[_i]; switch _c {{ case '\"': %s.allocator_builder_append_string(_bb, \"\\\\\\\"\"); case '\\\\': %s.allocator_builder_append_string(_bb, \"\\\\\\\\\"); case '\\n': %s.allocator_builder_append_string(_bb, \"\\\\n\"); case '\\r': %s.allocator_builder_append_string(_bb, \"\\\\r\"); case '\\t': %s.allocator_builder_append_string(_bb, \"\\\\t\"); case: if _c < 0x20 {{ %s.allocator_builder_append_string(_bb, %s.printf_alloc(_aa, \"\\\\u%%04x\", %s.value(int(_c)))) }} else {{ %s.allocator_builder_append_byte(_bb, _c) }} }} }}; %s.allocator_builder_append_byte(_bb, '\"') }}; ",
			type_str, pkg_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, fmt_alias, fmt_alias, str_alias, str_alias,
		)
		if emit_json_marshal_expr(r, &sb, val_ti, "_val", str_alias, fmt_alias, 0) {
			fmt.sbprintf(&sb, "; return transmute([]u8)%s.allocator_builder_to_string(&_b), %s.Parse_Error{{}} }})(%s, %s)", str_alias, pkg_alias, val_txt, alloc_txt)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, strings.clone(strings.to_string(sb)))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "json_marshal_struct")
			return true
		}
		return false
	}
	if is_json_val {
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		if val_ti.kind == .Json_Object || val_ti.kind == .Json_Array {
			val_txt = fmt.tprintf("%s.Value(%s)", pkg_alias, val_txt)
		}
		rep := rewriter_owned(r, fmt.aprintf("%s.marshal_value(%s, %s)", pkg_alias, val_txt, alloc_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "json_marshal_value")
		return true
	}
	fmt_alias := use_auto_import(r, .Format)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	if is_float {
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_v: f64, _a: Allocator) -> ([]u8, %s.Parse_Error) {{ return transmute([]u8)%s.printf_alloc(_a, \"%%v\", %s.value(_v)), %s.Parse_Error{{}} }})(f64(%s), %s)",
			pkg_alias, fmt_alias, fmt_alias, pkg_alias, val_txt, alloc_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "json_marshal_float")
		return true
	}
	str_alias := use_auto_import(r, .Strings)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_s: string, _a: Allocator) -> ([]u8, %s.Parse_Error) {{ _b := %s.allocator_builder_make(_a); %s.allocator_builder_append_byte(&_b, '\"'); for _i := 0; _i < len(_s); _i += 1 {{ _c := _s[_i]; switch _c {{ case '\"': %s.allocator_builder_append_string(&_b, \"\\\\\\\"\"); case '\\\\': %s.allocator_builder_append_string(&_b, \"\\\\\\\\\"); case '\\n': %s.allocator_builder_append_string(&_b, \"\\\\n\"); case '\\r': %s.allocator_builder_append_string(&_b, \"\\\\r\"); case '\\t': %s.allocator_builder_append_string(&_b, \"\\\\t\"); case: if _c < 0x20 {{ %s.allocator_builder_append_string(&_b, %s.printf_alloc(_a, \"\\\\u%%04x\", %s.value(int(_c)))) }} else {{ %s.allocator_builder_append_byte(&_b, _c) }} }} }}; %s.allocator_builder_append_byte(&_b, '\"'); return transmute([]u8)%s.allocator_builder_to_string(&_b), %s.Parse_Error{{}} }})(%s, %s)",
		pkg_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, str_alias, fmt_alias, fmt_alias, str_alias, str_alias, str_alias, pkg_alias, val_txt, alloc_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "json_marshal_string")
	return true
}

@(private = "file")
rewrite_net_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, field: string, is_expr_stmt: bool, depth: int) -> bool {
	switch field {
	case "listen_tcp":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		ep_expr: ^ast.Expr
		backlog_expr: ^ast.Expr
		for arg in e.args {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "interface_endpoint": ep_expr = fv.value
					case "backlog":            backlog_expr = fv.value
					}
					continue
				}
			}
			if ep_expr == nil {
				ep_expr = arg
			} else if backlog_expr == nil {
				backlog_expr = arg
			}
		}
		if ep_expr == nil do return false
		visit_expr(r, ep_expr, false, false, depth + 1)
		if backlog_expr != nil do visit_expr(r, backlog_expr, false, false, depth + 1)
		ep_txt := edits_apply_range(r.src, ep_expr.pos.offset, ep_expr.end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep: string
		if backlog_expr != nil {
			bl_txt := edits_apply_range(r.src, backlog_expr.pos.offset, backlog_expr.end.offset, &r.edits, context.temp_allocator)
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(_ep: struct {{ address: %s.Ip_Address, port: int }}, _bl: i32 = 128) -> (%s.Socket_Handle, %s.Socket_Error) {{ _l, _err := %s.tcp_listen(%s.Socket_Address{{address = _ep.address, port = u16(_ep.port)}}, _bl); return _l.handle, _err }})(%s, i32(%s))",
				pkg_alias, sock, sock, sock, pkg_alias, ep_txt, bl_txt,
			))
		} else {
			rep = rewriter_owned(r, fmt.aprintf(
				"(proc(_ep: struct {{ address: %s.Ip_Address, port: int }}, _bl: i32 = 128) -> (%s.Socket_Handle, %s.Socket_Error) {{ _l, _err := %s.tcp_listen(%s.Socket_Address{{address = _ep.address, port = u16(_ep.port)}}, _bl); return _l.handle, _err }})(%s)",
				pkg_alias, sock, sock, sock, pkg_alias, ep_txt,
			))
		}
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_listen_tcp")
		return true

	case "accept_tcp":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_h: %s.Socket_Handle) -> (%s.Socket_Handle, struct {{ address: %s.Ip_Address, port: int }}, %s.Socket_Error) {{ _s, _p, _err := %s.tcp_accept(%s.Tcp_Listener{{handle = _h}}); return _s.handle, {{address = _p.address, port = int(_p.port)}}, _err }})(%s)",
			sock, sock, pkg_alias, sock, sock, sock, sock_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_accept_tcp")
		return true

	case "dial_tcp_from_endpoint", "dial_tcp":
		if len(e.args) != 1 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		ep_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_ep: struct {{ address: %s.Ip_Address, port: int }}) -> (%s.Socket_Handle, %s.Socket_Error) {{ _s, _err := %s.tcp_connect(%s.Socket_Address{{address = _ep.address, port = u16(_ep.port)}}); return _s.handle, _err }})(%s)",
			pkg_alias, sock, sock, sock, pkg_alias, ep_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_dial_tcp")
		return true

	case "bound_endpoint":
		if len(e.args) != 1 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_h: %s.Socket_Handle) -> (struct {{ address: %s.Ip_Address, port: int }}, %s.Socket_Error) {{ _a, _err := %s.tcp_local_address(%s.Tcp_Listener{{handle = _h}}); return {{address = _a.address, port = int(_a.port)}}, _err }})(%s)",
			sock, pkg_alias, sock, sock, sock, sock_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_bound_endpoint")
		return true

	case "recv_tcp":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		buf_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		prefix := "_, _ = " if is_expr_stmt else ""
		rep := rewriter_owned(r, fmt.aprintf("%s%s.tcp_read(%s.Tcp_Stream{{handle = %s}}, %s)", prefix, sock, sock, sock_txt, buf_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_recv_tcp")
		return true

	case "send_tcp":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		data_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		prefix := "_, _ = " if is_expr_stmt else ""
		rep := rewriter_owned(r, fmt.aprintf("%s%s.tcp_write(%s.Tcp_Stream{{handle = %s}}, %s)", prefix, sock, sock, sock_txt, data_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_send_tcp")
		return true

	case "close":
		if len(e.args) != 1 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("(proc(_h: %s.Socket_Handle) {{ _s := %s.Tcp_Stream{{handle = _h}}; %s.tcp_close(&_s) }})(%s)", sock, sock, sock, sock_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_close")
		return true

	case "shutdown":
		if len(e.args) != 2 do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[1], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		manner_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.shutdown(%s.TCP_Socket{{handle = %s}}, %s)", sock, sock, sock_txt, manner_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_shutdown")
		return true

	case "set_option":
		if len(e.args) != 3 do return false
		opt_name := ""
		u_opt := unwrap_parens(e.args[1])
		if ise, is_ise := u_opt.derived_expr.(^ast.Implicit_Selector_Expr); is_ise && ise.field != nil {
			opt_name = ise.field.name
		} else if se_opt, is_se := u_opt.derived_expr.(^ast.Selector_Expr); is_se && se_opt.field != nil {
			opt_name = se_opt.field.name
		}
		if opt_name != "Receive_Timeout" && opt_name != "Send_Timeout" do return false
		visit_expr(r, e.args[0], false, false, depth + 1)
		visit_expr(r, e.args[2], false, false, depth + 1)
		sock_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
		val_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
		sock := use_auto_import(r, .Socket)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf("%s.tcp_set_timeout_ms(%s.Tcp_Stream{{handle = %s}}, i32(i64(%s) / 1_000_000))", sock, sock, sock_txt, val_txt))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_set_option_timeout")
		return true

	case "percent_decode":
		if len(e.args) < 1 || len(e.args) > 2 do return false
		str_expr: ^ast.Expr
		alloc_expr: ^ast.Expr
		for arg in e.args {
			if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
				if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
					switch fid.name {
					case "encoded_string": str_expr = fv.value
					case "allocator":      alloc_expr = fv.value
					}
					continue
				}
			}
			if str_expr == nil {
				str_expr = arg
			} else if alloc_expr == nil {
				alloc_expr = arg
			}
		}
		if str_expr == nil do return false
		visit_expr(r, str_expr, false, false, depth + 1)
		if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
		str_txt := edits_apply_range(r.src, str_expr.pos.offset, str_expr.end.offset, &r.edits, context.temp_allocator)
		alloc_txt := "context.allocator"
		if alloc_expr != nil {
			alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
		}
		mem := use_auto_import(r, .Memory)
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(_s: string, _a: Allocator) -> (string, bool) {{ if len(_s) == 0 do return \"\", true; _buf := %s.allocator_make_slice(_a, u8, len(_s)); if len(_buf) == 0 do return \"\", false; _out, _err := %s.percent_decode(_buf, _s); return _out, _err == .None }})(%s, %s)",
			mem, pkg_alias, str_txt, alloc_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "net_percent_decode")
		return true
	}
	return false
}

@(private = "file")
rewrite_os_read_entire_file_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int, force_file := false) -> bool {
	path_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":               alloc_expr = fv.value
				case "name", "path", "f", "file": path_expr = fv.value
				}
				continue
			}
		}
		if path_expr == nil {
			path_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if path_expr == nil do return false

	is_file_ptr := force_file || is_os_file_ptr_type(infer_expr(r, path_expr))

	visit_expr(r, path_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	path_txt := edits_apply_range(r.src, path_expr.pos.offset, path_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	coll := use_auto_import(r, .Collections)

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	if is_file_ptr {
		rep := rewriter_owned(r, fmt.aprintf(
			"(proc(allocator: Allocator, f: ^%s.File) -> ([]u8, %s.Error) {{ out := %s.array_alloc_make(allocator, u8); chunk: [4096]u8; for {{ n, rerr := %s.read(f, chunk[:]); if rerr != .None {{ %s.array_alloc_destroy(&out); return nil, rerr }}; if n == 0 do break; if !%s.array_alloc_append_slice(&out, chunk[:n]) {{ %s.array_alloc_destroy(&out); return nil, .IO_Error }} }}; return %s.array_alloc_slice(&out), .None }})(%s, %s)",
			pkg_alias, pkg_alias, coll, pkg_alias, coll, coll, coll, coll, alloc_txt, path_txt,
		))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "os_read_entire_file_handle")
		return true
	}
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(allocator: Allocator, path: string) -> ([]u8, %s.Error) {{ file, opened := %s.file_open_handle(path, {{.Read}}); if !opened do return nil, .IO_Error; defer _ = %s.file_close_handle(&file); out := %s.array_alloc_make(allocator, u8); chunk: [4096]u8; for {{ n, read_ok := %s.file_read_handle(&file, chunk[:]); if !read_ok {{ %s.array_alloc_destroy(&out); return nil, .IO_Error }}; if n == 0 do break; if !%s.array_alloc_append_slice(&out, chunk[:n]) {{ %s.array_alloc_destroy(&out); return nil, .IO_Error }} }}; return %s.array_alloc_slice(&out), .None }})(%s, %s)",
		pkg_alias, pkg_alias, pkg_alias, coll, pkg_alias, coll, coll, coll, coll, alloc_txt, path_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "os_read_entire_file")
	return true
}

@(private = "file")
rewrite_os_write_entire_file_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	path_expr: ^ast.Expr
	data_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "name", "path": path_expr = fv.value
				case "data":         data_expr = fv.value
				case "perm", "truncate":
				}
				continue
			}
		}
		if path_expr == nil {
			path_expr = arg
		} else if data_expr == nil {
			data_expr = arg
		}
	}
	if path_expr == nil || data_expr == nil do return false

	data_is_str := infer_expr(r, data_expr).kind == .String
	visit_expr(r, path_expr, false, false, depth + 1)
	visit_expr(r, data_expr, false, false, depth + 1)

	path_txt := edits_apply_range(r.src, path_expr.pos.offset, path_expr.end.offset, &r.edits, context.temp_allocator)
	data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
	if data_is_str {
		data_txt = fmt.tprintf("transmute([]u8)(%s)", data_txt)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.write_entire_file(%s, %s)", pkg_alias, path_txt, data_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "os_write_entire_file")
	return true
}

@(private = "file")
rewrite_strconv_write_int_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias, target_fn: string, depth: int) -> bool {
	buf_expr: ^ast.Expr
	val_expr: ^ast.Expr
	base_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "buf":       buf_expr = fv.value
				case "i", "u":    val_expr = fv.value
				case "base":      base_expr = fv.value
				}
				continue
			}
		}
		if buf_expr == nil {
			buf_expr = arg
		} else if val_expr == nil {
			val_expr = arg
		} else if base_expr == nil {
			base_expr = arg
		}
	}
	if buf_expr == nil || val_expr == nil do return false

	visit_expr(r, buf_expr, false, false, depth + 1)
	visit_expr(r, val_expr, false, false, depth + 1)
	if base_expr != nil {
		visit_expr(r, base_expr, false, false, depth + 1)
	}

	buf_txt := edits_apply_range(r.src, buf_expr.pos.offset, buf_expr.end.offset, &r.edits, context.temp_allocator)
	val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if base_expr != nil {
		base_txt := edits_apply_range(r.src, base_expr.pos.offset, base_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("(%s.%s(%s, %s, %s) or_else \"\")", pkg_alias, target_fn, buf_txt, val_txt, base_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.%s(%s, %s) or_else \"\")", pkg_alias, target_fn, buf_txt, val_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strconv_write_int_to_format")
	return true
}

@(private = "file")
rewrite_strconv_write_float_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	buf_expr: ^ast.Expr
	val_expr: ^ast.Expr
	prec_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "buf":  buf_expr = fv.value
				case "val":  val_expr = fv.value
				case "prec": prec_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if buf_expr == nil && len(pos_args) >= 1 do buf_expr = pos_args[0]
	if val_expr == nil && len(pos_args) >= 2 do val_expr = pos_args[1]
	// Odin: write_float(buf, val, fmt, prec, bit_size[, ...])
	if prec_expr == nil && len(pos_args) >= 4 do prec_expr = pos_args[3]
	if buf_expr == nil || val_expr == nil do return false

	use_prec := prec_expr != nil
	visit_expr(r, buf_expr, false, false, depth + 1)
	visit_expr(r, val_expr, false, false, depth + 1)
	if use_prec {
		visit_expr(r, prec_expr, false, false, depth + 1)
	}

	buf_txt := edits_apply_range(r.src, buf_expr.pos.offset, buf_expr.end.offset, &r.edits, context.temp_allocator)
	val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if use_prec {
		prec_txt := edits_apply_range(r.src, prec_expr.pos.offset, prec_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("(%s.format_float(%s, %s, %s) or_else \"\")", pkg_alias, buf_txt, val_txt, prec_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("(%s.format_float(%s, %s) or_else \"\")", pkg_alias, buf_txt, val_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "strconv_write_float_to_format")
	return true
}

@(private = "file")
rewrite_legacy_hash_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias, field, prefix, stat_key: string, depth: int) -> bool {
	se := e.expr.derived_expr.(^ast.Selector_Expr)
	switch field {
	case "init", "init_256":
		if field == "init_256" && prefix != "sha256" do return false
		if len(e.args) == 1 {
			arg := e.args[0]
			u := unwrap_parens(arg)
			if ue, is_ue := u.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
				visit_expr(r, ue.expr, false, false, depth + 1)
				lhs_txt := edits_apply_range(r.src, ue.expr.pos.offset, ue.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s = %s.%s_init()", lhs_txt, pkg_alias, prefix))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			} else {
				visit_expr(r, arg, false, false, depth + 1)
				ptr_txt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s)^ = %s.%s_init()", ptr_txt, pkg_alias, prefix))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			}
			inc_rule(r.stats, stat_key)
			return true
		}
	case "update":
		if len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, rewriter_owned(r, fmt.aprintf("%s_update", prefix)), depth)
			inc_rule(r.stats, stat_key)
			return true
		}
	case "final":
		if len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			ctx_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			dst_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			mem_alias := use_auto_import(r, .Memory)
			tmp_id := r.digest_tmp_counter
			r.digest_tmp_counter += 1
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("_digest_%d := %s.%s_final(%s); _ = %s.bytes_copy(%s, _digest_%d[:])", tmp_id, pkg_alias, prefix, ctx_txt, mem_alias, dst_txt, tmp_id))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, stat_key)
			return true
		}
	}
	return false
}

@(private = "file")
rewrite_crypto_hash_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias, field: string, depth: int) -> bool {
	alg_prefix_and_size :: proc(expr: ^ast.Expr) -> (prefix: string, digest_const: string, ok: bool) {
		u := unwrap_parens(expr)
		if u == nil do return "", "", false
		name := ""
		if ise, is_ise := u.derived_expr.(^ast.Implicit_Selector_Expr); is_ise && ise.field != nil {
			name = ise.field.name
		} else if se, is_se := u.derived_expr.(^ast.Selector_Expr); is_se && se.field != nil {
			name = se.field.name
		}
		switch name {
		case "SHA256":               return "sha256", "SHA256_DIGEST_SIZE", true
		case "Insecure_SHA1", "SHA1": return "sha1", "SHA1_DIGEST_SIZE", true
		case "Insecure_MD5", "MD5":   return "md5", "MD5_DIGEST_SIZE", true
		}
		return "", "", false
	}

	switch field {
	case "init":
		if len(e.args) == 2 {
			prefix, _, aok := alg_prefix_and_size(e.args[1])
			if !aok do return false
			arg := e.args[0]
			u := unwrap_parens(arg)
			if ue, is_ue := u.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
				visit_expr(r, ue.expr, false, false, depth + 1)
				lhs_txt := edits_apply_range(r.src, ue.expr.pos.offset, ue.expr.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s = %s.%s_init()", lhs_txt, pkg_alias, prefix))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			} else {
				visit_expr(r, arg, false, false, depth + 1)
				ptr_txt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s)^ = %s.%s_init()", ptr_txt, pkg_alias, prefix))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			}
			inc_rule(r.stats, "crypto_hash_call")
			return true
		}
	case "update", "final":
		return rewrite_legacy_hash_call(r, e, pkg_alias, field, "sha256", "crypto_hash_call", depth)
	case "hash_bytes", "hash_string":
		if len(e.args) >= 2 && len(e.args) <= 3 {
			prefix, digest_const, aok := alg_prefix_and_size(e.args[0])
			if !aok do return false
			data_expr := e.args[1]
			alloc_expr: ^ast.Expr
			if len(e.args) == 3 {
				if fv, is_fv := e.args[2].derived_expr.(^ast.Field_Value); is_fv {
					alloc_expr = fv.value
				} else {
					alloc_expr = e.args[2]
				}
			}
			visit_expr(r, data_expr, false, false, depth + 1)
			if alloc_expr != nil {
				visit_expr(r, alloc_expr, false, false, depth + 1)
			}
			data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
			alloc_txt := "context.allocator"
			if alloc_expr != nil {
				alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
			}
			mem_alias := use_auto_import(r, .Memory)
			param_type := "[]u8" if field == "hash_bytes" else "string"
			hash_fn := fmt.tprintf("%s_hash_bytes", prefix) if field == "hash_bytes" else fmt.tprintf("%s_hash_string", prefix)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_alloc: Allocator, _in: %s) -> []u8 {{ _d := %s.%s(_in); _out := %s.allocator_make_slice(_alloc, u8, %s.%s); _ = %s.bytes_copy(_out, _d[:]); return _out }})(%s, %s)",
				param_type, pkg_alias, hash_fn, mem_alias, pkg_alias, digest_const, mem_alias, alloc_txt, data_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "crypto_hash_call")
			return true
		}
	}
	return false
}

@(private = "file")
rewrite_runtime_mem_free_with_size_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) < 2 || len(e.args) > 3 do return false
	ptr_expr: ^ast.Expr
	size_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "ptr":       ptr_expr = fv.value
				case "byte_size": size_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if ptr_expr == nil {
			ptr_expr = arg
		} else if size_expr == nil {
			size_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if ptr_expr == nil || size_expr == nil do return false

	ptr_ti := infer_expr(r, ptr_expr)
	is_rawptr := ptr_ti.type_name == "rawptr" || ptr_ti.raw_type == "rawptr"

	visit_expr(r, ptr_expr, false, false, depth + 1)
	if is_rawptr {
		visit_expr(r, size_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	ptr_txt := edits_apply_range(r.src, ptr_expr.pos.offset, ptr_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem_alias := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_rawptr {
		size_txt := edits_apply_range(r.src, size_expr.pos.offset, size_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_bytes(%s, ([^]u8)(%s)[:%s])", mem_alias, alloc_txt, ptr_txt, size_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.allocator_free_ptr(%s, %s)", mem_alias, alloc_txt, ptr_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "runtime_mem_free_with_size")
	return true
}

@(private = "file")
rewrite_posix_fcntl_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	if len(e.args) < 2 || len(e.args) > 3 do return false
	cmd_expr := unwrap_parens(e.args[1])
	ise, is_ise := cmd_expr.derived_expr.(^ast.Implicit_Selector_Expr)
	if !is_ise || ise.field == nil do return false
	cmd_const := ""
	switch ise.field.name {
	case "GETFL": cmd_const = "F_GETFL"
	case "SETFL": cmd_const = "F_SETFL"
	case "GETFD": cmd_const = "F_GETFD"
	case "SETFD": cmd_const = "F_SETFD"
	case:         return false
	}
	visit_expr(r, e.args[0], false, false, depth + 1)
	rep_cmd := rewriter_owned(r, fmt.aprintf("%s.%s", pkg_alias, cmd_const))
	edit_replace(&r.edits, e.args[1].pos.offset, e.args[1].end.offset, rep_cmd, depth)
	if len(e.args) == 3 {
		visit_expr(r, e.args[2], false, false, depth + 1)
		edit_open(&r.edits, e.args[2].pos.offset, "int(", depth)
		edit_close(&r.edits, e.args[2].end.offset, ")", depth)
	}
	inc_rule(r.stats, "posix_fcntl_call")
	return true
}

@(private = "file")
rewrite_os_env_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, fn_name: string, depth: int) -> bool {
	key_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":    alloc_expr = fv.value
				case "key", "name":  key_expr = fv.value
				}
				continue
			}
		}
		if key_expr == nil {
			key_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if key_expr == nil do return false

	visit_expr(r, key_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	key_txt := edits_apply_range(r.src, key_expr.pos.offset, key_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s, %s)", pkg_alias, fn_name, alloc_txt, key_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, fmt.tprintf("os_%s", fn_name))
	return true
}

@(private = "file")
rewrite_ed25519_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, field: string, depth: int) -> bool {
	switch field {
	case "private_key_set_bytes":
		if len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			src_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_dst: ^%s.Ed25519_Seed, _src: []u8) -> bool {{ if len(_src) != %s.ED25519_SEED_SIZE do return false; for _i in 0 ..< %s.ED25519_SEED_SIZE {{ _dst^[_i] = _src[_i] }}; return true }})(%s, %s)",
				pkg_alias, pkg_alias, pkg_alias, ptr_txt, src_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	case "public_key_set_bytes":
		if len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			src_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_dst: ^%s.Ed25519_Public_Key, _src: []u8) -> bool {{ if len(_src) != %s.ED25519_PUBLIC_KEY_SIZE do return false; for _i in 0 ..< %s.ED25519_PUBLIC_KEY_SIZE {{ _dst^[_i] = _src[_i] }}; return true }})(%s, %s)",
				pkg_alias, pkg_alias, pkg_alias, ptr_txt, src_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	case "private_key_clear":
		if len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_k: ^%s.Ed25519_Seed) {{ _k^ = {{}} }})(%s)", pkg_alias, ptr_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	case "private_key_public_bytes":
		if len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			dst_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_k: ^%s.Ed25519_Seed, _dst: []u8) {{ _pub := %s.ed25519_public_key(_k^); if len(_dst) >= %s.ED25519_PUBLIC_KEY_SIZE {{ for _i in 0 ..< %s.ED25519_PUBLIC_KEY_SIZE {{ _dst[_i] = _pub[_i] }} }} }})(%s, %s)",
				pkg_alias, pkg_alias, pkg_alias, pkg_alias, ptr_txt, dst_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	case "sign":
		if len(e.args) == 3 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			visit_expr(r, e.args[2], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			msg_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			dst_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_k: ^%s.Ed25519_Seed, _msg: []u8, _dst: []u8) {{ _sig := %s.ed25519_sign(_k^, _msg); if len(_dst) >= %s.ED25519_SIGNATURE_SIZE {{ for _i in 0 ..< %s.ED25519_SIGNATURE_SIZE {{ _dst[_i] = _sig[_i] }} }} }})(%s, %s, %s)",
				pkg_alias, pkg_alias, pkg_alias, pkg_alias, ptr_txt, msg_txt, dst_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	case "verify":
		if len(e.args) == 3 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			visit_expr(r, e.args[2], false, false, depth + 1)
			ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			msg_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			sig_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_k: ^%s.Ed25519_Public_Key, _msg: []u8, _sig: []u8) -> bool {{ if len(_sig) != %s.ED25519_SIGNATURE_SIZE do return false; _s: %s.Ed25519_Signature; for _i in 0 ..< %s.ED25519_SIGNATURE_SIZE {{ _s[_i] = _sig[_i] }}; return %s.ed25519_verify(_k^, _msg, _s) }})(%s, %s, %s)",
				pkg_alias, pkg_alias, pkg_alias, pkg_alias, pkg_alias, ptr_txt, msg_txt, sig_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "ed25519_call")
			return true
		}
	}
	return false
}

@(private = "file")
rewrite_os_read_dir_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, has_count_arg: bool, depth: int) -> bool {
	path_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator":           alloc_expr = fv.value
				case "path", "dir", "name": path_expr = fv.value
				case "n":                   // drop Odin max-entries count argument
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if len(pos_args) >= 1 && path_expr == nil {
		path_expr = pos_args[0]
	}
	if has_count_arg {
		// `os.read_directory_by_path(path, n, allocator)`: skip positional `n` at index 1.
		if len(pos_args) >= 3 && alloc_expr == nil {
			alloc_expr = pos_args[2]
		} else if len(pos_args) == 2 && alloc_expr == nil && is_allocator_expr(r, pos_args[1]) {
			alloc_expr = pos_args[1]
		}
	} else {
		if len(pos_args) >= 2 && alloc_expr == nil {
			alloc_expr = pos_args[1]
		}
	}
	if path_expr == nil do return false

	visit_expr(r, path_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	path_txt := edits_apply_range(r.src, path_expr.pos.offset, path_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf("%s.read_directory_entries_err(%s, %s)", pkg_alias, alloc_txt, path_txt))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "os_read_all_directory_by_path")
	return true
}

@(private = "file")
rewrite_queue_init_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	if len(e.args) < 1 || len(e.args) > 3 do return false
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	q_expr: ^ast.Expr
	cap_expr: ^ast.Expr
	alloc_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "q", "queue":                        q_expr = fv.value
				case "cap", "capacity", "initial_capacity": cap_expr = fv.value
				case "allocator":                         alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}

	rest := pos_args[:]
	if q_expr == nil && len(rest) >= 1 {
		q_expr = rest[0]
		rest = rest[1:]
	}
	if q_expr == nil do return false

	switch len(rest) {
	case 1:
		if alloc_expr == nil && is_allocator_expr(r, rest[0]) {
			alloc_expr = rest[0]
		} else if cap_expr == nil {
			cap_expr = rest[0]
		}
	case:
		if len(rest) >= 2 {
			if cap_expr == nil do cap_expr = rest[0]
			if alloc_expr == nil do alloc_expr = rest[1]
		}
	}

	visit_expr(r, q_expr, false, false, depth + 1)
	if cap_expr != nil {
		visit_expr(r, cap_expr, false, false, depth + 1)
	}
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	q_txt := edits_apply_range(r.src, q_expr.pos.offset, q_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if cap_expr != nil {
		cap_txt := edits_apply_range(r.src, cap_expr.pos.offset, cap_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("%s.queue_init(%s, %s, %s)", pkg_alias, q_txt, alloc_txt, cap_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.queue_init(%s, %s)", pkg_alias, q_txt, alloc_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "queue_init")
	return true
}

@(private = "file")
rewrite_json_parse_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, is_string: bool, depth: int) -> bool {
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	input_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	spec_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "allocator": alloc_expr = fv.value
				case "data", "s": input_expr = fv.value
				case "spec": spec_expr = fv.value
				case "parse_integers": // drop Odin-only parser option args
				}
				continue
			}
		}
		append(&pos_args, arg)
	}

	if input_expr == nil && len(pos_args) >= 1 {
		input_expr = pos_args[0]
	}
	if spec_expr == nil && len(pos_args) >= 2 {
		spec_expr = pos_args[1]
	}
	// Odin signature: parse[_string](data, spec := ..., parse_integers := false, allocator := context.allocator)
	if alloc_expr == nil && len(pos_args) >= 4 {
		alloc_expr = pos_args[3]
	}
	if input_expr == nil do return false

	allow_jsonc := false
	if spec_expr != nil {
		spec_txt := strings.trim_space(r.src[spec_expr.pos.offset:spec_expr.end.offset])
		if strings.has_suffix(spec_txt, "JSON5") || strings.has_suffix(spec_txt, "MJSON") {
			allow_jsonc = true
		}
	}

	visit_expr(r, input_expr, false, false, depth + 1)
	if alloc_expr != nil {
		visit_expr(r, alloc_expr, false, false, depth + 1)
	}

	input_txt := edits_apply_range(r.src, input_expr.pos.offset, input_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if is_string {
		if allow_jsonc {
			rep = rewriter_owned(r, fmt.aprintf("%s.parse_value(%s, transmute([]u8)(%s), true, true)", pkg_alias, alloc_txt, input_txt))
		} else {
			rep = rewriter_owned(r, fmt.aprintf("%s.parse_value(%s, transmute([]u8)(%s))", pkg_alias, alloc_txt, input_txt))
		}
		inc_rule(r.stats, "json_parse_string")
	} else {
		if allow_jsonc {
			rep = rewriter_owned(r, fmt.aprintf("%s.parse_value(%s, %s, true, true)", pkg_alias, alloc_txt, input_txt))
		} else {
			rep = rewriter_owned(r, fmt.aprintf("%s.parse_value(%s, %s)", pkg_alias, alloc_txt, input_txt))
		}
		inc_rule(r.stats, "json_parse")
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	return true
}

@(private = "file")
rewrite_mem_dynamic_arena_init_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	if len(e.args) < 1 do return false
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	arena_expr: ^ast.Expr
	block_size_expr: ^ast.Expr

	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "a", "arena":   arena_expr = fv.value
				case "block_size":   block_size_expr = fv.value
				case "block_allocator", "array_allocator", "out_band_size", "alignment":
					// Formula's os.growing_arena_init takes only (arena, block_size := 65536).
				}
				continue
			}
		}
		append(&pos_args, arg)
	}

	if arena_expr == nil && len(pos_args) >= 1 {
		arena_expr = pos_args[0]
	}
	// Odin signature: dynamic_arena_init(a, block_allocator, array_allocator, block_size, out_band_size, alignment)
	if block_size_expr == nil && len(pos_args) >= 4 {
		block_size_expr = pos_args[3]
	}
	if arena_expr == nil do return false

	visit_expr(r, arena_expr, false, false, depth + 1)
	if block_size_expr != nil {
		visit_expr(r, block_size_expr, false, false, depth + 1)
	}

	arena_txt := edits_apply_range(r.src, arena_expr.pos.offset, arena_expr.end.offset, &r.edits, context.temp_allocator)
	os_alias := use_auto_import(r, .Os)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep: string
	if block_size_expr != nil {
		bs_txt := edits_apply_range(r.src, block_size_expr.pos.offset, block_size_expr.end.offset, &r.edits, context.temp_allocator)
		rep = rewriter_owned(r, fmt.aprintf("%s.growing_arena_init(%s, %s)", os_alias, arena_txt, bs_txt))
	} else {
		rep = rewriter_owned(r, fmt.aprintf("%s.growing_arena_init(%s)", os_alias, arena_txt))
	}
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "mem_dynamic_arena_init_to_os")
	return true
}

@(private = "file")
try_rewrite_stdlib_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, is_expr_stmt: bool, depth: int) -> bool {
	se, is_se := e.expr.derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return false
	pkg_id, is_id := se.expr.derived_expr.(^ast.Ident)
	if !is_id || scope_has_local(&r.scopes, pkg_id.name) do return false

	field := se.field.name

	if pkg_id.name in r.runtime_aliases {
		switch field {
		case "DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD":
			edit_replace(&r.edits, e.pos.offset, e.end.offset, "/* temp_guard */", depth)
			inc_rule(r.stats, "strip_temp_allocator_guard")
			return true
		case "heap_allocator":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			os_alias := use_auto_import(r, .Os)
			edit_replace(&r.edits, se.expr.pos.offset, se.expr.end.offset, os_alias, depth)
			inc_rule(r.stats, "runtime_heap_allocator_to_os")
			return true
		case "default_context":
			if len(e.args) == 0 {
				os_alias := use_auto_import(r, .Os)
				rep := rewriter_owned(r, fmt.aprintf("Context{{allocator = %s.heap_allocator(), temp_allocator = %s.heap_allocator()}}", os_alias, os_alias))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_default_context_to_lit")
				return true
			}
		case "default_logger":
			if len(e.args) == 0 {
				edit_replace(&r.edits, e.pos.offset, e.end.offset, "Logger{}", depth)
				inc_rule(r.stats, "runtime_default_logger_to_lit")
				return true
			}
		case "trap":
			if len(e.args) == 0 {
				intr := use_auto_import(r, .Intrinsics)
				rep := rewriter_owned(r, fmt.aprintf("%s.trap()", intr))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_trap_to_intrinsics")
				return true
			}
		case "memset":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				mem_alias := use_auto_import(r, .Memory)
				rep := rewriter_owned(r, fmt.aprintf("%s.set", mem_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_memset_to_memory_set")
				return true
			}
		case "mem_free_with_size":
			return rewrite_runtime_mem_free_with_size_call(r, e, depth)
		case "arena_init", "default_temp_allocator_init":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arena_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				bs_txt := ""
				if len(e.args) >= 2 {
					if sz, sz_ok := eval_simple_int(e.args[1]); !(sz_ok && sz == 0) {
						visit_expr(r, e.args[1], false, false, depth + 1)
						bs_txt = edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
					}
				}
				os_alias := use_auto_import(r, .Os)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if len(bs_txt) > 0 {
					rep = rewriter_owned(r, fmt.aprintf("%s.growing_arena_init(%s, %s)", os_alias, arena_txt, bs_txt))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("%s.growing_arena_init(%s)", os_alias, arena_txt))
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_arena_init_to_os" if field == "arena_init" else "runtime_default_temp_allocator_init_to_os")
				return true
			}
		case "default_temp_allocator_destroy":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				os_alias := use_auto_import(r, .Os)
				rep := rewriter_owned(r, fmt.aprintf("%s.growing_arena_destroy", os_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_default_temp_allocator_destroy_to_os")
				return true
			}
		case "default_temp_allocator":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				os_alias := use_auto_import(r, .Os)
				rep := rewriter_owned(r, fmt.aprintf("%s.growing_arena_allocator", os_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_default_temp_allocator_to_os")
				return true
			}
		case "new":
			return rewrite_new_call(r, e, depth)
		case "free":
			return rewrite_free_call(r, e, depth)
		case "resize", "non_zero_resize":
			return rewrite_resize_call(r, e, is_expr_stmt, depth)
		case "mem_copy_non_overlapping", "mem_copy":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				mem := use_auto_import(r, .Memory)
				callee := rewriter_owned(r, fmt.aprintf("%s.copy_mem", mem))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				inc_rule(r.stats, "runtime_mem_copy")
				return true
			}
		case "mem_zero":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				n_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.set(%s, 0, %s)", mem, p_txt, n_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_mem_zero")
				return true
			}
		case "memory_compare":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				n_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.bytes_compare(([^]u8)(%s)[:%s], ([^]u8)(%s)[:%s])", mem, a_txt, n_txt, b_txt, n_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "runtime_memory_compare")
				return true
			}
		case "mem_alloc":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_runtime_mem_alloc_call(r, e, false, depth)
			}
		case "mem_alloc_non_zeroed":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_runtime_mem_alloc_call(r, e, true, depth)
			}
		case "clear_dynamic_array", "clear_soa":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				coll := use_auto_import(r, .Collections)
				callee := rewriter_owned(r, fmt.aprintf("%s.array_alloc_clear", coll))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				inc_rule(r.stats, "clear_dynamic_array")
				return true
			}
		}
	}

	if pkg_id.name in r.bits_aliases {
		switch field {
		case "count_ones", "count_leading_zeros", "count_trailing_zeros", "byte_swap":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				intr := use_auto_import(r, .Intrinsics)
				callee := rewriter_owned(r, fmt.aprintf("%s.%s", intr, field))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				inc_rule(r.stats, "bits_to_intrinsics")
				return true
			}
		case "log2":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				intr := use_auto_import(r, .Intrinsics)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc \"contextless\" (_v: u64) -> u64 {{ if _v == 0 do return 0; return 63 - %s.count_leading_zeros(_v) }})(u64(%s))", intr, arg_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "bits_log2_to_intrinsics")
				return true
			}
		}
	}

	if pkg_id.name in r.virtual_aliases {
		if field == "arena_allocator_proc" && len(e.args) >= 6 && len(e.args) <= 7 {
			for i in 0 ..< 6 do visit_expr(r, e.args[i], false, false, depth + 1)
			a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			a2 := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			a3 := edits_apply_range(r.src, e.args[3].pos.offset, e.args[3].end.offset, &r.edits, context.temp_allocator)
			a4 := edits_apply_range(r.src, e.args[4].pos.offset, e.args[4].end.offset, &r.edits, context.temp_allocator)
			a5 := edits_apply_range(r.src, e.args[5].pos.offset, e.args[5].end.offset, &r.edits, context.temp_allocator)
			mem := use_auto_import(r, .Memory)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc(_d: rawptr, _m: %s.Allocator_Mode, _sz, _al: int, _old: rawptr, _osz: int) -> ([]u8, %s.Allocator_Error) {{ _a := %s.growing_arena_allocator((^%s.Growing_Arena)(_d)); if _a.procedure == nil do return nil, .Out_Of_Memory; _b, _ok := (transmute(%s.Allocator_Proc)_a.procedure)(_d, _m, _sz, _al, _old, _osz); return _b, _ok ? .None : .Out_Of_Memory }})(%s, %s, %s, %s, %s, %s)",
				mem, mem, pkg_id.name, pkg_id.name, mem, a0, a1, a2, a3, a4, a5,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "virtual_arena_allocator_proc")
			return true
		}
		if field == "arena_init_static" && len(e.args) == 3 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.growing_arena_init(%s, %s)", pkg_id.name, a0, a1))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "virtual_arena_to_growing")
			return true
		}
	}

	if pkg_id.name in r.image_aliases || pkg_id.name in r.image_png_aliases || pkg_id.name in r.image_bmp_aliases || pkg_id.name in r.image_jpeg_aliases {
		if field == "destroy" && len(e.args) >= 1 && len(e.args) <= 2 {
			img_expr: ^ast.Expr
			alloc_expr: ^ast.Expr
			pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
			for arg in e.args {
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
						switch fid.name {
						case "img":       img_expr = fv.value
						case "allocator": alloc_expr = fv.value
						}
						continue
					}
				}
				append(&pos_args, arg)
			}
			if img_expr == nil && len(pos_args) >= 1 do img_expr = pos_args[0]
			if alloc_expr == nil && len(pos_args) >= 2 do alloc_expr = pos_args[1]
			if img_expr != nil {
				visit_expr(r, img_expr, false, false, depth + 1)
				if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
				img_txt := edits_apply_range(r.src, img_expr.pos.offset, img_expr.end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if alloc_expr != nil {
					alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
				}
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_img: ^%s.Image, _alloc: Allocator) {{ if _img != nil {{ %s.allocator_free_slice(_alloc, _img.pixels); %s.allocator_free_ptr(_alloc, _img) }} }})(%s, %s)",
					pkg_id.name, mem, mem, img_txt, alloc_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "image_destroy")
				return true
			}
		}
		if field == "load_from_bytes" && (pkg_id.name in r.image_png_aliases || pkg_id.name in r.image_bmp_aliases || pkg_id.name in r.image_jpeg_aliases) && len(e.args) >= 1 && len(e.args) <= 3 {
			data_expr: ^ast.Expr
			alloc_expr: ^ast.Expr
			pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
			for arg in e.args {
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
						switch fid.name {
						case "data":      data_expr = fv.value
						case "allocator": alloc_expr = fv.value
						}
						continue
					}
				}
				append(&pos_args, arg)
			}
			if data_expr == nil && len(pos_args) >= 1 do data_expr = pos_args[0]
			if alloc_expr == nil {
				if len(pos_args) >= 3 {
					alloc_expr = pos_args[2]
				} else if len(pos_args) == 2 && is_allocator_expr(r, pos_args[1]) {
					alloc_expr = pos_args[1]
				}
			}
			if data_expr != nil {
				visit_expr(r, data_expr, false, false, depth + 1)
				if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
				data_txt := edits_apply_range(r.src, data_expr.pos.offset, data_expr.end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if alloc_expr != nil {
					alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
				}
				mem := use_auto_import(r, .Memory)
				img_mod := pkg_id.name
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if pkg_id.name in r.image_png_aliases {
					rep = rewriter_owned(r, fmt.aprintf(
						"(proc(_data: []u8, _alloc: Allocator) -> (^%s.Image, %s.Image_Error) {{ _hdr, _herr := %s.png_decode_header(_data); if _herr != .None do return nil, _herr; _scratch_len := _hdr.width * _hdr.height * 8 + len(_data) + 524288; _scratch, _sok := %s.allocator_allocate_bytes_non_zeroed(_alloc, _scratch_len, 8); if !_sok do return nil, .Out_Of_Memory; defer %s.allocator_free_slice(_alloc, _scratch); _arena := %s.arena_make(_scratch); _decoded, _derr := %s.png_decode(&_arena, _data); if _derr != .None do return nil, _derr; _pix := %s.allocator_make_slice(_alloc, u8, len(_decoded.pixels)); if len(_decoded.pixels) > 0 && len(_pix) == 0 do return nil, .Out_Of_Memory; _ = %s.bytes_copy(_pix, _decoded.pixels); _out := %s.allocator_new(_alloc, %s.Image); if _out == nil {{ %s.allocator_free_slice(_alloc, _pix); return nil, .Out_Of_Memory }}; _out^ = %s.Image{{width = _decoded.width, height = _decoded.height, pixels = _pix}}; return _out, .None }})(%s, %s)",
						img_mod, img_mod, img_mod, mem, mem, mem, img_mod, mem, mem, mem, img_mod, mem, img_mod, data_txt, alloc_txt,
					))
					inc_rule(r.stats, "image_png_load_from_bytes")
				} else if pkg_id.name in r.image_jpeg_aliases {
					rep = rewriter_owned(r, fmt.aprintf(
						"(proc(_data: []u8, _alloc: Allocator) -> (^%s.Image, %s.Image_Error) {{ _scratch_len := len(_data) * 16 + 1048576; _scratch, _sok := %s.allocator_allocate_bytes_non_zeroed(_alloc, _scratch_len, 8); if !_sok do return nil, .Out_Of_Memory; defer %s.allocator_free_slice(_alloc, _scratch); _arena := %s.arena_make(_scratch); _decoded, _derr := %s.jpeg_decode(&_arena, _data); if _derr != .None do return nil, _derr; _pix := %s.allocator_make_slice(_alloc, u8, len(_decoded.pixels)); if len(_decoded.pixels) > 0 && len(_pix) == 0 do return nil, .Out_Of_Memory; _ = %s.bytes_copy(_pix, _decoded.pixels); _out := %s.allocator_new(_alloc, %s.Image); if _out == nil {{ %s.allocator_free_slice(_alloc, _pix); return nil, .Out_Of_Memory }}; _out^ = %s.Image{{width = _decoded.width, height = _decoded.height, pixels = _pix}}; return _out, .None }})(%s, %s)",
						img_mod, img_mod, mem, mem, mem, img_mod, mem, mem, mem, img_mod, mem, img_mod, data_txt, alloc_txt,
					))
					inc_rule(r.stats, "image_jpeg_load_from_bytes")
				} else {
					rep = rewriter_owned(r, fmt.aprintf(
						"(proc(_data: []u8, _alloc: Allocator) -> (^%s.Image, %s.Image_Error) {{ _scratch_len := len(_data) * 2 + 65536; _scratch, _sok := %s.allocator_allocate_bytes_non_zeroed(_alloc, _scratch_len, 8); if !_sok do return nil, .Out_Of_Memory; defer %s.allocator_free_slice(_alloc, _scratch); _arena := %s.arena_make(_scratch); _decoded, _derr := %s.bmp_decode(&_arena, _data); if _derr != .None do return nil, _derr; _pix := %s.allocator_make_slice(_alloc, u8, len(_decoded.pixels)); if len(_decoded.pixels) > 0 && len(_pix) == 0 do return nil, .Out_Of_Memory; _ = %s.bytes_copy(_pix, _decoded.pixels); _out := %s.allocator_new(_alloc, %s.Image); if _out == nil {{ %s.allocator_free_slice(_alloc, _pix); return nil, .Out_Of_Memory }}; _out^ = %s.Image{{width = _decoded.width, height = _decoded.height, pixels = _pix}}; return _out, .None }})(%s, %s)",
						img_mod, img_mod, mem, mem, mem, img_mod, mem, mem, mem, img_mod, mem, img_mod, data_txt, alloc_txt,
					))
					inc_rule(r.stats, "image_bmp_load_from_bytes")
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				return true
			}
		}
		if field == "save_to_buffer" && pkg_id.name in r.image_bmp_aliases && len(e.args) >= 2 && len(e.args) <= 4 {
			out_expr: ^ast.Expr
			img_expr: ^ast.Expr
			alloc_expr: ^ast.Expr
			pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
			for arg in e.args {
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
						switch fid.name {
						case "output":    out_expr = fv.value
						case "img":       img_expr = fv.value
						case "allocator": alloc_expr = fv.value
						}
						continue
					}
				}
				append(&pos_args, arg)
			}
			if out_expr == nil && len(pos_args) >= 1 do out_expr = pos_args[0]
			if img_expr == nil && len(pos_args) >= 2 do img_expr = pos_args[1]
			if alloc_expr == nil && len(pos_args) >= 4 do alloc_expr = pos_args[3]
			if out_expr != nil && img_expr != nil {
				visit_expr(r, out_expr, false, false, depth + 1)
				visit_expr(r, img_expr, false, false, depth + 1)
				if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
				out_txt := edits_apply_range(r.src, out_expr.pos.offset, out_expr.end.offset, &r.edits, context.temp_allocator)
				img_txt := edits_apply_range(r.src, img_expr.pos.offset, img_expr.end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if alloc_expr != nil {
					alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
				}
				mem := use_auto_import(r, .Memory)
				coll := use_auto_import(r, .Collections)
				img_mod := pkg_id.name
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_out: ^%s.Array(u8), _img: ^%s.Image, _alloc: Allocator) -> %s.Image_Error {{ if _out == nil || _img == nil || _img.width <= 0 || _img.height <= 0 do return .Invalid_Argument; _npix := _img.width * _img.height; _bpp: u16 = 32; _src := _img^; _rgba: []u8; if len(_img.pixels) == _npix * 3 {{ _bpp = 24; _rgba = %s.allocator_make_slice(_alloc, u8, _npix * 4); if len(_rgba) < _npix * 4 do return .Out_Of_Memory; for _i in 0 ..< _npix {{ _rgba[_i * 4] = _img.pixels[_i * 3]; _rgba[_i * 4 + 1] = _img.pixels[_i * 3 + 1]; _rgba[_i * 4 + 2] = _img.pixels[_i * 3 + 2]; _rgba[_i * 4 + 3] = 255 }}; _src.pixels = _rgba }}; defer if len(_rgba) > 0 {{ %s.allocator_free_slice(_alloc, _rgba) }}; _scratch_len := _img.width * _img.height * 4 + _img.height * 4 + 4096; _scratch, _sok := %s.allocator_allocate_bytes_non_zeroed(_alloc, _scratch_len, 8); if !_sok do return .Out_Of_Memory; defer %s.allocator_free_slice(_alloc, _scratch); _arena := %s.arena_make(_scratch); _enc, _err := %s.bmp_encode(&_arena, _src, _bpp); if _err != .None do return _err; if !%s.array_alloc_append_slice(_out, _enc) do return .Out_Of_Memory; return .None }})(%s, %s, %s)",
					coll, img_mod, img_mod, mem, mem, mem, mem, mem, img_mod, coll, out_txt, img_txt, alloc_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "image_bmp_save_to_buffer")
				return true
			}
		}
	}

	if pkg_id.name in r.intrinsics_aliases {
		if (field == "mem_copy_non_overlapping" || field == "mem_copy") && len(e.args) == 3 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			mem_alias := use_auto_import(r, .Memory)
			callee := rewriter_owned(r, fmt.aprintf("%s.copy_mem", mem_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "intrinsics_mem_copy_to_memory")
			return true
		}
		if field == "mem_zero" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			dst_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			cnt_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			mem_alias := use_auto_import(r, .Memory)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.set(%s, 0, %s)", mem_alias, dst_txt, cnt_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "intrinsics_mem_zero_to_memory")
			return true
		}
		if field == "reverse_bits" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			math_alias := use_auto_import(r, .Math)
			callee := rewriter_owned(r, fmt.aprintf("%s.bit_reverse", math_alias))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "intrinsics_reverse_bits_to_math")
			return true
		}
		if field == "type_bit_set_underlying_type" && len(e.args) == 1 {
			underlying := ""
			u_arg := unwrap_parens(e.args[0])
			if arg_se, is_ase := u_arg.derived_expr.(^ast.Selector_Expr); is_ase && arg_se.field != nil {
				if arg_pkg, is_apkg := arg_se.expr.derived_expr.(^ast.Ident); is_apkg && arg_pkg.name in r.posix_aliases {
					switch arg_se.field.name {
					case "mode_t":  underlying = "u32"
					case "O_Flags": underlying = "i32"
					}
				}
			}
			if len(underlying) == 0 {
				if bst, is_bst := u_arg.derived_expr.(^ast.Bit_Set_Type); is_bst && bst.underlying != nil {
					visit_expr(r, bst.underlying, true, false, depth + 1)
					underlying = edits_apply_range(r.src, bst.underlying.pos.offset, bst.underlying.end.offset, &r.edits, context.temp_allocator)
				} else {
					arg_ti := type_from_expr(r, u_arg)
					if arg_ti.kind == .Bit_Set && len(arg_ti.elem_type) > 0 {
						underlying = arg_ti.elem_type
					}
				}
			}
			if len(underlying) > 0 {
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rewriter_owned(r, strings.clone(underlying)), depth)
				inc_rule(r.stats, "intrinsics_type_bit_set_underlying_type")
				return true
			}
		}
	}

	if pkg_id.name in r.time_aliases {
		switch field {
		case "tick_now", "tick_since", "tick_diff":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			os_alias := use_auto_import(r, .Os)
			edit_replace(&r.edits, se.expr.pos.offset, se.expr.end.offset, os_alias, depth)
			inc_rule(r.stats, "time_tick_to_os")
			return true
		case "time_to_unix", "to_unix_seconds":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "time_unix_seconds", depth)
				inc_rule(r.stats, "time_to_unix")
				return true
			}
		case "to_unix_nanoseconds", "time_to_unix_nano":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s)._nsec", arg_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_to_unix_nanoseconds")
				return true
			}
		case "weekday":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"%s.weekday(%s.plain_date_from_epoch_days(%s.floor_divide_i64(%s.time_to_unix_nano(%s), %s.NANOSECONDS_PER_DAY)))",
					pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, arg_txt, pkg_id.name,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_weekday")
				return true
			}
		case "date":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "time_date", depth)
				inc_rule(r.stats, "time_date_clock")
				return true
			}
		case "clock", "clock_from_time":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "time_clock", depth)
				inc_rule(r.stats, "time_date_clock")
				return true
			}
		case "diff":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "time_diff", depth)
				inc_rule(r.stats, "time_diff")
				return true
			}
		case "since":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.time_diff(%s, %s.now())", pkg_id.name, arg_txt, pkg_id.name))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_since")
				return true
			}
		case "unix":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				sec_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				nsec_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.time_from_unix_nanoseconds(i64(%s) * 1_000_000_000 + i64(%s))", pkg_id.name, sec_txt, nsec_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_unix")
				return true
			}
		case "sleep":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				threads_alias := use_auto_import(r, .Threads)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.sleep_milliseconds(i64(%s) / 1_000_000)", threads_alias, arg_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_sleep_to_threads")
				return true
			}
		case "datetime_to_time":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_dt: %s.Plain_Date_Time) -> (%s.Time, bool) {{ _inst, _ok := %s.plain_date_time_to_instant_utc(_dt); return %s.time_from_unix_nanoseconds(i64(_inst)), _ok }})(%s)",
					pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, arg_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "time_datetime_to_time")
				return true
			}
		}
	}

	if pkg_id.name in r.datetime_aliases {
		if field == "components_to_datetime" && len(e.args) == 6 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			a2 := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			a3 := edits_apply_range(r.src, e.args[3].pos.offset, e.args[3].end.offset, &r.edits, context.temp_allocator)
			a4 := edits_apply_range(r.src, e.args[4].pos.offset, e.args[4].end.offset, &r.edits, context.temp_allocator)
			a5 := edits_apply_range(r.src, e.args[5].pos.offset, e.args[5].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc(_y: i64, _m, _d, _H, _M, _S: i8) -> (%s.Plain_Date_Time, bool) {{ _dt := %s.Plain_Date_Time{{date = {{year = i32(_y), month = u8(_m), day = u8(_d)}}, time = {{hour = u8(_H), minute = u8(_M), second = u8(_S)}}}}; return _dt, %s.plain_date_time_valid(_dt) }})(%s, %s, %s, %s, %s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, a0, a1, a2, a3, a4, a5))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "datetime_components_to_datetime")
			return true
		}
	}

	if pkg_id.name in r.os_aliases {
		switch field {
		case "exit":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "exit_process", depth)
			inc_rule(r.stats, "os_exit_to_exit_process")
			return true
		case "process_wait":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				t_txt := "-1"
				if len(e.args) == 2 {
					t_arg := e.args[1]
					if fv, is_fv := t_arg.derived_expr.(^ast.Field_Value); is_fv && fv.value != nil {
						t_arg = fv.value
					}
					t_txt = edits_apply_range(r.src, t_arg.pos.offset, t_arg.end.offset, &r.edits, context.temp_allocator)
				}
				temp_alias := use_auto_import(r, .Temporal)
				tgt := use_auto_import(r, .Target)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_p: %s.Process, _t: %s.Duration = -1) -> (%s.Process_State, %s.Error) {{ _st, _err := %s.process_wait(_p, _t); #if %s.OS == .Linux {{ if _err == .None && _st.exit_code > 128 && _st.exit_code < 192 do _st.exit_code -= 128 }}; return _st, _err }})(%s, %s)",
					pkg_id.name, temp_alias, pkg_id.name, pkg_id.name, pkg_id.name, tgt, p_txt, t_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_process_wait")
				return true
			}
		case "environ":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "environ_list", depth)
			inc_rule(r.stats, "os_environ_to_environ_list")
			return true
		case "get_env", "lookup_env":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_os_env_call(r, e, pkg_id.name, field, depth)
			}
		case "exists":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "path_exists", depth)
				inc_rule(r.stats, "os_exists_to_path_exists")
				return true
			}
		case "is_file":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_p: string) -> bool {{ return %s.path_exists(_p) && !%s.is_directory(_p) }})(%s)", pkg_id.name, pkg_id.name, arg_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_is_file")
				return true
			}
		case "temp_dir":
			if len(e.args) <= 1 {
				return rewrite_os_temp_dir_call(r, e, false, depth)
			}
		case "get_uid":
			if len(e.args) == 0 {
				tgt := use_auto_import(r, .Target)
				lin := use_auto_import(r, .Linux)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc() -> int {{ #if %s.OS == .Linux {{ return int(%s.getuid()) }} else {{ return 0 }} }})()", tgt, lin))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_get_uid")
				return true
			}
		case "get_euid":
			if len(e.args) == 0 {
				tgt := use_auto_import(r, .Target)
				lin := use_auto_import(r, .Linux)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc() -> int {{ #if %s.OS == .Linux {{ return int(%s.geteuid()) }} else {{ return 0 }} }})()", tgt, lin))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_get_euid")
				return true
			}
		case "read_dir":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				f_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if len(e.args) == 3 {
					alloc_txt = edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				}
				fmt_alias := use_auto_import(r, .Format)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"%s.read_directory_entries_err(%s, %s.printf_alloc(%s.heap_allocator(), \"/proc/self/fd/%%d\", %s.value((%s).fd)))",
					pkg_id.name, alloc_txt, fmt_alias, pkg_id.name, fmt_alias, f_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_read_dir")
				return true
			}
		case "change_times":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				a_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				m_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				tgt := use_auto_import(r, .Target)
				lin := use_auto_import(r, .Linux)
				intr := use_auto_import(r, .Intrinsics)
				str_alias := use_auto_import(r, .Strings)
				mem := use_auto_import(r, .Memory)
				temp_alias := use_auto_import(r, .Temporal)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_p: string, _a: %s.Time, _m: %s.Time) -> %s.Error {{ #if %s.OS == .Linux {{ _cp := %s.clone_to_cstring(context.allocator, _p); defer %s.allocator_free_ptr(context.allocator, (^u8)(rawptr(_cp))); _ts := [2]%s.Time_Specification{{{{seconds = _a._nsec / 1_000_000_000, nanoseconds = _a._nsec %% 1_000_000_000}}, {{seconds = _m._nsec / 1_000_000_000, nanoseconds = _m._nsec %% 1_000_000_000}}}}; _st := i64(%s.syscall(uintptr(280), uintptr(i64(%s.AT_FDCWD)), uintptr(_cp), uintptr(&_ts[0]), 0)); return .None if _st >= 0 else .IO_Error }} else {{ return .Unsupported }} }})(%s, %s, %s)",
					temp_alias, temp_alias, pkg_id.name, tgt, str_alias, mem, lin, intr, lin, p_txt, a_txt, m_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_change_times")
				return true
			}
		case "rename":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rename_err", depth)
				inc_rule(r.stats, "os_rename_err")
				return true
			}
		case "make_directory":
			if len(e.args) == 1 || len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "make_directory_err", depth)
				inc_rule(r.stats, "os_make_directory_err")
				return true
			}
		case "remove_all":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "remove_tree", depth)
				inc_rule(r.stats, "os_remove_all_to_remove_tree")
				return true
			}
		case "read_all_directory_by_path":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_os_read_dir_call(r, e, pkg_id.name, false, depth)
			}
		case "read_directory_by_path":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				return rewrite_os_read_dir_call(r, e, pkg_id.name, true, depth)
			}
		case "make_directory_all":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "make_directory_all_err", depth)
				inc_rule(r.stats, "os_make_directory_all_err")
				return true
			}
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				dir_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.make_directory_all_err(%s)", pkg_id.name, dir_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_make_directory_all_err")
				return true
			}
		case "read_entire_file", "read_entire_file_from_path":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_os_read_entire_file_call(r, e, pkg_id.name, depth)
			}
		case "read_entire_file_from_file":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_os_read_entire_file_call(r, e, pkg_id.name, depth, true)
			}
		case "write_entire_file":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				return rewrite_os_write_entire_file_call(r, e, pkg_id.name, depth)
			}
		case "walker_init_path":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				w_arg := unwrap_parens(e.args[0])
				lhs_txt: string
				if ue, is_ue := w_arg.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
					lhs_txt = edits_apply_range(r.src, ue.expr.pos.offset, ue.expr.end.offset, &r.edits, context.temp_allocator)
				} else {
					ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
					lhs_txt = fmt.tprintf("(%s)^", ptr_txt)
				}
				path_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if len(e.args) == 3 {
					alloc_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
					rep = rewriter_owned(r, fmt.aprintf("%s = %s.walker_create_path(%s, %s)", lhs_txt, pkg_id.name, path_txt, alloc_txt))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("%s = %s.walker_create_path(%s)", lhs_txt, pkg_id.name, path_txt))
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_walker_init_path_to_create")
				return true
			}
		case "walker_error":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				w_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_: ^%s.Walker) -> (string, %s.Error) {{ return \"\", .None }})(%s)", pkg_id.name, pkg_id.name, w_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "os_walker_error_stub")
				return true
			}
		case "process_exec":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_os_process_exec_call(r, e, pkg_id.name, depth)
			}
		case "process_start":
			if len(e.args) == 1 {
				return rewrite_os_process_start_call(r, e, pkg_id.name, depth)
			}
		}
	}

	if pkg_id.name in r.strings_aliases {
		switch field {
		case "builder_make", "builder_make_none":
			return rewrite_strings_builder_make(r, e, pkg_id.name, false, depth)
		case "builder_init":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				b_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if len(e.args) == 2 {
					alloc_txt = edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				}
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s)^ = %s.allocator_builder_make(%s)", b_txt, pkg_id.name, alloc_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_builder_init")
				return true
			}
		case "builder_make_len_cap":
			return rewrite_strings_builder_make(r, e, pkg_id.name, true, depth)
		case "builder_destroy":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_destroy", depth)
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "builder_reset":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_clear", depth)
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "write_string":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_string", depth)
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "write_byte":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_byte", depth)
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "write_bytes":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_bytes", depth)
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "write_rune":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_rune", depth)
			if len(e.args) == 2 {
				edit_open(&r.edits, e.args[1].pos.offset, "u32(", depth)
				edit_close(&r.edits, e.args[1].end.offset, ")", depth)
			}
			inc_rule(r.stats, "strings_builder_op")
			return true
		case "write_int", "write_i64":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_int", depth)
				edit_open(&r.edits, e.args[1].pos.offset, "i64(", depth)
				edit_close(&r.edits, e.args[1].end.offset, ")", depth)
				inc_rule(r.stats, "strings_builder_op")
				return true
			}
		case "write_uint", "write_u64":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "allocator_builder_append_uint", depth)
				edit_open(&r.edits, e.args[1].pos.offset, "u64(", depth)
				edit_close(&r.edits, e.args[1].end.offset, ")", depth)
				inc_rule(r.stats, "strings_builder_op")
				return true
			}
		case "to_string":
			if len(e.args) == 1 {
				ti := infer_expr(r, e.args[0])
				visit_expr(r, e.args[0], false, false, depth + 1)
				ptr_txt := ptr_arg_text(r, e.args[0], ti)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.allocator_builder_to_string(%s)", pkg_id.name, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_to_string")
				return true
			}
		case "to_writer":
			if len(e.args) == 1 {
				ti := infer_expr(r, e.args[0])
				visit_expr(r, e.args[0], false, false, depth + 1)
				ptr_txt := ptr_arg_text(r, e.args[0], ti)
				io_alias := use_auto_import(r, .Io)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"%s.Writer{{procedure = proc(_d: rawptr, _m: %s.Stream_Mode, _p: []u8, _o: i64, _w: %s.Seek_From) -> (i64, %s.Error) {{ if _m == .Write {{ if !%s.allocator_builder_append_bytes((^%s.Allocator_Builder)(_d), _p) {{ return 0, .Short_Write }}; return i64(len(_p)), .None }}; if _m == .Query {{ return %s.query_utility({{.Write, .Query}}) }}; return 0, .Unsupported }}, data = rawptr(%s)}}",
					io_alias, io_alias, io_alias, io_alias, pkg_id.name, pkg_id.name, io_alias, ptr_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_to_writer")
				return true
			}
		case "to_cstring":
			if len(e.args) == 1 {
				ti := infer_expr(r, e.args[0])
				visit_expr(r, e.args[0], false, false, depth + 1)
				ptr_txt := ptr_arg_text(r, e.args[0], ti)
				mem := use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_b: ^%s.Allocator_Builder) -> (cstring, %s.Allocator_Error) {{ return %s.clone_to_cstring(context.allocator, %s.allocator_builder_to_string(_b)), .None }})(%s)", pkg_id.name, mem, pkg_id.name, pkg_id.name, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_to_cstring")
				return true
			}
		case "trim_left_proc":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				p_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				utf8_alias := use_auto_import(r, .Utf8)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_s: string, _p: proc(rune) -> bool) -> string {{ _t := _s; for len(_t) > 0 {{ _r, _w := %s.decode_rune_string(_t); if _w <= 0 || !_p(rune(_r)) do break; _t = _t[_w:] }}; return _t }})(%s, %s)", utf8_alias, s_txt, p_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_trim_proc")
				return true
			}
		case "trim_right_proc":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				p_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				utf8_alias := use_auto_import(r, .Utf8)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_s: string, _p: proc(rune) -> bool) -> string {{ _t := _s; for len(_t) > 0 {{ _r, _w := %s.decode_last_rune_string(_t); if _w <= 0 || !_p(rune(_r)) do break; _t = _t[:len(_t) - _w] }}; return _t }})(%s, %s)", utf8_alias, s_txt, p_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_trim_proc")
				return true
			}
		case "trim_proc":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				p_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				utf8_alias := use_auto_import(r, .Utf8)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_s: string, _p: proc(rune) -> bool) -> string {{ _t := _s; for len(_t) > 0 {{ _r, _w := %s.decode_rune_string(_t); if _w <= 0 || !_p(rune(_r)) do break; _t = _t[_w:] }}; for len(_t) > 0 {{ _r, _w := %s.decode_last_rune_string(_t); if _w <= 0 || !_p(rune(_r)) do break; _t = _t[:len(_t) - _w] }}; return _t }})(%s, %s)", utf8_alias, utf8_alias, s_txt, p_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_trim_proc")
				return true
			}
		case "clone":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				rewrite_strings_clone_call(r, e, false, depth)
				return true
			}
		case "clone_to_cstring":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_strings_clone_to_cstring_call(r, e, pkg_id.name, depth)
			}
		case "clone_from_cstring":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				rewrite_strings_clone_from_cstring_call(r, e, false, depth)
				return true
			}
		case "string_from_ptr":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				len_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("string(([^]u8)(rawptr(%s))[:%s])", ptr_txt, len_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_string_from_ptr")
				return true
			}
		case "compare":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("((proc \"contextless\" (_a, _b: string) -> int {{ if _a < _b do return -1; if _a > _b do return 1; return 0 }})(%s, %s))", a_txt, b_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "strings_compare")
				return true
			}
		case "trim":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "trim_cutset", depth)
				inc_rule(r.stats, "strings_trim_to_trim_cutset")
				return true
			}
		case "concatenate":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				rewrite_strings_concatenate_call(r, e, false, depth)
				return true
			}
		case "replace_all":
			if len(e.args) >= 3 && len(e.args) <= 4 {
				rewrite_strings_replace_all_call(r, e, false, depth)
				return true
			}
		case "join":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				rewrite_strings_join_call(r, e, false, depth)
				return true
			}
		case "index":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "index_string", depth)
				inc_rule(r.stats, "strings_index_to_index_string")
				return true
			}
		case "last_index":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "last_index_string", depth)
				inc_rule(r.stats, "strings_last_index_to_last_index_string")
				return true
			}
		case "split":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				return rewrite_strings_split_call(r, e, pkg_id.name, "split_alloc", true, depth)
			}
		case "split_multi":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				s_expr: ^ast.Expr
				seps_expr: ^ast.Expr
				alloc_expr: ^ast.Expr
				for arg in e.args {
					if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
						if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
							switch fid.name {
							case "s":         s_expr = fv.value
							case "seps":      seps_expr = fv.value
							case "allocator": alloc_expr = fv.value
							}
							continue
						}
					}
					if s_expr == nil {
						s_expr = arg
					} else if seps_expr == nil {
						seps_expr = arg
					} else if alloc_expr == nil {
						alloc_expr = arg
					}
				}
				if s_expr != nil && seps_expr != nil {
					visit_expr(r, s_expr, false, false, depth + 1)
					visit_expr(r, seps_expr, false, false, depth + 1)
					if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
					s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
					seps_txt := edits_apply_range(r.src, seps_expr.pos.offset, seps_expr.end.offset, &r.edits, context.temp_allocator)
					if cl, is_cl := unwrap_parens(seps_expr).derived_expr.(^ast.Comp_Lit); is_cl && cl.type == nil {
						seps_txt = fmt.tprintf("[]string%s", seps_txt)
					}
					alloc_txt := "context.allocator"
					if alloc_expr != nil {
						alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
					}
					coll := use_auto_import(r, .Collections)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf(
						"(proc(_a: Allocator, _s: string, _seps: []string) -> []string {{ _out := %s.array_alloc_make(_a, string, 0); _start := 0; _i := 0; for _i < len(_s) {{ _m := 0; for _sep in _seps {{ if len(_sep) > 0 && %s.has_prefix(_s[_i:], _sep) {{ _m = len(_sep); break }} }}; if _m > 0 {{ %s.array_alloc_append(&_out, _s[_start:_i]); _i += _m; _start = _i }} else {{ _i += 1 }} }}; %s.array_alloc_append(&_out, _s[_start:]); return %s.array_alloc_slice(&_out) }})(%s, %s, %s)",
						coll, pkg_id.name, coll, coll, coll, alloc_txt, s_txt, seps_txt,
					))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "strings_split_multi")
					return true
				}
			}
		case "split_n":
			if len(e.args) >= 3 && len(e.args) <= 4 {
				return rewrite_strings_split_n_call(r, e, pkg_id.name, depth)
			}
		case "split_lines":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_strings_split_call(r, e, pkg_id.name, "split_lines_alloc", false, depth)
			}
		case "fields":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_strings_split_call(r, e, pkg_id.name, "fields_alloc", false, depth)
			}
		case "to_lower":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_strings_split_call(r, e, pkg_id.name, "to_lower_alloc", false, depth)
			}
		case "to_upper":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_strings_split_call(r, e, pkg_id.name, "to_upper_alloc", false, depth)
			}
		case "repeat":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				return rewrite_strings_repeat_call(r, e, pkg_id.name, depth)
			}
		}
	}

	if pkg_id.name in r.testing_aliases {
		if field == "expectf" {
			return rewrite_testing_expectf_call(r, e, pkg_id.name, depth)
		}
		if field == "expect_value" && len(e.args) >= 3 {
			arg1_ti := infer_expr(r, e.args[1])
			arg2_ti := infer_expr(r, e.args[2])
			has_nil_fix := false
			fix_arg := 0
			fix_rep := ""
			if is_nil_ident_expr(e.args[2]) {
				if is_nil_compared_enum(arg1_ti) {
					has_nil_fix, fix_arg, fix_rep = true, 2, ".None"
				} else if arg1_ti.pkg_dir == BUILTIN_LINUX_PKG && arg1_ti.type_name == "Errno" {
					has_nil_fix, fix_arg, fix_rep = true, 2, ".NONE"
				} else if arg1_ti.kind == .Json_Parse_Error {
					j_alias := use_auto_import(r, .Json)
					has_nil_fix, fix_arg, fix_rep = true, 2, rewriter_owned(r, fmt.aprintf("%s.Parse_Error{{}}", j_alias))
				}
			} else if is_nil_ident_expr(e.args[1]) {
				if is_nil_compared_enum(arg2_ti) {
					has_nil_fix, fix_arg, fix_rep = true, 1, ".None"
				} else if arg2_ti.pkg_dir == BUILTIN_LINUX_PKG && arg2_ti.type_name == "Errno" {
					has_nil_fix, fix_arg, fix_rep = true, 1, ".NONE"
				} else if arg2_ti.kind == .Json_Parse_Error {
					j_alias := use_auto_import(r, .Json)
					has_nil_fix, fix_arg, fix_rep = true, 1, rewriter_owned(r, fmt.aprintf("%s.Parse_Error{{}}", j_alias))
				}
			}
			_, has_local_struct_t := scope_lookup_struct(&r.scopes, "T")
			shadows_t := scope_has_local(&r.scopes, "T") || has_local_struct_t || (r.pkg != nil && "T" in r.pkg.top_names)
			if has_nil_fix || shadows_t {
				for arg, ai in e.args {
					if has_nil_fix && ai == fix_arg {
						edit_replace(&r.edits, arg.pos.offset, arg.end.offset, fix_rep, depth + 1)
						inc_rule(r.stats, "testing_expect_value_nil")
					} else {
						visit_expr(r, arg, false, false, depth + 1)
					}
				}
				if shadows_t {
					r.used_expect_value_helper = true
					r.expect_value_testing_alias = pkg_id.name
					edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, "_odin2fm_expect_value", depth)
					inc_rule(r.stats, "testing_expect_value_shadow_t")
				}
				return true
			}
		}
	}

	if pkg_id.name in r.reflect_aliases {
		if field == "enum_string" {
			return rewrite_reflect_enum_string_call(r, e, pkg_id.name, depth)
		}
	}

	if pkg_id.name in r.fmt_aliases {
		switch field {
		case "sbprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Sbprintf, is_expr_stmt, depth)
		case "sbprintfln":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Sbprintfln, is_expr_stmt, depth)
		case "aprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Aprintf, is_expr_stmt, depth)
		case "tprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Tprintf, is_expr_stmt, depth)
		case "tprintfln":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Tprintfln, is_expr_stmt, depth)
		case "ctprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Ctprintf, is_expr_stmt, depth)
		case "bprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Bprintf, is_expr_stmt, depth)
		case "printf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Printf, is_expr_stmt, depth)
		case "printfln":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Printfln, is_expr_stmt, depth)
		case "eprintf":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Eprintf, is_expr_stmt, depth)
		case "eprintfln":
			return rewrite_fmt_printf_call(r, e, pkg_id.name, .Eprintfln, is_expr_stmt, depth)
		case "fprintf", "fprintfln":
			if len(e.args) >= 2 {
				file_expr := e.args[0]
				pat_expr := e.args[1]
				visit_expr(r, file_expr, false, false, depth + 1)
				visit_expr(r, pat_expr, false, false, depth + 1)
				for arg in e.args[2:] {
					visit_expr(r, arg, false, false, depth + 1)
				}
				file_txt := edits_apply_range(r.src, file_expr.pos.offset, file_expr.end.offset, &r.edits, context.temp_allocator)
				pat_txt := edits_apply_range(r.src, pat_expr.pos.offset, pat_expr.end.offset, &r.edits, context.temp_allocator)
				if field == "fprintfln" {
					if nl, is_dq := append_newline_to_double_quoted_lit(pat_expr, pat_txt); is_dq {
						pat_txt = nl
					}
				}
				pat_verbs := extract_printf_verbs(pat_txt)
				os_alias := use_auto_import(r, .Os)
				b := strings.builder_make(context.temp_allocator)
				prefix := "_, _ = " if is_expr_stmt else ""
				fmt.sbprintf(&b, "%s%s.file_write_handle(%s, transmute([]u8)%s.printf_alloc(%s.heap_allocator(), %s", prefix, os_alias, file_txt, pkg_id.name, os_alias, pat_txt)
				for arg, vi in e.args[2:] {
					verb := pat_verbs[vi] if vi < len(pat_verbs) else u8(0)
					emit_fmt_value_arg(r, &b, pkg_id.name, arg, false, verb)
				}
				strings.write_string(&b, "))")
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "fmt_fprintf")
				return true
			}
		case "print":
			return rewrite_fmt_print_call(r, e, pkg_id.name, false, false, is_expr_stmt, depth)
		case "println":
			return rewrite_fmt_print_call(r, e, pkg_id.name, false, true, is_expr_stmt, depth)
		case "eprint":
			return rewrite_fmt_print_call(r, e, pkg_id.name, true, false, is_expr_stmt, depth)
		case "eprintln":
			return rewrite_fmt_print_call(r, e, pkg_id.name, true, true, is_expr_stmt, depth)
		case "aprint":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Aprint, depth)
		case "aprintln":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Aprintln, depth)
		case "tprint":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Tprint, depth)
		case "tprintln":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Tprintln, depth)
		case "sbprint":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Sbprint, depth)
		case "sbprintln":
			return rewrite_fmt_alloc_print_call(r, e, pkg_id.name, .Sbprintln, depth)
		case "assertf":
			if len(e.args) >= 2 {
				cond_expr := e.args[0]
				fmt_expr := e.args[1]
				visit_expr(r, cond_expr, false, false, depth + 1)
				visit_expr(r, fmt_expr, false, false, depth + 1)
				for arg in e.args[2:] {
					visit_expr(r, arg, false, false, depth + 1)
				}
				cond_txt := edits_apply_range(r.src, cond_expr.pos.offset, cond_expr.end.offset, &r.edits, context.temp_allocator)
				fmt_txt := edits_apply_range(r.src, fmt_expr.pos.offset, fmt_expr.end.offset, &r.edits, context.temp_allocator)
				b := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&b, "if !(%s) {{ panic(%s.printf_alloc(context.allocator, %s", cond_txt, pkg_id.name, fmt_txt)
				for arg in e.args[2:] {
					atxt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
					ati := infer_expr(r, arg)
					if ati.kind == .Enum {
						fmt.sbprintf(&b, ", %s.value(int(%s))", pkg_id.name, atxt)
					} else {
						fmt.sbprintf(&b, ", %s.value(%s)", pkg_id.name, atxt)
					}
				}
				fmt.sbprintf(&b, ")) }}")
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "fmt_assertf")
				return true
			}
		}
	}

	if pkg_id.name in r.simd_aliases {
		switch field {
		case "reduce_or", "reduce_and", "reduce_xor":
			intr_alias := use_auto_import(r, .Intrinsics)
			// Formula's bitwise SIMD reductions require an integer mask vector, not `#simd[N]bool`.
			// When wrapping `simd.lanes_*`, lower the inner comparison to `intrinsics.simd_lanes_*`.
			if len(e.args) == 1 {
				if icall, is_ic := unwrap_parens(e.args[0]).derived_expr.(^ast.Call_Expr); is_ic && len(icall.args) == 2 {
					if ise, is_ise := icall.expr.derived_expr.(^ast.Selector_Expr); is_ise && ise.field != nil {
						if ipkg, is_ip := ise.expr.derived_expr.(^ast.Ident); is_ip && ipkg.name in r.simd_aliases && !scope_has_local(&r.scopes, ipkg.name) {
							switch ise.field.name {
							case "lanes_lt", "lanes_gt", "lanes_le", "lanes_ge", "lanes_eq", "lanes_ne":
								visit_expr(r, icall.args[0], false, false, depth + 2)
								visit_expr(r, icall.args[1], false, false, depth + 2)
								inner_callee := rewriter_owned(r, fmt.aprintf("%s.simd_%s", intr_alias, ise.field.name))
								edit_replace(&r.edits, icall.expr.pos.offset, icall.expr.end.offset, inner_callee, depth + 1)
								outer_callee := rewriter_owned(r, fmt.aprintf("%s.simd_%s", intr_alias, field))
								edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, outer_callee, depth)
								inc_rule(r.stats, "simd_op_to_intrinsics")
								return true
							}
						}
					}
				}
			}
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			callee := rewriter_owned(r, fmt.aprintf("%s.simd_%s", intr_alias, field))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "simd_op_to_intrinsics")
			return true
		case "shr", "shl", "abs", "saturating_add", "saturating_sub",
		     "reduce_add_ordered", "reduce_mul_ordered", "reduce_min", "reduce_max",
		     "clamp", "select":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			intr_alias := use_auto_import(r, .Intrinsics)
			callee := rewriter_owned(r, fmt.aprintf("%s.simd_%s", intr_alias, field))
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
			inc_rule(r.stats, "simd_op_to_intrinsics")
			return true
		case "min", "max":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				intr_alias := use_auto_import(r, .Intrinsics)
				callee := rewriter_owned(r, fmt.aprintf("%s.simd_%s", intr_alias, field))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				inc_rule(r.stats, "simd_op_to_intrinsics")
				return true
			}
		case "shuffle":
			if len(e.args) >= 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				intr_alias := use_auto_import(r, .Intrinsics)
				callee := rewriter_owned(r, fmt.aprintf("%s.simd_shuffle", intr_alias))
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, callee, depth)
				inc_rule(r.stats, "simd_shuffle_to_intrinsics")
				return true
			}
		case "swizzle":
			if len(e.args) >= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				v_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				intr_alias := use_auto_import(r, .Intrinsics)
				b := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&b, "%s.simd_shuffle(%s, %s", intr_alias, v_txt, v_txt)
				for idx_arg in e.args[1:] {
					idx_txt := edits_apply_range(r.src, idx_arg.pos.offset, idx_arg.end.offset, &r.edits, context.temp_allocator)
					fmt.sbprintf(&b, ", %s", idx_txt)
				}
				strings.write_byte(&b, ')')
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "simd_swizzle_to_intrinsics")
				return true
			}
		case "extract_msbs":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "mask_u8", depth)
			inc_rule(r.stats, "simd_extract_msbs_to_mask_u8")
			return true
		case "lanes_lt", "lanes_gt", "lanes_le", "lanes_ge", "lanes_eq", "lanes_ne":
			if len(e.args) == 2 {
				op: string
				switch field {
				case "lanes_lt": op = "<"
				case "lanes_gt": op = ">"
				case "lanes_le": op = "<="
				case "lanes_ge": op = ">="
				case "lanes_eq": op = "=="
				case "lanes_ne": op = "!="
				}
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				lhs := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				rhs := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s %s %s)", lhs, op, rhs))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "simd_lanes_cmp")
				return true
			}
		}
	}

	if pkg_id.name in r.sync_aliases {
		switch field {
		case "guard", "mutex_guard", "rw_mutex_guard", "shared_guard", "rw_mutex_shared_guard":
			if is_expr_stmt && len(e.args) == 1 {
				if ga_pkg, lock_fn, unlock_fn, lock_arg, gok := match_sync_guard_call(r, e); gok {
					visit_expr(r, lock_arg, false, false, depth + 1)
					arg_txt := edits_apply_range(r.src, lock_arg.pos.offset, lock_arg.end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.%s(%s); defer %s.%s(%s)", ga_pkg, lock_fn, arg_txt, ga_pkg, unlock_fn, arg_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "sync_guard")
					return true
				}
			}
		case "shared_lock":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_shared_lock", depth)
			inc_rule(r.stats, "sync_rw_mutex_op")
			return true
		case "atomic_store", "atomic_store_explicit", "atomic_exchange", "atomic_exchange_explicit":
			if len(e.args) >= 2 {
				ptr_ti := infer_expr(r, e.args[0])
				if ue, is_ue := unwrap_parens(e.args[0]).derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
					ptr_ti = infer_expr(r, ue.expr)
				}
				if ptr_ti.kind == .Enum {
					enum_type := ptr_ti.raw_type if len(ptr_ti.raw_type) > 0 else ptr_ti.type_name
					if len(enum_type) > 0 && has_implicit_dot_in_expr(e.args[1]) {
						for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
						qualify_enum_dot_shorthands(r, e.args[1], enum_type, depth + 1)
						return true
					}
				}
			}
		case "atomic_compare_exchange_strong", "atomic_compare_exchange_weak":
			// In 1-value expression context (2-LHS decl/assign is handled earlier), unwrap the first result `prev`.
			if !is_expr_stmt && len(e.args) == 3 {
				type_str, tok := infer_concrete_type_str(r, e.args[2])
				if !tok || len(type_str) == 0 {
					type_str, tok = infer_concrete_type_str(r, e.args[1])
				}
				if (!tok || len(type_str) == 0) {
					if ue, is_ue := unwrap_parens(e.args[0]).derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And {
						type_str, tok = infer_concrete_type_str(r, ue.expr)
					}
				}
				if tok && len(type_str) > 0 {
					for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
					p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
					o_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
					n_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(proc(_p: ^%s, _o: %s, _n: %s) -> %s {{ _v, _ := %s.%s(_p, _o, _n); return _v }})(%s, %s, %s)",
						type_str, type_str, type_str, type_str, pkg_id.name, field, p_txt, o_txt, n_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "sync_atomic_cas_single_val")
					return true
				}
			}
		case "shared_unlock":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_shared_unlock", depth)
			inc_rule(r.stats, "sync_rw_mutex_op")
			return true
		case "try_shared_lock":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_try_shared_lock", depth)
			inc_rule(r.stats, "sync_rw_mutex_op")
			return true
		case "lock":
			is_rw := len(e.args) >= 1 && infer_expr(r, e.args[0]).kind == .RW_Mutex
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			if is_rw {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_lock", depth)
				inc_rule(r.stats, "sync_rw_mutex_op")
			} else {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "mutex_lock", depth)
				inc_rule(r.stats, "sync_mutex_op")
			}
			return true
		case "unlock":
			is_rw := len(e.args) >= 1 && infer_expr(r, e.args[0]).kind == .RW_Mutex
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			if is_rw {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_unlock", depth)
				inc_rule(r.stats, "sync_rw_mutex_op")
			} else {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "mutex_unlock", depth)
				inc_rule(r.stats, "sync_mutex_op")
			}
			return true
		case "try_lock":
			is_rw := len(e.args) >= 1 && infer_expr(r, e.args[0]).kind == .RW_Mutex
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			if is_rw {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "rw_mutex_try_lock", depth)
				inc_rule(r.stats, "sync_rw_mutex_op")
			} else {
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "mutex_try_lock", depth)
				inc_rule(r.stats, "sync_mutex_op")
			}
			return true
		case "barrier_init":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				r.used_sync_barrier = true
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, "_odin2fm_barrier_init", depth)
				inc_rule(r.stats, "sync_barrier")
				return true
			}
		case "barrier_wait":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				r.used_sync_barrier = true
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, "_odin2fm_barrier_wait", depth)
				inc_rule(r.stats, "sync_barrier")
				return true
			}
		case "wait":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "cond_wait", depth)
				inc_rule(r.stats, "sync_cond_op")
				return true
			}
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				arg_ti := infer_expr(r, e.args[0])
				if arg_ti.type_name == "Wait_Group" {
					edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "wait_group_wait", depth)
				} else {
					edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "sema_wait", depth)
				}
				inc_rule(r.stats, "sync_sema_op")
				return true
			}
		case "post":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "sema_post", depth)
				inc_rule(r.stats, "sync_sema_op")
				return true
			}
		case "wait_with_timeout":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "cond_wait_with_timeout", depth)
				inc_rule(r.stats, "sync_cond_op")
				return true
			}
		case "sema_wait_with_timeout":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				d_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				tgt := use_auto_import(r, .Target)
				os_alias := use_auto_import(r, .Os)
				temp_alias := use_auto_import(r, .Temporal)
				lin := use_auto_import(r, .Linux)
				intr := use_auto_import(r, .Intrinsics)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf(
					"(proc(_s: ^%s.Sema, _dur: %s.Duration) -> bool {{ if _s == nil do return false; #if %s.OS == .Windows {{ %s.mutex_lock(&_s.mutex); defer %s.mutex_unlock(&_s.mutex); if _s.count > 0 {{ _s.count -= 1; return true }}; if _dur <= 0 do return false; _start := %s.tick_now(); for _s.count <= 0 {{ _el := %s.tick_since(_start); if _el >= _dur do return false; _ = %s.cond_wait_with_timeout(&_s.cond, &_s.mutex, _dur - _el) }}; _s.count -= 1; return true }} else {{ _start := %s.tick_now(); for {{ _cur := _s.count.load(.Acquire); if _cur > 0 {{ _, _ok := _s.count.compare_exchange(_cur, _cur - 1, .Acquire, .Relaxed); if _ok do return true; continue }}; _el := %s.tick_since(_start); if _el >= _dur do return false; #if %s.OS == .Linux {{ _rem := i64(_dur - _el); _ts := %s.Time_Specification{{seconds = _rem / 1_000_000_000, nanoseconds = _rem %% 1_000_000_000}}; _ = %s.syscall(%s.SYS_FUTEX, uintptr(&_s.count), uintptr(u32(%s.FUTEX_WAIT)), 0, uintptr(&_ts), 0, 0) }} else {{ _ = %s.futex_wait_with_timeout((^%s.Futex)(rawptr(&_s.count)), 0, _dur - _el) }} }} }} }})(%s, %s)",
					pkg_id.name, temp_alias, tgt, pkg_id.name, pkg_id.name, os_alias, os_alias, pkg_id.name, os_alias, os_alias, tgt, lin, intr, lin, lin, pkg_id.name, pkg_id.name, s_txt, d_txt,
				))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "sync_sema_wait_with_timeout")
				return true
			}
		case "signal":
			if len(e.args) == 1 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "cond_signal", depth)
				inc_rule(r.stats, "sync_cond_op")
				return true
			}
		case "broadcast":
			if len(e.args) == 1 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "cond_broadcast", depth)
				inc_rule(r.stats, "sync_cond_op")
				return true
			}
		}
	}

	if pkg_id.name in r.slice_aliases {
		switch field {
		case "reinterpret":
			if len(e.args) == 2 {
				if arr_t, is_slice_t := e.args[0].derived_expr.(^ast.Array_Type); is_slice_t && arr_t.len == nil && arr_t.elem != nil {
					visit_expr(r, arr_t.elem, false, false, depth + 1)
					visit_expr(r, e.args[1], false, false, depth + 1)
					elem_txt := edits_apply_range(r.src, arr_t.elem.pos.offset, arr_t.elem.end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.args[0].pos.offset, e.args[0].end.offset)
					edit_replace(&r.edits, e.args[0].pos.offset, e.args[0].end.offset, rewriter_owned(r, strings.clone(elem_txt)), depth)
					inc_rule(r.stats, "slice_reinterpret_elem")
					return true
				}
			}
		case "min":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "min_value", depth)
			inc_rule(r.stats, "slice_min_max")
			return true
		case "max":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "max_value", depth)
			inc_rule(r.stats, "slice_min_max")
			return true
		case "all_of":
			if len(e.args) == 2 {
				val_ti := infer_expr(r, e.args[1])
				if !val_ti.is_proc_type {
					for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
					s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
					v_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
					slice_ti := infer_expr(r, e.args[0])
					elem_txt := strings.trim_space(slice_ti.elem_type)
					if len(elem_txt) == 0 do elem_txt = "u8"
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(proc(_s: []%s, _v: %s) -> bool {{ for _x in _s {{ if _x != _v do return false }}; return true }})(%s, %s)", elem_txt, elem_txt, s_txt, v_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "slice_all_of_value")
					return true
				}
			}
		case "clone":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				rewrite_slice_clone_call(r, e, false, depth)
				return true
			}
		case "clone_to_dynamic":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				if rewrite_slice_clone_to_dynamic_call(r, e, depth) {
					return true
				}
			}
		case "ptr_swap_non_overlapping":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				n_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(proc(_a, _b: rawptr, _n: int) {{ _pa, _pb := ([^]u8)(_a), ([^]u8)(_b); for _i in 0 ..< _n {{ _pa[_i], _pb[_i] = _pb[_i], _pa[_i] }} }})(%s, %s, int(%s))", a_txt, b_txt, n_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "slice_ptr_swap_non_overlapping")
				return true
			}
		case "map_keys":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				if rewrite_slice_map_keys_call(r, e, depth) {
					return true
				}
			}
		case "concatenate":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				if rewrite_slice_concatenate_call(r, e, depth) {
					return true
				}
			}
		case "enumerated_array":
			if len(e.args) == 1 {
				u_arg := unwrap_parens(e.args[0])
				if ue, is_ue := u_arg.derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
					visit_expr(r, ue.expr, false, false, depth + 1)
					inner_txt := edits_apply_range(r.src, ue.expr.pos.offset, ue.expr.end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(%s)[:]", inner_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				} else {
					visit_expr(r, e.args[0], false, false, depth + 1)
					ptr_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("(%s)^[:]", ptr_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				}
				inc_rule(r.stats, "slice_enumerated_array")
				return true
			}
		}
	}

	if pkg_id.name in r.json_aliases {
		switch field {
		case "parse_string":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_json_parse_call(r, e, pkg_id.name, true, depth)
			}
		case "parse":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_json_parse_call(r, e, pkg_id.name, false, depth)
			}
		case "unmarshal":
			if len(e.args) >= 2 && len(e.args) <= 4 {
				return rewrite_json_unmarshal_call(r, e, pkg_id.name, depth)
			}
		case "marshal":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				return rewrite_json_marshal_call(r, e, pkg_id.name, depth)
			}
		case "clone_value":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				val_expr: ^ast.Expr
				alloc_expr: ^ast.Expr
				for arg in e.args {
					if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
						if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
							switch fid.name {
							case "value", "v": val_expr = fv.value
							case "allocator":  alloc_expr = fv.value
							}
							continue
						}
					}
					if val_expr == nil {
						val_expr = arg
					} else if alloc_expr == nil {
						alloc_expr = arg
					}
				}
				if val_expr != nil {
					val_ti := infer_expr(r, val_expr)
					visit_expr(r, val_expr, false, false, depth + 1)
					if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
					val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
					if val_ti.kind == .Json_Object || val_ti.kind == .Json_Array {
						val_txt = fmt.tprintf("%s.Value(%s)", pkg_id.name, val_txt)
					}
					alloc_txt := "context.allocator"
					if alloc_expr != nil {
						alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
					}
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.clone_value(%s, %s)", pkg_id.name, val_txt, alloc_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "json_clone_value")
					return true
				}
			}
		case "destroy_value":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				val_expr: ^ast.Expr
				alloc_expr: ^ast.Expr
				for arg in e.args {
					if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
						if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
							switch fid.name {
							case "value", "v": val_expr = fv.value
							case "allocator":  alloc_expr = fv.value
							}
							continue
						}
					}
					if val_expr == nil {
						val_expr = arg
					} else if alloc_expr == nil {
						alloc_expr = arg
					}
				}
				if val_expr != nil {
					val_ti := infer_expr(r, val_expr)
					visit_expr(r, val_expr, false, false, depth + 1)
					if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
					val_txt := edits_apply_range(r.src, val_expr.pos.offset, val_expr.end.offset, &r.edits, context.temp_allocator)
					if val_ti.kind == .Json_Object || val_ti.kind == .Json_Array {
						val_txt = fmt.tprintf("%s.Value(%s)", pkg_id.name, val_txt)
					}
					alloc_txt := "context.allocator"
					if alloc_expr != nil {
						alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
					}
					edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
					rep := rewriter_owned(r, fmt.aprintf("%s.destroy_value(%s, %s)", pkg_id.name, alloc_txt, val_txt))
					edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
					inc_rule(r.stats, "json_destroy_value")
					return true
				}
			}
		}
	}

	if pkg_id.name in r.net_aliases {
		if rewrite_net_call(r, e, pkg_id.name, field, is_expr_stmt, depth) {
			return true
		}
	}

	if pkg_id.name in r.mem_aliases {
		switch field {
		case "alloc":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				return rewrite_mem_alloc_call(r, e, pkg_id.name, depth)
			}
		case "resize":
			if len(e.args) >= 3 && len(e.args) <= 5 {
				return rewrite_mem_resize_call(r, e, pkg_id.name, depth)
			}
		case "alloc_bytes":
			if len(e.args) >= 1 && len(e.args) <= 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				sz_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				align_txt := "8"
				if len(e.args) >= 2 {
					align_txt = edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				}
				alloc_txt := "context.allocator"
				if len(e.args) >= 3 {
					alloc_txt = edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				}
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.allocator_allocate_bytes_err(%s, %s, %s)", pkg_id.name, alloc_txt, sz_txt, align_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_alloc_bytes")
				return true
			}
		case "free_bytes":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				b_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				alloc_txt := "context.allocator"
				if len(e.args) == 2 {
					alloc_txt = edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				}
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.allocator_free_bytes(%s, %s)", pkg_id.name, alloc_txt, b_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_free_bytes")
				return true
			}
		case "arena_init":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("(%s)^ = %s.arena_make(%s)", a_txt, pkg_id.name, b_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_arena_init")
				return true
			}
		case "free":
			return rewrite_free_call(r, e, depth)
		case "free_all":
			return rewrite_free_all_call(r, e, depth)
		case "tracking_allocator_init":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				t_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				r.used_tracking_allocator = true
				_ = use_auto_import(r, .Collections)
				_ = use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("_odin2fm_tracking_allocator_init(%s, %s)", t_txt, b_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_tracking_allocator")
				return true
			}
		case "tracking_allocator_destroy":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				t_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				r.used_tracking_allocator = true
				_ = use_auto_import(r, .Collections)
				_ = use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("_odin2fm_tracking_allocator_destroy(%s)", t_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_tracking_allocator")
				return true
			}
		case "tracking_allocator":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				t_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				r.used_tracking_allocator = true
				_ = use_auto_import(r, .Collections)
				_ = use_auto_import(r, .Memory)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("_odin2fm_tracking_allocator(%s)", t_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_tracking_allocator")
				return true
			}
		case "dynamic_arena_init":
			if len(e.args) >= 1 {
				return rewrite_mem_dynamic_arena_init_call(r, e, depth)
			}
		case "copy":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "copy_mem", depth)
				inc_rule(r.stats, "mem_copy_to_copy_mem")
				return true
			}
		case "compare_ptrs":
			if len(e.args) == 3 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				n_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.bytes_compare(([^]u8)(%s)[:int(%s)], ([^]u8)(%s)[:int(%s)])", pkg_id.name, a_txt, n_txt, b_txt, n_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_compare_ptrs")
				return true
			}
		case "ptr_to_bytes":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				ptr_expr := e.args[0]
				ptr_txt := edits_apply_range(r.src, ptr_expr.pos.offset, ptr_expr.end.offset, &r.edits, context.temp_allocator)
				size_expr := fmt.tprintf("size_of((%s)^)", ptr_txt)
				if ue, is_ue := unwrap_parens(ptr_expr).derived_expr.(^ast.Unary_Expr); is_ue && ue.op.kind == .And && ue.expr != nil {
					inner_txt := edits_apply_range(r.src, ue.expr.pos.offset, ue.expr.end.offset, &r.edits, context.temp_allocator)
					size_expr = fmt.tprintf("size_of(%s)", inner_txt)
				}
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep: string
				if len(e.args) == 2 {
					cnt_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
					rep = rewriter_owned(r, fmt.aprintf("([^]u8)(%s)[:int(%s) * %s]", ptr_txt, cnt_txt, size_expr))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("([^]u8)(%s)[:%s]", ptr_txt, size_expr))
				}
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "mem_ptr_to_bytes")
				return true
			}
		}
	}

	if pkg_id.name in r.bytes_aliases {
		bytes_arg_as_string :: proc(r: ^Rewriter, arg: ^ast.Expr) -> string {
			unwrapped := unwrap_parens(arg)
			if tc, is_tc := unwrapped.derived_expr.(^ast.Type_Cast); is_tc && tc.tok.kind == .Transmute && tc.expr != nil {
				if infer_expr(r, tc.expr).kind == .String {
					return edits_apply_range(r.src, tc.expr.pos.offset, tc.expr.end.offset, &r.edits, context.temp_allocator)
				}
			}
			txt := edits_apply_range(r.src, arg.pos.offset, arg.end.offset, &r.edits, context.temp_allocator)
			return fmt.tprintf("transmute(string)(%s)", txt)
		}
		switch field {
		case "contains":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				s0 := bytes_arg_as_string(r, e.args[0])
				s1 := bytes_arg_as_string(r, e.args[1])
				str_alias := use_auto_import(r, .Strings)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.contains(%s, %s)", str_alias, s0, s1))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "bytes_contains_to_strings")
				return true
			}
		case "index_byte":
			if len(e.args) == 2 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				s0 := bytes_arg_as_string(r, e.args[0])
				b1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				str_alias := use_auto_import(r, .Strings)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.index_byte(%s, %s)", str_alias, s0, b1))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "bytes_index_byte_to_strings")
				return true
			}
		}
	}

	if pkg_id.name in r.queue_aliases {
		switch field {
		case "init":
			return rewrite_queue_init_call(r, e, pkg_id.name, depth)
		case "destroy":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_destroy", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "push_back":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_push_back", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "pop_front":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_pop_front_or_zero", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "pop_front_safe":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_pop_front", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "front":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_front", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "clear":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "queue_clear", depth)
			inc_rule(r.stats, "queue_op")
			return true
		case "len":
			if len(e.args) == 1 {
				ti := infer_expr(r, e.args[0])
				visit_expr(r, e.args[0], false, false, depth + 1)
				ptr_txt := ptr_arg_text(r, e.args[0], ti)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("%s.queue_len(%s)", pkg_id.name, ptr_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "queue_op")
				return true
			}
		}
	}

	if pkg_id.name in r.posix_aliases {
		if field == "system" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			r.used_libc_system = true
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, "_odin2fm_c_system", depth)
			inc_rule(r.stats, "libc_system")
			return true
		}
		if field == "fork" && len(e.args) == 0 {
			intr := use_auto_import(r, .Intrinsics)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc \"contextless\" () -> %s.pid_t {{ return %s.pid_t(%s.syscall(uintptr(57))) }})()", pkg_id.name, pkg_id.name, intr))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_fork")
			return true
		}
		if field == "link" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			a_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			b_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			intr := use_auto_import(r, .Intrinsics)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(proc \"contextless\" (_a, _b: cstring) -> %s.Result {{ return .OK if i64(%s.syscall(uintptr(86), uintptr(_a), uintptr(_b))) == 0 else .FAIL }})(%s, %s)", pkg_id.name, intr, a_txt, b_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_link")
			return true
		}
		if field == "WIFSIGNALED" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("((((%s) & 0x7F) != 0) && (((%s) & 0x7F) != 0x7F))", s_txt, s_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_wait_macro")
			return true
		}
		if field == "WTERMSIG" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			s_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.Signal((%s) & 0x7F)", pkg_id.name, s_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_wait_macro")
			return true
		}
		if field == "dlopen" && len(e.args) == 2 {
			if mask, mok := rtld_expr_to_mask(r, e.args[1], pkg_id.name); mok {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, e.args[1].pos.offset, e.args[1].end.offset, rewriter_owned(r, strings.clone(mask)), depth + 1)
				inc_rule(r.stats, "posix_dlopen_flags")
				return true
			}
		}
		if field == "signal" && len(e.args) == 2 {
			if ac, is_ac := unwrap_auto_cast(e.args[1]); is_ac {
				visit_expr(r, e.args[0], false, false, depth + 1)
				rewrite_auto_cast_with_target(r, ac, Auto_Cast_Target{type_str = "rawptr"}, depth + 1)
				return true
			}
			if !is_nil_ident_expr(e.args[1]) && !is_already_rawptr_proc_expr(r, e.args[1]) {
				is_sig_const := false
				if hse, is_hse := unwrap_parens(e.args[1]).derived_expr.(^ast.Selector_Expr); is_hse && hse.field != nil {
					if hse.field.name == "SIG_DFL" || hse.field.name == "SIG_IGN" || hse.field.name == "SIG_ERR" {
						is_sig_const = true
					}
				}
				if !is_sig_const {
					visit_expr(r, e.args[0], false, false, depth + 1)
					visit_expr(r, e.args[1], false, false, depth + 1)
					h_txt := strings.trim_space(edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator))
					if !strings.has_prefix(h_txt, "rawptr(") && !strings.has_prefix(h_txt, "transmute(") {
						edit_open(&r.edits, e.args[1].pos.offset, "transmute(rawptr)(", depth + 1)
						edit_close(&r.edits, e.args[1].end.offset, ")", depth + 1)
						inc_rule(r.stats, "posix_signal_handler_rawptr")
					}
					return true
				}
			}
		}
		if field == "fcntl" && len(e.args) >= 2 && len(e.args) <= 3 {
			if rewrite_posix_fcntl_call(r, e, pkg_id.name, depth) {
				return true
			}
		}
		if field == "recvmsg" && len(e.args) >= 2 && len(e.args) <= 3 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			fd_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			msg_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			flags_txt := "{}"
			if len(e.args) == 3 {
				flags_txt = edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			}
			lin := use_auto_import(r, .Linux)
			intr := use_auto_import(r, .Intrinsics)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_fd: %s.FD, _msg: ^%s.msghdr, _flags: %s.Msg_Flags) -> int {{ _r := i64(%s.syscall(%s.SYS_RECVMSG, uintptr(i64(_fd)), uintptr(_msg), uintptr(u32(transmute(i32)_flags)))); return -1 if _r < 0 else int(_r) }})(%s, %s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, intr, lin, fd_txt, msg_txt, flags_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_recvmsg")
			return true
		}
		if field == "accept" && len(e.args) == 3 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			fd_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			addr_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			len_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			lin := use_auto_import(r, .Linux)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_fd: %s.FD, _addr: ^%s.sockaddr, _len: ^%s.socklen_t) -> %s.FD {{ _r := %s.socket_accept(i32(_fd), rawptr(_addr), (^u32)(_len), 0); return -1 if _r < 0 else %s.FD(_r) }})(%s, %s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, lin, pkg_id.name, fd_txt, addr_txt, len_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_accept")
			return true
		}
		if field == "bind" && len(e.args) == 3 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			fd_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			addr_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			len_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			lin := use_auto_import(r, .Linux)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_fd: %s.FD, _addr: ^%s.sockaddr, _len: %s.socklen_t) -> %s.Result {{ return .OK if %s.socket_bind(i32(_fd), rawptr(_addr), u32(_len)) == 0 else .FAIL }})(%s, %s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, lin, fd_txt, addr_txt, len_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_bind")
			return true
		}
		if field == "listen" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			fd_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			bl_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			lin := use_auto_import(r, .Linux)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_fd: %s.FD, _bl: i32) -> %s.Result {{ return .OK if %s.socket_listen(i32(_fd), _bl) == 0 else .FAIL }})(%s, %s)",
				pkg_id.name, pkg_id.name, lin, fd_txt, bl_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_listen")
			return true
		}
		if field == "setenv" && len(e.args) == 3 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			k_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			v_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			os_alias := use_auto_import(r, .Os)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if is_expr_stmt {
				rep = rewriter_owned(r, fmt.aprintf("_ = %s.set_env(string(%s), string(%s))", os_alias, k_txt, v_txt))
			} else {
				rep = rewriter_owned(r, fmt.aprintf("(%s.Result.OK if %s.set_env(string(%s), string(%s)) else %s.Result.FAIL)", pkg_id.name, os_alias, k_txt, v_txt, pkg_id.name))
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_setenv")
			return true
		}
		if field == "unsetenv" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			k_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			os_alias := use_auto_import(r, .Os)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if is_expr_stmt {
				rep = rewriter_owned(r, fmt.aprintf("_ = %s.unset_env(string(%s))", os_alias, k_txt))
			} else {
				rep = rewriter_owned(r, fmt.aprintf("(%s.Result.OK if %s.unset_env(string(%s)) else %s.Result.FAIL)", pkg_id.name, os_alias, k_txt, pkg_id.name))
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_unsetenv")
			return true
		}
		if field == "symlink" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			o_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			n_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			lin := use_auto_import(r, .Linux)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_o: cstring, _n: cstring) -> %s.Result {{ return .OK if %s.file_symlink(([^]u8)(_o), ([^]u8)(_n)) == 0 else .FAIL }})(%s, %s)",
				pkg_id.name, lin, o_txt, n_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "posix_symlink")
			return true
		}
	}

	if pkg_id.name in r.log_aliases {
		if rewrite_log_call(r, e, pkg_id.name, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.linux_aliases {
		if field == "S_ISLNK" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			m_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("((transmute(u32)(%s) & %s.S_IFMT) == u32(0o120000))", m_txt, pkg_id.name))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_s_islnk")
			return true
		}
		if field == "getrlimit" && len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			res_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			lim_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			intr := use_auto_import(r, .Intrinsics)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_r: %s.RLimit_Resource, _l: ^%s.RLimit) -> %s.Errno {{ _s := i64(%s.syscall(uintptr(97), uintptr(i64(i32(_r))), uintptr(_l))); return _s < 0 ? %s.Errno(-_s) : .NONE }})(%s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, intr, pkg_id.name, res_txt, lim_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_getrlimit")
			return true
		}
		if field == "unlink" && len(e.args) == 1 && is_string_const_expr(r, e.args[0]) {
			visit_expr(r, e.args[0], false, false, depth + 1)
			edit_open(&r.edits, e.args[0].pos.offset, "cstring(raw_data(", depth + 1)
			edit_close(&r.edits, e.args[0].end.offset, "))", depth + 1)
			inc_rule(r.stats, "linux_unlink_cstring")
			return true
		}
		if field == "socketpair" && len(e.args) == 4 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			a0 := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			a1 := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			a2 := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
			a3 := edits_apply_range(r.src, e.args[3].pos.offset, e.args[3].end.offset, &r.edits, context.temp_allocator)
			intr := use_auto_import(r, .Intrinsics)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_d: %s.Address_Family, _t: %s.Socket_Type, _p: %s.Protocol, _sv: ^[2]i32) -> %s.Errno {{ _s := i64(%s.syscall(uintptr(53), uintptr(u16(_d)), uintptr(i32(_t)), uintptr(i32(_p)), uintptr(_sv))); return %s.Errno(-_s) if _s < 0 else .NONE }})(%s, %s, %s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, intr, pkg_id.name, a0, a1, a2, a3,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_socketpair")
			return true
		}
		if field == "rmdir" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			if is_string_const_expr(r, e.args[0]) {
				p_txt = fmt.tprintf("cstring(raw_data(%s))", p_txt)
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_p: cstring) -> %s.Errno {{ _s := %s.directory_remove(([^]u8)(_p)); return %s.Errno(-_s) if _s < 0 else .NONE }})(%s)",
				pkg_id.name, pkg_id.name, pkg_id.name, p_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_rmdir")
			return true
		}
		if field == "chmod" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			p_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			if is_string_const_expr(r, e.args[0]) {
				p_txt = fmt.tprintf("cstring(raw_data(%s))", p_txt)
			}
			m_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_p: cstring, _m: %s.Mode) -> %s.Errno {{ _s := %s.file_mode_set(([^]u8)(_p), transmute(u32)_m); return %s.Errno(-_s) if _s < 0 else .NONE }})(%s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, pkg_id.name, p_txt, m_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_chmod")
			return true
		}
		if field == "symlink" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			t_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			if is_string_const_expr(r, e.args[0]) {
				t_txt = fmt.tprintf("cstring(raw_data(%s))", t_txt)
			}
			l_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			if is_string_const_expr(r, e.args[1]) {
				l_txt = fmt.tprintf("cstring(raw_data(%s))", l_txt)
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf(
				"(proc \"contextless\" (_t: cstring, _l: cstring) -> %s.Errno {{ _s := %s.file_symlink(([^]u8)(_t), ([^]u8)(_l)); return %s.Errno(-_s) if _s < 0 else .NONE }})(%s, %s)",
				pkg_id.name, pkg_id.name, pkg_id.name, t_txt, l_txt,
			))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "linux_symlink")
			return true
		}
	}

	if pkg_id.name in r.rand_aliases {
		if field == "reset" && len(e.args) >= 1 && len(e.args) <= 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			seed_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			dst_txt := "_odin2fm_default_rng"
			if len(e.args) == 2 {
				visit_expr(r, e.args[1], false, false, depth + 1)
				gen_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				dst_txt = fmt.tprintf("(%s)^", gen_txt)
			} else if r.proc_has_rng_local {
				dst_txt = "_odin2fm_rng^"
			} else {
				r.used_default_rng = true
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s = %s.random_from_seed(%s)", dst_txt, pkg_id.name, seed_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rand_reset")
			return true
		}
		if field == "create" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "random_from_seed", depth)
			inc_rule(r.stats, "rand_create")
			return true
		}
		if field == "default_random_generator" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			arg_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("(%s)", arg_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rand_default_generator")
			return true
		}
		if field == "uint32" && len(e.args) <= 1 {
			gen_txt := "_odin2fm_rng"
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				gen_txt = edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			} else if !r.proc_has_rng_local {
				r.used_default_rng = true
				gen_txt = "&_odin2fm_default_rng"
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.next_u32(%s)", pkg_id.name, gen_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rand_next")
			return true
		}
		if field == "uint64" && len(e.args) <= 1 {
			gen_txt := "_odin2fm_rng"
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				gen_txt = edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			} else if !r.proc_has_rng_local {
				r.used_default_rng = true
				gen_txt = "&_odin2fm_default_rng"
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("%s.next_u64(%s)", pkg_id.name, gen_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rand_next")
			return true
		}
		if field == "int_max" && (len(e.args) == 1 || len(e.args) == 2) {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			n_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			gen_txt := "_odin2fm_rng"
			if len(e.args) == 2 {
				gen_txt = edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			} else if !r.proc_has_rng_local {
				r.used_default_rng = true
				gen_txt = "&_odin2fm_default_rng"
			}
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep := rewriter_owned(r, fmt.aprintf("int(%s.next_bounded_u64(%s, u64(%s)))", pkg_id.name, gen_txt, n_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "rand_int_max")
			return true
		}
	}

	if pkg_id.name in r.endian_aliases {
		switch field {
		case "put_u16", "put_u32", "put_u64", "put_i16", "put_i32", "put_i64", "put_f32", "put_f64":
			if len(e.args) == 3 {
				_, is_fv1 := e.args[1].derived_expr.(^ast.Field_Value)
				_, is_fv2 := e.args[2].derived_expr.(^ast.Field_Value)
				if !is_fv1 && !is_fv2 {
					visit_expr(r, e.args[0], false, false, depth + 1)
					visit_expr(r, e.args[1], false, false, depth + 1)
					visit_expr(r, e.args[2], false, false, depth + 1)
					order_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
					val_txt := edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
					edit_discard_range(&r.edits, e.args[1].pos.offset, e.args[1].end.offset)
					edit_discard_range(&r.edits, e.args[2].pos.offset, e.args[2].end.offset)
					edit_replace(&r.edits, e.args[1].pos.offset, e.args[1].end.offset, rewriter_owned(r, strings.clone(val_txt)), depth)
					edit_replace(&r.edits, e.args[2].pos.offset, e.args[2].end.offset, rewriter_owned(r, strings.clone(order_txt)), depth)
					inc_rule(r.stats, "endian_put_swap_args")
					return true
				}
			}
		}
	}

	if pkg_id.name in r.filepath_aliases {
		switch field {
		case "abs":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_filepath_abs_call(r, e, depth)
			}
		case "join":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_filepath_join_call(r, e, false, depth)
			}
		case "clean":
			if len(e.args) >= 1 && len(e.args) <= 2 {
				return rewrite_filepath_clean_call(r, e, false, depth)
			}
		case "dir":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "parent", depth)
				inc_rule(r.stats, "filepath_call")
				return true
			}
		case "base":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "base_name", depth)
				inc_rule(r.stats, "filepath_call")
				return true
			}
		case "is_abs":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "is_absolute", depth)
				inc_rule(r.stats, "filepath_call")
				return true
			}
		case "ext":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "extension", depth)
				inc_rule(r.stats, "filepath_call")
				return true
			}
		}
	}

	if pkg_id.name in r.strconv_aliases {
		switch field {
		case "write_int":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				return rewrite_strconv_write_int_call(r, e, pkg_id.name, "format_int", depth)
			}
		case "write_uint":
			if len(e.args) >= 2 && len(e.args) <= 3 {
				return rewrite_strconv_write_int_call(r, e, pkg_id.name, "format_uint", depth)
			}
		case "write_float", "append_float":
			if len(e.args) >= 2 && len(e.args) <= 6 {
				return rewrite_strconv_write_float_call(r, e, pkg_id.name, depth)
			}
		case "parse_i64_of_base":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "parse_i64", depth)
				inc_rule(r.stats, "strconv_parse_of_base")
				return true
			}
		case "parse_u64_of_base":
			if len(e.args) == 2 {
				for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "parse_u64", depth)
				inc_rule(r.stats, "strconv_parse_of_base")
				return true
			}
		}
	}

	if pkg_id.name in r.base64_aliases {
		switch field {
		case "encode":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_base64_encode_call(r, e, false, depth)
			}
		case "decode":
			if len(e.args) >= 1 && len(e.args) <= 4 {
				return rewrite_base64_decode_call(r, e, pkg_id.name, depth)
			}
		}
	}

	if pkg_id.name in r.hex_aliases {
		if rewrite_hex_call(r, e, pkg_id.name, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.diff_aliases {
		if rewrite_diff_call(r, e, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.sys_info_aliases {
		if rewrite_sys_info_call(r, e, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.tokenizer_aliases {
		switch field {
		case "init":
			if len(e.args) >= 2 && len(e.args) <= 4 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				visit_expr(r, e.args[1], false, false, depth + 1)
				if len(e.args) >= 3 {
					visit_expr(r, e.args[2], false, false, depth + 1)
				}
				t_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				src_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
				path_txt := "\"\""
				if len(e.args) >= 3 {
					path_txt = edits_apply_range(r.src, e.args[2].pos.offset, e.args[2].end.offset, &r.edits, context.temp_allocator)
				}
				r.used_odin_tokenizer = true
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				rep := rewriter_owned(r, fmt.aprintf("_odin_tok_init(%s, %s, %s)", t_txt, src_txt, path_txt))
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
				inc_rule(r.stats, "odin_tokenizer_inline")
				return true
			}
		case "scan":
			if len(e.args) == 1 {
				visit_expr(r, e.args[0], false, false, depth + 1)
				r.used_odin_tokenizer = true
				edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, "_odin_tok_scan", depth)
				inc_rule(r.stats, "odin_tokenizer_inline")
				return true
			}
		}
	}

	if pkg_id.name in r.xxhash_aliases {
		switch field {
		case "XXH64":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "xxhash64", depth)
			inc_rule(r.stats, "xxhash_call")
			return true
		case "XXH3_64_with_seed":
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "fnv1a_64", depth)
			inc_rule(r.stats, "xxhash_to_fnv1a_64")
			return true
		}
	}

	if pkg_id.name in r.ed25519_aliases {
		if rewrite_ed25519_call(r, e, pkg_id.name, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.sha1_aliases {
		if rewrite_legacy_hash_call(r, e, pkg_id.name, field, "sha1", "sha1_call", depth) {
			return true
		}
	}

	if pkg_id.name in r.md5_aliases {
		if rewrite_legacy_hash_call(r, e, pkg_id.name, field, "md5", "md5_call", depth) {
			return true
		}
	}

	if pkg_id.name in r.sha2_aliases {
		if rewrite_legacy_hash_call(r, e, pkg_id.name, field, "sha256", "sha2_call", depth) {
			return true
		}
	}

	if pkg_id.name in r.utf8_aliases {
		if field == "decode_rune" && len(e.args) == 1 {
			if infer_expr(r, e.args[0]).kind == .String {
				visit_expr(r, e.args[0], false, false, depth + 1)
				edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "decode_rune_in_string", depth)
				inc_rule(r.stats, "utf8_decode_rune_in_string")
				return true
			}
		}
		if field == "valid_string" && len(e.args) == 1 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, "is_valid_string", depth)
			inc_rule(r.stats, "utf8_valid_string")
			return true
		}
	}

	if pkg_id.name in r.crypto_hash_aliases {
		if rewrite_crypto_hash_call(r, e, pkg_id.name, field, depth) {
			return true
		}
	}

	if pkg_id.name in r.thread_aliases {
		if field == "run_with_poly_data" && len(e.args) == 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			d_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			fn_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			prefix := "_ = " if is_expr_stmt else ""
			rep := rewriter_owned(r, fmt.aprintf("%s%s.create_and_start_with_poly_data(%s, %s, self_cleanup = true)", prefix, pkg_id.name, d_txt, fn_txt))
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "thread_run_with_poly_data")
			return true
		}
		if (field == "create_and_start_with_data" && len(e.args) >= 2) || (field == "create_and_start" && len(e.args) >= 1) {
			is_with_data := field == "create_and_start_with_data"
			data_expr: ^ast.Expr
			name_expr: ^ast.Expr
			name_pos_idx := 5 if is_with_data else 4
			for arg, i in e.args {
				if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
					if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
						if is_with_data && fid.name == "data" {
							data_expr = fv.value
						} else if fid.name == "name" {
							name_expr = fv.value
						}
					}
				} else if is_with_data && i == 0 && data_expr == nil {
					data_expr = arg
				} else if i == name_pos_idx && name_expr == nil {
					name_expr = arg
				}
			}
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			if data_expr != nil && !is_nil_ident_expr(data_expr) && !is_rawptr_expr(r, data_expr) {
				edit_open(&r.edits, data_expr.pos.offset, "rawptr(", depth)
				edit_close(&r.edits, data_expr.end.offset, ")", depth)
				inc_rule(r.stats, "thread_data_rawptr")
			}
			if name_expr != nil {
				if is_nil_ident_expr(name_expr) {
					edit_discard_range(&r.edits, name_expr.pos.offset, name_expr.end.offset)
					edit_replace(&r.edits, name_expr.pos.offset, name_expr.end.offset, `""`, depth)
					inc_rule(r.stats, "thread_name_maybe_unwrap")
				} else {
					name_ti := infer_expr(r, name_expr)
					if name_ti.type_name == "Maybe" || strings.has_prefix(name_ti.raw_type, "Maybe(") {
						edit_open(&r.edits, name_expr.pos.offset, "((", depth)
						edit_close(&r.edits, name_expr.end.offset, `).? or_else "")`, depth)
						inc_rule(r.stats, "thread_name_maybe_unwrap")
					}
				}
			}
			return true
		}
	}

	if pkg_id.name in r.linalg_aliases {
		if field == "length" && len(e.args) == 1 {
			v_ti := infer_expr(r, e.args[0])
			elem := strings.trim_space(v_ti.elem_type)
			if v_ti.kind == .Fixed_Array && v_ti.fixed_len >= 2 && v_ti.fixed_len <= 4 && (elem == "f32" || elem == "f64") {
				visit_expr(r, e.args[0], false, false, depth + 1)
				v_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
				edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
				sb := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&sb, "(proc \"contextless\" (_v: [%d]%s) -> %s {{ return %s.sqrt(", v_ti.fixed_len, elem, elem, pkg_id.name)
				for k in 0 ..< v_ti.fixed_len {
					if k > 0 do strings.write_string(&sb, " + ")
					fmt.sbprintf(&sb, "_v[%d] * _v[%d]", k, k)
				}
				fmt.sbprintf(&sb, ") }})(%s)", v_txt)
				edit_replace(&r.edits, e.pos.offset, e.end.offset, rewriter_owned(r, strings.clone(strings.to_string(sb))), depth)
				inc_rule(r.stats, "linalg_length_array")
				return true
			}
		}
	}

	if pkg_id.name in r.math_aliases {
		if (field == "min" || field == "max") && len(e.args) >= 2 {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, e.expr.pos.offset, e.expr.end.offset, field, depth)
			inc_rule(r.stats, "math_min_max_to_builtin")
			return true
		}
		if field == "is_inf" && len(e.args) == 2 {
			visit_expr(r, e.args[0], false, false, depth + 1)
			visit_expr(r, e.args[1], false, false, depth + 1)
			x_txt := edits_apply_range(r.src, e.args[0].pos.offset, e.args[0].end.offset, &r.edits, context.temp_allocator)
			s_txt := edits_apply_range(r.src, e.args[1].pos.offset, e.args[1].end.offset, &r.edits, context.temp_allocator)
			edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
			rep: string
			if sign_val, sok := eval_simple_int(e.args[1]); sok {
				if sign_val == 0 {
					rep = rewriter_owned(r, fmt.aprintf("%s.is_inf(%s)", pkg_id.name, x_txt))
				} else if sign_val > 0 {
					rep = rewriter_owned(r, fmt.aprintf("(%s.is_inf(%s) && (%s) > 0)", pkg_id.name, x_txt, x_txt))
				} else {
					rep = rewriter_owned(r, fmt.aprintf("(%s.is_inf(%s) && (%s) < 0)", pkg_id.name, x_txt, x_txt))
				}
			} else {
				rep = rewriter_owned(r, fmt.aprintf(
					"(proc \"contextless\" (_v: f64, _s: int) -> bool {{ if !%s.is_inf(_v) do return false; if _s == 0 do return true; return _s > 0 ? _v > 0 : _v < 0 }})(f64(%s), int(%s))",
					pkg_id.name, x_txt, s_txt,
				))
			}
			edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
			inc_rule(r.stats, "math_is_inf_sign")
			return true
		}
		if mapped, ok := map_math_call(field); ok {
			for arg in e.args do visit_expr(r, arg, false, false, depth + 1)
			edit_replace(&r.edits, se.field.pos.offset, se.field.end.offset, mapped, depth)
			inc_rule(r.stats, "rewrite_math_call")
			return true
		}
	}

	return false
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
		src          = file.src,
		filename     = file.fullpath,
		opts         = opts,
		stats        = stats,
		pkg          = pkg,
		file_globals = make(map[string]Type_Info, 32),
	}
	defer rewriter_destroy(&r)

	scan_file_imports(&r, file)
	symtab_scan_file_globals(pkg, file, &r.file_globals, &r.import_pkg_dirs)
	rewrite_file_tags(&r, file)
	rewrite_package_decl(&r, file.pkg_decl)
	for decl in file.decls {
		visit_stmt(&r, decl, true, 1)
	}
	finalize_reflect_imports(&r, file)
	inject_auto_imports(&r, file)
	if r.used_odin_tokenizer {
		edit_close(&r.edits, len(file.src), ODIN_TOKENIZER_ADAPTER_SRC, 0)
	}
	if r.used_raw_slice {
		edit_close(&r.edits, len(file.src), RAW_SLICE_HELPER_SRC, 0)
	}
	if r.used_expect_value_helper && len(r.expect_value_testing_alias) > 0 {
		ta := r.expect_value_testing_alias
		helper := rewriter_owned(&r, fmt.aprintf(
			"\n@(private = \"file\")\n_odin2fm_expect_value :: proc(state: ^%s.T, actual, expected: $Value, loc := #caller_location) -> bool {{\n\treturn %s.expect_value(state, actual, expected, loc)\n}}\n",
			ta, ta,
		))
		edit_close(&r.edits, len(file.src), helper, 0)
	}
	if r.used_tracking_allocator {
		coll := r.auto_imports[.Collections].alias
		mem := r.auto_imports[.Memory].alias
		helper := rewriter_owned(&r, fmt.aprintf(
			"\n@(private = \"file\")\n_Odin2fm_Tracking_Allocator :: struct {{\n\tbacking_allocator:      Allocator,\n\tallocation_map:         %s.Map(rawptr, int),\n\tbad_free_array:         %s.Array(rawptr),\n\ttotal_allocation_count: int,\n\tbad_free_callback:      rawptr,\n\tclear_on_free_all:      bool,\n}}\n\n@(private = \"file\")\n_odin2fm_tracking_allocator_init :: proc(t: ^_Odin2fm_Tracking_Allocator, backing: Allocator) {{\n\tinternals := context.allocator.procedure != nil ? context.allocator : backing\n\tt.backing_allocator = backing\n\tt.allocation_map = %s.map_alloc_make(internals, rawptr, int, 0)\n\tt.bad_free_array = %s.array_alloc_make(internals, rawptr, 0)\n\tt.total_allocation_count = 0\n\tt.clear_on_free_all = true\n}}\n\n@(private = \"file\")\n_odin2fm_tracking_allocator_destroy :: proc(t: ^_Odin2fm_Tracking_Allocator) {{\n\t%s.map_alloc_destroy(&t.allocation_map)\n\t%s.array_alloc_destroy(&t.bad_free_array)\n}}\n\n@(private = \"file\")\n_odin2fm_tracking_allocator_proc :: proc(\n\tallocator_data: rawptr,\n\tmode:           %s.Allocator_Mode,\n\tsize:           int,\n\talignment:      int,\n\told_memory:     rawptr,\n\told_size:       int,\n) -> (data: []u8, ok: bool) {{\n\tt := (^_Odin2fm_Tracking_Allocator)(allocator_data)\n\tif t == nil || t.backing_allocator.procedure == nil do return nil, false\n\tcb := transmute(%s.Allocator_Proc)t.backing_allocator.procedure\n\tswitch mode {{\n\tcase .Allocate, .Allocate_Non_Zeroed:\n\t\tdata, ok = cb(t.backing_allocator.data, mode, size, alignment, old_memory, old_size)\n\t\tif ok && raw_data(data) != nil {{\n\t\t\tt.total_allocation_count += 1\n\t\t\t_ = %s.map_alloc_set(&t.allocation_map, rawptr(raw_data(data)), size)\n\t\t}}\n\t\treturn data, ok\n\tcase .Free:\n\t\tif old_memory != nil {{\n\t\t\tif _, found := %s.map_alloc_get(&t.allocation_map, old_memory); found {{\n\t\t\t\t_ = %s.map_alloc_delete_key(&t.allocation_map, old_memory)\n\t\t\t}} else {{\n\t\t\t\t_ = %s.array_alloc_append(&t.bad_free_array, old_memory)\n\t\t\t}}\n\t\t}}\n\t\treturn cb(t.backing_allocator.data, mode, size, alignment, old_memory, old_size)\n\tcase .Free_All:\n\t\tif t.clear_on_free_all {{ %s.map_alloc_clear(&t.allocation_map) }}\n\t\treturn cb(t.backing_allocator.data, mode, size, alignment, old_memory, old_size)\n\tcase .Resize, .Resize_Non_Zeroed:\n\t\tif old_memory != nil {{\n\t\t\tif _, found := %s.map_alloc_get(&t.allocation_map, old_memory); found {{\n\t\t\t\t_ = %s.map_alloc_delete_key(&t.allocation_map, old_memory)\n\t\t\t}} else {{\n\t\t\t\t_ = %s.array_alloc_append(&t.bad_free_array, old_memory)\n\t\t\t}}\n\t\t}}\n\t\tdata, ok = cb(t.backing_allocator.data, mode, size, alignment, old_memory, old_size)\n\t\tif ok && raw_data(data) != nil {{\n\t\t\t_ = %s.map_alloc_set(&t.allocation_map, rawptr(raw_data(data)), size)\n\t\t}}\n\t\treturn data, ok\n\tcase .Query_Features, .Query_Info:\n\t\treturn cb(t.backing_allocator.data, mode, size, alignment, old_memory, old_size)\n\t}}\n\treturn nil, false\n}}\n\n@(private = \"file\")\n_odin2fm_tracking_allocator :: proc(t: ^_Odin2fm_Tracking_Allocator) -> Allocator {{\n\treturn Allocator{{procedure = transmute(rawptr)_odin2fm_tracking_allocator_proc, data = t}}\n}}\n",
			coll, coll, coll, coll, coll, coll, mem, mem, coll, coll, coll, coll, coll, coll, coll, coll, coll,
		))
		edit_close(&r.edits, len(file.src), helper, 0)
	}
	if r.used_sync_barrier {
		sync_alias := "sync"
		for k in r.sync_aliases {
			sync_alias = k
			break
		}
		helper := rewriter_owned(&r, fmt.aprintf(
			"\n@(private = \"file\")\n_Odin2fm_Barrier :: struct {{\n\tmutex:         %s.Mutex,\n\tcond:          %s.Cond,\n\tindex:         int,\n\tgeneration_id: int,\n\tthread_count:  int,\n}}\n\n@(private = \"file\")\n_odin2fm_barrier_init :: proc(b: ^_Odin2fm_Barrier, thread_count: int) {{\n\tb.index = 0\n\tb.generation_id = 0\n\tb.thread_count = thread_count\n}}\n\n@(private = \"file\")\n_odin2fm_barrier_wait :: proc(b: ^_Odin2fm_Barrier) -> bool {{\n\t%s.mutex_lock(&b.mutex)\n\tdefer %s.mutex_unlock(&b.mutex)\n\tlocal_gen := b.generation_id\n\tb.index += 1\n\tif b.index < b.thread_count {{\n\t\tfor local_gen == b.generation_id {{\n\t\t\t%s.cond_wait(&b.cond, &b.mutex)\n\t\t}}\n\t\treturn false\n\t}}\n\tb.index = 0\n\tb.generation_id += 1\n\t%s.cond_broadcast(&b.cond)\n\treturn true\n}}\n",
			sync_alias, sync_alias, sync_alias, sync_alias, sync_alias, sync_alias,
		))
		edit_close(&r.edits, len(file.src), helper, 0)
	}
	if r.used_libc_system {
		helper := rewriter_owned(&r, strings.clone(
			"\n_odin2fm_libc :: #foreign \"system:c\"\n@(private = \"file\")\n#foreign _odin2fm_libc {\n\t@(link_name = \"system\")\n\t_odin2fm_c_system :: proc \"c\" (cmd: cstring) -> i32 ---\n}\n",
		))
		edit_close(&r.edits, len(file.src), helper, 0)
	}
	if r.used_default_rng {
		rand_alias := "rand"
		for k in r.rand_aliases {
			rand_alias = k
			break
		}
		helper := rewriter_owned(&r, fmt.aprintf("\n@(private = \"file\") _odin2fm_default_rng: %s.Generator\n", rand_alias))
		edit_close(&r.edits, len(file.src), helper, 0)
	}
	for hdecl in r.hoisted_const_decls {
		edit_close(&r.edits, len(file.src), hdecl, 0)
	}

	return edits_apply(file.src, &r.edits, allocator)
}

@(private = "file")
try_rewrite_using_struct_comp_lit :: proc(r: ^Rewriter, e: ^ast.Comp_Lit, eff_ti: Type_Info, depth: int) -> bool {
	if e == nil || len(e.elems) == 0 || len(eff_ti.type_name) == 0 do return false
	si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, eff_ti.type_name, eff_ti.pkg_dir)
	if !sok || si == nil || len(si.using_fields) == 0 do return false

	Elem_Target :: struct {
		fv:       ^ast.Field_Value,
		fid:      ^ast.Ident,
		uf_idx:   int,
		field_ti: Type_Info,
	}
	targets := make([dynamic]Elem_Target, 0, len(e.elems), context.temp_allocator)
	direct_names := make(map[string]bool, len(e.elems), context.temp_allocator)
	any_promoted := false
	for elem in e.elems {
		fv, is_fv := elem.derived_expr.(^ast.Field_Value)
		if !is_fv || fv.field == nil || fv.value == nil do return false
		fid, is_fid := fv.field.derived_expr.(^ast.Ident)
		if !is_fid do return false
		if fti, is_direct := si.fields[fid.name]; is_direct {
			direct_names[fid.name] = true
			append(&targets, Elem_Target{fv = fv, fid = fid, uf_idx = -1, field_ti = fti})
			continue
		}
		found_uf := -1
		found_fti := Type_Info{}
		for uf, ufi in si.using_fields {
			uf_pkg := uf.pkg_dir if len(uf.pkg_dir) > 0 else eff_ti.pkg_dir
			if fti, fok := symtab_lookup_struct_field(r.pkg, uf.type_name, fid.name, uf_pkg, 0, &r.scopes); fok {
				found_uf = ufi
				found_fti = fti
				break
			}
		}
		if found_uf < 0 do return false
		any_promoted = true
		append(&targets, Elem_Target{fv = fv, fid = fid, uf_idx = found_uf, field_ti = found_fti})
	}
	if !any_promoted do return false

	for t in targets {
		if t.uf_idx >= 0 && si.using_fields[t.uf_idx].field_name in direct_names {
			return false
		}
	}

	saved_elem := r.enclosing_comp_elem_ti
	defer r.enclosing_comp_elem_ti = saved_elem
	for t in targets {
		saved_nv := r.in_non_value_ident
		r.in_non_value_ident = true
		visit_expr(r, t.fv.field, false, false, depth + 2)
		r.in_non_value_ident = saved_nv
		r.enclosing_comp_elem_ti = t.field_ti
		visit_expr(r, t.fv.value, false, false, depth + 2)
		if (t.field_ti.type_name == "cstring" || t.field_ti.raw_type == "cstring") && is_string_const_expr(r, t.fv.value) {
			edit_open(&r.edits, t.fv.value.pos.offset, "cstring(raw_data(", depth + 3)
			edit_close(&r.edits, t.fv.value.end.offset, "))", depth + 3)
			inc_rule(r.stats, "cstring_const_field_cast")
		}
	}

	b := strings.builder_make(context.temp_allocator)
	wrote := false
	for t in targets {
		if t.uf_idx >= 0 do continue
		if wrote do strings.write_string(&b, ", ")
		ftxt := strings.trim_space(edits_apply_range(r.src, t.fid.pos.offset, t.fid.end.offset, &r.edits, context.temp_allocator))
		vtxt := strings.trim_space(edits_apply_range(r.src, t.fv.value.pos.offset, t.fv.value.end.offset, &r.edits, context.temp_allocator))
		fmt.sbprintf(&b, "%s = %s", ftxt, vtxt)
		wrote = true
	}
	for uf, ufi in si.using_fields {
		uf_wrote := false
		for t in targets {
			if t.uf_idx != ufi do continue
			if !uf_wrote {
				if wrote do strings.write_string(&b, ", ")
				fmt.sbprintf(&b, "%s = {{", uf.field_name)
				uf_wrote = true
				wrote = true
			} else {
				strings.write_string(&b, ", ")
			}
			ftxt := strings.trim_space(edits_apply_range(r.src, t.fid.pos.offset, t.fid.end.offset, &r.edits, context.temp_allocator))
			vtxt := strings.trim_space(edits_apply_range(r.src, t.fv.value.pos.offset, t.fv.value.end.offset, &r.edits, context.temp_allocator))
			fmt.sbprintf(&b, "%s = %s", ftxt, vtxt)
		}
		if uf_wrote {
			strings.write_byte(&b, '}')
		}
	}

	lo := e.open.offset + 1
	hi := e.close.offset
	if lo >= 0 && hi >= lo && hi <= len(r.src) {
		edit_discard_range(&r.edits, lo, hi)
		rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
		edit_replace(&r.edits, lo, hi, rep, depth + 1)
		inc_rule(r.stats, "using_struct_comp_lit_group")
		return true
	}
	return false
}

@(private = "file")
is_scalar_int_type_name :: proc(name: string) -> bool {
	switch name {
	case "int", "uint", "uintptr", "i8", "i16", "i32", "i64", "i128", "u8", "u16", "u32", "u64", "u128", "byte", "rune":
		return true
	}
	return false
}

@(private = "file")
exact_sci_float_to_int_lit :: proc(expr: ^ast.Expr) -> (out: string, ok: bool) {
	u := unwrap_parens(expr)
	if u == nil do return "", false
	bl, is_bl := u.derived_expr.(^ast.Basic_Lit)
	if !is_bl || bl.tok.kind != .Float do return "", false
	txt := bl.tok.text
	e_idx := strings.index_any(txt, "eE")
	if e_idx <= 0 || e_idx + 1 >= len(txt) do return "", false
	mant := txt[:e_idx]
	exp_s := txt[e_idx + 1:]
	if strings.has_prefix(exp_s, "+") do exp_s = exp_s[1:]
	if len(exp_s) == 0 || exp_s[0] == '-' do return "", false
	exp := 0
	for i := 0; i < len(exp_s); i += 1 {
		c := exp_s[i]
		if c < '0' || c > '9' do return "", false
		exp = exp * 10 + int(c - '0')
		if exp > 18 do return "", false
	}

	// Reject decimal points unless all fractional digits fit into `exp`.
	dot_idx := strings.index_byte(mant, '.')
	digits := strings.builder_make(context.temp_allocator)
	frac_digits := 0
	for i := 0; i < len(mant); i += 1 {
		c := mant[i]
		if c == '_' do continue
		if c == '.' do continue
		if c < '0' || c > '9' do return "", false
		strings.write_byte(&digits, c)
		if dot_idx >= 0 && i > dot_idx do frac_digits += 1
	}
	if digits.buf == nil || len(digits.buf) == 0 do return "", false
	zeros := exp - frac_digits
	if zeros < 0 do return "", false
	for _ in 0..<zeros {
		strings.write_byte(&digits, '0')
	}
	return strings.clone(strings.to_string(digits)), true
}

@(private = "file")
stmt_contains_proc_lit :: proc(stmt: ^ast.Stmt) -> bool {
	if stmt == nil do return false
	#partial switch s in stmt.derived_stmt {
	case ^ast.Block_Stmt:
		for st in s.stmts {
			if stmt_contains_proc_lit(st) do return true
		}
	case ^ast.Value_Decl:
		for v in s.values {
			if expr_contains_proc_lit(v) do return true
		}
	case ^ast.Assign_Stmt:
		for v in s.rhs {
			if expr_contains_proc_lit(v) do return true
		}
	case ^ast.Expr_Stmt:
		return expr_contains_proc_lit(s.expr)
	case ^ast.Defer_Stmt:
		return stmt_contains_proc_lit(s.stmt)
	case ^ast.If_Stmt:
		return stmt_contains_proc_lit(s.init) || expr_contains_proc_lit(s.cond) || stmt_contains_proc_lit(s.body) || stmt_contains_proc_lit(s.else_stmt)
	case ^ast.For_Stmt:
		return stmt_contains_proc_lit(s.init) || expr_contains_proc_lit(s.cond) || stmt_contains_proc_lit(s.post) || stmt_contains_proc_lit(s.body)
	case ^ast.Range_Stmt:
		return expr_contains_proc_lit(s.expr) || stmt_contains_proc_lit(s.body)
	case ^ast.Switch_Stmt:
		return stmt_contains_proc_lit(s.init) || expr_contains_proc_lit(s.cond) || stmt_contains_proc_lit(s.body)
	case ^ast.Type_Switch_Stmt:
		return stmt_contains_proc_lit(s.tag) || stmt_contains_proc_lit(s.body)
	case ^ast.Case_Clause:
		for st in s.body {
			if stmt_contains_proc_lit(st) do return true
		}
	case ^ast.When_Stmt:
		return stmt_contains_proc_lit(s.body) || stmt_contains_proc_lit(s.else_stmt)
	}
	return false
}

@(private = "file")
expr_contains_proc_lit :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Proc_Lit:
		return true
	case ^ast.Paren_Expr:
		return expr_contains_proc_lit(e.expr)
	case ^ast.Call_Expr:
		if expr_contains_proc_lit(e.expr) do return true
		for a in e.args {
			if expr_contains_proc_lit(a) do return true
		}
	case ^ast.Comp_Lit:
		for el in e.elems {
			if expr_contains_proc_lit(el) do return true
		}
	case ^ast.Field_Value:
		return expr_contains_proc_lit(e.value)
	case ^ast.Binary_Expr:
		return expr_contains_proc_lit(e.left) || expr_contains_proc_lit(e.right)
	case ^ast.Unary_Expr:
		return expr_contains_proc_lit(e.expr)
	}
	return false
}

@(private = "file")
comp_lit_is_hoistable :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return true
	#partial switch e in expr.derived_expr {
	case ^ast.Basic_Lit, ^ast.Implicit_Selector_Expr:
		return true
	case ^ast.Ident:
		if scope_has_local(&r.scopes, e.name) do return false
		if _, has_st := scope_lookup_struct(&r.scopes, e.name); has_st do return false
		if _, has_ta := scope_lookup_type_alias(&r.scopes, e.name); has_ta do return false
		return true
	case ^ast.Paren_Expr:
		return comp_lit_is_hoistable(r, e.expr)
	case ^ast.Unary_Expr:
		return comp_lit_is_hoistable(r, e.expr)
	case ^ast.Binary_Expr:
		return comp_lit_is_hoistable(r, e.left) && comp_lit_is_hoistable(r, e.right)
	case ^ast.Selector_Expr:
		return comp_lit_is_hoistable(r, e.expr)
	case ^ast.Array_Type:
		return comp_lit_is_hoistable(r, e.len) && comp_lit_is_hoistable(r, e.elem)
	case ^ast.Comp_Lit:
		if !comp_lit_is_hoistable(r, e.type) do return false
		for el in e.elems {
			if !comp_lit_is_hoistable(r, el) do return false
		}
		return true
	case ^ast.Field_Value:
		return comp_lit_is_hoistable(r, e.value)
	case ^ast.Type_Cast:
		return comp_lit_is_hoistable(r, e.type) && comp_lit_is_hoistable(r, e.expr)
	case ^ast.Call_Expr:
		if !comp_lit_is_hoistable(r, e.expr) do return false
		for a in e.args {
			if !comp_lit_is_hoistable(r, a) do return false
		}
		return true
	}
	return false
}

@(private = "file")
cond_uses_dynamic_arena_unused_blocks :: proc(r: ^Rewriter, expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Paren_Expr:
		return cond_uses_dynamic_arena_unused_blocks(r, e.expr)
	case ^ast.Unary_Expr:
		return cond_uses_dynamic_arena_unused_blocks(r, e.expr)
	case ^ast.Binary_Expr:
		return cond_uses_dynamic_arena_unused_blocks(r, e.left) || cond_uses_dynamic_arena_unused_blocks(r, e.right)
	case ^ast.Call_Expr:
		for arg in e.args {
			if cond_uses_dynamic_arena_unused_blocks(r, arg) do return true
		}
	case ^ast.Selector_Expr:
		if e.field != nil && e.field.name == "unused_blocks" {
			ti := infer_expr(r, e.expr)
			if ti.pkg_dir == BUILTIN_MEM_PKG && ti.type_name == "Dynamic_Arena" {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_any_comp_lit :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	if u == nil do return false
	if cl, is_cl := u.derived_expr.(^ast.Comp_Lit); is_cl && cl.type != nil {
		if id, is_id := cl.type.derived_expr.(^ast.Ident); is_id && id.name == "any" {
			return true
		}
	}
	return false
}

@(private = "file")
is_type_expr_for_type_info_of :: proc(r: ^Rewriter, arg: ^ast.Expr) -> bool {
	if arg == nil do return false
	u := unwrap_parens(arg)
	if u == nil do return false
	#partial switch e in u.derived_expr {
	case ^ast.Array_Type, ^ast.Dynamic_Array_Type, ^ast.Map_Type, ^ast.Pointer_Type,
	     ^ast.Multi_Pointer_Type, ^ast.Struct_Type, ^ast.Union_Type, ^ast.Enum_Type,
	     ^ast.Bit_Set_Type, ^ast.Proc_Type, ^ast.Poly_Type, ^ast.Distinct_Type,
	     ^ast.Typeid_Type, ^ast.Matrix_Type:
		return true
	case ^ast.Ident:
		if is_primitive_type_name(e.name) || e.name == "typeid" || e.name == "any" {
			return true
		}
		// Local variables/parameters (e.g. `id: typeid`, `t` in `for t in [2]typeid`) are runtime values.
		if scope_has_local(&r.scopes, e.name) {
			return false
		}
		if _, ok := scope_lookup_struct(&r.scopes, e.name); ok do return true
		if _, ok := scope_lookup_type_alias(&r.scopes, e.name); ok do return true
		if _, ok := scope_lookup_bit_field(&r.scopes, e.name); ok do return true
		if r.pkg != nil {
			if e.name in r.pkg.structs || e.name in r.pkg.enums || e.name in r.pkg.type_aliases || e.name in r.pkg.bit_fields {
				return true
			}
			if e.name in r.pkg.globals {
				return false
			}
		}
		if e.name in r.file_globals {
			return false
		}
		// Polymorphic type parameter (e.g. `$T`, `$E`) is not bound as a runtime local variable.
		return true
	case ^ast.Selector_Expr:
		if e.field == nil do return false
		if pkg_id, is_pkg := e.expr.derived_expr.(^ast.Ident); is_pkg && !scope_has_local(&r.scopes, pkg_id.name) {
			if target_dir, has_dir := r.import_pkg_dirs[pkg_id.name]; has_dir {
				if r.pkg != nil && r.pkg.project != nil {
					if epkg, has_epkg := r.pkg.project.packages_by_dir[target_dir]; has_epkg && epkg != nil {
						if e.field.name in epkg.globals {
							return false
						}
					}
				}
				return true
			}
		}
		return false
	case ^ast.Call_Expr:
		if id, is_id := e.expr.derived_expr.(^ast.Ident); is_id {
			if id.name == "Maybe" do return true
			if r.pkg != nil && (id.name in r.pkg.structs || id.name in r.pkg.type_aliases) do return true
		}
		return false
	}
	return false
}

@(private = "file")
rewrite_mem_alloc_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	size_expr: ^ast.Expr
	align_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "size":      size_expr = fv.value
				case "alignment": align_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if size_expr == nil {
			size_expr = arg
		} else if align_expr == nil {
			align_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if size_expr == nil do return false

	visit_expr(r, size_expr, false, false, depth + 1)
	if align_expr != nil do visit_expr(r, align_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	size_txt := edits_apply_range(r.src, size_expr.pos.offset, size_expr.end.offset, &r.edits, context.temp_allocator)
	align_txt := "8"
	if align_expr != nil {
		align_txt = edits_apply_range(r.src, align_expr.pos.offset, align_expr.end.offset, &r.edits, context.temp_allocator)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_a: Allocator, _sz: int, _al: int) -> (rawptr, %s.Allocator_Error) {{ _b, _e := %s.allocator_allocate_bytes_err(_a, _sz, _al); return raw_data(_b), _e }})(%s, %s, %s)",
		pkg_alias, pkg_alias, alloc_txt, size_txt, align_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "mem_alloc_to_allocator_bytes")
	return true
}

@(private = "file")
rewrite_mem_resize_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	ptr_expr: ^ast.Expr
	old_expr: ^ast.Expr
	new_expr: ^ast.Expr
	align_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "ptr":       ptr_expr = fv.value
				case "old_size":  old_expr = fv.value
				case "new_size":  new_expr = fv.value
				case "alignment": align_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if ptr_expr == nil {
			ptr_expr = arg
		} else if old_expr == nil {
			old_expr = arg
		} else if new_expr == nil {
			new_expr = arg
		} else if align_expr == nil {
			align_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if ptr_expr == nil || old_expr == nil || new_expr == nil do return false

	visit_expr(r, ptr_expr, false, false, depth + 1)
	visit_expr(r, old_expr, false, false, depth + 1)
	visit_expr(r, new_expr, false, false, depth + 1)
	if align_expr != nil do visit_expr(r, align_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	ptr_txt := edits_apply_range(r.src, ptr_expr.pos.offset, ptr_expr.end.offset, &r.edits, context.temp_allocator)
	old_txt := edits_apply_range(r.src, old_expr.pos.offset, old_expr.end.offset, &r.edits, context.temp_allocator)
	new_txt := edits_apply_range(r.src, new_expr.pos.offset, new_expr.end.offset, &r.edits, context.temp_allocator)
	align_txt := "8"
	if align_expr != nil {
		align_txt = edits_apply_range(r.src, align_expr.pos.offset, align_expr.end.offset, &r.edits, context.temp_allocator)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}

	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_a: Allocator, _p: rawptr, _old: int, _new: int, _al: int) -> (rawptr, %s.Allocator_Error) {{ _b, _ok := %s.allocator_resize_bytes(_a, ([^]u8)(_p)[:_old], _new, _al); if !_ok do return nil, .Out_Of_Memory; return raw_data(_b), .None }})(%s, %s, %s, %s, %s)",
		pkg_alias, pkg_alias, alloc_txt, ptr_txt, old_txt, new_txt, align_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "mem_resize_to_allocator_bytes")
	return true
}

@(private = "file")
RAW_SLICE_HELPER_SRC :: `

@(private = "file")
_Raw_Slice :: struct {
	data: rawptr,
	len:  int,
}
`

@(private = "file")
ODIN_TOKENIZER_ADAPTER_SRC :: `

@(private = "file")
_Odin_Tok_Pos :: struct {
	file:   string,
	offset: int,
	line:   int,
	column: int,
}

@(private = "file")
_Odin_Token_Kind :: enum {
	Invalid,
	EOF,
	Comment,
	Ident,
	Integer,
	Float,
	Imag,
	Rune,
	String,
	Open_Paren,
	Close_Paren,
	Open_Brace,
	Close_Brace,
	Open_Bracket,
	Close_Bracket,
	Comma,
	Period,
	Semicolon,
	Colon,
	Question,
	Pointer,
	At,
	Hash,
	Not,
	Cmp_Eq,
	Not_Eq,
	Lt,
	Lt_Eq,
	Gt,
	Gt_Eq,
	Eq,
	If,
	Else,
	For,
	Switch,
	Case,
	Do,
	Return,
	Defer,
	Break,
	Continue,
	Proc,
	Struct,
	Enum,
	Union,
	Package,
	Import,
	In,
	Not_In,
	When,
	Using,
	Other,
}

@(private = "file")
_Odin_Token :: struct {
	kind: _Odin_Token_Kind,
	text: string,
	pos:  _Odin_Tok_Pos,
}

@(private = "file")
_Odin_Tokenizer :: struct {
	src:         string,
	path:        string,
	offset:      int,
	line:        int,
	line_offset: int,
}

@(private = "file")
_odin_tok_init :: proc(t: ^_Odin_Tokenizer, src: string, path: string = "") {
	t.src = src
	t.path = path
	t.offset = 0
	t.line = 1
	t.line_offset = 0
}

@(private = "file")
_odin_tok_is_ident_start :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 0x80
}

@(private = "file")
_odin_tok_is_ident_cont :: proc(c: u8) -> bool {
	return _odin_tok_is_ident_start(c) || (c >= '0' && c <= '9')
}

@(private = "file")
_odin_tok_scan :: proc(t: ^_Odin_Tokenizer) -> _Odin_Token {
	n := len(t.src)
	for t.offset < n {
		c := t.src[t.offset]
		if c == ' ' || c == '\t' || c == '\r' {
			t.offset += 1
		} else if c == '\n' {
			t.offset += 1
			t.line += 1
			t.line_offset = t.offset
		} else {
			break
		}
	}
	pos := _Odin_Tok_Pos{file = t.path, offset = t.offset, line = t.line, column = t.offset - t.line_offset + 1}
	if t.offset >= n do return _Odin_Token{kind = .EOF, text = "", pos = pos}
	start := t.offset
	ch := t.src[t.offset]
	if ch == '/' && t.offset + 1 < n {
		nxt := t.src[t.offset + 1]
		if nxt == '/' {
			t.offset += 2
			for t.offset < n && t.src[t.offset] != '\n' {
				t.offset += 1
			}
			return _Odin_Token{kind = .Comment, text = t.src[start:t.offset], pos = pos}
		}
		if nxt == '*' {
			t.offset += 2
			depth := 1
			for t.offset < n && depth > 0 {
				if t.src[t.offset] == '\n' {
					t.offset += 1
					t.line += 1
					t.line_offset = t.offset
				} else if t.src[t.offset] == '/' && t.offset + 1 < n && t.src[t.offset + 1] == '*' {
					depth += 1
					t.offset += 2
				} else if t.src[t.offset] == '*' && t.offset + 1 < n && t.src[t.offset + 1] == '/' {
					depth -= 1
					t.offset += 2
				} else {
					t.offset += 1
				}
			}
			return _Odin_Token{kind = .Comment, text = t.src[start:t.offset], pos = pos}
		}
	}
	if ch == '"' {
		t.offset += 1
		for t.offset < n {
			c := t.src[t.offset]
			if c == '\\' && t.offset + 1 < n {
				t.offset += 2
				continue
			}
			t.offset += 1
			if c == '"' do break
			if c == '\n' {
				t.line += 1
				t.line_offset = t.offset
			}
		}
		return _Odin_Token{kind = .String, text = t.src[start:t.offset], pos = pos}
	}
	if ch == 0x60 {
		t.offset += 1
		for t.offset < n {
			c := t.src[t.offset]
			t.offset += 1
			if c == 0x60 do break
			if c == '\n' {
				t.line += 1
				t.line_offset = t.offset
			}
		}
		return _Odin_Token{kind = .String, text = t.src[start:t.offset], pos = pos}
	}
	if ch == '\'' {
		t.offset += 1
		for t.offset < n {
			c := t.src[t.offset]
			if c == '\\' && t.offset + 1 < n {
				t.offset += 2
				continue
			}
			t.offset += 1
			if c == '\'' do break
		}
		return _Odin_Token{kind = .Rune, text = t.src[start:t.offset], pos = pos}
	}
	if _odin_tok_is_ident_start(ch) {
		t.offset += 1
		for t.offset < n && _odin_tok_is_ident_cont(t.src[t.offset]) {
			t.offset += 1
		}
		word := t.src[start:t.offset]
		kind: _Odin_Token_Kind = .Ident
		switch word {
		case "if":       kind = .If
		case "else":     kind = .Else
		case "for":      kind = .For
		case "switch":   kind = .Switch
		case "case":     kind = .Case
		case "do":       kind = .Do
		case "return":   kind = .Return
		case "defer":    kind = .Defer
		case "break":    kind = .Break
		case "continue": kind = .Continue
		case "proc":     kind = .Proc
		case "struct":   kind = .Struct
		case "enum":     kind = .Enum
		case "union":    kind = .Union
		case "package":  kind = .Package
		case "import":   kind = .Import
		case "in":       kind = .In
		case "not_in":   kind = .Not_In
		case "when":     kind = .When
		case "using":    kind = .Using
		}
		return _Odin_Token{kind = kind, text = word, pos = pos}
	}
	if ch >= '0' && ch <= '9' {
		is_float := false
		t.offset += 1
		for t.offset < n {
			c := t.src[t.offset]
			if c == '.' && t.offset + 1 < n && t.src[t.offset + 1] != '.' {
				is_float = true
				t.offset += 1
			} else if _odin_tok_is_ident_cont(c) {
				t.offset += 1
			} else {
				break
			}
		}
		return _Odin_Token{kind = .Float if is_float else .Integer, text = t.src[start:t.offset], pos = pos}
	}
	t.offset += 1
	if t.offset < n && t.src[t.offset] == '=' {
		switch ch {
		case '=':
			t.offset += 1
			return _Odin_Token{kind = .Cmp_Eq, text = t.src[start:t.offset], pos = pos}
		case '!':
			t.offset += 1
			return _Odin_Token{kind = .Not_Eq, text = t.src[start:t.offset], pos = pos}
		case '<':
			t.offset += 1
			return _Odin_Token{kind = .Lt_Eq, text = t.src[start:t.offset], pos = pos}
		case '>':
			t.offset += 1
			return _Odin_Token{kind = .Gt_Eq, text = t.src[start:t.offset], pos = pos}
		}
	}
	kind: _Odin_Token_Kind = .Other
	switch ch {
	case '(': kind = .Open_Paren
	case ')': kind = .Close_Paren
	case '{': kind = .Open_Brace
	case '}': kind = .Close_Brace
	case '[': kind = .Open_Bracket
	case ']': kind = .Close_Bracket
	case ',': kind = .Comma
	case '.': kind = .Period
	case ';': kind = .Semicolon
	case ':': kind = .Colon
	case '?': kind = .Question
	case '^': kind = .Pointer
	case '@': kind = .At
	case '#': kind = .Hash
	case '!': kind = .Not
	case '=': kind = .Eq
	case '<': kind = .Lt
	case '>': kind = .Gt
	}
	return _Odin_Token{kind = kind, text = t.src[start:t.offset], pos = pos}
}
`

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

	file_masks := make([]OS_Mask, len(inputs))
	defer delete(file_masks)
	has_multi_os := false
	first_mask: OS_Mask
	first_mask_set := false
	for inp, i in inputs {
		if !parsed_ok[i] do continue
		m := file_os_mask(inp.filename, inp.src)
		file_masks[i] = m
		if !first_mask_set {
			first_mask = m
			first_mask_set = true
		} else if m != first_mask {
			has_multi_os = true
		}
	}

	pkg_dir := ""
	if len(inputs) > 0 && len(inputs[0].filename) > 0 {
		pkg_dir = filepath.dir(inputs[0].filename)
	}

	if !has_multi_os {
		pkg: Package_Symtab
		symtab_init(&pkg)
		defer symtab_destroy(&pkg)
		if opts != nil {
			pkg.project = opts.project
		}
		pkg.pkg_dir = pkg_dir
		symtab_build(&pkg, file_ptrs[:], opts)

		for inp, i in inputs {
			if !parsed_ok[i] {
				outputs[i] = strings.clone(inp.src, allocator)
				continue
			}
			outputs[i] = translate_parsed_file(&files[i], &pkg, opts, stats, allocator)
		}
	} else {
		// Build one Package_Symtab per distinct OS_Mask so mutually-exclusive platform files
		// (e.g. `watch_linux.odin` vs `watch_windows.odin`) never clobber each other's structs/types.
		symtabs_by_mask := make(map[OS_Mask]^Package_Symtab, 4)
		defer {
			for _, spkg in symtabs_by_mask {
				symtab_destroy(spkg)
				free(spkg)
			}
			delete(symtabs_by_mask)
		}

		compat_files := make([dynamic]^ast.File, 0, len(inputs))
		defer delete(compat_files)
		compat_masks := make([dynamic]OS_Mask, 0, len(inputs))
		defer delete(compat_masks)

		for inp, i in inputs {
			if !parsed_ok[i] {
				outputs[i] = strings.clone(inp.src, allocator)
				continue
			}
			m := file_masks[i]
			spkg, cached := symtabs_by_mask[m]
			if !cached {
				clear(&compat_files)
				clear(&compat_masks)
				for j in 0..<len(inputs) {
					if !parsed_ok[j] do continue
					if (file_masks[j] & m) != {} {
						append(&compat_files, &files[j])
						append(&compat_masks, file_masks[j])
					}
				}
				// Order more-general files first so platform-specific definitions win when compatible.
				for a := 1; a < len(compat_files); a += 1 {
					kf := compat_files[a]
					km := compat_masks[a]
					kp := os_mask_popcount(km)
					b := a - 1
					for b >= 0 && os_mask_popcount(compat_masks[b]) < kp {
						compat_files[b + 1] = compat_files[b]
						compat_masks[b + 1] = compat_masks[b]
						b -= 1
					}
					compat_files[b + 1] = kf
					compat_masks[b + 1] = km
				}
				spkg = new(Package_Symtab)
				symtab_init(spkg)
				if opts != nil {
					spkg.project = opts.project
				}
				spkg.pkg_dir = pkg_dir
				symtab_build(spkg, compat_files[:], opts)
				symtabs_by_mask[m] = spkg
			}
			outputs[i] = translate_parsed_file(&files[i], spkg, opts, stats, allocator)
		}
	}

	return outputs, all_ok
}

@(private = "file")
is_bool_expr :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	#partial switch e in u.derived_expr {
	case ^ast.Binary_Expr:
		#partial switch e.op.kind {
		case .Cmp_Eq, .Not_Eq, .Lt, .Gt, .Lt_Eq, .Gt_Eq, .Cmp_And, .Cmp_Or, .In, .Not_In:
			return true
		}
	case ^ast.Unary_Expr:
		if e.op.kind == .Not do return true
	}
	return false
}

@(private = "file")
match_io_error_to_os_error :: proc(r: ^Rewriter, expr: ^ast.Expr) -> (os_variant: string, ok: bool) {
	if expr == nil do return "", false
	se, is_se := unwrap_parens(expr).derived_expr.(^ast.Selector_Expr)
	if !is_se || se.field == nil do return "", false
	inner_se, is_ise := unwrap_parens(se.expr).derived_expr.(^ast.Selector_Expr)
	if !is_ise || inner_se.field == nil || inner_se.field.name != "Error" do return "", false
	pkg_id, is_pkg := inner_se.expr.derived_expr.(^ast.Ident)
	if !is_pkg || !(pkg_id.name in r.io_aliases) || scope_has_local(&r.scopes, pkg_id.name) do return "", false
	switch se.field.name {
	case "None":
		return "None", true
	case "Permission_Denied":
		return "Permission_Denied", true
	case "EOF", "Unexpected_EOF":
		return "EOF", true
	case "Unsupported":
		return "Unsupported", true
	case "Short_Write", "Short_Buffer", "Empty", "No_Progress", "Invalid_Write", "Buffer_Full", "Unknown":
		return "IO_Error", true
	case "Invalid_Whence", "Invalid_Offset", "Invalid_Unread", "Negative_Read", "Negative_Write", "Negative_Count":
		return "Invalid_Argument", true
	}
	return "", false
}

@(private = "file")
rewrite_os_file_type_case_list :: proc(r: ^Rewriter, cc: ^ast.Case_Clause, depth: int) {
	if cc == nil || len(cc.list) == 0 do return
	map_variant :: proc(name: string) -> (mapped: string, changed: bool) {
		switch name {
		case "Undetermined", "Named_Pipe", "Socket", "Block_Device", "Character_Device":
			return "Other", true
		}
		return name, false
	}
	extract_variant :: proc(expr: ^ast.Expr) -> (name: string, ok: bool) {
		u := unwrap_parens(expr)
		if isel, is_i := u.derived_expr.(^ast.Implicit_Selector_Expr); is_i && isel.field != nil {
			return isel.field.name, true
		}
		if se, is_s := u.derived_expr.(^ast.Selector_Expr); is_s && se.field != nil {
			return se.field.name, true
		}
		return "", false
	}
	any_changed := false
	for item in cc.list {
		if vname, vok := extract_variant(item); vok {
			if _, ch := map_variant(vname); ch {
				any_changed = true
				break
			}
		}
	}
	if !any_changed {
		for item in cc.list {
			visit_expr(r, item, false, false, depth)
		}
		return
	}
	for item in cc.list {
		visit_expr(r, item, false, false, depth + 1)
	}
	seen := make(map[string]bool, len(cc.list), context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	emitted := 0
	for item in cc.list {
		vname, vok := extract_variant(item)
		out_txt := ""
		key := ""
		if vok {
			mapped, ch := map_variant(vname)
			key = mapped
			if ch {
				out_txt = fmt.tprintf(".%s", mapped)
			} else {
				out_txt = edits_apply_range(r.src, item.pos.offset, item.end.offset, &r.edits, context.temp_allocator)
			}
		} else {
			out_txt = edits_apply_range(r.src, item.pos.offset, item.end.offset, &r.edits, context.temp_allocator)
			key = out_txt
		}
		if key in seen do continue
		seen[key] = true
		if emitted > 0 do strings.write_string(&b, ", ")
		strings.write_string(&b, out_txt)
		emitted += 1
	}
	lo := cc.list[0].pos.offset
	hi := cc.list[len(cc.list) - 1].end.offset
	edit_discard_range(&r.edits, lo, hi)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, lo, hi, rep, depth)
	inc_rule(r.stats, "os_file_type_case_variant")
}

@(private = "file")
has_implicit_dot_in_expr :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	#partial switch e in expr.derived_expr {
	case ^ast.Implicit_Selector_Expr:
		return true
	case ^ast.Paren_Expr:
		return has_implicit_dot_in_expr(e.expr)
	case ^ast.Ternary_If_Expr:
		return has_implicit_dot_in_expr(e.x) || has_implicit_dot_in_expr(e.y)
	case ^ast.Ternary_When_Expr:
		return has_implicit_dot_in_expr(e.x) || has_implicit_dot_in_expr(e.y)
	}
	return false
}

@(private = "file")
qualify_enum_dot_shorthands :: proc(r: ^Rewriter, expr: ^ast.Expr, enum_type: string, depth: int) {
	if expr == nil do return
	#partial switch e in expr.derived_expr {
	case ^ast.Implicit_Selector_Expr:
		edit_open(&r.edits, e.pos.offset, rewriter_owned(r, strings.clone(enum_type)), depth)
		inc_rule(r.stats, "qualify_atomic_enum_dot")
	case ^ast.Paren_Expr:
		qualify_enum_dot_shorthands(r, e.expr, enum_type, depth)
	case ^ast.Ternary_If_Expr:
		qualify_enum_dot_shorthands(r, e.x, enum_type, depth)
		qualify_enum_dot_shorthands(r, e.y, enum_type, depth)
	case ^ast.Ternary_When_Expr:
		qualify_enum_dot_shorthands(r, e.x, enum_type, depth)
		qualify_enum_dot_shorthands(r, e.y, enum_type, depth)
	}
}

@(private = "file")
rewrite_slice_map_keys_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	map_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "m":         map_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if map_expr == nil && len(pos_args) >= 1 do map_expr = pos_args[0]
	if alloc_expr == nil && len(pos_args) >= 2 do alloc_expr = pos_args[1]
	if map_expr == nil do return false

	map_ti := infer_expr(r, map_expr)
	if map_ti.kind != .Map do return false
	key_str := strings.trim_space(map_ti.key_type)
	val_str := strings.trim_space(map_ti.val_type)
	if len(key_str) == 0 || len(val_str) == 0 do return false
	if strings.contains(key_str, "[dynamic]") || strings.contains(key_str, "map[") do return false
	if strings.contains(val_str, "[dynamic]") || strings.contains(val_str, "map[") do return false

	visit_expr(r, map_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
	m_txt := edits_apply_range(r.src, map_expr.pos.offset, map_expr.end.offset, &r.edits, context.temp_allocator)
	if map_ti.is_ptr {
		m_txt = fmt.tprintf("(%s)^", m_txt)
	}
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	coll := use_auto_import(r, .Collections)
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_m: %s.Map(%s, %s), _a: Allocator) -> ([]%s, %s.Allocator_Error) {{ _out := %s.array_alloc_make(_a, %s, _m.count); for _e in _m.entries {{ if _e.state == .Occupied do %s.array_alloc_append(&_out, _e.key) }}; return %s.array_alloc_slice(&_out), .None }})(%s, %s)",
		coll, key_str, val_str, key_str, mem, coll, key_str, coll, coll, m_txt, alloc_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "slice_map_keys")
	return true
}

@(private = "file")
rewrite_slice_concatenate_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, depth: int) -> bool {
	s_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "a":         s_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		append(&pos_args, arg)
	}
	if s_expr == nil && len(pos_args) >= 1 do s_expr = pos_args[0]
	if alloc_expr == nil && len(pos_args) >= 2 do alloc_expr = pos_args[1]
	if s_expr == nil do return false

	s_ti := infer_expr(r, s_expr)
	elem := strings.trim_space(s_ti.elem_type)
	if !strings.has_prefix(elem, "[]") do return false
	inner := strings.trim_space(elem[2:])
	if len(inner) == 0 || strings.contains(inner, "[dynamic]") || strings.contains(inner, "map[") do return false

	visit_expr(r, s_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)
	s_txt := edits_apply_range(r.src, s_expr.pos.offset, s_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_s: [][]%s, _a: Allocator) -> []%s {{ _n := 0; for _p in _s do _n += len(_p); _out := %s.allocator_make_slice(_a, %s, _n); _i := 0; for _p in _s {{ for _x in _p {{ _out[_i] = _x; _i += 1 }} }}; return _out }})(%s, %s)",
		inner, inner, mem, inner, s_txt, alloc_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "slice_concatenate")
	return true
}

@(private = "file")
rewrite_log_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, field: string, depth: int) -> bool {
	target_fn := ""
	is_fmt := false
	switch field {
	case "errorf":   target_fn = "error";   is_fmt = true
	case "warnf":    target_fn = "warning"; is_fmt = true
	case "infof":    target_fn = "info";    is_fmt = true
	case "debugf":   target_fn = "debug";   is_fmt = true
	case "fatalf":   target_fn = "error";   is_fmt = true
	case "error":    target_fn = "error"
	case "warn":     target_fn = "warning"
	case "warning":  target_fn = "warning"
	case "info":     target_fn = "info"
	case "debug":    target_fn = "debug"
	case "fatal":    target_fn = "error"
	case:
		return false
	}

	pos_args := make([dynamic]^ast.Expr, 0, len(e.args), context.temp_allocator)
	dropped_named := false
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				if fid.name == "location" || fid.name == "options" || fid.name == "sep" || fid.name == "flush" {
					dropped_named = true
					continue
				}
			}
		}
		append(&pos_args, arg)
	}
	if len(pos_args) == 0 do return false

	if !is_fmt {
		if !dropped_named && target_fn == field && len(pos_args) == 1 && infer_expr(r, pos_args[0]).kind == .String {
			return false
		}
		for a in pos_args do visit_expr(r, a, false, false, depth + 1)
		b := strings.builder_make(context.temp_allocator)
		if len(pos_args) == 1 && infer_expr(r, pos_args[0]).kind == .String {
			a0_txt := edits_apply_range(r.src, pos_args[0].pos.offset, pos_args[0].end.offset, &r.edits, context.temp_allocator)
			fmt.sbprintf(&b, "%s.%s(%s)", pkg_alias, target_fn, a0_txt)
		} else {
			fmt_alias := use_auto_import(r, .Format)
			pat_b := strings.builder_make(context.temp_allocator)
			strings.write_byte(&pat_b, '"')
			for _, i in pos_args {
				if i > 0 do strings.write_byte(&pat_b, ' ')
				strings.write_string(&pat_b, "%v")
			}
			strings.write_byte(&pat_b, '"')
			fmt.sbprintf(&b, "%s.%s(%s.printf_alloc(context.allocator, %s", pkg_alias, target_fn, fmt_alias, strings.to_string(pat_b))
			for a in pos_args {
				emit_fmt_value_arg(r, &b, fmt_alias, a, false)
			}
			strings.write_string(&b, "))")
		}
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "log_call")
		return true
	}

	pat_expr := pos_args[0]
	varargs := pos_args[1:]
	visit_expr(r, pat_expr, false, false, depth + 1)
	for va in varargs do visit_expr(r, va, false, false, depth + 1)
	pat_txt := edits_apply_range(r.src, pat_expr.pos.offset, pat_expr.end.offset, &r.edits, context.temp_allocator)
	fmt_alias := use_auto_import(r, .Format)
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s.%s(%s.printf_alloc(context.allocator, %s", pkg_alias, target_fn, fmt_alias, pat_txt)
	for va in varargs {
		emit_fmt_value_arg(r, &b, fmt_alias, va, false)
	}
	strings.write_string(&b, "))")
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "log_fmt_call")
	return true
}

@(private = "file")
lookup_bit_field_access :: proc(r: ^Rewriter, se: ^ast.Selector_Expr) -> (access: Bit_Field_Access, ok: bool) {
	if se == nil || se.field == nil || se.expr == nil do return {}, false
	// Package selector (e.g. `pkg.foo`) is never a bit_field member access.
	if pid, is_pid := se.expr.derived_expr.(^ast.Ident); is_pid && !scope_has_local(&r.scopes, pid.name) {
		if pid.name in r.import_pkg_dirs {
			return {}, false
		}
	}
	base_ti := infer_expr(r, se.expr)
	return symtab_lookup_bit_field_access(r.pkg, &r.scopes, base_ti, se.field.name)
}

@(private = "file")
bit_field_mask :: proc(width: int) -> u64 {
	if width >= 64 do return max(u64)
	if width <= 0 do return 0
	return (u64(1) << u64(width)) - 1
}

@(private = "file")
bit_field_is_bool :: proc(m: Bit_Field_Member) -> bool {
	return m.field_type.raw_type == "bool" || m.field_type.type_name == "bool"
}

@(private = "file")
bit_field_backing_expr :: proc(base_txt: string, backing_field: string) -> string {
	if len(backing_field) > 0 {
		return fmt.tprintf("%s.%s", base_txt, backing_field)
	}
	return base_txt
}

@(private = "file")
bit_field_value_text :: proc(m: Bit_Field_Member, val_expr: ^ast.Expr, val_txt: string) -> string {
	if m.field_type.kind == .Enum && val_expr != nil {
		if isel, is_isel := unwrap_parens(val_expr).derived_expr.(^ast.Implicit_Selector_Expr); is_isel && isel.field != nil {
			ename := m.field_type.raw_type if len(m.field_type.raw_type) > 0 else m.field_type.type_name
			if len(ename) > 0 {
				return fmt.tprintf("%s.%s", ename, isel.field.name)
			}
		}
	}
	return val_txt
}

@(private = "file")
format_bit_field_read :: proc(m: Bit_Field_Member, backing_txt: string) -> string {
	mask := bit_field_mask(m.bit_width)
	shifted := backing_txt if m.bit_offset == 0 else fmt.tprintf("(%s >> %d)", backing_txt, m.bit_offset)
	if bit_field_is_bool(m) {
		return fmt.aprintf("((%s & %d) != 0)", shifted, mask)
	}
	ft := m.field_type.raw_type if len(m.field_type.raw_type) > 0 else m.backing_type
	return fmt.aprintf("%s(%s & %d)", ft, shifted, mask)
}

@(private = "file")
format_bit_field_term :: proc(m: Bit_Field_Member, val_expr: ^ast.Expr, val_txt: string) -> string {
	bt := m.backing_type
	mask := bit_field_mask(m.bit_width)
	vtxt := strings.trim_space(bit_field_value_text(m, val_expr, val_txt))
	if bit_field_is_bool(m) {
		if vtxt == "true" {
			return fmt.tprintf("%s(1)", bt) if m.bit_offset == 0 else fmt.tprintf("(%s(1) << %d)", bt, m.bit_offset)
		}
		if vtxt == "false" {
			return fmt.tprintf("%s(0)", bt)
		}
		return fmt.tprintf("%s((%s) ? 1 : 0)", bt, vtxt) if m.bit_offset == 0 else fmt.tprintf("(%s((%s) ? 1 : 0) << %d)", bt, vtxt, m.bit_offset)
	}
	masked := fmt.tprintf("(%s(%s) & %d)", bt, vtxt, mask)
	return masked if m.bit_offset == 0 else fmt.tprintf("(%s << %d)", masked, m.bit_offset)
}

@(private = "file")
try_rewrite_bit_field_assign :: proc(r: ^Rewriter, s: ^ast.Assign_Stmt, in_control_header: bool, depth: int) -> bool {
	if s == nil || len(s.lhs) == 0 || len(s.lhs) != len(s.rhs) do return false
	any_bf := false
	for lhs in s.lhs {
		if se, is_se := lhs.derived_expr.(^ast.Selector_Expr); is_se {
			if _, ok := lookup_bit_field_access(r, se); ok {
				any_bf = true
				break
			}
		}
	}
	if !any_bf do return false

	b := strings.builder_make(context.temp_allocator)
	for lhs, idx in s.lhs {
		if idx > 0 do strings.write_string(&b, "; ")
		rhs := s.rhs[idx]
		se, is_se := lhs.derived_expr.(^ast.Selector_Expr)
		bf_access: Bit_Field_Access
		is_bf := false
		if is_se {
			bf_access, is_bf = lookup_bit_field_access(r, se)
		}
		if !is_bf {
			visit_expr(r, lhs, false, in_control_header, depth + 1)
			visit_expr(r, rhs, false, in_control_header, depth + 1)
			lhs_txt := edits_apply_range(r.src, lhs.pos.offset, lhs.end.offset, &r.edits, context.temp_allocator)
			rhs_txt := edits_apply_range(r.src, rhs.pos.offset, rhs.end.offset, &r.edits, context.temp_allocator)
			fmt.sbprintf(&b, "%s %s %s", lhs_txt, s.op.text, rhs_txt)
			continue
		}

		visit_expr(r, se.expr, false, in_control_header, depth + 1)
		visit_expr(r, rhs, false, in_control_header, depth + 1)
		base_txt := postfix_base_text(r, se.expr)
		backing_txt := bit_field_backing_expr(base_txt, bf_access.backing_field)
		rhs_raw := strings.trim_space(edits_apply_range(r.src, rhs.pos.offset, rhs.end.offset, &r.edits, context.temp_allocator))
		m := bf_access.member
		bt := m.backing_type
		mask := bit_field_mask(m.bit_width)
		off := m.bit_offset
		clear_mask := fmt.tprintf("~%s(%d)", bt, mask) if off == 0 else fmt.tprintf("~%s(%d << %d)", bt, mask, off)
		pure_base := is_pure_swizzle_base(se.expr)

		#partial switch s.op.kind {
		case .Eq:
			if bit_field_is_bool(m) {
				if rhs_raw == "true" {
					bit_lit := fmt.tprintf("%s(1)", bt) if off == 0 else fmt.tprintf("%s(1 << %d)", bt, off)
					fmt.sbprintf(&b, "%s |= %s", backing_txt, bit_lit)
				} else if rhs_raw == "false" {
					fmt.sbprintf(&b, "%s &= %s", backing_txt, clear_mask)
				} else if pure_base {
					term := format_bit_field_term(m, rhs, rhs_raw)
					fmt.sbprintf(&b, "%s = (%s & %s) | %s", backing_txt, backing_txt, clear_mask, term)
				} else {
					term := format_bit_field_term(m, nil, "_v")
					fmt.sbprintf(&b, "(proc(_bf: ^%s, _v: bool) {{ _bf^ = (_bf^ & %s) | %s }})(&%s, %s)", bt, clear_mask, term, backing_txt, rhs_raw)
				}
			} else {
				term := format_bit_field_term(m, rhs, rhs_raw)
				if pure_base {
					fmt.sbprintf(&b, "%s = (%s & %s) | %s", backing_txt, backing_txt, clear_mask, term)
				} else {
					fmt.sbprintf(&b, "(proc(_bf: ^%s) {{ _bf^ = (_bf^ & %s) | %s }})(&%s)", bt, clear_mask, term, backing_txt)
				}
			}
		case .Or_Eq:
			term := format_bit_field_term(m, rhs, rhs_raw)
			fmt.sbprintf(&b, "%s |= %s", backing_txt, term)
		case .And_Eq:
			term := format_bit_field_term(m, rhs, rhs_raw)
			fmt.sbprintf(&b, "%s &= (%s | %s)", backing_txt, clear_mask, term)
		case .Xor_Eq:
			term := format_bit_field_term(m, rhs, rhs_raw)
			fmt.sbprintf(&b, "%s ~= %s", backing_txt, term)
		case:
			op_str := s.op.text[:max(1, len(s.op.text) - 1)]
			shifted := "_bf^" if off == 0 else fmt.tprintf("(_bf^ >> %d)", off)
			cur_val := fmt.tprintf("(%s & %d)", shifted, mask)
			upd := fmt.tprintf("((%s %s %s(%s)) & %d)", cur_val, op_str, bt, rhs_raw, mask)
			placed := upd if off == 0 else fmt.tprintf("(%s << %d)", upd, off)
			fmt.sbprintf(&b, "(proc(_bf: ^%s) {{ _bf^ = (_bf^ & %s) | %s }})(&%s)", bt, clear_mask, placed, backing_txt)
		}
	}

	edit_discard_range(&r.edits, s.pos.offset, s.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, s.pos.offset, s.end.offset, rep, depth)
	inc_rule(r.stats, "bit_field_write")
	return true
}

@(private = "file")
try_rewrite_bit_field_comp_lit :: proc(r: ^Rewriter, e: ^ast.Comp_Lit, eff_ti: Type_Info, depth: int) -> bool {
	if e == nil do return false
	// Case A: direct bit_field compound literal `Flags{a = true, b = 3}` -> `u8(...)`.
	if eff_ti.kind == .Bit_Field {
		bfi: ^Bit_Field_Info
		ok := false
		if len(eff_ti.elem_type) > 0 && len(eff_ti.type_name) > 0 {
			if si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, eff_ti.type_name, eff_ti.pkg_dir); sok && si != nil {
				bfi, ok = &si.bit_fields[eff_ti.elem_type]
			}
		} else if len(eff_ti.type_name) > 0 {
			bfi, ok = symtab_lookup_bit_field_info(r.pkg, &r.scopes, eff_ti.type_name, eff_ti.pkg_dir)
		}
		if !ok || bfi == nil || len(bfi.backing_type) == 0 do return false

		terms := make([dynamic]string, 0, len(e.elems), context.temp_allocator)
		for elem in e.elems {
			fv, is_fv := elem.derived_expr.(^ast.Field_Value)
			if !is_fv do return false
			fid, is_fid := fv.field.derived_expr.(^ast.Ident)
			if !is_fid do return false
			m, mok := bfi.members[fid.name]
			if !mok do return false
			m.field_type = symtab_resolve_alias(r.pkg, m.field_type, &r.scopes)
			visit_expr(r, fv.value, false, false, depth + 2)
			vtxt := edits_apply_range(r.src, fv.value.pos.offset, fv.value.end.offset, &r.edits, context.temp_allocator)
			append(&terms, format_bit_field_term(m, fv.value, vtxt))
		}
		b := strings.builder_make(context.temp_allocator)
		if len(terms) == 0 {
			fmt.sbprintf(&b, "%s(0)", bfi.backing_type)
		} else {
			fmt.sbprintf(&b, "%s(", bfi.backing_type)
			for t, ti in terms {
				if ti > 0 do strings.write_string(&b, " | ")
				strings.write_string(&b, t)
			}
			strings.write_byte(&b, ')')
		}
		edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
		rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
		edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
		inc_rule(r.stats, "bit_field_comp_lit")
		return true
	}

	// Case B: struct compound literal initializing promoted `using` bit_field fields (`Cell{size = 16, pinned = true}`).
	if eff_ti.kind != .Other || eff_ti.is_ptr || len(eff_ti.type_name) == 0 || len(e.elems) == 0 do return false
	has_bf_field := false
	for elem in e.elems {
		if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
			if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
				if bfa, bok := symtab_lookup_bit_field_access(r.pkg, &r.scopes, eff_ti, fid.name); bok && len(bfa.backing_field) > 0 {
					has_bf_field = true
					break
				}
			}
		}
	}
	if !has_bf_field do return false

	Group :: struct {
		backing_field: string,
		backing_type:  string,
		terms:         [dynamic]string,
	}
	groups := make([dynamic]Group, 0, 2, context.temp_allocator)
	regular_parts := make([dynamic]string, 0, len(e.elems), context.temp_allocator)

	for elem in e.elems {
		if fv, is_fv := elem.derived_expr.(^ast.Field_Value); is_fv {
			if fid, is_fid := fv.field.derived_expr.(^ast.Ident); is_fid {
				if bfa, bok := symtab_lookup_bit_field_access(r.pkg, &r.scopes, eff_ti, fid.name); bok && len(bfa.backing_field) > 0 {
					visit_expr(r, fv.value, false, false, depth + 2)
					vtxt := edits_apply_range(r.src, fv.value.pos.offset, fv.value.end.offset, &r.edits, context.temp_allocator)
					term := format_bit_field_term(bfa.member, fv.value, vtxt)
					g_idx := -1
					for g, gi in groups {
						if g.backing_field == bfa.backing_field {
							g_idx = gi
							break
						}
					}
					if g_idx < 0 {
						append(&groups, Group{
							backing_field = bfa.backing_field,
							backing_type  = bfa.member.backing_type,
							terms         = make([dynamic]string, 0, 4, context.temp_allocator),
						})
						g_idx = len(groups) - 1
					}
					append(&groups[g_idx].terms, term)
					continue
				}
			}
		}
		visit_expr(r, elem, false, false, depth + 1)
		append(&regular_parts, edits_apply_range(r.src, elem.pos.offset, elem.end.offset, &r.edits, context.temp_allocator))
	}

	b := strings.builder_make(context.temp_allocator)
	if e.type != nil {
		strings.write_string(&b, edits_apply_range(r.src, e.type.pos.offset, e.type.end.offset, &r.edits, context.temp_allocator))
	}
	strings.write_byte(&b, '{')
	wrote := false
	for part in regular_parts {
		if wrote do strings.write_string(&b, ", ")
		strings.write_string(&b, part)
		wrote = true
	}
	for g in groups {
		if wrote do strings.write_string(&b, ", ")
		fmt.sbprintf(&b, "%s = %s(", g.backing_field, g.backing_type)
		for t, ti in g.terms {
			if ti > 0 do strings.write_string(&b, " | ")
			strings.write_string(&b, t)
		}
		strings.write_byte(&b, ')')
		wrote = true
	}
	strings.write_byte(&b, '}')
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, strings.clone(strings.to_string(b)))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "bit_field_struct_comp_lit")
	return true
}

@(private = "file")
collect_poly_types_in_proc_type :: proc(expr: ^ast.Expr, out: ^[dynamic]^ast.Poly_Type) {
	if expr == nil do return
	#partial switch e in expr.derived_expr {
	case ^ast.Poly_Type:
		if e.type != nil && e.specialization == nil {
			append(out, e)
		}
	case ^ast.Paren_Expr:
		collect_poly_types_in_proc_type(e.expr, out)
	case ^ast.Pointer_Type:
		collect_poly_types_in_proc_type(e.elem, out)
	case ^ast.Multi_Pointer_Type:
		collect_poly_types_in_proc_type(e.elem, out)
	case ^ast.Array_Type:
		collect_poly_types_in_proc_type(e.elem, out)
	case ^ast.Dynamic_Array_Type:
		collect_poly_types_in_proc_type(e.elem, out)
	case ^ast.Map_Type:
		collect_poly_types_in_proc_type(e.key, out)
		collect_poly_types_in_proc_type(e.value, out)
	case ^ast.Call_Expr:
		for arg in e.args {
			collect_poly_types_in_proc_type(arg, out)
		}
	case ^ast.Proc_Type:
		if e.params != nil {
			for f in e.params.list {
				if f != nil do collect_poly_types_in_proc_type(f.type, out)
			}
		}
		if e.results != nil {
			for f in e.results.list {
				if f != nil do collect_poly_types_in_proc_type(f.type, out)
			}
		}
	}
}

@(private = "file")
find_bare_type_ident :: proc(expr: ^ast.Expr, name: string) -> ^ast.Ident {
	if expr == nil do return nil
	#partial switch e in expr.derived_expr {
	case ^ast.Ident:
		if e.name == name do return e
	case ^ast.Paren_Expr:
		return find_bare_type_ident(e.expr, name)
	case ^ast.Pointer_Type:
		return find_bare_type_ident(e.elem, name)
	case ^ast.Multi_Pointer_Type:
		return find_bare_type_ident(e.elem, name)
	case ^ast.Array_Type:
		return find_bare_type_ident(e.elem, name)
	case ^ast.Dynamic_Array_Type:
		return find_bare_type_ident(e.elem, name)
	case ^ast.Map_Type:
		if id := find_bare_type_ident(e.key, name); id != nil do return id
		return find_bare_type_ident(e.value, name)
	case ^ast.Call_Expr:
		for arg in e.args {
			if id := find_bare_type_ident(arg, name); id != nil do return id
		}
	case ^ast.Proc_Type, ^ast.Poly_Type:
		return nil
	}
	return nil
}

@(private = "file")
is_proc_param_type :: proc(expr: ^ast.Expr) -> bool {
	if expr == nil do return false
	u := unwrap_parens(expr)
	_, is_pt := u.derived_expr.(^ast.Proc_Type)
	return is_pt
}

// Hoists `$T` out of nested proc-type parameters (e.g. `build: proc(data: ^$T), data: ^T` ->
// `build: proc(data: ^T), data: ^$T`) because Formula's polymorphic unification binds `$T` from
// non-proc arguments rather than nested procedure signatures.
@(private = "file")
hoist_poly_from_proc_params :: proc(r: ^Rewriter, pt: ^ast.Proc_Type, depth: int) {
	if pt == nil || pt.params == nil || len(pt.params.list) < 2 do return
	polys := make([dynamic]^ast.Poly_Type, 0, 4, context.temp_allocator)
	for f in pt.params.list {
		if f == nil || !is_proc_param_type(f.type) do continue
		collect_poly_types_in_proc_type(f.type, &polys)
	}
	if len(polys) == 0 do return
	hoisted := make(map[string]bool, len(polys), context.temp_allocator)
	for p in polys {
		if p == nil || p.type == nil do continue
		pname := p.type.name
		if len(pname) == 0 do continue
		if pname in hoisted {
			edit_replace(&r.edits, p.pos.offset, p.type.pos.offset, "", depth)
			continue
		}
		target: ^ast.Ident
		for f in pt.params.list {
			if f == nil || is_proc_param_type(f.type) do continue
			if found := find_bare_type_ident(f.type, pname); found != nil {
				target = found
				break
			}
		}
		if target != nil {
			edit_replace(&r.edits, p.pos.offset, p.type.pos.offset, "", depth)
			edit_open(&r.edits, target.pos.offset, "$", depth)
			hoisted[pname] = true
			inc_rule(r.stats, "poly_hoist_from_proc_param")
		}
	}
}

@(private = "file")
emit_json_marshal_expr :: proc(r: ^Rewriter, sb: ^strings.Builder, ti: Type_Info, expr_txt: string, str_alias, fmt_alias: string, level: int) -> bool {
	if level > 6 do return false
	if ti.kind == .String {
		fmt.sbprintf(sb, "_q(&_b, _a, %s)", expr_txt)
		return true
	}
	if ti.raw_type == "bool" || ti.type_name == "bool" {
		fmt.sbprintf(sb, "%s.allocator_builder_append_string(&_b, (%s) ? \"true\" : \"false\")", str_alias, expr_txt)
		return true
	}
	if ti.kind == .Enum {
		fmt.sbprintf(sb, "%s.printf_builder(&_b, \"%%d\", %s.value(int(%s)))", fmt_alias, fmt_alias, expr_txt)
		return true
	}
	switch ti.raw_type {
	case "int", "i8", "i16", "i32", "i64", "uint", "u8", "u16", "u32", "u64":
		fmt.sbprintf(sb, "%s.printf_builder(&_b, \"%%d\", %s.value(%s))", fmt_alias, fmt_alias, expr_txt)
		return true
	case "f32", "f64":
		fmt.sbprintf(sb, "%s.printf_builder(&_b, \"%%v\", %s.value(%s))", fmt_alias, fmt_alias, expr_txt)
		return true
	}
	if ti.kind == .Slice || ti.kind == .Dynamic_Array {
		elem_ti := symtab_elem_type(r.pkg, ti, &r.import_pkg_dirs)
		coll_slice_txt := expr_txt
		if ti.kind == .Dynamic_Array {
			coll := use_auto_import(r, .Collections)
			coll_slice_txt = fmt.tprintf("%s.array_alloc_slice(&%s)", coll, expr_txt)
		}
		ev := fmt.tprintf("_e%d", level)
		iv := fmt.tprintf("_i%d", level)
		fmt.sbprintf(sb, "%s.allocator_builder_append_byte(&_b, '['); for %s, %s in %s {{ if %s > 0 do %s.allocator_builder_append_byte(&_b, ','); ", str_alias, ev, iv, coll_slice_txt, iv, str_alias)
		if !emit_json_marshal_expr(r, sb, elem_ti, ev, str_alias, fmt_alias, level + 1) do return false
		fmt.sbprintf(sb, " }}; %s.allocator_builder_append_byte(&_b, ']')", str_alias)
		return true
	}
	if len(ti.type_name) > 0 && !ti.is_ptr {
		si, sok := symtab_lookup_struct_info(r.pkg, &r.scopes, ti.type_name, ti.pkg_dir)
		if sok && si != nil && len(si.field_order) > 0 {
			fmt.sbprintf(sb, "%s.allocator_builder_append_byte(&_b, '{{')", str_alias)
			for fname, fi in si.field_order {
				fti, fok := si.fields[fname]
				if !fok do continue
				if fi > 0 {
					fmt.sbprintf(sb, "; %s.allocator_builder_append_byte(&_b, ',')", str_alias)
				}
				fmt.sbprintf(sb, "; _q(&_b, _a, %q); %s.allocator_builder_append_byte(&_b, ':'); ", fname, str_alias)
				fexpr := fmt.tprintf("%s.%s", expr_txt, fname)
				if !emit_json_marshal_expr(r, sb, fti, fexpr, str_alias, fmt_alias, level + 1) do return false
			}
			fmt.sbprintf(sb, "; %s.allocator_builder_append_byte(&_b, '}}')", str_alias)
			return true
		}
	}
	return false
}

@(private = "file")
rewrite_os_process_exec_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	desc_expr: ^ast.Expr
	alloc_expr: ^ast.Expr
	for arg in e.args {
		if fv, is_fv := arg.derived_expr.(^ast.Field_Value); is_fv {
			if fid, fok := fv.field.derived_expr.(^ast.Ident); fok {
				switch fid.name {
				case "desc":      desc_expr = fv.value
				case "allocator": alloc_expr = fv.value
				}
				continue
			}
		}
		if desc_expr == nil {
			desc_expr = arg
		} else if alloc_expr == nil {
			alloc_expr = arg
		}
	}
	if desc_expr == nil do return false

	visit_expr(r, desc_expr, false, false, depth + 1)
	if alloc_expr != nil do visit_expr(r, alloc_expr, false, false, depth + 1)

	desc_txt := edits_apply_range(r.src, desc_expr.pos.offset, desc_expr.end.offset, &r.edits, context.temp_allocator)
	alloc_txt := "context.allocator"
	if alloc_expr != nil {
		alloc_txt = edits_apply_range(r.src, alloc_expr.pos.offset, alloc_expr.end.offset, &r.edits, context.temp_allocator)
	}
	mem := use_auto_import(r, .Memory)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_desc: %s.Process_Desc, _alloc: Allocator) -> (%s.Process_State, []u8, []u8, %s.Error) {{ if len(_desc.command) == 0 do return {{}}, nil, nil, .Invalid_Command; _buf := %s.allocator_make_slice(_alloc, u8, 256 * 1024); defer %s.allocator_free_slice(_alloc, _buf); _arena := %s.arena_make(_buf); _res, _ok := %s.run_process_capture_with_options(&_arena, _desc.command[0], _desc.command[1:], %s.Process_Options{{working_directory = _desc.working_dir, extra_environment = _desc.env}}); if !_ok do return {{}}, nil, nil, .IO_Error; _out := %s.allocator_make_slice(_alloc, u8, len(_res.stdout_bytes)); if len(_res.stdout_bytes) > 0 do copy(_out, _res.stdout_bytes); _err := %s.allocator_make_slice(_alloc, u8, len(_res.stderr_bytes)); if len(_res.stderr_bytes) > 0 do copy(_err, _res.stderr_bytes); return %s.Process_State{{exited = true, exit_code = _res.exit_code, success = _res.exit_code == 0}}, _out, _err, .None }})(%s, %s)",
		pkg_alias, pkg_alias, pkg_alias, mem, mem, mem, pkg_alias, pkg_alias, mem, mem, pkg_alias, desc_txt, alloc_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "os_process_exec")
	return true
}

@(private = "file")
rewrite_os_process_start_call :: proc(r: ^Rewriter, e: ^ast.Call_Expr, pkg_alias: string, depth: int) -> bool {
	desc_expr := e.args[0]
	if fv, is_fv := desc_expr.derived_expr.(^ast.Field_Value); is_fv {
		desc_expr = fv.value
	}
	if desc_expr == nil do return false

	visit_expr(r, desc_expr, false, false, depth + 1)
	desc_txt := edits_apply_range(r.src, desc_expr.pos.offset, desc_expr.end.offset, &r.edits, context.temp_allocator)
	target_alias := use_auto_import(r, .Target)
	linux_alias := use_auto_import(r, .Linux)
	mem := use_auto_import(r, .Memory)
	str_alias := use_auto_import(r, .Strings)
	edit_discard_range(&r.edits, e.pos.offset, e.end.offset)
	rep := rewriter_owned(r, fmt.aprintf(
		"(proc(_desc: %s.Process_Desc) -> (%s.Process, %s.Error) {{ if len(_desc.command) == 0 do return {{}}, .Invalid_Command; #if %s.OS == .Linux {{ _a := context.allocator; _cstr :: proc(_al: Allocator, _s: string) -> [^]u8 {{ _b := %s.allocator_make_slice(_al, u8, len(_s) + 1); if len(_s) > 0 do copy(_b[:len(_s)], transmute([]u8)_s); _b[len(_s)] = 0; return raw_data(_b) }}; _exe := _desc.command[0]; if %s.index_byte(_exe, '/') < 0 {{ _path_env := %s.get_env(_a, \"PATH\"); for _dir in %s.split_alloc(_a, _path_env, \":\") {{ if len(_dir) == 0 do continue; _cand := (%s.join(_a, []string{{_dir, _exe}}, \"/\") or_else \"\"); if %s.path_exists(_cand) {{ _exe = _cand; break }} }} }}; _argv := %s.allocator_make_slice(_a, [^]u8, len(_desc.command) + 1); for _arg, _i in _desc.command do _argv[_i] = _cstr(_a, _arg); _argv[len(_desc.command)] = nil; _env_src := _desc.env; if len(_env_src) == 0 {{ _env_src, _ = %s.environ_list(_a) }}; _envp := %s.allocator_make_slice(_a, [^]u8, len(_env_src) + 1); for _ev, _i in _env_src do _envp[_i] = _cstr(_a, _ev); _envp[len(_env_src)] = nil; _exe_c := _cstr(_a, _exe); _cwd_c: [^]u8 = len(_desc.working_dir) > 0 ? _cstr(_a, _desc.working_dir) : nil; _pid := %s.process_fork(); if _pid < 0 do return {{}}, .IO_Error; if _pid == 0 {{ if _desc.stdin != nil {{ _, _ = %s.dup2(i32(%s.fd(_desc.stdin)), 0) }}; if _desc.stdout != nil {{ _, _ = %s.dup2(i32(%s.fd(_desc.stdout)), 1) }}; if _desc.stderr != nil {{ _, _ = %s.dup2(i32(%s.fd(_desc.stderr)), 2) }}; if _cwd_c != nil && %s.working_directory_set(_cwd_c) != 0 {{ %s.process_exit(127) }}; _ = %s.process_execute(_exe_c, raw_data(_argv), raw_data(_envp)); %s.process_exit(127) }}; return %s.Process{{pid = i32(_pid), handle = rawptr(uintptr(_pid)), running = true}}, .None }} else {{ return {{}}, .Unsupported }} }})(%s)",
		pkg_alias, pkg_alias, pkg_alias, target_alias, mem, str_alias, pkg_alias, str_alias, str_alias, pkg_alias, mem, pkg_alias, mem, linux_alias, linux_alias, pkg_alias, linux_alias, pkg_alias, linux_alias, pkg_alias, linux_alias, linux_alias, linux_alias, linux_alias, pkg_alias, desc_txt,
	))
	edit_replace(&r.edits, e.pos.offset, e.end.offset, rep, depth)
	inc_rule(r.stats, "os_process_start")
	return true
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
