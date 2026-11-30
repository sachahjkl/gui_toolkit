package render

import "base:runtime"
import "core:fmt"
import "core:sync"
import "core:time"
import "vendor:wgpu"

// WebGPU backend: frames. See wgpu_core.odin for the overview.

@(private)
align_up :: proc(n, a: int) -> int { return (n + a - 1) / a * a }

// bytesPerRow of a texture to buffer copy is a multiple of this.
@(private) COPY_ROW_ALIGN_BYTES :: 256
// Polls for a buffer map that a blocking read waits for, before it gives up.
@(private) READBACK_WAIT_MAX_TRIES :: 10000
// A first frame longer than this is reported when FXC compiled its shaders.
@(private) FXC_SLOW_FIRST_FRAME_MS :: 1000
// Entries of the constants arena beyond one per batch and replay.
@(private) ARENA_SPARE_ENTRIES :: 4
@(private) ARENA_MIN_BYTES :: 64 << 10

// The frame target for this frame: the next texture of the swap chain (blocks until the presentation engine has one, which
// is what bounds the frame latency). false: there is none now (window hidden, surface lost); skip the frame.
@(private)
wgpu_ensure_frame :: proc(r: ^Renderer) -> bool {
	g := &r.wg
	if g.frame_rtv != nil { return true }
	if r.lost || g.surface == nil || fault_hit(.Acquire) { return false }   // (lost: SurfaceGetCurrentTexture ends the process on a device gone)
	if !g.configured { wgpu_configure_surface(r) }
	for _ in 0 ..< 2 {
		t_acq := time.tick_now()
		st := wgpu_acquire(r)
		if wgpu_trace() { fmt.eprintfln("wgpu: acquire %v after %.2f ms", st.status, time.duration_milliseconds(time.tick_since(t_acq))) }
		#partial switch st.status {
		case .SuccessOptimal, .SuccessSuboptimal:
			g.frame_tex = st.texture
			g.frame_rtv = wgpu.TextureCreateView(g.frame_tex, &{
				format = g.view_format, dimension = ._2D, mipLevelCount = 1, arrayLayerCount = 1, aspect = .All,
			})
			if g.frame_rtv == nil {
				wgpu.TextureRelease(g.frame_tex)
				g.frame_tex = nil
				return false
			}
			if st.status == .SuccessSuboptimal { g.configured = false }
			return true
		case .Outdated, .Lost:
			if st.texture != nil { wgpu.TextureRelease(st.texture) }
			wgpu_configure_surface(r)
		case .Error:
			if st.texture != nil { wgpu.TextureRelease(st.texture) }
			r.lost = true
			return false
		case:
			if st.texture != nil { wgpu.TextureRelease(st.texture) }
			return false
		}
	}
	return false
}

@(private)
wgpu_frame_begin :: proc(r: ^Renderer, clear: [4]f32) {
	g := &r.wg
	wgpu_lost_poll(r)
	if r.lost && !recover(r) { return }
	c := clear
	if r.space == .Srgb && c.a > 0 {
		for k in 0 ..< 3 { c[k] = linear_to_srgb(c[k] / c.a) * c.a }
	}
	g.clear = {f64(c.r), f64(c.g), f64(c.b), f64(c.a)}
	g.clear_pending = true
	// (the frames went opaque or translucent: the surface's alpha mode follows, before its texture of this frame is taken)
	// (asked only at a change: the surface's modes are a call to the driver)
	opaque := frame_opaque(clear)
	turned := opaque != r.opaque_frames
	r.opaque_frames = opaque
	if g.surface != nil && (wgpu_pick_present_mode(r) != g.present_mode || (turned && g.configured && wgpu_surface_alpha(r) != g.alpha_mode)) { wgpu_configure_surface(r) }
	t0 := time.tick_now()
	wgpu_ensure_frame(r)
	g.cpu.begin += time.duration_milliseconds(time.tick_since(t0))
}

@(private)
wgpu_wait_for_frame :: proc(r: ^Renderer, timeout_ms := FRAME_WAIT_TIMEOUT_MS) -> bool {
	return wgpu_wait_frame(r, timeout_ms)
}

// A pass over the whole frame target that only clears it (a frame that drew nothing). A surface that cannot be copied
// from (GL's: wgpu_configure_surface) has the kept target cleared and drawn to it instead, as every frame of it is: the
// kept target then holds what the window shows, and a capture of this frame has its source (wgpu_frame_end).
@(private)
wgpu_clear_frame :: proc(r: ^Renderer) {
	g := &r.wg
	g.clear_pending = false
	if g.frame_rtv == nil { return }
	through := g.surface != nil && !g.surface_copy && wgpu_damage_ensure_target(r)
	s := Submit{r = r, enc = wgpu.DeviceCreateCommandEncoder(g.device)}
	att := wgpu.RenderPassColorAttachment{view = through ? g.damage_view : g.frame_rtv, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, loadOp = .Clear, storeOp = .Store, clearValue = g.clear}
	pass := wgpu.CommandEncoderBeginRenderPass(s.enc, &{colorAttachmentCount = 1, colorAttachments = &att})
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
	if through { wgpu_damage_blit_to_surface(r, &s) }   // (sets damage_ready: the kept target is the frame now)
	cb := wgpu.CommandEncoderFinish(s.enc)
	wgpu_submit(r, cb)
	wgpu.CommandBufferRelease(cb)
	wgpu.CommandEncoderRelease(s.enc)
	for bg in s.groups { wgpu.BindGroupRelease(bg) }
	for v in s.views { wgpu.TextureViewRelease(v) }
	delete(s.groups); delete(s.views)
}

