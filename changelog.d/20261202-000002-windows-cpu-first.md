type: Added

**The first frame on the CPU and the device at rest on Windows (Direct3D 12)**: a window shows its first picture before its device is made (`platform.show_pixels`: a layered popup over the client area, translucent windows included), about 70 ms sooner on WARP; a program whose windows are all hidden lets its device go (`render.rest`, `host`'s `Shared.rest_after`), and its textures, heaps and settings come back with the next frame.
