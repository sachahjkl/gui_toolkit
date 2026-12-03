package tk_pty

// Windows: a pseudo console (ConPTY) between two pipes. This process writes the keys on one and reads the output on
// the other; the console's host holds their other ends. The host keeps its end of the output open after the child
// ends, so a watch on the child's process closes the console then: a read sees the pipe's end, as on Linux.

import "base:runtime"
import "core:os"
import "core:sync"
import win "core:sys/windows"
import base "../base"
import process "../process"

foreign import kernel32_pty "system:Kernel32.lib"

@(private = "file") HPCON :: win.HANDLE

@(default_calling_convention = "system", private = "file")
foreign kernel32_pty {
	CreatePseudoConsole :: proc(size: win.COORD, input, output: win.HANDLE, flags: win.DWORD, console: ^HPCON) -> win.HRESULT ---
	ResizePseudoConsole :: proc(console: HPCON, size: win.COORD) -> win.HRESULT ---
	ClosePseudoConsole :: proc(console: HPCON) ---
	RegisterWaitForSingleObject :: proc(wait: ^win.HANDLE, object: win.HANDLE, callback: Wait_Callback, ctx: rawptr, ms: win.ULONG, flags: win.ULONG) -> win.BOOL ---
	UnregisterWaitEx :: proc(wait: win.HANDLE, completion: win.HANDLE) -> win.BOOL ---
}

@(private = "file") Wait_Callback :: #type proc "system" (ctx: rawptr, timed_out: win.BOOLEAN)
@(private = "file") WT_EXECUTEONLYONCE :: 0x8
@(private = "file") SIZE_MOST :: int(max(i16))

@(private)
Sys :: struct {
	console: HPCON,        // nil once closed
	input:   win.HANDLE,   // the keys' pipe, this process's end
	output:  win.HANDLE,   // the output's pipe, this process's end
	watch:   win.HANDLE,   // the wait on the child's end that closes the console
}

// Starts `o.command` on a new pseudo console of o.cols by o.rows. A command not found is os.General_Error.Not_Exist;
// nothing is left open on an error. A blocking call.
start :: proc(o: Start_Options, loc := #caller_location) -> (p: ^Pty, err: Error) {
	base.blocking("pty.start", loc)
	if len(o.command) == 0 { return nil, os.General_Error.Invalid_Command }
	// (no security attributes: neither pipe is inheritable, no other child takes an end)
	in_r, in_w, out_r, out_w: win.HANDLE
	if !win.CreatePipe(&in_r, &in_w, nil, 0) { return nil, os.Platform_Error(win.GetLastError()) }
	if !win.CreatePipe(&out_r, &out_w, nil, 0) {
		e := win.GetLastError()
		win.CloseHandle(in_r); win.CloseHandle(in_w)
		return nil, os.Platform_Error(e)
	}
	// (the console's host holds its own copies of in_r and out_w from here)
	console: HPCON
	hr := CreatePseudoConsole(coord(o.cols, o.rows), in_r, out_w, 0, &console)
	win.CloseHandle(in_r); win.CloseHandle(out_w)
	if hr < 0 {
		win.CloseHandle(in_w); win.CloseHandle(out_r)
		return nil, os.Platform_Error(u32(hr))
	}
	tree, terr := process.tree_start_terminal({command = o.command, working_dir = o.dir, env = o.env}, uintptr(console), loc)
	if terr != nil {
		ClosePseudoConsole(console)
		win.CloseHandle(in_w); win.CloseHandle(out_r)
		return nil, terr
	}
	p = new(Pty)
	p^ = {tree = tree, sys = {console = console, input = in_w, output = out_r}}
	if !RegisterWaitForSingleObject(&p.sys.watch, win.HANDLE(tree.process.handle), child_ended, p, win.INFINITE, WT_EXECUTEONLYONCE) {
		p.sys.watch = nil
	}
	return p, nil
}

// What the child wrote, into `buf`: waits until there is some. 0 with no error: the console closed (the child ended)
// or stop was called. A blocking call, on the reader's own thread.
read :: proc(p: ^Pty, buf: []u8, loc := #caller_location) -> (n: int, err: Error) {
	base.blocking("pty.read", loc)
	if len(buf) == 0 { return 0, nil }
	for {
		got: win.DWORD
		if win.ReadFile(p.sys.output, raw_data(buf), win.DWORD(min(len(buf), int(max(i32)))), &got, nil) {
			// (a zero-length write on the other end: not the end)
			if got == 0 { continue }
			return int(got), nil
		}
		e := win.GetLastError()
		if e == win.ERROR_BROKEN_PIPE { return 0, nil }
		return 0, os.Platform_Error(e)
	}
}

// Writes `data` for the child, as typed bytes; returns how much went (all, unless an error). Waits while the pipe is
// full. A blocking call, never on the interface's thread.
write :: proc(p: ^Pty, data: []u8, loc := #caller_location) -> (n: int, err: Error) {
	base.blocking("pty.write", loc)
	for n < len(data) {
		put: win.DWORD
		if !win.WriteFile(p.sys.input, raw_data(data[n:]), win.DWORD(min(len(data) - n, int(max(i32)))), &put, nil) {
			e := win.GetLastError()
			if e == win.ERROR_BROKEN_PIPE || e == win.ERROR_NO_DATA { return n, os.General_Error.Broken_Pipe }
			return n, os.Platform_Error(e)
		}
		n += int(put)
	}
	return n, nil
}

// The console's new size in cells; the child gets a window size event. A blocking call.
resize :: proc(p: ^Pty, cols, rows: int, loc := #caller_location) -> Error {
	base.blocking("pty.resize", loc)
	sync.lock(&p.kill_lock)
	defer sync.unlock(&p.kill_lock)
	if p.sys.console == nil { return os.General_Error.Broken_Pipe }
	if hr := ResizePseudoConsole(p.sys.console, coord(cols, rows)); hr < 0 { return os.Platform_Error(u32(hr)) }
	return nil
}

// Called with kill_lock held. Closing the console ends what is attached to it and closes the output's pipe: a read
// that waits returns 0. (Before Windows 11 24H2 ClosePseudoConsole waits until the output is read: the reader reads.)
@(private)
sys_stop :: proc(p: ^Pty) {
	close_console(p)
}

@(private)
sys_release :: proc(p: ^Pty) {
	// (INVALID_HANDLE_VALUE: waits for a callback that runs, which reads p)
	if p.sys.watch != nil { UnregisterWaitEx(p.sys.watch, win.INVALID_HANDLE_VALUE) }
	sync.lock(&p.kill_lock)
	close_console(p)
	sync.unlock(&p.kill_lock)
	win.CloseHandle(p.sys.input)
	win.CloseHandle(p.sys.output)
	p.sys = {}
}

@(private = "file")
close_console :: proc(p: ^Pty) {
	if p.sys.console == nil { return }
	ClosePseudoConsole(p.sys.console)
	p.sys.console = nil
}

// The child's end: the console's host keeps the output open until its console closes.
@(private = "file")
child_ended :: proc "system" (ctx: rawptr, timed_out: win.BOOLEAN) {
	context = runtime.default_context()
	p := (^Pty)(ctx)
	sync.lock(&p.kill_lock)
	close_console(p)
	sync.unlock(&p.kill_lock)
}

@(private = "file")
coord :: proc(cols, rows: int) -> win.COORD {
	c, r := clamp_size(cols, rows, SIZE_MOST)
	return {X = i16(c), Y = i16(r)}
}