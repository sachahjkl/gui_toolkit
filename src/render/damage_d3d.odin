#+build windows
package render

@(require) import "core:mem"
@(require) import win "core:sys/windows"
@(require) import "vendor:directx/d3d11"
@(require) import "vendor:directx/dxgi"

when !USE_WGPU {

// Partial redraw on the Direct3D 11 backend. See damage.odin for the region.
//
// The swap chain is FLIP_SEQUENTIAL: it keeps flip-model composition and accepts dirty rectangles in IDXGISwapChain1::Present1.
// A frame with a region composes into a target kept across frames: the first one whole, the next ones only inside their
// regions. When Present1 will present dirty rectangles (after the first full present, not after a resize/SetSourceSize),
// only those rectangles are copied from the kept target into back buffer 0 and passed as pDirtyRects to Present1; DXGI
// preserves the rest of the frame across buffers and hands DWM only the dirty area. Full presents (first frame, resize,
// tearing, no region) copy the whole target and present with DirtyRectsCount = 0.

// What partial redraw holds on the device, for the window whose Damage_State it is.
@(private)
d3d_damage_release :: proc(d: ^Damage_State) {
	rel :: proc(p: ^$T) { if p^ != nil { p^->Release(); p^ = nil } }
	rel(&d.target_rtv); rel(&d.target)
	rel(&d.clear_rtv); rel(&d.clear_tex)
	rel(&d.side_rtv); rel(&d.side_target)
	d.target_size, d.clear_size, d.side_size = {}, {}, {}
	d.target_ready, d.side_ready = false, false
}

// A texture the frame's pixels can be copied to and from, drawn into through the frame's view.
@(private)
d3d_damage_texture :: proc(r: ^Renderer, size: [2]int, tex: ^^d3d11.ITexture2D, rtv: ^^d3d11.IRenderTargetView) -> bool {
	format: dxgi.FORMAT = r.frame_format == .R16G16B16A16_FLOAT ? .R16G16B16A16_FLOAT : .B8G8R8A8_TYPELESS
	r.device->CreateTexture2D(&{
		Width = u32(size.x), Height = u32(size.y), MipLevels = 1, ArraySize = 1, Format = format,
		SampleDesc = {Count = 1}, Usage = .DEFAULT, BindFlags = {.RENDER_TARGET},
	}, nil, tex)
	if tex^ == nil { return false }
	r.device->CreateRenderTargetView(tex^, &{Format = r.frame_view, ViewDimension = .TEXTURE2D}, rtv)
	if rtv^ == nil { tex^->Release(); tex^ = nil; return false }
	return true
}

// Makes or remakes the kept target for the current size. False: there is none (the frame is drawn whole, straight to the buffer).
@(private)
d3d_damage_ensure_target :: proc(r: ^Renderer) -> bool {
	d := &r.damage
	if d.target != nil && d.target_size == r.size { return true }
	if d.target_rtv != nil { d.target_rtv->Release(); d.target_rtv = nil }
	if d.target != nil { d.target->Release(); d.target = nil }
	d.target_ready = false
	if !d3d_damage_texture(r, r.size, &d.target, &d.target_rtv) { return false }
	d.target_size = r.size
	return true
}

// Clears every rectangle of the region to the frame's clear color: to the byte what ClearRenderTargetView does to a whole frame
// (D3D11 has no scissored clear): a texture of that color, copied. False: that texture was refused, the region keeps what it had.
@(private)
d3d_clear_region :: proc(r: ^Renderer) -> bool {
	d := &r.damage
	if d.count == 0 { return true }
	need := d.clear_size
	for rc in d.rects[:d.count] { need = {max(need.x, int(rc.x1 - rc.x0)), max(need.y, int(rc.y1 - rc.y0))} }
	if d.clear_tex == nil || need != d.clear_size {
		if d.clear_rtv != nil { d.clear_rtv->Release(); d.clear_rtv = nil }
		if d.clear_tex != nil { d.clear_tex->Release(); d.clear_tex = nil }
		d.clear_size = {}
		if fault_hit(.Damage_Clear) || !d3d_damage_texture(r, need, &d.clear_tex, &d.clear_rtv) { return false }
		d.clear_size = need
	}
	r.ctx->ClearRenderTargetView(d.clear_rtv, &d.clear)
	for rc in d.rects[:d.count] {
		box := d3d11.BOX{left = 0, top = 0, front = 0, right = u32(rc.x1 - rc.x0), bottom = u32(rc.y1 - rc.y0), back = 1}
		r.ctx->CopySubresourceRegion(r.frame_tex, 0, u32(rc.x0), u32(rc.y0), 0, d.clear_tex, 0, &box)
	}
	return true
}

// Copies the whole kept target to `frame_tex` (full present or offscreen target).
@(private)
d3d_damage_show_full :: proc(r: ^Renderer, frame_tex: ^d3d11.ITexture2D) {
	if frame_tex == nil || r.damage.target == nil { return }
	size := r.size
	if r.swapchain != nil { size = {min(size.x, r.buffer_size.x), min(size.y, r.buffer_size.y)} }
	if size.x <= 0 || size.y <= 0 { return }
	box := d3d11.BOX{left = 0, top = 0, front = 0, right = u32(size.x), bottom = u32(size.y), back = 1}
	r.ctx->CopySubresourceRegion(frame_tex, 0, 0, 0, 0, r.damage.target, 0, &box)
}

// The target, composed: copies only the dirty rects to the swap chain back buffer when Present1 will present them
// partially (skipping the copy altogether when the present will be skipped), else copies the whole target.
@(private)
d3d_damage_show :: proc(r: ^Renderer, frame_tex: ^d3d11.ITexture2D) {
	r.damage.copied_partial = false
	if frame_tex == nil || r.damage.target == nil { return }
	if r.swapchain != nil && r.damage.skip_present && r.swap_retired == nil { return }
	if r.swapchain != nil && r.damage.have_region && r.present.presented_full && r.swap_retired == nil && r.damage.count > 0 {
		bounds := present_damage_bounds(r)
		if bounds.x > 0 && bounds.y > 0 {
			copied := false
			for rc in r.damage.rects[:r.damage.count] {
				c := clamp_rect(rc, bounds)
				if rect_empty(c) { continue }
				box := d3d11.BOX{left = u32(c.x0), top = u32(c.y0), front = 0, right = u32(c.x1), bottom = u32(c.y1), back = 1}
				r.ctx->CopySubresourceRegion(frame_tex, 0, u32(c.x0), u32(c.y0), 0, r.damage.target, 0, &box)
				copied = true
			}
			if copied {
				r.damage.copied_partial = true
				return
			}
		}
	}
	d3d_damage_show_full(r, frame_tex)
}

// Exchanges the kept target with the one a frame is drawn into on the side (damage.odin: verify).
@(private)
d3d_damage_side_swap :: proc(r: ^Renderer) {
	d := &r.damage
	d.target, d.side_target = d.side_target, d.target
	d.target_rtv, d.side_rtv = d.side_rtv, d.target_rtv
	d.target_size, d.side_size = d.side_size, d.target_size
	d.target_ready, d.side_ready = d.side_ready, d.target_ready
}

// A read-back of a whole texture of the frame's size and format (the offscreen image, the kept target), tightly packed:
// size.x * size.y * frame_texel_bytes bytes, B8G8R8A8 or four halves. nil on failure.
@(private)
d3d_read_texture :: proc(r: ^Renderer, tex: ^d3d11.ITexture2D, allocator := context.allocator) -> []u8 {
	if tex == nil { return nil }
	half := frame_is_half(r)
	bpp := frame_texel_bytes(r)
	staging: ^d3d11.ITexture2D
	r.device->CreateTexture2D(&{
		Width = u32(r.size.x), Height = u32(r.size.y), MipLevels = 1, ArraySize = 1, Format = half ? .R16G16B16A16_FLOAT : .B8G8R8A8_TYPELESS,
		SampleDesc = {Count = 1}, Usage = .STAGING, CPUAccessFlags = {.READ},
	}, nil, &staging)
	if staging == nil { return nil }
	defer staging->Release()
	r.ctx->CopyResource(staging, tex)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if win.FAILED(r.ctx->Map(staging, 0, .READ, {}, &mapped)) { return nil }
	defer r.ctx->Unmap(staging, 0)
	out := make([]u8, r.size.x * r.size.y * bpp, allocator)
	for y in 0 ..< r.size.y {
		row := mem.slice_ptr((^u8)(uintptr(mapped.pData) + uintptr(y * int(mapped.RowPitch))), r.size.x * bpp)
		copy(out[y * r.size.x * bpp:], row)
	}
	return out
}

// A frame nothing was submitted for: the clear frame_begin deferred, and what the next region starts from is behind.
@(private)
d3d_damage_finish_clear :: proc(r: ^Renderer) {
	d := &r.damage
	if !d.have_clear { return }
	d.have_clear = false
	d.target_ready = false
	if r.rtv != nil { r.ctx->ClearRenderTargetView(r.rtv, &d.clear) }
}

}   // when !USE_WGPU
