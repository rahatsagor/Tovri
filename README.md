<div align="center">

<img src="Resources/AppIcon.svg" width="88" height="88" alt="" />

# Tovri

**A native Mac editor for code, Markdown, and plain text.**

[**Download for Mac**](https://github.com/rahatsagor/Tovri/releases/latest/download/Tovri.dmg) · [Live demo](https://tovri.rsapplication.com) · [Changelog](CHANGELOG.md)

<sub>Apple silicon · macOS 14 or later · Free and open source</sub>

</div>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/tovri-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/tovri-light.png">
  <img src="docs/images/tovri-dark.png" width="100%" alt="Tovri editing Trail.swift with a project sidebar, three open tabs, syntax highlighting, and a minimap">
</picture>
</p>

Jump to a function and see what changed since the last commit. Open a long draft and pick up where you left off, even after the text rewraps. Tovri uses the macOS text system and keeps your work on your Mac. No account or telemetry.

[Install](#install) · [Editor guide](#editor-guide) · [Git](#review-changes) · [Terminal](#command-line) · [Recovery](#recover-your-work) · [Troubleshooting](#troubleshooting)

## Install

[Download Tovri.dmg](https://github.com/rahatsagor/Tovri/releases/latest/download/Tovri.dmg) and drag **Tovri** into **Applications**, or install with Homebrew.

```sh
brew install --cask rahatsagor/tap/tovri
```

> [!NOTE]
> Tovri is self-signed and isn't notarized by Apple. If macOS blocks the first
> launch, confirm you downloaded the [official release](https://github.com/rahatsagor/Tovri/releases/latest)
> before choosing **System Settings → Privacy & Security → Open Anyway**.

Use **Tovri → Check for Updates…** for future releases.

<details>
<summary><strong>Requirements and default file types</strong></summary>

Tovri runs on Apple silicon with macOS 14 Sonoma or later. Git features use
the Git installed on your Mac. Install it with `xcode-select --install` or
`brew install git` if needed.

Choose **Tovri → Make Tovri the Default Editor…** to open source code,
configuration files, and plain text (178 extensions) in Tovri. HTML, SVG, CSV, and property
lists keep their current apps. To change one file type, use **Get Info**
in Finder. **Settings → Files** shows which types already open in Tovri.

</details>

## Editor guide

### Navigate a project

Press **⌘P** and type a few letters of a filename. Add a line number
(`Trail.swift:20`), a column (`Trail.swift:20:7`), or a symbol
(`Trail.swift@nearbyLoops`) to land directly on it.

- **⌘R** lists symbols in the current file. **⇧⌘R** searches the project.
- **⇧⌘F** searches a folder. Narrow the results with patterns like `*.swift` or `src/**`.
- **⌥⇧⌘F** previews replacements across files. **Undo Replace in Files** reverses the batch.
- **⇧⌘P** opens the command palette. **⇧⌘K** shows your current shortcuts.

### Read large files and edit code

Tovri prioritizes the visible text when opening large logs and long wrapped
paragraphs. A growing log can follow new lines as they arrive. When reopening
a very long paragraph, you can start typing at the saved caret while the
full editor loads.

**Colors for 128 languages** help distinguish comments, strings, and keywords.
Use multiple cursors for repeated edits, select columns, fold code, or split
the window to keep two files in view. Format or minify JSON while preserving
key order. Tovri keeps the file's encoding, line endings, and permissions when saving.

### Write and preview Markdown

Press **⌥⌘V** to see the source and preview side by side, or **⇧⌘V**
to preview in place. The preview supports tables, task lists, footnotes,
math, and highlighted code blocks. Remote images stay blocked until you
allow them. [How Tovri handles untrusted files](SECURITY.md)

For prose, **Settings → Editor** lets you highlight other occurrences of the
word under the caret, check spelling, and choose a line-ending marker
(`¬`, `↵`, `¶`, or none). Smart quotes and smart dashes are optional for
plain text and stay off in code and Markdown.

<details>
<summary><strong>Customize zoom, themes, and keyboard shortcuts</strong></summary>

Pinch to zoom around the pointer. **⌘0** resets the font size.

Choose from 15 themes that can follow the system appearance. To import a VS Code
theme, open **Settings → Appearance → New Theme → Import VS Code Theme**.
Choose a local `.json` or `.jsonc` file, or pick a theme from a `.vsix`
package. Tovri reads the colors without installing the extension.

The color file must be standalone, include `editor.background`, and be at
most 4 MB. Tovri maps common interface colors and syntax scopes. Preview
the result and adjust any colors before saving.

In **Settings → Key Bindings**, search for a command, click its shortcut,
and press new keys. Escape cancels and Delete clears the binding.

</details>

## Review changes

Click a gutter marker to inspect or revert a change. **Compare with Last
Commit** (⇧⌥⌘D) shows removed lines alongside the current text.

- **Git → Changes** lists changed files. Filter by status, sort by lines changed, and stage or unstage files.
- **Git → History** shows the commit graph. Open a commit to read its message and review each file inline, side by side, or as a patch.
- **File History** (⇧⌥⌘H) compares the open file with an earlier commit. Click the branch in the status bar to switch or create branches.

Outside a repository, compare a file with its saved version, Local History,
the clipboard, or another file. **File → Restore This Version** applies the
compared text as one undoable edit.

## Command line

Choose **Tovri → Install “tovri” Command…** and open a new Terminal window.

```sh
tovri .                       # Open the current folder
tovri Trail.swift Guide.md    # Open two files
tovri Trail.swift:20:7        # Jump to line 20, column 7
tovri -n notes.txt            # Open in a new window
git diff | tovri              # Read piped text in a tab
```

<details>
<summary><strong>Use Tovri as a Git editor or open a new file</strong></summary>

Use `tovri -w` when another tool needs to wait for the tab to close.
To set it as your global Git editor, run the following command.

```sh
git config --global core.editor "tovri -w"
```

A path that doesn't exist opens as a new, unsaved document.
Use `tovri -g new-file.ts:10:4` to interpret a location on a new path.
Combine `-n` and `-w` to wait for a new window's tab to close.

</details>

## Recover your work

**If a document stalls startup, hold Option while launching Tovri.**
Then choose **File → Reopen Closed Window** to recover one window at a time.
Tovri also holds windows back if the previous launch stopped during restoration.

<details>
<summary><strong>What happens when Hot Exit is off?</strong></summary>

Use **File → Reopen Closed Window** to recover drafts from windows closed
while Hot Exit was on. Tovri keeps the existing backup until you save or
discard the draft. New edits made with Hot Exit off aren't added to that backup.

</details>

<details>
<summary><strong>What if a backup is missing or damaged?</strong></summary>

Tovri opens the saved file or a blank untitled tab and keeps the recovery
entry. When the original backup becomes available, use **File → Reopen
Closed Window** to retry. If you've edited the file independently, recovery
opens the backup as a separate document. Checksums can detect damage but
can't reconstruct missing text.

</details>

## Troubleshooting

<details>
<summary><strong>Terminal can't find the tovri command</strong></summary>

Check **Settings → Files** to see whether the command is installed. Open a
new Terminal window and check that `echo $PATH` includes the installation
directory, either `/opt/homebrew/bin` or `/usr/local/bin`.

</details>

<details>
<summary><strong>Git changes are missing</strong></summary>

Check that the file belongs to a Git repository and that `git --version`
works. In **Settings → Git**, enable **Use Git** and **Changes in the editor**.
For the sidebar and branch controls, enable **Git tab, file history and branches**.

</details>

<details>
<summary><strong>macOS keeps asking for folder access</strong></summary>

Review Tovri's permissions in **System Settings → Privacy & Security →
Files and Folders**. Keep the app in Applications so you're opening the
same copy each time.

</details>

<details>
<summary><strong>Typing or scrolling feels slow</strong></summary>

Quit Tovri and start it with timing logs enabled.

```sh
open --env TOVRI_PERF=1 --stderr /tmp/tovri.log -a Tovri
```

Repeat the slow action, quit, and review `/tmp/tovri.log` for private
information before attaching it to a report.

</details>

[Report a bug or request a feature](https://github.com/rahatsagor/Tovri/issues/new/choose)
with your Tovri and macOS versions. [Report security issues privately](SECURITY.md#reporting-a-vulnerability).

## Build from source

On an Apple silicon Mac with Xcode 16 or later, run these commands from the repository root.

```sh
make dev    # Build Tovri Dev with separate preferences and sessions
make test   # Run Swift tests
make check  # Run release tooling checks and Swift tests
```

See [Contributing](CONTRIBUTING.md) for the project layout, build tools, signing, and release process.

---

**Tovri** (pronounced **TOV-ree**) is a coined name. © 2026 Tovri · [AGPL-3.0](LICENSE) · [Website](https://tovri.rsapplication.com)
