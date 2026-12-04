// A row of ui.tabs_ex reordered by dragging (Tabs_Options.reorder, src/md/features/tab-reorder.md): a drag that lets
// tab 0 go after tab 2, a click that only chooses, Escape, Ctrl+Shift+Right, tabs of different widths, the edge scroll.
package panes_test

import "core:testing"
import "gt:font"
import "gt:platform"
import "gt:ui"

@(private = "file")
Tx :: struct {
	fonts:   font.State,
	theme:   ui.Theme,
	s:       ui.State,
	f:       font.Font_Id,
	labels:  [8]string,
	n:       int,
	sel:     int,
	width:   f32,
	moved:   ui.Tab_Move,   // the last move told
	moves:   int,
	changes: int,
	view:    ui.Key,
	animated: bool,
}

@(private = "file")
build :: proc(r: ^Tx, events: []platform.Event = nil) {
	ui.begin_build(&r.s, {window_size = {r.width + 40, 100}, events = events, dt = 1.0 / 60, animations = r.animated, dpi_scale = 1, base = ui.Style{font = r.f, font_size = 15}})
	ui.next({width = ui.px(r.width), height = ui.px(40), axis = .X})
	if ui.row(id = "###bar") {
		res := ui.tabs_ex("###tabs", r.labels[:r.n], nil, &r.sel, {reorder = true})
		if res.moved.from >= 0 {
			r.moved = res.moved
			r.moves += 1
			_ = ui.list_move(r.labels[:r.n], res.moved.from, res.moved.to, 0)
		}
		if res.changed { r.changes += 1 }
		if v := ui.strip_view("###tabs"); v != nil { r.view = v.key }
	}
	ui.end_build()
	free_all(context.temp_allocator)
}

@(private = "file")
start :: proc(r: ^Tx, labels: []string, width: f32 = 600) {
	font.init(&r.fonts)
	r.f, _ = font.load_embedded(&r.fonts, font.FALLBACK_UI_DATA)
	ui.apply_palette(&r.theme, ui.palette_of("Midnight"))
	ui.init(&r.s, &r.fonts, &r.theme)
	for l, i in labels { r.labels[i] = l }
	r.n, r.width, r.moved = len(labels), width, {-1, -1}
	build(r)
	build(r)
}

@(private = "file")
stop :: proc(r: ^Tx) {
	ui.destroy(&r.s)
	ui.theme_destroy(&r.theme)
	font.destroy(&r.fonts)
}

// The tabs' boxes as drawn in the last build, by index (their place for a screen reader: the tab lifted over the others
// is last in the tabs container).
@(private = "file")
tabs_of :: proc(r: ^Tx) -> (out: [8]^ui.Box) {
	walk :: proc(b: ^ui.Box, n: int, out: ^[8]^ui.Box) {
		for c := b.first; c != nil; c = c.next {
			if .Clickable in c.flags && c.a11y != nil && c.a11y.role == .Tab {
				if i := c.a11y.position - 1; i >= 0 && i < n { out[i] = c }
			} else {
				walk(c, n, out)
			}
		}
	}
	v := ui.box_from_key(r.view)
	if v == nil { return }
	walk(v, r.n, &out)
	return
}

@(private = "file")
mid :: proc(b: ^ui.Box) -> [2]f32 { return {(b.rect.min.x + b.rect.max.x) * 0.5, (b.rect.min.y + b.rect.max.y) * 0.5} }

@(private = "file")
press :: proc(r: ^Tx, at: [2]f32) {
	build(r, {{kind = .Mouse_Move, pos = at}, {kind = .Mouse_Press, pos = at, button = .Left}})
}

@(private = "file")
move :: proc(r: ^Tx, at: [2]f32) { build(r, {{kind = .Mouse_Move, pos = at}}) }

@(private = "file")
release :: proc(r: ^Tx, at: [2]f32) {
	build(r, {{kind = .Mouse_Release, pos = at, button = .Left}})
	build(r)
}

// A pointer drag of tab `i` by `dx`, in steps (the first past the threshold), let go there.
@(private = "file")
drag :: proc(r: ^Tx, i: int, dx: f32, let_go := true) -> (at: [2]f32) {
	at = mid(tabs_of(r)[i])
	press(r, at)
	steps := 6
	for k in 1 ..= steps {
		move(r, {at.x + dx * f32(k) / f32(steps), at.y})
	}
	at.x += dx
	if let_go { release(r, at) }
	return
}

