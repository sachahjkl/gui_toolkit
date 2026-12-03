// Package terminal: a local terminal in one call per build. It joins gt:pty (the child on a pseudo-terminal), gt:vt
// (Ghostty's emulation) and gt:term (the grid): a program starts a shell or a command, builds its grid each frame and
// routes its events to it. Docs: docs/terminal.md. Intent: src/md/features/local-terminal.md.
//
//	t := terminal.start(&app.ui, {command = {"make"}, dir = folder, on_exit = done, user = &app})   // returns at once
//	terminal.build(t, style)                         // each frame: the grid, all the room it is given
//	terminal.event(t, e)                             // the keys to it when it has the keyboard, the pointer over it
//	terminal.destroy(t)                              // the child ends; the threads end on their own
//
// Every pty call blocks: none runs on the interface's thread. Its threads:
//
//	the start's chore (ui.task)   pty.start, then the three threads below; a failure comes back as Failed
//	the reader                    pty.read into the inbox, a post to feed it; at the child's end, its code, posted
//	the writer                    pty.write of the outbox (what is typed, pasted, the emulation's answers)
//	the keeper                    pty.resize once the grid rests, pty.stop; at destroy: stop, join the reader and the
//	                              writer, pty.destroy, then it ends (self-cleaning)
//
// The writer is apart from the keeper: a write waits while the child does not read, and the keeper must still stop it.
//
// Lifetime. The Terminal is the interface's: the emulation, the grid, the state the program reads; destroy frees it at
// once. What the threads touch is a Core on the heap, counted (atomics): the Terminal holds one reference, the start's
// chore one, each thread one, each post in flight one. The posts go through a ui.task_link, which outlives the State:
// a post whose State is gone is lost, and its lost releases its reference. Core.t is the way back to the Terminal: the
// interface's thread clears it at destroy, and every posted answer looks at it first. So a post that comes after destroy
// (output, the end, the start's answer) touches nothing freed, and the last reference frees the Core, on whichever
// thread lets it go. The reader's inbox is bounded (INBOX_MOST): a child that writes without end waits for the frames.
package tk_terminal

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
@(require) import "../ascii"   // (used only on Windows)
import "../platform"
import pty "../pty"
import "../term"
import "../ui"
import vt "../vt"

// What a terminal is doing. Starting -> Running -> Exited; Starting -> Failed (no child), or Exited (it ended at once).
State :: enum u8 {
	Starting,   // the start's chore has not answered
	Running,
	Exited,     // the child ended: exit_code. The grid stays, to read
	Failed,     // no child: failure says why
}

Options :: struct {
	command:    []string,    // the program and its arguments (nil: the user's shell: $SHELL or /bin/sh; Windows %COMSPEC% or cmd.exe)
	dir:        string,      // its working folder ("": this process's)
	env:        []string,    // NAME=value on top of this process's environment, which gets TERM and COLORTERM unless given here
	colours:    vt.Colours,
	scrollback: int,         // rows kept above the screen (0: vt.SCROLLBACK_DEFAULT)
	cols, rows: int,         // the size until the grid is laid out (0: 80 by 24)
	user:       rawptr,      // goes to each callback
	on_title:   proc(user: rawptr, title: string),   // the child set its title (read during the call)
	on_exit:    proc(user: rawptr, code: int),       // the child ended (once): its code, or 128 + the signal that ended it
	on_fail:    proc(user: rawptr, why: string),     // no child could start (once; read during the call)
}

// What the child is told it runs in, unless the program's env says otherwise.
TERM_DEFAULT :: "xterm-256color"
COLORTERM_DEFAULT :: "truecolor"
COLS_DEFAULT :: 80
ROWS_DEFAULT :: 24
// Bytes read from the child and not fed yet: beyond, the reader waits for a frame (a child that writes without end
// fills no memory).
INBOX_MOST :: 1 << 20
// What one read takes at most.
READ_CHUNK :: 64 * 1024

Terminal :: struct {
	options:   Options,       // the callbacks (the command, dir and env went to the Core)
	state:     State,
	code:      int,           // Exited's
	why:       string,        // Failed's
	pid:       int,           // the child's, once Running (0 before)
	emulation: ^vt.Terminal,  // nil: GT_VT is off
	view:      term.View,
	core:      ^Core,
	allocator: runtime.Allocator,
	// Where it was last built (a Group reads them): a grid not built in a build has neither the keys nor the pointer
	group:     ^Group,
	shown:     bool,          // built since the group's begin
	built_in:  ^ui.State,     // the window it was built in last
}

