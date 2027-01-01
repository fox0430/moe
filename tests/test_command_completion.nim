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

import std/[unittest, os, tables, algorithm, strutils, sequtils]

import pkg/celina

import ../src/moepkg/[command_line, command_config, fuzzy_match, color]
import ../src/moepkg/command_completion {.all.}
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/types/popup_size
from ../src/moepkg/popup_render import initScreen
import config_test_helper

proc triggerBuiltinArgCompletion(
    mgr: CommandCompletionManager, commandText: string, basePath: string = ""
) =
  ## `triggerArgumentCompletion` against the built-in command set, as an editor
  ## without user aliases, shell commands or disabled commands resolves it.
  mgr.triggerArgumentCompletion(commandText, newBuiltinCommandLineParser(), basePath)

proc fitThreeRows(mgr: CommandCompletionManager) =
  ## The fit of a frame whose menu shows three entries.
  mgr.fitCommandMenu(
    PopupLimits(own: PopupSizes(maxHeight: cellSize(3))), initScreen(80, 40, 2)
  )

suite "CommandCompletion - extractCommandPrefix":
  test "Extract prefix from simple command :wq":
    let prefix = extractCommandPrefix(":wq")
    check prefix == "wq"

  test "Extract prefix from command with space :set num":
    let prefix = extractCommandPrefix(":set num")
    check prefix == "set"

  test "Extract from empty colon :":
    let prefix = extractCommandPrefix(":")
    check prefix == ""

  test "Extract from longer command :vsplit":
    let prefix = extractCommandPrefix(":vsplit")
    check prefix == "vsplit"

  test "Extract prefix ignores argument :e file.txt":
    let prefix = extractCommandPrefix(":e file.txt")
    check prefix == "e"

suite "CommandCompletion - a range in front":
  test "is no part of the name":
    check extractCommandPrefix(":1,5so") == "so"
    check parseCommandLine(":% s x") == ("s", "x")
    check extractCommandPrefix(":1,5") == ""
    check rangePart(":1, 5 e foo") == "1, 5 "
    check rangePart(":e 5") == ""
    check rangePart(":") == ""
    check rangePart(": e") == " "
    check not hasRange(": e")
    check hasRange(":1,5e")

  test "nor is a blank in it the start of the arguments":
    check not inArguments(":1 , 5 ")
    check not inArguments(":1, 5 e")
    check inArguments(":1, 5 e ")
    check inArguments(":e foo")

  test "offers no argument for a command that refuses it":
    for line in [":1,5set num", ":1,2syntax o", ":1,2theme d", ":1,2e fo"]:
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)
      check not mgr.isActive()

  test "nor does the range end the first argument":
    check not isPastFirstArgument(":1,5theme dar", "theme")
    check isPastFirstArgument(":1,5theme dark x", "theme")

suite "CommandCompletion - parseCommandLine":
  test "Parse command without argument :q":
    let (cmd, arg) = parseCommandLine(":q")
    check cmd == "q"
    check arg == ""

  test "Parse command with argument :e file.txt":
    let (cmd, arg) = parseCommandLine(":e file.txt")
    check cmd == "e"
    check arg == "file.txt"

  test "Parse command with spaced argument :set number":
    let (cmd, arg) = parseCommandLine(":set number")
    check cmd == "set"
    check arg == "number"

  test "Parse empty command :":
    let (cmd, arg) = parseCommandLine(":")
    check cmd == ""
    check arg == ""

  test "Parse command with path argument :e /path/to/file":
    let (cmd, arg) = parseCommandLine(":e /path/to/file")
    check cmd == "e"
    check arg == "/path/to/file"

  test "Parse command with multiple spaces :set    tabstop":
    let (cmd, arg) = parseCommandLine(":set    tabstop")
    check cmd == "set"
    check arg == "tabstop"

suite "CommandCompletion - collectSetOptions":
  test "Collect all options with empty prefix":
    let options = collectSetOptions("")
    check options.len > 0
    # Check some known options exist
    var hasNumber = false
    var hasWrap = false
    for opt in options:
      if opt.command == "number":
        hasNumber = true
      if opt.command == "wrap":
        hasWrap = true
    check hasNumber
    check hasWrap

  test "Filter options by prefix":
    let options = collectSetOptions("num")
    check options.len > 0
    for opt in options:
      check fuzzyMatch("num", opt.command)

  test "Filter options case insensitive":
    let options = collectSetOptions("NUM")
    check options.len > 0

  test "No match returns empty":
    let options = collectSetOptions("xyz123")
    check options.len == 0

  test "Options are sorted by score":
    let options = collectSetOptions("no")
    # Check that options starting with "no" come first
    if options.len >= 2:
      check options[0].matchScore >= options[1].matchScore

suite "CommandCompletion - collectSyntaxLanguages":
  test "on, off and every language but none, by its filetype name, alphabetically":
    let entries = collectSyntaxLanguages("")
    check entries.len == SourceLanguage.high.ord + 2
    var names: seq[string]
    for entry in entries:
      names.add entry.command
    check "none" notin names
    check "on" in names
    check "off" in names
    check "java" in names
    check "cpp" in names
    check names == names.sorted

  test "The best match first, with the display name as the description":
    let entries = collectSyntaxLanguages("jav")
    check entries.len >= 2
    check entries[0].command == "java"
    check entries[0].description == "Java"
    check entries[1].command == "javascript"

  test "Nothing matches an unknown name":
    check collectSyntaxLanguages("xyz123").len == 0

suite "CommandCompletion - theme names":
  template withThemes(files: openArray[string], body: untyped) =
    ## Run `body` with a home directory whose theme files are `files`.
    withTempHome(tmpHome):
      let
        home {.inject.} = tmpHome
        themesDir {.inject.} = home / ".config" / "moe" / "themes"
      createDir(themesDir)
      for file in files:
        writeFile(themesDir / file, "")
      body

  test "The built-in theme and the theme files, alphabetically":
    withThemes(
      [
        "light.toml", "dark.toml", "default.toml", ".hidden.toml", "two words.toml",
        "notes.txt",
      ]
    ):
      createDir(themesDir / "dir.toml")
      check collectThemeNames("").mapIt(it.command) == @["dark", "default", "light"]
      check collectThemeNames("li").mapIt(it.command) == @["light"]
      check collectThemeNames("xyz123").len == 0

  test "Only the built-in theme without a themes directory":
    withThemes(["dark.toml"]):
      removeDir(themesDir)
      check collectThemeNames("").mapIt(it.command) == @["default"]

  test "The themes under XDG_CONFIG_HOME and the home fallback, each once":
    withThemes(["dark.toml", "both.toml"]):
      let xdg = home / "xdg"
      createDir(xdg / "moe" / "themes")
      for file in ["light.toml", "both.toml"]:
        writeFile(xdg / "moe" / "themes" / file, "")
      putEnv("XDG_CONFIG_HOME", xdg)
      check collectThemeNames("").mapIt(it.command) ==
        @["both", "dark", "default", "light"]

  test ":theme! completes nothing, as it is refused":
    withThemes(["dark.toml"]):
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(":theme! ")
      check not mgr.isActive

  test ":theme completes its first word only":
    withThemes(["dark.toml"]):
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(":theme ")
      check mgr.isActive
      check mgr.mode == cmThemeName
      check mgr.argStartX == ":theme ".len
      check mgr.menu.entries.mapIt(it.command) == @["dark", "default"]

      mgr.triggerBuiltinArgCompletion(":theme dar")
      check mgr.menu.entries.mapIt(it.command) == @["dark"]

      mgr.triggerBuiltinArgCompletion(":theme dark ")
      check not mgr.isActive

  test "More than one space may precede the name":
    withThemes(["dark.toml"]):
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(":theme  ")
      check mgr.menu.entries.mapIt(it.command) == @["dark", "default"]

      mgr.triggerBuiltinArgCompletion(":theme  dar")
      check mgr.isActive
      check mgr.menu.entries.mapIt(it.command) == @["dark"]

      mgr.triggerBuiltinArgCompletion(":theme  dark ")
      check not mgr.isActive

  test ":picker also takes more than one space before its source":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":picker  ")
    check mgr.isActive
    check mgr.mode == cmPickerSource

    mgr.triggerBuiltinArgCompletion(":picker  resume ")
    check not mgr.isActive

  test ":picker grep_string takes visual after it, another source nothing":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":picker grep_string ")
    check mgr.isActive
    check mgr.menu.entries.mapIt(it.command) == @["visual"]

    mgr.triggerBuiltinArgCompletion(":picker grep_string vi")
    check mgr.menu.entries.mapIt(it.command) == @["visual"]

    mgr.triggerBuiltinArgCompletion(":picker files ")
    check not mgr.isActive

    mgr.triggerBuiltinArgCompletion(":picker grep_string visual ")
    check not mgr.isActive

