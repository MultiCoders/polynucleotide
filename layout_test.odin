package main

import "core:math/rand"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "core:unicode"

row_text :: proc(row: Row) -> string {
	parts := [dynamic]string{}
	for cell in row.cells {
		append(&parts, cell.text)
	}
	return strings.concatenate(parts[:])
}

@(test)
render_markdown :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source := "# **Title**\r\n> *quote* and `**raw**`\n- [X] done\n+ [ ] todo\n2. next\n```\n**literal**\n```\n"
	rows := layout(source, 40, nil, false)
	testing.expect_value(t, len(rows), 9)
	testing.expect_value(t, row_text(rows[0]), "Title ")
	testing.expect(t, .Bold in rows[0].cells[0].style)
	testing.expect_value(t, row_text(rows[1]), "│ quote and **raw** ")
	testing.expect(t, .Italic in rows[1].cells[2].style)
	testing.expect(t, .Code in rows[1].cells[12].style)
	testing.expect_value(t, row_text(rows[2]), "• ☑ done ")
	box := rows[2].cells[2]
	testing.expect_value(t, source[box.start:box.end], "[X]")
	testing.expect_value(t, row_text(rows[3]), "• ☐ todo ")
	testing.expect(t, .Bold in rows[4].cells[0].style)
	testing.expect(t, .Dim in rows[5].cells[0].style)
	testing.expect(t, .Code in rows[6].cells[0].style)
	testing.expect_value(t, row_text(rows[6]), "**literal** ")
	testing.expect_value(t, rows[8].cells[0].start, len(source))
	active := layout(source, 40, []int{5, box.start + 1}, false)
	testing.expect_value(t, row_text(active[0]), "# **Title** ")
	testing.expect_value(t, row_text(active[2]), "• [X] done ")
	raw := layout(source, 40, nil, true)
	testing.expect_value(t, row_text(raw[1]), "> *quote* and `**raw**` ")
	testing.expect_value(t, row_text(raw[2]), "- [X] done ")
}

@(test)
wrap_source_offsets :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source := "[a界e\u0301](https://a) [[Note|b]]\r\n"
	rows := layout(source, 3, nil, false)
	testing.expect_value(t, row_text(rows[0]), "a界")
	testing.expect_value(t, row_text(rows[1]), "e\u0301 b")
	testing.expect_value(t, rows[1].start, 5)
	testing.expect_value(t, rows[1].cells[0].url, "https://a")
	testing.expect_value(t, rows[1].cells[2].url, "")
	for row in rows[:2] {
		for cell in row.cells {
			testing.expect_value(t, source[cell.start:cell.end], cell.text)
		}
	}
	active := layout(source, 80, []int{1}, false)
	testing.expect_value(t, row_text(active[0]), "[a界e\u0301](https://a) b ")
	newline := active[0].cells[len(active[0].cells) - 1]
	testing.expect_value(t, source[newline.start:newline.end], "\r\n")
	for width in 0 ..< 18 {
		for row in layout(source, width, []int{len(source) - 2}, false) {
			testing.expect(t, column_width(row.cells) <= max(1, width))
			testing.expect(t, len(row.cells) > 0)
		}
	}
}

@(test)
sanitized_layout :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source := "\x1b[2J\x07\t[x](https://a\u009c) [[https://a\u009b|y]]"
	for raw in ([]bool{false, true}) {
		for row in layout(source, 10, nil, raw) {
			for cell in row.cells {
				testing.expect_value(t, cell.url, "")
				for r in cell.text {
					testing.expect(t, !unicode.is_control(r))
				}
			}
		}
	}
}

