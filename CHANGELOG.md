# Changelog

All notable changes to Tovri are recorded here. The release workflow turns
each section into the GitHub release notes and the in-app update notes, so
write entries for people using the app.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.8.1] - 2026-12-16

### Added

- **Start with a fresh window** by holding Option at launch. Recover saved
  windows individually with File → Reopen Closed Window, including after an
  interrupted startup.
- **Pinch to zoom** around the text under the pointer. Press ⌘0 to reset.
- **Highlight the word at the caret** elsewhere on screen without
  selecting it first. In prose, smart quotes and dashes separate words
  while contractions stay together. Turn this on in Editor settings.
- **Choose a line-ending marker** or hide it while keeping spaces and tabs
  visible.
- **Smart quotes and smart dashes** are available separately for plain
  text. Both are off by default.
- **Import a VS Code color theme** from a local JSON or JSONC file, or
  choose a variant from a VSIX package in Appearance → New Theme.
  Review and adjust the colors before saving.

### Changed

- Filtering and sorting large Git change lists is faster, especially when
  many files have the same status or number of changed lines.
- Document windows wait to build the sidebar until you open a folder or
  show the sidebar.
- Settings loads panes on demand and opens without waiting for the
  installed font list.
- Large selections in prose get a word count after you pause selecting.
- Restoring a tab remembers where you were reading, even when a different
  window width changes the way a paragraph wraps.
- **Editing thousands of selections is faster.** Tovri draws just the
  selections and cursors on screen, and commands like Indent keep track of
  them in one pass.
- **Word wrap is much faster with the minimap showing.** Typing in a wrapped
  file takes about a quarter of the time it did, scrolling no longer lays the
  text out again, and typing at the end of a 2 MB line (a minified file)
  takes about 9 ms a key instead of 370 ms.
- **Huge files open faster.** Preparing the editor for a 92 MB file takes a
  few milliseconds instead of about 40, so opening it takes roughly half as
  long. Switching to a large file in another tab for the first time gains
  the same.
- **Typing is lighter.** After each key Tovri colors only the lines that
  changed instead of everything on screen, which cuts the work for a keystroke
  in a source file by about 40%.
- **Change markers cost less.** Comparing a file with its last commit, which
  Tovri does after you pause typing, takes about a sixth of the time.
- **Projects are indexed faster.** Listing a folder's files for Goto Anything
  and Find in Files takes about a fifth of the time, which matters most in
  large projects where files change often.
- **Files that change on disk reload faster.** A 14 MB log that another
  program appended to now reloads in about 30 ms instead of 190 ms, so
  following a growing log stays smooth.
- **Moving through very long lines stays quick.** With the caret far along a
  line of a minified file, each move used to recount the whole line for the
  status bar's column, taking about a tenth of a second on a 2 MB line.

### Fixed

- Opening or restoring a file with a very long paragraph uses less memory
  and no longer lays out the whole paragraph to show its first rows.
  When a huge paragraph dominates a restored file, the window opens while
  Tovri prepares fonts in the background. You can start typing at the saved
  caret in a short excerpt before the full editor appears.
- Starting a selection clears the previous line highlight. Deleting a
  selection now uses the same undoable edit as deleting multiple selections.
- Turning off Hot Exit and session restoration no longer deletes unsaved
  drafts from closed windows. Use File → Reopen Closed Window to recover
  them, even after restarting Tovri.
- If a replacement backup or session file fails to save, Tovri keeps the
  last committed draft even if you turn off Hot Exit while saves are queued.
- Tovri rewrites truncated or externally changed backups from the open
  document before reusing them, even if you haven't edited the text again.
- New backups include a byte count and checksum. If the contents no longer
  match during recovery, Tovri keeps the backup for retry instead of
  opening damaged text as your draft.
- A missing backup no longer blocks saving other tabs in the same window
  when Hot Exit is off. Tovri remembers missing backups across launches.
  When a backup returns, retry from File → Reopen Closed Window. If the
  file has unsaved edits, Tovri opens the recovered text as a separate copy.
- Tovri keeps a copy of a damaged session file before saving a new one.
- **Large files get a backup even after you stop typing.** If the last edit
  came too soon after a backup, Tovri now backs it up when the wait ends.
  If the previous backup is missing, Tovri skips the wait.
