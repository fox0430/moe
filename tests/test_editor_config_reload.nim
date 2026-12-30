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

## Tests for editor_config_reload.nim

import
  std/[unittest, os, json, math, monotimes, times, strutils, sequtils, tables, hashes]

import pkg/[parsetoml, results]

import
  ../src/moepkg/
    [editor, config, config_loader, editor_config_reload, lsp_integration, types]
import ../src/moepkg/color {.all.}
import ../src/moepkg/config_loader/merge
import ../src/moepkg/types/editor_types
import ../src/moepkg/[config_dir, config_sources, key_bindings, registers]
import ../src/moepkg/command_handlers/[config_ops, theme_preview]
import ../src/moepkg/[config_mode, handler, theme]
import config_test_helper, vim_like_test_helper

when defined(posix):
  import std/posix
when defined(linux):
  import ../src/moepkg/config_loader/write_or_restore
when defined(moe.matter) or defined(features.moe.matter):
  import ../src/moepkg/syntax/[matter_backend, tokenizer]
  import matter_test_grammars

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc pastMonoTime(ms: int64): MonoTime =
  getMonoTime() - initDuration(milliseconds = ms)

proc editConfigFile(e: Editor) =
  ## As if moerc.toml was edited since the last check, without changing
  ## what it sets.
  for file in e.state.timing.configSources.files:
    if file.role == cfrConfig and file.stamp.exists:
      writeFile(file.path, readFile(file.path) & "\n")

proc configFilePath(e: Editor): string =
  e.state.timing.configSources.configFilePath

proc stampOf(e: Editor, path: string): config_sources.FileStamp =
  let i = e.state.timing.configSources.find(path)
  require i >= 0
  e.state.timing.configSources.files[i].stamp

proc pickTheme(e: Editor, path: string) =
  ## As `:theme` picks the theme at `path`.
  var vr = newValidationResult()
  require e.config.setTheme(
    e.state.timing.configSources, ThemeConfig(kind: tkConfig, path: path), vr
  )

proc putTheme(e: Editor, theme: ThemeConfig): ValidationResult =
  ## As a reload or the Config view puts `theme` in use, loading or not.
  result = newValidationResult()
  e.config.theme = theme
  e.state.timing.configSources.putThemeInUse(theme, result)

proc checkConfigNow(e: Editor) =
  e.state.timing.lastConfigCheck = pastMonoTime(3000)
  e.state.statusMessage = ""
  e.maybeReloadConfig()

proc writeTheme(path, keywordFg: string) =
  writeFile(path, "[Colors]\nkeyword = { fg = \"" & keywordFg & "\" }\n")

proc keywordFg(): ThemeColor =
  themeColors[EditorColorPairIndex.keyword].foreground

proc hasNormalMapping(e: Editor, lhs: string): bool =
  e.keyBindingRegistry.runtimeMappings[EditorMode.Normal].anyIt(
    it.triggerKeys == parseKeyString(lhs)
  )

proc press(e: Editor, spec: string) =
  for key in keysOf(spec):
    discard e.handleKeyCombo(key)

suite "editor_config_reload - applyConfigSettings":
  test "updates search settings":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.standard.ignorecase = false
    newConfig.standard.smartcase = false
    newConfig.standard.incrementalSearch = false
    e.applyConfigSettings(newConfig)
    check e.state.input.search.ignorecase == false
    check e.state.input.search.smartcase == false
    check e.state.input.search.incsearch == false

  test "updates the leader, for the mappings defined from then on":
    let e = createTestEditor()
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "<leader>a", "save") ==
      ""
    var newConfig = newEditorConfig()
    newConfig.standard.leader = "Space"
    e.applyConfigSettings(newConfig)
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "<leader>b", "save") ==
      ""
    check e.keyBindingRegistry.listRuntimeMappings(EditorMode.Normal) ==
      @["\\a -> save", "<Space>b -> save"]

  test "updates the git diff refresh interval":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.git.updateInterval = 4321
    e.applyConfigSettings(newConfig)
    check e.state.timing.gitDiffUpdateInterval == 4321

  test "updates the clipboard tool":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.clipboard.enable = true
    newConfig.clipboard.tool = cbtWlClipboard
    e.applyConfigSettings(newConfig)
    check e.state.registers.clipboardTool == some(cbtWlClipboard)

  test "drops the clipboard tool when clipboard is disabled":
    let e = createTestEditor()
    e.state.registers.setClipboardTool(cbtXsel)
    var newConfig = newEditorConfig()
    newConfig.clipboard.enable = false
    newConfig.clipboard.tool = cbtXsel
    e.applyConfigSettings(newConfig)
    check e.state.registers.clipboardTool.isNone

  test "applies highlight config to all buffers":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.highlight.reservedWord = @["FIXME"]
    e.applyConfigSettings(newConfig)
    for buf in e.buffers:
      check buf.reservedWords.len == 1
      check buf.reservedWords[0].word == "FIXME"

  test "updates the notification popup settings":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.notification.popupTimeoutMs = 500
    newConfig.notification.popupMaxVisible = 3
    newConfig.notification.popupPosition = "topLeft"
    e.applyConfigSettings(newConfig)
    check e.state.notificationPopup.timeoutMs == 500
    check e.state.notificationPopup.maxVisible == 3
    check e.state.notificationPopup.position == nppTopLeft

  test "stores the new config in state":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.standard.number = false
    e.applyConfigSettings(newConfig)
    check e.config.standard.number == false

  test "enabling forced Insert mode leaves Normal mode":
    let e = createTestEditor()
    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction
    let newConfig = newEditorConfig()
    newConfig.standard.forceInsertMode = true

    e.applyConfigSettings(newConfig)

    check e.state.mode == EditorMode.Insert

  test "enabling forced Insert mode preserves an active overlay":
    let e = createTestEditor()
    e.state.enterCommandOverlay()
    let newConfig = newEditorConfig()
    newConfig.standard.forceInsertMode = true

    e.applyConfigSettings(newConfig)

    check e.state.mode == EditorMode.Normal
    check e.state.isCommandOverlay
    check not e.activeBuffer.inTransaction

  test "disables LSP servers at runtime":
    let e = createTestEditor()
    e.lsp.setEnabled(true)
    var newConfig = newEditorConfig()
    newConfig.lsp.enable = false
    e.applyConfigSettings(newConfig)
    check e.lsp.isEnabled() == false

  test "reloads the theme when [Theme] changes":
    let path = getTempDir() / "moe_reload_theme_change.toml"
    writeTheme(path, "#ff0000")
    let e = createTestEditor()
    let newConfig = newEditorConfig()
    newConfig.theme.kind = tkConfig
    newConfig.theme.path = path

    e.applyConfigSettings(newConfig)
    removeFile(path)

    check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "reloads the theme when [Theme] is changed in place":
    let path = getTempDir() / "moe_reload_theme_in_place.toml"
    writeTheme(path, "#ff0000")
    let e = createTestEditor()
    e.config.theme.kind = tkConfig
    e.config.theme.path = path

    e.applyConfigSettings(e.config)
    removeFile(path)

    check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

suite "editor_config_reload - maybeReloadConfig":
  test "is a no-op when liveReloadOfConf is disabled":
    var config = newEditorConfig()
    config.standard.liveReloadOfConf = false
    config.theme.kind = tkDefault
    let vr = newValidationResult()
    let e = newEditor(config, vr)
    e.state.timing.lastConfigCheck = pastMonoTime(5000)
    e.maybeReloadConfig()
    check e.state.statusMessage != "Configuration reloaded"

  test "is a no-op during the debounce window":
    let e = createTestEditor()
    e.config.standard.liveReloadOfConf = true
    let lastCheck = getMonoTime()
    e.state.timing.lastConfigCheck = lastCheck
    e.maybeReloadConfig()
    check e.state.timing.lastConfigCheck == lastCheck
    check e.state.statusMessage != "Configuration reloaded"

  test "reloads the config when the file is modified":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", "[Standard]\nnumber = false\n")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      let vr = newValidationResult()
      let e = newEditor(config, vr)
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()
      e.maybeReloadConfig()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number == false
      e.state.statusMessage = ""
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.maybeReloadConfig()
      check e.state.statusMessage != "Configuration reloaded"

  test "rereads the theme file even when [Theme] is unchanged":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let themePath = tmpDir / "theme.toml"
      writeTheme(themePath, "#5fd7ff")
      writeFile(
        configDir / "moerc.toml",
        "[Theme]\nkind = \"config\"\npath = \"" & themePath & "\"\n",
      )
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkConfig
      config.theme.path = themePath
      let e = newEditor(config, newValidationResult())
      writeTheme(themePath, "#ff0000")
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()

      e.maybeReloadConfig()

      require e.state.statusMessage == "Configuration reloaded"
      require e.config.theme.path == themePath
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "says why the theme failed to load":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      # No VS Code under the temporary HOME.
      writeFile(configDir / "moerc.toml", "[Theme]\nkind = \"vscode\"\n")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()

      e.maybeReloadConfig()

      let lines = e.state.statusMessage.split('\n')
      require lines.len == 2
      check lines[0] == "Configuration reloaded"
      check lines[1].startsWith("Config error: Theme.kind = 'vscode': ")
      check "no VS Code" in lines[1]

  test "reports errors in the config file itself":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", "[Standard]\nnoSuchKey = true\n")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      let e = newEditor(config, newValidationResult())
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()

      e.maybeReloadConfig()

      let lines = e.state.statusMessage.split('\n')
      require lines.len == 2
      check lines[0] == "Configuration reloaded"
      check lines[1].startsWith("Config error: ")
      check "noSuchKey" in lines[1]

  test "says it reloaded a config that only has deprecated keys":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", "[StatusLine]\nmerge = true\n")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      let e = newEditor(config, newValidationResult())
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()

      e.maybeReloadConfig()

      let lines = e.state.statusMessage.split('\n')
      require lines.len == 2
      check lines[0] == "Configuration reloaded"
      check lines[1].startsWith("Config notice: Deprecated key 'StatusLine.merge'")

  test "reports a file it cannot parse once, not on every check":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", "[Standard\n")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      let e = newEditor(config, newValidationResult())
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.editConfigFile()

      e.maybeReloadConfig()

      # Not reloaded, and where the file breaks is shown in full.
      check e.state.statusMessage.startsWith("Config error: config: Failed to parse")
      check "moerc.toml(" in e.state.statusMessage
      e.state.statusMessage = ""
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.maybeReloadConfig()
      check e.state.statusMessage == ""

  test "rereads the VS Code theme when moerc.toml changes":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      # No VS Code under the temporary HOME, so each read says so.
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"vscode\"\n",
      )
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkVscode
      let e = newEditor(config, newValidationResult())
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\ntabStop = 4\n\n[Theme]\nkind = \"vscode\"\n",
      )

      e.checkConfigNow()

      require e.config.standard.tabStop == 4
      let lines = e.state.statusMessage.split('\n')
      require lines.len == 2
      check lines[1].startsWith("Config error: Theme.kind = 'vscode': ")

suite "editor_config_reload - colorMode fallback":
  test "keeps the configured colorMode on a terminal with fewer colors":
    let
      savedCapability = cachedTerminalCapability
      savedMode = globalColorMode
    defer:
      cachedTerminalCapability = savedCapability
      globalColorMode = savedMode
    cachedTerminalCapability = some(cmk256color)

    let config = newEditorConfig()
    config.theme.kind = tkDefault
    config.standard.colorMode = cm24bit
    let e = newEditor(config, newValidationResult())
    check globalColorMode == cmk256color
    check e.config.standard.colorMode == cm24bit

    let path = getTempDir() / "moe_test_color_mode_fallback.toml"
    defer:
      removeFile(path)
    check saveConfigToToml(e.config, path).isOk
    check "colorMode = \"24bit\"" in readFile(path)

    e.applyConfigSettings(e.config)
    check globalColorMode == cmk256color
    check e.config.standard.colorMode == cm24bit

