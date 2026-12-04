#+build !windows
package run_tests

// Direct3D 12 is Windows': nothing to prepare here.
d3d12_runtime_prepare :: proc(root: string) -> bool { return true }
