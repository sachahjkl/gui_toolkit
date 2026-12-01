package render

import "base:runtime"
import "core:fmt"
@(require) import "core:os"   // (DXC's files, on Windows)
import "core:strings"
import "core:math/bits"
import "core:sync"
import "core:thread"
import "core:time"
import win "core:sys/windows"

_ :: win       // (used on Windows only)
_ :: strings
import "vendor:directx/dxgi"
import "vendor:wgpu"
import base "../base"
import "../platform"

// WebGPU backend (TOOLKIT_RENDER=wgpu): wgpu-native over Direct3D 12 (or Vulkan). The same frame description as the
// Direct3D 11 backend (Frame_Data), the same shader logic ported to WGSL (rect.wgsl, filter.wgsl, mip.wgsl).
//
//   * Device, surface, formats, pipelines, textures, retained heaps, device loss: this file.
//   * frame_submit (passes, bind groups, filter passes), frame_begin / frame_end, presentation: wgpu_frame.odin.
//
// Differences from Direct3D 11 that shape the code:
//   * Nothing is immediate: constants live in a per-submit uniform arena (dynamic offsets) because every write is
//     applied before the submitted commands run.
//   * A frame is rendered through render passes: one per run of draw calls into the same target.
//   * No GenerateMips (mip.wgsl draws each level), no border sampler (done in the shaders), no frame statistics
//     (presentation estimates, see wgpu_present.odin).

WGPU_ADAPTER_LIMITS :: #config(TOOLKIT_WGPU_ADAPTER_LIMITS, false)   // ask for everything the adapter offers (more memory), else the defaults of WebGPU
WGPU_BACKEND :: #config(TOOLKIT_WGPU_BACKEND, "dx12" when SYSTEM_DIRECT3D else "vulkan")   // "dx12" | "vulkan" (no DX12 off Windows)
WGPU_DX12_COMPILER :: #config(TOOLKIT_WGPU_DX12_COMPILER, "auto")   // "fxc" (d3dcompiler, always there) | "dxc" (dxcompiler.dll + dxil.dll next to the program) | "auto": dxc when the DLLs are there (tools/tk fetch_wgpu)

@(private) WGPU_SLUG_SOURCE :: WGSL_RECT + "\n" + WGSL_SLUG   // as naga reads the Slug module (shaders.odin: MODULES)
@(private) WGPU_SLUG_DUAL_SOURCE :: WGSL_DUAL_ENABLE + "\n" + WGPU_SLUG_SOURCE + "\n" + WGSL_SLUG_DUAL   // text per colour stripe

@(private) ARENA_ALIGN :: 256           // minUniformBufferOffsetAlignment of every backend we use
@(private) PASS_CONSTANTS_SIZE :: 1280  // size_of(Pass_Constants), a multiple of ARENA_ALIGN

@(private) WGPU_ADAPTER_NAME_BYTES :: 128
@(private) WAIT_REQUEST_MAX_TRIES :: 5000   // about 1 ms each (wait_request)
@(private) SAMPLER_LOD_MAX_CLAMP :: 32
@(private) WGPU_MAX_TEXTURE_SIZE_DEFAULT :: 8192   // until the device has said its limit

// Compiles in the process. DXC (dxcompiler.dll) crashes the process when several devices compile at the same moment (the
// pixel tests run in parallel, one device each): on Direct3D 12 shaders are compiled one at a time. Elsewhere the
// toolkit's own pipelines compile side by side (shared: a window's first two on two threads, compile_own); an
// application's shader compiles alone (exclusive: an error that comes during it is its own, wgpu_app.odin).
@(private) g_compile_lock: sync.RW_Mutex

// Every compile alone in the process: Windows (DXC on Direct3D 12; FXC and Vulkan there kept with it).
@(private) COMPILES_SERIAL :: ODIN_OS == .Windows

@(private)
compile_own_begin :: proc() {
	when COMPILES_SERIAL { sync.rw_mutex_lock(&g_compile_lock) } else { sync.rw_mutex_shared_lock(&g_compile_lock) }
}

@(private)
compile_own_end :: proc() {
	when COMPILES_SERIAL { sync.rw_mutex_unlock(&g_compile_lock) } else { sync.rw_mutex_shared_unlock(&g_compile_lock) }
}

@(private)
Wgpu_Pipe :: struct {
	format:  wgpu.TextureFormat,
	replace: bool,
	depth:   Depth_Mode,
	pipe:    wgpu.RenderPipeline,
	dual:    bool,   // Slug text blended per channel (slug_dual.wgsl)
	ready:   bool,   // made; else a thread is making it (wgpu_pipe_find), and the others that want it wait for it
}

@(private)
Wgpu_Table :: struct {
	buf: wgpu.Buffer,
	cap: int,   // elements
	low: int,   // shrink_due
}

@(private)
Wgpu_Inst_Page :: struct {
	using table: Wgpu_Table,
	shadow: [dynamic]Rect_Inst,   // last bytes uploaded to buf (dirty-range diff)
}

// Shared with the callbacks wgpu-native calls (possibly from another thread): the renderer itself may move. Every field is atomic.
@(private)
Wgpu_Shared :: struct {
	lost:   bool,      // the device of `serial` is gone
	errors: int,
	serial: uintptr,   // the device the callbacks are heard from: the late word of an older one says nothing about it
	prof:   [GPU_QUERY_FRAMES]Wprof_State,   // the slots of the GPU time, written by their map's callback (wgpu_profile.odin)
}

// What a device is made of, out of the renderer while another is made (wgpu_recover).
@(private)
Wgpu_Device :: struct {
	instance: wgpu.Instance,
	adapter:  wgpu.Adapter,
	device:   wgpu.Device,
	queue:    wgpu.Queue,
	surface:  wgpu.Surface,
	panel:    ^Panel,
	gl:       bool,     // (Wgpu_State's: what the instance is, and the display it presents to)
	gl_display: rawptr,
	gl_xlib:  rawptr,
}

// What is one window's among the wgpu objects: Wgpu_State has the one drawn to, a Surface one set aside (Window_Target
// says the same of the rest, and moves with it).
Wgpu_Window :: struct {
	surface:       wgpu.Surface,
	surface_format: wgpu.TextureFormat,  // storage of the frame
	view_format:   wgpu.TextureFormat,   // how the frame is drawn into and read
	frame_tex:     wgpu.Texture,         // the surface texture of this frame, or the offscreen image
	frame_rtv:     wgpu.TextureView,     // not nil: the frame has its target
	configured:    bool,
	clear:         [4]f64,
	clear_pending: bool,                 // the frame target still has to be cleared (first pass of the frame)
	first_shown:   bool,                 // a frame of the window was presented (the first one shows the background before compiling)
	present_mode:  wgpu.PresentMode,
	alpha_mode:    wgpu.CompositeAlphaMode,   // the surface's, as configured (wgpu_surface_alpha)
	latency:       Present_Latency,         // wgpu_present.odin
	panel:         ^Panel,               // translucent window: the DirectComposition visual's swap chain panel (wgpu_dcomp.odin)
	// partial redraw (damage_wgpu.odin): wgpu-native has no present-with-damage in the pinned version, so a partial
	// frame draws into a persistent target (kept across frames, scissored to the region) and the whole target is then
	// copied to the surface and presented. `damage_target` holds the last full composite; `damage_size` its size.
	damage_target: wgpu.Texture,
	damage_view:   wgpu.TextureView,   // render into it (view_format)
	damage_sample: wgpu.TextureView,   // sample it when copying to the surface
	damage_size:   [2]int,
	damage_ready:  bool,               // the persistent target holds a valid full frame (else the next frame is full)
	damage_side:   wgpu.Texture,       // render.damage.verify: a whole frame for comparison (damage.odin)
	damage_side_view: wgpu.TextureView,
	damage_side_sample: wgpu.TextureView,
	damage_side_size: [2]int,
	damage_side_ready: bool,
	damage_clear:  wgpu.Texture,       // a texture of the clear color, copied into the region
	damage_clear_view: wgpu.TextureView,
	damage_clear_size: [2]int,
}

Wgpu_State :: struct {
	using window:  Wgpu_Window,          // the window drawn to
	shared:        ^Wgpu_Shared,
	instance:      wgpu.Instance,
	adapter:       wgpu.Adapter,
	device:        wgpu.Device,
	queue:         wgpu.Queue,
	backend_type:  wgpu.BackendType,
	adapter_name:  [WGPU_ADAPTER_NAME_BYTES]u8,
	adapter_name_len: int,
	cpu_adapter:   bool,
	max_tex:       int,
	can_timestamp: bool,                 // TimestampQuery (+ inside encoders)
	can_norm16:    bool,                 // TextureFormat16bitNorm: R16Unorm / RG16Unorm planes (10-bit video, wgpu_video.odin)
	fxc:           bool,                 // Direct3D 12 compiles the shaders with FXC (slow: seconds for the first frame's pipelines)
	gl:            bool,                 // the instance is wgpu's GL backend (wgpu_gl_linux.odin): Vulkan gave no adapter, or TOOLKIT_WGPU_BACKEND=gl
	gl_display:    rawptr,               // the display connection its EGL display was made for (nil: surfaceless, no window)
	gl_xlib:       rawptr,               // X11: the Xlib Display of its own its EGL display was made from (closed after the instance)
	gl_vulkan_why: [INIT_DETAIL_BYTES]u8, // Vulkan's refusal before GL was tried (empty: GL forced): the first half of a GL refusal's detail
	gl_vulkan_why_len: int,
	errors_seen:   int,                  // the device's error count at the last submit (wgpu_submit)
	surface_copy:  bool,                 // the surface's textures can be copied from (GL's cannot: a frame is composed into the kept target)
	// shaders, layouts, pipelines
	module_rect, module_rect_dual, module_fx, module_mip, module_slug, module_slug_dual: wgpu.ShaderModule,
	can_dual: bool,   // the device has dual-source blending
	bgl0, bgl1, bgl_fx, bgl_mip, bgl_app: wgpu.BindGroupLayout,
	pl_main, pl_fx, pl_mip, pl_app: wgpu.PipelineLayout,
	pipes, fx_pipes, mip_pipes, slug_pipes: [dynamic]Wgpu_Pipe,
	video:         Wgpu_Video,           // wgpu_video.odin
	s_atlas, s_img, s_wrap, s_fx, s_mip: wgpu.Sampler,
	dummy_r8, dummy_rgba, dummy_curves, dummy_bands: wgpu.Texture,
	dummy_r8_view, dummy_rgba_view, dummy_curves_view, dummy_bands_view: wgpu.TextureView,
	depth_tex:     wgpu.Texture,
	depth_view:    wgpu.TextureView,
	depth_size:    [2]int,
	// tables of the frame
	inst:          [dynamic]Wgpu_Inst_Page, // the frame's instances in pages of inst_page each (page_run)
	inst_page:     int,                  // instances one page holds: the device's largest buffer
	xforms, clips, points, grads, app_params: Wgpu_Table,
	max_buffer:    int,                  // bytes: the device's largest buffer (maxBufferSize)
	max_binding:   int,                  // bytes: the largest storage buffer a bind group binds (maxStorageBufferBindingSize)
	over_limit:    bool,                 // a frame passed a limit no page can split: said once
	arena:         wgpu.Buffer,
	arena_cap:     int,
	arena_used:    int,
	pf:            Wgpu_Prof,            // GPU time (wgpu_profile.odin)
	pipe_lock:     sync.Mutex,           // pipelines are made by the render thread and by the pre-warming thread: guards the lists
	pipe_made:     sync.Cond,            // a pipeline was made (with pipe_lock)
	prewarm:       ^thread.Thread,
	prewarm_stop:  bool,                 // (atomic) the renderer goes: the pre-warming thread makes no more pipelines
	early:         ^Wgpu_Early,          // the first frame's pipelines made with the device made early (wgpu_preload_shaders)
	prewarm_format: wgpu.TextureFormat,  // the view format it makes pipelines for (`view_format` changes with the window in use)
	// start-up costs, milliseconds (wgpu_costs)
	t_device, t_modules, t_pipelines: f64,
	n_pipelines: int,
	cpu: Wgpu_Cpu,
}

// Where the CPU time of a frame goes (TOOLKIT_WGPU_TRACE: averages printed once per second).
@(private)
Wgpu_Cpu :: struct {
	frames: int,
	begin, upload, encode, submit, present, acquire: f64,   // ms, summed
	since: time.Tick,
}

@(private)
uncaptured_error :: proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: wgpu.StringView, u1, u2: rawptr) {
	context = runtime.default_context()
	sh := (^Wgpu_Shared)(u1)
	if sh != nil { sync.atomic_add(&sh.errors, 1) }
	fmt.eprintln("render: wgpu error:", type, message)
}

