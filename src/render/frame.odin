#+build windows
package render

@(require) import "base:runtime"
@(require) import "core:fmt"
@(require) import "core:mem"
@(require) import "vendor:directx/d3d11"

// Direct3D 11 frame submission (d3d_frame_submit) and the bind / target / op / pass helpers it uses. Built only for the
// Direct3D backend (`USE_D3D11`, Windows); the shared filter data (Pass_Constants, blur_taps, the precision setters)
// lives in filter.odin and the wgpu frame submission in wgpu_frame.odin.
when USE_D3D11 {

// Draws one frame: every batch in the order it was recorded (draw calls into the frame or a layer, clears, copies,
// filter passes). Pooled targets are handed back to the pool afterwards.
d3d_frame_submit :: proc(r: ^Renderer, f: Frame_Data) {
	defer recycle_targets(r)
	r.stats = {insts = len(f.insts), clip_points = len(f.points)}
	// Resolve this frame's damage region (damage.odin, damage_d3d.odin). A frame with a region composes into the kept target,
	// which is then copied to the frame's own. A partial frame keeps the target's content outside the region; the deferred
	// clear (frame_begin) is done per rectangle below. A full frame clears the whole target now.
	region := damage_resolve(r, f)
	composing := region && r.rtv != nil && d3d_damage_ensure_target(r)
	// (no clear left for it: the mode was turned on after frame_begin, which cleared the frame's own target)
	partial := composing && r.damage.target_ready && r.damage.have_clear && !damage_frame_reads_itself(f)
	if !composing { r.damage.target_ready = false }   // what is drawn goes past it
	r.damage.have_region = partial
	r.damage.skip_present = damage_skips_present(r, partial)
	frame_rtv, frame_tex := r.rtv, r.frame_tex
	if composing { r.rtv, r.frame_tex = r.damage.target_rtv, r.damage.target }
	kept := true   // the target ends this frame holding all of it: a frame that stops halfway, or a region not cleared, leaves it behind
	defer if composing {
		r.rtv, r.frame_tex = frame_rtv, frame_tex
		if !r.damage.side { d3d_damage_show(r, frame_tex) }
		r.damage.target_ready = kept
	}
	if (r.damage.have_clear || composing) && !partial && r.rtv != nil {
		r.damage.have_clear = false
		c := r.damage.clear
		r.ctx->ClearRenderTargetView(r.rtv, &c)
	}
	if r.lost || len(f.batches) == 0 || (len(f.insts) == 0 && len(f.ops) == 0 && len(f.replays) == 0) {
		// a partial frame with a deferred clear and nothing to draw still clears its region (a caret turning off)
		if partial && r.damage.have_clear { kept = d3d_clear_region(r); r.damage.have_clear = false }
		return
	}
	timed := GPU_TIMING || r.gpu_timing || r.prof.on
	if timed { gpu_timing_begin(r) }
	defer if timed { gpu_timing_end(r) }
	// images updated since their last draw: rebuild their mip chains first
	for &td in r.textures {
		if td.tex == nil { continue }
		if td.unfilled { zero_unfilled(r, &td) }
		if td.mips_dirty { r.ctx->GenerateMips(td.view); td.mips_dirty = false }
	}
	plan_f := d3d_ensure_depth(r, r.size) ? depth_plan_build(&r.depth, f) : f
	r.stats.opaque_insts = r.depth.opaque_count
	table_bytes := upload_structured(r, &r.xform_buf, &r.xform_view, &r.xform_cap, raw_data(plan_f.xforms), len(plan_f.xforms), size_of(Xform_Data))
	table_bytes += upload_structured(r, &r.clip_buf, &r.clip_view, &r.clip_cap, raw_data(plan_f.clips), len(plan_f.clips), size_of(Clip_Data))
	table_bytes += upload_structured(r, &r.points_buf, &r.points_view, &r.points_cap, raw_data(plan_f.points), len(plan_f.points), size_of([2]f32))
	table_bytes += upload_structured(r, &r.grads_buf, &r.grads_view, &r.grads_cap, raw_data(plan_f.grads), len(plan_f.grads), size_of([4]f32))
	if len(plan_f.apps) > 0 { table_bytes += upload_structured(r, &r.app_params_buf, &r.app_params_view, &r.app_params_cap, raw_data(plan_f.app_params), len(plan_f.app_params), size_of([4]f32)) }
	inst_up, inst_bytes, ok_inst := d3d_upload_instances(r, plan_f.insts)
	if !ok_inst { kept = false; return }
	r.stats.insts_uploaded = inst_up
	r.stats.inst_bytes = inst_bytes
	r.stats.table_bytes = table_bytes
	r.stats.upload_bytes = inst_bytes + table_bytes
	profile_step(r, .Upload, 0, 0, 0, r.stats.upload_bytes)

	bind_main(r)
	slug_frame := frame_has_slug(plan_f)
	has_slug := slug_frame && slug_pipeline_ensure(r)
	if has_slug { slug_bind_inputs(r, plan_f) }
	if slug_frame && !has_slug { r.slug.ready = false }   // no Slug shaders: its runs are skipped (draw_batch_split), the rest is drawn
	write_replay(r, nil, false)
	if r.prof.cur != nil && r.rtv != nil && r.swapchain != nil && !composing {
		// first use of the back buffer, alone: the compositor may still hold it, and the draw that touches it first
		// would otherwise carry that wait. The frame's own clear color again: it changes nothing.
		r.ctx->ClearRenderTargetView(r.rtv, &r.damage.clear)
		profile_step(r, .Acquire, r.size.x, r.size.y, r.size.x * r.size.y, r.size.x * r.size.y * 4)
	}
	// a partial frame clears only its region
	if partial && r.damage.have_clear { r.damage.have_clear = false; kept = d3d_clear_region(r) }
	s := D3d_Submit{cur = -1, page = -1, has_slug = has_slug, bound = -1, bound_image = -1, bound_backdrop = -1, dual_frame = plan_f.subpixel && d3d_dual_ensure(r)}
	frame_walk(r, &s, plan_f, partial, slug_frame)
	walk_flush(r, &s)
	unbind_inputs(r)
	if has_slug {
		slug_select(r, false)
		slug_unbind_inputs(r)
	}
	r.ctx->OMSetDepthStencilState(r.ds_none, 0)
	r.ctx->OMSetBlendState(r.blend, nil, ~u32(0))
}

// Ensures a D32_FLOAT depth target of `size` exists for target-0 depth passes.
@(private)
d3d_ensure_depth :: proc(r: ^Renderer, size: [2]int) -> bool {
	if size.x <= 0 || size.y <= 0 || r.device == nil || r.ds_opaque == nil || r.ds_translucent == nil { return false }
	if r.depth_dsv != nil && r.depth_size == size { return true }
	if r.depth_dsv != nil { r.depth_dsv->Release(); r.depth_dsv = nil }
	if r.depth_tex != nil { r.depth_tex->Release(); r.depth_tex = nil }
	r.depth_size = {}
	if hr_failed(r.device->CreateTexture2D(&{
		Width = u32(size.x), Height = u32(size.y), MipLevels = 1, ArraySize = 1, Format = .D32_FLOAT,
		SampleDesc = {Count = 1}, Usage = .DEFAULT, BindFlags = {.DEPTH_STENCIL},
	}, nil, &r.depth_tex)) || r.depth_tex == nil { return false }
	if hr_failed(r.device->CreateDepthStencilView(r.depth_tex, nil, &r.depth_dsv)) || r.depth_dsv == nil {
		r.depth_tex->Release(); r.depth_tex = nil
		return false
	}
	r.depth_size = size
	return true
}

// The frame's instances, page by page (D3D11_BUFFER_BYTES_MAX each: what every device can make, and a size that fits
// ByteWidth). Uses a DEFAULT vertex buffer updated in dirty byte ranges via UpdateSubresource so unchanged ranges are
// skipped (inst_diff.odin). A page no frame used for a while is released (shrink_due).
@(private)
d3d_upload_instances :: proc(r: ^Renderer, insts: []Rect_Inst) -> (uploaded: int, bytes: int, ok: bool) {
	if r.inst_page <= 0 { r.inst_page = elements_within(D3D11_BUFFER_BYTES_MAX, size_of(Rect_Inst)) }
	page := r.inst_page
	pages := pages_for(len(insts), page)
	if len(r.inst_pages) < pages { runtime.resize(&r.inst_pages, pages) }
	for &p, k in r.inst_pages {
		part := k < pages ? insts[k * page:min(len(insts), (k + 1) * page)] : nil
		if p.buf != nil && shrink_due(p.cap, len(part), &p.low) {
			p.buf->Release()
			p.buf, p.cap = nil, 0
			delete(p.shadow)
			p.shadow = nil
		}
		if len(part) == 0 { continue }
		if p.buf == nil || len(part) > p.cap {
			if p.buf != nil { p.buf->Release(); p.buf = nil }
			p.cap = min(max(len(part), p.cap * 2, INST_CAP_MIN), page)
			if fault_hit(.Create_Buffer) || hr_failed(r.device->CreateBuffer(&{ByteWidth = u32(p.cap * size_of(Rect_Inst)), Usage = .DEFAULT, BindFlags = {.VERTEX_BUFFER}}, nil, &p.buf)) {
				p.buf, p.cap = nil, 0
				clear(&p.shadow)
				return 0, 0, false
			}
			clear(&p.shadow)
		}
		inst_diff_ranges(p.shadow[:], part, &r.inst_diff_tmp)
		if len(r.inst_diff_tmp) == 0 { continue }
		if fault_hit(.Map) { return 0, 0, false }   // keeps lifecycle fault injection coverage for instance uploads
		for rng in r.inst_diff_tmp {
			cnt := rng[1] - rng[0]
			off := rng[0] * size_of(Rect_Inst)
			b := cnt * size_of(Rect_Inst)
			box := d3d11.BOX{left = u32(off), top = 0, front = 0, right = u32(off + b), bottom = 1, back = 1}
			r.ctx->UpdateSubresource(p.buf, 0, &box, &part[rng[0]], 0, 0)
			uploaded += cnt
			bytes += b
		}
		inst_shadow_commit(&p.shadow, part, r.inst_diff_tmp[:])
	}
	for len(r.inst_pages) > pages && r.inst_pages[len(r.inst_pages) - 1].buf == nil {
		last := pop(&r.inst_pages)
		delete(last.shadow)
	}
	return uploaded, bytes, true
}

// Binds the page of the frame's instances that holds `first`: its place in that page, and how many of the `count`
// instances from it the page holds.
@(private)
d3d_bind_page :: proc(r: ^Renderer, s: ^D3d_Submit, first, count: int) -> (at, n: int, ok: bool) {
	p: int
	p, at, n = page_run(first, count, max(r.inst_page, 1))
	if p >= len(r.inst_pages) || r.inst_pages[p].buf == nil { return }
	if p != s.page {
		s.page = p
		stride, offset := u32(size_of(Rect_Inst)), u32(0)
		r.ctx->IASetVertexBuffers(0, 1, &r.inst_pages[p].buf, &stride, &offset)
	}
	return at, n, true
}

// What is bound while a frame is drawn (frame_walk).
@(private)
D3d_Submit :: struct {
	cur:         int,     // the target of the draw calls
	drawing:     bool,    // profile: a run of draw calls into `cur` is open
	has_slug:    bool,    // the Slug shaders are there and their inputs bound
	bound, bound_image, bound_backdrop: Texture,
	replacing:   bool,    // the blend state of FLAG_BLEND composites is bound (or opaque depth pass)
	depth_mode:  Depth_Mode,
	bound_replay: int,    // the Replay in b2 (0: immediate instances, identity)
	retained_vb: bool,    // the retained instance heap is the bound vertex buffer
	page:        int,     // else the page of the frame's instances bound (-1: none)
	dual_frame:  bool,    // text is blended per channel in the frame's own target
	dual:        bool,    // ... and that is the target of the draw calls
	dual_bound:  bool,    // its shader and blend state are bound
}

// The shader and the blend state that blend per channel: the first frame that wants them makes them. Without them the text of
// the frame is averaged by the usual shader.
@(private)
d3d_dual_ensure :: proc(r: ^Renderer) -> bool {
	if r.ps_dual != nil { return true }
	if r.dual_failed { return false }
	code, blob, ok := shader_code(.Rect_Dual_PS)
	if ok {
		defer shader_code_done(blob)
		r.device->CreatePixelShader(raw_data(code), uint(len(code)), nil, &r.ps_dual)
	}
	bd := d3d11.BLEND_DESC{}
	bd.RenderTarget[0] = {
		BlendEnable = true,
		SrcBlend = .SRC1_COLOR, DestBlend = .INV_SRC1_COLOR, BlendOp = .ADD,
		SrcBlendAlpha = .ONE, DestBlendAlpha = .INV_SRC_ALPHA, BlendOpAlpha = .ADD,
		RenderTargetWriteMask = u8(d3d11.COLOR_WRITE_ENABLE_ALL),
	}
	r.device->CreateBlendState(&bd, &r.blend_dual)
	if r.ps_dual == nil || r.blend_dual == nil {
		fmt.eprintln("render: the shader of text per colour stripe was refused by the device")
		r.dual_failed = true
		return false
	}
	return true
}

// Per channel for what is drawn next, or not: the usual pixel shader of the pipeline `slug` says otherwise.
@(private)
d3d_dual_select :: proc(r: ^Renderer, s: ^D3d_Submit, on: bool) {
	if on == s.dual_bound { return }
	s.dual_bound = on
	r.ctx->PSSetShader(on ? r.ps_dual : (r.slug.on ? r.slug.ps : r.ps), nil, 0)
	r.ctx->OMSetBlendState(on ? r.blend_dual : (s.replacing ? r.blend_replace : r.blend), nil, ~u32(0))
}

// profile: the run of draw calls into the target ends here.
@(private)
walk_flush :: proc(r: ^Renderer, s: ^D3d_Submit) {
	if s.drawing { profile_step(r, s.cur == 0 ? .Draw_Frame : .Draw_Layer, 0, 0, 0, 0); s.drawing = false }
}

@(private)
walk_heap_ready :: proc(r: ^Renderer) -> bool { return r.heaps[.Insts].buf != nil }

@(private)
walk_op :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, op: ^Op) -> (rebound: bool) {
	walk_flush(r, s)
	if !run_op(r, f, op) { return false }
	// a filter pass replaced the pipeline and the target
	bind_main(r)
	if s.has_slug { slug_bind_inputs(r, f) }
	s.retained_vb = false
	s.page = -1   // (bind_main bound no page)
	s.replacing = false
	s.depth_mode = .None
	s.dual_bound = false
	return true
}

