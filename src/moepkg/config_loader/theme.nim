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

## TOML loader/serializer for the [Theme] section, plus the standalone
## per-theme `[Colors]` file (`loadThemeFromToml`/`saveThemeToToml`) and
## the `initTheme` entry point used at editor startup.

import std/[os, options, sequtils, tables, strutils]

import pkg/[parsetoml, results]

import ../[config, config_dir, config_sources, color, theme as themeMod, vscode_theme]

import ../buffer/atomic_write

when defined(posix):
  from std/posix import geteuid, `==`

import base, save_base

# Top-level TOML section name handled by this module.
const ThemeSectionName* = "Theme"

# Keys of the [Theme] section.
const ThemeConfigKeys* = ["kind", "path"]

# [Theme] section loader (kind/path)

proc isThemePathAllowed*(path: string): bool =
  ## True iff the theme file at `path`, as `resolveThemePath` gives it, is
  ## inside a moe config dir. Guards implicit theme-file creation from crafted
  ## moerc paths; reads/overwrites stay permissive.
  if path.len == 0 or not path.isAbsolute:
    return false
  let expanded =
    try:
      normalizedPath(path)
    except CatchableError:
      return false
  for base in moeConfigDirs():
    if expanded == base:
      continue
    # `relativePath` returns the input unchanged across drives/UNC roots,
    # which `isRelativeTo` would misread as contained. Require a genuinely
    # relative result without `..` escapes.
    let rel = relativePath(expanded, base)
    if rel.len > 0 and not rel.isAbsolute and not rel.startsWith "..":
      return true
  false

proc loadThemeConfig*(
    table: TomlTableRef, config: var ThemeConfig, vr: var ValidationResult
) =
  const section = ThemeSectionName
  checkUnknownKeys(table, ThemeConfigKeys, section, vr)
  loadEnum(table, "kind", config.kind, vr, section, parseThemeKind, ValidThemeKinds)
  # Path existence is not validated here even when kind = tkConfig: a missing
  # dark.toml is seeded, so that a fresh environment whose moerc.toml already
  # points at it starts cleanly.
  # Bootstrap failures (unwritable path) are still surfaced under `Theme.path`
  # when the theme is put in use.
  loadString(table, "path", config.path, vr, section)

# Standalone theme file loader (the [Colors] table)

const FallbackColors =
  @[
    (EditorColorPairIndex.markdownHeading, EditorColorPairIndex.builtin),
    (EditorColorPairIndex.markdownCode, EditorColorPairIndex.specialVar),
    (EditorColorPairIndex.markdownLinkUrl, EditorColorPairIndex.specialVar),
    (EditorColorPairIndex.markdownListMarker, EditorColorPairIndex.operator),
    (EditorColorPairIndex.markdownFrontmatter, EditorColorPairIndex.preprocessor),
    (EditorColorPairIndex.file, EditorColorPairIndex.default),
    (EditorColorPairIndex.builtinType, EditorColorPairIndex.builtin),
  ] & @PickerColorFallbacks

const LegacyColorKeys = {
  # Old theme keys and the entries they set when the theme has no key for those.
  "dir": @[EditorColorPairIndex.filerDirectory],
  "pcLink": @[EditorColorPairIndex.filerSymlink, EditorColorPairIndex.filerSymlinkDir],
}

const StatusLineInactiveFallbacks = block:
  ## The Inactive color of each mode and the active color it falls back to.
  var pairs: seq[tuple[inactive, active: EditorColorPairIndex]]
  for active in EditorColorPairIndex:
    for inactive in EditorColorPairIndex:
      if ($active).startsWith("statusLine") and $inactive == $active & "Inactive":
        pairs.add (inactive, active)
  pairs

const ModifierFallbacks = block:
  ## The entry each entry takes `italic` and `bold` from when a theme leaves
  ## them out.
  var sources: array[EditorColorPairIndex, Option[EditorColorPairIndex]]
  for (specific, generic) in FallbackColors:
    # `file` falls back to `default` for colors, but `default` cannot be italic
    # or bold.
    if specific != EditorColorPairIndex.file:
      sources[specific] = some(generic)
  for (inactive, active) in StatusLineInactiveFallbacks:
    sources[inactive] = some(active)
  # `applyModifierFallback` resolves chains in one pass in enum order.
  for index, source in sources:
    doAssert source.isNone or ord(source.get) < ord(index)
  sources

# Entries without text and those for frames and guides: slanted box-drawing
# characters do not join.
const NoItalicEntries =
  NoTextEntries + {
    EditorColorPairIndex.indentationLine, EditorColorPairIndex.popupWindowBorder,
    EditorColorPairIndex.pickerBorder, EditorColorPairIndex.notificationPopupInfoBorder,
    EditorColorPairIndex.notificationPopupWarningBorder,
    EditorColorPairIndex.notificationPopupErrorBorder,
    EditorColorPairIndex.tempMessageBorder,
  }

# Named colors from the optional [Palette] table, in file order.
type ThemePalette* = OrderedTable[string, Rgb]

# One side of one color pair. The top-level foreground/background use
# `EditorColorPairIndex.default`.
type ThemeChannel* = tuple[index: EditorColorPairIndex, isFg: bool]

# A color and the palette name it was written as, if any.
type SharedColor* = object
  color*: ThemeColor
  name*: string

# The `statusLineMode*` keys, which set one side of a color pair for every mode.
# A theme file may set either side of each.
type StatusLineModeChannel* = tuple[kind: StatusLineModeColor, isFg: bool]
type StatusLineModeColors* = OrderedTable[StatusLineModeChannel, SharedColor]

# What the loaded theme file said, so a save can keep its palette and the
# channels it wrote by name or left out without putting that on ThemeColor.
type ThemeSource* = object
  palette*: ThemePalette
  refs*: Table[ThemeChannel, string]
  statusLineModes*: StatusLineModeColors
  omittedFg*, omittedBg*: set[EditorColorPairIndex]
  explicitItalic*: set[EditorColorPairIndex] ## Entries the file sets `italic` of
  explicitBold*: set[EditorColorPairIndex] ## Entries the file sets `bold` of

proc isEmpty*(source: ThemeSource): bool =
  ## True without a palette and references to it.
  source.palette.len == 0 and source.refs.len == 0

proc explicitEntries(source: ThemeSource): set[EditorColorPairIndex] =
  ## Entries the theme file sets at least one channel of.
  {EditorColorPairIndex.low .. EditorColorPairIndex.high} -
    source.omittedFg * source.omittedBg

