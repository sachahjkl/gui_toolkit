package render

import "core:fmt"
import "core:slice"
import vk "vendor:vulkan"
import "../platform"

// Vulkan windows (step 2 of src/md/infrastructure/gpu-backends.md): a surface from the window's neutral handles
// (vk_surface_from_handles, Wayland or XCB), a swap chain on it, and a frame image of the window's own.
//
//   * Every frame is drawn into the frame image, as an offscreen renderer's is; frame_end draws it whole into the image the
//     swap chain gave (UNDEFINED -> COLOR_ATTACHMENT -> PRESENT_SRC), a full-screen triangle that loads each texel, and presents
//     it. The swap chain has the frame's format, so the texel loaded is the texel stored.
//   * The frame image is the window's size or larger, drawn in its top-left part: a resize never releases it, only a growth
//     past it makes a new one, and the outgrown one goes as a retired swap chain does (vk_frame_allocation, vk_garbage_sized).
//     On NVIDIA's Wayland driver a frame image released at its fence during resizes was still read: an MMU fault (Xid 13) that
//     validation did not see (gpu-backends.md).
//     The frame image keeps the last frame, so a frame of a region draws that region alone; the present then names it
//     (VK_KHR_incremental_present), and the compositor composes only it. The pass costs the GPU a read of the frame; buffer
//     age would spare it, at the price of a region per image of the swap chain.
//   * The image is acquired at frame_begin (wait_for_frame), before the frame reads its input: in FIFO the acquire is what
//     paces the frames. An image a frame did not present (a region of nothing) stays acquired for the next one.
//   * An acquire signals one semaphore of a ring (acquire_sems), the frame's submit waits for it and signals the image's
//     own (present_sems), which the present waits for. A semaphore of the ring is used again once the submit that waited
//     for it has run (acquire_serial).
//   * The swap chain is made again when the size, the present mode or the alpha mode changes, and when the swap chain
//     says it is out of date or suboptimal (stale): before the next acquire.
//   * A second window (surface_init) is a Vk_Window on the heap (Surface.vk_backing), exchanged whole by surface_use. The
//     device keeps a list of them: its swap chains and frame images go with it (recover, destroy).

// A swap chain made again, and what was its: they go once no submit and no present uses them any more (vk_retired_collect).
@(private)
Vk_Retired :: struct {
	swapchain: vk.SwapchainKHR,
	sems:      [VK_MAX_SWAP_IMAGES + VK_ACQUIRE_SEMAPHORES]vk.Semaphore,
	views:     [VK_MAX_SWAP_IMAGES]vk.ImageView,   // (a submit of `serial` may still draw into them)
	fences:    [VK_MAX_SWAP_IMAGES]vk.Fence,
	used:      [VK_MAX_SWAP_IMAGES]bool,   // its fence was given to a present
	serial:    u64,                        // the last submit that waited for or signalled its semaphores
	presents:  u64,                        // the device's presents when it was retired
}

// Exchanges what is one window's between the renderer and `s` (surface_use).
@(private)
vk_surface_exchange :: proc(r: ^Renderer, s: ^Surface) {
	exchange(r, s)
	slice.ptr_swap_non_overlapping(&r.vk.window, s.vk_backing, size_of(Vk_Window))
}

// The end of the CPU stage (cpu_stage.odin) on this backend: the window's device, surface and shaders, then the textures and
// heaps the stage kept on the CPU, given their images and buffers with their contents. False: no device (the frames stay on the CPU).
@(private)
vk_cpu_stage_end :: proc(r: ^Renderer, in_: Cpu_Stage_Init, size: [2]int) -> bool {
	when !CPU_FIRST { return true } else {
		defer vk_validation_flush()
		if !vk_init(r, in_.surface, size, in_.transparent, in_.space) {
			if r.failure.error == .None { r.failure.error = .Failed }
			for &td in r.textures { vk_garbage_texture(r, &td.vk) }
			_, backings := vk_release_device(&r.vk, nil)
			delete(backings)
			r.cpu.failed = true
			fmt.eprintln("render: the graphics device did not come: the frames stay on the CPU")
			return false
		}
		vk_stage_upload(r)
		cpu_stage_ended(r)
		return true
	}
}

