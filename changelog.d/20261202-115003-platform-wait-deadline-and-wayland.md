type: Fixed

**`platform.wait_deadline`, Wayland scale on re-show, retained text slots, and marks curves**: `wait_deadline` tracks
multiple callers per thread, runs during blocking `poll_events`, and avoids busy-spinning when a frame is in progress;
Wayland re-guesses DPI scale when a hidden window is shown again; retained pictures avoid stale loops at non-unit
`raster_scale`, snap `.Atlas` slot glyphs consistently, preserve LCD fallback rendering, and invalidate rotated LCD
replays; `gt:marks` omits derived arrow curves from undo snapshots and avoids duplicate vertices in `polyline_trim`.
