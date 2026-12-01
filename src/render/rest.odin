package render

@(require) import "core:fmt"
@(require) import "core:sync"
@(require) import "core:time"
@(require) import base "../base"
@(require) import "../platform"

// The device at rest (src/md/infrastructure/device-rest.md): a renderer whose windows are all hidden lets its device go,
// and keeps everything a program holds of it. It is then in the CPU stage (cpu_stage.odin) again, `resting`: its texture
// handles, heaps and settings stay; the next frame_begin (or surface_init) ends the stage on a new device.
//
//   rest(r, others)     Awake -> Resting: the device, the adapter, the instance and every surface go; device_generation + 1
//   wake(r)             Resting: the device is made on a thread (preload_device), no wait
//   frame_begin         Resting -> Awake (rest_end): the device made early taken (or one made), the current window's surface
//                       when it shows, the textures and heaps moved to it; Resting still when no device comes
//
// Linux (CPU_FIRST: wgpu and Vulkan): elsewhere rest answers false and nothing changes.

// Whether this build's renderer can rest.
REST_SUPPORTED :: CPU_FIRST

// Lets the device go (see above). `others`: the program's other windows on this renderer (Surface), whose surfaces go
// too; a window left out keeps a surface of an instance that is gone. False: no rest on this backend, or no device to
// let go (in the CPU stage, at rest already).
rest :: proc(r: ^Renderer, others: []^Surface = nil) -> bool {
	when !REST_SUPPORTED { return false } else {
		if r.cpu.active && !r.cpu.resting && device_preload_state() != .Not_Started {
			// (the stage of a start whose window never showed, a tray program started hidden: the device made early for it
			// waits to be taken, and the driver's threads run as for any device. It goes; the end of the rest makes one)
			release_preloaded_device()
			rest_enter(r)
			return true
		}
		if r.cpu.active || !has_device(r) { return false }
		when USE_VULKAN {
			// (the other windows' states are the device's list: vk_rest lets their swap chains and surfaces go with it)
			vk_rest(r)
			r.heap_generation += 1
			r.device_generation += 1
			r.gpu_frame, r.gpu_last_frame = 0, 0
			rest_enter(r)
			return true
		}
		g := &r.wg
		if !r.lost { wgpu_poll(r, wait = true) }   // (what the GPU was given, done: nothing is freed under it)
		// (the other windows' first: their surfaces are of the instance released below)
		for s in others {
			if s == nil || !s.valid || s.wgpu_backing == nil { continue }
			wgpu_surface_exchange(r, s)
			wgpu_window_release(r)
			wgpu_surface_exchange(r, s)
		}
		wgpu_window_release(r)
		wgpu_prewarm_stop(g)
		readback_device_lost(r)
		wgpu_release_objects(r)
		wgpu_heaps_destroy(r)
		wgpu_release_device(r)
		r.heap_generation += 1
		// (now, not at the wake: the wake's frame builds before its frame_begin, and what it uploads then must know)
		r.device_generation += 1
		r.gpu_frame, r.gpu_last_frame = 0, 0
		rest_enter(r)
		return true
	}
}

// The CPU stage, resting: no frame on the CPU (the renderer knows the platform window of none of its windows), a lost device
// for the calls that do not ask the stage first.
@(private = "file")
rest_enter :: proc(r: ^Renderer) {
	when REST_SUPPORTED {
		r.cpu.active, r.cpu.resting, r.cpu.failed = true, true, false
		if r.cpu.shown && r.cpu.window != nil { platform.drop_pixels(r.cpu.window) }
		r.cpu.window, r.cpu.shown = nil, false
		r.cpu.frames, r.cpu.drawn = CPU_STAGE_FRAMES_MAX, r.size
		r.lost = true
		base.start_mark("render: rest")
	}
}

// The renderer rests (rest): no device until its next frame or wake.
resting :: proc(r: ^Renderer) -> bool {
	when REST_SUPPORTED { return r.cpu.resting } else { return false }
}

