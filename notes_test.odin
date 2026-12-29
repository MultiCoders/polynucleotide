package main

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:testing"

make_category :: proc(t: ^testing.T, app: ^App, name: string) -> string {
	directory := cat(app.root, "/", name)
	testing.expect(
		t,
		os.make_directory(directory, {.Read_User, .Write_User, .Execute_User}) == nil,
	)
	return directory
}

@(test)
shared_categories :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	first, second := make_category(t, &app, "A"), make_category(t, &app, "B")
	original, alias := cat(first, "/Book.md"), cat(second, "/Book.md")
	write_note(t, original, "# Title\nText")
	testing.expect(t, open_note(&app, original))
	make_category(t, &app, "Empty")
	command(&app, "categories")
	testing.expect_value(t, len(app.choices), 3)
	testing.expect_value(t, app.choices[2].label, "Empty")
	dispatch(&app, "enter", false)
	testing.expect_value(t, len(filtered_choices(&app)), 1)
	dispatch(&app, "esc", false)
	command(&app, "category B")
	link, err := os.read_link(alias, context.allocator)
	testing.expect(t, err == nil)
	testing.expect_value(t, link, "../A/Book.md")
	keys(&app, "g", "e", "i", "!", "esc")
	testing.expect(t, open_note(&app, alias))
	testing.expect_value(t, len(app.buffers), 1)
	testing.expect_value(t, app.buffer.snapshot.text, "# Title\nText!")
	keys(&app, "u")
	testing.expect_value(t, app.buffer.snapshot.text, "# Title\nText")
	keys(&app, " ", "c")
	testing.expect_value(t, len(app.choices), 2)
	testing.expect_value(t, app.choices[0].label, "A/Book.md")
	testing.expect_value(t, app.choices[1].label, "B/Book.md")
	// Existing picker owns its entries across index refresh.
	testing.expect(t, os.remove(alias) == nil)
	check_files(&app)
	testing.expect_value(t, len(catalog(&app)), 1)
	testing.expect_value(t, app.choices[1].label, "B/Book.md")
	testing.expect_value(t, read_disk(original).text, "# Title\nText")
}

@(test)
follow_links_and_backlinks :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	first, second := make_category(t, &app, "A"), make_category(t, &app, "B")
	start := cat(app.root, "/Index.md")
	target := cat(first, "/Book.md")
	duplicate := cat(second, "/Book.md")
	write_note(t, start, "[[Book#Title|See]]\n[[B/Book]]")
	write_note(t, target, "Intro\n# Title\n[[Other]]")
	write_note(t, cat(first, "/Other.md"), "[[Book]]")
	testing.expect(t, open_note(&app, start))
	keys(&app, "enter")
	testing.expect_value(t, app.buffer.disk.path, target)
	testing.expect_value(t, app.buffer.snapshot.sels[0].cursor, 6)
	keys(&app, "ctrl-o")
	testing.expect_value(t, app.buffer.disk.path, start)
	keys(&app, "tab")
	testing.expect_value(t, app.buffer.disk.path, target)
	keys(&app, " ", "l")
	testing.expect_value(t, len(app.choices), 2)
	dispatch(&app, "esc", false)
	write_note(t, duplicate, "second book")
	check_files(&app)
	keys(&app, "ctrl-o", "enter")
	testing.expect_value(t, app.panel, Panel.Picker)
	testing.expect_value(t, len(app.choices), 2)
	dispatch(&app, "down", false)
	dispatch(&app, "enter", false)
	testing.expect_value(t, app.buffer.disk.path, duplicate)
	keys(&app, "ctrl-o", "down", "enter")
	testing.expect_value(t, app.buffer.disk.path, duplicate)
	testing.expect(t, open_note(&app, cat(first, "/Other.md")))
	keys(&app, "enter")
	testing.expect_value(t, app.buffer.disk.path, target)
	picker(&app, "/", "sec.nd")
	testing.expect_value(t, len(app.choices), 1)
	choose(&app)
	testing.expect_value(t, app.buffer.disk.path, duplicate)
	keys(&app, " ", "b")
	testing.expect_value(t, len(app.choices), 4)
	dispatch(&app, "I", false)
	dispatch(&app, "n", false)
	dispatch(&app, "enter", false)
	testing.expect_value(t, app.buffer.disk.path, start)
}

@(test)
guard_external_targets :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	path := cat(app.root, "/Index.md")
	outside := cat(base, "/secret.md")
	external := cat(app.root, "/Other.md")
	write_note(t, path, "[[Other]]\n[x](https://example.org/a)")
	write_note(t, outside, "private")
	testing.expect(t, linux.symlink("../secret.md", strings.clone_to_cstring(external)) == nil)
	testing.expect(t, linux.symlink(".", strings.clone_to_cstring(cat(app.root, "/loop"))) == nil)
	testing.expect(
		t,
		linux.symlink("bad.md", strings.clone_to_cstring(cat(app.root, "/bad.md"))) == nil,
	)
	testing.expect(t, open_note(&app, path))
	picker(&app, "f")
	testing.expect_value(t, len(app.choices), 3)
	testing.expect(t, strings.contains(app.choices[2].label, "broken"))
	dispatch(&app, "esc", false)
	picker(&app, "/", "private")
	testing.expect_value(t, app.panel, Panel.Edit)
	keys(&app, "enter")
	testing.expect_value(t, app.panel, Panel.Confirm)
	testing.expect_value(t, app.approved_path, outside)
	dispatch(&app, "n", false)
	testing.expect_value(t, len(app.buffers), 1)
	keys(&app, "down", "enter")
	testing.expect_value(t, app.confirm, "Open URL")
	testing.expect(t, strings.contains(screen(&app), "https://example.org/a"))
	dispatch(&app, "y", true)
	testing.expect_value(t, app.panel, Panel.Confirm)
	dispatch(&app, "n", false)
	keys(&app, "g", "g", "enter")
	dispatch(&app, "y", false)
	testing.expect_value(t, app.buffer.snapshot.text, "private")
}

@(test)
browse_exact_category :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	base := storage_test_directory(t)
	defer os.remove_all(base)
	app: App
	test_editor(t, &app, base)
	defer destroy_app(&app)
	first := cat(make_category(t, &app, "Art"), "/Artnote.md")
	write_note(t, first, "x")
	write_note(t, cat(make_category(t, &app, "FineArt"), "/FineArtnote.md"), "x")
	testing.expect(t, open_note(&app, first))
	command(&app, "categories")
	dispatch(&app, "enter", false)
	testing.expect_value(t, app.panel, Panel.Picker)
	testing.expect_value(t, len(filtered_choices(&app)), 1)
	testing.expect_value(t, app.choices[0].label, "Art/Artnote.md")
	// Typing narrows the category and cannot bring in other directories.
	dispatch(&app, "Fine", true)
	testing.expect_value(t, len(filtered_choices(&app)), 0)
}
