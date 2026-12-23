package main

import "base:runtime"
import "core:debug/trace"
import "core:fmt"
import "core:log"
import "core:prof/spall"
import "core:sync"
import "core:time"

import "./app"

SPALL :: false

when SPALL {
	spall_ctx: spall.Context
	@(thread_local)
	spall_buffer: spall.Buffer
}

main :: proc() {
	when SPALL {
		spall_ctx = spall.context_create("trace_test.spall")
		defer spall.context_destroy(&spall_ctx)

		buffer_backing := make([]u8, spall.BUFFER_DEFAULT_SIZE)
		defer delete(buffer_backing)

		spall_buffer = spall.buffer_create(buffer_backing, u32(sync.current_thread_id()))
		defer spall.buffer_destroy(&spall_ctx, &spall_buffer)
	}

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

when SPALL {
	@(instrumentation_enter)
	spall_enter :: proc "contextless" (
		proc_address, call_site_return_address: rawptr,
		loc: runtime.Source_Code_Location,
	) {
		spall._buffer_begin(&spall_ctx, &spall_buffer, "", "", loc)
	}

	@(instrumentation_exit)
	spall_exit :: proc "contextless" (
		proc_address, call_site_return_address: rawptr,
		loc: runtime.Source_Code_Location,
	) {
		spall._buffer_end(&spall_ctx, &spall_buffer)
	}
}
