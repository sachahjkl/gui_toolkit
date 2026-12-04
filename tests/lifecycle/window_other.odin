#+build !windows
package lifecycle_test

import "core:os"
import "gt:base"
import "gt:platform"

// A window for the tests of a second window: on Linux a window of the display server, shown (a Wayland or X11 toplevel draws
// only once mapped). Only on a desktop of the test's own (base.ISOLATION_DISPLAY_ENV: tk desktop_tests, a virtual one):
// elsewhere the tests of a window have none, and return.
test_window :: proc(title: string) -> platform.Surface_Handles {
	if !has_test_windows() { return {} }
	w := platform.open_window(title, {200, 200})
	if w == nil { return {} }
	platform.show_window(w)
	return platform.native_surface_handles(w)
}

has_test_windows :: proc() -> bool { return os.get_env(base.ISOLATION_DISPLAY_ENV, context.temp_allocator) != "" }
