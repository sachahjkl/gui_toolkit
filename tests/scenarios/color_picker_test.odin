package scenarios_test

// The colour picker (ui.color_picker) by what it is for: the square, the hue bar and the opacity bar give the colours under
// the pointer, the old colour takes it back, the keyboard moves each part, the text field reads every format and the format
// switch writes in it; the text of each format reads back as the colour it was written from (ui.color_parse, ui.color_text).
// The wheel gives the hue and the saturation under the pointer; the pro look's tracks and numbers set their component, its
// model switch writes the text in the model's format, a track shows its gradient; the recent colours.

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(private = "file") WINDOW :: [2]int{500, 500}
// A colour read back from its text: within one step of 8 bits (oklch and hsl round their numbers).
@(private = "file") CHANNEL_NEAR :: 1.5 / 255.0
// A press a pixel or two into a part: its value there, to this much.
@(private = "file") PRESS_NEAR :: 0.03
// The keyboard's steps (ui pickers): Shift moves the square a tenth.
@(private = "file") SHIFT_STEP :: 0.1
// A drag this far past a part's edge (px).
@(private = "file") OUTSIDE :: 20

@(private = "file")
Run :: struct { cp: ui.Color_Pick, changed: int, text: string }

@(private = "file")
near :: proc(a, b: ui.Srgba, eps: f32 = CHANNEL_NEAR) -> bool {
	for k in 0 ..< 4 { if abs(a[k] - b[k]) > eps { return false } }
	return true
}

@(private = "file")
picker :: proc(t: ^testing.T, r: ^Run) -> ^session.Session {
	return session.start(t, {size = WINDOW, user = r, build = proc(s: ^session.Session) {
		r := (^Run)(s.user)
		if ui.color_picker("###pick", &r.cp) {
			r.changed += 1
			delete(r.text)
			r.text = strings.clone(ui.color_pick_text(&r.cp))
		}
	}})
}

@(test)
the_colour_picker_gives_the_colour_under_the_pointer :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r: Run
	defer { ui.color_pick_destroy(&r.cp); delete(r.text) }
	ui.color_pick_set(&r.cp, {1, 0, 0, 1}, {.Hex, false})
	s := picker(t, &r)

	sq := session.get(s, "square")
	session.drag(s, session.center(sq), {sq.rect.min.x - OUTSIDE, sq.rect.max.y + OUTSIDE})
	testing.expect_value(t, r.text, "#000000")   // the bottom left is black
	session.drag(s, session.center(sq), {sq.rect.max.x + OUTSIDE, sq.rect.min.y - OUTSIDE})
	testing.expect_value(t, r.text, "#ff0000")   // the top right (a drag past it stays on its edge): the hue in full

	hue := session.get(s, "hue")
	session.click_at(s, session.center(hue))
	testing.expectf(t, abs(r.cp.hue - 0.5) < PRESS_NEAR, "the middle of the hue bar is cyan: %v (%s)", r.cp.hue, r.text)
	alpha := session.get(s, "alpha")
	session.click_at(s, {alpha.rect.min.x + 1, session.center(alpha).y})
	testing.expectf(t, r.cp.alpha < PRESS_NEAR && len(r.text) == len("#rrggbbaa"), "the left of the opacity bar is transparent: %s", r.text)

	// the old colour takes it back
	session.click(s, "old")
	testing.expect_value(t, r.text, "#ff0000")

	// the keyboard: the square by a tenth with Shift, the hue by degrees
	session.click_at(s, session.center(sq))
	sat := r.cp.sat
	session.key(s, .Left, {.Shift})
	testing.expectf(t, abs(r.cp.sat - (sat - SHIFT_STEP)) < 0.001, "Shift+Left: a tenth less saturated: %v -> %v", sat, r.cp.sat)
	session.key(s, .Tab)   // (the old colour, then the hue bar)
	session.key(s, .Tab)
	h := r.cp.hue
	session.key(s, .Right, repeat = 3)
	testing.expectf(t, abs(r.cp.hue - (h + 3.0 / 360)) < 0.0001, "three degrees: %v -> %v", h, r.cp.hue)
}) }

