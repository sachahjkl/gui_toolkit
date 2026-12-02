package render

// Reading back what was drawn into an offscreen target (draw.offscreen_begin / offscreen_end): the frame's steps copy
// the target into a read-back buffer (Direct3D 12) or a host buffer (Vulkan) where they record it (an Op_Kind.Read),
// and readback_poll maps the copy once the GPU is done with it. The picture is straight RGBA8 with sRGB values and its
// alpha: what was drawn over nothing (an element painted alone for a drag image, a capture of one element). Nothing
// waits: poll after the frame, again later while it says Pending. Both backends give the same picture.

import "base:runtime"
import "core:sync"
import "vendor:directx/dxgi"
import vk "vendor:vulkan"

Readback_Id :: distinct u32

@(private)
Readback_Slot :: struct {
	id:      u32,
	renderer: u64,        // renderer_id of the one it is on
	phase:   Readback_Phase,
	size:    [2]int,
	space:   Blend_Space, // what the target's texels are: premultiplied linear light, or premultiplied sRGB values
	format:  dxgi.FORMAT,
	// Vulkan: the host buffer the target is copied into (rows of vrow bytes), readable once the GPU ran serial vserial
	vbuf:    Vk_Buffer,
	vrow:    int,
	vserial: u64,
	vformat: vk.Format,
	// Direct3D 12: the READBACK buffer the target is copied into (rows of drow bytes), readable once the GPU ran serial dserial
	dbuf:    D12_Buffer,
	drow:    int,
	dserial: u64,
}

@(private)
Readback_Phase :: enum u8 {
	Asked,     // the Op is recorded, not run yet
	Copied,    // the copy is issued
	Failed,    // readback_poll says so, and forgets it
}

@(private) readback_slots: map[u32]^Readback_Slot   // by id (unique in the process: every renderer of it shares the table)
@(private) readback_next: u32
@(private) readback_lock: sync.Mutex                // the table: renderers may live on several threads

@(private)
readback_slot :: proc(id: u32) -> ^Readback_Slot {
	sync.mutex_guard(&readback_lock)
	return readback_slots[id]
}

// A new readback for the frame being built (draw.offscreen_end records its Op).
readback_new :: proc(r: ^Renderer) -> Readback_Id {
	sync.mutex_guard(&readback_lock)
	readback_next += 1
	// (the process's heap: the table is the process's, and outlives whoever writes in it first. A thread's allocator could be gone by the time the table empties)
	if readback_slots == nil { readback_slots = make(map[u32]^Readback_Slot, runtime.heap_allocator()) }
	s := new(Readback_Slot, runtime.heap_allocator())
	s.id, s.renderer = readback_next, r.id
	readback_slots[s.id] = s
	return Readback_Id(s.id)
}

// After frame_submit: a Read its frame did not run (no target to draw on, a failure halfway) never will.
@(private)
readback_frame_done :: proc(f: Frame_Data) {
	for &op in f.ops {
		if op.kind != .Read { continue }
		if s := readback_slot(u32(op.readback)); s != nil && s.phase == .Asked { s.phase = .Failed }
	}
}

// The picture of a readback: straight RGBA8, sRGB values, alpha kept. Pending until the frame ran and the GPU copied;
// Ready once (the readback is then forgotten); Failed when its frame did not run, the device was lost, or the id is unknown or another
// renderer's.
readback_poll :: proc(r: ^Renderer, id: Readback_Id, allocator := context.allocator) -> (pixels: []u8, size: [2]int, status: Capture_Status) {
	s := readback_slot(u32(id))
	if s == nil || s.renderer != r.id { return nil, {}, .Failed }
	if s.phase == .Failed { readback_release(r, id); return nil, {}, .Failed }
	if s.phase == .Asked { return nil, {}, .Pending }
	when HAS_VULKAN {
		if is_vulkan(r) {
			defer vk_validation_flush()
			if s.vbuf.buffer == 0 || r.lost { readback_release(r, id); return nil, {}, .Failed }
			if !vk_serial_done(r, s.vserial) {
				if r.lost { readback_release(r, id); return nil, {}, .Failed }
				return nil, {}, .Pending
			}
			size = s.size
			pixels = make([]u8, size.x * size.y * 4, allocator)
			layout := Texel_Layout.RGBA8
			#partial switch s.vformat {
			case .R16G16B16A16_SFLOAT: layout = .Half
			case .B8G8R8A8_UNORM, .B8G8R8A8_SRGB: layout = .BGRA8
			}
			straight_srgb_rows(raw_data(pixels), s.vbuf.mapped, s.vrow, size, layout, s.space)
			readback_release(r, id)
			return pixels, size, .Ready
		}
	}
	when HAS_D3D12 {
		if s.dbuf.res == nil || r.lost { readback_release(r, id); return nil, {}, .Failed }
		if !d12_serial_done(r, s.dserial) {
			if r.lost { readback_release(r, id); return nil, {}, .Failed }
			return nil, {}, .Pending
		}
		src := d12_map_read(&s.dbuf)
		if src == nil { readback_release(r, id); return nil, {}, .Failed }
		size = s.size
		pixels = make([]u8, size.x * size.y * 4, allocator)
		layout := Texel_Layout.RGBA8
		#partial switch s.format {
		case .R16G16B16A16_FLOAT: layout = .Half
		case .B8G8R8A8_UNORM, .B8G8R8A8_UNORM_SRGB, .B8G8R8A8_TYPELESS: layout = .BGRA8
		}
		straight_srgb_rows(raw_data(pixels), src, s.drow, size, layout, s.space)
		d12_unmap(&s.dbuf)
		readback_release(r, id)
		return pixels, size, .Ready
	}
	return nil, {}, .Failed
}