proc isValidPaletteName(name: string): bool =
  ## Palette names are emitted as bare keys and must not read as color
  ## literals (`abcdef` would be a hex color, `termDefault` a literal).
  if name.len == 0 or name[0] notin {'A' .. 'Z', 'a' .. 'z', '_'}:
    return false
  for c in name:
    if c notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '-'}:
      return false
  name != "termDefault" and hexToRgb(name).isErr

proc loadThemePalette(toml: TomlValueRef, vr: var ValidationResult): ThemePalette =
  ## Read [Palette] before [Colors], which refers to it. Bad entries are
  ## reported and skipped; a non-table section is reported too.
  result = initOrderedTable[string, Rgb]()
  if not toml.hasKey("Palette"):
    return
  let value = toml["Palette"]
  if value.kind != TomlValueKind.Table:
    vr.addError("Theme.Palette", $value, themePaletteExpected)
    return
  for name, color in value.getTable():
    let path = fullKey("Theme.Palette", name)
    if not isValidPaletteName(name):
      vr.addError(path, name, themePaletteNameExpected)
      continue
    if color.kind != TomlValueKind.String:
      vr.addError(path, $color, themePaletteValueExpected)
      continue
    # Palette values cannot name other palette entries.
    let parsed = parseThemeColor(color.getStr())
    if parsed.isErr:
      vr.addError(path, color.getStr(), themePaletteValueExpected)
      continue
    result[name] = parsed.get

proc resolveThemeColor(s: string, palette: ThemePalette): Result[Rgb, string] =
  ## Palette names win over literals so a name shadows a literal color.
  if s in palette:
    return Result[Rgb, string].ok palette[s]
  parseThemeColor(s)

proc toEditorColorPairIndex(key: string): Option[EditorColorPairIndex] =
  ## Convert a TOML theme key to its `EditorColorPairIndex` by reverse
  ## lookup against `toTomlColorKey`. Most TOML keys match the enum name
  ## one-to-one; the exceptions (`currentLine`, `currentColumn`,
  ## `configModePopup`, `string`) are defined in `toTomlColorKey` and
  ## inherited here automatically.
  ## Returns none if the key doesn't match any color index. The top-level
  ## `foreground`/`background` overrides are handled by the caller before
  ## reaching this function, so neither maps back to `default` here.
  for index in EditorColorPairIndex:
    if toTomlColorKey(index) == key:
      return some(index)
  return none(EditorColorPairIndex)

proc legacyColorIndexes(key: string): Option[seq[EditorColorPairIndex]] =
  ## The entries the old theme key `key` stands for; none if it is not one.
  for (legacy, indexes) in LegacyColorKeys:
    if legacy == key:
      return some(indexes)
  none(seq[EditorColorPairIndex])

proc setsColor(colorsTable: TomlTableRef, key: string): bool =
  ## Whether `key` replaces an old key's colors. An entry with neither `fg` nor
  ## `bg`, such as `{ italic = true }` or `{ bold = true }`, does not.
  if not colorsTable.hasKey(key):
    return false
  let value = colorsTable[key]
  value.kind != TomlValueKind.Table or value.tableVal.hasKey("fg") or
    value.tableVal.hasKey("bg")

proc toStatusLineModeColor(key: string): Option[StatusLineModeColor] =
  for kind in StatusLineModeColor:
    if $kind == key:
      return some(kind)
  none(StatusLineModeColor)

proc baseThemeColors(default: ColorPair): ThemeColors =
  ## What every entry starts from under the top-level foreground/background.
  ## Entries whose bundled background is #000000 inherit the theme's background
  ## (e.g. "termDefault") instead of keeping the hardcoded color.
  result = DefaultColors
  result[EditorColorPairIndex.default] = default

  let hardcodedDefaultBg = rgb("#000000")
  for index in EditorColorPairIndex:
    if index != EditorColorPairIndex.default and
        result[index].background.rgb == hardcodedDefaultBg:
      result[index].background = default.background

proc applyColorFallback(
    colors: var ThemeColors, omittedFg, omittedBg: set[EditorColorPairIndex]
) =
  ## Entries colored by a more generic one for whichever of fg/bg the theme does
  ## not set, the look of themes written before their keys took effect.
  for (specific, generic) in FallbackColors:
    if specific in omittedFg:
      colors[specific].foreground = colors[generic].foreground
    if specific in omittedBg:
      colors[specific].background = colors[generic].background
  # The bundled fg goes with the bundled bg only.
  const marker = EditorColorPairIndex.gitConflictMarker
  if marker in omittedFg and marker notin omittedBg:
    colors[marker].foreground = colors[EditorColorPairIndex.default].foreground

proc withFallbackLinks*(source: ThemeSource, colors: ThemeColors): ThemeSource =
  ## `source` also leaving out the channels that hold the color they fall back
  ## to, so that they keep following it. For colors no theme file wrote.
  result = source
  for (specific, generic) in FallbackColors:
    if colors[specific].foreground == colors[generic].foreground:
      result.omittedFg.incl specific
    if colors[specific].background == colors[generic].background:
      result.omittedBg.incl specific

proc noteThemeColorEdited*(
    colors: var ThemeColors,
    source: var ThemeSource,
    index: EditorColorPairIndex,
    isFg: bool,
) =
  ## A live color edit makes `index`'s channel explicit from now on, and the
  ## channels the theme still leaves out take their fallbacks again.
  if isFg:
    source.omittedFg.excl index
  else:
    source.omittedBg.excl index
  colors.applyColorFallback(source.omittedFg, source.omittedBg)

proc fallbackItalic(colors: ThemeColors, index: EditorColorPairIndex): bool =
  ## The italic `index` loads with when the theme leaves it out.
  let source = ModifierFallbacks[index]
  index notin NoItalicEntries and source.isSome and colors[source.get].italic

proc fallbackBold(colors: ThemeColors, index: EditorColorPairIndex): bool =
  ## The bold `index` loads with when the theme leaves it out.
  let source = ModifierFallbacks[index]
  index notin NoTextEntries and source.isSome and colors[source.get].bold

proc applyModifierFallback(colors: var ThemeColors, source: ThemeSource) =
  for index in EditorColorPairIndex:
    if index notin source.explicitItalic:
      colors[index].italic = colors.fallbackItalic(index)
    if index notin source.explicitBold:
      colors[index].bold = colors.fallbackBold(index)

