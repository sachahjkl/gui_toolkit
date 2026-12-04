package odin2fm

import "core:slice"
import "core:strings"

// Ordering priority when multiple edits share the exact same byte offset:
//   1. Close_Insert: closes inner nodes first (descending depth), then outer nodes.
//   2. Open_Insert:  opens outer nodes first (ascending depth), then inner nodes,
//                    BEFORE any replacement starting at the same offset.
//   3. Replace:      replaces a non-empty byte span [start, end).
Edit_Kind :: enum u8 {
	Close_Insert = 0,
	Open_Insert  = 1,
	Replace      = 2,
}

Span_Edit :: struct {
	start: int,
	end:   int,
	depth: int,
	seq:   int,
	kind:  Edit_Kind,
	text:  string,
}

Edit_List :: struct {
	items:    [dynamic]Span_Edit,
	next_seq: int,
}

edit_list_destroy :: proc(el: ^Edit_List) {
	delete(el.items)
}

edit_replace :: proc(el: ^Edit_List, start, end: int, text: string, depth: int) {
	if start >= end do return
	seq := el.next_seq
	el.next_seq += 1
	append(&el.items, Span_Edit{
		start = start,
		end   = end,
		depth = depth,
		seq   = seq,
		kind  = .Replace,
		text  = text,
	})
}

edit_open :: proc(el: ^Edit_List, pos: int, text: string, depth: int) {
	if len(text) == 0 do return
	seq := el.next_seq
	el.next_seq += 1
	append(&el.items, Span_Edit{
		start = pos,
		end   = pos,
		depth = depth,
		seq   = seq,
		kind  = .Open_Insert,
		text  = text,
	})
}

edit_close :: proc(el: ^Edit_List, pos: int, text: string, depth: int) {
	if len(text) == 0 do return
	seq := el.next_seq
	el.next_seq += 1
	append(&el.items, Span_Edit{
		start = pos,
		end   = pos,
		depth = depth,
		seq   = seq,
		kind  = .Close_Insert,
		text  = text,
	})
}

// Removes all recorded edits completely contained within [start, end].
// Used when a parent node replaces its entire span after rendering its children.
edit_discard_range :: proc(el: ^Edit_List, start, end: int) {
	write_idx := 0
	for i := 0; i < len(el.items); i += 1 {
		e := el.items[i]
		inside := e.start >= start && e.end <= end
		if !inside {
			el.items[write_idx] = e
			write_idx += 1
		}
	}
	resize(&el.items, write_idx)
}

@(private = "file")
edit_less :: proc(a, b: Span_Edit) -> bool {
	if a.start != b.start do return a.start < b.start
	if a.kind != b.kind do return u8(a.kind) < u8(b.kind)
	switch a.kind {
	case .Close_Insert:
		if a.depth != b.depth do return a.depth > b.depth
		return a.seq > b.seq
	case .Open_Insert:
		if a.depth != b.depth do return a.depth < b.depth
		return a.seq < b.seq
	case .Replace:
		if a.end != b.end do return a.end < b.end
		return a.seq < b.seq
	}
	return a.seq < b.seq
}

// Applies all edits contained in [range_start, range_end] to src[range_start:range_end].
// Preserves all bytes between edits verbatim.
edits_apply_range :: proc(
	src: string,
	range_start: int,
	range_end: int,
	el: ^Edit_List,
	allocator := context.allocator,
) -> string {
	lo := clamp(range_start, 0, len(src))
	hi := clamp(range_end, lo, len(src))

	sub := make([dynamic]Span_Edit, 0, len(el.items), context.temp_allocator)
	for e in el.items {
		if e.start >= lo && e.end <= hi {
			append(&sub, e)
		}
	}
	if len(sub) == 0 {
		return strings.clone(src[lo:hi], allocator)
	}

	slice.sort_by(sub[:], edit_less)

	b := strings.builder_make(0, (hi - lo) + 64, allocator)
	cursor := lo
	for e in sub {
		if e.start < cursor {
			// Skip shadowed/overlapping edit to preserve monotonic output.
			continue
		}
		if e.start > cursor {
			strings.write_string(&b, src[cursor:e.start])
		}
		strings.write_string(&b, e.text)
		cursor = e.end
	}
	if cursor < hi {
		strings.write_string(&b, src[cursor:hi])
	}
	return strings.to_string(b)
}

edits_apply :: proc(src: string, el: ^Edit_List, allocator := context.allocator) -> string {
	return edits_apply_range(src, 0, len(src), el, allocator)
}
