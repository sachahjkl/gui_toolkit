// Pixel tests of the cost-saving paths of filters (WARP, both blend spaces, both filter precisions): blurs on reduced
// images against the exact gaussian, kept filter results against drawn ones (hits, whole-pixel moves, invalidation),
// color matrices applied by the composite, kept backdrops, pooled textures reused without clearing, the per-step GPU
// profile, the GPU time of a frame (set_gpu_timing).   odin test tests/gpufx -collection:gt=src -vet
package gpufx_test

import "core:math"
import "core:testing"
import base "gt:base"
import "gt:draw"
import "gt:font"
import "gt:render"

SIZE :: [2]int{160, 160}

Fx :: struct {
	r:     render.Renderer,
	fonts: font.State,
	dc:    draw.Context,
}

@(private = "file", thread_local) current_space: render.Blend_Space
@(private = "file", thread_local) current_format: render.Target_Format

@(private = "file")
open :: proc(f: ^Fx) -> bool {
	if !render.init_offscreen(&f.r, SIZE, warp = true, space = current_space) { return false }
	draw.init(&f.dc, &f.r, &f.fonts)
	render.set_filter_precision(&f.r, current_format)
	return true
}

@(private = "file")
close :: proc(f: ^Fx) { draw.destroy(&f.dc); render.destroy(&f.r) }

@(private = "file", thread_local) cur_body: proc(dc: ^draw.Context)

@(private = "file")
frame :: proc(f: ^Fx, body: proc(dc: ^draw.Context), clear := [4]f32{0, 0, 0, 1}) -> []u8 {
	draw.begin_frame(&f.dc, {f32(SIZE.x), f32(SIZE.y)})
	render.frame_begin(&f.r, clear)
	body(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	return render.read_pixels(&f.r, context.temp_allocator)
}

@(private = "file")
px :: proc(img: []u8, x, y: int) -> [4]int {
	o := (y * SIZE.x + x) * 4
	return {int(img[o]), int(img[o + 1]), int(img[o + 2]), int(img[o + 3])}
}

@(private = "file")
dec :: proc(c: f32) -> f32 { return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4) }

// Coverage (0..1) of a white-on-black frame pixel.
@(private = "file")
cov :: proc(img: []u8, x, y: int) -> f32 {
	v := f32(px(img, x, y)[0]) / 255
	return current_space == .Srgb ? v : dec(v)
}

// Largest difference between two frames, in 8-bit levels.
@(private = "file")
max_diff :: proc(a, b: []u8) -> int {
	d := 0
	for i in 0 ..< len(a) { d = max(d, abs(int(a[i]) - int(b[i]))) }
	return d
}

// The exact blur of a white square [x0, x1) x [y0, y1) at a pixel center: a product of differences of erf.
@(private = "file")
gauss_box :: proc(x, y: f32, x0, y0, x1, y1, sigma: f32) -> f32 {
	k := 1 / (sigma * math.SQRT_TWO)
	gx := 0.5 * (f32(math.erf(f64((x1 - x) * k))) - f32(math.erf(f64((x0 - x) * k))))
	gy := 0.5 * (f32(math.erf(f64((y1 - y) * k))) - f32(math.erf(f64((y0 - y) * k))))
	return gx * gy
}

@(private = "file", thread_local) current_sigma: f32

// Each configuration: both blend spaces, both filter precisions.
@(private = "file")
each_config :: proc(t: ^testing.T, body: proc(t: ^testing.T, f: ^Fx)) {
	for space in render.Blend_Space {
		for format in render.Target_Format {
			current_space, current_format = space, format
			f: Fx
			if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
			body(t, &f)
			close(&f)
		}
	}
}

// Blurs at and above the switch limit run Dual Kawase on a reduced pyramid and come back through the composite's
// bilinear sampling: within 2.5 % of coverage of the exact gaussian in fp16 (3.2 % in Unorm8, where four 8-bit sRGB
// passes add ~1 sRGB step ≈ 0.005 in linear light), and 0.6 % on average.
@(test)
reduced_blurs_stay_close_to_the_gaussian :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		max_err: f32 = current_format == .Unorm8 ? 0.032 : 0.025
		for sigma in ([]f32{3, 6, 11, 18, 30}) {
			current_sigma = sigma
			img := frame(f, proc(dc: ^draw.Context) {
				fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
				draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
				draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
				draw.pop_layer(dc)
			})
			worst, sum: f32
			for y in 0 ..< SIZE.y {
				for x in 0 ..< SIZE.x {
					d := abs(cov(img, x, y) - gauss_box(f32(x) + 0.5, f32(y) + 0.5, 64, 64, 96, 96, sigma))
					worst = max(worst, d)
					sum += d
				}
			}
			mean := sum / f32(SIZE.x * SIZE.y)
			testing.expectf(t, worst < max_err && mean < 0.006, "%v %v blur(%v): max %v, mean %v of coverage from the gaussian", current_space, current_format, sigma, worst, mean)
		}
	})
}

@(private = "file", thread_local) scene_shift: draw.Vec2
@(private = "file", thread_local) scene_key: u64
@(private = "file", thread_local) scene_cache: bool
@(private = "file", thread_local) scene_filters: []draw.Filter
@(private = "file", thread_local) scene_blend: draw.Blend_Mode
@(private = "file", thread_local) drawn: int
@(private = "file", thread_local) scene_under: u64

