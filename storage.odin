package main

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "core:unicode/utf8"

Disk :: struct {
	path, text: string,
	exists:     bool,
	err:        string,
}

// Paths and bytes belong to the caller's arena. A missing leaf can be
// created explicitly. A dangling symlink or inaccessible parent cannot.
read_disk :: proc(alias: string) -> Disk {
	if alias == "" || strings.contains(alias, "\x00") {
		return {err = "invalid path"}
	}
	path, err := filepath.abs(alias)
	if err != nil {
		info: linux.Stat
		if linux.lstat(strings.clone_to_cstring(alias), &info) != .ENOENT {
			return {err = "cannot resolve file or symbolic link"}
		}
		parent, parent_error := filepath.abs(os.dir(alias))
		if parent_error != nil || os.base(alias) == "" {
			return {err = "directory unavailable"}
		}
		return {path = cat(strings.trim_right(parent, "/"), "/", os.base(alias))}
	}
	data, failure := read_regular(path)
	if failure != "" {
		return {path = path, err = failure}
	}
	text := string(data)
	if !note_text(text) {
		return {path = path, err = "expected UTF-8 text without NUL bytes"}
	}
	return {path = path, text = text, exists = true}
}

note_text :: proc(text: string) -> bool {
	return utf8.valid_string(text) && !strings.contains(text, "\x00")
}

// Don't block on a FIFO or accept a short or mixed read during an in-place write.
read_regular :: proc(path: string, limit := max(int)) -> ([]byte, string) {
	name := strings.clone_to_cstring(path)
	fd, err := linux.open(name, {.CLOEXEC, .NONBLOCK, .NOFOLLOW, .NOCTTY})
	if err != nil {
		return nil, fmt.aprintf("open failed (%v)", err)
	}
	defer linux.close(fd)
	before, after: linux.Stat
	if linux.fstat(fd, &before) != nil || !linux.S_ISREG(before.mode) {
		return nil, "expected a regular file"
	}
	if before.size > uint(limit) {
		return nil, "file too large"
	}
	data, alloc_error := make([]byte, int(before.size))
	if alloc_error != nil {
		return nil, "not enough memory"
	}
	for offset := 0; offset < len(data); {
		count, read_error := linux.read(fd, data[offset:])
		if read_error == .EINTR {
			continue
		}
		if read_error != nil || count == 0 {
			return nil, "incomplete read"
		}
		offset += count
	}
	if linux.lstat(name, &after) != nil || !unchanged_file(before, after) {
		return nil, "file changed while reading"
	}
	return data, ""
}

unchanged_file :: proc(before, after: linux.Stat) -> bool {
	return(
		before.dev == after.dev &&
		before.ino == after.ino &&
		before.size == after.size &&
		before.ctime == after.ctime \
	)
}

save_disk :: proc(alias: string, expected: Disk, text: string) -> string {
	if alias == "" || expected.err != "" || expected.path == "" || !note_text(text) {
		return "invalid destination or text"
	}
	return replace_file(expected.path, transmute([]byte)text, alias, expected)
}

PRIVATE_FILE :: linux.Mode{.IRUSR, .IWUSR}

// Only the private history writer omits alias and expected. Notes and history
// both need a durable temporary file in the same directory as the destination.
replace_file :: proc(path: string, data: []byte, alias := "", expected := Disk{}) -> string {
	parent := strings.clone_to_cstring(os.dir(path))
	dir, err := linux.open(parent, {.DIRECTORY, .CLOEXEC, .NOFOLLOW})
	if err != nil {
		return fmt.aprintf("cannot open directory (%v)", err)
	}
	defer linux.close(dir)
	target := strings.clone_to_cstring(os.base(path))
	original: linux.Stat
	if alias != "" && expected.exists {
		if linux.fstatat(dir, target, &original, {.SYMLINK_NOFOLLOW}) != nil ||
		   !linux.S_ISREG(original.mode) ||
		   linux.faccessat(dir, target, linux.W_OK) != nil {
			return "file missing or not writable"
		}
	}

	random: [12]byte
	if count, failure := linux.getrandom(random[:], {}); failure != nil || count != len(random) {
		return "could not generate temporary filename"
	}
	temp := strings.clone_to_cstring(cat(".polynucleotide-", string(hex.encode(random[:]))))
	fd, create_error := linux.openat(dir, temp, {.WRONLY, .CREAT, .EXCL, .CLOEXEC}, PRIVATE_FILE)
	if create_error != nil {
		return fmt.aprintf("cannot create temporary file (%v)", create_error)
	}
	renamed := false
	defer if !renamed {
		linux.unlinkat(dir, temp, {})
	}
	failure := write_temp(fd, data, original)
	close_error := linux.close(fd)
	if failure != "" {
		return failure
	}
	if close_error != nil {
		return "cannot close temporary file"
	}

	flags: linux.Rename_Flags
	if alias != "" {
		// Serialize our own writers. Other editors may ignore flock, so also
		// re-resolve the alias and compare actual bytes right before rename.
		if linux.flock(dir, {.EX, .NB}) != nil {
			return "another save in progress"
		}
		if !same_version(expected, read_disk(alias)) {
			return "disk changed, review before saving"
		}
		if expected.exists {
			current: linux.Stat
			if linux.fstatat(dir, target, &current, {.SYMLINK_NOFOLLOW}) != nil ||
			   !unchanged_file(original, current) {
				return "file changed during save"
			}
		} else {
			flags = {.NOREPLACE}
		}
	}
	if rename_error := linux.renameat2(dir, temp, dir, target, flags); rename_error != nil {
		return fmt.aprintf("cannot replace file (%v)", rename_error)
	}
	renamed = true
	if linux.fsync(dir) != nil {
		return "file replaced but directory sync failed"
	}
	return ""
}

write_temp :: proc(fd: linux.Fd, data: []byte, original: linux.Stat) -> string {
	for offset := 0; offset < len(data); {
		count, err := linux.write(fd, data[offset:])
		if err == .EINTR {
			continue
		}
		if err != nil || count == 0 {
			return fmt.aprintf("write failed (%v)", err)
		}
		offset += count
	}
	mode := PRIVATE_FILE
	if linux.S_ISREG(original.mode) {
		if linux.fchown(fd, original.uid, original.gid) != nil {
			return "cannot preserve ownership"
		}
		mode = original.mode - linux.S_IFMT
	}
	if linux.fchmod(fd, mode) != nil {
		return "cannot preserve permissions"
	}
	if linux.fsync(fd) != nil {
		return "cannot sync temporary file"
	}
	return ""
}
