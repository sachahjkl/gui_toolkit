# Live `@(...)` GUI designer

`trame:designer` (`#import "trame:designer"`) is a live, note-driven GUI designer built on Formula's compile-time `@(...)` notes, `base:compiler` introspection, `std:lang/lexer`, and `std:lang/parser`. Annotate a Formula struct with `@(designer.Editable)` and field notes, extract its static schema at compile time with `#run designer.schema_of(T)`, and edit values live through an inspector, direct canvas handles, a branching undo tree, and an asynchronous `.fm` source patcher.

The design rationale and refused alternatives are recorded in [src/md/features/designer.md](../src/md/features/designer.md).

## Standalone Trame Live Designer

Download the prebuilt `trame-designer-linux-x64` or `trame-designer-windows-x64.exe` binary from GitHub Releases, or build it from source with `./build/trame build designer` (`examples/designer/main.fm`).

The standalone designer provides:

- **Multi-screen projects (`Project`, `Screen`):** manage multiple screens in the left sidebar (`Screens`), create a **Blank Screen** or a starter layout (`Dashboard`, `App Shell`, `Settings`, `Dialog`, `Form`, `Sign In`), rename screens inline, duplicate or delete screens, and save or open complete `.trame.json` projects (`project_to_json`, `project_from_json`) off the interface thread via `ui.file_dialog` and `ui.task`.
- **Trame product shell:** self-rendered integrated title bar (`platform.set_integrated_title` with a live switch back to the system title bar), full Settings page (`Ctrl+,`, powered by `trame:prefs_page`, `trame:config`, and `prefs_page.Standard_Watch`), crash recovery bar (`trame:crash` + `trame:crash_bar`), background release updater (`trame:update`), diagnostics with live in-memory log tail (`trame:log`), and `ui.about_modal`.
- **Trame appearance controls:** defaults to `Graphite` with `Finish.Machined` (matching `examples/showcase`), and exposes live controls for all built-in `ui.THEMES`, surface finishes (`Flat`, `Gradient`, `Machined`, `Edged`), Dark/Light mode (with automatic fallback for single-mode themes), and global corner rounding (`0.0` square to `2.0` pill via `ui.set_rounding`), synced bidirectionally with Settings.
- **Categorized component palette and drag-and-drop layers:** switch between `Components` and `Layers` in the left sidebar. Filter 28 native Trame components across 4 categories (`Layout`: `Column`, `Row`, `Card`, `Grid`, `Spacer`, `Divider`; `Controls`: `Button`, `Primary`, `Input`, `Text Area`, `Checkbox`, `Switch`, `Radio`, `Slider`, `Range`, `Number`, `Dropdown`, `Segmented`; `Display`: `Heading`, `Text`, `Badge`, `Progress`, `Spinner`, `Key Cap`, `Stat`, `Alert`; `Navigation`: `Tabs`, `Breadcrumb`). Drag any row in `Layers` to reorder before or after siblings or reparent into a container (`blueprint_move_node`), or drag a palette tile directly onto the canvas or a container (`blueprint_insert_at`). Duplicate (`Ctrl+D`) or delete (`Delete`) any node.
- **Live Property Inspector:** edit content, Trame `ui.Intent` (`.Neutral`, `.Primary`, `.Info`, `.Success`, `.Warning`, `.Danger`), `ui.Button_Face` (`.Raised`, `.Ghost`, `.Toggled`, `.Link`), 8-swatch `ui.Hue` soft pairs (`.Accent`, `.Blue`, `.Purple`, `.Green`, `.Yellow`, `.Red`, `.Cyan`, `.Rose`), explicit Width and Height sizing (`Auto`, `Fill`, `Px`, `Em`), inherited or custom corner radius, container layout (`Padding`, `Gap`, `Align`, `Grid` columns), typography (`Font`), and interactive control values (`Checked`, `Value`, `Min`, `Max`, `Step`, `Items`, `Active`, `Enabled`).
- **Node-based Actions Workflow (`Actions`):** wire interactive behavior visually with Trame's `trame:flowgraph`, `ui.node_graph`, and `ui.node_inspector`. Pick from 19 typed action nodes across 4 groups (`Triggers`: `On Click`, `On Toggle`, `On Change`, `On Select`; `State & UI`: `Set Text`, `Set Value`, `Toggle Flag`, `Set Intent`, `Set Hue`, `Reset Form`, `Navigate Screen`; `Feedback`: `Show Toast`, `Copy Clipboard`, `Switch Theme`, `Open URL`, `Log Event`; `Logic`: `If Condition`, `Format Text`, `Call Proc`) with 4 typed port colors (`Flow`, `Text`, `Number`, `Bool`). `Navigate Screen` switches the active screen live and generates idiomatic screen-switch code.
- **Branching Undo Tree:** switch to `History` to jump to any prior state, fork a new branch from an earlier node, or right-click to prune inactive branches (`Ctrl+Z` / `Ctrl+Y`). Every snapshot preserves both the component tree and the Actions workflow graph.
- **Live Formula Code:** switch to `Code` to view syntax-highlighted `trame:ui` code for the active screen (`blueprint_emit_formula`) or the full multi-screen app (`project_emit_formula`), copy it to the clipboard, or export a `.fm` file off the interface thread.

