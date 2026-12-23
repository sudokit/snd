package meshing

import u "../../utils"
import "core:mem"

/*
5*3 bits for x, y, z
4 bits for palette idx
5*2 bits for width and height
3 bits for extra
[ b b b | b b b b | b b b b b | b b b b b | b b b b b | b b b b b | b b b b b ]
 extra    palette   size y      size x      pos z       pos y       pos x
*/
Face :: distinct i32

face_make :: #force_inline proc(pos: u.Vec3i, size: u.Vec2i, palette_idx: u8) -> Face {
	return Face(
		(u32(pos.x) & 31) |
		((u32(pos.y) & 31) << 5) |
		((u32(pos.z) & 31) << 10) |
		((u32(size.x - 1) & 31) << 15) |
		((u32(size.y - 1) & 31) << 20) |
		((u32(palette_idx) & 15) << 25),
	)
}

Mesh_Data :: struct {
	faces:  [u.Direction][dynamic]Face,
	counts: [u.Direction]u32,
}

mesh_data_new :: proc() -> (m: Mesh_Data) {
	for &f in m.faces do f = make([dynamic]Face, 0, 4096)
	return
}

mesh_data_clear :: #force_inline proc(m: ^Mesh_Data) {
	for &f in m.faces do clear(&f)
}

mesh_data_get_faces :: proc(m: ^Mesh_Data) -> []Face {
	total_faces := 0
	for f in m.faces do total_faces += len(f)
	res_faces := make([]Face, total_faces)
	offset := 0
	for f in m.faces {
		count := len(f)
		if count == 0 do continue

		dst := &res_faces[offset]
		mem.copy_non_overlapping(dst, raw_data(f), count * size_of(Face))

		offset += count
	}
	return res_faces
}

mesh_data_destroy :: proc(m: Mesh_Data) {
	for f in m.faces do delete(f)
}
