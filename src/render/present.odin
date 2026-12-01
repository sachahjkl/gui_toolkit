package render

import "core:fmt"
import "core:math"
import "core:time"
import win "core:sys/windows"
import "vendor:directx/dxgi"
import "../platform"

// Presentation: how frames reach the screen and what became of them.
//
//   * set_present_mode: Vsync (each frame waits for a refresh, `sync_interval` refreshes per frame) or Tearing (shown at
//     once: on a variable refresh display (G-Sync, FreeSync) the refresh follows the frames, the app paces them itself).
//     Tearing needs the system's support (tearing_supported); without it frames are presented with vsync.
//   * wait_frame_slot (api.odin): waits for the swap chain's latency object, signaled when it can take the next frame
//     (LOW_LATENCY: at most one frame queued), taking the window's input meanwhile. Call it at the start of a frame, before
//     reading input. Every wait goes through the renderer: it keeps the object's count exact (latency_presented).
//   * After each present the swap chain's frame statistics say which frame was on screen at which vblank: each frame
//     comes back once as a Displayed_Frame (take_displayed) with the time it reached the screen, the input it was built
//     from (set_frame_input / mark_input) and, in a continuous run of frames, the refreshes it came late for (`missed`).
//     The interval between vblanks is measured from them too (measured_refresh_hz).

Present_Mode :: enum u8 { Vsync, Tearing }

Displayed_Frame :: struct {
	present:   u32,         // the swap chain's present number
	input:     time.Tick,   // earliest input the frame was built from (zero: none given)
	read:      time.Tick,   // when the frame had read its input and began (set_frame_read; zero: not given)
	drawn:     time.Tick,   // when frame_end was called: the frame is built and drawn
	call:      time.Tick,   // when Present was called
	presented: time.Tick,   // when Present returned
	shown:     time.Tick,   // the vblank it reached the screen at
	refreshes: u32,         // vblanks since the previous frame shown, in a continuous run (0: the run starts here)
	missed:    u32,         // of them, those the frame came late for (refreshes - sync interval, Vsync only)
}

@(private) PRESENT_RING :: 256
// Displayed frames nobody took before they are dropped.
@(private) DISPLAYED_KEPT_MAX :: 4 * PRESENT_RING
// DXGI's limit on the sync interval of Present.
@(private) SYNC_INTERVAL_MAX :: 4
// GetFrameStatistics failures in a row before it is not asked again (some remote sessions do not support it).
@(private) STATS_FAILS_MAX :: 64
// Two vblank samples further apart than this many refreshes do not measure the period.
@(private) VBLANK_SAMPLE_MAX_REFRESHES :: 1000
// A measured period out of this range is noise (10 .. 1000 Hz).
@(private) VBLANK_PERIOD_MIN_NS :: 1e6
@(private) VBLANK_PERIOD_MAX_NS :: 1e8
// Weight of a new measure in the running period.
@(private) VBLANK_PERIOD_SMOOTHING :: 0.1
// Refreshes beyond what the frames explain: past this the counters jumped, there is no run to compare to.
@(private) RUN_MAX_REFRESH_JUMP :: 240
// So that n * expected a hair over a whole number by rounding does not allow one refresh more.
@(private) ALLOWED_REFRESHES_EPSILON :: 1e-6

@(private)
Present_Slot :: struct {
	present:    u32,
	input:      time.Tick,
	read, drawn, call: time.Tick,
	presented:  time.Tick,
	continuous: bool,
	interval:   u32,
	expected:   f64,
	mode:       Present_Mode,
}

