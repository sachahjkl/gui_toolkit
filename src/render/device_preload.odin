package render

import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"
import vk "vendor:vulkan"
import "vendor:wgpu"
import base "../base"

_ :: vk   // (the Vulkan backend's only)

// The graphics device made early, on a thread of its own. The first device of a process is the longest step of a
// renderer's start: it loads the graphics driver (Direct3D 11, measured: 416 to 480 ms the first time in a process, 25 ms
// a second time; the shaders and buffers take about 1 ms, the swap chain 5 to 60). A program that knows it will render
// calls preload_device as early as it can and does the rest of its start meanwhile; the next init or init_offscreen that
// asks for that kind of device takes it, waiting for the thread if it has not finished. Only the device: the swap chain or
// the wgpu surface needs the window, and init makes it as before. On wgpu the instance, adapter and device are made
// without a surface; init then makes the window's surface on that instance and checks the adapter can present to it
// (else it lets the device go and makes its own as before).
//
//   preload_device(warp)        Not_Started -> Creating; the thread then sets Ready or Failed
//   init / init_offscreen       wait for the thread; Ready and of the kind asked for: the renderer takes the device
//                               (otherwise it is released); in every case the state is Not_Started again
//   release_preloaded_device    a program that will not render after all lets it go

Device_Preload_State :: enum i32 {
	Not_Started,   // nothing asked for, or what was made has been taken or released
	Creating,      // the thread is making the device
	Ready,         // made: the next init of its kind takes it
	Failed,        // the thread could not make it: init makes its own (and meets the same failure, or falls back to WARP)
}

@(private)
Device_Preload :: struct {
	lock:   sync.Mutex,             // preload_device, take and release: one at a time (renderers may start on several threads)
	state:  Device_Preload_State,   // atomic: the thread writes Ready or Failed, readers need no lock
	warp:   bool,                   // the software rasterizer was asked for
	transparent: bool,              // the window it is for (the format of its first pipelines, early_pipeline_format)
	space:  Blend_Space,
	worker: ^thread.Thread,
	began:  time.Tick,
	held:   Renderer,               // where the thread makes the device: device and ctx (Direct3D 11), wg (wgpu)
	done:   proc(user: rawptr),     // preload_device's or preload_when_done's: called by the thread once the device is made (or failed)
	user:   rawptr,
	done_lock: sync.Mutex,          // done and user, set while the thread runs (preload_when_done); not `lock`, held by a join
	faults: Fault_Arms,             // the asking thread's (faults.odin: they are per thread), the worker's too
	// what the thread knows of its adapter, before the device (a Preload_Adapter; preload_adapter_wait): said as soon as the
	// adapter answers, milliseconds before the device and its pipelines. The fields below are written before it is said
	adapter:          sync.Futex,
	adapter_name:     [WGPU_ADAPTER_NAME_BYTES]u8,
	adapter_name_len: int,
	adapter_backend:  wgpu.BackendType,
	adapter_software: bool,
}

// What the device made early has for an adapter (preload_adapter_wait).
Preload_Adapter :: enum u32 {
	Unknown,   // not said yet
	Vulkan,    // a Vulkan adapter (or Direct3D 12, Metal: a backend that draws everything)
	GL,        // wgpu's GL fallback: a device made early is surfaceless there, and the window makes its own
	None,      // none: the device will fail
}

// Says what the device's thread found for an adapter, once (wgpu_create_device_here, make_preloaded_device).
@(private)
preload_adapter_say :: proc(kind: Preload_Adapter, g: ^Wgpu_State = nil) {
	if Preload_Adapter(sync.atomic_load(&preload.adapter)) != .Unknown { return }
	if g != nil {
		preload.adapter_name_len = copy(preload.adapter_name[:], g.adapter_name[:g.adapter_name_len])
		preload.adapter_backend, preload.adapter_software = g.backend_type, g.cpu_adapter
	}
	sync.atomic_store(&preload.adapter, sync.Futex(kind))
	sync.futex_broadcast(&preload.adapter)
	base.start_mark("render: adapter made early")
}

