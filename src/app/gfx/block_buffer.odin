package gfx

import "core:fmt"
import gpu "shared:no_gfx_api/gpu"

Block :: struct {
	offset, size: int,
	free:         bool,
	next, prev:   ^Block,
}

block_merge :: proc(b: ^Block) {
	// forwards
	if b.next != nil && b.next.free {
		next := b.next
		b.size += next.size
		b.next = next.next

		if next.next != nil do next.next.prev = b

		free(next)
	}

	// backwards
	if b.prev != nil && b.prev.free {
		prev := b.prev
		prev.size += b.size
		prev.next = b.next

		if b.next != nil do b.next.prev = prev

		free(b)
	}
}

Block_Buffer :: struct($SIZE: int, $T: typeid) {
	items_free: int,
	head:       ^Block,
	// kind of emulate gpu buffer, would be allocated
	// at the beginning of our program
	data:       gpu.slice_t(T),
}

block_buffer_init :: proc(bf: ^Block_Buffer($SIZE, $T)) {
	bf.items_free = SIZE
	bf.head = new(Block)
	bf.head^ = {
		free   = true,
		offset = 0,
		size   = SIZE,
	}
	bf.data = gpu.mem_alloc(T, SIZE, .GPU)
}

block_buffer_deinit :: proc(bf: ^Block_Buffer($SIZE, $T)) {
	for b := bf.head; b != nil; {
		next := b.next
		free(b)
		b = next
	}
	gpu.mem_free(bf.data)
}

Allocation :: struct($T: typeid) #all_or_none {
	offset, size: int,
	slice:        gpu.slice_t(T),
}

// on the gpu version, return a slice_t
block_buffer_alloc :: proc(
	bf: ^Block_Buffer($SIZE, $T),
	items: int,
) -> (
	alloc: Allocation(T),
	ok: bool,
) #optional_ok {
	if bf.items_free < items || items == 0 do return {}, false

	for b := bf.head; b != nil; b = b.next {
		if !b.free do continue
		switch {
		case b.size == items:
			b.free = false
			bf.items_free -= items
			return {
					size = items,
					offset = b.offset,
					slice = gpu.subslice(bf.data, b.offset, b.offset + items),
				},
				true

		case b.size > items:
			offset := b.offset

			b2 := new(Block)
			b2^ = {
				free   = true,
				next   = b.next,
				offset = offset + items,
				size   = b.size - items,
				prev   = b,
			}
			if b2.next != nil {
				b2.next.prev = b2
			}

			b^ = {
				free   = false,
				next   = b2,
				offset = offset,
				size   = items,
				prev   = b.prev,
			}

			bf.items_free -= items

			return {
					size = items,
					offset = offset,
					slice = gpu.subslice(bf.data, offset, offset + items),
				},
				true
		}
	}

	return {}, false
}

block_buffer_free :: proc(bf: ^Block_Buffer($SIZE, $T), alloc: Allocation(T)) {
	if alloc.size == 0 do return
	for b := bf.head; b != nil; b = b.next {
		if b.offset != alloc.offset do continue

		b.free = true
		bf.items_free += b.size

		block_merge(b)
		return
	}
}
