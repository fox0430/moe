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

## Tests for editor_render_views.nim

import std/[unittest, strutils, options, sequtils]

import ../src/moepkg/celina_backend

import
  ../src/moepkg/[
    editor, config, config_loader, config_mode, modes, types, buffer, render_utils,
    editor_window, editor_window_layout, macro_recording, viewer_mode, color,
    editor_display, handler, buffer_manager, buffer_listings, filer,
  ]
import ../src/moepkg/key_bindings except Command
import ../src/moepkg/types/config_mode_types
import ../src/moepkg/editor_render_views {.all.}
import ../src/moepkg/command_handlers/editor_ops
import ../src/moepkg/[hit_enter, tab_line, editor_redraw]

proc showMessages(e: Editor, lines: seq[string]) =
  ## Put up temporary messages as a listing does, on the editor's screen.
  e.state.ui.showTempMessages(lines, tempMessageRows(e.screenSize.height))

proc createTestEditor(tabLine = false): Editor =
  ## Create a minimal editor for testing. The windows start below the tab line,
  ## so whether it shows is set before they are laid out.
  let config = newEditorConfig()
  config.tabLine.enable = tabLine
  # Not the theme file of whoever runs the tests.
  config.theme.kind = tkDefault
  let vr = newValidationResult()
  result = newEditor(config, vr)
  # Clear any startup status message (e.g. theme validation errors) so it does
  # not overlay the status line in render-output assertions.
  result.state.statusMessage = ""

proc createTestBuffer(): Buffer =
  ## Create a minimal Celina Buffer for testing
  result = newBuffer(80, 24)
  result.area = Rect(x: 0, y: 0, width: 80, height: 24)

proc layoutAndRender(e: Editor, buffer: var Buffer) =
  ## The state-advancement pass (advanceLayoutForFrame: fit to the screen,
  ## viewport scroll, selection-cursor sync, screen cursor), then the read-only
  ## paint of renderSplitView, as the real `render` does.
  e.advanceLayoutForFrame(buffer)
  e.renderSplitView(buffer)

suite "updateViewportSize - Basic behavior":
  test "Update screenSize from buffer area":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 100, height: 50)

    e.screenSize.width = 80
    e.screenSize.height = 24

    let resized = e.updateViewportSize(buffer)

    check resized == true
    check e.screenSize.width == 100
    check e.screenSize.height == 50

  test "No resize when size unchanged":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 24)

    e.screenSize.width = 80
    e.screenSize.height = 24

    let resized = e.updateViewportSize(buffer)

    check resized == false
    check e.screenSize.width == 80
    check e.screenSize.height == 24

  test "Width change triggers resize":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.screenSize.width = 80
    e.screenSize.height = 24

    buffer.area = Rect(x: 0, y: 0, width: 120, height: 24)

    let resized = e.updateViewportSize(buffer)

    check resized == true
    check e.screenSize.width == 120
    check e.screenSize.height == 24

  test "Height change triggers resize":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.screenSize.width = 80
    e.screenSize.height = 24

    buffer.area = Rect(x: 0, y: 0, width: 80, height: 40)

    let resized = e.updateViewportSize(buffer)

    check resized == true
    check e.screenSize.width == 80
    check e.screenSize.height == 40

  test "Both dimensions change":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.screenSize.width = 80
    e.screenSize.height = 24

    buffer.area = Rect(x: 0, y: 0, width: 120, height: 40)

    let resized = e.updateViewportSize(buffer)

    check resized == true
    check e.screenSize.width == 120
    check e.screenSize.height == 40

  test "Update from zero size":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.screenSize.width = 0
    e.screenSize.height = 0

    buffer.area = Rect(x: 0, y: 0, width: 80, height: 24)

    let resized = e.updateViewportSize(buffer)

    check resized == true
    check e.screenSize.width == 80
    check e.screenSize.height == 24

  test "Does not modify active window viewport":
    ## Regression: updateViewportSize used to write to e.viewport which
    ## is a ref shared with the active window, corrupting its dimensions.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    # Set up vsplit so the active window has half-width viewport
    e.viewport.width = 80
    e.viewport.height = 23
    discard e.vsplit()
    check e.windowManager.windows.len == 2

    # Record active window viewport dimensions after split
    let activeWin = e.activeWindow
    let origWidth = activeWin.viewport.width
    let origHeight = activeWin.viewport.height
    check origWidth < 80 # Should be approximately half

    # Simulate screen update with full screen dimensions
    e.screenSize.width = origWidth # Set to current to avoid triggering resize
    e.screenSize.height = origHeight
    buffer.area = Rect(x: 0, y: 0, width: 200, height: 50)

    discard e.updateViewportSize(buffer)

    # screenSize should be updated
    check e.screenSize.width == 200
    check e.screenSize.height == 50

    # Active window viewport must NOT be overwritten
    check activeWin.viewport.width == origWidth
    check activeWin.viewport.height == origHeight

suite "renderSplitView - Basic behavior":
  test "Render single window":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    # Should not crash with single window
    e.layoutAndRender(buffer)

  test "Render single window with resize":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    # Test resize handling
    e.layoutAndRender(buffer)

  test "Screen cursor is set after render":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    e.layoutAndRender(buffer)

    # Screen cursor should be set
    check e.state.screenCursor.x >= 0
    check e.state.screenCursor.y >= 0

  test "Render with tab line enabled":
    let e = createTestEditor(tabLine = true)
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 22

    e.layoutAndRender(buffer)

    # The only buffer, which the window shows.
    check buffer[0, 0].style == getThemeStyle(EditorColorPairIndex.currentTab)

  test "Render with tab line disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showTabLine = false

    e.layoutAndRender(buffer)

  test "Render with multi status line enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.multiStatusLine = true

    e.layoutAndRender(buffer)

  test "Render with line wrap enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.lineWrap = true

    e.layoutAndRender(buffer)

  test "Render with line wrap disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.lineWrap = false

    e.layoutAndRender(buffer)

  test "Window viewport syncs with editor viewport":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 100
    e.viewport.height = 50

    # Single window should sync its viewport
    e.layoutAndRender(buffer)

    check e.windowManager.windows.len == 1
    check e.windowManager.windows[0].viewport.width == 100
    check e.windowManager.windows[0].viewport.height == 50

suite "renderBottomLines - Normal mode":
  test "Render status message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "Test status message"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Render empty status message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = ""

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Render multi-line status message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "Line 1\nLine 2\nLine 3"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

suite "renderBottomLines - Command mode":
  test "Render command line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    e.state.input.line.text = "write"
    e.state.input.line.cursor = 5 # 0-based after ":", max = runeLen - 1

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Cursor should be positioned at end of command text
    check e.state.screenCursor.x == 6 # displayWidthUpTo(":write", 6)
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render empty command line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    e.state.input.line.text = ""
    e.state.input.line.cursor = 0

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check e.state.screenCursor.x == 1 # After ":"
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render long command":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    e.state.input.line.text = "set tabstop=4 shiftwidth=4 expandtab"
    e.state.input.line.cursor = 36 # 0-based after ":", max = runeLen - 1

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check e.state.screenCursor.x == 37
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render command with wide characters":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    # "あいう" are 3 characters, each with display width 2
    e.state.input.line.text = "あいう"
    e.state.input.line.cursor = 3 # After all 3 wide chars

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # ":" = 1 column, "あいう" = 6 columns, total = 7
    check e.state.screenCursor.x == 7
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render command with mixed ASCII and wide characters":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    # "eあb" = 'e'(1) + 'あ'(2) + 'b'(1) = 4 display columns
    e.state.input.line.text = "eあb"
    e.state.input.line.cursor = 2 # After "eあ"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # ":" = 1 column, "eあ" = 3 columns, total = 4
    check e.state.screenCursor.x == 4
    check e.state.screenCursor.y == buffer.area.height - 1

suite "renderBottomLines - Search mode":
  test "Render forward search":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterSearchOverlay(Forward)
    e.state.input.line.text = "pattern"
    e.state.input.line.cursor = 7

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Cursor at end of search prompt
    check e.state.screenCursor.x == 8 # "/pattern".len
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render backward search":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterSearchOverlay(Backward)
    e.state.input.line.text = "test"
    e.state.input.line.cursor = 4

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Cursor at end of search prompt
    check e.state.screenCursor.x == 5 # "?test".len
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render empty search":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterSearchOverlay(Forward)
    e.state.input.line.text = ""

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check e.state.screenCursor.x == 1 # Just "/"
    check e.state.screenCursor.y == buffer.area.height - 1

suite "renderBottomLines - Rename mode":
  test "Render rename prompt":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterRenameOverlay("newName", 0, 0)

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Cursor at end of rename prompt
    check e.state.screenCursor.x == 15 # "Rename: newName".len
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render empty rename":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterRenameOverlay("", 0, 0)

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check e.state.screenCursor.x == 8 # "Rename: ".len
    check e.state.screenCursor.y == buffer.area.height - 1

proc rowText(buffer: Buffer, y: int, length: int): string =
  ## Collect the symbols of a buffer row for content assertions
  for x in 0 ..< length:
    result.add buffer[x, y].symbol

suite "renderBottomLines - Wrapped overlay input":
  test "Long command input wraps onto a second row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    # ":" + 80 chars = 81 columns -> 2 rows at width 80
    e.state.input.line.text = "a".repeat(80)
    e.state.input.line.cursor = 80 # cursor at end

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Rows 22-23 hold the wrapped input, status line is pushed up to row 21
    check rowText(buffer, 22, 80) == ":" & "a".repeat(79)
    check rowText(buffer, 23, 2) == "a "
    # Cursor lands after the overflowed char on the second row
    check e.state.screenCursor.x == 1
    check e.state.screenCursor.y == 23

  test "A wait notice takes the row over the command that started it":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    e.state.input.line.text = "w"
    e.state.ui.waitNotice = "running"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 23, 9) == "running  "

  test "Cursor at the exact right edge grows an extra row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    # ":" + 79 chars = exactly 80 columns; the cursor cell overflows
    e.state.input.line.text = "a".repeat(79)
    e.state.input.line.cursor = 79

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 22, 80) == ":" & "a".repeat(79)
    # Second row is blank, holding only the cursor cell
    check rowText(buffer, 23, 3) == "   "
    check e.state.screenCursor.x == 0
    check e.state.screenCursor.y == 23

  test "Input exceeding the height cap scrolls to keep the cursor visible":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterCommandOverlay()
    # 1 + 12*80 columns -> 13 wrap rows, capped at MaxStatusMessageLines (10)
    e.state.input.line.text = "a".repeat(80 * 12)
    e.state.input.line.cursor = 80 * 12

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Area occupies rows 14-23; the first 3 wrap rows are scrolled out
    check rowText(buffer, 14, 80) == "a".repeat(80)
    # Cursor on the last row, one column past the final char
    check e.state.screenCursor.x == 1
    check e.state.screenCursor.y == 23

  test "Long search input wraps with the prompt char":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.enterSearchOverlay(Forward)
    e.state.input.line.text = "x".repeat(85)
    e.state.input.line.cursor = 85

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 22, 80) == "/" & "x".repeat(79)
    check rowText(buffer, 23, 7) == "x".repeat(6) & " "
    check e.state.screenCursor.x == 6
    check e.state.screenCursor.y == 23

  test "Multi-line message rows land in the grown area":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "Line 1\nLine 2\nLine 3"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 21, 6) == "Line 1"
    check rowText(buffer, 22, 6) == "Line 2"
    check rowText(buffer, 23, 6) == "Line 3"