![Live designer showing canvas, component palette, layers, and property inspector](screenshots/designer_live.webp)

![Node-based Actions workflow definer showing the 18-node palette, wired graph, node inspector, and live last-run trace](screenshots/designer_actions.webp)

## 1. Annotate a struct and extract its schema

Attach `@(designer.Editable)` to a struct and add field notes to describe inspector sections, value bounds, colors, and canvas handles:

```formula
#import "trame:designer"
#import "trame:ui"

@(designer.Editable{source_symbol = "DEFAULT_CARD", label = "Hero Card"})
Card_Style :: struct {
	@(designer.Section{title = "Layout"})
	@(designer.Range{min = 280, max = 560, step = 4, unit = "px"})
	@(designer.Rect_Handle{box_id = "card", axis = .Width})
	width: f32,

	@(designer.Range{min = 10, max = 44, step = 2, unit = "px"})
	@(designer.Padding{box_id = "card"})
	padding: f32,

	@(designer.Section{title = "Surface"})
	@(designer.Color)
	accent: ui.Color,

	@(designer.Label{text = "Action label"})
	cta_text: string,
}

DEFAULT_CARD :: Card_Style{width = 400, padding = 20, accent = {0.26, 0.56, 0.96, 1.0}, cta_text = "Launch"}
CARD_SCHEMA :: #run designer.schema_of(Card_Style)
```

| Note | Target | Purpose |
|---|---|---|
| `@(designer.Editable{source_symbol, label})` | Struct | Marks the struct editable and names the constant or global compound literal to patch. Leave `source_symbol` empty to patch struct field default initializers. |
| `@(designer.Section{title})` | Field | Starts a collapsible inspector section beginning at this field. |
| `@(designer.Label{text})` | Field | Overrides the display label derived from the field name. |
| `@(designer.Range{min, max, step, unit})` | Field | Sets numeric bounds, drag step, and unit suffix for scalar and vector controls. |
| `@(designer.Color)` | Field | Renders a color swatch and inline RGBA picker for a `ui.Color` (`[4]f32`). |
| `@(designer.Rect_Handle{box_id, axis})` | Field | Binds a scalar field to width, height, or corner-radius handles on the `ui.Box` matching `box_id` (`Handle_Axis`: `.Width`, `.Height`, `.Radius`). |
| `@(designer.Padding{box_id})` | Field | Binds a scalar or `[4]f32` padding field to inset handles and visual guides on the named `ui.Box`. |
| `@(designer.Hidden)` | Field | Omits the field from both the inspector and the source patcher. |
| `@(designer.Read_Only)` | Field | Displays the field in the inspector without allowing edits or source patches. |

`designer.schema_of($T)` runs at compile time via `#run` and returns a plain `designer.Schema` value. That value stores the originating source path (`compiler.type_source_span(T)`), field byte offsets, types, enum variant names, and parsed note metadata with no runtime reflection overhead.

## 2. Run a designer session

Initialize a `designer.Session` bound to a live struct instance, poll completed worker jobs each frame, build your target UI, and render the canvas overlay, inspector, source diff preview, and branching history panel:

