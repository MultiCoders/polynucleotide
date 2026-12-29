package main

import "core:fmt"
import "core:strings"

// Everforest Dark Medium from Helix (CptPotato and basbebe, based on
// sainnhe's Everforest). Like the local Helix override, leave the document
// background at the terminal default so Monstar retains its transparency.
RESET :: "\x1b[0m"
FG :: "\x1b[38;2;211;198;170m"
RED :: "\x1b[38;2;230;126;128m"
ORANGE :: "\x1b[38;2;230;152;117m"
YELLOW :: "\x1b[38;2;219;188;127m"
GREEN :: "\x1b[38;2;167;192;128m"
AQUA :: "\x1b[38;2;131;192;146m"
BLUE :: "\x1b[38;2;127;187;179m"
PURPLE :: "\x1b[38;2;214;153;182m"
GREY1 :: "\x1b[38;2;133;146;137m"
GREY2 :: "\x1b[38;2;157;169;160m"
BG0 :: "\x1b[38;2;45;53;59m"
SCROLL_TRACK :: "\x1b[38;2;71;82;88m"

BG_POPUP :: "\x1b[48;2;61;72;77m"
BG_STATUS :: "\x1b[48;2;71;82;88m"
BG_SELECTED :: "\x1b[48;2;167;192;128m"
BG_INSERT :: "\x1b[48;2;211;198;170m"
BG_SELECT :: "\x1b[48;2;127;187;179m"
BG_REMOVED :: "\x1b[48;2;81;64;69m"
BG_ADDED :: "\x1b[48;2;66;80;71m"

@(private, rodata)
FOREGROUND := [Syntax]string {
	.Plain       = FG,
	.Keyword     = RED,
	.Operator    = ORANGE,
	.Type        = YELLOW,
	.Number      = PURPLE,
	.String      = AQUA,
	.Comment     = GREY1,
	.Function    = GREEN,
	.Directive   = PURPLE,
	.Member      = BLUE,
	.Punctuation = GREY1,
	.Escape      = GREEN,
	.Heading1    = RED,
	.Heading2    = ORANGE,
	.Heading3    = YELLOW,
	.Heading4    = GREEN,
	.Heading5    = BLUE,
	.Heading6    = PURPLE,
	.List        = RED,
	.Checked     = GREEN,
	.Link        = PURPLE,
	.URL         = BLUE,
	.Inline_Code = GREEN,
	.Block_Code  = AQUA,
}

move_to :: proc(output: ^strings.Builder, row, column: int) {
	fmt.sbprintf(output, "\x1b[%d;%dH", row + 1, column + 1)
}

// Clip by screen columns and sanitize every untrusted string, including
// filenames, prompts and diff lines. Never send half a wide grapheme.
clip :: proc(output: ^strings.Builder, text: string, width: int, skip := 0) -> int {
	used := 0
	for at := 0; at < len(text) && used < skip + width; {
		after := next_char(text, at)
		glyph := display_text(text[at:after])
		size := grapheme_width(glyph)
		if used + size > skip + width {
			break
		}
		if used >= skip {
			strings.write_string(output, glyph)
		}
		used += size
		at = after
	}
	return max(0, used - skip)
}

status :: proc(app: ^App) -> string {
	switch app.panel {
	case .Manual:
		return fmt.aprintf("%v · Ctrl-S accept · Ctrl-C cancel", app.mode)
	case .Resolve:
		return "m mine · d disk · b both · e edit · Esc defer"
	case .Preview:
		return "Enter accept merge · :w afterwards to save · Esc defer"
	case .Review:
		if app.message != "" {
			return app.message
		}
		incoming := app.review.incoming
		if incoming.path != app.buffer.disk.path {
			return cat(
				"o original · n open new target · Esc defer  ",
				incoming.path,
				incoming.err,
			)
		}
		if incoming.err != "" {
			return cat("Esc defer · ", incoming.err)
		}
		if !incoming.exists {
			return "Missing · r allow recreation with :w · Esc defer"
		}
		return "d take disk · k keep mine · m merge · Esc defer"
	case .Confirm:
		return cat("y open · n cancel   ", app.confirm)
	case .Prompt:
		return ""
	case .Edit, .Picker:
	}
	if app.message != "" {
		return app.message
	}
	buffer := app.buffer
	state := ""
	if dirty(buffer) {
		state = " · modified"
	}
	if buffer.paused {
		state = cat(state, " · :w required")
	}
	if buffer.conflict {
		state = " · conflict · :review"
	}
	if buffer.failed {
		state = cat(state, " · save error")
	}
	if buffer.recovery_failed {
		state = cat(state, " · recovery error")
	}
	if app.raw {
		state = cat(state, " · raw")
	}
	count := app.count > 0 ? fmt.aprintf("%d", app.count) : ""
	return fmt.aprintf("%s  %s  %s%s", state, relative_name(app, buffer.alias), count, app.prefix)
}

