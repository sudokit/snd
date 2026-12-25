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
import "vendor:raylib"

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
	G_Outline,
	G_Line,
}

Vertex :: struct {
	pos, color: u.Vec3,
}

// TODO: make outline renderer with instanced data so: pos, size and color (separate buffer, resize as needed with grow/shrink factor)

App :: struct {
	shaders:        gfx.Shader_Session,
	window:         struct {
		#subtype handle: ^sdl.Window,
		size:            u.Vec2i,
	},
	graphics:       gfx.Gfx,
	shader_watcher: u.File_Watcher(gfx.Shader_Variant, gfx.Shader_Session),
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
	outline:        struct {
		vertices:   gpu.slice_t(u.Vec3),
		size:       f32,
		line_width: f32,
		line_color: u.Vec3,
	},
	raycast:        struct {
		rh:  w.Ray_Hit,
		hit: bool,
	},
	world:          w.World,
	chunk_renderer: r.Chunk_Renderer,
	debug_renderer: r.Debug_Renderer,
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
	WORLD_SIZE :: 0
	DEPTH :: 0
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

	if !gfx.shaders_init("shaders", &ga.shaders) {
		log.errorf("failed to initialize shader session")
		return false
	}

	gfx.shaders_register_graphics(&ga.shaders, "basic", "shader.nosl", "sample")
	gfx.shaders_register_graphics(&ga.shaders, "outline", "outline.nosl", "pip")

	r.chunk_renderer_init(&ga.chunk_renderer, &ga.shaders, ga.graphics.frame.semaphore)
	r.debug_renderer_init(&ga.debug_renderer, &ga.shaders, ga.graphics.frame.semaphore)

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

	line_mesh_vertices := []u.Vec3{
		// Bottom square
	    {0, 0, 0}, { 1, 0, 0},
	    { 1, 0, 0}, { 1,  1, 0},
	    { 1,  1, 0}, {0,  1, 0},
	    {0,  1, 0}, {0, 0, 0},

	    // Top square
	    {0, 0,  1}, { 1, 0,  1},
	    { 1, 0,  1}, { 1,  1,  1},
	    { 1,  1,  1}, {0,  1,  1},
	    {0,  1,  1}, {0, 0,  1},

	    // Vertical edges
	    {0, 0, 0}, {0, 0,  1},
	    { 1, 0, 0}, { 1, 0,  1},
	    { 1,  1, 0}, { 1,  1,  1},
	    {0,  1, 0}, {0,  1,  1}
	}
	// odinfmt: enable


	verts_staging := gpu.arena_alloc(&arena, Vertex, len(vertices))
	indices_staging := gpu.arena_alloc(&arena, u32, len(indices))
	copy(verts_staging.cpu, vertices)
	copy(indices_staging.cpu, indices)

	line_verts_staging := gpu.arena_alloc(&arena, u.Vec3, len(line_mesh_vertices))
	copy(line_verts_staging.cpu, line_mesh_vertices)

	ga.cube.vertices = gpu.mem_alloc(Vertex, len(vertices), .GPU)
	ga.cube.indices = gpu.mem_alloc(u32, len(indices), .GPU)

	ga.outline.vertices = gpu.mem_alloc(u.Vec3, len(line_mesh_vertices), .GPU)

	upload_cmd_buf := gpu.commands_begin(.Main)
	gpu.cmd_mem_copy(upload_cmd_buf, ga.cube.vertices, verts_staging)
	gpu.cmd_mem_copy(upload_cmd_buf, ga.cube.indices, indices_staging)
	gpu.cmd_mem_copy(upload_cmd_buf, ga.outline.vertices, line_verts_staging)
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
	w.chunk_fill(w.world_get_or_create_chunk(&ga.world, 0), true, .Sand)
	// w.chunk_fill(w.world_get_or_create_chunk(&ga.world, {0, 1, 0}), true, .Sand)
	// w.chunk_fill(w.world_get_or_create_chunk(&ga.world, {1, 0, 0}), true, .Sand)

	ga.color_palette = w.upload_colors(&arena)

	m.chunk_mesher_init(&ga.chunk_mesher)

	// ga.outline.selected_pos = {0, 31, 0}
	ga.outline.line_width = 1
	ga.outline.line_color = 1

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
	gpu.mem_free(ga.outline.vertices)

	r.debug_renderer_deinit(&ga.debug_renderer)
	r.chunk_renderer_deinit(&ga.chunk_renderer)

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

	// raycast for outline
	if rh, hit := w.ray_cast(&ga.world, {origin = ga.camera.pos, dir = ga.camera.front}, 1e3);
	   hit {
		ga.raycast = {
			rh  = rh,
			hit = true,
		}
	} else {
		ga.raycast.hit = false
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

	// pos := cast(u.Vec3i)ga.camera.pos
	BRUSH_TIME :: 0.05
	@(static) timer := f32(BRUSH_TIME)
	timer -= dt
	if radius != 0 && ga.raycast.hit && mouse_down(.LEFT if erode else .RIGHT) && timer <= 0 {
		timer = BRUSH_TIME
		pos := ga.raycast.rh.pos + ga.raycast.rh.normal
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
						chunk_render_stats = ga.chunk_renderer.stats,
						app = ga.app_stats,
						cm_stats = {},
						world_stats = ga.world.stats,
						debug_render_stats = ga.debug_renderer.stats,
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

			if im.BeginTabItem("Outline") {
				defer im.EndTabItem()
				im.SliderFloat("Line width", &ga.outline.line_width, 1, 5)
				im.ColorEdit3("Line color", &ga.outline.line_color)
				im.Text("Hit a voxel: %b", ga.raycast.hit)
			}
		}
		im.EndTabBar()

	}
	im.End()

	draw_list := im.GetBackgroundDrawList()

	crosshair: {
		center := cast(u.Vec2)ga.window.size / 2
		SIZE :: 10
		THICKNESS :: 2
		color := im.GetColorU32ImVec4(1)
		im.DrawList_AddLine(
			draw_list,
			{center.x - SIZE, center.y},
			{center.x + SIZE, center.y},
			color,
			THICKNESS,
		)

		im.DrawList_AddLine(
			draw_list,
			{center.x, center.y - SIZE},
			{center.x, center.y + SIZE},
			color,
			THICKNESS,
		)
	}

	gizmo: {
		origin := u.Vec2{f32(ga.window.size.x) - 60, 60}
		length := f32(40)

		rot := ln.Matrix3f32(u.camera_get_view_matrix(ga.camera))
		axes := [3]u.Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}
		axes_labels := [3]cstring{"x", "y", "z"}
		for &ax in axes do ax = rot * ax
		colors := [3]u32 {
			im.GetColorU32ImVec4({255, 0, 0, 255}),
			im.GetColorU32ImVec4({0, 255, 0, 255}),
			im.GetColorU32ImVec4({0, 0, 255, 255}),
		}

		for ax, i in axes {
			endpoint := u.Vec2{origin.x + ax.x * length, origin.y - ax.y * length}
			im.DrawList_AddLine(draw_list, origin, endpoint, colors[i], 3)
			circle_c := endpoint + {ax.x * 10, -ax.y * 10}
			im.DrawList_AddCircle(draw_list, circle_c, 10, colors[i])
			im.DrawList_AddText(
				draw_list,
				circle_c - im.CalcTextSize(axes_labels[i]) / 2,
				im.GetColorU32(.Text),
				axes_labels[i],
			)
		}
	}
	ui.ui_end_frame()
	outline: {
		if !ga.raycast.hit do break outline
		pos := cast(u.Vec3)ga.raycast.rh.pos
		r.debug_renderer_draw_box(&ga.debug_renderer, pos, pos + 1)
	}

	chunk_outlines: {
		// s, ok := gfx.shaders_get(ga.shaders, "outline", gfx.Shader_Graphics)
		// if !ok || s.state != .Compiled {
		// 	log.warnf("Outline shader is not compiled/is invalid")
		// 	break chunk_outlines
		// }
		// gpu.cmd_set_shaders(f.cmd_buf, s.gpu_shaders[.Vertex], s.gpu_shaders[.Fragment])

		// for coord in ga.world.chunks do draw_outline(f.cmd_buf, f_arena, depth_state, cast(u.Vec3)w.chunk_to_world(coord), flat_vp, ga.outline.line_width, ga.outline.line_color, w.CHUNK_SIZE)
		for coord in ga.world.chunks {
			chunk_pos := cast(u.Vec3)w.chunk_to_world(coord)
			r.debug_renderer_draw_box(&ga.debug_renderer, chunk_pos, chunk_pos + w.CHUNK_SIZE)
		}
	}


	// r.debug_renderer_draw_box(&ga.debug_renderer, 0, 64)

	w.world_cull_empty(&ga.world)
	m.chunk_mesher_update(&ga.chunk_mesher, &ga.world, cast(u.Vec3i)ga.camera.pos)
	meshed_chunks := m.chunk_mesher_drain(&ga.chunk_mesher, &ga.world)

	f_arena := &gfx.gfx_get_frame_data(&ga.graphics).arena

	r.chunk_renderer_update(&ga.chunk_renderer, meshed_chunks)
	r.chunk_renderer_upload(&ga.chunk_renderer, f_arena, ga.graphics.frame.next)
	if ga.graphics.frame.next % 4 == 0 do r.chunk_renderer_remove_missing(&ga.chunk_renderer, &ga.world, ga.graphics.frame.next)

	r.debug_renderer_update(&ga.debug_renderer, f_arena, ga.graphics.frame.next)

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
	depth_state := gpu.Depth_State {
		mode    = {.Read, .Write},
		compare = .Less,
	}
	gpu.cmd_set_depth_state(f.cmd_buf, depth_state)

	flat_vp := ln.matrix_flatten(vp)
	cube: {
		s, ok := gfx.shaders_get(ga.shaders, "basic", gfx.Shader_Graphics)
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
		data := gpu.arena_alloc(f_arena, Data)
		data.cpu^ = {
			verts = ga.cube.vertices.ptr,
			vp    = flat_vp,
			pos   = ga.camera.block_pos,
		}
		gpu.cmd_draw_indexed(f.cmd_buf, data, {}, ga.cube.indices)
	}

	renderer: {
		r.chunk_renderer_draw(
			&ga.chunk_renderer,
			f.cmd_buf,
			f_arena,
			&ga.world,
			ga.camera,
			ga.color_palette,
		)
	}

	r.debug_renderer_draw(
		&ga.debug_renderer,
		f.cmd_buf,
		f_arena,
		depth_state,
		flat_vp,
		ga.camera.pos,
	)

	ui.ui_draw(f.cmd_buf, &ga.desc_pool, im_draw_data)
	gpu.cmd_end_render_pass(f.cmd_buf)

	gfx.gfx_frame_end(&ga.graphics, f)
	return true
}

