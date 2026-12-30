package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"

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
	free_snap(buffer.before)
	free_layout(&buffer.layout)
	clear_stack(&buffer.past)
	clear_stack(&buffer.future)
	delete(buffer.past)
	delete(buffer.future)
	delete(buffer.alias, heap())
	delete(buffer.disk.path, heap())
	delete(buffer.disk.text, heap())
}

destroy_app :: proc(app: ^App) {
	collect_journal(app, wait = true)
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

Settings :: struct {
	writing_width: Writing_Width,
	width_percent: int,
	raw:           bool,
	autosave:      time.Duration,
}

DEFAULT_SETTINGS :: Settings {
	writing_width = .Centered,
	width_percent = 40,
}

valid_autosave_ms :: proc(ms: int) -> bool {
	return ms >= 100 && ms <= 86_400_000
}

// The settings file accepts a small TOML subset. All supported values are
// single-line scalars and none of the allowed strings contain '#' or '='.
setting_integer :: proc(value: string) -> (int, bool) {
	if len(value) == 0 || len(value) > 8 || len(value) > 1 && value[0] == '0' {
		return 0, false
	}
	for digit in value {
		if digit < '0' || digit > '9' {
			return 0, false
		}
	}
	return strconv.parse_int(value, 10)
}

set_option :: proc(settings: ^Settings, key, value: string) -> string {
	switch key {
	case "center":
		switch value {
		case `"on"`, "'on'":
			settings.writing_width = .Centered
		case `"off"`, "'off'":
			settings.writing_width = .Full
		case `"insert"`, "'insert'":
			settings.writing_width = .Insert_Only
		case:
			return `use center = "on", "off" or "insert"`
		}
	case "width_percent":
		percent, ok := setting_integer(value)
		if !ok || percent < 1 || percent > 100 {
			return "width_percent must be 1…100"
		}
		settings.width_percent = percent
	case "raw":
		if value != "true" && value != "false" {
			return "raw must be true or false"
		}
		settings.raw = value == "true"
	case "autosave_ms":
		ms, ok := setting_integer(value)
		if !ok || (ms != 0 && !valid_autosave_ms(ms)) {
			return "autosave_ms must be 0 or 100…86400000"
		}
		settings.autosave = time.Duration(ms) * time.Millisecond
	case:
		return cat("unknown setting ", key)
	}
	return ""
}

// Reject the entire file on error so a partially valid configuration can
// never silently enable autosave.
parse_settings :: proc(text: string) -> (Settings, string) {
	settings := DEFAULT_SETTINGS
	seen := make(map[string]bool)
	for line, index in strings.split(text, "\n") {
		content, _, _ := strings.partition(line, "#")
		if strings.trim_space(content) == "" {
			continue
		}
		name, separator, literal := strings.partition(content, "=")
		key := strings.trim_space(name)
		message := ""
		if separator == "" || key == "" {
			message = "expected key = value"
		} else if seen[key] {
			message = cat("duplicate setting ", key)
		} else {
			message = set_option(&settings, key, strings.trim_space(literal))
		}
		if message != "" {
			return DEFAULT_SETTINGS, fmt.aprintf("line %d · %s", index + 1, message)
		}
		seen[key] = true
	}
	return settings, ""
}

load_settings :: proc() -> (Settings, string) {
	directory := os.get_env("XDG_CONFIG_HOME", context.allocator)
	if !os.is_absolute_path(directory) {
		home := os.get_env("HOME", context.allocator)
		if !os.is_absolute_path(home) {
			return DEFAULT_SETTINGS, ""
		}
		directory = cat(home, "/.config")
	}
	path, err := filepath.abs(cat(directory, "/polynucleotide/settings.toml"))
	if err == .Not_Exist {
		return DEFAULT_SETTINGS, ""
	}
	if err != nil {
		return DEFAULT_SETTINGS, "cannot resolve settings path"
	}
	data, failure := read_regular(path, 64 * 1024)
	if failure != "" {
		return DEFAULT_SETTINGS, failure
	}
	if !note_text(string(data)) {
		return DEFAULT_SETTINGS, "expected UTF-8 text"
	}
	return parse_settings(string(data))
}
