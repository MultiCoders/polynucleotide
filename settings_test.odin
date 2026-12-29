package main

import "core:testing"
import "core:time"

@(test)
startup_settings :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	settings, message := parse_settings(
		"# Narrow column\r\n center = 'insert' # only when typing\r\nwidth_percent=35\nraw=true\nautosave_ms = 750",
	)
	testing.expect_value(t, message, "")
	testing.expect_value(t, settings.writing_width, Writing_Width.Insert_Only)
	testing.expect_value(t, settings.width_percent, 35)
	testing.expect(t, settings.raw)
	testing.expect_value(t, settings.autosave, 750 * time.Millisecond)

	sample, err := read_regular("settings.toml")
	testing.expect_value(t, err, "")
	settings, message = parse_settings(string(sample))
	testing.expect_value(t, message, "")
	testing.expect_value(t, settings, DEFAULT_SETTINGS)
}

@(test)
invalid_settings_use_defaults :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for invalid in ([]string{"center = on", "center = 'yes'", "raw = 1", "raw = true\nraw = false", "width_percent = -1", "width_percent = 0", "width_percent = 101", "width_percent = 01", "width_percent = 1.5", "autosave_ms = 99", "autosave_ms = 86400001", "unknown = true", "[display]"}) {
		settings, message := parse_settings(invalid)
		testing.expect(t, message != "", invalid)
		testing.expect_value(t, settings, DEFAULT_SETTINGS)
	}
	settings, message := parse_settings("autosave_ms = 500\nraw = invalid")
	testing.expect(t, message != "")
	testing.expect_value(t, settings.autosave, 0)
}
