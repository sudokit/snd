package stats

import u "../../utils"

Stats :: struct {
	app:          App_Stats,
	render_stats: Renderer_Stats,
	cm_stats:     Chunk_Mesher_Stats,
	world_stats:  World_Stats,
}

@(private)
ROLLING_WINDOW_SIZE :: 256

App_Stats :: struct {
	dt, fps:                 f32,
	average_dt, average_fps: f32,
	past_fps, past_dt:       Rolling_Stats(ROLLING_WINDOW_SIZE),
}

Renderer_Stats :: struct {
	faces:                i32,
	chunk_meshes:         i32,
	drawn_chunk_meshes:   i32,
	freeable_items:       i32,
	uploaded_meshes:      i32,
	chunks_mem_allocated: f32 `mem:"auto"`,
	chunks_mem_used:      f32 `mem:"auto"`,
	draw_calls:           i32,
}

Chunk_Mesher_Stats :: struct {}

World_Stats :: struct {
	chunks:               i32,
	world_min, world_max: u.Vec3i,
}
