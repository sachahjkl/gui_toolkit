// render_bench: fixed headless showcase and synthetic render scenes at 1x and 2x.
// Prints CPU frame time, GPU pass timestamps, instance counts and bytes uploaded per frame.
//   tk render_bench [-only:name,name] [-scale:1|2|both] [-frames:N] [-gpu]
package render_bench

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "../../examples/showcase"
import "gt:draw"
import "gt:font"
import "gt:platform"
import "gt:render"

LOGICAL_SIZE :: [2]int{1280, 720}
DPI_1X :: 96
DPI_2X :: 192
WARMUP_FRAMES :: 4
DEFAULT_FRAMES :: 8

Scene_Kind :: enum { Showcase, Rounded_Rects, Overdraw, Polygons, Blur }

Bench_Scene :: struct {
	name: string,
	kind: Scene_Kind,
	args: []string,
}

SCENES := [?]Bench_Scene{
	{"controls",       .Showcase,      {"--scene=controls", "--theme=Midnight", "--size=1280x720"}},
	{"controls_glass", .Showcase,      {"--scene=controls", "--theme=Aero", "--finish=glass", "--size=1280x720"}},
	{"settings",       .Showcase,      {"--scene=settings", "--theme=Graphite", "--page=appearance", "--size=1280x720"}},
	{"graph",          .Showcase,      {"--scene=graph", "--theme=Graphite", "--size=1280x720"}},
	{"themes",         .Showcase,      {"--scene=themes", "--theme=Graphite", "--size=1280x720"}},
	{"rounded_rects",  .Rounded_Rects, nil},
	{"overdraw",       .Overdraw,      nil},
	{"polygons",       .Polygons,      nil},
	{"blur",           .Blur,          nil},
}

Row :: struct {
	scene:         string,
	scale:         int,
	cpu_ms:        f64,
	insts:         int,
	slug_insts:    int,
	opaque_insts:  int,
	clip_points:   int,
	batches:       int,
	draw_calls:    int,
	first_bytes:   int,   // full upload bytes on first frame
	steady_bytes:  int,   // upload bytes on a steady unchanged frame
	steady_inst_b: int,   // instance bytes on a steady unchanged frame
	gpu_ok:        bool,
	gpu_ms:        f32,
	draw_frame_ms: f32,
	draw_layer_ms: f32,
	filter_ms:     f32,
	copy_clr_ms:   f32,
	upload_ms:     f32,
}