@(test)
tabs_reorder_drag_moves_tab_0_after_tab_2 :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"One", "Two", "Six", "Ten"})
	defer stop(r)
	tabs := tabs_of(r)
	w0, w1, w2 := tabs[0].rect.max.x - tabs[0].rect.min.x, tabs[1].rect.max.x - tabs[1].rect.min.x, tabs[2].rect.max.x - tabs[2].rect.min.x
	x1 := tabs[1].rect.min.x
	at := drag(r, 0, w1 + w2, let_go = false)
	// held: the tab follows the pointer, the two it passed made room
	tabs = tabs_of(r)
	testing.expect_value(t, r.moves, 0)
	testing.expect(t, abs(mid(tabs[0]).x - at.x) <= 1, "the held tab under the pointer")
	testing.expect_value(t, tabs[1].rect.min.x, x1 - w0)
	release(r, at)
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 2})
	testing.expect_value(t, r.labels[2], "One")
	testing.expect_value(t, r.labels[0], "Two")
	testing.expect_value(t, r.sel, 2)   // (the chosen tab, "One", followed)
	testing.expect_value(t, r.changes, 0)
	// at rest, in the new order: every tab at its place
	build(r)
	tabs = tabs_of(r)
	testing.expect_value(t, tabs[0].rect.min.x, x1 - w0 + 0)
	testing.expect(t, !ui.needs_frame(&r.s), "at rest")
}

// Let go past its slot, the tab glides from where it was let go; the tabs it passed are at their places already: nothing
// jumps when the program reorders its list.
@(test)
tabs_reorder_lands_without_a_jump :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	r.animated = true
	start(r, {"One", "Two", "Six", "Ten"})
	defer stop(r)
	tabs := tabs_of(r)
	x0, w1, w2 := tabs[0].rect.min.x, tabs[1].rect.max.x - tabs[1].rect.min.x, tabs[2].rect.max.x - tabs[2].rect.min.x
	at := drag(r, 0, w1 + w2 + 10, let_go = false)
	for _ in 0 ..< 60 { move(r, at) }   // (the others settled where they make room)
	held := tabs_of(r)[0].rect.min.x
	build(r, {{kind = .Mouse_Release, pos = at, button = .Left}})
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 2})
	build(r)
	tabs = tabs_of(r)
	slot := x0 + w1 + w2
	testing.expect_value(t, tabs[0].rect.min.x, x0)        // ("Two": where it made room)
	testing.expect_value(t, tabs[1].rect.min.x, x0 + w1)   // ("Six")
	testing.expect(t, tabs[2].rect.min.x > slot && tabs[2].rect.min.x <= held, "\"One\" glides from where it was let go")
	for _ in 0 ..< 200 { build(r); if !ui.needs_frame(&r.s) { break } }
	testing.expect_value(t, tabs_of(r)[2].rect.min.x, slot)
	testing.expect(t, !ui.needs_frame(&r.s), "at rest")
}

@(test)
tabs_reorder_click_only_chooses :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"One", "Two", "Six"})
	defer stop(r)
	at := mid(tabs_of(r)[1])
	press(r, at)
	release(r, at)
	testing.expect_value(t, r.sel, 1)
	testing.expect_value(t, r.changes, 1)
	testing.expect_value(t, r.moves, 0)
	testing.expect_value(t, r.labels[0], "One")
}

@(test)
tabs_reorder_escape_cancels :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"One", "Two", "Six"})
	defer stop(r)
	tabs := tabs_of(r)
	x0 := tabs[0].rect.min.x
	at := drag(r, 0, tabs[1].rect.max.x - tabs[0].rect.min.x + 20, let_go = false)
	build(r, {{kind = .Key_Press, key = .Escape}})
	build(r)
	testing.expect_value(t, tabs_of(r)[0].rect.min.x, x0)   // (back at its place)
	// let go over the next tabs, or back on its own: nothing moves, nothing is chosen
	release(r, at)
	testing.expect_value(t, r.moves, 0)
	testing.expect_value(t, r.sel, 0)
	testing.expect_value(t, r.changes, 0)
	at = drag(r, 0, 30, let_go = false)
	build(r, {{kind = .Key_Press, key = .Escape}})
	release(r, mid(tabs_of(r)[0]))
	testing.expect_value(t, r.moves, 0)
	testing.expect_value(t, r.labels[0], "One")
	_ = at
}

@(test)
tabs_reorder_keyboard :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"One", "Two", "Six"})
	defer stop(r)
	at := mid(tabs_of(r)[0])
	press(r, at)
	release(r, at)   // (the focus on the chosen tab)
	build(r, {{kind = .Key_Press, key = .Right, mods = {.Ctrl, .Shift}}})
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 1})
	testing.expect_value(t, r.sel, 1)
	testing.expect_value(t, r.labels[1], "One")
	build(r)
	testing.expect_value(t, ui.focus_key(), tabs_of(r)[1].key)   // (the focus followed its tab)
	build(r, {{kind = .Key_Press, key = .Left, mods = {.Ctrl, .Shift}}})
	testing.expect_value(t, r.moved, ui.Tab_Move{1, 0})
	testing.expect_value(t, r.sel, 0)
	// at the first place, Left moves nothing
	build(r, {{kind = .Key_Press, key = .Left, mods = {.Ctrl, .Shift}}})
	testing.expect_value(t, r.moves, 2)
}

