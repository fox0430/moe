#[###################### GNU General Public License 3.0 ######################]#
#                                                                              #
#  Copyright (C) 2017─2026 Shuhei Nogawa                                       #
#                                                                              #
#  This program is free software: you can redistribute it and/or modify        #
#  it under the terms of the GNU General Public License as published by        #
#  the Free Software Foundation, either version 3 of the License, or           #
#  (at your option) any later version.                                         #
#                                                                              #
#  This program is distributed in the hope that it will be useful,             #
#  but WITHOUT ANY WARRANTY; without even the implied warranty of              #
#  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the               #
#  GNU General Public License for more details.                                #
#                                                                              #
#  You should have received a copy of the GNU General Public License           #
#  along with this program.  If not, see <https://www.gnu.org/licenses/>.      #
#                                                                              #
#[############################################################################]#

import std/[unittest, sequtils, strutils, sugar, tables]
from std/unicode import runeLen
import
  ../src/moepkg/
    [help_viewer, help_generator, help_description, buffer, color, highlight]
import pkg/celina

proc texts(state: HelpViewerState): seq[string] =
  state.items.mapIt(it.text)

suite "HelpViewer - State creation":
  test "newHelpViewerState creates state with lines":
    let state = newHelpViewerState()

    check state.items.len > 0

  test "lineCount returns correct count":
    let state = newHelpViewerState()

    check state.lineCount == state.items.len
    check state.lineCount > 0

  test "lines.len matches rendered buffer.len":
    # `{` and `}` read `state.items` by the lines of the buffer.
    let state = newHelpViewerState()
    let buf = state.createHelpTextBuffer()

    check state.items.len == buf.len

  test "last line is non-empty":
    let state = newHelpViewerState()

    check state.items.len > 0
    check state.texts[^1].len > 0

  test "no help line spans rows":
    check HelpLines.allIt('\n' notin it.text)

  test "a help line with a newline in it is refused":
    expect AssertionDefect:
      discard textLine("a\nb")
    expect AssertionDefect:
      discard section("a\nb")
    expect AssertionDefect:
      discard subsection("a\nb")
    expect AssertionDefect:
      discard entryLine(0, "k", 1, "a\nb")

  test "prose splits its text into one line per row":
    check prose("a\nb\n").mapIt(it.text) == @["a", "b"]

  test "withoutTrailingBlanks drops only the blanks at the end":
    let lines = @[textLine(""), textLine("a"), textLine(""), textLine("")]
    check lines.withoutTrailingBlanks.mapIt(it.text) == @["", "a"]
    check @[textLine("")].withoutTrailingBlanks.len == 0

