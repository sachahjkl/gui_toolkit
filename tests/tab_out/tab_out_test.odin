// A tab dragged out of its bar (ui/tab_out.odin, src/md/features/tab-drag-out.md): the transport each system gets, the gap
// under the pointer, the machine from the press to each end (Window transport between two offscreen windows, Icon
// through a scripted system drag), the room the tabs make and the marker in a built bar, the drag icon's pixels.
//   odin test tests/tab_out -collection:gt=src -vet -define:ODIN_TEST_THREADS=1
package tab_out_test

import "core:fmt"
import "core:testing"
import "gt:platform"
import "gt:testkit/session"
import "gt:ui"

@(private = "file") TAB_PX :: f32(100)
@(private = "file") BAR_H :: f32(30)
@(private = "file") DETACH_PX :: f32(40)
@(private = "file") FAR_X :: 1000   // the second window's place on the screen

@(private = "file")
Rec :: struct {
	ends:     [dynamic]ui.Tab_Out_End,
	opened:   ^platform.Window,
	payloads: int,
}

@(private = "file")
program :: proc(r: ^Rec) -> ui.Tab_Out_Program {
	return {
		payload = proc(user: rawptr, tab: u64, d: ^platform.Drag_Data) {
			(^Rec)(user).payloads += 1
			append(&d.custom, platform.Drag_Entry{"application/x-test-tab", fmt.tprintf("%d", tab)})
		},
		open = proc(user: rawptr, tab: u64) -> (^platform.Window, [2]int) {
			r := (^Rec)(user)
			r.opened = platform.open_window_offscreen("carried", {400, 300})
			return r.opened, {50, 15}
		},
		ended = proc(user: rawptr, e: ui.Tab_Out_End) { append(&(^Rec)(user).ends, e) },
		user = r,
	}
}

@(private = "file")
edges_of :: proc(n: int, allocator := context.temp_allocator) -> []f32 {
	e := make([]f32, n + 1, allocator)
	for i in 0 ..= n { e[i] = f32(i) * TAB_PX }
	return e
}

@(private = "file")
tab_rect :: proc(i: int) -> ui.Rect { return {{f32(i) * TAB_PX, 0}, {f32(i + 1) * TAB_PX, BAR_H}} }

@(test)
each_system_gets_its_transport :: proc(t: ^testing.T) {
	testing.expect_value(t, ui.tab_out_transport(true, false, false), ui.Tab_Out_Transport.Window)
	testing.expect_value(t, ui.tab_out_transport(false, true, false), ui.Tab_Out_Transport.Carried)
	testing.expect_value(t, ui.tab_out_transport(false, false, false), ui.Tab_Out_Transport.Icon)
	// (another process can only take a system drag)
	testing.expect_value(t, ui.tab_out_transport(true, false, true), ui.Tab_Out_Transport.Icon)
	testing.expect_value(t, ui.tab_out_transport(false, true, true), ui.Tab_Out_Transport.Icon)
}

@(test)
the_gap_is_before_the_first_middle_after_the_pointer :: proc(t: ^testing.T) {
	e := edges_of(4)
	testing.expect_value(t, ui.tab_out_gap(e, -5), 0)
	testing.expect_value(t, ui.tab_out_gap(e, 49), 0)
	testing.expect_value(t, ui.tab_out_gap(e, 51), 1)
	testing.expect_value(t, ui.tab_out_gap(e, 260), 3)
	testing.expect_value(t, ui.tab_out_gap(e, 999), 4)
	testing.expect_value(t, ui.tab_out_gap(nil, 10), 0)
}

