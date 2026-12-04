# Pure-Formula Architecture (`src/`)

`gui_toolkit` is implemented in pure Formula (`src/`, `tools/tk/`, `tests/`, `examples/`, `apps/`). All Odin sources are retired while keeping the Layer 3 external native engines (`native/gt` in Rust and `libghostty-vt` in Zig) behind explicit `proc "c"` FFI boundaries.

## Three-Layer Freestanding-First Architecture

The rewrite separates the toolkit into three strict layers so the core compiles without OS or FFI dependencies (including directly as a Modus `.module`), while heavy external engines stay cleanly isolated behind explicit `proc "c"` boundaries:

1. **Layer 1 — Freestanding Core (zero OS imports, zero FFI, zero globals)**:
   Compiles identically on Linux, Windows, headless tests, `#run`, and Modus `.module`.
   - Core geometry, layout, rendering, and widgets: `gt:base`, `gt:font`, `gt:render` (draw list + fast software SDF rasterizer), `gt:ui` (immediate-mode layout, themes, widgets, virtual lists, sticky tree, data table, text area, command palette).
   - Pure-data subsystems: `gt:undo`, `gt:shortcuts`, `gt:diff`, `gt:syntax`, `gt:markdown`, `gt:vt`, `gt:svg`, `gt:ink`, `gt:marks`, `gt:i18n`, `gt:exif`, `gt:gif`, `gt:qr`, and pure JSON/schema helpers of `gt:config`.
   - Rule: Layer 1 modules must never import `formula:os`, `formula:threads`, `formula:linux`, `formula:windows`, or any `foreign import`. Any async or filesystem widget (such as `file_browser`) accepts caller-supplied data/callbacks or lives in Layer 2.
2. **Layer 2 — Platform, OS & GPU Boundaries (`*_linux.fm`, `*_windows.fm`, `*_modus.fm`, `*_headless.fm`)**:
   Isolates every host syscall, thread, windowing protocol, and GPU backend behind one portable API:
   - `gt:tasks` (bounded worker pool + per-channel serial cancellation)
   - `gt:fsx` (atomic writes, directory listings, watches, metadata)
   - `gt:platform` (Headless, Wayland/X11 on Linux, Win32 on Windows, Modus compositor on Modus; clipboard, DPI, drag-and-drop, pen/touchpad)
   - `gt:render` GPU backends (Vulkan 1.3 on Linux, Direct3D 12 on Windows, Modus compositor surface on Modus, software rasterizer fallback)
   - `gt:host` (window lifecycle, event loop, frame pacing, `gt:prefs_page`, desktop/shell integration)
3. **Layer 3 — Controlled External Native Dependencies (`proc "c"` FFI boundaries)**:
   Heavy domain engines stay in `native/` (`libgt_native.so` / `gt_native.dll`, plus optional `vt`/`h264`/`ocr`) and are imported only through dedicated optional Formula wrapper modules. Nothing in Layer 1 or Layer 2 imports Layer 3; each program opts in only to the native modules it needs:
   - `gt:pdf` -> `native/gt` (`hayro` Rust PDF renderer and writer, used by `feuille`)
   - `gt:image` -> `native/gt` (`zune-jpeg`, `jpeg-decoder`, `image-webp`, used by `galerie`)
   - `gt:filesearch` -> `native/gt` (`fff` file search engine)
   - `gt:mermaid` -> `native/gt` (Mermaid diagram layout)
   - `gt:text` / `gt:a11y` -> `native/gt` (HarfBuzz shaping, AccessKit accessibility)

## Layered Module Graph

`src/` is imported as the `gt` collection (`--collection gt=src` or `#collection gt`). Dependencies strictly flow downward with no cycles:

```
gt:base  ──►  gt:tasks
   │             │
   ├──► gt:undo
   ├──► gt:shortcuts
   ├──► gt:diff
   ├──► gt:syntax
   ├──► gt:vt
   ├──► gt:fsx ──► gt:config
   ├──► gt:platform
   ├──► gt:font
   │       │
   └──► gt:render
           │
        gt:ui  (imports undo, syntax, fsx, tasks)
           │
           ├──► gt:markdown
           ├──► gt:prefs_page (imports config, shortcuts)
           └──► gt:host
```

