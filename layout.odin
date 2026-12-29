package main

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

Style :: enum {
	Bold,
	Italic,
	Underline,
	Dim,
	Code,
}

Cell :: struct {
	start, end: int, // Source bytes [start, end).
	width:      int, // Terminal columns.
	text, url:  string,
	style:      bit_set[Style],
	syntax:     Syntax,
	divider:    bool,
}

Row :: struct {
	start: int,
	cells: []Cell,
	width: int, // Shared wrap width of this block, in terminal columns.
}

contains_cursor :: proc(cursors: []int, start, end: int) -> bool {
	for cursor in cursors {
		if start <= cursor && cursor < end {
			return true
		}
	}
	return false
}

Visible_Mark :: struct {
	mark:   Mark,
	reveal: bool,
}

// A concealed task box occupies one cell but still refers to all three
// source characters. Moving onto any of them exposes the individual bytes.
decorate :: proc(cell: ^Cell, visible: Visible_Mark) {
	mark := visible.mark
	if !visible.reveal && (cell.start < mark.content_start || cell.start >= mark.content_end) {
		cell.text = ""
		return
	}
	switch mark.kind {
	case .Heading:
		if cell.start < mark.content_start {
			cell.style += {.Dim}
		} else {
			depth := mark.content_start - mark.start - 1
			cell.syntax = Syntax(int(Syntax.Heading1) + depth - 1)
			cell.style += {.Bold}
		}
	case .Strong:
		cell.style += {.Bold}
	case .Emphasis:
		cell.style += {.Italic}
	case .Fence:
		cell.style += {.Dim}
	case .Code:
		cell.style += {.Code}
		cell.syntax = mark.content_start == mark.start ? .Block_Code : .Inline_Code
		cell.divider = false
	case .Escape:
		cell.divider = false
	case .Link, .Wiki:
		cell.syntax = .Link
		if cell.start >= mark.content_end || cell.start < mark.content_start {
			cell.syntax = .URL
			cell.style += {.Underline}
		}
		cell.divider = false
		if strings.has_prefix(mark.value, "https://") ||
		   strings.has_prefix(mark.value, "http://") {
			cell.url = mark.value
		}
	case .Quote:
		cell.style += {.Dim}
		if !visible.reveal {
			cell.text = "│"
		}
	case .Number:
		cell.syntax = .List
		cell.style += {.Bold}
	case .Bullet:
		cell.syntax = .List
		if !visible.reveal {
			cell.text = "•"
		}
	case .Checked, .Unchecked:
		cell.syntax = mark.kind == .Checked ? .Checked : .List
		if !visible.reveal {
			cell.text = mark.kind == .Checked ? "☑" : "☐"
			cell.end = mark.end
		}
	}
}

TAB :: "    "

// Notes may contain arbitrary control characters. Only the terminal
// backend should be able to issue escape sequences.
display_text :: proc(text: string) -> string {
	if text == "\t" {
		return TAB
	}
	if len(text) == 1 && text[0] >= 32 && text[0] < 127 {
		return text
	}
	for r in text {
		if unicode.is_control(r) {
			return "�"
		}
	}
	if !utf8.valid_string(text) {
		return "�"
	}
	return text
}

// The Markdown parser has already located the matching fence, including
// the case where the author has not typed a closing delimiter yet.
fence_syntax :: proc(source: string, start: int, remaining: []Mark, info: string) -> []Syntax {
	language := language_named(info)
	if language == .Unknown {
		return nil
	}
	end := len(source)
	for mark in remaining {
		if mark.kind == .Fence {
			end = mark.start
			break
		}
	}
	return highlight_code(source[start:end], language)
}