- **Restoring a session keeps the right tab and split active** when an
  earlier file is missing or only unsaved work is reopened.
- **Find and Replace uses what you see.** Searching in another tab or in
  Find in Files no longer changes what an open Find bar will replace. With
  regular expressions, Replace leaves partial matches alone.
- **Find in Selection keeps separate selections apart.** Repeating Replace
  All, even after Undo and Redo, leaves the text between them untouched.
- **Whole Word follows the file's language** when you switch languages.
  Replace in Files still changes only the matches you previewed.
- **Find Next, Find Previous and Select All Matches wait for the latest
  results** when you press a shortcut right after typing or while a large
  file is still being searched.

## [0.7.1] - 2026-11-24

### Changed

- **Huge files open faster.** A 93 MB log with 2 million lines now opens and
  is highlighted in about a quarter of a second instead of a third: Tovri
  builds the line index straight from the file's bytes and checks large files'
  fingerprints in the background.

## [0.7.0] - 2026-11-24

### Added

- **History in the sidebar.** The new Git tab has a History view with your
  repository's commits and branch graph. Search messages, and narrow the list
  with `author:name` or `path:folder`. Click a commit, or move through them
  with the arrow keys, to open it in a tab. Its overview shows the message and
  each changed file as its own section, collapsed to start with: click a file,
  or choose Expand All, to see its changes in one column or side by side.
  Switch the tab to Patch to read the raw patch, with each file clearly
  marked, or open a file's changes marked inline, as a patch or as it was. It
  reads commits as you scroll and only when you look at it.
- **Switch branches.** Click the branch in the status bar, or choose
  **Go → Switch Branch…**, to switch to another branch, check out a remote
  branch, or create a new one. Tovri refuses when the switch would replace
  unsaved or uncommitted work, untracked or ignored files, or files that use a
  filter such as Git LFS, and tells you which files are in the way. Open files
  that the switch changed reload right away.

### Changed

- The sidebar's **Changes** tab is now **Git**, with **Changes** and
  **History** inside it. In folders that aren't Git repositories, only
  **Files** is shown. The setting is now called **Git tab, file history and
  branches**.
- The Git tab and file history are now on by default whenever Git is on.
  Turn them off with **Git tab, file history and branches** in
  **Settings → Git**.

## [0.6.3] - 2026-11-23

### Added

- **Local History can be turned off.** A new **Keep Local History** switch in
  **Settings → Files** stops Tovri from keeping earlier versions of the files
  you save, for people who edit secrets. Versions already kept stay until you
  choose **File → Clear Local History…**.

### Changed

- **Reopen Closed Window** (⌥⇧⌘T) now also brings back a window you closed
  while other windows were open, or with hot exit turned off, with the files
  it showed. With **Restore windows and tabs on launch** on, the last window
  you closed comes back the next time Tovri opens whether or not hot exit is
  on.
- A file you can change inside a folder you can't add files to now saves, by
  writing the file in place.

### Fixed

- Restoring unsaved edits after a disk was remounted no longer mistakes the
  remount for an external change when the original bytes still match. Backups
  with only a file stamp still ask before overwriting across mounts.
- Files with very long names can be saved.
- Piping more than 512 MB into `tovri` now says the text is too large instead
  of doing nothing, and no longer leaves a temporary copy behind.
- Change markers no longer stay out of date when the last commit changes while
  you are typing.

## [0.6.2] - 2026-11-18

### Added

- **Line-level Patience diffing.** Inline diffs and Git change comparisons now
  use Patience diffing so moved or structural code blocks stay aligned cleanly.
- **`tovri -g` / `--goto` CLI flag.** Open `path:line[:column]` locations from
  Terminal even before a file exists on disk.
- **`file:line:column` jumps and richer search globs.** Goto Anything accepts
  `:line:column` suffixes, and Find in Files supports `{a,b}` brace patterns,
  leading `./`, `**/` wildcards, and trailing `/` folder filters while
  deduplicating symlinked files.

### Changed

- **Faster large-file editing and layout.** Typing near the top of huge files,
  opening multi-megabyte files, tailing growing log files, and scanning document
  symbols do less work per edit and avoid full-document layout passes.