// What the CPU stage held (a start's, a rest's), moved to the device just made: each texture's image in its slot, with its CPU
// copy when it has one (one written during a rest without one comes back empty: its owner uploads it again, device_generation),
// the heaps, the application shaders. A target or a snapshot (a rest's) goes: its owner asks for another.
@(private)
vk_stage_upload :: proc(r: ^Renderer) {
	when CPU_FIRST {
		for i in 1 ..< len(r.textures) {
			td := &r.textures[i]
			#partial switch td.kind {
			case .R8, .RGBA, .Slug_Curves, .Slug_Bands, .Data:
				if !vk_texture_objects(r, td) { fmt.eprintln("render: texture", i, "could not be made"); td^ = {kind = .Failed}; continue }
				if i < len(r.cpu.texels) && r.cpu.texels[i] != nil {
					bpp := cpu_texel_bytes(td)
					vk_write_texels(r, td, 0, 0, td.w, td.h, raw_data(r.cpu.texels[i]), td.w * bpp, bpp)
					if td.mips { td.mips_dirty = true }
				}
			case .None, .Failed:
			case:
				td^ = {}
				append(&r.free_textures, Texture(i))
			}
		}
		for kind in Heap_Kind {
			h := &r.heaps[kind]
			if h.cap == 0 { continue }
			buf, ok := vk_buffer_make(r, h.cap * HEAP_STRIDE[kind], vk_heap_usage(kind), false)
			if !ok { continue }
			h.vbuf = buf
			if data := r.cpu.heaps[kind]; len(data) > 0 { vk_heap_write(r, kind, 0, raw_data(data), len(data) / HEAP_STRIDE[kind]) }
		}
		vk_app_shaders_recreate(r)
	}
}

// The device at rest (rest.odin): the windows' swap chains, frame images and surfaces, the heaps, the read-backs, the application
// shaders' objects, then the device go; the instance stays (the process's: it holds no driver thread). The other windows' states
// stay listed (backings) for the device of the wake, which makes their surfaces again when each is used (vk_window_refresh).
@(private)
vk_rest :: proc(r: ^Renderer) {
	v := &r.vk
	if !r.lost { vk_flush(r, wait = true) }
	vk.DeviceWaitIdle(v.device)
	readback_device_lost(r)
	capture_release_device_objects(&r.capture)
	vk_app_shaders_release(r)
	vk_heaps_destroy(r)
	clear(&r.targets)
	r.targets_gen += 1
	inst_page := v.inst_page
	window, backings := vk_release_device(v, r.textures[:])
	if window.surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, window.surface, nil) }
	for b in backings { if b.surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, b.surface, nil); b.surface = 0 } }
	r.vk = {inst_page = inst_page, backings = backings}
	r.vk.pf.slot = -1
}

// The end of a rest: the device made early (or one made now), the current window's surface, frame image and swap chain when it
// shows (else when surface_remake brings it), the shaders, then what the stage held. False: no device; the renderer still rests.
@(private)
vk_rest_end :: proc(r: ^Renderer) -> bool {
	when !CPU_FIRST { return true } else {
		defer vk_validation_flush()
		backings, inst_page := r.vk.backings, r.vk.inst_page
		if !take_preloaded_device(r, r.software) {
			r.vk = {}
			if !vk_process_open() || !vk_create_device(r, r.software) {
				_, empty := vk_release_device(&r.vk, nil)
				delete(empty)
				r.vk = {inst_page = inst_page, backings = backings}
				return false
			}
		}
		r.vk.backings, r.vk.inst_page = backings, inst_page
		ok := vk_init_pipeline(r)
		switch {
		case !ok:
		case r.hidden:   // (its surface comes with its window: surface_remake, which makes its frame image then)
		case r.surface_handles.backend == .None:
			vk_frame_formats(r, r.half_float_offscreen)
			ok = vk_create_offscreen(r)
		case:
			r.transparent = r.transparent_asked
			ok = r.vk.can_swapchain && vk_window_open(r, r.surface_handles) == ""
		}
		if !ok {
			window, empty := vk_release_device(&r.vk, r.textures[:])
			if window.surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, window.surface, nil) }
			delete(empty)
			r.vk = {inst_page = inst_page, backings = backings}
			return false
		}
		vk_stage_upload(r)
		if !r.hidden { r.swap_gen, r.swap_space = r.device_generation, r.space_epoch }
		return true
	}
}


// Opens the renderer on a window: the device (made early, or now), the window's surface, frame image and swap chain, the shaders.
@(private)
vk_init :: proc(r: ^Renderer, surface: platform.Surface_Handles, size: [2]int, transparent: bool, space: Blend_Space) -> bool {
	defer vk_validation_flush()
	r.surface_handles = surface
	r.size = size
	r.transparent, r.transparent_asked = transparent, transparent
	r.space = space
	if !vk_process_open() { return init_fail(r, .No_Driver, string(vk_process.why[:vk_process.why_len])) }
	if surface.backend == .None { return init_fail(r, .No_Window, "an offscreen window has no surface: init_offscreen draws for it") }
	if !vk_process.surfaces { return init_fail(r, .No_Window, "the Vulkan loader has no VK_KHR_surface") }
	if !vk_take_preloaded_device(r, surface) { vk_create_device(r, false) or_return }
	if !r.vk.can_swapchain { return init_fail(r, .No_Window, "the device has no VK_KHR_swapchain") }
	if why := vk_window_open(r, surface); why != "" { return init_fail(r, .No_Window, why) }
	if !vk_init_pipeline(r) { return init_fail(r, .Failed, "the shaders cannot be made") }
	r.swap_gen, r.swap_space = r.device_generation, r.space_epoch
	return true
}

