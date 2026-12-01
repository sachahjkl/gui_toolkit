package render

import "core:fmt"
import vk "vendor:vulkan"

// Application shaders on the Vulkan backend (app_shader.odin): the module is the SPIR-V of rect.wgsl + app.wgsl + the
// application's WGSL, written ahead of time by naga (`odin run tools/shaders -- app <name> <file.wgsl> <dir>`: <name>.spv), and
// refused when the SHA-256 of that source is not the one it was written from. The vertex stage is rect.wgsl's vs_main, the
// fragment stage ps_app. The layout is the frame's two sets and group 2: the parameters' table and four textures, a descriptor
// set of the slot's app pool for each draw (group 1 is already the one push set a layout may have). One pipeline per target
// format, blend mode and depth mode, made when first drawn.

@(private) VK_APP_SETS_PER_SLOT :: 256   // app draws one slot holds; past them a draw is skipped (said once)

@(private)
Vk_App_Pipe :: struct {
	format: vk.Format,
	blend:  App_Blend,
	depth:  Depth_Mode,
	pipe:   vk.Pipeline,
}

// The layout of group 2 and of an app pipeline, made with the first application shader.
@(private)
vk_app_layout :: proc(r: ^Renderer) -> bool {
	v := &r.vk
	if v.pl_app != 0 { return true }
	F :: vk.ShaderStageFlags{.FRAGMENT}
	bindings := [1 + MAX_APP_TEXTURES]vk.DescriptorSetLayoutBinding{
		{binding = 0, descriptorType = .STORAGE_BUFFER, descriptorCount = 1, stageFlags = F},
		{binding = 1, descriptorType = .SAMPLED_IMAGE, descriptorCount = 1, stageFlags = F},
		{binding = 2, descriptorType = .SAMPLED_IMAGE, descriptorCount = 1, stageFlags = F},
		{binding = 3, descriptorType = .SAMPLED_IMAGE, descriptorCount = 1, stageFlags = F},
		{binding = 4, descriptorType = .SAMPLED_IMAGE, descriptorCount = 1, stageFlags = F},
	}
	info := vk.DescriptorSetLayoutCreateInfo{sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO, bindingCount = len(bindings), pBindings = raw_data(bindings[:])}
	if vk.CreateDescriptorSetLayout(v.device, &info, nil, &v.dsl_app) != .SUCCESS { v.dsl_app = 0; return false }
	sets := [3]vk.DescriptorSetLayout{v.dsl_tables, v.dsl_textures, v.dsl_app}
	pl := vk.PipelineLayoutCreateInfo{sType = .PIPELINE_LAYOUT_CREATE_INFO, setLayoutCount = len(sets), pSetLayouts = raw_data(sets[:])}
	if vk.CreatePipelineLayout(v.device, &pl, nil, &v.pl_app) != .SUCCESS { v.pl_app = 0; return false }
	sizes := [2]vk.DescriptorPoolSize{
		{type = .STORAGE_BUFFER, descriptorCount = VK_APP_SETS_PER_SLOT},
		{type = .SAMPLED_IMAGE, descriptorCount = MAX_APP_TEXTURES * VK_APP_SETS_PER_SLOT},
	}
	for &s in v.slots {
		dp := vk.DescriptorPoolCreateInfo{sType = .DESCRIPTOR_POOL_CREATE_INFO, maxSets = VK_APP_SETS_PER_SLOT, poolSizeCount = len(sizes), pPoolSizes = raw_data(sizes[:])}
		if vk.CreateDescriptorPool(v.device, &dp, nil, &s.app_pool) != .SUCCESS { s.app_pool = 0; return false }
	}
	return true
}

// The layout, the pools of group 2 (the device idle, or going).
@(private)
vk_app_layout_release :: proc(v: ^Vk_State) {
	if v.device == nil { return }
	for &s in v.slots { if s.app_pool != 0 { vk.DestroyDescriptorPool(v.device, s.app_pool, nil); s.app_pool = 0 } }
	if v.pl_app != 0 { vk.DestroyPipelineLayout(v.device, v.pl_app, nil); v.pl_app = 0 }
	if v.dsl_app != 0 { vk.DestroyDescriptorSetLayout(v.device, v.dsl_app, nil); v.dsl_app = 0 }
}

@(private)
vk_app_shader_make :: proc(r: ^Renderer, d: ^App_Shader_Data) -> bool {
	v := &r.vk
	if v.device == nil { return false }
	if len(d.spirv) == 0 || len(d.spirv) % 4 != 0 {
		fmt.eprintfln("render: app shader %s: no SPIR-V (odin run tools/shaders -- app %s <file.wgsl> <dir>)", d.name, d.name)
		return false
	}
	if d.hash != app_module_hash(d.wgsl, context.temp_allocator) {
		fmt.eprintfln("render: app shader %s: its SPIR-V was written from other sources (run tools/shaders app again)", d.name)
		return false
	}
	if !vk_app_layout(r) { return false }
	info := vk.ShaderModuleCreateInfo{sType = .SHADER_MODULE_CREATE_INFO, codeSize = len(d.spirv), pCode = ([^]u32)(raw_data(d.spirv))}
	if vk.CreateShaderModule(v.device, &info, nil, &d.vk_module) != .SUCCESS {
		d.vk_module = 0
		fmt.eprintfln("render: app shader %s: the device refused the SPIR-V", d.name)
		return false
	}
	return true
}

