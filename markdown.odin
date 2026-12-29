package main

import "core:strings"
import "core:unicode"

Link :: struct {
	start, end: int,
	target:     string,
	wiki:       bool,
}

// All offsets refer to the original source. Starts are inclusive and ends exclusive.
// Marks are emitted in source order, outer before inner, and never cross.
Mark :: struct {
	start, end:                 int,
	content_start, content_end: int,
	kind:                       enum {
		Heading,
		Quote,
		Bullet,
		Number,
		Checked,
		Unchecked,
		Fence,
		Code,
		Strong,
		Emphasis,
		Escape,
		Wiki,
		Link,
	},
	value:                      string, // Link destination or opening fence info.
}

parse_links :: proc(source: string) -> []Link {
	links := [dynamic]Link{}
	for mark in markdown(source) {
		if mark.kind == .Link || mark.kind == .Wiki {
			append(&links, Link{mark.start, mark.end, mark.value, mark.kind == .Wiki})
		}
	}
	return links[:]
}

run_end :: proc(source: string, start: int) -> int {
	after := start + 1
	for after < len(source) && source[after] == source[start] {
		after += 1
	}
	return after
}

// The delimiter of an open code block, or zero outside one.
Fence :: struct {
	character: u8,
	length:    u32,
}

skip_blanks :: proc(line: string, start: int) -> int {
	at := start
	for at < len(line) && (line[at] == ' ' || line[at] == '\t') {
		at += 1
	}
	return at
}

// The state after a line that begins at start and ends with the string.
fence_after :: proc(line: string, start: int, fence: Fence) -> Fence {
	at := skip_blanks(line, start)
	if at == len(line) || line[at] != '`' && line[at] != '~' {
		return fence
	}
	after := run_end(line, at)
	if fence == {} {
		return after - at >= 3 ? {line[at], u32(after - at)} : {}
	}
	closes :=
		line[at] == fence.character &&
		after - at >= int(fence.length) &&
		strings.trim_space(line[after:]) == ""
	return closes ? {} : fence
}

// Find the marks of one line. Only fences reach across lines.
line_marks :: proc(marks: ^[dynamic]Mark, line: string, start: int, fence: Fence) {
	at := skip_blanks(line, start)
	end := len(line)
	if at == end {
		return
	}
	if after := fence_after(line, start, fence); after != fence {
		info := fence == {} ? line[run_end(line, at):] : ""
		append(marks, Mark{start, end, start, end, .Fence, info})
	} else if fence != {} {
		append(marks, Mark{start, end, start, end, .Code, ""})
	} else {
		at = block_prefix(marks, line, at)
		inline_marks(marks, line, at, 0)
	}
}

markdown :: proc(source: string) -> []Mark {
	marks := [dynamic]Mark{}
	fence: Fence
	for start := 0; start < len(source); start = line_after(source, start) {
		line := source[:line_end(source, start)]
		line_marks(&marks, line, start, fence)
		fence = fence_after(line, start, fence)
	}
	return marks[:]
}

block_prefix :: proc(marks: ^[dynamic]Mark, line: string, start: int) -> int {
	at := start
	for at < len(line) && line[at] == '>' {
		append(marks, Mark{at, at + 1, at, at + 1, .Quote, ""})
		at += 1
		if at < len(line) && line[at] == ' ' {
			at += 1
		}
	}
	if at == len(line) {
		return at
	}
	if line[at] == '#' {
		after := run_end(line, at)
		if after - at <= 6 && after < len(line) && line[after] == ' ' {
			append(marks, Mark{at, len(line), after + 1, len(line), .Heading, ""})
			return after + 1
		}
	}
	end := at
	for end < len(line) && line[end] >= '0' && line[end] <= '9' {
		end += 1
	}
	if end + 1 >= len(line) || line[end + 1] != ' ' {
		return at
	}
	if end > at {
		if line[end] != '.' && line[end] != ')' {
			return at
		}
		append(marks, Mark{at, end + 1, at, end + 1, .Number, ""})
	} else {
		if line[at] != '-' && line[at] != '*' && line[at] != '+' {
			return at
		}
		append(marks, Mark{at, at + 1, at, at + 1, .Bullet, ""})
	}
	at = end + 2
	if at + 3 <= len(line) && (at + 3 == len(line) || line[at + 3] == ' ') {
		switch line[at:at + 3] {
		case "[x]", "[X]":
			append(marks, Mark{at, at + 3, at, at + 3, .Checked, ""})
			at += 3
		case "[ ]":
			append(marks, Mark{at, at + 3, at, at + 3, .Unchecked, ""})
			at += 3
		}
	}
	return at
}

