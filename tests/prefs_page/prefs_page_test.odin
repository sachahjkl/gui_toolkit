// The settings page of a program's preferences (prefs_page): the search keeps what matches, a switch flips and resets,
// a choice is chosen, a field refuses a value out of range with its reason and takes a good one, a page is shown; the
// program hears of each change.
//   odin test tests/prefs_page -collection:gt=src -vet -define:ODIN_TEST_THREADS=1
package prefs_page_test

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "core:testing"
import config "gt:config"
import prefs_page "gt:prefs_page"
import "gt:testkit/session"
import "gt:ui"
import update "gt:update"

@(private = "file")
DEFS := [?]config.Def{
	{name = "net.cache", description = "Keep a cache of the responses.", kind = .Bool, default = {b = true}},
	{name = "net.max_body", description = "The largest response kept.", kind = .Int, default = {i = 1000}, bounded = true, min = 1, max = 100 << 10, value_kind = .Size, unit = .Kibibyte},
	{name = "net.timeout", description = "How long an answer may take.", kind = .Int, default = {i = 300}, bounded = true, min = 0, max = 5000, value_kind = .Duration},
	{name = "net.mirror", description = "Where the copies are fetched.", kind = .String, default = {s = "https://example.org/"}, value_kind = .Address},
	{name = "look.style", description = "How surfaces are drawn.", kind = .String, default = {s = "flat"}, choices = {"flat", "machined"}},
	{name = "look.zoom", description = "How large the interface is drawn.", kind = .Float, default = {f = 1}, bounded = true, min = 0.5, max = 2},
	{name = "look.shade", description = "How dark the screen is around a choice.", kind = .Float, default = {f = 0.45}, bounded = true, min = 0, max = 0.9, value_kind = .Fraction},
	{name = "look.keys", description = "What shows the window.", kind = .String, default = {s = "Ctrl+Shift+U"}, value_kind = .Keys},
	{name = "net.window_size", description = "The size the window was given.", kind = .String, default = {s = ""}, hidden = true},
}

@(private = "file")
PAGES := [?]prefs_page.Page_Info{{category = "net", title = "Network"}, {category = "gone", title = "Nothing here"}, {category = "look", title = "Look"}}

@(private = "file")
App :: struct {
	prefs:   config.Prefs,
	page:    prefs_page.Page,
	changed: [dynamic]string,
	updater: ^update.Updater,
	preview: f64,   // the last value a held slider showed (Page_Options.preview)
	closed:  bool,  // the settings closed: the page is not built
}

@(private = "file")
app_build :: proc(s: ^session.Session) {
	app := (^App)(s.user)
	if app.closed { return }
	ui.next({width = ui.fill(), height = ui.fill()})
	prefs_page.build(&app.page, &app.prefs, {user = app, version = "Sample 1.2.3", pages = PAGES[:], updater = app.updater, update_pref = "net.cache", problem = proc(user: rawptr, name: string) -> string {
		return name == "look.keys" && config.string_of(&(^App)(user).prefs, "look.keys") == "Ctrl+Alt+Delete" ? "Windows holds it" : ""
	}, changed = proc(user: rawptr, name: string) {
		app := (^App)(user)
		append(&app.changed, strings.clone(name))
	}, preview = proc(user: rawptr, name: string, value: f64) {
		if name == "look.zoom" { (^App)(user).preview = value }
	}})
}

@(private = "file")
app_start :: proc(t: ^testing.T, app: ^App, query := "") -> ^session.Session {
	app.prefs = config.prefs_make()
	config.register(&app.prefs, DEFS[:])
	prefs_page.focus_search(&app.page)
	s := session.start(t, {size = {1200, 700}, build = app_build, user = app})
	if query != "" { session.type_text(s, query) }
	return s
}

@(private = "file")
app_end :: proc(app: ^App) {
	prefs_page.destroy(&app.page)
	config.prefs_destroy(&app.prefs)
	for n in app.changed { delete(n) }
	delete(app.changed)
}

@(test)
the_search_keeps_what_matches :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "largest")
	testing.expect(t, session.find_text(s, "Max body") != nil, "the preference that matches shows")
	testing.expect(t, session.find_text(s, "Cache") == nil, "the others do not")
	testing.expect(t, session.find_text(s, "NETWORK") != nil, "under its page's title")
}

@(test)
a_switch_flips_and_resets :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "cache")
	session.click(s, "sw")
	testing.expect(t, !config.bool_of(&app.prefs, "net.cache"), "a click flips the switch")
	testing.expect(t, len(app.changed) == 1 && app.changed[0] == "net.cache", "the program hears of it")
	session.click(s, "reset")
	testing.expect(t, config.bool_of(&app.prefs, "net.cache"), "the reset button puts the default back")
	testing.expect_value(t, len(app.changed), 2)
	testing.expect(t, session.find(s, "reset") == nil, "and goes: the value is the default")
}

@(test)
a_choice_is_chosen :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "surfaces")
	session.click_text(s, "Machined")
	testing.expect_value(t, config.string_of(&app.prefs, "look.style"), "machined")
}

