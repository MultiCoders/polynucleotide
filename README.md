# Polynucleotide

A Linux terminal editor for a directory of ordinary Markdown notes. Build with Odin and run from a terminal. The implementation uses Odin's core packages and Linux system calls. Opening an approved HTTP or HTTPS link uses `xdg-open`.

```sh
odin build .
./polynucleotide --root ~/notes ~/notes/Journal/Today.md
```

With a file alone, its containing directory becomes the root. With a directory alone, the editor opens its `index.md`. With no arguments it uses the working directory. A missing note stays in memory until you explicitly save it. A command-line file path is relative to the shell's working directory. Paths in `:e` are relative to the notes root.

## Editing

The cursor selects a grapheme. Press `v` and move to extend, then act on the selection. Escape returns to Normal. A number before a motion repeats it. Offsets in the editor always refer to the original UTF-8 bytes, including concealed Markdown. Move inside a formatted element to reveal it or press Space then `r` for raw source.

| Keys | Action |
| --- | --- |
| Arrows, Home, End, Page Up/Down | Move by grapheme, wrapped row, line boundary or page |
| `w`, `b`, `e`, `x` | Select to next word start, previous start, word end or whole line |
| `gg`, `ge`, `gh`, `gl`, `3G` | File start/end, line start/end, line three |
| `f`, `F`, `t`, `T` then character | Find forward/backward or stop one grapheme short |
| `mm`, `mi`, `ma` | Match a pair, select inside or around a word (`w`), bracket or quote |
| `;`, Alt+;, `%` | Collapse, reverse, select all |
| `i`, `a`, `I`, `A`, `c` | Insert before/after, at line start/end, or change selection |
| `d`, `y`, `p`, `P`, `"z` | Delete, yank, paste after/before, use register z for the next operation |
| `.`, `u`, `U` | Repeat inserted text, deletion or paste, undo, redo |
| `>`, `<`, Alt+Up/Down | Indent, unindent, move selected lines |
| `/`, `n`, `N` | Regex search, next, previous |
| `s`, `S` | Select regex matches or split on matches within each selection |
| `C`, `,`, Alt+, | Add selection below, keep primary, remove primary |
| Space `x`, Space `r` | Toggle tasks on selected lines, toggle raw view |

### Differences from Helix

The [upstream keymap](https://docs.helix-editor.com/keymap.html) is a reference. The table above describes the supported subset. Arrows are primary, Alt+Up/Down move lines, and Space includes note-specific actions. Selections stay sorted with the first as primary. Yanking several selections joins them with the document newline. Paste repeats that text at each selection. Repeat replays the inserted text, without recording intermediate cursor movement. Search skips zero-length results. Missing groups include long-word motions, selection rotation, macros, shell pipes, window commands, syntax-tree navigation and language-server commands.

## Finding notes

- Space `f`, Space `b` and Space `/` open files, buffers and directory regex search. Type to filter, move with arrows, Enter to choose, Escape to cancel. Use `:e path/to/note.md` to open or create a note.
- Immediate subdirectories are categories. `:categories` lists them, including empty ones. `:category NAME` adds a relative symlink in an existing category. Space `c` shows all names of the current note. Remove a category alias with your file manager. The target stays intact.
- Enter follows Markdown links and wiki links such as `[[Book]]`, `[[Book#Chapter]]`, `[[Book|Read]]` and `[[Shelf/Book]]`. Resolution starts in the real note's directory. Ambiguous names open a picker. Space `l` lists backlinks. Ctrl+O goes back and Ctrl+I (Tab) goes forward.
- The index skips hidden entries and directory symlinks. Broken links are marked. Outside targets and external URLs require confirmation. Up/Down scroll a long destination.

## Saving and review

`:w` saves one buffer, `:wa` saves all changed buffers and stops on a conflict or failure. `:wq` saves the current buffer before quitting. `:q` checks all buffers. `:q!` explicitly discards unsaved work in all buffers. Autosave starts disabled. `:autosave 1500` sets a session-wide idle interval in milliseconds for existing notes. `:autosave off` disables it.

When disk contents change, `:review` compares the buffer and disk. Arrows and Page Up/Down move both panes. Changed lines show ↵ for CRLF, ↲ for LF, ∎ for an unterminated line and · for an absent line.

- `d` takes disk as one undoable edit. `k` keeps your text. Escape defers the decision and pauses autosave.
- `m` merges against the last synchronized version. For each conflict use `m` for mine, `d` for disk, `b` for both or `e` to edit. Ctrl+S accepts a manual resolution and Ctrl+C cancels it. Enter accepts the preview. If disk changes at acceptance, the draft goes into register `m` and the comparison refreshes.
- Keeping local text or accepting a merge requires an explicit save. For a missing note, `r` allows recreation at the next explicit save. For a redirected alias, `o` reviews the original path and `n` opens the new target.
- Each save rechecks bytes and file identity, then atomically renames a sibling temporary file. The directory lock coordinates Polynucleotide writers. Another program ignoring the lock can still race the final check and rename. Replacing an inode preserves mode and ownership but does not copy ACLs or extended attributes.

Undo and recovery use private files in `$XDG_STATE_HOME/polynucleotide`, defaulting to `~/.local/state/polynucleotide`. Keep that directory outside the notes root. State is bounded to 100 undo/redo snapshots and a 16 MiB record per resolved path. The current text and base take priority. If they exceed the budget or another session owns newer unsaved recovery data, the editor reports a recovery error. Saving the note remains available. The journal flushes after 300 ms of inactivity or roughly every two seconds of continuous typing. A crash can lose edits since the last journal update. Reopening offers unsaved text for review and ignores stale clean history.

## Development

```sh
odin check .
XDG_STATE_HOME="$(mktemp -d)" odin test .
odin build .
python3 tests/terminal.py
```

The Python standard-library suite drives the binary through pseudo-terminals with temporary notes and state. It uses a mock URL opener. See [features.md](features.md) for the checklist and [AGENTS.md](AGENTS.md) for design constraints.

- `buffer.odin`, `editing.odin` and `graphemes.odin` own source edits, selections and movement. A snapshot owns its text and selections. Undo moves snapshots between stacks.
- `markdown.odin`, `layout.odin` and `tables.odin` produce source-mapped cells. `screen.odin` emits terminal escapes. `terminal.odin`, `input.odin` and `commands.odin` handle the event loop, decoding and dispatch.
- `notes.odin` indexes names and resolves links. `storage.odin` and `history.odin` manage durable writes. `review.odin` handles decisions. `diff.odin` shares a line alignment between review and three-way merge. An unmatched region exceeding four million comparison cells falls back to one conservative hunk. This can request manual resolution of independent edits in large files.
- The frame arena is cleared between keys. Persistent strings and snapshots use the heap. Review, picker and index each have their own arena. Avoid retaining source slices across edits or references across an arena reset.
