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
grid:  [16384][dynamic]Tri
draws: [dynamic]gfx.Mesh

player: struct {
	pos:       gfx.Vec3,
	vel:       gfx.Vec3,
	yaw:       f32,
	pitch:     f32,
	on_ground: bool,
}

main :: proc() {
	gfx.init("Surf")
	reset_player()
	load_map()

	for {
		gfx.poll()
		if gfx.key_is_pressed(.R) do reset_player()

		if gfx.key_is_pressed(.Esc) {
			gfx.set_mouse_locked(false)
		} else if !gfx.window.mouse_locked && gfx.key_is_pressed(.Mouse_Left) {
			gfx.set_mouse_locked(true)
		} else if gfx.window.mouse_locked {
			d := gfx.mouse_delta()
			player.yaw += d.x * MOUSE_SENS
			player.pitch = clamp(player.pitch - d.y * MOUSE_SENS, -1.55, 1.55)
		}

		@(static) accum: f32
		accum += gfx.frame_time()
		for accum >= FIXED_DT {
			step_player(FIXED_DT)
			accum -= FIXED_DT
		}

		cp  := math.cos(player.pitch)
		fwd := gfx.Vec3{cp * math.cos(player.yaw), math.sin(player.pitch), cp * math.sin(player.yaw)}
		eye := player.pos + {0, EYE_HEIGHT, 0}

		size := linalg.max(gfx.window.size, 1)
		view := linalg.matrix4_look_at_f32(eye, eye + fwd, {0, 1, 0})
		proj := linalg.matrix4_perspective_f32(linalg.to_radians(f32(74)), f32(size.x) / f32(size.y), 4.0, 100000.0)

		gfx.shadow_begin(eye)
		for m in draws do if !m.unlit && m.color.a >= 0.99 do gfx.draw_mesh(m)
		gfx.dx.constants.view_proj = proj * view
		gfx.gpu_begin()
		for m in draws do gfx.draw_mesh(m)
		speed_buf: [16]byte
		speed_str := strconv.write_int(speed_buf[:], max(0, i64(math.round(linalg.length(player.vel.xz)))), 10)
		draw_text(speed_str, f32(size.x) * 0.5, f32(size.y) - 80, 6, centered = true)

		gfx.gpu_end()
		free_all(context.temp_allocator)
	}
}

reset_player :: proc() {
	player = {pos = {0.0, 12802.0, -13920.0}, yaw = math.PI * 0.5}
}

step_player :: proc(dt: f32) {
	fmove := f32(int(gfx.key_is_down(.W)) - int(gfx.key_is_down(.S)))
	smove := f32(int(gfx.key_is_down(.D)) - int(gfx.key_is_down(.A)))
	fwd   := gfx.Vec3{math.cos(player.yaw), 0, math.sin(player.yaw)}
	right := gfx.Vec3{-fwd.z, 0, fwd.x}
	wish  := linalg.normalize0(fwd * fmove + right * smove)

	if player.on_ground && gfx.key_is_down(.Space) {
		player.vel.y = JUMP_VEL
		player.on_ground = false
	}

	if player.on_ground {
		if speed := linalg.length(player.vel); speed > 1e-4 {
			drop := max(speed, STOP_SPEED) * FRICTION * dt
			player.vel *= max(speed - drop, 0) / speed
		} else {
			player.vel = {}
		}
		accelerate(&player.vel, wish, MAX_SPEED, ACCEL, dt)
	} else {
		accelerate(&player.vel, wish, AIR_CAP, AIR_ACCEL, dt)
	}

	player.vel.y -= GRAVITY * dt
	if speed := linalg.length(player.vel); speed > 3500 {
		player.vel *= 3500 / speed
	}

	player.on_ground = false
	player.pos += player.vel * dt

	for _ in 0 ..< 4 {
		depth, n, standable := deepest_contact(player.pos)
		if depth <= 0.001 do break
		player.pos += n * depth
		if standable && player.vel.y <= 140 do player.on_ground = true
		if vn := linalg.dot(player.vel, n); vn < 0 do player.vel -= n * vn
	}
}

