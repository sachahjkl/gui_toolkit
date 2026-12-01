package render

// A texture whose owner keeps the pixels (src/md/infrastructure/device-rest.md, "The owners of textures"): made at its
// first use, on the renderer that draws it; its pixels uploaded again when that renderer's device is new
// (device_generation: a recovery, the end of a rest), into the same handle; made again on another renderer.
//
//   k: render.Kept_Texture                                    // the owner's, beside its pixels
//   t := render.kept_texture(dc.renderer, &k, rgba, w, h)     // at each draw (0: refused)
//   render.kept_release(&k)                                   // the texture goes; the pixels stay the owner's
//
// An owner that frees its pixels once uploaded cannot use it: it asks for them again at a new device_generation (the
// thumbnails, the picture cache).
Kept_Texture :: struct {
	texture:    Texture,
	renderer:   ^Renderer,
	id:         u64,    // renderer_id(renderer): a renderer made again at the same address is another one
	generation: u64,    // its device_generation when the pixels were uploaded
	refused:    bool,   // the renderer made none of that size: asked no more until kept_release
}

// The texture of `pixels` (straight RGBA8, w x h, rows tight) on `r`: made at the first call, the pixels uploaded again
// after a new device, made again when `r` is another renderer than last time. 0: refused (larger than the renderer's
// largest texture, or too few pixels). `mips`: create_texture_rgba's, at the texture's making.
kept_texture :: proc(r: ^Renderer, k: ^Kept_Texture, pixels: []u8, w, h: int, mips := true) -> Texture {
	if r == nil || k.refused { return 0 }
	if k.texture != 0 && (k.renderer != r || k.id != r.id) {
		// (the same address with another id: the old renderer was destroyed, and its textures with it)
		if k.renderer == r { k.texture = 0 } else { kept_release(k) }
	}
	if k.texture == 0 {
		most := max_texture_size(r)
		if w <= 0 || h <= 0 || w > most || h > most || len(pixels) < w * h * 4 { k.refused = true; return 0 }
		k.texture = create_texture_rgba(r, w, h, mips)
		if k.texture == 0 { k.refused = true; return 0 }
		k.renderer, k.id = r, r.id
		k.generation = r.device_generation + 1   // (written below)
	}
	if k.generation != r.device_generation {
		update_texture_rgba(r, k.texture, 0, 0, w, h, pixels)
		k.generation = r.device_generation
	}
	return k.texture
}

// The texture goes (the pixels stay the owner's); the next kept_texture makes it again.
kept_release :: proc(k: ^Kept_Texture) {
	if k.texture != 0 && k.renderer != nil && k.renderer.id == k.id { destroy_texture(k.renderer, k.texture) }
	k^ = {}
}
