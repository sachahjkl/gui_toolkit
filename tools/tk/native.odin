// The Rust parts, built with cargo: the static library of native/ (the text backend, the AccessKit adapter, Mermaid, libwebp).
// Every crate is pinned by exact version in its Cargo.toml and by SHA-256 in its Cargo.lock (--locked); the stable
// toolchain of rustup (x86_64-pc-windows-msvc). See src/md/infrastructure/native-library.md.
package tk

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import ascii "../../src/ascii"
import toolbox "../../src/toolbox"
@(require) import "core:time"   // (the build's timing is Windows')

// The toolkit's native library, native/gt: the parts asked (its cargo features: text, mermaid, a11y, webp) in one static library
// with one copy of Rust's standard library. An application may link other Rust static libraries (Wren: its image decoders,
// Wasmtime); each carries its own standard library and all define the unmangled rust_eh_personality, so ours is renamed in
// every object that defines it and they link together.
NATIVE_NAME :: "gt_native"
NATIVE_CRATE :: "native/gt"
NATIVE_OUT :: "build/native"
NATIVE_SYMBOL :: "gt_native_rust_eh_personality"
// The crates it is made of: a change in any builds it again.
@(rodata) NATIVE_CRATES := [?]string{"native/gt", "native/text", "native/mermaid", "native/a11y", "native/webp", "native/pdf", "native/filesearch", "native/jpeg"}
// Its parts, each a cargo feature; a11y is AccessKit's Windows adapter; webp is libwebp, built from its C sources; pdf
// is the PDF engine (hayro); jpeg is the fast JPEG decoder (zune-jpeg, jpeg-decoder's scaled IDCT).
@(rodata) NATIVE_FEATURES := [?]string{"text", "mermaid", "a11y", "webp", "pdf", "filesearch", "jpeg"}
// What `build_native` builds when no feature is named: every part this system has.
NATIVE_DEFAULT :: "text,mermaid,a11y,webp,pdf,filesearch,jpeg" when ODIN_OS == .Windows else "text,mermaid,webp,pdf,filesearch,jpeg"

RUST_TARGET :: "x86_64-pc-windows-msvc"
// The hash of what a library is built from, beside it.
RUST_STAMP :: "STAMP"
// Optional cargo profile override ("ci" disables fat LTO and uses 16 codegen units; default "release").
NATIVE_PROFILE_ENV :: "GT_NATIVE_PROFILE"
// Optional prebuilt native library directory (e.g. Nix package .#native: <dir>/lib/libgt_native.a + <dir>/lib/STAMP).
NATIVE_PREBUILT_ENV :: "GT_NATIVE_PREBUILT"
// When non-empty, skips remote GitHub Release auto-fetch and builds locally with cargo.
NATIVE_BUILD_LOCAL_ENV :: "GT_NATIVE_BUILD_LOCAL"
// Optional override for GitHub Release download base URL (default NATIVE_RELEASE_URL_DEFAULT).
NATIVE_RELEASE_URL_ENV :: "GT_NATIVE_RELEASE_URL"
NATIVE_RELEASE_URL_DEFAULT :: "https://github.com/sachahjkl/gui_toolkit/releases/download"
NATIVE_ARCHIVE_NAME :: "gt-native-windows-x64.zip" when ODIN_OS == .Windows else "gt-native-linux-x64.tar.gz"
NATIVE_LIB_FILE :: "gt_native.lib" when ODIN_OS == .Windows else "libgt_native.a"
NATIVE_PACKAGE_OUT_DEFAULT :: "build/release"
// What the build steps are (a change to them builds the libraries again).
BUILD_STEPS_SOURCE :: #file
BYTES_PER_MB :: 1024 * 1024

// The stamp of crates: the SHA-256 of their sources, Cargo.toml and Cargo.lock, of `steps` (when non-empty, the file of
// the build steps) and of `extra` (the features asked), one after the other in the order of their paths. ok = false: one
// cannot be read.
rust_stamp :: proc(crates: []string, steps: string, extra := "") -> (stamp: string, ok: bool) {
	files := make([dynamic]string, context.temp_allocator)
	for crate in crates {
		w := os.walker_create_path(join({crate, "src"}))
		for fi in os.walker_walk(&w) { if fi.type != .Directory { append(&files, strings.clone(fi.fullpath, context.temp_allocator)) } }
		os.walker_destroy(&w)
		append(&files, join({crate, "Cargo.toml"}), join({crate, "Cargo.lock"}))
	}
	if steps != "" { append(&files, steps) }
	slice.sort(files[:])
	all := make([dynamic]byte, context.temp_allocator)
	for f in files {
		data, err := os.read_entire_file(f, context.temp_allocator)
		if err != nil { return "", false }
		append(&all, ..data)
	}
	append(&all, ..transmute([]byte)extra)
	return toolbox.sha256_hex(all[:]), true
}