suite "renderBottomLines - Status line visibility":
  test "Render with single window":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal

    # Single window always renders status line
    check e.windowManager.windows.len == 1
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Render with multi status line disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.multiStatusLine = false

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

suite "renderBottomLines - Recording label":
  test "Stays on the status line while it is shown":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.multiStatusLine = false
    e.state.pendingInput.macroState.startRecording('a')

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 22, 80).count("recording @a") == 1

  test "Stays off the command line while a window status line holds it":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.multiStatusLine = true
    e.state.pendingInput.macroState.startRecording('a')

    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 22, 80).count("recording @a") == 1
    check rowText(buffer, 22, 8) == " NORMAL "

  test "Takes the command line while the status line is hidden":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = false
    e.state.pendingInput.macroState.startRecording('a')

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 23, 13) == "recording @a "
    check buffer[79, 23].style == commandStyle()

  test "Leaves out a label wider than the screen":
    let e = createTestEditor()
    var buffer = newBuffer(10, 24)
    buffer.area = Rect(x: 0, y: 0, width: 10, height: 24)

    e.viewport.width = 10
    e.viewport.height = 23
    e.state.showStatusLine = false
    e.state.pendingInput.macroState.startRecording('a')

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 23, 10).strip() == ""

  test "Gives the command line to a message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = false
    e.state.pendingInput.macroState.startRecording('a')
    e.state.statusMessage = "written"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check rowText(buffer, 23, 7) == "written"
    check "recording" notin rowText(buffer, 23, 80)

suite "renderBottomLines - Pending keys":
  proc typeKeys(e: Editor, keys: string) =
    var i = 0
    while i < keys.len:
      let last =
        if keys[i] == '<':
          keys.find('>', i)
        else:
          i
      discard e.handleKeyCombo(stringToKeyCombo(keys[i .. last]).get)
      i = last + 1

  proc bottomRowAfter(keys: string, width = 80): string =
    let e = createTestEditor()
    var buffer = newBuffer(width, 24)
    buffer.area = Rect(x: 0, y: 0, width: width, height: 24)
    e.viewport.width = width
    e.viewport.height = 23
    e.typeKeys(keys)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    rowText(buffer, 23, width)

  test "Shows the keys typed so far, as typed":
    for (keys, shown) in {
      "2": "2",
      "2y": "2y",
      "y3": "y3",
      "\"": "\"",
      "\"a": "\"a",
      "3\"a2y": "3\"a2y",
      "\"a2y3": "\"a2y3",
      "2d3i": "2d3i",
      "ya": "ya",
      "2gu": "2gu",
      "g": "g",
      "3f": "3f",
      "d2F": "d2F",
      "r": "r",
      "m": "m",
      "q": "q",
      "v2i": "2i",
      "v2a": "2a",
      "v\"a": "\"a",
      "<C-w>": "^W",
      "2<C-w>": "2^W",
      "2\"a3\"b": "2\"a3\"b",
      "\"a\"b": "\"a\"b",
      "9999999\"a": "9999999\"a",
      "2\"a3\"bd": "2\"a3\"bd",
    }:
      checkpoint keys
      let mode = if keys[0] == 'v': "-- VISUAL --" else: ""
      check bottomRowAfter(keys) == alignLeft(mode, 69) & alignLeft(shown, 11)

  test "Shows nothing once the command ends or is cancelled":
    for keys in [
      "yy", "2yy", "dw", "2j", "yiw", "fx", "d<Escape>", "2<Escape>", "\"a<Escape>",
      "dy", "ix", "qa", "<C-w>w", "\"a\"byy", "2\"a3\"b<Escape>",
    ]:
      checkpoint keys
      check bottomRowAfter(keys)[69 ..^ 1].strip() == ""

  test "Keeps the last ten columns":
    check bottomRowAfter("123456789012") == " ".repeat(69) & "3456789012 "

  test "Fits a narrow screen":
    check bottomRowAfter("1234567", 5) == "4567 "

  test "Shares the row with a message, cut short of the keys":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    discard e.handleKeyCombo(toKeyCombo('y'))
    e.state.statusMessage = "m".repeat(100)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check rowText(buffer, 23, 80) == "m".repeat(68) & " " & alignLeft("y", 11)

  test "A wide character the keys cut goes whole":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    discard e.handleKeyCombo(toKeyCombo('y'))
    e.state.statusMessage = "m".repeat(67) & "あ".repeat(10)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check buffer[66, 23].symbol == "m"
    check buffer[67, 23].symbol == " "
    check buffer[69, 23].symbol == "y"

  test "Takes the last row of a message of several lines":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.typeKeys("y")
    e.state.statusMessage = "one\ntwo"
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check rowText(buffer, 22, 80) == alignLeft("one", 80)
    check rowText(buffer, 23, 80) == alignLeft("two", 69) & alignLeft("y", 11)

  test "Counts the columns of wide keys":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    discard e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Normal, "あいうえおかz", "j", noremap = true
    )
    for key in ["あ", "い", "う", "え", "お", "か"]:
      discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: key))
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    for i, key in ["い", "う", "え", "お", "か"]:
      check buffer[69 + i * 2, 23].symbol == key
    check buffer[79, 23].symbol == " "

  test "A message with a joined emoji is drawn whole":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.statusMessage = "👨‍👩‍👧‍👦" & "m".repeat(78)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check buffer[79, 23].symbol == "m"

  test "Shows a window command begun in a terminal":
    let e = createTestEditor()
    e.activeWindow.mode = EditorMode.Terminal
    e.typeKeys("<C-w>")
    check e.pendingKeys == "^W"

  test "Labels special keys short":
    for (key, label) in {
      "<Backspace>": "<BS>",
      "<Enter>": "^M",
      "<Tab>": "^I",
      "<Escape>": "^[",
      "<C-PageDown>": "<C-PgDn>",
      "<F12>": "<F12>",
    }:
      checkpoint key
      check stringToKeyCombo(key).get.keyComboLabel == label
    check KeyCombo(isSpecial: false, char: " ").keyComboLabel == "<20>"
    check KeyCombo(isSpecial: false, char: "あ", modifiers: {kmCtrl}).keyComboLabel ==
      "<C-あ>"
    check KeyCombo(isSpecial: false, char: " ", modifiers: {kmCtrl}).keyComboLabel ==
      "^@"
    check KeyCombo(isSpecial: false, char: " ", modifiers: {kmAlt}).keyComboLabel ==
      "<M-Space>"
    check KeyCombo(isSpecial: false, char: " ", modifiers: {kmCtrl, kmAlt}).keyComboLabel ==
      "<C-M-Space>"

  test "Covers the end of the recording label, not the whole":
    let e = createTestEditor()
    var buffer = newBuffer(20, 24)
    e.viewport.width = 20
    e.viewport.height = 23
    e.state.showStatusLine = false
    e.state.pendingInput.macroState.startRecording('a')
    e.typeKeys("d")
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check rowText(buffer, 23, 20) == "recordin " & alignLeft("d", 11)

  test "Does not go through the status message":
    let e = createTestEditor()
    for k in ["2", "d", "i"]:
      e.typeKeys(k)
      check e.state.statusMessage == ""
    check e.pendingKeys == "2di"

  test "Shows every key of a sequence that awaits a character":
    let e = createTestEditor()
    e.keyRouter.registry.bindKey(EditorMode.Normal, "g z", "find-char")
    e.typeKeys("2gz")
    check e.keyRouter.registry.isWaitingForChar
    check e.pendingKeys == "2gz"

  test "Shows the keys held for a mapping":
    let e = createTestEditor()
    discard e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Normal, "gzz", "j", noremap = true
    )
    discard e.handleKeyCombo(toKeyCombo('g'))
    check e.pendingKeys == "g"

  test "Shows the keys held for a mapping after the operator":
    let e = createTestEditor()
    discard e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Normal, "gzz", "j", noremap = true
    )
    e.typeKeys("2dg")
    check e.pendingKeys == "2dg"

suite "renderTempMessages - Basic behavior":
  test "Render with no temp messages":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.ui.clearTempMessages()

    # Should return early without crashing
    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

  test "Render single temp message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.showMessages(@["Jump list entry 1"])

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    # After the prompt, as Vim places it.
    check e.state.screenCursor.x == "Press ENTER or type command to continue".len
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render multiple temp messages":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.showMessages(
      @[
        " jump line  col file/text", "   1    10    5 /path/to/file1.nim",
        "   2    20   10 /path/to/file2.nim", "   3    30   15 /path/to/file3.nim",
      ]
    )

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    check e.state.screenCursor.x == "Press ENTER or type command to continue".len
    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render many temp messages":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    # Create many messages
    var messages: seq[string]
    for i in 1 .. 20:
      messages.add("Message " & $i)
    e.showMessages(messages)

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    check e.state.screenCursor.y == buffer.area.height - 1

  test "Temp messages taller than the screen show from the top they scroll to":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    let rows = tempMessageRows(buffer.area.height)
    e.state.ui.showTempMessages(toSeq(1 .. 30).mapIt("Message " & $it), rows)
    e.state.ui.scrollTempMessages(5, more = true)

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    # The border takes row 0 and the prompt the last row.
    check buffer.rowText(1, 10) == "Message 6 "
    check buffer.rowText(22, 10) == "Message 27"
    check buffer.rowText(23, 10) == "-- More --"
    check e.state.screenCursor.x == "-- More --".len

  test "The more-prompt lists its keys on the prompt line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.showMessages(toSeq(1 .. 30).mapIt("Message " & $it))
    let before = e.frameKey
    e.state.ui.listMorePromptKeys()
    check changedParts(before, e.frameKey) == {fkMessages}

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    check buffer.rowText(23, MorePromptKeys.len) == MorePromptKeys
    # Vim ends the list with a space and leaves the cursor after it.
    check e.state.screenCursor.x == MorePromptKeys.len

  test "Temp messages clamp a top past the last screenful":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    let rows = tempMessageRows(buffer.area.height)
    e.state.ui.showTempMessages(toSeq(1 .. 30).mapIt("Message " & $it), rows)
    e.state.ui.scrollTempMessages(100, more = false)

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    check buffer.rowText(22, 10) == "Message 30"
    check buffer.rowText(23, 5) == "Press"

  test "Temp messages with special characters":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.showMessages(
      @["File: /home/user/file.nim", "Unicode: こんにちは", "Symbols: <>&\"'"]
    )

    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

