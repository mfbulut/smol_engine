package main

import "core:math"
import "core:math/linalg"
import "core:encoding/hxa"
import "core:strconv"
import "gfx"

PLAYER_RADIUS :: f32(16.0)
PLAYER_HEIGHT :: f32(72.0)
EYE_HEIGHT    :: f32(64.0)

MAX_SPEED     :: f32(250.0)
AIR_CAP       :: f32(30.0)
STOP_SPEED    :: f32(80.0)
GRAVITY       :: f32(800.0)
JUMP_VEL      :: f32(302.0)
ACCEL         :: f32(5.5)
AIR_ACCEL     :: f32(150.0)
FRICTION      :: f32(5.2)

FIXED_DT      :: f32(1.0 / 128.0)
MOUSE_SENS    :: f32(0.0022)

Tri :: struct { a, b, c, n: gfx.Vec3 }
grid:  [0x4000][dynamic]Tri
draws: [dynamic]gfx.Mesh

player: struct {
	pos:       gfx.Vec3,
	vel:       gfx.Vec3,
	yaw:       f32,
	pitch:     f32,
	grounded:  bool,
}

main :: proc() {
	gfx.init("Surf")
	map_load("surf_utopia.hxa")
	player_reset()

	for {
		gfx.poll()
		if gfx.key_is_pressed(.R) do player_reset()

		if gfx.key_is_pressed(.Esc) {
			gfx.set_mouse_locked(false)
		} else if !gfx.window.mouse_locked && gfx.key_is_pressed(.Mouse_Left) {
			gfx.set_mouse_locked(true)
		} else if gfx.window.mouse_locked {
			d := gfx.mouse_delta()
			player.yaw += d.x * MOUSE_SENS
			player.pitch = clamp(player.pitch - d.y * MOUSE_SENS, -1.55, 1.55)
		}

		sp, cp := math.sincos(player.pitch)
		sy,	cy := math.sincos(player.yaw)
		forward := gfx.Vec3{cp * cy, sp, cp * sy}
		eye := player.pos + {0, EYE_HEIGHT, 0}

		@(static) accum: f32
		accum += gfx.frame_time()
		for accum >= FIXED_DT {
			player_update(FIXED_DT)
			accum -= FIXED_DT
		}

		if gfx.key_is_pressed(.Mouse_Right) do player.vel += forward * 500

		size := linalg.max(gfx.window.size, 1)
		view := linalg.matrix4_look_at(eye, eye + forward, {0, 1, 0})
		proj := linalg.matrix4_perspective(linalg.to_radians(f32(90)), f32(size.x) / f32(size.y), 4, 100000)

		gfx.shadow_begin(eye)
		for m in draws do if !m.unlit && !m.transparent do gfx.draw_mesh(m)
		gfx.dx.constants.view_proj = proj * view
		gfx.mesh_begin()
		for m in draws do gfx.draw_mesh(m)

		gfx.dx.constants.view_proj = linalg.matrix_ortho3d(0, f32(size.x), f32(size.y), 0, -1, 1)
		speed_buf: [16]byte
		speed_str := strconv.write_int(speed_buf[:], max(0, i64(linalg.length(player.vel.xz))), 10)
		gfx.draw_text(speed_str, f32(size.x) * 0.5, f32(size.y) - 80, 6, centered = true)

		gfx.present()
		free_all(context.temp_allocator)
	}
}

player_reset :: proc() {
	player = {pos = {0.0, 12802, -13920}, yaw = math.PI / 2}
}

