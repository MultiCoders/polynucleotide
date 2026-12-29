package main

import "core:crypto/hash"
import "core:encoding/cbor"
import "core:encoding/hex"
import "core:os"
import "core:strings"
import "core:sys/linux"

History :: struct {
	base:                string,
	base_exists, paused: bool,
	current:             Snap,
	past, future:        []Snap,
}

History_Record :: struct {
	version: int,
	path:    string,
	history: History,
}

HISTORY_LIMIT :: 16 * 1024 * 1024
HISTORY_STEPS :: 100
CHECKSUM_BYTES :: 32

history_path :: proc(path, state_home: string, create: bool) -> string {
	home := state_home
	if home == "" {
		home = os.get_env("XDG_STATE_HOME", context.allocator)
		if !os.is_absolute_path(home) {
			user := os.get_env("HOME", context.allocator)
			if !os.is_absolute_path(user) {
				return ""
			}
			home = cat(user, "/.local/state")
		}
	}
	directory := cat(home, "/polynucleotide")
	if create {
		err := os.make_directory_all(directory, {.Read_User, .Write_User, .Execute_User})
		if err != nil && err != .Exist {
			return ""
		}
	}
	// A symlink or an existing public directory must not redirect or expose notes.
	info: linux.Stat
	if linux.lstat(strings.clone_to_cstring(directory), &info) != nil ||
	   info.uid != linux.geteuid() ||
	   info.mode != linux.S_IFDIR + PRIVATE_FILE + {.IXUSR} {
		return ""
	}
	key := hex.encode(hash.hash_string(.SHA256, path))
	return cat(directory, "/", string(key), ".undo")
}

// Conservative CBOR budget for text, keys, array lengths and two integers per
// selection. The complete base and current edit always take priority over undo.
snap_budget :: proc(snapshot: Snap) -> int {
	return 64 + len(snapshot.text) + 40 * len(snapshot.sels)
}

bounded_record :: proc(path: string, history: History) -> (record: History_Record, size: int) {
	record = {
		version = 1,
		path    = path,
		history = history,
	}
	size = 256 + len(path) + len(history.base) + snap_budget(history.current)
	past, future := len(history.past), len(history.future)
	// Both stacks pop from the end. Keep consecutive steps nearest the current edit.
	for step in 0 ..< HISTORY_STEPS {
		stack := history.past
		start := &past
		if future > 0 && (past == 0 || step % 2 == 1) {
			stack = history.future
			start = &future
		}
		if start^ == 0 {
			break
		}
		extra := snap_budget(stack[start^ - 1])
		if size + extra > HISTORY_LIMIT {
			break
		}
		size += extra
		start^ -= 1
	}
	record.history.past = history.past[past:]
	record.history.future = history.future[future:]
	return
}

store_history :: proc(path: string, history: History, state_home := "") -> string {
	destination := history_path(path, state_home, true)
	if destination == "" {
		return "cannot use private state directory"
	}
	record, size := bounded_record(path, history)
	if size > HISTORY_LIMIT {
		return "note exceeds recovery limit"
	}
	builder, err := strings.builder_make(CHECKSUM_BYTES, size)
	if err != nil || cbor.marshal_into_builder(&builder, record) != nil {
		return "cannot encode history"
	}
	data := builder.buf[:]
	hash.hash_bytes_to_buffer(.SHA256, data[CHECKSUM_BYTES:], data[:CHECKSUM_BYTES])
	return replace_file(destination, data)
}

// Decoded snapshots are owned by the caller's arena. Only replay them after
// comparing the stored base and existence flag against the freshly read disk.
load_history :: proc(path: string, state_home := "") -> (History, bool) {
	source := history_path(path, state_home, false)
	info: linux.Stat
	if source == "" ||
	   linux.lstat(strings.clone_to_cstring(source), &info) != nil ||
	   info.uid != linux.geteuid() ||
	   info.mode != linux.S_IFREG + PRIVATE_FILE {
		return {}, false
	}
	data, failure := read_regular(source, HISTORY_LIMIT)
	if failure != "" || len(data) <= CHECKSUM_BYTES {
		return {}, false
	}
	payload := data[CHECKSUM_BYTES:]
	if string(data[:CHECKSUM_BYTES]) != string(hash.hash_bytes(.SHA256, payload)) {
		return {}, false
	}
	record: History_Record
	if cbor.unmarshal(payload, &record, {.Disallow_Streaming}) != nil ||
	   record.version != 1 ||
	   record.path != path {
		return {}, false
	}
	history := record.history
	if len(history.past) + len(history.future) > HISTORY_STEPS ||
	   !note_text(history.base) ||
	   !valid_snapshot(history.current) {
		return {}, false
	}
	for snapshot in history.past {
		if !valid_snapshot(snapshot) {
			return {}, false
		}
	}
	for snapshot in history.future {
		if !valid_snapshot(snapshot) {
			return {}, false
		}
	}
	return history, true
}

valid_snapshot :: proc(snapshot: Snap) -> bool {
	if !note_text(snapshot.text) || len(snapshot.sels) == 0 {
		return false
	}
	// Validate sorted, disjoint ranges and both inclusive grapheme endpoints
	// in one forward scan, including selections pointing at EOF.
	previous_end := -1
	offset := 0
	for selection in snapshot.sels {
		start := min(selection.anchor, selection.cursor)
		end := max(selection.anchor, selection.cursor)
		if start <= previous_end || end > len(snapshot.text) {
			return false
		}
		for endpoint in ([2]int{start, end}) {
			for offset < endpoint {
				offset = next_char(snapshot.text, offset)
			}
			if offset != endpoint {
				return false
			}
		}
		previous_end = end
	}
	return true
}
