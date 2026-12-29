package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sys/linux"

Note :: struct {
	alias, path: string,
	broken:      bool,
}
Choice :: struct {
	label, path, heading: string,
	position:             int,
	buffer:               ^Buffer,
}

inside_root :: proc(app: ^App, path: string) -> bool {
	return app.root == "/" || path == app.root || strings.has_prefix(path, cat(app.root, "/"))
}

watch_directory :: proc(app: ^App, directory: string) {
	if app.watch < 0 || directory == "" {
		return
	}
	linux.inotify_add_watch(
		app.watch,
		strings.clone_to_cstring(directory),
		{
			.MODIFY,
			.CLOSE_WRITE,
			.MOVED_FROM,
			.MOVED_TO,
			.CREATE,
			.DELETE,
			.DELETE_SELF,
			.MOVE_SELF,
			.ATTRIB,
		},
	)
}

scan_notes :: proc(app: ^App, directory: string, notes: ^[dynamic]Note) {
	watch_directory(app, directory)
	entries, err := os.read_all_directory_by_path(directory, context.allocator)
	if err != nil {
		return
	}
	for entry in entries {
		if strings.has_prefix(entry.name, ".") {
			continue
		}
		alias := cat(strings.trim_right(directory, "/"), "/", entry.name)
		if entry.type == .Directory {
			scan_notes(app, alias, notes)
		} else if strings.has_suffix(strings.to_lower(alias), ".md") {
			path, resolve_error := filepath.abs(alias)
			append(notes, Note{alias, path, resolve_error != nil})
		}
	}
}

// Rebuild lazily after directory events. Never descend through directory links.
catalog :: proc(app: ^App) -> []Note {
	if app.stale {
		virtual.arena_free_all(&app.index_mem)
		context.allocator = virtual.arena_allocator(&app.index_mem)
		notes := [dynamic]Note{}
		scan_notes(app, app.root, &notes)
		slice.sort_by(notes[:], proc(left, right: Note) -> bool {return left.alias < right.alias})
		app.notes = notes[:]
		app.stale = false
	}
	return app.notes
}

relative_name :: proc(app: ^App, path: string) -> string {
	if !inside_root(app, path) {
		return path
	}
	return strings.trim_left(path[len(app.root):], "/")
}

find_buffer :: proc(app: ^App, path: string) -> ^Buffer {
	for buffer in app.buffers {
		if buffer.disk.path == path {
			return buffer
		}
	}
	return nil
}

confirm :: proc(app: ^App, action, destination, heading: string) {
	put(&app.confirm, action)
	put(&app.destination, destination)
	put(&app.heading, heading)
	app.confirm_top = 0
	app.panel = .Confirm
}

remember :: proc(app: ^App) {
	if app.buffer == nil {
		return
	}
	append(&app.back, Jump{app.buffer, app.buffer.snapshot.sels[0].cursor})
	clear(&app.forward)
}

jump :: proc(app: ^App, forward: bool) {
	from, to := &app.back, &app.forward
	if forward {
		from, to = to, from
	}
	if len(from^) == 0 {
		return
	}
	append(to, Jump{app.buffer, app.buffer.snapshot.sels[0].cursor})
	target := pop(from)
	app.buffer = target.buffer
	point(app.buffer, target.position)
}

goto_heading :: proc(app: ^App, heading: string) {
	source := app.buffer.snapshot.text
	for mark in markdown(source) {
		if mark.kind != .Heading {
			continue
		}
		title := strings.trim_space(source[mark.content_start:mark.content_end])
		slug, _ := strings.replace_all(strings.to_lower(title), " ", "-")
		if title == heading || slug == strings.to_lower(heading) {
			point(app.buffer, mark.start)
			return
		}
	}
	say(app, cat("Heading not found: ", heading))
}

