package ui

// The computer's own files as a File_Source (docs/file-browser.md): every reading on the chores (ui.task), its answer
// at a next build of the State that asked. Its places (Home, Desktop..., the drives on Windows, "/" elsewhere) are read
// once per State, on the chores too (file_local_warm): the interface's thread asks the system nothing, not even where
// the home folder is.

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "../fsx"
import i18n "../i18n"
import location "../location"
import lucide "../lucide"
import "../platform"

// The entries a search in subfolders looks at, at most: a search from a disk's root ends.
FILE_FIND_VISIT_MAX :: 200_000

// The computer's own separator.
@(private)
LOCAL_SEPARATOR :: filepath.SEPARATOR

// The computer's files: all caps, its own separator.
local_files :: proc() -> File_Source {
	return {
		caps        = {.Size, .Modified, .Read, .Make_Folder},
		separator   = LOCAL_SEPARATOR,
		list        = local_list,
		read        = local_read,
		make_folder = local_make_folder,
		find        = local_find,
		places      = local_places,
		start       = local_start,
		known       = local_known,
		thumbnail   = local_thumbnail,
		rename      = local_rename,
		trash       = local_trash,
		restore     = local_restore,
		watch       = local_watch,
		resolve     = local_resolve,
	}
}

// Whether `src` reads the computer's files (local_files): the system's programs open them, its file manager shows them.
@(private)
file_source_is_local :: proc(src: ^File_Source) -> bool { return src.list == local_list }

// What the local source reads once per State: its places, its first folder and the person's folders.
@(private)
File_Local :: struct {
	ready:  bool,             // read (the places below are there)
	asked:  bool,             // a reading is on its way
	places: [dynamic]platform.File_Place,   // (strings in the heap)
	home:   string,
	known:  [platform.Known_Folder]string,  // the person's folders that are there ("": none; heap)
}

@(private)
file_local_destroy :: proc(l: ^File_Local) {
	a := runtime.heap_allocator()
	for p in l.places { delete(p.name, a); delete(p.path, a) }
	delete(l.places)
	delete(l.home, a)
	for k in l.known { delete(k, a) }
	l^ = {}
}

// What the reading of the places carries to the chores and back.
@(private = "file")
Local_Warm :: struct {
	state:  ^State,
	places: [dynamic]platform.File_Place,
	home:   string,
	known:  [platform.Known_Folder]string,
}

// Asks for the places of `s` once (nothing when they are read or on their way).
@(private)
file_local_warm :: proc(s: ^State) {
	h := file_pickers_of(s)
	if h.local.ready || h.local.asked { return }
	h.local.asked = true
	w := new(Local_Warm, runtime.heap_allocator())
	w.state = s
	w.places = make([dynamic]platform.File_Place, runtime.heap_allocator())
	work :: proc(d: rawptr) {
		w := (^Local_Warm)(d)
		a := runtime.heap_allocator()
		Known :: struct { k: platform.Known_Folder, name, icon: string }
		// (the English: tr is read when the place is shown, in the language then in use)
		known := [?]Known{
			{.Home, i18n.later("Home"), lucide.HOME}, {.Desktop, i18n.later("Desktop"), lucide.MONITOR},
			{.Documents, i18n.later("Documents"), lucide.FILE_TEXT}, {.Downloads, i18n.later("Downloads"), lucide.DOWNLOAD},
			{.Pictures, i18n.later("Pictures"), lucide.IMAGE}, {.Music, i18n.later("Music"), lucide.MUSIC},
			{.Videos, i18n.later("Videos"), lucide.VIDEO},
		}
		for k in known {
			p := platform.known_folder_path(k.k, a)
			if p == "" { continue }
			// (a folder the system names but the person never made is no place)
			if k.k != .Home && !os.is_directory(p) { delete(p, a); continue }
			if k.k == .Home { w.home = strings.clone(p, a) }
			w.known[k.k] = strings.clone(p, a)   // (a dialog's start_known: local_known)
			append(&w.places, platform.File_Place{name = strings.clone(k.name, a), path = p, icon = k.icon})
		}
		roots := platform.file_roots(a)
		for r in roots { append(&w.places, platform.File_Place{name = strings.clone(r, a), path = r, icon = lucide.HARD_DRIVE}) }
		delete(roots, a)
	}
	done :: proc(d: rawptr, _: u64) {
		w := (^Local_Warm)(d)
		if h := w.state.files; h != nil {
			file_local_destroy(&h.local)
			h.local = {ready = true, places = w.places, home = w.home, known = w.known}
			free(w, runtime.heap_allocator())
			// (every picker of the State: a list first, a picker that answers at once may start another)
			waiting := make([dynamic]^File_Picker, context.temp_allocator)
			for _, fp in h.live { append(&waiting, fp) }
			for fp in waiting { file_picker_local_ready(fp) }
			return
		}
		local_warm_free(w)   // (the pickers went meanwhile: nothing holds what was read)
	}
	lost :: proc(d: rawptr) { local_warm_free((^Local_Warm)(d)) }
	task(s, work, done, w, lost)
}