// What the device being made early has for an adapter, waiting for its thread to know (the adapter request: milliseconds
// on lavapipe, where the device and its pipelines take a hundred). .None when no device is being made.
@(private)
preload_adapter_wait :: proc() -> Preload_Adapter {
	for {
		kind := Preload_Adapter(sync.atomic_load(&preload.adapter))
		if kind != .Unknown { return kind }
		if device_preload_state() == .Not_Started { return .None }
		// (said before the state turns Ready or Failed: a thread that ended has said it)
		sync.futex_wait(&preload.adapter, u32(Preload_Adapter.Unknown))
	}
}

@(private)
preload: Device_Preload

// Starts making the device on a thread of its own: `warp`, the software rasterizer (as init_offscreen's). False: one is
// already being made or waits to be taken, or no thread could be started (init then makes the device as usual).
// `done`, when given, is called on that thread once the state is Ready or Failed: a program's loop that sleeps until
// an event wakes itself with it (platform.wake), then opens its windows while the device waits. `transparent` and
// `space`: the window's (init_window's), so that WebGPU makes the first frame's pipelines in its format; a host's window
// is transparent, in linear light.
preload_device :: proc(warp := false, done: proc(user: rawptr) = nil, user: rawptr = nil, transparent := true, space := Blend_Space.Linear) -> bool {
	sync.guard(&preload.lock)
	if sync.atomic_load(&preload.state) != .Not_Started { return false }
	preload.warp = warp
	preload.transparent, preload.space = transparent, space
	preload.faults = fault_arms_get()
	preload.done, preload.user = done, user
	preload.began = time.tick_now()
	base.start_mark("render: device asked")
	sync.atomic_store(&preload.adapter, sync.Futex(Preload_Adapter.Unknown))
	when USE_WGPU { preload.held.wg.shared = new(Wgpu_Shared) }   // (the caller's allocator, as wgpu_create_device's)
	sync.atomic_store(&preload.state, .Creating)
	preload.worker = thread.create_and_start(make_preloaded_device)
	if preload.worker == nil {
		discard_held()
		sync.atomic_store(&preload.state, .Not_Started)
		return false
	}
	return true
}

// Where the device made early is now.
device_preload_state :: proc() -> Device_Preload_State { return sync.atomic_load(&preload.state) }

// Lets the device made early go (waiting for the thread first): for a program that ends up not rendering.
release_preloaded_device :: proc() {
	sync.guard(&preload.lock)
	if sync.atomic_load(&preload.state) == .Not_Started { return }
	join_worker()
	discard_held()
	sync.atomic_store(&preload.state, .Not_Started)
}

// The device made early, moved into `r` when it is of the kind asked for (`warp`). False: there is none (or it failed, or
// is of the other kind: it is released), and the caller makes its own.
@(private)
take_preloaded_device :: proc(r: ^Renderer, warp: bool) -> bool {
	sync.guard(&preload.lock)
	if sync.atomic_load(&preload.state) == .Not_Started { return false }
	waited := time.tick_now()
	join_worker()
	state := sync.atomic_load(&preload.state)
	took := state == .Ready && preload.warp == warp
	if took {
		when USE_WGPU {
			r.wg = preload.held.wg
			r.wg.t_device = time.duration_milliseconds(time.tick_since(waited))   // (what this init paid for it)
		} else when USE_VULKAN {
			r.vk = preload.held.vk
		} else {
			r.device, r.ctx = preload.held.device, preload.held.ctx
		}
		preload.held = {}
	} else {
		discard_held()
	}
	sync.atomic_store(&preload.state, .Not_Started)
	if render_trace() {
		fmt.eprintfln("render: device made early (%v, %s): waited %.1f ms for it, %.1f ms after it was asked for, %.0f ms after the process started",
			state, took ? "taken" : "not taken", time.duration_milliseconds(time.tick_since(waited)), time.duration_milliseconds(time.tick_since(preload.began)), base.start_ms())
	}
	return took
}

// The device made early, as the thread made it (its Wgpu_State: the device, its shaders, its first pipelines), for a
// renderer that rests (rest.odin) and takes it into its own state. Not of the kind asked for (`warp`), or GL's (made
// surfaceless: no window takes it): released, and took is false.
when USE_WGPU {
@(private)
take_preloaded_wgpu :: proc(warp: bool) -> (g: Wgpu_State, took: bool) {
	sync.guard(&preload.lock)
	if sync.atomic_load(&preload.state) == .Not_Started { return }
	join_worker()
	took = sync.atomic_load(&preload.state) == .Ready && preload.warp == warp && !preload.held.wg.gl
	if took {
		g = preload.held.wg
		preload.held = {}
	} else {
		discard_held()
	}
	sync.atomic_store(&preload.state, .Not_Started)
	return
}
}

