package font

import "base:runtime"
import "core:math"
import "core:sync"

// Small static text coverage cache for the Slug renderer: screen-aligned unscaled glyphs at or under
// SLUG_ATLAS_MAX_PPEM are rasterized from their Slug curve and band data into the font atlas Gray R8 pages
// (1 byte/pixel grayscale, or 3 consecutive bytes/pixel for FLAG_LCD colour stripes) using the exact SlugRender
// formula, then drawn as KIND_GLYPH quads in the main rect pipeline with zero per-pixel Bezier evaluation and zero
// pipeline splits. Large, zoomed, rotated, skewed, or animated-scale text stays KIND_SLUG.
//
// Each frame of a draw context gets a bounded sample budget (SLUG_ATLAS_FRAME_BUDGET). Cache hits read under the
// shared atlas lock with zero rasterization. Once misses exhaust the frame budget (cold start or right after an
// atlas eviction), remaining glyphs in that frame fall back to KIND_SLUG immediately with no missing glyphs and no
// frame stall; subsequent frames fill the rest.

// Largest screen size (pixels per em) cached in the coverage atlas in Slug mode (covers 13-24 logical px at 2x HiDPI).
SLUG_ATLAS_MAX_PPEM :: 48
// Coverage sample budget per frame on cache misses before falling back to Slug for the rest of the frame.
SLUG_ATLAS_FRAME_BUDGET :: 65536

// Stem darkening ramp matching src/draw/slug.odin (full at or under 12 ppem, none at or over 36 ppem).
@(private) SLUG_ATLAS_DARKEN_FULL_PPEM :: 12
@(private) SLUG_ATLAS_DARKEN_NONE_PPEM :: 36
// Safety margin around the glyph bbox for the 1 px filter box (0.5 px) and LCD stripe offset (1/3 px).
@(private) SLUG_ATLAS_FILTER_PAD_PX :: 0.5
@(private) SLUG_ATLAS_LCD_PAD_PX :: 0.34

Slug_Atlas_Kind :: enum u8 {
	Hit,      // coverage bitmap ready in Gray atlas page (img)
	Blank,    // glyph has no ink (space or empty bitmap)
	Atlas,    // not a Slug curve glyph (color glyph / emoji / unsupported outline): use regular atlas path
	Fallback, // frame budget exhausted or atlas page full: draw with Slug this frame (slug)
}

Slug_Atlas_Item :: struct {
	kind: Slug_Atlas_Kind,
	img:  Glyph_Image,
	slug: Slug_Glyph,
}

Slug_Atlas_Stats :: struct {
	cached:       int,
	built:        int,
	hits:         int,
	misses:       int,
	budget_skips: int,
}

@(private)
Slug_Atlas :: struct {
	glyphs:       map[u64]Glyph_Image, // cached bitmaps in Atlas.pages (.Gray); page == -1 marks Blank
	gen:          u64,                 // Atlas.settings_generation when glyphs was valid
	built:        int,                 // bitmaps rasterized since start (under exclusive lock)
	hits:         int,                 // cache hits (atomic: updated under shared lock)
	misses:       int,                 // cache misses (under exclusive lock)
	budget_skips: int,                 // misses deferred to Slug when frame budget ran out (atomic)
}

@(private)
slug_atlas_init :: proc(sa: ^Slug_Atlas) {
	context.allocator = runtime.heap_allocator()
	sa.glyphs = make(map[u64]Glyph_Image)
}

@(private)
slug_atlas_destroy :: proc(sa: ^Slug_Atlas) {
	context.allocator = runtime.heap_allocator()
	delete(sa.glyphs)
	sa^ = {}
}

@(private)
slug_atlas_clear :: proc(sa: ^Slug_Atlas) {
	clear(&sa.glyphs)
}

@(private)
slug_atlas_forget_face :: proc(sa: ^Slug_Atlas, slot: u64) {
	for k in sa.glyphs {
		if k >> GLYPH_KEY_SLOT_SHIFT == slot { delete_key(&sa.glyphs, k) }
	}
}

