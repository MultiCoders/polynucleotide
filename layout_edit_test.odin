package main

import "core:mem/virtual"
import "core:strings"
import "core:testing"

@(test)
edit_wrapped_links :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	source := "a界[x](hidden)cd [z](hidden)"
	init_buf(&buffer, source)
	app := App {
		buffer = &buffer,
		width  = 5, // Including the scrollbar.
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)

	// Row one displays a, a two-column grapheme and the label x. Extending
	// down to c must include all the concealed syntax when copied.
	keys(&app, "v", "down", "y")
	testing.expect_value(t, app.registers[0], "a界[x](hidden)c")
	keys(&app, "d")
	testing.expect_value(t, buffer.snapshot.text, "d [z](hidden)")
	keys(&app, "u", " ", "r")
	testing.expect(t, app.raw)
	testing.expect_value(t, buffer.snapshot.text, source)

	keys(&app, " ", "r", "%")
	search(&app, "s", "hidden")
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
	rows := document_rows(&app, &buffer)
	for selection in buffer.snapshot.sels {
		y, x := cell_at(rows, selection.cursor)
		testing.expect_value(t, rows[y].cells[x].start, selection.cursor)
		testing.expect_value(t, rows[y].cells[x].text, "n")
	}
	keys(&app, "d")
	testing.expect_value(t, buffer.snapshot.text, "a界[x]()cd [z]()")
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, source)
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
}

@(test)
task_edits_skip_literals :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	source := "- [ ] work\r\n* [X] rest\r\n```\r\n- [ ] example\r\n```"
	init_buf(&buffer, source)
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	keys(&app, "%", " ", "x")
	testing.expect_value(
		t,
		buffer.snapshot.text,
		"- [x] work\r\n* [ ] rest\r\n```\r\n- [ ] example\r\n```",
	)
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, source)
}

@(test)
click_places_cursor :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	// A 20 column terminal with a 10 column centered page: the margin is 5.
	source := "top\na界[x](hidden)cd efghij\nend"
	init_buf(&buffer, source)
	app := App {
		buffer = &buffer,
		width  = 20,
		height = 6,
		watch  = -1,
	}
	app.writing_width = .Centered
	app.width_percent = 50
	defer free_buffer(&buffer)
	defer destroy_app(&app)

	Click :: struct {
		row, column, offset: int,
	}
	for expected in ([]Click {
			{0, 6, 1}, // Second character of the first row.
			{0, 0, 0}, // Left margin.
			{0, 18, 3}, // Past the end of the line.
			{1, 6, 5}, // Both halves of a wide character.
			{1, 7, 5},
			{1, 8, 9}, // A link label with concealed syntax.
			{2, 5, 22}, // The second screen row of a wrapped line.
			{4, 5, 29}, // Below the last row.
		}) {
		point(&buffer, 0)
		click(&app, expected.row, expected.column)
		testing.expect_value(t, buffer.snapshot.sels[0], Sel{expected.offset, expected.offset})
	}
	point(&buffer, 0)
	click(&app, 5, 5)
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 0) // Status line.
	click(&app, 1, 19)
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 0) // Scrollbar.
	keys(&app, "v")
	click(&app, 0, 7)
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{0, 2})
	// A scrolled view starts at buffer.top.
	keys(&app, "esc")
	buffer.top = 3
	click(&app, 0, 6)
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 30)
}

@(test)
wheel_keeps_column :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	init_buf(&buffer, "abcdef\n\n\nabcdef\nlast")
	app := App {
		buffer = &buffer,
		width  = 20,
		height = 6,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	point(&buffer, 4)
	// Short lines in between do not matter, nor does a half-typed command.
	keys(&app, "5", "g")
	dispatch(&app, "wheel-down", false)
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{13, 13})
	testing.expect(t, app.prefix == "" && app.count == 0)
	dispatch(&app, "wheel-up", false)
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{4, 4})
}

@(test)
wheel_moves_page_and_cursor :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	init_buf(&buffer, strings.repeat("x\n", 19)) // Twenty rows, the last one empty.
	app := App {
		buffer = &buffer,
		width  = 20,
		height = 11, // Ten rows of text.
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	point(&buffer, 4) // Row two.
	Step :: struct {
		key:      string,
		top, row: int,
	}
	for expected in ([]Step {
			{"wheel-down", 3, 5},
			{"wheel-down", 6, 8},
			{"wheel-down", 9, 11},
			{"wheel-down", 10, 14}, // The page stops, the cursor continues.
			{"wheel-down", 10, 17},
			{"wheel-down", 10, 19},
			{"wheel-down", 10, 19},
			{"wheel-up", 7, 16},
			{"wheel-up", 4, 13},
			{"wheel-up", 1, 10},
			{"wheel-up", 0, 7},
			{"wheel-up", 0, 4},
			{"wheel-up", 0, 1},
			{"wheel-up", 0, 0},
		}) {
		dispatch(&app, expected.key, false)
		screen(&app)
		testing.expect_value(t, buffer.top, expected.top)
		testing.expect_value(t, buffer.snapshot.sels[0].cursor, expected.row * 2)
	}
}

@(test)
decode_mouse_reports :: proc(t: ^testing.T) {
	key, size, paste := decode_key("\x1b[<0;12;3Mx", false)
	testing.expect(t, size == 10 && !paste)
	row, column, ok := decode_click(key)
	testing.expect(t, ok && row == 2 && column == 11)
	// Releases, other buttons and unfinished reports never move the cursor.
	key, size, _ = decode_key("\x1b[<0;12;3m", false)
	testing.expect(t, key == "" && size == 10)
	key, _, _ = decode_key("\x1b[<2;12;3M", false)
	testing.expect_value(t, key, "")
	_, size, _ = decode_key("\x1b[<0;12", false)
	testing.expect_value(t, size, 0)
	key, _, _ = decode_key("\x1b[<65;1;1M", false)
	testing.expect_value(t, key, "wheel-down")
	_, _, ok = decode_click("[<0;0;0M")
	testing.expect(t, !ok)
}
