package world

import ln "core:math/linalg"

import u "../../utils"

Ray :: struct {
	origin, dir: u.Vec3,
}

Ray_Hit :: struct {
	pos, normal: u.Vec3i,
}

// ray dir does not need to be normalized
ray_cast :: proc(w: ^World, r: Ray, max_dist := f32(32 * 2)) -> (rh: Ray_Hit, hit: bool) {
	if r.dir == 0 do return {}, false
	dir := ln.normalize(r.dir)
	orig := r.origin
	voxel := cast(u.Vec3i)ln.floor(orig)
	if world_get_voxel(w, voxel) do return {pos = voxel}, true

	step := u.Vec3i{1 if dir.x >= 0 else -1, 1 if dir.y >= 0 else -1, 1 if dir.z >= 0 else -1}

	delta := ln.abs(1 / dir)

	side := u.Vec3 {
		(f32(voxel.x) + 1 - orig.x) * delta.x if dir.x >= 0 else (orig.x - f32(voxel.x)) * delta.x,
		(f32(voxel.y) + 1 - orig.y) * delta.y if dir.y >= 0 else (orig.y - f32(voxel.y)) * delta.y,
		(f32(voxel.z) + 1 - orig.z) * delta.z if dir.z >= 0 else (orig.z - f32(voxel.z)) * delta.z,
	}

	hit_axis := 0
	dist := f32(0)

	for {
		axis := 0 if side.x <= side.y && side.x <= side.z else (1 if side.y <= side.z else 2)
		if side[axis] > max_dist do break

		side[axis] += delta[axis]
		voxel[axis] += step[axis]

		if world_get_voxel(w, voxel) {
			rh.pos = voxel
			rh.normal[axis] = -step[axis]
			return rh, true
		}
	}

	return
}
