package utils

import "base:runtime"

import "core:prof/spall"
import "core:sync"

SPALL :: #config(SPALL, false)
SPALL_AUTO :: true

when SPALL {
	spall_ctx: spall.Context
	@(thread_local)
	spall_buffer: spall.Buffer
	@(thread_local)
	spall_backing: []u8
}

spall_init :: proc() {
	when SPALL {
		spall_ctx = spall.context_create("trace_test.spall")
	}
}

spall_deinit :: proc() {
	when SPALL {
		spall.context_destroy(&spall_ctx)
	}
}

spall_thread_init :: proc() {
	when SPALL {
		spall_backing = make([]u8, spall.BUFFER_DEFAULT_SIZE)

		spall_buffer = spall.buffer_create(spall_backing, u32(sync.current_thread_id()))
	}
}

spall_thread_deinit :: proc() {
	when SPALL {
		spall.buffer_destroy(&spall_ctx, &spall_buffer)
		delete(spall_backing)
	}
}

spall_scoped :: #force_inline proc(name: string, args := "", location := #caller_location) {
	when SPALL && !SPALL_AUTO {
		spall.SCOPED_EVENT(&spall_ctx, &spall_buffer, name, args, location)
	}
}

when SPALL && SPALL_AUTO {
	@(private = "file", instrumentation_enter)
	spall_enter :: proc "contextless" (
		proc_address, call_site_return_address: rawptr,
		loc: runtime.Source_Code_Location,
	) {
		spall._buffer_begin(&spall_ctx, &spall_buffer, "", "", loc)
	}

	@(private = "file", instrumentation_exit)
	spall_exit :: proc "contextless" (
		proc_address, call_site_return_address: rawptr,
		loc: runtime.Source_Code_Location,
	) {
		spall._buffer_end(&spall_ctx, &spall_buffer)
	}
}
