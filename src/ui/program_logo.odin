package ui

// The program's logo (src/md/features/program-logo.md): its pictures given once (set_logo), decoded on a chore, made a
// texture per size at their first draw; drawn in the title bar (logo) and by the About modal when its About_Info gives
// none of its own.
//
//	ui.set_logo(&state, {LOGO_32_PNG, LOGO_64_PNG, LOGO_256_PNG})   // once, after the State exists (its files: constants)
//	if ui.title_bar("###bar") { ui.logo("###logo", em * 1.2); ... }

import "base:runtime"
import "core:math"
import "../draw"
import img "../image"
import "../render"

// A picture whose side is this share of the box or nearer is drawn at its own pixels, centred, not resampled.
LOGO_NATIVE_SHARE :: 0.25

// One size of the logo: its pixels once decoded, its texture once drawn.
@(private)
Logo_Size :: struct {
	rgba:     []u8,      // straight RGBA8 (heap; freed once the texture holds it)
	side:     [2]int,
	texture:  render.Texture,
	failed:   bool,      // the renderer refused it
}

@(private)
Program_Logo :: struct {
	sizes:    [dynamic]Logo_Size,   // smallest first
	renderer: ^render.Renderer,     // the one its textures are on
	asked:    bool,                 // set_logo was called: its decode runs or ran
}

@(private = "file")
Logo_Job :: struct {
	s:     ^State,
	files: [][]u8,          // (the program's constants: not copied)
	sizes: [dynamic]Logo_Size,
}

// Gives the program's logo: its PNG (or other picture) files, one per size, the program's constants. Decoded on a chore;
// until then logo() draws nothing and the About modal its glyph, if any. Once per State: a second call is ignored.
set_logo :: proc(s: ^State, files: [][]u8) {
	if s.logo.asked || len(files) == 0 { return }
	s.logo.asked = true
	heap := runtime.heap_allocator()
	job := new(Logo_Job, heap)
	job^ = {s = s, files = make([][]u8, len(files), heap)}
	copy(job.files, files)
	task(s, logo_decode, logo_done, job, logo_lost)
}

// Whether the logo is decoded and can be drawn.
logo_ready :: proc(s: ^State) -> bool { return len(s.logo.sizes) > 0 }

// The logo in a box `side` pixels square (the size whose pictures cover it on the screen, never blown up past its
// largest). Nothing while it is decoded, or without set_logo: the box keeps its room.
logo :: proc(id: string, side: f32) {
	next({width = px(side), height = px(side)})
	custom(id, logo_box_draw, nil)
}

@(private = "file")
logo_box_draw :: proc(b: ^Box, user: rawptr, dc: ^draw.Context) {
	logo_draw_in(gs(), dc, b.rect, 0)
}

// Draws the logo in `r` (its aspect kept, centred), corners rounded by `radius`. false: none to draw yet.
@(private)
logo_draw_in :: proc(s: ^State, dc: ^draw.Context, r: Rect, radius: f32) -> bool {
	l := &s.logo
	if len(l.sizes) == 0 || dc == nil || dc.renderer == nil { return false }
	if l.renderer != nil && l.renderer != dc.renderer { logo_release(l) }
	want := max(r.max.x - r.min.x, r.max.y - r.min.y)
	// (a picture within LOGO_NATIVE_SHARE of the box is drawn at its own pixels: resampled by a small factor with no
	// mipmaps, 32 px drawn at 17 px or 16 px at 20 px, a logo blurs)
	pick, native := -1, false
	for z, i in l.sizes {
		if z.failed { continue }
		if abs(f32(max(z.side.x, z.side.y)) - want) <= want * LOGO_NATIVE_SHARE { pick, native = i, true; break }
	}
	// (else the smallest picture that covers the box in pixels: a 256 px logo drawn at 24 px with no mipmaps shimmers)
	if !native {
		for z, i in l.sizes {
			if z.failed { continue }
			pick = i
			if f32(max(z.side.x, z.side.y)) >= want { break }
		}
	}
	if pick < 0 { return false }
	z := &l.sizes[pick]
	if z.texture == 0 {
		most := render.max_texture_size(dc.renderer)
		if z.side.x <= 0 || z.side.y <= 0 || z.side.x > most || z.side.y > most { z.failed = true; return false }
		z.texture = render.create_texture_rgba(dc.renderer, z.side.x, z.side.y)
		if z.texture == 0 { z.failed = true; return false }
		l.renderer = dc.renderer
		render.update_texture_rgba(dc.renderer, z.texture, 0, 0, z.side.x, z.side.y, z.rgba)
	}
	w, h := r.max.x - r.min.x, r.max.y - r.min.y
	k := native ? 1 : min(w / f32(z.side.x), h / f32(z.side.y))
	dw, dh := f32(z.side.x) * k, f32(z.side.y) * k
	o := Vec2{math.round(r.min.x + (w - dw) * 0.5), math.round(r.min.y + (h - dh) * 0.5)}
	draw.image(dc, z.texture, {o, {o.x + math.round(dw), o.y + math.round(dh)}}, radius = radius)
	return true
}

// The textures go (the pixels stay: a next draw makes them again, on its renderer).
@(private)
logo_release :: proc(l: ^Program_Logo) {
	for &z in l.sizes {
		if z.texture != 0 && l.renderer != nil { render.destroy_texture(l.renderer, z.texture) }
		z.texture = 0
	}
	l.renderer = nil
}

@(private)
logo_destroy :: proc(l: ^Program_Logo) {
	logo_release(l)
	for z in l.sizes { delete(z.rgba, runtime.heap_allocator()) }
	delete(l.sizes)
	l^ = {}
}

// (a chore)
@(private = "file")
logo_decode :: proc(data: rawptr) {
	job := (^Logo_Job)(data)
	heap := runtime.heap_allocator()
	job.sizes = make([dynamic]Logo_Size, heap)
	for f in job.files {
		pic, _, ok := img.decode(f, heap)
		if !ok || pic.width <= 0 || pic.height <= 0 { continue }
		append(&job.sizes, Logo_Size{rgba = pic.pixels, side = {pic.width, pic.height}})
	}
	// smallest first (a few: an insertion sort)
	for i in 1 ..< len(job.sizes) {
		for j := i; j > 0 && max(job.sizes[j].side.x, job.sizes[j].side.y) < max(job.sizes[j - 1].side.x, job.sizes[j - 1].side.y); j -= 1 {
			job.sizes[j], job.sizes[j - 1] = job.sizes[j - 1], job.sizes[j]
		}
	}
}

// (the interface's thread)
@(private = "file")
logo_done :: proc(data: rawptr, _: u64) {
	job := (^Logo_Job)(data)
	heap := runtime.heap_allocator()
	logo_destroy(&job.s.logo)
	job.s.logo.sizes, job.s.logo.asked = job.sizes, true
	delete(job.files, heap)
	free(job, heap)
}

@(private = "file")
logo_lost :: proc(data: rawptr) {
	job := (^Logo_Job)(data)
	heap := runtime.heap_allocator()
	for z in job.sizes { delete(z.rgba, heap) }
	delete(job.sizes)
	delete(job.files, heap)
	free(job, heap)
}