@(test)
the_colour_picker_reads_and_writes_each_format :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r: Run
	defer { ui.color_pick_destroy(&r.cp); delete(r.text) }
	ui.color_pick_set(&r.cp, {0, 0, 1, 1}, {.Hex, false})
	s := picker(t, &r)

	typed := [?]struct { text: string, want: ui.Srgba, format: ui.Color_Format } {
		{"rgb(10 20 30)", {10.0 / 255, 20.0 / 255, 30.0 / 255, 1}, .Rgb},
		{"rgba(255, 0, 0, 0.5)", {1, 0, 0, 0.5}, .Rgb},
		{"hsl(120deg 100% 25%)", {0, 0.5, 0, 1}, .Hsl},
		{"#ff000080", {1, 0, 0, 128.0 / 255}, .Hex},
		{"oklch(0.628 0.2577 29.23)", {1, 0, 0, 1}, .Oklch},
	}
	for c in typed {
		session.click(s, "text")
		session.key(s, .A, {.Ctrl})
		session.type_text(s, c.text)
		testing.expectf(t, near(ui.color_pick_rgba(&r.cp), c.want, 0.01), "%s is %v", c.text, ui.color_pick_rgba(&r.cp))
		testing.expect_value(t, r.cp.style.format, c.format)
		testing.expect_value(t, r.text, c.text)   // as typed
	}
	// the switch writes the colour in another format
	session.click(s, "seg2")
	testing.expect_value(t, r.cp.style.format, ui.Color_Format.Hsl)
	testing.expect(t, strings.has_prefix(r.text, "hsl("), r.text)
	back, _, ok := ui.color_parse(r.text)
	testing.expectf(t, ok && near(back, ui.color_pick_rgba(&r.cp)), "%s reads back as the colour", r.text)
	testing.expect_value(t, ui.line_edit_string(&r.cp.field), r.text)
}) }

@(test)
colour_text_reads_back_in_every_style :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	colours := [?]ui.Srgba{{1, 0, 0, 1}, {0.2, 0.4, 0.6, 1}, {0.1, 0.9, 0.35, 0.5}, {0, 0, 0, 0}, {1, 1, 1, 1}, {0.5, 0.5, 0.5, 0.25}}
	for c in colours {
		for f in ui.Color_Format {
			for legacy in ([2]bool{false, true}) {
				text := ui.color_text(c, {f, legacy})
				back, style, ok := ui.color_parse(text)
				testing.expectf(t, ok, "%s parses", text)
				testing.expectf(t, near(back, c), "%s reads back as %v: %v", text, c, back)
				testing.expectf(t, style.format == f, "%s is %v", text, f)
			}
		}
	}
	// the short hex form where it is exact, the long one where it is not
	testing.expect_value(t, ui.color_text({1, 0, 0, 1}, {.Hex, true}), "#f00")
	testing.expect_value(t, ui.color_text({0.2, 0.4, 0.6, 1}, {.Hex, true}), "#369")
	testing.expect_value(t, ui.color_text({0.5, 0, 0, 1}, {.Hex, true}), "#800000")
	testing.expect_value(t, ui.color_text({1, 0, 0, 0.5}, {.Rgb, true}), "rgba(255, 0, 0, 0.5)")
	testing.expect_value(t, ui.color_text({1, 0, 0, 0.5}, {.Rgb, false}), "rgb(255 0 0 / 0.5)")
	testing.expect_value(t, ui.color_text({1, 0, 0, 1}, {.Hsl, false}), "hsl(0 100% 50%)")
	_, _, bad := ui.color_parse("rgb(1 2)")
	testing.expect(t, !bad, "two channels are not a colour")
	_, _, bad = ui.color_parse("#12345")
	testing.expect(t, !bad, "five digits are not a colour")
	turn, _, _ := ui.color_parse("hsl(0.5turn 100% 50%)")
	testing.expect(t, near(turn, {0, 1, 1, 1}), "half a turn is cyan")
}) }

@(private = "file")
Look_Run :: struct { cp: ui.Color_Pick, look: ui.Color_Picker_Look, changed: int }

@(private = "file")
look_picker :: proc(t: ^testing.T, r: ^Look_Run, pixels := false) -> ^session.Session {
	return session.start(t, {size = {600, 700}, user = r, no_renderer = !pixels, build = proc(s: ^session.Session) {
		r := (^Look_Run)(s.user)
		if ui.color_picker("###pick", &r.cp, look = r.look) { r.changed += 1 }
	}})
}

