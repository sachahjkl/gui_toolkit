package font

import "base:runtime"
import "core:math"
import "core:slice"
import "core:sync"

// Glyph bitmaps. Coverage (grayscale antialiasing, raw coverage: the renderer applies its text correction, see
// render.Text_Rendering) and color glyphs (every color format, drawn by Direct2D: color.odin) are packed into
// atlas pages kept on the CPU; each draw context uploads what changed since it last looked (atlas_sync_page), so any
// number of renderers can share one font state.
//
// A page is never cleared while a frame may still draw from it: pages remember the atlas clock of their last use, every
// draw context the clock at the start of its frame; when the pages of a kind are all in use and the limit is reached,
// the least recently used page that no current frame has drawn from is cleared and reused, else one more page is made.
//
// Glyphs are cached per (face, glyph, size in 1/16 px, horizontal subpixel position). Rasterize from the threads that
// draw only (one lock, see Atlas).

Page_Kind :: enum u8 { Gray, Color }

// Where a glyph's bitmap is.
Glyph_Image :: struct {
	page:   i32,       // atlas page; -1: nothing to draw (a space, a glyph without outline)
	color:  bool,      // the page is a Color page (RGBA): draw it as an image, not as coverage
	uv:     [4]f32,    // texel rect in the page: x0 y0 x1 y1
	offset: [2]f32,    // top-left of the bitmap from the pen position (whole pixels) on the baseline
	size:   [2]f32,
	epoch:  u32,       // the page's epoch when the bitmap was put there (see Page_Ref)
	uses_fg: bool,     // a color glyph with layers in the text color: kept once per text color
	pending: bool,     // a color glyph being drawn (Settings.color_async): nothing to draw yet (see color_async.odin)
	lcd:     bool,     // three coverages per pixel, side by side in a Gray page: `uv` is three times as wide as `size`
}

@(private)
Fg_Key :: struct {
	key: u64,
	fg:  [3]u8,
}

// A page as something recorded saw it: the bitmaps it points at are still there while the page's epoch is the same
// (a page cleared for reuse, or by clear_atlas, starts a new epoch). Retained drawing keeps these (draw.Picture).
Page_Ref :: struct {
	page:  i32,
	epoch: u32,
}

@(private)
Dirty :: struct {
	x, y, w, h: i32,
	version:    u64,
}

@(private)
Shelf :: struct { y, h, x: int }

@(private)
Page :: struct {
	kind:      Page_Kind,
	size:      int,
	pixels:    []u8,           // size * size (Gray) or size * size * 4 (Color: RGBA, sRGB, straight alpha)
	shelves:   [dynamic]Shelf,
	bottom:    int,            // first row no shelf uses
	version:   u64,            // bumps with every change
	log:       [dynamic]Dirty, // changes after log_from
	log_from:  u64,
	last_used: u64,            // atlas clock of the last frame that drew from it
	glyphs:    int,
	epoch:     u32,            // bumps when the page is cleared (its bitmaps are gone)
}

// The lock is taken alone by everything but the lookups of a whole run (glyph_images, slug_glyphs), which share it: they
// only read, but for the clock of a page's use (page_touch). Shared per glyph it loses to a mutex (its few nanoseconds of
// holding are less than what the lock's cache line costs to share: docs/locks.md).
@(private)
Atlas :: struct {
	mu:     sync.RW_Mutex,
	pages:  [dynamic]^Page,
	glyphs: map[u64]Glyph_Image,
	fg_glyphs: map[Fg_Key]Glyph_Image,   // color glyphs that use the text color, per color (`glyphs` marks them)
	pending:   map[u64]bool,             // color glyphs queued (color_async.odin), by key
	fg_pending: map[Fg_Key]bool,         // ... and those known to use the text color, by key and color
	clock:  u64,
	users:  map[rawptr]u64,    // draw contexts in a frame: the clock at its start
	evictions: int,
	settings_generation: u64,  // bumps when the rendering settings change (bitmaps made before no longer match)
	slug:       Slug_Store,    // glyph curves of the Slug renderer (slug_cache.odin); shares the lock and the clock
	slug_atlas: Slug_Atlas,    // cached coverage bitmaps for small static Slug text (slug_atlas.odin)
}

@(private) LOG_MAX :: 4096

