package ui

import "base:intrinsics"

import "core:fmt"
import "core:reflect"
import "core:strings"

import im "shared:odin-imgui"

combobox :: proc(label: cstring, val: ^$E) where intrinsics.type_is_enum(E) {
	items := strings.builder_make()
	defer strings.builder_destroy(&items)

	for value in reflect.enum_field_names(E) {
		strings.write_string(&items, fmt.tprint(value))
		strings.write_byte(&items, 0)
	}
	strings.write_byte(&items, 0)
	im.Combo(label, (^i32)(val), strings.to_cstring(&items))
}