////////////////////////////////
// frame_submit

// Per-submit scratch state shared by the helpers below.
@(private)
Submit :: struct {
	r:      ^Renderer,
	f:      ^Frame_Data,
	enc:    wgpu.CommandEncoder,
	pass:   wgpu.RenderPassEncoder,
	bg0:    wgpu.BindGroup,
	groups: [dynamic]wgpu.BindGroup,   // texture bind groups of this submit, released after it
	views:  [dynamic]wgpu.TextureView, // temporary views (mip levels)
	timed:  bool,                      // GPU time is measured (wgpu_profile.odin)
	dual:   bool,                      // the target blends text per colour stripe (Frame_Data.subpixel)
	pass_kind: Gpu_Step,               // what the open pass is, for the profile
	replay_off: [dynamic]u32,          // arena offset of each replay's constants (index 0: immediate instances); ~0 = not yet written
	// partial redraw (damage_wgpu.odin)
	use_target: bool,                  // target 0 is drawn into the persistent damage target, not the surface directly
	do_partial: bool,                  // and only the damaged rectangles, loaded and scissored (else the whole frame)
	uncleared:  bool,                  // the region could not be cleared: the target is not what the next one can start from
	// what is bound while the frame is drawn (frame_walk)
	cur_format: wgpu.TextureFormat,
	g_off:      u32,                   // Globals of the current target
	bound_replay: int,
	bound_pipe: wgpu.RenderPipeline,
	bound_tex, bound_image, bound_backdrop: Texture,
	bound_wrap:    bool,               // GL: the sampler of `image` bound with them repeats (Batch.image_wrap)
	vb_retained, vb_set: bool,
	vb_page:    int,                   // the page of instances bound (upload_instances); -1: none
	replace:    bool,                  // the batch's composite replaces what it read (FLAG_BLEND)
	depth_mode: Depth_Mode,            // active depth mode of the current batch
	slug_ok:    bool,
}

@(private)
arena_write :: proc(g: ^Wgpu_State, data: rawptr, size: int) -> u32 {
	off := g.arena_used
	wgpu.QueueWriteBuffer(g.queue, g.arena, u64(off), data, uint(size))
	g.arena_used = off + align_up(size, ARENA_ALIGN)
	return u32(off)
}

// WebGPU's defaults, for a device that did not say its limits.
@(private) WGPU_DEFAULT_BUFFER_BYTES :: 256 << 20
@(private) WGPU_DEFAULT_BINDING_BYTES :: 128 << 20

// The device's limits on one buffer (bytes; 0: WebGPU's default), and the instances a page holds. Pages of another
// size are released: the next frame makes them again.
@(private)
wgpu_set_limits :: proc(g: ^Wgpu_State, buffer, binding: int) {
	g.max_buffer = buffer > 0 ? buffer : WGPU_DEFAULT_BUFFER_BYTES
	g.max_binding = min(binding > 0 ? binding : WGPU_DEFAULT_BINDING_BYTES, g.max_buffer)
	page := elements_within(g.max_buffer, size_of(Rect_Inst))
	if page == g.inst_page { return }
	g.inst_page = page
	for &t in g.inst {
		if t.buf != nil { wgpu.BufferRelease(t.buf) }
		delete(t.shadow)
	}
	clear(&g.inst)
}

// A frame passed a limit that cannot be split (a table of a bind group, the constants): said once, and what is past it
// is not drawn.
@(private)
wgpu_over_limit :: proc(g: ^Wgpu_State, what: string, bytes, limit: int) {
	if g.over_limit { return }
	g.over_limit = true
	fmt.eprintfln("render: wgpu: a frame's %s need %d bytes, the device binds %d: what is past them is not drawn", what, bytes, limit)
}

// `limit`: the bytes the table can bind; elements past it are not uploaded (the shader reads zeros for them).
@(private)
upload_table :: proc(g: ^Wgpu_State, t: ^Wgpu_Table, data: rawptr, n, stride: int, limit: int) -> (bytes: int, ok: bool) {
	room := elements_within(limit, stride)
	n := n
	if n > room { wgpu_over_limit(g, "tables", n * stride, limit); n = room }
	if t.buf != nil && shrink_due(t.cap, n, &t.low) { wgpu.BufferRelease(t.buf); t.buf, t.cap = nil, 0 }
	if t.buf == nil || n > t.cap {
		if t.buf != nil { wgpu.BufferRelease(t.buf) }
		t.cap = min(max(n, t.cap * 2, TABLE_CAP_MIN), room)
		t.buf = wgpu.DeviceCreateBuffer(g.device, &{label = "table", usage = {.Storage, .CopyDst}, size = u64(t.cap * stride)})
		if t.buf == nil { t.cap = 0; return 0, false }
	}
	if n > 0 {
		bytes = n * stride
		wgpu.QueueWriteBuffer(g.queue, t.buf, 0, data, uint(bytes))
	}
	return bytes, true
}

