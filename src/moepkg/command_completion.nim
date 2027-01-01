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

## Command mode auto-completion system
##
## This module provides command completion functionality for command mode.
## It collects available commands and presents them in a popup menu for selection.

import std/[algorithm, options, sequtils, strutils, unicode, tables, os]

import pkg/results

import celina_backend as celina

import
  command_line,
  command_line/range_parser,
  command_line_commands,
  fuzzy_match,
  help_description,
  setting_options,
  popup_render,
  color,
  unicode_utils,
  logger

import types/[command_completion_types, popup_size]
import picker/catalog
from theme import DefaultThemeName, ThemeFileExt, userThemesDirs
from syntax/tokenizer import
  SourceLanguage, sourceLanguageToFiletype, sourceLanguageToStr
export command_completion_types

const
  DefaultMaxVisible* = 10
  MinPopupWidth* = 20
  MaxPopupWidth* = 60
  DefaultWidthLimits* = MenuWidthLimits(min: MinPopupWidth, max: MaxPopupWidth)

# Command descriptions — derived from the canonical `CommandLineCommandTable`
# in `command_line_commands.nim`. Specs with an empty completionDescription
# are excluded.
const CommandDescriptions*: Table[string, string] = block:
  var t: Table[string, string]
  for spec in CommandLineCommandTable:
    if spec.completionDescription.len > 0:
      t[spec.name] = spec.completionDescription
  t

# Commands that take file path arguments. Derived from the canonical
# `CommandLineCommandTable` filtered on `takesFilePath` so the list of
# names eligible for file-path completion lives in exactly one place.
const FilePathCommands*: seq[string] = block:
  var s: seq[string]
  for spec in CommandLineCommandTable:
    if spec.takesFilePath:
      s.add(spec.name)
  s

const DirectoryCommands*: seq[string] = block:
  ## The `FilePathCommands` whose completion lists directories only.
  var s: seq[string]
  for spec in CommandLineCommandTable:
    if spec.completesDirectories:
      doAssert spec.takesFilePath,
        spec.name & ": completesDirectories needs takesFilePath"
      s.add(spec.name)
  s

const CompletesAfter*: Table[string, string] = block:
  ## The commands that come after another, by name.
  var t: Table[string, string]
  for spec in CommandLineCommandTable:
    if spec.completesAfter.len > 0:
      t[spec.name] = spec.completesAfter
  t

const FilePathActions*: set[CommandLineAction] = block:
  ## The actions of the `FilePathCommands`, which a user alias or an
  ## abbreviation may name as well.
  var actions: set[CommandLineAction]
  for spec in CommandLineCommandTable:
    if spec.takesFilePath and spec.action.isSome:
      actions.incl spec.action.get
  for spec in CommandLineCommandTable:
    if spec.action.isSome and spec.action.get in actions and not spec.isTomlOnly:
      doAssert spec.takesFilePath,
        spec.name & ": runs a file path command's action without takesFilePath"
  actions

const DirectoryActions*: set[CommandLineAction] = block:
  ## The actions of the `DirectoryCommands`.
  var actions: set[CommandLineAction]
  for spec in CommandLineCommandTable:
    if spec.completesDirectories:
      actions.incl spec.action.get
  for spec in CommandLineCommandTable:
    if spec.action.isSome and spec.action.get in actions and not spec.isTomlOnly:
      doAssert spec.completesDirectories,
        spec.name & ": runs a directory command's action without completesDirectories"
  actions

# Set options — derived from the canonical SetOptionTable so the completion
# popup, the help text, and the :set parser all share the same source of
# truth. Bool toggles map both positive and negative names to the same
# combined description ("Show/hide line numbers"); value options append the
# inline example (e.g., "tabstop=4") so users see the value syntax.
#
# `spec.description` is a structured `Description` (text + inline-code
# segments). The completion popup paints descriptions to the terminal
# verbatim, so render via `toPlainText` to drop the code-span markers
# that `help_markdown.nim` uses for the howtouse.md tables.
const SetOptions*: Table[string, string] = block:
  var t: Table[string, string]
  for spec in SetOptionTable:
    let desc = toPlainText(spec.description)
    case spec.kind
    of sokBool:
      t[spec.longName] = desc
      t["no" & spec.longName] = desc
    of sokInt:
      t[spec.longName] =
        desc & " (e.g., " & spec.longName & "=" & $spec.intExample & ")"
    of sokFloat:
      t[spec.longName] =
        desc & " (e.g., " & spec.longName & "=" & $spec.floatExample & ")"
    of sokChoice:
      t[spec.longName] = desc & " (" & spec.choices.join(", ") & ")"
  t