```formula
// Startup
designer.session_init(&app.sess, &CARD_SCHEMA, &app.card)
defer designer.session_destroy(&app.sess)

// Each frame
designer.session_poll(&app.sess)
build_card_preview(&app.card)                        // builds the box with id "card"
designer.canvas_overlay(&app.sess, &h.state)         // direct-manipulation handles and guides
designer.inspector(&app.sess)                        // property inspector with Save, Reload, Undo, and Redo
designer.code_preview(&app.sess)                     // live unified AST diff preview
designer.history_panel(&app.sess, &app.history_view) // branching undo tree backed by ui.history_tree
```

![Branching undo history tree in the live designer](screenshots/designer_history.webp)

| Procedure | Purpose |
|---|---|
| `session_init(sess, schema, target)` | Binds `sess` to a typed struct pointer, records baseline values, and initializes the branching `undo.Tree`. |
| `session_destroy(sess)` | Frees session buffers, diff preview state, and undo history. |
| `session_poll(sess)` | Drains completed background save or reload jobs on the interface thread without blocking. |
| `session_save(sess, ignore_conflict, force_overwrite_expr)` | Dispatches an asynchronous AST patch and atomic write to a `trame:tasks` worker. |
| `session_reload(sess)` | Reloads the `.fm` file on a worker thread to resolve `.Conflict` or refresh the source snapshot. |
| `session_commit_edit(sess, label, detail)` | Commits the current struct values as a new node in the branching undo tree. |
| `session_undo(sess)`, `session_redo(sess)` | Moves backward or forward along the active branch and restores struct values. |
| `session_jump(sess, node_id)`, `session_prune(sess, node_id)` | Jumps to any live history node or prunes an inactive branch. |
| `session_reset(sess)` | Restores all editable fields to their initial baseline values. |
| `session_refresh_preview(sess)` | Recomputes the in-memory AST patch and unified diff preview against the cached source snapshot. |
| `session_set_source_snapshot(sess, source)` | Supplies an in-memory `.fm` snapshot for disk-free previews and demos. |
| `canvas_overlay(sess, state)` | Draws selection frames, resize, corner-radius, and padding handles, and pixel rulers over settled box rectangles. |
| `inspector(sess)` | Renders collapsible property sections, dirty indicators, sync status, and session actions. |
| `code_preview(sess, show_header)` | Renders the live unified diff of the exact bytes that `session_save` will splice into the `.fm` file. |
| `history_panel(sess, view)` | Renders the session's branching undo tree using `ui.history_tree`. |

## 3. Identity-anchored AST patching and asynchronous sync

`designer.patch_source` (`src/designer/patch.fm`) transforms source bytes deterministically without trusting stale compile-time byte offsets:

1. Lexes and parses the `.fm` file with `std:lang/lexer` and `std:lang/parser`.
2. Locates the declaration matching `Editable.source_symbol`, or the `struct` declaration when patching field defaults.
3. Formats dirty fields only and splices non-overlapping byte spans in descending offset order, leaving comments, blank lines, trailing commas, and untouched fields byte-for-byte intact.
4. Inserts missing keyed fields cleanly before the closing `}` of a keyed compound literal.
5. Refuses non-literal initializers such as `BASE_WIDTH * 2` or procedure calls with `Patch_Status.Expression_Locked` unless `force_overwrite_expr` is true.
6. Re-parses the spliced output before writing; any parse error aborts the write.

All disk I/O runs on a `trame:tasks` worker thread. Before writing via `fsx.write_atomic`, the worker compares the file's BLAKE3 digest against the last known digest. If an external editor modified the file on disk, `Session.sync_state` transitions to `Sync_State.Conflict` without overwriting your changes.

| `Sync_State` | Meaning |
|---|---|
| `Clean` | Live values match the last synced source snapshot. |
| `Dirty` | Live values differ from the baseline and await save. |
| `Writing` | A background save job is running; subsequent edits coalesce into `pending_resync`. |
| `Conflict` | The file on disk changed externally; choose Reload or Force Save. |
| `Error` | Disk I/O, parsing, or symbol lookup failed; live edits stay intact in memory. |

## Tests

- Run `./build/run_tests designer` (`tests/designer/`) to verify compile-time schema extraction, identity-anchored AST patching, comment preservation, expression locking, conflict detection, component blueprint mutations, node-based Actions catalog integrity and live execution, Formula handler code generation, and branching history.
- Run `./build/trame build designer && ./build/designer --headless --frames=3` as a headless smoke test of the full application. Pass `--demo-morphed`, `--demo-actions`, `--view=actions`, or `--demo-branches` to inspect preview states without modifying disk files.
