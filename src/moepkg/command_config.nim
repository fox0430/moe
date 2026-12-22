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

## Command configuration system
##
## This module handles configuration of command line commands, allowing users
## to customize command aliases and behavior through configuration files.
##
## Also re-exports `keyMappableCommandModeAliases` — the curated set of
## Command mode command aliases (`:bd`, `:q`, `:w`, ...) that may appear as
## RHS targets in a keymap config. `key_bindings.setupDefaultBindings`
## registers each entry as a Command with commandId
## `exec.cmdline.<cmdlineName>` so the keymap loader can resolve it; at
## dispatch time the bridge in `command_handlers/*_handler.nim` rewrites the
## commandId back into `:<cmdlineName>` so the full command-line parser (and
## its modified-buffer safety checks) runs.

import std/[tables, sequtils, options]

import command_line, command_line_commands
import types/command_config_types
export command_config_types

# Mapping from canonical command names to CommandLineAction. Used for
# resolving user-defined aliases in `[CommandAliases]` config. Derived from
# the canonical `CommandLineCommandTable` filtered for entries flagged
# `isCanonicalLong` (the long form intended for TOML user config).
const CommandNameTable*: Table[string, CommandLineAction] = block:
  var t: Table[string, CommandLineAction]
  for spec in CommandLineCommandTable:
    if spec.isCanonicalLong and spec.action.isSome:
      t[spec.name] = spec.action.get
  t

# Command mode command aliases registrable as keymap RHS targets. Each is
# dispatched at runtime through `hrExecCommand` / `nmrExecCommand`, so the
# full command-line parser runs (inheriting modified-buffer safety checks
# like `:bd` / `:q`). Curated to commands worth a key of their own, run with
# the arguments the mapping gives, if any (`w out.txt`, `picker buffers`);
# `:vs`, `:e`, `:ls`, `:set` etc. are left out.
#
# Derived from the canonical `CommandLineCommandTable`: any spec carrying a
# non-empty `keymapBaseDescription` becomes an entry here, with the full
# description built as `<base> (:<cmdlineName>)`. The set of registered Command-
# mode handlers is computed from this list in `setupDefaultBindings`, and
# names that collide with a pre-existing Command (e.g. "save") are skipped
# there so the original handler keeps its real `commandId`.
#
# An `isTomlOnly` spec has no runnable `:<name>`, so it dispatches the short
# form of the same action instead (`save` -> `:w`). An action can have
# several runnable names (`:bn`, `:bnext`), so the counterpart is picked by
# preferring the ones declaring the same `keymapBaseDescription` and then
# taking the shortest (first wins on a tie).
const keyMappableCommandModeAliases*: seq[KeyMappableCommandAlias] = block:
  var s: seq[KeyMappableCommandAlias]
  for spec in CommandLineCommandTable:
    if spec.keymapBaseDescription.len == 0:
      continue
    var cmdlineName = spec.name
    if spec.isTomlOnly:
      var
        runnable: seq[string]
        sameDescription: seq[string]
      for other in CommandLineCommandTable:
        if other.action.isSome and not other.isTomlOnly and other.action == spec.action:
          runnable.add other.name
          if other.keymapBaseDescription == spec.keymapBaseDescription:
            sameDescription.add other.name
      let candidates = if sameDescription.len > 0: sameDescription else: runnable
      doAssert candidates.len > 0,
        "keymap alias " & spec.name & " has no runnable command-line name"
      cmdlineName = candidates[0]
      for name in candidates:
        if name.len < cmdlineName.len:
          cmdlineName = name
    s.add(
      (spec.name, cmdlineName, spec.keymapBaseDescription & " (:" & cmdlineName & ")")
    )
  s

proc fullCommandName*(name: string): string =
  ## `name` as it is looked up, with an abbreviation (`noh`) spelled out (`nohlsearch`).
  result = name.commandLookupName
  if result in CommandAbbreviations:
    result = CommandAbbreviations[result].name

