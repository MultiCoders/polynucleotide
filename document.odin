package main

import "core:strings"

// What the editor remembers about a buffer between redraws. Each array has one
// entry per source line, so a pass over a long note reads memory in order.
// Entries describe lines without a cursor. A cursor can reveal concealed
// syntax, so its lines are always worked out afresh.
//
// The cache holds its own copy of the text it describes. sync_layout compares
// that copy with the buffer, which finds every change regardless of what
// caused it. No editing command has to report anything.
Layout_Cache :: struct {
	ready:        bool,
	language:     Language,
	raw:          bool,
	text:         [dynamic]u8,
	starts:       [dynamic]int, // Source offsets.
	fences:       [dynamic]Fence, // The block open before each line.
	pipes:        [dynamic]Pipes,
	pipe_widths:  [dynamic]i32, // Column widths that pipes refers to.
	pipe_limit:   int, // Rebuild when abandoned widths exceed this.
	prose, wide:  Row_Counts, // At the prose width and the terminal width.
	first_rows:   [dynamic]u32, // Valid for the latest Document_Layout only.
	small, large: Colors,
	widths:       [dynamic]u8, // Scratch for one line.
}

Row_Counts :: struct {
	width:  int,
	counts: [dynamic]u32, // Zero if not counted yet.
}

// The structural pipes of a line. Zero dividers means it is not in a table.
Pipes :: struct {
	first_width: u32, // Index into pipe_widths, followed by one per divider.
	dividers:    u32,
	rule:        bool,
}

free_layout :: proc(cache: ^Layout_Cache) {
	delete(cache.text)
	delete(cache.starts)
	delete(cache.fences)
	delete(cache.pipes)
	delete(cache.pipe_widths)
	delete(cache.prose.counts)
	delete(cache.wide.counts)
	delete(cache.first_rows)
	delete(cache.widths)
	free_colors(&cache.small)
	free_colors(&cache.large)
	cache^ = {}
}

reset_layout :: proc(cache: ^Layout_Cache, language: Language, raw: bool) {
	if cache.text == nil {
		cache.text = make([dynamic]u8, heap())
		cache.starts = make([dynamic]int, heap())
		cache.fences = make([dynamic]Fence, heap())
		cache.pipes = make([dynamic]Pipes, heap())
		cache.pipe_widths = make([dynamic]i32, heap())
		cache.prose.counts = make([dynamic]u32, heap())
		cache.wide.counts = make([dynamic]u32, heap())
		cache.first_rows = make([dynamic]u32, heap())
		cache.widths = make([dynamic]u8, heap())
	}
	clear(&cache.text)
	clear(&cache.starts)
	clear(&cache.fences)
	clear(&cache.pipes)
	clear(&cache.pipe_widths)
	clear(&cache.prose.counts)
	clear(&cache.wide.counts)
	reset_colors(&cache.small)
	reset_colors(&cache.large)
	cache.language = language
	cache.raw = raw
	cache.ready = true
}

common_prefix :: proc(left, right: string) -> int {
	BLOCK :: 4096
	length := min(len(left), len(right))
	at := 0
	for at + BLOCK <= length && left[at:at + BLOCK] == right[at:at + BLOCK] {
		at += BLOCK
	}
	for at < length && left[at] == right[at] {
		at += 1
	}
	return at
}

common_suffix :: proc(left, right: string) -> int {
	BLOCK :: 4096
	length := min(len(left), len(right))
	left_end := left[len(left) - length:]
	right_end := right[len(right) - length:]
	at := length
	for at >= BLOCK && left_end[at - BLOCK:at] == right_end[at - BLOCK:at] {
		at -= BLOCK
	}
	for at > 0 && left_end[at - 1] == right_end[at - 1] {
		at -= 1
	}
	return length - at
}

// Replace items [start, end) in place.
splice :: proc(items: ^[dynamic]$T, start, end: int, replacement: []T) {
	old_length := len(items^)
	new_end := start + len(replacement)
	length := old_length + new_end - end
	if length > old_length {
		resize(items, length)
	}
	copy(items[new_end:length], items[end:old_length])
	copy(items[start:new_end], replacement)
	resize(items, length)
}