// The frame's instances, page by page. Only ranges that differ from the page's shadow of the GPU buffer are written
// (inst_diff.odin). A page no frame used for a while is released (shrink_due); false: a buffer could not be made.
@(private)
upload_instances :: proc(r: ^Renderer, g: ^Wgpu_State, insts: []Rect_Inst) -> (uploaded: int, bytes: int, ok: bool) {
	page := g.inst_page
	pages := pages_for(len(insts), page)
	if len(g.inst) < pages { runtime.resize(&g.inst, pages) }
	for &t, k in g.inst {
		part := k < pages ? insts[k * page:min(len(insts), (k + 1) * page)] : nil
		if t.buf != nil && shrink_due(t.cap, len(part), &t.low) {
			wgpu.BufferRelease(t.buf)
			t.buf, t.cap = nil, 0
			delete(t.shadow)
			t.shadow = nil
		}
		if len(part) == 0 { continue }
		if t.buf == nil || len(part) > t.cap {
			if t.buf != nil { wgpu.BufferRelease(t.buf) }
			t.cap = min(max(len(part), t.cap * 2, INST_CAP_MIN), page)
			t.buf = wgpu.DeviceCreateBuffer(g.device, &{label = "instances", usage = {.Vertex, .CopyDst}, size = u64(t.cap * size_of(Rect_Inst))})
			if t.buf == nil { t.cap = 0; clear(&t.shadow); return 0, 0, false }
			clear(&t.shadow)
		}
		inst_diff_ranges(t.shadow[:], part, &r.inst_diff_tmp)
		for rng in r.inst_diff_tmp {
			cnt := rng[1] - rng[0]
			b := cnt * size_of(Rect_Inst)
			wgpu.QueueWriteBuffer(g.queue, t.buf, u64(rng[0] * size_of(Rect_Inst)), &part[rng[0]], uint(b))
			uploaded += cnt
			bytes += b
		}
		if len(r.inst_diff_tmp) > 0 { inst_shadow_commit(&t.shadow, part, r.inst_diff_tmp[:]) }
	}
	for len(g.inst) > pages && g.inst[len(g.inst) - 1].buf == nil {
		last := pop(&g.inst)
		delete(last.shadow)
	}
	return uploaded, bytes, true
}

// Binds the page of the frame's instances that holds `first`: its place in that page, and how many of the `count`
// instances from it the page holds.
@(private)
wgpu_bind_page :: proc(r: ^Renderer, s: ^Submit, first, count: int) -> (at, n: int, ok: bool) {
	g := &r.wg
	p: int
	p, at, n = page_run(first, count, g.inst_page)
	if p >= len(g.inst) || g.inst[p].buf == nil { return }
	if p != s.vb_page {
		s.vb_page = p
		wgpu.RenderPassEncoderSetVertexBuffer(s.pass, 0, g.inst[p].buf, 0, wgpu.WHOLE_SIZE)
	}
	return at, n, true
}

@(private)
heap_buffer :: proc(r: ^Renderer, k: Heap_Kind) -> wgpu.Buffer {
	// heaps no picture used yet are bound as a small placeholder: the shader declares them
	if r.heaps[k].wbuf == nil { wgpu_heap_grow(r, k, 1) }
	return r.heaps[k].wbuf
}

@(private)
tex_view :: proc(r: ^Renderer, t: Texture, dummy: wgpu.TextureView) -> wgpu.TextureView {
	if int(t) > 0 && int(t) < len(r.textures) && r.textures[int(t)].wview != nil { return r.textures[int(t)].wview }
	return dummy
}

@(private)
wgpu_generate_mips :: proc(r: ^Renderer, s: ^Submit) {
	for &td in r.textures {
		if !td.mips_dirty || td.wtex == nil { continue }
		td.mips_dirty = false
		wgpu_fill_mips(r, s, &td)
	}
}

// Draws level k of a texture from level k - 1, for every level.
@(private)
wgpu_fill_mips :: proc(r: ^Renderer, s: ^Submit, td: ^Texture_Data) {
	g := &r.wg
	pipe := wgpu_mip_pipeline(r, td.wformat)
	for lvl in 1 ..< td.mip_count {
		src := wgpu.TextureCreateView(td.wtex, &{format = td.wformat, dimension = ._2D, baseMipLevel = u32(lvl - 1), mipLevelCount = 1, arrayLayerCount = 1, aspect = .All})
		dst := wgpu.TextureCreateView(td.wtex, &{format = td.wformat, dimension = ._2D, baseMipLevel = u32(lvl), mipLevelCount = 1, arrayLayerCount = 1, aspect = .All})
		append(&s.views, src, dst)
		e := [2]wgpu.BindGroupEntry{{binding = 0, textureView = src}, {binding = 1, sampler = g.s_mip}}
		bg := wgpu.DeviceCreateBindGroup(g.device, &{layout = g.bgl_mip, entryCount = 2, entries = raw_data(e[:])})
		append(&s.groups, bg)
		att := wgpu.RenderPassColorAttachment{view = dst, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, loadOp = .Clear, storeOp = .Store}
		p := wgpu.CommandEncoderBeginRenderPass(s.enc, &{colorAttachmentCount = 1, colorAttachments = &att})
		wgpu.RenderPassEncoderSetPipeline(p, pipe)
		wgpu.RenderPassEncoderSetBindGroup(p, 0, bg)
		wgpu.RenderPassEncoderDraw(p, FULLSCREEN_VERTICES, 1, 0, 0)
		wgpu.RenderPassEncoderEnd(p)
		wgpu.RenderPassEncoderRelease(p)
	}
}

