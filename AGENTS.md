# Working on Polynucleotide

Polynucleotide is a local Markdown editor written in Odin for Linux. Read features.md for scope. Keep the notes usable as ordinary text and keep the terminal UI quiet.

## Design philosophy

- Keep Markdown portable. A note should remain useful in another editor, including after Polynucleotide is uninstalled.
- Render Markdown in the editing view. Reveal syntax at the cursor and keep raw source one action away. Moving the cursor, resizing or switching views must leave the file bytes untouched.
- Keep the page quiet. Use the terminal's font and colors. Show hints, destinations and review controls when a decision calls for them.
- Make the keyboard predictable. Use arrow keys throughout, including in pickers and review panes. In the document, select first and apply actions to the selection.
- Let the filesystem organize notes. Resolve category symlinks to a shared note identity while keeping each alias intact.
- Expect other editors and agents to write to the same notes. Preserve both versions when they diverge, let the user review changes, and make accepting a revision undoable.

## Non-goals

- The Linux terminal editor is the current target. Defer GUI backends, plugin infrastructure and general-purpose IDE features until a concrete need justifies them.
- Keep accounts, network services, mandatory databases and app-specific metadata out of the note format and editing workflow.
- Use Helix as a guide for selection semantics. Track differences explicitly and prioritize the commands in features.md over exhaustive keymap parity.

## Write for the next reader

- Choose names that explain a value at the point of use. Prefer `selection.anchor`, `selection.cursor`, `source_offset`, `screen_column` and `incoming_text` over initials. Short names like `x` and `y` are fine for a small coordinate calculation.
- Make the unit clear when moving between byte offsets, grapheme boundaries, terminal cells and logical lines. Name the exclusive end of a range accordingly.
- Give each procedure one job. Split long key handlers by mode or operation. Keep file operations, text edits and terminal control separate.
- Explain non-obvious decisions and invariants near the code. State who owns memory that survives a frame. Avoid comments that merely repeat the operation.
- Use ordinary control flow and one statement per line. Run `odinfmt -w` on changed Odin files and review the diff. Never compress code to reach a line count.
- Justify new dependencies, abstractions and settings with a concrete problem. When a design assumption breaks down, explain the tradeoff and propose a simpler alternative.

## Development workflow

- Check the disk version before replacement. Preserve symlinks, permissions, whitespace, line endings and the absence of a final newline. Keep recovery data outside the notes.
- Pause autosave during external review. A user must explicitly approve overwriting reviewed changes.
- Use temporary directories and an isolated XDG_STATE_HOME for tests. Do not test against personal notes.
- Run `odin test .` and `odin build .` after changes. Leave an optimized binary behind with `odin build . -o:speed`. Exercise terminal changes in a pseudo-terminal, including narrow windows, paste and cleanup. Check off features only when the behavior is tested.
- Keep generated binaries and local state out of Git. Use focused local commits and leave unrelated changes alone.
- At a handoff, check the working tree and record what passed, what failed and the next useful step in the commit message or handoff prompt. Keep features.md as the single feature checklist.
