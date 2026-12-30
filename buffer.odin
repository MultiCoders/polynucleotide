package main

import "base:runtime"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:time"
import "core:unicode/utf8"

// Both endpoints are inclusive byte offsets at grapheme boundaries.
// len(text) represents the empty position at EOF.
Sel :: struct {
	anchor, cursor: int,
}

Snap :: struct {
	text: string,
	sels: []Sel,
}

// One undo or redo step. Replacing a single range of the text it was taken
// from, and restoring the selections, gives the state it leads to.
Step :: struct {
	start, end_exclusive: int,
	text:                 string,
	sels:                 []Sel,
}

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
	recovery_checksum:            [32]byte,
	recovery_failed:              bool,
	alias:                        string,
	disk:                         Disk,
	snapshot:                     Snap,
	// The state before the latest group of edits, or empty. It stays whole while
	// the group can still grow and then becomes the last step in past.
	before:                       Snap,
	past, future:                 [dynamic]Step,
	top:                          int,
	conflict, paused, recovering: bool,
	journal, failed:              bool,
	edited, journal_started:      time.Tick,
	journal_failed:               time.Tick,
	journal_retry:                time.Duration, // Zero unless waiting for a busy directory.
	layout:                       Layout_Cache,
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

Writing_Width :: enum {
	Full,
	Centered,
	Insert_Only,
}

App :: struct {
	using settings:                               Settings,
	query_cursor, confirm_top:                    int,
	state_home:                                   string,
	root:                                         string,
	buffer:                                       ^Buffer,
	buffers:                                      [dynamic]^Buffer,
	back, forward:                                [dynamic]Jump,
	mode:                                         Mode,
	panel:                                        Panel,
	width, height, count:                         int,
	prefix, prompt, query, message, search:       string,
	last_action, last_insert, typing:             string,
	before_insert:                                []Sel,
	register_index:                               u8,
	registers:                                    [256]string,
	quit, grouped, osc, ready:                    bool,
	repeats_line_selection:                       bool, // The previous command was x.
	watch:                                        linux.Fd,
	review:                                       Review,
	review_mem, picker_mem:                       virtual.Arena,
	choices:                                      []Choice,
	choice:                                       int,
	confirm, destination, heading, approved_path: string,
	scratch:                                      Buffer,
	index_mem:                                    virtual.Arena,
	notes:                                        []Note,
	stale:                                        bool,
	journal_job:                                  Journal_Job,
}

// The event loop releases its frame allocator after each batch of keys.
// Snapshots and other values that survive a frame have explicit ownership.
heap :: runtime.heap_allocator
keep :: proc(text: string) -> string {
	return strings.clone(text, heap())
}

put :: proc(destination: ^string, text: string) {
	v := keep(text)
	delete(destination^, heap())
	destination^ = v
}

say :: proc(app: ^App, text: string) {
	put(&app.message, text)
}

current :: proc(app: ^App) -> ^Buffer {
	if app.panel == .Manual {
		return &app.scratch
	}
	return app.buffer
}

dirty :: proc(buffer: ^Buffer) -> bool {
	return buffer.snapshot.text != buffer.disk.text || !buffer.disk.exists
}

clone_snap :: proc(snapshot: Snap) -> Snap {
	return {keep(snapshot.text), slice.clone(snapshot.sels, heap())}
}

free_snap :: proc(snapshot: Snap) {
	delete(snapshot.text, heap())
	delete(snapshot.sels, heap())
}

free_step :: proc(step: Step) {
	delete(step.text, heap())
	delete(step.sels, heap())
}

clear_stack :: proc(stack: ^[dynamic]Step) {
	for step in stack^ {
		free_step(step)
	}
	clear(stack)
}

