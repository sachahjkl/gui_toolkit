// Retained drawing (draw.Picture): a replayed picture draws exactly what direct drawing draws, slots move content
// without recording, partial re-recording, culling, the memory budget (eviction) and a device loss. Offscreen renderer
// (WARP), both blend spaces.   odin test tests/retained -collection:gt=src -vet
package retained_test

import "core:testing"
import "gt:draw"
import "gt:font"
import "gt:render"

N :: 128
SIZE :: [2]int{N, N}

Fx :: struct {
	r:     render.Renderer,
	fonts: font.State,
	dc:    draw.Context,
	ui:    font.Font_Id,
	tex:   render.Texture,
}

@(private = "file")
open :: proc(f: ^Fx, space: render.Blend_Space) -> bool {
	if !render.init_offscreen(&f.r, SIZE, software = true, space = space) { return false }
	font.init(&f.fonts)
	draw.init(&f.dc, &f.r, &f.fonts)
	ok: bool
	f.ui, ok = font.load_embedded(&f.fonts, font.FALLBACK_UI_DATA)
	f.tex = make_image(&f.r)
	return ok && f.tex != 0
}

@(private = "file")
close :: proc(f: ^Fx) { draw.destroy(&f.dc); font.destroy(&f.fonts); render.destroy(&f.r) }

@(private = "file")
make_image :: proc(r: ^render.Renderer) -> render.Texture {
	t := render.create_texture_rgba(r, 16, 16)
	fill_image(r, t)
	return t
}

@(private = "file")
fill_image :: proc(r: ^render.Renderer, t: render.Texture) {
	px := make([]u8, 16 * 16 * 4, context.temp_allocator)
	for y in 0 ..< 16 {
		for x in 0 ..< 16 {
			o := (y * 16 + x) * 4
			px[o], px[o + 1], px[o + 2], px[o + 3] = u8(x * 16), u8(y * 16), 200, (x + y) % 3 == 0 ? 128 : 255
		}
	}
	render.update_texture_rgba(r, t, 0, 0, 16, 16, px)
}

// Everything a picture can hold: shapes, borders, soft shapes, text, an image, a gradient, a shadow, nested clips of
// every kind, a nested rotated transform, an alpha.
// `on_grid_text`: include small text on the pixel grid (in Slug mode, those runs use the coverage atlas while recording
// at identity, whereas direct drawing under a rotated/skewed transform draws them from Slug outlines).
@(private = "file")
scene :: proc(f: ^Fx, on_grid_text := true) {
	dc := &f.dc
	draw.rect(dc, {{4, 4}, {60, 40}}, draw.hex(0x3b5bdbff), 8)
	draw.rect(dc, {{4, 4}, {60, 40}}, draw.hex(0xf59f00ff), 8, 2)
	draw.rect(dc, {{70, 6}, {120, 30}}, draw.hex(0x00000060), 6, 0, 4)
	if on_grid_text { draw.text(dc, f.ui, 13, {8, 30}, draw.hex(0xffffffff), "Hello 123") }
	draw.image(dc, f.tex, {{70, 40}, {102, 72}}, {}, draw.WHITE, 5)
	// color glyphs (a color page: batches switch between gray and color pages) and shaped Arabic (system fallback)
	draw.text(dc, f.ui, 14, {104, 54}, draw.hex(0x000000ff), "\U0001F600")
	if on_grid_text { draw.text(dc, f.ui, 10, {103, 76}, draw.hex(0x101010ff), "\u0633\u0644\u0627\u0645") }
	draw.gradient(dc, {{4, 48}, {64, 72}}, draw.Gradient{kind = .Linear, start = {0, 0}, end = {60, 0},
		stops = {{color = draw.hex(0xff0000ff), pos = 0}, {color = draw.hex(0x0000ffff), pos = 1}}}, {6, 6, 6, 6})
	draw.box_shadow(dc, {{12, 84}, {40, 108}}, {4, 4, 4, 4}, 3, draw.hex(0x000000a0), {{10, 80}, {38, 104}}, {4, 4, 4, 4})
	draw.push_clip(dc, {{50, 80}, {124, 124}})
	draw.push_clip_rounded(dc, {{52, 82}, {122, 122}}, {12, 12, 12, 12})
	draw.push_transform(dc, draw.affine_around(draw.affine_rotate(0.064), {87, 102}))
	draw.rect(dc, {{60, 90}, {114, 114}}, draw.hex(0x2f9e44ff), 4)
	draw.push_clip_ellipse(dc, {87, 102}, {20, 10})
	draw.rect(dc, {{60, 90}, {114, 114}}, draw.hex(0xe03131ff))
	draw.pop_clip(dc)
	draw.text(dc, f.ui, 11, {64, 100}, draw.hex(0x000000ff), "turned \U0001F44D")
	draw.pop_transform(dc)
	draw.pop_clip(dc)
	draw.pop_clip(dc)
	draw.push_alpha(dc, 0.5)
	draw.push_clip_polygon(dc, {{4, 112}, {30, 124}, {44, 112}})
	draw.rect(dc, {{0, 108}, {48, 128}}, draw.hex(0x7048e8ff))
	draw.pop_clip(dc)
	draw.pop_alpha(dc)
}

Mode :: enum { Direct, Replay }

