package main

import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import "core:unicode"

// Move to the nearest saved snapshot, retaining the undo steps before it.
// It sits on the redo stack if the user undid past the last save. If it aged
// out, no remaining step leads to the saved text, so start from that alone.
restore_saved_snapshot :: proc(buffer: ^Buffer) {
	saved := buffer.disk.text
	found := buffer.snapshot.text == saved
	for steps := 1; !found && steps <= max(len(buffer.past), len(buffer.future)); steps += 1 {
		for redo in ([]bool{false, true}) {
			stack := redo ? buffer.future[:] : buffer.past[:]
			if steps > len(stack) || stack[len(stack) - steps].text != saved {
				continue
			}
			for _ in 0 ..< steps {
				undo(buffer, redo)
			}
			found = true
			break
		}
	}
	if !found {
		clear_stack(&buffer.past)
		put(&buffer.snapshot.text, saved)
		point(buffer, 0)
	}
	clear_stack(&buffer.future)
}

quit_editor :: proc(app: ^App, discard: bool) {
	// A journal still being written could otherwise bring back edits that are
	// about to be discarded.
	collect_journal(app, wait = true)
	for buffer in app.buffers {
		if !dirty(buffer) {
			continue
		}
		if !discard {
			say(
				app,
				cat(
					"Unsaved: ",
					relative_name(app, buffer.alias),
					" · :wa or :q! to discard all",
				),
			)
			return
		}
		// An intentional discard must not reappear as a crash on next launch.
		if buffer.recovery_checksum != {} {
			restore_saved_snapshot(buffer)
			buffer.paused = false
			buffer.journal = true
			persist(app, buffer)
		}
		buffer.journal = false
	}
	app.quit = true
}

toggle_center :: proc(app: ^App) {
	app.writing_width = app.writing_width == .Full ? .Centered : .Full
}

command :: proc(app: ^App, input: string) {
	argument := strings.trim_space(input)
	name, _ := strings.split_iterator(&argument, " ")
	argument = strings.trim_space(argument)
	switch name {
	case "w", "wq":
		if save(app, app.buffer, true) && name == "wq" {
			quit_editor(app, false)
		}
	case "wa":
		for buffer in app.buffers {
			if dirty(buffer) || buffer.conflict || buffer.paused {
				if !save(app, buffer, true) {
					return
				}
			}
		}
		say(app, "All saved")
	case "q", "q!":
		quit_editor(app, name == "q!")
	case "center":
		switch argument {
		case "":
			toggle_center(app)
		case "on":
			app.writing_width = .Centered
		case "off":
			app.writing_width = .Full
		case "insert":
			app.writing_width = .Insert_Only
		case:
			say(app, "Use :center, :center on, :center off or :center insert")
		}
	case "raw":
		app.raw = !app.raw
	case "review":
		begin_review(app)
	case "e", "open":
		if argument == "" {
			picker(app, "f")
		} else {
			path := argument
			if !os.is_absolute_path(path) {
				path, _ = filepath.join([]string{app.root, path})
			}
			open_note(app, path)
		}
	case "categories":
		picker(app, "categories")
	case "category":
		add_category(app, argument)
	case "autosave":
		if argument == "off" {
			app.autosave = 0
			say(app, "Autosave off")
		} else if ms, ok := strconv.parse_int(argument, 10); ok && valid_autosave_ms(ms) {
			app.autosave = time.Duration(ms) * time.Millisecond
			say(app, cat("Autosave after ", argument, " ms"))
		} else {
			say(app, "Use :autosave off or :autosave 100…86400000 (ms)")
		}
	case "help":
		say(app, "Space files/links · v select · i insert · :w save · :q quit · :review")
	case:
		say(app, cat("Unknown command: ", name))
	}
}

