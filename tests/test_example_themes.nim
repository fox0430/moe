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

import std/[unittest, os, algorithm, math, sequtils]

import pkg/[results, parsetoml]

import ../src/moepkg/[config_loader, theme]
import ../src/moepkg/color {.all.}

const ExampleThemesDir = currentSourcePath().parentDir / ".." / "example" / "themes"

proc missingColors(colors: TomlTableRef): seq[string] =
  ## Theme keys whose omission leaves a color at the bundled dark default.
  ## Leaving out a `#000000` default bg is fine (it takes `background`), as
  ## is leaving out the fg of a bg-only or terminal-default-fg entry, and a
  ## picker key, which takes the popup's.
  for key in ["foreground", "background"]:
    if not colors.hasKey(key):
      result.add key

  for index in EditorColorPairIndex:
    if index == EditorColorPairIndex.default or
        PickerColorFallbacks.anyIt(it[0] == index):
      continue

    let
      key = toTomlColorKey(index)
      default = DefaultColors[index]
      needsFg =
        index notin ColorBgOnlyEntries and not default.foreground.rgb.isTermDefaultColor
      needsBg = default.background.rgb != rgb("#000000")

    for (side, needed) in [("fg", needsFg), ("bg", needsBg)]:
      var keys = @[key]
      for kind in StatusLineModeColor:
        if index in StatusLineModeEntries[kind]:
          keys.add $kind
      let isSet = keys.anyIt(
        colors.hasKey(it) and colors[it].kind == TomlValueKind.Table and
          colors[it].getTable.hasKey(side)
      )
      if needed and not isSet:
        result.add key & "." & side

proc colorsOutsidePalette(toml: TomlValueRef): seq[string] =
  ## `[Colors]` values that are neither a `[Palette]` name nor "termDefault".
  let palette = toml["Palette"].getTable

  proc isOutside(color: TomlValueRef): bool =
    color.getStr != "termDefault" and not palette.hasKey(color.getStr)

  for key, value in toml["Colors"].getTable:
    if value.kind == TomlValueKind.Table:
      for side in ["fg", "bg"]:
        if value.getTable.hasKey(side) and value[side].isOutside:
          result.add key & "." & side
    elif value.isOutside:
      result.add key

suite "example/themes/*.toml":
  test "Bundled themes exist":
    for name in [
      "dark.toml", "light.toml", "vivid.toml", "one_dark.toml", "one_dark_256.toml"
    ]:
      check fileExists(ExampleThemesDir / name)

  for path in toSeq(walkFiles(ExampleThemesDir / "*.toml")).sorted:
    let name = path.extractFilename

    test name & ": Parse without errors":
      var vr = newValidationResult()
      let loadResult = loadThemeFromToml(path, vr)
      if loadResult.isErr:
        echo "  Parse error: ", loadResult.error
      check loadResult.isOk

    test name & ": No validation errors":
      var vr = newValidationResult()
      let loadResult = loadThemeFromToml(path, vr)
      require loadResult.isOk

      if vr.errors.len > 0:
        for e in vr.errors:
          echo "  Validation error: ", e.toMessage
      check vr.errors.len == 0

    test name & ": Sets every color":
      let toml = parseFile(path)
      require toml.hasKey("Colors") and toml["Colors"].kind == TomlValueKind.Table

      let missing = missingColors(toml["Colors"].getTable)
      if missing.len > 0:
        echo "  Missing: ", missing
      check missing.len == 0

    test name & ": Keeps its colors in the palette":
      let toml = parseFile(path)
      if not toml.hasKey("Palette"):
        skip()
      else:
        let outside = colorsOutsidePalette(toml)
        if outside.len > 0:
          echo "  Outside the palette: ", outside
        check outside.len == 0

proc previewHides(colors: ThemeColors): seq[EditorColorPairIndex] =
  ## Syntax entries whose fg is the picker preview's bg, so the preview of a
  ## file would draw them invisible.
  let bg = colors[EditorColorPairIndex.pickerPreview].background.rgb
  for index in EditorColorPairIndex.keyword .. EditorColorPairIndex.property:
    if index != EditorColorPairIndex.whitespace and colors[index].foreground.rgb == bg:
      result.add index

