package renderer

import "core:log"
import ln "core:math/linalg"
import "core:mem"

import "shared:no_gfx_api/gpu"

import u "../../utils"
import "../gfx"
import m "../meshing"
import s "../stats"
import w "../world"

// All chunk faces live in one large GPU buffer. Each Chunk_Mesh owns a block of it,
// and replaced blocks are only returned once the GPU is done with them.

// TODO: make it more explicit which chunks to delete
// TODO: indirect
// One indirect draw command buffer (one indirect draw command or idc per chunk, so according to that, need to shrink/grow). Computer shader run per chunk mesh and computes if the chunk mesh should be rendered via frustum and side rendering (so needs cam pos + cam frustum via push constants as well as chunk side counts per chunk mesh. so i need to add one idc per chunk mesh face dir faces) and constructs a idc adding chunk pos and index to first face in the global face buffer and assigns it at the current count (atomic load) and increments count via atomic add. Then one indirect multi draw where each indirect draw instance count is how many faces drawn and vertex count per idc is 4
Chunk_Mesh :: struct {
	faces:          gfx.Allocation(m.Face), // capacity, may exceed used_faces
	used_faces:     u32,
	counts:         [u.Direction]u32, // faces are stored grouped in this order
	built_revision: u32,
	pos:            u.Vec3i,
}

Chunk_Mesh_Upload :: struct {
	faces:           []m.Face, // owned by the renderer until applied
	counts:          [u.Direction]u32,
	pos:             u.Vec3i,
	meshed_revision: u32,
}

Chunk_Mehs_Free_Item :: struct #all_or_none {
	allocation: gfx.Allocation(m.Face),
	frame_idx:  u64, // safe to free once frame_sem reaches this
}

// 4 MB worth of VRAM for quads
@(private)
RENDERER_QUADS_ALLOCATED :: (mem.Megabyte * 64) / size_of(m.Face)

@(private = "file")
MIN_MESH_CAPACITY :: 64

Chunk_Indirect_Command :: struct {
	using _: gpu.Draw_Indirect_Command,
}

Chunk_Renderer :: struct {
	meshes:              map[u.Vec3i]Chunk_Mesh,
	meshes_buffer:       gfx.Block_Buffer(RENDERER_QUADS_ALLOCATED, m.Face),
	uploads:             [dynamic]Chunk_Mesh_Upload, // at most one per chunk
	free_list:           [dynamic]Chunk_Mehs_Free_Item,
	frame_sem:           gpu.Semaphore,
	stats:               s.Chunk_Renderer_Stats,
	shader:              ^gfx.Shader_Graphics,
	indirect_cmd_buffer: gpu.slice_t(Chunk_Indirect_Command),
	indirect_cmd_count:  gpu.ptr_t(u32),
}

chunk_renderer_init :: proc(
	r: ^Chunk_Renderer,
	ss: ^gfx.Shader_Session,
	frame_sem: gpu.Semaphore,
) {
	r.meshes = make(map[u.Vec3i]Chunk_Mesh)
	r.uploads = make([dynamic]Chunk_Mesh_Upload)
	r.free_list = make([dynamic]Chunk_Mehs_Free_Item)
	gfx.block_buffer_init(&r.meshes_buffer)
	r.stats.mem_allocated = RENDERER_QUADS_ALLOCATED * size_of(m.Face)
	r.frame_sem = frame_sem

	r.shader = gfx.shaders_register_graphics(ss, "chunk", "chunk_shader.nosl", "pip")

	r.indirect_cmd_count = gpu.mem_alloc(u32, .GPU)
}

chunk_renderer_deinit :: proc(r: ^Chunk_Renderer) {
	chunk_renderer_free_list(r, true)
	for up in r.uploads do delete(up.faces)
	delete(r.free_list)
	delete(r.uploads)
	delete(r.meshes)
	gfx.block_buffer_deinit(&r.meshes_buffer)

	gpu.mem_free(r.indirect_cmd_count)
	gpu.mem_free(r.indirect_cmd_buffer)
}

