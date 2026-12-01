type: Fixed

**A window hidden before its graphics device came no longer crashes**: on Wayland an overlay (or any window) hidden while its first frames were drawn on the CPU and shown again made its swap chain on the surface the hide had destroyed. It now waits for the window to come back, and starts on its new surface.
