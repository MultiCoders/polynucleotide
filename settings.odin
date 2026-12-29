package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"

Settings :: struct {
	writing_width: Writing_Width,
	width_percent: int,
	raw:           bool,
	autosave:      time.Duration,
}

DEFAULT_SETTINGS :: Settings {
	writing_width = .Centered,
	width_percent = 40,
}

valid_autosave_ms :: proc(ms: int) -> bool {
	return ms >= 100 && ms <= 86_400_000
}

// The settings file accepts a small TOML subset. All supported values are
// single-line scalars and none of the allowed strings contain '#' or '='.
setting_integer :: proc(value: string) -> (int, bool) {
	if len(value) == 0 || len(value) > 8 || len(value) > 1 && value[0] == '0' {
		return 0, false
	}
	for digit in value {
		if digit < '0' || digit > '9' {
			return 0, false
		}
	}
	return strconv.parse_int(value, 10)
}

set_option :: proc(settings: ^Settings, key, value: string) -> string {
	switch key {
	case "center":
		switch value {
		case `"on"`, "'on'":
			settings.writing_width = .Centered
		case `"off"`, "'off'":
			settings.writing_width = .Full
		case `"insert"`, "'insert'":
			settings.writing_width = .Insert_Only
		case:
			return `use center = "on", "off" or "insert"`
		}
	case "width_percent":
		percent, ok := setting_integer(value)
		if !ok || percent < 1 || percent > 100 {
			return "width_percent must be 1…100"
		}
		settings.width_percent = percent
	case "raw":
		if value != "true" && value != "false" {
			return "raw must be true or false"
		}
		settings.raw = value == "true"
	case "autosave_ms":
		ms, ok := setting_integer(value)
		if !ok || (ms != 0 && !valid_autosave_ms(ms)) {
			return "autosave_ms must be 0 or 100…86400000"
		}
		settings.autosave = time.Duration(ms) * time.Millisecond
	case:
		return cat("unknown setting ", key)
	}
	return ""
}

// Reject the entire file on error so a partially valid configuration can
// never silently enable autosave.
parse_settings :: proc(text: string) -> (Settings, string) {
	settings := DEFAULT_SETTINGS
	seen := make(map[string]bool)
	for line, index in strings.split(text, "\n") {
		content, _, _ := strings.partition(line, "#")
		if strings.trim_space(content) == "" {
			continue
		}
		name, separator, literal := strings.partition(content, "=")
		key := strings.trim_space(name)
		message := ""
		if separator == "" || key == "" {
			message = "expected key = value"
		} else if seen[key] {
			message = cat("duplicate setting ", key)
		} else {
			message = set_option(&settings, key, strings.trim_space(literal))
		}
		if message != "" {
			return DEFAULT_SETTINGS, fmt.aprintf("line %d · %s", index + 1, message)
		}
		seen[key] = true
	}
	return settings, ""
}

load_settings :: proc() -> (Settings, string) {
	directory := os.get_env("XDG_CONFIG_HOME", context.allocator)
	if !os.is_absolute_path(directory) {
		home := os.get_env("HOME", context.allocator)
		if !os.is_absolute_path(home) {
			return DEFAULT_SETTINGS, ""
		}
		directory = cat(home, "/.config")
	}
	path, err := filepath.abs(cat(directory, "/polynucleotide/settings.toml"))
	if err == .Not_Exist {
		return DEFAULT_SETTINGS, ""
	}
	if err != nil {
		return DEFAULT_SETTINGS, "cannot resolve settings path"
	}
	data, failure := read_regular(path, 64 * 1024)
	if failure != "" {
		return DEFAULT_SETTINGS, failure
	}
	if !note_text(string(data)) {
		return DEFAULT_SETTINGS, "expected UTF-8 text"
	}
	return parse_settings(string(data))
}