# Command collection

proc collectCommands*(parser: CommandLineParser): seq[CommandCompletionEntry] =
  ## Collect all available commands from the parser's aliases
  result = @[]
  var seenCommands: seq[string] = @[]

  for alias in parser.aliases.keys:
    if alias notin seenCommands:
      seenCommands.add(alias)
      let desc =
        if alias in parser.aliasDescriptions:
          parser.aliasDescriptions[alias]
        elif alias in CommandDescriptions:
          CommandDescriptions[alias]
        else:
          "User alias"
      result.add(
        CommandCompletionEntry(command: alias, description: desc, matchScore: 0)
      )

  # Add shell commands
  for name, entry in parser.shellCommands.pairs:
    if name notin seenCommands:
      seenCommands.add(name)
      let desc =
        if entry.description.len > 0:
          entry.description
        else:
          "Shell: " & entry.command
      result.add(
        CommandCompletionEntry(command: name, description: desc, matchScore: 0)
      )

  # Sort alphabetically
  result.sort do(a, b: CommandCompletionEntry) -> int:
    cmp(a.command, b.command)

proc stripQuotes(raw: string): string =
  if raw.len == 0:
    return ""

  let trimmed = raw.strip()
  if trimmed.len >= 2 and (
    (trimmed[0] == '"' and trimmed[^1] == '"') or
    (trimmed[0] == '\'' and trimmed[^1] == '\'')
  ):
    return trimmed[1 ..^ 2]
  return trimmed

proc rangePart*(commandText: string): string =
  ## The range in front of the command's name with the blanks and colons around
  ## it: ":1,5 e foo" -> "1,5 ". Only those blanks and colons when there is no
  ## range: ": e" -> " ".
  if commandText.len <= 1:
    return ""
  let prefix = parseExRangePrefix(commandText).valueOr:
    return ""
  commandText[1 ..< max(1, prefix.rest)]

proc hasRange*(commandText: string): bool =
  ## Whether a range is in front of the command's name.
  let prefix = parseExRangePrefix(commandText).valueOr:
    return false
  prefix.range.kind != erkCurrent

proc takesRange(parser: CommandLineParser, name: string): bool =
  let parsed = parser.parseCommandLine(":" & name)
  RangeUses[parsed.abbreviatedAction.get(parsed.action)] == ruTaken

proc parseCommandLine*(commandText: string): tuple[cmd: string, arg: string] =
  ## Parse command text into command and argument parts, without the range.
  ## Example: ":e foo" -> ("e", "foo"), ":1,5set number" -> ("set", "number")
  if commandText.len <= 1:
    return ("", "")

  let text = commandText[1 + commandText.rangePart.len ..^ 1]
  let spacePos = text.find(' ')
  if spacePos < 0:
    return (text, "")

  let cmd = text[0 ..< spacePos]
  let arg = stripQuotes(text[spacePos + 1 ..^ 1])
  return (cmd, arg)

proc extractCommandPrefix*(commandText: string): string =
  ## Extract the command prefix from commandText (after ":")
  ## Example: ":wq" -> "wq", ":set num" -> "set"
  parseCommandLine(commandText).cmd

proc rawArgument*(commandText: string): string =
  ## What follows the command's name and the space after it, as typed: blanks
  ## and quotes kept.
  let text = commandText.substr(1 + commandText.rangePart.len)
  let spacePos = text.find(' ')
  if spacePos < 0:
    ""
  else:
    text.substr(spacePos + 1)

proc isPastFirstArgument(commandText, cmd: string): bool =
  ## Whether the first argument of `cmd` is over, by whitespace after it.
  commandText
    .substr(2 + commandText.rangePart.len + cmd.len)
    .strip(trailing = false)
    .contains(Whitespace)

