package renderer

import "core:fmt"
import ln "core:math/linalg"
import "core:mem"
import "core:time"

import "shared:no_gfx_api/gpu"

import u "../../utils"
import m "../meshing"
import s "../stats"
import w "../world"

Chunk_Mesh :: struct {
	faces:                gpu.slice_t(m.Face),
	counts:               [u.Direction]u32,
	faces_used, face_cap: u32,
	built_revision:       u32,
	pos:                  u.Vec3i,
}

Chunk_Mesh_Upload :: struct {
	faces:           []m.Face,
	counts:          [u.Direction]u32,
	coord:           u.Vec3i,
	meshed_revision: u32,
	frame_idx:       u64,
}

Freeable_Item :: struct #all_or_none {
	mem:       gpu.gpuptr,
	face_cap:  u32,
	frame_idx: u64,
}

Renderer :: struct {
	meshes:    map[u.Vec3i]Chunk_Mesh,
	uploads:   [dynamic]Chunk_Mesh_Upload,
	free_list: [dynamic]Freeable_Item,
	frame_sem: ^gpu.Semaphore,
	stats:     s.Renderer_Stats,
}

renderer_new :: proc(frame_sem: ^gpu.Semaphore) -> (r: Renderer) {
	r.meshes = make(map[u.Vec3i]Chunk_Mesh)
	r.frame_sem = frame_sem
	r.uploads = make([dynamic]Chunk_Mesh_Upload)
	r.free_list = make([dynamic]Freeable_Item)
	return
}

renderer_destroy :: proc(r: ^Renderer) {
	for _, &cm in r.meshes {
		gpu.mem_free(cm.faces)
	}
	delete(r.meshes)
	delete(r.uploads)
	renderer_free_list(r, true)
	delete(r.free_list)
}


renderer_update :: proc(r: ^Renderer, meshed_chunks: []m.Chunk_Meshed, frame_idx: u64) {
	for &chunk in meshed_chunks {
		if mesh, ok := r.meshes[chunk.coord]; ok {
			if mesh.built_revision == chunk.meshed_revision {
				delete(chunk.faces)
				chunk.faces = nil
				continue
			}
		}

		append(
			&r.uploads,
			Chunk_Mesh_Upload {
				counts = chunk.counts,
				faces = chunk.faces,
				coord = chunk.coord,
				meshed_revision = chunk.meshed_revision,
				frame_idx = frame_idx,
			},
		)
		chunk.faces = nil
	}
}

renderer_upload :: proc(r: ^Renderer, arena: ^gpu.Arena) {
	u.spall_scoped("renderer upload")
	defer renderer_free_list(r)


	r.stats.uploaded_meshes = 0
	if len(r.uploads) == 0 do return

	defer {
		for up in r.uploads do delete(up.faces)
		clear(&r.uploads)
	}

	cmd := gpu.commands_begin(.Main)
	gpu.cmd_barrier(cmd, .All, .Transfer, {})
	defer {
		gpu.cmd_barrier(cmd, .Transfer, .All, {})
		gpu.queue_submit(.Main, {cmd})
	}

	for &up in r.uploads {
		apply_mesh_upload(r, arena, cmd, &up)
	}
}

renderer_draw :: proc(
	r: ^Renderer,
	cmd_buf: gpu.Command_Buffer,
	arena: ^gpu.Arena,
	world: ^w.World,
	cam: u.Camera,
	palette: gpu.slice_t(u.Vec3),
) {
	r.stats.drawn_chunk_meshes = 0
	r.stats.draw_calls = 0
	Data :: struct {
		faces:    rawptr,
		palette:  rawptr,
		vp:       [16]f32,
		pos:      u.Vec3,
		face_dir: u32,
	}
	vp := u.camera_get_view_proj(cam)
	vp_flat := ln.matrix_flatten(vp)
	for coord, cm in r.meshes {
		chunk := w.world_get_chunk_ptr(world, coord)
		if chunk == nil || cm.faces_used == 0 do continue
		chunk_pos := cast(u.Vec3)w.chunk_to_world(coord)
		is_visible := u.frustum_intersects(cam.frustum, chunk.aabb)
		if !is_visible do continue
		offset: u32
		for count, dir in cm.counts {
			defer offset += count
			if count == 0 do continue

			facing: bool
			switch dir {
			case .NegX:
				facing = cam.pos.x < f32(chunk.aabb.max.x)
			case .PosX:
				facing = cam.pos.x > f32(chunk.aabb.min.x)
			case .NegY:
				facing = cam.pos.y < f32(chunk.aabb.max.y)
			case .PosY:
				facing = cam.pos.y > f32(chunk.aabb.min.y)
			case .NegZ:
				facing = cam.pos.z < f32(chunk.aabb.max.z)
			case .PosZ:
				facing = cam.pos.z > f32(chunk.aabb.min.z)
			}
			if !facing do continue

			data := gpu.arena_alloc(arena, Data)
			data.cpu^ = {
				vp       = vp_flat,
				pos      = chunk_pos,
				faces    = rawptr(uintptr(cm.faces.ptr) + uintptr(offset * size_of(m.Face))),
				palette  = palette.ptr,
				face_dir = u32(dir),
			}
			gpu.cmd_draw(cmd_buf, data, {}, 4, count)
			r.stats.draw_calls += 1
		}
		r.stats.drawn_chunk_meshes += 1
	}
}

