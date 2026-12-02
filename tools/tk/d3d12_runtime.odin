package tk

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import flate "../../src/flate"
import toolbox "../../src/toolbox"

// The Direct3D 12 runtime of the toolkit's builds: the Agility SDK's D3D12Core.dll in <dest>/D3D12, plus its
// zlib-compressed copy D3D12Core.dll.zlib that the render package embeds in every Windows program (render/d12_agility.odin:
// decompressed and written to the user's cache at its first device, nothing beside the program), and WARP's d3d10warp.dll in
// <dest>, which only the tests and the CI put beside their programs. The debug layer (d3d12SDKLayers.dll) is development-only
// and is fetched or checked only when -debug is passed. Each package's licence sits beside its files (NOTICE.md).
// The DXIL Shokado writes is Shader Model 6.9 (src/md/infrastructure/shaders.md): the Windows that a program meets has an
// older runtime, and the WARP of Windows stops at 6.8. Agility SDK 1.619 and WARP 1.0.18 are the first with 6.9.
AGILITY_VERSION :: "1.620.2"
AGILITY_SDK_VERSION :: 620    // render.D12_AGILITY_SDK_VERSION: what the device factory is asked for
AGILITY_MIN_SDK_VERSION :: 619
AGILITY_DIR :: "D3D12"
AGILITY_COMPRESSED :: "D3D12Core.dll.zlib"
@(rodata) AGILITY_NUPKG := Pinned{"microsoft.direct3d.d3d12.1.620.2.nupkg", "https://api.nuget.org/v3-flatcontainer/microsoft.direct3d.d3d12/1.620.2/microsoft.direct3d.d3d12.1.620.2.nupkg", "70489669c2bbeaf318b62d72b0ac3e753d521387bfc848c9763791c4e920bfcc"}
// Retail redistributable runtime; shipped beside a Windows program.
@(rodata) AGILITY_FILES := [?]Pinned {
	{name = "D3D12Core.dll", sha256 = "70a6d47d335b4a15180544c01a35b84474522a369dc582d85fe057313a3aeaa0"},
}
// Development-only debug layer; must not be required in retail checks or shipped to end users.
@(rodata) AGILITY_DEBUG_FILES := [?]Pinned {
	{name = "d3d12SDKLayers.dll", sha256 = "3140822f550003d322b0a0681e0c40af7364c561296a1d7eeb96b3258c9cd32d"},
}
// (the package's licence, at its root, put beside the DLLs under this name)
@(rodata) AGILITY_LICENCE := Pinned{"LICENSE.txt", "LICENSE-Agility-SDK.txt", "c30b054818f141f016901bbb6260069bed3bdb0ee30bbad52f389258ec1a50af"}
// (1.0.23 refuses every device on the Windows test machine, Windows 11 26H2 build 26300: DXGI_ERROR_UNSUPPORTED, with the
// system's runtime as with the Agility SDK's; 1.0.22, the Agility SDK 1.620's, runs shader model 6.9 there)
WARP_VERSION :: "1.0.22"
WARP_MIN_VERSION :: "1.0.18"
@(rodata) WARP_NUPKG := Pinned{"microsoft.direct3d.warp.1.0.22.nupkg", "https://api.nuget.org/v3-flatcontainer/microsoft.direct3d.warp/1.0.22/microsoft.direct3d.warp.1.0.22.nupkg", "afc058f4d1066edc4231a38f3ab3592b1930f7287d4ac700e6a056e0874bb0be"}
@(rodata) WARP_FILES := [?]Pinned {
	{name = "d3d10warp.dll", sha256 = "bb8ee56fd0f7ee665abb61178301e612181e5e2f57af0e5ab64e456b8f1a8c4f"},
}
@(rodata) WARP_LICENCE := Pinned{"LICENSE.TXT", "LICENSE-WARP.txt", "5435f10305a92870b45735dfc169c5d6010617f6556e0859689a058d2c6b59c4"}
D3D12_ARCH :: "x64"
NUPKG_BIN :: "build/native/bin"
D3D12_EXTRACT :: "d3d12-extract"

// Why the raw pinned files in `dest` are not the pinned ones ("": every required raw file is there with its SHA-256).
// `debug` also checks the development-only d3d12SDKLayers.dll.
@(private = "file")
d3d12_raw_check :: proc(dest: string, debug := false) -> string {
	for f in AGILITY_FILES {
		if why := pinned_file_check(join({dest, AGILITY_DIR, f.name}), f.sha256); why != "" { return why }
	}
	if debug {
		for f in AGILITY_DEBUG_FILES {
			if why := pinned_file_check(join({dest, AGILITY_DIR, f.name}), f.sha256); why != "" { return why }
		}
	}
	if why := pinned_file_check(join({dest, AGILITY_DIR, AGILITY_LICENCE.url}), AGILITY_LICENCE.sha256); why != "" { return why }
	for f in WARP_FILES {
		if why := pinned_file_check(join({dest, f.name}), f.sha256); why != "" { return why }
	}
	return pinned_file_check(join({dest, WARP_LICENCE.url}), WARP_LICENCE.sha256)
}

// Why the runtime in `dest` is not the pinned one ("": every file is there with its SHA-256, plus the compressed Agility DLL).
d3d12_runtime_check :: proc(dest: string, debug := false) -> string {
	if why := d3d12_raw_check(dest, debug); why != "" { return why }
	zpath := join({dest, AGILITY_DIR, AGILITY_COMPRESSED})
	info, err := os.stat(zpath, context.temp_allocator)
	if err != nil || info.size <= 0 { return fmt.tprintf("%s is missing (tk fetch_d3d12)", zpath) }
	return ""
}

