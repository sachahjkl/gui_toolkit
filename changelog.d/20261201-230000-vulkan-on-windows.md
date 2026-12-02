type: Added

**Vulkan on Windows**: a program built with `-define:TOOLKIT_RENDER=vulkan` draws its Win32 windows with the toolkit's Vulkan
renderer (opaque windows: they keep their GDI surface, `platform.gdi_presents()`), on a graphics card's driver or on Mesa's lavapipe.
`render.vulkan_can_draw` says whether a Vulkan device can draw, without making one, for a program that picks its renderer when it
starts.