Present_State :: struct {
	mode:          Present_Mode,
	interval:      u32,                    // refreshes per frame with Vsync (1..4)
	expected:      f64,                    // refreshes per frame of app-timed frames (0: interval)
	tearing_ok:    bool,                   // the system can present with tearing
	mailbox_ok:    bool,                   // ... or in a mailbox: the newest frame shown at the next refresh, no wait
	// the window's frames never wait for the screen (set_present_wait): a window that is not the paced one. On Wayland a
	// present in Fifo waits for the compositor's frame callback, which a window it does not show (covered, closing) never
	// gets: the thread of every window would wait for ever
	no_wait:       bool,
	ring:          [PRESENT_RING]Present_Slot,
	input:         time.Tick,              // set_frame_input for the next present
	read:          time.Tick,              // set_frame_read for the next present
	drawn:         time.Tick,              // frame_end's start (the frame being presented)
	call:          time.Tick,              // the Vulkan backend's present call (d3d11 keeps it in present_frame)
	last_id:       u32,                    // the swap chain's last present number
	probe:         Latency_Probe,          // latency.odin
	continuous:    bool,                   // set_frame_continuous for the next present
	seen_present:  u32,                    // last present the statistics reported on screen
	seen_refresh:  u32,
	have_seen:     bool,
	sync_count:    u32,                    // last (vblank number, time) pair: the refresh period
	sync_tick:     time.Tick,
	period_ns:     f64,                    // measured vblank interval (0: not yet)
	lead_ns:       f64,                    // how long before a vblank a present must be made to be shown at it (the start just in time)
	stats_ok:      bool,                   // the swap chain answers GetFrameStatistics
	stats_fails:   int,
	out:           [dynamic]Displayed_Frame,
	presents, displayed, missed: u64,      // totals
	probe_tick:    time.Tick,
	max_latency:   int,                    // the swap chain's MaximumFrameLatency (0: not set yet = 1)
	latency_debt:  int,                    // counts the latency object holds beyond what the frames in flight justify (latency_presented, latency_lowered)
	slot_taken:    bool,                   // a wait took a count of the latency object and no present used it (a frame that presented nothing keeps it)
	// Direct3D 11 FLIP_SEQUENTIAL requires a full present after creation, ResizeBuffers or SetSourceSize before dirty rects are allowed.
	presented_full: bool,
	last_damage:    Present_Damage,        // damage rects handed to (or skipped by) the last frame_end
}

// Vsync (default) or Tearing (see the package comment). Tearing without system support stays Vsync.
set_present_mode :: proc(r: ^Renderer, mode: Present_Mode) { r.present.mode = mode }

// Whether the frames of the window in use wait for the screen (true: the default). A window other than the paced one says
// false (host does): its frames go out in a mailbox (else with tearing), never waiting for the compositor to show it.
set_present_wait :: proc(r: ^Renderer, wait: bool) { r.present.no_wait = !wait }
present_mode :: proc(r: ^Renderer) -> Present_Mode { return present_call(r.present.mode, r.present.tearing_ok, r.present.interval, true).mode }

// The system can present with tearing (Windows 10 1709+ with a driver that allows it): what variable refresh needs.
tearing_supported :: proc(r: ^Renderer) -> bool { return r.present.tearing_ok }

// Refreshes each frame stays on screen with Vsync: 1 = every refresh, 2 = every other one (half the rate)... up to 4.
set_sync_interval :: proc(r: ^Renderer, n: int) { r.present.interval = u32(clamp(n, 1, SYNC_INTERVAL_MAX)) }

// Refreshes each frame is expected to stay on screen when the app times its frames itself (e.g. 1.33 for 45 frames per
// second on a 60 Hz display): a frame that stays longer missed refreshes. 0 = the sync interval.
set_expected_refreshes :: proc(r: ^Renderer, refreshes: f64) { r.present.expected = max(refreshes, 0) }

// The earliest input the next frame is built from (its event time): Displayed_Frame.input, for input latency.
set_frame_input :: proc(r: ^Renderer, t: time.Tick) { r.present.input = t }

// When the next frame had read its input and began to be built (the end of the wait for it: latency_summary's `wait`).
set_frame_read :: proc(r: ^Renderer, t: time.Tick) { r.present.read = t }

