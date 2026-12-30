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
from ../src/moepkg/completion import popupSelectedDetailStyle
from ../src/moepkg/command_completion import cmdPopupDescSelectedStyle
from ../src/moepkg/celina_backend import ColorValue, Style, `==`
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

suite "example/themes/light.toml as the bundled light theme":
  test "loads to LightColors":
    var vr = newValidationResult()
    let loaded = loadThemeFromToml(ExampleThemesDir / "light.toml", vr)
    require loaded.isOk
    check vr.errors.len == 0
    for index in EditorColorPairIndex:
      checkpoint $index
      check loaded.get[index] == LightColors[index]

suite "the light theme's colors are readable":
  # LightColors is light.toml, as the suite above checks.
  const TextColors =
    {EditorColorPairIndex.keyword .. EditorColorPairIndex.unresolvedReference} -
    {EditorColorPairIndex.whitespace, EditorColorPairIndex.markdownCodeBlock}

  test "syntax colors on the editor's background":
    let bg = LightColors[EditorColorPairIndex.default].background
    for index in TextColors:
      checkpoint $index
      check contrast(LightColors[index].foreground, bg) >= 3

  test "syntax colors on tints":
    for tint in Tints:
      for index in TextColors:
        checkpoint $tint & " " & $index
        check contrast(LightColors[index].foreground, LightColors[tint].background) >=
          1.9

  test "diagnostics, which recolor the text they cover, and signs":
    for index in [
      EditorColorPairIndex.syntaxCheckInfo, EditorColorPairIndex.syntaxCheckHint,
      EditorColorPairIndex.syntaxCheckWarn, EditorColorPairIndex.syntaxCheckErr,
      EditorColorPairIndex.sidebarSyntaxCheckInfoSign,
      EditorColorPairIndex.sidebarSyntaxCheckHintSign,
      EditorColorPairIndex.sidebarSyntaxCheckWarnSign,
      EditorColorPairIndex.sidebarSyntaxCheckErrSign,
      EditorColorPairIndex.sidebarGitAddedSign,
      EditorColorPairIndex.sidebarGitChangedSign,
      EditorColorPairIndex.sidebarGitDeletedSign, EditorColorPairIndex.warnMessage,
    ]:
      checkpoint $index
      check contrast(LightColors[index].foreground, LightColors[index].background) >= 3

  test "rows of the filer, the buffer manager and the recent files":
    for index in [
      EditorColorPairIndex.filerDirectory, EditorColorPairIndex.filerSymlink,
      EditorColorPairIndex.filerSymlinkDir, EditorColorPairIndex.filerHiddenFile,
      EditorColorPairIndex.filerExecutable, EditorColorPairIndex.bufferManagerActive,
      EditorColorPairIndex.bufferManagerModified,
      EditorColorPairIndex.recentFileMissing, EditorColorPairIndex.viewerEmptyMessage,
    ]:
      checkpoint $index
      check contrast(LightColors[index].foreground, LightColors[index].background) >= 3

  test "info, hint and warning differ from every syntax color":
    for diagnostic in [
      EditorColorPairIndex.syntaxCheckInfo, EditorColorPairIndex.syntaxCheckHint,
      EditorColorPairIndex.syntaxCheckWarn,
    ]:
      for index in TextColors:
        checkpoint $diagnostic & " " & $index
        check LightColors[diagnostic].foreground != LightColors[index].foreground

  test "tabs, the mode label and the popup":
    for index in [
      EditorColorPairIndex.tab, EditorColorPairIndex.currentTab,
      EditorColorPairIndex.statusLineNormalModeLabel, EditorColorPairIndex.popupWindow,
      EditorColorPairIndex.popupWinCurrentLine, EditorColorPairIndex.popupWindowDetail,
      EditorColorPairIndex.popupWindowMatch, EditorColorPairIndex.popupWindowMatchSel,
      EditorColorPairIndex.popupWindowScrollBar,
    ]:
      checkpoint $index
      check contrast(LightColors[index].foreground, LightColors[index].background) >= 3
    # Details are on the selected row too.
    check contrast(
      LightColors[EditorColorPairIndex.popupWindowDetail].foreground,
      LightColors[EditorColorPairIndex.popupWinCurrentLine].background,
    ) >= 3

