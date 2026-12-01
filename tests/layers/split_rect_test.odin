package layers_test

import "core:testing"
import "gt:draw"
import "gt:font"
import "gt:render"

// Day-one test for Step 2 (large rounded rectangle splitting): compares every pixel of split rectangles
// (FLAG_SUBRECT strips + FLAG_PLAIN center, or 4 strips with omitted center for borders) against a single
// unsplit Rect_Inst rendered through the same device. Any overlap seam shows immediately on translucent alpha,
// any wrong margin shows on squircle corners or borders, and any target_origin offset bug shows in layers.

@(private = "file")
render_unsplit :: proc(r: ^render.Renderer, clear: [4]f32, inst: render.Rect_Inst, size: [2]int) -> []u8 {
	insts := [1]render.Rect_Inst{inst}
	batches := [1]render.Batch{{clip = {0, 0, f32(size.x), f32(size.y)}, first = 0, count = 1}}
	render.frame_begin(r, clear)
	render.frame_submit(r, {insts = insts[:], batches = batches[:]})
	render.frame_end(r)
	return render.read_pixels(r)
}

@(private = "file")
expect_exact_pixels :: proc(t: ^testing.T, a, b: []u8, w, h: int, label: string) {
	testing.expect_value(t, len(a), len(b))
	if len(a) != len(b) { return }
	diffs := 0
	max_diff := 0
	first_x, first_y := -1, -1
	for i := 0; i < len(a); i += 4 {
		d := max(abs(int(a[i]) - int(b[i])), abs(int(a[i + 1]) - int(b[i + 1])), abs(int(a[i + 2]) - int(b[i + 2])), abs(int(a[i + 3]) - int(b[i + 3])))
		// (one 8-bit step: a strip's pixel is shaded from screen coordinates, the whole rect's from its own corner, and
		// another device than lavapipe rounds the two apart at fractional edges: WARP on Direct3D 12)
		if d > 1 {
			if first_x < 0 {
				px := i / 4
				first_x, first_y = px % w, px / w
			}
			diffs += 1
			if d > max_diff { max_diff = d }
		}
	}
	testing.expectf(t, diffs == 0, "%s: %d pixels differ by more than 1 (max diff %d, first at %d,%d)", label, diffs, max_diff, first_x, first_y)
}