- **Seamless split tab moves.** Moving tabs between splits or collapsing a
  split keeps each tab's undo history, folded blocks, scroll position, and
  preview state intact.
- **Smaller Apple Silicon app bundle.** Unused `x86_64` framework slices and
  development headers are stripped from the bundled updater, reducing the app's
  download and disk size.
- **Smoother Changes workflow.** Comparing with an earlier commit now supports
  **File → Restore This Version**, single-clicking a changed file previews it
  without leaving the list while double-clicking focuses the editor, and line
  counts update live as you type.
- **Undoable encoding changes.** Choosing a text encoding in the status bar now
  marks the document as an unsaved, undoable change instead of overwriting the
  file on disk right away.

### Fixed

- **Hardened Git, Markdown preview, and file safety.** Disabled Git 2.54+
  config-defined `hook.*` commands and submodule recursion, verified `.git`
  ownership and worktree/submodule links while rejecting `.git` symlinks and
  untrusted `gitdir:` pointers, capped Git subprocess output, stripped active
  metadata inside Markdown `<template>` blocks with stricter remote-content and
  copy-button protections, and guarded file and CLI reads against blocking
  special files.
- **Editing, gutter, diff, and picker reliability.** Prevented crashes when
  typing auto-paired brackets in read-only views, clicking the gutter in empty
  or folded files, or shrinking documents open across splits; snapped
  multi-cursor moves to character boundaries; prevented duplicate text when
  committing IME input with multiple cursors; preserved bookmarks across
  multi-line edits; fixed inline diff marks on empty committed files; kept
  custom Full Screen shortcuts intact; restored the saved theme when closing the
  Theme Picker; and avoided false external-change prompts after discarding Git
  changes on a dirty file.
- **Default editor claims, `tovri -w`, and session safety.** Excluded `.ts`
  MPEG-2 transport streams when making Tovri the default editor while keeping
  TypeScript source files, exited with an error from `tovri -w` if Tovri quits
  unexpectedly or without saving waited edits, honored turning off **Restore
  windows and tabs on launch** while **Hot exit** is on, blocked closing or
  quitting during an active Replace in Files run, and normalized CRLF line
  endings across multi-file replacements.

## [0.6.1] - 2026-11-12

### Added

- **Filter and sort the Changes list.** Type in the filter box (press `/` in
  the list to jump to it) to narrow changed files by name or folder, filter by
  **All Changes**, **Tracked**, **Untracked**, **Staged**, **Unstaged**,
  **Modified** or **Deleted**, and sort by **Path**, **Name**, **Status** or
  **Lines Changed**. While filtered, section headers stage or unstage only the
  shown files (**Stage Shown** and **Unstage Shown**).

### Changed

- Closing the last tab (or running **Close All Tabs**) in a window with an
  open folder now keeps the window and Tovri open, while windows opened for
  separate files still close when **Quit when the last tab or window closes**
  is on.
- Faster Git refreshes in the **Changes** list: status and changes share a
  single `git status` pass, untracked file line counts are cached by file
  stamp, and filtered views skip unneeded `git diff` runs and untracked file
  reads.

## [0.6.0] - 2026-11-11

### Added

- **Reopen Closed Window** (⌥⇧⌘T) in the File menu brings back closed windows
  and their unsaved changes, even after opening another window.
- The `tovri` command line tool now accepts combined short flags such as
  `tovri -nw`, and piped input detects UTF-16 and legacy text encodings.

### Changed

- Background Git status, history and diff checks limit concurrent subprocesses,
  cache filter checks across bursts, and unstage plain files in batches.
- Recent file lookups avoid main-thread filesystem `stat` calls, and clicking
  near folded blocks in large files checks only visible folds.

### Fixed

- Background session saves for large unsaved files keep the previous backup on
  disk while throttled instead of dropping it until the next write window.
- **Invisible Characters** skips folded blocks instead of drawing hidden
  characters over the fold marker, and aligns with text rows when inline diff
  gaps are open above a line.
- Turning off **Line Numbers** keeps Git change markers visible in the narrow
  gutter and lets gutter clicks select lines instead of toggling invisible
  folds.
- Multi-paragraph HTML blocks in Markdown (such as `<details>` and centered
  `<div>` sections) stay open across blank lines, tables can follow a paragraph
  without a blank line, tab-indented list items keep their continuation indent,
  and the preview's code **Copy** button writes directly to the clipboard.