proc applyStatusLineInactiveFallback(
    colors: var ThemeColors, omittedFg, omittedBg: set[EditorColorPairIndex]
) =
  ## A theme that sets only a mode's active color keeps it in an inactive
  ## window, rather than mixing in the bundled palette.
  ## If that would match the channel the theme does set, the active color's other
  ## channel is used instead, or black or white when that is the terminal's
  ## default, whose color is unknown.
  proc sameColor(a, b: ThemeColor): bool =
    # The terminal's default foreground and background are different colors.
    a.rgb == b.rgb and not a.rgb.isTermDefaultColor

  proc otherChannel(candidate, against: ThemeColor): ThemeColor =
    if not candidate.rgb.isTermDefaultColor:
      candidate
    elif against.rgb.isLightColor:
      ThemeColor(rgb: rgb("#000000"))
    else:
      ThemeColor(rgb: rgb("#ffffff"))

  for (inactive, active) in StatusLineInactiveFallbacks:
    if active in omittedFg * omittedBg:
      continue
    let
      fillFg = inactive in omittedFg
      fillBg = inactive in omittedBg
    if fillFg:
      colors[inactive].foreground = colors[active].foreground
    if fillBg:
      colors[inactive].background = colors[active].background
    if fillFg != fillBg and
        sameColor(colors[inactive].foreground, colors[inactive].background):
      if fillFg:
        colors[inactive].foreground =
          otherChannel(colors[active].background, colors[inactive].background)
      else:
        colors[inactive].background =
          otherChannel(colors[active].foreground, colors[inactive].foreground)

proc applyStatusLineColors(
    colors: var ThemeColors,
    shared: StatusLineModeColors,
    omittedFg, omittedBg: set[EditorColorPairIndex],
) =
  ## Color every mode the theme does not set with the keys shared by all modes,
  ## then fill in the Inactive colors that neither sets.
  var
    unsetFg = omittedFg
    unsetBg = omittedBg
  for channel, value in shared:
    let entries = StatusLineModeEntries[channel.kind]
    for index in entries:
      if channel.isFg and index in omittedFg:
        colors[index].foreground = value.color
      elif not channel.isFg and index in omittedBg:
        colors[index].background = value.color
    if channel.isFg:
      unsetFg = unsetFg - entries
    else:
      unsetBg = unsetBg - entries
  colors.applyStatusLineInactiveFallback(unsetFg, unsetBg)

proc loadThemeText*(
  path, content: string, vr: var ValidationResult
): Result[(ThemeColors, ThemeSource), string]

proc loadThemeWithSource*(
    path: string, vr: var ValidationResult
): Result[(ThemeColors, ThemeSource), string] =
  ## `loadThemeText` with the content of `path`.
  let expandedPath = path.expandTilde
  if not fileExists(expandedPath):
    return Result[(ThemeColors, ThemeSource), string].err(
      "Theme file not found: " & expandedPath
    )
  let content =
    try:
      readFile(expandedPath)
    except CatchableError as e:
      return Result[(ThemeColors, ThemeSource), string].err(
        "Failed to read theme file: " & e.msg
      )
  loadThemeText(expandedPath, content, vr)

