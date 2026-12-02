type: Fixed

**Colour picker layers and text stepping**: opaque hue bars, component bars, and swatches draw directly in sRGB
interpolation without allocating per-frame offscreen render targets; `ui.color_step_text` handles CSS Color 4 `"none"`
components, signed scientific exponents, and `delta == 0`.
