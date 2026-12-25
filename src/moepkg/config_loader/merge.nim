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

## Settings changed in moe, put on top of what a config file holds by now. The
## file's own settings are never validated here: one that is wrong or unknown
## stays as written, for the next load to report.

import std/[json, math, sequtils, strutils, tables]

import pkg/parsetoml

import ../command_line_commands
import keymapping, lsp, save_base, theme, user_commands

proc isUnit(path: openArray[string]): bool =
  ## Whether the table at `path` counts as one value: its keys only make sense
  ## together.
  case path.len
  of 1:
    path[0] == ThemeSectionName
  of 2:
    path[0] in UserCommandsSectionNames
  of 3:
    path[0] == KeyMappingSectionName
  else:
    false

proc replacedKeys(path: openArray[string]): seq[string] =
  ## The old keys beside the one at `path` that would still set it.
  if path == ["StatusLine", "multipleStatusLine"]:
    @["merge"]
  elif path.len == 3 and path[0] == LspSectionName and path[2] == "clientCommands":
    DeprecatedClientCommandKeys.mapIt(it[0])
  else:
    @[]

proc delSpellings(table: TomlTableRef, path: openArray[string]) =
  ## Drop the other spellings `table` has of the name at `path`.
  if path.len == 2 and path[0] in UserCommandsSectionNames:
    for key in toSeq(table.keys):
      if key != path[1] and key.commandLookupName == path[1]:
        table.del key

proc mergeChanges(disk, base, current: TomlTableRef, parent: seq[string]) =
  proc sub(table: TomlTableRef, key: string): TomlTableRef =
    ## The table `key` holds, empty when it holds none.
    if key in table and table[key].kind == TomlValueKind.Table:
      table[key].tableVal
    else:
      newOrderedTable[string, TomlValueRef]()

  proc isTableOrNone(table: TomlTableRef, key: string): bool =
    key notin table or table[key].kind == TomlValueKind.Table

  for key in deduplicate(toSeq(current.keys) & toSeq(base.keys)):
    # parsetoml compares references.
    if key in current and key in base and current[key].toJson == base[key].toJson:
      continue
    let path = parent & key
    if not path.isUnit and current.isTableOrNone(key) and base.isTableOrNone(key) and
        disk.isTableOrNone(key):
      let merged = disk.sub(key)
      mergeChanges(merged, base.sub(key), current.sub(key), path)
      if merged.len > 0:
        disk[key] = TomlValueRef(kind: TomlValueKind.Table, tableVal: merged)
      continue
    disk.delSpellings(path)
    for replaced in path.replacedKeys:
      disk.del replaced
    if key in current:
      disk[key] = current[key]
    else:
      disk.del key

proc mergeChanges*(disk, base, current: TomlValueRef) =
  ## Make in `disk` the changes that turn `base` into `current`, which win over
  ## what `disk` has for the same key. An array counts as one value. A table
  ## left empty stays: a moerc.toml with nothing in it is taken as one being
  ## rewritten.
  mergeChanges(disk.tableVal, base.tableVal, current.tableVal, @[])

proc floatText(value: float): string =
  ## Without a negative exponent, which parsetoml reads inexactly.
  if value == 0:
    # parsetoml reads 0.0 as -0.0, and back.
    return "0.0"
  result = $value
  let parts = result.split("e-")
  if parts.len == 2:
    let sign = if value < 0: "-" else: ""
    result =
      sign & "0." & repeat('0', parts[1].parseInt - 1) &
      parts[0].multiReplace(("-", ""), (".", ""))

proc inlineText(value: TomlValueRef): string =
  case value.kind
  of TomlValueKind.Float:
    floatText(value.floatVal)
  of TomlValueKind.String:
    toTomlString(value.stringVal)
  of TomlValueKind.Array:
    "[" & value.arrayVal.mapIt(it.inlineText).join(", ") & "]"
  of TomlValueKind.Table:
    var entries: seq[string]
    for key, val in value.tableVal:
      entries.add toTomlKey(key) & " = " & val.inlineText
    # The last space is for parsetoml, which takes the `}` of `0}` with the 0.
    "{ " & entries.join(", ") & " }"
  else:
    $value