@(private)
device_lost_cb :: proc "c" (device: ^wgpu.Device, reason: wgpu.DeviceLostReason, message: wgpu.StringView, u1, u2: rawptr) {
	context = runtime.default_context()
	// (Destroyed is a loss: wgpu-native gives that reason to every one, ErrorSinkRaw::handle_error of its lib.rs. The device the
	// renderer gave up itself is told apart by its serial)
	sh := (^Wgpu_Shared)(u1)
	if reason == .CallbackCancelled || sh == nil || uintptr(u2) != sync.atomic_load(&sh.serial) { return }
	fmt.eprintln("render: wgpu device lost:", reason, message)
	sync.atomic_store(&sh.lost, true)
}

// A loss the callback told of becomes the renderer's.
@(private)
wgpu_lost_poll :: proc(r: ^Renderer) {
	sh := r.wg.shared
	if sh != nil && sync.atomic_load(&sh.lost) { r.lost = true }
}

// QueueSubmit ends the process on a device gone (handle_error_fatal in wgpu-native's lib.rs): the calls that built the commands have
// said so by now, through device_lost_cb. False: nothing was submitted.
@(private)
wgpu_submit :: proc(r: ^Renderer, cb: wgpu.CommandBuffer) -> bool {
	wgpu_lost_poll(r)
	if r.lost { return false }
	// An error in the commands (a buffer past the device's limits, a pipeline GL's driver refused) invalidates them, and
	// QueueSubmit ends the process on invalid commands. wgpu reports the error to uncaptured_error during the call that
	// made it, so an error since the last submit skips this one: the frame is lost, the process is not. (The error was
	// printed: on Vulkan it is the renderer's bug all the same.)
	if r.wg.shared != nil {
		errors := sync.atomic_load(&r.wg.shared.errors)
		if errors != r.wg.errors_seen {
			r.wg.errors_seen = errors
			return false
		}
	}
	wgpu.QueueSubmit(r.wg.queue, {cb})
	return true
}

// DevicePoll, for the same reason. `events`: the callbacks that wait for InstanceProcessEvents too.
@(private)
wgpu_poll :: proc(r: ^Renderer, wait: bool, events := false) {
	wgpu_lost_poll(r)
	if r.lost { return }
	wgpu.DevicePoll(r.wg.device, b32(wait))
	if events { wgpu.InstanceProcessEvents(r.wg.instance) }
}

@(private)
Request :: struct {
	adapter: wgpu.Adapter,
	device:  wgpu.Device,
	done:    bool,
	ok:      bool,
	backend: string,                  // wgpu's name of the backend asked for, whose clause the reason is ("vulkan", "gl")
	why:     [INIT_DETAIL_BYTES]u8,   // a refusal's reason (the callback's message lives only during the callback)
	why_len: int,
}

// A request's reason, else `none`.
@(private)
request_why :: proc(req: ^Request, none: string) -> string {
	return req.why_len > 0 ? string(req.why[:req.why_len]) : none
}

// wgpu's clause about the backend asked for, from a refused adapter request's message: "No suitable graphics adapter
// found; noop not requested, vulkan drivers/libraries could not be loaded, ..." gives "vulkan drivers/libraries could not
// be loaded". Else the cause after "Caused by:", else the message. A slice of `message`.
@(private)
wgpu_failure_reason :: proc(message, backend: string) -> string {
	cause := message
	if i := strings.last_index(message, "Caused by:"); i >= 0 { cause = message[i + len("Caused by:"):] }
	cause = strings.trim_space(cause)
	rest := cause
	for piece in strings.split_multi_iterate(&rest, {",", ";"}) {
		p := strings.trim_space(piece)
		if len(p) > len(backend) && strings.has_prefix(p, backend) && p[len(backend)] == ' ' { return p }
	}
	return cause
}

@(private)
wait_request :: proc(g: ^Wgpu_State, req: ^Request) -> bool {
	for tries := 0; !req.done && tries < WAIT_REQUEST_MAX_TRIES; tries += 1 {
		wgpu.InstanceProcessEvents(g.instance)
		if !req.done { thread_sleep_1ms() }
	}
	return req.done && req.ok
}

// (thread_sleep_1ms, find_dxc: wgpu_core_windows.odin, wgpu_core_other.odin)

// Instance, (surface), adapter, device and queue. `hwnd` nil: no surface (offscreen). `fallback`: the software adapter.
//
// Run on a thread of its own: Direct3D 12 and DXGI raise and catch C++ exceptions (0xE06D7363) while they probe adapters,
// and a vectored exception handler that treats every exception as fatal (the one of Odin's test runner, debuggers' `break
// on first chance` options) would stop the process on them. Only the thread that makes the calls sees them.
// Makes the wgpu surface for the native handles the platform package filled. `.None`: an offscreen window, no surface.
// The system's handles go through wgpu_surface_from_handles (wgpu_surface_windows.odin: a translucent window through
// DirectComposition; wgpu_surface_linux.odin: Wayland / XCB). The renderer's device, present, resize and capture are the
// same code afterwards, whatever made the surface.
// Never on an instance that has given no adapter: wgpuInstanceCreateSurface ends the process when the instance has no
// backend (no-graphics.md), and an adapter is the proof that it has one. Nor on a GL instance made for another display
// connection (or for none): its EGL display cannot present to this window.
@(private)
wgpu_make_surface :: proc(r: ^Renderer, h: platform.Surface_Handles) -> wgpu.Surface {
	if h.backend == .None || r.wg.instance == nil || r.wg.adapter == nil { return nil }
	if r.wg.gl && h.display != r.wg.gl_display { return nil }
	return wgpu_surface_from_handles(r, h)
}

// `display`: the window whose display connection a GL instance is made for (the window's own handles, or those of a
// recovery that makes no surface yet); {}: none, an offscreen renderer.
@(private)
wgpu_create_device :: proc(r: ^Renderer, surface: platform.Surface_Handles, fallback: bool, display := platform.Surface_Handles{}) -> bool {
	Job :: struct { r: ^Renderer, surface, display: platform.Surface_Handles, fallback, ok: bool }
	if r.wg.shared == nil { r.wg.shared = new(Wgpu_Shared) }   // with the caller's allocator (a thread's default one differs under a tracking allocator)
	job := Job{r, surface, surface.backend != .None ? surface : display, fallback, false}
	t0 := time.tick_now()
	defer r.wg.t_device = time.duration_milliseconds(time.tick_since(t0))
	th := thread.create_and_start_with_data(&job, proc(data: rawptr) {
		j := (^Job)(data)
		j.ok = wgpu_create_device_here(j.r, j.surface, j.fallback, j.display)
	})
	thread.join(th)
	thread.destroy(th)
	return job.ok
}

// The instance and its adapter, Vulkan (or Direct3D 12) first. Linux: when that gives none, or TOOLKIT_WGPU_BACKEND=gl,
// an instance of wgpu's GL backend for the display of `display` (no-graphics.md, "The GL fallback"). Never GL when
// Vulkan gave an adapter: Vulkan draws everything the renderer has, GL only most of it. Vulkan's refusal, when GL was
// tried after it, is kept (Wgpu_State.gl_vulkan_why): it is the sentence's, the driver a person is told to install.
@(private)
wgpu_open_adapter :: proc(r: ^Renderer, req: ^Request, fallback: bool, display: platform.Surface_Handles) -> bool {
	g := &r.wg
	forced := wgpu_gl_forced()
	if !forced && wgpu_open_instance(g, req, false, {}, fallback) { return true }
	if !WGPU_GL_FALLBACK { return init_fail(r, .No_Driver, request_why(req, "no adapter")) }
	vulkan := forced ? "" : request_why(req, "no adapter")
	g.gl_vulkan_why_len = copy(g.gl_vulkan_why[:], vulkan)
	if !forced && g.instance != nil { wgpu.InstanceRelease(g.instance); g.instance = nil }
	req^ = {}
	// X11: an Xlib connection of the GL instance's own (wgpu-hal's EGL takes an Xlib display only; XCB is a todo!() there)
	xlib: rawptr
	screen: i32
	when WGPU_GL_FALLBACK {
		if display.backend == .X11 {
			why: string
			xlib, screen, why = platform.xlib_display_open()
			if xlib == nil {
				buf: [INIT_DETAIL_BYTES]u8
				return wgpu_gl_refuse(r, fmt.bprintf(buf[:], "no Xlib connection for its EGL display on X11 (%s)", why))
			}
		}
	}
	if wgpu_open_instance(g, req, true, wgpu_gl_display(display, xlib, screen), fallback) {
		g.gl_display, g.gl_xlib = display.display, xlib
		return true
	}
	when WGPU_GL_FALLBACK {
		if g.instance != nil { wgpu.InstanceRelease(g.instance); g.instance = nil }   // (before its Xlib connection)
		platform.xlib_display_close(xlib)
	}
	return init_fail(r, .No_Driver, forced ? request_why(req, "no adapter") : string(g.gl_vulkan_why[:g.gl_vulkan_why_len]))
}

// A GL adapter refused for what it lacks: after Vulkan's refusal, both reasons (Vulkan's first: the sentence tells the
// person to install it).
@(private)
wgpu_gl_refuse :: proc(r: ^Renderer, why: string) -> bool {
	g := &r.wg
	buf: [INIT_DETAIL_BYTES]u8
	fmt.eprintfln("render: wgpu: OpenGL (%s) refused: it has %s", string(g.adapter_name[:g.adapter_name_len]), why)
	if g.gl_vulkan_why_len == 0 { return init_fail(r, .No_Driver, fmt.bprintf(buf[:], "OpenGL has %s", why)) }
	return init_fail(r, .No_Driver, fmt.bprintf(buf[:], "%s; OpenGL has %s", string(g.gl_vulkan_why[:g.gl_vulkan_why_len]), why))
}

// Makes the instance (`gl`: wgpu's GL backend, with `display`) and asks it for an adapter. False: no instance, or no
// adapter (req.why says why).
@(private)
wgpu_open_instance :: proc(g: ^Wgpu_State, req: ^Request, gl: bool, display: wgpu.NativeDisplayHandle, fallback: bool) -> bool {
	dxc_path := !gl && WGPU_DX12_COMPILER != "fxc" ? find_dxc() : ""
	backends := WGPU_BACKEND == "vulkan" ? wgpu.InstanceBackendFlags{.Vulkan} : wgpu.InstanceBackendFlags{.DX12}
	if gl { backends = {.GL} }
	extras := wgpu.InstanceExtras{
		chain = {sType = .InstanceExtras},
		backends = backends,
		dx12ShaderCompiler = dxc_path != "" ? .Dxc : .Fxc,
		dxcPath = dxc_path,
		dcxMaxShaderModel = .V6_0,
		// (no gles3MinorVersion: wgpu-hal ignores it when EGL offers desktop OpenGL, and on an ES-only EGL a forced 3.2
		// refuses a 3.1 driver whose shaders can run. Whether they run is decided by wgpu_gl_pipelines)
		displayHandle = display,
	}
	g.fxc = SYSTEM_DIRECT3D && !gl && WGPU_BACKEND != "vulkan" && dxc_path == ""
	g.gl, g.gl_display = gl, nil
	req.backend = gl ? "gl" : WGPU_BACKEND
	g.instance = wgpu.CreateInstance(&{nextInChain = &extras.chain})
	if g.instance == nil {
		req.why_len = copy(req.why[:], "no instance")
		return false
	}
	return wgpu_request_adapter(g, req, nil, fallback)
}

