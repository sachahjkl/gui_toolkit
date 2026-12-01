type: Added

**Colour picker looks and stepping in a colour's text**: `ui.color_picker` takes a look (`Color_Picker_Look`): the square
as before, a wheel (a disc of hue and saturation, `ui.hue_sat_picker`, with a brightness bar), and a pro look whose
model switch (RGB, HSL, HSV, OKLCH) gives a track and a number per component, each track the colour across its
component (`ui.color_bar`). The picker keeps the recent colours a program marks as used (`ui.color_pick_keep`) and
shows them as swatches. In a colour's text, Up and Down step the component at the caret, by its own unit and in its
range, a hue wrapping and a hex pair stepping as a byte (`ui.line_edit_color_step`, `ui.color_step_text`); the
picker's field does it in every look. A dragged number's field (`ui.drag_number`) has the theme's control corners, and the picker's format switch shows
"OKLCH" whole. Every part of the picker (the square, the bars, the swatches) shows the exact colour of each place,
mixed in sRGB values as CSS mixes it; mixed in linear light it came out lighter.
