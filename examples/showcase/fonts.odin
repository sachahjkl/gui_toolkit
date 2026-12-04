package showcase

// The fonts scene: the monospace font's picker and its Features button, as every program's settings show them, over
// the showcase's own preferences: a family or a feature chosen here changes every monospace text of the window.
//   build/showcase --scene=fonts                  the picker and the specimen
//   build/showcase --scene=fonts --open           its list open, the card of the selected family beside it
//   build/showcase --scene=fonts --open --unit=features    the features open

import "core:fmt"
import "core:math"
import config "gt:config"
import lucide "gt:lucide"
import prefs_page "gt:prefs_page"
import "gt:ui"

Fonts_Demo :: struct {
	families: ui.Font_Families,
	picker:   ui.Font_Picker,
	features: ui.Font_Features_Picker,
	open:     bool,   // --open: the list opened once the scene is built
	feats:    bool,   // --unit=features: the features opened instead
}

fonts_demo_init :: proc(app: ^App, open, features: bool) {
	app.fonts_demo.open, app.fonts_demo.feats = open, features
}

fonts_demo_close :: proc(app: ^App) {
	d := &app.fonts_demo
	ui.font_picker_destroy(&d.picker)
	ui.font_features_destroy(&d.features)
	ui.font_families_destroy(&d.families)
}

fonts_build :: proc(app: ^App, em: f32) {
	d := &app.fonts_demo
	s := &app.main.state
	d.families.source = ui.text_font_source(s)
	if d.open && app.builds >= 2 {
		d.open = false
		if d.feats { d.features.open = true } else { ui.font_picker_open(&d.picker, &d.families) }
	}
	heading("Fonts", "The monospace font and its OpenType features: every program's settings show them so.", em)
	if ui.card("Monospace font", lucide.TYPE) {
		if ui.form_row("Monospace font") {
			ui.next({width = ui.children_sum(), height = ui.px(math.round(em * ui.CONTROL_HEIGHT_EM)), axis = .X, cross = .Center, gap = {math.round(em * ui.CONTROL_GAP), 0}})
			if ui.row(.Center, id = "###fonts_row") {
				value := config.string_of(&app.prefs, prefs_page.MONO_FONT_PREF)
				def := ui.program_text_face(s, .Mono)
				if v, chosen := ui.font_picker("###fonts_picker", &d.picker, &d.families, value, {default_face = def, monospace = true}).?; chosen {
					_ = config.set_from_string(&app.prefs, prefs_page.MONO_FONT_PREF, v, .User)
				}
				spec := config.string_of(&app.prefs, prefs_page.MONO_FEATURES_PREF)
				if v, chosen := ui.font_features_button("###fonts_features", &d.features, &d.families, ui.mono_font(), spec).?; chosen {
					_ = config.set_from_string(&app.prefs, prefs_page.MONO_FEATURES_PREF, v, .User)
				}
			}
		}
		ui.spacer(ui.px(math.round(em * ui.ITEM_GAP)))
		ui.next({width = ui.fill(), height = ui.children_sum(), axis = .Y})
		if ui.well("###fonts_specimen") {
			lines := [?]string{
				"Paper data 0O 1Il ← ↑ → ↓",
				"if state != .Ready && count <= 0 { return nil -> ok }",
				"A few warm words might welcome everyone.",
			}
			ui.spacer(ui.px(math.round(em * 0.5)))
			for line, i in lines {
				ui.next({width = ui.fill(), height = ui.children_sum(), axis = .X})
				if ui.row(id = fmt.tprintf("###fonts_line%d", i)) {
					ui.spacer(ui.px(math.round(em * 0.9)))
					ui.next({width = ui.fill(), font = ui.mono_font(), font_size = math.round(em * 1.05), text_pad = 0})
					ui.paragraph(fmt.tprintf("%s###t", line), selectable = false)
				}
			}
			ui.spacer(ui.px(math.round(em * 0.5)))
		}
	}
}
