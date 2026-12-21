package utils

import "base:intrinsics"
import "core:fmt"
import "core:hash"
import "core:log"
import "core:os"
import "core:time"

File_Entry :: struct($T: typeid, $U: typeid) {
	entry:       ^T,
	udata:       U,
	path:        string,
	last_update: time.Time,
	last_hash:   u32,
	update_proc: proc(entry: ^T, udata: U) -> bool,
}

FILE_WATCHER_MAX :: 64

File_Watcher :: struct($T: typeid, $U: typeid) {
	entries: [dynamic; FILE_WATCHER_MAX]File_Entry(T, U),
}

// file_watcher_create :: proc($T: typeid, udata: $U) -> (fw: File_Watcher(T, U)) {
// 	return
// }

file_watcher_add_entry :: proc(fw: ^File_Watcher($T, $U), e: File_Entry(T, U)) {
	e := e
	e.last_update = os.last_write_time_by_name(e.path) or_else time.now()
	data, err := os.read_entire_file_from_path(e.path, context.temp_allocator)
	e.last_hash = 0 if err != nil else hash.crc32(data)
	append(&fw.entries, e)
}

file_watcher_update :: proc(fw: ^File_Watcher($T, $U)) {
	for &e in fw.entries {
		file_update, err := os.last_write_time_by_name(e.path)
		if err != nil {
			log.warnf("Failed to fetch last write timestamp for `%s`: %v", e.path, err)
			continue
		}
		file_contents: []u8
		data, ferr := os.read_entire_file_from_path(e.path, context.temp_allocator)
		hash := 0 if ferr != nil else hash.crc32(data)
		if file_update == e.last_update || hash == e.last_hash do continue
		e.update_proc(e.entry, e.udata)
		e.last_update = file_update
		e.last_hash = hash
		log.debugf("Reloaded `%s`", e.path)
	}
}
