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

## Tests for log_viewer_handler.nim
## This module tests the Log Viewer mode command handler functionality.

import std/[unittest, strutils]

import ../src/moepkg/[types, modes, key_bindings, log_viewer, config]
import ../src/moepkg/buffer/core
import ../src/moepkg/command_handlers/log_viewer_handler

const TestViewportHeight = 24

proc charKey(c: string, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a character key combo
  KeyCombo(isSpecial: false, char: c, modifiers: mods)

proc specialKey(sk: SpecialKey, mods: set[KeyModifier] = {}): KeyCombo =
  ## Helper to create a special key combo
  KeyCombo(isSpecial: true, special: sk, fnNum: 0, modifiers: mods)

proc newTestEditorState(): EditorState =
  ## Create a test EditorState with default values
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.LogViewer,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )
  result = EditorState(
    activeWindow: window,
    windowDisplay: WindowDisplayState(viewportReservedLines: 2), # status + command line
    config: newEditorConfig(),
  )

proc newTestBuffer(content: string = ""): TextBuffer =
  ## Create a test buffer with optional content
  newTextBuffer(content)

suite "log_viewer_handler: LogViewerState":
  test "fresh LogViewerState has waitingForG reset":
    let logState = newLogViewerState()
    check logState.waitingForG == false

suite "log_viewer_handler: handleLogViewerModeKey - Basic movement keys":
  test "j key moves down":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    check state.cursor.line == 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("j"))

    check result.kind == lvrHandled
    check state.cursor.line == 1

  test "k key moves up":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = 2

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("k"))

    check result.kind == lvrHandled
    check state.cursor.line == 1

  test "k key does not move above first line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    check state.cursor.line == 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("k"))

    check result.kind == lvrHandled
    check state.cursor.line == 0

  test "j key does not move below last line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = buffer.len - 1

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("j"))

    check result.kind == lvrHandled
    check state.cursor.line == buffer.len - 1

  test "h key moves left":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    state.cursor.column = 3

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("h"))

    check result.kind == lvrHandled
    check state.cursor.column == 2

  test "h key does not move past column 0":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    check state.cursor.column == 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("h"))

    check result.kind == lvrHandled
    check state.cursor.column == 0

  test "l key moves right":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("l"))

    check result.kind == lvrHandled
    check state.cursor.column == 1

  test "l key does not move past end of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    state.cursor.column = 4 # 'o' is at index 4, line length is 6 (includes \n)

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("l"))

    check result.kind == lvrHandled
    check state.cursor.column <= buffer.getLineLen(0) - 1

suite "log_viewer_handler: handleLogViewerModeKey - Arrow keys":
  test "Down arrow moves down":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    check state.cursor.line == 0

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skDown)
    )

    check result.kind == lvrHandled
    check state.cursor.line == 1

  test "Up arrow moves up":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = 2

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skUp)
    )

    check result.kind == lvrHandled
    check state.cursor.line == 1

  test "Left arrow moves left":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    state.cursor.column = 3

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skLeft)
    )

    check result.kind == lvrHandled
    check state.cursor.column == 2

  test "Right arrow moves right":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skRight)
    )

    check result.kind == lvrHandled
    check state.cursor.column == 1

suite "log_viewer_handler: handleLogViewerModeKey - Line position keys":
  test "0 moves to beginning of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.cursor.column = 5

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("0"))

    check result.kind == lvrHandled
    check state.cursor.column == 0

  test "$ moves to end of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("$"))

    check result.kind == lvrHandled
    # Implementation uses max(0, lineLen - 1) which is last char position
    check state.cursor.column == buffer.getLineLen(0) - 1

  test "Home moves to beginning of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.cursor.column = 5

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skHome)
    )

    check result.kind == lvrHandled
    check state.cursor.column == 0

  test "End moves to end of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skEnd)
    )

    check result.kind == lvrHandled
    # Implementation uses max(0, lineLen - 1) which is last char position
    check state.cursor.column == buffer.getLineLen(0) - 1

