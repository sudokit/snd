package gfx

import "base:runtime"
import "core:log"
import sdl "vendor:sdl3"

import u "../../utils"

Window_Error :: enum {
	None,
	SDL_Init,
	Window_Creation,
}

@(private = "file")
window_logger :: proc "c" (
	userdata: rawptr,
	category: sdl.LogCategory,
	priority: sdl.LogPriority,
	message: cstring,
) {
	context = runtime.default_context()
	context.logger = (^log.Logger)(userdata)^
	level: log.Level
	switch priority {
	case .CRITICAL:
		level = .Fatal
	case .WARN:
		level = .Warning
	case .ERROR, .INVALID:
		level = .Error
	case .TRACE, .VERBOSE, .DEBUG:
		level = .Debug
	case .INFO:
		level = .Info
	}
	log.logf(level, "SDL[%s]: %s", category, message)
}

window_create :: proc(
	width: i32,
	height: i32,
	logger: ^log.Logger,
	title: cstring = "Total",
) -> (
	^sdl.Window,
	Window_Error,
) {
	sdl.SetLogPriorities(.VERBOSE when ODIN_DEBUG else .INFO)
	sdl.SetLogOutputFunction(window_logger, logger)
	if !sdl.Init({.VIDEO}) {return nil, .SDL_Init}

	win := sdl.CreateWindow(title, width, height, {.VULKAN, .RESIZABLE})
	if win == nil {
		return nil, .Window_Creation
	}

	return win, .None
}

window_destroy :: proc(w: ^sdl.Window) {
	sdl.DestroyWindow(w)
	sdl.Quit()
}

window_get_size :: proc(w: ^sdl.Window) -> (size: u.Vec2i) {
	sdl.GetWindowSize(w, &size.x, &size.y)
	return
}

window_was_resized :: proc(w: ^sdl.Window, old_size: u.Vec2i) -> (bool, u.Vec2i) {
	win_size := window_get_size(w)
	return old_size != win_size, win_size
}

window_is_minimized :: proc(w: ^sdl.Window) -> bool {
	win_size := window_get_size(w)
	return .MINIMIZED in sdl.GetWindowFlags(w) || (win_size.x <= 0 || win_size.y <= 0)

}
