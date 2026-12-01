package examples_test

// examples/showcase's Values scene, with no window of the system: every storage, value kind, unit and closed list
// builds, and its line holds the control prefs_page.control_of gives. With VALUES_SHOTS set, it also saves a picture of
// the scene for each of a few kinds (their control opened) in its session folder (build/session/...).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import "../../examples/showcase"
import config "gt:config"
import prefs_page "gt:prefs_page"
import "gt:testkit/session"
import "gt:ui"

@(private = "file") SHOT_BOUND :: 20 * time.Second

@(private = "file")
start_showcase :: proc(t: ^testing.T, args: []string, loc := #caller_location) -> (s: ^session.Session, app: ^showcase.App) {
	context.allocator = runtime.heap_allocator()
	app = showcase.open({args = args, headless = true})
	if !testing.expect(t, app != nil, "the showcase opens", loc = loc) { session.stop_test(t, "no application", loc) }
	testing.cleanup(t, proc(p: rawptr) { showcase.close((^showcase.App)(p)) }, app)
	s = session.attach(t, {win = app.main.win, state = &app.main.state, renderer = &app.shared.r, user = app, allocator = context.allocator,
		frame = proc(user: rawptr) { showcase.frame((^showcase.App)(user)) }}, loc)
	session.frames(s, 2)
	return
}

// The box a control is drawn in, by its name in setting_line's line.
@(private = "file", rodata)
CONTROL_BOXES := [prefs_page.Control]string{
	.Custom = "", .Switch = "sw", .Segments = "seg", .List = "dd", .Font_Family = "font", .Theme = "th0", .Color = "color",
	.Keys = "keys", .Number = "num", .Field = "field",
}

@(test)
the_values_scene_builds_every_kind :: proc(t: ^testing.T) {
	s, app := start_showcase(t, {"--scene=values", "--size=1280x900"})
	v := &app.values
	seen: [prefs_page.Control]bool
	for storage in config.Kind {
		for kind in config.Value_Kind {
			if !config.value_kind_stores(kind, storage) { continue }
			units := max(len(config.KIND_UNITS[kind]), 1)
			lists := storage == .String && kind == .Plain ? len(showcase.Values_List) : 1
			for unit in 0 ..< units {
				for list in 0 ..< lists {
					v.storage, v.kind, v.unit, v.list = storage, kind, unit, showcase.Values_List(list)
					session.frames(s, 2)
					name := showcase.values_name(v)
					r := config.ref_of(&v.prefs, name)
					if !testing.expectf(t, r != config.NO_REF, "%s is registered", name) { continue }
					d := config.entry(&v.prefs, r).def
					c := prefs_page.control_of(d, len(d.choices), len(app.themes_file.all), false)
					seen[c] = true
					line := session.find(s, fmt.tprintf("set_%s", name))
					if !testing.expectf(t, line != nil, "%s has its line", name) { continue }
					testing.expectf(t, session.find(s, CONTROL_BOXES[c], within = line) != nil, "%s: %v, its box %q", name, c, CONTROL_BOXES[c])
				}
			}
		}
	}
	for c in prefs_page.Control {
		if c == .Custom { continue }   // (the program's own: the scene has none)
		testing.expectf(t, seen[c], "a value of the scene gets %v", c)
	}
}

// What the pictures show: a kind (or a closed list), opened or not.
@(private = "file")
Shot :: struct { file, value: string, open: bool }

@(private = "file", rodata)
VALUE_SHOTS := [?]Shot{
	{"font_family", "font_family", true}, {"theme", "theme", false}, {"color", "color", true}, {"size", "size", false},
	{"duration", "duration", false}, {"list3", "list3", false}, {"list12", "list12", false}, {"keys", "keys", false},
	{"fraction", "fraction", false}, {"length", "length", false},
}

// Every page of the showcase, at a wide, a middle and a narrow window: no box passes its parent's edge (the width a
// content needs goes up to the page, columns go one under the other, rows of buttons wrap: least-width.md), and every
// control drawn with a face and an edge has rounded corners (the rounding setting reaches it: the theme's shape_of(.Control)).
@(test)
every_page_fits_its_window_and_rounds_its_controls :: proc(t: ^testing.T) {
	s, app := start_showcase(t, {"--size=1280x800"})
	ui.set_animations(&app.main.state, .Off)
	for w in ([]int{1280, 900, 720}) {
		session.resize(s, {w, 800})
		for scene in showcase.NAV {
			if scene == .Settings || scene == .Views || scene == .Graph { continue }   // (their own layouts: a settings page, panels, a canvas)
			app.scene = scene
			session.frames(s, 4)
			// (from the root: a page wider than the window is cut by the window's edge)
			check_fits(t, s.state.root, w, scene)
			check_rounded(t, s.state.root, w, scene)
		}
	}
}