suite "CommandCompletion - newCommandCompletionManager":
  test "Create idle manager":
    let mgr = newCommandCompletionManager()
    check mgr.state == ccsIdle
    check mgr.mode == cmCommand
    check mgr.menu.entries.len == 0
    check mgr.menu.selectedIndex == -1
    check mgr.menu.scrollOffset == 0
    check mgr.menu.maxVisible == DefaultMaxVisible
    check mgr.isActive == false

  test "Manager has empty allCommands initially":
    let mgr = newCommandCompletionManager()
    check mgr.allCommands.len == 0

suite "CommandCompletion - collectCommands":
  test "Collect commands from parser":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)
    parser.addAlias("wq", claSaveAndQuit)

    let commands = collectCommands(parser)
    check commands.len == 3

    var hasQ = false
    var hasW = false
    var hasWq = false
    for cmd in commands:
      if cmd.command == "q":
        hasQ = true
      if cmd.command == "w":
        hasW = true
      if cmd.command == "wq":
        hasWq = true
    check hasQ
    check hasW
    check hasWq

  test "Commands are sorted alphabetically":
    let parser = newCommandLineParser()
    parser.addAlias("z", claQuit)
    parser.addAlias("a", claSave)
    parser.addAlias("m", claSaveAndQuit)

    let commands = collectCommands(parser)
    check commands.len == 3
    check commands[0].command == "a"
    check commands[1].command == "m"
    check commands[2].command == "z"

  test "Commands include descriptions":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)

    let commands = collectCommands(parser)
    for cmd in commands:
      if cmd.command == "q":
        check cmd.description.len > 0
      if cmd.command == "w":
        check cmd.description.len > 0

  test "Shell commands are included in collected commands":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.shellCommands["nimbuild"] = ShellCommandEntry(command: "nimble build")

    let commands = collectCommands(parser)
    check commands.len == 2

    var hasShellCmd = false
    for cmd in commands:
      if cmd.command == "nimbuild":
        hasShellCmd = true
        check cmd.description == "Shell: nimble build"
    check hasShellCmd

  test "Shell command does not duplicate alias":
    let parser = newCommandLineParser()
    parser.addAlias("build", claBuild)
    parser.shellCommands["build"] = ShellCommandEntry(command: "make build")

    let commands = collectCommands(parser)
    # "build" should appear only once (from alias, not shell command)
    var count = 0
    for cmd in commands:
      if cmd.command == "build":
        inc count
    check count == 1

  test "Shell command with custom description":
    let parser = newCommandLineParser()
    parser.shellCommands["nimbuild"] =
      ShellCommandEntry(command: "nimble build", description: "Build project")

    let commands = collectCommands(parser)
    for cmd in commands:
      if cmd.command == "nimbuild":
        check cmd.description == "Build project"

  test "Shell command without description uses default":
    let parser = newCommandLineParser()
    parser.shellCommands["nimbuild"] = ShellCommandEntry(command: "nimble build")

    let commands = collectCommands(parser)
    for cmd in commands:
      if cmd.command == "nimbuild":
        check cmd.description == "Shell: nimble build"

  test "Alias with custom description overrides built-in":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.aliasDescriptions["q"] = "Custom quit description"

    let commands = collectCommands(parser)
    for cmd in commands:
      if cmd.command == "q":
        check cmd.description == "Custom quit description"

  test "User alias without description shows default":
    let parser = newCommandLineParser()
    parser.addAlias("myalias", claQuit)
    # No aliasDescriptions entry, not in CommandDescriptions

    let commands = collectCommands(parser)
    for cmd in commands:
      if cmd.command == "myalias":
        check cmd.description == "User alias"

suite "CommandCompletion - filterAndSortEntries":
  test "Filter commands by prefix":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(command: "quit", description: "Quit", matchScore: 0),
      CommandCompletionEntry(command: "write", description: "Write file", matchScore: 0),
      CommandCompletionEntry(
        command: "wq", description: "Write and close the window", matchScore: 0
      ),
    ]

    let entries = mgr.filterAndSortEntries("w")
    check entries.len == 2
    for e in entries:
      check e.command.startsWith("w")

  test "Empty prefix returns all":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 0),
      CommandCompletionEntry(command: "b", description: "", matchScore: 0),
      CommandCompletionEntry(command: "c", description: "", matchScore: 0),
    ]

    let entries = mgr.filterAndSortEntries("")
    check entries.len == 3

  test "Entries sorted by score descending":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(command: "help", description: "", matchScore: 0),
      CommandCompletionEntry(command: "he", description: "", matchScore: 0),
      CommandCompletionEntry(command: "helicopter", description: "", matchScore: 0),
    ]

    let entries = mgr.filterAndSortEntries("he")
    check entries.len == 3
    # Shorter exact prefix matches should have higher scores
    check entries[0].matchScore >= entries[1].matchScore

  test ":terminal comes before :terms until the name says otherwise":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = collectCommands(newBuiltinCommandLineParser())
    for prefix in ["te", "ter", "term", "TERM"]:
      let entries = mgr.filterAndSortEntries(prefix)
      check entries[0].command == "terminal"
      check entries.anyIt(it.command == "terms")
    check mgr.filterAndSortEntries("terms")[0].command == "terms"

  test "No match returns empty":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(command: "quit", description: "", matchScore: 0),
      CommandCompletionEntry(command: "write", description: "", matchScore: 0),
    ]

    let entries = mgr.filterAndSortEntries("xyz")
    check entries.len == 0

suite "CommandCompletion - updateFilter":
  test "Update filter sets entries and resets selection":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(command: "quit", description: "", matchScore: 0),
      CommandCompletionEntry(command: "write", description: "", matchScore: 0),
    ]
    mgr.menu.selectedIndex = 1
    mgr.state = ccsActive

    mgr.updateFilter("q")

    check mgr.menu.prefix == "q"
    check mgr.menu.entries.len == 1
    check mgr.menu.selectedIndex == -1
    check mgr.menu.scrollOffset == 0

  test "No matches sets state to idle":
    let mgr = newCommandCompletionManager()
    mgr.allCommands =
      @[CommandCompletionEntry(command: "quit", description: "", matchScore: 0)]
    mgr.state = ccsActive

    mgr.updateFilter("xyz")

    check mgr.state == ccsIdle
    check mgr.menu.entries.len == 0

