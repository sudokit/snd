package meshing

import "base:intrinsics"
import "base:runtime"

import "core:fmt"
import ln "core:math/linalg"
import "core:slice"
import "core:sync/chan"
import "core:thread"
import "core:time"

import u "../../utils"
import w "../world"

MAX_IN_FLIGHT :: 256

Mesh_Job :: struct {
	chunk:   w.Chunk,
	borders: [w.Chunk_Neighbor][w.CHUNK_SIZE]u32,
}

mesh_job_new :: proc(c: ^w.Chunk, n: [w.Chunk_Neighbor]^w.Chunk) -> ^Mesh_Job {
	// TODO: no need to loop if we dont have neighbors (more fine grained, idk if worth it)
	job := new(Mesh_Job)
	job.chunk = c^

	// if all neighbors are nil, no need to build neighbor masks
	no_neighbors := true
	for neighbor in n do no_neighbors &= neighbor == nil
	if no_neighbors do return job

	M :: w.CHUNK_MASK

	// these masks are for faces, so left voxel needs to know the right face
	// of the neighboring voxel vice versa
	// same for say bottom (NegX), we need to know the neighboring chunks top face so up (PosX)

	// store left (NegX) and right (PosX) neighbors for current chunk
	// in a u32. axes are z and y, so accessed with
	// borders[left/right][z] << u32(y) for individual neighbor and
	// borders[left/right][z] for all neighbors on left/right given a z (so layed out vertically along y axis)
	// so masks are columns along y, stacked vertically along z
	x_neighbors: {
		nb_left := n[.Left]
		nb_right := n[.Right]
		if nb_left == nil && nb_right == nil do break x_neighbors
		for z in 0 ..< w.CHUNK_SIZE {
			for y in 0 ..< w.CHUNK_SIZE {
				if nb_left != nil {
					// so we fetch the row of voxels @ y, z
					// and check if the left most (so since this is neighboring chunk, its that
					// chunks last voxel so at bit pos 31 aka M) is solid (so bit is 1 thus & 1)
					bit_negx := (nb_left.voxels[w.chunk_row_index(y, z)] >> M) & 1
					// than we move that bit to the position of y (since z is the column and y is its
					// position in that columb)
					job.borders[.Left][z] |= bit_negx << u32(y)
				}

				if nb_right != nil {
					// same for right, and now its the neighboring chunks first voxel, so at bit pos 0
					bit_posx := nb_right.voxels[w.chunk_row_index(y, z)] & 1
					job.borders[.Right][z] |= bit_posx << u32(y)
				}
			}
		}
	}


	// bottom (NegY), top (PosY), back (NegZ) and front (PosZ) neighbor masks
	nb_down := n[.Down]
	nb_up := n[.Up]
	nb_forward := n[.Backward]
	nb_backward := n[.Forward]
	// dont loop if we dont need to, since we dont have any neighbors in those directions
	if nb_down == nil && nb_up == nil && nb_forward == nil && nb_backward == nil do return job

	// we only need to iterate trough all rows along one axis, this time z axis
	// since our neighbor mask is indexed with z or y coord (we do z and y at the same time so z is for forward
	// and backward indexing and y for up/down)
	// and for z and y, we can use entire x rows
	for i in 0 ..< w.CHUNK_SIZE {
		// for the bottom, we fetch the top row of the chunk below, thus M instead of 0
		// for the row index. we set that x row as the y mask in z=i pos (so z changes, aka along y axis)
		if nb_down != nil do job.borders[.Down][i] = nb_down.voxels[w.chunk_row_index(M, i)]
		// same, but this time the bottom row so 0 (since we are below the chunk)
		if nb_up != nil do job.borders[.Up][i] = nb_up.voxels[w.chunk_row_index(0, i)]
		// this time we fetch the are infront of the chunk, so we fetch the neighboring
		// chunks furthest row. also this time we fetch the row along z axis
		if nb_forward != nil do job.borders[.Backward][i] = nb_forward.voxels[w.chunk_row_index(i, M)]
		// same, but since we are behind, we fetch the first row
		if nb_backward != nil do job.borders[.Forward][i] = nb_backward.voxels[w.chunk_row_index(i, 0)]
	}

	// for mask, dir in job.borders {
	// 	for z in 0 ..< len(mask) {
	// 		fmt.printfln("dir=%v, z=%02d: %032b", dir, z, mask[z])
	// 	}
	// }

	return job
}

