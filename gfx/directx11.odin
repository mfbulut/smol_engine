package gfx

import "core:math"
import "core:math/linalg"
import "vendor:directx/dxgi"
import "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"

Vec2 :: [2]f32
Vec3 :: [3]f32
Vec4 :: [4]f32
Mat4 :: matrix[4, 4]f32

SHADOW_RES         :: 4096
SHADOW_HALF_EXTENT :: f32(4096) * 2

Texture :: struct {
	view: ^d3d11.IShaderResourceView,
}

Mesh :: struct {
	vertex_buffer: ^d3d11.IBuffer,
	index_buffer:  ^d3d11.IBuffer,
	index_count:   u32,
}

Vertex :: struct {
	pos:    Vec3,
	normal: Vec3,
	uv:     Vec2,
}

Material :: struct {
	color:   Vec4,
	texture: Texture,
	unlit:   bool,
}

Constants :: struct {
	view_proj:    Mat4,
	shadow_vp:    Mat4,
	color:        Vec4,
	shadow_texel: f32,
	unlit:        u32,
	_pad:         [2]f32,
}

dx: struct {
	device:             ^d3d11.IDevice,
	ctx:                ^d3d11.IDeviceContext,

	swapchain:          ^dxgi.ISwapChain,
	backbuffer:         ^d3d11.ITexture2D,
	msaa_color_texture: ^d3d11.ITexture2D,
	msaa_render_target: ^d3d11.IRenderTargetView,
	depth_texture:      ^d3d11.ITexture2D,
	depth_stencil:      ^d3d11.IDepthStencilView,

	shadow_dsv:         ^d3d11.IDepthStencilView,
	shadow_srv:         ^d3d11.IShaderResourceView,
	shadow_sampler:     ^d3d11.ISamplerState,
	shadow_rasterizer:  ^d3d11.IRasterizerState,

	input_layout:       ^d3d11.IInputLayout,
	vertex_shader:      ^d3d11.IVertexShader,
	pixel_shader:       ^d3d11.IPixelShader,
	sampler_state:      ^d3d11.ISamplerState,
	rasterizer_state:   ^d3d11.IRasterizerState,
	constant_buffer:    ^d3d11.IBuffer,

	immediate_mesh:     Mesh,
	default_white:      Texture,
	constants:          Constants,
}