// A card with a blurred drop shadow and a color filter, at scene_shift; its content changes with scene_key.
@(private = "file")
card :: proc(dc: ^draw.Context) {
	draw.rect(dc, {{0, 0}, {160, 80}}, draw.srgb(0.9, 0.85, 0.3))
	draw.rect(dc, {{0, 80}, {160, 160}}, draw.srgb(0.2, 0.4, 0.8))
	o := scene_shift
	r := draw.Rect{o + {40, 40}, o + {100, 90}}
	fx := draw.Layer_Effects{alpha = 0.9, filters = scene_filters, blend = scene_blend}
	if scene_cache { fx.cache_id, fx.cache_key, fx.cache_anchor, fx.cache_under = 7, scene_key, o, scene_under }
	if draw.push_effects(dc, r, fx) {
		drawn += 1
		c := scene_key == 1 ? draw.srgb(0.8, 0.2, 0.1) : draw.srgb(0.1, 0.7, 0.3)
		draw.rect(dc, draw.rect_pad(r, -4), c, 8)
		draw.rect(dc, {o + {50, 55}, o + {90, 65}}, draw.WHITE, 3)
	}
	draw.pop_layer(dc)
}

// A kept result is composited instead of the content being drawn, and gives the same pixels as drawing it; whole-pixel
// moves of the anchor reuse it; a new key, other filters or a fractional move draw it again.
@(test)
kept_layers_match_drawn_ones :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		base := []draw.Filter{draw.filter_drop_shadow({4, 6}, 5, {0, 0, 0, 0.6}), draw.filter_blur(1.5), draw.filter_sepia(0.7)}
		scene_filters, scene_blend, scene_key, scene_shift = base, .Normal, 1, {}
		scene_cache = false
		want := frame(f, card)
		scene_cache = true
		drawn = 0
		a := frame(f, card)   // asked once: drawn, not kept
		b := frame(f, card)   // asked twice in a row: drawn and kept
		c := frame(f, card)   // kept result
		testing.expectf(t, drawn == 2, "%v %v: content drawn twice, then kept (drawn %d)", current_space, current_format, drawn)
		s := draw.layer_cache_stats(&f.dc)
		testing.expectf(t, s.hits == 1 && s.entries == 1, "one hit: %v", s)
		testing.expectf(t, max_diff(a, want) <= 1 && max_diff(b, want) <= 1 && max_diff(c, want) <= 1, "kept = drawn: %d %d %d", max_diff(a, want), max_diff(b, want), max_diff(c, want))

		// a whole-pixel move: the kept result, moved (the content would be drawn moved by as much)
		scene_shift = {13, -7}
		scene_cache = false
		want_moved := frame(f, card)
		scene_cache = true
		drawn = 0
		moved := frame(f, card)
		testing.expectf(t, drawn == 0, "a whole-pixel move reuses the kept result")
		testing.expectf(t, max_diff(moved, want_moved) <= 1, "moved kept result = drawn moved: %d", max_diff(moved, want_moved))

		// the trailing color matrix is the composite's: another one reuses the kept result
		scene_filters = []draw.Filter{base[0], base[1], draw.filter_hue_rotate(0.191)}
		scene_cache = false
		want_hue := frame(f, card)
		scene_cache = true
		drawn = 0
		_ = frame(f, card)
		hue := frame(f, card)
		testing.expectf(t, drawn == 0, "a new trailing color matrix reuses the kept result (drawn %d)", drawn)
		testing.expectf(t, max_diff(hue, want_hue) <= 1, "hue-rotate on the kept result = drawn: %d", max_diff(hue, want_hue))

		// another key: drawn again, the new content shows
		scene_key = 2
		scene_cache = false
		want_key := frame(f, card)
		scene_cache = true
		drawn = 0
		k := frame(f, card)
		testing.expectf(t, drawn == 1 && max_diff(k, want_key) <= 1, "a new key draws again (drawn %d, diff %d)", drawn, max_diff(k, want_key))

		// other filters run by passes: drawn again
		scene_filters = []draw.Filter{draw.filter_drop_shadow({4, 6}, 9, {0, 0, 0, 0.6}), base[1], base[2]}
		drawn = 0
		_ = frame(f, card)
		testing.expectf(t, drawn == 1, "another shadow draws again")

		// a fractional move: drawn again
		scene_filters = base
		for _ in 0 ..< 3 { _ = frame(f, card) }
		scene_shift = {13.5, -7}
		drawn = 0
		_ = frame(f, card)
		testing.expectf(t, drawn == 1, "a fractional move draws again")

		// with a blend mode: the kept result blends with what is under it this frame
		scene_shift, scene_filters, scene_blend = {}, base, .Multiply
		defer scene_filters = nil
		scene_cache = false
		want_blend := frame(f, card)
		scene_cache = true
		for _ in 0 ..< 3 { _ = frame(f, card) }
		drawn = 0
		bl := frame(f, card)
		testing.expectf(t, drawn == 0 && max_diff(bl, want_blend) <= 1, "kept result through multiply = drawn (drawn %d, diff %d)", drawn, max_diff(bl, want_blend))
		// what lies under is known too: the blended pixels are kept, no copy of what is under
		scene_under = 1
		for _ in 0 ..< 3 { _ = frame(f, card) }
		drawn = 0
		blr := frame(f, card)
		copies := 0
		for op in f.dc.ops { if op.kind == .Copy { copies += 1 } }
		testing.expectf(t, drawn == 0 && copies == 0 && max_diff(blr, want_blend) <= 1, "kept blended pixels = drawn (drawn %d, copies %d, diff %d)", drawn, copies, max_diff(blr, want_blend))
		scene_under = 0

		// nothing kept with caching off; kept textures go back to the pool
		draw.set_layer_cache(&f.dc, 0)
		drawn = 0
		_ = frame(f, card)
		testing.expectf(t, drawn == 1 && render.kept_targets_bytes(&f.r) == 0, "cache off: drawn, nothing kept (%d bytes)", render.kept_targets_bytes(&f.r))
	})
}

