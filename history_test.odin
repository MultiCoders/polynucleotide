package main

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:testing"

@(test)
private_history_round_trip :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	root := storage_test_directory(t)
	defer os.remove_all(root)
	state := cat(root, "/isolated/state")
	path := cat(root, "/note.md")
	base := "base\r\n"
	edit := Snap{"αβ  \r\nend", []Sel{{2, 0}, {8, 8}}}
	history := History {
		base        = base,
		base_exists = true,
		paused      = true,
		past        = []Snap{{base, []Sel{{0, 0}}}},
		current     = edit,
		future      = []Snap{{"redo", []Sel{{4, 4}}}},
	}
	if !testing.expect_value(t, store_history(path, history, state_home = state), "") {
		return
	}
	file := history_path(path, state, false)
	info: linux.Stat
	testing.expect(t, linux.stat(strings.clone_to_cstring(file), &info) == nil)
	testing.expect(t, info.mode == linux.S_IFREG + PRIVATE_FILE)
	testing.expect(t, linux.stat(strings.clone_to_cstring(os.dir(file)), &info) == nil)
	testing.expect(t, info.mode == linux.S_IFDIR + PRIVATE_FILE + {.IXUSR})
	loaded, ok := load_history(path, state_home = state)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, loaded.base, base)
	testing.expect(t, loaded.base_exists && loaded.paused)
	testing.expect_value(t, loaded.current.text, edit.text)
	testing.expect(t, len(loaded.current.sels) == 2 && loaded.current.sels[0] == edit.sels[0])
	testing.expect(t, len(loaded.past) == 1 && loaded.past[0].text == base)
	testing.expect(t, len(loaded.future) == 1 && loaded.future[0].text == "redo")
	history.base = ""
	history.base_exists = false
	history.paused = false
	testing.expect_value(t, store_history(path, history, state_home = state), "")
	changed, found := load_history(path, state_home = state)
	testing.expect(t, found && !changed.base_exists && !changed.paused)
}

@(test)
reject_bad_history :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	state := storage_test_directory(t)
	defer os.remove_all(state)
	path := cat(state, "/note.md")
	history := History {
		current = Snap{"a\r\nb", []Sel{{0, 0}}},
	}
	if !testing.expect_value(t, store_history(path, history, state_home = state), "") {
		return
	}
	file := history_path(path, state, false)
	data, failure := read_regular(file)
	if !testing.expect_value(t, failure, "") {
		return
	}
	other := cat(state, "/other.md")
	testing.expect_value(t, replace_file(history_path(other, state, false), data), "")
	_, wrong_path := load_history(other, state_home = state)
	testing.expect(t, !wrong_path)
	data[len(data) - 1] ~= 1
	testing.expect_value(t, replace_file(file, data), "")
	_, damaged := load_history(path, state_home = state)
	testing.expect(t, !damaged)
	testing.expect_value(t, replace_file(file, data[:12]), "")
	_, truncated := load_history(path, state_home = state)
	testing.expect(t, !truncated)
	history.past = []Snap{{"α", []Sel{{0, 1}}}}
	testing.expect_value(t, store_history(path, history, state_home = state), "")
	_, misaligned := load_history(path, state_home = state)
	testing.expect(t, !misaligned)
	testing.expect(t, !valid_snapshot({"a\r\nb", []Sel{{0, 2}}}))
	testing.expect(t, !valid_snapshot({"x", []Sel{{0, 9}}}))
	testing.expect(t, !valid_snapshot({"abc", []Sel{{0, 1}, {1, 2}}}))
}

