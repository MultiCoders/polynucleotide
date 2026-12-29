package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"

init_app :: proc(app: ^App, root: string, settings := DEFAULT_SETTINGS) {
	app.settings = settings
	app.root = root
	app.stale = true
	app.watch = -1
	app.buffers = make([dynamic]^Buffer, heap())
	app.back = make([dynamic]Jump, heap())
	app.forward = make([dynamic]Jump, heap())
}

free_buffer :: proc(buffer: ^Buffer) {
	free_snap(buffer.snapshot)
	clear_stack(&buffer.past)
	clear_stack(&buffer.future)
	delete(buffer.past)
	delete(buffer.future)
	delete(buffer.alias, heap())
	delete(buffer.disk.path, heap())
	delete(buffer.disk.text, heap())
}

destroy_app :: proc(app: ^App) {
	if app.watch >= 0 {
		linux.close(app.watch)
	}
	for buffer in app.buffers {
		free_buffer(buffer)
		free(buffer, heap())
	}
	if app.panel == .Manual {
		free_buffer(&app.scratch)
	}
	delete(app.buffers)
	delete(app.back)
	delete(app.forward)
	delete(app.before_insert, heap())
	for value in app.registers {
		delete(value, heap())
	}
	owned := []string {
		app.query,
		app.prompt,
		app.prefix,
		app.message,
		app.search,
		app.last_action,
		app.last_insert,
		app.typing,
		app.confirm,
		app.destination,
		app.heading,
		app.approved_path,
	}
	for value in owned {
		delete(value, heap())
	}
	virtual.arena_destroy(&app.review_mem)
	virtual.arena_destroy(&app.picker_mem)
	virtual.arena_destroy(&app.index_mem)
}

run_editor :: proc(args: []string) -> string {
	startup: virtual.Arena
	defer virtual.arena_destroy(&startup)
	context.allocator = virtual.arena_allocator(&startup)
	file, root: string
	settings, warning := load_settings()
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--center":
			settings.writing_width = .Centered
		case "--full-width":
			settings.writing_width = .Full
		case "--root":
			i += 1
			if i >= len(args) {
				return "Expected a directory after --root"
			}
			root = args[i]
		case "-h", "--help":
			fmt.println(
				"polynucleotide [--center | --full-width] [--root DIRECTORY] [NOTE.md]   ·   :help for keys",
			)
			return ""
		case:
			if file != "" {
				return "Expected a single note path"
			}
			file = args[i]
		}
	}
	if root == "" && file != "" && os.is_directory(file) {
		root, file = file, ""
	}
	if root == "" {
		root = os.dir(file)
	}
	directory, err := filepath.abs(root)
	if err != nil || !os.is_directory(directory) {
		return "Cannot open notes root"
	}
	app: App
	init_app(&app, directory, settings)
	defer destroy_app(&app)
	if fd, failure := linux.inotify_init1({.CLOEXEC, .NONBLOCK}); failure == nil {
		app.watch = fd
	}
	term := os.get_env("TERM", context.allocator)
	app.osc =
		strings.contains(term, "kitty") ||
		strings.contains(term, "wezterm") ||
		os.get_env("VTE_VERSION", context.allocator) != "" ||
		os.get_env("TERM_PROGRAM", context.allocator) != ""
	if file == "" {
		file = cat(strings.trim_right(directory, "/"), "/index.md")
	}
	if !open_note(&app, file) && app.panel != .Confirm {
		return keep(app.message)
	}
	if warning != "" && app.panel == .Edit && app.message == "" {
		say(&app, cat("Ignored settings.toml · ", warning))
	}
	failure := terminal(&app)
	for buffer in app.buffers {
		persist(&app, buffer)
		if buffer.recovery_failed && dirty(buffer) {
			fmt.eprintln("Could not preserve unsaved edits for", buffer.alias)
		}
	}
	return failure
}

main :: proc() {
	if failure := run_editor(os.args[1:]); failure != "" {
		fmt.eprintln(failure)
		os.exit(1)
	}
}