@(private)
wgpu_create_device_here :: proc(r: ^Renderer, surface: platform.Surface_Handles, fallback: bool, display: platform.Surface_Handles) -> bool {
	g := &r.wg
	// The adapter before the surface: wgpuInstanceCreateSurface ends the process (a Rust panic) on an instance with no
	// backend, a machine without the driver; the adapter request says so and returns (no-graphics.md). On one GPU the
	// adapter found without the surface is the one that presents to it: asked again only when it cannot.
	req: Request
	if !wgpu_open_adapter(r, &req, fallback, display) { return false }
	g.adapter = req.adapter
	if surface.backend != .None {
		g.surface = wgpu_make_surface(r, surface)
		if g.surface == nil {
			buf: [64]u8   // (this thread's temporary allocator is never freed: it ends after this call)
			return init_fail(r, .No_Window, fmt.bprintf(buf[:], "no surface for a %v window", surface.backend))
		}
		if !wgpu_surface_fits(g) {
			wgpu.AdapterRelease(g.adapter)
			g.adapter = nil
			req = {backend = req.backend}
			if !wgpu_request_adapter(g, &req, g.surface, fallback) {
				return init_fail(r, .No_Window, req.why_len > 0 ? string(req.why[:req.why_len]) : "no adapter presents to it")
			}
			g.adapter = req.adapter
		}
	}

	info, _ := wgpu.AdapterGetInfo(g.adapter)
	g.backend_type = info.backendType
	g.cpu_adapter = info.adapterType == .CPU
	g.adapter_name_len = copy(g.adapter_name[:], info.description)
	// (GL: what the context is, for a report: wgpu-hal puts GL_VERSION in one of these, and its GLSL version decides what
	// naga can write, wgpu_gl_pipelines)
	if g.gl { fmt.eprintfln("render: wgpu: GL adapter: vendor %q, device %q, description %q, architecture %q", info.vendor, info.device, info.description, info.architecture) }
	wgpu.AdapterInfoFreeMembers(info)
	// (the device made early: its adapter is said now, a window's CPU stage waits for it, not for the device)
	if r == &preload.held { preload_adapter_say(g.gl ? .GL : .Vulkan, g) }

	limits, _ := wgpu.AdapterGetLimits(g.adapter)
	g.max_tex = int(limits.maxTextureDimension2D)
	when WGPU_GL_FALLBACK {
		if g.gl { if why := wgpu_gl_lacks(limits); why != "" { return wgpu_gl_refuse(r, why) } }
	}
	features: [dynamic]wgpu.FeatureName
	defer delete(features)
	if wgpu.AdapterHasFeature(g.adapter, .TimestampQuery) && wgpu.AdapterHasFeature(g.adapter, .TimestampQueryInsideEncoders) {
		append(&features, wgpu.FeatureName.TimestampQuery, wgpu.FeatureName.TimestampQueryInsideEncoders)
		g.can_timestamp = true
	} else { g.can_timestamp = false }
	g.can_norm16 = bool(wgpu.AdapterHasFeature(g.adapter, .TextureFormat16bitNorm))
	if g.can_norm16 { append(&features, wgpu.FeatureName.TextureFormat16bitNorm) }
	g.can_dual = bool(wgpu.AdapterHasFeature(g.adapter, .DualSourceBlending))
	if g.can_dual { append(&features, wgpu.FeatureName.DualSourceBlending) }
	serial := sync.atomic_add(&g.shared.serial, 1) + 1
	dd := wgpu.DeviceDescriptor{
		label = "gui_toolkit",
		requiredFeatureCount = len(features), requiredFeatures = raw_data(features),
		// (GL: its own limits, every one of them below WebGPU's defaults on some driver, where asking for the defaults
		// fails the device; wgpu_gl_lacks checked those the renderer needs)
		requiredLimits = WGPU_ADAPTER_LIMITS || g.gl ? &limits : nil,
		deviceLostCallbackInfo = {mode = .AllowSpontaneos, callback = device_lost_cb, userdata1 = g.shared, userdata2 = rawptr(serial)},
		uncapturedErrorCallbackInfo = {callback = uncaptured_error, userdata1 = g.shared},
	}
	req = {backend = req.backend}
	device_cb :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: wgpu.StringView, u1, u2: rawptr) {
		req := (^Request)(u1)
		req.done, req.ok, req.device = true, status == .Success, device
		if status != .Success {
			context = runtime.default_context()
			req.why_len = copy(req.why[:], wgpu_failure_reason(string(message), req.backend))
		}
	}
	wgpu.AdapterRequestDevice(g.adapter, &dd, {mode = .AllowSpontaneos, callback = device_cb, userdata1 = &req})
	if !wait_request(g, &req) { return init_fail(r, .Failed, request_why(&req, "the adapter gave no device")) }
	g.device = req.device
	// (the errors said so far were the device before this one's, a device lost and its calls after: the first submit of
	// this one is not skipped for them, wgpu_submit)
	if g.shared != nil { g.errors_seen = sync.atomic_load(&g.shared.errors) }
	g.queue = wgpu.DeviceGetQueue(g.device)
	if g.queue == nil { return init_fail(r, .Failed, "the device has no queue") }
	// (what the device was given, not the adapter: the defaults unless WGPU_ADAPTER_LIMITS or GL asked for the adapter's)
	dl, _ := wgpu.DeviceGetLimits(g.device)
	wgpu_set_limits(g, int(dl.maxBufferSize), int(dl.maxStorageBufferBindingSize))
	when WGPU_GL_FALLBACK {
		if g.gl {
			buf: [INIT_DETAIL_BYTES]u8
			if why := wgpu_gl_probe(g, buf[:]); why != "" { return wgpu_gl_refuse(r, why) }
		}
	}
	return true
}

// Asks the instance for an adapter (`surface`: one that presents to it; nil: any) and waits for the answer. A refusal's
// reason is in req.why.
@(private)
wgpu_request_adapter :: proc(g: ^Wgpu_State, req: ^Request, surface: wgpu.Surface, fallback: bool) -> bool {
	adapter_cb :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: wgpu.StringView, u1, u2: rawptr) {
		req := (^Request)(u1)
		req.done, req.ok, req.adapter = true, status == .Success, adapter
		if status != .Success {
			context = runtime.default_context()
			req.why_len = copy(req.why[:], wgpu_failure_reason(string(message), req.backend))
		}
	}
	opts := wgpu.RequestAdapterOptions{powerPreference = .HighPerformance, forceFallbackAdapter = b32(fallback), compatibleSurface = surface}
	wgpu.InstanceRequestAdapter(g.instance, &opts, {mode = .AllowSpontaneos, callback = adapter_cb, userdata1 = req})
	return wait_request(g, req)
}

// A window's renderer from the device made early (device_preload.odin): it was made without a surface, so the window's is
// made here on its instance, and the adapter must be able to present to it. False: no device was made early, or that one
// cannot serve this window (released): the caller makes its own.
@(private)
wgpu_take_preloaded_device :: proc(r: ^Renderer, surface: platform.Surface_Handles) -> bool {
	if !take_preloaded_device(r, warp = false) { return false }
	g := &r.wg
	g.surface = wgpu_make_surface(r, surface)
	fits := wgpu_surface_fits(g)
	if !fits {
		fmt.eprintln("render: wgpu: the adapter made early cannot present to this window: another is asked for")
		wgpu_release_shaders(g)
		wgpu_release_device(r)
	}
	return fits
}

// The adapter can present to the surface, one made after it.
@(private)
wgpu_surface_fits :: proc(g: ^Wgpu_State) -> bool {
	if g.surface == nil { return false }
	caps, st := wgpu.SurfaceGetCapabilities(g.surface, g.adapter)
	defer wgpu.SurfaceCapabilitiesFreeMembers(caps)
	return st == .Success && caps.formatCount > 0
}

// The name of the adapter and the graphics API wgpu chose, for logs and reports ("NVIDIA GeForce RTX 4070 SUPER (D3D12)").
adapter_description :: proc(r: ^Renderer) -> string {
	when USE_WGPU {
		return fmt.tprintf("%s (%s)", string(r.wg.adapter_name[:r.wg.adapter_name_len]), wgpu_api_name(r.wg.backend_type))
	} else when USE_VULKAN {
		return fmt.tprintf("%s (Vulkan)", vk_adapter_name(r))
	} else {
		return "Direct3D 11"
	}
}

// What draws the frames, for a person to send with a report of slowness: the adapter's name, the graphics API, and whether
// it is a software rasterizer (WARP, llvmpipe), which is slow whatever the program does. Strings in temp memory.
Adapter_Info :: struct {
	name:     string,   // "NVIDIA GeForce RTX 4070 SUPER", "Microsoft Basic Render Driver"
	api:      string,   // "Direct3D 11", "Vulkan", "D3D12", "OpenGL", "OpenGL ES"
	software: bool,
}

// The graphics API of a wgpu backend as a person reads it. wgpu's GL backend reports the context it got: OpenGL for a
// desktop core context (what wgpu-hal asks first where EGL offers it, as Mesa's does), OpenGL ES for an ES one.
@(private)
wgpu_api_name :: proc(t: wgpu.BackendType) -> string {
	#partial switch t {
	case .OpenGLES: return "OpenGL ES"
	case .OpenGL:   return "OpenGL"
	}
	return fmt.tprintf("%v", t)
}

// The adapter of the renderer's device. Asks the driver nothing that waits: the names were read when the device was made
// (WebGPU), or come from the device's own adapter object (Direct3D).
adapter_info :: proc(r: ^Renderer) -> Adapter_Info {
	when USE_WGPU {
		return {name = strings.clone(string(r.wg.adapter_name[:r.wg.adapter_name_len]), context.temp_allocator), api = wgpu_api_name(r.wg.backend_type), software = r.wg.cpu_adapter}
	} else when USE_VULKAN {
		return {name = strings.clone(vk_adapter_name(r), context.temp_allocator), api = "Vulkan", software = r.vk.cpu_adapter}
	} else {
		return d3d_adapter_info(r)
	}
}

// Whether the frame is stored in half floats: a transparent window blended in linear light, which its compositor takes with its
// alpha (premultiplied: DirectComposition's panel), on a surface that offers them. A surface composited opaque (Vulkan on X11
// and Wayland: the alpha mode is Opaque there) is 8 bits a channel, as an opaque window's: in half floats a compositor that has
// no format without alpha for them reads the alpha all the same, and what is drawn past [0, 1] (a highlight, a halo) showed as
// bars of white, or of the desktop behind the window, where 8 bits clamp it.
@(private)
wgpu_wants_fp16 :: proc(transparent: bool, space: Blend_Space, premultiplied, surface_has_fp16: bool) -> bool {
	return transparent && space == .Linear && premultiplied && surface_has_fp16
}

// The format a frame is drawn in (its view): half floats, else BGRA8 read through an sRGB view in linear light.
@(private)
wgpu_view_format :: proc(fp16: bool, space: Blend_Space) -> wgpu.TextureFormat {
	return fp16 ? .RGBA16Float : (space == .Srgb ? .BGRA8Unorm : .BGRA8UnormSrgb)
}

// Storage and view formats of the frame for the renderer's blend space (the Direct3D swap chain's choices).
@(private)
wgpu_frame_formats :: proc(r: ^Renderer) {
	g := &r.wg
	has_fp16 := false
	if r.transparent && g.surface != nil && g.adapter != nil {
		caps, st := wgpu.SurfaceGetCapabilities(g.surface, g.adapter)
		defer wgpu.SurfaceCapabilitiesFreeMembers(caps)
		if st == .Success {
			for i in 0 ..< caps.formatCount { if caps.formats[i] == .RGBA16Float { has_fp16 = true } }
		}
	}
	fp16 := wgpu_wants_fp16(r.transparent, r.space, wgpu_surface_alpha_translucent(r) == .Premultiplied, has_fp16)
	if r.half_float_offscreen && g.surface == nil { fp16 = true }   // (init_offscreen's half_float: a translucent window's frame, for a test)
	g.surface_format = fp16 ? .RGBA16Float : .BGRA8Unorm
	g.view_format = wgpu_view_format(fp16, r.space)
	// (GL: no view of another format, wgpu's downlevel flags VIEW_FORMATS and SURFACE_VIEW_FORMATS. The frame is then
	// stored in its view format: BGRA8UnormSrgb holds the same bytes, sRGB-encoded, that the Unorm frame read through an
	// sRGB view does, so captures and read-backs read it the same)
	if g.gl { g.surface_format = g.view_format }
	r.frame_format = fp16 ? dxgi.FORMAT.R16G16B16A16_FLOAT : dxgi.FORMAT.B8G8R8A8_UNORM
}

@(private)
wgpu_init :: proc(r: ^Renderer, surface: platform.Surface_Handles, size: [2]int, transparent := false, space := Blend_Space.Linear) -> bool {
	r.hwnd = win.HWND(surface.hwnd)   // (nil off Windows)
	r.surface_handles = surface
	r.size = size
	r.transparent, r.transparent_asked = transparent, transparent
	r.space = space
	if !wgpu_take_preloaded_device(r, surface) { wgpu_create_device(r, surface, false) or_return }
	base.start_mark("render: device and surface")
	wgpu_frame_formats(r)
	if !wgpu_configure_surface(r) { return init_fail(r, .No_Window, "the surface cannot be configured") }
	base.start_mark("render: surface configured")
	if !wgpu_init_pipeline(r) { return r.failure.error != .None ? false : init_fail(r, .Failed, "the shaders cannot be made") }
	base.start_mark("render: shaders")
	return true
}

@(private)
wgpu_init_offscreen :: proc(r: ^Renderer, size: [2]int, warp := false, space := Blend_Space.Linear) -> bool {
	r.size = size
	r.space = space
	r.warp = warp
	if !take_preloaded_device(r, warp) && !wgpu_create_device(r, {}, warp) {
		wgpu_release_device(r)
		if warp || !wgpu_create_device(r, {}, true) { return false }
		r.warp = true
	}
	wgpu_frame_formats(r)
	if !wgpu_create_offscreen(r) { return init_fail(r, .Failed, "the offscreen image cannot be made") }
	if !wgpu_init_pipeline(r) { return r.failure.error != .None ? false : init_fail(r, .Failed, "the shaders cannot be made") }
	return true
}