// What the threads and the posts share with the interface. Its memory is the heap's: the last reference frees it on
// any thread.
Core :: struct {
	refs:        int,            // (atomic)
	t:           ^Terminal,      // the interface's thread only: nil once destroyed
	link:        ^ui.Task_Box,   // to the interface's thread (ui.task_link), past the State's end
	command:     []string,       // the start's (copies)
	dir:         string,
	env:         []string,
	lock:        sync.Mutex,     // guards what follows
	work:        sync.Cond,      // the writer and the keeper wait on it
	room:        sync.Cond,      // the reader waits on it while the inbox is full
	closing:     bool,           // destroy: everything ends
	stop_asked:  bool,
	started:     bool,           // the threads run (set by the start's chore)
	p:           ^pty.Pty,
	reader:      ^thread.Thread,
	writer:      ^thread.Thread,
	outbox:      [dynamic]u8,    // for the child
	size:        [2]int,         // the grid's, as it rests
	size_sent:   [2]int,         // the keeper's, as it takes it
	size_told:   [2]int,         // the child's, once its pseudo-terminal has it
	inbox:       [dynamic]u8,    // from the child, not fed yet
	wake_posted: bool,           // a post to feed the inbox is in flight
	why:         string,         // the start's failure
	pid:         int,
	code:        int,            // the child's end
	feeding:     [dynamic]u8,    // the interface's: the inbox, swapped out to be fed without the lock
	resizes:     int,            // (atomic) the sizes the child was told: what a test counts
}

// The Cores not yet freed: a child, a thread or a post of a terminal still ends (atomic).
@(private = "file") live_cores: int

// Starts `o.command` (nil: the user's shell) on a pseudo-terminal, on a chore: returns at once, Starting. Call it on the
// interface's thread of `s`. Without the emulation (vt.AVAILABLE false) it is Failed at once.
start :: proc(s: ^ui.State, o: Options, allocator := context.allocator) -> ^Terminal {
	t := new(Terminal, allocator)
	t.allocator = allocator
	t.options = o
	t.options.command, t.options.dir, t.options.env = nil, "", nil
	cols := o.cols > 0 ? o.cols : COLS_DEFAULT
	rows := o.rows > 0 ? o.rows : ROWS_DEFAULT
	c := core_new()
	c.t, c.size, c.size_sent = t, {cols, rows}, {cols, rows}
	t.core = c
	callbacks := vt.Callbacks{user = c, send = on_send, title = on_title, resized = on_resized}
	t.emulation = vt.create(cols, rows, callbacks, o.colours, o.scrollback > 0 ? o.scrollback : vt.SCROLLBACK_DEFAULT, allocator)
	term.init(&t.view, vt.source(t.emulation), cols, rows, allocator)
	if t.emulation == nil {
		fail(t, "this program has no terminal emulation (built without GT_VT)")
		return t
	}
	heap := runtime.heap_allocator()
	c.command = make([]string, len(o.command), heap)
	for a, i in o.command { c.command[i] = strings.clone(a, heap) }
	c.dir = strings.clone(o.dir, heap)
	c.env = make([]string, len(o.env), heap)
	for e, i in o.env { c.env[i] = strings.clone(e, heap) }
	c.link = ui.task_link(s)
	sync.atomic_add(&c.refs, 1)   // (the chore's)
	ui.task(s, start_work, start_done, c, core_lost)
	return t
}

// The grid, all the room it is given (term.build): its box is "###term_box", the zoom zone showing `zoom_key`. What the
// child wrote is fed before the build, when the posts run.
build :: proc(t: ^Terminal, style: term.Style, take_focus := false, zoom_key := "") -> (box: ^ui.Box, sig: ui.Signal) {
	box, sig = term.build(&t.view, style, take_focus, zoom_key)
	t.shown, t.built_in = true, ui.current_state()
	// (a paste asked by the group's Ctrl+Shift+V: the clipboard's owner may answer a build later)
	if a, ok := ui.paste_answer(t.view.box, {.Text}); ok { term.paste(&t.view, a.text) }
	if g := t.group; g != nil {
		if ui.focus_key() == t.view.box && t.view.box != 0 { g.focused = t } else if g.focused == t { g.focused = nil }
	}
	return
}

// One event for the grid (term.event): the keys when it has the keyboard, the pointer over it or holding a press. The
// Outcome says what is the program's (the clipboard, a menu).
event :: proc(t: ^Terminal, e: platform.Event) -> term.Outcome { return term.event(&t.view, e) }

