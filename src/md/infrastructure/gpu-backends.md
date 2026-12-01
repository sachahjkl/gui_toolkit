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
3. **The rest of the backend's surface**: video planes, application shaders, GPU times, the pipeline cache.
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

## Refused

- **SDL's GPU API.** It would take the same SPIR-V and DXIL, but it wants an `SDL_Window` over our own windows, and it
  is another layer we would debug through.
- **Keeping wgpu with SPIR-V passthrough.** Experimental, and the pipeline cache and incremental present still missing.