proc addTable(lines: var seq[string], table: TomlTableRef, path: seq[string]) =
  proc header(path: seq[string]): string =
    path.mapIt(it.toTomlKey).join(".")

  proc isTables(value: TomlValueRef): bool =
    value.kind == TomlValueKind.Array and value.arrayVal.len > 0 and
      value.arrayVal.allIt(it.kind == TomlValueKind.Table)

  proc hasHeader(key: string, value: TomlValueRef): bool =
    value.isTables or (value.kind == TomlValueKind.Table and not isUnit(path & key)) or
      (path.len == 0 and value.kind == TomlValueKind.Table)

  var own: seq[string]
  for key, value in table:
    if not hasHeader(key, value):
      own.add toTomlKey(key) & " = " & value.inlineText
  if path.len > 0 and (own.len > 0 or table.len == 0):
    lines.add "[" & path.header & "]"
  if own.len > 0 or table.len == 0:
    lines.add own
    lines.add ""

  # A key after a header would belong to it.
  for key, value in table:
    if not hasHeader(key, value):
      continue
    if value.kind == TomlValueKind.Table:
      lines.addTable(value.tableVal, path & key)
      continue
    for entry in value.arrayVal:
      lines.add "[[" & header(path & key) & "]]"
      for name, val in entry.tableVal:
        lines.add toTomlKey(name) & " = " & val.inlineText
      lines.add ""

proc tomlText*(toml: TomlValueRef): string =
  ## `toml` as a file. parsetoml's own writer does not escape strings.
  var lines: seq[string]
  lines.addTable(toml.tableVal, @[])
  lines.join("\n")

proc sameValue*(a, b: TomlValueRef): bool =
  ## Whether `a` and `b` read the same, but for the rounding parsetoml adds to a
  ## float.
  if a.kind != b.kind:
    return false
  case a.kind
  of TomlValueKind.Float:
    a.toJson == b.toJson or almostEqual(a.floatVal, b.floatVal)
  of TomlValueKind.Array:
    a.arrayVal.len == b.arrayVal.len and
      zip(a.arrayVal, b.arrayVal).allIt(sameValue(it[0], it[1]))
  of TomlValueKind.Table:
    a.tableVal.len == b.tableVal.len and
      toSeq(a.tableVal.keys).allIt(
        it in b.tableVal and sameValue(a.tableVal[it], b.tableVal[it])
      )
  else:
    a.toJson == b.toJson

proc parsingLoss*(text: string): string =
  ## What parsetoml drops of `text`, which parses, as an error message. Empty
  ## when nothing is known to be lost.
  if '\0' in text:
    # Taken as the end of the file.
    return "What follows a NUL byte cannot be read: remove it"

  type Level = object
    isTable, inKey, isDotted: bool
    first: string ## Of the key being read, up to its dot.
    seen: seq[string]

  proc stringEnd(start: int): int =
    ## Past the string that opens at `start`.
    let quote = text[start]
    let mark =
      if text.continuesWith(repeat(quote, 3), start):
        repeat(quote, 3)
      else:
        $quote
    result = start + mark.len
    while result < text.len and not text.continuesWith(mark, result):
      result += (if text[result] == '\\' and quote == '"': 2 else: 1)
    result += mark.len
    # Up to two quotes may come before the mark.
    while mark.len == 3 and result < text.len and text[result] == quote:
      inc result

  proc losesFraction(colon: int): bool =
    ## Whether the seconds after `colon` have a fraction such as `.05`, which is
    ## read as an integer.
    var i = colon + 1
    while i < text.len and text[i] in Digits:
      inc i
    if not text.continuesWith(".0", i):
      return false
    inc i
    while i < text.len and text[i] in Digits + {'_'}:
      if text[i] in {'1' .. '9'}:
        return true
      inc i

  var
    levels: seq[Level]
    i = 0
  while i < text.len:
    let inKey = levels.len > 0 and levels[^1].inKey
    case text[i]
    of '"', '\'':
      let stop = stringEnd(i)
      if inKey and not levels[^1].isDotted:
        levels[^1].first = text[i + 1 ..< min(stop, text.len + 1) - 1]
      i = stop
      continue
    of '#':
      while i < text.len and text[i] != '\n':
        inc i
      continue
    of '{':
      levels.add Level(isTable: true, inKey: true)
    of '[':
      levels.add Level()
    of '}', ']':
      if levels.len > 0:
        discard levels.pop
    of ',':
      if levels.len > 0 and levels[^1].isTable:
        levels[^1].inKey = true
        levels[^1].isDotted = false
        levels[^1].first = ""
    of '.':
      if inKey:
        levels[^1].isDotted = true
    of '=':
      if inKey:
        if levels[^1].first in levels[^1].seen:
          # Only the last of `{ a.b = 1, a.c = 2 }` is kept.
          return
            "Dotted keys that begin the same in one { } cannot be read: write them as { a = { b = 1, c = 2 } }"
        levels[^1].seen.add levels[^1].first
        levels[^1].inKey = false
      elif levels.len > 0 and levels[^1].isTable:
        # parsetoml takes `{ a.b = 1 a.c = 2 }`, and keeps only the last.
        return "A comma is missing between the entries of a { }: add it"
    of ':':
      # Outside strings, only in a time.
      if losesFraction(i):
        return
          "A time whose fraction begins with 0 cannot be read: write it as a string"
    of Whitespace:
      discard
    else:
      if inKey and not levels[^1].isDotted:
        levels[^1].first.add text[i]
    inc i
