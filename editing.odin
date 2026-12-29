package main

import "core:slice"
import "core:strings"
import "core:text/regex"
import "core:unicode"
import "core:unicode/utf8"

positions :: proc(buffer: ^Buffer) -> []int {
	cursors := make([]int, len(buffer.snapshot.sels))
	for selection, i in buffer.snapshot.sels {
		cursors[i] = selection.cursor
	}
	return cursors
}

cell_at :: proc(rows: []Row, cursor: int) -> (int, int) {
	for row, row_index in rows {
		if row_index + 1 < len(rows) && rows[row_index + 1].start <= cursor {
			continue
		}
		x := 0
		for cell in row.cells {
			if cell.start >= cursor || cell.end > cursor {
				return row_index, x
			}
			x += cell.width
		}
		return row_index, max(0, x - 1)
	}
	return 0, 0
}

// The source offset shown at a column, or the row's last cell beyond its end.
offset_at :: proc(row: Row, column: int) -> int {
	remaining := column
	offset := row.start
	for cell in row.cells {
		offset = cell.start
		if remaining < cell.width {
			break
		}
		remaining -= cell.width
	}
	return offset
}

vertical :: proc(document: ^Document_Layout, cursor, delta: int) -> int {
	row, column := locate(document, cursor)
	return offset_at(row_at(document, clamp(row + delta, 0, document.row_count - 1)), column)
}

// Resolve the click against the rows on screen before moving the cursor,
// since the move can reveal concealed syntax and shift the text.
click :: proc(app: ^App, screen_row, screen_column: int) {
	if screen_row >= app.height - 1 {
		return // The status line.
	}
	if has_scrollbar(app) && screen_column == app.width - 1 {
		return // The scrollbar only shows the position.
	}
	buffer := current(app)
	document := document_layout(app, buffer)
	row := row_at(&document, clamp(buffer.top + screen_row, 0, document.row_count - 1))
	cursor := offset_at(row, screen_column - row_margin(app, row))
	anchor := app.mode == .Select ? buffer.snapshot.sels[0].anchor : cursor
	select_all(buffer, []Sel{{anchor, cursor}})
	drop_pending_keys(app)
}

// The mouse abandons a half-typed command such as 3 or g.
drop_pending_keys :: proc(app: ^App) {
	put(&app.prefix, "")
	app.count = 0
	app.repeats_line_selection = false
}

kind :: proc(source: string, cursor: int) -> int {
	if cursor >= len(source) {
		return -1
	}
	character, _ := utf8.decode_rune(source[cursor:])
	if unicode.is_space(character) {
		return 0
	}
	return unicode.is_letter(character) || unicode.is_digit(character) || character == '_' ? 1 : 2
}

word :: proc(source: string, at: int, key: string) -> int {
	cursor := at
	if key == "b" {
		cursor = prev_char(source, cursor)
		for cursor > 0 && kind(source, cursor) == 0 {
			cursor = prev_char(source, cursor)
		}
		category := kind(source, cursor)
		for cursor > 0 && kind(source, prev_char(source, cursor)) == category {
			cursor = prev_char(source, cursor)
		}
		return cursor
	}
	if key == "w" {
		category := kind(source, cursor)
		for cursor < len(source) && kind(source, cursor) == category {
			cursor = next_char(source, cursor)
		}
	} else {
		cursor = next_char(source, cursor)
	}
	for cursor < len(source) && kind(source, cursor) == 0 {
		cursor = next_char(source, cursor)
	}
	if key == "e" {
		for cursor < len(source) &&
		    kind(source, cursor) == kind(source, next_char(source, cursor)) {
			cursor = next_char(source, cursor)
		}
	}
	return cursor
}

pair :: proc(source: string, cursor: int) -> int {
	if cursor >= len(source) {
		return cursor
	}
	pairs := "()[]{}<>"
	delimiter_index := strings.index_byte(pairs, source[cursor])
	if delimiter_index < 0 {
		return cursor
	}
	step := delimiter_index % 2 == 0 ? 1 : -1
	depth := 0
	for offset := cursor; offset >= 0 && offset < len(source); offset += step {
		if source[offset] == pairs[delimiter_index] {
			depth += 1
		}
		if source[offset] == pairs[delimiter_index + step] {
			depth -= 1
		}
		if depth == 0 {
			return offset
		}
	}
	return cursor
}

