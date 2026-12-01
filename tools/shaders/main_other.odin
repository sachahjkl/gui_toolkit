#+build !windows
// The renderer's shaders are written once, in WGSL (render/*.wgsl). Off Windows this writes the SPIR-V of the Vulkan backend
// (spirv.odin); the HLSL and DXBC of Direct3D 11 are Windows' (main_windows.odin), where D3DCompile is.
//   odin run tools/shaders            write what differs from the sources
//   odin run tools/shaders -- -check  only compare (exit code 1 when something is stale)
//   odin run tools/shaders -- app <name> <file.wgsl> <dir> [-check]: an application shader's SPIR-V (<dir>/<name>.spv) and the
//                                     SHA-256 of its source (<dir>/<name>.sha256); its DXBC is written on Windows
package main

import "core:fmt"
import "core:os"

main :: proc() {
	if len(os.args) > 1 && os.args[1] == "app" {
		name, file_abs, dir_abs, source, check := app_args()
		root, exe := toolchain()
		stale := write_app_spirv(root, exe, name, file_abs, dir_abs, check) + write_app_hash(source, name, dir_abs, check)
		if stale == 0 { fmt.printfln("%s up to date", name) }
		if check && stale > 0 { os.exit(1) }
		return
	}
	check := len(os.args) > 1 && os.args[1] == "-check"
	root, exe := toolchain()
	stale := write_spirv(root, exe, check)
	if check && stale > 0 { os.exit(1) }
	if !check && stale > 0 { fmt.println("(the written files are embedded when the toolkit is built again: run this once more to see them up to date)") }
}
