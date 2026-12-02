package render

import "core:testing"

// The question a program's start asks before it picks a backend: on the test machines lavapipe is there (the CI's Linux job,
// nix develop, the Windows machine of the Vulkan runs), so Vulkan can draw, with a software device and with any.
@(test)
vulkan_can_draw_where_lavapipe_is :: proc(t: ^testing.T) {
	when HAS_VULKAN {
		testing.expect(t, vulkan_can_draw(software = true), "a software device (lavapipe) draws")
		testing.expect(t, vulkan_can_draw(), "a device draws")
	}
}
