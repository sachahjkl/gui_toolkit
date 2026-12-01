#+build !linux
#+build !windows
package render

import vk "vendor:vulkan"
import "../platform"

// No Vulkan windows on this system yet (macOS: a Metal surface, VK_EXT_metal_surface over MoltenVK): an offscreen renderer only.
@(private)
vk_surface_from_handles :: proc(h: platform.Surface_Handles) -> vk.SurfaceKHR { return 0 }