suite "log_viewer_handler: handleLogViewerModeKey - gg and G commands":
  test "gg moves to first line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\nline4\nline5\n")
      state = newTestEditorState()
    state.cursor.line = 3

    # First 'g' - starts waiting
    let result1 =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("g"))
    check result1.kind == lvrHandled
    check logState.waitingForG == true
    check state.cursor.line == 3 # Not moved yet

    # Second 'g' - executes gg
    let result2 =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("g"))
    check result2.kind == lvrHandled
    check logState.waitingForG == false
    check state.cursor.line == 0
    check state.cursor.column == 0

  test "g followed by non-g cancels and falls through":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\nline4\n")
      state = newTestEditorState()
    state.cursor.line = 1

    # First 'g' - starts waiting
    let result1 =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("g"))
    check result1.kind == lvrHandled
    check logState.waitingForG == true

    # Non-'g' key - cancels waiting and falls through to normal handling
    let result2 =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("j"))
    check logState.waitingForG == false
    # The key falls through and 'j' is handled normally
    check result2.kind == lvrHandled
    check state.cursor.line == 2 # moved down from line 1 to line 2

  test "g followed by a modified g, * or # is not a g command":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo\nfoo\nline3\nline4\n")
      state = newTestEditorState()
    for m in [kmCtrl, kmAlt]:
      for ch in ["g", "*", "#"]:
        state.cursor.line = 2
        discard handleLogViewerModeKey(
          logState, buffer, state, TestViewportHeight, charKey("g")
        )
        check logState.waitingForG
        let r = handleLogViewerModeKey(
          logState, buffer, state, TestViewportHeight, charKey(ch, {m})
        )
        check r.kind == lvrUnhandled
        check not logState.waitingForG
        check state.cursor.line == 2

  test "modified letters fall through instead of acting as the plain key":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\nline4\n")
      state = newTestEditorState()
    for m in [kmCtrl, kmAlt]:
      state.cursor.line = 1
      for ch in (if m == kmAlt: @["g", "G", "j", "k"] else: @["g", "G", "k"]):
        let r = handleLogViewerModeKey(
          logState, buffer, state, TestViewportHeight, charKey(ch, {m})
        )
        check r.kind == lvrUnhandled
      check not logState.waitingForG
      check state.cursor.line == 1

  test "Backspace and Ctrl-h move left and wrap to the previous line as Vim's <BS>":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("abc\nxy\n")
      state = newTestEditorState()
    state.cursor.line = 1
    state.cursor.column = 0
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skBackspace)
    ).kind == lvrHandled
    check state.cursor.line == 0
    check state.cursor.column == 2
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("h", {kmCtrl})
    ).kind == lvrHandled
    check state.cursor.column == 1

  test "a modified Backspace falls through":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("abc\nxy\n")
      state = newTestEditorState()
    state.cursor.line = 1
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skBackspace, {kmAlt})
    ).kind == lvrUnhandled
    check state.cursor.line == 1
    check state.cursor.column == 0

  test "Ctrl-n moves down and Ctrl-p up as in Vim":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("a\nb\nc\n")
      state = newTestEditorState()
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("n", {kmCtrl})
    ).kind == lvrHandled
    check state.cursor.line == 1
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("p", {kmCtrl})
    ).kind == lvrHandled
    check state.cursor.line == 0

  test "Ctrl-j moves down as j does and Ctrl-h left as h does":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\n")
      state = newTestEditorState()
    state.cursor.column = 2
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("j", {kmCtrl})
    ).kind == lvrHandled
    check state.cursor.line == 1
    check handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("h", {kmCtrl})
    ).kind == lvrHandled
    check state.cursor.column == 1

  test "G moves to last line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\nline4\nline5\n")
      state = newTestEditorState()
    check state.cursor.line == 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("G"))

    check result.kind == lvrHandled
    check state.cursor.line == buffer.len - 1
    check state.cursor.column == 0