// Queue uploads for freshly meshed chunks. Takes ownership of their faces.
chunk_renderer_update :: proc(r: ^Chunk_Renderer, meshed_chunks: []m.Chunk_Meshed) {
	for &chunk in meshed_chunks {
		defer chunk.faces = nil

		if mesh, ok := r.meshes[chunk.coord]; ok && mesh.built_revision == chunk.meshed_revision {
			delete(chunk.faces)
			continue
		}

		queue_upload(
			r,
			Chunk_Mesh_Upload {
				faces = chunk.faces,
				counts = chunk.counts,
				pos = chunk.coord,
				meshed_revision = chunk.meshed_revision,
			},
		)
	}
}

// Copy pending meshes to the GPU. frame_idx is the frame currently being recorded.
chunk_renderer_upload :: proc(r: ^Chunk_Renderer, arena: ^gpu.Arena, frame_idx: u64) {
	defer chunk_renderer_free_list(r)

	r.stats.uploaded_meshes = 0
	if len(r.uploads) == 0 do return

	cmd := gpu.commands_begin(.Main)
	gpu.cmd_barrier(cmd, .All, .Transfer, {})

	// Uploads that don't fit are kept and retried next frame.
	kept := 0
	for up in r.uploads {
		if apply_mesh_upload(r, arena, cmd, up, frame_idx) {
			delete(up.faces)
			r.stats.uploaded_meshes += 1
		} else {
			r.uploads[kept] = up
			kept += 1
		}
	}
	resize(&r.uploads, kept)

	gpu.cmd_barrier(cmd, .Transfer, .All, {})
	gpu.queue_submit(.Main, {cmd})
	r.stats.mem_used = r.stats.mem_allocated - f32(r.meshes_buffer.items_free * size_of(m.Face))
}

chunk_renderer_draw :: proc(
	r: ^Chunk_Renderer,
	cmd_buf: gpu.Command_Buffer,
	arena: ^gpu.Arena,
	world: ^w.World,
	cam: u.Camera,
	palette: gpu.slice_t(u.Vec3),
) {
	if len(r.meshes) == 0 do return
	/*
	Indirect plan:
	run a compute shader where each thread gets a chunk, and it generates a indirect draw command for it

	index_count = 0
	instance_count = chunk mesh faces count
	first_index = 0
	vertex_offset = not sure
	first_instance = not sure
	Draw_Indexed_Indirect_Command :: struct {
		index_count:    u32,
		instance_count: u32,
		first_index:    u32,
		vertex_offset:  i32,
		first_instance: u32,
	}
	and then some extra data
	*/


	if r.shader.state != .Compiled {
		log.warnf("Chunk shader is not compiled/is invalid")
		return
	}

	gpu.cmd_set_raster_state(
		cmd_buf,
		{cull_mode = .Cull_CW, topology = .Triangle_Strip, polygon_mode = .Fill},
	)
	gpu.cmd_set_shaders(cmd_buf, r.shader.gpu_shaders[.Vertex], r.shader.gpu_shaders[.Fragment])

	Data :: struct {
		vp:       [16]f32,
		pos:      u.Vec3,
		face_dir: u32,
		faces:    rawptr,
		palette:  rawptr,
	}

	r.stats.drawn_chunk_meshes = 0
	r.stats.draw_calls = 0
	vp_flat := ln.matrix_flatten(u.camera_get_view_proj(cam))

	for coord, cm in r.meshes {
		chunk := w.world_get_chunk_ptr(world, coord)
		if chunk == nil || cm.used_faces == 0 do continue
		if !u.frustum_intersects(cam.frustum, chunk.aabb) do continue

		chunk_pos := cast(u.Vec3)w.chunk_to_world(coord)
		offset: u32
		for count, dir in cm.counts {
			start := offset
			offset += count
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
				faces    = gpu.subslice(cm.faces.slice, start, offset).ptr,
				palette  = palette.ptr,
				face_dir = u32(dir),
			}
			gpu.cmd_draw(cmd_buf, data, {}, 4, count)
			r.stats.draw_calls += 1
		}
		r.stats.drawn_chunk_meshes += 1
	}
}