// How far two hues are, in turns (0..0.5).
@(private = "file")
hue_apart :: proc(a, b: f32) -> f32 {
	d := abs(a - b)
	return min(d, 1 - d)
}

@(test)
the_wheel_gives_the_hue_and_saturation_under_the_pointer :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Look_Run{look = .Wheel}
	defer ui.color_pick_destroy(&r.cp)
	ui.color_pick_set(&r.cp, {1, 1, 1, 1}, {.Hex, false})
	s := look_picker(t, &r)

	disc := session.get(s, "wheel")
	c := (disc.rect.min + disc.rect.max) * 0.5
	half := min(disc.rect.max.x - disc.rect.min.x, disc.rect.max.y - disc.rect.min.y) * 0.5
	session.click_at(s, {c.x, c.y - half * 0.5})   // the top, half way out: red, half saturated
	testing.expectf(t, hue_apart(r.cp.hue, 0) < 0.01 && abs(r.cp.sat - 0.5) < PRESS_NEAR, "the top is red at half saturation: %v %v", r.cp.hue, r.cp.sat)
	session.click_at(s, {c.x + half * 0.9, c.y})   // the right: a quarter turn
	testing.expectf(t, hue_apart(r.cp.hue, 0.25) < 0.01 && abs(r.cp.sat - 0.9) < PRESS_NEAR, "the right is a quarter turn: %v %v", r.cp.hue, r.cp.sat)
	session.click_at(s, {c.x - half * 0.5, c.y + half * 0.5})
	testing.expectf(t, hue_apart(r.cp.hue, 0.625) < 0.01, "the bottom left is five eighths of a turn: %v", r.cp.hue)

	// a press in the box's corner, out of the disc, picks nothing
	hue, changed := r.cp.hue, r.changed
	session.click_at(s, disc.rect.min + 2)
	testing.expect(t, r.cp.hue == hue && r.changed == changed, "a press out of the disc picks nothing")

	// a drag that leaves the disc keeps the hue at full saturation
	session.drag(s, {c.x, c.y - half * 0.5}, {c.x + half * 3, c.y})
	testing.expectf(t, hue_apart(r.cp.hue, 0.25) < 0.01 && r.cp.sat == 1, "out of the disc: the hue, saturated: %v %v", r.cp.hue, r.cp.sat)

	// the keys: Right turns the hue a degree, Down takes a hundredth of saturation
	h, sat := r.cp.hue, r.cp.sat
	session.key(s, .Right, repeat = 3)
	session.key(s, .Down)
	testing.expectf(t, hue_apart(r.cp.hue, h + 3.0 / 360) < 0.0001 && abs(r.cp.sat - (sat - 0.01)) < 0.0001, "three degrees, a hundredth less: %v %v", r.cp.hue, r.cp.sat)

	// the brightness bar
	value := session.get(s, "value")
	session.click_at(s, {value.rect.min.x + 1, session.center(value).y})
	testing.expectf(t, r.cp.val < PRESS_NEAR, "the left of the brightness bar is black: %v", r.cp.val)
}) }

