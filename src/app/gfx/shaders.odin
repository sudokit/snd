package gfx

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:os"
import "core:slice"

import "shared:no_gfx_api/gpu"
import "shared:no_gfx_api/nosl"

MAX_GROUP_SIZE :: [3]u32{1024, 1024, 64}
MAX_GROUP_INVOCATIONS :: 1024

Shader_Stage :: enum {
	Vertex,
	Fragment,
	Compute,
}

Shader_State :: enum {
	Unregistered,
	Registered,
	Compiled,
	Failed,
}

Shader_Base :: struct {
	name, abs_path: string,
	state:          Shader_State,
}

Shader_Graphics :: struct {
	using base:    Shader_Base,
	pipeline_name: string,
	gpu_shaders:   [gpu.Shader_Type_Graphics]gpu.Shader,
}

Shader_Compute :: struct {
	using base:  Shader_Base,
	entry_point: string,
	group_size:  [3]u32,
	gpu_shader:  gpu.Shader,
}

Shader_Module :: struct {
	using base: Shader_Base,
	module:     ^nosl.Module,
}

Shader_Variant :: union {
	Shader_Graphics,
	Shader_Compute,
	Shader_Module,
}

shader_get_base :: proc(sv: ^Shader_Variant) -> (b: ^Shader_Base) {
	switch &v in sv {
	case Shader_Graphics:
		b = &v.base
	case Shader_Compute:
		b = &v.base
	case Shader_Module:
		b = &v.base
	}
	return
}

shader_is_compiled :: proc(sv: ^Shader_Variant) -> bool {
	base := shader_get_base(sv)
	return base != nil && base.state == .Compiled
}

shader_release_gpu :: proc(shader: ^Shader_Variant) {
	#partial switch &v in shader {
	case Shader_Graphics:
		for &handle in v.gpu_shaders {
			if handle != nil do gpu.shader_destroy(handle)
			handle = nil
		}
	case Shader_Compute:
		if v.gpu_shader != nil do gpu.shader_destroy(v.gpu_shader)
		v.gpu_shader = nil
	}
}

shader_destroy :: proc(shader: ^Shader_Variant) {
	base := shader_get_base(shader)
	if base == nil do return

	log.debugf("Destroying shader '%s'", base.abs_path != "" ? base.abs_path : "<unknown>")

	shader_release_gpu(shader)
	delete(base.abs_path)
	base.abs_path = ""
	base.state = .Registered
}

Shader_Session :: struct {
	shaders:    map[string]Shader_Variant,
	session:    ^nosl.Session,
	target:     nosl.Target,
	shader_dir: string,
}

shaders_get :: #force_inline proc(
	session: Shader_Session,
	key: string,
	$T: typeid,
) -> (
	T,
	bool,
) where intrinsics.type_is_struct(T),
	intrinsics.type_is_variant_of(Shader_Variant, T) {
	return session.shaders[key].(T)
}

shaders_init :: proc(
	$S: string,
	session: ^Shader_Session,
	user_configs: []nosl.User_Config = {},
) -> bool {
	session.shader_dir =
		os.join_path(
			{os.get_executable_directory(context.temp_allocator) or_else ".", S},
			context.allocator,
		) or_else ""
	if !os.exists(session.shader_dir) {
		log.errorf("Shader directory does not exist: '%s'", session.shader_dir)
		return false
	}
	log.info("Initializing shader session")
	session.session = nosl.create_session()
	if session.session == nil {
		log.error("Failed to create nosl session")
		return false
	}
	session.target = {
		formats              = {.spirv},
		configs              = user_configs,
		opt                  = ODIN_DEBUG ? .None : .All,
		flags                = {.Debug},
		no_gfx_compatibility = true,
	}
	log.infof(
		"Shader session ready (formats=%v, opt=%v, user_configs=%d)",
		session.target.formats,
		session.target.opt,
		len(user_configs),
	)

	session.shaders = make(map[string]Shader_Variant)
	return true
}

shaders_deinit :: proc(session: ^Shader_Session) {
	log.info("Shutting down shader session")
	for key, &shader in session.shaders {
		if shader == nil do continue
		log.debugf("Releasing shader slot %v", key)
		shader_destroy(&shader)
		shader = nil
	}
	delete(session.shaders)
	delete(session.shader_dir)
	nosl.destroy_session(session.session)
	session.session = nil
}

