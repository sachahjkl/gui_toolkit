// Tests of the small static text glyph coverage cache in Slug mode: pixel parity against pure Slug (grayscale,
// LCD RGB/BGR, sRGB/Linear, text_gamma/contrast/exponent, darken/hint/supersample), routing rules, per-frame
// budget & atlas eviction without frame stalls, and per-frame cost measurement on a text-heavy scene.
package slug_atlas_test

import "core:fmt"
@(require) import "core:slice"
import "core:testing"
@(require) import "core:time"

// Timing measurements are opt-in (-define:SLUG_ATLAS_BENCH=true).
SLUG_ATLAS_BENCH :: #config(SLUG_ATLAS_BENCH, false)
import "gt:draw"
import "gt:font"
import "gt:render"

SIZE :: [2]int{320, 120}
BLACK :: draw.Color{0, 0, 0, 1}

Fx :: struct {
	r:     render.Renderer,
	fonts: font.State,
	dc:    draw.Context,
	ui:    font.Font_Id,
	mono:  font.Font_Id,
}

@(private = "file")
open :: proc(f: ^Fx, size := SIZE, space := render.Blend_Space.Srgb, settings := font.DEFAULT_SETTINGS) -> bool {
	if !render.init_offscreen(&f.r, size, warp = true, space = space) { return false }
	st := settings
	st.text_renderer = .Slug
	font.init(&f.fonts, st)
	ok1, ok2: bool
	f.ui, ok1 = font.load_embedded(&f.fonts, font.FALLBACK_UI_DATA)
	f.mono, ok2 = font.load_embedded(&f.fonts, font.FALLBACK_MONO_DATA)
	draw.init(&f.dc, &f.r, &f.fonts)
	return ok1 && ok2
}

@(private = "file")
close :: proc(f: ^Fx) { draw.destroy(&f.dc); render.destroy(&f.r); font.destroy(&f.fonts) }

@(private = "file")
frame :: proc(f: ^Fx, body: proc(f: ^Fx), force_slug := false, clear := [4]f32{1, 1, 1, 1}) -> []u8 {
	draw.begin_frame(&f.dc, {f32(f.r.size.x), f32(f.r.size.y)})
	if force_slug { f.dc.slug_atlas_budget = 0 }
	render.frame_begin(&f.r, clear)
	body(f)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	return render.read_pixels(&f.r, context.temp_allocator)
}

@(private = "file")
compare :: proc(a, b: []u8) -> (mean_diff: f64, ink_a, ink_b: f64) {
	n := len(a) / 4
	for i := 0; i + 3 < len(a); i += 4 {
		mean_diff += f64(abs(int(a[i]) - int(b[i])) + abs(int(a[i + 1]) - int(b[i + 1])) + abs(int(a[i + 2]) - int(b[i + 2]))) / 3
		ink_a += f64(255 - (int(a[i]) + int(a[i + 1]) + int(a[i + 2])) / 3)
		ink_b += f64(255 - (int(b[i]) + int(b[i + 1]) + int(b[i + 2])) / 3)
	}
	return mean_diff / f64(max(n, 1)), ink_a / f64(max(n, 1)), ink_b / f64(max(n, 1))
}

@(private = "file")
count_kinds :: proc(dc: ^draw.Context) -> (glyphs, slugs: int) {
	for inst in dc.insts {
		k := u32(inst.use_tex + 0.5)
		if k == render.KIND_GLYPH { glyphs += 1 }
		if k == render.KIND_SLUG { slugs += 1 }
	}
	return
}

@(private = "file")
sample_lines :: proc(f: ^Fx) {
	draw.text(&f.dc, f.ui, 13, {8, 22}, BLACK, "Hamburgefonstiv sphinx 0123456789")
	draw.text(&f.dc, f.ui, 16, {8, 46}, BLACK, "The quick brown fox jumps over the lazy dog")
	draw.text(&f.dc, f.mono, 14, {8, 70}, BLACK, "fn main() { return x + y * 42; }")
	draw.text(&f.dc, f.ui, 28, {8, 108}, BLACK, "Cached Atlas")
}

