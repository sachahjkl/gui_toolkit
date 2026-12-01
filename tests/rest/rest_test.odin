// The device at rest (src/md/infrastructure/device-rest.md): a renderer lets its device go and draws the same picture when
// a window shows again; the host rests a Shared whose windows are all hidden after its delay. Linux: the rest is the CPU
// stage's, Linux's on wgpu (lavapipe here).
//   odin run tools/run_tests -- rest
package rest_test

import "base:runtime"
import "core:fmt"
import "core:testing"
import "core:time"
import desktop "gt:desktop"
import "gt:draw"
import host "gt:host"
import "gt:platform"
import "gt:render"
import "gt:testkit/session"
import "gt:ui"

@(private = "file") LOGO_PNG :: #load("../../site/img/logo.png")
@(private = "file") SIZE :: [2]int{360, 240}
// The longest a wait for a condition goes on (a loaded machine, lavapipe).
@(private = "file") BOUND :: 20 * time.Second
@(private = "file") TEX_SIDE :: 16

@(private = "file")
Scene :: struct {
	menu:   ui.Shell_Menu,
	opened: bool,
	pixels: [TEX_SIDE * TEX_SIDE * 4]u8,   // a program's picture, straight RGBA8
	kept:   render.Kept_Texture,
}

// Text, the program's logo, a program's picture kept by render.Kept_Texture, and a menu whose item has an icon: every
// owner of a texture a frame of a program has.
@(private = "file")
scene_build :: proc(s: ^session.Session) {
	sc := (^Scene)(s.user)
	ui.next({width = ui.px(200), height = ui.px(30)})
	ui.label("at rest###rest_label")
	ui.logo("###rest_logo", 64)
	ui.next({width = ui.px(64), height = ui.px(64)})
	b := ui.build_box({}, "###rest_picture")
	b.custom, b.custom_user = proc(b: ^ui.Box, user: rawptr, dc: ^draw.Context) {
		sc := (^Scene)(user)
		if t := render.kept_texture(dc.renderer, &sc.kept, sc.pixels[:], TEX_SIDE, TEX_SIDE, mips = false); t != 0 {
			draw.image(dc, t, b.rect)
		}
	}, sc
	if !sc.opened {
		sc.opened = true
		ui.menu_open("###rest_menu", ui.Vec2{200, 20})
	}
	if ui.menu("###rest_menu") {
		_ = ui.shell_menu_items(&sc.menu, "sh", invoke = false)
	}
}

// The scene's first frames: the logo decoded (a chore), the menu's icon given, the picture drawn; what they show.
@(private = "file")
scene_start :: proc(t: ^testing.T, sc: ^Scene) -> (s: ^session.Session, before: session.Image) {
	for i in 0 ..< TEX_SIDE * TEX_SIDE {
		sc.pixels[i * 4], sc.pixels[i * 4 + 1], sc.pixels[i * 4 + 2], sc.pixels[i * 4 + 3] = u8(i * 7), u8(255 - i), 90, 255
	}
	began := time.tick_now()
	s = session.start(t, {build = scene_build, user = sc, size = SIZE})
	device, _, pipes, count := render.wgpu_costs(s.renderer)
	fmt.printfln("rest: a start's first frame took %.1f ms: the device %.1f ms, %d pipelines %.1f ms", time.duration_milliseconds(time.tick_since(began)), device, count, pipes)
	ui.set_logo(s.state, {LOGO_PNG})
	sc.menu.state = s.state
	sc.menu.serial = 1
	icon := [4 * 8 * 8]u8{}
	for i in 0 ..< 64 { icon[i * 4], icon[i * 4 + 1], icon[i * 4 + 2], icon[i * 4 + 3] = 30, 200, 120, 255 }
	items := [?]desktop.Context_Item{{id = 1, label = "With an icon", icon = {rgba = icon[:], size = {8, 8}}}}
	ui.shell_menu_apply(&sc.menu, 1, desktop.context_items_clone(items[:], runtime.heap_allocator()))
	began = time.tick_now()
	for !ui.logo_ready(s.state) && time.tick_since(began) < BOUND { session.frame(s) }
	testing.expect(t, ui.logo_ready(s.state), "the logo is decoded")
	session.frames(s, 3)
	testing.expect(t, session.find_text(s, "With an icon") != nil, "the menu shows its item")
	before = session.capture(s)
	return
}

// What the frames show, as a share of the pixels that differ (for a message).
@(private = "file")
differ :: proc(a, b: session.Image) -> int { return session.count_different(a, b, 0) }