// The last index whose value is at most the target. The first value is zero.
last_at_most :: proc(values: []$T, target: T) -> int {
	first, last := 0, len(values) - 1
	for first < last {
		middle := (first + last + 1) / 2
		if values[middle] <= target {
			first = middle
		} else {
			last = middle - 1
		}
	}
	return first
}

// Bring the cache up to date with the text. Only changed lines are examined,
// plus those after them whose code block opened or closed as a result.
sync_layout :: proc(cache: ^Layout_Cache, source: string, language: Language, raw: bool) {
	if !cache.ready ||
	   cache.language != language ||
	   cache.raw != raw ||
	   len(cache.pipe_widths) > cache.pipe_limit {
		reset_layout(cache, language, raw)
	} else if string(cache.text[:]) == source {
		return
	}
	literal := raw || language != .Unknown
	old := string(cache.text[:])
	line_count := len(cache.starts)

	// Changed bytes are [prefix, old_end) in the old text. The last line that
	// starts by prefix is the first one affected. A later line survives if
	// the newline before it did.
	prefix := common_prefix(old, source)
	suffix := common_suffix(old[prefix:], source[prefix:])
	old_end := len(old) - suffix
	delta := len(source) - len(old)
	first, last := 0, 0
	at := 0
	fence: Fence
	if line_count > 0 {
		first = last_at_most(cache.starts[:], prefix)
		last = last_at_most(cache.starts[:], old_end) + 1
		at = cache.starts[first]
		fence = cache.fences[first]
	}
	next_kept := last < line_count ? cache.starts[last] + delta : -1

	starts := [dynamic]int{}
	fences := [dynamic]Fence{}
	pipes := [dynamic]Pipes{}
	if line_count == 0 {
		expected := strings.count(source, "\n") + 1
		reserve(&starts, expected)
		reserve(&fences, expected)
		reserve(&pipes, expected)
	}
	for at != next_kept {
		end := line_end(source, at)
		append(&starts, at)
		append(&fences, fence)
		append(&pipes, literal ? Pipes{} : line_pipes(cache, source, at, end, fence))
		if !literal {
			fence = fence_after(source[:end], at, fence)
		}
		if end == len(source) {
			break
		}
		at = line_after(source, at)
	}
	unknown := make([]u32, len(starts))
	splice(&cache.text, prefix, old_end, transmute([]u8)source[prefix:len(source) - suffix])
	splice(&cache.starts, first, last, starts[:])
	splice(&cache.fences, first, last, fences[:])
	splice(&cache.pipes, first, last, pipes[:])
	splice(&cache.prose.counts, first, last, unknown)
	splice(&cache.wide.counts, first, last, unknown)
	kept := first + len(starts)
	for &start in cache.starts[kept:] {
		start += delta
	}
	for index := kept; index < len(cache.starts) && cache.fences[index] != fence; index += 1 {
		start, end := cached_line(cache, source, index)
		cache.fences[index] = fence
		cache.pipes[index] = line_pipes(cache, source, start, end, fence)
		cache.prose.counts[index] = 0
		cache.wide.counts[index] = 0
		fence = fence_after(source[:end], start, fence)
	}
	shift_colors(&cache.small, prefix, old_end, delta)
	shift_colors(&cache.large, prefix, old_end, delta)
	if line_count == 0 {
		cache.pipe_limit = 2 * len(cache.pipe_widths) + 1 << 20
	}
}

// Source offsets [start, end) of a line without its newline.
cached_line :: proc(cache: ^Layout_Cache, source: string, index: int) -> (start, end: int) {
	start = cache.starts[index]
	if index + 1 == len(cache.starts) {
		return start, len(source)
	}
	end = cache.starts[index + 1] - 1
	if end > start && source[end - 1] == '\r' {
		end -= 1
	}
	return
}