// Bytes for the child, as they are (nothing once destroyed or ended: dropped).
write :: proc(t: ^Terminal, bytes: string) { on_send(t.core, bytes) }

// Text pasted: in brackets when the child asks for them (term.paste).
paste :: proc(t: ^Terminal, text: string) { term.paste(&t.view, text) }

// Ends the child and what it started; the grid stays, to read. The state becomes Exited when its end comes back.
stop :: proc(t: ^Terminal) {
	c := t.core
	sync.lock(&c.lock)
	c.stop_asked = true
	sync.cond_broadcast(&c.work)
	sync.unlock(&c.lock)
}

// Frees the terminal at once: its child ends, its threads end on their own and free what they hold. Call it on the
// interface's thread, out of a build (the last build's box still points to the grid until the next).
destroy :: proc(t: ^Terminal) {
	if t == nil { return }
	if t.group != nil { group_remove(t.group, t) }
	c := t.core
	c.t = nil
	sync.lock(&c.lock)
	c.closing = true
	sync.cond_broadcast(&c.work)
	sync.cond_broadcast(&c.room)
	sync.unlock(&c.lock)
	core_release(c)
	term.destroy(&t.view)
	vt.destroy(t.emulation, t.allocator)
	delete(t.why, t.allocator)
	free(t, t.allocator)
}

state :: proc(t: ^Terminal) -> State { return t.state }

// The child's code once Exited: its exit code, or 128 + the signal that ended it.
exit_code :: proc(t: ^Terminal) -> int { return t.code }

// Why it is Failed ("" otherwise).
failure :: proc(t: ^Terminal) -> string { return t.why }

// The child's process id once Running (0 before, and when Failed).
pid :: proc(t: ^Terminal) -> int { return t.pid }

// The title the child set last ("": none). Valid until the next frame.
title :: proc(t: ^Terminal) -> string { return vt.title(t.emulation) }

// The screen and its scrollback as the child wrote them (a line the grid wrapped is one line): what a program searches.
text :: proc(t: ^Terminal, allocator := context.temp_allocator) -> string { return vt.text(t.emulation, allocator) }

// Row `y` of the rows shown (0: the top), as last drawn (term.row_text). The whole scrollback: text.
row_text :: proc(t: ^Terminal, y: int, allocator := context.temp_allocator) -> string {
	return term.row_text(&t.view, y, allocator)
}

// The grid, for what this package does not wrap (select_all, zoom_set, recolour, the scrollbar).
view :: proc(t: ^Terminal) -> ^term.View { return &t.view }

// The program's colours (a new theme).
recolour :: proc(t: ^Terminal, colours: vt.Colours) {
	vt.recolour(t.emulation, colours)
	term.recolour(&t.view)
}

// How many terminals still end: a child, a thread or a post that holds their shared part. A program's end (a test) may
// wait, with a bound, until it is 0.
live :: proc() -> int { return sync.atomic_load(&live_cores) }

////////////////////////////////
// The interface's side

@(private = "file")
fail :: proc(t: ^Terminal, why: string) {
	t.state = .Failed
	t.why = strings.clone(why, t.allocator)
	if t.options.on_fail != nil { t.options.on_fail(t.options.user, t.why) }
}

// The emulation's bytes for the child: what is typed, pasted, the mouse, its answers.
@(private = "file")
on_send :: proc(user: rawptr, bytes: string) {
	c := (^Core)(user)
	if len(bytes) == 0 { return }
	sync.lock(&c.lock)
	if !c.closing {
		append(&c.outbox, ..transmute([]u8)bytes)
		sync.cond_broadcast(&c.work)
	}
	sync.unlock(&c.lock)
}

@(private = "file")
on_title :: proc(user: rawptr, title: string) {
	c := (^Core)(user)
	if t := c.t; t != nil && t.options.on_title != nil { t.options.on_title(t.options.user, title) }
}

// The grid rests at a new size (gt:term says it once): the keeper tells the child.
@(private = "file")
on_resized :: proc(user: rawptr, cols, rows: int, cell: [2]int) {
	c := (^Core)(user)
	sync.lock(&c.lock)
	c.size = {cols, rows}
	sync.cond_broadcast(&c.work)
	sync.unlock(&c.lock)
}

@(private = "file")
start_done :: proc(d: rawptr, word: u64) {
	c := (^Core)(d)
	defer core_release(c)
	t := c.t
	if t == nil { return }
	if !c.started {
		fail(t, c.why)
		return
	}
	t.pid = c.pid
	if t.state == .Starting { t.state = .Running }   // (the end may have come first)
}

