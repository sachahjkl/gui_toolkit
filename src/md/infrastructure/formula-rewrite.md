# Pure-Formula Rewrite (`src_fm/`)

Wave 1 starts the pure-Formula rewrite of `gui_toolkit` beside the existing Odin tree (`src/`) so both stacks can be benchmarked side by side until migration completes. The rewrite deletes redundant infrastructure layers by building directly on the Formula standard library, keeps zero global UI state, never blocks the UI thread, and compiles without C, Rust, or Zig toolchains.

## Layered Module Graph

`src_fm/` is imported as the `gt` collection (`--collection gt=src_fm` or `#collection gt`). Dependencies strictly flow downward with no cycles:

```
gt:base  ──►  gt:tasks
   │             │
   ├──► gt:platform
   ├──► gt:font
   │       │
   └──► gt:render
           │
        gt:ui
           │
        gt:host
```

- **`gt:base`**: `Vec2`, `Rect`, `Color` (sRGB/RGBA8 + linear WCAG AA contrast and `selection_ink` via `formula:color`), hierarchical FNV-1a/Wyhash `Id_Stack` (`"Visible###id"` splitting), input events and fixed `Event_Ring`, easing curves (`cubic_bezier`, `Tween`).
- **`gt:tasks`**: Non-blocking background worker pool over `formula:threads` and `formula:sync` with per-channel atomic serials so stale task answers drop automatically on the UI thread.
- **`gt:platform`**: Unified window and event contract with three backends: deterministic zero-window `Headless` (clock + synthetic event injection), raw Linux X11 over `AF_UNIX` (`formula:linux`, zero Xlib, zero libc), and native Windows Win32 (`formula:windows`, `user32.dll`/`gdi32.dll`, zero MSVC).
- **`gt:font`**: TrueType/OpenType glyph rasterizer and fixed-memory LRU alpha glyph atlas over `formula:font`, with an embedded 5x7 ASCII bitmap fallback so headless tests need zero disk I/O.
- **`gt:render`**: Immediate-mode 2D draw command list (`Fill_Rect`, `Rounded_Rect`, `Border_Rect`, `Text_Run`, `Clip_Push`/`Clip_Pop`, `Image_Blit`, `Line`, `Circle`) and a fast clipped software framebuffer rasterizer (`0x00RRGGBB` / `BGRA8` native to X11 `PutImage` and Win32 `StretchDIBits`, plus `RGBA8` export) using 64-bit paired span fills and analytic SDF anti-aliasing.
- **`gt:ui`**: Zero-global immediate-mode layout engine (`State` owned per window), O(1) hash-keyed persistent widget state, layout containers (`row`, `column`, `grid`, `scroll_area`, `split_pane`, `spacer`), theme presets (`Dark`, `Light`, `Ember`, `Paper` with verified WCAG AA >= 4.5:1 `selection_ink`), interactive widgets (`label`, `button`, `line_edit`, `checkbox`, `toggle`, `slider`, `progress_bar`, `tabs`, `virtual_list`, `tree_view` with O(depth) sticky parents, `dropdown`, `modal`), and `command_palette` with `fuzzy_score` and `Frecency`.
- **`gt:host`**: Application host lifecycle (`Shared`, `Host`, `host_open`, `host_close`, `host_frame`, `hosts_wait`) matching `examples/hello/main.odin`.

## Mapping the 85 Odin Packages

### Replaced Directly by Formula Standard Library (19 packages)