proc inArguments*(commandText: string): bool =
  ## Whether `commandText` has gone past the command's name.
  ' ' in commandText.substr(1 + commandText.rangePart.len)

proc argumentAction*(
    parser: CommandLineParser, commandText: string
): CommandLineAction =
  ## The action `commandText` runs once the parser resolves user aliases,
  ## abbreviations and shell commands: the same resolution `execute` goes
  ## through.
  let parsed = parser.parseCommandLine(commandText)
  parsed.abbreviatedAction.get(parsed.action)

proc completesDirectories*(parser: CommandLineParser, commandText: string): bool =
  ## Whether the arguments of the command `commandText` runs are directories
  ## only.
  parser.argumentAction(commandText) in DirectoryActions

proc collectFilePaths*(
    basePath: string, prefix: string, directoriesOnly = false
): seq[CommandCompletionEntry] =
  ## Collect file and directory paths for completion
  result = @[]

  # Determine the directory to list and the filter prefix
  var searchDir: string
  var filterPrefix: string

  # Empty when the current directory has been removed.
  let base =
    if basePath.len > 0:
      basePath
    else:
      try:
        getCurrentDir()
      except OSError:
        ""

  if prefix.len == 0:
    if base.len == 0:
      return @[]
    searchDir = base
    filterPrefix = ""
  elif prefix == "~":
    # Complete the bare "~" to "~/" so selecting it continues into the home
    # directory instead of listing the home directory's parent.
    if dirExists(expandTilde(prefix)):
      return @[
        CommandCompletionEntry(command: "~/", description: "Directory", matchScore: 100)
      ]
    return @[]
  elif prefix.startsWith("/") or prefix.startsWith("~"):
    # Absolute path or home-relative path
    let expandedPrefix =
      if prefix.startsWith("~"):
        expandTilde(prefix)
      else:
        prefix
    # Only enter directory if prefix ends with /
    if prefix.endsWith("/") and dirExists(expandedPrefix):
      searchDir = expandedPrefix
      filterPrefix = ""
    else:
      searchDir = parentDir(expandedPrefix)
      filterPrefix = extractFilename(expandedPrefix)
  else:
    # Relative path
    if base.len == 0:
      return @[]
    let fullPath = base / prefix
    # Only enter directory if prefix ends with /
    if prefix.endsWith("/") and dirExists(fullPath):
      searchDir = fullPath
      filterPrefix = ""
    else:
      # Derive the directory to search from the prefix itself, not from
      # `parentDir(base / prefix)`: `base / "."` normalizes to `base`, so the
      # latter would ascend above `base` for dot prefixes (e.g. "."). Joining
      # `parentDir(prefix)` onto `base` keeps the search inside `base`.
      searchDir = base / parentDir(prefix)
      filterPrefix = extractFilename(prefix)

  if not dirExists(searchDir):
    return @[]

  try:
    for kind, path in walkDir(searchDir):
      let isDir = kind in {pcDir, pcLinkToDir}
      if directoriesOnly and not isDir:
        continue
      let filename = extractFilename(path)
      if filename.startsWith(".") and filterPrefix.len > 0 and
          not filterPrefix.startsWith("."):
        continue

      if filterPrefix.len == 0 or
          filename.toLowerAscii.startsWith(filterPrefix.toLowerAscii):
        let displayName =
          if isDir:
            filename & "/"
          else:
            filename
        let desc = if isDir: "Directory" else: "File"
        result.add(
          CommandCompletionEntry(
            command: displayName,
            description: desc,
            matchScore: if isDir: 100 else: 50, # Prefer directories
          )
        )

    # Sort: directories first, then alphabetically
    result.sort do(a, b: CommandCompletionEntry) -> int:
      if a.command.endsWith("/") and not b.command.endsWith("/"):
        -1
      elif not a.command.endsWith("/") and b.command.endsWith("/"):
        1
      else:
        cmp(a.command.toLowerAscii, b.command.toLowerAscii)
  except OSError as e:
    logDebug "command_completion", "Failed to scan directory for completion: " & e.msg

proc sortByScore(entries: var seq[CommandCompletionEntry]) =
  ## Best match first, then alphabetically.
  entries.sort do(a, b: CommandCompletionEntry) -> int:
    if a.matchScore != b.matchScore:
      b.matchScore - a.matchScore
    else:
      cmp(a.command, b.command)

