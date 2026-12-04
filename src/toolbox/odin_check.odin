package tk_toolbox

import "core:fmt"

// `odin check <pkg> -vet -target:<target> <extra>`, also for another system than this one: the Windows and macOS code is
// checked from Linux (it is not run here; a check at least sees it compile). A check links nothing, and no package of the
// toolkit needs another system's library to be checked: Odin's own root does.
odin_check :: proc(pkg, target: string, extra: []string = nil, o := Run_Options{}) -> bool {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, "odin", "check", pkg, "-vet", fmt.tprintf("-target:%s", target))
	append(&command, ..extra)
	return run(command[:], o)
}
