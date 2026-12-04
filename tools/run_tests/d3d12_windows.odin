#+build windows
package run_tests

import "core:fmt"
import "core:os"
import "core:path/filepath"
import tk "../tk"

// The Direct3D 12 runtime of the tests: the Agility SDK, embedded in each test program when build/D3D12 has it as pinned (tk
// fetch_d3d12, before they are built); WARP 1.0.22 (shader model 6.9) and the debug layer beside them in build/tests, where
// the runtime looks first (the WARP NuGet's d3d10warp.dll; D3D12\d3d12SDKLayers.dll, copied into the runtime's cache folder).
// A program that ships has neither beside it.
d3d12_runtime_prepare :: proc(root: string) -> bool {
	build, _ := filepath.join({root, "build"}, context.temp_allocator)
	if why := tk.fetch_d3d12(build, debug = true); why != "" {
		fmt.eprintfln("the Direct3D 12 runtime of the tests: %s", why)
		return false
	}
	files := [2][2]string{{"d3d10warp.dll", ""}, {"d3d12SDKLayers.dll", "D3D12"}}
	for f in files {
		src, _ := filepath.join({build, f[1], f[0]}, context.temp_allocator)
		dir, _ := filepath.join({root, BUILD_DIR, f[1]}, context.temp_allocator)
		dst, _ := filepath.join({dir, f[0]}, context.temp_allocator)
		_ = os.make_directory_all(dir)
		if err := os.copy_file(dst, src); err != nil && !os.exists(dst) {
			fmt.eprintfln("%s cannot be written: %v", dst, err)
			return false
		}
	}
	return true
}