@(test)
aligned_table :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source := "| name | task |\n|---|---|\n|界|a\\|b|\n|[[N|x]]|`a|b`|"
	for cursors in ([][]int{nil, {strings.index(source, "\\|")}, {strings.index(source, "[[")}}) {
		rows := layout(source, 50, cursors, false)
		pipes := table_dividers(rows[0])
		for row in rows {
			dividers := table_dividers(row)
			testing.expect_value(t, len(dividers), 3)
			for index, col in dividers {
				testing.expect_value(
					t,
					column_width(row.cells[:index]),
					column_width(rows[0].cells[:pipes[col]]),
				)
			}
		}
		if len(cursors) == 0 {
			testing.expect_value(t, row_text(rows[2]), "|界    |a|b   | ")
		} else {
			testing.expect(
				t,
				strings.contains(row_text(rows[2]), "\\|") ||
				strings.contains(row_text(rows[3]), "[[N|x]]"),
			)
		}
	}
	for row in layout(source, 4, nil, false) {
		testing.expect(t, column_width(row.cells) <= 4)
	}
}

@(test)
wrap_whole_words :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	Case :: struct {
		source: string,
		width:  int,
		rows:   []string,
	}
	for expected in ([]Case {
			{"one two three", 8, {"one two ", "three "}},
			{"one two three", 7, {"one two", "three "}}, // The space hangs.
			{"one two three", 6, {"one ", "two ", "three "}},
			{"abcdefghij", 4, {"abcd", "efgh", "ij "}},
			{"- abcdefghij", 6, {"• abcd", "efghij"}}, // Too long for any row.
			{"a b  cd", 3, {"a b", "cd "}}, // All the spaces hang.
			{"ab 界界", 5, {"ab ", "界界 "}},
			{"to **bold** x", 6, {"to ", "bold x"}},
			{"ab\tcd", 7, {"ab    ", "cd "}},
			{"a bcd\te", 6, {"a bcd", "    e "}}, // A word and its tab can exceed a row.
		}) {
		rows := layout(expected.source, expected.width, nil, false)
		testing.expect_value(t, len(rows), len(expected.rows))
		for row, index in rows[:min(len(rows), len(expected.rows))] {
			testing.expect_value(t, row_text(row), expected.rows[index])
		}
	}
	// Showing the caret at the line end leaves the words where they are.
	rows := layout("one two", 7, []int{7}, false)
	testing.expect_value(t, len(rows), 2)
	testing.expect_value(t, row_text(rows[0]), "one two")
	// The hanging space is still a cursor position, just past the last word.
	rows = layout("one two three", 7, nil, false)
	y, x := cell_at(rows, 7)
	testing.expect(t, y == 0 && x == 7)
	testing.expect_value(t, offset_at(rows[0], 7), 7)
	y, x = cell_at(rows, 8)
	testing.expect(t, y == 1 && x == 0)
	// Wrapping never loses, repeats or reorders a source position.
	source := "a bb  ccc\tdddd eeeee 界界 ffffffffffff g"
	for width in 1 ..= 20 {
		at := 0
		for row in layout(source, width, []int{len(source)}, true) {
			testing.expect_value(t, row.start, at)
			testing.expect(t, column_width(row.cells) <= width)
			for cell in row.cells {
				testing.expect_value(t, cell.start, at)
				at = cell.end
			}
		}
		testing.expect_value(t, at, len(source))
	}
}

// The straightforward layout of the whole document, for comparison.
document_rows :: proc(app: ^App, buffer: ^Buffer) -> []Row {
	return layout(
		buffer.snapshot.text,
		document_width(app),
		positions(buffer),
		app.raw,
		source_language(buffer),
		text_columns(app),
	)
}

// Compare every row, cell, color and cursor position with the full layout.
same_layout :: proc(app: ^App) -> bool {
	buffer := app.buffer
	expected := document_rows(app, buffer)
	document := document_layout(app, buffer)
	if document.row_count != len(expected) {
		return false
	}
	// Look rows up in random order, as each lookup may reuse earlier work.
	order := make([]int, len(expected))
	for &index, i in order {
		index = i
	}
	rand.shuffle(order)
	for index in order {
		row := row_at(&document, index)
		if row.start != expected[index].start ||
		   row.width != expected[index].width ||
		   len(row.cells) != len(expected[index].cells) {
			return false
		}
		for cell, i in row.cells {
			if cell != expected[index].cells[i] {
				return false
			}
		}
	}
	length := len(buffer.snapshot.text)
	for sample in 0 ..= min(length, 1000) {
		offset := length > 1000 ? rand.int_max(length + 1) : sample
		row, column := locate(&document, offset)
		expected_row, expected_column := cell_at(expected, offset)
		if row != expected_row || column != expected_column {
			return false
		}
	}
	return true
}

