package odin2fm

import "core:os"
import "core:strings"

Import_Mapping :: struct {
	odin_path:     string,
	formula_path:  string,
	default_alias: string, // Odin's implicit package name when no explicit alias was written
}

Import_Map_Entry :: struct {
	formula_path:  string,
	default_alias: string,
}

// Direct 1-to-1 mappings from Odin's core:* library to Formula v0.5.1's formula:* library.
BUILTIN_IMPORT_MAPPINGS := [?]Import_Mapping{
	{"core:strings",         "formula:strings",  "strings"},
	{"core:fmt",             "formula:format",   "fmt"},
	{"core:math",            "formula:math",     "math"},
	{"core:math/bits",       "formula:math",     "bits"},
	{"core:math/rand",       "formula:random",   "rand"},
	{"core:os",              "formula:os",       "os"},
	{"core:slice",           "formula:slice",    "slice"},
	{"core:strconv",         "formula:strconv",  "strconv"},
	{"core:testing",         "formula:testing",  "testing"},
	{"core:time",            "formula:temporal", "time"},
	{"core:time/datetime",   "formula:temporal", "datetime"},
	{"core:sync",            "formula:sync",     "sync"},
	{"core:thread",          "formula:threads",  "thread"},
	{"core:mem",             "formula:memory",   "mem"},
	{"core:mem/virtual",     "formula:os",       "virtual"},
	{"core:path/filepath",   "formula:path",     "filepath"},
	{"core:encoding/json",   "formula:json",     "json"},
	{"core:encoding/base64", "formula:encoding", "base64"},
	{"core:encoding/hex",    "formula:encoding", "hex"},
	{"core:encoding/endian", "formula:encoding", "endian"},
	{"core:unicode",         "formula:unicode",  "unicode"},
	{"core:unicode/utf8",    "formula:utf8",     "utf8"},
	{"core:unicode/utf16",   "formula:unicode",  "utf16"},
	{"core:sys/linux",       "formula:linux",       "linux"},
	{"core:sys/posix",       "formula:posix",       "posix"},
	{"core:sys/windows",     "formula:windows",     "windows"},
	{"core:hash",            "formula:hash",        "hash"},
	{"core:hash/xxhash",     "formula:hash",        "xxhash"},
	{"core:dynlib",          "formula:dynlib",      "dynlib"},
	{"core:net",             "formula:net",         "net"},
	{"core:log",             "formula:log",         "log"},
	{"core:io",              "formula:io",          "io"},
	{"core:simd",            "formula:simd",        "simd"},
	{"core:bytes",           "formula:bytes",       "bytes"},
	{"core:container/queue", "formula:collections", "queue"},
	{"core:crypto",              "formula:crypto",      "crypto"},
	{"core:crypto/sha2",         "formula:crypto",      "sha2"},
	{"core:crypto/hash",         "formula:crypto",      "hash"},
	{"core:crypto/ed25519",      "formula:crypto",      "ed25519"},
	{"core:crypto/legacy/sha1",  "formula:crypto",      "sha1"},
	{"core:crypto/legacy/md5",   "formula:crypto",      "md5"},
	{"core:odin/tokenizer",      "formula:lexer",       "tokenizer"},
	{"core:image",               "formula:image",       "image"},
	{"core:image/png",       "formula:image",       "png"},
	{"core:image/bmp",       "formula:image",       "bmp"},
	{"core:image/jpeg",      "formula:image",       "jpeg"},
	{"core:math/linalg",     "formula:math",        "linalg"},
	{"core:c",               "formula:c",           "c"},
	{"core:c/libc",          "formula:posix",       "libc"},
	{"core:reflect",         "formula:reflect",     "reflect"},
}

import_path_default_alias :: proc(path: string) -> string {
	// Strip collection prefix ("coll:rest") then take final path segment.
	rest := path
	if colon := strings.index_byte(rest, ':'); colon >= 0 {
		rest = rest[colon + 1:]
	}
	if slash := strings.last_index_byte(rest, '/'); slash >= 0 {
		rest = rest[slash + 1:]
	}
	return rest
}

import_map_build :: proc(extra_file: string, allocator := context.allocator) -> (m: map[string]Import_Map_Entry, ok: bool) {
	m = make(map[string]Import_Map_Entry, 64, allocator)
	for entry in BUILTIN_IMPORT_MAPPINGS {
		m[entry.odin_path] = Import_Map_Entry{
			formula_path  = entry.formula_path,
			default_alias = entry.default_alias,
		}
	}
	if len(extra_file) == 0 {
		return m, true
	}
	raw, err := os.read_entire_file(extra_file, allocator)
	if err != nil {
		return m, false
	}
	content := string(raw)
	for line in strings.split_lines_iterator(&content) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || strings.has_prefix(trimmed, "#") || strings.has_prefix(trimmed, "//") {
			continue
		}
		eq := strings.index_byte(trimmed, '=')
		if eq <= 0 do continue
		lhs := strings.trim_space(trimmed[:eq])
		rhs := strings.trim_space(trimmed[eq + 1:])
		if len(lhs) == 0 || len(rhs) == 0 do continue
		m[lhs] = Import_Map_Entry{
			formula_path  = rhs,
			default_alias = import_path_default_alias(lhs),
		}
	}
	return m, true
}

// Returns true when an import path is already valid in Formula without mapping
// (base:runtime, base:intrinsics, relative paths, gt:* or formula:* collections).
import_is_native_or_local :: proc(path: string) -> bool {
	if path == "base:runtime" || path == "base:intrinsics" || path == "base:target" || path == "base:compiler" {
		return true
	}
	if strings.has_prefix(path, "formula:") || strings.has_prefix(path, "gt:") {
		return true
	}
	// Relative import (no collection prefix).
	if strings.index_byte(path, ':') < 0 {
		return true
	}
	return false
}
