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

vertical :: proc(rows: []Row, cursor, delta: int) -> int {
	y, x := cell_at(rows, cursor)
	row := rows[clamp(y + delta, 0, len(rows) - 1)]
	last := row.start
	for cell in row.cells {
		last = cell.start
		if x < cell.width {
			break
		}
		x -= cell.width
	}
	return last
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
		for cursor > 0 &&
		    kind(source, cursor) ==
			    kind(source, prev_char(source, cursor)) {cursor = prev_char(source, cursor)}
		return cursor
	}
	if key == "w" {
		category := kind(source, cursor)
		for cursor < len(source) &&
		    kind(source, cursor) == category {cursor = next_char(source, cursor)}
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
		for start > 0 &&
		    kind(source, prev_char(source, start)) == category {start = prev_char(source, start)}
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
		if start < len(source) && source[start] == key[0] {end += 1} else {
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

motion :: proc(app: ^App, key: string, count: int, argument := "") {
	buffer := current(app)
	source := buffer.snapshot.text
	rows: []Row
	if key == "up" || key == "down" || key == "C" || key == "pageup" || key == "pagedown" {
		rows = layout(source, app.width, positions(buffer), app.raw)
	}
	result := [dynamic]Sel{}
	for selection in buffer.snapshot.sels {
		cursor := selection.cursor
		anchor := selection.anchor
		extend := app.mode == .Select
		if key == "C" {
			append(&result, selection)
		}
		for step in 0 ..< count {
			old := cursor
			switch key {
			case "left":
				cursor = prev_char(source, cursor)
			case "right":
				cursor = next_char(source, cursor)
			case "up", "down", "C", "pageup", "pagedown":
				delta := key == "up" || key == "pageup" ? -1 : 1
				if strings.has_prefix(key, "page") {
					delta *= max(1, app.height - 2)
				}
				cursor = vertical(rows, cursor, delta)
			case "home", "gh":
				cursor = line_start(source, cursor)
			case "end", "gl":
				cursor = line_end(source, cursor)
			case "gg":
				cursor = 0
			case "ge":
				cursor = len(source)
			case "mm":
				cursor = pair(source, cursor)
			case "w", "b", "e":
				cursor = word(source, cursor, key)
				if !extend {
					anchor = old
					extend = true
				}
			case "x":
				if !extend {
					anchor = line_start(source, cursor)
					extend = true
				}
				if cursor == prev_char(source, line_after(source, cursor)) &&
				   (selection.anchor != selection.cursor || step > 0) {
					cursor = next_char(source, cursor)
				}
				cursor = max(
					line_start(source, cursor),
					prev_char(source, line_after(source, cursor)),
				)
			case "f", "F", "t", "T":
				forward := key == "f" || key == "t"
				candidate := forward ? next_char(source, cursor) : prev_char(source, cursor)
				for candidate != cursor && candidate < len(source) {
					if strings.has_prefix(source[candidate:], argument) {
						cursor = candidate
						if key == "t" {
							cursor = prev_char(source, candidate)
						}
						if key == "T" {
							cursor = next_char(source, candidate)
						}
						if !extend {
							anchor = old
							extend = true
						}
						break
					}
					if !forward && candidate == 0 {
						break
					}
					candidate =
						forward ? next_char(source, candidate) : prev_char(source, candidate)
				}
			}
			if old == cursor && key != "x" {
				break
			}
		}
		if key == "w" && cursor > selection.cursor {
			cursor = prev_char(source, cursor)
		}
		append(&result, Sel{extend ? anchor : cursor, cursor})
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
	for capture, match_index in regex.match_iterator(&iterator) {
		if len(capture.pos) == 0 {
			break
		}
		start, end := capture.pos[0][0], capture.pos[0][1]
		if match_index > len(source) + 1 {
			break
		}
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
				start, end := start + hit.anchor, start + hit.cursor
				if operation == "s" {
					append(&sels, Sel{start, end})
				} else if start > at {
					append(&sels, Sel{at, prev_char(source, start)})
				}
				at = next_char(source, end)
			}
			if operation == "S" && at < end {append(&sels, Sel{at, prev_char(source, end)})}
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
	     "x",
	     "C":
		motion(app, key, count)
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
		modify(app, key, app.registers[app.register_index])
		app.register_index = 0
		put(&app.last_action, key)
	case ".":
		action := strings.clone(app.last_action)
		if action == "d" || action == "p" || action == "P" {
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
