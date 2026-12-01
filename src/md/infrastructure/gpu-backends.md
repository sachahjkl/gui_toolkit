# GPU backends of our own: Vulkan and Direct3D 12

The renderer reaches the GPU through two backends today: Direct3D 11 (Windows' default) and WebGPU through wgpu-native
(Linux; Windows as an option). Both are replaced by backends of our own, on Vulkan and on Direct3D 12, written in Odin
against the APIs directly. wgpu-native, naga at run time, Direct3D 11, the HLSL translation and the Windows-only DXBC
step (`shaders.yml`) go once both pass the whole CI.

## Why

- **The renderer is ours down to the GPU.** A 2D renderer with a dozen pipelines, one target change per pass and a few
  kinds of resources needs a small, fixed part of what wgpu offers. The rest is a dependency we pin, download, and
  debug through (the `discard` compiled by DXC on WARP; the depth pipelines that held the device).
- **What wgpu-native does not give**: a pipeline cache (`VkPipelineCache`, `ID3D12PipelineLibrary`): our start's cost
  is compiling pipelines; incremental present on Wayland (`VK_KHR_incremental_present`): the partial redraw stops at
  the swap chain today; the choice of the shader compiler: DXIL compiled offline, never FXC or DXC at run time.

## The boundary (unchanged)

`frame_walk.odin` decides the order of a frame: batches, target changes, the partial redraw's cut, scissors, Slug's
split. A backend gives the `walk_*` procedures and those `api.odin` calls (device, textures, surfaces, present,
capture, read-back, video, application shaders, GPU times). `RENDER_BACKEND` (`TOOLKIT_RENDER`) chooses one when the
program is compiled: `"vulkan"` and `"d3d12"` join `"wgpu"` and `"d3d11"`, then replace them. The `when USE_WGPU`
branches outside the backend files become a switch on the backend.

## Decisions

- **Vulkan 1.3 core, the modern subset.** Dynamic rendering (no render pass objects), synchronization2 (one barrier
  call per target change), push descriptors for each batch's few bindings and a descriptor set of textures indexed in
  the shader. Every device we draw on has them: NVIDIA (house-desktop), lavapipe (CI, tests), AMD and Intel's Mesa.
- **Direct3D 12 with the same shape**: one root signature (constants, tables of the frame, a descriptor heap of
  textures), enhanced barriers where present, else legacy transitions.
- **Memory: a few heaps, no general allocator.** Upload rings per frame in flight (host-visible, coherent), device-local
  textures and tables in blocks; a texture's lifetime is the renderer's handle's, freed after its last frame retires.
- **Two frames in flight**, a fence each. A frame's uploads, tables and constants live in its ring until its fence.
- **Shaders compiled offline, embedded.** The WGSL stays the source for now: `tools/shaders` writes SPIR-V (naga) and
  DXIL (naga to HLSL, then DXC) into generated files, the same on every system; Shokado replaces naga when it is
  stable (ROADMAP, Maybe). No shader compiler runs in a program.
- **The pipeline cache on disk**, in the program's state folder, keyed by the device and the driver's version and
  the shaders' hash; a stale or foreign cache is ignored, never trusted blindly.
- **Surfaces**: `VK_KHR_wayland_surface`, `VK_KHR_xlib_surface` / `xcb`, `VK_KHR_win32_surface`; Direct3D 12:
  `CreateSwapChainForHwnd`, and `CreateSwapChainForComposition` for a translucent window (DirectComposition, as
  today). Present modes as the preferences ask (vsync, tearing); a swap chain out of date is made again.
- **Device loss** is the same machine as today (`Renderer.lost`, recover, the `lifecycle` tests): `VK_ERROR_DEVICE_LOST`
  and `DXGI_ERROR_DEVICE_REMOVED` lead to it.
- **No GL fallback.** wgpu's GL backend served a Linux with no Vulkan driver; Mesa ships lavapipe everywhere it ships
  GL, and the CPU stage (`cpu_raster.odin`) draws when there is no device at all.
- **Validation is a test's failure.** Tests run with `VK_LAYER_KHRONOS_validation` (lavapipe) and the Direct3D 12 debug
  layer (WARP); a message of either fails the test that made it.

## The steps

1. **Vulkan, beside wgpu** (`TOOLKIT_RENDER=vulkan`): device, offscreen target, the frame's walk, textures, read-back.
   The pixel suites run on it in the Linux job; a parity test draws the same frames with wgpu and Vulkan.
2. **Vulkan windows**: swap chain, present modes, partial redraw with incremental present, latency, a second window.
   Test programs for house-desktop: the examples and two programs built with it.
3. **The rest of the backend's surface**: video planes, application shaders, GPU times, the pipeline cache, the
   device at rest (render.rest, device-rest.md: wgpu only until then, REST_SUPPORTED).
4. **Direct3D 12**, the same steps, on WARP in CI and the Windows VM.
5. **Vulkan and Direct3D 12 become the defaults**; wgpu-native, Direct3D 11, naga at run time and `shaders.yml` go.

## Step 1 as built

`vk_core.odin` and `vk_frame.odin`, offscreen renderers only. Where it differs from the decisions above, or decides what they
leave open:

- **Every image is in the GENERAL layout** from its creation (zeroed then, as wgpu's textures are). No layout is tracked; a
  command that follows another waits for it by one global barrier (`vk_barrier`). Desktop drivers pay little for GENERAL;
  a swap chain image (step 2) has its own PRESENT transitions.
- **Textures are pushed per batch**, not indexed: the WGSL binds named textures (`atlas`, `image`, `backdrop`, Slug's two),
  so group 1 is a push descriptor set of five sampled images. The indexed table needs `binding_array` in the WGSL (or
  Shokado); until then descriptor indexing is not asked of the device.
- **One allocation per image and per heap**, device-local; the rings are the only blocks. The blocks of the decision above
  come when an application's count of textures nears `maxMemoryAllocationCount`.
- **The frame's tables live in its ring**, bound where they are written: no buffer of tables is kept, and every instance is
  written each frame (no dirty-range diff, which only paid off for a device-local copy).
- **Commands go into one open command buffer** per frame slot from the first upload; `frame_end` submits it. A read-back
  submits what is open and waits; a poll submits it and never waits.
- **Partial redraw** draws into the offscreen image in place (it keeps the last frame), cut to the region and cleared there by
  `vkCmdClearAttachments`: no kept target and no copy, what a swap chain with incremental present will do too.
- **Validation**: `TOOLKIT_VULKAN_VALIDATION=1` turns the layer on (message limit off). The layer speaks on the thread whose
  call made the message; the backend says the messages as `log` errors in that thread's context when its call returns, which
  fails the test running there.

## Step 2 as built

`vk_window.odin` and `vk_surface_linux.odin`: Linux's windows, Wayland and X11 (XCB).

- **A window draws into a frame image of its own, kept from frame to frame**, as an offscreen renderer does; `frame_end` draws
  it into the image the swap chain gives and presents that. Partial redraw, capture and read-back are then one path for both,
  and a frame of a region rasterizes the region alone. The pass costs the GPU a read of the frame each present; buffer age
  (drawing the union of the regions an image missed) would spare it, at the price of a region per image of the swap chain.
- **The frame goes into the swap chain image by a draw, never by a transfer**: a full-screen triangle that loads each texel
  (`mip.wgsl`'s `ps_copy`, which wgpu uses for the same reason), into a render target view of the image. The swap chain has the
  frame's own format, so the texel loaded is the texel stored, and its images are render targets only.
- **A resize never releases a window's size-dependent image**: the frame image, its side image (damage verify) and the depth
  image are allocated larger than the window (`vk_frame_allocation`, one rule for all three) and drawn in their top-left part,
  the window's size: render area, viewport and scissor are the window's, `ps_copy` loads that part. A shrink keeps the
  allocation. A growth past it allocates, per axis, `max(asked, 1.5 × current)` rounded up to 256, and the old image waits on the
  garbage list until its last submit has run and `VK_RETIRED_PRESENTS` presents more have been made (the swap chains' margin).
  The renderer does not know the output's size, so the allocation follows growth alone; on a larger output it follows at the
  next growth. Damage rectangles and present regions are in window pixels, clamped to the window. An offscreen renderer
  keeps the exact size: no present engine reads its images. Cost: a window opened at 3840 × 2160 holds 3840 × 2304 (BGRA8:
  35.4 MB instead of 33.2 MB); measured on house-desktop, a window grown from 1600 × 1000 to 3840 × 2100 holds 4352 × 2304
  (40.1 MB instead of 32.3 MB, +24 %), depth the same ratio. At most 1.5 × each axis, plus the rounding.
- **Why**: on NVIDIA (595.71, RTX 4070 SUPER, ShojiWM on DRM), repeated resizes that shrank the window faulted the GPU: Xid 13,
  an MMU fault in a shader warp (earlier builds showed Xid 109, a context switch timeout, then a lost device). Validation,
  synchronization validation and GPU-assisted validation were silent; robust buffer and image access changed nothing. Keeping
  every freed frame image alive stopped the fault, keeping any other freed object did not, and a few microseconds of CPU work
  in the resize hid it: something (the driver at present, or its own work) still reads a released frame image after our
  fences say done. The fix removes the class, not the instance: no size-dependent image is released while the window lives
  and presents, except one outgrown, which waits for presents as a retired swap chain does. Refused: `vkCmdCopyImage` into a
  `TRANSFER_DST` swap chain (it faulted the same way; the draw alone did not end the faults); a frame image freed at its
  serial (the fault).
- **The present names the region** (`VK_KHR_incremental_present` when the device offers it): the compositor composes only it.
- **The image is acquired at `frame_begin`**, before the frame reads its input: in FIFO the acquire paces the frames. An image a
  frame does not present (a region of nothing) stays acquired for the next one.
- **Semaphores**: an acquire signals one of a ring, reused once the submit that waited for it has run; the submit signals the
  image's own, which its present waits for.
- **A swap chain made again is retired, never destroyed at once**: made with `oldSwapchain`, then the old one, its semaphores
  and its present fences wait on the device's retired list until the last submit that used them has run and their presents
  are done. A present carries a fence (swapchain maintenance 1, where offered) that says so; without one, a retired swap chain
  goes `2 × VK_MAX_SWAP_IMAGES` presents later. `vkDeviceWaitIdle` is no answer: an idle queue says nothing of the presentation
  engine, which may still wait for a present's semaphores (NVIDIA's Wayland WSI does, and lost the device when a resize destroyed
  them). A swap chain is never made again while one of its images is acquired: that image is presented first.
- **Every command buffer starts with the global barrier**: on one queue, submission order orders the start of commands, not
  their memory, so a submit's first command waits for what the earlier ones wrote and read (synchronization validation).
- **Present modes** as wgpu picks them: FIFO for vsync (a mailbox on Wayland, which the window paces on the compositor's word),
  IMMEDIATE or MAILBOX for no wait. A change of mode, of size, of a see-through window's alpha, or a swap chain out of date or
  suboptimal makes the swap chain again before the next acquire.
- **A second window** is a `Vk_Window` on the heap, exchanged whole by `surface_use`; the device lists them, so a recovery and a
  destroy release every swap chain before the device. A recovery keeps the surfaces (the instance's).
- **The device made early** (`preload_device`) makes, on its thread, the shaders and the first frame's two pipelines: a window's
  frame format is the frame image's, known before the window.
- **The CPU first-frame stage** is kept: its end makes the window, then gives the textures and heaps their GPU objects.
- **No latency object**: as wgpu on Linux, `wait_frame_slot` returns at once; the frame statistics come from the compositor's
  answers (`present_done_estimate`, shared with wgpu).

## Step 3 as built

`vk_profile.odin`, `vk_video.odin`, `vk_app.odin`, `vk_pipeline_cache.odin`, and the Vulkan side of `rest.odin`.

- **GPU times**: a timestamp query pool of `GPU_QUERY_FRAMES` slots, written in the frame's command buffer (`vkCmdWriteTimestamp2`):
  the submit's start, one after each step (a target's draws, a clear, a copy, a filter pass), the end. A slot is reset in the
  command buffer that writes it, and read `GPU_QUERY_FRAMES` timed submits later with `vkGetQueryPoolResults` without the wait
  flag: the CPU never waits, a slot not ready is read later. Supported when the queue family's `timestampValidBits` is not 0;
  ticks become milliseconds by `timestampPeriod`. The steps and the profile are `gpu_profile.odin`'s, as on wgpu.
- **Video planes**: the planes come from memory (I420, NV12, and P010 / I420_10 when the device samples 16-bit normalized
  formats), each an image of its own kept between pictures (made again when its size or format changes, the old one through the
  garbage list), written through the frame's ring, then `video.wgsl` (its SPIR-V beside the others) draws the picture into the
  target's level 0 in the open command buffer; the target's mips are drawn before it is next sampled. A decoder's texture
  (`gpu_texture`) is refused, as on wgpu.
- **Application shaders**: SPIR-V written ahead of time by the same naga path (`odin run tools/shaders -- app <name> <file.wgsl>
  <dir>` writes `<name>.spv` beside `<name>.dxbc` and `<name>.sha256` on every system), given as `App_Shader_Desc.spirv`, refused
  when the SHA-256 of the module's source differs. The pipeline layout is the frame's two sets plus group 2 (the parameters' table
  and four textures), a descriptor set of the slot's pool for each draw: group 1 is already the one push descriptor set a
  layout may have. One pipeline per target format and blend mode, as on wgpu.
- **The pipeline cache**: one `VkPipelineCache` per device, loaded when the device is made (on the thread that makes it: the
  device made early's at a start), given to every pipeline. The file is `<cache>/gui_toolkit/vulkan/<uuid>-<vendor>-<device>-
  <driver>-<shaders>.bin` in the user's cache folder (`XDG_CACHE_HOME`): the toolkit's pipelines are the same in every program,
  and a cache is what may be deleted. `<uuid>` is the driver's `pipelineCacheUUID`; `<shaders>` hashes the embedded SPIR-V. The
  driver checks the blob's header again; a file it refuses is ignored. Written when new pipelines were made since the last write:
  the blob is taken on the renderer's thread, the file written by a thread of its own (a temporary name, then renamed), joined
  when the device goes. A test build keeps it in memory: tests write nothing in the person's folders.
  Measured on house-desktop (RTX 4070 SUPER, driver 595.71, showcase in a headless sway, three starts each): the device made
  early is ready (device, shaders, the first frame's and the depth pass's pipelines) 2.06 to 2.10 s after it is asked for with
  no cache at all (NVIDIA's own disk cache off), 0.29 to 0.31 s with ours (1.26 MB); the first GPU picture 2.60 to 2.64 s, then
  0.31 to 0.33 s. NVIDIA's disk cache, on by default, gives the same 0.29 s from the second start: ours is what a driver without
  one gets, and the first start after a driver update. lavapipe keeps nothing in it (a 32-byte header).
- **The device at rest**: `REST_SUPPORTED` is `CPU_FIRST` on both backends. `rest` waits for the device, releases every window's
  swap chain and surface (a hidden Wayland window's surface is gone already), the heaps, the read-backs, then the device; the
  instance stays (the process's: it holds no driver thread). The end of the rest is the end of the CPU stage on a device made
  early or made then, without a window when the renderer's own is hidden.
- **The window's depth pass**: as on wgpu (`WGPU_WINDOW_DEPTH`), a window draws with the depth pass on Linux once the depth
  pipelines are made, asked or not.

## Refused

- **SDL's GPU API.** It would take the same SPIR-V and DXIL, but it wants an `SDL_Window` over our own windows, and it
  is another layer we would debug through.
- **Keeping wgpu with SPIR-V passthrough.** Experimental, and the pipeline cache and incremental present still missing.
