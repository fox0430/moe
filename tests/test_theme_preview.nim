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

## The theme a `:theme` line names is drawn before the line runs.

import std/[os, unittest]
import pkg/results

import ../src/moepkg/[editor, types, color, config_loader, command_line, key_bindings]
import ../src/moepkg/config_mode
import ../src/moepkg/command_handlers/handler_result
import ../src/moepkg/handler {.all.}
import ../src/moepkg/command_handlers/theme_preview
from ../src/moepkg/command_handlers/editor_ops import applyThemeCommand
from ../src/moepkg/theme import OneDarkColors
import vim_like_test_helper, config_test_helper

proc press(e: Editor, spec: string) =
  for key in keysOf(spec):
    discard e.handleKeyCombo(key)

proc writeTheme(home, name, bg: string) =
  let dir = home / ".config" / "moe" / "themes"
  createDir(dir)
  writeFile(
    dir / (name & ".toml"),
    "[Colors]\ndefault = { fg = \"#eeeeee\", bg = \"" & bg & "\" }\n",
  )

proc background(): Rgb =
  themeColors[EditorColorPairIndex.default].background.rgb

proc newPreviewEditor(): Editor =
  result = newVimLikeEditor(@["hello"], 0, 0)
  result.config.theme = ThemeConfig(kind: tkDefault)
  # Whatever the terminal running the tests has.
  result.config.standard.colorMode = cm24bit
  useColorMode(cm24bit)
  initTheme(result.config)

