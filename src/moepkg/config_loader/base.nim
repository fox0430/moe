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

## Shared primitives for the TOML config loader: enum parsers, scalar load
## helpers, and the constants the `generateConfigLoader` macro expands against.
## The validation result types live in `setting_issue`, re-exported here for
## the macro to resolve.
##
## All identifiers the macro generates calls to (`loadBool`/`loadInt`/...,
## `checkUnknownKeys`, `fullKey`, `addError`, the `parseXxx`/`ValidXxxs`
## pairs) MUST be exported from this module so per-section loader modules
## can resolve them at macro-expansion time.

import std/[os, options, streams, tables, strformat, strutils]

import pkg/parsetoml

import ../[config, setting_issue]

export setting_issue

const
  themeColorExpected* =
    "string color (\"#RRGGBB\" hex, \"termDefault\", or a [Palette] name)"
  themeInlineTableExpected* = "inline table { fg = \"...\", bg = \"...\" }"
  themeItalicExpected* = "boolean (true or false)"
  themeItalicNoTextExpected* =
    "no italic: the entry draws only a background, blanks, a frame or a guide"
  themeItalicOnDefaultExpected* =
    "no italic: the top-level foreground and background cannot set it"
  themeBoldExpected* = "boolean (true or false)"
  themeBoldNoTextExpected* = "no bold: the entry draws only a background or blanks"
  themeBoldOnDefaultExpected* =
    "no bold: the top-level foreground and background cannot set it"
  themePaletteExpected* = "table of named colors, e.g. dimmed1 = \"#3b3c35\""
  themePaletteNameExpected* =
    "palette name ([A-Za-z_][A-Za-z0-9_-]*, not a hex color or \"termDefault\")"
  themePaletteValueExpected* =
    "string literal color (\"#RRGGBB\" hex or \"termDefault\"), not a [Palette] name"

proc parseTomlText*(content, path: string): TomlValueRef =
  ## `parseString`, with 2^63 raised as a ValueError: parsetoml reports other
  ## integers out of range, but lets an OverflowDefect out for this one. So with
  ## any other Defect, such as for a table header under an empty array.
  let stream = newStringStream(content)
  defer:
    stream.close()
  try:
    parseStream(stream, path)
  except OverflowDefect:
    # The parser has read one character past the number, unless the text ends.
    var stop = stream.getPosition
    if stop > 0 and content[stop - 1] notin Digits:
      dec stop
    let
      before = content[0 ..< stop]
      line = before.count('\n') + 1
      column = before.len - before.rfind('\n')
    raise newException(ValueError, &"{path}({line}:{column}) integer out of range")
  except Defect:
    # It may have read the end of the line.
    let line = content[0 ..< max(stream.getPosition - 1, 0)].count('\n') + 1
    raise newException(ValueError, &"{path}({line}) not valid TOML")

proc parseColorMode*(s: string): ColorMode =
  case s
  of "8": cm8color
  of "16": cm16color
  of "256": cm256color
  of "24bit": cm24bit
  of "none": cmNone
  else: cm24bit

proc parseCursorType*(s: string): CursorType =
  case s
  of "terminalDefault": ctTerminalDefault
  of "blinkBlock": ctBlinkBlock
  of "blinkIbeam": ctBlinkIbeam
  of "nonBlinkBlock": ctNonBlinkBlock
  of "nonBlinkIbeam": ctNonBlinkIbeam
  else: ctTerminalDefault

proc parseThemeKind*(s: string): ThemeKind =
  case s
  of "default": tkDefault
  of "config": tkConfig
  of "vscode": tkVscode
  else: tkConfig

proc parseClipboardTool*(s: string): ClipboardTool =
  case s
  of "xsel": cbtXsel
  of "xclip": cbtXclip
  of "wl-clipboard": cbtWlClipboard
  of "win32yank": cbtWin32yank
  of "pbcopy": cbtPbcopy
  else: cbtXsel

proc parseSplitType*(s: string): SplitType =
  case s
  of "horizontal": stHorizontal
  of "vertical": stVertical
  else: stVertical

proc parseLspTraceLevel*(s: string): LspTraceLevel =
  case s
  of "off": ltOff
  of "messages": ltMessages
  of "verbose": ltVerbose
  else: ltOff

proc parseBufferBackendKind*(s: string): BufferBackendKind =
  case s
  of "auto": bbcAuto
  of "gapBuffer": bbcGapBuffer
  of "sqrtDecomp": bbcSqrtDecomp
  of "rope": bbcRope
  of "pieceTable": bbcPieceTable
  else: bbcAuto

proc parseHighlightBackend*(s: string): HighlightBackend =
  case s
  of "builtin": hbBuiltin
  of "matter": hbMatter
  else: hbBuiltin

proc parseFoldMethod*(s: string): FoldMethod =
  case s
  of "indent": fmIndent
  else: fmManual

