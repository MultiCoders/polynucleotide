package main

import "core:fmt"
import "core:strings"
import "core:testing"

@(test)
prefix_legends :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	app := App {
		width  = 80,
		height = 24,
	}
	output := strings.builder_make()
	hints_overlay(&app, &output)
	testing.expect_value(t, strings.to_string(output), "")
	app.prefix = " "
	hints_overlay(&app, &output)
	frame := strings.to_string(output)
	for label in ([]string{"Space", "Open buffer picker", "Toggle centered writing", "┘"}) {
		testing.expect(t, strings.contains(frame, label))
	}
	testing.expect(t, !strings.contains(frame, "\x1b[2K"))
}

@(test)
picker_filter_and_preview :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	first := Buffer {
		snapshot = {text = "First draft"},
	}
	second := Buffer {
		snapshot = {text = "Updated\x1b[2J\r\nNext line"},
	}
	app := App {
		panel        = .Picker,
		prompt       = "Buffers",
		width        = 100,
		height       = 24,
		choices      = []Choice {
			{label = "one.md", buffer = &first},
			{label = "界.md", buffer = &second},
		},
		query        = "界",
		query_cursor = len("界"),
	}
	output := strings.builder_make()
	row, column := picker_overlay(&app, &output)
	box := picker_box(&app)
	testing.expect_value(t, row, box.y + 1)
	testing.expect_value(t, column, box.x + 2 + 2)
	frame := strings.to_string(output)
	for label in ([]string{"1/2", "> 界.md", "Updated�[2J", "Next line"}) {
		testing.expect(t, strings.contains(frame, label))
	}
	testing.expect(t, !strings.contains(frame, "First draft"))
	testing.expect(t, !strings.contains(frame, "\x1b[2J"))
	app.query = "xyz"
	output = strings.builder_make()
	picker_overlay(&app, &output)
	frame = strings.to_string(output)
	testing.expect(t, strings.contains(frame, "0/2"))
	testing.expect(t, strings.contains(frame, "No matches"))
	testing.expect(t, !strings.contains(frame, "Updated"))
}

@(test)
picker_scrolling :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	app := App {
		panel  = .Picker,
		prompt = "Files",
		width  = 60,
		height = 15,
	}
	app.choices = make([]Choice, 26)
	for &choice, index in app.choices {
		choice.label = fmt.aprintf("item-%02d", index)
	}
	output := strings.builder_make()
	app.choice = 25
	picker_overlay(&app, &output)
	frame := strings.to_string(output)
	testing.expect(t, strings.contains(frame, "> item-25"))
	testing.expect_value(t, strings.count(frame, "item-"), picker_page_size(&app))
	query_key(&app, "pageup", false)
	testing.expect_value(t, app.choice, 25 - picker_page_size(&app))
}

@(test)
picker_tiny_windows :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	app := App {
		panel        = .Picker,
		prompt       = "Browse categories",
		query        = "界界a",
		query_cursor = len("界界a"),
		choices      = []Choice{{label = "界界a"}},
	}
	for width in 1 ..= 12 {
		for height in 1 ..= 8 {
			app.width, app.height = width, height
			output := strings.builder_make()
			row, column := picker_overlay(&app, &output)
			testing.expect(t, row >= 0 && row < height)
			testing.expect(t, column >= 0 && column < width)
			testing.expect(t, picker_page_size(&app) >= 1)
		}
	}
}
