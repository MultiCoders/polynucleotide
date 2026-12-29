"""Integration tests against a real PTY. Run after odin build ."""

import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest

EDITOR = Path(__file__).resolve().parents[1] / "polynucleotide"
ESC = b"\x1b"
PASTE = ESC + b"[200~"
END = ESC + b"[201~"


class Editor(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "notes"
        self.root.mkdir()
        self.state = Path(tmp.name) / "state"
        self.config = Path(tmp.name) / "config"
        self.note = self.root / "note.md"
        self.note.write_bytes(b"first  \r\nlast")
        self.master, self.slave = pty.openpty()
        self.addCleanup(os.close, self.master)
        self.addCleanup(os.close, self.slave)
        self.original = termios.tcgetattr(self.slave)
        self.resize(24, 100)
        self.start()

    def start(self, *options, **environment):
        self.process = subprocess.Popen(
            [EDITOR, *options, self.note], stdin=self.slave, stdout=self.slave,
            stderr=self.slave, cwd=self.root,
            env={**os.environ, "XDG_STATE_HOME": str(self.state), "XDG_CONFIG_HOME": str(self.config),
                 "TERM": "xterm-kitty", **environment},
        )
        self.addCleanup(self.cleanup_process, self.process)
        self.output = b""
        self.wait_for(ESC + b"[?2004h")
        self.assertNotEqual(termios.tcgetattr(self.slave), self.original)

    @staticmethod
    def cleanup_process(process):
        if process.poll() is None:
            process.kill()
            process.wait()

    def resize(self, height, width):
        size = struct.pack("HHHH", height, width, 0, 0)
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, size)

    def send(self, keys):
        data = keys.encode() if isinstance(keys, str) else keys
        while data:
            data = data[os.write(self.master, data):]

    def wait_for(self, needle, timeout=3):
        if isinstance(needle, str):
            needle = needle.encode()
        deadline = time.monotonic() + timeout
        while needle not in self.output:
            if time.monotonic() > deadline:
                self.fail(f"missing {needle!r}, exit {self.process.poll()}, output {self.output[-1500:]!r}")
            if select.select([self.master], [], [], 0.05)[0]:
                self.output += os.read(self.master, 65536)
        before, _, self.output = self.output.partition(needle)
        return before

    def finish(self, keys=":q\r"):
        if keys:
            self.send(keys)
        self.wait_for(ESC + b"[?1049l")
        self.assertEqual(self.process.wait(timeout=3), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.original)

    def test_boxed_overlays(self):
        self.wait_for("Normal")
        self.send(" ")
        frame = self.wait_for("Open buffer picker")
        self.assertIn(b"last", frame)
        self.assertIn("┌".encode(), frame)
        self.assertIn("┘".encode(), frame)
        self.send("b")
        frame = self.wait_for("Buffers")
        self.assertGreaterEqual(frame.count(b"last"), 2)
        self.wait_for("1/1")
        self.send(PASTE + b"no-such-note" + END)
        self.wait_for("No matches")
        self.resize(4, 7)
        self.wait_for("No matc")
        self.send(ESC)
        self.wait_for("Normal")
        self.finish()

    def test_centered_insert(self):
        self.wait_for(ESC + b"[1;31H")
        self.wait_for("Normal")
        self.send(" z")
        self.wait_for(ESC + b"[1;1H")
        self.send(":center insert\r")
        self.wait_for(ESC + b"[1;1H")
        self.send("i")
        self.wait_for("Insert")
        self.wait_for(ESC + b"[1;31H" + ESC + b"[6 q")
        self.send(ESC)
        self.wait_for("Normal")
        self.wait_for(ESC + b"[1;1H" + ESC + b"[2 q")
        self.finish()
        self.assertEqual(self.note.read_bytes(), b"first  \r\nlast")

    def test_launch_settings(self):
        self.finish()
        settings = self.config / "polynucleotide" / "settings.toml"
        settings.parent.mkdir(parents=True)
        settings.write_text('center = "off"\nwidth_percent = 60\nraw = true\n')
        self.start()
        self.wait_for(ESC + b"[1;1H")
        self.wait_for("raw")
        self.finish()
        self.start("--center")
        self.wait_for(ESC + b"[1;21H")
        self.finish()
        settings.write_text('center = "on"\nwidth_percent = 75\n')
        self.start("--full-width")
        self.wait_for(ESC + b"[1;1H")
        self.finish()
        settings.write_text('autosave_ms = 120\nwidth_percent = 101\n')
        self.start()
        self.wait_for(ESC + b"[1;31H")
        self.wait_for("Ignored settings.toml")
        self.wait_for("line 2")
        self.finish()
        self.assertEqual(self.note.read_bytes(), b"first  \r\nlast")

    def test_launch_autosave(self):
        self.finish()
        home = self.root.parent / "home"
        settings = home / ".config" / "polynucleotide" / "settings.toml"
        settings.parent.mkdir(parents=True)
        settings.write_text('autosave_ms = 150\ncenter = "insert"\nwidth_percent = 50\n')
        self.start(HOME=str(home), XDG_CONFIG_HOME="")
        self.wait_for(ESC + b"[1;1H")
        self.send("iX")
        self.wait_for(ESC + b"[1;26H")
        self.send(ESC)
        self.wait_for("Saved")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")
        self.finish()

    def test_table_uses_centered_margins(self):
        self.finish()
        source = b"intro\n|" + b"a" * 25 + b"|x|\n|---|---|\n|y|" + b"b" * 22 + b"|\nafter"
        self.note.write_bytes(source)
        self.start("--center")
        self.wait_for(ESC + b"[1;31H")
        for row in (2, 3, 4):
            self.wait_for(ESC + f"[{row};26H".encode())
        self.wait_for(ESC + b"[5;31H")
        self.send(ESC + b"[Bgl")
        self.wait_for(ESC + b"[2;76H" + ESC + b"[2 q")
        self.resize(12, 60)
        self.wait_for(ESC + b"[2;6H")
        self.wait_for(ESC + b"[5;19H")
        self.wait_for(ESC + b"[2;56H" + ESC + b"[2 q")
        self.finish()
        self.assertEqual(self.note.read_bytes(), source)

    def test_centered_fence_colors(self):
        self.finish()
        source = b"intro\r\n## Heading\r\n```python\r\nreturn 42 # example\r\n```"
        self.note.write_bytes(source)
        self.start("--center", PATH="")
        self.wait_for(ESC + b"[2;31H")
        self.wait_for(ESC + b"[38;2;230;152;117m" + ESC + b"[1mHeading")
        self.wait_for(ESC + b"[38;2;230;126;128mreturn")
        self.wait_for(ESC + b"[38;2;214;153;182m42")
        self.wait_for(ESC + b"[38;2;133;146;137m" + ESC + b"[3m# example")
        self.resize(12, 72)
        self.wait_for(ESC + b"[4;23H")
        self.finish()
        self.assertEqual(self.note.read_bytes(), source)

    def test_scrollbar(self):
        def bar(frame, height):
            thumb = ESC + b"[38;2;133;146;137m" + "▐".encode()
            track = ESC + b"[38;2;71;82;88m" + "▐".encode()
            cells = []
            for row in range(1, height + 1):
                at = ESC + f"[{row};100H".encode()
                self.assertTrue(at + thumb in frame or at + track in frame, row)
                cells.append("#" if at + thumb in frame else ".")
            return "".join(cells)

        # Always visible, even when the whole note fits.
        self.assertEqual(bar(self.wait_for("Normal"), 23), "#" * 23)
        self.finish()
        self.note.write_text("\n".join(f"line {i}" for i in range(92)))
        self.start("--full-width")
        self.assertEqual(bar(self.wait_for("Normal"), 23), "#" * 5 + "." * 18)
        self.send("ge")
        self.wait_for("line 91")
        self.assertEqual(bar(self.wait_for("Normal"), 23), "." * 18 + "#" * 5)
        self.finish()

    def test_mouse_click_and_wheel(self):
        self.finish()
        self.note.write_text("\n".join(f"line {i}" for i in range(60)))
        self.start()
        self.wait_for(ESC + b"[?1006h")
        self.wait_for("Normal")
        # The centered page starts at column 31. Click the 6 of "line 6".
        self.send(ESC + b"[<0;36;7M" + ESC + b"[<0;36;7m")
        self.wait_for(ESC + b"[7;36H" + ESC + b"[2 q")
        self.send(ESC + b"[<65;36;7M")
        # The page moves under the cursor, which stays on the same screen row.
        frame = self.wait_for(ESC + b"[7;36H" + ESC + b"[2 q")
        self.assertIn(ESC + b"[1;31H" + ESC + b"[0m" + ESC + b"[38;2;211;198;170mline 3", frame)
        # Scroll with the keyboard, then click a row in the moved view.
        self.send("50G")
        self.wait_for(ESC + b"[23;31H" + ESC + b"[2 q")
        self.send(ESC + b"[<0;31;1M" + ESC + b"[<0;31;1miX\x1b")
        self.wait_for("modified")
        self.finish(":wq\r")
        self.assertIn("\nXline 27\n", self.note.read_text())

    def test_external_link_with_mock_opener(self):
        self.finish()
        url = "https://example.org/a?x=1&y=2"
        self.note.write_text(f"start\n[read]({url})")
        capture = self.root.parent / "arguments"
        opener = self.root.parent / "xdg-open"
        opener.write_text(
            f"#!{sys.executable}\nimport sys\n"
            f"open({str(capture)!r}, 'w').write(repr(sys.argv[1:]))\n"
        )
        opener.chmod(0o700)
        self.start(PATH=str(opener.parent))
        self.wait_for(ESC + b"]8;;" + url.encode() + ESC + b"\\")
        self.wait_for("read")
        self.send(ESC + b"[B\r")
        self.wait_for(url)
        self.wait_for("y open")
        self.assertFalse(capture.exists())
        self.send("y")
        self.wait_for("Normal")
        self.assertEqual(capture.read_text(), repr([url]))
        self.finish()

    def test_refuse_opener_from_working_directory(self):
        self.finish()
        self.note.write_text("[read](https://example.org)")
        local = self.root / "xdg-open"
        local.write_text(f"#!{sys.executable}\nopen('unsafe', 'w').close()\n")
        local.chmod(0o700)
        self.start(PATH=".")
        self.send("\ry")
        self.wait_for("xdg-open unavailable")
        self.assertFalse((self.root / "unsafe").exists())
        self.finish()

    def test_discard_restores_saved_text(self):
        self.send("iX\x1b:w\r")
        self.wait_for("Saved")
        self.send("iY\x1b")
        self.wait_for("modified")
        self.finish(":q!\r")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")
        self.start()
        self.wait_for("Normal")
        # Undo does not reach into the previous session.
        self.finish("u:wq\r")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")

    def test_discard_after_undo_restores_saved_text(self):
        self.send("iX\x1b:w\r")
        self.wait_for("Saved")
        self.send("u")
        self.wait_for("modified")
        self.finish(":q!\r")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")
        self.start()
        self.wait_for("Normal")
        # Undo does not reach into the previous session.
        self.finish("u:wq\r")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")

    def test_undo_after_crash_and_save(self):
        # Within a session undo goes back past a save.
        self.send("iA\x1b:w\r")
        self.wait_for("Saved")
        self.send("iB\x1b")
        self.wait_for("modified")
        self.send("iC\x1b")
        time.sleep(1)
        self.process.kill()
        self.process.wait()
        termios.tcsetattr(self.slave, termios.TCSANOW, self.original)
        # After a crash it goes back to the last save and no further.
        self.start()
        self.wait_for("Recovered")
        self.send("k")
        self.wait_for("Review accepted")
        self.send("uuuuu")
        self.wait_for(":w required")
        self.finish(":wq\r")
        self.assertEqual(self.note.read_bytes(), b"Afirst  \r\nlast")
        self.start()
        self.wait_for("Normal")
        self.send("iB\x1b:w\r")
        self.wait_for("Saved")
        self.finish("u:wq\r")
        self.assertEqual(self.note.read_bytes(), b"Afirst  \r\nlast")

    def test_journal_retries_after_lock(self):
        self.wait_for("Normal")
        directory = self.state / "polynucleotide"
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
        with DirectoryLock(directory):
            self.send("iX\x1b")
            self.wait_for("state directory busy")
            time.sleep(0.6)
            self.assertFalse(list(directory.glob("*.undo")))
        deadline = time.monotonic() + 2.6
        while not list(directory.glob("*.undo")):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.02)
        self.process.kill()
        self.process.wait()
        termios.tcsetattr(self.slave, termios.TCSANOW, self.original)
        self.start()
        self.wait_for("Recovered")
        self.wait_for("Xfirst")
        self.finish("k:q!\r")

    def test_background_journal(self):
        # Large enough that writing the journal overlaps with the next keys.
        text = "".join(f"line {i} with some words\n" for i in range(60000))
        self.finish()
        self.note.write_text(text)
        for delay in (0.3, 0.33, 0.37):
            # Discarding must win over a journal that is still being written.
            self.start()
            self.wait_for("Normal")
            self.send("iX\x1b")
            self.wait_for("modified")
            time.sleep(delay)
            self.finish(":q!\r")
            self.start()
            frame = self.wait_for("Normal")
            self.assertNotIn(b"Recovered", frame)
            self.finish()
            self.assertEqual(self.note.read_text(), text)
        # Edits made during a write reach the next journal.
        self.start()
        self.wait_for("Normal")
        self.send("iA")
        self.wait_for("modified")
        time.sleep(0.32)
        self.send("B\x1b")
        time.sleep(1.5)
        self.process.kill()
        self.process.wait()
        termios.tcsetattr(self.slave, termios.TCSANOW, self.original)
        self.start()
        self.wait_for("Recovered")
        self.wait_for("ABline 0")
        self.finish("k:q!\r")

    def test_paste_resize_and_discard(self):
        self.wait_for("Normal")
        self.resize(5, 6)
        self.wait_for(ESC + b"[5;1H")
        self.send(b"i" + PASTE + b":q!\r\n" + "界".encode()[:1])
        time.sleep(0.1)
        self.send("界".encode()[1:] + END + ESC)
        self.wait_for("Normal")
        self.resize(12, 96)
        self.wait_for("modified")
        self.send(":q\r")
        self.wait_for("Unsaved")
        self.send(":w\r")
        self.wait_for("Saving")
        self.wait_for("Saved")
        self.assertEqual(self.note.read_bytes(), ":q!\r\n界first  \r\nlast".encode())
        self.send("u")
        self.wait_for("modified")
        self.send("U")
        self.wait_for("Normal")
        self.finish()
        self.start()
        self.finish("u:wq\r")
        self.assertEqual(self.note.read_bytes(), ":q!\r\n界first  \r\nlast".encode())

    def test_save_all_and_failure(self):
        self.send("iX\x1b:e second.md\riY\x1b:wa\r")
        self.wait_for("All saved")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")
        other = self.root / "second.md"
        self.assertEqual(other.read_bytes(), b"Y")
        with DirectoryLock(self.root):
            self.send("iZ\x1b:wq\r")
            self.wait_for("Save error")
            self.assertEqual(other.read_bytes(), b"Y")
        self.finish(":wq\r")
        self.assertEqual(other.read_bytes(), b"YZ")

    def test_atomic_replacement_and_focus(self):
        self.wait_for("Normal")
        replacement = self.root / "replacement"
        replacement.write_text("external replacement")
        replacement.replace(self.note)
        self.wait_for("Disk changed", 1.5)
        self.send(":review\r")
        self.wait_for("Mine")
        self.wait_for("Disk")
        self.wait_for("external replacement")
        self.send("d")
        self.wait_for("Loaded disk")
        self.note.write_text("another change")
        self.send(ESC + b"[I")
        self.wait_for("Disk changed")
        self.send(":review\rd")
        self.wait_for("Loaded disk")
        self.finish()
        self.start()
        self.wait_for("Normal")
        self.finish("u:wq\r")
        self.assertEqual(self.note.read_text(), "another change")

    def test_autosave_and_review(self):
        self.send(":autosave 200\riX\x1b")
        self.wait_for("Saved")
        self.assertEqual(self.note.read_bytes(), b"Xfirst  \r\nlast")
        self.note.write_text("external")
        self.wait_for("Disk changed", 1.5)
        self.send(":review\r")
        self.wait_for("take disk")
        self.resize(12, 45)
        self.wait_for(ESC + b"[6;1H")
        self.send(ESC)
        self.wait_for("Deferred")
        self.send("iY\x1b")
        time.sleep(0.5)
        self.assertEqual(self.note.read_text(), "external")
        self.send(":review\rk")
        self.wait_for("Review accepted")
        time.sleep(0.4)
        self.assertEqual(self.note.read_text(), "external")
        self.finish(":wq\r")
        self.assertEqual(self.note.read_bytes(), b"XYfirst  \r\nlast")

    def test_continuous_typing_still_journals(self):
        self.send("i")
        deadline = time.monotonic() + 3.5
        while not list(self.state.rglob("*.undo")):
            self.assertLess(time.monotonic(), deadline)
            self.send("x")
            self.wait_for("modified")
            time.sleep(0.08)
        self.assertEqual(self.note.read_bytes(), b"first  \r\nlast")
        self.finish("\x1b:q!\r")

    def test_crash_recovery_and_stale_history(self):
        self.send("iunsaved \x1b")
        self.wait_for("modified")
        deadline = time.monotonic() + 3
        while not list(self.state.rglob("*.undo")):
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.02)
        self.process.kill()
        self.process.wait()
        # SIGKILL cannot run cleanup. Reset the test terminal like a new shell.
        termios.tcsetattr(self.slave, termios.TCSANOW, self.original)
        self.note.write_text("changed on disk")
        self.start()
        self.wait_for("Recovered")
        self.wait_for("changed on disk")
        self.send("k")
        self.wait_for("Review accepted")
        self.finish(":wq\r")
        self.assertEqual(self.note.read_bytes(), b"unsaved first  \r\nlast")
        self.note.write_text("newer")
        self.start()
        self.wait_for("Normal")
        self.send("u")
        self.wait_for("Normal")
        self.finish()
        self.assertEqual(self.note.read_text(), "newer")

    def test_write_error_restores_input(self):
        self.finish()
        # Use a second PTY for output so we can break it while stdin stays live.
        output, display = pty.openpty()
        self.addCleanup(os.close, display)
        process = subprocess.Popen(
            [EDITOR, self.note], stdin=self.slave, stdout=display, stderr=self.slave,
            env=dict(os.environ, XDG_STATE_HOME=str(self.state), XDG_CONFIG_HOME=str(self.config)),
        )
        self.addCleanup(self.cleanup_process, process)
        self.assertTrue(select.select([output], [], [], 3)[0])
        self.assertIn(b"2004h", os.read(output, 4096))
        os.close(output)
        self.send("v")
        self.assertNotEqual(process.wait(timeout=3), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.original)

    def test_signal_restores_input(self):
        self.wait_for("Normal")
        self.process.send_signal(signal.SIGTERM)
        self.finish(None)


class DirectoryLock:
    """Hold the same advisory lock as a competing saving editor."""
    def __init__(self, path):
        self.path = path

    def __enter__(self):
        self.fd = os.open(self.path, os.O_DIRECTORY)
        fcntl.flock(self.fd, fcntl.LOCK_EX)

    def __exit__(self, *exc):
        os.close(self.fd)


if __name__ == "__main__":
    unittest.main(verbosity=2)