@(private = "file")
frame :: proc(f: ^Fx, pic: ^draw.Picture, mode: Mode, m: draw.Affine, alpha: f32 = 1, outer_clip := false, on_grid_text := true) -> []u8 {
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	if outer_clip { draw.push_clip_rounded(&f.dc, {{10, 10}, {118, 118}}, {20, 20, 20, 20}) }
	if alpha < 1 { draw.push_alpha(&f.dc, alpha) }
	switch mode {
	case .Direct:
		draw.push_transform(&f.dc, m)
		scene(f, on_grid_text)
		draw.pop_transform(&f.dc)
	case .Replay:
		res := draw.replay(&f.dc, pic, m)
		if res == .Stale {
			draw.picture_begin(&f.dc, pic, draw.affine_scale_factor(m))
			scene(f, on_grid_text)
			draw.picture_end(&f.dc)
			res = draw.replay(&f.dc, pic, m)
		}
	}
	if alpha < 1 { draw.pop_alpha(&f.dc) }
	if outer_clip { draw.pop_clip(&f.dc) }
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	return render.read_pixels(&f.r, context.temp_allocator)
}

@(private = "file")
diff :: proc(a, b: []u8, area := [2][2]int{{0, 0}, {N, N}}, inside := true) -> (worst, count: int) {
	for i in 0 ..< len(a) {
		x, y := (i / 4) % N, (i / 4) / N
		if (x >= area[0].x && x < area[1].x && y >= area[0].y && y < area[1].y) != inside { continue }
		d := abs(int(a[i]) - int(b[i]))
		worst = max(worst, d)
		if d > 0 { count += 1 }
	}
	return
}

@(private = "file")
record :: proc(f: ^Fx, pic: ^draw.Picture, on_grid_text := true) {
	draw.picture_begin(&f.dc, pic)
	scene(f, on_grid_text)
	draw.picture_end(&f.dc)
}

// While a picture is recorded the screen is not known: the scissor is as large as can be, not an empty rect that would cut everything.
@(test)
current_clip_is_not_empty_while_recording :: proc(t: ^testing.T) {
	f: Fx
	if !open(&f, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&f)
	pic: draw.Picture
	defer draw.picture_destroy(&pic)
	draw.begin_frame(&f.dc, {f32(N), f32(N)})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.picture_begin(&f.dc, &pic)
	draw.push_clip(&f.dc, {{10, 10}, {20, 20}})
	c := draw.current_clip(&f.dc)
	draw.pop_clip(&f.dc)
	draw.picture_end(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	testing.expectf(t, c.max.x > c.min.x && c.max.y > c.min.y, "a clip inside a recording is not empty: %v", c)
}

@(test)
replay_is_identical_to_direct_drawing :: proc(t: ^testing.T) {
	for space in render.Blend_Space {
		f: Fx
		if !open(&f, space) { testing.fail_now(t, "no software device, or no font") }
		defer close(&f)
		pic: draw.Picture
		defer draw.picture_destroy(&pic)
		// glyphs are rasterized while recording: draw once directly so both see the same atlas
		_ = frame(&f, nil, .Direct, draw.AFFINE_IDENTITY)
		record(&f, &pic)
		color_batches := 0
		for bb in pic.batch_bounds { if bb.color >= 0 { color_batches += 1 } }
		// atlas text: a gray page and a color one; Slug text has no gray page (its outlines are Slug pages)
		want_pages := f.fonts.settings.text_renderer == .Atlas ? 2 : 1
		testing.expectf(t, color_batches > 0 && len(pic.pages) >= want_pages, "the picture holds glyphs of %d atlas pages (has %d)", want_pages, len(pic.pages))
		cases := []struct { name: string, m: draw.Affine, alpha: f32, clip: bool, exact: bool }{
			{"identity", draw.AFFINE_IDENTITY, 1, false, true},
			{"integer translation", draw.affine_translate({7, -5}), 1, false, true},
			{"alpha", draw.AFFINE_IDENTITY, 0.5, false, true},
			{"inside a rounded clip", draw.affine_translate({3, 2}), 1, true, true},
			{"rotated", draw.affine_around(draw.affine_rotate(0.048), {64, 64}), 1, false, false},
			{"skewed", draw.affine_skew(0.032, 0.016), 1, false, false},
		}
		// In Slug mode, small text recorded at identity uses the coverage atlas whereas direct drawing under a rotation
		// or skew uses Slug outlines (a picture intentionally does not go stale on rotated replay; see
		// text_in_moved_slots_replays_as_drawn). Record a second picture without those two on-grid text runs so rotated
		// and skewed replays still compare shapes, images, color glyphs, clips, gradients, shadows, and nested Slug text.
		pic_off: draw.Picture
		defer draw.picture_destroy(&pic_off)
		slug := f.fonts.settings.text_renderer == .Slug
		if slug { record(&f, &pic_off, on_grid_text = false) }
		for c in cases {
			use_off := !c.exact && slug
			p := use_off ? &pic_off : &pic
			a := frame(&f, nil, .Direct, c.m, c.alpha, c.clip, on_grid_text = !use_off)
			b := frame(&f, p, .Replay, c.m, c.alpha, c.clip, on_grid_text = !use_off)
			worst, count := diff(a, b)
			if c.exact {
				// (the scene's rotated group, clipped to {50, 80}..{124, 124}, composes its matrix on the GPU in a replay and
				// on the CPU when drawn: an edge pixel there may round by 1, as on WARP. Everything else is exact)
				turned := [2][2]int{{50 + int(c.m.e), 80 + int(c.m.f)}, {124 + int(c.m.e), 124 + int(c.m.f)}}
				worst, count = diff(a, b, turned)
				outside, _ := diff(a, b, turned, inside = false)
				testing.expectf(t, worst <= 1 && outside == 0, "%v, %s: replay differs from direct drawing (%d bytes, worst %d, %d outside the turned group)", space, c.name, count, worst, outside)
			} else {
				// the same pixels up to the order of floating point operations (composed matrices)
				testing.expectf(t, worst <= 2 && count < len(a) / 100, "%v, %s: replay differs (%d bytes, worst %d)", space, c.name, count, worst)
			}
		}
		testing.expect(t, len(f.dc.replays) == 1 && len(f.dc.insts) == 0, "a replay draws no immediate instance")
	}
}

@(test)
text_scale_makes_a_picture_stale :: proc(t: ^testing.T) {
	f: Fx
	if !open(&f, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&f)
	pic: draw.Picture
	defer draw.picture_destroy(&pic)
	record(&f, &pic)
	testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.affine_scale({1.05, 1.05})), "within the raster tolerance: the same glyphs")
	testing.expect(t, draw.picture_stale(&f.dc, &pic, draw.affine_scale({2, 2})), "at twice the size text is rasterized again")
	// recorded for scale 2: drawn there without going stale, sharp
	draw.picture_begin(&f.dc, &pic, 2)
	scene(&f)
	draw.picture_end(&f.dc)
	testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.affine_scale({2, 2})))
	// new text rendering settings make it stale
	st := f.fonts.settings
	st.subpixel_steps = st.subpixel_steps == 4 ? 2 : 4
	font.set_settings(&f.fonts, st)
	testing.expect(t, draw.picture_stale(&f.dc, &pic, draw.affine_scale({2, 2})), "after a change of the rendering settings")
	draw.picture_begin(&f.dc, &pic, 2)
	scene(&f)
	draw.picture_end(&f.dc)
	testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.affine_scale({2, 2})), "recorded with the new settings")
	// clearing the atlas makes it stale
	font.clear_atlas(&f.fonts)
	testing.expect(t, draw.picture_stale(&f.dc, &pic, draw.affine_scale({2, 2})), "after the atlas was cleared")
}

