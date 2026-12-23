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

## Compile-time generators for sections of the help viewer text.
##
## The simple key→description sections of `HelpLines` (`# Exiting`,
## `# Changing modes`, `# Normal mode`, `# Register`, `# Visual mode`,
## `# Replace mode`, `# Insert mode`, `# Backup mode`, `# Recovery mode`,
## `# Diff mode`,
## `# References mode`, `# Call hierarchy viewer mode`, `# Filer mode`,
## and the two `# Terminal mode` sub-modes) are built from the
## corresponding `XxxCommands*` `HelpGroup` constants. The
## `# Command mode` subsection is built from `CommandLineCommandTable` +
## `CommandLineSpecialHelp` (in `command_line_commands`), and the
## `set` options block is built from the canonical `SetOptionTable` defined
## in `setting_options`. Each table is the structured source of truth; help
## lines are assembled by the `renderXxxSection` `{.compileTime.}` procs and
## embedded into `const HelpLines`, so the runtime cost is zero.

import std/[options, strutils]

import setting_options, command_line_commands, help_description
import types/help_viewer_types
import key_bindings/window_commands

descriptionFromStringConverter()
export setting_options, command_line_commands

type HelpGroup* = object
  ## A blank-line-separated subgroup of help lines with a shared
  ## left-column alignment.
  entries*: seq[HelpEntry]
  minWidth*: int
    ## Minimum left-column width. When 0 (default), the renderer uses
    ## the longest `syntax` in `entries`. Set this when the original
    ## hand-written text pads beyond that natural max (e.g. one extra
    ## trailing space for visual breathing room).

func withWindowCommands(g: HelpGroup, after = "", sidebar = false): HelpGroup =
  ## `g` with a `Ctrl-w` entry per `WindowSecondKeyCommands` row, inserted
  ## after the entry whose syntax is `after`, or appended when it is empty.
  ## The FileTree `sidebar` cannot move to a tab page, and takes `gt` and the
  ## like with no count.
  var windowEntries: seq[HelpEntry]
  for c in WindowSecondKeyCommands:
    if sidebar and c.name == "window-to-tab-page":
      continue
    windowEntries.add HelpEntry(syntax: "Ctrl-w " & c.key, description: c.desc)
  for c in TabPageCommands:
    let desc =
      if sidebar and "[count]" in c.desc:
        c.desc.split(", or ")[0]
      else:
        c.desc
    windowEntries.add HelpEntry(syntax: "g " & c.key, description: desc)
    windowEntries.add HelpEntry(syntax: "Ctrl-w g " & c.key, description: desc)
    for k in TabPageKeys:
      if k.name == c.name:
        windowEntries.add HelpEntry(
          syntax: k.key.replace("C-Page", "Ctrl-Page "), description: desc
        )
  var at = g.entries.len
  if after.len > 0:
    at = -1
    for i, entry in g.entries:
      if entry.syntax == after:
        at = i + 1
    doAssert at >= 0, "no help entry: " & after
  result = g
  result.entries = g.entries[0 ..< at] & windowEntries & g.entries[at .. ^1]

const ChangingModesCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "v", description: "Visual mode"),
    HelpEntry(syntax: "Ctrl-v", description: "Visual block mode"),
    HelpEntry(syntax: "V", description: "Visual line mode"),
    HelpEntry(syntax: "R", description: "Replace mode"),
    HelpEntry(syntax: "i", description: "Insert mode"),
    HelpEntry(syntax: "o", description: "Insert a new line and start insert mode"),
    HelpEntry(syntax: "O", description: "Open a new line above and start insert mode"),
    HelpEntry(syntax: "a", description: "Append after the cursor and start insert mode"),
    HelpEntry(syntax: "I", description: "Same as ^i"),
    HelpEntry(syntax: "A", description: "Same as $a"),
  ]
)

const NormalModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "h", description: "Go left"),
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "l", description: "Go right"),
    HelpEntry(syntax: "gj", description: "Go down a screen line"),
    HelpEntry(syntax: "gk", description: "Go up a screen line"),
    HelpEntry(syntax: "w", description: "Go forwards to the start of a word"),
    HelpEntry(syntax: "e", description: "Go forwards to the end of a word"),
    HelpEntry(syntax: "ge", description: "Go backwards to the end of a word"),
    HelpEntry(syntax: "b", description: "Go backwards to the start of a word"),
    HelpEntry(syntax: "W", description: "Go forwards to the start of a WORD"),
    HelpEntry(syntax: "E", description: "Go forwards to the end of a WORD"),
    HelpEntry(syntax: "gE", description: "Go backwards to the end of a WORD"),
    HelpEntry(syntax: "B", description: "Go backwards to the start of a WORD"),
    HelpEntry(syntax: "r", description: "Replace a character at the cursor"),
    HelpEntry(syntax: "Page Up", description: "Page Up"),
    HelpEntry(syntax: "Page Down", description: "Page Down"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(
      syntax: "g_", description: "Go to the last non-blank character of the line"
    ),
    HelpEntry(syntax: "g;", description: "Go to the previous change position"),
    HelpEntry(syntax: "g,", description: "Go to the next change position"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "0", description: "Go to the first character of the line"),
    HelpEntry(syntax: "$", description: "Go to the end of the line"),
    HelpEntry(syntax: "|", description: "Go to the screen column"),
    HelpEntry(
      syntax: "^", description: "Go to the first non-blank character of the line"
    ),
    HelpEntry(syntax: "{", description: "Go to the previous blank line"),
    HelpEntry(syntax: "}", description: "Go to the next blank line"),
    HelpEntry(syntax: "H", description: "Move to the top line of the screen"),
    HelpEntry(syntax: "M", description: "Move to the center line of the screen"),
    HelpEntry(syntax: "L", description: "Move to the bottom line of the screen"),
    HelpEntry(syntax: "Ctrl-b", description: "Page Up"),
    HelpEntry(syntax: "Ctrl-f", description: "Page Down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half Page Up"),
    HelpEntry(syntax: "Ctrl-d", description: "Half Page Down"),
    HelpEntry(syntax: "Ctrl-e", description: "Scroll one line down"),
    HelpEntry(syntax: "Ctrl-y", description: "Scroll one line up"),
    HelpEntry(syntax: "Ctrl-l", description: "Clear and redraw the screen"),
    HelpEntry(syntax: "%", description: "Move to matching pair of paren"),
    HelpEntry(syntax: "d$ or D", description: "Delete until the end of the line"),
    HelpEntry(syntax: "C", description: "Change until the end of the line"),
    HelpEntry(syntax: "yy or Y", description: "Copy a line"),
    HelpEntry(syntax: "y{", description: "Yank to the previous blank line"),
    HelpEntry(syntax: "y}", description: "Yank to the next blank line"),
    HelpEntry(syntax: "yl", description: "Yank a character"),
    HelpEntry(syntax: "yt any", description: "Yank characters to a any character"),
    HelpEntry(syntax: "p", description: "Paste the clipboard"),
    HelpEntry(syntax: "P", description: "Paste the clipboard before the cursor"),
    HelpEntry(
      syntax: "gp", description: "Paste and leave the cursor after the pasted text"
    ),
    HelpEntry(
      syntax: "gP",
      description: "Paste before the cursor and leave the cursor after the pasted text",
    ),
    HelpEntry(syntax: "n", description: "Repeat the last search"),
    HelpEntry(syntax: "N", description: "Repeat the last search the other way"),
    HelpEntry(
      syntax: "gn", description: "Go to next search match and select it visually"
    ),
    HelpEntry(
      syntax: "gN", description: "Go to previous search match and select it visually"
    ),
    HelpEntry(syntax: "dgn", description: "Delete next search match"),
    HelpEntry(syntax: "dgN", description: "Delete previous search match"),
    HelpEntry(
      syntax: "gv", description: "Reselect the previous Visual area in its mode"
    ),
    HelpEntry(syntax: "]c", description: "Jump to next git change hunk"),
    HelpEntry(syntax: "[c", description: "Jump to previous git change hunk"),
    HelpEntry(syntax: "]x", description: "Jump to next git merge conflict block"),
    HelpEntry(syntax: "[x", description: "Jump to previous git merge conflict block"),
    HelpEntry(syntax: ":", description: "Start command mode"),
    HelpEntry(syntax: "u", description: "Undo"),
    HelpEntry(syntax: "Ctrl-r", description: "Redo"),
    HelpEntry(
      syntax: "Ctrl-a",
      description: "Increase the number at or after the cursor by count",
    ),
    HelpEntry(
      syntax: "Ctrl-x",
      description: "Decrease the number at or after the cursor by count",
    ),
    HelpEntry(syntax: ">", description: "Indent"),
    HelpEntry(syntax: "<", description: "Unindent"),
    HelpEntry(syntax: "==", description: "Auto indent"),
    HelpEntry(syntax: "J", description: "Join lines"),
    HelpEntry(syntax: "dd", description: "Delete a line"),
    HelpEntry(
      syntax: "x",
      description:
        "Delete current character; with `autoDeleteParen`, both of adjacent matching brackets or quotes when on the first",
    ),
    HelpEntry(
      syntax: "X",
      description:
        "Delete the character before the cursor; with `autoDeleteParen`, both of adjacent matching brackets or quotes when between them",
    ),
    HelpEntry(syntax: "dh", description: "Delete the character before the cursor"),
    HelpEntry(syntax: "~", description: "Toggle case of character under cursor"),
    HelpEntry(syntax: "gu", description: "Lowercase (operator)"),
    HelpEntry(syntax: "gU", description: "Uppercase (operator)"),
    HelpEntry(syntax: "g~", description: "Toggle case (operator)"),
    HelpEntry(
      syntax: "S or cc",
      description: "Delete the characters in the current line and start insert mode",
    ),
    HelpEntry(
      syntax: "s or cl",
      description: "Delete the current character and enter insert mode",
    ),
    HelpEntry(
      syntax: "ci\"",
      description: "Delete the inside of double quotes and enter insert mode",
    ),
    HelpEntry(
      syntax: "ci'",
      description: "Delete the inside of single quotes and enter insert mode",
    ),
    HelpEntry(
      syntax: "ciw", description: "Delete the current word and enter insert mode"
    ),
    HelpEntry(
      syntax: "ciW", description: "Delete the current WORD and enter insert mode"
    ),
    HelpEntry(
      syntax: "ci( or ci)",
      description: "Delete the inside of round brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "ci[ or ci]",
      description: "Delete the inside of square brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "ci{ or ci}",
      description: "Delete the inside of curly brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "ca\"", description: "Delete around double quotes and enter insert mode"
    ),
    HelpEntry(
      syntax: "ca'", description: "Delete around single quotes and enter insert mode"
    ),
    HelpEntry(
      syntax: "caw",
      description: "Delete a word (with surrounding whitespace) and enter insert mode",
    ),
    HelpEntry(
      syntax: "caW",
      description: "Delete a WORD (with surrounding whitespace) and enter insert mode",
    ),
    HelpEntry(
      syntax: "ca( or ca)",
      description: "Delete around round brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "ca[ or ca]",
      description: "Delete around square brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "ca{ or ca}",
      description: "Delete around curly brackets and enter insert mode",
    ),
    HelpEntry(
      syntax: "cf any",
      description: "Delete characters to the any character and enter insert mode",
    ),
    HelpEntry(
      syntax: "ct any",
      description: "Delete characters until the character and enter insert mode",
    ),
    HelpEntry(syntax: "di\"", description: "Delete the inside of double quotes"),
    HelpEntry(syntax: "di'", description: "Delete the inside of single quotes"),
    HelpEntry(syntax: "diw", description: "Delete the current word"),
    HelpEntry(syntax: "diW", description: "Delete the current WORD"),
    HelpEntry(syntax: "di( or di)", description: "Delete the inside of round brackets"),
    HelpEntry(syntax: "di[ or di]", description: "Delete the inside of square brackets"),
    HelpEntry(syntax: "di{ or di}", description: "Delete the inside of curly brackets"),
    HelpEntry(
      syntax: "da\"", description: "Delete around double quotes (including quotes)"
    ),
    HelpEntry(
      syntax: "da'", description: "Delete around single quotes (including quotes)"
    ),
    HelpEntry(
      syntax: "daw", description: "Delete a word (including surrounding whitespace)"
    ),
    HelpEntry(
      syntax: "daW", description: "Delete a WORD (including surrounding whitespace)"
    ),
    HelpEntry(
      syntax: "da( or da)",
      description: "Delete around round brackets (including brackets)",
    ),
    HelpEntry(
      syntax: "da[ or da]",
      description: "Delete around square brackets (including brackets)",
    ),
    HelpEntry(
      syntax: "da{ or da}",
      description: "Delete around curly brackets (including brackets)",
    ),
    HelpEntry(syntax: "dt any", description: "Delete characters until the character"),
    HelpEntry(syntax: "yiw", description: "Yank the current word"),
    HelpEntry(syntax: "yiW", description: "Yank the current WORD"),
    HelpEntry(syntax: "yi\"", description: "Yank the inside of double quotes"),
    HelpEntry(syntax: "yi'", description: "Yank the inside of single quotes"),
    HelpEntry(syntax: "yi( or yi)", description: "Yank the inside of round brackets"),
    HelpEntry(syntax: "yi[ or yi]", description: "Yank the inside of square brackets"),
    HelpEntry(syntax: "yi{ or yi}", description: "Yank the inside of curly brackets"),
    HelpEntry(
      syntax: "yaw", description: "Yank a word (including surrounding whitespace)"
    ),
    HelpEntry(
      syntax: "yaW", description: "Yank a WORD (including surrounding whitespace)"
    ),
    HelpEntry(syntax: "*", description: "Search forwards for the word under cursor"),
    HelpEntry(syntax: "#", description: "Search backwards for the word under cursor"),
    HelpEntry(
      syntax: "g*",
      description: "Search forwards for the word under cursor, also inside words",
    ),
    HelpEntry(
      syntax: "g#",
      description: "Search backwards for the word under cursor, also inside words",
    ),
    HelpEntry(
      syntax: "f", description: "Move to next any character on the current line"
    ),
    HelpEntry(
      syntax: "F", description: "Move to previous any character on the current line"
    ),
    HelpEntry(
      syntax: "t",
      description: "Move to the left of the any character on the current line",
    ),
    HelpEntry(
      syntax: "T",
      description: "Move to the right of the back any character on the current line",
    ),
    HelpEntry(syntax: ";", description: "Repeat last f/F/t/T"),
    HelpEntry(syntax: ",", description: "Repeat last f/F/t/T in reverse"),
    HelpEntry(
      syntax: "zt", description: "Scroll the screen so the cursor is at the top"
    ),
    HelpEntry(
      syntax: "zb", description: "Scroll the screen so the cursor is at the bottom"
    ),
    HelpEntry(syntax: "zz", description: "Center the screen on the cursor"),
    HelpEntry(
      syntax: "z Enter", description: "zt, then move to the first non-blank character"
    ),
    HelpEntry(
      syntax: "z.", description: "zz, then move to the first non-blank character"
    ),
    HelpEntry(
      syntax: "z-", description: "zb, then move to the first non-blank character"
    ),
    HelpEntry(syntax: "ZZ", description: "Same as :x"),
    HelpEntry(syntax: "ZQ", description: "Same as :q!"),
    HelpEntry(
      syntax: "/",
      description:
        "Search forwards for a regex, PCRE style; Vim's `\\<` and `\\>` go " &
        "around plain text, as in `\\<word\\>` for the whole word; anywhere " &
        "else out of a `[...]` class they are an error",
    ),
    HelpEntry(syntax: "?", description: "Search backwards, as /"),
    HelpEntry(syntax: "\\r", description: "QuickRun"),
    HelpEntry(
      syntax: "Ctrl-z",
      description: "Suspend moe to the shell (resume with the shell's fg)",
    ),
    HelpEntry(syntax: "ga", description: "Show current character info"),
    HelpEntry(syntax: ".", description: "Repeat the last normal mode command"),
    HelpEntry(syntax: "q any", description: "Start recording operations for Macros"),
    HelpEntry(syntax: "q", description: "Stop recoding operations"),
    HelpEntry(syntax: "@ any", description: "Exec a macro"),
    HelpEntry(syntax: "@:", description: "Repeat the last command mode command"),
    HelpEntry(syntax: "K", description: "Hover (LSP)"),
    HelpEntry(syntax: "gc", description: "Goto Declaration (LSP)"),
    HelpEntry(syntax: "gd", description: "Goto Definition (LSP)"),
    HelpEntry(syntax: "gy", description: "Goto Type Definition (LSP)"),
    HelpEntry(syntax: "gi", description: "Goto Implementation (LSP)"),
    HelpEntry(syntax: "gr", description: "References (LSP)"),
    HelpEntry(syntax: "gh", description: "Open Call hierarchy viewer (LSP)"),
    HelpEntry(syntax: "gH", description: "Outgoing call hierarchy (LSP)"),
    HelpEntry(syntax: "gl", description: "Document Link (LSP)"),
    HelpEntry(syntax: "gf", description: "Open URI/file under cursor"),
    HelpEntry(syntax: "Space r", description: "Rename (LSP)"),
    HelpEntry(syntax: "gL", description: "Code Lens (LSP)"),
    HelpEntry(syntax: "zo", description: "Open fold"),
    HelpEntry(syntax: "zc", description: "Close fold"),
    HelpEntry(syntax: "za", description: "Toggle fold"),
    HelpEntry(syntax: "zO", description: "Open folds recursively"),
    HelpEntry(syntax: "zC", description: "Close folds recursively"),
    HelpEntry(syntax: "zA", description: "Toggle folds recursively"),
    HelpEntry(syntax: "zR", description: "Open all folds"),
    HelpEntry(syntax: "zM", description: "Close all folds"),
    HelpEntry(syntax: "zn", description: "Open every fold (nofoldenable)"),
    HelpEntry(syntax: "zN", description: "Show the folds as they were (foldenable)"),
    HelpEntry(syntax: "zi", description: "Toggle foldenable"),
    HelpEntry(syntax: "zr", description: "Raise the fold level by count"),
    HelpEntry(syntax: "zm", description: "Lower the fold level by count"),
    HelpEntry(syntax: "zd", description: "Delete folding lines"),
    HelpEntry(syntax: "zD", description: "Delete all folding lines"),
    HelpEntry(syntax: "Ctrl-s", description: "Selection Range (LSP)"),
    HelpEntry(syntax: "Space o", description: "Document Symbol (LSP)"),
    HelpEntry(syntax: "Ctrl-o", description: "Jump Back (Jumplist)"),
    HelpEntry(syntax: "Ctrl-i", description: "Jump Forward (Jumplist)"),
    HelpEntry(syntax: "ma", description: "Set buffer-local mark a (a-z)"),
    HelpEntry(syntax: "'a", description: "Jump to first nonblank on mark a's line"),
    HelpEntry(syntax: "`a", description: "Jump to mark a's exact position"),
    HelpEntry(syntax: "d'a", description: "Delete through mark a's line, inclusive"),
    HelpEntry(syntax: "gmm", description: "Toggle bookmark on current line"),
    HelpEntry(syntax: "gmn", description: "Jump to next bookmark"),
    HelpEntry(syntax: "gmp", description: "Jump to previous bookmark"),
    HelpEntry(syntax: "gmc", description: "Clear all bookmarks in current buffer"),
  ]
).withWindowCommands(after = "ZQ")

const BackupModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "Enter", description: "Open diff"),
    HelpEntry(syntax: "R", description: "Restore backup file"),
    HelpEntry(syntax: "D", description: "Delete backup file"),
    HelpEntry(syntax: "r", description: "Reload backup files"),
  ]
)

const RecoveryModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "R", description: "Restore the preserved copy"),
    HelpEntry(syntax: "x", description: "Mark the preserved copy reviewed, or not"),
    HelpEntry(syntax: "DD", description: "Discard the preserved copy"),
    HelpEntry(syntax: "r", description: "Reload the preserved copies"),
  ]
)

const DiffModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "s", description: "Toggle unified/side-by-side view"),
    HelpEntry(syntax: "w", description: "Toggle word highlight"),
  ]
)

const ReferencesModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "Enter", description: "Jump to the destination"),
    HelpEntry(syntax: "Esc", description: "Quit References mode"),
  ]
)

const CallHierarchyModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "Enter", description: "Jump to the destination"),
    HelpEntry(syntax: "i", description: "Incoming call"),
    HelpEntry(syntax: "o", description: "Outgoing call"),
  ]
)

# `syntax` uses the space-separated `any` placeholder that `tokenizeKey`
# normalizes to the canonical `Any key` token, matching the convention
# already used by `yt any` / `q any` / `@ any` entries elsewhere. This lets
# the markdown renderer share `renderKbdHelpGroup` instead of needing a
# Register-specific tokenizer.
const RegisterCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "\" any yy", description: "Yank a line to a named register"),
    HelpEntry(syntax: "\" any yl", description: "Yank a character to a named register"),
    HelpEntry(syntax: "\" any yw", description: "Yank a word to a named register"),
    HelpEntry(
      syntax: "\" any y}",
      description: "Yank to the next blank line to a named register",
    ),
    HelpEntry(
      syntax: "\" any y{",
      description: "Yank to the previous blank line to a named register",
    ),
    HelpEntry(
      syntax: "\" any p", description: "Paste from a named register after cursor"
    ),
    HelpEntry(
      syntax: "\" any P", description: "Paste from a named register before cursor"
    ),
    HelpEntry(syntax: "\" any dd", description: "Delete a line to a named register"),
    HelpEntry(syntax: "\" any dw", description: "Delete a word to a named register"),
    HelpEntry(
      syntax: "\" any d$", description: "Delete to end of line to a named register"
    ),
    HelpEntry(
      syntax: "\" any d0",
      description: "Delete to beginning of line to a named register",
    ),
    HelpEntry(
      syntax: "\" any dG", description: "Delete to end of file to a named register"
    ),
    HelpEntry(
      syntax: "\" any dgg",
      description: "Delete to beginning of file to a named register",
    ),
    HelpEntry(
      syntax: "\" any d{",
      description: "Delete to the previous blank line to a named register",
    ),
    HelpEntry(
      syntax: "\" any d}",
      description: "Delete to the next blank line to a named register",
    ),
    HelpEntry(syntax: "\" any di any", description: "Delete inside to a named register"),
    HelpEntry(
      syntax: "\" any dh",
      description: "Delete a character before cursor to a named register",
    ),
    HelpEntry(
      syntax: "\" any cl or \" any s",
      description: "Change a character to a named register",
    ),
    HelpEntry(syntax: "\" any ci any", description: "Change inside to a named register"),
    HelpEntry(
      syntax: "\" _ dd", description: "Delete a line without keeping it in a register"
    ),
  ]
)

const VisualModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "d or x", description: "Delete text"),
    HelpEntry(
      syntax: "D",
      description: "Delete lines, or the block to each line's end in Visual Block",
    ),
    HelpEntry(syntax: "X", description: "Delete lines, or the block in Visual Block"),
    HelpEntry(
      syntax: "c", description: "Change (delete selection and enter insert mode)"
    ),
    HelpEntry(
      syntax: "C",
      description: "Change lines, or the block to each line's end in Visual Block",
    ),
    HelpEntry(syntax: "R", description: "Change lines"),
    HelpEntry(syntax: "y", description: "Copy text"),
    HelpEntry(syntax: "Y", description: "Copy lines, or the block in Visual Block"),
    HelpEntry(
      syntax: "p",
      description: "Paste over the selection; the replaced text goes to the registers",
    ),
    HelpEntry(
      syntax: "P", description: "Paste over the selection, keeping the registers"
    ),
    HelpEntry(
      syntax: "gp or gP",
      description:
        "Paste over the selection and leave the cursor after the pasted text (replacing the whole buffer parks on the last pasted character)",
    ),
    HelpEntry(syntax: "r", description: "Replace character"),
    HelpEntry(syntax: "S", description: "Surround selection with character"),
    HelpEntry(syntax: "J", description: "Join lines"),
    HelpEntry(syntax: "u", description: "Convert to lowercase"),
    HelpEntry(syntax: "U", description: "Convert to uppercase"),
    HelpEntry(syntax: ">", description: "Indent"),
    HelpEntry(syntax: "<", description: "Unindent"),
    HelpEntry(syntax: "~", description: "Toggle case of character under cursor"),
    HelpEntry(
      syntax: "Ctrl-a", description: "Increase the first number on each selected line"
    ),
    HelpEntry(
      syntax: "Ctrl-x", description: "Decrease the first number on each selected line"
    ),
    HelpEntry(
      syntax: "g Ctrl-a",
      description: "Increase the numbers on the selected lines by count, 2*count, ...",
    ),
    HelpEntry(
      syntax: "g Ctrl-x",
      description: "Decrease the numbers on the selected lines by count, 2*count, ...",
    ),
    HelpEntry(
      syntax: "!", description: "Filter the selected lines through a shell command"
    ),
    HelpEntry(
      syntax: ":", description: "Start a command on the selected lines (`:'<,'>`)"
    ),
    HelpEntry(syntax: "I", description: "Insert character, multiple lines"),
    HelpEntry(syntax: "zf", description: "Fold selected lines"),
    HelpEntry(
      syntax: "v", description: "Switch to Visual mode, or end it when already in it"
    ),
    HelpEntry(
      syntax: "V",
      description: "Switch to Visual line mode, or end it when already in it",
    ),
    HelpEntry(
      syntax: "Ctrl-v",
      description: "Switch to Visual block mode, or end it when already in it",
    ),
    HelpEntry(
      syntax: "gv", description: "Exchange the selection with the previous Visual area"
    ),
    HelpEntry(syntax: "q any", description: "Start recording operations for Macros"),
    HelpEntry(syntax: "q", description: "Stop recording operations"),
    HelpEntry(
      syntax: "\" any", description: "Use a named register for the next command"
    ),
    HelpEntry(syntax: "Ctrl-s", description: "Selection Range (LSP)"),
    HelpEntry(syntax: "Esc", description: "Go to Normal mode"),
  ]
).withWindowCommands(after = "Ctrl-s")

const ReplaceModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "Esc", description: "Go to Normal mode"),
    HelpEntry(syntax: "Backspace", description: "Undo"),
    HelpEntry(
      syntax: "Ctrl-Page Down",
      description: "Go to the next tab page and keep replacing there",
    ),
    HelpEntry(
      syntax: "Ctrl-Page Up",
      description: "Go to the previous tab page and keep replacing there",
    ),
  ]
)

const InsertModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(
      syntax: "Ctrl-e", description: "Insert the character which is below the cursor"
    ),
    HelpEntry(
      syntax: "Ctrl-y", description: "Insert the character which is above the cursor"
    ),
    HelpEntry(syntax: "Ctrl-i", description: "Insert a Tab"),
    HelpEntry(
      syntax: "Ctrl-h or Backspace",
      description:
        "Delete the character before the cursor; with `autoDeleteParen`, both of adjacent matching brackets or quotes when between them",
    ),
    HelpEntry(syntax: "Ctrl-t", description: "Add an indent in current line"),
    HelpEntry(syntax: "Ctrl-d", description: "Remove an indent in current line"),
    HelpEntry(
      syntax: "Delete",
      description:
        "Delete the character at the cursor, or join the next line at the end",
    ),
    HelpEntry(
      syntax: "Ctrl-w",
      description:
        "Delete the word before the cursor, stopping once where typing started, or join the line above at the start",
    ),
    HelpEntry(
      syntax: "Ctrl-u",
      description:
        "Delete the characters typed before the cursor, or else all before it but the auto-indent, or join the line above at the start",
    ),
    HelpEntry(syntax: "Ctrl-r", description: "Signature Help (LSP)"),
    HelpEntry(
      syntax: "Ctrl-o",
      description: "Execute one Normal mode command and return to Insert mode",
    ),
    HelpEntry(
      syntax: "Ctrl-Page Down",
      description: "Go to the next tab page and keep inserting there",
    ),
    HelpEntry(
      syntax: "Ctrl-Page Up",
      description: "Go to the previous tab page and keep inserting there",
    ),
    HelpEntry(syntax: "Ctrl-a", description: "Insert the previously inserted text"),
    HelpEntry(
      syntax: "Ctrl-@ or Ctrl-Space",
      description: "Insert the previously inserted text and go to Normal mode",
    ),
    HelpEntry(syntax: "Esc", description: "Go to Normal mode"),
  ]
)

const CommandLineEditingIntro* =
  "The `:` command line, the `/` and `?` search prompts and the LSP rename\n" &
  "prompt take these keys. Completion is only on the `:` line, and the rename\n" &
  "prompt has no history yet.\n"
  ## What comes before the keys of CommandLineEditingCommands, in the help and
  ## in howtouse.md.

