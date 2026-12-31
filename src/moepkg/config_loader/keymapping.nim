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

## TOML loader and serializer for the [KeyMapping.*] section group. Each
## per-mode sub-table maps a key sequence (LHS) to an RHS that is either a bare
## TOML string (command name / key sequence, like `jj = "Escape"`) or an inline
## table escape hatch (`x = { keys = "dd", noremap = false }`) carrying noremap,
## args, and how the RHS was written. This is moe's single keymap surface;
## command-name validity is checked once at apply time against the real registry
## (see editor_init.applyKeyMappings), not here.

import std/[options, tables, strutils]

import pkg/parsetoml

import ../[config, config_dir, config_sources, key_bindings, modes]

import base, save_base

# Top-level TOML section name handled by this module.
const KeyMappingSectionName* = "KeyMapping"

# Allowed [KeyMapping.<key>] section names. "All"/"VisualAll" are meta sections;
# the rest are generated from EditorMode and the listings without a mode, so a
# new one is accepted automatically and a rename/removal is a compile error
# instead of a silent load-time drift.
const ValidKeyMappingSections = block:
  var s = @["All", "VisualAll"]
  for m in EditorMode:
    s.add($m)
  for view in NormalModeViews:
    s.add view.viewName
  s

proc viewOfSection(name: string): ModeStateKind =
  ## The listing in `NormalModeViews` whose section is `name`, or `mskNone`.
  for view in NormalModeViews:
    if view.viewName == name:
      return view
  mskNone

proc loadKeyMappingModeConfig*(
    table: TomlTableRef,
    target: var OrderedTable[string, KeyMappingEntry],
    vr: var ValidationResult,
    section: string,
) =
  ## Load one [KeyMapping.<mode>] sub-table. A string value is the terse form;
  ## an inline table is the structured escape hatch. Only structural validation
  ## happens here (key parse, types, mutual exclusion); command existence is
  ## validated at apply time against the real registry, as is which of two names
  ## of one key is used.
  for key, value in table:
    # LHS (key) validation.
    # Which keys `<leader>` names does not matter to whether it is valid.
    let lhsKeys = parseLhs(key, parseLeader(DefaultLeader))
    if lhsKeys.len == 0:
      vr.addError(
        fullKey(section, key),
        key,
        "valid key (e.g. \"C-s\", \"jj\", \"g d\", \"<leader>w\")",
      )
      continue
    let shifted = ctrlShiftedChar(key)
    if shifted.len > 0:
      let name = parseKeyCombo(shifted).get.keyComboToString.strip(chars = {'<', '>'})
      vr.addDeprecated(fullKey(section, key), shifted & " is the same key as " & name)

    case value.kind
    of TomlValueKind.String:
      let rhs = value.getStr()
      if rhs.len == 0:
        vr.addError(
          fullKey(section, key), rhs, "non-empty command name or key sequence"
        )
        continue
      target[key] = KeyMappingEntry(rhs: rhs, noremap: true)
    of TomlValueKind.Table:
      let t = value.getTable()
      let hasCommand = t.hasKey("command")
      let hasKeys = t.hasKey("keys")
      if hasCommand and hasKeys:
        vr.addError(
          fullKey(section, key), "command + keys", "exactly one of 'command' or 'keys'"
        )
        continue
      if not (hasCommand or hasKeys):
        vr.addError(
          fullKey(section, key), $value.kind, "inline table with 'command' or 'keys'"
        )
        continue

      var entry = KeyMappingEntry(noremap: true)

      # RHS: either a forced key sequence ('keys') or a command target ('command').
      if hasKeys:
        if t["keys"].kind != TomlValueKind.String:
          vr.addError(fullKey(section, key) & ".keys", $t["keys"].kind, "string")
          continue
        let keys = t["keys"].getStr()
        let err = parseRhsKeys(keys, parseLeader(DefaultLeader)).error
        if err.len > 0:
          vr.addRefused(fullKey(section, key) & ".keys", keys, err)
          continue
        entry.rhs = keys
        entry.rhsForm = rfKeys
      else:
        if t["command"].kind != TomlValueKind.String:
          vr.addError(fullKey(section, key) & ".command", $t["command"].kind, "string")
          continue
        let cmd = t["command"].getStr()
        if cmd.len == 0:
          vr.addError(fullKey(section, key) & ".command", cmd, "non-empty command name")
          continue
        entry.rhs = cmd
        entry.rhsForm = rfCommand

      # args (only valid alongside 'command').
      if t.hasKey("args"):
        if hasKeys:
          vr.addError(
            fullKey(section, key), "keys + args", "'args' only with 'command'"
          )
          continue
        if t["args"].kind != TomlValueKind.Array:
          vr.addError(
            fullKey(section, key) & ".args", $t["args"].kind, "array of strings"
          )
          continue
        var args: seq[string] = @[]
        var ok = true
        for i, item in t["args"].getElems():
          if item.kind != TomlValueKind.String:
            vr.addError(
              fullKey(section, key) & ".args[" & $i & "]", $item.kind, "string"
            )
            ok = false
          else:
            args.add item.getStr()
        if not ok:
          continue
        entry.args = args

      # noremap (default true).
      if t.hasKey("noremap"):
        if t["noremap"].kind != TomlValueKind.Bool:
          vr.addError(
            fullKey(section, key) & ".noremap",
            $t["noremap"].kind,
            "boolean (true/false)",
          )
          continue
        entry.noremap = t["noremap"].getBool()

      target[key] = entry
    else:
      vr.addError(fullKey(section, key), $value.kind, "string or inline table")
      continue