// Displayed columns of each grapheme, stored at its first byte. Other bytes
// and concealed syntax are zero. This must match the cells that render_line
// builds for a line without a cursor, at a fraction of the cost.
SPACE :: 0x80
display_widths :: proc(
	cache: ^Layout_Cache,
	source: string,
	start, end: int,
	marks: []Mark,
) -> []u8 {
	resize(&cache.widths, end - start)
	widths := cache.widths[:]
	for at := start; at < end; {
		value := source[at]
		after := at + 1
		if value >= 128 || after < end && source[after] >= 128 {
			after = next_char(source, at)
		}
		if value < 128 && after == at + 1 {
			width: u8 = 1
			if value == ' ' {
				width = SPACE | 1
			} else if value == '\t' {
				width = SPACE | len(TAB)
			}
			widths[at - start] = width
			at += 1
			continue
		}
		widths[at - start] = u8(grapheme_width(display_text(source[at:after])))
		for &width in widths[at - start + 1:after - start] {
			width = 0
		}
		at = after
	}
	for mark in marks {
		for &width in widths[mark.start - start:mark.content_start - start] {
			width = 0
		}
		for &width in widths[mark.content_end - start:mark.end - start] {
			width = 0
		}
		#partial switch mark.kind {
		case .Quote, .Bullet:
			widths[mark.start - start] = 1
		case .Checked, .Unchecked:
			widths[mark.start - start] = 1
			widths[mark.start - start + 1] = 0
			widths[mark.start - start + 2] = 0
			// A combining character after the box is displayed on its own.
			if mark.end < end && source[mark.end] >= 128 {
				after := next_char(source, mark.end)
				width := grapheme_width(display_text(source[mark.end:after]))
				widths[mark.end - start] = u8(width)
			}
		}
	}
	return widths
}

// Count the rows that wrap_line would produce for a line without a cursor.
wrapped_rows :: proc(widths: []u8, columns: int) -> u32 {
	rows: u32 = 1
	column, word := 0, 0 // Columns used by the row and by its last word.
	breakable := false // The row has a space before its last word.
	for width, index in widths {
		if width == 0 {
			continue
		}
		size := int(width & ~u8(SPACE))
		space := width & SPACE != 0
		if size > columns {
			size = 1
			space = false
		}
		if column + size > columns {
			if width == SPACE | 1 {
				word = 0
				breakable = true
				continue
			}
			rows += 1
			moves := breakable && word + size <= columns
			if moves && !space {
				total := word + size
				for ahead in widths[index + 1:] {
					if ahead & SPACE != 0 {
						break
					}
					total += int(ahead)
					if total > columns {
						moves = false
						break
					}
				}
			}
			column = moves ? word : 0
			breakable = false
		}
		column += size
		word += size
		if space {
			word = 0
			breakable = true
		}
	}
	return rows
}

// The marks of one line, given the code block it is in.
cached_marks :: proc(cache: ^Layout_Cache, source: string, index: int) -> []Mark {
	if cache.raw || cache.language != .Unknown {
		return nil
	}
	start, end := cached_line(cache, source, index)
	marks := [dynamic]Mark{}
	line_marks(&marks, source[:end], start, cache.fences[index])
	return marks[:]
}

line_rows_at :: proc(cache: ^Layout_Cache, rows: ^Row_Counts, source: string, index: int) -> u32 {
	if rows.counts[index] == 0 {
		start, end := cached_line(cache, source, index)
		if fits_one_row(source[start:end], rows.width) {
			rows.counts[index] = 1
		} else {
			marks := cached_marks(cache, source, index)
			widths := display_widths(cache, source, start, end, marks)
			rows.counts[index] = wrapped_rows(widths, rows.width)
		}
	}
	return rows.counts[index]
}

// A byte never takes more than one column, except for a tab.
fits_one_row :: proc(text: string, width: int) -> bool {
	return len(text) <= width && len(text) + strings.count(text, "\t") * (len(TAB) - 1) <= width
}

// Find the table cells of a line without a cursor.
line_pipes :: proc(cache: ^Layout_Cache, source: string, start, end: int, fence: Fence) -> Pipes {
	if strings.index_byte(source[start:end], '|') < 0 {
		return {}
	}
	marks := [dynamic]Mark{}
	line_marks(&marks, source[:end], start, fence)
	widths := display_widths(cache, source, start, end, marks[:])
	pipes := Pipes {
		first_width = u32(len(cache.pipe_widths)),
		rule        = true,
	}
	dash := false
	for mark in marks {
		#partial switch mark.kind {
		case .Quote, .Bullet, .Checked, .Unchecked:
			pipes.rule = false // Shown as another symbol.
		}
	}
	column: i32
	for width, offset in widths {
		if width == 0 {
			continue
		}
		at := start + offset
		value := source[at]
		if at + 1 < end && source[at + 1] >= 128 && next_char(source, at) > at + 1 {
			value = 0 // Part of a longer grapheme.
		}
		if value == '|' && !literal_pipe(marks[:], at) {
			append(&cache.pipe_widths, column)
			pipes.dividers += 1
			column = 0
			continue
		}
		dash |= value == '-'
		if value != '-' && value != ':' && value != ' ' {
			pipes.rule = false
		}
		column += i32(width & ~u8(SPACE))
	}
	if pipes.dividers == 0 {
		return {}
	}
	append(&cache.pipe_widths, column)
	pipes.rule &= dash
	return pipes
}

