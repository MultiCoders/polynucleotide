package main

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:testing"

test_editor :: proc(t: ^testing.T, app: ^App, base: string) {
	directory := cat(base, "/notes")
	if os.make_directory(directory, {.Read_User, .Write_User, .Execute_User}) != nil {
		testing.fail_now(t, "could not create note directory")
	}
	init_app(app, directory)
	app.state_home = cat(base, "/state")
	app.width, app.height = 100, 20
}

write_note :: proc(t: ^testing.T, path, text: string) {
	if os.write_entire_file(path, text) != nil {
		testing.fail_now(t, "cannot write test note")
	}
}

@(test)
review_two_writers :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	path := cat(app.root, "/note.md")
	write_note(t, path, "one\n\ntwo")
	testing.expect(t, open_note(&app, path))
	buffer := app.buffer
	keys(&app, "i", "X", "esc")
	write_note(t, path, "one\n\nTWO")
	testing.expect(t, !save(&app, buffer, true))
	testing.expect_value(t, app.panel, Panel.Review)
	testing.expect_value(t, buffer.disk.text, "one\n\ntwo")
	review_key(&app, "down")
	testing.expect_value(t, app.review.top, 1)
	review_key(&app, "right")
	testing.expect_value(t, app.review.offset, 8)
	review_key(&app, "m")
	testing.expect_value(t, app.panel, Panel.Preview)
	testing.expect_value(t, app.review.preview, "Xone\n\nTWO")
	testing.expect(t, !save(&app, buffer, false))
	review_key(&app, "enter")
	testing.expect_value(t, buffer.disk.text, "one\n\nTWO")
	testing.expect_value(t, buffer.snapshot.text, "Xone\n\nTWO")
	testing.expect(t, buffer.paused && !save(&app, buffer, false))
	testing.expect(t, save(&app, buffer, true))
	testing.expect(t, save(&app, buffer, true))
	check_files(&app)
	testing.expect(t, !buffer.conflict && !buffer.paused)
	testing.expect_value(t, read_disk(path).text, "Xone\n\nTWO")

	// A replacement while reviewing invalidates the first decision.
	write_note(t, path, "first external")
	check_files(&app)
	testing.expect(t, buffer.conflict && !dirty(buffer))
	begin_review(&app)
	testing.expect_value(t, save_disk(path, read_disk(path), "second external"), "")
	review_key(&app, "d")
	testing.expect_value(t, app.panel, Panel.Review)
	testing.expect_value(t, app.review.incoming.text, "second external")
	testing.expect_value(t, buffer.snapshot.text, "Xone\n\nTWO")
	review_key(&app, "d")
	testing.expect_value(t, buffer.disk.text, "second external")
	testing.expect(t, !dirty(buffer) && !buffer.recovery_failed)
	keys(&app, "u")
	testing.expect_value(t, buffer.snapshot.text, "Xone\n\nTWO")
	keys(&app, "U")
	testing.expect_value(t, buffer.snapshot.text, "second external")
	reopened: App
	init_app(&reopened, app.root)
	defer destroy_app(&reopened)
	reopened.state_home = app.state_home
	testing.expect(t, open_note(&reopened, path))
	// Undo does not reach into the previous session.
	keys(&reopened, "u")
	testing.expect_value(t, reopened.buffer.snapshot.text, "second external")
	testing.expect(t, !reopened.buffer.recovering)
}

@(test)
resolve_individual_conflicts :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	path := cat(app.root, "/note.md")
	write_note(t, path, "a\n1\nb\n2\nc\n3\nd")
	testing.expect(t, open_note(&app, path))
	local := "A\n1\nB\n2\nC\n3\nD"
	replace_doc(&app, local)
	write_note(t, path, "α\n1\nβ\n2\nγ\n3\nδ")
	begin_review(&app)
	for key in ([]string{"m", "m", "d", "b", "e", "ctrl-c", "e", "i", "!", "ctrl-s"}) {
		dispatch(&app, key, false)
	}
	testing.expect_value(t, app.panel, Panel.Preview)
	testing.expect_value(t, app.review.preview, "A\n1\nβ\n2\nC\nγ\n3\n!D")
	testing.expect_value(t, app.buffer.snapshot.text, local)
	write_note(t, path, "changed again")
	review_key(&app, "enter")
	testing.expect_value(t, app.panel, Panel.Review)
	testing.expect_value(t, app.registers['m'], "A\n1\nβ\n2\nC\nγ\n3\n!D")
	testing.expect_value(t, app.buffer.snapshot.text, local)
	review_key(&app, "k")
	testing.expect(t, !save(&app, app.buffer, false))
	testing.expect(t, save(&app, app.buffer, true))
	testing.expect_value(t, read_disk(path).text, local)
}

@(test)
review_rename_and_redirect :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	path := cat(app.root, "/note.md")
	alias := cat(app.root, "/alias.md")
	other := cat(app.root, "/other.md")
	write_note(t, path, "original")
	write_note(t, other, "other")
	testing.expect(t, linux.symlink("note.md", strings.clone_to_cstring(alias)) == nil)
	testing.expect(t, open_note(&app, alias))
	replace_doc(&app, "local")
	testing.expect(t, os.remove(alias) == nil)
	testing.expect(t, linux.symlink("other.md", strings.clone_to_cstring(alias)) == nil)
	testing.expect(t, !save(&app, app.buffer, true))
	review_key(&app, "k")
	testing.expect_value(t, app.panel, Panel.Review)
	review_key(&app, "o")
	review_key(&app, "k")
	testing.expect(t, save(&app, app.buffer, true))
	testing.expect_value(t, read_disk(path).text, "local")
	testing.expect_value(t, read_disk(alias).text, "other")
	moved := cat(app.root, "/moved.md")
	testing.expect(t, os.rename(path, moved) == nil)
	check_files(&app)
	testing.expect(t, !save(&app, app.buffer, true))
	review_key(&app, "d")
	testing.expect_value(t, app.panel, Panel.Review)
	review_key(&app, "r")
	testing.expect(t, !read_disk(path).exists && !save(&app, app.buffer, false))
	testing.expect(t, save(&app, app.buffer, true))
	testing.expect_value(t, read_disk(path).text, "local")
	testing.expect_value(t, read_disk(moved).text, "local")
}

@(test)
accept_only_manual_text :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	path := cat(app.root, "/note.md")
	write_note(t, path, "one\n")
	testing.expect(t, open_note(&app, path))
	keys(&app, "i", "L", "esc")
	write_note(t, path, "Done\n")
	begin_review(&app)
	dispatch(&app, "m", false)
	testing.expect_value(t, app.panel, Panel.Resolve)
	dispatch(&app, "ctrl-s", false)
	testing.expect_value(t, app.panel, Panel.Resolve)
	testing.expect_value(t, app.review.parts[0], Part{"Lone\n", "Done\n", true})
	// Clearing the text on purpose is still a valid manual resolution.
	for key in ([]string{"e", "%", "d", "ctrl-s"}) {
		dispatch(&app, key, false)
	}
	testing.expect_value(t, app.panel, Panel.Preview)
	testing.expect_value(t, app.review.preview, "")
	dispatch(&app, "enter", false)
	testing.expect_value(t, app.buffer.snapshot.text, "")
	testing.expect_value(t, read_disk(path).text, "Done\n")
}