@(private)
wgpu_create_offscreen :: proc(r: ^Renderer) -> bool {
	g := &r.wg
	vf := [1]wgpu.TextureFormat{g.view_format}
	g.frame_tex = wgpu.DeviceCreateTexture(g.device, &{
		label = "offscreen frame", usage = {.RenderAttachment, .CopySrc, .TextureBinding},
		dimension = ._2D, size = {u32(r.size.x), u32(r.size.y), 1}, format = g.surface_format,
		mipLevelCount = 1, sampleCount = 1,
		viewFormatCount = g.view_format != g.surface_format ? 1 : 0, viewFormats = raw_data(vf[:]),
	})
	if g.frame_tex == nil { return false }
	g.frame_rtv = wgpu.TextureCreateView(g.frame_tex, &{
		format = g.view_format, dimension = ._2D, mipLevelCount = 1, arrayLayerCount = 1, aspect = .All,
	})
	r.buffer_size, r.source_size = r.size, r.size
	return g.frame_rtv != nil
}

// How the compositor blends the surface: as wgpu_surface_alpha_translucent says, but a frame that is opaque (frame_begin's
// clear, window_alpha.odin) takes .Opaque where the surface offers it: its alpha is then never read, and nothing of the
// desktop can show through an opaque theme. The format does not follow this (wgpu_frame_formats asks the translucent mode):
// a change of it reconfigures the surface alone.
@(private)
wgpu_surface_alpha :: proc(r: ^Renderer) -> wgpu.CompositeAlphaMode {
	translucent := wgpu_surface_alpha_translucent(r)
	if !r.opaque_frames || translucent == .Opaque || r.wg.surface == nil { return translucent }
	caps, st := wgpu.SurfaceGetCapabilities(r.wg.surface, r.wg.adapter)
	defer wgpu.SurfaceCapabilitiesFreeMembers(caps)
	if st != .Success { return translucent }
	return wgpu_window_alpha(true, translucent, caps.alphaModes[:caps.alphaModeCount])
}

// How the compositor blends a translucent frame of the surface: Windows' translucent windows through DirectComposition's
// panel; an overlay (its handles' see_through) with an alpha mode the surface offers, premultiplied first, or the windows
// below it would show black; every other window opaque.
@(private)
wgpu_surface_alpha_translucent :: proc(r: ^Renderer) -> wgpu.CompositeAlphaMode {
	if r.transparent && r.wg.panel != nil { return .Premultiplied }
	if !r.surface_handles.see_through || r.wg.surface == nil { return .Opaque }
	caps, st := wgpu.SurfaceGetCapabilities(r.wg.surface, r.wg.adapter)
	defer wgpu.SurfaceCapabilitiesFreeMembers(caps)
	if st != .Success { return .Opaque }
	offered := caps.alphaModes[:caps.alphaModeCount]
	for want in ([]wgpu.CompositeAlphaMode{.Premultiplied, .Inherit, .Unpremultiplied}) {
		for m in offered { if m == want { return want } }
	}
	return .Opaque
}

// (Re)configures the surface for the current size, format, present mode and latency.
@(private)
wgpu_configure_surface :: proc(r: ^Renderer) -> bool {
	g := &r.wg
	if g.surface == nil || r.lost { return true }   // (lost: SurfaceConfigure ends the process on a device gone; the recovery configures)
	t_start := time.tick_now()
	t_drain := time.tick_now()
	wgpu_drop_frame(r)
	wgpu_query_tearing(r)
	vf := [1]wgpu.TextureFormat{g.view_format}
	extras := wgpu.SurfaceConfigurationExtras{chain = {sType = .SurfaceConfigurationExtras}, desiredMaximumFrameLatency = wgpu_frame_latency(r)}
	// CopySrc only where the surface offers it: SurfaceConfigure ends the process on a usage it lacks, and GL's surface
	// is a render target only. Without it a frame is composed into the kept target (wgpu_damage_setup), which a copy
	// and a capture then read.
	// (and only a format it offers, for the same reason: GL's sRGB format depends on the EGL config. Vulkan's surfaces
	// all offer the two the renderer uses)
	g.surface_copy = false
	if caps, st := wgpu.SurfaceGetCapabilities(g.surface, g.adapter); st == .Success {
		g.surface_copy = .CopySrc in caps.usages
		offered := false
		for f in caps.formats[:caps.formatCount] { if f == g.surface_format { offered = true } }
		wgpu.SurfaceCapabilitiesFreeMembers(caps)
		if !offered {
			fmt.eprintfln("render: wgpu: the surface offers no %v", g.surface_format)
			return false
		}
	}
	usage := wgpu.TextureUsageFlags{.RenderAttachment}
	if g.surface_copy { usage += {.CopySrc} }
	cfg := wgpu.SurfaceConfiguration{
		nextInChain = &extras.chain,
		device = g.device, format = g.surface_format, usage = usage,
		width = u32(max(r.size.x, 1)), height = u32(max(r.size.y, 1)),
		viewFormatCount = g.view_format != g.surface_format ? 1 : 0, viewFormats = raw_data(vf[:]),
		alphaMode = wgpu_surface_alpha(r), presentMode = wgpu_pick_present_mode(r),
	}
	g.present_mode = cfg.presentMode
	g.alpha_mode = cfg.alphaMode
	t_conf := time.tick_now()
	wgpu.SurfaceConfigure(g.surface, &cfg)
	if wgpu_trace() { fmt.eprintfln("wgpu: configure %dx%d: present %v (tearing mode asked: %v), drain %.2f ms, SurfaceConfigure %.2f ms", r.size.x, r.size.y, cfg.presentMode, r.present.mode, time.duration_milliseconds(time.tick_diff(t_start, t_drain)), time.duration_milliseconds(time.tick_since(t_conf))) }
	g.configured = true
	r.buffer_size, r.source_size = r.size, r.size
	present_reset_wgpu(r)
	wgpu_latency_start(r)
	return true
}

// Drops the texture of the frame in progress (before a reconfigure, a resize, a destroy). An offscreen image stays: it is the frame's for good.
@(private)
wgpu_drop_frame :: proc(r: ^Renderer) {
	if r.wg.surface != nil { wgpu_release_frame(&r.wg) }
}

// The frame's texture and view, whatever they are.
@(private)
wgpu_release_frame :: proc(g: ^Wgpu_State) {
	if g.frame_rtv != nil { wgpu.TextureViewRelease(g.frame_rtv); g.frame_rtv = nil }
	if g.frame_tex != nil { wgpu.TextureRelease(g.frame_tex); g.frame_tex = nil }
}

// (no surface: a recovery half done. The size is kept for the one that makes it)
@(private)
wgpu_resize :: proc(r: ^Renderer, size: [2]int) {
	if size.x <= 0 || size.y <= 0 || size == r.size { return }
	r.size = size
	wgpu_configure_surface(r)
}

// Remake the offscreen target at `size` (a headless window that resized). False (the old one is kept): no device.
@(private)
wgpu_resize_offscreen :: proc(r: ^Renderer, size: [2]int) -> bool {
	g := &r.wg
	if r.surface_handles.backend != .None || g.device == nil { return false }   // a windowed renderer: resize is the one to call
	wgpu_release_frame(g)
	r.size = size
	return wgpu_create_offscreen(r)
}

@(private)
wgpu_set_blend_space :: proc(r: ^Renderer, space: Blend_Space) {
	if space == r.space { return }
	r.space = space
	r.text = text_rendering_default(space)
	release_targets(r)
	r.space_epoch += 1
	wgpu_retarget(r)
	r.swap_space = r.space_epoch
}

// The window the renderer holds draws in `r.space`: its formats, and what follows them.
@(private)
wgpu_retarget :: proc(r: ^Renderer) {
	g := &r.wg
	wgpu_damage_release_target(r)   // its format follows the blend space: made again on the next partial frame
	wgpu_frame_formats(r)
	if g.surface != nil {
		wgpu_dcomp_color_space(r)
		wgpu_configure_surface(r)
		wgpu_dcomp_color_space(r)
	} else if g.frame_tex != nil {
		wgpu_release_frame(g)
		wgpu_create_offscreen(r)
	}
}

////////////////////////////////
// Pipelines

@(private)
wgpu_module :: proc(g: ^Wgpu_State, label: string, code: string) -> wgpu.ShaderModule {
	source := code
	owned := false
	// (GL: `image` through one sampler, wgpu_gl_source. Every other backend compiles the WGSL as it is)
	when WGPU_GL_FALLBACK { if g.gl { source, owned = wgpu_gl_source(code, runtime.heap_allocator()) } }
	defer if owned { delete(source, runtime.heap_allocator()) }
	src := wgpu.ShaderSourceWGSL{chain = {sType = .ShaderSourceWGSL}, code = source}
	return wgpu.DeviceCreateShaderModule(g.device, &{nextInChain = &src.chain, label = label})
}

@(private)
bgl_buffer :: proc(binding: u32, vis: wgpu.ShaderStageFlags, type: wgpu.BufferBindingType, dyn: bool, min_size: u64) -> wgpu.BindGroupLayoutEntry {
	return {binding = binding, visibility = vis, buffer = {type = type, hasDynamicOffset = b32(dyn), minBindingSize = min_size}}
}

@(private)
bgl_texture :: proc(binding: u32, vis: wgpu.ShaderStageFlags) -> wgpu.BindGroupLayoutEntry {
	return {binding = binding, visibility = vis, texture = {sampleType = .Float, viewDimension = ._2D}}
}

@(private)
bgl_sampler :: proc(binding: u32, vis: wgpu.ShaderStageFlags) -> wgpu.BindGroupLayoutEntry {
	return {binding = binding, visibility = vis, sampler = {type = .Filtering}}
}