// After a rest the renderer holds no device; the frame after it draws what the frame before it drew: the text, the
// logo, the menu's icon, a program's picture.
@(test)
a_rest_keeps_every_picture :: proc(t: ^testing.T) {
	sc := new(Scene)
	defer free(sc)
	defer ui.shell_menu_destroy(&sc.menu)
	s, before := scene_start(t, sc)
	testing.expect(t, render.rest(s.renderer), "the renderer rests")
	testing.expect(t, !render.has_device(s.renderer), "no device at rest")
	testing.expect(t, render.resting(s.renderer), "it says it rests")
	render.wake(s.renderer)
	began := time.tick_now()
	session.frame(s)
	took := time.tick_since(began)
	device, _, pipes, count := render.wgpu_costs(s.renderer)
	fmt.printfln("rest: wake took %.1f ms (render.wake, then the frame that ended the rest): the device %.1f ms, %d pipelines %.1f ms",
		time.duration_milliseconds(took), device, count, pipes)
	began = time.tick_now()
	session.frame(s)
	fmt.printfln("rest: the next frame took %.1f ms", time.duration_milliseconds(time.tick_since(began)))
	testing.expect(t, render.has_device(s.renderer), "a device after the frame")
	testing.expect(t, !render.resting(s.renderer), "awake")
	after := session.capture(s)
	n := differ(before, after)
	if n > 0 { session.save_png(s, "after_rest.png") }
	testing.expectf(t, n == 0, "%d pixels differ after the rest", n)
	// (and again: a second rest is the same as the first)
	testing.expect(t, render.rest(s.renderer), "a second rest")
	session.frame(s)
	testing.expectf(t, differ(before, session.capture(s)) == 0, "the second rest's frame")
}

// A device lost and recovered gives each texture back empty: every owner uploads its pixels again (the frame after the
// recovery may still show the glyph pages empty: they are reset at the next frame's start).
@(test)
a_lost_device_keeps_every_picture :: proc(t: ^testing.T) {
	sc := new(Scene)
	defer free(sc)
	defer ui.shell_menu_destroy(&sc.menu)
	s, before := scene_start(t, sc)
	render.simulate_device_loss(s.renderer)
	session.frames(s, 2)
	n := differ(before, session.capture(s))
	if n > 0 { session.save_png(s, "after_loss.png") }
	testing.expectf(t, n == 0, "%d pixels differ after the recovery", n)
}

@(private = "file")
probe_build :: proc(h: ^host.Host, size: host.Vec2) { ui.label("host at rest###probe") }

// A window hidden longer than Shared.rest_after: its renderer rests, by the thread's wait alone (the program calls no host
// procedure while it waits); shown again, its next frame draws, within a bound.
@(test)
a_hidden_window_rests_and_comes_back :: proc(t: ^testing.T) {
	sh: host.Shared
	sh.rest_after = 30 * time.Millisecond
	h := new(host.Host)
	defer free(h)
	if !host.host_open(h, &sh, {title = "rest test", size = SIZE, headless = true}, probe_build) { testing.fail_now(t, "no renderer") }
	defer host.host_close(h)
	for _ in 0 ..< 3 { host.host_frame(h) }
	before := render.read_pixels(&sh.r, context.temp_allocator)
	testing.expect(t, render.has_device(&sh.r), "a device while it shows")
	host.host_hide(h)
	began := time.tick_now()
	for !render.resting(&sh.r) && time.tick_since(began) < BOUND { platform.wait_event(h.win, 0) }
	testing.expect(t, render.resting(&sh.r), "hidden past its delay, it rests")
	testing.expect(t, !render.has_device(&sh.r), "no device at rest")
	shown := time.tick_now()
	host.host_show(h)
	for render.resting(&sh.r) && time.tick_since(shown) < BOUND { host.host_frame(h) }
	took := time.tick_since(shown)
	fmt.printfln("rest: host_show to the first frame drawn: %.1f ms", time.duration_milliseconds(took))
	testing.expect(t, render.has_device(&sh.r), "a device once shown")
	testing.expectf(t, took < BOUND, "it drew within %v", BOUND)
	after := render.read_pixels(&sh.r, context.temp_allocator)
	testing.expect(t, len(after) == len(before) && string(after) == string(before), "it draws what it drew")
}

// A window that shows keeps its device, however long the loop waits.
@(test)
a_shown_window_keeps_its_device :: proc(t: ^testing.T) {
	sh: host.Shared
	sh.rest_after = 10 * time.Millisecond
	h := new(host.Host)
	defer free(h)
	if !host.host_open(h, &sh, {title = "rest test", size = SIZE, headless = true}, probe_build) { testing.fail_now(t, "no renderer") }
	defer host.host_close(h)
	host.host_frame(h)
	began := time.tick_now()
	for time.tick_since(began) < 100 * time.Millisecond { platform.wait_event(h.win, 20) }
	testing.expect(t, !render.resting(&sh.r), "awake")
	testing.expect(t, render.has_device(&sh.r), "its device")
	// (a program's own rest, and its wake at the next frame)
	testing.expect(t, host.rest(&sh), "host.rest")
	host.host_frame(h)
	testing.expect(t, render.has_device(&sh.r), "the next frame wakes it")
}
