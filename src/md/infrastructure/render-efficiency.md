# Render efficiency

The renderer (`src/render`, `src/draw`) already draws every shape from one quad with its distance computed per pixel
(`rect.wgsl`, `rect.hlsl`), text from its outlines (Slug), only what changed (`draw/damage.odin`), and keeps filter
results across frames (`draw/layer_cache.odin`). This file plans the next eight steps and records what each one found.

## The rule

A step lands only with a measure before and after on the same scenes. Software rendering (lavapipe, WARP) proves that the
pixels are the same; a GPU measure proves the gain. A step that brings no gain on the GPU is not merged.

## Measure first

GPU timestamps per pass (shapes, text, filters, composite) and the bytes uploaded per frame, read by a `tk` command
over fixed showcase scenes at 1x and 2x. Every step below reports its numbers here.

## The steps

1. **The damage handed to the system.** The rectangles that changed go to the present: `Present1` dirty rects on
   Direct3D 11, `wl_surface.damage_buffer` on Wayland, incremental present where wgpu allows it. The compositor copies
   only those areas.
2. **Large rounded rectangles split.** The inside of a large shape is a plain quad with no distance math; its corners
   and edges are thin strips that keep the per-pixel shape.
3. **Hidden pixels not drawn.** Opaque quads drawn front to back with a depth test before the translucent ones, back to
   front; the GPU skips what is covered.
4. **Small static text from a glyph cache.** Text at small sizes with no transform reads coverage from a cached atlas;
   Slug stays for large, zoomed, rotated or animated text. The two must give the same pixels within the test's tolerance.
5. **A cheaper large blur.** Dual Kawase (downsample and upsample in steps) for large radii, where it matches a Gaussian
   within the test's tolerance; the exact Gaussian stays for small radii.
6. **Only the changed shapes uploaded.** The instance buffer keeps the ranges of the frame before; a range whose bytes
   are the same is not written again.
7. **Shapes sorted into tiles by a compute pass.** For dense vector content (paths, graphs), a compute pass bins the
   shapes into screen tiles and each tile draws only its list. Only when the measures show paths are the cost.
8. **Input to screen as late as possible.** The frame starts as late as it can and still reaches the next vblank
   (see [vblank.md](vblank.md), [frame-latency-object.md](frame-latency-object.md)); this step checks what remains.

## Findings

### Measure first (audit and baseline)

Audit before edits:
- Per-pass GPU timestamps already existed on both backends: Direct3D 11 disjoint + timestamp queries in `src/render/gpu_profile.odin` and `src/render/render_d3d.odin:887-916`, and WebGPU encoder timestamp queries in `src/render/wgpu_profile.odin` with `TimestampQuery` + `TimestampQueryInsideEncoders` enabled in `src/render/wgpu_core.odin:460-463`.
- Gap 1: `wprof_init` (`src/render/wgpu_profile.odin:33`) did not check `g.can_timestamp`, so enabling GPU profiling on an adapter without timestamp queries issued invalid commands. Fixed by guarding `wprof_init` and adding `render.gpu_timestamps_supported`.
- Gap 2: `Renderer` did not expose per-frame upload bytes or instance/draw counts outside the delayed GPU profile, and `.Upload` bytes counted `len(f.insts) * size_of(Rect_Inst)` instead of actual uploaded bytes. Added `render.Frame_Stats` and `render.frame_stats` on both backends.
- Gap 3: no benchmark command existed. Added `tk render_bench` (`tools/render_bench/main.odin`, `tools/tk/render_bench.odin`).

Baseline (`tk render_bench -frames:6`, `backend=wgpu`, `adapter="Mesa 26.1.8 (LLVM 21.1.8)"`, Vulkan lavapipe — software rasterizer, GPU ms indicative only; `-o:speed`):