// The device made early (device_preload.odin), when it can present to this window: else it goes, and the caller makes one.
@(private)
vk_take_preloaded_device :: proc(r: ^Renderer, h: platform.Surface_Handles) -> bool {
	if !take_preloaded_device(r, software = false) { return false }
	surface := vk_surface_from_handles(h)
	fits := surface != 0 && r.vk.can_swapchain && vk_presents_to(&r.vk, surface)
	if surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, surface, nil) }
	if !fits {
		fmt.eprintln("render: vulkan: the device made early cannot present to this window: another is made")
		window, backings := vk_release_device(&r.vk, nil)
		_ = window
		delete(backings)
	}
	return fits
}

@(private)
vk_presents_to :: proc(v: ^Vk_State, surface: vk.SurfaceKHR) -> bool {
	supported: b32
	return vk.GetPhysicalDeviceSurfaceSupportKHR(v.physical, v.family, surface, &supported) == .SUCCESS && bool(supported)
}

// The window of `h` for the renderer's current window state: its surface, formats, frame image and swap chain. "": made;
// else why not (what was made of it stays, for vk_window_close).
@(private)
vk_window_open :: proc(r: ^Renderer, h: platform.Surface_Handles) -> string {
	v := &r.vk
	v.surface = vk_surface_from_handles(h)
	if v.surface == 0 { return fmt.tprintf("no Vulkan surface for a %v window", h.backend) }
	if !vk_presents_to(v, v.surface) { return "the device cannot present to this window" }
	if why := vk_window_formats(r); why != "" { return why }
	if !vk_create_offscreen(r) { return "the window's frame image cannot be made" }
	v.stale = true
	if !vk_swapchain_make(r) && v.swapchain == 0 && r.size.x > 0 && r.size.y > 0 { return "the swap chain cannot be made" }
	return ""
}

// Whether the frame is stored in half floats: a transparent window blended in linear light, which its compositor takes with its
// alpha (premultiplied), on a surface that offers them. A surface composited opaque (X11 and Wayland: the alpha mode is Opaque
// there) is 8 bits a channel, as an opaque window's: in half floats a compositor that has no format without alpha for them
// reads the alpha all the same, and what is drawn past [0, 1] (a highlight, a halo) showed as bars of white, or of the desktop
// behind the window, where 8 bits clamp it.
@(private)
frame_wants_fp16 :: proc(transparent: bool, space: Blend_Space, premultiplied, surface_has_fp16: bool) -> bool {
	return transparent && space == .Linear && premultiplied && surface_has_fp16
}

// The alpha mode of the swap chain: a see-through window's (an overlay) composites its alpha, premultiplied first; every other
// window is opaque. A see-through window whose frames are opaque (frame_begin's clear) is composited opaque, where the surface
// offers it.
@(private)
vk_surface_alpha :: proc(r: ^Renderer, supported: vk.CompositeAlphaFlagsKHR) -> vk.CompositeAlphaFlagsKHR {
	want := vk.CompositeAlphaFlagsKHR{.OPAQUE}
	if r.surface_handles.see_through {
		for m in ([?]vk.CompositeAlphaFlagKHR{.PRE_MULTIPLIED, .INHERIT, .POST_MULTIPLIED}) {
			if m in supported { want = {m}; break }
		}
		if r.opaque_frames && .OPAQUE in supported { want = {.OPAQUE} }
	}
	if want & supported == {} {
		for m in vk.CompositeAlphaFlagKHR { if m in supported { return {m} } }
	}
	return want
}

// The formats of the window: the frame's (half floats for a see-through window in linear light whose surface takes them
// premultiplied, else BGRA8 in the blend space) and the swap chain's, the same bytes (a BGRA8 frame copies into a BGRA8 image,
// sRGB or not). "": chosen; else why the surface cannot be drawn into.
@(private)
vk_window_formats :: proc(r: ^Renderer) -> string {
	v := &r.vk
	caps: vk.SurfaceCapabilitiesKHR
	if vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(v.physical, v.surface, &caps) != .SUCCESS { return "the surface says nothing of itself" }
	if .COLOR_ATTACHMENT not_in caps.supportedUsageFlags { return "the surface's images cannot be drawn into" }
	count: u32
	vk.GetPhysicalDeviceSurfaceFormatsKHR(v.physical, v.surface, &count, nil)
	formats := make([]vk.SurfaceFormatKHR, count, context.temp_allocator)
	vk.GetPhysicalDeviceSurfaceFormatsKHR(v.physical, v.surface, &count, raw_data(formats))
	vk.GetPhysicalDeviceSurfacePresentModesKHR(v.physical, v.surface, &count, nil)
	modes := make([]vk.PresentModeKHR, count, context.temp_allocator)
	vk.GetPhysicalDeviceSurfacePresentModesKHR(v.physical, v.surface, &count, raw_data(modes))
	r.present.tearing_ok, r.present.mailbox_ok = false, false
	for m in modes {
		if m == .IMMEDIATE { r.present.tearing_ok = true }
		if m == .MAILBOX { r.present.mailbox_ok = true }
	}
	has :: proc(formats: []vk.SurfaceFormatKHR, f: vk.Format) -> (vk.SurfaceFormatKHR, bool) {
		for sf in formats { if sf.format == f { return sf, true } }
		return {}, false
	}
	half, has_half := has(formats, .R16G16B16A16_SFLOAT)
	alpha := vk_surface_alpha(r, caps.supportedCompositeAlpha)
	premultiplied := alpha == {.PRE_MULTIPLIED}
	// (the window shows through only where its compositor takes its alpha: is_transparent says so)
	r.transparent = r.transparent_asked && alpha != {.OPAQUE}
	fp16 := frame_wants_fp16(r.transparent, r.space, premultiplied, has_half)
	vk_frame_formats(r, fp16)
	if fp16 {
		v.swap_format, v.swap_color = half.format, half.colorSpace
		return ""
	}
	// (the frame's own format: vk_draw_to_swap loads a texel and stores it, decoded and encoded the same way, so the bytes the
	// compositor gets are the frame's)
	if sf, ok := has(formats, v.view_format); ok { v.swap_format, v.swap_color = sf.format, sf.colorSpace; return "" }
	return fmt.tprintf("the surface offers no %v", v.view_format)
}

