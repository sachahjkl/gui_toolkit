#+build linux
// gt:terminal on Linux, in a session: a command's output and its end, a shell typed into, the size the child is told
// (once, after a drag rests), destroy while the child writes and before its start answered, the child's TERM, a
// command that does not exist.
//   odin run tools/run_tests -collection:gt=src -- terminal   (tk build_native -features:text,vt first)
package terminal_test

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "gt:terminal"
import "gt:testkit/session"
import "gt:ui"

// What a test's application holds: the terminal, its box's size, what its callbacks heard.
@(private = "file")
Fixture :: struct {
	t:     ^terminal.Terminal,
	size:  [2]f32,
	exits: int,
	code:  int,
	fails: int,
}

@(private = "file")
build :: proc(s: ^session.Session) {
	f := (^Fixture)(s.user)
	if f.t == nil { return }
	ui.next({width = ui.px(f.size.x), height = ui.px(f.size.y)})
	if ui.column(id = "###holder") {
		terminal.build(f.t, {fonts = &s.own.fonts, font = s.own.mono_font, font_bold = s.own.mono_font, font_size = 14,
			pad = 4, background = {0, 0, 0, 1}, selection = {0.2, 0.4, 0.8, 1}, faint = 0.5, cursor_alpha = 1})
	}
}

@(private = "file")
open :: proc(t: ^testing.T, f: ^Fixture, o: terminal.Options) -> ^session.Session {
	s := session.start(t, {user = f, size = {900, 500}, build = build})
	f.size = {640, 240}
	o := o
	o.user = f
	o.on_exit = proc(user: rawptr, code: int) {
		f := (^Fixture)(user)
		f.exits += 1
		f.code = code
	}
	o.on_fail = proc(user: rawptr, why: string) { (^Fixture)(user).fails += 1 }
	f.t = terminal.start(s.state, o)
	return s
}

// The terminal destroyed, then everything it started gone: its Core freed (its threads and posts ended).
@(private = "file")
finish :: proc(s: ^session.Session, f: ^Fixture) {
	terminal.destroy(f.t)
	f.t = nil
	session.wait_until(s, proc(s: ^session.Session) -> bool { return terminal.live() == 0 }, "the terminal's threads and posts to end")
}

// Whether one of the rows shown holds `text`.
@(private = "file")
rows_hold :: proc(f: ^Fixture, text: string) -> bool {
	v := terminal.view(f.t)
	for y in 0 ..< v.rows {
		if strings.contains(terminal.row_text(f.t, y), text) { return true }
	}
	return false
}

@(private = "file")
Wanted :: struct { f: ^Fixture, text: string }

@(private = "file")
wait_rows :: proc(s: ^session.Session, f: ^Fixture, text: string, loc := #caller_location) {
	session.wait_until(s, Wanted{f, text}, proc(s: ^session.Session, w: Wanted) -> bool { return rows_hold(w.f, w.text) },
		fmt.tprintf("the rows to hold %q", text), loc = loc)
}

@(private = "file")
wait_state :: proc(s: ^session.Session, f: ^Fixture, want: terminal.State, loc := #caller_location) {
	Want :: struct { f: ^Fixture, state: terminal.State }
	session.wait_until(s, Want{f, want}, proc(s: ^session.Session, w: Want) -> bool { return terminal.state(w.f.t) == w.state },
		fmt.tprintf("the state %v", want), loc = loc)
}

// Typed as a person types: each character a Text event, then Enter.
@(private = "file")
type_line :: proc(f: ^Fixture, line: string) {
	for r in line { terminal.event(f.t, {kind = .Text, text = r}) }
	terminal.event(f.t, {kind = .Key_Press, key = .Return})
	terminal.event(f.t, {kind = .Key_Release, key = .Return})
}

// The size the child's pseudo-terminal has now.
@(private = "file")
size_told :: proc(f: ^Fixture) -> [2]int {
	c := f.t.core
	sync.lock(&c.lock)
	defer sync.unlock(&c.lock)
	return c.size_told
}

@(private = "file")
wait_told_grid :: proc(s: ^session.Session, f: ^Fixture, loc := #caller_location) {
	session.wait_until(s, f, proc(s: ^session.Session, f: ^Fixture) -> bool {
		v := terminal.view(f.t)
		return terminal.state(f.t) == .Running && v.fitted && size_told(f) == {v.cols, v.rows}
	}, "the child to be told the grid's size", loc = loc)
}

// Lines that are exactly `line`, in the screen and the scrollback.
@(private = "file")
count_lines :: proc(f: ^Fixture, line: string) -> (n: int) {
	text := terminal.text(f.t, context.allocator)
	defer delete(text)
	rest := text
	for l in strings.split_lines_iterator(&rest) { if strings.trim_right_space(l) == line { n += 1 } }
	return
}

