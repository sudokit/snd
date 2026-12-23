package gfx

import gpu "shared:no_gfx_api/gpu"

Frame_Data :: struct {
	arena: gpu.Arena,
}

Frame :: struct {
	data:          ^Frame_Data,
	cmd_buf:       gpu.Command_Buffer,
	swapchain_tex: gpu.Texture,
}

gfx_get_frame_data :: #force_inline proc(gfx: ^Gfx) -> ^Frame_Data {
	return &gfx.frame.frames[gfx.frame.next % FRAMES_IN_FLIGHT]
}

gfx_frame_begin :: proc(gfx: ^Gfx) -> (f: Frame, ok: bool) {
	if gfx.resize_needed do return {}, false
	if gfx.frame.next > FRAMES_IN_FLIGHT do gpu.semaphore_wait(gfx.frame.semaphore, gfx.frame.next - FRAMES_IN_FLIGHT)

	f.swapchain_tex = gpu.swapchain_acquire_next()
	if f.swapchain_tex == {} {
		gfx.resize_needed = true
		return {}, false
	}
	f.data = gfx_get_frame_data(gfx)
	f.cmd_buf = gpu.commands_begin(.Main)

	return f, true
}

gfx_frame_end :: proc(gfx: ^Gfx, f: Frame) {
	gpu.cmd_add_signal_semaphore(f.cmd_buf, gfx.frame.semaphore, gfx.frame.next)
	gpu.queue_submit(.Main, {f.cmd_buf})

	gpu.swapchain_present(.Main, gfx.frame.semaphore, gfx.frame.next)
	gfx.frame.next += 1
	gpu.arena_free_all(&f.data.arena)
}