player_update :: proc(dt: f32) {
	sy,	cy := math.sincos(player.yaw)
	fmove := gfx.Vec3(int(gfx.key_is_down(.W)) - int(gfx.key_is_down(.S)))
	smove := gfx.Vec3(int(gfx.key_is_down(.D)) - int(gfx.key_is_down(.A)))
	wish := linalg.normalize0({cy, 0, sy} * fmove + {-sy, 0, cy} * smove)

	if player.grounded && gfx.key_is_down(.Space) {
		player.vel.y = JUMP_VEL
		player.grounded = false
	}

	if player.grounded {
		if speed := linalg.length(player.vel); speed > 1e-4 {
			drop := max(speed, STOP_SPEED) * FRICTION * dt
			player.vel *= max(speed - drop, 0) / speed
		} else {
			player.vel = {}
		}

		if add := MAX_SPEED - linalg.dot(player.vel, wish); add > 0 {
			player.vel += wish * min(ACCEL * MAX_SPEED * dt, add)
		}
	} else {
		if add := AIR_CAP - linalg.dot(player.vel, wish); add > 0 {
			player.vel += wish * min(AIR_ACCEL * MAX_SPEED * dt, add)
		}
	}

	player.vel.y -= GRAVITY * dt
	if speed := linalg.length(player.vel); speed > 3500 {
		player.vel *= 3500 / speed
	}

	player.grounded = false
	player.pos += player.vel * dt

	for _ in 0 ..< 4 {
		depth, n, standable := deepest_contact(player.pos)
		if depth <= 0.001 do break
		player.pos += n * depth
		if standable && player.vel.y <= 140 do player.grounded = true
		if vn := linalg.dot(player.vel, n); vn < 0 do player.vel -= n * vn
	}
}

cell_coord :: proc(p: gfx.Vec3) -> [3]i32 {
	return cast([3]i32)(p / 512)
}

cell_hash :: proc(c: [3]i32) -> u32 {
	return (u32(c.x) * 73856093 ~ u32(c.y) * 19349663 ~ u32(c.z) * 83492791) % len(grid)
}

deepest_contact :: proc(pos: gfx.Vec3) -> (depth: f32, normal: gfx.Vec3, standable: bool) {
	y0, y1 := pos.y + PLAYER_RADIUS, pos.y + PLAYER_HEIGHT - PLAYER_RADIUS
	cmin := cell_coord(pos - {PLAYER_RADIUS, 0, PLAYER_RADIUS})
	cmax := cell_coord(pos + {PLAYER_RADIUS, PLAYER_HEIGHT, PLAYER_RADIUS})

	for cz in cmin.z ..= cmax.z do for cy in cmin.y ..= cmax.y do for cx in cmin.x ..= cmax.x {
		for tri in grid[cell_hash({cx, cy, cz})] {
			for i in 0 ..= 3 {
				p := gfx.Vec3{pos.x, y0 + (y1 - y0) * (f32(i) / 3.0), pos.z}
				d := p - closest_point_on_tri(p, tri.a, tri.b, tri.c)
				d2 := linalg.dot(d, d)
				if d2 < PLAYER_RADIUS * PLAYER_RADIUS {
					dist := linalg.sqrt(d2)
					pen := PLAYER_RADIUS - dist
					if pen > depth {
						depth = pen
						normal = d / dist if dist > 1e-5 else tri.n
						standable = normal.y >= 0.7 && tri.n.y >= 0.7
					}
				}
			}
		}
	}
	return
}

closest_point_on_tri :: proc(p, a, b, c: gfx.Vec3) -> gfx.Vec3 {
	ab, ac, ap := b - a, c - a, p - a
	d1, d2 := linalg.dot(ab, ap), linalg.dot(ac, ap)
	if d1 <= 0 && d2 <= 0 do return a

	bp := p - b
	d3, d4 := linalg.dot(ab, bp), linalg.dot(ac, bp)
	if d3 >= 0 && d4 <= d3 do return b

	vc := d1*d4 - d3*d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 do return a + ab*(d1/(d1 - d3))

	cp := p - c
	d5, d6 := linalg.dot(ab, cp), linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 do return c

	vb := d5*d2 - d1*d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 do return a + ac*(d2/(d2 - d6))

	va, e1, e2 := d3*d6 - d5*d4, d4 - d3, d5 - d6
	if va <= 0 && e1 >= 0 && e2 >= 0 do return b + (c - b)*(e1/(e1 + e2))

	inv := 1/(va + vb + vc)
	return a + ab*(vb*inv) + ac*(vc*inv)
}