write_status :: proc(app: ^App, output: ^strings.Builder, text: string) {
	move_to(output, app.height - 1, 0)
	strings.write_string(output, RESET + BG_STATUS + GREY2 + "\x1b[2K")
	used := 0
	if text == "" && (app.panel == .Edit || app.panel == .Picker) {
		mode_bg := [Mode]string {
			.Normal = BG_SELECTED,
			.Insert = BG_INSERT,
			.Select = BG_SELECT,
		}
		strings.write_string(output, cat(mode_bg[app.mode], BG0, "\x1b[1m"))
		label := fmt.aprintf("%v", app.mode)
		if app.width >= 8 {
			label = cat(" ", label, " ")
		}
		used = clip(output, label, app.width)
		strings.write_string(output, RESET + BG_STATUS + GREY2)
	}
	clip(output, text == "" ? status(app) : text, app.width - used)
	strings.write_string(output, RESET)
}

draw_status :: proc(app: ^App, text: string) {
	output := strings.builder_make()
	write_status(app, &output, text)
	send_terminal(strings.to_string(output))
}

write_row :: proc(output: ^strings.Builder, row: Row, selections: []Sel, osc: bool) {
	selections := selections
	url := ""
	foreground := ""
	style: bit_set[Style]
	selected := false
	for cell in row.cells {
		for len(selections) > 0 && selection_end(selections[0]) < cell.start {
			selections = selections[1:]
		}
		highlight := len(selections) > 0 && selection_start(selections[0]) <= cell.start
		if osc && cell.url != url {
			url = cell.url
			fmt.sbprintf(output, "\x1b]8;;%s\x1b\\", url)
		}
		color := .Dim in cell.style ? GREY1 : FOREGROUND[cell.syntax]
		if foreground != color || style != cell.style || selected != highlight {
			foreground, style, selected = color, cell.style, highlight
			strings.write_string(output, RESET)
			strings.write_string(output, color)
			if .Bold in style {
				strings.write_string(output, "\x1b[1m")
			}
			if .Italic in style {
				strings.write_string(output, "\x1b[3m")
			}
			if .Underline in style {
				strings.write_string(output, "\x1b[4m")
			}
			if selected {
				strings.write_string(output, BG_STATUS)
			}
		}
		strings.write_string(output, cell.text)
	}
	if url != "" {
		strings.write_string(output, "\x1b]8;;\x1b\\")
	}
	strings.write_string(output, "\x1b[0m")
}

// The blank columns left of a row. Drawing and mouse clicks must agree.
row_margin :: proc(app: ^App, row: Row) -> int {
	return (app.width - row.width) / 2
}

// The thumb covers the visible share of all wrapped rows. It touches the
// bottom only when the last row is on screen.
scroll_thumb :: proc(row_count, top, height: int) -> (start, size: int) {
	if row_count <= height {
		return 0, height
	}
	size = max(1, height * height / row_count)
	start = top * (height - size) / (row_count - height)
	return
}

write_scrollbar :: proc(app: ^App, output: ^strings.Builder, row_count, top, height: int) {
	if !has_scrollbar(app) {
		return
	}
	start, size := scroll_thumb(row_count, top, height)
	for y in 0 ..< height {
		move_to(output, y, app.width - 1)
		on_thumb := start <= y && y < start + size
		strings.write_string(output, on_thumb ? GREY1 : SCROLL_TRACK)
		strings.write_string(output, "▐")
	}
	strings.write_string(output, RESET)
}