object :: proc(source: string, selection: Sel, key: string, around: bool) -> Sel {
	start, end := selection.cursor, selection.cursor
	if key == "w" {
		category := kind(source, start)
		for start > 0 && kind(source, prev_char(source, start)) == category {
			start = prev_char(source, start)
		}
		for end < len(source) && kind(source, end) == category {
			end = next_char(source, end)
		}
		if around {
			for end < len(source) && kind(source, end) == 0 {
				end = next_char(source, end)
			}
		}
		return {start, max(start, prev_char(source, end))}
	}
	if len(key) != 1 {
		return selection
	}
	if strings.contains("\"'\x60", key) {
		if start < len(source) && source[start] == key[0] {
			end += 1
		} else {
			start = strings.last_index_byte(source[:start], key[0])
			if start < 0 {
				return selection
			}
		}
		i := strings.index_byte(source[end:], key[0])
		if i < 0 {
			return selection
		}
		end += i
	} else {
		chars := "()[]{}<>"
		i := strings.index_byte(chars, key[0])
		if i < 0 {
			return selection
		}
		for {
			if start < len(source) && source[start] == chars[i - i % 2] {
				end = pair(source, start)
				if end > start && end >= selection.cursor {
					break
				}
			}
			if start == 0 {
				return selection
			}
			start = prev_char(source, start)
		}
	}
	if !around {
		start = next_char(source, start)
		end = prev_char(source, end)
	}
	if start > end {
		return selection
	}
	return {start, end}
}

// Find the counted occurrence first. Stopping short after each step of a
// till motion would repeatedly find the same delimiter.
find_character :: proc(
	source: string,
	start: int,
	key, argument: string,
	count: int,
) -> (
	int,
	bool,
) {
	forward := key == "f" || key == "t"
	remaining := count
	cursor := start
	for {
		candidate := forward ? next_char(source, cursor) : prev_char(source, cursor)
		if candidate == cursor || candidate == len(source) {
			return start, false
		}
		cursor = candidate
		if !strings.has_prefix(source[cursor:], argument) {
			continue
		}
		remaining -= 1
		if remaining == 0 {
			if key == "t" {
				cursor = prev_char(source, cursor)
			}
			if key == "T" {
				cursor = next_char(source, cursor)
			}
			return cursor, true
		}
	}
}

// A selected blank line is a single newline, the same as a plain cursor on
// it. Only a repeated x can tell that the line is already selected.
line_selection :: proc(source: string, selection: Sel, count: int, extend, repeated: bool) -> Sel {
	anchor := selection.anchor
	cursor := selection.cursor
	start := line_start(source, cursor)
	if !extend {
		anchor = min(start, selection_start(selection))
	}
	after := line_after(source, cursor)
	selected :=
		selection.anchor <= start &&
		(repeated || selection.anchor != cursor) &&
		cursor == prev_char(source, after)
	extra := selected ? count : count - 1
	for _ in 0 ..< extra {
		if after == len(source) {
			break
		}
		after = line_after(source, after)
	}
	return {anchor, max(start, prev_char(source, after))}
}

select_lines :: proc(app: ^App, count: int, repeated: bool) {
	buffer := current(app)
	extend := app.mode == .Select
	for &selection in buffer.snapshot.sels {
		selection = line_selection(buffer.snapshot.text, selection, count, extend, repeated)
	}
	select_all(buffer, buffer.snapshot.sels)
}