// Whether the renderer holds a graphics device now: false in the CPU stage (a start's, a rest) and before init.
has_device :: proc(r: ^Renderer) -> bool {
	when USE_WGPU { return r.wg.device != nil } else when USE_VULKAN { return r.vk.device != nil } else { return r.device != nil }
}

// A resting renderer's device starts being made on a thread (preload_device), so that the frame that ends the rest
// waits for it the least: when a window is about to show. Does nothing when the renderer does not rest.
wake :: proc(r: ^Renderer) {
	when REST_SUPPORTED {
		if !r.cpu.resting || device_preload_state() != .Not_Started { return }
		_ = preload_device(warp = r.warp, transparent = r.transparent_asked, space = r.space)
	}
}

// The end of a rest (cpu_stage_end): a device, the current window's surface when it shows, the shaders, the textures and
// heaps written since the rest. False: no device came; the renderer still rests, and the next frame tries again.
@(private)
rest_end :: proc(r: ^Renderer) -> bool {
	when !REST_SUPPORTED { return true } else when USE_VULKAN {
		began := time.tick_now()
		if !vk_rest_end(r) { return false }
		r.lost = false
		r.cpu.resting = false
		cpu_stage_ended(r)
		if render_trace() { fmt.eprintfln("render: awake again in %.1f ms", time.duration_milliseconds(time.tick_since(began))) }
		return true
	} else {
		g := &r.wg
		began := time.tick_now()
		if !rest_take_preloaded(r) {
			sync.atomic_store(&g.shared.lost, false)
			if !wgpu_create_device(r, {}, r.warp, display = r.surface_handles) {
				wgpu_release_shaders(g)
				wgpu_release_device(r)
				return false
			}
		}
		ok := true
		switch {
		case r.hidden:   // (its surface comes with its window: surface_remake)
		case r.surface_handles.backend == .None:
			wgpu_frame_formats(r)
			ok = wgpu_create_offscreen(r)
		case:
			r.transparent = r.transparent_asked
			g.surface = wgpu_make_surface(r, r.surface_handles)
			ok = wgpu_surface_fits(g)
			if ok {
				wgpu_frame_formats(r)
				ok = wgpu_configure_surface(r)
			}
		}
		ok = ok && wgpu_init_pipeline(r)
		if !ok {
			wgpu_window_release(r)
			wgpu_release_objects(r)
			wgpu_release_device(r)
			return false
		}
		cpu_stage_upload(r)
		r.swap_gen, r.swap_space = r.device_generation, r.space_epoch
		r.lost = false
		r.cpu.resting = false
		cpu_stage_ended(r)
		if render_trace() { fmt.eprintfln("render: awake again in %.1f ms (the device %.1f ms of it)", time.duration_milliseconds(time.tick_since(began)), g.t_device) }
		return true
	}
}

// The device made early (wake), moved into the resting renderer: the device and what was made on it (its shaders, its
// first pipelines); the renderer's own window and tables stay. False: none, or one this renderer cannot take (of the other
// kind, or GL's, made surfaceless: released).
@(private = "file")
rest_take_preloaded :: proc(r: ^Renderer) -> bool {
	when !REST_SUPPORTED || !USE_WGPU { return false } else {
		waited := time.tick_now()
		made, took := take_preloaded_wgpu(r.warp)
		if !took { return false }
		keep := &r.wg
		old_shared := keep.shared
		window, inst, video, pf, cpu := keep.window, keep.inst, keep.video, keep.pf, keep.cpu
		delete(keep.pipes); delete(keep.fx_pipes); delete(keep.mip_pipes); delete(keep.slug_pipes)
		r.wg = made
		r.wg.window, r.wg.inst, r.wg.video, r.wg.pf, r.wg.cpu = window, inst, video, pf, cpu
		r.wg.t_device = time.duration_milliseconds(time.tick_since(waited))
		// (the callbacks of the device made early are bound to its own; nothing is bound to the old one any more)
		if old_shared != nil && old_shared != r.wg.shared { free(old_shared) }
		return true
	}
}
