type: Changed

**Pure-Formula toolkit cutover**: Promoted the pure-Formula implementation (`src/`, `tools/tk/`, `tests/`, `examples/`, and companion apps) as the sole toolkit codebase, retiring all Odin sources while preserving Layer 1 freestanding Modus `.module` compatibility, Layer 2 Vulkan/D3D12/Wayland/X11/Win32 backends, and Layer 3 native bindings (`native/gt` in Rust and `gt:vt_ghostty` over `libghostty-vt`).