proc parseBracketSplitMode*(s: string): BracketSplitMode =
  case s
  of "disable": bsmDisable
  of "noIndent": bsmNoIndent
  of "indent": bsmIndent
  else: bsmDisable

proc parsePickerSortOrder*(s: string): PickerSortOrder =
  case s
  of "descending": psoDescending
  else: psoAscending

# Integrated load+validate helper functions
# These functions validate and load in one step.
# Invalid values are skipped (keeping defaults) and errors are collected.

proc fullKey*(section, key: string): string {.inline.} =
  if section.len > 0:
    section & "." & key
  else:
    key

proc checkUnknownKeys*(
    table: TomlTableRef,
    validKeys: openArray[string],
    section: string,
    vr: var ValidationResult,
) =
  ## Report unknown keys in a TOML table section.
  for key, _ in table:
    if key notin validKeys:
      vr.addUnknownKey(fullKey(section, key))

proc expectTable*(
    table: TomlTableRef, key: string, vr: var ValidationResult, section: string = ""
): bool =
  ## True when `key` is present and holds a TOML table. A non-table value is
  ## reported as a type error rather than dropped: `getTable` yields an empty
  ## default for a non-table, so such a key would load nothing and, being a
  ## known key, escape the unknown-key check as well.
  if not table.hasKey(key):
    false
  elif table[key].kind == TomlValueKind.Table:
    true
  else:
    vr.addError(fullKey(section, key), $table[key], "table")
    false

proc expectTable*(
    doc: TomlValueRef, key: string, vr: var ValidationResult, section: string = ""
): bool =
  ## Overload for the parsed document, which the whole-config section dispatch
  ## is handed instead of a table.
  expectTable(doc.getTable(), key, vr, section)

