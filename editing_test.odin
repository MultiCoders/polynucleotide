package main

import "core:math/rand"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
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
			undo(&buffer, false)
			testing.expect_value(t, buffer.snapshot.text, source)
			testing.expect(t, valid_snapshot(buffer.snapshot))
		}
		if start == len(source) {
			break
		}
	}
}

@(test)
repeated_word_motion :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	buffer: Buffer
	init_buf(&buffer, "a.b c")
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	// A selected one-character word looks the same as a plain cursor, so each
	// step must look at the text to see that the next word starts right away.
	for expected in ([]Sel{{1, 1}, {2, 3}, {4, 4}, {4, 4}}) {
		keys(&app, "w")
		testing.expect_value(t, buffer.snapshot.sels[0], expected)
	}
	keys(&app, "g", "g", "v", "w", "w")
	testing.expect_value(t, buffer.snapshot.sels[0], Sel{0, 3})
}

@(test)
repeated_line_selection :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for source in ([]string{"\nsecond\nthird\n", "\r\nsecond\r\nthird\r\n"}) {
		first := line_after(source, 0)
		second := line_after(source, first)
		buffer: Buffer
		init_buf(&buffer, source)
		app := App {
			buffer = &buffer,
			watch  = -1,
		}
		defer free_buffer(&buffer)
		defer destroy_app(&app)
		keys(&app, "x", "y")
		testing.expect_value(t, app.registers[0], source[:first])
		// The yank ended the sequence, so x starts again on the blank line.
		keys(&app, "x", "y")
		testing.expect_value(t, app.registers[0], source[:first])
		keys(&app, "x", "x", "y")
		testing.expect_value(t, app.registers[0], source[:second])
		keys(&app, "g", "g", "2", "x", "y")
		testing.expect_value(t, app.registers[0], source[:second])
		keys(&app, "g", "g", "x", "2", "x", "y")
		testing.expect_value(t, app.registers[0], source)
		keys(&app, "g", "g", "v", "x", "x", "d")
		testing.expect_value(t, buffer.snapshot.text, source[second:])
	}
}

same_state :: proc(left, right: Snap) -> bool {
	return left.text == right.text && slice.equal(left.sels, right.sels)
}

same_states :: proc(left, right: []Snap) -> bool {
	if len(left) != len(right) {
		return false
	}
	for state, index in left {
		if !same_state(state, right[index]) {
			return false
		}
	}
	return true
}

