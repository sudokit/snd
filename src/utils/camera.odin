package utils

import "core:math"
import ln "core:math/linalg"

import u "../utils"

Camera_Movement_Direction :: enum {
	Left,
	Right,
	Up,
	Down,
}

Camera :: struct {
	pos, front, up, right, world_up: u.Vec3,
	fov:                             f32,
	yaw, pitch:                      f32,
	movement_speed, mouse_sens:      f32,
	aspect:                          f32,
	frustum:                         Frustum,
}

camera_new :: proc(
	pos: u.Vec3 = 0,
	up: u.Vec3 = {0, 1, 0},
	move_speed: f32 = 25,
	mouse_sens: f32 = 1,
	fov: f32 = 90,
	aspect: f32 = 16 / 9,
) -> (
	c: Camera,
) {
	c.pos = pos
	c.up = up
	c.movement_speed = move_speed
	c.mouse_sens = mouse_sens
	c.fov = fov
	c.aspect = aspect
	c.world_up = u.direction_map[.PosY]
	camera_update_vectors(&c)
	return
}

camera_get_view_matrix :: #force_inline proc(c: Camera) -> ln.Matrix4f32 {
	return ln.matrix4_look_at(c.pos, c.pos + c.front, c.up)
}

camera_get_projection_matrix :: #force_inline proc(c: Camera) -> ln.Matrix4f32 {
	proj := ln.matrix4_perspective(math.to_radians(c.fov), c.aspect, 0.1, 1e3)
	proj[1, 1] *= -1
	return proj
}

camera_get_view_proj :: #force_inline proc(c: Camera) -> ln.Matrix4f32 {
	return camera_get_projection_matrix(c) * camera_get_view_matrix(c)
}

camera_update_aspect :: #force_inline proc(c: ^Camera, viewport: u.Vec2) {
	c.aspect = viewport.x / viewport.y
}

// `dir` can be unnormalized
camera_process_movement :: proc(c: ^Camera, input: u.Vec3, dt: f32, turbo: bool = false) {
	if input == 0 do return
	dir := c.right * input.x + c.world_up * input.y + c.front * input.z
	c.pos += ln.normalize(dir) * (c.movement_speed * (10 if turbo else 1)) * dt
}

camera_process_mouse :: proc(c: ^Camera, delta: u.Vec2) {
	mouse_delta := delta * c.mouse_sens

	c.yaw += mouse_delta.x
	c.pitch -= mouse_delta.y

	if c.pitch > 89 do c.pitch = 89
	if c.pitch < -89 do c.pitch = -89

	camera_update_vectors(c)
}

camera_update_frustum :: proc(c: ^Camera, vp: ln.Matrix4f32) {
	frustum_update(&c.frustum, vp)
}

camera_update_vectors :: proc(c: ^Camera) {
	front: u.Vec3
	front.x = math.cos(math.to_radians(c.yaw)) * math.cos(math.to_radians(c.pitch))
	front.y = math.sin(math.to_radians(c.pitch))
	front.z = math.sin(math.to_radians(c.yaw)) * math.cos(math.to_radians(c.pitch))

	c.front = ln.normalize(front)
	c.right = ln.normalize(ln.cross(c.front, c.world_up))
	c.up = ln.normalize(ln.cross(c.right, c.front))
}
