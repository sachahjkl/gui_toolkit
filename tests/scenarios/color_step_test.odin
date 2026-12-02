package scenarios_test

// A colour's text stepped from the keyboard (ui.color_step_text, ui.line_edit_color_step): each format, each modifier,
// the clamps and the hue's wrap, hex pairs (long, short, upper case, alpha), the component at the caret and the number
// selected after; in the picker's field, Up / Down step the colour live and the caret stays on its component.

import "core:testing"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(test)
a_colour_component_steps_by_its_unit :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	Case :: struct { text: string, caret: int, delta: f64, want: string, number: string }
	cases := [?]Case{
		// rgb(): bytes, at least 1 a step, held in 0..255
		{"rgb(232 116 59)", 5, 1, "rgb(233 116 59)", "233"},
		{"rgb(232 116 59)", 9, 10, "rgb(232 126 59)", "126"},
		{"rgb(232 116 59)", 6, 100, "rgb(255 116 59)", "255"},     // Ctrl: clamped
		{"rgb(232 116 59)", 13, -100, "rgb(232 116 0)", "0"},
		{"rgb(232 116 59)", 5, 0.1, "rgb(233 116 59)", "233"},      // Alt on a byte: 1
		{"rgb(232 116 59)", 0, 1, "rgb(233 116 59)", "233"},        // in the name: the next component
		{"rgb(232 116 59)", 15, 1, "rgb(232 116 60)", "60"},        // after the text: the last one
		{"rgb(232 116 59)", 7, 1, "rgb(233 116 59)", "233"},        // at a number's end: that number
		{"rgb(50% 20% 10%)", 6, 1, "rgb(51% 20% 10%)", "51"},
		{"rgba(255, 0, 0, 0.5)", 19, -10, "rgba(255, 0, 0, 0.4)", "0.4"},   // alpha: hundredths
		{"rgb(232 116 59 / 0.5)", 21, 100, "rgb(232 116 59 / 1)", "1"},
		{"rgb(1 2 3 / 50%)", 14, 1, "rgb(1 2 3 / 51%)", "51"},
		// hsl(): the hue wraps, the percentages stop at 0 and 100
		{"hsl(20 79% 57%)", 5, 1, "hsl(21 79% 57%)", "21"},
		{"hsl(20 79% 57%)", 10, 0.1, "hsl(20 79.1% 57%)", "79.1"},  // the caret after the unit: its number
		{"hsl(20 79% 57%)", 12, 100, "hsl(20 79% 100%)", "100"},
		{"hsl(355 50% 50%)", 5, 10, "hsl(5 50% 50%)", "5"},
		{"hsl(0 50% 50%)", 5, -1, "hsl(359 50% 50%)", "359"},
		{"hsl(350deg 50% 50%)", 6, 10, "hsl(0deg 50% 50%)", "0"},
		{"hsl(0.5turn 50% 50%)", 6, 1, "hsl(0.51turn 50% 50%)", "0.51"},
		{"hsla(20, 79%, 57%, 0.25)", 21, 1, "hsla(20, 79%, 57%, 0.26)", "0.26"},
		// oklch(): L by hundredths in 0..1, C in 0..0.4, the hue wraps
		{"oklch(0.68 0.16 45)", 8, 1, "oklch(0.69 0.16 45)", "0.69"},
		{"oklch(0.68 0.16 45)", 8, 0.1, "oklch(0.681 0.16 45)", "0.681"},
		{"oklch(0.68 0.16 45)", 8, 10, "oklch(0.78 0.16 45)", "0.78"},
		{"oklch(0.68 0.16 45)", 8, 100, "oklch(1 0.16 45)", "1"},
		{"oklch(0.68 0.16 45)", 13, 1, "oklch(0.68 0.17 45)", "0.17"},
		{"oklch(0.68 0.16 45)", 13, 100, "oklch(0.68 0.4 45)", "0.4"},
		{"oklch(0.68 0.16 45)", 17, -100, "oklch(0.68 0.16 305)", "305"},
		// hex: the pair under the caret, as a byte
		{"#e8743b", 1, 1, "#e9743b", "e9"},
		{"#e8743b", 3, 1, "#e9743b", "e9"},                         // at the first pair's end: the first pair
		{"#e8743b", 4, 10, "#e87e3b", "7e"},
		{"#e8743b", 7, 100, "#e8749f", "9f"},
		{"#e8743b", 1, -100, "#84743b", "84"},
		{"#e8743b", 1, 0.1, "#e9743b", "e9"},                       // Alt on a byte: 1
		{"#ffffff", 1, 1, "#ffffff", "ff"},                         // held at 255
		{"#E8743B", 1, 1, "#E9743B", "E9"},                         // the case kept
		{"#f80", 2, -1, "#fe8800", "fe"},                           // the short form written long
		{"#f80", 3, 1, "#ff8900", "89"},
		{"#e8743b80", 9, -1, "#e8743b7f", "7f"},                    // the alpha's pair
		// CSS Color 4 "none" tokens: skipped so stepping other components works
		{"hsl(none 50% 50%)", 10, 1, "hsl(none 51% 50%)", "51"},
		{"hsl(none 50% 50%)", 5, 1, "hsl(none 51% 50%)", "51"},     // caret on "none": steps next numeric component
		{"oklch(0.5 0.1 none)", 7, 1, "oklch(0.51 0.1 none)", "0.51"},
		{"oklch(0.5 0.1 none)", 18, 1, "oklch(0.5 0.11 none)", "0.11"},
		{"rgb(none 100 50)", 11, 1, "rgb(none 101 50)", "101"},
		// delta == 0 leaves integer and float values unchanged
		{"rgb(232 116 59)", 5, 0, "rgb(232 116 59)", "232"},
		{"#e8743b", 1, 0, "#e8743b", "e8"},
		{"oklch(0.5 0.1 45)", 7, 0, "oklch(0.5 0.1 45)", "0.5"},
		// signed scientific notation exponents
		{"oklch(5e-1 1e-1 45)", 7, 1, "oklch(0.51 1e-1 45)", "0.51"},
		{"rgb(1e+2 50 50)", 6, 1, "rgb(101 50 50)", "101"},
		{"hsl(1e+2deg 50% 50%)", 6, 1, "hsl(101deg 50% 50%)", "101"},
	}
	for c in cases {
		out, lo, hi, ok := ui.color_step_text(c.text, c.caret, c.delta)
		testing.expectf(t, ok && out == c.want && out[lo:hi] == c.number, "%q at %d by %v: %q [%d, %d) (want %q)", c.text, c.caret, c.delta, out, lo, hi, c.want)
		_, _, parses := ui.color_parse(out)
		testing.expectf(t, parses, "%q parses after a step", out)
	}
	for text in ([?]string{"rgb(1 2)", "#12345", "hello", "", "10px", "hsl(none none none)"}) {
		_, _, _, ok := ui.color_step_text(text, 0, 1)
		testing.expectf(t, !ok, "%q is no colour: no step", text)
	}
}) }