// Drop meshes and pending uploads for chunks that are no longer in the world.
chunk_renderer_remove_missing :: proc(r: ^Chunk_Renderer, world: ^w.World, frame_idx: u64) {
	// Collect first: the map must not be modified while iterating it.
	missing := make([dynamic]u.Vec3i, context.temp_allocator)
	for coord in r.meshes {
		if coord not_in world.chunks do append(&missing, coord)
	}
	for coord in missing do remove_mesh(r, coord, frame_idx)

	#reverse for up, i in r.uploads {
		if up.pos in world.chunks do continue
		delete(up.faces)
		unordered_remove(&r.uploads, i)
	}
}

chunk_renderer_free_list :: proc(r: ^Chunk_Renderer, force := false) {
	completed := gpu.semaphore_get_value(r.frame_sem)
	#reverse for item, i in r.free_list {
		if force || completed >= item.frame_idx {
			gfx.block_buffer_free(&r.meshes_buffer, item.allocation)
			unordered_remove(&r.free_list, i)
		}
	}
	r.stats.freeable_items = i32(len(r.free_list))
	r.stats.mem_used = f32(
		(RENDERER_QUADS_ALLOCATED - r.meshes_buffer.items_free) * size_of(m.Face),
	)
}

// A newer mesh for the same chunk replaces the pending one.
@(private = "file")
queue_upload :: proc(r: ^Chunk_Renderer, upload: Chunk_Mesh_Upload) {
	for &pending in r.uploads {
		if pending.pos != upload.pos do continue
		delete(pending.faces)
		pending = upload
		return
	}
	append(&r.uploads, upload)
}

// Returns false if there was no room, so the upload should be retried.
@(private = "file")
apply_mesh_upload :: proc(
	r: ^Chunk_Renderer,
	arena: ^gpu.Arena,
	cmd: gpu.Command_Buffer,
	up: Chunk_Mesh_Upload,
	frame_idx: u64,
) -> bool {
	num_faces := len(up.faces)

	// An empty upload means the chunk no longer has a mesh.
	if num_faces == 0 {
		remove_mesh(r, up.pos, frame_idx)
		return true
	}

	cm, exists := &r.meshes[up.pos]
	capacity := cm.faces.size if exists else 0

	grow := num_faces > capacity
	shrink := capacity > MIN_MESH_CAPACITY && num_faces < capacity / 4

	if grow || shrink {
		new_size := max(num_faces * 2, MIN_MESH_CAPACITY)
		if grow do new_size = max(num_faces, capacity * 2, MIN_MESH_CAPACITY)

		new_faces, ok := gfx.block_buffer_alloc(&r.meshes_buffer, new_size)
		switch {
		case ok:
			if exists {
				queue_free(r, cm.faces, frame_idx)
				cm.faces = new_faces
			} else {
				r.meshes[up.pos] = {
					faces = new_faces,
				}
				cm = &r.meshes[up.pos]
				r.stats.chunk_meshes += 1
			}
		case grow:
			log.warnf("Failed to allocate %v faces for chunk %v", new_size, up.pos)
			return false
		// A failed shrink is harmless: the current block is big enough.
		}
	}

	r.stats.faces += i32(num_faces) - i32(cm.used_faces)
	cm.used_faces = u32(num_faces)
	cm.built_revision = up.meshed_revision
	cm.pos = up.pos
	cm.counts = up.counts

	staging := gpu.arena_alloc(arena, m.Face, num_faces)
	copy(staging.cpu, up.faces)
	gpu.cmd_mem_copy(cmd, cm.faces.slice, staging)
	return true
}

@(private = "file")
remove_mesh :: proc(r: ^Chunk_Renderer, pos: u.Vec3i, frame_idx: u64) {
	cm, ok := r.meshes[pos]
	if !ok do return

	r.stats.faces -= i32(cm.used_faces)
	r.stats.chunk_meshes -= 1
	queue_free(r, cm.faces, frame_idx)
	delete_key(&r.meshes, pos)
}

@(private = "file")
queue_free :: proc(r: ^Chunk_Renderer, alloc: gfx.Allocation(m.Face), frame_idx: u64) {
	append(&r.free_list, Chunk_Mehs_Free_Item{allocation = alloc, frame_idx = frame_idx})
}