@(test)
the_pro_look_sets_each_component :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Look_Run{look = .Pro}
	defer ui.color_pick_destroy(&r.cp)
	r.cp.model = .Rgb
	ui.color_pick_set(&r.cp, {0, 0, 1, 1}, {.Hex, false})
	s := look_picker(t, &r)

	// a press on the red track's middle: half the red
	part := session.get(s, "part0")
	session.click_at(s, session.center(session.get(s, "track", part)))
	testing.expectf(t, abs(ui.color_pick_rgba(&r.cp).r - 0.5) < PRESS_NEAR, "half the red: %v", ui.color_pick_rgba(&r.cp))
	testing.expectf(t, abs(r.cp.parts[0] - 127.5) < 8, "the number says it: %v", r.cp.parts[0])

	// its number: Up a byte, Shift ten
	session.click_at(s, session.center(session.get(s, "value", part)))
	red := math.round(r.cp.parts[0])
	session.key(s, .Up)
	testing.expect_value(t, r.cp.parts[0], red + 1)
	session.key(s, .Up, {.Shift})
	testing.expect_value(t, r.cp.parts[0], red + 11)
	testing.expectf(t, abs(ui.color_pick_rgba(&r.cp).r - (red + 11) / 255) < 0.002, "the colour follows: %v", ui.color_pick_rgba(&r.cp))

	// the model switch: HSL, written hsl()
	session.click(s, "seg1")
	testing.expect_value(t, r.cp.model, ui.Color_Model.Hsl)
	testing.expect_value(t, r.cp.style.format, ui.Color_Format.Hsl)
	testing.expect(t, strings.has_prefix(ui.color_pick_text(&r.cp), "hsl("), ui.color_pick_text(&r.cp))
	// its lightness track, three quarters along
	track := session.get(s, "track", session.get(s, "part2"))
	session.click_at(s, {track.rect.min.x + 0.75 * (track.rect.max.x - track.rect.min.x), session.center(track).y})
	c := ui.color_pick_rgba(&r.cp)
	l := (max(c.r, c.g, c.b) + min(c.r, c.g, c.b)) * 0.5
	testing.expectf(t, abs(l - 0.75) < PRESS_NEAR && abs(r.cp.parts[2] - 75) < 3, "three quarters light: %v %v", l, r.cp.parts[2])

	// a hue's number wraps: the track's start, then Down
	part = session.get(s, "part0")
	hue := session.get(s, "track", part)
	session.drag(s, session.center(hue), {hue.rect.min.x - OUTSIDE, session.center(hue).y})
	testing.expect_value(t, r.cp.parts[0], 0)
	session.click_at(s, session.center(session.get(s, "value", part)))
	session.key(s, .Down)
	testing.expectf(t, abs(r.cp.parts[0] - 359) < 0.01 && abs(r.cp.hue - 359.0 / 360) < 0.001, "0 - 1 is 359: %v (%v)", r.cp.parts[0], r.cp.hue)

	// the opacity's number, 0 to 1 as the text writes it: Shift steps a tenth
	session.click_at(s, session.center(session.get(s, "value", session.get(s, "opacity"))))
	session.key(s, .Down, {.Shift})
	testing.expectf(t, abs(r.cp.alpha - 0.9) < 0.001, "a tenth less opaque: %v", r.cp.alpha)
	testing.expectf(t, strings.has_suffix(ui.color_pick_text(&r.cp), "/ 0.9)"), "the text says the same number: %s", ui.color_pick_text(&r.cp))
	testing.expect_value(t, ui.box_text(session.get(s, "value", session.get(s, "opacity"))), "0.90")

	// a text typed in a format: the model follows
	session.click(s, "text")
	session.key(s, .A, {.Ctrl})
	session.type_text(s, "oklch(0.7 0.1 200)")
	testing.expect_value(t, r.cp.model, ui.Color_Model.Oklch)
}) }

@(test)
the_recent_colours_are_kept_newest_first :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Look_Run{look = .Square}
	defer ui.color_pick_destroy(&r.cp)
	ui.color_pick_set(&r.cp, {1, 0, 0, 1}, {.Hex, false})
	saved := [2]ui.Srgba{{0, 1, 0, 1}, {0, 0, 1, 1}}
	ui.color_pick_recent_set(&r.cp, saved[:])
	s := look_picker(t, &r)

	session.click(s, "recent1")
	testing.expectf(t, near(ui.color_pick_rgba(&r.cp), {0, 0, 1, 1}), "the second recent colour: %v", ui.color_pick_rgba(&r.cp))
	// kept: first, once
	ui.color_pick_keep(&r.cp)
	testing.expect_value(t, len(ui.color_pick_recent(&r.cp)), 2)
	testing.expect(t, near(ui.color_pick_recent(&r.cp)[0], {0, 0, 1, 1}) && near(ui.color_pick_recent(&r.cp)[1], {0, 1, 0, 1}), "blue first, green after")
	ui.color_pick_set(&r.cp, {1, 0, 0, 1}, {.Hex, false})
	ui.color_pick_keep(&r.cp)
	testing.expect(t, len(ui.color_pick_recent(&r.cp)) == 3 && near(ui.color_pick_recent(&r.cp)[0], {1, 0, 0, 1}), "red first")
	for i in 0 ..< 2 * ui.COLOR_RECENT_MOST {
		ui.color_pick_set(&r.cp, {f32(i) / 40, 0.5, 0.5, 1}, {.Hex, false})
		ui.color_pick_keep(&r.cp)
	}
	testing.expect_value(t, len(ui.color_pick_recent(&r.cp)), ui.COLOR_RECENT_MOST)
}) }

