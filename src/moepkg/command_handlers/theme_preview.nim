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

## Live theme preview: while the command line holds `:theme {name}` naming a
## theme, the editor is drawn in it. Leaving the line puts the theme back, and
## running it applies the theme as `:theme` always does.

import std/options

import ../[editor, types, config_loader, config_sources, command_line, color]
from ../theme import DefaultThemeName, findUserTheme
import handler_result

type ThemePreview = object
  original: ThemeSnapshot # The theme before the preview
  shown: string # The `:theme` name the preview is for
  generation: int # `themeGeneration` once shown

# The theme is global, and so is its preview.
var preview: Option[ThemePreview]

proc isThemePreviewActive*(): bool =
  preview.isSome

proc typedThemeName(e: Editor): string =
  ## The name Enter would have moe load with `:theme`, or "" for another
  ## command or one the host handles.
  let parsed = e.commandLineParser.parseCommandLine(e.state.commandLine)
  if parsed.abbreviatedAction.get(parsed.action) != claTheme or parsed.args.len == 0:
    return ""
  let name = parsed.args[0]
  if e.hostTakesCommand(parsed) or
      e.hostTakesResult(HandlerResult(kind: hrTheme, hrThemeName: name)):
    return ""
  name

proc themeConfigOf(name: string): Option[ThemeConfig] =
  ## What `:theme name` would load, or none when it names no theme.
  if name == DefaultThemeName:
    return some(ThemeConfig(kind: tkDefault))
  let path = findUserTheme(name)
  if path.len > 0:
    return some(ThemeConfig(kind: tkConfig, path: path))

proc endThemePreview*() =
  ## Put back the theme from before the preview. A theme loaded meanwhile by
  ## other means stays. Running the line's `:theme` then loads it again, as
  ## the preview never touches the theme setting.
  if preview.isSome:
    if themeGeneration() == preview.get.generation:
      restoreTheme(preview.get.original)
    preview = none(ThemePreview)

proc updateThemePreview*(e: Editor) =
  ## Follow the command line with the preview. Call once the keys at hand are
  ## all read, as Vim's incsearch waits for typeahead to run out.
  let name = e.typedThemeName
  if preview.isSome and preview.get.shown == name and
      themeGeneration() == preview.get.generation:
    return
  let target = themeConfigOf(name)
  if target.isNone:
    endThemePreview()
    return
  if preview.isNone or themeGeneration() != preview.get.generation:
    preview = some(ThemePreview(original: snapshotTheme()))

  var vr = newValidationResult()
  if not showTheme(target.get, e.state.timing.configSources.configDir, vr) or
      vr.hasErrors:
    # As `:theme` keeps the theme it cannot load cleanly.
    restoreTheme(preview.get.original)
  preview.get.shown = name
  preview.get.generation = themeGeneration()