// A premultiplied texel of a target (in `space`) as a straight sRGB byte quadruple. Pure.
straight_srgb :: proc(px: [4]f32, space: Blend_Space) -> (u8, u8, u8, u8) {
	a := clamp(px[3], 0, 1)
	if a <= 0 { return 0, 0, 0, 0 }
	byte_of :: proc(v: f32) -> u8 { return u8(clamp(v, 0, 1) * 255 + 0.5) }
	c: [3]f32
	for k in 0 ..< 3 {
		v := clamp(px[k] / a, 0, 1)
		if space == .Linear { v = linear_to_srgb(v) }
		c[k] = v
	}
	return byte_of(c[0]), byte_of(c[1]), byte_of(c[2]), byte_of(a)
}

// Forgets a readback (its picture is no longer wanted, or was taken).
readback_release :: proc(r: ^Renderer, id: Readback_Id) {
	sync.mutex_lock(&readback_lock)
	s := readback_slots[u32(id)]
	if s != nil {
		delete_key(&readback_slots, u32(id))
		if len(readback_slots) == 0 { delete(readback_slots); readback_slots = nil }
	}
	sync.mutex_unlock(&readback_lock)
	if s == nil { return }
	// (a copy not yet run goes after its frame, with the renderer's garbage)
	when HAS_VULKAN { if r != nil && is_vulkan(r) && s.renderer == r.id && r.vk.device != nil { vk_garbage_buffer(r, &s.vbuf) } }
	when HAS_D3D12 { if r != nil && is_d3d12(r) && s.renderer == r.id && r.d12.device != nil { d12_garbage_buffer(r, &s.dbuf) } }
	readback_free_objects(s)
	free(s, runtime.heap_allocator())
}

@(private)
readback_free_objects :: proc(s: ^Readback_Slot) {
	when HAS_VULKAN { vk_buffer_free(&s.vbuf) }
	when HAS_D3D12 { d12_buffer_free(&s.dbuf) }
}

// The device of `r` is gone: its copies waiting to be read are lost (their poll says Failed).
@(private)
readback_device_lost :: proc(r: ^Renderer) {
	gone := make([dynamic]Readback_Slot, context.temp_allocator)
	sync.mutex_lock(&readback_lock)
	for _, s in readback_slots {
		if s.renderer != r.id { continue }
		append(&gone, s^)
		when HAS_VULKAN { s.vbuf = {} }
		when HAS_D3D12 { s.dbuf = {} }
		s.phase = .Failed
	}
	sync.mutex_unlock(&readback_lock)
	for &s in gone { readback_free_objects(&s) }   // (outside the lock: see readback_release)
}

// `r` is destroyed: nobody can read what it had. Its slots go, and their poll says Failed (an unknown id).
@(private)
readback_renderer_gone :: proc(r: ^Renderer) {
	gone := make([dynamic]^Readback_Slot, context.temp_allocator)
	sync.mutex_lock(&readback_lock)
	for _, s in readback_slots { if s.renderer == r.id { append(&gone, s) } }
	for s in gone { delete_key(&readback_slots, s.id) }
	if readback_slots != nil && len(readback_slots) == 0 { delete(readback_slots); readback_slots = nil }
	sync.mutex_unlock(&readback_lock)
	for s in gone {   // (outside the lock: see readback_release)
		readback_free_objects(s)
		free(s, runtime.heap_allocator())
	}
}