// What came from the child goes to the emulation; the post's frame draws it.
@(private = "file")
output_done :: proc(d: rawptr, word: u64) {
	c := (^Core)(d)
	defer core_release(c)
	feed(c)
}

@(private = "file")
exit_done :: proc(d: rawptr, word: u64) {
	c := (^Core)(d)
	defer core_release(c)
	feed(c)
	t := c.t
	if t == nil { return }
	sync.lock(&c.lock)
	code := c.code
	sync.unlock(&c.lock)
	t.state, t.code, t.pid = .Exited, code, c.pid
	if t.options.on_exit != nil { t.options.on_exit(t.options.user, code) }
}

@(private = "file")
feed :: proc(c: ^Core) {
	t := c.t
	if t == nil { return }
	sync.lock(&c.lock)
	c.inbox, c.feeding = c.feeding, c.inbox
	c.wake_posted = false
	sync.cond_broadcast(&c.room)
	sync.unlock(&c.lock)
	vt.feed(t.emulation, string(c.feeding[:]))
	clear(&c.feeding)
}

////////////////////////////////
// The Core, shared

@(private = "file")
core_new :: proc() -> ^Core {
	context.allocator = runtime.heap_allocator()
	c := new(Core)
	c.refs = 1
	c.outbox = make([dynamic]u8)
	c.inbox = make([dynamic]u8)
	c.feeding = make([dynamic]u8)
	sync.atomic_add(&live_cores, 1)
	return c
}

@(private = "file")
core_release :: proc(c: ^Core) {
	if sync.atomic_sub(&c.refs, 1) != 1 { return }
	context.allocator = runtime.heap_allocator()
	for a in c.command { delete(a) }
	delete(c.command)
	delete(c.dir)
	for e in c.env { delete(e) }
	delete(c.env)
	delete(c.outbox)
	delete(c.inbox)
	delete(c.feeding)
	delete(c.why)
	ui.task_link_release(c.link)
	free(c)
	sync.atomic_sub(&live_cores, 1)
}

// A post or the start's answer that will never run (the State went): its reference goes.
@(private = "file")
core_lost :: proc(d: rawptr) { core_release((^Core)(d)) }

// `fn(c)` on the interface's thread, with a reference of its own.
@(private = "file")
core_post :: proc(c: ^Core, fn: ui.Post_Proc) {
	sync.atomic_add(&c.refs, 1)
	ui.task_link_post(c.link, fn, c, core_lost)
}

////////////////////////////////
// The threads

// On a chore: the child, then its threads. A destroy that came meanwhile ends the child here.
@(private = "file")
start_work :: proc(d: rawptr) {
	c := (^Core)(d)
	context.allocator = runtime.heap_allocator()
	sync.lock(&c.lock)
	closing, size := c.closing, c.size
	sync.unlock(&c.lock)
	if closing { return }
	command := c.command
	shell: [1]string
	if len(command) == 0 {
		shell[0] = user_shell()
		command = shell[:]
	}
	defer if len(c.command) == 0 { delete(shell[0]) }
	process, _ := os.environ(context.allocator)
	env := environment(process, c.env)
	p, err := pty.start({command = command, dir = c.dir, env = env, cols = size.x, rows = size.y})
	delete(env)
	for e in process { delete(e) }
	delete(process)
	if err != nil {
		if err == io.Error.Unsupported {
			c.why = strings.clone("no pseudo-terminal on this system")
		} else {
			c.why = fmt.aprintf("%s: %s", command[0], os.error_string(err))
		}
		return
	}
	sync.lock(&c.lock)
	closing = c.closing
	if !closing {
		c.p, c.size_sent, c.size_told, c.pid = p, size, size, p.tree.pid
		c.started = true
	}
	sync.unlock(&c.lock)
	if closing {
		pty.destroy(p)
		return
	}
	// (out of the lock: the interface's keys and sizes take it. A destroy from now on is the keeper's: it joins these)
	ctx := runtime.default_context()
	ctx.allocator = runtime.heap_allocator()
	sync.atomic_add(&c.refs, 3)
	c.reader = thread.create_and_start_with_data(c, reader_run, ctx)
	c.writer = thread.create_and_start_with_data(c, writer_run, ctx)
	thread.create_and_start_with_data(c, keeper_run, ctx, self_cleanup = true)
}