renderer_remove_missing :: proc(r: ^Renderer, world: ^w.World, frame_idx: u64) {
	for coord in r.meshes {
		if coord in world.chunks do continue
		append(&r.uploads, Chunk_Mesh_Upload{coord = coord, frame_idx = frame_idx})
	}
}

renderer_free_list :: proc(r: ^Renderer, force := false) {
	#reverse for &item, i in r.free_list {
		if gpu.semaphore_get_value(r.frame_sem^) >= item.frame_idx || force {
			gpu.mem_free_raw(item.mem)
			r.stats.chunks_mem_allocated -= f32(item.face_cap * size_of(m.Face))
			unordered_remove(&r.free_list, i)
		}
	}
	r.stats.freeable_items = i32(len(r.free_list))
}

@(private = "file")
apply_mesh_upload :: proc(
	r: ^Renderer,
	arena: ^gpu.Arena,
	cmd: gpu.Command_Buffer,
	up: ^Chunk_Mesh_Upload,
) {
	num_faces := u32(len(up.faces))
	cm, exists := &r.meshes[up.coord]

	// completely empty mesh -> remove entry
	if num_faces == 0 {
		if exists {
			queue_free(r, cm.faces.gpu, cm.face_cap, up.frame_idx)
			r.stats.faces -= i32(cm.faces_used)
			if cm.face_cap > 0 do r.stats.chunk_meshes -= 1
			delete_key(&r.meshes, up.coord)
		}
		return
	}

	// new entry
	if !exists {
		r.meshes[up.coord] = {}
		cm = &r.meshes[up.coord]
		r.stats.chunk_meshes += 1
	}

	// size change -> free old buffer
	grow := num_faces > cm.face_cap
	shrink := cm.face_cap > 64 && num_faces < cm.face_cap / 4

	if cm.face_cap > 0 && (grow || shrink) {
		queue_free(r, cm.faces.gpu, cm.face_cap, up.frame_idx)
	}

	if grow || shrink || cm.face_cap == 0 {
		cm.face_cap = grow ? max(num_faces, cm.face_cap * 2, 64) : max(num_faces * 2, 64)
		cm.faces = gpu.mem_alloc(m.Face, int(cm.face_cap), .GPU)
		r.stats.chunks_mem_allocated += f32(cm.face_cap * size_of(m.Face))
	}

	// update bookkeeping and copy
	r.stats.faces += i32(num_faces) - i32(cm.faces_used)
	cm.faces_used = num_faces
	cm.built_revision = up.meshed_revision
	cm.pos = up.coord

	qs := gpu.arena_alloc(arena, m.Face, int(num_faces))
	mem.copy_non_overlapping(
		raw_data(qs.cpu),
		raw_data(up.faces),
		int(num_faces) * size_of(m.Face),
	)
	gpu.cmd_mem_copy_raw(
		cmd,
		gpu.subslice(cm.faces, 0, int(num_faces)),
		qs.gpu,
		size_of(m.Face) * int(num_faces),
	)
	cm.counts = up.counts

	r.stats.uploaded_meshes += 1
}

@(private = "file")
queue_free :: proc(r: ^Renderer, mem: gpu.gpuptr, cap: u32, frame_idx: u64) {
	if cap == 0 do return
	append(&r.free_list, Freeable_Item{mem = mem, face_cap = cap, frame_idx = frame_idx})
}