// The next frame follows the previous one without a pause (an animation, scrolling): a refresh it misses is a missed
// frame. A frame after idle time is not continuous (nothing was due in between).
set_frame_continuous :: proc(r: ^Renderer, continuous: bool) { r.present.continuous = continuous }

// Frames that reached the screen since the last call (oldest first). The slice is valid until the next frame_end.
take_displayed :: proc(r: ^Renderer) -> []Displayed_Frame {
	out := r.present.out[:]
	clear(&r.present.out)
	return out
}

// Totals of the window since it was opened (a swap chain made again goes on counting): frames presented, seen on screen, refreshes
// missed in continuous runs.
present_totals :: proc(r: ^Renderer) -> (presents, displayed, missed: u64) {
	return r.present.presents, r.present.displayed, r.present.missed
}

// The vblank interval measured from the frame statistics, as a rate (0: not measured yet).
measured_refresh_hz :: proc(r: ^Renderer) -> f64 { return r.present.period_ns > 0 ? 1e9 / r.present.period_ns : 0 }

// The last vblank a frame of ours was shown at, and the measured period: the grid frames land on (ok false: unknown).
vblank_grid :: proc(r: ^Renderer) -> (last: time.Tick, period_ns: f64, ok: bool) {
	if !r.present.stats_ok || r.present.period_ns <= 0 || r.present.sync_tick._nsec == 0 { return }
	return r.present.sync_tick, r.present.period_ns, true
}

// (qpc_to_tick(qpc): a QueryPerformanceCounter value on core:time's tick scale, present_windows.odin; zero elsewhere,
// present_other.odin)

// Damage rectangles handed to the present of a frame (Present1 dirty rects on Direct3D 11).
// `partial` false and `skipped` false: a full-frame present. `skipped` true: no present was issued.
Present_Damage :: struct {
	partial: bool,
	skipped: bool,
	rects:   [MAX_DAMAGE_RECTS]Damage_Rect,
	count:   int,
}

// The damage handed to (or skipped by) the last frame_end on the current window.
present_damage_last :: proc(r: ^Renderer) -> Present_Damage { return r.present.last_damage }

// Pure: decides whether a present passes dirty rectangles or presents the whole frame, enforcing DXGI flip-model rules
// (full present before the first successful present, after resize / SetSourceSize, or with tearing; rects clamped to
// the presented bounds, empty rects dropped, a single full-bounds rect collapsed to a full present).
present_damage_plan :: proc(have_region, presented_full, allow_tearing: bool, rects: []Damage_Rect, bounds: [2]int) -> (d: Present_Damage) {
	if !have_region || !presented_full || allow_tearing || len(rects) == 0 || bounds.x <= 0 || bounds.y <= 0 {
		return
	}
	for rc in rects {
		if d.count >= MAX_DAMAGE_RECTS { break }
		c := clamp_rect(rc, bounds)
		if rect_empty(c) { continue }
		d.rects[d.count] = c
		d.count += 1
	}
	if d.count == 0 { return }
	if d.count == 1 && d.rects[0] == {0, 0, i32(bounds.x), i32(bounds.y)} {
		return {}
	}
	d.partial = true
	return
}

// Bounds of the presented region of the current surface (never larger than buffer_size or source_size).
@(private)
present_damage_bounds :: proc(r: ^Renderer) -> [2]int {
	b := r.size
	if r.buffer_size.x > 0 && r.buffer_size.y > 0 { b = {min(b.x, r.buffer_size.x), min(b.y, r.buffer_size.y)} }
	if r.source_size.x > 0 && r.source_size.y > 0 { b = {min(b.x, r.source_size.x), min(b.y, r.source_size.y)} }
	return b
}

@(private)
present_damage_for :: proc(r: ^Renderer, allow_tearing: bool) -> Present_Damage {
	return present_damage_plan(r.damage.have_region, r.present.presented_full, allow_tearing, r.damage.rects[:r.damage.count], present_damage_bounds(r))
}

