package meshing

import u "../../utils"

// TODO: more efficent quad rendering

Packed_Quad :: struct #align (16) {
	pos_face:    u32,
	dimensions:  u32,
	palette_idx: u32,
	extra:       u32,
}
#assert(size_of(Packed_Quad) == 16)
#assert(offset_of(Packed_Quad, pos_face) == 0)
#assert(offset_of(Packed_Quad, dimensions) == 4)
#assert(offset_of(Packed_Quad, palette_idx) == 8)
#assert(offset_of(Packed_Quad, extra) == 12)

packed_quad_make :: #force_inline proc(
	pos: u.Vec3i,
	face: u.Direction,
	size: u.Vec2u,
	palette_idx: u32,
) -> (
	pq: Packed_Quad,
) {
	pq.pos_face =
		(u32(pos.x) & 63) |
		((u32(pos.y) & 63) << 6) |
		((u32(pos.z) & 63) << 12) |
		(u32(face) << 18)

	pq.dimensions = ((size.x - 1) & 63) | (((size.y - 1) & 63) << 6)
	pq.palette_idx = palette_idx
	pq.extra = 0
	return
}

Mesh_Data :: struct {
	quads: [dynamic]Packed_Quad,
}

mesh_data_new :: proc() -> (m: Mesh_Data) {
	m.quads = make([dynamic]Packed_Quad)
	return
}

mesh_data_destroy :: proc(m: Mesh_Data) {
	delete(m.quads)
}