mesh_chunk :: proc(job: ^Mesh_Job, md: ^Mesh_Data) {
	u.spall_scoped("mesh chunk")
	// generate 2d visibility planes for each direction
	// a plane is basically [CHUNK_SIZE]u32
	// so say this is PosZ, it has each x row at that z and its indexed by y (so kinda same as neighbors mask)
	// TODO: collapse two w.CHUNK_SIZE arrays into one for cache locality or idk?
	Visibility_Planes :: [u.Direction][w.CHUNK_SIZE][w.CHUNK_SIZE]u32
	vp: Visibility_Planes
	// so 6 visibility planes:
	// NegX, PosX: axes are y and z, column or "row" go along y and change with z
	// NegY, PosY: axes are x and z, rows go along x and change with z
	// NegZ, PosZ: axes are x and y, rows go along x and change with y

	// since our voxels x axis are in rows, we dont need to separately iter that axis
	chunk := job.chunk
	neigh_masks := job.borders
	// populate visibility planes all axes at the same time
	for z in 0 ..< w.CHUNK_SIZE {
		for y in 0 ..< w.CHUNK_SIZE {
			// so this is our row index given y and z
			// can imagine looking at shelfs with long crates on them (our x axis voxels)
			// and calculating how many shelfs do i need to go from bottom left (wrapping
			// around at edge) until i reach my (y, z) crate
			row_idx := w.chunk_row_index(y, z)
			row := chunk.voxels[row_idx]

			// == x visibility
			// get the left and right bits from neighbors given z and y (same crate analogy)
			// we want the left neighbor chunks occupancy mask since NegX face will face into that direction
			negx_bit := (neigh_masks[.Left][z] >> u32(y)) & 1
			// same but inversed
			posx_bit := (neigh_masks[.Right][z] >> u32(y)) & 1

			// calculate visibility for left or NegX facing
			// first we shift left by one
			// vis_negx_mask := row << 1
			// then we add the neighbor bit to the right so first bit
			// vis_negx_mask |= negx_bit
			// then we invert
			// vis_negx_mask = ~vis_negx_mask
			// lastly AND with our original row and we get NegX facing face visibility
			// vis_negx := row & vis_negx_mask
			vis_negx := row & ~((row << 1) | negx_bit)

			// repeat same for other direction (just shift other dir)
			// vis_posx_mask := row >> 1
			// this time we add it to the left so shift by chunk mask
			// vis_posx_mask |= posx_bit << w.CHUNK_MASK
			// vis_posx_mask = ~vis_posx_mask
			// vis_posx := row & vis_posx_mask
			vis_posx := row & ~((row >> 1) | (posx_bit << w.CHUNK_MASK))

			// now we have both direction visibility masks for each axis along X
			// to calculate z and y, its a bit easier, since they can just use complete rows instead of individual bits
			// first for y
			// so for each direction we need to check the row either above or below
			// for NegY so facing downwards, only the chunk below can occlude our faces, so we need to check if y>0
			// since if it is, we only need to check the row below inside the chunk
			// negy_mask := chunk.voxels[row_idx - 1] if y > 0 else neigh_masks[.Down][z]
			// now we just calculate visbility with the inverse + AND steps
			// negy_mask = ~negy_mask
			// vis_negy := row & ~(chunk.voxels[row_idx - 1] if y > 0 else neigh_masks[.Down][z])
			// same for other direction, but just inversed, but we need to this time check if y is at the top
			// posy_mask := chunk.voxels[row_idx + 1] if y < w.CHUNK_MASK else neigh_masks[.Up][z]
			// posy_mask = ~posy_mask
			// vis_posy :=
			// 	row & ~(chunk.voxels[row_idx + 1] if y < w.CHUNK_MASK else neigh_masks[.Up][z])

			// now we do for z faces, similar way as y, just row_index is changed according to how z changes
			// (z changes with w.CHUNK_SIZE steps)
			// negz_mask :=
			// 	chunk.voxels[row_idx - w.CHUNK_SIZE] if z > 0 else neigh_masks[.Backward][y]
			// negz_mask = ~negz_mask
			// vis_negz :=
			// row & ~(chunk.voxels[row_idx - w.CHUNK_SIZE] if z > 0 else neigh_masks[.Backward][y])
			// same other way around
			// posz_mask :=
			// 	chunk.voxels[row_idx + w.CHUNK_SIZE] if z < w.CHUNK_MASK else neigh_masks[.Forward][y]
			// posz_mask = ~posz_mask
			// vis_posz :=
			// 	row & ~(chunk.voxels[row_idx + w.CHUNK_SIZE] if z < w.CHUNK_MASK else neigh_masks[.Forward][y])

			// now we have visibility masks for each direction for all x in y, z
			// store the y axis planes
			// y tells which y level we working on and z what row of visibility bits
			// so x tells the visibility bit
			vp[.NegY][y][z] =
				row & ~(chunk.voxels[row_idx - 1] if y > 0 else neigh_masks[.Down][z])
			vp[.PosY][y][z] =
				row & ~(chunk.voxels[row_idx + 1] if y < w.CHUNK_MASK else neigh_masks[.Up][z])

			// same as y, but this time z tells the level and y row
			// same, x tells the visibility bit
			vp[.NegZ][z][y] =
				row &
				~(chunk.voxels[row_idx - w.CHUNK_SIZE] if z > 0 else neigh_masks[.Backward][y])
			vp[.PosZ][z][y] =
				row &
				~(chunk.voxels[row_idx + w.CHUNK_SIZE] if z < w.CHUNK_MASK else neigh_masks[.Forward][y])

			// now construct x visibility planes
			// could enevtually do with simd
			// only iterate set bits, no need to do whole chunk size
			for m := vis_negx; m != 0; m &= m - 1 {
				x := intrinsics.count_trailing_zeros(m)
				vp[.NegX][x][z] |= 1 << u32(y)
			}
			for m := vis_posx; m != 0; m &= m - 1 {
				x := intrinsics.count_trailing_zeros(m)
				vp[.PosX][x][z] |= 1 << u32(y)
			}
		}
	}
	// go trough each plane:
	// 1. check if rows empty, if is, skip
	// 2. find first set bit in current row
	// 3. count consecutive bits from first set bit -> initial width
	// 4. extend to subsequent rows
	//    - for each subsequent row, check if all our bits are also set (bits inside width)
	//    - if they are, extend height
	//    - else stop
	// 8. emit a face with pos (where we started) size (width, height) and dir (current plane dir)
	// 9. clear bits belonging to the rect we just created
	// 10. repeat

	Quad :: struct {
		start: [2]i32,
		size:  [2]i32,
	}
	greedy_plane :: proc(
		quads: ^[dynamic; w.CHUNK_SIZE * w.CHUNK_SIZE / 2]Quad,
		plane: [w.CHUNK_SIZE]u32,
	) {
		plane := plane
		// go trough each row and grow
		for &row, i in plane {
			if row == 0 do continue
			// while we still have possible rects on the row
			for row != 0 {
				// find the first set bit, our rect starts here
				first_bit := intrinsics.count_trailing_zeros(row)
				// how many ones come after our first bit is our width
				width := intrinsics.count_trailing_ones(row >> first_bit)
				height := 1
				// a mask to check if we can grow
				mask := u32(((u64(1) << u64(width)) - 1) << u64(first_bit))
				for j in i + 1 ..< len(plane) {
					if plane[j] & mask == mask {
						height += 1
					} else {
						// stop growing when we cant
						break
					}
				}
				// clear all set rects
				for y in i ..< i + height do plane[y] &= ~mask
				// emit quad
				append(
					quads,
					Quad{size = {i32(width), i32(height)}, start = {i32(first_bit), i32(i)}},
				)
			}
		}
	}

	// default is X
	// X directions: map (slice, start.x, start.y).
	// Y directions: map (start.x, slice, start.y).
	// Z directions: map (start.x, start.y, slice).
	quad_position :: proc(axis: int, slice: i32, start: [2]i32) -> (pos: [3]i32) {
		switch axis {
		case 0:
			pos = {slice, start.x, start.y}
		case 1:
			pos = {start.x, slice, start.y}
		case 2:
			pos = {start.x, start.y, slice}
		}

		return

	}

	quads: [dynamic; w.CHUNK_SIZE * w.CHUNK_SIZE / 2]Quad
	directions := [3][2]u.Direction{{.NegX, .PosX}, {.NegY, .PosY}, {.NegZ, .PosZ}}
	// for each plane, call greedy quad and add faces for resulting quads
	// we do:
	for axis in 0 ..< 3 {
		dir_neg := directions[axis][0]
		dir_pos := directions[axis][1]
		for slice in 0 ..< i32(w.CHUNK_SIZE) {
			clear(&quads)
			neg_plane := vp[dir_neg][slice]
			greedy_plane(&quads, neg_plane)
			for quad in quads {
				add_face(md, quad_position(axis, slice, quad.start), dir_neg, quad.size)
			}

			clear(&quads)
			pos_plane := vp[dir_pos][slice]
			greedy_plane(&quads, pos_plane)
			for quad in quads {
				add_face(md, quad_position(axis, slice, quad.start), dir_pos, quad.size)
			}
		}
	}

	for f, dir in md.faces {
		md.counts[dir] = u32(len(f))
	}
}


