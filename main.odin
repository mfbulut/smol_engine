package main

import "core:math"
import "core:math/linalg"
import "core:image/bng"
import "core:encoding/hxa"
import "core:strconv"
import "gfx"

PLAYER_RADIUS :: f32(16.0)
PLAYER_HEIGHT :: f32(72.0)
EYE_HEIGHT    :: f32(64.0)

MAX_SPEED     :: f32(250.0)
AIR_WISH_CAP  :: f32(30.0)
STOP_SPEED    :: f32(80.0)
GRAVITY       :: f32(800.0)
JUMP_VEL      :: f32(301.993)
MAX_VEL       :: f32(3500.0)
BOOST_SPEED   :: f32(500.0)

ACCEL         :: f32(5.5)
AIR_ACCEL     :: f32(150.0)
FRICTION      :: f32(5.2)
STANDABLE_Y   :: f32(0.7)

FIXED_DT      :: f32(1.0 / 128.0)
MOUSE_SENS    :: f32(0.0022)
CELL_SIZE     :: f32(192.0)
GRID_BUCKETS  :: 8192
SPAWN_POS     :: gfx.Vec3{-3192.0, 370.0, 191.0}

HOOK_MAX_DIST   :: f32(4500.0)
HOOK_PULL_ACCEL :: f32(2200.0)
HOOK_SPRING     :: f32(8.0)
HOOK_LATCH_POP  :: f32(140.0)

Draw_Mesh :: struct {
	mesh:     gfx.Mesh,
	material: gfx.Material,
}

Tri :: struct {
	a, b, c, n: gfx.Vec3,
}

Cell_Key :: [3]i32

World :: struct {
	draws:       [dynamic]Draw_Mesh,
	tris:        [dynamic]Tri,
	grid:        [][dynamic]u32,
	visit_stamp: []u32,
	visit_id:    u32,
}

Player :: struct {
	pos:       gfx.Vec3,
	vel:       gfx.Vec3,
	ground_n:  gfx.Vec3,
	yaw:       f32,
	pitch:     f32,
	on_ground: bool,
}

Hook :: struct {
	is_active: bool,
	pos:       gfx.Vec3,
	timer:     f32,
}

Hook_Sounds :: struct {
	latch, release: [][2]f32,
}

player: Player
hook:   Hook

main :: proc() {
	gfx.init("Surf")
	world  := load_hxa("surf_ski.hxa")
	sounds := init_hook_sounds()

	reset_player()
	accum: f32 = 0

	for {
		gfx.poll()

		if gfx.key_is_pressed(.R) {
			reset_player()
		}

		if gfx.key_is_pressed(.Esc) {
			gfx.set_mouse_locked(false)
		} else if !gfx.window.mouse_locked && gfx.key_is_pressed(.Mouse_Left) {
			gfx.set_mouse_locked(true)
		} else if gfx.window.mouse_locked {
			d := gfx.mouse_delta()
			player.yaw += d.x * MOUSE_SENS
			player.pitch = clamp(player.pitch - d.y * MOUSE_SENS, -1.55, 1.55)
			if gfx.key_is_pressed(.Mouse_Left) {
				fire_hook(&world, &sounds)
			}
			if gfx.key_is_pressed(.Mouse_Right) {
				fwd := player_forward()
				player.vel += fwd * BOOST_SPEED
				if player.vel.y > 100.0 || fwd.y > 0.1 do player.on_ground = false
				if spd := linalg.length(player.vel); spd > MAX_VEL {
					player.vel *= MAX_VEL / spd
				}
			}
		}

		accum += gfx.frame_time()
		for accum >= FIXED_DT {
			step_hook(FIXED_DT, &sounds)
			step_player(&world, FIXED_DT)
			accum -= FIXED_DT
		}

		fwd := player_forward()
		eye := player.pos + {0, EYE_HEIGHT, 0}

		w := max(1, gfx.window.size.x)
		h := max(1, gfx.window.size.y)
		proj := linalg.matrix4_perspective_f32(linalg.to_radians(f32(74)), f32(w) / f32(h), 4.0, 60000.0)
		view := linalg.matrix4_look_at_f32(eye, eye + fwd, {0, 1, 0})

		gfx.shadow_begin(eye)
		for d in world.draws do if !d.material.unlit do gfx.draw_mesh(d.mesh, d.material)

		gfx.dx.constants.view_proj = proj * view
		gfx.gpu_begin()
		for d in world.draws do gfx.draw_mesh(d.mesh, d.material)
		draw_hook(eye, fwd)
		can_hook, _, _ := raycast_world(&world, eye, fwd, HOOK_MAX_DIST)
		draw_speed(w, h)
		draw_crosshair(can_hook, w, h)
		gfx.gpu_end()
		free_all(context.temp_allocator)
	}
}