@(private)
end_pass :: proc(s: ^Submit) {
	if s.pass == nil { return }
	wgpu.RenderPassEncoderEnd(s.pass)
	wgpu.RenderPassEncoderRelease(s.pass)
	s.pass = nil
	if s.timed { wprof_step(s.r, s.enc, s.pass_kind, 0, 0, 0, 0) }
}

@(private)
wgpu_frame_submit :: proc(r: ^Renderer, f: Frame_Data) {
	defer recycle_targets(r)
	r.stats = {insts = len(f.insts), clip_points = len(f.points)}
	g := &r.wg
	wgpu_lost_poll(r)
	// resolve this frame's damage region; a partial frame composes into the persistent target (damage_wgpu.odin)
	region := damage_resolve(r, f)
	// (nothing to draw in a frame of a region still changes the target: it is cleared)
	if r.lost || (!region && (len(f.batches) == 0 || (len(f.insts) == 0 && len(f.ops) == 0 && len(f.replays) == 0))) { return }
	if !wgpu_ensure_frame(r) { return }
	// The window's first frame: its pipelines are compiled now (with FXC, seconds). Show the background first rather than
	// the white of a window that has never been drawn, then make the frame.
	t_first: time.Tick
	if !g.first_shown && g.surface != nil {
		g.first_shown = true
		t_first = time.tick_now()
		// (the pipelines made early, when they are this frame's format: it waits for their compile, which it needs)
		wgpu_early_adopt(g, g.view_format)
		sync.mutex_lock(&g.pipe_lock)
		compiling := true
		for p in g.pipes { if p.ready { compiling = false } }
		sync.mutex_unlock(&g.pipe_lock)
		if compiling {
			wgpu_clear_frame(r)
			wgpu.SurfacePresent(g.surface)
			wgpu_drop_frame(r)
			if !wgpu_ensure_frame(r) { return }
			g.clear_pending = true
		}
	}
	defer if t_first._nsec != 0 {
		if ms := time.duration_milliseconds(time.tick_since(t_first)); ms > FXC_SLOW_FIRST_FRAME_MS && g.fxc {
			fmt.eprintfln("render: wgpu: the first frame took %.0f ms, its shaders compiled by FXC: put dxcompiler.dll and dxil.dll next to the program (tools/tk fetch_wgpu) and Direct3D 12 compiles them with DXC, in a fraction of that", ms)
		}
	}
	depth := r.depth_asked || (WGPU_WINDOW_DEPTH && g.surface != nil && wgpu_depth_pipes_ready(r, g.view_format))
	frame := depth && wgpu_ensure_depth(r, r.size) ? depth_plan_build(&r.depth, f) : f
	if !depth { r.depth.active = false }
	r.stats.opaque_insts = r.depth.opaque_count
	s := Submit{r = r, f = &frame}
	s.use_target, s.do_partial = wgpu_damage_setup(r, region, frame)
	defer {
		delete(s.groups); delete(s.views); delete(s.replay_off)
	}
	t_enter := time.tick_now()
	// (queue writes, before the encoder: they reach the GPU before what it encodes all the same. A buffer the device
	// could not make leaves the frame undrawn, and nothing of it encoded)
	table_bytes := 0
	b_xf, ok_xf := upload_table(g, &g.xforms, raw_data(frame.xforms), len(frame.xforms), size_of(Xform_Data), g.max_binding)
	b_cl, ok_cl := upload_table(g, &g.clips, raw_data(frame.clips), len(frame.clips), size_of(Clip_Data), g.max_binding)
	b_pt, ok_pt := upload_table(g, &g.points, raw_data(frame.points), len(frame.points), size_of([2]f32), g.max_binding)
	b_gr, ok_gr := upload_table(g, &g.grads, raw_data(frame.grads), len(frame.grads), size_of([4]f32), g.max_binding)
	table_bytes = b_xf + b_cl + b_pt + b_gr
	uploaded := ok_xf && ok_cl && ok_pt && ok_gr
	if len(frame.apps) > 0 {
		b_ap, ok_ap := upload_table(g, &g.app_params, raw_data(frame.app_params), len(frame.app_params), size_of([4]f32), g.max_binding)
		table_bytes += b_ap
		uploaded &&= ok_ap
	}
	inst_up, inst_bytes, ok_inst := upload_instances(r, g, frame.insts)
	uploaded &&= ok_inst
	if !uploaded { wgpu_frame_lost(r); return }
	r.stats.insts_uploaded = inst_up
	r.stats.inst_bytes = inst_bytes
	r.stats.table_bytes = table_bytes
	r.stats.upload_bytes = inst_bytes + table_bytes
	// uniform arena: the constants of every target bound, replay and filter pass of this submit, at their own offsets
	passes := 0
	for op in f.ops { if op.kind == .Pass { passes += 1 } }
	need := (len(frame.batches) + len(frame.replays) + ARENA_SPARE_ENTRIES) * ARENA_ALIGN + passes * PASS_CONSTANTS_SIZE
	if need > g.max_buffer { wgpu_over_limit(g, "constants", need, g.max_buffer); wgpu_frame_lost(r); return }
	s.enc = wgpu.DeviceCreateCommandEncoder(g.device)
	if GPU_TIMING || r.gpu_timing || r.prof.on { wprof_begin(r, s.enc); s.timed = g.pf.slot >= 0 }
	wgpu_generate_mips(r, &s)
	if s.timed { wprof_step(r, s.enc, .Upload, 0, 0, 0, r.stats.upload_bytes) }


	t_uploaded := time.tick_now()
	if g.arena == nil || need > g.arena_cap {
		if g.arena != nil { wgpu.BufferRelease(g.arena) }
		g.arena_cap = min(max(need, g.arena_cap * 2, ARENA_MIN_BYTES), g.max_buffer)
		g.arena = wgpu.DeviceCreateBuffer(g.device, &{label = "constants", usage = {.Uniform, .CopyDst}, size = u64(g.arena_cap)})
	}
	g.arena_used = 0
	runtime.resize(&s.replay_off, len(f.replays) + 1)
	for &o in s.replay_off { o = ~u32(0) }

	slots_buf := heap_buffer(r, .Slots)
	rclips_buf := heap_buffer(r, .Clips)
	rpoints_buf := heap_buffer(r, .Points)
	rgrads_buf := heap_buffer(r, .Grads)
	e0 := [13]wgpu.BindGroupEntry{
		{binding = 0, buffer = g.arena, offset = 0, size = size_of(Globals)},
		{binding = 1, buffer = g.arena, offset = 0, size = size_of(Replay_Constants)},
		{binding = 2, buffer = g.xforms.buf, size = wgpu.WHOLE_SIZE},
		{binding = 3, buffer = g.clips.buf, size = wgpu.WHOLE_SIZE},
		{binding = 4, buffer = g.points.buf, size = wgpu.WHOLE_SIZE},
		{binding = 5, buffer = g.grads.buf, size = wgpu.WHOLE_SIZE},
		{binding = 6, buffer = slots_buf, size = wgpu.WHOLE_SIZE},
		{binding = 7, buffer = rclips_buf, size = wgpu.WHOLE_SIZE},
		{binding = 8, buffer = rpoints_buf, size = wgpu.WHOLE_SIZE},
		{binding = 9, buffer = rgrads_buf, size = wgpu.WHOLE_SIZE},
		{binding = 10, sampler = g.s_atlas},
		{binding = 11, sampler = g.s_img},
		{binding = 12, sampler = g.s_wrap},
	}
	s.bg0 = wgpu.DeviceCreateBindGroup(g.device, &{label = "tables", layout = g.bgl0, entryCount = len(e0), entries = raw_data(e0[:])})
	defer wgpu.BindGroupRelease(s.bg0)

	// the persistent target starts from the clear color, in the region or whole, whatever draws into it
	if s.do_partial {
		s.uncleared = !wgpu_damage_clear_region(r, &s)
	} else if s.use_target {
		wgpu_begin_target(r, &s, &frame, 0, false)
		end_pass(&s)
	}

	s.bound_replay, s.bound_tex, s.bound_image, s.bound_backdrop = -1, -1, -1, -1
	s.slug_ok = int(f.slug_curves) > 0 && int(f.slug_bands) > 0 && !r.slug.failed
	when USE_WGPU { frame_walk(r, &s, frame, s.do_partial, frame_has_slug(frame)) }
	end_pass(&s)
	// partial redraw: the frame was composed into the persistent target; copy it whole to the surface for a full present
	if s.use_target && !r.damage.side { wgpu_damage_blit_to_surface(r, &s) }
	r.stats.const_bytes = g.arena_used
	r.stats.upload_bytes = r.stats.inst_bytes + r.stats.table_bytes + r.stats.const_bytes
	if s.timed { wprof_end(r, s.enc) }
	t_encoded := time.tick_now()
	cb := wgpu.CommandEncoderFinish(s.enc)
	submitted := wgpu_submit(r, cb)
	t_submitted := time.tick_now()
	g.cpu.upload += time.duration_milliseconds(time.tick_diff(t_enter, t_uploaded))
	g.cpu.encode += time.duration_milliseconds(time.tick_diff(t_uploaded, t_encoded))
	g.cpu.submit += time.duration_milliseconds(time.tick_diff(t_encoded, t_submitted))
	wgpu.CommandBufferRelease(cb)
	wgpu.CommandEncoderRelease(s.enc)
	if s.timed && submitted { wprof_submitted(r) }
	if !submitted { wgpu_frame_lost(r) }
	for bg in s.groups { wgpu.BindGroupRelease(bg) }
	for v in s.views { wgpu.TextureViewRelease(v) }
}

