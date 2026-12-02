// The Rust parts, built with cargo: the static library of native/ (the text backend, the AccessKit adapter, Mermaid, libwebp).
// Every crate is pinned by exact version in its Cargo.toml and by SHA-256 in its Cargo.lock (--locked); the stable
// toolchain of rustup (x86_64-pc-windows-msvc).
package tk

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import toolbox "../../src/toolbox"
@(require) import "core:time"   // (the build's timing is Windows')

// The toolkit's native library, native/gt: the parts asked (its cargo features: text, mermaid, a11y, webp) in one static library
// with one copy of Rust's standard library. An application may link other Rust static libraries (Wren: its image decoders,
// Wasmtime); each carries its own standard library and all define the unmangled rust_eh_personality, so ours is renamed in
// the object that defines it (with fat LTO, the crate's single object) and they link together.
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
// Optional prebuilt Linux native library directory (e.g. Nix package .#native: <dir>/lib/libgt_native.a + <dir>/lib/STAMP).
NATIVE_PREBUILT_ENV :: "GT_NATIVE_PREBUILT"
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

// Resolves the cargo profile for build_native: explicit flag, else GT_NATIVE_PROFILE, else "release".
native_profile :: proc(profile: string) -> string {
	if profile != "" { return profile }
	if env := strings.trim_space(os.get_env(NATIVE_PROFILE_ENV, context.temp_allocator)); env != "" { return env }
	return "release"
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

// The features of a `-features:` value ("text,mermaid"), each one of NATIVE_FEATURES, in their order; why not.
native_features :: proc(text: string) -> (features: []string, why: string) {
	out := make([dynamic]string, context.temp_allocator)
	asked := strings.split(text, ",", context.temp_allocator)
	for a in asked {
		f := strings.trim_space(a)
		if f == "" { continue }
		if !slice.contains(NATIVE_FEATURES[:], f) { return nil, fmt.tprintf("no part %q of the native library (%s)", f, strings.join(NATIVE_FEATURES[:], ", ", context.temp_allocator)) }
	}
	for f in NATIVE_FEATURES { for a in asked { if strings.trim_space(a) == f { append(&out, f); break } } }
	if len(out) == 0 { return nil, "no part of the native library asked" }
	return out[:], ""
}

// The native library with every part of this system (NATIVE_DEFAULT): what the toolkit's examples, tests and CI link.
build_native_default :: proc(root: string) -> string {
	features, why := native_features(NATIVE_DEFAULT)
	if why != "" { return why }
	return build_native_lib(root, features, false)
}

// Builds native/gt with `features` into build/native/gt_native.lib (Windows) or build/native/libgt_native.a (elsewhere), unless
// its stamp says it is up to date (`force`: always). `profile`: cargo profile ("release" default, or "ci" for fast
// non-LTO builds). On Linux, if GT_NATIVE_PREBUILT points to a matching prebuilt package (such as `nix build .#native`),
// its library is reused without invoking cargo. On Linux the symbol is not renamed: programs link with --allow-multiple-definition.
build_native_lib :: proc(root: string, features: []string, force: bool, profile := "") -> string {
	crates := make([dynamic]string, context.temp_allocator)
	for c in NATIVE_CRATES { append(&crates, join({root, c})) }
	crate, out := join({root, NATIVE_CRATE}), join({root, NATIVE_OUT})
	asked := strings.join(features, ",", context.temp_allocator)
	prof := native_profile(profile)
	stamp_extra := prof == "release" ? asked : fmt.tprintf("%s|%s", asked, prof)
	stamp, ok := rust_stamp(crates[:], BUILD_STEPS_SOURCE, stamp_extra)
	if !ok { return fmt.tprintf("the sources of %s cannot be read", crate) }
	stamp_file := join({out, RUST_STAMP})
	cargo := make([dynamic]string, context.temp_allocator)
	append(&cargo, "cargo", "build")
	if prof == "release" {
		append(&cargo, "--release")
	} else {
		append(&cargo, "--profile", prof)
	}
	append(&cargo, "--locked", "--lib", "--manifest-path", join({crate, "Cargo.toml"}), "--target-dir", join({out, "target"}), "--no-default-features", "--features", asked)
	when ODIN_OS != .Windows {
		name := fmt.tprintf("lib%s.a", NATIVE_NAME)
		file := join({out, name})
		src_stamp, src_ok := rust_stamp(crates[:], "", NATIVE_DEFAULT)
		if !force && (toolbox.stamp_holds(file, stamp_file, stamp) || (prof == "release" && src_ok && toolbox.stamp_holds(file, stamp_file, src_stamp))) {
			fmt.printfln("%s (%s) up to date in %s", NATIVE_NAME, asked, out)
			return ""
		}
		if !force && src_ok {
			if prebuilt := strings.trim_space(os.get_env(NATIVE_PREBUILT_ENV, context.temp_allocator)); prebuilt != "" {
				pre_lib := join({prebuilt, "lib", name})
				pre_stamp := join({prebuilt, "lib", RUST_STAMP})
				if toolbox.stamp_holds(pre_lib, pre_stamp, src_stamp) {
					_ = os.make_directory_all(out)
					_ = os.remove(file)
					if os.copy_file(file, pre_lib) != nil { return fmt.tprintf("%s cannot be copied from %s", file, pre_lib) }
					if !toolbox.write_stamp(stamp_file, stamp) { return fmt.tprintf("%s cannot be written", stamp_file) }
					fmt.printfln("%s (%s) reused from %s", NATIVE_NAME, asked, prebuilt)
					return ""
				}
			}
		}
		if !toolbox.run(cargo[:]) { return "cargo build failed" }
		_ = os.make_directory_all(out)
		_ = os.remove(file)
		if os.copy_file(file, join({out, "target", prof, name})) != nil { return fmt.tprintf("%s cannot be written", file) }
		if !toolbox.write_stamp(stamp_file, stamp) { return fmt.tprintf("%s cannot be written", stamp_file) }
		fmt.printfln("built %s (%s, profile %s)", file, asked, prof)
		return ""
	} else {
		file := join({out, fmt.tprintf("%s.lib", NATIVE_NAME)})
		if !force && toolbox.stamp_holds(file, stamp_file, stamp) {
			fmt.printfln("%s (%s) up to date in %s", NATIVE_NAME, asked, out)
			return ""
		}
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
		if os.copy_file(file, join({target, prof, fmt.tprintf("%s.lib", NATIVE_NAME)})) != nil { return fmt.tprintf("%s cannot be written", file) }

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
		if os.write_entire_file(stamp_file, stamp) != nil { return fmt.tprintf("%s cannot be written", stamp_file) }
		size: i64
		if fi, err := os.stat(file, context.temp_allocator); err == nil { size = fi.size }
		fmt.printfln("built %s (%.1f MB, profile %s) in %.1f s", file, f64(size) / BYTES_PER_MB, prof, time.duration_seconds(time.tick_since(began)))
		return ""
	}
}