// What one Present is asked for: `sync` refreshes to wait (0: at once), `allow_tearing` the tearing flag (DXGI allows it
// only with sync 0, on a swap chain made for it), `mode` the mode the frame is presented in (Vulkan: IMMEDIATE, MAILBOX or FIFO).
Present_Call :: struct {
	sync:          u32,
	allow_tearing: bool,
	mode:          Present_Mode,
}

// The Present of a frame: the mode asked, whether the system and the swap chain can tear, the sync interval, and
// frame_end's `vsync` (false: at once whatever the mode). Pure.
present_call :: proc(asked: Present_Mode, tearing_ok: bool, interval: u32, vsync: bool) -> Present_Call {
	mode: Present_Mode = asked == .Tearing && tearing_ok ? .Tearing : .Vsync
	sync: u32 = vsync && mode == .Vsync ? clamp(interval, 1, SYNC_INTERVAL_MAX) : 0
	return {sync = sync, allow_tearing = sync == 0 && tearing_ok, mode = mode}
}

// Whether tearing presents are possible on this system (IDXGIFactory5::CheckFeatureSupport).
@(private)
check_tearing :: proc(factory: ^dxgi.IFactory2) -> bool {
	f5: ^dxgi.IFactory5
	if hr_failed(factory->QueryInterface(dxgi.IFactory5_UUID, (^rawptr)(&f5))) || f5 == nil { return false }
	defer f5->Release()
	allow: win.BOOL
	if hr_failed(f5->CheckFeatureSupport(.PRESENT_ALLOW_TEARING, &allow, size_of(allow))) { return false }
	return bool(allow)
}

// A new swap chain: its present numbers start over.
@(private)
present_reset :: proc(r: ^Renderer) {
	p := &r.present
	p.ring = {}
	p.have_seen = false
	p.sync_count, p.sync_tick = 0, {}
	p.stats_ok, p.stats_fails = false, 0
	p.max_latency, p.latency_debt = 1, 0   // (create_swapchain sets 1)
	p.slot_taken = false
	p.presented_full = false
	p.last_damage = {}
}

// The latency object is a semaphore the system raises by the difference when MaximumFrameLatency is raised and does NOT take
// back when it is lowered: after 1 -> 2 -> 1 it holds one count more than a frame slot, every wait returns at once and the
// swap chain queues two frames again (a Present that blocks for a refresh, a frame more between input and screen), for good.
// The surplus is remembered when the latency is lowered and consumed, without waiting, as soon as the object has it to give.
@(private)
latency_lowered :: proc(p: ^Present_State, to: int) {
	cur := max(p.max_latency, 1)
	if to < cur { p.latency_debt += cur - to }
	p.max_latency = to
}

// A frame was presented. Without a count taken before it, the frame releases a count at its retirement that no wait took:
// it stays in the object for good, and each one lets the swap chain queue one frame deeper (a resize spam of frames shown at
// once left the window half a second behind for the rest of the session: src/md/infrastructure/frame-latency-object.md).
@(private)
latency_presented :: proc(p: ^Present_State) {
	if !p.slot_taken { p.latency_debt += 1 }
	p.slot_taken = false
}

// (latency_drain(p, handle): the surplus taken from the latency object; latency_take(p, handle, ...): one count taken for the
// next present, the surplus first. present_windows.odin, present_other.odin)

@(private)
present_destroy :: proc(r: ^Renderer) { delete(r.present.out); delete(r.present.probe.samples) }