open_note :: proc(
	app: ^App,
	alias: string,
	heading := "",
	position := -1,
	approved := "",
) -> bool {
	resolved, err := filepath.abs(alias)
	if err != nil {
		parent, parent_error := filepath.abs(os.dir(alias))
		if parent_error != nil {
			say(app, "Directory unavailable")
			return false
		}
		resolved = cat(strings.trim_right(parent, "/"), "/", os.base(alias))
	}
	if !inside_root(app, resolved) && approved != resolved {
		confirm(app, "Open outside root", alias, heading)
		put(&app.approved_path, resolved)
		return false
	}
	buffer := find_buffer(app, resolved)
	if buffer == nil {
		disk := read_disk(alias)
		if disk.err != "" || disk.path != resolved {
			say(app, cat("Cannot open ", alias, " ", disk.err))
			return false
		}
		buffer = new(Buffer, heap())
		init_buf(buffer, disk.text)
		buffer.alias = keep(alias)
		set_disk(buffer, disk)
		append(&app.buffers, buffer)
		watch_directory(app, os.dir(disk.path))
		watch_directory(app, os.dir(alias))
		restore_history(app, buffer)
	}
	remember(app)
	app.buffer = buffer
	app.mode = .Normal
	app.panel = .Edit
	if position >= 0 {
		point(buffer, position)
	}
	if heading != "" {
		goto_heading(app, heading)
	}
	if buffer.recovering {
		begin_review(app)
	}
	return true
}

link_candidates :: proc(app: ^App, from: string, link: Link) -> []Choice {
	path, heading := link.target, ""
	if split := strings.index_byte(path, '#'); split >= 0 {
		heading = path[split + 1:]
		path = path[:split]
	}
	path, _ = strings.replace_all(path, "%20", " ")
	if path == "" {
		return slice.clone([]Choice{{path = from, heading = heading, position = 0}})
	}
	if link.wiki && !strings.has_suffix(path, ".md") {
		path = cat(path, ".md")
	}
	directory := os.dir(from)
	if link.wiki && strings.contains(path, "/") {
		directory = app.root
	}
	direct := path
	if !os.is_absolute_path(path) {
		direct, _ = filepath.join([]string{directory, path})
	}
	if _, err := os.lstat(direct, context.allocator); err == nil || !link.wiki {
		return slice.clone([]Choice{{path = direct, heading = heading, position = -1}})
	}
	candidates := [dynamic]Choice{}
	seen := make(map[string]bool)
	for note in catalog(app) {
		if note.broken || os.base(note.alias) != path || seen[note.path] {
			continue
		}
		seen[note.path] = true
		append(&candidates, Choice{relative_name(app, note.alias), note.alias, heading, -1, nil})
	}
	return candidates[:]
}

show_choices :: proc(app: ^App, choices: []Choice, title: string) {
	if len(choices) == 0 {
		say(app, cat(title, ": no matches"))
		return
	}
	// Own the strings so an index refresh cannot invalidate an open picker.
	virtual.arena_free_all(&app.picker_mem)
	context.allocator = virtual.arena_allocator(&app.picker_mem)
	app.choices = slice.clone(choices)
	for &choice in app.choices {
		choice.label = strings.clone(choice.label)
		choice.path = strings.clone(choice.path)
		choice.heading = strings.clone(choice.heading)
	}
	app.panel = .Picker
	app.choice = 0
	put(&app.prompt, title)
	put(&app.query, "")
	app.query_cursor = 0
}

follow :: proc(app: ^App) {
	if source_language(app.buffer) != .Unknown {
		say(app, "Link navigation requires Markdown")
		return
	}
	snapshot := app.buffer.snapshot
	cursor := snapshot.sels[0].cursor
	for link in parse_links(snapshot.text) {
		if cursor < link.start || cursor >= link.end {
			continue
		}
		if strings.has_prefix(link.target, "https://") ||
		   strings.has_prefix(link.target, "http://") {
			confirm(app, "Open URL", link.target, "")
			return
		}
		options := link_candidates(app, app.buffer.disk.path, link)
		if len(options) == 1 {
			open_note(app, options[0].path, options[0].heading, options[0].position)
		} else {
			show_choices(app, options, "Choose note")
		}
		return
	}
	say(app, "No link under cursor")
}

note_source :: proc(app: ^App, note: Note) -> string {
	if note.broken || !inside_root(app, note.path) {
		return ""
	}
	if buffer := find_buffer(app, note.path); buffer != nil {
		return buffer.snapshot.text
	}
	// A cached entry may have become an external link since the last scan.
	if path, err := filepath.abs(note.path); err != nil || path != note.path {
		return ""
	}
	return read_disk(note.path).text
}