// Canonical source-only stamp for all default features of this OS (matches flake.nix .#native and release archives).
native_source_stamp :: proc(root: string) -> (stamp: string, ok: bool) {
	crates := make([dynamic]string, context.temp_allocator)
	for c in NATIVE_CRATES { append(&crates, join({root, c})) }
	return rust_stamp(crates[:], "", NATIVE_DEFAULT)
}

// Resolves the cargo profile for build_native: explicit flag, else GT_NATIVE_PROFILE, else fallback, else "release".
native_profile :: proc(profile: string, fallback := "") -> string {
	if profile != "" { return profile }
	if env := strings.trim_space(os.get_env(NATIVE_PROFILE_ENV, context.temp_allocator)); env != "" { return env }
	if fallback != "" { return fallback }
	return "release"
}

// Parses a `.sha256` checksum file (`<64-hex>  <filename>` or bare `<64-hex>`) and returns lowercase hex.
parse_sha256_line :: proc(text: string) -> (sha: string, ok: bool) {
	fields := strings.fields(strings.trim_space(text), context.temp_allocator)
	if len(fields) == 0 || len(fields[0]) != 64 { return "", false }
	out := ascii.lower(fields[0], context.temp_allocator)
	for b in transmute([]u8)out {
		is_hex := (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f')
		if !is_hex { return "", false }
	}
	return out, true
}

// Parses `llvm-nm --defined-only -A <archive>` output and returns unique archive members that define `symbol`.
// Works with Windows drive-letter paths (e.g. `D:\path\gt_native.lib:member.rcgu.o:00000000 T rust_eh_personality`).
archive_symbol_members :: proc(nm_output, symbol: string, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, allocator)
	rest := nm_output
	for raw in strings.split_lines_iterator(&rest) {
		line := strings.trim_space(raw)
		if line == "" { continue }
		last_colon := strings.last_index_byte(line, ':')
		if last_colon <= 0 { continue }
		sym_fields := strings.fields(line[last_colon + 1:], context.temp_allocator)
		if len(sym_fields) == 0 || sym_fields[len(sym_fields) - 1] != symbol { continue }
		left := line[:last_colon]
		prev_colon := strings.last_index_byte(left, ':')
		if prev_colon < 0 || prev_colon + 1 >= len(left) { continue }
		member := strings.trim_space(left[prev_colon + 1:])
		if member == "" || slice.contains(out[:], member) { continue }
		append(&out, strings.clone(member, allocator))
	}
	return out[:]
}

// The features of a `-features:` value ("text,mermaid,vt"), each one of NATIVE_FEATURES or VT_PART, in their order
// (vt last); why not.
native_features :: proc(text: string) -> (features: []string, why: string) {
	out := make([dynamic]string, context.temp_allocator)
	asked := strings.split(text, ",", context.temp_allocator)
	for a in asked {
		f := strings.trim_space(a)
		if f == "" || f == VT_PART { continue }
		if !slice.contains(NATIVE_FEATURES[:], f) { return nil, fmt.tprintf("no part %q of the native library (%s, %s)", f, strings.join(NATIVE_FEATURES[:], ", ", context.temp_allocator), VT_PART) }
	}
	for f in NATIVE_FEATURES { for a in asked { if strings.trim_space(a) == f { append(&out, f); break } } }
	for a in asked { if strings.trim_space(a) == VT_PART { append(&out, VT_PART); break } }
	if len(out) == 0 { return nil, "no part of the native library asked" }
	return out[:], ""
}

// Whether every feature in `features` is included in this OS's default archive (`NATIVE_DEFAULT`).
@(private = "file")
features_in_default :: proc(features: []string) -> bool {
	defaults := strings.split(NATIVE_DEFAULT, ",", context.temp_allocator)
	for f in features {
		if !slice.contains(defaults, f) { return false }
	}
	return true
}

