package world

import u "../../utils"
import "base:intrinsics"

Chunk_Neighbor :: enum (u8) {
	Forward,
	Backward,
	Up,
	Down,
	Left,
	Right,
}

CHUNK_SIZE :: 32
CHUNK_SHIFT :: 5
CHUNK_MASK :: CHUNK_SIZE - 1
CHUNK_VOLUME :: CHUNK_SIZE * CHUNK_SIZE * CHUNK_SIZE

#assert(CHUNK_SIZE == 1 << CHUNK_SHIFT)

Chunk :: struct {
	voxels:          [CHUNK_VOLUME / 32]u32 `fmt:"-"`,
	color_indices:   [CHUNK_VOLUME / 2]u8,
	solid_count:     u32,
	grid_pos:        u.Vec3i,
	revision:        u32,
	meshed_revision: u32,
	aabb:            u.AABB(i32),
	meshing:         bool,
}

@(private)
chunk_idx :: #force_inline proc(pos: u.Vec3i) -> u16 {
	return u16(pos.x) | (u16(pos.y) << CHUNK_SHIFT) | (u16(pos.z) << (2 * CHUNK_SHIFT))
}

chunk_pos_inside :: #force_inline proc(pos: u.Vec3i) -> bool {
	return ((pos.x | pos.y | pos.z) & ~i32(CHUNK_MASK)) == 0
}

chunk_get_voxel_unchecked :: #force_inline proc(c: ^Chunk, pos: u.Vec3i) -> bool #no_bounds_check {
	idx := chunk_idx(pos)
	return (c.voxels[idx >> CHUNK_SHIFT] >> (idx & CHUNK_MASK)) & 1 != 0
}

chunk_get_voxel :: #force_inline proc(c: ^Chunk, pos: u.Vec3i) -> bool #no_bounds_check {
	if !chunk_pos_inside(pos) do return false
	return chunk_get_voxel_unchecked(c, pos)
}

// a 4 bit idx
chunk_get_voxel_palette_index_unchecked :: #force_inline proc(
	c: ^Chunk,
	pos: u.Vec3i,
) -> u8 #no_bounds_check {
	vx := chunk_idx(pos)
	byte_idx := vx / 2
	byte := c.color_indices[byte_idx]
	return byte & 0x0F if vx % 2 == 0 else (byte >> 4) & 0x0F
}

chunk_get_voxel_palette_index :: #force_inline proc(
	c: ^Chunk,
	pos: u.Vec3i,
) -> u8 #no_bounds_check {
	if !chunk_pos_inside(pos) do return 0
	return chunk_get_voxel_palette_index_unchecked(c, pos)
}

chunk_set_voxel_unchecked :: #force_inline proc(
	c: ^Chunk,
	pos: u.Vec3i,
	solid: bool,
	type: Voxel_Type,
) -> bool #no_bounds_check {
	idx := chunk_idx(pos)
	word := &c.voxels[idx >> CHUNK_SHIFT]
	mask := u32(1) << (idx & CHUNK_MASK)
	was_solid := word^ & mask != 0

	if solid {
		entry := &c.color_indices[idx >> 1]
		shift := (idx & 1) * 4
		color := u8(type) & 0x0F
		if was_solid && (entry^ >> shift) & 0x0F == color do return false
		entry^ = (entry^ & ~(u8(0x0F) << shift)) | (color << shift)
		if !was_solid {
			word^ |= mask
			c.solid_count += 1
		}
	} else {
		if !was_solid do return false
		word^ &~= mask
		c.solid_count -= 1
	}
	c.revision += 1
	return true
}

chunk_set_voxel :: #force_inline proc(
	c: ^Chunk,
	pos: u.Vec3i,
	solid: bool,
	type: Voxel_Type,
) -> bool #no_bounds_check {
	if !chunk_pos_inside(pos) do return false
	return chunk_set_voxel_unchecked(c, pos, solid, type)
}

chunk_fill :: proc(c: ^Chunk, solid: bool, type: Voxel_Type) {
	if solid {
		for &row in c.voxels {
			row = max(u32)
		}

		color := u8(type) & 0x0F
		packed_color := color | (color << 4)

		for &entry in c.color_indices {
			entry = packed_color
		}
		c.solid_count = CHUNK_VOLUME
	} else {
		for &row in c.voxels {
			row = 0
		}
		c.solid_count = 0
	}
	c.revision += 1
}


chunk_is_empty :: #force_inline proc(c: ^Chunk) -> bool {
	return c.solid_count == 0
}

chunk_is_full :: #force_inline proc(c: ^Chunk) -> bool {
	return c.solid_count == CHUNK_VOLUME
}

chunk_is_buried :: proc(c: ^Chunk, n: [Chunk_Neighbor]^Chunk) -> bool {
	if !chunk_is_full(c) do return false
	for nb in n {
		if nb == nil || !chunk_is_full(nb) do return false
	}
	return true
}

chunk_aabb :: #force_inline proc(cp: u.Vec3i) -> u.AABB(i32) {
	return {min = cp * CHUNK_SIZE, max = (cp + 1) * CHUNK_SIZE}
}

chunk_to_world :: #force_inline proc(pos: u.Vec3i) -> u.Vec3i {
	return {pos.x << CHUNK_SHIFT, pos.y << CHUNK_SHIFT, pos.z << CHUNK_SHIFT}
}

chunk_is_dirty :: #force_inline proc(c: ^Chunk) -> bool {
	return c.revision != c.meshed_revision
}

chunk_row_index :: #force_inline proc(y, z: int) -> int {
	return y + z * CHUNK_SIZE
}

@(private)
chunk_edit_row :: proc(
	c: ^Chunk,
	x0, x1, y, z: i32,
	solid: bool,
	type: Voxel_Type,
) -> (
	changed: u32,
) {
	mask := (max(u32) >> u32(CHUNK_MASK - (x1 - x0))) << u32(x0)
	base := chunk_idx({0, y, z})
	word := &c.voxels[base >> CHUNK_SHIFT]

	if !solid {
		changed = word^ & mask
		word^ &~= mask
		c.solid_count -= u32(intrinsics.count_ones(changed))
		return
	}

	changed = mask &~ word^
	c.solid_count += u32(intrinsics.count_ones(changed))
	word^ |= mask

	color := u8(type) & 0x0F
	for x in x0 ..= x1 {
		i := base + u16(x)
		entry := &c.color_indices[i >> 1]
		shift := (i & 1) * 4
		if (entry^ >> shift) & 0x0F != color {
			entry^ = (entry^ & ~(u8(0x0F) << shift)) | (color << shift)
			changed |= u32(1) << u32(x)
		}
	}
	return
}