// Pieces chosen to interact: fences recolor and reveal later lines, tables
// share widths between lines and long lines wrap.
@(private = "file", rodata)
FRAGMENTS := [?]string {
	"\n",
	"\n",
	"\r\n",
	"\n```\n",
	"\n```python\nreturn 42 # note\n",
	"\n~~~\n",
	"\n|a|b|\n|-|-|\n|long cell|界|\n",
	"\n|-|-|\n",
	"\n---|---\n",
	"\n- |--\n",
	"|",
	"|x",
	"-",
	"\\|",
	"`a|b`",
	"\t",
	"  ",
	" some ordinary words that are long enough to wrap ",
	"abcdefghijklmnopqrstuvwxyz",
	"**bold text**",
	"*",
	"[label](https://example.org/path)",
	"[[Note|name]]",
	"\n- [ ] task ",
	"\n> quote ",
	"\n## Heading ",
	"\n12. ",
	"界界",
	"e\u0301",
	"👩‍💻",
	"❤️",
	"\u0007",
	"/* ",
	"\"",
}

@(test)
lazy_layout_matches_full_layout :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	moves := []string{"up", "down", "left", "right", "pageup", "pagedown", "home", "end", "w", "C"}
	for path in ([]string{"note.md", "code.py"}) {
		for document in 0 ..< 60 {
			app: App
			init_app(&app, "/notes")
			defer destroy_app(&app)
			buffer := new(Buffer, heap())
			append(&app.buffers, buffer)
			app.buffer = buffer
			// One in twenty has enough code to use the cache for long regions.
			start := ""
			if document % 20 == 0 {
				code := strings.repeat("x = call(1) # note\n\"\"\"a\nb\"\"\"\n", 600)
				start = path == "note.md" ? cat("```python\n", code) : code
			}
			init_buf(buffer, start)
			buffer.disk.path = keep(path)
			app.width, app.height = 30, 8
			for step in 0 ..< (start == "" ? 60 : 12) {
				length := len(buffer.snapshot.text)
				switch rand.int_max(12) {
				case 0 ..= 4:
					point(buffer, rand.int_max(length + 1))
					modify(&app, "insert", rand.choice(FRAGMENTS[:]))
				case 5:
					start := boundary(buffer.snapshot.text, rand.int_max(length + 1))
					end := boundary(buffer.snapshot.text, min(length, start + rand.int_max(12)))
					select_all(buffer, []Sel{{start, end}})
					modify(&app, "replace", "")
				case 6:
					undo(buffer, rand.int_max(2) == 0)
				case 7:
					app.width = 1 + rand.int_max(60)
				case 8:
					app.raw = !app.raw
				case 9:
					app.writing_width = rand.choice_enum(Writing_Width)
				case:
					motion(&app, rand.choice(moves), 1 + rand.int_max(3))
				}
				if !same_layout(&app) {
					testing.expectf(
						t,
						false,
						"layouts differ at step %d, width %d, raw %v, cursors %v: %q",
						step,
						app.width,
						app.raw,
						positions(buffer),
						buffer.snapshot.text[:min(2000, len(buffer.snapshot.text))],
					)
					return
				}
				virtual.arena_free_all(&arena)
				free_all(context.temp_allocator)
			}
		}
	}
}

// Revealing the bullet on the second line turns it into a table rule.
@(test)
cursor_makes_a_table :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	init_buf(&buffer, "a|b\n- |--\nlong|c\n\nd|e")
	defer free_buffer(&buffer)
	app := App {
		buffer = &buffer,
		width  = 30,
		height = 8,
	}
	for cursor in 0 ..= len(buffer.snapshot.text) {
		point(&buffer, cursor)
		testing.expect(t, same_layout(&app))
		document := document_layout(&app, &buffer)
		testing.expect_value(t, len(document.tables), cursor == 4 ? 1 : 0)
	}
}