// Windows and X11: a real window follows the pointer from the moment the tab leaves its bar, steps aside over another
// window's bar, and the release there moves the tab.
@(test)
a_tab_goes_to_another_window_s_bar :: proc(t: ^testing.T) {
	a := platform.open_window_offscreen("a", {800, 600})
	b := platform.open_window_offscreen("b", {800, 600})
	defer { platform.destroy_window(a); platform.destroy_window(b) }
	platform.move_window(b, FAR_X, 0)
	rec: Rec
	defer delete(rec.ends)
	m := ui.Tab_Out{program = program(&rec)}
	defer ui.tab_out_destroy(&m)
	ui.tab_out_bar(&m, a, 1, {{0, 0}, {4 * TAB_PX, BAR_H}}, edges_of(4))
	ui.tab_out_bar(&m, b, 7, {{0, 0}, {3 * TAB_PX, BAR_H}}, edges_of(3))
	th := [2]f32{4, 4}

	testing.expect(t, ui.tab_out_press(&m, a, 1, 1, 42, tab_rect(1), {150, 15}))
	ui.tab_out_move(&m, {151, 15}, th, DETACH_PX)
	testing.expect_value(t, m.phase, ui.Tab_Out_Phase.Held)

	// along its own bar: the place past the third middle, the tabs around it make room, the marker in the hole
	ui.tab_out_move(&m, {260, 15}, th, DETACH_PX)
	testing.expect_value(t, m.phase, ui.Tab_Out_Phase.Lifted)
	testing.expect_value(t, m.transport, ui.Tab_Out_Transport.Window)
	testing.expect_value(t, m.place, ui.Tab_Out_Place{a, 1, 3})
	testing.expect(t, ui.tab_out_lifted(&m, a, 1, 1))
	testing.expect_value(t, ui.tab_out_shift(&m, a, 1, 0), 0)
	testing.expect_value(t, ui.tab_out_shift(&m, a, 1, 2), -TAB_PX)
	testing.expect_value(t, ui.tab_out_shift(&m, a, 1, 3), 0)
	r, ok := ui.tab_out_marker_rect(&m, a, 1)
	testing.expect(t, ok)
	testing.expect_value(t, r, ui.Rect{{200, 0}, {300, BAR_H}})
	ui.tab_out_run(&m)
	testing.expect(t, !m.started, "on its bar the transport waits")

	// off the bar, beyond the detach distance: the window opens under the pointer, held where the program said
	ui.tab_out_move(&m, {150, 200}, th, DETACH_PX)
	testing.expect(t, m.out)
	testing.expect_value(t, m.place, ui.Tab_Out_Place{})
	testing.expect_value(t, ui.tab_out_shift(&m, a, 1, 2), -TAB_PX)   // (the hole closed)
	ui.tab_out_run(&m)
	testing.expect(t, m.started && rec.opened != nil && m.window == rec.opened)
	defer if rec.opened != nil { platform.destroy_window(rec.opened) }
	testing.expect_value(t, platform.client_origin(rec.opened), [2]int{100, 185})

	// over the other window's bar: its second gap, its tabs from there make room, the window steps aside
	ui.tab_out_move(&m, {f32(FAR_X) + 150, 15}, th, DETACH_PX)
	testing.expect_value(t, m.place, ui.Tab_Out_Place{b, 7, 1})
	testing.expect_value(t, ui.tab_out_shift(&m, b, 7, 0), 0)
	testing.expect_value(t, ui.tab_out_shift(&m, b, 7, 1), TAB_PX)
	testing.expect_value(t, platform.client_origin(rec.opened).x, ui.TAB_OUT_OFF_SCREEN)
	testing.expect_value(t, m.announce, "Position 2 of 4")

	ui.tab_out_release(&m)
	testing.expect_value(t, len(rec.ends), 0)   // (the release is read in a build: the program hears it between frames)
	ui.tab_out_run(&m)
	testing.expect_value(t, m.phase, ui.Tab_Out_Phase.Idle)
	testing.expect_value(t, len(rec.ends), 1)
	if len(rec.ends) == 1 {
		e := rec.ends[0]
		testing.expect_value(t, e.kind, ui.Tab_Out_End_Kind.Moved)
		testing.expect_value(t, e.tab, 42)
		testing.expect_value(t, e.from, ui.Tab_Out_Place{a, 1, 1})
		testing.expect_value(t, e.to, ui.Tab_Out_Place{b, 7, 1})
		testing.expect(t, e.window == rec.opened, "the program closes the window it opened, now empty")
	}
}

// Released outside every bar: the window stays where the person let it go. Escape: nothing moves. A press released
// under the threshold: a click, no end.
@(test)
a_tab_ends_outside_cancelled_or_as_a_click :: proc(t: ^testing.T) {
	a := platform.open_window_offscreen("a", {800, 600})
	defer platform.destroy_window(a)
	rec: Rec
	defer delete(rec.ends)
	m := ui.Tab_Out{program = program(&rec)}
	defer ui.tab_out_destroy(&m)
	ui.tab_out_bar(&m, a, 1, {{0, 0}, {4 * TAB_PX, BAR_H}}, edges_of(4))
	th := [2]f32{4, 4}

	ui.tab_out_press(&m, a, 1, 0, 5, tab_rect(0), {50, 15})
	ui.tab_out_move(&m, {52, 15}, th, DETACH_PX)
	ui.tab_out_release(&m)
	ui.tab_out_run(&m)
	testing.expect_value(t, len(rec.ends), 0)
	testing.expect_value(t, m.phase, ui.Tab_Out_Phase.Idle)

	ui.tab_out_press(&m, a, 1, 0, 5, tab_rect(0), {50, 15})
	ui.tab_out_move(&m, {300, 400}, th, DETACH_PX)
	ui.tab_out_run(&m)
	ui.tab_out_move(&m, {320, 420}, th, DETACH_PX)
	ui.tab_out_release(&m)
	ui.tab_out_run(&m)
	testing.expect_value(t, len(rec.ends), 1)
	if len(rec.ends) == 1 {
		testing.expect_value(t, rec.ends[0].kind, ui.Tab_Out_End_Kind.New_Window)
		testing.expect_value(t, rec.ends[0].at, Maybe([2]int)([2]int{270, 405}))
	}
	platform.destroy_window(rec.opened)
	rec.opened = nil

	ui.tab_out_press(&m, a, 1, 2, 6, tab_rect(2), {250, 15})
	ui.tab_out_move(&m, {250, 300}, th, DETACH_PX)
	ui.tab_out_run(&m)
	ui.tab_out_cancel(&m)
	ui.tab_out_run(&m)
	testing.expect_value(t, len(rec.ends), 2)
	if len(rec.ends) == 2 {
		testing.expect_value(t, rec.ends[1].kind, ui.Tab_Out_End_Kind.Cancelled)
		testing.expect(t, rec.ends[1].window == rec.opened)
	}
	testing.expect_value(t, m.announce, "Tab not moved")
	if rec.opened != nil { platform.destroy_window(rec.opened) }
}