// Tiny atlas pages: reusing a page makes the pictures with glyphs on it stale, and only them; a picture drawn in the
// current frame keeps its page (never reused under it); a picture still valid replays what direct drawing draws.
@(test)
page_reuse_makes_only_its_pictures_stale :: proc(t: ^testing.T) {
	f := new(Fx)
	defer free(f)
	if !render.init_offscreen(&f.r, SIZE, software = true) { testing.fail_now(t, "no software device") }
	st := font.DEFAULT_SETTINGS
	st.page_size, st.max_gray_pages = 256, 2
	// Without a system bitmap rasterizer (Linux), Gray atlas pages are populated by the Slug coverage atlas (<= SLUG_ATLAS_MAX_PPEM).
	st.text_renderer = font.SYSTEM_RASTERIZER ? .Atlas : .Slug
	font.init(&f.fonts, st)
	draw.init(&f.dc, &f.r, &f.fonts)
	defer close(f)
	ok: bool
	f.ui, ok = font.load_embedded(&f.fonts, font.FALLBACK_UI_DATA)
	if !ok { testing.fail_now(t, "no font") }
	gray_pages :: proc(f: ^Fx) -> int {
		n := 0
		for i in 0 ..< font.atlas_page_count(&f.fonts) { if k, _, _ := font.atlas_page_info(&f.fonts, i); k == .Gray { n += 1 } }
		return n
	}
	a, b: draw.Picture
	defer { draw.picture_destroy(&a); draw.picture_destroy(&b) }
	ALPHABET :: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
	fill_text :: proc(f: ^Fx, sz: f32) {
		alpha := ALPHABET
		// Wrap chunks inside the N x N frame so slug_atlas viewport culling does not skip the tail of ALPHABET.
		for off, row := 0, 0; off < len(alpha); off, row = off + 8, row + 1 {
			end := min(off + 8, len(alpha))
			draw.text(&f.dc, f.ui, sz, {2, f32(16 + (row % 5) * 22)}, draw.hex(0x000000ff), alpha[off:end])
		}
	}
	draw_b :: proc(f: ^Fx) { draw.text(&f.dc, f.ui, font.SYSTEM_RASTERIZER ? 120 : font.SLUG_ATLAS_MAX_PPEM, {0, 100}, draw.hex(0x000000ff), "Wg") }
	direct_b :: proc(f: ^Fx) -> []u8 {
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw_b(f)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		return render.read_pixels(&f.r, context.temp_allocator)
	}
	// Record inside a frame so slug_atlas_budget is initialized (begin_frame resets the per-frame budget).
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.picture_begin(&f.dc, &a)
	draw.text(&f.dc, f.ui, 12, {4, 20}, draw.hex(0x000000ff), "Hello")
	draw.picture_end(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	// fill the first page until a second one is made
	size: f32 = 20
	step: f32 = font.SYSTEM_RASTERIZER ? 1 : 0.5
	limit: f32 = font.SYSTEM_RASTERIZER ? 200 : font.SLUG_ATLAS_MAX_PPEM
	for gray_pages(f) < 2 && size <= limit {
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		fill_text(f, size)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		size += step
	}
	testing.expect(t, gray_pages(f) == 2, "a second gray page")
	// b: glyphs too tall for what is left of the first page (fresh frame for a fresh slug_atlas_budget)
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.picture_begin(&f.dc, &b)
	draw_b(f)
	draw.picture_end(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	testing.expect(t, len(a.pages) > 0 && len(b.pages) > 0, "a and b hold gray atlas pages")
	for ra in a.pages { for rb in b.pages { testing.expect(t, ra.page != rb.page, "a and b on different pages") } }
	// b is drawn every frame while other text fills the atlas: the page of a goes
	evictions := font.atlas_evictions(&f.fonts)
	evict_limit: f32 = font.SYSTEM_RASTERIZER ? 400 : font.SLUG_ATLAS_MAX_PPEM
	for font.atlas_evictions(&f.fonts) == evictions && size <= evict_limit {
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		testing.expect(t, draw.replay(&f.dc, &b, draw.AFFINE_IDENTITY) == .Drawn, "b drawn")
		fill_text(f, size)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		size += step
	}
	testing.expect(t, font.atlas_evictions(&f.fonts) > evictions, "a page was reused")
	testing.expect(t, draw.picture_stale(&f.dc, &a, draw.AFFINE_IDENTITY), "its page was reused: a is stale")
	testing.expect(t, !draw.picture_stale(&f.dc, &b, draw.AFFINE_IDENTITY), "b kept its page")
	direct := direct_b(f)
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	res := draw.replay(&f.dc, &b, draw.AFFINE_IDENTITY)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	replayed := render.read_pixels(&f.r, context.temp_allocator)
	worst, count := diff(direct, replayed)
	testing.expectf(t, res == .Drawn && worst == 0, "b replays what direct drawing draws (%d bytes, worst %d)", count, worst)
}

// A picture of cards whose rotations are slots: changing a slot moves the card with no recording.
@(test)
slots_move_content_without_recording :: proc(t: ^testing.T) {
	for space in render.Blend_Space {
		f: Fx
		if !open(&f, space) { testing.fail_now(t, "no software device, or no font") }
		defer close(&f)
		Cards :: struct { f: ^Fx, angle: [4]f32 }
		cards :: proc(c: ^Cards, slots: ^[4]u32) {
			dc := &c.f.dc
			for i in 0 ..< 4 {
				center := draw.Vec2{32 + f32(i % 2) * 64, 32 + f32(i / 2) * 64}
				draw.push_transform(dc, draw.affine_around(draw.affine_rotate(c.angle[i]), center))
				if slots != nil { slots[i] = draw.current_slot(dc) }
				draw.rect(dc, {center - {22, 14}, center + {22, 14}}, draw.hex(0x1971c2ff), 6)
				draw.box_shadow(dc, {center - {22, 14}, center + {22, 14}}, {6, 6, 6, 6}, 2, draw.hex(0x00000080), {center - {22, 14}, center + {22, 14}}, {6, 6, 6, 6})
				draw.text(dc, c.f.ui, 12, center - {14, -4}, draw.hex(0xffffffff), "card")
				draw.pop_transform(dc)
			}
		}
		state := Cards{f = &f, angle = {0.016, 0.032, 0.048, 0.064}}
		pic: draw.Picture
		defer draw.picture_destroy(&pic)
		slots: [4]u32
		draw.picture_begin(&f.dc, &pic)
		cards(&state, &slots)
		draw.picture_end(&f.dc)
		version := pic.version
		for step in 0 ..< 3 {
			for i in 0 ..< 4 { state.angle[i] += 0.059 * f32(step + i) }
			for i in 0 ..< 4 {
				center := draw.Vec2{32 + f32(i % 2) * 64, 32 + f32(i / 2) * 64}
				draw.picture_set_slot(&pic, slots[i], draw.affine_around(draw.affine_rotate(state.angle[i]), center))
			}
			draw.begin_frame(&f.dc, {N, N})
			render.frame_begin(&f.r, {1, 1, 1, 1})
			cards(&state, nil)
			draw.end_frame(&f.dc)
			render.frame_end(&f.r)
			direct := render.read_pixels(&f.r, context.temp_allocator)
			draw.begin_frame(&f.dc, {N, N})
			render.frame_begin(&f.r, {1, 1, 1, 1})
			res := draw.replay(&f.dc, &pic, draw.AFFINE_IDENTITY)
			draw.end_frame(&f.dc)
			render.frame_end(&f.r)
			replayed := render.read_pixels(&f.r, context.temp_allocator)
			worst, count := diff(direct, replayed)
			testing.expectf(t, res == .Drawn && worst <= 2 && count < len(direct) / 200, "%v, step %d: moved slots draw what direct drawing does (%d bytes, worst %d)", space, step, count, worst)
		}
		testing.expect(t, pic.version == version, "no recording")
	}
}

// A page as a program's compositor records it: small text on the page and in slots that only move it (a column, a scrolled
// box), over a large rounded card (drawn in strips) and opaque shapes that overlap; replayed on the frame, in a filtered
// group and under a mask (offscreen layers, composited). Small text on the pixel grid draws from the coverage atlas: in a
// slot that moves it too, or the replay differs from direct drawing by a fraction of a pixel. As the slots move by whole
// pixels nothing is recorded; a slot turned, then moved back, makes the picture stale each time.
@(test)
text_in_moved_slots_replays_as_drawn :: proc(t: ^testing.T) {
	for space in render.Blend_Space {
		f: Fx
		if !open(&f, space) { testing.fail_now(t, "no software device, or no font") }
		defer close(&f)
		Page :: struct { f: ^Fx, at: [3]draw.Affine }
		page :: proc(p: ^Page, slots: ^[3]u32) {
			dc := &p.f.dc
			draw.rect(dc, {{0, 0}, {N, N}}, draw.hex(0xf4f6fbff))
			draw.rect(dc, {{6, 6}, {122, 96}}, draw.hex(0x4dabf7ff), 12)
			draw.rect(dc, {{20, 60}, {70, 124}}, draw.hex(0xffd43bff))
			draw.rect(dc, {{50, 80}, {112, 126}}, draw.hex(0x2f9e44ff))
			draw.text(dc, p.f.ui, 13, {8.3, 20.2}, draw.hex(0x1d2433ff), "Plain words")
			for i in 0 ..< 3 {
				draw.push_transform(dc, p.at[i])
				if slots != nil { slots[i] = draw.current_slot(dc) }
				draw.text(dc, p.f.ui, 11 + f32(i), {2.6, 12.2}, draw.hex(0x1d2433ff), "moved words")
				draw.pop_transform(dc)
			}
		}
		Group :: enum { None, Filtered, Masked }
		shot :: proc(f: ^Fx, p: ^Page, pic: ^draw.Picture, m: draw.Affine, group := Group.None) -> (img: []u8, res: draw.Replay_Result) {
			dc := &f.dc
			draw.begin_frame(dc, {N, N})
			render.frame_begin(&f.r, {1, 1, 1, 1})
			all := draw.Rect{{0, 0}, {N, N}}
			switch group {
			case .None:
			case .Filtered: draw.push_effects(dc, all, draw.Layer_Effects{alpha = 0.9, filters = []draw.Filter{draw.filter_drop_shadow({2, 3}, 2, draw.hex(0x00000080))}})
			case .Masked: draw.push_mask(dc, all)
			}
			if pic == nil {
				draw.push_transform(dc, m)
				page(p, nil)
				draw.pop_transform(dc)
			} else {
				res = draw.replay(dc, pic, m)
			}
			switch group {
			case .None:
			case .Filtered: draw.pop_layer(dc)
			case .Masked:
				draw.mask_layer(dc, .Alpha, .Add)
				draw.rect(dc, {{8, 8}, {120, 120}}, draw.hex(0x000000ff), 30)
				draw.pop_mask(dc)
			}
			draw.end_frame(dc)
			render.frame_end(&f.r)
			return render.read_pixels(&f.r, context.temp_allocator), res
		}
		p := Page{f = &f, at = {draw.affine_translate({10.4, 30}), draw.affine_translate({40, 56.7}), draw.affine_translate({3, 100})}}
		pic: draw.Picture
		defer draw.picture_destroy(&pic)
		slots: [3]u32
		record :: proc(p: ^Page, pic: ^draw.Picture, slots: ^[3]u32) {
			draw.picture_begin(&p.f.dc, pic)
			page(p, slots)
			draw.picture_end(&p.f.dc)
		}
		_, _ = shot(&f, &p, nil, draw.AFFINE_IDENTITY)   // (the glyphs cached, as a program's earlier frames leave them)
		record(&p, &pic, &slots)
		same :: proc(t: ^testing.T, f: ^Fx, p: ^Page, pic: ^draw.Picture, m: draw.Affine, what: string, space: render.Blend_Space, loc := #caller_location) -> (res: draw.Replay_Result) {
			for group in Group {
				a, _ := shot(f, p, nil, m, group)
				b: []u8
				b, res = shot(f, p, pic, m, group)
				worst, count := diff(a, b)
				// (1: a large rounded card is drawn in strips directly, whole in a picture)
				testing.expectf(t, res != .Drawn || worst <= 1, "%v, %s, %v: the replay differs from direct drawing (%d bytes, worst %d)", space, what, group, count, worst, loc = loc)
				if res != .Drawn { return }
			}
			return
		}
		testing.expect(t, same(t, &f, &p, &pic, draw.AFFINE_IDENTITY, "recorded", space) == .Drawn)
		testing.expect(t, same(t, &f, &p, &pic, draw.affine_translate({7, -5}), "replayed elsewhere", space) == .Drawn)
		version := pic.version
		// the slots move by whole pixels: a scrolled box, a column
		p.at[0], p.at[1] = draw.affine_translate({12.4, 27}), draw.affine_translate({36, 61.7})
		draw.picture_set_slot(&pic, slots[0], p.at[0])
		draw.picture_set_slot(&pic, slots[1], p.at[1])
		testing.expect(t, same(t, &f, &p, &pic, draw.AFFINE_IDENTITY, "slots moved", space) == .Drawn)
		testing.expectf(t, pic.version == version, "%v: moving a slot records nothing", space)
		// a slot turned: its text leaves the grid, and is drawn from its outline as direct drawing draws it
		p.at[2] = draw.affine_around(draw.affine_rotate(0.05), {40, 106})
		draw.picture_set_slot(&pic, slots[2], p.at[2])
		// (only Slug text takes another path off the grid: bitmap text (Windows' default) is the same bitmap there)
		slug := f.fonts.settings.text_renderer == .Slug
		testing.expectf(t, draw.picture_stale(&f.dc, &pic, draw.AFFINE_IDENTITY) == slug, "%v: a slot whose Slug text leaves the grid makes the picture stale", space)
		record(&p, &pic, &slots)
		a, _ := shot(&f, &p, nil, draw.AFFINE_IDENTITY)
		b, res := shot(&f, &p, &pic, draw.AFFINE_IDENTITY)
		worst, count := diff(a, b)
		testing.expectf(t, res == .Drawn && worst <= 2 && count < len(a) / 200, "%v, turned: the replay differs (%d bytes, worst %d)", space, count, worst)
		version = pic.version
		p.at[2] = draw.affine_around(draw.affine_rotate(0.09), {40, 106})
		draw.picture_set_slot(&pic, slots[2], p.at[2])
		testing.expectf(t, !draw.picture_stale(&f.dc, &pic, draw.AFFINE_IDENTITY), "%v: turned further, the picture holds", space)
		// back on the grid: recorded again, its text from the atlas again
		p.at[2] = draw.affine_translate({5, 98})
		draw.picture_set_slot(&pic, slots[2], p.at[2])
		testing.expectf(t, draw.picture_stale(&f.dc, &pic, draw.AFFINE_IDENTITY) == slug, "%v: a slot whose Slug text comes back to the grid makes the picture stale", space)
		record(&p, &pic, &slots)
		testing.expect(t, same(t, &f, &p, &pic, draw.AFFINE_IDENTITY, "back on the grid", space) == .Drawn)
		// a replay off the grid: the recording's guess cannot hold, the picture is not recorded at every frame
		testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.affine_around(draw.affine_rotate(0.02), {64, 64})), "under a turned replay the picture holds")
	}
}

