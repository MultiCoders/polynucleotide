# Working on Polynucleotide

Polynucleotide is a local Markdown editor written in Odin for Linux. Read features.md for scope. Keep the notes usable as ordinary text and keep the terminal UI quiet.

## Write for the next reader

- Choose names that explain a value at the point of use. Prefer `selection.anchor`, `selection.cursor`, `source_offset`, `screen_column` and `incoming_text` over initials. Short names like `x` and `y` are fine for a small coordinate calculation.
- Make the unit clear when moving between byte offsets, grapheme boundaries, terminal cells and logical lines. Name the exclusive end of a range accordingly.
- Give each procedure one job. Split long key handlers by mode or operation. Keep file operations, text edits and terminal control separate.
- Explain non-obvious decisions and invariants near the code. State who owns memory that survives a frame. Avoid comments that merely repeat the operation.
- Use ordinary control flow and one statement per line. Run `odinfmt -w` on changed Odin files and review the diff. Never compress code to reach a line count.

## Preserve the user's work

- Check the disk version before replacement. Preserve symlinks, permissions, whitespace, line endings and the absence of a final newline. Keep recovery data outside the notes.
- Pause autosave during external review. A user must explicitly approve overwriting reviewed changes.
- Use temporary directories and an isolated XDG_STATE_HOME for tests. Do not test against personal notes.
- Run `odin test .` and `odin build .` after changes. Exercise terminal changes in a pseudo-terminal, including narrow windows, paste and cleanup. Check off features only when the behavior is tested.
- Keep generated binaries and local state out of Git. Use focused local commits and leave unrelated changes alone.