@(test)
the_picker_s_text_steps_its_colour :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	Run :: struct { cp: ui.Color_Pick, changed: int }
	r: Run
	defer ui.color_pick_destroy(&r.cp)
	ui.color_pick_set(&r.cp, {1, 0, 0, 1}, {.Hex, false})
	s := session.start(t, {size = {500, 500}, user = &r, no_renderer = true, build = proc(s: ^session.Session) {
		r := (^Run)(s.user)
		if ui.color_picker("###pick", &r.cp) { r.changed += 1 }
	}})
	session.click(s, "text")
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "hsl(20 79% 57%)")
	session.key(s, .Home)
	session.key(s, .Right, repeat = 5)
	before := r.changed
	session.key(s, .Up)
	testing.expect_value(t, ui.line_edit_string(&r.cp.field), "hsl(21 79% 57%)")
	testing.expect_value(t, ui.line_edit_selection(&r.cp.field), "21")
	testing.expectf(t, abs(r.cp.hue - 21.0 / 360) < 0.002, "the hue is 21 degrees: %v", r.cp.hue * 360)
	session.key(s, .Up, {.Shift})   // (the caret stayed on the hue)
	testing.expect_value(t, ui.line_edit_string(&r.cp.field), "hsl(31 79% 57%)")
	testing.expect(t, r.changed == before + 2, "each step changes the colour")
	testing.expect_value(t, ui.color_pick_text(&r.cp), "hsl(31 79% 57%)")
	// hex: the pair under the caret
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "#e8743b")
	session.key(s, .End)
	session.key(s, .Down, {.Shift})
	testing.expect_value(t, ui.line_edit_string(&r.cp.field), "#e87431")
	testing.expect_value(t, ui.line_edit_selection(&r.cp.field), "31")
	testing.expectf(t, abs(ui.color_pick_rgba(&r.cp).b - 0x31 / 255.0) < 0.002, "the blue is 0x31: %v", ui.color_pick_rgba(&r.cp))
}) }