// A layer kept while partly visible is drawn whole (small enough), so scrolling more of it into view still matches.
@(test)
kept_layers_are_drawn_whole :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		scene_filters, scene_blend, scene_key, scene_cache = []draw.Filter{draw.filter_blur(3)}, .Normal, 1, true
		defer scene_filters = nil
		scene_shift = {-60, 0}   // the card half off the frame
		for _ in 0 ..< 3 { _ = frame(f, card) }
		scene_shift = {-20, 0}
		drawn = 0
		got := frame(f, card)
		scene_cache = false
		want := frame(f, card)
		testing.expectf(t, drawn == 1, "moved into view: the kept result was drawn whole (drawn %d)", drawn - 1)
		testing.expectf(t, max_diff(got, want) <= 1, "and matches: %d", max_diff(got, want))
	})
}

@(private = "file", thread_local) bd_key: u64
@(private = "file", thread_local) bd_cache: bool

@(private = "file")
glass :: proc(dc: ^draw.Context) {
	for i in 0 ..< 8 {
		x := f32(i) * 20
		draw.rect(dc, {{x, 0}, {x + 10, 160}}, bd_key == 1 ? draw.srgb(1, 0.2, 0.2) : draw.srgb(0.2, 1, 0.2))
	}
	fl := []draw.Filter{draw.filter_blur(14), draw.filter_saturate(1.8)}
	r := draw.Rect{{30, 40}, {130, 120}}
	if bd_cache {
		draw.backdrop(dc, r, {12, 12, 12, 12}, fl, cache_id = 3, cache_key = bd_key, cache_anchor = r.min)
	} else {
		draw.backdrop(dc, r, {12, 12, 12, 12}, fl)
	}
	draw.rect(dc, r, {1, 1, 1, 0.2}, 12)
}

// A kept backdrop (what lies under it unchanged) gives the pixels of a captured one, without a copy or a pass.
@(test)
kept_backdrops_match_captured_ones :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		bd_key, bd_cache = 1, false
		want := frame(f, glass)
		bd_cache = true
		for _ in 0 ..< 3 { _ = frame(f, glass) }
		got := frame(f, glass)
		passes, copies := 0, 0
		for op in f.dc.ops {
			if op.kind == .Pass { passes += 1 }
			if op.kind == .Copy { copies += 1 }
		}
		testing.expectf(t, passes == 0 && copies == 0, "kept backdrop: no pass, no copy (%d, %d)", passes, copies)
		testing.expectf(t, max_diff(got, want) <= 1, "kept backdrop = captured: %d", max_diff(got, want))
		// what lies under changed (a new key): captured again
		bd_key = 2
		changed := frame(f, glass)
		testing.expect(t, max_diff(changed, got) > 20, "a new key captures what is under it now")
	})
}

// Pooled textures are not cleared before a pass: what a previous user left past a pass's region is never read.
@(test)
stale_texels_are_never_read :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		draw.set_layer_cache(&f.dc, 0)
		for _ in 0 ..< 2 {
			_ = frame(f, proc(dc: ^draw.Context) {
				fl := [1]draw.Filter{draw.filter_blur(2)}
				draw.push_effects(dc, {{0, 0}, {160, 160}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
				draw.rect(dc, {{0, 0}, {160, 160}}, draw.WHITE)
				draw.pop_layer(dc)
			})
		}
		img := frame(f, proc(dc: ^draw.Context) {
			fl := [2]draw.Filter{draw.filter_blur(3), draw.filter_drop_shadow({2, 2}, 2, {1, 1, 1, 1})}
			draw.push_effects(dc, {{20, 20}, {28, 28}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{20, 20}, {28, 28}}, draw.Color{1, 0, 0, 1})
			draw.pop_layer(dc)
		})
		worst := 0
		for y in 0 ..< SIZE.y {
			for x in 0 ..< SIZE.x {
				if x < 50 && y < 50 { continue }
				p := px(img, x, y)
				worst = max(worst, p[0], p[1], p[2])
			}
		}
		testing.expectf(t, worst == 0, "%v %v: nothing past the small layer's reach (got %d)", current_space, current_format, worst)
	})
}

@(private = "file", thread_local) mask_key: u64
@(private = "file", thread_local) mask_on: bool
@(private = "file", thread_local) mask_drawn: int

// A card masked by a luminance gradient (mask_key moves its stop), with scene_filters; kept when scene_cache. With
// mask_on false, the same card with the same id and key, unmasked.
@(private = "file")
masked_card :: proc(dc: ^draw.Context) {
	draw.rect(dc, {{0, 0}, {160, 160}}, draw.srgb(0.2, 0.4, 0.8))
	o := scene_shift
	r := draw.Rect{o + {30, 30}, o + {130, 110}}
	fx := draw.Layer_Effects{alpha = 1, filters = scene_filters}
	if scene_cache { fx.cache_id, fx.cache_key, fx.cache_anchor = 9, scene_key ~ (mask_key << 8), o }
	if !mask_on {
		if draw.push_effects(dc, r, fx) {
			drawn += 1
			draw.rect(dc, draw.rect_pad(r, -6), draw.srgb(0.9, 0.3, 0.1), 10)
		}
		draw.pop_layer(dc)
		return
	}
	if draw.push_mask(dc, r, fx) {
		drawn += 1
		draw.rect(dc, draw.rect_pad(r, -6), draw.srgb(0.9, 0.3, 0.1), 10)
		draw.mask_layer(dc, .Luminance, .Add)
		mask_drawn += 1
		split := o.x + 50 + f32(mask_key) * 20
		draw.rect(dc, {o + {30, 30}, {split, o.y + 110}}, draw.WHITE)
		draw.rect(dc, {{split, o.y + 30}, o + {130, 70}}, draw.srgb(0.5, 0.5, 0.5))
		draw.mask_layer(dc, .Alpha, .Exclude)
		draw.rect(dc, {o + {60, 60}, o + {80, 80}}, draw.WHITE)
	}
	draw.pop_mask(dc)
}

