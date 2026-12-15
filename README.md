<div align="center">

<img src="Resources/AppIcon.svg" width="112" height="112" alt="Tovri app icon" />

# Tovri

### Open anything. Read it fast. Fix it quickly.

A fast, lightweight, native code and text editor for your Mac.<br />
Made for reading code and quick edits, including reviewing what an AI coding
agent just changed.<br />
**Opens huge files instantly. No account. No telemetry.**

<br />

<a href="https://github.com/rahatsagor/Tovri/releases/latest/download/Tovri.dmg"><img src="https://img.shields.io/badge/Download_for_Mac-242424?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac" height="36" /></a>

<sub>Or try a live Tovri window at <a href="https://tovri.rsapplication.com"><strong>tovri.rsapplication.com</strong></a></sub>

<br />

[![Latest release](https://img.shields.io/github/v/release/rahatsagor/Tovri?style=flat-square&label=release&color=242424)](https://github.com/rahatsagor/Tovri/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-1f1f1f?style=flat-square&logo=apple)](#requirements)
[![Apple silicon](https://img.shields.io/badge/Apple%20silicon-native-1f1f1f?style=flat-square)](#requirements)
[![AGPL-3.0 License](https://img.shields.io/badge/license-AGPL--3.0-1f1f1f?style=flat-square)](LICENSE)
[![Website](https://img.shields.io/badge/website-tovri.rsapplication.com-1f1f1f?style=flat-square)](https://tovri.rsapplication.com)

<br />

<!-- Hero screenshot: a Tovri window with the sidebar, a highlighted file and gutter change markers. -->

</div>

<br />

Tovri isn't an IDE, and it doesn't try to be one. It's the editor you reach
for to look inside a file, follow some code, check what changed and fix a
line or two. It's built on the macOS text system with its own syntax engine,
so it starts in a blink, stays light, and feels like a Mac app because it is
one. You don't need to be a developer to use it: if you can use TextEdit, you
can use Tovri.

<table>
<tr>
<td width="33%" align="center" valign="top">

**1. Open a file or folder**<br />
<sub>Drop it on the window, use Finder or type <code>tovri .</code> in Terminal.</sub>

</td>
<td width="33%" align="center" valign="top">

**2. Read and review**<br />
<sub>Colors for 128 languages, every change since the last commit marked, and the repository's history.</sub>

</td>
<td width="33%" align="center" valign="top">

**3. Make the edit**<br />
<sub>Save, and Tovri keeps the file's encoding, line endings and permissions.</sub>

</td>
</tr>
</table>

## Everything you need for reading and quick edits

<table>
<tr>
<td width="50%" valign="top">

#### Fast, even on huge files
A 93 MB log with 2 million lines opens and is highlighted in about a quarter
of a second. Tovri lays out only what's on screen, and an empty window uses
under 50 MB of memory.

</td>
<td width="50%" valign="top">

#### Review what changed
Gutter markers show every change since the last commit, keeping moved code
aligned cleanly. Click one to see the removed and added lines or revert them.
**Compare with Last Commit** (⇧⌥⌘D) shows removed lines right in the editor,
and the status bar counts changed files: click it to list them with the lines
each one adds and removes. Ideal for checking what a coding agent touched.
The sidebar has a **Git** tab. Its Changes list lets you filter, sort, stage,
unstage and discard. Its History shows the commit graph and searches commits;
click a commit, or move through them with the arrow keys, to open it in a tab
with its message and every changed file as its own section. Files start
collapsed: click a file, or choose Expand All, to see its changes in one
column or side by side. Switch the tab to Patch to read the raw patch, with
each file clearly marked. You can also open a file's changes marked inline, as
a patch or as it was. **File History** (⇧⌥⌘H) compares a file with any earlier
commit. Click the branch in the status bar, or choose **Go → Switch Branch…**,
to switch to another branch or create one. Every Git feature can be turned off
in **Settings → Git**. You can also compare a file with its saved version,
Local History, the clipboard or another file, and use **File → Restore This
Version** to bring a compared version back as one undoable edit.

</td>
</tr>
<tr>
<td valign="top">

#### Find your way
**Goto Anything** (⌘P) opens files from a few letters of their name and jumps
straight to a location or symbol with `file:line:column` and `file@symbol`.
The command palette (⇧⌘P) runs any command, and Goto Symbol (⌘R), Goto Symbol
in Project (⇧⌘R) and Goto Definition (F12) jump straight to the code you need.
Find in Files (⇧⌘F) searches a whole folder on every core with glob and folder
filters (`*.swift`, `src/**`, `{ts,tsx}`, `tests/`), Replace in Files (⌥⇧⌘F)
previews every match before changing anything (with **Undo Replace in
Files**), and bookmarks (⌘F2) mark lines to come back to.

</td>
<td valign="top">

#### Edit quickly
Multiple cursors, column selection, line commands, comments, case changes,
sorting, word completion and code folding. Brackets and quotes close
themselves, and JSON formats or minifies without reordering its keys.

</td>
</tr>
<tr>
<td valign="top">

#### Markdown, rendered
Preview a document in place (⇧⌘V) or side by side (⌥⌘V), with tables, task
lists, alerts, footnotes, math, highlights, tables of contents, YAML front
matter and highlighted code with a **Copy** button. Scripts never run, and
remote images load only when you ask.

</td>
<td valign="top">

#### Made for the Mac
15 themes that can follow light and dark mode, plus your own made in Settings,
tabs with an overflow menu and seamless split layouts, a minimap, Quick Look
for images, PDFs and documents, printing, `.editorconfig` support, settings
backup and restore, and spell checking for prose.

</td>
</tr>
<tr>
<td valign="top">

#### Never lose your work
Windows, tabs and unsaved changes are still there after you quit, and
**Reopen Closed Tab** (⇧⌘T) or **Reopen Closed Window** (⌥⇧⌘T) brings closed
work back. Files changed by other apps reload on their own, and Tovri asks
before replacing your edits. Optional auto-save writes changes as you pause,
Local History keeps earlier saved versions, and a growing log follows its new
lines.

</td>
<td valign="top">

#### Safe with any folder
Opening a file, previewing it or showing a repository's changes and history
never runs code from it. Switching branches only happens when you ask, and is
refused if it would replace your work. No accounts, no analytics; the only
outside connection is the update check. Read [SECURITY.md](SECURITY.md) for
the details.

</td>
</tr>
</table>

The [changelog](CHANGELOG.md) lists everything Tovri can do, release by
release.

## Writing in Tovri

In **Settings → Editor**, you can turn on smart quotes and smart dashes for plain
text. These use macOS substitutions and stay off in code and Markdown.

To see where else a word appears, enable **Highlight other occurrences
of the word at the caret** in Editor settings.

With **Invisible characters** on, choose `¬`, `↵` or `¶` for line endings
or hide them. The marks aren't part of your file.

Pinch in the editor to change the font size across windows. The text under
the pointer stays in view as lines rewrap. Press **⌘0** to reset the size.
You can turn off pinch zoom in Editor settings.

## Importing a theme

To try a VS Code color theme, choose **Settings → Appearance → New Theme →
Import VS Code Theme**. Open a `.json` or `.jsonc` theme, or choose a
variant from a local `.vsix` package. Tovri reads the package's theme list
and the color file you choose, without installing or running the extension.
Preview and adjust the colors before saving. The color file must be
standalone, include `editor.background` and be no larger than 4 MB. Tovri
maps common interface colors and syntax scopes; it doesn't follow theme
includes or reproduce every VS Code scope.

## What does Tovri mean?

Tovri (pronounced **TOV-ree**) is a coined name, not an acronym. We wanted
something short, light and easy to remember, like the editor itself.

## Requirements

- A Mac with Apple silicon, running macOS 14 Sonoma or later.
- For the Git features, Git itself: the Xcode Command Line Tools
  (`xcode-select --install`) or Homebrew's `git`.

## Install

**With Homebrew**

```sh
brew install --cask rahatsagor/tap/tovri
```

**Or download it**

1. Download [Tovri.dmg](https://github.com/rahatsagor/Tovri/releases/latest/download/Tovri.dmg)
   and drag Tovri into Applications.
2. Tovri is free and open source, and it isn't notarized by Apple yet, so
   macOS asks you to confirm the first time it opens. Run this once in
   Terminal:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Tovri.app
   ```

   Or open Tovri, then go to **System Settings → Privacy & Security** and
   click **Open Anyway**.
3. Open Tovri from Applications.

You only do this once. Updates install from inside the app (**Tovri → Check
for Updates…**), and Homebrew skips this step for you.

## Command line

Choose **Tovri → Install “tovri” Command…** (or **Settings → Files**). Tovri
links the command into `/opt/homebrew/bin` or `/usr/local/bin`; when that
needs administrator rights, it copies the one-line `sudo` command for you.
The same places offer to uninstall it. Then:

```sh
tovri file.swift other.md   # open files
tovri ~/Projects/app        # open a folder
tovri src/main.go:42:7      # open at line 42, column 7
tovri -g new-file.ts:10:4   # open path:line:column even before the file exists
tovri new-file.ts           # a path that doesn't exist opens as a new, unsaved file
tovri -n notes.txt          # open in a new window (-nw also waits until closed)
git diff | tovri            # piped text opens in a new tab (or: tovri -)
git config --global core.editor "tovri -w"   # -w waits until the tab is closed
```

## Default editor

Tovri registers as an editor for source code, config and text files (178
extensions). To make it the default, choose **Tovri → Make Tovri the Default
Editor…** or use **Settings → Files**, which also shows how many code file
types already open in Tovri. HTML, SVG, CSV and property lists keep their
current apps. You can still change individual types in Finder's Get Info.

## Keyboard shortcuts

**Help → Keyboard Shortcuts** (⇧⌘K) lists every shortcut, generated from the
current menus. Every menu command can be rebound in **Settings → Key
Bindings**: search, click a shortcut and press the new keys (Esc cancels, ⌫
removes it). Conflicts are flagged, and each binding can be reset.

## Troubleshooting

**Tovri freezes while reopening a document.** Hold **Option** while starting
Tovri to leave the previous windows closed. Use **File → Reopen Closed
Window** to choose which window to recover first. Leave a problematic
window closed while recovering the others. Tovri also holds windows back
automatically if the previous launch stopped during the first few seconds
of restoration.

**I turned off Hot Exit and session restoration.** Use **File → Reopen
Closed Window** to recover drafts from windows you closed with Hot Exit
on. Tovri keeps the existing backup until you save or discard the draft.
With Hot Exit off, new edits aren't added to that backup.

**Tovri couldn't read a backup.** If a backup is missing or fails its
integrity check, Tovri opens the saved file or a blank untitled tab and
keeps the recovery entry. Once the original backup is available again,
use **File → Reopen Closed Window** to retry. The check detects damage;
it can't reconstruct missing text on its own.

<details>
<summary><strong>"Apple could not verify Tovri is free of malware"</strong></summary>
<br />

Tovri isn't notarized by Apple, so macOS asks once. Run
`xattr -dr com.apple.quarantine /Applications/Tovri.app` in Terminal, or open
**System Settings → Privacy & Security** and click **Open Anyway**. If macOS
says Tovri "is damaged and can't be opened", the same command fixes it.

</details>

<details>
<summary><strong>The <code>tovri</code> command isn't found</strong></summary>
<br />

Install it from **Tovri → Install “tovri” Command…**. If Terminal still says
`command not found`, open a new Terminal window, and check that your `PATH`
includes `/opt/homebrew/bin` or `/usr/local/bin` (`echo $PATH`).

</details>

<details>
<summary><strong>Changes since the last commit aren't marked</strong></summary>
<br />

Tovri uses the Git installed on your Mac. Install the Xcode Command Line
Tools with `xcode-select --install`, or `brew install git`. Check that
**Settings → Git → Use Git** and **Changes in the editor** are on, and that
the file is inside a Git repository. For the Git tab, History and switching
branches, turn on **Git tab, file history and branches** there too.

</details>

<details>
<summary><strong>macOS keeps asking for access to a folder</strong></summary>
<br />

macOS asks before an app reads your Desktop, Documents, Downloads or an
external drive, and remembers the answer for that copy of the app. If you
declined once, allow Tovri in **System Settings → Privacy & Security → Files
and Folders**.

</details>

<details>
<summary><strong>Typing or scrolling feels slow</strong></summary>
<br />

That's a bug worth reporting. Quit Tovri, then run:

```sh
open --env TOVRI_PERF=1 --stderr /tmp/tovri.log -a Tovri
```

Repeat what felt slow, quit, and attach `/tmp/tovri.log` to an
[issue](https://github.com/rahatsagor/Tovri/issues/new/choose). It has
timings, not the contents of your files.

</details>

<details>
<summary><strong>Something else</strong></summary>
<br />

Please [open an issue](https://github.com/rahatsagor/Tovri/issues/new/choose)
with your Tovri version (**Tovri → About Tovri**), your macOS version, and
what happened. **Help → Report an Issue** opens the same page.

</details>

## Build from source

You need Xcode 16 or later on an Apple silicon Mac.

```sh
make            # build/Release/Tovri.app
make run        # build and open it
make test       # run the tests
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers the project layout, architecture,
signing and development workflow. Bug reports, ideas and pull requests are
welcome.

## License

© 2026 Tovri. Free and open source under the
[GNU Affero General Public License v3.0](LICENSE). You may use, study, share
and modify Tovri, but anything you distribute or offer to others that is
based on it must be released under the same license, with its full source
code.

<div align="center">
<br />
<img src="Resources/AppIcon.svg" width="40" height="40" alt="" />
<br />
<a href="https://tovri.rsapplication.com"><strong>tovri.rsapplication.com</strong></a>
·
<a href="https://github.com/rahatsagor/Tovri"><strong>github.com/rahatsagor/Tovri</strong></a>
</div>
