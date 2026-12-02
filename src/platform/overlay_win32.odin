#+build windows
package platform

// Overlay windows on Windows (overlay.odin): a WS_POPUP window over one monitor, topmost, a tool window (in no task bar,
// not in Alt+Tab), not activated when shown nor when clicked (WS_EX_NOACTIVATE: button_down takes the keyboard itself),
// with no redirection bitmap (the renderer's composition swap chain blends its alpha). The input region is a window
// region (SetWindowRgn): the pointer reaches the window only inside it, and the system draws only inside it too.

import win "core:sys/windows"

foreign import overlay_user32 "system:User32.lib"
foreign import overlay_gdi32 "system:Gdi32.lib"

@(default_calling_convention = "system", private = "file")
foreign overlay_user32 {
	SetWindowRgn :: proc(hwnd: win.HWND, rgn: win.HRGN, redraw: win.BOOL) -> i32 ---
}

@(default_calling_convention = "system", private = "file")
foreign overlay_gdi32 {
	CreateRectRgn :: proc(left, top, right, bottom: i32) -> win.HRGN ---
	CombineRgn :: proc(dest, src1, src2: win.HRGN, mode: i32) -> i32 ---
	DeleteObject :: proc(object: win.HGDIOBJ) -> win.BOOL ---
}

@(private = "file") RGN_OR :: 2
@(private = "file") MONITORS_MAX :: 32

@(private = "file")
Monitor_List :: struct {
	handles: [MONITORS_MAX]win.HMONITOR,
	count:   int,
}

// An overlay window over the monitor at `area` (overlay.odin), shown at once without taking the keyboard. nil when the
// system could not make the window.
open_overlay :: proc(title: string, area: [4]int, keyboard := Overlay_Keyboard.On_Demand, user: rawptr = nil, on_frame: proc(user: rawptr) = nil) -> ^Window {
	instance := window_class_register()
	place := overlay_monitor_place(area)

	w := new(Window)
	w.user = user
	w.on_frame = on_frame
	w.dpi_scale = 1
	w.display_stale = true
	w.overlay = true
	w.overlay_keyboard = keyboard
	w.no_redirection = !gdi_presents()
	ex_style := win.WS_EX_TOPMOST | win.WS_EX_TOOLWINDOW
	// Vulkan on Windows presents through the window's GDI surface and needs a redirection bitmap.
	if w.no_redirection { ex_style |= win.WS_EX_NOREDIRECTIONBITMAP }
	if keyboard == .On_Demand { ex_style |= win.WS_EX_NOACTIVATE }
	wtitle := win.utf8_to_wstring(title, context.temp_allocator)
	w.hwnd = win.CreateWindowExW(ex_style, win.L(WINDOW_CLASS_NAME), wtitle, win.WS_POPUP,
		i32(place[0]), i32(place[1]), i32(max(place[2], 1)), i32(max(place[3], 1)), nil, nil, instance, w)
	if w.hwnd == nil {
		free(w)
		return nil
	}
	dpi := win.GetDpiForWindow(w.hwnd)
	w.dpi_scale = dpi > 0 ? f32(dpi) / DPI_BASE : 1
	update_client_size(w)
	occlusion_attach(w)
	a11y_attach(w)   // (before the window is shown, as open_window)
	if keyboard == .Exclusive {
		win.ShowWindow(w.hwnd, win.SW_SHOW)
		win.SetForegroundWindow(w.hwnd)
	} else {
		win.ShowWindow(w.hwnd, win.SW_SHOWNOACTIVATE)
	}
	w.shown_once = true
	return w
}

// Only `rects` (window-relative logical pixels) take the pointer: the window's region. Empty: no part of it does.
// The region also clips what is drawn.
set_input_region :: proc(w: ^Window, rects: [][4]int) {
	if w == nil || w.offscreen || w.hwnd == nil { return }
	region := CreateRectRgn(0, 0, 0, 0)
	if region == nil { return }
	for r in overlay_input_rects_px(rects, w.dpi_scale) {
		part := CreateRectRgn(i32(r[0]), i32(r[1]), i32(r[0] + r[2]), i32(r[1] + r[3]))
		if part == nil { continue }
		CombineRgn(region, region, part, RGN_OR)
		DeleteObject(win.HGDIOBJ(part))
	}
	// (the system owns the region once it is set: it is not deleted here)
	if SetWindowRgn(w.hwnd, region, true) == 0 { DeleteObject(win.HGDIOBJ(region)) }
}

