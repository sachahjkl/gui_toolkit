#+build windows
package render

import win "core:sys/windows"
import vk "vendor:vulkan"
import "../platform"

// The Vulkan surface of a window on Windows, from the neutral handles the platform package hands over (the HWND and its
// module). 0: none (an offscreen window, a loader without VK_KHR_win32_surface).
@(private)
vk_surface_from_handles :: proc(h: platform.Surface_Handles) -> vk.SurfaceKHR {
	if h.backend != .Windows || !vk_process.win32 { return 0 }
	// (a window made with no module named, a test's: the program's own)
	module := h.hinstance != nil ? h.hinstance : rawptr(win.GetModuleHandleW(nil))
	info := vk.Win32SurfaceCreateInfoKHR{sType = .WIN32_SURFACE_CREATE_INFO_KHR, hinstance = vk.HINSTANCE(module), hwnd = vk.HWND(h.hwnd)}
	s: vk.SurfaceKHR
	if vk.CreateWin32SurfaceKHR(vk_process.instance, &info, nil, &s) != .SUCCESS { return 0 }
	return s
}
