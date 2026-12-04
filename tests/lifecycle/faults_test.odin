// What the system does not fail on demand, forced (render/faults.odin):
//   odin test tests/lifecycle -collection:gt=src -vet -define:TOOLKIT_RENDER_FAULTS=true
//   odin test tests/lifecycle -collection:gt=src -vet -define:TOOLKIT_RENDER_FAULTS=true
package lifecycle_test

@(require) import "core:testing"
@(require) import "core:time"
@(require) import "gt:draw"
@(require) import "gt:font"
@(require) import "gt:render"

when render.RENDER_FAULTS {

@(private = "file") FSIZE :: [2]int{64, 64}

@(private = "file")
Ffx :: struct {
	r:     render.Renderer,
	fonts: font.State,
	dc:    draw.Context,
}

@(private = "file")
fopen :: proc(f: ^Ffx) -> bool {
	if !render.init_offscreen(&f.r, FSIZE, software = true) { return false }
	draw.init(&f.dc, &f.r, &f.fonts)
	return true
}

@(private = "file")
fclose :: proc(f: ^Ffx) {
	draw.destroy(&f.dc)
	render.destroy(&f.r)
}

// A frame that uses every table: instances, a transform, a clip shape, a gradient, a filter pass.
@(private = "file")
rich_frame :: proc(f: ^Ffx) -> []u8 {
	WHOLE :: draw.Rect{{0, 0}, {f32(FSIZE.x), f32(FSIZE.y)}}
	render.frame_begin(&f.r, {1, 1, 1, 1})
	draw.begin_frame(&f.dc, {f32(FSIZE.x), f32(FSIZE.y)})
	draw.rect(&f.dc, WHOLE, {1, 0, 0, 1})
	draw.push_clip_ellipse(&f.dc, {4, 4}, {3, 3})
	draw.push_transform(&f.dc, draw.affine_rotate(0.016))
	draw.rect(&f.dc, {{0, 0}, {2, 2}}, {0, 1, 0, 1})
	draw.pop_transform(&f.dc)
	draw.pop_clip(&f.dc)
	stops := [2]draw.Gradient_Stop{{pos = 0, color = {0, 0, 1, 1}}, {pos = 1, color = {0, 0, 1, 1}}}
	draw.gradient(&f.dc, {{0, 56}, {8, 64}}, draw.Gradient{kind = .Linear, start = {0, 56}, end = {8, 64}, stops = stops[:]})
	blur := [1]draw.Filter{draw.filter_blur(1)}
	draw.push_effects(&f.dc, {{56, 0}, {64, 8}}, draw.Layer_Effects{alpha = 1, filters = blur[:]})
	draw.rect(&f.dc, {{56, 0}, {64, 8}}, {0, 1, 0, 1})
	draw.pop_layer(&f.dc)
	draw.end_frame(&f.dc)
	render.frame_end(&f.r)
	return render.read_pixels(&f.r, context.temp_allocator)
}

@(private = "file")
red_in_the_middle :: proc(img: []u8) -> bool {
	o := (32 * FSIZE.x + 32) * 4
	return len(img) > 0 && img[o] == 255 && img[o + 1] == 0 && img[o + 2] == 0
}

when render.HAS_D3D12 {

// Each buffer, ring, heap or descriptor-heap allocation a frame makes, refused in turn: the frame ends cleanly without
// crashing or corrupting state, and the next frame draws.
@(test)
a_buffer_or_heap_refused_ends_the_frame :: proc(t: ^testing.T) {
	calls := 0
	for skip in 0 ..< 32 {
		f: Ffx
		if !fopen(&f) { testing.fail_now(t, "no software device") }
		defer fclose(&f)
		if render.renderer_backend(&f.r) != .D3D12 { return }
		render.fault_arm(.Alloc_Buffer, skip)
		rich_frame(&f)
		fired := render.fault_fired(.Alloc_Buffer)
		render.fault_arm(.Alloc_Buffer, 0, 0)
		testing.expectf(t, red_in_the_middle(rich_frame(&f)), "Alloc_Buffer, call %d: the next frame", skip)
		if fired == 0 { break }
		calls += 1
	}
	// (5 retained heaps + upload ring + tables DEFAULT + tables UPLOAD + shader-visible descriptor heap + readback)
	testing.expectf(t, calls >= 5, "Alloc_Buffer: %d calls failed, of at least 5", calls)
}

}   // when render.HAS_D3D12

when render.HAS_VULKAN {

// Each call of a kind that a Vulkan frame makes, refused in turn: the frame ends, and the next one draws.
@(private = "file")
each_vk_call_fails :: proc(t: ^testing.T, kind: render.Fault, least: int) {
	calls := 0
	for skip in 0 ..< 32 {
		f: Ffx
		if !fopen(&f) { testing.fail_now(t, "no software device") }
		defer fclose(&f)
		if render.renderer_backend(&f.r) != .Vulkan { return }
		render.fault_arm(kind, skip)
		rich_frame(&f)
		fired := render.fault_fired(kind)
		render.fault_arm(kind, 0, 0)
		testing.expectf(t, red_in_the_middle(rich_frame(&f)), "%v, call %d: the next frame", kind, skip)
		if fired == 0 { break }
		calls += 1
	}
	testing.expectf(t, calls >= least, "%v: %d calls failed, of at least %d", kind, calls, least)
}

@(test)
a_buffer_refused_ends_the_frame :: proc(t: ^testing.T) {
	// Vulkan packs tables into one ring per slot and allocates heaps lazily, so at least 2 Create_Buffer calls occur.
	each_vk_call_fails(t, .Create_Buffer, 2)
}

@(test)
a_buffer_not_mapped_ends_the_frame :: proc(t: ^testing.T) {
	each_vk_call_fails(t, .Map, 1)
}

}   // when render.HAS_VULKAN

}   // when render.RENDER_FAULTS