suite "renderSplitView - Viewport adjustment":
  test "Detached viewport does not pull or draw an offscreen cursor":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    for i in 0 ..< 100:
      discard e.activeBuffer.insertText(
        BufferPosition(line: i, column: 0), "Line " & $i & "\n"
      )
    e.cursor = BufferPosition(line: 2, column: 0)
    e.viewport.topLine = 20
    e.viewport.detachedFromCursor = true

    e.layoutAndRender(buffer)

    check e.viewport.topLine == 20
    check e.cursor == BufferPosition(line: 2, column: 0)
    check not e.state.cursorVisible

  test "Detached viewport does not draw a cursor off its side":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = false
    e.tabStop = 8
    e.viewport.width = 80
    e.viewport.height = 23
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "\t".repeat(12))
    # The tab at cells 72-79 starts inside the text area the gutter leaves of
    # the 80 cells and ends past it.
    e.cursor = BufferPosition(line: 0, column: 9)
    e.viewport.detachedFromCursor = true

    # Normal shows the cursor on the tab's last cell, Insert on its first.
    e.layoutAndRender(buffer)
    check e.viewport.leftCell == 0
    check not e.state.cursorVisible

    e.activeWindow.mode = EditorMode.Insert
    e.layoutAndRender(buffer)
    check e.state.cursorVisible

  test "Detached viewport draws a cursor past a wrapped row it fills":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.lineWrap = true
    e.viewport.width = 80
    e.viewport.height = 23
    let textWidth = e.wrapWidth(e.activeWindow)
    discard e.activeBuffer.insertText(
      BufferPosition(line: 0, column: 0), "x".repeat(textWidth)
    )
    e.activeWindow.mode = EditorMode.Insert
    e.cursor = BufferPosition(line: 0, column: textWidth)
    e.viewport.detachedFromCursor = true

    e.layoutAndRender(buffer)

    check e.state.cursorVisible

  test "Detached background viewport is clamped after its buffer shrinks":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    var lines: seq[string]
    e.state.lineWrap = true
    for i in 0 ..< 100:
      lines.add(
        if i == 5:
          "x".repeat(200)
        else:
          "Line " & $i
      )
    discard
      e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), lines.join("\n"))

    discard e.vsplit()
    let
      backgroundIndex = if e.windowManager.activeWindowIndex == 0: 1 else: 0
      backgroundWindow = e.windowManager.windows[backgroundIndex]

    while e.activeBuffer.len > 6:
      discard e.activeBuffer.deleteLine(e.activeBuffer.len - 1)
    # The deletions take the top line along, so it is put past the end after
    # them, as a change no edit reports leaves it.
    backgroundWindow.viewport.topLine = 60
    backgroundWindow.viewport.topWrapOffset = 12
    backgroundWindow.viewport.detachedFromCursor = true
    let lastWrapOffset =
      calculateWrapCount(
        $backgroundWindow.buffer.getLine(5), e.wrapWidth(backgroundWindow), e.tabStop
      ) - 1
    check lastWrapOffset > 0

    e.advanceLayoutForFrame(buffer)

    check backgroundWindow.viewport.detachedFromCursor
    check backgroundWindow.viewport.topLine == 5
    check backgroundWindow.viewport.topWrapOffset == lastWrapOffset

  test "Viewport follows cursor down":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    # Add content to buffer
    for i in 0 ..< 100:
      discard e.activeBuffer.insertText(
        BufferPosition(line: i, column: 0), "Line " & $i & "\n"
      )

    # Move cursor far down (use e.cursor to sync with EditorWindow)
    e.cursor = BufferPosition(line: 50, column: 0)

    e.layoutAndRender(buffer)

    # Viewport should have scrolled to show cursor
    let window = e.windowManager.windows[0]
    check window.viewport.topLine <= 50

  test "Viewport follows cursor right when line wrap disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.lineWrap = false

    # Add long line
    let longLine = "x".repeat(200)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    # Move cursor far right (use e.cursor to sync with EditorWindow)
    e.cursor = BufferPosition(line: 0, column: 150)

    e.layoutAndRender(buffer)

    # Viewport should have scrolled horizontally
    let window2 = e.windowManager.windows[0]
    check window2.viewport.leftCell > 0

  test "Wrapped overlay input does not scroll the viewport (no ratchet)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    for i in 0 ..< 100:
      discard e.activeBuffer.insertText(
        BufferPosition(line: i, column: 0), "Line " & $i & "\n"
      )

    # Put the cursor on the bottom visible line and settle the viewport
    e.cursor = BufferPosition(line: 50, column: 0)
    e.layoutAndRender(buffer)
    let settledTopLine = e.windowManager.windows[0].viewport.topLine

    # A command input long enough to wrap to multiple rows grows the
    # bottom area, but must not scroll the persistent viewport
    e.state.enterCommandOverlay()
    e.state.input.line.text = "a".repeat(200)
    e.state.input.line.cursor = 200
    e.layoutAndRender(buffer)
    check e.windowManager.windows[0].viewport.topLine == settledTopLine

    # And the viewport is unchanged after the overlay closes
    e.state.exitOverlay(okCommand)
    e.layoutAndRender(buffer)
    check e.windowManager.windows[0].viewport.topLine == settledTopLine

  test "Multi-line status message does not scroll the viewport":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    for i in 0 ..< 100:
      discard e.activeBuffer.insertText(
        BufferPosition(line: i, column: 0), "Line " & $i & "\n"
      )

    e.cursor = BufferPosition(line: 50, column: 0)
    e.layoutAndRender(buffer)
    let settledTopLine = e.windowManager.windows[0].viewport.topLine

    e.state.setStatusQuiet("error line 1\nerror line 2\nerror line 3")
    e.layoutAndRender(buffer)
    check e.windowManager.windows[0].viewport.topLine == settledTopLine

  test "Multi-line status message does not fling the screen cursor to (0, 0)":
    # The scroll and the cursor clamp used different bottom reserves, so
    # a multi-line message flung a bottom-row cursor to (0, 0). The viewport does
    # not scroll, so the cursor must stay where it settled before the message.
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    for i in 0 ..< 100:
      discard e.activeBuffer.insertText(
        BufferPosition(line: i, column: 0), "Line " & $i & "\n"
      )

    # Cursor on the bottom visible row, then settle the viewport.
    e.cursor = BufferPosition(line: 50, column: 0)
    e.layoutAndRender(buffer)
    let settledCursor = e.state.screenCursor
    check settledCursor != CursorPosition(x: 0, y: 0)

    # A three-line message grows the bottom area but must not move the cursor.
    e.state.setStatusQuiet("error line 1\nerror line 2\nerror line 3")
    e.layoutAndRender(buffer)
    check e.state.screenCursor == settledCursor

  test "Viewport does not scroll horizontally when line wrap enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.lineWrap = true

    # Add long line
    let longLine = "x".repeat(200)
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), longLine)

    # Move cursor far right (use e.cursor to sync with EditorWindow)
    e.cursor = BufferPosition(line: 0, column: 150)

    e.layoutAndRender(buffer)

    # With line wrap, leftCell should stay at 0
    let window = e.windowManager.windows[0]
    check window.viewport.leftCell == 0

suite "renderSplitView - Display options":
  test "Render with line numbers enabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showLineNumbers = true

    e.layoutAndRender(buffer)

  test "Render with line numbers disabled":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showLineNumbers = false

    e.layoutAndRender(buffer)

  test "Render with status line visible":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true

    e.layoutAndRender(buffer)

  test "Render with status line hidden":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = false

    e.layoutAndRender(buffer)

suite "renderBottomLines - Edge cases":
  test "Very long status message":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "x".repeat(200)

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Status message exceeds max lines":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    # Create message with many lines
    var lines: seq[string]
    for i in 1 .. 20:
      lines.add("Line " & $i)
    e.state.statusMessage = lines.join("\n")

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Small buffer height":
    let e = createTestEditor()
    var buffer = newBuffer(80, 5)
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 5)

    e.viewport.width = 80
    e.viewport.height = 5
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "Status"

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Minimum buffer height":
    let e = createTestEditor()
    var buffer = newBuffer(80, 3)
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 3)

    e.viewport.width = 80
    e.viewport.height = 3
    e.state.mode = EditorMode.Normal

    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