// A masked layer's kept result has its mask in it: the same pixels as drawing content and mask, neither of which is
// drawn while it stands; a whole-pixel move reuses it; a new mask (key) draws again; trailing matrices that commute
// with the mask stay live, others run before it; a masked and an unmasked layer never share a result.
@(test)
kept_masked_layers_match_drawn_ones :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		scene_filters = []draw.Filter{draw.filter_blur(2), draw.filter_hue_rotate(0.127), draw.filter_opacity(0.8)}
		scene_key, mask_key, mask_on, scene_shift = 1, 0, true, {}
		scene_cache = false
		want := frame(f, masked_card)
		scene_cache = true
		drawn, mask_drawn = 0, 0
		a := frame(f, masked_card)
		b := frame(f, masked_card)
		c := frame(f, masked_card)
		testing.expectf(t, drawn == 2 && mask_drawn == 2, "%v %v: drawn twice, then kept (content %d, mask %d)", current_space, current_format, drawn, mask_drawn)
		testing.expectf(t, max_diff(a, want) <= 1 && max_diff(b, want) <= 1 && max_diff(c, want) <= 1, "kept masked = drawn: %d %d %d", max_diff(a, want), max_diff(b, want), max_diff(c, want))

		scene_shift = {9, 5}
		scene_cache = false
		want_moved := frame(f, masked_card)
		scene_cache = true
		drawn = 0
		moved := frame(f, masked_card)
		testing.expectf(t, drawn == 0 && max_diff(moved, want_moved) <= 1, "moved kept masked result = drawn (drawn %d, diff %d)", drawn, max_diff(moved, want_moved))

		// another trailing hue: still the kept result (hue commutes with the mask)
		scene_filters = []draw.Filter{draw.filter_blur(2), draw.filter_hue_rotate(0.318), draw.filter_opacity(0.8)}
		scene_cache = false
		want_hue := frame(f, masked_card)
		scene_cache = true
		drawn = 0
		hue := frame(f, masked_card)
		testing.expectf(t, drawn == 0 && max_diff(hue, want_hue) <= 1, "live hue on a kept masked result (drawn %d, diff %d)", drawn, max_diff(hue, want_hue))

		// a matrix adding alpha does not commute with the mask: it runs before it, and changing it draws again
		add_alpha := draw.Color_Matrix{1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0.3}
		scene_filters = []draw.Filter{draw.filter_blur(2), draw.filter_matrix(add_alpha)}
		scene_cache = false
		want_add := frame(f, masked_card)
		scene_cache = true
		for _ in 0 ..< 3 { _ = frame(f, masked_card) }
		add_alpha[19] = 0.5
		scene_filters = []draw.Filter{draw.filter_blur(2), draw.filter_matrix(add_alpha)}
		drawn = 0
		_ = frame(f, masked_card)
		testing.expectf(t, drawn == 1, "a non-commuting matrix is part of the kept result (drawn %d)", drawn)
		add_alpha[19] = 0.3
		scene_filters = []draw.Filter{draw.filter_blur(2), draw.filter_matrix(add_alpha)}
		for _ in 0 ..< 3 { _ = frame(f, masked_card) }
		got_add := frame(f, masked_card)
		testing.expectf(t, max_diff(got_add, want_add) <= 1, "kept, the alpha offset under the mask = drawn: %d", max_diff(got_add, want_add))

		// a new mask: drawn again
		scene_filters = []draw.Filter{draw.filter_blur(2)}
		defer scene_filters = nil
		for _ in 0 ..< 3 { _ = frame(f, masked_card) }
		mask_key = 2
		scene_cache = false
		want_mask := frame(f, masked_card)
		scene_cache = true
		drawn = 0
		m := frame(f, masked_card)
		testing.expectf(t, drawn == 1 && max_diff(m, want_mask) <= 1, "a new mask draws again (drawn %d, diff %d)", drawn, max_diff(m, want_mask))

		// unmasked, same id and caller key: not the masked result
		for _ in 0 ..< 3 { _ = frame(f, masked_card) }
		mask_on = false
		scene_cache = false
		want_plain := frame(f, masked_card)
		scene_cache = true
		drawn = 0
		p := frame(f, masked_card)
		testing.expectf(t, drawn == 1 && max_diff(p, want_plain) <= 1, "unmasked never takes the masked result (drawn %d, diff %d)", drawn, max_diff(p, want_plain))
		mask_on = true
	})
}

// A large blur ends reduced; the mask still applies at scale 1: blurred square times a half-plane mask.
@(test)
masks_apply_over_reduced_blurs :: proc(t: ^testing.T) {
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		draw.set_layer_cache(&f.dc, 0)
		img := frame(f, proc(dc: ^draw.Context) {
			fl := [1]draw.Filter{draw.filter_blur(14)}
			draw.push_mask(dc, {{56, 56}, {104, 104}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{56, 56}, {104, 104}}, draw.WHITE)
			draw.mask_layer(dc, .Alpha, .Add)
			draw.rect(dc, {{0, 0}, {80, 160}}, draw.WHITE)
			draw.pop_mask(dc)
		})
		worst: f32
		for y in 0 ..< SIZE.y {
			for x in 0 ..< SIZE.x {
				want := x < 80 ? gauss_box(f32(x) + 0.5, f32(y) + 0.5, 56, 56, 104, 104, 14) : 0
				worst = max(worst, abs(cov(img, x, y) - want))
			}
		}
		testing.expectf(t, worst < 0.03, "%v %v: masked reduced blur within %v of coverage", current_space, current_format, worst)
	})
}

