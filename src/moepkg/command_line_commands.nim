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

## Canonical metadata for every `:xxx` command-line command.
##
## `CommandLineCommandTable` is the single source of truth consumed by:
## - `command_config.nim:loadDefaultConfig` for parser alias registration
## - `command_config.nim:CommandNameTable` for TOML config canonical-name resolution
## - `command_completion.nim:CommandDescriptions` for the completion popup
## - `help_generator.nim:renderExitingSection` /
##   `renderCommandLineHead` / `renderCommandLineTail` for help text rendering
##
## Adding a new command alias means appending one entry here. No other
## file needs to be updated unless a new `CommandLineAction` enum value is
## also introduced (which still lives in `command_line/types.nim`). The
## default field values make the entry a runnable `:name`.

import std/[options, strutils, tables]

import command_line/types, help_description

descriptionFromStringConverter()

type
  HelpEntry* = object ## A single line in the help text.
    syntax*: string
      ## Left of the dash, e.g. `":w"`, `"e filename"`, `"%s/keyword1/keyword2/"`.
    description*: Description
      ## Right of the dash. A `string → Description` converter in
      ## `help_description.nim` parses markdown backticks into code
      ## segments at construction time, so plain-string literals here
      ## still compile.

  RangeUse* = enum
    ## What a command makes of a range in front of its name.
    ruForbidden ## It takes none (E481)
    ruUnsupported ## It takes one in Vim, but not here
    ruTaken

  CommandLineCommandSpec* = object
    name*: string
      ## Lookup key. Short alias (`q`) and long alias (`quit`) live as
      ## separate specs since they have different roles.
    completionDescription*: string
      ## Shown in the completion popup. Empty string means "not in
      ## completion".
    helpEntries*: seq[HelpEntry]
      ## Lines emitted in help text. Empty = no help line. Multi-usage
      ## families (e.g. `:e`) have multiple entries.
    action*: Option[CommandLineAction]
      ## Parser dispatch target. `none` for help-only display variants
      ## (`q!`, `wqa!` etc. — the parser treats `!` as a flag on the bare
      ## command).
    isCanonicalLong*: bool
      ## When `true`, this spec's `name` is the canonical long form used
      ## in TOML `[CommandAliases]` config and exposed via `CommandNameTable`.
      ## Exactly one spec per action should set this to `true`.
    isTomlOnly*: bool
      ## When `true`, the name is not registered as a runtime `:name`
      ## command; it exists purely as a TOML `[CommandAliases]` RHS target,
      ## exposed via `CommandNameTable`. Implies `isCanonicalLong`. Reserved
      ## for moe-specific descriptive names (`save`, `buffernext`,
      ## `editconfigfile`, ...); a long form that is also a real Vim command
      ## name (`quit`, `edit`, `vsplit`, ...) stays runnable.
    takesFilePath*: bool
      ## When `true`, completion offers file paths when the user types
      ## `:<name> <prefix>`. Must not be set on an `isTomlOnly` spec.
      ## Derived as `command_completion.FilePathCommands`.
    completesDirectories*: bool
      ## When `true`, that completion lists directories only, as for `:cd`.
      ## Implies `takesFilePath`. Derived as
      ## `command_completion.DirectoryCommands`.
    completesAfter*: string
      ## The command this one comes after in the completion of what both begin
      ## with, though its shorter name would put it first. Derived as
      ## `command_completion.CompletesAfter`.
    keymapBaseDescription*: string
      ## When non-empty, this spec is a keymap RHS target. The description
      ## shown to users is built as
      ## `keymapBaseDescription & " (:" & cmdlineName & ")"`, where
      ## `cmdlineName` is this spec's own `name`, or for an `isTomlOnly`
      ## spec the shortest runnable name for the same action, preferring
      ## the ones that declare this exact `keymapBaseDescription`.
      ## Derived as `command_config.keyMappableCommandModeAliases`.
    minAbbrev*: int
      ## When positive, the parser accepts `name` cut down to this many
      ## characters or more, as Vim's `:ve[rsion]`. Those forms are not aliases:
      ## they stay out of the popup, and work only while `name` runs this
      ## spec's action. Derived as `CommandAbbreviations`.
    rangeUse*: RangeUse
      ## Set on the spec with `isCanonicalLong`. Derived as `RangeUses`.