@(private)
walk_target :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, target: int, want_depth: bool) -> (ok: bool, size: [2]int, origin: [2]f32) {
	walk_flush(r, s)
	s.cur = target
	s.dual = s.dual_frame && target == 0
	ok, size, origin = bind_target(r, f, target, want_depth)
	s.bound, s.bound_image, s.bound_backdrop = -1, -1, -1
	profile_target_change(r)
	return
}

@(private)
walk_bind :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, b: Batch, mode: Depth_Mode, rc: [4]i32) {
	if (b.replay > 0) != s.retained_vb {
		s.retained_vb = b.replay > 0
		s.page = -1   // (the frame's own: walk_draw binds the page each run is in)
		if s.retained_vb {
			stride, offset := u32(size_of(Rect_Inst)), u32(0)
			r.ctx->IASetVertexBuffers(0, 1, &r.heaps[.Insts].buf, &stride, &offset)
		}
	}
	if b.replay != s.bound_replay {
		s.bound_replay = b.replay
		write_replay(r, b.replay > 0 ? &f.replays[b.replay - 1] : nil, b.replay > 0)
	}
	if b.tex != s.bound || b.image != s.bound_image || b.backdrop != s.bound_backdrop {
		views := [2]^d3d11.IShaderResourceView{texture_view(r, b.tex), texture_view(r, b.image)}
		r.ctx->PSSetShaderResources(0, 2, &views[0])
		bd := texture_view(r, b.backdrop)
		r.ctx->PSSetShaderResources(5, 1, &bd)
		s.bound, s.bound_image, s.bound_backdrop = b.tex, b.image, b.backdrop
	}
	if mode != s.depth_mode {
		s.depth_mode = mode
		switch mode {
		case .None:        r.ctx->OMSetDepthStencilState(r.ds_none, 0)
		case .Opaque:      r.ctx->OMSetDepthStencilState(r.ds_opaque, 0)
		case .Translucent: r.ctx->OMSetDepthStencilState(r.ds_translucent, 0)
		}
	}
	want_replace := b.backdrop != 0 || mode == .Opaque
	if want_replace != s.replacing {
		d3d_dual_select(r, s, false)
		s.replacing = want_replace
		r.ctx->OMSetBlendState(s.replacing ? r.blend_replace : r.blend, nil, ~u32(0))
	}
	sc := d3d11.RECT{left = rc[0], top = rc[1], right = rc[2], bottom = rc[3]}
	r.ctx->RSSetScissorRects(1, &sc)
}