// Shaders, bind group layouts, samplers and the placeholders for unbound slots: what every pipeline and frame of the
// device needs, made once per device (on the thread that makes the device, when it is made early).
@(private)
wgpu_make_shaders :: proc(g: ^Wgpu_State) {
	t0 := time.tick_now()
	g.module_rect = wgpu_module(g, "rect.wgsl", WGSL_RECT)
	g.module_fx = wgpu_module(g, "filter.wgsl", WGSL_FILTER)
	g.module_mip = wgpu_module(g, "mip.wgsl", WGSL_MIP)
	g.t_modules = time.duration_milliseconds(time.tick_since(t0))
	VF :: wgpu.ShaderStageFlags{.Vertex, .Fragment}
	V :: wgpu.ShaderStageFlags{.Vertex}
	F :: wgpu.ShaderStageFlags{.Fragment}
	e0 := [?]wgpu.BindGroupLayoutEntry{
		bgl_buffer(0, VF, .Uniform, true, size_of(Globals)),
		bgl_buffer(1, VF, .Uniform, true, size_of(Replay_Constants)),
		bgl_buffer(2, V, .ReadOnlyStorage, false, 0),
		bgl_buffer(3, F, .ReadOnlyStorage, false, 0),
		bgl_buffer(4, F, .ReadOnlyStorage, false, 0),
		bgl_buffer(5, F, .ReadOnlyStorage, false, 0),
		bgl_buffer(6, VF, .ReadOnlyStorage, false, 0),
		bgl_buffer(7, F, .ReadOnlyStorage, false, 0),
		bgl_buffer(8, F, .ReadOnlyStorage, false, 0),
		bgl_buffer(9, F, .ReadOnlyStorage, false, 0),
		bgl_sampler(10, F), bgl_sampler(11, F), bgl_sampler(12, F),
	}
	g.bgl0 = wgpu.DeviceCreateBindGroupLayout(g.device, &{label = "tables", entryCount = len(e0), entries = raw_data(e0[:])})
	// the glyph atlas, images, the backdrop of a blend; the Slug curve and band textures (the rect shaders do not use the last two)
	// (GL: binding 5, the one sampler of `image`, the batch's: wgpu_gl_source, walk_bind)
	e1 := [?]wgpu.BindGroupLayoutEntry{
		bgl_texture(0, F), bgl_texture(1, F), bgl_texture(2, F), bgl_texture(3, F),
		{binding = 4, visibility = F, texture = {sampleType = .Uint, viewDimension = ._2D}},
		bgl_sampler(5, F),
	}
	n1 := g.gl ? len(e1) : len(e1) - 1
	g.bgl1 = wgpu.DeviceCreateBindGroupLayout(g.device, &{label = "textures", entryCount = uint(n1), entries = raw_data(e1[:])})
	efx := [?]wgpu.BindGroupLayoutEntry{
		bgl_buffer(0, F, .Uniform, true, PASS_CONSTANTS_SIZE), bgl_texture(1, F), bgl_texture(2, F), bgl_sampler(3, F),
	}
	g.bgl_fx = wgpu.DeviceCreateBindGroupLayout(g.device, &{label = "filter", entryCount = len(efx), entries = raw_data(efx[:])})
	emip := [?]wgpu.BindGroupLayoutEntry{bgl_texture(0, F), bgl_sampler(1, F)}
	g.bgl_mip = wgpu.DeviceCreateBindGroupLayout(g.device, &{label = "mip", entryCount = len(emip), entries = raw_data(emip[:])})
	l_main := [2]wgpu.BindGroupLayout{g.bgl0, g.bgl1}
	g.pl_main = wgpu.DeviceCreatePipelineLayout(g.device, &{label = "main", bindGroupLayoutCount = 2, bindGroupLayouts = raw_data(l_main[:])})
	// application shaders (app.wgsl): group 2 = the draw's parameters and its four textures
	eapp := [?]wgpu.BindGroupLayoutEntry{
		bgl_buffer(0, F, .ReadOnlyStorage, false, 0), bgl_texture(1, F), bgl_texture(2, F), bgl_texture(3, F), bgl_texture(4, F),
	}
	g.bgl_app = wgpu.DeviceCreateBindGroupLayout(g.device, &{label = "app", entryCount = len(eapp), entries = raw_data(eapp[:])})
	l_app := [3]wgpu.BindGroupLayout{g.bgl0, g.bgl1, g.bgl_app}
	g.pl_app = wgpu.DeviceCreatePipelineLayout(g.device, &{label = "app", bindGroupLayoutCount = 3, bindGroupLayouts = raw_data(l_app[:])})
	g.pl_fx = wgpu.DeviceCreatePipelineLayout(g.device, &{label = "filter", bindGroupLayoutCount = 1, bindGroupLayouts = &g.bgl_fx})
	g.pl_mip = wgpu.DeviceCreatePipelineLayout(g.device, &{label = "mip", bindGroupLayoutCount = 1, bindGroupLayouts = &g.bgl_mip})

	sampler :: proc(g: ^Wgpu_State, mode: wgpu.AddressMode) -> wgpu.Sampler {
		return wgpu.DeviceCreateSampler(g.device, &{
			addressModeU = mode, addressModeV = mode, addressModeW = .ClampToEdge,
			magFilter = .Linear, minFilter = .Linear, mipmapFilter = .Linear, lodMinClamp = 0, lodMaxClamp = SAMPLER_LOD_MAX_CLAMP, maxAnisotropy = 1,
		})
	}
	g.s_atlas = sampler(g, .ClampToEdge)
	g.s_img = sampler(g, .ClampToEdge)
	g.s_wrap = sampler(g, .Repeat)
	g.s_fx = g.s_img
	wgpu.SamplerAddRef(g.s_fx)
	g.s_mip = g.s_img
	wgpu.SamplerAddRef(g.s_mip)

	dummy :: proc(g: ^Wgpu_State, format: wgpu.TextureFormat) -> (wgpu.Texture, wgpu.TextureView) {
		t := wgpu.DeviceCreateTexture(g.device, &{
			label = "empty", usage = {.TextureBinding}, dimension = ._2D, size = {1, 1, 1}, format = format, mipLevelCount = 1, sampleCount = 1,
		})
		return t, wgpu.TextureCreateView(t, nil)
	}
	g.dummy_r8, g.dummy_r8_view = dummy(g, .R8Unorm)
	g.dummy_rgba, g.dummy_rgba_view = dummy(g, .RGBA8Unorm)
	g.dummy_curves, g.dummy_curves_view = dummy(g, .RGBA16Float)
	g.dummy_bands, g.dummy_bands_view = dummy(g, .RG16Uint)
}

// What a renderer needs after its device: the shaders (wgpu_make_shaders) and its first texture slot; a window's
// pipelines start being made on a thread of their own.
@(private)
wgpu_init_pipeline :: proc(r: ^Renderer) -> bool {
	g := &r.wg
	// (made on the device's thread already when the device was made early: preload_device)
	if g.bgl0 == nil { wgpu_make_shaders(g) }

	if len(r.textures) == 0 {
		append(&r.textures, Texture_Data{})   // dummy slot 0
		r.corner_smoothing = 1
		r.blur_sigma_limit = DEFAULT_BLUR_SIGMA_LIMIT
		r.text = text_rendering_default(r.space)
	}
	ok := g.module_rect != nil && g.module_fx != nil && g.module_mip != nil
	// GL: the pipelines of every frame, before anything is submitted and before the pre-warming thread (error scopes are
	// the calling thread's in wgpu). A refusal is the renderer's failure (`r.failure`), which the callers keep.
	when WGPU_GL_FALLBACK {
		if ok && g.gl {
			buf: [INIT_DETAIL_BYTES]u8
			if why := wgpu_gl_pipelines(r, buf[:]); why != "" { return wgpu_gl_refuse(r, why) }
			if g.gl_vulkan_why_len > 0 {
				fmt.eprintfln("render: wgpu: Vulkan gives no adapter (%s): drawing with OpenGL (%s)", string(g.gl_vulkan_why[:g.gl_vulkan_why_len]), string(g.adapter_name[:g.adapter_name_len]))
				g.gl_vulkan_why_len = 0   // (once per device: a second window's pipelines are the same device's)
			}
		}
	}
	// (a window's: its start hides the compiles. An offscreen renderer (a test, an export) makes a pipeline when it first
	// draws with it: pre-warmed, each one compiled all eight and waited for them at its end, used or not)
	if ok && g.surface != nil { wgpu_prewarm_start(r) }
	return ok
}

@(private)
wgpu_blend :: proc() -> wgpu.BlendState {
	return {
		color = {operation = .Add, srcFactor = .SrcAlpha, dstFactor = .OneMinusSrcAlpha},
		alpha = {operation = .Add, srcFactor = .One, dstFactor = .OneMinusSrcAlpha},
	}
}

// Ensures a Depth32Float attachment of `size` exists for target-0 depth passes.
@(private)
wgpu_ensure_depth :: proc(r: ^Renderer, size: [2]int) -> bool {
	g := &r.wg
	if size.x <= 0 || size.y <= 0 || g.device == nil { return false }
	if g.depth_view != nil && g.depth_size == size { return true }
	wgpu_release_depth(g)
	g.depth_tex = wgpu.DeviceCreateTexture(g.device, &{
		label = "depth", usage = {.RenderAttachment}, dimension = ._2D,
		size = {u32(size.x), u32(size.y), 1}, format = .Depth32Float, mipLevelCount = 1, sampleCount = 1,
	})
	if g.depth_tex == nil { return false }
	g.depth_view = wgpu.TextureCreateView(g.depth_tex, &{
		format = .Depth32Float, dimension = ._2D, mipLevelCount = 1, arrayLayerCount = 1, aspect = .DepthOnly,
	})
	if g.depth_view == nil { wgpu_release_depth(g); return false }
	g.depth_size = size
	return true
}

@(private)
wgpu_release_depth :: proc(g: ^Wgpu_State) {
	if g.depth_view != nil { wgpu.TextureViewRelease(g.depth_view); g.depth_view = nil }
	if g.depth_tex != nil { wgpu.TextureRelease(g.depth_tex); g.depth_tex = nil }
	g.depth_size = {}
}

// The instanced-quad pipeline for a target of `format`; `replace`: no blending (FLAG_BLEND composites write their result).
// `dual`: blended per colour stripe (rect_dual.wgsl) for KIND_GLYPH + FLAG_LCD when the device takes it.
@(private)
wgpu_pipeline :: proc(r: ^Renderer, format: wgpu.TextureFormat, replace: bool, dual := false, depth := Depth_Mode.None) -> wgpu.RenderPipeline {
	return wgpu_instance_pipeline(r, format, replace, false, WGPU_RECT_DUAL && dual && !replace && depth != .Opaque && r.wg.can_dual, depth)
}

// Slug text (slug.wgsl): the same instances and bindings, its own entry points. `dual`: blended per colour stripe (slug_dual.wgsl),
// when the device takes it.
@(private)
wgpu_slug_pipeline :: proc(r: ^Renderer, format: wgpu.TextureFormat, replace: bool, dual := false, depth := Depth_Mode.None) -> wgpu.RenderPipeline {
	return wgpu_instance_pipeline(r, format, replace, true, dual && !replace && r.wg.can_dual, depth)
}

@(private)
wgpu_instance_pipeline :: proc(r: ^Renderer, format: wgpu.TextureFormat, replace: bool, slug: bool, want_dual: bool, depth := Depth_Mode.None) -> wgpu.RenderPipeline {
	g := &r.wg
	dual := want_dual
	// r.slug.failed: the device refused the Slug module (or a test says it did): its runs are skipped, as on Direct3D 11
	if slug && r.slug.failed { return nil }
	list := slug ? &g.slug_pipes : &g.pipes
	module: wgpu.ShaderModule
	{
		// (the modules under the lock: two threads never make one twice; a module takes milliseconds, a pipeline tens)
		sync.mutex_guard(&g.pipe_lock)
		if dual && slug && g.module_slug_dual == nil {
			compile_own_begin()
			g.module_slug_dual = wgpu_module(g, "slug_dual.wgsl", WGPU_SLUG_DUAL_SOURCE)
			compile_own_end()
			if g.module_slug_dual == nil {
				fmt.eprintln("render: wgpu: the shaders of text per colour stripe were refused by the device")
				g.can_dual = false
				dual = false
			}
		}
		if dual && !slug && g.module_rect_dual == nil {
			src := module_source(.Rect_Dual, context.temp_allocator)
			compile_own_begin()
			g.module_rect_dual = wgpu_module(g, "rect_dual.wgsl", src)
			compile_own_end()
			if g.module_rect_dual == nil {
				fmt.eprintln("render: wgpu: the atlas shaders of text per colour stripe were refused by the device")
				g.can_dual = false
				dual = false
			}
		}
		if slug && g.module_slug == nil {
			compile_own_begin()
			g.module_slug = wgpu_module(g, "slug.wgsl", WGPU_SLUG_SOURCE)
			compile_own_end()
			if g.module_slug == nil {
				fmt.eprintln("render: wgpu: the Slug text shaders were refused by the device")
				r.slug.failed = true
				return nil
			}
		}
		module = slug ? (dual ? g.module_slug_dual : g.module_slug) : (dual ? g.module_rect_dual : g.module_rect)
	}
	// (only the keys the early ones are: a thread that wants another never waits for them)
	if !replace && !dual && depth == .None { wgpu_early_adopt(g, format) }
	key := Wgpu_Pipe{format = format, replace = replace, depth = depth, dual = dual}
	if made, mine := wgpu_pipe_find(g, list, key); !mine { return made }
	t0 := time.tick_now()
	pipe := wgpu_instance_pipeline_create(g.device, g.pl_main, module, format, replace, slug, dual, depth)
	wgpu_pipe_made(g, list, key, pipe, t0)
	return pipe
}

// A pipeline of the instances (rect.wgsl, slug.wgsl), from the device's objects alone: the early pipelines' threads
// make theirs without a Wgpu_State, which moves into the renderer while they compile.
@(private)
wgpu_instance_pipeline_create :: proc(device: wgpu.Device, layout: wgpu.PipelineLayout, module: wgpu.ShaderModule, format: wgpu.TextureFormat, replace, slug, dual: bool, depth := Depth_Mode.None) -> wgpu.RenderPipeline {
	attrs := [?]wgpu.VertexAttribute{
		{format = .Float32x4, offset = 0, shaderLocation = 0},
		{format = .Float32x4, offset = 16, shaderLocation = 1},
		{format = .Float32x4, offset = 32, shaderLocation = 2},
		{format = .Float32x4, offset = 48, shaderLocation = 3},
		{format = .Float32x4, offset = 64, shaderLocation = 4},
		{format = .Float32x4, offset = 80, shaderLocation = 5},
		{format = .Float32x4, offset = 96, shaderLocation = 6},
		{format = .Float32x4, offset = 112, shaderLocation = 7},
		{format = .Uint32x4, offset = 128, shaderLocation = 8},
	}
	vb := wgpu.VertexBufferLayout{stepMode = .Instance, arrayStride = size_of(Rect_Inst), attributeCount = len(attrs), attributes = raw_data(attrs[:])}
	blend := wgpu_blend()
	if dual { blend.color = {operation = .Add, srcFactor = .Src1, dstFactor = .OneMinusSrc1} }
	no_blend := replace || depth == .Opaque
	target := wgpu.ColorTargetState{format = format, blend = no_blend ? nil : &blend, writeMask = wgpu.ColorWriteMaskFlags_All}
	fs := wgpu.FragmentState{module = module, entryPoint = dual ? (slug ? "ps_slug_dual" : "ps_main_dual") : (slug ? "ps_slug" : "ps_main"), targetCount = 1, targets = &target}
	ds := wgpu.DepthStencilState{
		format = .Depth32Float,
		depthWriteEnabled = depth == .Opaque ? .True : .False,
		depthCompare = .Less,
	}
	compile_own_begin()
	pipe := wgpu.DeviceCreateRenderPipeline(device, &{
		label = slug ? "slug" : "rect", layout = layout,
		vertex = {module = module, entryPoint = slug ? "vs_slug" : "vs_main", bufferCount = 1, buffers = &vb},
		primitive = {topology = .TriangleStrip, frontFace = .CCW, cullMode = .None},
		depthStencil = depth != .None ? &ds : nil,
		multisample = {count = 1, mask = 0xFFFFFFFF},
		fragment = &fs,
	})
	compile_own_end()
	return pipe
}