// Two pictures in z order with direct drawing between them; one of them recorded again: only it uploads.
@(test)
order_and_partial_recording :: proc(t: ^testing.T) {
	f: Fx
	if !open(&f, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&f)
	a, b: draw.Picture
	defer { draw.picture_destroy(&a); draw.picture_destroy(&b) }
	draw.picture_begin(&f.dc, &a)
	draw.rect(&f.dc, {{10, 10}, {70, 70}}, draw.hex(0xff0000ff))
	draw.picture_end(&f.dc)
	record_b :: proc(f: ^Fx, b: ^draw.Picture, color: u32) {
		draw.picture_begin(&f.dc, b)
		draw.rect(&f.dc, {{50, 50}, {110, 110}}, draw.hex(color))
		draw.picture_end(&f.dc)
	}
	record_b(&f, &b, 0x0000ffff)
	shoot :: proc(f: ^Fx, a, b: ^draw.Picture) -> []u8 {
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw.replay(&f.dc, a, draw.AFFINE_IDENTITY)
		draw.rect(&f.dc, {{30, 30}, {90, 90}}, draw.hex(0x00ff00ff))   // direct, between the two
		draw.replay(&f.dc, b, draw.AFFINE_IDENTITY)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		return render.read_pixels(&f.r, context.temp_allocator)
	}
	img := shoot(&f, &a, &b)
	p := proc(img: []u8, x, y: int) -> [3]u8 { o := (y * N + x) * 4; return {img[o], img[o + 1], img[o + 2]} }
	testing.expect(t, p(img, 20, 20) == {255, 0, 0}, "a")
	testing.expect(t, p(img, 40, 40) == {0, 255, 0}, "direct over a")
	testing.expect(t, p(img, 60, 60) == {0, 0, 255}, "b over the direct rect")
	ua := a.uploaded
	record_b(&f, &b, 0xffff00ff)
	img = shoot(&f, &a, &b)
	testing.expect(t, p(img, 60, 60) == {255, 255, 0}, "b recorded again")
	testing.expect(t, a.uploaded == ua && b.uploaded == b.version, "only b uploaded again")
	// culled: outside the frame, nothing uploaded
	c: draw.Picture
	defer draw.picture_destroy(&c)
	draw.picture_begin(&f.dc, &c)
	draw.rect(&f.dc, {{0, 0}, {10, 10}}, draw.hex(0xff0000ff))
	draw.picture_end(&f.dc)
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	res := draw.replay(&f.dc, &c, draw.affine_translate({500, 0}))
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	testing.expect(t, res == .Culled && !c.resident, "culled pictures do not upload")
}

