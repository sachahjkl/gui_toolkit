# Splitter, panes, accordion, reorderable lists (`src/ui/split.odin`, `src/ui/panes.odin`, `src/ui/reorder.odin`)

## `ui.splitter`

A handle between two panes. The app keeps the size of one pane, passes it by pointer and persists it when the
result says `finished`.

```odin
ui.next({width = ui.px(app.sidebar * ui.scale()), height = ui.fill()})
if ui.column(.Start, {}, "###sidebar") { ... }
r := ui.splitter("###side_split", .X, &app.sidebar, 140, 480, {default_size = 240, total = room_w, min_other = 240})
if r.finished { save_settings(app) }
```

`splitter(id, axis, &size, min, max, o) -> Splitter_Result`

- `axis`: `.X` is a vertical bar between side-by-side panes, `.Y` a horizontal bar between stacked panes. Its length
  fills the parent unless `next` says otherwise.
- `size` is in logical pixels by default; `o.unit` gives the frame pixels per unit (a pane's room in pixels makes
  `size` a fraction of it).
- Limits: `min` and `max` for the pane; with `o.total` (both panes, in units of `size`), the other pane keeps
  `o.min_other`. When the limits cross, the smaller one wins (`splitter_limits`). A size outside them at rest (the
  window shrank) is left alone: the app draws the pane clamped, and the user's size comes back when there is room.
- `o.after`: the pane sized is after the handle (right of it, below it); dragging towards it shrinks it.
- Double click, or Enter with the keyboard focus: back to `o.default_size` (none when 0).
- Keyboard: a Tab stop unless `o.no_keyboard`; the arrow keys of its axis move it by `o.step` (default 10 logical
  pixels; Ctrl: a fifth), Home and End go to the limits.
- Resize cursor over it and while it is held, even when the pointer runs ahead of it.
- Drawn as a rule along the middle of the grab area (`o.thickness` frame pixels, default 5 logical pixels), twice as
  thick and in the accent colour while hot, held or focused from the keyboard. Nothing animates: no frame at rest.