// Wayland without xdg-toplevel-drag: a system drag. Its window answers at once (the drop marker), a drop on its bar is
// a move there, a release outside every window a new window. (The drag's steps are scripted: the same drop target calls.)
@(test)
an_icon_drag_answers_and_ends :: proc(t: ^testing.T) {
	a := platform.open_window_offscreen("a", {800, 600})
	defer platform.destroy_window(a)
	rec: Rec
	defer delete(rec.ends)
	m := ui.Tab_Out{program = program(&rec), transport_set = .Icon}
	defer ui.tab_out_destroy(&m)
	ui.tab_out_bar(&m, a, 1, {{0, 0}, {4 * TAB_PX, BAR_H}}, edges_of(4))
	th := [2]f32{4, 4}

	ui.tab_out_press(&m, a, 1, 0, 9, tab_rect(0), {50, 15})
	ui.tab_out_move(&m, {50, 200}, th, DETACH_PX)
	testing.expect(t, m.out && m.transport == .Icon)
	platform.drag_script(a, {{pos = {100, 300}}, {pos = {360, 15}}})
	ui.tab_out_run(&m)
	testing.expect_value(t, rec.payloads, 1)
	testing.expect_value(t, len(rec.ends), 1)
	if len(rec.ends) == 1 {
		testing.expect_value(t, rec.ends[0].kind, ui.Tab_Out_End_Kind.Moved)
		testing.expect_value(t, rec.ends[0].to, ui.Tab_Out_Place{a, 1, 4})
		testing.expect(t, rec.ends[0].window == nil, "an icon opens no window before the release")
	}
	testing.expect(t, rec.opened == nil)

	ui.tab_out_press(&m, a, 1, 0, 9, tab_rect(0), {50, 15})
	ui.tab_out_move(&m, {50, 200}, th, DETACH_PX)
	platform.drag_script(a, {{pos = {100, 300}}, {pos = {-20, -20}}})
	ui.tab_out_run(&m)
	testing.expect_value(t, len(rec.ends), 2)
	if len(rec.ends) == 2 { testing.expect_value(t, rec.ends[1].kind, ui.Tab_Out_End_Kind.New_Window) }
}

// The icon: the tab at its size over the content's thumbnail, a border around their shape, translucent, held where the
// tab was held.
@(test)
the_icon_is_the_tab_over_its_content :: proc(t: ^testing.T) {
	W, H :: 700, 280
	px := make([]u8, W * H * 4)
	defer delete(px)
	for y in 0 ..< H {
		for x in 0 ..< W {
			p := px[(y * W + x) * 4:][:4]
			p[3] = 255
			if y < 20 { if x >= 10 && x < 40 { p[0] = 255 } } else { p[2] = 255 }
		}
	}
	frame := platform.Drag_Image{px, {W, H}, {}}
	border := [4]u8{9, 9, 9, 255}
	icon := ui.tab_out_icon(frame, {{10, 0}, {40, 20}}, {{0, 20}, {W, H}}, {5, 6}, border, {})
	defer delete(icon.rgba)
	// the content 700 x 260 to 320 wide: 118 tall, under the 200 at most
	testing.expect_value(t, icon.size, [2]int{322, 20 + 118 + 2})
	testing.expect_value(t, icon.offset, [2]int{6, 7})
	at :: proc(img: platform.Drag_Image, x, y: int) -> [4]u8 { p := img.rgba[(y * img.size.x + x) * 4:][:4]; return {p[0], p[1], p[2], p[3]} }
	k := ui.TAB_OUT_ICON_ALPHA
	alpha := u8(255 * k + 0.5)
	testing.expect_value(t, at(icon, 5, 5), [4]u8{255, 0, 0, alpha})       // the tab
	testing.expect_value(t, at(icon, 100, 60), [4]u8{0, 0, 255, alpha})    // the content
	testing.expect_value(t, at(icon, 0, 60), [4]u8{9, 9, 9, alpha})        // the border
	testing.expect_value(t, at(icon, 200, 5)[3], 0)                         // beside the tab: nothing

	// no picture of the window: a plate of the tab's size
	plate := ui.tab_out_icon({}, {{10, 0}, {40, 20}}, {}, {5, 6}, border, {1, 2, 3, 255})
	defer delete(plate.rgba)
	testing.expect_value(t, plate.size, [2]int{32, 22})
	testing.expect_value(t, at(plate, 5, 5), [4]u8{1, 2, 3, alpha})
}

