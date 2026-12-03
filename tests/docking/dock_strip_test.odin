// A stack's tabs too many for its strip (ui/docking.odin, ui/strip.odin): they scroll with the toolkit's arrows, as
// every row of tabs does; the tab on top is in view, the stack's buttons stay at the end.
//   odin test tests/docking -collection:gt=src -vet -define:ODIN_TEST_THREADS=1
package docking_test

import "core:testing"
import "gt:testkit/session"
import "gt:ui"

@(private = "file") STRIP_TITLES := [?]string{"", "Alpha panel", "Beta panel", "Gamma panel", "Delta panel", "Epsilon panel"}

@(private = "file")
Strip_App :: struct { dock: ui.Dock }

@(private = "file")
strip_app_build :: proc(s: ^session.Session) {
	app := (^Strip_App)(s.user)
	ui.dock_begin(&app.dock, "###dock", {title = proc(user: rawptr, id: u32) -> string { return STRIP_TITLES[id] }, user = app})
	for p in u32(1) ..< len(STRIP_TITLES) { if ui.dock_panel(&app.dock, p) { ui.label("content###content") } }
	ui.dock_end(&app.dock)
}

@(test)
a_stacks_tabs_too_many_scroll_with_arrows :: proc(t: ^testing.T) {
	app: Strip_App
	ui.dock_init(&app.dock)
	defer ui.dock_destroy(&app.dock)
	// (one stack of five, the last on top, in a window too narrow for their titles)
	testing.expect(t, ui.dock_parse(&app.dock, "dock1 [a,b,c,d,*e]", id_of, nil))
	s := session.start(t, {build = strip_app_build, user = &app, size = {260, 300}, no_renderer = true})
	session.wait_idle(s)
	leaf := app.dock.main
	view := session.get(s, "strip_view")
	testing.expect(t, ui.view_limit(view, .X) > 0, "the tabs overflow their strip")
	testing.expect(t, session.find(s, "strip_left") != nil, "an arrow at the start: tabs hidden there")
	_, _, bar := ui.scrollbar_rects(view, .X)
	testing.expect(t, !bar, "no scroll bar")
	// the tab on top in view, clear of the arrow
	top := ui.box_from_key(ui.dock_tab_key(&app.dock, leaf, 5))
	if !testing.expect(t, top != nil, "the tab on top") { return }
	left := session.get(s, "strip_left")
	testing.expectf(t, top.rect.min.x >= left.rect.max.x - 0.5 && top.rect.max.x <= view.rect.max.x + 0.5, "in view: %v in %v after %v", top.rect, view.rect, left.rect)
	// the stack's menu at the strip's end, in the window
	menu := session.get(s, "dock_menu_btn")
	testing.expectf(t, menu.rect.max.x <= 260.5 && menu.rect.min.x >= view.rect.max.x - 0.5, "the menu's button after the tabs: %v", menu.rect)
}

// A strip a little short for its tabs: the widest give way first, down to the width of the others; a short title keeps
// all its words while a long one is cut (as a browser's tabs do).
@(test)
the_widest_tabs_give_way_first :: proc(t: ^testing.T) {
	Wide_App :: struct { dock: ui.Dock }
	WIDE_TITLES := [?]string{"", "a_rather_long_file_name_of_the_project.odin", "another_long_name_for_the_second.odin", "short.txt"}
	@(static) titles: [4]string
	titles = WIDE_TITLES
	app: Wide_App
	ui.dock_init(&app.dock)
	defer ui.dock_destroy(&app.dock)
	testing.expect(t, ui.dock_parse(&app.dock, "dock1 [a,b,*c]", id_of, nil))
	s := session.start(t, {user = &app, size = {700, 300}, no_renderer = true, build = proc(s: ^session.Session) {
		app := (^Wide_App)(s.user)
		ui.dock_begin(&app.dock, "###dock", {title = proc(user: rawptr, id: u32) -> string { return titles[id] }, user = app})
		for p in u32(1) ..= 3 { if ui.dock_panel(&app.dock, p) { ui.label("content###content") } }
		ui.dock_end(&app.dock)
	}})
	session.wait_idle(s)
	leaf := app.dock.main
	title_of :: proc(d: ^ui.Dock, leaf: i32, p: u32) -> ^ui.Box {
		tb := ui.box_from_key(ui.dock_tab_key(d, leaf, p))
		for b := tb.first; b != nil; b = b.next {
			for c := b.first; c != nil; c = c.next { if c.key == ui.key_from_string(b.key, "###dock_title") { return c } }
		}
		return nil
	}
	short := title_of(&app.dock, leaf, 3)
	long := title_of(&app.dock, leaf, 1)
	if !testing.expect(t, short != nil && long != nil, "the titles' boxes") { return }
	testing.expectf(t, short.size.x >= short.text_dim.x - 0.5, "short.txt keeps all its words: %v of %v", short.size.x, short.text_dim.x)
	testing.expectf(t, long.size.x < long.text_dim.x - 1, "the long title is cut: %v of %v", long.size.x, long.text_dim.x)
}