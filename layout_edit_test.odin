package main

import "core:mem/virtual"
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
		width  = 4,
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
	rows := layout(source, app.width, positions(&buffer), app.raw)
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