lock_mouse :: proc() {
	ga.camera.mouse_locked = true
	im.GetIO().ConfigFlags += {.NoMouse}
	sdl.FlushEvent(.MOUSE_MOTION)
	_ = sdl.SetWindowRelativeMouseMode(ga.window, true)
	ga.camera.ignore_next = false
}

unlock_mouse :: proc() {
	ga.camera.mouse_locked = false
	im.GetIO().ConfigFlags -= {.NoMouse}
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
			button := sdl.MouseButtonFlag(ev.button.button - 1)
			if button == .LEFT && !ui.ui_wants_mouse() {
				lock_mouse()
			}
			if ga.raycast.hit && !ui.ui_wants_mouse() {
				#partial switch button {
				case .LEFT:
					w.world_set_voxel(&ga.world, ga.raycast.rh.pos, false)
				case .RIGHT:
					w.world_set_voxel(&ga.world, ga.raycast.rh.pos + ga.raycast.rh.normal, true)
				}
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

// @(private = "file")
// mouse_left_pressed :: proc() -> bool {
// 	return .LEFT in sdl.GetMouseState(nil, nil) && !ui.ui_wants_mouse()
// }

@(private = "file")
mouse_down :: proc(mb: sdl.MouseButtonFlag) -> bool {
	return mb in sdl.GetMouseState(nil, nil) && !ui.ui_wants_mouse()
}

@(private = "file")
add_shader_watcher :: proc() {
	for _, &shader in ga.shaders.shaders {
		base := gfx.shader_get_base(&shader)
		if base == nil do continue
		u.file_watcher_add_entry(&ga.shader_watcher, {
			entry = &shader,
			path = base.abs_path,
			udata = ga.shaders,
			update_proc = proc(e: ^gfx.Shader_Variant, session: gfx.Shader_Session) -> bool {
				return gfx.shaders_reload(session, e)
			},
		})
	}
}