// The user's shell: $SHELL (Windows: %COMSPEC%), else the system's.
@(private = "file")
user_shell :: proc() -> string {
	when ODIN_OS == .Windows {
		if s, ok := os.lookup_env("COMSPEC", context.allocator); ok && s != "" { return s }
		return strings.clone("cmd.exe")
	} else {
		if s, ok := os.lookup_env("SHELL", context.allocator); ok && s != "" { return s }
		return strings.clone("/bin/sh")
	}
}

// The child's environment: this process's, less its TERM and COLORTERM (they describe the terminal this process runs
// in, not the emulation), then TERM_DEFAULT and COLORTERM_DEFAULT, then the program's on top. The strings are
// `process`'s and `extra`'s: delete the slice only.
@(private = "file")
environment :: proc(process, extra: []string) -> []string {
	out := make([dynamic]string, 0, len(process) + len(extra) + 2)
	given :: proc(list: []string, name: string) -> bool {
		for e in list { if same_name(env_name(e), name) { return true } }
		return false
	}
	for e in process {
		name := env_name(e)
		if same_name(name, "TERM") || same_name(name, "COLORTERM") || given(extra, name) { continue }
		append(&out, e)
	}
	if !given(extra, "TERM") { append(&out, "TERM=" + TERM_DEFAULT) }
	if !given(extra, "COLORTERM") { append(&out, "COLORTERM=" + COLORTERM_DEFAULT) }
	append(&out, ..extra)
	return out[:]
}

@(private = "file")
env_name :: proc(e: string) -> string {
	if i := strings.index_byte(e, '='); i > 0 { return e[:i] }   // (Windows' "=C:=C:\..." keeps its leading '=')
	return e
}

@(private = "file")
same_name :: proc(a, b: string) -> bool {
	when ODIN_OS == .Windows { return ascii.equal_fold(a, b) } else { return a == b }
}

// Reads the child until its end, into the inbox; one post at a time asks the interface to feed it. Then the child's
// code, posted.
@(private = "file")
reader_run :: proc(d: rawptr) {
	c := (^Core)(d)
	buf := make([]u8, READ_CHUNK)
	defer delete(buf)
	for {
		n, err := pty.read(c.p, buf)
		if n <= 0 || err != nil { break }
		sync.lock(&c.lock)
		for len(c.inbox) >= INBOX_MOST && !c.closing { sync.cond_wait(&c.room, &c.lock) }
		post := false
		if !c.closing {
			append(&c.inbox, ..buf[:n])
			post = !c.wake_posted
			c.wake_posted = true
		}
		sync.unlock(&c.lock)
		if post { core_post(c, output_done) }
	}
	_, code := pty.wait(c.p, -1)
	sync.lock(&c.lock)
	c.code = code
	sync.unlock(&c.lock)
	core_post(c, exit_done)
	core_release(c)
}

// Writes the outbox. A write waits while the child does not read: the keeper's stop ends it.
@(private = "file")
writer_run :: proc(d: rawptr) {
	c := (^Core)(d)
	mine := make([dynamic]u8)
	defer delete(mine)
	for {
		sync.lock(&c.lock)
		for !c.closing && len(c.outbox) == 0 { sync.cond_wait(&c.work, &c.lock) }
		if c.closing { sync.unlock(&c.lock); break }
		mine, c.outbox = c.outbox, mine
		sync.unlock(&c.lock)
		_, _ = pty.write(c.p, mine[:])   // (an error: the child is gone, and its end comes through the reader)
		clear(&mine)
	}
	core_release(c)
}

// The size at rest and stop; at destroy, the end of everything. It frees its own thread.
@(private = "file")
keeper_run :: proc(d: rawptr) {
	c := (^Core)(d)
	for {
		sync.lock(&c.lock)
		for !c.closing && !c.stop_asked && c.size == c.size_sent { sync.cond_wait(&c.work, &c.lock) }
		closing, stop := c.closing, c.stop_asked
		c.stop_asked = false
		size := c.size
		resize := size != c.size_sent
		c.size_sent = size
		sync.unlock(&c.lock)
		if closing { break }
		if stop { pty.stop(c.p) }
		if resize {
			_ = pty.resize(c.p, size.x, size.y)
			sync.atomic_add(&c.resizes, 1)
			sync.lock(&c.lock)
			c.size_told = size
			sync.unlock(&c.lock)
		}
	}
	pty.stop(c.p)               // (wakes the reader; a write that waits fails)
	thread.destroy(c.reader)    // (joins)
	thread.destroy(c.writer)
	pty.destroy(c.p)
	core_release(c)
}
////////////////////////////////
// A program's terminals and its windows' events

