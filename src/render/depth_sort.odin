package render

// Front-to-back opaque depth pass + back-to-front translucent pass (src/md/infrastructure/render-efficiency.md, Step 3).
//
// Within each contiguous run of eligible target-0 draw batches, guaranteed-opaque quads (KIND_SHAPE with FLAG_PLAIN,
// no transform, no clip shape, alpha >= 1) get even depth ranks (2, 4, ..., 2M) and are emitted first in reverse
// painter order (front to back, depth write + Less, blending off). All remaining primitives keep their exact original
// painter order with odd depth ranks (1, 3, ..., 2M + 1) and are emitted after (depth test Less, depth write off,
// normal blending).
//
// Because opaque quads are strictly ordered between every pair of translucent ranks and Pass 2 never writes depth,
// every pixel receives the topmost opaque quad (rejecting covered opaque quads by early-Z) followed by exactly the
// translucent primitives drawn after it in their original order (rejecting covered translucent primitives by early-Z).
// Ranks are packed into the upper 16 bits of Rect_Inst.clip (clip index in the lower 16 bits), keeping Rect_Inst at
// 144 bytes and supporting up to DEPTH_MAX_OPAQUE opaque quads per run regardless of total instance count.

// The depth pass of an offscreen renderer (a test, an export, tk render_bench): off unless asked, as its pipelines would be
// compiled while it draws (tens of milliseconds each, seconds on a software device). A window's renderer needs no ask: its
// pre-warming thread makes the depth pipelines after the others, and its frames use the pass once they are made, never
// waiting for them. Direct3D 11 makes its depth states at once: it uses the pass whatever this says.
set_depth_pass :: proc(r: ^Renderer, on: bool) { r.depth_asked = on }

@(private) DEPTH_MAX_CLIPS  :: 65535
@(private) DEPTH_MAX_OPAQUE :: 32766   // 2 * 32766 + 1 = 65533 <= 65535

@(private)
Depth_Mode :: enum u8 {
	None,        // no depth attachment / test (layers, retained replays, app shaders, non-occluding runs)
	Opaque,      // Pass 1: depth write on, Less, blending off
	Translucent, // Pass 2: depth write off, Less, normal (or dual-source) blending
}

@(private)
Depth_Plan :: struct {
	insts:        [dynamic]Rect_Inst,
	batches:      [dynamic]Batch,
	batch_mode:   [dynamic]Depth_Mode,
	batch_run:    [dynamic]u32,   // 0 = non-depth batch; > 0 = distinct depth run id (a change clears depth to 1.0)
	slug_runs:    [dynamic][2]int,
	opaque_count: int,
	active:       bool,
}

@(private)
depth_plan_destroy :: proc(p: ^Depth_Plan) {
	delete(p.insts)
	delete(p.batches)
	delete(p.batch_mode)
	delete(p.batch_run)
	delete(p.slug_runs)
	p^ = {}
}

// True when every rasterized pixel of `inst` is guaranteed coverage = 1 and alpha = 1 (safe to write depth without
// discarding or blending).
@(private)
inst_is_opaque :: proc(inst: Rect_Inst) -> bool {
	if u32(inst.use_tex + 0.5) != KIND_SHAPE { return false }
	if (inst.flags & FLAG_PLAIN) == 0 { return false }
	if (inst.flags & (FLAG_PROJECT | FLAG_BLEND)) != 0 { return false }
	if inst.xform != 0 || inst.clip != 0 { return false }
	if inst.border > 0 || inst.soft > 1 { return false }
	return inst.colors[0].a >= 1 && inst.colors[1].a >= 1 && inst.colors[2].a >= 1 && inst.colors[3].a >= 1
}

// An empty non-op batch draws nothing and does not break a contiguous target-0 run (push_clip / pop_clip emit them).
@(private)
batch_is_empty :: proc(b: Batch) -> bool {
	return b.op == 0 && b.count == 0
}

@(private)
batch_depth_eligible :: proc(b: Batch, n_insts: int) -> bool {
	if batch_is_empty(b) { return true }
	return b.op == 0 && b.target == 0 && b.count > 0 && b.replay == 0 && b.app == 0 && b.backdrop == 0 && b.first >= 0 && b.first + b.count <= n_insts
}

@(private)
depth_slug_append :: proc(runs: ^[dynamic][2]int, idx: int) {
	n := len(runs)
	if n > 0 && runs[n - 1][0] + runs[n - 1][1] == idx {
		runs[n - 1][1] += 1
	} else {
		append(runs, [2]int{idx, 1})
	}
}

