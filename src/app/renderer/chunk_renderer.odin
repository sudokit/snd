package renderer

import "core:fmt"
import ln "core:math/linalg"
import "core:time"

import "shared:no_gfx_api/gpu"

import u "../../utils"
import m "../meshing"
import s "../stats"
import w "../world"

Chunk_Mesh :: struct {
	quads:                gpu.slice_t(m.Packed_Quad),
	quads_used, quad_cap: u32,
	built_revision:       u32,
	pos:                  u.Vec3i,
}

Chunk_Mesh_Upload :: struct {
	md:              m.Mesh_Data,
	coord:           u.Vec3i,
	meshed_revision: u32,
	frame_idx:       u64,
}

Freeable_Item :: struct #all_or_none {
	mem:       gpu.gpuptr,
	quad_cap:  u32,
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
		gpu.mem_free(cm.quads)
	}
	delete(r.meshes)
	delete(r.uploads)
	renderer_free_list(r, true)
	delete(r.free_list)
}

renderer_update :: proc(r: ^Renderer, meshed_chunks: []m.Meshed_Chunk, frame_idx: u64) {
	for &chunk in meshed_chunks {
		if !should_upload(r, chunk.coord, chunk.meshed_revision, &chunk.md) {
			continue
		}
		append(
			&r.uploads,
			Chunk_Mesh_Upload {
				md              = chunk.md, // ownership transferred
				coord           = chunk.coord,
				meshed_revision = chunk.meshed_revision,
				frame_idx       = frame_idx,
			},
		)
	}
}

renderer_upload :: proc(r: ^Renderer, arena: ^gpu.Arena) {
	r.stats.uploaded_meshes = 0
	if len(r.uploads) == 0 do return

	defer {
		for up in r.uploads do m.mesh_data_destroy(up.md)
		clear(&r.uploads)
	}

	cmd := gpu.commands_begin(.Main)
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
	Data :: struct {
		quads:   rawptr,
		vp:      [16]f32,
		pos:     u.Vec3,
		palette: rawptr,
	}
	vp := u.camera_get_view_proj(cam)
	for coord, cm in r.meshes {
		chunk := w.world_get_chunk_ptr(world, coord)
		if chunk == nil || cm.quads_used == 0 do continue
		start := time.tick_now()
		is_visible := u.frustum_intersects(cam.frustum, chunk.aabb)
		if !is_visible do continue
		data := gpu.arena_alloc(arena, Data)
		data.cpu^ = {
			vp      = ln.matrix_flatten(vp),
			pos     = cast(u.Vec3)w.chunk_to_world(coord),
			quads   = cm.quads.ptr,
			palette = palette.ptr,
		}

		gpu._cmd_draw(cmd_buf, data, {}, 4, cm.quads_used)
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
			// r.stats.quads -= i32(item.quads_used)
			r.stats.chunks_mem_allocated -= f32(item.quad_cap * size_of(m.Packed_Quad))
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
	num_quads := u32(len(up.md.quads))
	cm, exists := &r.meshes[up.coord]

	// --- Case 1: completely empty mesh → remove entry ---
	if num_quads == 0 {
		if exists {
			queue_free(r, cm.quads.gpu, cm.quad_cap, up.frame_idx)
			r.stats.quads -= i32(cm.quads_used)
			if cm.quad_cap > 0 do r.stats.chunk_meshes -= 1
			delete_key(&r.meshes, up.coord)
		}
		return
	}

	// --- Case 2: new entry ---
	if !exists {
		r.meshes[up.coord] = {}
		cm = &r.meshes[up.coord]
		r.stats.chunk_meshes += 1
	}

	// --- Case 3: size change → free old buffer ---
	grow := num_quads > cm.quad_cap
	shrink := cm.quad_cap > 64 && num_quads < cm.quad_cap / 4

	if cm.quad_cap > 0 && (grow || shrink) {
		queue_free(r, cm.quads.gpu, cm.quad_cap, up.frame_idx)
	}

	if grow || shrink || cm.quad_cap == 0 {
		cm.quad_cap = grow ? max(num_quads, cm.quad_cap * 2, 64) : max(num_quads * 2, 64)
		cm.quads = gpu.mem_alloc(m.Packed_Quad, int(cm.quad_cap), .GPU)
		r.stats.chunks_mem_allocated += f32(cm.quad_cap * size_of(m.Packed_Quad))
	}

	// --- Always update bookkeeping and copy ---
	r.stats.quads += i32(num_quads) - i32(cm.quads_used)
	cm.quads_used = num_quads
	cm.built_revision = up.meshed_revision
	cm.pos = up.coord

	qs := gpu.arena_alloc(arena, m.Packed_Quad, int(num_quads))
	copy(qs.cpu, up.md.quads[:])
	gpu.cmd_mem_copy_raw(
		cmd,
		gpu.subslice(cm.quads, 0, int(num_quads)),
		qs.gpu,
		size_of(m.Packed_Quad) * int(num_quads),
	)

	r.stats.uploaded_meshes += 1
}

@(private = "file")
should_upload :: proc(r: ^Renderer, coord: u.Vec3i, revision: u32, md: ^m.Mesh_Data) -> bool {
	if mesh, ok := r.meshes[coord]; ok {
		if mesh.built_revision == revision {
			m.mesh_data_destroy(md^)
			return false
		}
	}
	return true
}

@(private = "file")
queue_free :: proc(r: ^Renderer, mem: gpu.gpuptr, cap: u32, frame_idx: u64) {
	if cap == 0 do return
	append(&r.free_list, Freeable_Item{mem = mem, quad_cap = cap, frame_idx = frame_idx})
}
