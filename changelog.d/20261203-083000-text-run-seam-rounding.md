type: Fixed

**Exact horizontal continuity across adjacent highlighted text runs**: `ui.text_edit` (`draw_highlighted_line`) and `ui.rich_paragraph` (`rich_paint_text`) no longer round each colored run's starting `x` to integer logical pixels, removing ±1 px seam jitter between adjacent syntax-highlighted tokens and rich-text fragments (especially at fractional DPI scales such as 1.25×).