proc loadThemeText*(
    path, content: string, vr: var ValidationResult
): Result[(ThemeColors, ThemeSource), string] =
  ## Load theme colors and the palette references they came from.
  ## Returns ThemeColors based on DefaultColors with overrides from the file.
  ## Invalid keys/values inside [Colors] and [Palette] are recorded in `vr`
  ## (and skipped) instead of aborting the load.
  ## File-level errors (file not found, parse failure, missing [Colors]
  ## section) are returned as `Result.err` and are NOT recorded in `vr`.
  ## Callers that want those errors surfaced should record them themselves
  ## (e.g. `initTheme` records them under `Theme.path`).

  type Loaded = Result[(ThemeColors, ThemeSource), string]

  var toml: TomlValueRef
  try:
    toml = parseTomlText(content, path)
  except CatchableError as e:
    return Loaded.err("Failed to parse theme file: " & e.msg)

  # Replaced below once the top-level foreground/background are known
  var colors = DefaultColors

  # Check for Colors section
  if not toml.hasKey("Colors"):
    return Loaded.err("Theme file missing [Colors] section")

  if toml["Colors"].kind != TomlValueKind.Table:
    return Loaded.err("Theme file [Colors] section must be a table")

  # The palette has to be known before [Colors] resolves its names.
  var source = ThemeSource(palette: loadThemePalette(toml, vr))

  let colorsTable = toml["Colors"].getTable()
  const section = "Theme.Colors"

  # Get default foreground/background for syntax colors
  var defaultFg = colors[EditorColorPairIndex.default].foreground.rgb
  var defaultBg = colors[EditorColorPairIndex.default].background.rgb

  if colorsTable.hasKey("foreground"):
    let v = colorsTable["foreground"]
    if v.kind != TomlValueKind.String:
      vr.addError(fullKey(section, "foreground"), $v, themeColorExpected)
    else:
      let raw = v.getStr()
      let fgResult = resolveThemeColor(raw, source.palette)
      if fgResult.isOk:
        defaultFg = fgResult.get
        if raw in source.palette:
          source.refs[(EditorColorPairIndex.default, true)] = raw
      else:
        vr.addError(fullKey(section, "foreground"), raw, themeColorExpected)

  if colorsTable.hasKey("background"):
    let v = colorsTable["background"]
    if v.kind != TomlValueKind.String:
      vr.addError(fullKey(section, "background"), $v, themeColorExpected)
    else:
      let raw = v.getStr()
      let bgResult = resolveThemeColor(raw, source.palette)
      if bgResult.isOk:
        defaultBg = bgResult.get
        if raw in source.palette:
          source.refs[(EditorColorPairIndex.default, false)] = raw
      else:
        vr.addError(fullKey(section, "background"), raw, themeColorExpected)

  colors = baseThemeColors(
    ColorPair(
      foreground: ThemeColor(rgb: defaultFg), background: ThemeColor(rgb: defaultBg)
    )
  )

  # Process all color entries. Each entry is an inline table of the form
  # `entry = { fg = "...", bg = "..." }`; both `fg` and `bg` are optional.
  # Omitting `bg` leaves the entry's bg at whatever `DefaultColors` provided:
  # for entries whose bundled default is the hardcoded #000000 (most syntax
  # colors), the upstream sweep above has already replaced that with the
  # user's top-level `background`; for entries with a non-#000000 bundled
  # default (e.g. statusLine*, tab, markdownCodeBlock), that bundled bg is
  # preserved, except as the fallbacks below replace it. An entry may also set
  # bg only (e.g. `currentLine = { bg = ... }`).
  var fgSet, bgSet: set[EditorColorPairIndex]
  for key, value in colorsTable:
    if key == "foreground" or key == "background":
      continue

    let
      sharedOpt = toStatusLineModeColor(key)
      indexOpt = toEditorColorPairIndex(key)
      legacyOpt = legacyColorIndexes(key)
    if sharedOpt.isNone and indexOpt.isNone and legacyOpt.isNone:
      vr.addUnknownKey(fullKey(section, key))
      continue

    if value.kind != TomlValueKind.Table:
      vr.addError(fullKey(section, key), $value, themeInlineTableExpected)
      continue

    let sub = value.getTable()
    if sub.len == 0:
      # `key = {}` is almost always a typo (defaults are already applied
      # before this loop, so an empty table is a no-op). Surface it.
      vr.addError(fullKey(section, key), "{}", themeInlineTableExpected)
      continue

    var indexes: seq[EditorColorPairIndex]
    if indexOpt.isSome:
      indexes.add indexOpt.get
    elif legacyOpt.isSome:
      for index in legacyOpt.get:
        if not colorsTable.setsColor(toTomlColorKey(index)):
          indexes.add index

    for subkey, subval in sub:
      case subkey
      of "fg", "bg":
        let subkeyPath = fullKey(section, key & "." & subkey)
        if subval.kind != TomlValueKind.String:
          vr.addError(subkeyPath, $subval, themeColorExpected)
          continue
        let raw = subval.getStr()
        let parsed = resolveThemeColor(raw, source.palette)
        if parsed.isErr:
          vr.addError(subkeyPath, raw, themeColorExpected)
          continue
        let name = if raw in source.palette: raw else: ""
        if sharedOpt.isSome:
          source.statusLineModes[(sharedOpt.get, subkey == "fg")] =
            SharedColor(color: ThemeColor(rgb: parsed.get), name: name)
          continue
        for index in indexes:
          if name.len > 0:
            source.refs[(index, subkey == "fg")] = name
          if subkey == "fg":
            colors[index].foreground = ThemeColor(rgb: parsed.get)
            fgSet.incl index
          else:
            colors[index].background = ThemeColor(rgb: parsed.get)
            bgSet.incl index
      of "italic":
        let subkeyPath = fullKey(section, key & ".italic")
        if sharedOpt.isSome:
          # Italic is drawn per entry, not for a color shared by every mode.
          vr.addUnknownKey(subkeyPath)
        elif indexOpt.isNone:
          vr.addUnknownKey(subkeyPath)
        else:
          let index = indexOpt.get
          if subval.kind != TomlValueKind.Bool:
            vr.addError(subkeyPath, $subval, themeItalicExpected)
          elif index == EditorColorPairIndex.default:
            vr.addError(subkeyPath, $subval, themeItalicOnDefaultExpected)
          elif index in NoItalicEntries:
            vr.addError(subkeyPath, $subval, themeItalicNoTextExpected)
          else:
            colors[index].italic = subval.getBool()
            source.explicitItalic.incl index
      of "bold":
        let subkeyPath = fullKey(section, key & ".bold")
        if sharedOpt.isSome:
          # Bold is drawn per entry, not for a color shared by every mode.
          vr.addUnknownKey(subkeyPath)
        elif indexOpt.isNone:
          vr.addUnknownKey(subkeyPath)
        else:
          let index = indexOpt.get
          if subval.kind != TomlValueKind.Bool:
            vr.addError(subkeyPath, $subval, themeBoldExpected)
          elif index == EditorColorPairIndex.default:
            vr.addError(subkeyPath, $subval, themeBoldOnDefaultExpected)
          elif index in NoTextEntries:
            vr.addError(subkeyPath, $subval, themeBoldNoTextExpected)
          else:
            colors[index].bold = subval.getBool()
            source.explicitBold.incl index
      else:
        vr.addUnknownKey(fullKey(section, key & "." & subkey))

  const allIndexes = {EditorColorPairIndex.low .. EditorColorPairIndex.high}
  source.omittedFg = allIndexes - fgSet - {EditorColorPairIndex.default}
  source.omittedBg = allIndexes - bgSet - {EditorColorPairIndex.default}
  colors.applyStatusLineColors(
    source.statusLineModes, source.omittedFg, source.omittedBg
  )
  colors.applyColorFallback(source.omittedFg, source.omittedBg)
  colors.applyModifierFallback(source)

  return Loaded.ok((colors, source))

proc loadThemeFromToml*(
    path: string, vr: var ValidationResult
): Result[ThemeColors, string] =
  ## Load only the colors; the palette and its references are dropped.
  let loaded = loadThemeWithSource(path, vr)
  if loaded.isErr:
    return Result[ThemeColors, string].err(loaded.error)
  Result[ThemeColors, string].ok(loaded.get[0])

proc loadThemeFromToml*(path: string): Result[ThemeColors, string] =
  ## Backwards-compatible wrapper that discards validation errors.
  var vr = newValidationResult()
  loadThemeFromToml(path, vr)

const OldDarkColors = block:
  ## Colors dark.toml was created or shipped with that `DefaultColors` no longer
  ## has.
  var olds: seq[tuple[index: EditorColorPairIndex, isFg: bool, color: Rgb]]
  for index in StatusLineModeEntries[slmInactive]:
    for (fg, bg) in [("#61afef", "#ffffff"), ("#abb2bf", "#3e4452")]:
      olds.add (index, true, rgb(fg))
      olds.add (index, false, rgb(bg))
  olds.add (EditorColorPairIndex.currentFile, true, rgb("#ffffff"))
  olds.add (EditorColorPairIndex.file, true, rgb("#ffffff"))
  olds.add (EditorColorPairIndex.popupWinCurrentLine, true, rgb("#61afef"))
  olds.add (EditorColorPairIndex.popupWinCurrentLine, false, rgb("#000000"))
  olds.add (EditorColorPairIndex.parameter, true, rgb("#abb2bf"))
  # From the `pcLink` key
  olds.add (EditorColorPairIndex.filerSymlink, true, rgb("#008080"))
  olds.add (EditorColorPairIndex.filerSymlinkDir, true, rgb("#008080"))
  olds

const RemovedDarkKeys = [
  "inlineValue", "statusLineQuickRunMode", "statusLineQuickRunModeLabel",
  "statusLineQuickRunModeInactive",
] ## Keys dark.toml was created or shipped with that no longer exist.

