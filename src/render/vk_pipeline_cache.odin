package render

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import vk "vendor:vulkan"
@(require) import "../platform"   // (not in a test build: vk_cache_dir)

// The pipeline cache of the Vulkan backend (gpu-backends.md, step 3): one VkPipelineCache per device, loaded from disk
// only on a worker thread (synchronously on the preload worker, or asynchronously and merged via vkMergePipelineCaches
// when created on the UI thread so the UI thread never blocks on disk I/O). The file is in the user's cache folder,
// shared by every program of the toolkit (their pipelines are the same):
//     <cache>/gui_toolkit/vulkan/<pipelineCacheUUID>-<vendor>-<device>-<driver>-<shaders>.bin
// <shaders> is a hash of the embedded SPIR-V's sources. The driver checks the blob's header again: a blob it refuses is ignored.
// The file is written when new pipelines were made and VK_CACHE_QUIET_FRAMES frames went by without one: the blob is taken on the
// renderer's thread (a copy in memory), the file written by a self-cleaning worker thread (a unique temporary name, then renamed).
// Teardown never joins the worker on the UI thread (and skips saving on device loss). A test build keeps the cache in memory.

@(private) VK_CACHE_QUIET_FRAMES :: 120

// Unique suffix counter for temp cache files so concurrent renderers in one process never collide.
@(private) vk_cache_tmp_seq: u64

@(private)
Vk_Cache_Read :: struct {
	path: string,    // heap_allocator
	data: []u8,      // heap_allocator
	refs: i32,       // atomic: 2 while tracked by Vk_Cache, 1 when detached
	done: sync.Futex,
}

@(private)
Vk_Cache_Write :: struct {
	path:   string,   // heap_allocator
	blob:   []u8,     // heap_allocator
	tmp_id: u64,
	refs:   i32,      // atomic: 2 while tracked by Vk_Cache, 1 when detached
	done:   sync.Futex,
}

@(private)
Vk_Cache :: struct {
	cache:  vk.PipelineCache,
	path:   string,          // the file ("": none, in memory only); the heap's
	made:   int,             // pipelines made with it
	saved:  int,             // ... when it was last written
	quiet:  int,             // frames since the last pipeline was made
	reader: ^Vk_Cache_Read,
	writer: ^Vk_Cache_Write,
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
	strings.write_string(&sources, BENTO_BLOBS_HASH)
	digest := hash.hash_string(.SHA256, strings.to_string(sources), context.temp_allocator)
	shaders := string(hex.encode(digest[:8], context.temp_allocator))
	uuid := string(hex.encode(props.pipelineCacheUUID[:], context.temp_allocator))
	name := fmt.tprintf("%s-%x-%x-%x-%s.bin", uuid, props.vendorID, props.deviceID, props.driverVersion, shaders)
	path, _ := filepath.join({dir, name}, allocator)
	return path
}