suite "HelpViewer - Highlight":
  proc colorsOf(items: seq[HelpLine]): seq[seq[EditorColorPairIndex]] =
    ## Color of each column of each rendered line.
    let buf = HelpViewerState(items: items).createHelpTextBuffer()
    for row in 0 ..< buf.len:
      var cols: seq[EditorColorPairIndex]
      for col in 0 ..< buf.getLine(row).runeLen:
        cols.add buf.highlight.getColorPair(row, col)
      result.add cols

  const
    K = EditorColorPairIndex.keyword
    D = EditorColorPairIndex.default
    H = EditorColorPairIndex.helpViewerSectionHeader

  test "a section heading is colored as a whole, after the margin":
    check colorsOf(@[section("Exit"), subsection("Sub")]) ==
      @[@[D] & H.repeat(6), @[D] & H.repeat(6)]

  test "the key column of an entry is a keyword":
    check colorsOf(@[entryLine(0, "gg", 2, "Top")]) ==
      @[@[D] & K.repeat(2) & D.repeat(6)]

  test "a key ending in a dash stays in the key column":
    check colorsOf(@[entryLine(0, "Ctrl-w -", 8, "Down")]) ==
      @[@[D] & K.repeat(8) & D.repeat(7)]

  test "an indented key is colored from its first character":
    check colorsOf(@[entryLine(2, "a, j", 4, "Keys")]) ==
      @[D.repeat(3) & K.repeat(4) & D.repeat(7)]

  test "a # key is an entry, not a heading":
    check colorsOf(@[entryLine(0, "#", 2, "Back")]) == @[@[D, K] & D.repeat(8)]

  test "prose with a dash in it stays plain":
    check colorsOf(@[textLine("Note - see :help")]) == @[D.repeat(17)]

  test "columns count characters, not bytes":
    check colorsOf(@[entryLine(0, "é", 1, "ü")]) == @[@[D, K] & D.repeat(4)]

  test "colors leave the background to the theme":
    # A background taken from the theme now would outlive a theme change.
    let buf = HelpViewerState(items: @[section("Exit")]).createHelpTextBuffer()
    for seg in buf.highlight.colorSegments:
      check seg.style.bg.kind == Default

  test "segments tile every line in order":
    # The lookup takes the last segment starting at or before a column, so a
    # gap would take the color before it.
    let buf = newHelpViewerState().createHelpTextBuffer()
    var nextColumn: Table[int, int]
    for seg in buf.highlight.colorSegments:
      check seg.firstRow == seg.lastRow
      check seg.firstColumn == nextColumn.getOrDefault(seg.firstRow, 0)
      nextColumn[seg.firstRow] = seg.lastColumn + 1
    for row in 0 ..< buf.len:
      check nextColumn.getOrDefault(row, 0) == buf.getLine(row).runeLen

  test "the help buffer has no line numbers, as Vim's help window":
    check newHelpViewerState().createHelpTextBuffer().isUtilityBuffer

suite "HelpViewer - Line access":
  test "getLine returns line at valid index":
    let state = newHelpViewerState()

    let line = state.getLine(0)
    check line == state.texts[0]

  test "getLine returns empty string for negative index":
    let state = newHelpViewerState()

    check state.getLine(-1) == ""

  test "getLine returns empty string for out of range index":
    let state = newHelpViewerState()

    check state.getLine(state.items.len) == ""
    check state.getLine(state.items.len + 100) == ""

suite "HelpViewer - Section navigation":
  test "nextSection and previousSection stop at top-level headings only":
    let
      state = newHelpViewerState()
      headings = collect:
        for i, item in state.items:
          if item.kind == hlkSection:
            i
    require headings.len > 3
    check headings[0] == 0
    for i in 1 ..< headings.len:
      check state.nextSection(headings[i - 1], 1) == headings[i]
      check state.previousSection(headings[i], 1) == headings[i - 1]
    # From a line between two: the sub-sections and the `#` key are passed over.
    check state.nextSection(headings[1] + 1, 1) == headings[2]
    check state.previousSection(headings[1] + 1, 1) == headings[1]

  test "a count goes that many sections, as far as there are":
    let
      state = newHelpViewerState()
      headings = collect:
        for i, item in state.items:
          if item.kind == hlkSection:
            i
    check state.nextSection(0, 3) == headings[3]
    check state.previousSection(headings[3], 2) == headings[1]
    check state.nextSection(0, 1000) == headings[^1]
    check state.previousSection(headings[3], 1000) == 0

  test "past the last section, and at the first, the line stays":
    let state = newHelpViewerState()
    let last = state.items.len - 1
    check state.nextSection(last, 1) == last
    check state.previousSection(0, 1) == 0