// A frame whose commands were not submitted (an error since the last submit, wgpu_submit): the kept target does not hold
// it, though its blit said so, and the surface's texture holds nothing of it. The next frame is drawn whole; the window
// keeps the picture it shows: nothing is cleared or presented (a clear would show an empty window until the next frame).
@(private)
wgpu_frame_lost :: proc(r: ^Renderer) {
	g := &r.wg
	g.damage_ready = false
	g.clear_pending = false
	r.damage.skip_present = true
}

when USE_WGPU {

@(private)
walk_heap_ready :: proc(r: ^Renderer) -> bool { return r.heaps[.Insts].wbuf != nil }

@(private)
walk_op :: proc(r: ^Renderer, s: ^Submit, f: Frame_Data, op: ^Op) -> (rebound: bool) {
	end_pass(s)
	wgpu_run_op(r, s, op)
	return true
}

@(private)
walk_target :: proc(r: ^Renderer, s: ^Submit, f: Frame_Data, target: int, want_depth: bool) -> (ok: bool, size: [2]int, origin: [2]f32) {
	end_pass(s)
	ok, size, origin, s.cur_format, s.g_off = wgpu_begin_target(r, s, s.f, target, want_depth)
	s.dual = f.subpixel && target == 0
	s.bound_pipe = nil
	s.bound_replay, s.bound_tex, s.bound_image, s.bound_backdrop = -1, -1, -1, -1
	s.vb_set = false
	return
}

@(private)
walk_bind :: proc(r: ^Renderer, s: ^Submit, f: Frame_Data, b: Batch, mode: Depth_Mode, rc: [4]i32) {
	s.depth_mode = mode
	g := &r.wg
	if (b.replay > 0) != s.vb_retained || !s.vb_set {
		s.vb_retained, s.vb_set = b.replay > 0, true
		s.vb_page = -1   // (the frame's own: walk_draw binds the page each run is in)
		if s.vb_retained { wgpu.RenderPassEncoderSetVertexBuffer(s.pass, 0, r.heaps[.Insts].wbuf, 0, wgpu.WHOLE_SIZE) }
	}
	if b.replay != s.bound_replay {
		s.bound_replay = b.replay
		if s.replay_off[b.replay] == ~u32(0) {
			s.replay_off[b.replay] = wgpu_write_replay(g, b.replay > 0 ? &f.replays[b.replay - 1] : nil, b.replay > 0)
		}
		offs := [2]u32{s.g_off, s.replay_off[b.replay]}
		wgpu.RenderPassEncoderSetBindGroup(s.pass, 0, s.bg0, offs[:])
	}
	s.replace = b.backdrop != 0
	if b.tex != s.bound_tex || b.image != s.bound_image || b.backdrop != s.bound_backdrop || (g.gl && b.image_wrap != s.bound_wrap) {
		// (GL: binding 5, the batch's sampler of `image`, repeating for a tiled image: gt:draw keeps the two apart)
		e1 := [6]wgpu.BindGroupEntry{
			{binding = 0, textureView = tex_view(r, b.tex, g.dummy_r8_view)},
			{binding = 1, textureView = tex_view(r, b.image, g.dummy_rgba_view)},
			{binding = 2, textureView = tex_view(r, b.backdrop, g.dummy_rgba_view)},
			{binding = 3, textureView = tex_view(r, f.slug_curves, g.dummy_curves_view)},
			{binding = 4, textureView = tex_view(r, f.slug_bands, g.dummy_bands_view)},
			{binding = 5, sampler = b.image_wrap ? g.s_wrap : g.s_img},
		}
		bg := wgpu.DeviceCreateBindGroup(g.device, &{label = "textures", layout = g.bgl1, entryCount = g.gl ? 6 : 5, entries = raw_data(e1[:])})
		append(&s.groups, bg)
		wgpu.RenderPassEncoderSetBindGroup(s.pass, 1, bg)
		s.bound_tex, s.bound_image, s.bound_backdrop, s.bound_wrap = b.tex, b.image, b.backdrop, b.image_wrap
	}
	wgpu.RenderPassEncoderSetScissorRect(s.pass, u32(rc[0]), u32(rc[1]), u32(rc[2] - rc[0]), u32(rc[3] - rc[1]))
}

@(private)
walk_draw_app :: proc(r: ^Renderer, s: ^Submit, f: Frame_Data, b: Batch) { wgpu_draw_app(r, s, b, s.cur_format, &s.bound_pipe) }

// `slug`: with the Slug pipeline (its runs are skipped when there are no glyph textures or shaders).
@(private)
walk_draw :: proc(r: ^Renderer, s: ^Submit, slug: bool, first, count: int) {
	if count <= 0 || (slug && !s.slug_ok) { return }
	// Layer and image batches (bound_image != 0) keep plain ps_main so DX12 never runs a layer composite through rect_dual.
	pipe := slug ? wgpu_slug_pipeline(r, s.cur_format, s.replace, s.dual, s.depth_mode) : wgpu_pipeline(r, s.cur_format, s.replace, s.dual && s.bound_image == 0, s.depth_mode)
	if pipe == nil { return }
	if pipe != s.bound_pipe { s.bound_pipe = pipe; wgpu.RenderPassEncoderSetPipeline(s.pass, pipe) }
	if slug { r.stats.slug_insts += count }
	if s.vb_retained {
		r.stats.draw_calls += 1
		wgpu.RenderPassEncoderDraw(s.pass, QUAD_VERTICES, u32(count), 0, u32(first))
		return
	}
	first, count := first, count
	for count > 0 {
		at, n, ok := wgpu_bind_page(r, s, first, count)
		if !ok { return }
		r.stats.draw_calls += 1
		wgpu.RenderPassEncoderDraw(s.pass, QUAD_VERTICES, u32(n), 0, u32(at))
		first, count = first + n, count - n
	}
}


@(private)
walk_drawn :: proc(r: ^Renderer, s: ^Submit, f: Frame_Data, b: Batch, bi: int, rc: [4]i32) {}

}   // when USE_WGPU