@(private = "file")
local_warm_free :: proc(w: ^Local_Warm) {
	a := runtime.heap_allocator()
	for p in w.places { delete(p.name, a); delete(p.path, a) }
	delete(w.places)
	delete(w.home, a)
	for k in w.known { delete(k, a) }
	free(w, a)
}

// (what the State's reading found; nothing before it came)
@(private = "file")
local_places :: proc(src: ^File_Source, allocator: mem.Allocator) -> []platform.File_Place {
	if current == nil || current.files == nil || !current.files.local.ready { return nil }
	l := &current.files.local
	out := make([]platform.File_Place, len(l.places), allocator)
	for p, i in l.places { out[i] = {name = i18n.tr(p.name), path = strings.clone(p.path, allocator), icon = p.icon} }
	return out
}

@(private = "file")
local_start :: proc(src: ^File_Source, allocator: mem.Allocator) -> string {
	if current == nil || current.files == nil { return "" }
	return strings.clone(current.files.local.home, allocator)
}

// (what the State's reading found: a folder the person never made is none; nothing before it came)
@(private = "file")
local_known :: proc(src: ^File_Source, folder: platform.Known_Folder, allocator: mem.Allocator) -> string {
	if current == nil || current.files == nil || !current.files.local.ready { return "" }
	return strings.clone(current.files.local.known[folder], allocator)
}

// One call of the local source, carried to the chores and back.
@(private = "file")
Local_Job :: struct {
	reply:    File_Reply,
	path:     string,
	max:      int,
	entries:  [dynamic]File_Entry,   // (names in the heap)
	bytes:    []u8,
	size:     i64,
	failed:   bool,
	refused:  bool,
	missing:  bool,
	message:  string,                // (in the heap)
	to:       string,                // a rename's new path (in the heap)
}

@(private = "file")
local_job :: proc(path: string, max: int, reply: File_Reply) -> ^Local_Job {
	a := runtime.heap_allocator()
	j := new(Local_Job, a)
	j^ = {reply = reply, path = strings.clone(path, a), max = max, size = -1}
	j.entries = make([dynamic]File_Entry, a)
	return j
}

@(private = "file")
local_job_free :: proc(d: rawptr) {
	j := (^Local_Job)(d)
	local_job_free_fields(j)
	free(j, runtime.heap_allocator())
}

// What a job holds (a find's job too, inside its own struct).
@(private = "file")
local_job_free_fields :: proc(j: ^Local_Job) {
	a := runtime.heap_allocator()
	for e in j.entries { delete(e.name, a) }
	delete(j.entries)
	delete(j.bytes, a)
	delete(j.message, a)
	delete(j.path, a)
	delete(j.to, a)
}

// The answer, on the interface's thread.
@(private = "file")
local_job_done :: proc(d: rawptr, _: u64) {
	j := (^Local_Job)(d)
	switch {
	case j.failed:            file_reply_failed(j.reply, j.message, j.refused, j.missing)
	case j.reply.kind == .List: file_reply_listed(j.reply, j.entries[:])
	case j.reply.kind == .Read: file_reply_read(j.reply, j.bytes, j.size)
	case j.reply.kind == .Make: file_reply_made(j.reply)
	case j.reply.kind == .Rename: file_reply_renamed(j.reply)
	case j.reply.kind == .Resolve: file_reply_resolved(j.reply, j.to)
	}
	local_job_free(j)
}