motion :: proc(app: ^App, key: string, count: int, argument := "") {
	buffer := current(app)
	source := buffer.snapshot.text
	document: Document_Layout
	switch key {
	case "up", "down", "C", "pageup", "pagedown":
		document = document_layout(app, buffer)
	}
	result := [dynamic]Sel{}
	for selection in buffer.snapshot.sels {
		cursor := selection.cursor
		anchor := app.mode == .Select ? selection.anchor : cursor
		switch key {
		case "f", "F", "t", "T":
			found: bool
			cursor, found = find_character(source, cursor, key, argument, count)
			if !found {
				append(&result, selection)
				continue
			}
		case "w", "e", "b":
			if key == "w" {
				next := next_char(source, cursor)
				if next == len(source) {
					append(&result, selection)
					continue
				}
				// The next word starts right after the cursor. Step onto it,
				// or a one-character word would select itself forever.
				if word(source, cursor, "w") == next {
					cursor = next
					if app.mode != .Select {
						anchor = cursor
					}
				}
			}
			for _ in 0 ..< count {
				next := word(source, cursor, key)
				if next == cursor {
					break
				}
				cursor = next
			}
			if key == "w" && cursor > anchor {
				cursor = prev_char(source, cursor)
			}
		case "C":
			append(&result, selection)
			anchor = vertical(&document, selection.anchor, count)
			cursor = vertical(&document, cursor, count)
		case:
			switch key {
			case "left", "right":
				for _ in 0 ..< count {
					next := key == "left" ? prev_char(source, cursor) : next_char(source, cursor)
					if next == cursor {
						break
					}
					cursor = next
				}
			case "up", "down", "pageup", "pagedown":
				delta := key == "up" || key == "pageup" ? -count : count
				if strings.has_prefix(key, "page") {
					delta *= max(1, app.height - 2)
				}
				cursor = vertical(&document, cursor, delta)
			case "home", "gh":
				cursor = line_start(source, cursor)
			case "end", "gl":
				cursor = line_end(source, cursor)
			case "gg", "G":
				cursor = 0
				for _ in 1 ..< count {
					if cursor == len(source) {
						break
					}
					cursor = line_after(source, cursor)
				}
			case "ge":
				cursor = len(source)
			case "mm":
				cursor = pair(source, cursor)
			}
			if app.mode != .Select {
				anchor = cursor
			}
		}
		append(&result, Sel{anchor, cursor})
	}
	select_all(buffer, result[:])
}

matches :: proc(source, pattern: string) -> ([]Sel, bool) {
	if pattern == "" {
		return nil, false
	}
	iterator, err := regex.create_iterator(source, pattern, {.Unicode, .Multiline})
	if err != nil {
		return nil, false
	}
	result := [dynamic]Sel{}
	for capture in regex.match_iterator(&iterator) {
		if len(capture.pos) == 0 {
			break
		}
		start, end := capture.pos[0][0], capture.pos[0][1]
		if end > start && start >= 0 && end <= len(source) {
			append(&result, Sel{boundary(source, start), boundary(source, end - 1)})
		}
	}
	return result[:], true
}

search :: proc(app: ^App, operation, pattern: string) {
	buffer := app.buffer
	source := buffer.snapshot.text
	put(&app.search, pattern)
	if operation == "s" || operation == "S" {
		sels := [dynamic]Sel{}
		for selection in buffer.snapshot.sels {
			start, end := selection_start(selection), next_char(source, selection_end(selection))
			hits, ok := matches(source[start:end], pattern)
			if !ok {
				say(app, "Invalid regular expression")
				return
			}
			at := start
			for hit in hits {
				hit_start, hit_end := start + hit.anchor, start + hit.cursor
				if operation == "s" {
					append(&sels, Sel{hit_start, hit_end})
				} else if hit_start > at {
					append(&sels, Sel{at, prev_char(source, hit_start)})
				}
				at = next_char(source, hit_end)
			}
			if operation == "S" && at < end {
				append(&sels, Sel{at, prev_char(source, end)})
			}
		}
		if len(sels) == 0 {
			say(app, "No matches")
		} else {
			select_all(buffer, sels[:])
		}
		return
	}
	hits, ok := matches(source, pattern)
	if !ok {
		say(app, "Invalid regular expression")
		return
	}
	if len(hits) == 0 {
		say(app, "No matches")
		return
	}
	cursor := buffer.snapshot.sels[0].cursor
	best := hits[0]
	if operation == "N" {
		best = hits[len(hits) - 1]
		#reverse for hit in hits {
			if hit.anchor < selection_start(buffer.snapshot.sels[0]) {
				best = hit
				break
			}
		}
	} else {
		for hit in hits {
			if hit.anchor > cursor {
				best = hit
				break
			}
		}
	}
	select_all(buffer, []Sel{best})
}

