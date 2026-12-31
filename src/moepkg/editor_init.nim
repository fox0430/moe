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

## Editor initialization helpers
##
## Builds the command/keybinding subsystem (CommandRegistry, KeyBindingRegistry,
## CommandConfig, CommandLineParser) from an `EditorConfig`. Extracted from
## `newEditor` (editor.nim) to keep the constructor focused.

import std/[options, sets, tables]

import config, config_loader, command_registry, command_config, command_line, modes

import key_bindings except Command
from key_bindings/commands import sameTarget
import keybind_config

proc applySection(
    registry: KeyBindingRegistry,
    vr: var ValidationResult,
    modes: set[EditorMode],
    label: string,
    own, keyFile: OrderedTable[string, KeyMappingEntry],
    parser: CommandLineParser,
    view = mskNone,
) =
  ## Apply one [KeyMapping.<label>] section to `modes`, or to the listing `view`
  ## in Normal mode: moerc.toml's `own`
  ## entries and then keybindings.toml's, which win over them. Of the names of
  ## one key, the last that applies is used, but a likely command typo does not
  ## take a key another entry of the same file maps, even in a mode that refuses
  ## that entry. One used in no mode is reported when it is such a typo, or when
  ## the same file maps the key to something else. One refused in a mode is
  ## reported there, unless keybindings.toml replaces it anyway.
  var
    mappings: seq[
      tuple[
        lhs: string,
        e: KeyMappingEntry,
        keys: seq[KeyCombo],
        inKeyFile, isTypo: bool,
        keysNote: string,
      ]
    ]
      # `keysNote` is of a right-hand side that names a command but is keys.
      # The rest refers to an entry by its index here.
    inUse: HashSet[int]
    replacedBy: Table[int, int]
    named: seq[tuple[mode: EditorMode, entry: int]]
    applied: Table[(EditorMode, int), RuntimeKeyMapping]
    used: Table[(EditorMode, seq[KeyCombo]), int]
      # The entry in use for each key of a mode.
    valid: Table[seq[KeyCombo], int]
      # The last entry of each key that applies in some mode and is no typo.
    refused: seq[tuple[mode: EditorMode, entry: int, err: string]]
  for (entries, inKeyFile) in [(own, false), (keyFile, true)]:
    for lhs, e in entries:
      let
        keysNote =
          if e.rhsForm == rfAuto and e.args.len == 0:
            registry.configReadAsKeysNote(e.rhs)
          else:
            ""
        isTypo =
          keysNote.len == 0 and e.rhsForm == rfAuto and e.args.len == 0 and
          registry.looksLikeUnknownCommand(e.rhs)
      mappings.add (lhs, e, parseLhs(lhs, registry.leader), inKeyFile, isTypo, keysNote)

  # The typos last, when the keys the other entries take in any mode are known.
  for typoPass in [false, true]:
    for mode in modes:
      for i, m in mappings:
        if m.isTypo != typoPass:
          continue
        if typoPass and m.keys in valid and
            (mappings[valid[m.keys]].inKeyFile or not m.inKeyFile):
          named.add (mode, i)
          continue
        let err = registry.addRuntimeMappingExpanded(
          mode, m.lhs, m.e.rhs, m.e.noremap, m.e.args, m.e.rhsForm, view = view
        )
        if err.len > 0:
          refused.add (mode, i, err)
          continue
        named.add (mode, i)
        applied[(mode, i)] =
          if view != mskNone:
            registry.viewMappings[view][^1]
          else:
            registry.runtimeMappings[mode][^1]
        used[(mode, m.keys)] = i
        if not typoPass:
          valid[m.keys] = max(i, valid.getOrDefault(m.keys, i))

  # An entry every mode refuses alike is reported once, for the section.
  var
    refusals: CountTable[(int, string)]
    told: HashSet[int]
  for (_, i, err) in refused:
    refusals.inc (i, err)
  for (mode, i, err) in refused:
    let
      m = mappings[i]
      everywhere = refusals[(i, err)] == modes.len
      by = used.getOrDefault((mode, m.keys), -1)
    if not m.inKeyFile and by >= 0 and mappings[by].inKeyFile:
      continue
    if everywhere and told.containsOrIncl(i):
      continue
    # Labelled by the section name common to moerc.toml and keybindings.toml.
    let section =
      if not everywhere:
        label & "." & $mode
      else:
        label
    vr.addRefused(section & "." & m.lhs, m.e.rhs, err)

  for (mode, i) in named:
    let m = mappings[i]
    # None where a typo was passed over and the valid entry is refused.
    let by = used.getOrDefault((mode, m.keys), -1)
    if by < 0:
      continue
    if by == i:
      inUse.incl i
    elif m.isTypo or (
      m.inKeyFile == mappings[by].inKeyFile and
      not applied[(mode, i)].sameTarget(applied[(mode, by)], mode, parser)
    ):
      replacedBy[i] = by

  # Once for the section, when what is used in every mode is known.
  for i, m in mappings:
    let name = label & "." & m.lhs
    if i in inUse:
      if m.isTypo:
        # Applied as a key sequence, but the RHS looks like a typo'd command.
        vr.addError(
          name, m.e.rhs,
          "a registered command name (treated as a key sequence; possible command typo)",
        )
      elif m.keysNote.len > 0:
        vr.addError(name, m.e.rhs, m.keysNote)
    elif i in replacedBy:
      let
        by = mappings[replacedBy[i]].lhs
        usedInstead =
          if by == m.lhs:
            "the entry of keybindings.toml is used"
          else:
            by & " is the same key and is used"
      if m.isTypo:
        vr.addError(
          name,
          m.e.rhs,
          "a registered command name (possible command typo; " & usedInstead & ")",
        )
      else:
        vr.addError(name, m.e.rhs, "one entry for a key: " & usedInstead)