@(private)
slug_atlas_evict_page :: proc(sa: ^Slug_Atlas, victim: int) {
	for k, g in sa.glyphs {
		if int(g.page) == victim { delete_key(&sa.glyphs, k) }
	}
}

// Diagnostics of the small-text Slug coverage cache.
slug_atlas_stats :: proc(s: ^State) -> (r: Slug_Atlas_Stats) {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	if a.slug_atlas.gen == a.settings_generation {
		for _, g in a.slug_atlas.glyphs {
			if g.page >= 0 { r.cached += 1 }
		}
	}
	r.built = a.slug_atlas.built
	r.hits = sync.atomic_load(&a.slug_atlas.hits)
	r.misses = a.slug_atlas.misses
	r.budget_skips = sync.atomic_load(&a.slug_atlas.budget_skips)
	return
}

// Looks up (and within budget, rasterizes) a run of small screen-aligned Slug glyphs into the Gray coverage atlas.
// pens receives the integer screen pen x for each glyph (parallel to glyphs and out). skip (optional, same
// length as glyphs) marks glyphs already outside the clip so they do not spend rasterization budget.
slug_atlas_glyphs :: proc(
	s: ^State,
	glyphs: []Glyph_Pos,
	size: f32,
	pos_x: f32,
	lcd: bool,
	pens: []f32,
	out: []Slug_Atlas_Item,
	budget: ^int,
	skip: []bool = nil,
) {
	n := len(glyphs)
	if n == 0 { return }
	a := &s.atlas
	subs := make([]u8, n, context.temp_allocator)
	keys := make([]u64, n, context.temp_allocator)
	found := make([]bool, n, context.temp_allocator)
	lcd_bit := lcd ? GLYPH_KEY_LCD : 0

	for g, i in glyphs {
		if skip != nil && skip[i] { found[i] = true; out[i] = {kind = .Blank}; continue }
		ix, sub := subpixel(s, pos_x + g.x)
		pens[i] = ix
		subs[i] = u8(sub)
		if face_ptr(s, g.face) == nil { found[i] = true; out[i] = {kind = .Blank}; continue }
		keys[i] = glyph_key(g.face, g.id, size, sub | lcd_bit)
	}

	// Fast path: shared read lock for the whole run (steady state: zero exclusive locks, zero rasterization).
	hits := 0
	sync.rw_mutex_shared_lock(&a.mu)
	gen := a.settings_generation
	if a.slug_atlas.gen == gen {
		for i in 0 ..< n {
			if found[i] { continue }
			if g, ok := a.slug_atlas.glyphs[keys[i]]; ok {
				if g.page >= 0 {
					page_touch(a, &a.pages[g.page].last_used)
					out[i] = {kind = .Hit, img = g}
				} else {
					out[i] = {kind = .Blank}
				}
				found[i] = true
				hits += 1
			}
		}
	}
	sync.rw_mutex_shared_unlock(&a.mu)
	if hits > 0 { sync.atomic_add(&a.slug_atlas.hits, hits) }

	// Slow path: misses only. Each miss builds/reads its Slug_Glyph, then rasterizes within budget or falls back to Slug.
	for g, i in glyphs {
		if found[i] { continue }
		out[i] = slug_atlas_miss(s, g.face, g.id, size, int(subs[i]), lcd, keys[i], budget)
	}
}