@(private)
walk_draw_app :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, b: Batch) { d3d_draw_app(r, s, f, b); s.dual_bound = false }

// `slug`: with the Slug shaders (their runs are skipped when there are none).
@(private)
walk_draw :: proc(r: ^Renderer, s: ^D3d_Submit, slug: bool, first, count: int) {
	if count <= 0 || (slug && !r.slug.ready) { return }
	slug_select(r, slug)
	d3d_dual_select(r, s, s.dual && !s.replacing && !slug)
	if slug { r.stats.slug_insts += count }
	if s.retained_vb {
		r.stats.draw_calls += 1
		r.ctx->DrawInstanced(QUAD_VERTICES, u32(count), 0, u32(first))
		return
	}
	first, count := first, count
	for count > 0 {
		at, n, ok := d3d_bind_page(r, s, first, count)
		if !ok { return }
		r.stats.draw_calls += 1
		r.ctx->DrawInstanced(QUAD_VERTICES, u32(n), 0, u32(at))
		first, count = first + n, count - n
	}
}

@(private)
walk_drawn :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, b: Batch, bi: int, rc: [4]i32) {
	s.drawing = true
	if !r.prof.detail || r.prof.cur == nil { return }
	d := Gpu_Step_Rec{batch = i32(bi), insts = i32(b.count), scissor = rc}
	if b.replay > 0 {
		d.kinds = GPU_KINDS_RETAINED
	} else if b.first + b.count <= len(f.insts) {
		for inst in f.insts[b.first:][:b.count] { d.kinds |= 1 << u32(inst.use_tex); d.flags |= inst.flags }
	}
	profile_step(r, s.cur == 0 ? .Draw_Frame : .Draw_Layer, 0, 0, 0, 0, d)
	s.drawing = false
}

