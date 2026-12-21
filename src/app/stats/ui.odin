package stats

import "base:runtime"

import "core:fmt"
import "core:reflect"
import "core:strings"

import im "shared:odin-imgui"

stats_draw :: proc(s: Stats) {
	s := s
	fields := reflect.struct_fields_zipped(Stats)
	for f, i in fields {
		base_type := runtime.type_info_base(f.type)
		stat_struct, ok := base_type.variant.(^runtime.Type_Info_Struct)
		if !ok || stat_struct.field_count == 0 do continue

		title, _ := strings.replace_all(f.name, "_", " ", context.temp_allocator)
		if !im.CollapsingHeader(fmt.ctprintf("%s", title)) do continue
		for i in 0 ..< stat_struct.field_count {
			text_spaced, _ := strings.replace_all(
				stat_struct.names[i],
				"_",
				" ",
				context.temp_allocator,
			)
			text := fmt.ctprintf("%s", text_spaced)

			ptr := rawptr(uintptr(&s) + f.offset + stat_struct.offsets[i])

			field_type := stat_struct.types[i]
			#partial switch v in field_type.variant {
			case ^runtime.Type_Info_Integer:
				val := (^i32)(ptr)^
				im.LabelTextUnformatted(fmt.ctprintf("%d", val), text)
			case ^runtime.Type_Info_Float:
				val := (^f32)(ptr)^
				fmt_str := "%.3f"
				if mem_field := get_field_string(
					reflect.Struct_Tag(stat_struct.tags[i]),
					"mem",
					"",
				); mem_field != "" {
					switch mem_field {
					case "MiB":
						val = val / 1024 / 1024
					}
					fmt_str = "%.0f MiB"
				}
				im.LabelTextUnformatted(fmt.ctprintf(fmt_str, val), text)
			case ^runtime.Type_Info_Array:
				if v.count == 3 && v.count == 2 {
					#partial switch _ in v.elem.variant {
					case ^runtime.Type_Info_Integer:
						val := (^[3]i32)(ptr)^
						if v.count == 3 {
							im.LabelTextUnformatted(
								fmt.ctprintf("<%d, %d, %d>", val.x, val.y, val.z),
								text,
							)
						}
					}
				}
			case ^runtime.Type_Info_Named:
				#partial switch r in v.base.variant {
				case ^runtime.Type_Info_Struct:
					// make sure array is still first
					arr, arr_ok := r.types[0].variant.(^runtime.Type_Info_Array)
					if !arr_ok do break
					if _, elem_ok := arr.elem.variant.(^runtime.Type_Info_Float); !elem_ok do break
					elements := (^f32)(rawptr(uintptr(ptr) + r.offsets[0]))
					im.PlotLines(text, elements, i32(arr.count))
				}
			}
		}
	}
}