// The present mode the preferences ask for: no wait, a mailbox or tearing when offered; vsync, FIFO;
// on Wayland a mailbox, which the window paces on the compositor's word (platform.frame_shown_pending).
@(private)
vk_pick_present_mode :: proc(r: ^Renderer) -> vk.PresentModeKHR {
	if r.present.no_wait {
		if r.present.mailbox_ok { return .MAILBOX }
		if r.present.tearing_ok { return .IMMEDIATE }
	}
	vsync := present_call(r.present.mode, r.present.tearing_ok, r.present.interval, true).mode == .Vsync
	if r.surface_handles.backend == .Wayland && r.present.mailbox_ok && vsync { return .MAILBOX }
	return vsync ? .FIFO : .IMMEDIATE
}

// (Re)makes the swap chain for the window's size, present mode and alpha mode. False: none now (a window of no size, a surface
// that refuses: the frames are skipped until it can be made).
@(private)
vk_swapchain_make :: proc(r: ^Renderer) -> bool {
	v := &r.vk
	if v.surface == 0 || v.device == nil || r.lost { return false }
	caps: vk.SurfaceCapabilitiesKHR
	if vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(v.physical, v.surface, &caps) != .SUCCESS { return false }
	extent := caps.currentExtent
	if extent.width == max(u32) {
		extent = {u32(clamp(r.size.x, int(caps.minImageExtent.width), int(caps.maxImageExtent.width))), u32(clamp(r.size.y, int(caps.minImageExtent.height), int(caps.maxImageExtent.height)))}
	}
	if extent.width == 0 || extent.height == 0 { return false }   // (minimized: no swap chain of no size)
	mode := vk_pick_present_mode(r)
	count := max(caps.minImageCount, mode == .MAILBOX ? 3 : 2)
	if caps.maxImageCount > 0 { count = min(count, caps.maxImageCount) }
	count = min(count, VK_MAX_SWAP_IMAGES)
	alpha := vk_surface_alpha(r, caps.supportedCompositeAlpha)
	// (an image acquired is presented first: a retired swap chain must hold no image of ours, nor its semaphore's pending signal)
	if v.acquired { return v.swapchain != 0 }
	old := v.swapchain
	info := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR, surface = v.surface, minImageCount = count,
		imageFormat = v.swap_format, imageColorSpace = v.swap_color, imageExtent = extent, imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT}, imageSharingMode = .EXCLUSIVE,
		preTransform = caps.currentTransform, compositeAlpha = alpha, presentMode = mode, clipped = true, oldSwapchain = old,
	}
	swapchain: vk.SwapchainKHR
	res := vk.CreateSwapchainKHR(v.device, &info, nil, &swapchain)
	// (no wait for the device: the old swap chain, its semaphores and its present fences go once nothing uses them, vk_retired_collect)
	vk_swapchain_retire(v, &v.window)
	if res != .SUCCESS {
		fmt.eprintfln("render: vulkan: vkCreateSwapchainKHR: %v", res)
		if res == .ERROR_DEVICE_LOST { vk_lost(r, "vkCreateSwapchainKHR", res) }
		return false
	}
	v.swapchain = swapchain
	n: u32
	vk.GetSwapchainImagesKHR(v.device, swapchain, &n, nil)
	n = min(n, VK_MAX_SWAP_IMAGES)
	vk.GetSwapchainImagesKHR(v.device, swapchain, &n, &v.images[0])
	v.image_count = int(n)
	for i in 0 ..< v.image_count { v.views[i] = vk_view_make(v, v.images[i], v.swap_format, 0, 1) }
	sem := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	for i in 0 ..< v.image_count { vk.CreateSemaphore(v.device, &sem, nil, &v.present_sems[i]) }
	for i in 0 ..< VK_ACQUIRE_SEMAPHORES { vk.CreateSemaphore(v.device, &sem, nil, &v.acquire_sems[i]) }
	v.acquire_serial, v.acquire_next = {}, 0
	v.swap_extent = {int(extent.width), int(extent.height)}
	v.present_mode, v.alpha = mode, alpha
	v.stale = false
	if render_trace() { fmt.eprintfln("render: vulkan: swap chain %dx%d, %v, %d images (the old one %s), present fences %v", extent.width, extent.height, mode, n, old != 0 ? "retired" : "none", v.can_present_fence) }
	present_reset_surface(r, &v.latency)
	r.buffer_size, r.source_size = r.size, r.size
	return true
}