@(test)
split_rounded_rect_matches_unsplit_pixel_for_pixel :: proc(t: ^testing.T) {
	W :: 320
	H :: 260
	r: render.Renderer
	if !render.init_offscreen(&r, {W, H}, software = true) { return }
	defer render.destroy(&r)

	fonts: font.State
	font.init(&fonts)
	defer font.destroy(&fonts)

	dc: draw.Context
	draw.init(&dc, &r, &fonts)
	defer draw.destroy(&dc)

	Case :: struct {
		name:      string,
		rect:      draw.Rect,
		color:     draw.Color,
		radii:     [4]f32,
		border:    f32,
		backdrop:  draw.Color,
		smoothing: f32,
		circular:  bool,
		want_cnt:  int,
	}
	cases := [?]Case{
		{"opaque squircle",       {{20, 20}, {280, 220}},    {0.2, 0.5, 0.85, 1},    {18, 18, 18, 18}, 0, {},                 1, false, 5},
		{"opaque circular",       {{20, 20}, {280, 220}},    {0.8, 0.3, 0.25, 1},    {24, 24, 24, 24}, 0, {},                 0, true,  5},
		{"translucent seam test", {{15, 15}, {295, 235}},    {0.9, 0.2, 0.6, 0.45},  {20, 12, 32, 8},  0, {},                 1, false, 5},
		{"fractional coords",     {{10.3, 12.7}, {250.6, 210.2}}, {0.3, 0.7, 0.4, 0.6}, {16, 0, 24, 10}, 0, {},               1, false, 5},
		{"border 1px backdrop",   {{20, 20}, {280, 220}},    {0.1, 0.1, 0.1, 1},     {16, 16, 16, 16}, 1, {0.9, 0.9, 0.9, 1}, 1, false, 4},
		{"border 6px thick",      {{20, 20}, {280, 220}},    {0.95, 0.7, 0.15, 0.7}, {22, 10, 28, 14}, 6, {},                 1, false, 4},
		{"small rect not split",  {{100, 100}, {148, 128}},  {0.4, 0.8, 0.3, 1},     {6, 6, 6, 6},     0, {},                 1, false, 1},
	}

	clear := [4]f32{0.12, 0.14, 0.18, 1}
	for tc in cases {
		render.set_corner_smoothing(&r, tc.smoothing)
		render.frame_begin(&r, clear)
		draw.begin_frame(&dc, {W, H})
		draw.set_circular_corners(&dc, tc.circular)
		draw.rect_corners(&dc, tc.rect, {tc.color, tc.color, tc.color, tc.color}, tc.radii, tc.border, 1, tc.backdrop)
		got_cnt := len(dc.insts)
		draw.end_frame(&dc)
		render.frame_end(&r)
		testing.expectf(t, got_cnt == tc.want_cnt, "%s: expected %d instances, got %d", tc.name, tc.want_cnt, got_cnt)
		got := render.read_pixels(&r)
		defer delete(got)

		ref_inst := render.Rect_Inst{
			dst = {tc.rect.min.x, tc.rect.min.y, tc.rect.max.x, tc.rect.max.y},
			colors = {tc.color, tc.color, tc.color, tc.color},
			radii = tc.radii,
			border = tc.border,
			soft = 1,
			use_tex = render.KIND_SHAPE,
			tex_size = font.ATLAS_SIZE,
			flags = tc.circular ? render.FLAG_CIRCLE : 0,
		}
		if tc.border > 0 && tc.backdrop.a > 0 { ref_inst.src = tc.backdrop * font.ATLAS_SIZE }
		ref := render_unsplit(&r, clear, ref_inst, {W, H})
		defer delete(ref)

		expect_exact_pixels(t, got, ref, W, H, tc.name)
	}
}

@(test)
split_rounded_rect_in_offset_layer_matches_direct :: proc(t: ^testing.T) {
	W :: 320
	H :: 260
	r: render.Renderer
	if !render.init_offscreen(&r, {W, H}, software = true) { return }
	defer render.destroy(&r)

	fonts: font.State
	font.init(&fonts)
	defer font.destroy(&fonts)

	dc: draw.Context
	draw.init(&dc, &r, &fonts)
	defer draw.destroy(&dc)

	render.set_corner_smoothing(&r, 1)
	bg := [4]f32{0.08, 0.1, 0.14, 1}
	box := draw.Rect{{40, 30}, {290, 230}}
	col := draw.Color{0.25, 0.6, 0.85, 0.75}

	// Draw into an offscreen layer whose origin is (40, 30) != (0, 0).
	render.frame_begin(&r, bg)
	draw.begin_frame(&dc, {W, H})
	draw.push_layer(&dc, box, 1)
	draw.rect(&dc, box, col, 20)
	draw.pop_layer(&dc)
	draw.end_frame(&dc)
	render.frame_end(&r)
	layered := render.read_pixels(&r)
	defer delete(layered)

	// Unsplit reference drawn through the same offset layer (same intermediate quantization).
	render.frame_begin(&r, bg)
	draw.begin_frame(&dc, {W, H})
	draw.push_layer(&dc, box, 1)
	draw.rect(&dc, box, col, 20)
	// Replace the split instances in the layer batch with a single unsplit Rect_Inst.
	dc.batches[len(dc.batches) - 1].first = 0
	clear(&dc.insts)
	append(&dc.insts, render.Rect_Inst{
		dst = {box.min.x, box.min.y, box.max.x, box.max.y},
		colors = {col, col, col, col},
		radii = {20, 20, 20, 20},
		soft = 1,
		use_tex = render.KIND_SHAPE,
		tex_size = font.ATLAS_SIZE,
	})
	draw.pop_layer(&dc)
	draw.end_frame(&dc)
	render.frame_end(&r)
	ref := render.read_pixels(&r)
	defer delete(ref)

	expect_exact_pixels(t, layered, ref, W, H, "offset layer split rounded rect")
}
