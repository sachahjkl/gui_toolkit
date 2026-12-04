package tk

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import toolbox "../../src/toolbox"

// Shokado, the shader compiler (src/md/infrastructure/shaders.md): tools/shaders runs its bto-c, skd-link and skd-llc. In the
// Nix shell they are the flake's, built from the source release (SHOKADO_STD names its standard library); elsewhere they are
// the same release's build for this system, pinned here and unpacked into build/shokado by fetch_shokado.
SHOKADO_VERSION :: "0.1.0-alpha"
SHOKADO_DEST :: "build/shokado"
SHOKADO_STD_ENV :: "SHOKADO_STD"
SHOKADO_EXTRACT :: "shokado-extract"
SHOKADO_VERSION_FILE :: "VERSION"
SHOKADO_STD_FILE :: "std.sbc"
SHOKADO_TOOL_MODE :: os.Permissions_Read_All + os.Permissions_Execute_All + {.Write_User}

when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	SHOKADO_SUPPORTED :: true
	@(rodata) SHOKADO_ZIP := Pinned{"shokado-0.1.0-alpha-x86_64-windows.zip", "https://github.com/user-attachments/files/35647123/shokado-0.1.0-alpha-x86_64-windows.zip", "81730369f3741247668efe690a8b26d309af23b9a836b45027469d94fa12536b"}
	SHOKADO_EXE :: ".exe"
	@(rodata) SHOKADO_FILES := [?]Pinned {
		{name = "bto-c.exe", sha256 = "3e8c8aa7bdf70b670af44ae4279d2b0fb2a2bd387ee181c1506b04e253afccfc"},
		{name = "skd-link.exe", sha256 = "61d1a9bb03668eb90365eeca1ee64f20159731f510e2777bf0dea591816e96a1"},
		{name = "skd-llc.exe", sha256 = "b87cc100433dde111340c06a5daa5a5c3c6c7da03f03ac158910098ba2c45e39"},
		{name = "std.sbc", sha256 = "dcec48618570cfcee92dbcbc0636623e7cb5d82f1c521011af8d0214316f49c6"},
		{name = "COPYRIGHT", sha256 = "7677f89f2074cd81c7dc23f8cd9e3ce63b300ecfce8aed1c6f6a56af11f00e0c"},
		{name = "VERSION", sha256 = "60ed669ba94172c5f8a7e60859a7ebba4157ddf66ae713b7ea60d3dd258479c2"},
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	SHOKADO_SUPPORTED :: true
	@(rodata) SHOKADO_ZIP := Pinned{"shokado-0.1.0-alpha-x86_64-linux.zip", "https://github.com/user-attachments/files/35647124/shokado-0.1.0-alpha-x86_64-linux.zip", "b7603256257717f74fcf724f567c3140f8938acbc54657b3368e46883a11d012"}
	SHOKADO_EXE :: ""
	@(rodata) SHOKADO_FILES := [?]Pinned {
		{name = "bto-c", sha256 = "a4142d3b9d946efbd6c41057039fd6762adbc1724eea241de0a0e4b715c4036f"},
		{name = "skd-link", sha256 = "099189af609b7389772cacb32a2dfb799537e1fc6b52b63da4f05eab18411b11"},
		{name = "skd-llc", sha256 = "8dc957d68ed7eda6015c4b401d6f2f2a29b8938f5bcc38d9ef3e677f4b710abf"},
		{name = "std.sbc", sha256 = "dcec48618570cfcee92dbcbc0636623e7cb5d82f1c521011af8d0214316f49c6"},
		{name = "COPYRIGHT", sha256 = "7677f89f2074cd81c7dc23f8cd9e3ce63b300ecfce8aed1c6f6a56af11f00e0c"},
		{name = "VERSION", sha256 = "60ed669ba94172c5f8a7e60859a7ebba4157ddf66ae713b7ea60d3dd258479c2"},
	}
} else {
	// Reject unsupported OS/arch instead of silently downloading Linux x86_64 binaries on macOS or ARM64.
	SHOKADO_SUPPORTED :: false
	@(rodata) SHOKADO_ZIP := Pinned{}
	SHOKADO_EXE :: ""
	@(rodata) SHOKADO_FILES := [0]Pinned{}
}

// The three tools and the standard library's bytecode.
Shokado :: struct {
	compiler, linker, generator: string,   // bto-c, skd-link, skd-llc
	std:                         string,   // std.sbc
}

// Resolves Shokado from a SHOKADO_STD path and a PATH string: verifies std exists, checks VERSION, and prefers
// <std_dir>/../../bin (and <std_dir>) ahead of PATH so tools match the exact installation named by SHOKADO_STD.
shokado_from_std :: proc(std, path_env: string) -> (s: Shokado, why: string) {
	if !os.is_file(std) {
		return {}, fmt.tprintf("%s=%q does not exist or is not a file", SHOKADO_STD_ENV, std)
	}
	std_dir := dir_of_file(std)
	version, ok := read_text(join({std_dir, SHOKADO_VERSION_FILE}))
	if !ok || strings.trim_space(version) != SHOKADO_VERSION {
		return {}, fmt.tprintf("%s is not Shokado %s (its VERSION says %q)", std, SHOKADO_VERSION, strings.trim_space(version))
	}
	sibling_bin, _ := filepath.clean(join({std_dir, "..", "..", "bin"}), context.temp_allocator)
	tools: [3]string
	for name, i in ([3]string{"bto-c", "skd-link", "skd-llc"}) {
		exe_name := fmt.tprintf("%s%s", name, SHOKADO_EXE)
		if cand := join({sibling_bin, exe_name}); is_executable(cand) {
			tools[i] = cand
		} else if cand2 := join({std_dir, exe_name}); is_executable(cand2) {
			tools[i] = cand2
		} else {
			tools[i] = on_path(exe_name, path_env)
		}
		if tools[i] == "" { return {}, fmt.tprintf("%s is not beside %s or on the PATH", name, std) }
	}
	return {tools[0], tools[1], tools[2], std}, ""
}

