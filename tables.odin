package main

import "core:strings"

// Only structural pipes delimit cells. Escapes, links and code spans have
// already been recognized, including those currently revealed for editing.
table_dividers :: proc(line: Row) -> []int {
	pipes := [dynamic]int{}
	for cell, i in line.cells {
		if cell.divider {
			append(&pipes, i)
		}
	}
	return pipes[:]
}

table_rule :: proc(line: Row) -> bool {
	pipe, dash := false, false
	for cell in line.cells {
		if cell.divider {
			pipe = true
			continue
		}
		switch cell.text {
		case "-":
			dash = true
		case ":", " ":
		case:
			return false
		}
	}
	return pipe && dash
}

column_width :: proc(cells: []Cell) -> int {
	width := 0
	for cell in cells {
		width += cell.width
	}
	return width
}

align_tables :: proc(lines: []Row, columns: int) {
	for rule := 1; rule < len(lines); rule += 1 {
		if !table_rule(lines[rule]) {
			continue
		}
		header := rule - 1
		pipes := table_dividers(lines[header])
		if len(pipes) == 0 || len(table_dividers(lines[rule])) != len(pipes) {
			continue
		}
		// Measure the rendered contents first. On a narrow terminal, omit
		// all extra padding so ordinary grapheme wrapping remains usable.
		widths := make([]int, len(pipes) + 1)
		end := header
		for end < len(lines) {
			line := lines[end]
			dividers := table_dividers(line)
			if len(dividers) != len(pipes) {
				break
			}
			first := 0
			for index, col in dividers {
				widths[col] = max(widths[col], column_width(line.cells[first:index]))
				first = index + 1
			}
			last := len(pipes)
			widths[last] = max(widths[last], column_width(line.cells[first:len(line.cells) - 1]))
			end += 1
		}
		rule = end - 1
		total := len(pipes)
		for width in widths {
			total += width
		}
		// Treat each table as one block. Even if the padded columns cannot
		// fit, use the whole terminal before wrapping unpadded source.
		for &line in lines[header:end] {
			line.width = min(total, columns)
		}
		if total > columns {
			continue
		}
		for line in lines[header:end] {
			first := 0
			for index, col in table_dividers(line) {
				gap := widths[col] - column_width(line.cells[first:index])
				if gap > 0 {
					padding := strings.repeat(" ", gap)
					// Extend the previous glyph's hit area without inventing
					// source offsets that could be copied or deleted.
					if index > first {
						previous := &line.cells[index - 1]
						previous.text = strings.concatenate([]string{previous.text, padding})
						previous.width += gap
					} else {
						divider := &line.cells[index]
						divider.text = strings.concatenate([]string{padding, "|"})
						divider.width += gap
					}
				}
				line.cells[index].style += {.Dim}
				first = index + 1
			}
		}
	}
}