// The per-step profile counts the steps of a frame and gives them times that add up to at most the frame's.
@(test)
gpu_profile_counts_steps :: proc(t: ^testing.T) {
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)
	render.set_gpu_profile(&f.r, true)
	draw.set_layer_cache(&f.dc, 0)
	p: render.Gpu_Profile
	ok := false
	for _ in 0 ..< 12 {
		_ = frame(&f, proc(dc: ^draw.Context) {
			fl := [2]draw.Filter{draw.filter_blur(20), draw.filter_grayscale(1)}
			draw.push_effects(dc, {{20, 20}, {120, 120}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{20, 20}, {120, 120}}, draw.WHITE)
			draw.pop_layer(dc)
		})
		p, ok = render.gpu_profile(&f.r)
	}
	if !ok { return }   // no timestamps on this device
	// blur(20) with the limit at 8: a reduction by 4 in one pass, then 2 Kawase down + 2 Kawase up; grayscale goes to the composite
	testing.expectf(t, p.steps[.Clear].count == 1 && p.steps[.Downsample].count == 1 && p.steps[.Blur].count == 4 && p.steps[.Color].count == 0, "steps: %v", p.steps)
	testing.expectf(t, p.steps[.Draw_Layer].count == 1 && p.steps[.Draw_Frame].count >= 1, "draw runs: %v", p.steps)
	sum: f32
	for s in p.steps { sum += s.ms }
	if !base.perf_skip("GPU step times") { testing.expectf(t, sum <= p.total_ms * 1.01 + 0.01, "steps %v ms within the frame's %v ms", sum, p.total_ms) }
}

// GPU timing (set_gpu_timing): off, nothing is measured; on, each frame_submit is timed and read back a few frames late,
// with the index of the submit it measured.
@(test)
gpu_timing_measures_the_frames :: proc(t: ^testing.T) {
	TIMED_FRAMES :: 8   // more than the ring of queries read back late
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)
	body :: proc(dc: ^draw.Context) { draw.rect(dc, {{10, 10}, {150, 150}}, draw.WHITE) }
	if !render.GPU_TIMING {
		for _ in 0 ..< TIMED_FRAMES { _ = frame(&f, body) }
		_, _, measured := render.gpu_result(&f.r)
		testing.expect(t, !measured && render.gpu_ms(&f.r) == 0, "off: nothing measured")
		testing.expect_value(t, render.gpu_next_frame(&f.r), 0)
	}
	render.set_gpu_timing(&f.r, true)
	first := render.gpu_next_frame(&f.r)
	for _ in 0 ..< TIMED_FRAMES { _ = frame(&f, body) }
	next := render.gpu_next_frame(&f.r)
	testing.expectf(t, next > first && next <= first + TIMED_FRAMES, "timed submits %v .. %v", first, next)
	ms, index, ok := render.gpu_result(&f.r)
	if render.USE_WGPU && !ok { return }   // (no timestamp queries on this adapter)
	if !testing.expect(t, ok, "a frame measured") { return }
	testing.expectf(t, index >= first && index < next, "the frame measured %v is one of %v .. %v", index, first, next)
	testing.expectf(t, ms > 0 && ms == render.gpu_ms(&f.r), "its time %v ms", ms)
}
// A line at an angle: whole on its axis, nothing away from it, and edges of partial coverage, where rows of a rect would leave steps.
// The stroke of an O: its outer and inner edges, nothing inside or out.
@(test)
a_glyph_is_stroked_along_its_outlines :: proc(t: ^testing.T) {
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	font.init(&f.fonts)
	defer font.destroy(&f.fonts)
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)
	img := frame(&f, proc(dc: ^draw.Context) {
		id, _ := font.load_embedded(dc.fonts, font.FALLBACK_UI_DATA)
		sh := font.shape(dc.fonts, id, 100, "O", {}, context.temp_allocator)
		draw.glyph_run_stroke(dc, 100, {30, 130}, {1, 1, 1, 1}, sh.glyphs, 3)
	})
	runs, was := 0, false
	for x in 0 ..< SIZE.x {
		on := cov(img, x, 95) > 0.5
		if on && !was { runs += 1 }
		was = on
	}
	testing.expect_value(t, runs, 4)
}

@(test)
a_line_is_smooth_at_any_angle :: proc(t: ^testing.T) {
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)
	img := frame(&f, proc(dc: ^draw.Context) { draw.line(dc, {20, 30}, {140, 110}, 4, {1, 1, 1, 1}) })
	testing.expectf(t, cov(img, 80, 70) > 0.95, "on its axis: %v", cov(img, 80, 70))
	testing.expectf(t, cov(img, 80, 90) < 0.01 && cov(img, 80, 50) < 0.01, "away from it: %v, %v", cov(img, 80, 90), cov(img, 80, 50))
	partial := 0
	for y in 0 ..< SIZE.y {
		for x in 0 ..< SIZE.x {
			if v := cov(img, x, y); v > 0.1 && v < 0.9 { partial += 1 }
		}
	}
	testing.expectf(t, partial > 100, "its edges are soft: %d pixels between", partial)

	// the pieces of a polyline leave no gap where they meet
	img = frame(&f, proc(dc: ^draw.Context) {
		pts := [?]draw.Vec2{{20, 80}, {60, 40}, {100, 120}, {140, 80}}
		draw.polyline(dc, pts[:], 4, {1, 1, 1, 1})
	})
	testing.expectf(t, cov(img, 60, 40) > 0.9 && cov(img, 100, 120) > 0.9, "whole at its joints: %v, %v", cov(img, 60, 40), cov(img, 100, 120))
}

