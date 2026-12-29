package main

import "base:runtime"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:time"

Mode :: enum {
	Normal,
	Select,
	Insert,
}
Panel :: enum {
	Edit,
	Prompt,
	Picker,
	Confirm,
	Review,
	Resolve,
	Preview,
	Manual,
}
Buffer :: struct {
	alias:                                         string,
	disk:                                          Disk,
	snapshot:                                      Snap,
	past, future:                                  [dynamic]Snap,
	top:                                           int,
	conflict, paused, journal, failed, recovering: bool,
	edited:                                        time.Tick,
}
Review :: struct {
	incoming:           Disk,
	lines:              []Diff_Line,
	parts:              []Part,
	index, top, offset: int,
	preview:            string,
}
Jump :: struct {
	buffer:   ^Buffer,
	position: int,
}
App :: struct {
	root:                                                                     string,
	buffer:                                                                   ^Buffer,
	buffers:                                                                  [dynamic]^Buffer,
	back, forward:                                                            [dynamic]Jump,
	mode:                                                                     Mode,
	panel:                                                                    Panel,
	width, height, count:                                                     int,
	prefix, prompt, query, message, search, last_action, last_insert, typing: string,
	register_index:                                                           u8,
	registers:                                                                [256]string,
	raw, quit, grouped, osc, ready:                                           bool,
	autosave:                                                                 time.Duration,
	watch:                                                                    linux.Fd,
	review:                                                                   Review,
	review_mem, picker_mem:                                                   virtual.Arena,
	choices:                                                                  []Choice,
	choice:                                                                   int,
	confirm, destination, heading:                                            string,
	scratch:                                                                  Buffer,
	index_mem:                                                                virtual.Arena,
	notes:                                                                    []Note,
	stale:                                                                    bool,
}

// The event loop releases its frame allocator after each batch of keys.
// Snapshots and other values that survive a frame have explicit ownership.
heap :: runtime.heap_allocator
keep :: proc(text: string) -> string {return strings.clone(text, heap())}
put :: proc(destination: ^string, text: string) {
	v := keep(text)
	delete(destination^, heap())
	destination^ = v
}
say :: proc(app: ^App, text: string) {put(&app.message, text)}
current :: proc(app: ^App) -> ^Buffer {
	if app.panel == .Manual {return &app.scratch}
	return app.buffer
}
dirty :: proc(buffer: ^Buffer) -> bool {return(
		buffer.snapshot.text != buffer.disk.text ||
		!buffer.disk.exists \
	)}
clone_snap :: proc(snapshot: Snap) -> Snap {return {
		keep(snapshot.text),
		slice.clone(snapshot.sels, heap()),
	}}
