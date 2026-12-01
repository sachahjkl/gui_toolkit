package scenarios_test

// The rules of rounded ends (src/md/features/spacing.md): the formulas, then a button with an icon and words laid out by
// them: its icon as far from its end as from its top and bottom, its words' end given back what the round takes, and
// button_width as wide as the button laid out.

import "core:math"
import "core:testing"
import "gt:testkit/session"
import "gt:ui"

@(test)
the_formulas_of_rounded_ends :: proc(t: ^testing.T) {
	// a full pill of 20 px (radius 10): a quarter circle leaves r (1 - pi/4) of the width out, about 2.15 px
	testing.expect(t, abs(ui.round_end_edge(10, 10) - 10 * (1 - math.PI / 4)) < 0.001)   // (the test checks the constant against pi)
	// a small corner takes almost nothing: r = 4 on a half height of 16
	testing.expect(t, ui.round_end_edge(4, 16) < 0.25)
	testing.expect_value(t, ui.round_end_edge(0, 16), f32(0))
	testing.expect_value(t, ui.round_end_edge(30, 10), ui.round_end_edge(10, 10))   // (a radius past the half height is the half height)
	testing.expect_value(t, ui.concentric_end_inset(28, 21), f32(3.5))
	testing.expect_value(t, ui.concentric_end_inset(10, 21), f32(0))
	// the gap: the ends' padding less the blank about the capitals, never less than the vertical padding
	testing.expect_value(t, ui.icon_gap(6, 14, 18, 10), f32(10))
	testing.expect_value(t, ui.icon_gap(6, 8, 18, 10), f32(6))
}

@(private = "file")
Ends_App :: struct { _: int }

// The child of `b` named `name`, at any depth (a button's icon and words are named alike in every button).
@(private = "file")
under :: proc(b: ^ui.Box, name: string) -> ^ui.Box {
	for c := b.first; c != nil; c = c.next {
		if c.name == name { return c }
		if f := under(c, name); f != nil { return f }
	}
	return nil
}

@(private = "file")
ends_build :: proc(s: ^session.Session) {
	ui.next({width = ui.fill(), height = ui.fill(), axis = .Y})
	if ui.column(id = "###c") {
		ui.space(10)
		_ = ui.button("both", "Save", icon = "\ue12f")
	}
}

@(test)
a_button_s_ends_follow_the_rules :: proc(t: ^testing.T) {
	app: Ends_App
	s := session.start(t, {size = {400, 200}, user = &app, build = ends_build})
	session.frames(s, 2)
	b := session.get(s, "both")
	ico := under(b, "ico")
	words := under(b, "t")
	if !testing.expect(t, ico != nil && words != nil, "its icon and words") { return }
	h := b.rect.max.y - b.rect.min.y
	cell := ico.rect.max.x - ico.rect.min.x
	lead := ico.rect.min.x - b.rect.min.x
	testing.expectf(t, abs(lead - math.round((h - cell) * 0.5)) <= 1, "the icon's end: concentric (%v of %v, cell %v)", lead, h, cell)
	trail := b.rect.max.x - words.rect.max.x
	em := ui.font_size()
	testing.expectf(t, trail >= math.round(em * 0.95), "the words' end: at least the padding (%v)", trail)
	// (button_width measures what button_row lays out: a column of buttons as wide as its longest)
	w := b.rect.max.x - b.rect.min.x
	testing.expectf(t, abs(w - ui.button_width("Save", glyph = true)) <= 1, "button_width agrees: %v and %v", w, ui.button_width("Save", glyph = true))
}
