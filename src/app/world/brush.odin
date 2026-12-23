package world

import "core:math"

import u "../../utils"

// TODO: brush malloc invalid next size crash

Brush_Sphere :: struct {
	center: u.Vec3i,
	radius: i32,
}
Brush_Box :: struct {
	min, max: u.Vec3i,
} // inclusive

sphere_bounds :: proc(s: Brush_Sphere) -> (lo, hi: u.Vec3i) {
	return s.center - s.radius, s.center + s.radius
}

sphere_row :: proc(s: Brush_Sphere, y, z: i32) -> (x0, x1: i32, ok: bool) {
	dy, dz := y - s.center.y, z - s.center.z
	rem := s.radius * s.radius - dy * dy - dz * dz
	if rem < 0 do return
	half := i32(math.sqrt(f64(rem)))
	return s.center.x - half, s.center.x + half, true
}

box_bounds :: proc(b: Brush_Box) -> (lo, hi: u.Vec3i) {
	return b.min, b.max
}

box_row :: proc(b: Brush_Box, y, z: i32) -> (x0, x1: i32, ok: bool) {
	return b.min.x, b.max.x, true
}

brush_bounds :: proc {
	sphere_bounds,
	box_bounds,
}
brush_row :: proc {
	sphere_row,
	box_row,
}

world_brush :: proc(w: ^World, shape: $S, solid: bool, type: Voxel_Type = .Grass) {
	lo, hi := brush_bounds(shape)
	clo, chi := world_to_chunk(lo), world_to_chunk(hi)

	for cz in clo.z ..= chi.z do for cy in clo.y ..= chi.y do for cx in clo.x ..= chi.x {
		cp := u.Vec3i{cx, cy, cz}
		base := chunk_to_world(cp)
		c: ^Chunk // fetched on the first row that hits this chunk
		any_changed := false
		faces: bit_set[u.Direction]

		for z in max(lo.z - base.z, 0) ..= min(hi.z - base.z, CHUNK_MASK) {
			for y in max(lo.y - base.y, 0) ..= min(hi.y - base.y, CHUNK_MASK) {
				wx0, wx1, ok := brush_row(shape, base.y + y, base.z + z)
				if !ok do continue

				x0 := max(wx0 - base.x, 0)
				x1 := min(wx1 - base.x, CHUNK_MASK)
				if x0 > x1 do continue

				if c == nil {
					c = world_get_or_create_chunk(w, cp) if solid else world_get_chunk_ptr(w, cp)
					if c == nil do continue
				}

				changed := chunk_edit_row(c, x0, x1, y, z, solid, type)
				if changed == 0 do continue
				any_changed = true

				if changed & 1 != 0 do faces += {.NegX}
				if changed >> CHUNK_MASK != 0 do faces += {.PosX}
				if y == 0 do faces += {.NegY}
				if y == CHUNK_MASK do faces += {.PosY}
				if z == 0 do faces += {.NegZ}
				if z == CHUNK_MASK do faces += {.PosZ}
			}
		}

		if any_changed do c.revision += 1
		for d in faces do mark_dirty(w, cp + u.Vec3i(u.direction_map[d]))
	}
}
