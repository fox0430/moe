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

## The Config view reads every value from EditorConfig (or the theme) when it
## shows or changes one, so a change made elsewhere is never written back over.

import std/[unittest, os, strutils]

import
  ../src/moepkg/[
    editor, config, config_loader, config_mode, color, types, key_bindings,
    setting_options, editor_config_reload, handler,
  ]
import ../src/moepkg/command_handlers/[handler_result, result_processor, config_handler]

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  newEditor(config, newValidationResult())

proc showColors(e: Editor) =
  ## As if the theme were drawn from a file, so that its colors are listed.
  e.config.theme =
    ThemeConfig(kind: tkConfig, path: getTempDir() / "moe_config_live_theme.toml")
  themeInUse = e.config.theme

proc run(e: Editor, r: HandlerResult) =
  discard e.processResult(r, e.activeBuffer())

proc openConfig(e: Editor): EditorWindow =
  e.run(HandlerResult(kind: hrConfig))
  result = e.activeWindow
  require result.modeState.kind == mskConfig

proc state(win: EditorWindow): ConfigModeState =
  win.modeState.config

proc select(s: ConfigModeState, section, name: string): int =
  for i, item in s.items:
    if item.section == section and item.displayName == name:
      s.selectedIndex = i
      return i
  raiseAssert section & "." & name & " not listed"

proc press(e: Editor, win: EditorWindow, key: SpecialKey) =
  discard handleConfigModeKey(
    win.state, e.state, 20, KeyCombo(isSpecial: true, special: key, modifiers: {})
  )

proc type(e: Editor, win: EditorWindow, c: string): ConfigModeResult =
  handleConfigModeKey(
    win.state, e.state, 20, KeyCombo(isSpecial: false, char: c, modifiers: {})
  )

proc shown(s: ConfigModeState, index: int): string =
  formatItemForDisplay(s.items[index], s.config, 80)

suite "Config view - values changed elsewhere":
  test ":set while Config is open is not written back over":
    let e = createTestEditor()
    let win = e.openConfig()
    let idx = win.state.select("Standard", "tabStop")
    e.config.standard.tabStop = 2

    e.run(HandlerResult(kind: hrSetIntOption, intOption: isoTabStop, intValue: 8))

    check win.state.shown(idx).endsWith(" : 8")
    e.press(win, skRight)
    check e.config.standard.tabStop == 9

  test "a reload while Config is open is not written back over":
    let e = createTestEditor()
    let win = e.openConfig()
    let idx = win.state.select("Standard", "tabStop")
    e.config.standard.tabStop = 2
    let reloaded = newEditorConfig()
    reloaded.theme.kind = tkDefault
    reloaded.standard.tabStop = 8

    e.applyConfigSettings(reloaded)

    check win.state.shown(idx).endsWith(" : 8")
    e.press(win, skRight)
    check e.config.standard.tabStop == 9

  test "the edit field starts from the current value":
    let e = createTestEditor()
    let win = e.openConfig()
    discard win.state.select("Standard", "tabStop")
    e.run(HandlerResult(kind: hrSetIntOption, intOption: isoTabStop, intValue: 8))

    win.state.startEdit()

    check win.state.editBuffer == "8"

  test "the enum popup starts from the current value":
    let e = createTestEditor()
    let win = e.openConfig()
    let idx = win.state.select("Standard", "colorMode")
    let options = win.state.items[idx].enumOptions
    let other =
      options[(options.find($e.config.standard.colorMode) + 1) mod options.len]
    e.config.standard.colorMode = parseEnum[ColorMode](other)

    win.state.openEnumPopup()

    check options[win.state.enumPopupIndex] == other

  test "two copies of the view see each other's changes":
    let e = createTestEditor()
    let left = e.openConfig()
    e.run(HandlerResult(kind: hrVSplit))
    let right = e.activeWindow
    require right != left
    require right.modeState.kind == mskConfig
    require right.state != left.state
    let idx = left.state.select("Standard", "tabStop")
    discard right.state.select("Standard", "tabStop")
    e.config.standard.tabStop = 2

    e.press(left, skRight)
    e.press(left, skRight)
    check e.config.standard.tabStop == 4
    check right.state.shown(idx).endsWith(" : 4")

    e.press(right, skRight)
    check e.config.standard.tabStop == 5
    check left.state.shown(idx).endsWith(" : 5")

  test "a theme color shows the theme's current value":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    let idx = win.state.select("Theme Colors", "keyword.fg")

    var colors = themeColors
    colors[EditorColorPairIndex.keyword].foreground = ThemeColor(rgb: rgb("#123456"))
    setThemeColors(colors)

    check win.state.shown(idx).endsWith(" : #123456")
    win.state.startEdit()
    check win.state.editBuffer == "#123456"

  test "a live top-level color edit refreshes the entries the theme leaves out":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    let idx = win.state.select("Theme Colors", "default.fg")

    var colors = themeColors
    colors[EditorColorPairIndex.default].foreground = ThemeColor(rgb: rgb("#777777"))
    colors[EditorColorPairIndex.file].foreground = ThemeColor(rgb: rgb("#777777"))
    setThemeColors(colors)
    themeSource = ThemeSource(
      omittedFg: {EditorColorPairIndex.file}, omittedBg: {EditorColorPairIndex.file}
    )

    setColorValue(win.state, idx, "#999999")

    check themeColors[EditorColorPairIndex.default].foreground.rgb == rgb("#999999")
    check themeColors[EditorColorPairIndex.file].foreground.rgb == rgb("#999999")
    check EditorColorPairIndex.file in themeSource.omittedFg
    check EditorColorPairIndex.file in themeSource.omittedBg

  test "a color confirmed as it was still follows its fallback":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    themeSource = ThemeSource(omittedFg: {EditorColorPairIndex.file}, omittedBg: {})
    let
      kept = colorValueString(EditorColorPairIndex.file, true)
      before = themeColors
    themeFileColors = some(before)

    setColorValue(win.state, win.state.select("Theme Colors", "file.fg"), kept)
    check themeColors == before
    check EditorColorPairIndex.file in themeSource.omittedFg
    check not themeColorsEdited()

    setColorValue(win.state, win.state.select("Theme Colors", "default.fg"), "#999999")
    check colorValueString(EditorColorPairIndex.file, true) == "#999999"