@(private)
vk_app_shader_release :: proc(r: ^Renderer, d: ^App_Shader_Data) {
	v := &r.vk
	if v.device != nil {
		for p in d.vk_pipes { vk.DestroyPipeline(v.device, p.pipe, nil) }
		if d.vk_module != 0 { vk.DestroyShaderModule(v.device, d.vk_module, nil) }
	}
	delete(d.vk_pipes)
	d.vk_pipes, d.vk_module = nil, 0
}

// After a new device (a recovery, the end of the CPU stage or of a rest): the modules again; the pipelines are made when drawn.
// The old ones were the old device's: forgotten, not destroyed.
@(private)
vk_app_shaders_recreate :: proc(r: ^Renderer) {
	for &d in r.apps {
		if !d.live { continue }
		delete(d.vk_pipes)
		d.vk_pipes, d.vk_module = nil, 0
		vk_app_shader_make(r, &d)   // (a failure leaves it unready: its handle stays reserved, see app_shader_ready)
	}
}

// The objects of every application shader on the device going (vk_release_device): destroyed with it.
@(private)
vk_app_shaders_release :: proc(r: ^Renderer) {
	for &d in r.apps { if d.live { vk_app_shader_release(r, &d) } }
}

@(private)
vk_app_blend :: proc(mode: App_Blend) -> vk.PipelineColorBlendAttachmentState {
	b := vk.PipelineColorBlendAttachmentState{
		blendEnable = true,
		srcColorBlendFactor = .ONE, dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA, colorBlendOp = .ADD,
		srcAlphaBlendFactor = .ONE, dstAlphaBlendFactor = .ONE_MINUS_SRC_ALPHA, alphaBlendOp = .ADD,
		colorWriteMask = {.R, .G, .B, .A},
	}
	switch mode {
	case .Normal:
	case .Add:      b.dstColorBlendFactor = .ONE
	case .Screen:   b.dstColorBlendFactor = .ONE_MINUS_SRC_COLOR
	case .Multiply: b.srcColorBlendFactor = .DST_COLOR
	}
	return b
}

@(private)
vk_app_pipeline :: proc(r: ^Renderer, d: ^App_Shader_Data, format: vk.Format, mode: App_Blend, pass_depth: Depth_Mode) -> vk.Pipeline {
	v := &r.vk
	// (an app draw writes no depth: inside a pass with depth it is tested, as a translucent draw is)
	depth := pass_depth == .None ? Depth_Mode.None : Depth_Mode.Translucent
	for p in d.vk_pipes { if p.format == format && p.blend == mode && p.depth == depth { return p.pipe } }
	pipe := vk_pipeline_create(r, v.pl_app, d.vk_module, "vs_main", APP_PS_ENTRY, format, true, vk_app_blend(mode), depth)
	if pipe == 0 {
		// the module passed, the pipeline did not: the shader is given up, it draws nothing (app_shader_ready says so)
		fmt.eprintfln("render: app shader %s: the pipeline was refused, the shader is given up", d.name)
		vk_app_shader_release(r, d)
		return 0
	}
	append(&d.vk_pipes, Vk_App_Pipe{format, mode, depth, pipe})
	return pipe
}

when USE_VULKAN {

// Draws the instance of an application batch. Groups 0 and 1 are the frame's (walk_bind): they stay bound, the layouts agreeing
// on them.
@(private)
vk_draw_app :: proc(r: ^Renderer, s: ^Vk_Submit, b: Batch) {
	f := s.f
	if b.app <= 0 || b.app > len(f.apps) { return }
	v := &r.vk
	a := f.apps[b.app - 1]
	d := app_shader_get(r, a.shader)
	if d == nil || d.vk_module == 0 || v.pl_app == 0 { return }
	pipe := vk_app_pipeline(r, d, s.cur_format, a.blend, s.depth_mode)
	if pipe == 0 { return }
	slot := &v.slots[v.cur]
	if slot.app_sets >= VK_APP_SETS_PER_SLOT {
		if !s.app_full { s.app_full = true; vk_over_limit(v, "app shader draws", slot.app_sets, VK_APP_SETS_PER_SLOT) }
		return
	}
	set: vk.DescriptorSet
	alloc := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = slot.app_pool, descriptorSetCount = 1, pSetLayouts = &v.dsl_app}
	if vk.AllocateDescriptorSets(v.device, &alloc, &set) != .SUCCESS { return }
	slot.app_sets += 1
	params := s.app_params
	images: [MAX_APP_TEXTURES]vk.DescriptorImageInfo
	writes: [1 + MAX_APP_TEXTURES]vk.WriteDescriptorSet
	writes[0] = {sType = .WRITE_DESCRIPTOR_SET, dstSet = set, dstBinding = 0, descriptorCount = 1, descriptorType = .STORAGE_BUFFER, pBufferInfo = &params}
	for t, k in a.textures {
		images[k] = {imageView = vk_tex_view(r, t, v.dummy_rgba.view), imageLayout = .GENERAL}
		writes[1 + k] = {sType = .WRITE_DESCRIPTOR_SET, dstSet = set, dstBinding = u32(1 + k), descriptorCount = 1, descriptorType = .SAMPLED_IMAGE, pImageInfo = &images[k]}
	}
	vk.UpdateDescriptorSets(v.device, len(writes), raw_data(writes[:]), 0, nil)
	if pipe != s.bound_pipe { s.bound_pipe = pipe; vk.CmdBindPipeline(s.cmd, .GRAPHICS, pipe) }
	vk.CmdBindDescriptorSets(s.cmd, .GRAPHICS, v.pl_app, 2, 1, &set, 0, nil)
	walk_draw_instances(r, s, b.first, 1)
}

}   // when USE_VULKAN