@(test)
budget_evicts_unused_pictures :: proc(t: ^testing.T) {
	f: Fx
	if !open(&f, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&f)
	pics: [4]draw.Picture
	defer for &p in pics { draw.picture_destroy(&p) }
	for &p, i in pics {
		draw.picture_begin(&f.dc, &p)
		for k in 0 ..< 200 { draw.rect(&f.dc, {{f32(k % 20) * 6, f32(k / 20) * 6}, {f32(k % 20) * 6 + 5, f32(k / 20) * 6 + 5}}, draw.hsv(f32(i) / 4, 0.8, 0.9)) }
		draw.picture_end(&f.dc)
	}
	one := 200 * size_of(render.Rect_Inst)
	draw.set_retained_budget(&f.dc, one * 2 + one / 2)   // two pictures fit
	shots: [4][]u8
	for i in 0 ..< 4 {
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw.replay(&f.dc, &pics[i], draw.AFFINE_IDENTITY)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		shots[i] = render.read_pixels(&f.r, context.temp_allocator)
	}
	resident := 0
	for p in pics { if p.resident { resident += 1 } }
	testing.expectf(t, resident <= 2, "over the budget the least recently drawn are evicted (%d resident)", resident)
	testing.expect(t, !pics[0].resident && pics[3].resident)
	// an evicted picture uploads again from its recording: same pixels
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.replay(&f.dc, &pics[0], draw.AFFINE_IDENTITY)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	again := render.read_pixels(&f.r, context.temp_allocator)
	worst, _ := diff(again, shots[0])
	testing.expect(t, worst == 0 && pics[0].resident, "evicted then drawn again: identical")
}

