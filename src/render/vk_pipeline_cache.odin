package render

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:thread"
import vk "vendor:vulkan"
@(require) import "../platform"   // (not in a test build: vk_cache_dir)

// The pipeline cache of the Vulkan backend (gpu-backends.md, step 3): one VkPipelineCache per device, loaded when the device is
// made (on the thread that makes it: the device made early's at a start) and given to every pipeline. The file is in the user's
// cache folder, shared by every program of the toolkit (their pipelines are the same):
//     <cache>/gui_toolkit/vulkan/<pipelineCacheUUID>-<vendor>-<device>-<driver>-<shaders>.bin
// <shaders> is a hash of the embedded SPIR-V's sources. The driver checks the blob's header again: a blob it refuses is ignored.
// The file is written when new pipelines were made and VK_CACHE_QUIET_FRAMES frames went by without one: the blob is taken on the
// renderer's thread (a copy in memory), the file written by a thread of its own (a temporary name, then renamed), joined at the
// next write or when the device goes. A test build keeps the cache in memory: tests do not write in the person's folders.

@(private) VK_CACHE_QUIET_FRAMES :: 120

@(private)
Vk_Cache :: struct {
	cache:  vk.PipelineCache,
	path:   string,          // the file ("": none, in memory only); the heap's
	made:   int,             // pipelines made with it
	saved:  int,             // ... when it was last written
	quiet:  int,             // frames since the last pipeline was made
	writer: ^thread.Thread,
	blob:   []u8,            // the writer's; the heap's
}

// The folder of the cache files ("" in a test build).
@(private)
vk_cache_dir :: proc(allocator := context.allocator) -> string {
	when ODIN_TEST { return "" } else {
		base := platform.user_dir(.Cache, "", context.temp_allocator)
		if base == "" { return "" }
		dir, _ := filepath.join({base, "gui_toolkit", "vulkan"}, allocator)
		return dir
	}
}

// The file of a device's cache in `dir`.
@(private)
vk_cache_path :: proc(dir: string, props: ^vk.PhysicalDeviceProperties, allocator := context.allocator) -> string {
	sources := strings.builder_make(context.temp_allocator)
	for desc in SPIRV_MODULES { strings.write_string(&sources, desc.source) }
	digest := hash.hash_string(.SHA256, strings.to_string(sources), context.temp_allocator)
	shaders := string(hex.encode(digest[:8], context.temp_allocator))
	uuid := string(hex.encode(props.pipelineCacheUUID[:], context.temp_allocator))
	name := fmt.tprintf("%s-%x-%x-%x-%s.bin", uuid, props.vendorID, props.deviceID, props.driverVersion, shaders)
	path, _ := filepath.join({dir, name}, allocator)
	return path
}

// The device's cache, from the file of `dir` when there is one the driver takes ("": in memory only).
@(private)
vk_cache_open :: proc(v: ^Vk_State, props: ^vk.PhysicalDeviceProperties, dir: string) {
	c := &v.pcache
	if dir != "" { c.path = vk_cache_path(dir, props, runtime.heap_allocator()) }
	data: []u8
	if c.path != "" { data, _ = os.read_entire_file(c.path, context.temp_allocator) }
	info := vk.PipelineCacheCreateInfo{sType = .PIPELINE_CACHE_CREATE_INFO, initialDataSize = len(data), pInitialData = raw_data(data)}
	if vk.CreatePipelineCache(v.device, &info, nil, &c.cache) != .SUCCESS {
		// (a blob it refuses: an empty cache instead)
		info.initialDataSize, info.pInitialData = 0, nil
		if vk.CreatePipelineCache(v.device, &info, nil, &c.cache) != .SUCCESS { c.cache = 0 }
	}
	if render_trace() && c.path != "" { fmt.eprintfln("render: vulkan: pipeline cache %s (%d bytes read)", c.path, len(data)) }
}

// A pipeline was made with the cache.
@(private)
vk_cache_made :: proc(v: ^Vk_State, n := 1) {
	v.pcache.made += n
	v.pcache.quiet = 0
}

// Once a frame: the file written when pipelines came and then none for a while.
@(private)
vk_cache_tick :: proc(v: ^Vk_State) {
	c := &v.pcache
	c.quiet += 1
	if c.made != c.saved && c.quiet >= VK_CACHE_QUIET_FRAMES { vk_cache_write(v) }
}

// The blob taken now, the file written by a thread (the previous write joined first).
@(private)
vk_cache_write :: proc(v: ^Vk_State) {
	c := &v.pcache
	if c.cache == 0 || c.path == "" { c.saved = c.made; return }
	vk_cache_join(v)
	n: int
	if res := vk.GetPipelineCacheData(v.device, c.cache, &n, nil); res != .SUCCESS || n == 0 {
		if render_trace() { fmt.eprintfln("render: vulkan: the driver gives no pipeline cache (%v, %d bytes)", res, n) }
		return
	}
	c.blob = make([]u8, n, runtime.heap_allocator())
	if vk.GetPipelineCacheData(v.device, c.cache, &n, raw_data(c.blob)) != .SUCCESS {
		delete(c.blob, runtime.heap_allocator())
		c.blob = nil
		return
	}
	c.blob = c.blob[:n]
	c.saved = c.made
	c.writer = thread.create_and_start_with_poly_data2(c.path, c.blob, proc(path: string, blob: []u8) {
		_ = os.make_directory_all(filepath.dir(path))
		tmp := fmt.tprintf("%s.%d.tmp", path, os.get_pid())
		if err := os.write_entire_file(tmp, blob); err != nil {
			if render_trace() { fmt.eprintfln("render: vulkan: pipeline cache %s not written: %v", tmp, err) }
			return
		}
		if err := os.rename(tmp, path); err != nil {
			if render_trace() { fmt.eprintfln("render: vulkan: pipeline cache %s not renamed: %v", path, err) }
			_ = os.remove(tmp)
		}
	})
}

@(private)
vk_cache_join :: proc(v: ^Vk_State) {
	c := &v.pcache
	if c.writer != nil {
		thread.join(c.writer)
		thread.destroy(c.writer)
		c.writer = nil
	}
	if c.blob != nil { delete(c.blob, runtime.heap_allocator()); c.blob = nil }
}

// The device goes: what came since the last write is written, the cache destroyed.
@(private)
vk_cache_close :: proc(v: ^Vk_State) {
	c := &v.pcache
	if c.made != c.saved { vk_cache_write(v) }
	vk_cache_join(v)
	if c.cache != 0 && v.device != nil { vk.DestroyPipelineCache(v.device, c.cache, nil) }
	if c.path != "" { delete(c.path, runtime.heap_allocator()) }
	c^ = {}
}
