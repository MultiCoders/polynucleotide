package main

import "core:fmt"
import "core:strings"

Overlay :: struct {
	x, y, width, height: int,
}

// Fill each row, including unused space. Clearing to end of line would
// erase the document outside the box.
draw_overlay :: proc(output: ^strings.Builder, box: Overlay, title: string) {
	rule := strings.repeat("─", box.width - 2)
	blank := strings.repeat(" ", box.width - 2)
	move_to(output, box.y, box.x)
	strings.write_string(output, "\x1b[0m" + BG_POPUP + GREY2 + "┌" + FG)
	used := clip(output, title, box.width - 2)
	fmt.sbprintf(output, "%s%s┐", GREY2, rule[used * len("─"):])
	for row in 1 ..< box.height - 1 {
		move_to(output, box.y + row, box.x)
		fmt.sbprintf(output, "│%s│", blank)
	}
	move_to(output, box.y + box.height - 1, box.x)
	fmt.sbprintf(output, "└%s┘", rule)
}

Key_Hint :: struct {
	key, action: string,
}

hints_overlay :: proc(app: ^App, output: ^strings.Builder) {
	title: string
	hints: []Key_Hint
	switch app.prefix {
	case " ":
		title = "Space"
		hints = []Key_Hint {
			{"f", "Open file picker"},
			{"b", "Open buffer picker"},
			{"/", "Search notes"},
			{"c", "Show categories"},
			{"l", "Show backlinks"},
			{"x", "Toggle task"},
			{"r", "Toggle raw source"},
			{"z", "Toggle centered writing"},
		}
		if app.panel == .Manual {
			hints = hints[5:]
		}
	case "g":
		title = "Goto"
		hints = []Key_Hint {
			{"g", "File start"},
			{"e", "File end"},
			{"h", "Line start"},
			{"l", "Line end"},
		}
	case "m":
		title = "Match"
		hints = []Key_Hint{{"m", "Matching pair"}, {"i", "Select inside"}, {"a", "Select around"}}
	case "mi", "ma":
		title = app.prefix == "mi" ? "Select inside" : "Select around"
		hints = []Key_Hint{{"w", "Word"}, {"([{<", "Bracket pair"}, {"\"'`", "Quoted text"}}
	case:
		return
	}

	// All binding names and descriptions here are ASCII.
	key_width, action_width := 0, 0
	for hint in hints {
		key_width = max(key_width, len(hint.key))
		action_width = max(action_width, len(hint.action))
	}
	width := min(app.width, key_width + action_width + 7)
	height := min(app.height - 2, len(hints) + 2)
	if width < 8 || height < 3 {
		return
	}
	box := Overlay{app.width - width, app.height - 2 - height, width, height}
	draw_overlay(output, box, title)
	for hint, index in hints[:height - 2] {
		move_to(output, box.y + 1 + index, box.x + 2)
		strings.write_string(output, GREEN)
		clip(output, hint.key, width - 4)
		action_column := key_width + 5
		if action_column < width - 1 {
			move_to(output, box.y + 1 + index, box.x + action_column)
			strings.write_string(output, FG)
			clip(output, hint.action, width - action_column - 1)
		}
	}
	strings.write_string(output, "\x1b[0m")
}

picker_box :: proc(app: ^App) -> Overlay {
	width := app.width - 2 * (app.width / 20)
	height := min(app.height, max(5, app.height * 4 / 5))
	return {(app.width - width) / 2, (app.height - height) / 2, width, height}
}

picker_page_size :: proc(app: ^App) -> int {
	box := picker_box(app)
	if box.width < 8 || box.height < 5 {
		return max(1, box.height - 1)
	}
	// Two borders, a query and a separator.
	return box.height - 4
}

// Keep a whole terminal cell available for the cursor, even when a wide
// character straddles the left edge of the visible query.
picker_query :: proc(app: ^App, output: ^strings.Builder, width: int) -> int {
	start := app.query_cursor
	column := 0
	for start > 0 {
		prev := prev_char(app.query, start)
		size := grapheme_width(display_text(app.query[prev:start]))
		if column + size >= width {
			break
		}
		column += size
		start = prev
	}
	clip(output, app.query[start:], width)
	return column
}

