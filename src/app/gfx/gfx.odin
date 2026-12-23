package gfx

import "core:fmt"
import "core:log"

import sdl "vendor:sdl3"

import gpu "shared:no_gfx_api/gpu"

import u "../../utils"

FRAMES_IN_FLIGHT :: #config(FRAMES_IN_FLIGHT, 3)

Gfx_Error :: enum {
	None,
	Gpu_Init,
}

Gfx :: struct {
	frame:         struct {
		frames:    [FRAMES_IN_FLIGHT]Frame_Data,
		next:      u64,
		semaphore: gpu.Semaphore,
	},
	resize_needed: bool,
}

gfx_create :: proc(window: ^sdl.Window) -> (gfx: Gfx, err: Gfx_Error) {
	if !gpu.init(ODIN_DEBUG, ODIN_DEBUG) do return {}, .Gpu_Init
	gpu.swapchain_create_from_sdl(window, FRAMES_IN_FLIGHT, present_mode = .Auto_No_VSync)

	for &f in gfx.frame.frames {
		f.arena = gpu.arena_create()
	}
	gfx.frame.next = 1
	gfx.frame.semaphore = gpu.semaphore_create()

	return gfx, .None
}

gfx_destroy :: proc(gfx: ^Gfx) {
	for &f in gfx.frame.frames {
		gpu.arena_destroy(&f.arena)
	}
	gpu.semaphore_destroy(gfx.frame.semaphore)
	gpu.cleanup()
}

gfx_resize :: proc(gfx: ^Gfx, new_size: u.Vec2i) {
	// gpu.queue_wait_idle(.Main)
	gpu.swapchain_resize(cast([2]u32)new_size)
	gfx.resize_needed = false
}