@(test)
bound_history_and_refuse_public_state :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	state := storage_test_directory(t)
	defer os.remove_all(state)
	path := cat(state, "/note.md")
	snapshot := Snap{"edit", []Sel{{0, 0}}}
	history := History {
		current = snapshot,
		past    = make([]Snap, 105),
	}
	for &entry in history.past {
		entry = snapshot
	}
	history.past[5] = Snap{"oldest kept", []Sel{{0, 0}}}
	testing.expect_value(t, store_history(path, history, state_home = state), "")
	loaded, ok := load_history(path, state_home = state)
	testing.expect(t, ok && len(loaded.past) == 100 && loaded.past[0].text == "oldest kept")
	big := Snap{strings.repeat("x", 1024 * 1024), []Sel{{0, 0}}}
	for &entry in history.past {
		entry = big
	}
	record, size := bounded_record(path, history)
	testing.expect(t, size <= HISTORY_LIMIT && len(record.history.past) == 15)
	directory := strings.clone_to_cstring(cat(state, "/polynucleotide"))
	testing.expect(t, linux.chmod(directory, {.IRUSR, .IWUSR, .IXUSR, .IROTH}) == nil)
	testing.expect(t, store_history(path, history, state_home = state) != "")
	_, public := load_history(path, state_home = state)
	testing.expect(t, !public)
}

@(test)
protect_other_sessions_recovery :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	state := storage_test_directory(t)
	defer os.remove_all(state)
	path := cat(state, "/note.md")
	first, second: [CHECKSUM_BYTES]byte
	history := History {
		base        = "base",
		base_exists = true,
		current     = Snap{"base", []Sel{{0, 0}}},
	}
	testing.expect_value(t, store_history(path, history, &first, state), "")
	_, found := load_history(path, &second, state)
	testing.expect(t, found && first == second)
	history.current.text = "unsaved"
	testing.expect_value(t, store_history(path, history, &first, state), "")
	testing.expect(t, first != second)
	history.current.text = "mine"
	testing.expect(t, store_history(path, history, &second, state) != "")
	stored, ok := load_history(path, state_home = state)
	testing.expect(t, ok && stored.current.text == "unsaved")
	history.base = "unsaved"
	history.current.text = "unsaved"
	testing.expect_value(t, store_history(path, history, &first, state), "")
	history.current.text = "mine"
	testing.expect_value(t, store_history(path, history, &second, state), "")
}

@(test)
reject_state_inside_notes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	root := storage_test_directory(t)
	defer os.remove_all(root)
	notes := cat(root, "/notes")
	testing.expect(t, os.make_directory(notes) == nil)
	alias := cat(root, "/alias")
	testing.expect(t, linux.symlink("notes", strings.clone_to_cstring(alias)) == nil)
	path := cat(notes, "/note.md")
	history := History {
		current = Snap{"draft", []Sel{{0, 0}}},
	}
	testing.expect(t, store_history(path, history, nil, cat(notes, "/state"), notes) != "")
	testing.expect(t, store_history(path, history, nil, cat(alias, "/state"), notes) != "")
	files, err := os.read_all_directory_by_path(notes, context.allocator)
	testing.expect(t, err == nil && len(files) == 0)
	state := cat(root, "/notes-state")
	testing.expect_value(t, store_history(path, history, nil, state, notes), "")
	_, found := load_history(path, nil, state, notes)
	testing.expect(t, found)
}

@(test)
keep_steps_since_save :: proc(t: ^testing.T) {
	step :: proc(text: string) -> Snap {
		return {text = text}
	}
	past := []Snap{step("old"), step("saved"), step("one"), step("saved"), step("two")}
	history := History {
		base    = "saved",
		current = step("now"),
		past    = past,
		future  = []Snap{step("later")},
	}
	kept := since_save(history)
	testing.expect(t, len(kept.past) == 2 && kept.past[0].text == "saved")
	testing.expect_value(t, len(kept.future), 1)
	// Nothing is unsaved.
	history.current = step("saved")
	kept = since_save(history)
	testing.expect(t, len(kept.past) == 0 && len(kept.future) == 0)
	// Undone past the save. The next redo step is last.
	history.current = step("now")
	history.past = past[:1]
	history.future = []Snap{step("later"), step("saved"), step("one")}
	kept = since_save(history)
	testing.expect_value(t, len(kept.past), 0)
	testing.expect(t, len(kept.future) == 2 && kept.future[0].text == "saved")
	// The save is too old to be in either stack, so every step is newer.
	history.base = "older"
	kept = since_save(history)
	testing.expect(t, len(kept.past) == 1 && len(kept.future) == 3)
}