@(private)
slug_atlas_miss :: proc(s: ^State, face: Font_Id, gid: u16, size: f32, sub: int, lcd: bool, key: u64, budget: ^int) -> Slug_Atlas_Item {
	context.allocator = runtime.heap_allocator()
	a := &s.atlas
	sg := slug_glyph(s, face, gid, size)
	switch sg.kind {
	case .Blank:
		atlas_lock(a)
		slug_atlas_sync_gen_locked(a)
		a.slug_atlas.glyphs[key] = Glyph_Image{page = -1}
		atlas_unlock(a)
		return {kind = .Blank}
	case .Atlas:
		return {kind = .Atlas}
	case .Curves:
	}

	st := s.settings
	fx := f32(sub) / f32(st.subpixel_steps)
	darken: f32
	if st.slug_darken > 0 {
		darken = st.slug_darken * clamp((SLUG_ATLAS_DARKEN_NONE_PPEM - size) / (SLUG_ATLAS_DARKEN_NONE_PPEM - SLUG_ATLAS_DARKEN_FULL_PPEM), 0, 1) * f32(sg.orient)
	}
	stripe_w: f32
	if lcd { stripe_w = st.slug_stripe_weight * f32(sg.orient) }
	dk := [2]f32{darken + stripe_w, darken}
	ss := st.slug_supersample_ppem > 0 && size <= st.slug_supersample_ppem

	pad_x := SLUG_ATLAS_FILTER_PAD_PX + abs(dk.x) + (lcd ? SLUG_ATLAS_LCD_PAD_PX : 0)
	pad_y := SLUG_ATLAS_FILTER_PAD_PX + abs(dk.y)
	b := sg.bbox
	x0 := int(math.floor(fx + b[0] * size - pad_x))
	x1 := int(math.ceil(fx + b[2] * size + pad_x))
	y0 := int(math.floor(-b[3] * size - pad_y))
	y1 := int(math.ceil(-b[1] * size + pad_y))
	w, h := x1 - x0, y1 - y0
	if w <= 0 || h <= 0 {
		atlas_lock(a)
		slug_atlas_sync_gen_locked(a)
		a.slug_atlas.glyphs[key] = Glyph_Image{page = -1}
		atlas_unlock(a)
		return {kind = .Blank}
	}
	tw := lcd ? w * 3 : w
	if tw + PAGE_PAD_PX > st.page_size || h + PAGE_PAD_PX > st.page_size {
		return {kind = .Fallback, slug = sg}
	}

	// Enforce the per-frame sample budget before spending CPU on rasterization: overflow falls back to Slug for this frame.
	samples := w * h * (lcd ? (ss ? 6 : 3) : (ss ? 4 : 1))
	if budget != nil {
		if budget^ <= 0 {
			sync.atomic_add(&a.slug_atlas.budget_skips, 1)
			return {kind = .Fallback, slug = sg}
		}
		budget^ -= samples
	}

	// Rasterize from the Slug page under a shared lock so concurrent readers are never stalled.
	px := make([]u8, tw * h, context.temp_allocator)
	side: f32 = lcd ? (st.subpixel_text == .Bgr ? -1.0 / 3.0 : 1.0 / 3.0) : 0
	gen: u64
	ok := false
	any_ink := false
	sync.rw_mutex_shared_lock(&a.mu)
	gen = a.settings_generation
	if sg.page >= 0 && int(sg.page) < len(a.slug.pages) {
		sp := a.slug.pages[sg.page]
		if sp.epoch == sg.epoch {
			any_ink = slug_rasterize_bitmap(sp.curves, sp.bands, sg, size, fx, x0, y0, w, h, dk, ss, lcd, side, px)
			ok = true
		}
	}
	sync.rw_mutex_shared_unlock(&a.mu)
	if !ok { return {kind = .Fallback, slug = sg} }

	atlas_lock(a)
	defer atlas_unlock(a)
	slug_atlas_sync_gen_locked(a)
	if a.settings_generation != gen { return {kind = .Fallback, slug = sg} }
	// Another thread may have rasterized the same glyph concurrently.
	if existing, exists := a.slug_atlas.glyphs[key]; exists {
		if existing.page >= 0 {
			a.pages[existing.page].last_used = a.clock
			return {kind = .Hit, img = existing}
		}
		return {kind = .Blank}
	}
	a.slug_atlas.misses += 1
	if !any_ink {
		a.slug_atlas.glyphs[key] = Glyph_Image{page = -1}
		return {kind = .Blank}
	}
	pi, ax, ay, aok := atlas_alloc(s, .Gray, tw, h)
	if !aok { return {kind = .Fallback, slug = sg} }
	p := a.pages[pi]
	for row in 0 ..< h {
		copy(p.pixels[(ay + row) * p.size + ax:][:tw], px[row * tw:][:tw])
	}
	page_log(p, ax, ay, tw, h)
	p.glyphs += 1
	p.last_used = a.clock
	a.slug_atlas.built += 1
	img := Glyph_Image{
		page   = i32(pi),
		uv     = {f32(ax), f32(ay), f32(ax + tw), f32(ay + h)},
		offset = {f32(x0), f32(y0)},
		size   = {f32(w), f32(h)},
		epoch  = p.epoch,
		lcd    = lcd,
	}
	a.slug_atlas.glyphs[key] = img
	return {kind = .Hit, img = img}
}