suite "HelpViewer - Command mode rendering (snapshot)":
  ## These assertions pin the exact output of `help_generator` so that any
  ## change to the structured `ExCommandGroups` or to the canonical
  ## `SetOptionTable` (in `setting_options`) — or to the per-group alignment
  ## width — is caught as a test failure. Update the literals deliberately
  ## when the help text is intentionally changed.

  test "Command mode header is present":
    let state = newHelpViewerState()
    check state.texts.contains("# Command mode")

  test "head group 1 (jump/shell/bg/man) is aligned to width 24":
    let state = newHelpViewerState()
    check state.texts.contains(
      "number                   - Jump to line number; e.g. :10"
    )
    check state.texts.contains(
      "$ or . or 'a or +N or -N - Jump to an address: $ last line, . current line, 'a mark (a to z), '< / '> first / last selected line, +N / -N relative; e.g. :.+3"
    )
    check state.texts.contains("! shell command          - Shell command execution")
    check state.texts.contains(
      "bg                       - Suspend moe to the shell (resume with the shell's fg)"
    )

  test "head group 2 (:e family) is aligned to width 16":
    let state = newHelpViewerState()
    check state.texts.contains("e filename       - Open file")
    check state.texts.contains(
      "e                - Reload current file (error if unsaved changes)"
    )
    check state.texts.contains("e! filename      - Open file (discard unsaved changes)")
    check state.texts.contains("saveas filename  - Write to filename and edit it")
    check state.texts.contains(
      "saveas! filename - Write to filename even if it exists, and edit it"
    )
    check state.texts.contains(
      "w filename       - Write a copy to filename; a buffer without a name takes it"
    )

  test "head group 3 (:delete family) is aligned to width 21":
    let state = newHelpViewerState()
    check state.texts.anyIt(
      it.startsWith("%s/keyword1/keyword2/ - Replace regex matches")
    )
    check state.texts.contains(
      "delete                - Delete current line and copy to register"
    )

  test "head group 4 (buffers/windows) is aligned to width 19":
    let state = newHelpViewerState()
    check state.texts.contains("ls                  - Display all buffers")
    check state.texts.contains("bd [number|name|#]  - Delete buffer")
    check state.texts.contains(
      "bd! [number|name|#] - Delete buffer, discarding unsaved changes or ending its job"
    )
    check state.texts.contains(
      "filetree path       - Toggle FileTree sidebar with specified root path"
    )

  test "head group 5 (theme/noh/stripwhitespace) is aligned to width 15":
    let state = newHelpViewerState()
    # `description` is a structured `Description` with inline-code
    # segments for the howtouse.md renderer; `toPlainText` strips the
    # code-span markers before the TUI sees the line, so the rendered
    # prose has no `` ` `` glyphs.
    check state.texts.contains(
      "theme themeName - Change color theme; e.g. theme default"
    )
    check state.texts.contains(
      "noh[lsearch]    - Hide search highlights until the next search"
    )
    check state.texts.contains("stripwhitespace - Delete trailing spaces")

  test "bool set options block is aligned to the widest entry":
    let state = newHelpViewerState()
    # Short entry must be padded to match the longest entry
    # (`set highlightgitconflicttwocolor / set nohighlightgitconflicttwocolor (hgctc/nohgctc)`).
    check state.texts.contains(
      "set number / set nonumber (nu/nonu)                                                   - Show/hide line numbers"
    )
    # `set wrap` / `set scrollbar` have no short alias and so render without parens.
    check state.texts.contains(
      "set wrap / set nowrap                                                                 - Enable/disable line wrap"
    )
    check state.texts.contains(
      "set scrollbar / set noscrollbar                                                       - Enable/disable scrollbar"
    )
    # Longest entry sets the width; only one space before the dash.
    check state.texts.contains(
      "set highlightgitconflicttwocolor / set nohighlightgitconflicttwocolor (hgctc/nohgctc) - Use two-color (ours/theirs) conflict scheme; disable for single-color fallback"
    )

  test "value set options block is aligned to its own widest entry":
    let state = newHelpViewerState()
    # Example values now come from the canonical SetOptionTable (which also
    # feeds the executeSet error messages — so they say "scrollbarwidth=1" /
    # "tabstop=4" instead of the older help-only "=2").
    check state.texts.contains(
      "set scrollbarwidth=number       - Change scrollbar width (0 = hidden); e.g. set scrollbarwidth=1"
    )
    check state.texts.contains(
      "set tabstop=number (ts)         - Change tab stop width; e.g. set tabstop=4"
    )
    check state.texts.contains(
      "set shiftwidth=number (sw)      - Change indent width; e.g. set shiftwidth=4"
    )
    check state.texts.contains(
      "set softtabstop=number (sts)    - Change soft tab stop width; e.g. set softtabstop=4"
    )
    check state.texts.contains(
      "set scrollairdrag=number (sad)  - Change smooth scroll air drag; e.g. set scrollairdrag=2.0"
    )

  test "trailing group (build/lspfold/lspformat) is aligned to width 9":
    let state = newHelpViewerState()
    check state.texts.contains("build     - Build the current buffer")
    check state.texts.contains("lspfold   - LSP Folding Range")
    check state.texts.contains("lspformat - LSP Document Formatting")

  test "trailing group (lsprestart/lspcallhierarchy) is aligned to width 24":
    let state = newHelpViewerState()
    check state.texts.contains(
      "lsprestart               - Restart the current LSP server"
    )
    check state.texts.contains(
      "lspcallhierarchyincoming - Show incoming calls (callers) at cursor"
    )

  test "trailing group (terminal) is aligned to width 16":
    let state = newHelpViewerState()
    check state.texts.contains(
      "terminal         - Open terminal emulator (default shell)"
    )
    check state.texts.contains("terminal command - Run command in terminal emulator")

  test "trailing single-entry groups render without padding":
    let state = newHelpViewerState()
    check state.texts.contains("help - Open this help")
    check state.texts.contains("quickrun - Quick run")
    check state.texts.contains(
      "conflictprev - Jump to previous git merge conflict block"
    )

  test "blank lines separate Command mode, its editing keys, the picker's and Runtime Key Mapping":
    let state = newHelpViewerState()
    # The last line of a section, a blank line, then the next subsection header
    # must appear consecutively in the rendered output.
    let idx =
      state.texts.find("conflictprev - Jump to previous git merge conflict block")
    check idx >= 0
    check state.texts[idx + 1] == ""
    check state.texts[idx + 2] == "## Editing the command line"
    let last = state.texts.find(
      "Ctrl-p                    - Select the previous completion, or recall the next older history entry"
    )
    check last > idx
    check state.texts[last + 1] == ""
    check state.texts[last + 2] == "## Picker"
    let mapping = state.texts.find("## Runtime Key Mapping")
    check mapping > last + 2
    check state.texts[mapping - 1] == ""
    check state.texts[mapping - 2].startsWith("q or Ctrl-c")