// Installs a verified prebuilt library from `src_lib` into `dst_file` and writes `stamp_value` to `stamp_file`.
@(private = "file")
install_prebuilt_lib :: proc(src_lib, dst_out, dst_file, stamp_file, stamp_value: string) -> string {
	_ = os.make_directory_all(dst_out)
	_ = os.remove(dst_file)
	if os.copy_file(dst_file, src_lib) != nil { return fmt.tprintf("%s cannot be copied from %s", dst_file, src_lib) }
	if !toolbox.write_stamp(stamp_file, stamp_value) { return fmt.tprintf("%s cannot be written", stamp_file) }
	return ""
}

// Checks a prebuilt directory (either `<dir>/lib/<lib>` + `<dir>/lib/<stamp_name>` or `<dir>/<lib>` + `<dir>/<stamp_name>`)
// against `expected_src_stamp`. Returns the matching library path and true if valid.
prebuilt_dir_match :: proc(dir, lib_name, expected_src_stamp: string, stamp_name := RUST_STAMP) -> (lib_path: string, ok: bool) {
	candidates := [2][2]string{
		{join({dir, "lib", lib_name}), join({dir, "lib", stamp_name})},
		{join({dir, lib_name}), join({dir, stamp_name})},
	}
	for c in candidates {
		if toolbox.stamp_holds(c[0], c[1], expected_src_stamp) {
			return c[0], true
		}
	}
	return "", false
}

// Verifies an already-downloaded prebuilt archive at `archive_path` against `expected_sha` and `expected_src_stamp`,
// extracts it into a temporary directory, and installs `<lib_name>` into `dst_out`/`dst_file`.
// Returns "" on success, else why it was rejected.
install_verified_native_archive :: proc(archive_path, expected_sha, expected_src_stamp, lib_name, dst_out, dst_file, stamp_file, stamp_value: string, stamp_name := RUST_STAMP) -> string {
	got_sha, sha_ok := toolbox.sha256_file(archive_path)
	if !sha_ok || got_sha != expected_sha {
		return fmt.tprintf("SHA-256 mismatch (%s, expected %s)", got_sha, expected_sha)
	}
	unpack, uerr := unique_temp_dir("gt-native-unpack")
	if uerr != nil { return fmt.tprintf("cannot create temp dir: %v", uerr) }
	defer _ = os.remove_all(unpack)
	extracted := false
	if strings.has_suffix(archive_path, ".zip") {
		extracted = unzip(archive_path, unpack)
	} else {
		extracted = toolbox.run({toolbox.system_program("tar"), "-xzf", archive_path, "-C", unpack})
	}
	if !extracted { return "archive extraction failed" }
	pre_lib, matched := prebuilt_dir_match(unpack, lib_name, expected_src_stamp, stamp_name)
	if !matched { return fmt.tprintf("%s mismatch with what this checkout builds", stamp_name) }
	return install_prebuilt_lib(pre_lib, dst_out, dst_file, stamp_file, stamp_value)
}

// Best-effort download helper without --retry-all-errors so HTTP 404 on an unreleased version fails immediately.
fetch_optional_file :: proc(url, dst: string) -> bool {
	curl := toolbox.system_program("curl")
	if toolbox.run({curl, "-fsSL", "--connect-timeout", "10", "--max-time", "120", "-o", dst, url}) {
		return true
	}
	return toolbox.download_through_api(url, dst, quiet = true)
}

// Attempts to download, verify (SHA-256 + STAMP), and install the prebuilt gt_native archive for the current
// toolkit release version (`src/ui/version.odin`). Returns true if installed, else false and a short reason.
@(private = "file")
try_fetch_release_native :: proc(root, out, file, stamp_file, asked, full_stamp, src_stamp: string) -> (ok: bool, reason: string) {
	return fetch_release_archive(root, NATIVE_ARCHIVE_NAME, NATIVE_LIB_FILE, RUST_STAMP, src_stamp, out, file, stamp_file, full_stamp, fmt.tprintf("%s (%s)", NATIVE_NAME, asked))
}

