package app

import "base:intrinsics"
import "core:fmt"
import "core:log"
import "core:math"
import ln "core:math/linalg"
import "core:math/rand"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:thread"
import "core:time"

import sdl "vendor:sdl3"

import "shared:no_gfx_api/gpu"
import im "shared:odin-imgui"

import u "../utils"
import "./gfx"
import m "./meshing"
import r "./renderer"
import s "./stats"
import "./ui"
import w "./world"

Shaders :: enum {
	G_Basic,
	G_Chunk,
}

Vertex :: struct {
	pos, color: u.Vec3,
}

App :: struct {
	shaders:        gfx.Shader_Session(Shaders),
	window:         struct {
		#subtype handle: ^sdl.Window,
		size:            u.Vec2i,
	},
	graphics:       gfx.Gfx,
	shader_watcher: u.File_Watcher(gfx.Shader_Variant, gfx.Shader_Session(Shaders)),
	camera:         struct {
		using camera: u.Camera,
		mouse_locked: bool,
		ignore_next:  bool,
		block_pos:    u.Vec3,
	},
	desc_pool:      gpu.Descriptor_Pool,
	depth:          struct {
		info: gpu.Texture_Info,
		tex:  gpu.Texture,
	},
	cube:           struct {
		vertices: gpu.slice_t(Vertex),
		indices:  gpu.slice_t(u32),
	},
	world:          w.World,
	renderer:       r.Renderer,
	thread_pool:    thread.Pool,
	app_stats:      s.App_Stats,
	color_palette:  gpu.slice_t(u.Vec3),
	chunk_mesher:   m.Chunk_Mesher(5),
}

ga: ^App

app_init :: proc() -> bool {
	ga = new(App)
	ctx := context

	thread.pool_init(&ga.thread_pool, context.allocator, os.get_processor_core_count() - 2)
	thread.pool_start(&ga.thread_pool)

	w.world_init(&ga.world)
	g := w.worldgen_default(u32(time.read_cycle_counter()))
	// g := w.worldgen_default(1337)
	WORLD_SIZE :: 12
	DEPTH :: 1
	w.worldgen_area(
		g,
		&ga.world,
		&ga.thread_pool,
		-{WORLD_SIZE, DEPTH, WORLD_SIZE},
		{WORLD_SIZE, DEPTH, WORLD_SIZE},
	)

	u.spall_init()
	u.spall_thread_init()

	ga.window.size = {800, 600}
	window_err: gfx.Window_Error
	if ga.window.handle, window_err = gfx.window_create(
		ga.window.size.x,
		ga.window.size.y,
		&ctx.logger,
		"leijjuva",
	); window_err != nil {
		log.errorf("Failed to create a window: %v", window_err)
		return false
	}

	if gfx_error := gfx.gfx_init(&ga.graphics, ga.window); gfx_error != nil {
		log.errorf("Failed to create a gfx context: %v", gfx_error)
		return false
	}

	if !gfx.shaders_init("shaders", Shaders, &ga.shaders) {
		log.errorf("failed to initialize shader session")
		return false
	}

	gfx.shaders_register_graphics(&ga.shaders, .G_Basic, "shader.nosl", "sample")
	gfx.shaders_register_graphics(&ga.shaders, .G_Chunk, "chunk_shader.nosl", "pip")

	gfx.shaders_compile_all(&ga.shaders) or_return

	add_shader_watcher()

	// copy cube to gpu
	arena := gpu.arena_create()
	defer {gpu.wait_idle(); gpu.arena_destroy(&arena)}

	vertices := []Vertex {
		// Front face (red)
		{{-0.5, -0.5, 0.5}, {1.0, 0.0, 0.0}},
		{{0.5, -0.5, 0.5}, {1.0, 0.0, 0.0}},
		{{0.5, 0.5, 0.5}, {1.0, 0.0, 0.0}},
		{{-0.5, 0.5, 0.5}, {1.0, 0.0, 0.0}},

		// Back face (green)
		{{-0.5, -0.5, -0.5}, {0.0, 1.0, 0.0}},
		{{0.5, -0.5, -0.5}, {0.0, 1.0, 0.0}},
		{{0.5, 0.5, -0.5}, {0.0, 1.0, 0.0}},
		{{-0.5, 0.5, -0.5}, {0.0, 1.0, 0.0}},
	}
	
	// odinfmt: disable
	indices := []u32 {
		// Front
	    0, 1, 2, 2, 3, 0,
	    // Back
	    5, 4, 7, 7, 6, 5,
	    // Left
	    4, 0, 3, 3, 7, 4,
	    // Right
	    1, 5, 6, 6, 2, 1,
	    // Top
	    3, 2, 6, 6, 7, 3,
	    // Bottom
	    4, 5, 1, 1, 0, 4
	}
	// odinfmt: enable

	verts_staging := gpu.arena_alloc(&arena, Vertex, len(vertices))
	indices_staging := gpu.arena_alloc(&arena, u32, len(indices))
	copy(verts_staging.cpu, vertices)
	copy(indices_staging.cpu, indices)

	ga.cube.vertices = gpu.mem_alloc(Vertex, len(vertices), .GPU)
	ga.cube.indices = gpu.mem_alloc(u32, len(indices), .GPU)

	upload_cmd_buf := gpu.commands_begin(.Main)
	gpu.cmd_mem_copy(upload_cmd_buf, ga.cube.vertices, verts_staging)
	gpu.cmd_mem_copy(upload_cmd_buf, ga.cube.indices, indices_staging)
	gpu.cmd_barrier(upload_cmd_buf, .Transfer, .All, {})
	gpu.queue_submit(.Main, {upload_cmd_buf})

	ga.depth.info = {
		dimensions = {u32(ga.window.size.x), u32(ga.window.size.y), 1},
		format     = .D32_Float,
		usage      = {.Depth_Stencil_Attachment},
	}
	ga.depth.tex = gpu.texture_alloc_and_create(ga.depth.info)

	ga.camera.camera = u.camera_new(pos = {0, 64, 0}, mouse_sens = 0.25)
	u.camera_update_aspect(&ga.camera, cast([2]f32)ga.window.size)

	ga.desc_pool = gpu.descriptor_pool_create()
	ui.ui_init(&ga.window, &ga.desc_pool, &ga.graphics.frame.semaphore, &ga.graphics.frame.next)

	// w.chunk_set_voxel(chunk, 0, true)
	// w.chunk_fill(w.world_get_or_create_chunk(&ga.world, 0), true, .Sand)
	// w.chunk_fill(w.world_get_or_create_chunk(&ga.world, {0, 1, 0}), true, .Sand)
	// w.chunk_fill(w.world_get_or_create_chunk(&ga.world, {1, 0, 0}), true, .Sand)
	r.renderer_init(&ga.renderer, ga.graphics.frame.semaphore)

	ga.color_palette = w.upload_colors(&arena)

	m.chunk_mesher_init(&ga.chunk_mesher)

	return true
}

