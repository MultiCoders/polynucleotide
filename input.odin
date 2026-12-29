package main

import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

is_text :: proc(key: string) -> bool {
	return(
		len(key) > 0 &&
		key[0] >= 32 &&
		key[0] != 127 &&
		utf8.valid_string(key) &&
		utf8.rune_count(key) == 1 \
	)
}

sequence_name :: proc(sequence: string) -> string {
	switch sequence {
	case "[A", "OA":
		return "up"
	case "[B", "OB":
		return "down"
	case "[C", "OC":
		return "right"
	case "[D", "OD":
		return "left"
	case "[H", "OH", "[1~", "[7~":
		return "home"
	case "[F", "OF", "[4~", "[8~":
		return "end"
	case "[3~":
		return "del"
	case "[5~":
		return "pageup"
	case "[6~":
		return "pagedown"
	case "[1;3A":
		return "alt-up"
	case "[1;3B":
		return "alt-down"
	case "[I":
		return "focus"
	}
	return ""
}

// Mouse reports look like "[<button;column;row" and then M for a press or m
// for a release. Return a plain left press unchanged for decode_click.
mouse_name :: proc(report: string) -> string {
	if strings.has_suffix(report, "m") {
		return ""
	}
	if strings.has_prefix(report, "[<64;") {
		return "wheel-up"
	}
	if strings.has_prefix(report, "[<65;") {
		return "wheel-down"
	}
	return strings.has_prefix(report, "[<0;") ? report : ""
}

// Terminals count from one. The result counts rows and columns from zero.
decode_click :: proc(key: string) -> (row, column: int, ok: bool) {
	if !strings.has_prefix(key, "[<0;") || !strings.has_suffix(key, "M") {
		return
	}
	position := key[len("[<0;"):len(key) - 1]
	separator := strings.index_byte(position, ';')
	if separator < 0 {
		return
	}
	column = strconv.parse_int(position[:separator], 10) or_return
	row = strconv.parse_int(position[separator + 1:], 10) or_return
	return row - 1, column - 1, row > 0 && column > 0
}

// A zero byte count requests more data. Only a lone Escape times out.
// A pasted block is one event, even when it contains terminal key sequences.
decode_key :: proc(data: string, timeout: bool) -> (key: string, consumed: int, paste: bool) {
	if len(data) == 0 {
		return
	}
	switch data[0] {
	case 27:
		if len(data) == 1 {
			if timeout {
				return "esc", 1, false
			}
			return
		}
		if data[1] == ';' || data[1] == ',' {
			return cat("alt-", data[1:2]), 2, false
		}
		if data[1] != '[' && data[1] != 'O' {
			return "esc", 1, false
		}
		for i in 2 ..< len(data) {
			if data[i] < 0x40 || data[i] > 0x7e {
				continue
			}
			sequence := data[1:i + 1]
			if sequence == "[200~" {
				terminator :: "\x1b[201~"
				start := i + 1
				end := strings.index(data[start:], terminator)
				if end < 0 {
					return
				}
				return data[start:start + end], start + end + len(terminator), true
			}
			if strings.has_prefix(sequence, "[<") {
				return mouse_name(sequence), i + 1, false
			}
			return sequence_name(sequence), i + 1, false
		}
		if timeout {
			return "", len(data), false
		}
		return
	case 3:
		return "ctrl-c", 1, false
	case 15:
		return "ctrl-o", 1, false
	case 19:
		return "ctrl-s", 1, false
	case 9:
		return "tab", 1, false
	case 8, 127:
		return "back", 1, false
	case 10, 13:
		return "enter", 1, false
	}
	if !utf8.full_rune(data) {
		return
	}
	_, size := utf8.decode_rune(data)
	if is_text(data[:size]) {
		return data[:size], size, false
	}
	return "", size, false
}