- `o.fill` paints the grab area (a pane's colour: the handle looks part of it); `o.line_at` puts the rule at its
  `Start` or `End` instead of its `Middle`, where it is the edge of the next pane: one line, not two side by side.
- `splitter_line(rect, at, th)` is where a handle of that rect draws its rule, and `splitter_line_width(scale)` its
  thickness at rest: what must line up with a rule takes its place from them, not from a computation of its own.
- `o.flush` makes the handle its rule alone: the panes meet at it, so their own rules and a selected row reach it,
  with no strip of the handle beside it. It is grabbed as wide as `thickness` all the same: its hit area
  (`Box.hit_outset`) reaches over the panes' edges, where nothing of theirs is clickable.
- Result: the signal (`dragging` while held), `changed` (the size changed this frame), `finished` (a drag, a reset or a
  key ended: persist now).

## `ui.accordion`

```odin
if ui.accordion("###net", "Network", &app.net_open) {
	ui.label("...")
}
```

A header (chevron and title) that folds the content built in the block. The block runs while the section is open or
still folding: the content is clipped to the animated height (`ACCORDION_RATE`, about 0.2 s; at once when animations
are off), and nothing is built once it is folded. No frame at rest. The header is a Tab stop: Enter or Space toggle it.
The open state is the app's (`open` is flipped on a click).

## A list reordered by dragging (`src/ui/reorder.odin`)

Tabs along a strip, rows in a sidebar, cards in a column: items `pitch` apart along X or Y, which the user drags to
another place while the others slide out of the way. The geometry is pure and independent of the axis:

| Procedure | |
|---|---|
| `reorder_item_size(avail, n, min, max)` | each item's size: an equal share between a minimum and a maximum (past the minimum the list scrolls) |
| `reorder_offset(offset, n, pitch, view, current, follow)` | the scroll in range, moved just enough to show the current item when it changed |
| `reorder_slot(pos, pitch, n)` | the slot a dragged item's middle is over |
| `reorder_slot_sized(pos, origin, gap, sizes, current, into = 0.5, hysteresis = 0)` | items of different sizes: the dragged item takes a neighbour's place once its edge is `into` of the neighbour inside it, `hysteresis` further; going back takes the same rule from the new order, so nothing swaps back and forth |
| `list_move(list, from, to, current)` | moves an element, returns where the current one went |
| `reorder_index_after(from, to, current)` | where the element at `current` is once `from` moved to `to` (`list_move`'s answer, without a list) |
| `reorder_edge_scroll(pos, size, view_off, view, limit, target)` | an item held past an edge of the view scrolls the list |
| `reorder_moved(delta, axis, across)` | how far a press moved, along the axis (and across it when leaving the list is a gesture of its own) |

The drag is the press's (`press_data`), on the item's box: the app keeps nothing, and the drag ends with the press (the
left button went up, the item's box went, the user left the window). An item is told by its box's key, which comes from
its list's box: two lists whose items share ids drag apart. `reorder_item_pos` is asked before the box is built, with the
key it will have (`key_from_string` of the list's box and the item's id string); `reorder_dragging` says whether that
item is dragged:

```odin
for item, i in app.items {
	slot := f32(i) * pitch - offset
	name := id_of(item)
	key := ui.key_from_string(area.key, name)   // (the item's box, before it is built)
	x, dragging := ui.reorder_item_pos(key, slot, ui.mouse_pos().x - area.rect.min.x, -offset, f32(n - 1) * pitch - offset)
	ui.next({fixed_x = x, width = ui.px(pitch), height = ui.pct(1)})
	sig := ui.signal(ui.build_box({.Clickable}, name))
	if sig.dragging {
		ui.reorder_begin(key, ui.reorder_moved(sig.drag_delta, .X, false), threshold, ui.mouse_pos().x - sig.drag_delta.x - area.rect.min.x, slot)
		if ui.reorder_dragging(key) {
			if to := ui.reorder_slot(x + offset, pitch, n); to != i { move_from, move_to = i, to }
		}
	}
}
if move_from >= 0 { app.current = ui.list_move(app.items[:], move_from, move_to, app.current) }
```

Items sit at their slot, animated when they move (`anim`, keyed by the item's box); the dragged one follows the pointer within
`lo .. hi` and slides back from there when released. Wren's tab strip and tab sidebar use it.

A list that moves only when the item is let go (its boxes known by index, `ui.tabs_ex`'s: `Tabs_Options.reorder`) has
three more:

| Procedure | |
|---|---|
| `reorder_cancel(item)` | ends the drag (Escape): the item slides back, the press drags nothing more |
| `reorder_dragged(item)` | the press on `item` started a drag, cancelled since or not: its release is no click |
| `reorder_released(item) -> (pos, dropped, ended)` | in the build of the release that ends a drag: where the item was held in the last build (`reorder_item_pos`), and whether it was dropped or cancelled. That build sees no press any more: `reorder_dragging` is false there |

Example: `examples/panes` (`tk build panes`). Tests: `tests/panes` (dragging within the limits, the pane after the
handle, double click, keys, no Tab stop, the animated height, the keyboard, what is drawn; the reorder geometry and a
drag through a build).

## Panes the user folds and places (`src/ui/panes.odin`)

Panels the user drags into stacks of tabs, splits and floating panels: [docking.md](docking.md) (its splits use `pane_split`).

A `Pane` is the app's: the pane's open size across each orientation (`size[.X]`, `size[.Y]`, logical pixels; 0: the
default), whether it is folded and where it goes (`place`: `.Auto`, `.Side`, `.Below`). The app keeps one per split and
saves it when `Pane_Options.on_save` is called (or the result says `finished`); `pane_format` / `pane_parse` make it one
line of text ("320 180 0 auto").

```odin
opts := ui.Pane_Options{side = .After, total = room_w, collapsible = true, title = "Styles", on_save = save_pane, user = app}
ui.next({width = ui.fill(), height = ui.fill()})
if ui.column(.Start, {}, "###tree") { ... }
r := ui.pane_split("###side_split", .X, &app.side, opts)
if r.size > 0 {
	ui.next({width = ui.px(r.size * ui.scale()), height = ui.fill()})
	if ui.column(.Start, {}, "###side") { ui.pane_toggle("###side_fold", .X, &app.side, opts); ... }
}
```

| Procedure | |
|---|---|
| `pane_split(id, axis, &pane, o) -> Pane_Result` | the handle; folded, the strip |
| `pane_extent(&pane, axis, o)` | the size to lay the pane out (0: folded), for a pane built before its handle |
| `pane_limits(o)` | its smallest and largest size |
| `pane_toggle(id, axis, &pane, o)` | a chevron button that folds the pane and brings it back (for a header) |
| `pane_axis(place, room_w, side_min)` | `.X` (at the side) or `.Y` (below); `.Auto`: at the side from `side_min` (default `PANE_SIDE_MIN_EM`) |
| `pane_place_menu(&pane)` | menu items Auto / At the side / Below |
| `menu_move_to(hosts, current)` | "Move to <host>" items for a tab that may go to another strip: the host chosen, or -1 |
| `pane_format(pane)`, `pane_parse(text)` | the pane as text, and back |

- Limits: from `o.min_size` (default `PANE_MIN_EM`, 3 em) to the room (`o.total`) less `o.min_other` (3 em):
  nearly all of it. Without `total`, no upper limit (`PANE_NO_LIMIT`).
- `o.side`: the pane is before the handle (left, top) or after it (right, bottom).
- Folding (`o.collapsible`): dragged under half its minimum (`PANE_SNAP_FRACTION`), a double click, Enter, the
  button. It keeps its size; dragged back past half the minimum within the same drag, it opens at the pointer. Not
  collapsible, a double click puts `o.default_size` back.
- Folded, the handle is a strip (`PANE_STRIP_EM`) along the edge with a chevron pointing where the pane comes from, and
  `o.title` as its tooltip: a click or Enter brings the pane back at its size, a drag pulls it out to the pointer.
- Keyboard: a Tab stop unless `o.no_keyboard`; the arrows of its axis move it by 10 logical pixels (Ctrl: 2), Home and
  End go to the limits, Enter folds and unfolds.
- Accessibility: a separator (`Splitter`) named `o.title`, the size as its value with its limits, `expanded` when
  collapsible; assistive technologies can set the value. The button is a Button named "Hide <title>" / "Show <title>".
- No frame at rest: nothing animates.

A program's side panes are views now ([views.md](views.md), "Panels"): `examples/panes` shows them. `pane_split` stays
for a split inside a program's own layout. Tests: `tests/panes/pane_split_test.odin` (from the minimum to all but the other side's,
folding by a drag, a double click, Enter and the button, the strip's click and pull, the keyboard, the save callback,
the text, the place, what the strip draws).

## A side panel that folds

`src/ui/side_panel.odin`. One mechanism for every side panel beside a content that folds to a rail: the views' side zones, the settings'
sidebar, a program's own split (a list beside its preview). Its intent: `src/md/features/side-panels.md`.

**The rule.** Open at its width, the panel folds when it leaves the content less than the content's least; it opens again
when the content would have its least plus `SIDE_FOLD_GAP_EM` (1 em). No window breakpoint: the room is the split's
own, so the rule is the same in a window and in a dialog. **A manual choice** (the fold button, a pull, a key of the
program's) holds until the room next crosses the threshold, either way; then the automatic state is back.

```odin
// what the program keeps and saves: its width, its fold ("folded narrow", "folded", "narrow", "")
app.side: ui.Side_Panel
o := ui.Side_Panel_Options{default_width = 280, min_width = 160, max_width = 600, rail = 44, content_min = 320, flush = true}
room := ui.parent_box().size.x                              // the split's width at the last layout
w, folded, crossed := ui.side_panel_begin(&app.side, room, o)
ui.next({width = ui.px(w), height = ui.fill(), axis = .Y})
if ui.column(id = "###list") {
	if ui.side_fold_button("###fold", folded, false, "Fold the list", "Open the list").clicked {
		_ = ui.side_fold_set(&app.side.fold, !folded)
		save(app)
	}
	if folded { list_rail(app) } else { list(app) }
}
h := ui.side_panel_handle("###split", &app.side, room, o)
if crossed || h.fold_changed || h.finished { save(app) }    // ui.side_fold_format(app.side.fold), app.side.width
ui.next({width = ui.fill(), height = ui.fill()})
if ui.column(.Start, {.Fits_Width}, "###preview") { preview(app) }
```

| Procedure | |
|---|---|
| `Side_Fold`, `side_fold_follow(&f, room, open, content_min, gap) -> crossed` | the state machine: two bits (`folded`, `narrow`); a crossing gives the automatic state |
| `side_fold_set(&f, folded) -> changed`, `side_fold_manual(f)` | a manual act; whether a manual choice shows (`folded != narrow`) |
| `side_fold_format(f)`, `side_fold_parse(text)` | the fold as words for a settings file, and back |
| `side_handle(id, folded, &size, rail, lo, hi, o) -> Side_Handle_Result` | the handle: open it resizes, folded it is the rail's edge; a drag under `max(rail + SIDE_PULL_EM, lo)` folds, past it opens at the pointer (`fold`, `fold_changed`) |
| `side_fold_button(id, folded, after, fold_label, open_label, hint = "")` | the panel icon that folds and opens (`PANEL_LEFT_CLOSE` / `OPEN`, `RIGHT` with `after`); `hint`: what else it does, after the label in its tooltip only |
| `Side_Panel`, `side_panel_begin`, `side_panel_handle` | the three above for a program's split, with the width it keeps (`Side_Panel_Options`: its unit, widths, rail, the content's least) |

- Put the fold button at the same pixel in both states (the start of the panel's first row): it stays under the pointer.
- The room is the whole split, never the content's width: the fold does not change it, so a fold never makes the next
  measure cross back. A room of 0 (the first frame) changes nothing.
- A restart keeps both bits: in a window of the same size the choice holds; on the other side of the threshold the
  first measure is a crossing.
- Tests: `tests/views/side_fold_test.odin` (the machine), `tests/views/panel_test.odin` (the side zones),
  `tests/prefs_page/sidebar_rail_test.odin` (the settings' rail).