// A curve goes where the formula says, and a shape with a hole leaves it empty, with no seam from one contour to the other.
@(test)
paths_fill_and_stroke_curves :: proc(t: ^testing.T) {
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)
	img := frame(&f, proc(dc: ^draw.Context) { draw.bezier(dc, {20, 120}, {50, 10}, {110, 150}, {140, 40}, 4, {1, 1, 1, 1}) })
	for k in 1 ..< 8 {
		at := draw.bezier_cubic_at({20, 120}, {50, 10}, {110, 150}, {140, 40}, f32(k) / 8)
		testing.expectf(t, cov(img, int(at.x), int(at.y)) > 0.5, "on the curve at %v: %v", at, cov(img, int(at.x), int(at.y)))
	}
	testing.expectf(t, cov(img, 80, 20) < 0.01, "not off it: %v", cov(img, 80, 20))

	// a ring: outside, the ring, the hole, and the two contours' starts are not joined
	img = frame(&f, proc(dc: ^draw.Context) {
		p := draw.path_make(allocator = context.temp_allocator)
		draw.path_arc(&p, {80, 80}, {60, 60}, 0, 1)
		draw.path_close(&p)
		draw.path_arc(&p, {80, 80}, {30, 30}, 1, 0)
		draw.path_close(&p)
		draw.path_fill(dc, &p, {1, 1, 1, 1})
	})
	testing.expectf(t, cov(img, 80, 35) > 0.95 && cov(img, 35, 80) > 0.95, "the ring: %v, %v", cov(img, 80, 35), cov(img, 35, 80))
	testing.expectf(t, cov(img, 80, 80) < 0.01, "its hole: %v", cov(img, 80, 80))
	testing.expectf(t, cov(img, 125, 80) > 0.95, "no seam where the contours start: %v", cov(img, 125, 80))
	testing.expectf(t, cov(img, 150, 20) < 0.01, "outside: %v", cov(img, 150, 20))

	// a translucent stroke is even: its pieces do not add up where they overlap
	img = frame(&f, proc(dc: ^draw.Context) {
		p := draw.path_make(allocator = context.temp_allocator)
		draw.path_move_to(&p, {20, 80})
		draw.path_line_to(&p, {80, 80})
		draw.path_line_to(&p, {140, 80})
		draw.path_stroke(dc, &p, 8, {1, 1, 1, 0.5})
	})
	a, b := cov(img, 50, 80), cov(img, 80, 80)
	testing.expectf(t, math.abs(a - b) < 0.02, "the same along it and at a joint: %v, %v", a, b)
}

// A path over itself has no seam where its edges cross its own fill (two contours that overlap, a contour that crosses
// itself); its outer edges stay soft. The edges lie half way across pixels (x.5), so a pixel centre sits on them.
@(test)
path_fill_overlaps_have_no_seams :: proc(t: ^testing.T) {
	current_space, current_format = .Srgb, .Unorm8
	f: Fx
	if !open(&f) { testing.fail_now(t, "no D3D11 device (WARP)") }
	defer close(&f)

	// two squares wound the same way, the second over the first's lower right quarter
	img := frame(&f, proc(dc: ^draw.Context) {
		p := draw.path_make(allocator = context.temp_allocator)
		for o in ([?]f32{30.5, 60.5}) {
			draw.path_move_to(&p, {o, o})
			draw.path_line_to(&p, {o + 60, o})
			draw.path_line_to(&p, {o + 60, o + 60})
			draw.path_line_to(&p, {o, o + 60})
			draw.path_close(&p)
		}
		draw.path_fill(dc, &p, {1, 1, 1, 1})
	})
	lightest: f32 = 1
	for k in 63 ..< 88 {
		// the first square's right and bottom edges inside the second, the second's left and top edges inside the first
		lightest = min(lightest, cov(img, 90, k), cov(img, k, 90), cov(img, 60, k), cov(img, k, 60))
	}
	testing.expectf(t, lightest >= 0.95, "the overlap's inner edges are as full as the fill: %v", lightest)
	outer := cov(img, 30, 45)
	testing.expectf(t, outer > 0.3 && outer < 0.7, "an outer edge half across a pixel covers half of it: %v", outer)

	// a pentagram: one contour crossing itself, its centre wound twice (nonzero: filled)
	img = frame(&f, proc(dc: ^draw.Context) { draw.path_fill(dc, pentagram(), {1, 1, 1, 1}) })
	lightest = 1
	pts := pentagram_points()
	for i in 0 ..< 5 {
		a, b := pts[i], pts[(i + 2) % 5]
		// the middle of each line is the inner pentagon's side (0.382 to 0.618 of it): inside the fill on both sides
		for s in 0 ..= 20 {
			at := a + (b - a) * (0.40 + 0.01 * f32(s))
			lightest = min(lightest, cov(img, int(at.x), int(at.y)))
		}
	}
	testing.expectf(t, lightest >= 0.95, "the crossing lines are as full as the fill: %v", lightest)
	testing.expectf(t, cov(img, 80, 80) > 0.99, "its centre is filled: %v", cov(img, 80, 80))

	// even-odd: the centre is a hole, and its edges are soft again
	img = frame(&f, proc(dc: ^draw.Context) { draw.path_fill(dc, pentagram(), {1, 1, 1, 1}, evenodd = true) })
	testing.expectf(t, cov(img, 80, 80) < 0.01, "even-odd leaves its centre empty: %v", cov(img, 80, 80))
	soft := 0
	for s in 0 ..= 20 {
		at := pts[0] + (pts[2] - pts[0]) * (0.40 + 0.01 * f32(s))
		if v := cov(img, int(at.x), int(at.y)); v > 0.1 && v < 0.9 { soft += 1 }
	}
	testing.expectf(t, soft > 0, "the hole's edge is soft")
}