proc collectSetOptions*(prefix: string): seq[CommandCompletionEntry] =
  ## Collect :set options for completion
  result = @[]

  for option, desc in SetOptions:
    if prefix.len == 0 or fuzzyMatch(prefix, option):
      let score =
        if prefix.len > 0:
          matchScore(prefix, option)
        else:
          0
      result.add(
        CommandCompletionEntry(command: option, description: desc, matchScore: score)
      )

  result.sortByScore()

proc namesSyntaxOption(name: string): bool =
  ## Whether `name` is the `syntax` option, long or short.
  for spec in SetOptionTable:
    if spec.kind == sokBool and spec.boolOption == bsoSyntax:
      return name == spec.longName or name == spec.shortName

proc choiceOption(name: string): Option[SetOptionSpec] =
  ## The option `name` names, long or short, when it takes one of a few names.
  for spec in SetOptionTable:
    if spec.kind == sokChoice and (name == spec.longName or name == spec.shortName):
      return some(spec)

proc collectChoices*(spec: SetOptionSpec, prefix: string): seq[CommandCompletionEntry] =
  ## The names `spec` takes that `prefix` begins.
  for choice in spec.choices:
    if choice.startsWith(prefix):
      result.add CommandCompletionEntry(command: choice, description: "")

proc collectSyntaxLanguages*(prefix: string): seq[CommandCompletionEntry] =
  ## The values `:set syntax=` takes that `prefix` matches: `on`, `off` and the
  ## languages by their `${filetype}` names.
  var candidates =
    @[("on", "The file's language, with highlighting on"), ("off", "No highlighting")]
  for language in succ(langNone) .. high(SourceLanguage):
    candidates.add (sourceLanguageToFiletype[language], sourceLanguageToStr[language])
  for (name, description) in candidates:
    if fuzzyMatch(prefix, name):
      result.add CommandCompletionEntry(
        command: name, description: description, matchScore: matchScore(prefix, name)
      )
  result.sortByScore()

proc collectPickerSources*(prefix: string): seq[CommandCompletionEntry] =
  ## The sources `:picker` takes, and `resume`, that `prefix` begins.
  for source in OfferedPickerSources:
    if ($source).startsWith(prefix):
      result.add CommandCompletionEntry(
        command: $source, description: PickerSourceDescriptions[source]
      )
  if PickerResume.startsWith(prefix):
    result.add CommandCompletionEntry(
      command: PickerResume, description: PickerResumeDescription
    )

proc collectPickerSourceArgs*(prefix: string): seq[CommandCompletionEntry] =
  ## What grep_string takes after it that `prefix` begins.
  if PickerVisual.startsWith(prefix):
    result.add CommandCompletionEntry(
      command: PickerVisual, description: PickerVisualDescription
    )

proc collectThemeNames*(prefix: string): seq[CommandCompletionEntry] =
  ## The names `:theme` takes that `prefix` matches: the built-in theme and the
  ## user's theme files.
  var matches: seq[(string, string)]
  if fuzzyMatch(prefix, DefaultThemeName):
    matches.add (DefaultThemeName, "Built-in theme")
  for themesDir in userThemesDirs():
    if not dirExists(themesDir):
      continue
    try:
      # Without `checkDir` an unreadable directory looks empty.
      for _, path in walkDir(themesDir, checkDir = true):
        let (_, name, ext) = splitFile(path)
        # `:theme` takes one word, and "default" is always the built-in theme.
        if ext != ThemeFileExt or name.startsWith(".") or name == DefaultThemeName or
            name.contains(Whitespace):
          continue
        # Runs on every key, so only the matches are stat'ed.
        let match = (name, "Theme file")
        if fuzzyMatch(prefix, name) and match notin matches and fileExists(path):
          matches.add match
    except OSError as e:
      logDebug "command_completion", "Failed to scan themes for completion: " & e.msg
  for (name, description) in matches:
    result.add CommandCompletionEntry(
      command: name, description: description, matchScore: matchScore(prefix, name)
    )
  result.sortByScore()

