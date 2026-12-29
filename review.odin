package main

import "core:mem/virtual"
import "core:path/filepath"
import "core:strings"
import "core:time"

RECOVERY_ERROR :: "Recovery error: "

persist :: proc(app: ^App, buffer: ^Buffer) {
	if !buffer.journal {
		return
	}
	history := History {
		base        = buffer.disk.text,
		base_exists = buffer.disk.exists,
		paused      = buffer.paused,
		past        = buffer.past[:],
		current     = buffer.snapshot,
		future      = buffer.future[:],
	}
	failure := store_history(
		buffer.disk.path,
		history,
		&buffer.recovery_checksum,
		app.state_home,
		app.root,
	)
	already_failed := buffer.recovery_failed
	buffer.recovery_failed = failure != ""
	// Another editor holds the lock only briefly. Keep the edits pending and
	// back off. Other failures wait for the next edit.
	buffer.journal = failure == HISTORY_BUSY
	if buffer.journal {
		buffer.journal_failed = time.tick_now()
		buffer.journal_retry = clamp(
			2 * buffer.journal_retry,
			250 * time.Millisecond,
			2 * time.Second,
		)
	} else {
		buffer.journal_retry = 0
	}
	// The status line keeps showing a recovery error between retries.
	if failure != "" && !(buffer.journal && already_failed) {
		say(app, cat(RECOVERY_ERROR, failure))
	} else if failure == "" && strings.has_prefix(app.message, RECOVERY_ERROR) {
		say(app, "")
	}
}

restore_history :: proc(app: ^App, buffer: ^Buffer) {
	history, found := load_history(
		buffer.disk.path,
		&buffer.recovery_checksum,
		app.state_home,
		app.root,
	)
	if !found || len(history.current.sels) == 0 {
		return
	}
	// Stale undo from a clean shutdown must never replace a newer file.
	changed := history.base != buffer.disk.text || history.base_exists != buffer.disk.exists
	unsaved := history.current.text != history.base
	if changed && (!unsaved || history.current.text == buffer.disk.text) {
		return
	}
	free_snap(buffer.snapshot)
	buffer.snapshot = clone_snap(history.current)
	for snapshot in history.past {
		append(&buffer.past, clone_snap(snapshot))
	}
	for snapshot in history.future {
		append(&buffer.future, clone_snap(snapshot))
	}
	buffer.paused = history.paused
	if unsaved {
		buffer.disk.exists = history.base_exists
		put(&buffer.disk.text, history.base)
		buffer.recovering = true
		buffer.conflict = true
		buffer.paused = true
	}
}

same_version :: proc(left, right: Disk) -> bool {
	return(
		left.path == right.path &&
		left.exists == right.exists &&
		left.text == right.text &&
		left.err == right.err \
	)
}

// Inspect the symlink destination before reading it. Changing a category
// link must not silently authorize a new target outside the notes root.
incoming_disk :: proc(buffer: ^Buffer) -> Disk {
	path, err := filepath.abs(buffer.alias)
	if err == nil && path != buffer.disk.path {
		return Disk{path = path, exists = true}
	}
	return read_disk(buffer.alias)
}

check_files :: proc(app: ^App) -> (updated: bool) {
	app.stale = true
	for buffer in app.buffers {
		incoming := incoming_disk(buffer)
		if !same_version(buffer.disk, incoming) && !buffer.conflict {
			updated = true
			buffer.conflict = true
			buffer.paused = true
			if buffer == app.buffer && app.panel == .Edit && app.mode == .Normal {
				say(app, "Disk changed — :review")
			}
		}
	}
	return
}

save :: proc(app: ^App, buffer: ^Buffer, manual: bool) -> bool {
	if !manual && (buffer.paused || buffer.failed || !dirty(buffer)) {
		return false
	}
	if buffer.conflict || !same_version(buffer.disk, incoming_disk(buffer)) {
		buffer.conflict = true
		buffer.paused = true
		if manual {
			app.buffer = buffer
			begin_review(app)
		}
		return false
	}
	if !dirty(buffer) {
		if buffer.paused {
			buffer.paused = false
			buffer.journal = true
			persist(app, buffer)
		}
		say(app, "Saved")
		return true
	}
	if app.ready {
		draw_status(app, "Saving…")
	}
	failure := save_disk(buffer.alias, buffer.disk, buffer.snapshot.text)
	if failure != "" {
		buffer.failed = true
		say(app, cat("Save error: ", failure))
		return false
	}
	put(&buffer.disk.text, buffer.snapshot.text)
	buffer.disk.exists = true
	buffer.failed = false
	buffer.paused = false
	buffer.journal = true
	app.stale = true
	say(app, "Saved")
	persist(app, buffer)
	return true
}

idle :: proc(app: ^App) -> (updated: bool) {
	for buffer in app.buffers {
		elapsed := time.tick_since(buffer.edited)
		// Even continuous typing should leave a recent crash snapshot.
		if buffer.journal &&
		   time.tick_since(buffer.journal_failed) >= buffer.journal_retry &&
		   (elapsed >= 300 * time.Millisecond ||
				   time.tick_since(buffer.journal_started) >= 2 * time.Second) {
			persist(app, buffer)
			updated = true
		}
		if app.autosave > 0 &&
		   elapsed >= app.autosave &&
		   app.panel == .Edit &&
		   !buffer.conflict &&
		   !buffer.failed &&
		   !buffer.paused &&
		   dirty(buffer) &&
		   buffer.disk.exists {
			updated = true
			save(app, buffer, false)
		}
	}
	return
}