@(test)
a_field_refuses_a_value_out_of_range :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "largest")
	session.click(s, "field")
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "200000")
	session.key(s, .Return)
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 1000)
	testing.expect(t, session.find_text(s, "out of range: 1 KiB to 100 MiB") != nil, "the reason shows under the line, its bounds as sizes")
	testing.expect_value(t, len(app.changed), 0)
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "12")
	session.key(s, .Return)
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 12)
	testing.expect(t, len(app.changed) == 1 && app.changed[0] == "net.max_body", "the program hears of the good one")
}

// The carved line is between two lines of a group: the Network page's four lines have three, none under the last.
@(test)
the_rule_is_between_two_lines :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	body := session.find(s, "prefs_body")
	if !testing.expect(t, body != nil, "the page's body") { return }
	rules, lines: int
	last: ^ui.Box
	for c := body.first; c != nil; c = c.next {
		if .Groove in c.flags { rules += 1 }
		if c.first != nil || .Groove in c.flags { last = c }
	}
	for name in ([]string{"set_net.cache", "set_net.max_body", "set_net.timeout", "set_net.mirror"}) {
		if session.find(s, name) != nil { lines += 1 }
	}
	testing.expect_value(t, lines, 4)
	testing.expect_value(t, rules, 3)
	testing.expect(t, last != nil && .Groove not_in last.flags, "no rule under the last line")
}

// A size typed with a suffix is set in the setting's unit, and the field shows it in its largest exact unit.
@(test)
a_size_is_typed_with_its_suffix :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "largest")
	testing.expect(t, session.find_text(s, "1000 KiB") != nil, "the field shows the size with its unit")
	session.click(s, "field")
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "4 MiB")
	session.key(s, .Return)
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 4096)
	session.frames(s, 2)
	testing.expect(t, session.find_text(s, "4 MiB") != nil, "and shows it so")
}

// A time is a number with its unit after it, and its field reads the unit's suffixes.
@(test)
a_duration_shows_its_unit :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "answer may take")
	v := session.get(s, "value")
	if testing.expect(t, v.a11y != nil, "the number says its value") { testing.expect_value(t, v.a11y.value, "300 ms") }
	testing.expect(t, session.find_text(s, "ms") != nil, "its unit is written")
	session.click(s, "value")
	session.frames(s, 2)
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "1.5 s")
	session.key(s, .Return)
	session.frames(s, 2)
	testing.expect_value(t, config.int_of(&app.prefs, "net.timeout"), 1500)
}

// An address with no scheme is refused, and the line says what an address is.
@(test)
an_address_without_its_scheme_is_refused :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "copies are fetched")
	session.click(s, "field")
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "example.org")
	session.key(s, .Return)
	testing.expect_value(t, config.string_of(&app.prefs, "net.mirror"), "https://example.org/")
	testing.expect(t, session.find_text(s, "not a valid value for this type: an address with its scheme: https://…") != nil, "the reason says what is taken")
	testing.expect_value(t, len(app.changed), 0)
}

@(test)
a_page_is_shown :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	testing.expect(t, session.find_text(s, "Cache") != nil, "the first page shows")
	testing.expect(t, session.find_text(s, "Nothing here") == nil, "a page with no preference is not shown")
	session.click(s, "nav1")
	testing.expect(t, session.find_text(s, "Style") != nil, "the page clicked shows")
	testing.expect(t, session.find_text(s, "Cache") == nil, "the other no more")
}

// A hidden preference (the program's own) is on no page, and the search does not find it.
@(test)
a_hidden_preference_is_on_no_page :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	testing.expect(t, session.find_text(s, "Cache") != nil, "its page shows")
	testing.expect(t, session.find(s, "set_net.window_size") == nil, "not the hidden one")
	app_end(&app)
	app = {}
	s = app_start(t, &app, "window")
	testing.expect(t, session.find_text(s, "Window size") == nil, "the search does not find it")
}

// A preference's line is as tall as its words and its control: a field, with its unit or not, makes it no taller.
@(test)
a_line_is_as_tall_as_its_words :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	em := ui.font_size()
	for name in ([]string{"set_net.cache", "set_net.max_body"}) {
		b := session.find(s, name)
		testing.expectf(t, b != nil, "%s is shown", name)
		if b == nil { continue }
		h := b.rect.max.y - b.rect.min.y
		testing.expectf(t, h < em * 6, "%s: %.0f px tall (an em is %.0f)", name, h, em)
	}
}

// A preference that holds a key combination is recorded: a click, the keys pressed, saved as their text; what the program
// says of it shows under its line.
@(test)
a_shortcut_is_recorded_by_its_keys :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "shows the window")
	testing.expect(t, session.find_text(s, "Ctrl+Shift+U") != nil, "its keys show")
	session.click(s, "keys")
	testing.expect(t, prefs_page.editing(&app.page), "while it records, Escape is its own")
	session.key(s, .Delete, {.Ctrl, .Alt})
	testing.expect_value(t, config.string_of(&app.prefs, "look.keys"), "Ctrl+Alt+Delete")
	testing.expect(t, len(app.changed) == 1 && app.changed[0] == "look.keys", "the program hears of it")
	testing.expect(t, session.find_text(s, "Windows holds it") != nil, "the program's word under the line")
}