proc collectSyntaxSubcommands*(prefix: string): seq[CommandCompletionEntry] =
  ## The arguments `:syntax` takes that `prefix` begins.
  for (name, description) in [
    ("on", "Highlighting on, with every buffer's file type"),
    ("enable", "The same as on"),
    ("off", "Highlighting off everywhere"),
  ]:
    if name.startsWith(prefix):
      result.add CommandCompletionEntry(command: name, description: description)

# Completion menu operations

proc newCommandCompletionManager*(): CommandCompletionManager =
  ## Create a new command completion manager
  CommandCompletionManager(
    state: ccsIdle,
    mode: cmCommand,
    menu: CommandCompletionMenu(
      entries: @[],
      selectedIndex: -1, # -1 = no selection
      scrollOffset: 0,
      maxVisible: DefaultMaxVisible,
      prefix: "",
    ),
    allCommands: @[],
    baseCommand: "",
  )

proc filterAndSortEntries*(
    mgr: CommandCompletionManager, prefix: string
): seq[CommandCompletionEntry] =
  ## Filter commands by prefix and sort by match score
  result = @[]

  if prefix.len == 0:
    # Show all commands sorted alphabetically
    return mgr.allCommands

  # Filter and score
  for entry in mgr.allCommands:
    var score = matchScore(prefix, entry.command)
    let first = CompletesAfter.getOrDefault(entry.command)
    if first.len > 0 and first.startsWith(prefix.toLowerAscii):
      score = min(score, matchScore(prefix, first) - 1)
    if score > 0:
      var newEntry = entry
      newEntry.matchScore = score
      result.add(newEntry)

  # Sort by score (descending)
  result.sort do(a, b: CommandCompletionEntry) -> int:
    b.matchScore - a.matchScore

proc updateFilter*(mgr: CommandCompletionManager, prefix: string) =
  ## Update the completion filter with new prefix
  mgr.menu.prefix = prefix
  mgr.menu.entries = mgr.filterAndSortEntries(prefix)
  mgr.menu.selectedIndex = -1 # Reset to no selection
  mgr.menu.scrollOffset = 0
  # Cancel completion if no matches
  if mgr.menu.entries.len == 0:
    mgr.state = ccsIdle

proc triggerCompletion*(
    mgr: CommandCompletionManager, parser: CommandLineParser, commandText: string
) =
  ## Trigger completion for command mode (command names only)
  let prefix = extractCommandPrefix(commandText)

  # Collect commands if not already done
  if mgr.allCommands.len == 0:
    mgr.allCommands = collectCommands(parser)

  mgr.mode = cmCommand
  mgr.baseCommand = ""
  mgr.argStartX = commandText.rangePart.charLen # At the `:`, or after the range

  # Filter entries
  mgr.updateFilter(prefix)
  if commandText.hasRange:
    # Only a command that takes the range, as any other refuses it.
    mgr.menu.entries.keepItIf(parser.takesRange(it.command))

  # Only show if we have entries
  if mgr.menu.entries.len > 0:
    mgr.state = ccsActive
  else:
    mgr.state = ccsIdle