const CommandLineEditingCommands*: HelpGroup = HelpGroup(
  ## The keys of the `:` command line, the `/` and `?` search prompt and the
  ## LSP rename prompt (prompt_line).
  entries: @[
    HelpEntry(
      syntax: "Enter",
      description:
        "Run the line; with a `:` completion selected, take it, and when that is a command Enter does not run without an argument, put a space and show the argument's completions",
    ),
    HelpEntry(
      syntax: "Esc or Ctrl-c",
      description:
        "Leave without running the line; an Esc a mapping or a register puts in runs it",
    ),
    HelpEntry(syntax: "Left", description: "Move the cursor one character left"),
    HelpEntry(syntax: "Right", description: "Move the cursor one character right"),
    HelpEntry(
      syntax: "Shift-Left or Ctrl-Left",
      description: "Move the cursor left to just after a space",
    ),
    HelpEntry(
      syntax: "Shift-Right or Ctrl-Right",
      description: "Move the cursor right to a space or the end",
    ),
    HelpEntry(syntax: "Home or Ctrl-b", description: "Move the cursor to the start"),
    HelpEntry(syntax: "End or Ctrl-e", description: "Move the cursor to the end"),
    HelpEntry(
      syntax: "Ctrl-h or Backspace",
      description:
        "Delete the character before the cursor; on an empty `:`, `/` or `?` line, leave it",
    ),
    HelpEntry(
      syntax: "Delete",
      description:
        "Delete the character under the cursor, or the one before it at the end; on an empty `:`, `/` or `?` line, leave it",
    ),
    HelpEntry(syntax: "Ctrl-u", description: "Delete all the text before the cursor"),
    HelpEntry(syntax: "Ctrl-w", description: "Delete the word before the cursor"),
    HelpEntry(
      syntax: "Ctrl-r any",
      description:
        "Insert a register as if typed, with what would end the line as it is: a letter or a digit, `\"`, `-`, `*`, `+`, `_`, `%` for the file name, `/` for the last search, `:` for the last command line or `.` for the last inserted text",
    ),
    HelpEntry(
      syntax: "Ctrl-r Ctrl-r any",
      description:
        "Insert a register, or what the keys below take, literally; Ctrl-r Ctrl-o is the same",
    ),
    HelpEntry(
      syntax: "Ctrl-r Ctrl-w",
      description:
        "Insert the word under the cursor; with incsearch, at the match and without what was typed of it",
    ),
    HelpEntry(syntax: "Ctrl-r Ctrl-a", description: "Insert the WORD under the cursor"),
    HelpEntry(syntax: "Ctrl-r Ctrl-l", description: "Insert the line under the cursor"),
    HelpEntry(
      syntax: "Ctrl-v or Ctrl-q",
      description:
        "Insert the next key as it is, or a character by its code: up to 3 decimal digits, `o` and 3 octal ones, `x` and 2 hex ones, `u` and 4 or `U` and 8",
    ),
    HelpEntry(
      syntax: "Up",
      description:
        "Recall an older history entry that starts with the text before the cursor",
    ),
    HelpEntry(
      syntax: "Down",
      description:
        "Recall a newer history entry that starts with the same text, or that text after the newest",
    ),
    HelpEntry(syntax: "Shift-Up", description: "Recall the next older history entry"),
    HelpEntry(
      syntax: "Page Up",
      description:
        "Select the previous page of completions, or recall the next older history entry",
    ),
    HelpEntry(syntax: "Shift-Down", description: "Recall the next newer history entry"),
    HelpEntry(
      syntax: "Page Down",
      description:
        "Select the next page of completions, or recall the next newer history entry",
    ),
    HelpEntry(
      syntax: "Tab",
      description:
        "On the `:` line, complete the command name or argument, or select the next completion",
    ),
    HelpEntry(
      syntax: "Shift-Tab",
      description: "On the `:` line, select the previous completion",
    ),
    HelpEntry(
      syntax: "Ctrl-n",
      description: "Select the next completion, or recall the next newer history entry",
    ),
    HelpEntry(
      syntax: "Ctrl-p",
      description:
        "Select the previous completion, or recall the next older history entry",
    ),
  ]
)

const TerminalInputCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(
      syntax: "Ctrl-\\ Ctrl-n", description: "Switch to Terminal-Normal sub-mode"
    ),
    HelpEntry(
      syntax: "Ctrl-\\ Ctrl-\\", description: "Send one quit character to the program"
    ),
  ]
)

# `minWidth: 2` matches the original which padded one column beyond
# the longest entry (`i` / `a` / `:` are all 1 char).
const TerminalNormalCommands*: HelpGroup = HelpGroup(
  minWidth: 2,
  entries: @[
    HelpEntry(syntax: "i", description: "Return to Terminal-Input sub-mode"),
    HelpEntry(syntax: "a", description: "Return to Terminal-Input sub-mode"),
    HelpEntry(syntax: "I", description: "Return to Terminal-Input sub-mode"),
    HelpEntry(syntax: "A", description: "Return to Terminal-Input sub-mode"),
    HelpEntry(syntax: "q", description: "Close the tab after the program exited"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
  ],
)

const FilerModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j", description: "Go down"),
    HelpEntry(syntax: "k", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "l", description: "Enter directory or open file"),
    HelpEntry(syntax: "i", description: "Detail Information"),
    HelpEntry(syntax: ".", description: "Toggle hidden files"),
    HelpEntry(syntax: "D", description: "Delete file"),
    HelpEntry(syntax: "v", description: "Split window and open file or directory"),
    HelpEntry(syntax: "h", description: "Split window horizontally and open file"),
    HelpEntry(syntax: "/", description: "Search forward"),
    HelpEntry(syntax: "?", description: "Search backward"),
    HelpEntry(syntax: "n", description: "Repeat the last search"),
    HelpEntry(syntax: "N", description: "Repeat the last search the other way"),
    HelpEntry(syntax: "Esc", description: "Clear search highlight (press twice)"),
  ]
)

const FileTreeModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Move selection down"),
    HelpEntry(syntax: "k or Up", description: "Move selection up"),
    HelpEntry(syntax: "Ctrl-j", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-n", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-p", description: "Move selection up"),
    HelpEntry(syntax: "gg", description: "Move to first item"),
    HelpEntry(syntax: "G", description: "Move to last item"),
    HelpEntry(syntax: "p", description: "Move to parent node"),
    HelpEntry(
      syntax: "Enter", description: "Open file, or toggle expand/collapse directory"
    ),
    HelpEntry(syntax: "o", description: "Open file, or expand directory"),
    HelpEntry(syntax: "l", description: "Open file, or expand directory"),
    HelpEntry(syntax: "x", description: "Collapse directory (or move to parent)"),
    HelpEntry(syntax: "h", description: "Collapse directory (or move to parent)"),
    HelpEntry(syntax: "C", description: "Change root to selected directory"),
    HelpEntry(syntax: "u", description: "Move root up one level"),
    HelpEntry(syntax: "/", description: "Start incremental search"),
    HelpEntry(syntax: "n", description: "Jump to next search match"),
    HelpEntry(syntax: "N", description: "Jump to previous search match"),
    HelpEntry(syntax: ".", description: "Toggle hidden files"),
    HelpEntry(syntax: "R", description: "Refresh tree"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "Esc", description: "Clear search highlight (press twice)"),
  ]
).withWindowCommands(sidebar = true)

const BufferManagerModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Go down"),
    HelpEntry(syntax: "k or Up", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first buffer"),
    HelpEntry(syntax: "G", description: "Go to the last buffer"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(syntax: "Enter or o", description: "Open the selected buffer"),
    HelpEntry(syntax: "D", description: "Delete the selected buffer"),
    HelpEntry(syntax: "/", description: "Search the names forward"),
    HelpEntry(syntax: "?", description: "Search the names backward"),
    HelpEntry(syntax: "n", description: "Repeat the last search"),
    HelpEntry(syntax: "N", description: "Repeat the last search the other way"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "q or Esc", description: "Close Buffer Manager"),
  ]
)

const BookmarkManagerModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Go down"),
    HelpEntry(syntax: "k or Up", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first bookmark"),
    HelpEntry(syntax: "G", description: "Go to the last bookmark"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(syntax: "Enter", description: "Jump to the selected bookmark"),
    HelpEntry(syntax: "D", description: "Delete the selected bookmark"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "q or Esc", description: "Close Bookmark Manager"),
  ]
)

const DocumentSymbolModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Go down"),
    HelpEntry(syntax: "k or Up", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(syntax: "gg", description: "Go to the first symbol"),
    HelpEntry(syntax: "G", description: "Go to the last symbol"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(syntax: "Enter", description: "Jump to the selected symbol"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "q or Esc", description: "Close Document Symbol viewer"),
  ]
)

const ConfigModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Move selection down"),
    HelpEntry(syntax: "k or Up", description: "Move selection up"),
    HelpEntry(syntax: "Ctrl-j", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-n", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-p", description: "Move selection up"),
    HelpEntry(syntax: "gg", description: "Go to the first item"),
    HelpEntry(syntax: "G", description: "Go to the last item"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(
      syntax: "Enter",
      description:
        "Toggle bool, open enum popup, or start editing int/float/string/color",
    ),
    HelpEntry(syntax: "l or Space", description: "Same as Enter"),
    HelpEntry(
      syntax: "Right",
      description: "Cycle enum forward, increment int/float, or toggle bool",
    ),
    HelpEntry(
      syntax: "Left", description: "Cycle enum backward, or decrement int/float"
    ),
    HelpEntry(syntax: "h", description: "Cycle enum backward, or decrement int/float"),
    HelpEntry(syntax: "/", description: "Search forwards"),
    HelpEntry(syntax: "?", description: "Search backwards"),
    HelpEntry(syntax: "n", description: "Repeat the last search"),
    HelpEntry(syntax: "N", description: "Repeat the last search the other way"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "Esc", description: "Clear search highlight (press twice)"),
  ]
)

const LogViewerModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "h or Left", description: "Go left"),
    HelpEntry(syntax: "j or Down", description: "Go down"),
    HelpEntry(syntax: "k or Up", description: "Go up"),
    HelpEntry(syntax: "Ctrl-j", description: "Go down"),
    HelpEntry(syntax: "Ctrl-n", description: "Go down"),
    HelpEntry(syntax: "Ctrl-p", description: "Go up"),
    HelpEntry(
      syntax: "Backspace", description: "Go left, or to the end of the previous line"
    ),
    HelpEntry(syntax: "Ctrl-h", description: "Same as Backspace"),
    HelpEntry(syntax: "l or Right", description: "Go right"),
    HelpEntry(syntax: "0 or Home", description: "Go to the first character of the line"),
    HelpEntry(syntax: "$ or End", description: "Go to the end of the line"),
    HelpEntry(syntax: "w", description: "Go forwards to the start of a word"),
    HelpEntry(syntax: "b", description: "Go backwards to the start of a word"),
    HelpEntry(syntax: "e", description: "Go forwards to the end of a word"),
    HelpEntry(syntax: "{", description: "Go to the previous blank line"),
    HelpEntry(syntax: "}", description: "Go to the next blank line"),
    HelpEntry(syntax: "gg", description: "Go to the first line"),
    HelpEntry(syntax: "G", description: "Go to the last line"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(syntax: "Ctrl-f", description: "Page down"),
    HelpEntry(syntax: "Ctrl-b", description: "Page up"),
    HelpEntry(syntax: "/", description: "Search forwards"),
    HelpEntry(syntax: "?", description: "Search backwards"),
    HelpEntry(syntax: "n", description: "Repeat the last search"),
    HelpEntry(syntax: "N", description: "Repeat the last search the other way"),
    HelpEntry(syntax: "*", description: "Search forwards for the word under cursor"),
    HelpEntry(syntax: "#", description: "Search backwards for the word under cursor"),
    HelpEntry(syntax: "v", description: "Start character-wise Visual selection"),
    HelpEntry(syntax: "V", description: "Start line-wise Visual selection"),
    HelpEntry(syntax: "Ctrl-v", description: "Start block-wise Visual selection"),
    HelpEntry(syntax: "r", description: "Refresh log content"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
    HelpEntry(syntax: "q", description: "Close Log Viewer"),
  ]
)

const PickerIntro* =
  "`:picker` lists what a source has, the best match of the query first, as Vim's\n" &
  "fuzzy matching ranks it: `files` the files under the working directory, as rg\n" &
  "lists them (ignore files honored, hidden files passed over; closing the picker\n" &
  "stops the listing, so a resume has the files found by then), `buffers` the\n" &
  "buffers, `oldfiles` the files edited before that are still there, `grep_string`\n" &
  "the lines of those files holding the word under the cursor, or with `visual` the\n" &
  "last Visual text on one line, as it is ('ignorecase' alone decides the case), by\n" &
  "file and line. In Visual mode, map it, as `\"Space g\" = \"picker grep_string\n" &
  "visual\"` under `[KeyMapping.VisualAll]`: `:picker` takes no range, so the\n" &
  "`'<,'>` that `:` puts there is refused. `live_grep` searches those files for the\n" &
  "regex typed, again as each key changes it, from its first character on, and\n" &
  "lists the hits by file and line, matched by no query, the first match in each\n" &
  "that is not blank lit, though maybe none in a long line. The regex is\n" &
  "Oniguruma's, not that of `/`, though `\\<` and `\\>` bound a word as in Vim, and\n" &
  "'ignorecase' and 'smartcase' decide the case as for `/`. Until the hits of the\n" &
  "regex typed come, Enter beeps rather than open an earlier regex's hit. One in\n" &
  "error leaves the earlier hits listed and says why. Beside the list, or under it\n" &
  "on a narrow screen, the selected item's file shows: its buffer as it is, or the\n" &
  "start of the file once the selection rests on it, a hit's line in the middle.\n" &
  "For `grep_string` and `live_grep` it lights the matches of the search listed, in\n" &
  "place of those of 'hlsearch', and for no source the uses of the word under the\n" &
  "cursor. Hits are of the files as saved, so in a buffer that differs from its\n" &
  "file a hit's line may have moved, as the preview's title then says. With\n" &
  "`[Picker] preview = false` none shows, nor on a screen too small for it, and\n" &
  "Shift-Down and Shift-Up then recall the query history as on the command line.\n" &
  "With `[Picker] fuzzy = false` each word of the query matches only unbroken and\n" &
  "the list keeps the source's order. With\n" &
  "`[Picker] sortOrder = \"descending\"` the best item is on the list's bottom row\n" &
  "and the rest go up from it; the keys still move down and up the screen. With\n" &
  "`[Picker] showHiddenFiles = true` `files` lists hidden files too, `.git`\n" &
  "included, and with `[Picker] showIgnoredFiles = true` ignored files too, as `rg\n" &
  "--no-ignore` does: a hidden file a `!` rule brought back then goes unless hidden\n" &
  "files are listed too. With `[Picker] ignore = [\"build/\", \"*.min.js\"]` those\n" &
  "globs, in rg's `--glob` format, leave matching files and directories out of\n" &
  "`files`, `grep_string` and `live_grep`; they win over `showHiddenFiles` and\n" &
  "`showIgnoredFiles`, and a glob starting with `!` is refused (write `\\!` for a\n" &
  "name starting with `!`; in TOML, write `\"\\\\!name\"` or `'\\!name'`).\n" &
  "`grep_string` and `live_grep` search the files `files`\n" &
  "lists. Each may list many more files, and hits in them, with `.git`, `.cache` or\n" &
  "`node_modules` and the like. With `[Picker] followSymlinks = true` `files` lists\n" &
  "a link to a file under the link's own path and the files under a link to a\n" &
  "directory, but not a link to a directory it is in or to one above the working\n" &
  "directory, as `..` at the top: the message log tells of each it passed over.\n" &
  "`files`, `grep_string` and `live_grep` list all there are, with no limit, and\n" &
  "hold them until another picker opens: a large tree, such as the home directory,\n" &
  "or a common word takes memory for each. A resume keeps the files listed before\n" &
  "the options changed, and a `live_grep` resumed searches with the options it\n" &
  "opened with. The query is edited as the command line is, but for these keys, or\n" &
  "in Normal mode, which Esc goes to. Command-line mappings (`cmap`) apply to the\n" &
  "query, and none in its Normal mode, which is for going through the list: it has\n" &
  "no motions but these, no operators but `dd` and `cc`, and no counts.\n"
  ## What comes before the keys of PickerCommands.

