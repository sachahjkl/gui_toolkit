package scenarios_test

// A field's drawn outline does not move with the keyboard focus: in every finish and at a fractional scale, the
// outermost pixels of a time field, a text field and a dropdown (their face, their edge, a ring around it) are where
// they were unfocused. The machined well dropped its lit rim, a pixel outside it, for an accent edge on its own edge:
// focused, the field looked a pixel smaller on each side (two at 1.875).

import "core:fmt"
import "core:testing"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(private = "file")
Outline :: struct { h, m, choice: int, field: ui.Line_Edit }

@(private = "file")
outline_build :: proc(s: ^session.Session) {
	o := (^Outline)(s.user)
	em := ui.font_size()
	ui.spacer(ui.px(em * 2))
	ui.next({width = ui.fill(), height = ui.children_sum(), axis = .X})
	if ui.row(id = "###fields") {
		ui.spacer(ui.px(em * 2))
		parts := [2]ui.Field_Part{{hi = 23, format = "%02d", wrap = true}, {hi = 55, step = 5, format = "%02d", before = ":", wrap = true}}
		values := [2]int{o.h, o.m}
		if ui.parts_field("###alarm", parts[:], values[:]) { o.h, o.m = values[0], values[1] }
		ui.spacer(ui.px(em * 2))
		ui.next({width = ui.px(em * 8)})
		ui.line_edit("###text", &o.field)
		ui.spacer(ui.px(em * 2))
		ui.dropdown("###choice", {"Small", "Medium", "Large"}, &o.choice)
	}
}

@(private = "file") NOT_FOUND :: 1000

// The outermost drawn pixel at the box's left (on its middle row) and at its top (on its middle column), from
// `reach` pixels outside it: the first that is not the ground (a faint halo is the ground).
@(private = "file")
outline_of :: proc(img: session.Image, b: ^ui.Box, reach: int) -> [2]int {
	lum :: proc(c: session.Color) -> int { return (int(c.r) + int(c.g) + int(c.b)) / 3 }
	y, x := int((b.rect.min.y + b.rect.max.y) * 0.5), int((b.rect.min.x + b.rect.max.x) * 0.5)
	ground := lum(session.pixel(img, int(b.rect.min.x) - reach, y))
	out := [2]int{NOT_FOUND, NOT_FOUND}
	for d in -reach ..< reach {
		if abs(lum(session.pixel(img, int(b.rect.min.x) + d, y)) - ground) > 24 { out.x = d; break }
	}
	for d in -reach ..< reach {
		if abs(lum(session.pixel(img, x, int(b.rect.min.y) + d)) - ground) > 24 { out.y = d; break }
	}
	return out
}

@(private = "file")
outline_stays :: proc(t: ^testing.T, finish: ui.Finish, scale: f32) {
	o := Outline{h = 7, m = 30}
	defer ui.line_edit_destroy(&o.field)
	pal := ui.palette_of("Graphite")
	pal.finish = finish
	s := session.start(t, {size = {900, 700}, dpi_scale = scale, palette = pal, user = &o, build = outline_build})
	session.wait_idle(s)
	reach := int(8 * scale)
	for name in ([?]string{"alarm", "text", "choice"}) {
		b := session.get(s, name)
		rest := outline_of(session.capture(s), b, reach)
		// (focused by the pointer: its drums open; then by the keyboard, the drums closed)
		session.click(s, name)
		session.wait_idle(s)
		clicked := outline_of(session.capture(s), b, reach)
		session.key(s, .Escape)
		session.wait_idle(s)
		kept := outline_of(session.capture(s), b, reach)
		seen := fmt.tprintf("%v at %v, %s", finish, scale, name)
		testing.expectf(t, rest.x != NOT_FOUND && rest.y != NOT_FOUND, "%s: an outline found", seen)
			testing.expectf(t, clicked == rest, "%s: the outline where it was, focused by a click: %v, %v at rest", seen, clicked, rest)
		testing.expectf(t, kept == rest, "%s: the outline where it was after Escape: %v, %v at rest", seen, kept, rest)
		session.click_at(s, {890, 690})
		session.wait_idle(s)
	}
}

@(test) a_field_s_outline_stays_focused_machined :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) { outline_stays(t, .Machined, 1) }) }
@(test) a_field_s_outline_stays_focused_machined_fractional :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) { outline_stays(t, .Machined, 1.875) }) }
@(test) a_field_s_outline_stays_focused_flat :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) { outline_stays(t, .Flat, 1.875) }) }
