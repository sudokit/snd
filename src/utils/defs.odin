package utils

import "base:intrinsics"

Vec2 :: [2]f32
Vec2i :: [2]i32
Vec2u :: [2]u32

Vec3 :: [3]f32
Vec3i :: [3]i32
Vec3u :: [3]u32

Direction :: enum (u8) {
	NegX = 0,
	PosX,
	NegY,
	PosY,
	NegZ,
	PosZ,
}

// direction_opposite :: #force_inline proc(dir: Direction) -> Direction {
// 	return Direction(u8(dir) ~ 1)
// }

// positive x is right, positive y is up, negative z is forward
@(rodata)
direction_map := [Direction]Vec3 {
	.NegX = {-1, 0, 0},
	.PosX = {1, 0, 0},
	.NegY = {0, -1, 0},
	.PosY = {0, 1, 0},
	.NegZ = {0, 0, -1},
	.PosZ = {0, 0, 1},
}

// dir_to_vec :: #force_inline proc "contextless" (
// 	dir: Direction,
// 	$T: typeid/[$N]$E,
// ) -> T where N ==
// 	3,
// 	size_of(N) ==
// 	f32,
// 	intrinsics.type_is_numeric(E) {
// 	return cast(T)direction_map[dir]
// }