// The terminals of a program, and who has the keys and the pointer: each window's input hook gives its events to
// group_events before the interface sees them. The keys go to the grid with the keyboard, the pointer to the grid under
// it, and the rest of a press (its moves and its release) to the grid that took the press, wherever the pointer goes.
// A grid not built in its window's last build (its view closed, under another tab, in a folded stack) has neither.
Group :: struct {
	list:    [dynamic]^Terminal,
	focused: ^Terminal,   // the grid whose box has the keyboard
	pressed: ^Terminal,   // the grid that holds a press of the pointer
	// What the group cannot do alone: the menu of a grid at a point (a right click; nil: none)
	user:    rawptr,
	on_menu: proc(user: rawptr, t: ^Terminal, at: [2]f32),
}

group_add :: proc(g: ^Group, t: ^Terminal) {
	if t == nil || t.group == g { return }
	t.group = g
	append(&g.list, t)
}

// (destroy calls it)
group_remove :: proc(g: ^Group, t: ^Terminal) {
	for x, i in g.list { if x == t { ordered_remove(&g.list, i); break } }
	if g.focused == t { g.focused = nil }
	if g.pressed == t { g.pressed = nil }
	t.group = nil
}

group_destroy :: proc(g: ^Group) {
	for len(g.list) > 0 { destroy(g.list[len(g.list) - 1]) }
	delete(g.list)
	g^ = {}
}

// Before a window's build: what it shows is shown again only if it is built.
group_begin :: proc(g: ^Group, st: ^ui.State) {
	for t in g.list { if t.built_in == st { t.shown = false } }
}

// After a window's build (its late views too): a grid of it that was not built loses the keys and the press.
group_end :: proc(g: ^Group, st: ^ui.State) {
	if t := g.pressed; t != nil && t.built_in == st && (!t.shown || ui.active_key() != t.view.box) {
		term.press_end(&t.view)
		g.pressed = nil
	}
	if t := g.focused; t != nil && t.built_in == st && !t.shown { g.focused = nil }
}

// The grid of window `st` under `at` (nil: none).
group_at :: proc(g: ^Group, st: ^ui.State, at: [2]f32) -> ^Terminal {
	for t in g.list { if t.shown && t.built_in == st && term.contains(&t.view, at) { return t } }
	return nil
}

// A window's events, before its interface sees them: those a grid took are gone from the slice returned (`events`'s
// memory). Copy and paste are done here (the window's clipboard); a menu goes to on_menu.
group_events :: proc(g: ^Group, st: ^ui.State, events: []platform.Event) -> []platform.Event {
	keyboard := g.focused
	if keyboard != nil && (keyboard.built_in != st || len(st.menus) > 0) { keyboard = nil }
	pressed := g.pressed
	if pressed != nil && pressed.built_in != st { pressed = nil }
	// (a dialog or a menu opened over a grid's press: its release will not come to it)
	if pressed != nil && (len(st.modals_open) > 0 || len(st.menus) > 0) {
		term.press_end(&pressed.view)
		g.pressed, pressed = nil, nil
	}
	kept := 0
	for e in events {
		out := term.Outcome.Ignored
		t: ^Terminal
		#partial switch e.kind {
		case .Key_Press, .Key_Release, .Text:
			t = keyboard
			if t != nil { out = term.event(&t.view, e) }
		case .Scroll, .Mouse_Press:
			t = group_at(g, st, e.pos)
			if t == nil { break }
			out = term.event(&t.view, e)
			if t.view.press != .None && g.pressed != t {
				if g.pressed != nil { term.press_end(&g.pressed.view) }
				g.pressed, pressed = t, t
			}
		case .Mouse_Release, .Mouse_Move:
			t = pressed
			if t == nil { t = group_at(g, st, e.pos) }
			if t == nil { break }
			out = term.event(&t.view, e)
			if g.pressed == t && t.view.press == .None { g.pressed, pressed = nil, nil }
		}
		switch out {
		case .Ignored, .Taken:
		case .Copy:  platform.set_clipboard(st.window, term.selection_text(&t.view))
		case .Paste: ui.paste_request(t.view.box)
		case .Menu:  if g.on_menu != nil { g.on_menu(g.user, t, e.pos) }
		}
		if out == .Ignored {
			events[kept] = e
			kept += 1
		}
	}
	return events[:kept]
}