suite "example/themes in 8 and 16 colors":
  setup:
    let (savedMode, savedColors) = (globalColorMode, themeColors)

  teardown:
    setColorMode(savedMode)
    setThemeColors(savedColors)

  proc ansi(color: ThemeColor): ColorValue =
    color.rgb.toColorValue

  const TextEntries =
    {EditorColorPairIndex.low .. EditorColorPairIndex.high} - NoTextEntries -
    {EditorColorPairIndex.indentationLine}

  for path in walkFiles(ExampleThemesDir / "*.toml"):
    let
      name = path.extractFilename
      theme = loadThemeFromToml(path).get

    test name & ": tints show":
      for mode in [cmk16color, cmk8color]:
        setColorMode(mode)
        setThemeColors(theme)
        for group in TintGroups:
          let surface = group.surface
          for index in group.tints:
            if theme[index].background == theme[surface].background:
              continue
            checkpoint $mode & " " & $index
            check getThemeColor(index).background.ansi !=
              getThemeColor(surface).background.ansi

    test name & ": text is readable, and hidden only by the theme":
      for mode in [cmk16color, cmk8color]:
        setColorMode(mode)
        setThemeColors(theme)
        for index in TextEntries:
          checkpoint $mode & " " & $index
          if theme[index].foreground == theme[index].background:
            check getThemeColor(index).hidesText or
              theme[index].foreground.rgb.isTermDefaultColor
          else:
            check getThemeColor(index).canBeReadable

    test name & ": text is readable on the selection":
      for mode in [cmk16color, cmk8color]:
        setColorMode(mode)
        setThemeColors(theme)
        for tint in [
          EditorColorPairIndex.selectArea, EditorColorPairIndex.snippetTabStop,
          EditorColorPairIndex.pickerPreviewLine,
        ]:
          for index in EditorColorPairIndex.keyword ..
              EditorColorPairIndex.unresolvedReference:
            if getThemeColor(index).hidesText:
              continue
            let style = index.onTint(getThemeStyle(tint))
            checkpoint $mode & " " & $tint & " " & $index
            check canBeReadable(style.fg, style.bg)

    test name & ": text of another entry is readable on the row it is drawn on":
      for mode in [cmk16color, cmk8color]:
        setColorMode(mode)
        setThemeColors(theme)
        for style in [popupSelectedDetailStyle(), cmdPopupDescSelectedStyle()]:
          checkpoint $mode
          check style.bg == getThemeStyle(EditorColorPairIndex.popupWinCurrentLine).bg
          check canBeReadable(style.fg, style.bg)

    test name & ": a highlight shows over any line background":
      for mode in [cmk16color, cmk8color]:
        setColorMode(mode)
        setThemeColors(theme)
        let editorBg = getThemeStyle(EditorColorPairIndex.default).bg
        for index in TextTints:
          let tint = getThemeStyle(index)
          if tint.bg == editorBg:
            continue
          for under in EditorColorPairIndex:
            let
              underBg = getThemeStyle(under).bg
              style = tint.shownOver(underBg)
            checkpoint $mode & " " & $index & " " & $under
            check style.bg notin [underBg, editorBg]
            if tint.bg != underBg:
              check style == tint

    test name & ": as it is in more colors":
      for mode in [cmk256color, cmk24bit]:
        setColorMode(mode)
        setThemeColors(theme)
        check drawnThemeColors() == theme