- Markdown preview preserves reading position inside HTML containers and around
  collapsed `<details>` sections.
- Installing the `tovri` command works when Tovri lives on a permanent volume
  under `/Volumes`, while still refusing mounted disk images and translocated
  copies.
- Sidebar **Refresh** and hidden-file setting changes reload expanded folders at
  every depth, not only the top two levels.
- **Format JSON** and **Minify JSON** preserve base indentation when full lines
  of an indented block are selected.
- **Smart Home** with Shift (`⇧⌘←`) preserves selection direction through
  subsequent Shift movements, and Shift-Up/Down keeps the original column
  while crossing short lines.
- Git Gutter and File History ignore non-blob objects (such as a path that used
  to be a directory) and skip oversized committed blobs.
- Git filter checks follow changes to included, global and system settings so
  background Git commands keep external filter programs disabled.
- Deleted recent files disappear after the background existence check.
- Overflowing tab bars clip off-strip accessibility frames away from window
  buttons and expose the **All tabs** overflow menu to VoiceOver.
- **Find in Files** escapes the editor's selection when Regular Expression is on
  and uses open documents' chosen languages for Whole Word matching.
- Custom shortcuts in **Settings → Key Bindings** take precedence over hidden
  alternate menu shortcuts, clearing a shortcut disables its hidden aliases,
  and **Help → Keyboard Shortcuts** merges alternate shortcuts onto a single row.

## [0.5.0] - 2026-11-09

### Added

- **Richer Markdown preview.** The Markdown preview now supports footnotes
  (`[^1]`), highlighted text (`==mark==`), superscript and subscript (`^sup^`
  and `~sub~`), definition lists, styled inline and block math (`$...$` and
  `$$...$$`), `[TOC]` tables of contents, structured YAML front matter,
  GitHub alerts with icons and custom titles, and a **Copy** button on code
  blocks.
- **Tab overflow menu.** When a window has more tabs than fit across the tab
  bar, a menu button at the right end of the bar lists all open tabs and jumps
  straight to any of them.

### Changed

- Overflowing tabs keep readable widths and middle-truncated titles, clip
  cleanly before the window edge and right-side buttons, and auto-scroll while
  dragging a tab near the edge of the bar.
- Opening a folder lays out the sidebar and window before first paint so the
  window appears without flickering.
- Saving large UTF-8 and UTF-16 files encodes in chunks to use less memory, and
  recent file checks run in the background so slow or unmounted volumes don't
  stall the interface.

### Fixed

- Large files using older text encodings preserve combining characters when
  saved, and GB 18030 text containing a BOM character no longer crashes saving.
- **Insert Line Before** keeps every caret in its new line when several carets
  start on the same line, including after Undo and Redo.
- Markdown tables of contents link to the rendered headings, including nested
  and underlined headings. Footnotes keep distinct links, correct numbering
  for nested references, and links back to every repeated reference.
- Save-time cleanups (trimming trailing spaces and adding a final newline) no
  longer change the open document when a save is cancelled or blocked.
- Changing the font weight in **Settings → Appearance** updates open
  documents right away.
- Indented code fences inside a Markdown code block no longer close the block
  early in the preview.
- **Undo Replace in Files** refreshes open clean tabs and sidebar Git status
  immediately.
- **Find in Files** notes in the results summary when files of 25 MB or more
  were skipped.

## [0.4.0] - 2026-11-02

### Added

- **Custom themes.** In **Settings → Appearance**, choose **New Theme…** to
  start from any theme and change its colors: the background, text, accent,
  selection and cursor, every kind of syntax color and, under **Interface
  colors**, the sidebar, tabs, gutter, find highlights and window blur. A
  preview shows your changes, and open windows follow along as you edit.
  Colors you don't set are worked out from the others. Your themes appear in
  **View → Theme**, the theme picker and the light and dark mode choices.
- A **Backup** settings pane. **Export…** saves your preferences, key
  bindings and custom themes to a file, and **Import…** brings them back,
  on the same Mac or another one.