@(private = "file")
shaders_prepare_slot :: proc(
	session: ^Shader_Session,
	key: string,
	path: string,
	overwrite: bool,
) -> bool {
	if !os.exists(path) {
		log.errorf("Failed to open shader file '%s' for %v", path, key)
		return false
	}
	if session.shaders[key] != nil {
		if !overwrite {
			log.warnf("Shader %v is already registered", key)
			return false
		}
		log.warnf("Overwriting already registered shader %v", key)
		shader_destroy(&session.shaders[key])
	}
	return true
}

@(private = "file")
group_size_valid :: proc(group_size: [3]u32) -> bool {
	max_size := MAX_GROUP_SIZE
	for i in 0 ..< 3 {
		if group_size[i] == 0 || group_size[i] > max_size[i] do return false
	}
	total := u64(group_size.x) * u64(group_size.y) * u64(group_size.z)
	return total <= MAX_GROUP_INVOCATIONS
}

shaders_register_graphics :: proc(
	session: ^Shader_Session,
	shader: string,
	path, pipeline: string,
	overwrite := false,
) -> (
	s: ^Shader_Graphics,
	ok: bool,
) #optional_ok {
	abs_path := get_path(session.shader_dir, path, context.allocator)
	defer if !ok do delete(abs_path)
	if !shaders_prepare_slot(session, shader, abs_path, overwrite) do return nil, false
	g_shader, _ := map_insert(
		&session.shaders,
		shader,
		Shader_Graphics {
			name = path,
			abs_path = abs_path,
			state = .Registered,
			pipeline_name = pipeline,
		},
	)
	log.infof("Registered graphics shader `%v` ('%s', pipeline '%s')", shader, path, pipeline)
	return &g_shader.(Shader_Graphics), true
}

shaders_register_compute :: proc(
	session: ^Shader_Session,
	shader: string,
	path: string,
	group_size: [3]u32,
	entry := "",
	overwrite := false,
) -> (
	s: ^Shader_Compute,
	ok: bool,
) #optional_ok {
	if !group_size_valid(group_size) {
		log.errorf(
			"Invalid group size %v for compute shader %v (each axis must be >= 1 and <= %v, total invocations <= %d)",
			group_size,
			shader,
			MAX_GROUP_SIZE,
			MAX_GROUP_INVOCATIONS,
		)
		return nil, false
	}
	abs_path := get_path(session.shader_dir, path, context.allocator)
	defer if !ok do delete(abs_path)
	if !shaders_prepare_slot(session, shader, abs_path, overwrite) do return nil, false
	g_shader, _ := map_insert(
		&session.shaders,
		shader,
		Shader_Compute {
			name = path,
			abs_path = abs_path,
			state = .Registered,
			entry_point = entry,
			group_size = group_size,
		},
	)
	log.infof(
		"Registered compute shader %v ('%s', entry '%s', group size %v)",
		shader,
		path,
		entry == "" ? "main" : entry,
		group_size,
	)
	return &g_shader.(Shader_Compute), true
}

shaders_register_module :: proc(
	session: ^Shader_Session,
	key: string,
	path: string,
	overwrite := false,
) -> (
	ok: bool,
) {
	abs_path := get_path(session.shader_dir, path, context.allocator)
	defer if !ok do delete(abs_path)
	if !shaders_prepare_slot(session, key, abs_path, overwrite) do return false
	session.shaders[key] = Shader_Module {
		name     = path,
		abs_path = abs_path,
		state    = .Registered,
	}
	if !shaders_compile(session^, &session.shaders[key]) {
		log.errorf("Failed to load module %v ('%s')", key, path)
		return false
	}
	log.infof("Registered module `%v` ('%s')", key, path)
	return true
}