player_forward :: proc() -> gfx.Vec3 {
	cp := math.cos(player.pitch)
	return {cp * math.cos(player.yaw), math.sin(player.pitch), cp * math.sin(player.yaw)}
}

reset_player :: proc() {
	player = Player{pos = SPAWN_POS, ground_n = {0, 1, 0}, pitch = -0.15}
	hook.is_active = false
}

step_player :: proc(w: ^World, dt: f32) {
	probe_dist := f32(1.5) if player.on_ground else f32(0.15)
	max_up_vel := f32(200.0) if player.on_ground else f32(0.05)
	player.ground_n = {0, 1, 0}
	if player.vel.y <= max_up_vel {
		hit, n, _, _ := deepest_overlap(w, player.pos - {0, probe_dist, 0}, PLAYER_HEIGHT, PLAYER_RADIUS, true)
		player.on_ground = hit
		if hit do player.ground_n = n
	} else {
		player.on_ground = false
	}

	fmove := f32(int(gfx.key_is_down(.W)) - int(gfx.key_is_down(.S)))
	smove := f32(int(gfx.key_is_down(.D)) - int(gfx.key_is_down(.A)))
	fwd_xz   := gfx.Vec3{math.cos(player.yaw), 0, math.sin(player.yaw)}
	right_xz := gfx.Vec3{-fwd_xz.z, 0, fwd_xz.x}

	wish_dir := fwd_xz * fmove + right_xz * smove
	wish_len := linalg.length(wish_dir)
	if wish_len > 1e-5 do wish_dir /= wish_len
	wish_speed := MAX_SPEED if wish_len > 0 else 0

	if player.on_ground && gfx.key_is_down(.Space) {
		player.vel.y = JUMP_VEL
		player.on_ground = false
	}

	if player.on_ground {
		player.vel -= player.ground_n * linalg.dot(player.vel, player.ground_n)
		wish_dir -= player.ground_n * linalg.dot(wish_dir, player.ground_n)
		if wl := linalg.length(wish_dir); wl > 1e-5 do wish_dir /= wl
		apply_friction(&player.vel, dt)
		accelerate(&player.vel, wish_dir, wish_speed, wish_speed, ACCEL, dt)
	} else {
		player.vel.y -= 0.5 * GRAVITY * dt
		accelerate(&player.vel, wish_dir, wish_speed, AIR_WISH_CAP, AIR_ACCEL, dt)
	}

	move_and_slide(w, dt)

	if !player.on_ground {
		player.vel.y -= 0.5 * GRAVITY * dt
	}

	if spd := linalg.length(player.vel); spd > MAX_VEL {
		player.vel *= MAX_VEL / spd
	}
}

apply_friction :: proc(vel: ^gfx.Vec3, dt: f32) {
	spd := linalg.length(vel^)
	if spd < 1e-5 {
		vel^ = {}
		return
	}
	drop := max(spd, STOP_SPEED) * FRICTION * dt
	vel^ *= max(spd - drop, 0) / spd
}

accelerate :: proc(vel: ^gfx.Vec3, wish_dir: gfx.Vec3, wish_speed, cap, accel, dt: f32) {
	add := min(wish_speed, cap) - linalg.dot(vel^, wish_dir)
	if add <= 0 do return
	vel^ += wish_dir * min(accel * wish_speed * dt, add)
}