proc isUneditedDarkTheme(
    colors: ThemeColors, source: ThemeSource, vr: ValidationResult
): bool =
  ## Whether every color a theme file sets is one that dark.toml came with, now
  ## or in an earlier version. What it leaves out is not the user's, but what
  ## was rejected, as `vr` tells, may be.
  for issue in vr.errors:
    if issue.kind != sikUnknownKey or
        issue.name notin RemovedDarkKeys.mapIt("Theme.Colors." & it):
      return false

  proc isSet(index: EditorColorPairIndex, isFg: bool): bool =
    if index notin (if isFg: source.omittedFg else: source.omittedBg):
      return true
    for kind in StatusLineModeColor:
      if index in StatusLineModeEntries[kind] and
          source.statusLineModes.hasKey((kind, isFg)):
        return true

  for index in EditorColorPairIndex:
    let (own, default) = (colors[index], DefaultColors[index])
    if own.italic != default.italic or own.bold != default.bold:
      return false
    if own.foreground != default.foreground and isSet(index, true) and
        (index, true, own.foreground.rgb) notin OldDarkColors:
      return false
    if own.background != default.background and isSet(index, false) and
        (index, false, own.background.rgb) notin OldDarkColors:
      return false
  true

proc defaultTheme*(): ThemeConfig =
  ## The theme of a config that names none: the built-in one, but the previous
  ## default file while it holds colors of the user's own, so that an update
  ## does not drop them.
  result = ThemeConfig(kind: tkDefault)
  let previous = expandTilde(PreviousThemePath)
  if fileExists(previous):
    var vr = newValidationResult()
    let loaded = loadThemeWithSource(previous, vr)
    if loaded.isErr or not isUneditedDarkTheme(loaded.get[0], loaded.get[1], vr):
      result = ThemeConfig(kind: tkConfig, path: PreviousThemePath)

proc resolved(theme: ThemeConfig): ThemeConfig =
  ## The theme the setting `theme` stands for.
  if theme == ThemeConfig(kind: tkConfig):
    defaultTheme()
  else:
    theme

proc loadThemeWithSource*(
    theme: ThemeConfig,
    configDir: string,
    vr: var ValidationResult,
    content = none(string),
): Result[(ThemeColors, ThemeSource), string] =
  ## Load theme colors and their palette references for `theme`. A
  ## `tkConfig` theme is loaded from `content`, the file's, if given; a
  ## relative path is taken from `configDir`.
  ## Invalid keys/values from user theme files are recorded in `vr`.
  ## Only `tkConfig` can have a palette; the other kinds return a source that
  ## only links the fallback colors.

  type Loaded = Result[(ThemeColors, ThemeSource), string]

  let
    theme = theme.resolved
    loaded =
      case theme.kind
      of tkDefault:
        Loaded.ok((OneDarkColors, ThemeSource().withFallbackLinks(OneDarkColors)))
      of tkConfig:
        let path = resolveThemePath(theme.path, configDir)
        if content.isSome:
          loadThemeText(path, content.get, vr)
        else:
          loadThemeWithSource(path, vr)
      of tkVscode:
        let vscode = loadVSCodeTheme()
        if vscode.isErr:
          Loaded.err(vscode.error)
        else:
          Loaded.ok((vscode.get, ThemeSource().withFallbackLinks(vscode.get)))
  if loaded.isErr:
    return loaded
  var colors = loaded.get[0]
  let explicit =
    if theme.kind == tkConfig:
      loaded.get[1].explicitEntries
    else:
      {}
  colors.adaptDiffTintsToBackground(explicit)
  return Loaded.ok((colors, loaded.get[1]))

proc loadThemeWithSource*(
    config: EditorConfig, vr: var ValidationResult
): Result[(ThemeColors, ThemeSource), string] =
  ## Load theme colors and their palette references based on config settings,
  ## as for an editor given its config: a relative path is taken from the
  ## config dir the search finds.
  loadThemeWithSource(config.theme, ConfigSources().configDir, vr)

proc loadTheme*(
    config: EditorConfig, vr: var ValidationResult
): Result[ThemeColors, string] =
  ## Load theme based on config settings, dropping the palette references.
  let loaded = loadThemeWithSource(config, vr)
  if loaded.isErr:
    return Result[ThemeColors, string].err(loaded.error)
  Result[ThemeColors, string].ok(loaded.get[0])

proc loadTheme*(config: EditorConfig): Result[ThemeColors, string] =
  ## Backwards-compatible wrapper that discards validation errors.
  var vr = newValidationResult()
  loadTheme(config, vr)

# Colors `themeColors` held when it was last loaded from or saved to the
# `tkConfig` theme file (after `adaptDiffTintsToBackground`). None when
# `themeColors` did not come from a file, so that a fallback to the defaults is
# never stamped over the user's theme file.
var themeFileColors*: Option[ThemeColors]

proc useColorMode*(mode: ColorMode) =
  ## Draw in `mode`, or in as many colors as the terminal has if that is fewer.
  ## Fewer than 24 bits draw the default theme in colors that stay apart in them.
  let
    requested =
      case mode
      of cm8color: cmk8color
      of cm16color: cmk16color
      of cm256color: cmk256color
      of cm24bit: cmk24bit
      of cmNone: cmkNone
    drawn = applyColorModeFallback(requested)
    standIn =
      case drawn
      of cmk24bit, cmkNone:
        none(ThemeStandIn)
      of cmk256color:
        some(ThemeStandIn(theme: OneDarkColors, drawn: OneDark256Colors))
      of cmk8color, cmk16color:
        # One Dark's backgrounds all turn black in these.
        some(ThemeStandIn(theme: OneDarkColors, drawn: DefaultColors))
  setColorMode(drawn, standIn)

# What the theme file holds as of the last load or save: the [Palette] table and
# the channels written by name or left out. Without a palette when the theme did
# not come from a theme file, so a save can never carry over another theme's
# palette; then it only leaves out the channels linked to their fallback.
var themeSource*: ThemeSource

proc themeColorsEdited*(): bool =
  ## True when the in-memory colors came from the theme file and differ from
  ## what was last loaded or saved.
  themeFileColors.isSome and themeColors != themeFileColors.get

# The theme in use, with the path of its file resolved: `tkConfig` without a
# path for the built-in default of a config that names none, whose colors can be
# saved, and `tkDefault` when the [Theme] setting did not load. A preview draws
# other colors without changing it. Global as the colors.
var themeInUse*: ThemeConfig = ThemeConfig(kind: tkDefault)

type ThemeSnapshot* = object
  ## The loaded theme as a whole, to put back after a temporary load.
  colors: ThemeColors
  fileColors: Option[ThemeColors]
  source: ThemeSource
  theme: ThemeConfig

proc snapshotTheme*(): ThemeSnapshot =
  ThemeSnapshot(
    colors: themeColors,
    fileColors: themeFileColors,
    source: themeSource,
    theme: themeInUse,
  )