shaders_module_from_file :: proc(
	session: Shader_Session,
	path: string,
	name: string,
	as_new: bool = false,
) -> (
	^nosl.Module,
	bool,
) {
	log.debugf("Loading shader module from '%s'", path)

	shader_code, read_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(shader_code)
	if read_err != nil {
		log.errorf("Failed to read shader file '%s': %v", name, read_err)
		return nil, false
	}
	module := nosl.load_module_from_memory_opts(
		session.session,
		name,
		string(shader_code),
		false,
		{err = comp_error, warn = comp_warn, compiler_core = true},
		as_new,
	)
	if module == nil {
		log.errorf("Failed to load module '%s'", name)
		return nil, false
	}

	module = nosl.check(module, session.target, {err = comp_error, warn = comp_warn})
	if module == nil {
		log.errorf("Module check failed for '%s'", name)
		return nil, false
	}

	log.debugf("Module '%s' loaded and checked", name)
	return module, true
}

shaders_compile_graphics :: proc(
	session: Shader_Session,
	shader: ^Shader_Graphics,
	module: ^nosl.Module,
) -> (
	ok: bool,
) {
	name := shader.name
	log.debugf("Compiling graphics shader '%s' (pipeline '%s')", name, shader.pipeline_name)

	pipeline := nosl.find_pipeline_with_name(module, shader.pipeline_name)
	if pipeline == nil {
		log.errorf("Pipeline '%s' not found in '%s'", shader.pipeline_name, name)
		return false
	}

	vert_entry := nosl.pipeline_vertex(pipeline)
	frag_entry := nosl.pipeline_fragment(pipeline)
	if vert_entry == nil || frag_entry == nil {
		log.errorf(
			"Pipeline '%s' in '%s' is missing a stage (vertex=%v, fragment=%v)",
			shader.pipeline_name,
			name,
			vert_entry != nil,
			frag_entry != nil,
		)
		return false
	}

	vert_res, vert_ok := nosl.compile_entry(vert_entry, session.target, {})
	frag_res, frag_ok := nosl.compile_entry(frag_entry, session.target, {})
	if !vert_ok || !frag_ok {
		log.errorf("Failed to compile '%s' (vertex ok=%v, fragment ok=%v)", name, vert_ok, frag_ok)
		return false
	}

	vert_code := mem.slice_data_cast([]u32, vert_res.spirv)
	frag_code := mem.slice_data_cast([]u32, frag_res.spirv)
	log.debugf(
		"SPIR-V sizes for '%s': vertex=%d words, fragment=%d words",
		name,
		len(vert_code),
		len(frag_code),
	)

	vert_shader, frag_shader: gpu.Shader
	defer if !ok {
		if vert_shader != nil do gpu.shader_destroy(vert_shader)
		if frag_shader != nil do gpu.shader_destroy(frag_shader)
	}

	vert_shader = gpu.shader_create(vert_code, .Vertex, name = fmt.tprintf("%s.vert", name))
	if vert_shader == nil {
		log.errorf("Failed to create vertex shader for '%s'", name)
		return false
	}
	frag_shader = gpu.shader_create(frag_code, .Fragment, name = fmt.tprintf("%s.frag", name))
	if frag_shader == nil {
		log.errorf("Failed to create fragment shader for '%s'", name)
		return false
	}

	shader.gpu_shaders = {
		.Vertex   = vert_shader,
		.Fragment = frag_shader,
	}
	shader.state = .Compiled

	log.debugf("Compiled graphics shader '%s'", name)
	return true
}

shaders_compile_compute :: proc(
	session: Shader_Session,
	shader: ^Shader_Compute,
	module: ^nosl.Module,
) -> bool {
	name := shader.name
	entry_name := shader.entry_point == "" ? "main" : shader.entry_point
	log.debugf("Compiling compute shader '%s' (entry '%s')", name, entry_name)

	entry := nosl.find_entry_with_name(module, entry_name)
	if entry == nil {
		log.errorf("Entry point '%s' not found in '%s'", entry_name, name)
		return false
	}

	res, success := nosl.compile_entry(entry, session.target, {})
	if !success {
		log.errorf("Failed to compile entry '%s' in '%s'", entry_name, name)
		return false
	}

	gpu_shader := gpu.shader_create_compute(
		mem.slice_data_cast([]u32, res.spirv),
		shader.group_size.x,
		shader.group_size.y,
		shader.group_size.z,
		name = fmt.tprintf("%s.comp", name),
	)
	if gpu_shader == nil {
		log.errorf("Failed to create compute shader for '%s'", name)
		return false
	}

	shader.gpu_shader = gpu_shader
	shader.state = .Compiled

	log.debugf("Compiled compute shader '%s' (group size %v)", name, shader.group_size)
	return true
}

