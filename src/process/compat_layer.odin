package tk_process

// Strips installer-only Windows Program Compatibility Assistant tokens (specifically
// `__COMPAT_LAYER=DetectorsAppHealth`) when handing off from an installer or updater to the
// installed application, while preserving any other user-configured compatibility layers.

import "core:strings"
import "../ascii"

INSTALLER_COMPAT_TOKEN :: "DetectorsAppHealth"

// Removes `token` (ASCII case-insensitive, whole whitespace-delimited token only) from a
// `__COMPAT_LAYER` value, preserving order and casing of all other tokens.
strip_compat_layer_value :: proc(value: string, token := INSTALLER_COMPAT_TOKEN, allocator := context.temp_allocator) -> string {
	fields := strings.fields(value, context.temp_allocator)
	if len(fields) == 0 { return "" }
	kept := make([dynamic]string, 0, len(fields), context.temp_allocator)
	for f in fields {
		if ascii.equal_fold(f, token) { continue }
		append(&kept, f)
	}
	if len(kept) == 0 { return "" }
	return strings.join(kept[:], " ", allocator)
}

// Returns a copy of `env` (`KEY=value` entries) with `token` stripped from `__COMPAT_LAYER`
// (matched ASCII case-insensitively). If `__COMPAT_LAYER` becomes empty, the entry is omitted;
// all other variables and compatibility tokens stay intact.
env_strip_compat_token :: proc(env: []string, token := INSTALLER_COMPAT_TOKEN, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, 0, len(env), allocator)
	for entry in env {
		eq := strings.index_byte(entry, '=')
		if eq <= 0 || !ascii.equal_fold(entry[:eq], "__COMPAT_LAYER") {
			append(&out, entry)
			continue
		}
		rest := strip_compat_layer_value(entry[eq + 1:], token, context.temp_allocator)
		if rest == "" { continue }
		append(&out, strings.concatenate({entry[:eq], "=", rest}, allocator))
	}
	return out[:]
}
