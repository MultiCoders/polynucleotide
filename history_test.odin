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
	if !testing.expect_value(t, store_history(path, history, state), "") {
		return
	}
	file := history_path(path, state, false)
	info: linux.Stat
	testing.expect(t, linux.stat(strings.clone_to_cstring(file), &info) == nil)
	testing.expect(t, info.mode == linux.S_IFREG + PRIVATE_FILE)
	testing.expect(t, linux.stat(strings.clone_to_cstring(os.dir(file)), &info) == nil)
	testing.expect(t, info.mode == linux.S_IFDIR + PRIVATE_FILE + {.IXUSR})
	loaded, ok := load_history(path, state)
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
	testing.expect_value(t, store_history(path, history, state), "")
	changed, found := load_history(path, state)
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
	if !testing.expect_value(t, store_history(path, history, state), "") {
		return
	}
	file := history_path(path, state, false)
	data, failure := read_regular(file)
	if !testing.expect_value(t, failure, "") {
		return
	}
	other := cat(state, "/other.md")
	testing.expect_value(t, replace_file(history_path(other, state, false), data), "")
	_, wrong_path := load_history(other, state)
	testing.expect(t, !wrong_path)
	data[len(data) - 1] ~= 1
	testing.expect_value(t, replace_file(file, data), "")
	_, damaged := load_history(path, state)
	testing.expect(t, !damaged)
	testing.expect_value(t, replace_file(file, data[:12]), "")
	_, truncated := load_history(path, state)
	testing.expect(t, !truncated)
	history.past = []Snap{{"α", []Sel{{0, 1}}}}
	testing.expect_value(t, store_history(path, history, state), "")
	_, misaligned := load_history(path, state)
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
	testing.expect_value(t, store_history(path, history, state), "")
	loaded, ok := load_history(path, state)
	testing.expect(t, ok && len(loaded.past) == 100 && loaded.past[0].text == "oldest kept")
	big := Snap{strings.repeat("x", 1024 * 1024), []Sel{{0, 0}}}
	for &entry in history.past {
		entry = big
	}
	record, size := bounded_record(path, history)
	testing.expect(t, size <= HISTORY_LIMIT && len(record.history.past) == 15)
	directory := strings.clone_to_cstring(cat(state, "/polynucleotide"))
	testing.expect(t, linux.chmod(directory, {.IRUSR, .IWUSR, .IXUSR, .IROTH}) == nil)
	testing.expect(t, store_history(path, history, state) != "")
	_, public := load_history(path, state)
	testing.expect(t, !public)
}