yank :: proc(app: ^App) {
	buffer := current(app)
	output := strings.builder_make()
	for selection, i in buffer.snapshot.sels {
		if i > 0 {
			strings.write_string(&output, newline(buffer.snapshot.text))
		}
		strings.write_string(
			&output,
			buffer.snapshot.text[selection_start(selection):next_char(
				buffer.snapshot.text,
				selection_end(selection),
			)],
		)
	}
	put(&app.registers[app.register_index], strings.to_string(output))
	app.register_index = 0
}

toggle_task :: proc(app: ^App) {
	buffer := current(app)
	if source_language(buffer) != .Unknown {
		say(app, "Task toggling requires Markdown")
		return
	}
	source := buffer.snapshot.text
	edits := [dynamic]Edit{}
	blocks := line_blocks(buffer.snapshot)
	for mark in markdown(source) {
		if mark.kind != .Checked && mark.kind != .Unchecked {
			continue
		}
		for len(blocks) > 0 && blocks[0].after <= mark.start {
			blocks = blocks[1:]
		}
		if len(blocks) == 0 {
			break
		}
		if blocks[0].start <= mark.start {
			value := mark.kind == .Checked ? " " : "x"
			append(&edits, Edit{mark.start + 1, mark.start + 2, value})
		}
	}
	if len(edits) == 0 {
		say(app, "No task on selected lines")
	}
	apply_edits(app, edits[:])
}

start_insert :: proc(app: ^App, key: string) {
	buffer := current(app)
	app.mode = .Insert
	app.grouped = false
	put(&app.typing, "")
	put(&app.last_action, key)
	app.before_insert = slice.clone(buffer.snapshot.sels, heap())
	if key == "c" {
		yank(app)
		modify(app, "replace", "")
		return
	}
	for &selection in buffer.snapshot.sels {
		cursor := selection_start(selection)
		if key == "a" {
			cursor = next_char(buffer.snapshot.text, selection_end(selection))
		}
		if key == "A" {
			cursor = line_end(buffer.snapshot.text, selection.cursor)
		}
		if key == "I" {
			cursor = line_start(buffer.snapshot.text, selection.cursor)
		}
		selection = {cursor, cursor}
	}
	select_all(buffer, buffer.snapshot.sels)
}

finish_insert :: proc(app: ^App) {
	if app.mode == .Insert {
		put(&app.last_insert, app.typing)
		delete(app.before_insert, heap())
		app.before_insert = nil
	}
	app.mode = .Normal
	app.grouped = false
}

type_text :: proc(app: ^App, value: string) {
	if !note_text(value) {
		say(app, "Invalid UTF-8")
		return
	}
	modify(app, "insert", value)
	put(&app.typing, cat(app.typing, value))
}

begin_prompt :: proc(app: ^App, key: string) {
	put(&app.prompt, key)
	put(&app.query, "")
	app.query_cursor = 0
	app.panel = .Prompt
}

insert_key :: proc(app: ^App, key: string) {
	source := current(app).snapshot.text
	switch key {
	case "left", "right", "up", "down", "home", "end", "pageup", "pagedown":
		motion(app, key, 1)
	case "back":
		modify(app, "back", "")
		put(&app.typing, app.typing[:prev_char(app.typing, len(app.typing))])
	case "del":
		modify(app, "del", "")
	case "enter":
		type_text(app, newline(source))
	case "tab":
		type_text(app, "\t")
	case:
		if is_text(key) {
			type_text(app, key)
		}
	}
}