// The line of the update preference says the Updater's state, and its Check now asks: a server that cannot be reached says
// so there.
@(test)
the_updater_shows_under_its_preference :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	base, _ := os.temp_directory(context.temp_allocator)
	app.updater = update.updater_start({product = {name = "app", sign_context = "app-update-v1\n"}, folder = "http://127.0.0.1:1/", current = "1.0.0", exe = fmt.tprintf("%s/no-such-app", base)})
	defer update.updater_stop(app.updater)
	s := app_start(t, &app, "cache")
	testing.expect(t, session.find_text(s, "Not checked yet.") != nil, "its state")
	session.click(s, "update_check")
	deadline := time.time_add(time.now(), 10 * time.Second)
	for update.status(app.updater).serial < 2 && time.diff(time.now(), deadline) > 0 { time.sleep(5 * time.Millisecond) }
	session.frame(s)
	testing.expect(t, update.status(app.updater).failed, "the check failed")
	found := false
	if b := session.find_text(s, update.status_words(update.status(app.updater))); b != nil { found = true }
	testing.expect(t, found, "said under the line")
}

// Check now keeps its words on one line on a page of a normal width: its row has a width of its own, not the program's
// base width (text_size() of a row with no text: a few pixels, which wrapped the words to their widest one).
@(test)
the_update_button_keeps_its_words_on_one_line :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	base, _ := os.temp_directory(context.temp_allocator)
	app.updater = update.updater_start({product = {name = "app"}, folder = "http://127.0.0.1:1/", current = "1.0.0", exe = fmt.tprintf("%s/no-such-app", base)})
	defer update.updater_stop(app.updater)
	s := app_start(t, &app, "cache")
	b := session.find(s, "update_check")
	testing.expect(t, b != nil, "Check now")
	if b == nil { return }
	words := session.find(s, "t", within = b)
	testing.expect(t, words != nil, "its words")
	if words == nil { return }
	wide := words.rect.max.x - words.rect.min.x
	tall := words.rect.max.y - words.rect.min.y
	testing.expectf(t, wide + 0.5 >= words.text_dim.x, "as wide as its words on one line: %v < %v", wide, words.text_dim.x)
	testing.expectf(t, tall < 1.5 * words.text_dim.y, "one line tall: %v for a line of %v", tall, words.text_dim.y)
}

// A copy a package manager updates says so, and offers nothing.
@(test)
a_managed_copy_offers_nothing :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	app.updater = update.updater_start({product = {name = "app"}, folder = "http://127.0.0.1:1/", current = "1.0.0", exe = "/nix/store/x-app/bin/app"})
	defer update.updater_stop(app.updater)
	s := app_start(t, &app, "cache")
	testing.expect(t, session.find_text(s, "A package manager updates this copy.") != nil)
	testing.expect(t, session.find(s, "update_check") == nil, "no Check now")
}

// A number's slider dragged and let go keeps where it was let go: the page keeps the value while the button is down, the
// release writes it.
@(test)
a_slider_keeps_where_it_was_let_go :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "interface is drawn")
	sl := session.get(s, "slider")
	r := sl.rect
	from := [2]f32{r.min.x + (r.max.x - r.min.x) * (1 - 0.5) / 1.5, (r.min.y + r.max.y) * 0.5}   // (1 on 0.5 .. 2)
	to := [2]f32{r.max.x - 2, from.y}
	session.drag(s, from, to)
	session.frames(s, 2)
	got := config.float_of(&app.prefs, "look.zoom")
	testing.expectf(t, got > 1.8, "the value let go is kept: %v", got)
	testing.expect(t, len(app.changed) > 0 && app.changed[len(app.changed) - 1] == "look.zoom", "the program is told")
}

// A number's unit is written as it is, "%" too.
@(test)
a_number_writes_its_unit :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "dark the screen")
	v := session.get(s, "value")
	testing.expect(t, v.a11y != nil, "the number says its value")
	if v.a11y != nil { testing.expect_value(t, v.a11y.value, "45 %") }
}

// A number's slider held shows its value at once (Page_Options.preview: the program applies it), the preference written at the release.
@(test)
a_held_slider_previews_its_value :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "interface is drawn")
	sl := session.get(s, "slider")
	r := sl.rect
	from := [2]f32{r.min.x + (r.max.x - r.min.x) * (1 - 0.5) / 1.5, (r.min.y + r.max.y) * 0.5}   // (1 on 0.5 .. 2)
	to := [2]f32{r.max.x - 2, from.y}
	session.press(s, from)
	session.move(s, to)
	session.frames(s, 2)
	testing.expectf(t, app.preview > 1.8, "previewed while held: %v", app.preview)
	testing.expect_value(t, config.float_of(&app.prefs, "look.zoom"), 1)   // (not written yet)
	session.release(s, to)
	session.frames(s, 2)
	testing.expect(t, config.float_of(&app.prefs, "look.zoom") > 1.8, "written at the release")
}

@(private = "file")
Palette_App :: struct {
	using app: App,
	pal:       ui.Command_Palette,
	settings:  prefs_page.Palette_Settings,
	opened:    int,      // the times the settings source asked the program to show its settings
	show:      bool,     // open the palette in the next build
	typed:     string,   // what it opens with
	pages:     []prefs_page.Page_Info,   // the page options' pages: the source asks for them when it reads
}

// The page options as they are now (the settings source asks for them each time it reads or acts).
@(private = "file")
palette_app_options :: proc(user: rawptr) -> prefs_page.Page_Options {
	app := (^Palette_App)(user)
	return {pages = app.pages, user = app, changed = proc(user: rawptr, name: string) {
		app := (^Palette_App)(user)
		append(&app.changed, strings.clone(name))
	}}
}