// Day-one test for Dual Kawase:
// 1. At and above DEFAULT_BLUR_SIGMA_LIMIT (8 px), Dual Kawase runs (Kawase_Down + Kawase_Up passes, no Gaussian .Blur)
//    and matches the exact full-resolution GPU Gaussian within tolerance on both layer blurs and backdrops.
// 2. Continuity across the switch radius: stepping from just below the limit (exact Gaussian) to at/above it (Dual
//    Kawase) introduces no visible jump on either layers or backdrops.
// 3. Layer cache keys include blur_sigma_limit: changing the limit across a cached blur's radius invalidates the entry.
// 4. Edge cases: tiny clamped-edge backdrop with a large radius preserves constant colour; chained blurs on an already
//    reduced image succeed without error.
@(test)
dual_kawase_matches_gaussian_and_is_continuous_across_the_switch :: proc(t: ^testing.T) {
	count_blur_passes :: proc(ops: []render.Op) -> (gauss, kawase: int) {
		for op in ops {
			if op.kind != .Pass { continue }
			if op.pass.mode == .Blur { gauss += 1 }
			if op.pass.mode == .Kawase_Down || op.pass.mode == .Kawase_Up { kawase += 1 }
		}
		return
	}
	each_config(t, proc(t: ^testing.T, f: ^Fx) {
		draw.set_layer_cache(&f.dc, 0)
		// 1. Layer blur: Dual Kawase (default limit = 8) vs exact full-res GPU Gaussian (limit = MAX_BLUR_SIGMA)
		for sigma in ([]f32{8, 10, 12, 16, 20, 24, 30}) {
			current_sigma = sigma
			render.set_blur_sigma_limit(&f.r, render.DEFAULT_BLUR_SIGMA_LIMIT)
			dk := frame(f, proc(dc: ^draw.Context) {
				fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
				draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
				draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
				draw.pop_layer(dc)
			})
			g_dk, k_dk := count_blur_passes(f.dc.ops[:])
			testing.expectf(t, g_dk == 0 && k_dk == 4, "%v %v blur(%v) at default limit: want 4 Kawase passes, got gauss=%d kawase=%d", current_space, current_format, sigma, g_dk, k_dk)
			render.set_blur_sigma_limit(&f.r, render.MAX_BLUR_SIGMA)
			ref := frame(f, proc(dc: ^draw.Context) {
				fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
				draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
				draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
				draw.pop_layer(dc)
			})
			g_ref, k_ref := count_blur_passes(f.dc.ops[:])
			testing.expectf(t, g_ref == 2 && k_ref == 0, "%v %v blur(%v) at MAX limit: want 2 Gaussian passes, got gauss=%d kawase=%d", current_space, current_format, sigma, g_ref, k_ref)
			worst, sum: f32
			for y in 0 ..< SIZE.y {
				for x in 0 ..< SIZE.x {
					d := abs(cov(dk, x, y) - cov(ref, x, y))
					worst = max(worst, d)
					sum += d
				}
			}
			mean := sum / f32(SIZE.x * SIZE.y)
			// tighter bound right at the switch radius (sigma = 8: 1.5 % in fp16, 2.0 % with 8-bit intermediate quantization), 2.8 % max / 0.5 % mean across all large radii
			switch_tol: f32 = current_format == .Half ? 0.015 : 0.020
			max_tol: f32 = sigma == render.DEFAULT_BLUR_SIGMA_LIMIT ? switch_tol : 0.028
			testing.expectf(t, worst < max_tol && mean < 0.005, "%v %v layer Dual Kawase vs Gaussian at sigma=%v: max=%.4f mean=%.5f", current_space, current_format, sigma, worst, mean)
		}
		// 2. Backdrop blur (clamped edges): Dual Kawase vs exact GPU Gaussian at switch (8) and large (16)
		for sigma in ([]f32{8, 16}) {
			current_sigma = sigma
			backdrop_scene :: proc(dc: ^draw.Context) {
				draw.rect(dc, {{0, 0}, {80, 160}}, draw.Color{1, 0, 0, 1})
				draw.rect(dc, {{80, 0}, {160, 160}}, draw.Color{0, 0, 1, 1})
				fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
				draw.backdrop(dc, {{24, 24}, {136, 136}}, {10, 10, 10, 10}, fl[:])
			}
			render.set_blur_sigma_limit(&f.r, render.DEFAULT_BLUR_SIGMA_LIMIT)
			dk := frame(f, backdrop_scene)
			g_dk, k_dk := count_blur_passes(f.dc.ops[:])
			testing.expectf(t, g_dk == 0 && k_dk == 4, "backdrop blur(%v): want 4 Kawase passes, got gauss=%d kawase=%d", sigma, g_dk, k_dk)
			render.set_blur_sigma_limit(&f.r, render.MAX_BLUR_SIGMA)
			ref := frame(f, backdrop_scene)
			worst_lvl := max_diff(dk, ref)
			sum_lvl := 0
			for i in 0 ..< len(dk) { sum_lvl += abs(int(dk[i]) - int(ref[i])) }
			mean_lvl := f32(sum_lvl) / f32(len(dk))
			// sRGB gamma amplifies tiny linear tail differences near 0 by ~12.9x, so 8-bit level bound is 8/255 (< 1/255 mean)
			testing.expectf(t, worst_lvl <= 8 && mean_lvl < 1.0, "%v %v backdrop Dual Kawase vs Gaussian at sigma=%v: max=%d/255 mean=%.3f/255", current_space, current_format, sigma, worst_lvl, mean_lvl)
		}
		// 3. Continuity across the switch radius (7.99 exact Gaussian vs 8.00 Dual Kawase, and 7.95 vs 8.05)
		render.set_blur_sigma_limit(&f.r, render.DEFAULT_BLUR_SIGMA_LIMIT)
		current_sigma = render.DEFAULT_BLUR_SIGMA_LIMIT - 0.01
		below := frame(f, proc(dc: ^draw.Context) {
			fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
			draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
			draw.pop_layer(dc)
		})
		g_b, k_b := count_blur_passes(f.dc.ops[:])
		testing.expectf(t, g_b == 2 && k_b == 0, "just below switch: exact Gaussian (got g=%d k=%d)", g_b, k_b)
		current_sigma = render.DEFAULT_BLUR_SIGMA_LIMIT
		at_switch := frame(f, proc(dc: ^draw.Context) {
			fl := [1]draw.Filter{draw.filter_blur(current_sigma)}
			draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
			draw.pop_layer(dc)
		})
		g_a, k_a := count_blur_passes(f.dc.ops[:])
		testing.expectf(t, g_a == 0 && k_a == 4, "at switch: Dual Kawase (got g=%d k=%d)", g_a, k_a)
		switch_worst, switch_sum: f32
		for y in 0 ..< SIZE.y {
			for x in 0 ..< SIZE.x {
				d := abs(cov(below, x, y) - cov(at_switch, x, y))
				switch_worst = max(switch_worst, d)
				switch_sum += d
			}
		}
		cont_tol: f32 = current_format == .Half ? 0.015 : 0.020
		testing.expectf(t, switch_worst < cont_tol && switch_sum / f32(SIZE.x * SIZE.y) < 0.002,
			"%v %v continuity across switch (7.99 vs 8.00): max=%.4f mean=%.5f", current_space, current_format, switch_worst, switch_sum / f32(SIZE.x * SIZE.y))

		// 4. Edge cases: tiny 8x8 backdrop with large blur (32) keeps uniform colour; chained blurs on reduced image succeed
		uniform := frame(f, proc(dc: ^draw.Context) {
			draw.rect(dc, {{0, 0}, {160, 160}}, draw.srgb(0.4, 0.7, 0.2))
			fl := [1]draw.Filter{draw.filter_blur(32)}
			draw.backdrop(dc, {{76, 76}, {84, 84}}, {}, fl[:])
		})
		p := px(uniform, 80, 80)
		outside := px(uniform, 10, 10)
		testing.expectf(t, abs(p[0] - outside[0]) <= 2 && abs(p[1] - outside[1]) <= 2 && abs(p[2] - outside[2]) <= 2,
			"%v %v tiny 8x8 backdrop blur(32) stays uniform: got %v want %v", current_space, current_format, p, outside)
		chained := frame(f, proc(dc: ^draw.Context) {
			fl := [2]draw.Filter{draw.filter_blur(16), draw.filter_blur(8)}
			draw.push_effects(dc, {{64, 64}, {96, 96}}, draw.Layer_Effects{alpha = 1, filters = fl[:]})
			draw.rect(dc, {{64, 64}, {96, 96}}, draw.WHITE)
			draw.pop_layer(dc)
		})
		// two blurs of sigma 16 and 8 compose to sigma = sqrt(256 + 64) = 17.89
		comp_sigma := math.sqrt(f32(16 * 16 + 8 * 8))
		ch_worst: f32
		for y in 0 ..< SIZE.y {
			for x in 0 ..< SIZE.x {
				ch_worst = max(ch_worst, abs(cov(chained, x, y) - gauss_box(f32(x) + 0.5, f32(y) + 0.5, 64, 64, 96, 96, comp_sigma)))
			}
		}
		testing.expectf(t, ch_worst < 0.035, "%v %v chained blur(16)+blur(8) within %.4f of gaussian(17.89)", current_space, current_format, ch_worst)
	})
}