suite "CommandCompletion - selectNext and selectPrevious":
  test "selectNext cycles through entries":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "", matchScore: 90),
      CommandCompletionEntry(command: "c", description: "", matchScore: 80),
    ]

    check mgr.menu.selectedIndex == -1
    mgr.selectNext()
    check mgr.menu.selectedIndex == 0
    mgr.selectNext()
    check mgr.menu.selectedIndex == 1
    mgr.selectNext()
    check mgr.menu.selectedIndex == 2
    mgr.selectNext()
    check mgr.menu.selectedIndex == -1 # Wrap around to no selection

  test "selectPrevious cycles through entries":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "", matchScore: 90),
      CommandCompletionEntry(command: "c", description: "", matchScore: 80),
    ]

    check mgr.menu.selectedIndex == -1
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 2 # Wrap to end
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 1
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 0
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == -1 # Wrap to no selection

  test "selectNext does nothing on empty entries":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = @[]
    mgr.menu.selectedIndex = -1

    mgr.selectNext()
    check mgr.menu.selectedIndex == -1

  test "selectPrevious does nothing on empty entries":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = @[]
    mgr.menu.selectedIndex = -1

    mgr.selectPrevious()
    check mgr.menu.selectedIndex == -1

suite "CommandCompletion - selectNext scroll offset":
  test "selectNext adjusts scroll offset when needed":
    let mgr = newCommandCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "", matchScore: 90),
      CommandCompletionEntry(command: "c", description: "", matchScore: 80),
      CommandCompletionEntry(command: "d", description: "", matchScore: 70),
      CommandCompletionEntry(command: "e", description: "", matchScore: 60),
    ]

    check mgr.menu.scrollOffset == 0
    mgr.selectNext() # index 0
    mgr.selectNext() # index 1
    mgr.selectNext() # index 2
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 0
    mgr.selectNext() # index 3, should scroll
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 1

  test "selectPrevious adjusts scroll offset when needed":
    let mgr = newCommandCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "", matchScore: 90),
      CommandCompletionEntry(command: "c", description: "", matchScore: 80),
      CommandCompletionEntry(command: "d", description: "", matchScore: 70),
      CommandCompletionEntry(command: "e", description: "", matchScore: 60),
    ]
    mgr.menu.selectedIndex = 4
    mgr.menu.scrollOffset = 2

    mgr.selectPrevious() # index 3
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 2
    mgr.selectPrevious() # index 2
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 2
    mgr.selectPrevious() # index 1, should scroll up
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 1

suite "CommandCompletion - pageSelection":
  proc pageEntries(n: int): seq[CommandCompletionEntry] =
    for i in 0 ..< n:
      result.add CommandCompletionEntry(command: $i, description: "", matchScore: n - i)

  test "pages by maxVisible and clamps to the list":
    let mgr = newCommandCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = pageEntries(7)
    mgr.menu.selectedIndex = 0

    mgr.pageSelection(true)
    check mgr.menu.selectedIndex == 3
    mgr.pageSelection(true)
    check mgr.menu.selectedIndex == 6
    mgr.pageSelection(true)
    check mgr.menu.selectedIndex == 6 # Clamped at the end
    mgr.pageSelection(false)
    check mgr.menu.selectedIndex == 3
    mgr.pageSelection(false)
    check mgr.menu.selectedIndex == 0
    mgr.pageSelection(false)
    check mgr.menu.selectedIndex == 0 # Clamped at the start

  test "keeps the selection visible":
    let mgr = newCommandCompletionManager()
    mgr.menu.maxVisible = 3
    mgr.menu.entries = pageEntries(7)
    mgr.menu.selectedIndex = 0

    mgr.pageSelection(true)
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 1
    mgr.pageSelection(false)
    mgr.fitThreeRows()
    check mgr.menu.scrollOffset == 0

  test "does nothing without a selection or with no entries":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = pageEntries(3)
    mgr.menu.selectedIndex = -1

    mgr.pageSelection(true)
    check mgr.menu.selectedIndex == -1

    mgr.menu.entries = @[]
    mgr.menu.selectedIndex = 0
    mgr.pageSelection(true)
    check mgr.menu.selectedIndex == 0

suite "CommandCompletion - getSelectedCommand":
  test "Get selected command":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries = @[
      CommandCompletionEntry(command: "quit", description: "", matchScore: 100),
      CommandCompletionEntry(command: "write", description: "", matchScore: 90),
    ]
    mgr.menu.selectedIndex = 0

    check mgr.getSelectedCommand() == "quit"
    mgr.selectNext()
    check mgr.getSelectedCommand() == "write"

  test "No selection returns empty":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries =
      @[CommandCompletionEntry(command: "quit", description: "", matchScore: 100)]
    mgr.menu.selectedIndex = -1

    check mgr.getSelectedCommand() == ""

  test "Empty entries returns empty":
    let mgr = newCommandCompletionManager()
    check mgr.getSelectedCommand() == ""

  test "Out of range index returns empty":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries =
      @[CommandCompletionEntry(command: "quit", description: "", matchScore: 100)]
    mgr.menu.selectedIndex = 5 # Out of range

    check mgr.getSelectedCommand() == ""

suite "CommandCompletion - cancelCompletion":
  test "Cancel resets all state":
    let mgr = newCommandCompletionManager()
    mgr.state = ccsActive
    mgr.mode = cmFilePath
    mgr.menu.entries =
      @[CommandCompletionEntry(command: "test", description: "", matchScore: 100)]
    mgr.menu.selectedIndex = 0
    mgr.menu.scrollOffset = 5
    mgr.menu.prefix = "tes"
    mgr.baseCommand = "e"
    mgr.originalDirPrefix = "/home/"

    mgr.cancelCompletion()

    check mgr.state == ccsIdle
    check mgr.mode == cmCommand
    check mgr.menu.entries.len == 0
    check mgr.menu.selectedIndex == -1
    check mgr.menu.scrollOffset == 0
    check mgr.menu.prefix == ""
    check mgr.baseCommand == ""
    check mgr.originalDirPrefix == ""

suite "CommandCompletion - isActive":
  test "Active when state is ccsActive":
    let mgr = newCommandCompletionManager()
    mgr.state = ccsActive
    check mgr.isActive == true

  test "Not active when state is ccsIdle":
    let mgr = newCommandCompletionManager()
    mgr.state = ccsIdle
    check mgr.isActive == false

suite "CommandCompletion - triggerCompletion":
  test "Trigger completion with prefix":
    let parser = newCommandLineParser()
    parser.addAlias("quit", claQuit)
    parser.addAlias("qall", claQuitAll)
    parser.addAlias("write", claSave)

    let mgr = newCommandCompletionManager()
    mgr.triggerCompletion(parser, ":q")

    check mgr.state == ccsActive
    check mgr.mode == cmCommand
    check mgr.menu.entries.len == 2 # quit and qall
    check mgr.menu.prefix == "q"

  test "Trigger completion without matches stays idle":
    let parser = newCommandLineParser()
    parser.addAlias("quit", claQuit)

    let mgr = newCommandCompletionManager()
    mgr.triggerCompletion(parser, ":xyz")

    check mgr.state == ccsIdle
    check mgr.menu.entries.len == 0

  test "Trigger completion collects commands once":
    let parser = newCommandLineParser()
    parser.addAlias("quit", claQuit)

    let mgr = newCommandCompletionManager()
    check mgr.allCommands.len == 0

    mgr.triggerCompletion(parser, ":q")
    check mgr.allCommands.len == 1

    # Trigger again - should not re-collect
    mgr.triggerCompletion(parser, ":q")
    check mgr.allCommands.len == 1

  test "After a range, only commands that take one":
    let parser = newCommandLineParser()
    parser.addAlias("noh", claClearSearchHighlight)
    parser.addAlias("delete", claDeleteLines)

    let mgr = newCommandCompletionManager()
    mgr.triggerCompletion(parser, ":1,2no")
    check mgr.state == ccsIdle
    mgr.triggerCompletion(parser, ":1,2de")
    check mgr.state == ccsActive
    check mgr.menu.entries.len == 1
    mgr.triggerCompletion(parser, ":no")
    check mgr.state == ccsActive