@(private = "file")
shaders_compile_with_module :: proc(
	session: Shader_Session,
	shader: ^Shader_Variant,
	module: ^nosl.Module,
) -> bool {
	name := shader_get_base(shader).name
	switch &v in shader {
	case Shader_Graphics:
		if !shaders_compile_graphics(session, &v, module) {
			log.errorf("Graphics compilation failed for '%s'", name)
			return false
		}
	case Shader_Compute:
		if !shaders_compile_compute(session, &v, module) {
			log.errorf("Compute compilation failed for '%s'", name)
			return false
		}
	case Shader_Module:
		v.module = module
		v.state = .Compiled
	}
	return true
}

shaders_compile_all :: proc(session: ^Shader_Session) -> bool {
	shaders: [dynamic; 256]^Shader_Variant
	for _, &shader in session.shaders {
		if shader_get_base(&shader) == nil do continue
		append(&shaders, &shader)
	}
	total := len(shaders)
	log.infof("Compiling %d shaders", total)

	slice.sort_by(shaders[:], proc(i, j: ^Shader_Variant) -> bool {
		_, i_is_mod := i.(Shader_Module)
		_, j_is_mod := j.(Shader_Module)
		return i_is_mod && !j_is_mod
	})
	failed := 0
	for &shader in shaders do failed += int(!shaders_compile(session^, shader))
	if failed != 0 do log.warn("Not all shaders were compiled")
	log.infof("Compiled %d/%d shaders", total - failed, total)
	return failed == 0
}

shaders_compile :: proc(session: Shader_Session, shader: ^Shader_Variant) -> bool {
	base := shader_get_base(shader)
	if base == nil || base.abs_path == "" {
		log.error("Cannot compile: shader is not registered")
		return false
	}
	name := base.name
	_, is_module := shader.(Shader_Module)
	if base.state == .Compiled && !is_module {
		log.warnf("Shader '%s' is already compiled, use shaders_reload instead", name)
		return false
	}
	log.debugf("Compiling shader '%s'", name)
	log.debugf("Loading module for '%s'", name)

	module, module_ok := shaders_module_from_file(session, base.abs_path, name)
	if !module_ok {
		log.errorf("Compilation aborted for '%s': module could not be loaded", name)
		base.state = .Failed
		return false
	}

	if !shaders_compile_with_module(session, shader, module) {
		base.state = .Failed
		return false
	}
	return true
}

shaders_reload :: proc(session: Shader_Session, shader: ^Shader_Variant) -> bool {
	base := shader_get_base(shader)
	if base == nil || base.state != .Compiled do return false
	name := base.name
	log.debugf("Reloading '%s'", name)

	module, ok := shaders_module_from_file(session, base.abs_path, name, true)
	if !ok {
		log.warnf(
			"Reload failed for '%s', keeping previous version (module failed to compile)",
			name,
		)
		return false
	}

	old := shader^
	if !shaders_compile_with_module(session, shader, module) {
		log.warnf("Reload failed for '%s', keeping previous version (compilation failed)", name)
		return false
	}

	shader_release_gpu(&old)
	log.debugf("Reloaded '%s'", name)
	return true
}

@(private = "file")
get_path :: proc(shader_dir: string, rel_path: string, allocator: runtime.Allocator) -> string {
	joined := os.join_path({shader_dir, rel_path}, allocator) or_else ""
	return joined
}

@(private = "file")
comp_error :: proc(pos: nosl.Token_Pos, msg: string, args: ..any) {
	log.errorf("%s(%d:%d): %s", pos.file, pos.line, pos.column, fmt.tprintf(msg, ..args))
}

@(private = "file")
comp_warn :: proc(pos: nosl.Token_Pos, msg: string, args: ..any) {
	log.warnf("%s(%d:%d): %s", pos.file, pos.line, pos.column, fmt.tprintf(msg, ..args))
}
