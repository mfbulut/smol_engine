package gfx

import "core:math/linalg"
import "vendor:directx/dxgi"
import "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"

Vec2 :: [2]f32
Vec3 :: [3]f32
Vec4 :: [4]f32
Mat4 :: matrix[4, 4]f32

SHADOW_RES         :: 4096
SHADOW_HALF_EXTENT :: f32(4096) * 4

Texture :: struct {
	view: ^d3d11.IShaderResourceView,
}

Mesh :: struct {
	vertex_buffer: ^d3d11.IBuffer,
	index_buffer:  ^d3d11.IBuffer,
	index_count:   u32,
	texture:       Texture,
	unlit:         bool,
	transparent:   bool,
}

Vertex :: struct {
	pos:    Vec3,
	normal: Vec3,
	uv:     Vec2,
	color:  Vec4,
}

Constants :: struct {
	view_proj:    Mat4,
	shadow_vp:    Mat4,
	shadow_texel: f32,
	unlit:        u32,
	_pad:         [2]f32,
}

dx: struct {
	device:             ^d3d11.IDevice,
	ctx:                ^d3d11.IDeviceContext,

	swapchain:          ^dxgi.ISwapChain,
	render_target:      ^d3d11.IRenderTargetView,
	depth_texture:      ^d3d11.ITexture2D,
	depth_stencil:      ^d3d11.IDepthStencilView,

	shadow_texture:     ^d3d11.ITexture2D,
	shadow_dsv:         ^d3d11.IDepthStencilView,
	shadow_srv:         ^d3d11.IShaderResourceView,
	shadow_sampler:     ^d3d11.ISamplerState,
	shadow_rasterizer:  ^d3d11.IRasterizerState,

	input_layout:       ^d3d11.IInputLayout,
	vertex_shader:      ^d3d11.IVertexShader,
	pixel_shader:       ^d3d11.IPixelShader,
	sampler_state:      ^d3d11.ISamplerState,
	rasterizer_state:   ^d3d11.IRasterizerState,
	blend_state:        ^d3d11.IBlendState,
	constant_buffer:    ^d3d11.IBuffer,

	immediate_mesh:     Mesh,
	default_white:      Texture,
	constants:          Constants,
}

