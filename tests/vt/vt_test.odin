// gt:vt on the real libghostty-vt: the layouts of vt.odin against the library's (a wrong one still links, then reads the
// wrong thing or writes past a struct), and the emulation as gt:term's source: the rows and their cells, a resize that
// wraps the rows again, the keys as Ghostty encodes them, the selection, the answers and the title it gives back.
//   odin run tools/run_tests -collection:gt=src -- vt   (tk build_native -features:text,vt first)
package vt_test

import "core:testing"
import "gt:draw"
import "gt:term"
import vt "gt:vt"

RED :: 0xcc3344ff

// What the callbacks were given.
Heard :: struct {
	sent:    [dynamic]u8,
	title:   string,
	resized: [3][2]int,   // cols and rows, the cell
	resizes: int,
}

@(private = "file")
callbacks :: proc(h: ^Heard) -> vt.Callbacks {
	return {
		user = h,
		send = proc(user: rawptr, bytes: string) { append(&(^Heard)(user).sent, bytes) },
		title = proc(user: rawptr, title: string) {
			h := (^Heard)(user)
			delete(h.title)
			h.title = clone(title)
		},
		resized = proc(user: rawptr, cols, rows: int, cell: [2]int) {
			h := (^Heard)(user)
			h.resized = {{cols, rows}, cell, {}}
			h.resizes += 1
		},
	}
}

@(private = "file")
clone :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

// A terminal and its grid, the program's colours with a red of its own.
Fixture :: struct {
	heard: Heard,
	t:     ^vt.Terminal,
	view:  term.View,
}

@(private = "file")
setup :: proc(f: ^Fixture, cols, rows: int) -> bool {
	colours := vt.Colours{foreground = 0xddddddff, background = 0x101010ff}
	colours.named = {0x000000ff, RED, 0x33aa33ff, 0xaaaa33ff, 0x3333aaff, 0xaa33aaff, 0x33aaaaff, 0xccccccff,
		0x555555ff, 0xff5555ff, 0x55ff55ff, 0xffff55ff, 0x5555ffff, 0xff55ffff, 0x55ffffff, 0xffffffff}
	f.t = vt.create(cols, rows, callbacks(&f.heard), colours)
	if f.t == nil { return false }
	term.init(&f.view, vt.source(f.t), cols, rows)
	return true
}

@(private = "file")
teardown :: proc(f: ^Fixture) {
	term.destroy(&f.view)
	vt.destroy(f.t)
	delete(f.heard.sent)
	delete(f.heard.title)
}

@(test)
what_goes_by_value_has_the_size_of_its_c_struct :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(vt.Vt_Style_Color), 4)
	testing.expect_value(t, size_of(vt.Vt_Style), 16)
	testing.expect_value(t, size_of(vt.Vt_Scroll), 24)
	testing.expect_value(t, size_of(vt.Vt_String), 16)
	testing.expect_value(t, size_of(vt.Vt_Codepoints), 24)
	testing.expect_value(t, size_of(vt.Vt_Scrollbar), 24)
	testing.expect_value(t, size_of(vt.Vt_Mouse_Size), 40)
	testing.expect_value(t, size_of(vt.Vt_Point), 24)
	testing.expect_value(t, offset_of(vt.Vt_Point, value), 8)
	testing.expect_value(t, size_of(vt.Vt_Grid_Ref), 16)
	testing.expect_value(t, size_of(vt.Vt_Selection), 40)   // (its header says so: its layout is frozen)
	testing.expect_value(t, size_of(vt.Vt_Row_Selection), 16)
	testing.expect_value(t, size_of(vt.Vt_Colors), 792)
	testing.expect_value(t, size_of(vt.Vt_Mode), 4)
}

// The rows reach the grid through the source: their text, and a cell's look (bold, the program's red).
@(test)
the_rows_and_a_cells_look_come_through_the_source :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, setup(&f, 20, 4), "a terminal (GT_VT)") { return }
	defer teardown(&f)
	vt.feed(f.t, "hello\r\n\x1b[1;31mred\x1b[0m")
	if !testing.expect(t, term.refresh(&f.view), "a picture") { return }
	testing.expect_value(t, term.row_text(&f.view, 0), "hello")
	testing.expect_value(t, term.row_text(&f.view, 1), "red")
	row := f.view.lines[1]
	if !testing.expect(t, len(row.runs) > 0, "a run") { return }
	testing.expect_value(t, string(row.text[row.runs[0].from:row.runs[0].to]), "red")
	testing.expect(t, row.runs[0].bold, "bold")
	testing.expect_value(t, row.runs[0].color, draw.hex(RED))
	testing.expect(t, !f.view.lines[0].runs[0].bold, "the first row is not bold")
	testing.expect_value(t, f.view.lines[0].runs[0].color, draw.hex(0xddddddff))
	testing.expect_value(t, f.view.picture.background, draw.hex(0x101010ff))
	c := f.view.picture.cursor
	testing.expect(t, c.shown && c.x == 3 && c.y == 1, "the cursor after the text")
}