@(private = "file")
vk_cache_read_release :: proc(job: ^Vk_Cache_Read) {
	if job == nil { return }
	if sync.atomic_sub(&job.refs, 1) == 1 {
		delete(job.data, runtime.heap_allocator())
		delete(job.path, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
	}
}

@(private = "file")
vk_cache_write_release :: proc(job: ^Vk_Cache_Write) {
	if job == nil { return }
	if sync.atomic_sub(&job.refs, 1) == 1 {
		delete(job.blob, runtime.heap_allocator())
		delete(job.path, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
	}
}

// The device's cache, from the file of `dir` when there is one the driver takes ("": in memory only).
// `on_worker`: true when called on a background thread (preload_device), which may read disk directly;
// false on the UI thread, which creates an empty cache immediately and loads disk on a background worker.
@(private)
vk_cache_open :: proc(v: ^Vk_State, props: ^vk.PhysicalDeviceProperties, dir: string, on_worker := false) {
	c := &v.pcache
	if dir != "" { c.path = vk_cache_path(dir, props, runtime.heap_allocator()) }
	data: []u8
	if on_worker && c.path != "" { data, _ = os.read_entire_file(c.path, context.temp_allocator) }
	info := vk.PipelineCacheCreateInfo{sType = .PIPELINE_CACHE_CREATE_INFO, initialDataSize = len(data), pInitialData = raw_data(data)}
	if vk.CreatePipelineCache(v.device, &info, nil, &c.cache) != .SUCCESS {
		// (a blob it refuses: an empty cache instead)
		info.initialDataSize, info.pInitialData = 0, nil
		if vk.CreatePipelineCache(v.device, &info, nil, &c.cache) != .SUCCESS { c.cache = 0 }
	}
	if render_trace() && c.path != "" && on_worker {
		fmt.eprintfln("render: vulkan: pipeline cache %s (%d bytes read)", c.path, len(data))
	}
	if !on_worker && c.path != "" && c.cache != 0 {
		job := new(Vk_Cache_Read, runtime.heap_allocator())
		job.path = strings.clone(c.path, runtime.heap_allocator())
		job.refs = 2
		c.reader = job
		t := thread.create_and_start_with_poly_data(job, proc(job: ^Vk_Cache_Read) {
			defer {
				sync.atomic_store(&job.done, 1)
				sync.futex_broadcast(&job.done)
				vk_cache_read_release(job)
			}
			data, err := os.read_entire_file(job.path, runtime.heap_allocator())
			if err == nil { job.data = data }
		}, self_cleanup = true)
		if t == nil {
			delete(job.path, runtime.heap_allocator())
			free(job, runtime.heap_allocator())
			c.reader = nil
		}
	}
}

// Merges an asynchronously loaded cache file into v.pcache.cache once its worker has finished. Never blocks.
@(private)
vk_cache_adopt_read :: proc(v: ^Vk_State) {
	c := &v.pcache
	job := c.reader
	// Defer merging while prewarm is compiling against c.cache (vkMergePipelineCaches requires external sync on dstCache).
	if job == nil || v.prewarm != nil || sync.atomic_load(&job.done) == 0 { return }
	c.reader = nil
	if len(job.data) > 0 && v.device != nil && c.cache != 0 {
		info := vk.PipelineCacheCreateInfo{sType = .PIPELINE_CACHE_CREATE_INFO, initialDataSize = len(job.data), pInitialData = raw_data(job.data)}
		tmp: vk.PipelineCache
		if vk.CreatePipelineCache(v.device, &info, nil, &tmp) == .SUCCESS && tmp != 0 {
			vk.MergePipelineCaches(v.device, c.cache, 1, &tmp)
			vk.DestroyPipelineCache(v.device, tmp, nil)
		}
		if render_trace() { fmt.eprintfln("render: vulkan: pipeline cache %s (%d bytes merged)", job.path, len(job.data)) }
	}
	vk_cache_read_release(job)
}

// A pipeline was made with the cache.
@(private)
vk_cache_made :: proc(v: ^Vk_State, n := 1) {
	v.pcache.made += n
	v.pcache.quiet = 0
}

// Once a frame: adopt an async read if finished, and write the file when pipelines came and then none for a while.
@(private)
vk_cache_tick :: proc(v: ^Vk_State) {
	vk_cache_adopt_read(v)
	c := &v.pcache
	c.quiet += 1
	if c.made != c.saved && c.quiet >= VK_CACHE_QUIET_FRAMES { vk_cache_write(v) }
}

// Copies the cache blob now and writes the file on a self-cleaning worker thread without blocking the UI thread.
@(private)
vk_cache_write :: proc(v: ^Vk_State, detach := false) {
	c := &v.pcache
	if c.cache == 0 || c.path == "" || v.device == nil { c.saved = c.made; return }
	if !detach && c.writer != nil {
		// Never block the UI thread joining a previous write; try again on a later frame.
		if sync.atomic_load(&c.writer.done) == 0 { return }
		vk_cache_write_release(c.writer)
		c.writer = nil
	}
	n: int
	res := vk.GetPipelineCacheData(v.device, c.cache, &n, nil)
	if res != .SUCCESS || n == 0 {
		if render_trace() { fmt.eprintfln("render: vulkan: the driver gives no pipeline cache (%v, %d bytes)", res, n) }
		// Mark saved so we do not spin retrying every frame when a driver returns 0 bytes.
		c.saved = c.made
		c.quiet = 0
		return
	}
	blob: []u8
	for _ in 0 ..< 4 {
		blob = make([]u8, n, runtime.heap_allocator())
		got := n
		res = vk.GetPipelineCacheData(v.device, c.cache, &got, raw_data(blob))
		if res == .SUCCESS {
			blob = blob[:got]
			break
		}
		delete(blob, runtime.heap_allocator())
		blob = nil
		if res != .INCOMPLETE {
			c.saved = c.made
			c.quiet = 0
			return
		}
		// Cache grew between size query and read; re-query or double and retry.
		next_n: int
		if vk.GetPipelineCacheData(v.device, c.cache, &next_n, nil) == .SUCCESS && next_n > n {
			n = next_n
		} else {
			n = max(n * 2, got * 2)
		}
	}
	if blob == nil {
		c.saved = c.made
		c.quiet = 0
		return
	}
	c.saved = c.made
	c.quiet = 0
	job := new(Vk_Cache_Write, runtime.heap_allocator())
	job.path = strings.clone(c.path, runtime.heap_allocator())
	job.blob = blob
	job.tmp_id = sync.atomic_add(&vk_cache_tmp_seq, 1) + 1
	job.refs = detach ? 1 : 2
	t := thread.create_and_start_with_poly_data(job, proc(job: ^Vk_Cache_Write) {
		defer {
			sync.atomic_store(&job.done, 1)
			sync.futex_broadcast(&job.done)
			vk_cache_write_release(job)
		}
		_ = os.make_directory_all(filepath.dir(job.path))
		tmp := fmt.tprintf("%s.%d.%d.tmp", job.path, os.get_pid(), job.tmp_id)
		if err := os.write_entire_file(tmp, job.blob); err != nil {
			if render_trace() { fmt.eprintfln("render: vulkan: pipeline cache %s not written: %v", tmp, err) }
			return
		}
		if err := os.rename(tmp, job.path); err != nil {
			if render_trace() { fmt.eprintfln("render: vulkan: pipeline cache %s not renamed: %v", job.path, err) }
			_ = os.remove(tmp)
		}
	}, self_cleanup = true)
	if t == nil {
		delete(job.blob, runtime.heap_allocator())
		delete(job.path, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		return
	}
	if !detach { c.writer = job }
}

// Waits for any in-flight cache reader or writer. For tests only; teardown detaches without blocking the UI thread.
@(private)
vk_cache_join :: proc(v: ^Vk_State) {
	c := &v.pcache
	if c.reader != nil {
		for sync.atomic_load(&c.reader.done) == 0 { sync.futex_wait(&c.reader.done, 0) }
		vk_cache_adopt_read(v)
	}
	if c.writer != nil {
		for sync.atomic_load(&c.writer.done) == 0 { sync.futex_wait(&c.writer.done, 0) }
		vk_cache_write_release(c.writer)
		c.writer = nil
	}
}

// The device goes: detach any background read/write without blocking the UI thread, kick off a detached final save
// when the device is not lost and new pipelines were compiled, then destroy the cache handle.
@(private)
vk_cache_close :: proc(v: ^Vk_State, device_lost := false) {
	c := &v.pcache
	if c.reader != nil {
		vk_cache_read_release(c.reader)
		c.reader = nil
	}
	if c.writer != nil {
		vk_cache_write_release(c.writer)
		c.writer = nil
	}
	if !device_lost && c.made != c.saved { vk_cache_write(v, detach = true) }
	if c.cache != 0 && v.device != nil { vk.DestroyPipelineCache(v.device, c.cache, nil) }
	if c.path != "" { delete(c.path, runtime.heap_allocator()) }
	c^ = {}
}