- **Replace in Files** (⌥⇧⌘F) replaces text across a folder, with the same
  options as Find in Files. Tovri lists every match and asks before changing
  anything. Files open in Tovri change in the editor and stay unsaved, and
  **Find → Undo Replace in Files** puts back the files the last replace
  changed, except any you have edited since.
- **Compare with Saved**, **Compare with Clipboard** and **Compare with
  File…** in the File menu show the differences right in the editor, the same
  way Compare with Last Commit does, and Revert Change undoes single changes.
- **Local History.** Tovri keeps earlier versions of a file each time you
  save over it, up to 50 versions or 30 days per file, only on your Mac.
  **File → Local History…** compares the file with an earlier version, and
  **Restore This Version** brings it back as a change you can undo. **Clear
  Local History…** deletes them.
- The **Changes** list shows staged and unstaged changes separately.
  Right-click a file, or press Space and ⌘⌫, to stage, unstage or discard its
  changes, open them as a patch or reveal it in Finder, and use **Stage All**
  and **Unstage All** in the section headers. Discard Changes asks first and
  puts new files and a copy of changed files in the Trash. Files that use a
  Git filter, such as Git LFS, are left to Terminal.
- **Bookmarks.** ⌘F2 bookmarks a line, F2 and ⇧F2 go to the next and
  previous one, ⇧⌘F2 clears them, and **Goto → Bookmarks → Goto Bookmark…**
  lists them. Bookmarks stay on their lines as you edit and come back with
  your tabs.
- **Find in Selection** (⌥⌘L) in the find bar. It turns on by itself when you
  open the bar with several lines selected, and Replace All then changes only
  the selection.
- Tovri can save changes automatically a moment after you stop typing. Turn it
  on in **Settings → Files**; it only saves files that are already on disk.
- Vertical rulers can go at any column, and you can have several, such as
  "80, 120".
- Set the tab width and spaces or tabs for each language in **Settings →
  Editor**. A file's own indentation and a project's `.editorconfig` still
  come first.
- A font weight setting, and ligatures for fonts that have them, in
  **Settings → Appearance**.
- Regular expression replacements understand `\n` (new line), `\t` (tab)
  and `\\` (backslash).

### Changed

- **Word Wrap** is now ⌥⌘Z, so you can type Ω, ż and other Option-Z
  characters again.
- Changing the line ending in the status bar is now an unsaved change you can
  undo, instead of saving the file right away.
- Find in Files stops at the first 10,000 matches and says so, searches what's
  on screen in files with unsaved changes, and searches UTF-16 files.
- Whole Word finds searches that start or end with punctuation, such as
  `foo.` or `$name`, and follows each language's word characters.
- With several cursors, Shift and the arrow keys extend each selection in
  both directions, Up and Down keep each cursor's column, brackets, quotes and
  accented letters go to every cursor, and Undo brings back all the cursors.
- Delete Line, Move Line, Duplicate Line and cutting a line on a folded line
  act on the whole folded block, and moved or duplicated blocks stay folded.
- Goto Anything matches accented letters regardless of case or accents.
- Close All Tabs asks about one tab at a time across all columns, and Cancel
  stops it.
- Commands that can't do anything, such as Jump Back with no history, are
  greyed out.
- Saving keeps a file's hidden flag and updates every hard link to it, and
  Save All and saving when you quit trim whitespace and add the final newline
  the same way ⌘S does.
- Very large unsaved documents are backed up regularly while you work, not
  only when you quit.

### Fixed

- Choosing **Don't Save** really discards your changes. Reopening the file
  could bring the discarded edits back.
- Reopening Tovri could replace unsaved edits in one window with an older
  backup from a window you had closed. Both are now kept, and the older one
  opens as "(unsaved copy)".
- **Reopen with Encoding** threw away unsaved changes without asking.
- If a file changed on disk while Tovri was closed, saving your restored edits
  replaced the newer file without warning. Now Tovri asks.
- A file that disappeared and came back, such as when switching Git
  branches, showed as having unsaved changes.
- If another app removed a file's byte order mark or converted it to UTF-8,
  Tovri added the mark back or kept reading it in the old encoding.
- Save As and moving a file in the sidebar kept the old folder's
  `.editorconfig` settings, and an `.editorconfig` at the root of the disk
  never applied.
- Tovri could crash when a file it was reading was cut short by another
  program, as log rotation does.