suite "CommandCompletion - triggerArgumentCompletion":
  test "Trigger set option completion":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":set num")

    check mgr.state == ccsActive
    check mgr.mode == cmSetOption
    check mgr.baseCommand == "set"
    check mgr.menu.entries.len > 0

  test "Trigger file path completion for edit":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":e ", getCurrentDir())

    check mgr.state == ccsActive
    check mgr.mode == cmFilePath
    check mgr.baseCommand == "e"

  test "Unknown command does not trigger":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":unknown arg")

    check mgr.state == ccsIdle

  test "'se' is not a set alias and does not trigger":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":se num")

    check mgr.state == ccsIdle

  test "File path completion for write command":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":w ", getCurrentDir())

    check mgr.state == ccsActive
    check mgr.mode == cmFilePath
    check mgr.baseCommand == "w"

  test "File path completion for vsplit command":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":vs ", getCurrentDir())

    check mgr.state == ccsActive
    check mgr.mode == cmFilePath
    check mgr.baseCommand == "vs"

  test "File path completion for split command":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":sp ", getCurrentDir())

    check mgr.state == ccsActive
    check mgr.mode == cmFilePath
    check mgr.baseCommand == "sp"

  test "originalDirPrefix is set for path with directory":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":e /home/user/", "")

    check mgr.originalDirPrefix == "/home/user/"

  test "originalDirPrefix is empty for simple filename":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":e test", getCurrentDir())

    check mgr.originalDirPrefix == ""

  test "argStartX is calculated correctly for command mode":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":set num")

    # argStartX = 1 (":") + 3 ("set") + 1 (space) = 5
    check mgr.argStartX == 5

  test "Menu prefix is set to argument":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":set number")

    check mgr.menu.prefix == "number"

  test "selectedIndex is reset to -1":
    let mgr = newCommandCompletionManager()
    mgr.menu.selectedIndex = 5
    mgr.triggerBuiltinArgCompletion(":set num")

    check mgr.menu.selectedIndex == -1

  test "After :set syntax= the languages complete, past the =":
    for (line, prefix) in [
      (":set syntax=", ""),
      (":set syntax=ja", "ja"),
      (":set syn=ja", "ja"),
      (":set SYNTAX=ja", "ja"),
    ]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)

      check mgr.state == ccsActive
      check mgr.mode == cmSetValue
      check mgr.baseCommand == "set"
      check mgr.menu.prefix == prefix
      check mgr.menu.entries == collectSyntaxLanguages(prefix)
      # argStartX = 1 (":") + 3 ("set") + 1 (space) + the option and its "="
      check mgr.argStartX == line.find('=') + 1

  test "After :set foldmethod= its names complete, past the =":
    for (line, names) in [
      (":set foldmethod=", @["manual", "indent"]),
      (":set fdm=i", @["indent"]),
      (":set FDM=m", @["manual"]),
    ]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)

      check mgr.state == ccsActive
      check mgr.mode == cmSetValue
      check mgr.menu.entries.mapIt(it.command) == names
      check mgr.argStartX == line.find('=') + 1

  test "After :syntax its subcommands complete":
    for line in [":syntax ", ":sy ", ":SYNTAX ", ":SY "]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)

      check mgr.state == ccsActive
      check mgr.mode == cmSyntaxSubcommand
      check mgr.menu.entries.mapIt(it.command) == @["on", "enable", "off"]
      check mgr.argStartX == line.len
    for line in [":syntax x", ":syntax on ", ":syntax on o"]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)
      check mgr.state == ccsIdle

  test "A user alias reusing an abbreviation gets no :syntax subcommands":
    let parser = newBuiltinCommandLineParser()
    parser.addAlias("sy", claQuit)
    let mgr = newCommandCompletionManager()
    mgr.triggerArgumentCompletion(":sy ", parser)

    check mgr.state == ccsIdle

  test "A shell command reusing an abbreviation gets no :syntax subcommands":
    let parser = newBuiltinCommandLineParser()
    parser.shellCommands["sy"] = ShellCommandEntry(command: "echo sy")
    let mgr = newCommandCompletionManager()
    mgr.triggerArgumentCompletion(":sy ", parser)

    check mgr.state == ccsIdle

  test "A disabled :syntax gets no subcommands":
    let parser = newBuiltinCommandLineParser()
    parser.removeAlias("syntax")
    for line in [":syntax ", ":sy "]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerArgumentCompletion(line, parser)

      check mgr.state == ccsIdle

  test "A shell command or a disabled command gets no built-in argument completions":
    for (name, line) in [
      ("theme", ":theme "),
      ("picker", ":picker "),
      ("set", ":set "),
      ("edit", ":edit "),
      ("cd", ":cd "),
    ]:
      checkpoint line
      let parser = newBuiltinCommandLineParser()
      parser.removeAlias(name)
      parser.shellCommands[name] = ShellCommandEntry(command: "echo " & name)
      let mgr = newCommandCompletionManager()
      mgr.triggerArgumentCompletion(line, parser, getCurrentDir())

      check mgr.state == ccsIdle

  test "A blank before the command name completes as without it":
    for line in [": cd ", ": theme ", ":  set "]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line, getCurrentDir())
      let plain = newCommandCompletionManager()
      plain.triggerBuiltinArgCompletion(
        ":" & line.strip(chars = {':', ' '}) & " ", getCurrentDir()
      )

      check mgr.state == ccsActive
      check mgr.mode == plain.mode
      check mgr.argStartX == line.len

  test "A user alias gets the argument completions of the command it names":
    let parser = newBuiltinCommandLineParser()
    parser.addAlias("colo", claTheme)
    let mgr = newCommandCompletionManager()
    mgr.triggerArgumentCompletion(":colo ", parser)

    check mgr.state == ccsActive
    check mgr.mode == cmThemeName

  test "Any other option with = completes the options as before":
    for line in [":set nosyntax=ja", ":set tabstop=4"]:
      checkpoint line
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(line)

      check mgr.mode == cmSetOption
      check mgr.menu.entries == collectSetOptions(line[5 .. ^1])

suite "CommandCompletion - calculateMaxCommandWidth":
  test "Calculate max width":
    let entries = @[
      CommandCompletionEntry(command: "short", description: "", matchScore: 100),
      CommandCompletionEntry(
        command: "verylongcommand", description: "", matchScore: 90
      ),
      CommandCompletionEntry(command: "medium", description: "", matchScore: 80),
    ]

    let width = calculateMaxCommandWidth(entries)
    check width == 15 # "verylongcommand".len

  test "Empty entries returns zero":
    let entries: seq[CommandCompletionEntry] = @[]
    let width = calculateMaxCommandWidth(entries)
    check width == 0