free_snap :: proc(snapshot: Snap) {delete(snapshot.text, heap()); delete(snapshot.sels, heap())}
clear_stack :: proc(stack: ^[dynamic]Snap) {
	for snapshot in stack^ {free_snap(snapshot)}
	clear(stack)
}
init_buf :: proc(buffer: ^Buffer, text: string) {
	buffer.snapshot = clone_snap(Snap{text, []Sel{{0, 0}}})
	buffer.past = make([dynamic]Snap, heap())
	buffer.future = make([dynamic]Snap, heap())
}
set_disk :: proc(buffer: ^Buffer, disk: Disk) {
	put(&buffer.disk.path, disk.path)
	put(&buffer.disk.text, disk.text)
	buffer.disk.exists = disk.exists
	buffer.conflict = false
	buffer.recovering = false
}
touch :: proc(buffer: ^Buffer) {
	buffer.edited = time.tick_now()
	buffer.journal = true
	buffer.failed = false
}
checkpoint :: proc(app: ^App) {
	buffer := current(app)
	if app.mode != .Insert || !app.grouped {
		append(&buffer.past, clone_snap(buffer.snapshot))
		if len(buffer.past) > 100 {
			free_snap(buffer.past[0])
			ordered_remove(&buffer.past, 0)
		}
		clear_stack(&buffer.future)
		app.grouped = app.mode == .Insert
	}
	touch(buffer)
}
undo :: proc(buffer: ^Buffer, redo: bool) {
	from, to := &buffer.past, &buffer.future
	if redo {from, to = to, from}
	if len(from^) == 0 {return}
	append(to, buffer.snapshot)
	buffer.snapshot = pop(from)
	touch(buffer)
}
selection_start :: proc(selection: Sel) -> int {return min(selection.anchor, selection.cursor)}
selection_end :: proc(selection: Sel) -> int {return max(selection.anchor, selection.cursor)}
// Clamp to the start of a grapheme, including a two-byte CRLF.
boundary :: proc(source: string, cursor: int) -> int {
	at := clamp(cursor, 0, len(source))
	if at == len(source) {return at}
	start := strings.last_index_byte(source[:at], '\n') + 1
	for start < at {
		next_offset := next_char(source, start)
		if next_offset > at {break}
		start = next_offset
	}
	return start
}
select_all :: proc(buffer: ^Buffer, items: []Sel) {
	if len(items) == 0 {return}
	sorted := slice.clone(items)
	slice.sort_by(
		sorted,
		proc(left, right: Sel) -> bool {return selection_start(left) < selection_start(right)},
	)
	unique_count := 0
	for selection in sorted {
		if unique_count > 0 &&
		   selection_end(sorted[unique_count - 1]) >= selection_start(selection) {
			sorted[unique_count - 1] = {
				selection_start(sorted[unique_count - 1]),
				max(selection_end(sorted[unique_count - 1]), selection_end(selection)),
			}
		} else {sorted[unique_count] = selection; unique_count += 1}
	}
	fresh := slice.clone(sorted[:unique_count], heap())
	delete(buffer.snapshot.sels, heap())
	buffer.snapshot.sels = fresh
}
point :: proc(buffer: ^Buffer, cursor: int) {
	q := boundary(buffer.snapshot.text, cursor)
	select_all(buffer, []Sel{{q, q}})
}
replace_doc :: proc(app: ^App, text: string) {
	buffer := current(app)
	checkpoint(app)
	cursor := buffer.snapshot.sels[0].cursor
	put(&buffer.snapshot.text, text)
	point(buffer, cursor)
}
Edit :: struct {
	start, end: int,
	value:      string,
}
// Apply a batch against the same source, then translate each caret once.
apply_edits :: proc(app: ^App, edits: []Edit) {
	if len(edits) == 0 {return}
	buffer := current(app)
	source := buffer.snapshot.text
	output := strings.builder_make()
	points := [dynamic]Sel{}
	position := 0
	for edit in edits {
		if edit.start < position {continue}
		strings.write_string(&output, source[position:edit.start])
		strings.write_string(&output, edit.value)
		position = edit.end
		caret := strings.builder_len(output)
		append(&points, Sel{caret, caret})
	}
	strings.write_string(&output, source[position:])
	result := strings.to_string(output)
	if result != source {
		checkpoint(app)
		put(&buffer.snapshot.text, result)
	}
	for &selection in points {
		cursor := boundary(result, selection.cursor)
		if cursor < selection.cursor && app.mode == .Insert {cursor = next_char(result, cursor)}
		selection = {cursor, cursor}
	}
	select_all(buffer, points[:])
}
modify :: proc(app: ^App, operation, value: string) {
	buffer := current(app)
	source := buffer.snapshot.text
	edits := [dynamic]Edit{}
	for selection in buffer.snapshot.sels {
		start, end := selection_start(selection), next_char(source, selection_end(selection))
		switch operation {
		case "insert":
			start, end = selection.cursor, selection.cursor
		case "back":
			start, end = prev_char(source, selection.cursor), selection.cursor
		case "del":
			start, end = selection.cursor, next_char(source, selection.cursor)
		case "p":
			start = end
		case "P":
			end = start
		}
		append(&edits, Edit{start, end, value})
	}
	apply_edits(app, edits[:])
}
line_start :: proc(source: string, cursor: int) -> int {return(
		strings.last_index_byte(source[:cursor], '\n') +
		1 \
	)}
line_after :: proc(source: string, cursor: int) -> int {
	i := strings.index_byte(source[cursor:], '\n')
	return i < 0 ? len(source) : cursor + i + 1
}
line_end :: proc(source: string, cursor: int) -> int {
	i := strings.index_byte(source[cursor:], '\n')
	if i < 0 {return len(source)}
	return cursor + i - (i > 0 && source[cursor + i - 1] == '\r' ? 1 : 0)
}
newline :: proc(source: string) -> string {
	i := strings.index_byte(source, '\n')
	return i > 0 && source[i - 1] == '\r' ? "\r\n" : "\n"
}
cat :: proc(pieces: ..string) -> string {return strings.concatenate(pieces)}
line_edit :: proc(app: ^App, operation: string) {
	buffer := current(app)
	source := buffer.snapshot.text
	edits := [dynamic]Edit{}
	last := -1
	for selection in buffer.snapshot.sels {
		start, end :=
			line_start(source, selection_start(selection)),
			line_after(source, selection_end(selection))
		if operation == ">" || operation == "<" {
			for line_offset := start;
			    line_offset < end || line_offset == start;
			    line_offset = line_after(source, line_offset) {
				if line_offset <= last {continue}
				last = line_offset
				if operation == ">" {append(&edits, Edit{line_offset, line_offset, "    "})} else {
					indent_end := line_offset
					if indent_end < len(source) &&
					   source[indent_end] ==
						   '\t' {indent_end += 1} else {for indent_end < min(line_offset + 4, len(source)) && source[indent_end] == ' ' {indent_end += 1}}
					append(&edits, Edit{line_offset, indent_end, ""})
				}
			}
		} else {
			block_start, middle, block_end := start, end, line_after(source, end)
			if operation == "alt-up" {
				if start == 0 {continue}
				block_start, middle, block_end = line_start(source, start - 1), start, end
			} else if end == len(source) {continue}
			split := prev_char(source, middle)
			first, second := source[block_start:split], source[middle:block_end]
			ending := source[split:middle]
			value := cat(second, ending, first)
			if strings.has_suffix(second, "\n") {
				value = cat(second, source[block_start:middle])
			}
			append(&edits, Edit{block_start, block_end, value})
			if len(buffer.snapshot.sels) == 1 {
				apply_edits(app, edits[:])
				point(
					buffer,
					operation == "alt-up" ? block_start : block_start + len(value) - len(source[start:end]),
				)
				return
			}
		}
	}
	apply_edits(app, edits[:])
}
