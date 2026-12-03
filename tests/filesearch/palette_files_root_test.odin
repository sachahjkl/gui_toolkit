package filesearch_test

// palette_files_root: the source opens and closes the index of a folder itself, on chores; an answer for a folder asked
// before, or for a source destroyed meanwhile, is closed and never taken.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import filesearch "gt:filesearch"
import "gt:fsx"
import "gt:testkit/session"
import "gt:ui"

@(private = "file")
Root_App :: struct {
	views: ui.Views,
	pal:   ui.Command_Palette,
	files: ui.Palette_Files,
	init:  bool,
}

@(private = "file")
root_build :: proc(s: ^session.Session) {
	app := (^Root_App)(s.user)
	ui.set_views(s.state, &app.views)
	if !app.init {
		app.init = true
		ui.palette_files_add(&app.pal, &app.files, {limit = 20})
	}
	_, _ = ui.palette_chosen(&app.pal)
}

@(private = "file")
one_file_tree :: proc(t: ^testing.T, tag, name: string) -> string {
	base := fmt.tprintf("%s/gt_filesearch_root_%s_%d", fsx.temp_dir(context.temp_allocator), tag, os.get_pid())
	_ = fsx.remove_tree(base)
	_ = os.make_directory_all(fmt.tprintf("%s/sub", base))
	_ = os.write_entire_file(fmt.tprintf("%s/sub/%s", base, name), transmute([]u8)string("x\n"))
	return strings.clone(base)
}

// The index came and its first scan ended: a search reads the whole folder (on a slow machine the index can come before
// its scan is done, wait_ms being a bound, not a promise; and before the scan began, the state says not scanning).
@(private = "file")
index_came :: proc(s: ^session.Session) -> bool {
	app := (^Root_App)(s.user)
	if app.files.opening || app.files.index == 0 { return false }
	// (a scan not begun yet says it is not scanning, with nothing read: the folder's one file read is the scan's end)
	st := filesearch.state(app.files.index)
	return !st.scanning && st.scanned >= 1
}

// The first file the source's index finds for `query` ("": none): the index's own search, the one the palette's
// source asks (palette_files_source_searches_and_records_open covers the palette's side).
@(private = "file")
first_hit :: proc(s: ^session.Session, query: string) -> string {
	app := (^Root_App)(s.user)
	if app.files.index == 0 { return "" }
	page, err := filesearch.search(app.files.index, query, {limit = 5}, context.temp_allocator)
	if err != .None || len(page.hits) == 0 { return "" }
	return page.hits[0].path
}

@(test)
palette_files_root_follows_the_folder :: proc(t: ^testing.T) {
	a := one_file_tree(t, "a", "schema.odin")
	b := one_file_tree(t, "b", "invoice.odin")
	defer { _ = fsx.remove_tree(a); _ = fsx.remove_tree(b); delete(a); delete(b) }
	app: Root_App
	defer { ui.palette_destroy(&app.pal); ui.palette_files_destroy(&app.files); ui.views_destroy(&app.views) }
	s := session.start(t, {build = root_build, user = &app, no_renderer = true, size = {800, 600}})
	session.frames(s, 2)

	// a folder: its index opens on a chore, and the source finds its files, typos forgiven
	ui.palette_files_root(&app.files, s.state, a, {wait_ms = 5_000})
	testing.expect(t, app.files.opening, "the index opens")
	session.wait_until(s, index_came, "the index of a")
	testing.expect(t, app.files.owned, "the source owns it")
	testing.expect(t, strings.has_suffix(first_hit(s, "shcema"), "schema.odin"), "a's file found")
	first := app.files.index

	// the same folder again: nothing opens
	ui.palette_files_root(&app.files, s.state, a)
	testing.expect(t, !app.files.opening && app.files.index == first, "the same root keeps its index")

	// two folders asked in a row: only the last one's index is taken
	ui.palette_files_root(&app.files, s.state, a)   // (a new ask after the next one: no-op, a is the root)
	ui.palette_files_root(&app.files, s.state, "")
	testing.expect_value(t, app.files.index, 0)
	ui.palette_files_root(&app.files, s.state, a, {wait_ms = 5_000})
	ui.palette_files_root(&app.files, s.state, b, {wait_ms = 5_000})
	session.wait_until(s, index_came, "the index of b")
	session.frames(s, 3)   // (a's answer, later or earlier, is dropped)
	testing.expect_value(t, app.files.root, b)
	testing.expect(t, strings.has_suffix(first_hit(s, "invoice"), "invoice.odin"), "b's file found")
	testing.expect_value(t, first_hit(s, "schema"), "")

	// no folder: the source answers nothing
	ui.palette_files_root(&app.files, s.state, "")
	testing.expect(t, app.files.index == 0 && !app.files.owned, "no index")
	testing.expect_value(t, first_hit(s, "invoice"), "")
}

// A query that found a file finds it again after a query that found nothing: at reopening, the answer to the other query
// is the source's snapshot, and the list ranked from it is not the answer to this query.
@(test)
palette_files_root_same_query_again :: proc(t: ^testing.T) {
	a := one_file_tree(t, "again", "invoice.odin")
	defer { _ = fsx.remove_tree(a); delete(a) }
	app: Root_App
	defer { ui.palette_destroy(&app.pal); ui.palette_files_destroy(&app.files); ui.views_destroy(&app.views) }
	s := session.start(t, {build = root_build, user = &app, no_renderer = true, size = {800, 600}})
	session.frames(s, 2)
	ui.palette_files_root(&app.files, s.state, a, {wait_ms = 5_000})
	session.wait_until(s, index_came, "the index")
	testing.expect(t, strings.has_suffix(first_hit(s, "invoice"), "invoice.odin"), "found")
	testing.expect_value(t, first_hit(s, "schema"), "")
	testing.expect(t, strings.has_suffix(first_hit(s, "invoice"), "invoice.odin"), "found again")
	testing.expect_value(t, first_hit(s, "schema"), "")
	testing.expect(t, strings.has_suffix(first_hit(s, "invoice"), "invoice.odin"), "found a third time")
}

// The source destroyed while its index still opens: the answer comes to no one, the index is closed, nothing leaks.
@(test)
palette_files_root_destroyed_while_opening :: proc(t: ^testing.T) {
	a := one_file_tree(t, "gone", "schema.odin")
	defer { _ = fsx.remove_tree(a); delete(a) }
	app: Root_App
	defer { ui.palette_destroy(&app.pal); ui.views_destroy(&app.views) }
	s := session.start(t, {build = root_build, user = &app, no_renderer = true, size = {800, 600}})
	session.frames(s, 2)
	ui.palette_files_root(&app.files, s.state, a)
	ui.palette_files_destroy(&app.files)
	testing.expect_value(t, app.files.index, 0)
	// a second source asks the same folder after it: once its index came, the first answer has come too (or the session
	// ends first and the job is lost: the memory tracker checks that nothing leaks either way)
	other: ui.Palette_Files
	defer ui.palette_files_destroy(&other)
	ui.palette_files_root(&other, s.state, a, {wait_ms = 5_000})
	session.wait_until(s, &other, proc(s: ^session.Session, pf: ^ui.Palette_Files) -> bool { return !pf.opening && pf.index != 0 }, "the second index")
	session.frames(s, 2)
	testing.expect(t, app.files.index == 0 && !app.files.owned, "the destroyed source took no index")
}