- Switching to a layout with fewer columns could leave no tab selected, so
  ⌘W closed the window.
- Sidebar commands could act on the item you right-clicked earlier instead of
  the selected one, including Move to Trash.
- A very broad Find in Files search could freeze Tovri.
- Jump Back and Jump Forward broke after one of their files was closed.
- Folders opened through a symlink didn't update the sidebar or show Git
  colors, and symlinked folders inside a project couldn't be expanded.
- A theme previewed in the theme picker stayed on when you opened another
  palette.
- Excludes containing a slash, such as the default `vendor/bundle`, never
  matched.
- Dragging a tab quickly dropped it short of where you let go.
- Reopening a window with its sidebar hidden turned the sidebar on for new
  windows, and opening Find in Files and pressing Esc changed your find text.
- Syntax colors could go wrong further down a long file after Replace All or
  a multi-cursor edit followed by typing above it.
- Toggle Comment in CSS, HTML and XML broke code when whole lines were
  selected.
- Putting the caret at the end of a folded line unfolded it.
- Delete Line with several cursors left only one cursor.
- Format JSON rejected valid JSON with very large numbers, very deep nesting
  or lone `\u` escapes. Errors now say the line and column.
- Clicking a change marker on the last line of a file opened the wrong
  change.
- Files ignored only by your global Git ignore file, such as `.DS_Store`,
  showed as new in the sidebar and the Changes list.
- `tovri -w` waited forever over SSH or with a custom `TMPDIR`.

### Security

- A repository could make Git run one of its own programs through File
  History (signature checking), through filters with unusual names, through
  submodules, or by allowing a network transport. Tovri now turns all of these
  off in a way the repository can't override.
- A Markdown file could make an ordinary click load remote images. The
  button is now outside the document, and very large previews stop loading
  media after 256 MB.
- A symlink to a device such as `/dev/zero` in a repository could make the
  Changes list read forever.

## [0.3.0] - 2026-11-01

### Added

- **Compare with Last Commit** (⇧⌥⌘D) now shows the comparison in the editor
  itself: removed lines appear struck through above the lines that replaced
  them, and added or changed lines are tinted. You can keep editing; press ⎋
  to stop. A button for it appears in the tab bar when a file has changes.
  The old patch view is still there as **File → Show Changes as Patch**.
- The status bar shows how many files have uncommitted changes. Click it, or
  use **Changed Files** (⇧⌥⌘G), to list them with the lines each adds and
  removes; choosing one opens it at its first change.
- A **Git** settings pane. **Use Git** turns off everything Git-related, and
  the gutter changes, sidebar status and changed-file count can each be
  turned off on their own. A feature that's off runs no git commands at all.
  With Git off, **Find in Files** searches every file instead of skipping
  the ones Git ignores.
- **Changes and file history**, off until you turn it on in Settings → Git:
  - A **Changes** list in the sidebar, next to Files, with the lines each
    file adds and removes. Right-click a file to compare it or see its
    history.
  - **File History** (⇧⌥⌘H) lists the commits that changed the current file.
    Choose one to compare the file with that version in the editor, the same
    way Compare with Last Commit works. While comparing, the gutter markers,
    the change card, **Revert Change** and **Next/Previous Change** all work
    against that commit.
- The status bar shows the theme; click it to choose another.

### Changed

- Clicking a change marker opens a card in the editor instead of a popover.
  It shows the removed and the added lines with syntax colors, which change
  of how many it is, and buttons for the previous and next change, Revert
  and close.
- The sidebar's edge is easier to grab and highlights while you drag it.
  Double-click it to reset the sidebar's width.
- The palette shows what it's searching (files, commands, themes…) and its
  keys at the bottom.
- The cursor position moved to the right side of the status bar.
- Tovri runs git less often: it no longer reloads each open file's committed
  version every time the window is focused unless a commit was made, and the
  status bar no longer looks up the branch on every cursor move.

### Fixed

- Change markers, sidebar colors and other Git information could
  occasionally take 30 seconds to appear: Tovri sometimes missed that a git
  command had finished and waited for its time limit.
- The palette's search field never showed its placeholder text.

## [0.2.1] - 2026-11-01

### Changed

- **Close Folder** has a keyboard shortcut: ⌃⌘W.