@(test)
a_command_s_output_and_its_code_come_back :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"sh", "-c", "printf 'hello\\n'; exit 3"}})
	wait_state(s, f, .Exited)
	testing.expect_value(t, terminal.exit_code(f.t), 3)
	wait_rows(s, f, "hello")
	session.frames(s, 3)
	testing.expect_value(t, f.exits, 1)
	testing.expect_value(t, f.code, 3)
	testing.expect(t, terminal.pid(f.t) > 0, "the child's pid is known")
	finish(s, f)
}

@(test)
a_shell_runs_what_is_typed :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"sh"}})
	type_line(f, "echo $((6*7))")
	wait_rows(s, f, "42")
	testing.expect_value(t, terminal.state(f.t), terminal.State.Running)
	finish(s, f)
}

// The child knows the grid's size once it rests: stty answers its rows and columns.
@(test)
the_child_has_the_grid_s_size :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"sh"}})
	session.advance(s, 400)   // (the first size, at rest)
	wait_told_grid(s, f)
	v := terminal.view(f.t)
	testing.expect(t, v.cols != terminal.COLS_DEFAULT || v.rows != terminal.ROWS_DEFAULT, "the box makes another size than the start's")
	type_line(f, "stty size")
	wait_rows(s, f, fmt.tprintf("%d %d", v.rows, v.cols))
	finish(s, f)
}

// A box dragged through 30 sizes, a frame each: the child is told one size, the last, once the box rests (a shell
// paints its whole screen at each size). Its trap prints W for each SIGWINCH.
@(test)
a_drag_tells_the_child_one_size :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"sh", "-c", "trap 'echo W' WINCH; echo ready; while :; do sleep 0.05; done"}})
	wait_rows(s, f, "ready")
	session.advance(s, 400)
	wait_told_grid(s, f)
	before := sync.atomic_load(&f.t.core.resizes)
	session.wait_until(s, Wanted{f, ""}, proc(s: ^session.Session, w: Wanted) -> bool {
		return count_lines(w.f, "W") == sync.atomic_load(&w.f.t.core.resizes)
	}, "a W for each size told so far")
	ws := count_lines(f, "W")
	start := terminal.view(f.t).cols
	for i in 0 ..< 30 {
		f.size = {640 + f32(i) * 7.3, 240 - f32(i) * 3.1}
		session.frame(s)
	}
	testing.expect_value(t, sync.atomic_load(&f.t.core.resizes), before)
	session.advance(s, 400)
	wait_told_grid(s, f)
	testing.expect(t, terminal.view(f.t).cols != start, "the grid took the box's new size")
	testing.expect_value(t, sync.atomic_load(&f.t.core.resizes), before + 1)
	session.wait_until(s, Wanted{f, ""}, proc(s: ^session.Session, w: Wanted) -> bool {
		return count_lines(w.f, "W") >= sync.atomic_load(&w.f.t.core.resizes)
	}, "the W of the new size")
	testing.expect_value(t, count_lines(f, "W"), ws + 1)
	finish(s, f)
}

// The child writes without end: destroy ends it, its threads and its posts, and its process is gone.
@(test)
destroy_while_the_child_writes :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"yes"}})
	wait_rows(s, f, "y")
	pid := terminal.pid(f.t)
	testing.expect(t, pid > 0, "the child's pid is known")
	finish(s, f)
	session.wait_until(s, pid, proc(s: ^session.Session, pid: int) -> bool {
		return !os.exists(fmt.tprintf("/proc/%d", pid))
	}, "the child's process to be gone")
}

// Destroyed in the frame it started, before the start's chore answered: nothing crashes, nothing stays.
@(test)
destroy_before_the_start_answered :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"yes"}})
	testing.expect_value(t, terminal.state(f.t), terminal.State.Starting)
	finish(s, f)
	testing.expect_value(t, f.exits, 0)
}

// The child is told it runs in xterm-256color with true colours, unless the program says otherwise.
@(test)
the_child_s_term_is_the_emulation_s :: proc(t: ^testing.T) {
	for given in ([]string{"", "TERM=dumb"}) {
		f := new(Fixture)
		env: []string = given == "" ? nil : {given}
		s := open(t, f, {command = {"sh", "-c", "echo \"term:$TERM:$COLORTERM\""}, env = env})
		wait_state(s, f, .Exited)
		wait_rows(s, f, given == "" ? "term:xterm-256color:truecolor" : "term:dumb:truecolor")
		finish(s, f)
		free(f)
	}
}

@(test)
a_command_that_does_not_exist_fails :: proc(t: ^testing.T) {
	f := new(Fixture)
	defer free(f)
	s := open(t, f, {command = {"/nonexistent/command"}})
	wait_state(s, f, .Failed)
	testing.expect(t, strings.contains(terminal.failure(f.t), "/nonexistent/command"), "the failure names the command")
	testing.expect_value(t, f.fails, 1)
	finish(s, f)
}