suite "HelpViewer - Mode sections (snapshot)":
  ## Snapshot assertions for the per-mode `render*Section` procs in
  ## `help_generator`. Each suite test pins the section header plus a few
  ## representative entries (first/last/longest) so accidental drops, reorders,
  ## or column-width changes in the underlying `*Commands` tables fail the
  ## build. Update literals deliberately when content is intentionally changed.

  test "# Exiting section is aligned to width 10":
    let state = newHelpViewerState()
    check state.texts.contains("# Exiting")
    check state.texts.contains(":w         - Write file")
    check state.texts.contains(":q         - Quit")
    check state.texts.contains(":x or :xit - Write if modified and close the window")
    check state.texts.contains(":wqa!      - Force write and quit all windows")
    check state.texts.contains(":cq        - Quit with non-zero exit code")

  test "# Changing modes section is aligned to width 6":
    let state = newHelpViewerState()
    check state.texts.contains("# Changing modes")
    check state.texts.contains("v      - Visual mode")
    check state.texts.contains("Ctrl-v - Visual block mode")
    check state.texts.contains("A      - Same as $a")

  test "# Normal mode section preserves representative entries":
    let state = newHelpViewerState()
    check state.texts.contains("# Normal mode")
    check state.texts.contains("h              - Go left")
    check state.texts.contains("gg             - Go to the first line")
    check state.texts.contains("dgN            - Delete previous search match")
    check state.texts.contains(
      "ca{ or ca}     - Delete around curly brackets and enter insert mode"
    )

  test "# Visual mode section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Visual mode")
    # "Ctrl-Page Down"
    check state.texts.contains("d or x         - Delete text")
    check state.texts.contains(
      "Ctrl-a         - Increase the first number on each selected line"
    )
    check state.texts.contains("Esc            - Go to Normal mode")
    check state.texts.contains(
      "gp or gP       - Paste over the selection and leave the cursor after the pasted text (replacing the whole buffer parks on the last pasted character)"
    )

  test "# Replace mode section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Replace mode")
    check state.texts.contains("Backspace      - Undo")
    check state.texts.contains(
      "Ctrl-Page Down - Go to the next tab page and keep replacing there"
    )

  test "The FileTree lists the tab page keys":
    var syntaxes: seq[string]
    for entry in FileTreeModeCommands.entries:
      syntaxes.add entry.syntax
    for keys in ["g t", "g T", "g Tab", "Ctrl-w g t", "Ctrl-Page Down"]:
      check keys in syntaxes

  test "The FileTree lists no count and no Ctrl-w T, as it takes neither":
    for entry in FileTreeModeCommands.entries:
      check entry.syntax != "Ctrl-w T"
      check "[count]" notin entry.description.toPlainText

  test "# Insert mode section is aligned to widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Insert mode")
    check state.texts.contains(
      "Ctrl-e               - Insert the character which is below the cursor"
    )
    check state.texts.contains(
      "Ctrl-h or Backspace  - Delete the character before the cursor; with autoDeleteParen, both of adjacent matching brackets or quotes when between them"
    )
    check state.texts.contains("Esc                  - Go to Normal mode")

  test "# Backup manager section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Backup manager")
    check state.texts.contains("Enter - Show the diff with the backup under the cursor")
    check state.texts.contains("R     - Restore the backup under the cursor")

  test "# Diff viewer section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Diff viewer")
    check state.texts.contains("s        - Toggle unified/side-by-side view")
    check state.texts.contains("q or Esc - Go back to the backup manager")

  test "# References section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# References")
    check state.texts.contains("Enter    - Jump to the location under the cursor")
    check state.texts.contains("q or Esc - Close the references")

  test "# Call hierarchy section is aligned to the widest entry":
    let state = newHelpViewerState()
    check state.texts.contains("# Call hierarchy")
    check state.texts.contains("Enter    - Jump to the function under the cursor")
    check state.texts.contains("i        - List its callers")
    check state.texts.contains("o        - List what it calls")

  test "# Filer mode section is aligned to width 6":
    let state = newHelpViewerState()
    check state.texts.contains("# Filer mode")
    check state.texts.contains("j      - Go down")
    check state.texts.contains("D      - Delete file")
    check state.texts.contains("v      - Split window and open file or directory")
    check state.texts.contains("Esc    - Clear search highlight (press twice)")

  test "# Register section uses the kbd-group syntax + description form":
    # The widest entry is `" any cl or " any s` (19 chars), which sets the
    # alignment for the entire group. Switching from the old hyphen-only
    # `seq[string]` to a `HelpGroup` means each row now renders as
    # `syntax  - description`, consistent with every other mode section.
    let state = newHelpViewerState()
    check state.texts.contains("# Register")
    check state.texts.contains(
      "\" any yy".alignLeft(19) & " - Yank a line to a named register"
    )
    check state.texts.contains(
      "\" any di any".alignLeft(19) & " - Delete inside to a named register"
    )
    check state.texts.contains(
      "\" any cl or \" any s - Change a character to a named register"
    )

  test "# Terminal mode section has both sub-mode headers":
    let state = newHelpViewerState()
    check state.texts.contains("# Terminal mode")
    check state.texts.contains("## Terminal-Input sub-mode (default)")
    check state.texts.contains("## Terminal-Normal sub-mode")

  test "Terminal-Input sub-mode body lists Ctrl-\\ Ctrl-n switch":
    let state = newHelpViewerState()
    check state.texts.contains(
      "All keystrokes are forwarded to the running shell/command."
    )
    check state.texts.contains("Ctrl-\\ Ctrl-n - Switch to Terminal-Normal sub-mode")

  test "Terminal-Normal sub-mode body uses minWidth=2":
    let state = newHelpViewerState()
    check state.texts.contains("i  - Return to Terminal-Input sub-mode")
    check state.texts.contains("a  - Return to Terminal-Input sub-mode")
    check state.texts.contains(":  - Enter command mode")

  test "Command mode section lists :syntax":
    let state = newHelpViewerState()
    check state.texts.anyIt(it.startsWith("sy[ntax] on|off"))