### Fixed

- The closed-folder bug still happened across restarts: close a folder
  window, quit Tovri, relaunch it and open a single file, and the closed
  window came back along with the file. Now a window you closed before
  quitting only comes back if it has unsaved changes.
- The popover for a Git change (click a marker in the gutter) had no
  padding and cut off its title, and **Next Change** and **Previous Change**
  stepped from the text cursor instead of the change shown in the popover.
- **Find in Files** did nothing when the regular expression was invalid,
  the folder didn't exist or the search text was empty. It now explains
  what's wrong.
- Clicking the padding of an overlay panel such as **Find in Files** closed
  the panel, and panels drifted off center when the window was resized.
- ⌘W closed the tab behind **Find in Files** while the panel was open. It
  now closes the panel.
- The find bar lost focus when you clicked its buttons, didn't search again
  when you pressed ⌘E with the bar open, and clipped the "N of M" count.
- The command palette listed some commands twice, offered commands that
  can't run right now, and showed an empty list instead of "No matches".
- A long branch name or commit message in the status bar overlapped the
  items on the right instead of being truncated.
- When Tovri saves files in the background, for example because it lost
  focus, a file that can't be saved no longer opens a dialog per file. A
  short message appears in the window instead.
- The completion list could extend past the edge of the screen.
- Several menu items stayed clickable when they can't do anything, such as
  **Close Other Tabs** with a single tab open.

## [0.2.0] - 2026-11-01

### Changed

- **Find in Files** skips files that Git ignores (`.gitignore` and your
  global ignore file) when it searches a Git repository, as well as the
  folders listed in **Settings → Files**.
- **Title Case** capitalizes the first letter of each word and leaves the
  rest alone, so `NASA` and `McDonald` keep their capitals.
- `tovri file:12` only reads `:12` as a line number when `file` exists.
  Otherwise it creates a new file with exactly the name you typed, the same
  rule `tovri file:12:3` already followed.

### Fixed

- **View → Sidebar** was greyed out, so the sidebar couldn't be shown or
  hidden from the menu or with ⌘B. **Next Tab** and **Previous Tab** had the
  same problem.
- Opening a file from Finder or with `tovri` while no window is open no
  longer brings back the folder of the window you closed. That window still
  comes back if it has unsaved changes.
- With hot exit on, unsaved changes in a closed window are no longer lost
  when you open another window before quitting.
- **Save As** now trims trailing whitespace and adds the final newline when
  your settings or the destination folder's `.editorconfig` ask for it, and
  offers to save as UTF-8 when the text doesn't fit the file's encoding,
  like **Save** does.
- Read-only tabs, such as Find Results and Git changes, no longer offer
  editing commands like Sort Lines, the case commands or Trim Trailing
  Whitespace in the menus. **Convert Indentation** no longer changes the
  tab's indentation setting there.
- A Git command that hangs, for example on a stalled network volume, is
  stopped after 30 seconds instead of waiting forever.
- Deleting or moving a folder's `.git` now removes its Git markers, instead
  of keeping them until Tovri restarts.
- **Snake Case** no longer doubles underscores ("Hello World" gave
  `hello__world`) and keeps acronyms together (`parseHTTPResponse` becomes
  `parse_http_response`). **Camel Case** keeps the word breaks of names that
  are already camel or Pascal case (`FooBar` becomes `fooBar`, not `foobar`).
  Both keep each line's indentation.
- **Revert to Saved** asks before throwing away unsaved changes, since they
  can't be undone afterwards.
- The sidebar's Git markers are right for files renamed in the work tree
  (`git add -N`) or copied, instead of showing a stray entry for the old name.
- `tovri -- -file.txt` opens a file whose name starts with a dash.
## [0.1.0] - 2026-11-01

The first public release. Tovri is a fast, lightweight editor for reading
code and making quick edits on a Mac, including reviewing what an AI coding
agent just changed.

### Fast and light

- Huge files open instantly. A 93 MB file with 2 million lines opens and is
  highlighted in about a quarter of a second, because Tovri only lays out
  what is on screen.
- An empty window uses about 45 MB of memory.
- Syntax highlighting for 128 languages, including JavaScript and CSS inside
  HTML, Vue and Svelte, and code blocks in Markdown. Highlighting keeps up
  as you type.
