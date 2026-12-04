#+build windows
package render

@(require) import "base:runtime"
@(require) import "core:crypto/hash"
@(require) import "core:encoding/hex"
@(require) import "core:fmt"
@(require) import "core:os"
@(require) import "core:path/filepath"
@(require) import "core:sync"
@(require) import "core:time"
@(require) import win "core:sys/windows"
@(require) import d3d12 "vendor:directx/d3d12"
@(require) import "vendor:directx/dxgi"
@(require) import flate "../flate"

// The Direct3D 12 runtime a program draws with (src/md/infrastructure/gpu-backends.md, "The Agility SDK"). Shokado's DXIL is
// shader model 6.9; the d3d12.dll of the Windows a program meets has an older runtime. So the Agility SDK's D3D12Core.dll is
// embedded compressed in the executable (#load of the D3D12Core.dll.zlib file tk fetch_d3d12 put in the toolkit's build folder,
// pinned by the raw DLL's SHA-256), decompressed and written once to the user's cache (flushed with FlushFileBuffers before
// close so LoadLibraryW does not stall on dirty cache pages), and loaded through a device factory:
//   D3D12GetInterface(CLSID_D3D12SDKConfiguration) -> ID3D12SDKConfiguration1::CreateDeviceFactory(version, the cache folder)
//   -> ID3D12DeviceFactory::CreateDevice.
// No DLL beside the program, no D3D12SDKVersion / D3D12SDKPath exports. The write and the check run on the thread that makes
// the device (the device made early: its thread). Any failure (no cache folder, the runtime refused) falls back to the system's
// D3D12, said in a trace line; a device below shader model 6.9 fails init with Init_Error.Shader_Model, and backend_choose
// switches to Vulkan at runtime when available. WARP is never embedded: tests and CI keep the WARP NuGet's d3d10warp.dll beside
// their programs, and the Agility SDK's d3d12SDKLayers.dll (the debug layer) beside them in D3D12\, which is copied into the
// cache folder when the layer is asked.
when HAS_D3D12 {

// The Agility SDK embedded (tools/tk/d3d12_runtime.odin pins the same file).
D12_AGILITY_SDK_VERSION :: 620
D12_AGILITY_SHA256 :: "70a6d47d335b4a15180544c01a35b84474522a369dc582d85fe057313a3aeaa0"
@(private) D12_LAYERS_SHA256 :: "3140822f550003d322b0a0681e0c40af7364c561296a1d7eeb96b3258c9cd32d"
@(private) D12_AGILITY_ZLIB_FILE :: "../../build/D3D12/D3D12Core.dll.zlib"
@(private) D12_AGILITY_MAX_BYTES :: 32 << 20
@(private) D12_ALLOW_NO_AGILITY :: #config(TOOLKIT_ALLOW_NO_AGILITY, false)
when #exists(D12_AGILITY_ZLIB_FILE) {
	@(private) D12_AGILITY_ZLIB :: #load(D12_AGILITY_ZLIB_FILE)
} else {
	#assert(ODIN_TEST || ODIN_DEBUG || ODIN_OPTIMIZATION_MODE == .None || ODIN_OPTIMIZATION_MODE == .Minimal || D12_ALLOW_NO_AGILITY,
		"build/D3D12/D3D12Core.dll.zlib is missing: run 'odin run tools/tk -- fetch_d3d12' before a Windows release build (or pass -define:TOOLKIT_ALLOW_NO_AGILITY=true)")
	@(private) D12_AGILITY_ZLIB :: []u8{}
}
@(private) D12_LAYERS_DLL :: "d3d12SDKLayers.dll"
@(private) D12_CORE_DLL :: "D3D12Core.dll"
@(private) WC_NO_BEST_FIT_CHARS :: 0x400