suite "Integration - Full render cycle":
  test "Complete render with all components":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.showTabLine = true
    e.state.showLineNumbers = true
    e.state.mode = EditorMode.Normal
    e.state.statusMessage = "Ready"

    # Full render cycle
    discard e.updateViewportSize(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

  test "Render cycle with mode change":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23

    # Normal mode
    e.state.mode = EditorMode.Normal
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Switch to command mode
    e.state.enterCommandOverlay()
    e.state.input.line.text = "quit"
    e.state.input.line.cursor = 5
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check e.state.screenCursor.y == buffer.area.height - 1

  test "Render cycle with temp messages":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.mode = EditorMode.Normal
    e.showMessages(@["Message 1", "Message 2"])

    discard e.updateViewportSize(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)

    check e.state.screenCursor.y == buffer.area.height - 1

proc getBufferLine(buffer: celina.Buffer, y: int): string =
  ## Extract a line from celina Buffer as string
  result = ""
  for x in 0 ..< buffer.area.width:
    result.add(buffer[x, y].symbol)

proc hasStatusLineStyleAt(buffer: celina.Buffer, y: int): bool =
  ## Check if a line has Bold modifier (status line characteristic)
  ## Status lines use Bold modifier; normal content does not
  for x in 0 ..< buffer.area.width:
    if StyleModifier.Bold in buffer[x, y].style.modifiers:
      return true
  false

suite "renderSplitView - Close window cleans up status line":
  test "hsplit close: no stale separator at old boundary (single status line)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = false

    # Create hsplit
    discard e.hsplit()
    check e.windowManager.windows.len == 2

    # Render with 2 windows (draws separator between them)
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Record the separator Y position (between windows)
    let topWindow = e.windowManager.windows[0]
    let separatorY = topWindow.viewport.y + topWindow.viewport.height

    # Verify separator exists before close
    let sepLine = getBufferLine(buffer, separatorY)
    check "─" in sepLine

    # Close active window
    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    # Render after close
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # The old separator Y should now be normal content, not a separator
    let afterLine = getBufferLine(buffer, separatorY)
    check "─" notin afterLine

  test "hsplit close: no stale per-window status line (multi status line)":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    # Create hsplit
    discard e.hsplit()
    check e.windowManager.windows.len == 2

    # Render with 2 windows
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # The top window has a per-window status line at its bottom edge
    let topWindow = e.windowManager.windows[0]
    let topStatusLineY = topWindow.viewport.y + topWindow.viewport.height - 1

    # Verify per-window status line exists at top window's bottom before close
    check hasStatusLineStyleAt(buffer, topStatusLineY)

    # Close active window (bottom, since hsplit sets active to new window)
    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    # Render after close
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # The old top-window status line Y should now be normal content
    # (the remaining window's content area should extend past it)
    # Only the bottom status line (y=23) should have status styling
    let bottomStatusLineY = buffer.area.height - 1
    if topStatusLineY != bottomStatusLineY:
      check not hasStatusLineStyleAt(buffer, topStatusLineY)

  test "hsplit close: remaining window viewport covers full height":
    let e = createTestEditor()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = false

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    # Remaining window should cover the full viewport height
    check e.windowManager.windows[0].viewport.y == 0
    check e.windowManager.windows[0].viewport.height == 23

  test "hsplit close: remaining window viewport covers full height (multi status line)":
    let e = createTestEditor()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    check e.windowManager.windows[0].viewport.y == 0
    check e.windowManager.windows[0].viewport.height == 23

  test "vsplit close: no stale separator at old boundary":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = false

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    # Render with 2 windows (draws vertical separator)
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Record the separator X position
    let leftWindow = e.windowManager.windows[0]
    let separatorX = leftWindow.viewport.x + leftWindow.viewport.width

    # Verify vertical separator exists before close
    check buffer[separatorX, 0].symbol == "│"

    # Close active window
    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    # Render after close
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # The old separator X should now be normal content
    check buffer[separatorX, 0].symbol != "│"

  test "vsplit close: remaining window viewport covers full width":
    let e = createTestEditor()

    e.viewport.width = 80
    e.viewport.height = 23

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    discard e.closeWindow()
    check e.windowManager.windows.len == 1

    check e.windowManager.windows[0].viewport.x == 0
    check e.windowManager.windows[0].viewport.width == 80

proc getRowText(buffer: celina.Buffer, y: int): string =
  ## Extract text content from a buffer row
  for x in 0 ..< buffer.area.width:
    let sym = buffer[x, y].symbol
    if sym.len > 0:
      result.add sym
    else:
      result.add ' '

proc isStatusLineRow(buffer: celina.Buffer, y: int): bool =
  ## Detect status line rows by checking for encoding indicator (e.g. UTF-8)
  ## which is unique to status lines (not present in tab lines or content)
  let text = buffer.getRowText(y)
  "UTF-8" in text or "UTF-16" in text or "UTF-32" in text

proc statusLineYPositions(buffer: celina.Buffer): seq[int] =
  ## Get Y positions of status line rows
  for y in 0 ..< buffer.area.height:
    if buffer.isStatusLineRow(y):
      result.add(y)

suite "Status line count - no duplicate status lines":
  test "Single window, multiStatusLine=false: exactly 1 status line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = false

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Should have exactly 1 status line at y=22, above the command row
    check positions.len == 1
    check positions[0] == 22

  test "Single window, multiStatusLine=true: exactly 1 status line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Should have exactly 1 status line at y=22, above the command row
    check positions.len == 1
    check positions[0] == 22

  test "2 hsplit windows, multiStatusLine=true: exactly 2 status lines":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Each window gets its own status line
    check positions.len == 2

  test "2 hsplit windows, multiStatusLine=false: exactly 1 status line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = false

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Single status line at the bottom
    check positions.len == 1
    check positions[0] == 22

    # A separator takes the top window's status line row
    let top = e.windowManager.windows[0].viewport
    check e.windowManager.windows[1].viewport.y == top.y + top.height + 1
    check buffer[0, top.y + top.height].symbol == "─"

  proc hasSeparatorBelow(buffer: Buffer, window: EditorWindow): bool =
    let v = window.viewport
    buffer[v.x, v.y + v.height].symbol == "─"

  proc hasSeparatorRightOf(buffer: Buffer, window: EditorWindow): bool =
    let v = window.viewport
    buffer[v.x + v.width, v.y].symbol == "│"

  proc renderedSplits(e: Editor): Buffer =
    result = createTestBuffer()
    clearBuffer(result)
    e.layoutAndRender(result)

  proc splitEditor(): Editor =
    result = createTestEditor()
    result.viewport.width = 80
    result.viewport.height = 23
    result.state.showStatusLine = true
    result.state.multiStatusLine = false

  test "separators of a column split into rows":
    let e = splitEditor()
    discard e.vsplit()
    discard e.hsplit()
    require e.windowManager.windows.len == 3

    let
      buffer = e.renderedSplits()
      leftTop = e.windowManager.windows[0]
      leftBottom = e.windowManager.windows[1]
    check buffer.hasSeparatorBelow(leftTop)
    check buffer.hasSeparatorRightOf(leftTop)
    check buffer.hasSeparatorRightOf(leftBottom)

  test "separators of a row split into columns":
    let e = splitEditor()
    discard e.hsplit()
    discard e.vsplit()
    require e.windowManager.windows.len == 3

    let
      buffer = e.renderedSplits()
      topLeft = e.windowManager.windows[0]
      topRight = e.windowManager.windows[1]
    check buffer.hasSeparatorRightOf(topLeft)
    check buffer.hasSeparatorBelow(topLeft)
    check buffer.hasSeparatorBelow(topRight)

  test "the separator below a window ignores the column the next window is in":
    let e = splitEditor()
    discard e.hsplit()
    discard e.vsplit()
    discard e.hsplit()
    require e.windowManager.windows.len == 4

    let
      buffer = e.renderedSplits()
      leftBottom = e.windowManager.windows[1]
    require e.windowManager.windows[2].viewport.y < leftBottom.viewport.y
    check buffer.hasSeparatorBelow(leftBottom)

  test "the column separator crosses the row between windows":
    let e = splitEditor()
    discard e.vsplit()
    discard e.hsplit()

    let
      buffer = e.renderedSplits()
      v = e.windowManager.windows[0].viewport
    check buffer[v.x + v.width, v.y + v.height].symbol == "│"

  test "a status line hidden after the split draws no separator over text":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.hsplit()
    e.state.showStatusLine = false

    clearBuffer(buffer)
    e.layoutAndRender(buffer)

    let top = e.windowManager.windows[0].viewport
    check e.windowManager.windows[1].viewport.y == top.y + top.height
    check buffer[0, top.y + top.height].symbol != "─"

  test "2 vsplit windows, multiStatusLine=true: exactly 1 status line row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Both windows' status lines are at the same Y (both are bottom windows)
    check positions.len == 1
    check positions[0] == 22

suite "Bottom area - status line above the command row":
  test "Single window: status line on the window's last row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # The window ends at y=22; y=23 is the command row
    check positions.len == 1
    check positions[0] == 22

  test "Single window: no empty row above the status line":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    check buffer.isStatusLineRow(22)
    # The row above it is the last of the content area
    check not buffer.isStatusLineRow(21)

  test "Single window: content area is height - 2 (tab + status)":
    let e = createTestEditor(tabLine = true)
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 22
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Content area: y=1 (after tab) to y=21 (before status line) = 21 rows
    # y=0: tab line, y=22: status line
    # Line number "1" should be at y=1
    let y1text = buffer.getRowText(1).strip()
    check "1" in y1text

    # y=21 should still be in content area (no status line marker)
    check not buffer.isStatusLineRow(21)

  test "Command mode: command text overlays status line at last row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    # Enter command mode
    e.state.enterCommandOverlay()
    e.state.input.line.text = "write"

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Command text should be at last row (y=23)
    let lastRow = buffer.getRowText(23).strip()
    check ":write" in lastRow
    check e.state.screenCursor.y == 23

  test "2 hsplit, multiStatusLine=true: bottom window status at last row":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Window 1 status line + Window 2 status line
    check positions.len == 2
    # Bottom window's status line should be at y=22, above the command row
    check positions[^1] == 22

suite "Global status line - row follows the windows":
  proc renderGlobal(windowHeight: int, message = ""): celina.Buffer =
    let e = createTestEditor()
    result = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = windowHeight
    e.state.showStatusLine = true
    e.state.multiStatusLine = false
    e.state.statusMessage = message
    clearBuffer(result)
    e.layoutAndRender(result)
    e.advanceLayoutForFrame(result)
    e.renderBottomLines(result)

  test "Window above the last row: status line on its bottom row":
    let buffer = renderGlobal(23)
    check statusLineYPositions(buffer) == @[22]
    check buffer.getRowText(23).strip().len == 0

  test "Window above the last row: a message leaves the status line alone":
    let buffer = renderGlobal(23, message = "hello")
    check statusLineYPositions(buffer) == @[22]
    check buffer.getRowText(23).strip() == "hello"

  test "Grown area: the status line sits right above it, with no blank row":
    let buffer = renderGlobal(23, message = "one\ntwo")
    check statusLineYPositions(buffer) == @[21]
    check buffer.getRowText(22).strip() == "one"
    check buffer.getRowText(23).strip() == "two"

  test "The first window leaves the command row free":
    let e = createTestEditor()
    check e.viewport.y + e.viewport.height == e.screenSize.height - CommandRowHeight

  test "Grown area: a window's own status line takes the same row":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.multiStatusLine = true
    e.state.statusMessage = "one\ntwo"
    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    check statusLineYPositions(buffer) == @[21]

  test "A one-row message fills the command row":
    let buffer = renderGlobal(23, message = "hello")
    check buffer[79, 23].style == commandStyle()

  test "Grown area: the text reaches the status line":
    let e = createTestEditor()
    e.viewport.width = 80
    e.viewport.height = 23
    e.state.showStatusLine = true
    e.state.statusMessage = "one\ntwo"
    e.screenSize.width = 80
    check e.calculateReservedLines(true) == 2

  test "No status line: no row is held back for it":
    let e = createTestEditor()
    e.state.showStatusLine = false
    e.screenSize.width = 80
    check e.steadyReservedLines(true) == 0
    check e.calculateReservedLines(true) == 0

  test "The bottom area counts the command area and the status row above it":
    let e = createTestEditor()
    e.state.showStatusLine = true
    check e.state.bottomAreaHeight(80) == 2
    e.state.showStatusLine = false
    check e.state.bottomAreaHeight(80) == 1

suite "Status line - grown area in multiStatusLine mode":
  test "vsplit: per-window status lines shift above the grown area, no global one":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.screenSize.width = 80
    e.screenSize.height = 24
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    # ":" + 100 chars -> 2 wrapped rows; status row reserved above them
    e.state.enterCommandOverlay()
    e.state.input.line.text = "a".repeat(100)
    e.state.input.line.cursor = 100

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    # Both per-window status lines sit on the pushed-up row 21
    # (24 - 2 input rows - 1), each in its own half — not one global line
    check buffer.getRowText(21).count("UTF-8") == 2
    # And that is the only status row on screen
    check statusLineYPositions(buffer) == @[21]

  test "hsplit: bottom window status line shifts, top window's stays":
    let e = createTestEditor()
    var buffer = createTestBuffer()

    e.viewport.width = 80
    e.viewport.height = 23
    e.screenSize.width = 80
    e.screenSize.height = 24
    e.state.showStatusLine = true
    e.state.multiStatusLine = true

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    e.state.enterCommandOverlay()
    e.state.input.line.text = "a".repeat(100)
    e.state.input.line.cursor = 100

    clearBuffer(buffer)
    e.layoutAndRender(buffer)
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)

    let positions = statusLineYPositions(buffer)
    # Exactly two status rows: the top window's own row and the bottom
    # window's row pushed above the grown area (no duplicate global line)
    check positions.len == 2
    check positions[^1] == 21
    # Each row holds exactly one status line
    for y in positions:
      check buffer.getRowText(y).count("UTF-8") == 1

