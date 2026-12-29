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