suite "CommandCompletion - calculateMaxDescriptionWidth":
  test "Calculate max description width":
    let entries = @[
      CommandCompletionEntry(command: "a", description: "short", matchScore: 100),
      CommandCompletionEntry(
        command: "b", description: "very long description", matchScore: 90
      ),
      CommandCompletionEntry(command: "c", description: "medium desc", matchScore: 80),
    ]

    let width = calculateMaxDescriptionWidth(entries)
    check width == 21 # "very long description".len

  test "Empty entries returns zero":
    let entries: seq[CommandCompletionEntry] = @[]
    let width = calculateMaxDescriptionWidth(entries)
    check width == 0

suite "CommandCompletion - calculateCommandPopupPosition":
  test "Basic popup position":
    let entries =
      @[CommandCompletionEntry(command: "test", description: "Test", matchScore: 100)]
    let pos = calculateCommandPopupPosition(80, 24, entries)

    check pos.y >= 0
    check pos.x >= 0
    check pos.width >= MinPopupWidth
    check pos.height >= 3 # 1 item + 2 for border

  test "Popup adjusts for right edge":
    let entries =
      @[CommandCompletionEntry(command: "test", description: "Test", matchScore: 100)]
    let pos = calculateCommandPopupPosition(80, 24, entries, argStartPos = 70)

    check pos.x + pos.width <= 80 # Should not exceed terminal width

  test "Popup height based on visible items":
    let entries = @[
      CommandCompletionEntry(command: "a", description: "", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "", matchScore: 90),
      CommandCompletionEntry(command: "c", description: "", matchScore: 80),
      CommandCompletionEntry(command: "d", description: "", matchScore: 70),
      CommandCompletionEntry(command: "e", description: "", matchScore: 60),
    ]
    let pos = calculateCommandPopupPosition(80, 24, entries, maxVisible = 3)

    check pos.height == 5 # 3 items + 2 for border

  test "Popup with argStartPos offset":
    let entries =
      @[CommandCompletionEntry(command: "file.txt", description: "", matchScore: 100)]
    let pos = calculateCommandPopupPosition(80, 24, entries, argStartPos = 3)

    # Position should start from argStartPos if it fits
    check pos.x >= 0

  test "Popup sits above a grown bottom area":
    let entries =
      @[CommandCompletionEntry(command: "test", description: "Test", matchScore: 100)]
    let single = calculateCommandPopupPosition(80, 24, entries)
    # 3 wrapped command rows + the pushed-up status line
    let grown = calculateCommandPopupPosition(80, 24, entries, bottomAreaRows = 4)

    # Default (height 1): directly above the bottom row
    check single.y == 24 - 1 - single.height
    # Grown area (4 reserved rows incl. status line): pushed up past all of it
    check grown.y == 24 - 4 - grown.height
    check grown.height == single.height

suite "CommandCompletion - collectFilePaths":
  test "Collect files from current directory":
    let entries = collectFilePaths(getCurrentDir(), "")
    # Should have some entries (at least the test directory has files)
    check entries.len >= 0

  test "Directories come first":
    let entries = collectFilePaths(getCurrentDir(), "")
    if entries.len >= 2:
      var lastWasDir = true
      for entry in entries:
        if entry.command.endsWith("/"):
          check lastWasDir # Directories should come before files
        else:
          lastWasDir = false

  test "Filter by prefix":
    let entries = collectFilePaths(getCurrentDir(), "test")
    for entry in entries:
      check entry.command.toLowerAscii.startsWith("test")

  test "Non-existent directory returns empty":
    let entries = collectFilePaths("/nonexistent/path/that/does/not/exist", "")
    check entries.len == 0

  test "Absolute path prefix":
    # Use /tmp which should exist on all Unix systems
    let entries = collectFilePaths("", "/tmp")
    # Should search in root directory for files starting with "tmp"
    check entries.len >= 0

  test "Absolute path with trailing slash":
    let entries = collectFilePaths("", "/tmp/")
    # Should list contents of /tmp directory
    check entries.len >= 0

  test "Home directory path prefix":
    let entries = collectFilePaths("", "~/")
    # Should list contents of home directory
    check entries.len >= 0

  test "Bare tilde completes to ~/":
    # A temp home keeps the test independent of the real home directory.
    let testHome = getTempDir() / "moe_test_completion_home"
    createDir(testHome)
    let origHome = getEnv("HOME")
    putEnv("HOME", testHome)
    try:
      let entries = collectFilePaths("", "~")
      check entries.len == 1
      check entries[0].command == "~/"
    finally:
      if origHome.len > 0:
        putEnv("HOME", origHome)
      else:
        delEnv("HOME")
      removeDir(testHome)

  test "Relative path with directory":
    # Create a temp directory structure for testing
    let testDir = getTempDir() / "moe_test_completion"
    let subDir = testDir / "subdir"
    createDir(subDir)
    writeFile(testDir / "testfile.txt", "test")

    try:
      let entries = collectFilePaths(testDir, "")
      check entries.len >= 2 # At least subdir/ and testfile.txt

      # Check that subdir is a directory
      var hasSubdir = false
      for e in entries:
        if e.command == "subdir/":
          hasSubdir = true
          check e.description == "Directory"
      check hasSubdir
    finally:
      removeDir(testDir)

  test "Hidden files included when filter is empty":
    let testDir = getTempDir() / "moe_test_hidden"
    createDir(testDir)
    writeFile(testDir / ".hidden", "hidden")
    writeFile(testDir / "visible", "visible")

    try:
      let entries = collectFilePaths(testDir, "")
      # Empty filter lists every entry, including dot files.
      var hasHidden = false
      var hasVisible = false
      for e in entries:
        if e.command == ".hidden":
          hasHidden = true
        if e.command == "visible":
          hasVisible = true
      check hasHidden
      check hasVisible
    finally:
      removeDir(testDir)

  test "Hidden files skipped when filter does not start with dot":
    let testDir = getTempDir() / "moe_test_hidden_filter"
    createDir(testDir)
    writeFile(testDir / ".hidden", "hidden")
    writeFile(testDir / "visible", "visible")

    try:
      let entries = collectFilePaths(testDir, "v")
      var hasHidden = false
      var hasVisible = false
      for e in entries:
        if e.command == ".hidden":
          hasHidden = true
        if e.command == "visible":
          hasVisible = true
      check not hasHidden
      check hasVisible
    finally:
      removeDir(testDir)

  test "Hidden files listed when entering directory via trailing slash":
    let testDir = getTempDir() / "moe_test_hidden_dir"
    let subDir = testDir / "sub"
    createDir(subDir)
    writeFile(subDir / ".hidden", "hidden")
    writeFile(subDir / "visible", "visible")

    try:
      let entries = collectFilePaths(testDir, "sub/")
      var hasHidden = false
      var hasVisible = false
      for e in entries:
        if e.command == ".hidden":
          hasHidden = true
        if e.command == "visible":
          hasVisible = true
      check hasHidden
      check hasVisible
    finally:
      removeDir(testDir)

  test "Hidden files included when prefix starts with dot":
    let testDir = getTempDir() / "moe_test_hidden2"
    createDir(testDir)
    writeFile(testDir / ".hidden", "hidden")
    writeFile(testDir / ".config", "config")

    try:
      let entries = collectFilePaths(testDir, ".")
      # Hidden files starting with . should be included
      check entries.len >= 2
      for e in entries:
        check e.command.startsWith(".")
    finally:
      removeDir(testDir)

  test "Directory entries have higher matchScore":
    let testDir = getTempDir() / "moe_test_score"
    let subDir = testDir / "testdir"
    createDir(subDir)
    writeFile(testDir / "testfile", "test")

    try:
      let entries = collectFilePaths(testDir, "test")
      var dirScore = 0
      var fileScore = 0
      for e in entries:
        if e.command == "testdir/":
          dirScore = e.matchScore
        if e.command == "testfile":
          fileScore = e.matchScore
      check dirScore > fileScore
    finally:
      removeDir(testDir)

  test "Empty basePath uses current directory":
    let entries = collectFilePaths("", "")
    # Should list files in current directory
    check entries.len >= 0