proc loadBool*(
    table: TomlTableRef,
    key: string,
    target: var bool,
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a boolean value if valid. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind == TomlValueKind.Bool:
      target = val.getBool()
    else:
      vr.addError(fullKey(section, key), $val, "boolean (true/false)")

proc loadInt*(
    table: TomlTableRef,
    key: string,
    target: var int,
    vr: var ValidationResult,
    section: string = "",
    minVal: int = int.low,
    maxVal: int = int.high,
) =
  ## Load an integer value if valid and within range. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.Int:
      vr.addError(fullKey(section, key), $val, "integer")
    else:
      let intVal = val.getInt
      if intVal < minVal or intVal > maxVal:
        let rangeDesc =
          if minVal == int.low:
            "integer <= " & $maxVal
          elif maxVal == int.high:
            "integer >= " & $minVal
          else:
            "integer between " & $minVal & " and " & $maxVal
        vr.addError(fullKey(section, key), $intVal, rangeDesc)
      else:
        target = intVal

proc loadPopupSize*(
    table: TomlTableRef,
    key: string,
    target: var PopupSize,
    vr: var ValidationResult,
    section: string = "",
    minVal: int = 0,
) =
  ## Load a popup dimension: an integer of cells or a `"50%"` string.
  if not table.hasKey(key):
    return
  let
    val = table[key]
    size =
      case val.kind
      of TomlValueKind.Int:
        parsePopupSize($val.getInt, minVal)
      of TomlValueKind.String:
        # Cells are written as an integer, so a string has to be a share.
        parsePopupSize(val.getStr).filter(
          proc(s: PopupSize): bool =
            s.isPercent
        )
      else:
        none(PopupSize)
  if size.isSome:
    target = size.get
  else:
    vr.addError(
      fullKey(section, key), $val, PopupSizeExpected & " (cells >= " & $minVal & ")"
    )

proc loadFloat*(
    table: TomlTableRef,
    key: string,
    target: var float,
    vr: var ValidationResult,
    section: string = "",
    minVal: float = float.low,
    maxVal: float = float.high,
) =
  ## Load a float value if valid and within range. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.Float and val.kind != TomlValueKind.Int:
      vr.addError(fullKey(section, key), $val, "number")
    else:
      let floatVal =
        if val.kind == TomlValueKind.Float:
          val.getFloat
        else:
          float(val.getInt)
      if floatVal < minVal or floatVal > maxVal:
        let rangeDesc =
          if minVal == float.low:
            "number <= " & $maxVal
          elif maxVal == float.high:
            "number >= " & $minVal
          else:
            "number between " & $minVal & " and " & $maxVal
        vr.addError(fullKey(section, key), $floatVal, rangeDesc)
      else:
        target = floatVal

proc loadString*(
    table: TomlTableRef,
    key: string,
    target: var string,
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a string value if valid. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind == TomlValueKind.String:
      target = val.getStr()
    else:
      vr.addError(fullKey(section, key), $val, "string")

proc loadOptionString*(
    table: TomlTableRef,
    key: string,
    target: var Option[string],
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load an optional string value if valid. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind == TomlValueKind.String:
      target = some(val.getStr())
    else:
      vr.addError(fullKey(section, key), $val, "string")

proc loadStringArray*(
    table: TomlTableRef,
    key: string,
    target: var seq[string],
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a string array if valid. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.Array:
      vr.addError(fullKey(section, key), $val, "array of strings")
    else:
      var valid = true
      var r: seq[string] = @[]
      for i, item in val.getElems:
        if item.kind != TomlValueKind.String:
          vr.addError(fullKey(section, key) & "[" & $i & "]", $item, "string")
          valid = false
        else:
          r.add(item.getStr())
      if valid:
        target = r

proc optionSetExpected*(opts: openArray[string]): string =
  ## The `expected` text naming a `{.cfgEnumStrings.}` option set.
  "one of: " & opts.join(", ")

proc loadEnumString*(
    table: TomlTableRef,
    key: string,
    target: var string,
    opts: openArray[string],
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a string restricted to a fixed option set. A rejected value leaves
  ## the default in place, like every other helper here.
  # An empty set would reject every value: a bug in the config type.
  doAssert opts.len > 0, "cfgEnumStrings option set is empty for key: " & key
  if not table.hasKey(key):
    return
  let val = table[key]
  if val.kind != TomlValueKind.String:
    vr.addError(fullKey(section, key), $val, optionSetExpected(opts))
    return
  let s = val.getStr
  if s notin opts:
    vr.addError(fullKey(section, key), s, optionSetExpected(opts))
    return
  target = s

proc loadEnumStringArray*(
    table: TomlTableRef,
    key: string,
    target: var seq[string],
    opts: openArray[string],
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a string array whose elements are restricted to a fixed option set.
  ## A rejected element is reported under its index and leaves the whole array
  ## at its default, as `loadStringArray` does.
  doAssert opts.len > 0, "cfgEnumStrings option set is empty for key: " & key
  if not table.hasKey(key):
    return
  let val = table[key]
  if val.kind != TomlValueKind.Array:
    vr.addError(
      fullKey(section, key), $val, "array of strings, each " & optionSetExpected(opts)
    )
    return
  var
    valid = true
    r: seq[string] = @[]
  for i, item in val.getElems:
    let indexed = fullKey(section, key) & "[" & $i & "]"
    if item.kind != TomlValueKind.String:
      vr.addError(indexed, $item, optionSetExpected(opts))
      valid = false
    elif item.getStr notin opts:
      vr.addError(indexed, item.getStr, optionSetExpected(opts))
      valid = false
    else:
      r.add item.getStr
  if valid:
    target = r

proc loadFilePath*(
    table: TomlTableRef,
    key: string,
    target: var string,
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load a file path if valid and file exists. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.String:
      vr.addError(fullKey(section, key), $val, "string (file path)")
    else:
      let path = val.getStr().expandTilde
      if not fileExists(path):
        vr.addError(fullKey(section, key), val.getStr(), "existing file path")
      else:
        target = val.getStr()

proc loadOptionDirPath*(
    table: TomlTableRef,
    key: string,
    target: var Option[string],
    vr: var ValidationResult,
    section: string = "",
) =
  ## Load an optional directory path if valid and directory exists. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.String:
      vr.addError(fullKey(section, key), $val, "string (directory path)")
    else:
      let path = val.getStr().expandTilde
      if not dirExists(path):
        vr.addError(fullKey(section, key), val.getStr(), "existing directory path")
      else:
        target = some(val.getStr())

proc loadEnum*[T](
    table: TomlTableRef,
    key: string,
    target: var T,
    vr: var ValidationResult,
    section: string = "",
    parseFunc: proc(s: string): T,
    validValues: openArray[string],
) =
  ## Load an enum value if valid. Invalid values are skipped.
  if table.hasKey(key):
    let val = table[key]
    if val.kind != TomlValueKind.String:
      vr.addError(fullKey(section, key), $val, "one of: " & validValues.join(", "))
    else:
      let strVal = val.getStr
      if strVal in validValues:
        target = parseFunc(strVal)
      else:
        vr.addError(fullKey(section, key), strVal, "one of: " & validValues.join(", "))

# Valid enum values for validation
const
  ValidColorModes* = ["8", "16", "256", "24bit", "none"]
  ValidCursorTypes* =
    ["terminalDefault", "blinkBlock", "blinkIbeam", "nonBlinkBlock", "nonBlinkIbeam"]
  ValidThemeKinds* = ["default", "config", "vscode"]
  ValidClipboardTools* = ["xsel", "xclip", "wl-clipboard", "win32yank", "pbcopy"]
  ValidSplitTypes* = ["horizontal", "vertical"]
  ValidLspTraceLevels* = ["off", "messages", "verbose"]
  ValidBufferBackendKinds* = ["auto", "gapBuffer", "sqrtDecomp", "rope", "pieceTable"]
  ValidHighlightBackends* = ["builtin", "matter"]
  ValidBracketSplitModes* = ["disable", "noIndent", "indent"]
  ValidFoldMethods* = ["manual", "indent"]
  ValidPickerSortOrders* = ["ascending", "descending"]