map_load :: proc(path: string) {
	file := hxa.read_from_file(path, allocator = context.temp_allocator) or_else panic("Failed to load HxA file")

	textures := make([]gfx.Texture, len(file.nodes), context.temp_allocator)
	for node, i in file.nodes {
		size: []i64le
		bc7:  []byte
		for m in node.meta_data {
			if m.name == "size" do size, _ = m.value.([]i64le)
			if m.name == "bc7"  do bc7,  _ = m.value.([]byte)
		}

		if len(size) >= 2 && len(bc7) > 0 {
			textures[i] = gfx.create_texture_bc7(u32(size[0]), u32(size[1]), bc7, true)
		}
	}

	for node in file.nodes {
		g := node.content.(hxa.Node_Geometry) or_continue

		pos_f, normal_f, uv_f: []f32le
		refs: []i32le
		for l in g.vertex_stack do if l.name == hxa.CONVENTION_HARD_BASE_VERTEX_LAYER_NAME do pos_f, _ = l.data.([]f32le)
		for l in g.corner_stack {
			switch l.name {
			case hxa.CONVENTION_HARD_BASE_CORNER_LAYER_NAME: refs,  _ = l.data.([]i32le)
			case hxa.CONVENTION_SOFT_LAYER_NORMALS:          normal_f, _ = l.data.([]f32le)
			case hxa.CONVENTION_SOFT_LAYER_NAME_UV0:         uv_f,  _ = l.data.([]f32le)
			}
		}

		color := gfx.Vec4{1, 1, 1, 1}
		unlit := false
		texture: gfx.Texture
		for m in node.meta_data {
			switch m.name {
			case "pbr":
				if v, ok := m.value.([]f64le); ok && len(v) >= 4 {
					color = {f32(v[0]), f32(v[1]), f32(v[2]), f32(v[3])}
					unlit = len(v) >= 5 && v[4] < 0
				}
			case "albedo_node":
				if v, ok := m.value.([]hxa.Node_Index); ok && len(v) > 0 {
					texture = textures[v[0]]
				}
			}
		}

		verts   := make([]gfx.Vertex, len(refs), context.temp_allocator)
		indices := make([dynamic]u32, 0, len(refs), context.temp_allocator)
		poly := 0
		for r, ci in refs {
			vi := int(-r - 1 if r < 0 else r)
			verts[ci] = {
				pos    = {f32(pos_f[vi*3 + 0]), f32(pos_f[vi*3 + 1]), f32(pos_f[vi*3 + 2])},
				normal = {f32(normal_f[ci*3 + 0]), f32(normal_f[ci*3 + 1]), f32(normal_f[ci*3 + 2])},
				uv     = {f32(uv_f[ci*2 + 0]), f32(uv_f[ci*2 + 1])},
				color  = color,
			}
			if r < 0 {
				for k in poly + 1 ..< ci {
					append(&indices, u32(poly), u32(k), u32(k + 1))
				}
				poly = ci + 1
			}
		}

		mesh := gfx.create_mesh(verts, indices[:])
		mesh.unlit = unlit
		mesh.transparent = color.a < 0.99
		mesh.texture = texture

		append(&draws, mesh)

		for i := 0; i + 2 < len(indices); i += 3 {
			a, b, c := verts[indices[i]].pos, verts[indices[i + 1]].pos, verts[indices[i + 2]].pos
			cr := linalg.cross(b - a, c - a)
			cl := linalg.length(cr)
			if cl < 1e-4 do continue
			cmin := cell_coord(linalg.min(a, linalg.min(b, c)))
			cmax := cell_coord(linalg.max(a, linalg.max(b, c)))
			for cz in cmin.z ..= cmax.z do for cy in cmin.y ..= cmax.y do for cx in cmin.x ..= cmax.x {
				append(&grid[cell_hash({cx, cy, cz})], {a, b, c, cr / cl})
			}
		}
	}
}