const PickerCommands*: HelpGroup = HelpGroup(
  ## The keys of a picker that differ from the command line's.
  entries: @[
    HelpEntry(syntax: "Enter", description: "Open the selected item"),
    HelpEntry(
      syntax: "Ctrl-v", description: "Open the selected item in a vertical split"
    ),
    HelpEntry(syntax: "Ctrl-x", description: "Open the selected item in a split"),
    HelpEntry(
      syntax: "Down or Ctrl-n",
      description: "Select the item below, the top one from the bottom",
    ),
    HelpEntry(
      syntax: "Up or Ctrl-p",
      description: "Select the item above, the bottom one from the top",
    ),
    HelpEntry(syntax: "Page Down", description: "Select the item a page down"),
    HelpEntry(syntax: "Page Up", description: "Select the item a page up"),
    HelpEntry(
      syntax: "Shift-Down",
      description:
        "Scroll the preview down half its height, with none shown recall a newer query",
    ),
    HelpEntry(
      syntax: "Shift-Up",
      description:
        "Scroll the preview up half its height, with none shown recall an older query",
    ),
    HelpEntry(
      syntax: "Ctrl-Up",
      description:
        "Recall an older query that starts with the text before the cursor, in Normal mode the whole query",
    ),
    HelpEntry(
      syntax: "Ctrl-Down",
      description:
        "Recall a newer query that starts with the same text, or that text after the newest",
    ),
    HelpEntry(
      syntax: "Ctrl-q",
      description: "Insert the next key as it is, or a character by its code",
    ),
    HelpEntry(syntax: "Esc", description: "Go to Normal mode"),
    HelpEntry(syntax: "Ctrl-c", description: "Close the picker"),
  ]
)

const PickerNormalCommands*: HelpGroup = HelpGroup(
  ## The keys of a picker's Normal mode, besides Enter and those of
  ## PickerCommands that move through the list, open in a split, scroll the
  ## preview or recall the history. Recalling, Ctrl-Up and Ctrl-Down go by
  ## the whole query, the character under the cursor too.
  entries: @[
    HelpEntry(
      syntax: "j or Ctrl-j",
      description: "Select the item below, the top one from the bottom",
    ),
    HelpEntry(
      syntax: "k", description: "Select the item above, the bottom one from the top"
    ),
    HelpEntry(syntax: "gg", description: "Select the item on the top row"),
    HelpEntry(syntax: "G", description: "Select the item on the bottom row"),
    HelpEntry(syntax: "Ctrl-d", description: "Select the item half a page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Select the item half a page up"),
    HelpEntry(syntax: "Ctrl-f", description: "Select the item a page down"),
    HelpEntry(syntax: "Ctrl-b", description: "Select the item a page up"),
    HelpEntry(syntax: "h or Left or Backspace", description: "Move the cursor left"),
    HelpEntry(syntax: "l or Right or Space", description: "Move the cursor right"),
    HelpEntry(syntax: "0 or Home", description: "Move the cursor to the start"),
    HelpEntry(syntax: "$ or End", description: "Move the cursor to the end"),
    HelpEntry(syntax: "i", description: "Type before the cursor"),
    HelpEntry(syntax: "a", description: "Type after the cursor"),
    HelpEntry(syntax: "I", description: "Type before the first non-blank"),
    HelpEntry(syntax: "A", description: "Type at the end"),
    HelpEntry(
      syntax: "x or Delete", description: "Delete the character under the cursor"
    ),
    HelpEntry(syntax: "dd", description: "Delete the whole query"),
    HelpEntry(syntax: "cc or S", description: "Delete the whole query, then type"),
    HelpEntry(
      syntax: "Esc", description: "End a pending d, c or g, or else close the picker"
    ),
    HelpEntry(syntax: "q or Ctrl-c", description: "Close the picker"),
  ]
)

const RecentFileModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Move selection down"),
    HelpEntry(syntax: "k or Up", description: "Move selection up"),
    HelpEntry(syntax: "Ctrl-j", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-n", description: "Move selection down"),
    HelpEntry(syntax: "Ctrl-p", description: "Move selection up"),
    HelpEntry(syntax: "gg", description: "Move to the first file"),
    HelpEntry(syntax: "G", description: "Move to the last file"),
    HelpEntry(syntax: "Ctrl-d", description: "Half page down"),
    HelpEntry(syntax: "Ctrl-u", description: "Half page up"),
    HelpEntry(syntax: "Enter", description: "Open the selected file"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
  ]
)

const DebugModeCommands*: HelpGroup = HelpGroup(
  entries: @[
    HelpEntry(syntax: "j or Down", description: "Scroll down"),
    HelpEntry(syntax: "k or Up", description: "Scroll up"),
    HelpEntry(syntax: "g or Home", description: "Go to top"),
    HelpEntry(syntax: "G or End", description: "Go to bottom"),
    HelpEntry(syntax: "Ctrl-d or Page Down", description: "Page down"),
    HelpEntry(syntax: "Ctrl-u or Page Up", description: "Page up"),
    HelpEntry(syntax: "q", description: "Close the debug viewer"),
    HelpEntry(syntax: ":", description: "Enter command mode"),
  ]
)

const ExitingHelpNames = @[
  "w", "q", "wq", "x", "q!", "qa", "qa!", "wqa", "wqa!", "w!", "wq!", "x!", "cq",
  "restart", "restart!",
]

const SetOptionForms*: seq[HelpEntry] = @[
  HelpEntry(
    syntax: "set {option}! / set inv{option}", description: "Toggle a boolean option"
  ),
  HelpEntry(
    syntax: "set {option}?",
    description:
      "Show an option's value, as `set {option}` alone does for a value option",
  ),
]

proc boolSetHead(spec: SetOptionSpec): string =
  result = "set " & spec.longName & " / set no" & spec.longName
  if spec.shortName.len > 0:
    result.add " (" & spec.shortName & "/no" & spec.shortName & ")"

proc valueSetHead(spec: SetOptionSpec): string =
  result =
    if spec.kind == sokChoice:
      "set " & spec.longName & "=name"
    else:
      "set " & spec.longName & "=number"
  if spec.shortName.len > 0:
    result.add " (" & spec.shortName & ")"

proc valueSetExample(spec: SetOptionSpec): string =
  ## Mirror of the hand-written "e.g. set X=N" / "set X=N.N" forms. Callers
  ## must filter out `sokBool` specs first — bool options have no value form.
  case spec.kind
  of sokInt:
    "set " & spec.longName & "=" & $spec.intExample
  of sokFloat:
    "set " & spec.longName & "=" & $spec.floatExample
  of sokChoice:
    "set " & spec.longName & "=" & spec.choices[^1]
  of sokBool:
    raiseAssert "valueSetExample called with bool spec: " & spec.longName

proc renderGroup*(g: HelpGroup, indent = 0): seq[HelpLine] =
  ## Render one blank-line-separated group with per-group left-column alignment.
  var width = g.minWidth
  for e in g.entries:
    if e.syntax.len > width:
      width = e.syntax.len
  for e in g.entries:
    result.add entryLine(indent, e.syntax, width, toPlainText(e.description))

proc helpEntriesFor(name: string): seq[HelpEntry] {.compileTime.} =
  ## Look up a command-line spec by name and return its `helpEntries`.
  ## Empty seq if the spec is not found or has no help entries.
  let s = findCommandLineCommand(name)
  if s.isSome:
    s.get.helpEntries
  else:
    @[]

proc renderEntries(entries: seq[HelpEntry]): seq[HelpLine] {.compileTime.} =
  renderGroup(HelpGroup(entries: entries))

proc renderExitingSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Exiting" section body (`:w`, `:q`, ... — one blank-line-less
  ## group, derived from `CommandLineCommandTable` filtered by the
  ## hand-curated `ExitingHelpNames` order).
  var entries: seq[HelpEntry]
  for name in ExitingHelpNames:
    entries.add helpEntriesFor(name)
  renderEntries(entries)

proc renderChangingModesSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Changing modes" section body.
  renderGroup(ChangingModesCommands)

proc renderNormalModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Normal mode" section body.
  renderGroup(NormalModeCommands)

proc renderBackupModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Backup mode" section body.
  renderGroup(BackupModeCommands)

proc renderRecoveryModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Recovery mode" section body.
  renderGroup(RecoveryModeCommands)

proc renderDiffModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Diff mode" section body.
  renderGroup(DiffModeCommands)

proc renderReferencesModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# References mode" section body.
  renderGroup(ReferencesModeCommands)