dx_init :: proc() {
	feature_level := d3d11.FEATURE_LEVEL._11_0
	swap_chain_desc := dxgi.SWAP_CHAIN_DESC{
		BufferDesc   = {Format = .R8G8B8A8_UNORM},
		SampleDesc   = {Count = 4},
		BufferUsage  = {.RENDER_TARGET_OUTPUT},
		BufferCount  = 1,
		Windowed     = true,
		OutputWindow = window.hwnd,
		SwapEffect   = .DISCARD,
	}

	d3d11.CreateDeviceAndSwapChain(
		nil, .HARDWARE, nil, {}, &feature_level, 1, d3d11.SDK_VERSION,
		&swap_chain_desc, &dx.swapchain, &dx.device, nil, &dx.ctx,
	)

	shader_source := #load("shader.hlsl")
	vs_blob, ps_blob, err: ^d3d11.IBlob
	flags := transmute(u32)d3d_compiler.D3DCOMPILE_OPTIMIZATION_LEVEL3
	d3d_compiler.Compile(raw_data(shader_source), len(shader_source), "shader.hlsl", nil, nil, "vs_main", "vs_5_0", flags, 0, &vs_blob, &err)
	if err != nil do panic(string(cstring(err->GetBufferPointer())))
	d3d_compiler.Compile(raw_data(shader_source), len(shader_source), "shader.hlsl", nil, nil, "ps_main", "ps_5_0", flags, 0, &ps_blob, &err)
	if err != nil do panic(string(cstring(err->GetBufferPointer())))
	dx.device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &dx.vertex_shader)
	dx.device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &dx.pixel_shader)

	input_elements := [?]d3d11.INPUT_ELEMENT_DESC{
		{SemanticName = "POSITION", Format = .R32G32B32_FLOAT,    AlignedByteOffset = u32(offset_of(Vertex, pos))},
		{SemanticName = "NORMAL",   Format = .R32G32B32_FLOAT,    AlignedByteOffset = u32(offset_of(Vertex, normal))},
		{SemanticName = "TEXCOORD", Format = .R32G32_FLOAT,       AlignedByteOffset = u32(offset_of(Vertex, uv))},
		{SemanticName = "COLOR",    Format = .R32G32B32A32_FLOAT, AlignedByteOffset = u32(offset_of(Vertex, color))},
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

	dx.device->CreateBlendState(&{
		AlphaToCoverageEnable = true,
		RenderTarget = {
			0 = {
				SrcBlend              = .ONE,
				DestBlend             = .ZERO,
				BlendOp               = .ADD,
				SrcBlendAlpha         = .ONE,
				DestBlendAlpha        = .ZERO,
				BlendOpAlpha          = .ADD,
				RenderTargetWriteMask = 15,
			},
		},
	}, &dx.blend_state)

	dx.device->CreateTexture2D(&{
		Width      = SHADOW_RES,
		Height     = SHADOW_RES,
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R32_TYPELESS,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}, nil, &dx.shadow_texture)

	dx.device->CreateDepthStencilView(dx.shadow_texture, &{
		Format        = .D32_FLOAT,
		ViewDimension = .TEXTURE2D,
	}, &dx.shadow_dsv)

	dx.device->CreateShaderResourceView(dx.shadow_texture, &{
		Format        = .R32_FLOAT,
		ViewDimension = .TEXTURE2D,
		Texture2D     = {MipLevels = 1},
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

	dx.ctx->IASetInputLayout(dx.input_layout)
	dx.ctx->IASetPrimitiveTopology(.TRIANGLELIST)
	dx.ctx->VSSetShader(dx.vertex_shader, nil, 0)
	dx.ctx->PSSetSamplers(0, 1, &dx.sampler_state)
	dx.ctx->PSSetSamplers(1, 1, &dx.shadow_sampler)
	dx.ctx->VSSetConstantBuffers(0, 1, &dx.constant_buffer)
	dx.ctx->PSSetConstantBuffers(0, 1, &dx.constant_buffer)
	dx.ctx->OMSetBlendState(dx.blend_state, nil, 0xFFFFFFFF)
	dx.default_white = create_texture(1, 1, {255, 255, 255, 255}, true)
}

recreate_swapchain :: proc(width, height: u32) {
	if dx.render_target != nil {
		dx.ctx->OMSetRenderTargets(0, nil, nil)
		dx.render_target->Release()
		dx.depth_stencil->Release()
		dx.depth_texture->Release()
		dx.swapchain->ResizeBuffers(0, width, height, .UNKNOWN, {})
	}

	backbuffer: ^d3d11.ITexture2D
	dx.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, cast(^rawptr)&backbuffer)
	dx.device->CreateRenderTargetView(backbuffer, nil, &dx.render_target)
	backbuffer->Release()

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

shadow_begin :: proc(center: Vec3) {
	L := linalg.normalize(Vec3{0.5, 1.0, 0.35})
	light_up := Vec3{0, 1, 0}
	light_s := linalg.normalize(linalg.cross(-L, light_up))
	light_u := linalg.cross(light_s, -L)

	texel_world := (2.0 * SHADOW_HALF_EXTENT) / f32(SHADOW_RES)
	sx := linalg.floor(linalg.dot(center, light_s) / texel_world) * texel_world
	sy := linalg.floor(linalg.dot(center, light_u) / texel_world) * texel_world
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

mesh_begin :: proc() {
	if window.resized && window.size.x > 0 && window.size.y > 0 {
		recreate_swapchain(u32(window.size.x), u32(window.size.y))
		window.resized = false
	}
	dx.ctx->ClearRenderTargetView(dx.render_target, &{})
	dx.ctx->ClearDepthStencilView(dx.depth_stencil, {.DEPTH}, 1.0, 0)
	dx.ctx->RSSetState(dx.rasterizer_state)
	dx.ctx->RSSetViewports(1, &d3d11.VIEWPORT{0, 0, f32(window.size.x), f32(window.size.y), 0, 1})
	dx.ctx->OMSetRenderTargets(1, &dx.render_target, dx.depth_stencil)
	dx.ctx->PSSetShaderResources(1, 1, &dx.shadow_srv)
	dx.ctx->PSSetShader(dx.pixel_shader, nil, 0)
}

present :: proc() {
	dx.swapchain->Present(1, {})
}

create_texture :: proc(width, height: u32, pixels: []u8, srgb := true) -> (tex: Texture) {
	texture: ^d3d11.ITexture2D
	dx.device->CreateTexture2D(&{
		Width      = width,
		Height     = height,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM_SRGB if srgb else .R8G8B8A8_UNORM,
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

create_texture_bc7 :: proc(width, height: u32, data: []u8, srgb := true) -> (tex: Texture) {
	subs: [16]d3d11.SUBRESOURCE_DATA
	w, h, off, count := width, height, 0, u32(0)

	for count < len(subs) {
		pitch := (w + 3) / 4 * 16
		size  := pitch * ((h + 3) / 4)
		if off + int(size) > len(data) do break
		subs[count] = {raw_data(data[off:]), pitch, size}
		off += int(size)
		count += 1
		if w == 1 && h == 1 do break
		w, h = max(w / 2, 1), max(h / 2, 1)
	}

	texture: ^d3d11.ITexture2D
	dx.device->CreateTexture2D(&{
		Width = width,
		Height = height,
		MipLevels = count,
		ArraySize = 1,
		Format = .BC7_UNORM_SRGB if srgb else .BC7_UNORM,
		SampleDesc = {Count = 1},
		Usage = .IMMUTABLE,
		BindFlags = {.SHADER_RESOURCE},
	}, &subs[0], &texture)
	dx.device->CreateShaderResourceView(texture, nil, &tex.view)
	texture->Release()
	return
}

destroy_texture :: proc(tex: ^Texture) {
	if tex.view != nil do tex.view->Release()
	tex^ = {}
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

destroy_mesh :: proc(m: ^Mesh) {
	if m.vertex_buffer != nil do m.vertex_buffer->Release()
	if m.index_buffer  != nil do m.index_buffer->Release()
	m^ = {}
}

draw_mesh :: proc(mesh: Mesh) {
	dx.constants.unlit = u32(mesh.unlit)

	mapped: d3d11.MAPPED_SUBRESOURCE
	if dx.ctx->Map(dx.constant_buffer, 0, .WRITE_DISCARD, {}, &mapped) >= 0 {
		(cast(^Constants)mapped.pData)^ = dx.constants
		dx.ctx->Unmap(dx.constant_buffer, 0)
	}

	tex := mesh.texture.view != nil ? mesh.texture.view : dx.default_white.view
	offset := u32(0)
	stride := u32(size_of(Vertex))
	vertex_buffer := mesh.vertex_buffer
	dx.ctx->PSSetShaderResources(0, 1, &tex)
	dx.ctx->IASetVertexBuffers(0, 1, &vertex_buffer, &stride, &offset)
	dx.ctx->IASetIndexBuffer(mesh.index_buffer, .R32_UINT, 0)
	dx.ctx->DrawIndexed(mesh.index_count, 0, 0)
}

draw_immediate :: proc(vertices: []Vertex, indices: []u32, texture := Texture{}, unlit := false) {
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
	dx.immediate_mesh.texture = texture
	dx.immediate_mesh.unlit = unlit
	draw_mesh(dx.immediate_mesh)
}

draw_text :: proc(text: string, x, y, size: f32, color := Vec4{1, 1, 1, 1}, centered := false) {
	verts   := make([dynamic]Vertex, 0, len(text) * 80, context.temp_allocator)
	indices := make([dynamic]u32, 0, len(text) * 120, context.temp_allocator)

	start_x := x - (f32(len(text) * 6 - 1) * size * 0.5 if centered else 0)
	cx, cy := start_x, y

	for ch in text {
		if ch == '\n' {
			cx = start_x
			cy += 8 * size
			continue
		}
		if u32(ch) < len(FONT) {
			for bits, row in FONT[ch] {
				for col in 0 ..< 5 {
					if bits & (1 << u32(4 - col)) == 0 do continue
					x0, y0 := cx + f32(col) * size, cy + f32(row) * size
					b := u32(len(verts))
					append(&verts,
						{pos = {x0,        y0,        0}, color = color},
						{pos = {x0,        y0 + size, 0}, color = color},
						{pos = {x0 + size, y0 + size, 0}, color = color},
						{pos = {x0 + size, y0,        0}, color = color},
					)
					append(&indices, b, b + 1, b + 2, b, b + 2, b + 3)
				}
			}
		}
		cx += 6 * size
	}

	draw_immediate(verts[:], indices[:], unlit = true)
}

@(rodata)
FONT := [128][7]u8{
	'!' = {0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04}, '"' = {0x0A, 0x0A, 0x0A, 0x00, 0x00, 0x00, 0x00}, '#' = {0x0A, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x0A},
	'$' = {0x04, 0x0F, 0x14, 0x0E, 0x05, 0x1E, 0x04}, '%' = {0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03}, '&' = {0x0C, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0D},
	'\''= {0x04, 0x04, 0x08, 0x00, 0x00, 0x00, 0x00}, '(' = {0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02}, ')' = {0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08},
	'*' = {0x00, 0x04, 0x15, 0x0E, 0x15, 0x04, 0x00}, '+' = {0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00}, ',' = {0x00, 0x00, 0x00, 0x00, 0x04, 0x04, 0x08},
	'-' = {0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00}, '.' = {0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C}, '/' = {0x01, 0x01, 0x02, 0x04, 0x08, 0x10, 0x10},
	'0' = {0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E}, '1' = {0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E}, '2' = {0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F},
	'3' = {0x0E, 0x11, 0x01, 0x06, 0x01, 0x11, 0x0E}, '4' = {0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02}, '5' = {0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E},
	'6' = {0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E}, '7' = {0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08}, '8' = {0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E},
	'9' = {0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C}, ':' = {0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00}, ';' = {0x00, 0x00, 0x04, 0x00, 0x04, 0x04, 0x08},
	'<' = {0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02}, '=' = {0x00, 0x00, 0x1F, 0x00, 0x1F, 0x00, 0x00}, '>' = {0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08},
	'?' = {0x0E, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04}, '@' = {0x0E, 0x11, 0x17, 0x15, 0x17, 0x10, 0x0E}, 'A' = {0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11},
	'B' = {0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E}, 'C' = {0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E}, 'D' = {0x1E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1E},
	'E' = {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F}, 'F' = {0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10}, 'G' = {0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F},
	'H' = {0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11}, 'I' = {0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E}, 'J' = {0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C},
	'K' = {0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11}, 'L' = {0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F}, 'M' = {0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11},
	'N' = {0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11}, 'O' = {0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E}, 'P' = {0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10},
	'Q' = {0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D}, 'R' = {0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11}, 'S' = {0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E},
	'T' = {0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04}, 'U' = {0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E}, 'V' = {0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04},
	'W' = {0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11}, 'X' = {0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11}, 'Y' = {0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04},
	'Z' = {0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F}, '[' = {0x0E, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0E}, '\\'= {0x10, 0x10, 0x08, 0x04, 0x02, 0x01, 0x01},
	']' = {0x0E, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0E}, '^' = {0x04, 0x0A, 0x11, 0x00, 0x00, 0x00, 0x00}, '_' = {0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F},
	'`' = {0x08, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00}, 'a' = {0x00, 0x00, 0x0E, 0x01, 0x0F, 0x11, 0x0F}, 'b' = {0x10, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x1E},
	'c' = {0x00, 0x00, 0x0E, 0x11, 0x10, 0x11, 0x0E}, 'd' = {0x01, 0x01, 0x0F, 0x11, 0x11, 0x11, 0x0F}, 'e' = {0x00, 0x00, 0x0E, 0x11, 0x1F, 0x10, 0x0E},
	'f' = {0x06, 0x08, 0x08, 0x1C, 0x08, 0x08, 0x08}, 'g' = {0x00, 0x0F, 0x11, 0x11, 0x0F, 0x01, 0x0E}, 'h' = {0x10, 0x10, 0x1E, 0x11, 0x11, 0x11, 0x11},
	'i' = {0x04, 0x00, 0x0C, 0x04, 0x04, 0x04, 0x0E}, 'j' = {0x02, 0x00, 0x06, 0x02, 0x02, 0x12, 0x0C}, 'k' = {0x10, 0x10, 0x12, 0x14, 0x18, 0x14, 0x12},
	'l' = {0x0C, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E}, 'm' = {0x00, 0x00, 0x1A, 0x15, 0x15, 0x11, 0x11}, 'n' = {0x00, 0x00, 0x1E, 0x11, 0x11, 0x11, 0x11},
	'o' = {0x00, 0x00, 0x0E, 0x11, 0x11, 0x11, 0x0E}, 'p' = {0x00, 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10}, 'q' = {0x00, 0x0F, 0x11, 0x11, 0x0F, 0x01, 0x01},
	'r' = {0x00, 0x00, 0x16, 0x19, 0x10, 0x10, 0x10}, 's' = {0x00, 0x00, 0x0F, 0x10, 0x0E, 0x01, 0x1E}, 't' = {0x08, 0x08, 0x1C, 0x08, 0x08, 0x09, 0x06},
	'u' = {0x00, 0x00, 0x11, 0x11, 0x11, 0x13, 0x0D}, 'v' = {0x00, 0x00, 0x11, 0x11, 0x11, 0x0A, 0x04}, 'w' = {0x00, 0x00, 0x11, 0x11, 0x15, 0x15, 0x0A},
	'x' = {0x00, 0x00, 0x11, 0x0A, 0x04, 0x0A, 0x11}, 'y' = {0x00, 0x11, 0x11, 0x11, 0x0F, 0x01, 0x0E}, 'z' = {0x00, 0x00, 0x1F, 0x02, 0x04, 0x08, 0x1F},
	'{' = {0x02, 0x04, 0x04, 0x08, 0x04, 0x04, 0x02}, '|' = {0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04}, '}' = {0x08, 0x04, 0x04, 0x02, 0x04, 0x04, 0x08},
	'~' = {0x00, 0x00, 0x08, 0x15, 0x02, 0x00, 0x00},
}