// Changing blur_sigma_limit across a cached layer's blur radius invalidates the layer cache so Dual Kawase and exact
// Gaussian results are never confused.
@(test)
blur_limit_change_invalidates_layer_cache :: proc(t: ^testing.T) {
	current_space, current_format = .Linear, .Half
	f: Fx
	if !open(&f) { testing.fail_now(t, "no device (WARP, lavapipe)") }
	defer close(&f)
	scene_filters, scene_blend, scene_key, scene_shift, scene_cache = []draw.Filter{draw.filter_blur(10)}, .Normal, 1, {}, true
	defer scene_filters = nil

	render.set_blur_sigma_limit(&f.r, render.DEFAULT_BLUR_SIGMA_LIMIT)   // 10 >= 8 -> Dual Kawase
	drawn = 0
	_ = frame(&f, card)
	_ = frame(&f, card)
	_ = frame(&f, card)
	testing.expectf(t, drawn == 2, "cached after two frames (drawn %d)", drawn)
	drawn = 0
	_ = frame(&f, card)
	testing.expectf(t, drawn == 0, "hit while blur_sigma_limit holds (drawn %d)", drawn)

	// raise limit above 10: switches blur(10) to exact Gaussian -> must miss and redraw
	render.set_blur_sigma_limit(&f.r, 20)
	drawn = 0
	_ = frame(&f, card)
	testing.expectf(t, drawn == 1, "raising blur_sigma_limit invalidates the kept Dual Kawase result (drawn %d)", drawn)
	_ = frame(&f, card)
	drawn = 0
	_ = frame(&f, card)
	testing.expectf(t, drawn == 0, "kept again under new limit (drawn %d)", drawn)

	// lower limit back to 8: switches back to Dual Kawase -> must miss and redraw
	render.set_blur_sigma_limit(&f.r, render.DEFAULT_BLUR_SIGMA_LIMIT)
	drawn = 0
	_ = frame(&f, card)
	testing.expectf(t, drawn == 1, "lowering blur_sigma_limit invalidates the kept Gaussian result (drawn %d)", drawn)
}

@(private = "file")
pentagram_points :: proc() -> [5]draw.Vec2 {
	pts: [5]draw.Vec2
	for i in 0 ..< 5 {
		an := -math.PI / 2 + f32(i) * 2 * math.PI / 5
		pts[i] = {80.3 + 60 * math.cos(an), 80.3 + 60 * math.sin(an)}
	}
	return pts
}

@(private = "file")
pentagram :: proc() -> ^draw.Path {
	pts := pentagram_points()
	p := new(draw.Path, context.temp_allocator)
	p^ = draw.path_make(allocator = context.temp_allocator)
	draw.path_move_to(p, pts[0])
	for i in 1 ..< 5 { draw.path_line_to(p, pts[(i * 2) % 5]) }
	draw.path_close(p)
	return p
}
