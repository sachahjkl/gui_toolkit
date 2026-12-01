package tk

import "core:fmt"
import "core:os"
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

when ODIN_OS == .Windows {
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
} else {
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
}

// The three tools and the standard library's bytecode.
Shokado :: struct {
	compiler, linker, generator: string,   // bto-c, skd-link, skd-llc
	std:                         string,   // std.sbc
}

// Shokado as tools/shaders runs it: the Nix shell's when SHOKADO_STD is set (its VERSION must be SHOKADO_VERSION), else the
// pinned release in <root>/build/shokado, fetched when it is not there as pinned.
shokado_find :: proc(root: string) -> (s: Shokado, why: string) {
	if std := os.get_env(SHOKADO_STD_ENV, context.temp_allocator); std != "" {
		version, ok := read_text(join({dir_of_file(std), SHOKADO_VERSION_FILE}))
		if !ok || strings.trim_space(version) != SHOKADO_VERSION {
			return {}, fmt.tprintf("%s is not Shokado %s (its VERSION says %q)", std, SHOKADO_VERSION, strings.trim_space(version))
		}
		tools: [3]string
		for name, i in ([3]string{"bto-c", "skd-link", "skd-llc"}) {
			tools[i] = on_path(fmt.tprintf("%s%s", name, SHOKADO_EXE))
			if tools[i] == "" { return {}, fmt.tprintf("%s is not on the PATH (the Nix shell has it)", name) }
		}
		return {tools[0], tools[1], tools[2], std}, ""
	}
	dest := join({root, SHOKADO_DEST})
	if why = fetch_shokado(dest, quiet = true); why != "" { return }
	tool :: proc(dest, name: string) -> string { return join({dest, fmt.tprintf("%s%s", name, SHOKADO_EXE)}) }
	return {tool(dest, "bto-c"), tool(dest, "skd-link"), tool(dest, "skd-llc"), join({dest, SHOKADO_STD_FILE})}, ""
}

// The release for this system in `dest`, each file checked against its SHA-256. Nothing is downloaded when they are there.
fetch_shokado :: proc(dest: string, quiet := false) -> string {
	if files_as_pinned(dest, SHOKADO_FILES[:]) {
		if !quiet { fmt.printfln("Shokado %s: %s is as pinned", SHOKADO_VERSION, dest) }
		return ""
	}
	zip := join({temp_folder(), SHOKADO_ZIP.name})
	if why := toolbox.download_pinned(SHOKADO_ZIP.url, zip, SHOKADO_ZIP.sha256); why != "" { return why }
	x := join({temp_folder(), SHOKADO_EXTRACT})
	_ = os.remove_all(x)
	_ = os.make_directory_all(x)
	defer { _ = os.remove_all(x) }
	if !unzip(zip, x) { return "the Shokado archive cannot be unpacked" }
	_ = os.make_directory_all(dest)
	for f in SHOKADO_FILES {
		src := find_file(x, f.name, "")
		if src == "" { return fmt.tprintf("%s is not in the Shokado archive", f.name) }
		if got, _ := toolbox.sha256_file(src); got != f.sha256 { return fmt.tprintf("%s from the archive does not match its pinned SHA-256 (%s)", f.name, got) }
		out := join({dest, f.name})
		if os.copy_file(out, src) != nil { return fmt.tprintf("%s cannot be written", out) }
		// (the archive's modes are not kept by the copy: the three tools are made runnable again)
		when ODIN_OS != .Windows {
			if strings.has_prefix(f.name, "bto-") || strings.has_prefix(f.name, "skd-") { _ = os.chmod(out, os.Permissions_Read_All + os.Permissions_Execute_All + {.Write_User}) }
		}
	}
	fmt.printfln("Shokado %s installed in %s", SHOKADO_VERSION, dest)
	return ""
}

// Every file of `files` in `dir`, with its pinned SHA-256.
files_as_pinned :: proc(dir: string, files: []Pinned) -> bool {
	for f in files {
		if sum, ok := toolbox.sha256_file(join({dir, f.name})); !ok || sum != f.sha256 { return false }
	}
	return true
}

// The first file `name` in a folder of PATH ("": none).
@(private = "file")
on_path :: proc(name: string) -> string {
	sep :: ";" when ODIN_OS == .Windows else ":"
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), sep, context.temp_allocator) {
		if dir == "" { continue }
		path := join({dir, name})
		if os.exists(path) { return path }
	}
	return ""
}

@(private = "file")
dir_of_file :: proc(path: string) -> string {
	i := strings.last_index_any(path, "/\\")
	return i < 0 ? "." : path[:i]
}