suite "CommandCompletion - directory completion for :cd":
  let testDir = getTempDir() / "moe_test_cd_completion"

  setup:
    createDir(testDir / "subdir")
    writeFile(testDir / "file.txt", "")

  teardown:
    removeDir(testDir)

  test "collectFilePaths lists only directories when asked":
    let entries = collectFilePaths(testDir, "", directoriesOnly = true)
    check entries.mapIt(it.command) == @["subdir/"]
    check collectFilePaths(testDir, "").len == 2

  test "a symlink to a directory completes as a directory":
    createSymlink(testDir / "subdir", testDir / "link")
    let entries = collectFilePaths(testDir, "", directoriesOnly = true)
    check entries.mapIt(it.command) == @["link/", "subdir/"]
    check entries.allIt(it.description == "Directory")
    check collectFilePaths(testDir, "").mapIt(it.command) ==
      @["link/", "subdir/", "file.txt"]

  test "a removed current directory gives no relative completions":
    let startDir = getCurrentDir()
    createDir(testDir / "gone")
    setCurrentDir(testDir / "gone")
    removeDir(testDir / "gone")
    defer:
      setCurrentDir(startDir)
    check collectFilePaths("", "").len == 0
    check collectFilePaths("", "sub").len == 0
    check collectFilePaths("", testDir & "/").mapIt(it.command) ==
      @["subdir/", "file.txt"]

  test ":cd and :chdir complete directories only":
    for command in [":cd ", ":chdir "]:
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(command, testDir)
      check mgr.state == ccsActive
      check mgr.mode == cmFilePath
      check mgr.menu.entries.mapIt(it.command) == @["subdir/"]

  test ":chdir abbreviations complete directories":
    for command in [":chd ", ":chdi "]:
      let mgr = newCommandCompletionManager()
      mgr.triggerBuiltinArgCompletion(command, testDir)
      check mgr.state == ccsActive
      check mgr.mode == cmFilePath
      check mgr.menu.entries.mapIt(it.command) == @["subdir/"]

  test ":ch is not an abbreviation and does not trigger":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":ch ", testDir)
    check mgr.state == ccsIdle

  test ":e still completes files":
    let mgr = newCommandCompletionManager()
    mgr.triggerBuiltinArgCompletion(":e ", testDir)
    check mgr.menu.entries.len == 2

  test "DirectoryCommands holds :cd and :chdir only":
    check DirectoryCommands == @["cd", "chdir"]

suite "CommandCompletion - FilePathCommands constant":
  test "FilePathCommands contains expected commands":
    check "e" in FilePathCommands
    check "w" in FilePathCommands
    check "vs" in FilePathCommands
    check "sp" in FilePathCommands
    check "split" in FilePathCommands
    check "filer" in FilePathCommands
    check "filetree" in FilePathCommands

  test "FilePathCommands contains the runnable long forms":
    check "edit" in FilePathCommands
    check "vsplit" in FilePathCommands
    check "hsplit" in FilePathCommands

  test "FilePathCommands excludes TOML-only names":
    ## The parser rejects an `isTomlOnly` name, so offering path completion
    ## for it leads to `Unknown command` on Enter.
    check "save" notin FilePathCommands
    check "editconfigfile" notin FilePathCommands

suite "CommandCompletion - cmdPopupDescSelectedStyle":
  test "keeps the description's italic over the current-line background":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.popupWindowDetail].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    let style = cmdPopupDescSelectedStyle()
    check Italic in style.modifiers
    check style.fg == getThemeStyle(EditorColorPairIndex.popupWindowDetail).fg
    check style.bg == getThemeStyle(EditorColorPairIndex.popupWinCurrentLine).bg

  test "takes the current line's italic":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.popupWinCurrentLine].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    check Italic in cmdPopupDescSelectedStyle().modifiers

suite "CommandCompletion - popup constants":
  test "Constants have expected values":
    check DefaultMaxVisible == 10
    check MinPopupWidth == 20
    check MaxPopupWidth == 60

