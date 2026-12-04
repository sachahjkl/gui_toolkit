package odin2fm

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

Count_Pair :: struct {
	key:   string,
	count: int,
}

@(private = "file")
sorted_counts :: proc(m: map[string]int, allocator := context.temp_allocator) -> []Count_Pair {
	pairs := make([dynamic]Count_Pair, 0, len(m), allocator)
	for k, v in m {
		append(&pairs, Count_Pair{key = k, count = v})
	}
	slice.sort_by(pairs[:], proc(a, b: Count_Pair) -> bool {
		if a.count != b.count do return a.count > b.count
		return a.key < b.key
	})
	return pairs[:]
}

convert_single_file :: proc(
	src_path: string,
	dst_path: string,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
) -> bool {
	raw, read_err := os.read_entire_file(src_path, context.allocator)
	if read_err != nil {
		fmt.eprintf("odin2fm: failed to read %s: %v\n", src_path, read_err)
		return false
	}
	defer delete(raw)

	out, ok := translate_source(string(raw), src_path, opts, stats, context.allocator)
	defer delete(out)

	parent := filepath.dir(dst_path)
	if len(parent) > 0 {
		_ = os.make_directory_all(parent)
	}

	write_err := os.write_entire_file(dst_path, transmute([]u8)out)
	if write_err != nil {
		fmt.eprintf("odin2fm: failed to write %s: %v\n", dst_path, write_err)
		return false
	}
	return ok
}

@(private = "file")
copy_or_link_asset :: proc(src_path, dst_path: string, stats: ^Translate_Stats) -> bool {
	parent := filepath.dir(dst_path)
	if len(parent) > 0 {
		_ = os.make_directory_all(parent)
	}
	if os.exists(dst_path) {
		_ = os.remove(dst_path)
	}
	// Prefer hardlink for large assets (.ttf, .png, .spv, .dxil) with copy fallback across filesystems.
	if os.link(src_path, dst_path) != nil {
		if err := os.copy_file(dst_path, src_path); err != nil {
			fmt.eprintf("odin2fm: failed to copy asset %s -> %s: %v\n", src_path, dst_path, err)
			return false
		}
	}
	if stats != nil {
		stats.assets_copied += 1
	}
	return true
}

@(private = "file")
convert_dir_recursive :: proc(
	src_dir: string,
	dst_dir: string,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
) -> bool {
	_ = os.make_directory_all(dst_dir)

	entries, err := os.read_all_directory_by_path(src_dir, context.allocator)
	if err != nil {
		fmt.eprintf("odin2fm: failed to list directory %s: %v\n", src_dir, err)
		return false
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	// Sort deterministically by filename.
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool {
		return a.name < b.name
	})

	all_ok := true
	for entry in entries {
		if entry.name == "." || entry.name == ".." do continue
		src_child, _ := filepath.join({src_dir, entry.name}, context.allocator)
		defer delete(src_child)

		if entry.type == .Directory {
			dst_child, _ := filepath.join({dst_dir, entry.name}, context.allocator)
			defer delete(dst_child)
			if !convert_dir_recursive(src_child, dst_child, opts, stats) {
				all_ok = false
			}
			continue
		}

		if strings.has_suffix(entry.name, ".odin") {
			stem := entry.name[:len(entry.name) - len(".odin")]
			fm_name := fmt.aprintf("%s.fm", stem)
			defer delete(fm_name)
			dst_child, _ := filepath.join({dst_dir, fm_name}, context.allocator)
			defer delete(dst_child)
			if !convert_single_file(src_child, dst_child, opts, stats) {
				all_ok = false
			}
			free_all(context.temp_allocator)
		} else if entry.type == .Regular || entry.type == .Symlink {
			dst_child, _ := filepath.join({dst_dir, entry.name}, context.allocator)
			defer delete(dst_child)
			if !copy_or_link_asset(src_child, dst_child, stats) {
				all_ok = false
			}
		}
	}
	return all_ok
}

convert_path :: proc(
	src_path: string,
	dst_path: string,
	opts: ^Translate_Options,
	stats: ^Translate_Stats,
) -> bool {
	if os.is_dir(src_path) {
		return convert_dir_recursive(src_path, dst_path, opts, stats)
	}
	if !os.is_file(src_path) {
		fmt.eprintf("odin2fm: source path does not exist: %s\n", src_path)
		return false
	}
	out_file := dst_path
	owned := false
	if os.is_dir(dst_path) || !strings.has_suffix(dst_path, ".fm") {
		base := filepath.base(src_path)
		if strings.has_suffix(base, ".odin") {
			base = base[:len(base) - len(".odin")]
		}
		fm_name := fmt.tprintf("%s.fm", base)
		out_file, _ = filepath.join({dst_path, fm_name}, context.allocator)
		owned = true
	}
	defer if owned do delete(out_file)
	return convert_single_file(src_path, out_file, opts, stats)
}

format_summary :: proc(stats: ^Translate_Stats, include_diagnostics: bool, allocator := context.allocator) -> string {
	b := strings.builder_make(0, 4096, allocator)

	fmt.sbprintf(&b, "=== odin2fm Translation Summary ===\n")
	fmt.sbprintf(&b, "Files parsed:    %d\n", stats.files_parsed)
	fmt.sbprintf(&b, "Parse errors:    %d\n", stats.parse_errors)
	fmt.sbprintf(&b, "Lines converted: %d\n", stats.lines_converted)
	fmt.sbprintf(&b, "Assets copied:   %d\n", stats.assets_copied)

	rules := sorted_counts(stats.rule_counts)
	fmt.sbprintf(&b, "\n--- Rewrite Counts by Rule (%d rules) ---\n", len(rules))
	for pair in rules {
		fmt.sbprintf(&b, "  %7d  %s\n", pair.count, pair.key)
	}

	unmapped := sorted_counts(stats.unmapped_imports)
	fmt.sbprintf(&b, "\n--- Unmapped Imports (%d distinct) ---\n", len(unmapped))
	for pair in unmapped {
		fmt.sbprintf(&b, "  %7d  %s\n", pair.count, pair.key)
	}

	flagged := sorted_counts(stats.flagged_counts)
	fmt.sbprintf(&b, "\n--- Flagged Odin Constructs (%d categories) ---\n", len(flagged))
	for pair in flagged {
		fmt.sbprintf(&b, "  %7d  %s\n", pair.count, pair.key)
	}

	if include_diagnostics && len(stats.diagnostics) > 0 {
		fmt.sbprintf(&b, "\n--- Diagnostics (%d entries) ---\n", len(stats.diagnostics))
		for d in stats.diagnostics {
			fmt.sbprintf(&b, "%s:%d:%d: [%s] %s\n", d.file, d.line, d.col, d.kind, d.detail)
		}
	}

	return strings.to_string(b)
}
