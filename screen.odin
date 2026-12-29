package main

import "core:fmt"
import "core:strings"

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

document_view :: proc(app: ^App, output: ^strings.Builder) -> (int, int) {
	buffer := current(app)
	snapshot := buffer.snapshot
	rows := document_rows(app, buffer)
	row, column := cell_at(rows, snapshot.sels[0].cursor)
	height := max(1, app.height - 1)
	buffer.top = clamp(buffer.top, max(0, row - height + 1), row)
	buffer.top = min(buffer.top, max(0, len(rows) - height))
	for line, y in rows[buffer.top:min(len(rows), buffer.top + height)] {
		move_to(output, y, row_margin(app, line))
		write_row(output, line, snapshot.sels, app.osc)
	}
	return row - buffer.top, row_margin(app, rows[row]) + column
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