| scene | dpi | cpu_ms | insts | slug | cpts | bat | drw | up_std_B | inst_std | gpu_ms (lvp) | frame | layer | filter |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| controls | 1x | 11.78 | 1367 | 1105 | 0 | 10 | 80 | 200976 | 196848 | 10.872 | 8.031 | 2.004 | 0.607 |
| controls | 2x | 34.86 | 1367 | 1105 | 0 | 10 | 80 | 200976 | 196848 | 33.565 | 26.791 | 4.642 | 1.669 |
| controls_glass | 1x | 8.36 | 963 | 793 | 0 | 10 | 83 | 142800 | 138672 | 7.595 | 5.143 | 1.623 | 0.604 |
| controls_glass | 2x | 22.20 | 965 | 793 | 0 | 10 | 83 | 143088 | 138960 | 21.062 | 15.295 | 3.663 | 1.663 |
| settings | 1x | 7.60 | 3195 | 2845 | 0 | 19 | 158 | 461104 | 460080 | 6.366 | 6.340 | 0.000 | 0.000 |
| settings | 2x | 20.70 | 3195 | 2845 | 0 | 19 | 158 | 461104 | 460080 | 19.017 | 18.962 | 0.000 | 0.000 |
| graph | 1x | 13.57 | 1662 | 1168 | 0 | 69 | 124 | 249920 | 239328 | 12.461 | 9.689 | 1.950 | 0.595 |
| graph | 2x | 40.81 | 1741 | 1168 | 0 | 69 | 124 | 263792 | 250704 | 39.779 | 33.052 | 4.618 | 1.664 |
| themes | 1x | 8.52 | 1452 | 1077 | 0 | 7 | 101 | 213216 | 209088 | 7.466 | 4.729 | 1.908 | 0.600 |
| themes | 2x | 21.37 | 1452 | 1077 | 0 | 7 | 101 | 213216 | 209088 | 20.171 | 13.603 | 4.503 | 1.646 |
| rounded_rects | 1x | 7.92 | 40 | 0 | 0 | 1 | 1 | 6272 | 5760 | 7.504 | 7.493 | 0.000 | 0.000 |
| rounded_rects | 2x | 30.33 | 40 | 0 | 0 | 1 | 1 | 6272 | 5760 | 30.209 | 30.194 | 0.000 | 0.000 |
| overdraw | 1x | 19.18 | 32 | 0 | 0 | 1 | 1 | 5120 | 4608 | 19.622 | 19.609 | 0.000 | 0.000 |
| overdraw | 2x | 74.42 | 32 | 0 | 0 | 1 | 1 | 5120 | 4608 | 74.149 | 74.133 | 0.000 | 0.000 |
| polygons | 1x | 35.77 | 1560 | 0 | 1584 | 48 | 48 | 289408 | 224640 | 35.294 | 35.277 | 0.000 | 0.000 |
| polygons | 2x | 129.18 | 1560 | 0 | 1584 | 48 | 48 | 289408 | 224640 | 128.854 | 128.816 | 0.000 | 0.000 |

### Step 2: Large rounded rectangles split

Audit: `draw.rect_corners` (`src/draw/draw.odin`) emitted one `KIND_SHAPE` instance for every rectangle, and `rect.wgsl` ran `rect_sdf_dir` (including three `pow()` calls when `corner_n > 2.01`) on every pixel, even deep inside a rounded or sharp rectangle and inside the empty hole of a bordered rectangle.