// (the window command first, as a program reads its keys before it builds its page; the toolkit's sources act in
// palette_chosen)
@(private = "file")
palette_app_build :: proc(s: ^session.Session) {
	app := (^Palette_App)(s.user)
	ui.palette_keys(&app.pal)
	if app.show { app.show = false; ui.palette_open(&app.pal, app.typed) }
	_, _ = ui.palette_chosen(&app.pal)
	app_build(s)
}

@(private = "file")
palette_app_start :: proc(t: ^testing.T, app: ^Palette_App) -> ^session.Session {
	app.prefs = config.prefs_make()
	config.register(&app.prefs, DEFS[:])
	if app.pages == nil { app.pages = PAGES[:] }
	prefs_page.palette_settings_add(&app.pal, &app.settings, &app.prefs, &app.page, palette_app_options, proc(user: rawptr) { (^Palette_App)(user).opened += 1 }, app)
	prefs_page.focus_search(&app.page)
	return session.start(t, {size = {1200, 700}, build = palette_app_build, user = app})
}

// The palette's list came: no ranking in flight, no source reading.
@(private = "file")
palette_wait :: proc(s: ^session.Session, app: ^Palette_App) {
	session.wait_until(s, app, proc(s: ^session.Session, app: ^Palette_App) -> bool { return !ui.palette_busy(&app.pal) && ui.palette_row_count(&app.pal) > 0 }, "the palette's list")
}

// The settings source: one item per preference shown (not a hidden one), under its page; Enter on one that is no switch
// unfolds its control in the palette (the run mode), and the program is not asked to show its settings.
@(test)
a_setting_from_the_palette :: proc(t: ^testing.T) {
	app: Palette_App
	defer app_end(&app.app)
	defer ui.palette_destroy(&app.pal)
	s := palette_app_start(t, &app)
	testing.expect(t, slice_has(ui.palette_prefixes(&app.pal), ": Settings"), "the prefix of the settings")
	app.show, app.typed = true, ":"
	palette_wait(s, &app)
	testing.expect_value(t, ui.palette_row_count(&app.pal), 8)   // (the nine of DEFS but the hidden one)
	ids := make([dynamic]string, context.temp_allocator)
	for i in 0 ..< ui.palette_row_count(&app.pal) { _, id, _ := ui.palette_row(&app.pal, i); append(&ids, id) }
	testing.expect(t, slice_has(ids[:], "look.style"), "look.style is there")
	testing.expect(t, !slice_has(ids[:], "net.window_size"), "not the hidden one")
	testing.expect(t, session.find_text(s, "Settings · Look") != nil, "under its page")
	session.type_text(s, "style")
	session.wait_until(s, &app, proc(s: ^session.Session, app: ^Palette_App) -> bool {
		_, id, ok := ui.palette_row(&app.pal, 0)
		return !ui.palette_busy(&app.pal) && ok && id == "look.style"
	}, "look.style first")
	session.key(s, .Return)
	session.wait_until(s, &app, proc(s: ^session.Session, app: ^Palette_App) -> bool { return ui.palette_run_level(&app.pal) == .Control }, "its control unfolded")
	_, id, _, _ := ui.palette_run_item(&app.pal)
	testing.expect_value(t, id, "look.style")
	testing.expect(t, ui.palette_is_open(&app.pal), "the palette stays")
	testing.expect(t, session.find(s, "sub_1") != nil, "its choices, a sub-list under its row")
	testing.expect_value(t, app.opened, 0)
}

// A switch from the palette: Enter flips it, the palette stays open, its mark follows, the list is not ranked again.
@(test)
a_switch_flips_from_the_palette :: proc(t: ^testing.T) {
	app: Palette_App
	defer app_end(&app.app)
	defer ui.palette_destroy(&app.pal)
	s := palette_app_start(t, &app)
	app.show, app.typed = true, ":cache"
	palette_wait(s, &app)
	_, id, _ := ui.palette_row(&app.pal, 0)
	testing.expect_value(t, id, "net.cache")
	testing.expect(t, app.settings.source.mark(&app.settings.source, "net.cache"), "on: its mark")
	rankings := app.pal.rankings
	session.key(s, .Return)
	session.wait_until(s, &app, proc(s: ^session.Session, app: ^Palette_App) -> bool { return !config.bool_of(&app.prefs, "net.cache") }, "the switch off")
	session.frames(s, 2)
	testing.expect(t, ui.palette_is_open(&app.pal), "the palette stays open")
	testing.expect(t, !app.settings.source.mark(&app.settings.source, "net.cache"), "off: no mark")
	testing.expect_value(t, app.pal.rankings, rankings)
	testing.expect(t, slice_has(app.changed[:], "net.cache"), "the program hears of it")
	testing.expect_value(t, app.opened, 0)
}

