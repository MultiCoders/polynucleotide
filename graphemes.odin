package main

import "core:strings"
import "core:unicode/utf8"

// Offsets in the editor are byte offsets. CRLF, combining sequences and
// emoji joined with ZWJ must each take one step in either direction.
next_char :: proc(source: string, cursor: int) -> int {
	if cursor >= len(source) {
		return len(source)
	}
	if cursor < 0 {
		return 0
	}
	if source[cursor] < 128 && (cursor + 1 == len(source) || source[cursor + 1] < 128) {
		if source[cursor] == '\r' && cursor + 1 < len(source) && source[cursor + 1] == '\n' {
			return cursor + 2
		}
		return cursor + 1
	}
	iterator := utf8.decode_grapheme_iterator_make(source[cursor:])
	text, _, _ := utf8.decode_grapheme_iterate(&iterator)
	return cursor + len(text)
}

prev_char :: proc(source: string, cursor: int) -> int {
	if cursor <= 0 || len(source) == 0 {
		return 0
	}
	// Forward segmentation needs context (e.g. pairs of regional indicators).
	// Start at a known boundary between ASCII bytes or at the start of text.
	start := min(cursor, len(source)) - 1
	for start > 0 {
		if source[start - 1] == '\n' {
			break
		}
		if source[start - 1] < 128 &&
		   source[start] < 128 &&
		   !(source[start - 1] == '\r' && source[start] == '\n') {break}
		start -= 1
	}
	for {
		after := next_char(source, start)
		if after >= cursor || after == len(source) {
			return start
		}
		start = after
	}
}

grapheme_width :: proc(text: string) -> int {
	if len(text) == 1 {
		return 1
	}
	// Emoji presentation may widen a normally narrow symbol (e.g. a heart).
	if strings.contains(text, "\uFE0F") {
		return 2
	}
	_, _, width := utf8.grapheme_count(text)
	return max(1, width)
}
