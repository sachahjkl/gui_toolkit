package ui

import "core:math"
import "core:slice"
import "../draw"
import i18n "../i18n"

// The colour picker: a saturation / value square, a hue bar and an opacity bar beside the colour it was opened with and the
// new one (a click on the old one takes it back), a switch of the text's format (hex, rgb, hsl, oklch) and the colour as text.
// Every part is a Tab stop: the square and the bars move by the arrows (sat_val_picker, hue_picker, alpha_picker), the
// switch is a radio group, the text is a field whose colour applies as it is typed. The caller owns the state:
//
//   cp: ui.Color_Pick
//   ui.color_pick_set(&cp, rgba, style)            // where it starts, and the "old" colour
//   if ui.color_picker("###pick", &cp) { write(ui.color_pick_text(&cp)) }   // every change (color_picker_width() wide)
//   ui.color_pick_destroy(&cp)
//
// No eyedropper: the platform layer reads no pixel of the screen.

Color_Pick :: struct {
	hue, sat, val, alpha: f32,   // the colour in the picker's coordinates (sRGB HSV, the hue in turns: a grey keeps its hue)
	style:  Color_Style,         // how the text writes it
	old:    Srgba,               // the colour it was opened with
	field:  Line_Edit,
	typed:  bool,                // the last change came from the field, which has the focus: its text is the colour as the user wrote it
}

@(private = "file") COLOR_PICKER_EM :: 17          // its width (four format names side by side)
@(private = "file") SQUARE_SHARE :: 0.62           // the square's height, of the width
@(private = "file") BAR_EM :: 0.9                  // the bars' height
@(private = "file") SWATCH_EM :: 2.3               // the old and new colours, each a square this large
@(private = "file") GAP_EM :: 0.5
@(private = "file") ROW_EM :: 1.9                  // the format switch and the field
@(private = "file") SWATCH_RADIUS_EM :: 0.25

color_picker_width :: proc() -> f32 { return math.round(font_size() * COLOR_PICKER_EM) }

color_pick_destroy :: proc(cp: ^Color_Pick) { line_edit_destroy(&cp.field) }

// Starts the picker on `c` written in `style` (its old colour too).
color_pick_set :: proc(cp: ^Color_Pick, c: Srgba, style: Color_Style) {
	cp.hue, cp.sat, cp.val = srgb_to_hsv(c.rgb)
	cp.alpha, cp.style, cp.old, cp.typed = c.a, style, c, false
}

color_pick_rgba :: proc(cp: ^Color_Pick) -> Srgba {
	rgb := hsv_to_srgb(cp.hue, cp.sat, cp.val)
	return {rgb[0], rgb[1], rgb[2], cp.alpha}
}

// The colour as text: as typed when it was typed, else written in the picker's style (temporary allocator).
color_pick_text :: proc(cp: ^Color_Pick) -> string {
	if cp.typed { return line_edit_string(&cp.field) }
	return color_text(color_pick_rgba(cp), cp.style)
}

@(private = "file")
color_pick_from :: proc(cp: ^Color_Pick, c: Srgba) {
	h, s, v := srgb_to_hsv(c.rgb)
	if s > 0 && v > 0 { cp.hue = h }   // (a grey or black keeps the hue it had)
	if v > 0 { cp.sat = s }
	cp.val, cp.alpha = v, c.a
}

@(private = "file")
Swatch_Draw :: struct { c: Srgba }

@(private = "file")
swatch_draw :: proc(b: ^Box, user: rawptr, dc: ^draw.Context) {
	d := (^Swatch_Draw)(user)
	// (cut to the swatch's round corners: the checker under it, square, showed white at them)
	rr := box_drawn_radius(gs(), b)
	draw.push_clip_rounded(dc, b.rect, {rr, rr, rr, rr})
	defer draw.pop_clip(dc)
	checker_draw(dc, b.rect, b.font_size)
	draw.rect(dc, b.rect, draw.srgb(d.c.r, d.c.g, d.c.b, d.c.a), rr)
}

