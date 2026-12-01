#+build !linux
package render

import vk "vendor:vulkan"
import "../platform"

// No Vulkan windows off Linux yet (the Win32 surface comes with the Direct3D 12 step's Windows work): an offscreen renderer only.
@(private)
vk_surface_from_handles :: proc(h: platform.Surface_Handles) -> vk.SurfaceKHR { return 0 }
