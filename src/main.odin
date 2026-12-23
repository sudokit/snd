package main

import "base:runtime"
import "core:debug/trace"
import "core:fmt"
import "core:log"
import "core:prof/spall"
import "core:sync"
import "core:time"

import "./app"
import "./utils"

main :: proc() {
	track: trace.Tracking_Allocator
	trace.tracking_allocator_init(&track, context.allocator)
	context.allocator = trace.tracking_allocator(&track)
	defer trace.tracking_allocator_destroy(&track)
	defer trace.tracking_allocator_print_results(&track)

	context.logger = log.create_console_logger(
		lowest = .Debug,
		opt = {.Level, .Time, .Line, .Procedure, .Terminal_Color, .Thread_Id},
	)
	defer log.destroy_console_logger(context.logger)

	defer app.app_deinit()
	if !app.app_init() {
		fmt.eprintfln("Failed to init app")
		return
	}
	prev := time.tick_now()
	for {
		current := time.tick_now()
		app.app_frame(f32(time.duration_seconds(time.tick_diff(prev, current)))) or_break
		prev = current
		free_all(context.temp_allocator)
	}
}