proc applyKeyMappings*(
    registry: KeyBindingRegistry,
    km: KeyMappingConfig,
    vr: var ValidationResult,
    keyFile = KeyMappingConfig(),
    parser = newBuiltinCommandLineParser(),
) =
  ## Apply user-defined key mappings from the moerc.toml [KeyMapping] section
  ## and from keybindings.toml (`keyFile`).
  ## This is the single point where a mapping RHS is resolved against the real
  ## command registry; failures are recorded in `vr` and skipped, so one bad
  ## entry never aborts startup. `parser`, with the configured aliases, tells
  ## what the `:` commands run.
  ##
  ## A listing shown in Normal mode has a table of its own, ahead of Normal's.
  ## Precedence (later wins): "All" (every mode but Command) < "VisualAll"
  ## (the three visual modes) < per-mode mappings. The application order below
  ## preserves that override behaviour.
  registry.applySection(
    vr,
    {EditorMode.low .. EditorMode.high} - {EditorMode.Command},
    "All",
    km.all,
    keyFile.all,
    parser,
  )
  registry.applySection(
    vr,
    {EditorMode.Visual, EditorMode.VisualBlock, EditorMode.VisualLine},
    "VisualAll",
    km.visualAll,
    keyFile.visualAll,
    parser,
  )
  for mode in EditorMode:
    registry.applySection(
      vr, {mode}, $mode, km.perMode[mode], keyFile.perMode[mode], parser
    )
  for view in NormalModeViews:
    registry.applySection(
      vr,
      {EditorMode.Normal},
      view.viewName,
      km.perView[view],
      keyFile.perView[view],
      parser,
      view,
    )

proc reapplyKeyMappings*(
    registry: KeyBindingRegistry,
    km: KeyMappingConfig,
    vr: var ValidationResult,
    keyFile = KeyMappingConfig(),
    parser = newBuiltinCommandLineParser(),
) =
  ## Reset the user mapping layer to the configured state for a live config
  ## reload: clear all runtime mappings (including session `:nmap` ones, since
  ## the declarative TOML config is authoritative) and re-apply [KeyMapping].
  for mode in EditorMode:
    registry.clearRuntimeMappings(mode)
  registry.clearViewMappings()
  registry.applyKeyMappings(km, vr, keyFile, parser)

proc applyCommandConfig*(
    cmdConfig: CommandConfig, editorConfig: EditorConfig, parser: CommandLineParser
) =
  ## (Re)build the runtime command configuration from `editorConfig` — default
  ## aliases minus [DisabledCommandAliases], then user [CommandAliases] on top
  ## (so a user alias may reuse a disabled default's name), plus
  ## [ShellCommands] — and apply it to `parser`. Mutates `cmdConfig` in place
  ## (it is shared with the command-mode handler) and resets session-level
  ## alias changes: the declarative TOML config is authoritative.
  cmdConfig.aliases.clear()
  cmdConfig.aliasDescriptions.clear()
  cmdConfig.shellCommands.clear()

  cmdConfig.loadDefaultConfig

  for alias in editorConfig.disabledCommandAliases:
    cmdConfig.removeAlias(alias)

  for alias, entry in editorConfig.commandAliases.pairs:
    let action = resolveCommandName(entry.command)
    if action.isSome:
      cmdConfig.addAlias(alias, action.get, entry.description)

  for name, entry in editorConfig.shellCommands.pairs:
    cmdConfig.addShellCommand(name, entry.command, entry.description)

  cmdConfig.applyToParser(parser)

proc newEditorRegistries*(
    editorConfig: EditorConfig, vr: var ValidationResult
): tuple[
  cmdRegistry: CommandRegistry,
  keyRegistry: KeyBindingRegistry,
  cmdConfig: CommandConfig,
  cmdLineParser: CommandLineParser,
] =
  ## Create and fully initialize the command/keybinding registries from config:
  ## built-in commands, default key bindings, user [KeyMapping] overrides,
  ## command aliases, and shell commands. Validation errors discovered while
  ## applying [KeyMapping] entries are accumulated into `vr`.
  let
    cmdRegistry = newCommandRegistry()
    keyRegistry = newKeyBindingRegistry()
    cmdConfig = newCommandConfig()
    cmdLineParser = newCommandLineParser()

  # Register built-in commands and default bindings.
  cmdRegistry.registerBuiltinCommands
  keyRegistry.setupDefaultBindings

  # Load command configuration (default aliases minus disabled, user
  # [CommandAliases], [ShellCommands]) and apply it to the parser.
  cmdConfig.applyCommandConfig(editorConfig, cmdLineParser)

  # Apply the [KeyMapping] overrides on top of the default bindings, after the
  # aliases, which tell what a mapping to a `:` command runs.
  keyRegistry.setLeader(editorConfig.standard.leader)
  keyRegistry.applyKeyMappings(
    editorConfig.keyMapping, vr, editorConfig.keyFileMapping, cmdLineParser
  )

  result = (cmdRegistry, keyRegistry, cmdConfig, cmdLineParser)
