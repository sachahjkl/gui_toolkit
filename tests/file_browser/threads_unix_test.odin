#+build linux, darwin, freebsd, openbsd, netbsd
package file_browser_test

// None: Odin's thread priorities change nothing for an ordinary thread here, which the scheduler always gives its share.
thread_priorities :: proc(name: string) -> (priorities: [dynamic]int, known: bool) {
	return nil, false
}