proc triggerArgumentCompletion*(
    mgr: CommandCompletionManager,
    commandText: string,
    parser: CommandLineParser,
    basePath: string = "",
) =
  ## Trigger completion for command arguments (files, options, etc.).
  ##
  ## `parser` decides which command the typed name runs, so a user alias, a
  ## shell command or a disabled command that reuses a built-in name or
  ## abbreviation does not get that command's argument completions.
  if parser.parseCommandLine(commandText).refusal.len > 0:
    # Nothing to complete for a line that cannot run, as a refused range.
    mgr.state = ccsIdle
    return
  let (cmd, arg) = parseCommandLine(commandText)

  # Nothing but a range, as in `:1,5 `, leaves no name to complete for.
  if cmd.len == 0:
    mgr.state = ccsIdle
    return

  mgr.baseCommand = cmd

  # Base position: 1 for ":" + range and command length + 1 for space
  let baseArgX = 1 + commandText.rangePart.charLen + cmd.charLen + 1

  let action = parser.argumentAction(commandText)

  # What the menu filters by; a `:set` value leaves its option out.
  var prefix = arg

  # Determine completion mode based on command
  if action == claSet:
    let eq = arg.find('=')
    let choices =
      if eq >= 0:
        arg[0 ..< eq].toLowerAscii.choiceOption
      else:
        none(SetOptionSpec)
    if eq >= 0 and (arg[0 ..< eq].toLowerAscii.namesSyntaxOption or choices.isSome):
      mgr.mode = cmSetValue
      prefix = arg[eq + 1 .. ^1]
      mgr.menu.entries =
        if choices.isSome:
          choices.get.collectChoices(prefix)
        else:
          collectSyntaxLanguages(prefix)
      mgr.argStartX = baseArgX + arg[0 .. eq].charLen
    else:
      mgr.mode = cmSetOption
      mgr.menu.entries = collectSetOptions(arg)
      mgr.argStartX = baseArgX
    mgr.originalDirPrefix = ""
  elif action == claPicker:
    # The source, and `visual` after grep_string: what follows is the source's
    # own.
    if commandText.isPastFirstArgument(cmd):
      let raw = commandText.rawArgument
      let head = raw[0 .. raw.rfind(' ')]
      if strutils.splitWhitespace(head) != @[$psGrepString]:
        mgr.state = ccsIdle
        return
      mgr.mode = cmPickerSource
      mgr.menu.entries = collectPickerSourceArgs(raw[head.len ..^ 1])
      mgr.argStartX = baseArgX + head.charLen
    else:
      mgr.mode = cmPickerSource
      mgr.menu.entries = collectPickerSources(arg)
      mgr.argStartX = baseArgX
    mgr.originalDirPrefix = ""
  elif action == claTheme:
    # `:theme` takes a single name, and refuses a `!`.
    if commandText.isPastFirstArgument(cmd) or
        parser.execute(parser.parseCommandLine(commandText)).kind != claTheme:
      mgr.state = ccsIdle
      return
    mgr.mode = cmThemeName
    mgr.menu.entries = collectThemeNames(arg)
    mgr.argStartX = baseArgX
    mgr.originalDirPrefix = ""
  elif action == claSyntax:
    if commandText.isPastFirstArgument(cmd):
      mgr.state = ccsIdle
      return
    mgr.mode = cmSyntaxSubcommand
    mgr.menu.entries = collectSyntaxSubcommands(arg)
    mgr.argStartX = baseArgX
    mgr.originalDirPrefix = ""
  elif action in FilePathActions:
    mgr.mode = cmFilePath
    mgr.menu.entries = collectFilePaths(basePath, arg, action in DirectoryActions)
    # For file paths, popup appears after directory prefix
    # Save original directory prefix for use in applyCompletion
    mgr.originalDirPrefix =
      if arg.contains("/"):
        arg[0 .. arg.rfind("/")] # Include the /
      else:
        ""
    mgr.argStartX = baseArgX + mgr.originalDirPrefix.charLen
  else:
    # Unknown command, no argument completion
    mgr.state = ccsIdle
    return

  mgr.menu.prefix = prefix
  mgr.menu.selectedIndex = -1 # No selection initially
  mgr.menu.scrollOffset = 0

  if mgr.menu.entries.len > 0:
    mgr.state = ccsActive
  else:
    mgr.state = ccsIdle

proc cancelCompletion*(mgr: CommandCompletionManager) =
  ## Cancel/close the completion popup
  mgr.state = ccsIdle
  mgr.mode = cmCommand
  mgr.menu.entries = @[]
  mgr.menu.selectedIndex = -1
  mgr.menu.scrollOffset = 0
  mgr.menu.prefix = ""
  mgr.baseCommand = ""
  mgr.originalDirPrefix = ""

proc selectNext*(mgr: CommandCompletionManager) =
  ## Select the next completion item
  ## Cycles: -1 → 0 → 1 → ... → n-1 → -1
  if mgr.menu.entries.len == 0:
    return

  if mgr.menu.selectedIndex < 0:
    # No selection → first item
    mgr.menu.selectedIndex = 0
  elif mgr.menu.selectedIndex >= mgr.menu.entries.len - 1:
    # Last item → no selection
    mgr.menu.selectedIndex = -1
  else:
    inc mgr.menu.selectedIndex