@(private) CLSID_D3D12_SDK_CONFIGURATION := d3d12.IID{0x7cda6aca, 0xa03e, 0x49c8, {0x94, 0x58, 0x03, 0x34, 0xd2, 0x0e, 0x07, 0xce}}
@(private) CLSID_D3D12_DEBUG := d3d12.IID{0xf2352aeb, 0xdd84, 0x49fe, {0xb9, 0x7b, 0xa9, 0xdc, 0xfd, 0xcc, 0x1b, 0x4f}}
@(private) CLSID_D3D12_DRED := d3d12.IID{0x4a75bbc4, 0x9ff4, 0x4ad8, {0x9f, 0x18, 0xab, 0xae, 0x84, 0xdc, 0x5f, 0xf2}}
@(private) IID_SDK_CONFIGURATION1 := d3d12.IID{0x8aaf9303, 0xad25, 0x48b9, {0x9a, 0x57, 0xd9, 0xc3, 0x7e, 0x00, 0x9d, 0x9f}}
@(private) IID_DEVICE_FACTORY := d3d12.IID{0x61f307d3, 0xd34e, 0x4e7c, {0x83, 0x74, 0x3b, 0xa4, 0xde, 0x23, 0xcc, 0xcb}}

@(private)
D12_SDK_Configuration1 :: struct { using vtable: ^D12_SDK_Configuration1_VTable }
@(private)
D12_SDK_Configuration1_VTable :: struct {
	using iunknown_vtable: d3d12.IUnknown_VTable,
	SetSDKVersion:       proc "system" (this: ^D12_SDK_Configuration1, version: u32, path: cstring) -> win.HRESULT,
	CreateDeviceFactory: proc "system" (this: ^D12_SDK_Configuration1, version: u32, path: cstring, riid: ^d3d12.IID, factory: ^rawptr) -> win.HRESULT,
	FreeUnusedSDKs:      proc "system" (this: ^D12_SDK_Configuration1),
}

@(private)
D12_Device_Factory :: struct { using vtable: ^D12_Device_Factory_VTable }
@(private)
D12_Device_Factory_VTable :: struct {
	using iunknown_vtable: d3d12.IUnknown_VTable,
	InitializeFromGlobalState:  proc "system" (this: ^D12_Device_Factory) -> win.HRESULT,
	ApplyToGlobalState:         proc "system" (this: ^D12_Device_Factory) -> win.HRESULT,
	SetFlags:                   proc "system" (this: ^D12_Device_Factory, flags: u32) -> win.HRESULT,
	GetFlags:                   proc "system" (this: ^D12_Device_Factory) -> u32,
	GetConfigurationInterface:  proc "system" (this: ^D12_Device_Factory, clsid: ^d3d12.IID, iid: ^d3d12.IID, ppv: ^rawptr) -> win.HRESULT,
	EnableExperimentalFeatures: proc "system" (this: ^D12_Device_Factory, n: u32, iids: ^d3d12.IID, structs: rawptr, sizes: ^u32) -> win.HRESULT,
	CreateDevice:               proc "system" (this: ^D12_Device_Factory, adapter: ^d3d12.IUnknown, level: d3d12.FEATURE_LEVEL, riid: ^d3d12.IID, device: ^rawptr) -> win.HRESULT,
}

// The process's runtime: made once, by the first device of the process, then only read.
@(private)
D12_Agility :: struct {
	once:     sync.Once,
	factory:  ^D12_Device_Factory,   // nil: the system's D3D12 (why says why)
	dir:      [win.MAX_PATH * 3]u8,  // the cache folder (UTF-8)
	dir_len:  int,
	why:      string,                // a constant: why the system's D3D12 draws
	wrote:    bool,                  // this start wrote the runtime (else it checked the copy there)
	ms:       f64,                   // what the write or the check took
	layers:   bool,                  // the debug layer is in the cache folder too
}
@(private) d12_agility: D12_Agility

// The device factory of the embedded runtime (nil: the system's D3D12). Made by the first call of the process, on its thread.
@(private)
d12_agility_factory :: proc() -> ^D12_Device_Factory {
	sync.once_do(&d12_agility.once, d12_agility_make)
	return d12_agility.factory
}

