package renderer

import "core:log"
import ln "core:math/linalg"

import "shared:no_gfx_api/gpu"

import u "../../utils"
import "../gfx"
import s "../stats"

// one persistent instance buffer, draw_* just recopies data to it
// count resets every frame so every draw "flushes" lines

Line :: struct {
	start_end: [2]u.Vec3,
	color:     u.Vec3,
}

Debug_Renderer_Free_Item :: struct {
	resource:  gpu.gpuptr,
	frame_idx: u64,
}

Debug_Renderer :: struct {
	// gets resized as needed
	instance_buffer: gpu.slice_t(Line),
	// gets flushed each frame
	lines:           [dynamic]Line,
	// how many lines currently added
	count:           u32,
	capacity:        u32,
	frees:           [dynamic]Debug_Renderer_Free_Item,
	frame_sem:       gpu.Semaphore,
	shader:          ^gfx.Shader_Graphics,
	stats:           s.Debug_Renderer_Stats,
	cam:             ^u.Camera,
}

@(private = "file")
LINES_STARTING_CAPACITY :: 4096

debug_renderer_init :: proc(
	dr: ^Debug_Renderer,
	ss: ^gfx.Shader_Session,
	frame_sem: gpu.Semaphore,
) {
	dr.frame_sem = frame_sem
	dr.lines = make([dynamic]Line)
	dr.frees = make([dynamic]Debug_Renderer_Free_Item)
	dr.capacity = LINES_STARTING_CAPACITY
	dr.stats.mem_allocated = LINES_STARTING_CAPACITY * size_of(Line)
	dr.stats.lines_cap = i32(dr.capacity)
	dr.instance_buffer = gpu.mem_alloc(Line, dr.capacity, .GPU)

	dr.shader = gfx.shaders_register_graphics(ss, "line", "line.nosl", "pip")
}

debug_renderer_deinit :: proc(dr: ^Debug_Renderer) {
	gpu.mem_free(dr.instance_buffer)
	for i in pop_safe(&dr.frees) do gpu.mem_free_raw(i.resource)
	delete(dr.frees)
	delete(dr.lines)
}

// updates instance buffer with fresh data
debug_renderer_update :: proc(dr: ^Debug_Renderer, arena: ^gpu.Arena, frame_idx: u64) {
	#reverse for item, i in dr.frees do if gpu.semaphore_get_value(dr.frame_sem) >= item.frame_idx {
		gpu.mem_free_raw(item.resource)
		unordered_remove(&dr.frees, i)
	}

	dr.count = u32(len(dr.lines))

	dr.stats.lines = i32(dr.count)
	dr.stats.lines_cap = i32(dr.capacity)
	dr.stats.mem_allocated = f32(dr.capacity * size_of(Line))
	dr.stats.mem_used = f32(dr.count * size_of(Line))

	if dr.count == 0 do return

	grow := dr.count > dr.capacity
	shrink := dr.capacity > LINES_STARTING_CAPACITY && dr.count < dr.capacity / 4

	if grow || shrink {
		new_size := max(dr.count * 2, LINES_STARTING_CAPACITY)

		if grow {
			new_size = max(dr.count, dr.capacity * 2, LINES_STARTING_CAPACITY)
		}

		append(
			&dr.frees,
			Debug_Renderer_Free_Item{frame_idx = frame_idx, resource = dr.instance_buffer.gpu},
		)

		dr.instance_buffer = gpu.mem_alloc(Line, new_size, .GPU)
		dr.capacity = new_size
	}

	staging := gpu.arena_alloc(arena, Line, dr.count)

	write_idx := 0
	for l in pop_safe(&dr.lines) {
		staging.cpu[write_idx] = l
		write_idx += 1
	}

	cmd := gpu.commands_begin(.Main)
	gpu.cmd_barrier(cmd, .All, .Transfer, {})
	gpu.cmd_mem_copy(cmd, dr.instance_buffer, staging)
	gpu.cmd_barrier(cmd, .Transfer, .All, {})
	gpu.queue_submit(.Main, {cmd})
}

// restores original depth state
debug_renderer_draw :: proc(
	dr: ^Debug_Renderer,
	cmd_buf: gpu.Command_Buffer,
	arena: ^gpu.Arena,
	original_depth_state: gpu.Depth_State,
	vp: [16]f32,
	cam_pos: u.Vec3,
	line_width := f32(1),
) {
	dr.stats.draw_calls = 0
	if dr.count == 0 do return

	if dr.shader.state != .Compiled {
		log.warnf("Outline shader is not compiled/is invalid")
		return
	}
	gpu.cmd_set_shaders(cmd_buf, dr.shader.gpu_shaders[.Vertex], dr.shader.gpu_shaders[.Fragment])

	gpu.cmd_set_depth_state(cmd_buf, {compare = .Less_Equal, mode = {.Read}})
	defer gpu.cmd_set_depth_state(cmd_buf, original_depth_state)

	gpu.cmd_set_raster_state(
		cmd_buf,
		{cull_mode = .None, polygon_mode = .Fill, topology = .Line_List, line_width = line_width},
	)

	Data :: struct {
		vp:         [16]f32,
		cam_pos:    u.Vec3,
		line_width: f32,
		lines:      rawptr,
	}
	data := gpu.arena_alloc(arena, Data)
	data.cpu^ = {
		lines      = dr.instance_buffer.ptr,
		cam_pos    = cam_pos,
		line_width = line_width,
		vp         = vp,
	}
	gpu.cmd_draw(cmd_buf, data, {}, 2, dr.count)
	dr.stats.draw_calls += 1
}

debug_renderer_draw_line :: proc(dr: ^Debug_Renderer, start, end: u.Vec3, color := u.Vec3(1)) {
	append(&dr.lines, Line{start_end = {start, end}, color = color})
}

debug_renderer_draw_box :: proc(dr: ^Debug_Renderer, min, max: u.Vec3, color := u.Vec3(1)) {
	corner :: #force_inline proc(i: int, min, max: u.Vec3) -> u.Vec3 {
		return {
			max.x if i & 1 != 0 else min.x,
			max.y if i & 2 != 0 else min.y,
			max.z if i & 4 != 0 else min.z,
		}
	}

	for i in 0 ..< 8 do for bit in ([3]int{1, 2, 4}) {
		if i & bit == 0 do debug_renderer_draw_line(dr, corner(i, min, max), corner(i | bit, min, max), color)
	}
}