////////////////////////////////
// in a built bar

@(private = "file")
Bar_App :: struct {
	m:    ui.Tab_Out,
	rec:  Rec,
}

@(private = "file")
bar_build :: proc(s: ^session.Session) {
	app := (^Bar_App)(s.user)
	ui.next({width = ui.px(3 * TAB_PX), height = ui.px(BAR_H)})
	bar := ui.build_box({}, "###bar")
	if ui.parent(bar) {
		for i in 0 ..< 3 {
			ui.next({width = ui.px(TAB_PX), height = ui.px(BAR_H)})
			b := ui.build_box({.Clickable, .Floating_X, .Floating_Y}, fmt.tprintf("###tab%d", i))
			b.fixed_pos = {f32(i) * TAB_PX + ui.tab_out_shift(&app.m, s.win, 1, i), 0}
			ui.tab_out_signal(&app.m, s.win, 1, i, u64(10 + i), ui.signal(b))
		}
		ui.tab_out_marker(&app.m, s.win, 1)
	}
	e := edges_of(3)
	for &v in e { v += bar.rect.min.x }
	ui.tab_out_bar(&app.m, s.win, 1, bar.rect, e)
}

// The person drags the first tab along its bar: the others close its hole and open the gap, the marker shows there;
// Escape puts everything back.
@(test)
a_built_bar_makes_room_and_shows_the_marker :: proc(t: ^testing.T) {
	app: Bar_App
	app.m.program = program(&app.rec)
	defer { ui.tab_out_destroy(&app.m); delete(app.rec.ends) }
	s := session.start(t, {build = bar_build, user = &app, size = {800, 400}, no_renderer = true})
	session.frames(s, 2)
	bar := session.get(s, "bar")
	o := bar.rect.min
	session.press(s, o + {50, 15})
	session.move(s, o + {120, 15})
	session.move(s, o + {160, 15})
	testing.expect_value(t, app.m.phase, ui.Tab_Out_Phase.Lifted)
	testing.expect_value(t, app.m.place, ui.Tab_Out_Place{s.win, 1, 2})
	marker := session.get(s, "tab_out_marker")
	testing.expect_value(t, marker.rect, ui.Rect{o + {TAB_PX, 0}, o + {2 * TAB_PX, BAR_H}})
	testing.expect_value(t, session.get(s, "tab1").rect.min.x, o.x)   // (moved into the hole)
	testing.expect_value(t, session.get(s, "tab2").rect.min.x, o.x + 2 * TAB_PX)

	session.key(s, .Escape)
	ui.tab_out_run(&app.m)
	testing.expect_value(t, app.m.phase, ui.Tab_Out_Phase.Idle)
	testing.expect(t, session.find(s, "tab_out_marker") == nil)
	testing.expect_value(t, len(app.rec.ends), 1)
	if len(app.rec.ends) == 1 { testing.expect_value(t, app.rec.ends[0].kind, ui.Tab_Out_End_Kind.Cancelled) }
	session.release(s, o + {160, 15})
	testing.expect_value(t, session.get(s, "tab1").rect.min.x, o.x + TAB_PX)

	// dropped in its own bar: a move to that gap (the program reorders)
	session.press(s, o + {50, 15})
	session.move(s, o + {120, 15})
	session.move(s, o + {260, 15})
	session.release(s, o + {260, 15})
	ui.tab_out_run(&app.m)
	testing.expect_value(t, len(app.rec.ends), 2)
	if len(app.rec.ends) == 2 {
		testing.expect_value(t, app.rec.ends[1].kind, ui.Tab_Out_End_Kind.Moved)
		testing.expect_value(t, app.rec.ends[1].to, ui.Tab_Out_Place{s.win, 1, 3})
	}
}
