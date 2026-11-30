type: Changed

**Large rounded and bordered rectangles**: split uniform-color rounded and bordered rectangles above 4096 interior pixels into thin edge/corner strips and a plain interior quad without per-pixel distance math (omitting the empty interior of bordered rectangles).
