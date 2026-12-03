package tk_pty

// Linux: /dev/ptmx's primary end stays here; its secondary end, opened by TIOCGPTPEER (no path to look up between the
// open and the unlock, so no other process takes it), becomes the child's three ends and controlling terminal through
// process.tree_start_terminal, then closes here. A read waits on the primary end and on a wake pipe that stop writes:
// close alone does not wake a thread blocked in read.

import "core:os"
import "core:sys/linux"
import base "../base"
import process "../process"

@(private = "file") TIOCSWINSZ :: 0x5414
@(private = "file") TIOCSPTLCK :: 0x40045431
@(private = "file") TIOCGPTPEER :: 0x5441
@(private = "file") SIZE_MOST :: int(max(u16))

@(private)
Sys :: struct {
	primary: linux.Fd,
	wake:    [2]linux.Fd,   // stop writes one byte on [1]; a read that sees [0] readable returns 0
}

@(private = "file")
Winsize :: struct { rows, cols, x_pixels, y_pixels: u16 }

// Starts `o.command` on a new pseudo-terminal of o.cols by o.rows. A command not found is os.General_Error.Not_Exist;
// nothing is left open on an error. A blocking call.
start :: proc(o: Start_Options, loc := #caller_location) -> (p: ^Pty, err: Error) {
	base.blocking("pty.start", loc)
	if len(o.command) == 0 { return nil, os.General_Error.Invalid_Command }
	primary, oerr := linux.open("/dev/ptmx", {.RDWR, .NOCTTY, .CLOEXEC})
	if oerr != .NONE { return nil, os.Platform_Error(oerr) }
	ok := false
	defer if !ok { linux.close(primary) }
	unlock: i32 = 0
	if e := ioctl(primary, TIOCSPTLCK, uintptr(&unlock)); e != .NONE { return nil, os.Platform_Error(e) }
	flags := linux.Open_Flags{.RDWR, .NOCTTY, .CLOEXEC}
	secondary_raw := linux.ioctl(primary, TIOCGPTPEER, uintptr(transmute(u32)flags))
	if int(secondary_raw) < 0 { return nil, os.Platform_Error(linux.Errno(-int(secondary_raw))) }
	secondary := linux.Fd(secondary_raw)
	defer linux.close(secondary)
	if e := set_size(primary, o.cols, o.rows); e != .NONE { return nil, os.Platform_Error(e) }
	wake: [2]linux.Fd
	if e := linux.pipe2(&wake, {.CLOEXEC}); e != .NONE { return nil, os.Platform_Error(e) }
	tree, terr := process.tree_start_terminal({command = o.command, working_dir = o.dir, env = o.env}, uintptr(secondary), loc)
	if terr != nil {
		linux.close(wake[0]); linux.close(wake[1])
		return nil, terr
	}
	ok = true
	p = new(Pty)
	p^ = {tree = tree, sys = {primary = primary, wake = wake}}
	return p, nil
}

// What the child wrote, into `buf`: waits until there is some. 0 with no error: the child's terminal closed (it ended)
// or stop was called. A blocking call, on the reader's own thread.
read :: proc(p: ^Pty, buf: []u8, loc := #caller_location) -> (n: int, err: Error) {
	base.blocking("pty.read", loc)
	if len(buf) == 0 { return 0, nil }
	fds := [2]linux.Poll_Fd{{fd = p.sys.primary, events = {.IN}}, {fd = p.sys.wake[0], events = {.IN}}}
	for {
		_, pe := linux.poll(fds[:], -1)
		if pe == .EINTR { continue }
		if pe != .NONE { return 0, os.Platform_Error(pe) }
		if fds[1].revents != {} { return 0, nil }
		if fds[0].revents == {} { continue }
		r, e := linux.read(p.sys.primary, buf)
		#partial switch e {
		case .NONE:          return r, nil
		case .EINTR, .EAGAIN: continue
		// (every secondary end closed: the child and what it started are gone)
		case .EIO:           return 0, nil
		case:                return 0, os.Platform_Error(e)
		}
	}
}

// Writes `data` for the child, as typed bytes; returns how much went (all, unless an error). Waits while the
// terminal's input is full (a child that does not read). A blocking call, never on the interface's thread.
write :: proc(p: ^Pty, data: []u8, loc := #caller_location) -> (n: int, err: Error) {
	base.blocking("pty.write", loc)
	for n < len(data) {
		r, e := linux.write(p.sys.primary, data[n:])
		if e == .EINTR { continue }
		if e == .EIO { return n, os.General_Error.Broken_Pipe }
		if e != .NONE { return n, os.Platform_Error(e) }
		n += r
	}
	return n, nil
}

// The terminal's new size in cells; the kernel sends SIGWINCH to the child's foreground group. A blocking call.
resize :: proc(p: ^Pty, cols, rows: int, loc := #caller_location) -> Error {
	base.blocking("pty.resize", loc)
	if e := set_size(p.sys.primary, cols, rows); e != .NONE { return os.Platform_Error(e) }
	return nil
}

@(private)
sys_stop :: proc(p: ^Pty) {
	b := [1]u8{1}
	_, _ = linux.write(p.sys.wake[1], b[:])
}

@(private)
sys_release :: proc(p: ^Pty) {
	linux.close(p.sys.primary)
	linux.close(p.sys.wake[0])
	linux.close(p.sys.wake[1])
	p.sys = {}
}

@(private = "file")
set_size :: proc(fd: linux.Fd, cols, rows: int) -> linux.Errno {
	c, r := clamp_size(cols, rows, SIZE_MOST)
	ws := Winsize{rows = u16(r), cols = u16(c)}
	return ioctl(fd, TIOCSWINSZ, uintptr(&ws))
}

// (core:sys/linux's ioctl returns the raw result: a negative errno on an error)
@(private = "file")
ioctl :: proc(fd: linux.Fd, request: u32, arg: uintptr) -> linux.Errno {
	r := int(linux.ioctl(fd, request, arg))
	return r < 0 ? linux.Errno(-r) : .NONE
}