// A glyph key (glyph_key): the slot of the face, the glyph, the size, the subpixel position (low bits).
@(private) GLYPH_KEY_SLOT_SHIFT :: 44
@(private) GLYPH_KEY_GID_SHIFT :: 28
@(private) GLYPH_KEY_SIZE_SHIFT :: 8
@(private) GLYPH_KEY_SIZE_MAX :: (1 << 20) - 1
@(private) GLYPH_KEY_LCD :: 0x80   // (above the subpixel position) the three coverages of Glyph_Image.lcd
@(private) GLYPH_SIZE_STEPS_PER_PX :: 16

// page_alloc: the texels between two bitmaps; a shelf takes a bitmap up to half as tall again as it plus the slack, and a new
// shelf is a multiple of the grain.
@(private) PAGE_PAD_PX :: 1
@(private) SHELF_FIT_SLACK_PX :: 2
@(private) SHELF_HEIGHT_GRAIN_PX :: 4

// What raster_size_limit gives whatever the size of a page.
@(private) RASTER_SIZE_MIN_PX :: 64

@(private)
atlas_init :: proc(a: ^Atlas) {
	context.allocator = runtime.heap_allocator()
	a.glyphs = make(map[u64]Glyph_Image)
	a.fg_glyphs = make(map[Fg_Key]Glyph_Image)
	a.pending = make(map[u64]bool)
	a.fg_pending = make(map[Fg_Key]bool)
	a.users = make(map[rawptr]u64)
	a.clock = 1
	slug_init(&a.slug)
	slug_atlas_init(&a.slug_atlas)
}

@(private)
atlas_destroy :: proc(a: ^Atlas) {
	context.allocator = runtime.heap_allocator()
	for p in a.pages { delete(p.pixels); delete(p.shelves); delete(p.log); free(p) }
	delete(a.pages)
	delete(a.glyphs)
	delete(a.fg_glyphs)
	delete(a.pending)
	delete(a.fg_pending)
	delete(a.users)
	slug_destroy(&a.slug)
	slug_atlas_destroy(&a.slug_atlas)
}

@(private) atlas_lock :: proc(a: ^Atlas) { sync.rw_mutex_lock(&a.mu) }
@(private) atlas_unlock :: proc(a: ^Atlas) { sync.rw_mutex_unlock(&a.mu) }

@(private)
atlas_forget_face :: proc(a: ^Atlas, face: Font_Id) {
	atlas_lock(a)
	defer atlas_unlock(a)
	// glyph keys hold the slot of a face (not its generation): what is kept for the slot goes with the font in it
	slot := u64(int(face) & FONT_INDEX_MASK)
	for k in a.glyphs {
		if k >> GLYPH_KEY_SLOT_SHIFT == slot { delete_key(&a.glyphs, k) }
	}
	for k in a.fg_glyphs {
		if k.key >> GLYPH_KEY_SLOT_SHIFT == slot { delete_key(&a.fg_glyphs, k) }
	}
	for k in a.pending { if k >> GLYPH_KEY_SLOT_SHIFT == slot { delete_key(&a.pending, k) } }
	for k in a.fg_pending { if k.key >> GLYPH_KEY_SLOT_SHIFT == slot { delete_key(&a.fg_pending, k) } }
	slug_forget_face(&a.slug, face)
	slug_atlas_forget_face(&a.slug_atlas, slot)
}

// A draw context starts a frame: the pages it draws from are kept until atlas_end_frame.
atlas_begin_frame :: proc(s: ^State, user: rawptr) {
	context.allocator = runtime.heap_allocator()
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	a.clock += 1
	a.users[user] = a.clock
}

// A draw context has submitted its frame: nothing is drawn from the pages any more, and until its next frame it holds none.
atlas_end_frame :: proc(s: ^State, user: rawptr) { atlas_remove_user(s, user) }

// A draw context goes away.
atlas_remove_user :: proc(s: ^State, user: rawptr) {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	delete_key(&a.users, user)
}

// Drops every glyph bitmap and clears every page at once, a new epoch for each: unlike the reuse of a page it does not wait
// for the frames that draw from them, so call it between frames.
clear_atlas :: proc(s: ^State) {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	clear(&a.glyphs)
	clear(&a.fg_glyphs)
	slug_atlas_clear(&a.slug_atlas)
	for p in a.pages { page_reset(p) }
}

atlas_page_count :: proc(s: ^State) -> int {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	return len(a.pages)
}

// Kind, size (texels on a side) and version of page `i`.
atlas_page_info :: proc(s: ^State, i: int) -> (kind: Page_Kind, size: int, version: u64) {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	if i < 0 || i >= len(a.pages) { return }
	p := a.pages[i]
	return p.kind, p.size, p.version
}