// The settings source is added once: it asks for the page options when it reads, so options made again (a new slice)
// need no new add; a second add does nothing.
@(test)
the_settings_source_reads_its_options_when_it_needs_them :: proc(t: ^testing.T) {
	app: Palette_App
	defer app_end(&app.app)
	defer ui.palette_destroy(&app.pal)
	app.pages = PAGES[:1]   // (the Network page alone)
	s := palette_app_start(t, &app)
	app.show, app.typed = true, ":"
	palette_wait(s, &app)
	testing.expect_value(t, ui.palette_row_count(&app.pal), 4)   // (net.cache, net.max_body, net.timeout, net.mirror; not the hidden one)
	session.key(s, .Escape)
	session.wait_until(s, &app, proc(s: ^session.Session, app: ^Palette_App) -> bool { return !ui.palette_is_open(&app.pal) }, "the palette closed")
	// the program's options made again (another slice): no new add, a new version of the pages
	app.pages = PAGES[:]
	prefs_page.palette_settings_add(&app.pal, &app.settings, &app.prefs, &app.page, palette_app_options, nil, &app)   // (a second add: nothing)
	testing.expect(t, app.settings.open != nil, "the first add's still")
	app.settings.source.version += 1
	app.show = true
	// (the list of the last opening stays until the new read is ranked: wait for the new one, not for any list)
	session.wait_until(s, &app, proc(s: ^session.Session, app: ^Palette_App) -> bool {
		return !ui.palette_busy(&app.pal) && ui.palette_row_count(&app.pal) == 8
	}, "the eight settings of every page, read again for the new version")
}

// The settings shown, their search field with the keyboard: the window command's key opens the palette, which finds
// the settings.
@(test)
the_palette_opens_from_the_settings :: proc(t: ^testing.T) {
	app: Palette_App
	defer app_end(&app.app)
	defer ui.palette_destroy(&app.pal)
	s := palette_app_start(t, &app)
	session.type_text(s, "cache")
	testing.expect_value(t, ui.line_edit_string(&app.page.query), "cache")
	session.key(s, .K, {.Ctrl})
	session.frames(s, 2)
	testing.expect(t, ui.palette_is_open(&app.pal), "Ctrl+K opens the palette while the settings' field has the keyboard")
	testing.expect_value(t, ui.line_edit_string(&app.page.query), "cache")
	session.type_text(s, "max")
	palette_wait(s, &app)
	testing.expect(t, session.find_text(s, "Max body") != nil, "the palette finds the settings")
}

// The search the palette put there is for that visit: closed and opened again, the settings show the page the person
// had, the search empty. A search the person typed stays, as the last page does.
@(test)
a_setting_from_the_palette_goes_when_the_settings_close :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	session.frames(s, 2)
	app.closed = true
	session.frames(s, 2)
	prefs_page.show(&app.page, &app.prefs, {pages = PAGES[:]}, "look.style")
	app.closed = false
	session.frames(s, 2)
	testing.expect(t, session.find(s, "set_look.style") != nil, "opened on the one chosen")
	testing.expect(t, session.find(s, "set_net.cache") == nil, "alone")
	app.closed = true
	session.frames(s, 2)
	prefs_page.focus_search(&app.page)
	app.closed = false
	session.frames(s, 2)
	testing.expect_value(t, ui.line_edit_string(&app.page.query), "")
	testing.expect_value(t, app.page.current, "")   // (the page the person had: the first)
	testing.expect(t, session.find(s, "set_net.cache") != nil, "the first page, whole")

	// (the person's own search: kept across a close)
	session.type_text(s, "surfaces")
	session.frames(s, 2)
	app.closed = true
	session.frames(s, 2)
	app.closed = false
	session.frames(s, 2)
	testing.expect_value(t, ui.line_edit_string(&app.page.query), "surfaces")

	// (a jump the person then changed is theirs too)
	prefs_page.show(&app.page, &app.prefs, {pages = PAGES[:]}, "net.cache")
	session.frames(s, 2)
	session.type_text(s, "x")
	session.frames(s, 2)
	app.closed = true
	session.frames(s, 2)
	app.closed = false
	session.frames(s, 2)
	q := ui.line_edit_string(&app.page.query)
	testing.expect(t, q != "" && q != "\"net.cache\"", "the changed search stays")
}

@(private = "file")
slice_has :: proc(xs: []string, x: string) -> bool {
	for y in xs { if y == x { return true } }
	return false
}

// A search lights its words in the title (drawn as rich runs) and still matches words that appear only in the description.
@(test)
a_search_lights_its_words :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "cache")
	session.frames(s, 2)
	row := session.find(s, "set_net.cache")
	if !testing.expect(t, row != nil, "matching row shows") { return }
	title := session.find(s, "t", within = row)
	testing.expect(t, title != nil && title.custom != nil && ui.box_text(title) == "Cache", "title drawn as rich runs for match highlight")
	testing.expect(t, session.find(s, "d", within = row) == nil, "no inline description box")
}

// The program's version, at the bottom of the pages.
@(test)
the_version_shows :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app)
	testing.expect(t, session.find_text(s, "Sample 1.2.3") != nil)
}

