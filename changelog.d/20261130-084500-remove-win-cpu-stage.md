type: Removed

**Windows CPU first-frame stage.** Removed the Direct3D 11 / WARP CPU first-frame stage (`cpu_stage_d3d.odin`) and GDI fallback: Direct3D 11 already ships precompiled shaders, so the CPU stage stays Linux-only.