Upload_Proc :: #type proc(user: rawptr, page: int, kind: Page_Kind, x, y, w, h: int, pixels: []u8, stride: int)

// Calls `upload` with every part of page `i` that changed after version `since` (all of it when `since` is 0 or too
// old). Returns the version the caller now has.
atlas_sync_page :: proc(s: ^State, i: int, since: u64, user: rawptr, upload: Upload_Proc) -> u64 {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	if i < 0 || i >= len(a.pages) { return since }
	p := a.pages[i]
	if since == p.version { return since }
	bpp := p.kind == .Color ? 4 : 1
	stride := p.size * bpp
	if since == 0 || since < p.log_from {
		// a new texture is empty below the shelves; one that had the page before it was reused is not, and a stretched
		// glyph samples the texels around it
		rows := since == 0 ? min(max(p.bottom, 1), p.size) : p.size
		upload(user, i, p.kind, 0, 0, p.size, rows, p.pixels[:], stride)
		return p.version
	}
	for d in p.log {
		if d.version <= since { continue }
		off := int(d.y) * stride + int(d.x) * bpp
		upload(user, i, p.kind, int(d.x), int(d.y), int(d.w), int(d.h), p.pixels[off:], stride)
	}
	return p.version
}

@(private)
page_reset :: proc(p: ^Page) {
	slice.zero(p.pixels)
	clear(&p.shelves)
	clear(&p.log)
	p.version += 1
	p.log_from = p.version   // users behind this upload the page again
	p.bottom = 0
	p.glyphs = 0
	p.epoch += 1
}

// The rendering settings' generation (set_settings): glyph bitmaps of an older generation were made differently.
atlas_settings_generation :: proc(s: ^State) -> u64 {
	atlas_lock(&s.atlas)
	defer atlas_unlock(&s.atlas)
	return s.atlas.settings_generation
}

// Whether the bitmaps `refs` point at are all still in the atlas; if so their pages count as used by the current
// frame of every draw context (not reused before those frames end), as if their glyphs had been looked up again.
atlas_pages_hold :: proc(s: ^State, refs: []Page_Ref) -> bool {
	a := &s.atlas
	atlas_lock(a)
	defer atlas_unlock(a)
	for r in refs {
		if r.page < 0 || int(r.page) >= len(a.pages) || a.pages[r.page].epoch != r.epoch { return false }
	}
	for r in refs { a.pages[r.page].last_used = a.clock }
	return true
}

@(private)
page_alloc :: proc(p: ^Page, w, h: int) -> (x, y: int, ok: bool) {
	pw, ph := w + PAGE_PAD_PX, h + PAGE_PAD_PX
	if pw > p.size || ph > p.size { return 0, 0, false }
	best := -1
	for sh, i in p.shelves {
		if sh.h < ph || sh.h > ph + ph / 2 + SHELF_FIT_SLACK_PX || sh.x + pw > p.size { continue }
		if best < 0 || sh.h < p.shelves[best].h { best = i }
	}
	if best < 0 {
		hh := (ph + SHELF_HEIGHT_GRAIN_PX - 1) &~ (SHELF_HEIGHT_GRAIN_PX - 1)
		if p.bottom + hh > p.size { return 0, 0, false }
		append(&p.shelves, Shelf{y = p.bottom, h = hh})
		p.bottom += hh
		best = len(p.shelves) - 1
	}
	sh := &p.shelves[best]
	x, y = sh.x, sh.y
	sh.x += pw
	return x, y, true
}

@(private)
page_log :: proc(p: ^Page, x, y, w, h: int) {
	p.version += 1
	if len(p.log) >= LOG_MAX {
		p.log_from = p.log[LOG_MAX / 2 - 1].version
		copy(p.log[:], p.log[LOG_MAX / 2:])
		resize(&p.log, len(p.log) - LOG_MAX / 2)
	}
	append(&p.log, Dirty{i32(x), i32(y), i32(w), i32(h), p.version})
}

// The least recently used of `pages` (atlas pages: of `kind`; Slug pages have no kinds) no current frame draws from, -1 when
// each is under one. Caller holds the lock.
@(private)
atlas_victim :: proc(a: ^Atlas, pages: []^$T, kind: Page_Kind = {}) -> int {
	oldest := a.clock
	if len(a.users) > 0 {
		oldest = max(u64)
		for _, start in a.users { oldest = min(oldest, start) }
	}
	victim := -1
	for p, i in pages {
		when T == Page { if p.kind != kind { continue } }
		if p.last_used >= oldest { continue }
		if victim < 0 || p.last_used < pages[victim].last_used { victim = i }
	}
	return victim
}

