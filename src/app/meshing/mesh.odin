package meshing

import u "../../utils"

// TODO: more efficent quad rendering
/*
6*3 bits for x, y, z
3 bits for face dir
4 bits for palette idx
7 bits for extra
*/
Face :: distinct i32

face_make :: #force_inline proc(pos: u.Vec3i, face: u.Direction, palette_idx: u8) -> Face {
	return Face(
		(u32(pos.x) & 63) |
		((u32(pos.y) & 63) << 6) |
		((u32(pos.z) & 63) << 12) |
		((u32(face) & 7) << 18) |
		((u32(palette_idx) & 15) << 21),
	)
}

Mesh_Data :: struct {
	faces: [dynamic]Face,
}

mesh_data_new :: proc() -> (m: Mesh_Data) {
	m.faces = make([dynamic]Face)
	return
}

mesh_data_destroy :: proc(m: Mesh_Data) {
	delete(m.faces)
}
