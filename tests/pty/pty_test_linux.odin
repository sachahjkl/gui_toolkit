#+build linux
// gt:pty on Linux: a child that sees a terminal of the size given, a resize it sees, a stop that ends its whole tree,
// and a command that does not exist, which leaves nothing open.
//   odin run tools/run_tests -- pty
package pty_test

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:testing"
import "core:thread"
import "core:time"
import "gt:pty"

@(private = "file") BOUND :: 30 * time.Second
@(private = "file") END_BOUND_MS :: 15_000

// What a reader thread read so far, and whether read returned its end.
@(private = "file")
Reader :: struct {
	p:     ^pty.Pty,
	lock:  sync.Mutex,
	cond:  sync.Cond,
	text:  [dynamic]u8,
	ended: bool,
	th:    ^thread.Thread,
}

@(private = "file")
reader_start :: proc(p: ^pty.Pty) -> ^Reader {
	r := new(Reader)
	r.p = p
	r.th = thread.create_and_start_with_poly_data(r, proc(r: ^Reader) {
		buf: [4096]u8
		for {
			n, err := pty.read(r.p, buf[:])
			sync.lock(&r.lock)
			if n > 0 { append(&r.text, ..buf[:n]) }
			if n <= 0 || err != nil { r.ended = true }
			ended := r.ended
			sync.unlock(&r.lock)
			sync.cond_broadcast(&r.cond)
			if ended { return }
		}
	})
	return r
}

// Waits until the output holds `needle` (or, needle "", until read's end), BOUND at most.
@(private = "file")
reader_wait :: proc(r: ^Reader, needle: string) -> bool {
	deadline := time.tick_now()
	sync.lock(&r.lock)
	defer sync.unlock(&r.lock)
	for {
		if needle == "" ? r.ended : strings.contains(string(r.text[:]), needle) { return true }
		if needle != "" && r.ended { return false }
		left := BOUND - time.tick_since(deadline)
		if left <= 0 { return false }
		_ = sync.cond_wait_with_timeout(&r.cond, &r.lock, left)
	}
}

@(private = "file")
reader_text :: proc(r: ^Reader) -> string {
	sync.lock(&r.lock)
	defer sync.unlock(&r.lock)
	return strings.clone(string(r.text[:]), context.temp_allocator)
}

// Stops the child (the read returns), joins the reader, releases all.
@(private = "file")
finish :: proc(p: ^pty.Pty, r: ^Reader) {
	pty.stop(p)
	thread.join(r.th)
	thread.destroy(r.th)
	delete(r.text)
	free(r)
	pty.destroy(p)
}

@(test)
the_child_sees_a_terminal_of_the_size_given :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 2 * BOUND)
	p, err := pty.start({command = {"sh", "-c", `stty size; tty; printf "ok\n"`}, cols = 100, rows = 30})
	if !testing.expect(t, err == nil && p != nil, fmt.tprint(err)) { return }
	r := reader_start(p)
	defer finish(p, r)
	testing.expect(t, reader_wait(r, "ok"), "the child's ok")
	text := reader_text(r)
	testing.expectf(t, strings.contains(text, "30 100"), "the size in %q", text)
	testing.expectf(t, strings.contains(text, "/dev/pts/"), "the terminal in %q", text)
	testing.expectf(t, !strings.contains(text, "not a tty"), "a terminal in %q", text)
	testing.expect(t, reader_wait(r, ""), "read's end once the child ended")
	exited, code := pty.wait(p, END_BOUND_MS)
	testing.expect(t, exited && code == 0, fmt.tprint(exited, code))
}

@(test)
a_resize_reaches_the_child :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 2 * BOUND)
	p, err := pty.start({command = {"sh"}, cols = 80, rows = 24})
	if !testing.expect(t, err == nil && p != nil, fmt.tprint(err)) { return }
	r := reader_start(p)
	defer finish(p, r)
	testing.expect(t, pty.resize(p, 120, 40) == nil, "resize")
	_, werr := pty.write(p, transmute([]u8)string("stty size\n"))
	testing.expect(t, werr == nil, fmt.tprint(werr))
	testing.expectf(t, reader_wait(r, "40 120"), "the new size in %q", reader_text(r))
	_, werr = pty.write(p, transmute([]u8)string("exit 3\n"))
	testing.expect(t, werr == nil, fmt.tprint(werr))
	testing.expect(t, reader_wait(r, ""), "read's end once the shell left")
	exited, code := pty.wait(p, END_BOUND_MS)
	testing.expect(t, exited && code == 3, fmt.tprint(exited, code))
}

