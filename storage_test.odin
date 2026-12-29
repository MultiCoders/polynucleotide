package main

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:testing"

storage_test_directory :: proc(t: ^testing.T) -> string {
	path, err := os.make_directory_temp("", "polynucleotide-*", context.allocator)
	if err != nil {
		testing.fail_now(t, "cannot create temporary directory")
	}
	return path
}

@(test)
save_relative_alias :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	root := storage_test_directory(t)
	defer os.remove_all(root)
	note := cat(root, "/note.md")
	alias := cat(root, "/alias.md")
	source := "first  \r\nα  \r\nlast"
	testing.expect(t, os.write_entire_file(note, source) == nil)
	mode := linux.Mode{.IRUSR, .IWUSR, .IRGRP, .IXUSR}
	testing.expect(t, linux.chmod(strings.clone_to_cstring(note), mode) == nil)
	testing.expect(t, linux.symlink("note.md", strings.clone_to_cstring(alias)) == nil)
	original := read_disk(alias)
	testing.expect_value(t, original.path, note)
	testing.expect_value(t, original.text, source)
	before, after: linux.Stat
	testing.expect(t, linux.stat(strings.clone_to_cstring(note), &before) == nil)
	testing.expect_value(t, save_disk(alias, original, cat(source, "!")), "")
	testing.expect(t, linux.stat(strings.clone_to_cstring(note), &after) == nil)
	testing.expect(t, before.ino != after.ino)
	testing.expect(
		t,
		before.mode == after.mode && before.uid == after.uid && before.gid == after.gid,
	)
	testing.expect_value(t, read_disk(note).text, cat(source, "!"))
	testing.expect_value(t, read_disk(alias).path, note)
	testing.expect_value(t, save_disk(note, read_disk(note), "updated\n"), "")
	testing.expect_value(t, read_disk(alias).text, "updated\n")
	testing.expect(t, os.remove(alias) == nil)
	testing.expect_value(t, read_disk(note).text, "updated\n")
}

@(test)
save_refuses_stale_versions :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	root := storage_test_directory(t)
	defer os.remove_all(root)
	note := cat(root, "/note.md")
	missing := read_disk(note)
	testing.expect(t, !missing.exists && missing.err == "")
	testing.expect_value(t, save_disk(note, missing, ""), "")
	empty := read_disk(note)
	testing.expect(t, empty.exists)
	testing.expect(t, save_disk(note, missing, "overwrite") != "")
	testing.expect(t, os.write_entire_file(note, "other") == nil)
	testing.expect(t, save_disk(note, empty, "mine") != "")
	testing.expect_value(t, read_disk(note).text, "other")
	disk := read_disk(note)
	testing.expect(t, os.remove(note) == nil)
	testing.expect(t, save_disk(note, disk, "resurrect") != "")
	files, err := os.read_all_directory_by_path(root, context.allocator)
	testing.expect(t, err == nil && len(files) == 0)
}

@(test)
save_refuses_redirected_alias :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	root := storage_test_directory(t)
	defer os.remove_all(root)
	left, right, alias := cat(root, "/left"), cat(root, "/right"), cat(root, "/alias")
	testing.expect(t, os.write_entire_file(left, "same") == nil)
	testing.expect(t, os.write_entire_file(right, "same") == nil)
	link := strings.clone_to_cstring(alias)
	testing.expect(t, linux.symlink("left", link) == nil)
	disk := read_disk(alias)
	testing.expect(t, os.remove(alias) == nil)
	testing.expect(t, linux.symlink("right", link) == nil)
	testing.expect(t, save_disk(alias, disk, "mine") != "")
	testing.expect_value(t, read_disk(left).text, "same")
	testing.expect_value(t, read_disk(right).text, "same")
	testing.expect(t, os.remove(right) == nil)
	testing.expect(t, read_disk(alias).err != "")
	testing.expect(t, save_disk(alias, read_disk(alias), "mine") != "")
	info: linux.Stat
	testing.expect(t, linux.lstat(link, &info) == nil && linux.S_ISLNK(info.mode))
	testing.expect(t, os.remove(alias) == nil)
	testing.expect(t, linux.symlink("alias", link) == nil)
	testing.expect(t, read_disk(alias).err != "")
	testing.expect(t, read_disk(root).err != "")
	testing.expect(t, os.write_entire_file(left, "\xff") == nil)
	testing.expect(t, read_disk(left).err != "")
}