// Compresses `<dest>/D3D12/D3D12Core.dll` into `<dest>/D3D12/D3D12Core.dll.zlib` with gt:flate so embedded binaries shrink.
@(private = "file")
compress_agility_core :: proc(dest: string) -> string {
	src := join({dest, AGILITY_DIR, AGILITY_FILES[0].name})
	dst := join({dest, AGILITY_DIR, AGILITY_COMPRESSED})
	raw, err := os.read_entire_file(src, runtime.heap_allocator())
	if err != nil { return fmt.tprintf("%s cannot be read for compression", src) }
	defer delete(raw, runtime.heap_allocator())
	compressed := flate.deflate(.Zlib, raw, runtime.heap_allocator())
	defer delete(compressed, runtime.heap_allocator())
	if os.write_entire_file(dst, compressed) != nil { return fmt.tprintf("%s cannot be written", dst) }
	fmt.printfln("Agility SDK compressed: %s (%.2f MiB -> %.2f MiB)", dst, f64(len(raw)) / (1 << 20), f64(len(compressed)) / (1 << 20))
	return ""
}

// The two packages into `dest` (default build/, beside the examples), unless they are there as pinned. `check`: only says
// whether they are; `debug`: also fetches/checks d3d12SDKLayers.dll (development-only).
fetch_d3d12 :: proc(dest: string, check := false, debug := false) -> string {
	if why := d3d12_runtime_check(dest, debug); why == "" {
		fmt.printfln("Agility SDK %s and WARP %s: %s is as pinned", AGILITY_VERSION, WARP_VERSION, dest)
		return ""
	} else if check {
		return why
	}
	if d3d12_raw_check(dest, debug) != "" {
		agility := make([dynamic]Pinned, 0, len(AGILITY_FILES) + len(AGILITY_DEBUG_FILES), context.temp_allocator)
		append(&agility, ..AGILITY_FILES[:])
		if debug { append(&agility, ..AGILITY_DEBUG_FILES[:]) }
		if why := unpack_nupkg(AGILITY_NUPKG, agility[:], AGILITY_LICENCE, join({dest, AGILITY_DIR})); why != "" { return why }
		if why := unpack_nupkg(WARP_NUPKG, WARP_FILES[:], WARP_LICENCE, dest); why != "" { return why }
	}
	if why := compress_agility_core(dest); why != "" { return why }
	fmt.printfln("Agility SDK %s (D3D12SDKVersion %d) in %s, WARP %s in %s", AGILITY_VERSION, AGILITY_SDK_VERSION, join({dest, AGILITY_DIR}), WARP_VERSION, dest)
	return d3d12_runtime_check(dest, debug)
}

// Whether version `a` ("1.0.23") is at least `b`, part by part.
version_at_least :: proc(a, b: string) -> bool {
	pa, pb := strings.split(a, ".", context.temp_allocator), strings.split(b, ".", context.temp_allocator)
	for i in 0 ..< max(len(pa), len(pb)) {
		x, y := 0, 0
		if i < len(pa) { x, _ = strconv.parse_int(pa[i]) }
		if i < len(pb) { y, _ = strconv.parse_int(pb[i]) }
		if x != y { return x > y }
	}
	return true
}

@(private = "file")
pinned_file_check :: proc(path, sha256: string) -> string {
	got, ok := toolbox.sha256_file(path)
	if !ok { return fmt.tprintf("%s is missing (tk fetch_d3d12)", path) }
	if got != sha256 { return fmt.tprintf("%s is not the pinned one (SHA-256 %s; tk fetch_d3d12)", path, got) }
	return ""
}

// A NuGet package is a zip: its x64 files and its licence (`licence`: the member, the name it is given in `url`) into
// `dest`, each checked against its SHA-256 and installed atomically.
@(private = "file")
unpack_nupkg :: proc(pkg: Pinned, files: []Pinned, licence: Pinned, dest: string) -> string {
	zip := join({temp_folder(), fmt.tprintf("%s.zip", pkg.name)})
	if why := toolbox.download_pinned(pkg.url, zip, pkg.sha256); why != "" { return why }
	x, xerr := unique_temp_dir(D3D12_EXTRACT)
	if xerr != nil { return fmt.tprintf("cannot create temp dir %s: %v", x, xerr) }
	defer _ = os.remove_all(x)
	// (only the files asked: the packages also hold their symbols, ten times the size)
	members := make([dynamic]string, context.temp_allocator)
	for f in files { append(&members, fmt.tprintf("%s/%s/%s", NUPKG_BIN, D3D12_ARCH, f.name)) }
	append(&members, licence.name)
	if !unzip(zip, x, ..members[:]) { return fmt.tprintf("%s cannot be unpacked", pkg.name) }
	if err := os.make_directory_all(dest); err != nil && err != .Exist { return fmt.tprintf("cannot create %s: %v", dest, err) }
	for f in files {
		src := find_file(x, f.name, D3D12_ARCH)
		if src == "" { return fmt.tprintf("%s (%s) is not in %s", f.name, D3D12_ARCH, pkg.name) }
		if why := install_pinned_file(src, join({dest, f.name}), f.sha256); why != "" { return why }
	}
	src := join({x, licence.name})
	return install_pinned_file(src, join({dest, licence.url}), licence.sha256)
}