app_deinit :: proc() {
	w.world_deinit(&ga.world)
	thread.pool_finish(&ga.thread_pool)
	thread.pool_destroy(&ga.thread_pool)
	m.chunk_mesher_deinit(&ga.chunk_mesher)

	gpu.wait_idle()

	gpu.texture_free_and_destroy(ga.depth.tex)
	gpu.mem_free(ga.cube.vertices)
	gpu.mem_free(ga.cube.indices)

	r.renderer_deinit(&ga.renderer)

	ui.ui_deinit()
	gpu.descriptor_pool_destroy(&ga.desc_pool)

	gpu.mem_free(ga.color_palette)

	gfx.shaders_deinit(&ga.shaders)
	gfx.gfx_deinit(&ga.graphics)
	gfx.window_destroy(ga.window)
	free(ga)
	u.spall_thread_deinit()
	u.spall_deinit()
}

app_frame :: proc(dt: f32) -> bool {
	u.spall_scoped("app frame")
	fps := 1 / dt
	ga.app_stats.dt = dt
	ga.app_stats.fps = fps
	s.rs_update(&ga.app_stats.past_dt, dt)
	s.rs_update(&ga.app_stats.past_fps, fps)
	ga.app_stats.average_dt = s.rs_average(ga.app_stats.past_dt)
	ga.app_stats.average_fps = s.rs_average(ga.app_stats.past_fps)

	handle_window_events(ga.window) or_return
	if gfx.window_is_minimized(ga.window) {
		sdl.Delay(16)
		return true
	}

	w.world_cull_empty(&ga.world)
	m.chunk_mesher_update(&ga.chunk_mesher, &ga.world, cast(u.Vec3i)ga.camera.pos)
	meshed_chunks := m.chunk_mesher_drain(&ga.chunk_mesher, &ga.world)

	r.renderer_update(&ga.renderer, meshed_chunks)
	r.renderer_upload(
		&ga.renderer,
		&gfx.gfx_get_frame_data(&ga.graphics).arena,
		ga.graphics.frame.next,
	)
	if ga.graphics.frame.next % 4 == 0 do r.renderer_remove_missing(&ga.renderer, &ga.world, ga.graphics.frame.next)

	if ga.camera.mouse_locked {
		keys := sdl.GetKeyboardState(nil)
		dir: u.Vec3
		if keys[sdl.Scancode.W] do dir += u.direction_map[.PosZ]
		if keys[sdl.Scancode.A] do dir += u.direction_map[.NegX]
		if keys[sdl.Scancode.S] do dir += u.direction_map[.NegZ]
		if keys[sdl.Scancode.D] do dir += u.direction_map[.PosX]
		if keys[sdl.Scancode.SPACE] do dir += u.direction_map[.PosY]
		if keys[sdl.Scancode.LCTRL] do dir += u.direction_map[.NegY]
		u.camera_process_movement(&ga.camera, dir, dt, keys[sdl.Scancode.LSHIFT])
	}
	@(static) update_frustum := true
	vp := u.camera_get_view_proj(&ga.camera)
	if update_frustum {
		u.camera_update_frustum(&ga.camera, vp)
		ga.camera.block_pos = ga.camera.pos
	}

	u.file_watcher_update(&ga.shader_watcher)

	if was_resized, new_size := gfx.window_was_resized(ga.window, ga.window.size); was_resized {
		ga.window.size = new_size
		gfx.gfx_resize(&ga.graphics, new_size)
		u.camera_update_aspect(&ga.camera, cast(u.Vec2)new_size)

		ga.depth.info.dimensions.x = u32(new_size.x)
		ga.depth.info.dimensions.y = u32(new_size.y)
		gpu.texture_free_and_destroy(ga.depth.tex)
		ga.depth.tex = gpu.texture_alloc_and_create(ga.depth.info)
		return true
	}

	@(static) erode := true
	@(static) radius: i32 = 0
	@(static) selected_draw_mode := gpu.Polygon_Mode.Fill
	Brush_Shape :: enum {
		Box,
		Sphere,
	}
	@(static) selected_brush_shape := Brush_Shape.Sphere
	@(static) selected_voxel_type := w.Voxel_Type.Sand

	pos := cast(u.Vec3i)ga.camera.pos
	if radius != 0 {
		switch selected_brush_shape {
		case .Box:
			w.world_brush(
				&ga.world,
				w.Brush_Box{min = pos - radius, max = pos + radius},
				!erode,
				selected_voxel_type,
			)
		case .Sphere:
			w.world_brush(
				&ga.world,
				w.Brush_Sphere{center = pos, radius = radius},
				!erode,
				selected_voxel_type,
			)
		}
	}

	ui.ui_new_frame()
	if im.Begin("Info") {
		if im.BeginTabBar("#_tab_bar") {
			if im.BeginTabItem("Camera") {
				defer im.EndTabItem()

				im.InputFloat3("Camera pos", &ga.camera.pos, flags = {.ReadOnly})
				im.Separator()
				im.InputFloat("Camera yaw", &ga.camera.yaw)
				im.InputFloat("Camera pitch", &ga.camera.pitch)
				im.Checkbox("Update view frustum", &update_frustum)
			}

			if im.BeginTabItem("Stats") {
				defer im.EndTabItem()

				s.stats_draw(
					{
						render_stats = ga.renderer.stats,
						app = ga.app_stats,
						cm_stats = {},
						world_stats = ga.world.stats,
					},
				)
			}
		}
		im.EndTabBar()

	}
	im.End()

	if im.Begin("Settings") {
		if im.BeginTabBar("#_tab_bar") {
			if im.BeginTabItem("Renderer") {
				defer im.EndTabItem()
				ui.combobox("Draw mode", &selected_draw_mode)
			}

			if im.BeginTabItem("Brush") {
				defer im.EndTabItem()
				im.Checkbox("Erode", &erode)
				im.SliderInt("Radius", &radius, 0, 250)
				ui.combobox("Brush shape", &selected_brush_shape)
				if !erode {
					ui.combobox("Voxel type", &selected_voxel_type)
				}
			}
		}
		im.EndTabBar()

	}
	im.End()
	ui.ui_end_frame()

	f, ok := gfx.gfx_frame_begin(&ga.graphics)
	if !ok do return true

	im_draw_data := ui.ui_gen_draw_commands(f.cmd_buf)

	gpu.cmd_set_viewport(
		f.cmd_buf,
		{depth_min = 0, depth_max = 1, size = cast([2]f32)ga.window.size},
	)
	gpu.cmd_begin_render_pass(
		f.cmd_buf,
		{
			color_attachments = {{texture = f.swapchain_tex, clear_color = {0.2, 0.4, 0.6, 1.0}}},
			depth_attachment = {texture = ga.depth.tex, clear_color = 1.0},
		},
	)
	gpu.cmd_set_depth_state(f.cmd_buf, {mode = {.Read, .Write}, compare = .Less})

	cube: {
		s, ok := gfx.shaders_get(ga.shaders, .G_Basic, gfx.Shader_Graphics)
		if !ok || s.state != .Compiled {
			log.warnf("Shader is not compiled/is invalid")
			break cube
		}
		gpu.cmd_set_shaders(f.cmd_buf, s.gpu_shaders[.Vertex], s.gpu_shaders[.Fragment])

		Data :: struct {
			verts: rawptr,
			vp:    [16]f32,
			pos:   [3]f32,
		}
		data := gpu.arena_alloc(&f.data.arena, Data)
		data.cpu^ = {
			verts = ga.cube.vertices.gpu.ptr,
			vp    = ln.matrix_flatten(vp),
			pos   = ga.camera.block_pos,
		}
		gpu.cmd_draw_indexed(f.cmd_buf, data, {}, ga.cube.indices)
	}

	renderer: {
		s, ok := gfx.shaders_get(ga.shaders, .G_Chunk, gfx.Shader_Graphics)
		if !ok || s.state != .Compiled {
			log.warnf("Chunk shader is not compiled/is invalid")
			break renderer
		}

		gpu.cmd_set_raster_state(
			f.cmd_buf,
			{cull_mode = .Cull_CW, topology = .Triangle_Strip, polygon_mode = selected_draw_mode},
		)
		gpu.cmd_set_shaders(f.cmd_buf, s.gpu_shaders[.Vertex], s.gpu_shaders[.Fragment])
		r.renderer_draw(
			&ga.renderer,
			f.cmd_buf,
			&f.data.arena,
			&ga.world,
			ga.camera,
			ga.color_palette,
		)
	}

	ui.ui_draw(f.cmd_buf, &ga.desc_pool, im_draw_data)
	gpu.cmd_end_render_pass(f.cmd_buf)

	gfx.gfx_frame_end(&ga.graphics, f)
	return true
}