// Cached small static text matches pure Slug in both blend spaces (sRGB, Linear) and under custom text_gamma.
@(test)
cached_atlas_matches_slug_grayscale_and_gamma :: proc(t: ^testing.T) {
	for space in ([?]render.Blend_Space{.Srgb, .Linear}) {
		for custom_gamma in ([?]bool{false, true}) {
			a, b := new(Fx), new(Fx)
			defer free(a); defer free(b)
			if !open(a, SIZE, space) || !open(b, SIZE, space) { testing.fail_now(t, "no offscreen renderer") }
			defer close(a); defer close(b)
			if custom_gamma {
				tr := render.Text_Rendering{curve = .Power, gamma = 1.8, contrast = 0.5, coverage_exponent = 1.15}
				render.set_text_rendering(&a.r, tr)
				render.set_text_rendering(&b.r, tr)
			}
			// Warm up and verify cached atlas emits KIND_GLYPH with zero KIND_SLUG.
			_ = frame(a, sample_lines, false)
			img_cached := frame(a, sample_lines, false)
			glyphs, slugs := count_kinds(&a.dc)
			testing.expectf(t, glyphs > 80 && slugs == 0, "%v gamma=%v: expected cached KIND_GLYPH only, got %d glyph / %d slug", space, custom_gamma, glyphs, slugs)
			img_slug := frame(b, sample_lines, true)
			sg_g, sg_s := count_kinds(&b.dc)
			testing.expectf(t, sg_g == 0 && sg_s > 80, "forced Slug check: %d glyph / %d slug", sg_g, sg_s)
			diff, ink_c, ink_s := compare(img_cached, img_slug)
			testing.expectf(t, diff < 2.0, "%v gamma=%v: cached atlas differs from Slug by %.3f / 255", space, custom_gamma, diff)
			testing.expectf(t, ink_c > ink_s * 0.95 && ink_c < ink_s * 1.05, "%v gamma=%v: ink %.3f vs %.3f", space, custom_gamma, ink_c, ink_s)
		}
	}
}

// Whether small static text in these stripes is drawn from the coverage atlas: per colour stripe only where the backend
// blends each channel by itself (draw/text.odin's use_slug_atlas).
@(private = "file")
atlas_draws :: proc(r: ^render.Renderer, stripes: font.Subpixel_Text) -> bool {
	return stripes == .Off || render.text_subpixel_supported(r, false)
}