suite "updateViewportSize - split mode regression":
  ## Regression tests for the bug where updateViewportSize corrupted
  ## the active window's viewport via the shared ref (e.viewport).

  test "vsplit: repeated updateViewportSize preserves window viewports":
    ## Simulates the render loop: updateViewportSize is called every frame
    ## with the full screen buffer. Window viewports must remain at their
    ## split dimensions.
    let e = createTestEditor()
    var buffer = newBuffer(200, 50)
    buffer.area = Rect(x: 0, y: 0, width: 200, height: 50)

    # Initial setup
    e.viewport.width = 200
    e.viewport.height = 50
    e.screenSize.width = 200
    e.screenSize.height = 50

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    let leftWin = e.windowManager.windows[0]
    let rightWin = e.windowManager.windows[1]
    let leftWidth = leftWin.viewport.width
    let rightWidth = rightWin.viewport.width

    # Both windows should be roughly half the screen
    check leftWidth < 200
    check rightWidth < 200
    check leftWidth + rightWidth + 1 == 200 # +1 for separator

    # Simulate multiple render frames calling updateViewportSize
    for _ in 0 ..< 5:
      discard e.updateViewportSize(buffer)

    # Window viewports must NOT be changed
    check leftWin.viewport.width == leftWidth
    check rightWin.viewport.width == rightWidth

  test "hsplit: repeated updateViewportSize preserves window viewports":
    let e = createTestEditor()
    var buffer = newBuffer(80, 50)
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 50)

    e.viewport.width = 80
    e.viewport.height = 50
    e.screenSize.width = 80
    e.screenSize.height = 50

    discard e.hsplit()
    check e.windowManager.windows.len == 2

    let topWin = e.windowManager.windows[0]
    let bottomWin = e.windowManager.windows[1]
    let topHeight = topWin.viewport.height
    let bottomHeight = bottomWin.viewport.height

    check topHeight < 50
    check bottomHeight < 50

    for _ in 0 ..< 5:
      discard e.updateViewportSize(buffer)

    check topWin.viewport.height == topHeight
    check bottomWin.viewport.height == bottomHeight

  test "vsplit: full render cycle preserves window viewports":
    ## Full integration: updateViewportSize + renderSplitView + renderBottomLines
    let e = createTestEditor()
    var buffer = newBuffer(200, 50)
    buffer.area = Rect(x: 0, y: 0, width: 200, height: 50)

    e.viewport.width = 200
    e.viewport.height = 50
    e.screenSize.width = 200
    e.screenSize.height = 50

    discard e.vsplit()
    check e.windowManager.windows.len == 2

    let leftWin = e.windowManager.windows[0]
    let rightWin = e.windowManager.windows[1]
    let leftWidth = leftWin.viewport.width
    let rightWidth = rightWin.viewport.width

    # Simulate 3 render frames
    for _ in 0 ..< 3:
      discard e.updateViewportSize(buffer)
      clearBuffer(buffer)
      e.layoutAndRender(buffer)
      e.renderBottomLines(buffer)

    check leftWin.viewport.width == leftWidth
    check rightWin.viewport.width == rightWidth

  test "screenSize tracks screen, not window dimensions":
    let e = createTestEditor()
    var buffer = newBuffer(200, 50)
    buffer.area = Rect(x: 0, y: 0, width: 200, height: 50)

    e.screenSize.width = 100
    e.screenSize.height = 30

    discard e.updateViewportSize(buffer)

    # screenSize should reflect the full screen
    check e.screenSize.width == 200
    check e.screenSize.height == 50

suite "adjustViewportForCursor - line wrap vertical scroll":
  # These exercise the private wrap-mode branch directly so we can assert the
  # exact viewport invariant with a known visibleHeight. Lines have varied
  # lengths so wrap counts differ from line to line.
  const
    TextAreaWidth = 10
    TabStop = 8
    VisibleHeight = 10

  proc makeWrappingBuffer(lineCount: int): TextBuffer =
    var lines: seq[string]
    for i in 0 ..< lineCount:
      # Lengths cycle through 5/15/25/35 → wrap counts vary per line.
      lines.add("x".repeat(5 + (i mod 4) * 10))
    newTextBuffer(lines.join("\n"))

  proc wrapAt(buf: TextBuffer, line: int): int =
    # Independent recomputation (fresh cache) used to verify the invariant.
    WrapCountCache().getWrapCount(buf, line, TextAreaWidth, TabStop)

  proc screenLines(buf: TextBuffer, a, b: int): int =
    for ln in a .. b:
      result += buf.wrapAt(ln)

  proc cursorVisualRow(buf: TextBuffer, vp: ViewPort, cursorLine, cursorSeg: int): int =
    ## Visual row index of (cursorLine, cursorSeg) measured from the viewport
    ## top, honoring topWrapOffset (sub-line scroll). No fold lines here.
    result = cursorSeg - vp.topWrapOffset
    for ln in vp.topLine ..< cursorLine:
      result += buf.wrapAt(ln)

  proc adjustWrap(vp: ViewPort, buf: TextBuffer, cursorLine: int) =
    adjustViewportForCursor(
      vp,
      BufferPosition(line: cursorLine, column: 0),
      VisibleHeight,
      TextAreaWidth,
      true,
      buf,
      TabStop,
      WrapCountCache(),
      onTabEnd = false,
    )

  test "A cursor below the window comes into view whole, from a line's start":
    let buf = makeWrappingBuffer(30)
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)
    let cursorLine = 20

    vp.adjustWrap(buf, cursorLine)

    check vp.topLine in 0 .. cursorLine
    check vp.topWrapOffset == 0
    check buf.screenLines(vp.topLine, cursorLine) <= VisibleHeight

  test "A jump to the last line puts it at the bottom, from a line's start":
    let buf = makeWrappingBuffer(500)
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)
    let cursorLine = 499

    vp.adjustWrap(buf, cursorLine)

    check vp.topWrapOffset == 0
    check buf.screenLines(vp.topLine, cursorLine) <= VisibleHeight
    check buf.screenLines(vp.topLine - 1, cursorLine) > VisibleHeight

  test "Does not scroll when cursor already visible at topLine":
    let buf = makeWrappingBuffer(30)
    let vp = ViewPort(topLine: 5, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 5)

    check vp.topLine == 5

  test "A cursor near above the window comes to the top":
    let buf = makeWrappingBuffer(30)
    let vp = ViewPort(topLine: 8, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 5)

    check vp.topLine == 5

  test "A cursor far above the window comes to the middle":
    let buf = makeWrappingBuffer(30)
    let vp = ViewPort(topLine: 20, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 10)

    check vp.topLine in 1 ..< 10
    check buf.screenLines(vp.topLine, 10) <= VisibleHeight

  test "Converging from any starting topLine yields the same topLine":
    # Starting far above (0) and starting just below the answer must converge to
    # the identical topLine — the result depends only on cursor + visibleHeight.
    let buf = makeWrappingBuffer(60)
    let cursorLine = 40

    let fromTop = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)
    fromTop.adjustWrap(buf, cursorLine)

    let fromNear =
      ViewPort(topLine: fromTop.topLine, leftCell: 0, width: 80, height: 24)
    fromNear.adjustWrap(buf, cursorLine)

    check fromNear.topLine == fromTop.topLine

  proc singleRowBuffer(lineCount: int): TextBuffer =
    # Each line is one character, so its wrap count is always 1 row. This
    # isolates the collapsed-fold row accounting from per-line wrap variance.
    var lines: seq[string]
    for i in 0 ..< lineCount:
      lines.add("x")
    newTextBuffer(lines.join("\n"))

  test "Collapsed fold above the cursor counts as a single marker row":
    # Fold lines 18..26 (9 lines) collapse to one marker row. Far below the
    # window, the cursor comes to the middle, counting the rows under the last
    # line as below it, as Vim puts it (topLine 20 without the fold).
    let buf = singleRowBuffer(30)
    check buf.foldState.addFold(18, 26, collapsed = true)
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 28)

    check vp.topLine == 12

  test "Collapsed fold lets the viewport keep the top visible (no needless scroll)":
    # Lines 2..20 collapse to one marker row, so the cursor at line 25 fits
    # within visibleHeight from topLine 0 (rows: lines 0,1 + marker + 21..25 = 8).
    # Without fold-aware counting this would force a downward scroll.
    let buf = singleRowBuffer(30)
    check buf.foldState.addFold(2, 20, collapsed = true)
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 25)

    check vp.topLine == 0

  # Sub-line (wrap-segment) scrolling via topWrapOffset

  proc adjustWrapAt(vp: ViewPort, buf: TextBuffer, cursorLine, cursorCol: int) =
    adjustViewportForCursor(
      vp,
      BufferPosition(line: cursorLine, column: cursorCol),
      VisibleHeight,
      TextAreaWidth,
      true,
      buf,
      TabStop,
      WrapCountCache(),
      onTabEnd = false,
    )

  proc tallLineBuffer(): TextBuffer =
    # A short line, then one logical line far taller than the window (25 wrap
    # segments at TextAreaWidth=10), then a trailing short line.
    newTextBuffer(["short", "x".repeat(250), "tail"].join("\n"))

  test "A line taller than the window keeps a deep-segment cursor visible":
    # Repro of the reported bug: with whole-line tops only, a cursor on a deep
    # segment was flung to (0,0); sub-line scroll keeps it on the last row.
    let buf = tallLineBuffer()
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)

    # Cursor on segment 20 (column 200 / TextAreaWidth 10) of the tall line 1.
    vp.adjustWrapAt(buf, 1, 200)

    check vp.topLine == 1
    check vp.topWrapOffset == 11 # 20 - (VisibleHeight - 1)
    check buf.cursorVisualRow(vp, 1, 20) == VisibleHeight - 1

  test "Scrolling up within a tall line moves the top toward the cursor segment":
    let buf = tallLineBuffer()
    let vp = ViewPort(topLine: 1, topWrapOffset: 11, leftCell: 0, width: 80, height: 24)

    # Cursor moves above the current top (segment 10 < offset 11): scroll up so
    # the cursor sits on the first visible row, still mid logical line.
    vp.adjustWrapAt(buf, 1, 100)

    check vp.topLine == 1
    check vp.topWrapOffset == 10
    check buf.cursorVisualRow(vp, 1, 10) == 0

  test "Cursor already visible inside a tall line does not move the top":
    let buf = tallLineBuffer()
    let vp = ViewPort(topLine: 1, topWrapOffset: 11, leftCell: 0, width: 80, height: 24)

    # Segment 15 is within rows 11..20 (visible): no scroll.
    vp.adjustWrapAt(buf, 1, 150)

    check vp.topLine == 1
    check vp.topWrapOffset == 11

  test "Normal-height lines never set a wrap offset":
    let buf = singleRowBuffer(30)
    let vp = ViewPort(topLine: 0, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 25)
    check vp.topWrapOffset == 0

    vp.adjustWrap(buf, 3)
    check vp.topWrapOffset == 0

  test "A stale oversized topWrapOffset is re-clamped, keeping the cursor on-screen":
    # Post-resize state: topWrapOffset was set when topLine was tall, then the
    # text area widened so the line now wraps into far fewer segments. With the
    # cursor on a line below topLine the down-branch leaves the top unchanged, so
    # without a re-clamp the offset stays out of range and calculateWindowCursor
    # would fling the cursor to (0, 0). topLine 3 wraps into 4 segments here.
    let buf = makeWrappingBuffer(30)
    let vp = ViewPort(topLine: 3, topWrapOffset: 20, leftCell: 0, width: 80, height: 24)

    vp.adjustWrap(buf, 5)

    # Invariant restored and the cursor is not pushed above the viewport top.
    check vp.topWrapOffset < buf.wrapAt(vp.topLine)
    check buf.cursorVisualRow(vp, 5, 0) >= 0

