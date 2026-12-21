package utils

import "base:intrinsics"

import "core:math"

vec_floor_div :: proc(v: $T/[$N]$E, a: E) -> (res: T) where intrinsics.type_is_numeric(E) {
	for i in 0 ..< N {
		res[i] = math.floor_div(v[i], a)
	}
	return
}

vec_floor_mod :: proc(v: $T/[$N]$E, a: E) -> (res: T) where intrinsics.type_is_numeric(E) {
	for i in 0 ..< N {
		res[i] = math.floor_mod(v[i], a)
	}
	return
}

vec_floor_div_mod :: proc(
	v: $T/[$N]$E,
	a: E,
) -> (
	div: T,
	mod: T,
) where intrinsics.type_is_numeric(E) {
	return vec_floor_div(v, a), vec_floor_mod(v, a)
}
