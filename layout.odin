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

// Notes may contain arbitrary control characters. Only the terminal
// backend should be able to issue escape sequences.
display_text :: proc(text: string) -> string {
	if text == "\t" {
		return "    "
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
	active := [dynamic]Visible_Mark{}
	lines := [dynamic]Row{}
	for start := 0;; start = line_after(source, start) {
		end := line_end(source, start)
		clear(&active)
		cells := make([dynamic]Cell, 0, end - start + 1)
		for at := start; at < end; {
			for len(active) > 0 && active[len(active) - 1].mark.end <= at {
				pop(&active)
			}
			for len(marks) > 0 && marks[0].start <= at {
				mark := marks[0]
				marks = marks[1:]
				if mark.kind == .Fence {
					code_start = line_after(source, mark.start)
					colors = fence_syntax(source, code_start, marks, mark.value)
				}
				if mark.end > at {
					append(
						&active,
						Visible_Mark{mark, contains_cursor(cursors, mark.start, mark.end)},
					)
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
		append(&lines, Row{start, cells[:], 0})
		if end == len(source) {
			break
		}
	}
	return lines[:]
}

// Rows, links and cells live in the caller's frame arena. Most displayed
// text borrows the snapshot, which the editor keeps alive while drawing.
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
		columns := max(prose_width, line.width)
		first := 0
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
				append(&rows, Row{start, cells[first:index], columns})
				first = index
				start = cell.start
				column = 0
			}
			column += cell.width
		}
		append(&rows, Row{start, cells[first:], columns})
	}
	return rows[:]
}

// Motions and drawing must agree on wrap points. Center the viewport,
// leaving text left-aligned and selection offsets in the original document.
document_width :: proc(app: ^App) -> int {
	if app.writing_width == .Centered ||
	   (app.writing_width == .Insert_Only && app.mode == .Insert) {
		return max(1, app.width * app.width_percent / 100)
	}
	return max(1, app.width)
}

document_rows :: proc(app: ^App, buffer: ^Buffer) -> []Row {
	return layout(
		buffer.snapshot.text,
		document_width(app),
		positions(buffer),
		app.raw,
		source_language(buffer),
		app.width,
	)
}