const CommandLineCommandTable*: seq[CommandLineCommandSpec] = @[
  # Quit / save (Exiting section)
  CommandLineCommandSpec(
    name: "q",
    completionDescription: "Quit",
    helpEntries: @[HelpEntry(syntax: ":q", description: "Quit")],
    action: some(claQuit),
    isCanonicalLong: false,
    keymapBaseDescription: "Quit",
  ),
  CommandLineCommandSpec(
    name: "quit",
    completionDescription: "Quit",
    helpEntries: @[],
    action: some(claQuit),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Quit",
  ),
  CommandLineCommandSpec(
    name: "q!",
    completionDescription: "",
    helpEntries: @[HelpEntry(syntax: ":q!", description: "Force quit")],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "qa",
    completionDescription: "Quit all windows",
    helpEntries: @[HelpEntry(syntax: ":qa", description: "Quit all windows")],
    action: some(claQuitAll),
    isCanonicalLong: false,
    keymapBaseDescription: "Quit all",
  ),
  CommandLineCommandSpec(
    name: "quitall",
    completionDescription: "Quit all windows",
    helpEntries: @[],
    action: some(claQuitAll),
    isCanonicalLong: true,
    keymapBaseDescription: "Quit all",
  ),
  CommandLineCommandSpec(
    name: "qa!",
    completionDescription: "",
    helpEntries: @[HelpEntry(syntax: ":qa!", description: "Force quit all windows")],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "cq",
    completionDescription: "Quit with non-zero exit code",
    helpEntries:
      @[HelpEntry(syntax: ":cq", description: "Quit with non-zero exit code")],
    action: some(claCquit),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "cquit",
    completionDescription: "Quit with non-zero exit code",
    helpEntries: @[],
    action: some(claCquit),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "restart",
    completionDescription:
      "Quit all windows and start moe again with the files and options it was started with (+ commands are not run again)",
    helpEntries: @[
      HelpEntry(
        syntax: ":restart",
        description:
          "Quit all windows and start moe again with the files and options it was started with (+ commands are not run again)",
      )
    ],
    action: some(claRestart),
    isCanonicalLong: true,
    keymapBaseDescription: "Restart moe",
  ),
  CommandLineCommandSpec(
    name: "restart!",
    completionDescription: "",
    helpEntries: @[
      HelpEntry(
        syntax: ":restart!",
        description: "Discard changes, quit all windows and start moe again",
      )
    ],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "w",
    completionDescription: "Write file",
    helpEntries: @[HelpEntry(syntax: ":w", description: "Write file")],
    action: some(claSave),
    isCanonicalLong: false,
    takesFilePath: true,
    keymapBaseDescription: "Save current buffer",
  ),
  CommandLineCommandSpec(
    name: "save",
    completionDescription: "",
    helpEntries: @[],
    action: some(claSave),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
    keymapBaseDescription: "Save current buffer",
  ),
  CommandLineCommandSpec(
    name: "w!",
    completionDescription: "",
    helpEntries: @[HelpEntry(syntax: ":w!", description: "Force write")],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "wa",
    completionDescription: "Write all files",
    helpEntries: @[],
    action: some(claSaveAll),
    isCanonicalLong: false,
    keymapBaseDescription: "Save all buffers",
  ),
  CommandLineCommandSpec(
    name: "saveall",
    completionDescription: "",
    helpEntries: @[],
    action: some(claSaveAll),
    isCanonicalLong: true,
    isTomlOnly: true,
    keymapBaseDescription: "Save all buffers",
  ),
  CommandLineCommandSpec(
    name: "write",
    completionDescription: "Write file",
    helpEntries: @[],
    action: some(claSave),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "saveas",
    completionDescription: "Write to filename and edit it",
    # `:w filename` is listed here, by the other file commands: `:w`'s own entries
    # go to the Exiting table, which renders its syntax as keys.
    helpEntries: @[
      HelpEntry(syntax: "saveas filename", description: "Write to filename and edit it"),
      HelpEntry(
        syntax: "saveas! filename",
        description: "Write to filename even if it exists, and edit it",
      ),
      HelpEntry(
        syntax: "w filename",
        description: "Write a copy to filename; a buffer without a name takes it",
      ),
    ],
    action: some(claSaveAs),
    isCanonicalLong: true,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "wq",
    completionDescription: "Write and close the window",
    helpEntries: @[HelpEntry(syntax: ":wq", description: "Write and close the window")],
    action: some(claSaveAndQuit),
    isCanonicalLong: false,
    takesFilePath: true,
    keymapBaseDescription: "Save and close the window",
  ),
  CommandLineCommandSpec(
    name: "saveandquit",
    completionDescription: "",
    helpEntries: @[],
    action: some(claSaveAndQuit),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "wq!",
    completionDescription: "",
    helpEntries:
      @[HelpEntry(syntax: ":wq!", description: "Force write and close the window")],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "x",
    completionDescription: "Write if modified and close the window",
    helpEntries: @[
      HelpEntry(
        syntax: ":x or :xit", description: "Write if modified and close the window"
      )
    ],
    action: some(claSaveIfModifiedAndQuit),
    isCanonicalLong: false,
    takesFilePath: true,
    keymapBaseDescription: "Save if modified and close the window",
  ),
  CommandLineCommandSpec(
    name: "xit",
    completionDescription: "Write if modified and close the window",
    helpEntries: @[],
    action: some(claSaveIfModifiedAndQuit),
    isCanonicalLong: true,
    takesFilePath: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Save if modified and close the window",
  ),
  CommandLineCommandSpec(
    name: "x!",
    completionDescription: "",
    helpEntries: @[
      HelpEntry(
        syntax: ":x!", description: "Force write if modified and close the window"
      )
    ],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "wqa",
    completionDescription: "Write and quit all windows",
    helpEntries: @[HelpEntry(syntax: ":wqa", description: "Write and quit all windows")],
    action: some(claSaveAllAndQuit),
    isCanonicalLong: false,
    keymapBaseDescription: "Save all and quit",
  ),
  CommandLineCommandSpec(
    name: "saveallandquit",
    completionDescription: "",
    helpEntries: @[],
    action: some(claSaveAllAndQuit),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "wqa!",
    completionDescription: "",
    helpEntries:
      @[HelpEntry(syntax: ":wqa!", description: "Force write and quit all windows")],
    action: none(CommandLineAction),
    isCanonicalLong: false,
  ),
  # Edit / open file (multi-usage `:e`)
  CommandLineCommandSpec(
    name: "e",
    completionDescription: "Open file",
    helpEntries: @[
      HelpEntry(syntax: "e filename", description: "Open file"),
      HelpEntry(
        syntax: "e", description: "Reload current file (error if unsaved changes)"
      ),
      HelpEntry(
        syntax: "e!", description: "Force reload current file (discard unsaved changes)"
      ),
      HelpEntry(
        syntax: "e! filename", description: "Open file (discard unsaved changes)"
      ),
    ],
    action: some(claEdit),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "edit",
    completionDescription: "Open file",
    helpEntries: @[],
    action: some(claEdit),
    isCanonicalLong: true,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "ene",
    completionDescription: "Create a new empty buffer",
    helpEntries: @[HelpEntry(syntax: "ene", description: "Create a new empty buffer")],
    action: some(claEnew),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "enew",
    completionDescription: "Create a new empty buffer",
    helpEntries: @[],
    action: some(claEnew),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "new",
    completionDescription: "Create a new empty buffer in a horizontally split window",
    helpEntries: @[
      HelpEntry(
        syntax: "new",
        description: "Create a new empty buffer in a horizontally split window",
      )
    ],
    action: some(claNew),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "vnew",
    completionDescription: "Create a new empty buffer in a vertically split window",
    helpEntries: @[
      HelpEntry(
        syntax: "vnew",
        description: "Create a new empty buffer in a vertically split window",
      )
    ],
    action: some(claVnew),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  # Edit history
  CommandLineCommandSpec(
    name: "u",
    completionDescription: "Undo the last change",
    helpEntries: @[],
    action: some(claUndo),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "undo",
    completionDescription: "Undo the last change",
    helpEntries: @[HelpEntry(syntax: "undo", description: "Undo the last change")],
    action: some(claUndo),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "redo",
    completionDescription: "Redo the last undone change",
    helpEntries:
      @[HelpEntry(syntax: "redo", description: "Redo the last undone change")],
    action: some(claRedo),
    isCanonicalLong: true,
  ),
  # Substitute / delete lines
  CommandLineCommandSpec(
    name: "s",
    completionDescription: "Substitute",
    helpEntries: @[],
    action: some(claSubstitute),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "substitute",
    completionDescription: "Substitute",
    helpEntries: @[],
    action: some(claSubstitute),
    isCanonicalLong: true,
    rangeUse: ruTaken,
    minAbbrev: 2,
  ),
  CommandLineCommandSpec(
    name: "delete",
    completionDescription: "Delete current line and copy to register",
    helpEntries: @[
      HelpEntry(
        syntax: "delete", description: "Delete current line and copy to register"
      )
    ],
    action: some(claDeleteLines),
    isCanonicalLong: true,
    rangeUse: ruTaken,
  ),
  # Window split (multi-usage `:vs` / `:sp`)
  CommandLineCommandSpec(
    name: "vs",
    completionDescription: "Vertical split window",
    helpEntries: @[
      HelpEntry(syntax: "vs", description: "Vertical split window"),
      HelpEntry(syntax: "vs filename", description: "Open in a vertical split window"),
    ],
    action: some(claVSplit),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "vsplit",
    completionDescription: "Vertical split window",
    helpEntries: @[],
    action: some(claVSplit),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "sp",
    completionDescription: "Horizontal split window",
    helpEntries: @[
      HelpEntry(syntax: "sp", description: "Horizontal split window"),
      HelpEntry(syntax: "sp filename", description: "Open in a horizontal split window"),
    ],
    action: some(claHSplit),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "hsplit",
    completionDescription: "Horizontal split window",
    helpEntries: @[],
    action: some(claHSplit),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "split",
    completionDescription: "Horizontal split window",
    helpEntries: @[],
    action: some(claHSplit),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "close",
    completionDescription: "Close current window",
    helpEntries: @[HelpEntry(syntax: "clo[se]", description: "Close current window")],
    action: some(claClose),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    minAbbrev: 3,
  ),
  CommandLineCommandSpec(
    name: "only",
    completionDescription: "Close all other windows",
    helpEntries: @[HelpEntry(syntax: "only", description: "Close all other windows")],
    action: some(claOnlyWindow),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  # Tab pages
  CommandLineCommandSpec(
    name: "tabnew",
    completionDescription: "Open a new tab page",
    helpEntries: @[
      HelpEntry(syntax: "tabnew", description: "Open a new tab page"),
      HelpEntry(syntax: "tabnew filename", description: "Open a file in a new tab page"),
    ],
    action: some(claTabNew),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    takesFilePath: true,
    keymapBaseDescription: "Open a new tab page",
  ),
  CommandLineCommandSpec(
    name: "tabedit",
    completionDescription: "Open a new tab page",
    helpEntries: @[],
    action: some(claTabNew),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "tabe",
    completionDescription: "Open a new tab page",
    helpEntries: @[],
    action: some(claTabNew),
    isCanonicalLong: false,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "tabnext",
    completionDescription: "Go to the next tab page",
    helpEntries: @[
      HelpEntry(syntax: "tabnext", description: "Go to the next tab page"),
      HelpEntry(
        syntax: "tabnext {number|+N|-N|$|#}",
        description:
          "Go to a tab page by number, N to the right or left, the last, or the one last gone from",
      ),
    ],
    action: some(claTabNext),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Go to the next tab page",
  ),
  CommandLineCommandSpec(
    name: "tabn",
    completionDescription: "Go to the next tab page",
    helpEntries: @[],
    action: some(claTabNext),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabprevious",
    completionDescription: "Go to the previous tab page",
    helpEntries: @[
      HelpEntry(syntax: "tabprevious", description: "Go to the previous tab page"),
      HelpEntry(syntax: "tabprevious N", description: "Go N tab pages to the left"),
    ],
    action: some(claTabPrevious),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Go to the previous tab page",
  ),
  CommandLineCommandSpec(
    name: "tabp",
    completionDescription: "Go to the previous tab page",
    helpEntries: @[],
    action: some(claTabPrevious),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabNext",
    completionDescription: "Go to the previous tab page",
    helpEntries: @[],
    action: some(claTabPrevious),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabfirst",
    completionDescription: "Go to the first tab page",
    helpEntries:
      @[HelpEntry(syntax: "tabfirst", description: "Go to the first tab page")],
    action: some(claTabFirst),
    isCanonicalLong: true,
    keymapBaseDescription: "Go to the first tab page",
  ),
  CommandLineCommandSpec(
    name: "tablast",
    completionDescription: "Go to the last tab page",
    helpEntries: @[HelpEntry(syntax: "tablast", description: "Go to the last tab page")],
    action: some(claTabLast),
    isCanonicalLong: true,
    keymapBaseDescription: "Go to the last tab page",
  ),
  CommandLineCommandSpec(
    name: "tabclose",
    completionDescription: "Close the tab page",
    helpEntries: @[
      HelpEntry(syntax: "tabclose", description: "Close the tab page"),
      HelpEntry(
        syntax: "tabclose {number|+N|-N|$|#}",
        description: "Close another tab page, named as for `tabnext`",
      ),
    ],
    action: some(claTabClose),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Close the tab page",
  ),
  CommandLineCommandSpec(
    name: "tabc",
    completionDescription: "Close the tab page",
    helpEntries: @[],
    action: some(claTabClose),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabonly",
    completionDescription: "Close all other tab pages",
    helpEntries: @[
      HelpEntry(syntax: "tabonly", description: "Close all other tab pages"),
      HelpEntry(
        syntax: "tabonly {number|+N|-N|$|#}",
        description: "Close all tab pages but the one named as for `tabnext`",
      ),
    ],
    action: some(claTabOnly),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Close all other tab pages",
  ),
  CommandLineCommandSpec(
    name: "tabo",
    completionDescription: "Close all other tab pages",
    helpEntries: @[],
    action: some(claTabOnly),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabmove",
    completionDescription: "Move the tab page",
    helpEntries: @[
      HelpEntry(syntax: "tabmove", description: "Move the tab page"),
      HelpEntry(
        syntax: "tabmove {number|+N|-N|$|#}",
        description:
          "Move the tab page after the one numbered (0 for first), N to the right or left, last, or after the one last gone from",
      ),
    ],
    action: some(claTabMove),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "tabm",
    completionDescription: "Move the tab page",
    helpEntries: @[],
    action: some(claTabMove),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "tabs",
    completionDescription: "List the tab pages and their windows",
    helpEntries:
      @[HelpEntry(syntax: "tabs", description: "List the tab pages and their windows")],
    action: some(claTabs),
    isCanonicalLong: true,
  ),
  # Buffer management
  CommandLineCommandSpec(
    name: "ls",
    completionDescription: "Display all buffers",
    helpEntries: @[HelpEntry(syntax: "ls", description: "Display all buffers")],
    action: some(claBufferManager),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "buffermanager",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferManager),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "b",
    completionDescription: "Switch to buffer",
    helpEntries:
      @[HelpEntry(syntax: "b {number|name|#}", description: "Switch to buffer")],
    action: some(claBuffer),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "buffer",
    completionDescription: "Switch to buffer",
    helpEntries: @[],
    action: some(claBuffer),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "bn",
    completionDescription: "Show the next buffer in this window",
    helpEntries: @[],
    action: some(claBufferNext),
    isCanonicalLong: false,
    keymapBaseDescription: "Show next buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bnext",
    completionDescription: "Show the next buffer in this window",
    helpEntries:
      @[HelpEntry(syntax: "bnext", description: "Show the next buffer in this window")],
    action: some(claBufferNext),
    isCanonicalLong: false,
    keymapBaseDescription: "Show next buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "buffernext",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferNext),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "bp",
    completionDescription: "Show the previous buffer in this window",
    helpEntries: @[],
    action: some(claBufferPrev),
    isCanonicalLong: false,
    keymapBaseDescription: "Show previous buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bprev",
    completionDescription: "Show the previous buffer in this window",
    helpEntries: @[
      HelpEntry(syntax: "bprev", description: "Show the previous buffer in this window")
    ],
    action: some(claBufferPrev),
    isCanonicalLong: false,
    keymapBaseDescription: "Show previous buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bprevious",
    completionDescription: "Show the previous buffer in this window",
    helpEntries: @[],
    action: some(claBufferPrev),
    isCanonicalLong: false,
    keymapBaseDescription: "Show previous buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bufferprev",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferPrev),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "bf",
    completionDescription: "Show the first buffer in this window",
    helpEntries: @[],
    action: some(claBufferFirst),
    isCanonicalLong: false,
    keymapBaseDescription: "Show first buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bfirst",
    completionDescription: "Show the first buffer in this window",
    helpEntries: @[
      HelpEntry(syntax: "bfirst", description: "Show the first buffer in this window")
    ],
    action: some(claBufferFirst),
    isCanonicalLong: false,
    keymapBaseDescription: "Show first buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "brewind",
    completionDescription: "Show the first buffer in this window",
    helpEntries: @[],
    action: some(claBufferFirst),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "bufferfirst",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferFirst),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "bl",
    completionDescription: "Show the last buffer in this window",
    helpEntries: @[],
    action: some(claBufferLast),
    isCanonicalLong: false,
    keymapBaseDescription: "Show last buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "blast",
    completionDescription: "Show the last buffer in this window",
    helpEntries:
      @[HelpEntry(syntax: "blast", description: "Show the last buffer in this window")],
    action: some(claBufferLast),
    isCanonicalLong: false,
    keymapBaseDescription: "Show last buffer in this window",
  ),
  CommandLineCommandSpec(
    name: "bufferlast",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferLast),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "bd",
    completionDescription: "Delete buffer",
    helpEntries: @[
      HelpEntry(syntax: "bd [number|name|#]", description: "Delete buffer"),
      HelpEntry(
        syntax: "bd! [number|name|#]",
        description: "Delete buffer, discarding unsaved changes or ending its job",
      ),
    ],
    action: some(claBufferDelete),
    isCanonicalLong: false,
    keymapBaseDescription: "Delete current buffer",
  ),
  CommandLineCommandSpec(
    name: "bdelete",
    completionDescription: "Delete buffer",
    helpEntries: @[],
    action: some(claBufferDelete),
    isCanonicalLong: false,
    keymapBaseDescription: "Delete current buffer",
  ),
  CommandLineCommandSpec(
    name: "bufferdelete",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBufferDelete),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    isTomlOnly: true,
  ),
  # Picker
  CommandLineCommandSpec(
    name: "picker",
    completionDescription: "Pick from a list filtered as you type; e.g. picker files",
    helpEntries: @[
      HelpEntry(
        syntax: "picker source",
        description: "Pick from a list filtered as you type; e.g. `picker files`",
      ),
      HelpEntry(
        syntax: "picker source -- query",
        description:
          "Pick, the query starting as `query`; e.g. `picker oldfiles -- src`",
      ),
      HelpEntry(
        syntax: "picker grep_string visual",
        description: "Pick from the lines holding the last Visual text",
      ),
      HelpEntry(
        syntax: "picker live_grep -- regex",
        description:
          "Pick from the lines matching `regex`, searched again as it is typed",
      ),
      HelpEntry(syntax: "picker", description: "Pick a source to pick from"),
      HelpEntry(
        syntax: "picker resume",
        description: "Go back to the last picker as it was left",
      ),
    ],
    action: some(claPicker),
    isCanonicalLong: true,
    keymapBaseDescription: "Pick from a list filtered as you type",
  ),
  # File tree sidebar (multi-usage)
  CommandLineCommandSpec(
    name: "filetree",
    completionDescription: "Toggle FileTree sidebar",
    helpEntries: @[
      HelpEntry(syntax: "filetree", description: "Toggle FileTree sidebar"),
      HelpEntry(
        syntax: "filetree path",
        description: "Toggle FileTree sidebar with specified root path",
      ),
    ],
    action: some(claFileTree),
    isCanonicalLong: true,
    takesFilePath: true,
    keymapBaseDescription: "Toggle FileTree sidebar",
  ),
  # Theme / search / whitespace
  CommandLineCommandSpec(
    name: "theme",
    completionDescription: "Change color theme; e.g. theme default",
    helpEntries: @[
      HelpEntry(
        syntax: "theme themeName",
        description: "Change color theme; e.g. `theme default`",
      ),
      HelpEntry(syntax: "theme", description: "Show the current color theme"),
    ],
    action: some(claTheme),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "syntax",
    completionDescription: "Turn syntax highlighting on (or enable) or off everywhere",
    helpEntries: @[
      HelpEntry(
        syntax: "sy[ntax] on|off",
        description: "Turn syntax highlighting on (or `enable`) or off everywhere",
      )
    ],
    action: some(claSyntax),
    isCanonicalLong: true,
    minAbbrev: 2,
  ),
  CommandLineCommandSpec(
    name: "nohlsearch",
    completionDescription: "Hide search highlights until the next search",
    helpEntries: @[
      HelpEntry(
        syntax: "noh[lsearch]",
        description: "Hide search highlights until the next search",
      )
    ],
    action: some(claClearSearchHighlight),
    isCanonicalLong: true,
    minAbbrev: 3,
  ),
  CommandLineCommandSpec(
    name: "stripwhitespace",
    completionDescription: "Delete trailing spaces",
    helpEntries:
      @[HelpEntry(syntax: "stripwhitespace", description: "Delete trailing spaces")],
    action: some(claStripWhitespace),
    isCanonicalLong: true,
  ),
  # Set (no help entry — handled separately)
  CommandLineCommandSpec(
    name: "set",
    completionDescription: "Set option",
    helpEntries: @[],
    action: some(claSet),
    isCanonicalLong: true,
  ),
  # Build / LSP / log
  CommandLineCommandSpec(
    name: "build",
    completionDescription: "Build the current buffer",
    helpEntries: @[HelpEntry(syntax: "build", description: "Build the current buffer")],
    action: some(claBuild),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lspfold",
    completionDescription: "LSP Folding Range",
    helpEntries: @[HelpEntry(syntax: "lspfold", description: "LSP Folding Range")],
    action: some(claLspFold),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lspformat",
    completionDescription: "LSP Document Formatting",
    helpEntries:
      @[HelpEntry(syntax: "lspformat", description: "LSP Document Formatting")],
    action: some(claLspFormat),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "log",
    completionDescription: "Open a log viewer for editor log",
    helpEntries:
      @[HelpEntry(syntax: "log", description: "Open a log viewer for editor log")],
    action: some(claLogViewer),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
  ),
  CommandLineCommandSpec(
    name: "messages",
    completionDescription: "Open a log viewer for editor log",
    helpEntries: @[],
    action: some(claLogViewer),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "jobs",
    completionDescription: "List the external commands running or queued",
    helpEntries: @[
      HelpEntry(
        syntax: "jobs", description: "List the external commands running or queued"
      ),
      HelpEntry(
        syntax: "jobs!", description: "Stop every external command running or queued"
      ),
    ],
    action: some(claJobs),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lsplog",
    completionDescription: "Open a log viewer for LSP log",
    helpEntries:
      @[HelpEntry(syntax: "lsplog", description: "Open a log viewer for LSP log")],
    action: some(claLspLog),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lsprestart",
    completionDescription: "Restart the current LSP server",
    helpEntries:
      @[HelpEntry(syntax: "lsprestart", description: "Restart the current LSP server")],
    action: some(claLspRestart),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lspcallhierarchyincoming",
    completionDescription: "Show incoming calls (callers) at cursor",
    helpEntries: @[
      HelpEntry(
        syntax: "lspcallhierarchyincoming",
        description: "Show incoming calls (callers) at cursor",
      )
    ],
    action: some(claLspCallHierarchyIncoming),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lspcallhierarchyoutgoing",
    completionDescription: "Show outgoing calls (callees) at cursor",
    helpEntries: @[
      HelpEntry(
        syntax: "lspcallhierarchyoutgoing",
        description: "Show outgoing calls (callees) at cursor",
      )
    ],
    action: some(claLspCallHierarchyOutgoing),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "lspexecommand",
    completionDescription: "Execute LSP command",
    helpEntries: @[],
    action: some(claLspExecuteCommand),
    isCanonicalLong: true,
  ),
  # Misc single-entry
  CommandLineCommandSpec(
    name: "help",
    completionDescription: "Open this help",
    helpEntries: @[HelpEntry(syntax: "help", description: "Open this help")],
    action: some(claHelp),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "putconfigfile",
    completionDescription: "Write the settings to the configuration file",
    helpEntries: @[
      HelpEntry(
        syntax: "putconfigfile",
        description: "Write the settings to the configuration file",
      ),
      HelpEntry(
        syntax: "putconfigfile!",
        description:
          "Write the settings to the configuration file, dropping what changed in it outside",
      ),
    ],
    action: some(claPutConfigFile),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "moerc",
    completionDescription: "Open the configuration file (moerc.toml) for editing",
    helpEntries: @[
      HelpEntry(
        syntax: "moerc",
        description: "Open the configuration file (moerc.toml) for editing",
      )
    ],
    action: some(claEditConfigFile),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "editconfigfile",
    completionDescription: "",
    helpEntries: @[],
    action: some(claEditConfigFile),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "quickrun",
    completionDescription: "Quick run",
    helpEntries: @[HelpEntry(syntax: "quickrun", description: "Quick run")],
    action: some(claQuickRun),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "recent",
    completionDescription: "Open recent file selection mode (Only supported on Linux)",
    helpEntries: @[
      HelpEntry(
        syntax: "recent",
        description: "Open recent file selection mode (Only supported on Linux)",
      )
    ],
    action: some(claRecentFile),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "backup",
    completionDescription: "Open backup file manager",
    helpEntries: @[HelpEntry(syntax: "backup", description: "Open backup file manager")],
    action: some(claBackupManager),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "recover",
    completionDescription: "Open crash recovery manager",
    helpEntries: @[
      HelpEntry(syntax: "recover", description: "Open crash recovery manager"),
      HelpEntry(
        syntax: "recover!",
        description: "List every preserved copy, not only the current file's",
      ),
    ],
    action: some(claRecoveryManager),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "config",
    completionDescription: "Open configuration mode",
    helpEntries: @[HelpEntry(syntax: "config", description: "Open configuration mode")],
    action: some(claConfig),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "debug",
    completionDescription: "Open debug mode",
    helpEntries: @[HelpEntry(syntax: "debug", description: "Open debug mode")],
    action: some(claDebug),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "jump",
    completionDescription: "Open Jump list viewer",
    helpEntries: @[HelpEntry(syntax: "jump", description: "Open Jump list viewer")],
    action: some(claJumpList),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "jumplist",
    completionDescription: "",
    helpEntries: @[],
    action: some(claJumpList),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "changes",
    completionDescription: "Show Change list",
    helpEntries: @[HelpEntry(syntax: "changes", description: "Show Change list")],
    action: some(claChanges),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "registers",
    completionDescription: "Show the registers",
    helpEntries:
      @[HelpEntry(syntax: "registers [{names}]", description: "Show the registers")],
    action: some(claRegisters),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "display",
    completionDescription: "Show the registers",
    helpEntries:
      @[HelpEntry(syntax: "display [{names}]", description: "Show the registers")],
    action: some(claRegisters),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "bookmarks",
    completionDescription: "Show bookmark list",
    helpEntries: @[HelpEntry(syntax: "bookmarks", description: "Show bookmark list")],
    action: some(claBookmarks),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "version",
    completionDescription: "Show version information",
    helpEntries:
      @[HelpEntry(syntax: "ve[rsion]", description: "Show version information")],
    action: some(claVersion),
    isCanonicalLong: true,
    minAbbrev: 2,
  ),
  CommandLineCommandSpec(
    name: "conflictnext",
    completionDescription: "Jump to next git merge conflict block",
    helpEntries: @[
      HelpEntry(
        syntax: "conflictnext", description: "Jump to next git merge conflict block"
      )
    ],
    action: some(claConflictNext),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "conflictprev",
    completionDescription: "Jump to previous git merge conflict block",
    helpEntries: @[
      HelpEntry(
        syntax: "conflictprev", description: "Jump to previous git merge conflict block"
      )
    ],
    action: some(claConflictPrev),
    isCanonicalLong: true,
  ),
  # Terminal / background / man
  CommandLineCommandSpec(
    name: "terminal",
    completionDescription: "Open terminal emulator (default shell)",
    helpEntries: @[
      HelpEntry(
        syntax: "terminal", description: "Open terminal emulator (default shell)"
      ),
      HelpEntry(
        syntax: "terminal command", description: "Run command in terminal emulator"
      ),
    ],
    action: some(claTerminal),
    isCanonicalLong: true,
    rangeUse: ruUnsupported,
    keymapBaseDescription: "Open terminal emulator (default shell)",
  ),
  CommandLineCommandSpec(
    name: "tgterm",
    completionDescription: "Go to the last shown terminal, or back from one",
    helpEntries: @[
      HelpEntry(
        syntax: "tgterm", description: "Go to the last shown terminal, or back from one"
      )
    ],
    action: some(claTerminalToggle),
    isCanonicalLong: true,
    keymapBaseDescription: "Go to the last shown terminal, or back from one",
  ),
  CommandLineCommandSpec(
    name: "terms",
    completionDescription: "Pick a terminal, as picker terms",
    helpEntries:
      @[HelpEntry(syntax: "terms", description: "Pick a terminal, as `picker terms`")],
    action: some(claTerminals),
    isCanonicalLong: true,
    completesAfter: "terminal",
    keymapBaseDescription: "Pick a terminal",
  ),
  CommandLineCommandSpec(
    name: "termnext",
    completionDescription: "Show the next terminal in this window",
    helpEntries: @[
      HelpEntry(
        syntax: "termnext", description: "Show the next terminal in this window"
      )
    ],
    action: some(claTerminalNext),
    isCanonicalLong: true,
    keymapBaseDescription: "Show the next terminal in this window",
  ),
  CommandLineCommandSpec(
    name: "termprevious",
    completionDescription: "Show the previous terminal in this window",
    helpEntries: @[
      HelpEntry(
        syntax: "termprevious", description: "Show the previous terminal in this window"
      )
    ],
    action: some(claTerminalPrev),
    isCanonicalLong: true,
    keymapBaseDescription: "Show the previous terminal in this window",
  ),
  CommandLineCommandSpec(
    name: "bg",
    completionDescription: "Suspend moe to the shell (resume with the shell's fg)",
    helpEntries: @[
      HelpEntry(
        syntax: "bg",
        description: "Suspend moe to the shell (resume with the shell's fg)",
      )
    ],
    action: some(claBackground),
    isCanonicalLong: false,
  ),
  CommandLineCommandSpec(
    name: "background",
    completionDescription: "",
    helpEntries: @[],
    action: some(claBackground),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  CommandLineCommandSpec(
    name: "man",
    completionDescription:
      "Show the given UNIX manual page, if available; e.g. :man man",
    helpEntries: @[
      HelpEntry(
        syntax: "man arguments",
        description: "Show the given UNIX manual page, if available; e.g. `:man man`",
      )
    ],
    action: some(claMan),
    isCanonicalLong: true,
  ),
  # Filer
  CommandLineCommandSpec(
    name: "filer",
    completionDescription: "Open file explorer",
    helpEntries: @[
      HelpEntry(syntax: "filer", description: "Open file explorer"),
      HelpEntry(
        syntax: "filer path",
        description:
          "Open file explorer at specified path (a file opens its parent directory)",
      ),
    ],
    action: some(claFiler),
    isCanonicalLong: true,
    takesFilePath: true,
  ),
  CommandLineCommandSpec(
    name: "cd",
    completionDescription: "Change the current directory",
    helpEntries: @[
      HelpEntry(syntax: "cd path", description: "Change the current directory"),
      HelpEntry(syntax: "cd", description: "Change the current directory to home"),
      HelpEntry(syntax: "cd -", description: "Change to the previous directory"),
    ],
    action: some(claChangeDir),
    isCanonicalLong: false,
    takesFilePath: true,
    completesDirectories: true,
  ),
  CommandLineCommandSpec(
    name: "chdir",
    completionDescription: "Change the current directory",
    helpEntries: @[],
    action: some(claChangeDir),
    isCanonicalLong: true,
    takesFilePath: true,
    completesDirectories: true,
    minAbbrev: 3,
  ),
  CommandLineCommandSpec(
    name: "pwd",
    completionDescription: "Show the current directory",
    helpEntries:
      @[HelpEntry(syntax: "pw[d]", description: "Show the current directory")],
    action: some(claPrintWorkingDir),
    isCanonicalLong: true,
    minAbbrev: 2,
  ),
  # Shell (TOML-only canonical name; help is in CommandLineSpecialHelp)
  CommandLineCommandSpec(
    name: "shell",
    completionDescription: "",
    helpEntries: @[],
    action: some(claShellCommand),
    isCanonicalLong: true,
    isTomlOnly: true,
  ),
  # Runtime key mapping (the `noremap` aliases are documented under their
  # canonical-long counterpart; their `helpEntries` stay empty so the help
  # text doesn't list the same binding twice).
  CommandLineCommandSpec(
    name: "map",
    completionDescription: "Map keys (all modes)",
    helpEntries: @[
      HelpEntry(syntax: "map {lhs} {rhs}", description: "Map keys (all modes)"),
      HelpEntry(syntax: "map", description: "List all mode mappings"),
    ],
    action: some(claMap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "noremap",
    completionDescription: "Map keys non-recursively (all modes)",
    helpEntries: @[],
    action: some(claNoremap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "nmap",
    completionDescription: "Map keys (Normal mode)",
    helpEntries: @[
      HelpEntry(syntax: "nmap {lhs} {rhs}", description: "Map keys (Normal mode)"),
      HelpEntry(syntax: "nmap", description: "List all Normal mode mappings"),
    ],
    action: some(claNmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "nnoremap",
    completionDescription: "Map keys non-recursively (Normal mode)",
    helpEntries: @[],
    action: some(claNnoremap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "imap",
    completionDescription: "Map keys (Insert mode)",
    helpEntries: @[
      HelpEntry(syntax: "imap {lhs} {rhs}", description: "Map keys (Insert mode)"),
      HelpEntry(syntax: "imap", description: "List all Insert mode mappings"),
    ],
    action: some(claImap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "inoremap",
    completionDescription: "Map keys non-recursively (Insert mode)",
    helpEntries: @[],
    action: some(claInoremap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "vmap",
    completionDescription: "Map keys (Visual modes)",
    helpEntries: @[
      HelpEntry(syntax: "vmap {lhs} {rhs}", description: "Map keys (Visual modes)"),
      HelpEntry(syntax: "vmap", description: "List all Visual mode mappings"),
    ],
    action: some(claVmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "vnoremap",
    completionDescription: "Map keys non-recursively (Visual modes)",
    helpEntries: @[],
    action: some(claVnoremap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "rmap",
    completionDescription: "Map keys (Replace mode)",
    helpEntries: @[
      HelpEntry(syntax: "rmap {lhs} {rhs}", description: "Map keys (Replace mode)"),
      HelpEntry(syntax: "rmap", description: "List all Replace mode mappings"),
    ],
    action: some(claRmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "cmap",
    completionDescription: "Map keys (Command mode)",
    helpEntries: @[
      HelpEntry(syntax: "cmap {lhs} {rhs}", description: "Map keys (Command mode)"),
      HelpEntry(syntax: "cmap", description: "List all Command mode mappings"),
    ],
    action: some(claCmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "cnoremap",
    completionDescription: "Map keys non-recursively (Command mode)",
    helpEntries: @[],
    action: some(claCnoremap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "unmap",
    completionDescription: "Unmap keys (all modes)",
    helpEntries:
      @[HelpEntry(syntax: "unmap {lhs}", description: "Unmap keys (all modes)")],
    action: some(claUnmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "nunmap",
    completionDescription: "Unmap keys (Normal mode)",
    helpEntries:
      @[HelpEntry(syntax: "nunmap {lhs}", description: "Unmap keys (Normal mode)")],
    action: some(claNunmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "iunmap",
    completionDescription: "Unmap keys (Insert mode)",
    helpEntries:
      @[HelpEntry(syntax: "iunmap {lhs}", description: "Unmap keys (Insert mode)")],
    action: some(claIunmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "vunmap",
    completionDescription: "Unmap keys (Visual modes)",
    helpEntries:
      @[HelpEntry(syntax: "vunmap {lhs}", description: "Unmap keys (Visual modes)")],
    action: some(claVunmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "runmap",
    completionDescription: "Unmap keys (Replace mode)",
    helpEntries:
      @[HelpEntry(syntax: "runmap {lhs}", description: "Unmap keys (Replace mode)")],
    action: some(claRunmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "cunmap",
    completionDescription: "Unmap keys (Command mode)",
    helpEntries:
      @[HelpEntry(syntax: "cunmap {lhs}", description: "Unmap keys (Command mode)")],
    action: some(claCunmap),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "mapclear",
    completionDescription: "Clear mappings (all modes)",
    helpEntries:
      @[HelpEntry(syntax: "mapclear", description: "Clear mappings (all modes)")],
    action: some(claMapclear),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "nmapclear",
    completionDescription: "Clear mappings (Normal mode)",
    helpEntries:
      @[HelpEntry(syntax: "nmapclear", description: "Clear mappings (Normal mode)")],
    action: some(claNmapclear),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "imapclear",
    completionDescription: "Clear mappings (Insert mode)",
    helpEntries:
      @[HelpEntry(syntax: "imapclear", description: "Clear mappings (Insert mode)")],
    action: some(claImapclear),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "vmapclear",
    completionDescription: "Clear mappings (Visual modes)",
    helpEntries:
      @[HelpEntry(syntax: "vmapclear", description: "Clear mappings (Visual modes)")],
    action: some(claVmapclear),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "rmapclear",
    completionDescription: "Clear mappings (Replace mode)",
    helpEntries:
      @[HelpEntry(syntax: "rmapclear", description: "Clear mappings (Replace mode)")],
    action: some(claRmapclear),
    isCanonicalLong: true,
  ),
  CommandLineCommandSpec(
    name: "cmapclear",
    completionDescription: "Clear mappings (Command mode)",
    helpEntries:
      @[HelpEntry(syntax: "cmapclear", description: "Clear mappings (Command mode)")],
    action: some(claCmapclear),
    isCanonicalLong: true,
  ),
]

const FileNameActions*: set[CommandLineAction] = block:
  ## Actions that take one file name (Vim's E172 for more), from `takesFilePath`.
  var actions: set[CommandLineAction]
  for spec in CommandLineCommandTable:
    if spec.takesFilePath and spec.action.isSome:
      actions.incl spec.action.get
  actions

const RangeUses*: array[CommandLineAction, RangeUse] = block:
  ## What each action makes of a range, from `rangeUse`. The two with no name
  ## of their own are a bare address and `{range}!`.
  var uses: array[CommandLineAction, RangeUse]
  for spec in CommandLineCommandTable:
    if spec.rangeUse != ruForbidden:
      doAssert spec.isCanonicalLong and spec.action.isSome, spec.name
      uses[spec.action.get] = spec.rangeUse
  uses[claGoto] = ruTaken
  uses[claFilter] = ruTaken
  uses

const CommandAbbreviations*:
  Table[string, tuple[name: string, action: CommandLineAction]] = block:
  ## Abbreviation -> what it stands for, from `minAbbrev`.
  var
    t: Table[string, tuple[name: string, action: CommandLineAction]]
    names: seq[string]
  for spec in CommandLineCommandTable:
    names.add spec.name
  for spec in CommandLineCommandTable:
    if spec.minAbbrev > 0:
      for len in spec.minAbbrev ..< spec.name.len:
        let abbreviation = spec.name[0 ..< len]
        doAssert abbreviation notin t and abbreviation notin names,
          "Ambiguous abbreviation: " & abbreviation
        t[abbreviation] = (spec.name, spec.action.get)
  t

func commandLookupName*(name: string): string =
  ## The key a command `name` is looked up by. Case is ignored, but for Vim's
  ## `:tabN[ext]`, which goes the other way from `:tabnext`.
  if name.len >= "tabN".len and "tabNext".startsWith(name):
    "tabNext"
  else:
    name.toLowerAscii()

const CommandLineSpecialHelp*:
  tuple[
    lineNumber: HelpEntry,
    lineAddress: HelpEntry,
    shellCommand: HelpEntry,
    filter: HelpEntry,
    substitute: HelpEntry,
    deleteAll: HelpEntry,
    deleteRange: HelpEntry,
  ] = (
  ## Help-only entries with no alias. The parser handles these as special
  ## syntax (line number jump, `$` / `.` / `'a` / `+N` / `-N` addresses, `!` shell
  ## escape, `{range}!cmd` filter, `%s/.../.../` substitute, `%d` / `N,Md`
  ## range delete).
  ## Named-field tuple so `help_generator.nim` references them by name rather
  ## than by index.
  lineNumber:
    HelpEntry(syntax: "number", description: "Jump to line number; e.g. `:10`"),
  lineAddress: HelpEntry(
    syntax: "$ or . or 'a or +N or -N",
    description:
      "Jump to an address: `$` last line, `.` current line, `'a` mark " &
      "(`a` to `z`), `'<` / `'>` first / last selected line, " &
      "`+N` / `-N` relative; e.g. `:.+3`",
  ),
  shellCommand:
    HelpEntry(syntax: "! shell command", description: "Shell command execution"),
  filter: HelpEntry(
    syntax: "1,10!command",
    description:
      "Replace the lines in range with what `command` makes of them; " &
      "either side may be an address, e.g. `:%!sort` or `:'<,'>!sort`",
  ),
  substitute: HelpEntry(
    syntax: "%s/keyword1/keyword2/",
    description:
      "Replace regex matches as `/` finds them (PCRE style: `(...)` is a group, " &
      "which `\\1` puts back, and Vim's `\\(` is a literal `(`; Vim's `\\<` " &
      "and `\\>` work around plain text, as in `\\<word\\>`, and are an " &
      "error elsewhere out of a `[...]` class), case as in a " &
      "search or by flag `i`/`I` (normal mode only); " &
      "a :s that can run makes keyword1 the last search, and an empty keyword1 " &
      "reuses that search as it matched (a regex after `/`, whole words after " &
      "`*`), also from the previous session (E35 without one); " &
      "`\\r` in keyword2 breaks the line and `\\n` puts a NUL, as in Vim; " &
      "the cursor lands on the last line changed; " &
      "flag `n` only counts the matches, `e` makes finding nothing no error, " &
      "and `c` is refused",
  ),
  deleteAll:
    HelpEntry(syntax: "%d", description: "Delete all lines and copy to register"),
  deleteRange: HelpEntry(
    syntax: "1,10d",
    description:
      "Delete lines in range and copy to register; either side may be an " &
      "address, e.g. `:.,$d`",
  ),
)

const CommandLineCommandIndex: Table[string, int] = block:
  ## Compile-time `name -> table index` lookup used by `findCommandLineCommand`
  ## so help rendering and any other lookup is O(1) rather than O(N).
  var t: Table[string, int]
  for i, spec in CommandLineCommandTable:
    t[spec.name] = i
  t

proc findCommandLineCommand*(name: string): Option[CommandLineCommandSpec] =
  ## O(1) lookup by name. Used by help rendering to look up specs from
  ## name lists.
  if name in CommandLineCommandIndex:
    return some(CommandLineCommandTable[CommandLineCommandIndex[name]])
  none(CommandLineCommandSpec)

proc builtinAction*(name: string): Option[CommandLineAction] =
  ## The action the built-in `:name` runs, none for a name only TOML knows.
  let spec = findCommandLineCommand(name)
  if spec.isSome and not spec.get.isTomlOnly:
    spec.get.action
  else:
    none(CommandLineAction)
