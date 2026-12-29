package main

import "core:mem/virtual"
import "core:testing"

keys :: proc(app: ^App, inputs: ..string) {
	for key in inputs {
		edit_key(app, key)
	}
}

@(test)
edit_transactions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	init_buf(&buffer, "one  \r\ntwo")
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	keys(&app, "v", "right", "right", "alt-;", "a", "!", "enter", "👋", "esc")
	testing.expect_value(t, buffer.snapshot.text, "one!\r\n👋  \r\ntwo")
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, "one  \r\ntwo")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{2, 0})
	keys(&app, "U")
	testing.expect_value(t, buffer.snapshot.text, "one!\r\n👋  \r\ntwo")
	keys(&app, "u", ";", "2", "right", "v", "left", "c", "x", "esc", "u")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{2, 1})
	keys(&app, ";", "g", "e", ">", "<")
	testing.expect_value(t, buffer.snapshot.text, "one  \r\ntwo")
	keys(&app, "alt-up")
	testing.expect_value(t, buffer.snapshot.text, "two\r\none  ")
	keys(&app, "alt-down")
	testing.expect_value(t, buffer.snapshot.text, "one  \r\ntwo")
}

@(test)
selection_commands :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	buffer: Buffer
	init_buf(&buffer, "(red) blue red")
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	keys(&app, "m", "m")
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 4)
	keys(&app, "m", "i", "(", "\"", "z", "y", "g", "e", "\"", "z", "P")
	testing.expect_value(t, buffer.snapshot.text, "(red) blue redred")
	keys(&app, "u", "g", "g", "t", "b")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{0, 5})
	keys(&app, ";", "f", "e", "m", "a", "w", "y")
	testing.expect_value(t, app.registers[0], "blue ")
	keys(&app, "%")
	search(&app, "s", "r.d")
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
	keys(&app, "c", "X", "esc")
	testing.expect_value(t, buffer.snapshot.text, "(X) blue X")
	keys(&app, "u")
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
	keys(&app, "%")
	search(&app, "S", " +")
	testing.expect_value(t, len(buffer.snapshot.sels), 3)
	keys(&app, "alt-,", ",", ";", "i", "*", "esc", ".")
	testing.expect_value(t, buffer.snapshot.text, "(red) blu**e red")
}

@(test)
counted_motions :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	buffer: Buffer
	init_buf(&buffer, "one two three\nabc abc\nlast")
	app := App {
		buffer = &buffer,
		width  = 40,
		height = 10,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	keys(&app, "w", "y")
	testing.expect_value(t, app.registers[0], "one ")
	keys(&app, "w", "y")
	testing.expect_value(t, app.registers[0], "two ")
	keys(&app, "g", "g", "2", "w", "y")
	testing.expect_value(t, app.registers[0], "one two ")
	keys(&app, "g", "g", "2", "t", "e", "y")
	testing.expect_value(t, app.registers[0], "one two thr")
	keys(&app, "2", "G", "e", "y")
	testing.expect_value(t, app.registers[0], "abc")
	keys(&app, "b")
	testing.expect_value(t, buffer.snapshot.sels[0].cursor, 14)
	keys(&app, "g", "g", "x", "x", "y")
	testing.expect_value(t, app.registers[0], "one two three\nabc abc\n")
	keys(&app, "g", "g", "v", "right", "C")
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
	testing.expect_value(t, buffer.snapshot.sels[1], Sel{14, 15})
	keys(&app, "d", "u")
	testing.expect_value(t, len(buffer.snapshot.sels), 2)
	keys(&app, ",", ";")
	search(&app, "/", "abc")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{14, 16})
	keys(&app, "n")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{18, 20})
	keys(&app, "N")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{14, 16})
	search(&app, "/", "[")
	testing.expect_value(t, app.message, "Invalid regular expression")
}

@(test)
editable_boundaries :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	source := "abc\r\n界e\u0301👩🏽‍💻 (text)\n\n# *note*\r\n"
	for start := 0; start < len(source); {
		after := next_char(source, start)
		for offset in start ..< after {
			testing.expect_value(t, boundary(source, offset), start)
		}
		start = after
	}
	buffer: Buffer
	init_buf(&buffer, source)
	defer free_buffer(&buffer)
	app := App {
		buffer = &buffer,
		width  = 4,
		height = 3,
		watch  = -1,
	}
	defer destroy_app(&app)
	// Exercise every initial selection with wide characters, combining marks,
	// a final empty row, narrow soft wraps, and a mixture of LF and CRLF.
	for start := 0;; start = next_char(source, start) {
		for operation in ([]string{"d", "alt-up", "alt-down", ">", "<", "c"}) {
			point(&buffer, start)
			keys(&app, "v", "down", "C", "esc", operation)
			if operation == "c" {
				keys(&app, "界", "esc")
			}
			testing.expect(t, valid_snapshot(buffer.snapshot))
			if len(buffer.past) > 0 {
				undo(&buffer, false)
			}
			testing.expect_value(t, buffer.snapshot.text, source)
			testing.expect(t, valid_snapshot(buffer.snapshot))
		}
		if start == len(source) {
			break
		}
	}
}