// Fixed state of the instanced-quad pipeline (rect.wgsl).
@(private)
bind_main :: proc(r: ^Renderer) {
	r.ctx->RSSetState(r.raster)
	r.ctx->OMSetBlendState(r.blend, nil, ~u32(0))
	r.ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	r.ctx->IASetInputLayout(r.layout)
	r.ctx->VSSetShader(r.vs, nil, 0)
	r.ctx->VSSetConstantBuffers(0, 1, &r.globals)
	r.ctx->VSSetConstantBuffers(2, 1, &r.replay_cb)
	r.ctx->VSSetShaderResources(2, 1, &r.xform_view)
	r.ctx->PSSetShader(r.ps, nil, 0)
	r.ctx->PSSetConstantBuffers(0, 1, &r.globals)   // the pixel shader reads the corner shape and the target origin
	r.ctx->PSSetConstantBuffers(2, 1, &r.replay_cb)
	samplers := [4]^d3d11.ISamplerState{r.sampler, r.sampler_img, r.sampler_wrap, r.sampler_border}
	r.ctx->PSSetSamplers(0, 4, &samplers[0])
	tables := [2]^d3d11.IShaderResourceView{r.clip_view, r.points_view}
	r.ctx->PSSetShaderResources(3, 2, &tables[0])
	// heaps no picture used yet are bound as a 1-element placeholder: the shader declares them, the debug layer reports
	// every draw with an unbound slot (costly), and reads of nothing return zeros anyway
	heap_view :: proc(r: ^Renderer, k: Heap_Kind) -> ^d3d11.IShaderResourceView {
		if r.heaps[k].view != nil { return r.heaps[k].view }
		if r.heaps[k].buf == nil { heap_grow(r, k, 1) }
		return r.heaps[k].view
	}
	slots := heap_view(r, .Slots)
	r.ctx->VSSetShaderResources(7, 1, &slots)
	retained := [5]^d3d11.IShaderResourceView{r.grads_view, slots, heap_view(r, .Clips), heap_view(r, .Points), heap_view(r, .Grads)}
	r.ctx->PSSetShaderResources(6, 5, &retained[0])
	r.slug.on = false
}

