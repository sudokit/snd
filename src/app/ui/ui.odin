package ui

import sdl "vendor:sdl3"

import "shared:no_gfx_api/gpu"
import im "shared:odin-imgui"
import im_gpu "shared:odin-imgui/imgui_impl_nogfx"
import im_sdl "shared:odin-imgui/imgui_impl_sdl3"

import "../gfx"

ui_init :: proc(
	w: ^sdl.Window,
	desc_pool: ^gpu.Descriptor_Pool,
	frame_sem: ^gpu.Semaphore,
	frame_number: ^u64,
) -> (
	ok: bool = true,
) {
	im.CHECKVERSION()
	im.CreateContext()
	io := im.GetIO()
	io.ConfigFlags += {.NavEnableKeyboard}
	size := gfx.window_get_size(w)
	io.DisplaySize = cast([2]f32)size

	ok &= im_sdl.InitForVulkan(w)
	ok &= im_gpu.init(
		{frames_in_flight = gfx.FRAMES_IN_FLIGHT},
		desc_pool,
		frame_sem,
		frame_number,
	)

	return ok
}

ui_deinit :: proc() {
	im_gpu.shutdown()
	im_sdl.Shutdown()
	im.DestroyContext()
}

ui_wants_mouse :: #force_inline proc() -> bool {io := im.GetIO(); return io.WantCaptureMouse}
ui_wants_keyboard :: #force_inline proc() -> bool {io := im.GetIO(); return io.WantCaptureKeyboard}

ui_handle_events :: #force_inline proc(ev: ^sdl.Event) {im_sdl.ProcessEvent(ev)}

ui_new_frame :: proc() {
	im_gpu.new_frame()
	im_sdl.NewFrame()
	im.NewFrame()
}

ui_end_frame :: proc() {
	im.Render()
}

ui_gen_draw_commands :: proc(cmd_buf: gpu.Command_Buffer) -> (dd: ^im.DrawData) {
	dd = im.GetDrawData()
	im_gpu.handle_textures(dd, cmd_buf)
	return dd
}

ui_draw :: proc(
	cmd_buf: gpu.Command_Buffer,
	desc_pool: ^gpu.Descriptor_Pool,
	draw_data: ^im.DrawData,
) {
	if draw_data == nil || draw_data.CmdLists.Size <= 0 do return
	gpu.cmd_set_desc_heap(cmd_buf, desc_pool)
	im_gpu.render_draw_data(draw_data, cmd_buf)
}
