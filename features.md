# Polynucleotide

A local Markdown editor in Odin. Start with a Linux TUI for Monstar. Use arrow keys, Helix-style selections and a quiet screen. Keep notes readable without the app.

Check a box only after implementing and testing it. These items describe the target behavior. Defaults below are proposals and can change after trying them.

## First milestone — edit without losing work

- [x] Open and edit UTF-8 Markdown files. Preserve line endings, trailing spaces used for hard breaks and final newline state.
- [x] Normal, select and insert modes. Use arrows for movement, including extending selections. Handle grapheme boundaries, wide text, soft wraps and bracketed paste. Restore terminal input settings on exit and errors.
- [x] Manual save with :w and :wa. Support :q and :wq. Warn before discarding unsaved changes.
- [x] Optional autosave after an idle interval. Show modified, saving, saved, conflict and error states in the status line. Leave edits intact on a failed write.
- [x] Save via a temporary file beside the resolved target, preserve permissions and replace atomically. Preserve category symlinks. Check the disk version again immediately before replacement.
- [x] Group undo by editing action. Restore selections with u and U. Saving and autosaving do not clear history.
- [x] Keep undo for the session and, after a crash, back to the last save. Keep crash recovery in private local state outside the notes directory. Verify the on-disk version before replaying history. Offer recovery as a comparison if the disk changed.

## External edits and agent review

- [x] Keep the last synchronized text as the common base, alongside the current buffer and incoming disk version. Advance the base after successful saves and accepted reloads.
- [x] Watch the parent directory of each resolved open file. Handle in-place writes and replacement by rename. Coalesce bursts. Recheck on focus and before saves. Compare contents to ignore self-saves and unchanged events.
- [x] On a real change, pause autosave for this note. Offer a review even if the buffer is clean. Show current text on the left and disk text on the right, with highlighted changes and synchronized navigation. Stack panes on narrow terminals. Preserve cursor position where possible.
- [x] Take disk loads the incoming version as one undoable edit. Keep mine retains the buffer. Require an explicit save to replace the reviewed disk version. Deferring a decision keeps autosave paused.
- [x] Merge uses the common base to combine independent changes. For overlapping edits, let the user choose mine, disk, both or manually edit each conflict. Preview the result before saving. Never autosave unresolved conflicts.
- [x] If the file changes again during review, preserve local work and refresh the comparison before committing. For deletion, rename or a changed symlink target, ask before recreating or writing anywhere.
- [x] Test with two writers editing different paragraphs, the same line, repeated saves, atomic replacements, deletions and edits through an alias. Verify undo after accepting incoming changes.

## Helix-style editing

- [x] Selection first. Counts, word and line motions, find and till, extend, reverse and collapse, matching pairs and text objects. Arrow keys are primary throughout the UI.
- [x] Click to place the cursor, including in the centered column, wrapped rows, concealed links and a scrolled view. Scroll the page and cursor together with the wheel.
- [x] Wrap between words and split only words longer than a row.
- [x] Always show the position in the document with a scrollbar in the last column.
- [x] Insert, append, change, delete, yank, paste, registers, repeat, indent and move lines with Alt+Up or Alt+Down.
- [x] Multiple selections, regex search, select and split, add or remove a selection, undo as one transaction.
- [x] File picker, buffer picker, directory search, jump history and command prompt. Show contextual key hints only when useful. Track missing Helix commands against the upstream keymap before claiming parity.
- [x] Boxed key hints and searchable pickers over the current document. Preview unsaved buffers when space allows. Keep the terminal font and background with a compact Everforest status line.
- [x] Start with a centered, left-aligned writing column at 40% of the terminal width. Support a session toggle, startup flag and insert-only option. Match wrapping and movement after a resize.
- [x] Read user startup settings for centering, column width, raw view and autosave. Let command-line flags override width mode. Ignore invalid configuration as a whole.

## Markdown presentation

- [x] Edit and render in one view. Keep the underlying text unchanged until an edit. Provide a raw source toggle.
- [x] Show link labels without URLs. Reveal syntax for the active element. Enter follows a link. Show the destination before opening an external URL and use OSC 8 where supported.
- [x] Map displayed cells back to source ranges. Test movement, copying, deletion, search hits and multiple selections across hidden syntax and wrapped lines.
- [x] Render headings, emphasis, inline code, fenced code, lists, task boxes and quotes. Toggle tasks from the keyboard.
- [x] Align Markdown tables, respect escaped pipes, handle wide characters and narrow windows, and expose editable cell source. Let wide tables expand beyond the centered prose column up to the terminal width.
- [x] Apply the Helix Everforest Dark palette to Markdown, syntax, selections, overlays and review panes. Keep the document background transparent when the terminal provides transparency.
- [x] Highlight 17 languages in labeled backtick and tilde fences and by extension in source files. Keep multiline colors through wraps and resizes, preserve unknown blocks literally and leave source bytes unchanged.

## Notes and categories

- [x] One root directory. Immediate subdirectories are categories. A note has one real Markdown file and can appear in other categories via relative symbolic links.
- [x] Resolve aliases to one shared buffer, undo history, watcher and backlink identity. List every category. Avoid symlink loops, flag broken links and ask before following links outside the root.
- [x] Support [[Note]], [[Note#Heading]], [[Note|Label]] and [[Category/Note]]. Prefer the current directory, then a unique match in the root. Offer a picker on ambiguity.
- [x] Follow links with Enter, navigate back and forward, list backlinks and update the in-memory index on file changes. No mandatory database, login, network service or metadata in the notes.
- [x] Test that saving through an alias leaves the link intact, editing the original updates the alias, and removing a category alias leaves the original intact.

## Mathematics

- [ ] Use Typst math for personal notes. Proposed syntax is $...$ in prose and $$...$$ for display equations. Ignore escaped dollars and code spans. No LaTeX compatibility layer required.
- [ ] Render in place with Kitty graphics when available. Start with display equations. Use compact inline rendering where it fits, with a readable source fallback for unsupported terminals or rendering errors.
- [ ] Reveal the active expression for editing. Cache successful renders by source, style and scale. Refresh after edits and resize. Keep typing responsive. Restrict the renderer's access to local files and avoid network dependencies.
- [ ] Start with selection-based commands for fractions, roots, powers and subscripts. Move between placeholders with Tab and Shift+Tab. Keep each transformation undoable as one edit. Defer a full visual equation editor.

## Keep the implementation small

Keep plain text and selections independent of terminal escape sequences. Build one terminal interface. Add no speculative GUI or Rex abstraction. Reuse existing tools for typesetting and three-way merge where practical. Review this checklist at each milestone.