@(private = "file")
add_face :: #force_inline proc(
	md: ^Mesh_Data,
	pos: u.Vec3i,
	fd: u.Direction,
	size: u.Vec2i,
	type: u8 = 0,
) {
	size := size
	// match the shaders axis_u/axis_v for these directions
	if fd == .NegX || fd == .PosY || fd == .NegZ {
		size = {size.y, size.x}
	}
	append(&md.faces[fd], face_make(pos, size, type))
}

Chunk_Meshed :: struct {
	counts:          [u.Direction]u32,
	faces:           []Face,
	coord:           u.Vec3i,
	meshed_revision: u32,
}

Task :: struct {
	job:   ^Mesh_Job,
	chunk: ^w.Chunk,
}

Chunk_Mesher :: struct($N: u32) {
	threads:   [N]^thread.Thread,
	td:        Thread_Data,
	in_flight: u32,
	buried:    [dynamic]Chunk_Meshed,
	tasks:     [dynamic]Task,
}

Thread_Data :: struct {
	to_mesh:   chan.Chan(^Mesh_Job),
	meshed:    chan.Chan(Chunk_Meshed),
	allocator: runtime.Allocator,
}

chunk_mesher_init :: proc(cm: ^Chunk_Mesher($N)) {
	cm.buried = make([dynamic]Chunk_Meshed)
	cm.tasks = make([dynamic]Task)
	cm.td.to_mesh, _ = chan.create_buffered(chan.Chan(^Mesh_Job), 1024, context.allocator)
	cm.td.meshed, _ = chan.create_buffered(
		chan.Chan(Chunk_Meshed),
		MAX_IN_FLIGHT,
		context.allocator,
	)
	cm.td.allocator = context.allocator
	for &t in cm.threads {
		t = thread.create(meshing_worker)
		t.data = &cm.td
		thread.start(t)
	}
}