proc selectPrevious*(mgr: CommandCompletionManager) =
  ## Select the previous completion item
  ## Cycles: -1 → n-1 → n-2 → ... → 0 → -1
  if mgr.menu.entries.len == 0:
    return

  if mgr.menu.selectedIndex < 0:
    # No selection → last item
    mgr.menu.selectedIndex = mgr.menu.entries.len - 1
  elif mgr.menu.selectedIndex == 0:
    # First item → no selection
    mgr.menu.selectedIndex = -1
  else:
    dec mgr.menu.selectedIndex

proc pageSelection*(mgr: CommandCompletionManager, forward: bool) =
  ## Move the selected completion a page (`maxVisible` entries), clamped to the
  ## list, as Vim's wild menu pages its matches. Nothing happens without a
  ## selection: the history keys take the line then, as they do in Vim while
  ## no menu shows.
  if mgr.menu.entries.len == 0 or mgr.menu.selectedIndex < 0:
    return

  let visible = max(1, mgr.menu.maxVisible)
  mgr.menu.selectedIndex =
    if forward:
      min(mgr.menu.entries.high, mgr.menu.selectedIndex + visible)
    else:
      max(0, mgr.menu.selectedIndex - visible)

proc getSelectedCommand*(mgr: CommandCompletionManager): string =
  ## Get the currently selected command
  if mgr.menu.entries.len == 0 or mgr.menu.selectedIndex < 0 or
      mgr.menu.selectedIndex >= mgr.menu.entries.len:
    return ""
  return mgr.menu.entries[mgr.menu.selectedIndex].command

proc isActive*(mgr: CommandCompletionManager): bool =
  ## Check if completion popup is active
  mgr.state == ccsActive

# Popup rendering

# Styles are derived from the current theme on each call so that theme changes
# (and the theme being loaded after this module is initialized) are reflected.
proc cmdPopupNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindow)

proc cmdPopupSelectedStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)

proc cmdPopupBorderStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowBorder)

proc cmdPopupDescNormalStyle*(): Style =
  getThemeStyle(EditorColorPairIndex.popupWindowDetail)

proc cmdPopupDescSelectedStyle*(): Style =
  ## Description text on the selected row: the detail style over the
  ## current line's background, plus its modifiers.
  let row = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
  result = EditorColorPairIndex.popupWindowDetail.readableOnTint(row)
  result.modifiers = result.modifiers + row.modifiers

proc calculateMaxCommandWidth*(entries: seq[CommandCompletionEntry]): int =
  ## Calculate the maximum command width (in terminal columns) in the entries
  result = 0
  for entry in entries:
    let width = entry.command.displayWidth
    if width > result:
      result = width

proc calculateMaxDescriptionWidth*(entries: seq[CommandCompletionEntry]): int =
  ## Calculate the maximum description width (in terminal columns) in the entries
  result = 0
  for entry in entries:
    let width = entry.description.displayWidth
    if width > result:
      result = width

proc menuColumns(entries: seq[CommandCompletionEntry]): MenuColumns =
  ## The columns that show `entries` whole.
  MenuColumns(
    name: calculateMaxCommandWidth(entries),
    detail: calculateMaxDescriptionWidth(entries),
  )

proc calculateCommandPopupPosition*(
    termWidth, termHeight: int,
    entries: seq[CommandCompletionEntry],
    maxVisible: int = DefaultMaxVisible,
    argStartPos: int = 0,
    bottomAreaRows: int = 1,
    widthLimits: MenuWidthLimits = DefaultWidthLimits,
): CommandPopupPosition =
  ## Calculate popup position and size for command completion
  ## Popup appears above the whole reserved bottom area
  ## argStartPos: position where argument starts (for argument completion)
  ## bottomAreaRows: total rows reserved at the bottom — the (possibly
  ## wrapped) command-line rows plus the status line above them
  ## widthLimits: the columns of content
  let visibleItems = min(entries.len, maxVisible)
  let popupHeight = visibleItems + 2 # +2 for border

  let popupWidth = entries.menuColumns.menuContentWidth(widthLimits) + 2 # +2 for border

  let rect = placeAboveReserve(
    argStartPos,
    popupWidth,
    popupHeight,
    initScreen(termWidth, termHeight, bottomAreaRows),
  )
  CommandPopupPosition(x: rect.x, y: rect.y, width: rect.width, height: rect.height)

