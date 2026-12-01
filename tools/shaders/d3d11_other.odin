#+build !windows
package main

// The Direct3D 11 backend's HLSL and DXBC are written on Windows only, where D3DCompile is (d3d11_windows.odin).
write_d3d11 :: proc(root: string, check: bool) -> int { return 0 }
