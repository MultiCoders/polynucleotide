package main

import "core:mem/virtual"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:thread"
import "core:time"

RECOVERY_ERROR :: "Recovery error: "

buffer_history :: proc(buffer: ^Buffer) -> History {
	saved := buffer.disk.text
	history := History {
		base        = saved,
		base_exists = buffer.disk.exists,
		paused      = buffer.paused,
		current     = buffer.snapshot,
	}
	if history.current.text == saved {
		return history
	}
	// A group of edits may still be growing, so leave it open.
	if len(buffer.before.sels) == 0 {
		history.past = whole_states(buffer.snapshot, buffer.past[:], saved)
	} else {
		older := whole_states(buffer.before, buffer.past[:], saved)
		history.past = slice.concatenate([][]Snap{older, {buffer.before}})
	}
	history.future = whole_states(buffer.snapshot, buffer.future[:])
	return since_save(history)
}

// Copy what buffer_history reads, so another thread can rebuild the undo steps
// while editing goes on. A whole state is at least as long as its step's text,
// so steps beyond the journal's limit could not be stored anyway.
copy_for_journal :: proc(buffer: ^Buffer) -> Buffer {
	copy_snap :: proc(snapshot: Snap) -> Snap {
		return {strings.clone(snapshot.text), slice.clone(snapshot.sels)}
	}
	copy_steps :: proc(steps: []Step) -> [dynamic]Step {
		first, size := len(steps), 0
		for first > 0 && size <= HISTORY_LIMIT {
			first -= 1
			size += len(steps[first].text)
		}
		copied := slice.clone_to_dynamic(steps[first:])
		for &step in copied {
			step.text = strings.clone(step.text)
			step.sels = slice.clone(step.sels)
		}
		return copied
	}
	return {
		disk = {
			path = strings.clone(buffer.disk.path),
			text = strings.clone(buffer.disk.text),
			exists = buffer.disk.exists,
		},
		paused = buffer.paused,
		snapshot = copy_snap(buffer.snapshot),
		before = copy_snap(buffer.before),
		past = copy_steps(buffer.past[:]),
		future = copy_steps(buffer.future[:]),
	}
}

// Write the journal now and wait for it.
persist :: proc(app: ^App, buffer: ^Buffer) {
	collect_journal(app, wait = true)
	if !buffer.journal {
		return
	}
	buffer.journal = false
	failure := store_history(
		buffer.disk.path,
		buffer_history(buffer),
		&buffer.recovery_checksum,
		app.state_home,
		app.root,
	)
	journal_result(app, buffer, failure)
}

// One journal being built and synced to disk while editing continues. The
// thread owns the arena and everything in it until it is done.
Journal_Job :: struct {
	thread:      ^thread.Thread, // Nil when idle.
	arena:       virtual.Arena,
	buffer:      ^Buffer,
	copied:      Buffer,
	destination: string,
	checksum:    [CHECKSUM_BYTES]byte,
	failure:     string,
}

// Without a running event loop nobody would collect the result, so wait.
persist_in_background :: proc(app: ^App, buffer: ^Buffer) {
	if !app.ready {
		persist(app, buffer)
		return
	}
	job := &app.journal_job
	if job.thread != nil {
		return // Still pending, so idle tries again.
	}
	context.allocator = virtual.arena_allocator(&job.arena)
	buffer.journal = false
	job.buffer = buffer
	job.failure = ""
	job.checksum = buffer.recovery_checksum
	job.destination = history_path(buffer.disk.path, app.state_home, true, app.root)
	if job.destination == "" {
		job.failure = "cannot use private state directory"
	} else {
		job.copied = copy_for_journal(buffer)
		job.thread = thread.create_and_start_with_data(job, run_journal_job)
		if job.thread != nil {
			return
		}
		run_journal_job(job)
	}
	buffer.recovery_checksum = job.checksum
	journal_result(app, buffer, job.failure)
	virtual.arena_destroy(&job.arena)
}

run_journal_job :: proc(data: rawptr) {
	job := (^Journal_Job)(data)
	context.allocator = virtual.arena_allocator(&job.arena)
	context.temp_allocator = context.allocator
	path := job.copied.disk.path
	encoded, failure := encode_history(path, buffer_history(&job.copied))
	if failure == "" {
		failure = write_history(path, job.destination, encoded, &job.checksum)
	}
	job.failure = failure
}

collect_journal :: proc(app: ^App, wait := false) -> (finished: bool) {
	job := &app.journal_job
	if job.thread == nil || !wait && !thread.is_done(job.thread) {
		return false
	}
	thread.destroy(job.thread) // Joins it first.
	job.thread = nil
	job.buffer.recovery_checksum = job.checksum
	journal_result(app, job.buffer, job.failure)
	virtual.arena_destroy(&job.arena)
	return true
}

journal_result :: proc(app: ^App, buffer: ^Buffer, failure: string) {
	already_failed := buffer.recovery_failed
	buffer.recovery_failed = failure != ""
	// Another editor holds the lock only briefly. Keep the edits pending and
	// back off. Other failures wait for the next edit.
	busy := failure == HISTORY_BUSY
	if busy {
		buffer.journal = true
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
	if failure != "" && !(busy && already_failed) {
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
	// Older versions stored steps from before the save as well.
	history = since_save(history)
	// A clean shutdown leaves nothing to recover.
	changed := history.base != buffer.disk.text || history.base_exists != buffer.disk.exists
	unsaved := history.current.text != history.base
	if !unsaved || changed && history.current.text == buffer.disk.text {
		return
	}
	free_snap(buffer.snapshot)
	buffer.snapshot = clone_snap(history.current)
	append_steps(&buffer.past, history.past, history.current)
	append_steps(&buffer.future, history.future, history.current)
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
	persist_in_background(app, buffer)
	return true
}

idle :: proc(app: ^App) -> (updated: bool) {
	updated = collect_journal(app)
	for buffer in app.buffers {
		elapsed := time.tick_since(buffer.edited)
		// Even continuous typing should leave a recent crash snapshot.
		if buffer.journal &&
		   app.journal_job.thread == nil &&
		   time.tick_since(buffer.journal_failed) >= buffer.journal_retry &&
		   (elapsed >= 300 * time.Millisecond ||
				   time.tick_since(buffer.journal_started) >= 2 * time.Second) {
			persist_in_background(app, buffer)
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