// Downloads `archive_name` of the release tagged with the checkout's version, checks its .sha256 and the stamp
// `stamp_name` it holds against `src_stamp`, and installs `lib_name` from it as `file` with `stamp_value` in `stamp_file`.
// `what`: the library, as the log names it.
fetch_release_archive :: proc(root, archive_name, lib_name, stamp_name, src_stamp, out, file, stamp_file, stamp_value, what: string) -> (ok: bool, reason: string) {
	version, vwhy := toolkit_version(root)
	if vwhy != "" || version == "" { return false, "toolkit version unreadable" }
	base := strings.trim_space(os.get_env(NATIVE_RELEASE_URL_ENV, context.temp_allocator))
	if base == "" { base = NATIVE_RELEASE_URL_DEFAULT }
	base = strings.trim_right(base, "/")
	archive_url := fmt.tprintf("%s/v%s/%s", base, version, archive_name)
	sha_url := fmt.tprintf("%s.sha256", archive_url)

	work, werr := unique_temp_dir("gt-native-dl")
	if werr != nil { return false, "temp dir failed" }
	defer _ = os.remove_all(work)

	sha_path := join({work, fmt.tprintf("%s.sha256", archive_name)})
	if !fetch_optional_file(sha_url, sha_path) {
		return false, fmt.tprintf("v%s %s.sha256 not found", version, archive_name)
	}
	sha_bytes, rerr := os.read_entire_file(sha_path, context.temp_allocator)
	if rerr != nil { return false, "cannot read checksum file" }
	expected_sha, sha_valid := parse_sha256_line(string(sha_bytes))
	if !sha_valid { return false, "invalid checksum file" }

	archive_path := join({work, archive_name})
	if !fetch_optional_file(archive_url, archive_path) {
		return false, fmt.tprintf("v%s %s download failed", version, archive_name)
	}
	if why := install_verified_native_archive(archive_path, expected_sha, src_stamp, lib_name, out, file, stamp_file, stamp_value, stamp_name); why != "" {
		return false, why
	}
	fmt.printfln("%s fetched from release v%s", what, version)
	return true, ""
}

// The native library with every part of this system (NATIVE_DEFAULT): what the toolkit's examples, tests and CI link.
build_native_default :: proc(root: string) -> string {
	features, why := native_features(NATIVE_DEFAULT)
	if why != "" { return why }
	return build_native_lib(root, features, false)
}