// Presents the frame (frame_end) through Present1, passing the frame's dirty rectangles when the flip-model rules allow.
// Returns the HRESULT of Present1.
@(private)
present_frame :: proc(r: ^Renderer, vsync: bool) -> win.HRESULT {
	p := &r.present
	if p.interval == 0 { p.interval = 1 }
	pc := present_call(p.mode, p.tearing_ok && .ALLOW_TEARING in r.swap_flags, p.interval, vsync)
	sync := pc.sync
	flags: dxgi.PRESENT
	if pc.allow_tearing { flags += {.ALLOW_TEARING} }
	plan := present_damage_for(r, pc.allow_tearing)
	// If d3d_damage_show only copied dirty rects to the back buffer, a full present (e.g. tearing) needs the whole frame first.
	if !plan.partial && r.damage.copied_partial {
		when USE_D3D11 { d3d_damage_show_full(r, r.frame_tex) }
		r.damage.copied_partial = false
	}
	rects: [MAX_DAMAGE_RECTS]dxgi.RECT
	params: dxgi.PRESENT_PARAMETERS
	if plan.partial {
		for i in 0 ..< plan.count {
			rc := plan.rects[i]
			rects[i] = {left = rc.x0, top = rc.y0, right = rc.x1, bottom = rc.y1}
		}
		params.DirtyRectsCount = u32(plan.count)
		params.pDirtyRects = &rects[0]
	}
	p.last_damage = plan
	call := time.tick_now()
	ps := profile_present_begin(r)
	hr := r.swapchain->Present1(sync, flags, &params)
	if plan.partial && hr == dxgi.ERROR_INVALID_CALL {
		// Defensive fallback if a driver or Wine rejects dirty rects: copy full target and retry full-frame Present1.
		when USE_D3D11 {
			if r.damage.copied_partial { d3d_damage_show_full(r, r.frame_tex); r.damage.copied_partial = false }
		}
		p.presented_full = false
		full_params: dxgi.PRESENT_PARAMETERS
		p.last_damage = {}
		hr = r.swapchain->Present1(sync, flags, &full_params)
	}
	profile_present_end(r, ps)
	now := time.tick_now()
	if hr == 0 { p.presented_full = true }   // S_OK only: DXGI_STATUS_OCCLUDED did not flip the chain
	if hr_failed(hr) { p.presented_full = false; return hr }
	if r.latency_handle != nil { latency_presented(p) } else { p.slot_taken = false }
	p.presents += 1
	id: u32
	if hr_ok(r.swapchain->GetLastPresentCount(&id)) {
		p.last_id = id
		p.ring[id % PRESENT_RING] = Present_Slot{present = id, input = p.input, read = p.read, drawn = p.drawn, call = call, presented = now, continuous = p.continuous, interval = max(sync, 1), expected = p.expected > 0 ? p.expected : f64(max(sync, 1)), mode = pc.mode}
	}
	p.input, p.read = {}, {}
	present_collect(r)
	when RENDER_PROBE { present_probe(r, now) }
	return hr
}

