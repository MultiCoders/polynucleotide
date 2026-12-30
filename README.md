# Polynucleotide

A Linux terminal editor for a directory of ordinary Markdown notes. Build with Odin and run from a terminal. The implementation uses Odin's core packages and Linux system calls. Opening an approved HTTP or HTTPS link uses `xdg-open`.

```sh
odin build . -o:speed
./polynucleotide --root ~/notes ~/notes/Journal/Today.md
```

On NixOS (x86_64), add the repository to your flake inputs:

```nix
inputs.polynucleotide.url = "github:MultiCoders/polynucleotide";
```

Pass `inputs` to your modules through `specialArgs` and add the package. It installs `polynucleotide` and the short name `pncl`:

```nix
environment.systemPackages = [
  inputs.polynucleotide.packages.x86_64-linux.default
];
```

To try it without installing, run `nix run github:MultiCoders/polynucleotide`. Update with `nix flake update polynucleotide`. Opening links needs `xdg-open` from `xdg-utils`.

The optimized build takes most of a minute to compile and redraws about three times faster than plain `odin build .`.

With a file alone, its containing directory becomes the root. With a directory alone, the editor opens its `index.md`. With no arguments it uses the working directory. A missing note stays in memory until you explicitly save it. A command-line file path is relative to the shell's working directory. Paths in `:e` are relative to the notes root.

## Startup settings

The editor starts centered at 40% width. To customize it, copy [settings.toml](settings.toml) to `~/.config/polynucleotide/settings.toml` or, if `XDG_CONFIG_HOME` is set to an absolute path, `$XDG_CONFIG_HOME/polynucleotide/settings.toml`. Settings apply to new sessions, including launches from a file manager. The editor only reads this user file. Configuration files in a notes directory cannot enable autosave.

| Key | Default | Accepted values |
| --- | --- | --- |
| `center` | `"on"` | `"on"`, `"off"` or `"insert"` |
| `width_percent` | `40` | Integer from 1 to 100 for the centered column |
| `raw` | `false` | `true` shows Markdown source, `false` renders Markdown |
| `autosave_ms` | `0` | `0` disables autosave, otherwise 100 to 86400000 milliseconds |

Use the flat TOML subset shown in the example, with one setting per line, plain decimal integers and optional `#` comments. Missing keys retain their defaults. An invalid, duplicate or unknown setting causes the entire file to be ignored. Command-line flags take precedence. Commands within the editor affect the current session only.

## Display

Press Space in Normal mode to see the key legend over the document. Space then `b` opens a searchable buffer picker. Wide windows also show the selected buffer's current text, including unsaved edits. Escape closes either overlay.

Space then `z` toggles a centered writing column. The text stays left-aligned and wraps at the configured percentage of the terminal width. The status line, pickers and review panes keep their usual size. The setting is shared by open buffers for this session.

Small Markdown tables start at the prose margin. Wider tables expand into both margins and stay centered as a block. If an aligned table exceeds the entire terminal, the editor drops the extra padding and wraps at the terminal edges. In raw view, table source wraps like prose.

| Command | Width |
| --- | --- |
| `:center` | Toggle centered writing |
| `:center on` or startup flag `--center` | Center in every editing mode |
| `:center insert` | Center on `i` or any other entry to Insert mode, restore full width on Escape |
| `:center off` or startup flag `--full-width` | Use the full terminal width |

Lines wrap between words. A word is split only when it is longer than a whole row.

The last terminal column always shows a scrollbar. Its thumb covers the visible share of the wrapped rows and fills the column when the whole note fits. It is an indicator and ignores clicks.

The built-in truecolor palette matches Helix's `everforest_dark` with the document background left to the terminal. The editor uses your terminal font and preserves transparency. Changes to Helix's configuration do not update Polynucleotide.

### Syntax highlighting