// Each child within its parent along X, from `b` down; what may pass its parent's edge is not looked into: a view that
// scrolls along X, a box that lets its children overflow, what floats. (A box that fits its children itself, a folding
// tool bar, is looked into: what it keeps must fit.)
@(private = "file")
check_fits :: proc(t: ^testing.T, b: ^ui.Box, w: int, scene: showcase.Scene) {
	if b.flags & {.View_Scroll_X, .Allow_Overflow_X} != {} { return }
	for c := b.first; c != nil; c = c.next {
		if .Floating_X in c.flags { continue }
		over := c.rect.max.x - b.rect.max.x
		under := b.rect.min.x - c.rect.min.x
		testing.expectf(t, over <= 1 && under <= 1, "%v at %d px: %q (%v) passes its parent %q (%v)", scene, w, c.name, c.rect, b.name, b.rect)
		check_fits(t, c, w, scene)
	}
}

// A control with a face and an edge (a button, a field, a list to choose from) has the corners of the rounding setting.
@(private = "file")
check_rounded :: proc(t: ^testing.T, b: ^ui.Box, w: int, scene: showcase.Scene) {
	CONTROL :: ui.Box_Flags{.Focusable, .Draw_Background, .Draw_Border}
	if b.flags & CONTROL == CONTROL && .Row not_in b.flags {
		testing.expectf(t, b.radius > 0, "%v at %d px: the control %q has square corners", scene, w, b.name)
	}
	for c := b.first; c != nil; c = c.next { check_rounded(t, c, w, scene) }
}

// (opt-in: VALUES_SHOTS=1) A picture of the scene for each of VALUE_SHOTS, in the session's folder.
@(test)
the_values_scene_pictures :: proc(t: ^testing.T) {
	if os.get_env("VALUES_SHOTS", context.temp_allocator) == "" { return }
	s, app := start_showcase(t, {"--scene=values", "--theme=Graphite", "--size=1280x860"})
	ui.set_animations(&app.main.state, .Off)   // (a row of buttons' mark is where it goes, not on its way)
	for shot in VALUE_SHOTS {
		showcase.values_choose(&app.values, shot.value, "", shot.open)
		session.frames(s, 2)
		if shot.value == "font_family" {
			session.wait_until(s, proc(s: ^session.Session) -> bool {
				return (^showcase.App)(s.user).values.page.font_families.reading == .Ready
			}, "the families", SHOT_BOUND)
		}
		session.frames(s, 6)
		session.save_png(s, fmt.tprintf("values_%s.png", shot.file))
	}
}

// The colours scene: a picker in each look, each with its own parts (the pro look's rows and recent colours). With
// COLOURS_SHOTS set, a picture of it in the session's folder (build/session/...), dark and light.
@(test)
the_colours_scene_shows_each_look :: proc(t: ^testing.T) {
	s, app := start_showcase(t, {"--scene=colours", "--theme=Graphite", "--size=1280x800"})
	ui.set_animations(&app.main.state, .Off)
	session.frames(s, 2)
	for look in ui.Color_Picker_Look {
		card := session.find(s, fmt.tprintf("look_%v", look))
		if !testing.expectf(t, card != nil, "the %v look has its card", look) { continue }
		switch look {
		case .Square: testing.expect(t, session.find(s, "hue", within = card) != nil && session.find(s, "format", within = card) != nil, "the square: a hue bar, the format switch")
		case .Wheel:  testing.expect(t, session.find(s, "wheel", within = card) != nil && session.find(s, "value", within = card) != nil, "the wheel: a disc, a brightness bar")
		case .Pro:
			for name in ([?]string{"part0", "part1", "part2", "opacity", "model", "recent0"}) {
				testing.expectf(t, session.find(s, name, within = card) != nil, "the pro look has its %s", name)
			}
		}
	}
	if os.get_env("COLOURS_SHOTS", context.temp_allocator) == "" { return }
	session.resize(s, {1440, 900})   // (the three looks on one line)
	session.frames(s, 4)
	session.save_png(s, "showcase_colours.png")
	showcase.set_mode(app, true)
	session.frames(s, 6)
	session.save_png(s, "showcase_colours_light.png")
}

// The views scene's terminal and output draw their lines in the monospace face (ui.mono_font): ink in the capture. The
// scene read State.mono_font, which the showcase stopped setting when Paper Mono became the default monospace face
// (0.371): its lines were laid out in no face and drew nothing.
@(test)
the_views_scene_s_mono_lines_have_ink :: proc(t: ^testing.T) {
	s, app := start_showcase(t, {"--scene=views", "--views=docked", "--theme=Graphite", "--size=1280x720"})
	ui.set_animations(&app.main.state, .Off)
	session.frames(s, 4)
	for name in ([?]string{"line0", "out0"}) {
		line := session.find(s, name)
		if !testing.expectf(t, line != nil, "the line %s", name) { continue }
		img := session.capture(s)
		r := line.rect
		y := int((r.min.y + r.max.y) / 2)
		ground := session.pixel(img, int(r.max.x) - 2, y)
		ink := session.count_other(img, {int(r.min.x), int(r.min.y)}, {int(r.min.x + (r.max.x - r.min.x) / 2), int(r.max.y)}, ground, 8)
		testing.expectf(t, ink >= 20, "%s: %d pixels of ink in its words, its ground %v", name, ink, ground)
	}
}