suite "log_viewer_handler: handleLogViewerModeKey - Half page and full page movement":
  test "Ctrl+d moves half page down":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer(
        "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25\nline26\nline27\nline28\nline29\nline30\n"
      )
      state = newTestEditorState()
    check state.cursor.line == 0

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("d", {kmCtrl})
    )

    check result.kind == lvrHandled
    # Half page is (viewportHeight - reservedLines) / 2
    let contentHeight = TestViewportHeight - state.windowDisplay.viewportReservedLines
    check state.cursor.line == contentHeight div 2

  test "Ctrl+u moves half page up":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer(
        "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25\nline26\nline27\nline28\nline29\nline30\n"
      )
      state = newTestEditorState()
    let contentHeight = TestViewportHeight - state.windowDisplay.viewportReservedLines
    state.cursor.line = 20

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("u", {kmCtrl})
    )

    check result.kind == lvrHandled
    check state.cursor.line == 20 - (contentHeight div 2)

  test "Ctrl+u does not go below 0":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = 1

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("u", {kmCtrl})
    )

    check result.kind == lvrHandled
    check state.cursor.line == 0

  test "Ctrl+d does not exceed last line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = 2

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("d", {kmCtrl})
    )

    check result.kind == lvrHandled
    check state.cursor.line == buffer.len - 1

  test "Ctrl+f moves full page down":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer(
        "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25\nline26\nline27\nline28\nline29\nline30\nline31\nline32\nline33\nline34\nline35\nline36\nline37\nline38\nline39\nline40\nline41\nline42\nline43\nline44\nline45\nline46\nline47\nline48\nline49\nline50\n"
      )
      state = newTestEditorState()
    check state.cursor.line == 0

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("f", {kmCtrl})
    )

    check result.kind == lvrHandled
    let contentHeight = TestViewportHeight - state.windowDisplay.viewportReservedLines
    check state.cursor.line == contentHeight

  test "Ctrl+b moves full page up":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer(
        "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25\nline26\nline27\nline28\nline29\nline30\nline31\nline32\nline33\nline34\nline35\nline36\nline37\nline38\nline39\nline40\nline41\nline42\nline43\nline44\nline45\nline46\nline47\nline48\nline49\nline50\n"
      )
      state = newTestEditorState()
    let contentHeight = TestViewportHeight - state.windowDisplay.viewportReservedLines
    state.cursor.line = 30

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("b", {kmCtrl})
    )

    check result.kind == lvrHandled
    check state.cursor.line == 30 - contentHeight

suite "log_viewer_handler: handleLogViewerModeKey - Word motion":
  test "w moves to next word":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world test\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("w"))

    check result.kind == lvrHandled
    check state.cursor.column == 6 # 'w' in "world"

  test "b moves to previous word":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world test\n")
      state = newTestEditorState()
    state.cursor.column = 6

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("b"))

    check result.kind == lvrHandled
    check state.cursor.column == 0 # 'h' in "hello"

  test "e moves to end of word":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world test\n")
      state = newTestEditorState()
    state.cursor.column = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("e"))

    check result.kind == lvrHandled
    check state.cursor.column == 4 # 'o' at end of "hello"

suite "log_viewer_handler: handleLogViewerModeKey - Paragraph motion":
  test "} moves to next blank line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\n\nline4\nline5\n")
      state = newTestEditorState()
    state.cursor.line = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("}"))

    check result.kind == lvrHandled
    check state.cursor.line == 2 # blank line
    check state.cursor.column == 0

  test "{ moves to previous blank line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\n\nline4\nline5\n")
      state = newTestEditorState()
    state.cursor.line = 4

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("{"))

    check result.kind == lvrHandled
    check state.cursor.line == 2 # blank line
    check state.cursor.column == 0

suite "log_viewer_handler: handleLogViewerModeKey - Mode transitions":
  test ": enters command mode":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey(":"))

    check result.kind == lvrEnterCommand

  test "/ enters forward search mode":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("/"))

    check result.kind == lvrEnterSearchForward

  test "? enters backward search mode":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("?"))

    check result.kind == lvrEnterSearchBackward

  test "q quits log viewer":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("q"))

    check result.kind == lvrQuit

  test "r refreshes log content":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("r"))

    check result.kind == lvrRefresh

  test "Escape stays in log viewer (like Vim help)":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skEscape)
    )

    check result.kind == lvrHandled

  test "v enters characterwise Visual selection":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("v"))

    check result.kind == lvrEnterVisual
    check result.visualKind == vskChar

  test "V enters linewise Visual selection":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("V"))

    check result.kind == lvrEnterVisual
    check result.visualKind == vskLine

  test "Ctrl-v enters blockwise Visual selection":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, charKey("v", {kmCtrl})
    )

    check result.kind == lvrEnterVisual
    check result.visualKind == vskBlock

