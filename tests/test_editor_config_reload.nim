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

import std/[unittest, os, monotimes, times, strutils, sequtils, tables, hashes]

import pkg/results

import
  ../src/moepkg/
    [editor, config, config_loader, editor_config_reload, lsp_integration, types]
import ../src/moepkg/color {.all.}
import ../src/moepkg/types/editor_types
import ../src/moepkg/[config_dir, config_sources, key_bindings, registers]
import ../src/moepkg/command_handlers/[config_ops, theme_preview]
import ../src/moepkg/handler
import config_test_helper, vim_like_test_helper

when defined(posix):
  import std/posix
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

  test "a save that fails on the theme file keeps the theme `:theme` picked":
    withWatchedEditor(configDir, e):
      createDir(configDir / "themes")
      # moerc.toml is written, then writing the theme fails.
      let unwritable = configDir / "themes" / "dir.toml"
      createDir(unwritable)
      e.config.theme.kind = tkConfig
      e.config.theme.path = unwritable
      check e.writeConfigFile().isErr
      check unwritable in readFile(configDir / "moerc.toml")

      let picked = configDir / "themes" / "picked.toml"
      writeTheme(picked, "#ff0000")
      e.pickTheme(picked)
      writeFile(configDir / "keybindings.toml", "[Normal]\n")
      e.checkConfigNow()
      check e.state.statusMessage == "Configuration reloaded"
      check e.config.theme.path == picked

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