// A narrow tab takes a wide one's place once its edge is half into it, not after passing the whole of it.
@(test)
tabs_reorder_widths :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"W", "A much longer title", "X"})
	defer stop(r)
	tabs := tabs_of(r)
	wide := tabs[1].rect.max.x - tabs[1].rect.min.x
	drag(r, 0, wide * 0.5 - 8)
	testing.expect_value(t, r.moves, 0)
	drag(r, 0, wide * 0.5 + 8)
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 1})
	testing.expect_value(t, r.labels[1], "W")
	// the wide tab back before it: its edge half into the narrow one
	tabs = tabs_of(r)
	narrow := tabs[1].rect.max.x - tabs[1].rect.min.x
	drag(r, 0, narrow * 0.5 + 4)
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 1})
	testing.expect_value(t, r.labels[0], "W")
}

// A tab held at the strip's edge scrolls it, and lands among the tabs it brought into view.
@(test)
tabs_reorder_edge_scroll :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel"}, 260)
	defer stop(r)
	v := ui.box_from_key(r.view)
	testing.expect(t, ui.view_limit(v, .X) > 0, "the strip scrolls")
	testing.expect_value(t, v.view_off.x, 0)
	at := mid(tabs_of(r)[0])
	press(r, at)
	edge := [2]f32{v.rect.max.x - 4, at.y}
	for k in 1 ..= 4 { move(r, {at.x + (edge.x - at.x) * f32(k) / 4, at.y}) }
	for _ in 0 ..< 40 { build(r) }   // (held still at the edge)
	v = ui.box_from_key(r.view)
	testing.expect(t, v.view_off.x > 0, "scrolled")
	testing.expect_value(t, v.view_off.x, ui.view_limit(v, .X))
	release(r, edge)
	testing.expect_value(t, r.moved.from, 0)
	testing.expect(t, r.moved.to >= 5, "let go among the last tabs")
	testing.expect_value(t, r.labels[r.moved.to], "Alpha")
}

// Keyboard reorder must move .Focusable, s.focus_order, and a11y.selected in the same frame;
// shrinking the tab count while a tab is lifted clears stale s.tab_lifted;
// adding a tab mid-drag must still suppress click on release.
@(test)
tabs_reorder_keyboard_focus_a11y_stale_lifted_and_mid_drag_click :: proc(t: ^testing.T) {
	r := new(Tx)
	defer free(r)
	start(r, {"One", "Two", "Six"})
	defer stop(r)

	// 1. Keyboard Ctrl+Shift+Right: .Focusable, focus_order, and a11y.selected must update on the move frame.
	at := mid(tabs_of(r)[0])
	press(r, at)
	release(r, at)
	build(r, {{kind = .Key_Press, key = .Right, mods = {.Ctrl, .Shift}}})
	testing.expect_value(t, r.moved, ui.Tab_Move{0, 1})
	testing.expect_value(t, r.sel, 1)
	tabs := tabs_of(r)
	testing.expect(t, .Focusable not_in tabs[0].flags, "old index no longer Focusable")
	testing.expect(t, .Focusable in tabs[1].flags, "new index is Focusable")
	testing.expect(t, tabs[0].a11y.selected == false && tabs[1].a11y.selected == true, "a11y.selected follows moved tab")
	in_order := false
	old_in_order := false
	for e in r.s.focus_order {
		if e.key == tabs[1].key { in_order = true }
		if e.key == tabs[0].key { old_in_order = true }
	}
	testing.expect(t, in_order && !old_in_order, "focus_order updated to moved tab")

	// 2. Stale s.tab_lifted cleared when the lifted tab is removed.
	r.animated = true
	tabs = tabs_of(r)
	w := tabs[2].rect.max.x - tabs[2].rect.min.x
	_ = drag(r, 2, -w * 0.6, let_go = false)
	testing.expect_value(t, r.s.tab_lifted, tabs_of(r)[2].key)
	// Shrink tab list so tab 2 is no longer built: end_build must clear s.tab_lifted.
	r.n = 2
	r.sel = 0
	build(r)
	testing.expect_value(t, r.s.tab_lifted, ui.Key(0))
	build(r, {{kind = .Mouse_Release, pos = {0, 0}, button = .Left}})
	r.animated = false

	// 3. Mid-drag tab add forces !r.on, yet releasing over the dragged tab must NOT trigger a click.
	r.labels[0], r.labels[1], r.labels[2] = "One", "Two", "Six"
	r.n = 3
	r.sel = 0
	r.changes = 0
	build(r)
	build(r)
	tab1_mid := mid(tabs_of(r)[1])
	_ = drag(r, 1, 24, let_go = false)
	// Add a 4th tab mid-drag (makes !r.on), keep holding one frame, then release directly over tab 1.
	r.labels[3] = "Ten"
	r.n = 4
	move(r, tab1_mid)
	release(r, tab1_mid)
	testing.expect_value(t, r.changes, 0)
	testing.expect_value(t, r.sel, 0)
}