// What went wrong, in the person's words (`what`: a format of the system's reason).
@(private = "file")
local_fail :: proc(j: ^Local_Job, err: os.Error, what: string) {
	j.failed = true
	j.refused = err == io.Error.Permission_Denied
	j.missing = err == os.General_Error.Not_Exist
	a := runtime.heap_allocator()
	delete(j.message, a)
	switch {
	case j.refused: j.message = strings.clone(i18n.tr("You are not allowed to read it."), a)
	case j.missing: j.message = strings.clone(i18n.tr("It is not there any more."), a)
	case err == os.General_Error.Exist: j.message = strings.clone(i18n.tr("Something of this name is there already."), a)
	case:           j.message = fmt.aprintf(what, os.error_string(err), allocator = a)
	}
}

// The picker's entry for one entry of folder `dir`, its name `f.name`'s (not cloned). Its `hidden` is the system's mark
// (fsx.read_folder: Windows' attribute, read with the folder), so file_entry_hidden is the one rule of the listing and
// of the search. A link is what it points to: a folder to enter, a file to choose.
@(private = "file")
local_entry :: proc(f: fsx.Folder_Entry, dir: string, sep: u8, allocator: mem.Allocator) -> File_Entry {
	e := File_Entry{name = f.name, kind = .File, size = f.size, modified = f.modified, hidden = f.hidden}
	switch f.kind {
	case .Directory: e.kind = .Folder
	case .Link:
		e.link = true
		full := fsx.path_join(dir, f.name, sep, allocator)
		defer delete(full, allocator)
		if kind, size := fsx.stat_follow(full); kind != .Absent {
			if kind == .Directory { e.kind = .Folder }
			e.size = size
		}
	case .File, .Absent:
	}
	if e.kind == .Folder { e.size = -1 }
	return e
}

@(private = "file")
local_list :: proc(src: ^File_Source, path: string, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Job)(d)
		a := runtime.heap_allocator()
		found, err := fsx.read_folder(j.path, a)
		if err != nil {
			local_fail(j, err, i18n.tr("The folder could not be read: %s."))
			return
		}
		defer fsx.folder_entries_delete(found, a)
		reserve(&j.entries, len(found))
		for f in found {
			e := local_entry(f, j.path, LOCAL_SEPARATOR, a)
			e.name = strings.clone(f.name, a)
			append(&j.entries, e)
		}
	}
	task(reply.state, work, local_job_done, local_job(path, 0, reply), local_job_free)
}

// A share's or a file's URI typed (gt:location): its path, the share mounted first when it is not (Linux: gvfs, which
// may ask for a password through the session's agent). On the chores: the mounts are read, a mount may take long.
@(private = "file")
local_resolve :: proc(src: ^File_Source, text: string, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Job)(d)
		a := runtime.heap_allocator()
		r, e := location.resolve(j.path, context.temp_allocator)
		if e == .Not_Mounted {
			ok, why := location.mount(r.uri, context.temp_allocator)
			if !ok {
				j.failed, j.message = true, fmt.aprintf(i18n.tr("%s could not be reached: %s"), r.uri, why, allocator = a)
				return
			}
			r, e = location.resolve(j.path, context.temp_allocator)
			if e == .Not_Mounted { e = .Unsupported }
		}
		switch e {
		case .None:
			j.to = strings.clone(r.path, a)
		case .Unsupported, .Not_Mounted:
			j.failed, j.message = true, fmt.aprintf(i18n.tr("%s: this system reaches no such place by a path."), j.path, allocator = a)
		case .Not_A_Location:
			j.failed, j.message = true, fmt.aprintf(i18n.tr("%s is not a place this program knows."), j.path, allocator = a)
		}
	}
	task(reply.state, work, local_job_done, local_job(text, 0, reply), local_job_free)
}

////////////////////////////////
// Search in subfolders