// A swap chain made again (or let go): it, its semaphores and its present fences go on the device's retired list, and the window has
// none. vkDeviceWaitIdle would not do: an idle queue says nothing of the presentation engine, which may still wait for a present's
// semaphores (NVIDIA's Wayland WSI does, and loses the device when one is destroyed under it). A present fence says when it is done.
@(private)
vk_swapchain_retire :: proc(v: ^Vk_State, w: ^Vk_Window) {
	if w.swapchain != 0 {
		ret := Vk_Retired{swapchain = w.swapchain, serial = w.swap_serial, presents = v.presents, views = w.views, fences = w.present_fences, used = w.fence_used}
		n := 0
		for s in w.present_sems { if s != 0 { ret.sems[n] = s; n += 1 } }
		for s in w.acquire_sems { if s != 0 { ret.sems[n] = s; n += 1 } }
		append(&v.retired, ret)
	} else {
		// (no swap chain, a window's first: nothing of it was used by a present)
		for s in w.present_sems { if s != 0 { vk.DestroySemaphore(v.device, s, nil) } }
		for s in w.acquire_sems { if s != 0 { vk.DestroySemaphore(v.device, s, nil) } }
		for f in w.present_fences { if f != 0 { vk.DestroyFence(v.device, f, nil) } }
		for view in w.views { if view != 0 { vk.DestroyImageView(v.device, view, nil) } }
	}
	w.swapchain = 0
	w.present_sems, w.acquire_sems, w.present_fences, w.fence_used, w.views = {}, {}, {}, {}, {}
	w.image_count, w.acquired = 0, false
	w.stale = true
}

// Presents of the device after which a retired swap chain without present fences goes (no maintenance 1: nothing says when its
// last present is done; every image of a swap chain has been presented and given back again by then), and after which one whose
// fence never signals goes all the same (a present the engine refused may signal none).
@(private) VK_RETIRED_PRESENTS :: 2 * VK_MAX_SWAP_IMAGES
@(private) VK_RETIRED_PRESENTS_MAX :: 240

// Frees the retired swap chains nothing uses any more: their last submit has run, and their presents are done (their fences have
// signalled, or without fences enough presents came since). `all`: every one (the device idle, about to go: its fences waited for).
@(private)
vk_retired_collect :: proc(v: ^Vk_State, all := false) {
	for i := len(v.retired) - 1; i >= 0; i -= 1 {
		ret := &v.retired[i]
		fenced := false
		for u in ret.used { if u { fenced = true } }
		free := all
		if !free && ret.serial <= v.done {
			since := v.presents - ret.presents
			if fenced {
				free = true
				for f, k in ret.fences { if ret.used[k] && vk.GetFenceStatus(v.device, f) != .SUCCESS { free = false } }
				free ||= since >= VK_RETIRED_PRESENTS_MAX
			} else {
				free = since >= VK_RETIRED_PRESENTS
			}
		}
		if !free { continue }
		if all {
			for f, k in ret.fences { if ret.used[k] { fv := f; vk.WaitForFences(v.device, 1, &fv, true, vk_fence_wait_ns(v)) } }
		}
		for s in ret.sems { if s != 0 { vk.DestroySemaphore(v.device, s, nil) } }
		for f in ret.fences { if f != 0 { vk.DestroyFence(v.device, f, nil) } }
		for view in ret.views { if view != 0 { vk.DestroyImageView(v.device, view, nil) } }
		vk.DestroySwapchainKHR(v.device, ret.swapchain, nil)
		unordered_remove(&v.retired, i)
	}
}

// The swap chain of a window and its semaphores, at once (the device idle: what they were used for has run; their present fences
// are waited for first).
@(private)
vk_swapchain_release :: proc(device: vk.Device, w: ^Vk_Window) {
	for f, k in w.present_fences { if f != 0 && w.fence_used[k] { fv := f; vk.WaitForFences(device, 1, &fv, true, VK_FENCE_WAIT_NS) } }
	for &f in w.present_fences { if f != 0 { vk.DestroyFence(device, f, nil); f = 0 } }
	w.fence_used = {}
	for &s in w.present_sems { if s != 0 { vk.DestroySemaphore(device, s, nil); s = 0 } }
	for &s in w.acquire_sems { if s != 0 { vk.DestroySemaphore(device, s, nil); s = 0 } }
	for &view in w.views { if view != 0 { vk.DestroyImageView(device, view, nil); view = 0 } }
	if w.swapchain != 0 { vk.DestroySwapchainKHR(device, w.swapchain, nil); w.swapchain = 0 }
	w.image_count, w.acquired = 0, false
	w.stale = true
}