suite "log_viewer_handler: handleLogViewerModeKey - Search navigation":
  test "n searches forward with last search text":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\ntest here\nline3\ntest again\nline5\n")
      state = newTestEditorState()
    state.input.search.last.pattern = "test"
    state.cursor.line = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))

    check result.kind == lvrHandled
    check state.cursor.line == 1 # first "test"

  test "n to a match at the end of a line puts the cursor on the last character":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("abc\nde\n")
      state = newTestEditorState()
    state.input.search.last.pattern = "$"

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))
    check state.cursor == BufferPosition(line: 0, column: 2)

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))
    check state.cursor == BufferPosition(line: 1, column: 1)

  test "N searches backward with last search text":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\ntest here\nline3\ntest again\nline5\n")
      state = newTestEditorState()
    state.input.search.last.pattern = "test"
    state.cursor.line = 4

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("N"))

    check result.kind == lvrHandled
    check state.cursor.line == 3 # second "test"

  test "n goes the way the last search went, N the other way":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test 0\ntest 1\ntest 2\n")
      state = newTestEditorState()
    state.input.search.last = SearchSpec(pattern: "test", direction: Backward)
    state.input.search.hlsearchTempDisabled = true
    state.cursor.line = 1

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))
    check state.cursor.line == 0
    check not state.input.search.hlsearchTempDisabled

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("N"))
    check state.cursor.line == 1

  test "n with no previous search shows message":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()
    state.input.search.last.pattern = ""

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))

    check result.kind == lvrHandled
    check state.statusMessage == "E35: No previous regular expression"

  test "N with no previous search shows message":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()
    state.input.search.last.pattern = ""

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("N"))

    check result.kind == lvrHandled
    check state.statusMessage == "E35: No previous regular expression"

  test "* searches for word under cursor":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world hello again\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on "hello"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<hello\\>"
    check state.input.search.last.noSmartcase

  test "# from inside a word searches from its start":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo bar foo\n")
      state = newTestEditorState()
    state.cursor.column = 2

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("#"))

    check state.cursor.column == 8

  test "* takes the word after the cursor, as Normal mode's":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("a-b abc日本\n")
      state = newTestEditorState()
    state.cursor.column = 1

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check state.input.search.last == SearchSpec(pattern: "\\<b\\>", noSmartcase: true)
    check state.cursor.column == 2

  test "g* also finds the word inside others":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("target targeted\n")
      state = newTestEditorState()

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("g"))
    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check state.input.search.last == SearchSpec(pattern: "target", noSmartcase: true)
    check state.cursor.column == 7

  test "* shows the matches again after :noh":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo foo\n")
      state = newTestEditorState()
    state.input.search.hlsearchTempDisabled = true

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check not state.input.search.hlsearchTempDisabled

  test "* with only blanks after the cursor fails":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo   \n")
      state = newTestEditorState()
    state.cursor.column = 4

    discard
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check state.statusMessage == "E348: No string under cursor"
    check state.cursor.column == 4

  test "# searches backward for word under cursor":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world hello\n")
      state = newTestEditorState()
    state.cursor.column = 12 # on second "hello"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("#"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<hello\\>"
    check state.input.search.last.noSmartcase
    check state.cursor.column == 0 # found first "hello"

suite "log_viewer_handler: handleLogViewerModeKey - Unhandled keys":
  test "Unbound key returns unhandled":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("z"))

    check result.kind == lvrUnhandled

  test "Unbound special key returns unhandled":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("test\n")
      state = newTestEditorState()

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skPageUp)
    )

    check result.kind == lvrUnhandled

suite "log_viewer_handler: handleLogViewerModeKey - Edge cases":
  test "Empty buffer - j does not crash":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("j"))

    check result.kind == lvrHandled
    check state.cursor.line == 0

  test "Empty buffer - G moves to line 0":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("G"))

    check result.kind == lvrHandled
    check state.cursor.line == 0

  test "Empty line - $ on empty line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("\n")
      state = newTestEditorState()

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("$"))

    check result.kind == lvrHandled
    check state.cursor.column == 0

  test "Empty line - End on empty line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("\n")
      state = newTestEditorState()

    let result = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skEnd)
    )

    check result.kind == lvrHandled
    check state.cursor.column == 0

  test "g followed by special key cancels":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\nline3\n")
      state = newTestEditorState()
    state.cursor.line = 2

    # First 'g' - starts waiting
    let result1 =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("g"))
    check result1.kind == lvrHandled
    check logState.waitingForG == true

    # Special key - cancels waiting
    let result2 = handleLogViewerModeKey(
      logState, buffer, state, TestViewportHeight, specialKey(skUp)
    )
    check logState.waitingForG == false
    # Up arrow is handled
    check result2.kind == lvrHandled
    check state.cursor.line == 1

