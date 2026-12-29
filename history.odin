package main

import "core:crypto/hash"
import "core:encoding/cbor"
import "core:encoding/hex"
import "core:os"
import "core:path/filepath"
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
HISTORY_BUSY :: "state directory busy"

// Inspect the nearest existing ancestor before creating a state directory.
// Resolving it catches XDG_STATE_HOME redirected into the notes by a symlink.
state_outside_notes :: proc(directory, root: string) -> bool {
	if root == "" {
		return true
	}
	ancestor := directory
	for ancestor != "" {
		resolved, err := filepath.abs(ancestor)
		if err == nil {
			return root != "/" && resolved != root && !strings.has_prefix(resolved, cat(root, "/"))
		}
		if err != .Not_Exist || ancestor == "/" {
			return false
		}
		ancestor = os.dir(ancestor)
	}
	return false
}

history_path :: proc(path, state_home: string, create: bool, root := "") -> string {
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
		if !state_outside_notes(directory, root) {
			return ""
		}
		err := os.make_directory_all(directory, {.Read_User, .Write_User, .Execute_User})
		if err != nil && err != .Exist {
			return ""
		}
	}
	// A symlink or an existing public directory must not redirect or expose notes.
	info: linux.Stat
	if linux.lstat(strings.clone_to_cstring(directory), &info) != nil ||
	   info.uid != linux.geteuid() ||
	   info.mode != linux.S_IFDIR + PRIVATE_FILE + {.IXUSR} ||
	   !state_outside_notes(directory, root) {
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

// The checksum is the last revision this buffer has seen. If a second
// editor saved a new journal, only replace it when its edits are on disk.
may_replace_history :: proc(path, destination: string, expected: [CHECKSUM_BYTES]byte) -> bool {
	fd, err := linux.open(strings.clone_to_cstring(destination), {.NOFOLLOW, .CLOEXEC, .NONBLOCK})
	if err != nil {
		return err == .ENOENT
	}
	defer linux.close(fd)
	revision: [CHECKSUM_BYTES]byte
	count, failure := linux.read(fd, revision[:])
	if failure != nil || count != len(revision) {
		return false
	}
	if revision == expected {
		return true
	}
	other, found := decode_history(path, destination, nil)
	return found && other.base_exists && other.base == other.current.text
}

// Undo lasts for one session. The journal carries only the steps since the
// last save, so a crash loses none of the unsaved work.
since_save :: proc(history: History) -> History {
	kept := history
	if history.current.text == history.base {
		kept.past, kept.future = nil, nil
		return kept
	}
	// The nearest saved snapshot is last in either stack.
	#reverse for snapshot, index in history.past {
		if snapshot.text == history.base {
			kept.past = history.past[index:]
			return kept
		}
	}
	// The user undid past the save, so only redo leads back to it.
	#reverse for snapshot, index in history.future {
		if snapshot.text == history.base {
			kept.past = nil
			kept.future = history.future[index:]
			return kept
		}
	}
	return kept
}

// Copies everything it needs, so the result stays valid while editing goes on.
// The checksum in front is left for write_history.
encode_history :: proc(path: string, history: History) -> ([]byte, string) {
	record, size := bounded_record(path, history)
	if size > HISTORY_LIMIT {
		return nil, "note exceeds recovery limit"
	}
	builder, err := strings.builder_make(CHECKSUM_BYTES, size)
	if err != nil || cbor.marshal_into_builder(&builder, record) != nil {
		return nil, "cannot encode history"
	}
	return builder.buf[:], ""
}

// Touches no editor state, so it can run on another thread.
write_history :: proc(
	path, destination: string,
	data: []byte,
	checksum: ^[CHECKSUM_BYTES]byte,
) -> string {
	hash.hash_bytes_to_buffer(.SHA256, data[CHECKSUM_BYTES:], data[:CHECKSUM_BYTES])
	if checksum == nil {
		return replace_file(destination, data)
	}
	directory := strings.clone_to_cstring(os.dir(destination))
	dir, open_error := linux.open(directory, {.DIRECTORY, .CLOEXEC, .NOFOLLOW})
	if open_error != nil {
		return "cannot open state directory"
	}
	defer linux.close(dir)
	if linux.flock(dir, {.EX, .NB}) != nil {
		return HISTORY_BUSY
	}
	if !may_replace_history(path, destination, checksum^) {
		return "previous recovery data changed or unreadable, kept intact"
	}
	if failure := replace_file(destination, data); failure != "" {
		return failure
	}
	copy(checksum[:], data[:CHECKSUM_BYTES])
	return ""
}

store_history :: proc(
	path: string,
	history: History,
	checksum: ^[CHECKSUM_BYTES]byte = nil,
	state_home := "",
	root := "",
) -> string {
	destination := history_path(path, state_home, true, root)
	if destination == "" {
		return "cannot use private state directory"
	}
	data, failure := encode_history(path, history)
	if failure != "" {
		return failure
	}
	return write_history(path, destination, data, checksum)
}

// Decoded snapshots are owned by the caller's arena. Only replay them after
// comparing the stored base and existence flag against the freshly read disk.
load_history :: proc(
	path: string,
	checksum: ^[CHECKSUM_BYTES]byte = nil,
	state_home := "",
	root := "",
) -> (
	History,
	bool,
) {
	source := history_path(path, state_home, false, root)
	return decode_history(path, source, checksum)
}

decode_history :: proc(path, source: string, checksum: ^[CHECKSUM_BYTES]byte) -> (History, bool) {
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
	if checksum != nil {
		copy(checksum[:], data[:CHECKSUM_BYTES])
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