chunk_mesher_deinit :: proc(cm: ^Chunk_Mesher($N)) {
	chan.close(cm.td.to_mesh)
	for &t in cm.threads do thread.destroy(t)
	for res in chan.try_recv(cm.td.meshed) do delete(res.faces)
	chan.close(cm.td.meshed)
	chan.destroy(cm.td.to_mesh)
	chan.destroy(cm.td.meshed)
	delete(cm.buried)
	delete(cm.tasks)
}

// TODO: make it more explicit which chunks to delete

chunk_mesher_update :: proc(cm: ^Chunk_Mesher($N), world: ^w.World, pos: u.Vec3i) {
	for coord, chunk in world.chunks {
		if !w.chunk_is_dirty(chunk) || chunk.meshing do continue
		neighbors := w.world_neighbors_of(world, coord)

		if w.chunk_is_buried(chunk, neighbors) {
			append(&cm.buried, Chunk_Meshed{coord = coord, meshed_revision = chunk.revision})
			chunk.meshed_revision = chunk.revision
			continue
		}
		append(&cm.tasks, Task{job = mesh_job_new(chunk, neighbors), chunk = chunk})
	}

	cam_pos := pos
	slice.sort_by_cmp_with_data(cm.tasks[:], proc(a, b: Task, udata: rawptr) -> slice.Ordering {
			camera_pos := (^u.Vec3i)(udata)^

			a_to_cam := w.chunk_to_world(a.job.chunk.grid_pos) - camera_pos
			b_to_cam := w.chunk_to_world(b.job.chunk.grid_pos) - camera_pos

			a_dist_2 := ln.dot(a_to_cam, a_to_cam)
			b_dist_2 := ln.dot(b_to_cam, b_to_cam)

			if a_dist_2 < b_dist_2 {
				return .Greater
			}
			if a_dist_2 > b_dist_2 {
				return .Less
			}
			return .Equal
		}, &cam_pos)

	for t in pop_safe(&cm.tasks) {
		if cm.in_flight < MAX_IN_FLIGHT && chan.try_send(cm.td.to_mesh, t.job) {
			t.chunk.meshing = true
			cm.in_flight += 1
		} else {
			free(t.job)
		}
	}
}