// An image of the swap chain for this frame, waiting for one (FIFO: the vblank). False: none now (out of date and not
// remade, a hidden window, a device lost): the frame is skipped.
@(private)
vk_acquire :: proc(r: ^Renderer) -> bool {
	v := &r.vk
	if v.acquired { return true }
	if r.lost || v.surface == 0 || fault_hit(.Acquire) { return false }
	for _ in 0 ..< 2 {
		if (v.stale || v.swapchain == 0) && !vk_swapchain_make(r) { return false }
		k := v.acquire_next
		vk_serial_wait(r, v.acquire_serial[k])   // (the submit that last waited for this semaphore has run: it can be signalled again)
		index: u32
		res := vk.AcquireNextImageKHR(v.device, v.swapchain, VK_ACQUIRE_TIMEOUT_NS, v.acquire_sems[k], 0, &index)
		#partial switch res {
		case .SUCCESS, .SUBOPTIMAL_KHR:
			v.acquired, v.image, v.acquire_sem = true, index, k
			v.acquire_next = (k + 1) % VK_ACQUIRE_SEMAPHORES
			if res == .SUBOPTIMAL_KHR { v.stale = true }   // (presented as it is, then made again)
			return true
		case .ERROR_OUT_OF_DATE_KHR:
			v.stale = true
		case .ERROR_DEVICE_LOST:
			vk_lost(r, "vkAcquireNextImageKHR", res)
			return false
		case:   // (a timeout, a surface lost: no image this frame)
			if res != .TIMEOUT && res != .NOT_READY { v.stale = true }
			return false
		}
	}
	return false
}

// Records the drawing of the frame into the acquired image, which then goes to the presentation engine: a full-screen triangle
// that loads each texel of the frame (mip.wgsl's ps_copy). Texels past the frame (an image larger than it) load as zero.
@(private)
vk_draw_to_swap :: proc(r: ^Renderer) {
	v := &r.vk
	vk_barrier(r)
	cmd := vk_cmd(r)
	image := v.images[v.image]
	range := vk.ImageSubresourceRange{aspectMask = {.COLOR}, levelCount = 1, layerCount = 1}
	// (from the stage the acquire's semaphore is waited at: the transition comes after the presentation engine let the image go)
	to_target := vk.ImageMemoryBarrier2{
		sType = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT}, dstStageMask = {.COLOR_ATTACHMENT_OUTPUT}, dstAccessMask = {.COLOR_ATTACHMENT_WRITE},
		oldLayout = .UNDEFINED, newLayout = .COLOR_ATTACHMENT_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, image = image, subresourceRange = range,
	}
	dep := vk.DependencyInfo{sType = .DEPENDENCY_INFO, imageMemoryBarrierCount = 1, pImageMemoryBarriers = &to_target}
	vk.CmdPipelineBarrier2(cmd, &dep)
	pipe := vk_copy_pipeline(r, v.swap_format)
	view := v.views[v.image]
	if pipe != 0 && view != 0 && v.frame.view != 0 {
		extent := vk.Extent2D{u32(v.swap_extent.x), u32(v.swap_extent.y)}
		att := vk.RenderingAttachmentInfo{sType = .RENDERING_ATTACHMENT_INFO, imageView = view, imageLayout = .COLOR_ATTACHMENT_OPTIMAL, loadOp = .DONT_CARE, storeOp = .STORE}
		info := vk.RenderingInfo{sType = .RENDERING_INFO, renderArea = {extent = extent}, layerCount = 1, colorAttachmentCount = 1, pColorAttachments = &att}
		vk.CmdBeginRendering(cmd, &info)
		vk.CmdBindPipeline(cmd, .GRAPHICS, pipe)
		src := vk.DescriptorImageInfo{imageView = v.frame.view, imageLayout = .GENERAL}
		samp := vk.DescriptorImageInfo{sampler = v.s_img}
		writes := [2]vk.WriteDescriptorSet{vk_image_write(0, &src), vk_sampler_write(1, &samp)}
		vk.CmdPushDescriptorSetKHR(cmd, .GRAPHICS, v.pl_mip, 0, len(writes), raw_data(writes[:]))
		viewport := vk.Viewport{width = f32(extent.width), height = f32(extent.height), maxDepth = 1}
		scissor := vk.Rect2D{extent = extent}
		vk.CmdSetViewport(cmd, 0, 1, &viewport)
		vk.CmdSetScissor(cmd, 0, 1, &scissor)
		vk.CmdDraw(cmd, FULLSCREEN_VERTICES, 1, 0, 0)
		vk.CmdEndRendering(cmd)
	}
	to_present := vk.ImageMemoryBarrier2{
		sType = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT}, srcAccessMask = {.COLOR_ATTACHMENT_WRITE}, dstStageMask = {.ALL_COMMANDS},
		oldLayout = .COLOR_ATTACHMENT_OPTIMAL, newLayout = .PRESENT_SRC_KHR,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED, image = image, subresourceRange = range,
	}
	dep.pImageMemoryBarriers = &to_present
	vk.CmdPipelineBarrier2(cmd, &dep)
	v.dirty = true
}