proc restoreTheme*(snapshot: ThemeSnapshot) =
  ## Put back what `snapshotTheme` took, as a theme change.
  setThemeColors(snapshot.colors)
  themeFileColors = snapshot.fileColors
  themeSource = snapshot.source
  themeInUse = snapshot.theme

proc sharedStatusLineSource*(colors: ThemeColors): ThemeSource
proc sourceFor*(source: ThemeSource, colors: ThemeColors): ThemeSource

proc builtinThemeSource*(colors: ThemeColors): ThemeSource =
  ## How to write `colors`, which came from no theme file: status line colors
  ## all modes share as one key, and fallback colors linked.
  sharedStatusLineSource(colors).withFallbackLinks(colors).sourceFor(colors)

# Forward declaration: a missing default theme file is seeded through
# `writeThemeToml`, which is defined further down in the Serializers section.
proc writeThemeToml*(
  colors: ThemeColors, path: string, source = ThemeSource()
): Result[string, string]

proc useTheme(theme: ThemeConfig, colors: ThemeColors, source: ThemeSource) =
  ## Draw in `theme`, whose path is resolved.
  setThemeColors(colors)
  themeFileColors =
    if theme.kind == tkConfig:
      some(colors)
    else:
      none(ThemeColors)
  themeSource = source
  themeInUse = theme

proc useDefaultTheme() =
  ## Draw in the default theme, for one that did not load too: its colors are
  ## then not to be saved.
  initDefaultTheme()
  themeFileColors = none(ThemeColors)
  themeSource = ThemeSource().withFallbackLinks(OneDarkColors)
  themeInUse = ThemeConfig(kind: tkDefault)

proc canCreateTheme*(path: string): bool =
  ## Whether a missing theme file [Theme] `path` names may be created without
  ## an edit of its colors: only an absolute or `~` path inside a moe config
  ## dir. A relative path was taken from the cwd before, so a file where it
  ## points now would silently replace the theme it used to name.
  let expanded = expandTilde(path)
  expanded.isAbsolute and isThemePathAllowed(expanded)

proc seedsMissingTheme*(path: string): bool =
  ## Whether a missing theme file [Theme] `path` names is created with the dark
  ## theme's colors: only `dark.toml`, the default file before, in the themes
  ## directory of a moe config dir. Anywhere else they would pass for another
  ## theme.
  let expanded = expandTilde(path)
  expanded.isAbsolute and normalizedPath(expanded).parentDir in userThemesDirs() and
    expanded.extractFilename == PreviousThemePath.extractFilename

proc loadThemeSource*(
    setting: ThemeConfig,
    configDir: string,
    vr: var ValidationResult,
    reader: var SourceReader,
) =
  ## Read the `kind = "config"` file `setting` names into `reader.next.theme`,
  ## taking a relative path from `configDir`. One missing, emptied, unreadable
  ## or failing to load keeps the content in use for the same file: it is
  ## being written again or edited. A missing one a theme is seeded for is left
  ## to `useThemeSource`. The other kinds read nothing here.
  ## An unnamed one stays what it was taken for while the setting does.
  let theme =
    if reader.prior.themeSetting == some(setting) and reader.prior.resolvedTheme.isSome:
      reader.prior.resolvedTheme.get
    else:
      setting.resolved
  reader.next.theme = InUseFile()
  reader.next.themeSetting = some(setting)
  reader.next.resolvedTheme = some(theme)
  if theme.kind != tkConfig:
    return
  let path = resolveThemePath(theme.path, configDir)
  let (state, content) = reader.read(path, cfrTheme)
  let kept = reader.prior.theme
  let keeps = kept.path == path and kept.content.isSome
  var failure = ""
  case state
  of fsMissing:
    reader.next.theme =
      if keeps:
        kept
      else:
        InUseFile(path: path)
    if not keeps and not seedsMissingTheme(theme.path):
      vr.addError("Theme.path", theme.path, "existing theme file at " & path)
    return
  of fsUnreadable:
    failure = "Failed to read theme file: " & path
  of fsEmpty, fsContent:
    if state == fsEmpty and keeps:
      reader.next.theme = kept
      return
    var fileVr = newValidationResult()
    let loaded = loadThemeText(path, content.get, fileVr)
    vr.errors.add fileVr.errors
    if loaded.isOk:
      reader.next.theme = InUseFile(path: path, content: content)
      return
    failure = loaded.error
  vr.addLoadFailure("Theme.path", theme.path, failure)
  reader.next.theme =
    if keeps:
      kept
    else:
      InUseFile(path: path)

proc loadThemeInto*(
    sources: var ConfigSources, theme: ThemeConfig, vr: var ValidationResult
) =
  ## `loadThemeSource` for `sources` alone: the theme file it reads replaces
  ## the one in `sources`.
  var reader = initSourceReader(sources)
  loadThemeSource(theme, sources.configDir, vr, reader)
  sources.replaceRole(cfrTheme, reader.next)

proc isMissing(sources: ConfigSources, path: string): bool =
  let i = sources.find(path)
  i >= 0 and sources.files[i].stamp.state == fsMissing

proc awaitsSeed*(sources: ConfigSources, theme: ThemeConfig): bool =
  ## Whether the file of `theme`, read into `sources`, is missing with nothing
  ## in use to keep, and is one `useThemeSource` creates.
  let file = sources.theme
  file.content.isNone and file.path.len > 0 and seedsMissingTheme(theme.path) and
    sources.isMissing(file.path)

proc useThemeSource*(
    setting: ThemeConfig, sources: var ConfigSources, vr: var ValidationResult
) =
  ## Draw in the theme of `setting` from `sources` as `loadThemeSource` left
  ## it. The colors of a `kind = "config"` theme come from the content read,
  ## whose issues were reported then. A missing file a theme is seeded for is
  ## written with the dark theme here; the other kinds load here. Falls back to
  ## the default theme. A `setting` other than the one `sources` were loaded
  ## for is read here.
  if sources.themeSetting != some(setting):
    sources.loadThemeInto(setting, vr)
  let
    theme = sources.resolvedTheme.get(setting)
    configDir = sources.configDir
  case theme.kind
  of tkConfig:
    if sources.awaitsSeed(theme):
      let
        path = sources.theme.path
        written = writeThemeToml(DefaultColors, path, builtinThemeSource(DefaultColors))
      if written.isOk:
        sources.recordWrite(path, cfrTheme, written.get)
      else:
        vr.addLoadFailure("Theme.path", theme.path, written.error)
    if sources.theme.content.isSome:
      var reported = newValidationResult()
      let loaded =
        loadThemeWithSource(theme, configDir, reported, sources.theme.content)
      if loaded.isOk:
        useTheme(
          ThemeConfig(kind: tkConfig, path: sources.theme.path),
          loaded.get[0],
          loaded.get[1],
        )
        return
  of tkVscode:
    let loaded = loadThemeWithSource(theme, configDir, vr)
    if loaded.isOk:
      useTheme(theme, loaded.get[0], loaded.get[1])
      return
    vr.addLoadFailure("Theme.kind", "vscode", loaded.error)
  of tkDefault:
    useDefaultTheme()
    if setting.kind == tkConfig:
      # The default as not named: colors edited are saved, to a file of its own.
      themeFileColors = some(themeColors)
      themeSource = builtinThemeSource(themeColors)
      themeInUse = ThemeConfig(kind: tkConfig)
    return
  useDefaultTheme()