@(private)
wgpu_write_replay :: proc(g: ^Wgpu_State, rp: ^Replay, retained: bool) -> u32 {
	c := Replay_Constants{m0 = {1, 0, 0, 1}, m1 = {0, 0, 1, 0}, i0 = {1, 0, 0, 1}}
	if rp != nil {
		c.m0 = {rp.m[0], rp.m[1], rp.m[2], rp.m[3]}
		c.m1 = {rp.m[4], rp.m[5], rp.alpha, 0}
		c.i0 = {rp.inv[0], rp.inv[1], rp.inv[2], rp.inv[3]}
		c.i1 = {rp.inv[4], rp.inv[5], 0, 0}
		c.base = {rp.slots, rp.clips, rp.points, rp.grads}
		c.misc = {retained ? 1 : 0, rp.outer, 0, 0}
	}
	return arena_write(g, &c, size_of(c))
}

// Opens a render pass on `target` (0 = the frame, k = layers[k - 1]): viewport, the Globals of the target in the arena.
@(private)
wgpu_begin_target :: proc(r: ^Renderer, s: ^Submit, f: ^Frame_Data, target: int, want_depth: bool) -> (ok: bool, size: [2]int, origin: [2]f32, format: wgpu.TextureFormat, g_off: u32) {
	g := &r.wg
	view := g.frame_rtv
	// partial redraw: target 0 goes to the persistent damage target instead of the surface texture (damage_wgpu.odin)
	if target == 0 && s.use_target && g.damage_view != nil { view = g.damage_view }
	size = r.size
	space := r.space
	format = g.view_format
	if target > 0 {
		if target > len(f.layers) { return }
		ly := f.layers[target - 1]
		if int(ly.tex) <= 0 || int(ly.tex) >= len(r.textures) || r.textures[int(ly.tex)].wrtv == nil { return }
		td := &r.textures[int(ly.tex)]
		view, size, origin, space, format = td.wrtv, ly.size, ly.origin, ly.space, td.wformat
	}
	gl := target_globals(r, size, origin, space)
	g_off = arena_write(g, &gl, size_of(gl))
	att := wgpu.RenderPassColorAttachment{view = view, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, loadOp = .Load, storeOp = .Store}
	if target == 0 {
		// full frame: clear (the surface, or the persistent target the first time). Partial frame: keep the persistent
		// target's content (LoadOp::Load), only the scissored rectangles are overdrawn.
		if s.do_partial {
			g.clear_pending = false
		} else if g.clear_pending {
			att.loadOp, att.clearValue = .Clear, g.clear
			g.clear_pending = false
		}
	}
	dsa := wgpu.RenderPassDepthStencilAttachment{view = g.depth_view, depthLoadOp = .Clear, depthStoreOp = .Discard, depthClearValue = 1.0}
	s.pass = wgpu.CommandEncoderBeginRenderPass(s.enc, &{colorAttachmentCount = 1, colorAttachments = &att, depthStencilAttachment = (want_depth && target == 0 && g.depth_view != nil) ? &dsa : nil})
	s.pass_kind = target == 0 ? .Draw_Frame : .Draw_Layer
	wgpu.RenderPassEncoderSetViewport(s.pass, 0, 0, f32(size.x), f32(size.y), 0, 1)
	return true, size, origin, format, g_off
}