@(private)
d12_agility_make :: proc() {
	a := &d12_agility
	began := time.tick_now()
	defer {
		a.ms = time.duration_milliseconds(time.tick_since(began))
		if render_trace() {
			if a.factory != nil {
				fmt.eprintfln("render: d3d12: the Agility SDK %d from %s (%s in %.1f ms)", D12_AGILITY_SDK_VERSION, string(a.dir[:a.dir_len]), a.wrote ? "written" : "checked", a.ms)
			} else {
				fmt.eprintfln("render: d3d12: the system's Direct3D 12: %s", a.why)
			}
		}
	}
	if len(D12_AGILITY_ZLIB) == 0 { a.why = "no Agility SDK in this build (tk fetch_d3d12 before it)"; return }
	dir, path, dir_ok := d12_cache_dir_ansi()
	if !dir_ok { a.why = "no ANSI-representable cache folder for Agility SDK"; return }
	if len(dir) + 1 > len(a.dir) { a.why = "the cache folder's path is too long"; return }
	core, _ := filepath.join({dir, D12_CORE_DLL}, context.temp_allocator)
	if !d12_file_sha256_is(core, D12_AGILITY_SHA256) {
		// (decompressed and written once: checked against the pin first, so that the folder's name says what is in it;
		// warm starts match the cached file's SHA-256 directly without decompressing)
		raw, ok := d12_agility_decompress(D12_AGILITY_ZLIB, runtime.heap_allocator())
		if !ok { a.why = "the embedded D3D12Core.dll.zlib cannot be decompressed"; return }
		defer delete(raw, runtime.heap_allocator())
		digest := hash.hash_bytes(.SHA256, raw, context.temp_allocator)
		if string(hex.encode(digest, context.temp_allocator)) != D12_AGILITY_SHA256 { a.why = "the embedded D3D12Core.dll is not the pinned one"; return }
		if !d12_file_write(dir, core, raw) { a.why = "the runtime cannot be written to the cache"; return }
		a.wrote = true
	}
	if d12_debug_wanted() { a.layers = d12_agility_layers(dir) }
	copy(a.dir[:], dir)
	a.dir_len = len(dir)
	lib := win.LoadLibraryW(win.L("d3d12.dll"))
	if lib == nil { a.why = "no d3d12.dll"; return }
	Get_Interface :: proc "system" (clsid: ^d3d12.IID, iid: ^d3d12.IID, ppv: ^rawptr) -> win.HRESULT
	get := cast(Get_Interface)win.GetProcAddress(lib, "D3D12GetInterface")
	if get == nil { a.why = "this Windows has no D3D12GetInterface"; return }
	config: ^D12_SDK_Configuration1
	if hr_failed(get(&CLSID_D3D12_SDK_CONFIGURATION, &IID_SDK_CONFIGURATION1, (^rawptr)(&config))) || config == nil { a.why = "the SDK configuration was refused"; return }
	defer config.Release((^d3d12.IUnknown)(config))
	factory: ^D12_Device_Factory
	if hr := config->CreateDeviceFactory(D12_AGILITY_SDK_VERSION, path, &IID_DEVICE_FACTORY, (^rawptr)(&factory)); hr_failed(hr) || factory == nil {
		a.why = "the runtime refused the Agility SDK (CreateDeviceFactory)"
		return
	}
	a.factory = factory   // (the process's for its whole life: devices keep it)
}

// Picks a cache folder for D3D12Core.dll whose path converts cleanly to ANSI (required by CreateDeviceFactory): tries
// %LOCALAPPDATA% first, then falls back to %ProgramData% and %SystemRoot%Temp when the user profile path has non-ACP
// characters and 8.3 short names are disabled.
@(private)
d12_cache_dir_ansi :: proc() -> (dir: string, ansi: cstring, ok: bool) {
	roots := [3]string{
		os.get_env("LOCALAPPDATA", context.temp_allocator),
		os.get_env("ProgramData", context.temp_allocator),
		"",
	}
	if sys := os.get_env("SystemRoot", context.temp_allocator); sys != "" {
		roots[2], _ = filepath.join({sys, "Temp"}, context.temp_allocator)
	}
	for root in roots {
		if root == "" { continue }
		cand, _ := filepath.join({root, "gui_toolkit", "d3d12", D12_AGILITY_SHA256}, context.temp_allocator)
		_ = os.make_directory_all(cand)
		if p, fits := d12_ansi_path(cand); fits { return cand, p, true }
	}
	return "", nil, false
}