suite "colors in 8 and 16 colors":
  setup:
    let (savedMode, savedColors) = (globalColorMode, themeColors)

  teardown:
    setColorMode(savedMode)
    setThemeColors(savedColors)

  test "AnsiColors are drawn as their index":
    globalColorMode = cmk16color
    for i, color in AnsiColors:
      check color.rgb.toColorValue.indexed256.int == i

  test "a pale selection keeps its hue, apart from a yank":
    var colors = LightColors
    colors[EditorColorPairIndex.selectArea].background.rgb = rgb("#add6ff")
    setColorMode(cmk16color)
    setThemeColors(colors)
    check getThemeColor(EditorColorPairIndex.selectArea).background.rgb == rgb(
      "#00ffff"
    )
    colors[EditorColorPairIndex.yankHighlight].background.rgb = rgb("#00e0e0")
    setThemeColors(colors)
    check getThemeStyle(EditorColorPairIndex.selectArea).bg notin [
      getThemeStyle(EditorColorPairIndex.yankHighlight).bg,
      getThemeStyle(EditorColorPairIndex.default).bg,
    ]

  test "red and blue text stays so on black in 8 colors":
    var colors = LightColors
    colors[EditorColorPairIndex.default].background.rgb = rgb("#000000")
    for index in [EditorColorPairIndex.keyword, EditorColorPairIndex.stringLit]:
      colors[index].background.rgb = rgb("#000000")
    colors[EditorColorPairIndex.keyword].foreground.rgb = rgb("#cd0000")
    colors[EditorColorPairIndex.stringLit].foreground.rgb = rgb("#0000ee")
    setColorMode(cmk8color)
    setThemeColors(colors)
    check getThemeStyle(EditorColorPairIndex.keyword).fg.indexed256 == 1
    check getThemeStyle(EditorColorPairIndex.stringLit).fg.indexed256 == 4

  test "readable colors stay, and unreadable ones keep their hue":
    var colors = LightColors
    colors[EditorColorPairIndex.keyword].foreground.rgb = rgb("#aa3300")
    colors[EditorColorPairIndex.stringLit].foreground.rgb = rgb("#ffee00")
    setColorMode(cmk16color)
    setThemeColors(colors)
    check getThemeColor(EditorColorPairIndex.keyword) ==
      colors[EditorColorPairIndex.keyword]
    check getThemeColor(EditorColorPairIndex.stringLit).foreground.rgb == rgb("#808000")
    check themeColors == colors

  test "grey text on a light background stays apart from black text":
    var colors = LightColors
    colors[EditorColorPairIndex.default].foreground.rgb = rgb("#000000")
    colors[EditorColorPairIndex.comment].foreground.rgb = rgb("#808080")
    for index in [EditorColorPairIndex.default, EditorColorPairIndex.comment]:
      colors[index].background.rgb = rgb("#ffffff")
    setColorMode(cmk16color)
    setThemeColors(colors)
    check getThemeStyle(EditorColorPairIndex.comment).fg.indexed256 == 8
    check getThemeStyle(EditorColorPairIndex.default).fg.indexed256 == 0

  test "the terminal's default background is left alone":
    var colors = LightColors
    for index in EditorColorPairIndex:
      if colors[index].background.rgb == rgb("#ffffff"):
        colors[index].background = DefaultBackgroundColor
    setColorMode(cmk16color)
    setThemeColors(colors)
    check getThemeColor(EditorColorPairIndex.keyword) ==
      colors[EditorColorPairIndex.keyword]

  proc drawnIn(mode: ColorModeKind, colors: ThemeColors) =
    setColorMode(mode)
    setThemeColors(colors)

  test "text on a background changed is readable whatever blue the host draws":
    let theme = loadThemeFromToml(ExampleThemesDir / "visual_studio_light.toml").get
    for mode in [cmk16color, cmk8color]:
      drawnIn(mode, theme)
      for index in TextTints - NoTextEntries:
        let style = getThemeStyle(index)
        checkpoint $mode & " " & $index
        if theme[index].background != getThemeColor(index).background:
          check isSurelyReadable(style.fg, style.bg)
    drawnIn(cmk8color, theme)
    let word = getThemeStyle(EditorColorPairIndex.currentWord)
    check (word.fg.indexed256, word.bg.indexed256) == (7'u8, 4'u8)

  test "text moved to a dark blue background turns white, not black":
    var colors = LightColors
    colors[EditorColorPairIndex.keyword].foreground.rgb = rgb("#2020ff")
    colors[EditorColorPairIndex.keyword].background.rgb = rgb("#0000aa")
    drawnIn(cmk16color, colors)
    check getThemeStyle(EditorColorPairIndex.keyword).fg.indexed256 == 15

  test "text the theme hides stays hidden on another background":
    var colors = LightColors
    colors[EditorColorPairIndex.default].background.rgb = rgb("#282c34")
    colors[EditorColorPairIndex.comment].foreground.rgb = rgb("#282c34")
    colors[EditorColorPairIndex.comment].background.rgb = rgb("#282c34")
    for lineBg in ["#31353f", "#0000ff"]:
      colors[EditorColorPairIndex.currentLineBg].background.rgb = rgb(lineBg)
      drawnIn(cmk16color, colors)
      let
        bg = getThemeStyle(EditorColorPairIndex.currentLineBg).bg
        style = EditorColorPairIndex.comment.onTint(Style(bg: bg))
      check style.bg == bg
      check style.fg == bg

  test "a selected row is not drawn in the color of a search match":
    var colors = LightColors
    colors[EditorColorPairIndex.default].background.rgb = rgb("#282c34")
    colors[EditorColorPairIndex.searchResult].background.rgb = rgb("#264f78")
    const Rows =
      [EditorColorPairIndex.viewerSelectedLine, EditorColorPairIndex.currentFile]
    for index in Rows:
      colors[index].background.rgb = rgb("#2c313c")
    drawnIn(cmk16color, colors)
    for index in Rows:
      check getThemeStyle(index).bg notin [
        getThemeStyle(EditorColorPairIndex.searchResult).bg,
        getThemeStyle(EditorColorPairIndex.default).bg,
      ]

  test "a match in the picker's preview is not drawn in the editor's color":
    var colors = LightColors
    colors[EditorColorPairIndex.default].background.rgb = rgb("#404040")
    colors[EditorColorPairIndex.pickerPreview].background.rgb = rgb("#202020")
    # Drawn as the preview's surface, and as the editor's.
    for bg in ["#303030", "#484848"]:
      colors[EditorColorPairIndex.pickerPreviewMatch].background.rgb = rgb(bg)
      drawnIn(cmk16color, colors)
      check getThemeStyle(EditorColorPairIndex.pickerPreviewMatch).bg notin [
        getThemeStyle(EditorColorPairIndex.default).bg,
        getThemeStyle(EditorColorPairIndex.pickerPreview).bg,
      ]

  test "text keeps its hue on another background if a shade is readable there":
    globalColorMode = cmk16color
    proc ansi(index: int): ColorValue =
      AnsiColors[index].rgb.toColorValue

    let style = Style(fg: ansi(2), bg: ansi(0))
    check style.onBg(ansi(8)).fg == ansi(10)
    check Style(fg: ansi(10), bg: ansi(0)).onBg(ansi(15)).fg == ansi(2)

  test "a highlight moved off a line takes no close shade of the line's color":
    let magenta = rgb("#ff00ff")
    var colors = LightColors
    colors[EditorColorPairIndex.default].background.rgb = rgb("#000000")
    colors[EditorColorPairIndex.searchResult].background.rgb = magenta
    drawnIn(cmk16color, colors)
    let shown =
      getThemeStyle(EditorColorPairIndex.searchResult).shownOver(magenta.toColorValue)
    check shown.bg notin
      [magenta.toColorValue, rgb("#800080").toColorValue, rgb("#000000").toColorValue]

  test "hidden text does not turn up on the terminal's default background":
    globalColorMode = cmk16color
    let hidden = rgb("#282c34").toColorValue
    let style =
      Style(fg: hidden, bg: hidden).onBg(DefaultBackgroundColor.rgb.toColorValue, true)
    check style.fg == hidden

  test "text falls back to black or white, not to the terminal's default color":
    globalColorMode = cmk16color
    let
      yellow = rgb("#ffff00").toColorValue
      white = rgb("#ffffff").toColorValue
      tint = Style(fg: DefaultBackgroundColor.rgb.toColorValue, bg: white)
      style = Style(fg: yellow, bg: rgb("#000000").toColorValue).onTint(tint)
    check style.fg != tint.fg
    check isSurelyReadable(style.fg, white)

  test "bluish grey text is readable on black whatever blue the host draws":
    let theme = loadThemeFromToml(ExampleThemesDir / "dark.toml").get
    drawnIn(cmk8color, theme)
    for index in [EditorColorPairIndex.comment, EditorColorPairIndex.lineNum]:
      let style = getThemeStyle(index)
      checkpoint $index
      check isSurelyReadable(style.fg, style.bg)

  test "only the theme's own colors hide text, not those they are drawn in":
    var colors = LightColors
    for index in [EditorColorPairIndex.default, EditorColorPairIndex.comment]:
      colors[index].background.rgb = rgb("#000000")
    colors[EditorColorPairIndex.comment].foreground.rgb = rgb("#101010")
    drawnIn(cmk16color, colors)
    check not EditorColorPairIndex.comment.hidesText
    colors[EditorColorPairIndex.comment].foreground.rgb = rgb("#000000")
    drawnIn(cmk16color, colors)
    check EditorColorPairIndex.comment.hidesText