@(private)
slug_atlas_sync_gen_locked :: proc(a: ^Atlas) {
	if a.slug_atlas.gen != a.settings_generation {
		clear(&a.slug_atlas.glyphs)
		a.slug_atlas.gen = a.settings_generation
	}
}

////////////////////////////////
// CPU port of SlugRender (src/render/slug.bento and src/render/frame.bento's ps_slug_dual)

@(private)
slug_atlas_root_code :: #force_inline proc "contextless" (y1, y2, y3: f32) -> u32 {
	i1 := transmute(u32)y1 >> 31
	i2 := transmute(u32)y2 >> 30
	i3 := transmute(u32)y3 >> 29
	shift := (i2 & 2) | (i1 & ~u32(2))
	shift = (i3 & 4) | (shift & ~u32(4))
	return (0x2E74 >> shift) & 0x0101
}

@(private)
slug_atlas_solve_horiz :: #force_inline proc "contextless" (p12: [4]f32, p3: [2]f32) -> [2]f32 {
	a := [2]f32{p12[0] - p12[2] * 2 + p3.x, p12[1] - p12[3] * 2 + p3.y}
	b := [2]f32{p12[0] - p12[2], p12[1] - p12[3]}
	t1, t2: f32
	if abs(a.y) < 1.0 / 65536.0 {
		t1 = p12[1] * (0.5 / b.y)
		t2 = t1
	} else {
		ra := 1.0 / a.y
		d := math.sqrt(max(b.y * b.y - a.y * p12[1], 0))
		t1 = (b.y - d) * ra
		t2 = (b.y + d) * ra
	}
	return {(a.x * t1 - b.x * 2) * t1 + p12[0], (a.x * t2 - b.x * 2) * t2 + p12[0]}
}

@(private)
slug_atlas_solve_vert :: #force_inline proc "contextless" (p12: [4]f32, p3: [2]f32) -> [2]f32 {
	a := [2]f32{p12[0] - p12[2] * 2 + p3.x, p12[1] - p12[3] * 2 + p3.y}
	b := [2]f32{p12[0] - p12[2], p12[1] - p12[3]}
	t1, t2: f32
	if abs(a.x) < 1.0 / 65536.0 {
		t1 = p12[0] * (0.5 / b.x)
		t2 = t1
	} else {
		ra := 1.0 / a.x
		d := math.sqrt(max(b.x * b.x - a.x * p12[0], 0))
		t1 = (b.x - d) * ra
		t2 = (b.x + d) * ra
	}
	return {(a.y * t1 - b.y * 2) * t1 + p12[1], (a.y * t2 - b.y * 2) * t2 + p12[1]}
}