- 15 themes, led by Tovri Dark, a translucent window with calm colors. Tovri
  can switch between a light and a dark theme with the system.

### Editing

- Multiple cursors: ⌘-click, ⌘D for the next occurrence, ⌃⌘G for all of
  them, ⇧⌘L to split a selection into lines, and ⌥-drag for a column.
- Brackets and quotes close themselves, and indentation follows the code.
- Duplicate, delete, move, join, sort and reverse lines, toggle comments and
  change case, from the Edit menu or the keyboard.
- Word completion, code folding, and copy or cut of the whole line when
  nothing is selected.
- Format and minify JSON without reordering its keys.
- Spell checking and a live word count for Markdown and plain text.

### Finding your way

- Goto Anything (⌘P) finds files by a few letters of their name, and jumps
  to a line or symbol with `file:line` and `file@symbol`.
- The command palette (⇧⌘P) runs any menu command, and picks syntaxes and
  themes.
- Goto Symbol in the file (⌘R) or the whole project (⇧⌘R), and Goto
  Definition (F12).
- Find and replace with regular expressions stays smooth on huge files, and
  Find in Files (⇧⌘F) searches a whole folder on every core.

### Reviewing changes

- Markers in the gutter show what changed since the last commit. Click one
  to see the original text or revert it, and step through changes with ⌥F5
  and ⇧⌥F5.
- Compare with Last Commit (⇧⌥⌘D) shows a diff of the file, unsaved edits
  included.
- Changed Files (⇧⌥⌘G) lists every file with uncommitted changes, so you can
  review what a coding agent touched.
- With the cursor at the end of a file that grows, such as a log or an
  agent's output, Tovri follows the new lines.

### Markdown

- A rendered preview in place of the source (⇧⌘V) or side by side (⌥⌘V),
  with tables, task lists, alerts and highlighted code as on GitHub.
- Links to other files open them in Tovri, and local images show in place.
- Scripts in Markdown files never run, and remote images load only when you
  ask.

### Files and windows

- Tabs, layouts with up to three columns or two rows, and a sidebar file
  tree that updates as files change.
- A minimap, indent guides, word wrap, and a status bar for the line,
  indentation, encoding, line endings and syntax.
- Common text encodings and Windows, Unix and classic Mac line endings, kept
  as they were when you save.
- Files changed by other apps reload on their own, and Tovri asks before it
  replaces unsaved edits. Saving keeps permissions, Finder tags and other
  file details.
- `.editorconfig` files set indentation, trailing whitespace and the final
  newline.
- Images, PDFs, media and office documents open in Quick Look. Press Space
  in the sidebar to preview any file, or drop files and folders on the
  window to open them.
- Print with syntax colors, or print the rendered Markdown.
- Windows, tabs and unsaved changes are still there after you quit.
- Every shortcut can be changed in **Settings → Key Bindings**.

### Mac app

- The `tovri` command opens files, folders and piped text from Terminal, and
  can wait while you write a commit message.
- Tovri can become the default editor for code and config files in one step.
- Automatic updates with release notes, which you can turn off in
  **Settings → Updates**.
- VoiceOver reads tabs, the status bar, the sidebar's Git status and the
  empty editor's shortcuts and recent files.

[Unreleased]: https://github.com/rahatsagor/Tovri/compare/v0.8.1...HEAD
[0.8.1]: https://github.com/rahatsagor/Tovri/compare/v0.7.1...v0.8.1
[0.7.1]: https://github.com/rahatsagor/Tovri/compare/v0.7.0...v0.7.1
[0.7.0]: https://github.com/rahatsagor/Tovri/compare/v0.6.3...v0.7.0
[0.6.3]: https://github.com/rahatsagor/Tovri/compare/v0.6.2...v0.6.3
[0.6.2]: https://github.com/rahatsagor/Tovri/compare/v0.6.1...v0.6.2
[0.6.1]: https://github.com/rahatsagor/Tovri/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/rahatsagor/Tovri/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/rahatsagor/Tovri/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/rahatsagor/Tovri/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/rahatsagor/Tovri/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/rahatsagor/Tovri/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/rahatsagor/Tovri/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/rahatsagor/Tovri/releases/tag/v0.1.0