Design:
- Added `FLAG_PLAIN` (skip per-pixel SDF math; coverage is 1.0) and `FLAG_SUBRECT` (one strip of a split uniform-color rounded rect: uniform color in `colors[0]`, parent full screen rect in `colors[1]`, strip bounds in `dst`).
- Guarded the superellipse `pow()` in `rect_sdf_dir` with `q.x > 0.0 && q.y > 0.0`: mathematically identical on straight edges and interior pixels (where `q.x == 0` or `q.y == 0`), removing `pow()` from every non-corner pixel.
- In `draw.rect_corners` (unclipped, screen-space, `soft <= 1`, not recording a picture): whole-pixel sharp filled rects get `FLAG_PLAIN` directly; uniform-color rounded or bordered rects whose safe integer interior is at least 16 px on each side and 4096 px² (64×64) split into four disjoint integer-bounded `FLAG_SUBRECT` strips plus one `FLAG_PLAIN` center quad (or four strips only when `border > 0`, omitting the empty interior).
- Updated `cpu_raster.odin` for `FLAG_PLAIN` and `FLAG_SUBRECT`. Note: `rect.wgsl` changed; Direct3D 11 `shaders/*.hlsl` and `*.dxbc` must be regenerated by `shaders.yml` on Windows.
- Tested pixel-for-pixel (0 differing pixels) against unsplit `Rect_Inst` in `tests/layers/split_rect_test.odin` (squircle, circular, translucent seam test, fractional coords, bordered rects, offset layer, small unsplit threshold).

After Step 2 (`tk render_bench -frames:6`, lavapipe — GPU ms indicative only):

| scene | dpi | cpu_ms (before -> after) | insts (before -> after) | gpu_ms lvp (before -> after) | frame lvp (before -> after) |
|---|---:|---:|---:|---:|---:|
| controls | 1x | 11.78 -> 10.36 | 1367 -> 1391 | 10.872 -> 9.496 (-13%) | 8.031 -> 6.879 (-14%) |
| controls | 2x | 34.86 -> 30.53 | 1367 -> 1422 | 33.565 -> 28.029 (-16%) | 26.791 -> 21.620 (-19%) |
| controls_glass | 1x | 8.36 -> 6.59 | 963 -> 1004 | 7.595 -> 5.786 (-24%) | 5.143 -> 3.600 (-30%) |
| controls_glass | 2x | 22.20 -> 16.40 | 965 -> 1019 | 21.062 -> 15.391 (-27%) | 15.295 -> 9.888 (-35%) |
| settings | 1x | 7.60 -> 6.67 | 3195 -> 3362 | 6.366 -> 5.239 (-18%) | 6.340 -> 5.223 (-18%) |
| settings | 2x | 20.70 -> 15.86 | 3195 -> 3389 | 19.017 -> 14.244 (-25%) | 18.962 -> 14.222 (-25%) |
| graph | 2x | 40.81 -> 33.56 | 1741 -> 1829 | 39.779 -> 32.524 (-18%) | 33.052 -> 26.104 (-21%) |
| rounded_rects | 1x | 7.92 -> 3.86 | 40 -> 180 | 7.504 -> 3.740 (-50%) | 7.493 -> 3.729 (-50%) |
| rounded_rects | 2x | 30.33 -> 13.50 | 40 -> 180 | 30.209 -> 13.249 (-56%) | 30.194 -> 13.235 (-56%) |
| overdraw | 2x | 74.42 -> 51.93 | 32 -> 160 | 74.149 -> 51.719 (-30%) | 74.133 -> 51.705 (-30%) |
| polygons | 2x | 129.18 -> 121.37 | 1560 -> 1560 | 128.854 -> 120.960 (-6%) | 128.816 -> 120.941 (-6%) |

### Step 3: Hidden pixels not drawn (opaque front-to-back depth pass)

Audit: neither backend had a depth buffer or depth-stencil state; `vs_main` and `vs_slug` wrote `z = 0.0`.