proc setTheme*(
    config: EditorConfig,
    sources: var ConfigSources,
    theme: ThemeConfig,
    vr: var ValidationResult,
): bool =
  ## Put `theme` in use, as `:theme` and the Config view do: the setting, the
  ## theme file read and watched, and the colors change together. False, with
  ## nothing changed, when it does not load cleanly.
  if theme.kind == tkVscode and config.theme.kind == tkVscode and
      theme.path != config.theme.path:
    # Only the path changes, which this kind does not use: not to be refused
    # when the VS Code theme does not load.
    sources.themeSetting = some(theme)
    sources.resolvedTheme = some(theme)
    config.theme = theme
    return true
  var next = sources
  var issues = newValidationResult()
  next.loadThemeInto(theme, issues)
  let before = snapshotTheme()
  useThemeSource(theme, next, issues)
  vr.errors.add issues.errors
  if issues.hasErrors:
    restoreTheme(before)
    return false
  sources = next
  config.theme = theme
  true

proc putThemeInUse*(
    sources: var ConfigSources, theme: ThemeConfig, vr: var ValidationResult
) =
  ## Read `theme` into `sources` and draw in it. It is the theme in use even
  ## when it fails to load, drawn in the default theme then.
  sources.loadThemeInto(theme, vr)
  useThemeSource(theme, sources, vr)

proc initTheme*(config: EditorConfig, vr: var ValidationResult) =
  ## Draw in `config.theme` as an editor given its config does: a relative
  ## path is taken from the config dir the search finds. Falls back to the
  ## default theme; issues are recorded in `vr`.
  var sources = ConfigSources()
  sources.putThemeInUse(config.theme, vr)

proc initTheme*(config: EditorConfig) =
  ## Backwards-compatible wrapper that discards validation errors.
  var vr = newValidationResult()
  initTheme(config, vr)

proc showTheme*(theme: ThemeConfig, configDir: string, vr: var ValidationResult): bool =
  ## Draw in `theme` as `setTheme` would, but never write a missing file nor
  ## touch the setting, `themeInUse` or its file: the colors shown count as
  ## from no file, so that no save writes them. False, with the theme
  ## unchanged, when the file does not load.
  let loaded = loadThemeWithSource(theme, configDir, vr)
  if loaded.isErr:
    return false
  setThemeColors(loaded.get[0])
  themeFileColors = none(ThemeColors)
  themeSource = loaded.get[1]
  true

# Serializers

proc appendThemeToml*(lines: var seq[string], cfg: ThemeConfig) =
  lines.add "[Theme]"
  lines.add "kind = " & toTomlString($cfg.kind)
  if cfg.path.len > 0:
    lines.add "path = " & toTomlString(cfg.path)
  lines.add ""

proc reloadedColors(colors: ThemeColors, source: ThemeSource): ThemeColors =
  ## What loading a file that leaves out `source`'s omitted channels would give.
  result = baseThemeColors(colors[EditorColorPairIndex.default])
  for index in EditorColorPairIndex:
    if index notin source.omittedFg:
      result[index].foreground = colors[index].foreground
    if index notin source.omittedBg:
      result[index].background = colors[index].background
  result.applyStatusLineColors(
    source.statusLineModes, source.omittedFg, source.omittedBg
  )
  result.applyColorFallback(source.omittedFg, source.omittedBg)
  result.adaptDiffTintsToBackground(source.explicitEntries)

proc sourceFor*(source: ThemeSource, colors: ThemeColors): ThemeSource =
  ## The part of `source` that still describes `colors`: names whose palette
  ## entry holds the color, and omitted channels that would load back as they are.
  ## Entries whose italic or bold would not load back become explicit.
  result = source
  result.refs.clear()
  for channel, name in source.refs:
    let color =
      if channel.isFg:
        colors[channel.index].foreground
      else:
        colors[channel.index].background
    if name in source.palette and source.palette[name] == color.rgb:
      result.refs[channel] = name

  for index in EditorColorPairIndex:
    if colors[index].italic != colors.fallbackItalic(index):
      result.explicitItalic.incl index
    if colors[index].bold != colors.fallbackBold(index):
      result.explicitBold.incl index

  # Writing one channel can change what another would load as (the color and
  # Inactive fallbacks and the diff tints), so repeat until nothing more is
  # needed.
  while true:
    let reloaded = reloadedColors(colors, result)
    var changedFg, changedBg: set[EditorColorPairIndex]
    for index in EditorColorPairIndex:
      if index in result.omittedFg and
          reloaded[index].foreground != colors[index].foreground:
        changedFg.incl index
      if index in result.omittedBg and
          reloaded[index].background != colors[index].background:
        changedBg.incl index
    if changedFg == {} and changedBg == {}:
      break
    result.omittedFg = result.omittedFg - changedFg
    result.omittedBg = result.omittedBg - changedBg

proc sharedStatusLineSource*(colors: ThemeColors): ThemeSource =
  ## A source that writes what all modes of a status line color have in common
  ## as one key.
  for kind in StatusLineModeColor:
    let entries = StatusLineModeEntries[kind]
    for isFg in [true, false]:
      var values: seq[ThemeColor]
      for index in entries:
        let color =
          if isFg:
            colors[index].foreground
          else:
            colors[index].background
        if color notin values:
          values.add color
      if values.len != 1:
        continue
      result.statusLineModes[(kind, isFg)] = SharedColor(color: values[0])
      if isFg:
        result.omittedFg = result.omittedFg + entries
      else:
        result.omittedBg = result.omittedBg + entries

