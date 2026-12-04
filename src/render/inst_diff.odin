package render

import "base:runtime"
import "core:mem"

// Dirty-range instance buffer upload (src/md/infrastructure/render-efficiency.md, Step 6).
// Each instance page keeps a CPU shadow of the bytes currently in its GPU buffer. Before uploading, the new page slice
// is compared in chunks of INST_DIFF_CHUNK instances, consecutive dirty chunks are coalesced, and unchanged leading /
// trailing instances are trimmed so only changed byte ranges are written to the GPU.

@(private) INST_DIFF_CHUNK :: 32   // 32 * 144 = 4608 bytes per mem.compare chunk

@(private)
inst_trim_run :: proc(shadow, part: []Rect_Inst, lo, hi: int) -> (int, int) {
	sn := len(shadow)
	a, b := lo, hi
	for a < b && a < sn && mem.compare_ptrs(&part[a], &shadow[a], size_of(Rect_Inst)) == 0 { a += 1 }
	for b > a && b - 1 < sn && mem.compare_ptrs(&part[b - 1], &shadow[b - 1], size_of(Rect_Inst)) == 0 { b -= 1 }
	return a, b
}

// Appends contiguous changed instance ranges [first, end) in `part` compared to `shadow` into `out` (cleared first).
@(private)
inst_diff_ranges :: proc(shadow, part: []Rect_Inst, out: ^[dynamic][2]int) {
	clear(out)
	n := len(part)
	if n == 0 { return }
	sn := len(shadow)
	if sn == 0 {
		append(out, [2]int{0, n})
		return
	}
	in_run := false
	run_lo, run_hi := 0, 0
	for lo := 0; lo < n; lo += INST_DIFF_CHUNK {
		hi := min(lo + INST_DIFF_CHUNK, n)
		dirty := hi > sn
		if !dirty {
			dirty = mem.compare_ptrs(&part[lo], &shadow[lo], (hi - lo) * size_of(Rect_Inst)) != 0
		}
		if dirty {
			if !in_run { in_run = true; run_lo = lo }
			run_hi = hi
		} else if in_run {
			lo2, hi2 := inst_trim_run(shadow, part, run_lo, run_hi)
			if hi2 > lo2 { append(out, [2]int{lo2, hi2}) }
			in_run = false
		}
	}
	if in_run {
		lo2, hi2 := inst_trim_run(shadow, part, run_lo, run_hi)
		if hi2 > lo2 { append(out, [2]int{lo2, hi2}) }
	}
}

// Records uploaded ranges into the page's CPU shadow after the GPU writes succeed.
@(private)
inst_shadow_commit :: proc(shadow: ^[dynamic]Rect_Inst, part: []Rect_Inst, ranges: [][2]int) {
	if len(part) > len(shadow^) { runtime.resize(shadow, len(part)) }
	for rng in ranges {
		copy(shadow^[rng[0]:rng[1]], part[rng[0]:rng[1]])
	}
}
