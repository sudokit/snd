package meshing

import "base:intrinsics"
import "base:runtime"
import "core:math"

import "core:fmt"
import "core:sync"
import "core:thread"
import "core:time"

import u "../../utils"
import s "../stats"
import w "../world"

// TODO: greedy meshing
// TODO: merge chunk meshes?

mesh_chunk :: proc(c: ^w.Chunk, neighbors: [w.Neighbor_Dir]^w.Chunk, md: ^Mesh_Data) {
	missing_if_full := bit_set[w.Neighbor_Dir]{}
	// solid_if_missing := bit_set[w.Neighbor_Dir]{.Down}
	// if w.chunk_is_full(c) {
	// 	solid_if_missing += {.Left, .Right, .Forward, .Backward}
	// }

	for z in 0 ..< w.CHUNK_SIZE do for y in 0 ..< w.CHUNK_SIZE {
		// for y in 0 ..< w.CHUNK_SIZE {
		idx := w.chunk_row_index(y, z)
		row := c.voxels[idx]

		// Nothing to mesh.
		if row == 0 do continue

		visible_neg_x := row & ~(row << 1)
		visible_pos_x := row & ~(row >> 1)

		if neighbor := neighbors[.Left]; neighbor != nil {
			visible_neg_x &= ~(neighbor.voxels[idx] >> w.CHUNK_MASK)
		} else if .Left in missing_if_full {
			visible_neg_x &= ~u64(1)
		}
		if neighbor := neighbors[.Right]; neighbor != nil {
			visible_pos_x &= ~((neighbor.voxels[idx] & 1) << w.CHUNK_MASK)
		} else if .Right in missing_if_full {
			visible_pos_x &= ~(u64(1) << w.CHUNK_MASK)
		}

		visible_neg_y: u64
		visible_pos_y: u64

		if y > 0 {
			visible_neg_y = row & ~c.voxels[idx - 1]
		} else if neighbor := neighbors[.Down]; neighbor != nil {
			visible_neg_y = row & ~neighbor.voxels[w.chunk_row_index(w.CHUNK_MASK, z)]
		} else {
			visible_neg_y = .Down in missing_if_full ? 0 : row
		}

		if y < w.CHUNK_MASK {
			visible_pos_y = row & ~c.voxels[idx + 1]
		} else if neighbor := neighbors[.Up]; neighbor != nil {
			visible_pos_y = row & ~neighbor.voxels[w.chunk_row_index(0, z)]
		} else {
			visible_pos_y = .Up in missing_if_full ? 0 : row
		}

		visible_neg_z: u64
		visible_pos_z: u64

		if z > 0 {
			visible_neg_z = row & ~c.voxels[idx - w.CHUNK_SIZE]
		} else if neighbor := neighbors[.Backward]; neighbor != nil {
			visible_neg_z = row & ~neighbor.voxels[w.chunk_row_index(y, w.CHUNK_MASK)]
		} else {
			visible_neg_z = .Backward in missing_if_full ? 0 : row
		}

		if z < w.CHUNK_MASK {
			visible_pos_z = row & ~c.voxels[idx + w.CHUNK_SIZE]
		} else if neighbor := neighbors[.Forward]; neighbor != nil {
			visible_pos_z = row & ~neighbor.voxels[w.chunk_row_index(y, 0)]
		} else {
			visible_pos_z = .Forward in missing_if_full ? 0 : row
		}

		emit_faces(md, visible_neg_x, i32(y), i32(z), .NegX, c)
		emit_faces(md, visible_pos_x, i32(y), i32(z), .PosX, c)
		emit_faces(md, visible_neg_y, i32(y), i32(z), .NegY, c)
		emit_faces(md, visible_pos_y, i32(y), i32(z), .PosY, c)
		emit_faces(md, visible_neg_z, i32(y), i32(z), .NegZ, c)
		emit_faces(md, visible_pos_z, i32(y), i32(z), .PosZ, c)
	}
	// }
}

@(private = "file")
emit_faces :: #force_inline proc(
	m: ^Mesh_Data,
	visible: u64,
	y, z: i32,
	dir: u.Direction,
	chunk: ^w.Chunk,
) {
	v := visible
	for v != 0 {
		x := i32(intrinsics.count_trailing_zeros(v))
		type := w.chunk_get_voxel_palette_index_unchecked(chunk, {x, y, z})
		add_face(m, {x, y, z}, dir, type)
		v &= v - 1
	}
}

