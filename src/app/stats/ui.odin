package stats

import "base:runtime"

import "core:fmt"
import "core:reflect"
import "core:strings"

import im "shared:odin-imgui"

stats_draw :: proc(s: Stats) {
	s := s
	for f in reflect.struct_fields_zipped(Stats) {
		info, ok := runtime.type_info_base(f.type).variant.(^runtime.Type_Info_Struct)
		if !ok || info.field_count == 0 do continue

		title, _ := strings.replace_all(f.name, "_", " ", context.temp_allocator)
		if !im.CollapsingHeader(fmt.ctprintf("%s", title)) do continue

		stats_draw_fields(uintptr(&s) + f.offset, info)
	}
}

@(private = "file")
stats_draw_fields :: proc(base: uintptr, info: ^runtime.Type_Info_Struct) {
	for i in 0 ..< info.field_count {
		ptr := rawptr(base + info.offsets[i])
		field_type := info.types[i]

		// flatten `using` struct fields into the parent
		if .Using in info.field_flags[i] {
			if inner, ok := runtime.type_info_base(field_type).variant.(^runtime.Type_Info_Struct);
			   ok {
				stats_draw_fields(uintptr(ptr), inner)
				continue
			}
		}

		text_spaced, _ := strings.replace_all(info.names[i], "_", " ", context.temp_allocator)
		text := fmt.ctprintf("%s", text_spaced)

		#partial switch v in field_type.variant {
		case ^runtime.Type_Info_Integer:
			val := (^i32)(ptr)^
			im.LabelTextUnformatted(fmt.ctprintf("%d", val), text)
		case ^runtime.Type_Info_Float:
			val := (^f32)(ptr)^
			val_fmt := fmt.ctprintf("%.3f", val)
			if mem_field := reflect.struct_tag_get(reflect.Struct_Tag(info.tags[i]), "mem");
			   mem_field != "" {
				switch mem_field {
				case "MiB":
					val_fmt = fmt.ctprint("%.3f MiB", val / 1024 / 1024)
				case "auto":
					val_fmt = format_bytes(u64(val))
				}
			}
			im.LabelTextUnformatted(val_fmt, text)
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
		}}
}

@(private = "file")
format_bytes :: proc(bytes: u64) -> cstring {
	val := f64(bytes)

	if val >= 1024 * 1024 * 1024 {
		return fmt.ctprintf("%.2f GiB", val / (1024 * 1024 * 1024))
	} else if val >= 1024 * 1024 {
		return fmt.ctprintf("%.2f MiB", val / (1024 * 1024))
	} else if val >= 1024 {
		return fmt.ctprintf("%.2f KiB", val / 1024)
	} else {
		return fmt.ctprintf("%d B", bytes)
	}
}
