package term_test

// A grid whose box is dragged fast (a window or a panel resized): it stays anchored at its top left corner, its cells keep
// their size, its columns and rows keep their number until the box rests, and the program behind it is told one new size.

import "core:testing"
import "gt:term"
import "gt:testkit/session"
import "gt:ui"

@(private = "file")
Dragged :: struct {
	f:       Fake,
	v:       term.View,
	size:    [2]f32,         // the box's size this frame
	told:    [dynamic][2]int, // each new size the source was told
	offsets: [dynamic][2]f32, // the grid's corner from the box's, each frame
	cells:   [dynamic][2]f32, // the cell's size, each frame
	grids:   [dynamic][2]int, // the grid's columns and rows, each frame
}

@(test)
a_grid_dragged_fast_stays_anchored_and_resizes_once :: proc(t: ^testing.T) {
	g := new(Dragged)   // (the session's draws hold its address)
	defer free(g)
	defer { delete(g.told); delete(g.offsets); delete(g.cells); delete(g.grids) }
	g.f = Fake{lines = {"one", "two", "three", "four"}, dirty = .All}
	defer delete(g.f.out)
	src := fake_source(&g.f)
	src.resize = proc(data: rawptr, cols, rows: int, cell: [2]int, changed: bool) {
		if changed { append(&(^Dragged)(data).told, [2]int{cols, rows}) }
	}
	src.data = g   // (Fake is the first field: its procedures read it through the same pointer)
	term.init(&g.v, src, 80, 4)
	defer term.destroy(&g.v)
	g.size = {640, 240}
	s := session.start(t, {size = {900, 500}, user = g, build = proc(s: ^session.Session) {
		g := (^Dragged)(s.user)
		ui.next({width = ui.px(g.size.x), height = ui.px(g.size.y)})
		if ui.column(id = "###holder") {
			b, _ := term.build(&g.v, {fonts = &s.own.fonts, font = s.own.mono_font, font_bold = s.own.mono_font, font_size = 14,
				pad = 4, background = {0, 0, 0, 1}, selection = {0.2, 0.4, 0.8, 1}, faint = 0.5, cursor_alpha = 1})
			append(&g.offsets, g.v.origin - b.rect.min)
			append(&g.cells, [2]f32{g.v.metrics.cell_w, g.v.metrics.cell_h})
			append(&g.grids, [2]int{g.v.cols, g.v.rows})
		}
	}})
	session.advance(s, 400)   // (the first size, at rest)
	before := g.grids[len(g.grids) - 1]
	anchor := g.offsets[len(g.offsets) - 1]
	cell := g.cells[len(g.cells) - 1]
	clear(&g.told); clear(&g.offsets); clear(&g.cells); clear(&g.grids)

	// a fast drag: a new size each frame, out and back, odd pixels included
	for i in 0 ..< 60 {
		k := f32(i < 30 ? i : 60 - i)
		g.size = {640 + k * 7.3, 240 - k * 3.1}
		session.frame(s)
	}
	for o, i in g.offsets { testing.expectf(t, o == anchor, "frame %d: the grid's corner moved from %v to %v", i, anchor, o) }
	for c, i in g.cells { testing.expectf(t, c == cell, "frame %d: a cell of %v, not %v", i, c, cell) }
	for n, i in g.grids { testing.expectf(t, n == before, "frame %d: %v cells while dragged, not %v", i, n, before) }
	testing.expect_value(t, len(g.told), 0)

	// at rest: one new size, the last one, still from the same corner
	g.size = {700, 200}
	session.advance(s, 400)
	testing.expect_value(t, len(g.told), 1)
	last := g.grids[len(g.grids) - 1]
	testing.expect(t, last != before, "the grid took the box's new size")
	if len(g.told) == 1 { testing.expect_value(t, g.told[0], last) }
	testing.expect_value(t, g.offsets[len(g.offsets) - 1], anchor)
}
