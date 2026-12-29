# Changelog

## Unreleased

- Start a program that a plugin runs without arguments without a shell. A path with a space failed.

## 0.6.4 — 2026-12-28

- Match each word of the query by itself in the palettes and the file finder, so `model user` finds `app/models/user.rb`.
- Let plugins with the `exec` permission run the programs of the system, such as Git, in the OS sandbox. It limited them to Ruby wherever it was available.
- Wait up to 25 seconds instead of 5 for the syntax worker, so a busy machine no longer loses highlighting or fails a `--headless` export with "task timed out".
- Tell programs in the terminal and in tasks the colors of the theme, so that Neovim and bat choose a light or dark scheme, and draw the colors that programs change.
- Search files in UTF-16, Shift_JIS, EUC-JP, and Western European encodings in the project search, and files in other encodings for ASCII text. Only UTF-8 files were searched.
- Offer 15 more encodings to reopen or save a file, such as GB18030, Windows-1252, and KOI8-R, and filter the list while typing. Enter after typing used to reload the file as UTF-8.
- Look up settings, breakpoints, and language server programs on the disk about once instead of 15 times per frame.
- Keep reading problems from a task when a busy machine delays the match of one line. All later problems of the task were lost.
- Update folds and brackets after an edit in about half the time in files with many brackets.

## 0.6.3 — 2026-12-24

- Security: Require Saiph 0.1.1 and Tarazed 0.2.8, which fix ways out of the plugin sandbox and command injection through terminal replies.
- Add commands to delete, join, sort, and select lines, insert a line above or below, change case, delete by word or to either end of the line, and go to the matching bracket.
- Keep the cursor in place when toggling a comment or changing the indentation without a selection. The whole line became selected, so the next key replaced it.
- Add Replace in Project (Cmd-Shift-H or Ctrl-Shift-H): matches are replaced in the search results as unsaved edits to review before saving.
- Highlight and count matches while you type in Find and Replace, and start searches with the selected text.
- Continue, pause, and step through a debug session (F5, F6, F10, F11, and Shift-F11), toggle breakpoints with F9, and apply breakpoint changes while the program runs.
- Attach to a Ruby process started with `rdbg --open --port`, on this machine only, and leave it running when debugging stops.
- Show the contents of the Debug, Debug Console, Problems, Tests, and Hierarchy panels, which displayed an object description instead, draw the Source Control tree in place, and stop redrawing continuously while a panel is open.
- Update other open search results once per replacement instead of once per changed file.
- Add Find Next and Find Previous (F3 and Shift-F3, or Cmd-G and Cmd-Shift-G on macOS) and Go to Line (Ctrl-G).
- Copy or cut the whole line when nothing is selected, instead of clearing the clipboard, and paste text from several selections one piece per cursor.
- Type over automatic closing brackets and quotes, delete an empty pair with one Backspace, and stop adding a closer before a word or doubling an apostrophe inside one.
- Open files under 1 MiB, type with many cursors, and undo bulk edits several times faster by mapping offsets with binary search and sharing column data between plain ASCII lines.
- Keep Vim commands fast in large files by splitting only the lines a command touches instead of the whole document after every edit.
- Edit and replace inside project-search results without rebuilding the text of every excerpt.
- Restore a session or a crash-recovery snapshot when a file it mentions has shrunk, changed, or can no longer be opened; previously any such file discarded every tab and unsaved draft.
- Reopen a closed tab whose file now has a multi-byte character at the old cursor position instead of failing.
- Create new files with the permissions set by the umask instead of `0600`.
- Report an error when asked to open a directory instead of showing an empty buffer.
- Select exactly the word under the cursor when adding its next occurrence or double-clicking, select the last line on triple-click, keep adjacent occurrences as separate selections, and scroll to a newly added occurrence.
- Convert pasted line breaks to the document's line endings.
- In Vim mode, let a count before `.` replace the count of the repeated change, accept a count before a register, open one line per count for `o` and `O`, and report unknown Ex commands.
- Scroll to the first match after a buffer search.
- Duplicate a multi-line selection as one block instead of repeating each line in place.

## 0.6.2 — 2026-09-23

- Use Xamidimura for stable source snapshots and SHA-256 save-conflict checks.
- Require CRuby 3.2 or newer for Xamidimura compatibility.

## 0.6.1 — 2026-09-21

- Add a deterministic terminal walkthrough cast and editor demo image with regeneration tasks.
- Stabilize demo output across dependency-install and macOS-generated files.
- Prevent Git maintenance races from failing blame test cleanup.

## 0.6.0 — 2026-09-19

- Add the Gienah-backed API v2 plugin host with declarative UI vocabulary, storage, external providers, trust-aware operations, and declarative plugin panels.
- Fix Windows terminal reads that could stop before the child process returned output.

## 0.5.0 — 2026-09-19

### Editing and navigation

- Configure automatic pairs and selection surrounding globally or per language, and edit matching HTML/XML tags together when no language server provides linked ranges.
- Add rectangular selection, vertical cursor insertion, and multi-cursor commands for selected line starts, line ends, and regular-expression matches, including wrapped Unicode text.
- Add encoding detection, newline conversion, large-file handling, `.editorconfig` support, automatic save modes, persistent undo, and crash recovery.
- Add breadcrumbs, an optional minimap, whitespace markers, nested bracket colors, active indentation guides, and language-aware folding and selection expansion.
- Add inline diagnostics, inlay hints, code lenses, reference highlights, safe document links, rename preparation, and call/type hierarchies.

### Language tooling and debugging

- Support multiple language servers with merged completion, diagnostics, code actions, workspace symbols, and restart recovery; collect results in a filterable Problems panel and run configured formatting or source actions before saving.
- Add JSONC debug configurations, persistent conditional breakpoints, debug sessions, stack and variable inspection, watches, REPL and hover evaluation, and a Debug Console.

### Terminal, tasks, and tests

- Add shell integration for command boundaries, exit statuses, collapsible output, and working directories, plus split terminal layouts, profiles, and `--wait` for blocking editor invocations.
- Add interactive project tasks with problem matching in Output tabs, test discovery, and gutter-driven test execution with navigable failure diagnostics.

### Git

- Add source-control staging for files, hunks, and lines; commit and amend support; rich diff and merge-conflict views; history and blame; and authenticated remote operations.

### Settings, plugins, and distribution

- Add schema-driven settings editing and diagnostics, keymap presets, workspace trust, and a plugin registry with theme imports and sandboxed plugins.
- Add bundled Ruby to packages together with signed package verification, installers, and update feeds.

## 0.4.0 — 2026-09-15

- Route commands and keybindings through one context-aware command registry.
- Register the explorer, project search, terminal, and plugin panels through one stateful panel registry.
- Supply Git gutter marks and selection highlights through the decoration registry.
- Include inline and block decorations in wrapping, display coordinates, hit testing, and generic rendering.
- Expose rendered panels, badges, and decorations through stable UI test identifiers.

## 0.3.0 — 2026-09-14

- Use the public `Thuban::IgnoreMatcher` and remove Canopus's duplicate implementation.

## 0.2.0 — 2026-09-12

- Read repositories through Thuban and keep text comparison in Porrima data objects.
- Use Porrima marks and indexed hunk lookup for Git gutter interactions.
- Delegate text diff calculation to Porrima without changing Git behavior.
- Add closable editor tabs and multiple terminal tabs with session persistence.
- Prevent duplicate `strscan` initialization in syntax workers.
- Avoid cross-test method replacement in background layout error coverage.

## 0.1.0 — 2026-09-11

- Initial release.