suite "editor_config_reload - default theme without 24-bit color":
  setup:
    let
      savedCapability = cachedTerminalCapability
      savedMode = globalColorMode
      savedTheme = snapshotTheme()
    cachedTerminalCapability = some(cmk256color)

  teardown:
    cachedTerminalCapability = some(cmk24bit)
    useColorMode(cm24bit)
    cachedTerminalCapability = savedCapability
    globalColorMode = savedMode
    restoreTheme(savedTheme)

  proc editorWith(mode: ColorMode, theme = ThemeConfig(kind: tkDefault)): Editor =
    let config = newEditorConfig()
    config.standard.colorMode = mode
    config.theme = theme
    newEditor(config, newValidationResult())

  proc keywordRow(view: ConfigModeState): int =
    ## The row of `keyword.fg`.
    for i, item in view.items:
      if item.kind == cvkColor and item.colorIndex == EditorColorPairIndex.keyword and
          item.colorIsFg:
        return i
    raiseAssert "no keyword.fg row"

  test "24bit draws its 256-color version":
    for mode in [cm24bit, cm256color]:
      discard editorWith(mode)
      check globalColorMode == cmk256color
      check drawnThemeColors() == OneDark256Colors

  test "8 and 16 colors draw the dark theme":
    for (capability, mode) in {
      cmk16color: cm24bit, cmk8color: cm24bit, cmk256color: cm16color
    }:
      cachedTerminalCapability = some(capability)
      discard editorWith(mode)
      checkpoint $capability & " " & $mode
      check drawnThemeColors() == DefaultColors
      check themeColors == OneDarkColors
      let lineNum = getThemeStyle(EditorColorPairIndex.lineNum)
      check lineNum.fg != lineNum.bg
      if globalColorMode == cmk16color:
        for index in [
          EditorColorPairIndex.selectArea, EditorColorPairIndex.currentLineBg
        ]:
          check getThemeStyle(index).bg != getThemeStyle(EditorColorPairIndex.default).bg

  test "A terminal with 24-bit color keeps it":
    cachedTerminalCapability = some(cmk24bit)
    discard editorWith(cm24bit)
    check globalColorMode == cmk24bit
    check drawnThemeColors() == OneDarkColors

  test "colorMode = none keeps it":
    discard editorWith(cmNone)
    check drawnThemeColors() == OneDarkColors

  test "Follows a change of colorMode":
    let e = editorWith(cm24bit)
    for (mode, colors) in {
      cm16color: DefaultColors, cm24bit: OneDark256Colors, cmNone: OneDarkColors
    }:
      let config = newEditorConfig()
      config[] = e.config[]
      config.standard.colorMode = mode
      e.applyConfigSettings(config)
      checkpoint $mode
      check drawnThemeColors() == colors

  test "A theme file of other colors is drawn as it is":
    withTempHome(tmpDir):
      let path = tmpDir / ".config" / "moe" / "themes" / "mine.toml"
      createDir(path.parentDir)
      writeTheme(path, "#123456")
      discard editorWith(cm24bit, ThemeConfig(kind: tkConfig, path: path))
      check drawnThemeColors()[EditorColorPairIndex.keyword].foreground.rgb ==
        rgb("#123456")

  test "The 256-color theme picked by name survives a change of colorMode":
    withTempHome(tmpDir):
      let path = tmpDir / ".config" / "moe" / "themes" / "one_dark_256.toml"
      createDir(path.parentDir)
      check saveThemeToToml(OneDark256Colors, path).isOk
      let e = editorWith(cm24bit, ThemeConfig(kind: tkConfig, path: path))
      check drawnThemeColors() == OneDark256Colors
      e.config.standard.colorMode = cm16color
      e.applyConfigSettings(e.config)
      check themeColors == OneDark256Colors
      # Its selection would be drawn in the editor's black.
      check getThemeStyle(EditorColorPairIndex.selectArea).bg !=
        getThemeStyle(EditorColorPairIndex.default).bg

  test "The settings saved stay the default theme's":
    withTempHome(tmpDir):
      let
        configPath = tmpDir / ".config" / "moe" / "moerc.toml"
        e = editorWith(cm24bit, newEditorConfig().theme)
      check drawnThemeColors() == OneDark256Colors
      check saveConfigToToml(e.config, configPath).isOk
      check "colorMode = \"24bit\"" in readFile(configPath)
      check e.config.theme == newEditorConfig().theme
      check not dirExists(tmpDir / ".config" / "moe" / "themes")
      check drawnThemeColors() == OneDark256Colors

  test "Leaving a theme preview draws it again":
    discard editorWith(cm24bit)
    let before = snapshotTheme()
    setThemeColors(LightColors)
    restoreTheme(before)
    check drawnThemeColors() == OneDark256Colors
    useColorMode(cmNone)
    check drawnThemeColors() == OneDarkColors

  test "A change of colorMode during a theme preview still lets it be left":
    withTempHome(tmpDir):
      let path = tmpDir / ".config" / "moe" / "themes" / "mine.toml"
      createDir(path.parentDir)
      writeTheme(path, "#123456")
      let
        e = editorWith(cmNone, ThemeConfig(kind: tkConfig, path: path))
        before = themeColors
      e.press(":theme default")
      check drawnThemeColors() == OneDarkColors

      let config = newEditorConfig()
      config[] = e.config[]
      config.standard.colorMode = cm24bit
      e.applyConfigSettings(config)
      check drawnThemeColors() == OneDark256Colors

      e.press("<Esc>")
      check themeColors == before
      check drawnThemeColors() == before

  test "The Config view edits the theme's own colors, not those drawn":
    withTempHome(tmpDir):
      let
        e = editorWith(cm24bit, newEditorConfig().theme)
        view = newConfigModeState(e.config)
        row = view.keywordRow
        before = themeGeneration()
      check colorValueString(EditorColorPairIndex.keyword, true) == "#c678dd"

      # Confirmed as it was.
      view.setColorValue(row, "#c678dd")
      check themeGeneration() == before
      check drawnThemeColors() == OneDark256Colors

      # Set back to what it was.
      view.setColorValue(row, "#123456")
      var edited = OneDark256Colors
      edited[EditorColorPairIndex.keyword].foreground = ThemeColor(rgb: rgb("#123456"))
      check drawnThemeColors() == edited
      view.setColorValue(row, "#c678dd")
      check themeColors == OneDarkColors
      check drawnThemeColors() == OneDark256Colors

  test "A color edited in the Config view is saved over the default theme":
    withTempHome(tmpDir):
      let
        configPath = tmpDir / ".config" / "moe" / "moerc.toml"
        themePath = tmpDir / ".config" / "moe" / "themes" / "one_dark.toml"
        e = editorWith(cm24bit, newEditorConfig().theme)
        view = newConfigModeState(e.config)
      view.setColorValue(view.keywordRow, "#123456")

      var expected = OneDarkColors
      expected[EditorColorPairIndex.keyword].foreground =
        ThemeColor(rgb: rgb("#123456"))
      check themeColors == expected
      check saveConfigToToml(e.config, configPath).isOk
      check loadThemeFromToml(themePath).get == expected

  test "A color edited keeps the backgrounds apart in 16 colors":
    cachedTerminalCapability = some(cmk16color)
    withTempHome(tmpDir):
      let
        e = editorWith(cm24bit, newEditorConfig().theme)
        view = newConfigModeState(e.config)
      view.setColorValue(view.keywordRow, "#ff0000")
      check getThemeColor(EditorColorPairIndex.keyword).foreground.rgb == rgb("#ff0000")
      for index in [EditorColorPairIndex.selectArea, EditorColorPairIndex.currentLineBg]:
        check getThemeStyle(index).bg != getThemeStyle(EditorColorPairIndex.default).bg

  test "One side of a color edited never hides its text":
    for capability in [cmk16color, cmk8color]:
      cachedTerminalCapability = some(capability)
      discard editorWith(cm24bit)
      for (index, isFg, color) in [
        (EditorColorPairIndex.statusLineNormalModeLabel, true, "#ffffff"),
        (EditorColorPairIndex.viewerSelectedLine, false, "#1e2127"),
        (EditorColorPairIndex.selectArea, true, "#ff0000"),
      ]:
        checkpoint $capability & " " & $index
        var colors = OneDarkColors
        if isFg:
          colors[index].foreground = ThemeColor(rgb: rgb(color))
        else:
          colors[index].background = ThemeColor(rgb: rgb(color))
        setThemeColors(colors)
        let style = getThemeStyle(index)
        check style.fg != style.bg
        if isFg:
          check getThemeColor(index).foreground.rgb == rgb(color)
        else:
          check getThemeColor(index).background.rgb == rgb(color)

      # Text that shows keeps the background standing in.
      check getThemeColor(EditorColorPairIndex.selectArea).background ==
        DefaultColors[EditorColorPairIndex.selectArea].background

      # The terminal's default colors do not hide each other.
      var colors = OneDarkColors
      colors[EditorColorPairIndex.documentHighlightRead].background =
        DefaultBackgroundColor
      setThemeColors(colors)
      check getThemeColor(EditorColorPairIndex.documentHighlightRead).foreground ==
        DefaultForegroundColor

  test "One side of a color edited never makes its text hard to read":
    # Dark on light in One Dark, light on dark in what stands in, or the reverse.
    const Yellow = "#e5c07b"
    for (capability, index, isFg, color) in [
      (cmk256color, EditorColorPairIndex.gitConflictMarker, false, Yellow),
      (cmk16color, EditorColorPairIndex.gitConflictMarker, false, Yellow),
      (cmk16color, EditorColorPairIndex.searchResult, false, Yellow),
      (cmk16color, EditorColorPairIndex.gitConflictMarker, true, "#21252c"),
    ]:
      checkpoint $capability & " " & $index
      cachedTerminalCapability = some(capability)
      discard editorWith(cm24bit)
      var colors = OneDarkColors
      if isFg:
        colors[index].foreground = ThemeColor(rgb: rgb(color))
      else:
        colors[index].background = ThemeColor(rgb: rgb(color))
      setThemeColors(colors)
      check getThemeColor(index).foreground == colors[index].foreground
      check getThemeColor(index).background == colors[index].background

  test "A foreground edited keeps a background that stands out":
    # One Dark's own backgrounds are the editor's black in these modes.
    for (capability, index, color, keepsFg) in [
      (cmk16color, EditorColorPairIndex.selectArea, "#0000ff", true),
      (cmk16color, EditorColorPairIndex.selectArea, "#3d59a1", true),
      (cmk16color, EditorColorPairIndex.snippetTabStop, "#0000ff", true),
      (cmk16color, EditorColorPairIndex.currentFile, "#ffffff", false),
      (cmk16color, EditorColorPairIndex.statusLineNormalMode, "#abb2c0", false),
      (cmk8color, EditorColorPairIndex.viewerSelectedLine, "#ffffff", false),
    ]:
      checkpoint $capability & " " & $index & " " & color
      cachedTerminalCapability = some(capability)
      discard editorWith(cm24bit)
      var colors = OneDarkColors
      colors[index].foreground = ThemeColor(rgb: rgb(color))
      setThemeColors(colors)
      check getThemeColor(index).background == DefaultColors[index].background
      let style = getThemeStyle(index)
      check style.bg != getThemeStyle(EditorColorPairIndex.default).bg
      check (getThemeColor(index).foreground == colors[index].foreground) == keepsFg
      if not keepsFg:
        check style.fg != style.bg

  test "A color no background makes readable keeps the one standing in":
    # Red on black in 8 colors, in One Dark too.
    cachedTerminalCapability = some(cmk8color)
    discard editorWith(cm24bit)
    var colors = OneDarkColors
    colors[EditorColorPairIndex.errorMessage].foreground =
      ThemeColor(rgb: rgb("#e06c76"))
    setThemeColors(colors)
    check getThemeColor(EditorColorPairIndex.errorMessage).background ==
      DefaultColors[EditorColorPairIndex.errorMessage].background

  test "Text hidden on purpose stays hidden":
    for capability in [cmk256color, cmk16color, cmk8color]:
      cachedTerminalCapability = some(capability)
      discard editorWith(cm24bit)
      let editorBg = OneDarkColors[EditorColorPairIndex.default].background
      for index in [
        EditorColorPairIndex.popupWindowBorder, EditorColorPairIndex.lineNum
      ]:
        checkpoint $capability & " " & $index
        var colors = OneDarkColors
        colors[index].foreground = editorBg
        colors[index].background = editorBg
        setThemeColors(colors)
        let style = getThemeStyle(index)
        check style.fg == style.bg
        check style.bg == getThemeStyle(EditorColorPairIndex.default).bg