// Pictures replayed in this frame of `f`, in order; the frame's pixels.
@(private = "file")
shot_replays :: proc(f: ^Fx, pics: ..^draw.Picture) -> []u8 {
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	for p in pics { draw.replay(&f.dc, p, draw.AFFINE_IDENTITY) }
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	return render.read_pixels(&f.r, context.temp_allocator)
}

@(private = "file")
record_square :: proc(f: ^Fx, pic: ^draw.Picture, r: draw.Rect, color: u32) {
	draw.picture_begin(&f.dc, pic)
	draw.rect(&f.dc, r, draw.hex(color))
	draw.picture_end(&f.dc)
}

@(private = "file")
rgb_at :: proc(img: []u8, x, y: int) -> [3]u8 { o := (y * N + x) * 4; return {img[o], img[o + 1], img[o + 2]} }

// A picture moved to another window replays in another context and renderer, whose heap generation is the first's: it
// uploads there, and does not draw what that renderer holds at the offsets it had in the first.
@(test)
a_picture_replays_in_another_context :: proc(t: ^testing.T) {
	a, b: Fx
	if !open(&a, .Srgb) || !open(&b, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer { close(&a); close(&b) }
	pic, other: draw.Picture
	defer { draw.picture_destroy(&pic); draw.picture_destroy(&other) }
	record_square(&a, &pic, {{10, 10}, {60, 60}}, 0x0000ffff)
	record_square(&b, &other, {{10, 10}, {60, 60}}, 0xff0000ff)
	testing.expect_value(t, rgb_at(shot_replays(&a, &pic), 30, 30), [3]u8{0, 0, 255})
	testing.expect(t, pic.owner == &a.dc && len(a.dc.pictures) == 1, "held by the first context")
	testing.expect_value(t, a.r.heap_generation, b.r.heap_generation)   // (what made the second read it as resident)
	// (the second renderer's ranges at the offsets the picture had in the first: another picture's)
	testing.expect_value(t, rgb_at(shot_replays(&b, &other), 30, 30), [3]u8{255, 0, 0})
	testing.expect_value(t, rgb_at(shot_replays(&b, &pic), 30, 30), [3]u8{0, 0, 255})
	testing.expect(t, pic.owner == &b.dc && len(a.dc.pictures) == 0, "its ranges went back to the first context")
	testing.expect_value(t, rgb_at(shot_replays(&a, &pic), 30, 30), [3]u8{0, 0, 255})   // (and back)
}

// A context destroyed lets go of its pictures: they keep their recording, upload where they are replayed next, and are
// destroyed after it without touching it.
@(test)
a_destroyed_context_lets_go_of_its_pictures :: proc(t: ^testing.T) {
	a, b: Fx
	if !open(&a, .Srgb) || !open(&b, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&b)
	pic, other: draw.Picture
	defer { draw.picture_destroy(&pic); draw.picture_destroy(&other) }
	record_square(&a, &pic, {{10, 10}, {60, 60}}, 0x0000ffff)
	record_square(&b, &other, {{10, 10}, {60, 60}}, 0xff0000ff)
	testing.expect_value(t, rgb_at(shot_replays(&a, &pic), 30, 30), [3]u8{0, 0, 255})
	close(&a)
	testing.expect(t, !pic.resident && pic.owner == nil, "not resident, no owner")
	testing.expect_value(t, rgb_at(shot_replays(&b, &other), 30, 30), [3]u8{255, 0, 0})
	testing.expect_value(t, rgb_at(shot_replays(&b, &pic), 30, 30), [3]u8{0, 0, 255})
	testing.expect(t, pic.owner == &b.dc, "held by the context it was replayed in")
}

@(test)
device_loss_recovers :: proc(t: ^testing.T) {
	for space in render.Blend_Space {
		f: Fx
		if !open(&f, space) { testing.fail_now(t, "no software device, or no font") }
		defer close(&f)
		pic: draw.Picture
		defer draw.picture_destroy(&pic)
		_ = frame(&f, nil, .Direct, draw.AFFINE_IDENTITY)
		record(&f, &pic)
		before := frame(&f, &pic, .Replay, draw.AFFINE_IDENTITY)
		gen := f.r.device_generation
		render.simulate_device_loss(&f.r)
		// the next frame recreates the device; texture contents are gone: the owner uploads its image again, the
		// atlas pages upload again from the CPU copy (the picture's glyphs are where they were: not stale)
		draw.begin_frame(&f.dc, {N, N})
		testing.expect(t, !render.device_lost(&f.r) && f.r.device_generation == gen + 1, "recovered at the start of the frame")
		testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.AFFINE_IDENTITY), "the atlas pages come back: the picture is not stale")
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		fill_image(&f.r, f.tex)   // same handle, contents uploaded again
		version := pic.version
		after := frame(&f, &pic, .Replay, draw.AFFINE_IDENTITY)
		worst, count := diff(before, after)
		testing.expectf(t, worst == 0, "%v: after the device loss the same pixels (%d bytes, worst %d)", space, count, worst)
		testing.expect(t, pic.version == version, "replayed without recording")
	}
}