move_and_slide :: proc(w: ^World, dt: f32) {
	disp := linalg.length(player.vel) * dt
	substeps := max(1, int(math.ceil(disp / (PLAYER_RADIUS * 0.4))))
	sub_dt := dt / f32(substeps)

	for _ in 0 ..< substeps {
		player.pos += player.vel * sub_dt
		if resolve_overlaps(w, &player.pos, PLAYER_HEIGHT, PLAYER_RADIUS, &player.vel) {
			player.on_ground = true
		}
	}
}

resolve_overlaps :: proc(w: ^World, pos: ^gfx.Vec3, height, radius: f32, vel: ^gfx.Vec3) -> (grounded: bool) {
	for _ in 0 ..< 6 {
		hit, n, depth, standable := deepest_overlap(w, pos^, height, radius)
		if !hit || depth <= 0.002 do break
		pos^ += n * depth
		if standable do grounded = true
		if vn := linalg.dot(vel^, n); vn < 0 {
			vel^ -= n * vn
		}
	}
	return
}

deepest_overlap :: proc(w: ^World, feet: gfx.Vec3, height, radius: f32, standable_only := false) -> (hit: bool, best_n: gfx.Vec3, best_depth: f32, best_standable: bool) {
	pad :: f32(2.5)
	cmin := cell_coord({feet.x - radius - pad, feet.y - pad,          feet.z - radius - pad})
	cmax := cell_coord({feet.x + radius + pad, feet.y + height + pad, feet.z + radius + pad})
	w.visit_id += 1
	vid := w.visit_id

	for cz := cmin.z; cz <= cmax.z; cz += 1 {
		for cy := cmin.y; cy <= cmax.y; cy += 1 {
			for cx := cmin.x; cx <= cmax.x; cx += 1 {
				for ti in w.grid[cell_hash(cx, cy, cz)] {
					if w.visit_stamp[ti] == vid do continue
					w.visit_stamp[ti] = vid
					tri := w.tris[ti]
					if standable_only && tri.n.y < STANDABLE_Y do continue
					ok_hit, n, depth := capsule_tri_contact(feet, height, radius, tri)
					if !ok_hit do continue
					standable := n.y >= STANDABLE_Y && tri.n.y >= STANDABLE_Y
					if standable_only && !standable do continue
					if depth > best_depth {
						hit = true
						best_n = n
						best_depth = depth
						best_standable = standable
					}
				}
			}
		}
	}
	return
}