suite "editor_config_reload - theme file of a config that names none":
  const
    Dark = ".config/moe/themes/dark.toml"
    OneDark = ".config/moe/themes/one_dark.toml"
    DefaultThemePath = "~/" & OneDark

  proc themeUsed(loaded: LoadedConfig): ThemeConfig =
    loaded.sources.resolvedTheme.get

  proc themeUsed(e: Editor): ThemeConfig =
    e.state.timing.configSources.resolvedTheme.get

  const
    BuiltIn = ThemeConfig(kind: tkDefault)
    OwnDark = ThemeConfig(kind: tkConfig, path: PreviousThemePath)

  proc withKeyword(colors: ThemeColors): ThemeColors =
    result = colors
    result[EditorColorPairIndex.keyword].foreground = ThemeColor(rgb: rgb("#123456"))

  test "dark.toml with colors of the user's own stays in use":
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      check loadConfigSources().themeUsed == OwnDark

      let moerc = tmpDir / ".config/moe/moerc.toml"
      writeFile(moerc, "[Standard]\nnumber = false\n")
      check loadConfigSources().themeUsed == OwnDark
      # The setting stays what moerc.toml says.
      check loadConfigSources().config.theme.path == ""
      check defaultTheme() == OwnDark

      # Named, the default one is what it says.
      writeFile(moerc, "[Theme]\npath = \"" & DefaultThemePath & "\"\n")
      check loadConfigSources().themeUsed.path == DefaultThemePath

  test "dark.toml as it was created gives way to One Dark":
    withTempHome(tmpDir):
      check loadConfigSources().themeUsed == BuiltIn
      createDir(tmpDir / ".config/moe/themes")
      check saveThemeToToml(DefaultColors, tmpDir / Dark).isOk
      check loadConfigSources().themeUsed == BuiltIn

  test "dark.toml of the user's own stays in use beside a one_dark.toml":
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      check saveThemeToToml(OneDarkColors, tmpDir / OneDark).isOk
      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      check loadConfigSources().themeUsed == OwnDark

  test "dark.toml as an earlier version created it gives way to One Dark":
    const Rest = """
currentFile = { fg = "#ffffff", bg = "#61afef" }
file = { fg = "#ffffff", bg = "#000000" }
dir = { fg = "#61afef", bg = "#000000" }
pcLink = { fg = "#008080", bg = "#000000" }
popupWinCurrentLine = { fg = "#61afef", bg = "#000000" }
parameter = { fg = "#abb2bf" }
"""
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      for inactive in [
        "{ fg = \"#61afef\", bg = \"#ffffff\" }",
        "{ fg = \"#abb2bf\", bg = \"#3e4452\" }",
      ]:
        checkpoint inactive
        let old =
          "[Colors]\nforeground = \"#dadada\"\nbackground = \"#000000\"\n" &
          "statusLineNormalModeInactive = " & inactive & "\n" & Rest
        writeFile(tmpDir / Dark, old)
        check loadConfigSources().themeUsed == BuiltIn

        # With anything of the user's own it stays.
        for edit in [
          "keyword = { fg = \"#123456\" }", "keyword = { bold = true }",
          "tab = { bg = \"#123456\" }", "statusLineMode = { bg = \"#123456\" }",
        ]:
          checkpoint edit
          writeFile(tmpDir / Dark, old & edit & "\n")
          check loadConfigSources().themeUsed == OwnDark

  test "dark.toml with entries that are rejected stays in use":
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      for entry in [
        "keyword = \"#123456\"", "keyword = { fg = \"#12345\" }",
        "keywrod = { fg = \"#123456\" }",
      ]:
        checkpoint entry
        writeFile(tmpDir / Dark, "[Colors]\n" & entry & "\n")
        check loadConfigSources().themeUsed == OwnDark

  test "dark.toml with keys removed since gives way to One Dark":
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      var old = "[Colors]\n"
      for key in [
        "inlineValue", "statusLineQuickRunMode", "statusLineQuickRunModeLabel",
        "statusLineQuickRunModeInactive",
      ]:
        old.add key & " = { fg = \"#ffffff\", bg = \"#000000\" }\n"
      writeFile(tmpDir / Dark, old)
      check loadConfigSources().themeUsed == BuiltIn

  test "Editing dark.toml leaves the theme in use on a reload":
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      let moerc = tmpDir / ".config/moe/moerc.toml"
      writeFile(moerc, "[Standard]\nnumber = true\n")
      check saveThemeToToml(DefaultColors, tmpDir / Dark).isOk
      let first = loadConfigSources()
      check first.themeUsed == BuiltIn
      check first.sources.configTheme.path == ""

      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      writeFile(moerc, "[Standard]\nnumber = false\n")
      check loadConfigSources(first.sources).themeUsed == BuiltIn

      # As after `:theme default`
      var picked = first.sources
      picked.themeSetting = some(ThemeConfig(kind: tkDefault))
      check loadConfigSources(picked).config.theme == ThemeConfig(kind: tkDefault)

      # Named now, it is what moerc.toml says.
      writeFile(moerc, "[Theme]\npath = \"" & PreviousThemePath & "\"\n")
      let named = loadConfigSources(picked)
      check named.config.theme.path == PreviousThemePath

      # No longer named, the default is looked up again.
      check saveThemeToToml(DefaultColors, tmpDir / Dark).isOk
      writeFile(moerc, "[Standard]\nnumber = false\n")
      check loadConfigSources(named.sources).themeUsed == BuiltIn

  test "The default theme creates no file, and one that is named is reported":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe")
      let moerc = tmpDir / ".config/moe/moerc.toml"
      # A file in the place of the directory
      writeFile(tmpDir / ".config/moe/themes", "")
      for named in [false, true]:
        checkpoint $named
        writeFile(
          moerc,
          if named:
            "[Theme]\npath = \"" & DefaultThemePath & "\"\n"
          else:
            "[Standard]\nnumber = false\n",
        )
        var
          loaded = loadConfigSources()
          vr = loaded.vr
        useThemeSource(loaded.config.theme, loaded.sources, vr)
        check vr.hasErrors == named
        check themeColors == OneDarkColors
        if not named:
          # Nor does a save fail or name one.
          check saveConfigToToml(loaded.config, moerc).isOk
          check "path =" notin readFile(moerc).split("[Theme]")[1].split("\n[")[0]
          check loadConfigSources().themeUsed == BuiltIn
    restoreTheme(savedTheme)

  test "An editor given a config finds the theme as one loading it does":
    let savedTheme = snapshotTheme()
    for watched in [false, true]:
      checkpoint $watched
      withTempHome(tmpDir):
        createDir(tmpDir / ".config/moe/themes")
        let config = newEditorConfig()
        config.standard.liveReloadOfConf = watched
        check newEditor(config).themeUsed == BuiltIn
        check themeColors == OneDarkColors
        check not fileExists(tmpDir / OneDark)

        check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
        check newEditor(config).themeUsed == OwnDark
        check themeColors == DefaultColors.withKeyword
    restoreTheme(savedTheme)

  test "A color edited in a dark.toml not named is saved to it":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      let e = newEditor(newEditorConfig())
      var colors = themeColors
      colors[EditorColorPairIndex.comment].foreground = ThemeColor(rgb: rgb("#654321"))
      setThemeColors(colors)
      check e.writeConfigFile().isOk
      check loadThemeFromToml(tmpDir / Dark).get == colors
      check e.config.theme.path == PreviousThemePath
      check not fileExists(tmpDir / OneDark)
      check loadConfigSources().themeUsed == OwnDark

      # Named, it stays in use with the colors it was created with.
      setThemeColors(DefaultColors)
      check e.writeConfigFile().isOk
      check loadThemeFromToml(tmpDir / Dark).get == DefaultColors
      check loadConfigSources().themeUsed == OwnDark
    restoreTheme(savedTheme)

  test "The default theme edited does not overwrite a one_dark.toml not named":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      writeFile(tmpDir / OneDark, "# mine\n")
      let e = newEditor(newEditorConfig())
      e.config.standard.number = false
      setThemeColors(OneDarkColors.withKeyword)
      for _ in 0 .. 1:
        let saved = e.writeConfigFile()
        check saved.isErr
        check saved.error.saveFailedMessage ==
          "Config saved, but not the theme colors: " & DefaultThemePath &
          " already exists; set [Theme] path to it, or rename it"
      check readFile(tmpDir / OneDark) == "# mine\n"
      check not fileExists(tmpDir / OneDark & ".bac")
      check e.config.theme.path == ""
      check themeColorsEdited()
      # The other settings are saved.
      check not loadConfigSources().config.standard.number

      moveFile(tmpDir / OneDark, tmpDir / ".config/moe/themes/mine.toml")
      check e.writeConfigFile().isOk
      check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
    restoreTheme(savedTheme)

  test "The default theme edited is saved beside the moerc.toml in use":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      putEnv("XDG_CONFIG_HOME", tmpDir / "cfg")
      let e = newEditor(newEditorConfig())
      setThemeColors(OneDarkColors.withKeyword)
      check e.writeConfigFile().isOk
      check e.config.theme.path == "~/cfg/moe/themes/one_dark.toml"
      check loadThemeFromToml(tmpDir / "cfg/moe/themes/one_dark.toml").get ==
        OneDarkColors.withKeyword
      check fileExists(tmpDir / "cfg/moe/moerc.toml")
      check not fileExists(tmpDir / OneDark)
      check loadConfigSources().themeUsed.path == e.config.theme.path
    restoreTheme(savedTheme)

  test "The default theme edited is saved to a file that is named and watched":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      let config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      let e = newEditor(config)
      setThemeColors(OneDarkColors.withKeyword)
      check e.writeConfigFile().isOk
      check e.config.theme.path == DefaultThemePath
      check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
      check not themeColorsEdited()
      check loadConfigSources().themeUsed.path == DefaultThemePath

      # Its own write is no change; one from outside is.
      e.state.statusMessage = ""
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check saveThemeToToml(OneDarkColors, tmpDir / OneDark).isOk
      e.checkConfigNow()
      check themeColors == OneDarkColors
    restoreTheme(savedTheme)

  test "The default theme edited stays unnamed when its file cannot be written":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe")
      writeFile(tmpDir / ".config/moe/themes", "")
      let e = newEditor(newEditorConfig())
      e.config.standard.number = false
      setThemeColors(OneDarkColors.withKeyword)
      check e.writeConfigFile().isErr
      check e.config.theme.path == ""
      check themeColorsEdited()
      # The other settings are saved.
      let loaded = loadConfigSources()
      check not loaded.config.standard.number
      check loaded.config.theme.path == ""
    restoreTheme(savedTheme)

  test "The default theme edited leaves no file when moerc.toml cannot be written":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      let moerc = tmpDir / ".config/moe/moerc.toml"
      # A directory in its place, which fails for root too.
      createDir(moerc)
      let e = newEditor(newEditorConfig())
      setThemeColors(OneDarkColors.withKeyword)
      for _ in 0 .. 1:
        let saved = e.writeConfigFile()
        check saved.isErr
        check saved.error.saveFailedMessage.startsWith(
          "Failed to save config: Failed to write config file"
        )
        check not fileExists(tmpDir / OneDark)
        check e.config.theme.path == ""
        check themeColors == OneDarkColors.withKeyword
        check themeColorsEdited()

      removeDir(moerc)
      check e.writeConfigFile().isOk
      check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
      check loadConfigSources().themeUsed.path == DefaultThemePath
    restoreTheme(savedTheme)

  test "The default theme edited is named in a moerc.toml changed outside":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      let moerc = tmpDir / ".config/moe/moerc.toml"
      createDir(moerc.parentDir)
      let
        loaded = loadConfigSources()
        e = newEditor(loaded.config, loaded.vr, loaded.sources)
      setThemeColors(OneDarkColors.withKeyword)

      # Refused before the theme gets a file, though only its colors changed.
      writeFile(moerc, "[Nowhere]\nx = { a.b = 1, a.c = 2 }\n")
      check e.writeConfigFile().isErr
      check not fileExists(tmpDir / OneDark)
      check e.config.theme.path == ""

      writeFile(moerc, "[Standard]\nnumber = false\n")
      check e.writeConfigFile().isOk
      check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
      check loadConfigSources().config.theme.path == DefaultThemePath
      check not loadConfigSources().config.standard.number
    restoreTheme(savedTheme)

  test "Colors edited are saved for a theme setting changed in moe":
    # As any setting, [Theme] changed in moe wins over the file's.
    let savedTheme = snapshotTheme()
    for outside in [
      "[Standard]\nnumber = false\n\n[Theme]\nkind = \"default\"\n",
      "[Theme]\nkind = \"vscode\"\n",
    ]:
      checkpoint outside
      restoreTheme(savedTheme)
      withTempHome(tmpDir):
        let moerc = tmpDir / ".config/moe/moerc.toml"
        createDir(moerc.parentDir)
        writeFile(moerc, "[Theme]\nkind = \"default\"\n")
        let
          loaded = loadConfigSources()
          e = newEditor(loaded.config, loaded.vr, loaded.sources)
        var vr = newValidationResult()
        require e.config.setTheme(
          e.state.timing.configSources, ThemeConfig(kind: tkConfig), vr
        )
        setThemeColors(OneDarkColors.withKeyword)
        writeFile(moerc, outside)
        check e.writeConfigFile().isOk
        check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
        check loadConfigSources().config.theme.path == DefaultThemePath
        check loadConfigSources().config.standard.number == ("number" notin outside)
    restoreTheme(savedTheme)

  test "Colors edited do not replace a theme set outside":
    let savedTheme = snapshotTheme()
    const Refused =
      "Config saved, but not the theme colors: [Theme] in " &
      "~/.config/moe/moerc.toml was changed outside moe"
    for setting in [
      "kind = \"vscode\"",
      "kind = \"default\"",
      "path = \"~/.config/moe/themes/x.toml\"",
      "path = \"" & DefaultThemePath & "\"",
    ]:
      for ownDark in [false, true]:
        checkpoint setting & " " & $ownDark
        restoreTheme(savedTheme)
        withTempHome(tmpDir):
          let moerc = tmpDir / ".config/moe/moerc.toml"
          createDir(tmpDir / ".config/moe/themes")
          if ownDark:
            check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
          let
            loaded = loadConfigSources()
            e = newEditor(loaded.config, loaded.vr, loaded.sources)
          # As another moe that saved its colors leaves it.
          if DefaultThemePath in setting:
            check saveThemeToToml(OneDarkColors, tmpDir / OneDark).isOk
          writeFile(moerc, "[Theme]\n" & setting & "\n")
          let outside = loadConfigSources().config.theme
          var colors = themeColors
          colors[EditorColorPairIndex.comment].foreground =
            ThemeColor(rgb: rgb("#654321"))
          setThemeColors(colors)
          e.config.standard.tabStop = 7
          for _ in 0 .. 1:
            let saved = e.writeConfigFile()
            check saved.isErr
            check saved.error.saveFailedMessage == Refused
          check loadConfigSources().config.theme == outside
          check loadConfigSources().config.standard.tabStop == 7
          check e.config.theme.path == ""
          check themeColors == colors
          check themeColorsEdited()
          if DefaultThemePath in setting:
            check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors
          else:
            check not fileExists(tmpDir / OneDark)
          if ownDark:
            check loadThemeFromToml(tmpDir / Dark).get == DefaultColors.withKeyword
    restoreTheme(savedTheme)

  test "A theme another editor named stays named after a save here":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe")
      let
        a = loadConfigSources()
        b = loadConfigSources()
        one = newEditor(a.config, a.vr, a.sources)
        two = newEditor(b.config, b.vr, b.sources)
        themeOfTwo = snapshotTheme()
      setThemeColors(OneDarkColors.withKeyword)
      check one.writeConfigFile().isOk
      # Each editor is a process with a theme of its own.
      restoreTheme(themeOfTwo)
      two.config.standard.tabStop = 7
      check two.writeConfigFile().isOk
      let saved = loadConfigSources().config
      check saved.theme.path == DefaultThemePath
      check saved.standard.tabStop == 7
      check loadThemeFromToml(tmpDir / OneDark).get == OneDarkColors.withKeyword
    restoreTheme(savedTheme)

  test "A theme changed between the load and the editor is the one drawn":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      writeFile(
        tmpDir / ".config/moe/moerc.toml", "[Theme]\npath = \"~/" & Dark & "\"\n"
      )
      let loaded = loadConfigSources()
      loaded.config.theme = ThemeConfig(kind: tkDefault)
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      check themeColors == OneDarkColors
      check e.themeUsed == BuiltIn
    restoreTheme(savedTheme)

  test "A theme file picked in the session that cannot be created is reported":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe")
      var
        loaded = loadConfigSources()
        vr = loaded.vr
      useThemeSource(loaded.config.theme, loaded.sources, vr)
      # A file in the place of the directory
      writeFile(tmpDir / ".config/moe/themes", "")
      let before = loaded.config.theme
      check not loaded.config.setTheme(
        loaded.sources, ThemeConfig(kind: tkConfig, path: PreviousThemePath), vr
      )
      check vr.hasErrors
      check loaded.config.theme == before
    restoreTheme(savedTheme)

  test "A theme picked stays on a reload for an editor given dark.toml unnamed":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      let moerc = tmpDir / ".config/moe/moerc.toml"
      writeFile(moerc, "[Standard]\nliveReloadOfConf = true\n")
      check saveThemeToToml(DefaultColors.withKeyword, tmpDir / Dark).isOk
      let (config, vr) = loadConfig().get
      let e = newEditor(config, vr)
      check e.themeUsed == OwnDark
      check e.state.timing.configSources.configTheme.path == ""

      var issues = newValidationResult()
      let picked = ThemeConfig(kind: tkDefault)
      check e.config.setTheme(e.state.timing.configSources, picked, issues)
      writeFile(moerc, "[Standard]\nliveReloadOfConf = true\nnumber = false\n")
      check loadConfigSources(e.state.timing.configSources).config.theme == picked
    restoreTheme(savedTheme)

  test "A dark.toml deleted after it failed to load is created by a load, not a save":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      createDir(tmpDir / ".config/moe/themes")
      writeFile(tmpDir / Dark, "[Colors\n")
      let config = newEditorConfig()
      config.theme.path = PreviousThemePath
      discard newEditor(config, newValidationResult())
      check themeColors == OneDarkColors

      removeFile(tmpDir / Dark)
      check saveConfigToToml(config, tmpDir / ".config/moe/moerc.toml").isOk
      check not fileExists(tmpDir / Dark)
      initTheme(config)
      check loadThemeFromToml(tmpDir / Dark).get == DefaultColors
    restoreTheme(savedTheme)

  test "A missing dark.toml is created with the dark theme":
    let savedTheme = snapshotTheme()
    withTempHome(tmpDir):
      let config = newEditorConfig()
      config.theme.path = PreviousThemePath
      discard newEditor(config, newValidationResult())
      check loadThemeFromToml(tmpDir / Dark).get == DefaultColors
      check themeColors == DefaultColors
    restoreTheme(savedTheme)