begin_review :: proc(app: ^App) {
	finish_insert(app)
	buffer := app.buffer
	buffer.paused = true
	buffer.conflict = true
	virtual.arena_free_all(&app.review_mem)
	context.allocator = virtual.arena_allocator(&app.review_mem)
	incoming := incoming_disk(buffer)
	app.review = {
		incoming = incoming,
	}
	app.panel = .Review
	app.review.lines = diff_lines(buffer.snapshot.text, incoming.text)
	for line, index in app.review.lines {
		if line.changed {
			app.review.top = max(0, index - 2)
			break
		}
	}
	say(app, "")
}

still_current :: proc(app: ^App) -> bool {
	if same_version(incoming_disk(app.buffer), app.review.incoming) {
		return true
	}
	preview := app.panel == .Preview
	if preview {
		put(&app.registers['m'], app.review.preview)
	}
	begin_review(app)
	if preview {
		say(app, "Disk changed again · draft in register m")
	} else {
		say(app, "Disk changed again — review refreshed")
	}
	return false
}

accept_review :: proc(app: ^App, action: string) {
	if !still_current(app) {
		return
	}
	buffer := app.buffer
	incoming := app.review.incoming
	if incoming.err != "" && action != "original" {
		say(app, incoming.err)
		return
	}
	if incoming.path != buffer.disk.path {
		if action == "open" {
			// Retain a path to the original when switching to the new target.
			alias := strings.clone(buffer.alias)
			put(&buffer.alias, buffer.disk.path)
			app.panel = .Edit
			open_note(app, alias)
		} else if action == "original" {
			put(&buffer.alias, buffer.disk.path)
			begin_review(app)
		}
		return
	}
	if !incoming.exists && action != "recreate" {
		return
	}
	if action == "disk" || action == "merge" {
		replacement := action == "merge" ? app.review.preview : incoming.text
		if buffer.snapshot.text != replacement {
			cursor := translated_cursor(app.review.lines, buffer.snapshot.sels[0].cursor)
			replace_doc(app, replacement)
			point(buffer, cursor)
		}
	}
	set_disk(buffer, incoming)
	buffer.paused = action != "disk"
	touch(buffer)
	app.panel = .Edit
	say(app, buffer.paused ? "Review accepted — :w to save" : "Loaded disk — u to undo")
	persist(app, buffer)
}

next_conflict :: proc(app: ^App) {
	review := &app.review
	review.top = 0
	review.offset = 0
	for review.index < len(review.parts) {
		part := review.parts[review.index]
		if part.conflict {
			app.panel = .Resolve
			review.lines = diff_lines(part.mine, part.disk)
			return
		}
		review.index += 1
	}
	output := strings.builder_make()
	for part in review.parts {
		strings.write_string(&output, part.mine)
	}
	review.preview = strings.to_string(output)
	review.lines = diff_lines(app.buffer.snapshot.text, review.preview)
	app.panel = .Preview
}

start_merge :: proc(app: ^App) {
	if !still_current(app) {
		return
	}
	context.allocator = virtual.arena_allocator(&app.review_mem)
	buffer := app.buffer
	app.review.parts = merge_text(buffer.disk.text, buffer.snapshot.text, app.review.incoming.text)
	app.review.index = 0
	next_conflict(app)
}

resolve :: proc(app: ^App, key: string) {
	context.allocator = virtual.arena_allocator(&app.review_mem)
	part := &app.review.parts[app.review.index]
	switch key {
	case "m":
	case "d":
		part.mine = part.disk
	case "b":
		separator :=
			strings.has_suffix(part.mine, "\n") || part.mine == "" || part.disk == "" ? "" : newline(app.buffer.snapshot.text)
		part.mine = cat(part.mine, separator, part.disk)
	case "e":
		init_buf(&app.scratch, part.mine)
		app.panel = .Manual
		return
	case:
		return
	}
	app.review.index += 1
	next_conflict(app)
}

manual_key :: proc(app: ^App, key: string, paste: bool) {
	if paste || (key != "ctrl-s" && key != "ctrl-c") {
		edit_key(app, key, paste)
		return
	}
	finish_insert(app)
	put(&app.prefix, "")
	app.count = 0
	if key == "ctrl-s" {
		context.allocator = virtual.arena_allocator(&app.review_mem)
		app.review.parts[app.review.index].mine = strings.clone(app.scratch.snapshot.text)
		app.review.index += 1
		next_conflict(app)
	} else {
		app.panel = .Resolve
	}
	free_buffer(&app.scratch)
	app.scratch = {}
}

review_key :: proc(app: ^App, key: string) {
	review := &app.review
	switch key {
	case "esc":
		app.panel = .Edit
		say(app, "Deferred — autosave paused, :review to resume")
		return
	case "up", "down", "pageup", "pagedown":
		distance := strings.has_prefix(key, "page") ? max(1, app.height / 2) : 1
		if key == "up" || key == "pageup" {
			distance = -distance
		}
		review.top = clamp(review.top + distance, 0, max(0, len(review.lines) - 1))
		return
	case "left":
		review.offset = max(0, review.offset - 8)
	case "right":
		review.offset += 8
	}
	if app.panel == .Resolve {
		resolve(app, key)
	} else if app.panel == .Preview {
		if key == "enter" {
			accept_review(app, "merge")
		}
	} else if review.incoming.path != app.buffer.disk.path {
		if key == "o" {
			accept_review(app, "original")
		}
		if key == "n" {
			accept_review(app, "open")
		}
	} else if review.incoming.err != "" {
		say(app, review.incoming.err)
	} else if !review.incoming.exists {
		if key == "r" {
			accept_review(app, "recreate")
		}
	} else {
		switch key {
		case "d":
			accept_review(app, "disk")
		case "k":
			accept_review(app, "keep")
		case "m":
			start_merge(app)
		}
	}
}