// The debug layer beside the program (tests, CI: D3D12 beside the executable, or the executable's folder), verified against
// its pinned SHA-256 and copied into the cache folder, where the runtime of the factory loads it. Only called when
// d12_debug_wanted() is true.
@(private)
d12_agility_layers :: proc(dir: string) -> bool {
	dst, _ := filepath.join({dir, D12_LAYERS_DLL}, context.temp_allocator)
	// Verify an existing cached copy against the pinned SHA-256 before trusting it.
	if existing, err := os.read_entire_file(dst, runtime.heap_allocator()); err == nil {
		defer delete(existing, runtime.heap_allocator())
		digest := hash.hash_bytes(.SHA256, existing, context.temp_allocator)
		if string(hex.encode(digest, context.temp_allocator)) == D12_LAYERS_SHA256 { return true }
	}
	exe := d12_exe_dir()
	for sub in ([2]string{"D3D12", ""}) {
		src, _ := filepath.join({exe, sub, D12_LAYERS_DLL}, context.temp_allocator)
		data, err := os.read_entire_file(src, runtime.heap_allocator())
		if err != nil { continue }
		defer delete(data, runtime.heap_allocator())
		digest := hash.hash_bytes(.SHA256, data, context.temp_allocator)
		if string(hex.encode(digest, context.temp_allocator)) != D12_LAYERS_SHA256 { continue }
		return d12_file_is(dst, data) || d12_file_write(dir, dst, data)
	}
	return false
}

// The folder of the executable.
@(private)
d12_exe_dir :: proc() -> string {
	buf: [win.MAX_PATH * 2]u16
	n := win.GetModuleFileNameW(nil, &buf[0], u32(len(buf)))
	if n == 0 { return "" }
	path, err := win.utf16_to_utf8(buf[:n], context.temp_allocator)
	if err != nil { return "" }
	return filepath.dir(path)
}

// Inflates the zlib-compressed Agility SDK payload into `allocator`, bounded by D12_AGILITY_MAX_BYTES.
@(private)
d12_agility_decompress :: proc(compressed: []u8, allocator := context.allocator) -> (raw: []u8, ok: bool) {
	if len(compressed) == 0 { return nil, false }
	out, err := flate.inflate(.Zlib, compressed, D12_AGILITY_MAX_BYTES, allocator)
	if err != .None || len(out) == 0 {
		delete(out, allocator)
		return nil, false
	}
	return out, true
}

// Whether `path` on disk hashes to `expected_sha256` (heap read freed immediately: zero temp_allocator bloat, zero decompression).
@(private)
d12_file_sha256_is :: proc(path, expected_sha256: string) -> bool {
	got, err := os.read_entire_file(path, runtime.heap_allocator())
	if err != nil { return false }
	defer delete(got, runtime.heap_allocator())
	digest := hash.hash_bytes(.SHA256, got, context.temp_allocator)
	return string(hex.encode(digest, context.temp_allocator)) == expected_sha256
}

// Whether the file holds these bytes, read back (explicitly freed from heap so multi-MB reads never bloat temp_allocator).
@(private)
d12_file_is :: proc(path: string, data: []u8) -> bool {
	got, err := os.read_entire_file(path, runtime.heap_allocator())
	if err != nil { return false }
	defer delete(got, runtime.heap_allocator())
	return len(got) == len(data) && string(got) == string(data)
}