suite "log_viewer_handler: handleLogViewerModeKey - Word motion edge cases":
  test "w moves to next line when at end of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\nworld\n")
      state = newTestEditorState()
    state.cursor.column = 4 # on 'o' of "hello"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("w"))

    check result.kind == lvrHandled
    check state.cursor.line == 1
    check state.cursor.column == 0 # 'w' of "world"

  test "b moves to previous line when at start of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello\nworld\n")
      state = newTestEditorState()
    state.cursor.line = 1
    state.cursor.column = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("b"))

    check result.kind == lvrHandled
    check state.cursor.line == 0
    check state.cursor.column == 0 # back to 'h' of "hello"

  test "e moves to next line when at end of line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hi \nworld\n")
      state = newTestEditorState()
    state.cursor.column = 1 # on 'i' of "hi "

    # First e moves to end of "hi" (stays on 'i')
    # Actually, we're already at 'i', so e should skip whitespace and go to next word
    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("e"))

    check result.kind == lvrHandled
    # After moving forward from 'i', we hit space, skip it, reach end of line, move to next line
    check state.cursor.line == 1
    check state.cursor.column == 4 # 'd' of "world"

  test "w handles symbols (non-word, non-whitespace)":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo::bar\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on 'f'

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("w"))

    check result.kind == lvrHandled
    check state.cursor.column == 3 # on first ':'

  test "b handles symbols":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo::bar\n")
      state = newTestEditorState()
    state.cursor.column = 5 # on 'b' of "bar"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("b"))

    check result.kind == lvrHandled
    check state.cursor.column == 3 # on first ':'

  test "e handles symbols":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("foo::bar\n")
      state = newTestEditorState()
    state.cursor.column = 3 # on first ':'

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("e"))

    check result.kind == lvrHandled
    check state.cursor.column == 4 # on second ':'

suite "log_viewer_handler: handleLogViewerModeKey - Search edge cases":
  test "n and N wrap back to the only match under the cursor":
    for key in ["n", "N"]:
      let
        logState = newLogViewerState()
        buffer = newTestBuffer("foo\nbar\n")
        state = newTestEditorState()
      state.input.search.last.pattern = "foo"

      discard handleLogViewerModeKey(
        logState, buffer, state, TestViewportHeight, charKey(key)
      )

      check state.cursor == BufferPosition(line: 0, column: 0)
      check state.statusMessage == "Found: foo"

  test "n shows 'Pattern not found' when search fails":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.input.search.last.pattern = "notfound"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("n"))

    check result.kind == lvrHandled
    check "Pattern not found" in state.statusMessage

  test "N shows 'Pattern not found' when search fails":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("hello world\n")
      state = newTestEditorState()
    state.input.search.last.pattern = "notfound"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("N"))

    check result.kind == lvrHandled
    check "Pattern not found" in state.statusMessage

  test "* on a blank takes the word after it":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("  hello\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on space

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<hello\\>"
    check state.cursor.column == 2

  test "# on a blank takes the word after it":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("  hello\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on space

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("#"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<hello\\>"
    check state.cursor.column == 2

  test "* finds the only occurrence again":
    # The search wraps back to where it started, as Vim's does.
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("unique\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on 'u' of "unique"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("*"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<unique\\>"
    check state.cursor.column == 0
    check "Pattern not found" notin state.statusMessage

  test "# finds the only occurrence again":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("unique\n")
      state = newTestEditorState()
    state.cursor.column = 0 # on 'u' of "unique"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("#"))

    check result.kind == lvrHandled
    check state.input.search.last.pattern == "\\<unique\\>"
    check state.cursor.column == 0
    check "Pattern not found" notin state.statusMessage

suite "log_viewer_handler: handleLogViewerModeKey - Paragraph motion edge cases":
  test "{ at beginning of buffer stays at line 0":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\n")
      state = newTestEditorState()
    state.cursor.line = 0

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("{"))

    check result.kind == lvrHandled
    check state.cursor.line == 0

  test "} at end of buffer stays at last line":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("line1\nline2\n")
      state = newTestEditorState()
    state.cursor.line = buffer.len - 1

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("}"))

    check result.kind == lvrHandled
    check state.cursor.line == buffer.len - 1

  test "{ skips multiple blank lines":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("para1\n\n\npara2\n")
      state = newTestEditorState()
    state.cursor.line = 3 # "para2"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("{"))

    check result.kind == lvrHandled
    # Should stop at the first blank line encountered going backward
    check state.cursor.line <= 2

  test "} skips multiple blank lines":
    let
      logState = newLogViewerState()
      buffer = newTestBuffer("para1\n\n\npara2\n")
      state = newTestEditorState()
    state.cursor.line = 0 # "para1"

    let result =
      handleLogViewerModeKey(logState, buffer, state, TestViewportHeight, charKey("}"))

    check result.kind == lvrHandled
    # Should find the first blank line going forward
    check state.cursor.line >= 1
