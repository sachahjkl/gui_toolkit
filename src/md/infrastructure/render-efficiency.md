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

(Each step adds its measures and decisions here.)