// Builds or fetches native/gt with `features` into build/native/gt_native.lib (Windows) or build/native/libgt_native.a
// (elsewhere). Resolution order:
//   1. GT_NATIVE_PREBUILT directory (Nix .#native), verified against current native/ source STAMP.
//   2. Existing local build/native library whose STAMP matches.
//   3. Prebuilt GitHub Release archive (verified by .sha256 and extracted STAMP), unless force, GT_NATIVE_BUILD_LOCAL=1,
//      or an explicit non-release `-profile:` is given.
//   4. Local cargo build (`profile`, else GT_NATIVE_PROFILE, else `fallback_profile`, else "release").
build_native_lib :: proc(root: string, features: []string, force: bool, profile := "", fallback_profile := "", allow_fetch := true) -> string {
	crates := make([dynamic]string, context.temp_allocator)
	for c in NATIVE_CRATES { append(&crates, join({root, c})) }
	crate, out := join({root, NATIVE_CRATE}), join({root, NATIVE_OUT})
	asked := strings.join(features, ",", context.temp_allocator)
	explicit_prof := native_profile(profile)
	build_prof := native_profile(profile, fallback_profile)
	stamp_extra := explicit_prof == "release" ? asked : fmt.tprintf("%s|%s", asked, explicit_prof)
	full_stamp, ok := rust_stamp(crates[:], BUILD_STEPS_SOURCE, stamp_extra)
	if !ok { return fmt.tprintf("the sources of %s cannot be read", crate) }
	build_stamp_extra := build_prof == "release" ? asked : fmt.tprintf("%s|%s", asked, build_prof)
	build_stamp, _ := rust_stamp(crates[:], BUILD_STEPS_SOURCE, build_stamp_extra)
	src_stamp, src_ok := rust_stamp(crates[:], "", NATIVE_DEFAULT)
	src_prof_extra := build_prof == "release" ? NATIVE_DEFAULT : fmt.tprintf("%s|%s", NATIVE_DEFAULT, build_prof)
	src_prof_stamp, src_prof_ok := rust_stamp(crates[:], "", src_prof_extra)
	can_use_default_prebuilt := src_ok && features_in_default(features)

	stamp_file := join({out, RUST_STAMP})
	file := join({out, NATIVE_LIB_FILE})

	// 1. Prebuilt directory (Nix store .#native via GT_NATIVE_PREBUILT).
	if !force && can_use_default_prebuilt && explicit_prof == "release" {
		if prebuilt := strings.trim_space(os.get_env(NATIVE_PREBUILT_ENV, context.temp_allocator)); prebuilt != "" {
			if pre_lib, matched := prebuilt_dir_match(prebuilt, NATIVE_LIB_FILE, src_stamp); matched {
				if why := install_prebuilt_lib(pre_lib, out, file, stamp_file, full_stamp); why != "" { return why }
				fmt.printfln("%s (%s) reused from %s", NATIVE_NAME, asked, prebuilt)
				return ""
			}
		}
	}

	// 2. Existing local build/native library with matching STAMP.
	if !force {
		if toolbox.stamp_holds(file, stamp_file, full_stamp) ||
			toolbox.stamp_holds(file, stamp_file, build_stamp) ||
			(src_prof_ok && can_use_default_prebuilt && toolbox.stamp_holds(file, stamp_file, src_prof_stamp)) ||
			(explicit_prof == "release" && can_use_default_prebuilt && toolbox.stamp_holds(file, stamp_file, src_stamp)) {
			fmt.printfln("%s (%s) up to date in %s", NATIVE_NAME, asked, out)
			return ""
		}
	}

	// 3. GitHub Release prebuilt archive (verified by SHA-256 and extracted STAMP).
	build_local := strings.trim_space(os.get_env(NATIVE_BUILD_LOCAL_ENV, context.temp_allocator)) != ""
	if !force && allow_fetch && !build_local && explicit_prof == "release" && can_use_default_prebuilt {
		if fetched, reason := try_fetch_release_native(root, out, file, stamp_file, asked, full_stamp, src_stamp); fetched {
			return ""
		} else {
			fmt.printfln("%s: prebuilt release unavailable (%s); building locally with cargo (%s)", NATIVE_NAME, reason, build_prof)
		}
	}

	// 4. Local cargo build.
	cargo := make([dynamic]string, context.temp_allocator)
	append(&cargo, "cargo", "build")
	if build_prof == "release" {
		append(&cargo, "--release")
	} else {
		append(&cargo, "--profile", build_prof)
	}
	append(&cargo, "--locked", "--lib", "--manifest-path", join({crate, "Cargo.toml"}), "--target-dir", join({out, "target"}), "--no-default-features", "--features", asked)

	when ODIN_OS != .Windows {
		if !toolbox.run(cargo[:]) { return "cargo build failed" }
		_ = os.make_directory_all(out)
		_ = os.remove(file)
		if os.copy_file(file, join({out, "target", build_prof, NATIVE_LIB_FILE})) != nil { return fmt.tprintf("%s cannot be written", file) }
		if !toolbox.write_stamp(stamp_file, src_prof_ok && can_use_default_prebuilt ? src_prof_stamp : build_stamp) { return fmt.tprintf("%s cannot be written", stamp_file) }
		fmt.printfln("built %s (%s, profile %s)", file, asked, build_prof)
		return ""
	} else {
		if _, code := toolbox.capture({"cargo", "--version"}); code != 0 { return "cargo not found: install Rust with rustup (stable, x86_64-pc-windows-msvc)" }

		target := join({out, "target"})
		began := time.tick_now()
		// (the static C runtime, as Odin's programs link it: libwebp's C, compiled by the cc crate, otherwise asks for
		// the DLL's __imp_malloc and the like, which no Odin program links)
		static_crt := make([dynamic]string, context.temp_allocator)
		append(&static_crt, ..cargo[:])
		append(&static_crt, "--config", fmt.tprintf("target.%s.rustflags=['-C','target-feature=+crt-static']", RUST_TARGET))
		if !toolbox.run(static_crt[:]) { return "cargo build failed" }
		_ = os.make_directory_all(out)
		if os.copy_file(file, join({target, build_prof, NATIVE_LIB_FILE})) != nil { return fmt.tprintf("%s cannot be written", file) }

		sysroot, rustc_code := toolbox.capture({"rustc", "--print", "sysroot"})
		if rustc_code != 0 { return "rustc --print sysroot failed" }
		bin := join({strings.trim_space(sysroot), "lib", "rustlib", RUST_TARGET, "bin"})
		if !os.exists(join({bin, "llvm-objcopy.exe"})) && !toolbox.run({"rustup", "component", "add", "llvm-tools"}) { return "rustup component add llvm-tools failed" }
		ar, nm, objcopy := join({bin, "llvm-ar.exe"}), join({bin, "llvm-nm.exe"}), join({bin, "llvm-objcopy.exe"})
		work := join({out, "rename"})
		_ = os.remove_all(work)
		_ = os.make_directory_all(work)
		nm_out, nm_code := toolbox.capture({nm, "--defined-only", "-A", file})
		if nm_code != 0 { return "llvm-nm failed" }
		members := archive_symbol_members(nm_out, "rust_eh_personality")
		if len(members) == 0 { return fmt.tprintf("%s.lib: no object defining rust_eh_personality was found", NATIVE_NAME) }
		for member in members {
			if !toolbox.run({ar, "x", file, member}, {dir = work}) { return "llvm-ar x failed" }
			if !toolbox.run({objcopy, fmt.tprintf("--redefine-sym=rust_eh_personality=%s", NATIVE_SYMBOL), member}, {dir = work}) { return "llvm-objcopy failed" }
			if !toolbox.run({ar, "r", file, member}, {dir = work}) { return "llvm-ar failed" }
		}
		_ = os.remove_all(work)
		if !toolbox.write_stamp(stamp_file, src_prof_ok && can_use_default_prebuilt ? src_prof_stamp : build_stamp) { return fmt.tprintf("%s cannot be written", stamp_file) }
		size: i64
		if fi, err := os.stat(file, context.temp_allocator); err == nil { size = fi.size }
		fmt.printfln("built %s (%.1f MB, profile %s) in %.1f s", file, f64(size) / BYTES_PER_MB, build_prof, time.duration_seconds(time.tick_since(began)))
		return ""
	}
}

