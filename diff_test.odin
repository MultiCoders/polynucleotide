package main

import "core:mem/virtual"
import "core:strings"
import "core:testing"

@(test)
merge_independent_changes :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	cases := [][4]string {
		{"a\r\nb\r\nc", "A  \r\nb\r\nc", "a\r\nb\r\nC", "A  \r\nb\r\nC"},
		{"a\nb\n", "A\nb\n", "a\nB\n", "A\nB\n"},
		{"a\nb", "b", "a\nb\nc", "b\nc"},
		{"a\nb\n", "before\na\nb\n", "a\nb\nafter", "before\na\nb\nafter"},
		{"", "new", "new", "new"},
		{"ab", "", "", ""},
		{"x\nx\n", "x\n", "x\nx\n", "x\n"},
	}
	for example in cases {
		output := strings.builder_make()
		for part in merge_text(example[0], example[1], example[2]) {
			testing.expect(t, !part.conflict)
			strings.write_string(&output, part.mine)
		}
		testing.expect_value(t, strings.to_string(output), example[3])
	}
}

@(test)
merge_conflicts :: proc(t: ^testing.T) {
	arena: virtual.Arena
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	parts := merge_text("a\nb\nc", "A\nb\nC", "1\nb\n3")
	testing.expect_value(t, len(parts), 3)
	testing.expect_value(t, parts[0], Part{"A\n", "1\n", true})
	testing.expect_value(t, parts[2], Part{"C", "3", true})
	parts = merge_text("a\nb\nc\nd", "X\nd", "a\nY\nc\nD")
	testing.expect_value(t, parts[0], Part{"X\n", "a\nY\nc\n", true})
	testing.expect_value(t, parts[1].mine, "D")
	parts = merge_text("tail", "A\ntail", "B\ntail")
	testing.expect_value(t, parts[0], Part{"A\n", "B\n", true})
	rows := diff_lines("a\nb\n", "a\nadded\nb\n")
	testing.expect_value(t, rows[1], Diff_Line{"", "added\n", true})
	testing.expect(t, !rows[2].changed)
}

@(test)
cursor_follows_unchanged_line :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	rows := diff_lines("a\nbc", "added\na\nbc")
	testing.expect_value(t, translated_cursor(rows, 3), 9)
	rows = diff_lines("a\nbc", "bc")
	testing.expect_value(t, translated_cursor(rows, 3), 1)
}

@(test)
merge_keeps_final_line_separate :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	// One side drops the final newline while the other appends a line.
	parts := merge_text("A\n", "A", "A\nB\n")
	testing.expect_value(t, len(parts), 1)
	testing.expect_value(t, parts[0], Part{"A", "A\nB\n", true})
	parts = merge_text("A\r\n", "A\r\nB\r\n", "A")
	testing.expect_value(t, len(parts), 1)
	testing.expect_value(t, parts[0], Part{"A\r\nB\r\n", "A", true})
	// Replacing the last line and appending after it stay independent.
	parts = merge_text("A\n", "X\n", "A\nB\n")
	testing.expect_value(t, len(parts), 2)
	for part in parts {
		testing.expect(t, !part.conflict)
	}
	testing.expect_value(t, cat(parts[0].mine, parts[1].mine), "X\nB\n")
}
