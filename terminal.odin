package main

import "base:intrinsics"
import "core:mem/virtual"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"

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