// A line longer than the grid wraps; a wider grid takes it on one row again, and the program is told the new size.
@(test)
a_resize_wraps_the_rows_again :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, setup(&f, 10, 4), "a terminal (GT_VT)") { return }
	defer teardown(&f)
	vt.feed(f.t, "abcdefghijKLMNO")
	term.refresh(&f.view)
	testing.expect_value(t, term.row_text(&f.view, 0), "abcdefghij")
	testing.expect_value(t, term.row_text(&f.view, 1), "KLMNO")
	// (what the grid does once it rests at a new size)
	f.view.source.resize(f.view.source.data, 20, 4, {8, 16}, true)
	testing.expect_value(t, f.heard.resizes, 1)
	testing.expect_value(t, f.heard.resized[0], [2]int{20, 4})
	testing.expect_value(t, f.heard.resized[1], [2]int{8, 16})
	term.refresh(&f.view)
	testing.expect_value(t, term.row_text(&f.view, 0), "abcdefghijKLMNO")
	testing.expect_value(t, term.row_text(&f.view, 1), "")
	f.view.source.resize(f.view.source.data, 20, 4, {8, 16}, false)   // (the same size: nothing)
	testing.expect_value(t, f.heard.resizes, 1)
}

// What the child gets, byte for byte, through Ghostty's encoder, with the modes the child set.
@(test)
a_key_says_what_a_terminal_says :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, setup(&f, 20, 4), "a terminal (GT_VT)") { return }
	defer teardown(&f)
	testing.expect_value(t, term.encode_key(&f.view, {.Return, {}, false}), "\r")
	testing.expect_value(t, term.encode_key(&f.view, {.Up, {}, false}), "\x1b[A")
	testing.expect_value(t, term.encode_key(&f.view, {.C, {.Ctrl}, false}), "\x03")
	testing.expect_value(t, term.encode_key(&f.view, {.A, {}, false}), "")   // (its character comes by the Text event)
	vt.feed(f.t, "\x1b[?1h")   // (application cursor keys)
	testing.expect_value(t, term.encode_key(&f.view, {.Up, {}, false}), "\x1bOA")
	testing.expect_value(t, term.encode_key(&f.view, {.Return, {}, false}), "\r")
	// (what is typed goes to the child)
	f.view.source.write(f.view.source.data, "ls\r")
	testing.expect_value(t, string(f.heard.sent[:]), "ls\r")
}

@(test)
the_selection_is_read_as_text :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, setup(&f, 20, 4), "a terminal (GT_VT)") { return }
	defer teardown(&f)
	vt.feed(f.t, "hello world\r\nnext")
	term.refresh(&f.view)
	testing.expect(t, !term.has_selection(&f.view), "none yet")
	term.select_begin(&f.view, {6, 0})
	term.select_to(&f.view, {10, 0})
	testing.expect(t, term.has_selection(&f.view), "a selection")
	testing.expect_value(t, term.selection_text(&f.view), "world")
	term.refresh(&f.view)
	selected := false
	for fill in f.view.lines[0].fills { if fill.selected && fill.from == 6 && fill.to == 11 { selected = true } }
	testing.expect(t, selected, "its cells are drawn selected")
	text := vt.text(f.t)
	testing.expect(t, len(text) >= len("hello world\nnext") && text[:len("hello world")] == "hello world", text)
}

// A program that asks where the cursor is waits for the answer: it goes to the child through Callbacks.send. Its title
// comes through Callbacks.title.
@(test)
the_answers_and_the_title_reach_the_program :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, setup(&f, 20, 4), "a terminal (GT_VT)") { return }
	defer teardown(&f)
	vt.feed(f.t, "ab\x1b[6n")
	testing.expect_value(t, string(f.heard.sent[:]), "\x1b[1;3R")
	vt.feed(f.t, "\x1b]0;a title\x07")
	testing.expect_value(t, f.heard.title, "a title")
	testing.expect_value(t, vt.title(f.t), "a title")
}