suite "CommandCompletion - edge cases":
  test "fuzzyMatch with special characters":
    check fuzzyMatch("f_b", "foo_bar") == true
    check fuzzyMatch("fb", "foo_bar") == true

  test "matchScore with mixed case":
    let score1 = matchScore("Test", "TestCase")
    let score2 = matchScore("test", "TestCase")
    # Exact case match should have bonus
    check score1 > score2

  test "parseCommandLine with empty argument after space":
    let (cmd, arg) = parseCommandLine(":e ")
    check cmd == "e"
    check arg == ""

  test "parseCommandLine strips double quotes from argument":
    let (cmd, arg) = parseCommandLine(":e \"/path/with spaces/file.txt\"")
    check cmd == "e"
    check arg == "/path/with spaces/file.txt"

  test "parseCommandLine strips single quotes from argument":
    let (cmd, arg) = parseCommandLine(":e '/path/with spaces/file.txt'")
    check cmd == "e"
    check arg == "/path/with spaces/file.txt"

  test "parseCommandLine preserves path with spaces (no quotes)":
    let (cmd, arg) = parseCommandLine(":e /path/with spaces/file.txt")
    check cmd == "e"
    check arg == "/path/with spaces/file.txt"

  test "collectSetOptions finds tabstop with value format":
    let options = collectSetOptions("tab")
    var hasTabstop = false
    for opt in options:
      if opt.command == "tabstop":
        hasTabstop = true
        check opt.description.len > 0
    check hasTabstop

  test "Int value options include example syntax in completion description":
    let options = collectSetOptions("tab")
    for opt in options:
      if opt.command == "tabstop":
        check "(e.g., tabstop=4)" in opt.description

  test "Float value options include example syntax in completion description":
    let options = collectSetOptions("scroll")
    var found = false
    for opt in options:
      if opt.command == "scrollfriction":
        found = true
        check "(e.g., scrollfriction=80.0)" in opt.description
    check found

  test "Completion descriptions do not leak markdown backticks":
    # `SetOptionSpec.description` is a structured `Description` that
    # carries inline-code segments (e.g. ``"Highlight inline color
    # codes (`#RRGGBB`, `#RGB`)"``) for the howtouse.md renderer. The
    # completion popup paints descriptions to the terminal verbatim, so
    # `toPlainText` must drop the code-span markers before the string
    # reaches the popup — otherwise raw `` ` `` glyphs would show.
    let options = collectSetOptions("")
    for opt in options:
      check '`' notin opt.description

  test "filterAndSortEntries with fuzzy match":
    let mgr = newCommandCompletionManager()
    mgr.allCommands = @[
      CommandCompletionEntry(
        command: "vsplit", description: "Vertical split", matchScore: 0
      ),
      CommandCompletionEntry(
        command: "split", description: "Horizontal split", matchScore: 0
      ),
    ]

    # "vsp" should fuzzy match "vsplit"
    let entries = mgr.filterAndSortEntries("vsp")
    check entries.len == 1
    check entries[0].command == "vsplit"

  test "calculateCommandPopupPosition with empty entries":
    let entries: seq[CommandCompletionEntry] = @[]
    let pos = calculateCommandPopupPosition(80, 24, entries)
    check pos.height == 2 # Just borders

  test "calculateCommandPopupPosition respects maxVisible limit":
    var entries: seq[CommandCompletionEntry] = @[]
    for i in 0 ..< 20:
      entries.add(
        CommandCompletionEntry(
          command: "cmd" & $i, description: "", matchScore: 100 - i
        )
      )
    let pos = calculateCommandPopupPosition(80, 24, entries, maxVisible = 5)
    check pos.height == 7 # 5 items + 2 for border

  test "selectNext and selectPrevious with single entry":
    let mgr = newCommandCompletionManager()
    mgr.menu.entries =
      @[CommandCompletionEntry(command: "only", description: "", matchScore: 100)]

    check mgr.menu.selectedIndex == -1
    mgr.selectNext()
    check mgr.menu.selectedIndex == 0
    mgr.selectNext()
    check mgr.menu.selectedIndex == -1 # Wrap to no selection

    mgr.selectPrevious()
    check mgr.menu.selectedIndex == 0
    mgr.selectPrevious()
    check mgr.menu.selectedIndex == -1 # Wrap to no selection

  test "triggerCompletion with empty command text":
    let parser = newCommandLineParser()
    parser.addAlias("quit", claQuit)

    let mgr = newCommandCompletionManager()
    mgr.triggerCompletion(parser, ":")

    # Empty prefix should show all commands
    check mgr.state == ccsActive
    check mgr.menu.entries.len == 1

  test "Command descriptions are from CommandDescriptions table":
    let parser = newCommandLineParser()
    parser.addAlias("q", claQuit)
    parser.addAlias("w", claSave)
    parser.addAlias("wq", claSaveAndQuit)

    let commands = collectCommands(parser)
    for cmd in commands:
      # Descriptions now match the help text wording (the unified source of
      # truth in `command_line_commands.CommandLineCommandTable`).
      if cmd.command == "q":
        check cmd.description == "Quit"
      if cmd.command == "w":
        check cmd.description == "Write file"
      if cmd.command == "wq":
        check cmd.description == "Write and close the window"

  test "Abbreviations are not listed":
    let config = newCommandConfig()
    config.loadDefaultConfig()

    let parser = newCommandLineParser()
    config.applyToParser(parser)

    let commands = collectCommands(parser)
    check commands.countIt(it.command == "version") == 1
    check commands.countIt(it.command == "ve") == 0

  test "All default commands have descriptions":
    let config = newCommandConfig()
    config.loadDefaultConfig()

    let parser = newCommandLineParser()
    config.applyToParser(parser)

    let commands = collectCommands(parser)
    for cmd in commands:
      check cmd.description.len > 0

  test "loadDefaultConfig aliases and CommandDescriptions are in sync":
    ## Both derive from `CommandLineCommandTable`, so the key sets must
    ## match exactly: the popup must never offer a command the parser can't
    ## dispatch, and a runnable command must never be missing from the popup.
    let config = newCommandConfig()
    config.loadDefaultConfig()

    var configAliases: seq[string]
    for alias in config.aliases.keys:
      configAliases.add(alias)
    configAliases.sort()

    var descKeys: seq[string]
    for key in CommandDescriptions.keys:
      descKeys.add(key)
    descKeys.sort()

    check configAliases == descKeys

    for alias in configAliases:
      check alias in CommandDescriptions
      check CommandDescriptions.getOrDefault(alias).len > 0

  test "SetOptions contains common vim options":
    let options = collectSetOptions("")
    var optionNames: seq[string] = @[]
    for opt in options:
      optionNames.add(opt.command)

    check "number" in optionNames
    check "nonumber" in optionNames
    check "wrap" in optionNames
    check "nowrap" in optionNames
    check "hlsearch" in optionNames
    check "nohlsearch" in optionNames
    check "tabstop" in optionNames
    check "shiftwidth" in optionNames
    check "softtabstop" in optionNames
    check "syntax" in optionNames

suite "CommandCompletion - SetOptions and executeSet sync":
  test "All executeSet options have completion entries":
    ## Definitive list of all primary option names accepted by
    ## command_handler.executeSet. When adding a new :set option to
    ## executeSet, add its primary name here; the test will fail if the
    ## corresponding SetOptions completion entry is missing.
    const executeSetPrimaryOptions = [
      # Boolean options
      "number",
      "nonumber",
      "relativenumber",
      "norelativenumber",
      "cursorline",
      "nocursorline",
      "cursorcolumn",
      "nocursorcolumn",
      "statusline",
      "nostatusline",
      "syntax",
      "nosyntax",
      "indentationlines",
      "noindentationlines",
      "autoindent",
      "noautoindent",
      "autocloseparen",
      "noautocloseparen",
      "autodeleteparen",
      "noautodeleteparen",
      "clipboard",
      "noclipboard",
      "smoothscroll",
      "nosmoothscroll",
      "livereload",
      "nolivereload",
      "icon",
      "noicon",
      "highlightcurrentline",
      "nohighlightcurrentline",
      "highlightcurrentword",
      "nohighlightcurrentword",
      "highlightfullspace",
      "nohighlightfullspace",
      "highlightparen",
      "nohighlightparen",
      "highlightfindchar",
      "nohighlightfindchar",
      "highlightcolorcode",
      "nohighlightcolorcode",
      "highlightgitconflict",
      "nohighlightgitconflict",
      "highlightgitconflicttwocolor",
      "nohighlightgitconflicttwocolor",
      "highlighturi",
      "nohighlighturi",
      "highlightyank",
      "nohighlightyank",
      "multistatusline",
      "nomultistatusline",
      "ignorecase",
      "noignorecase",
      "smartcase",
      "nosmartcase",
      "incsearch",
      "noincsearch",
      "hlsearch",
      "nohlsearch",
      "buildonsave",
      "nobuildonsave",
      "showgitinactive",
      "noshowgitinactive",
      "wrap",
      "nowrap",
      "expandtab",
      "noexpandtab",
      # Scrollbar
      "scrollbar",
      "noscrollbar",
      # Folds
      "foldenable",
      "nofoldenable",
      # Split placement
      "splitright",
      "nosplitright",
      "splitbelow",
      "nosplitbelow",
      "mouse",
      "nomouse",
      # Undo file
      "undofile",
      "noundofile",
      # Integer options
      "tabstop",
      "shiftwidth",
      "softtabstop",
      "scrollbarwidth",
      # Float options
      "scrollfriction",
      "scrollairdrag",
      # Options taking a name
      "foldmethod",
    ]
    for opt in executeSetPrimaryOptions:
      check opt in SetOptions

  test "All SetOptions entries are in executeSet primary list":
    ## Reverse check: every completion entry should correspond to a real
    ## option that executeSet handles. Update executeSetPrimaryOptions
    ## above if this test fails after adding a new option.
    const executeSetPrimaryOptions = [
      "number", "nonumber", "relativenumber", "norelativenumber", "cursorline",
      "nocursorline", "cursorcolumn", "nocursorcolumn", "statusline", "nostatusline",
      "syntax", "nosyntax", "indentationlines", "noindentationlines", "autoindent",
      "noautoindent", "autocloseparen", "noautocloseparen", "autodeleteparen",
      "noautodeleteparen", "clipboard", "noclipboard", "smoothscroll", "nosmoothscroll",
      "livereload", "nolivereload", "icon", "noicon", "highlightcurrentline",
      "nohighlightcurrentline", "highlightcurrentword", "nohighlightcurrentword",
      "highlightfullspace", "nohighlightfullspace", "highlightparen",
      "nohighlightparen", "highlightfindchar", "nohighlightfindchar",
      "highlightcolorcode", "nohighlightcolorcode", "highlightgitconflict",
      "nohighlightgitconflict", "highlightgitconflicttwocolor",
      "nohighlightgitconflicttwocolor", "highlighturi", "nohighlighturi",
      "highlightyank", "nohighlightyank", "multistatusline", "nomultistatusline",
      "ignorecase", "noignorecase", "smartcase", "nosmartcase", "incsearch",
      "noincsearch", "hlsearch", "nohlsearch", "buildonsave", "nobuildonsave",
      "showgitinactive", "noshowgitinactive", "wrap", "nowrap", "expandtab",
      "noexpandtab", "scrollbar", "noscrollbar", "foldenable", "nofoldenable",
      "splitright", "nosplitright", "splitbelow", "nosplitbelow", "mouse", "nomouse",
      "undofile", "noundofile", "tabstop", "shiftwidth", "softtabstop",
      "scrollbarwidth", "scrollfriction", "scrollairdrag", "foldmethod",
    ]
    for key in SetOptions.keys:
      check key in executeSetPrimaryOptions