proc loadKeyMappingConfig*(
    table: TomlTableRef,
    config: var KeyMappingConfig,
    vr: var ValidationResult,
    section = KeyMappingSectionName,
) =
  ## `section` is the error-label prefix: "KeyMapping" for moerc.toml's
  ## [KeyMapping.*] sections, or "" for a dedicated keymap file whose mode
  ## tables sit at the top level (so labels read "Normal.jj", not the
  ## non-existent "KeyMapping.Normal.jj").
  checkUnknownKeys(table, ValidKeyMappingSections, section, vr)

  for key in ValidKeyMappingSections:
    if not table.hasKey(key):
      continue
    if table[key].kind != TomlValueKind.Table:
      vr.addError(fullKey(section, key), $table[key].kind, "table")
      continue
    let
      sub = table[key].getTable()
      secName = fullKey(section, key)
    case key
    of "All":
      loadKeyMappingModeConfig(sub, config.all, vr, secName)
    of "VisualAll":
      loadKeyMappingModeConfig(sub, config.visualAll, vr, secName)
    else:
      let view = viewOfSection(key)
      if view != mskNone:
        loadKeyMappingModeConfig(sub, config.perView[view], vr, secName)
      else:
        # All remaining section names match EditorMode members exactly.
        let mode = parseEnum[EditorMode](key)
        loadKeyMappingModeConfig(sub, config.perMode[mode], vr, secName)

proc getKeyMappingFilePath*(): string =
  ## Standard search locations for the optional dedicated keymap file. Returns
  ## "" when none exists.
  ## 1. $XDG_CONFIG_HOME/moe/keybindings.toml
  ## 2. ~/.config/moe/keybindings.toml
  ## The current directory is never searched: an untrusted checkout could
  ## otherwise bind keys to arbitrary commands.
  findConfigFile(KeyMappingFileName)

proc loadKeyMappingFile*(
    config: var KeyMappingConfig, vr: var ValidationResult, reader: var SourceReader
) =
  ## Load the optional dedicated keymap file into `config`. The file uses the
  ## same per-mode entry format as moerc.toml's [KeyMapping] section, but with
  ## the mode tables at the top level (`[Normal]`, `[Insert]`, `[All]`, …) since
  ## the whole file is keymaps. `config` is kept apart from moerc.toml's, so that
  ## a save does not write these entries there; they win when applied.
  ## A file that cannot be read or parsed loads from the content in use.
  let found = reader.searchSource(KeyMappingFileName, cfrKeyMapping)
  if found.state == fsMissing:
    return
  var toml: TomlValueRef = nil
  var failure = ""
  if found.content.isNone:
    failure = "Failed to read " & found.path
  else:
    try:
      toml = parseTomlText(found.content.get, found.path)
      reader.next.keyMapping = InUseFile(path: found.path, content: found.content)
    except CatchableError:
      failure = getCurrentExceptionMsg()
  if toml.isNil:
    vr.addLoadFailure("keybindings", "", failure)
    let kept = reader.prior.keyMapping
    if kept.content.isNone:
      reader.next.keyMapping = InUseFile(path: found.path)
      return
    # Being edited: the mappings in use stay. Their issues were reported when
    # they loaded.
    reader.next.keyMapping = kept
    var quiet = newValidationResult()
    loadKeyMappingConfig(
      parseTomlText(kept.content.get, kept.path).getTable(), config, quiet, section = ""
    )
    return
  # Top-level mode sections (no "KeyMapping" prefix) → empty error-label prefix.
  loadKeyMappingConfig(toml.getTable(), config, vr, section = "")

proc isTerseEntry(e: KeyMappingEntry): bool =
  ## A fully-default entry serializes back to the terse `lhs = "rhs"` string.
  e.args.len == 0 and e.rhsForm == rfAuto and e.noremap

proc entryToToml(e: KeyMappingEntry): string =
  if e.isTerseEntry:
    return toTomlString(e.rhs)
  var parts: seq[string]
  if e.rhsForm == rfKeys:
    parts.add "keys = " & toTomlString(e.rhs)
  else:
    parts.add "command = " & toTomlString(e.rhs)
  if e.args.len > 0:
    var arr = "["
    for i, a in e.args:
      if i > 0:
        arr.add ", "
      arr.add toTomlString(a)
    arr.add "]"
    parts.add "args = " & arr
  if not e.noremap:
    parts.add "noremap = false"
  "{ " & parts.join(", ") & " }"

proc emitKeyMappingSection(
    lines: var seq[string], name: string, t: OrderedTable[string, KeyMappingEntry]
) =
  ## Emit a section only when it holds at least one mapping (mirrors prior
  ## behavior). Terse entries stay terse; structured ones become inline tables.
  if t.len == 0:
    return
  lines.add "[" & KeyMappingSectionName & "." & name & "]"
  for lhs, e in t:
    lines.add toTomlString(lhs) & " = " & entryToToml(e)
  lines.add ""

proc appendKeyMappingToml*(lines: var seq[string], cfg: KeyMappingConfig) =
  emitKeyMappingSection(lines, "All", cfg.all)
  emitKeyMappingSection(lines, "VisualAll", cfg.visualAll)
  for mode in EditorMode:
    emitKeyMappingSection(lines, $mode, cfg.perMode[mode])
  for view in NormalModeViews:
    emitKeyMappingSection(lines, view.viewName, cfg.perView[view])

proc loadKeyMappingFile*(config: var KeyMappingConfig, vr: var ValidationResult) =
  var reader = initSourceReader()
  loadKeyMappingFile(config, vr, reader)
