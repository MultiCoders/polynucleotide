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
		watch  = -1,
		buffer = &buffer,
		width  = 15,
		height = 8,
	}
	defer destroy_app(&app)
	keys(&app, " ", "z")
	testing.expect_value(t, document_width(&app), 5)
	frame := screen(&app)
	testing.expect(t, strings.contains(frame, "\x1b[1;6H"))
	testing.expect(t, strings.contains(frame, "\x1b[2;6H"))
	keys(&app, "right", "down")
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 7)
	keys(&app, "up", "C")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{1, 1})
	testing.expect_value(t, buffer.snapshot.sels[1], Sel{7, 7})
	keys(&app, ",", " ", "z")
	testing.expect_value(t, document_width(&app), 15)
	command(&app, "center insert")
	testing.expect_value(t, document_width(&app), 15)
	keys(&app, "i")
	testing.expect_value(t, document_width(&app), 5)
	app.width = 1
	testing.expect_value(t, document_width(&app), 1)
	screen(&app)
	app.width = 101
	testing.expect_value(t, document_width(&app), 33)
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
