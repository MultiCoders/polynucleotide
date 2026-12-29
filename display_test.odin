package main

import "core:mem/virtual"
import "core:strings"
import "core:testing"

@(test)
centered_motions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	source := "abc界defg\r\nhi"
	buffer: Buffer
	init_buf(&buffer, source)
	defer free_buffer(&buffer)
	app := App {
		watch    = -1,
		buffer   = &buffer,
		width    = 15,
		settings = DEFAULT_SETTINGS,
		height   = 8,
	}
	defer destroy_app(&app)
	command(&app, "center on")
	testing.expect_value(t, document_width(&app), 6)
	frame := screen(&app)
	testing.expect(t, strings.contains(frame, "\x1b[1;5H"))
	testing.expect(t, strings.contains(frame, "\x1b[2;5H"))
	keys(&app, "right", "down")
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 8)
	keys(&app, "up", "C")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{1, 1})
	testing.expect_value(t, buffer.snapshot.sels[1], Sel{8, 8})
	keys(&app, ",", " ", "z")
	testing.expect_value(t, document_width(&app), 15)
	command(&app, "center insert")
	testing.expect_value(t, document_width(&app), 15)
	keys(&app, "i")
	testing.expect_value(t, document_width(&app), 6)
	app.width = 1
	testing.expect_value(t, document_width(&app), 1)
	screen(&app)
	app.width = 101
	testing.expect_value(t, document_width(&app), 40)
	keys(&app, "esc")
	testing.expect_value(t, document_width(&app), 101)
	testing.expect_value(t, buffer.snapshot.text, source)
	testing.expect(t, len(buffer.past) == 0 && !buffer.journal)
}

@(test)
fenced_highlights :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source :=
		"## Hello\r\n  ~~~Py title\r\ndef café():\r\n    '''abc\r\n# def'''\r\n  ~~~~\r\n" +
		"```other\nreturn 42\n```\n`inline`\n```odin\nmain :: proc() {\n/* open\nreturn"
	lines := render_lines(source, nil, false)
	testing.expect_value(t, lines[0].cells[0].syntax, Syntax.Heading2)
	testing.expect_value(t, lines[2].cells[0].syntax, Syntax.Keyword)
	testing.expect_value(t, lines[2].cells[4].syntax, Syntax.Function)
	testing.expect_value(t, lines[4].cells[0].syntax, Syntax.String)
	testing.expect_value(t, lines[7].cells[0].syntax, Syntax.Block_Code)
	testing.expect_value(t, lines[9].cells[0].syntax, Syntax.Inline_Code)
	testing.expect_value(t, lines[11].cells[8].syntax, Syntax.Keyword)
	testing.expect_value(t, lines[13].cells[0].syntax, Syntax.Comment)
	for row in layout(source, 3, []int{0}, false) {
		for cell in row.cells {
			if cell.text != " " {
				testing.expect_value(t, cell.text, source[cell.start:cell.end])
			}
			if cell.start >= len(source) - 6 && cell.start < len(source) {
				testing.expect_value(t, cell.syntax, Syntax.Comment)
			}
		}
	}
	raw := layout(source, 80, nil, true)
	testing.expect_value(t, row_text(raw[0]), "## Hello ")
	testing.expect_value(t, raw[2].cells[0].syntax, Syntax.Plain)
}

@(test)
source_file_view :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	text := "# [label](https://example.org)\n- [ ] **raw**\nreturn 42"
	buffer: Buffer
	init_buf(&buffer, text)
	defer free_buffer(&buffer)
	buffer.disk.path = keep("example.py")
	app := App {
		buffer = &buffer,
		width  = 80,
		height = 8,
		watch  = -1,
		osc    = true,
	}
	defer destroy_app(&app)
	lines := document_rows(&app, &buffer)
	testing.expect_value(t, row_text(lines[0]), "# [label](https://example.org) ")
	testing.expect_value(t, row_text(lines[1]), "- [ ] **raw** ")
	testing.expect_value(t, lines[0].cells[0].syntax, Syntax.Comment)
	testing.expect_value(t, lines[0].cells[3].url, "")
	point(&buffer, 4)
	follow(&app)
	testing.expect_value(t, app.panel, Panel.Edit)
	point(&buffer, lines[1].start)
	toggle_task(&app)
	testing.expect_value(t, buffer.snapshot.text, text)
	frame := screen(&app)
	testing.expect(t, strings.contains(frame, RED + "return"))
	testing.expect(t, strings.contains(frame, PURPLE + "42"))
	testing.expect(t, strings.contains(frame, GREY1 + "\x1b[3m# "))
	testing.expect(t, !strings.contains(frame, "\x1b]8;"))
}

@(test)
centered_tables :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	source := "intro\r\n|abcdefghijklmno|x|\r\n|---|---|\r\n|界|abcdefghijkl|\r\nafter\r\n|a|b|\r\n|---|---|"
	buffer: Buffer
	init_buf(&buffer, source)
	defer free_buffer(&buffer)
	app := App {
		buffer   = &buffer,
		watch    = -1,
		width    = 50,
		height   = 12,
		settings = DEFAULT_SETTINGS,
	}
	defer destroy_app(&app)
	rows := document_rows(&app, &buffer)
	testing.expect_value(t, len(rows), 7)
	for row, index in rows {
		wide := index >= 1 && index <= 3
		testing.expect_value(t, row.width, wide ? 30 : 20)
		if wide {
			pipes := table_dividers(row)
			testing.expect_value(t, len(pipes), 3)
			testing.expect_value(t, column_width(row.cells[:pipes[1]]), 16)
			testing.expect_value(t, column_width(row.cells[:pipes[2]]), 29)
		}
	}
	// Moving to the end of an expanded row must not create a blank row.
	keys(&app, "down", "end")
	testing.expect_value(t, len(document_rows(&app, &buffer)), 7)
	testing.expect(t, strings.contains(screen(&app), "\x1b[2;41H\x1b[2 q"))
	keys(&app, "home", "down", "down", "right", "d")
	testing.expect(t, strings.contains(buffer.snapshot.text, "||abcdefghijkl|"))
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, source)

	// If even the unpadded table overflows, wrap within the terminal.
	for width in 1 ..= 50 {
		app.width = width
		for row in document_rows(&app, &buffer) {
			testing.expect(t, column_width(row.cells) <= width)
			if row.start >= rows[1].start && row.start < rows[4].start {
				testing.expect_value(t, row.width, min(30, width))
			}
		}
	}
	app.width = 50
	app.raw = true
	for row in document_rows(&app, &buffer) {
		testing.expect_value(t, row.width, 20)
	}
	testing.expect_value(t, buffer.snapshot.text, source)
}