document_view :: proc(app: ^App, output: ^strings.Builder) -> (int, int) {
	buffer := current(app)
	snapshot := buffer.snapshot
	document := document_layout(app, buffer)
	row, column := locate(&document, snapshot.sels[0].cursor)
	height := max(1, app.height - 1)
	buffer.top = clamp(buffer.top, max(0, row - height + 1), row)
	buffer.top = min(buffer.top, max(0, document.row_count - height))
	for y in 0 ..< min(height, document.row_count - buffer.top) {
		line := row_at(&document, buffer.top + y)
		move_to(output, y, row_margin(app, line))
		write_row(output, line, snapshot.sels, app.osc)
	}
	write_scrollbar(app, output, document.row_count, buffer.top, height)
	return row - buffer.top, row_margin(app, row_at(&document, row)) + column
}

review_pane :: proc(app: ^App, output: ^strings.Builder, x, y, width, height: int, right: bool) {
	if height <= 0 {
		return
	}
	title := right ? "Disk" : "Mine"
	if right && app.panel == .Preview {
		title = "Merge preview"
	}
	if !right && app.buffer.recovering {
		title = "Recovered"
	}
	move_to(output, y, x)
	strings.write_string(output, FG + "\x1b[1m")
	clip(output, title, width)
	strings.write_string(output, "\x1b[0m")
	review := app.review
	for i in 0 ..< min(height - 1, len(review.lines) - review.top) {
		line := review.lines[review.top + i]
		move_to(output, y + 1 + i, x)
		text := right ? line.disk : line.mine
		strings.write_string(output, FG)
		if line.changed {
			strings.write_string(output, right ? BG_ADDED + GREEN : BG_REMOVED + RED)
			if text == "" {
				text = "·"
			} else if strings.has_suffix(text, "\r\n") {
				text = cat(text[:len(text) - 2], " ↵")
			} else if strings.has_suffix(text, "\n") {
				text = cat(text[:len(text) - 1], " ↲")
			} else {
				text = cat(text, " ∎")
			}
		} else {
			text = strings.trim_right(text, "\r\n")
		}
		clip(output, text, width, review.offset)
		strings.write_string(output, "\x1b[0m")
	}
}

review_view :: proc(app: ^App, output: ^strings.Builder) {
	height := app.height - 1
	if app.width >= 80 {
		width := app.width / 2
		review_pane(app, output, 0, 0, width - 1, height, false)
		review_pane(app, output, width, 0, app.width - width, height, true)
	} else {
		split := height / 2
		review_pane(app, output, 0, 0, app.width, split, false)
		review_pane(app, output, 0, split, app.width, height - split, true)
	}
}

screen :: proc(app: ^App) -> string {
	output := strings.builder_make()
	strings.write_string(&output, "\x1b[?25l\x1b[0m\x1b[H\x1b[2J")
	row, column := -1, 0
	switch app.panel {
	case .Edit, .Manual, .Prompt, .Picker:
		row, column = document_view(app, &output)
	case .Confirm:
		path := app.confirm == "Open URL" ? app.destination : app.approved_path
		lines := layout(path, app.width, nil, true)
		app.confirm_top = min(app.confirm_top, max(0, len(lines) - max(1, app.height - 1)))
		for line, y in lines[app.confirm_top:] {
			if y >= app.height - 1 {
				break
			}
			move_to(&output, y, 0)
			write_row(&output, line, nil, false)
		}
	case .Review, .Resolve, .Preview:
		review_view(app, &output)
	}
	if app.panel == .Prompt {
		row = app.height - 1
		move_to(&output, row, 0)
		strings.write_string(&output, FG + "\x1b[2K")
		used := clip(&output, cat(app.prompt, " "), max(0, app.width - 1))
		column = used + query_view(app, &output, app.width - used)
		strings.write_string(&output, RESET)
	} else {
		write_status(app, &output, "")
	}
	if app.panel == .Picker {
		row, column = picker_overlay(app, &output)
	} else if app.panel == .Edit || app.panel == .Manual {
		hints_overlay(app, &output)
	}
	if row >= 0 {
		move_to(&output, row, column)
		bar := app.mode == .Insert || app.panel == .Prompt || app.panel == .Picker
		strings.write_string(&output, bar ? "\x1b[6 q" : "\x1b[2 q")
		strings.write_string(&output, "\x1b[?25h")
	}
	return strings.to_string(output)
}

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
query_view :: proc(app: ^App, output: ^strings.Builder, width: int) -> int {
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
	column += query_view(app, output, width)
	strings.write_string(output, "\x1b[0m")
	return
}