valid_target :: proc(target: string) -> bool {
	for r in target {
		if unicode.is_control(r) {
			return false
		}
	}
	return target != ""
}

link_mark :: proc(line: string, start: int) -> (Mark, bool) {
	label := start + 1
	wiki := label < len(line) && line[label] == '['
	if wiki {
		label += 1
	}
	split := -1
	for at := label; at < len(line); at += 1 {
		if line[at] == '\\' {
			at += 1
			continue
		}
		if line[at] == '[' {
			break
		}
		if wiki && split < 0 && line[at] == '|' {
			split = at
		}
		if line[at] != ']' {
			continue
		}
		if at + 1 >= len(line) {
			break
		}
		if wiki && line[at + 1] == ']' {
			target_end := split < 0 ? at : split
			target := strings.trim_space(line[label:target_end])
			if split >= 0 && split + 1 < at {
				label = split + 1
			}
			return Mark{start, at + 2, label, at, .Wiki, target}, valid_target(target)
		}
		if wiki || line[at + 1] != '(' {
			break
		}
		depth := 1
		for close := at + 2; close < len(line); close += 1 {
			switch line[close] {
			case '\\':
				close += 1
			case '(':
				depth += 1
			case ')':
				depth -= 1
				if depth == 0 {
					target := strings.trim_space(line[at + 2:close])
					if title := strings.index(target, " \""); title > 0 {
						target = target[:title]
					}
					if len(target) >= 2 && target[0] == '<' && target[len(target) - 1] == '>' {
						target = target[1:len(target) - 1]
					}
					return Mark{start, close + 1, label, at, .Link, target}, valid_target(target)
				}
			}
		}
		break
	}
	return {}, false
}

inline_marks :: proc(marks: ^[dynamic]Mark, line: string, start, depth: int) {
	if depth >= 12 {
		return
	}
	for at := start; at < len(line); {
		switch line[at] {
		case '\\':
			if at + 1 < len(line) &&
			   strings.index_byte("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~", line[at + 1]) >= 0 {
				append(marks, Mark{at, at + 2, at + 1, at + 2, .Escape, ""})
				at += 2
				continue
			}
		case '[':
			if mark, ok := link_mark(line, at); ok {
				append(marks, mark)
				at = mark.end
				continue
			}
		case '`', '*', '_':
			after := run_end(line, at)
			delimiter := line[at:after]
			code := line[at] == '`'
			if !code &&
			   (len(delimiter) > 2 ||
					   after == len(line) ||
					   line[after] == ' ' ||
					   line[at] == '_' && at > start && unicode.is_letter(rune(line[at - 1]))) {
				at = after
				continue
			}
			close := after
			for close < len(line) {
				index := strings.index_byte(line[close:], delimiter[0])
				if index < 0 {
					break
				}
				close += index
				end := run_end(line, close)
				if end - close == len(delimiter) &&
				   (code || line[close - 1] != '\\' && line[close - 1] != ' ') {
					mark := Mark{at, end, after, close, .Emphasis, ""}
					if code {
						mark.kind = .Code
					} else if len(delimiter) == 2 {
						mark.kind = .Strong
					}
					append(marks, mark)
					if !code {
						inline_marks(marks, line[:close], after, depth + 1)
					}
					after = end
					break
				}
				close = end
			}
			at = after
			continue
		}
		at += 1
	}
}