// Textures a step reads (t0, t1, t5) are unbound before another step writes one of them.
@(private)
unbind_inputs :: proc(r: ^Renderer) {
	none := [2]^d3d11.IShaderResourceView{}
	r.ctx->PSSetShaderResources(0, 2, &none[0])
	r.ctx->PSSetShaderResources(5, 1, &none[0])
}

// Makes `target` (0 = the frame, k = layers[k - 1]) the render target: viewport, origin in the constant buffer.
@(private)
bind_target :: proc(r: ^Renderer, f: Frame_Data, target: int, want_depth := false) -> (ok: bool, size: [2]int, origin: [2]f32) {
	rtv := r.rtv
	size = r.size
	space := r.space
	if target > 0 {
		if target > len(f.layers) { return }
		ly := f.layers[target - 1]
		if int(ly.tex) <= 0 || int(ly.tex) >= len(r.textures) || r.textures[int(ly.tex)].rtv == nil { return }
		rtv, size, origin, space = r.textures[int(ly.tex)].rtv, ly.size, ly.origin, ly.space
	}
	unbind_inputs(r)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if fault_hit(.Map) || hr_failed(r.ctx->Map(r.globals, 0, .WRITE_DISCARD, {}, &mapped)) { return false, {}, {} }   // (a device gone: frame_end finds out)
	(^Globals)(mapped.pData)^ = target_globals(r, size, origin, space)
	r.ctx->Unmap(r.globals, 0)
	r.stats.const_bytes += size_of(Globals)
	r.stats.upload_bytes += size_of(Globals)
	vp := d3d11.VIEWPORT{0, 0, f32(size.x), f32(size.y), 0, 1}
	r.ctx->RSSetViewports(1, &vp)
	target_rtv := rtv
	dsv := (want_depth && target == 0 && r.depth_dsv != nil) ? r.depth_dsv : nil
	if dsv != nil { r.ctx->ClearDepthStencilView(dsv, {.DEPTH}, 1.0, 0) }
	r.ctx->OMSetRenderTargets(1, &target_rtv, dsv)
	return true, size, origin
}