// Turn one source line into cells. The marks are those starting in this line.
render_line :: proc(
	source: string,
	start: int,
	marks: []Mark,
	cursors: []int,
	colors: []Syntax,
	code_start: int, // Source offset of the first color.
) -> Row {
	marks := marks
	active := [dynamic]Visible_Mark{}
	end := line_end(source, start)
	cells := make([dynamic]Cell, 0, end - start + 1)
	for at := start; at < end; {
		for len(active) > 0 && active[len(active) - 1].mark.end <= at {
			pop(&active)
		}
		for len(marks) > 0 && marks[0].start <= at {
			mark := marks[0]
			marks = marks[1:]
			if mark.end > at {
				append(&active, Visible_Mark{mark, contains_cursor(cursors, mark.start, mark.end)})
			}
		}
		after := next_char(source, at)
		text := display_text(source[at:after])
		cell := Cell {
			start   = at,
			end     = after,
			text    = text,
			divider = text == "|",
		}
		for visible in active {
			decorate(&cell, visible)
		}
		if offset := at - code_start; offset >= 0 && offset < len(colors) {
			cell.syntax = colors[offset]
			if cell.syntax == .Comment {
				cell.style += {.Italic}
			}
		}
		if cell.text != "" {
			cell.width = grapheme_width(cell.text)
			append(&cells, cell)
		}
		at = cell.end
	}
	// Keep a place for the cursor at logical line ends, including EOF.
	append(&cells, Cell{start = end, end = line_after(source, end), text = " ", width = 1})
	return {start, cells[:], 0}
}

render_lines :: proc(
	source: string,
	cursors: []int,
	raw: bool,
	language := Language.Unknown,
) -> []Row {
	marks: []Mark
	colors: []Syntax
	code_start := 0
	if language != .Unknown {
		colors = highlight_code(source, language)
	} else if !raw {
		marks = markdown(source)
	}
	lines := [dynamic]Row{}
	for start := 0;; start = line_after(source, start) {
		count := 0
		for count < len(marks) && marks[count].start < line_after(source, start) {
			count += 1
		}
		line_marks := marks[:count]
		marks = marks[count:]
		if count > 0 && line_marks[0].kind == .Fence {
			code_start = line_after(source, start)
			colors = fence_syntax(source, code_start, marks, line_marks[0].value)
		}
		append(&lines, render_line(source, start, line_marks, cursors, colors, code_start))
		if line_end(source, start) == len(source) {
			break
		}
	}
	return lines[:]
}

// Whether the word starting at the first cell fits on a row of its own. The
// final cell of a line is the caret position, not text.
word_fits :: proc(cells: []Cell, columns: int) -> bool {
	width := 0
	for cell in cells[:len(cells) - 1] {
		if cell.text == " " || cell.text == TAB {
			break
		}
		width += cell.width
		if width > columns {
			return false
		}
	}
	return true
}

wrap_line :: proc(rows: ^[dynamic]Row, line: Row, prose_width, available: int, cursors: []int) {
	columns := max(prose_width, line.width)
	first := 0
	word := 0 // Index of the cell after the last space.
	column := 0
	start := line.start
	cells := line.cells
	for &cell, index in cells {
		// A wide grapheme cannot fit in a one-column pane.
		if cell.width > columns {
			cell.text = "�"
			cell.width = 1
		}
		if column + cell.width > columns {
			if index == len(cells) - 1 {
				if !contains_cursor(cursors, cell.start, cell.start + 1) {
					cells = cells[:index]
					break
				}
				// The line-end caret can sit in the right margin without
				// inserting a blank screen row in the middle of a table.
				if line.width > 0 && columns < available {
					break
				}
			}
			// Let the spaces between two rows hang in the margin instead of
			// indenting the next row.
			if cell.text == " " && index < len(cells) - 1 {
				cell.text = ""
				cell.width = 0
				word = index + 1
				continue
			}
			// Move a whole word down. Split it only if it is too long for
			// any row. The caret at the line end never moves a word.
			split := index
			if word > first &&
			   index < len(cells) - 1 &&
			   column_width(cells[word:index]) + cell.width <= columns &&
			   word_fits(cells[word:], columns) {
				split = word
			}
			append(rows, Row{start, cells[first:split], columns})
			first = split
			start = cells[split].start
			column = column_width(cells[split:index])
		}
		column += cell.width
		if cell.text == " " || cell.text == TAB {
			word = index + 1
		}
	}
	append(rows, Row{start, cells[first:], columns})
}

// Lay out a whole text. Rows, links and cells live in the caller's frame
// arena. Most displayed text borrows the snapshot, which the editor keeps
// alive while drawing. Documents use document_layout, which does less
// work. Tests require both to agree.
layout :: proc(
	source: string,
	width: int,
	cursors: []int,
	raw: bool,
	language := Language.Unknown,
	terminal_width := 0,
) -> []Row {
	prose_width := max(1, width)
	available := max(prose_width, terminal_width)
	lines := render_lines(source, cursors, raw, language)
	if !raw && language == .Unknown {
		align_tables(lines, available)
	}
	rows := [dynamic]Row{}
	for line in lines {
		wrap_line(&rows, line, prose_width, available, cursors)
	}
	return rows[:]
}