picker :: proc(app: ^App, key: string, pattern := "", category := "") {
	choices := [dynamic]Choice{}
	title := category == "" ? "Files" : cat(category, "/")
	category_path := cat(strings.trim_right(app.root, "/"), "/", category, "/")
	if key == "categories" {
		title = "Browse categories"
		entries, err := os.read_all_directory_by_path(app.root, context.allocator)
		if err != nil {
			say(app, "Cannot list categories")
			return
		}
		for entry in entries {
			if entry.type == .Directory && !strings.has_prefix(entry.name, ".") {
				append(&choices, Choice{label = entry.name})
			}
		}
		slice.sort_by(
			choices[:],
			proc(left, right: Choice) -> bool {return left.label < right.label},
		)
	} else if key == "b" {
		title = "Buffers"
		for buffer in app.buffers {
			label := cat(dirty(buffer) ? "* " : "", relative_name(app, buffer.alias))
			append(&choices, Choice{label = label, buffer = buffer})
		}
	} else if key == "/" && pattern == "" {
		begin_prompt(app, "grep")
		return
	} else {
		seen := make(map[string]bool)
		for note in catalog(app) {
			label := relative_name(app, note.alias)
			if note.broken {
				label = cat("broken  ", label)
			} else if !inside_root(app, note.path) {
				label = cat("outside  ", label)
			}
			switch key {
			case "f":
				if category != "" && !strings.has_prefix(note.alias, category_path) {
					continue
				}
				append(&choices, Choice{label, note.alias, "", -1, nil})
			case "c":
				title = "Categories"
				if note.path == app.buffer.disk.path {
					append(&choices, Choice{label, note.alias, "", -1, nil})
				}
			case "l", "/":
				if seen[note.path] {
					continue
				}
				seen[note.path] = true
				source := note_source(app, note)
				if key == "l" {
					title = "Backlinks"
					for link in parse_links(source) {
						candidates := link_candidates(app, note.path, link)
						if len(candidates) != 1 {
							continue
						}
						target, _ := filepath.abs(candidates[0].path)
						if target == app.buffer.disk.path {
							append(&choices, Choice{label, note.alias, "", link.start, nil})
							break
						}
					}
				} else {
					title = "Search"
					hits, ok := matches(source, pattern)
					if !ok {
						say(app, "Invalid regular expression")
						return
					}
					for hit in hits {
						line := source[line_start(source, hit.anchor):line_end(source, hit.anchor)]
						append(
							&choices,
							Choice {
								fmt.aprintf("%s  %s", label, line),
								note.alias,
								"",
								hit.anchor,
								nil,
							},
						)
					}
				}
			}
		}
	}
	show_choices(app, choices[:], title)
}

filtered_choices :: proc(app: ^App) -> []Choice {
	if app.query == "" {
		return app.choices
	}
	query := strings.to_lower(app.query)
	result := [dynamic]Choice{}
	for choice in app.choices {
		if strings.contains(strings.to_lower(choice.label), query) {
			append(&result, choice)
		}
	}
	return result[:]
}

choose :: proc(app: ^App) {
	options := filtered_choices(app)
	if len(options) == 0 {
		return
	}
	choice := options[app.choice]
	app.panel = .Edit
	if app.prompt == "Browse categories" {
		// Opening the next picker releases the current choices.
		picker(app, "f", category = strings.clone(choice.label))
	} else if choice.buffer != nil {
		remember(app)
		app.buffer = choice.buffer
	} else {
		open_note(app, choice.path, choice.heading, choice.position)
	}
}

// Add a second name without replacing an existing entry or following a
// category directory symlink. Renaming and removal stay filesystem actions.
add_category :: proc(app: ^App, category: string) {
	disk := app.buffer.disk
	if category == "" ||
	   strings.has_prefix(category, ".") ||
	   strings.contains(category, "/") ||
	   !inside_root(app, disk.path) ||
	   !disk.exists {
		say(app, "Use :category NAME with a saved note inside the root")
		return
	}
	directory, _ := filepath.join([]string{app.root, category})
	fd, err := linux.open(strings.clone_to_cstring(directory), {.DIRECTORY, .CLOEXEC, .NOFOLLOW})
	if err != nil {
		say(app, "Choose an existing category directory")
		return
	}
	defer linux.close(fd)
	relative, failure := filepath.rel(directory, disk.path)
	if failure != .None ||
	   linux.symlinkat(
		   strings.clone_to_cstring(relative),
		   fd,
		   strings.clone_to_cstring(os.base(disk.path)),
	   ) !=
		   nil {
		say(app, "Cannot create category link · check name and permissions")
		return
	}
	app.stale = true
	say(app, "Category link created")
}
