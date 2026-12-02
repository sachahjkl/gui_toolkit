package scenarios_test

// "Open with" (src/ui/open_with.odin, docs/menus.md): a program that builds the menu and nothing else gets the chooser
// of "Choose an application…": the State builds it at the end of its build.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "gt:desktop"
import "gt:fsx"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(private = "file")
Ow_Run :: struct {
	ow:   ui.Open_With,
	file: string,
}

// The program: an area whose right click opens a menu with "Open with". No other call of the toolkit's Open_With.
@(private = "file")
ow_build :: proc(s: ^session.Session) {
	r := (^Ow_Run)(s.user)
	ui.next({width = ui.fill(), height = ui.fill()})
	area := ui.build_box({.Clickable, .Draw_Background}, "###area")
	if ui.signal(area).right_clicked {
		ui.menu_open("ow_menu", ui.mouse_pos())
		ui.open_with_ask(&r.ow, s.state, r.file)
	}
	if ui.menu("ow_menu") {
		if ui.menu_submenu("Open with###ow_sub") {
			if ui.open_with_items(&r.ow, "ow") { ui.open_with_run(&r.ow) }
		}
	}
}

@(test)
open_with_chooser_needs_no_call_of_the_program :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	root := fmt.tprintf("%s/gui_toolkit_ow_chooser_%d", fsx.temp_dir(context.temp_allocator), os.get_pid())
	fsx.remove_tree(root)
	fsx.make_dirs(root)
	defer fsx.remove_tree(root)
	r: Ow_Run
	defer ui.open_with_destroy(&r.ow)
	r.file = fmt.tprintf("%s%sblob.zzz", root, ODIN_OS == .Windows ? "\\" : "/")
	r.ow.handlers_of = proc(path: string, allocator: runtime.Allocator) -> []desktop.Handler { return make([]desktop.Handler, 0, allocator) }
	r.ow.applications_of = proc(allocator: runtime.Allocator) -> []desktop.Handler {
		out := make([]desktop.Handler, 2, allocator)
		out[0] = {id = strings.clone("editor.desktop", allocator), name = strings.clone("Editor", allocator)}
		out[1] = {id = strings.clone("hex.desktop", allocator), name = strings.clone("Hex Viewer", allocator)}
		return out
	}
	r.ow.open = proc(path, id: string) -> bool {
		return os.write_entire_file(fmt.tprintf("%s.%s.opened", path, id), transmute([]byte)string("x")) == nil
	}
	// (Windows has its own dialog in place of the chooser: a stand-in that says it was asked, the system's never opens
	// on a test machine)
	when desktop.OPEN_WITH_DIALOG {
		r.ow.dialog = proc(path: string) -> bool {
			return os.write_entire_file(fmt.tprintf("%s.dialog", path), transmute([]byte)string("x")) == nil
		}
	}
	s := session.start(t, {size = {900, 700}, user = &r, build = ow_build})
	session.wait_idle(s)
	session.click_at(s, {80, 80}, .Right)
	session.frames(s, 3)
	sub := session.find_text(s, "Open with")
	if !testing.expect(t, sub != nil, "the submenu's row") { return }
	session.move(s, session.center(sub))
	session.advance(s, f64(s.state.feel.menu_hover_ms) + 40)
	session.wait_until(s, proc(s: ^session.Session) -> bool { return session.find_text(s, "Choose an application…") != nil }, "Choose an application…")
	session.click_text(s, "Choose an application…")
	when desktop.OPEN_WITH_DIALOG {
		Asked :: struct { path: string }
		session.wait_until(s, Asked{fmt.tprintf("%s.dialog", r.file)}, proc(s: ^session.Session, a: Asked) -> bool { return os.exists(a.path) }, "the system's dialog, with no call of the program")
		testing.expect(t, s.state.open_with_chooser == nil, "no chooser of the toolkit")
		return
	}
	session.wait_until(s, proc(s: ^session.Session) -> bool { return session.find_text(s, "Hex Viewer") != nil }, "the chooser, with no call of the program")
	// Unknown extension (.zzz -> application/octet-stream) must not offer "Always use for this type".
	testing.expect(t, session.find(s, "owc_always") == nil, "no default checkbox for unknown MIME type")
	session.type_text(s, "hex")
	session.frames(s, 2)
	session.click(s, "owc_open")
	Opened :: struct { path: string }
	session.wait_until(s, Opened{fmt.tprintf("%s.hex.desktop.opened", r.file)}, proc(s: ^session.Session, o: Opened) -> bool { return os.exists(o.path) }, "the file opened with the one chosen")
	testing.expect(t, !r.ow.choosing && s.state.open_with_chooser == nil, "the chooser closed")
})}

// Owner switches, chooser replacement, and destroying State before Open_With must leave no dangling pointers.
@(test)
open_with_owner_switch_and_state_destroy :: proc(t: ^testing.T) {
	when desktop.OPEN_WITH_DIALOG { return }
	no_handlers :: proc(path: string, allocator: runtime.Allocator) -> []desktop.Handler { return make([]desktop.Handler, 0, allocator) }
	one_app :: proc(allocator: runtime.Allocator) -> []desktop.Handler {
		out := make([]desktop.Handler, 1, allocator)
		out[0] = {id = strings.clone("a.desktop", allocator), name = strings.clone("App A", allocator)}
		return out
	}

	s1 := new(ui.State)
	ui.init(s1, nil, nil)
	s2 := new(ui.State)
	ui.init(s2, nil, nil)

	ow1: ui.Open_With
	ow1.handlers_of = no_handlers
	ow1.applications_of = one_app
	ow1.set_default = proc(path, id: string) -> bool { return true }

	ow2: ui.Open_With
	ow2.handlers_of = no_handlers
	ow2.applications_of = one_app
	ow2.set_default = proc(path, id: string) -> bool { return true }

	// Open chooser on s1, then switch ow1 to s2 via open_with_ask: s1 must be detached.
	ui.open_with_ask(&ow1, s1, "/tmp/a.txt")
	ui.open_with_choose(&ow1)
	testing.expect_value(t, s1.open_with_chooser, &ow1)
	testing.expect(t, ow1.choosing, "ow1 choosing on s1")

	ui.open_with_ask(&ow1, s2, "/tmp/b.txt")
	testing.expect(t, s1.open_with_chooser == nil, "s1 detached on owner switch")
	testing.expect(t, !ow1.choosing, "ow1 closed on owner switch")

	// Open chooser for ow1 on s2, then replace it with ow2: ow1 must close cleanly.
	ui.open_with_choose(&ow1)
	testing.expect_value(t, s2.open_with_chooser, &ow1)
	ui.open_with_ask(&ow2, s2, "/tmp/c.txt")
	ui.open_with_choose(&ow2)
	testing.expect_value(t, s2.open_with_chooser, &ow2)
	testing.expect(t, !ow1.choosing && ow1.apps == nil, "previous chooser closed and apps cleared")

	// Destroy and free s2 before open_with_destroy(&ow2): must detach ow2 cleanly and never UAF.
	ui.destroy(s2)
	free(s2)
	testing.expect(t, !ow2.choosing && ow2.owner == nil, "ow2 detached when s2 destroyed")
	ui.open_with_destroy(&ow2)

	// Also destroy and free s1 while ow1 is idle (still pointing at s2/s1) and destroy ow1 safely.
	ui.open_with_ask(&ow1, s1, "/tmp/d.txt")
	ui.destroy(s1)
	free(s1)
	ui.open_with_destroy(&ow1)
}