// Cached small static text matches pure Slug in LCD subpixel mode (RGB and BGR) and with Slug small-text options.
@(test)
cached_atlas_matches_slug_lcd_and_options :: proc(t: ^testing.T) {
	cases := [?]struct { name: string, stripes: font.Subpixel_Text, darken, ss, hint: f32 }{
		{"lcd_rgb", .Rgb, 0, 0, 0},
		{"lcd_bgr", .Bgr, 0, 0, 0},
		{"darken_ss_hint_gray", .Off, 0.15, 20, 24},
		{"darken_ss_hint_lcd", .Rgb, 0.15, 20, 24},
	}
	for c in cases {
		st := font.DEFAULT_SETTINGS
		st.subpixel_text = c.stripes
		st.slug_darken = c.darken
		st.slug_supersample_ppem = c.ss
		st.slug_hint_ppem = c.hint
		a, b := new(Fx), new(Fx)
		defer free(a); defer free(b)
		if !open(a, SIZE, .Srgb, st) || !open(b, SIZE, .Srgb, st) { testing.fail_now(t, "no offscreen renderer") }
		defer close(a); defer close(b)
		_ = frame(a, sample_lines, false)
		img_cached := frame(a, sample_lines, false)
		glyphs, slugs := count_kinds(&a.dc)
		if !atlas_draws(&a.r, c.stripes) {
			// (no atlas per colour stripe on this backend, render.WGPU_RECT_DUAL: the text stays Slug)
			testing.expectf(t, glyphs == 0 && slugs > 80, "%s: expected Slug only, got %d / %d", c.name, glyphs, slugs)
			continue
		}
		testing.expectf(t, glyphs > 80 && slugs == 0, "%s: expected cached KIND_GLYPH only, got %d / %d", c.name, glyphs, slugs)
		img_slug := frame(b, sample_lines, true)
		diff, ink_c, ink_s := compare(img_cached, img_slug)
		fmt.printfln("PARITY %s: mean_diff=%.3f/255 ink_cached=%.3f ink_slug=%.3f", c.name, diff, ink_c, ink_s)
		// Subpixel quantization to 1/4 px accounts for ~1-2.2/255 on dense LCD stems (text suite tolerance is < 5/255).
		testing.expectf(t, diff < 3.0, "%s: cached atlas differs from Slug by %.3f / 255", c.name, diff)
		testing.expectf(t, ink_c > ink_s * 0.95 && ink_c < ink_s * 1.05, "%s: ink %.3f vs %.3f", c.name, ink_c, ink_s)
		// Exact-position check (single glyphs at integer x -> zero 1/4 px quantization error): proves formula parity.
		exact_line :: proc(f: ^Fx) {
			for ch, idx in ([]string{"H", "e", "g", "W", "0", "8"}) {
				draw.text(&f.dc, f.ui, 16, {f32(10 + idx * 24), 40}, BLACK, ch)
				draw.text(&f.dc, f.mono, 14, {f32(10 + idx * 24), 80}, BLACK, ch)
			}
		}
		_ = frame(a, exact_line, false)
		e_cached := frame(a, exact_line, false)
		e_slug := frame(b, exact_line, true)
		ediff, _, _ := compare(e_cached, e_slug)
		fmt.printfln("EXACT %s: mean_diff=%.4f/255", c.name, ediff)
		testing.expectf(t, ediff < 0.5, "%s exact-x differs from Slug by %.4f / 255", c.name, ediff)
	}
}

// Routing: small unscaled static text uses KIND_GLYPH; large (>48 px), scaled, and rotated text stays KIND_SLUG.
@(test)
routing_keeps_large_scaled_and_rotated_on_slug :: proc(t: ^testing.T) {
	f := new(Fx)
	defer free(f)
	if !open(f) { testing.fail_now(t, "no offscreen renderer") }
	defer close(f)

	// Small static (14 px) -> KIND_GLYPH
	_ = frame(f, proc(f: ^Fx) { draw.text(&f.dc, f.ui, 14, {8, 30}, BLACK, "Small static text") })
	g, s := count_kinds(&f.dc)
	testing.expectf(t, g > 10 && s == 0 && len(f.dc.slug_runs) == 0, "small static: %d glyph / %d slug", g, s)

	// Large (> SLUG_ATLAS_MAX_PPEM) -> KIND_SLUG
	_ = frame(f, proc(f: ^Fx) { draw.text(&f.dc, f.ui, 60, {8, 70}, BLACK, "Big") })
	g, s = count_kinds(&f.dc)
	testing.expectf(t, g == 0 && s == 3 && len(f.dc.slug_runs) == 1, "large 60px: %d glyph / %d slug", g, s)

	// Scaled (zoomed / animated press squish) -> KIND_SLUG
	_ = frame(f, proc(f: ^Fx) {
		draw.push_scale(&f.dc, {10, 30}, 0.96)
		draw.text(&f.dc, f.ui, 14, {8, 30}, BLACK, "Squish")
		draw.pop_xform(&f.dc)
	})
	g, s = count_kinds(&f.dc)
	testing.expectf(t, g == 0 && s == 6, "scaled 0.96x: %d glyph / %d slug", g, s)

	// Rotated -> KIND_SLUG
	_ = frame(f, proc(f: ^Fx) {
		draw.push_transform(&f.dc, draw.affine_around(draw.affine_rotate(0.05), {60, 40}))
		draw.text(&f.dc, f.ui, 14, {8, 30}, BLACK, "Rotated")
		draw.pop_transform(&f.dc)
	})
	g, s = count_kinds(&f.dc)
	testing.expectf(t, g == 0 && s == 7, "rotated: %d glyph / %d slug", g, s)
}