@(test)
a_component_s_track_shows_its_gradient :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Look_Run{look = .Pro}
	defer ui.color_pick_destroy(&r.cp)
	r.cp.model = .Rgb
	// (the markers at the start, the end and the middle: the samples at a quarter and three quarters are clear of them)
	base := [3]f32{0, 255, 128}
	ui.color_pick_set(&r.cp, {base[0] / 255, base[1] / 255, base[2] / 255, 1}, {.Hex, false})
	s := look_picker(t, &r, pixels = true)
	session.frame(s)
	img := session.capture(s)
	for k in 0 ..< 3 {
		track := session.get(s, "track", session.get(s, fmt.tprintf("part%d", k)))
		w := track.rect.max.x - track.rect.min.x
		y := int(session.center(track).y)
		for share in ([2]f32{0.25, 0.75}) {
			x := int(track.rect.min.x + share * w)
			want := base
			want[k] = (f32(x) + 0.5 - track.rect.min.x) / w * 255
			got := session.pixel(img, x, y)
			ok := true
			for i in 0 ..< 3 { if abs(f32(got[i]) - want[i]) > 4 { ok = false } }
			testing.expectf(t, ok, "track %d at %v: %v, want %v", k, share, got, want)
		}
	}
}) }

// The wheel's disc along a circle at half its radius, one sample a pixel apart, at 1x and 2x: each pixel is the HSV colour
// of its place (the hue its angle, the saturation its distance from the centre, in sRGB values), and the colour changes by
// small steps only. Mixed in linear light, the white over the hues flattened the channels near the primaries into ridges
// (a "Y" from the centre): red at half saturation was (255, 187, 187), not (255, 128, 128).
@(test)
the_wheel_s_disc_is_the_hsv_of_each_place :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Look_Run{look = .Wheel}
	defer ui.color_pick_destroy(&r.cp)
	ui.color_pick_set(&r.cp, {1, 1, 1, 1}, {.Hex, false})   // (white: the marker at the centre, the brightness whole)
	s := look_picker(t, &r, pixels = true)
	for dpi in ([2]f32{1, 2}) {
		session.set_dpi(s, dpi)
		session.frames(s, 2)
		img := session.capture(s)
		disc := session.get(s, "wheel")
		c := (disc.rect.min + disc.rect.max) * 0.5
		half := min(disc.rect.max.x - disc.rect.min.x, disc.rect.max.y - disc.rect.min.y) * 0.5
		radius := half * 0.5
		n := int(math.TAU * radius)   // (a sample a pixel apart)
		prev: session.Color
		jump, jump_at, off, off_at := 0, 0, 0, 0
		for i in 0 ..= n {
			a := f32(i) / f32(n) * math.TAU
			x, y := int(c.x + math.sin(a) * radius), int(c.y - math.cos(a) * radius)
			p := session.pixel(img, x, y)
			// (the place of the pixel's centre: its hue clockwise from the top, its saturation)
			d := [2]f32{f32(x) + 0.5, f32(y) + 0.5} - c
			hue := math.atan2(d.x, -d.y) / math.TAU
			if hue < 0 { hue += 1 }
			want := ui.hsv_to_srgb(hue, math.sqrt(d.x * d.x + d.y * d.y) / half, 1)
			for k in 0 ..< 3 {
				if e := abs(int(p[k]) - int(math.round(want[k] * 255))); e > off { off, off_at = e, i }
				if i > 0 { if j := abs(int(p[k]) - int(prev[k])); j > jump { jump, jump_at = j, i } }
			}
			prev = p
		}
		testing.expectf(t, off <= DISC_NEAR, "at %vx a pixel of the disc is %d levels off its HSV colour (at %.3f of a turn)", dpi, off, f32(off_at) / f32(n))
		testing.expectf(t, jump <= DISC_STEP, "at %vx the disc jumps by %d levels at %.3f of a turn", dpi, jump, f32(jump_at) / f32(n))
	}
}) }