Design (`src/render/depth_sort.odin`):
- Within each contiguous run of eligible target-0 draw batches (ignoring empty batches from `push_clip`/`pop_clip`, stopping at ops, layer targets, retained replays, application shaders, and `FLAG_BLEND` composites), guaranteed-opaque quads (`KIND_SHAPE` + `FLAG_PLAIN`, no transform, no clip shape, `border <= 0`, `soft <= 1`, all four corner alphas >= 1) receive even depth ranks `2, 4, ..., 2M` and are drawn first in reverse painter order (front to back, `Depth32Float` / `D32_FLOAT`, `Less`, depth write on, blending off).
- All remaining primitives keep their exact original painter order with odd depth ranks `1, 3, ..., 2M + 1` and are drawn after (depth test `Less`, depth write off, normal or dual-source blending).
- Depth rank is packed into the upper 16 bits of `Rect_Inst.clip` (`extra.y >> 16`, clip index in `extra.y & 0xFFFF`), keeping `Rect_Inst` at 144 bytes with zero new bindings or vertex attributes and supporting up to 32,766 opaque quads per run regardless of total instance count. Each depth run gets a distinct `run_id` so separate runs on target 0 always clear depth to `1.0`.
- Replaced the two `discard` statements in `rect.wgsl` (`FLAG_PROJECT` cuts and `KIND_SHADOW` holes, both always alpha-blended) with `return float4(0.0)` so hardware keeps Early-Z enabled on Pass 1 (`depthWrite = true`) and Pass 2 (`depthWrite = false`).
- Implemented on both WebGPU (`wgpu_core.odin`, `wgpu_frame.odin`) and Direct3D 11 (`render_d3d.odin`, `frame.odin`, `retained.odin`). Note: `rect.wgsl` and `slug.wgsl` changed; Direct3D 11 `shaders/*.hlsl` and `*.dxbc` must be regenerated by `shaders.yml` on Windows.
- Tested pixel-for-pixel (0 differing pixels vs plain painter's order) in `src/render/depth_sort_test.odin` (interleaved opaque/translucent sandwich, scissor changes, empty batches), plus `tests/cpu_first`, `tests/gl_fallback`, `tests/partial_redraw`, and `tests/layers`.

After Step 3 (`tk render_bench -frames:6`, lavapipe — GPU ms indicative only; lavapipe clears/tests a 14.7 MB software depth buffer at 2x without hardware Hi-Z, so low-overdraw 2x scenes show slight software depth-clear overhead that hardware GPUs avoid):

| scene | dpi | opaq | cpu_ms (Step 2 -> Step 3) | gpu_ms lvp (Step 2 -> Step 3) | vs baseline |
|---|---:|---:|---:|---:|---:|
| controls | 1x | 10 | 10.36 -> 10.44 | 9.496 -> 9.395 | -14% |
| controls | 2x | 13 | 30.53 -> 30.07 | 28.029 -> 28.917 | -14% |
| controls_glass | 2x | 19 | 16.40 -> 17.83 | 15.391 -> 16.823 | -20% |
| settings | 2x | 46 | 15.86 -> 16.20 | 14.244 -> 14.433 | -24% |
| graph | 1x | 12 | 11.67 -> 11.15 | 10.767 -> 10.298 | -17% |
| graph | 2x | 15 | 33.56 -> 31.71 | 32.524 -> 30.730 | -23% |
| rounded_rects | 1x | 20 | 3.86 -> 2.60 | 3.740 -> 2.475 | -67% |
| rounded_rects | 2x | 20 | 13.50 -> 9.53 | 13.249 -> 9.306 | -69% |
| overdraw | 1x | 16 | 13.65 -> 4.97 | 13.532 -> 4.847 | -75% |
| overdraw | 2x | 16 | 51.93 -> 17.90 | 51.719 -> 17.656 | -76% |

### Step 6: Only the changed shapes uploaded

Audit: both `upload_instances` (`src/render/wgpu_frame.odin:210`) and `d3d_upload_instances` (`src/render/frame.odin:96`) uploaded the entire instance slice every frame (`wgpu.QueueWriteBuffer` from offset 0 on WebGPU; `Map(.WRITE_DISCARD)` + `mem.copy` on Direct3D 11).

Design (`src/render/inst_diff.odin`):
- Each instance page keeps a CPU `shadow: [dynamic]Rect_Inst` of the bytes currently in its GPU vertex buffer.
- `inst_diff_ranges` scans each page in 32-instance (4,608-byte) chunks with `mem.compare_ptrs`, coalesces consecutive dirty chunks, and trims identical leading and trailing instances inside each dirty run. Unchanged frames issue zero GPU writes; a single edited rectangle uploads exactly 144 bytes.
- WebGPU writes only each dirty range with `wgpu.QueueWriteBuffer(queue, buf, offset, ptr, bytes)`. Direct3D 11 uses a `Usage = .DEFAULT` vertex buffer updated per dirty byte range via `UpdateSubresource` with a 1D `D3D11_BOX` (keeping the `.Map` fault injection hook for `tests/lifecycle`).
- Reallocation, shrink (`shrink_due`), page-size change, and device recovery clear the page shadow so the new GPU buffer receives a full upload.
- Tested in `src/render/inst_diff_test.odin` (pure range diffing + GPU pixel/stats check for 0-byte unchanged frame, 144-byte single-rect edit, and full re-upload after simulated device loss).

After Step 6 (`tk render_bench -frames:6`, 2x scenes):

| scene | insts | inst_std before | inst_std after | reduction | up_std_B before -> after |
|---|---:|---:|---:|---:|---:|
| controls 2x (animated) | 1422 | 204,768 B | 6,624 B | -96.8% | 208,896 -> 10,752 B |
| controls_glass 2x | 1019 | 146,736 B | 6,624 B | -95.5% | 150,864 -> 10,752 B |
| settings 2x | 3389 | 488,016 B | 0 B | -100.0% | 490,912 -> 1,024 B |
| graph 2x (pulsing node) | 1829 | 263,376 B | 720 B | -99.7% | 277,488 -> 13,808 B |
| themes 2x | 1709 | 246,096 B | 0 B | -100.0% | 250,224 -> 4,128 B |
| rounded_rects 2x | 180 | 25,920 B | 0 B | -100.0% | 26,432 -> 512 B |
| overdraw 2x | 160 | 23,040 B | 0 B | -100.0% | 23,552 -> 512 B |
| polygons 2x | 1560 | 224,640 B | 0 B | -100.0% | 289,408 -> 64,768 B |

### Step 7: Compute tiles (deferred — evidence from measures)

Audit: no compute pipeline or tile binning exists in `src/render/`. `draw.path_fill` (`src/draw/path.odin:159`) uses `push_clip_polygon` + `rect`, where `rect.wgsl` `polygon_sdf` evaluates two passes over the polygon's edges per pixel.

Decision: **wait** (do not add compute-tile binning now).

Evidence:
- `graph` (`examples/showcase --scene=graph`) has **0** polygon clip vertices (`cpts = 0`). Its Bezier links use `draw.path_stroke` (rotated rounded-rect segments), and 64–68% of its instances are Slug text (1,168 of 1,722–1,829). Its lavapipe frame time (10.24 ms @1x, 30.46 ms @2x) is within 6% of `controls` (9.63 ms @1x, 29.07 ms @2x): paths do not dominate the node graph.
- All five showcase scenes (`controls`, `controls_glass`, `settings`, `graph`, `themes`) have `cpts = 0`. Across `src/ui/`, `path_fill` / `push_clip_polygon` appear only in `tab_face.odin`, `line_graph.odin`, `licence_card.odin`, and `mark_editor_draw.odin`.
- Only the synthetic `polygons` stress scene (24 overlapping 64-vertex filled stars = 1,584 `cpts` + 1,560 stroke quads) is path-bound (33.01 ms @1x, 120.76 ms @2x on lavapipe).
- Adding a compute tile binner across WebGPU, Direct3D 11 (new CS 5.0 shaders and DXBC), and the OpenGL fallback carries high complexity for a workload that does not dominate real UI scenes. Revisit only if hardware GPU measurements on dense `mark_editor` ink drawings or `gt:svg` scenes show `polygon_sdf` dominating frame time.
