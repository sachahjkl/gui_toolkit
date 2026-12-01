package render

import "core:testing"

// Day-one tests for Step 6 (dirty-range instance upload):
// 1. Pure range differ: empty shadow, unchanged frame (0 ranges), single mid-buffer edit (trimmed to 1 instance),
//    two separated edits, shrink-then-regrow preserving shadow tail, and append past shadow.
// 2. End-to-end GPU test: unchanged frame uploads 0 bytes, 1-rect edit uploads exactly 144 bytes and renders the
//    updated pixel while leaving neighbours intact, and device recovery re-uploads all instances cleanly.

@(private = "file")
grid_rect :: proc(i: int, col: [4]f32) -> Rect_Inst {
	x := f32((i % 16) * 8)
	y := f32((i / 16) * 8)
	return Rect_Inst{
		dst = {x, y, x + 8, y + 8},
		colors = {col, col, col, col},
		soft = 1,
		use_tex = KIND_SHAPE,
		tex_size = 1,
		flags = FLAG_PLAIN,
	}
}

@(test)
inst_diff_ranges_finds_minimal_dirty_runs :: proc(t: ^testing.T) {
	N :: 200
	a := make([]Rect_Inst, N)
	b := make([]Rect_Inst, N)
	defer delete(a)
	defer delete(b)
	for i in 0 ..< N {
		a[i] = grid_rect(i, {1, 0, 0, 1})
		b[i] = a[i]
	}
	shadow: [dynamic]Rect_Inst
	defer delete(shadow)
	ranges: [dynamic][2]int
	defer delete(ranges)

	// Empty shadow uploads whole slice.
	inst_diff_ranges(shadow[:], a, &ranges)
	testing.expect_value(t, len(ranges), 1)
	testing.expect_value(t, ranges[0], [2]int{0, N})
	inst_shadow_commit(&shadow, a, ranges[:])

	// Identical slice uploads nothing.
	inst_diff_ranges(shadow[:], b, &ranges)
	testing.expect_value(t, len(ranges), 0)

	// Single edited instance in the middle trims to [117, 118).
	b[117] = grid_rect(117, {0, 1, 0, 1})
	inst_diff_ranges(shadow[:], b, &ranges)
	testing.expect_value(t, len(ranges), 1)
	testing.expect_value(t, ranges[0], [2]int{117, 118})
	inst_shadow_commit(&shadow, b, ranges[:])

	// Two widely separated edits emit two minimal ranges.
	b[5] = grid_rect(5, {0, 0, 1, 1})
	b[180] = grid_rect(180, {1, 1, 0, 1})
	inst_diff_ranges(shadow[:], b, &ranges)
	testing.expect_value(t, len(ranges), 2)
	testing.expect_value(t, ranges[0], [2]int{5, 6})
	testing.expect_value(t, ranges[1], [2]int{180, 181})
	inst_shadow_commit(&shadow, b, ranges[:])

	// Shorter identical prefix uploads nothing and keeps shadow tail.
	inst_diff_ranges(shadow[:], b[:100], &ranges)
	testing.expect_value(t, len(ranges), 0)

	// Regrowing to N with one change in the tail uploads only that instance.
	b[190] = grid_rect(190, {0, 1, 1, 1})
	inst_diff_ranges(shadow[:], b, &ranges)
	testing.expect_value(t, len(ranges), 1)
	testing.expect_value(t, ranges[0], [2]int{190, 191})
}

@(test)
dirty_instance_upload_skips_unchanged_and_updates_single_rect_on_gpu :: proc(t: ^testing.T) {
	W :: 128
	H :: 64
	N :: 128
	r: Renderer
	if !init_offscreen(&r, {W, H}, software = true) { return }
	defer destroy(&r)

	insts := make([]Rect_Inst, N)
	defer delete(insts)
	for i in 0 ..< N { insts[i] = grid_rect(i, {0.9, 0.1, 0.1, 1}) }
	batches := [1]Batch{{clip = {0, 0, W, H}, first = 0, count = N}}

	// Frame 1: cold buffer uploads all N instances.
	frame_begin(&r, {0, 0, 0, 1})
	frame_submit(&r, {insts = insts, batches = batches[:]})
	frame_end(&r)
	st1 := frame_stats(&r)
	testing.expect_value(t, st1.insts_uploaded, N)
	testing.expect_value(t, st1.inst_bytes, N * size_of(Rect_Inst))

	// Frame 2: identical frame uploads 0 bytes.
	frame_begin(&r, {0, 0, 0, 1})
	frame_submit(&r, {insts = insts, batches = batches[:]})
	frame_end(&r)
	// (the Vulkan backend writes every instance into the frame's upload ring, which no frame keeps: no range to skip,
	// src/md/infrastructure/gpu-backends.md, "Step 1 as built". Its pixels below are checked all the same)
	when !USE_VULKAN {
		st2 := frame_stats(&r)
		testing.expect_value(t, st2.insts_uploaded, 0)
		testing.expect_value(t, st2.inst_bytes, 0)
	}

	// Frame 3: change only cell #73 (row 4, col 9 -> center x=76, y=36) to green.
	insts[73] = grid_rect(73, {0.1, 0.9, 0.1, 1})
	frame_begin(&r, {0, 0, 0, 1})
	frame_submit(&r, {insts = insts, batches = batches[:]})
	frame_end(&r)
	when !USE_VULKAN {
		st3 := frame_stats(&r)
		testing.expect_value(t, st3.insts_uploaded, 1)
		testing.expect_value(t, st3.inst_bytes, size_of(Rect_Inst))
	}

	px := read_pixels(&r)
	defer delete(px)
	cell_at :: proc(px: []u8, idx: int) -> [4]u8 {
		x := (idx % 16) * 8 + 4
		y := (idx / 16) * 8 + 4
		o := (y * W + x) * 4
		return {px[o], px[o + 1], px[o + 2], px[o + 3]}
	}
	c72 := cell_at(px, 72)
	c73 := cell_at(px, 73)
	c74 := cell_at(px, 74)
	testing.expectf(t, c72[0] > 200 && c72[1] < 100, "neighbour 72 must stay red, got %v", c72)
	testing.expectf(t, c73[1] > 200 && c73[0] < 100, "edited cell 73 must turn green, got %v", c73)
	testing.expectf(t, c74[0] > 200 && c74[1] < 100, "neighbour 74 must stay red, got %v", c74)

	// Frame 4: after device loss + recovery, full buffer is re-uploaded and cell 73 stays green.
	simulate_device_loss(&r)
	frame_begin(&r, {0, 0, 0, 1})
	frame_submit(&r, {insts = insts, batches = batches[:]})
	frame_end(&r)
	st4 := frame_stats(&r)
	testing.expect_value(t, st4.insts_uploaded, N)
	px4 := read_pixels(&r)
	defer delete(px4)
	c73_after := cell_at(px4, 73)
	testing.expectf(t, c73_after[1] > 200 && c73_after[0] < 100, "cell 73 must stay green after recovery, got %v", c73_after)
}
