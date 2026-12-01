# The WebGPU render backend

On Linux it is the only backend. On Windows it is an option and Direct3D 11 is the default.

`render` has two backends behind one interface, chosen when the program is compiled:

```
odin build examples/fidget -collection:gt=src -define:TOOLKIT_RENDER=d3d11   # Direct3D 11, the default
odin build examples/fidget -collection:gt=src -define:TOOLKIT_RENDER=wgpu    # WebGPU (wgpu-native): Direct3D 12 on Windows, Vulkan on Linux (OpenGL without a Vulkan driver)
```

The procedures of the interface (`render.init`, `frame_begin`, `frame_submit`, `frame_end`, textures, targets, retained heaps,
`read_pixels`, ...) are the same; `src/render/api.odin` lists the ones whose work depends on the backend and calls its `d3d_*` or `wgpu_*`
implementation (`when`, resolved at compile time: only the chosen backend is in the program). `render.backend_name()` tells which.

## What it is

| file | |
|---|---|
| `src/render/wgpu_core.odin` | device (on a thread of its own, with the shaders and a window's first two pipelines when it is made early), surface, the other pipelines (made on a pre-warming thread), textures, targets, retained heaps, device loss |
| `src/render/wgpu_frame.odin` | `frame_submit`: one render pass per run of draw calls into a target, copies for snapshots, filter passes, readback |
| `src/render/wgpu_present.odin` | present modes, the frame latency object and the frame statistics (rebuilt from the compositor's timing) |
| `src/render/wgpu_profile.odin` | `gpu_ms` and `gpu_profile`, from timestamp queries between passes |
| `src/render/wgpu_dcomp.odin` | translucent windows: a DirectComposition visual fed through `SurfaceSourceSwapChainPanel` |
| `src/render/rect.wgsl`, `filter.wgsl`, `slug.wgsl`, `mip.wgsl` | the shaders, written once (see "One source for the shaders"); `mip.wgsl` is mip chain generation, which WebGPU lacks (Direct3D 11 has `GenerateMips`) |

The pixel tests run on both backends with the same expectations: `odin run tools/run_tests [-- -backend:wgpu]` (the wgpu ones one
test at a time: WARP's D3D12 crashes now and then when several devices work at once). Run `tools/tk fetch_wgpu` first: with DXC
next to the test programs a package takes a third of the time it takes with FXC. The CI splits the packages in eleven groups of under
4 minutes on WARP, one per job (`-group:ci1` .. `ci11`, each step's `wgpu` in `tools/run_tests`). A package longer than that
lists its groups in `shards`: its tests are dealt by name to one step per group (`scenarios_1`, `scenarios_2`), so a new test
lands in a shard with no change. A pull request runs `-group:sample`; `-define:TOOLKIT_WGPU_DX12_COMPILER=fxc` runs a package
with FXC.
`tools\render_probe` draws a few primitives on the offscreen renderer and writes a PPM; `tools/tk ppm_diff a.ppm b.ppm` compares two.

## One source for the shaders

Every shader is written once, in WGSL (`render/*.wgsl`). WebGPU compiles it as it is. Direct3D 11 embeds the HLSL that **naga** (the translator wgpu uses) writes from it, compiled ahead of time to DXBC as before (no shader compiles at start-up under D3D11):

```
render/*.wgsl --tools/wgsl2hlsl (naga 29.0.4)--> src/render/shaders/*.hlsl --D3DCompile--> src/render/shaders/*.dxbc (embedded)
```

* `odin run tools/shaders` does both steps (`-- -check` only compares). It builds the translator first (`tools/tk build_naga`: a small Rust program, `tools\wgsl2hlsl`; naga is pinned exactly in `Cargo.toml`, `Cargo.lock` carries the SHA-256 of every crate and `tools/tk` pins `Cargo.lock` itself, builds with `--locked`; needs `cargo`).
* The first line of each generated HLSL names the SHA-256 of the WGSL it came from: `tests/shaders` fails when a `.wgsl` file was edited and `tools/shaders` was not run, and when a blob is not what the embedded HLSL compiles to. CI also runs `tools/shaders -- -check` (naga writes the HLSL again and it must be identical).
* A module is the WGSL files concatenated: `rect`, `filter`, and `slug` (= `rect.wgsl` + `slug.wgsl`, the text shaders reuse rect's transforms, clips and text correction). `src/render/shaders.odin` lists the modules and the Direct3D 11 slot of every resource (`RECT_BINDINGS`...: group.binding = register), which is what naga is told and what the backend binds.
* What the translation needed on the D3D11 side: the instance layout uses naga's `LOC0..LOC8` semantics, the tables (transforms, clips, points, gradients, retained heaps) are raw buffers read as `ByteAddressBuffer`, filter passes use a plain clamp sampler (the shader adds the transparent border), and naga's sampler heaps (Direct3D 12) become plain `SamplerState`s (a few lines of text processing in the translator).
* Cost: none at run time (same DXBC pipeline); the naga HLSL is a little bigger (pixel shader 110 KB, was 100 KB) and measures the same on the GPU (see the CHANGELOG).
* The Vulkan backend embeds SPIR-V from the same translator (`wgsl2hlsl --spirv`): `tools/shaders` writes `src/render/shaders/*.spv` and, beside each, `<file>.sha256` (the SHA-256 of its WGSL, which `tests/shaders` compares), on every system; off Windows it writes only these. A WGSL group is a descriptor set, a binding its binding; reads past a table give zeros, as under wgpu.

## Dependencies

`tools/tk fetch_wgpu` checks (or downloads) the pinned wgpu-native 29.0.1.1 that `vendor:wgpu` links (SHA-256) and puts
`wgpu_native.dll` and DXC 1.9.2609 (`dxcompiler.dll`, `dxil.dll`, SHA-256) in a directory. By default `vendor:wgpu` links the static
library; a program that already links another Rust static library must use `-define:WGPU_SHARED=true` (and ship `wgpu_native.dll`).

DXC next to the program (found by itself) is what makes Direct3D 12 start in a reasonable time: FXC, the fallback, needs 2.8 s
to compile the main shader, DXC 0.3 s. `-define:TOOLKIT_WGPU_DX12_COMPILER=fxc|dxc|auto`. Vulkan: `-define:TOOLKIT_WGPU_BACKEND=vulkan`.

## Environment

`TOOLKIT_WGPU_BACKEND=gl` (Linux): wgpu's GL backend (OpenGL over EGL) instead of Vulkan, read once per process. Without
it, GL is used only when Vulkan gives no adapter ([rendering.md](rendering.md)). The define of the same name chooses the
compiled backend; this variable chooses GL at run time.

`TOOLKIT_RENDER_TRACE=1`: the time of the first present, the surface calls, the CPU time per phase of a frame (once per second).
A program's own steps join that list: `render.trace_start(what)` at a trigger (a shortcut), `render.trace_mark(what)` at each
step of the interface's thread (its time and the time since the trigger), `render.trace_note(what)` from another thread (the
time since the trigger); `render.trace_on()` says whether the switch is on. A latency is then read where it is spent.

## Differences to know about

* No `SetSourceSize` in wgpu: a resize configures the surface again (2 to 3 ms), the resize slack is not used.
* On Windows, frame statistics (`take_displayed`, `vblank_grid`) are estimated from `DwmGetCompositionTimingInfo`: a frame is "shown" at the first
  vblank after its present; a frame the GPU finished late is not seen. The frame latency object (`wait_frame_slot`) is a waitable
  timer armed on that vblank. On Linux the display server's answers (Wayland's `wp_presentation`, X11's Present) give
  the vblanks, the period and the pictures shown (`platform.vblank_timing`: [platform.md](platform.md));
  `take_displayed` still estimates each frame's vblank from them at its present. Linux has no frame latency object
  ([rendering.md](rendering.md)).
* No border address mode: the transparent border of reduced filter results is applied in the shader.
* The detailed GPU profile (every draw call) is not available; the per-step one is.
* Sync intervals above 1 (`set_sync_interval`) are not available (Fifo presents every refresh).
* `video_convert` takes pictures in memory only (I420, NV12; P010 and 10-bit I420 when the adapter has `TextureFormat16bitNorm`): a
  decoder's Direct3D 11 texture (`Video_Picture.gpu_texture`) is refused, wgpu-native cannot import it.
* Frame capture (`capture_request` / `capture_poll`) works on both backends: the frame target (surface or offscreen) is
  copied into a mappable buffer before the present, mapped without waiting, and read back as straight RGBA8 with sRGB values
  and alpha forced to 255 (a window is opaque), the same picture the Direct3D 11 path gives. It costs nothing until a capture
  is asked for. A frame the surface gave no texture for (a hidden window) has nothing to copy: its capture says `Failed`. Offscreen readbacks (`draw.offscreen_end` + `readback_poll`) also work on both.
* Not implemented, and they say so (`false`, 0 or an empty result): the GPU canvas engine (`canvas_*`, docs/canvas.md),
  `set_fixed_surface` and `set_max_frame_latency`; `surface_init` ignores `fixed_size`. Use the Direct3D 11 backend for those.

Measurements: `CHANGELOG.md`.

## Partial redraw (damage regions)

When only a small part of the window changed since the last frame (a blinking caret, a hovered control, a progress bar,
a video, a local CSS animation), the renderer can rasterize only the changed rectangles instead of the whole
window. The application marks the changed boxes between `frame_begin` and `frame_submit` (`src/render/damage.odin`):

```
render.set_partial_redraw(r, true)         // or draw.set_partial_redraw(c, true)
...
render.frame_begin(r, clear)
render.damage_begin(r)                      // open a region (once; nothing marked = draw nothing)
render.damage_add(r, {x0, y0, x1, y1})      // each changed rectangle, screen pixels, as many as needed
render.damage_scroll(r, rect, dx, dy)       // a scrolled view: redraws where the content was and where it is
... draw ...
render.frame_submit(r, frame)
render.frame_end(r)
```

The region is the union of the rectangles, with near ones merged so the list stays bounded (`MAX_DAMAGE_RECTS`); they
never overlap. The renderer draws every frame-target batch once per rectangle it touches (a batch that touches none is
skipped) and clears only the region; layers and filter passes run whole (they are intermediate images composed back
into the frame). A frame that opens a region and marks nothing presents nothing (`wait_for_frame` and `wait_frame_slot` then do
not wait again: the frame keeps its slot). Not calling `damage_begin` means the whole frame is
damaged, exactly as before: the default is lossless.

Three frames with a region are drawn whole all the same: the first one, one after a frame without a region (or with nothing
submitted, or a new size) since the kept target is behind then, and one that copies its own target while it is drawn (a
backdrop, a blend mode into the frame): the pixels it would read outside the region are the last frame's finished ones.
`damage_stats` says `active` false for those.

Correctness is checked by `render.damage.verify` (`set_damage_verify`, or the environment variable
`TOOLKIT_DAMAGE_VERIFY=1`): every partial frame is also rendered in full, on the side with all its steps, and compared; the
first differing pixel and the rectangle it lies in are printed, and `damage_verify_differences(r)` counts the frames. For
development only (it costs a full extra frame and read-backs).

`-define:TOOLKIT_DAMAGE_CHECK=true` proves it on a program that marks nothing (`examples/whatsnew` through `tests/examples`, the pixel
tests): each frame is drawn whole on the side, the tiles that differ from the last frame become its region, and the partial
frame must come out the same to the byte. `render.destroy` prints the counts and ends the program with exit code 1 on a
difference.

What shapes every pixel besides the instances damages the whole frame by itself: a frame with a region whose size, clear
colour, blend space, text rendering, corner smoothing, filter settings, transparency, subpixel text or device differ from the
last frame with a region is a whole region (`damage_environment`). A second source of damage checks `damage_building(r)`
and adds to the region open instead of beginning another one. `texture_version(r, t)` changes at each creation, upload,
canvas drawing or video frame of a texture: automatic damage (docs/draw.md "Automatic damage") compares it.

Counters for diagnostics: `damage_stats(r)` returns the rectangles added and kept, the pixels the
region covers and the pixels of the whole frame, and whether a region is in effect.

### How each backend presents a partial frame

* **Direct3D 11 / DXGI** (`src/render/damage_d3d.odin`, `src/render/present.odin`): the swap chain uses `FLIP_SEQUENTIAL`
  and presents through `IDXGISwapChain1::Present1`. A frame with a region composes into a **target kept across frames**.
  Once a full frame has been presented (after creation, `ResizeBuffers` or `SetSourceSize`), a partial non-tearing frame
  copies only its dirty rectangles into back buffer 0 and passes them in `DXGI_PRESENT_PARAMETERS.pDirtyRects`; DXGI
  preserves the rest of the frame across buffers and passes the dirty region to DWM. A frame with no damage skips
  `Present1` and the back-buffer copy. `render.present_damage_last(r)` reports the damage handed to (or skipped by) the
  last `frame_end`.
* **WebGPU / wgpu-native**: the pinned version (29.0.1.1) exposes only `SurfacePresent`, **not** `VK_KHR_incremental_present`
  (`VkPresentRegionsKHR`) or `eglSwapBuffersWithDamageKHR`. On Wayland, Mesa's Vulkan WSI emits
  `wl_surface.damage_buffer(0, 0, INT32_MAX, INT32_MAX)` before `wl_surface.commit`, which unions over any damage request
  sent beforehand; on X11, Vulkan WSI presents the whole pixmap. So the renderer composes every frame with a region into a
  **persistent render target** kept across frames (`src/render/damage_wgpu.odin`): a whole frame clears it and draws
  everything; a partial frame loads it (`LoadOp::Load`, keeping the content) and draws only the scissored rectangles. The
  whole target is then drawn to the surface texture (a surface takes no `CopyDst`: `ps_copy` of `mip.wgsl`) and
  presented in full (or skipped when damage is empty). **The rasterization is partial; the present is full** until
  wgpu-native exposes incremental present.
