type: Changed

**`term`: a grid resized fast stays still**: the grid is anchored at its box's top left (past `Style.pad`), not centered,
and keeps its columns and rows while the box moves; once the box has rested for `REST_MS` (150 ms) it takes the new size
once, and the source is told it once. A shell resized fast no longer shakes nor folds its lines at each frame.
`ZOOM_REST_MS` is now `REST_MS`: it covers the zoom and the box.