main :: proc() {
	only := make([dynamic]string)
	defer delete(only)
	scales := [2]bool{true, true}
	frames := DEFAULT_FRAMES
	use_gpu := false

	for a in os.args[1:] {
		switch {
		case a == "-gpu":
			use_gpu = true
		case strings.has_prefix(a, "-only:"):
			for s in strings.split(a[len("-only:"):], ",") {
				if s != "" { append(&only, s) }
			}
		case strings.has_prefix(a, "-scale:"):
			v := a[len("-scale:"):]
			switch v {
			case "1":    scales = {true, false}
			case "2":    scales = {false, true}
			case "both": scales = {true, true}
			case:
				fmt.eprintfln("render_bench: -scale must be 1, 2 or both (got %q)", v)
				os.exit(2)
			}
		case strings.has_prefix(a, "-frames:"):
			n, ok := strconv.parse_int(a[len("-frames:"):])
			if !ok || n < 1 {
				fmt.eprintfln("render_bench: -frames must be >= 1 (got %q)", a)
				os.exit(2)
			}
			frames = n
		case:
			fmt.eprintfln("render_bench: unknown flag %q (-only:a,b -scale:1|2|both -frames:N -gpu)", a)
			os.exit(2)
		}
	}

	adapter_printed := false
	rows := make([dynamic]Row)
	defer delete(rows)

	for sc in SCENES {
		if len(only) > 0 && !contains(only[:], sc.name) { continue }
		for si in 0 ..< 2 {
			if !scales[si] { continue }
			scale := si == 0 ? 1 : 2
			row, info, ok := run_scene(sc, scale, frames, use_gpu)
			if !ok {
				fmt.eprintfln("render_bench: scene %s @%dx failed", sc.name, scale)
				os.exit(1)
			}
			if !adapter_printed {
				adapter_printed = true
				note := info.software ? " (software: GPU ms indicative only)" : ""
				fmt.printfln("render_bench: backend=%s adapter=%q api=%s%s frames=%d", render.backend_name(), info.name, info.api, note, frames)
			}
			delete(info.name)
			delete(info.api)
			append(&rows, row)
		}
	}

	fmt.println("")
	fmt.printfln("%-15s %3s | %7s | %6s %5s %5s %5s %4s %4s | %9s %9s %9s | %7s %7s %7s %7s %7s %7s",
		"scene", "dpi", "cpu_ms", "insts", "slug", "opaq", "cpts", "bat", "drw", "up_1st_B", "up_std_B", "inst_std", "gpu_ms", "frame", "layer", "filter", "cpy/clr", "upload")
	fmt.println("----------------+-----+---------+-------------------------------------+-------------------------------+-----------------------------------------------")
	for r in rows {
		if r.gpu_ok {
			fmt.printfln("%-15s %2dx | %7.2f | %6d %5d %5d %5d %4d %4d | %9d %9d %9d | %7.3f %7.3f %7.3f %7.3f %7.3f %7.3f",
				r.scene, r.scale, r.cpu_ms, r.insts, r.slug_insts, r.opaque_insts, r.clip_points, r.batches, r.draw_calls,
				r.first_bytes, r.steady_bytes, r.steady_inst_b,
				r.gpu_ms, r.draw_frame_ms, r.draw_layer_ms, r.filter_ms, r.copy_clr_ms, r.upload_ms)
		} else {
			fmt.printfln("%-15s %2dx | %7.2f | %6d %5d %5d %5d %4d %4d | %9d %9d %9d |     n/a     n/a     n/a     n/a     n/a     n/a",
				r.scene, r.scale, r.cpu_ms, r.insts, r.slug_insts, r.opaque_insts, r.clip_points, r.batches, r.draw_calls,
				r.first_bytes, r.steady_bytes, r.steady_inst_b)
		}
	}
}

@(private = "file")
contains :: proc(list: []string, s: string) -> bool {
	for x in list { if x == s { return true } }
	return false
}

@(private = "file")
median :: proc(xs: []f64) -> f64 {
	if len(xs) == 0 { return 0 }
	tmp := make([]f64, len(xs), context.temp_allocator)
	copy(tmp, xs)
	slice.sort(tmp)
	return tmp[len(tmp) / 2]
}

@(private = "file")
run_scene :: proc(sc: Bench_Scene, scale, frames: int, use_gpu: bool) -> (row: Row, info: render.Adapter_Info, ok: bool) {
	if sc.kind == .Showcase {
		return run_showcase(sc, scale, frames, use_gpu)
	}
	return run_synthetic(sc, scale, frames, use_gpu)
}

@(private = "file")
fill_gpu_profile :: proc(row: ^Row, r: ^render.Renderer) {
	p, have := render.gpu_profile(r)
	if !have { return }
	row.gpu_ok = true
	row.gpu_ms = p.total_ms
	row.draw_frame_ms = p.steps[.Draw_Frame].ms
	row.draw_layer_ms = p.steps[.Draw_Layer].ms
	row.filter_ms = p.steps[.Blur].ms + p.steps[.Color].ms + p.steps[.Downsample].ms + p.steps[.Shadow].ms + p.steps[.Mask].ms
	row.copy_clr_ms = p.steps[.Copy].ms + p.steps[.Clear].ms
	row.upload_ms = p.steps[.Upload].ms
}

