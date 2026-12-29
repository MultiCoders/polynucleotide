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
	}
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
	}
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