// `text` false: no format switch and no text field (a caller whose own field holds the colour's text).
color_picker :: proc(id: string, cp: ^Color_Pick, text := true) -> (changed: bool) {
	em := font_size()
	w := color_picker_width()
	gap := math.round(em * GAP_EM)
	next({width = px(w), height = children_sum(), axis = .Y})
	root := build_box({}, id)
	a11y_default(root, {role = .Group, name = i18n.tr("Colour picker")})
	push_parent(root)
	defer pop_parent()

	next({width = px(w), height = px(math.round(w * SQUARE_SHARE)), radius = em * SWATCH_RADIUS_EM})
	if sat_val_picker("###square", cp.hue, &cp.sat, &cp.val) { changed = true; cp.typed = false }
	spacer(px(gap))
	next({width = px(w), height = children_sum(), axis = .X, cross = .Center})
	if row(.Center) {
		sw := math.round(em * SWATCH_EM)
		// the old colour (a click takes it back) and the new one
		for k in 0 ..< 2 {
			next({width = px(sw), height = px(sw), radius = em * SWATCH_RADIUS_EM})
			b := build_box(k == 0 ? {.Clickable, .Focusable, .Draw_Border} : {.Draw_Border}, k == 0 ? "###old" : "###new")
			d := frame_new(Swatch_Draw)
			d.c = k == 0 ? cp.old : color_pick_rgba(cp)
			b.custom, b.custom_user = swatch_draw, d
			if k == 0 {
				b.cursor = .Hand
				if signal(b).clicked { color_pick_from(cp, cp.old); changed = true; cp.typed = false }
				a11y_default(b, {role = .Button, name = i18n.tr("Take back the colour it had")})
			} else {
				a11y_default(b, {role = .Image, name = i18n.tr("New colour")})
			}
		}
		spacer(px(gap))
		next({width = fill(), height = children_sum(), axis = .Y})
		if column() {
			next({width = pct(1), height = px(math.round(em * BAR_EM)), radius = em * BAR_EM * 0.5})
			if hue_picker("###hue", &cp.hue, .X) { changed = true; cp.typed = false }
			spacer(px(gap))
			next({width = pct(1), height = px(math.round(em * BAR_EM)), radius = em * BAR_EM * 0.5})
			if alpha_picker("###alpha", cp.hue, cp.sat, cp.val, &cp.alpha, .X) { changed = true; cp.typed = false }
		}
	}
	// (`text` false: the caller's own field is the colour's text, the palette's run mode; written once)
	if !text { return }
	spacer(px(gap))
	format := int(cp.style.format)
	next({width = px(w), height = px(math.round(em * ROW_EM))})
	if segmented("###format", slice.enumerated_array(&COLOR_FORMAT_NAMES), &format) {
		cp.style = {Color_Format(format), cp.style.legacy && Color_Format(format) != .Hex}
		cp.typed = false
		changed = true
	}
	spacer(px(gap))
	// the text: made again when the colour or the format changed elsewhere (not while it is being typed in)
	key := key_from_string(root.key, "###text")
	want := color_text(color_pick_rgba(cp), cp.style)
	if focus_key() != key && !cp.typed && line_edit_string(&cp.field) != want { line_edit_set(&cp.field, want) }
	next({width = px(w), height = px(math.round(em * ROW_EM)), font = mono_font(), radius = em * SWATCH_RADIUS_EM})
	res := line_edit("###text", &cp.field)
	a11y_default(res.box, {role = .Text_Input, name = i18n.tr("Colour")})
	if res.changed {
		if c, style, ok := color_parse(line_edit_string(&cp.field)); ok {
			color_pick_from(cp, c)
			cp.style, cp.typed, changed = style, true, true
		}
	}
	// (left: written as the picker writes it, by the next build)
	if !res.focused && cp.typed && focus_key() != key {
		cp.typed = false
		gs().anim_busy = true
	}
	return
}

// A colour to choose, one of a row (a tool's colours): a swatch of `c`, `side` wide (0: SWATCH_BUTTON_EM), corners of
// `radius` (< 0: a disc). Its box holds a ring's room round the swatch, so the row does not move when the choice does.
// `chosen`: a ring of the text's colour round it, a gap of the ground between them. True when it is clicked.
swatch_button :: proc(id: string, c: Color, chosen: bool, side: f32 = 0, radius: f32 = -1) -> (clicked: bool) {
	side := side > 0 ? side : math.round(font_size() * SWATCH_BUTTON_EM)
	room := 2 * swatch_ring_room()
	b := build_box({.Clickable, .Focusable}, id)
	// (its size is its own: what `next` gave, a place, stays)
	b.pref[.X], b.pref[.Y] = px(side + room), px(side + room)
	b.cursor = .Hand
	d := frame_new(Swatch_Button_Draw)
	d^ = {fill = c, border = color("border"), ring = color("text"), chosen = chosen, radius = radius < 0 ? side * 0.5 : radius}
	b.custom, b.custom_user = swatch_button_draw, d
	sig := signal(b)
	d.hot = b.hot_t
	a11y_default(b, {role = .Radio_Button, toggled = chosen ? .True : .False, name = i18n.tr("Colour")})
	return sig.clicked
}

// A swatch_button's side when the caller gives none, in ems.
SWATCH_BUTTON_EM :: 1.3
// Between the swatch and its ring, and the ring's width (logical pixels).
@(private = "file") SWATCH_GAP_PX :: 2
@(private = "file") SWATCH_RING_PX :: 2
// The ring's share under the pointer, on a swatch not chosen: it says the click chooses it.
@(private = "file") SWATCH_HOT_RING :: 0.35

// The room a swatch_button keeps at each side for its ring, on whole pixels.
@(private = "file")
swatch_ring_room :: proc() -> f32 {
	sc := scale()
	return math.round(SWATCH_GAP_PX * sc) + math.round(SWATCH_RING_PX * sc)
}

@(private = "file")
Swatch_Button_Draw :: struct {
	fill, border, ring: Color,
	chosen:             bool,
	hot, radius:        f32,
}

@(private = "file")
swatch_button_draw :: proc(b: ^Box, user: rawptr, dc: ^draw.Context) {
	d := (^Swatch_Button_Draw)(user)
	sc := scale()
	gap, ring := math.round(SWATCH_GAP_PX * sc), math.round(SWATCH_RING_PX * sc)
	edge := max(1, math.round(sc))
	room := gap + ring
	sw := Rect{b.rect.min + room, b.rect.max - room}
	prev := draw.set_circular_corners(dc, true)
	defer draw.set_circular_corners(dc, prev)
	// (the ring is a stroke round the swatch, its corners concentric with the swatch's: the gap inside it is the ground)
	ring_c := d.ring
	ring_c.a *= d.chosen ? 1 : SWATCH_HOT_RING * d.hot
	if ring_c.a > 0 { draw.rect(dc, b.rect, ring_c, d.radius + room, ring) }
	// (the edge is the whole shape, the colour inset in it by the edge's width: a colour of the full size under an
	// edge drawn over it showed its own soft rim outside the edge's)
	draw.rect(dc, sw, d.border, d.radius)
	draw.rect(dc, {sw.min + edge, sw.max - edge}, d.fill, concentric_radius(d.radius, edge))
}