| Odin package (`src/`) | Formula stdlib replacement | Notes |
| --- | --- | --- |
| `arena` | `formula:memory` | Fixed-buffer `Arena`, `Arena_Mark`, `arena_allocate_slice` |
| `utf8` | `formula:utf8` | Validation and rune iteration |
| `ascii` | `formula:strings` | ASCII case folding, prefix/suffix, integer parsing |
| `json` | `formula:json` | Parser, DOM, streaming writer |
| `log` | `formula:log` | Structured logging |
| `cli` | `formula:command_line` | Flag and subcommand parsing |
| `flate` | `formula:compress` | DEFLATE/zlib/gzip/zstd |
| `png` | `formula:image` | PNG/BMP/PPM/JPEG codecs |
| `archive` | `formula:tar`, `formula:zip`, `formula:sevenz` | Native pure-Formula archives |
| `http` | `formula:http`, `formula:tls`, `formula:net`, `formula:socket` | Native HTTP + TLS 1.3 |
| `timefmt` | `formula:temporal` | Clocks, timestamps, formatting |
| `turn` | `formula:math` | Native `math.Turns` trigonometry |
| `testkit` | `formula:testing` + `gt:platform` headless | Deterministic headless test harness |
| `process` | `formula:os` | `run_process`, `run_process_capture` |
| `fsx` | `formula:os`, `formula:path`, `formula:glob` | Portable file and directory primitives |
| `signing` | `formula:crypto`, `formula:hash` | Ed25519, SHA-256, BLAKE3 |
| `store` | `formula:os` + `formula:json` | Plain file-backed state |
| `config` | `formula:json` | Plain configuration data |
| `diff` | `formula:sort` + `formula:strings` | Line diff helper |

### Simplified and Merged into Wave 1 Core (14 packages -> 7 modules)

| Odin packages (`src/`) | Formula module (`src_fm/`) | Consolidation |
| --- | --- | --- |
| `base`, `shortcuts` (keys/modifiers) | `gt:base` | Geometry, color/WCAG contrast, ID stack, input events, easing |
| `tasks` | `gt:tasks` | Bounded worker pool + per-channel serial cancellation |
| `platform`, `dbus`, `winrt` (core) | `gt:platform` | Headless + raw X11 `AF_UNIX` + Win32 `user32`/`gdi32` |
| `font` | `gt:font` | Thin LRU atlas + 5x7 fallback over `formula:font` |
| `draw`, `paint`, `render` | `gt:render` | Unified draw list + fast SDF software rasterizer (GPU backend plugs in later) |
| `ui`, `undo`, `notices`, `crash_bar` (core) | `gt:ui` | Zero-global immediate layout, themes, widgets, virtual list, sticky tree, palette |
| `host` | `gt:host` | Window + UI state + renderer + shared resources |

### Deferred to Later Waves (52 specialized / app-domain packages)

Media and document codecs (`gif`, `exif`, `h264`, `mux`, `pdf`, `svg`, `qr`, `ocr`, `image`, `pictures`, `capture`, `film`, `ink`, `marks`), rich content (`markdown`, `mermaid`, `syntax`, `flowgraph`, `lucide`, `i18n`), terminal and scripting (`pty`, `vt`, `term`, `terminal`, `js`, `plugins`, `plugin_api`, `rpc`, `cdp`, `devtools`, `debug`), desktop integration and distribution (`desktop`, `file_request`, `filesearch`, `location`, `prefs_page`, `secrets`, `setup`, `shell_thumbnail`, `console_launcher`, `crash`, `instance`, `licence`, `remote`, `update`, `changelog`, `release`, `site`, `toolbox`). These port incrementally onto the Wave 1 core without bloating core GUI startup or binary size.

## Refused Designs

- **Global active `ui.State` pointer**: Refused. Every `ui.*` call takes `state: ^State` explicitly so multiple windows, headless tests, and background preview renders never collide or depend on thread-local globals.
- **Per-frame heap allocations**: Refused. Draw commands, layout containers, clip stack, widget state hash table, and glyph atlas all operate inside pre-allocated arenas or fixed-capacity rings.
- **External C/Rust/Zig build steps for core GUI**: Refused. Pure Formula compiles directly to standalone ELF64 and PE32+ executables via `formula:elf` and `formula:pe`.
- **Per-frame O(N) widget or tree scans**: Refused. `virtual_list` computes visible bounds in O(1); `tree_view` computes sticky parent rows in O(depth) over precomputed `parents` and `ends` arrays.
