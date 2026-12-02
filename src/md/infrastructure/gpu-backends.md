# GPU backends of our own: Vulkan and Direct3D 12

The renderer reaches the GPU through backends of our own, written in Odin against the APIs directly. Vulkan is the
renderer on Linux, the only one there (step 5 for Linux, below). Windows draws with Direct3D 11 until Direct3D 12 passes
the whole CI; then Direct3D 11, the HLSL translation and the Windows-only DXBC step (`shaders.yml`) go. WebGPU through
wgpu-native was the renderer of Linux before Vulkan, and is gone.

## Why

- **The renderer is ours down to the GPU.** A 2D renderer with a dozen pipelines, one target change per pass and a few
  kinds of resources needed a small, fixed part of what wgpu offered. The rest was a dependency we pinned, downloaded, and
  debugged through (the `discard` compiled by DXC on WARP; the depth pipelines that held the device).
- **What wgpu-native did not give**: a pipeline cache (`VkPipelineCache`, `ID3D12PipelineLibrary`): our start's cost
  is compiling pipelines; incremental present on Wayland (`VK_KHR_incremental_present`): the partial redraw stops at
  the swap chain there; the choice of the shader compiler: DXIL compiled offline, never FXC or DXC at run time.

## The boundary

`frame_walk.odin` decides the order of a frame: batches, target changes, the partial redraw's cut, scissors, Slug's
split. A backend gives the `walk_*` procedures and those `api.odin` calls (device, textures, surfaces, present,
capture, read-back, video, application shaders, GPU times). `RENDER_BACKEND` (`TOOLKIT_RENDER`) chooses one when the
program is compiled: `"d3d11"` (Windows' default) or `"vulkan"` (every other system's, and Windows' when asked); `"d3d12"`
joins them, then replaces `"d3d11"`. Outside the backend files a branch is `when USE_VULKAN` or `when USE_D3D11`.

## Decisions

- **Vulkan 1.3 core, the modern subset.** Dynamic rendering (no render pass objects), synchronization2 (one barrier
  call per target change), push descriptors for each batch's few bindings and a descriptor set of textures indexed in
  the shader. Every device we draw on has them: NVIDIA (house-desktop), lavapipe (CI, tests), AMD and Intel's Mesa.
- **Direct3D 12 with the same shape**: one root signature (constants, tables of the frame, a descriptor heap of
  textures), enhanced barriers where present, else legacy transitions.
- **Memory: a few heaps, no general allocator.** Upload rings per frame in flight (host-visible, coherent), device-local
  textures and tables in blocks; a texture's lifetime is the renderer's handle's, freed after its last frame retires.
- **Two frames in flight**, a fence each. A frame's uploads, tables and constants live in its ring until its fence.
- **Shaders compiled offline, embedded.** The source is Bento; `tools/shaders` writes one SPIR-V and one DXIL blob per
  entry point with Shokado, the same on every system, and the backends' descriptor layouts follow Shokado's numbering (set 0
  constants and storage, set 1 textures, set 2 samplers): [shaders.md](shaders.md). No shader compiler runs in a program.
- **The pipeline cache on disk**, in the program's state folder, keyed by the device and the driver's version and
  the shaders' hash; a stale or foreign cache is ignored, never trusted blindly.
- **Surfaces**: `VK_KHR_wayland_surface`, `VK_KHR_xlib_surface` / `xcb`, `VK_KHR_win32_surface`; Direct3D 12:
  `CreateSwapChainForHwnd`, and `CreateSwapChainForComposition` for a translucent window (DirectComposition, as
  today). Present modes as the preferences ask (vsync, tearing); a swap chain out of date is made again.
- **Device loss** is the same machine as today (`Renderer.lost`, recover, the `lifecycle` tests): `VK_ERROR_DEVICE_LOST`
  and `DXGI_ERROR_DEVICE_REMOVED` lead to it.
- **No GL fallback.** wgpu's GL backend served a Linux with no Vulkan driver. Mesa ships lavapipe, its software Vulkan,
  in the same package as its drivers of graphics cards (`mesa-vulkan-drivers`), and everywhere it ships GL:
  `vk_device_rank` takes it when there is no GPU. A GL path would be a second renderer to test for the machines that
  have neither; the no-graphics sentence asks for that package (no-graphics.md).
- **Validation is a test's failure.** Tests run with `VK_LAYER_KHRONOS_validation` (lavapipe) and the Direct3D 12 debug
  layer (WARP); a message of either fails the test that made it.

## The steps

1. **Vulkan, beside wgpu** (`TOOLKIT_RENDER=vulkan`): device, offscreen target, the frame's walk, textures, read-back.
   The pixel suites ran on it in the Linux job beside wgpu's.
2. **Vulkan windows**: swap chain, present modes, partial redraw with incremental present, latency, a second window.
   Test programs for house-desktop: the examples and two programs built with it.
3. **The rest of the backend's surface**: video planes, application shaders, GPU times, the pipeline cache, the
   device at rest (render.rest, device-rest.md: wgpu only until then, REST_SUPPORTED).
4. **Direct3D 12**, the same steps, on WARP in CI and the Windows VM.
5. **Vulkan and Direct3D 12 become the defaults**; wgpu-native, Direct3D 11, naga at run time and `shaders.yml` go.
   Linux's half is done: Vulkan is its only renderer, and wgpu-native is gone from every system.

## Step 1 as built

`vk_core.odin` and `vk_frame.odin`, offscreen renderers only. Where it differs from the decisions above, or decides what they
leave open:

- **Every image is in the GENERAL layout** from its creation (zeroed then: what is never written reads transparent). No layout is tracked; a
  command that follows another waits for it by one global barrier (`vk_barrier`). Desktop drivers pay little for GENERAL;
  a swap chain image (step 2) has its own PRESENT transitions.
- **Textures are pushed per batch**, not indexed: the shaders bind named textures (`atlas`, `image`, `backdrop`, Slug's two),
  so set 1 is a push descriptor set of five sampled images. The samplers are immutable, in set 2, one set made with the device
  and never pushed (lavapipe on Windows sampled nothing through an immutable sampler of a push set). An indexed table would be
  Bento's bindless heaps; until then descriptor indexing is not asked of the device.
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
  (`mip.bento`'s `ps_copy`, which wgpu used for the same reason), into a render target view of the image. The swap chain has the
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
- **Semaphores and acquire fences**: an acquire signals both a semaphore and a fence from a ring; the semaphore is reused once the
  submit that waited for it has run, and the fence ensures the presentation engine finished signalling before teardown. The submit
  signals the image's own present semaphore, waited on by its present. Before `vk_submit` signals `present_sems[image]`, the backend
  waits on that image's prior present fence (when `swapchain_maintenance1` is active) or on the acquire fence (without it) so a
  present semaphore is never reused while an earlier present still waits on it. A failed present discards its fence instead of
  leaving an unsignalled fence that would time out on teardown.
- **A swap chain made again is retired, never destroyed at once**: made with `oldSwapchain`, tagged with its owning `surface` and
  `window_id`, then the old one, its semaphores and its present fences wait on the device's retired list until the last submit that
  used them has run and their presents are done. A present carries a fence (swapchain maintenance 1, where offered) that says so;
  without one, a retired swap chain goes `2 × VK_MAX_SWAP_IMAGES` presents of its own window later (per-window `presents` counter,
  used for outgrown sized images too so one busy window never collects another window's resources early). Before
  `vkDestroySurfaceKHR`, every retired swap chain matching that surface is collected and destroyed. `vkDeviceWaitIdle` is no answer:
  an idle queue says nothing of the presentation engine, which may still wait for a present's semaphores (NVIDIA's Wayland WSI does,
  and lost the device when a resize destroyed them). A swap chain is never made again while one of its images is acquired: that
  image is presented first.
- **Per-window capture buffers**: each window's Vulkan capture host buffer (`capture_vbuf`) lives in `Vk_Window` and retires through
  `Vk_Garbage`, so device teardown releases every window's capture buffer before `vkDestroyDevice` and an in-flight capture on device
  loss is never freed while the copy command runs.
- **Every command buffer starts with the global barrier**: on one queue, submission order orders the start of commands, not
  their memory, so a submit's first command waits for what the earlier ones wrote and read (synchronization validation).
- **Present modes**: FIFO for vsync (a mailbox on Wayland, which the window paces on the compositor's word),
  IMMEDIATE or MAILBOX for no wait. A change of mode, of size, of a see-through window's alpha, or a swap chain out of date or
  suboptimal makes the swap chain again before the next acquire.
- **A second window** is a `Vk_Window` on the heap, exchanged whole by `surface_use`; the device lists them, so a recovery and a
  destroy release every swap chain before the device. A recovery keeps the surfaces (the instance's).
- **The device made early** (`preload_device`) makes, on its thread, the shaders and the first frame's two pipelines: a window's
  frame format is the frame image's, known before the window.
- **The CPU first-frame stage** is kept: its end makes the window, then gives the textures and heaps their GPU objects.
- **No latency object**: `wait_frame_slot` returns at once; the frame statistics come from the compositor's answers
  (`present_done_estimate`, `vk_present.odin`).

## Step 3 as built

`vk_profile.odin`, `vk_video.odin`, `vk_app.odin`, `vk_pipeline_cache.odin`, and the Vulkan side of `rest.odin`.

- **GPU times**: a timestamp query pool of `GPU_QUERY_FRAMES` slots, written in the frame's command buffer (`vkCmdWriteTimestamp2`):
  the submit's start, one after each step (a target's draws, a clear, a copy, a filter pass), the end. A slot is reset in the
  command buffer that writes it, and read `GPU_QUERY_FRAMES` timed submits later with `vkGetQueryPoolResults` without the wait
  flag: the CPU never waits, a slot not ready is read later. Supported when the queue family's `timestampValidBits` is not 0;
  ticks become milliseconds by `timestampPeriod`. The steps and the profile are `gpu_profile.odin`'s, shared with Direct3D 11.
- **Video planes**: the planes come from memory (I420, NV12, and P010 / I420_10 when the device samples 16-bit normalized
  formats), each an image of its own kept between pictures (made again when its size or format changes, the old one through the
  garbage list), written through the frame's ring, then `video.bento` (its SPIR-V beside the others) draws the picture into the
  target's level 0 in the open command buffer; the target's mips are drawn before it is next sampled. A decoder's texture
  (`gpu_texture`) is refused: no Direct3D 11 device to share it with.
- **Application shaders**: a program's Bento module `app`, linked with `app.bento`'s `ps_app` ahead of time by Shokado (`odin run
  tools/shaders -- app <name> <file.bento> <dir>` writes `<name>.spv`, `<name>.dxil` and `<name>.sha256`), given as
  `App_Shader_Desc.spirv`, refused when the SHA-256 of its sources differs; the vertex stage is the frame's `vs_main`. Set 0 is the
  frame's tables and the parameters' table (binding 10), allocated at most once per submit and reused across all app draws via
  dynamic offsets; set 1 the four textures (bindings 5 to 8), pushed; set 2 the samplers. One pipeline per target format and blend
  mode; destroyed app pipelines retire through `Vk_Garbage`.
- **The pipeline cache**: one `VkPipelineCache` per device, loaded from disk only off the UI thread: synchronously when created on
  the early-device worker, or asynchronously on a background thread and merged via `vkMergePipelineCaches` (when prewarm is idle)
  when created on the UI thread. The file is `<cache>/gui_toolkit/vulkan/<uuid>-<vendor>-<device>-
  <driver>-<shaders>.bin` in the user's cache folder (`XDG_CACHE_HOME`): the toolkit's pipelines are the same in every program,
  and a cache is what may be deleted. `<uuid>` is the driver's `pipelineCacheUUID`; `<shaders>` hashes the embedded SPIR-V. The
  driver checks the blob's header again; a file it refuses is ignored. Written when new pipelines were made since the last write:
  the blob is taken on the renderer's thread (retrying on `VK_INCOMPLETE`), the file written by a self-cleaning worker thread (a
  per-write unique temporary name, then renamed). Device teardown detaches background I/O without joining on the UI thread and skips
  saving when the device is lost. A test build keeps it in memory: tests write nothing in the person's folders.
  Measured on house-desktop (RTX 4070 SUPER, driver 595.71, showcase in a headless sway, three starts each): the device made
  early is ready (device, shaders, the first frame's and the depth pass's pipelines) 2.06 to 2.10 s after it is asked for with
  no cache at all (NVIDIA's own disk cache off), 0.29 to 0.31 s with ours (1.26 MB); the first GPU picture 2.60 to 2.64 s, then
  0.31 to 0.33 s. NVIDIA's disk cache, on by default, gives the same 0.29 s from the second start: ours is what a driver without
  one gets, and the first start after a driver update. lavapipe keeps nothing in it (a 32-byte header).
- **The device at rest**: `REST_SUPPORTED` is `CPU_FIRST` (Linux). `rest` waits for the device, releases every window's
  swap chain and surface (a hidden Wayland window's surface is gone already), the heaps, the read-backs, then the device; the
  instance stays (the process's: it holds no driver thread). The end of the rest is the end of the CPU stage on a device made
  early or made then, without a window when the renderer's own is hidden.
- **The window's depth pass**: a window draws with the depth pass once its pipelines are made, asked or not. The device made
  early makes them after the first frame's. A device with none (a recovery, a wake, a window opened with no device made early)
  gets them from a pre-warming thread (`vk_prewarm.odin`): `vk_frame_submit` starts it when a window wants the depth pass and
  its pipelines are missing; the thread makes them with copies of the device's objects (`vk_pipeline_make`), and a later frame
  takes them. A frame never waits for it; a device that refuses them is not asked again (`prewarm_failed`).

## Step 5 for Linux as built

Vulkan is Linux's only renderer, and wgpu-native is gone from every system.

- **Removed**: the `wgpu_*.odin` backend and `damage_wgpu.odin`, `USE_WGPU` and every branch on it, `TOOLKIT_WGPU_BACKEND`,
  `TOOLKIT_WGPU_TRACE`, `TOOLKIT_WGPU_DX12_COMPILER`, the GL fallback and its Xlib connection (`linux_lib.odin`), `tk fetch_wgpu`
  and DXC's download, wgpu-native in the flake's Odin, the WebGPU CI jobs (eleven groups on Windows' WARP), `run_tests`'s
  `-backend`, `-group` and shards, `tests/gl_fallback`, wgpu-native's licence in THIRD-PARTY-NOTICES, `docs/webgpu.md`.
  `toolbox.odin_check` needs no Odin root of its own for another system's check: no package needs another system's library.
- **naga runs when the toolkit is built only** (`tools/shaders`), for Direct3D 11's HLSL then DXBC: Vulkan's SPIR-V is Shokado's
  ([shaders.md](shaders.md)). No program compiles a shader. `shaders.yml` stays: Direct3D 11's DXBC needs D3DCompile, which only Windows has.
- **The software device is named for what it is**: `init_offscreen(software = true)`, `preload_device(software = true)`,
  `Renderer.software` (WARP on Direct3D 11, lavapipe on Vulkan), where the option was named for WARP.
- **Tests**: every Linux test runs on Vulkan under the validation layer, on lavapipe (`TOOLKIT_TEST_LAVAPIPE`); the offscreen pixel
  packages (including `retained`) and `lifecycle_faults` run on Linux too (`Step.offscreen`). Worker threads (`preload_device`,
  `vk_prewarm`) transfer their validation messages back to the caller thread so validation errors there fail tests too.
  `tk desktop_tests` runs the windows of every Linux backend on Vulkan. `tests/no_graphics` checks the sentence of a machine without
  Vulkan and a window drawn by lavapipe.
- **macOS** has no renderer that draws: it compiles the Vulkan backend (`-target:darwin_arm64` checks), with no Metal surface.
  A window there needs MoltenVK (ROADMAP).
- **Windows** draws with the Vulkan backend too (`-define:TOOLKIT_RENDER=vulkan`): below.

## Windows' Vulkan as built

Vulkan is Windows' fallback where Direct3D 12 lacks what the shaders need (Shader Model 6.9, which the DXIL of the next shaders
requires). The Direct3D 12 work defines the procedure that picks the backend when a program starts; the Vulkan side is ready for it.

- **The surface** (`vk_surface_windows.odin`): `VK_KHR_win32_surface` from the HWND and the module of `Surface_Handles`; the instance
  asks for the extension where the loader offers it (`vk_process.win32`). The rest of the window path is Linux's: the frame image of
  the window's own, kept across frames and never released by a shrink (`vk_frame_allocation`), drawn into the swap chain's image; a
  swap chain made again at a new size, a new present mode or when it is out of date. Present modes: FIFO for vsync, MAILBOX or
  IMMEDIATE when a frame does not wait (Wayland's mailbox paced by the compositor is Wayland's alone).
- **A Vulkan build's windows keep their GDI surface** (`platform.GDI_PRESENTS`): a window opened `transparent` has no redirection
  surface on Direct3D, which presents through DirectComposition; Vulkan presents into the window's own surface, and lavapipe's
  WSI draws there with GDI. Its windows are opaque: a translucent theme draws its page opaque. `GDI_PRESENTS` follows
  `TOOLKIT_RENDER` when the program is compiled; when the backend is chosen at start, the choice must come before the first window
  opens, and the platform reads it there.
- **The choice at start**: `render.vulkan_can_draw(software)` opens the loader and the process's instance, and says whether a device
  has what the renderer needs, without making one.
- **Swapchain maintenance 1 of one kind**: the device's `VK_KHR_swapchain_maintenance1` needs the instance's
  `VK_KHR_surface_maintenance1`, the EXT one the EXT one. A loader older than the KHR extensions (LunarG's 1.4.309) offers the EXT
  ones alone; the validation layer said so on Windows, where the device had taken the KHR one.
- **A push set's sampler is pushed, never immutable** (the mips', the filters', the video's): Mesa 26.2's lavapipe on Windows
  sampled nothing through an immutable sampler of a push descriptor set, so every mip level and every filter run on a reduced
  image came out empty (`tests/planes`, `tests/effects`). Linux's 26.1 did not show it; the rule holds for both.
- **A software device's fence is waited for 120 s before the device is taken as lost** (a GPU's: 10 s): lavapipe is the CPU,
  and with three test processes on four cores a frame passed 10 s. A copy whose fence was not seen keeps its buffer until the
  device's garbage goes (`vk_read_target_raw`): the validation layer saw it destroyed under a running command.
- **Not done**: no latency object and no compositor timing on Windows' Vulkan (`wait_frame_slot` returns at once; the frame
  statistics stay off until DWM's timing fills them); no translucent window (DirectComposition over Vulkan needs an interop that
  Vulkan's WSI does not offer).
- **Tested on the Windows machine without a GPU**: Mesa's lavapipe for Windows (pal1000/mesa-dist-win 26.2.6, MSVC build) and LunarG's
  Vulkan loader 1.4.309, in one folder, the driver and Khronos' validation layer registered under `HKLM\SOFTWARE\Khronos\Vulkan` (an
  elevated process's loader ignores `VK_DRIVER_FILES` and `VK_LAYER_PATH`). `odin run tools/run_tests -- -define:TOOLKIT_RENDER=vulkan`
  runs the Windows list on it, under validation.

## Refused

- **SDL's GPU API.** It would take the same SPIR-V and DXIL, but it wants an `SDL_Window` over our own windows, and it
  is another layer we would debug through.
- **Keeping wgpu with SPIR-V passthrough.** Experimental, and the pipeline cache and incremental present still missing.
