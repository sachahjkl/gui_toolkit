#+build windows
package file_browser_test

import win "core:sys/windows"

// The priorities of this process's threads named `name` (their description), and true: a thread can starve at a low
// priority on this system.
thread_priorities :: proc(name: string) -> (priorities: [dynamic]int, known: bool) {
	priorities = make([dynamic]int, context.temp_allocator)
	snap := win.CreateToolhelp32Snapshot(win.TH32CS_SNAPTHREAD, 0)
	if snap == win.INVALID_HANDLE_VALUE { return priorities, true }
	defer win.CloseHandle(snap)
	me := win.GetCurrentProcessId()
	e := win.THREADENTRY32{dwSize = size_of(win.THREADENTRY32)}
	for ok := win.Thread32First(snap, &e); ok; ok = win.Thread32Next(snap, &e) {
		if e.th32OwnerProcessID != me { continue }
		h := win.OpenThread(win.THREAD_QUERY_LIMITED_INFORMATION, false, e.th32ThreadID)
		if h == nil { continue }
		defer win.CloseHandle(h)
		words: win.PWSTR
		if !win.SUCCEEDED(win.GetThreadDescription(h, &words)) { continue }
		got, _ := win.wstring_to_utf8(words, -1, context.temp_allocator)
		win.LocalFree(rawptr(words))
		if got == name { append(&priorities, int(win.GetThreadPriority(h))) }
	}
	return priorities, true
}