// Undo stores differences. Random editing must behave as if it kept whole
// copies, and the journal must contain the same copies.
@(test)
undo_matches_whole_copies :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	fragments := []string {
		"a",
		"aa",
		"\n",
		"\r\n",
		"界",
		"e\u0301",
		"👩🏽‍💻",
		"",
		"aaa\naaa",
	}
	copy_state :: proc(state: Snap) -> Snap {
		return {strings.clone(state.text), slice.clone(state.sels)}
	}
	for _ in 0 ..< 40 {
		app: App
		init_app(&app, "/notes")
		defer destroy_app(&app)
		buffer := new(Buffer, heap())
		append(&app.buffers, buffer)
		app.buffer = buffer
		init_buf(buffer, "aaaa\naaaa\r\n界界")
		buffer.disk.exists = true
		buffer.disk.text = keep(buffer.snapshot.text)
		past, future: [dynamic]Snap
		// What the editor did before it stored differences.
		edit :: proc(app: ^App, past, future: ^[dynamic]Snap, value: string) -> bool {
			previous := copy_state(app.buffer.snapshot)
			modify(app, rand.choice([]string{"insert", "back", "del", "replace"}), value)
			if app.buffer.snapshot.text == previous.text {
				return false
			}
			append(past, previous)
			if len(past) > HISTORY_STEPS {
				ordered_remove(past, 0)
			}
			clear(future)
			return true
		}
		// Phases of editing or undoing, so both stacks fill up.
		undoing := false
		for step in 0 ..< 400 {
			if rand.int_max(40) == 0 {
				undoing = !undoing
			}
			length := len(buffer.snapshot.text)
			action := undoing ? 4 + rand.int_max(3) : rand.int_max(6)
			switch action {
			case 0, 1:
				first := boundary(buffer.snapshot.text, rand.int_max(length + 1))
				second := boundary(buffer.snapshot.text, rand.int_max(length + 1))
				select_all(buffer, []Sel{{first, first}, {second, second}})
				edit(&app, &past, &future, rand.choice(fragments))
			case 2:
				// A group of edits is one step.
				start_insert(&app, rand.choice([]string{"i", "a"}))
				before := slice.clone(app.before_insert)
				grouped := false
				for _ in 0 ..< rand.int_max(5) {
					steps := len(past)
					full := steps == HISTORY_STEPS
					oldest := full ? past[0] : Snap{}
					if !edit(&app, &past, &future, rand.choice(fragments)) {
						continue
					}
					if grouped {
						pop(&past)
						if full {
							inject_at(&past, 0, oldest)
						}
					} else {
						past[len(past) - 1].sels = before
					}
					grouped = true
					if !same_history(buffer, past[:], future[:]) {
						testing.expect(t, false, "journal differs inside a group")
						return
					}
				}
				finish_insert(&app)
			case 3:
				if rand.int_max(8) == 0 {
					put(&buffer.disk.text, buffer.snapshot.text)
				}
			case:
				redo := action == 6 && rand.int_max(2) == 0
				from, to := &past, &future
				if redo {
					from, to = to, from
				}
				if len(from) > 0 {
					append(to, copy_state(buffer.snapshot))
					expected := pop(from)
					undo(buffer, redo)
					if !same_state(buffer.snapshot, expected) {
						testing.expectf(t, false, "step %d restored another state", step)
						return
					}
				} else {
					undo(buffer, redo)
				}
			}
			if !same_history(buffer, past[:], future[:]) {
				testing.expectf(t, false, "journal differs at step %d", step)
				return
			}
		}
	}
}

// Also turn the journal back into steps, as opening after a crash does.
same_history :: proc(buffer: ^Buffer, past, future: []Snap) -> bool {
	expected := since_save(
		{base = buffer.disk.text, current = buffer.snapshot, past = past, future = future},
	)
	copied := copy_for_journal(buffer)
	history := buffer_history(&copied)
	if !same_states(history.past, expected.past) || !same_states(history.future, expected.future) {
		return false
	}
	restored: Buffer
	init_buf(&restored, "")
	defer free_buffer(&restored)
	free_snap(restored.snapshot)
	restored.snapshot = clone_snap(history.current)
	append_steps(&restored.past, history.past, history.current)
	append_steps(&restored.future, history.future, history.current)
	return(
		same_states(whole_states(restored.snapshot, restored.past[:]), expected.past) &&
		same_states(whole_states(restored.snapshot, restored.future[:]), expected.future) \
	)
}

@(test)
undo_while_inserting :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	buffer: Buffer
	init_buf(&buffer, "end")
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	keys(&app, "i")
	modify(&app, "insert", "one ")
	undo(&buffer, false)
	testing.expect_value(t, buffer.snapshot.text, "end")
	modify(&app, "insert", "two ")
	modify(&app, "insert", "three ")
	keys(&app, "esc", "U")
	testing.expect_value(t, buffer.snapshot.text, "two three end")
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, "end")
	keys(&app, "U")
	testing.expect_value(t, buffer.snapshot.text, "two three end")
}

@(test)
undo_stores_differences :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	buffer: Buffer
	init_buf(&buffer, strings.repeat("line\n", 20000))
	app := App {
		buffer = &buffer,
		watch  = -1,
	}
	defer free_buffer(&buffer)
	defer destroy_app(&app)
	for step in 0 ..< 150 {
		point(&buffer, step * 600)
		modify(&app, "insert", "x")
	}
	undo(&buffer, false)
	stored := 0
	for step in buffer.past {
		stored += len(step.text) + step.end_exclusive - step.start
	}
	testing.expect_value(t, len(buffer.past), HISTORY_STEPS - 1)
	testing.expect_value(t, stored, HISTORY_STEPS - 1)
}
