package world

import "core:slice"

import "shared:no_gfx_api/gpu"

import u "../../utils"

Voxel_Type :: enum {
	Grass,
	Dirt,
	Sand,
}
#assert(len(Voxel_Type) <= 15)

@(rodata)
color_palette := [Voxel_Type][3]u8 {
	.Grass = {101, 125, 61},
	.Dirt  = {121, 80, 55},
	.Sand  = {185, 154, 98},
}

upload_colors :: proc(arena: ^gpu.Arena) -> (colors: gpu.slice_t(u.Vec3)) {
	cols: [len(Voxel_Type)]u.Vec3
	for i in 0 ..< len(cols) do cols[i] = cast(u.Vec3)(color_palette[Voxel_Type(i)]) / 255
	colors = gpu.mem_alloc(u.Vec3, len(color_palette), .GPU)

	colors_staging := gpu.arena_alloc(arena, u.Vec3, len(color_palette))
	copy(colors_staging.cpu, cols[:])

	upload_cmd_buf := gpu.commands_begin(.Main)
	gpu.cmd_mem_copy(upload_cmd_buf, colors, colors_staging)
	gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All, {})
	gpu.queue_submit(.Main, {upload_cmd_buf})

	return
}