// A pixel of the disc against its HSV colour, and two neighbours a pixel apart on the half radius (a sixth of a turn
// moves a channel 127 levels over about 50 px at 1x: under 3 a pixel), in levels of 8 bits.
@(private = "file") DISC_NEAR :: 4
@(private = "file") DISC_STEP :: 6

// The square, the hue bar, the opacity bar and the pro look's opacity track, at 1x and 2x: each pixel is the colour of its
// place in sRGB values (the square's HSV, a hue, the colour over the checkerboard as CSS mixes it). Mixed in linear light
// they came out lighter: the square's white over its hue, the hue bar between its sides, the colour over the checker.
@(test)
the_picker_s_parts_are_the_colour_of_each_place :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	HUE :: 0.6
	for look in ([2]ui.Color_Picker_Look{.Square, .Pro}) {
		r := Look_Run{look = look}
		defer ui.color_pick_destroy(&r.cp)
		// (saturated and opaque: the square's marker at its top right, the opacity's at its right end)
		rgb := ui.hsv_to_srgb(HUE, 1, 1)
		ui.color_pick_set(&r.cp, {rgb[0], rgb[1], rgb[2], 1}, {.Hex, false})
		s := look_picker(t, &r, pixels = true)
		for dpi in ([2]f32{1, 2}) {
			session.set_dpi(s, dpi)
			session.frames(s, 2)
			img := session.capture(s)
			worst, place := 0, ""
			check :: proc(img: session.Image, x, y: int, want: [3]f32, worst: ^int, place: ^string, name: string) {
				p := session.pixel(img, x, y)
				for k in 0 ..< 3 {
					if e := abs(int(p[k]) - int(math.round(want[k] * 255))); e > (worst^) { worst^, place^ = e, fmt.tprintf("%s at (%d, %d): %v, want %v", name, x, y, p, want * 255) }
				}
			}
			sq := session.get(s, "square")
			w, h := sq.rect.max.x - sq.rect.min.x, sq.rect.max.y - sq.rect.min.y
			for fx in ([3]f32{0.15, 0.35, 0.55}) {
				for fy in ([3]f32{0.2, 0.5, 0.8}) {
					x, y := int(sq.rect.min.x + fx * w), int(sq.rect.min.y + fy * h)
					sat := (f32(x) + 0.5 - sq.rect.min.x) / w
					val := 1 - (f32(y) + 0.5 - sq.rect.min.y) / h
					check(img, x, y, ui.hsv_to_srgb(HUE, sat, val), &worst, &place, "the square")
				}
			}
			if look == .Square {
				hue := session.get(s, "hue")
				hw := hue.rect.max.x - hue.rect.min.x
				for f in ([4]f32{0.1, 0.25, 0.4, 0.85}) {
					x := int(hue.rect.min.x + f * hw)
					check(img, x, int(session.center(hue).y), ui.hsv_to_srgb((f32(x) + 0.5 - hue.rect.min.x) / hw, 1, 1), &worst, &place, "the hue bar")
				}
			}
			bar := look == .Square ? session.get(s, "alpha") : session.get(s, "track", session.get(s, "opacity"))
			bw := bar.rect.max.x - bar.rect.min.x
			k := max(math.round(bar.font_size * ui.CHECKER_EM), 1)
			for f in ([4]f32{0.1, 0.3, 0.5, 0.7}) {
				x, y := int(bar.rect.min.x + f * bw), int(session.center(bar).y)
				i, j := int((f32(x) + 0.5 - bar.rect.min.x) / k), int((f32(y) + 0.5 - bar.rect.min.y) / k)
				ground: f32 = (i + j) % 2 == 1 ? 0.8 : 1
				a := (f32(x) + 0.5 - bar.rect.min.x) / bw
				check(img, x, y, rgb * a + ground * (1 - a), &worst, &place, "the opacity")
			}
			testing.expectf(t, worst <= PART_NEAR, "%v at %vx: %d levels off; %s", look, dpi, worst, place)
		}
	}
}) }

// A pixel of a part against the colour of its place, in levels of 8 bits.
@(private = "file") PART_NEAR :: 4