// The step that leads from one state to another.
step_between :: proc(from, to: Snap) -> Step {
	prefix := common_prefix(from.text, to.text)
	suffix := common_suffix(from.text[prefix:], to.text[prefix:])
	return {
		start = prefix,
		end_exclusive = len(from.text) - suffix,
		text = keep(to.text[prefix:len(to.text) - suffix]),
		sels = slice.clone(to.sels, heap()),
	}
}

step_text :: proc(
	source: string,
	step: Step,
	allocator := context.allocator,
) -> (
	string,
	runtime.Allocator_Error,
) {
	return strings.concatenate(
		{source[:step.start], step.text, source[step.end_exclusive:]},
		allocator,
	)
}

// End the latest group of edits. Its text must not change afterwards without
// a new checkpoint, because the step only fits the text it was taken from.
finish_step :: proc(buffer: ^Buffer) {
	if len(buffer.before.sels) == 0 {
		return
	}
	append(&buffer.past, step_between(buffer.snapshot, buffer.before))
	free_snap(buffer.before)
	buffer.before = {}
}

// Store whole states, oldest first, as steps back from the current one.
append_steps :: proc(stack: ^[dynamic]Step, states: []Snap, current: Snap) {
	for state, index in states {
		newer := index + 1 < len(states) ? states[index + 1] : current
		append(stack, step_between(newer, state))
	}
}

// Rebuild whole states, oldest first. Stops once they exceed what a journal
// can hold, or at the saved text if given.
whole_states :: proc(newest: Snap, steps: []Step, saved: Maybe(string) = nil) -> []Snap {
	states := [dynamic]Snap{}
	state := newest
	size := 0
	#reverse for step in steps {
		if size > HISTORY_LIMIT || state.text == saved {
			break
		}
		text, err := step_text(state.text, step)
		if err != nil {
			break
		}
		state = {text, step.sels}
		size += len(text)
		append(&states, state)
	}
	slice.reverse(states[:])
	return states[:]
}

init_buf :: proc(buffer: ^Buffer, text: string) {
	buffer.snapshot = clone_snap(Snap{text, []Sel{{0, 0}}})
	buffer.past = make([dynamic]Step, heap())
	buffer.future = make([dynamic]Step, heap())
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
	if !buffer.journal {
		buffer.journal_started = buffer.edited
	}
	buffer.journal = true
	buffer.failed = false
}

checkpoint :: proc(app: ^App) {
	buffer := current(app)
	grouped := app.mode == .Insert && app.grouped
	// Undoing while inserting ends the group, so typing again starts another.
	if !grouped || len(buffer.before.sels) == 0 {
		finish_step(buffer)
		if len(buffer.past) == HISTORY_STEPS {
			free_step(buffer.past[0])
			ordered_remove(&buffer.past, 0)
		}
		previous := buffer.snapshot
		if app.mode == .Insert && !grouped && len(app.before_insert) > 0 {
			previous.sels = app.before_insert
		}
		buffer.before = clone_snap(previous)
		clear_stack(&buffer.future)
		app.grouped = app.mode == .Insert
	}
	touch(buffer)
}

undo :: proc(buffer: ^Buffer, redo: bool) {
	finish_step(buffer)
	from, to := &buffer.past, &buffer.future
	if redo {
		from, to = to, from
	}
	if len(from^) == 0 {
		return
	}
	step := from[len(from^) - 1]
	source := buffer.snapshot
	text, err := step_text(source.text, step, heap())
	if err != nil {
		return
	}
	pop(from)
	append(
		to,
		Step {
			start = step.start,
			end_exclusive = step.start + len(step.text),
			text = keep(source.text[step.start:step.end_exclusive]),
			sels = source.sels,
		},
	)
	buffer.snapshot = {text, step.sels}
	delete(source.text, heap())
	delete(step.text, heap())
	touch(buffer)
}

selection_start :: proc(selection: Sel) -> int {
	return min(selection.anchor, selection.cursor)
}

selection_end :: proc(selection: Sel) -> int {
	return max(selection.anchor, selection.cursor)
}