suite "CommandCompletion - renderCommandCompletionPopup wide char":
  test "Wide char command writes continuation cell to prevent ghost":
    # Wide (2-col) characters must set an empty continuation cell at x+1 so
    # celina's diff can repaint the second column on popup close.
    let menu = CommandCompletionMenu(
      entries: @[CommandCompletionEntry(command: "日本語", description: "")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = CommandPopupPosition(x: 0, y: 0, width: 12, height: 3)

    var termBuffer = newBuffer(80, 24)
    renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = true)

    # Content starts at (1, 1) due to border
    check termBuffer[1, 1].symbol == "日"
    check termBuffer[2, 1].symbol == ""
    check termBuffer[2, 1].style == termBuffer[1, 1].style
    check termBuffer[3, 1].symbol == "本"
    check termBuffer[4, 1].symbol == ""
    check termBuffer[4, 1].style == termBuffer[3, 1].style

suite "CommandCompletion - renderCommandCompletionPopup narrow width":
  test "Narrow popup width does not crash (command with description)":
    let menu = CommandCompletionMenu(
      entries:
        @[CommandCompletionEntry(command: "write", description: "save the buffer")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    for w in [2, 3, 4, 5, 6, 8]:
      let pos = CommandPopupPosition(x: 0, y: 0, width: w, height: 3)
      renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = true)

  test "Zero-width popup does not crash":
    let menu = CommandCompletionMenu(
      entries: @[CommandCompletionEntry(command: "quit", description: "")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    var termBuffer = newBuffer(80, 24)
    for w in [0, 1, 2]:
      let pos = CommandPopupPosition(x: 0, y: 0, width: w, height: 3)
      renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = false)

suite "CommandCompletion - display-width sizing (CJK/wide chars)":
  test "calculateMaxCommandWidth reports display cells for CJK commands":
    # "コマンド" = 4 CJK runes × 2 = 8 cells; "quit" = 4 cells.
    let entries = @[
      CommandCompletionEntry(command: "quit", description: "", matchScore: 100),
      CommandCompletionEntry(command: "コマンド", description: "", matchScore: 90),
    ]
    check calculateMaxCommandWidth(entries) == 8

  test "calculateMaxCommandWidth mixes ASCII and CJK by display width":
    # "abc漢字" = 3 ASCII + 2 CJK × 2 = 7 cells; "abcdef" = 6 cells.
    let entries = @[
      CommandCompletionEntry(command: "abcdef", description: "", matchScore: 100),
      CommandCompletionEntry(command: "abc漢字", description: "", matchScore: 90),
    ]
    check calculateMaxCommandWidth(entries) == 7

  test "calculateMaxDescriptionWidth reports display cells for CJK descriptions":
    # "保存する" = 4 CJK × 2 = 8 cells; "save" = 4 cells.
    let entries = @[
      CommandCompletionEntry(command: "a", description: "save", matchScore: 100),
      CommandCompletionEntry(command: "b", description: "保存する", matchScore: 90),
    ]
    check calculateMaxDescriptionWidth(entries) == 8

suite "CommandCompletion - truncation display-width boundaries":
  test "CJK command truncates by display width, not rune count":
    # The 16 columns of the command do not fit in 15. Less the gap of 2, 13 are
    # left: a third (4) for the description and 9 for the command, "日本語日"(8)
    # + "…"(1).
    let menu = CommandCompletionMenu(
      entries: @[
        CommandCompletionEntry(
          command: "日本語日本語日本", description: "説明"
        )
      ],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = CommandPopupPosition(x: 0, y: 0, width: 15, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[6, 0].symbol == "日"
    check termBuffer[8, 0].symbol == "…"
    check termBuffer[11, 0].symbol == "説"

  test "CJK description truncates by display width, not rune count":
    # command "q" (1) + gap(2) → description slot from col 3. contentWidth = 8.
    # remainingWidth = 8 - (1 + gap fill up to 1+2=3) = 5. Description "説明文字列"
    # = 10 cells, truncated to "説明"(4) + "…"(1) = 5 cells.
    let menu = CommandCompletionMenu(
      entries: @[CommandCompletionEntry(command: "q", description: "説明文字列")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = CommandPopupPosition(x: 0, y: 0, width: 8, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "q"
    # command padded to maxCmdWidth (1) + gap (2) → description starts at col 3.
    check termBuffer[3, 0].symbol == "説"
    check termBuffer[5, 0].symbol == "明"
    check termBuffer[7, 0].symbol == "…"

  test "CJK command that exactly fits is not truncated":
    # No description, so the command has the whole 4 columns.
    let menu = CommandCompletionMenu(
      entries: @[CommandCompletionEntry(command: "日本", description: "")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisible: 10,
    )
    let pos = CommandPopupPosition(x: 0, y: 0, width: 4, height: 1)

    var termBuffer = newBuffer(80, 24)
    renderCommandCompletionPopup(termBuffer, menu, pos, showBorder = false)

    check termBuffer[0, 0].symbol == "日"
    check termBuffer[2, 0].symbol == "本"
    check termBuffer[4, 0].symbol == " "

suite "CommandCompletion - CJK popup sizing":
  test "calculateCommandPopupPosition sizes popupWidth by display cells for CJK":
    # command "日本語コマンド" = 7 CJK × 2 = 14 cells; description empty.
    # contentWidth = max(MinPopupWidth=20, min(14 + PopupPadding, MaxPopupWidth=60))
    # = max(20, min(16, 60)) = 20 (clamped to MinPopupWidth).
    let entries = @[
      CommandCompletionEntry(
        command: "日本語コマンド", description: "", matchScore: 100
      )
    ]
    let pos = calculateCommandPopupPosition(80, 24, entries)

    check pos.width == 20 + 2 # MinPopupWidth + border

  test "calculateCommandPopupPosition widens beyond MinPopupWidth for wide CJK":
    # 15 CJK runes × 2 = 30 cells + PopupPadding(2) = 32, above MinPopupWidth.
    var wide = ""
    for _ in 0 ..< 15:
      wide.add("あ")
    let entries =
      @[CommandCompletionEntry(command: wide, description: "", matchScore: 100)]
    let pos = calculateCommandPopupPosition(80, 24, entries)

    check pos.width == 30 + 2 + 2 # content(32) + border(2)