// The stop of a picker's local walks: a newer find, another folder, the toggle off and the dialog closing bump
// `generation`; a walk that sees another value than its own stops. Shared by the picker and its walks, counted: a
// walk may end after ui.destroy freed the picker.
@(private)
File_Find_Stop :: struct {
	generation: u64,   // (atomic)
	refs:       int,   // (atomic) the picker's and each walk's
}

// The walks on their way stop (nothing when none was started).
@(private)
file_find_stop :: proc(fp: ^File_Picker) {
	if fp.find_stop != nil { sync.atomic_add(&fp.find_stop.generation, 1) }
}

@(private)
file_find_stop_release :: proc(st: ^File_Find_Stop) {
	if st != nil && sync.atomic_sub(&st.refs, 1) == 1 { free(st, runtime.heap_allocator()) }
}

// One entry found, and its score (fuzzy_score of its path relative to the folder).
@(private = "file")
Local_Found :: struct {
	entry: File_Entry,   // (its name in the heap)
	score: int,
}

// One find of the local source, carried to the chores and back. `job` holds the reply, the folder and a failure.
@(private = "file")
Local_Find :: struct {
	using job:  Local_Job,
	query:      string,      // (in the heap)
	limit:      int,
	sep:        u8,
	stop:       ^File_Find_Stop,
	generation: u64,         // the stop's value when this find began
	stopped:    bool,        // given up for a newer one: nothing to answer
	found:      [dynamic]Local_Found,
}

@(private = "file")
local_find :: proc(src: ^File_Source, folder, query: string, limit: int, reply: File_Reply) {
	// (the picker's stop: its own finds stop each other, another picker's go on)
	fp := file_picker_by_id(reply.state, reply.picker, reply.serial)
	if fp == nil { return }
	a := runtime.heap_allocator()
	if fp.find_stop == nil {
		fp.find_stop = new(File_Find_Stop, a)
		fp.find_stop.refs = 1
	}
	j := new(Local_Find, a)
	j.job = {reply = reply, path = strings.clone(folder, a), size = -1, entries = make([dynamic]File_Entry, a)}
	j.query, j.limit, j.sep = strings.clone(query, a), max(limit, 1), src.separator != 0 ? src.separator : '/'
	j.found = make([dynamic]Local_Found, a)
	// (a newer find stops the older one: its own generation from here)
	j.stop = fp.find_stop
	j.generation = sync.atomic_add(&j.stop.generation, 1) + 1
	sync.atomic_add(&j.stop.refs, 1)
	task(reply.state, local_find_work, local_find_done, j, local_find_free)
}

// The walk, breadth first (what is near the folder is seen first, and kept when the bound is reached): each name's path
// relative to the folder is scored against the query; the best `limit` are kept.
@(private = "file")
local_find_work :: proc(d: rawptr) {
	j := (^Local_Find)(d)
	a := runtime.heap_allocator()
	// (each folder's reading and scoring in `scratch`, freed after it; the folders to walk in `paths`; the needle in
	// `keep`: the walk's own memory, whatever the chores' thread had)
	scratch, paths, keep: virtual.Arena
	defer { virtual.arena_destroy(&scratch); virtual.arena_destroy(&paths); virtual.arena_destroy(&keep) }
	context.temp_allocator = virtual.arena_allocator(&scratch)
	needle := fuzzy_needle(j.query, virtual.arena_allocator(&keep))
	folders := make([dynamic]string, a)
	defer delete(folders)
	append(&folders, "")
	low := make([dynamic]u8, a)
	defer delete(low)
	visited := 0
	walk: for head := 0; head < len(folders); head += 1 {
		rel := folders[head]
		full := rel == "" ? j.path : fsx.path_join(j.path, rel, j.sep)
		found, err := fsx.read_folder(full, context.temp_allocator)
		if err != nil {
			// (the folder itself: said; a subfolder that cannot be read: left out)
			if rel == "" { local_fail(&j.job, err, i18n.tr("The folder could not be read: %s.")); return }
			continue
		}
		for f in found {
			if sync.atomic_load(&j.stop.generation) != j.generation { j.stopped = true; break walk }
			visited += 1
			if visited > FILE_FIND_VISIT_MAX { break walk }
			// (before local_entry: a hidden link is not followed for nothing)
			if !j.reply.hidden && file_entry_hidden({name = f.name, hidden = f.hidden}) { continue }
			e := local_entry(f, full, j.sep, context.temp_allocator)
			path := rel == "" ? f.name : fsx.path_join(rel, f.name, j.sep)
			// (a link is not entered: a link to a folder above would loop)
			if f.kind == .Directory { append(&folders, strings.clone(path, virtual.arena_allocator(&paths))) }
			resize(&low, len(path))
			fold_lower_into(low[:], path)
			score, _, ok := fuzzy_score_folded(needle, Fuzzy_Text{path, string(low[:])}, context.temp_allocator)
			if !ok { continue }
			e.name = strings.clone(path, a)
			append(&j.found, Local_Found{entry = e, score = score})
			// (trimmed now and then, not at each entry: a sort per 2 * limit found)
			if len(j.found) >= 2 * j.limit { local_find_trim(j) }
		}
		virtual.arena_free_all(&scratch)
	}
	local_find_trim(j)
}