// Budget and eviction: tiny atlas (256x256, 1 page) and tight per-frame budget never drop glyphs and converge to cache hits.
@(test)
budget_and_eviction_fall_back_to_slug_without_dropping_glyphs :: proc(t: ^testing.T) {
	st := font.DEFAULT_SETTINGS
	st.page_size = 256
	st.max_gray_pages = 1
	f, ref := new(Fx), new(Fx)
	defer free(f); defer free(ref)
	if !open(f, SIZE, .Srgb, st) || !open(ref, SIZE, .Srgb, st) { testing.fail_now(t, "no offscreen renderer") }
	defer close(f); defer close(ref)

	ref_img := frame(ref, sample_lines, true)

	// Frame 1 with a tiny budget (1500 samples): rasterizes a handful of glyphs and falls back to Slug for the rest.
	draw.begin_frame(&f.dc, {f32(SIZE.x), f32(SIZE.y)})
	f.dc.slug_atlas_budget = 1500
	render.frame_begin(&f.r, {1, 1, 1, 1})
	sample_lines(f)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	img_capped := render.read_pixels(&f.r, context.temp_allocator)
	g1, s1 := count_kinds(&f.dc)
	testing.expectf(t, g1 > 0 && s1 > 0, "tight budget must mix cached (%d) and Slug fallback (%d)", g1, s1)
	testing.expect(t, font.slug_atlas_stats(&f.fonts).budget_skips > 0, "budget skips recorded")
	diff1, _, _ := compare(img_capped, ref_img)
	testing.expectf(t, diff1 < 2.0, "budget-capped frame matches reference: %.3f / 255", diff1)

	// Flood the single 256x256 page with many sizes across frames until eviction happens.
	for sz in 18 ..= 44 {
		_ = frame(f, proc(f: ^Fx) {}, false) // advance clock
		draw.begin_frame(&f.dc, {f32(SIZE.x), f32(SIZE.y)})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw.text(&f.dc, f.ui, f32(sz), {4, 50}, BLACK, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
	}
	testing.expectf(t, font.atlas_evictions(&f.fonts) > 0, "expected atlas evictions on 256x256 single page")

	// Right after eviction, drawing sample_lines with a bounded budget still renders every glyph accurately.
	draw.begin_frame(&f.dc, {f32(SIZE.x), f32(SIZE.y)})
	f.dc.slug_atlas_budget = 4000
	render.frame_begin(&f.r, {1, 1, 1, 1})
	sample_lines(f)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	img_after := render.read_pixels(&f.r, context.temp_allocator)
	diff_after, _, _ := compare(img_after, ref_img)
	testing.expectf(t, diff_after < 2.0, "post-eviction frame matches reference: %.3f / 255", diff_after)

	// Subsequent frames finish filling the cache and reach 100% KIND_GLYPH.
	for _ in 0 ..< 4 { _ = frame(f, sample_lines, false) }
	g_final, s_final := count_kinds(&f.dc)
	testing.expectf(t, g_final > 80 && s_final == 0, "converged after eviction: %d glyph / %d slug", g_final, s_final)
}

// Text-heavy scene cost comparison (before = forced Slug vs after = cached coverage atlas):
// 40 lines x 80 chars (~3,200 glyphs) at 14 px (1x) and 28 px (2x), grayscale and LCD RGB.
@(test)
measure_text_heavy_scene_before_and_after :: proc(t: ^testing.T) {
	SCENE_W :: 1280
	SCENE_H :: 800
	LINES :: [?]string{
		"func render_frame(dc: ^draw.Context, view: ^View, dt: f32) -> Frame_Stats {   ",
		"    for row in view.visible_start ..< view.visible_end {                      ",
		"        draw.rect(dc, row.bounds, row.bg_color, 4.0)                          ",
		"        draw.text(dc, view.mono, 14, row.origin, row.fg_color, row.text)      ",
		"    } // 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz     ",
	}

	Bench_Cfg :: struct { name: string, size: f32, stripes: font.Subpixel_Text }
	cfgs := [?]Bench_Cfg{
		{"14px_gray", 14, .Off},
		{"14px_lcd",  14, .Rgb},
		{"28px_gray", 28, .Off},
		{"28px_lcd",  28, .Rgb},
	}

	for cfg in cfgs {
		st := font.DEFAULT_SETTINGS
		st.subpixel_text = cfg.stripes
		f_before, f_after := new(Fx), new(Fx)
		defer free(f_before); defer free(f_after)
		if !open(f_before, {SCENE_W, SCENE_H}, .Srgb, st) || !open(f_after, {SCENE_W, SCENE_H}, .Srgb, st) { testing.fail_now(t, "no offscreen renderer") }
		defer close(f_before); defer close(f_after)

		// Pre-shape the 5 distinct lines once.
		shaped_b: [len(LINES)]font.Shaped
		shaped_a: [len(LINES)]font.Shaped
		for line, i in LINES {
			shaped_b[i] = font.shape(&f_before.fonts, f_before.mono, cfg.size, line, {}, context.temp_allocator)
			shaped_a[i] = font.shape(&f_after.fonts, f_after.mono, cfg.size, line, {}, context.temp_allocator)
		}

		n_rows := cfg.size <= 16 ? 40 : 19
		line_h := cfg.size * 1.35

		draw_scene :: proc(f: ^Fx, shaped: ^[len(LINES)]font.Shaped, size, line_h: f32, n_rows: int, force_slug: bool) {
			draw.begin_frame(&f.dc, {SCENE_W, SCENE_H})
			if force_slug { f.dc.slug_atlas_budget = 0 }
			render.frame_begin(&f.r, {0.1, 0.1, 0.12, 1})
			for r in 0 ..< n_rows {
				y := 8 + f32(r) * line_h
				bg := r % 2 == 0 ? draw.Color{0.12, 0.12, 0.14, 1} : draw.Color{0.14, 0.14, 0.16, 1}
				draw.rect(&f.dc, {{8, y}, {SCENE_W - 8, y + line_h - 1}}, bg)
				draw.glyph_run(&f.dc, size, {16, y + size}, {0.92, 0.92, 0.94, 1}, shaped[r % len(LINES)].glyphs)
			}
			draw.end_frame(&f.dc)
			render.frame_end(&f.r)
		}

		// Warm up Slug data (before) and Slug atlas (after).
		draw_scene(f_before, &shaped_b, cfg.size, line_h, n_rows, true)
		// Measure warmup atlas upload bytes on frame 1 of after.
		draw_scene(f_after, &shaped_a, cfg.size, line_h, n_rows, false)
		warmup_atlas_bytes := 0
		{
			np := font.atlas_page_count(&f_after.fonts)
			for pi in 0 ..< np {
				_ = font.atlas_sync_page(&f_after.fonts, pi, 0, &warmup_atlas_bytes, proc(user: rawptr, page: int, kind: font.Page_Kind, x, y, w, h: int, pixels: []u8, stride: int) {
					(^int)(user)^ += w * h * (kind == .Color ? 4 : 1)
				})
			}
		}
		// Extra warmup frames if budget spanned >1 frame.
		for _ in 0 ..< 4 { draw_scene(f_after, &shaped_a, cfg.size, line_h, n_rows, false) }

		// Compute exact Slug curve evals per frame on before.
		slug_pixels, slug_evals := 0, 0
		lcd_on := cfg.stripes != .Off && render.text_subpixel_supported(&f_before.r, true)
		for r in 0 ..< n_rows {
			for gp in shaped_b[r % len(LINES)].glyphs {
				sg := font.slug_glyph(&f_before.fonts, gp.face, gp.id, cfg.size)
				p, e := font.slug_glyph_curve_evals(&f_before.fonts, sg, cfg.size, lcd_on)
				slug_pixels += p
				slug_evals += e
			}
		}

		// Capture steady-state atlas versions before steady-state loop.
		np := font.atlas_page_count(&f_after.fonts)
		vers := make([]u64, np, context.temp_allocator)
		for pi in 0 ..< np { _, _, vers[pi] = font.atlas_page_info(&f_after.fonts, pi) }

		when SLUG_ATLAS_BENCH {
			ITERS :: 6
			t_before, t_after: [ITERS]f64
			for it in 0 ..< ITERS {
				t0 := time.tick_now()
				draw_scene(f_before, &shaped_b, cfg.size, line_h, n_rows, true)
				_ = render.read_pixels(&f_before.r, context.temp_allocator)
				t_before[it] = time.duration_milliseconds(time.tick_since(t0))

				t1 := time.tick_now()
				draw_scene(f_after, &shaped_a, cfg.size, line_h, n_rows, false)
				_ = render.read_pixels(&f_after.r, context.temp_allocator)
				t_after[it] = time.duration_milliseconds(time.tick_since(t1))
			}
			slice.sort(t_before[:])
			slice.sort(t_after[:])
			med_b, med_a := t_before[ITERS / 2], t_after[ITERS / 2]
			gb, sb := count_kinds(&f_before.dc)
			ga, sa := count_kinds(&f_after.dc)
			stats := font.slug_atlas_stats(&f_after.fonts)
			fmt.printfln("BENCH %s: before=(glyph=%d slug=%d slug_runs=%d curve_evals=%d px=%d lavapipe_ms=%.2f) after=(glyph=%d slug=%d slug_runs=%d curve_evals=0 cached=%d warmup_upload_B=%d lavapipe_ms=%.2f)",
				cfg.name, gb, sb, len(f_before.dc.slug_runs), slug_evals, slug_pixels, med_b,
				ga, sa, len(f_after.dc.slug_runs), stats.cached, warmup_atlas_bytes, med_a)
		} else {
			draw_scene(f_before, &shaped_b, cfg.size, line_h, n_rows, true)
			draw_scene(f_after, &shaped_a, cfg.size, line_h, n_rows, false)
		}

		// Steady-state atlas upload bytes.
		steady_atlas_bytes := 0
		for pi in 0 ..< np {
			_ = font.atlas_sync_page(&f_after.fonts, pi, vers[pi], &steady_atlas_bytes, proc(user: rawptr, page: int, kind: font.Page_Kind, x, y, w, h: int, pixels: []u8, stride: int) {
				(^int)(user)^ += w * h * (kind == .Color ? 4 : 1)
			})
		}

		gb, sb := count_kinds(&f_before.dc)
		ga, sa := count_kinds(&f_after.dc)

		testing.expectf(t, sb > 1000 && gb == 0, "%s before: expected >1000 Slug insts", cfg.name)
		if atlas_draws(&f_after.r, cfg.stripes) {
			testing.expectf(t, ga == sb && sa == 0 && len(f_after.dc.slug_runs) == 0, "%s after: expected %d glyph / 0 slug, got %d / %d", cfg.name, sb, ga, sa)
		} else {
			testing.expectf(t, ga == 0 && sa == sb, "%s after: no atlas per colour stripe here, expected %d slug, got %d / %d", cfg.name, sb, ga, sa)
		}
		testing.expect_value(t, steady_atlas_bytes, 0)
	}
}


// Text marks (draw.Text_Mark) say a run's size on the target whatever its glyphs are drawn from: 14 px from the coverage
// atlas, from Slug outlines (the frame's budget spent), from the font's bitmaps (DirectWrite on Windows), and 14 px under a
// scale of 2 at 28 px; nothing is marked while a picture is recorded, nor with the list off.
@(test)
text_marks_say_the_drawn_size :: proc(t: ^testing.T) {
	marked :: proc(f: ^Fx) {
		draw.text(&f.dc, f.ui, 14, {10, 30}, BLACK, "Marked")
		draw.push_transform(&f.dc, draw.affine_mul(draw.affine_translate({20, 50}), draw.affine_scale({2, 2})))
		draw.text(&f.dc, f.ui, 14, {0, 10}, BLACK, "Big")
		draw.pop_transform(&f.dc)
	}
	check :: proc(t: ^testing.T, marks: []draw.Text_Mark, what: string) {
		if !testing.expectf(t, len(marks) == 2, "%s: two runs marked, got %d", what, len(marks)) { return }
		testing.expectf(t, marks[0].size == 14 && marks[0].pos == {10, 30} && marks[0].glyphs == 6, "%s: the 14 px run: %v", what, marks[0])
		testing.expectf(t, abs(marks[1].size - 28) < 1e-3 && marks[1].pos == {20, 70} && marks[1].glyphs == 3, "%s: the run under a scale of 2: %v", what, marks[1])
	}
	f := new(Fx)
	defer free(f)
	if !open(f) { testing.fail_now(t, "no offscreen renderer") }
	defer close(f)
	marks: [dynamic]draw.Text_Mark
	defer delete(marks)
	f.dc.text_marks = &marks
	_ = frame(f, marked)   // (the atlas filled)
	clear(&marks)
	_ = frame(f, marked)
	glyphs, _ := count_kinds(&f.dc)
	testing.expectf(t, glyphs > 0, "atlas: the small run is drawn from the coverage atlas (%d glyphs)", glyphs)
	check(t, marks[:], "atlas")
	clear(&marks)
	_ = frame(f, marked, force_slug = true)
	_, slugs := count_kinds(&f.dc)
	testing.expectf(t, slugs > 0, "Slug: drawn from the outlines (%d)", slugs)
	check(t, marks[:], "Slug")
	// a picture records in its own space: no mark
	clear(&marks)
	pic: draw.Picture
	defer draw.picture_destroy(&pic)
	draw.begin_frame(&f.dc, {f32(f.r.size.x), f32(f.r.size.y)})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.picture_begin(&f.dc, &pic)
	marked(f)
	draw.picture_end(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	testing.expectf(t, len(marks) == 0, "nothing marked while recording (%d)", len(marks))
	// off
	f.dc.text_marks = nil
	_ = frame(f, marked)
	testing.expect_value(t, len(marks), 0)
	when ODIN_OS == .Windows {
		// the font's bitmaps (DirectWrite)
		b := new(Fx)
		defer free(b)
		if !render.init_offscreen(&b.r, SIZE, warp = true) { testing.fail_now(t, "no offscreen renderer") }
		st := font.DEFAULT_SETTINGS
		st.text_renderer = .Atlas
		font.init(&b.fonts, st)
		ok: bool
		b.ui, ok = font.load_embedded(&b.fonts, font.FALLBACK_UI_DATA)
		draw.init(&b.dc, &b.r, &b.fonts)
		defer close(b)
		testing.expect(t, ok, "the embedded face")
		bm: [dynamic]draw.Text_Mark
		defer delete(bm)
		b.dc.text_marks = &bm
		_ = frame(b, marked)
		bg, bs := count_kinds(&b.dc)
		testing.expectf(t, bg > 0 && bs == 0, "bitmaps: %d glyphs, %d Slug", bg, bs)
		check(t, bm[:], "bitmaps")
	}
}