### Wave 1 Core (7 modules)

- **`gt:base`**: `Vec2`, `Rect`, `Color` (sRGB/RGBA8 + linear WCAG AA contrast and `selection_ink` via `formula:color`), hierarchical FNV-1a/Wyhash `Id_Stack` (`"Visible###id"` splitting), full keyboard/mouse input events and fixed `Event_Ring`, easing curves (`cubic_bezier`, `Tween`).
- **`gt:tasks`**: Non-blocking background worker pool over `formula:threads` and `formula:sync` with per-channel atomic serials so stale task answers drop automatically on the UI thread.
- **`gt:platform`**: Unified window and event contract with three backends: deterministic zero-window `Headless` (clock + synthetic event injection), raw Linux X11 over `AF_UNIX` (`formula:linux`, zero Xlib, zero libc), and native Windows Win32 (`formula:windows`, `user32.dll`/`gdi32.dll`, zero MSVC).
- **`gt:font`**: TrueType/OpenType glyph rasterizer and fixed-memory LRU alpha glyph atlas over `formula:font`, with an embedded 5x7 ASCII bitmap fallback so headless tests need zero disk I/O.
- **`gt:render`**: Immediate-mode 2D draw command list (`Fill_Rect`, `Rounded_Rect`, `Border_Rect`, `Text_Run`, `Clip_Push`/`Clip_Pop`, `Image_Blit`, `Line`, `Circle`) and a fast clipped software framebuffer rasterizer (`0x00RRGGBB` / `BGRA8` native to X11 `PutImage` and Win32 `StretchDIBits`, plus `RGBA8` export). Wave 2 adds 4x unrolled 64-bit opaque span fills, hoisted SWAR 4x unrolled alpha blends, horizontal straight-band SDF splits for rounded rects/borders, division-free opaque glyph blits, and early empty-clip rejection.
- **`gt:ui`**: Zero-global freestanding immediate-mode layout engine (`State` owned per window), O(1) hash-keyed persistent widget state, layout containers (`row`, `column`, `grid`, `scroll_area`, `split_pane`, `dock_split`, `spacer`), theme presets (`Dark`, `Light`, `Ember`, `Paper` with verified WCAG AA >= 4.5:1 `selection_ink`), interactive widgets (`label`, `button`, `line_edit`, `checkbox`, `toggle`, `slider`, `progress_bar`, `tabs`, `pane_tabs`, `virtual_list`, `tree_view` with O(depth) sticky parents, `dropdown`, `modal`, `popover`, `context_menu`, `toast_host`, `data_table` for 100k+ rows with `formula:sort.pdq_sort`/resize/multi-select/rubber-band, `text_area` with line numbers/`gt:undo`/`gt:syntax`, and `command_palette` with `fuzzy_score` and `Frecency`). Async filesystem browsing lives in Layer 2 (`gt:file_browser`).
- **`gt:host`**: Application host lifecycle (`Shared`, `Host`, `host_open`, `host_close`, `host_frame`, `hosts_wait`) matching `examples/hello/main.odin`.

### Wave 2 Shared App-Ready Layer (8 modules)

