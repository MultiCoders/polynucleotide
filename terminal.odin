package main

import "base:intrinsics"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"

// 1000 reports mouse buttons and the wheel, 1006 selects the decimal format
// that also works beyond column 223. Shift still reaches the terminal's own
// text selection.
enter_terminal :: "\x1b[?1049h\x1b[?7l\x1b[?2004h\x1b[?1004h\x1b[?1000h\x1b[?1006h"
leave_terminal :: "\x1b[0 q\x1b[0m\x1b[?25h\x1b[?1006l\x1b[?1000l\x1b[?1004l\x1b[?2004l\x1b[?7h\x1b[?1049l"

stopping: i32

stop_terminal :: proc "c" (_: linux.Signal) {
	intrinsics.atomic_store(&stopping, 1)
}

send_terminal :: proc(text: string) -> bool {
	bytes := transmute([]byte)text
	for len(bytes) > 0 {
		count, err := linux.write(1, bytes)
		if err == .EINTR {
			continue
		}
		if err != nil || count == 0 {
			return false
		}
		bytes = bytes[count:]
	}
	return true
}

resize_terminal :: proc(app: ^App) -> bool {
	size: [4]u16
	if linux.ioctl(1, linux.TIOCGWINSZ, uintptr(&size)) != 0 {
		return false
	}
	width, height := max(1, int(size[1])), max(1, int(size[0]))
	if app.width == width && app.height == height {
		return false
	}
	app.width, app.height = width, height
	return true
}

terminal :: proc(app: ^App) -> string {
	original: posix.termios
	if posix.tcgetattr(0, &original) != .OK || !resize_terminal(app) {
		return "Run Polynucleotide in an interactive terminal"
	}
	for signal in ([5]linux.Signal{.SIGTERM, .SIGHUP, .SIGINT, .SIGQUIT, .SIGPIPE}) {
		action: linux.Sig_Action
		action.handler = stop_terminal
		if linux.rt_sigaction(signal, &action, nil) != nil {
			return "Cannot install terminal cleanup handler"
		}
	}
	raw := original
	raw.c_lflag -= {.ICANON, .ISIG, .IEXTEN, .ECHO, .ECHONL}
	raw.c_iflag -= {.IXON, .ICRNL, .INLCR, .IGNCR, .ISTRIP, .BRKINT, .INPCK, .PARMRK}
	raw.c_oflag -= {.OPOST}
	raw.c_cc[.VMIN] = 1
	raw.c_cc[.VTIME] = 0
	if posix.tcsetattr(0, .TCSANOW, &raw) != .OK {
		return "Cannot set terminal input mode"
	}
	defer posix.tcsetattr(0, .TCSANOW, &original)
	defer send_terminal(leave_terminal)
	if !send_terminal(enter_terminal) {
		return "Cannot initialize terminal display"
	}
	app.ready = true
	return event_loop(app)
}

// A paste can span many reads. Retain only the unfinished input in heap
// memory. Each key may allocate a full document, so release its frame early.
consume_keys :: proc(app: ^App, pending: ^[dynamic]byte, timeout: bool, frame: ^virtual.Arena) {
	at := 0
	for at < len(pending^) && !app.quit {
		key, size, paste := decode_key(string(pending^[at:]), timeout)
		if size == 0 {
			break
		}
		if key != "" {
			dispatch(app, key, paste)
		}
		at += size
		virtual.arena_free_all(frame)
		free_all(context.temp_allocator)
	}
	if at > 0 {
		remaining := copy(pending^[:], pending^[at:])
		resize(pending, remaining)
	}
}

event_loop :: proc(app: ^App) -> string {
	frame: virtual.Arena
	defer virtual.arena_destroy(&frame)
	context.allocator = virtual.arena_allocator(&frame)
	pending := make([dynamic]byte, heap())
	defer delete(pending)
	redraw := true
	changed := false
	last_event, last_poll := time.tick_now(), time.tick_now()
	for !app.quit && intrinsics.atomic_load(&stopping) == 0 {
		if resize_terminal(app) || redraw {
			if !send_terminal(screen(app)) {
				return "Terminal write failed"
			}
			redraw = false
		}
		virtual.arena_free_all(&frame)
		free_all(context.temp_allocator)
		descriptors := [2]linux.Poll_Fd{{fd = 0, events = {.IN}}, {fd = app.watch, events = {.IN}}}
		_, err := linux.poll(descriptors[:], 50)
		if err == .EINTR {
			continue
		}
		if err != nil {
			return "Terminal poll failed"
		}
		bytes: [16384]byte
		input := descriptors[0].revents
		if .IN in input {
			count, failure := linux.read(0, bytes[:])
			if failure == .EINTR {
				continue
			}
			if failure != nil || count == 0 {
				return "Terminal disconnected"
			}
			append(&pending, ..bytes[:count])
		} else if input != {} {
			return "Terminal disconnected"
		}
		if len(pending) > 0 {
			consume_keys(app, &pending, .IN not_in input, &frame)
			redraw = true
		}
		if .IN in descriptors[1].revents {
			linux.read(app.watch, bytes[:])
			last_event = time.tick_now()
			changed = true
		}
		// Inotify coalesces bursts. Poll occasionally as well, so dropped
		// watches, queue overflow and recreated directories still converge.
		if (changed && time.tick_since(last_event) >= 100 * time.Millisecond) ||
		   time.tick_since(last_poll) >= 2 * time.Second {
			if check_files(app) {
				redraw = true
			}
			changed = false
			last_poll = time.tick_now()
		}
		if idle(app) {
			redraw = true
		}
	}
	return ""
}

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