literal_pipe :: proc(marks: []Mark, at: int) -> bool {
	for mark in marks {
		#partial switch mark.kind {
		case .Code, .Escape, .Link, .Wiki:
			if mark.start <= at && at < mark.end {
				return true
			}
		}
	}
	return false
}

// Everything needed to find any row of a document without building the cells
// of every line. It lives in the frame arena and borrows the buffer's cache,
// so use it before laying out the same buffer again.
Document_Layout :: struct {
	cache:        ^Layout_Cache,
	source:       string,
	cursors:      []int,
	prose_width:  int,
	row_count:    int,
	cursor_lines: []Cursor_Line,
	tables:       []Table,
	rendered:     map[int][]Row, // Finished rows by line.
	fenced_line:  int, // The latest line looked up by fence_opener.
	opener:       int,
}

Cursor_Line :: struct {
	line:   int,
	cells:  Row, // Before alignment and wrapping.
	pipes:  Pipes,
	widths: []i32,
}

Table :: struct {
	first, last: int, // Lines [first, last).
	widths:      []i32,
	total:       int,
}

document_layout :: proc(app: ^App, buffer: ^Buffer) -> Document_Layout {
	cache := &buffer.layout
	source := buffer.snapshot.text
	sync_layout(cache, source, source_language(buffer), app.raw)
	document := Document_Layout {
		cache       = cache,
		source      = source,
		cursors     = positions(buffer),
		prose_width = document_width(app),
		rendered    = make(map[int][]Row),
		fenced_line = -1,
	}
	set_row_width(&cache.wide, text_columns(app))
	if document.prose_width != cache.wide.width {
		set_row_width(&cache.prose, document.prose_width)
	}
	render_cursor_lines(&document)
	find_tables(&document)
	number_rows(&document)
	return document
}

set_row_width :: proc(rows: ^Row_Counts, width: int) {
	if rows.width != width {
		rows.width = width
		for &count in rows.counts {
			count = 0
		}
	}
}

render_cursor_lines :: proc(document: ^Document_Layout) {
	// Raw view and source files have no tables.
	literal := document.cache.raw || document.cache.language != .Unknown
	lines := [dynamic]Cursor_Line{}
	for cursor in document.cursors {
		index := last_at_most(document.cache.starts[:], cursor)
		if len(lines) > 0 && lines[len(lines) - 1].line == index {
			continue
		}
		line := Cursor_Line {
			line  = index,
			cells = render_document_line(document, index),
		}
		dividers: []int
		if !literal {
			dividers = table_dividers(line.cells)
		}
		if len(dividers) > 0 {
			line.pipes.dividers = u32(len(dividers))
			line.pipes.rule = table_rule(line.cells)
			line.widths = column_widths(line.cells, dividers)
		}
		append(&lines, line)
	}
	document.cursor_lines = lines[:]
}

cursor_line :: proc(document: ^Document_Layout, index: int) -> ^Cursor_Line {
	lines := document.cursor_lines
	if len(lines) == 0 || index < lines[0].line || index > lines[len(lines) - 1].line {
		return nil
	}
	first, last := 0, len(lines) - 1
	for first < last {
		middle := (first + last + 1) / 2
		if lines[middle].line <= index {
			first = middle
		} else {
			last = middle - 1
		}
	}
	return lines[first].line == index ? &lines[first] : nil
}

pipes_at :: proc(document: ^Document_Layout, index: int) -> (Pipes, []i32) {
	if line := cursor_line(document, index); line != nil {
		return line.pipes, line.widths
	}
	pipes := document.cache.pipes[index]
	if pipes.dividers == 0 {
		return {}, nil
	}
	return pipes, document.cache.pipe_widths[pipes.first_width:][:pipes.dividers + 1]
}