// A download under way: the badge is the button it was, filled to its share, its words only the version; the Updates
// line says the sizes and has its bar. With UPDATE_SHOTS=1, a picture of both in the session's folder.
@(test)
a_download_shows_how_far_it_is :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	// (an updater's state set by hand, no thread: the download held at 12 of 28 MB)
	u := new(update.Updater)
	defer free(u)
	u.phase = .Downloading
	u.offer = {version = "0.42.0", size = 28 << 20}
	u.received = 12 << 20
	app.updater = u
	app.prefs = config.prefs_make()
	config.register(&app.prefs, DEFS[:])
	Look :: struct { name: string, palette: string, finish: ui.Finish, light: bool }
	looks := [?]Look{{"machined", "Midnight", .Machined, false}, {"flat", "Midnight", .Flat, false}, {"light", "Midnight", .Machined, true}}
	for look in looks {
	p := ui.palette_of(look.palette, look.light)
	p.finish = look.finish
	prefs_page.focus_search(&app.page)
	s := session.start(t, {size = {900, 420}, user = &app, palette = p, build = proc(s: ^session.Session) {
		app := (^App)(s.user)
		em := ui.font_size()
		ui.next({width = ui.fill(), height = ui.fill()})
		if ui.column() {
			ui.next({width = ui.fill(), height = ui.px(em * 2.2)})
			if ui.row(.Center) {
				ui.space(ui.SPACE_3)
				ui.next({height = ui.px(em * 1.75)})
				_ = prefs_page.update_badge(app.updater, nil, nil)
				// (beside it, the button it was: its green is the fill's)
				ui.space(ui.CONTROL_GAP)
				ui.next({height = ui.px(em * 1.75), font_size = em * 0.88})
				ui.button("install_beside", "Install 0.42.0", "", {intent = .Success})
			}
			ui.next({width = ui.fill(), height = ui.fill()})
			prefs_page.build(&app.page, &app.prefs, {user = app, version = "Sample 1.2.3", pages = PAGES[:], updater = app.updater, update_pref = "net.cache"})
		}
	}})
	session.type_text(s, "cache")
	session.frames(s, 30)   // (the fill's animation to its share)
	badge := session.find(s, "update_badge")
	testing.expect(t, badge != nil, "the badge")
	testing.expect(t, session.find_text(s, "Downloading 0.42.0…") != nil, "its words: the version, not the share")
	testing.expect(t, session.find(s, "update_progress") != nil, "the Updates line's bar")
	words := update.status_words(update.status(u))
	testing.expect(t, strings.contains(words, "12") && strings.contains(words, "28"), words)
	testing.expect(t, session.find_text(s, words) != nil, "the sizes said on the Updates line")
	if v, _ := os.lookup_env("UPDATE_SHOTS", context.temp_allocator); v == "1" { session.save_png(s, fmt.tprintf("download_%s.png", look.name)) }
	// (the next look's page starts empty: its search typed again)
	prefs_page.destroy(&app.page)
	app.page = {}
	}
}

// The badge passes from one face to the next in one place: the button "Install" morphs into the bar, which starts empty
// and fills as the program comes; the bar morphs into "Restart". Its width glides between the faces' (halfway through the run, between the
// two), and ends at the new face's; each face is drawn at the place's size while it glides, its words morphing by
// character. With UPDATE_SHOTS=1, every frame in the session's folder.
@(test)
the_badge_passes_from_one_face_to_the_next :: proc(t: ^testing.T) {
	u := new(update.Updater)
	defer free(u)
	u.phase = .Available
	u.offer = {version = "0.42.0", size = 28 << 20}
	p := ui.palette_of("Midnight")
	p.finish = .Machined
	s := session.start(t, {size = {420, 60}, user = u, palette = p, animations = true, build = proc(s: ^session.Session) {
		em := ui.font_size()
		ui.next({width = ui.fill(), height = ui.fill()})
		if ui.row(.Center) {
			ui.space(ui.SPACE_3)
			ui.next({height = ui.px(em * 1.75)})
			_ = prefs_page.update_badge((^update.Updater)(s.user), nil, nil)
		}
	}})
	// (with UPDATE_SHOTS=1, every frame is kept: a film of the run, frame_0000.png on)
	Film :: struct { on: bool, n: int }
	film := Film{}
	if v, _ := os.lookup_env("UPDATE_SHOTS", context.temp_allocator); v == "1" { film.on = true }
	run :: proc(s: ^session.Session, film: ^Film, frames: int) {
		for _ in 0 ..< frames {
			session.frame(s)
			if film.on { session.save_png(s, fmt.tprintf("frame_%04d.png", film.n)) }
			film.n += 1
		}
	}
	width :: proc(s: ^session.Session) -> f32 {
		b := session.find(s, "update_badge_slot")
		return b == nil ? 0 : b.rect.max.x - b.rect.min.x
	}
	run(s, &film, 40)
	install := width(s)
	// the download starts: the bar, at nothing yet. The frame of the change shows the size it had (its run starts there)
	u.phase = .Downloading
	run(s, &film, 1)
	testing.expect_value(t, width(s), install)
	// the bar starts empty: its fill is the share, 0 (one that started full said "done" before anything came)
	fill :: proc(s: ^session.Session) -> f32 {
		b := session.find(s, "update_badge")
		if b == nil { return -1 }
		a, ok := s.state.anims[ui.key_from_string(b.key, "lively")]
		return ok ? a.value : -1
	}
	testing.expectf(t, fill(s) >= 0 && fill(s) <= 0.01, "the bar's fill at its first frame: %v", fill(s))
	// the program comes in two and a half seconds from the frame after the click, as a real download: the morph and the
	// first bytes overlap, and the button comes the frame the program is in place. (A film that waited at 0 after the
	// morph and at 100 % before the button showed steps, one thing then another, that a program never shows)
	DOWNLOAD_FRAMES :: 150
	got := 0
	come :: proc(u: ^update.Updater, got: ^int) {
		got^ += 1
		u.received = u.offer.size * i64(min(got^, DOWNLOAD_FRAMES)) / DOWNLOAD_FRAMES
	}
	// (halfway through its run)
	half_run := int(f64(ui.SWAP_MS) / 2 / session.FRAME_MS)
	for _ in 0 ..< half_run { come(u, &got); run(s, &film, 1) }
	testing.expectf(t, fill(s) > 0.01, "the bar fills during the morph, not after it: %v", fill(s))
	midway := width(s)
	// (the bar is drawn at the place's size while it glides: its round ends and its rim right at every frame)
	if b, slot := session.find(s, "update_badge"), session.find(s, "update_badge_slot"); b != nil && slot != nil {
		testing.expect_value(t, b.rect, slot.rect)
	}
	for _ in 0 ..< 30 { come(u, &got); run(s, &film, 1) }
	bar := width(s)
	testing.expectf(t, bar != install, "the bar's width is its own: %v", bar)
	testing.expectf(t, min(install, bar) < midway && midway < max(install, bar), "halfway, between the two: %v, %v, %v", install, midway, bar)
	if b := session.find(s, "update_badge"); b != nil { testing.expect_value(t, b.rect.max.x - b.rect.min.x, bar) }
	for got < DOWNLOAD_FRAMES { come(u, &got); run(s, &film, 1) }
	// in place: the full bar becomes the button, the frame it is there
	u.phase = .Installed
	u.version = "0.42.0"
	run(s, &film, 60)
	restart := width(s)
	testing.expectf(t, restart > bar, "Restart's words are the longest: %v after %v", restart, bar)
	testing.expect(t, session.find_text(s, "Restart to update to 0.42.0") != nil, "the button")
}

