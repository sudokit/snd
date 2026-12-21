package stats

import "core:reflect"
import "core:strconv"

@(private)
get_field_f32 :: proc(tag: reflect.Struct_Tag, key: string, default: f32) -> f32 {
	val_str := reflect.struct_tag_get(tag, key)
	if val_str == "" do return default

	val, ok := strconv.parse_f32(val_str)
	return f32(val) if ok else default
}

@(private)
get_field_u32 :: proc(tag: reflect.Struct_Tag, key: string, default: u32) -> u32 {
	val_str := reflect.struct_tag_get(tag, key)
	if val_str == "" do return default

	val, ok := strconv.parse_uint(val_str)
	return u32(val) if ok else default
}

@(private)
get_field_string :: proc(tag: reflect.Struct_Tag, key: string, default: string) -> string {
	val_str := reflect.struct_tag_get(tag, key)
	return val_str if val_str != "" else default
}

Rolling_Stats :: struct($N: u32) {
	window:     [N]f32,
	total:      f32,
	idx, count: int,
}

rs_update :: proc(rs: ^Rolling_Stats($N), val: f32) {
	if rs.count == int(N) {
		rs.total -= rs.window[rs.idx]
	} else {
		rs.count += 1
	}

	rs.window[rs.idx] = val
	rs.total += val

	rs.idx = (rs.idx + 1) % int(N)
}

rs_average :: proc(rs: Rolling_Stats($N)) -> f32 {
	return rs.total / f32(rs.count) if rs.count > 0 else 0
}