- **`gt:undo`**: Bounded command/snapshot undo-redo stack with nested transaction grouping, time-window coalescing, payload compaction, and savepoint dirty-state tracking.
- **`gt:shortcuts`**: Keyboard chord parser (`Ctrl+Shift+P`, `Alt+Left`, `F1..F12`), scoped command registry (`.Global`, `.Window`, `.Widget` precedence), conflict detection, and canonical chord formatting.
- **`gt:fsx`**: Safe filesystem helpers built on `formula:os`, `formula:path`, `formula:glob`, `formula:sort`, and `gt:tasks`: atomic `temp + rename` document writes preserving Linux permissions, sorted directory listings (`pdq_sort`/`hodgepodge_sort`), recursive glob walks, non-blocking async task submissions, and human byte-size formatting.
- **`gt:config`**: Typed JSON preference store built on `formula:json`, `gt:fsx`, and `gt:tasks` with schema defaults, dirty flag, zero-reallocation `io.Slice_Writer` serialization, atomic writes, and async non-blocking save helper.
- **`gt:diff`**: Arena-backed Myers `O((N+M)D)` line diff with FNV-1a line hashing, common prefix/suffix trimming, `.Equal`/`.Insert`/`.Delete` edit script, and unified hunk grouping.
- **`gt:syntax`**: Single-pass incremental line-by-line tokenizer (`Formula`, `Odin`, `C`, `Markdown`, `JSON`, `Lex`, `Shell`) emitting compact `Span { start, length, kind }` arrays with dark/light palettes and multi-line block-comment/raw-string state.
- **`gt:markdown`**: Pure-Formula CommonMark-subset block and inline parser plus `gt:ui` renderer (headings, paragraphs, fenced code blocks with `gt:syntax`, lists, blockquotes, pipe tables, horizontal rules, bold/italic/code/links) with zero external C/Rust dependencies.
- **`gt:prefs_page`**: Reusable Settings/Preferences page (`Theme` switcher, font size, density, `gt:shortcuts` keybindings sheet with conflict detection, and a 120-sample Diagnostics frame-time ring sparkline).

### Wave 3 Shared App-Requested Primitives

- **Same-frame overlay guard (`gt:ui`)**: `Context_Menu` and `Popover` store `opened_frame: u64` (`context_menu_open_at`, `popover_open_at`, `popover_begin_state`) so opening and drawing an overlay on the same right-click frame never dismisses it immediately, while Escape and subsequent outside clicks close it.
- **`gt:ui.data_table` full mouse and keyboard UX**: Adds `double_clicked_row` (400 ms threshold), `right_clicked_row`, and focused keyboard navigation (`Up`, `Down`, `Page_Up`, `Page_Down`, `Home`, `End`) with immediate same-frame scroll-into-view.
- **`gt:tasks.pool_cancel_and_wait`**: Tracks active workers per channel (`channel_in_flight: [MAX_CHANNELS]Atomic(u32)`) using a sequentially consistent Dekker check against `channel_serials` so tab or window teardown cancels pending jobs and waits until active channel workers finish before callers free buffers.
- **`gt:fsx.Entry` metadata**: Populates `mtime_unix: i64`, `mode: u32`, and `is_symlink: bool` via `stat_entry_metadata` (using `newfstatat(..., AT_SYMLINK_NOFOLLOW)` on Linux and `Find_Data_W` on Windows) and adds `Sort_By.Modified`.
- **`gt:platform` clipboard API**: Adds `clipboard_set_text` and `clipboard_get_text` with a deterministic 16 KiB in-memory buffer for Headless tests, raw X11 `CLIPBOARD` selection ownership/`SelectionRequest`/`ConvertSelection` on Linux, and native Win32 `CF_UNICODETEXT` clipboard on Windows (wired in Wave 4).
- **Fast `gt:render.Image_Blit` and `gt:ui.image_box`**: Uses 16.16 fixed-point nearest-neighbor and bilinear scaling with alpha blending for clipped RGBA8 (`[]u8`, compatible with `formula:image.Image.pixels`) and BGRA8 (`[]u32`) buffers without increasing `size_of(Draw_Command)`, paired with `ui.image_box` (`Contain`, `Cover`, `Stretch`, `Pixel`).

### Wave 4 Portable APIs, Shared VT100, Inline Markdown, Status Lamps, and Nix Pin