picker_rows :: proc(app: ^App, output: ^strings.Builder, choices: []Choice, area: Overlay) {
	if len(choices) == 0 {
		move_to(output, area.y, area.x)
		strings.write_string(output, GREY1)
		clip(output, "No matches", area.width)
		return
	}
	// Keep the selected row on screen even after resizing.
	top := clamp(app.choice - area.height / 2, 0, max(0, len(choices) - area.height))
	for choice, row in choices[top:min(top + area.height, len(choices))] {
		move_to(output, area.y + row, area.x)
		selected := top + row == app.choice
		strings.write_string(output, selected ? BG_SELECTED + BG0 : BG_POPUP + FG)
		if area.width >= 6 {
			strings.write_string(output, selected ? " > " : "   ")
		}
		width := area.width >= 6 ? area.width - 3 : area.width
		used := clip(output, choice.label, width)
		if selected {
			strings.write_string(output, strings.repeat(" ", width - used))
		}
	}
}

// Read the selected in-memory snapshot so the preview includes unsaved
// changes and opening a picker never reads a new path.
buffer_preview :: proc(output: ^strings.Builder, box: Overlay, choices: []Choice, index: int) {
	draw_overlay(output, box, "")
	if len(choices) == 0 {
		return
	}
	snapshot := choices[index].buffer.snapshot
	text := snapshot.text
	active := len(snapshot.sels) > 0 ? line_start(text, snapshot.sels[0].cursor) : 0
	start := active
	for _ in 0 ..< (box.height - 2) / 2 {
		if start == 0 {
			break
		}
		start = line_start(text, start - 1)
	}
	for row in 1 ..< box.height - 1 {
		move_to(output, box.y + row, box.x + 2)
		strings.write_string(output, start == active ? GREEN : FG)
		clip(output, text[start:line_end(text, start)], box.width - 4)
		start = line_after(text, start)
		if start >= len(text) {
			break
		}
	}
}

picker_overlay :: proc(app: ^App, output: ^strings.Builder) -> (row, column: int) {
	choices := filtered_choices(app)
	box := picker_box(app)
	page := picker_page_size(app)
	row, column = box.y, box.x
	width := box.width
	if box.width >= 8 && box.height >= 5 {
		if box.width >= 72 && len(app.choices) > 0 && app.choices[0].buffer != nil {
			list_width := box.width / 2
			preview := Overlay{box.x + list_width, box.y, box.width - list_width, box.height}
			buffer_preview(output, preview, choices, app.choice)
			box.width = list_width
		}
		draw_overlay(output, box, app.prompt)
		move_to(output, box.y + 2, box.x + 1)
		strings.write_string(output, strings.repeat("─", box.width - 2))
		picker_rows(app, output, choices, {box.x + 1, box.y + 3, box.width - 2, page})
		row, column = box.y + 1, box.x + 2
		width = box.width - 4
		count := fmt.aprintf("%d/%d", len(choices), len(app.choices))
		if width >= len(count) + 5 {
			move_to(output, row, column + width - len(count))
			strings.write_string(output, BG_POPUP + GREY2)
			strings.write_string(output, count)
			width -= len(count) + 1
		}
	} else {
		// In tiny terminals favor a working filter and selected row.
		strings.write_string(output, "\x1b[0m" + BG_POPUP)
		for y in 0 ..< box.height {
			move_to(output, box.y + y, box.x)
			strings.write_string(output, strings.repeat(" ", width))
		}
		if box.height > 1 {
			picker_rows(app, output, choices, {box.x, box.y + 1, width, page})
		}
	}
	move_to(output, row, column)
	strings.write_string(output, BG_POPUP + FG)
	column += picker_query(app, output, width)
	strings.write_string(output, "\x1b[0m")
	return
}
