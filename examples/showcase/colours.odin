package showcase

// The colours scene: the colour picker in its three looks side by side, each on a colour of its own. The pro look edits
// OKLCH; its recent colours start with those a program would have saved, and "Use" puts its colour first in them.
//   build/showcase --scene=colours

import "core:fmt"
import "core:math"
import lucide "gt:lucide"
import "gt:ui"

Colours_Demo :: struct {
	picks: [ui.Color_Picker_Look]ui.Color_Pick,
}

@(private = "file", rodata)
LOOK_TITLES := [ui.Color_Picker_Look]string{.Square = "Square", .Wheel = "Wheel", .Pro = "Pro"}

@(private = "file", rodata)
LOOK_ICONS := [ui.Color_Picker_Look]string{.Square = lucide.SQUARE, .Wheel = lucide.DISC, .Pro = lucide.SLIDERS_HORIZONTAL}

// Where each look starts: the accent of the values scene, a blue, a violet a little transparent.
@(private = "file", rodata)
LOOK_STARTS := [ui.Color_Picker_Look]ui.Srgba{.Square = {0.91, 0.455, 0.231, 1}, .Wheel = {0.25, 0.55, 0.95, 1}, .Pro = {0.55, 0.36, 0.86, 0.85}}

// The recent colours a program would have saved.
@(private = "file", rodata)
SAVED := [?]ui.Srgba{{0.91, 0.455, 0.231, 1}, {0.16, 0.66, 0.52, 1}, {0.95, 0.77, 0.2, 1}, {0.86, 0.24, 0.36, 1}, {0.2, 0.2, 0.24, 1}, {0.4, 0.62, 1, 0.6}}

colours_demo_init :: proc(app: ^App) {
	for &cp, look in app.colours.picks { ui.color_pick_set(&cp, LOOK_STARTS[look], {format = look == .Pro ? .Oklch : .Hex}) }
	pro := &app.colours.picks[.Pro]
	pro.model = .Oklch
	ui.color_pick_recent_set(pro, SAVED[:])
}

colours_demo_close :: proc(app: ^App) {
	for &cp in app.colours.picks { ui.color_pick_destroy(&cp) }
}

colours_build :: proc(app: ^App, em: f32) {
	heading("Colours", "ui.color_picker in its three looks: a square of saturation and value, a disc of hue and saturation, and a track and a number for each component of a model. In the text, Up and Down step the component at the caret.", em)
	gap := math.round(em * ui.ITEM_GAP)
	// (the cards at the top of their line: their titles on one line)
	if ui.flow({gap, gap}, "###colour_looks", items = .Start) {
		for look in ui.Color_Picker_Look {
			cp := &app.colours.picks[look]
			// (the card's content is the picker: its width, the card's insets and its edges)
			edge := max(1, math.round(ui.scale()))
			ui.next({width = ui.px(ui.color_picker_width(look) + 2 * math.round(em * ui.CARD_PAD) + 2 * edge), height = ui.children_sum(), axis = .Y})
			if ui.column(id = fmt.tprintf("###look_%v", look)) {
				if ui.card(LOOK_TITLES[look], LOOK_ICONS[look]) {
					ui.color_picker("###picker", cp, look = look)
					if look == .Pro {
						ui.space(ui.LINE_GAP)
						if ui.button("###use", "Use", lucide.CHECK).clicked { ui.color_pick_keep(cp) }
					}
				}
			}
		}
	}
}
