package world

import u "../../utils"
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/noise"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"

WorldGen :: struct {
	seed:        u32,
	base_height: f32, // average terrain height in voxels
	amplitude:   f32, // +/- variation around base_height
	frequency:   f32, // horizontal feature size: smaller = broader hills
	octaves:     int,
}

worldgen_default :: proc(seed: u32) -> WorldGen {
	return {seed = seed, base_height = 31, amplitude = 32, frequency = 0.02, octaves = 4}
}

// Integer hash -> [0, 1)
@(private = "file")
hash2 :: proc(x, y: i32, seed: u32) -> f32 {
	h := u32(x) * 374761393 + u32(y) * 668265263 + seed * 2246822519
	h = (h ~ (h >> 13)) * 1274126177
	h ~= h >> 16
	return f32(h & 0xFFFFFF) / f32(0x1000000)
}

@(private = "file")
smooth :: #force_inline proc(t: f32) -> f32 {
	return t * t * (3 - 2 * t)
}

// Smoothly interpolated lattice noise, [0, 1)
@(private = "file")
value_noise2 :: proc(x, y: f32, seed: u32) -> f32 {
	fx, fy := math.floor(x), math.floor(y)
	xi, yi := i32(fx), i32(fy)
	tx, ty := smooth(x - fx), smooth(y - fy)

	a := hash2(xi, yi, seed)
	b := hash2(xi + 1, yi, seed)
	c := hash2(xi, yi + 1, seed)
	d := hash2(xi + 1, yi + 1, seed)

	return math.lerp(math.lerp(a, b, tx), math.lerp(c, d, tx), ty)
}

// Fractal noise, roughly [-1, 1]
@(private = "file")
fbm2 :: proc(g: WorldGen, x, z: f32) -> f32 {
	sum, amp, freq, norm: f32 = 0, 1, g.frequency, 0
	for i in 0 ..< g.octaves {
		sum += (value_noise2(x * freq, z * freq, g.seed + u32(i) * 1013) * 2 - 1) * amp
		norm += amp
		amp *= 0.5
		freq *= 2
	}
	return sum / norm
}

worldgen_height :: proc(g: WorldGen, wx, wz: int) -> int {
	n := fbm2(g, f32(wx), f32(wz))
	return int(math.floor(g.base_height + n * g.amplitude))
}

// Fills one chunk. Doesn't allocate the chunk if it would be empty.
worldgen_chunk :: proc(g: WorldGen, cpos: u.Vec3i) -> (c: Chunk) {
	T :: type_of(cpos.x)

	ox, oy, oz := int(cpos.x) * CHUNK_SIZE, int(cpos.y) * CHUNK_SIZE, int(cpos.z) * CHUNK_SIZE

	// Highest local y to fill per column (-1 = nothing)
	tops: [CHUNK_SIZE * CHUNK_SIZE]int
	any_solid := false

	for lz in 0 ..< CHUNK_SIZE do for lx in 0 ..< CHUNK_SIZE {
		h := worldgen_height(g, ox + lx, oz + lz)
		top := min(h - oy, CHUNK_SIZE - 1)
		tops[lx + lz * CHUNK_SIZE] = top
		if top >= 0 do any_solid = true
	}

	if !any_solid do return

	for lz in 0 ..< CHUNK_SIZE do for lx in 0 ..< CHUNK_SIZE {
		top := tops[lx + lz * CHUNK_SIZE]
		for ly in 0 ..= top {
			idx := chunk_idx({T(lx), T(ly), T(lz)})
			type := Voxel_Type.Grass if idx % 2 == 0 else .Sand
			c.voxels[idx / 32] |= u32(1) << (idx % 32)
			byte_idx := idx / 2
			if idx % 2 == 0 {
				c.color_indices[byte_idx] = (c.color_indices[byte_idx] & 0xF0) | (u8(type) & 0x0F)
			} else {
				c.color_indices[byte_idx] = (c.color_indices[byte_idx] & 0x0F) | ((u8(type) & 0x0F) << 4)
			}
		}
	}

	for v in c.voxels do c.solid_count += u32(intrinsics.count_ones(v))

	// c.revision += 1 // once, not per voxel
	return
}

// Inclusive chunk-coordinate bounds
worldgen_area :: proc(
	g: WorldGen,
	w: ^World,
	thread_pool: ^thread.Pool,
	min_chunk, max_chunk: u.Vec3i,
) {
	chunks_to_gen := make([dynamic]u.Vec3i, context.temp_allocator)
	for z in min_chunk.z ..= max_chunk.z do for y in min_chunk.y ..= max_chunk.y do for x in min_chunk.x ..= max_chunk.x {
		append(&chunks_to_gen, u.Vec3i{x, y, z})
	}
	if len(chunks_to_gen) == 0 do return
	fmt.printfln("Generating %d chunks", len(chunks_to_gen))

	Task_Data :: struct {
		world_gen: WorldGen,
		cpos:      u.Vec3i,
		chunk:     Chunk,
		wg:        ^sync.Wait_Group,
	}

	task_datas := make([]Task_Data, len(chunks_to_gen), context.temp_allocator)
	wg: sync.Wait_Group
	sync.wait_group_add(&wg, len(chunks_to_gen))

	start := time.now()
	for cpos, i in chunks_to_gen {
		td := &task_datas[i]
		td^ = {
			world_gen = g,
			cpos      = cpos,
			wg        = &wg,
		}

		thread.pool_add_task(thread_pool, context.allocator, proc(task: thread.Task) {
				data := cast(^Task_Data)task.data
				defer sync.wait_group_done(data.wg)

				data.chunk = worldgen_chunk(data.world_gen, data.cpos)
			}, td, i)
	}
	sync.wait_group_wait(&wg)
	fmt.printfln("Generating took: %v", time.since(start))

	for _ in thread.pool_pop_done(thread_pool) {}

	start = time.now()
	for &td in task_datas {
		chunk := world_get_or_create_chunk(w, td.cpos)
		mem.copy_non_overlapping(chunk, &td.chunk, int(offset_of(Chunk, grid_pos)))
		chunk.revision += 1
	}
	fmt.printfln("Adding chunks to world took: %v", time.since(start))
}