// A numeric preference field (a Size like "4 MiB", or an unbounded number) steps on the wheel and Up/Down keys: inside
// the scrolling settings page, only once the field has the keyboard, so scrolling the page passes over it safely.
@(test)
the_wheel_and_arrows_step_a_size_field :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	s := app_start(t, &app, "max_body")
	// 4 MiB stored in KiB (4096)
	_ = config.set_int(&app.prefs, "net.max_body", 4096)
	session.frames(s, 2)
	fld := session.get(s, "field")
	testing.expect(t, fld != nil, "the size field")
	if fld == nil { return }
	// unfocused inside the scrolling settings page: wheel scrolls the page, never changes the size
	session.wheel(s, session.center(fld), {0, -1})
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 4096)
	// focused: wheel up steps by 1 MiB (4 MiB -> 5 MiB), wheel down returns to 4 MiB
	session.click(s, "field")
	session.wheel(s, session.center(session.get(s, "field")), {0, -1})
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 5120)
	session.wheel(s, session.center(session.get(s, "field")), {0, 1})
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 4096)
	// Up and Down keys step the same way
	session.key(s, .Up)
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 5120)
	session.key(s, .Down)
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 4096)
	// At 1 MiB, stepping down drops into KiB (1023 KiB), and stepping up returns cleanly to 1 MiB
	session.key(s, .Escape)
	ui.use(s.state)
	ui.set_focus(0)
	_ = config.set_int(&app.prefs, "net.max_body", 1024)
	session.frames(s, 2)
	session.click(s, "field")
	session.wheel(s, session.center(session.get(s, "field")), {0, 1})
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 1023)
	session.wheel(s, session.center(session.get(s, "field")), {0, -1})
	testing.expect_value(t, config.int_of(&app.prefs, "net.max_body"), 1024)
}

// The badge of the status bar shows nothing when the updater has nothing to do.
@(test)
no_badge_with_nothing_to_do :: proc(t: ^testing.T) {
	app: App
	defer app_end(&app)
	app.updater = update.updater_start({product = {name = "app"}, folder = "http://127.0.0.1:1/", current = "1.0.0", exe = "/nix/store/x-app/bin/app"})
	defer update.updater_stop(app.updater)
	s := app_start(t, &app)
	_ = s
	testing.expect(t, prefs_page.update_badge(app.updater, nil, nil) == nil)
}