// A non-draw step: clear a layer, copy what a target holds, run a filter pass. No pass is open when it is called.
@(private)
wgpu_run_op :: proc(r: ^Renderer, s: ^Submit, op: ^Op) {
	g := &r.wg
	f := s.f
	valid :: proc(r: ^Renderer, t: Texture) -> bool { return int(t) > 0 && int(t) < len(r.textures) && r.textures[int(t)].wtex != nil }
	switch op.kind {
	case .Clear:
		if !valid(r, op.dst) || r.textures[int(op.dst)].wrtv == nil { return }
		att := wgpu.RenderPassColorAttachment{view = r.textures[int(op.dst)].wrtv, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, loadOp = .Clear, storeOp = .Store}
		p := wgpu.CommandEncoderBeginRenderPass(s.enc, &{colorAttachmentCount = 1, colorAttachments = &att})
		wgpu.RenderPassEncoderEnd(p)
		wgpu.RenderPassEncoderRelease(p)
		if s.timed { td := r.textures[int(op.dst)]; wprof_step(r, s.enc, .Clear, td.w, td.h, td.w * td.h, td.w * td.h * texture_bpp(r, op.dst)) }
	case .Copy:
		if !valid(r, op.dst) { return }
		src := s.use_target ? g.damage_target : g.frame_tex   // (what the frame is composed into)
		lim := r.size
		if op.source > 0 {
			if op.source > len(f.layers) || !valid(r, f.layers[op.source - 1].tex) { return }
			src = r.textures[int(f.layers[op.source - 1].tex)].wtex
			lim = f.layers[op.source - 1].size
		}
		if src == nil { return }
		d := r.textures[int(op.dst)]
		x0, y0 := clamp(op.box[0], 0, i32(lim.x)), clamp(op.box[1], 0, i32(lim.y))
		x1, y1 := clamp(op.box[2], x0, i32(lim.x)), clamp(op.box[3], y0, i32(lim.y))
		x1, y1 = min(x1, x0 + i32(d.w)), min(y1, y0 + i32(d.h))
		if x1 <= x0 || y1 <= y0 { return }
		wgpu.CommandEncoderCopyTextureToTexture(s.enc,
			&{texture = src, mipLevel = 0, origin = {u32(x0), u32(y0), 0}, aspect = .All},
			&{texture = d.wtex, mipLevel = 0, origin = {0, 0, 0}, aspect = .All},
			&{u32(x1 - x0), u32(y1 - y0), 1})
		if s.timed { px := int(x1 - x0) * int(y1 - y0); wprof_step(r, s.enc, .Copy, int(x1 - x0), int(y1 - y0), px, px * 2 * max(texture_bpp(r, op.dst), 4)) }
	case .Pass:
		wgpu_run_pass(r, s, &op.pass)
	case .Mips:
		if !valid(r, op.dst) || !r.textures[int(op.dst)].mips { return }
		wgpu_fill_mips(r, s, &r.textures[int(op.dst)])
	case .Read:
		if op.source <= 0 || op.source > len(f.layers) || !valid(r, f.layers[op.source - 1].tex) {
			readback_copy_wgpu(r, nil, u32(op.readback), nil, .Undefined, {}, .Linear)
			return
		}
		ly := f.layers[op.source - 1]
		td := r.textures[int(ly.tex)]
		readback_copy_wgpu(r, s.enc, u32(op.readback), td.wtex, td.wformat, op.box, ly.space)
	}
}