lock_mouse :: proc() {
	ga.camera.mouse_locked = true
	sdl.FlushEvent(.MOUSE_MOTION)
	_ = sdl.SetWindowRelativeMouseMode(ga.window, true)
	ga.camera.ignore_next = false

}

unlock_mouse :: proc() {
	ga.camera.mouse_locked = false
	_ = sdl.SetWindowRelativeMouseMode(ga.window, false)
	sdl.FlushEvent(.MOUSE_MOTION)
}

handle_window_events :: proc(win: ^sdl.Window) -> (proceed: bool) {
	ev: sdl.Event
	proceed = true
	for sdl.PollEvent(&ev) {
		ui.ui_handle_events(&ev)
		#partial switch ev.type {
		case .QUIT:
			proceed = false
		case .MOUSE_BUTTON_DOWN:
			if ev.button.button & u8(sdl.MouseButtonFlag.LEFT) == 0 && !ui.ui_wants_mouse() {
				lock_mouse()
			}
		case .MOUSE_MOTION:
			if !ga.camera.mouse_locked do break
			if ga.camera.ignore_next {
				ga.camera.ignore_next = false
				continue
			}
			u.camera_process_mouse(&ga.camera, {ev.motion.xrel, ev.motion.yrel})
		case .WINDOW_FOCUS_LOST:
			unlock_mouse()

		case .KEY_DOWN:
			#partial switch ev.key.scancode {
			case .Q:
				proceed = false
			case .ESCAPE:
				unlock_mouse()
			}
		}
	}
	return
}

@(private = "file")
get_mouse_pos :: proc() -> (x, y: f32) {
	_ = sdl.GetRelativeMouseState(&x, &y)
	return
}

@(private = "file")
add_shader_watcher :: proc() {
	for &shader in ga.shaders.shaders {
		base := gfx.shader_get_base(&shader)
		if base == nil do continue
		u.file_watcher_add_entry(&ga.shader_watcher, {
			entry = &shader,
			path = base.abs_path,
			udata = ga.shaders,
			update_proc = proc(
				e: ^gfx.Shader_Variant,
				session: gfx.Shader_Session(Shaders),
			) -> bool {
				return gfx.shaders_reload(session, e)
			},
		})
	}
}
