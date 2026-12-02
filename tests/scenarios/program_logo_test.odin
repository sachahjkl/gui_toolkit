package scenarios_test

// The program's logo (ui.set_logo): its files decoded on a chore, then drawn by ui.logo in its box from the size that
// covers it, and by the About modal when its About_Info gives no logo of its own; before, the box keeps its room.

import "core:testing"
import paint "gt:paint"
import "gt:testkit/session"
import "gt:ui"

@(private = "file")
logo_png :: proc(side: int, c: [4]f32) -> []u8 {
	cv := paint.canvas_make(side, side, context.temp_allocator)
	for &p in cv.pixels { p = c }
	return paint.png_encode(cv, context.temp_allocator)
}

@(private = "file")
Logo_App :: struct {
	files: [2][]u8,
	set:   bool,
}

@(private = "file")
logo_build :: proc(s: ^session.Session) {
	app := (^Logo_App)(s.user)
	if !app.set {
		ui.set_logo(s.state, app.files[:])
		app.set = true
	}
	ui.next({width = ui.fill(), height = ui.fill(), axis = .X})
	if ui.row(id = "###r") {
		ui.space(10)
		ui.logo("logo", 40)
	}
}

// A picture near the box's size (36 px in a 40 px box) is drawn at its own pixels, centred: not stretched to the box.
@(test)
a_logo_near_the_box_size_is_drawn_at_its_pixels :: proc(t: ^testing.T) {
	app: Logo_App
	app.files = {logo_png(64, {1, 0, 0, 1}), logo_png(36, {0, 0, 1, 1})}
	s := session.start(t, {size = {200, 100}, user = &app, build = logo_build})
	b := session.get(s, "logo")
	session.wait_until(s, proc(s: ^session.Session) -> bool { return ui.logo_ready(s.state) }, "the logo decoded")
	session.frames(s, 2)
	img := session.capture(s)
	c := session.pixel(img, int(b.rect.min.x) + 20, int(b.rect.min.y) + 20)
	testing.expectf(t, c.b > 200 && c.r < 60, "the 36 px picture drawn: %v", c)
	edge := session.pixel(img, int(b.rect.min.x) + 1, int(b.rect.min.y) + 20)
	testing.expectf(t, edge.b < 200, "drawn at its 36 pixels, not stretched to the 40 px box: %v", edge)
}

@(test)
the_program_s_logo_is_drawn_once_decoded :: proc(t: ^testing.T) {
	app: Logo_App
	// (the larger one red, the smaller green: a 40 px box takes the 64 px one, the smallest that covers it)
	app.files = {logo_png(64, {1, 0, 0, 1}), logo_png(16, {0, 1, 0, 1})}
	s := session.start(t, {size = {200, 100}, user = &app, build = logo_build})
	b := session.get(s, "logo")
	testing.expect_value(t, b.rect.max.x - b.rect.min.x, f32(40))
	session.wait_until(s, proc(s: ^session.Session) -> bool { return ui.logo_ready(s.state) }, "the logo decoded")
	session.frames(s, 2)
	img := session.capture(s)
	c := session.pixel(img, int(b.rect.min.x) + 20, int(b.rect.min.y) + 20)
	testing.expectf(t, c.r > 200 && c.g < 60, "the 64 px picture drawn in the 40 px box: %v", c)
}

// Given multiple sizes within LOGO_NATIVE_SHARE (e.g. [16, 20, 32] for a 20 px box), ui.logo must pick the closest size (20),
// not the first match (16).
@(test)
closest_native_logo_size_is_picked :: proc(t: ^testing.T) {
	App3 :: struct { files: [3][]u8, set: bool }
	app := App3{
		files = {
			logo_png(16, {1, 0, 0, 1}),   // red: within 25% of 20 (|16-20| = 4 <= 5), NOT closest
			logo_png(20, {0, 1, 0, 1}),   // green: exact 20 px match
			logo_png(32, {0, 0, 1, 1}),   // blue
		},
	}
	s := session.start(t, {size = {200, 100}, user = &app, build = proc(s: ^session.Session) {
		app := (^App3)(s.user)
		if !app.set { ui.set_logo(s.state, app.files[:]); app.set = true }
		ui.next({width = ui.fill(), height = ui.fill(), axis = .X})
		if ui.row(id = "###r") {
			ui.space(10)
			ui.logo("logo20", 20)
		}
	}})
	b := session.get(s, "logo20")
	session.wait_until(s, proc(s: ^session.Session) -> bool { return ui.logo_ready(s.state) }, "the logo decoded")
	session.frames(s, 2)
	img := session.capture(s)
	c := session.pixel(img, int(b.rect.min.x) + 10, int(b.rect.min.y) + 10)
	testing.expectf(t, c.g > 200 && c.r < 60 && c.b < 60, "exact 20 px green logo picked over 16 px red: %v", c)
}