// Shokado as tools/shaders runs it: the Nix shell's when SHOKADO_STD is set (its VERSION must be SHOKADO_VERSION), else the
// pinned release in <root>/build/shokado, fetched when it is not there as pinned.
shokado_find :: proc(root: string) -> (s: Shokado, why: string) {
	if std := os.get_env(SHOKADO_STD_ENV, context.temp_allocator); std != "" {
		return shokado_from_std(std, os.get_env("PATH", context.temp_allocator))
	}
	dest := join({root, SHOKADO_DEST})
	if why = fetch_shokado(dest, quiet = true); why != "" { return }
	tool :: proc(dest, name: string) -> string { return join({dest, fmt.tprintf("%s%s", name, SHOKADO_EXE)}) }
	return {tool(dest, "bto-c"), tool(dest, "skd-link"), tool(dest, "skd-llc"), join({dest, SHOKADO_STD_FILE})}, ""
}

// The release for this system in `dest`, each file checked against its SHA-256. Nothing is downloaded when they are there.
fetch_shokado :: proc(dest: string, quiet := false) -> string {
	when !SHOKADO_SUPPORTED {
		_ = dest
		_ = quiet
		return fmt.tprintf("no pinned Shokado build for %v/%v (build Shokado locally and set %s)", ODIN_OS, ODIN_ARCH, SHOKADO_STD_ENV)
	} else {
		if files_as_pinned(dest, SHOKADO_FILES[:]) {
			if !quiet { fmt.printfln("Shokado %s: %s is as pinned", SHOKADO_VERSION, dest) }
			return ""
		}
		zip := join({temp_folder(), SHOKADO_ZIP.name})
		if why := toolbox.download_pinned(SHOKADO_ZIP.url, zip, SHOKADO_ZIP.sha256); why != "" { return why }
		x, xerr := unique_temp_dir(SHOKADO_EXTRACT)
		if xerr != nil { return fmt.tprintf("cannot create temp dir %s: %v", x, xerr) }
		defer _ = os.remove_all(x)
		if !unzip(zip, x) { return "the Shokado archive cannot be unpacked" }
		if err := os.make_directory_all(dest); err != nil && err != .Exist { return fmt.tprintf("cannot create %s: %v", dest, err) }
		for f in SHOKADO_FILES {
			src := find_file(x, f.name, "")
			if src == "" { return fmt.tprintf("%s is not in the Shokado archive", f.name) }
			out := join({dest, f.name})
			if why := install_pinned_file(src, out, f.sha256, executable = is_shokado_tool(f.name)); why != "" { return why }
		}
		fmt.printfln("Shokado %s installed in %s", SHOKADO_VERSION, dest)
		return ""
	}
}

@(private = "file")
is_shokado_tool :: proc(name: string) -> bool {
	return strings.has_prefix(name, "bto-") || strings.has_prefix(name, "skd-")
}

// Every file of `files` in `dir`, with its pinned SHA-256 (and on Unix, executable permission on tool binaries, restored if lost).
files_as_pinned :: proc(dir: string, files: []Pinned) -> bool {
	for f in files {
		path := join({dir, f.name})
		if sum, ok := toolbox.sha256_file(path); !ok || sum != f.sha256 { return false }
		when ODIN_OS != .Windows {
			if is_shokado_tool(f.name) {
				fi, err := os.stat(path, context.temp_allocator)
				if err != nil || fi.type != .Regular { return false }
				if .Execute_User not_in fi.mode {
					if os.chmod(path, SHOKADO_TOOL_MODE) != nil { return false }
				}
			}
		}
	}
	return true
}

// Whether `path` resolves to a regular file (and has execute permission on Unix).
@(private = "file")
is_executable :: proc(path: string) -> bool {
	fi, err := os.stat(path, context.temp_allocator)
	if err != nil || fi.type != .Regular { return false }
	when ODIN_OS != .Windows {
		return fi.mode & os.Permissions_Execute_All != {}
	}
	return true
}

// The first executable regular file `name` in a folder of `path_env` ("": none).
@(private = "file")
on_path :: proc(name, path_env: string) -> string {
	sep :: ";" when ODIN_OS == .Windows else ":"
	for dir in strings.split(path_env, sep, context.temp_allocator) {
		if dir == "" { continue }
		path := join({dir, name})
		if is_executable(path) { return path }
	}
	return ""
}

@(private = "file")
dir_of_file :: proc(path: string) -> string {
	i := strings.last_index_any(path, "/\\")
	return i < 0 ? "." : path[:i]
}