dx_init :: proc() {
	feature_level := d3d11.FEATURE_LEVEL._11_0
	swap_chain_desc := dxgi.SWAP_CHAIN_DESC{
		BufferDesc   = {Format = .R8G8B8A8_UNORM},
		SampleDesc   = {Count = 1},
		BufferUsage  = {.RENDER_TARGET_OUTPUT},
		BufferCount  = 2,
		Windowed     = true,
		OutputWindow = window.hwnd,
		SwapEffect   = .FLIP_DISCARD,
	}

	d3d11.CreateDeviceAndSwapChain(
		nil, .HARDWARE, nil, {}, &feature_level, 1, d3d11.SDK_VERSION,
		&swap_chain_desc, &dx.swapchain, &dx.device, nil, &dx.ctx,
	)

	shader_source := #load("shader.hlsl")
	vs_blob, ps_blob, err: ^d3d11.IBlob
	flags := cast(u32)d3d_compiler.D3DCOMPILE_OPTIMIZATION_LEVEL3
	d3d_compiler.Compile(raw_data(shader_source), len(shader_source), "shader.hlsl", nil, nil, "vs_main", "vs_5_0", flags, 0, &vs_blob, &err)
	d3d_compiler.Compile(raw_data(shader_source), len(shader_source), "shader.hlsl", nil, nil, "ps_main", "ps_5_0", flags, 0, &ps_blob, &err)
	if err != nil do panic(string(cstring(err->GetBufferPointer())))
	if err != nil do panic(string(cstring(err->GetBufferPointer())))
	dx.device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &dx.vertex_shader)
	dx.device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &dx.pixel_shader)

	input_elements := [?]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "POSITION", Format = .R32G32B32_FLOAT, AlignedByteOffset = u32(offset_of(Vertex, pos))},
		{SemanticName = "NORMAL",   Format = .R32G32B32_FLOAT, AlignedByteOffset = u32(offset_of(Vertex, normal))},
		{SemanticName = "TEXCOORD", Format = .R32G32_FLOAT,    AlignedByteOffset = u32(offset_of(Vertex, uv))},
	}
	dx.device->CreateInputLayout(raw_data(input_elements[:]), len(input_elements), vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), &dx.input_layout)

	dx.device->CreateSamplerState(&{
		Filter         = .ANISOTROPIC,
		AddressU       = .WRAP,
		AddressV       = .WRAP,
		AddressW       = .WRAP,
		MaxAnisotropy  = 16,
		ComparisonFunc = .NEVER,
		MaxLOD         = d3d11.FLOAT32_MAX,
	}, &dx.sampler_state)

	dx.device->CreateRasterizerState(&{
		FillMode              = .SOLID,
		CullMode              = .BACK,
		FrontCounterClockwise = true,
		DepthClipEnable       = true,
		MultisampleEnable     = true,
	}, &dx.rasterizer_state)

	dx.device->CreateRasterizerState(&{
		FillMode              = .SOLID,
		CullMode              = .BACK,
		FrontCounterClockwise = true,
		DepthBias             = 500,
		DepthBiasClamp        = 0.01,
		SlopeScaledDepthBias  = 2.5,
		DepthClipEnable       = true,
	}, &dx.shadow_rasterizer)

	shadow_texture: ^d3d11.ITexture2D
	dx.device->CreateTexture2D(&{
		Width      = SHADOW_RES,
		Height     = SHADOW_RES,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R32_TYPELESS,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}, nil, &shadow_texture)

	dx.device->CreateDepthStencilView(shadow_texture, &{
		Format        = .D32_FLOAT,
		ViewDimension = .TEXTURE2D,
	}, &dx.shadow_dsv)

	dx.device->CreateShaderResourceView(shadow_texture, &{
		Format        = .R32_FLOAT,
		ViewDimension = .TEXTURE2D,
		Texture2D     = {MostDetailedMip = 0, MipLevels = 1},
	}, &dx.shadow_srv)

	dx.device->CreateSamplerState(&{
		Filter         = .COMPARISON_MIN_MAG_LINEAR_MIP_POINT,
		AddressU       = .CLAMP,
		AddressV       = .CLAMP,
		AddressW       = .CLAMP,
		ComparisonFunc = .LESS_EQUAL,
		MaxLOD         = d3d11.FLOAT32_MAX,
	}, &dx.shadow_sampler)

	dx.device->CreateBuffer(&{
		ByteWidth      = size_of(Constants),
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}, nil, &dx.constant_buffer)

	dx.device->CreateBuffer(&{
		ByteWidth      = 65536 * size_of(Vertex),
		Usage          = .DYNAMIC,
		BindFlags      = {.VERTEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}, nil, &dx.immediate_mesh.vertex_buffer)

	dx.device->CreateBuffer(&{
		ByteWidth      = 65536 * 3 * size_of(u32),
		Usage          = .DYNAMIC,
		BindFlags      = {.INDEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}, nil, &dx.immediate_mesh.index_buffer)

	dx.ctx->RSSetState(dx.rasterizer_state)
	dx.ctx->IASetInputLayout(dx.input_layout)
	dx.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	dx.ctx->VSSetShader(dx.vertex_shader, nil, 0)
	dx.ctx->PSSetSamplers(0, 1, &dx.sampler_state)
	dx.ctx->PSSetSamplers(1, 1, &dx.shadow_sampler)
	dx.ctx->VSSetConstantBuffers(0, 1, &dx.constant_buffer)
	dx.ctx->PSSetConstantBuffers(0, 1, &dx.constant_buffer)
	dx.default_white = create_texture(1, 1, {255, 255, 255, 255}, true)
}

shadow_begin :: proc(center: Vec3) {
	L := linalg.normalize(Vec3{0.5, 1.0, 0.35})
	light_up := Vec3{0, 1, 0}
	light_s := linalg.normalize(linalg.cross(-L, light_up))
	light_u := linalg.cross(light_s, -L)

	texel_world := (2.0 * SHADOW_HALF_EXTENT) / f32(SHADOW_RES)
	sx := math.floor(linalg.dot(center, light_s) / texel_world) * texel_world
	sy := math.floor(linalg.dot(center, light_u) / texel_world) * texel_world
	sz := linalg.dot(center, -L)
	snapped := light_s * sx + light_u * sy - L * sz

	z_pull :: f32(12000.0)
	z_far := z_pull + SHADOW_HALF_EXTENT * 2.0
	light_view := linalg.matrix4_look_at_f32(snapped + L * z_pull, snapped, light_up)
	light_proj := linalg.matrix_ortho3d_f32(-SHADOW_HALF_EXTENT, SHADOW_HALF_EXTENT, -SHADOW_HALF_EXTENT, SHADOW_HALF_EXTENT, -z_far, z_far)

	dx.constants.shadow_vp    = light_proj * light_view
	dx.constants.shadow_texel = 1.0 / f32(SHADOW_RES)
	dx.constants.view_proj    = dx.constants.shadow_vp

	dx.ctx->RSSetState(dx.shadow_rasterizer)
	dx.ctx->RSSetViewports(1, &d3d11.VIEWPORT{0, 0, f32(SHADOW_RES), f32(SHADOW_RES), 0, 1})
	dx.ctx->ClearDepthStencilView(dx.shadow_dsv, {.DEPTH}, 1.0, 0)
	dx.ctx->PSSetShaderResources(1, 1, &dx.default_white.view)
	dx.ctx->OMSetRenderTargets(0, nil, dx.shadow_dsv)
	dx.ctx->PSSetShader(nil, nil, 0)
}

gpu_begin :: proc() {
	if window.resized && window.size.x > 0 && window.size.y > 0 {
		recreate_swapchain(u32(window.size.x), u32(window.size.y))
		window.resized = false
	}
	dx.ctx->ClearRenderTargetView(dx.msaa_render_target, &{})
	dx.ctx->ClearDepthStencilView(dx.depth_stencil, {.DEPTH}, 1.0, 0)
	dx.ctx->RSSetState(dx.rasterizer_state)
	dx.ctx->RSSetViewports(1, &d3d11.VIEWPORT{0, 0, f32(window.size.x), f32(window.size.y), 0, 1})
	dx.ctx->OMSetRenderTargets(1, &dx.msaa_render_target, dx.depth_stencil)
	dx.ctx->PSSetShaderResources(1, 1, &dx.shadow_srv)
	dx.ctx->PSSetShader(dx.pixel_shader, nil, 0)
}

gpu_end :: proc() {
	dx.ctx->ResolveSubresource(dx.backbuffer, 0, dx.msaa_color_texture, 0, .R8G8B8A8_UNORM)
	dx.swapchain->Present(1, {})
}

create_texture :: proc(width, height: u32, pixels: []u8, srgb := true) -> (tex: Texture) {
	texture: ^d3d11.ITexture2D
	dx.device->CreateTexture2D(&{
		Width      = width,
		Height     = height,
		ArraySize  = 1,
		Format     = srgb ? .R8G8B8A8_UNORM_SRGB : .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE, .RENDER_TARGET},
		MiscFlags  = {.GENERATE_MIPS},
	}, nil, &texture)

	dx.device->CreateShaderResourceView(texture, nil, &tex.view)
	dx.ctx->UpdateSubresource(texture, 0, nil, raw_data(pixels), width * 4, 0)
	dx.ctx->GenerateMips(tex.view)
	texture->Release()
	return
}