suite "editor_config_reload - watched files":
  template withWatchedEditor(configDir, e, body: untyped) =
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      # Kept on by the reload too, and the theme as the editor has it.
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"default\"\n",
      )
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())
      body

  test "nothing changed":
    withWatchedEditor(configDir, e):
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "keybindings.toml created, changed and removed":
    withWatchedEditor(configDir, e):
      let path = configDir / "keybindings.toml"
      writeFile(path, "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

      writeFile(path, "[Normal]\n\n[Insert]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

      # Not yet: it may be written again in a moment.
      removeFile(path)
      e.checkConfigNow()
      check e.state.statusMessage == ""

      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "keybindings.toml with 2^63 is reported and keeps the mappings in use":
    withWatchedEditor(configDir, e):
      let path = configDir / "keybindings.toml"
      writeFile(path, "[Normal]\njj = \"Escape\"\n")
      e.checkConfigNow()
      require e.config.keyFileMapping.perMode[Normal]["jj"].rhs == "Escape"

      writeFile(path, "[Normal]\njj = 9223372036854775808\n")
      e.checkConfigNow()
      check "integer out of range" in e.state.statusMessage
      check e.config.keyFileMapping.perMode[Normal]["jj"].rhs == "Escape"

  test "keybindings.toml wins over every moerc.toml name of the key":
    for rhs in ["\"quit\"", "{ command = \"quit\" }"]:
      checkpoint rhs
      withWatchedEditor(configDir, e):
        writeFile(
          configDir / "moerc.toml",
          "[Theme]\nkind = \"default\"\n\n[KeyMapping.Normal]\n" &
            "\"Tab\" = \"save\"\n\"C-i\" = \"jump-forward\"\n",
        )
        writeFile(configDir / "keybindings.toml", "[Normal]\n\"Tab\" = " & rhs & "\n")
        e.checkConfigNow()
        let mappings = e.keyBindingRegistry.runtimeMappings[EditorMode.Normal]
        check mappings.len == 1
        check mappings[0].targetStr == "quit"

  test "a save keeps the moerc.toml name of a key keybindings.toml names too":
    for (leader, inConfig, inKeys) in [("\\", "C-i", "Tab"), (",", "<leader>w", ",w")]:
      checkpoint inConfig
      withWatchedEditor(configDir, e):
        let path = configDir / "moerc.toml"
        writeFile(
          path,
          "[Standard]\nliveReloadOfConf = true\nleader = '" & leader &
            "'\n\n[KeyMapping.Normal]\n\"" & inConfig & "\" = \"jump-forward\"\n",
        )
        writeFile(
          configDir / "keybindings.toml", "[Normal]\n\"" & inKeys & "\" = \"save\"\n"
        )
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        proc targets(e: Editor): seq[string] =
          e.keyBindingRegistry.runtimeMappings[EditorMode.Normal].mapIt(it.targetStr)

        check e.targets == @["save"]
        var written: seq[OwnWrite]
        check saveConfigToToml(e.config, path, written).isOk
        let again = loadConfig().get
        check not again[1].hasErrors
        check toSeq(again[0].keyMapping.perMode[EditorMode.Normal].keys) == @[inConfig]
        # Read back, it still works the same and is not reported.
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        check e.targets == @["save"]

  test "a save leaves the keybindings.toml entries out of moerc.toml":
    # Both the same spelling of the key and another.
    for inKeys in ["Tab", "C-i"]:
      checkpoint inKeys
      withWatchedEditor(configDir, e):
        let
          path = configDir / "moerc.toml"
          keymap = configDir / "keybindings.toml"
        writeFile(
          path,
          "[Standard]\nliveReloadOfConf = true\n\n[KeyMapping.Normal]\n\"Tab\" = \"save\"\n",
        )
        writeFile(keymap, "[Normal]\n\"" & inKeys & "\" = \"quit\"\n")
        e.checkConfigNow()
        proc targets(e: Editor): seq[string] =
          e.keyBindingRegistry.runtimeMappings[EditorMode.Normal].mapIt(it.targetStr)

        check e.targets == @["quit"]
        var written: seq[OwnWrite]
        check saveConfigToToml(e.config, path, written).isOk
        # Taken as gone at the second check.
        removeFile(keymap)
        e.checkConfigNow()
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        check e.targets == @["save"]

  test "a leader changed to name a key keybindings.toml maps is reported":
    withWatchedEditor(configDir, e):
      writeFile(
        configDir / "keybindings.toml",
        "[Normal]\n\"<leader>w\" = \"save\"\n\",w\" = \"quit\"\n",
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nleader = ','\n\n[Theme]\nkind = \"default\"\n",
      )
      e.checkConfigNow()
      check "one entry for a key: ,w is the same key" in e.state.statusMessage

  test "mappings are compared with the aliases of the same reload":
    withWatchedEditor(configDir, e):
      writeFile(
        configDir / "moerc.toml",
        "[CommandAliases.q]\ncommand = \"quitall\"\n\n[KeyMapping.Normal]\n" &
          "\"Tab\" = \"quit\"\n\"C-i\" = \"q\"\n",
      )
      e.checkConfigNow()
      check "one entry for a key: C-i is the same key" in e.state.statusMessage

  test "keybindings.toml deleted and written again between checks":
    withWatchedEditor(configDir, e):
      let path = configDir / "keybindings.toml"
      writeFile(path, "[Normal]\n")
      e.checkConfigNow()

      removeFile(path)
      e.checkConfigNow()
      check e.state.statusMessage == ""

      writeFile(path, "[Normal]\n\n[Insert]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "keybindings.toml created in the XDG dir over the home one":
    withWatchedEditor(configDir, e):
      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      let xdgDir = getEnv("HOME") / "xdg"
      createDir(xdgDir / "moe")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      e.watchConfigSources()

      writeFile(xdgDir / "moe" / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")

  template withThemedEditor(inConfigDir: bool, configDir, themePath, e, body: untyped) =
    ## moerc.toml names a theme in the config dir or outside it.
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir / "themes")
      let themePath =
        if inConfigDir:
          configDir / "themes" / "inside.toml"
        else:
          tmpDir / "outside.toml"
      writeTheme(themePath, "#5fd7ff")
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"config\"\npath = \"" &
          themePath & "\"\n",
      )
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkConfig
      config.theme.path = themePath
      let e = newEditor(config, newValidationResult())
      body

  test "the theme in use changed inside the config dir":
    withThemedEditor(true, configDir, themePath, e):
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "the theme in use changed outside the config dir":
    withThemedEditor(false, configDir, themePath, e):
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "the theme in use deleted for a while":
    withThemedEditor(true, configDir, themePath, e):
      removeFile(themePath)
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == ""
      # Not written over with the defaults.
      check not fileExists(themePath)

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "another file changed while the theme in use is deleted":
    withThemedEditor(true, configDir, themePath, e):
      removeFile(themePath)
      e.checkConfigNow()
      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check not fileExists(themePath)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

  test "a relative theme path is not moved by changing directory":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir / "themes")
      writeTheme(configDir / "themes" / "dark.toml", "#5fd7ff")
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n" &
          "[Theme]\nkind = \"config\"\npath = \"themes/dark.toml\"\n",
      )
      let origDir = getCurrentDir()
      defer:
        setCurrentDir(origDir)
      setCurrentDir(configDir)
      let (config, vr) = loadConfig().get
      let e = newEditor(config, vr)

      setCurrentDir(tmpDir)
      e.checkConfigNow()
      check e.state.statusMessage == ""

      writeTheme(configDir / "themes" / "dark.toml", "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a theme not in use changed":
    withWatchedEditor(configDir, e):
      createDir(configDir / "themes")
      writeTheme(configDir / "themes" / "other.toml", "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "switching the theme is not a change, editing the new one is":
    withWatchedEditor(configDir, e):
      let themePath = configDir / "themes" / "other.toml"
      createDir(configDir / "themes")
      writeTheme(themePath, "#5fd7ff")
      e.pickTheme(themePath)
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.config.theme.path == themePath

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      # Still the one `:theme` picked, now as edited.
      check e.config.theme.path == themePath
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "editing the theme `:theme` switched to before the next check":
    withWatchedEditor(configDir, e):
      let themePath = configDir / "themes" / "other.toml"
      createDir(configDir / "themes")
      writeTheme(themePath, "#5fd7ff")
      e.pickTheme(themePath)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a relative theme path follows the moerc.toml that takes over":
    withTempHome(tmpDir):
      const moerc =
        "[Standard]\nliveReloadOfConf = true\n\n" &
        "[Theme]\nkind = \"config\"\npath = \"themes/dark.toml\"\n"
      let homeDir = tmpDir / ".config" / "moe"
      createDir(homeDir / "themes")
      writeTheme(homeDir / "themes" / "dark.toml", "#5fd7ff")
      writeFile(homeDir / "moerc.toml", moerc)
      let xdgDir = tmpDir / "xdg" / "moe"
      createDir(xdgDir / "themes")
      putEnv("XDG_CONFIG_HOME", tmpDir / "xdg")
      let (config, vr) = loadConfig().get
      let e = newEditor(config, vr)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

      writeTheme(xdgDir / "themes" / "dark.toml", "#ff0000")
      writeFile(xdgDir / "moerc.toml", moerc)
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a theme `:theme` picked gives way when moerc.toml's [Theme] changes":
    withWatchedEditor(configDir, e):
      let themePath = configDir / "themes" / "other.toml"
      createDir(configDir / "themes")
      writeTheme(themePath, "#5fd7ff")
      e.pickTheme(themePath)

      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\nnumber = false\n\n" &
          "[Theme]\nkind = \"default\"\n",
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.theme.path == themePath

      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n" & "[Theme]\nkind = \"vscode\"\n",
      )
      e.checkConfigNow()
      check e.config.theme.kind == tkVscode

  test "files moe does not read":
    withWatchedEditor(configDir, e):
      writeFile(configDir / "moerc.toml.bac", "x")
      writeFile(configDir / ".moerc.toml.swp", "x")
      writeFile(configDir / "notes.toml", "x")
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "moerc.toml missing for a while":
    withWatchedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      removeFile(path)
      e.checkConfigNow()
      check e.state.statusMessage == ""

      writeFile(path, "[Standard]\nliveReloadOfConf = true\nnumber = false\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number == false

  test "other changes load with the last moerc.toml while it is missing":
    withWatchedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      let saved = readFile(path)
      e.config.standard.number = false
      removeFile(path)
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == ""

      # Only the mappings: neither the defaults nor the last moerc.toml are
      # put over the settings in use.
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")
      check e.config.standard.liveReloadOfConf
      check e.config.standard.number == false
      check e.configFilePath == path

      # Back as it was: nothing new.
      writeFile(path, saved)
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "keybindings.toml loads while there has been no moerc.toml":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      # As an embedded host or the Config view sets it.
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.standard.number = false
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())

      # The mappings alone, not the defaults over the settings in use.
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")
      check e.config.standard.liveReloadOfConf
      check e.config.standard.number == false

      writeFile(configDir / "moerc.toml", "[Standard]\nliveReloadOfConf = true\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number

  test "the theme still reloads while moerc.toml is missing":
    withThemedEditor(true, configDir, themePath, e):
      removeFile(configDir / "moerc.toml")
      e.checkConfigNow()
      e.checkConfigNow()

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))
      check e.config.standard.liveReloadOfConf

  test "the home moerc.toml taking over from a deleted XDG one":
    withWatchedEditor(configDir, e):
      let xdgDir = getEnv("HOME") / "xdg"
      createDir(xdgDir / "moe")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      writeFile(
        xdgDir / "moe" / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\nnumber = false\n",
      )
      e.config.standard.number = false
      e.watchConfigSources()

      removeFile(xdgDir / "moe" / "moerc.toml")
      e.checkConfigNow()
      check e.state.statusMessage == ""
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number == true

  test "an empty moerc.toml created earlier in the search order is in use, settings kept":
    withWatchedEditor(configDir, e):
      let xdgDir = getEnv("HOME") / "xdg"
      createDir(xdgDir / "moe")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      e.watchConfigSources()
      let xdgRc = xdgDir / "moe" / "moerc.toml"
      check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") == ""

      writeFile(xdgRc, "")
      # Not yet: it may be written in a moment.
      e.checkConfigNow()
      check e.configFilePath == configDir / "moerc.toml"

      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.configFilePath == xdgRc
      check e.config.standard.liveReloadOfConf
      check e.hasNormalMapping("Q")

      writeFile(xdgRc, "[Standard]\nliveReloadOfConf = true\ntabStop = 4\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.tabStop == 4

  test "a theme-only change keeps session mappings":
    withThemedEditor(true, configDir, themePath, e):
      check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") == ""
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))
      check e.keyBindingRegistry.runtimeMappings[EditorMode.Normal].anyIt(
        it.triggerKeys == parseKeyString("Q")
      )

  test "another file changing keeps unsaved theme colors":
    withThemedEditor(true, configDir, themePath, e):
      # As edited in the Config view and not saved.
      themeColors[EditorColorPairIndex.keyword].foreground =
        ThemeColor(rgb: rgb("#00ff00"))
      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#00ff00"))

  test "a relative theme path set in the Config view is taken from the config dir":
    withWatchedEditor(configDir, e):
      createDir(configDir / "themes")
      writeTheme(configDir / "themes" / "dark.toml", "#ff0000")
      let origDir = getCurrentDir()
      defer:
        setCurrentDir(origDir)
      setCurrentDir(getEnv("HOME"))
      check not e.putTheme(ThemeConfig(kind: tkConfig, path: "themes/dark.toml")).hasErrors
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))
      check e.writeConfigFile().isOk
      # Written back as typed.
      check "path = \"themes/dark.toml\"" in readFile(configDir / "moerc.toml")

      setCurrentDir(configDir)
      e.checkConfigNow()
      check e.state.statusMessage == ""

      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.theme.path == "themes/dark.toml"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "the target of a symlink changed":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let target = tmpDir / "dotfiles.toml"
      writeFile(target, "[Standard]\nnumber = false\n")
      createSymlink(target, configDir / "moerc.toml")
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())

      writeFile(target, "[Standard]\nnumber = true\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number == true

  template withLoadedEditor(configDir, e, body: untyped) =
    ## As moe starts, with liveReloadOfConf off.
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nnumber = true\n\n[Theme]\nkind = \"default\"\n",
      )
      let
        loaded = loadConfigSources()
        e = newEditor(loaded.config, loaded.vr, loaded.sources)
      body

  proc savedConfig(): EditorConfig =
    loadConfigSources().config

  test "a save keeps what changed in moerc.toml outside, but for what changed here":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      writeFile(
        path,
        "[Standard]\nnumber = false\ntabStop = 3\n\n[CommandAliases]\nfoo = { command = \"write\" }\n",
      )
      e.config.standard.tabStop = 7
      e.config.commandAliases["bar"] = UserCommandEntry(command: "quit")
      for _ in 0 .. 1:
        # Saving again does not take the outside changes back.
        check e.writeConfigFile().isOk
        let saved = savedConfig()
        check not saved.standard.number
        check saved.standard.tabStop == 7
        check saved.commandAliases["foo"].command == "save"
        check saved.commandAliases["bar"].command == "quit"
      # Not in use until loaded.
      check e.config.standard.number

      # Removed here, or outside.
      e.config.commandAliases.del "bar"
      let kept = readFile(path).splitLines.filterIt(not it.startsWith("foo ="))
      writeFile(path, kept.join("\n"))
      check e.writeConfigFile().isOk
      check savedConfig().commandAliases.len == 0

      check e.writeConfigFile(force = true).isOk
      check savedConfig().standard.number

  test "a save keeps what is wrong in moerc.toml outside for the next load to report":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      e.config.standard.tabStop = 7
      check e.writeConfigFile().isOk
      writeFile(
        path,
        "[Standard]\ntabStop = \"8\"\nnumbr = false\nstrange = 2020-01-02T03:04:05Z\n" &
          "\"a \\\"b\\\\\" = [1.5, 2.0]\n\n[Nowhere]\nx = [{ y = \"\\u0001\" }]\n\n[Empty]\n",
      )
      let outside = parseTomlText(readFile(path), path)
      e.config.standard.number = false
      check e.writeConfigFile().isOk
      let written = parseTomlText(readFile(path), path)
      check not written["Standard"]["number"].getBool(true)
      written["Standard"].delete("number")
      check written.toJson == outside.toJson
      check "Standard.tabStop" in loadConfigSources().vr.errors.mapIt(it.name)

      # Changed here too, it is replaced.
      e.config.standard.tabStop = 5
      check e.writeConfigFile().isOk
      check savedConfig().standard.tabStop == 5

  test "a save with nothing changed here leaves a file changed outside as it is":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      e.config.commandAliases["foo"] = UserCommandEntry(command: "quit")
      check e.writeConfigFile().isOk
      for content in [
        "# [Standard]\n# number = true\n", "[Standard] # Mine\ntabStop=3\n"
      ]:
        writeFile(path, content)
        for _ in 0 .. 1:
          check e.writeConfigFile().isOk
          check readFile(path) == content

      # Never emptied, which would count as a file being rewritten.
      writeFile(path, "[CommandAliases]\nfoo = { command = \"quit\" }\n")
      e.config.commandAliases.del "foo"
      check e.writeConfigFile().isOk
      check readFile(path).strip == "[CommandAliases]"

  test "a save does not put a command line override over a change outside":
    withTempHome(tmpDir):
      let path = tmpDir / ".config/moe/moerc.toml"
      createDir(path.parentDir)
      let loaded = loadConfigSources()
      loaded.config.bufferBackend.kind = bbcRope
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      const content = "[BufferBackend] # Mine\nkind = \"gapBuffer\"\n"
      writeFile(path, content)
      check e.writeConfigFile().isOk
      check readFile(path) == content

  test "a save does not look for a theme the file names no more":
    for dir in [".config/moe/themes", "dotfiles"]:
      checkpoint dir
      withTempHome(tmpDir):
        let
          path = tmpDir / ".config/moe/moerc.toml"
          old = tmpDir / dir / "a.toml"
          renamed = tmpDir / dir / "b.toml"
        createDir(path.parentDir)
        createDir(old.parentDir)
        writeTheme(old, "#ff0000")
        writeFile(path, "[Theme]\nkind = \"config\"\npath = \"" & old & "\"\n")
        let
          loaded = loadConfigSources()
          e = newEditor(loaded.config, loaded.vr, loaded.sources)
        moveFile(old, renamed)
        writeFile(path, readFile(path).replace("a.toml", "b.toml"))
        e.config.standard.tabStop = 7
        check e.writeConfigFile().isOk
        check not fileExists(old)
        check savedConfig().theme.path == renamed

        # Colors edited have nowhere to go.
        var colors = themeColors
        colors[EditorColorPairIndex.keyword].foreground =
          ThemeColor(rgb: rgb("#00ff00"))
        setThemeColors(colors)
        let failed = e.writeConfigFile()
        check failed.isErr
        check failed.error.configSaved
        check "names another theme" in failed.error.reason
        check not fileExists(old)
        check savedConfig().standard.tabStop == 7

  test "a theme file gone is written again when the file spells its path another way":
    withTempHome(tmpDir):
      let
        path = tmpDir / ".config/moe/moerc.toml"
        theme = tmpDir / ".config/moe/themes/x.toml"
      createDir(theme.parentDir)
      writeTheme(theme, "#ff0000")
      writeFile(path, "[Theme]\nkind = \"config\"\npath = \"" & theme & "\"\n")
      let
        loaded = loadConfigSources()
        e = newEditor(loaded.config, loaded.vr, loaded.sources)
      const spelled = "~/.config/moe/themes/x.toml"
      writeFile(path, readFile(path).replace(theme, spelled))
      removeFile(theme)
      var colors = themeColors
      colors[EditorColorPairIndex.keyword].foreground = ThemeColor(rgb: rgb("#00ff00"))
      setThemeColors(colors)
      check e.writeConfigFile().isOk
      check fileExists(theme)
      check savedConfig().theme.path == spelled

  test "a file put back after a save that kept other changes is loaded":
    withWatchedEditor(configDir, e):
      let
        path = configDir / "moerc.toml"
        first = readFile(path)
        tabStop = e.config.standard.tabStop
      writeFile(path, first & "\n[Autocomplete]\nenable = false\n")
      e.config.standard.tabStop = 7
      check e.writeConfigFile().isOk
      writeFile(path, first)
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.tabStop == tabStop

  test "a save keeps small floats":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const floats =
        "[Lsp.x]\ncommand = \"x\"\nsettings = { a = 0.00000003, " &
        "b = -3.05e-8, c = 1.5e30, d = 0.1, e = 0.0, f = { g = 0 } }\n"
      writeFile(path, floats)
      for _ in 0 .. 2:
        e.config.standard.number = not e.config.standard.number
        check e.writeConfigFile().isOk
      let settings = parseTomlText(readFile(path), path)["Lsp"]["x"]["settings"]
      check "a = 0.00000003\n" in readFile(path)
      check almostEqual(settings["b"].getFloat, -3.05e-8, 16)
      check almostEqual(settings["c"].getFloat, 1.5e30, 16)
      check settings["d"].getFloat == 0.1
      check "e = 0.0\n" in readFile(path)
      check settings["f"]["g"].getInt == 0
      # Of the settings in use too, once loaded.
      check savedConfig().configText.parseTomlText(path).kind == TomlValueKind.Table

  test "a theme set back outside after a save that kept other changes is loaded":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      writeFile(path, readFile(path) & "\n[Autocomplete]\nenable = false\n")
      let themePath = configDir / "themes" / "other.toml"
      createDir(configDir / "themes")
      writeTheme(themePath, "#5fd7ff")
      e.pickTheme(themePath)
      check e.writeConfigFile().isOk
      check savedConfig().theme.path == themePath
      writeFile(path, readFile(path).replace("\"config\"", "\"default\""))
      check loadConfigSources(e.state.timing.configSources).config.theme.kind ==
        tkDefault

  test "a save keeps a dir named outside, there or not":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let
        path = configDir / "moerc.toml"
        dir = configDir / "mounted"
      writeFile(path, "[AutoBackup]\nbackupDir = \"" & dir & "\"\n")
      for there in [false, true]:
        checkpoint $there
        if there:
          createDir(dir)
        let
          loaded = loadConfigSources()
          one = newEditor(loaded.config, loaded.vr, loaded.sources)
        # Gone or mounted since.
        if there:
          removeDir(dir)
        else:
          createDir(dir)
        writeFile(path, readFile(path) & "\n# Edited\n")
        one.config.standard.tabStop = if there: 6 else: 7
        check one.writeConfigFile().isOk
        check parseTomlText(readFile(path), path)["AutoBackup"]["backupDir"].getStr ==
          dir
        if not there:
          removeDir(dir)

  test "a save drops an old key that would undo what changed here":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let path = configDir / "moerc.toml"
      const old =
        "[StatusLine]\nmerge = true\n\n[CommandAliases]\nFoo = { command = \"write\" }\n"
      writeFile(path, old)
      let
        loaded = loadConfigSources()
        one = newEditor(loaded.config, loaded.vr, loaded.sources)
      check not one.config.statusLine.multipleStatusLine
      writeFile(path, old & "\n[Standard]\nnumber = false\n")
      check one.writeConfigFile().isOk
      check not savedConfig().statusLine.multipleStatusLine
      check savedConfig().commandAliases.len == 1

      one.config.statusLine.multipleStatusLine = true
      one.config.commandAliases.del "foo"
      check one.writeConfigFile().isOk
      check savedConfig().statusLine.multipleStatusLine
      check savedConfig().commandAliases.len == 0
      check not savedConfig().standard.number

  test "a save keeps a theme named outside as a whole":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const named =
        "[Theme]\nkind = \"config\"\npath = \"~/.config/moe/themes/x.toml\"\n"
      createDir(configDir / "themes")
      writeTheme(configDir / "themes" / "x.toml", "#ff0000")
      writeFile(path, named)
      e.config.standard.number = false
      check e.writeConfigFile().isOk
      check savedConfig().theme ==
        ThemeConfig(kind: tkConfig, path: "~/.config/moe/themes/x.toml")

      e.config.theme = ThemeConfig(kind: tkVscode)
      check e.writeConfigFile().isOk
      check savedConfig().theme.kind == tkVscode
      check "x.toml" notin readFile(path)

  test "a moerc.toml gone or emptied is written whole":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      e.config.standard.number = false
      check e.writeConfigFile().isOk
      writeFile(path, "")
      check e.writeConfigFile().isOk
      check not savedConfig().standard.number
      removeFile(path)
      check e.writeConfigFile().isOk
      check not savedConfig().standard.number

  test "of two editors, the second to save does not undo the first":
    withTempHome(tmpDir):
      # Neither finds a moerc.toml at its start.
      let
        a = loadConfigSources()
        b = loadConfigSources()
        one = newEditor(a.config, a.vr, a.sources)
        two = newEditor(b.config, b.vr, b.sources)
      one.config.standard.number = false
      check one.writeConfigFile().isOk
      two.config.standard.tabStop = 7
      check two.writeConfigFile().isOk
      check one.writeConfigFile().isOk
      check not savedConfig().standard.number
      check savedConfig().standard.tabStop == 7

  test "a moerc.toml that does not parse is not overwritten without force":
    const broken = "[Standard]\nnumber = false\ntabStop = \n"
    for atStart in [false, true]:
      checkpoint $atStart
      withLoadedEditor(configDir, first):
        let path = configDir / "moerc.toml"
        var e = first
        if not atStart:
          check e.writeConfigFile().isOk
        let backup =
          if atStart:
            ""
          else:
            readFile(path & ".bac")
        writeFile(path, broken)
        if atStart:
          let loaded = loadConfigSources()
          e = newEditor(loaded.config, loaded.vr, loaded.sources)
        e.config.standard.tabStop = 7
        let refused = e.writeConfigFile()
        check refused.isErr
        check refused.error.saveFailedMessage.startsWith(
          "Failed to save config: Failed to parse config file: "
        )
        check refused.error.reason.endsWith(" (add ! to overwrite the file)")
        check readFile(path) == broken
        if not atStart:
          check readFile(path & ".bac") == backup

        # Repaired outside, it is saved over as any other.
        writeFile(path, "[Standard]\nnumber = false\n")
        check e.writeConfigFile().isOk
        check not savedConfig().standard.number
        check savedConfig().standard.tabStop == 7

        writeFile(path, broken)
        check e.writeConfigFile(force = true).isOk
        check savedConfig().standard.tabStop == 7

  test "a moerc.toml the parser fails on is refused too":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const broken = "[QuickRun]\nentries = []\n\n[QuickRun.entries]\n"
      writeFile(path, broken)
      let refused = e.writeConfigFile()
      check refused.isErr
      check "(4) not valid TOML" in refused.error.reason
      check readFile(path) == broken

  test "a moerc.toml the parser drops a part of is refused too":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const lossy =
        "[Lsp.rust]\nsettings = { check.command = \"clippy\", check.features = \"all\" }\n"
      writeFile(path, lossy)
      e.config.standard.tabStop = 7
      let refused = e.writeConfigFile()
      check refused.isErr
      check "Dotted keys" in refused.error.reason
      check readFile(path) == lossy

    for text in [
      "x = { a.b = 1, a.c = 2 }", "x = [{ \"a\".b = 1, a . c = 2 }]",
      "x = { a.b = { c.d = 1, 'c'.e = 2 } }", "x = { a.b.c = 1, a.b.d = 2 }",
      "s = \"\"\"\"{\"\"\"\" # {\nx = { a.b = \"}\", a.c = 2 }",
    ]:
      checkpoint text
      check "Dotted keys" in parsingLoss(text)
    for text in [
      "x = { a.b = 1 a.c = 2 }", "x = { a.b = \"}\" a.c = 2 }",
      "x = [{ a.b = [1, 2] a.c = { d = 1 } }]",
    ]:
      check "comma" in parsingLoss(text)
    for text in [
      "x = { a.b = 1 }", "x = { a.b = 1, c.b = 2 }", "a.b = 1\na.c = 2",
      "[t.a]\nb = 1\n[t.c]\nb = [1.5, 1.5]",
      "x = { a = { b = 1, c = 1 }, d = \"a.b = 1, a.c = 1\" }",
      "x = '{ a.b = 1, a.c = 2 }' # { a.b = 1, a.c = 2 }",
      "x = [{ a.b = 1 }, { a.c = 2 }]",
    ]:
      checkpoint text
      check parsingLoss(text) == ""

    for text in ["x = 07:32:00.05", "x = [1979-05-27T07:32:00.005Z]"]:
      checkpoint text
      check "fraction" in parsingLoss(text)
    for text in [
      "x = 07:32:00.5", "x = 07:32:00.50", "x = 07:32:00.0", "x = 07:32:00",
      "x = \"07:32:00.05\" # 07:32:00.05",
    ]:
      checkpoint text
      check parsingLoss(text) == ""

  test "a moerc.toml with a NUL byte is not cut there":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const text = "[Standard]\nnumber = false\n\0\n[Hook]\n"
      writeFile(path, text)
      e.config.standard.tabStop = 7
      let refused = e.writeConfigFile()
      check refused.isErr
      check "NUL" in refused.error.reason
      check readFile(path) == text

  test "a save that changes nothing leaves a file that cannot be rewritten":
    for text in [
      "[Lsp.rust]\nsettings = { check.command = \"clippy\", check.features = \"all\" }\n",
      "[Lsp.rust.settings]\nat = 07:32:00.05\n",
      "[Standard]\nnumber = false\n\0\n[Hook]\n",
    ]:
      checkpoint text
      withLoadedEditor(configDir, e):
        let path = configDir / "moerc.toml"
        writeFile(path, text)
        check e.writeConfigFile().isOk
        check readFile(path) == text

  when defined(posix):
    test "the backup is no more readable than moerc.toml":
      withLoadedEditor(configDir, e):
        let
          path = configDir / "moerc.toml"
          backup = path & ".bac"
        writeFile(path, "[Standard]\nnumber = false\n")
        setFilePermissions(path, {fpUserRead, fpUserWrite})
        removeFile(backup)
        check e.writeConfigFile().isOk
        check getFilePermissions(backup) == {fpUserRead, fpUserWrite}

        # One left by an older version.
        setFilePermissions(backup, {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead})
        check e.writeConfigFile().isOk
        check getFilePermissions(backup) == {fpUserRead, fpUserWrite}

  test "a moerc.toml broken while reloading is not saved over either":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      e.config.standard.liveReloadOfConf = true
      writeFile(path, "[Standard]\nnumber = \n")
      e.checkConfigNow()
      check "Failed to parse" in e.state.statusMessage
      check e.writeConfigFile().isErr
      check readFile(path) == "[Standard]\nnumber = \n"

  test "a save before a reload keeps both changes, and the reload loads them":
    withTempHome(tmpDir):
      let path = tmpDir / ".config/moe/moerc.toml"
      const watched =
        "[Theme]\nkind = \"default\"\n\n[Standard]\nliveReloadOfConf = true\n"
      createDir(path.parentDir)
      writeFile(path, watched)
      let
        loaded = loadConfigSources()
        e = newEditor(loaded.config, loaded.vr, loaded.sources)
      e.config.standard.tabStop = 7
      writeFile(path, watched & "number = false\n")
      check e.writeConfigFile().isOk
      check e.config.standard.number
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check not e.config.standard.number
      check e.config.standard.tabStop == 7
      e.checkConfigNow()
      check e.state.statusMessage == ""

  when defined(posix):
    test "a save needs no write access to the dir once the backup is there":
      if geteuid() == 0:
        skip()
      else:
        withLoadedEditor(configDir, e):
          check e.writeConfigFile().isOk
          e.config.standard.tabStop = 7
          let permissions = getFilePermissions(configDir)
          setFilePermissions(configDir, {fpUserRead, fpUserExec})
          let saved = e.writeConfigFile()
          setFilePermissions(configDir, permissions)
          check saved.isOk
          check savedConfig().standard.tabStop == 7

  when defined(linux):
    var RLIMIT_FSIZE {.importc, header: "<sys/resource.h>".}: cint

    test "a save that cannot be written whole leaves the file as it was":
      for linked in [false, true]:
        checkpoint $linked
        withLoadedEditor(configDir, e):
          let path = configDir / "moerc.toml"
          const before = "[Standard]\nnumber = false\ntabStop = 7\nsmartcase = false\n"
          if linked:
            moveFile(path, configDir / "real.toml")
            createSymlink(configDir / "real.toml", path)
          writeFile(path, before)
          e.config.standard.ignorecase = not e.config.standard.ignorecase
          # As a full disk stops it.
          var old: RLimit
          require getrlimit(RLIMIT_FSIZE, old) == 0
          let ignored = signal(SIGXFSZ, SIG_IGN)
          var short = old
          short.rlim_cur = before.len
          require setrlimit(RLIMIT_FSIZE, short) == 0
          let failed = e.writeConfigFile()
          require setrlimit(RLIMIT_FSIZE, old) == 0
          discard signal(SIGXFSZ, ignored)
          check failed.isErr
          check readFile(path) == before
          check readFile(path & ".bac") == before

          check e.writeConfigFile().isOk
          check symlinkExists(path) == linked
          check savedConfig().standard.tabStop == 7
          check not savedConfig().standard.smartcase
          check savedConfig().standard.ignorecase == e.config.standard.ignorecase
          for kind, file in walkDir(configDir):
            check ".moe.tmp." notin file

    test "a save that cannot back the file up whole leaves it as it was":
      withLoadedEditor(configDir, e):
        let
          path = configDir / "moerc.toml"
          before = readFile(path)
        e.config.standard.tabStop = 7
        var old: RLimit
        require getrlimit(RLIMIT_FSIZE, old) == 0
        let ignored = signal(SIGXFSZ, SIG_IGN)
        var short = old
        short.rlim_cur = 10
        require setrlimit(RLIMIT_FSIZE, short) == 0
        let failed = e.writeConfigFile()
        require setrlimit(RLIMIT_FSIZE, old) == 0
        discard signal(SIGXFSZ, ignored)
        check failed.isErr
        check failed.error.backupFailed
        check readFile(path) == before

    test "a file that cannot be written back is written whole by the next save":
      withLoadedEditor(configDir, e):
        let path = configDir / "moerc.toml"
        e.config.standard.number = false
        check e.writeConfigFile().isOk
        let before = readFile(path)
        copyFile(path, path & ".bac")
        var old: RLimit
        require getrlimit(RLIMIT_FSIZE, old) == 0
        let ignored = signal(SIGXFSZ, SIG_IGN)
        var short = old
        short.rlim_cur = 25
        require setrlimit(RLIMIT_FSIZE, short) == 0
        let failed = writeOrRestore(path, before & "\n")
        require setrlimit(RLIMIT_FSIZE, old) == 0
        discard signal(SIGXFSZ, ignored)
        check failed.isErr
        check failed.error.endsWith("the previous content is in " & path & ".bac")
        check readFile(path) == ""

        check e.writeConfigFile().isOk
        check readFile(path) == before
        check readFile(path & ".bac") == before

    test "a save after one that emptied the file keeps what changed outside":
      # As a disk that fills up once the backup is written.
      proc shrinkLimit(signal: cint) {.noconv.} =
        var limit: RLimit
        discard getrlimit(RLIMIT_FSIZE, limit)
        limit.rlim_cur = 10
        discard setrlimit(RLIMIT_FSIZE, limit)

      for reload in [false, true]:
        checkpoint $reload
        withLoadedEditor(configDir, e):
          let path = configDir / "moerc.toml"
          const outside = "[Standard]\nnumber = false\n"
          writeFile(path, outside)
          e.config.standard.tabStop = 7
          var old: RLimit
          require getrlimit(RLIMIT_FSIZE, old) == 0
          let before = signal(SIGXFSZ, shrinkLimit)
          var short = old
          short.rlim_cur = outside.len
          require setrlimit(RLIMIT_FSIZE, short) == 0
          let failed = e.writeConfigFile()
          require setrlimit(RLIMIT_FSIZE, old) == 0
          discard signal(SIGXFSZ, before)
          check failed.isErr
          check not failed.error.backupFailed
          check readFile(path) == ""
          check readFile(path & ".bac") == outside

          # Nor does another that fails, even one not looking at the file.
          let ignored = signal(SIGXFSZ, SIG_IGN)
          short.rlim_cur = 10
          require setrlimit(RLIMIT_FSIZE, short) == 0
          let forced = e.writeConfigFile(force = true)
          require setrlimit(RLIMIT_FSIZE, old) == 0
          discard signal(SIGXFSZ, ignored)
          check forced.isErr
          check readFile(path) == ""
          check e.state.timing.configSources.emptied == some(outside)

          if reload:
            # Reading the empty file does not forget it.
            let loaded = loadConfigSources(e.state.timing.configSources)
            check loaded.sources.emptied == some(outside)
          check e.writeConfigFile().isOk
          check not savedConfig().standard.number
          check savedConfig().standard.tabStop == 7

          # Emptied by someone else later, it holds nothing to keep.
          writeFile(path, "")
          check e.writeConfigFile().isOk
          check savedConfig().standard.number

    test "a first save that cannot be written whole leaves no file":
      withTempHome(tmpDir):
        let
          path = tmpDir / ".config/moe/moerc.toml"
          target = tmpDir / "real.toml"
        createDir(path.parentDir)
        createSymlink(target, path)
        let
          loaded = loadConfigSources()
          e = newEditor(loaded.config, loaded.vr, loaded.sources)
        e.config.standard.tabStop = 7
        var old: RLimit
        require getrlimit(RLIMIT_FSIZE, old) == 0
        let ignored = signal(SIGXFSZ, SIG_IGN)
        var short = old
        short.rlim_cur = 200
        require setrlimit(RLIMIT_FSIZE, short) == 0
        let failed = e.writeConfigFile()
        require setrlimit(RLIMIT_FSIZE, old) == 0
        discard signal(SIGXFSZ, ignored)
        check failed.isErr
        check symlinkExists(path)
        check not fileExists(target)

        check e.writeConfigFile().isOk
        check fileExists(target)
        check savedConfig().standard.tabStop == 7

  test "the commands that write the config take a bang":
    withLoadedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      const broken = "[Standard]\nnumber = \n"

      proc run(command: string) =
        for ch in ":" & command:
          discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: $ch, modifiers: {}))
        discard e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

      run("config")
      check e.state.mode == EditorMode.Config
      for command in ["w", "putconfigfile", "wq", "x"]:
        checkpoint command
        writeFile(path, broken)
        run(command)
        check "add ! to overwrite the file" in e.state.statusMessage
        check e.state.mode == EditorMode.Config
        check readFile(path) == broken
      for command in ["w!", "putconfigfile!", "wq!"]:
        checkpoint command
        writeFile(path, broken)
        run(command)
        check readFile(path) != broken

  test "a save that ends with the settings in use is not a change":
    withWatchedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      for (tabStop, reloads) in [("3", false), ("3\nnumbr = true", true)]:
        checkpoint tabStop
        check e.writeConfigFile().isOk
        e.checkConfigNow()
        let saved = readFile(path)
        let line = "tabStop = " & $e.config.standard.tabStop
        check line in saved
        writeFile(path, saved.replace(line, "tabStop = " & tabStop))
        inc e.config.standard.tabStop, 5
        check e.writeConfigFile().isOk
        e.state.statusMessage = ""
        e.checkConfigNow()
        # What is wrong in the file is still for the load to report.
        check (e.state.statusMessage != "") == reloads

  test "writing the config from moe is not a change":
    withWatchedEditor(configDir, e):
      check e.writeConfigFile().isOk
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "an outside edit made just before moe writes the config is still seen":
    withWatchedEditor(configDir, e):
      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      check e.writeConfigFile().isOk
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

  test "writing the config keeps the theme `:theme` picked":
    withWatchedEditor(configDir, e):
      let themePath = configDir / "themes" / "other.toml"
      createDir(configDir / "themes")
      writeTheme(themePath, "#5fd7ff")
      e.pickTheme(themePath)
      check e.writeConfigFile().isOk

      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.theme.path == themePath

  test "an edit that keeps the size and the timestamp is still seen":
    withThemedEditor(true, configDir, themePath, e):
      # Whole seconds: setting the time drops the nanoseconds. Recent, so the
      # tick is still open when the snapshot is taken.
      let modTime = initTime(getTime().toUnix, 0)
      setLastModificationTime(themePath, modTime)
      discard e.putTheme(e.config.theme)
      writeTheme(themePath, "#ff0000")
      setLastModificationTime(themePath, modTime)
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "saving or touching a file without changing it is not a change":
    withThemedEditor(true, configDir, themePath, e):
      let keymap = configDir / "keybindings.toml"
      writeFile(keymap, "[Normal]\n")
      e.checkConfigNow()
      require e.state.statusMessage == "Configuration reloaded"
      let past = initTime(1_700_000_000, 0)
      setLastModificationTime(keymap, past)
      setLastModificationTime(themePath, past)
      e.checkConfigNow()
      writeFile(keymap, "[Normal]\n")
      writeTheme(themePath, "#5fd7ff")
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "an unchanged file is not read again":
    withThemedEditor(true, configDir, themePath, e):
      let past = initTime(1_700_000_000, 0)
      setLastModificationTime(themePath, past)
      e.checkConfigNow()
      # Unreadable now: a read would see it as gone.
      setFilePermissions(themePath, {})
      defer:
        setFilePermissions(themePath, {fpUserRead, fpUserWrite})
      let before = e.stampOf(themePath)
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.stampOf(themePath).digest == before.digest

  test "a file timed ahead of the clock is not read again":
    withThemedEditor(true, configDir, themePath, e):
      setLastModificationTime(themePath, getTime() + initDuration(hours = 1))
      e.checkConfigNow()
      setFilePermissions(themePath, {})
      defer:
        setFilePermissions(themePath, {fpUserRead, fpUserWrite})
      let before = e.stampOf(themePath)
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.stampOf(themePath).digest == before.digest

  when defined(posix):
    test "a save that fails on the theme file keeps the theme `:theme` picked":
      if geteuid() == 0:
        skip()
      else:
        withWatchedEditor(configDir, e):
          createDir(configDir / "themes")
          # moerc.toml is written, then writing the theme fails.
          let unwritable = configDir / "themes" / "locked.toml"
          writeTheme(unwritable, "#00ff00")
          e.pickTheme(unwritable)
          var colors = themeColors
          colors[EditorColorPairIndex.keyword].foreground =
            ThemeColor(rgb: rgb("#0000ff"))
          setThemeColors(colors)
          setFilePermissions(unwritable, {fpUserRead})
          check e.writeConfigFile().isErr
          check unwritable in readFile(configDir / "moerc.toml")

          let picked = configDir / "themes" / "picked.toml"
          writeTheme(picked, "#ff0000")
          e.pickTheme(picked)
          writeFile(configDir / "keybindings.toml", "[Normal]\n")
          e.checkConfigNow()
          check e.state.statusMessage == "Configuration reloaded"
          check e.config.theme.path == picked

  test "a broken default theme file since deleted is created again":
    withTempHome(tmpDir):
      let
        configDir = tmpDir / ".config" / "moe"
        themePath = configDir / "themes" / "dark.toml"
        before = snapshotTheme()
      defer:
        restoreTheme(before)
      createDir(configDir / "themes")
      writeFile(themePath, "[Colors\n")
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"config\"\npath = \"" &
          themePath & "\"\n",
      )
      let
        loaded = loadConfigSources()
        e = newEditor(loaded.config, loaded.vr, loaded.sources)
      require themeInUse.kind == tkDefault

      removeFile(themePath)
      e.checkConfigNow()
      # Not yet: it may be written again in a moment.
      check not fileExists(themePath)
      e.checkConfigNow()
      check fileExists(themePath)
      check themeInUse == ThemeConfig(kind: tkConfig, path: themePath)
      check e.state.statusMessage == "Configuration reloaded"
      e.checkConfigNow()
      check e.state.statusMessage == ""

  when defined(posix):
    test "a default theme file that cannot be created is not a reload":
      if geteuid() == 0:
        skip()
      else:
        withTempHome(tmpDir):
          let
            configDir = tmpDir / ".config" / "moe"
            themes = configDir / "themes"
            before = snapshotTheme()
          createDir(themes)
          setFilePermissions(themes, {fpUserRead, fpUserExec})
          defer:
            setFilePermissions(themes, {fpUserRead, fpUserWrite, fpUserExec})
            restoreTheme(before)
          writeFile(
            configDir / "moerc.toml",
            "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"config\"\npath = \"" &
              themes / "dark.toml" & "\"\n",
          )
          let
            loaded = loadConfigSources()
            e = newEditor(loaded.config, loaded.vr, loaded.sources)
          require themeInUse.kind == tkDefault

          # Nothing in it loads.
          writeFile(configDir / "keybindings.toml", "[Normal\n")
          e.checkConfigNow()
          check e.state.statusMessage.len > 0
          check "Configuration reloaded" notin e.state.statusMessage

  test "a relative theme path that names no file is an error, not a new theme":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", "")
      var vr = newValidationResult()
      var config = newEditorConfig()
      config.theme.kind = tkConfig
      config.theme.path = "themes/missing.toml"
      initTheme(config, vr)
      check vr.hasErrors
      check not fileExists(configDir / "themes" / "missing.toml")

  test "a save does not create the theme a relative path names":
    withWatchedEditor(configDir, e):
      check e.putTheme(ThemeConfig(kind: tkConfig, path: "themes/missing.toml")).hasErrors
      check e.writeConfigFile().isOk
      check not fileExists(configDir / "themes" / "missing.toml")

  test "a reload while the theme in use is being written again keeps its colors":
    withThemedEditor(true, configDir, themePath, e):
      removeFile(themePath)
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check not fileExists(themePath)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

  test "a theme saved half-edited keeps the colors in use":
    withThemedEditor(true, configDir, themePath, e):
      writeFile(themePath, "[Colors\n")
      e.checkConfigNow()
      check e.state.statusMessage != "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))
      check fileExists(themePath)

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a theme edit is read even when moerc.toml fails to parse":
    withThemedEditor(true, configDir, themePath, e):
      let rc = readFile(configDir / "moerc.toml")
      writeFile(configDir / "moerc.toml", "[Standard\n")
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

      # Back as the settings in use have it: nothing new.
      writeFile(configDir / "moerc.toml", rc)
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a save while moerc.toml is missing goes to the dir it was in":
    withWatchedEditor(configDir, e):
      check e.configFilePath == configDir / "moerc.toml"
      let xdgDir = getEnv("HOME") / "xdg"
      createDir(xdgDir / "moe")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      removeFile(configDir / "moerc.toml")
      check e.configFilePath == configDir / "moerc.toml"
      check e.writeConfigFile().isOk
      check fileExists(configDir / "moerc.toml")
      check not fileExists(xdgDir / "moe" / "moerc.toml")

  test "keybindings.toml saved half-edited keeps the mappings in use":
    withWatchedEditor(configDir, e):
      let path = configDir / "keybindings.toml"
      writeFile(path, "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      require e.hasNormalMapping("Q")

      writeFile(path, "[Normal\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage.startsWith("Config error: keybindings")
      check e.hasNormalMapping("Q")
      # Reported once.
      e.checkConfigNow()
      check e.state.statusMessage == ""

      writeFile(path, "[Normal]\nW = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("W")
      check not e.hasNormalMapping("Q")

  test "keybindings.toml changing while moerc.toml is broken loads with the last good one":
    withWatchedEditor(configDir, e):
      let rc = configDir / "moerc.toml"
      writeFile(rc, "[Standard]\nliveReloadOfConf = true\nnumber = false\n")
      e.checkConfigNow()
      require not e.config.standard.number

      writeFile(rc, "[Standard\n")
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.hasNormalMapping("Q")
      check not e.config.standard.number
      check e.config.standard.liveReloadOfConf
      check "Failed to parse config file" in e.state.statusMessage

  test "a broken moerc.toml alone keeps session mappings":
    withWatchedEditor(configDir, e):
      check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") == ""
      writeFile(configDir / "moerc.toml", "[Standard\n")
      e.checkConfigNow()
      check e.state.statusMessage.startsWith("Config error: config: Failed to parse")
      check e.hasNormalMapping("Q")

  test "a broken moerc.toml with none read before changes nothing in use":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.standard.number = false
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())
      check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") == ""

      writeFile(configDir / "moerc.toml", "[Standard\n")
      e.checkConfigNow()
      check e.state.statusMessage.startsWith("Config error: config: Failed to parse")
      check e.config.standard.number == false
      check e.config.standard.liveReloadOfConf
      check e.hasNormalMapping("Q")
      # Where it is fixed.
      check e.configFilePath == configDir / "moerc.toml"

      writeFile(configDir / "moerc.toml", "[Standard]\nliveReloadOfConf = true\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number

  test "a broken keybindings.toml with none read before keeps session mappings":
    withWatchedEditor(configDir, e):
      check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") == ""
      writeFile(configDir / "keybindings.toml", "[Normal\n")
      e.checkConfigNow()
      check e.state.statusMessage.startsWith("Config error: keybindings:")
      check e.hasNormalMapping("Q")

  test "moerc.toml emptied for a moment is not loaded as the defaults":
    withWatchedEditor(configDir, e):
      let path = configDir / "moerc.toml"
      let saved = readFile(path)
      writeFile(path, "")
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.config.standard.liveReloadOfConf

      writeFile(
        path,
        saved.replace(
          "liveReloadOfConf = true\n", "liveReloadOfConf = true\ntabStop = 4\n"
        ),
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.tabStop == 4

  test "XDG and home moerc.toml: a moment without the XDG one moves nothing":
    withWatchedEditor(configDir, e):
      let xdgDir = getEnv("HOME") / "xdg"
      createDir(xdgDir / "moe" / "themes")
      putEnv("XDG_CONFIG_HOME", xdgDir)
      let xdgRc = xdgDir / "moe" / "moerc.toml"
      writeFile(xdgRc, "[Standard]\nliveReloadOfConf = true\n")
      e.watchConfigSources()
      require e.configFilePath == xdgRc

      removeFile(xdgRc)
      # Another change in the same check waits for the moment to pass, rather
      # than load with the home moerc.toml.
      writeFile(xdgDir / "moe" / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check not e.hasNormalMapping("Q")
      check e.configFilePath == xdgRc
      check resolveThemePath("themes/x.toml", e.state.timing.configSources.configDir) ==
        xdgDir / "moe" / "themes" / "x.toml"

      writeFile(xdgRc, "[Standard]\nliveReloadOfConf = true\ntabStop = 4\n")
      e.checkConfigNow()
      check e.config.standard.tabStop == 4
      check e.hasNormalMapping("Q")
      check e.configFilePath == xdgRc

  test "edits made while liveReloadOfConf was off are picked up once it is on":
    withWatchedEditor(configDir, e):
      e.config.standard.liveReloadOfConf = false
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check not e.hasNormalMapping("Q")

      e.config.standard.liveReloadOfConf = true
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")

  test "an editor given its config and saving it watches every file once on":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      var config = newEditorConfig()
      config.theme.kind = tkDefault
      let e = newEditor(config, newValidationResult())
      check e.writeConfigFile().isOk

      e.config.standard.liveReloadOfConf = true
      e.checkConfigNow()
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")

  test "a file back from a moment gone is not still pending":
    withWatchedEditor(configDir, e):
      let keymap = configDir / "keybindings.toml"
      let mappings = "[Normal]\nQ = \"save\"\n"
      writeFile(keymap, mappings)
      e.checkConfigNow()
      require e.hasNormalMapping("Q")

      writeFile(keymap, "")
      e.checkConfigNow()
      # keybindings.toml is back as moerc.toml goes for a moment.
      let rc = configDir / "moerc.toml"
      let saved = readFile(rc)
      writeFile(keymap, mappings)
      writeFile(rc, "")
      e.checkConfigNow()
      writeFile(rc, saved)
      writeFile(keymap, "")
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.hasNormalMapping("Q")

  test "an editor given its config sees the theme edited while it was off":
    withTempHome(tmpDir):
      let themePath = tmpDir / ".config" / "moe" / "themes" / "x.toml"
      createDir(themePath.parentDir)
      writeTheme(themePath, "#5fd7ff")
      var config = newEditorConfig()
      config.theme = ThemeConfig(kind: tkConfig, path: themePath)
      let e = newEditor(config, newValidationResult())
      require keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

      writeTheme(themePath, "#ff0000")
      e.config.standard.liveReloadOfConf = true
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a symlink pointed at another file with the same time and size":
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      let (a, b) = (tmpDir / "a.toml", tmpDir / "b.toml")
      writeFile(a, "[Standard]\nliveReloadOfConf = true\ntabStop = 2\n")
      writeFile(b, "[Standard]\nliveReloadOfConf = true\ntabStop = 4\n")
      let past = initTime(1_700_000_000, 0)
      setLastModificationTime(a, past)
      setLastModificationTime(b, past)
      let link = configDir / "moerc.toml"
      createSymlink(a, link)
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      require e.config.standard.tabStop == 2

      removeFile(link)
      createSymlink(b, link)
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.tabStop == 4

  test "moerc.toml and keybindings.toml edited between loading and starting":
    withWatchedEditor(configDir, e):
      discard e
      let loaded = loadConfigSources()
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      let started = newEditor(loaded.config, loaded.vr, loaded.sources)
      started.checkConfigNow()
      check started.state.statusMessage == "Configuration reloaded"
      check started.hasNormalMapping("Q")

  test "the theme is stamped from the content it was loaded from":
    withThemedEditor(true, configDir, themePath, e):
      check e.state.timing.configSources.theme.path == themePath
      check e.stampOf(themePath).digest == hash(readFile(themePath))

  test "an edit the check could not see is put in use with another change":
    withThemedEditor(true, configDir, themePath, e):
      # Long written, so the check trusts the time and the size.
      let past = initTime(1_700_000_000, 0)
      setLastModificationTime(themePath, past)
      e.checkConfigNow()
      # Same size and time: only the load that another change brings reads it.
      writeTheme(themePath, "#ff0000")
      setLastModificationTime(themePath, past)
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "a file broken where the check could not see is reported":
    withThemedEditor(true, configDir, themePath, e):
      let past = initTime(1_700_000_000, 0)
      setLastModificationTime(themePath, past)
      e.checkConfigNow()
      let content = readFile(themePath)
      writeFile(themePath, content.replace("[Colors]", "[Colors["))
      setLastModificationTime(themePath, past)
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage.startsWith("Configuration reloaded\n")
      check "Theme.path" in e.state.statusMessage
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

  test "a theme gone and then named another way is not created again":
    withThemedEditor(true, configDir, themePath, e):
      removeFile(themePath)
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == ""
      # The same file, as a `~` path.
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"config\"\n" &
          "path = \"~/.config/moe/themes/inside.toml\"\n",
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.theme.path == "~/.config/moe/themes/inside.toml"
      check not fileExists(themePath)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "a moerc.toml change says nothing of the files that did not change":
    withWatchedEditor(configDir, e):
      writeFile(configDir / "keybindings.toml", "[NoSuchMode]\n")
      e.checkConfigNow()
      check "NoSuchMode" in e.state.statusMessage

      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\nnumber = false\n\n" &
          "[Theme]\nkind = \"default\"\n",
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.number == false

  test "with no moerc.toml read, a save goes where one has appeared since":
    withTempHome(tmpDir):
      let xdgDir = tmpDir / "xdg"
      putEnv("XDG_CONFIG_HOME", xdgDir)
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      check e.configFilePath == xdgDir / "moe" / "moerc.toml"

      let homeDir = tmpDir / ".config" / "moe"
      createDir(homeDir)
      writeFile(homeDir / "moerc.toml", "")
      check e.configFilePath == homeDir / "moerc.toml"
      check e.writeConfigFile().isOk
      check not fileExists(xdgDir / "moe" / "moerc.toml")

  test "a relative theme is taken from the dir of the moerc.toml loaded":
    withTempHome(tmpDir):
      const moerc = "[Theme]\nkind = \"config\"\npath = \"themes/x.toml\"\n"
      let homeDir = tmpDir / ".config" / "moe"
      createDir(homeDir / "themes")
      writeTheme(homeDir / "themes" / "x.toml", "#5fd7ff")
      writeFile(homeDir / "moerc.toml", moerc)
      let first = loadConfigSources()
      discard newEditor(first.config, first.vr, first.sources)
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

      # Another editor, loaded from the XDG dir. What is wrong with that
      # theme is said at startup.
      let xdgDir = tmpDir / "xdg"
      let xdgTheme = xdgDir / "moe" / "themes" / "x.toml"
      createDir(xdgTheme.parentDir)
      writeTheme(xdgTheme, "#ff0000")
      writeFile(xdgTheme, readFile(xdgTheme) & "noSuchColor = { fg = \"#000000\" }\n")
      writeFile(xdgDir / "moe" / "moerc.toml", moerc)
      putEnv("XDG_CONFIG_HOME", xdgDir)
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))
      check "noSuchColor" in e.state.statusMessage

  when defined(posix):
    test "a FIFO is not read":
      withTempHome(tmpDir):
        let fifo = tmpDir / "fifo.toml"
        check mkfifo(fifo.cstring, 0o600) == 0
        check not statFile(fifo).exists

  when defined(moe.matter) or defined(features.moe.matter):
    template withGrammar(body: untyped) =
      withTempHome(tmpDir):
        let configDir = tmpDir / ".config" / "moe"
        createDir(configDir)
        let grammarPath {.inject.} = configDir / "nim.tmLanguage.json"
        writeFile(grammarPath, NimMatterGrammar)
        writeFile(
          configDir / "moerc.toml",
          "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"default\"\n\n" &
            "[Highlight]\nmatterGrammarFiles = [\"nim.tmLanguage.json\"]\n",
        )
        body

    test "a grammar edited after a reload that added it is still seen":
      withGrammar:
        var config = newEditorConfig()
        config.standard.liveReloadOfConf = true
        config.theme.kind = tkDefault
        let e = newEditor(config, newValidationResult())
        # The reload that adds the grammar.
        let rc = getEnv("HOME") / ".config" / "moe" / "moerc.toml"
        writeFile(rc, readFile(rc) & "\n")
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        writeFile(grammarPath, NimMatterGrammar & "\n")
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"

    test "a grammar missing at load and created later is loaded":
      withGrammar:
        removeFile(grammarPath)
        let loaded = loadConfigSources()
        let e = newEditor(loaded.config, loaded.vr, loaded.sources)
        require not e.config.highlight.matterGrammarSet.matterSupports(langNim)
        writeFile(grammarPath, NimMatterGrammar)
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        check e.config.highlight.matterGrammarSet.matterSupports(langNim)

    test "a grammar saved half-edited stays in use":
      withGrammar:
        let loaded = loadConfigSources()
        let e = newEditor(loaded.config, loaded.vr, loaded.sources)
        require e.config.highlight.matterGrammarSet.matterSupports(langNim)
        writeFile(grammarPath, "{")
        e.checkConfigNow()
        check "matterGrammarFiles" in e.state.statusMessage
        check e.config.highlight.matterGrammarSet.matterSupports(langNim)

    test "a grammar outside the config dir is not watched":
      withGrammar:
        let rc = getEnv("HOME") / ".config" / "moe" / "moerc.toml"
        writeFile(
          rc,
          readFile(rc).replace(
            "[\"nim.tmLanguage.json\"]", "[\"../shared.json\", \"nim.tmLanguage.json\"]"
          ),
        )
        let grammars = loadConfigSources().sources.files.filterIt(it.role == cfrGrammar)
        check grammars.mapIt(it.path) == @[grammarPath]

    test "a grammar entry outside the config dir is reported on the reload adding it":
      withGrammar:
        let loaded = loadConfigSources()
        let e = newEditor(loaded.config, loaded.vr, loaded.sources)
        let rc = getEnv("HOME") / ".config" / "moe" / "moerc.toml"
        writeFile(
          rc,
          readFile(rc).replace(
            "[\"nim.tmLanguage.json\"]", "[\"nim.tmLanguage.json\", \"../x.json\"]"
          ),
        )
        e.checkConfigNow()
        check "relative path inside" in e.state.statusMessage

    test "a broken moerc.toml says nothing again of the grammar entries it kept":
      withGrammar:
        let rc = getEnv("HOME") / ".config" / "moe" / "moerc.toml"
        writeFile(
          rc,
          readFile(rc).replace(
            "[\"nim.tmLanguage.json\"]", "[\"nim.tmLanguage.json\", \"../x.json\"]"
          ),
        )
        let loaded = loadConfigSources()
        require "relative path inside" in $loaded.vr.errors
        let e = newEditor(loaded.config, loaded.vr, loaded.sources)
        writeFile(rc, readFile(rc) & "[Standard\n")
        e.checkConfigNow()
        check "Failed to parse" in e.state.statusMessage
        check "relative path inside" notin e.state.statusMessage

    test "a grammar-only change keeps session mappings":
      withGrammar:
        let (config, vr) = loadConfig().get
        let e = newEditor(config, vr)
        check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "save") ==
          ""
        writeFile(grammarPath, NimMatterGrammar & "\n")
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"
        check e.keyBindingRegistry.runtimeMappings[EditorMode.Normal].anyIt(
          it.triggerKeys == parseKeyString("Q")
        )
        # Seen as of this reload, so not reloaded again.
        e.checkConfigNow()
        check e.state.statusMessage == ""

    test "a grammar edited between loading and starting is still seen":
      withGrammar:
        let loaded = loadConfigSources()
        writeFile(grammarPath, NimMatterGrammar & "\n")
        let e = newEditor(loaded.config, loaded.vr, loaded.sources)
        e.checkConfigNow()
        check e.state.statusMessage == "Configuration reloaded"

suite "editor_config_reload - loading and putting in use":
  template withRc(configDir: untyped, rc: string, body: untyped) =
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir)
      writeFile(configDir / "moerc.toml", rc)
      body

  test "a file gone when loaded, not when checked, drops the load":
    withRc(configDir, "[Standard]\n"):
      let rc = configDir / "moerc.toml"
      var inUse = loadConfigSources().sources
      # As an editor that deletes before writing leaves it, between the
      # check and the load.
      removeFile(rc)
      let loaded = loadConfigSources(inUse)
      check inUse.deferGone(loaded.sources)
      check inUse.files[inUse.find(rc)].pending
      check inUse.config.path == rc
      # Still gone at the next look: it is gone.
      check not inUse.deferGone(loaded.sources)

  test "a moerc.toml emptied stays in use":
    withRc(configDir, "[Standard]\nliveReloadOfConf = true\nnumber = false\n"):
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      writeFile(configDir / "moerc.toml", "")
      e.checkConfigNow()
      e.checkConfigNow()
      check e.state.statusMessage == ""
      check e.config.standard.liveReloadOfConf
      check e.config.standard.number == false

  test "a broken moerc.toml reports only that, not the issues of the one in use":
    withRc(configDir, "[Standard]\nliveReloadOfConf = true\nnoSuchKey = 1\n"):
      let loaded = loadConfigSources()
      require loaded.vr.errors.len > 0
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      writeFile(configDir / "moerc.toml", "[Standard\n")
      e.checkConfigNow()
      check "Failed to parse" in e.state.statusMessage
      check "noSuchKey" notin e.state.statusMessage

  test "a broken moerc.toml created earlier in the search order is the one to fix":
    withRc(configDir, "[Standard]\nliveReloadOfConf = true\nnumber = false\n"):
      let xdgDir = getEnv("HOME") / "xdg"
      putEnv("XDG_CONFIG_HOME", xdgDir)
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      require e.configFilePath == configDir / "moerc.toml"

      createDir(xdgDir / "moe")
      writeFile(xdgDir / "moe" / "moerc.toml", "[Standard\n")
      e.checkConfigNow()
      check "Failed to parse" in e.state.statusMessage
      # What the next start loads, so where `:moerc` and saves go; the
      # settings in use stay.
      check e.configFilePath == xdgDir / "moe" / "moerc.toml"
      check e.config.standard.number == false

      # keybindings.toml is still read and watched meanwhile. The moerc.toml
      # still broken was said when it broke.
      writeFile(configDir / "keybindings.toml", "[Normal]\nQ = \"save\"\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.hasNormalMapping("Q")
      check e.config.standard.number == false

      # Fixed, it takes over.
      writeFile(xdgDir / "moe" / "moerc.toml", "[Standard]\nliveReloadOfConf = true\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.configFilePath == xdgDir / "moe" / "moerc.toml"
      check e.config.standard.number

  test "a missing relative theme keeps colors edited in the Config view":
    withRc(configDir, "[Theme]\nkind = \"config\"\npath = \"themes/mine.toml\"\n"):
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      require "Theme.path" in e.state.statusMessage
      themeColors[EditorColorPairIndex.keyword].foreground =
        ThemeColor(rgb: rgb("#00ff00"))
      e.applyConfigSettings(e.config)
      check keywordFg() == ThemeColor(rgb: rgb("#00ff00"))

  test "a missing theme created later is read":
    withRc(
      configDir,
      "[Standard]\nliveReloadOfConf = true\n\n" &
        "[Theme]\nkind = \"config\"\npath = \"themes/mine.toml\"\n",
    ):
      let loaded = loadConfigSources()
      let e = newEditor(loaded.config, loaded.vr, loaded.sources)
      createDir(configDir / "themes")
      writeTheme(configDir / "themes" / "mine.toml", "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  when defined(posix):
    test "an unreadable keybindings.toml or moerc.toml is reported":
      if geteuid() == 0:
        skip()
      else:
        withRc(configDir, "[Standard]\n"):
          let keys = configDir / "keybindings.toml"
          writeFile(keys, "[Normal]\nQ = \"save\"\n")
          setFilePermissions(keys, {})
          var loaded = loadConfigSources()
          check loaded.vr.errors.anyIt("keybindings" in it.name)

          # Not skipped for the next one searched: the defaults, and an error.
          let xdgDir = getEnv("HOME") / "xdg"
          createDir(xdgDir / "moe")
          putEnv("XDG_CONFIG_HOME", xdgDir)
          let rc = xdgDir / "moe" / "moerc.toml"
          writeFile(rc, "[Standard]\nnumber = false\n")
          setFilePermissions(rc, {})
          loaded = loadConfigSources()
          check "Failed to read config file" in loaded.error
          check loaded.config.standard.number
          check loaded.sources.configDir == xdgDir / "moe"

suite "editor_config_reload - during a theme preview":
  template withPreview(configDir, themePath, e, body: untyped) =
    ## The theme in use is `themePath`; `:theme red` is on the command line.
    withTempHome(tmpDir):
      let configDir = tmpDir / ".config" / "moe"
      createDir(configDir / "themes")
      let themePath = configDir / "themes" / "inside.toml"
      writeTheme(themePath, "#5fd7ff")
      writeTheme(configDir / "themes" / "red.toml", "#aa0000")
      writeFile(
        configDir / "moerc.toml",
        "[Standard]\nliveReloadOfConf = true\n\n[Theme]\nkind = \"config\"\npath = \"" &
          themePath & "\"\n",
      )
      var config = newEditorConfig()
      config.standard.liveReloadOfConf = true
      config.theme.kind = tkConfig
      config.theme.path = themePath
      let e = newEditor(config, newValidationResult())
      e.press(":theme red")
      check isThemePreviewActive()
      check keywordFg() == ThemeColor(rgb: rgb("#aa0000"))
      body
      if isThemePreviewActive():
        e.press("<Esc>")

  test "the previewed theme is not watched":
    withPreview(configDir, themePath, e):
      writeTheme(configDir / "themes" / "red.toml", "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == ""

  test "moerc.toml changing leaves the theme in use once the preview ends":
    withPreview(configDir, themePath, e):
      writeFile(
        configDir / "moerc.toml",
        readFile(configDir / "moerc.toml").replace(
          "liveReloadOfConf = true\n", "liveReloadOfConf = true\ntabStop = 4\n"
        ),
      )
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.standard.tabStop == 4

      e.press("<Esc>")
      check not isThemePreviewActive()
      check e.config.theme.path == themePath
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))

  test "moerc.toml changing keeps the preview drawn":
    withPreview(configDir, themePath, e):
      writeFile(configDir / "moerc.toml", readFile(configDir / "moerc.toml") & "\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#aa0000"))

  test "the theme in use missing during the preview is not written over":
    withPreview(configDir, themePath, e):
      removeFile(themePath)
      writeFile(configDir / "moerc.toml", readFile(configDir / "moerc.toml") & "\n")
      # The moerc.toml change waits a check for the theme to come back.
      e.checkConfigNow()
      check e.state.statusMessage == ""
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check not fileExists(themePath)

  test "the theme in use edited during the preview is kept once it ends":
    withPreview(configDir, themePath, e):
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"

      # Not put back to the colors from before the edit.
      e.press("<Esc>")
      check not isThemePreviewActive()
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "the preview is drawn again on the next key after a reload":
    withPreview(configDir, themePath, e):
      writeTheme(themePath, "#ff0000")
      e.checkConfigNow()
      e.press("<Backspace>d")
      check keywordFg() == ThemeColor(rgb: rgb("#aa0000"))

      e.press("<Esc>")
      check keywordFg() == ThemeColor(rgb: rgb("#ff0000"))

  test "running the previewed `:theme` watches that theme":
    withPreview(configDir, themePath, e):
      e.press("<Enter>")
      check not isThemePreviewActive()
      let redPath = configDir / "themes" / "red.toml"
      check e.config.theme.path == redPath
      check keywordFg() == ThemeColor(rgb: rgb("#aa0000"))

      # Edited before the next check, as right after `:theme`.
      writeTheme(redPath, "#00ff00")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check keywordFg() == ThemeColor(rgb: rgb("#00ff00"))

  test "the preview touches neither the theme setting nor the theme file in use":
    withPreview(configDir, themePath, e):
      check e.config.theme.path == themePath
      check e.state.timing.configSources.theme.path == themePath
      e.press("<Esc>")
      check not isThemePreviewActive()
      check e.config.theme.path == themePath
      check e.state.timing.configSources.theme.path == themePath
      check keywordFg() == ThemeColor(rgb: rgb("#5fd7ff"))
