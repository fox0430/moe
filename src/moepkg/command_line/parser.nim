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

## Command-line parser construction, alias management, and parseCommandLine
## (string -> ParsedCommand).

import std/[options, strutils, tables]

import pkg/results

import ../command_line_commands
import types, substitute_parser

proc newCommandLineParser*(): CommandLineParser =
  ## Create a new command line parser.
  ## Aliases are defined in command_config.nim and loaded via CommandConfig.applyToParser()
  result = CommandLineParser(
    aliases: initTable[string, CommandLineAction](),
    aliasDescriptions: initTable[string, string](),
    shellCommands: initTable[string, ShellCommandEntry](),
    validators:
      initTable[CommandLineAction, proc(args: seq[string]): Result[void, string]](),
  )

proc addAlias*(parser: CommandLineParser, alias: string, action: CommandLineAction) =
  ## Add a command alias to the parser
  parser.aliases[alias.commandLookupName] = action

proc removeAlias*(parser: CommandLineParser, alias: string) =
  ## Remove a command alias from the parser
  parser.aliases.del(alias.commandLookupName)

proc clearAliases*(parser: CommandLineParser) =
  ## Clear all command aliases
  parser.aliases.clear

proc abbreviatedAction(
    parser: CommandLineParser, name: string
): Option[CommandLineAction] =
  if name in CommandAbbreviations:
    let target = CommandAbbreviations[name]
    if parser.aliases.getOrDefault(target.name, claUnknown) == target.action:
      return some(target.action)

proc abbreviatedName*(parser: CommandLineParser, name: string): Option[string] =
  ## The command `:name` runs as an abbreviation of it (`nohlsearch` for
  ## `noh`), none when `name` is an alias or a shell command of its own.
  if name notin parser.aliases and name notin parser.shellCommands and
      parser.abbreviatedAction(name).isSome:
    return some(CommandAbbreviations[name].name)

const BufferArgActions = {claBuffer, claBufferDelete}

proc isKnownName(parser: CommandLineParser, name: string): bool =
  name in parser.aliases or name in parser.shellCommands or
    parser.abbreviatedAction(name).isSome

