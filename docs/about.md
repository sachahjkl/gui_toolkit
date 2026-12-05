# About modal

`ui.about_modal` (`src/ui/about.fm`) displays a standard About dialog for any application built with Trame. The design notes live in [src/md/features/about-modal.md](../src/md/features/about-modal.md).

## Usage

```formula
ui.about_modal("about", &app.about_open, {
	name         = "Plume",
	version      = "0.15.0",
	tagline      = "A focused writing workspace",
	licence      = "MIT",
	copyright    = "© 2026 Froment Software",
	icon         = lucide.FEATHER,
	on_whats_new = proc(user: rawptr) { open_whats_new((^App)(user)) },
	website_url  = "https://froment.software",
	releases_url = "https://froment.software/plume/changelog/",
	user         = app,
})
```

## API

| Symbol | Role |
|---|---|
| `ui.about_modal(id, showing, info)` | Displays the modal while `showing^` is true. Users can close it with Escape, the Close button, the corner cross, or a click on the backdrop. |
| `ui.About_Info` | Holds application metadata: `name`, `version`, `tagline`, `licence`, `copyright`, `logo` (`render.Texture`), `logo_draw`, `logo_user`, `icon`, `icon_font`, `on_whats_new`, `website_url`, `releases_url`, `links`, `diagnostics`, `on_link`, and `user`. |
| `ui.About_Link` | Describes a link button with `label`, `url`, and optional `icon` (defaults to `lucide.EXTERNAL_LINK`). Activates through `on_link` or `ui.open(url, .Url)`. |
| `ui.about_version_text(info)` | Formats the single-line version string copied by the "Copy version" button. |
| `ui.about_diagnostics_text(info)` | Formats the multi-line diagnostics text copied by "Copy diagnostics", including the program version, `ui.VERSION`, compiler version, OS, licence, and `info.diagnostics`. |

When resolving the logo to display, `ui.about_modal` checks `logo_draw`, then `logo`, then the logo registered on `ui.State` via `ui.set_logo`, and finally the glyph `icon`. Setting `diagnostics` to a non-empty string enables the "Copy diagnostics" button.

## Application logo

Call `ui.set_logo(state, files)` once at startup with the PNG buffers of your desktop icons at each size. Trame decodes those PNG buffers on a background worker thread so startup never blocks the interface thread.

Call `ui.logo(id, side)` to draw the logo inside a square box of `side` pixels, for example in a title bar. The widget selects the smallest decoded image that covers the requested box size and reserves layout space until decoding finishes. `ui.logo_ready(state)` reports whether the decoded textures are ready.

```formula
ui.set_logo(&app.main.state, {ICON_PNGS[2].png, ICON_PNGS[4].png, ICON_PNGS[6].png})
if ui.title_bar("###bar") {
	ui.logo("logo", math.round(em * 1.2))
	// ...
}
```