suite "renderCodeLensPicker":
  test "No crash with normal dimensions":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 24)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[
        CodeLensItem(line: 0, column: 0, title: "Run Test", command: "test.run"),
        CodeLensItem(line: 0, column: 0, title: "Debug Test", command: "test.debug"),
      ],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisibleItems: 2,
      isActive: true,
    )
    e.renderCodeLensPicker(buffer)

  test "The selected row's number shows where the scroll indicator is hidden":
    let
      e = createTestEditor()
      (savedMode, saved) = (globalColorMode, themeColors)
    var colors = saved
    colors[EditorColorPairIndex.popupWindowScrollBar].foreground.rgb =
      color.rgb("#282c34")
    colors[EditorColorPairIndex.popupWindowScrollBar].background.rgb =
      color.rgb("#282c34")
    setColorMode(cmk16color)
    setThemeColors(colors)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    var buffer = newBuffer(80, 24)
    e.renderCodeLensPicker(buffer)
    var found = false
    for y in 0 ..< 24:
      for x in 0 ..< 79:
        if buffer[x, y].symbol == "1" and buffer[x + 1, y].symbol == ".":
          found = true
          check buffer[x, y].style.fg != buffer[x, y].style.bg
    check found

  test "The selected row's number is readable where its own color is not":
    let
      e = createTestEditor()
      (savedMode, saved) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    setColorMode(cmk24bit)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    # Hard to read on the row, and hidden by the theme.
    for (fg, bg) in {"#0000c0": "#808080", "#808080": "#808080"}:
      var colors = saved
      colors[EditorColorPairIndex.popupWindowScrollBar].foreground.rgb = color.rgb(fg)
      colors[EditorColorPairIndex.popupWindowScrollBar].background.rgb = color.rgb(bg)
      colors[EditorColorPairIndex.popupWinCurrentLine].foreground.rgb =
        color.rgb("#ffffff")
      colors[EditorColorPairIndex.popupWinCurrentLine].background.rgb =
        color.rgb("#0060c0")
      setThemeColors(colors)
      var buffer = newBuffer(80, 24)
      e.renderCodeLensPicker(buffer)
      let row = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
      var found = false
      for y in 0 ..< 24:
        for x in 0 ..< 79:
          if buffer[x, y].symbol == "1" and buffer[x + 1, y].symbol == ".":
            found = true
            check buffer[x, y].style.fg == row.fg
      check found

  test "The selected row's number shows in few colors on a row marked by text only":
    let
      e = createTestEditor()
      (savedMode, saved) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    var colors = saved
    for index in [
      EditorColorPairIndex.popupWindow, EditorColorPairIndex.popupWinCurrentLine,
      EditorColorPairIndex.popupWindowScrollBar,
    ]:
      colors[index].background.rgb = color.rgb("#000000")
    colors[EditorColorPairIndex.popupWindow].foreground.rgb = color.rgb("#ffffff")
    colors[EditorColorPairIndex.popupWinCurrentLine].foreground.rgb =
      color.rgb("#ffff00")
    colors[EditorColorPairIndex.popupWindowScrollBar].foreground.rgb =
      color.rgb("#000000")
    for mode in [cmk24bit, cmk256color, cmk16color, cmk8color]:
      setThemeColors(colors)
      setColorMode(mode)
      var buffer = newBuffer(80, 24)
      e.renderCodeLensPicker(buffer)
      var found = false
      for y in 0 ..< 24:
        for x in 0 ..< 79:
          if buffer[x, y].symbol == "1" and buffer[x + 1, y].symbol == ".":
            found = true
            checkpoint $mode
            check isSurelyReadable(buffer[x, y].style.fg, buffer[x, y].style.bg)
      check found

  test "The other rows' numbers are readable where their own color is not":
    let
      e = createTestEditor()
      (savedMode, saved) = (globalColorMode, themeColors)
    defer:
      setColorMode(savedMode)
      setThemeColors(saved)
    setColorMode(cmk24bit)
    var colors = saved
    colors[EditorColorPairIndex.popupWindowScrollBar].foreground.rgb =
      color.rgb("#0000c0")
    colors[EditorColorPairIndex.popupWindowScrollBar].background.rgb =
      color.rgb("#808080")
    colors[EditorColorPairIndex.popupWindow].foreground.rgb = color.rgb("#cccccc")
    colors[EditorColorPairIndex.popupWindow].background.rgb = color.rgb("#202020")
    setThemeColors(colors)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[
        CodeLensItem(line: 0, column: 0, title: "Run", command: "a"),
        CodeLensItem(line: 0, column: 0, title: "Debug", command: "b"),
      ],
      selectedIndex: 0,
      maxVisibleItems: 2,
      isActive: true,
    )
    var buffer = newBuffer(80, 24)
    e.renderCodeLensPicker(buffer)
    var found = false
    for y in 0 ..< 24:
      for x in 0 ..< 79:
        if buffer[x, y].symbol == "2" and buffer[x + 1, y].symbol == ".":
          found = true
          check buffer[x, y].style.fg ==
            getThemeStyle(EditorColorPairIndex.popupWindow).fg
    check found

  test "The selected row's number keeps its own color in 24-bit color":
    let
      e = createTestEditor()
      savedMode = globalColorMode
    setColorMode(cmk24bit)
    defer:
      setColorMode(savedMode)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    var buffer = newBuffer(80, 24)
    e.renderCodeLensPicker(buffer)
    let
      number = getThemeStyle(EditorColorPairIndex.popupWindowScrollBar)
      row = getThemeStyle(EditorColorPairIndex.popupWinCurrentLine)
    require number.fg != row.fg
    var found = false
    for y in 0 ..< 24:
      for x in 0 ..< 79:
        if buffer[x, y].symbol == "1" and buffer[x + 1, y].symbol == ".":
          found = true
          check buffer[x, y].style.fg == number.fg
          check buffer[x, y].style.bg == row.bg
    check found

  test "No crash with extremely small terminal (regression: popupWidth overflow)":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 5, height: 10)
    e.viewport.height = 10
    e.state.screenCursor = CursorPosition(x: 1, y: 1)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    e.renderCodeLensPicker(buffer)

  test "No crash with zero effective content width":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 6, height: 10)
    e.viewport.height = 10
    e.state.screenCursor = CursorPosition(x: 1, y: 1)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd")],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisibleItems: 1,
      isActive: true,
    )
    e.renderCodeLensPicker(buffer)

  test "No crash when picker is not active":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker.isActive = false
    e.renderCodeLensPicker(buffer)

  test "No crash with zero items":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[], selectedIndex: 0, scrollOffset: 0, maxVisibleItems: 0, isActive: true
    )
    e.renderCodeLensPicker(buffer)

  test "No crash when popup placed off-screen (adjusts to visible area)":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 10)
    e.viewport.height = 10
    e.state.screenCursor = CursorPosition(x: 75, y: 8)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[
        CodeLensItem(line: 0, column: 0, title: "Run Test Long", command: "cmd"),
        CodeLensItem(line: 0, column: 0, title: "Debug", command: "cmd"),
      ],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisibleItems: 2,
      isActive: true,
    )
    e.renderCodeLensPicker(buffer)

  test "Renders popup borders and content on screen":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    buffer.area = Rect(x: 0, y: 0, width: 80, height: 24)
    e.viewport.height = 23
    e.state.screenCursor = CursorPosition(x: 10, y: 5)
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[
        CodeLensItem(line: 0, column: 0, title: "Run", command: "cmd"),
        CodeLensItem(line: 0, column: 0, title: "Debug", command: "cmd"),
      ],
      selectedIndex: 0,
      scrollOffset: 0,
      maxVisibleItems: 2,
      isActive: true,
    )
    e.renderCodeLensPicker(buffer)

    let screen = buffer.toStrings()
    let topBorder = screen[6] # popupY = cursor.y + 1 = 6
    check topBorder.contains("┌")
    check topBorder.contains("┐")
    let contentLine = screen[7]
    check contentLine.contains("│")
    check contentLine.contains("Run")
    let bottomBorder = screen[9] # popupY + visibleCount + 1 = 6 + 2 + 1 = 9
    check bottomBorder.contains("└")
    check bottomBorder.contains("┘")

suite "advanceLayoutForFrame - viewer selection drives the window viewport":
  proc setupViewer(e: Editor, lineCount: int, mode: EditorMode) =
    ## Give the active window a scrollable read-only body and the viewer mode.
    var content = ""
    for i in 0 ..< lineCount:
      if i > 0:
        content.add('\n')
      content.add("line" & $i)
    let win = e.windowManager.windows[0]
    win.setTab(newTextBuffer(content))
    win.mode = mode
    e.state.mode = mode
    win.viewport.topLine = 0

  test "Filer selection below the viewport scrolls the window":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.setupViewer(40, EditorMode.Filer)

    var filerState = FilerState(currentPath: "/tmp", showHidden: false)
    for i in 0 ..< 40:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    filerState.selectedIndex = 35
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    e.advanceLayoutForFrame(buffer)

    check e.windowManager.windows[0].viewport.topLine > 0
    check e.windowManager.windows[0].cursor.line == 35

  test "FileTree selection below the viewport scrolls the window":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.setupViewer(40, EditorMode.FileTree)

    let treeState = FileTreeState(rootPath: "/tmp", selectedIndex: 35)
    for i in 0 ..< 40:
      treeState.flatList.add(FileTreeNode(name: "node" & $i, path: "/tmp/node" & $i))
    e.windowManager.windows[0].modeState =
      ModeState(kind: mskFileTree, fileTree: treeState)

    e.advanceLayoutForFrame(buffer)

    check e.windowManager.windows[0].viewport.topLine > 0
    check e.windowManager.windows[0].cursor.line == 35

  test "Debug selection below the viewport scrolls the window":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.setupViewer(40, EditorMode.Debug)

    let debugState = DebugViewerState(selectedIndex: 35)
    for i in 0 ..< 40:
      debugState.items.add("debug" & $i)
    e.windowManager.windows[0].modeState = ModeState(kind: mskDebug, debug: debugState)

    e.advanceLayoutForFrame(buffer)

    check e.windowManager.windows[0].viewport.topLine > 0
    check e.windowManager.windows[0].cursor.line == 35

  test "Scrolling back to the top follows the selection up":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.setupViewer(40, EditorMode.Filer)

    var filerState = FilerState(currentPath: "/tmp", showHidden: false)
    for i in 0 ..< 40:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    filerState.selectedIndex = 35
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)
    e.advanceLayoutForFrame(buffer)
    check e.windowManager.windows[0].viewport.topLine > 0

    filerState.selectedIndex = 0
    e.advanceLayoutForFrame(buffer)

    check e.windowManager.windows[0].viewport.topLine == 0

  test "a listing scrolls by the rows its wrapped lines are drawn on":
    for mode in [EditorMode.Normal, EditorMode.Visual]:
      checkpoint $mode
      let e = createTestEditor()
      e.setLineWrap(true)
      var buffer = createTestBuffer()
      var lines: seq[string]
      for i in 0 ..< 30:
        lines.add "row" & $i & " " & "x".repeat(200)
      check e.enterViewerMode(
        mskLogViewer,
        ModeState(kind: mskLogViewer),
        newListingBuffer(lines.join("\n")),
        vpInPlace,
      ).isOk
      e.setMode(mode)
      e.activeWindow.cursor.line = 12

      e.layoutAndRender(buffer)

      check e.activeWindow.viewport.topLine > 0
      let row = e.state.screenCursor.y
      check "row12 " in buffer.rowText(row, 40)

