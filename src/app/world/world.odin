package world

import u "../../utils"
import s "../stats"

World :: struct {
	chunks:               map[u.Vec3i]^Chunk,
	last_chunk:           ^Chunk,
	min_chunk, max_chunk: u.Vec3i,
	stats:                s.World_Stats,
}

world_new :: proc() -> (w: World) {
	w.chunks = make(map[u.Vec3i]^Chunk)
	w.min_chunk = max(i32)
	w.max_chunk = min(i32)
	return
}

world_destroy :: proc(w: ^World) {
	for _, c in w.chunks do free(c)
	delete(w.chunks)
	w.last_chunk = nil
}

world_cull_empty :: proc(w: ^World) {
	for cp, c in w.chunks {
		if c.solid_count != 0 || c.meshing do continue
		for n in world_neighbors_of(w, cp) {
			if n == nil do continue
			n.revision += 1
		}
		free(c)
		delete_key(&w.chunks, cp)
		if w.last_chunk == c do w.last_chunk = nil
		w.stats.chunks -= 1
	}
}

world_in_bounds :: #force_inline proc(w: ^World, cp: u.Vec3i) -> bool {
	return(
		cp.x >= w.min_chunk.x &&
		cp.y >= w.min_chunk.y &&
		cp.z >= w.min_chunk.z &&
		cp.x <= w.max_chunk.x &&
		cp.y <= w.max_chunk.y &&
		cp.z <= w.max_chunk.z \
	)
}

world_get_chunk_ptr :: #force_inline proc(w: ^World, cp: u.Vec3i, cache := true) -> ^Chunk {
	if !world_in_bounds(w, cp) do return nil
	if lc := w.last_chunk; lc != nil && cache && lc.grid_pos == cp do return lc
	c := w.chunks[cp]
	if c != nil do w.last_chunk = c
	return c
}

world_get_or_create_chunk :: proc(w: ^World, cp: u.Vec3i) -> ^Chunk {
	if lc := w.last_chunk; lc != nil && lc.grid_pos == cp do return lc

	_, val_ptr, inserted, _ := map_entry(&w.chunks, cp)
	if inserted {
		val_ptr^ = new(Chunk)
		val_ptr^.grid_pos = cp
		val_ptr^.aabb = chunk_aabb(cp)

		w.min_chunk = {
			min(w.min_chunk.x, cp.x),
			min(w.min_chunk.y, cp.y),
			min(w.min_chunk.z, cp.z),
		}
		w.max_chunk = {
			max(w.max_chunk.x, cp.x),
			max(w.max_chunk.y, cp.y),
			max(w.max_chunk.z, cp.z),
		}
		w.stats.world_min = chunk_to_world(w.min_chunk)
		w.stats.world_max = chunk_to_world(w.max_chunk)
		w.stats.chunks += 1
	}
	w.last_chunk = val_ptr^
	return val_ptr^
}

world_get_voxel :: proc(w: ^World, pos: u.Vec3i) -> bool {
	cp, lp := split_pos(pos)
	if !world_in_bounds(w, cp) do return false
	c := world_get_chunk_ptr(w, cp)
	if c == nil do return false
	return chunk_get_voxel_unchecked(c, lp)
}

world_set_voxel :: proc(w: ^World, pos: u.Vec3i, solid: bool, type: Voxel_Type = .Grass) {
	cp, lp := split_pos(pos)
	c: ^Chunk
	if solid {
		c = world_get_or_create_chunk(w, cp)
	} else {
		c = world_get_chunk_ptr(w, cp)
		if c == nil do return
	}
	if chunk_set_voxel_unchecked(c, lp, solid, type) do world_neighbors_dirty(w, cp, lp)
}

world_to_chunk :: #force_inline proc(pos: u.Vec3i) -> u.Vec3i {
	return {pos.x >> CHUNK_SHIFT, pos.y >> CHUNK_SHIFT, pos.z >> CHUNK_SHIFT}
}

@(private)
split_pos :: #force_inline proc(pos: u.Vec3i) -> (cp, lp: u.Vec3i) {
	cp = {pos.x >> CHUNK_SHIFT, pos.y >> CHUNK_SHIFT, pos.z >> CHUNK_SHIFT}
	lp = {pos.x & CHUNK_MASK, pos.y & CHUNK_MASK, pos.z & CHUNK_MASK}
	return
}

world_neighbors_of :: #force_inline proc(w: ^World, pos: u.Vec3i) -> [Chunk_Neighbor]^Chunk {
	if !world_in_bounds(w, pos) do return {}
	return {
		.Up = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.PosY])),
		.Down = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.NegY])),
		.Left = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.NegX])),
		.Right = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.PosX])),
		.Forward = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.PosZ])),
		.Backward = world_get_chunk_ptr(w, pos + u.Vec3i(u.direction_map[.NegZ])),
	}
}

world_neighbors_dirty :: proc(w: ^World, cp, lp: u.Vec3i) {
	for axis in 0 ..< 3 {
		offset: u.Vec3i
		if lp[axis] == 0 {
			offset[axis] = -1
		} else if lp[axis] == CHUNK_MASK {
			offset[axis] = 1
		} else {
			continue
		}
		mark_dirty(w, cp + offset)
	}
}

@(private)
mark_dirty :: #force_inline proc(w: ^World, cp: u.Vec3i) {
	if c, ok := w.chunks[cp]; ok do c.revision += 1
}