suite "picker preview background":
  test "shows every syntax color of the bundled themes":
    for path in walkFiles(ExampleThemesDir / "*.toml"):
      checkpoint path
      let loaded = loadThemeFromToml(path)
      require loaded.isOk
      check loaded.get.previewHides.len == 0

  test "shows every syntax color of the built-in themes":
    check DefaultColors.previewHides.len == 0
    check LightColors.previewHides.len == 0
    check OneDarkColors.previewHides.len == 0
    check OneDark256Colors.previewHides.len == 0

proc sameFgAndBg(colors: ThemeColors): seq[EditorColorPairIndex] =
  ## Entries that draw text in the color of its own background.
  for index in EditorColorPairIndex:
    let pair = colors[index]
    if index notin ColorBgOnlyEntries + {EditorColorPairIndex.scrollBarThumb} and
        not pair.foreground.rgb.isTermDefaultColor and
        pair.foreground.rgb == pair.background.rgb:
      result.add index

const
  Tints = {
    EditorColorPairIndex.snippetTabStop, EditorColorPairIndex.selectArea,
    EditorColorPairIndex.gitConflict, EditorColorPairIndex.gitConflictOurs,
    EditorColorPairIndex.gitConflictBase, EditorColorPairIndex.gitConflictTheirs,
    EditorColorPairIndex.diffViewerAddedLineBg,
    EditorColorPairIndex.diffViewerDeletedLineBg, EditorColorPairIndex.currentLineBg,
    EditorColorPairIndex.currentColumnBg,
  } ## Backgrounds put behind text that keeps its syntax color.
  Marks = {
    EditorColorPairIndex.gitConflictMarker, EditorColorPairIndex.diffViewerAddedWord,
    EditorColorPairIndex.diffViewerDeletedWord, EditorColorPairIndex.configModeEditMode,
    EditorColorPairIndex.diffViewerFiller, EditorColorPairIndex.tempMessageBorder,
    EditorColorPairIndex.notificationPopupInfo,
    EditorColorPairIndex.notificationPopupWarning,
    EditorColorPairIndex.notificationPopupError,
  } ## Backgrounds that tell their text from the rest.

proc luminance(color: Rgb): float =
  ## As WCAG defines it.
  proc linear(channel: int): float =
    let c = channel / 255
    if c <= 0.03928:
      c / 12.92
    else:
      pow((c + 0.055) / 1.055, 2.4)

  0.2126 * color.red.int.linear + 0.7152 * color.green.int.linear +
    0.0722 * color.blue.int.linear

proc contrast(a, b: ThemeColor): float =
  let (x, y) = (a.rgb.luminance, b.rgb.luminance)
  (max(x, y) + 0.05) / (min(x, y) + 0.05)

suite "changed words in the diff viewer":
  for path in toSeq(walkFiles(ExampleThemesDir / "*.toml")).sorted:
    test path.extractFilename & ": readable and apart from their line":
      # Drawn in the default text color.
      let loaded = loadThemeFromToml(path)
      require loaded.isOk
      let colors = loaded.get
      for (word, line) in {
        EditorColorPairIndex.diffViewerAddedWord:
          EditorColorPairIndex.diffViewerAddedLineBg,
        EditorColorPairIndex.diffViewerDeletedWord:
          EditorColorPairIndex.diffViewerDeletedLineBg,
      }:
        checkpoint $word
        check contrast(
          colors[EditorColorPairIndex.default].foreground, colors[word].background
        ) >= 3
        check colors[word].background.rgb != colors[line].background.rgb

suite "a yank's color":
  template checkYank(colors: ThemeColors) =
    # A template, as a failed check in a proc leaves the test [OK].
    let
      yank = colors[EditorColorPairIndex.yankHighlight]
      search = colors[EditorColorPairIndex.searchResult].background.rgb
      bg = yank.background.rgb
    check contrast(yank.foreground, yank.background) >= 4
    for other in [search, colors[EditorColorPairIndex.default].background.rgb]:
      check bg != other
      check rgbTo256Color(bg.red, bg.green, bg.blue) !=
        rgbTo256Color(other.red, other.green, other.blue)
      check rgbTo16Color(bg.red, bg.green, bg.blue) !=
        rgbTo16Color(other.red, other.green, other.blue)

  for path in toSeq(walkFiles(ExampleThemesDir / "*.toml")).sorted:
    test path.extractFilename & ": apart from a search match and the editor":
      let loaded = loadThemeFromToml(path)
      require loaded.isOk
      checkYank(loaded.get)

