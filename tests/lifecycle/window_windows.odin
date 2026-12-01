package lifecycle_test

import win "core:sys/windows"
import "gt:platform"

// A window for the tests of a second window: a Win32 window that is never shown (Direct3D and Vulkan draw into it all the same).
test_window :: proc(title: string) -> platform.Surface_Handles {
	hwnd := win.CreateWindowExW(0, win.L("Static"), win.utf8_to_wstring(title), win.WS_OVERLAPPEDWINDOW, 0, 0, 200, 200, nil, nil, nil, nil)
	return {backend = .Windows, hwnd = rawptr(hwnd)}
}

// Whether the tests of a window have one to draw on.
has_test_windows :: proc() -> bool { return true }