@(private = "file")
run_showcase :: proc(sc: Bench_Scene, scale, frames: int, use_gpu: bool) -> (row: Row, info: render.Adapter_Info, ok: bool) {
	app := showcase.open({args = sc.args, headless = true, gpu = use_gpu})
	if app == nil { return {}, {}, false }
	defer showcase.close(app)

	r := &app.shared.r
	raw_info := render.adapter_info(r)
	info = {name = strings.clone(raw_info.name), api = strings.clone(raw_info.api), software = raw_info.software}
	dpi := scale == 2 ? DPI_2X : DPI_1X
	platform.set_offscreen_dpi(app.main.win, dpi)
	render.resize(r, app.main.win.size)
	// Disable partial redraw so every measured frame draws the whole scene.
	render.set_partial_redraw(r, false)
	render.set_gpu_profile(r, true)
	render.set_depth_pass(r, true)

	// Settle layout and one-shot scene setups (e.g. graph_fit on build 2).
	first_bytes := 0
	for i in 0 ..< WARMUP_FRAMES {
		showcase.frame(app)
		if i == 0 { first_bytes = render.frame_stats(r).upload_bytes }
	}

	// Heap-allocated because host_frame clears context.temp_allocator at the end of every frame.
	times := make([dynamic]f64, 0, frames)
	defer delete(times)
	n_run := max(frames, 6)
	for _ in 0 ..< n_run {
		t0 := time.tick_now()
		showcase.frame(app)
		append(&times, time.duration_milliseconds(time.tick_since(t0)))
	}
	// Flush GPU work so timestamp query maps complete before reading gpu_profile.
	px := render.read_pixels(r)
	delete(px)
	showcase.frame(app)

	st := render.frame_stats(r)
	row = Row{
		scene = sc.name, scale = scale,
		cpu_ms = median(times[:]),
		insts = st.insts, slug_insts = st.slug_insts, opaque_insts = st.opaque_insts,
		clip_points = st.clip_points, batches = st.batches, draw_calls = st.draw_calls,
		first_bytes = first_bytes, steady_bytes = st.upload_bytes, steady_inst_b = st.inst_bytes,
	}
	fill_gpu_profile(&row, r)
	return row, info, true
}