// Runs a non-draw step. Returns true when it changed the pipeline (a filter pass).
@(private)
run_op :: proc(r: ^Renderer, f: Frame_Data, op: ^Op) -> bool {
	valid :: proc(r: ^Renderer, t: Texture) -> bool { return int(t) > 0 && int(t) < len(r.textures) && r.textures[int(t)].tex != nil }
	switch op.kind {
	case .Clear:
		if !valid(r, op.dst) || r.textures[int(op.dst)].rtv == nil { return false }
		zero := [4]f32{}
		r.ctx->ClearRenderTargetView(r.textures[int(op.dst)].rtv, &zero)
		td := r.textures[int(op.dst)]
		profile_step(r, .Clear, td.w, td.h, td.w * td.h, td.w * td.h * texture_bpp(r, op.dst))
	case .Copy:
		if !valid(r, op.dst) { return false }
		src := r.frame_tex
		lim := r.size
		if op.source > 0 {
			if op.source > len(f.layers) || !valid(r, f.layers[op.source - 1].tex) { return false }
			src = r.textures[int(f.layers[op.source - 1].tex)].tex
			lim = f.layers[op.source - 1].size
		}
		if src == nil { return false }
		d := r.textures[int(op.dst)]
		x0, y0 := clamp(op.box[0], 0, i32(lim.x)), clamp(op.box[1], 0, i32(lim.y))
		x1, y1 := clamp(op.box[2], x0, i32(lim.x)), clamp(op.box[3], y0, i32(lim.y))
		x1, y1 = min(x1, x0 + i32(d.w)), min(y1, y0 + i32(d.h))
		if x1 <= x0 || y1 <= y0 { return false }
		box := d3d11.BOX{left = u32(x0), top = u32(y0), front = 0, right = u32(x1), bottom = u32(y1), back = 1}
		r.ctx->CopySubresourceRegion(d.tex, 0, 0, 0, 0, src, 0, &box)
		px := int(x1 - x0) * int(y1 - y0)
		profile_step(r, .Copy, int(x1 - x0), int(y1 - y0), px, px * 2 * max(texture_bpp(r, op.dst), 4))
	case .Pass:
		run_pass(r, &op.pass)
		return true
	case .Mips:
		if !valid(r, op.dst) || r.textures[int(op.dst)].view == nil || !r.textures[int(op.dst)].mips { return false }
		r.ctx->GenerateMips(r.textures[int(op.dst)].view)
	case .Read:
		if op.source <= 0 || op.source > len(f.layers) || !valid(r, f.layers[op.source - 1].tex) { readback_copy(r, u32(op.readback), nil, {}, .Linear); return false }
		ly := f.layers[op.source - 1]
		readback_copy(r, u32(op.readback), r.textures[int(ly.tex)].tex, op.box, ly.space)
	}
	return false
}