// native_package [-out:dir] [-pack-only]: builds gt_native with full release profile (unless -pack-only, which packages
// an already-built build/native/<lib> such as one compiled in debian:bookworm) and packs <out>/gt-native-<os>-x64.<ext>
// (containing the static library and canonical source STAMP) plus <archive>.sha256.
run_native_package :: proc(args: []string) -> string {
	root := toolkit_root()
	out := toolbox.flag_value(args, "out", join({root, NATIVE_PACKAGE_OUT_DEFAULT}))
	pack_only := toolbox.has_flag(args, "pack-only")
	if !pack_only {
		features, fwhy := native_features(NATIVE_DEFAULT)
		if fwhy != "" { return fwhy }
		if why := build_native_lib(root, features, force = false, profile = "release", allow_fetch = false); why != "" { return why }
	}
	lib_path := join({root, NATIVE_OUT, NATIVE_LIB_FILE})
	if !os.exists(lib_path) { return fmt.tprintf("%s is missing", lib_path) }
	src_stamp, ok := native_source_stamp(root)
	if !ok { return "native source stamp cannot be computed" }
	return pack_archive(out, NATIVE_ARCHIVE_NAME, lib_path, NATIVE_LIB_FILE, RUST_STAMP, src_stamp)
}

// Packs the library at `lib_path` (as `lib_name`) and a file `stamp_name` that holds `stamp` into <out>/<archive_name>
// (a zip on Windows, a .tar.gz elsewhere), and its SHA-256 into <archive>.sha256 beside it.
pack_archive :: proc(out, archive_name, lib_path, lib_name, stamp_name, stamp: string) -> string {
	_ = os.make_directory_all(out)
	stage, serr := unique_temp_dir("gt-native-stage")
	if serr != nil { return fmt.tprintf("cannot create staging dir: %v", serr) }
	defer _ = os.remove_all(stage)

	if os.copy_file(join({stage, lib_name}), lib_path) != nil { return fmt.tprintf("cannot stage %s", lib_name) }
	if !toolbox.write_if_changed(join({stage, stamp_name}), fmt.tprintf("%s\n", stamp)) { return fmt.tprintf("cannot stage %s", stamp_name) }

	archive_path := join({out, archive_name})
	_ = os.remove(archive_path)
	when ODIN_OS == .Windows {
		if !toolbox.run({toolbox.system_program("tar"), "-a", "-cf", archive_path, "-C", stage, lib_name, stamp_name}) {
			return fmt.tprintf("cannot pack %s", archive_path)
		}
	} else {
		if !toolbox.run({toolbox.system_program("tar"), "-czf", archive_path, "-C", stage, lib_name, stamp_name}) {
			return fmt.tprintf("cannot pack %s", archive_path)
		}
	}
	sha, sha_ok := toolbox.sha256_file(archive_path)
	if !sha_ok { return fmt.tprintf("cannot hash %s", archive_path) }
	sha_path := fmt.tprintf("%s.sha256", archive_path)
	if !toolbox.write_if_changed(sha_path, fmt.tprintf("%s  %s\n", sha, archive_name)) {
		return fmt.tprintf("cannot write %s", sha_path)
	}
	fmt.printfln("packed %s (%s)", archive_path, sha)
	return ""
}
