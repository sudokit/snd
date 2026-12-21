package utils

import ln "core:math/linalg"

AABBi :: struct {
	min, max: Vec3i,
}

Plane :: struct {
	normal: Vec3,
	dist:   f32,
}

plane_distance_to :: #force_inline proc(p: Plane, point: Vec3) -> f32 {
	return ln.dot(p.normal, point) + p.dist
}

Frustum :: struct {
	planes: [6]Plane,
}

frustum_intersects :: proc(f: Frustum, box: AABBi) -> bool {
	for p in f.planes {
		pos: Vec3
		pos.x = p.normal.x >= 0 ? f32(box.max.x) : f32(box.min.x)
		pos.y = p.normal.y >= 0 ? f32(box.max.y) : f32(box.min.y)
		pos.z = p.normal.z >= 0 ? f32(box.max.z) : f32(box.min.z)
		if plane_distance_to(p, pos) < 0 do return false
	}
	return true
}

frustum_update :: proc(f: ^Frustum, vp: ln.Matrix4f32) {
	row :: proc(m: ln.Matrix4f32, r: int) -> [4]f32 {
		return {m[r, 0], m[r, 1], m[r, 2], m[r, 3]}
	}
	r0, r1, r2, r3 := row(vp, 0), row(vp, 1), row(vp, 2), row(vp, 3)

	set :: proc(p: ^Plane, v: [4]f32) {
		p.normal = {v.x, v.y, v.z}
		p.dist = v.w
	}

	set(&f.planes[0], r3 + r0) // Left
	set(&f.planes[1], r3 - r0) // Right
	set(&f.planes[2], r3 + r1) // Bottom
	set(&f.planes[3], r3 - r1) // Top
	set(&f.planes[4], r2) // Near  (0..1 depth)
	set(&f.planes[5], r3 - r2) // Far

	for &p in f.planes {
		length := ln.length(p.normal)
		p.normal /= length
		p.dist /= length
	}
}

// plane_intersects_aabbi :: #force_inline proc (p: Plane, box: AABBi) -> bool {
// 	point: Vec3
// 	point.x = p.normal.x >= 0 ? f32(box.max.x) : f32(box.min.x)
// 	point.y = p.normal.y >= 0 ? f32(box.max.y) : f32(box.min.y)
// 	point.z = p.normal.z >= 0 ? f32(box.max.z) : f32(box.min.z)
// 	return ln.dot(p.normal, point) + p.dist >= 0
// }

// visible :: #force_inline proc (box: AABBi, planes: [6]Plane) -> bool {
// 	for p in planes {
// 		if !plane_intersects_aabbi(p, box) do return false
// 	}
// 	return true
// }