@(private = "file")
make_preloaded_device :: proc() {
	fault_arms_set(preload.faults)
	ok: bool
	when USE_WGPU {
		// (no surface: the window's is made by init. No display either: a GL device made here is surfaceless, and a
		// window does not take it, wgpu_make_surface)
		ok = wgpu_create_device_here(&preload.held, {}, preload.warp, {})
		// (said already when the adapter answered; a failure before it has none)
		preload_adapter_say(ok ? (preload.held.wg.gl ? .GL : .Vulkan) : .None, ok ? &preload.held.wg : nil)
		base.start_mark("render: device made early")
		if ok {
			format, make := early_pipeline_format(preload.transparent, preload.space, .Unknown, COMPILES_SERIAL)
			wgpu_preload_shaders(&preload.held, format, make)
		}
	} else when USE_VULKAN {
		// (the device, its shaders, and the pipelines of a window's first frame in the format it will have: a window's frame image
		// is the renderer's own, BGRA8 in the blend space, so it is known before the window. On NVIDIA a pipeline is milliseconds)
		ok = vk_process_open() && vk_create_device(&preload.held, preload.warp)
		if ok {
			v := &preload.held.vk
			preload.adapter_name_len = copy(preload.adapter_name[:], vk_adapter_name(&preload.held))
			preload.adapter_software = v.cpu_adapter
		}
		preload_adapter_say(ok ? .Vulkan : .None)
		base.start_mark("render: device made early")
		if ok && vk_make_shaders(&preload.held) {
			format: vk.Format = preload.space == .Srgb ? .B8G8R8A8_UNORM : .B8G8R8A8_SRGB
			vk_instance_pipeline(&preload.held, format, false, false, false)
			vk_instance_pipeline(&preload.held, format, false, true, false)
			when WGPU_WINDOW_DEPTH { vk_depth_pipelines(&preload.held, format, true) }
		}
		vk_validation_flush()
	} else {
		ok = create_device(&preload.held, preload.warp ? .WARP : .HARDWARE)
	}
	when USE_D3D11 {
		base.start_mark("render: device made early")
		preload_adapter_say(ok ? .Vulkan : .None)
	}
	// (the state and the callback under done_lock: a callback given by preload_when_done is called once, here or there)
	sync.mutex_lock(&preload.done_lock)
	sync.atomic_store(&preload.state, ok ? .Ready : .Failed)
	done, user := preload.done, preload.user
	sync.mutex_unlock(&preload.done_lock)
	if done != nil { done(user) }
}

// `done(user)` once the device made early is Ready or Failed: on its thread when it is still being made, at once (on
// this one) when it is made already. For a loop that sleeps until an event, when the device was asked for by another
// (host's at the process's start). False: no device is being made or waits to be taken.
preload_when_done :: proc(done: proc(user: rawptr), user: rawptr) -> bool {
	sync.mutex_lock(&preload.done_lock)
	state := sync.atomic_load(&preload.state)
	if state == .Creating { preload.done, preload.user = done, user }
	sync.mutex_unlock(&preload.done_lock)
	switch state {
	case .Creating: return true
	case .Ready, .Failed: if done != nil { done(user) }; return true
	case .Not_Started: return false
	}
	return false
}

@(private = "file")
join_worker :: proc() {
	if preload.worker == nil { return }
	thread.join(preload.worker)
	thread.destroy(preload.worker)
	preload.worker = nil
}

// What the thread made, released (the whole of it, or what it made before it failed).
@(private = "file")
discard_held :: proc() {
	when USE_WGPU {
		g := &preload.held.wg
		wgpu_release_shaders(g)
		delete(g.pipes); delete(g.fx_pipes); delete(g.mip_pipes); delete(g.slug_pipes)
		wgpu_release_device(&preload.held)
		if g.shared != nil { free(g.shared) }
	} else when USE_VULKAN {
		_, backings := vk_release_device(&preload.held.vk, nil)
		delete(backings)
	} else {
		if preload.held.ctx != nil { preload.held.ctx->Release() }
		if preload.held.device != nil { preload.held.device->Release() }
	}
	preload.held = {}
}
