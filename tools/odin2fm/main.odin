package odin2fm

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private = "file")
print_usage :: proc() {
	fmt.println("odin2fm — source-preserving Odin-to-Formula AST translator")
	fmt.println("")
	fmt.println("Usage:")
	fmt.println("  odin2fm convert <src_dir_or_file> -out:<dst_dir> [-skip-tests] [-split-tests:<dir>] [-report:<file.txt>] [-import-map:<file.txt>] [-collection:<name>=<dir>]")
	fmt.println("  odin2fm help")
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 || args[0] == "help" || args[0] == "-h" || args[0] == "--help" {
		print_usage()
		return
	}

	cmd := args[0]
	if cmd != "convert" {
		fmt.eprintf("odin2fm: unknown command '%s'\n", cmd)
		print_usage()
		os.exit(1)
	}

	src_path := ""
	out_path := ""
	report_path := ""
	import_map_path := ""
	skip_tests := false
	split_tests_dir := ""
	collections := make(map[string]string, 4)
	defer delete(collections)

	for arg in args[1:] {
		if strings.has_prefix(arg, "-out:") {
			out_path = arg[len("-out:"):]
		} else if strings.has_prefix(arg, "--out:") {
			out_path = arg[len("--out:"):]
		} else if strings.has_prefix(arg, "-report:") {
			report_path = arg[len("-report:"):]
		} else if strings.has_prefix(arg, "--report:") {
			report_path = arg[len("--report:"):]
		} else if strings.has_prefix(arg, "-import-map:") {
			import_map_path = arg[len("-import-map:"):]
		} else if strings.has_prefix(arg, "--import-map:") {
			import_map_path = arg[len("--import-map:"):]
		} else if strings.has_prefix(arg, "-collection:") || strings.has_prefix(arg, "--collection:") {
			spec := arg[len("--collection:"):] if strings.has_prefix(arg, "--collection:") else arg[len("-collection:"):]
			eq := strings.index_byte(spec, '=')
			if eq <= 0 || eq + 1 >= len(spec) {
				fmt.eprintf("odin2fm: invalid collection flag '%s' (expected -collection:<name>=<dir>)\n", arg)
				os.exit(1)
			}
			collections[spec[:eq]] = spec[eq + 1:]
		} else if arg == "-skip-tests" || arg == "--skip-tests" {
			skip_tests = true
		} else if strings.has_prefix(arg, "-split-tests:") {
			split_tests_dir = arg[len("-split-tests:"):]
		} else if strings.has_prefix(arg, "--split-tests:") {
			split_tests_dir = arg[len("--split-tests:"):]
		} else if strings.has_prefix(arg, "-") {
			fmt.eprintf("odin2fm: unknown flag '%s'\n", arg)
			os.exit(1)
		} else if len(src_path) == 0 {
			src_path = arg
		} else {
			fmt.eprintf("odin2fm: unexpected positional argument '%s'\n", arg)
			os.exit(1)
		}
	}

	if len(src_path) == 0 || len(out_path) == 0 {
		fmt.eprintln("odin2fm: convert requires <src_dir_or_file> and -out:<dst_dir>")
		print_usage()
		os.exit(1)
	}

	imap, imap_ok := import_map_build(import_map_path)
	if !imap_ok {
		fmt.eprintf("odin2fm: failed to read import map file '%s'\n", import_map_path)
		os.exit(1)
	}
	defer delete(imap)

	opts := Translate_Options{
		import_map      = imap,
		collections     = collections,
		skip_tests      = skip_tests,
		split_tests_dir = split_tests_dir,
	}
	stats: Translate_Stats
	stats_init(&stats)
	defer stats_destroy(&stats)

	ok := convert_path(src_path, out_path, &opts, &stats)

	summary := format_summary(&stats, false)
	defer delete(summary)
	fmt.print(summary)

	if len(report_path) > 0 {
		parent := filepath.dir(report_path)
		if len(parent) > 0 {
			_ = os.make_directory_all(parent)
		}
		full_report := format_summary(&stats, true)
		defer delete(full_report)
		if err := os.write_entire_file(report_path, transmute([]u8)full_report); err != nil {
			fmt.eprintf("odin2fm: failed to write report %s: %v\n", report_path, err)
			os.exit(1)
		}
	}

	if !ok || stats.parse_errors > 0 {
		os.exit(1)
	}
}