capsule_tri_contact :: proc(feet: gfx.Vec3, height, radius: f32, t: Tri) -> (hit: bool, normal: gfx.Vec3, depth: f32) {
	y0 := feet.y + radius
	y1 := max(y0, feet.y + height - radius)

	ys: [7]f32 = {y0, y1, 0.5 * (y0 + y1), y0, y0, y0, y0}
	ny := 3
	if abs(t.n.y) > 1e-4 {
		yp := (linalg.dot(t.n, t.a) - t.n.x * feet.x - t.n.z * feet.z) / t.n.y
		ys[ny] = clamp(yp, y0, y1)
		ny += 1
	}
	edges := [3][2]gfx.Vec3{{t.a, t.b}, {t.b, t.c}, {t.c, t.a}}
	for e in edges {
		dx := e[1].x - e[0].x
		dz := e[1].z - e[0].z
		denom := dx * dx + dz * dz
		s := clamp(((feet.x - e[0].x) * dx + (feet.z - e[0].z) * dz) / denom, 0.0, 1.0) if denom > 1e-12 else 0.0
		ys[ny] = clamp(e[0].y + s * (e[1].y - e[0].y), y0, y1)
		ny += 1
	}

	best_d2 := radius * radius
	best_diff: gfx.Vec3
	for i in 0 ..< ny {
		s_pt := gfx.Vec3{feet.x, ys[i], feet.z}
		q := closest_point_on_tri(s_pt, t.a, t.b, t.c)
		diff := s_pt - q
		d2 := linalg.dot(diff, diff)
		if d2 < best_d2 {
			best_d2 = d2
			best_diff = diff
			hit = true
		}
	}
	if !hit do return

	dist := math.sqrt(best_d2)
	normal = best_diff / dist if dist > 1e-6 else t.n
	depth = radius - dist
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

cell_coord :: proc(p: gfx.Vec3) -> Cell_Key {
	return {i32(math.floor(p.x / CELL_SIZE)), i32(math.floor(p.y / CELL_SIZE)), i32(math.floor(p.z / CELL_SIZE))}
}

cell_hash :: proc(cx, cy, cz: i32) -> u32 {
	return ((u32(cx) * 73856093) ~ (u32(cy) * 19349663) ~ (u32(cz) * 83492791)) & (GRID_BUCKETS - 1)
}

find_layer :: proc(stack: hxa.Layer_Stack, name: string) -> (hxa.Layer, bool) {
	for l in stack {
		if l.name == name do return l, true
	}
	return {}, false
}

load_hxa :: proc(path: string) -> (w: World) {
	file := hxa.read_from_file(path) or_else panic("Failed to load HxA file")
	w.grid = make([][dynamic]u32, GRID_BUCKETS)

	node_textures := make([]gfx.Texture, len(file.nodes), context.temp_allocator)

	for node in file.nodes {
		g, is_geom := node.content.(hxa.Node_Geometry)
		if !is_geom do continue

		pos_layer, has_pos := find_layer(g.vertex_stack, hxa.CONVENTION_HARD_BASE_VERTEX_LAYER_NAME)
		ref_layer, has_ref := find_layer(g.corner_stack, hxa.CONVENTION_HARD_BASE_CORNER_LAYER_NAME)
		if !has_pos || !has_ref do continue

		pos_f, _ := pos_layer.data.([]f32le)
		refs,  _ := ref_layer.data.([]i32le)

		nrm_f: []f32le
		if nl, ok := find_layer(g.corner_stack, hxa.CONVENTION_SOFT_LAYER_NORMALS); ok {
			nrm_f, _ = nl.data.([]f32le)
		}
		uv_f: []f32le
		if ul, ok := find_layer(g.corner_stack, hxa.CONVENTION_SOFT_LAYER_NAME_UV0); ok {
			uv_f, _ = ul.data.([]f32le)
		}

		verts   := make([]gfx.Vertex, len(refs), context.temp_allocator)
		indices := make([dynamic]u32, 0, len(refs), context.temp_allocator)

		poly_start := 0
		for ci in 0 ..< len(refs) {
			r := refs[ci]
			vi := int(-r - 1) if r < 0 else int(r)
			verts[ci] = gfx.Vertex{
				pos    = {f32(pos_f[vi*3 + 0]), f32(pos_f[vi*3 + 1]), f32(pos_f[vi*3 + 2])},
				normal = {f32(nrm_f[ci*3 + 0]), f32(nrm_f[ci*3 + 1]), f32(nrm_f[ci*3 + 2])} if len(nrm_f) > 0 else {0, 1, 0},
				uv     = {f32(uv_f[ci*2 + 0]),  f32(uv_f[ci*2 + 1])} if len(uv_f) > 0 else {},
			}
			if r < 0 {
				for k := poly_start + 1; k < ci; k += 1 {
					append(&indices, u32(poly_start), u32(k), u32(k + 1))
				}
				poly_start = ci + 1
			}
		}

		mat := gfx.Material{color = {1, 1, 1, 1}}
		for m in node.meta_data {
			switch m.name {
			case "pbr":
				if vals, ok := m.value.([]f64le); ok && len(vals) >= 4 {
					mat.color = {f32(vals[0]), f32(vals[1]), f32(vals[2]), f32(vals[3])}
					if len(vals) >= 5 && vals[4] < 0 {
						mat.unlit = true
					}
				}
			case "albedo_node":
				if idxs, ok := m.value.([]hxa.Node_Index); ok && len(idxs) > 0 {
					ni := int(idxs[0])
					if node_textures[ni].view == nil {
						for bm in file.nodes[ni].meta_data {
							if bm.name == "bng" {
								if bytes, bok := bm.value.([]byte); bok {
									if bimg, berr := bng.load_from_bytes(bytes); berr == nil {
										node_textures[ni] = gfx.create_texture(u32(bimg.width), u32(bimg.height), bimg.pixels[:], true)
										bng.destroy(bimg)
									}
								}
							}
						}
					}
					mat.texture = node_textures[ni]
				}
			}
		}

		append(&w.draws, Draw_Mesh{
			mesh     = gfx.create_mesh(verts, indices[:]),
			material = mat,
		})

		for i := 0; i + 2 < len(indices); i += 3 {
			a := verts[indices[i + 0]].pos
			b := verts[indices[i + 1]].pos
			c := verts[indices[i + 2]].pos
			cr := linalg.cross(b - a, c - a)
			clen := linalg.length(cr)
			if clen < 1e-4 do continue
			ti := u32(len(w.tris))
			append(&w.tris, Tri{a, b, c, cr / clen})

			cmin := cell_coord(linalg.min(a, linalg.min(b, c)))
			cmax := cell_coord(linalg.max(a, linalg.max(b, c)))
			for cz in cmin.z ..= cmax.z {
				for cy in cmin.y ..= cmax.y {
					for cx in cmin.x ..= cmax.x {
						b := &w.grid[cell_hash(cx, cy, cz)]
						if len(b^) == 0 || b^[len(b^) - 1] != ti {
							append(b, ti)
						}
					}
				}
			}
		}
	}

	w.visit_stamp = make([]u32, len(w.tris))
	return
}

FONT_WIDTH  :: 5
FONT_HEIGHT :: 7

FONT_DIGITS := [10][FONT_HEIGHT]u8{
	{0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110}, // 0
	{0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110}, // 1
	{0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111}, // 2
	{0b01110, 0b10001, 0b00001, 0b00110, 0b00001, 0b10001, 0b01110}, // 3
	{0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010}, // 4
	{0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110}, // 5
	{0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110}, // 6
	{0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000}, // 7
	{0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110}, // 8
	{0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100}, // 9
}

draw_text :: proc(text: string, x, y, scale: f32, color := gfx.Vec4{1, 1, 1, 1}, z: f32 = 0) {
	verts   := make([dynamic]gfx.Vertex, 0, len(text) * 32, context.temp_allocator)
	indices := make([dynamic]u32, 0, len(text) * 48, context.temp_allocator)

	cx := x
	for ch in text {
		if ch >= '0' && ch <= '9' {
			glyph := FONT_DIGITS[ch - '0']
			for row in 0 ..< FONT_HEIGHT {
				bits := glyph[row]
				if bits == 0 do continue
				y0 := y + f32(row) * scale
				y1 := y0 + scale

				for col := 0; col < FONT_WIDTH; {
					if (bits & (1 << u32(FONT_WIDTH - 1 - col))) == 0 {
						col += 1
						continue
					}
					start_col := col
					for col < FONT_WIDTH && (bits & (1 << u32(FONT_WIDTH - 1 - col))) != 0 {
						col += 1
					}
					x0 := cx + f32(start_col) * scale
					x1 := cx + f32(col) * scale
					base := u32(len(verts))
					append(&verts,
						gfx.Vertex{pos = {x0, y0, z}},
						gfx.Vertex{pos = {x0, y1, z}},
						gfx.Vertex{pos = {x1, y1, z}},
						gfx.Vertex{pos = {x1, y0, z}},
					)
					append(&indices, base + 0, base + 1, base + 2, base + 0, base + 2, base + 3)
				}
			}
		}
		cx += f32(FONT_WIDTH + 1) * scale
	}

	w := f32(max(1, gfx.window.size.x))
	h := f32(max(1, gfx.window.size.y))
	gfx.dx.constants.view_proj = linalg.matrix_ortho3d_f32(0, w, h, 0, -1, 1)
	gfx.draw_immediate(verts[:], indices[:], {color = color, unlit = true})
}

draw_speed :: proc(w, h: i32) {
	speed := i64(math.round(linalg.length(gfx.Vec2{player.vel.x, player.vel.z})))
	buf: [32]byte
	text := strconv.write_int(buf[:], speed, 10)
	text_w := f32(len(text) * FONT_WIDTH) * 6
	x := (f32(w) - text_w) * 0.5
	y := f32(h) - 80

	draw_text(text, x, y, 6)
}

ortho_basis :: proc(axis: gfx.Vec3) -> (u, v: gfx.Vec3) {
	ref := gfx.Vec3{0, 1, 0} if abs(axis.y) < 0.99 else gfx.Vec3{1, 0, 0}
	u = linalg.normalize(linalg.cross(ref, axis))
	v = linalg.cross(axis, u)
	return
}

hook_hand_pos :: proc(eye, fwd: gfx.Vec3) -> gfx.Vec3 {
	u, v := ortho_basis(fwd)
	return eye - u * 9.5 - v * 8.5 + fwd * 18.0
}

ray_tri :: proc(origin, dir: gfx.Vec3, t: Tri) -> (hit: bool, dist: f32) {
	e1, e2 := t.b - t.a, t.c - t.a
	pvec := linalg.cross(dir, e2)
	det := linalg.dot(e1, pvec)
	if abs(det) < 1e-6 do return
	inv_det := 1.0 / det
	tvec := origin - t.a
	u := linalg.dot(tvec, pvec) * inv_det
	if u < 0 || u > 1 do return
	qvec := linalg.cross(tvec, e1)
	v := linalg.dot(dir, qvec) * inv_det
	if v < 0 || u + v > 1 do return
	dist = linalg.dot(e2, qvec) * inv_det
	hit = dist > 1.0
	return
}

raycast_world :: proc(w: ^World, origin, dir: gfx.Vec3, max_dist: f32) -> (hit: bool, pos: gfx.Vec3, best_dist: f32) {
	best_dist = max_dist
	w.visit_id += 1
	vid := w.visit_id

	c := cell_coord(origin)
	step: [3]i32
	t_max, t_delta: [3]f32
	for i in 0 ..< 3 {
		if abs(dir[i]) > 1e-7 {
			step[i] = 1 if dir[i] > 0 else -1
			boundary := f32(c[i] + (1 if dir[i] > 0 else 0)) * CELL_SIZE
			t_max[i]   = (boundary - origin[i]) / dir[i]
			t_delta[i] = CELL_SIZE / abs(dir[i])
		} else {
			t_max[i], t_delta[i] = 1e30, 1e30
		}
	}

	t_cur := f32(0)
	for _ in 0 ..< 256 {
		if t_cur > best_dist do break
		for ti in w.grid[cell_hash(c.x, c.y, c.z)] {
			if w.visit_stamp[ti] == vid do continue
			w.visit_stamp[ti] = vid
			tri := w.tris[ti]
			ok, d := ray_tri(origin, dir, tri)
			if ok && d < best_dist {
				hit = true
				best_dist = d
			}
		}
		axis := 0
		if t_max.y < t_max.x do axis = 1
		if t_max.z < t_max[axis] do axis = 2
		t_cur = t_max[axis]
		c[axis] += step[axis]
		t_max[axis] += t_delta[axis]
	}
	if hit do pos = origin + dir * best_dist
	return
}

fire_hook :: proc(w: ^World, s: ^Hook_Sounds) {
	eye := player.pos + {0, EYE_HEIGHT, 0}
	fwd := player_forward()
	hit, pos, _ := raycast_world(w, eye, fwd, HOOK_MAX_DIST)
	if !hit do return

	hook.is_active = true
	hook.pos       = pos
	hook.timer     = 0
	gfx.audio_play(s.latch, 0.55)

	center := player.pos + {0, EYE_HEIGHT * 0.6, 0}
	if d := linalg.length(hook.pos - center); d > 1.0 {
		dir := (hook.pos - center) / d
		player.vel += dir * HOOK_LATCH_POP
		if dir.y > 0.05 || player.vel.y > 50.0 do player.on_ground = false
	}
}

step_hook :: proc(dt: f32, s: ^Hook_Sounds) {
	if !hook.is_active do return
	if !(gfx.window.mouse_locked && gfx.key_is_down(.Mouse_Left)) {
		hook.is_active = false
		gfx.audio_play(s.release, 0.4)
		return
	}

	hook.timer += dt
	center := player.pos + {0, EYE_HEIGHT * 0.6, 0}
	delta := hook.pos - center
	dist := linalg.length(delta)
	if dist > 1.0 {
		dir := delta / dist
		pull_scale := min(f32(1.0), dist / 120.0)
		player.vel += dir * (HOOK_PULL_ACCEL * pull_scale * dt)
		if vn := linalg.dot(player.vel, dir); vn < 0 {
			player.vel -= dir * (vn * min(f32(1.0), HOOK_SPRING * dt))
		}
		if dir.y > 0.05 || player.vel.y > 50.0 do player.on_ground = false
	}
}

push_tube :: proc(verts: ^[dynamic]gfx.Vertex, indices: ^[dynamic]u32, pts: []gfx.Vec3, radii: []f32, sides := 10) {
	if len(pts) < 2 do return
	base := u32(len(verts^))
	u, v, tang0, tangN: gfx.Vec3

	for i in 0 ..< len(pts) {
		tang := pts[min(i + 1, len(pts) - 1)] - pts[max(i - 1, 0)]
		if linalg.length(tang) < 1e-5 do tang = {0, 1, 0}
		tang = linalg.normalize(tang)
		if i == 0 {
			tang0 = tang
			u, v = ortho_basis(tang)
		} else {
			u -= tang * linalg.dot(u, tang)
			if linalg.length(u) < 1e-4 do u, v = ortho_basis(tang)
			else {
				u = linalg.normalize(u)
				v = linalg.cross(tang, u)
			}
		}
		if i == len(pts) - 1 do tangN = tang

		r := radii[i]
		for k in 0 ..< sides {
			ang := f32(k) * (math.TAU / f32(sides))
			nrm := u * math.cos(ang) + v * math.sin(ang)
			append(verts, gfx.Vertex{pos = pts[i] + nrm * r, normal = nrm})
		}
	}
	for i in 0 ..< len(pts) - 1 {
		r0 := base + u32(i * sides)
		r1 := r0 + u32(sides)
		for k in 0 ..< sides {
			kn := (k + 1) % sides
			a0, a1 := r0 + u32(k), r0 + u32(kn)
			b0, b1 := r1 + u32(k), r1 + u32(kn)
			append(indices, a0, a1, b1, a0, b1, b0)
		}
	}

	cap_end :: proc(vs: ^[dynamic]gfx.Vertex, is: ^[dynamic]u32, src_ring: u32, center, nrm: gfx.Vec3, sides: int, flip: bool) {
		ci := u32(len(vs^))
		append(vs, gfx.Vertex{pos = center, normal = nrm})
		rb := u32(len(vs^))
		for k in 0 ..< sides {
			append(vs, gfx.Vertex{pos = vs[src_ring + u32(k)].pos, normal = nrm})
		}
		for k in 0 ..< sides {
			kn := (k + 1) % sides
			if flip do append(is, ci, rb + u32(kn), rb + u32(k))
			else    do append(is, ci, rb + u32(k), rb + u32(kn))
		}
	}
	if radii[0] > 1e-4             do cap_end(verts, indices, base, pts[0], -tang0, sides, true)
	if radii[len(pts) - 1] > 1e-4  do cap_end(verts, indices, base + u32((len(pts) - 1) * sides), pts[len(pts) - 1], tangN, sides, false)
}

draw_hook :: proc(eye, fwd: gfx.Vec3) {
	if !hook.is_active do return

	p0 := hook_hand_pos(eye, fwd)
	p1 := hook.pos

	SEGS :: 28
	pts:   [SEGS + 1]gfx.Vec3
	radii: [SEGS + 1]f32
	delta := p1 - p0
	dist := linalg.length(delta)
	if dist < 1e-3 do return
	dir := delta / dist
	u, v := ortho_basis(dir)

	for i in 0 ..= SEGS {
		t := f32(i) / SEGS
		wave := f32(0)
		if hook.timer < 0.35 {
			env := math.sin(t * math.PI) * min(f32(1.0), t * 5.0)
			wave = math.sin(t * math.TAU) * math.sin(hook.timer * 55.0) * math.exp(-hook.timer * 11.0) * 3.8 * env
		}
		pts[i] = p0 + delta * t + u * wave + v * (wave * 0.35)
		radii[i] = 0.55 + 0.25 * (1.0 - t)
	}

	verts   := make([dynamic]gfx.Vertex, 0, 512, context.temp_allocator)
	indices := make([dynamic]u32, 0, 2048, context.temp_allocator)
	push_tube(&verts, &indices, pts[:], radii[:], 10)
	gfx.draw_immediate(verts[:], indices[:], {color = {0.72, 0.78, 0.85, 1}, unlit = false})
}

draw_crosshair :: proc(can_hook: bool, w, h_px: i32) {
	cx, cy := f32(w) * 0.5, f32(h_px) * 0.5
	gap := f32(7)
	col := gfx.Vec4{0.85, 0.9, 0.95, 1}
	if hook.is_active {
		gap, col = 3, {0.15, 0.95, 0.85, 1}
	} else if can_hook {
		gap, col = 4, {0.15, 0.95, 0.85, 1}
	}

	verts   := make([dynamic]gfx.Vertex, 0, 20, context.temp_allocator)
	indices := make([dynamic]u32, 0, 30, context.temp_allocator)
	push_rect :: proc(vs: ^[dynamic]gfx.Vertex, is: ^[dynamic]u32, x0, y0, x1, y1: f32) {
		b := u32(len(vs^))
		append(vs, gfx.Vertex{pos={x0,y0,0}}, gfx.Vertex{pos={x0,y1,0}}, gfx.Vertex{pos={x1,y1,0}}, gfx.Vertex{pos={x1,y0,0}})
		append(is, b, b+1, b+2, b, b+2, b+3)
	}
	t, l := f32(1.2), f32(5.5)
	push_rect(&verts, &indices, cx - 1.2, cy - 1.2, cx + 1.2, cy + 1.2)
	push_rect(&verts, &indices, cx - gap - l, cy - t, cx - gap, cy + t)
	push_rect(&verts, &indices, cx + gap, cy - t, cx + gap + l, cy + t)
	push_rect(&verts, &indices, cx - t, cy - gap - l, cx + t, cy - gap)
	push_rect(&verts, &indices, cx - t, cy + gap, cx + t, cy + gap + l)

	gfx.dx.constants.view_proj = linalg.matrix_ortho3d_f32(0, f32(w), f32(h_px), 0, -1, 1)
	gfx.draw_immediate(verts[:], indices[:], {color = col, unlit = true})
}

init_hook_sounds :: proc() -> (s: Hook_Sounds) {
	SR :: gfx.SAMPLE_RATE
	seed: u32 = 0x9E3779B9
	next_noise :: proc(st: ^u32) -> f32 {
		st^ ~= st^ << 13; st^ ~= st^ >> 17; st^ ~= st^ << 5
		return f32(st^ & 0xFFFF) / 32768.0 - 1.0
	}

	synth :: proc(dur: f32, seed: ^u32, f: proc(t, n: f32) -> [2]f32) -> [][2]f32 {
		buf := make([][2]f32, int(dur * SR))
		for i in 0 ..< len(buf) {
			t := f32(i) / SR
			env := min(f32(1.0), t / 0.002)
			buf[i] = f(t, next_noise(seed)) * env
		}
		return buf
	}

	s.latch = synth(0.22, &seed, proc(t, n: f32) -> [2]f32 {
		thud  := math.sin(math.TAU * (52.0 + 145.0 * math.exp(-t * 45.0)) * t) * math.exp(-t * 28.0)
		clank_l := (math.sin(math.TAU * 1190.0 * t) + 0.6 * math.sin(math.TAU * 1810.0 * t) + 0.35 * math.sin(math.TAU * 2680.0 * t)) * math.exp(-t * 24.0)
		clank_r := (math.sin(math.TAU * 1176.0 * t) + 0.6 * math.sin(math.TAU * 1828.0 * t) + 0.35 * math.sin(math.TAU * 2655.0 * t)) * math.exp(-t * 24.0)
		snap  := n * math.exp(-t * 120.0) * 0.45
		return {(thud * 0.7 + clank_l * 0.25 + snap) * 0.5, (thud * 0.7 + clank_r * 0.25 + snap) * 0.5}
	})

	s.release = synth(0.07, &seed, proc(t, n: f32) -> [2]f32 {
		tick := math.sin(math.TAU * (420.0 + t * 4800.0) * t) * math.exp(-t * 65.0)
		v := (tick * 0.55 + n * math.exp(-t * 160.0) * 0.25) * 0.38
		return {v, v}
	})
	return
}