// Setting descriptions are shown in a delayed, wrapped hover tooltip over the setting title and exposed to screen readers,
// never inline under the setting name. Settings without a description show no tooltip.
@(test)
description_shows_in_delayed_hover_tooltip_not_inline :: proc(t: ^testing.T) {
	TIP_DEFS := [?]config.Def{
		{
			name = "net.long",
			title = "Long description",
			description = "A deliberately long setting description that wraps across multiple lines inside the hover tooltip rather than overflowing onto a single wide line.",
			kind = .Bool,
			default = {b = true},
			restart = true,
		},
		{name = "net.bare", title = "Bare setting", description = "", kind = .Bool, default = {b = false}},
	}
	app: App
	app.prefs = config.prefs_make()
	config.register(&app.prefs, TIP_DEFS[:])
	defer app_end(&app)
	s := session.start(t, {size = {1200, 700}, build = app_build, user = &app})
	delay := f64(ui.feel(s.state).tooltip_delay_ms)

	long_row := session.find(s, "set_net.long")
	bare_row := session.find(s, "set_net.bare")
	if !testing.expect(t, long_row != nil && bare_row != nil, "both rows shown") { return }

	// No inline description or restart text under the title.
	testing.expect(t, session.find(s, "d", within = long_row) == nil, "no inline ###d box")
	testing.expect(t, session.find(s, "lock", within = long_row) == nil, "unlocked setting has no ###lock box")
	testing.expect(t, session.find_text(s, "deliberately long") == nil, "description not rendered inline")
	testing.expect(t, session.find_text(s, "Takes effect at the next start.") == nil, "restart note not rendered inline")

	long_title := session.find(s, "t", within = long_row)
	bare_title := session.find(s, "t", within = bare_row)
	if !testing.expect(t, long_title != nil && bare_title != nil, "both titles exist") { return }

	// Accessibility description carries the full note on the title box.
	want_tip := "A deliberately long setting description that wraps across multiple lines inside the hover tooltip rather than overflowing onto a single wide line. Takes effect at the next start."
	if testing.expect(t, long_title.a11y != nil, "title has a11y metadata") {
		testing.expect_value(t, long_title.a11y.description, want_tip)
	}

	// Hovering does NOT show the tooltip immediately (must wait Feel.tooltip_delay_ms).
	session.move(s, session.center(long_title))
	session.advance(s, delay * 0.5)
	testing.expect(t, session.find(s, "tooltip_text") == nil, "no tooltip before tooltip_delay_ms")

	// After resting past Feel.tooltip_delay_ms, the wrapped tooltip opens with the full note.
	session.advance(s, delay)
	session.frames(s, 2)
	tip := session.find(s, "tooltip_text")
	if !testing.expect(t, tip != nil, "tooltip opens after tooltip_delay_ms") { return }
	testing.expect_value(t, ui.box_text(tip), want_tip)
	em := ui.font_size()
	tip_w := tip.rect.max.x - tip.rect.min.x
	tip_h := tip.rect.max.y - tip.rect.min.y
	testing.expectf(t, tip_w <= ui.TOOLTIP_MAX_WIDTH_EM * em + 2, "tooltip width %.1f clamped to %.1f", tip_w, ui.TOOLTIP_MAX_WIDTH_EM * em)
	testing.expectf(t, tip_h > em * 2, "long tooltip wraps across multiple lines (h=%.1f, em=%.1f)", tip_h, em)

	// Leaving hides the tooltip.
	session.leave(s)
	testing.expect(t, session.find(s, "tooltip_text") == nil, "tooltip closes when pointer leaves")

	// Hovering a setting with an empty description never opens a tooltip.
	session.move(s, session.center(bare_title))
	session.advance(s, delay * 2)
	testing.expect(t, session.find(s, "tooltip_text") == nil, "no tooltip when description is empty")
}

// Locked settings (policy or command line) show only their brief lock reason inline so the disabled control explains why,
// while the hover tooltip carries the full description and lock reason.
@(test)
locked_setting_shows_brief_lock_reason_inline_only :: proc(t: ^testing.T) {
	LOCK_DEFS := [?]config.Def{
		{name = "net.pol", title = "Policy option", description = "Policy option detailed description.", kind = .Bool, default = {b = false}},
		{name = "net.cli", title = "Flag option", description = "Command-line option detailed description.", kind = .Bool, default = {b = false}},
	}
	app: App
	app.prefs = config.prefs_make()
	config.register(&app.prefs, LOCK_DEFS[:])
	_ = config.set_from_string(&app.prefs, "net.pol", "true", .Policy)
	_ = config.set_from_string(&app.prefs, "net.cli", "true", .Command_Line)
	defer app_end(&app)
	s := session.start(t, {size = {1200, 700}, build = app_build, user = &app})
	delay := f64(ui.feel(s.state).tooltip_delay_ms)

	pol_row := session.find(s, "set_net.pol")
	cli_row := session.find(s, "set_net.cli")
	if !testing.expect(t, pol_row != nil && cli_row != nil, "both locked rows shown") { return }

	// Brief lock reason is visible inline; the description itself is not.
	testing.expect(t, session.find(s, "d", within = pol_row) == nil, "no ###d box on policy row")
	pol_lock := session.find(s, "lock", within = pol_row)
	cli_lock := session.find(s, "lock", within = cli_row)
	if testing.expect(t, pol_lock != nil, "policy lock reason inline") {
		testing.expect_value(t, ui.box_text(pol_lock), "Locked by a policy.")
	}
	if testing.expect(t, cli_lock != nil, "CLI lock reason inline") {
		testing.expect_value(t, ui.box_text(cli_lock), "Set on the command line for this run.")
	}
	testing.expect(t, session.find_text(s, "detailed description") == nil, "descriptions stay out of inline rows")

	// Hovering the locked setting's title shows the full description plus lock reason.
	pol_title := session.find(s, "t", within = pol_row)
	if !testing.expect(t, pol_title != nil, "policy title exists") { return }
	session.move(s, session.center(pol_title))
	session.advance(s, delay * 1.5)
	session.frames(s, 2)
	tip := session.find(s, "tooltip_text")
	if testing.expect(t, tip != nil, "locked setting tooltip opens") {
		testing.expect_value(t, ui.box_text(tip), "Policy option detailed description. Locked by a policy.")
	}
}