- **Portable `gt:fsx.write_file_atomic`**: Replaces raw Linux syscall 82/90 calls with Formula `9e2b879`'s portable `os.rename_file` and `os.set_file_mode`, giving identical atomic temp-file replacement on Linux and Windows while preserving existing Unix file permissions on Linux.
- **Native Win32 clipboard and full input pump (`gt:platform`)**: Wires `windows.clipboard_open`/`empty`/`set_data`/`get_data`/`close` and `windows.global_allocate`/`lock`/`unlock`/`free` with UTF-8 <-> UTF-16LE (`CF_UNICODETEXT`) surrogate-pair conversion, plus full Win32 `WM_SIZE`, `WM_LBUTTONUP`, `WM_RBUTTONDOWN`/`UP`, `WM_MBUTTONDOWN`/`UP`, `WM_MOUSEWHEEL`/`WM_MOUSEHWHEEL`, `WM_KEYUP`, `WM_CHAR`, and `VK_*` event pumping. Example and tool `build.fm` scripts check `target.OS == .Windows || compiler.HOST_OS == .Windows` for `--define TARGET_OS=Windows` PE32+ cross-compilation.
- **Shared pure-Formula VT100/ANSI emulator (`gt:vt`)**: Promotes `src/vt/vt.fm` as a reusable zero-global terminal emulator with 16/256/24-bit SGR colors, a 4,096-line circular scrollback ring, O(1) ring-indexed full-screen scrolling, alternate screen (`?1049h`/`l`), DECSTBM scroll regions, OSC 0/2 window titles, and case-insensitive scrollback search with zero Zig or `libghostty-vt` dependencies.
- **Inline Markdown and `tree_view` status lamps (`gt:markdown`, `gt:ui`)**: Adds non-scrolling `markdown.render_blocks(s, doc)` for embedding parsed Markdown directly inside cards and timelines without nested scroll areas, and adds optional `status_color: base.Color` lamp dots and right-aligned `badge_text: string` pills on `ui.Tree_Row` (including sticky parent rows).
- **Nix flake & Zero-Odin Cutover (`flake.nix`)**: Pins `github:sachahjkl/formula/v0.4.3`, retires all Odin sources while retaining Layer 3 `native/gt` (Rust) and `libghostty-vt` (Zig) in `.#native`, promotes `src/`, `tools/tk/`, `tests/`, `examples/`, and `apps/` to pure Formula, and exposes `packages.x86_64-linux.tk`, `packages.x86_64-linux.formula`, `packages.x86_64-linux.native`, `packages.x86_64-linux.vt`, and `checks.x86_64-linux.formula_tests`.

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

### Deferred to Later Waves (48 specialized / app-domain packages)

Media and document codecs (`gif`, `exif`, `h264`, `mux`, `pdf`, `svg`, `qr`, `ocr`, `image`, `pictures`, `capture`, `film`, `ink`, `marks`), rich content (`mermaid`, `flowgraph`, `lucide`, `i18n`), terminal and scripting (`pty`, `term`, `terminal`, `js`, `plugins`, `plugin_api`, `rpc`, `cdp`, `devtools`, `debug`), desktop integration and distribution (`desktop`, `file_request`, `filesearch`, `location`, `secrets`, `setup`, `shell_thumbnail`, `console_launcher`, `crash`, `instance`, `licence`, `remote`, `update`, `changelog`, `release`, `site`, `toolbox`). Wave 2 ported `undo`, `shortcuts`, `config`, `fsx`, `diff`, `syntax`, `markdown`, and `prefs_page` onto the Wave 1 core, and Wave 4 promoted `gt:vt`.

## Refused Designs

- **Global active `ui.State` pointer**: Refused. Every `ui.*` call takes `state: ^State` explicitly so multiple windows, headless tests, and background preview renders never collide or depend on thread-local globals.
- **Per-frame heap allocations**: Refused. Draw commands, layout containers, clip stack, widget state hash table, and glyph atlas all operate inside pre-allocated arenas or fixed-capacity rings.
- **External C/Rust/Zig dependencies inside Layer 1 core GUI**: Refused. Layer 1 compiles purely in Formula (including as a Modus `.module`), while heavy domain engines (`hayro` PDF, `jpeg`/`webp`, `filesearch`, `mermaid`, `text`/`a11y`) are explicitly allowed in Layer 3 behind clean `proc "c"` FFI boundaries.
- **Premature deletion of Odin `src/` or prototype replacements**: Refused. Odin `src/` stays intact until `src_fm/` reaches real functional parity (including Layer 2 GPU/windowing backends and Layer 3 native engine bindings).
- **Per-frame O(N) widget or tree scans**: Refused. `virtual_list` computes visible bounds in O(1); `tree_view` computes sticky parent rows in O(depth) over precomputed `parents` and `ends` arrays.