// The pipeline of `key` in `list` once it is made (mine false), or the claim to make it (mine true: the caller makes it,
// then calls wgpu_pipe_made). While another thread makes it, this one waits for it. pipe_lock is held only to look: a
// frame that needs a pipeline made already never waits behind a compile of another one (the pre-warming thread's).
@(private)
wgpu_pipe_find :: proc(g: ^Wgpu_State, list: ^[dynamic]Wgpu_Pipe, key: Wgpu_Pipe) -> (pipe: wgpu.RenderPipeline, mine: bool) {
	sync.mutex_guard(&g.pipe_lock)
	for {
		at := -1
		for p, i in list { if p.format == key.format && p.replace == key.replace && p.depth == key.depth && p.dual == key.dual { at = i; break } }
		if at < 0 {
			append(list, key)   // (not ready: the others wait for this thread)
			return nil, true
		}
		if list[at].ready { return list[at].pipe, false }
		sync.cond_wait(&g.pipe_made, &g.pipe_lock)
	}
}

// The pipeline of a claim (wgpu_pipe_find) made: it goes in its entry, and the threads that wait for it wake. A refused
// one (nil) leaves no entry: it is asked again at its next use, as the device may take it then.
@(private)
wgpu_pipe_made :: proc(g: ^Wgpu_State, list: ^[dynamic]Wgpu_Pipe, key: Wgpu_Pipe, pipe: wgpu.RenderPipeline, began: time.Tick) {
	sync.mutex_guard(&g.pipe_lock)
	for &p, i in list {
		if p.ready || p.format != key.format || p.replace != key.replace || p.depth != key.depth || p.dual != key.dual { continue }
		if pipe == nil { ordered_remove(list, i) } else { p.pipe, p.ready = pipe, true }
		break
	}
	g.t_pipelines += time.duration_milliseconds(time.tick_since(began)); g.n_pipelines += 1
	sync.cond_broadcast(&g.pipe_made)
}

@(private)
wgpu_fx_pipeline :: proc(r: ^Renderer, format: wgpu.TextureFormat) -> wgpu.RenderPipeline {
	g := &r.wg
	key := Wgpu_Pipe{format = format}
	if made, mine := wgpu_pipe_find(g, &g.fx_pipes, key); !mine { return made }
	t0 := time.tick_now()
	target := wgpu.ColorTargetState{format = format, writeMask = wgpu.ColorWriteMaskFlags_All}
	fs := wgpu.FragmentState{module = g.module_fx, entryPoint = "ps_fx", targetCount = 1, targets = &target}
	compile_own_begin()
	pipe := wgpu.DeviceCreateRenderPipeline(g.device, &{
		label = "filter", layout = g.pl_fx,
		vertex = {module = g.module_fx, entryPoint = "vs_fx"},
		primitive = {topology = .TriangleList, frontFace = .CCW, cullMode = .None},
		multisample = {count = 1, mask = 0xFFFFFFFF},
		fragment = &fs,
	})
	compile_own_end()
	wgpu_pipe_made(g, &g.fx_pipes, key, pipe, t0)
	return pipe
}

@(private)
wgpu_mip_pipeline :: proc(r: ^Renderer, format: wgpu.TextureFormat, copy := false) -> wgpu.RenderPipeline {
	g := &r.wg
	key := Wgpu_Pipe{format = format, replace = copy}
	if made, mine := wgpu_pipe_find(g, &g.mip_pipes, key); !mine { return made }
	t0 := time.tick_now()
	target := wgpu.ColorTargetState{format = format, writeMask = wgpu.ColorWriteMaskFlags_All}
	fs := wgpu.FragmentState{module = g.module_mip, entryPoint = copy ? "ps_copy" : "ps_mip", targetCount = 1, targets = &target}
	compile_own_begin()
	pipe := wgpu.DeviceCreateRenderPipeline(g.device, &{
		label = "mip", layout = g.pl_mip,
		vertex = {module = g.module_mip, entryPoint = "vs_mip"},
		primitive = {topology = .TriangleList, frontFace = .CCW, cullMode = .None},
		multisample = {count = 1, mask = 0xFFFFFFFF},
		fragment = &fs,
	})
	compile_own_end()
	wgpu_pipe_made(g, &g.mip_pipes, key, pipe, t0)
	return pipe
}

////////////////////////////////
// Textures

@(private)
wgpu_create_texture_r8 :: proc(r: ^Renderer, size: int) -> Texture {
	td := Texture_Data{size = size, w = size, h = size, kind = .R8}
	if !wgpu_texture_objects(r, &td) { return 0 }
	return add_texture(r, td)
}

// The GPU texture and view of an R8 or RGBA texture described by `td` (kind, size, mips, space). Zeroed by wgpu.
@(private)
wgpu_texture_objects :: proc(r: ^Renderer, td: ^Texture_Data) -> bool {
	g := &r.wg
	format := wgpu.TextureFormat.R8Unorm
	usage := wgpu.TextureUsageFlags{.TextureBinding, .CopyDst}
	levels := 1
	if td.kind == .RGBA {
		format = td.space == .Srgb ? .RGBA8Unorm : .RGBA8UnormSrgb
		if td.mips {
			levels = int(bits.log2(u32(max(td.w, td.h)))) + 1
			usage += {.RenderAttachment}
		}
	}
	#partial switch td.kind {
	case .Slug_Curves: format = .RGBA16Float
	case .Slug_Bands: format = .RG16Uint
	case .Data:
		format = td.data_format == .R8 ? .R8Unorm : .RGBA8Unorm
		if td.mips {
			levels = int(bits.log2(u32(max(td.w, td.h)))) + 1
			usage += {.RenderAttachment}
		}
	}
	td.wformat = format
	td.mip_count = levels
	td.wtex = wgpu.DeviceCreateTexture(g.device, &{
		label = td.kind == .R8 ? "glyph atlas" : (td.kind == .RGBA ? "image" : (td.kind == .Data ? "data" : "slug data")), usage = usage, dimension = ._2D,
		size = {u32(td.w), u32(td.h), 1}, format = format, mipLevelCount = u32(levels), sampleCount = 1,
	})
	if td.wtex == nil { return false }
	td.wview = wgpu.TextureCreateView(td.wtex, nil)
	td.mips_dirty = td.mips
	return td.wview != nil
}

@(private)
wgpu_update_texture_r8 :: proc(r: ^Renderer, t: Texture, x, y, w, h: int, pixels: []u8, pitch: int) {
	if int(t) <= 0 || int(t) >= len(r.textures) || w <= 0 || h <= 0 { return }
	td := &r.textures[int(t)]
	if td.wtex == nil || len(pixels) < pitch * (h - 1) + w { return }
	wgpu.QueueWriteTexture(r.wg.queue,
		&{texture = td.wtex, mipLevel = 0, origin = {u32(x), u32(y), 0}, aspect = .All},
		raw_data(pixels), uint(pitch * (h - 1) + w),
		&{offset = 0, bytesPerRow = u32(pitch), rowsPerImage = u32(h)},
		&{u32(w), u32(h), 1})
}

@(private)
wgpu_max_texture_size :: proc(r: ^Renderer) -> int { return r.wg.max_tex > 0 ? r.wg.max_tex : WGPU_MAX_TEXTURE_SIZE_DEFAULT }

@(private)
wgpu_create_texture_rgba :: proc(r: ^Renderer, w, h: int, mips := true) -> Texture {
	limit := wgpu_max_texture_size(r)
	if w <= 0 || h <= 0 || w > limit || h > limit { return 0 }
	td := Texture_Data{w = w, h = h, size = max(w, h), kind = .RGBA, space = r.space}
	td.mips = mips && (w > 1 || h > 1)
	if !wgpu_texture_objects(r, &td) { return 0 }
	return add_texture(r, td)
}

@(private)
wgpu_update_texture_rgba :: proc(r: ^Renderer, t: Texture, x, y, w, h: int, pixels: []u8, stride := 0) {
	if int(t) <= 0 || int(t) >= len(r.textures) { return }
	td := &r.textures[int(t)]
	if td.kind != .RGBA || td.wtex == nil || w <= 0 || h <= 0 || x < 0 || y < 0 || x + w > td.w || y + h > td.h { return }
	pitch := stride > 0 ? stride : w * 4
	if len(pixels) < pitch * (h - 1) + w * 4 { return }
	data, row, n := premultiply_upload(r, td, w, h, pixels, pitch)
	wgpu.QueueWriteTexture(r.wg.queue,
		&{texture = td.wtex, mipLevel = 0, origin = {u32(x), u32(y), 0}, aspect = .All},
		data, uint(n),
		&{offset = 0, bytesPerRow = u32(row), rowsPerImage = u32(h)},
		&{u32(w), u32(h), 1})
	if td.mips { td.mips_dirty = true }
}

@(private)
wgpu_create_texture_data :: proc(r: ^Renderer, w, h: int, format: Data_Format, mips: bool) -> Texture {
	limit := wgpu_max_texture_size(r)
	if w <= 0 || h <= 0 || w > limit || h > limit { return 0 }
	td := Texture_Data{w = w, h = h, size = max(w, h), kind = .Data, data_format = format}
	td.mips = mips && (w > 1 || h > 1)
	if !wgpu_texture_objects(r, &td) { return 0 }
	return add_texture(r, td)
}

@(private)
wgpu_update_texture_data :: proc(r: ^Renderer, t: Texture, x, y, w, h: int, pixels: []u8, stride: int) {
	if int(t) <= 0 || int(t) >= len(r.textures) { return }
	td := &r.textures[int(t)]
	texel := td.data_format == .R8 ? 1 : 4
	if td.kind != .Data || td.wtex == nil || w <= 0 || h <= 0 || x < 0 || y < 0 || x + w > td.w || y + h > td.h { return }
	pitch := stride > 0 ? stride : w * texel
	if len(pixels) < pitch * (h - 1) + w * texel { return }
	wgpu.QueueWriteTexture(r.wg.queue,
		&{texture = td.wtex, mipLevel = 0, origin = {u32(x), u32(y), 0}, aspect = .All},
		raw_data(pixels), uint(pitch * (h - 1) + w * texel),
		&{offset = 0, bytesPerRow = u32(pitch), rowsPerImage = u32(h)},
		&{u32(w), u32(h), 1})
	if td.mips { td.mips_dirty = true }
}

@(private)
wgpu_release_texture :: proc(td: ^Texture_Data) {
	if td.wrtv != nil { wgpu.TextureViewRelease(td.wrtv) }
	if td.wview != nil { wgpu.TextureViewRelease(td.wview) }
	if td.wtex != nil { wgpu.TextureRelease(td.wtex) }
	td.wrtv, td.wview, td.wtex = nil, nil, nil
}

@(private)
wgpu_destroy_texture :: proc(r: ^Renderer, t: Texture) {
	if int(t) <= 0 || int(t) >= len(r.textures) { return }
	td := &r.textures[int(t)]
	if td.kind == .None { return }
	wgpu_release_texture(td)
	td^ = {}
	append(&r.free_textures, t)
}

// A pooled layer target (fp16 or 8-bit) or a snapshot of the frame (copy destination, read in the frame's blend space).
@(private)
wgpu_target_objects :: proc(r: ^Renderer, td: ^Texture_Data) -> bool {
	g := &r.wg
	vf := [1]wgpu.TextureFormat{g.view_format}
	if td.kind == .Snapshot {
		td.wformat = g.surface_format
		td.wtex = wgpu.DeviceCreateTexture(g.device, &{
			label = "snapshot", usage = {.TextureBinding, .CopyDst}, dimension = ._2D,
			size = {u32(td.w), u32(td.h), 1}, format = td.wformat, mipLevelCount = 1, sampleCount = 1,
			viewFormatCount = g.view_format != td.wformat ? 1 : 0, viewFormats = raw_data(vf[:]),
		})
		if td.wtex == nil { return false }
		td.wview = wgpu.TextureCreateView(td.wtex, &{
			format = g.view_format, dimension = ._2D, mipLevelCount = 1, arrayLayerCount = 1, aspect = .All,
		})
		return td.wview != nil
	}
	td.wformat = td.unorm ? .RGBA8Unorm : .RGBA16Float
	levels := u32(1)
	if td.mips {
		for s := max(td.w, td.h); s > 1; s /= 2 { levels += 1 }
		td.mip_count = int(levels)
	}
	td.wtex = wgpu.DeviceCreateTexture(g.device, &{
		label = "target", usage = {.TextureBinding, .RenderAttachment, .CopySrc, .CopyDst}, dimension = ._2D,
		size = {u32(td.w), u32(td.h), 1}, format = td.wformat, mipLevelCount = levels, sampleCount = 1,
	})
	if td.wtex == nil { return false }
	td.wview = wgpu.TextureCreateView(td.wtex, nil)   // every level
	td.wrtv = wgpu.TextureCreateView(td.wtex, &{format = td.wformat, dimension = ._2D, baseMipLevel = 0, mipLevelCount = 1, arrayLayerCount = 1, aspect = .All})
	return td.wview != nil && td.wrtv != nil
}