@(private = "file")
run_synthetic :: proc(sc: Bench_Scene, scale, frames: int, use_gpu: bool) -> (row: Row, info: render.Adapter_Info, ok: bool) {
	size := [2]int{LOGICAL_SIZE.x * scale, LOGICAL_SIZE.y * scale}
	r: render.Renderer
	if !render.init_offscreen(&r, size, software = !use_gpu) { return {}, {}, false }
	defer render.destroy(&r)
	raw_info := render.adapter_info(&r)
	info = {name = strings.clone(raw_info.name), api = strings.clone(raw_info.api), software = raw_info.software}

	fonts: font.State
	font.init(&fonts)
	defer font.destroy(&fonts)

	dc: draw.Context
	draw.init(&dc, &r, &fonts)
	defer draw.destroy(&dc)

	render.set_partial_redraw(&r, false)
	render.set_gpu_profile(&r, true)
	render.set_depth_pass(&r, true)
	render.set_corner_smoothing(&r, 1)

	submit_one :: proc(r: ^render.Renderer, dc: ^draw.Context, sc: Bench_Scene, size: [2]int, scale: int) {
		render.frame_begin(r, {0.06, 0.07, 0.09, 1})
		draw.begin_frame(dc, {f32(size.x), f32(size.y)})
		s := f32(scale)
		#partial switch sc.kind {
		case .Rounded_Rects:
			// 20 large overlapping rounded cards (400x240 logical px, radius 16) with 1px borders.
			for i in 0 ..< 20 {
				x := f32(20 + (i % 5) * 195) * s
				y := f32(20 + (i / 5) * 145) * s
				w := 400 * s
				h := 240 * s
				v := 0.12 + f32(i % 7) * 0.03
				col := draw.Color{v, v + 0.02, v + 0.05, 1}
				draw.rect(dc, {{x, y}, {x + w, y + h}}, col, 16 * s)
				draw.rect(dc, {{x, y}, {x + w, y + h}}, {0.35, 0.4, 0.5, 0.8}, 16 * s, border = 1 * s, backdrop = col)
			}
		case .Overdraw:
			// 16 stacked opaque full-window panels (with rounded corners) and translucent overlays between them.
			for i in 0 ..< 16 {
				pad := f32(i * 12) * s
				v := 0.08 + f32(i) * 0.04
				draw.rect(dc, {{pad, pad}, {f32(size.x) - pad, f32(size.y) - pad}}, {v, v * 0.9, v * 1.1, 1}, 12 * s)
				// translucent inner accent strip covered by subsequent panels
				draw.rect(dc, {{pad + 20 * s, pad + 20 * s}, {f32(size.x) - pad - 20 * s, pad + 100 * s}}, {0.2, 0.5, 0.9, 0.35}, 8 * s)
			}
		case .Polygons:
			// 24 filled 64-vertex star polygons (path_fill) + stroked cubic curves (path_stroke).
			p := draw.path_make()
			defer draw.path_destroy(&p)
			for i in 0 ..< 24 {
				cx := f32(110 + (i % 6) * 210) * s
				cy := f32(100 + (i / 6) * 170) * s
				draw.path_clear(&p)
				pts :: 64
				for k in 0 ..< pts {
					ang := f32(k) * (2 * math.PI / pts)
					rad := ((k & 1) == 0 ? 85.0 : 38.0) * s
					pt := draw.Vec2{cx + math.cos(ang) * rad, cy + math.sin(ang) * rad}
					if k == 0 { draw.path_move_to(&p, pt) } else { draw.path_line_to(&p, pt) }
				}
				draw.path_close(&p)
				col := draw.Color{0.2 + f32(i % 5) * 0.14, 0.35 + f32((i / 5) % 4) * 0.12, 0.65, 0.9}
				draw.path_fill(dc, &p, col)
				draw.path_stroke(dc, &p, 2 * s, {0.9, 0.95, 1, 1})
			}
		case .Blur:
			// Rich background cards + two large frosted-glass backdrop panels (sigma 8 and 16 logical px: 16 and 32 px at 2x).
			for i in 0 ..< 16 {
				x := f32(20 + (i % 4) * 310) * s
				y := f32(20 + (i / 4) * 170) * s
				draw.rect(dc, {{x, y}, {x + 280 * s, y + 145 * s}}, {0.15 + f32(i % 4) * 0.12, 0.25 + f32(i / 4) * 0.1, 0.55, 1}, 12 * s)
			}
			f1 := [1]draw.Filter{draw.filter_blur(8 * s)}
			draw.backdrop(dc, {{40 * s, 40 * s}, {620 * s, 680 * s}}, {16 * s, 16 * s, 16 * s, 16 * s}, f1[:])
			f2 := [1]draw.Filter{draw.filter_blur(16 * s)}
			draw.backdrop(dc, {{660 * s, 40 * s}, {1240 * s, 680 * s}}, {16 * s, 16 * s, 16 * s, 16 * s}, f2[:])
		}
		draw.end_frame(dc)
		render.frame_end(r)
	}

	first_bytes := 0
	for i in 0 ..< WARMUP_FRAMES {
		submit_one(&r, &dc, sc, size, scale)
		if i == 0 { first_bytes = render.frame_stats(&r).upload_bytes }
	}

	times := make([dynamic]f64, 0, frames)
	defer delete(times)
	n_run := max(frames, 6)
	for _ in 0 ..< n_run {
		t0 := time.tick_now()
		submit_one(&r, &dc, sc, size, scale)
		append(&times, time.duration_milliseconds(time.tick_since(t0)))
	}
	px := render.read_pixels(&r)
	delete(px)
	submit_one(&r, &dc, sc, size, scale)

	st := render.frame_stats(&r)
	row = Row{
		scene = sc.name, scale = scale,
		cpu_ms = median(times[:]),
		insts = st.insts, slug_insts = st.slug_insts, opaque_insts = st.opaque_insts,
		clip_points = st.clip_points, batches = st.batches, draw_calls = st.draw_calls,
		first_bytes = first_bytes, steady_bytes = st.upload_bytes, steady_inst_b = st.inst_bytes,
	}
	fill_gpu_profile(&row, &r)
	return row, info, true
}
