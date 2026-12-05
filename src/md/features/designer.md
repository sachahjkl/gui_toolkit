# Live Note-Driven GUI Designer (`trame:designer`)

A live GUI designer built directly on Formula's compile-time `@(...)` typed notes, `base:compiler` introspection, `std:lang/lexer`, and `std:lang/parser`. A developer marks a plain Formula struct with `@(designer.Editable)` and field notes (`Section`, `Range`, `Color`, `Padding`, `Rect_Handle`, `Label`, `Hidden`, `Read_Only`). At compile time, `#run designer.schema_of(T)` extracts a static schema value with zero runtime reflection setup and records the source file path from `compiler.type_source_span(T)`. At run time, the designer renders a dense inspector and direct-manipulation canvas handles over the live interface, tracks transactions through `trame:undo`, and patches the originating `.fm` source file on disk without blocking the interface thread.

## Irreducible constraints

1. **Identity-anchored patching, never stale byte offsets.** `compiler.type_source_span(T)` identifies the source file at compile time, never the write offset. After the first save, any edit that changes literal width (`8` -> `12.5`) shifts every byte offset that follows. Every write therefore re-reads the current `.fm` file on a worker thread, re-parses it with `std:lang/lexer` and `std:lang/parser`, locates the target declaration by semantic anchor (`source_symbol` keyed compound literal or struct field default), and resolves fresh byte spans on every save.
2. **Zero main-thread I/O.** Reading the `.fm` file, hashing it with BLAKE3, lexing and parsing its AST, splicing the replacement slices, re-parsing to verify validity, and writing the temporary file atomically via `fsx.write_atomic` all run on a `trame:tasks` worker. The interface thread only updates live struct memory, builds the inspector and canvas overlay, and drains completed sync results.
3. **Byte-exact preservation of comments and surrounding code.** The patcher never pretty-prints the whole file or the whole struct. It computes sorted non-overlapping byte-span replacements `(span_start, span_end, replacement)` for dirty fields only, applies them in descending `span_start` order, and leaves every comment, blank line, trailing comma, and untouched field byte-for-byte intact.
4. **Fail-closed conflict and expression guards.** Before writing, the worker compares the file's current BLAKE3 digest against the last known digest. If another editor changed the file on disk, the sync enters `.Conflict` and refuses to overwrite until the user reloads or forces a save. If a field's initializer in source is a non-literal expression (such as `BASE_WIDTH * 2` or a procedure call), the patcher refuses to clobber it and marks the field as expression-locked.
5. **Valid syntax before atomic rename.** After splicing all dirty spans in memory, the worker re-parses the patched source with `std:lang/parser`. If `had_error` is true, the write aborts and the file on disk is untouched.

## Architecture

### Layer 1: Typed notes and compile-time schema (`notes.fm`, `schema.fm`)

Notes are ordinary Formula structs in `trame:designer`:

- `@(designer.Editable{source_symbol = "DEFAULT_CARD", label = "Card"})`: marks a struct as editable and names the constant or global compound literal to patch (empty falls back to struct field defaults).
- `@(designer.Section{title = "Layout"})`: starts a collapsible inspector group from this field forward.
- `@(designer.Label{text = "Corner radius"})`: overrides the human label derived from the field name.
- `@(designer.Range{min = 0, max = 64, step = 1, unit = "px"})`: bounds and step for scalar numbers and vectors.
- `@(designer.Color)`: marks a `ui.Color` (`[4]f32` / RGBA) field for swatch + inline picker editing.
- `@(designer.Padding{box_id = "card"})`: binds a padding scalar or `[4]f32` to canvas inset handles on the named `ui.Box`.
- `@(designer.Rect_Handle{box_id = "card", axis = .Width})`: binds a scalar width/height/radius field to direct drag handles over the named `ui.Box`.
- `@(designer.Hidden)` / `@(designer.Read_Only)`: omits a field or shows it read-only without patching.

`designer.schema_of($T)` runs at compile time via `#run` and returns a fixed-capacity value `Schema` (`MAX_FIELDS :: 64`, `MAX_ENUM_VARIANTS :: 32`). Because `Schema` contains only plain values and static strings, the program stores `CARD_SCHEMA :: #run designer.schema_of(Card_Style)` with zero runtime heap allocation and zero code-generation strings.

### Layer 2: Pure identity-anchored AST patcher (`patch.fm`)

Pure, deterministic, headless-testable transformation over source bytes:

