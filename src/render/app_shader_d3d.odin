#+build windows
package render

@(require) import "core:fmt"
@(require) import "core:mem"
@(require) import "core:strings"
@(require) import win "core:sys/windows"
@(require) import "vendor:directx/d3d11"

// Direct3D 11 side of application shaders (app_shader.odin has the shared types and the create / destroy bookkeeping):
// none is made (d3d_app_shader_make); the per-mode blend states, the draw and the empty texture stay until the backend goes. Built
// only for the Direct3D backend (`USE_D3D11`); the Vulkan side is vk_app.odin.
when USE_D3D11 {

@(private) APP_PARAMS_REGISTER :: 13   // t13: the parameters' table of a draw

// Direct3D 11 draws no application shader: they are Bento, compiled to SPIR-V and DXIL (app_shader.odin), and this backend only
// has the renderer's own WGSL. The program's fallback draws instead.
@(private)
d3d_app_shader_make :: proc(r: ^Renderer, d: ^App_Shader_Data, hash: string) -> bool {
	fmt.eprintfln("render: app shader %s: Direct3D 11 draws no application shader", d.name)
	return false
}

@(private)
d3d_app_shader_release :: proc(d: ^App_Shader_Data) {
	if d.ps != nil { d.ps->Release(); d.ps = nil }
}

// After a device loss: nothing to make again (d3d_app_shader_make).
@(private)
d3d_app_shaders_recreate :: proc(r: ^Renderer) {}

// The blend states of the four modes (premultiplied results).
@(private)
d3d_app_blend_states :: proc(r: ^Renderer) {
	for mode in App_Blend {
		bd := d3d11.BLEND_DESC{}
		rt := d3d11.RENDER_TARGET_BLEND_DESC{
			BlendEnable = true, BlendOp = .ADD, BlendOpAlpha = .ADD,
			SrcBlendAlpha = .ONE, DestBlendAlpha = .INV_SRC_ALPHA,
			RenderTargetWriteMask = u8(d3d11.COLOR_WRITE_ENABLE_ALL),
		}
		switch mode {
		case .Normal:   rt.SrcBlend, rt.DestBlend = .ONE, .INV_SRC_ALPHA
		case .Add:      rt.SrcBlend, rt.DestBlend = .ONE, .ONE
		case .Screen:   rt.SrcBlend, rt.DestBlend = .ONE, .INV_SRC_COLOR
		case .Multiply: rt.SrcBlend, rt.DestBlend = .DEST_COLOR, .INV_SRC_ALPHA
		}
		bd.RenderTarget[0] = rt
		r.device->CreateBlendState(&bd, &r.app_blend[mode])
	}
}

// Draws the instance of an application batch with its shader, textures and parameters; the main pipeline's state is put back.
@(private)
d3d_draw_app :: proc(r: ^Renderer, s: ^D3d_Submit, f: Frame_Data, b: Batch) {
	if b.app <= 0 || b.app > len(f.apps) { return }
	at := b.first
	if !s.retained_vb {
		ok: bool
		if at, _, ok = d3d_bind_page(r, s, b.first, 1); !ok { return }
	}
	a := f.apps[b.app - 1]
	d := app_shader_get(r, a.shader)
	if d == nil || d.ps == nil || r.app_params_view == nil || r.app_blend[a.blend] == nil { return }
	if r.slug.on { slug_select(r, false) }
	views: [1 + MAX_APP_TEXTURES]^d3d11.IShaderResourceView
	views[0] = r.app_params_view
	for t, k in a.textures { views[1 + k] = texture_view(r, t) != nil ? texture_view(r, t) : r.app_empty_view }
	r.ctx->PSSetShaderResources(APP_PARAMS_REGISTER, u32(len(views)), &views[0])
	r.ctx->PSSetShader(d.ps, nil, 0)
	r.ctx->OMSetBlendState(r.app_blend[a.blend], nil, ~u32(0))
	r.ctx->DrawInstanced(QUAD_VERTICES, 1, 0, u32(at))
	none: [1 + MAX_APP_TEXTURES]^d3d11.IShaderResourceView
	r.ctx->PSSetShaderResources(APP_PARAMS_REGISTER, u32(len(none)), &none[0])
	r.ctx->PSSetShader(r.ps, nil, 0)
	r.ctx->OMSetBlendState(r.blend, nil, ~u32(0))
}

// A 1 x 1 transparent texture for the slots a draw leaves empty (made with the pipeline).
@(private)
d3d_app_empty_texture :: proc(r: ^Renderer) {
	desc := d3d11.TEXTURE2D_DESC{
		Width = 1, Height = 1, MipLevels = 1, ArraySize = 1, Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1}, Usage = .DEFAULT, BindFlags = {.SHADER_RESOURCE},
	}
	zero: [4]u8
	init := d3d11.SUBRESOURCE_DATA{pSysMem = &zero[0], SysMemPitch = 4}
	if r.device->CreateTexture2D(&desc, &init, &r.app_empty_tex) == 0 && r.app_empty_tex != nil {
		r.device->CreateShaderResourceView(r.app_empty_tex, nil, &r.app_empty_view)
	}
}

@(private)
d3d_app_objects_release :: proc(r: ^Renderer) {
	for &s in r.app_blend { if s != nil { s->Release(); s = nil } }
	if r.app_params_view != nil { r.app_params_view->Release(); r.app_params_view = nil }
	if r.app_params_buf != nil { r.app_params_buf->Release(); r.app_params_buf = nil }
	r.app_params_cap = 0
	if r.app_empty_view != nil { r.app_empty_view->Release(); r.app_empty_view = nil }
	if r.app_empty_tex != nil { r.app_empty_tex->Release(); r.app_empty_tex = nil }
	for &d in r.apps { d3d_app_shader_release(&d) }
}

}   // when USE_D3D11