////////////////////////////////
// Retained heaps

@(private)
wgpu_heap_usage :: proc(kind: Heap_Kind) -> wgpu.BufferUsageFlags {
	return kind == .Insts ? wgpu.BufferUsageFlags{.Vertex, .CopyDst, .CopySrc} : wgpu.BufferUsageFlags{.Storage, .CopyDst, .CopySrc}
}

@(private)
wgpu_heap_write :: proc(r: ^Renderer, kind: Heap_Kind, offset: int, data: rawptr, n: int) {
	h := &r.heaps[kind]
	if n <= 0 || h.wbuf == nil || offset < 0 || offset + n > h.cap { return }
	stride := HEAP_STRIDE[kind]
	wgpu.QueueWriteBuffer(r.wg.queue, h.wbuf, u64(offset * stride), data, uint(n * stride))
}

@(private)
wgpu_heap_grow :: proc(r: ^Renderer, kind: Heap_Kind, need: int) -> bool {
	g := &r.wg
	h := &r.heaps[kind]
	stride := HEAP_STRIDE[kind]
	// (one buffer: the instances' a vertex buffer, the others storage bound whole. A heap at its limit refuses the picture)
	room := elements_within(kind == .Insts ? g.max_buffer : g.max_binding, stride)
	if h.cap + need > room {
		fmt.eprintln("render: the retained heap", kind, "cannot hold", h.cap + need, "elements: the device binds", room)
		return false
	}
	ncap := min(max(h.cap * 2, h.cap + need, HEAP_MIN), room)
	buf := wgpu.DeviceCreateBuffer(g.device, &{label = "retained heap", usage = wgpu_heap_usage(kind), size = u64(ncap * stride)})
	if buf == nil {
		fmt.eprintln("render: cannot grow the retained heap", kind, "to", ncap * stride, "bytes")
		return false
	}
	if h.wbuf != nil {
		enc := wgpu.DeviceCreateCommandEncoder(g.device)
		wgpu.CommandEncoderCopyBufferToBuffer(enc, h.wbuf, 0, buf, 0, u64(h.cap * stride))
		cb := wgpu.CommandEncoderFinish(enc)
		// (not submitted: a device gone, or an error since the last submit, wgpu_submit. The old heap stays, the new one
		// would hold none of its pictures: the picture is refused this time, as for a buffer the device refuses)
		copied := wgpu_submit(r, cb)
		wgpu.CommandBufferRelease(cb)
		wgpu.CommandEncoderRelease(enc)
		if !copied {
			wgpu.BufferRelease(buf)
			return false
		}
		wgpu.BufferRelease(h.wbuf)
	}
	old := h.cap
	h.wbuf, h.cap = buf, ncap
	insert_free(h, old, ncap - old)
	return true
}

@(private)
wgpu_heaps_destroy :: proc(r: ^Renderer) {
	for &h in r.heaps {
		if h.wbuf != nil { wgpu.BufferRelease(h.wbuf) }
		delete(h.free)
		h = {}
	}
}

////////////////////////////////
// Teardown and device loss

// Compiling a shader into a pipeline takes 0.3 s and more (see wgpu_costs): the pipelines a window's renderer is going to need are
// made on a thread of their own, the one for the frame first, while the program starts up; a pipeline the render thread needs
// before the thread made it is made by the render thread (wgpu_pipeline holds the lock for each).
@(private)
wgpu_prewarm_start :: proc(r: ^Renderer) {
	if r.wg.prewarm != nil { return }
	r.wg.prewarm_format = r.wg.view_format
	// (the thread holds `r`: a Renderer does not move between init and its first frame, what wgpu_prewarm_stop waits for at the latest)
	r.wg.prewarm = thread.create_and_start_with_data(r, proc(data: rawptr) {
		r := (^Renderer)(data)
		wgpu_make_pipelines(r, r.wg.prewarm_format)
		base.start_mark("render: pipelines")
	})
}

// The pipelines a window's frames use, the first frame's first (its rects, its text): what the pre-warming thread makes.
// One made already, or made early (wgpu_early_adopt), is not made again.
@(private)
wgpu_make_pipelines :: proc(r: ^Renderer, frame: wgpu.TextureFormat) {
	g := &r.wg
	stop :: proc(g: ^Wgpu_State) -> bool { return sync.atomic_load(&g.prewarm_stop) }
	wgpu_pipeline(r, frame, false)
	wgpu_slug_pipeline(r, frame, false)
	if stop(g) { return }
	wgpu_pipeline(r, .RGBA16Float, false)
	wgpu_fx_pipeline(r, .RGBA16Float)
	if stop(g) { return }
	wgpu_fx_pipeline(r, .RGBA8Unorm)
	wgpu_pipeline(r, frame, true)
	if stop(g) { return }
	wgpu_pipeline(r, .RGBA16Float, true)
	wgpu_mip_pipeline(r, r.space == .Srgb ? .RGBA8Unorm : .RGBA8UnormSrgb)
	// last: the depth pass waits for these (wgpu_depth_pipes_ready), the first frames draw without it
	when !WGPU_WINDOW_DEPTH { return }
	dual := g.can_dual
	if stop(g) { return }
	wgpu_pipeline(r, frame, false, depth = .Opaque)
	if stop(g) { return }
	wgpu_pipeline(r, frame, false, depth = .Translucent)
	if stop(g) { return }
	wgpu_slug_pipeline(r, frame, false, depth = .Translucent)
	if dual && !stop(g) { wgpu_slug_pipeline(r, frame, false, true, .Translucent) }
	if dual && WGPU_RECT_DUAL && !stop(g) { wgpu_pipeline(r, frame, false, true, .Translucent) }
}

// The pipelines of a window's depth pass in `frame` are made (by the pre-warming thread): a frame uses the pass from then
// on, and never waits for its compiles. Looks only: a pipeline being made counts as not ready.
@(private)
wgpu_depth_pipes_ready :: proc(r: ^Renderer, frame: wgpu.TextureFormat) -> bool {
	g := &r.wg
	sync.mutex_guard(&g.pipe_lock)
	ready :: proc(list: []Wgpu_Pipe, depth: Depth_Mode, dual: bool, frame: wgpu.TextureFormat) -> bool {
		for p in list { if p.format == frame && !p.replace && p.depth == depth && p.dual == dual { return p.ready } }
		return false
	}
	if !ready(g.pipes[:], .Opaque, false, frame) || !ready(g.pipes[:], .Translucent, false, frame) || !ready(g.slug_pipes[:], .Translucent, false, frame) { return false }
	if g.can_dual {
		if !ready(g.slug_pipes[:], .Translucent, true, frame) { return false }
		if WGPU_RECT_DUAL && !ready(g.pipes[:], .Translucent, true, frame) { return false }
	}
	return true
}

// Whether a window's surface offers half floats with premultiplied alpha (wgpu_frame_formats). Before the surface
// exists it is not known.
@(private)
Half_Float_Offer :: enum u8 { Unknown, No, Yes }

// The frame format of the pipelines made early, as the renderer will choose it (wgpu_frame_formats: a transparent
// window in linear light whose surface offers half floats with premultiplied alpha draws in RGBA16Float, else BGRA8), and
// whether they are made. An offer not known yet is guessed absent (Mesa's surfaces offer none); a wrong guess costs a
// compile on another core, never a wait (wgpu_early_adopt). `serial`: compiles one at a time (COMPILES_SERIAL): an early
// pipeline would queue in front of the window's own, so none is made.
@(private)
early_pipeline_format :: proc(transparent: bool, space: Blend_Space, half_float: Half_Float_Offer, serial: bool) -> (format: wgpu.TextureFormat, make: bool) {
	if serial { return .Undefined, false }
	return wgpu_view_format(wgpu_wants_fp16(transparent, space, true, half_float == .Yes), space), true
}

// The two pipelines of a window's first frame (its rects, its text), made with the device made early on threads of their
// own. Heap memory of its own: the Wgpu_State that holds it moves into the renderer while they compile.
@(private)
Wgpu_Early :: struct {
	format:      wgpu.TextureFormat,
	device:      wgpu.Device,
	layout:      wgpu.PipelineLayout,
	module_rect: wgpu.ShaderModule,
	module_slug: wgpu.ShaderModule,
	rect, slug:  wgpu.RenderPipeline,   // made (nil: refused, or not made)
	threads:     [2]^thread.Thread,
	finished:    int,                    // atomic: the threads done
	lock:        sync.Mutex,             // wgpu_early_adopt: one thread joins them and gives the pipelines to the lists
	adopted:     bool,
}

// On the device's thread, once the device is made early: its shaders, and the pipelines of a window's first frame of
// `format` started on two threads (`make`). The device is ready without waiting for them. Not on GL: its pipelines are
// checked in error scopes on the init's thread (wgpu_gl_pipelines), and a window does not take a GL device made early.
@(private)
wgpu_preload_shaders :: proc(r: ^Renderer, format: wgpu.TextureFormat, make: bool) {
	g := &r.wg
	if g.gl { return }
	wgpu_make_shaders(g)
	if g.module_rect == nil || !make { return }
	compile_own_begin()
	g.module_slug = wgpu_module(g, "slug.wgsl", WGPU_SLUG_SOURCE)
	compile_own_end()
	e := new(Wgpu_Early, runtime.heap_allocator())   // (freed on another thread: wgpu_release_pipelines)
	e^ = {format = format, device = g.device, layout = g.pl_main, module_rect = g.module_rect, module_slug = g.module_slug}
	g.early = e
	e.threads[0] = thread.create_and_start_with_data(e, proc(data: rawptr) {
		e := (^Wgpu_Early)(data)
		e.rect = wgpu_instance_pipeline_create(e.device, e.layout, e.module_rect, e.format, false, false, false)
		if sync.atomic_add(&e.finished, 1) == 1 { base.start_mark("render: first pipelines made early") }
	})
	if e.module_slug == nil { sync.atomic_add(&e.finished, 1); return }   // (the renderer says it at its first text)
	e.threads[1] = thread.create_and_start_with_data(e, proc(data: rawptr) {
		e := (^Wgpu_Early)(data)
		e.slug = wgpu_instance_pipeline_create(e.device, e.layout, e.module_slug, e.format, false, true, false)
		if sync.atomic_add(&e.finished, 1) == 1 { base.start_mark("render: first pipelines made early") }
	})
}

// The pipelines made early, given to the lists when a thread wants one of their key (`format`, blended, not per stripe):
// it waits for them then, as it would for its own compile. A thread that wants another format never waits for them.
@(private)
wgpu_early_adopt :: proc(g: ^Wgpu_State, format: wgpu.TextureFormat) {
	e := g.early
	if e == nil || e.format != format { return }
	sync.mutex_guard(&e.lock)
	if e.adopted { return }
	for &th in e.threads { if th != nil { thread.join(th); thread.destroy(th); th = nil } }
	e.adopted = true
	sync.mutex_guard(&g.pipe_lock)
	give :: proc(g: ^Wgpu_State, list: ^[dynamic]Wgpu_Pipe, format: wgpu.TextureFormat, pipe: wgpu.RenderPipeline) {
		if pipe == nil { return }
		for p in list { if p.format == format && !p.replace && !p.dual { wgpu.RenderPipelineRelease(pipe); return } }
		append(list, Wgpu_Pipe{format = format, pipe = pipe, ready = true})
		g.n_pipelines += 1
	}
	give(g, &g.pipes, format, e.rect)
	give(g, &g.slug_pipes, format, e.slug)
	sync.cond_broadcast(&g.pipe_made)
}

// The threads of the early pipelines joined, the ones no frame took released.
@(private)
wgpu_early_release :: proc(g: ^Wgpu_State) {
	e := g.early
	if e == nil { return }
	for th in e.threads { if th != nil { thread.join(th); thread.destroy(th) } }
	if !e.adopted {
		if e.rect != nil { wgpu.RenderPipelineRelease(e.rect) }
		if e.slug != nil { wgpu.RenderPipelineRelease(e.slug) }
	}
	free(e, runtime.heap_allocator())
	g.early = nil
}

