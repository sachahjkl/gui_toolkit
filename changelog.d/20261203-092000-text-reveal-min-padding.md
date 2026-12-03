type: Fixed

**`text_reveal` bubble padding on `text_pad = 0` labels and tabs**: `ui` now floors the horizontal and vertical padding inside the `"..."` text-reveal popup (normal and dense), keeping the revealed text and Copy/Close buttons inset cleanly from all four borders even when opened from `ui.tabs_ex` tabs or other zero-padded labels.