// The best `limit` found, best first: the higher score, then the shorter path, then by name.
@(private = "file")
local_find_trim :: proc(j: ^Local_Find) {
	slice.sort_by(j.found[:], proc(x, y: Local_Found) -> bool {
		if x.score != y.score { return x.score > y.score }
		if len(x.entry.name) != len(y.entry.name) { return len(x.entry.name) < len(y.entry.name) }
		return x.entry.name < y.entry.name
	})
	for i in j.limit ..< len(j.found) { delete(j.found[i].entry.name, runtime.heap_allocator()) }
	if len(j.found) > j.limit { resize(&j.found, j.limit) }
}

// The answer, on the interface's thread (a find given up answers nothing: a newer one is on its way, or none is wanted).
@(private = "file")
local_find_done :: proc(d: rawptr, _: u64) {
	j := (^Local_Find)(d)
	switch {
	case j.stopped:
	case j.failed: file_reply_failed(j.reply, j.message, j.refused, j.missing)
	case:
		entries := make([]File_Entry, len(j.found), context.temp_allocator)
		for f, i in j.found { entries[i] = f.entry }
		file_reply_found(j.reply, entries)
	}
	local_find_free(j)
}

@(private = "file")
local_find_free :: proc(d: rawptr) {
	j := (^Local_Find)(d)
	a := runtime.heap_allocator()
	for f in j.found { delete(f.entry.name, a) }
	delete(j.found)
	delete(j.query, a)
	file_find_stop_release(j.stop)
	local_job_free_fields(&j.job)
	free(j, a)
}

@(private = "file")
local_read :: proc(src: ^File_Source, path: string, max: int, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Job)(d)
		a := runtime.heap_allocator()
		f, err := os.open(j.path)
		if err != nil {
			local_fail(j, err, i18n.tr("The file could not be read: %s."))
			return
		}
		defer os.close(f)
		if fi, fi_err := os.fstat(f, a); fi_err == nil {
			j.size = fi.size
			os.file_info_delete(fi, a)
		}
		want := j.max
		if j.size >= 0 { want = int(min(i64(want), j.size)) }
		buf := make([]u8, want, a)
		n := 0
		for n < len(buf) {
			got, read_err := os.read(f, buf[n:])
			n += got
			if read_err != nil || got == 0 { break }
		}
		j.bytes = buf[:n]
	}
	task(reply.state, work, local_job_done, local_job(path, max, reply), local_job_free)
}

@(private = "file")
local_make_folder :: proc(src: ^File_Source, path: string, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Job)(d)
		if err := os.make_directory(j.path); err != nil { local_fail(j, err, i18n.tr("The folder could not be made: %s.")) }
	}
	task(reply.state, work, local_job_done, local_job(path, 0, reply), local_job_free)
}

////////////////////////////////
// Rename, trash, restore

