package stats

import u "../../utils"

Stats :: struct {
	app:                App_Stats,
	chunk_render_stats: Chunk_Renderer_Stats,
	debug_render_stats: Debug_Renderer_Stats,
	cm_stats:           Chunk_Mesher_Stats,
	world_stats:        World_Stats,
}

@(private)
ROLLING_WINDOW_SIZE :: 256

App_Stats :: struct {
	dt, fps:                 f32,
	average_dt, average_fps: f32,
	past_fps, past_dt:       Rolling_Stats(ROLLING_WINDOW_SIZE),
}

Render_Stats :: struct {
	mem_allocated: f32 `mem:"auto"`,
	mem_used:      f32 `mem:"auto"`,
	draw_calls:    i32,
}

Chunk_Renderer_Stats :: struct {
	faces:              i32,
	chunk_meshes:       i32,
	drawn_chunk_meshes: i32,
	freeable_items:     i32,
	uploaded_meshes:    i32,
	using _:            Render_Stats,
}

Debug_Renderer_Stats :: struct {
	lines:     i32,
	lines_cap: i32,
	using _:   Render_Stats,
}

Chunk_Mesher_Stats :: struct {}

World_Stats :: struct {
	chunks:               i32,
	world_min, world_max: u.Vec3i,
}
