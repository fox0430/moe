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

## Helpers shared by the test_handler*.nim files.

import std/[unittest, options, tables, os, times, posix, deques, monotimes, json]

import pkg/chronos
import ../src/moepkg/path_key
import ../src/moepkg/celina_backend
import pkg/celina/core/mouse_logic
import clipboard_test_helper
import
  ../src/moepkg/
    [buffer, types, modes, registers, editor, config, key_bindings, key_router]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/terminal/ansi_parser
import ../src/moepkg/hit_enter

proc showMessages*(e: Editor, lines: seq[string]) =
  ## Put up temporary messages as a listing does, on the editor's screen.
  e.state.ui.showTempMessages(lines, tempMessageRows(e.screenSize.height))

proc createTestEditorWithBuffer*(content: string): Editor =
  ## Create a minimal editor for mouse scroll testing, its window on the top
  ## row with the tab line hidden.
  let config = newEditorConfig()
  config.standard.mouse = true
  config.tabLine.enable = false
  result = newEditor(config)
  let buf = newTextBuffer(content)
  result.windowManager.windows[0].setTab(buf)
  result.windowManager.windows[0].viewport =
    ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
  result.motionController.viewportManager.viewport = result.viewport
  result.motionController.bindToWindow(result.activeWindow)
  result.state.mode = EditorMode.Normal

template withFakePrimary*(text: string, body: untyped) =
  ## Run `body` with a fake xclip whose PRIMARY holds `text`, so the test never
  ## touches the real selection that other test processes write to. A middle
  ## click with nothing to paste is a no-op by design, so each paste assertion
  ## needs a selection behind it. `body` must not `require`: its quit skips
  ## the cleanup.
  let fakeDir = installFakeClipboardTool(text)
  if fakeDir.len == 0:
    skip()
  else:
    try:
      # Shown only when a check fails: each read spawns /bin/sh, which a
      # loaded box can starve past the paste's single 500 ms read.
      checkpoint(
        "PRIMARY is served by a fake xclip; a 'Timed out' paste failure " &
          "means its shell spawn was starved"
      )
      body
    finally:
      removeFakeClipboardTool(fakeDir)

proc createTestEditorForMiddleClick*(content: string): Editor =
  let config = newEditorConfig()
  config.standard.mouse = true
  config.clipboard.enable = true
  config.clipboard.tool = cbtXclip
  config.tabLine.enable = false
  result = newEditor(config)
  let buf = newTextBuffer(content)
  result.windowManager.windows[0].setTab(buf)
  result.windowManager.windows[0].viewport =
    ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
  result.motionController.viewportManager.viewport = result.viewport
  result.syncActiveWindow()
  result.state.mode = EditorMode.Normal

proc middleClickInWindow*(e: Editor, row = 2, col = 5) =
  ## Middle-click inside the active window's text area. The cell matters: the
  ## click picks the paste target, not the focused window.
  e.middleClickPaste(row, col)

proc makeMiddleClickEvent*(x, y: int): Event =
  Event(
    kind: EventKind.Mouse,
    mouse: MouseEvent(
      kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Middle, x: x, y: y
    ),
  )

proc enterRecentFileWith*(e: Editor, paths: seq[string]) =
  ## Enter Recent File mode in a split window with a fixed entry list.
  check e.enterRecentFileMode().isOk
  check e.activeWindow.modeState.kind == mskRecentFile
  e.activeWindow.modeState.recentFile.items = @[]
  for p in paths:
    e.activeWindow.modeState.recentFile.items.add RecentFileEntry(path: p)
  e.activeWindow.modeState.recentFile.selectedIndex = 0
  e.state.mode = EditorMode.RecentFile
  e.activeWindow.mode = EditorMode.RecentFile

proc typeKeys*(e: Editor, keys: string): bool =
  ## False when any key ended the editor.
  for ch in keys:
    if not e.handleKeyCombo(KeyCombo(isSpecial: false, char: $ch, modifiers: {})):
      return false
  true
