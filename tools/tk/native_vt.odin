// libghostty-vt, Ghostty's terminal emulation: the part `vt` of the native library (gt:vt). It is a static library of
// its own beside gt_native: Zig builds it, not cargo, from Ghostty's source at the commit of its tag vt-1.0.0, with Zig
// pinned by version and SHA-256. Zig and Ghostty's source are fetched into build/vt, and nowhere else. Its stamp is the
// pin itself (VT_STAMP): no source of it is in this repository. See src/md/infrastructure/native-library.md.
package tk

import "core:fmt"
import "core:os"
import "core:strings"
import toolbox "../../src/toolbox"

// The part's name in -features: (toolbox.Feature.Vt asks for it).
VT_PART :: "vt"
GHOSTTY_COMMIT :: "0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec"
GHOSTTY_REMOTE :: "https://github.com/ghostty-org/ghostty.git"
ZIG_VERSION    :: "0.17.0"
// Where Zig, Ghostty's source and Zig's cache of Ghostty's packages go (relative to the toolkit's root).
VT_WORK   :: "build/vt"
VT_SOURCE :: VT_WORK + "/ghostty"
// Beside the library in build/native, in the Nix package and in the release archive.
VT_STAMP_FILE :: "VT_STAMP"

when ODIN_OS == .Windows {
	VT_LIB_FILE     :: "ghostty-vt-static.lib"
	VT_TARGET       :: "x86_64-windows-msvc"
	VT_ARCHIVE_NAME :: "gt-vt-windows-x64.zip"
	ZIG_SYSTEM      :: "windows"
	ZIG_ARCHIVE     :: ".zip"
	ZIG_SHA256      :: "b5663f69581dcf391293fbf16c06cb80d81d806545ce618b4d0bab7f0eb8c428"
} else {
	VT_LIB_FILE     :: "libghostty-vt.a"
	VT_TARGET       :: "x86_64-linux-gnu"
	VT_ARCHIVE_NAME :: "gt-vt-linux-x64.tar.gz"
	ZIG_SYSTEM      :: "linux"
	ZIG_ARCHIVE     :: ".tar.xz"
	ZIG_SHA256      :: "1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026"
}
ZIG_NAME :: "zig-x86_64-" + ZIG_SYSTEM + "-" + ZIG_VERSION
// What the library is made of: the source's commit, the compiler, the target and the mode. flake.nix writes the same.
VT_STAMP :: "ghostty " + GHOSTTY_COMMIT + " zig " + ZIG_VERSION + " " + VT_TARGET + " ReleaseFast"

// The build of libghostty-vt. ReleaseFast: a debug build of it is very slow. The target: the ABI of the linker Odin uses
// (on Linux, Zig's own glibc headers: the archive does not depend on the build machine's glibc).
vt_build_command :: proc(zig: string) -> []string {
	cmd := make([]string, 5, context.temp_allocator)
	cmd[0], cmd[1], cmd[2], cmd[3], cmd[4] = zig, "build", "-Demit-lib-vt=true", "-Doptimize=ReleaseFast", "-Dtarget=" + VT_TARGET
	return cmd
}

// Every package Ghostty's build may need, fetched before the build: Zig 0.17.0's build runner crashed at random while it
// fetched lazy packages during a build on a cold cache (Tower's releases, on Linux and Windows); with every package
// fetched first, the build fetches nothing.
vt_fetch_command :: proc(zig: string) -> []string {
	cmd := make([]string, 3, context.temp_allocator)
	cmd[0], cmd[1], cmd[2] = zig, "build", "--fetch=all"
	return cmd
}

// Builds or fetches libghostty-vt into build/native/<VT_LIB_FILE> with VT_STAMP beside it. Resolution order, as
// build_native_lib's:
//   1. GT_NATIVE_PREBUILT (the Nix package .#native holds lib/<VT_LIB_FILE> and lib/VT_STAMP) when its stamp is VT_STAMP.
//   2. build/native's library when its stamp is VT_STAMP.
//   3. The release archive gt-vt-<os>-x64 of the checkout's version, checked by its .sha256 and its VT_STAMP, unless
//      `force`, GT_NATIVE_BUILD_LOCAL=1 or not `allow_fetch`.
//   4. Zig: Ghostty's source at GHOSTTY_COMMIT in build/vt/ghostty, Zig in build/vt.
build_vt_lib :: proc(root: string, force: bool, allow_fetch := true) -> string {
	out := join({root, NATIVE_OUT})
	file := join({out, VT_LIB_FILE})
	stamp_file := join({out, VT_STAMP_FILE})

	if !force {
		if prebuilt := strings.trim_space(os.get_env(NATIVE_PREBUILT_ENV, context.temp_allocator)); prebuilt != "" {
			if lib, matched := prebuilt_dir_match(prebuilt, VT_LIB_FILE, VT_STAMP, VT_STAMP_FILE); matched {
				if why := vt_install(lib, out, file, stamp_file); why != "" { return why }
				fmt.printfln("libghostty-vt reused from %s", prebuilt)
				return ""
			}
		}
		if toolbox.stamp_holds(file, stamp_file, VT_STAMP) {
			fmt.printfln("libghostty-vt up to date in %s", out)
			return ""
		}
		build_local := strings.trim_space(os.get_env(NATIVE_BUILD_LOCAL_ENV, context.temp_allocator)) != ""
		if allow_fetch && !build_local {
			fetched, reason := fetch_release_archive(root, VT_ARCHIVE_NAME, VT_LIB_FILE, VT_STAMP_FILE, VT_STAMP, out, file, stamp_file, VT_STAMP, "libghostty-vt")
			if fetched { return "" }
			fmt.printfln("libghostty-vt: prebuilt release unavailable (%s); building it with Zig", reason)
		}
	}
	return vt_zig_build(root, out, file, stamp_file)
}