// The last column belongs to the scrollbar, unless it is the only column.
has_scrollbar :: proc(app: ^App) -> bool {
	return app.width > 1
}

text_columns :: proc(app: ^App) -> int {
	return has_scrollbar(app) ? app.width - 1 : 1
}

// Motions and drawing must agree on wrap points. Center the viewport,
// leaving text left-aligned and selection offsets in the original document.
document_width :: proc(app: ^App) -> int {
	if app.writing_width == .Centered ||
	   (app.writing_width == .Insert_Only && app.mode == .Insert) {
		return clamp(app.width * app.width_percent / 100, 1, text_columns(app))
	}
	return text_columns(app)
}

// Only structural pipes delimit cells. Escapes, links and code spans have
// already been recognized, including those currently revealed for editing.
table_dividers :: proc(line: Row) -> []int {
	pipes := [dynamic]int{}
	for cell, i in line.cells {
		if cell.divider {
			append(&pipes, i)
		}
	}
	return pipes[:]
}

table_rule :: proc(line: Row) -> bool {
	pipe, dash := false, false
	for cell in line.cells {
		if cell.divider {
			pipe = true
			continue
		}
		switch cell.text {
		case "-":
			dash = true
		case ":", " ":
		case:
			return false
		}
	}
	return pipe && dash
}

column_width :: proc(cells: []Cell) -> int {
	width := 0
	for cell in cells {
		width += cell.width
	}
	return width
}

align_tables :: proc(lines: []Row, columns: int) {
	for rule := 1; rule < len(lines); rule += 1 {
		if !table_rule(lines[rule]) {
			continue
		}
		pipes := len(table_dividers(lines[rule - 1]))
		if pipes == 0 {
			continue
		}
		end := rule - 1
		for end < len(lines) && len(table_dividers(lines[end])) == pipes {
			end += 1
		}
		if end <= rule {
			continue // The rule has a different number of columns.
		}
		align_table(lines[rule - 1:end], columns)
		rule = end - 1
	}
}

// The width of each column. The final cell is the caret position, not text.
column_widths :: proc(line: Row, dividers: []int) -> []i32 {
	widths := make([]i32, len(dividers) + 1)
	first := 0
	for index, column in dividers {
		widths[column] = i32(column_width(line.cells[first:index]))
		first = index + 1
	}
	widths[len(dividers)] = i32(column_width(line.cells[first:len(line.cells) - 1]))
	return widths
}

// Align lines with equal numbers of dividers. Measure the rendered contents
// first. On a narrow terminal, omit all extra padding so ordinary grapheme
// wrapping remains usable.
align_table :: proc(lines: []Row, columns: int) {
	widths := make([]i32, len(table_dividers(lines[0])) + 1)
	for line in lines {
		for width, column in column_widths(line, table_dividers(line)) {
			widths[column] = max(widths[column], width)
		}
	}
	total := len(widths) - 1
	for width in widths {
		total += int(width)
	}
	// Treat each table as one block. Even if the padded columns cannot
	// fit, use the whole terminal before wrapping unpadded source.
	for &line in lines {
		line.width = min(total, columns)
		if total <= columns {
			pad_columns(line, widths)
		}
	}
}

pad_columns :: proc(line: Row, widths: []i32) {
	first := 0
	for index, column in table_dividers(line) {
		gap := int(widths[column]) - column_width(line.cells[first:index])
		if gap > 0 {
			padding := strings.repeat(" ", gap)
			// Extend the previous glyph's hit area without inventing
			// source offsets that could be copied or deleted.
			if index > first {
				previous := &line.cells[index - 1]
				previous.text = strings.concatenate([]string{previous.text, padding})
				previous.width += gap
			} else {
				divider := &line.cells[index]
				divider.text = strings.concatenate([]string{padding, "|"})
				divider.width += gap
			}
		}
		line.cells[index].style += {.Dim}
		first = index + 1
	}
}
