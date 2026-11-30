package render

import "core:testing"
import "core:time"

// The latency probe's arithmetic (latency.odin). No clocks: instants are made up, nothing here asserts on a duration of the machine.

@(private = "file")
at :: proc(ms: f64) -> time.Tick { return time.Tick{_nsec = i64(ms * 1e6) + 1} }

@(test)
latency_sample_splits_a_frame_into_its_stages :: proc(t: ^testing.T) {
	d := Displayed_Frame{input = at(100), read = at(101), drawn = at(101.5), call = at(102), presented = at(103), shown = at(120)}
	s, ok := latency_sample_of(d)
	testing.expect(t, ok)
	near :: proc(a, b: f32) -> bool { return abs(a - b) < 1e-3 }
	testing.expect(t, near(s.wait, 1) && near(s.work, 1) && near(s.present, 1) && near(s.scan, 17) && near(s.total, 20), "stages")
	testing.expect(t, near(s.wait + s.work + s.present + s.scan, s.total), "the stages add up to the total")
}

@(test)
latency_sample_ignores_frames_without_input :: proc(t: ^testing.T) {
	d := Displayed_Frame{read = at(1), call = at(2), presented = at(3), shown = at(10)}
	_, ok := latency_sample_of(d)
	testing.expect(t, !ok, "no input: not a sample")
	d.input = at(0.5)
	d.read = {}
	_, ok = latency_sample_of(d)
	testing.expect(t, !ok, "an instant missing: not a sample")
	d.read = at(1)
	d.shown = at(0.2)
	_, ok = latency_sample_of(d)
	testing.expect(t, !ok, "shown before the input: not a sample")
}

@(test)
latency_summary_percentiles :: proc(t: ^testing.T) {
	samples := make([]Latency_Sample, 100, context.temp_allocator)
	for &s, i in samples { s = Latency_Sample{total = f32(i + 1), wait = 1} }   // 1 .. 100
	sum := latency_summarize(samples)
	testing.expect_value(t, sum.samples, 100)
	testing.expect_value(t, sum.total.p50, 50)
	testing.expect_value(t, sum.total.p95, 95)
	testing.expect_value(t, sum.total.max, 100)
	testing.expect(t, abs(sum.total.mean - 50.5) < 1e-3)
	testing.expect_value(t, sum.wait.p50, 1)
	testing.expect_value(t, latency_summarize(nil).samples, 0)
}

// Nothing is recorded unless the probe is on; the ring keeps the latest samples; a reset empties it.
@(test)
latency_probe_records_only_when_on :: proc(t: ^testing.T) {
	p: Latency_Probe
	defer delete(p.samples)
	d := Displayed_Frame{input = at(0.5), read = at(1), call = at(2), presented = at(3), shown = at(10)}
	latency_probe_add(&p, d)
	testing.expect_value(t, len(p.samples), 0)
	p.on = true
	for _ in 0 ..< LATENCY_RING + 10 { latency_probe_add(&p, d) }
	testing.expect_value(t, len(p.samples), LATENCY_RING)
	testing.expect_value(t, p.frames, u64(LATENCY_RING + 10))
	d.input = {}
	latency_probe_add(&p, d)
	testing.expect_value(t, p.with_input, u64(LATENCY_RING + 10))
}

// Projected vblank time respects the learned compositor lead (Wayland/X11) and sync interval, matching platform.jit_start.
@(test)
wgpu_present_shown_projects_with_compositor_lead :: proc(t: ^testing.T) {
	P60 :: 16_666_667.0
	sync: i64 = 1_000_000_000
	now := sync + 2_000_000   // 2 ms after last vblank
	// Small GPU margin (Windows DWM): lands on next vblank (+1 period).
	s1, a1 := wgpu_present_shown_ns(sync, now, P60, PRESENT_GPU_MARGIN_NS, 1)
	testing.expect_value(t, a1, u64(1))
	testing.expect_value(t, s1, sync + i64(P60))
	// Full-period compositor lead (Sway composes a period ahead): lands two refreshes after sync (+2 periods).
	s2, a2 := wgpu_present_shown_ns(sync, now, P60, P60, 1)
	testing.expect_value(t, a2, u64(2))
	testing.expect_value(t, s2, sync + i64(2 * P60))
	// Sync interval 2 adds one extra refresh.
	s3, a3 := wgpu_present_shown_ns(sync, now, P60, PRESENT_GPU_MARGIN_NS, 2)
	testing.expect_value(t, a3, u64(2))
	testing.expect_value(t, s3, sync + i64(2 * P60))
}

// A skipped partial frame clears input/read timestamps so they never leak into a later frame.
@(test)
skipped_frame_clears_input_timestamps :: proc(t: ^testing.T) {
	r: Renderer
	if !init_offscreen(&r, {64, 64}, warp = true) {
		testing.expect(t, false, "offscreen renderer starts")
		return
	}
	defer destroy(&r)
	set_partial_redraw(&r, true)
	frame := Frame_Data{}
	// First frame establishes the kept target.
	frame_begin(&r, {0, 0, 0, 1})
	damage_begin(&r)
	damage_add(&r, {0, 0, 64, 64})
	frame_submit(&r, frame)
	frame_end(&r)
	// Second frame has input timestamps but zero damage (skip_present).
	set_frame_input(&r, at(10))
	set_frame_read(&r, at(11))
	frame_begin(&r, {0, 0, 0, 1})
	damage_begin(&r)
	frame_submit(&r, frame)
	frame_end(&r)
	testing.expect(t, present_damage_last(&r).skipped, "second frame skipped")
	testing.expect_value(t, r.present.input._nsec, i64(0))
	testing.expect_value(t, r.present.read._nsec, i64(0))
}