@(private)
wgpu_prewarm_stop :: proc(g: ^Wgpu_State) {
	if g.prewarm == nil { return }
	// (a short-lived window, a test's, goes before its pipelines are all made: it waits for the compile under way only)
	sync.atomic_store(&g.prewarm_stop, true)
	thread.join(g.prewarm)
	sync.atomic_store(&g.prewarm_stop, false)
	thread.destroy(g.prewarm)
	g.prewarm = nil
}

@(private)
wgpu_release_pipelines :: proc(g: ^Wgpu_State) {
	wgpu_prewarm_stop(g)
	wgpu_early_release(g)
	// (every claim was given its pipeline: the threads that make them have ended)
	for list in ([?]^[dynamic]Wgpu_Pipe{&g.pipes, &g.fx_pipes, &g.mip_pipes, &g.slug_pipes}) {
		for p in list { if p.pipe != nil { wgpu.RenderPipelineRelease(p.pipe) } }
	}
	clear(&g.pipes); clear(&g.fx_pipes); clear(&g.mip_pipes); clear(&g.slug_pipes)
}

// Every object made on the device (not the device itself): what destroy releases, minus the CPU state.
@(private)
wgpu_release_objects :: proc(r: ^Renderer) {
	g := &r.wg
	for &td in r.textures { wgpu_release_texture(&td) }
	clear(&r.targets)
	r.targets_gen += 1
	wgpu_profile_release(r)
	wgpu_release_frame(g)
	wgpu_release_depth(g)
	wgpu_damage_release_target(r)
	wgpu_video_release(g)
	for &d in r.apps { if d.live { wgpu_app_shader_release(r, &d) } }
	for &t in g.inst {
		if t.buf != nil { wgpu.BufferRelease(t.buf) }
		delete(t.shadow)
	}
	clear(&g.inst)
	for t in ([?]^Wgpu_Table{&g.xforms, &g.clips, &g.points, &g.grads, &g.app_params}) {
		if t.buf != nil { wgpu.BufferRelease(t.buf) }
		t^ = {}
	}
	if g.arena != nil { wgpu.BufferRelease(g.arena); g.arena = nil }
	g.arena_cap = 0
	wgpu_release_shaders(g)
	r.slug.failed = false   // a new device is asked again
}

// What wgpu_make_shaders made, and the pipelines: objects of the device, released with it (a device made early that the
// window could not take goes with its shaders, or the next device would be given them).
@(private)
wgpu_release_shaders :: proc(g: ^Wgpu_State) {
	rel :: proc(p: ^$T, $f: proc "c" (T)) { if p^ != nil { f(p^); p^ = nil } }
	wgpu_release_pipelines(g)
	rel(&g.dummy_r8_view, wgpu.TextureViewRelease); rel(&g.dummy_rgba_view, wgpu.TextureViewRelease)
	rel(&g.dummy_curves_view, wgpu.TextureViewRelease); rel(&g.dummy_bands_view, wgpu.TextureViewRelease)
	rel(&g.dummy_r8, wgpu.TextureRelease); rel(&g.dummy_rgba, wgpu.TextureRelease)
	rel(&g.dummy_curves, wgpu.TextureRelease); rel(&g.dummy_bands, wgpu.TextureRelease)
	rel(&g.s_atlas, wgpu.SamplerRelease); rel(&g.s_img, wgpu.SamplerRelease); rel(&g.s_wrap, wgpu.SamplerRelease)
	rel(&g.s_fx, wgpu.SamplerRelease); rel(&g.s_mip, wgpu.SamplerRelease)
	rel(&g.pl_main, wgpu.PipelineLayoutRelease); rel(&g.pl_fx, wgpu.PipelineLayoutRelease); rel(&g.pl_mip, wgpu.PipelineLayoutRelease)
	rel(&g.pl_app, wgpu.PipelineLayoutRelease); rel(&g.bgl_app, wgpu.BindGroupLayoutRelease)
	rel(&g.bgl0, wgpu.BindGroupLayoutRelease); rel(&g.bgl1, wgpu.BindGroupLayoutRelease)
	rel(&g.bgl_fx, wgpu.BindGroupLayoutRelease); rel(&g.bgl_mip, wgpu.BindGroupLayoutRelease)
	rel(&g.module_rect, wgpu.ShaderModuleRelease); rel(&g.module_rect_dual, wgpu.ShaderModuleRelease); rel(&g.module_fx, wgpu.ShaderModuleRelease); rel(&g.module_mip, wgpu.ShaderModuleRelease); rel(&g.module_slug, wgpu.ShaderModuleRelease); rel(&g.module_slug_dual, wgpu.ShaderModuleRelease)
}

// Takes what the renderer's device is made of out of it.
@(private)
wgpu_device_take :: proc(g: ^Wgpu_State) -> (d: Wgpu_Device) {
	d = {g.instance, g.adapter, g.device, g.queue, g.surface, g.panel, g.gl, g.gl_display, g.gl_xlib}
	g.instance, g.adapter, g.device, g.queue, g.surface, g.panel = nil, nil, nil, nil, nil, nil
	g.gl, g.gl_display, g.gl_xlib = false, nil, nil
	return
}

@(private)
wgpu_device_put :: proc(g: ^Wgpu_State, d: Wgpu_Device) {
	g.instance, g.adapter, g.device, g.queue, g.surface, g.panel = d.instance, d.adapter, d.device, d.queue, d.surface, d.panel
	g.gl, g.gl_display, g.gl_xlib = d.gl, d.gl_display, d.gl_xlib
}

// Surface, device, adapter, instance.
@(private)
wgpu_release_device :: proc(r: ^Renderer) {
	g := &r.wg
	if g.surface != nil { wgpu.SurfaceUnconfigure(g.surface); wgpu.SurfaceRelease(g.surface); g.surface = nil }
	wgpu_dcomp_destroy(r)
	g.configured = false
	if g.queue != nil { wgpu.QueueRelease(g.queue); g.queue = nil }
	if g.device != nil { wgpu.DeviceDestroy(g.device); wgpu.DeviceRelease(g.device); g.device = nil }
	if g.adapter != nil { wgpu.AdapterRelease(g.adapter); g.adapter = nil }
	if g.instance != nil { wgpu.InstanceRelease(g.instance); g.instance = nil }
	// (after the instance: its EGL display, terminated with it, was made on this Xlib connection)
	when WGPU_GL_FALLBACK { if g.gl_xlib != nil { platform.xlib_display_close(g.gl_xlib); g.gl_xlib = nil } }
}

@(private)
wgpu_destroy :: proc(r: ^Renderer) {
	// (the GPU finishes what it was given first, and what waited to be freed is: an offscreen frame is submitted, not waited)
	if r.wg.device != nil { wgpu_poll(r, wait = true) }
	for i in 1 ..< len(r.textures) { wgpu_destroy_texture(r, Texture(i)) }
	wgpu_latency_stop(r)
	wgpu_prewarm_stop(&r.wg)
	readback_renderer_gone(r)
	capture_destroy(r)
	wgpu_release_objects(r)
	app_shaders_destroy(r)
	wgpu_heaps_destroy(r)
	wgpu_release_device(r)
	present_destroy(r)
	depth_plan_destroy(&r.depth)
	delete(r.inst_diff_tmp)
	delete(r.textures); delete(r.free_textures); delete(r.targets); delete(r.scratch)
	delete(r.wg.inst)
	delete(r.wg.pipes); delete(r.wg.fx_pipes); delete(r.wg.mip_pipes); delete(r.wg.slug_pipes)
	if r.wg.shared != nil { free(r.wg.shared) }
	r^ = {}
}

@(private)
wgpu_recover :: proc(r: ^Renderer) -> bool {
	g := &r.wg
	handles := r.surface_handles
	wgpu_prewarm_stop(g)
	// the new device first: if there is none, the old one stays, as on Direct3D 11. What is called on a device gone answers nothing;
	// the calls that end the process on one wait for `r.lost` to clear (wgpu_submit, wgpu_poll, wgpu_configure_surface, wgpu_ensure_frame).
	// (No surface for it yet: a window takes one surface at a time, and the old one holds it until it is released below.)
	old := wgpu_device_take(g)
	// (the handles still give a GL instance the window's display: its surface, made below, presents only through that)
	if fault_hit(.Create_Device) || !wgpu_create_device(r, {}, r.warp, display = handles) {
		wgpu_release_device(r)   // what was made of it
		wgpu_device_put(g, old)
		r.lost = true
		return false
	}
	fresh := wgpu_device_take(g)
	wgpu_device_put(g, old)
	wgpu_latency_stop(r)
	readback_device_lost(r)   // (their buffers are of the device released here)
	capture_release_device_objects(&r.capture)   // a capture buffer is of the device released here too
	wgpu_release_objects(r)
	wgpu_release_device(r)
	wgpu_device_put(g, fresh)
	sync.atomic_store(&g.shared.lost, false)
	r.lost = false
	ok := true
	if handles.backend == .None {
		wgpu_frame_formats(r)
		ok = wgpu_create_offscreen(r)
	} else if r.hidden {
		// (a window off the screen: its handles may name a surface the system destroyed; surface_remake makes it)
	} else {
		r.transparent = r.transparent_asked
		g.surface = wgpu_make_surface(r, handles)
		ok = wgpu_surface_fits(g)
		if ok {
			wgpu_frame_formats(r)
			ok = wgpu_configure_surface(r)
		}
	}
	ok = ok && wgpu_init_pipeline(r)
	wgpu_app_shaders_recreate(r)
	for i in 1 ..< len(r.textures) {
		td := &r.textures[i]
		#partial switch td.kind {
		case .R8, .RGBA, .Slug_Curves, .Slug_Bands, .Data:
			if fault_hit(.Recreate_Texture) || !wgpu_texture_objects(r, td) { fmt.eprintln("render: texture", i, "could not be recreated"); td^ = {kind = .Failed} }
		case .None, .Failed:
		case:
			td^ = {}
			append(&r.free_textures, Texture(i))
		}
	}
	wgpu_heaps_destroy(r)
	r.heap_generation += 1
	r.device_generation += 1
	r.swap_gen, r.swap_space = r.device_generation, r.space_epoch   // (the window held now; the others of surface_use are remade when taken)
	r.gpu_frame, r.gpu_last_frame = 0, 0
	r.lost = !ok
	return ok
}

// Start-up costs of the WebGPU backend, in milliseconds: device creation, shader modules, and the render pipelines made so far (count).
wgpu_costs :: proc(r: ^Renderer) -> (device, modules, pipelines: f64, count: int) {
	return r.wg.t_device, r.wg.t_modules, r.wg.t_pipelines, r.wg.n_pipelines
}

@(private)
wgpu_trace :: proc() -> bool { return render_trace() }

// The two glyph data textures of Slug text (slug.odin: create_slug_textures): `rows` rows each, one per glyph page.
@(private)
wgpu_create_slug_textures :: proc(r: ^Renderer, rows: int) -> (curves, bands: Texture) {
	if rows <= 0 || rows > wgpu_max_texture_size(r) { return 0, 0 }
	cd := Texture_Data{w = SLUG_TEXTURE_WIDTH, h = rows, size = SLUG_TEXTURE_WIDTH, kind = .Slug_Curves}
	if !wgpu_texture_objects(r, &cd) { return 0, 0 }
	bd := Texture_Data{w = SLUG_TEXTURE_WIDTH, h = rows, size = SLUG_TEXTURE_WIDTH, kind = .Slug_Bands}
	if !wgpu_texture_objects(r, &bd) { wgpu_release_texture(&cd); return 0, 0 }
	return add_texture(r, cd), add_texture(r, bd)
}

// Writes the used texels of glyph page `page` (row `page` of both textures).
@(private)
wgpu_update_slug_page :: proc(r: ^Renderer, curves, bands: Texture, page: int, c: [][4]f16, b: [][2]u16) {
	put :: proc(r: ^Renderer, t: Texture, kind: Texture_Kind, page: int, data: rawptr, n, texel: int) {
		if int(t) <= 0 || int(t) >= len(r.textures) || n <= 0 { return }
		td := &r.textures[int(t)]
		if td.kind != kind || td.wtex == nil || page < 0 || page >= td.h || n > td.w { return }
		wgpu.QueueWriteTexture(r.wg.queue,
			&{texture = td.wtex, mipLevel = 0, origin = {0, u32(page), 0}, aspect = .All},
			data, uint(n * texel), &{offset = 0, bytesPerRow = u32(n * texel), rowsPerImage = 1}, &{u32(n), 1, 1})
	}
	put(r, curves, .Slug_Curves, page, raw_data(c), len(c), TEXEL_BYTES_FP16)
	put(r, bands, .Slug_Bands, page, raw_data(b), len(b), 4)
}