// The fence the present of `image` signals (swapchain maintenance 1), its last one waited for first: an image given back by the
// swap chain has had its last present done, so the wait is at once. 0: presents carry no fence on this device.
@(private)
vk_present_fence :: proc(v: ^Vk_State, image: u32) -> vk.Fence {
	if !v.can_present_fence { return 0 }
	f := &v.present_fences[image]
	if f^ == 0 {
		info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO}
		if vk.CreateFence(v.device, &info, nil, f) != .SUCCESS { return 0 }
	} else if v.fence_used[image] {
		vk.WaitForFences(v.device, 1, f, true, vk_fence_wait_ns(v))
		vk.ResetFences(v.device, 1, f)
	}
	v.fence_used[image] = true
	return f^
}

// The rectangles of a present (VK_KHR_incremental_present), clamped to the swap chain's images: what changed since the
// window's last present. n 0: the whole image.
@(private)
vk_present_rects :: proc(d: Present_Damage, extent: [2]int, out: []vk.RectLayerKHR) -> (n: int) {
	if !d.partial { return 0 }
	d := d
	for rc in d.rects[:d.count] {
		x0, y0 := clamp(int(rc.x0), 0, extent.x), clamp(int(rc.y0), 0, extent.y)
		x1, y1 := clamp(int(rc.x1), x0, extent.x), clamp(int(rc.y1), y0, extent.y)
		if x1 <= x0 || y1 <= y0 || n >= len(out) { continue }
		out[n] = {offset = {i32(x0), i32(y0)}, extent = {u32(x1 - x0), u32(y1 - y0)}}
		n += 1
	}
	return
}

// Presents the acquired image, after its semaphore, with the frame's damage when the device can say it.
@(private)
vk_present :: proc(r: ^Renderer, damage: Present_Damage) -> vk.Result {
	v := &r.vk
	image := v.image
	info := vk.PresentInfoKHR{
		sType = .PRESENT_INFO_KHR, waitSemaphoreCount = 1, pWaitSemaphores = &v.present_sems[image],
		swapchainCount = 1, pSwapchains = &v.swapchain, pImageIndices = &image,
	}
	rects: [MAX_DAMAGE_RECTS]vk.RectLayerKHR
	region: vk.PresentRegionKHR
	regions := vk.PresentRegionsKHR{sType = .PRESENT_REGIONS_KHR, swapchainCount = 1, pRegions = &region}
	v.presented_rects = 0
	if v.can_incremental {
		if n := vk_present_rects(damage, v.swap_extent, rects[:]); n > 0 {
			region = {rectangleCount = u32(n), pRectangles = raw_data(rects[:])}
			info.pNext = &regions
			v.presented_rects = n
		}
	}
	fence := vk_present_fence(v, image)
	fences := vk.SwapchainPresentFenceInfoKHR{sType = .SWAPCHAIN_PRESENT_FENCE_INFO_KHR, pNext = info.pNext, swapchainCount = 1, pFences = &fence}
	if fence != 0 { info.pNext = &fences }
	v.presents += 1
	return vk.QueuePresentKHR(v.queue, &info)
}

// The window's size changed: its frame is drawn in the top-left `size` of the frame image, made again only when `size` outgrows
// it (vk_frame_allocation; the outgrown one goes as a retired swap chain does: vk_garbage_sized). The swap chain follows before
// the next acquire.
@(private)
vk_window_resize :: proc(r: ^Renderer, size: [2]int) {
	r.size = size
	v := &r.vk
	if v.device == nil { return }
	if v.frame.image == 0 || vk_frame_allocation(r, v.frame_size, size) != v.frame_size {
		vk_garbage_sized(r, &v.frame)
		vk_garbage_sized(r, &v.side)
		vk_create_offscreen(r)
	}
	// (what the frame image held is of the old size: the next frame is drawn whole)
	v.frame_ready, v.side_ready = false, false
	r.buffer_size, r.source_size = r.size, r.size
	v.stale = true
}

// The window's formats follow the blend space (set_blend_space, or a window set aside meanwhile: surface_use).
@(private)
vk_retarget :: proc(r: ^Renderer) {
	v := &r.vk
	if v.device == nil { return }
	vk_garbage_sized(r, &v.frame)
	vk_garbage_sized(r, &v.side)
	if v.surface != 0 { _ = vk_window_formats(r) } else { vk_frame_formats(r, r.half_float_offscreen) }
	vk_create_offscreen(r)
	v.stale = true
}