@(test)
stop_ends_the_childs_tree :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 2 * BOUND)
	p, err := pty.start({command = {"sh", "-c", `sleep 30 & echo "bg $!."; wait`}, cols = 80, rows = 24})
	if !testing.expect(t, err == nil && p != nil, fmt.tprint(err)) { return }
	r := reader_start(p)
	defer finish(p, r)
	if !testing.expect(t, reader_wait(r, "."), "the sleeper's pid") { return }
	text := reader_text(r)
	at := strings.index(text, "bg ")
	end := strings.index_byte(text[at:], '.')
	sleeper, ok := strconv.parse_int(text[at + 3:at + end])
	if !testing.expectf(t, ok, "a pid in %q", text) { return }
	child := p.tree.pid
	pty.stop(p)
	exited, _ := pty.wait(p, 0)
	testing.expect(t, exited, "the child ended within stop's bound")
	testing.expect(t, ends_within(child, END_BOUND_MS), "the child gone")
	testing.expect(t, ends_within(sleeper, END_BOUND_MS), "the background sleep gone")
	testing.expectf(t, group_members(child) == 0, "nothing left in group %d", child)
	testing.expect(t, reader_wait(r, ""), "stop wakes the read")
}

// tty and stty answer without a controlling terminal, and a shell takes the terminal it opens: sleep opens nothing,
// so only the start can have given it one.
@(test)
the_terminal_is_the_childs_controlling_one :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 2 * BOUND)
	p, err := pty.start({command = {"sleep", "30"}, cols = 80, rows = 24})
	if !testing.expect(t, err == nil && p != nil, fmt.tprint(err)) { return }
	defer pty.destroy(p)
	session, terminal := session_of(p.tree.pid)
	testing.expect_value(t, session, p.tree.pid)
	testing.expectf(t, terminal != 0, "a controlling terminal (tty_nr %d)", terminal)
}

@(test)
a_command_that_does_not_exist_leaves_nothing_open :: proc(t: ^testing.T) {
	before := open_descriptors()
	p, err := pty.start({command = {"gt-pty-test-no-such-command"}, cols = 80, rows = 24})
	testing.expect(t, err != nil && p == nil, fmt.tprint(err))
	testing.expect_value(t, open_descriptors(), before)
}

// Whether the process `pid` has ended (a zombie has), or ends within `ms`: its pidfd is readable then.
@(private = "file")
ends_within :: proc(pid: int, ms: i32) -> bool {
	fd, err := linux.pidfd_open(linux.Pid(pid), {})
	if err == .ESRCH { return true }
	if err != .NONE { return false }
	defer linux.close(linux.Fd(fd))
	fds := [1]linux.Poll_Fd{{fd = linux.Fd(fd), events = {.IN}}}
	for {
		n, e := linux.poll(fds[:], ms)
		if e == .EINTR { continue }
		return e == .NONE && n == 1
	}
}

// The processes of group `pgid` that still run (zombies left out: they have ended).
@(private = "file")
group_members :: proc(pgid: int) -> (count: int) {
	f, err := os.open("/proc")
	if err != nil { return -1 }
	defer os.close(f)
	entries, _ := os.read_dir(f, -1, context.temp_allocator)
	for e in entries {
		if _, is_pid := strconv.parse_int(e.name); !is_pid { continue }
		stat, rerr := os.read_entire_file(fmt.tprintf("/proc/%s/stat", e.name), context.temp_allocator)
		if rerr != nil { continue }
		text := string(stat)
		// (after the name: state, ppid, pgrp)
		fields := strings.fields(text[strings.last_index_byte(text, ')') + 1:], context.temp_allocator)
		if len(fields) < 3 || fields[0] == "Z" { continue }
		if g, _ := strconv.parse_int(fields[2]); g == pgid { count += 1 }
	}
	return
}

// The session of process `pid` and its controlling terminal's device (0: none).
@(private = "file")
session_of :: proc(pid: int) -> (session, terminal: int) {
	stat, err := os.read_entire_file(fmt.tprintf("/proc/%d/stat", pid), context.temp_allocator)
	if err != nil { return -1, 0 }
	text := string(stat)
	// (after the name: state, ppid, pgrp, session, tty_nr)
	fields := strings.fields(text[strings.last_index_byte(text, ')') + 1:], context.temp_allocator)
	if len(fields) < 5 { return -1, 0 }
	session, _ = strconv.parse_int(fields[3])
	terminal, _ = strconv.parse_int(fields[4])
	return
}

@(private = "file")
open_descriptors :: proc() -> int {
	f, err := os.open("/proc/self/fd")
	if err != nil { return -1 }
	defer os.close(f)
	entries, _ := os.read_dir(f, -1, context.temp_allocator)
	return len(entries)
}