create_mesh :: proc(vertices: []Vertex, indices: []u32) -> (m: Mesh) {
	dx.device->CreateBuffer(&{
		ByteWidth = u32(len(vertices) * size_of(Vertex)),
		Usage     = .IMMUTABLE,
		BindFlags = {.VERTEX_BUFFER},
	}, &{pSysMem = raw_data(vertices)}, &m.vertex_buffer)

	dx.device->CreateBuffer(&{
		ByteWidth = u32(len(indices) * size_of(u32)),
		Usage     = .IMMUTABLE,
		BindFlags = {.INDEX_BUFFER},
	}, &{pSysMem = raw_data(indices)}, &m.index_buffer)
	m.index_count = u32(len(indices))
	return
}

draw_mesh :: proc(mesh: Mesh, material: Material) {
	dx.constants.color = material.color
	dx.constants.unlit = u32(material.unlit)

	mapped: d3d11.MAPPED_SUBRESOURCE
	if dx.ctx->Map(dx.constant_buffer, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		(cast(^Constants)mapped.pData)^ = dx.constants
		dx.ctx->Unmap(dx.constant_buffer, 0)
	}

	tex := material.texture.view != nil ? material.texture.view : dx.default_white.view
	offset := u32(0)
	stride := u32(size_of(Vertex))
	vertex_buffer := mesh.vertex_buffer
	dx.ctx->PSSetShaderResources(0, 1, &tex)
	dx.ctx->IASetVertexBuffers(0, 1, &vertex_buffer, &stride, &offset)
	dx.ctx->IASetIndexBuffer(mesh.index_buffer, .R32_UINT, 0)
	dx.ctx->DrawIndexed(mesh.index_count, 0, 0)
}

draw_immediate :: proc(vertices: []Vertex, indices: []u32, material := Material{color = {1, 1, 1, 1}}) {
	mapped: d3d11.MAPPED_SUBRESOURCE
	if dx.ctx->Map(dx.immediate_mesh.vertex_buffer, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		copy((cast([^]Vertex)mapped.pData)[:len(vertices)], vertices)
		dx.ctx->Unmap(dx.immediate_mesh.vertex_buffer, 0)
	}
	if dx.ctx->Map(dx.immediate_mesh.index_buffer, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		copy((cast([^]u32)mapped.pData)[:len(indices)], indices)
		dx.ctx->Unmap(dx.immediate_mesh.index_buffer, 0)
	}
	dx.immediate_mesh.index_count = u32(len(indices))
	draw_mesh(dx.immediate_mesh, material)
}

recreate_swapchain :: proc(width, height: u32) {
	if dx.backbuffer != nil {
		dx.ctx->OMSetRenderTargets(0, nil, nil)
		dx.msaa_render_target->Release()
		dx.msaa_color_texture->Release()
		dx.depth_stencil->Release()
		dx.depth_texture->Release()
		dx.backbuffer->Release()
		dx.swapchain->ResizeBuffers(0, width, height, .UNKNOWN, {})
	}

	dx.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, cast(^rawptr)&dx.backbuffer)

	dx.device->CreateTexture2D(&{
		Width      = width,
		Height     = height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 4},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}, nil, &dx.msaa_color_texture)

	dx.device->CreateRenderTargetView(dx.msaa_color_texture, nil, &dx.msaa_render_target)

	dx.device->CreateTexture2D(&{
		Width      = width,
		Height     = height,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .D32_FLOAT,
		SampleDesc = {Count = 4},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL},
	}, nil, &dx.depth_texture)

	dx.device->CreateDepthStencilView(dx.depth_texture, nil, &dx.depth_stencil)
}