// What a window has of the device, released (its surface stays: it is the instance's). The device is idle.
@(private)
vk_window_release_device_objects :: proc(v: ^Vk_State, w: ^Vk_Window) {
	vk_swapchain_release(v.device, w)
	vk_texture_free(v, &w.frame)
	vk_texture_free(v, &w.side)
	w.frame_ready, w.side_ready = false, false
}

// The renderer's current window state goes: its swap chain, its images, its surface.
@(private)
vk_window_close :: proc(r: ^Renderer) {
	v := &r.vk
	if v.device != nil {
		vk_flush(r, wait = true)
		vk.DeviceWaitIdle(v.device)
		vk_swapchain_release(v.device, &v.window)
		vk_garbage_texture(r, &v.frame)
		vk_garbage_texture(r, &v.side)
	}
	if v.surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, v.surface, nil); v.surface = 0 }
}

// A second window on the renderer's device (surface_init): its surface, frame image and swap chain, made in `s`.
@(private)
vk_surface_init :: proc(r: ^Renderer, s: ^Surface, handles: platform.Surface_Handles, size: [2]int, transparent: bool) -> bool {
	defer vk_validation_flush()
	if r.vk.device == nil || r.lost || !r.vk.can_swapchain { fmt.eprintln("render: vulkan: no device for a second window"); return false }
	s.vk_backing = new(Vk_Window)
	vk_surface_exchange(r, s)
	r.size, r.surface_handles, r.transparent, r.transparent_asked = size, handles, transparent, transparent
	r.swap_gen, r.swap_space = r.device_generation, r.space_epoch
	why := vk_window_open(r, handles)
	if why != "" {
		fmt.eprintln("render: vulkan: a second window:", why)
		vk_window_close(r)
	}
	vk_surface_exchange(r, s)
	if why != "" { free(s.vk_backing); s.vk_backing = nil; return false }
	append(&r.vk.backings, s.vk_backing)
	return true
}

@(private)
vk_surface_use :: proc(r: ^Renderer, s: ^Surface) {
	if s.vk_backing == nil { return }
	vk_surface_exchange(r, s)
	vk_window_refresh(r)
}

// The window the renderer holds now was set aside while the device was recreated (its swap chain and frame image went with the old
// device) or while the blend space changed.
@(private)
vk_window_refresh :: proc(r: ^Renderer) {
	if r.lost { return }
	v := &r.vk
	if r.swap_gen != r.device_generation {
		// (a window of before a rest: its surface went with the device. A hidden one waits for surface_remake)
		if r.surface_handles.backend != .None && v.surface == 0 {
			if r.hidden { return }
			v.surface = vk_surface_from_handles(r.surface_handles)
		}
		ok := true
		if r.surface_handles.backend == .None {
			vk_frame_formats(r, r.half_float_offscreen)
			ok = vk_create_offscreen(r)
		} else {
			r.transparent = r.transparent_asked
			ok = v.surface != 0 && vk_presents_to(v, v.surface) && vk_window_formats(r) == "" && vk_create_offscreen(r)
			v.stale = true
		}
		if !ok {
			fmt.eprintln("render: a window could not be remade after the device was recreated")
			r.lost = true
		}
		r.swap_gen, r.swap_space = r.device_generation, r.space_epoch
	} else if r.swap_space != r.space_epoch {
		vk_retarget(r)
		r.swap_space = r.space_epoch
	}
}

@(private)
vk_surface_destroy :: proc(r: ^Renderer, s: ^Surface) {
	if s.vk_backing == nil { return }
	if r.vk.device != nil {
		vk_surface_exchange(r, s)
		vk_window_close(r)
		capture_destroy(r)
		present_destroy(r)
		vk_surface_exchange(r, s)
		for b, i in r.vk.backings { if b == s.vk_backing { unordered_remove(&r.vk.backings, i); break } }
	}
	free(s.vk_backing)
	s.vk_backing = nil
}

// The current window leaves the screen (surface_drop): its swap chain and surface go before the native surface does.
@(private)
vk_surface_drop :: proc(r: ^Renderer) {
	v := &r.vk
	if v.device != nil {
		vk_flush(r, wait = true)
		vk.DeviceWaitIdle(v.device)
		vk_swapchain_release(v.device, &v.window)
	}
	if v.surface != 0 { vk.DestroySurfaceKHR(vk_process.instance, v.surface, nil); v.surface = 0 }
}

// A surface on `handles` for the current window (surface_remake); its swap chain is made at the next frame.
@(private)
vk_surface_make_again :: proc(r: ^Renderer, handles: platform.Surface_Handles) {
	vk_surface_drop(r)
	r.surface_handles = handles
	r.transparent = r.transparent_asked
	if r.lost { return }
	r.vk.surface = vk_surface_from_handles(handles)
	r.vk.stale = true
	// (a window hidden through a rest: its formats and frame image come now, on the device of the wake)
	if r.swap_gen != r.device_generation { vk_window_refresh(r) }
}