// The whole window takes the pointer again.
clear_input_region :: proc(w: ^Window) {
	if w == nil || w.offscreen || w.hwnd == nil { return }
	SetWindowRgn(w.hwnd, nil, true)
}

// Moves an overlay over the monitor at `area` (as open_overlay places one), at that monitor's size and scale.
overlay_move :: proc(w: ^Window, area: [4]int) -> bool {
	if w == nil || w.offscreen || w.hwnd == nil || !w.overlay { return false }
	place := overlay_monitor_place(area)
	// (a monitor of another scale sends WM_DPICHANGED during the move, which sets dpi_scale and keeps this rect)
	if !win.SetWindowPos(w.hwnd, win.HWND_TOPMOST, i32(place[0]), i32(place[1]), i32(max(place[2], 1)), i32(max(place[3], 1)), win.SWP_NOACTIVATE) { return false }
	dpi := win.GetDpiForWindow(w.hwnd)
	if dpi > 0 { w.dpi_scale = f32(dpi) / DPI_BASE }
	w.display_stale = true
	w.occlusion_dirty = true
	update_client_size(w)
	return true
}

// Whether the window is an overlay (open_overlay).
is_overlay :: proc(w: ^Window) -> bool { return w != nil && w.overlay }

// The name of the monitor the window is on, as gt:capture names it ("\\\\.\\DISPLAY1"); "" when it cannot be read.
window_output_name :: proc(w: ^Window) -> string {
	if w == nil || w.offscreen { return "" }
	mon := win.MonitorFromWindow(w.hwnd, .MONITOR_DEFAULTTONEAREST)
	mi: win.MONITORINFOEXW
	mi.cbSize = size_of(win.MONITORINFOEXW)
	if !win.GetMonitorInfoW(mon, (^win.MONITORINFO)(&mi)) { return "" }
	n := 0
	for n < len(mi.szDevice) && mi.szDevice[n] != 0 { n += 1 }
	s, _ := win.utf16_to_utf8(mi.szDevice[:n], context.temp_allocator)
	return s
}

// The physical rect of the monitor whose logical place (as gt:capture gives it) is `area`; the primary monitor's when
// none is (or `area` is all zero).
@(private = "file")
overlay_monitor_place :: proc(area: [4]int) -> [4]int {
	list: Monitor_List
	win.EnumDisplayMonitors(nil, nil, proc "system" (monitor: win.HMONITOR, _: win.HDC, _: win.LPRECT, data: win.LPARAM) -> win.BOOL {
		l := (^Monitor_List)(uintptr(data))
		if l.count < len(l.handles) {
			l.handles[l.count] = monitor
			l.count += 1
		}
		return true
	}, win.LPARAM(uintptr(&list)))
	physical := make([dynamic][4]int, 0, list.count, context.temp_allocator)
	scales := make([dynamic]f32, 0, list.count, context.temp_allocator)
	for handle in list.handles[:list.count] {
		mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
		if !win.GetMonitorInfoW(handle, &mi) { continue }
		r := mi.rcMonitor
		append(&physical, [4]int{int(r.left), int(r.top), int(r.right - r.left), int(r.bottom - r.top)})
		x, y: u32
		scale := f32(1)
		if win.GetDpiForMonitor(handle, .MDT_EFFECTIVE_DPI, &x, &y) >= 0 && x > 0 { scale = f32(x) / DPI_BASE }
		append(&scales, scale)
	}
	if i := overlay_output_index(desktop_logical_places(physical[:], scales[:]), area); i >= 0 { return physical[i] }
	primary := win.MonitorFromPoint({0, 0}, .MONITOR_DEFAULTTOPRIMARY)
	mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
	if !win.GetMonitorInfoW(primary, &mi) { return {0, 0, 1, 1} }
	r := mi.rcMonitor
	return {int(r.left), int(r.top), int(r.right - r.left), int(r.bottom - r.top)}
}