proc themeChannelToTomlValue(
    color: ThemeColor, channel: ThemeChannel, source: ThemeSource
): string =
  ## The name in `source` for the channel, or else the color itself.
  if channel in source.refs:
    return toTomlString(source.refs[channel])
  themeColorToTomlValue(color)

proc mustWriteInPlace(path: string): bool =
  ## True when renaming a new file over `path` would break a link or take the
  ## file from its owner.
  let target = classifyTarget(path)
  result = target.isSymlink or target.linkCount > 1
  when defined(posix):
    result = result or target.uid != geteuid()

proc writeThemeInPlace(path, content: string): Result[void, string] =
  ## Overwrite `path`, whose content `<path>.bac` holds, and put that content
  ## back when the write fails.
  try:
    writeFile(path, content)
    Result[void, string].ok()
  except CatchableError as e:
    var msg = "Failed to write theme file: " & e.msg
    try:
      copyFile(path & ".bac", path)
    except CatchableError:
      msg.add "; the previous content is in " & path & ".bac"
    Result[void, string].err(msg)

proc writeThemeToml*(
    colors: ThemeColors, path: string, source = ThemeSource()
): Result[string, string] =
  ## Save theme colors to a TOML file. With a `source`, its [Palette] is
  ## written first (in file order, unused names included), its `statusLineMode*`
  ## keys are written as they were, the channels the
  ## file wrote by name stay names while the palette still holds the color, and
  ## the ones it left out stay out while they would load as the same color.
  ## The content written.
  let source = source.sourceFor(colors)
  var lines: seq[string] = @[]

  lines.add "# Theme color configuration"
  lines.add "# Color format: \"#RRGGBB\" (hex) or \"termDefault\" (terminal default color)"
  lines.add "# \"termDefault\" can be used for both foreground and background."
  lines.add "# Define named colors under [Palette] and reuse them as fg/bg values."
  lines.add "# Add \"italic = true\" to an entry to draw its text in italics."
  lines.add "# Add \"bold = true\" to an entry to draw its text in bold."
  lines.add "# Examples:"
  lines.add "#   foreground = \"termDefault\"  # Use terminal's default foreground color"
  lines.add "#   background = \"termDefault\"  # Use terminal's default background color"
  lines.add ""

  if source.palette.len > 0:
    lines.add "[Palette]"
    for name, color in source.palette:
      lines.add name & " = " & themeColorToTomlValue(ThemeColor(rgb: color))
    lines.add ""

  lines.add "[Colors]"
  lines.add ""

  # Write default foreground/background
  lines.add "foreground = " &
    themeChannelToTomlValue(
      colors[EditorColorPairIndex.default].foreground,
      (index: EditorColorPairIndex.default, isFg: true),
      source,
    )
  lines.add "background = " &
    themeChannelToTomlValue(
      colors[EditorColorPairIndex.default].background,
      (index: EditorColorPairIndex.default, isFg: false),
      source,
    )
  lines.add ""

  # The keys shared by all modes, as far as the theme has them
  for kind in StatusLineModeColor:
    var channels: seq[string]
    for (isFg, side) in [(true, "fg"), (false, "bg")]:
      let channel: StatusLineModeChannel = (kind, isFg)
      if channel in source.statusLineModes:
        let shared = source.statusLineModes[channel]
        let value =
          if shared.name.len > 0:
            toTomlString(shared.name)
          else:
            themeColorToTomlValue(shared.color)
        channels.add side & " = " & value
    if channels.len > 0:
      lines.add $kind & " = { " & channels.join(", ") & " }"
  if source.statusLineModes.len > 0:
    lines.add ""

  # Write all other color pairs as inline tables: `key = { fg = "...", bg = "..." }`.
  # Bg-only entries emit only `bg`.
  for index in EditorColorPairIndex:
    if index == EditorColorPairIndex.default:
      continue

    var channels: seq[string]
    if index notin ColorBgOnlyEntries and index notin source.omittedFg:
      channels.add "fg = " &
        themeChannelToTomlValue(
          colors[index].foreground, (index: index, isFg: true), source
        )
    if index notin source.omittedBg:
      channels.add "bg = " &
        themeChannelToTomlValue(
          colors[index].background, (index: index, isFg: false), source
        )
    if index in source.explicitItalic:
      channels.add "italic = " & $colors[index].italic
    if index in source.explicitBold:
      channels.add "bold = " & $colors[index].bold
    if channels.len > 0:
      lines.add toTomlColorKey(index) & " = { " & channels.join(", ") & " }"

  lines.add ""

  # Ensure directory exists
  let expandedPath = path.expandTilde
  let dir = parentDir(expandedPath)
  if dir.len > 0 and not dirExists(dir):
    try:
      createDir(dir)
    except CatchableError as e:
      return Result[string, string].err("Failed to create directory: " & e.msg)

  let content = lines.join("\n")

  # A dangling symlink: create its target, which `writeAtomic` refuses to do.
  if symlinkExists(expandedPath) and not fileExists(expandedPath):
    try:
      writeFile(expandedPath, content)
      return Result[string, string].ok(content)
    except CatchableError as e:
      return Result[string, string].err("Failed to write theme file: " & e.msg)

  if fileExists(expandedPath):
    # The rename in `writeAtomic` needs no write access to the file itself, so
    # check that first. Opening for append changes nothing.
    var f: File
    if not open(f, expandedPath, fmAppend):
      return Result[string, string].err(
        "Failed to write theme file: cannot open for writing: " & expandedPath
      )
    close(f)

    # Backup existing file
    try:
      copyFile(expandedPath, expandedPath & ".bac")
    except CatchableError as e:
      return Result[string, string].err("Failed to backup theme file: " & e.msg)

    # The `.bac` file already is the backup of an in-place write; `writeAtomic`
    # would make another.
    if mustWriteInPlace(expandedPath):
      let inPlace = writeThemeInPlace(expandedPath, content)
      if inPlace.isErr:
        return Result[string, string].err(inPlace.error)
      return Result[string, string].ok(content)

  # A failed write must not leave a partial theme: a later save skips
  # unchanged colors and would not repair it.
  let written = writeAtomic(expandedPath, content, wpOverwrite)
  if written.isErr:
    return Result[string, string].err(
      "Failed to write theme file: " & written.error & ": " & expandedPath
    )
  Result[string, string].ok(content)

proc saveThemeToToml*(
    colors: ThemeColors, path: string, source = ThemeSource()
): Result[void, string] =
  ## `writeThemeToml`, dropping the content.
  let written = writeThemeToml(colors, path, source)
  if written.isErr:
    return Result[void, string].err(written.error)
  Result[void, string].ok()
