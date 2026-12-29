package main

import "core:hash/xxhash"
import "core:mem/virtual"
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
			if word > first && index < len(cells) - 1 && word_fits(cells[word:], columns) {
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
// alive while drawing. Documents use the lazy version below. Tests require
// both to agree.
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

// Everything needed to find any row of a document without building the cells
// of every line. It lives in the frame arena and is rebuilt after each change,
// so it cannot outlast the text, cursors or width it describes.
Document_Layout :: struct {
	source:                 string,
	marks:                  []Mark,
	cursors:                []int,
	language:               Language,
	prose_width, available: int,
	lines:                  []Line,
	row_count:              int,
	colors:                 []Syntax, // For the fence below, or the source file.
	colored_fence:          int,
}

Line :: struct {
	start:                 int,
	first_row:             int,
	first_mark, last_mark: int, // Marks [first_mark, last_mark).
	fence:                 int, // Latest fence mark, or NO_FENCE.
	rows:                  []Row, // Nil until needed.
}

NO_FENCE :: -1

document_layout :: proc(app: ^App, buffer: ^Buffer) -> Document_Layout {
	document := Document_Layout {
		source        = buffer.snapshot.text,
		cursors       = positions(buffer),
		language      = source_language(buffer),
		prose_width   = document_width(app),
		available     = text_columns(app),
		colored_fence = NO_FENCE,
	}
	if document.language == .Unknown && !app.raw {
		document.marks = markdown(document.source)
	}
	split_lines(&document)
	if document.language == .Unknown && !app.raw {
		align_document_tables(&document)
	}
	count_rows(app, &document)
	return document
}

split_lines :: proc(document: ^Document_Layout) {
	source, marks := document.source, document.marks
	lines := make([dynamic]Line, 0, strings.count(source, "\n") + 1)
	mark, fence := 0, NO_FENCE
	for start := 0; true; start = line_after(source, start) {
		after := line_after(source, start)
		first_mark := mark
		for mark < len(marks) && marks[mark].start < after {
			mark += 1
		}
		if mark > first_mark && marks[first_mark].kind == .Fence {
			fence = first_mark
		}
		append(
			&lines,
			Line{start = start, first_mark = first_mark, last_mark = mark, fence = fence},
		)
		if line_end(source, start) == len(source) {
			break
		}
	}
	document.lines = lines[:]
}

line_source :: proc(document: ^Document_Layout, index: int) -> string {
	start := document.lines[index].start
	return document.source[start:line_end(document.source, start)]
}

line_marks :: proc(document: ^Document_Layout, line: Line) -> []Mark {
	return document.marks[line.first_mark:line.last_mark]
}

// Colors never affect widths, so only lines on screen need them.
render_document_line :: proc(document: ^Document_Layout, index: int, colored := true) -> Row {
	source, line := document.source, document.lines[index]
	colors: []Syntax
	code_start := 0
	if colored && document.language != .Unknown {
		if document.colors == nil {
			document.colors = highlight_code(source, document.language)
		}
		colors = document.colors
	} else if colored && line.fence != NO_FENCE {
		fence := document.marks[line.fence]
		code_start = line_after(source, fence.start)
		if document.colored_fence != line.fence {
			following := document.marks[line.fence + 1:]
			document.colors = fence_syntax(source, code_start, following, fence.value)
			document.colored_fence = line.fence
		}
		colors = document.colors
	}
	marks := line_marks(document, line)
	return render_line(source, line.start, marks, document.cursors, colors, code_start)
}

wrap_document_line :: proc(document: ^Document_Layout, line: Row) -> []Row {
	rows := [dynamic]Row{}
	wrap_line(&rows, line, document.prose_width, document.available, document.cursors)
	return rows[:]
}

// A table is one block, because any of its lines can widen a column.
align_document_tables :: proc(document: ^Document_Layout) {
	lines := document.lines
	for rule := 1; rule < len(lines); rule += 1 {
		// Skip nearly all lines without rendering them.
		text := line_source(document, rule)
		if strings.index_byte(text, '|') < 0 || strings.index_byte(text, '-') < 0 {
			continue
		}
		rendered_rule := render_document_line(document, rule)
		if !table_rule(rendered_rule) {
			continue
		}
		header := render_document_line(document, rule - 1)
		columns := len(table_dividers(header))
		if columns == 0 || len(table_dividers(rendered_rule)) != columns {
			continue
		}
		table := [dynamic]Row{}
		append(&table, header, rendered_rule)
		end := rule + 1
		for end < len(lines) && strings.index_byte(line_source(document, end), '|') >= 0 {
			line := render_document_line(document, end)
			if len(table_dividers(line)) != columns {
				break
			}
			append(&table, line)
			end += 1
		}
		align_table(table[:], document.available)
		for line, index in table {
			lines[rule - 1 + index].rows = wrap_document_line(document, line)
		}
		rule = end - 1
	}
}

// Every scroll position depends on the height of the lines before it. Lines
// too short to wrap need no work. For the rest, app.row_counts remembers the
// result by content. An entry therefore stays correct whatever is edited, and
// a changed line simply has no entry yet.
count_rows :: proc(app: ^App, document: ^Document_Layout) {
	if app.row_counts == nil {
		app.row_counts = make(map[u64]int, heap())
	} else if len(app.row_counts) > max(MAX_ROW_COUNTS, 2 * len(document.lines)) {
		clear(&app.row_counts)
	}
	scratch: virtual.Arena
	defer virtual.arena_destroy(&scratch)
	cursors := document.cursors
	total := 0
	for &line, index in document.lines {
		line.first_row = total
		after := len(document.source) + 1
		if index + 1 < len(document.lines) {
			after = document.lines[index + 1].start
		}
		has_cursor := false
		for len(cursors) > 0 && cursors[0] < after {
			has_cursor = true
			cursors = cursors[1:]
		}
		text := line_source(document, index)
		if line.rows != nil || has_cursor {
			// A cursor can reveal syntax or need a row for its caret.
			total += len(line_rows(document, index))
		} else if fits_one_row(text, document.prose_width) {
			total += 1
		} else {
			marks := line_marks(document, line)
			key := row_count_key(text, marks, document.prose_width)
			count, known := app.row_counts[key]
			if !known {
				context.allocator = virtual.arena_allocator(&scratch)
				rendered := render_document_line(document, index, false)
				count = len(wrap_document_line(document, rendered))
				virtual.arena_free_all(&scratch)
				app.row_counts[key] = count
			}
			total += count
		}
	}
	document.row_count = total
}

MAX_ROW_COUNTS :: 1 << 16

// A byte never takes more than one column, except for a tab.
fits_one_row :: proc(text: string, width: int) -> bool {
	return len(text) <= width && len(text) + strings.count(text, "\t") * (len(TAB) - 1) <= width
}

// Outside tables, a line's marks follow from its own text, unless the line is
// literal: raw source, a source file, or part of a fenced block.
row_count_key :: proc(text: string, marks: []Mark, width: int) -> u64 {
	literal := len(marks) == 0 || marks[0].kind == .Fence
	if !literal && marks[0].kind == .Code {
		literal = marks[0].content_start == marks[0].start
	}
	seed := u64(width) << 1 | u64(literal)
	return xxhash.XXH64(transmute([]u8)text, seed)
}

line_rows :: proc(document: ^Document_Layout, index: int) -> []Row {
	line := &document.lines[index]
	if line.rows == nil {
		line.rows = wrap_document_line(document, render_document_line(document, index))
	}
	return line.rows
}

row_at :: proc(document: ^Document_Layout, row: int) -> Row {
	first, last := 0, len(document.lines) - 1
	for first < last {
		middle := (first + last + 1) / 2
		if document.lines[middle].first_row <= row {
			first = middle
		} else {
			last = middle - 1
		}
	}
	return line_rows(document, first)[row - document.lines[first].first_row]
}

// The row and column showing a source offset.
locate :: proc(document: ^Document_Layout, offset: int) -> (row, column: int) {
	first, last := 0, len(document.lines) - 1
	for first < last {
		middle := (first + last + 1) / 2
		if document.lines[middle].start <= offset {
			first = middle
		} else {
			last = middle - 1
		}
	}
	row, column = cell_at(line_rows(document, first), offset)
	row += document.lines[first].first_row
	return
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

// Align lines with equal numbers of dividers. Measure the rendered contents
// first. On a narrow terminal, omit all extra padding so ordinary grapheme
// wrapping remains usable.
align_table :: proc(lines: []Row, columns: int) {
	widths := make([]int, len(table_dividers(lines[0])) + 1)
	for line in lines {
		first := 0
		for index, col in table_dividers(line) {
			widths[col] = max(widths[col], column_width(line.cells[first:index]))
			first = index + 1
		}
		last := len(widths) - 1
		widths[last] = max(widths[last], column_width(line.cells[first:len(line.cells) - 1]))
	}
	total := len(widths) - 1
	for width in widths {
		total += width
	}
	// Treat each table as one block. Even if the padded columns cannot
	// fit, use the whole terminal before wrapping unpadded source.
	for &line in lines {
		line.width = min(total, columns)
	}
	if total > columns {
		return
	}
	for line in lines {
		first := 0
		for index, col in table_dividers(line) {
			gap := widths[col] - column_width(line.cells[first:index])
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
}