accelerate :: proc(vel: ^gfx.Vec3, wish: gfx.Vec3, cap, accel, dt: f32) {
	if wish == 0 do return
	if add := cap - linalg.dot(vel^, wish); add > 0 {
		vel^ += wish * min(accel * MAX_SPEED * dt, add)
	}
}

cell_coord :: proc(p: gfx.Vec3) -> [3]i32 {
	return cast([3]i32)(p / 512)
}

cell_hash :: proc(c: [3]i32) -> u32 {
	return (u32(c.x) * 73856093 ~ u32(c.y) * 19349663 ~ u32(c.z) * 83492791) & (16384 - 1)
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
					dist := math.sqrt(d2)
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

	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 do return a + ab * (d1 / (d1 - d3))

	cp := p - c
	d5, d6 := linalg.dot(ab, cp), linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 do return c

	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 do return a + ac * (d2 / (d2 - d6))

	va := d3 * d6 - d5 * d4
	if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
		return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
	}

	denom := 1.0 / (va + vb + vc)
	return a + ab * (vb * denom) + ac * (vc * denom)
}

load_map :: proc() {
	// file := hxa.read(#load("surf_utopia.hxa"), allocator = context.temp_allocator) or_else panic("Failed to load HxA file")
	file := hxa.read_from_file("surf_utopia.hxa", allocator = context.temp_allocator) or_else panic("Failed to load HxA file")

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

		verts   := make([]gfx.Vertex, len(refs), context.temp_allocator)
		indices := make([dynamic]u32, 0, len(refs), context.temp_allocator)
		poly := 0
		for r, ci in refs {
			vi := int(-r - 1 if r < 0 else r)
			verts[ci] = {
				pos    = {f32(pos_f[vi*3 + 0]), f32(pos_f[vi*3 + 1]), f32(pos_f[vi*3 + 2])},
				normal = {f32(normal_f[ci*3 + 0]), f32(normal_f[ci*3 + 1]), f32(normal_f[ci*3 + 2])},
				uv     = {f32(uv_f[ci*2 + 0]), f32(uv_f[ci*2 + 1])},
			}
			if r < 0 {
				for k in poly + 1 ..< ci {
					append(&indices, u32(poly), u32(k), u32(k + 1))
				}
				poly = ci + 1
			}
		}

		mesh := gfx.create_mesh(verts, indices[:])
		for m in node.meta_data {
			switch m.name {
			case "pbr":
				if v, ok := m.value.([]f64le); ok && len(v) >= 4 {
					mesh.color = {f32(v[0]), f32(v[1]), f32(v[2]), f32(v[3])}
					mesh.unlit = len(v) >= 5 && v[4] < 0
				}
			case "albedo_node":
				if v, ok := m.value.([]hxa.Node_Index); ok && len(v) > 0 {
					mesh.texture = textures[v[0]]
				}
			}
		}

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

draw_text :: proc(text: string, x, y, size: f32, color := gfx.Vec4{1, 1, 1, 1}, centered := false) {
	verts   := make([dynamic]gfx.Vertex, 0, len(text) * 80, context.temp_allocator)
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
					append(&verts, {pos = {x0, y0, 0}}, {pos = {x0, y0 + size, 0}}, {pos = {x0 + size, y0 + size, 0}}, {pos = {x0 + size, y0, 0}})
					append(&indices, b, b + 1, b + 2, b, b + 2, b + 3)
				}
			}
		}
		cx += 6 * size
	}

	win := linalg.max(gfx.window.size, 1)
	gfx.dx.constants.view_proj = linalg.matrix_ortho3d_f32(0, f32(win.x), f32(win.y), 0, -1, 1)
	gfx.draw_immediate(verts[:], indices[:], color = color, unlit = true)
}