Label a Markdown fence with a language name, for example ```` ```python ```` or `~~~odin`. Unrecognized or unlabeled blocks use one code color. Raw Markdown view disables formatting, including fence highlighting. Opening a supported source file directly or with `:e` selects the language by the resolved file's extension. In these files, Markdown punctuation stays literal and Enter and Space then `x` do not follow links or toggle tasks.

Built-in languages are Odin, Nix, C, C++, Python, shell, JavaScript, TypeScript, Rust, Go, Java, VHDL, JSON, YAML, TOML, Typst and SQL. Common aliases such as `py`, `sh`, `js`, `ts` and `rs` work as fence labels. No installed compiler, interpreter, Helix runtime or language server is needed.

## Editing

The cursor selects a grapheme. Press `v` and move to extend, then act on the selection. Escape returns to Normal. A number before a motion repeats it. Offsets in the editor always refer to the original UTF-8 bytes, including concealed Markdown. Move inside a formatted element to reveal it or press Space then `r` for raw source.

| Keys | Action |
| --- | --- |
| Arrows, Home, End, Page Up/Down | Move by grapheme, wrapped row, line boundary or page |
| Left click, wheel | Place the cursor (extends in Select mode), scroll the page and cursor together by three rows. Hold Shift for the terminal's own text selection |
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
- Immediate subdirectories are categories. `:categories` lists them, including empty ones. Choosing one shows only the notes inside it. `:category NAME` adds a relative symlink in an existing category. Space `c` shows all names of the current note. Remove a category alias with your file manager. The target stays intact.
- Enter follows Markdown links and wiki links such as `[[Book]]`, `[[Book#Chapter]]`, `[[Book|Read]]` and `[[Shelf/Book]]`. Resolution starts in the real note's directory. Ambiguous names open a picker. Space `l` lists backlinks. Ctrl+O goes back and Ctrl+I (Tab) goes forward.
- The index skips hidden entries and directory symlinks. Broken links are marked. Outside targets and external URLs require confirmation. Up/Down scroll a long destination.

## Saving and review

`:w` saves one buffer, `:wa` saves all changed buffers and stops on a conflict or failure. `:wq` saves the current buffer before quitting. `:q` checks all buffers. `:q!` explicitly discards unsaved work in all buffers. Autosave defaults to disabled. `:autosave 1500` sets a session-wide idle interval in milliseconds for existing notes. `:autosave off` disables it.

When disk contents change, `:review` compares the buffer and disk. Arrows and Page Up/Down move both panes. Changed lines show ↵ for CRLF, ↲ for LF, ∎ for an unterminated line and · for an absent line.

- `d` takes disk as one undoable edit. `k` keeps your text. Escape defers the decision and pauses autosave.
- `m` merges against the last synchronized version. Appending lines on one side and removing the final newline on the other is a conflict. For each conflict use `m` for mine, `d` for disk, `b` for both or `e` to edit. Ctrl+S accepts a manual resolution and Ctrl+C cancels it. Enter accepts the preview. If disk changes at acceptance, the draft goes into register `m` and the comparison refreshes.
- Keeping local text or accepting a merge requires an explicit save. For a missing note, `r` allows recreation at the next explicit save. For a redirected alias, `o` reviews the original path and `n` opens the new target.
- Each save rechecks bytes and file identity, then atomically renames a sibling temporary file. The directory lock coordinates Polynucleotide writers. Another program ignoring the lock can still race the final check and rename. Replacing an inode preserves mode and ownership but does not copy ACLs or extended attributes.

Undo and recovery use private files in `$XDG_STATE_HOME/polynucleotide`, defaulting to `~/.local/state/polynucleotide`. Keep that directory outside the notes root. Undo lasts until you quit, including past saves. After a crash it reaches back to the last save. State is bounded to 100 undo/redo snapshots and a 16 MiB record per resolved path. The current text and base take priority. If they exceed the budget or another session owns newer unsaved recovery data, the editor reports a recovery error. Saving the note remains available. The journal flushes after 300 ms of inactivity or roughly every two seconds of continuous typing. A separate thread builds it from a copy and writes it to disk so typing can continue. If another session briefly holds the state directory, the journal retries within two seconds. A crash can lose edits since the last journal update. Reopening offers unsaved text for review and ignores a journal with nothing unsaved.

## Known limits

- **Large documents.** After an edit, only the changed lines are parsed and measured again. Comparing the text with the previous version, copying it and numbering its rows still take time in proportion to the note, about 1 to 6 ms per key at 2 MB on one machine with the optimized build. The first use of a new column width measures every line, about 30 to 45 ms at 2 MB. An undo step stores the range that changed, so replacing text throughout a large note still costs about a whole copy per step.
- **Markdown.** The renderer recognizes a line-oriented subset. Reference links, nested list continuations, fences inside block quotes and complex combinations of emphasis can render differently from CommonMark. Use Space then `r` to check the source.
- **Highlighting.** The lexer works from tokens and neighboring characters. It can misclassify identifiers, interpolated strings, embedded languages and ambiguous punctuation. [Helix uses Tree-sitter grammars and queries](https://docs.helix-editor.com/guides/adding_languages.html). Matching its palette does not guarantee identical token colors.
- **Editing.** Vertical motion through a short row can lose the original column. Pair matching counts delimiters even inside quoted strings and comments. See [Differences from Helix](#differences-from-helix) for multi-selection, repeat and search behavior.
- **Review.** An unmatched region exceeding four million comparison cells falls back to one conservative hunk. Independent changes in a large file can therefore require manual resolution.

## Development

```sh
odin check .
XDG_STATE_HOME="$(mktemp -d)" odin test .
odin build .
python3 tests/terminal.py
```

The Python standard-library suite drives the binary through pseudo-terminals with temporary notes and state. It uses a mock URL opener. See [features.md](features.md) for the checklist and [AGENTS.md](AGENTS.md) for design constraints.

- `buffer.odin` and `editing.odin` own source edits, selections and movement. A snapshot owns its text and selections. An undo step stores one replaced range and the selections. The latest group of edits keeps a whole copy until the next one starts.
- `markdown.odin` and `layout.odin` produce source-mapped cells, including aligned tables. `document.odin` remembers facts about each line between redraws and updates only what changed. `layout` is the simple version that lays out everything, and a randomized test requires both to agree. `syntax.odin` classifies source bytes. `screen.odin` holds the color theme and draws the document and floating panels. `terminal.odin` runs the event loop and decodes input. `commands.odin` dispatches it. `main.odin` handles startup and settings.
- `notes.odin` indexes names and resolves links. `storage.odin` and `history.odin` manage durable writes. `review.odin` handles decisions. `diff.odin` shares a line alignment between review and three-way merge.
- The frame arena is cleared between keys. Persistent strings and snapshots use the heap. Review, picker and index each have their own arena. Avoid retaining source slices across edits or references across an arena reset.