@(private)
slug_atlas_eval :: proc "contextless" (
	curves: [][4]f16,
	bands: [][2]u16,
	loc_x: int,
	band_max: [2]int,
	tf: [4]f32,
	rc: [2]f32,
	ppe: [2]f32,
	dk2: [2]f32,
) -> f32 {
	bx := clamp(int(math.floor(rc.x * tf[0] + tf[2])), 0, band_max.x)
	by := clamp(int(math.floor(rc.y * tf[1] + tf[3])), 0, band_max.y)

	dk := dk2.x
	xcov, xwgt: f32
	hband := bands[loc_x + by]
	hloc := loc_x + int(hband[1])
	hlim := -0.5 - abs(dk)
	for k in 0 ..< int(hband[0]) {
		ci := int(bands[hloc + k][0])
		c0 := curves[ci]
		c1 := curves[ci + 1]
		p12 := [4]f32{f32(c0[0]) - rc.x, f32(c0[1]) - rc.y, f32(c0[2]) - rc.x, f32(c0[3]) - rc.y}
		p3 := [2]f32{f32(c1[0]) - rc.x, f32(c1[1]) - rc.y}
		if max(p12[0], p12[2], p3.x) * ppe.x < hlim { break }
		code := slug_atlas_root_code(p12[1], p12[3], p3.y)
		if code != 0 {
			r := slug_atlas_solve_horiz(p12, p3) * ppe.x
			if code & 1 != 0 {
				xcov += clamp(r.x + 0.5 + dk, 0, 1)
				xwgt = max(xwgt, clamp(1 - abs(r.x + dk) * 2, 0, 1))
			}
			if code > 1 {
				xcov -= clamp(r.y + 0.5 - dk, 0, 1)
				xwgt = max(xwgt, clamp(1 - abs(r.y - dk) * 2, 0, 1))
			}
		}
	}

	dk = dk2.y
	ycov, ywgt: f32
	vband := bands[loc_x + band_max.y + 1 + bx]
	vloc := loc_x + int(vband[1])
	vlim := -0.5 - abs(dk)
	for k in 0 ..< int(vband[0]) {
		ci := int(bands[vloc + k][0])
		c0 := curves[ci]
		c1 := curves[ci + 1]
		p12 := [4]f32{f32(c0[0]) - rc.x, f32(c0[1]) - rc.y, f32(c0[2]) - rc.x, f32(c0[3]) - rc.y}
		p3 := [2]f32{f32(c1[0]) - rc.x, f32(c1[1]) - rc.y}
		if max(p12[1], p12[3], p3.y) * ppe.y < vlim { break }
		code := slug_atlas_root_code(p12[0], p12[2], p3.x)
		if code != 0 {
			r := slug_atlas_solve_vert(p12, p3) * ppe.y
			if code & 1 != 0 {
				ycov -= clamp(r.x + 0.5 - dk, 0, 1)
				ywgt = max(ywgt, clamp(1 - abs(r.x - dk) * 2, 0, 1))
			}
			if code > 1 {
				ycov += clamp(r.y + 0.5 + dk, 0, 1)
				ywgt = max(ywgt, clamp(1 - abs(r.y + dk) * 2, 0, 1))
			}
		}
	}

	cov := max(abs(xcov * xwgt + ycov * ywgt) / max(xwgt + ywgt, 1.0 / 65536.0), min(abs(xcov), abs(ycov)))
	return clamp(cov, 0, 1)
}