suite "Config view - rows shown or hidden by a change elsewhere":
  test "a key refreshes the rows and keeps the selection on its row":
    let e = createTestEditor()
    let win = e.openConfig()
    let last = win.state.items.high
    win.state.selectedIndex = last
    for item in win.state.items:
      check item.section != "Theme Colors"

    e.showColors()
    e.press(win, skDown)

    let selected = win.state.items[win.state.selectedIndex]
    check selected.section == "Theme Colors"
    check win.state.selectedIndex == last + 1

  test "an edit is dropped when its row is hidden":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    discard win.state.select("Theme Colors", "keyword.fg")
    win.state.startEdit()
    require win.state.isEditing

    e.config.theme.kind = tkDefault
    discard win.state.refreshItems()

    check not win.state.isEditing
    check win.state.selectedIndex in 0 .. win.state.items.high

  test "a key meant for a dropped edit does not reach the list":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    discard win.state.select("Theme Colors", "keyword.fg")
    win.state.startEdit()
    require win.state.isEditing

    e.config.theme.kind = tkDefault
    let r = e.type(win, ":")

    check r.kind == cmrHandled
    check not win.state.isEditing
    check e.type(win, ":").kind == cmrEnterCommand

  test "a frame that drops an edit reports it and leaves the next key alone":
    let e = createTestEditor()
    e.showColors()
    let win = e.openConfig()
    discard win.state.select("Theme Colors", "keyword.fg")
    win.state.startEdit()
    require win.state.isEditing

    e.config.theme.kind = tkDefault
    # The frame path has no key of its own to swallow, so it only reports.
    discard win.state.refreshItems(e.state)
    check not win.state.isEditing
    check e.state.statusMessage == "Setting disappeared; the edit was cancelled"
    check e.type(win, ":").kind == cmrEnterCommand

  test "the search anchor stays on its row":
    let e = createTestEditor()
    let win = e.openConfig()
    let anchor = win.state.select("Theme", "path")
    # A row before it that the refresh drops.
    win.state.items.insert(ConfigItem(kind: cvkSection, displayName: "gone"), 0)
    win.state.searchStartIndex = anchor + 1

    discard win.state.refreshItems()

    check win.state.searchStartIndex == anchor

proc themeFileEditor(path: string): Editor =
  ## An editor whose theme file sets keyword.fg to #5fd7ff.
  writeFile(path, "[Colors]\nkeyword = { fg = \"#5fd7ff\" }\n")
  let config = newEditorConfig()
  config.theme.kind = tkConfig
  config.theme.path = path
  newEditor(config, newValidationResult())

proc editColor(win: EditorWindow, e: Editor, name, value: string) =
  discard win.state.select("Theme Colors", name)
  win.state.startEdit()
  win.state.editBuffer = value
  require win.state.confirmEdit(e.state)

proc keywordFg(): ThemeColor =
  themeColors[EditorColorPairIndex.keyword].foreground

suite "Config view - unsaved theme colors":
  let themePath = getTempDir() / "moe_config_unsaved_colors.toml"

  teardown:
    removeFile(themePath)

  test "a change to another value keeps them":
    let e = themeFileEditor(themePath)
    let win = e.openConfig()
    win.editColor(e, "keyword.fg", "#ff0000")
    discard win.state.select("Standard", "number")
    let number = e.config.standard.number

    discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skRight, modifiers: {}))

    check e.config.standard.number != number
    check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "leaving the view keeps them":
    let e = themeFileEditor(themePath)
    let win = e.openConfig()
    win.editColor(e, "keyword.fg", "#ff0000")
    discard win.state.select("Standard", "number")
    e.press(win, skRight)
    require win.state.pendingApply

    e.run(HandlerResult(kind: hrConfigQuit))

    check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))