suite "the default theme's colors stay apart":
  for (name, colors) in [
    ("One Dark", OneDarkColors), ("One Dark 256", OneDark256Colors)
  ]:
    test name & ": no text in the color of its background":
      check colors.sameFgAndBg.len == 0

    test name & ": syntax colors are readable on tints":
      # Comments have about 2.5 on One Dark's own background.
      for tint in Tints:
        for index in EditorColorPairIndex.keyword .. EditorColorPairIndex.property:
          if index != EditorColorPairIndex.whitespace:
            checkpoint $tint & " " & $index
            check contrast(colors[index].foreground, colors[tint].background) >= 1.9

    test name & ": text drawn over the syntax colors is readable":
      let marker = colors[EditorColorPairIndex.gitConflictMarker]
      check contrast(marker.foreground, marker.background) >= 4

    test name & ": the selected row of a list stands out":
      for (row, list) in {
        EditorColorPairIndex.popupWinCurrentLine: EditorColorPairIndex.popupWindow,
        EditorColorPairIndex.popupWindowMatchSel: EditorColorPairIndex.popupWindow,
        EditorColorPairIndex.configModePopupSelected:
          EditorColorPairIndex.configModePopupBg,
        EditorColorPairIndex.viewerSelectedLine: EditorColorPairIndex.default,
      }:
        checkpoint $row
        check contrast(colors[row].background, colors[list].background) >= 1.5
        check contrast(colors[row].foreground, colors[row].background) >= 4
      # The detail is drawn on the selected row's background too.
      check contrast(
        colors[EditorColorPairIndex.popupWindowDetail].foreground,
        colors[EditorColorPairIndex.popupWinCurrentLine].background,
      ) >= 3

    test name & ": tints and marks differ from the editor's background":
      for index in Tints + Marks:
        checkpoint $index
        check colors[index].background.rgb !=
          colors[EditorColorPairIndex.default].background.rgb

    test name & ": added and deleted differ in the diff viewer":
      for (added, deleted) in {
        EditorColorPairIndex.diffViewerAddedLineBg:
          EditorColorPairIndex.diffViewerDeletedLineBg,
        EditorColorPairIndex.diffViewerAddedWord:
          EditorColorPairIndex.diffViewerDeletedWord,
      }:
        check colors[added].background.rgb != colors[deleted].background.rgb

    test name & ": added and deleted lines of a diff file are green and red":
      for (line, sign) in {
        EditorColorPairIndex.diffViewerAddedLine:
          EditorColorPairIndex.sidebarGitAddedSign,
        EditorColorPairIndex.diffViewerDeletedLine:
          EditorColorPairIndex.sidebarGitDeletedSign,
      }:
        check colors[line].foreground.rgb == colors[sign].foreground.rgb

    test name & ": the current line shows in a Markdown code block":
      for index in [
        EditorColorPairIndex.currentLineBg, EditorColorPairIndex.currentColumnBg,
        EditorColorPairIndex.default,
      ]:
        check colors[EditorColorPairIndex.markdownCodeBlock].background.rgb !=
          colors[index].background.rgb

    test name & ": no italics":
      for index in EditorColorPairIndex:
        check not colors[index].italic

suite "example/themes/light.toml as the bundled light theme":
  test "loads to LightColors":
    var vr = newValidationResult()
    let loaded = loadThemeFromToml(ExampleThemesDir / "light.toml", vr)
    require loaded.isOk
    check vr.errors.len == 0
    for index in EditorColorPairIndex:
      checkpoint $index
      check loaded.get[index] == LightColors[index]

suite "example/themes: the default theme's colors and those standing in for them":
  for (name, colors) in [
    ("one_dark.toml", OneDarkColors),
    ("one_dark_256.toml", OneDark256Colors),
    ("dark.toml", DefaultColors),
  ]:
    test name & " loads to the built-in colors":
      var vr = newValidationResult()
      let loaded = loadThemeFromToml(ExampleThemesDir / name, vr)
      require loaded.isOk
      check vr.errors.len == 0
      for index in EditorColorPairIndex:
        checkpoint $index
        check loaded.get[index] == colors[index]
