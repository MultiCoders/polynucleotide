package main

import "core:strings"

Diff_Line :: struct {
	mine, disk: string,
	changed:    bool,
}

Part :: struct {
	mine, disk: string,
	conflict:   bool,
}

// A change replaces base[start:after] with a sequence of complete lines.
// Retaining the terminators lets a merge preserve CRLF and missing final LF.
Change :: struct {
	start, after: int,
	replacement:  []string,
}

source_lines :: proc(source: string) -> []string {
	lines := [dynamic]string{}
	for start := 0; start < len(source); {
		after := line_after(source, start)
		append(&lines, source[start:after])
		start = after
	}
	return lines[:]
}

// Use the same alignment for the comparison and both legs of a merge.
// A huge unmatched region is one conservative hunk, never an unbounded
// quadratic allocation. Unchanged prefixes and suffixes cost no table space.
changes :: proc(base, revision: []string) -> []Change {
	first := 0
	for first < min(len(base), len(revision)) && base[first] == revision[first] {
		first += 1
	}
	left, right := len(base), len(revision)
	for left > first && right > first && base[left - 1] == revision[right - 1] {
		left -= 1
		right -= 1
	}
	if first == left && first == right {
		return nil
	}
	rows, columns := left - first + 1, right - first + 1
	if rows == 1 || columns == 1 || rows > 4_000_000 / columns {
		result := make([]Change, 1)
		result[0] = {first, left, revision[first:right]}
		return result
	}
	// Longest common subsequence lengths for each pair of suffixes.
	table := make([]u32, rows * columns, heap())
	defer delete(table, heap())
	for i := left - 1; i >= first; i -= 1 {
		for j := right - 1; j >= first; j -= 1 {
			at := (i - first) * columns + j - first
			if base[i] == revision[j] {
				table[at] = 1 + table[at + columns + 1]
			} else {
				table[at] = max(table[at + 1], table[at + columns])
			}
		}
	}
	result := [dynamic]Change{}
	i, j := first, first
	for i < left || j < right {
		if i < left && j < right && base[i] == revision[j] {
			i += 1
			j += 1
			continue
		}
		start, from := i, j
		for i < left || j < right {
			if i < left && j < right && base[i] == revision[j] {
				break
			}
			at := (i - first) * columns + j - first
			if j == right || (i < left && table[at + columns] >= table[at + 1]) {
				i += 1
			} else {
				j += 1
			}
		}
		append(&result, Change{start, i, revision[from:j]})
	}
	return result[:]
}

diff_lines :: proc(mine, disk: string) -> []Diff_Line {
	base := source_lines(mine)
	result := [dynamic]Diff_Line{}
	at := 0
	for change in changes(base, source_lines(disk)) {
		for line in base[at:change.start] {
			append(&result, Diff_Line{line, line, false})
		}
		removed := base[change.start:change.after]
		for i in 0 ..< max(len(removed), len(change.replacement)) {
			left := i < len(removed) ? removed[i] : ""
			right := i < len(change.replacement) ? change.replacement[i] : ""
			append(&result, Diff_Line{left, right, true})
		}
		at = change.after
	}
	for line in base[at:] {
		append(&result, Diff_Line{line, line, false})
	}
	return result[:]
}

apply_changes :: proc(base: []string, start, after: int, edits: []Change) -> string {
	builder := strings.builder_make()
	at := start
	for edit in edits {
		for line in base[at:edit.start] {
			strings.write_string(&builder, line)
		}
		for line in edit.replacement {
			strings.write_string(&builder, line)
		}
		at = edit.after
	}
	for line in base[at:after] {
		strings.write_string(&builder, line)
	}
	return strings.to_string(builder)
}

// Only the last line of a revision can lack a terminator.
drops_final_newline :: proc(change: Change) -> bool {
	count := len(change.replacement)
	return count > 0 && !strings.has_suffix(change.replacement[count - 1], "\n")
}

change_competes :: proc(change: Change, start, after: int, unterminated: bool) -> bool {
	return change.start == start || change.start < after || (unterminated && change.start == after)
}

// Sweep the base in order. Adjacent replacements are independent. Two
// insertions at the same gap compete, even though neither consumes a line.
// Lines appended by one side also compete with a final line left unterminated
// by the other. Concatenating those parts would fuse two lines.
merge_text :: proc(original, mine, disk: string) -> []Part {
	base := source_lines(original)
	local := changes(base, source_lines(mine))
	incoming := changes(base, source_lines(disk))
	result := [dynamic]Part{}
	at := 0
	for len(local) > 0 || len(incoming) > 0 {
		start := len(base)
		if len(local) > 0 {
			start = local[0].start
		}
		if len(incoming) > 0 {
			start = min(start, incoming[0].start)
		}
		if at < start {
			append(&result, Part{mine = strings.concatenate(base[at:start])})
		}
		after := start
		local_count, disk_count := 0, 0
		unterminated := false
		for {
			next: Change
			if local_count < len(local) &&
			   change_competes(local[local_count], start, after, unterminated) {
				next = local[local_count]
				local_count += 1
			} else if disk_count < len(incoming) &&
			   change_competes(incoming[disk_count], start, after, unterminated) {
				next = incoming[disk_count]
				disk_count += 1
			} else {
				break
			}
			after = max(after, next.after)
			unterminated |= drops_final_newline(next)
		}
		left := apply_changes(base, start, after, local[:local_count])
		right := apply_changes(base, start, after, incoming[:disk_count])
		if local_count == 0 {
			left = right
		}
		append(&result, Part{left, right, disk_count > 0 && left != right})
		local = local[local_count:]
		incoming = incoming[disk_count:]
		at = after
	}
	if at < len(base) {
		append(&result, Part{mine = strings.concatenate(base[at:])})
	}
	return result[:]
}

// Carry the cursor along when unrelated lines above it were inserted or
// deleted. point() subsequently rounds the column to a grapheme boundary.
translated_cursor :: proc(lines: []Diff_Line, cursor: int) -> int {
	left, right := 0, 0
	for line in lines {
		if cursor < left + len(line.mine) {
			return right + min(cursor - left, line_end(line.disk, 0))
		}
		left += len(line.mine)
		right += len(line.disk)
	}
	return right
}
