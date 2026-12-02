package scenarios_test

// A row of tabs reordered by dragging (src/md/features/tab-reorder.md): the tab held is drawn over every other tab, while
// it is dragged and while it glides into its slot. Each tab is a swatch of its own colour; where the held tab crosses a
// tab built after it, the pixel is the held tab's.

import "core:fmt"
import "core:testing"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(private = "file")
Lift_Run :: struct {
	labels: [3]string,
	sel:    int,
}

@(private = "file")
lift_color :: proc(label: string) -> ui.Color {
	switch label {
	case "R": return {1, 0, 0, 1}
	case "G": return {0, 1, 0, 1}
	}
	return {0, 0, 1, 1}
}

@(private = "file")
lift_build :: proc(s: ^session.Session) {
	r := (^Lift_Run)(s.user)
	ui.next({width = ui.px(400), height = ui.px(40), axis = .X})
	if ui.row(id = "###lift_bar") {
		o := ui.Tabs_Options{style = .Underline, reorder = true}
		o.content = proc(_: rawptr, t: ui.Tab_Content) {
			ui.next({width = ui.px(80), height = ui.pct(1), bg = lift_color(t.label)})
			ui.build_box({.Draw_Background}, fmt.tprintf("###sw_%s", t.label))
		}
		res := ui.tabs_ex("###lift", r.labels[:], nil, &r.sel, o)
		if m := res.moved; m.from >= 0 { _ = ui.list_move(r.labels[:], m.from, m.to, 0) }
	}
}

// The pixel in the middle of where the swatches of `over` and `under` cross: `over`'s colour.
@(private = "file")
lift_expect_over :: proc(t: ^testing.T, s: ^session.Session, over, under: string, loc := #caller_location) {
	a, b := session.get(s, fmt.tprintf("sw_%s", over)), session.get(s, fmt.tprintf("sw_%s", under))
	x0, x1 := max(a.rect.min.x, b.rect.min.x), min(a.rect.max.x, b.rect.max.x)
	if !testing.expectf(t, x1 - x0 >= 4, "%s crosses %s: %v and %v", over, under, a.rect, b.rect, loc = loc) { return }
	img := session.capture(s)
	p := session.pixel(img, int((x0 + x1) * 0.5), int((a.rect.min.y + a.rect.max.y) * 0.5))
	c := lift_color(over)
	want := session.Color{u8(c.r * 255), u8(c.g * 255), u8(c.b * 255), 255}
	testing.expectf(t, session.near(p, want, 8), "%s over %s: %v, want %v", over, under, p, want, loc = loc)
}

@(test)
the_held_tab_is_drawn_over_the_others :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Lift_Run{labels = {"R", "G", "B"}}
	s := session.start(t, {size = {440, 80}, user = &r, build = lift_build})
	session.wait_idle(s)
	// held: R dragged over G, which is built after it
	from := session.center(session.get(s, "sw_R"))
	session.press(s, from)
	for k in 1 ..= 4 { session.move(s, {from.x + 10 * f32(k), from.y}) }
	lift_expect_over(t, s, "R", "G")
	session.release(s, {from.x + 40, from.y})
	session.wait_idle(s)
	testing.expect_value(t, r.labels, [3]string{"R", "G", "B"})
}) }

@(test)
the_landing_tab_glides_over_the_others :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Lift_Run{labels = {"R", "G", "B"}}
	s := session.start(t, {size = {440, 80}, user = &r, build = lift_build, animations = true})
	session.wait_idle(s)
	// B let go a little right of the first slot: it lands first, before R, and glides left over R
	x0 := session.get(s, "sw_R").rect.min.x
	from := session.center(session.get(s, "sw_B"))
	to := [2]f32{from.x - (session.get(s, "sw_B").rect.min.x - x0) + 14, from.y}
	session.press(s, from)
	for k in 1 ..= 8 { session.move(s, from + (to - from) * f32(k) / 8) }
	session.release(s, to)
	testing.expect_value(t, r.labels, [3]string{"B", "R", "G"})
	lift_expect_over(t, s, "B", "R")
	session.wait_idle(s)
}) }

// A lifted tab must stay within the tabs container (before ###tabs_after) so box_raise never puts it after o.after
// ("+") in paint order or tree/a11y order.
@(test)
the_lifted_tab_stays_before_tabs_after :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	After_Run :: struct {
		labels: [3]string,
		sel:    int,
	}
	r := After_Run{labels = {"R", "G", "B"}}
	s := session.start(t, {size = {440, 80}, user = &r, build = proc(s: ^session.Session) {
		r := (^After_Run)(s.user)
		ui.next({width = ui.px(400), height = ui.px(40), axis = .X})
		if ui.row(id = "###lift_bar") {
			o := ui.Tabs_Options{style = .Underline, reorder = true}
			o.content = proc(_: rawptr, t: ui.Tab_Content) {
				ui.next({width = ui.px(80), height = ui.pct(1), bg = lift_color(t.label)})
				ui.build_box({.Draw_Background}, fmt.tprintf("###sw_%s", t.label))
			}
			o.after = proc(_: rawptr) {
				ui.next({width = ui.px(40), height = ui.pct(1), bg = {1, 1, 0, 1}})
				_ = ui.build_box({.Clickable, .Draw_Background}, "###plus_btn")
			}
			res := ui.tabs_ex("###lift_after", r.labels[:], nil, &r.sel, o)
			if m := res.moved; m.from >= 0 { _ = ui.list_move(r.labels[:], m.from, m.to, 0) }
		}
	}})
	session.wait_idle(s)
	// Drag R past G: R is lifted (box_raise), yet ###tabs_items must still precede ###tabs_after inside strip_view.
	from := session.center(session.get(s, "sw_R"))
	session.press(s, from)
	for k in 1 ..= 4 { session.move(s, {from.x + 10 * f32(k), from.y}) }
	lift_expect_over(t, s, "R", "G")
	view := session.get(s, "strip_view")
	items_box := session.get(s, "tabs_items")
	after_box := session.get(s, "tabs_after")
	testing.expect(t, items_box.parent == view && after_box.parent == view, "tabs_items and tabs_after share strip_view")
	testing.expect(t, items_box.next == after_box && view.last == after_box, "tabs_after stays after lifted tab container")
	session.release(s, {from.x + 40, from.y})
	session.wait_idle(s)
}) }