// Reorders eligible target-0 runs into front-to-back opaque + back-to-front translucent passes. Returns `f` unchanged
// (with plan.active == false) when no run has any instance occluded by an opaque quad.
@(private)
depth_plan_build :: proc(p: ^Depth_Plan, f: Frame_Data) -> Frame_Data {
	p.active = false
	p.opaque_count = 0
	if len(f.insts) < 2 || len(f.batches) == 0 || len(f.clips) > DEPTH_MAX_CLIPS { return f }

	// Quick scan: check whether any contiguous target-0 eligible run has at least one opaque quad with at least one
	// earlier instance in the same run that it could occlude.
	any_run := false
	bi := 0
	for bi < len(f.batches) {
		if !batch_depth_eligible(f.batches[bi], len(f.insts)) { bi += 1; continue }
		run_lo := bi
		for bi < len(f.batches) && batch_depth_eligible(f.batches[bi], len(f.insts)) { bi += 1 }
		opaque, seen := 0, 0
		can_occlude := false
		for j in run_lo ..< bi {
			b := f.batches[j]
			if b.count == 0 { continue }
			for inst in f.insts[b.first:][:b.count] {
				if inst_is_opaque(inst) {
					if seen > 0 { can_occlude = true }
					opaque += 1
				}
				seen += 1
			}
		}
		if can_occlude && opaque > 0 && opaque <= DEPTH_MAX_OPAQUE {
			any_run = true
			break
		}
	}
	if !any_run { return f }

	clear(&p.insts)
	clear(&p.batches)
	clear(&p.batch_mode)
	clear(&p.batch_run)
	clear(&p.slug_runs)
	reserve(&p.insts, len(f.insts))
	reserve(&p.batches, len(f.batches) + 8)
	reserve(&p.batch_mode, len(f.batches) + 8)
	reserve(&p.batch_run, len(f.batches) + 8)

	next_run: u32 = 1
	bi = 0
	for bi < len(f.batches) {
		if !batch_depth_eligible(f.batches[bi], len(f.insts)) {
			b := f.batches[bi]
			if b.op == 0 && b.replay == 0 && b.count > 0 && b.first >= 0 && b.first + b.count <= len(f.insts) {
				new_first := len(p.insts)
				for inst in f.insts[b.first:][:b.count] {
					if u32(inst.use_tex + 0.5) == KIND_SLUG { depth_slug_append(&p.slug_runs, len(p.insts)) }
					append(&p.insts, inst)
				}
				b.first = new_first
			}
			append(&p.batches, b)
			append(&p.batch_mode, Depth_Mode.None)
			append(&p.batch_run, 0)
			bi += 1
			continue
		}

		run_lo := bi
		for bi < len(f.batches) && batch_depth_eligible(f.batches[bi], len(f.insts)) { bi += 1 }
		run_hi := bi

		opaque, seen := 0, 0
		can_occlude := false
		for j in run_lo ..< run_hi {
			b := f.batches[j]
			if b.count == 0 { continue }
			for inst in f.insts[b.first:][:b.count] {
				if inst_is_opaque(inst) {
					if seen > 0 { can_occlude = true }
					opaque += 1
				}
				seen += 1
			}
		}

		if !can_occlude || opaque == 0 || opaque > DEPTH_MAX_OPAQUE {
			for j in run_lo ..< run_hi {
				b := f.batches[j]
				if b.count == 0 { continue }
				new_first := len(p.insts)
				for inst in f.insts[b.first:][:b.count] {
					if u32(inst.use_tex + 0.5) == KIND_SLUG { depth_slug_append(&p.slug_runs, len(p.insts)) }
					append(&p.insts, inst)
				}
				b.first = new_first
				append(&p.batches, b)
				append(&p.batch_mode, Depth_Mode.None)
				append(&p.batch_run, 0)
			}
			continue
		}

		run_id := next_run
		next_run += 1

		// Pass 1: Opaque quads front-to-back (highest rank = 2*opaque down to 2). Coalesce consecutive opaque quads
		// sharing the same scissor clip (opaque FLAG_PLAIN quads sample no textures).
		p.opaque_count += opaque
		rank := opaque * 2
		have_cur := false
		cur_clip: [4]f32
		cur_first := 0
		for j := run_hi - 1; j >= run_lo; j -= 1 {
			b := f.batches[j]
			if b.count == 0 { continue }
			for k := b.first + b.count - 1; k >= b.first; k -= 1 {
				inst := f.insts[k]
				if !inst_is_opaque(inst) { continue }
				if !have_cur {
					have_cur = true
					cur_clip = b.clip
					cur_first = len(p.insts)
				} else if b.clip != cur_clip {
					append(&p.batches, Batch{clip = cur_clip, first = cur_first, count = len(p.insts) - cur_first, target = 0})
					append(&p.batch_mode, Depth_Mode.Opaque)
					append(&p.batch_run, run_id)
					cur_clip = b.clip
					cur_first = len(p.insts)
				}
				inst.clip = u32(rank) << 16
				append(&p.insts, inst)
				rank -= 2
			}
		}
		if have_cur && len(p.insts) > cur_first {
			append(&p.batches, Batch{clip = cur_clip, first = cur_first, count = len(p.insts) - cur_first, target = 0})
			append(&p.batch_mode, Depth_Mode.Opaque)
			append(&p.batch_run, run_id)
		}

		// Pass 2: Translucent primitives back-to-front in exact original painter order (odd ranks 1, 3, ..., 2*opaque+1).
		tr_rank := 1
		for j in run_lo ..< run_hi {
			b := f.batches[j]
			if b.count == 0 { continue }
			new_first := len(p.insts)
			for k in b.first ..< b.first + b.count {
				inst := f.insts[k]
				if inst_is_opaque(inst) {
					tr_rank += 2
					continue
				}
				inst.clip = (inst.clip & 0xFFFF) | (u32(tr_rank) << 16)
				if u32(inst.use_tex + 0.5) == KIND_SLUG { depth_slug_append(&p.slug_runs, len(p.insts)) }
				append(&p.insts, inst)
			}
			cnt := len(p.insts) - new_first
			if cnt > 0 {
				nb := b
				nb.first = new_first
				nb.count = cnt
				append(&p.batches, nb)
				append(&p.batch_mode, Depth_Mode.Translucent)
				append(&p.batch_run, run_id)
			}
		}
	}

	p.active = true
	out := f
	out.insts = p.insts[:]
	out.batches = p.batches[:]
	out.slug_runs = p.slug_runs[:]
	return out
}