proc resolveCommandName*(name: string): Option[CommandLineAction] =
  ## Resolve a command name string, or a short form the `:` line accepts
  ## (`noh`, `tabn`), to a CommandLineAction. Returns none if the name is not
  ## recognized.
  let full = fullCommandName(name)
  if full in CommandNameTable:
    return some(CommandNameTable[full])
  return builtinAction(full)

proc canonicalCommandName*(action: CommandLineAction): Option[string] =
  ## Reverse lookup of `CommandNameTable`: return the canonical long-form
  ## command name for `action` (the name used in TOML `[CommandAliases]`
  ## config), or none if the action has no canonical name.
  for name, a in CommandNameTable.pairs:
    if a == action:
      return some(name)
  return none(string)

proc isDefaultCommandAlias*(alias: string): bool =
  ## True if `alias` names a built-in default command alias, i.e. the set
  ## registered by `loadDefaultConfig`.
  let key = alias.commandLookupName
  for spec in CommandLineCommandTable:
    if spec.action.isSome and not spec.isTomlOnly and spec.name == key:
      return true
  return false

proc newCommandConfig*(): CommandConfig =
  ## Create a new command configuration with defaults
  CommandConfig(
    aliases: initTable[string, CommandLineAction](),
    aliasDescriptions: initTable[string, string](),
    shellCommands: initTable[string, ShellCommandEntry](),
  )

proc addAlias*(
    config: CommandConfig, alias: string, action: CommandLineAction, description = ""
) =
  ## Add a command alias with optional description
  let key = alias.commandLookupName
  config.aliases[key] = action
  if description.len > 0:
    config.aliasDescriptions[key] = description
  else:
    config.aliasDescriptions.del(key)

proc removeAlias*(config: CommandConfig, alias: string) =
  ## Remove a command alias and its description
  let key = alias.commandLookupName
  config.aliases.del(key)
  config.aliasDescriptions.del(key)

proc addShellCommand*(
    config: CommandConfig, name: string, command: string, description = ""
) =
  ## Add a shell command definition with optional description
  config.shellCommands[name.commandLookupName] =
    ShellCommandEntry(command: command, description: description)

proc disableCommand*(config: CommandConfig, action: CommandLineAction) =
  ## Disable a built-in command
  if action notin config.disabledCommands:
    config.disabledCommands.add(action)

proc enableCommand*(config: CommandConfig, action: CommandLineAction) =
  ## Re-enable a previously disabled command
  config.disabledCommands.keepItIf(it != action)

proc isCommandEnabled*(config: CommandConfig, action: CommandLineAction): bool =
  ## Check if a command is enabled
  action notin config.disabledCommands

proc loadDefaultConfig*(config: CommandConfig) =
  ## Load default command configuration. Registers every action-bearing
  ## alias in `CommandLineCommandTable` except `isTomlOnly` ones, which are
  ## exposed via `CommandNameTable` instead.
  for spec in CommandLineCommandTable:
    if spec.action.isSome and not spec.isTomlOnly:
      config.addAlias(spec.name, spec.action.get)

proc applyToParser*(config: CommandConfig, parser: CommandLineParser) =
  ## Apply configuration to a command line parser
  # Clear existing aliases
  parser.aliases.clear()
  parser.aliasDescriptions.clear()

  # Apply configured aliases (only for enabled commands)
  for alias, action in config.aliases.pairs:
    if config.isCommandEnabled(action):
      parser.aliases[alias] = action
      if alias in config.aliasDescriptions:
        parser.aliasDescriptions[alias] = config.aliasDescriptions[alias]

  # Apply shell commands
  parser.shellCommands.clear()
  for name, entry in config.shellCommands.pairs:
    parser.shellCommands[name] = entry

proc newBuiltinCommandLineParser*(): CommandLineParser =
  ## A parser that knows the built-in command names alone: no user alias,
  ## disabled command or shell command, and no last search.
  result = newCommandLineParser()
  let config = newCommandConfig()
  config.loadDefaultConfig()
  config.applyToParser(result)