- Locates either a top-level constant/variable declaration matching `source_symbol` whose value is a `Expr_Compound_Lit` (or unary/cast wrapping one), or the `Expr_Struct_Type` of `type_name` for field defaults.
- Supports flat fields (`width = 360`), color literals (`accent = {0.32, 0.56, 0.96, 1.0}`), vectors (`margin = {16, 12}`), booleans, enums (`.Accent`), strings, and integers/floats.
- If a dirty field is absent from a keyed compound literal, inserts a new keyed entry cleanly before the closing `}` (matching the literal's indentation and trailing comma style).
- Refuses non-literal initializers (`Expr_Binary`, `Expr_Call`, `Expr_Ident` other than `true`/`false`) unless the caller explicitly forces overwrite, returning `.Expression_Locked`.
- Produces both the patched source bytes and a unified line-diff summary for the live code-morph preview pane.

### Layer 3: Async file sync state machine (`sync.fm`)

Explicit state machine per `Session`:

- `Clean`: in-memory values match the last synced source snapshot; `disk_hash` holds the BLAKE3 digest of the file.
- `Dirty`: live values changed since the last write; debounced auto-save (or explicit Save) transitions to `Writing`.
- `Writing`: a single `trame:tasks` worker job is in flight. Additional live drags while `Writing` stay coalesced in `pending_resync` so at most one write job runs at a time per file.
- `Conflict`: the file's BLAKE3 digest on disk differs from `disk_hash`. No write happens until the user chooses Reload or Force Save.
- `Error`: I/O, parse, or anchor lookup failure; displays the exact error without losing live edits.

### Layer 4: Live inspector and canvas overlay (`inspector.fm`, `canvas.fm`)

- **Inspector:** built inside `ui.dense_scope` with collapsible sections (`ui.tree_header`), `ui.drag_number` for bounded/unbounded numbers and vectors, swatch + RGBA controls for `ui.Color`, `ui.dropdown` for enums, `ui.check_mark` for bools, `ui.line_edit` for strings, dirty dots per modified field, Undo/Redo via `trame:undo`, and an optional live source-diff preview.
- **Canvas overlay:** reads the settled `ui.Box.rect` of boxes matched by `Rect_Handle.box_id` and `Padding.box_id` after the target UI builds. Draws selection outlines, corner/edge drag handles, padding guides, and live pixel rulers without altering the target layout tree. Dragging a handle mutates the bound struct field directly on the interface thread, records a coalesced `trame:undo` snapshot on drag release, and marks the sync session `Dirty`.

### Layer 5: Visual blueprint document and Formula codegen (`blueprint.fm`, `codegen.fm`)

- **Blueprint document (`Blueprint`, `Blueprint_Session`):** stores an ordered component tree across 24 palette kinds in 4 categories (`Layout`: `Column`, `Row`, `Card`, `Grid`, `Spacer`, `Divider`; `Controls`: `Button`, `Primary_Button`, `Input`, `Text_Area`, `Checkbox`, `Switch`, `Slider`, `Stepper`, `Dropdown`, `Segmented`; `Display`: `Heading`, `Text`, `Badge`, `Progress`, `Stat`, `Alert`; `Navigation`: `Tabs`, `Breadcrumb`), explicit `Size_Mode` (`Auto`, `Fill`, `Px`, `Em`) for both width and height, typography and control properties, four starter templates (`Dashboard`, `App_Shell`, `Settings`, `Dialog`), viewport presets (`Desktop` 1280, `Tablet` 820, `Mobile` 390, `Fit`), canvas zoom, and Light/Dark theme state.
- **Branching history:** wraps `Blueprint` snapshots in `undo.Tree(Blueprint)`. Every insertion, duplication, reorder, deletion, template switch, or property commit adds a labeled node without discarding alternate branches. `blueprint_history_panel` connects the tree directly to `ui.history_tree`.
- **Formula code generator (`blueprint_emit_formula`):** emits idiomatic `trame:ui` Formula code (`#module designed_view`, `View_State`, `build_view`) matching all 24 component kinds and explicit width and height sizing. `examples/designer` caches the emitted text, `trame:syntax` spans by `Blueprint.serial`, and palette search results by query string so frames perform no redundant work.
- **Standalone release app (`examples/designer`):** ships as `trame-designer-linux-x64` and `trame-designer-windows-x64.exe` via `tools/trame/designer_package.fm` and `.github/workflows/release.yml`. Active segmented controls and solid buttons derive a deep accent fill with at least 5.2:1 WCAG contrast against white ink in both Dark and Light modes. Export writes `.fm` files off the interface thread through `ui.file_dialog`, `ui.task`, and `fsx.write_atomic`.

## Refused alternatives

- **String struct tags (`debug:"0..100"`):** untyped, checked only at run time, and cannot carry structured handle metadata (`box_id`, `axis`, `unit`). Replaced by Formula's compile-time typed `@(...)` notes.
- **Text regex / substring replacement:** breaks on comments, duplicate field names in other structs, missing optional fields, and multi-line color literals. Replaced by `std:lang/lexer` and `std:lang/parser` AST anchoring.
- **Full-file AST pretty-printing:** destroys hand formatting, alignment, and comments. Replaced by descending-offset byte-span splicing.
- **Storing compile-time byte offsets for later writes:** breaks on the second edit whenever a value changes character length. Replaced by semantic re-anchoring on every save.
- **Synchronous `os.write_entire_file` on drag:** blocks the interface thread on disk I/O and risks partial files on crash. Replaced by `trame:tasks` worker jobs + `fsx.write_atomic`.
- **Merging into `trame:debug`:** `trame:debug` is an ephemeral runtime inspector that never writes source files and compiles out with `TRAME_DEBUG_WINDOW=false`. `trame:designer` is an opt-in source-authoring tool that depends on `std:lang/lexer`, `std:lang/parser`, `std:crypto`, and `trame:fsx`.