suite "Theme preview on the command line":
  test "The named theme is drawn, and Esc puts the theme back":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      let original = background()

      e.press(":theme re")
      check background() == original
      check not isThemePreviewActive()

      e.press("d")
      check background() == rgb("#aa0000")
      check e.config.theme == ThemeConfig(kind: tkDefault)

      e.press("<Esc>")
      check not e.state.isCommandOverlay
      check background() == original
      check not isThemePreviewActive()

  test "A preview leaves the theme in use and saves nothing over its file":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      writeTheme(home, "blue", "#0000aa")
      let
        e = newPreviewEditor()
        bluePath = home / ".config" / "moe" / "themes" / "blue.toml"
      e.config.theme = ThemeConfig(kind: tkConfig, path: bluePath)
      initTheme(e.config)

      for name in ["red", "default"]:
        e.press(":theme " & name)
        check isThemePreviewActive()
        check themeInUse == e.config.theme
        removeFile(bluePath)
        check saveConfigToToml(e.config, home / "moerc.toml").isOk
        check not fileExists(bluePath)
        e.press("<Esc>")
        check background() == rgb("#0000aa")

  test "Color rows stay listed and selected through a preview":
    withTempHome(home):
      writeTheme(home, "blue", "#0000aa")
      let e = newPreviewEditor()
      e.config.theme = ThemeConfig(
        kind: tkConfig, path: home / ".config" / "moe" / "themes" / "blue.toml"
      )
      initTheme(e.config)
      let state = newConfigModeState(e.config)
      state.selectedIndex = state.items.high
      let selected = state.items[state.selectedIndex].displayName

      e.press(":theme default")
      check isThemePreviewActive()
      discard state.refreshItems()
      check state.items[state.selectedIndex].displayName == selected
      check state.items[state.selectedIndex].kind == cvkColor
      e.press("<Esc>")

  test "Color rows of a default theme not named stay listed through a preview":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      e.config.theme = ThemeConfig(kind: tkConfig)
      initTheme(e.config)
      e.applyThemeCommand("")
      check e.state.statusMessage == "default"
      let
        state = newConfigModeState(e.config)
        rows = state.items.len
      check state.items[^1].kind == cvkColor

      e.press(":theme red")
      check isThemePreviewActive()
      discard state.refreshItems()
      check state.items.len == rows
      check saveConfigToToml(e.config, home / "moerc.toml").isOk
      check e.config.theme.path == ""
      e.press("<Esc>")
      check themeColors == OneDarkColors

  test "Enter applies the previewed theme":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()

      e.press(":theme red<Enter>")
      check not isThemePreviewActive()
      check background() == rgb("#aa0000")
      check e.config.theme.kind == tkConfig
      check e.config.theme.path == home / ".config" / "moe" / "themes" / "red.toml"
      check e.state.statusMessage == "Theme changed to: red"

  test "Tab through the completions previews each":
    withTempHome(home):
      writeTheme(home, "blue", "#0000aa")
      writeTheme(home, "brown", "#553300")
      let e = newPreviewEditor()
      let original = background()

      e.press(":theme b<Tab>")
      check e.state.input.line.text == "theme blue"
      check background() == rgb("#0000aa")

      e.press("<Tab>")
      check e.state.input.line.text == "theme brown"
      check background() == rgb("#553300")

      # Back to what was typed, which names no theme.
      e.press("<Tab>")
      check e.state.input.line.text == "theme b"
      check background() == original

  test "Erasing the name puts the theme back":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      let original = background()

      e.press(":theme red")
      check background() == rgb("#aa0000")
      e.press("<BS>")
      check background() == original
      check not isThemePreviewActive()
      e.press("<C-u>")
      check e.state.isCommandOverlay
      check background() == original

  test "default previews the built-in theme":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      e.press(":theme red<Enter>")

      e.press(":theme default")
      check background() == OneDarkColors[EditorColorPairIndex.default].background.rgb
      check e.config.theme.kind == tkConfig

      e.press("<Esc>")
      check background() == rgb("#aa0000")

  test "Another command with the theme's name previews nothing":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      let original = background()

      e.press(":e red")
      check background() == original
      check not isThemePreviewActive()

  test "A line Enter refuses previews nothing":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      let original = background()

      e.press(":theme! red")
      check background() == original
      check not isThemePreviewActive()
      e.press("<Enter>")
      check e.state.statusMessage == "E477: No ! allowed"
      check background() == original

  test "A theme loaded meanwhile stays after Esc":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      writeTheme(home, "blue", "#0000aa")
      let e = newPreviewEditor()

      e.press(":theme red")
      check background() == rgb("#aa0000")
      # As a reload of the config would.
      e.config.theme = ThemeConfig(
        kind: tkConfig, path: home / ".config" / "moe" / "themes" / "blue.toml"
      )
      initTheme(e.config)

      e.press("<Esc>")
      check background() == rgb("#0000aa")
      check not isThemePreviewActive()

  test "Keys a mapping runs preview only where it waits":
    withTempHome(home):
      writeTheme(home, "r", "#110000")
      writeTheme(home, "re", "#220000")
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      # `nnoremap Q :theme red<CR>` and `nnoremap K :theme re`
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Normal, "Q", ":theme Space red Enter", true
      ).len == 0
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Normal, "K", ":theme Space re", true
      ).len == 0

      # Only `:theme` loads the theme, not each name on the way.
      let before = themeGeneration()
      e.press("Q")
      check background() == rgb("#aa0000")
      check themeGeneration() == before + 1

      e.press("K")
      check e.state.isCommandOverlay
      check background() == rgb("#220000")

  test "A :theme the host handles previews nothing":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      let e = newPreviewEditor()
      let original = background()
      e.hostCommandFilter = proc(host: Editor, command: ParsedCommand): bool =
        command.action == claTheme
      e.press(":theme red")
      check background() == original
      check not isThemePreviewActive()
      e.press("<Esc>")

      e.hostCommandFilter = nil
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind == hrTheme
      e.press(":theme red")
      check background() == original
      check not isThemePreviewActive()

  test "A theme file gone before the preview is not written":
    withTempHome(home):
      let path = home / ".config" / "moe" / "themes" / "gone.toml"
      var vr = newValidationResult()
      check not showTheme(ThemeConfig(kind: tkConfig, path: path), home, vr)
      check not fileExists(path)

  test "A name with a path in it names no theme":
    withTempHome(home):
      writeTheme(home, "red", "#aa0000")
      createDir(home / "x")
      writeFile(home / "x" / "blue.toml", "[Colors]\ndefault = { bg = \"#0000aa\" }\n")
      let e = newPreviewEditor()
      let original = background()

      e.press(":theme ../../../x/blue")
      check background() == original
      e.press("<Enter>")
      check background() == original
      check e.config.theme.kind == tkDefault