// Recording at raster_scale in [0.9, 1.1] != 1 (e.g. 1.05) must not cause an infinite stale loop on unit replay;
// .Atlas glyphs inside a translated slot must snap with the slot offset like .Hit; LCD pictures must go stale on rotation.
@(test)
slot_text_atlas_raster_scale_offset_and_lcd_rotation :: proc(t: ^testing.T) {
	f: Fx
	if !open(&f, .Srgb) { testing.fail_now(t, "no software device, or no font") }
	defer close(&f)

	// 1. raster_scale = 1.05 must not go stale on unit/translated replay.
	pic: draw.Picture
	defer draw.picture_destroy(&pic)
	draw.picture_begin(&f.dc, &pic, 1.05)
	draw.push_transform(&f.dc, draw.affine_translate({10, 20}))
	draw.text(&f.dc, f.ui, 13, {4, 18}, draw.hex(0xffffffff), "Hello 105")
	draw.pop_transform(&f.dc)
	draw.picture_end(&f.dc)
	testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.AFFINE_IDENTITY), "raster_scale 1.05 not stale on identity replay")
	testing.expect(t, !draw.picture_stale(&f.dc, &pic, draw.affine_translate({5, 7})), "raster_scale 1.05 not stale on translated replay")

	// 2. .Atlas glyph (color emoji) in a translated slot with fractional offset must snap consistently with direct drawing.
	pic_atlas: draw.Picture
	defer draw.picture_destroy(&pic_atlas)
	draw_emoji :: proc(f: ^Fx) {
		draw.push_transform(&f.dc, draw.affine_translate({10.4, 20.4}))
		draw.text(&f.dc, f.ui, 14, {0.3, 14.3}, draw.hex(0xffffffff), "\U0001F600")
		draw.pop_transform(&f.dc)
	}
	// Warm up direct drawing first so atlas page exists, then record and compare pixels.
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw_emoji(&f)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	direct := render.read_pixels(&f.r, context.temp_allocator)

	draw.picture_begin(&f.dc, &pic_atlas)
	draw_emoji(&f)
	draw.picture_end(&f.dc)
	draw.begin_frame(&f.dc, {N, N})
	render.frame_begin(&f.r, {1, 1, 1, 1})
	res := draw.replay(&f.dc, &pic_atlas, draw.AFFINE_IDENTITY)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	replayed := render.read_pixels(&f.r, context.temp_allocator)
	worst, count := diff(direct, replayed)
	testing.expectf(t, res == .Drawn && worst == 0, ".Atlas slot offset matches direct drawing (%d bytes, worst %d)", count, worst)

	// 3. Picture recorded with LCD subpixel text replays cleanly under rotation with averaged grayscale (no sideways RGB stripes).
	if render.text_subpixel_supported(&f.r, f.fonts.settings.text_renderer == .Slug) {
		st := f.fonts.settings
		st.subpixel_text = .Rgb
		font.set_settings(&f.fonts, st)
		pic_lcd: draw.Picture
		defer draw.picture_destroy(&pic_lcd)
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		draw.picture_begin(&f.dc, &pic_lcd)
		draw.push_transform(&f.dc, draw.affine_translate({8, 12}))
		draw.text(&f.dc, f.ui, 13, {4, 18}, draw.hex(0x000000ff), "LCD text")
		draw.pop_transform(&f.dc)
		draw.picture_end(&f.dc)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		rot := draw.affine_around(draw.affine_rotate(0.25), {64, 64})
		testing.expect(t, !draw.picture_stale(&f.dc, &pic_lcd, draw.AFFINE_IDENTITY), "LCD picture valid on identity replay")
		draw.begin_frame(&f.dc, {N, N})
		render.frame_begin(&f.r, {1, 1, 1, 1})
		rres := draw.replay(&f.dc, &pic_lcd, rot)
		draw.end_frame(&f.dc)
		render.frame_end(&f.r)
		pxs := render.read_pixels(&f.r, context.temp_allocator)
		tinted, ink_px := 0, 0
		for i := 0; i + 3 < len(pxs); i += 4 {
			if pxs[i] != pxs[i + 1] || pxs[i + 1] != pxs[i + 2] { tinted += 1 }
			if pxs[i] < 240 { ink_px += 1 }
		}
		testing.expect(t, rres == .Drawn, "rotated LCD picture draws without going stale")
		testing.expect_value(t, tinted, 0)
		testing.expect(t, ink_px > 20, "rotated LCD picture draws visible grayscale ink")
	}
}