query_key :: proc(app: ^App, key: string, paste: bool) {
	if !paste {
		switch key {
		case "ctrl-c", "esc":
			app.panel = .Edit
			return
		case "enter":
			if app.panel == .Picker {
				choose(app)
				return
			}
			app.panel = .Edit
			query := strings.clone(app.query)
			switch app.prompt {
			case ":":
				command(app, query)
			case "grep":
				picker(app, "/", query)
			case:
				search(app, app.prompt, query)
			}
			return
		case "up", "down", "pageup", "pagedown":
			if app.panel == .Picker {
				delta := strings.has_prefix(key, "page") ? picker_page_size(app) : 1
				if key == "up" || key == "pageup" {
					delta = -delta
				}
				app.choice = clamp(app.choice + delta, 0, max(0, len(filtered_choices(app)) - 1))
			}
			return
		case "left":
			app.query_cursor = prev_char(app.query, app.query_cursor)
			return
		case "right":
			app.query_cursor = next_char(app.query, app.query_cursor)
			return
		case "home":
			app.query_cursor = 0
			return
		case "end":
			app.query_cursor = len(app.query)
			return
		}
	}
	at := app.query_cursor
	if !paste && key == "back" {
		app.query_cursor = prev_char(app.query, at)
		put(&app.query, cat(app.query[:app.query_cursor], app.query[at:]))
	} else if !paste && key == "del" {
		put(&app.query, cat(app.query[:at], app.query[next_char(app.query, at):]))
	} else if (paste || is_text(key)) && note_text(key) {
		put(&app.query, cat(app.query[:at], key, app.query[at:]))
		app.query_cursor += len(key)
	}
	app.query_cursor = boundary(app.query, app.query_cursor)
	app.choice = 0
}

open_url :: proc(app: ^App) {
	for character in app.destination {
		if unicode.is_control(character) {
			say(app, "URL contains control characters")
			return
		}
	}
	// Odin's bare executable lookup can fall back to the working directory.
	// Never run an untrusted file named xdg-open from the notes directory.
	executable: string
	for directory in strings.split(os.get_env("PATH", context.allocator), ":") {
		if os.is_absolute_path(directory) {
			candidate := cat(directory, "/xdg-open")
			if linux.access(strings.clone_to_cstring(candidate), linux.X_OK) == nil {
				executable = candidate
				break
			}
		}
	}
	if executable == "" {
		say(app, "xdg-open unavailable")
		return
	}
	child, err := os.process_start({command = []string{executable, app.destination}})
	if err == nil {
		state, wait_error := os.process_wait(child)
		if wait_error == nil && state.exit_code == 0 {
			return
		}
	}
	say(app, "xdg-open failed")
}

WHEEL_LINES :: 3

dispatch :: proc(app: ^App, key: string, paste: bool) {
	if !paste && key == "focus" {
		check_files(app)
		return
	}
	if !paste {
		if key == "wheel-up" || key == "wheel-down" {
			direction := key == "wheel-up" ? "up" : "down"
			if app.panel == .Edit || app.panel == .Manual {
				say(app, "")
				drop_pending_keys(app)
				motion(app, direction, WHEEL_LINES)
				// Move the page as well, so the cursor keeps its screen row.
				// Drawing stops the page at the end of the document.
				buffer := current(app)
				delta := key == "wheel-up" ? -WHEEL_LINES : WHEEL_LINES
				buffer.top = max(0, buffer.top + delta)
				return
			}
			for _ in 0 ..< WHEEL_LINES {
				dispatch(app, direction, false)
			}
			return
		}
		if row, column, ok := decode_click(key); ok {
			if app.panel == .Edit || app.panel == .Manual {
				say(app, "")
				click(app, row, column)
			}
			return
		}
	}
	say(app, "")
	switch app.panel {
	case .Edit:
		edit_key(app, key, paste)
	case .Manual:
		manual_key(app, key, paste)
	case .Prompt, .Picker:
		query_key(app, key, paste)
	case .Confirm:
		if paste {
			return
		}
		if key == "down" || key == "up" {
			app.confirm_top = max(0, app.confirm_top + (key == "down" ? 1 : -1))
		} else if key == "y" {
			app.panel = .Edit
			if app.confirm == "Open URL" {
				open_url(app)
			} else {
				open_note(
					app,
					strings.clone(app.destination),
					strings.clone(app.heading),
					approved = app.approved_path,
				)
			}
		} else if key == "n" || key == "esc" || key == "ctrl-c" {
			app.panel = .Edit
		}
		if app.buffer == nil && app.panel == .Edit {
			app.quit = true
		}
	case .Review, .Resolve, .Preview:
		if !paste {
			review_key(app, key)
		}
	}
}