// The same search as align_tables, on remembered widths instead of cells.
find_tables :: proc(document: ^Document_Layout) {
	tables := [dynamic]Table{}
	remembered := document.cache.pipes[:]
	count := len(remembered)
	cursor_lines := document.cursor_lines
	for rule := 1; rule < count; rule += 1 {
		// Skip to the next line that could be a rule, either as remembered or
		// because it has a cursor.
		for len(cursor_lines) > 0 && cursor_lines[0].line < rule {
			cursor_lines = cursor_lines[1:]
		}
		stop := len(cursor_lines) > 0 ? cursor_lines[0].line : count
		for rule < stop && !remembered[rule].rule {
			rule += 1
		}
		if rule == count {
			break
		}
		pipes, _ := pipes_at(document, rule)
		if !pipes.rule {
			continue
		}
		header, _ := pipes_at(document, rule - 1)
		if header.dividers != pipes.dividers {
			continue
		}
		table := Table {
			first  = rule - 1,
			last   = rule - 1,
			widths = make([]i32, pipes.dividers + 1),
			total  = int(pipes.dividers),
		}
		for table.last < count {
			line, widths := pipes_at(document, table.last)
			if line.dividers != pipes.dividers {
				break
			}
			for width, column in widths {
				table.widths[column] = max(table.widths[column], width)
			}
			table.last += 1
		}
		for width in table.widths {
			table.total += int(width)
		}
		append(&tables, table)
		rule = table.last - 1
	}
	document.tables = tables[:]
}

table_at :: proc(document: ^Document_Layout, index: int) -> ^Table {
	first, last := 0, len(document.tables)
	for first < last {
		middle := (first + last) / 2
		if document.tables[middle].last <= index {
			first = middle + 1
		} else {
			last = middle
		}
	}
	if first == len(document.tables) || document.tables[first].first > index {
		return nil
	}
	return &document.tables[first]
}

// Give every line its first row. Every scroll position depends on the height
// of all lines before it.
number_rows :: proc(document: ^Document_Layout) {
	cache := document.cache
	count := len(cache.starts)
	resize(&cache.first_rows, count)
	prose := document.prose_width == cache.wide.width ? &cache.wide : &cache.prose
	tables, cursor_lines := document.tables, document.cursor_lines
	total: u32
	for index := 0; index < count; {
		// Lines up to the next cursor or table edge are all alike.
		end := count
		rows := prose
		aligned := false
		if len(tables) > 0 {
			table := tables[0]
			if index < table.first {
				end = table.first
			} else {
				end = table.last
				rows = &cache.wide
				aligned = table.total <= cache.wide.width
			}
		}
		if len(cursor_lines) > 0 {
			end = min(end, cursor_lines[0].line)
		}
		for ; index < end; index += 1 {
			cache.first_rows[index] = total
			rows_here: u32 = 1
			if !aligned {
				rows_here = rows.counts[index]
				if rows_here == 0 {
					rows_here = line_rows_at(cache, rows, document.source, index)
				}
			}
			total += rows_here
		}
		if len(cursor_lines) > 0 && index == cursor_lines[0].line {
			cache.first_rows[index] = total
			total += u32(len(line_rows(document, index)))
			cursor_lines = cursor_lines[1:]
			index += 1
		}
		if len(tables) > 0 && index >= tables[0].last {
			tables = tables[1:]
		}
	}
	document.row_count = int(total)
}

// The line that opened the code block around this one. Drawing asks for
// consecutive lines, so continue from the previous answer when possible.
fence_opener :: proc(document: ^Document_Layout, index: int) -> int {
	line := index
	for document.cache.fences[line] != {} {
		if line == document.fenced_line {
			line = document.opener
			break
		}
		line -= 1
	}
	document.fenced_line = index
	document.opener = line
	return line
}

render_document_line :: proc(document: ^Document_Layout, index: int) -> Row {
	cache, source := document.cache, document.source
	start, end := cached_line(cache, source, index)
	marks := cached_marks(cache, source, index)
	colors: []Syntax
	code_start := 0
	if cache.language != .Unknown {
		colors = colors_until(cache, source, 0, line_after(source, start), cache.language)
	} else if cache.fences[index] != {} && len(marks) > 0 && marks[0].kind == .Code {
		opener := fence_opener(document, index)
		code_start = cache.starts[opener + 1]
		language := language_named(cached_marks(cache, source, opener)[0].value)
		colors = colors_until(cache, source, code_start, line_after(source, start), language)
	}
	// Only cursors within the line matter to it.
	first, last := 0, len(document.cursors)
	for first < last {
		middle := (first + last) / 2
		if document.cursors[middle] < start {
			first = middle + 1
		} else {
			last = middle
		}
	}
	for last < len(document.cursors) && document.cursors[last] <= line_after(source, end) {
		last += 1
	}
	return render_line(source, start, marks, document.cursors[first:last], colors, code_start)
}