proc renderCallHierarchyModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Call hierarchy viewer mode" section body.
  renderGroup(CallHierarchyModeCommands)

proc renderRegisterSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Register" section body.
  renderGroup(RegisterCommands)

proc renderVisualModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Visual mode" section body.
  renderGroup(VisualModeCommands)

proc renderReplaceModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Replace mode" section body.
  renderGroup(ReplaceModeCommands)

proc renderInsertModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Insert mode" section body.
  renderGroup(InsertModeCommands)

proc renderCommandLineEditingSection*(): seq[HelpLine] {.compileTime.} =
  ## The "## Editing the command line" section body: its intro and its keys.
  prose(parseDescription(CommandLineEditingIntro).toPlainText) & textLine("") &
    renderGroup(CommandLineEditingCommands)

proc renderPickerSection*(): seq[HelpLine] {.compileTime.} =
  ## The "## Picker" section body: its intro and its keys, then those of its
  ## Normal mode.
  prose(parseDescription(PickerIntro).toPlainText) & textLine("") &
    renderGroup(PickerCommands) & textLine("") & prose("In Normal mode:") & textLine("") &
    renderGroup(PickerNormalCommands)

proc renderTerminalInputSection*(): seq[HelpLine] {.compileTime.} =
  ## The "## Terminal-Input sub-mode" body (just the key entry,
  ## not the narrative paragraph that precedes it).
  renderGroup(TerminalInputCommands)

proc renderTerminalNormalSection*(): seq[HelpLine] {.compileTime.} =
  ## The "## Terminal-Normal sub-mode" body.
  renderGroup(TerminalNormalCommands)

proc renderFilerModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Filer mode" section body.
  renderGroup(FilerModeCommands)

proc renderFileTreeModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# FileTree mode" section body.
  renderGroup(FileTreeModeCommands)

proc renderBufferManagerModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Buffer manager mode" section body.
  renderGroup(BufferManagerModeCommands)

proc renderBookmarkManagerModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Bookmark manager mode" section body.
  renderGroup(BookmarkManagerModeCommands)

proc renderDocumentSymbolModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Document symbol viewer mode" section body.
  renderGroup(DocumentSymbolModeCommands)

proc renderConfigModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Configuration mode" section body.
  renderGroup(ConfigModeCommands)

proc renderLogViewerModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Log viewer mode" section body.
  renderGroup(LogViewerModeCommands)

proc renderRecentFileModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Recent file mode" section body.
  renderGroup(RecentFileModeCommands)

proc renderDebugModeSection*(): seq[HelpLine] {.compileTime.} =
  ## The "# Debug mode" section body.
  renderGroup(DebugModeCommands)

proc renderCommandModeHead*(): seq[HelpLine] {.compileTime.} =
  ## "# Command mode" groups that appear *before* the `set` options block.
  ## Each group is built by concatenating `CommandLineSpecialHelp` entries
  ## (for non-alias special syntax like `number`, `! shell command`,
  ## `%s/.../`) and per-name lookups from `CommandLineCommandTable`.
  let groups: seq[seq[HelpEntry]] = @[
    @[
      CommandLineSpecialHelp.lineNumber, CommandLineSpecialHelp.lineAddress,
      CommandLineSpecialHelp.shellCommand, CommandLineSpecialHelp.filter,
    ] & helpEntriesFor("bg") & helpEntriesFor("man"),
    helpEntriesFor("e") & helpEntriesFor("saveas") & helpEntriesFor("ene") &
      helpEntriesFor("new") & helpEntriesFor("vnew"),
    helpEntriesFor("undo") & helpEntriesFor("redo"),
    @[CommandLineSpecialHelp.substitute] & helpEntriesFor("delete") &
      @[CommandLineSpecialHelp.deleteAll, CommandLineSpecialHelp.deleteRange],
    helpEntriesFor("ls") & helpEntriesFor("b") & helpEntriesFor("bprev") &
      helpEntriesFor("bnext") & helpEntriesFor("bfirst") & helpEntriesFor("blast") &
      helpEntriesFor("bd") & helpEntriesFor("vs") & helpEntriesFor("sp") &
      helpEntriesFor("close") & helpEntriesFor("only") & helpEntriesFor("filetree") &
      helpEntriesFor("filer") & helpEntriesFor("cd") & helpEntriesFor("pwd"),
    helpEntriesFor("tabnew") & helpEntriesFor("tabnext") & helpEntriesFor("tabprevious") &
      helpEntriesFor("tabfirst") & helpEntriesFor("tablast") & helpEntriesFor(
      "tabclose"
    ) & helpEntriesFor("tabonly") & helpEntriesFor("tabmove") & helpEntriesFor("tabs"),
    helpEntriesFor("theme") & helpEntriesFor("syntax") & helpEntriesFor("nohlsearch") &
      helpEntriesFor("stripwhitespace"),
  ]
  for i, entries in groups:
    if i > 0:
      result.add textLine("")
    result.add renderEntries(entries)

proc renderCommandModeTail*(): seq[HelpLine] {.compileTime.} =
  ## "# Command mode" groups that appear *after* the `set` options block.
  let groups: seq[seq[HelpEntry]] = @[
    helpEntriesFor("build") & helpEntriesFor("lspfold") & helpEntriesFor("lspformat"),
    helpEntriesFor("jobs"),
    helpEntriesFor("log") & helpEntriesFor("lsplog"),
    helpEntriesFor("lsprestart") & helpEntriesFor("lspcallhierarchyincoming") &
      helpEntriesFor("lspcallhierarchyoutgoing"),
    helpEntriesFor("help"),
    helpEntriesFor("putconfigfile"),
    helpEntriesFor("moerc"),
    helpEntriesFor("quickrun"),
    helpEntriesFor("recent"),
    helpEntriesFor("picker"),
    helpEntriesFor("backup"),
    helpEntriesFor("recover"),
    helpEntriesFor("config"),
    helpEntriesFor("debug"),
    helpEntriesFor("jump"),
    helpEntriesFor("terminal"),
    helpEntriesFor("changes"),
    helpEntriesFor("registers"),
    helpEntriesFor("bookmarks"),
    helpEntriesFor("version"),
    helpEntriesFor("conflictnext") & helpEntriesFor("conflictprev"),
  ]
  for i, entries in groups:
    if i > 0:
      result.add textLine("")
    result.add renderEntries(entries)

proc renderSetOptionsSection*(): seq[HelpLine] {.compileTime.} =
  ## The `set X! / set X?` forms and the `set X / set noX (sx/nosx) - desc`
  ## block, followed by `set X=number (sx) - desc; e.g. set X=N` value
  ## options. The option rows are driven by the canonical `SetOptionTable`
  ## from `setting_options`.
  var width = 0
  for form in SetOptionForms:
    width = max(width, form.syntax.len)
  for spec in SetOptionTable:
    if spec.kind == sokBool:
      let h = boolSetHead(spec)
      if h.len > width:
        width = h.len
  for form in SetOptionForms:
    result.add entryLine(0, form.syntax, width, toPlainText(form.description))
  for spec in SetOptionTable:
    if spec.kind != sokBool:
      continue
    result.add entryLine(0, boolSetHead(spec), width, toPlainText(spec.description))

  var vwidth = 0
  for spec in SetOptionTable:
    if spec.kind == sokBool:
      continue
    let h = valueSetHead(spec)
    if h.len > vwidth:
      vwidth = h.len
  for spec in SetOptionTable:
    if spec.kind == sokBool:
      continue
    result.add entryLine(
      0,
      valueSetHead(spec),
      vwidth,
      if spec.kind == sokChoice:
        toPlainText(spec.description) & "; name is " & spec.choices.join(" or ")
      else:
        toPlainText(spec.description) & "; e.g. " & valueSetExample(spec),
    )