prefixed_key :: proc(app: ^App, key: string, count: int) {
	prefix := strings.clone(app.prefix)
	put(&app.prefix, "")
	if prefix == "m" && (key == "i" || key == "a") {
		put(&app.prefix, cat(prefix, key))
		return
	}
	app.count = 0
	buffer := current(app)
	switch prefix {
	case "f", "t", "F", "T":
		if is_text(key) {
			motion(app, prefix, count, key)
		}
	case "mi", "ma":
		for &selection in buffer.snapshot.sels {
			selection = object(buffer.snapshot.text, selection, key, prefix == "ma")
		}
		select_all(buffer, buffer.snapshot.sels)
	case "m", "g":
		command := cat(prefix, key)
		switch command {
		case "mm", "gg", "ge", "gh", "gl":
			motion(app, command, count)
		}
	case "\"":
		if len(key) == 1 {
			app.register_index = key[0]
		}
	case " ":
		switch key {
		case "z":
			toggle_center(app)
		case "x":
			toggle_task(app)
		case "r":
			app.raw = !app.raw
		case "f", "b", "/", "c", "l":
			if app.panel == .Edit {
				picker(app, key)
			}
		}
	}
}

edit_key :: proc(app: ^App, key: string, paste := false) {
	buffer := current(app)
	repeats_lines := app.repeats_line_selection
	app.repeats_line_selection = false
	if paste {
		if app.mode == .Insert {
			type_text(app, key)
		} else if note_text(key) {
			modify(app, "insert", key)
		} else {
			say(app, "Invalid UTF-8")
		}
		return
	}
	if key == "esc" || key == "ctrl-c" {
		finish_insert(app)
		put(&app.prefix, "")
		app.count = 0
		app.register_index = 0
		return
	}
	if app.mode == .Insert {
		insert_key(app, key)
		return
	}
	if len(key) == 1 && key[0] >= '0' && key[0] <= '9' && app.prefix == "" {
		app.count = min(10000, app.count * 10 + int(key[0] - '0'))
		app.repeats_line_selection = repeats_lines
		return
	}
	count := max(app.count, 1)
	if app.prefix != "" {
		prefixed_key(app, key, count)
		return
	}
	switch key {
	case "m", "g", "f", "F", "t", "T", "\"", " ":
		put(&app.prefix, key)
		return
	case "left",
	     "right",
	     "up",
	     "down",
	     "pageup",
	     "pagedown",
	     "home",
	     "end",
	     "w",
	     "e",
	     "b",
	     "C",
	     "G":
		motion(app, key, count)
	case "x":
		select_lines(app, count, repeats_lines)
		app.repeats_line_selection = true
	case "v":
		app.mode = app.mode == .Select ? .Normal : .Select
	case "i", "a", "I", "A", "c":
		start_insert(app, key)
	case "d", "del":
		yank(app)
		modify(app, "replace", "")
		app.mode = .Normal
		put(&app.last_action, "d")
	case "y":
		yank(app)
		app.mode = .Normal
		say(app, "Yanked")
	case "p", "P":
		put(&app.last_insert, app.registers[app.register_index])
		modify(app, key, app.last_insert)
		app.register_index = 0
		put(&app.last_action, key)
	case ".":
		action := strings.clone(app.last_action)
		if action == "p" || action == "P" {
			modify(app, action, app.last_insert)
		} else if action == "d" {
			edit_key(app, action)
		} else if action != "" {
			start_insert(app, action)
			type_text(app, app.last_insert)
			finish_insert(app)
		}
	case ">", "<", "alt-up", "alt-down":
		line_edit(app, key)
	case "u", "U":
		for _ in 0 ..< count {
			undo(buffer, key == "U")
		}
	case ";":
		for &selection in buffer.snapshot.sels {
			selection.anchor = selection.cursor
		}
	case "alt-;":
		for &selection in buffer.snapshot.sels {
			selection.anchor, selection.cursor = selection.cursor, selection.anchor
		}
	case ",":
		select_all(buffer, buffer.snapshot.sels[:1])
	case "alt-,":
		if len(buffer.snapshot.sels) > 1 {
			select_all(buffer, buffer.snapshot.sels[1:])
		}
	case "%":
		source := buffer.snapshot.text
		select_all(buffer, []Sel{{0, prev_char(source, len(source))}})
	case ":", "s", "S", "/":
		if app.panel == .Edit {
			begin_prompt(app, key)
		}
	case "n", "N":
		if app.panel == .Edit {
			search(app, key, strings.clone(app.search))
		}
	case "enter":
		if app.panel == .Edit {
			follow(app)
		}
	case "ctrl-o", "tab":
		if app.panel == .Edit {
			jump(app, key == "tab")
		}
	}
	app.count = 0
}
