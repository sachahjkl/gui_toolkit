package scenarios_test

// The caret's motion (ui.caret_glide): pure, its time given. The first place is shown at once; a move glides there in
// Feel.caret_ms; a spring overshoots, a trail stretches between its back and its front; a new target mid-run sets off
// from what is drawn; None and 0 ms jump.

import "core:testing"
import "gt:ui"

@(private = "file")
BAR_A :: ui.Rect{{0, 0}, {2, 20}}
@(private = "file")
BAR_B :: ui.Rect{{100, 0}, {102, 20}}

@(private = "file")
feel_of :: proc(m: ui.Caret_Motion, ms: int) -> ui.Feel {
	f := ui.FEEL_DEFAULT
	f.caret_motion, f.caret_ms = m, ms
	return f
}

@(private = "file")
left_of :: proc(s: ui.Caret_Shape) -> f32 { return min(s[0].x, s[3].x) }
@(private = "file")
right_of :: proc(s: ui.Caret_Shape) -> f32 { return max(s[1].x, s[2].x) }

@(test)
a_caret_glides_to_its_new_place :: proc(t: ^testing.T) {
	g: ui.Caret_Glide
	f := feel_of(.Glide, 100)
	s, moving := ui.caret_glide(&g, BAR_A, 0, f)
	testing.expect(t, !moving && s == ui.caret_shape_of(BAR_A), "the first place at once")
	s, moving = ui.caret_glide(&g, BAR_B, 1000, f)
	testing.expect(t, moving && s == ui.caret_shape_of(BAR_A), "it sets off from where it was")
	s, moving = ui.caret_glide(&g, BAR_B, 1050, f)
	x := left_of(s)
	testing.expectf(t, moving && x > 50 && x < 100, "half the time: past half the way (ease out): %v", x)
	testing.expectf(t, right_of(s) - x == 2, "a glide keeps the bar's width: %v", right_of(s) - x)
	s, moving = ui.caret_glide(&g, BAR_B, 1100, f)
	testing.expect(t, !moving && s == ui.caret_shape_of(BAR_B), "there at the end")
}

@(test)
a_spring_overshoots_and_a_trail_stretches :: proc(t: ^testing.T) {
	g: ui.Caret_Glide
	f := feel_of(.Spring, 100)
	_, _ = ui.caret_glide(&g, BAR_A, 0, f)
	_, _ = ui.caret_glide(&g, BAR_B, 0, f)
	over := false
	for ms in 1 ..< 100 {
		s, _ := ui.caret_glide(&g, BAR_B, f64(ms), f)
		if left_of(s) > 100.5 { over = true }
	}
	testing.expect(t, over, "a spring goes a little past its place")

	tr: ui.Caret_Glide
	ft := feel_of(.Trail, 100)
	_, _ = ui.caret_glide(&tr, BAR_A, 0, ft)
	_, _ = ui.caret_glide(&tr, BAR_B, 0, ft)
	s, moving := ui.caret_glide(&tr, BAR_B, 40, ft)
	w := right_of(s) - left_of(s)
	testing.expectf(t, moving && w > 20, "a trail is long on its way: %v", w)
	s, moving = ui.caret_glide(&tr, BAR_B, 100, ft)
	testing.expect(t, !moving && s == ui.caret_shape_of(BAR_B), "and a bar at its end")
}

@(test)
a_new_target_mid_run_turns_from_where_it_is :: proc(t: ^testing.T) {
	g: ui.Caret_Glide
	f := feel_of(.Glide, 100)
	_, _ = ui.caret_glide(&g, BAR_A, 0, f)
	_, _ = ui.caret_glide(&g, BAR_B, 0, f)
	mid, _ := ui.caret_glide(&g, BAR_B, 50, f)
	turned, moving := ui.caret_glide(&g, BAR_A, 50, f)
	testing.expect(t, moving && turned == mid, "no jump back: the new run starts where it is drawn")
}

@(test)
none_and_zero_ms_jump :: proc(t: ^testing.T) {
	for f in ([]ui.Feel{feel_of(.Jump, 100), feel_of(.Glide, 0)}) {
		g: ui.Caret_Glide
		_, _ = ui.caret_glide(&g, BAR_A, 0, f)
		s, moving := ui.caret_glide(&g, BAR_B, 1, f)
		testing.expect(t, !moving && s == ui.caret_shape_of(BAR_B), "at once")
	}
}
