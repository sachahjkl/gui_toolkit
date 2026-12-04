#+build !linux
#+build !windows
package tk_pty

// No pseudo-terminal here yet: start says so, and nothing else can be reached without a Pty.

import "core:io"
import base "../base"

@(private)
Sys :: struct {}

start :: proc(o: Start_Options, loc := #caller_location) -> (p: ^Pty, err: Error) {
	base.blocking("pty.start", loc)
	return nil, io.Error.Unsupported
}

read :: proc(p: ^Pty, buf: []u8, loc := #caller_location) -> (n: int, err: Error) { return 0, io.Error.Unsupported }

write :: proc(p: ^Pty, data: []u8, loc := #caller_location) -> (n: int, err: Error) { return 0, io.Error.Unsupported }

resize :: proc(p: ^Pty, cols, rows: int, loc := #caller_location) -> Error { return io.Error.Unsupported }

@(private)
sys_stop :: proc(p: ^Pty) {}

@(private)
sys_release :: proc(p: ^Pty) {}