// Reads the frame statistics: a frame newly on screen becomes a Displayed_Frame.
@(private)
present_collect :: proc(r: ^Renderer) {
	p := &r.present
	if p.stats_fails > STATS_FAILS_MAX { p.stats_ok = false; return }   // not supported here (some remote sessions): stop asking
	st: dxgi.FRAME_STATISTICS
	hr := r.swapchain->GetFrameStatistics(&st)
	if hr == dxgi.ERROR_FRAME_STATISTICS_DISJOINT { p.have_seen = false; p.sync_count = 0; return }
	if hr_failed(hr) { p.stats_fails += 1; return }
	p.stats_ok = true
	p.stats_fails = 0
	if p.probe.on && p.last_id >= st.PresentCount { latency_probe_depth(&p.probe, u64(p.last_id - st.PresentCount)) }
	sync := qpc_to_tick(i64(st.SyncQPCTime))
	// the vblank period from two (vblank number, time) samples
	if p.sync_count != 0 && st.SyncRefreshCount > p.sync_count && st.SyncRefreshCount - p.sync_count < VBLANK_SAMPLE_MAX_REFRESHES {
		per := f64(sync._nsec - p.sync_tick._nsec) / f64(st.SyncRefreshCount - p.sync_count)
		if per > VBLANK_PERIOD_MIN_NS && per < VBLANK_PERIOD_MAX_NS {
			p.period_ns = p.period_ns == 0 ? per : p.period_ns + (per - p.period_ns) * VBLANK_PERIOD_SMOOTHING
		}
	}
	if st.SyncRefreshCount != p.sync_count { p.sync_count, p.sync_tick = st.SyncRefreshCount, sync }
	if p.have_seen && st.PresentCount == p.seen_present { return }
	if p.have_seen && st.PresentCount < p.seen_present { p.have_seen = false }   // counters started over
	slot := p.ring[st.PresentCount % PRESENT_RING]
	if slot.present != st.PresentCount { slot = {} }
	// when it showed: SyncQPCTime is the latest vblank; the frame came PresentRefreshCount - SyncRefreshCount before
	shown := sync
	if p.period_ns > 0 && st.SyncRefreshCount >= st.PresentRefreshCount {
		shown._nsec -= i64(f64(st.SyncRefreshCount - st.PresentRefreshCount) * p.period_ns)
	}
	d := Displayed_Frame{present = st.PresentCount, input = slot.input, read = slot.read, drawn = slot.drawn, call = slot.call, presented = slot.presented, shown = shown}
	// (the deadline before a vblank, from the frame's present and the vblank DXGI says it reached)
	if slot.call._nsec != 0 { platform.vblank_lead_learn(&p.lead_ns, slot.call._nsec, shown._nsec, p.period_ns) }
	// counters that go back or jump far (the swap chain was out of view, the display mode changed): no run to compare to
	run := p.have_seen && st.PresentCount > p.seen_present && st.PresentCount - p.seen_present < PRESENT_RING &&
	       st.PresentRefreshCount > p.seen_refresh && st.PresentRefreshCount - p.seen_refresh <= (st.PresentCount - p.seen_present) * slot.interval + RUN_MAX_REFRESH_JUMP
	// every frame since the last one seen followed its previous one without a pause
	for id := p.seen_present + 1; run && id <= st.PresentCount; id += 1 {
		s := p.ring[id % PRESENT_RING]
		if s.present != id || !s.continuous { run = false }
	}
	if run {
		frames := st.PresentCount - p.seen_present
		d.refreshes = st.PresentRefreshCount - p.seen_refresh
		// app-timed frames land on whole refreshes: n frames span at most ceil(n * expected) of them
		allowed := u32(math.ceil(f64(frames) * max(slot.expected, 1) - ALLOWED_REFRESHES_EPSILON))
		if slot.mode == .Vsync && d.refreshes > allowed { d.missed = d.refreshes - allowed }
	}
	p.seen_present, p.seen_refresh, p.have_seen = st.PresentCount, st.PresentRefreshCount, true
	p.displayed += 1
	p.missed += u64(d.missed)
	present_publish(p, d)
}

// A frame that reached the screen: kept for take_displayed, and measured when the latency probe is on.
@(private)
present_publish :: proc(p: ^Present_State, d: Displayed_Frame) {
	if len(p.out) >= DISPLAYED_KEPT_MAX { clear(&p.out) }   // nobody takes them: keep only recent ones
	append(&p.out, d)
	latency_probe_add(&p.probe, d)
}

// RENDER_PROBE: once per second, frames, misses, input -> screen latency and the measured refresh rate.
@(private)
present_probe :: proc(r: ^Renderer, now: time.Tick) {
	p := &r.present
	if time.tick_diff(p.probe_tick, now) < time.Second { return }
	p.probe_tick = now
	lat, n: f64
	for d in p.out { if d.input._nsec != 0 && d.shown._nsec > d.input._nsec { lat += f64(d.shown._nsec - d.input._nsec) / 1e6; n += 1 } }
	fmt.eprintf("render: %d presents, %d shown, %d missed | input -> screen %.1f ms (%d samples) | %.2f Hz measured | %v\n",
		p.presents, p.displayed, p.missed, n > 0 ? lat / n : 0, int(n), measured_refresh_hz(r), present_mode(r))
}