// Room for a w x h bitmap in a page of `kind`. Caller holds the lock.
@(private)
atlas_alloc :: proc(s: ^State, kind: Page_Kind, w, h: int) -> (page, x, y: int, ok: bool) {
	context.allocator = runtime.heap_allocator()
	a := &s.atlas
	// a bitmap (with its pad) that is bigger than a page can never be placed: no eviction, no page made for nothing
	if w + PAGE_PAD_PX > s.settings.page_size || h + PAGE_PAD_PX > s.settings.page_size { return 0, 0, 0, false }
	n_kind := 0
	for p, i in a.pages {
		if p.kind != kind { continue }
		n_kind += 1
		if x, y, ok = page_alloc(p, w, h); ok { return i, x, y, true }
	}
	limit := kind == .Color ? s.settings.max_color_pages : s.settings.max_gray_pages
	if n_kind >= limit {
		victim := atlas_victim(a, a.pages[:], kind)
		if victim >= 0 {
			for k, g in a.glyphs { if int(g.page) == victim { delete_key(&a.glyphs, k) } }
			for k, g in a.fg_glyphs { if int(g.page) == victim { delete_key(&a.fg_glyphs, k) } }
			slug_atlas_evict_page(&a.slug_atlas, victim)
			page_reset(a.pages[victim])
			a.evictions += 1
			if x, y, ok = page_alloc(a.pages[victim], w, h); ok { return victim, x, y, true }
		}
	}
	size := s.settings.page_size
	p := new(Page)
	p.kind, p.size = kind, size
	p.pixels = make([]u8, size * size * (kind == .Color ? 4 : 1))
	p.version, p.log_from = 1, 1
	append(&a.pages, p)
	if x, y, ok = page_alloc(p, w, h); ok { return len(a.pages) - 1, x, y, true }
	return 0, 0, 0, false
}

// The largest size (px per em) a glyph is rasterized at: its bitmap, at most about twice the em on a side, then fits an
// atlas page. Text above it is rasterized at this size and stretched by the draw layer (draw.glyph_run does).
raster_size_limit :: proc(s: ^State) -> f32 {
	return max(f32(s.settings.page_size) / 2, RASTER_SIZE_MIN_PX)
}

// Pages evicted so far (diagnostics, tests).
atlas_evictions :: proc(s: ^State) -> int {
	atlas_lock(&s.atlas)
	defer atlas_unlock(&s.atlas)
	return s.atlas.evictions
}

@(private)
glyph_key :: #force_inline proc(face: Font_Id, gid: u16, size: f32, sub: int) -> u64 {
	sq := u64(clamp(math.round(size * GLYPH_SIZE_STEPS_PER_PX), 1, GLYPH_KEY_SIZE_MAX))
	return u64(int(face) & FONT_INDEX_MASK) << GLYPH_KEY_SLOT_SHIFT | u64(gid) << GLYPH_KEY_GID_SHIFT | sq << GLYPH_KEY_SIZE_SHIFT | u64(sub)
}

// Subpixel position (0 ..< subpixel_steps) and whole pixel of a pen x on the screen.
subpixel :: proc(s: ^State, x: f32) -> (ix: f32, sub: int) {
	n := f32(s.settings.subpixel_steps)
	ix = math.floor(x)
	sub = int(math.round((x - ix) * n))
	if sub >= int(n) { sub = 0; ix += 1 }
	return
}