proc parseName(parser: CommandLineParser, line: string, result: var ParsedCommand) =
  ## Look up the command `line` names, its range taken off, and split up what
  ## follows the name. `result` keeps its range, and gets no action for a name
  ## that is no command.
  if line.len == 0:
    # A bare address moves the cursor there: `:5`, `:$`, `:.+3`.
    if result.range.kind == erkAddresses:
      result.action = claGoto
    return

  if line.startsWith("!"):
    # A range before `!` filters those lines; a bare `!` drops to the shell.
    result.action = if result.range.kind == erkCurrent: claShellCommand else: claFilter
    result.args = @[line[1 ..^ 1].strip()]
    return

  var parts = line.splitWhitespace()
  if parts.len == 0:
    return

  # Vim treats ":cmd!arg" as ":cmd! arg" (e.g. ":w!file").
  block splitEmbeddedBang:
    let first = parts[0]
    let bangPos = first.find('!')
    if bangPos <= 0 or bangPos >= first.high:
      break splitEmbeddedBang
    let name = first[0 ..< bangPos]
    if name != "d" and not parser.isKnownName(name.commandLookupName):
      break splitEmbeddedBang
    let rest = first[bangPos + 1 ..^ 1]
    parts[0] = first[0 .. bangPos]
    parts.insert(rest, 1)

  # Vim ends a name at its letters, so ":bd2" is ":bd 2", ":d2" is ":d 2",
  # ":b#" is ":b #", ":tabm+1" is ":tabm +1", ":s/a/b/" is ":s /a/b/" and
  # ":registers\"a" is ":registers \"a".
  block splitAtNameEnd:
    let first = parts[0]
    if parser.isKnownName(first.commandLookupName):
      break splitAtNameEnd
    var nameEnd = 0
    while nameEnd < first.len and first[nameEnd].isAlphaAscii:
      inc nameEnd
    if nameEnd == 0 or nameEnd == first.len:
      break splitAtNameEnd
    let
      letters = first[0 ..< nameEnd]
      rest = first[nameEnd .. ^1]
      action =
        if rest[0] == '/':
          # Whatever an alias makes of the letters elsewhere, and in lowercase
          # only, as Vim; `:registers/` lists the search register.
          if "substitute".startsWith(letters):
            claSubstitute
          elif parser.aliases.getOrDefault(letters.commandLookupName, claUnknown) ==
              claRegisters:
            claRegisters
          else:
            claUnknown
        elif letters == "d" and "d" notin parser.aliases:
          claDeleteLines
        else:
          let name = letters.commandLookupName
          if name in parser.aliases:
            parser.aliases[name]
          elif name in parser.shellCommands:
            claUnknown
          else:
            parser.abbreviatedAction(name).get(claUnknown)
    if (action == claSubstitute and rest[0] == '/') or
        (action == claDeleteLines and rest.allCharsInSet(Digits)) or
        (action == claRegisters and rest[0] != '!') or
        (action in BufferArgActions and (rest == "#" or rest.allCharsInSet(Digits))) or
        (action == claClose and rest.allCharsInSet(Digits)) or
        (action in TabPageArgActions and rest[0] in Digits + {'+', '-', '$', '#'}):
      parts[0] = letters
      parts.insert(rest, 1)
      if action == claSubstitute or
          parser.abbreviatedName(letters.commandLookupName).isNone:
        # The lookup below keeps an abbreviation as one (`abbreviatedAction`).
        result.action = action

  block:
    # After the name, or after the `!` a name runs into, as `parts` has it.
    var i = 0
    while i < line.len and line[i] in Whitespace:
      inc i
    i += parts[0].len
    while i < line.len and line[i] in Whitespace:
      inc i
    result.argText = line[i ..^ 1]

  let cmd = parts[0]

  # Check for bang commands (force)
  if cmd.endsWith("!"):
    result.flags.add("force")

  # Look up command in aliases (`commandLookupName`)
  let baseCmd =
    if cmd.endsWith("!"):
      cmd[0 ..^ 2].commandLookupName
    else:
      cmd.commandLookupName
  if result.action != claUnknown:
    # The name ran into its arguments, which told what it is.
    result.args = parts[1 ..^ 1]
  elif baseCmd in parser.aliases:
    result.action = parser.aliases[baseCmd]
    # Collect remaining parts as arguments
    if parts.len > 1:
      result.args = parts[1 ..^ 1]
  elif cmd in ["d", "d!"]:
    # Ahead of a shell command, as when a count or a range follows `d`.
    result.action = claDeleteLines
    result.args = parts[1 ..^ 1]
  elif baseCmd in parser.shellCommands:
    # Custom command: resolve as shell command
    result.action = claShellCommand
    var shellCmd = parser.shellCommands[baseCmd].command
    if parts.len > 1:
      shellCmd &= " " & parts[1 ..^ 1].join(" ")
    result.args = @[shellCmd]
  else:
    result.action = claUnknown
    result.abbreviatedAction = parser.abbreviatedAction(baseCmd)
    # Collect remaining parts as arguments
    if parts.len > 1:
      result.args = parts[1 ..^ 1]

proc parseCommandLine*(parser: CommandLineParser, input: string): ParsedCommand =
  ## Parse a command line input string into a structured command
  result.action = claUnknown
  result.rawText = input

  # The range comes off once, before anything looks at a name.
  let prefix = parseExRangePrefix(input).valueOr:
    result.refusal = error
    return
  result.range = prefix.range
  parser.parseName(input[prefix.rest ..^ 1], result)

  let action = result.abbreviatedAction.get(result.action)
  if result.range.kind == erkCurrent or action == claUnknown or
      RangeUses[action] == ruTaken:
    return
  result.action = claUnknown
  result.abbreviatedAction = none(CommandLineAction)
  result.refusal =
    if RangeUses[action] == ruForbidden:
      "E481: No range allowed: " & input
    else:
      "A range is not supported here: " & input

proc parseSubstitute*(
    parser: CommandLineParser, commandText: string
): SubstituteParseResult =
  ## The :s `commandText` is, maybe still being typed; not valid when it is
  ## another command.
  let cmd = parser.parseCommandLine(commandText)
  if cmd.abbreviatedAction.get(cmd.action) == claSubstitute and "force" notin cmd.flags:
    result = parseSubstituteArgs(cmd.argText)
    result.range = cmd.range