// (os.rename replaces a file on POSIX: a name taken is refused first; a change of its case alone is let through, on
// Windows the "other" name is the same file)
@(private = "file")
local_rename :: proc(src: ^File_Source, path, name: string, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Job)(d)
		if !file_name_case_only(file_path_name(j.path, LOCAL_SEPARATOR), file_path_name(j.to, LOCAL_SEPARATOR)) && fsx.path_kind(j.to) != .Absent {
			local_fail(j, os.General_Error.Exist, "")
			return
		}
		if err := os.rename(j.path, j.to); err != nil { local_fail(j, err, i18n.tr("It could not be renamed: %s.")) }
	}
	j := local_job(path, 0, reply)
	j.to = fsx.path_join(file_path_parent(path, LOCAL_SEPARATOR), name, LOCAL_SEPARATOR, runtime.heap_allocator())
	task(reply.state, work, local_job_done, j, local_job_free)
}

// One trash or restore of the local source: its items and how many of them did not move.
@(private = "file")
Local_Trash :: struct {
	reply:  File_Reply,
	items:  [dynamic]File_Trashed,   // (strings in the heap)
	moved:  [dynamic]bool,
	failed: int,
}

@(private = "file")
local_trash_job :: proc(reply: File_Reply, items: []File_Trashed) -> ^Local_Trash {
	a := runtime.heap_allocator()
	j := new(Local_Trash, a)
	j.reply = reply
	j.items = make([dynamic]File_Trashed, 0, len(items), a)
	j.moved = make([dynamic]bool, len(items), a)
	for it in items { append(&j.items, File_Trashed{path = strings.clone(it.path, a), token = strings.clone(it.token, a)}) }
	return j
}

@(private = "file")
local_trash_free :: proc(d: rawptr) {
	j := (^Local_Trash)(d)
	a := runtime.heap_allocator()
	for it in j.items { delete(it.path, a); delete(it.token, a) }
	delete(j.items)
	delete(j.moved)
	free(j, a)
}

// Each path to the system's trash (platform.move_to_trash); the answer has the ones that moved, each with its path in
// the trash (what local_restore puts back).
@(private = "file")
local_trash :: proc(src: ^File_Source, paths: []string, reply: File_Reply) {
	items := make([]File_Trashed, len(paths), context.temp_allocator)
	for p, i in paths { items[i].path = p }
	work :: proc(d: rawptr) {
		j := (^Local_Trash)(d)
		a := runtime.heap_allocator()
		for &it, i in j.items {
			in_trash, ok := platform.move_to_trash(it.path, a)
			if !ok { j.failed += 1; continue }
			delete(it.token, a)
			it.token, j.moved[i] = in_trash, true
		}
	}
	done :: proc(d: rawptr, _: u64) {
		j := (^Local_Trash)(d)
		moved := make([dynamic]File_Trashed, context.temp_allocator)
		for it, i in j.items { if j.moved[i] { append(&moved, it) } }
		message := j.failed == 0 ? "" : fmt.tprintf(i18n.tr(j.failed, "%d item could not be moved to the trash.", "%d items could not be moved to the trash."), j.failed)
		if len(moved) == 0 { file_reply_failed(j.reply, message) } else { file_reply_trashed(j.reply, moved[:], message) }
		local_trash_free(j)
	}
	task(reply.state, work, done, local_trash_job(reply, items), local_trash_free)
}

// Each item back where it was (platform.put_back: never over a name taken again). Some that failed: said, and the
// picker reads the folder again for the others.
@(private = "file")
local_restore :: proc(src: ^File_Source, items: []File_Trashed, reply: File_Reply) {
	work :: proc(d: rawptr) {
		j := (^Local_Trash)(d)
		for it in j.items { if !platform.put_back(it.token, it.path) { j.failed += 1 } }
	}
	done :: proc(d: rawptr, _: u64) {
		j := (^Local_Trash)(d)
		if j.failed == 0 {
			file_reply_restored(j.reply)
		} else {
			file_reply_failed(j.reply, fmt.tprintf(i18n.tr(j.failed, "%d item could not be put back.", "%d items could not be put back."), j.failed))
		}
		local_trash_free(j)
	}
	task(reply.state, work, done, local_trash_job(reply, items), local_trash_free)
}