// Clamp to the start of a grapheme, including a two-byte CRLF.
boundary :: proc(source: string, cursor: int) -> int {
	at := clamp(cursor, 0, len(source))
	if at == len(source) {
		return at
	}
	return prev_char(source, at + 1)
}

select_all :: proc(buffer: ^Buffer, items: []Sel) {
	if len(items) == 0 {
		return
	}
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
		} else {
			sorted[unique_count] = selection
			unique_count += 1
		}
	}
	fresh := slice.clone(sorted[:unique_count], heap())
	delete(buffer.snapshot.sels, heap())
	buffer.snapshot.sels = fresh
}

point :: proc(buffer: ^Buffer, cursor: int) {
	position := boundary(buffer.snapshot.text, cursor)
	select_all(buffer, []Sel{{position, position}})
}

replace_doc :: proc(app: ^App, text: string) {
	buffer := current(app)
	checkpoint(app)
	cursor := buffer.snapshot.sels[0].cursor
	put(&buffer.snapshot.text, text)
	point(buffer, cursor)
}

Edit :: struct {
	start, end_exclusive: int,
	value:                string,
}

// Apply a batch against the same source, then translate each caret once.
apply_edits :: proc(app: ^App, edits: []Edit) {
	if len(edits) == 0 {
		return
	}
	buffer := current(app)
	source := buffer.snapshot.text
	size := len(source)
	position := 0
	for edit in edits {
		if edit.start < position ||
		   edit.end_exclusive < edit.start ||
		   edit.end_exclusive > len(source) {
			say(app, "Overlapping or invalid edits · no changes applied")
			return
		}
		size += len(edit.value) - (edit.end_exclusive - edit.start)
		position = edit.end_exclusive
	}
	// Write the new text once, straight into the memory that will hold it.
	output, err := make([]byte, size, heap())
	if err != nil {
		say(app, "Not enough memory · no changes applied")
		return
	}
	points := make([]Sel, len(edits))
	caret := 0
	position = 0
	for edit, index in edits {
		caret += copy(output[caret:], source[position:edit.start])
		caret += copy(output[caret:], edit.value)
		position = edit.end_exclusive
		points[index] = {caret, caret}
	}
	copy(output[caret:], source[position:])
	result := string(output)
	if result != source {
		checkpoint(app)
		delete(buffer.snapshot.text, heap())
		buffer.snapshot.text = result
	} else {
		delete(output, heap())
		result = source
	}
	for &selection in points {
		cursor := boundary(result, selection.cursor)
		if cursor < selection.cursor && app.mode == .Insert {
			cursor = next_char(result, cursor)
		}
		selection = {cursor, cursor}
	}
	select_all(buffer, points)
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

line_start :: proc(source: string, cursor: int) -> int {
	return strings.last_index_byte(source[:cursor], '\n') + 1
}

line_after :: proc(source: string, cursor: int) -> int {
	i := strings.index_byte(source[cursor:], '\n')
	return i < 0 ? len(source) : cursor + i + 1
}

line_end :: proc(source: string, cursor: int) -> int {
	i := strings.index_byte(source[cursor:], '\n')
	if i < 0 {
		return len(source)
	}
	return cursor + i - (i > 0 && source[cursor + i - 1] == '\r' ? 1 : 0)
}

newline :: proc(source: string) -> string {
	i := strings.index_byte(source, '\n')
	return i > 0 && source[i - 1] == '\r' ? "\r\n" : "\n"
}

cat :: proc(pieces: ..string) -> string {
	return strings.concatenate(pieces)
}

// Merge adjacent selected lines before moving a block. This avoids
// overlapping edits when several cursors touch the same or adjacent lines.
Line_Block :: struct {
	start, after: int,
}

line_blocks :: proc(snapshot: Snap) -> []Line_Block {
	blocks := [dynamic]Line_Block{}
	for selection in snapshot.sels {
		start := line_start(snapshot.text, selection_start(selection))
		after := line_after(snapshot.text, selection_end(selection))
		if len(blocks) > 0 && start <= blocks[len(blocks) - 1].after {
			blocks[len(blocks) - 1].after = after
		} else {
			append(&blocks, Line_Block{start, after})
		}
	}
	return blocks[:]
}

line_edit :: proc(app: ^App, operation: string) {
	buffer := current(app)
	source := buffer.snapshot.text
	edits := [dynamic]Edit{}
	moved := [dynamic]Sel{}
	for block in line_blocks(buffer.snapshot) {
		if operation == ">" || operation == "<" {
			offset := block.start
			for {
				if operation == ">" {
					append(&edits, Edit{offset, offset, "    "})
				} else {
					end := offset
					if end < len(source) && source[end] == '\t' {
						end += 1
					} else {
						for end < min(offset + 4, len(source)) && source[end] == ' ' {
							end += 1
						}
					}
					append(&edits, Edit{offset, end, ""})
				}
				offset = line_after(source, offset)
				if offset >= block.after {
					break
				}
			}
			continue
		}

		start, middle, after := block.start, block.after, line_after(source, block.after)
		if operation == "alt-up" {
			if block.start == 0 || block.start == len(source) {
				append(&moved, Sel{start, start})
				continue
			}
			start, middle, after = line_start(source, block.start - 1), block.start, block.after
		} else if middle == len(source) {
			append(&moved, Sel{start, start})
			continue
		}
		// Keep the terminating newline (or its absence) at the end of the document.
		split := prev_char(source, middle)
		first, second := source[start:split], source[middle:after]
		separator := source[split:middle]
		if strings.has_suffix(second, "\n") {
			second = source[middle:prev_char(source, after)]
		}
		ending := source[middle + len(second):after]
		append(&edits, Edit{start, after, cat(second, separator, first, ending)})
		position := operation == "alt-up" ? start : start + len(second) + len(separator)
		append(&moved, Sel{position, position})
	}
	apply_edits(app, edits[:])
	select_all(buffer, moved[:])
}

// Offsets in the editor are byte offsets. CRLF, combining sequences and
// emoji joined with ZWJ must each take one step in either direction.
next_char :: proc(source: string, cursor: int) -> int {
	if cursor >= len(source) {
		return len(source)
	}
	if cursor < 0 {
		return 0
	}
	if source[cursor] < 128 && (cursor + 1 == len(source) || source[cursor + 1] < 128) {
		if source[cursor] == '\r' && cursor + 1 < len(source) && source[cursor + 1] == '\n' {
			return cursor + 2
		}
		return cursor + 1
	}
	iterator := utf8.decode_grapheme_iterator_make(source[cursor:])
	text, _, _ := utf8.decode_grapheme_iterate(&iterator)
	return cursor + len(text)
}

prev_char :: proc(source: string, cursor: int) -> int {
	if cursor <= 0 || len(source) == 0 {
		return 0
	}
	// Forward segmentation needs context (e.g. pairs of regional indicators).
	// Start at a known boundary between ASCII bytes or at the start of text.
	start := min(cursor, len(source)) - 1
	for start > 0 {
		if source[start - 1] == '\n' {
			break
		}
		if source[start - 1] < 128 &&
		   source[start] < 128 &&
		   !(source[start - 1] == '\r' && source[start] == '\n') {break}
		start -= 1
	}
	for {
		after := next_char(source, start)
		if after >= cursor || after == len(source) {
			return start
		}
		start = after
	}
}

grapheme_width :: proc(text: string) -> int {
	if len(text) == 1 {
		return 1
	}
	// Emoji presentation may widen a normally narrow symbol (e.g. a heart).
	if strings.contains(text, "\uFE0F") {
		return 2
	}
	_, _, width := utf8.grapheme_count(text)
	return max(1, width)
}
