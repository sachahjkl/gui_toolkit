package platform

import "core:time"

// One deadline of the thread's waits (src/md/infrastructure/device-rest.md, "The thread's wait measures the time"): every
// wait_event on this thread sleeps no longer than it, and the first wait that ends past it calls its procedure, once,
// between two frames (the frame gate Idle). A program whose windows are all hidden waits on a window the toolkit does not
// drive (a tray program's anchor): the host still gets its time this way, with no thread of its own.

@(private)
Wait_Deadline :: struct {
	at:   time.Tick,
	call: proc(user: rawptr),   // nil: none set
	user: rawptr,
}

@(private = "file", thread_local) thread_deadline: Wait_Deadline

// `call(user)` once this thread's waits have gone on `after_ms` from now (the one set before is replaced).
wait_deadline_set :: proc(after_ms: int, call: proc(user: rawptr), user: rawptr) {
	thread_deadline = {at = time.tick_add(time.tick_now(), time.Duration(max(after_ms, 0)) * time.Millisecond), call = call, user = user}
}

// The deadline set with `user` goes: its procedure will not be called. One set with another user stays.
wait_deadline_clear :: proc(user: rawptr) {
	if thread_deadline.call != nil && thread_deadline.user == user { thread_deadline = {} }
}

// Whether a deadline is set on this thread.
wait_deadline_pending :: proc() -> bool { return thread_deadline.call != nil }

// A wait's time limit (0: none) bounded by the deadline: at least 1 ms, so a deadline just past is called by this wait.
@(private)
wait_deadline_bound :: proc(timeout_ms: int) -> int {
	d := &thread_deadline
	if d.call == nil { return timeout_ms }
	left := int(time.duration_milliseconds(time.tick_diff(time.tick_now(), d.at)) + 0.999)
	left = max(left, 1)
	return timeout_ms > 0 ? min(timeout_ms, left) : left
}

// After a wait: the deadline's procedure, when it is past and no frame is under way.
@(private)
wait_deadline_run :: proc() {
	d := &thread_deadline
	if d.call == nil || time.tick_diff(d.at, time.tick_now()) < 0 { return }
	if frame_gate().stage != .Idle { return }
	call, user := d.call, d.user
	d^ = {}
	call(user)
}