// A filter pass writes its region and a ring of one transparent texel past its right and bottom edges, and reads its
// sources no further than that ring: no clear of the whole texture is needed (texels further away keep whatever an
// earlier user of the pooled texture left, and are never read).
@(private)
run_pass :: proc(r: ^Renderer, p: ^Pass) {
	t := int(p.dst.tex)
	if t <= 0 || t >= len(r.textures) || r.textures[t].rtv == nil || p.dst.size.x <= 0 || p.dst.size.y <= 0 { return }
	dtd := r.textures[t]
	unbind_inputs(r)
	rtv := dtd.rtv
	r.ctx->OMSetRenderTargets(1, &rtv, nil)
	profile_target_change(r)
	w, h := min(p.dst.size.x + 1, dtd.w), min(p.dst.size.y + 1, dtd.h)
	vp := d3d11.VIEWPORT{0, 0, f32(w), f32(h), 0, 1}
	r.ctx->RSSetViewports(1, &vp)
	rc := d3d11.RECT{0, 0, i32(w), i32(h)}
	r.ctx->RSSetScissorRects(1, &rc)

	mapped: d3d11.MAPPED_SUBRESOURCE
	if fault_hit(.Map) || hr_failed(r.ctx->Map(r.fx_constants, 0, .WRITE_DISCARD, {}, &mapped)) { return }   // (a device gone: frame_end finds out)
	(^Pass_Constants)(mapped.pData)^ = pass_constants(r, p)
	r.ctx->Unmap(r.fx_constants, 0)

	r.ctx->OMSetBlendState(r.blend_replace, nil, ~u32(0))
	r.ctx->IASetInputLayout(nil)
	r.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	r.ctx->VSSetShader(r.fx_vs, nil, 0)
	r.ctx->PSSetShader(r.fx_ps, nil, 0)
	r.ctx->PSSetConstantBuffers(1, 1, &r.fx_constants)
	r.ctx->PSSetSamplers(0, 1, &r.sampler_border)
	views := [2]^d3d11.IShaderResourceView{texture_view(r, p.src.tex), texture_view(r, p.src2.tex)}
	r.ctx->PSSetShaderResources(0, 2, &views[0])
	r.ctx->Draw(FULLSCREEN_VERTICES, 0)
	unbind_inputs(r)
	if r.prof.cur != nil {
		kind: Gpu_Step
		switch p.mode {
		case .Color, .Lut: kind = .Color   // (both pointwise colour passes)
		case .Blur, .Kawase_Down, .Kawase_Up: kind = .Blur
		case .Downsample: kind = .Downsample
		case .Shadow: kind = .Shadow
		case .Mask: kind = .Mask
		}
		px := w * h
		bytes := px * texture_bpp(r, p.dst.tex) + p.src.size.x * p.src.size.y * texture_bpp(r, p.src.tex)
		if p.src2.tex != 0 { bytes += p.src2.size.x * p.src2.size.y * texture_bpp(r, p.src2.tex) }
		profile_step(r, kind, w, h, px, bytes)
	}
}

}   // when USE_D3D11