line_rows :: proc(document: ^Document_Layout, index: int) -> []Row {
	if rows, ok := document.rendered[index]; ok {
		return rows
	}
	line: Row
	if cursor := cursor_line(document, index); cursor != nil {
		line = cursor.cells
	} else {
		line = render_document_line(document, index)
	}
	available := document.cache.wide.width
	if table := table_at(document, index); table != nil {
		line.width = min(table.total, available)
		if table.total <= available {
			pad_columns(line, table.widths)
		}
	}
	rows := [dynamic]Row{}
	wrap_line(&rows, line, document.prose_width, available, document.cursors)
	document.rendered[index] = rows[:]
	return rows[:]
}

row_at :: proc(document: ^Document_Layout, row: int) -> Row {
	line := last_at_most(document.cache.first_rows[:], u32(row))
	return line_rows(document, line)[row - int(document.cache.first_rows[line])]
}

// The row and column showing a source offset.
locate :: proc(document: ^Document_Layout, offset: int) -> (row, column: int) {
	line := last_at_most(document.cache.starts[:], offset)
	row, column = cell_at(line_rows(document, line), offset)
	row += int(document.cache.first_rows[line])
	return
}

// Highlighted source bytes from the start of a region: a source file or the
// inside of a fence. Highlight only as far as the screen has needed. An edit
// discards everything after its line.
Colors :: struct {
	start:     int, // Source offset of the region.
	language:  Language,
	colors:    [dynamic]Syntax,
	// Line starts between tokens, relative to the region. Highlighting can
	// resume there without knowing what came before.
	resumable: [dynamic]int,
	words:     map[string]Syntax,
	words_for: Language,
}

// Several short blocks can share a screen with a long one. Keep a separate
// entry for the long one, since only that is slow to repeat.
SMALL_REGION :: 16 * 1024

free_colors :: proc(cache: ^Colors) {
	delete(cache.colors)
	delete(cache.resumable)
	delete(cache.words)
	cache^ = {}
}

reset_colors :: proc(cache: ^Colors) {
	if cache.colors == nil {
		cache.colors = make([dynamic]Syntax, heap())
		cache.resumable = make([dynamic]int, heap())
	}
	clear(&cache.colors)
	clear(&cache.resumable)
}

// Account for a change to source bytes [start, end).
shift_colors :: proc(cache: ^Colors, start, end, delta: int) {
	if end < cache.start {
		cache.start += delta
		return
	}
	for len(cache.resumable) > 0 &&
	    cache.start + cache.resumable[len(cache.resumable) - 1] > start {
		pop(&cache.resumable)
	}
	if start < cache.start || len(cache.resumable) == 0 {
		reset_colors(cache)
		return
	}
	valid := cache.resumable[len(cache.resumable) - 1]
	resize(&cache.colors, min(len(cache.colors), valid))
}

// Colors of source bytes [start, end), where end is the end of a line.
colors_until :: proc(
	layout: ^Layout_Cache,
	source: string,
	start, end: int,
	language: Language,
) -> []Syntax {
	if language == .Unknown {
		return nil
	}
	cache := end - start > SMALL_REGION ? &layout.large : &layout.small
	if cache.start != start || cache.language != language {
		reset_colors(cache)
		cache.start = start
		cache.language = language
	}
	if len(cache.colors) >= end - start {
		return cache.colors[:]
	}
	if cache.words == nil || cache.words_for != language {
		delete(cache.words)
		context.allocator = heap()
		cache.words = code_words(language)
		cache.words_for = language
	}
	resume := 0
	if len(cache.resumable) > 0 {
		resume = cache.resumable[len(cache.resumable) - 1]
	}
	resize(&cache.colors, resume)
	resize(&cache.colors, end - start) // New entries are Plain.
	lex_code(source[start:end], resume, language, cache.words, cache.colors[:], &cache.resumable)
	return cache.colors[:]
}