@(private = "file")
add_face :: #force_inline proc(md: ^Mesh_Data, pos: u.Vec3i, fd: u.Direction, type: u8) {
	append(&md.quads, packed_quad_make(pos, fd, 1, u32(type)))
}

Meshed_Chunk :: struct {
	md:              Mesh_Data,
	coord:           u.Vec3i,
	meshed_revision: u32,
}

mesh_chunks :: proc(
	world: ^w.World,
	thread_pool: ^thread.Pool,
	stats: ^s.Chunk_Mesher_Stats,
) -> []Meshed_Chunk {
	chunks_to_mesh := make([dynamic]Meshable_Chunk, 0, len(world.chunks), context.temp_allocator)
	meshed_chunks := make([dynamic]Meshed_Chunk, 0, len(chunks_to_mesh))

	for coord, chunk in world.chunks {
		if !w.chunk_is_dirty(chunk) do continue
		neighbors := w.world_neighbors_of(world, coord)

		if w.chunk_is_buried(chunk, neighbors) {
			chunk.meshed_revision = chunk.revision
			append(&meshed_chunks, Meshed_Chunk{coord = coord, meshed_revision = chunk.revision})
			continue
		}

		append(&chunks_to_mesh, Meshable_Chunk{coord = coord, revision = chunk.revision})
	}

	if len(chunks_to_mesh) == 0 do return meshed_chunks[:]

	fmt.printfln("Chunks to remesh: %d", len(chunks_to_mesh))
	fmt.printfln("Beginning chunk meshing")

	Meshable_Chunk :: struct {
		coord:    u.Vec3i,
		revision: u32,
	}

	Chunk_Task :: struct {
		chunk_pos: u.Vec3i,
		revision:  u32,
		valid:     bool,
	}

	CHUNKS_PER_BATCH :: 16

	Task_Data :: struct {
		world: ^w.World,
		tasks: [dynamic; CHUNKS_PER_BATCH]Chunk_Task,
		wg:    ^sync.Wait_Group,
		md:    [CHUNKS_PER_BATCH]Mesh_Data,
	}

	threads := int(math.ceil(f32(len(chunks_to_mesh)) / CHUNKS_PER_BATCH))
	task_datas := make([]Task_Data, threads, context.temp_allocator)
	wg: sync.Wait_Group
	sync.wait_group_add(&wg, threads)

	start := time.now()

	chunk_worker :: proc(task: thread.Task) {
		data := cast(^Task_Data)task.data
		defer sync.wait_group_done(data.wg)

		for &ct, i in data.tasks {
			chunk := w.world_get_chunk_ptr(data.world, ct.chunk_pos)
			if chunk == nil do continue

			mesh_chunk(chunk, w.world_neighbors_of(data.world, ct.chunk_pos), &data.md[i])
			ct.valid = len(data.md[i].quads) != 0
		}
	}

	for i in 0 ..< threads {
		td := &task_datas[i]
		start_idx := i * CHUNKS_PER_BATCH
		end_idx := min(start_idx + CHUNKS_PER_BATCH, len(chunks_to_mesh))
		for j in start_idx ..< end_idx {
			c := chunks_to_mesh[j]
			append(&td.tasks, Chunk_Task{revision = c.revision, chunk_pos = c.coord})
		}
		td.world = world
		td.wg = &wg
		for k in 0 ..< len(td.tasks) do td.md[k] = mesh_data_new()

		thread.pool_add_task(thread_pool, runtime.nil_allocator(), chunk_worker, td, i)
	}

	sync.wait_group_wait(&wg)
	fmt.printfln("Chunk meshing took: %v", time.since(start))

	for _ in thread.pool_pop_done(thread_pool) {}

	for &td in task_datas do for ct, i in td.tasks {
		md := td.md[i]
		chunk := w.world_get_chunk_ptr(world, ct.chunk_pos)

		// Decision point in one place
		if chunk == nil || chunk.revision != ct.revision || !ct.valid {
			mesh_data_destroy(md)
			continue
		}

		chunk.meshed_revision = ct.revision
		append(&meshed_chunks, Meshed_Chunk {
			md              = md, // transfer ownership
			coord           = ct.chunk_pos,
			meshed_revision = ct.revision,
		})
	}

	return meshed_chunks[:]
}
