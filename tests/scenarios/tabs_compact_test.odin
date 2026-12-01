package scenarios_test

// Tabs_Options.compact (src/md/features/tab-styles.md, The compact size): a Folder strip TAB_COMPACT_EM high, its words
// DENSE_FONT_SCALE of the page's, the chosen tab marked by an accent bar inside the strip and the line whole under every
// tab; the normal size's chosen tab covers the line, as before.

import "core:math"
import "core:testing"
import "gt:draw"
import "gt:testkit/session"
import "gt:testkit/unwatched"
import "gt:ui"

@(private = "file", rodata) COMPACT_TABS := [?]string{"Alpha", "Beta", "Gamma"}

@(private = "file")
Compact_Run :: struct {
	compact: bool,
	sel:     int,
	em:      f32,
}

@(private = "file")
compact_build :: proc(s: ^session.Session) {
	r := (^Compact_Run)(s.user)
	r.em = ui.font_size()
	ui.next({width = ui.fill(), height = ui.fill(), axis = .Y})
	if !ui.column(id = "###page") { return }
	ui.spacer(ui.px(20))
	ui.next({width = ui.fill(), height = ui.children_sum(), axis = .X})
	if !ui.row(id = "###margin") { return }
	ui.spacer(ui.px(20))
	if !r.compact { ui.next({height = ui.px(math.round(r.em * 2))}) }
	_ = ui.tabs_ex("###ctabs", COMPACT_TABS[:], nil, &r.sel, {compact = r.compact})
}

@(private = "file")
compact_start :: proc(t: ^testing.T, r: ^Compact_Run) -> ^session.Session {
	s := session.start(t, {size = {480, 160}, user = r, build = compact_build})
	session.move(s, {470, 150})   // (the pointer on no tab)
	session.wait_idle(s)
	return s
}

@(test)
compact_tabs_are_a_slim_strip_with_a_whole_line :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Compact_Run{compact = true}
	s := compact_start(t, &r)
	strip, chosen, other := session.find(s, "ctabs"), session.find(s, "ctabs_0"), session.find(s, "ctabs_1")
	if strip == nil || chosen == nil || other == nil { testing.expect(t, false, "the strip and its tabs"); return }
	testing.expectf(t, abs((strip.rect.max.y - strip.rect.min.y) - math.round(ui.TAB_COMPACT_EM * r.em)) < 0.5, "TAB_COMPACT_EM high: %v", strip.rect)
	testing.expectf(t, chosen.rect.max.y - chosen.rect.min.y == strip.rect.max.y - strip.rect.min.y, "no tab taller than the strip: %v", chosen.rect)
	// its words in the dense size, as drawn
	marks: [dynamic]draw.Text_Mark
	defer delete(marks)
	dc := session.draw_context(s)
	dc.text_marks = &marks
	session.frame(s)
	dc.text_marks = nil
	if testing.expect(t, len(marks) > 0, "its words drawn") {
		testing.expectf(t, marks[0].size == math.round(r.em * ui.DENSE_FONT_SCALE), "the words %v px, the page's %v", marks[0].size, r.em)
	}
	img := session.capture(s)
	x0, x1 := int(session.center(chosen).x), int(other.rect.min.x) + 3
	line := int(math.round(strip.rect.max.y)) - 1
	ground := session.pixel(img, x1, line - 4)
	testing.expectf(t, !session.near(session.pixel(img, x1, line), ground, 2), "a line under an unchosen tab: %v, the ground %v", session.pixel(img, x1, line), ground)
	testing.expectf(t, session.near(session.pixel(img, x0, line), session.pixel(img, x1, line), 2), "the line whole under the chosen tab: %v and %v",
		session.pixel(img, x0, line), session.pixel(img, x1, line))
	testing.expectf(t, !session.near(session.pixel(img, x0, line - 1), ground, 2), "the chosen tab's bar inside the strip, on the line: %v", session.pixel(img, x0, line - 1))
})}

// The normal size is as it was: the chosen Folder tab covers the line under it.
@(test)
normal_folder_tabs_keep_their_joined_tab :: proc(t: ^testing.T) { unwatched.run(t, proc(t: ^testing.T) {
	r := Compact_Run{}
	s := compact_start(t, &r)
	strip, chosen, other := session.find(s, "ctabs"), session.find(s, "ctabs_0"), session.find(s, "ctabs_1")
	if strip == nil || chosen == nil || other == nil { testing.expect(t, false, "the strip and its tabs"); return }
	img := session.capture(s)
	x0, x1 := int(session.center(chosen).x), int(other.rect.min.x) + 3
	line := int(math.round(strip.rect.max.y)) - 1
	testing.expectf(t, !session.near(session.pixel(img, x0, line), session.pixel(img, x1, line), 2), "no line under the chosen tab: %v, the line %v",
		session.pixel(img, x0, line), session.pixel(img, x1, line))
})}