// The bitmap of glyph `gid` of `face` at `size` px, its pen at subpixel position `sub` (see `subpixel`). Rasterized
// on first use. `fg` (sRGB) is the text color: only color glyphs with layers in the text color depend on it (coverage
// is colored when drawn). What could not be drawn is kept as a blank like what has nothing to draw, until the atlas forgets
// it (clear_atlas, new settings): a failure is not asked again every frame. Call from drawing threads only.
glyph_image :: proc(s: ^State, face: Font_Id, gid: u16, size: f32, sub: int, fg: [3]u8 = {}, lcd := false) -> Glyph_Image {
	context.allocator = runtime.heap_allocator()
	a := &s.atlas
	// the cache is keyed by the face's slot: only a live face leaves anything in it (unload forgets what a face left there)
	if face_ptr(s, face) == nil { return Glyph_Image{page = -1} }
	key := glyph_key(face, gid, size, sub | (lcd ? GLYPH_KEY_LCD : 0))
	atlas_lock(a)
	defer atlas_unlock(a)
	g, found := glyph_cached(a, key, fg)
	if found { return g }
	x := f32(sub) / f32(s.settings.subpixel_steps)
	if key in a.glyphs {
		// a color glyph in the text color, not yet in this one
		fk := Fg_Key{key, fg}
		if s.settings.color_async {
			if fk in a.fg_pending { return Glyph_Image{page = -1, color = true, pending = true} }
			if color_enqueue(s, Color_Job{key = key, fg = fg, known_fg = true, face = face, gid = gid, size = size, x = x, settings = a.settings_generation}) {
				a.fg_pending[fk] = true
				return Glyph_Image{page = -1, color = true, pending = true}
			}
		}
		fg_g, _ := rasterize(s, face, gid, size, x, fg, false, key)
		fg_g.uses_fg = true
		a.fg_glyphs[fk] = fg_g
		if fg_g.page >= 0 { a.pages[fg_g.page].last_used = a.clock }
		return fg_g
	}
	if key in a.pending { return Glyph_Image{page = -1, color = true, pending = true} }
	if s.settings.color_async && s.settings.color_glyphs {
		// a color glyph is drawn on the color glyph thread (outlines of color faces are rasterized here)
		if f := face_ptr(s, face); f != nil && f.color && size > 0 && platform_color_glyph(s, f, gid, size) {
			if color_enqueue(s, Color_Job{key = key, fg = fg, face = face, gid = gid, size = size, x = x, settings = a.settings_generation}) {
				a.pending[key] = true
				return Glyph_Image{page = -1, color = true, pending = true}
			}
		}
	}
	uses_fg: bool
	g, uses_fg = rasterize(s, face, gid, size, x, fg, true, key)
	if uses_fg {
		g.uses_fg = true
		a.glyphs[key] = Glyph_Image{page = -1, color = true, uses_fg = true}
		a.fg_glyphs[Fg_Key{key, fg}] = g
	} else {
		a.glyphs[key] = g
	}
	if g.page >= 0 { a.pages[g.page].last_used = a.clock }
	return g
}

// A glyph of a run for glyph_images: its face and index (as shaped), its subpixel position (see `subpixel`), and whether it
// is wanted with a coverage per colour stripe (Glyph_Image.lcd: the rasterizer may not give it).
Glyph_Request :: struct {
	face: Font_Id,
	id:   u16,
	sub:  u8,
	lcd:  bool,
}

// `glyph_image` of each glyph of a run (one size, one text color) into `out` (as long as `reqs`; a request of face 0 gets
// nothing to draw): the lock is taken once, shared, for the bitmaps already made (threads that draw at once look up side
// by side), then alone once per glyph rasterized.
glyph_images :: proc(s: ^State, size: f32, reqs: []Glyph_Request, out: []Glyph_Image, fg: [3]u8 = {}) {
	a := &s.atlas
	found := make([]bool, len(reqs), context.temp_allocator)
	sync.rw_mutex_shared_lock(&a.mu)
	for r, i in reqs {
		if face_ptr(s, r.face) == nil { out[i], found[i] = Glyph_Image{page = -1}, true; continue }
		out[i], found[i] = glyph_cached(a, glyph_key(r.face, r.id, size, int(r.sub) | (r.lcd ? GLYPH_KEY_LCD : 0)), fg)
	}
	sync.rw_mutex_shared_unlock(&a.mu)
	for r, i in reqs { if !found[i] { out[i] = glyph_image(s, r.face, r.id, size, int(r.sub), fg, r.lcd) } }
}

// The bitmap kept for `key` (in the text color `fg` when it uses it), its page marked as used by the current frames.
// Caller holds the lock, shared or alone.
@(private)
glyph_cached :: #force_inline proc(a: ^Atlas, key: u64, fg: [3]u8) -> (g: Glyph_Image, ok: bool) {
	g, ok = a.glyphs[key]
	if ok && g.uses_fg { g, ok = a.fg_glyphs[Fg_Key{key, fg}] }
	if ok && g.page >= 0 { page_touch(a, &a.pages[g.page].last_used) }
	return
}

// A page is used by the current frames. Written once a frame, not once a glyph: threads that draw from one page do not
// take its cache line from one another (under the shared lock several may store the same clock at once).
@(private)
page_touch :: #force_inline proc(a: ^Atlas, last_used: ^u64) {
	if sync.atomic_load_explicit(last_used, .Relaxed) != a.clock { sync.atomic_store_explicit(last_used, a.clock, .Relaxed) }
}

// rasterize (a glyph into a page) and platform_color_glyph are the platform's: raster_windows.odin, font_other.odin.