proc scrollToSelection*(mgr: CommandCompletionManager) =
  ## Scroll the menu so that the selected item is among the `maxVisible` shown.
  mgr.menu.scrollOffset = menuScroll(
    mgr.menu.scrollOffset, mgr.menu.selectedIndex, mgr.menu.maxVisible,
    mgr.menu.entries.len,
  )

proc fitCommandMenu*(
    mgr: CommandCompletionManager, limits: PopupLimits, screen: Screen
) =
  ## Set how many entries the menu shows, within the room above the bottom
  ## area, place it there, and scroll it to the selection. Run each frame
  ## before the draw, and before paging, which may come before the first frame.
  if mgr.menu.entries.len == 0:
    return
  const BorderSize = 2
  mgr.menu.maxVisible = menuRows(
    limits.maxHeight.orElse(cellSize(DefaultMaxVisible)),
    screen.height,
    screen.height - screen.bottomReserve - BorderSize,
  )
  mgr.menu.position = calculateCommandPopupPosition(
    screen.width,
    screen.height,
    mgr.menu.entries,
    mgr.menu.maxVisible,
    mgr.argStartX,
    screen.bottomReserve,
    menuWidthLimits(limits, DefaultWidthLimits, screen.width, BorderSize),
  )
  mgr.scrollToSelection()

proc renderCommandCompletionPopup*(
    termBuffer: var Buffer,
    menu: CommandCompletionMenu,
    pos: CommandPopupPosition,
    showBorder: bool = true,
) =
  ## Render command completion popup to terminal buffer
  if menu.entries.len == 0:
    return

  let visibleItems = min(menu.entries.len, menu.maxVisible)

  # Calculate content area (inside border)
  let contentX =
    if showBorder:
      pos.x + 1
    else:
      pos.x
  let contentY =
    if showBorder:
      pos.y + 1
    else:
      pos.y
  let contentWidth =
    if showBorder:
      pos.width - 2
    else:
      pos.width
  let contentHeight = visibleItems

  # Draw border if enabled
  if showBorder:
    drawBorder(termBuffer, pos.x, pos.y, pos.width, pos.height, cmdPopupBorderStyle())

  # Content (command + aligned description columns)
  let columns = menu.entries.menuColumns.fitTo(contentWidth)
  let contentLimit = contentX + contentWidth
  for i in 0 ..< contentHeight:
    let y = contentY + i
    if y >= 0 and y < termBuffer.area.height:
      let entryIdx = menu.scrollOffset + i
      if entryIdx < menu.entries.len:
        let entry = menu.entries[entryIdx]
        let isSelected = entryIdx == menu.selectedIndex
        let cmdStyle =
          if isSelected:
            cmdPopupSelectedStyle()
          else:
            cmdPopupNormalStyle()
        let descStyle =
          if isSelected:
            cmdPopupDescSelectedStyle()
          else:
            cmdPopupDescNormalStyle()

        # Truncate command by display width (CJK/wide-char safe, cmdDisplayWidth <= 0
        # safe). Without a description beside it, it may take the whole row.
        let
          showsDescription = columns.detail > 0 and entry.description.len > 0
          cmdDisplayWidth = if showsDescription: columns.name else: contentWidth
        var displayCmd = entry.command
        if displayCmd.displayWidth > cmdDisplayWidth:
          displayCmd = truncateToWidthWithSuffix(displayCmd, cmdDisplayWidth, "…")

        # Draw command
        var x =
          drawClippedRunes(termBuffer, contentX, y, contentLimit, displayCmd, cmdStyle)

        # Draw description if available (display-width safe, remainingWidth <= 0 safe)
        if showsDescription:
          # Pad command to the column's width for alignment
          let descX = contentX + columns.name + MenuColumnGap
          x = fillCells(termBuffer, x, y, min(descX, contentLimit), cmdStyle)
          let remainingWidth = contentLimit - x
          var displayDesc = entry.description
          if displayDesc.displayWidth > remainingWidth:
            displayDesc = truncateToWidthWithSuffix(displayDesc, remainingWidth, "…")
          x = drawClippedRunes(termBuffer, x, y, contentLimit, displayDesc, descStyle)

        # Fill remaining space with background
        x = fillCells(termBuffer, x, y, contentLimit, cmdStyle)