suite "renderSplitView - Buffer manager colors":
  test "Active and modified rows take their theme colors":
    let e = createTestEditor()
    let savedMode = globalColorMode
    defer:
      setColorMode(savedMode)
    # Not the terminal's: fewer colors draw the rows alike.
    setColorMode(cmk24bit)
    var buffer = createTestBuffer()
    let active = e.tabBuffer(e.activeWindow)
    active.takeName("/active.nim")
    let modified = newTextBuffer("x")
    modified.takeName("/modified.nim")
    modified.markUnrecordedChange()
    let plain = newTextBuffer("x")
    plain.takeName("/plain.nim")
    e.addBuffer(plain)
    e.addBuffer(modified)

    let state = newBufferManagerState()
    state.updateEntries(e.getBufferInfos(active.id))
    check e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: state),
      state.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk

    e.layoutAndRender(buffer)

    proc fgOf(name: string): Option[ColorValue] =
      for y in 0 ..< buffer.area.height:
        let x = buffer.rowText(y, buffer.area.width).find("/" & name)
        if x >= 0:
          return some(buffer[x, y].style.fg)

    check fgOf("active.nim") == some(getThemeStyle(bufferManagerActive).fg)
    check fgOf("modified.nim") == some(getThemeStyle(bufferManagerModified).fg)
    check fgOf("plain.nim").isSome
    check fgOf("plain.nim") != some(getThemeStyle(bufferManagerActive).fg)
    check fgOf("plain.nim") != some(getThemeStyle(bufferManagerModified).fg)

  test "Each name follows its mark, in the name's color":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    let active = e.tabBuffer(e.activeWindow)
    active.takeName("/active.nim")
    let modified = newTextBuffer("x")
    modified.takeName("/modified.nim")
    modified.markUnrecordedChange()
    e.addBuffer(modified)

    let state = newBufferManagerState()
    state.updateEntries(e.getBufferInfos(active.id))
    check e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: state),
      state.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk

    e.layoutAndRender(buffer)

    let want = "  " & $modified.id.int & ": [+] /modified.nim"
    var row = -1
    for y in 0 ..< buffer.area.height:
      if buffer.rowText(y, want.len) == want:
        row = y
    check row >= 0
    if row >= 0:
      check buffer[2, row].style.fg == getThemeStyle(bufferManagerModified).fg
    for y in 0 ..< buffer.area.height:
      check "Buffer Manager" notin buffer.rowText(y, buffer.area.width)

  proc openBufferManager(e: Editor) =
    let state = newBufferManagerState()
    state.updateEntries(e.getBufferInfos(e.tabBuffer(e.activeWindow).id))
    check e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: state),
      state.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk

  test "A search match at a name's start leaves its mark unpainted":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.tabBuffer(e.activeWindow).takeName("/a.nim")
    e.openBufferManager()
    e.state.input.search.hlsearch = true
    e.state.input.search.last = SearchSpec(pattern: "/")

    e.layoutAndRender(buffer)

    var row = -1
    for y in 0 ..< buffer.area.height:
      if buffer.rowText(y, 2) == "% ":
        row = y
    check row >= 0
    if row >= 0:
      let
        width = e.activeWindow.rowMarkWidth
        searchBg = getThemeStyle(EditorColorPairIndex.searchResult).bg
      check buffer[width, row].style.bg == searchBg
      for x in 0 ..< width:
        check buffer[x, row].style.bg != searchBg

  test "A window too narrow for the marks shows the names":
    let e = createTestEditor()
    var buffer = newBuffer(8, 24)
    buffer.area = Rect(x: 0, y: 0, width: 8, height: 24)
    e.viewport.width = 8
    e.viewport.height = 23
    e.tabBuffer(e.activeWindow).takeName("/a.nim")
    e.openBufferManager()

    e.advanceLayoutForFrame(buffer)
    e.layoutAndRender(buffer)

    check e.activeWindow.rowMarkWidth == 0
    var found = false
    for y in 0 ..< buffer.area.height:
      if buffer.rowText(y, 6) == "/a.nim":
        found = true
    check found

  test "The cursor column shows on the names":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.tabBuffer(e.activeWindow).takeName("/a.nim")
    let other = newTextBuffer("x")
    other.takeName("/b.nim")
    e.addBuffer(other)
    e.openBufferManager()
    e.activeWindow.cursor = BufferPosition(line: 0, column: 2)
    e.showCursorColumn = true

    e.layoutAndRender(buffer)

    let x = e.activeWindow.rowMarkWidth + 2
    var row = -1
    for y in 0 ..< buffer.area.height:
      if "/b.nim" in buffer.rowText(y, buffer.area.width):
        row = y
    require row >= 0
    check buffer[x, row].style.bg == cursorColumnHighlightStyle().bg
    check buffer[x + 1, row].style.bg != cursorColumnHighlightStyle().bg

suite "renderSplitView - Filer marks":
  proc openFiler(e: Editor, entries: seq[FileEntry]) =
    let state = FilerState(currentPath: "/tmp", entries: entries)
    check e.enterViewerMode(
      mskFiler,
      ModeState(kind: mskFiler, filer: state),
      state.createFilerTextBuffer(false),
      vpInPlace,
    ).isOk

  proc file(name: string): FileEntry =
    FileEntry(name: name, kind: fekFile, targetKind: fekFile)

  proc rowOf(buffer: Buffer, text: string): int =
    for y in 0 ..< buffer.area.height:
      if buffer.rowText(y, text.len).startsWith(text):
        return y
    -1

  test "Each name follows its mark, in the name's style":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.openFiler(
      @[
        FileEntry(name: "src", kind: fekDirectory, targetKind: fekDirectory),
        file("a.nim"),
      ]
    )

    e.layoutAndRender(buffer)

    let
      dirRow = buffer.rowOf(" ▸ src/")
      fileRow = buffer.rowOf("   a.nim")
    check dirRow >= 0
    check fileRow == dirRow + 1
    check buffer[1, dirRow].style == buffer[3, dirRow].style
    check buffer[1, fileRow].style.fg == buffer[3, fileRow].style.fg
    check buffer[1, dirRow].style.bg != buffer[1, fileRow].style.bg

  test "A name shaped like a conflict marker is not painted as one":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.config.highlight.gitConflict = true
    e.openFiler(@[file("a.nim"), file("======="), file("b.nim")])

    e.layoutAndRender(buffer)

    let
      markerRow = buffer.rowOf("   =======")
      fileRow = buffer.rowOf("   b.nim")
    check markerRow >= 0
    check buffer[3, markerRow].style == buffer[3, fileRow].style

  test "The cursor column does not stripe the names":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.openFiler(@[file("a.nim"), file("b.nim")])

    e.showCursorColumn = false
    e.layoutAndRender(buffer)
    let
      y = buffer.rowOf("   b.nim")
      plain = buffer[3, y].style
    check y >= 0
    e.showCursorColumn = true
    e.layoutAndRender(buffer)

    check buffer[3, y].style == plain

suite "advanceLayoutForFrame - Config view follows the config":
  proc setupConfig(e: Editor, section, name: string): ConfigModeState =
    ## Give the active window a Config view and select one row of it.
    let state = newConfigModeState(e.config)
    let win = e.windowManager.windows[0]
    win.mode = EditorMode.Config
    e.state.mode = EditorMode.Config
    win.modeState = ModeState(kind: mskConfig, config: state)
    for i, item in state.items:
      if item.section == section and item.displayName == name:
        state.selectedIndex = i
        return state
    raiseAssert section & "." & name & " not listed"

  test "a row shown by a change elsewhere appears on the next frame":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.config.theme.kind = tkDefault
    let state = e.setupConfig("Theme", "kind")

    e.config.theme.kind = tkConfig
    themeInUse = ThemeConfig(kind: tkConfig)
    e.advanceLayoutForFrame(buffer)

    var hasColors = false
    for item in state.items:
      hasColors = hasColors or item.section == "Theme Colors"
    check hasColors
    # The selected row is still listed, so the selection stays on it.
    check state.items[state.selectedIndex].displayName == "kind"

  test "an edit whose row the frame hides is cancelled and reported":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.config.theme.kind = tkConfig
    themeInUse = ThemeConfig(kind: tkConfig)
    let state = e.setupConfig("Theme Colors", "keyword.fg")
    state.startEdit()
    require state.isEditing

    e.config.theme.kind = tkDefault
    e.advanceLayoutForFrame(buffer)

    check not state.isEditing
    check state.editBuffer == ""
    check e.state.statusMessage == "Setting disappeared; the edit was cancelled"

suite "editor_render_views - sanitize control characters":
  test "renderBottomLines sanitizes single-line statusMessage":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = 23
    e.state.statusMessage = "Opened: /tmp/a\x1B[2J/b\x00c\x7F.nim"
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    var hasCtrl = false
    for y in 0 ..< buffer.area.height:
      for x in 0 ..< buffer.area.width:
        let sym = buffer[x, y].symbol
        for r in sym.runes:
          if int(r) < 0x20 or int(r) == 0x7F:
            hasCtrl = true
    check not hasCtrl
    # Sanitized content still visible as spaces
    var line = ""
    for x in 0 ..< buffer.area.width:
      line.add(buffer[x, buffer.area.height - 1].symbol)
    check "Opened: /tmp/a [2J/b c .nim" in line or "Opened:" in line

  test "renderBottomLines sanitizes multi-line statusMessage each line":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = 23
    e.state.statusMessage = "line1\x1B[2J\nline2\x00bad\nline3\x7Fend"
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    var hasCtrl = false
    for y in 0 ..< buffer.area.height:
      for x in 0 ..< buffer.area.width:
        for r in buffer[x, y].symbol.runes:
          if int(r) < 0x20 or int(r) == 0x7F:
            hasCtrl = true
    check not hasCtrl

  test "renderTempMessages sanitizes control characters":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = 23
    e.showMessages(
      @[
        " jump line col file", "   1   10  5 /tmp/a\x1Bfile\x00.nim",
        "   2   20 10 /tmp/b\x7Fname.nim",
      ]
    )
    e.advanceLayoutForFrame(buffer)
    e.renderTempMessages(buffer)
    var hasCtrl = false
    for y in 0 ..< buffer.area.height:
      for x in 0 ..< buffer.area.width:
        for r in buffer[x, y].symbol.runes:
          if int(r) < 0x20 or int(r) == 0x7F:
            hasCtrl = true
    check not hasCtrl
    var all = ""
    for y in 0 ..< buffer.area.height:
      for x in 0 ..< buffer.area.width:
        all.add(buffer[x, y].symbol)
    check "a file" in all or "a" in all

  test "sanitized message displayWidth consistent":
    let e = createTestEditor()
    var buffer = createTestBuffer()
    e.viewport.width = 80
    e.viewport.height = 23
    e.state.statusMessage = "漢\x00字🎉\x1B test"
    e.advanceLayoutForFrame(buffer)
    e.renderBottomLines(buffer)
    var hasCtrl = false
    for y in 0 ..< buffer.area.height:
      for x in 0 ..< buffer.area.width:
        for r in buffer[x, y].symbol.runes:
          if int(r) < 0x20 or int(r) == 0x7F:
            hasCtrl = true
    check not hasCtrl

