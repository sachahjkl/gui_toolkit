package render

import "core:testing"
import "../platform"

// A partial frame of nothing is not presented once the swap chain has presented a full frame, unless a capture waits
// for it (its copy needs the frame's texture) or the swap chain has not yet presented a full frame.
@(test)
a_frame_a_capture_waits_for_is_not_skipped :: proc(t: ^testing.T) {
	r: Renderer
	testing.expect(t, !damage_skips_present(&r, true), "unpresented swap chain must not skip its first full present")
	r.present.presented_full = true
	testing.expect(t, damage_skips_present(&r, true), "a region of nothing: skipped")
	testing.expect(t, !damage_skips_present(&r, false), "a whole frame: presented")
	r.damage.count = 1
	testing.expect(t, !damage_skips_present(&r, true), "a region: presented")
	r.damage.count = 0
	r.capture.requested = true
	testing.expect(t, !damage_skips_present(&r, true), "a capture waits for it: presented")
}

// Re-showing a hidden window through surface_remake clears `hidden`, restores CPU-stage handles (including HWND on
// Direct3D 12), and resets `presented_full` so the first frame after showing cannot be skipped by partial redraw.
@(test)
surface_remake_resets_presented_full_and_restores_handles :: proc(t: ^testing.T) {
	r: Renderer
	r.present.presented_full = true
	when CPU_FIRST { r.cpu.active = true }
	h := platform.Surface_Handles{backend = .Windows, hwnd = rawptr(uintptr(0x1234))}
	r.surface_handles = h
	surface_drop(&r)
	testing.expect(t, r.hidden, "surface_drop marks hidden")
	surface_remake(&r, h)
	testing.expect(t, !r.hidden, "surface_remake clears hidden")
	testing.expect(t, !r.present.presented_full, "surface_remake forces a full present on show")
	testing.expect(t, !damage_skips_present(&r, true), "first frame after surface_remake is not skipped")
	when CPU_FIRST {
		testing.expect_value(t, r.surface_handles.hwnd, h.hwnd)
		when HAS_D3D12 {
			testing.expect_value(t, rawptr(r.hwnd), h.hwnd)
		}
	}
}
