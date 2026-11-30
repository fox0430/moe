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

import std/[unittest, os, monotimes, times, strutils]

import pkg/results

import
  ../src/moepkg/
    [editor, config, config_loader, editor_config_reload, lsp_integration, types]
import ../src/moepkg/color {.all.}
import ../src/moepkg/types/editor_types
import config_test_helper

proc createTestEditor(): Editor =
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  let vr = newValidationResult()
  result = newEditor(config, vr)

proc pastMonoTime(ms: int64): MonoTime =
  getMonoTime() - initDuration(milliseconds = ms)

proc writeTheme(path, keywordFg: string) =
  writeFile(path, "[Colors]\nkeyword = { fg = \"" & keywordFg & "\" }\n")

proc keywordFg(): ThemeColor =
  themeColors[EditorColorPairIndex.keyword].foreground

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

  test "does not touch the clipboard tool when clipboard is disabled":
    let e = createTestEditor()
    var newConfig = newEditorConfig()
    newConfig.clipboard.enable = false
    newConfig.clipboard.tool = cbtXsel
    let before = e.state.registers.clipboardTool
    e.applyConfigSettings(newConfig)
    check e.state.registers.clipboardTool == before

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
    check e.activeBuffer.inTransaction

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
      e.state.timing.lastConfigModTime = times.Time()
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
      e.state.timing.lastConfigModTime = times.Time()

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
      e.state.timing.lastConfigModTime = times.Time()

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
      e.state.timing.lastConfigModTime = times.Time()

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
      e.state.timing.lastConfigModTime = times.Time()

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
      e.state.timing.lastConfigModTime = times.Time()

      e.maybeReloadConfig()

      # Not reloaded, and where the file breaks is shown in full.
      check e.state.statusMessage.startsWith("Config error: config: Failed to parse")
      check "moerc.toml(" in e.state.statusMessage
      e.state.statusMessage = ""
      e.state.timing.lastConfigCheck = pastMonoTime(3000)
      e.maybeReloadConfig()
      check e.state.statusMessage == ""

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