// A filter pass writes its region and a ring of one transparent texel past its right and bottom edges, and reads its
// sources no further than that ring: the destination is not cleared (texels further away keep whatever an earlier user
// of the pooled texture left, and are never read).
@(private)
wgpu_run_pass :: proc(r: ^Renderer, s: ^Submit, p: ^Pass) {
	g := &r.wg
	t := int(p.dst.tex)
	if t <= 0 || t >= len(r.textures) || r.textures[t].wrtv == nil || p.dst.size.x <= 0 || p.dst.size.y <= 0 { return }
	dtd := &r.textures[t]
	w, h := min(p.dst.size.x + 1, dtd.w), min(p.dst.size.y + 1, dtd.h)

	pc := pass_constants(r, p)
	off := arena_write(g, &pc, size_of(pc))

	e := [4]wgpu.BindGroupEntry{
		{binding = 0, buffer = g.arena, offset = 0, size = PASS_CONSTANTS_SIZE},
		{binding = 1, textureView = tex_view(r, p.src.tex, g.dummy_rgba_view)},
		{binding = 2, textureView = tex_view(r, p.src2.tex, g.dummy_rgba_view)},
		{binding = 3, sampler = g.s_fx},
	}
	bg := wgpu.DeviceCreateBindGroup(g.device, &{label = "filter", layout = g.bgl_fx, entryCount = 4, entries = raw_data(e[:])})
	append(&s.groups, bg)
	att := wgpu.RenderPassColorAttachment{view = dtd.wrtv, depthSlice = wgpu.DEPTH_SLICE_UNDEFINED, loadOp = .Load, storeOp = .Store}
	pass := wgpu.CommandEncoderBeginRenderPass(s.enc, &{colorAttachmentCount = 1, colorAttachments = &att})
	wgpu.RenderPassEncoderSetViewport(pass, 0, 0, f32(w), f32(h), 0, 1)
	wgpu.RenderPassEncoderSetScissorRect(pass, 0, 0, u32(w), u32(h))
	wgpu.RenderPassEncoderSetPipeline(pass, wgpu_fx_pipeline(r, dtd.wformat))
	offs := [1]u32{off}
	wgpu.RenderPassEncoderSetBindGroup(pass, 0, bg, offs[:])
	wgpu.RenderPassEncoderDraw(pass, FULLSCREEN_VERTICES, 1, 0, 0)
	wgpu.RenderPassEncoderEnd(pass)
	wgpu.RenderPassEncoderRelease(pass)
	if s.timed {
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
		wprof_step(r, s.enc, kind, w, h, px, bytes)
	}
}

////////////////////////////////
// Readback

// The offscreen frame as it is stored (read_pixels and read_pixels_float make the pixels of it): rows packed,
// frame_texel_bytes a texel, B8G8R8A8 or four halves.
@(private)
wgpu_read_frame_raw :: proc(r: ^Renderer, allocator := context.allocator) -> []u8 {
	g := &r.wg
	if g.surface != nil || g.frame_tex == nil || r.lost { return nil }
	return wgpu_read_texture(r, g.frame_tex, allocator)
}