@(private = "file")
vt_install :: proc(lib, out, file, stamp_file: string) -> string {
	_ = os.make_directory_all(out)
	_ = os.remove(file)
	if os.copy_file(file, lib) != nil { return fmt.tprintf("%s cannot be copied from %s", file, lib) }
	if !toolbox.write_stamp(stamp_file, VT_STAMP) { return fmt.tprintf("%s cannot be written", stamp_file) }
	return ""
}

// Zig, checked against its SHA-256 before anything of it runs, in `work`.
@(private = "file")
fetch_zig :: proc(work: string) -> (zig: string, why: string) {
	zig = join({work, ZIG_NAME, "zig" + toolbox.EXE_SUFFIX})
	if os.exists(zig) { return zig, "" }
	archive := join({work, "zig" + ZIG_ARCHIVE})
	url := fmt.tprintf("https://ziglang.org/download/%s/%s%s", ZIG_VERSION, ZIG_NAME, ZIG_ARCHIVE)
	if w := toolbox.download_pinned(url, archive, ZIG_SHA256); w != "" { return "", fmt.tprintf("Zig: %s", w) }
	if !toolbox.run({toolbox.system_program("tar"), "-xf", archive, "-C", work}) { return "", fmt.tprintf("%s cannot be unpacked", archive) }
	_ = os.remove(archive)
	if !os.exists(zig) { return "", fmt.tprintf("%s has no %s", archive, zig) }
	return zig, ""
}

@(private = "file")
git_in :: proc(dir: string, args: ..string) -> bool {
	cmd := make([dynamic]string, context.temp_allocator)
	append(&cmd, "git", "-C", dir)
	append(&cmd, ..args)
	return toolbox.run(cmd[:])
}

@(private = "file")
vt_zig_build :: proc(root, out, file, stamp_file: string) -> string {
	work := join({root, VT_WORK})
	source := join({root, VT_SOURCE})
	if err := os.make_directory_all(work); err != nil && err != .Exist { return fmt.tprintf("%s cannot be made: %v", work, err) }
	work_abs, aerr := os.get_absolute_path(work, context.temp_allocator)
	if aerr != nil { return fmt.tprintf("%s: %v", work, aerr) }
	zig, zwhy := fetch_zig(work_abs)
	if zwhy != "" { return zwhy }
	if !os.exists(join({source, ".git"})) {
		_ = os.make_directory_all(source)
		if !git_in(source, "init", "-q") || !git_in(source, "remote", "add", "origin", GHOSTTY_REMOTE) { return fmt.tprintf("git cannot make %s", source) }
	}
	if !git_in(source, "fetch", "-q", "--depth", "1", "origin", GHOSTTY_COMMIT) { return fmt.tprintf("git cannot fetch Ghostty at %s", GHOSTTY_COMMIT) }
	if !git_in(source, "-c", "advice.detachedHead=false", "checkout", "-q", "--force", GHOSTTY_COMMIT) { return "git cannot check Ghostty out" }
	// (Zig's cache of the packages in build/vt too: nothing of the build goes outside build/)
	env := toolbox.env_with({"ZIG_GLOBAL_CACHE_DIR"}, fmt.tprintf("ZIG_GLOBAL_CACHE_DIR=%s/zig-cache", work_abs))
	if !toolbox.run(vt_fetch_command(zig), {dir = source, env = env, echo = true}) { return "zig build --fetch=all failed" }
	if !toolbox.run(vt_build_command(zig), {dir = source, env = env, echo = true}) { return "the Zig build of libghostty-vt failed" }
	built := find_file(join({source, "zig-out", "lib"}), VT_LIB_FILE, "")
	if built == "" { return fmt.tprintf("Zig made no %s", VT_LIB_FILE) }
	if why := vt_install(built, out, file, stamp_file); why != "" { return why }
	fmt.printfln("built %s (%s)", file, VT_STAMP)
	return ""
}

// vt_package [-out:dir]: libghostty-vt as a release publishes it (built here, never fetched), packed into
// <out>/gt-vt-<os>-x64.<ext> (the library and VT_STAMP) with its .sha256.
run_vt_package :: proc(args: []string) -> string {
	root := toolkit_root()
	out := toolbox.flag_value(args, "out", join({root, NATIVE_PACKAGE_OUT_DEFAULT}))
	if why := build_vt_lib(root, force = false, allow_fetch = false); why != "" { return why }
	return pack_archive(out, VT_ARCHIVE_NAME, join({root, NATIVE_OUT, VT_LIB_FILE}), VT_LIB_FILE, VT_STAMP_FILE, VT_STAMP)
}