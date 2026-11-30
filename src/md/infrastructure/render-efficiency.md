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