suite "renderSplitView - an inactive Config window leaves the cursor alone":
  proc openConfigBeside(e: Editor): tuple[configWin, activeWin: EditorWindow] =
    ## Open Config in a vertical split, then focus the window beside it.
    result.activeWin = e.activeWindow
    require e.enterViewerMode(
      mskConfig,
      ModeState(kind: mskConfig, config: newConfigModeState(e.config)),
      newTextBuffer(""),
      vpVSplit,
    ).isOk
    result.configWin = e.activeWindow
    e.switchToNextWindow()
    require e.activeWindow == result.activeWin
    require result.configWin.mode == EditorMode.Config

  proc startEditing(window: EditorWindow) =
    let configState = window.modeState.config
    for i, item in configState.items:
      if item.kind == cvkInt:
        configState.selectedIndex = i
        break
    configState.startEdit()
    require configState.isEditing()

  test "the active Normal window keeps its cursor visible":
    let e = createTestEditor()
    discard e.openConfigBeside()

    var buffer = createTestBuffer()
    e.layoutAndRender(buffer)

    check e.state.cursorVisible

  test "a Config window being edited does not take the screen cursor":
    let e = createTestEditor()
    let (configWin, activeWin) = e.openConfigBeside()
    configWin.startEditing()
    require configWin.viewport.x != activeWin.viewport.x

    var buffer = createTestBuffer()
    e.advanceLayoutForFrame(buffer)
    let placed = e.state.screenCursor
    e.renderSplitView(buffer)

    check e.state.screenCursor == placed
    check e.state.cursorVisible

  test "a Config window being edited does not show a Filer's hidden cursor":
    let e = createTestEditor()
    let (configWin, activeWin) = e.openConfigBeside()
    configWin.startEditing()
    activeWin.mode = EditorMode.Filer
    activeWin.modeState = ModeState(
      kind: mskFiler, filer: FilerState(currentPath: "/tmp", showHidden: false)
    )

    var buffer = createTestBuffer()
    e.layoutAndRender(buffer)

    check not e.state.cursorVisible

  test "the active Config window still owns the cursor while editing":
    let e = createTestEditor()
    let (configWin, _) = e.openConfigBeside()
    configWin.startEditing()
    e.switchToNextWindow()
    require e.activeWindow == configWin
    e.state.cursorVisible = false

    var buffer = createTestBuffer()
    e.layoutAndRender(buffer)

    let
      configState = configWin.modeState.config
      viewport = configWin.viewport
      item = configState.items[configState.selectedIndex]
      prefix = item.itemNamePrefix(calcMaxNameWidth(configState.items, viewport.width))
      editBg = getThemeStyle(EditorColorPairIndex.configModeEditMode).bg
      cursor = e.state.screenCursor

    check e.state.cursorVisible
    check cursor.x == viewport.x + prefix.len + configState.getEditInfo().cursor
    check buffer[cursor.x, cursor.y].style.bg == editBg

  proc focusAway(e: Editor, activeWin: EditorWindow) =
    e.focusWindow(e.windowManager.windows.find(activeWin))
    require e.activeWindow == activeWin

  test "leaving a Config window discards its edit":
    let e = createTestEditor()
    let (configWin, activeWin) = e.openConfigBeside()
    configWin.startEditing()
    let configState = configWin.modeState.config
    let
      item = configState.items[configState.selectedIndex]
      original = item.formatItemForDisplay(configState.config, 40)
    e.focusWindow(e.windowManager.windows.find(configWin))
    require configState.isEditing()
    configState.editBuffer = "12345"

    e.focusAway(activeWin)

    check not configState.isEditing()
    check configState.getEditInfo().buffer == ""
    check item.formatItemForDisplay(configState.config, 40) == original

  test "leaving a Config window closes its enum popup":
    let e = createTestEditor()
    let (configWin, activeWin) = e.openConfigBeside()
    let configState = configWin.modeState.config
    for i, item in configState.items:
      if item.kind == cvkEnum:
        configState.selectedIndex = i
        break
    configState.openEnumPopup()
    require configState.isEnumPopupOpen()
    e.focusWindow(e.windowManager.windows.find(configWin))

    e.focusAway(activeWin)

    check not configState.isEnumPopupOpen()

  test "an inactive Config window keeps its query during a live search":
    let e = createTestEditor()
    let (configWin, _) = e.openConfigBeside()
    let configState = configWin.modeState.config
    var name = ""
    for item in configState.items:
      if item.kind != cvkSection:
        name = item.displayName
        break
    configState.setSearchQuery(name, Forward)
    configState.selectedIndex = 0
    e.state.input.search.hlsearch = true
    e.state.input.search.hlsearchTempDisabled = false
    e.state.input.search.incsearch = true
    e.state.overlay = some(okSearch)
    e.state.input.line.text = "no such setting"

    var buffer = createTestBuffer()
    e.layoutAndRender(buffer)

    let hlBg = searchHighlightStyle().bg
    var highlighted = 0
    for y in 0 ..< buffer.area.height:
      for x in configWin.viewport.x ..< configWin.viewport.x + configWin.viewport.width:
        if buffer[x, y].style.bg == hlBg:
          inc highlighted
    check highlighted > 0

suite "renderSplitView - Global tab line":
  proc frame(e: Editor): Buffer =
    ## Draw a whole frame on an 80x24 screen, as the main loop does.
    result = createTestBuffer()
    clearBuffer(result)
    discard e.updateViewportSize(result)
    e.advanceLayoutForFrame(result)
    e.renderSplitView(result)

  proc twoBuffers(): Editor =
    ## "/a.nim" (number 1) in the window, and "/b.nim" (number 2).
    result = createTestEditor(tabLine = true)
    result.tabBuffer(result.activeWindow).takeName("/a.nim")
    discard result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "alpha")
    result.activeBuffer.markSaved()
    let b = newTextBuffer("beta")
    b.takeName("/b.nim")
    result.addBuffer(b)

  let
    tabStyle = getThemeStyle(EditorColorPairIndex.tab, {StyleModifier.Bold})
    currentTabStyle = getThemeStyle(EditorColorPairIndex.currentTab)

  test "One line above stacked windows lists every buffer":
    let e = twoBuffers()
    discard e.frame()
    check e.hsplit().isOk

    let buffer = e.frame()

    check rowText(buffer, 0, 14) == " a.nim  b.nim "
    let (top, bottom) = (e.windowManager.windows[0], e.windowManager.windows[1])
    check top.viewport.y == 1
    # Each window starts its text on its first row.
    check "alpha" in rowText(buffer, top.viewport.y, 80)
    check "alpha" in rowText(buffer, bottom.viewport.y, 80)

  test "One line across side-by-side windows":
    let e = twoBuffers()
    discard e.frame()
    check e.vsplit().isOk

    let buffer = e.frame()

    check "│" notin rowText(buffer, 0, 80)
    check buffer[79, 0].style == tabStyle
    for window in e.windowManager.windows:
      check window.viewport.y == 1

  test "The line spans the FileTree beside a window":
    let e = twoBuffers()
    discard e.frame()
    e.toggleFileTree(none(string), e.activeBuffer())
    require e.activeWindow.mode == EditorMode.FileTree

    let buffer = e.frame()

    check e.windowManager.windows[0].viewport.y == 1
    check rowText(buffer, 0, 14) == " a.nim  b.nim "
    # The FileTree shows no buffer of the list.
    check buffer[1, 0].style == tabStyle

  test "Marks the buffer the active window shows, not another window's":
    let e = twoBuffers()
    discard e.frame()
    check e.vsplit().isOk
    check e.switchToBuffer($e.listedBuffers[1].id.int)

    let buffer = e.frame()

    check buffer[1, 0].style == tabStyle
    check buffer[8, 0].style == currentTabStyle

  test "Marks nothing while the active window shows a viewer":
    let e = twoBuffers()
    discard e.frame()
    let state = newBufferManagerState()
    state.updateEntries(e.getBufferInfos(e.tabBuffer(e.activeWindow).id))
    check e.enterViewerMode(
      mskBufferManager,
      ModeState(kind: mskBufferManager, bufferManager: state),
      state.createBufferManagerTextBuffer(),
      vpInPlace,
    ).isOk

    let buffer = e.frame()

    check rowText(buffer, 0, 14) == " a.nim  b.nim "
    for x in 0 ..< 80:
      check buffer[x, 0].style != currentTabStyle

  test "Stacked windows show as many text rows each":
    let e = twoBuffers()
    discard e.frame()
    check e.hsplit().isOk
    discard e.frame()

    let (top, bottom) = (e.windowManager.windows[0], e.windowManager.windows[1])
    check e.textRows(top) == e.textRows(bottom)

  test "Showing and hiding the tab line moves the windows a row":
    let e = createTestEditor(tabLine = false)
    discard e.frame()
    check e.hsplit().isOk
    discard e.frame()
    let (top, bottom) = (e.windowManager.windows[0], e.windowManager.windows[1])
    check top.viewport.y == 0
    let (topHeight, bottomHeight) = (top.viewport.height, bottom.viewport.height)

    e.state.showTabLine = true
    let buffer = e.frame()

    # As Vim, the bottom window gives the row; the one above keeps its height.
    check top.viewport.y == 1
    check top.viewport.height == topHeight
    check bottom.viewport.height == bottomHeight - 1
    check top.viewport.y + top.viewport.height <= bottom.viewport.y
    check bottom.viewport.y + bottom.viewport.height == 24 - CommandRowHeight
    check buffer[0, 0].style == currentTabStyle

    e.state.showTabLine = false
    discard e.frame()

    check top.viewport.y == 0
    check top.viewport.height == topHeight
    check bottom.viewport.height == bottomHeight
    check bottom.viewport.y + bottom.viewport.height == 24 - CommandRowHeight

  test "The tab line ends with the tab page numbers, the current one marked":
    let e = createTestEditor(tabLine = true)
    var buffer = e.frame()
    let right = buffer.area.width - 1
    check buffer[right - 1, 0].symbol == " "

    check e.newTabPage().isOk
    buffer = e.frame()
    var ends = ""
    for x in right - 5 .. right:
      ends.add buffer[x, 0].symbol
    check ends == " 1  2 "
    check buffer[right - 1, 0].style == currentTabStyle
    check buffer[right - 4, 0].style != currentTabStyle

  test "A blank parts a cut tab from the current tab page number":
    let e = createTestEditor(tabLine = true)
    discard e.frame()
    check e.newTabPage().isOk
    e.goToTabPage(e.tabPages[0])
    # The last buffer, so no count follows its tab.
    check e.tryActivateBuffer(e.listedBuffers[^1].id).isOk
    e.activeBuffer.takeName("/" & "x".repeat(300))
    let
      buffer = e.frame()
      numbersX = buffer.area.width - 6
    check buffer[numbersX, 0].style == currentTabStyle
    check buffer[numbersX - 1, 0].symbol == " "
    check buffer[numbersX - 1, 0].style != currentTabStyle
    check buffer[numbersX - 2, 0].style == currentTabStyle
    check e.tabLineTabAt(0, numbersX - 2).isSome
    check e.tabLineTabAt(0, numbersX - 1).isNone
    check e.tabLinePageAt(0, numbersX - 1).isNone
    check e.tabLinePageAt(0, numbersX).isSome

  test "Showing the tab line keeps heights set by hand":
    let e = createTestEditor(tabLine = false)
    discard e.frame()
    check e.hsplit().isOk
    discard e.frame()
    for _ in 1 .. 5:
      e.increaseWindowHeight()
    discard e.frame()
    let heights = e.windowManager.windows.mapIt(it.viewport.height)
    check heights[0] != heights[1]

    e.state.showTabLine = true
    discard e.frame()
    e.state.showTabLine = false
    discard e.frame()

    check e.windowManager.windows.mapIt(it.viewport.height) == heights