// The bytes into path: written to a name of this process's, flushed with FlushFileBuffers before close so LoadLibraryW
// does not stall flushing dirty cache pages when mapping the image, then renamed over it atomically.
// Retries briefly on ERROR_SHARING_VIOLATION (AV scanner or concurrent process start).
@(private)
d12_file_write :: proc(dir, path: string, data: []u8) -> bool {
	if os.make_directory_all(dir) != nil && !os.exists(dir) { return false }
	tmp := fmt.tprintf("%s.%d.tmp", path, win.GetCurrentProcessId())
	from := win.utf8_to_wstring(tmp, context.temp_allocator)
	to := win.utf8_to_wstring(path, context.temp_allocator)
	h := win.CreateFileW(from, win.GENERIC_WRITE, 0, nil, win.CREATE_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win.INVALID_HANDLE_VALUE { return false }
	wrote := true
	for at := 0; at < len(data); {
		chunk := win.DWORD(min(len(data) - at, 1 << 24))
		n: win.DWORD
		if !win.WriteFile(h, raw_data(data[at:]), chunk, &n, nil) || n == 0 { wrote = false; break }
		at += int(n)
	}
	if wrote { wrote = bool(win.FlushFileBuffers(h)) }
	win.CloseHandle(h)
	if !wrote {
		_ = os.remove(tmp)
		return false
	}
	ERROR_SHARING_VIOLATION :: 32
	for attempt in 0 ..< 5 {
		if win.MoveFileExW(from, to, win.MOVEFILE_REPLACE_EXISTING) { return true }
		if win.GetLastError() != ERROR_SHARING_VIOLATION { break }
		if attempt < 4 { time.sleep(10 * time.Millisecond) }
	}
	_ = os.remove(tmp)
	return d12_file_is(path, data)   // (another process put the same bytes there first, and has them open)
}

// The folder as the runtime reads it (an ANSI path, with its last separator); its short name when a letter has no place in the
// code page. ok false: neither fits.
@(private)
d12_ansi_path :: proc(dir: string) -> (path: cstring, ok: bool) {
	wide := win.utf8_to_wstring(fmt.tprintf("%s\\", dir), context.temp_allocator)
	try :: proc(w: win.wstring) -> (cstring, bool) {
		lost: win.BOOL
		n := win.WideCharToMultiByte(win.CP_ACP, WC_NO_BEST_FIT_CHARS, w, -1, nil, 0, nil, &lost)
		if n <= 0 || lost { return nil, false }
		out := make([]u8, n, context.temp_allocator)
		win.WideCharToMultiByte(win.CP_ACP, WC_NO_BEST_FIT_CHARS, w, -1, raw_data(out), n, nil, &lost)
		return cstring(raw_data(out)), !lost
	}
	if p, fits := try(wide); fits { return p, true }
	short: [win.MAX_PATH * 2]u16
	if n := win.GetShortPathNameW(wide, win.wstring(&short[0]), u32(len(short))); n > 0 && int(n) < len(short) { return try(win.wstring(&short[0])) }
	return nil, false
}

// A device of the adapter: the embedded runtime's when there is one, else the system's.
@(private)
d12_device_make :: proc(adapter: ^dxgi.IAdapter1, device: ^^d3d12.IDevice) -> win.HRESULT {
	if f := d12_agility_factory(); f != nil {
		return f->CreateDevice((^d3d12.IUnknown)(adapter), ._11_0, d3d12.IDevice_UUID, (^rawptr)(device))
	}
	return d3d12.CreateDevice((^d3d12.IUnknown)(adapter), ._11_0, d3d12.IDevice_UUID, (^rawptr)(device))
}

// The debug layer turned on: the embedded runtime's (from the cache folder) or the system's. False: none.
@(private)
d12_debug_enable :: proc() -> bool {
	dbg: ^d3d12.IDebug
	if f := d12_agility_factory(); f != nil {
		if !d12_agility.layers || hr_failed(f->GetConfigurationInterface(&CLSID_D3D12_DEBUG, d3d12.IDebug_UUID, (^rawptr)(&dbg))) { dbg = nil }
	} else {
		// (the Graphics Tools' layer in System32, or none: asked without it, the runtime and DXGI raise exceptions they catch
		// themselves, which Odin's test runner takes first and stops the test on)
		lib := win.LoadLibraryExW(win.L(D12_LAYERS_DLL), nil, {.LOAD_LIBRARY_AS_DATAFILE, .LOAD_LIBRARY_SEARCH_SYSTEM32})
		if lib == nil { return false }
		win.FreeLibrary(lib)
		if hr_failed(d3d12.GetDebugInterface(d3d12.IDebug_UUID, (^rawptr)(&dbg))) { dbg = nil }
	}
	if dbg == nil { return false }
	dbg->EnableDebugLayer()
	dbg->Release()
	// (with it, DRED: what the GPU last ran when a device is removed, said by d12_dred_report)
	dred: ^d3d12.IDeviceRemovedExtendedDataSettings
	if f := d12_agility_factory(); f != nil {
		if hr_failed(f->GetConfigurationInterface(&CLSID_D3D12_DRED, d3d12.IDeviceRemovedExtendedDataSettings_UUID, (^rawptr)(&dred))) { dred = nil }
	} else if hr_failed(d3d12.GetDebugInterface(d3d12.IDeviceRemovedExtendedDataSettings_UUID, (^rawptr)(&dred))) {
		dred = nil
	}
	if dred != nil {
		dred->SetAutoBreadcrumbsEnablement(.FORCED_ON)
		dred->SetPageFaultEnablement(.FORCED_ON)
		dred->Release()
	}
	return true
}

// What DRED kept of a removed device: per command list, the last operation the GPU finished and the ones after it; the
// address of a page fault. Said on standard error (the debug layer's runs only).
@(private)
d12_dred_report :: proc(device: ^d3d12.IDevice) {
	if device == nil { return }
	dred: ^d3d12.IDeviceRemovedExtendedData
	if hr_failed(device->QueryInterface(d3d12.IDeviceRemovedExtendedData_UUID, (^rawptr)(&dred))) || dred == nil { return }
	defer dred->Release()
	crumbs: d3d12.DRED_AUTO_BREADCRUMBS_OUTPUT
	if hr_ok(dred->GetAutoBreadcrumbsOutput(&crumbs)) {
		for n := crumbs.pHeadAutoBreadcrumbNode; n != nil; n = n.pNext {
			last := n.pLastBreadcrumbValue != nil ? n.pLastBreadcrumbValue^ : 0
			if last >= n.BreadcrumbCount { continue }   // (a list that ran whole)
			ops := ([^]d3d12.AUTO_BREADCRUMB_OP)(n.pCommandHistory)
			fmt.eprintfln("render: d3d12: DRED: a command list stopped after operation %d of %d", last, n.BreadcrumbCount)
			for i in max(int(last) - 3, 0) ..< min(int(last) + 3, int(n.BreadcrumbCount)) {
				fmt.eprintfln("render: d3d12: DRED:   %s%d %v", u32(i) == last ? "> " : "  ", i, ops[i])
			}
		}
	}
	fault: d3d12.DRED_PAGE_FAULT_OUTPUT
	if hr_ok(dred->GetPageFaultAllocationOutput(&fault)) && fault.PageFaultVA != 0 {
		fmt.eprintfln("render: d3d12: DRED: a page fault at 0x%x", u64(fault.PageFaultVA))
	}
}

// What the runtime of the process is: its factory's folder ("": the system's D3D12, why says why) and what its first device
// paid for it (written: this start wrote it to the cache).
d3d12_runtime :: proc() -> (dir: string, why: string, wrote: bool, ms: f64) {
	d12_agility_factory()
	a := &d12_agility
	if a.factory == nil { return "", a.why, false, a.ms }
	return string(a.dir[:a.dir_len]), "", a.wrote, a.ms
}

// Whether the device runs the shaders' model (d12_shaders.odin: D12_SHADER_MODEL), and the highest it runs.
@(private)
d12_shader_model :: proc(device: ^d3d12.IDevice) -> (highest: i32, ok: bool) {
	// (a model newer than the runtime knows is refused: ask from the newest down)
	for sm := i32(D12_SHADER_MODEL_NEWEST); sm >= 0x60; sm -= 1 {
		data := d3d12.FEATURE_DATA_SHADER_MODEL{HighestShaderModel = d3d12.SHADER_MODEL(sm)}
		if hr_ok(device->CheckFeatureSupport(.SHADER_MODEL, &data, size_of(data))) {
			highest = i32(data.HighestShaderModel)
			return highest, highest >= D12_SHADER_MODEL
		}
	}
	return 0, false
}

// The words of a shader model (0x69: "6.9").
@(private)
d12_model_text :: proc(sm: i32) -> string { return fmt.tprintf("%d.%d", sm >> 4, sm & 0xF) }

// TOOLKIT_FORCE_NO_SM69=1 forces D3D12 shader model checks to report 6.8 (below 6.9) so runtime D3D12 -> Vulkan fallback
// can be tested on machines whose D3D12 runtime supports 6.9 (e.g. WARP 1.0.22 on the Windows VM).
@(private)
d12_force_no_sm69 :: proc() -> bool {
	return os.get_env("TOOLKIT_FORCE_NO_SM69", context.temp_allocator) == "1"
}

@(private)
d12_is_software_adapter :: proc(d: dxgi.ADAPTER_DESC1) -> bool {
	return .SOFTWARE in d.Flags || (d.VendorId == 0x1414 && d.DeviceId == 0x8C)
}

// Whether `a` drives at least one connected display output (releases the probed IDXGIOutput immediately; never creates a device).
@(private)
d12_adapter_has_output :: proc(a: ^dxgi.IAdapter1) -> bool {
	out: ^dxgi.IOutput
	if hr_failed(a->EnumOutputs(0, &out)) || out == nil { return false }
	out->Release()
	return true
}

// Hardware DXGI adapters ordered with display-driving adapters first, then display-less adapters (skipping software adapters).
// Inspects only GetDesc1 and EnumOutputs(0) so sleeping Optimus dGPUs are not woken and display-less iGPUs are avoided when a
// display-driving GPU exists. Caller must Release() every returned adapter it does not keep.
@(private)
d12_enumerate_hardware_adapters :: proc(factory: ^dxgi.IFactory4, allocator := context.temp_allocator) -> []^dxgi.IAdapter1 {
	with_display := make([dynamic]^dxgi.IAdapter1, allocator)
	headless := make([dynamic]^dxgi.IAdapter1, allocator)
	for i: u32 = 0; ; i += 1 {
		a: ^dxgi.IAdapter1
		if hr_failed(factory->EnumAdapters1(i, &a)) || a == nil { break }
		d: dxgi.ADAPTER_DESC1
		if hr_ok(a->GetDesc1(&d)) && !d12_is_software_adapter(d) {
			if d12_adapter_has_output(a) { append(&with_display, a) } else { append(&headless, a) }
		} else {
			a->Release()
		}
	}
	for a in headless { append(&with_display, a) }
	return with_display[:]
}

// backend_choose's probe: checks whether D3D12 can run Shader Model 6.9 on this machine.
// Prefers display-driving hardware adapters over display-less ones (never waking sleeping Optimus dGPUs if the display-driving
// GPU fits), and never falls back to WARP when a hardware adapter exists. WARP is probed only when `software` is requested or
// when no hardware DXGI adapter exists at all (e.g. a GPU-less VM or CI runner).
@(private)
d12_probe :: proc(software: bool) -> (ok: bool, err: Init_Error, why: string) {
	if fault_hit(.D3D_Device) { return false, .No_Driver, "Direct3D 12 gives no device (fault)" }
	factory: ^dxgi.IFactory4
	if hr_failed(dxgi.CreateDXGIFactory2({}, dxgi.IFactory4_UUID, (^rawptr)(&factory))) || factory == nil { return false, .No_Driver, "DXGI gives no factory" }
	defer factory->Release()

	probe_one :: proc(adapter: ^dxgi.IAdapter1) -> (ok: bool, err: Init_Error, why: string) {
		device: ^d3d12.IDevice
		if hr_failed(d12_device_make(adapter, &device)) || device == nil { return false, .No_Driver, "Direct3D 12 gives no device" }
		defer device->Release()
		highest, fits := d12_shader_model(device)
		if fault_hit(.D3D_Shader_Model) || d12_force_no_sm69() { highest, fits = 0x68, false }
		if !fits { return false, .Shader_Model, fmt.tprintf("its shader model is %s, the program's %s", d12_model_text(highest), d12_model_text(D12_SHADER_MODEL)) }
		return true, .None, ""
	}

	if software {
		warp: ^dxgi.IAdapter1
		if hr_failed(factory->EnumWarpAdapter(dxgi.IAdapter1_UUID, (^rawptr)(&warp))) || warp == nil { return false, .No_Driver, "DXGI has no WARP adapter" }
		defer warp->Release()
		return probe_one(warp)
	}

	adapters := d12_enumerate_hardware_adapters(factory, context.temp_allocator)
	defer for a in adapters { a->Release() }
	if len(adapters) > 0 {
		last_err := Init_Error.No_Driver
		last_why := "Direct3D 12 gives no device"
		for a in adapters {
			a_ok, a_err, a_why := probe_one(a)
			if a_ok { return true, .None, "" }
			if a_err == .Shader_Model || last_err != .Shader_Model { last_err, last_why = a_err, a_why }
		}
		return false, last_err, last_why
	}

	// No hardware DXGI adapter exists (VM / CI runner): probe WARP so SM 6.9 WARP still runs D3D12 while SM < 6.9 WARP falls back to Vulkan.
	warp: ^dxgi.IAdapter1
	if hr_failed(factory->EnumWarpAdapter(dxgi.IAdapter1_UUID, (^rawptr)(&warp))) || warp == nil { return false, .No_Driver, "DXGI has no adapter" }
	defer warp->Release()
	return probe_one(warp)
}

}   // when HAS_D3D12