chunk_mesher_drain :: proc(cm: ^Chunk_Mesher($N), world: ^w.World) -> []Chunk_Meshed {
	result := make([dynamic]Chunk_Meshed, context.temp_allocator)

	for m in chan.try_recv(cm.td.meshed) {
		cm.in_flight -= 1

		chunk := w.world_get_chunk_ptr(world, m.coord)
		if chunk != nil do chunk.meshing = false

		if chunk == nil || chunk.revision != m.meshed_revision {
			delete(m.faces)
			continue
		}

		chunk.meshed_revision = m.meshed_revision
		append(&result, m)
	}

	append(&result, ..cm.buried[:])
	clear(&cm.buried)

	return result[:]
}

@(private = "file")
meshing_worker :: proc(th: ^thread.Thread) {
	u.spall_thread_init()
	defer u.spall_thread_deinit()

	td := (^Thread_Data)(th.data)
	context.allocator = td.allocator
	md: Mesh_Data
	mesh_data_init(&md)
	defer mesh_data_deinit(md)
	start := time.now()
	for job in chan.recv(td.to_mesh) {
		mesh_data_clear(&md)
		start = time.now()
		mesh_chunk(job, &md)
		fmt.println("Meshing chunk took:", time.since(start))
		chan.send(
			td.meshed,
			Chunk_Meshed {
				counts = md.counts,
				faces = mesh_data_get_faces(&md),
				coord = job.chunk.grid_pos,
				meshed_revision = job.chunk.revision,
			},
		)
		free(job)
	}
}