@(private)
slug_rasterize_bitmap :: proc(
	curves: [][4]f16,
	bands: [][2]u16,
	sg: Slug_Glyph,
	size, fx: f32,
	x0, y0, w, h: int,
	dk: [2]f32,
	ss, lcd: bool,
	side: f32,
	out: []u8,
) -> (any_ink: bool) {
	loc_x := int(sg.loc.x)
	band_max := [2]int{int(sg.band_max.x), int(sg.band_max.y)}
	tf := sg.transform
	inv := 1.0 / size
	e := [2]f32{inv, inv}
	ppe := [2]f32{size, size}
	ppe2 := ppe * 2
	dk2 := dk * 2

	stripe :: #force_inline proc "contextless" (
		curves: [][4]f16, bands: [][2]u16, loc_x: int, band_max: [2]int, tf: [4]f32,
		rc: [2]f32, dx: f32, e, ppe, ppe2, dk, dk2: [2]f32, ss: bool,
	) -> f32 {
		if ss {
			return 0.5 * (
				slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{dx - 0.25, -0.25} * e, ppe2, dk2) +
				slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{dx + 0.25,  0.25} * e, ppe2, dk2))
		}
		return slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{dx, 0} * e, ppe, dk)
	}

	if lcd {
		tw := w * 3
		for by in 0 ..< h {
			rc_y := -(f32(y0 + by) + 0.5) * inv
			row := out[by * tw:]
			for bx in 0 ..< w {
				rc := [2]f32{(f32(x0 + bx) + 0.5 - fx) * inv, rc_y}
				c0 := u8(clamp(stripe(curves, bands, loc_x, band_max, tf, rc, -side, e, ppe, ppe2, dk, dk2, ss) * 255 + 0.5, 0, 255))
				c1 := u8(clamp(stripe(curves, bands, loc_x, band_max, tf, rc,  0,    e, ppe, ppe2, dk, dk2, ss) * 255 + 0.5, 0, 255))
				c2 := u8(clamp(stripe(curves, bands, loc_x, band_max, tf, rc,  side, e, ppe, ppe2, dk, dk2, ss) * 255 + 0.5, 0, 255))
				row[bx * 3] = c0
				row[bx * 3 + 1] = c1
				row[bx * 3 + 2] = c2
				if (c0 | c1 | c2) != 0 { any_ink = true }
			}
		}
	} else {
		for by in 0 ..< h {
			rc_y := -(f32(y0 + by) + 0.5) * inv
			row := out[by * w:]
			for bx in 0 ..< w {
				rc := [2]f32{(f32(x0 + bx) + 0.5 - fx) * inv, rc_y}
				cov: f32
				if ss {
					cov = 0.25 * (
						slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{-0.125, -0.375} * e, ppe2, dk2) +
						slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{ 0.375, -0.125} * e, ppe2, dk2) +
						slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{ 0.125,  0.375} * e, ppe2, dk2) +
						slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc + [2]f32{-0.375,  0.125} * e, ppe2, dk2))
				} else {
					cov = slug_atlas_eval(curves, bands, loc_x, band_max, tf, rc, ppe, dk)
				}
				v := u8(clamp(cov * 255 + 0.5, 0, 255))
				row[bx] = v
				if v != 0 { any_ink = true }
			}
		}
	}
	return
}

// Diagnostic: exact upper-bound Bezier curve loop iterations that the GPU Slug pixel shader executes for one
// instance of sg at screen size (average horizontal + vertical band curve counts times pixel bbox area times
// samples per pixel). Used to compare per-frame curve work before and after caching.
slug_glyph_curve_evals :: proc(s: ^State, sg: Slug_Glyph, size: f32, lcd: bool) -> (pixels: int, evals: int) {
	if sg.kind != .Curves || size <= 0 { return 0, 0 }
	a := &s.atlas
	sync.rw_mutex_shared_lock(&a.mu)
	defer sync.rw_mutex_shared_unlock(&a.mu)
	if sg.page < 0 || int(sg.page) >= len(a.slug.pages) { return 0, 0 }
	sp := a.slug.pages[sg.page]
	if sp.epoch != sg.epoch { return 0, 0 }
	b := sg.bbox
	// SlugDilate expands the glyph box by 0.5 px on each side.
	w := max(int(math.ceil((b[2] - b[0]) * size + 1)), 0)
	h := max(int(math.ceil((b[3] - b[1]) * size + 1)), 0)
	pixels = w * h
	if pixels == 0 { return 0, 0 }
	loc_x := int(sg.loc.x)
	nv := int(sg.band_max.x) + 1
	nh := int(sg.band_max.y) + 1
	h_sum, v_sum := 0, 0
	for k in 0 ..< nh { h_sum += int(sp.bands[loc_x + k][0]) }
	for k in 0 ..< nv { v_sum += int(sp.bands[loc_x + nh + k][0]) }
	avg_curves := f64(h_sum) / f64(max(nh, 1)) + f64(v_sum) / f64(max(nv, 1))
	ss := s.settings.slug_supersample_ppem > 0 && size <= s.settings.slug_supersample_ppem
	samples := lcd ? (ss ? 6 : 3) : (ss ? 4 : 1)
	evals = int(math.round(f64(pixels * samples) * avg_curves))
	return
}
