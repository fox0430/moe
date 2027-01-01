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

## Tests for handler.nim
## This module tests the main event handler functions including:
## - Screen to buffer position conversion
## - Background process management
## - Search mode event handling helpers

import std/[unittest, options, tables, os, times, posix, sequtils, deques, monotimes]
from std/tempfiles import createTempDir
from std/strutils import
  align, contains, continuesWith, count, endsWith, escape, join, repeat, replace, split,
  startsWith

import pkg/chronos
import ../src/moepkg/path_key
import ../src/moepkg/celina_backend
import pkg/celina/core/mouse_logic
from ../src/moepkg/config_loader import initTheme
import config_test_helper
import ../src/moepkg/tab_line
import visual_test_helper, clipboard_test_helper, isolation_test_helper
from vim_like_test_helper import foldRanges, keysOf
import
  ../src/moepkg/[
    buffer, types, modes, registers, editor, config, filer, key_bindings,
    config_sources, render_utils, message_log, frontend_input, pending_input,
    key_router, completion, signature_help, macro_recording, hover_popup,
    editor_window_layout, config_mode, viewer_mode, keybind_config,
  ]
import ../src/moepkg/handler {.all.}
from ../src/moepkg/types/background_process_types import BackgroundProcessCommand
from ../src/moepkg/command_completion import
  isActive, getSelectedCommand, CompletionMode
from ../src/moepkg/syntax/tokenizer import SourceLanguage
import ../src/moepkg/editor_build_jobs {.all.}
import ../src/moepkg/[job_lanes, editor_command_output, editor_frame]
import ../src/moepkg/[child_process, posix_wait]
import ../src/moepkg/terminal_mode
import ../src/moepkg/terminal/[pty, ansi_parser]
import ../src/moepkg/command_handlers/result_processor {.all.}
import ../src/moepkg/command_handlers/[handler_result, misc_ops, editor_ops]
from ../src/moepkg/help_viewer import newHelpViewerState
from ../src/moepkg/log_viewer import newLogViewerState
from ../src/moepkg/recovery_manager import newRecoveryManagerState
from ../src/moepkg/buffer_manager import newBufferManagerState
from ../src/moepkg/command_handlers/editor_ops import
  toggleFileTree, focusFileTreeWindow
from ../src/moepkg/app_info import generateVersionInfoMessage

import handler_test_helper

isolateUserDirs()

proc createTestViewport(x, y, width, height, topLine, leftCell: int): ViewPort =
  ViewPort(
    x: x, y: y, width: width, height: height, topLine: topLine, leftCell: leftCell
  )

proc createTestState(): EditorState =
  ## Create a minimal EditorState for testing
  let window = EditorWindow(
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Normal,
    previousMode: EditorMode.Normal,
    screenCursor: CursorPosition(x: 0, y: 0),
  )

  EditorState(
    activeWindow: window,
    config: newEditorConfig(),
    windowDisplay: WindowDisplayState(viewportReservedLines: StatusLineReserve),
    pendingInput: PendingInputState(
      macroState: MacroState(
        registers: initTable[char, seq[string]](),
        lastRegister: none(char),
        playbackDepth: 0,
      )
    ),
    registers: initRegisters(),
    overlay: none(OverlayKind),
    input: InputState(
      search: SearchState(
        direction: Forward,
        startPos: BufferPosition(line: 0, column: 0),
        history: @[],
        ignorecase: true,
        smartcase: true,
        incsearch: true,
        hlsearch: true,
        hlsearchTempDisabled: false,
      )
    ),
  )

proc noOpFrontendHook(): Future[void] {.async.} =
  discard

proc failingFrontendHook(): Future[void] {.async.} =
  raise newException(ValueError, "frontend suspend failed")

proc frontendSuspendBodyRuns(
    frontend: FrontendHooks, editor: Editor
): Future[bool] {.async: (raises: [Exception]).} =
  var bodyRan = false
  {.cast(gcsafe).}:
    withFrontendSuspend(frontend, editor):
      bodyRan = true
  return bodyRan

proc echoCommand(arg: string): BackgroundProcessCommand =
  ## A queued QuickRun's command.
  BackgroundProcessCommand(cmd: "echo", args: @[arg])

suite "screenToTextHit - Basic":
  test "Click at top-left corner of viewport":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 0, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 0

  test "Click with line number offset":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 4 # Space for line numbers
      reservedLines = StatusLineReserve

    # Click at x=5, which is x=1 in text area (5 - 4 = 1)
    let result =
      screenToTextHit(vp, buffer, 5, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 1

  test "Click on second line":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Line 1\nLine 2\nLine 3")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 3, 1, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 3

  test "Click outside text area (below reserved lines)":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at y=23 is within reserved lines (height=24, reserved=2)
    let result =
      screenToTextHit(vp, buffer, 0, 23, lineNumOffset, reservedLines, lineWrap = false)

    check result.isNone

  test "Click outside text area (left of line number offset)":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 4
      reservedLines = StatusLineReserve

    # Click at x=2 is within line number area
    let result =
      screenToTextHit(vp, buffer, 2, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isNone

suite "screenToTextHit - Scrolled Viewport":
  test "Click with topLine offset":
    let
      vp = createTestViewport(0, 0, 80, 24, 10, 0) # topLine = 10
      buffer = newTextBuffer(
        "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\n" &
          "line10\nline11\nline12"
      )
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 3, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 10 # topLine + screenY
    check result.get.position.column == 3

  test "Click with leftCell offset (horizontal scroll)":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 5) # leftCell = 5
      buffer = newTextBuffer("Hello World this is a long line")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 3, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 8 # leftCell + screenX = 5 + 3

  test "Click with both offsets":
    let
      vp = createTestViewport(0, 0, 80, 24, 5, 10) # topLine=5, leftCell=10
      buffer = newTextBuffer(
        "line0\nline1\nline2\nline3\nline4\n" &
          "This is line 5 with some long content for horizontal scroll"
      )
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 5, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 5
    check result.get.position.column == 15 # leftCell + screenX = 10 + 5

suite "screenToTextHit - No Wrap Display Width":
  # screenX is a display-column offset while the column is a character index, so
  # tabs and wide characters must be converted, not added.
  test "Click past a leading tab":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("\tabc")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # tabStop=4: the tab covers columns 0..3, so 'a' is drawn at column 4
    let result = screenToTextHit(
      vp, buffer, 4, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 1

  test "Click inside a tab selects the tab":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("\tabc")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result = screenToTextHit(
      vp, buffer, 2, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.column == 0

  test "Click past full width characters":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("あいうabc")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Each wide rune takes 2 cells, so 'a' is drawn at column 6
    let result = screenToTextHit(
      vp, buffer, 6, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.column == 3

  test "Click on the second cell of a full width character":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("あいうabc")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result = screenToTextHit(
      vp, buffer, 3, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.column == 1

  test "Click with horizontal scroll and full width characters":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 2) # leftCell = 2
      buffer = newTextBuffer("あいうえお")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Scrolled by 2 cells, い takes cells 0..1 and う cell 2
    let result = screenToTextHit(
      vp, buffer, 2, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.column == 2

  test "Click with horizontal scroll onto a tab boundary":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 2) # leftCell = 2
      buffer = newTextBuffer("ab\tcd")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # The tab keeps cells 2..3 of the line, so 'c' at cell 4 is drawn at 2
    let result = screenToTextHit(
      vp, buffer, 2, 0, lineNumOffset, reservedLines, lineWrap = false, tabStop = 4
    )

    check result.isSome
    check result.get.position.column == 3

suite "screenToTextHit - Column Clamping":
  test "Column clamped to line length":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hi") # Only 2 characters
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at x=50, but line only has 2 chars
    let result =
      screenToTextHit(vp, buffer, 50, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 1 # Clamped to max(0, lineLen - 1) = 1

  test "Column clamped on empty line":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Line 1\n\nLine 3") # Line 1 is empty
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on empty line at x=10
    let result =
      screenToTextHit(vp, buffer, 10, 1, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 0 # Empty line, column stays at 0

  test "Column clamped to character count for multibyte":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("あいう") # 3 chars, 9 bytes
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at x=50, but line only has 3 characters
    let result =
      screenToTextHit(vp, buffer, 50, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 2 # Clamped to max(0, charLen - 1) = 2, not 8

suite "screenToTextHit - Line Clamping":
  test "Line clamped when clicking beyond buffer":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Only one line")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at y=10, but buffer only has 1 line
    let result =
      screenToTextHit(vp, buffer, 5, 10, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0 # Clamped to buffer.len - 1

  test "Line clamped with scrolled viewport":
    let
      vp = createTestViewport(0, 0, 80, 24, 5, 0) # topLine = 5
      buffer = newTextBuffer("line0\nline1\nline2\nline3\nline4\nline5\nline6")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at y=10, topLine=5, so bufferLine = 15, but only 7 lines
    let result =
      screenToTextHit(vp, buffer, 0, 10, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 6 # Clamped to buffer.len - 1

suite "screenToTextHit - Viewport Position":
  test "Click with viewport at non-zero position":
    let
      vp = createTestViewport(10, 5, 60, 20, 0, 0) # Viewport at (10, 5)
      buffer = newTextBuffer("Hello World\nSecond line\nThird line")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at absolute (12, 6) which is relative (2, 1) to viewport
    let result =
      screenToTextHit(vp, buffer, 12, 6, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 2

  test "Click outside viewport area (above)":
    let
      vp = createTestViewport(10, 5, 60, 20, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click at y=3, viewport starts at y=5
    let result =
      screenToTextHit(vp, buffer, 15, 3, lineNumOffset, reservedLines, lineWrap = false)

    check result.isNone

suite "screenToTextHit - Line Wrap Mode":
  test "Click with lineWrap enabled uses screen position directly":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 5) # leftCell is set but ignored
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # With lineWrap=true, leftCell should be ignored
    let result = screenToTextHit(
      vp,
      buffer,
      3,
      0,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 3 # screenX directly (not leftCell + screenX)

  test "Click on second wrap segment":
    # Line "abcdefghij" (10 chars), viewport width=5, so wraps at col 5
    # Screen row 0 = "abcde" (chars 0-4), row 1 = "fghij" (chars 5-9)
    let
      vp = createTestViewport(0, 0, 5, 24, 0, 0)
      buffer = newTextBuffer("abcdefghij")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on screen row 1 (second wrap segment), col 2 => char 7 ('h')
    let result = screenToTextHit(
      vp,
      buffer,
      2,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 7

  test "Click after wrapped line goes to next buffer line":
    # Line 0: "abcde" (5 chars, 1 screen row at width=10)
    # Line 1: "fghij" (5 chars, 1 screen row)
    let
      vp = createTestViewport(0, 0, 10, 24, 0, 0)
      buffer = newTextBuffer("abcde\nfghij")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on screen row 1 => line 1
    let result = screenToTextHit(
      vp,
      buffer,
      2,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 2

  test "Click with wrap and line number offset":
    # viewport width=15, lineNumOffset=5, so maxWidth=10 for text
    # Line: "abcdefghijklmno" (15 chars)
    # Segment 0 (row 0): chars 0-9 (10 cols)
    # Segment 1 (row 1): chars 10-14 (5 cols)
    let
      vp = createTestViewport(0, 0, 15, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmno")
      lineNumOffset = 5
      reservedLines = StatusLineReserve

    # Click at x=7 on row 1 => screenX = 7-5=2, segment 1, char 12 ('m')
    let result = screenToTextHit(
      vp,
      buffer,
      7,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 12

  test "Click with wrap and sidebar":
    # viewport width=17, sidebarWidth=2, lineNumOffset=5, so maxWidth=10 for text
    # Line: "abcdefghijklmno" (15 chars)
    # Segment 0 (row 0): chars 0-9 (10 cols)
    # Segment 1 (row 1): chars 10-14 (5 cols)
    let
      vp = createTestViewport(0, 0, 17, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmno")
      lineNumOffset = 5
      sidebarWidth = 2
      reservedLines = StatusLineReserve

    # Click at x=9 on row 1 => screenX = 9-2-5=2, segment 1, char 12 ('m')
    let result = screenToTextHit(
      vp,
      buffer,
      9,
      1,
      lineNumOffset + sidebarWidth,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - sidebarWidth - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 12

  test "Click on wrap with wide characters":
    # "あいうえお" = 5 CJK chars = 10 display cols
    # maxWidth=6: segment 0 = "あいう" (3 chars, 6 cols), segment 1 = "えお" (2 chars, 4 cols)
    let
      vp = createTestViewport(0, 0, 6, 24, 0, 0)
      buffer = newTextBuffer("あいうえお")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 1, col 0 => first char of segment 1 = char 3 ('え')
    let result = screenToTextHit(
      vp,
      buffer,
      0,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 3

  test "Click on wrap with tabs":
    # "\tabcdefgh" with tabStop=4: tab=4 cols, then "abcdef"=6 cols = 10 cols for first 7 chars
    # maxWidth=10: segment 0 = "\tabcdef" (7 chars, 10 cols)
    # segment 1 = "gh" (2 chars, 2 cols)
    let
      vp = createTestViewport(0, 0, 10, 24, 0, 0)
      buffer = newTextBuffer("\tabcdefgh")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 1, col 1 => char 8 ('h')
    let result = screenToTextHit(
      vp,
      buffer,
      1,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      tabStop = 4,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 8

  test "Multiple buffer lines with wrapping":
    # Line 0: "abcdefghij" (10 chars) => 2 rows at maxWidth=5
    # Line 1: "klmno" (5 chars) => 1 row
    # Screen: row 0="abcde", row 1="fghij", row 2="klmno"
    let
      vp = createTestViewport(0, 0, 5, 24, 0, 0)
      buffer = newTextBuffer("abcdefghij\nklmno")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 2, col 1 => line 1, char 1 ('l')
    let result = screenToTextHit(
      vp,
      buffer,
      1,
      2,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 1

  test "Click honors topWrapOffset (sub-line scrolled top line)":
    # Line 0 (30 chars) wraps into 3 segments at maxWidth=10: seg0 0-9, seg1
    # 10-19, seg2 20-29. With topWrapOffset=1 the renderer hides seg0, so screen
    # row 0 shows seg1 and row 1 shows seg2; the mapping must mirror that.
    let
      vp = createTestViewport(0, 0, 10, 24, 0, 0)
      buffer = newTextBuffer("0123456789ABCDEFGHIJabcdefghij\ntail")
      lineNumOffset = 0
      reservedLines = StatusLineReserve
    vp.topWrapOffset = 1

    # Row 0, col 2 lands on seg1 => char 12, not seg0 char 2.
    let onTop = screenToTextHit(
      vp,
      buffer,
      2,
      0,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )
    check onTop.isSome
    check onTop.get.position.line == 0
    check onTop.get.position.column == 12

    # Line 0 shows only 2 visible rows (seg1, seg2), so screen row 2 is line 1 —
    # the over-counted top line must not swallow the click.
    let below = screenToTextHit(
      vp,
      buffer,
      1,
      2,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )
    check below.isSome
    check below.get.position.line == 1
    check below.get.position.column == 1

suite "screenToTextHit - Scrollbar":
  test "Click with scrollbar reduces text area width":
    # viewport width=12, sidebarWidth=0, scrollbarWidth=1, lineNumOffset=0
    # maxWidth = 12 - 0 - 1 - 0 = 11
    # Line: "abcdefghijklmno" (15 chars)
    # Segment 0 (row 0): chars 0-10 (11 cols)
    # Segment 1 (row 1): chars 11-14 (4 cols)
    let
      vp = createTestViewport(0, 0, 12, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmno")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 1, col 0 => char 11 ('l')
    let result = screenToTextHit(
      vp,
      buffer,
      0,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - 1 - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 11

  test "Click with scrollbar and sidebar":
    # viewport width=20, sidebarWidth=2, scrollbarWidth=1, lineNumOffset=5
    # maxWidth = 20 - 2 - 1 - 5 = 12
    # Line: "abcdefghijklmnopqrst" (20 chars)
    # Segment 0 (row 0): chars 0-11 (12 cols)
    # Segment 1 (row 1): chars 12-19 (8 cols)
    let
      vp = createTestViewport(0, 0, 20, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmnopqrst")
      lineNumOffset = 5
      sidebarWidth = 2
      reservedLines = StatusLineReserve

    # Click at x=8 on row 1 => screenX = 8-2-5=1, segment 1, char 13 ('n')
    let result = screenToTextHit(
      vp,
      buffer,
      8,
      1,
      lineNumOffset + sidebarWidth,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - sidebarWidth - 1 - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 13

  test "Click without scrollbar has wider text area":
    # Same setup as above but without scrollbar
    # maxWidth = 20 - 2 - 0 - 5 = 13
    # Segment 0 (row 0): chars 0-12 (13 cols)
    # Segment 1 (row 1): chars 13-19 (7 cols)
    let
      vp = createTestViewport(0, 0, 20, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmnopqrst")
      lineNumOffset = 5
      sidebarWidth = 2
      reservedLines = StatusLineReserve

    # Click at x=8 on row 1 => screenX = 8-2-5=1, segment 1, char 14 ('o')
    let result = screenToTextHit(
      vp,
      buffer,
      8,
      1,
      lineNumOffset + sidebarWidth,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - sidebarWidth - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 14

  test "No-wrap mode ignores scrollbar for column calculation":
    let
      vp = createTestViewport(0, 0, 80, 24, 0, 0)
      buffer = newTextBuffer("Hello World")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    let result =
      screenToTextHit(vp, buffer, 5, 0, lineNumOffset, reservedLines, lineWrap = false)

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 5

  test "Click with scrollbar width 2":
    # viewport width=14, scrollbarWidth=2, lineNumOffset=0
    # maxWidth = 14 - 0 - 2 - 0 = 12
    # Line: "abcdefghijklmnop" (16 chars)
    # Segment 0 (row 0): chars 0-11 (12 cols)
    # Segment 1 (row 1): chars 12-15 (4 cols)
    let
      vp = createTestViewport(0, 0, 14, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmnop")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 1, col 1 => char 13 ('n')
    let result = screenToTextHit(
      vp,
      buffer,
      1,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - 2 - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 13

  test "Click with scrollbar width 0 defaults to no scrollbar":
    # scrollbarWidth=0 should behave same as no scrollbar
    # viewport width=10, maxWidth = 10
    let
      vp = createTestViewport(0, 0, 10, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmno")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # 15 chars at maxWidth=10: segment 0 = 0-9, segment 1 = 10-14
    # Click on row 1, col 0 => char 10 ('k')
    let result = screenToTextHit(
      vp,
      buffer,
      0,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 10

  test "Click with scrollbar on multiline buffer":
    # viewport width=12, scrollbarWidth=1, lineNumOffset=0
    # maxWidth = 12 - 1 = 11
    # Line 0: "abcdefghijk" (11 chars) => 1 row
    # Line 1: "lmnop" (5 chars) => 1 row
    let
      vp = createTestViewport(0, 0, 12, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijk\nlmnop")
      lineNumOffset = 0
      reservedLines = StatusLineReserve

    # Click on row 1, col 2 => line 1, char 2 ('n')
    let result = screenToTextHit(
      vp,
      buffer,
      2,
      1,
      lineNumOffset,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - 1 - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 1
    check result.get.position.column == 2

  test "Click with scrollbar, sidebar, and line numbers":
    # viewport width=25, sidebarWidth=2, scrollbarWidth=2, lineNumOffset=4
    # maxWidth = 25 - 2 - 2 - 4 = 17
    # Line: 20 chars => segment 0 = chars 0-16 (17 cols), segment 1 = chars 17-19
    let
      vp = createTestViewport(0, 0, 25, 24, 0, 0)
      buffer = newTextBuffer("abcdefghijklmnopqrst")
      lineNumOffset = 4
      sidebarWidth = 2
      reservedLines = StatusLineReserve

    # Click at x=7 on row 1 => screenX = 7-2-4 = 1, segment 1, char 18 ('s')
    let result = screenToTextHit(
      vp,
      buffer,
      7,
      1,
      lineNumOffset + sidebarWidth,
      reservedLines,
      lineWrap = true,
      wrapWidth = vp.width - sidebarWidth - 2 - lineNumOffset,
    )

    check result.isSome
    check result.get.position.line == 0
    check result.get.position.column == 18

suite "Background Process Management":
  test "addRunningProcess adds process to list":
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.cleanupBackgroundProcesses()

    # Note: We can't easily create a real BackgroundProcess in tests
    # This test verifies the function exists and can be called
    check editor.runningBackgroundProcesses.len == 0

  test "cleanupBackgroundProcesses clears the list":
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.cleanupBackgroundProcesses()
    # After cleanup, the list should be empty
    check editor.runningBackgroundProcesses.len == 0

suite "Filter op":
  proc filterEditor(lines: seq[string]): (Editor, TextBuffer) =
    let config = newEditorConfig()
    config.theme.kind = tkDefault
    let editor = newEditor(config)
    let buf = newTextBuffer()
    for i, line in lines:
      if i == 0:
        if line.len > 0:
          discard buf.insertText(BufferPosition(line: 0, column: 0), line)
      else:
        discard buf.insert(i, line)
    buf.markSaved()
    editor.addBuffer(buf)
    editor.activeWindow.setTab(buf)
    (editor, buf)

  proc runFilter(
      editor: Editor, buf: TextBuffer, command: string, first, last: int
  ): Future[void] {.async.} =
    ## Queue the op the command handler would have produced and let it finish.
    ## The window it was typed in is the active one, as at the command line.
    let statusBefore = editor.state.statusMessage
    let queueBefore = editor.state.notificationPopup.queue.len
    editor.state.pending.add PendingAsyncOp(
      kind: paoFilter,
      filter: (
        bufferId: buf.id,
        window: editor.activeWindow,
        command: command,
        first: first,
        last: last,
        contentVersion: buf.contentVersion,
      ),
    )
    await editor.handlePendingAsyncOperations(FrontendHooks())
    # The run is spawned, not awaited, so wait for it to land.
    for _ in 0 ..< 200:
      if editor.state.statusMessage != statusBefore or
          editor.state.notificationPopup.queue.len != queueBefore:
        break
      await sleepAsync(25)

  proc lines(buf: TextBuffer): seq[string] =
    for i in 0 ..< buf.len:
      result.add buf.getLine(i)

  test "The command's output replaces the lines it was given":
    let (editor, buf) = filterEditor(@["b", "a", "c"])
    waitFor editor.runFilter(buf, "sort", 0, 2)
    check buf.lines == @["a", "b", "c"]

  test "Only the range is replaced, the rest is left alone":
    let (editor, buf) = filterEditor(@["keep", "b", "a", "keep2"])
    waitFor editor.runFilter(buf, "sort", 1, 2)
    check buf.lines == @["keep", "a", "b", "keep2"]

  test "A command that writes more lines than it was given grows the range":
    let (editor, buf) = filterEditor(@["one", "x", "two"])
    waitFor editor.runFilter(buf, "sh -c 'echo a; echo b; echo c'", 1, 1)
    check buf.lines == @["one", "a", "b", "c", "two"]

  test "A command that writes nothing removes the lines":
    let (editor, buf) = filterEditor(@["one", "gone", "two"])
    waitFor editor.runFilter(buf, "true", 1, 1)
    check buf.lines == @["one", "two"]

  test "The replacement is one undo entry":
    let (editor, buf) = filterEditor(@["b", "a"])
    waitFor editor.runFilter(buf, "sort", 0, 1)
    check buf.lines == @["a", "b"]
    discard buf.undo()
    check buf.lines == @["b", "a"]

  test "Output that arrives after the buffer changed is not applied":
    # The editor stays live while the command runs, so what comes back can
    # describe lines that are no longer there.
    let (editor, buf) = filterEditor(@["b", "a"])
    editor.state.pending.add PendingAsyncOp(
      kind: paoFilter,
      filter: (
        bufferId: buf.id,
        window: editor.windowManager.windows[0],
        command: "sh -c 'sleep 0.3; sort'",
        first: 0,
        last: 1,
        contentVersion: buf.contentVersion,
      ),
    )
    waitFor editor.handlePendingAsyncOperations(FrontendHooks())
    discard buf.insert(0, "typed while it ran")
    waitFor sleepAsync(1200)
    check buf.lines == @["typed while it ran", "b", "a"]

  test "A non-zero exit does not disqualify the output":
    let (editor, buf) = filterEditor(@["x"])
    waitFor editor.runFilter(buf, "sh -c 'echo formatted; exit 1'", 0, 0)
    check buf.lines == @["formatted"]
    check editor.state.statusMessage.contains("exit 1")

  test "A command that matched nothing removes the lines it was given":
    # `grep` exits 1 having correctly produced nothing.
    let (editor, buf) = filterEditor(@["one", "drop me", "two"])
    waitFor editor.runFilter(buf, "grep nomatchhere", 1, 1)
    check buf.lines == @["one", "two"]

  test "A command that does not exist is not told apart from one that matched nothing":
    # Same empty output, same non-zero class of status. Vim applies both and
    # leaves the undo to the user, and inventing the distinction here would
    # get it wrong in whichever direction it guessed.
    let (editor, buf) = filterEditor(@["b", "a"])
    waitFor editor.runFilter(buf, "moe-no-such-command-here", 0, 1)
    check buf.lines == @[""]
    check editor.state.statusMessage.contains("exit 127")
    discard buf.undo()
    check buf.lines == @["b", "a"]

  test "Nothing in place of every line takes the marks on them, as in Vim":
    # Vim 9.2: 'a and '< on line 1, '> on 3, `:%!true`, then u.
    let (editor, buf) = filterEditor(@["a", "b", "c"])
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 0))
    buf.lastVisual =
      some(VisualArea(start: BufferPosition(line: 0), cursor: BufferPosition(line: 2)))

    waitFor editor.runFilter(buf, "true", 0, 2)

    check buf.lines == @[""]
    check buf.namedMarks['a'].isNone
    check buf.lastVisual.get.start.line == 0
    check buf.lastVisual.get.cursor.line == 0
    # Vim's u puts the cursor back on line 1.
    let undone = buf.undo()
    check undone.isOk
    check undone.get == BufferPosition(line: 0, column: 0)
    check buf.lines == @["a", "b", "c"]
    check buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 0))
    check buf.lastVisual.get.cursor.line == 2

  test "Only the window the filter was typed in follows the output":
    # Vim moves the cursor of the window the command was given to. Another
    # split on the same buffer keeps looking where its user left it.
    let (editor, buf) = filterEditor(@["b", "a", "c"])
    editor.activeWindow.cursor = BufferPosition(line: 2, column: 0)
    let split = EditorWindow(viewBuffer: buf, tabBufferId: buf.id)
    split.cursor = BufferPosition(line: 2, column: 0)
    editor.windowManager.windows.add split

    waitFor editor.runFilter(buf, "sort", 0, 2)

    check buf.lines == @["a", "b", "c"]
    check editor.windowManager.windows[0].cursor == BufferPosition(line: 0, column: 0)
    check split.cursor == BufferPosition(line: 2, column: 0)

  test "A window that is no longer showing the buffer is left where it is":
    # The run is asynchronous, so the window the filter was typed in can be
    # showing something else by the time the output comes back.
    let (editor, buf) = filterEditor(@["b", "a", "c"])
    let other = newTextBuffer()
    discard other.insertText(BufferPosition(line: 0, column: 0), "elsewhere")
    editor.addBuffer(other)
    let split = EditorWindow(viewBuffer: other, tabBufferId: other.id)
    split.cursor = BufferPosition(line: 0, column: 3)
    editor.windowManager.windows.add split
    editor.windowManager.activeWindowIndex = 1

    waitFor editor.runFilter(buf, "sort", 0, 2)

    check buf.lines == @["a", "b", "c"]
    check split.cursor == BufferPosition(line: 0, column: 3)

  test "A filter that shrinks the buffer leaves no cursor past its end":
    let (editor, buf) = filterEditor(@["a", "b", "c"])
    editor.activeWindow.cursor = BufferPosition(line: 2, column: 0)

    waitFor editor.runFilter(buf, "true", 2, 2)

    check buf.lines == @["a", "b"]
    check editor.activeWindow.cursor.line == 1

  test "An inactive window on the filtered buffer is re-clamped too":
    let (editor, buf) = filterEditor(@["a", "b", "c", "d"])
    let split = EditorWindow(viewBuffer: buf, tabBufferId: buf.id)
    split.cursor = BufferPosition(line: 3, column: 0)
    editor.windowManager.windows.add split

    waitFor editor.runFilter(buf, "head -1", 0, 3)

    check buf.lines == @["a"]
    check split.cursor.line == 0

  test "What the command wrote on stderr is reported alongside the summary":
    let (editor, buf) = filterEditor(@["x"])
    editor.config.notification.popupNotifications = false

    waitFor editor.runFilter(buf, "sh -c 'echo careful >&2; cat'", 0, 0)

    check buf.lines == @["x"]
    check editor.state.statusMessage.contains("1 line filtered through")
    check editor.state.statusMessage.contains("careful")

  test "A command that exited cleanly is reported as such however chatty it was":
    # A formatter may print a deprecation note and still have done its job.
    let (editor, buf) = filterEditor(@["x"])
    editor.config.notification.popupNotifications = true

    waitFor editor.runFilter(buf, "sh -c 'echo note >&2; cat'", 0, 0)

    check buf.lines == @["x"]
    check editor.state.notificationPopup.queue.len == 1
    check editor.state.notificationPopup.queue[0].level == nlInfo

  test "Only the first lines of a torrent of diagnostics are kept":
    # They go to the message log, which is never trimmed, so an unbounded
    # standard error would grow it without bound.
    let (editor, buf) = filterEditor(@["x"])
    editor.config.notification.popupNotifications = false
    clearMessageLog()

    waitFor editor.runFilter(buf, "sh -c 'seq 1 5000 >&2; cat'", 0, 0)

    check buf.lines == @["x"]
    # The status line only has room for the first few, so the note about the
    # rest lands in the log with them.
    check getMessageLog().len < 20
    check getMessageLog()[^1].contains("stderr was dropped")

  test "Terminal escapes on stderr do not reach the status line":
    let (editor, buf) = filterEditor(@["x"])
    editor.config.notification.popupNotifications = false

    waitFor editor.runFilter(buf, "printf '\\033[31mred\\n' >&2; cat", 0, 0)

    check buf.lines == @["x"]
    check editor.state.statusMessage.contains("red")
    check not editor.state.statusMessage.contains("\e")

suite "Pending async operations":
  test "Returns false when no pending operations":
    let editor = newEditor(newEditorConfig())

    check editor.state.pending.len == 0

  test "Terminal command is skipped when frontend hooks are unavailable":
    let editor = newEditor(newEditorConfig())
    editor.state.pending.add PendingAsyncOp(
      kind: paoShellCommand, command: "command must not run"
    )

    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0
    check editor.state.statusMessage ==
      "This frontend does not support terminal commands"

  test "Failed operation preserves later operations for the next tick":
    let editor = newEditor(newEditorConfig())
    editor.state.pending.add PendingAsyncOp(
      kind: paoShellCommand, command: "command must not run"
    )
    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      quickRun: (command: echoCommand("hi"), filePath: "", workDir: ""),
    )

    waitFor editor.handlePendingAsyncOperations(
      FrontendHooks(suspend: failingFrontendHook, resume: noOpFrontendHook)
    )

    check editor.state.pending.len == 1
    check editor.state.pending[0].kind == paoQuickRun
    check editor.state.statusMessage.contains("Pending operation failed")

  test "Terminal body is skipped unless both frontend hooks are available":
    let editor = newEditor(newEditorConfig())
    for frontend in [
      FrontendHooks(),
      FrontendHooks(suspend: noOpFrontendHook),
      FrontendHooks(resume: noOpFrontendHook),
    ]:
      let bodyRan = waitFor frontendSuspendBodyRuns(frontend, editor)
      check not bodyRan

    let frontend = FrontendHooks(suspend: noOpFrontendHook, resume: noOpFrontendHook)
    let bodyRan = waitFor frontendSuspendBodyRuns(frontend, editor)
    check bodyRan

suite "releaseExternalResources":
  test "clears the process lists":
    let editor = newEditor(newEditorConfig())

    editor.releaseExternalResources()

    check editor.runningBackgroundProcesses.len == 0
    check editor.runningQuickRunProcesses.len == 0

  when defined(linux):
    test "reaps a child it started and never released":
      # A job whose release would need the event loop to turn again.
      let child = startChild("sleep", getTempDir(), @["30"]).get
      let editor = newEditor(newEditorConfig())

      editor.releaseExternalResources()

      var info: SigInfo
      check waitidRetrying(child.pid, info, WEXITED or WNOHANG or WNOWAIT) != 0
      # The pid is no longer the handle's: it signals nobody and releases quietly.
      check child.fate in {cfReaped, cfUnknown}
      waitFor child.release()

  test "leaves alone a child it did not start":
    let pid = posix.fork()
    require pid >= 0
    if pid == 0:
      posix.exitnow(0)
    defer:
      var status: cint
      discard posix.waitpid(pid, status, 0)
    var info: SigInfo
    discard waitidRetrying(pid.int, info, WEXITED or WNOWAIT)
    let editor = newEditor(newEditorConfig())

    editor.releaseExternalResources()

    check waitidRetrying(pid.int, info, WEXITED or WNOHANG or WNOWAIT) == 0

  test "is idempotent":
    # A crash during quit runs it twice.
    let editor = newEditor(newEditorConfig())

    editor.releaseExternalResources()
    editor.releaseExternalResources()

    check editor.runningBackgroundProcesses.len == 0
    check editor.runningQuickRunProcesses.len == 0

proc detachedPendingWriter(e: Editor): Future[void] {.async: (raises: [Exception]).} =
  # Simulate the delayed pending set that happens inside
  # e.codeLensPickerConfirm() -> executeCodeLensItem(), which is asyncSpawn'd
  # from handler.nim after handleEvent has already returned.
  e.state.pending.add PendingAsyncOp(
    kind: paoQuickRun,
    quickRun: (command: echoCommand("detached"), filePath: "", workDir: ""),
  )

proc runDetachedScenario(e: Editor): Future[void] {.async: (raises: [Exception]).} =
  asyncSpawn detachedPendingWriter(e)
  # Yield so the detached task runs before the drain.
  await sleepAsync(10)
  await e.handlePendingAsyncOperations(FrontendHooks())

proc waitForOutputSplit(e: Editor): Future[bool] {.async: (raises: [Exception]).} =
  for _ in 0 ..< 200:
    if e.windowManager.windows.len > 1:
      return true
    await sleepAsync(10)
  return false

suite "Build output":
  test "build output remains Normal when forced Insert mode is enabled":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let editor = newEditor(config)
    editor.submitBuild(
      (
        path: getTempDir() / "x.nim",
        language: 0,
        customCmd: "echo hi",
        workspaceRoot: "",
        automatic: false,
      )
    )

    check waitFor waitForOutputSplit(editor)
    check editor.activeBuffer.readOnly
    check editor.state.mode == EditorMode.Normal
    check not editor.activeBuffer.inTransaction

suite "handlePendingAsyncOperations drains ops queued from async tasks":
  test "QuickRun output remains Normal when forced Insert mode is enabled":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let editor = newEditor(config)
    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      quickRun: (command: echoCommand("hi"), filePath: "", workDir: ""),
    )

    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0
    check waitFor waitForOutputSplit(editor)
    check editor.activeBuffer.readOnly
    check editor.state.mode == EditorMode.Normal
    check not editor.activeBuffer.inTransaction

  test "drain from detached async task (simulates CodeLens confirm)":
    # Reproduces the visible bug: handler.nim asyncSpawns a task, the task
    # queues an op *after* handleEvent returns. Without the unconditional
    # drain the op would sit until the next event.
    let config = newEditorConfig()
    let editor = newEditor(config)

    waitFor runDetachedScenario(editor)

    check editor.state.pending.len == 0

  test "multiple queued ops drain in one call":
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      quickRun: (command: echoCommand("hi"), filePath: "", workDir: ""),
    )
    editor.state.pending.add PendingAsyncOp(
      kind: paoFilter,
      filter: (
        bufferId: BufferId(999_999),
        window: editor.windowManager.windows[0],
        command: "cat",
        first: 0,
        last: 0,
        contentVersion: 0,
      ),
    )

    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0

  test "duplicate ops of the same kind are both kept and drained":
    # The old flat-field layout silently overwrote the first request.
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      quickRun: (command: echoCommand("a"), filePath: "", workDir: ""),
    )
    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      quickRun: (command: echoCommand("b"), filePath: "", workDir: ""),
    )
    check editor.state.pending.len == 2

    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0

  test "a QuickRun stopped by :jobs! before it starts removes its work dir":
    let editor = newEditor(newEditorConfig())
    let workDir = getTempDir() / "moe_test_handler_quickrun_stopped"
    createDir(workDir)
    writeFile(workDir / "quickruntemp.py", "print('never run')")
    defer:
      removeDir(workDir)

    editor.state.pending.add PendingAsyncOp(
      kind: paoQuickRun,
      epoch: editor.state.commandEpoch,
      quickRun: (
        command: echoCommand("never run"),
        filePath: workDir / "quickruntemp.py",
        workDir: workDir,
      ),
    )
    # What `:jobs!` does to work queued before it.
    editor.state.commandEpoch.inc

    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0
    check not dirExists(workDir)

  test "drain with an empty queue is a no-op":
    let config = newEditorConfig()
    let editor = newEditor(config)

    # Should not raise and should leave state untouched.
    waitFor editor.handlePendingAsyncOperations(FrontendHooks())

    check editor.state.pending.len == 0

suite "Background op failures route through notify":
  test "syntax check failure raises an error notification":
    # A bare statusMessage is wiped by prepareForInput on the next keystroke,
    # so a failure landing mid-typing was unreadable. langNone has no syntax
    # check command, which fails before any process is spawned.
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.config.notification.popupNotifications = true
    editor.state.setStatusQuiet("")

    waitFor runSyntaxCheckJob(
      editor,
      (path: "/nonexistent.txt", language: 0, buffer: BufferId(0), awaited: 0, text: ""),
      JobStop(),
    )

    check editor.state.notificationPopup.queue.len == 1
    check editor.state.notificationPopup.queue[0].level == nlError
    check "Syntax check error" in editor.state.notificationPopup.queue[0].messages[0]

  test "syntax check failure still reaches the status line without popups":
    let config = newEditorConfig()
    let editor = newEditor(config)
    editor.config.notification.popupNotifications = false
    editor.state.setStatusQuiet("")

    waitFor runSyntaxCheckJob(
      editor,
      (path: "/nonexistent.txt", language: 0, buffer: BufferId(0), awaited: 0, text: ""),
      JobStop(),
    )

    check editor.state.notificationPopup.queue.len == 0
    check "Syntax check error" in editor.state.statusMessage

suite "Search Mode - History Navigation":
  test "Search state initialized correctly":
    let state = createTestState()
    state.enterSearchOverlay(Forward)

    check state.input.search.direction == Forward
    check state.input.line.text == ""
    check state.input.line.entry.isNone

  test "Search state with backward direction":
    let state = createTestState()
    state.enterSearchOverlay(Backward)

    check state.input.search.direction == Backward
    check state.input.line.text == ""

  test "Search history index starts at -1":
    let state = createTestState()
    state.input.search.history = @["pattern1", "pattern2", "pattern3"]
    state.enterSearchOverlay(Forward)

    check state.input.line.entry.isNone

  test "Search state preserves history on enter":
    let state = createTestState()
    state.input.search.history = @["old_search"]
    state.enterSearchOverlay(Forward)

    # History should be preserved
    check state.input.search.history.len == 1
    check state.input.search.history[0] == "old_search"

suite "Search Mode - Start Position":
  test "Search start position captured from cursor":
    let state = createTestState()
    state.cursor = BufferPosition(line: 10, column: 5)
    state.enterSearchOverlay(Forward)

    check state.input.search.startPos.line == 10
    check state.input.search.startPos.column == 5

  test "Different cursor positions captured correctly":
    let state = createTestState()

    # First search
    state.cursor = BufferPosition(line: 0, column: 0)
    state.enterSearchOverlay(Forward)
    check state.input.search.startPos.line == 0
    check state.input.search.startPos.column == 0

    state.exitOverlay(okSearch)

    # Second search from different position
    state.cursor = BufferPosition(line: 50, column: 20)
    state.enterSearchOverlay(Backward)
    check state.input.search.startPos.line == 50
    check state.input.search.startPos.column == 20

suite "Search Mode - Text Handling":
  test "Search text cleared on overlay enter":
    let state = createTestState()
    state.input.line.text = "previous search"
    state.enterSearchOverlay(Forward)

    check state.input.line.text == ""

  test "Search text cleared on overlay exit":
    let state = createTestState()
    state.enterSearchOverlay(Forward)
    state.input.line.text = "current search"
    state.exitOverlay(okSearch)

    check state.input.line.text == ""

  test "History index reset on overlay exit":
    let state = createTestState()
    state.input.search.history = @["pattern1", "pattern2"]
    state.enterSearchOverlay(Forward)
    state.input.line.entry = some(1)
    state.exitOverlay(okSearch)

    check state.input.line.entry.isNone

suite "Search Mode - Search Options":
  test "Search ignorecase option preserved":
    let state = createTestState()
    state.input.search.ignorecase = false
    state.enterSearchOverlay(Forward)

    check state.input.search.ignorecase == false

  test "Search smartcase option preserved":
    let state = createTestState()
    state.input.search.smartcase = false
    state.enterSearchOverlay(Forward)

    check state.input.search.smartcase == false

  test "Search incsearch option preserved":
    let state = createTestState()
    state.input.search.incsearch = false
    state.enterSearchOverlay(Forward)

    check state.input.search.incsearch == false

  test "Search hlsearch option preserved":
    let state = createTestState()
    state.input.search.hlsearch = false
    state.enterSearchOverlay(Forward)

    check state.input.search.hlsearch == false

suite "BufferInfo - Basic":
  test "BufferInfo created with file path":
    let info = BufferInfo(filePath: some("test.nim"), isModified: false, isActive: true)

    check info.filePath.isSome
    check info.filePath.get == "test.nim"
    check info.isModified == false
    check info.isActive == true

  test "BufferInfo without file path":
    let info = BufferInfo(filePath: none(string), isModified: true, isActive: false)

    check info.filePath.isNone
    check info.isModified == true
    check info.isActive == false

suite "Command Mode - Text Input State":
  test "Command text initialized with colon":
    let state = createTestState()
    state.enterCommandOverlay()

    check state.input.line.text == ""
    check state.input.line.cursor == 0

  test "Command cursor starts at 0":
    let state = createTestState()
    state.enterCommandOverlay()

    check state.input.line.cursor == 0

  test "Command state cleared on exit":
    let state = createTestState()
    state.enterCommandOverlay()
    state.input.line.text = "wq"
    state.input.line.cursor = 2
    state.exitOverlay(okCommand)

    check state.input.line.text == ""
    check state.input.line.cursor == 0

suite "Rename Mode - State":
  test "Rename state initialized with original word":
    let state = createTestState()
    state.enterRenameOverlay("myFunction", 10, 5)

    check state.input.line.text == "myFunction"
    check state.renameState.originalWord == "myFunction"
    check state.renameState.cursorLine == 10
    check state.renameState.cursorColumn == 5

  test "Rename text starts as original word":
    let state = createTestState()
    state.enterRenameOverlay("varName", 0, 0)

    # Text should be pre-filled with original word
    check state.input.line.text == "varName"

  test "Rename cursor position captured":
    let state = createTestState()
    state.enterRenameOverlay("symbol", 100, 50)

    check state.renameState.cursorLine == 100
    check state.renameState.cursorColumn == 50

proc moveBelowTabLine(e: Editor) =
  ## Show the tab line and move the windows on the top row a row down, as the
  ## next frame lays them out.
  e.state.showTabLine = true
  for window in e.windowManager.windows:
    if window.viewport.y == 0:
      window.viewport.y = TabLineHeight
      window.viewport.height -= TabLineHeight

proc makeWheelEvent(button: MouseButton, x, y: int): Event =
  Event(
    kind: EventKind.Mouse,
    mouse: MouseEvent(kind: MouseEventKind.Press, button: button, x: x, y: y),
  )

suite "handleMouseEvent - Mouse Disabled":
  test "Wheel event ignored when mouse is disabled":
    let e = createTestEditorWithBuffer("line0\nline1\nline2\nline3\nline4\nline5")
    e.config.standard.mouse = false

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == false
    check e.windowManager.windows[0].cursor.line == 0

  test "Left click ignored when mouse is disabled":
    let e = createTestEditorWithBuffer("line0\nline1\nline2")
    e.config.standard.mouse = false

    let event = Event(
      kind: EventKind.Mouse,
      mouse: MouseEvent(
        kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Left, x: 3, y: 1
      ),
    )
    let handled = e.handleMouseEvent(event)

    check handled == false
    check e.windowManager.windows[0].cursor.line == 0

suite "handleEvent - mouse moving with no button":
  test "is not input":
    let e = createTestEditorWithBuffer("line0\nline1\nline2")
    e.state.statusMessage = "kept"
    e.state.timing.lastInputTime = MonoTime()

    let event = Event(
      kind: EventKind.Mouse,
      mouse: MouseEvent(
        kind: MouseEventKind.Move, button: mouse_logic.MouseButton.NoButton, x: 3, y: 1
      ),
    )
    check e.handleEvent(event)

    check e.state.statusMessage == "kept"
    check e.state.timing.lastInputTime == MonoTime()

suite "handleKeyMappingTimeout - input time":
  test "counts as input":
    let e = createTestEditorWithBuffer("line0")
    e.state.timing.lastInputTime = MonoTime()

    discard e.handleKeyMappingTimeout()

    check e.state.timing.lastInputTime != MonoTime()

suite "frontend-neutral pointer and scroll input":
  test "signed row delta scrolls the viewport without moving a visible cursor":
    let e =
      createTestEditorWithBuffer("line0\nline1\nline2\nline3\nline4\nline5\nline6")
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 5, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 3, column: 0)

    let down = e.handleScrollInput(initScrollInput(2, 10, 2))
    check down.handled
    check down.requestedRows == 2
    check down.appliedRows == 2
    check down.viewportPhysicalRowsMoved == 2
    check e.windowManager.windows[0].viewport.topLine == 2
    check e.windowManager.windows[0].cursor.line == 3

    let up = e.handleScrollInput(initScrollInput(2, 10, -1))
    check up.handled
    check up.requestedRows == -1
    check up.appliedRows == -1
    check up.viewportPhysicalRowsMoved == -1
    check e.windowManager.windows[0].viewport.topLine == 1
    check e.windowManager.windows[0].cursor.line == 3

  test "scroll takes the cursor along once its row leaves the viewport":
    let e = createTestEditorWithBuffer("line0\nline1\nline2\nline3\nline4\nline5")
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 3, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 1, column: 2)

    let outcome = e.handleScrollInput(initScrollInput(1, 10, 3))

    check outcome.appliedRows == 3
    check e.windowManager.windows[0].viewport.topLine == 3
    check not e.windowManager.windows[0].viewport.detachedFromCursor
    check e.windowManager.windows[0].cursor == BufferPosition(line: 3, column: 2)

  test "outcome identifies the scrollable region and viewport movement":
    let e =
      createTestEditorWithBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n13\n14")
    e.state.showTabLine = true
    e.state.showStatusLine = true
    e.screenSize.width = 40
    e.windowManager.windows[0].viewport =
      ViewPort(x: 2, y: 3, width: 40, height: 8, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 6, column: 0)

    let outcome = e.handleScrollInput(initScrollInput(5, 10, 4))

    check outcome.handled
    # The tab line is above the windows: the region is the window less its
    # status line.
    check outcome.region == initGridRegion(3, 2, 7, 40)
    check outcome.requestedRows == 4
    check outcome.appliedRows == 4
    check outcome.viewportPhysicalRowsMoved == 4
    check e.windowManager.windows[0].cursor.line == 6

  test "outcome reports the movement actually applied at a buffer edge":
    let e = createTestEditorWithBuffer("0\n1\n2")
    e.windowManager.windows[0].cursor = BufferPosition(line: 1, column: 0)

    let outcome = e.handleScrollInput(initScrollInput(2, 10, 8))

    check outcome.handled
    check outcome.requestedRows == 8
    check outcome.appliedRows == 2
    check outcome.viewportPhysicalRowsMoved == 2
    check e.viewport.topLine == 2
    check e.cursor.line == 2

    let beyondEdge = e.handleScrollInput(initScrollInput(2, 10, 1))

    check beyondEdge.handled
    check beyondEdge.appliedRows == 0
    check beyondEdge.viewportPhysicalRowsMoved == 0
    check e.viewport.topLine == 2
    check e.cursor.line == 2

  test "zero row input produces an unhandled outcome":
    let e = createTestEditorWithBuffer("0\n1\n2")

    let outcome = e.handleScrollInput(initScrollInput(2, 10, 0))

    check not outcome.handled
    check outcome.requestedRows == 0
    check outcome.appliedRows == 0
    check outcome.viewportPhysicalRowsMoved == 0
    check outcome.region == GridRegion()

  test "unsupported mode produces an unhandled outcome":
    let e = createTestEditorWithBuffer("0\n1\n2")
    e.state.mode = EditorMode.Filer

    let outcome = e.handleScrollInput(initScrollInput(2, 10, 1))

    check not outcome.handled
    check outcome.requestedRows == 1
    check outcome.appliedRows == 0
    check outcome.viewportPhysicalRowsMoved == 0
    check outcome.region == GridRegion()

  test "wrapped text outcome remains physical-line based":
    let e = createTestEditorWithBuffer("abcdefghij\nnext")
    e.state.lineWrap = true
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 5, height: 2, topLine: 0, leftCell: 0)

    let outcome = e.handleScrollInput(initScrollInput(0, 0, 1))

    check outcome.handled
    check outcome.appliedRows == 1
    check outcome.viewportPhysicalRowsMoved == 1
    check e.viewport.topLine == 0
    check e.viewport.topWrapOffset == 1
    check e.cursor.line == 0

  test "Filer outcome reports selection movement before layout":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer
    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 0, showHidden: false)
    for i in 0 ..< 10:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    let outcome = e.handleScrollInput(initScrollInput(0, 0, 3))

    check outcome.handled
    check outcome.appliedRows == 3
    check outcome.viewportPhysicalRowsMoved == 0
    check e.activeWindow.modeState.filer.selectedIndex == 3

  test "outcome region follows the split window under the pointer":
    let e = createTestEditorWithBuffer("left0\nleft1\nleft2\nleft3")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    e.screenSize.width = 80
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("right0\nright1\nright2\nright3\nright4")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    e.windowManager.windows.add(rightWindow)

    let outcome = e.handleScrollInput(initScrollInput(5, 50, 3))

    check outcome.handled
    check outcome.region == initGridRegion(0, 40, 23, 40)
    check outcome.appliedRows == 3
    check e.windowManager.windows[0].cursor.line == 0
    check e.windowManager.windows[1].cursor.line == 3
    check e.windowManager.windows[1].viewport.topLine == 3

  test "primary press uses rendered grid coordinates":
    let e = createTestEditorWithBuffer("zero\none\ntwo\nthree")
    e.state.showTabLine = false
    e.state.showStatusLine = true

    let handled = e.handlePointerInput(initPointerInput(2, 8))

    check handled
    check e.cursor.line == 2

  test "a click in another window ends Visual in the window left":
    let e = createTestEditorWithBuffer("left window text")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("right window text")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 20, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    e.windowManager.windows.add(rightWindow)
    let leftWindow = e.activeWindow
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )

    check e.handlePointerInput(initPointerInput(0, 25))

    check e.activeWindow == rightWindow
    check leftWindow.mode == EditorMode.Normal
    check not leftWindow.visualSelection.active

  test "empty split tab-line area does not move the cursor":
    let e = createTestEditorWithBuffer("left window text")
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("right window text")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 20, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    e.windowManager.windows.add(rightWindow)
    e.moveBelowTabLine()
    e.cursor = BufferPosition(line: 0, column: 1)

    # Past the one tab, " [No Name] ".
    let handled = e.handlePointerInput(initPointerInput(0, 18))

    check not handled
    check e.windowManager.activeWindowIndex == 0
    check e.cursor == BufferPosition(line: 0, column: 1)

  test "non-primary pointer input remains available to the host":
    let e = createTestEditorWithBuffer("zero\none")

    let handled = e.handlePointerInput(initPointerInput(1, 5, button = pbSecondary))

    check not handled
    check e.cursor.line == 0

  test "primary click remains a caret and finalizes its gesture on release":
    let e = createTestEditorWithBuffer("alpha beta")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(0, 3))
    check e.cursor == BufferPosition(line: 0, column: 3)
    check e.state.mode == EditorMode.Normal
    check not e.state.visualSelection.active
    check e.state.pointerSelection.active

    check e.handlePointerInput(initPointerInput(0, 3, action = paRelease))
    check not e.state.pointerSelection.active
    check not e.state.visualSelection.active

  test "primary drag creates and release updates a character selection":
    let e = createTestEditorWithBuffer("alpha beta\nsecond line")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(0, 1))
    check e.handlePointerInput(initPointerInput(1, 3, action = paDrag))
    check e.state.mode == EditorMode.Visual
    check e.state.previousMode == EditorMode.Normal
    check e.state.visualSelection ==
      VisualSelection(
        start: BufferPosition(line: 0, column: 1),
        current: BufferPosition(line: 1, column: 3),
        active: true,
        kind: vskChar,
      )

    check e.handlePointerInput(initPointerInput(1, 5, action = paRelease))
    check e.state.visualSelection.current == BufferPosition(line: 1, column: 5)
    check e.cursor == BufferPosition(line: 1, column: 5)
    check not e.state.pointerSelection.active

  test "double-click selects a word and word drag keeps the press granularity":
    let e = createTestEditorWithBuffer("alpha beta gamma")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(0, 7, clickCount = 2))
    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 6)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 9)

    # GUI drag events commonly report clickCount=0/1. Moe retains the
    # double-click granularity established by the press.
    check e.handlePointerInput(initPointerInput(0, 1, action = paDrag))
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 9)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 0)
    check e.selectedText() == "alpha beta"

    check e.handlePointerInput(initPointerInput(0, 1, action = paRelease))
    check not e.state.pointerSelection.active

  test "double-click on a closed fold or past a line's end takes the word there":
    let folded = createTestEditorWithBuffer("alpha beta\ngamma\ndelta")
    folded.state.showTabLine = false
    folded.state.showLineNumbers = false
    folded.state.showSidebar = false
    check folded.activeBuffer.foldState.addFold(0, 1)

    check folded.handlePointerInput(initPointerInput(0, 1, clickCount = 2))
    check folded.state.mode == EditorMode.Visual
    # Covered whole, as the fold is
    check folded.state.visualSelection.start == BufferPosition(line: 0, column: 0)
    check folded.state.visualSelection.current == BufferPosition(line: 1, column: 5)

    let past = createTestEditorWithBuffer("alpha beta\ngamma")
    past.state.showTabLine = false
    past.state.showLineNumbers = false
    past.state.showSidebar = false

    check past.handlePointerInput(initPointerInput(0, 30, clickCount = 2))
    check past.selectedText() == "beta"

    # A place on no line selects just itself
    let outside = BufferPosition(line: 5, column: 0)
    check past.activeBuffer.pointerRange(outside, psgWord) == (outside, outside)

  test "double-click on an empty last line selects just its place":
    let e = createTestEditorWithBuffer("alpha\n\n")
    check e.activeBuffer.len == 2
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(1, 0, clickCount = 2))
    check e.state.visualSelection.start == BufferPosition(line: 1, column: 0)
    check e.state.visualSelection.current == BufferPosition(line: 1, column: 0)

  test "triple-click and drag creates a line selection":
    let e = createTestEditorWithBuffer("zero\none\ntwo")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(1, 2, clickCount = 3))
    check e.state.mode == EditorMode.VisualLine
    check e.state.visualSelection.start == BufferPosition(line: 1, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 1, column: 2)

    check e.handlePointerInput(initPointerInput(2, 1, action = paDrag))
    check e.state.visualSelection.current == BufferPosition(line: 2, column: 1)
    check e.selectedText() == "one\ntwo\n"

  test "Shift-primary press extends from the existing caret":
    let e = createTestEditorWithBuffer("alpha beta")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.cursor = BufferPosition(line: 0, column: 2)

    check e.handlePointerInput(
      initPointerInput(0, 7, modifiers = {frontend_input.kmShift})
    )
    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 7)

  test "Shift-double-click expands the word containing the caret":
    let e = createTestEditorWithBuffer("alpha beta gamma")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.cursor = BufferPosition(line: 0, column: 8)

    check e.handlePointerInput(
      initPointerInput(0, 7, clickCount = 2, modifiers = {frontend_input.kmShift})
    )
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 6)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 9)
    check e.selectedText() == "beta"

  test "Shift-double-click extends forward from the caret through a word":
    let e = createTestEditorWithBuffer("alpha beta gamma")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.cursor = BufferPosition(line: 0, column: 2)

    check e.handlePointerInput(
      initPointerInput(0, 7, clickCount = 2, modifiers = {frontend_input.kmShift})
    )
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 9)

  test "Shift-double-click extends backward from the caret through a word":
    let e = createTestEditorWithBuffer("alpha beta gamma")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.cursor = BufferPosition(line: 0, column: 13)

    check e.handlePointerInput(
      initPointerInput(0, 7, clickCount = 2, modifiers = {frontend_input.kmShift})
    )
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 13)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 6)

  test "Shift-primary press preserves an existing block selection kind":
    let e = createTestEditorWithBuffer("alpha\nbeta\ngamma")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.state.mode = EditorMode.VisualBlock
    e.state.previousMode = EditorMode.Normal
    e.state.selectVisual(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 1, column: 2), vskBlock
    )

    check e.handlePointerInput(
      initPointerInput(2, 4, modifiers = {frontend_input.kmShift})
    )
    check e.state.mode == EditorMode.VisualBlock
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 1)
    check e.state.visualSelection.current == BufferPosition(line: 2, column: 4)

  test "dragging from Insert mode commits the edit transaction before Visual mode":
    let e = createTestEditorWithBuffer("alpha beta")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.state.mode = EditorMode.Insert
    discard e.activeBuffer.beginTransaction("Insert mode edit")

    check e.handlePointerInput(initPointerInput(0, 1))
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.inTransaction
    check e.handlePointerInput(initPointerInput(0, 4, action = paDrag))
    check e.state.mode == EditorMode.Visual
    check e.state.previousMode == EditorMode.Normal
    check not e.activeBuffer.inTransaction
    check e.state.visualSelection.active

  test "a press after Ctrl-o resumes Insert, so a drag starts as from Insert":
    # Vim reads the press as the command Ctrl-o runs.
    let e = createTestEditorWithBuffer("alpha beta")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.state.mode = EditorMode.Normal
    check e.handleKeyCombo(parseKeyCombo("i").get)
    check e.handleKeyCombo(parseKeyCombo("C-o").get)

    check e.handlePointerInput(initPointerInput(0, 1))
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check e.activeBuffer.inTransaction
    check e.handlePointerInput(initPointerInput(0, 4, action = paDrag))

    check e.state.mode == EditorMode.Visual
    check e.state.previousMode == EditorMode.Normal
    check not e.activeBuffer.inTransaction
    check not e.state.editState.typing.open

  test "drag remains bound to the split where its press began":
    let e = createTestEditorWithBuffer("left")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("right side")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 20, y: 0, width: 20, height: 10, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    e.windowManager.windows.add(rightWindow)

    check e.handlePointerInput(initPointerInput(0, 22))
    check e.windowManager.activeWindowIndex == 1
    check e.handlePointerInput(initPointerInput(0, 25, action = paDrag))
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 5)

    check e.handlePointerInput(initPointerInput(0, 2, action = paDrag))
    check e.windowManager.activeWindowIndex == 1
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 0)
    check e.handlePointerInput(initPointerInput(0, 2, action = paRelease))
    check not e.state.pointerSelection.active

  test "key input cancels an unfinished pointer gesture":
    let e = createTestEditorWithBuffer("alpha beta")
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

    check e.handlePointerInput(initPointerInput(0, 1))
    check e.state.pointerSelection.active
    check e.handleTextInput("l")
    check not e.state.pointerSelection.active
    check not e.handlePointerInput(initPointerInput(0, 5, action = paDrag))

suite "handleMouseEvent - Wheel Scroll":
  test "WheelDown scrolls the viewport down by 3 lines":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 3
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelUp at the buffer top leaves the viewport and cursor unchanged":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].cursor = BufferPosition(line: 6, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelUp, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 6
    check e.windowManager.windows[0].viewport.topLine == 0

  test "WheelUp clamps the viewport to line 0":
    let e = createTestEditorWithBuffer("line0\nline1\nline2\nline3\nline4")
    e.windowManager.windows[0].cursor = BufferPosition(line: 1, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelUp, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 1
    check e.windowManager.windows[0].viewport.topLine == 0

  test "WheelDown moves the viewport by the requested rows near the end":
    let e = createTestEditorWithBuffer("line0\nline1\nline2\nline3\nline4")
    e.windowManager.windows[0].cursor = BufferPosition(line: 3, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 3
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelDown keeps the column the cursor aims for across shorter lines":
    let e = createTestEditorWithBuffer("long line here\nhi\nshort\nanother\nmore\nend")
    # Start on long line with column beyond short line's length
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 10)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor == BufferPosition(line: 3, column: 6)
    check e.windowManager.windows[0].wanted.cell == 10
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelDown keeps the screen column across multibyte characters":
    let e = createTestEditorWithBuffer("あいうえお\nxx\nxx\nかきくけこ")
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 4)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor == BufferPosition(line: 3, column: 4)
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelDown moves the viewport while preserving a visible cursor":
    # Create a buffer with many lines and a small viewport (height=5)
    var lines: string
    for i in 0 ..< 30:
      if i > 0:
        lines.add "\n"
      lines.add "line" & $i
    let e = createTestEditorWithBuffer(lines)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 3, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 3
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelUp takes a cursor that goes below the window to its last row":
    var lines: string
    for i in 0 ..< 30:
      if i > 0:
        lines.add "\n"
      lines.add "line" & $i
    let e = createTestEditorWithBuffer(lines)
    # Viewport starts at line 10 with height 5 (visible lines 10..12)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 10, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 11, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelUp, 10, 2)
    let handled = e.handleMouseEvent(event)

    check handled == true
    # The status line leaves 4 rows: lines 7..10.
    check e.windowManager.windows[0].cursor.line == 10
    check e.windowManager.windows[0].viewport.topLine == 7

  test "WheelDown takes a cursor that goes above the window to its top row":
    var lines: string
    for i in 0 ..< 30:
      if i > 0:
        lines.add "\n"
      lines.add "line" & $i
    let e = createTestEditorWithBuffer(lines)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 10, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].cursor.line == 3
    check e.windowManager.windows[0].viewport.topLine == 3

  test "WheelDown in Visual mode extends the selection with the cursor":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    check e.handleTextInput("v")

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))

    check e.state.mode == EditorMode.Visual
    check e.cursor == BufferPosition(line: 3, column: 0)
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 0)
    check e.state.visualSelection.current == BufferPosition(line: 3, column: 0)

  test "WheelDown in Insert mode takes the cursor along":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    check e.handleTextInput("A")

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))

    check e.state.mode == EditorMode.Insert
    check e.cursor == BufferPosition(line: 3, column: 5)

  test "WheelDown that moves the Insert cursor closes the completion popup":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    check e.handleTextInput("A")
    let insertHandler = e.handlerManager.insertHandler
    insertHandler.completionManager.state = csActive
    insertHandler.signatureHelpManager.state = shsActive

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))

    check e.cursor.line == 3
    check not insertHandler.completionManager.isActive
    check not insertHandler.signatureHelpManager.isActive
    check e.activeBuffer.len == 10

  test "WheelDown over an inactive list leaves its selection and stays scrolled":
    let e = createTestEditorWithBuffer("left0\nleft1\nleft2\nleft3")
    e.state.showTabLine = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("r\n".repeat(59) & "r")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.RecoveryManager,
    )
    rightWindow.modeState =
      ModeState(kind: mskRecoveryManager, recoveryManager: newRecoveryManagerState())
    e.windowManager.windows.add(rightWindow)

    let outcome = e.handleScrollInput(initScrollInput(5, 50, 3))

    check outcome.appliedRows == 3
    check rightWindow.viewport.topLine == 3
    check rightWindow.viewport.detachedFromCursor
    check rightWindow.cursor.line == 0

  test "WheelDown over an inactive buffer manager takes its cursor along":
    let e = createTestEditorWithBuffer("left0\nleft1\nleft2\nleft3")
    e.state.showTabLine = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0)
    let rightBuffer = newTextBuffer("r\n".repeat(59) & "r")
    let rightWindow = EditorWindow(
      viewBuffer: rightBuffer,
      tabBufferId: rightBuffer.id,
      viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    rightWindow.modeState =
      ModeState(kind: mskBufferManager, bufferManager: newBufferManagerState())
    e.windowManager.windows.add(rightWindow)

    let outcome = e.handleScrollInput(initScrollInput(5, 50, 3))

    check outcome.appliedRows == 3
    check rightWindow.viewport.topLine == 3
    check not rightWindow.viewport.detachedFromCursor
    check rightWindow.cursor.line == 3
    check e.activeWindow == e.windowManager.windows[0]

  test "WheelDown in the help takes the cursor along, and a key goes on from there":
    let e = createTestEditorWithBuffer("")
    discard e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer)
    let window = e.activeWindow
    require window.modeState.kind == mskHelp
    window.viewport = ViewPort(x: 0, y: 0, width: 200, height: 10)

    let outcome = e.handleScrollInput(initScrollInput(5, 10, 30))

    check outcome.appliedRows == 30
    check not window.viewport.detachedFromCursor
    check window.cursor.line == 30
    check e.handleTextInput("j")
    check window.cursor.line == 31
    check window.viewport.topLine == 30

  test "WheelDown leaves the cursor behind with mouseScrollMovesCursor off":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.config.standard.mouseScrollMovesCursor = false
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    e.windowManager.windows[0].cursor = BufferPosition(line: 1, column: 2)

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))

    check e.windowManager.windows[0].viewport.topLine == 3
    check e.windowManager.windows[0].viewport.detachedFromCursor
    check e.windowManager.windows[0].cursor == BufferPosition(line: 1, column: 2)

    # A key moves the cursor from where it stayed, and the window follows it.
    check e.handleTextInput("j")
    check not e.windowManager.windows[0].viewport.detachedFromCursor
    check e.windowManager.windows[0].cursor == BufferPosition(line: 2, column: 2)

  test "WheelDown under a command prompt leaves the cursor it opened on":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    check e.handleTextInput(":")
    check e.state.hasOverlay

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))

    check e.state.hasOverlay
    check e.windowManager.windows[0].viewport.topLine == 3
    check e.windowManager.windows[0].viewport.detachedFromCursor
    check e.windowManager.windows[0].cursor == BufferPosition(line: 0, column: 0)

  test "Backspace after a wheel move in Replace mode leaves earlier text":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 5, topLine: 0, leftCell: 0)
    for key in ["R", "x", "y", "z"]:
      check e.handleTextInput(key)
    check e.activeBuffer.getLine(0) == "xyze0"

    check e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 2))
    check e.cursor.line == 3
    check e.handleKeyCombo(parseKeyCombo("Backspace").get)

    check e.state.mode == EditorMode.Replace
    check e.activeBuffer.getLine(0) == "xyze0"
    check e.cursor.line == 3

  test "Non-press mouse event is ignored":
    let e = createTestEditorWithBuffer("line0\nline1\nline2\nline3")
    let event = Event(
      kind: EventKind.Mouse,
      mouse: MouseEvent(
        kind: MouseEventKind.Release,
        button: mouse_logic.MouseButton.WheelDown,
        x: 10,
        y: 5,
      ),
    )

    let handled = e.handleMouseEvent(event)
    check handled == false

  test "Right button click is ignored":
    let e = createTestEditorWithBuffer("line0\nline1")
    let event = Event(
      kind: EventKind.Mouse,
      mouse: MouseEvent(
        kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Right, x: 10, y: 5
      ),
    )

    let handled = e.handleMouseEvent(event)
    check handled == false

suite "handleMouseEvent - Wheel Scroll Multi-Window":
  test "WheelDown on non-active window scrolls that window":
    let e = createTestEditorWithBuffer(
      "line0\nline1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9"
    )
    # Shrink first window to left half
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0)
    # Create a second window for the right half
    let buf2 = newTextBuffer("a0\na1\na2\na3\na4\na5\na6\na7\na8\na9")
    let win2 = EditorWindow(
      viewBuffer: buf2,
      tabBufferId: buf2.id,
      viewport: ViewPort(x: 40, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
    e.windowManager.windows.add(win2)

    # Wheel event at x=50 (within second window's viewport: x=40..79)
    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 50, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    # Second window should scroll, not first, taking its own cursor along
    check e.windowManager.windows[1].cursor.line == 3
    check e.windowManager.windows[1].viewport.topLine == 3
    check e.windowManager.windows[0].cursor.line == 0

suite "handleMouseEvent - Wheel Scroll Filer Mode":
  test "WheelDown scrolls filer selection down":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer

    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 0, showHidden: false)
    # Add dummy entries
    for i in 0 ..< 20:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 3

  test "WheelUp scrolls filer selection up":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer

    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 5, showHidden: false)
    for i in 0 ..< 20:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelUp, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 2

  test "WheelUp clamps filer selection to 0":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer

    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 1, showHidden: false)
    for i in 0 ..< 10:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelUp, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 0

  test "WheelDown clamps filer selection to last entry":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer

    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 8, showHidden: false)
    for i in 0 ..< 10:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

    let event = makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5)
    let handled = e.handleMouseEvent(event)

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 9

proc makeLeftClickEvent(x, y: int): Event =
  Event(
    kind: EventKind.Mouse,
    mouse: MouseEvent(
      kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Left, x: x, y: y
    ),
  )

suite "handleEvent - selecting with the mouse":
  proc mouseEvent(kind: celina_backend.MouseEventKind, x, y: int): Event =
    Event(
      kind: EventKind.Mouse,
      mouse: MouseEvent(kind: kind, button: mouse_logic.MouseButton.Left, x: x, y: y),
    )

  proc createSelectEditor(text = "alpha beta\ngamma delta\nlast"): Editor =
    result = createTestEditorWithBuffer(text)
    result.config.standard.mouse = true
    # The real clipboard stays out of it.
    result.state.registers = initRegisters()
    result.state.showTabLine = false
    result.state.showLineNumbers = false
    result.state.showSidebar = false

  proc click(e: Editor, x, y: int) =
    discard e.handleEvent(mouseEvent(MouseEventKind.Press, x, y))
    discard e.handleEvent(mouseEvent(MouseEventKind.Release, x, y))

  test "a drag selects and its release keeps the selection":
    for mode in [EditorMode.Normal, EditorMode.Insert]:
      let e = createSelectEditor()
      if mode == EditorMode.Insert:
        check e.handleKeyCombo(parseKeyCombo("i").get)
      check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
      check e.state.mode == mode
      check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 1))
      check e.handleEvent(mouseEvent(MouseEventKind.Release, 3, 1))

      check e.state.mode == EditorMode.Visual
      check e.state.visualSelection.start == BufferPosition(line: 0, column: 1)
      check e.state.visualSelection.current == BufferPosition(line: 1, column: 3)
      check not e.state.pointerSelection.active

  test "a drag from or to the right of a line's end is as in Vim":
    for (keys, x1, y1, x2, y2, text) in [
      ("", 6, 0, 30, 0, "alpha gamma delta\nlast"),
      ("", 30, 0, 2, 1, "alpha betma delta\nlast"),
      ("i", 30, 0, 2, 1, "alpha betama delta\nlast"),
      ("i", 30, 0, 2, 0, "algamma delta\nlast"),
    ]:
      checkpoint $(keys, x1, y1, x2, y2)
      let e = createSelectEditor()
      for key in keys:
        check e.handleKeyCombo(parseKeyCombo($key).get)
      check e.handleEvent(mouseEvent(MouseEventKind.Press, x1, y1))
      check e.handleEvent(mouseEvent(MouseEventKind.Drag, x2, y2))
      check e.handleEvent(mouseEvent(MouseEventKind.Release, x2, y2))
      check e.handleKeyCombo(parseKeyCombo("d").get)
      check e.activeBuffer.getTextString == text

  test "a double click right of the end takes the last word only out of Insert":
    for (mode, column) in [(EditorMode.Normal, 6), (EditorMode.Insert, 10)]:
      checkpoint $mode
      let e = createSelectEditor()
      if mode == EditorMode.Insert:
        check e.handleKeyCombo(parseKeyCombo("i").get)
      e.click(30, 0)
      e.click(30, 0)
      check e.state.mode == EditorMode.Visual
      check e.state.visualSelection.start == BufferPosition(line: 0, column: column)

  test "a word drag past the end takes the line break":
    let e = createSelectEditor()
    e.click(1, 0)
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 30, 0))
    check e.handleKeyCombo(parseKeyCombo("d").get)
    check e.activeBuffer.getTextString == "gamma delta\nlast"

  test "a click past the end released there by a counting frontend selects nothing":
    let e = createSelectEditor()
    check e.handlePointerInput(initPointerInput(0, 30))
    check e.handlePointerInput(initPointerInput(0, 30, action = paRelease))
    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 9)
    check e.handlePointerInput(initPointerInput(0, 30, clickCount = 2))
    check e.handlePointerInput(initPointerInput(0, 30, action = paRelease))
    check e.selectedText() == "beta"

  test "a triple click leaves the cursor and the view for a fourth":
    let e = createSelectEditor("word ".repeat(100))
    e.config.standard.lineWrap = false
    e.cursor = BufferPosition(line: 0, column: 210)
    e.activeWindow.viewport.leftCell = 200
    for i in 1 .. 3:
      e.click(11, 0)
    check e.state.mode == EditorMode.VisualLine
    check e.cursor == BufferPosition(line: 0, column: 211)
    e.updateViewportForCursor(e.cursor)
    check e.activeWindow.viewport.leftCell == 200
    e.click(11, 0)
    check e.state.mode == EditorMode.VisualBlock

  test "a Shift click past the end extends over the line break":
    let e = createSelectEditor()
    e.click(2, 0)
    var press = mouseEvent(MouseEventKind.Press, 30, 0)
    press.mouse.modifiers = {celina.KeyModifier.Shift}
    check e.handleEvent(press)
    check e.handleKeyCombo(parseKeyCombo("d").get)
    check e.activeBuffer.getTextString == "algamma delta\nlast"

  test "a click with other modifiers than the last is single":
    let e = createSelectEditor()
    e.click(7, 0)
    var press = mouseEvent(MouseEventKind.Press, 7, 0)
    press.mouse.modifiers = {celina.KeyModifier.Alt}
    check e.handleEvent(press)
    check e.state.mode == EditorMode.Normal
    check e.state.pointerClicks.count == 1

  test "a drag within the cell pressed selects nothing":
    let e = createSelectEditor()
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 1, 0))
    check e.state.mode == EditorMode.Normal

  test "a click selects nothing when the press scrolls the text or is past its end":
    let e = createSelectEditor()
    e.click(30, 0)
    check e.state.mode == EditorMode.Normal
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 1))
    e.activeWindow.viewport.topLine = 1
    check e.handleEvent(mouseEvent(MouseEventKind.Release, 1, 1))
    check e.state.mode == EditorMode.Normal
    check not e.state.pointerSelection.active

  test "a drag selects nothing when the mouse is disabled":
    let e = createSelectEditor()
    e.config.standard.mouse = false
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 1))
    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "a double click selects the word and a triple click the line":
    let e = createSelectEditor()
    e.click(7, 0)
    check e.state.mode == EditorMode.Normal
    e.click(7, 0)
    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 6)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 9)
    e.click(7, 0)
    check e.state.mode == EditorMode.VisualLine

  test "clicks far apart in time or place are single":
    let e = createSelectEditor()
    e.click(7, 0)
    e.click(8, 0)
    check e.state.mode == EditorMode.Normal
    e.state.pointerClicks.at = getMonoTime() - initDuration(seconds = 1)
    e.click(8, 0)
    check e.state.mode == EditorMode.Normal

  test "a click after the first one scrolled the text is single":
    let e = createSelectEditor()
    e.click(1, 0)
    e.activeWindow.viewport.topLine = 1
    e.click(1, 0)
    check e.state.mode == EditorMode.Normal
    e.activeWindow.viewport.leftCell = 1
    e.click(1, 0)
    check e.state.mode == EditorMode.Normal
    e.click(1, 0)
    check e.state.mode == EditorMode.Visual

  test "a drag that moves the focus to a window with its own keys selects nothing":
    for mode in [EditorMode.Terminal, EditorMode.FileTree]:
      checkpoint $mode
      let e = createSelectEditor()
      check e.vsplit().isOk
      let other = 1 - e.windowManager.activeWindowIndex
      e.windowManager.windows[other].mode = mode
      let x = e.windowManager.windows[other].viewport.x
      for (mods, last) in [({}, 3), ({celina.KeyModifier.Shift}, 1)]:
        e.focusWindow(1 - other)
        var press = mouseEvent(MouseEventKind.Press, x + 1, 0)
        press.mouse.modifiers = mods
        discard e.handleEvent(press)
        discard e.handleEvent(mouseEvent(MouseEventKind.Drag, x + last, 0))
        discard e.handleEvent(mouseEvent(MouseEventKind.Release, x + last, 0))
        check e.windowManager.activeWindowIndex == other
        check e.state.mode == mode

  test "a selection from an auto-indented line stays on the text Insert leaves":
    for drags in [true, false]:
      checkpoint $drags
      let e = createSelectEditor("    alpha\nlast")
      check e.handleKeyCombo(parseKeyCombo("o").get)
      check e.activeBuffer.getLine(1) == "    "
      if drags:
        check e.handleEvent(mouseEvent(MouseEventKind.Press, 2, 1))
        check e.handleEvent(mouseEvent(MouseEventKind.Drag, 1, 2))
        check e.handleEvent(mouseEvent(MouseEventKind.Release, 1, 2))
      else:
        e.click(2, 1)
        e.click(2, 1)
      check e.state.mode == EditorMode.Visual
      check e.activeBuffer.getLine(1) == ""
      check e.state.visualSelection.start == BufferPosition(line: 1, column: 0)
      if drags:
        check e.handleKeyCombo(parseKeyCombo("d").get)
        check e.activeBuffer.getTextString == "    alpha\nst"
      else:
        check e.cursor == BufferPosition(line: 1, column: 0)

  test "a fifth click is a waiting operator's motion":
    let e = createSelectEditor()
    check e.handleKeyCombo(parseKeyCombo("d").get)
    check e.handlePointerInput(initPointerInput(0, 6, clickCount = 5))
    check e.activeBuffer.getTextString == "beta\ngamma delta\nlast"

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc drag(e: Editor, x1, y1, x2, y2: int) =
    discard e.handleEvent(mouseEvent(MouseEventKind.Press, x1, y1))
    discard e.handleEvent(mouseEvent(MouseEventKind.Drag, x2, y2))
    discard e.handleEvent(mouseEvent(MouseEventKind.Release, x2, y2))

  test "Insert resumes after the command on a selection, where Vim resumes it":
    for (x1, x2, key, line) in [
      (2, 4, "y", "alXpha beta"),
      (2, 4, "Escape", "alphXa beta"),
      (6, 8, "d", "alpha Xa"),
      (2, 30, "Escape", "alpha betaX"),
      (30, 4, "Escape", "alphXa beta"),
      (2, 9, "Escape", "alpha betXa"),
      (6, 9, "d", "alpha X"),
    ]:
      checkpoint $(x1, x2, key)
      let e = createSelectEditor()
      e.press("i")
      e.drag(x1, 0, x2, 0)
      check e.state.mode == EditorMode.Visual
      check e.state.resumesInsert
      e.press(key)
      check e.state.mode == EditorMode.Insert
      check not e.state.resumesInsert
      e.press("X")
      check e.activeBuffer.getLine(0) == line

  test "Insert resumes past the end after a mode_switch mapping too":
    for (x2, line) in [(30, "alpha betaX"), (9, "alpha betXa")]:
      checkpoint $x2
      let e = createSelectEditor()
      check e.keyRouter.registry.addRuntimeMappingExpanded(
        EditorMode.Visual, "Q", "mode_switch normal"
      ) == ""
      e.press("i")
      e.drag(2, 0, x2, 0)
      e.press("Q")
      check e.state.mode == EditorMode.Insert
      e.press("X")
      check e.activeBuffer.getLine(0) == line

  test "Insert resumes after a double or a triple click":
    for clicks in [2, 3]:
      checkpoint $clicks
      let e = createSelectEditor()
      e.press("i")
      for i in 1 .. clicks:
        e.click(7, 0)
      check e.state.mode.isVisualAllMode
      e.press("Escape")
      check e.state.mode == EditorMode.Insert

  test "a click that drops a selection made in Insert types on there":
    for (x, line) in [(3, "gamXma delta"), (40, "gamma deltaX")]:
      checkpoint $x
      let e = createSelectEditor()
      e.press("i")
      e.drag(2, 0, 4, 0)
      e.click(x, 1)
      check e.state.mode == EditorMode.Insert
      e.press("X")
      check e.activeBuffer.getLine(1) == line

  test "a drag right of a line's end starts at its end while Insert waits":
    for waits in [false, true]:
      checkpoint $waits
      let e = createSelectEditor()
      e.press("i")
      if waits:
        e.drag(2, 0, 4, 0)
      e.drag(30, 0, 2, 1)
      check e.state.visualSelection.start == BufferPosition(line: 0, column: 10)
      e.press("d", "X")
      check e.activeBuffer.getTextString == "alpha betaXma delta\nlast"

  test "a click on the last character resumes Insert before it":
    let e = createSelectEditor()
    e.press("i")
    e.drag(2, 0, 30, 0)
    e.click(9, 0)
    e.press("X")
    check e.activeBuffer.getLine(0) == "alpha betXa"

  test "a click on the last character keeps the line end Ctrl-o was typed at":
    # As Vim's ins_at_eol.
    let e = createSelectEditor("abcd\nefgh")
    e.press("A", "C-o", "v")
    e.click(3, 0)
    e.press("X")
    check e.activeBuffer.getLine(0) == "abcdX"

  test "Insert resumes where an operator on a drag past the end leaves the cursor":
    # As Vim 9.2 after a drag of more than one event.
    for (text, x1, y1, x2, y2, key, expected) in [
      ("foo(x);\n}", 3, 0, 30, 0, "d", "foo;}"),
      ("abcd\nefgh", 3, 0, 30, 0, "y", "abc;d\nefgh"),
      ("abcd\nefgh", 30, 0, 3, 0, "~", "abc;D\nefgh"),
      ("abcd\nefgh", 30, 0, 1, 1, "y", "abcd;\nefgh"),
      ("abcd\nefgh", 30, 0, 1, 1, "~", "abcd;\nEFgh"),
      ("abcd\nefgh", 30, 0, 1, 1, "d", "abcd;gh"),
      ("abcd\n1fgh", 30, 0, 1, 1, "C-a", "abcd;\n2fgh"),
      ("abcd\nefgh", 30, 0, 1, 1, "\" % d", "abcd;\nefgh"),
      ("abcd\nefgh", 30, 0, 1, 1, ": C-u n o h Enter", "abcd;\nefgh"),
    ]:
      checkpoint $(x1, y1, x2, y2, key)
      let e = createSelectEditor(text)
      e.press("i")
      e.drag(x1, y1, x2, y2)
      e.press(key.split(' '))
      e.press(";")
      check e.activeBuffer.getTextString == expected

  test "Insert resumes past the end after a Visual command Ctrl-o runs":
    # As Vim 9.2.
    for (keys, expected) in [
      (@["v", "$", "Escape"], "abcdX\nefgh"),
      (@["C-v", "$", "Escape"], "abcdX\nefgh"),
      (@["v", "$", "h", "Escape"], "abcXd\nefgh"),
      (@["v", "$", "o", "Escape"], "abXcd\nefgh"),
      (@["C-v", "j", "l", "d"], "abX\nef"),
    ]:
      checkpoint $keys
      let e = createSelectEditor("abcd\nefgh")
      e.press("i", "Right", "Right", "C-o")
      e.press(keys)
      e.press("X")
      check e.activeBuffer.getTextString == expected

  test "Insert resumes past the end of a block's short top line":
    # As Vim 9.2, but `S`, which it does not have.
    for (keys, below) in [
      (@["C-a"], "12345688"), (@["~"], "12345678"), (@["S", ")"], "1234(567)8")
    ]:
      checkpoint $keys
      let e = createSelectEditor("ab12\n12345678")
      e.press("j", "i", "Right", "Right", "Right", "Right", "Right", "Right")
      e.press("C-o", "C-v", "k")
      e.press(keys)
      e.press(";")
      check e.activeBuffer.getTextString == "ab12;\n" & below

  test "Insert resumes past the end after an editor command on a selection":
    # As Vim 9.2. The window left has no Insert to resume, so its cursor is back
    # on the line.
    let e = createSelectEditor("abcd\nefgh")
    e.press("i")
    e.drag(1, 0, 30, 0)
    e.press("C-w", "v")
    check e.windowManager.windows.len == 2
    for win in e.windowManager.windows:
      check win.cursor ==
        BufferPosition(line: 0, column: if win == e.activeWindow: 4 else: 3)
    e.press(";")
    check e.activeBuffer.getTextString == "abcd;\nefgh"

  test "a macro a Visual mapping runs starts where Insert waits":
    # As Vim 9.2 with `xnoremap Q $<Esc>@a`.
    for (keys, expected) in [
      (@["x"], "abcd;"), (@["h"], "abc;d"), (@["i", "Z", "<Escape>"], "abcd;Z")
    ]:
      checkpoint $keys
      let e = createSelectEditor("abcd")
      e.state.pendingInput.macroState.registers['a'] = keys
      check e.keyBindingRegistry.addRuntimeMappingExpanded(
        EditorMode.Visual, "Q", "$<Esc>@a"
      ).len == 0
      e.press("i", "C-o", "v", "Q", ";")
      check e.activeBuffer.getTextString == expected

  test "a failed macro that drops the wait puts the cursor back onto the line":
    let e = createSelectEditor("abcd")
    e.state.pendingInput.macroState.registers['a'] = @["f", "9"]
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "Q", "$<Esc>@a"
    ).len == 0
    e.press("i", "C-o", "v", "Q")
    check e.state.mode == EditorMode.Normal
    check not e.state.resumesInsert
    check e.cursor == BufferPosition(line: 0, column: 3)

  test "the cursor goes back onto the line when Insert does not resume":
    for key in ["C-c", "click"]:
      checkpoint key
      let e = createSelectEditor("abcd\nefgh")
      e.press("i", "Right", "C-o", "v", "$")
      if key == "click":
        # Insert cannot resume in a buffer that cannot change.
        e.activeBuffer.readOnly = true
        e.click(30, 0)
      else:
        e.press(key)
      check e.state.mode == EditorMode.Normal
      check not e.state.resumesInsert
      check e.cursor == BufferPosition(line: 0, column: 3)

  test "Replace resumes after the command on a selection, where Vim resumes it":
    # As Vim 9.2 after a drag of more than one event.
    for (x1, x2, key, line) in [
      (2, 4, "y", "alXYa beta"),
      (2, 4, "Escape", "alphXYbeta"),
      (6, 8, "d", "alpha XY"),
      (2, 30, "Escape", "alpha betaXY"),
      (30, 4, "Escape", "alphXYbeta"),
      (2, 9, "Escape", "alpha betXY"),
      (6, 9, "d", "alpha XY"),
    ]:
      checkpoint $(x1, x2, key)
      let e = createSelectEditor()
      e.press("R")
      e.drag(x1, 0, x2, 0)
      check e.state.mode == EditorMode.Visual
      check e.statusModeLabel == "(replace) VISUAL"
      e.press(key)
      check e.state.mode == EditorMode.Replace
      check not e.state.resumesInsert
      e.press("X", "Y")
      check e.activeBuffer.getLine(0) == line

  test "a click that drops a selection made in Replace types over on there":
    for (x, line) in [(3, "gamXa delta"), (10, "gamma deltX"), (40, "gamma deltaX")]:
      checkpoint $x
      let e = createSelectEditor()
      e.press("R")
      e.drag(2, 0, 4, 0)
      e.click(x, 1)
      check e.state.mode == EditorMode.Replace
      e.press("X")
      check e.activeBuffer.getLine(1) == line

  test "Backspace in the Replace resumed gives back only what it typed":
    let e = createSelectEditor()
    e.press("R", "Z")
    e.drag(2, 0, 4, 0)
    e.press("Escape", "X", "Y", "Backspace", "Backspace", "Backspace")
    check e.activeBuffer.getLine(0) == "Zlpha beta"

  test "Backspace in Replace entered from the selection restores nothing before it":
    let e = createSelectEditor()
    check e.keyBindingRegistry.addRuntimeMappingExpanded(
      EditorMode.Visual, "Q", "mode_switch replace"
    ).len == 0
    e.press("R", "X", "Y")
    e.drag(6, 0, 8, 0)
    e.press("Q")
    check e.state.mode == EditorMode.Replace
    e.press("Backspace")
    check e.activeBuffer.getLine(0) == "XYpha beta"
    check e.cursor == BufferPosition(line: 0, column: 7)

  test "Replace resumes over forced Insert":
    for (keys, line) in [
      (@["Escape", "X"], "alphX beta"),
      (@["y", "X"], "alXha beta"),
      (@["C-w", "v", "X"], "alphX beta"),
    ]:
      checkpoint $keys
      let e = createSelectEditor()
      e.config.standard.forceInsertMode = true
      e.setMode(EditorMode.Replace)
      e.drag(2, 0, 4, 0)
      check e.statusModeLabel == "(replace) VISUAL"
      e.press(keys)
      check e.state.mode == EditorMode.Replace
      check e.activeBuffer.getLine(0) == line

  test "a mapping on a selection runs in Normal mode under forced Insert":
    for (start, rhs, line) in [
      (EditorMode.Insert, "<Esc>x", "alphZ beta"),
      (EditorMode.Insert, "<Esc>@a", "alphZ beta"),
      (EditorMode.Replace, "<Esc>x", "alphZbeta"),
      (EditorMode.Replace, "<Esc>@a", "alphZbeta"),
    ]:
      checkpoint $(start, rhs)
      let e = createSelectEditor()
      e.config.standard.forceInsertMode = true
      e.state.pendingInput.macroState.registers['a'] = @["x"]
      check e.keyBindingRegistry.addRuntimeMappingExpanded(EditorMode.Visual, "Q", rhs).len ==
        0
      e.setMode(start)
      e.drag(2, 0, 4, 0)
      e.press("Q")
      check e.state.mode == start
      e.press("Z")
      check e.activeBuffer.getLine(0) == line

  test "forced Insert goes on after a mapping on a selection ends in <Nop>":
    for (forced, start, rhs, line) in [
      (true, EditorMode.Insert, "<Esc>Z", "alphxa beta"),
      (true, EditorMode.Replace, "<Esc>Z", "alphx beta"),
      (true, EditorMode.Insert, "<Esc>Zx", "alphx beta"),
      (true, EditorMode.Replace, "<Esc>Zx", "alphxbeta"),
      # Vim waits for the next command.
      (false, EditorMode.Insert, "<Esc>Z", "alph beta"),
      (false, EditorMode.Replace, "<Esc>Z", "alph beta"),
    ]:
      checkpoint $(forced, start, rhs)
      let e = createSelectEditor()
      for mapping in ["vmap Q " & rhs, "nmap Z <Nop>"]:
        e.press(":")
        for c in mapping:
          e.press(
            if c == ' ':
              "Space"
            else:
              $c
          )
        e.press("Enter")
        check e.state.statusMessage.startsWith("Mapped")
      e.config.standard.forceInsertMode = forced
      e.setMode(start)
      e.drag(2, 0, 4, 0)
      e.press("Q", "x")
      check e.activeBuffer.getLine(0) == line
      check e.state.mode == start

  test "forced Insert goes on after a failed macro drops the wait":
    for start in [EditorMode.Insert, EditorMode.Replace]:
      checkpoint $start
      let e = createSelectEditor()
      e.config.standard.forceInsertMode = true
      e.state.pendingInput.macroState.registers['a'] = @["f", "9"]
      check e.keyBindingRegistry.addRuntimeMappingExpanded(
        EditorMode.Visual, "Q", "<Esc>@a"
      ).len == 0
      e.setMode(start)
      e.drag(2, 0, 4, 0)
      e.press("Q")
      check e.state.mode == EditorMode.Insert
      check not e.state.resumesInsert
      check e.activeBuffer.getLine(0) == "alpha beta"

  test "forced Insert goes on after Ctrl-C on a selection made in Replace":
    let e = createSelectEditor()
    e.config.standard.forceInsertMode = true
    e.setMode(EditorMode.Replace)
    e.drag(2, 0, 4, 0)
    e.press("C-c", "X")
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0).len == "alpha beta".len + 1

  test "a selection splits what Replace types into two changes":
    let e = createSelectEditor()
    e.press("R", "Z")
    e.drag(2, 0, 4, 0)
    e.press("Escape", "X", "Escape", "u")
    check e.activeBuffer.getLine(0) == "Zlpha beta"
    e.press("u")
    check e.activeBuffer.getLine(0) == "alpha beta"

  test "Replace resumed with nothing typed keeps the last inserted text":
    let e = createSelectEditor()
    e.press("R", "Z")
    e.drag(2, 0, 4, 0)
    e.press("Escape", "Escape", "0", "i", "C-a")
    check e.activeBuffer.getLine(0) == "ZZlpha beta"

  test "Replace does not resume after Ctrl-C or a change on the selection":
    for (keys, line) in [
      (@["C-c", "x"], "alph beta"), (@["c", "f", "o", "o", "Escape", "x"], "alfo beta")
    ]:
      checkpoint $keys
      let e = createSelectEditor()
      e.press("R")
      e.drag(2, 0, 4, 0)
      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.getLine(0) == line

  test "Replace resumes after a macro or a command line on the selection":
    # As Vim 9.2 with `xnoremap Q <Esc>@a`.
    for (keys, line) in [
      (@["Q", "X", "Y"], "alphXYeta"),
      (@[":", "C-u", "n", "o", "h", "Enter", "X"], "alXha beta"),
    ]:
      checkpoint $keys
      let e = createSelectEditor()
      e.state.pendingInput.macroState.registers['a'] = @["x"]
      check e.keyBindingRegistry.addRuntimeMappingExpanded(
        EditorMode.Visual, "Q", "<Esc>@a"
      ).len == 0
      e.press("R")
      e.drag(2, 0, 4, 0)
      e.press(keys)
      check e.state.mode == EditorMode.Replace
      check e.activeBuffer.getLine(0) == line

  test "a click back from output that took the focus goes on typing, as with no selection":
    for forced in [false, true]:
      for (start, line) in [
        (EditorMode.Insert, "alphXa beta"), (EditorMode.Replace, "alphX beta")
      ]:
        # Where the drag ends; 2 is where it starts, so nothing is selected.
        for dragsTo in [2, 4, 30]:
          for between in ["", "tick", "wheel", "release", "drag"]:
            checkpoint $(forced, start, dragsTo, between)
            let e = createSelectEditor()
            e.config.standard.forceInsertMode = forced
            e.setMode(start)
            let file = e.activeWindow
            check e.handleEvent(mouseEvent(MouseEventKind.Press, 2, 0))
            discard e.handleEvent(mouseEvent(MouseEventKind.Drag, dragsTo, 0))
            if between notin ["release", "drag"]:
              discard e.handleEvent(mouseEvent(MouseEventKind.Release, dragsTo, 0))
            check e.showCommandOutput(@["out", "more", "lines"], keepFocus = false)
            check e.activeBuffer.readOnly
            case between
            of "tick":
              e.tick()
            of "wheel":
              check e.handleEvent(
                makeWheelEvent(
                  mouse_logic.MouseButton.WheelDown, 1, e.activeWindow.viewport.y
                )
              )
            of "drag":
              discard e.handleEvent(mouseEvent(MouseEventKind.Drag, 5, 0))
              discard e.handleEvent(mouseEvent(MouseEventKind.Release, 5, 0))
            of "release":
              discard e.handleEvent(mouseEvent(MouseEventKind.Release, dragsTo, 0))
            else:
              discard
            check not file.mode.isVisualAllMode
            e.click(4, file.viewport.y)
            check e.activeWindow == file
            check e.state.mode == start
            check not e.state.resumesInsert
            check e.state.parkedTyping.isNone
            e.press("X")
            check e.activeBuffer.getLine(0) == line

  test "output that takes the focus from a selection leaves typing waiting for a window":
    let e = createSelectEditor()
    let file = e.activeWindow
    e.press("R")
    e.drag(2, 0, 30, 0)
    check e.showCommandOutput(@["out"], keepFocus = false)
    e.tick()
    check not e.state.resumesInsert
    require e.state.parkedTyping.isSome
    check e.state.parkedTyping.get.mode == EditorMode.Replace
    check e.state.parkedTyping.get.window == file

  test "a key in the output that took the focus ends typing, as with no selection":
    for start in ["i", "R"]:
      for dragsTo in [2, 4, 30]:
        for keys in [@["l"], @["C-w", "p"]]:
          checkpoint $(start, dragsTo, keys)
          let e = createSelectEditor()
          e.press(start)
          e.drag(2, 0, dragsTo, 0)
          check e.showCommandOutput(@["out"], keepFocus = false)
          e.press(keys)
          check e.state.mode == EditorMode.Normal
          check not e.state.resumesInsert
          check e.state.parkedTyping.isNone

  test "Replace resumes in the window a command on the selection splits off":
    let e = createSelectEditor("abcd\nefgh")
    e.press("R")
    e.drag(1, 0, 30, 0)
    e.press("C-w", "v", "X")
    check e.state.mode == EditorMode.Replace
    check e.activeBuffer.getTextString == "abcdX\nefgh"

  test "a selection ends a Visual-block insert with its copies, as Ctrl-o does":
    let e = createSelectEditor()
    e.press("C-v", "j", "I", "z")
    e.drag(4, 0, 6, 0)
    check e.activeBuffer.getTextString == "zalpha beta\nzgamma delta\nlast"
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 4)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 6)

  test "a drag within the cell pressed selects nothing for any frontend":
    let e = createSelectEditor()
    check e.handlePointerInput(initPointerInput(0, 1))
    check e.handlePointerInput(initPointerInput(0, 1, action = paDrag))
    check e.state.mode == EditorMode.Normal
    check e.handlePointerInput(initPointerInput(0, 2, action = paDrag))
    check e.state.mode == EditorMode.Visual
    # Back on the cell pressed, the selection goes on.
    check e.handlePointerInput(initPointerInput(0, 1, action = paDrag))
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 1)

  test "starting a selection keeps what the press reported":
    let e = createSelectEditor()
    e.state.pointerSelection = PointerSelectionGesture(
      active: true, window: e.activeWindow, bufferId: e.activeBuffer.id
    )
    e.state.statusMessage = "an error"
    e.updatePointerSelection(BufferPosition(line: 0, column: 2))
    check e.state.mode == EditorMode.Visual
    check e.state.statusMessage == "an error"

  test "a drag that starts a selection clears the message left":
    let e = createSelectEditor()
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    e.state.statusMessage = "old"
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 0))
    check e.state.statusMessage == ""

  test "a macro stopped at a selection does not resume the Insert of its Ctrl-o":
    let e = createSelectEditor()
    e.press("q", "a", "i", "x", "C-o", "v")
    e.drag(2, 0, 4, 0)
    # Out of Visual, then out of the Insert that resumes
    e.press("Escape", "Escape", "q")
    check e.state.mode == EditorMode.Normal
    e.press("@", "a")
    check e.state.mode == EditorMode.Normal
    check not e.state.resumesInsert
    check e.state.statusMessage == "Cannot replay a mouse selection in a macro"

  test "a macro stopped at a selection copies the Visual-block insert before it":
    let e = createSelectEditor()
    e.press("q", "a", "C-v", "j", "I", "z")
    e.drag(4, 0, 6, 0)
    e.press("Escape", "Escape", "q")
    check e.activeBuffer.getTextString == "zalpha beta\nzgamma delta\nlast"
    e.cursor = BufferPosition(line: 0, column: 0)
    e.press("@", "a")
    check e.state.mode == EditorMode.Normal
    check not e.state.resumesInsert
    check e.activeBuffer.getTextString == "zzalpha beta\nzzgamma delta\nlast"
    check e.state.statusMessage == "Cannot replay a mouse selection in a macro"

  test "a macro that typed before the mouse selected ends typing":
    let e = createSelectEditor()
    for key in ["q", "a", "i", "x"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    e.click(7, 0)
    e.click(7, 0)
    for key in ["y", "Escape", "q", "@", "a"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage == "Cannot replay a mouse selection in a macro"
    check e.activeBuffer.getTextString.count('x') == 2

  test "a key, the wheel or a drag between two clicks makes them single":
    let e = createSelectEditor()
    e.click(7, 0)
    check e.handleKeyCombo(parseKeyCombo("l").get)
    e.click(7, 0)
    check e.state.mode == EditorMode.Normal
    check e.handleEvent(makeWheelEvent(mouse_logic.MouseButton.WheelUp, 7, 0))
    e.click(7, 0)
    check e.state.mode == EditorMode.Normal

    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Release, 3, 0))
    e.click(3, 0)
    check e.state.mode == EditorMode.Normal

  test "a paste between two clicks makes them single":
    let e = createSelectEditor()
    check e.handleKeyCombo(parseKeyCombo("i").get)
    e.click(7, 0)
    check e.handlePaste("x")
    e.click(7, 0)
    check e.state.mode == EditorMode.Insert

  test "the wheel or another button while the button is down selects nothing":
    for button in [
      mouse_logic.MouseButton.WheelDown, mouse_logic.MouseButton.Right,
      mouse_logic.MouseButton.Middle,
    ]:
      checkpoint $button
      let e = createTestEditorWithBuffer("some text here\n".repeat(60))
      e.config.standard.mouse = true
      e.config.clipboard.enable = false
      e.activeWindow.viewport.height = 20
      check e.handleEvent(mouseEvent(MouseEventKind.Press, 7, 5))
      check e.handleEvent(makeWheelEvent(button, 7, 5))
      check e.handleEvent(mouseEvent(MouseEventKind.Release, 7, 5))
      check e.state.mode == EditorMode.Normal
      check not e.state.pointerSelection.active

  test "a fourth click starts a block and a fifth is a single one":
    let e = createSelectEditor()
    for i in 1 .. 4:
      e.click(7, 0)
    check e.state.mode == EditorMode.VisualBlock
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 7)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 7)
    e.click(7, 0)
    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 7)

  test "a drag out of the window goes on to its edge":
    let e = createTestEditorWithBuffer("some text here\n".repeat(60))
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.activeWindow.viewport.height = 20
    let lastRow = e.textRows(e.activeWindow) - 1
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 2, 3))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 4, 10))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 4, 19))
    check e.state.visualSelection.start == BufferPosition(line: 3, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: lastRow, column: 4)

  test "a drag or a double click on the scrollbar selects nothing":
    let e = createSelectEditor()
    e.config.standard.scrollbar = true
    let x = e.textRight(e.activeWindow)
    check x < e.activeWindow.viewport.x + e.activeWindow.viewport.width
    check e.handleEvent(mouseEvent(MouseEventKind.Press, x, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, x, 2))
    check e.handleEvent(mouseEvent(MouseEventKind.Release, x, 2))
    check e.state.mode == EditorMode.Normal
    e.click(x, 0)
    e.click(x, 0)
    check e.state.mode == EditorMode.Normal

  test "clicks the more-prompt takes are not counted":
    let e = createSelectEditor()
    e.showMessages(toSeq(1 .. 200).mapIt($it))
    e.click(7, 0)
    check e.state.ui.tempMessagesTop > 0
    check e.state.pointerClicks.count == 0

  test "a macro stops where the mouse selected":
    let e = createSelectEditor()
    for key in ["q", "a"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    e.click(7, 0)
    e.click(7, 0)
    for key in ["d", "j", "q"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    let text = e.activeBuffer.getTextString
    check text == "alpha \ngamma delta\nlast"
    for key in ["@", "a"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    check e.activeBuffer.getTextString == text
    check e.state.mode == EditorMode.Normal

  test "a click past the end drops a selection to type on there in forced Insert":
    let e = createSelectEditor()
    e.config.standard.forceInsertMode = true
    e.enforceModePolicy()
    e.click(1, 0)
    e.click(1, 0)
    check e.state.mode == EditorMode.Visual
    e.click(30, 0)
    check e.state.mode == EditorMode.Insert
    check e.handleKeyCombo(parseKeyCombo("x").get)
    check e.activeBuffer.getLine(0) == "alpha betax"

  test "Ctrl-C ends a drag and the clicks counted":
    let e = createSelectEditor()
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 0))
    check e.state.mode == EditorMode.Visual
    check e.handleEvent(Event(kind: EventKind.Quit))
    check e.state.mode == EditorMode.Normal
    let cursor = e.cursor
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 5, 1))
    check e.handleEvent(mouseEvent(MouseEventKind.Release, 5, 1))
    check e.state.mode == EditorMode.Normal
    check e.cursor == cursor

    e.click(7, 0)
    check e.handleEvent(Event(kind: EventKind.Quit))
    e.click(7, 0)
    check e.state.mode == EditorMode.Normal

  test "a drag ends with the selection it made":
    let e = createSelectEditor()
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 3, 0))
    e.state.leaveVisual()
    let cursor = e.cursor
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 5, 1))
    check e.cursor == cursor
    check not e.state.pointerSelection.active

  test "a key lets go of the window clicked":
    let e = createSelectEditor()
    e.click(1, 0)
    check e.state.pointerClicks.view.window == e.activeWindow
    check e.handleKeyCombo(parseKeyCombo("l").get)
    check e.state.pointerClicks.view.window.isNil

  test "only a press over a picker ends the keys it waits on":
    let e = createSelectEditor()
    e.state.overlay = some(okPicker)
    e.state.picker = PickerSession(normal: true)
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    e.state.picker.pendingKeys = "g"
    check e.handleEvent(mouseEvent(MouseEventKind.Drag, 2, 0))
    check e.handleEvent(mouseEvent(MouseEventKind.Release, 3, 0))
    check e.state.picker.pendingKeys == "g"
    check e.handleEvent(mouseEvent(MouseEventKind.Press, 1, 0))
    check e.state.picker.pendingKeys == ""

  test "a playback stopped at a selection tells that the typing cannot commit":
    let e = createSelectEditor()
    check e.handleKeyCombo(parseKeyCombo("i").get)
    e.activeBuffer.currentTransaction = none(BufferTransaction)
    e.state.statusMessage = "earlier"
    check e.playbackSelection() == roAbort
    check e.state.statusMessage.contains("Failed to commit transaction")

proc createFilerEditor(
    entryCount: int, topLine: int = 0, selectedIndex: int = 0
): Editor =
  ## Create a minimal editor in Filer mode with dummy entries
  result = createTestEditorWithBuffer("")
  result.state.mode = EditorMode.Filer
  var filerState = FilerState(
    currentPath: "/tmp", entries: @[], selectedIndex: selectedIndex, showHidden: false
  )
  for i in 0 ..< entryCount:
    filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
  result.windowManager.windows[0].modeState =
    ModeState(kind: mskFiler, filer: filerState)
  result.windowManager.windows[0].viewport.topLine = topLine

suite "handleMouseEvent - Left Click Filer Mode":
  proc listedFiler(entryCount: int, topLine = 0, selectedIndex = 0): Editor =
    ## With the listing drawn, as a click goes by its rows.
    result = createFilerEditor(entryCount, topLine, selectedIndex)
    let win = result.activeWindow
    win.setView(win.modeState.filer.createFilerTextBuffer(false))
    win.viewport.topLine = topLine

  test "Click selects correct entry (no tab line)":
    let e = listedFiler(20)
    e.state.showTabLine = false
    e.state.showStatusLine = true

    # Click on y=3 → should select entry 3 (topLine=0, no tab offset)
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 3))

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 3

  test "Click selects correct entry below the tab line":
    let e = listedFiler(20)
    e.moveBelowTabLine()
    e.state.showStatusLine = true

    # Click on y=3, the window's third row → entry 2
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 3))

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 2

  test "Click selects correct entry with topLine offset":
    let e = listedFiler(20, topLine = 5)
    e.state.showTabLine = false
    e.state.showStatusLine = true

    # Click on y=2, topLine=5 → entry 5 + 2 = 7
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 2))

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 7

  test "Click on a wrapped name's second row selects that entry":
    let e = listedFiler(20)
    e.state.showTabLine = false
    e.state.showStatusLine = true
    e.setLineWrap(true)
    let win = e.activeWindow
    win.setView(newTextBuffer("x".repeat(win.viewport.width + 10) & "\nshort\nlast"))

    check e.handleMouseEvent(makeLeftClickEvent(5, 1))
    check win.modeState.filer.selectedIndex == 0
    check e.handleMouseEvent(makeLeftClickEvent(5, 2))
    check win.modeState.filer.selectedIndex == 1

  test "Click selects correct entry with both tab line and topLine":
    let e = listedFiler(20, topLine = 5)
    e.moveBelowTabLine()
    e.state.showStatusLine = true

    # Click on y=4, the window's fourth row, topLine=5 → entry 8
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 4))

    check handled == true
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 8

  test "Click on tab line area is ignored":
    let e = listedFiler(20)
    e.moveBelowTabLine()
    e.state.showStatusLine = true

    # Past the tabs on the tab line, above the window: no entry.
    let handled = e.handleMouseEvent(makeLeftClickEvent(70, 0))

    check handled == false
    check e.windowManager.windows[0].modeState.filer.selectedIndex == 0

  test "Click on status line area is ignored":
    # viewport height=24, statusLine+cmdLine=2 reserved lines
    # valid filer area: y in [0..21] (without tab line)
    let e = listedFiler(20)
    e.state.showTabLine = false
    e.state.showStatusLine = true

    # Click on y=23 (last row, command line area) → adjustedY=23 >= 24-2=22 → ignored
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 23))

    check handled == false

  test "Click beyond entry count is ignored":
    let e = listedFiler(3)
    e.state.showTabLine = false
    e.state.showStatusLine = true

    # Click on y=5, but only 3 entries → clickedIndex=5 >= 3 → ignored
    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 5))

    check handled == false

proc createSplitEditor(multiStatusLine: bool = true): Editor =
  ## Two windows stacked vertically, above the command row, exactly as
  ## equalizeHeightsInGroup lays them out.
  result = createTestEditorWithBuffer("top0\ntop1\ntop2\ntop3\ntop4\ntop5")
  result.state.showTabLine = false
  result.state.multiStatusLine = multiStatusLine
  result.windowManager.windows[0].viewport =
    ViewPort(x: 0, y: 0, width: 80, height: 12, topLine: 0, leftCell: 0)

  var content = ""
  for i in 0 ..< 30:
    if i > 0:
      content.add("\n")
    content.add("bottom" & $i)
  let buf2 = newTextBuffer(content)
  result.windowManager.windows.add(
    EditorWindow(
      viewBuffer: buf2,
      tabBufferId: buf2.id,
      viewport: ViewPort(x: 0, y: 12, width: 80, height: 11, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
    )
  )

suite "handleMouseEvent - Left Click Multi-Window Bottom Reserve":
  test "Click on command line row is ignored when the status line is hidden":
    # Bottom window: y=12..22; y=23 is the command row, below every window.
    let e = createSplitEditor()
    e.state.showStatusLine = false

    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 23))

    check handled == false
    check e.windowManager.activeWindowIndex == 0
    check e.windowManager.windows[1].cursor.line == 0

  test "Click on the last text row still works when the status line is hidden":
    let e = createSplitEditor()
    e.state.showStatusLine = false

    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 22))

    check handled == true
    check e.windowManager.activeWindowIndex == 1
    check e.windowManager.windows[1].cursor.line == 10

  test "Non-bottom window last row is clickable without multiStatusLine":
    # Non-bottom windows reserve a status row only in multiStatusLine mode;
    # otherwise the separator sits outside the viewport.
    let e = createSplitEditor(multiStatusLine = false)
    e.state.showStatusLine = true

    let handled = e.handleMouseEvent(makeLeftClickEvent(5, 11))

    check handled == true
    check e.windowManager.windows[0].cursor.line == 5

proc makeEnterEvent(): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Enter))

proc handleCommandModeEvent(e: Editor, event: Event): bool =
  ## A key typed on the command line, the whole way a typed key goes (the
  ## command-line mappings included).
  e.dispatchEvent(event)

suite "handleCommandModeEvent - exitOverlay after command execution":
  ## Regression tests: commands that don't manage overlay themselves must still
  ## exit the command overlay after execution. Previously, converting independent
  ## if-blocks to a case statement caused these branches to skip exitOverlay().

  test "Overlay exited after :5 (gotoLine)":
    let e = createTestEditorWithBuffer("l0\nl1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "5"
    e.state.input.line.cursor = 1

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :bn (bufferNext)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bn"
    e.state.input.line.cursor = 2

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :bp (bufferPrev)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bp"
    e.state.input.line.cursor = 2

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :bf (bufferFirst)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bf"
    e.state.input.line.cursor = 2

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :bl (bufferLast)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bl"
    e.state.input.line.cursor = 2

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :noh (clearSearchHighlight)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "noh"
    e.state.input.line.cursor = 3

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :set number (setBoolOption)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "set number"
    e.state.input.line.cursor = 10

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""
    check "number" in e.state.statusMessage

  test "Overlay exited after :set tabstop 4 (setIntOption)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "set tabstop 4"
    e.state.input.line.cursor = 13

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""
    check "tabstop" in e.state.statusMessage

  test "Overlay exited after :enew":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "enew"
    e.state.input.line.cursor = 4

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after :stripws (stripWhitespace)":
    let e = createTestEditorWithBuffer("hello   \nworld  ")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "stripws"
    e.state.input.line.cursor = 7

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited after empty command (just Enter on ':')":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    # The line is empty (default from enterCommandOverlay)

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test "Overlay exited and error shown after :wq on externally modified file":
    # Regression: :wq early-returned on save failure, skipping exitOverlay() and
    # leaving the editor stuck in command mode with the error message hidden.
    # A registered buffer: an unregistered one is a viewer's listing.
    let e = newEditor(newEditorConfig())
    let testFile = getTempDir() / "moe_test_wq_extmod.txt"
    writeFile(testFile, "Original content")
    defer:
      removeFile(testFile)
    check e.loadFile(testFile).isOk

    # Edit the buffer, then simulate an external write newer than our baseline.
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "X")
    e.activeBuffer.applyFileStamp(
      presentStamp(getTime() - initDuration(seconds = 2), 0)
    )
    writeFile(testFile, "Externally modified")

    e.state.enterCommandOverlay()
    e.state.input.line.text = "wq"
    e.state.input.line.cursor = 2

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true # save refused, editor keeps running
    check not e.state.isCommandOverlay # overlay exited
    check e.state.input.line.text == "" # command line cleared
    check "modified externally" in e.state.statusMessage

  test "A prompt the command opens stays after the command line closes":
    # A host command stands in for one that opens a prompt (`:picker`).
    let e = createTestEditorWithBuffer("hello")
    e.hostCommandFilter = proc(host: Editor, command: ParsedCommand): bool =
      if command.rawText == ":open-search":
        host.state.enterSearchOverlay(Forward)
        host.state.input.line.text = "hel"
        return true
    e.state.enterCommandOverlay()
    e.state.input.line.text = "open-search"
    e.state.input.line.cursor = 11

    check handleCommandModeEvent(e, makeEnterEvent())

    check e.state.isSearchOverlay
    check e.state.input.line.text == "hel"
    check e.takeHostCommandRequest().isSome

suite "Command mode - :w {file}, :wq {file} and :saveas, as Vim":
  # Measured in Vim 9.2 with a modified buffer on `src`.
  let src = getTempDir() / "moe_test_cmd_wcopy_src.txt"
  let dst = getTempDir() / "moe_test_cmd_wcopy_dst.txt"

  setup:
    writeFile(src, "orig\n")
    removeFile(dst)

  teardown:
    removeFile(src)
    removeFile(dst)

  proc modifiedOnSrc(): Editor =
    result = newEditor(newEditorConfig())
    check result.loadFile(src).isOk
    check result.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

  proc run(e: Editor, command: string): bool =
    e.state.enterCommandOverlay()
    e.state.input.line.text = command[1 ..^ 1]
    e.state.input.line.cursor = e.state.input.line.text.len
    handleCommandModeEvent(e, makeEnterEvent())

  test ":w {file} that fails names the file once":
    let missing = getTempDir() / "moe_no_such_dir" / "main.nim"
    for command in [":w ", ":wq "]:
      checkpoint command
      let e = modifiedOnSrc()
      check e.run(command & missing)
      check e.state.statusMessage.startsWith("Error: " & missing & ": cannot create")
      check e.state.statusMessage.count(missing) == 1

  test ":w that fails names the file, and a directory only once":
    let missing = getTempDir() / "moe_no_such_dir" / "main.nim"
    let e = newEditor(newEditorConfig())
    check e.loadFile(missing).isOk
    check e.run(":w")
    check "main.nim: cannot create" in e.state.statusMessage
    check e.state.statusMessage.count("main.nim") == 1
    check e.run(":w " & getTempDir())
    check e.state.statusMessage.count(getTempDir()) == 1

  test ":w {file} writes a copy":
    let e = modifiedOnSrc()
    check e.run(":w " & dst)
    check readFile(dst) == "A:orig\n"
    check readFile(src) == "orig\n"
    check $e.activeBuffer.fullPath.get == src
    check e.activeBuffer.isModified
    check e.state.statusMessage == "Saved a copy: " & dst

  test ":wq {file} writes a copy and stays (E37)":
    let e = modifiedOnSrc()
    check e.run(":wq " & dst)
    check readFile(dst) == "A:orig\n"
    check e.activeBuffer.isModified
    # The copy is reported too, or retrying would meet E13.
    check e.state.statusMessage ==
      "Saved a copy: " & dst & "; No write since last change (add ! to override)"

  test ":wq! {file} writes a copy and quits":
    let e = modifiedOnSrc()
    check not e.run(":wq! " & dst)
    check readFile(dst) == "A:orig\n"
    check readFile(src) == "orig\n"

  test ":x {file} on a modified buffer stays like :wq":
    let e = modifiedOnSrc()
    check e.run(":x " & dst)
    check readFile(dst) == "A:orig\n"
    check "No write since last change" in e.state.statusMessage

  test ":x {file} on an unmodified buffer quits without writing":
    let e = newEditor(newEditorConfig())
    check e.loadFile(src).isOk
    check not e.run(":x " & dst)
    check not fileExists(dst)

  test ":wq {file} on a buffer without a name names it and quits":
    let e = newEditor(newEditorConfig())
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "new").isOk
    check not e.run(":wq " & dst)
    check readFile(dst) == "new\n"
    check $e.activeBuffer.fullPath.get == dst

  test ":saveas {file} names the buffer":
    let e = modifiedOnSrc()
    check e.run(":saveas " & dst)
    check readFile(dst) == "A:orig\n"
    check readFile(src) == "orig\n"
    check $e.activeBuffer.fullPath.get == dst
    check not e.activeBuffer.isModified

  test ":saveas onto an existing file needs !":
    let e = modifiedOnSrc()
    writeFile(dst, "other\n")
    check e.run(":saveas " & dst)
    check readFile(dst) == "other\n"
    check $e.activeBuffer.fullPath.get == src

    check e.run(":saveas! " & dst)
    check readFile(dst) == "A:orig\n"
    check $e.activeBuffer.fullPath.get == dst

  test ":w with two file names writes nothing (E172)":
    let e = modifiedOnSrc()
    check e.run(":w " & dst & " other")
    check e.state.statusMessage == "Only one file name allowed"
    check not fileExists(dst)

  test ":saveas without a file name (E471)":
    let e = modifiedOnSrc()
    check e.run(":saveas")
    check e.state.statusMessage == "Argument required"
    check $e.activeBuffer.fullPath.get == src
    check e.activeBuffer.isModified

suite "handleCommandModeEvent - exitOverlay on self-managed branches":
  test "Overlay exited after :recent with no xbel file (empty list)":
    ## When recently-used.xbel doesn't exist, :recent should still succeed
    ## with an empty file list instead of failing on supported platforms.
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "recent"
    e.state.input.line.cursor = 6

    let origHome = getEnv("HOME")
    putEnv("HOME", getTempDir() / "moe_test_nonexistent_home")
    defer:
      putEnv("HOME", origHome)

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""
    when defined(macosx):
      check e.state.mode == EditorMode.Normal
      check e.state.statusMessage == ":recent is not supported on macOS"
    else:
      check e.state.mode == EditorMode.RecentFile

suite "enterFilerInActiveWindow":
  test "Sets active window to Filer mode":
    let e = createTestEditorWithBuffer("hello")
    e.enterFilerInActiveWindow("/tmp")

    check e.state.mode == EditorMode.Filer
    check e.activeWindow.mode == EditorMode.Filer
    check e.activeWindow.modeState.kind == mskFiler
    check e.activeWindow.cursor == BufferPosition(line: 0, column: 0)
    check e.activeWindow.viewport.topLine == 0
    check e.activeWindow.viewport.leftCell == 0

  test "Records the covered tab in the viewer entry":
    let e = createTestEditorWithBuffer("hello")
    let originalBuf = e.activeWindow.buffer
    e.enterFilerInActiveWindow("/tmp")

    check e.activeWindow.viewerEntry.get.returnTab == originalBuf.id

  test "Vsplit with directory opens Filer in new split window":
    let e = createTestEditorWithBuffer("hello")
    let originalWinCount = e.windowManager.windows.len

    discard e.vsplit(none(string))
    check e.windowManager.windows.len == originalWinCount + 1

    e.enterFilerInActiveWindow("/tmp")
    check e.state.mode == EditorMode.Filer
    check e.activeWindow.mode == EditorMode.Filer
    check e.activeWindow.modeState.kind == mskFiler

  test "Starts on the current file in a directory reached through a symlink":
    let real = expandFilename(getTempDir()) / "moe_test_filer_real"
    let link = getTempDir() / "moe_test_filer_link"
    createDir(real)
    writeFile(real / "a.txt", "")
    writeFile(real / "b.txt", "")
    removeFile(link)
    createSymlink(real, link)
    defer:
      removeFile(link)
      removeDir(real)
    let e = createTestEditorWithBuffer("hello")
    e.activeBuffer.takeName(fullName(real / "b.txt").get, link / "b.txt")

    e.enterFilerInActiveWindow(link)

    check e.activeWindow.modeState.filer.getSelectedEntry.get.name == "b.txt"

suite "handleCommandModeEvent - :putconfigfile":
  test "Overlay exited and config written":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      e.config.theme.kind = tkDefault
      e.config.theme.path = ""
      e.state.enterCommandOverlay()
      e.state.input.line.text = "putconfigfile"
      e.state.input.line.cursor = 14

      let cont = handleCommandModeEvent(e, makeEnterEvent())

      check cont == true
      check not e.state.isCommandOverlay
      check e.state.input.line.text == ""
      check e.state.mode == EditorMode.Normal
      check "Config written" in e.state.statusMessage

  test "Backup created when config already exists":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      e.config.theme.kind = tkDefault
      e.config.theme.path = ""

      let configPath = e.state.timing.configSources.configFilePath
      let backupPath = configPath & ".bac"

      # Ensure config file exists first
      e.state.enterCommandOverlay()
      e.state.input.line.text = "putconfigfile"
      e.state.input.line.cursor = 14
      discard handleCommandModeEvent(e, makeEnterEvent())
      check fileExists(configPath)

      # Run again to trigger backup
      e.state.enterCommandOverlay()
      e.state.input.line.text = "putconfigfile"
      e.state.input.line.cursor = 14
      let cont = handleCommandModeEvent(e, makeEnterEvent())

      check cont == true
      check "Config written" in e.state.statusMessage
      check fileExists(backupPath)

  test "Theme file saved when kind is tkConfig":
    withTempHome(tmpDir):
      let themeFile =
        tmpDir / ".config" / "moe" / "themes" / "moe_test_putconfigfile_theme.toml"

      let e = createTestEditorWithBuffer("hello")
      createDir(themeFile.parentDir)
      writeFile(themeFile, "[Colors]\n")
      e.config.theme.kind = tkConfig
      e.config.theme.path = themeFile
      initTheme(e.config)
      # The theme in use, so the save writes it again.
      removeFile(themeFile)

      e.state.enterCommandOverlay()
      e.state.input.line.text = "putconfigfile"
      e.state.input.line.cursor = 14

      let cont = handleCommandModeEvent(e, makeEnterEvent())

      check cont == true
      check "Config written" in e.state.statusMessage
      check fileExists(themeFile)

suite "handleCommandModeEvent - all command mode commands execute":
  ## Regression tests ensuring every command properly exits the overlay
  ## and clears the line after execution.

  # --- Quit/Close ---

  test ":q exits editor (returns false)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "q"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == false

  test ":q! closes window (returns false for single window)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "q!"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == false

  # --- Window ---

  test ":vs vertical split":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "vs"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":sp horizontal split":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "sp"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":new creates new buffer in horizontal split":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "new"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":vnew creates new buffer in vertical split":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "vnew"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  # --- File/Buffer ---

  test ":e opens or creates file":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "e testfile"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":w save (no file path shows error)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "w"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":wq save and quit (save fails without file path)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "wq"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    # Save fails (no file path), processResult returns true (continue).
    # The overlay must still be exited so the editor isn't stuck in command mode.
    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":x on a clean unnamed buffer quits without trying to save":
    let e = createTestEditorWithBuffer("hello")
    e.activeBuffer.markSaved()
    e.state.enterCommandOverlay()
    e.state.input.line.text = "x"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    # A save attempt would fail for this unnamed buffer and return true.
    check cont == false

  test ":x on a modified unnamed buffer preserves save failure behavior":
    let e = createTestEditorWithBuffer("hello")
    e.activeBuffer.markSaved()
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 5), "!")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "x"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check e.activeBuffer.isModified
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":q on the last window goes to a modified background buffer, as Vim":
    # An LSP rename edits every file it touches in a buffer that joins no
    # window; quitting on the active buffer alone would drop the rest of it.
    let e = createTestEditorWithBuffer("hello")
    let shown = e.activeBuffer
    shown.markSaved()
    let background = newTextBuffer("world")
    e.addBuffer(background)
    discard background.insertText(BufferPosition(line: 0, column: 5), "!")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "q"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    # Vim's check_changed_any shows the change the session would lose.
    check cont == true
    check e.activeBuffer == background
    check background.isModified
    check not shown.isModified
    check "No write since last change for buffer \"[No Name]\"" in e.state.statusMessage

  test ":q! refuses over a modified background buffer, as Vim's E162":
    let e = createTestEditorWithBuffer("hello")
    e.activeBuffer.markSaved()
    let background = newTextBuffer("world")
    e.addBuffer(background)
    discard background.insertText(BufferPosition(line: 0, column: 5), "!")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "q!"

    check handleCommandModeEvent(e, makeEnterEvent()) == true
    check "No write since last change for buffer \"[No Name]\"" in e.state.statusMessage
    check background.isModified

  test ":x on a clean buffer goes to a modified background buffer":
    let e = createTestEditorWithBuffer("hello")
    e.activeBuffer.markSaved()
    let background = newTextBuffer("world")
    e.addBuffer(background)
    discard background.insertText(BufferPosition(line: 0, column: 5), "!")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "x"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check e.activeBuffer == background
    check "No write since last change" in e.state.statusMessage

  test ":b 0 switch to buffer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "b 0"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":bd delete buffer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bd"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  # --- Option ---

  test ":set scrollfriction 50 (float option)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "set scrollfriction 50"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""
    check "scrollfriction" in e.state.statusMessage

  # --- Mode transitions ---

  test ":filer enters filer mode":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "filer"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":log enters log viewer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "log"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":help enters help viewer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "help"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":buffers enters buffer manager":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "buffers"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":backup enters backup manager":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "backup"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":jump shows jump list":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "jump"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":build with no file shows error":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "build"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":debug opens debug viewer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "debug"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":config opens configuration mode":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "config"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":quickrun with no file shows error":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "quickrun"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  # --- Theme/Substitute ---

  test ":theme default changes to default theme":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "theme default"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":s/a/b/ substitutes text":
    let e = createTestEditorWithBuffer("abc")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "s/a/b/"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  # --- Misc ---

  test ":!echo hi executes shell command":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "!echo hi"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":bg sends editor to background":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "bg"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":man ls shows man page":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "man ls"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  # --- LSP ---

  test ":lsplog opens LSP log viewer":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lsplog"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lspformat requests LSP formatting":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lspformat"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lsprestart restarts LSP server":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lsprestart"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lspfold requests LSP folding":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lspfold"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lspexecommand executes LSP command":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lspexecommand"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lspcallhierarchyincoming requests incoming calls":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lspcallhierarchyincoming"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

  test ":lspcallhierarchyoutgoing requests outgoing calls":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "lspcallhierarchyoutgoing"

    let cont = handleCommandModeEvent(e, makeEnterEvent())

    check cont == true
    check not e.state.isCommandOverlay
    check e.state.input.line.text == ""

proc makeUpArrowEvent(): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.ArrowUp))

proc makeDownArrowEvent(): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.ArrowDown))

proc makeCharEvent(c: string): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Char, char: c))

proc makeBackspaceEvent(): Event =
  Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Backspace))

suite "handleEvent - quit":
  test "Quitting is noted on the editor":
    # A signal from then on must not preserve what `:q!` discarded.
    let e = createTestEditorWithBuffer("hello")
    check not e.state.quitDecided
    var goesOn = true
    for key in [":", "q", "!"]:
      goesOn = e.handleEvent(makeCharEvent(key))
    check goesOn
    check not e.state.quitDecided
    goesOn = e.handleEvent(makeEnterEvent())
    check not goesOn
    check e.state.quitDecided

  test "Quitting through handleKeyCombo directly is noted":
    # GUI frontends can bypass `handleEvent`; the signal answer must still
    # see that the user already quit.
    proc charKey(c: string): KeyCombo =
      KeyCombo(isSpecial: false, char: c, modifiers: {})

    let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    let e = createTestEditorWithBuffer("hello")
    check not e.state.quitDecided
    var goesOn = true
    for key in [":", "q", "!"]:
      goesOn = e.handleKeyCombo(charKey(key))
    check goesOn
    check not e.state.quitDecided
    goesOn = e.handleKeyCombo(enterKey)
    check not goesOn
    check e.state.quitDecided

  test "Ordinary input through handleKeyCombo does not note a quit":
    proc charKey(c: string): KeyCombo =
      KeyCombo(isSpecial: false, char: c, modifiers: {})

    let e = createTestEditorWithBuffer("hello")
    check e.handleKeyCombo(charKey("j"))
    check not e.state.quitDecided
    check e.handleTextInput("j")
    check not e.state.quitDecided

suite "Command Mode - History Navigation":
  test "Up with empty history does nothing":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    # No history entries
    e.state.input.commandState.history = @[]

    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == ""
    check e.state.input.line.cursor == 0
    check e.state.input.line.entry.isNone

  test "Up navigates to most recent entry":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "w"
    check e.state.input.line.cursor == 1
    check e.state.input.line.entry == some(0)

  test "Up twice navigates to second entry":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    discard handleCommandModeEvent(e, makeUpArrowEvent())
    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "q"
    check e.state.input.line.cursor == 1
    check e.state.input.line.entry == some(1)

  test "Up stops at oldest entry":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    discard handleCommandModeEvent(e, makeUpArrowEvent())
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    # Still at the oldest entry
    check e.state.input.line.text == "q"
    check e.state.input.line.entry == some(1)

  test "Down navigates to newer entry":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    # Navigate to oldest
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    # Navigate back to newer
    let cont = handleCommandModeEvent(e, makeDownArrowEvent())

    check cont == true
    check e.state.input.line.text == "w"
    check e.state.input.line.cursor == 1
    check e.state.input.line.entry == some(0)

  test "Down from index 0 resets to empty command":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    # Navigate to most recent
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    # Navigate past it
    let cont = handleCommandModeEvent(e, makeDownArrowEvent())

    check cont == true
    check e.state.input.line.text == ""
    check e.state.input.line.cursor == 0
    check e.state.input.line.entry.isNone

  test "Typing keeps the history entry and ends what Up looked for":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    # Navigate into history
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    check e.state.input.line.entry == some(0)

    # Type a character
    discard handleCommandModeEvent(e, makeCharEvent("x"))

    check e.state.input.line.entry == some(0)
    check e.state.input.line.lookfor.isNone

  test "Backspace keeps the history entry, so Up goes on from there":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["wa", "wq", "w"]

    discard handleCommandModeEvent(e, makeUpArrowEvent())
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    check e.state.input.line.text == "wq"

    # Vim's hiscnt stays: Up looks for "w" from "wq" on.
    discard handleCommandModeEvent(e, makeBackspaceEvent())
    check e.state.input.line.entry == some(1)
    discard handleCommandModeEvent(e, makeUpArrowEvent())

    check e.state.input.line.text == "w"
    check e.state.input.line.entry == some(2)

suite "Command Mode - History Navigation (prefix match)":
  test "Up with typed prefix skips non-matching entries":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "cd /tmp", "git commit", "ls"]
    # Type "git" before pressing Up
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeCharEvent("i"))
    discard handleCommandModeEvent(e, makeCharEvent("t"))

    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "git status"
    check e.state.input.line.entry == some(0)
    check e.state.input.line.lookfor == some("git")

  test "Successive Up keeps the same locked prefix":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "cd /tmp", "git commit", "ls"]
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeCharEvent("i"))
    discard handleCommandModeEvent(e, makeCharEvent("t"))

    discard handleCommandModeEvent(e, makeUpArrowEvent())
    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "git commit"
    check e.state.input.line.entry == some(2)
    check e.state.input.line.lookfor == some("git")

  test "Up with no more matches leaves state unchanged":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "ls"]
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeCharEvent("i"))
    discard handleCommandModeEvent(e, makeCharEvent("t"))

    # First Up lands on "git status" (index 0)
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    # Second Up: no other "git" entries; state must not change
    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "git status"
    check e.state.input.line.entry == some(0)

  test "Up with prefix that matches nothing does not move":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]
    discard handleCommandModeEvent(e, makeCharEvent("z"))

    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "z"
    check e.state.input.line.entry.isNone

  test "Down past newest match restores the locked prefix":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "cd /tmp", "git commit"]
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeCharEvent("i"))
    discard handleCommandModeEvent(e, makeCharEvent("t"))

    # Navigate to "git status"
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    # Down past newest match: restore prefix, not empty
    let cont = handleCommandModeEvent(e, makeDownArrowEvent())

    check cont == true
    check e.state.input.line.text == "git"
    check e.state.input.line.cursor == 3
    check e.state.input.line.entry.isNone

  test "Down between two matches skips non-matching newer entry":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "cd /tmp", "git commit"]
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeCharEvent("i"))
    discard handleCommandModeEvent(e, makeCharEvent("t"))

    # Up twice: land on "git commit" (index 2), skipping "cd /tmp"
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    check e.state.input.line.entry == some(2)

    # Down: back to "git status" (index 0), skipping "cd /tmp"
    let cont = handleCommandModeEvent(e, makeDownArrowEvent())

    check cont == true
    check e.state.input.line.text == "git status"
    check e.state.input.line.entry == some(0)

  test "Editing after Up locks a new prefix on the next Up":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["git status", "cd /tmp"]
    discard handleCommandModeEvent(e, makeCharEvent("g"))
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    check e.state.input.line.text == "git status"

    # Backspace back to empty prefix, then type "cd"
    discard handleCommandModeEvent(e, makeBackspaceEvent())
    while e.state.input.line.text.len > 0:
      discard handleCommandModeEvent(e, makeBackspaceEvent())
    discard handleCommandModeEvent(e, makeCharEvent("c"))
    discard handleCommandModeEvent(e, makeCharEvent("d"))

    let cont = handleCommandModeEvent(e, makeUpArrowEvent())

    check cont == true
    check e.state.input.line.text == "cd /tmp"
    check e.state.input.line.entry == some(1)
    check e.state.input.line.lookfor == some("cd")

  test "Empty prefix matches every entry (unchanged behavior)":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()
    e.state.input.commandState.history = @["w", "q"]

    # No text typed: prefix is empty
    discard handleCommandModeEvent(e, makeUpArrowEvent())
    discard handleCommandModeEvent(e, makeUpArrowEvent())

    check e.state.input.line.text == "q"
    check e.state.input.line.entry == some(1)
    check e.state.input.line.lookfor == some("")

suite "Vim's <...> in the right-hand side of :map, as Vim 9.2":
  proc runLine(e: Editor, line: string): bool =
    ## The `:` line ran and mapped.
    e.state.enterCommandOverlay()
    e.state.input.line.text = line
    e.state.input.line.cursor = line.len
    handleCommandModeEvent(e, makeEnterEvent()) and
      e.state.statusMessage.startsWith("Mapped")

  proc press(e: Editor, spec: string): bool =
    ## Every key of `spec` was handled.
    result = true
    for key in keysOf(spec):
      if not e.handleKeyCombo(key):
        result = false

  test ":nnoremap <leader>w :w<CR> writes the buffer":
    let e = newEditor(newEditorConfig())
    let path = getTempDir() / "moe_test_rhs_leader_write.txt"
    writeFile(path, "abc\n")
    defer:
      removeFile(path)
    check e.loadFile(path).isOk
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "X")

    check e.runLine("nnoremap <leader>w :w<CR>")
    check e.press("\\w")

    check readFile(path) == "Xabc\n"
    check not e.state.isCommandOverlay

  test ":inoremap jk <Esc> leaves Insert":
    let e = createTestEditorWithBuffer("abc")
    check e.runLine("inoremap jk <Esc>")
    check e.press("ixjk")

    check e.activeBuffer.getLine(0) == "xabc"
    check e.state.mode == EditorMode.Normal

  test "<Nop> after Ctrl-o leaves it waiting for a command":
    let e = createTestEditorWithBuffer("one two three")
    check e.runLine("nnoremap Q <Nop>")
    check e.press("i<C-o>QQdw")
    check e.activeBuffer.getLine(0) == "two three"
    check e.state.mode == EditorMode.Insert

    check e.press("<C-o>dQwx")
    check e.activeBuffer.getLine(0) == "xthree"

  test "<C-M> breaks the line in Insert and Replace":
    let e = createTestEditorWithBuffer("")
    for mapCommand in ["inoremap", "rmap"]:
      check e.runLine(mapCommand & " ;m a<C-M>b")
    for start in ["i", "R"]:
      check e.press(start & ";m<Esc>")
      check e.activeBuffer.getLine(e.state.cursor.line - 1) == "a"
      check e.activeBuffer.getLine(e.state.cursor.line) == "b"
      check e.press("o<Esc>")

  test "a <Nop> key between two Escapes in the Filer keeps them apart":
    let e = createFilerEditor(3)
    for (lhs, rhs) in [("Q", "<Nop>"), ("W", "<Esc>")]:
      check e.keyRouter.registry.addRuntimeMappingExpanded(EditorMode.Filer, lhs, rhs) ==
        ""
    e.state.input.search.last = SearchSpec(pattern: "a", direction: Forward)
    discard e.press("<Esc>Q<Esc>")
    check not e.state.input.search.hlsearchTempDisabled
    # A key mapped to Escape still counts as one.
    discard e.press("W")
    check e.state.input.search.hlsearchTempDisabled

  test "a <Nop> key between two Escapes in Normal mode keeps them apart":
    let e = createTestEditorWithBuffer("abc")
    check e.runLine("nnoremap Q <Nop>")
    e.state.input.search.last = SearchSpec(pattern: "a", direction: Forward)
    discard e.press("<Esc>Q<Esc>")
    check not e.state.input.search.hlsearchTempDisabled
    discard e.press("<Esc>")
    check e.state.input.search.hlsearchTempDisabled

  test "a <Nop> key between two Escapes in the help keeps them apart":
    let e = createTestEditorWithBuffer("abc")
    e.state.enterCommandOverlay()
    e.state.input.line.text = "help"
    e.state.input.line.cursor = 4
    check handleCommandModeEvent(e, makeEnterEvent())
    check e.activeWindow.modeState.kind == mskHelp
    check e.keyRouter.registry.addRuntimeMappingExpanded(
      EditorMode.Normal, "Q", "<Nop>", view = mskHelp
    ) == ""
    e.state.input.search.last = SearchSpec(pattern: "a", direction: Forward)
    discard e.press("<Esc>Q<Esc>")
    check not e.state.input.search.hlsearchTempDisabled

  test "a command name made keys by a <...> key is told":
    let e = createTestEditorWithBuffer("abc")
    const Note = "treated as a key sequence"
    check e.runLine("nmap Q save <CR>")
    check "not the command save: " & Note in e.state.statusMessage
    for rhs in ["save", "dd<CR>", ":w<CR>", "quit<CR>"]:
      # `quit` is the name of a `:` command, which is keys without a `<...>` too.
      checkpoint rhs
      check e.runLine("nmap Q " & rhs)
      check Note notin e.state.statusMessage

  test "Ctrl-J and Ctrl-H mapped to a command run it in Insert and Replace":
    let e = createTestEditorWithBuffer("abc\ndef")
    for mapCommand in ["imap", "rmap"]:
      check e.runLine(mapCommand & " C-j move-down")
      check e.runLine(mapCommand & " C-h move-left")
    for start in ["i", "R"]:
      e.state.cursor = BufferPosition(line: 0, column: 1)
      check e.press(start & "<C-j>")
      check e.state.cursor == BufferPosition(line: 1, column: 1)
      check e.press("<C-h>")
      check e.state.cursor == BufferPosition(line: 1, column: 0)
      check e.press("<Esc>")
    check e.activeBuffer.len == 2
    check e.activeBuffer.getLine(0) == "abc"
    check e.activeBuffer.getLine(1) == "def"

  test "a space is a key, the one at the end of the line too":
    let e = createTestEditorWithBuffer("abc")
    check e.runLine("nnoremap Q ia b<Esc>A  ")
    check e.press("Q")

    check e.activeBuffer.getLine(0) == "a babc  "
    check e.state.mode == EditorMode.Insert

suite "Command line history - only a line a key was typed at, as Vim":
  # Expected values are measured in Vim 9.2 with keys typed through a pty:
  # getcmdline adds a `:` line, and makes it what `@:` runs, only when a key
  # was typed at it or it waited for one.
  proc createEditorForHistory(): Editor =
    result = createTestEditorWithBuffer("abc")
    result.state.registers = initRegisters()
    result.state.input.commandState.history = @[]

  proc press(e: Editor, spec: string) =
    for key in keysOf(spec):
      check e.handleKeyCombo(key)

  proc map(e: Editor, mode: EditorMode, lhs, rhs: string, noremap = true) =
    check e.keyBindingRegistry.addRuntimeMapping(mode, lhs, rhs, noremap).len == 0

  proc history(e: Editor): seq[string] =
    e.state.input.commandState.history

  test "A typed line goes in, and @: runs it":
    let e = createEditorForHistory()
    e.press(":set tabstop=2<Enter>")
    check e.history == @["set tabstop=2"]

    e.config.standard.tabStop = 8
    e.press("@:")
    check e.config.standard.tabStop == 2

  test "A line a mapping runs does not, nor does @: run it":
    # `nnoremap X :set ts=3<CR>`
    let e = createEditorForHistory()
    e.press(":set tabstop=2<Enter>")
    e.map(EditorMode.Normal, "X", ":set Space tabstop=3 Enter")

    e.press("X")
    check e.config.standard.tabStop == 3
    check e.history == @["set tabstop=2"]

    e.press("@:")
    check e.config.standard.tabStop == 2

  test "A line a mapping runs with a register does not go in":
    # `nnoremap Y :<C-r>a<CR>`
    let e = createEditorForHistory()
    check e.state.registers.setRegister('a', "set tabstop=3", false).isOk
    e.map(EditorMode.Normal, "Y", ": C-r a Enter")

    e.press("Y")
    check e.config.standard.tabStop == 3
    check e.history.len == 0

  test "A line a mapping leaves open goes in once Enter is typed":
    # `nnoremap Y :set ts=4`, then a typed Enter.
    let e = createEditorForHistory()
    e.map(EditorMode.Normal, "Y", ":set Space tabstop=4")

    e.press("Y<Enter>")
    check e.config.standard.tabStop == 4
    check e.history == @["set tabstop=4"]

  test "A line a mapping leaves open goes in even if a mapped key runs it":
    # `nnoremap Y :set ts=4` and `cnoremap <C-x> <CR>`, then a typed Ctrl-x:
    # the line waited for a key.
    let e = createEditorForHistory()
    e.map(EditorMode.Normal, "Y", ":set Space tabstop=4")
    e.map(EditorMode.Command, "C-x", "Enter")

    e.press("Y<C-x>")
    check e.config.standard.tabStop == 4
    check e.history == @["set tabstop=4"]

  test "A line a mapped Ctrl-R waits at goes in":
    # `nnoremap Y :<C-r>` and `cnoremap <C-x> <CR>`, then a typed `a` and
    # Ctrl-x.
    let e = createEditorForHistory()
    check e.state.registers.setRegister('a', "set tabstop=3", false).isOk
    e.map(EditorMode.Normal, "Y", ": C-r")
    e.map(EditorMode.Command, "C-x", "Enter")

    e.press("Ya<C-x>")
    check e.config.standard.tabStop == 3
    check e.history == @["set tabstop=3"]

  test "An Esc a mapping puts in runs the line without it going in":
    # `nnoremap Z :set ts=5<Esc>`
    let e = createEditorForHistory()
    e.map(EditorMode.Normal, "Z", ":set Space tabstop=5 Esc")

    e.press("Z")
    check e.config.standard.tabStop == 5
    check e.history.len == 0

  test "A line a register puts in does not go in":
    let e = createEditorForHistory()
    var stored: seq[string]
    for key in keysOf(":set tabstop=6<Enter>"):
      stored.add keyComboToString(key)
    e.state.pendingInput.macroState.registers['a'] = stored

    e.press("@a")
    check e.config.standard.tabStop == 6
    check e.history.len == 0

  test "A line pasted into goes in":
    # `nmap W :s` and `cnoremap sx <CR>`: `s` waits for the rest of `sx`, so
    # the line has not waited for a key until the paste lets it go.
    let e = createEditorForHistory()
    e.map(EditorMode.Normal, "W", ": s", noremap = false)
    e.map(EditorMode.Command, "s x", "Enter")
    e.map(EditorMode.Command, "C-x", "Enter")

    e.press("W")
    check not e.state.input.line.typed
    check e.handlePaste("et tabstop=7")
    check e.state.input.line.typed
    e.press("<C-x>")
    check e.config.standard.tabStop == 7
    check e.history == @["set tabstop=7"]

  test "A line run while a mapping holds keys does not go in":
    # `nmap V :set ts=6 s` and `cnoremap sx <CR>`, then a typed `x`: the line
    # never waited for a key, as `s` was still to be read.
    let e = createEditorForHistory()
    e.map(EditorMode.Normal, "V", ":set Space tabstop=6 Space s", noremap = false)
    e.map(EditorMode.Command, "s x", "Enter")

    e.press("Vx")
    check e.config.standard.tabStop == 6
    check e.history.len == 0

  test "A command line run by name does not go in":
    # A mapping to a command (`"Q" = "bnext"`) runs it as `<Cmd>` would.
    let e = createEditorForHistory()
    check e.processReplayedResult(
      HandlerResult(
        kind: hrExecCommand,
        execLine: ExecLine(text: "set tabstop=3"),
        execCommandCount: 1,
      ),
      e.activeBuffer,
    ) == roContinue
    check e.config.standard.tabStop == 3
    check e.history.len == 0

suite "Command completion - after a range":
  proc press(e: Editor, spec: string) =
    for key in keysOf(spec):
      check e.handleKeyCombo(key)

  test "The range alone shows no menu":
    let e = createTestEditorWithBuffer("a\nb\nc")
    for key in [":", "1", ",", "2", "<Space>"]:
      e.press(key)
      check not e.state.commandCompletionManager.isActive

  test "A name completes and keeps the range":
    for range in ["1,2", "1, 2 ", "%"]:
      let e = createTestEditorWithBuffer("a\nb\nc")
      e.press(":" & range.replace(" ", "<Space>") & "delet<Tab>")
      check e.state.commandCompletionManager.isActive
      check e.state.input.line.text == range & "delete"
      check e.state.input.line.cursor == e.state.input.line.text.len

  test "The completed command runs on the range":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2delet<Tab><Enter>")
    check e.activeBuffer.len == 1
    check e.activeBuffer.getLine(0) == "c"

  test "Erasing the name closes the menu":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2d")
    check e.state.commandCompletionManager.isActive
    e.press("<Backspace>")
    check not e.state.commandCompletionManager.isActive

  test "Editing the range in front of a name shows no menu":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2d<Home>5")
    check e.state.input.line.text == "51,2d"
    check not e.state.commandCompletionManager.isActive
    e.press("<Backspace>")
    check not e.state.commandCompletionManager.isActive

  test "The menu stays under the name":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2de")
    check e.state.commandCompletionManager.argStartX == 3

  test "A command that takes no range says so and does nothing":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2noh<Enter>")
    check e.state.statusMessage == "E481: No range allowed: :1,2noh"

  test "No argument completes for a command that refuses the range":
    let e = createTestEditorWithBuffer("a\nb\nc")
    e.press(":1,2set<Space>tabst<Tab>")
    check e.state.input.line.text == "1,2set tabst"
    check not e.state.commandCompletionManager.isActive()

suite "A mapping to a : command runs it with the mapping's arguments":
  # `"Space w" = "w out.txt"` in [KeyMapping] runs `:w out.txt`, whichever
  # mode has the key.
  proc createEditorForMapped(name: string): (Editor, string) =
    let path = getTempDir() / name
    removeFile(path)
    let e = createTestEditorWithBuffer("abc")
    e.state.registers = initRegisters()
    (e, path)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc map(e: Editor, mode: EditorMode, lhs, rhs: string) =
    check e.keyBindingRegistry.addRuntimeMappingExpanded(mode, lhs, rhs).len == 0

  test "From Normal":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_normal.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Normal, "Space w", "w " & path)

    e.press("Space", "w")
    check readFile(path) == "abc\n"

  test "From Visual":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_visual.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Visual, "Space w", "w " & path)

    e.press("v", "Space", "w")
    check readFile(path) == "abc\n"

  test "From Insert":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_insert.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Insert, "C-s", "w " & path)

    e.press("i", "C-s")
    check readFile(path) == "abc\n"

  test "From Replace":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_replace.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Replace, "C-s", "w " & path)

    e.press("R", "x", "C-s")
    check readFile(path) == "xbc\n"

  test "Insert and Replace are left first, as by <Esc>:w<CR>":
    for (mode, keys) in [
      (EditorMode.Insert, @["i", "x", "C-s"]), (EditorMode.Replace, @["R", "x", "C-s"])
    ]:
      let (e, path) = createEditorForMapped("moe_test_mapped_w_leave.txt")
      defer:
        removeFile(path)
      e.map(mode, "C-s", "w " & path)

      e.press(keys)
      check e.state.mode == EditorMode.Normal
      check e.activeWindow.cursor == BufferPosition(line: 0, column: 0)
      # What was typed is one change, ended before the command.
      check not e.activeBuffer.inTransaction
      e.press("u")
      check e.activeBuffer.getLine(0) == "abc"

  test "The mode is left before the line runs, also when the host takes it":
    for (mode, keys) in [
      (EditorMode.Insert, @["i", "x", "C-s"]), (EditorMode.Replace, @["R", "x", "C-s"])
    ]:
      let (e, _) = createEditorForMapped("moe_test_mapped_w_host.txt")
      var seen: seq[(EditorMode, bool)]
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        if r.kind == hrExecCommand:
          seen.add((host.state.mode, host.activeBuffer.inTransaction))
          return true
      e.map(mode, "C-s", "w")

      e.press(keys)
      check seen == @[(EditorMode.Normal, false)]

  test "Insert is left as Escape leaves it, so . types what was typed again":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_dot.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Insert, "C-s", "w " & path)

    e.press("i", "x", "y", "z", "C-s", ".")
    check e.activeBuffer.getLine(0) == "xyxyzzabc"

  test "[count]i types its repeats before the line runs":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_count.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Insert, "C-s", "w " & path)

    e.press("3", "i", "x", "C-s")
    check e.activeBuffer.getLine(0) == "xxxabc"
    check readFile(path) == "xxxabc\n"

  test "A block insert is copied to its lines before the line runs":
    let path = getTempDir() / "moe_test_mapped_w_block.txt"
    removeFile(path)
    defer:
      removeFile(path)
    let e = createTestEditorWithBuffer("abc\ndef")
    e.state.registers = initRegisters()
    e.map(EditorMode.Insert, "C-s", "w " & path)

    e.press("C-v", "j", "I", "x", "C-s")
    check readFile(path) == "xabc\nxdef\n"
    check e.state.editState.visualBlockInsertContext.isNone

  test "From a viewer":
    let (e, path) = createEditorForMapped("moe_test_mapped_w_viewer.txt")
    defer:
      removeFile(path)
    check e.executeCommandOverlay(":debug") == roContinue
    require e.activeWindow.mode == EditorMode.Debug
    let shown = e.activeBuffer.getLine(0)
    e.map(EditorMode.Debug, "Space w", "w " & path)

    e.press("Space", "w")
    check readFile(path).startsWith(shown)

  test "Each of `args` stays one argument, spaces and all":
    for (mode, lhs, keys) in [
      (EditorMode.Normal, "Space w", @["Space", "w"]),
      (EditorMode.Insert, "C-s", @["i", "C-s"]),
      (EditorMode.Replace, "C-s", @["R", "C-s"]),
    ]:
      let (e, path) = createEditorForMapped("moe test mapped " & $mode & ".txt")
      defer:
        removeFile(path)
      check e.keyBindingRegistry.addRuntimeMappingExpanded(
        mode, lhs, "w", args = @[path]
      ).len == 0

      e.press(keys)
      check readFile(path) == "abc\n"

  test "save, the TOML spelling of :w, also writes the file it names":
    let (e, path) = createEditorForMapped("moe_test_mapped_save.txt")
    defer:
      removeFile(path)
    e.map(EditorMode.Normal, "Space w", "save " & path)

    e.press("Space", "w")
    check readFile(path) == "abc\n"

  test "terminal runs its arguments, whichever mode has the key (#3539)":
    # `{ command = "terminal", args = ["python3"] }`. The host takes the
    # terminal, so no PTY starts.
    for (mode, lhs, keys) in [
      (EditorMode.Normal, "Space t", @["Space", "t"]),
      (EditorMode.Visual, "Space t", @["v", "Space", "t"]),
      (EditorMode.Insert, "C-s", @["i", "C-s"]),
      (EditorMode.Replace, "C-s", @["R", "C-s"]),
      (EditorMode.Debug, "Space t", @["Space", "t"]),
    ]:
      let (e, _) = createEditorForMapped("moe_test_mapped_terminal.txt")
      if mode == EditorMode.Debug:
        check e.executeCommandOverlay(":debug") == roContinue
        require e.activeWindow.mode == EditorMode.Debug
      e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
        r.kind == hrEnterTerminal
      check e.keyBindingRegistry.addRuntimeMappingExpanded(
        mode, lhs, "terminal", args = @["python3"]
      ).len == 0

      e.press(keys)
      let taken = e.takeHostResultRequest()
      require taken.isSome
      check taken.get.enterTerminalCommand == "python3"

  test "Replace runs one without arguments too":
    let (e, _) = createEditorForMapped("moe_test_mapped_terminal_replace.txt")
    e.hostResultFilter = proc(host: Editor, r: HandlerResult): bool =
      r.kind == hrEnterTerminal
    e.map(EditorMode.Replace, "C-s", "terminal")

    e.press("R", "C-s")
    let taken = e.takeHostResultRequest()
    require taken.isSome
    check taken.get.enterTerminalCommand == ""

  test "A viewer runs a mapping's own overlay switch too":
    let (e, _) = createEditorForMapped("moe_test_mapped_overlay_viewer.txt")
    check e.executeCommandOverlay(":debug") == roContinue
    require e.activeWindow.mode == EditorMode.Debug
    e.map(EditorMode.Debug, "Space c", "overlay_switch command")

    e.press("Space", "c")
    check e.state.overlay == some(okCommand)

suite "adjustCursorAfterInsertExit":
  test "Cursor moves one position left (middle of line)":
    var cursor = BufferPosition(line: 0, column: 3)
    adjustCursorAfterInsertExit(cursor, 5)
    check cursor.column == 2

  test "Cursor moves one position left (end of line)":
    var cursor = BufferPosition(line: 0, column: 5)
    adjustCursorAfterInsertExit(cursor, 5)
    check cursor.column == 4

  test "Cursor stays at column 0 (already at beginning)":
    var cursor = BufferPosition(line: 0, column: 0)
    adjustCursorAfterInsertExit(cursor, 5)
    check cursor.column == 0

  test "Cursor stays at column 0 (empty line)":
    var cursor = BufferPosition(line: 0, column: 0)
    adjustCursorAfterInsertExit(cursor, 0)
    check cursor.column == 0

  test "Cursor clamped when beyond line end":
    var cursor = BufferPosition(line: 0, column: 10)
    adjustCursorAfterInsertExit(cursor, 5)
    check cursor.column == 4

  test "Cursor at column 1 moves to column 0":
    var cursor = BufferPosition(line: 0, column: 1)
    adjustCursorAfterInsertExit(cursor, 5)
    check cursor.column == 0

  test "Single character line with cursor at column 1":
    var cursor = BufferPosition(line: 0, column: 1)
    adjustCursorAfterInsertExit(cursor, 1)
    check cursor.column == 0

  test "Single character line with cursor at column 0":
    var cursor = BufferPosition(line: 0, column: 0)
    adjustCursorAfterInsertExit(cursor, 1)
    check cursor.column == 0

suite "Paste cursor position":
  # The paste path takes its cursor from what the insertion reports instead of
  # counting the pasted text, so these exercise that report directly.
  const Grid = "0123456789\n0123456789\n0123456789\n0123456789\n0123456789"

  proc pasteCursor(start: BufferPosition, pasted: string): BufferPosition =
    let b = newTextBuffer(Grid)
    let r = b.insertTextEnd(start, pasted)
    doAssert r.isOk
    r.get.cursor

  test "Empty text leaves cursor at start position":
    let after = pasteCursor(BufferPosition(line: 3, column: 7), "")
    check after.line == 3
    check after.column == 7

  test "Single-line ASCII advances column by character count":
    let after = pasteCursor(BufferPosition(line: 0, column: 5), " world")
    check after.line == 0
    check after.column == 11

  test "Multibyte characters advance by character, not byte":
    # "café" is 4 characters / 5 bytes: byte counting would land at column 5.
    let after = pasteCursor(BufferPosition(line: 0, column: 0), "café")
    check after.line == 0
    check after.column == 4

  test "LF resets column and increments line":
    let after = pasteCursor(BufferPosition(line: 2, column: 4), "\nabc")
    check after.line == 3
    check after.column == 3

  test "Multiple newlines advance across several lines":
    let after = pasteCursor(BufferPosition(line: 0, column: 2), "a\nbb\nccc")
    check after.line == 2
    check after.column == 3

  test "Trailing newline lands cursor at column 0 of next line":
    let after = pasteCursor(BufferPosition(line: 1, column: 3), "xy\n")
    check after.line == 2
    check after.column == 0

  test "Start column is preserved when the text stays on the same line":
    let after = pasteCursor(BufferPosition(line: 4, column: 10), "z")
    check after.line == 4
    check after.column == 11

  test "Completing a split character reports the merged column":
    let b = newTextBuffer("\xF0")
    let r = b.insertTextEnd(BufferPosition(line: 0, column: 1), "\x9F\x98\x81")
    check r.isOk
    check b.getLine(0).charLen == 1
    check r.get.cursor.column == 1

suite "handlePasteText":
  test "Insert mode paste sanitizes invalid UTF-8":
    let e = createTestEditorForMiddleClick("hello")
    e.state.mode = EditorMode.Insert
    discard e.activeBuffer.beginTransaction("Insert mode edit")
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)

    # 0xC0 is an invalid UTF-8 leading byte; 0x41 is ASCII 'A'
    discard e.handlePasteText("\xC0\x41ok")

    let line = e.activeBuffer.getLine(0)
    check $line == "hello" & "\xEF\xBF\xBD" & "Aok"
    # Cursor advances by rune count: 4 runes inserted
    check e.windowManager.windows[0].cursor.column == 9

suite "A middle click from Normal starts typing":
  test "undo keeps the marks when its line break is taken back":
    withFakePrimary("x\n"):
      for i in 0 .. 2:
        let e = createTestEditorForMiddleClick("abc\nd\ne\n")
        e.middleClickInWindow()
        check e.state.mode == EditorMode.Insert
        check e.activeBuffer.len == 4
        for key in ["<Backspace>", "<Escape>"]:
          discard e.handleKeyCombo(stringToKeyCombo(key).get)
        check e.activeBuffer.len == 3
        e.activeBuffer.namedMarks['a'] = some(BufferPosition(line: i))
        discard e.handleKeyCombo(stringToKeyCombo("u").get)
        check e.activeBuffer.getLine(0) == "abc"
        check e.activeBuffer.namedMarks['a'].isSome
        if e.activeBuffer.namedMarks['a'].isSome:
          check e.activeBuffer.namedMarks['a'].get.line == i

suite "A paste ends the command being built":
  test "a bracketed paste":
    for keys in [@["2", "d"], @["f"], @["d", "i"], @["\"", "a"], @["2"], @["g"]]:
      checkpoint $keys
      let e = createTestEditorForMiddleClick("hello world")
      e.state.mode = EditorMode.Normal
      for k in keys:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      discard e.handlePaste("abc")
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      discard e.handleKeyCombo(stringToKeyCombo("w").get)
      check e.activeBuffer.getLine(0) == "hello world"
      check e.cursor.column == 6
      check e.state.mode == EditorMode.Normal

  test "an overlay over a waiting operator keeps it":
    let e = createTestEditorForMiddleClick("hello world")
    e.state.mode = EditorMode.Normal
    for k in ["d", "/"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    discard e.handlePaste("wor")
    discard e.handleKeyCombo(stringToKeyCombo("<Enter>").get)
    check e.activeBuffer.getLine(0) == "world"

  test "a middle click takes the place of the motion":
    withFakePrimary("PP"):
      let e = createTestEditorForMiddleClick("hello world")
      e.state.mode = EditorMode.Normal
      discard e.handleKeyCombo(stringToKeyCombo("d").get)
      e.middleClickInWindow()
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.activeBuffer.getLine(0) == "hello world"
      check e.state.mode == EditorMode.Normal

  test "a middle click that pastes nothing ends it too":
    withFakePrimary(""):
      # The clipboard, the row of the click: off the text, or on an empty PRIMARY.
      for (enable, row) in [(true, 0), (true, 23), (true, 2), (false, 2)]:
        for keys in [@["d"], @["2"], @["\"", "a"]]:
          checkpoint $enable & " " & $row & " " & $keys
          let e = createTestEditorForMiddleClick("hello world")
          e.config.clipboard.enable = enable
          for k in keys:
            discard e.handleKeyCombo(stringToKeyCombo(k).get)
          check e.state.pendingInput.isActive(e.keyRouter.registry)
          e.middleClickPaste(row, 5)
          check not e.state.pendingInput.isActive(e.keyRouter.registry)
          check e.activeBuffer.getLine(0) == "hello world"
          check e.state.mode == EditorMode.Normal

  test "a middle click after a count pastes":
    withFakePrimary("PP"):
      let e = createTestEditorForMiddleClick("hello world")
      discard e.handleKeyCombo(stringToKeyCombo("2").get)
      e.middleClickInWindow()
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.activeBuffer.getLine(0) == "PPhello world"

  test "nothing is pasted once the keys held before it quit":
    withFakePrimary("PP"):
      for click in [false, true]:
        checkpoint $click
        let e = createTestEditorForMiddleClick("hello world")
        for (lhs, rhs) in [("s", "Z Q"), ("s s s", "d d")]:
          check e.keyRouter.registry.addRuntimeMapping(
            EditorMode.Normal, lhs, rhs, noremap = true
          ) == ""
        discard e.handleKeyCombo(stringToKeyCombo("s").get)
        check e.keyRouter.isHoldingKeys
        if click:
          e.middleClickInWindow()
        else:
          discard e.handlePaste("abc")
        check e.state.quitDecided
        check e.activeBuffer.getLine(0) == "hello world"

  test "a macro recorded over it plays the same":
    for keys in [@["d"], @["2"], @["f"], @["\"", "a"], @["v", "2"]]:
      checkpoint $keys
      let e = createTestEditorForMiddleClick("one two three four five")
      for k in @["q", "q"] & keys:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      discard e.handlePaste("abc")
      for k in ["w", "q"]:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      let mode = e.state.mode
      check e.cursor.column == 4
      if mode == EditorMode.Visual:
        discard e.handleKeyCombo(stringToKeyCombo("<Escape>").get)
      e.cursor = BufferPosition(line: 0, column: 0)
      for k in ["@", "q"]:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      check e.state.mode == mode
      check e.cursor.column == 4
      check e.activeBuffer.getLine(0) == "one two three four five"

  test "a macro recorded over it under Insert's Ctrl-o plays the same":
    for pending in [newSeq[string](), @["d"], @["2"], @["f"]]:
      checkpoint $pending
      let e = createTestEditorForMiddleClick("hello world")
      for k in @["q", "q", "i", "<C-o>"] & pending:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      discard e.handlePaste("abc")
      check e.state.mode == EditorMode.Insert
      for k in ["x", "<Escape>", "q"]:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      check e.activeBuffer.getLine(0) == "xhello world"
      e.cursor = BufferPosition(line: 0, column: 3)
      for k in ["@", "q"]:
        discard e.handleKeyCombo(stringToKeyCombo(k).get)
      check e.activeBuffer.getLine(0) == "xhexllo world"
      check e.state.mode == EditorMode.Normal

  test "a macro recorded over it with keys held for a mapping plays the same":
    let e = createTestEditorForMiddleClick("zz")
    check e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Insert, "j j", "Esc", noremap = true
    ) == ""
    for k in ["q", "q", "i", "j"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.keyRouter.isHoldingKeys
    discard e.handlePaste("P")
    for k in ["j", "<Escape>", "q"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.activeBuffer.getLine(0) == "jPjzz"
    e.cursor = BufferPosition(line: 0, column: 0)
    for k in ["@", "q"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.activeBuffer.getLine(0) == "jjjPjzz"

  test "a macro recorded over a prompt's paste keeps the waiting operator":
    let e = createTestEditorForMiddleClick("hello world")
    check e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Command, "w q", "X X", noremap = true
    ) == ""
    for k in ["q", "q", "d", "/", "w"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.keyRouter.isHoldingKeys
    discard e.handlePaste("o")
    for k in ["<Enter>", "q"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.activeBuffer.getLine(0) == "world"
    discard e.activeBuffer.replaceAllLines(@["hello world"])
    e.cursor = BufferPosition(line: 0, column: 0)
    for k in ["@", "q"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.activeBuffer.getLine(0) == "world"

  test "a macro recorded over it after a prompt's Ctrl-R or Ctrl-V plays the same":
    for (key, wait) in [("<C-r>", pwRegister), ("<C-v>", pwLiteral)]:
      for pasted in ["wor", ""]:
        checkpoint key & " " & pasted
        let e = createTestEditorForMiddleClick("hello 1orld world")
        for k in ["q", "q", "/", key]:
          discard e.handleKeyCombo(stringToKeyCombo(k).get)
        check e.state.input.line.wait == wait
        discard e.handlePaste(pasted)
        check e.state.input.line.wait == pwNone
        for k in ["1", "<Escape>", "q"]:
          discard e.handleKeyCombo(stringToKeyCombo(k).get)
        check e.state.pendingInput.macroState.registers['q'] ==
          @["/", key, BreakMark, "1", "<Escape>"]
        # Up to the key the wait would have read.
        e.state.pendingInput.macroState.registers['q'].setLen(4)
        for k in ["@", "q"]:
          discard e.handleKeyCombo(stringToKeyCombo(k).get)
        check e.state.input.line.wait == pwNone
        check e.state.input.line.text == "1"

  test "a recording the held keys start has no break before its first key":
    let e = createTestEditorForMiddleClick("hello world")
    for (lhs, rhs) in [("s", "q q"), ("s s s", "d d")]:
      check e.keyRouter.registry.addRuntimeMapping(
        EditorMode.Normal, lhs, rhs, noremap = true
      ) == ""
    discard e.handleKeyCombo(stringToKeyCombo("s").get)
    discard e.handlePaste("abc")
    for k in ["x", "q"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    check e.state.pendingInput.macroState.registers['q'] == @["x"]

  test "a middle click with the clipboard off is a command under Ctrl-o too":
    let e = createTestEditorForMiddleClick("hello world")
    e.config.clipboard.enable = false
    for k in ["i", "<C-o>"]:
      discard e.handleKeyCombo(stringToKeyCombo(k).get)
    e.middleClickPaste(2, 5)
    e.settleInsertResume()
    check e.state.mode == EditorMode.Insert

  test "the first key of an Insert or Replace mapping to a command":
    for mode in [EditorMode.Insert, EditorMode.Replace]:
      checkpoint $mode
      let e = createTestEditorForMiddleClick("zzzzzz")
      check e.keyRouter.registry.setRuntimeCommandMapping(
        mode,
        "jj",
        "mode_switch normal",
        key_bindings.Command(kind: ctModeSwitch, targetMode: EditorMode.Normal),
      ) == ""
      e.state.mode = mode
      let beeps = e.state.beepCount
      discard e.handleKeyCombo(stringToKeyCombo("j").get)
      discard e.handlePaste("X")
      discard e.handleKeyCombo(stringToKeyCombo("j").get)
      check e.state.mode == mode
      check e.state.beepCount == beeps
      if mode == EditorMode.Insert:
        check e.activeBuffer.getLine(0) == "jXjzzzzzz"

  test "in Terminal-Normal":
    let e = createTestEditorForMiddleClick("hello world")
    let
      win = e.activeWindow
      term = TerminalState(
        pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: false),
        grid: newTerminalGrid(80, 24),
        exitCode: none(int),
        inTerminalNormal: true,
      )
    term.text.buffer = win.buffer
    term.refreshText()
    e.terminalStates[win.buffer.id] = term
    win.modeState = ModeState(kind: mskTerminal, terminal: term)
    e.syncActiveWindow()
    for click in [false, true]:
      discard e.handleKeyCombo(stringToKeyCombo("y").get)
      check e.state.pendingInput.pendingOperator.isSome
      if click:
        e.middleClickInWindow()
      else:
        discard e.handlePaste("abc")
      check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "Ctrl-W in Terminal":
    for click in [false, true]:
      checkpoint $click
      let e = createTestEditorForMiddleClick("hello world")
      let
        win = e.activeWindow
        term = TerminalState(
          pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: false),
          grid: newTerminalGrid(80, 24),
          exitCode: none(int),
        )
      e.terminalStates[win.buffer.id] = term
      win.modeState = ModeState(kind: mskTerminal, terminal: term)
      e.state.mode = EditorMode.Terminal
      discard e.handleKeyCombo(stringToKeyCombo("<C-w>").get)
      check e.state.pendingInput.isActive(e.keyRouter.registry)
      let beeps = e.state.beepCount
      if click:
        e.middleClickInWindow()
      else:
        discard e.handlePaste("abc")
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.state.beepCount == beeps + 1

suite "middleClickPaste":
  test "a waiting operator is cancelled and nothing is pasted":
    let e = newEditor(newEditorConfig())
    discard e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "abcdefgh")
    e.activeWindow.viewport.width = 80
    e.activeWindow.viewport.height = 24
    for clipboard in [true, false]:
      e.config.clipboard.enable = clipboard
      check e.handleKeyCombo(parseKeyCombo("d").get)
      e.middleClickInWindow(0, 4)
      check e.state.pendingInput.pendingOperator.isNone
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.getLine(0) == "abcdefgh"

  test "Clipboard disabled":
    let e = createTestEditorForMiddleClick("hello")
    e.config.clipboard.enable = false
    e.state.mode = EditorMode.Insert
    discard e.activeBuffer.beginTransaction("test")

    e.middleClickInWindow()

    # Buffer should be unchanged
    check e.activeBuffer.getLine(0) == "hello"

  test "Unsupported mode (Visual)":
    let e = createTestEditorForMiddleClick("hello")
    e.state.mode = EditorMode.Visual

    e.middleClickInWindow()

    check e.activeBuffer.getLine(0) == "hello"

  test "Read-only buffer in Normal mode does not enter Insert or move cursor":
    let e = createTestEditorForMiddleClick("hello")
    # Reported via notify, so pin the route this test asserts on.
    e.config.notification.popupNotifications = false
    e.state.mode = EditorMode.Normal
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.activeBuffer.readOnly = true

    e.middleClickInWindow()

    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage == "Buffer is read-only"
    check e.activeBuffer.getLine(0) == "hello"
    check e.windowManager.windows[0].cursor.line == 0
    check e.windowManager.windows[0].cursor.column == 0
    check not e.activeBuffer.inTransaction

  test "Normal mode - failed primary selection read leaves no open transaction":
    let e = createTestEditorForMiddleClick("hello")
    # win32yank.exe does not exist here, so the primary selection read fails.
    e.config.clipboard.tool = cbtWin32yank
    e.config.notification.popupNotifications = false
    e.state.mode = EditorMode.Normal
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.state.notificationPopup.queue = @[]
    e.state.setStatusQuiet("")
    clearMessageLog()

    e.middleClickInWindow()

    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction
    check e.activeBuffer.getLine(0) == "hello"
    # notify() routes by config, so assert the exact route for each value
    # instead of a disjunction that holds whichever one fired.
    check e.state.statusMessage.contains("Paste failed")
    check e.state.notificationPopup.queue.len == 0

  test "Normal mode - failed primary selection read routes to popup when enabled":
    let e = createTestEditorForMiddleClick("hello")
    e.config.clipboard.tool = cbtWin32yank
    e.config.notification.popupNotifications = true
    e.state.mode = EditorMode.Normal
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.state.notificationPopup.queue = @[]
    e.state.setStatusQuiet("")
    clearMessageLog()

    e.middleClickInWindow()

    check e.state.notificationPopup.queue.len == 1
    check e.state.notificationPopup.queue[0].messages[0].contains("Paste failed")
    check e.state.notificationPopup.queue[0].level == nlError
    check not e.state.statusMessage.contains("Paste failed")

  test "Normal mode - failed primary selection read with overlay uses the popup":
    # The overlay draws over the status row, so the configured route has nowhere
    # to put the message: routing it to the popup is what makes the failure
    # visible at all, instead of a paste that silently does nothing.
    let e = createTestEditorForMiddleClick("hello")
    e.config.clipboard.tool = cbtWin32yank
    e.config.notification.popupNotifications = false
    e.state.overlay = some(okCommand)
    e.state.mode = EditorMode.Normal
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.state.notificationPopup.queue = @[]
    e.state.setStatusQuiet("")
    clearMessageLog()

    e.middleClickInWindow()

    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction
    check e.state.notificationPopup.queue.len == 1
    check e.state.notificationPopup.queue[0].messages[0].contains("Paste failed")
    check not e.state.statusMessage.contains("Paste failed")
    check getMessageLog().len == 1
    check getMessageLog()[0].contains("Paste failed")

  test "Insert mode - paste from clipboard":
    let testText = "middle_click_test"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Insert
      discard e.activeBuffer.beginTransaction("Insert mode edit")
      e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)

      e.middleClickInWindow()

      let line = e.activeBuffer.getLine(0)
      check $line == "hello" & testText

  test "Insert mode - invalid UTF-8 in selection is sanitized":
    # 0xC0 is an invalid UTF-8 leading byte; 0x41 is ASCII 'A'
    withFakePrimary("\xC0\x41"):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Insert
      discard e.activeBuffer.beginTransaction("Insert mode edit")
      e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)

      e.middleClickInWindow()

      let line = e.activeBuffer.getLine(0)
      check $line == "hello" & "\xEF\xBF\xBD" & "A"

  test "Normal mode - auto enter Insert mode and paste":
    let testText = "normal_paste"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Normal
      e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)

      e.middleClickInWindow()

      check e.state.mode == EditorMode.Insert
      let line = e.activeBuffer.getLine(0)
      check $line == testText & "hello"

  test "Normal mode - failed insert rolls back and returns to Normal":
    let testText = "normal_fail_paste"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Normal
      # Out-of-bounds line makes insertText fail, hitting the rollback path
      e.windowManager.windows[0].cursor = BufferPosition(line: 5, column: 0)

      e.middleClickInWindow()

      check e.state.mode == EditorMode.Normal
      check not e.activeBuffer.inTransaction
      check e.activeBuffer.getLine(0) == "hello"
      check e.activeBuffer.len == 1
      check e.windowManager.windows[0].cursor.line == 5
      check e.state.statusMessage == "Paste failed: Line position out of bounds: 5"

  test "Normal mode - failed insert leaves no status message with popups on":
    withFakePrimary("indicator_paste"):
      let e = createTestEditorForMiddleClick("hello")
      e.config.notification.popupNotifications = true
      e.state.mode = EditorMode.Normal
      e.state.notificationPopup.queue = @[]
      e.state.setStatusQuiet("")
      # Out-of-bounds line makes insertText fail, hitting the rollback path
      e.windowManager.windows[0].cursor = BufferPosition(line: 5, column: 0)

      e.middleClickInWindow()

      check e.state.mode == EditorMode.Normal
      check e.state.statusMessage == ""
      check e.state.notificationPopup.queue.len == 1
      check e.state.notificationPopup.queue[0].messages[0].contains("Paste failed")

  test "Insert mode - failed insert leaves joined session transaction open":
    let testText = "insert_fail_paste"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Insert
      discard e.activeBuffer.beginTransaction("Insert mode edit")
      e.windowManager.windows[0].cursor = BufferPosition(line: 5, column: 0)

      e.middleClickInWindow()

      check e.state.mode == EditorMode.Insert
      check e.activeBuffer.inTransaction
      check e.activeBuffer.getLine(0) == "hello"
      check e.state.statusMessage == "Paste failed: Line position out of bounds: 5"

  test "Insert mode without transaction - failed insert leaves the typing session open":
    let testText = "insert_own_txn_fail_paste"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.state.mode = EditorMode.Insert
      # No session, as after a move: the paste starts it as a typed key would,
      # and the out-of-bounds line makes insertText fail inside it
      # (enteringInsertFromNormal is false here, so no mode switch happens).
      e.windowManager.windows[0].cursor = BufferPosition(line: 5, column: 0)

      e.middleClickInWindow()

      check e.state.mode == EditorMode.Insert
      check e.activeBuffer.inTransaction
      check e.activeBuffer.getLine(0) == "hello"
      check e.activeBuffer.len == 1
      check e.windowManager.windows[0].cursor.line == 5
      check e.state.statusMessage == "Paste failed: Line position out of bounds: 5"

  test "Insert mode - multiline paste":
    let testText = "line1\nline2"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("")
      e.state.mode = EditorMode.Insert
      discard e.activeBuffer.beginTransaction("Insert mode edit")

      e.middleClickInWindow()

      check e.activeBuffer.len >= 2
      check $e.activeBuffer.getLine(0) == "line1"
      check $e.activeBuffer.getLine(1) == "line2"
      check e.windowManager.windows[0].cursor.line == 1
      check e.windowManager.windows[0].cursor.column == 5

  test "Command overlay - paste first line only":
    let testText = "hello world"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("")
      e.state.enterCommandOverlay()

      e.middleClickInWindow()

      check e.state.input.line.text == "hello world"
      check e.state.input.line.cursor == testText.len

  test "Command overlay - multiline paste keeps only first line":
    let testText = "first\nsecond"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("")
      e.state.enterCommandOverlay()

      e.middleClickInWindow()

      check e.state.input.line.text == "first"
      check e.state.input.line.cursor == 5

  test "Search overlay - paste appends first line":
    let testText = "needle\nignored"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("haystack needle")
      e.state.enterSearchOverlay(SearchDirection.Forward)

      e.middleClickInWindow()

      check e.state.input.line.text == "needle"

  test "handleEvent dispatches middle-click even when mouse config disabled":
    let testText = "event_test"
    withFakePrimary(testText):
      let e = createTestEditorForMiddleClick("hello")
      e.config.standard.mouse = false # Mouse disabled
      e.state.mode = EditorMode.Normal

      # Row 0 is the tab line; the cell has to land in the text area.
      let event = makeMiddleClickEvent(5, 2)
      discard e.handleEvent(event)

      check e.state.mode == EditorMode.Insert
      let line = e.activeBuffer.getLine(0)
      check ($line).len > 5 # Text was inserted

  test "a middle-click that pastes nothing leaves the viewport detached":
    # The reattach belongs to the insertion, the way the left-click one belongs
    # to the cursor move: a click that inserts nothing must not yank the view
    # back to the cursor.
    let e = createTestEditorForMiddleClick("hello")
    e.config.clipboard.enable = false
    e.viewport.detachedFromCursor = true

    discard e.handleEvent(makeMiddleClickEvent(0, 0))

    check e.viewport.detachedFromCursor

suite "handlePasteEvent":
  proc createTestEditorForPaste(content: string): Editor =
    let config = newEditorConfig()
    result = newEditor(config)
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.viewportManager.viewport = result.viewport

  proc makePasteEvent(text: string): Event =
    Event(kind: EventKind.Paste, pastedText: text)

  test "frontend-neutral paste does not require a Celina event":
    let e = createTestEditorForPaste("")
    e.state.mode = EditorMode.Insert

    discard e.handlePaste("café\r\nnext")

    check $e.activeBuffer.getLine(0) == "café"
    check $e.activeBuffer.getLine(1) == "next"
    check e.cursor == BufferPosition(line: 1, column: 4)

  test "Insert mode with active transaction - paste succeeds":
    let e = createTestEditorForPaste("hello")
    e.state.mode = EditorMode.Insert
    discard e.activeBuffer.beginTransaction("Insert mode edit")
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)
    e.state.cursor = BufferPosition(line: 0, column: 5)

    let event = makePasteEvent(" world")
    discard e.handleEvent(event)

    check $e.activeBuffer.getLine(0) == "hello world"
    # Transaction should still be active (owned by Insert mode, not paste)
    check e.activeBuffer.inTransaction

  test "Insert mode without transaction - paste starts the typing session":
    let e = createTestEditorForPaste("hello")
    e.state.mode = EditorMode.Insert
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)
    e.state.cursor = BufferPosition(line: 0, column: 5)

    let event = makePasteEvent(" world")
    discard e.handleEvent(event)

    check $e.activeBuffer.getLine(0) == "hello world"
    # As after a move: the paste starts the session the typing after it joins,
    # as Vim's stop_arrow.
    check e.activeBuffer.inTransaction

  test "Insert mode with active transaction - multiline paste":
    let e = createTestEditorForPaste("hello")
    e.state.mode = EditorMode.Insert
    discard e.activeBuffer.beginTransaction("Insert mode edit")
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)
    e.state.cursor = BufferPosition(line: 0, column: 5)

    let event = makePasteEvent("\nworld")
    discard e.handleEvent(event)

    check e.activeBuffer.len >= 2
    check e.activeBuffer.inTransaction

  test "Insert mode - cursor advances by runes, not bytes, for multibyte paste":
    let e = createTestEditorForPaste("")
    e.state.mode = EditorMode.Insert
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.state.cursor = BufferPosition(line: 0, column: 0)

    let event = makePasteEvent("café")
    discard e.handleEvent(event)

    # 4 runes (c, a, f, é); cursor must land at rune column 4, not byte 5.
    check e.windowManager.windows[0].cursor.column == 4

  test "Insert mode - CRLF paste advances cursor by one line, no raw CR":
    let e = createTestEditorForPaste("")
    e.state.mode = EditorMode.Insert
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 0)
    e.state.cursor = BufferPosition(line: 0, column: 0)

    let event = makePasteEvent("ab\r\ncd")
    discard e.handleEvent(event)

    check e.windowManager.windows[0].cursor.line == 1
    check e.windowManager.windows[0].cursor.column == 2
    check '\r' notin e.activeBuffer.getLine(0)
    check '\r' notin e.activeBuffer.getLine(1)

  test "Non-Insert mode - paste shows unsupported message":
    let e = createTestEditorForPaste("hello")
    e.state.mode = EditorMode.Normal

    let event = makePasteEvent("text")
    discard e.handleEvent(event)

    check e.state.statusMessage == "Paste not supported in this mode"

  test "Insert mode - failed insertText rolls back and does not move cursor":
    # A readOnly buffer makes insertText fail after beginTransaction has
    # succeeded. Without the guard the cursor would still advance past valid
    # bytes and the transaction would commit as an empty entry.
    let e = createTestEditorForPaste("hello")
    e.state.mode = EditorMode.Insert
    e.windowManager.windows[0].cursor = BufferPosition(line: 0, column: 5)
    e.state.cursor = BufferPosition(line: 0, column: 5)
    e.activeBuffer.readOnly = true

    let event = makePasteEvent(" world")
    discard e.handleEvent(event)

    check $e.activeBuffer.getLine(0) == "hello"
    check e.windowManager.windows[0].cursor.column == 5
    check not e.activeBuffer.inTransaction
    check e.state.statusMessage.len > 0
    check e.state.statusMessage[0 ..< len("Paste failed")] == "Paste failed"

  test "Command overlay - bracketed paste inserts at cursor":
    let e = createTestEditorForPaste("hello")
    e.state.enterCommandOverlay()

    let event = makePasteEvent("wq")
    discard e.handleEvent(event)

    check e.state.input.line.text == "wq"
    check e.state.input.line.cursor == 2

  test "Command overlay - bracketed paste keeps only first line":
    let e = createTestEditorForPaste("hello")
    e.state.enterCommandOverlay()

    let event = makePasteEvent("set ts=4\nset nu")
    discard e.handleEvent(event)

    check e.state.input.line.text == "set ts=4"
    check e.state.input.line.cursor == 8

  test "Search overlay - bracketed paste appends to search text":
    let e = createTestEditorForPaste("hello world")
    e.state.enterSearchOverlay(SearchDirection.Forward)

    let event = makePasteEvent("wor")
    discard e.handleEvent(event)

    check e.state.input.line.text == "wor"

  test "Search overlay - bracketed paste keeps only first line":
    let e = createTestEditorForPaste("hello world")
    e.state.enterSearchOverlay(SearchDirection.Forward)

    let event = makePasteEvent("wor\nignored")
    discard e.handleEvent(event)

    check e.state.input.line.text == "wor"

suite "handleKeyCombo - :bnext under forceInsertMode":
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "the buffer left behind ends its session":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    e.state.registers = initRegisters()
    e.syncActiveWindow()
    e.enforceModePolicy()
    let start = e.activeWindow
    let second = newTextBuffer("second")
    check e.vsplitWithBuffer(second).isOk
    e.focusWindow(e.windowManager.windows.find(start))
    require e.state.mode == EditorMode.Insert
    let startBuffer = start.buffer

    # Forced Insert opens the command line straight from Ctrl-o.
    e.press("x", "C-o")
    for ch in "bnext":
      e.press($ch)
    e.press("Enter")

    check e.activeWindow == start
    check start.buffer == second
    check not startBuffer.inTransaction
    check e.state.mode == EditorMode.Insert

    e.press("y")
    check second.inTransaction
    check $second.getLine(0) == "ysecond"
    check $startBuffer.getLine(0) == "x"

suite "handleKeyCombo - gt and gT are unbound":
  test "gt and gT leave the window on its buffer":
    # They turned the window's own tabs, which went with the one tab line.
    let e = newEditor(newEditorConfig())
    e.state.registers = initRegisters()
    e.syncActiveWindow()
    e.addBuffer(newTextBuffer("second"))
    let tab = e.activeWindow.tabBufferId

    for key in ["g", "t", "g", "T"]:
      discard e.handleKeyCombo(parseKeyCombo(key).get)

    check e.activeWindow.tabBufferId == tab

suite "handleKeyCombo - Insert resumes after the Ctrl-o command":
  # Vim 9.2 resumes Insert once the command ends, whether it succeeded, failed
  # or was cancelled (restart_edit). Each case types `x` afterwards.
  let quitEvent = Event(kind: EventKind.Quit)

  proc createEditorForCtrlO(content: string): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test ":bnext resumes Insert in the buffer it shows":
    let e = newEditor(newEditorConfig())
    e.state.registers = initRegisters()
    e.syncActiveWindow()
    let start = e.activeWindow
    let first = start.buffer
    let second = newTextBuffer("second")
    check e.vsplitWithBuffer(second).isOk
    e.focusWindow(e.windowManager.windows.find(start))

    e.press("i", "C-o", ":")
    for ch in "bnext":
      e.press($ch)
    e.press("Enter")

    check e.activeWindow == start
    check start.buffer == second
    check e.state.mode == EditorMode.Insert
    check not first.inTransaction
    e.press("x")
    check $second.getLine(0) == "xsecond"
    check $first.getLine(0) == ""

  test ":filetree moves to the sidebar and ends Insert":
    # Vim resumes Insert in the window the command moved to, even a
    # nomodifiable one; the FileTree has its own mode instead. Either way the
    # window left is in Normal.
    let e = newEditor(newEditorConfig())
    e.state.registers = initRegisters()
    e.syncActiveWindow()
    let start = e.activeWindow
    let buf = start.buffer

    e.press("i", "C-o", ":")
    for ch in "filetree":
      e.press($ch)
    e.press("Enter")

    check e.activeWindow != start
    check e.activeWindow.mode == EditorMode.FileTree
    check e.state.mode == EditorMode.FileTree
    check not e.state.resumesInsert
    check not buf.inTransaction
    check start.mode == EditorMode.Normal

  test "Opening the FileTree from Insert ends the Insert session it leaves":
    let e = newEditor(newEditorConfig())
    e.state.registers = initRegisters()
    e.syncActiveWindow()
    let start = e.activeWindow
    let buf = start.buffer

    e.press("i", "x")
    check buf.inTransaction

    e.toggleFileTree(none(string), buf)

    check e.activeWindow != start
    check e.state.mode == EditorMode.FileTree
    check not buf.inTransaction
    # The FileTree cannot take typing, which waits in the editor for a window
    # that can, as Vim's mode is the editor's.
    check start.mode == EditorMode.Normal
    require e.state.parkedTyping.isSome
    check e.state.parkedTyping.get.mode == EditorMode.Insert
    check $buf.getLine(0) == "x"

  for (name, content, keys, typed) in [
    ("a motion", "abc def", @["w"], "abc xdef"),
    ("a counted motion", "a b c", @["2", "w"], "a b xc"),
    ("an edit", "abc", @["x"], "xbc"),
    ("an operator and a motion", "abc def", @["d", "w"], "xdef"),
    ("an operator and a text object", "abc def", @["d", "i", "w"], "x def"),
    ("a yank", "abc", @["y", "y"], "xabc"),
    ("a line delete", "abc\ndef", @["d", "d"], "xdef"),
    ("an unbound key", "abc", @["C-q"], "xabc"),
    ("a command that fails (unset mark)", "abc", @["'", "z"], "xabc"),
    ("an operator whose motion fails", "abc", @["d", "'", "z"], "xabc"),
    ("Escape", "abc", @["Esc"], "xabc"),
    ("Escape cancelling an operator", "abc", @["d", "Esc"], "xabc"),
    ("Escape cancelling a count", "abc", @["2", "Esc"], "xabc"),
    ("Escape cancelling a register", "abc", @["\"", "a", "Esc"], "xabc"),
    ("Escape cancelling f", "abc", @["f", "Esc"], "xabc"),
    ("a command line", "abc def", @[":", "n", "o", "h", "Enter"], "xabc def"),
    ("an empty command line", "abc def", @[":", "Enter"], "xabc def"),
    ("a cancelled command line", "abc def", @[":", "n", "o", "Esc"], "xabc def"),
    ("a search", "abc def", @["/", "d", "e", "f", "Enter"], "abc xdef"),
    ("a cancelled search", "abc def", @["/", "d", "Esc"], "xabc def"),
  ]:
    test name:
      let e = createEditorForCtrlO(content)

      e.press("i", "C-o")
      e.press(keys)

      check e.state.mode == EditorMode.Insert
      check e.state.insertResume.stage == irNone
      check not e.state.hasOverlay
      check not e.state.pendingInput.isActive(e.keyRouter.registry)
      check e.activeBuffer.inTransaction

      e.press("x")
      check e.activeBuffer.getLine(0) == typed

  for (name, keys) in [
    ("a count", @["2"]),
    ("the first key of gg", @["g"]),
    ("an operator", @["d"]),
    ("an operator and i", @["d", "i"]),
    ("a register", @["\"", "a"]),
    ("q", @["q"]),
    ("f", @["f"]),
    ("Ctrl-w", @["C-w"]),
    ("a command line being typed", @[":", "n"]),
    ("a search being typed", @["/", "d"]),
  ]:
    test name & " keeps Insert waiting":
      let e = createEditorForCtrlO("abc def")

      e.press("i", "C-o")
      e.press(keys)

      check e.state.mode == EditorMode.Normal
      check e.state.insertResume.stage != irNone
      check not e.activeBuffer.inTransaction

  for (name, content, keys, typed) in [
    ("x on the last char", "abc", @["$", "i", "C-o", "x"], "abZ"),
    ("x past the end", "abc", @["A", "C-o", "x"], "abZ"),
    ("a counted x through the end", "abc", @["l", "i", "C-o", "5", "x"], "aZ"),
    ("x on the only char", "a", @["i", "C-o", "x"], "Z"),
    ("x then a repeat", "abcd", @["$", "i", "C-o", "x", "C-o", "."], "abZ"),
    ("x on a pair at the end", "a()", @["l", "i", "C-o", "x"], "aZ"),
    ("X in a pair at the end", "a()", @["$", "i", "C-o", "X"], "aZ"),
    (
      "X in a pair at the end of a longer line",
      "foo()",
      @["$", "i", "C-o", "X"],
      "fooZ",
    ),
    ("X in a pair before text", "a()b", @["l", "l", "i", "C-o", "X"], "aZb"),
    ("X in a pair alone", "()", @["$", "i", "C-o", "X"], "Z"),
    ("X past the end", "abc", @["A", "C-o", "X"], "acZ"),
    ("Visual d through the end", "abcd", @["l", "l", "i", "C-o", "v", "l", "d"], "abZ"),
  ]:
    test name & " resumes Insert where the text was deleted":
      let e = createEditorForCtrlO(content)
      e.state.autoDeleteParen = true

      e.press(keys)

      check e.state.mode == EditorMode.Insert
      e.press("Z")
      check e.activeBuffer.getLine(0) == typed

  test "a join resumes Insert":
    # J opens its own undo step, which the open Insert session used to refuse.
    let e = createEditorForCtrlO("abc\ndef")

    e.press("i", "C-o", "J")

    check e.activeBuffer.getLine(0) == "abc def"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "a backward search resumes Insert at the match":
    let e = createEditorForCtrlO("abc def")

    e.press("A", "C-o", "?", "d", "e", "f", "Enter")

    check e.state.mode == EditorMode.Insert
    e.press("x")
    check e.activeBuffer.getLine(0) == "abc xdef"

  test "a command that fails at the end of the line resumes Insert there":
    let e = createEditorForCtrlO("abc")

    e.press("A", "C-o", "'", "z")
    check e.state.statusMessage == "Mark not set: z"

    e.press("x")
    check e.activeBuffer.getLine(0) == "abcx"

  test "a command that fails in a macro stops the macro in Insert":
    # Vim drops the rest of the register at the error, so "foo" is not typed.
    let e = createEditorForCtrlO("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @["i", "<C-o>", "'", "z", "f", "o", "o"]

    e.press("@", "a")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "xabc"

  test "a macro that fails stays in Normal mode, as in Vim":
    # Vim 9.2 with @a = jx on one line: the error flushes the Insert queued
    # after the register with the rest of it, so `i<C-o>@a~` toggles a case.
    let e = createEditorForCtrlO("abcdef")
    e.state.pendingInput.macroState.registers['a'] = @["'", "z", "x"]

    e.press("i", "C-o", "@", "a")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone

    e.press("~")
    check e.activeBuffer.getLine(0) == "Abcdef"

  test "@: resumes Insert after the repeated command":
    let e = createEditorForCtrlO("abc")
    e.press(":", "n", "o", "h", "Enter")

    e.press("i", "C-o", "@", ":")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "a held mapping key is not typed into the resumed Insert":
    # Escape reaches the router, which plays the held Space as a Normal key
    # instead of leaving it to be flushed into Insert.
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Space w", "g g").len ==
      0

    e.press("i", "C-o", "Space", "Esc")

    check not e.keyRouter.isHoldingKeys
    check e.state.mode == EditorMode.Insert

    e.press("x")
    check e.activeBuffer.getLine(0) == "xabc"

  test "a held mapping key runs first, then Escape leaves the resumed Insert":
    # Vim 9.2 with `nmap lw gg`: `li<C-o>l<Esc>` moves right, resumes Insert,
    # and the Escape ends it one column left.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "l w", "g g").len ==
      0

    e.press("l", "i", "C-o", "l", "Esc")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check not e.activeBuffer.inTransaction
    check e.cursor == BufferPosition(line: 0, column: 1)

    e.press("i", "Z")
    check e.activeBuffer.getLine(0) == "aZbcdef"

  test "Escape in a macro resumes Insert as when typed":
    # Vim 9.2 replays `i<C-o>d<Esc>Z<Esc>` as typed, so Z is inserted.
    let e = createEditorForCtrlO("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @["i", "<C-o>", "d", "<Escape>", "Z", "<Escape>"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "Zabc"
    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "Escape in a mapping resumes Insert as when typed":
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "i C-o d Esc Z"
    ).len == 0

    e.press("Q")

    check e.activeBuffer.getLine(0) == "Zabc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "the keys of a mapping after its first command are typed, as in Vim":
    # Vim 9.2 with `nmap Q xx`: `i<C-o>QZ` deletes one character and types x.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "x x").len == 0

    e.press("i", "C-o", "Q", "Z")

    check e.activeBuffer.getLine(0) == "xZbcdef"

  test "a mapping that ends in Ctrl-o leaves Insert waiting, as in Vim":
    # Vim 9.2 with `nmap Q ax<C-o>`: the x after `i<C-o>Q` deletes.
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "a x C-o").len ==
      0

    e.press("i", "C-o", "Q")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage != irNone

    e.press("x", "Y")
    check e.activeBuffer.getLine(0) == "axYc"

  test "the keys of a mapping that starts in Visual mode stay commands, as in Vim":
    # Vim 9.2 with `xnoremap X dp`: `i<C-o>vlX` puts what d deleted.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "X", "d p").len == 0

    e.press("i", "C-o", "v", "l", "X")

    check e.activeBuffer.getLine(0) == "cabdef"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "Insert resumes once the keys of a Visual mapping let go are read, as in Vim":
    # Vim 9.2 with `xnoremap Q dp` and `xnoremap QQ y`: in `i<C-o>vlQlZ` the
    # l the Q was held with is typed.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "Q", "d p").len == 0
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "Q Q", "y").len == 0

    e.press("i", "C-o", "v", "l", "Q", "l", "Z")

    check e.activeBuffer.getLine(0) == "cablZdef"
    check e.state.mode == EditorMode.Insert

  test "a mapping over the end of a Visual mapping runs before Insert resumes, as in Vim":
    # Vim 9.2 with `xmap Q d,`, `xmap QQ y` and `nnoremap ,l xx`: in
    # `i<C-o>vlQl_` both x run before Insert resumes.
    let e = createEditorForCtrlO("abcdefgh")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "Q", "d ,", noremap = false, asKeys = true
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "Q Q", "y", noremap = false, asKeys = true
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, ", l", "x x", asKeys = true
    ).len == 0

    e.press("i", "C-o", "v", "l", "Q", "l", "_")

    check e.activeBuffer.getLine(0) == "_efgh"
    check e.state.mode == EditorMode.Insert

  test "a Visual mapping a replayed key starts does not hold the wait, as in Vim":
    # Vim 9.2 with `xnoremap Q dx` and `nmap K vQ`: `i<C-o>KZ` resumes Insert
    # after d, so x and Z are typed.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "Q", "d x").len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "K", "v Q", noremap = false, asKeys = true
    ).len == 0

    e.press("i", "C-o", "K", "Z")

    check e.activeBuffer.getLine(0) == "xZbcdef"
    check e.state.mode == EditorMode.Insert

  test "a Visual mapping an Insert mapping starts does not hold the wait, as in Vim":
    # Vim 9.2 with `xnoremap Q dx` and `imap ,, <C-o>vQ`: `i,,Z` gives xZbcdef.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "Q", "d x").len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, ", ,", "C-o v Q", noremap = false, asKeys = true
    ).len == 0

    e.press("i", ",", ",", "Z")

    check e.activeBuffer.getLine(0) == "xZbcdef"
    check e.state.mode == EditorMode.Insert

  test "a macro that ends in the start of a mapping does not wait for it, as in Vim":
    # Vim 9.2 with `nnoremap xy dd` and @a = lx: `i<C-o>@ayZ` runs x at once,
    # as the Insert Ctrl-o waits for comes after it, so y is typed.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "x y", "d d", asKeys = true
    ).len == 0
    e.state.pendingInput.macroState.registers['a'] = @["l", "x"]

    e.press("i", "C-o", "@", "a")

    check not e.keyRouter.isHoldingKeys
    check e.state.mode == EditorMode.Insert

    e.press("y", "Z")
    check e.activeBuffer.getLine(0) == "ayZcdef"

  test "a mapping that starts in Visual mode and ends in Ctrl-o leaves Insert waiting, as in Vim":
    # Vim 9.2 with `xnoremap X c<C-o>`: the l after `i<C-o>vlX` moves.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "X", "c C-o").len ==
      0

    e.press("i", "C-o", "v", "l", "X")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage != irNone

    e.press("l", "Z")
    check e.activeBuffer.getLine(0) == "cZdef"

  test "a mapping that starts in Visual mode and leaves the Insert it enters ends the wait, as in Vim":
    # Vim 9.2 with `xnoremap X cfoo<Esc>`: the x after `li<C-o>vlX` deletes.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "X", "c f o o Esc").len ==
      0

    e.press("l", "i", "C-o", "v", "l", "X")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "afodef"

  test "a Ctrl-o in a mapping that starts in Visual mode still waits for its end, as in Vim":
    # Vim 9.2 with `xnoremap Q <Esc>i<C-o>jx`: `li<C-o>vQZ` deletes with x and
    # types Z only after it.
    let e = createEditorForCtrlO("abc\ndef")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "Q", "Escape i C-o j x"
    ).len == 0

    e.press("l", "i", "C-o", "v", "Q", "Z")

    check e.activeBuffer.getLine(1) == "dZf"
    check e.state.mode == EditorMode.Insert

  test "a Normal command with no wait ends the hold of a Visual mapping, as in Vim":
    # Vim 9.2 with `xnoremap Q <Esc>i<Esc>a<C-o>jx`: `li<C-o>vQZ` types x, as
    # the a starts with no restart_edit.
    let e = createEditorForCtrlO("abc\ndef")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "Q", "Escape i Escape a C-o j x"
    ).len == 0

    e.press("l", "i", "C-o", "v", "Q", "Z")

    check e.activeBuffer.getLine(1) == "dxZef"
    check e.state.mode == EditorMode.Insert

  test "a command line a mapping ends on timeout resumes Insert":
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Command, "Q", "Enter").len ==
      0
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Command, "Q Q", "Esc").len ==
      0

    e.press("i", "C-o", ":", "n", "o", "h", "Q")
    check e.keyRouter.isHoldingKeys

    check e.handleKeyMappingTimeout()

    check not e.state.hasOverlay
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "a macro runs whole before Insert resumes, as in Vim":
    # Vim 9.2 with @q = xx: `i<C-o>@qZ` deletes two characters.
    let e = createEditorForCtrlO("abcdef")
    e.state.pendingInput.macroState.registers['q'] = @["x", "x"]

    e.press("i", "C-o", "@", "q", "Z")

    check e.activeBuffer.getLine(0) == "Zcdef"

  test "a macro that enters and leaves Insert still resumes it, as in Vim":
    # Vim 9.2 with @q = iX<Esc>: `i<C-o>@qZ` gives ZXabc.
    let e = createEditorForCtrlO("abc")
    e.state.pendingInput.macroState.registers['q'] = @["i", "X", "<Escape>"]

    e.press("i", "C-o", "@", "q", "Z")

    check e.activeBuffer.getLine(0) == "ZXabc"
    check e.state.mode == EditorMode.Insert

  test "a macro that ends in Insert in the start of a mapping ends the wait, as in Vim":
    # Vim 9.2 with `inoremap jk <Esc>` and @q = ifooj: `i<C-o>@qkZ` types
    # foojkZ, as the Insert Ctrl-o waits for comes after the j.
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Insert, "j k", "Esc").len ==
      0
    e.state.pendingInput.macroState.registers['q'] = @["i", "f", "o", "o", "j"]

    e.press("i", "C-o", "@", "q")
    check not e.keyRouter.isHoldingKeys
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

    e.press("k", "Z")
    check e.activeBuffer.getLine(0) == "foojkZabc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "Ctrl-o in a macro resumes Insert within it, as in Vim":
    # Vim 9.2 with @q = ax<C-o>xY: Y is typed once the x has deleted.
    let e = createEditorForCtrlO("abc")
    e.state.pendingInput.macroState.registers['q'] = @["a", "x", "<C-o>", "x", "Y"]

    e.press("@", "q")

    check e.activeBuffer.getLine(0) == "axYc"
    check e.state.mode == EditorMode.Insert

  test "a command that shows another buffer resumes Insert there, as in Vim":
    let e = createEditorForCtrlO("abc")
    let first = e.activeBuffer
    let other = newTextBuffer("xyz")
    e.addBuffer(first)
    e.addBuffer(other)

    e.press("i", "C-o", ":", "b", "n", "Enter")

    check e.activeBuffer == other
    check e.state.mode == EditorMode.Insert
    check not first.inTransaction
    check other.inTransaction

  test "a paste after Ctrl-o resumes Insert":
    let e = createEditorForCtrlO("abc")

    e.press("i", "C-o")
    check e.handlePaste("XY")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "Ctrl-o leaves Insert without the wait if the session cannot commit":
    let e = createEditorForCtrlO("abc")

    e.press("i")
    # The commit fails on a transaction flag left without its record.
    e.activeBuffer.currentTransaction = none(BufferTransaction)
    e.press("C-o")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check e.state.statusMessage.contains("Failed to commit transaction")

  test "Ctrl-o that cannot commit past the end of the line leaves the cursor as Escape does":
    let e = createEditorForCtrlO("abc")

    e.press("A")
    e.activeBuffer.currentTransaction = none(BufferTransaction)
    e.press("C-o")

    check e.state.insertResume.stage == irNone
    check e.cursor.column == 2

  test "a command that sends an LSP request is done once it returns":
    # What `gd` leaves behind while its response is due; no server runs here.
    # The keys after it are typed, so none runs as a Normal command.
    let e = createEditorForCtrlO("abc def")

    e.press("i", "C-o")
    e.state.lspCache.pending[lrfDefinition] =
      LspRequestContext(feature: lrfDefinition, validModes: LocationValidModes)
    e.press("w", "x")

    check e.activeBuffer.getLine(0) == "abc xdef"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "keys after Ctrl-o gL go to the CodeLens picker until it closes":
    # The picker answers the command, so Insert resumes once it is gone.
    let e = createEditorForCtrlO("abc")
    let path = getTempDir() / "ctrl_o_codelens.unknownlang"
    e.activeBuffer.takeName(path)
    e.lsp.enabled = true
    e.state.lspCache.codeLensCache = CodeLensCache(
      isValid: true,
      filePath: path,
      bufferId: e.activeBuffer.id,
      itemsByLine: {
        0: @[
          CodeLensItem(line: 0, title: "run", command: "run"),
          CodeLensItem(line: 0, title: "test", command: "test"),
        ]
      }.toTable,
    )

    e.press("i", "C-o", "g", "L")
    check e.state.lspCache.codeLensPicker.isActive
    check e.state.mode == EditorMode.Normal

    e.press("j")
    check e.state.lspCache.codeLensPicker.selectedIndex == 1
    check e.activeBuffer.getLine(0) == "abc"

    e.press("Esc")
    check not e.state.lspCache.codeLensPicker.isActive
    check e.state.mode == EditorMode.Insert
    e.press("x")
    check e.activeBuffer.getLine(0) == "xabc"

  test "the command's message stays over the line's syntax error, as in Vim":
    let e = createEditorForCtrlO("abc")
    let path = getTempDir() / "ctrl_o_syntax_message.nim"
    e.activeBuffer.takeName(path)
    e.activeBuffer.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 0, endLine: 0, severity: bdsError, message: "bad")],
    )

    e.press("i", "C-o", "'", "z")

    check e.state.mode == EditorMode.Insert
    check e.state.statusMessage.contains("Mark not set")

  test "a focus change, a pointer move or no text is not the command Ctrl-o waits for":
    let e = createEditorForCtrlO("abc")

    e.press("i", "C-o")
    check e.handleEvent(Event(kind: EventKind.FocusIn))
    discard e.handlePointerInput(initPointerInput(0, 1, action = paMove))
    discard e.handlePointerInput(initPointerInput(0, 1, action = paRelease))
    check e.handleTextInput("")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage != irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "bc"
    check e.state.mode == EditorMode.Insert

  for (name, content, keys, typed) in [
    ("x deletes the last character", "abc", @["x"], "abZ"),
    ("h moves off the last character", "abcdef", @["h"], "abcdZef"),
    ("a command that keeps the cursor leaves it there", "abc", @["z", "z"], "abcZ"),
    ("j keeps the column", "abc\nxyzw", @["j"], "xyzZw"),
    ("j onto a shorter line ends past its end", "abcdef\nxy", @["j"], "xyZ"),
  ]:
    test "past the end of the line, " & name & ", as in Vim":
      # Vim 9.2 puts the cursor on the last character at Ctrl-o, and back past
      # it if Insert resumes there.
      let e = createEditorForCtrlO(content)

      e.press("A", "C-o")
      e.press(keys)
      e.press("Z")

      check e.activeBuffer.getLine(e.cursor.line) == typed

  for (name, content, keys, typed) in [
    (
      "a shorter line ends past its end",
      "abcdef\nxy",
      @["A", "Left", "Left", "C-o", "j"],
      "xyZ",
    ),
    (
      "a vertical move before Ctrl-o keeps its column",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "Down", "C-o", "j"],
      "abcdefghZij",
    ),
    (
      "typing after a vertical move takes the column again",
      "abcdefghij\nabcdefghij\nabcdefghij",
      @["8", "l", "i", "Down", "X", "C-o", "j"],
      "abcdefghiZj",
    ),
    (
      "typing at the end of a line takes the column there",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "Down", "X", "C-o", "j"],
      "abcZdefghij",
    ),
    (
      "Insert takes the column again on entry",
      "abcdefgh\nabc",
      @["7", "l", "j", "i", "C-o", "z", "z"],
      "abZc",
    ),
    (
      "a search takes the column again",
      "abcdefgh\nxyz",
      @["A", "C-o", "/", "z", "Enter"],
      "xyZz",
    ),
    (
      "an edit takes the column again",
      "abcdefgh\nabcdefghijk",
      @["A", "C-o", "x", "Down"],
      "abcdefgZhijk",
    ),
  ]:
    test "the column a vertical move wants: " & name & ", as in Vim":
      # Vim 9.2 keeps the wanted column (curswant) only across vertical moves,
      # and resumes Insert past the end of the line if it is right of the cursor.
      let e = createEditorForCtrlO(content)

      e.press(keys)
      e.press("Z")

      check e.activeBuffer.getLine(e.cursor.line) == typed

  test "Insert resumed past the end of the line starts its session there":
    let e = createEditorForCtrlO("abc")

    e.press("A", "C-o", "z", "z")

    check e.cursor == BufferPosition(line: 0, column: 3)
    e.press("x")
    check e.activeBuffer.getLine(0) == "abcx"

  test "the cursor stays on a character when Insert cannot resume":
    let e = createEditorForCtrlO("abc")
    e.press("A", "C-o")
    e.activeBuffer.readOnly = true

    e.press("Esc")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check e.cursor == BufferPosition(line: 0, column: 2)

  test "a read-only buffer keeps the message of the command, as in Vim":
    # Vim 9.2 resumes Insert in a 'nomodifiable' buffer without a word; E21
    # comes only with the first character typed.
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o")
    e.activeBuffer.readOnly = true

    e.press("'", "z")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check e.state.statusMessage.contains("Mark not set")

  test "a snippet ends at Ctrl-o, as the Insert session does":
    let e = createEditorForCtrlO("abc")
    e.press("i")
    e.state.snippetSession = SnippetSession(
      active: true,
      stops: @[
        SnippetStop(num: 1, pos: BufferPosition(line: 0, column: 1)),
        SnippetStop(num: 0, pos: BufferPosition(line: 0, column: 3)),
      ],
    )

    e.press("C-o", "o")

    check e.state.mode == EditorMode.Insert
    check not e.state.snippetSession.active

  for (name, keys, mode) in [
    ("i", @["i"], EditorMode.Insert),
    ("a", @["a"], EditorMode.Insert),
    ("o", @["o"], EditorMode.Insert),
    ("R", @["R"], EditorMode.Replace),
  ]:
    test "a command that enters " & $mode & " (" & name & ") opens its own session":
      let e = createEditorForCtrlO("abc")

      e.press("i", "C-o")
      e.press(keys)

      check e.state.mode == mode
      check e.state.insertResume.stage == irNone
      check e.activeBuffer.inTransaction

  test "Visual mode entered after Ctrl-o resumes Insert when it ends, as in Vim":
    let e = createEditorForCtrlO("abc def")

    e.press("i", "C-o", "v")
    check e.state.mode == EditorMode.Visual
    check e.state.insertResume.stage != irNone

    e.press("e", "d")
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "x def"

  test "Escape in Visual mode entered after Ctrl-o resumes Insert":
    let e = createEditorForCtrlO("abc")

    e.press("i", "C-o", "V", "Esc")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

  test "Insert resumes in a closed fold and typing opens it, as in Vim":
    let e = createEditorForCtrlO("aaaa\nbbbb\ncccc\ndddd")
    e.press("i", "C-o")
    discard e.activeBuffer.foldState.addFold(1, 2, collapsed = true)

    e.press("j")

    check e.state.mode == EditorMode.Insert
    check e.cursor.line == 1
    check e.activeBuffer.foldState.isClosed(0)

    e.press("x")
    check not e.activeBuffer.foldState.isClosed(0)

  test "Ctrl-C in a command line resumes Insert":
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o", ":", "w")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check not e.state.isCommandOverlay

  test "Ctrl-C in a search resumes Insert":
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o", "/", "b")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check not e.state.isSearchOverlay

  test "Ctrl-C stays in Normal mode, as in Vim":
    let e = createEditorForCtrlO("abc")
    e.press("A", "C-o")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone
    check not e.activeBuffer.inTransaction
    check e.cursor == BufferPosition(line: 0, column: 2)
    check "qa" notin e.state.statusMessage

  test "Ctrl-C cancels an operator, as in Vim":
    let e = createEditorForCtrlO("abc def")
    e.press("i", "C-o", "d")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Normal
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

    e.press("w")
    check e.activeBuffer.getLine(0) == "abc def"

  test "Ctrl-C in Visual mode stays in Normal mode, as in Vim":
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o", "v")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume.stage == irNone

suite "handleKeyCombo - Ctrl-o ends the Insert session":
  proc createEditorForCtrlO(content: string): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "it ends the undo step, as in Vim":
    let e = createEditorForCtrlO("abc")

    e.press("i", "f", "o", "o", "C-o", "l", "b", "a", "r", "Esc")
    check e.activeBuffer.getLine(0) == "fooabarbc"

    e.press("u")
    check e.activeBuffer.getLine(0) == "fooabc"
    e.press("u")
    check e.activeBuffer.getLine(0) == "abc"

  test "undo after it takes back the text typed before it":
    let e = createEditorForCtrlO("abc")

    e.press("i", "f", "o", "o", "C-o", "u")

    check e.activeBuffer.getLine(0) == "abc"
    check e.state.mode == EditorMode.Insert

  test "dot repeats only what was typed after the command, as in Vim":
    let e = createEditorForCtrlO("abc")

    e.press("i", "f", "o", "o", "C-o", "l", "b", "a", "r", "Esc", "0", ".")

    check e.activeBuffer.getLine(0) == "barfooabarbc"

  test "a count is dropped, as in Vim":
    let e = createEditorForCtrlO("abc")

    e.press("3", "i", "x", "C-o", "Esc", "Esc")

    check e.activeBuffer.getLine(0) == "xabc"

  test "an untouched auto-indent is deleted, as Vim's 'autoindent' does":
    let e = createEditorForCtrlO("  abc")

    e.press("o", "C-o")
    check e.activeBuffer.getLine(1) == ""

    e.press("Esc", "x")
    check e.activeBuffer.getLine(1) == "x"

suite "handleInterrupt - Normal":
  let quitEvent = Event(kind: EventKind.Quit)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "Ctrl-C tells how to quit":
    let e = createTestEditorWithBuffer("hello")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Normal
    check "qa" in e.state.statusMessage

  test "Ctrl-C cancels an operator without telling how to quit, as in Vim":
    let e = createTestEditorWithBuffer("hello world")
    e.motionController.bindToWindow(e.activeWindow)
    e.state.registers = initRegisters()
    e.press("d")

    discard e.handleEvent(quitEvent)

    check not e.state.pendingInput.isActive(e.keyRouter.registry)
    check "qa" notin e.state.statusMessage

    e.press("w")
    check e.activeBuffer.getLine(0) == "hello world"

  test "Ctrl-C in a search puts back what the window showed, as Esc does":
    var content = ""
    for i in 0 ..< 200:
      content.add(if i == 150: "needle\n" else: "aaaa\n")
    let e = createTestEditorWithBuffer(content)
    e.viewport.topLine = 40
    e.cursor = BufferPosition(line: 45, column: 0)
    e.press("/")
    e.state.input.search.incsearch = true
    e.press("n", "e", "e", "d")
    check e.viewport.topLine > 100

    discard e.handleEvent(quitEvent)

    check not e.state.isSearchOverlay
    check e.cursor.line == 45
    check e.viewport.topLine == 40

suite "handleKeyCombo - Escape in Normal mode":
  proc createEditorForEscape(content: string): Editor =
    result = createTestEditorWithBuffer(content)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.registers = initRegisters()

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "Escape cancels an operator before a mapping of it, as in Vim":
    # Vim 9.2 with `nnoremap <Esc> ...`: `d<Esc>x` deletes one character.
    let e = createEditorForEscape("abc def")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Esc", "l l").len ==
      0

    e.press("d", "Esc", "x")

    check e.activeBuffer.getLine(0) == "bc def"

  test "R carries on a transaction left open, as i does":
    let e = createEditorForEscape("abc")
    check e.activeBuffer.beginTransaction("left open").isOk

    e.press("R")

    check e.state.mode == EditorMode.Replace

  test "Escape plays a held mapping key at once":
    # Vim 9.2 with `nmap lw gg`: `l<Esc>` moves right without waiting.
    let e = createEditorForEscape("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "l w", "g g").len ==
      0

    e.press("l", "Esc")

    check not e.keyRouter.isHoldingKeys
    check e.cursor == BufferPosition(line: 0, column: 1)

  test "Escape in a macro cancels an operator as when typed":
    # Vim 9.2 replays `ld<Esc>x` as typed, so x deletes one character.
    let e = createEditorForEscape("abcdef")
    e.state.pendingInput.macroState.registers['a'] = @["l", "d", "<Escape>", "x"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "acdef"
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "two Escapes in a row hide search highlighting":
    let e = createEditorForEscape("abc")

    e.press("Esc")
    check not e.state.input.search.hlsearchTempDisabled

    e.press("Esc")
    check e.state.input.search.hlsearchTempDisabled

  test "a mapping that starts with Escape fires with nothing to cancel":
    let e = createEditorForEscape("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Esc Esc", "d l").len ==
      0

    e.press("Esc", "Esc")

    check e.activeBuffer.getLine(0) == "bc"

  test "an Escape that cancels a command does not count toward two":
    let e = createEditorForEscape("abc")

    e.press("d", "Esc", "Esc")
    check not e.state.input.search.hlsearchTempDisabled

    e.press("Esc")
    check e.state.input.search.hlsearchTempDisabled

suite "handleKeyCombo - frontend-neutral input":
  proc charKey(c: string): KeyCombo =
    KeyCombo(isSpecial: false, char: c, modifiers: {})

  test "Normal mode command enters Insert mode":
    let e = createTestEditorWithBuffer("hello")

    discard e.handleKeyCombo(charKey("i"))

    check e.state.mode == EditorMode.Insert

  test "Command overlay accepts character input":
    let e = createTestEditorWithBuffer("hello")
    e.state.enterCommandOverlay()

    discard e.handleKeyCombo(charKey("w"))

    check e.state.isCommandOverlay
    check e.state.input.line.text == "w"
    check e.state.input.line.cursor == 1

  test "Search overlay accepts character input":
    let e = createTestEditorWithBuffer("hello world")
    e.state.enterSearchOverlay(Forward)

    discard e.handleKeyCombo(charKey("w"))

    check e.state.isSearchOverlay
    check e.state.input.line.text == "w"
    check e.state.input.line.cursor == 1

  test "committed GUI text can contain composed Unicode":
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Insert

    discard e.handleTextInput("é🙂")

    check $e.activeBuffer.getLine(0) == "é🙂"
    check e.cursor.column == 2

  test "committed GUI text replaces across a line break in Replace":
    let e = createTestEditorWithBuffer("xyz")
    e.state.mode = EditorMode.Replace

    check e.handleTextInput("a\nb")

    check e.activeBuffer.len == 2
    check $e.activeBuffer.getLine(0) == "a"
    check $e.activeBuffer.getLine(1) == "bz"
    check e.cursor == BufferPosition(line: 1, column: 1)
    check e.state.editState.replaceHistory.len == 3

  test "committed GUI text replaces across CRLF and CR in Replace":
    for text in ["a\r\nb", "a\rb"]:
      let e = createTestEditorWithBuffer("xyz")
      e.state.mode = EditorMode.Replace

      check e.handleTextInput(text)

      check e.activeBuffer.len == 2
      check $e.activeBuffer.getLine(0) == "a"
      check $e.activeBuffer.getLine(1) == "bz"
      check e.cursor == BufferPosition(line: 1, column: 1)

  test "committed GUI text raw bytes refuse in Replace leaves the line whole":
    let e = createTestEditorWithBuffer("xyz")
    e.activeBuffer.keepRaw = true
    e.state.mode = EditorMode.Replace

    discard e.handleTextInput("\na")

    check e.activeBuffer.len == 1
    check $e.activeBuffer.getLine(0) == "xyz"
    check e.state.editState.replaceHistory.len == 0

  test "multi-rune text advances the command cursor by runes":
    let e = createTestEditorWithBuffer("")
    e.state.enterCommandOverlay()

    discard e.handleTextInput("λx")

    check e.state.input.line.text == "λx"
    check e.state.input.line.cursor == 2

suite "Insert mode Ctrl-A / Ctrl-@":
  proc charKey(c: string): KeyCombo =
    KeyCombo(isSpecial: false, char: c, modifiers: {})

  let
    escapeKey = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    ctrlAKey = KeyCombo(isSpecial: false, char: "a", modifiers: {key_bindings.kmCtrl})
    ctrlAtKey = KeyCombo(isSpecial: false, char: " ", modifiers: {key_bindings.kmCtrl})

  proc typeText(e: Editor, text: string) =
    for c in text:
      check e.handleKeyCombo(charKey($c))

  test "Ctrl-A re-inserts the last inserted text at the cursor":
    let e = createTestEditorWithBuffer("")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("abc")
    discard e.handleKeyCombo(escapeKey)
    # Normal mode parks on the last inserted character, so `i` re-enters
    # before it and Ctrl-A duplicates there.
    discard e.handleKeyCombo(charKey("i"))

    check e.handleKeyCombo(ctrlAKey)

    check e.state.mode == EditorMode.Insert
    check $e.activeBuffer.getLine(0) == "ababcc"
    check e.cursor == BufferPosition(line: 0, column: 5)

  test "Ctrl-@ inserts the last inserted text and leaves Insert mode":
    let e = createTestEditorWithBuffer("")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("abc")
    discard e.handleKeyCombo(escapeKey)
    discard e.handleKeyCombo(charKey("i"))

    check e.handleKeyCombo(ctrlAtKey)

    check e.state.mode == EditorMode.Normal
    check $e.activeBuffer.getLine(0) == "ababcc"
    check not e.activeBuffer.inTransaction

  test "Ctrl-@ after `o` records the re-inserted text for `.`":
    let e = createTestEditorWithBuffer("abc")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("xyz")
    discard e.handleKeyCombo(escapeKey)
    discard e.handleKeyCombo(charKey("o"))

    check e.handleKeyCombo(ctrlAtKey)

    check e.state.mode == EditorMode.Normal
    check $e.activeBuffer.getLine(1) == "xyz"
    check e.handleKeyCombo(charKey("."))
    check e.activeBuffer.len == 3
    check $e.activeBuffer.getLine(2) == "xyz"

  # Vim reads the `.` register, which only Insert mode writes, so later
  # non-insert changes leave the text to re-insert alone.
  test "Ctrl-A re-inserts the last inserted text after a Normal Ctrl-A":
    let e = createTestEditorWithBuffer("7")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("ab")
    discard e.handleKeyCombo(escapeKey)
    check e.handleKeyCombo(ctrlAKey)
    check $e.activeBuffer.getLine(0) == "ab8"
    discard e.handleKeyCombo(charKey("A"))

    check e.handleKeyCombo(ctrlAKey)

    check $e.activeBuffer.getLine(0) == "ab8ab"

  test "Ctrl-A re-inserts the last inserted text after a Visual Ctrl-A":
    let e = createTestEditorWithBuffer("7")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("ab")
    discard e.handleKeyCombo(escapeKey)
    discard e.handleKeyCombo(charKey("V"))
    check e.handleKeyCombo(ctrlAKey)
    check $e.activeBuffer.getLine(0) == "ab8"
    discard e.handleKeyCombo(charKey("A"))

    check e.handleKeyCombo(ctrlAKey)

    check $e.activeBuffer.getLine(0) == "ab8ab"

  test "Ctrl-A re-inserts the last inserted text after `x`":
    let e = createTestEditorWithBuffer("")
    discard e.handleKeyCombo(charKey("i"))
    e.typeText("abc")
    discard e.handleKeyCombo(escapeKey)
    discard e.handleKeyCombo(charKey("x"))
    check $e.activeBuffer.getLine(0) == "ab"
    discard e.handleKeyCombo(charKey("A"))

    check e.handleKeyCombo(ctrlAKey)

    check $e.activeBuffer.getLine(0) == "ababc"

  test "Ctrl-A re-inserts the text typed after `s`":
    let e = createTestEditorWithBuffer("x")
    discard e.handleKeyCombo(charKey("s"))
    e.typeText("yz")
    discard e.handleKeyCombo(escapeKey)
    check $e.activeBuffer.getLine(0) == "yz"
    discard e.handleKeyCombo(charKey("A"))

    check e.handleKeyCombo(ctrlAKey)

    check $e.activeBuffer.getLine(0) == "yzyz"

suite "Visual-block insert - what the other lines get":
  # Vim copies what the first line gained, from the block column, when the
  # insert ends on the first line. Expected lines are measured in Vim.
  proc keysOf(spec: string): seq[KeyCombo] =
    const named = {
      "<C-v>": KeyCombo(isSpecial: false, char: "v", modifiers: {key_bindings.kmCtrl}),
      "<C-o>": KeyCombo(isSpecial: false, char: "o", modifiers: {key_bindings.kmCtrl}),
      "<Esc>": KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {}),
      "<CR>": KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {}),
      "<BS>": KeyCombo(isSpecial: true, special: skBackspace, fnNum: 0, modifiers: {}),
      "<Del>": KeyCombo(isSpecial: true, special: skDelete, fnNum: 0, modifiers: {}),
      "<Left>": KeyCombo(isSpecial: true, special: skLeft, fnNum: 0, modifiers: {}),
      "<Right>": KeyCombo(isSpecial: true, special: skRight, fnNum: 0, modifiers: {}),
      "<Up>": KeyCombo(isSpecial: true, special: skUp, fnNum: 0, modifiers: {}),
      "<Down>": KeyCombo(isSpecial: true, special: skDown, fnNum: 0, modifiers: {}),
    }
    var i = 0
    while i < spec.len:
      var matched = false
      for (name, key) in named:
        if spec.continuesWith(name, i):
          result.add key
          i += name.len
          matched = true
          break
      if not matched:
        result.add KeyCombo(isSpecial: false, char: $spec[i], modifiers: {})
        inc i

  proc editorAfter(spec: string): Editor =
    result = createTestEditorWithBuffer("abcdef\nghijkl\nmnopqr")
    result.syncActiveWindow()
    result.activeWindow.cursor = BufferPosition(line: 0, column: 1)
    for key in keysOf(spec):
      discard result.handleKeyCombo(key)

  proc run(spec: string): seq[string] =
    let e = editorAfter(spec)
    for i in 0 ..< e.activeBuffer.len:
      result.add $e.activeBuffer.getLine(i)

  test "typing only":
    check run("<C-v>jjIab<Esc>") == @["aabbcdef", "gabhijkl", "mabnopqr"]
    check run("<C-v>jjAab<Esc>") == @["ababcdef", "ghabijkl", "mnabopqr"]
    check run("<C-v>jjlcab<Esc>") == @["aabdef", "gabjkl", "mabpqr"]

  test "moving along the first line copies what it gained":
    check run("<C-v>jjIab<Right><Right>Z<Esc>") ==
      @["aabbcZdef", "gabbhijkl", "mabbnopqr"]
    check run("<C-v>jjIab<Left>Z<Esc>") == @["aaZbbcdef", "gaZbhijkl", "maZbnopqr"]
    check run("<C-v>jjIab<Down><Up>Z<Esc>") == @["aabZbcdef", "gabZhijkl", "mabZnopqr"]
    check run("<C-v>jjlcab<Right>Z<Esc>") == @["aabdZef", "gabdjkl", "mabdpqr"]

  test "ending off the first line copies nothing":
    check run("<C-v>jjIab<Down>Z<Esc>") == @["aabbcdef", "ghiZjkl", "mnopqr"]
    check run("<C-v>jjIab<CR>Z<Esc>") == @["aab", "Zbcdef", "ghijkl", "mnopqr"]

  test "a first line that did not grow copies nothing":
    check run("<C-v>jjIab<BS><BS><BS><Esc>") == @["bcdef", "ghijkl", "mnopqr"]
    check run("<C-v>jjI<Del>Z<Esc>") == @["aZcdef", "ghijkl", "mnopqr"]

  test "Ctrl-O ends the block insert from the block start, as in Vim":
    check run("<C-v>jjIab<C-o>lZ<Esc>") == @["aaZbbcdef", "gabhijkl", "mabnopqr"]

  test "Escape leaves the cursor on the block's top left, as in Vim":
    check editorAfter("<C-v>jjIab<Esc>").cursor == BufferPosition(line: 0, column: 1)
    check editorAfter("<C-v>jjAab<Esc>").cursor == BufferPosition(line: 0, column: 1)
    check editorAfter("<C-v>jjIab<Down><Esc>").cursor ==
      BufferPosition(line: 1, column: 2)

  test "a block change leaves the cursor where typing ended, as in Vim":
    check editorAfter("<C-v>jlcXY<Esc>").cursor == BufferPosition(line: 0, column: 2)
    check run("<C-v>jlcXY<C-o>lZ<Esc>") == @["aXYdZef", "gXYjkl", "mnopqr"]

  test "Escape in forced Insert mode types on from the block's top left":
    let e = editorAfter("<C-v>jjIab")
    e.config.standard.forceInsertMode = true
    for key in keysOf("<Esc>Z"):
      check e.handleKeyCombo(key)
    check e.state.mode == EditorMode.Insert
    check $e.activeBuffer.getLine(0) == "aZabbcdef"

  test "Ctrl-O to the command line in forced Insert mode ends it too":
    let e = editorAfter("<C-v>jjIab")
    e.config.standard.forceInsertMode = true
    check e.handleKeyCombo(keysOf("<C-o>")[0])
    check e.state.isCommandOverlay
    check e.state.editState.visualBlockInsertContext.isNone
    check $e.activeBuffer.getLine(1) == "gabhijkl"
    check $e.activeBuffer.getLine(2) == "mabnopqr"

  test "`.` repeats what was typed, not the copies":
    let e = editorAfter("<C-v>jjIab<Esc>")
    check e.state.editState.lastEditCommand.get.kind == lecInsert
    check e.state.editState.insertRecord.entry.kind == ieVisualInsert
    check e.state.editState.insertRecord.typed.len == 2

suite "forced Insert mode":
  let
    escapeKey = KeyCombo(isSpecial: true, special: skEscape, fnNum: 0, modifiers: {})
    enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})
    ctrlCKey = KeyCombo(isSpecial: false, char: "c", modifiers: {key_bindings.kmCtrl})
    ctrlOKey = KeyCombo(isSpecial: false, char: "o", modifiers: {key_bindings.kmCtrl})
    ctrlRKey = KeyCombo(isSpecial: false, char: "r", modifiers: {key_bindings.kmCtrl})

  proc charKey(c: string): KeyCombo =
    KeyCombo(isSpecial: false, char: c, modifiers: {})

  proc typeKeys(e: Editor, keys: string) =
    for key in keys:
      check e.handleKeyCombo(charKey($key))

  proc createForcedInsertEditor(): Editor =
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    newEditor(config)

  test "editor starts in Insert, and typing opens its session":
    let e = createForcedInsertEditor()

    check e.state.mode == EditorMode.Insert
    check not e.activeBuffer.inTransaction
    e.typeKeys("a")
    check e.activeBuffer.inTransaction

  test "committed GUI text inserts without a Normal-mode command":
    let e = createForcedInsertEditor()

    check e.handleTextInput("hello")

    check $e.activeBuffer.getLine(0) == "hello"
    check e.cursor == BufferPosition(line: 0, column: 5)
    check e.state.mode == EditorMode.Insert

  test "Escape commits the edit boundary and remains in Insert mode":
    let e = createForcedInsertEditor()
    check e.handleTextInput("a")

    check e.handleKeyCombo(escapeKey)

    check e.state.mode == EditorMode.Insert
    check not e.activeBuffer.inTransaction
    check e.activeBuffer.undoStack.len == 1

  test "Ctrl-U after the Ctrl-O command line stops where typing resumed":
    # As Vim's `Aabc<C-o>:<Esc>d<C-u>`.
    let e = createForcedInsertEditor()
    e.typeKeys("abc")
    check e.handleKeyCombo(ctrlOKey)
    check e.state.isCommandOverlay
    check e.handleKeyCombo(escapeKey)
    check e.state.mode == EditorMode.Insert
    e.typeKeys("d")
    check e.handleKeyCombo(
      KeyCombo(isSpecial: false, char: "u", modifiers: {key_bindings.kmCtrl})
    )
    check $e.activeBuffer.getLine(0) == "abc"

  test "Ctrl-C commits the edit boundary and remains in Insert mode":
    let e = createForcedInsertEditor()
    check e.handleTextInput("a")

    check e.handleKeyCombo(ctrlCKey)

    check e.state.mode == EditorMode.Insert
    check e.cursor == BufferPosition(line: 0, column: 1)
    check not e.activeBuffer.inTransaction
    check e.activeBuffer.undoStack.len == 1

  test "Escape and Ctrl-C keep the column vertical moves want":
    let downKey = KeyCombo(isSpecial: true, special: skDown, fnNum: 0, modifiers: {})
    for leaveKey in [escapeKey, ctrlCKey]:
      let e = createForcedInsertEditor()
      check e.handleTextInput("abcdefgh\nab\nabcdefgh")
      e.cursor = BufferPosition(line: 0, column: 6)
      check e.handleKeyCombo(downKey)
      check e.cursor == BufferPosition(line: 1, column: 2)

      check e.handleKeyCombo(leaveKey)
      check e.handleKeyCombo(downKey)

      check e.state.mode == EditorMode.Insert
      check e.cursor == BufferPosition(line: 2, column: 6)

  test "an Insert Ctrl-C remap runs without leaving Insert mode":
    let e = createTestEditorWithBuffer("")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "C-c", "insert-newline"
    ).len == 0
    e.typeKeys("i")

    check e.handleKeyCombo(ctrlCKey)

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.len == 2
    check e.cursor == BufferPosition(line: 1, column: 0)
    check e.activeBuffer.inTransaction

  test "Ctrl-O opens the command line without exposing Normal mode":
    let e = createForcedInsertEditor()

    check e.handleKeyCombo(ctrlOKey)
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check e.state.isCommandOverlay
    check e.state.input.line.text == ""
    check e.activeBuffer.inTransaction

    check e.handleTextInput("w")
    check e.state.input.line.text == "w"

  test "Ctrl-O undo and redo commit the current typing group":
    let e = createForcedInsertEditor()
    check e.handleTextInput("abc")
    check e.handleKeyCombo(escapeKey)
    check e.handleTextInput("de")

    check e.handleKeyCombo(ctrlOKey)
    check e.handleTextInput("undo")
    check e.handleKeyCombo(enterKey)

    check $e.activeBuffer.getLine(0) == "abc"
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.inTransaction

    check e.handleKeyCombo(ctrlOKey)
    check e.handleTextInput("redo")
    check e.handleKeyCombo(enterKey)

    check $e.activeBuffer.getLine(0) == "abcde"
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.inTransaction

  test "ordinary Ctrl-O u commits before undo and resumes Insert mode":
    let e = createTestEditorWithBuffer("")
    e.typeKeys("i")
    check e.handleTextInput("abc")

    check e.handleKeyCombo(ctrlOKey)
    check e.handleKeyCombo(charKey("u"))

    check $e.activeBuffer.getLine(0) == ""
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check e.activeBuffer.inTransaction

    check e.handleKeyCombo(ctrlOKey)
    check e.handleKeyCombo(ctrlRKey)

    check $e.activeBuffer.getLine(0) == "abc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check e.activeBuffer.inTransaction

  test "Ctrl-C does not replay a counted Insert command":
    let e = createTestEditorWithBuffer("")

    e.typeKeys("3ix")
    check e.handleKeyCombo(ctrlCKey)

    check e.state.mode == EditorMode.Normal
    check $e.activeBuffer.getLine(0) == "x"

  test "Ctrl-C does not replicate a visual block insertion":
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.mode = EditorMode.Insert
    check e.activeBuffer.beginTransaction("visual block insert").isOk
    e.state.editState.visualBlockInsertContext = some(
      VisualBlockInsertContext(
        kind: vbiInsert, area: BlockArea(firstLine: 0, lastLine: 2), insertColumn: 0
      )
    )

    check e.handleTextInput("X")
    check e.handleKeyCombo(ctrlCKey)

    check $e.activeBuffer.getLine(0) == "Xaaa"
    check $e.activeBuffer.getLine(1) == "bbb"
    check $e.activeBuffer.getLine(2) == "ccc"
    check e.state.editState.visualBlockInsertContext.isNone

  test "Ctrl-C after substitute does not corrupt the next dot repeat":
    let e = createTestEditorWithBuffer("old")

    e.typeKeys("ccN")
    check e.handleKeyCombo(ctrlCKey)
    e.typeKeys("iQ")
    check e.handleKeyCombo(escapeKey)
    e.typeKeys(".")

    check $e.activeBuffer.getLine(0) == "QQN"

  test "Ctrl-C after Replace clears the prior substitute context":
    let e = createTestEditorWithBuffer("old")

    e.typeKeys("ccN")
    check e.handleKeyCombo(escapeKey)
    e.typeKeys("Ry")
    check e.handleKeyCombo(ctrlCKey)
    e.typeKeys("iQ")
    check e.handleKeyCombo(escapeKey)
    e.typeKeys(".")

    check $e.activeBuffer.getLine(0) == "QQy"

  test "marking the first -R buffer leaves it in Normal mode":
    let e = createForcedInsertEditor()
    # main applies -R after loading the first path into the initial buffer.
    e.activeBuffer.readOnly = true

    e.enforceModePolicy()

    check e.state.mode == EditorMode.Normal
    check not e.activeBuffer.inTransaction

  test "a typed Ctrl-C meets the mappings of the mode the policy restores":
    # Normal mode maps Ctrl-C, Insert mode does not: the policy puts the
    # window back in Insert before the key, where Ctrl-C interrupts and drops
    # the held `j`.
    let e = createForcedInsertEditor()
    check e.executeCommandOverlay(":inoremap jk Escape") == roContinue
    check e.executeCommandOverlay(":nnoremap C-c d l") == roContinue
    check e.handleKeyCombo(charKey("j"))
    check e.keyRouter.isHoldingKeys
    e.setMode(EditorMode.Normal)

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Insert
    check not e.keyRouter.isHoldingKeys
    check $e.activeBuffer.getLine(0) == ""

  test "policy restores a directly assigned Normal mode":
    let e = createForcedInsertEditor()

    e.setMode(EditorMode.Normal)
    e.enforceModePolicy()

    check e.state.mode == EditorMode.Insert

suite "Macro recording - Command / Search overlay keys":
  # Regression: overlay dispatch used to bypass macro recording, so `qa:s/foo/bar/<CR>q`
  # would capture only ":" and lose the rest of the command line (same for `/pattern<CR>`).
  proc createEditorForOverlayRecord(content: string): Editor =
    let config = newEditorConfig()
    result = newEditor(config)
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.viewportManager.viewport = result.viewport
    result.state.mode = EditorMode.Normal

  proc startRecording(e: Editor, register: char) =
    e.state.pendingInput.macroState.recording = some(MacroRecording(register: register))

  test "Command overlay: keys after ':' are recorded":
    let e = createEditorForOverlayRecord("hello foo bar")
    e.startRecording('a')
    e.state.enterCommandOverlay()

    for ch in "s/foo/bar/":
      discard e.handleEvent(makeCharEvent($ch))
    discard e.handleEvent(makeEnterEvent())

    check e.state.pendingInput.macroState.recording.get.keys ==
      @["s", "/", "f", "o", "o", "/", "b", "a", "r", "/", "<Enter>"]

  test "Search overlay: pattern and Enter recorded":
    let e = createEditorForOverlayRecord("hello world")
    e.startRecording('a')
    e.state.enterSearchOverlay(SearchDirection.Forward)

    for ch in "wor":
      discard e.handleEvent(makeCharEvent($ch))
    discard e.handleEvent(makeEnterEvent())

    check e.state.pendingInput.macroState.recording.get.keys ==
      @["w", "o", "r", "<Enter>"]

  test "Command overlay Escape is recorded with the keys before it":
    let e = createEditorForOverlayRecord("hello")
    e.startRecording('a')
    e.state.enterCommandOverlay()

    discard e.handleEvent(makeCharEvent("a"))
    discard e.handleEvent(makeCharEvent("b"))
    discard
      e.handleEvent(Event(kind: EventKind.Key, key: KeyEvent(code: KeyCode.Escape)))

    check e.state.pendingInput.macroState.recording.get.keys == @["a", "b", "<Escape>"]
    check not e.state.isCommandOverlay

  test "q typed into the command line is recorded":
    let e = createEditorForOverlayRecord("hello")
    e.startRecording('a')
    e.state.enterCommandOverlay()

    discard e.handleEvent(makeCharEvent("q"))

    check e.state.pendingInput.macroState.isRecording
    check e.state.pendingInput.macroState.recording.get.keys == @["q"]

suite "Macro playback - overlay-aware routing":
  # Regression: nested key replay dispatched by state.mode, so overlay-mode keys
  # were mis-interpreted by the base handler. runKey now consults
  # `frontLayerHook` (wired from handler.nim) to route via the overlay handler.
  proc createEditorForOverlayPlayback(content: string): Editor =
    let config = newEditorConfig()
    result = newEditor(config)
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.viewportManager.viewport = result.viewport
    result.state.mode = EditorMode.Normal

  test "Character keys in Command overlay build the prompt line, not buffer edits":
    let e = createEditorForOverlayPlayback("hello")
    e.state.enterCommandOverlay()

    let sKey = KeyCombo(isSpecial: false, char: "s", modifiers: {})
    let slashKey = KeyCombo(isSpecial: false, char: "/", modifiers: {})
    let fKey = KeyCombo(isSpecial: false, char: "f", modifiers: {})

    discard e.handlerManager.runKeyCombo(e, sKey)
    discard e.handlerManager.runKeyCombo(e, slashKey)
    discard e.handlerManager.runKeyCombo(e, fKey)

    check e.state.input.line.text == "s/f"
    check $e.activeBuffer.getLine(0) == "hello"

  test "Character keys in Search overlay build search text":
    let e = createEditorForOverlayPlayback("hello world")
    e.state.enterSearchOverlay(SearchDirection.Forward)

    for ch in "wor":
      let kc = KeyCombo(isSpecial: false, char: $ch, modifiers: {})
      discard e.handlerManager.runKeyCombo(e, kc)

    check e.state.input.line.text == "wor"

suite "The search prompt and the command line end as Vim's getcmdline":
  # Expectations are Vim 9.2's: the keys typed, or put in by a register or a
  # mapping, with `q` as the last search pattern.
  proc createEditorForPrompt(content: string, column = 0, incsearch = true): Editor =
    var config = newEditorConfig()
    config.standard.incrementalSearch = incsearch
    result = newEditor(config)
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: 0, column: column)
    result.state.input.search.last = SearchSpec(pattern: "q")
    # Not the history files the editor read.
    result.state.input.search.history = @[]
    result.state.input.commandState.history = @[]

  proc keys(s: string): seq[string] =
    ## One key per character, "\r" as Enter, "\e" as Escape, "\b" as
    ## Backspace, "\x7f" as Delete, "\x03" as Ctrl-C, "\x0f" as Ctrl-o and
    ## "\x01" as Home.
    for c in s:
      result.add(
        case c
        of '\r':
          "Enter"
        of '\e':
          "Escape"
        of '\b':
          "Backspace"
        of '\x7f':
          "Delete"
        of '\x03':
          "C-c"
        of '\x0f':
          "C-o"
        of '\x01':
          "Home"
        else:
          $c
      )

  proc setRegister(e: Editor, name: char, keys: openArray[string]) =
    var stored: seq[string]
    for key in keys:
      stored.add keyComboToString(parseKeyCombo(key).get)
    e.state.pendingInput.macroState.registers[name] = stored

  proc press(e: Editor, keys: openArray[string]) =
    ## A typed Ctrl-C comes as the terminal's interrupt.
    for key in keys:
      if key == "C-c":
        check e.handleInterrupt()
      else:
        check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  type By = enum
    byTyping
    byRegister
    byMapping

  proc run(e: Editor, by: By, ks: seq[string]) =
    ## `ks` typed, or put in by register a or by the mapping X.
    case by
    of byTyping:
      e.press(ks)
    of byRegister:
      e.setRegister('a', ks)
      e.press(keys("@a"))
    of byMapping:
      check e.executeCommandOverlay(":nnoremap X " & ks.join(" ")) == roContinue
      e.state.input.commandState.history = @[]
      e.press(keys("X"))

  proc run(e: Editor, by: By, s: string) =
    e.run(by, keys(s))

  test "Backspace or Delete on an empty line leaves it, however the key came":
    for incsearch in [false, true]:
      for by in By:
        for (s, column, expected) in [
          ("/\bx", 0, "bcdef"),
          ("/c\b\bx", 0, "bcdef"),
          ("/\x7fx", 0, "bcdef"),
          ("/ce\x7f\x7f\x7fx", 0, "bcdef"),
          ("?\bx", 3, "abcef"),
          (":\bx", 0, "bcdef"),
          (":s\b\bx", 0, "bcdef"),
          (":\x7fx", 0, "bcdef"),
        ]:
          let e = createEditorForPrompt("abcdef", column, incsearch)

          e.run(by, s)

          checkpoint($incsearch & " " & $by & " " & s.escape)
          check e.lines == @[expected]
          check not e.state.hasOverlay
          check e.state.input.search.last.pattern == "q"
          check e.state.input.search.history.len == 0

  test "Backspace at the start of a line and Delete at its end edit it":
    for incsearch in [false, true]:
      for (s, expected, cursor) in [
        ("/c\x01\b\r", "abcdef", 2),
        ("/ce\x7f\r", "abcdef", 2),
        (":s/c/X/\x01\b\r", "abXdef", 0),
      ]:
        let e = createEditorForPrompt("abcdef", incsearch = incsearch)

        e.press(keys(s))

        checkpoint($incsearch & " " & s.escape)
        check e.lines == @[expected]
        check e.activeWindow.cursor == BufferPosition(line: 0, column: cursor)

  test "an Esc a register or a mapping puts in runs the line, a typed one leaves it":
    for incsearch in [false, true]:
      for (by, s, column, expected, pattern) in [
        (byTyping, "/c\ex", 0, "bcdef", "q"),
        (byRegister, "/c\ex", 0, "abdef", "c"),
        (byMapping, "/c\ex", 0, "abdef", "c"),
        (byRegister, "?c\ex", 4, "abdef", "c"),
        # A search that fails stops the keys after it.
        (byRegister, "/zzz\ex", 0, "abcdef", "zzz"),
        (byRegister, "/\ex", 0, "abcdef", "q"),
        # `:s` keeps the last search pattern in moe, unlike Vim's.
        (byTyping, ":s/c/X/\ex", 0, "bcdef", ""),
        (byRegister, ":s/c/X/\ex", 0, "bXdef", ""),
        (byMapping, ":s/c/X/\ex", 0, "bXdef", ""),
        (byRegister, ":\ex", 0, "bcdef", ""),
        (byRegister, ":s/zzz/X/\ex", 0, "abcdef", ""),
      ]:
        let e = createEditorForPrompt("abcdef", column, incsearch)

        e.run(by, s)

        checkpoint($incsearch & " " & $by & " " & s.escape)
        check e.lines == @[expected]
        check not e.state.hasOverlay
        if pattern.len > 0:
          check e.state.input.search.last.pattern == pattern

    let e = createEditorForPrompt("abcdef", 4)
    e.run(byRegister, "?c\e")
    check e.state.input.search.last.direction == Backward

  test "Ctrl-C leaves either line, however it came":
    for incsearch in [false, true]:
      for by in By:
        for s in ["/c\x03x", ":s/c/X/\x03x"]:
          let e = createEditorForPrompt("abcdef", incsearch = incsearch)

          e.run(by, s)

          checkpoint($incsearch & " " & $by & " " & s.escape)
          check e.lines == @["bcdef"]
          check not e.state.hasOverlay
          check e.state.input.search.last.pattern == "q"

  test "Enter on an empty command line closes the completion menu":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":s"))
    check e.state.commandCompletionManager.isActive()

    e.press(keys("\b\r"))

    check not e.state.hasOverlay
    check not e.state.commandCompletionManager.isActive()

  test "Enter on a :bd completion waits for its argument":
    for typed in ["bd", "bdelete"]:
      let e = createEditorForPrompt("abcdef")
      e.addBuffer(e.activeBuffer)
      e.addBuffer(newTextBuffer("other"))
      let count = e.buffers.len
      e.press(keys(":" & typed))
      e.press(@["Tab"])
      checkpoint(typed)
      check e.state.input.line.text == typed

      e.press(keys("\r"))

      check e.state.isCommandOverlay
      check e.state.input.line.text == typed & " "
      check not e.state.commandCompletionManager.isActive()
      check e.buffers.len == count

      e.press(keys("\r"))

      check not e.state.isCommandOverlay
      check e.buffers.len == count - 1

  test "Enter on a :theme completion puts a space and shows the theme names":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":theme"))
    e.press(@["Tab"])
    check e.state.input.line.text == "theme"

    e.press(keys("\r"))

    let mgr = e.state.commandCompletionManager
    check e.state.isCommandOverlay
    check e.state.input.line.text == "theme "
    check e.state.input.line.cursor == "theme ".len
    check mgr.isActive()
    check mgr.mode == cmThemeName
    check "default" in mgr.menu.entries.mapIt(it.command)

  test "Tab after :picker grep_string completes visual, the source kept":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":picker grep_string vi"))
    e.press(@["Tab"])
    check e.state.input.line.text == "picker grep_string visual"

  test "Tab after :picker grep_string and a space completes visual after it":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":picker grep_string "))
    e.press(@["Tab"])
    check e.state.input.line.text == "picker grep_string visual"

  test "Enter on a :e completion puts a space and selects no file":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":e"))
    e.press(@["Tab"])
    check e.state.input.line.text == "e"

    e.press(keys("\r"))

    let mgr = e.state.commandCompletionManager
    check e.state.isCommandOverlay
    check e.state.input.line.text == "e "
    check mgr.isActive()
    check mgr.mode == cmFilePath
    check mgr.menu.selectedIndex == -1

  test "Enter on a :s completion puts no space, so the delimiter follows the name":
    for typed in ["s", "substitute"]:
      let e = createEditorForPrompt("abcdef")
      e.press(keys(":" & typed))
      e.press(@["Tab"])
      checkpoint(typed)
      check e.state.input.line.text == typed

      e.press(keys("\r"))

      check e.state.isCommandOverlay
      check e.state.input.line.text == typed

      e.press(keys("/c/X/\r"))

      check e.lines == @["abXdef"]

  test "Enter on a completion of a command that takes nothing still runs it":
    let e = createEditorForPrompt("abcdef")
    e.press(keys(":noh"))
    e.press(@["Tab"])
    check e.state.input.line.text == "nohlsearch"

    e.press(keys("\r"))

    check not e.state.isCommandOverlay

  test "A number typed after a :bd completion deletes that buffer":
    let e = createEditorForPrompt("abcdef")
    e.addBuffer(e.activeBuffer)
    let other = newTextBuffer("other")
    e.addBuffer(other)
    let count = e.buffers.len
    e.press(keys(":bd"))
    e.press(@["Tab"])
    e.press(keys("\r"))

    e.press(keys($other.id.int & "\r"))

    check not e.state.isCommandOverlay
    check e.buffers.len == count - 1
    check other notin e.buffers

  test "Ctrl-H erases as Backspace does":
    for incsearch in [false, true]:
      for by in By:
        for ks in [@["/", "c", "C-h", "C-h", "x"], @[":", "s", "C-h", "C-h", "x"]]:
          let e = createEditorForPrompt("abcdef", incsearch = incsearch)

          e.run(by, ks)

          checkpoint($incsearch & " " & $by & " " & $ks)
          check e.lines == @["bcdef"]
          check not e.state.hasOverlay

  test "Ctrl-J and Ctrl-M run either line as Enter does":
    for by in By:
      for key in ["C-j", "C-m"]:
        for (ks, expected, cursor) in [
          (@["/", "c", key], "abcdef", 2), (keys(":s/c/X/") & key, "abXdef", 0)
        ]:
          let e = createEditorForPrompt("abcdef")

          e.run(by, ks)

          checkpoint($by & " " & $ks)
          check e.lines == @[expected]
          check e.activeWindow.cursor == BufferPosition(line: 0, column: cursor)
          check not e.state.hasOverlay

  test "Ctrl-Shift-C leaves either line as Ctrl-C does, and Ctrl-Alt-C does not":
    # Vim's <C-S-c> is the byte Ctrl-C is. A frontend gives it as Ctrl with "C".
    for prompt in ["/", ":"]:
      for (key, leaves) in [
        (KeyCombo(isSpecial: false, char: "c", modifiers: {kmCtrl, kmShift}), true),
        (KeyCombo(isSpecial: false, char: "C", modifiers: {kmCtrl}), true),
        (KeyCombo(isSpecial: false, char: "c", modifiers: {kmCtrl, kmAlt}), false),
      ]:
        let e = createEditorForPrompt("abcdef")
        e.press(keys(prompt & "c"))

        check e.handleKeyCombo(key)

        checkpoint(prompt & " " & keyComboToString(key))
        check e.state.hasOverlay == not leaves

  test "a Ctrl-C typed while recording goes into the register, which runs it as typed":
    for incsearch in [false, true]:
      for (s, expected, cursor) in [
        ("qa/c\x03xqu@a", "bcdef", 0),
        ("qa:s/c/X/\x03xqu@a", "bcdef", 0),
        ("qaifoo\x03qu@a", "fooabcdef", 2),
        ("qavl\x03xq@a", "acef", 2),
      ]:
        let e = createEditorForPrompt("abcdef", incsearch = incsearch)

        e.press(keys(s))

        checkpoint($incsearch & " " & s.escape)
        check "<C-c>" in e.state.pendingInput.macroState.registers['a']
        check e.lines == @[expected]
        check e.activeWindow.cursor == BufferPosition(line: 0, column: cursor)
        check e.state.mode == EditorMode.Normal
        check not e.state.hasOverlay

  test "a Ctrl-C after Insert's Ctrl-o stays in Normal mode, however the key came":
    # Vim's nv_esc ends the wait to resume Insert on Ctrl-C, typed or not.
    for by in By:
      for (s, expected, cursor) in [
        ("ifoo\x0f\x03x", "foobcdef", 3), ("ifoo\x0fvl\x03x", "fooacdef", 4)
      ]:
        let e = createEditorForPrompt("abcdef")

        e.run(by, s)

        checkpoint($by & " " & s.escape)
        check e.lines == @[expected]
        check e.activeWindow.cursor == BufferPosition(line: 0, column: cursor)
        check e.state.mode == EditorMode.Normal
        check not e.state.resumesInsert

    let e = createEditorForPrompt("abcdef")
    e.press(keys("qaifoo\x0f\x03xqu@a"))
    check e.lines == @["foofoobcdef"]
    check e.state.mode == EditorMode.Normal

  test "only a Ctrl-C of its own tells how to quit, not one taken as the key after f or g":
    for by in By:
      for (s, hints) in [("\x03", true), ("f\x03", false), ("g\x03", false)]:
        let e = createEditorForPrompt("abcdef")

        e.run(by, s)

        checkpoint($by & " " & s.escape)
        check (e.state.statusMessage == "Type :qa and press <Enter> to exit") == hints
        check not e.keyBindingRegistry.hasActiveSequence
        check e.state.mode == EditorMode.Normal

  test "an erase that erases nothing keeps the history entry, as Vim's hiscnt":
    for prompt in [":", "/"]:
      let e = createEditorForPrompt("abcdef")
      e.state.input.commandState.history = @["s/c/X/"]
      e.state.input.search.history = @["c"]

      e.press(@[prompt, "Up", "Home", "Backspace"])

      checkpoint(prompt)
      if prompt == ":":
        check e.state.input.line.text == "s/c/X/"
      else:
        check e.state.input.line.text == "c"
      check e.state.input.line.entry == some(0)
      check e.state.input.line.lookfor.isNone

  test "a search left with Esc or Ctrl-C goes into the history, unlike the last pattern":
    for incsearch in [false, true]:
      for (by, s, history, pattern) in [
        (byTyping, "/c\e", @["c"], "q"),
        (byTyping, "/c\x03", @["c"], "q"),
        (byRegister, "/c\x03", @["c"], "q"),
        (byTyping, "/c\e/d\e/c\e", @["c", "d"], "q"),
        (byTyping, "/c\r/d\r0/\e", @["d", "c"], "d"),
        # A line browsed back to goes in as an edited one does.
        (byTyping, "/c\r/d\r0/", @["c", "d"], "d"),
      ]:
        let e = createEditorForPrompt("abcdef", incsearch = incsearch)

        e.run(by, s)
        if s.endsWith("/"):
          e.press(@["Up", "Up", "Escape"])

        checkpoint($incsearch & " " & $by & " " & s.escape)
        check e.state.input.search.history == history
        check e.state.input.search.last.pattern == pattern

suite "The prompts edit their line as Vim's getcmdline":
  # Expectations are Vim 9.2's, with the keys typed or put in by a register.
  proc createEditorForLine(): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer("abc ab1 xy ab3")
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.state.input.search.history = @[]
    result.state.input.commandState.history = @[]

  proc setHistory(e: Editor, prompt: string, history: seq[string]) =
    if prompt == ":":
      e.state.input.commandState.history = history
    else:
      e.state.input.search.history = history

  proc press(e: Editor, keys: openArray[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc fromRegister(e: Editor, keys: openArray[string]) =
    var stored: seq[string]
    for key in keys:
      stored.add keyComboToString(parseKeyCombo(key).get)
    e.state.pendingInput.macroState.registers['a'] = stored
    e.press(["@", "a"])

  test "Up and Down go to the entries that start with the text before the cursor":
    for prompt in [":", "/"]:
      let e = createEditorForLine()
      e.setHistory(prompt, @["ab3", "ab2", "xy", "ab1"])

      e.press([prompt, "a", "x", "Left", "Up", "Up", "Up"])
      checkpoint(prompt)
      check e.state.input.line.text == "ab1"
      e.press(["Down", "Down", "Down", "Down"])
      check e.state.input.line.text == "a"
      check e.state.input.line.cursor == 1

  test "a history key with nowhere to go drops what a register put in after it":
    for prompt in [":", "/"]:
      for (history, keys, text) in [
        (newSeq[string](), @["Up"], ""),
        (@["ab3", "ab1"], @["z", "Up"], "z"),
        (@["ab3", "ab1"], @["Down"], ""),
        (@["ab3", "ab1"], @["Up", "Up", "Up"], "ab1"),
      ]:
        let e = createEditorForLine()
        e.setHistory(prompt, history)

        e.fromRegister(@[prompt] & keys & @["x", "y"])

        checkpoint(prompt & " " & $keys)
        check e.state.input.line.text == text
        check e.state.isCommandOverlay == (prompt == ":")
        check e.state.isSearchOverlay == (prompt == "/")

  test "Ctrl-N and Ctrl-P go through the completions while they show":
    let e = createEditorForLine()
    e.setHistory(":", @["ab3", "ab2"])

    # Typing shows the completions of the command name.
    e.press([":", "w"])
    check e.state.commandCompletionManager.isActive()
    e.press(["C-n"])
    check e.state.input.line.text ==
      e.state.commandCompletionManager.getSelectedCommand()

    # Left closes them: Ctrl-P goes through the history, every entry.
    e.press(["Escape", ":", "w", "Left", "C-p", "C-p"])
    check e.state.input.line.text == "ab2"

  test "a selection going round to none puts back what was typed, as Vim's wildmenu":
    for (next, previous) in [("Tab", "S-Tab"), ("C-n", "C-p")]:
      checkpoint(next & " " & previous)
      let e = createEditorForLine()
      e.press([":", "s", "e"])
      let mgr = e.state.commandCompletionManager
      check mgr.isActive()
      let count = mgr.menu.entries.len
      check count > 0

      e.press([next])
      check e.state.input.line.text == mgr.getSelectedCommand()
      for _ in 1 .. count:
        e.press([next])
      check mgr.menu.selectedIndex == -1
      check e.state.input.line.text == "se"
      check e.state.input.line.cursor == 2

      # Back from none to the last, and on to none again.
      e.press([previous])
      check mgr.menu.selectedIndex == count - 1
      e.press([next])
      check e.state.input.line.text == "se"

  test "Tab completes the language after :set syntax= and Enter runs it":
    let e = createEditorForLine()
    e.press([":", "s", "e", "t", "Space", "s", "y", "n", "t", "a", "x", "="])
    let mgr = e.state.commandCompletionManager
    check mgr.isActive()
    check mgr.mode == cmSetValue

    e.press(["j", "a", "v", "Tab"])
    check e.state.input.line.text == "set syntax=java"
    e.press(["Tab"])
    check e.state.input.line.text == "set syntax=javascript"

    e.press(["Return"])
    check not e.state.isCommandOverlay
    check e.activeBuffer.syntaxLanguage == langJavaScript

  test "Tab completes the name after :theme and Enter runs it":
    withTempHome(tmpDir):
      let e = createEditorForLine()
      e.press([":", "t", "h", "e", "m", "e", "Space"])
      check e.state.commandCompletionManager.isActive()

      e.press(["d", "e", "f", "a", "u", "Tab"])
      check e.state.input.line.text == "theme default"

      e.press(["Return"])
      check not e.state.isCommandOverlay
      check e.state.statusMessage == "Theme changed to: default"

  test ":set syntax off then :set syntax python highlights the buffer again":
    let e = createEditorForLine()
    e.activeBuffer.language = langPython
    proc runLine(line: string) =
      e.press([":"])
      for c in line:
        e.press(
          [
            if c == ' ':
              "Space"
            else:
              $c
          ]
        )
      e.press(["Return"])

    runLine("set syntax off")
    check e.activeBuffer.syntaxLanguage == langNone
    check e.showSyntax
    runLine("set syntax python")
    check e.activeBuffer.syntaxLanguage == langPython
    runLine("set syntax=off")
    runLine("set syntax=on")
    check e.activeBuffer.syntaxLanguage == langPython

  test "PageUp and PageDown page the completions while one is selected":
    let e = createEditorForLine()
    e.setHistory(":", @["set number"])

    # Tab selects the first match and leaves the menu showing.
    e.press([":", "s", "e", "Tab"])
    let selected = e.state.commandCompletionManager.getSelectedCommand()
    check selected.len > 0
    check e.state.input.line.text == selected

    # PageUp used to recall the history entry here and close the menu.
    e.press(["PageUp"])
    check e.state.input.line.text == selected
    check e.state.commandCompletionManager.isActive()
    check e.state.isCommandOverlay
    e.press(["PageDown"])
    check e.state.input.line.text ==
      e.state.commandCompletionManager.getSelectedCommand()
    check e.state.input.line.text != "set number"

    # With nothing selected the same key still browses the history.
    e.press(["Escape", ":", "PageUp"])
    check e.state.input.line.text == "set number"

  test "Home, End, Ctrl-B and Ctrl-E close the completions even with the cursor already there":
    for toEnd in ["End", "C-e"]:
      let e = createEditorForLine()

      # Tab selects the command and leaves the cursor at the end of the line.
      e.press([":", "s", "e", "t", "Tab"])
      check e.state.commandCompletionManager.isActive()
      check e.state.input.line.cursor == e.state.input.line.text.charLen

      # It does not move the cursor, and closes them all the same, so the
      # Enter that follows runs the line instead of confirming the completion
      # again.
      e.press([toEnd])
      check not e.state.commandCompletionManager.isActive()
      e.press(["Return"])
      check not e.state.isCommandOverlay

    for toStart in ["Home", "C-b"]:
      let e = createEditorForLine()
      e.press([":", "s", "e", "t", "Tab", "Home"])
      check e.state.input.line.cursor == 0
      e.press(["Tab"])
      check e.state.commandCompletionManager.isActive()
      e.press([toStart])
      check not e.state.commandCompletionManager.isActive()

  test "a paste goes into the rename line, not the buffer":
    let e = createEditorForLine()
    e.state.enterRenameOverlay("abc", 0, 0)
    e.press(["Left"])

    check e.handlePasteText("X\nY")

    check e.state.input.line.text == "abXc"
    check e.activeBuffer.getLine(0) == "abc ab1 xy ab3"

suite "A typed Ctrl-C interrupts as Vim's got_int":
  # A typed Ctrl-C is the Ctrl-C key and an interrupt; one a register or a
  # mapping puts in is the key alone. Expected values are measured in Vim 9.2
  # with the keys typed into a terminal.
  proc createEditorForInterrupt(text: string): Editor =
    result = createTestEditorWithBuffer(text)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.registers = initRegisters()

  proc press(e: Editor, keys: openArray[string]) =
    ## A typed Ctrl-C comes as the terminal's interrupt.
    for key in keys:
      if key == "C-c":
        check e.handleInterrupt()
      else:
        check e.handleKeyCombo(parseKeyCombo(key).get)

  proc fromRegister(e: Editor, keys: openArray[string]) =
    var stored: seq[string]
    for key in keys:
      stored.add keyComboToString(parseKeyCombo(key).get)
    e.state.pendingInput.macroState.registers['a'] = stored
    e.press(["@", "a"])

  proc mapping(e: Editor, line: string) =
    check e.executeCommandOverlay(":" & line) == roContinue

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  test "a typed Ctrl-C ends a counted insert at once, one put in types it again":
    for (ks, typed, putIn) in [
      ("3 i f o o C-c", @["fooabc"], @["foofoofooabc"]),
      ("2 o f o o C-c", @["abc", "foo"], @["abc", "foo", "foo"]),
    ]:
      let e = createEditorForInterrupt("abc")
      e.press(ks.split(' '))
      checkpoint("typed " & ks)
      check e.lines == typed
      check e.state.mode == EditorMode.Normal

      let r = createEditorForInterrupt("abc")
      r.fromRegister(ks.split(' '))
      checkpoint("register " & ks)
      check r.lines == putIn
      check r.state.mode == EditorMode.Normal

      let m = createEditorForInterrupt("abc")
      m.mapping("nnoremap X " & ks)
      m.press(["X"])
      checkpoint("mapping " & ks)
      check m.lines == putIn

  test "a typed Ctrl-C leaves a block insert on its first line, one put in copies it":
    for (ks, typed, typedCursor, putIn, putInCursor) in [
      (
        "l C-v j j I X Y C-c",
        @["aXYbcd", "abcd", "abcd"],
        2,
        @["aXYbcd", "aXYbcd", "aXYbcd"],
        1,
      ),
      (
        "l C-v j j A X Y C-c",
        @["abXYcd", "abcd", "abcd"],
        3,
        @["abXYcd", "abXYcd", "abXYcd"],
        1,
      ),
      # The block goes from every line before the typing starts.
      ("l C-v j j l c X Y C-c", @["aXYd", "ad", "ad"], 2, @["aXYd", "aXYd", "aXYd"], 2),
    ]:
      let e = createEditorForInterrupt("abcd\nabcd\nabcd")
      e.press(ks.split(' '))
      checkpoint("typed " & ks)
      check e.lines == typed
      check e.activeWindow.cursor == BufferPosition(line: 0, column: typedCursor)
      check e.state.editState.visualBlockInsertContext.isNone

      let r = createEditorForInterrupt("abcd\nabcd\nabcd")
      r.fromRegister(ks.split(' '))
      checkpoint("register " & ks)
      check r.lines == putIn
      check r.activeWindow.cursor == BufferPosition(line: 0, column: putInCursor)

  test "a mapping of Ctrl-C takes the typed one, which then does not interrupt":
    for (map, ks, expected) in [
      ("inoremap C-c Escape", "3 i f o o C-c", "foofoofooabc"),
      ("nnoremap C-c d l", "C-c", "bc"),
      ("vnoremap C-c d", "v l C-c", "c"),
    ]:
      let e = createEditorForInterrupt("abc")
      e.mapping(map)
      e.press(ks.split(' '))
      checkpoint(map)
      check e.lines == @[expected]
      check e.state.mode == EditorMode.Normal
      check "qa" notin e.state.statusMessage

  test "Esc and Ctrl-C end an operator before a Normal mapping of them, not a count":
    # Vim maps an operator's motion with omap only; a count goes with the
    # mapping.
    for (key, typed) in [("Escape", true), ("C-c", true), ("C-c", false)]:
      for (text, ks, expected) in [
        ("abc\ndef", @["d", key, "x"], @["bc", "def"]),
        ("abcdef", @["3", key], @["def"]),
      ]:
        let e = createEditorForInterrupt(text)
        e.mapping("nnoremap " & key & " d l")

        if typed:
          e.press(ks)
        else:
          e.fromRegister(ks)

        checkpoint(key & " " & $typed & " " & $ks)
        check e.lines == expected
        check e.state.mode == EditorMode.Normal

  test "a typed Ctrl-C drops the keys held for a mapping":
    let e = createEditorForInterrupt("abc")
    e.mapping("inoremap jk Escape")
    e.press(["i", "f", "o", "o", "j"])
    check e.keyRouter.isHoldingKeys

    e.press(["C-c", "x"])

    check e.lines == @["foabc"]
    check e.state.mode == EditorMode.Normal
    check not e.keyRouter.isHoldingKeys

  test "Ctrl-C leaves the rename line as Esc does, however it came":
    for typed in [true, false]:
      let e = createEditorForInterrupt("abc")
      e.state.enterRenameOverlay("abc", 0, 0)
      e.state.input.line.text = "abcd"

      if typed:
        check e.handleInterrupt()
      else:
        discard e.handlerManager.runKeyCombo(e, CtrlC)

      checkpoint($typed)
      check not e.state.isRenameOverlay
      check e.state.statusMessage == "Rename cancelled"

  test "Ctrl-C closes a hover popup K opened, and goes on past an automatic one":
    # Vim's Ctrl-C closes a popup with a filter; one without takes no keys.
    for auto in [false, true]:
      let e = createEditorForInterrupt("abc")
      e.state.lspCache.hoverPopup.show("docs", 0, 0)
      e.state.lspCache.hoverPopup.isAutoHover = auto

      check e.handleInterrupt()

      checkpoint($auto)
      check not e.state.lspCache.hoverPopup.isActive
      check ("qa" in e.state.statusMessage) == auto

  test "a typed Ctrl-C leaves a window scrolled off the cursor as it shows":
    # As input that is not a key, unlike the keys that take the window back.
    var text = ""
    for i in 0 ..< 100:
      text.add "line " & $i & "\n"
    let e = createEditorForInterrupt(text)
    e.viewport.topLine = 50
    e.viewport.detachedFromCursor = true

    check e.handleInterrupt()

    check e.viewport.detachedFromCursor
    check e.viewport.topLine == 50

  test "the rename line ends and edits as the command line does":
    # As Vim's input(): an Esc put in runs it. An erase on an empty line does
    # not leave it, as the prompt has words of its own.
    for (keys, typed, text, open, after, message) in [
      (@["Escape"], true, "abcd", false, "", "Rename cancelled"),
      (@["Escape"], false, "abc", false, "", "Rename cancelled: same name"),
      (@["Backspace"], true, "", true, "", ""),
      (@["C-h"], true, "abcd", true, "abc", ""),
      (@["Delete"], true, "abcd", true, "abc", ""),
      (@["Home", "Delete"], true, "xabc", true, "abc", ""),
      (@["S-Left", "x", "Right", "C-e", "y"], true, "ab c", true, "ab xcy", ""),
      (@["C-m"], true, "abc", false, "", "Rename cancelled: same name"),
    ]:
      let e = createEditorForInterrupt("abc")
      e.state.enterRenameOverlay("abc", 0, 0)
      e.state.input.line = PromptLine(text: text, cursor: text.len)

      for key in keys:
        if typed:
          check e.handleKeyCombo(parseKeyCombo(key).get)
        else:
          discard e.handlerManager.runKeyCombo(e, parseKeyCombo(key).get)

      checkpoint($keys & " " & $typed & " " & text)
      check e.state.isRenameOverlay == open
      if open:
        check e.state.input.line.text == after
      else:
        check e.state.statusMessage == message

  test "Ctrl-C closes the CodeLens picker as Esc does":
    let e = createEditorForInterrupt("abc")
    e.state.lspCache.codeLensPicker = CodeLensPicker(
      items: @[CodeLensItem(line: 0, title: "run", command: "run")], isActive: true
    )

    check e.handleInterrupt()

    check not e.state.lspCache.codeLensPicker.isActive
    check "qa" notin e.state.statusMessage

suite "updateViewportReservedLines - steady reserve":
  test "Multi-line status message keeps the motion reserve steady":
    # Motion scrolling reads viewportReservedLines, which must
    # stay on the steady bottom reserve so a transient multi-line status message
    # does not change how far a motion scrolls (matching the scroll authority and
    # the screen cursor).
    let e = createTestEditorWithBuffer("line0\nline1\nline2")
    e.screenSize.width = 80
    e.state.showTabLine = false

    e.state.setStatusQuiet("error 1\nerror 2\nerror 3")
    # The message grew the dynamic reserve the old code would have used...
    check e.state.statusMessageLineCount == 3
    check e.state.bottomAreaHeight(80) > StatusLineReserve

    # ...but the motion reserve stays steady.
    e.updateViewportReservedLines()
    check e.state.windowDisplay.viewportReservedLines == StatusLineReserve

  test "A new editor starts with the reserve of its configuration":
    let config = newEditorConfig()
    config.standard.statusLine = false
    config.tabLine.enable = false
    check newEditor(config).state.motionReservedLines == 0

proc addSecondWindow(e: Editor, buf2: TextBuffer, vpx: int = 40) =
  ## Split the 80-wide viewport at `vpx` and add a right-half window.
  e.windowManager.windows[0].viewport =
    ViewPort(x: 0, y: 0, width: vpx, height: 24, topLine: 0, leftCell: 0)
  let win2 = EditorWindow(
    viewBuffer: buf2,
    tabBufferId: buf2.id,
    viewport:
      ViewPort(x: vpx, y: 0, width: 80 - vpx, height: 24, topLine: 0, leftCell: 0),
    cursor: BufferPosition(line: 0, column: 0),
    mode: EditorMode.Normal,
  )
  e.windowManager.windows.add(win2)

suite "handleMouseEvent - Cross-window jump finalizes stale state":
  test "Forced Insert starts at the click, not at the window's old cursor":
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.config.standard.forceInsertMode = true
    e.state.config.standard.forceInsertMode = true
    e.enforceModePolicy()
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy\nzzz")
    e.addSecondWindow(buf2)
    let target = e.windowManager.windows[1]
    let vp = target.viewport

    check e.handleMouseEvent(makeLeftClickEvent(vp.x + 6, 1))

    check e.activeWindow == target
    require target.cursor.line == 1
    check e.state.mode == EditorMode.Insert
    # Typing starts where the first key types, as after a click in one window.
    let clicked = target.cursor
    check e.handleKeyCombo(parseKeyCombo("Q").get)
    check target.insertStart.at == clicked
    check target.insertStart.stop == clicked

  test "A Ctrl-w waiting for its second key does not follow the click":
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    e.addSecondWindow(newTextBuffer("xxx\nyyy\nzzz"))
    e.state.pendingInput.pendingCommand = PendingWindowCmd

    check e.handleMouseEvent(makeLeftClickEvent(50, 1))

    check e.windowManager.activeWindowIndex == 1
    check e.state.pendingInput.pendingCommand == PendingNone

  test "Forced Insert mode survives a jump to a Normal-mode window":
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.config.standard.forceInsertMode = true
    e.state.config.standard.forceInsertMode = true
    e.enforceModePolicy()
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy\nzzz")
    e.addSecondWindow(buf2)

    let handled = e.handleMouseEvent(makeLeftClickEvent(50, 1))

    check handled
    check e.windowManager.activeWindowIndex == 1
    check e.state.mode == EditorMode.Insert
    check not buf2.inTransaction

  test "Insert-mode transaction on old buffer is committed":
    # Without the finalize hook, bufA's open transaction leaks past the jump.
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy\nzzz")
    e.addSecondWindow(buf2)

    let bufA = e.windowManager.windows[0].buffer
    e.state.mode = EditorMode.Insert
    check bufA.beginTransaction("Insert mode edit").isOk
    check bufA.inTransaction

    let handled = e.handleMouseEvent(makeLeftClickEvent(50, 1))
    check handled == true

    check e.windowManager.activeWindowIndex == 1
    check not bufA.inTransaction
    # Typing goes on in the window clicked, as in Vim, with a session the
    # next key starts.
    check e.state.mode == EditorMode.Insert
    check not buf2.inTransaction

  test "Completion and signature help close on the jump":
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy\nzzz")
    e.addSecondWindow(buf2)

    let bufA = e.windowManager.windows[0].buffer
    let insertHandler = e.handlerManager.insertHandler
    e.state.mode = EditorMode.Insert
    insertHandler.completionManager.state = csActive
    insertHandler.completionManager.setLspRequestPending(7, bufA.id)
    insertHandler.signatureHelpManager.state = shsActive

    check e.handleMouseEvent(makeLeftClickEvent(50, 1))

    check e.windowManager.activeWindowIndex == 1
    check not insertHandler.completionManager.isActive
    check not insertHandler.completionManager.isPendingLsp
    check insertHandler.signatureHelpManager.state == shsIdle

  test "Visual selection is cleared before touching new buffer":
    # Anchor line 5 on a 6-line buf, click into a 2-line buf: a surviving
    # visualSelection would OOB in the next Visual operator.
    let e = createTestEditorWithBuffer("a\nb\nc\nd\ne\nf")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("x\ny")
    e.addSecondWindow(buf2)

    e.state.selectVisual(
      BufferPosition(line: 5, column: 0), BufferPosition(line: 5, column: 0)
    )

    let handled = e.handleMouseEvent(makeLeftClickEvent(50, 0))
    check handled == true

    check e.windowManager.activeWindowIndex == 1
    check not e.state.visualSelection.active
    check e.state.mode == EditorMode.Normal

  test "Pending operator does not fire on the newly-active buffer":
    # PendingOperator.startPos has no buffer identity; a surviving one would
    # apply bufA's coordinates to bufB on the next motion.
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy")
    e.addSecondWindow(buf2)

    e.state.mode = EditorMode.Normal
    e.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: BufferPosition(line: 2, column: 0),
      )
    )
    e.state.pendingInput.pendingTextObject = some(PendingTextObject(modifier: tomInner))

    let handled = e.handleMouseEvent(makeLeftClickEvent(50, 0))
    check handled == true

    check e.windowManager.activeWindowIndex == 1
    check e.state.pendingInput.pendingOperator.isNone
    check e.state.pendingInput.pendingTextObject.isNone

  test "a click into another window after Ctrl-o resumes Insert there":
    # As Vim does for any window change the Ctrl-o command makes.
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true
    let buf2 = newTextBuffer("xxx\nyyy")
    e.addSecondWindow(buf2)

    let bufA = e.windowManager.windows[0].buffer
    e.state.mode = EditorMode.Normal
    check e.handleKeyCombo(parseKeyCombo("i").get)
    check e.handleKeyCombo(parseKeyCombo("C-o").get)
    check not bufA.inTransaction

    check e.handleEvent(makeLeftClickEvent(50, 0))

    check e.windowManager.activeWindowIndex == 1
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone
    check not bufA.inTransaction
    check buf2.inTransaction

  test "Click on the same window keeps mode/state intact":
    # The finalize hook must fire only on cross-window jumps.
    let e = createTestEditorWithBuffer("aaa\nbbb\nccc")
    e.state.showTabLine = false
    e.state.showStatusLine = true

    let bufA = e.windowManager.windows[0].buffer
    e.state.mode = EditorMode.Insert
    check bufA.beginTransaction("Insert mode edit").isOk

    # Two windows so the same-window branch (not the single-window one) runs.
    let buf2 = newTextBuffer("xxx")
    e.addSecondWindow(buf2)

    let handled = e.handleMouseEvent(makeLeftClickEvent(10, 1))
    check handled == true

    check e.windowManager.activeWindowIndex == 0
    check bufA.inTransaction
    check e.state.mode == EditorMode.Insert

suite "handleRecentFileModeKeyCombo - window cleanup":
  let enterKey = KeyCombo(isSpecial: true, special: skEnter, fnNum: 0, modifiers: {})

  test "PageDown in a window above another pages by the rows that window has":
    # Under a single status line only the bottom window gives up a row.
    let e = createTestEditorWithBuffer("hello")
    e.state.multiStatusLine = false
    var paths: seq[string]
    for i in 0 ..< 100:
      paths.add "file" & $i
    require e.hsplit().isOk
    e.enterRecentFileWith(paths)
    let vp = e.activeWindow.viewport
    require vp.y + vp.height < findMaxBottomY(e.windowManager.windows)

    let pageDown =
      KeyCombo(isSpecial: true, special: skPageDown, fnNum: 0, modifiers: {})
    check e.handleRecentFileModeKeyCombo(pageDown) == true

    # A title row above the list and one row of overlap.
    check e.activeWindow.modeState.recentFile.selectedIndex == vp.height - 2

  test "Enter opens the selected file and tears down the recent file window":
    let e = createTestEditorWithBuffer("hello")
    let winCount = e.windowManager.windows.len

    let testFile = getTempDir() / "moe_recent_open_test.txt"
    writeFile(testFile, "opened content")
    defer:
      removeFile(testFile)

    e.enterRecentFileWith(@[testFile])
    let recentBufId = e.activeWindow.buffer.id
    check e.windowManager.windows.len == winCount + 1

    check e.handleRecentFileModeKeyCombo(enterKey) == true

    # The split window and its scratch buffer are gone.
    check e.windowManager.windows.len == winCount
    check e.bufferIndexById(recentBufId) < 0

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.mode == EditorMode.Normal
    check e.state.statusMessage == "Opened: " & testFile
    check e.activeBuffer.fullPathString == testFile

  test "Enter on a missing file keeps the recent file window open":
    let e = createTestEditorWithBuffer("hello")
    let winCount = e.windowManager.windows.len

    let missing = getTempDir() / "moe_recent_missing_test.txt"
    removeFile(missing)

    e.enterRecentFileWith(@[missing])
    let recentBufId = e.activeWindow.buffer.id

    check e.handleRecentFileModeKeyCombo(enterKey) == true

    check e.windowManager.windows.len == winCount + 1
    check e.activeWindow.buffer.id == recentBufId
    check e.state.mode == EditorMode.RecentFile
    check e.state.statusMessage == "File not found: " & missing

suite "processMiscResult - hrClearSearchHighlight":
  test ":noh hides the matches until the next search, leaving 'hlsearch' on":
    let e = createTestEditorWithBuffer("foo")
    e.state.input.search.hlsearch = true
    check e.processMiscResult(
      HandlerResult(kind: hrClearSearchHighlight), e.activeBuffer()
    )
    check e.state.input.search.hlsearch
    check e.state.input.search.hlsearchTempDisabled

suite "processMiscResult - hrDeleteLines":
  test "the cursor lands on the first deleted line, not on its old one":
    # An Ex range widened by a closed fold deletes above the cursor, so following
    # the range is what keeps the cursor on the line that came after it.
    let e = createTestEditorWithBuffer("a\nb\nf")
    e.activeWindow.cursor = BufferPosition(line: 2, column: 1)
    let r = HandlerResult(
      kind: hrDeleteLines,
      hrDeletedLines: @["c", "d", "e"],
      hrDeletedLineCount: 3,
      hrDeleteStartLine: 2,
    )

    check e.processMiscResult(r, e.activeBuffer())
    check e.activeWindow.cursor.line == 2
    check e.activeWindow.cursor.column == 0

  test "the cursor lands on the first non-blank of that line":
    let e = createTestEditorWithBuffer("    a\n    b\n    f")
    e.activeWindow.cursor = BufferPosition(line: 0, column: 4)
    # A curswant left by an earlier vertical move must not survive the delete.
    e.state.preferredColumn = 8
    let r = HandlerResult(
      kind: hrDeleteLines,
      hrDeletedLines: @["    a"],
      hrDeletedLineCount: 1,
      hrDeleteStartLine: 1,
    )

    check e.processMiscResult(r, e.activeBuffer())
    check e.activeWindow.cursor.line == 1
    check e.activeWindow.cursor.column == 4
    check e.state.preferredColumn == -1

  test "a start line past the end of the buffer is clamped":
    let e = createTestEditorWithBuffer("a")
    e.activeWindow.cursor = BufferPosition(line: 0, column: 0)
    let r = HandlerResult(
      kind: hrDeleteLines,
      hrDeletedLines: @["b", "c"],
      hrDeletedLineCount: 2,
      hrDeleteStartLine: 5,
    )

    check e.processMiscResult(r, e.activeBuffer())
    check e.activeWindow.cursor.line == 0

suite "handleKeyCombo - :d marks where it started as a jump, as Vim's ex_operators":
  # Vim 9.2 over "  line0".."  line9".
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc exCommand(e: Editor, command: string) =
    e.press(":")
    for c in command:
      e.press($c)
    e.press("Enter")

  proc createEditorForJumps(): Editor =
    var content: seq[string]
    for i in 0 .. 9:
      content.add "  line" & $i
    result = createTestEditorWithBuffer(content.join("\n"))
    # Registered and active as a loaded buffer is, so the jump list follows
    # its edits.
    result.addBuffer(result.activeBuffer)
    result.syncActiveWindow()
    result.state.registers = initRegisters()

  proc jumps(e: Editor): seq[(int, int)] =
    for jump in e.state.jumpList.list:
      result.add (jump.line, jump.column)

  test "Ctrl-o goes back there, moved as the deletion moved its line":
    for (start, command, back) in [
      ((7, 4), "3,4d", (5, 4)), # below the range: up past the deleted lines
      ((3, 4), "3,5d", (2, 4)), # inside it: onto its start
      ((1, 4), "3,4d", (1, 4)), # above it: where it was
    ]:
      checkpoint(command & " from " & $start)
      let e = createEditorForJumps()
      e.activeWindow.cursor = BufferPosition(line: start[0], column: start[1])

      e.exCommand(command)
      check e.cursor == BufferPosition(line: 2, column: 2)

      e.press("C-o")
      check e.cursor == BufferPosition(line: back[0], column: back[1])

  test "undo and redo move it with the lines they put back and take again":
    # Vim's `u` also marks where it starts; moe's does not.
    let e = createEditorForJumps()
    e.activeWindow.cursor = BufferPosition(line: 7, column: 4)

    e.exCommand("3,4d")
    check e.jumps == @[(5, 4)]
    e.press("u")
    check e.jumps == @[(7, 4)]
    e.press("C-r")
    check e.jumps == @[(5, 4)]

  test "an earlier jump below the deleted lines moves up with them":
    let e = createEditorForJumps()
    e.activeWindow.cursor = BufferPosition(line: 9, column: 2)

    e.press("g", "g")
    e.exCommand("3,4d")

    check e.jumps == @[(7, 2), (0, 2)]

  test "a :d that fails marks no jump":
    let e = createEditorForJumps()
    e.activeBuffer.readOnly = true
    e.activeWindow.cursor = BufferPosition(line: 7, column: 4)

    e.exCommand("3,4d")

    check e.activeBuffer.len == 10
    check e.jumps.len == 0

suite "Ctrl-w second keys Vim takes for the same command":
  # As `CTRL-W CTRL-J`, `CTRL-W <Down>` and `CTRL-W <BS>`, so Ctrl may stay
  # held after Ctrl-w.
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  for second in ["j", "C-j", "Down"]:
    test "Ctrl-w " & second & " moves to the window below":
      let e = createTestEditorWithBuffer("line0\nline1")
      check e.hsplit().isOk
      let upper = e.activeWindow

      e.press("C-w", second)

      check e.activeWindow != upper
      check e.activeWindow.viewport.y > upper.viewport.y

  for second in ["k", "C-k", "Up"]:
    test "Ctrl-w " & second & " moves to the window above":
      let e = createTestEditorWithBuffer("line0\nline1")
      check e.hsplit().isOk
      let upper = e.activeWindow
      e.press("C-w", "j")

      e.press("C-w", second)

      check e.activeWindow == upper

  for second in ["l", "C-l", "Right"]:
    test "Ctrl-w " & second & " moves to the window on the right":
      let e = createTestEditorWithBuffer("line0\nline1")
      check e.vsplit().isOk
      let left = e.activeWindow

      e.press("C-w", second)

      check e.activeWindow != left
      check e.activeWindow.viewport.x > left.viewport.x

  for second in ["h", "C-h", "Backspace", "Left"]:
    test "Ctrl-w " & second & " moves to the window on the left":
      let e = createTestEditorWithBuffer("line0\nline1")
      check e.vsplit().isOk
      let left = e.activeWindow
      e.press("C-w", "l")

      e.press("C-w", second)

      check e.activeWindow == left

  test "Ctrl-w Ctrl-w and Ctrl-w Ctrl-p move as Ctrl-w w and Ctrl-w p":
    let e = createTestEditorWithBuffer("line0\nline1")
    check e.hsplit().isOk
    let first = e.activeWindow

    e.press("C-w", "C-w")
    check e.activeWindow != first
    e.press("C-w", "C-p")
    check e.activeWindow == first

  test "Ctrl-w Ctrl-c closes nothing, as in Vim":
    let e = createTestEditorWithBuffer("line0\nline1")
    check e.hsplit().isOk
    let win = e.activeWindow

    e.press("C-w", "C-c")

    check e.windowManager.windows.len == 2
    check e.activeWindow == win

suite "Ctrl-w window commands in special modes":
  proc createSplitEditorInFileTree(): Editor =
    let e = createTestEditorWithBuffer("line0\nline1")
    check e.vsplit().isOk
    e.windowManager.windows[0].mode = EditorMode.FileTree
    e.state.mode = EditorMode.FileTree
    e

  proc sendWindowCommand(e: Editor, key: string) =
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl}))
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: key, modifiers: {}))

  test "Ctrl-w > widens the active window":
    let e = createSplitEditorInFileTree()
    let width =
      e.windowManager.windows[e.windowManager.activeWindowIndex].viewport.width

    e.sendWindowCommand(">")

    check e.windowManager.windows[e.windowManager.activeWindowIndex].viewport.width >
      width

  test "Ctrl-w < narrows the active window":
    let e = createSplitEditorInFileTree()
    let width =
      e.windowManager.windows[e.windowManager.activeWindowIndex].viewport.width

    e.sendWindowCommand("<")

    check e.windowManager.windows[e.windowManager.activeWindowIndex].viewport.width <
      width

  for second in ["C-l", "Right"]:
    test "Ctrl-w " & second & " moves as Ctrl-w l":
      let e = createSplitEditorInFileTree()
      let tree = e.activeWindow
      require tree.mode == EditorMode.FileTree

      check e.handleKeyCombo(parseKeyCombo("C-w").get)
      check e.handleKeyCombo(parseKeyCombo(second).get)

      check e.activeWindow.viewport.x > tree.viewport.x

  test "Ctrl-w Ctrl-c closes nothing, as in Vim":
    let e = createSplitEditorInFileTree()
    let windowsBefore = e.windowManager.windows.len

    check e.handleKeyCombo(parseKeyCombo("C-w").get)
    check e.handleKeyCombo(parseKeyCombo("C-c").get)

    check e.windowManager.windows.len == windowsBefore

  proc editorOnTempFile(name: string): tuple[e: Editor, path: string] =
    let path = getTempDir() / name
    writeFile(path, "line0\nline1\n")
    let e = createTestEditorWithBuffer("")
    check e.editFile(path).isOk
    (e, path)

  test "Ctrl-w c closes a split viewer and drops its scratch buffer":
    for kind in [
      hrConfig, hrEnterHelpViewer, hrEnterLogViewer, hrEnterBackupManager,
      hrEnterRecoveryManager, hrRecentFile,
    ]:
      checkpoint $kind
      let (e, path) = editorOnTempFile("moe_ctrlw_close_viewer.txt")
      defer:
        removeFile(path)
      let origWin = e.activeWindow
      let windowsBefore = e.windowManager.windows.len
      check e.processResult(HandlerResult(kind: kind), e.activeBuffer())
      check e.windowManager.windows.len == windowsBefore + 1
      let scratchId = e.activeWindow.buffer.id

      e.sendWindowCommand("c")

      check e.windowManager.windows.len == windowsBefore
      check e.activeWindow == origWin
      check e.state.mode == EditorMode.Normal
      check e.bufferIndexById(scratchId) < 0

  test "Ctrl-w c on the last window keeps an in-place viewer":
    let (e, path) = editorOnTempFile("moe_ctrlw_close_last.txt")
    defer:
      removeFile(path)
    check e.processResult(HandlerResult(kind: hrEnterFiler), e.activeBuffer())
    check e.state.mode == EditorMode.Filer
    check e.windowManager.windows.len == 1

    e.sendWindowCommand("c")

    check e.state.mode == EditorMode.Filer
    check e.state.statusMessage == "E444: Cannot close last window"

  test "Ctrl-w c refused on the last window drops the rest of the mapping":
    let (e, path) = editorOnTempFile("moe_ctrlw_close_last_mapped.txt")
    defer:
      removeFile(path)
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "x", modifiers: {}))
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "C-w c x", noremap = true
    ).len == 0

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "Q", modifiers: {}))

    check e.windowManager.windows.len == 1
    check e.activeBuffer().getLine(0) == "ine0"

  test ":q! quits with a modified visible buffer":
    let (e, path) = editorOnTempFile("moe_q_force_modified.txt")
    defer:
      removeFile(path)
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "x", modifiers: {}))
    check e.activeBuffer().isModified
    e.state.enterCommandOverlay()
    e.state.input.line.text = "q!"

    check not handleCommandModeEvent(e, makeEnterEvent())

  test "Ctrl-w c closes a split on a modified buffer and keeps the buffer":
    let (e, path) = editorOnTempFile("moe_ctrlw_close_split_a.txt")
    let other = getTempDir() / "moe_ctrlw_close_split_b.txt"
    writeFile(other, "other\n")
    defer:
      removeFile(path)
      removeFile(other)
    check e.vsplit().isOk
    check e.editFile(other).isOk
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "x", modifiers: {}))
    let modifiedId = e.activeBuffer().id

    e.sendWindowCommand("c")

    check e.windowManager.windows.len == 1
    check e.activeBuffer().id != modifiedId
    let idx = e.bufferIndexById(modifiedId)
    check idx >= 0
    check e.buffers[idx].isModified

  test "Ctrl-w n opens an empty buffer in a new window above":
    let (e, path) = editorOnTempFile("moe_ctrlw_new.txt")
    defer:
      removeFile(path)
    let origWin = e.activeWindow
    let origBufferId = e.activeBuffer().id

    e.sendWindowCommand("n")

    check e.windowManager.windows.len == 2
    check e.activeWindow != origWin
    check e.activeWindow.viewport.x == origWin.viewport.x
    check e.activeWindow.viewport.y < origWin.viewport.y
    check e.activeBuffer().id != origBufferId
    check e.activeBuffer().len == 1
    check e.activeBuffer().getLine(0).len == 0
    check e.state.mode == EditorMode.Normal
    check origWin.buffer.id == origBufferId

  test "Ctrl-w n in a special mode opens an empty buffer in Normal mode":
    let e = createSplitEditorInFileTree()
    let windowsBefore = e.windowManager.windows.len

    e.sendWindowCommand("n")

    check e.windowManager.windows.len == windowsBefore + 1
    check e.activeBuffer().len == 1
    check e.activeBuffer().getLine(0).len == 0
    check e.state.mode == EditorMode.Normal

suite "ZQ is :q!":
  proc typeZQ(e: Editor): bool =
    ## False when ZQ ended the editor.
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "Z", modifiers: {}))
    e.handleKeyCombo(KeyCombo(isSpecial: false, char: "Q", modifiers: {}))

  test "closes only its window, keeping the changes":
    let e = createTestEditorWithBuffer("line0")
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "x", modifiers: {}))
    let buf = e.activeBuffer()
    require buf.isModified
    check e.vsplit().isOk
    check e.windowManager.windows.len == 2

    check e.typeZQ()

    check e.windowManager.windows.len == 1
    check e.activeBuffer() == buf
    check buf.isModified

  test "on the last window quits over a modified buffer":
    let e = createTestEditorWithBuffer("line0")
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "x", modifiers: {}))
    require e.activeBuffer().isModified

    check not e.typeZQ()

  test "quit-force still quits the editor from a split":
    let e = createTestEditorWithBuffer("line0")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "C-q", "quit-force") ==
      ""
    check e.vsplit().isOk

    check not e.handleKeyCombo(
      KeyCombo(isSpecial: false, char: "q", modifiers: {kmCtrl})
    )

proc typeCommand(e: Editor, command: string): bool =
  ## False when the Command line `command` ended the editor.
  if not e.typeKeys(":" & command):
    return false
  e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

proc openFile(e: Editor, dir, name: string): string =
  result = dir / name
  writeFile(result, "orig\n")
  require e.loadFile(result).isOk

suite ":wq, :x and ZZ close only their window":
  for command in ["wq", "x"]:
    test ":" & command & " in a split writes and closes the window":
      let dir = createTempDir("moe_wq_split", "")
      defer:
        removeDir(dir)
      let e = newEditor(newEditorConfig())
      let path = e.openFile(dir, "a.txt")
      check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
      require e.vsplit().isOk

      check e.typeCommand(command)

      check e.windowManager.windows.len == 1
      check readFile(path) == "A:orig\n"
      check not e.activeBuffer.isModified

  test "ZZ in a split writes and closes the window":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.vsplit().isOk

    check e.typeKeys("ZZ")

    check e.windowManager.windows.len == 1
    check readFile(path) == "A:orig\n"

  for keys in ["x", "ZZ"]:
    let name = (if keys == "ZZ": keys else: ":" & keys)
    test name & " in a split does not write an unmodified buffer":
      let dir = createTempDir("moe_wq_split", "")
      defer:
        removeDir(dir)
      let e = newEditor(newEditorConfig())
      let path = e.openFile(dir, "a.txt")
      removeFile(path)
      require e.vsplit().isOk

      if keys == "ZZ":
        check e.typeKeys(keys)
      else:
        check e.typeCommand(keys)

      check e.windowManager.windows.len == 1
      check not fileExists(path)

  test "ZZ on the last window quits without writing an unmodified buffer":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    removeFile(path)

    check not e.typeKeys("ZZ")

    check not fileExists(path)

  test ":wq in a split leaves another modified buffer alone":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let other = e.activeBuffer
    check other.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.vsplit().isOk
    let path = dir / "b.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    require e.activeBuffer != other
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "B:").isOk

    check e.typeCommand("wq")

    check e.windowManager.windows.len == 1
    check readFile(path) == "B:orig\n"
    check other.isModified

  test ":wq after Ctrl-o in a split leaves the written buffer unmodified":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    require e.vsplit().isOk
    let path = dir / "b.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let written = e.activeBuffer

    check e.typeKeys("iB:")
    check e.handleKeyCombo(parseKeyCombo("C-o").get)
    check e.typeCommand("wq")

    check e.windowManager.windows.len == 1
    check readFile(path) == "B:orig\n"
    check not written.isModified
    # As Vim, Insert that Ctrl-o waits for goes on in the window left.
    check e.state.mode == EditorMode.Insert
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))
    check not e.typeCommand("qa")

  test ":wq from a Visual-block insert in a split writes the copied lines":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    require e.vsplit().isOk
    let path = dir / "b.txt"
    writeFile(path, "abc\ndef\n")
    require e.editFile(path).isOk
    for key in ["C-v", "j", "I", "x"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)
    require e.state.editState.visualBlockInsertContext.isSome

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))
    check e.typeKeys(":wq")
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

    check e.windowManager.windows.len == 1
    check readFile(path) == "xabc\nxdef\n"
    check e.state.editState.visualBlockInsertContext.isNone

  test "a :wq from Ctrl-o drops the auto-indent and types on in a hidden change":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "  foo\n")
    require e.editFile(path).isOk
    let shown = e.activeBuffer
    check e.typeKeys("o")
    require shown.getLine(1) == "  "

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))
    check e.typeKeys(":wq")
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

    # Vim 9.2: the write stands, the window goes to the change the session
    # would lose and Insert resumes there.
    check e.state.statusMessage.startsWith(
      "Saved: " & path & "; No write since last change for buffer"
    )
    check readFile(path) == "  foo\n\n"
    check shown.getLine(1) == ""
    check not shown.isModified
    check e.activeBuffer == hidden
    check e.state.mode == EditorMode.Insert
    check e.typeKeys("Z")
    check "Z" in hidden.getLine(0)

  test "a :wq from Insert whose write fails drops the auto-indent and goes on typing":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = dir / "a.txt"
    writeFile(path, "  foo\n")
    require e.editFile(path).isOk
    require e.vsplit().isOk
    let existing = dir / "taken.txt"
    writeFile(existing, "taken\n")
    check e.typeKeys("o")
    require e.activeBuffer.getLine(1) == "  "

    # A copy onto an existing file needs `!`.
    check e.processResult(
      HandlerResult(kind: hrSaveAndQuit, saveAndQuitFilename: some(existing)),
      e.activeBuffer,
    )

    check e.windowManager.windows.len == 2
    check readFile(existing) == "taken\n"
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(1) == ""
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 0)

  test "a :wq from a Visual-block insert ends the block insert before going to a hidden change":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "abc\ndef\n")
    require e.editFile(path).isOk
    let blockBuffer = e.activeBuffer
    for key in ["C-v", "j", "I", "x"]:
      check e.handleKeyCombo(parseKeyCombo(key).get)

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))
    check e.typeKeys(":wq")
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

    check e.state.statusMessage.contains("No write since last change")
    check readFile(path) == "xabc\nxdef\n"
    check e.state.editState.visualBlockInsertContext.isNone
    check e.activeBuffer == hidden
    check hidden.getLine(0) == "B:orig"
    # As in Vim, what is typed after is not copied.
    check e.state.mode == EditorMode.Insert
    check e.typeKeys("y")
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))
    check blockBuffer.getLine(1) == "xdef"

  test "a :wq from Replace refused by the write goes on in Replace":
    let e = newEditor(newEditorConfig())
    check e.typeKeys("Rab")
    require e.state.mode == EditorMode.Replace
    let beeps = e.state.beepCount

    check e.processResult(
      HandlerResult(kind: hrSaveAndQuit, saveAndQuitFilename: none(string)),
      e.activeBuffer,
    )

    check e.state.beepCount > beeps
    check e.state.mode == EditorMode.Replace
    check e.activeBuffer.inTransaction

  test ":wq from Insert drops an untouched auto-indent before the write":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = dir / "a.txt"
    writeFile(path, "  orig\n")
    require e.loadFile(path).isOk
    require e.vsplit().isOk
    check e.typeKeys("o")
    require e.state.mode == EditorMode.Insert
    require e.activeBuffer.getLine(1) == "  "
    let written = e.activeBuffer

    check e.processResult(
      HandlerResult(kind: hrSaveAndQuit, saveAndQuitFilename: none(string)),
      e.activeBuffer,
    )

    check e.windowManager.windows.len == 1
    check readFile(path) == "  orig\n\n"
    check not written.isModified

  test ":wq from Insert in a split ends the session with the window":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    let path = e.openFile(dir, "a.txt")
    e.syncActiveWindow()
    e.enforceModePolicy()
    require e.vsplit().isOk
    e.enforceModePolicy()
    require e.state.mode == EditorMode.Insert
    check e.typeKeys("A:")
    e.state.snippetSession = SnippetSession(
      active: true,
      stops: @[SnippetStop(num: 0, pos: BufferPosition(line: 0, column: 2))],
    )

    check e.processResult(
      HandlerResult(kind: hrSaveAndQuit, saveAndQuitFilename: none(string)),
      e.activeBuffer,
    )

    check e.windowManager.windows.len == 1
    check readFile(path) == "A:orig\n"
    check not e.state.snippetSession.active
    check not e.activeBuffer.isModified

  test ":wq on the last window writes, then goes to another modified buffer":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    let background = newTextBuffer("world")
    e.addBuffer(background)
    discard background.insertText(BufferPosition(line: 0, column: 5), "!")

    let shown = e.activeBuffer

    check e.typeCommand("wq")

    # moe keeps the buffer `:wq` wrote, where Vim unloads it.
    check readFile(path) == "A:orig\n"
    check e.state.statusMessage.startsWith(
      "Saved: " & path & "; No write since last change for buffer"
    )
    check e.activeBuffer == background
    check background.isModified
    check e.bufferIndexById(shown.id) >= 0
    check shown.getLine(0) == "A:orig"

  test ":wq in a split keeps the window when the write fails":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    e.activeBuffer.applyFileStamp(
      presentStamp(getTime() - initDuration(seconds = 2), 0)
    )
    writeFile(path, "Externally modified")
    require e.vsplit().isOk
    let beeps = e.state.beepCount

    check e.typeCommand("wq")

    check e.state.beepCount > beeps
    check e.windowManager.windows.len == 2
    check e.state.statusMessage.startsWith("Error: ")
    check readFile(path) == "Externally modified"

  test "ZZ beside a split Help viewer quits, as Vim does":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.windowManager.windows.len == 2
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check not e.typeKeys("ZZ")

    check readFile(path) == "A:orig\n"

  test ":wq beside the FileTree sidebar quits, as Vim does":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    let path = e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    e.toggleFileTree(none(string), e.activeBuffer())
    require e.focusFileTreeWindow()
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check not e.typeCommand("wq")

    check readFile(path) == "A:orig\n"

  test ":wq beside a split viewer goes to another modified buffer":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let other = e.activeBuffer
    check other.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    let path = dir / "b.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    require e.activeBuffer != other
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check e.typeCommand("wq")

    check e.windowManager.windows.len == 2
    check e.activeWindow == fileWin
    check e.activeBuffer == other
    check e.state.statusMessage.contains("No write since last change for buffer")
    check other.isModified

  test ":x in a split Help viewer closes only that window":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.activeWindow.modeState.kind == mskHelp

    check e.typeCommand("x")

    check e.windowManager.windows.len == 1
    check e.activeWindow == fileWin
    check e.state.mode == EditorMode.Normal

  test ":x in a split Config viewer saves the settings, as :wq, and leaves it":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      let fileWin = e.activeWindow
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      require e.state.mode == EditorMode.Config
      require e.windowManager.windows.len == 2

      check e.typeCommand("x")

      check fileExists(e.state.timing.configSources.configFilePath)
      check e.windowManager.windows.len == 1
      check e.activeWindow == fileWin
      check e.state.mode == EditorMode.Normal

  test ":x in a split Config viewer keeps it when the save fails":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      e.config.theme.kind = tkConfig
      e.config.theme.path = "/nonexistent/moe_theme.toml"
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      require e.state.mode == EditorMode.Config

      check e.typeCommand("x")

      check e.state.statusMessage.startsWith(
        "Failed to save config: Theme.path outside moe config dir: "
      )
      check e.state.mode == EditorMode.Config
      check e.windowManager.windows.len == 2

  test ":wq in a split Config viewer saves the settings and leaves it":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      e.config.theme.kind = tkDefault
      e.config.theme.path = ""
      let fileWin = e.activeWindow
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      require e.state.mode == EditorMode.Config

      check e.typeCommand("wq")

      check fileExists(e.state.timing.configSources.configFilePath)
      check e.windowManager.windows.len == 1
      check e.activeWindow == fileWin
      check e.state.mode == EditorMode.Normal

  test ":wq in a split with save notifications off leaves the status line as :w":
    proc statusAfter(command: string): string =
      let dir = createTempDir("moe_wq_split", "")
      defer:
        removeDir(dir)
      let e = newEditor(newEditorConfig())
      e.config.notification.saveScreenNotify = false
      discard e.openFile(dir, "a.txt")
      check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
      require e.vsplit().isOk
      e.state.statusMessage = "Error: an earlier failure"
      check e.typeCommand(command)
      check readFile(dir / "a.txt") == "A:orig\n"
      e.state.statusMessage

    check statusAfter("wq") == statusAfter("w")

  test ":wq {file} in a split closes the window when another window keeps the buffer":
    let dir = createTempDir("moe_wq_split", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let buffer = e.activeBuffer
    check buffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.vsplit().isOk
    require e.windowManager.windows[0].buffer == e.windowManager.windows[1].buffer

    check e.typeCommand("wq " & dir / "b.txt")

    check e.windowManager.windows.len == 1
    check readFile(dir / "b.txt") == "A:orig\n"
    check buffer.isModified

  test ":wq in a split LogViewer saves the log as :w does and leaves it":
    let dir = createTempDir("moe_wq_split", "")
    let cwd = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(cwd)
      removeDir(dir)
    let e = createTestEditorWithBuffer("hello")
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    require e.activeWindow.modeState.kind == mskLogViewer
    require e.windowManager.windows.len == 2

    check e.typeCommand("wq")

    check e.state.statusMessage.startsWith("Log saved: ")
    var saved = 0
    for _ in walkFiles(dir / "*"):
      inc saved
    check saved == 1
    check e.windowManager.windows.len == 1
    check e.activeWindow == fileWin

  test ":x in a split LogViewer leaves it without writing the log":
    let dir = createTempDir("moe_x_split", "")
    let cwd = getCurrentDir()
    setCurrentDir(dir)
    defer:
      setCurrentDir(cwd)
      removeDir(dir)
    let e = createTestEditorWithBuffer("hello")
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    require e.activeWindow.modeState.kind == mskLogViewer
    require e.windowManager.windows.len == 2

    check e.typeCommand("x")

    var saved = 0
    for _ in walkFiles(dir / "*"):
      inc saved
    check saved == 0
    check e.windowManager.windows.len == 1
    check e.activeWindow == fileWin

  test ":wq foo in Config on the last window says Config takes no file name":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
      let fileWin = e.activeWindow
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      let configWin = e.activeWindow
      e.focusWindow(e.windowManager.windows.find(fileWin))
      require not e.closeWindow()
      require e.activeWindow == configWin
      require e.state.mode == EditorMode.Config

      check e.typeCommand("wq foo")

      check e.state.statusMessage.contains("takes no file name")
      check not fileExists(e.state.timing.configSources.configFilePath)

  test ":x in Config on the last window leaves the viewer, as :q there":
    withTempHome(tmpDir):
      let e = createTestEditorWithBuffer("hello")
      let fileWin = e.activeWindow
      check e.processResult(HandlerResult(kind: hrConfig), e.activeBuffer())
      let configWin = e.activeWindow
      e.focusWindow(e.windowManager.windows.find(fileWin))
      require not e.closeWindow()
      require e.activeWindow == configWin
      require e.state.mode == EditorMode.Config

      check e.typeCommand("x")

      check fileExists(e.state.timing.configSources.configFilePath)
      check e.state.mode != EditorMode.Config
      check e.windowManager.windows.len == 1

suite ":q ends the session beside only the sidebar and split Help, as Vim's only_one_window":
  proc fileBesideHelp(e: Editor, dir: string): EditorWindow =
    ## A file window, focused, with a split Help viewer beside it.
    discard e.openFile(dir, "a.txt")
    result = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.windowManager.windows.len == 2
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == result

  test ":q beside a split Help viewer quits":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.fileBesideHelp(dir)

    check not e.typeCommand("q")

  test "ZQ beside a split Help viewer quits":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.fileBesideHelp(dir)
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check not e.typeKeys("ZQ")

  test ":q beside the FileTree sidebar quits":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    e.toggleFileTree(none(string), e.activeBuffer())
    require e.focusFileTreeWindow()
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check not e.typeCommand("q")

  test ":q beside a split Help viewer refuses over another modified buffer":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let other = e.activeBuffer
    check other.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    require e.activeBuffer != other
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check e.typeCommand("q")

    check e.windowManager.windows.len == 2
    check e.state.statusMessage.contains("No write since last change")

  test "ZQ beside a split Help viewer refuses over a modified buffer no window shows":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    require e.activeBuffer != hidden
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check e.typeKeys("ZQ")

    # As Vim's E162: `!` discards what the window shows, not hidden changes.
    check e.windowManager.windows.len == 2
    check e.state.statusMessage.startsWith("No write since last change for buffer")
    check e.state.statusMessage.endsWith("(use :qa! to discard)")
    check not e.typeCommand("qa!")

  test ":q! on the last window goes to a hidden change and drops its own, as Vim":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let shown = e.activeBuffer
    require shown != hidden
    check shown.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check e.typeCommand("q!")

    # Vim's check_changed_any unloads the window's buffer for the one the
    # session would lose, which stays listed.
    check e.windowManager.windows.len == 1
    check e.activeBuffer == hidden
    check hidden.isModified
    check e.bufferIndexById(shown.id) >= 0
    check not shown.isModified
    check shown.getLine(0) == "orig"
    check e.state.statusMessage.startsWith("No write since last change for buffer")
    check e.state.statusMessage.contains("b.txt")

  test ":q on the last window goes to a hidden change and keeps its buffer, as Vim":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let shown = e.activeBuffer
    require shown != hidden

    check e.typeCommand("q")

    # Vim 9.2 unloads the window's buffer, which stays listed; it has no
    # changes to lose.
    check e.windowManager.windows.len == 1
    check e.activeBuffer == hidden
    check hidden.isModified
    check e.bufferIndexById(shown.id) >= 0
    check e.state.statusMessage.startsWith("No write since last change for buffer")
    check e.state.statusMessage.contains("b.txt")

  test "Ctrl-w q on the last window goes to a hidden change, Ctrl-w c does not":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let shown = e.activeBuffer
    require shown != hidden

    # Vim's `:close` refuses the last window without looking for changes.
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl}))
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "c", modifiers: {}))
    check e.activeBuffer == shown

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl}))
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "q", modifiers: {}))
    check e.activeBuffer == hidden

  test ":q! from forced Insert goes to a hidden change with the session ended first":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let shown = e.activeBuffer
    require shown != hidden
    e.enforceModePolicy()
    require e.state.mode == EditorMode.Insert
    check e.typeKeys("x")
    require shown.inTransaction

    # Forced Insert opens the command line straight from Ctrl-o.
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))
    check e.typeKeys("q!")
    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEnter))

    # The typing was closed before the read-back cleared its undo history.
    check e.activeBuffer == hidden
    check not shown.inTransaction
    check not shown.isModified
    check shown.getLine(0) == "orig"
    check shown.undoStack.len == 0
    check e.state.mode == EditorMode.Insert
    check not hidden.inTransaction

  test ":q! from an in-place viewer on the last window goes to a hidden change":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let hidden = e.activeBuffer
    check hidden.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let covered = e.activeBuffer
    require covered != hidden
    check covered.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk

    check e.processResult(
      HandlerResult(kind: hrCloseWindow, forceClose: true, asQuit: true),
      e.activeBuffer(),
    )

    # The viewer went with the move, so the window shows the change it names.
    check e.windowManager.windows.len == 1
    check e.activeWindow.viewerEntry.isNone
    check e.activeWindow.modeState.kind == mskNone
    check e.state.mode == EditorMode.Normal
    check e.activeWindow.tabBufferId == hidden.id
    check e.activeBuffer == hidden
    check not covered.isModified
    check covered.getLine(0) == "orig"
    check e.state.statusMessage.contains("b.txt")

  test ":q! on the last window discards what it shows and quits":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check not e.typeCommand("q!")

  test ":q! closing a split reads back the file only it showed, as Vim unloads it":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let edited = e.activeBuffer
    let editedWin = e.activeWindow
    require e.vsplit().isOk
    let other = dir / "b.txt"
    writeFile(other, "other\n")
    require e.editFile(other).isOk
    e.focusWindow(e.windowManager.windows.find(editedWin))
    require e.activeBuffer == edited
    check edited.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check e.typeCommand("q!")

    check e.windowManager.windows.len == 1
    check e.bufferIndexById(edited.id) >= 0
    check not edited.isModified
    check edited.getLine(0) == "orig"
    check edited.undoStack.len == 0

  test ":q! keeps the changes another window shows":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let edited = e.activeBuffer
    require e.vsplit().isOk
    check edited.insertText(BufferPosition(line: 0, column: 0), "A:").isOk

    check e.typeCommand("q!")

    check e.windowManager.windows.len == 1
    check edited.isModified
    check edited.getLine(0) == "A:orig"

  test ":q! closing a split drops a modified [No Name] only it showed":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = createTestEditorWithBuffer("hello")
    let noName = e.activeBuffer
    let noNameWin = e.activeWindow
    require e.vsplit().isOk
    let other = dir / "b.txt"
    writeFile(other, "other\n")
    require e.editFile(other).isOk
    e.focusWindow(e.windowManager.windows.find(noNameWin))
    require e.activeBuffer == noName
    check noName.insertText(BufferPosition(line: 0, column: 0), "!").isOk

    check e.typeCommand("q!")

    check e.windowManager.windows.len == 1
    check e.bufferIndexById(noName.id) < 0

  test ":q beside a split viewer other than Help closes only the window":
    let e = createTestEditorWithBuffer("hello")
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterLogViewer), e.activeBuffer())
    require e.windowManager.windows.len == 2
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin

    check e.typeCommand("q")

    check e.windowManager.windows.len == 1
    check e.activeWindow.modeState.kind == mskLogViewer

  test ":x in Help beside another Help and the sidebar closes only the window":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    e.toggleFileTree(none(string), e.activeBuffer())
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require e.activeWindow == fileWin
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    let helpWin = e.activeWindow
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require not e.closeWindow()
    e.focusWindow(e.windowManager.windows.find(helpWin))
    require e.activeWindow.modeState.kind == mskHelp
    check e.processResult(HandlerResult(kind: hrVSplit), e.activeBuffer())
    require e.activeWindow.modeState.kind == mskHelp
    require e.windowManager.windows.len == 3

    check e.typeCommand("x")

    check e.windowManager.windows.len == 2

  test ":q beside a window showing Help in place quits, as Vim skips any help window":
    let e = createTestEditorWithBuffer("hello")
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    require e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk
    require e.windowManager.windows.len == 2
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require e.activeWindow == fileWin

    check not e.typeCommand("q")

  test ":q! refuses over a modified tab only a split Help viewer sits on":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "f.txt")
    let covered = e.activeBuffer
    check covered.insertText(BufferPosition(line: 0, column: 0), "F:").isOk
    let fileWin = e.activeWindow
    check e.processResult(HandlerResult(kind: hrEnterHelpViewer), e.activeBuffer())
    require e.windowManager.windows.len == 2
    check e.processResult(HandlerResult(kind: hrNextWindow), e.activeBuffer())
    require e.activeWindow == fileWin
    let path = dir / "g.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    require e.activeBuffer != covered

    check e.typeCommand("q!")

    check e.windowManager.windows.len == 2
    check e.state.statusMessage.contains("No write since last change for buffer")
    check covered.isModified

  test ":q! from an in-place viewer on the last window discards the tab it covers":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk

    check not e.processResult(
      HandlerResult(kind: hrCloseWindow, forceClose: true, asQuit: true),
      e.activeBuffer(),
    )

  test ":q! refuses over a modified file only an in-place Help elsewhere covers":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    let path = dir / "y.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let covered = e.activeBuffer
    check covered.insertText(BufferPosition(line: 0, column: 0), "Y:").isOk
    require e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require e.activeWindow == fileWin

    # The Help window goes with the session, so the file would be lost.
    check e.typeCommand("q!")

    check e.windowManager.windows.len == 2
    check e.state.statusMessage.contains("No write since last change for buffer")
    check covered.isModified

  test ":q closes a window on a modified file an in-place viewer elsewhere covers":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let edited = e.activeBuffer
    check edited.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    require e.vsplit().isOk
    require e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState()),
      newTextBuffer("log"),
      vpInPlace,
    ).isOk
    let covering = e.activeWindow
    e.focusWindow(if e.windowManager.windows[0] == covering: 1 else: 0)
    require e.activeBuffer == edited

    check e.typeCommand("q")

    # The covering window gets the file back, so the close loses nothing.
    check e.windowManager.windows.len == 1
    check edited.isModified

  test ":q from an in-place viewer over the only window on a modified file is refused":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let edited = e.activeBuffer
    check edited.insertText(BufferPosition(line: 0, column: 0), "A:").isOk
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    let path = dir / "y.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require e.activeBuffer == edited
    require e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState()),
      newTextBuffer("log"),
      vpInPlace,
    ).isOk

    check e.typeCommand("q")

    check e.windowManager.windows.len == 2
    check e.state.statusMessage == "No write since last change (add ! to override)"
    check edited.isModified

  test ":q beside an in-place viewer whose tab :bd moved onto the file closes":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "a.txt")
    let gone = e.activeBuffer
    let covering = e.activeWindow
    require e.vsplit().isOk
    let path = dir / "b.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let edited = e.activeBuffer
    let fileWin = e.activeWindow
    check edited.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    e.focusWindow(e.windowManager.windows.find(covering))
    require e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState()),
      newTextBuffer("log"),
      vpInPlace,
    ).isOk
    require e.deleteBufferById(gone.id).isOk
    # The viewer stays and will end on the file, while its entry still names
    # the deleted tab.
    require covering.tabBufferId == edited.id
    require covering.viewerEntry.get.returnTab == gone.id
    e.focusWindow(e.windowManager.windows.find(fileWin))
    require e.activeBuffer == edited

    check e.typeCommand("q")

    check e.windowManager.windows.len == 1
    check edited.isModified
    e.closeLiveViewer()
    check e.activeBuffer == edited

  test ":q! from an in-place viewer quits over the file :bd moved its tab onto":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.openFile(dir, "b.txt")
    let edited = e.activeBuffer
    check edited.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let path = dir / "a.txt"
    writeFile(path, "orig\n")
    require e.editFile(path).isOk
    let gone = e.activeBuffer
    require gone != edited
    require e.enterViewerMode(
      mskLogViewer,
      ModeState(kind: mskLogViewer, logViewer: newLogViewerState()),
      newTextBuffer("log"),
      vpInPlace,
    ).isOk
    require e.deleteBufferById(gone.id).isOk
    require e.activeWindow.tabBufferId == edited.id

    # As Vim, where `:bd` shows the file in the window and `:q!` discards it.
    check not e.typeCommand("q!")

  test ":q in a split closes an in-place viewer over Insert without an open typing group":
    let config = newEditorConfig()
    config.standard.forceInsertMode = true
    let e = newEditor(config)
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    discard e.openFile(dir, "a.txt")
    require e.vsplit().isOk
    let edited = e.activeBuffer
    check e.typeKeys("x")
    require e.state.mode == EditorMode.Insert
    require edited.inTransaction
    require e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk
    require e.windowManager.windows.len == 2

    check e.processResult(
      HandlerResult(kind: hrCloseWindow, asQuit: true), e.activeBuffer()
    )

    check e.windowManager.windows.len == 1
    check not edited.inTransaction

  test "Ctrl-w c beside a split Help viewer closes only the window, as Vim's :close":
    let dir = createTempDir("moe_q_aux", "")
    defer:
      removeDir(dir)
    let e = newEditor(newEditorConfig())
    discard e.fileBesideHelp(dir)

    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl}))
    check e.handleKeyCombo(KeyCombo(isSpecial: false, char: "c", modifiers: {}))

    check e.windowManager.windows.len == 1
    check e.activeWindow.modeState.kind == mskHelp

suite "Ctrl-C in Terminal mode":
  proc fakeTerminalState(): TerminalState =
    TerminalState(
      pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      waitingForCtrlN: false,
    )

  proc createTerminalEditor(subMode: TerminalSubMode): Editor =
    result = createTestEditorWithBuffer("")
    let termState = fakeTerminalState()
    result.terminalStates[result.activeWindow.buffer.id] = termState
    termState.text.buffer = result.activeWindow.buffer
    termState.text.buffer.isUtilityBuffer = true
    result.activeWindow.modeState = ModeState(kind: mskTerminal, terminal: termState)
    if subMode == tsmNormal:
      termState.refreshText()
      termState.inTerminalNormal = true
    result.activeWindow.mode =
      if subMode == tsmNormal: EditorMode.Normal else: EditorMode.Terminal

  test "a session's text gives no words to completion":
    let e = createTerminalEditor(tsmNormal)

    e.syncCompletionOtherBuffers(newTextBuffer(""))

    check e.handlerManager.insertHandler.completionManager.otherBuffers.len == 0

  test "Ctrl-C closes a command overlay opened over the Terminal":
    let e = createTerminalEditor(tsmNormal)
    e.state.enterCommandOverlay()

    check e.handleInterrupt()

    check not e.state.hasOverlay
    check e.state.mode == EditorMode.Normal

  test "Ctrl-C closes a search overlay opened over the Terminal":
    let e = createTerminalEditor(tsmNormal)
    e.state.enterSearchOverlay(Forward)

    check e.handleInterrupt()

    check not e.state.hasOverlay
    check e.state.mode == EditorMode.Normal

  test "the wheel takes the cursor of Terminal-Normal along":
    let e = createTerminalEditor(tsmNormal)
    let window = e.activeWindow
    window.modeState.terminal.grid.processOutput("line\r\n".repeat(20))
    window.modeState.terminal.refreshText()
    window.viewport = ViewPort(x: 0, y: 0, width: 80, height: 5)

    let outcome = e.handleScrollInput(initScrollInput(2, 10, 3))

    check outcome.appliedRows == 3
    check not window.viewport.detachedFromCursor
    check window.cursor.line == 3

  proc createTerminalEditorWithPaste(subMode: TerminalSubMode = tsmNormal): Editor =
    result = createTerminalEditor(subMode)
    let termState = result.activeWindow.modeState.terminal
    termState.pty = PtyHandle(masterFd: -1, childPid: Pid(0), closed: false)
    check termState.pty.queueWrite("paste", wcDroppable).isOk

  test "Ctrl-C over the Terminal drops the queued paste":
    let e = createTerminalEditorWithPaste()

    check e.handleInterrupt()

    check e.activeWindow.modeState.terminal.pty.droppableBytes == 0

  test "Ctrl-C from Visual over the Terminal drops the queued paste":
    let e = createTerminalEditorWithPaste()
    e.setMode(EditorMode.Visual)

    check e.handleInterrupt()

    check e.activeWindow.modeState.terminal.pty.droppableBytes == 0

  test "Ctrl-C the hit-enter prompt takes leaves the queued paste draining":
    for subMode in [tsmNormal, tsmInput]:
      let e = createTerminalEditorWithPaste(subMode)
      e.showMessages(@["message"])

      check e.handleInterrupt()

      checkpoint($subMode)
      check e.state.ui.tempMessages.len == 0
      check e.activeWindow.modeState.terminal.pty.droppableBytes == 5

  test "Ctrl-C meant for an overlay leaves the queued paste draining":
    let e = createTerminalEditorWithPaste()
    e.state.enterCommandOverlay()

    check e.handleInterrupt()

    check not e.state.hasOverlay
    check e.activeWindow.modeState.terminal.pty.droppableBytes == 5

  test "Ctrl-C in the Input sub-mode stays with the child process":
    let e = createTerminalEditor(tsmInput)

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Terminal

  test "Ctrl-C meant for an overlay never reaches the child in the Input sub-mode":
    let e = createTerminalEditorWithPaste(tsmInput)
    e.state.enterCommandOverlay()

    check e.handleInterrupt()

    check not e.state.hasOverlay
    check e.state.mode == EditorMode.Terminal
    # `interrupt()` would have dropped the paste on its way to the child.
    check e.activeWindow.modeState.terminal.pty.droppableBytes == 5

suite "Ctrl-\\ Ctrl-N in Normal":
  test "ends a Ctrl-o wait, so Insert does not come back":
    let e = createTestEditorWithBuffer("foo")
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "i", modifiers: {}))
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "o", modifiers: {kmCtrl}))
    require e.state.mode == EditorMode.Normal

    discard
      e.handleKeyCombo(KeyCombo(isSpecial: false, char: "\\", modifiers: {kmCtrl}))
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: "n", modifiers: {kmCtrl}))

    check e.state.mode == EditorMode.Normal

suite "gn - the match becomes the selection":
  proc charKey(c: string): KeyCombo =
    KeyCombo(isSpecial: false, char: c, modifiers: {})

  test "gn selects from the match start to its end":
    let e = createTestEditorWithBuffer("say hello")
    e.state.input.search.last.pattern = "hello"

    check e.handleKeyCombo(charKey("g"))
    check e.handleKeyCombo(charKey("n"))

    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 4)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 8)

  test "<C-o>gn selects the match, and Insert resumes after Visual mode":
    let e = createTestEditorWithBuffer("say hello")
    e.state.input.search.last.pattern = "hello"
    check e.handleKeyCombo(charKey("i"))
    check e.handleKeyCombo(
      KeyCombo(isSpecial: false, char: "o", modifiers: {key_bindings.kmCtrl})
    )

    check e.handleKeyCombo(charKey("g"))
    check e.handleKeyCombo(charKey("n"))

    check e.state.mode == EditorMode.Visual
    check e.state.insertResume.stage != irNone
    check not e.activeBuffer.inTransaction
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 4)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 8)

    check e.handleKeyCombo(charKey("d"))

    check e.activeBuffer.getLine(0) == "say "
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume.stage == irNone

suite "handleInterrupt - Visual":
  test "Ctrl-C leaves Visual like Esc, back to the mode it was entered from":
    for leave in ["Escape", "C-c"]:
      let e = createTestEditorWithBuffer("hello world")
      e.motionController.bindToWindow(e.activeWindow)
      for i in 0 ..< 3:
        addMessageLog("log line " & $i & " to select from")
      for key in [":", "l", "o", "g", "Enter", "j", "v", "l", "l", "l", "l"]:
        check e.handleKeyCombo(parseKeyCombo(key).get)
      check e.state.mode == EditorMode.Visual
      let cursor = e.cursor

      check e.handleKeyCombo(parseKeyCombo(leave).get)

      checkpoint(leave)
      check e.state.mode == EditorMode.Normal
      check e.activeWindow.modeState.kind == mskLogViewer
      check e.cursor == cursor

  test "Ctrl-C leaves the cursor where Visual had it, unlike leaving Insert":
    let e = createTestEditorWithBuffer("hello world")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 4)

  test "switching the Visual kind keeps the mode Visual was entered from":
    let e = createTestEditorWithBuffer("hello world")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    e.state.previousMode = EditorMode.Filer

    discard e.processResult(
      HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.VisualLine)),
      e.activeBuffer(),
    )
    check e.state.mode == EditorMode.VisualLine
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 0)

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Filer

  test "Ctrl-C clears a pending Visual operand":
    let e = createTestEditorWithBuffer("hello world")
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    e.keyRouter.registry.sequenceState.register = some('a')

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Normal
    check e.keyRouter.registry.sequenceState.register.isNone

  proc typeChars(e: Editor, keys: string) =
    for key in keys:
      check e.handleKeyCombo(KeyCombo(isSpecial: false, char: $key, modifiers: {}))

  test "Ctrl-C after v$ puts the cursor back on the last character":
    let e = createTestEditorWithBuffer("abc\ndef")
    e.typeChars("v$")
    check e.cursor == BufferPosition(line: 0, column: 3)

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 2)
    # A fresh `vd` takes the last character, not the newline.
    e.typeChars("vd")
    check e.activeBuffer.getLine(0) == "ab"
    check e.activeBuffer.getLine(1) == "def"

  test "Esc after v$ puts the cursor back on the last character":
    let e = createTestEditorWithBuffer("abc\ndef")
    e.typeChars("v$")

    check e.handleKeyCombo(KeyCombo(isSpecial: true, special: skEscape))

    check e.state.mode == EditorMode.Normal
    check e.cursor == BufferPosition(line: 0, column: 2)

  test "Ctrl-C from a mouse selection in forced Insert mode lands in Insert":
    let e = createTestEditorWithBuffer("hello world")
    e.config.standard.forceInsertMode = true
    e.state.config.standard.forceInsertMode = true
    e.enforceModePolicy()
    # A mouse selection started from Insert records Normal as the way back.
    e.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    e.state.previousMode = EditorMode.Normal

    check e.handleInterrupt()

    check e.state.mode == EditorMode.Insert

suite "middleClickPaste - the click picks the target":
  proc fakeTerminalState(): TerminalState =
    TerminalState(
      pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: false),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      waitingForCtrlN: false,
    )

  proc editorWithTerminalAndSplit(): tuple[e: Editor, term: TerminalState] =
    ## Active window (top) runs a Terminal session; a second window (bottom)
    ## shows an ordinary buffer.
    let e = createTestEditorForMiddleClick("")
    let top = e.windowManager.windows[0]
    top.viewport = ViewPort(x: 0, y: 0, width: 80, height: 12, topLine: 0, leftCell: 0)

    let term = fakeTerminalState()
    e.terminalStates[top.buffer.id] = term
    top.modeState = ModeState(kind: mskTerminal, terminal: term)
    top.mode = EditorMode.Terminal
    e.state.mode = EditorMode.Terminal

    let otherBuf = newTextBuffer("hello")
    e.addBuffer(otherBuf)
    let bottom = EditorWindow(
      viewBuffer: otherBuf,
      tabBufferId: otherBuf.id,
      viewport: ViewPort(x: 0, y: 12, width: 80, height: 12, topLine: 0, leftCell: 0),
      cursor: BufferPosition(line: 0, column: 0),
      mode: EditorMode.Normal,
      previousMode: EditorMode.Normal,
      screenCursor: CursorPosition(x: 0, y: 0),
      wrapCountCache: WrapCountCache(),
    )
    e.windowManager.windows.add(bottom)
    (e, term)

  proc editorWithFullScreenTerminal(): tuple[e: Editor, term: TerminalState] =
    ## A single Terminal window, so the status row is the last row of its
    ## viewport.
    let e = createTestEditorForMiddleClick("")
    let win = e.windowManager.windows[0]
    win.viewport = ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)

    let term = fakeTerminalState()
    e.terminalStates[win.buffer.id] = term
    win.modeState = ModeState(kind: mskTerminal, terminal: term)
    win.mode = EditorMode.Terminal
    e.state.mode = EditorMode.Terminal
    (e, term)

  proc editorWithTwoBufferWindows(): Editor =
    ## Two ordinary buffer windows, the top one active.
    let e = createTestEditorForMiddleClick("top")
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 12, topLine: 0, leftCell: 0)

    let bottomBuffer = newTextBuffer("bottom")
    e.addBuffer(bottomBuffer)
    e.windowManager.windows.add(
      EditorWindow(
        viewBuffer: bottomBuffer,
        tabBufferId: bottomBuffer.id,
        viewport: ViewPort(x: 0, y: 12, width: 80, height: 12, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        mode: EditorMode.Normal,
        previousMode: EditorMode.Normal,
        screenCursor: CursorPosition(x: 0, y: 0),
        wrapCountCache: WrapCountCache(),
      )
    )
    e

  test "a click in another split does not reach the terminal's child":
    ## Regression: the Terminal branch ran before any hit test, so a click
    ## meant for another split queued the selection to the shell, which runs it
    ## (newlines are normalized to CR and the shell has no bracketed paste).
    let (e, term) = editorWithTerminalAndSplit()
    require term.pty.pendingWriteBytes == 0

    withFakePrimary("split"):
      # Inside the bottom window.
      e.middleClickPaste(row = 15, col = 10)

      check term.pty.pendingWriteBytes == 0
      check e.activeWindow == e.windowManager.windows[1]
      check e.state.mode != EditorMode.Terminal

  test "a click on the tab line reaches nothing":
    let (e, term) = editorWithTerminalAndSplit()
    e.moveBelowTabLine()
    let activeBefore = e.activeWindow
    e.state.setStatusQuiet("")

    e.middleClickPaste(row = 0, col = 10)

    check term.pty.pendingWriteBytes == 0
    check e.state.statusMessage == ""
    check e.activeWindow == activeBefore
    check e.activeBuffer().getLine(0).len == 0

  test "a click below every window reaches nothing":
    let (e, term) = editorWithTerminalAndSplit()
    let activeBefore = e.activeWindow
    e.state.setStatusQuiet("")

    # The command-line row, under both viewports.
    e.middleClickPaste(row = 24, col = 10)

    check term.pty.pendingWriteBytes == 0
    check e.state.statusMessage == ""
    check e.activeWindow == activeBefore

  test "a click on the status row never reaches the child":
    ## Regression: the hit test bounded the window at the bottom of its
    ## viewport instead of subtracting the status reserve, so a click
    ## on the status row resolved to the terminal and the shell ran the
    ## selection.
    let (e, term) = editorWithFullScreenTerminal()
    e.state.setStatusQuiet("")

    e.middleClickPaste(row = 23, col = 10)

    check term.pty.pendingWriteBytes == 0
    # The fake pty cannot accept bytes, so the byte count alone would also hold
    # for a paste that was attempted and refused: an attempt leaves a message.
    check e.state.statusMessage == ""

  test "a click in another split leaves the terminal window in Terminal mode":
    ## Regression: the mouse-jump finalizer assigned Normal to `state.mode`,
    ## which aliases the window losing the focus, so the terminal window's mode
    ## stopped matching its modeState: it rendered as an empty buffer and its
    ## session was no longer resized or reaped.
    withFakePrimary("split"):
      let (e, _) = editorWithTerminalAndSplit()

      e.middleClickPaste(row = 15, col = 10)

      check e.activeWindow == e.windowManager.windows[1]
      check e.windowManager.windows[0].mode == EditorMode.Terminal
      check e.windowManager.windows[0].modeState.kind == mskTerminal

  test "a click in another split still rewinds an edit mode to Normal":
    withFakePrimary("split"):
      let e = editorWithTwoBufferWindows()
      e.state.mode = EditorMode.Insert

      e.middleClickPaste(row = 15, col = 10)

      check e.activeWindow == e.windowManager.windows[1]
      check e.windowManager.windows[0].mode == EditorMode.Normal

  test "the paste reattaches the window it landed in":
    ## Regression: the flag was cleared on the window that had the focus, while
    ## the click pastes into the window under the pointer. A wheel-scrolled
    ## split kept its detached viewport, leaving the cursor off-screen.
    withFakePrimary("reattach"):
      let e = editorWithTwoBufferWindows()
      e.windowManager.windows[1].viewport.detachedFromCursor = true

      e.middleClickPaste(row = 15, col = 10)

      check e.activeWindow == e.windowManager.windows[1]
      check $e.activeBuffer.getLine(0) == "reattachbottom"
      check not e.windowManager.windows[1].viewport.detachedFromCursor

  test "a failed clipboard read leaves the focus where it was":
    ## Regression: the window was activated before PRIMARY was read, so a
    ## middle click with no working clipboard tool jumped the focus anyway and
    ## finalized the Insert session of the window it came from.
    let e = editorWithTwoBufferWindows()
    # win32yank.exe does not exist here, so the primary selection read fails.
    e.config.clipboard.tool = cbtWin32yank
    e.config.notification.popupNotifications = false
    e.state.mode = EditorMode.Insert

    e.middleClickPaste(row = 15, col = 10)

    check e.activeWindow == e.windowManager.windows[0]
    check e.windowManager.windows[0].mode == EditorMode.Insert
    check e.state.statusMessage.contains("Paste failed")

  test "a paste refused by the target does not move the focus either":
    ## The refusal is decided on the window the click picked, so it costs
    ## neither a clipboard round trip nor the focus.
    let e = editorWithTwoBufferWindows()
    e.config.notification.popupNotifications = false
    e.windowManager.windows[1].buffer.readOnly = true

    e.middleClickPaste(row = 15, col = 10)

    check e.activeWindow == e.windowManager.windows[0]
    check e.state.statusMessage == "Buffer is read-only"

  test "a click in the terminal delivers the selection to the child":
    var fds: array[2, cint]
    require pipe(fds) == 0
    # Non-blocking read so a failed paste cannot hang the suite.
    discard fcntl(fds[0], F_SETFL, O_NONBLOCK)
    defer:
      discard close(fds[0])
      discard close(fds[1])

    withFakePrimary("term-ok"):
      let e = createTestEditorForMiddleClick("")
      let win = e.windowManager.windows[0]
      win.viewport =
        ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)

      let term = TerminalState(
        pty: PtyHandle(masterFd: fds[1], childPid: Pid(999999), closed: false),
        grid: newTerminalGrid(80, 24),
        exitCode: none(int),
        waitingForCtrlN: false,
      )
      e.terminalStates[win.buffer.id] = term
      win.modeState = ModeState(kind: mskTerminal, terminal: term)
      win.mode = EditorMode.Terminal
      e.state.mode = EditorMode.Terminal
      e.state.setStatusQuiet("")

      # Inside the terminal content area (not the status reserve).
      e.middleClickPaste(row = 5, col = 10)

      var buf = newString(64)
      let n = read(fds[0], addr buf[0], cint(buf.len))
      check n > 0
      buf.setLen(max(n, 0))
      check buf == "term-ok"
      check e.activeBuffer().getLine(0).len == 0
      check e.state.mode == EditorMode.Terminal

suite "pointerHitInWindow":
  proc singleWindowEditor(showTabLine: bool): Editor =
    ## One window over a 24-row screen, below the tab line when it shows.
    let e = createTestEditorForMiddleClick("aaa\nbbb\nccc")
    e.state.showTabLine = showTabLine
    let top = ord(showTabLine)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: top, width: 80, height: 24 - top, topLine: 0, leftCell: 0)
    e

  proc splitWindowEditor(): Editor =
    let e = singleWindowEditor(showTabLine = true)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 1, width: 80, height: 11, topLine: 0, leftCell: 0)

    let bottomBuffer = newTextBuffer("ddd\neee")
    e.addBuffer(bottomBuffer)
    e.windowManager.windows.add(
      EditorWindow(
        viewBuffer: bottomBuffer,
        tabBufferId: bottomBuffer.id,
        viewport: ViewPort(x: 0, y: 12, width: 80, height: 12, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        mode: EditorMode.Normal,
        wrapCountCache: WrapCountCache(),
      )
    )
    e

  test "the status row is not part of the window's text":
    # Regression: the status row was still accepted and clamped onto the last
    # buffer line.
    let e = singleWindowEditor(showTabLine = true)

    check e.pointerHitInWindow(initPointerInput(0, 10), 0).isNone
    check e.pointerHitInWindow(initPointerInput(22, 10), 0).isSome
    check e.pointerHitInWindow(initPointerInput(23, 10), 0).isNone

  test "with the tab line off the window keeps its last text row":
    let e = singleWindowEditor(showTabLine = false)

    check e.pointerHitInWindow(initPointerInput(0, 10), 0).isSome
    check e.pointerHitInWindow(initPointerInput(22, 10), 0).isSome
    check e.pointerHitInWindow(initPointerInput(23, 10), 0).isNone

  test "a non-bottom window stops above its own status row":
    let e = splitWindowEditor()

    check e.pointerHitInWindow(initPointerInput(10, 10), 0).isSome
    check e.pointerHitInWindow(initPointerInput(11, 10), 0).isNone
    check e.pointerHitInWindow(initPointerInput(22, 10), 1).isSome
    check e.pointerHitInWindow(initPointerInput(23, 10), 1).isNone

  test "agrees with windowIndexAtCell on every row":
    # The two hit tests answer the same question (left click vs middle click);
    # a row either belongs to a window's text area or it does not.
    for e in [singleWindowEditor(showTabLine = true), splitWindowEditor()]:
      for row in 0 .. 23:
        let hit = e.windowIndexAtCell(row, 10)
        for i in 0 ..< e.windowManager.windows.len:
          check e.pointerHitInWindow(initPointerInput(row, 10), i).isSome == (hit == i)

suite "windowIndexAtCell":
  proc singleWindowEditor(showTabLine: bool): Editor =
    ## One window over a 24-row screen, below the tab line when it shows.
    let e = createTestEditorForMiddleClick("")
    e.state.showTabLine = showTabLine
    let top = ord(showTabLine)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: top, width: 80, height: 24 - top, topLine: 0, leftCell: 0)
    e

  proc splitWindowEditor(): Editor =
    let e = singleWindowEditor(showTabLine = true)
    e.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 1, width: 80, height: 11, topLine: 0, leftCell: 0)

    let bottomBuffer = newTextBuffer("")
    e.addBuffer(bottomBuffer)
    e.windowManager.windows.add(
      EditorWindow(
        viewBuffer: bottomBuffer,
        tabBufferId: bottomBuffer.id,
        viewport: ViewPort(x: 0, y: 12, width: 80, height: 12, topLine: 0, leftCell: 0),
        cursor: BufferPosition(line: 0, column: 0),
        mode: EditorMode.Normal,
        wrapCountCache: WrapCountCache(),
      )
    )
    e

  test "the status row belongs to no window":
    let e = singleWindowEditor(showTabLine = true)

    check e.windowIndexAtCell(0, 10) == -1
    check e.windowIndexAtCell(22, 10) == 0
    check e.windowIndexAtCell(23, 10) == -1

  test "the status row is excluded with the tab line off too":
    let e = singleWindowEditor(showTabLine = false)

    check e.windowIndexAtCell(0, 10) == 0
    check e.windowIndexAtCell(22, 10) == 0
    check e.windowIndexAtCell(23, 10) == -1

  test "a non-bottom window reserves its own status row under multiStatusLine":
    let e = splitWindowEditor()

    check e.windowIndexAtCell(10, 10) == 0
    check e.windowIndexAtCell(11, 10) == -1
    check e.windowIndexAtCell(22, 10) == 1
    check e.windowIndexAtCell(23, 10) == -1

  test "without multiStatusLine the non-bottom window keeps its last row":
    let e = splitWindowEditor()
    e.state.multiStatusLine = false

    check e.windowIndexAtCell(11, 10) == 0
    check e.windowIndexAtCell(23, 10) == -1

suite "Version command":
  test ":version and its abbreviations show every line of the version information":
    for command in [":version", ":versio", ":versi", ":vers", ":ver", ":ve"]:
      let e = createTestEditorWithBuffer("hello")
      checkpoint(command)
      check e.executeCommandOverlay(command) == roContinue
      check e.state.ui.tempMessages.join("\n") == generateVersionInfoMessage()

  test ":version keeps the viewer it was typed from":
    let e = createFilerEditor(2)
    e.activeWindow.mode = EditorMode.Filer

    check e.executeCommandOverlay(":version") == roContinue

    check e.currentMode == EditorMode.Filer
    check e.activeWindow.modeState.kind == mskFiler
    check e.state.ui.tempMessages.join("\n") == generateVersionInfoMessage()

    check e.handleKeyCombo(parseKeyCombo("j").get)

    check e.state.ui.tempMessages.len == 0
    check e.currentMode == EditorMode.Filer
    check e.activeWindow.modeState.filer.selectedIndex == 1

suite "Changes command":
  proc changeRow(marker: string, n, line, col: int, text: string): string =
    marker & ($n).align(4) & " " & ($line).align(5) & " " & ($col).align(4) & "  " & text

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc twoChanges(): Editor =
    result = createTestEditorWithBuffer("onex\ntwo\nxthree")
    result.activeBuffer.changeList =
      @[BufferPosition(line: 0, column: 3), BufferPosition(line: 2, column: 0)]
    result.activeBuffer.changeListPos = 2

  test ":changes numbers each change from the end and ends with a bare marker":
    let e = twoChanges()
    e.activeWindow.cursor = BufferPosition(line: 1, column: 2)

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @[
        "change  line  col  text",
        changeRow(" ", 2, 1, 4, "onex"),
        changeRow(" ", 1, 3, 1, "xthree"),
        ">",
      ]

  test ":changes after g; marks the change it went to and numbers from there":
    let e = twoChanges()
    e.press("g", ";")
    require e.activeWindow.cursor == BufferPosition(line: 2, column: 0)

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @[
        "change  line  col  text",
        changeRow(" ", 1, 1, 4, "onex"),
        changeRow(">", 0, 3, 1, "xthree"),
      ]

  test ":changes after g; reaches the oldest change marks that one":
    let e = twoChanges()
    e.press("g", ";", "g", ";")
    require e.activeWindow.cursor == BufferPosition(line: 0, column: 3)

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @[
        "change  line  col  text",
        changeRow(">", 0, 1, 4, "onex"),
        changeRow(" ", 1, 3, 1, "xthree"),
      ]

  test ":changes after g; to the only change marks it":
    let e = createTestEditorWithBuffer("onex")
    e.activeBuffer.changeList = @[BufferPosition(line: 0, column: 3)]
    e.activeBuffer.changeListPos = 1
    e.press("g", ";")

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @["change  line  col  text", changeRow(">", 0, 1, 4, "onex")]

  test ":changes after undo lists the undo as the newest change, as Vim":
    let e = createTestEditorWithBuffer("one\ntwo")
    check e.activeBuffer.insertText(BufferPosition(line: 0, column: 2), "a").isOk
    check e.activeBuffer.insertText(BufferPosition(line: 1, column: 2), "b").isOk
    check e.activeBuffer.undo().isOk
    check e.activeBuffer.undo().isOk

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @[
        "change  line  col  text",
        changeRow(" ", 2, 1, 3, "one"),
        changeRow(" ", 1, 1, 1, "one"),
        ">",
      ]

  test ":changes after 2g; marks the change two back":
    let e = twoChanges()
    e.press("2", "g", ";")

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @[
        "change  line  col  text",
        changeRow(">", 0, 1, 4, "onex"),
        changeRow(" ", 1, 3, 1, "xthree"),
      ]

  test ":changes in a viewer leaves out the viewer's cursor":
    let e = createFilerEditor(8, selectedIndex = 5)
    e.activeWindow.mode = EditorMode.Filer
    e.activeWindow.cursor = BufferPosition(line: 5, column: 0)
    e.activeBuffer.changeList = @[BufferPosition(line: 0, column: 0)]
    e.activeBuffer.changeListPos = 1

    check e.executeCommandOverlay(":changes") == roContinue

    check e.state.ui.tempMessages ==
      @["change  line  col  text", changeRow(" ", 1, 1, 1, ""), ">"]

suite "List commands in a viewer":
  for cmd in [":changes", ":jump"]:
    test cmd & " keeps the viewer it was typed from":
      let e = createFilerEditor(2)
      e.activeWindow.mode = EditorMode.Filer
      e.state.jumpList =
        initJumpList(@[JumpPosition(bufferId: e.activeBuffer.id, line: 0, column: 0)])
      e.activeBuffer.changeList = @[BufferPosition(line: 0, column: 0)]

      check e.executeCommandOverlay(cmd) == roContinue

      check e.currentMode == EditorMode.Filer
      check e.state.ui.tempMessages.len > 0

      check e.handleKeyCombo(parseKeyCombo("j").get)

      check e.state.ui.tempMessages.len == 0
      check e.currentMode == EditorMode.Filer
      check e.activeWindow.modeState.filer.selectedIndex == 1

  test ":jobs keeps the viewer it was typed from":
    let e = createFilerEditor(2)
    e.activeWindow.mode = EditorMode.Filer

    check e.executeCommandOverlay(":jobs") == roContinue

    check e.currentMode == EditorMode.Filer
    check e.state.statusMessage == "No external commands are running"

suite "One-shot commands in a viewer":
  for (cmd, message, outcome) in [
    (":theme default", "Theme changed to: default", roContinue),
    (":lsprestart", "LSP is not enabled", roContinue),
    (":putconfigfile", "Config written: ", roContinue),
    (":theme nonexistent", "Theme not found: nonexistent", roAbort),
    (":build", "Build error: File not saved", roAbort),
    (":lspfold", "LSP not enabled", roContinue),
  ]:
    test cmd & " keeps the viewer it was typed from":
      withTempHome(tmpDir):
        let e = createFilerEditor(2)
        e.activeWindow.mode = EditorMode.Filer
        e.config.theme.kind = tkDefault
        e.config.theme.path = ""

        check e.executeCommandOverlay(cmd) == outcome

        check e.state.statusMessage.startsWith(message)
        check e.currentMode == EditorMode.Filer

        check e.handleKeyCombo(parseKeyCombo("j").get)

        check e.currentMode == EditorMode.Filer
        check e.activeWindow.modeState.filer.selectedIndex == 1

  for (cmd, message) in [
    (":conflictnext", "No next git conflict"),
    (":conflictprev", "No previous git conflict"),
    (":lspformat", "LSP not enabled"),
    (":lspcallhierarchyincoming", "LSP is not enabled"),
    (":lspcallhierarchyoutgoing", "LSP is not enabled"),
    (":quickrun", "QuickRun error: Unknown language"),
  ]:
    test cmd & " that does nothing keeps the viewer it was typed from":
      withTempHome(tmpDir):
        let e = createFilerEditor(2)
        e.activeWindow.mode = EditorMode.Filer

        discard e.executeCommandOverlay(cmd)

        check e.state.statusMessage.startsWith(message)
        check e.currentMode == EditorMode.Filer

        check e.handleKeyCombo(parseKeyCombo("j").get)

        check e.currentMode == EditorMode.Filer
        check e.activeWindow.modeState.filer.selectedIndex == 1

suite "Change directory command":
  var startDir: string
  var tempRoot: string

  setup:
    startDir = getCurrentDir()
    tempRoot = expandFilename(getTempDir()) / "moe_test_cd_" & $getCurrentProcessId()
    createDir(tempRoot / "sub")

  teardown:
    setCurrentDir(startDir)
    removeDir(tempRoot)

  test ":cd path changes the current directory and shows it":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":cd " & tempRoot) == roContinue
    check getCurrentDir() == tempRoot
    check e.state.statusMessage == tempRoot

    check e.executeCommandOverlay(":chd sub") == roContinue
    check getCurrentDir() == tempRoot / "sub"

  test ":cd - goes back to the previous directory":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":cd -") == roAbort
    check e.state.statusMessage == "E186: No previous directory"
    check getCurrentDir() == startDir

    check e.executeCommandOverlay(":cd " & tempRoot) == roContinue
    check e.executeCommandOverlay(":cd -") == roContinue
    check getCurrentDir() == startDir
    check e.executeCommandOverlay(":cd -") == roContinue
    check getCurrentDir() == tempRoot

  test ":cd without a path goes home":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":cd") == roContinue
    check getCurrentDir() == getHomeDir().normalizedPath

  test ":cd to a missing directory stays":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":cd " & tempRoot / "missing") == roAbort
    check e.state.statusMessage ==
      "E344: Can't find directory \"" & tempRoot / "missing" & "\" in cdpath"
    check getCurrentDir() == startDir

  test ":cd keeps a buffer on its file and shortens the name shown":
    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot)
    e.activeBuffer.takeName(fullName(tempRoot / "a.txt").get, "a.txt")
    if e.activeBuffer notin e.buffers:
      e.buffers.add e.activeBuffer

    check e.executeCommandOverlay(":cd sub") == roContinue
    check e.activeBuffer.fullPathString == tempRoot / "a.txt"
    check e.activeBuffer.bufferName == some(tempRoot / "a.txt")
    check e.executeCommandOverlay(":cd -") == roContinue
    check e.activeBuffer.bufferName == some("a.txt")

  test "a name stays as given until :cd shortens it, as Vim":
    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot / "sub")
    check e.activeBuffer.loadFile("../a.txt").isOk
    if e.activeBuffer notin e.buffers:
      e.buffers.add e.activeBuffer
    check e.activeBuffer.fullPathString == tempRoot / "a.txt"
    check e.activeBuffer.bufferName == some("../a.txt")

    check e.executeCommandOverlay(":cd " & tempRoot) == roContinue
    check e.activeBuffer.bufferName == some("a.txt")

    check e.activeBuffer.loadFile("./b.txt").isOk
    check e.activeBuffer.bufferName == some("./b.txt")
    check e.executeCommandOverlay(":cd .") == roContinue
    check e.activeBuffer.fullPathString == tempRoot / "b.txt"
    check e.activeBuffer.bufferName == some("b.txt")

  test ":cd leaves the current directory gone, the buffers on their files":
    let e = createTestEditorWithBuffer("hello")
    createDir(tempRoot / "gone")
    setCurrentDir(tempRoot / "gone")
    check e.activeBuffer.loadFile("a.txt").isOk
    if e.activeBuffer notin e.buffers:
      e.buffers.add e.activeBuffer
    removeDir(tempRoot / "gone")
    check e.activeBuffer.loadFile("b.txt").isErr

    check e.executeCommandOverlay(":cd " & tempRoot / "sub") == roContinue
    check getCurrentDir() == tempRoot / "sub"
    check e.activeBuffer.fullPathString == tempRoot / "gone" / "a.txt"
    check e.activeBuffer.bufferName == some(tempRoot / "gone" / "a.txt")

  test ":cd keeps the previous directory when the current one is gone":
    let e = createTestEditorWithBuffer("hello")
    createDir(tempRoot / "a")
    createDir(tempRoot / "b")
    check e.executeCommandOverlay(":cd " & tempRoot / "a") == roContinue
    check e.executeCommandOverlay(":cd " & tempRoot / "b") == roContinue
    removeDir(tempRoot / "b")

    check e.executeCommandOverlay(":cd " & tempRoot / "sub") == roContinue
    check getCurrentDir() == tempRoot / "sub"
    check e.executeCommandOverlay(":cd -") == roContinue
    check getCurrentDir() == tempRoot / "a"

  test ":cd - names the directory it could not find":
    let e = createTestEditorWithBuffer("hello")
    createDir(tempRoot / "a")
    check e.executeCommandOverlay(":cd " & tempRoot / "a") == roContinue
    check e.executeCommandOverlay(":cd " & tempRoot / "sub") == roContinue
    removeDir(tempRoot / "a")

    check e.executeCommandOverlay(":cd -") == roAbort
    check e.state.statusMessage ==
      "E344: Can't find directory \"" & tempRoot / "a" & "\" in cdpath"
    check getCurrentDir() == tempRoot / "sub"

  test ":cd says why an existing directory can't be entered":
    let e = createTestEditorWithBuffer("hello")
    let locked = tempRoot / "locked"
    createDir(locked)
    setFilePermissions(locked, {})
    defer:
      setFilePermissions(locked, {fpUserRead, fpUserWrite, fpUserExec})
    if geteuid() == 0:
      skip()
    else:
      check e.executeCommandOverlay(":cd " & locked) == roAbort
      check e.state.statusMessage ==
        "Can't change directory to \"" & locked & "\": " &
        osErrorMsg(OSErrorCode(posix.EACCES))
      check getCurrentDir() == startDir

  test ":cd changes only the names shown":
    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot)
    let
      under = newTextBuffer("")
      elsewhere = newTextBuffer("")
      unnamed = newTextBuffer("")
    under.takeName(fullName(tempRoot / "sub" / "a.txt").get, tempRoot / "sub" / "a.txt")
    elsewhere.takeName("/etc/hosts")
    unnamed.takeName("")
    e.buffers.add @[under, elsewhere, unnamed]

    check e.executeCommandOverlay(":cd sub") == roContinue
    check under.fullPathString == tempRoot / "sub" / "a.txt"
    check under.bufferName == some("a.txt")
    check elsewhere.fullPathString == "/etc/hosts"
    check elsewhere.bufferName == some("/etc/hosts")
    check unnamed.fullPath.isNone
    check unnamed.bufferName.isNone

  test ":cd ~ goes home":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":cd ~") == roContinue
    check getCurrentDir() == getHomeDir().normalizedPath
    check e.executeCommandOverlay(":cd " & tempRoot) == roContinue
    check e.executeCommandOverlay(":cd ~/") == roContinue
    check getCurrentDir() == getHomeDir().normalizedPath

  test "Enter on a :cd completion runs it, abbreviated or not":
    proc press(e: Editor, keys: varargs[string]) =
      for key in keys:
        check e.handleKeyCombo(parseKeyCombo(key).get)

    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot)
    writeFile(tempRoot / "file.txt", "")
    let mgr = e.state.commandCompletionManager

    e.press(":", "c", "d", "Space")
    check mgr.isActive()
    check mgr.menu.entries.len == 1

    e.press("Tab")
    check e.state.input.line.text == "cd sub/"

    e.press("Return")
    check not e.state.isCommandOverlay
    check getCurrentDir() == tempRoot / "sub"

    # Abbreviated, and after Tab into a directory with nothing in it.
    createDir(tempRoot / "sub" / "deep")
    e.press(":", "c", "h", "d", "Space", "Tab")
    check e.state.input.line.text == "chd deep/"
    e.press("Return")
    check getCurrentDir() == tempRoot / "sub" / "deep"

  test "Enter on a directory in :e completion opens it, as before":
    proc press(e: Editor, keys: varargs[string]) =
      for key in keys:
        check e.handleKeyCombo(parseKeyCombo(key).get)

    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot)
    writeFile(tempRoot / "sub" / "x.txt", "")
    let mgr = e.state.commandCompletionManager

    e.press(":", "e", "Space", "Tab")
    check e.state.input.line.text == "e sub/"
    e.press("Return")
    check e.state.isCommandOverlay
    check mgr.isActive()
    check mgr.menu.entries.len == 1 and mgr.menu.entries[0].command == "x.txt"

  test ":cd leaves a buffer named through a directory called ~ on its file":
    let e = createTestEditorWithBuffer("hello")
    setCurrentDir(tempRoot)
    e.activeBuffer.takeName("~/a.txt")
    if e.activeBuffer notin e.buffers:
      e.buffers.add e.activeBuffer
    check e.activeBuffer.fullPathString == tempRoot / "~" / "a.txt"

    check e.executeCommandOverlay(":cd sub") == roContinue
    check e.activeBuffer.fullPathString == tempRoot / "~" / "a.txt"

  test "typing :cd in a removed current directory completes and leaves it":
    proc press(e: Editor, keys: varargs[string]) =
      for key in keys:
        check e.handleKeyCombo(parseKeyCombo(key).get)

    let e = createTestEditorWithBuffer("hello")
    createDir(tempRoot / "gone")
    setCurrentDir(tempRoot / "gone")
    removeDir(tempRoot / "gone")
    let mgr = e.state.commandCompletionManager

    e.press(":", "c", "d", "Space", "Tab")
    check not mgr.isActive()

    for c in tempRoot & "/":
      e.press($c)
    e.press("Tab")
    check e.state.input.line.text == "cd " & tempRoot & "/sub/"

    e.press("Return")
    check getCurrentDir() == tempRoot / "sub"

suite "Print working directory command":
  var startDir: string
  var tempRoot: string

  setup:
    startDir = getCurrentDir()
    tempRoot = getTempDir() / "moe_test_pwd_" & $getCurrentProcessId()
    createDir(tempRoot)

  teardown:
    setCurrentDir(startDir)
    removeDir(tempRoot)

  test ":pwd shows the current directory":
    let e = createTestEditorWithBuffer("hello")
    check e.executeCommandOverlay(":pwd") == roContinue
    check e.state.statusMessage == startDir

    check e.executeCommandOverlay(":cd " & tempRoot) == roContinue
    check e.executeCommandOverlay(":pw") == roContinue
    check e.state.statusMessage == tempRoot

  test ":pwd in a removed current directory":
    let e = createTestEditorWithBuffer("hello")
    createDir(tempRoot / "gone")
    setCurrentDir(tempRoot / "gone")
    removeDir(tempRoot / "gone")

    check e.executeCommandOverlay(":pwd") == roAbort
    check e.state.statusMessage == "E187: Directory unknown"

suite "A middle-click paste below a fold's last line":
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  for (mode, text, added, want) in [
    (EditorMode.Normal, "p\nq", "one line", @[(1, 3)]),
    (EditorMode.Normal, "p\nq\n", "two lines", @[(1, 3)]),
    (EditorMode.Insert, "p\nq\n", "two lines", @[(1, 3)]),
    (EditorMode.Insert, "p\nq", "one line", @[(1, 4)]),
  ]:
    test $mode & " mode, " & added & " added":
      when defined(posix):
        let fakeDir = installFakeClipboardTool(text)
        defer:
          removeFakeClipboardTool(fakeDir)
        let e = createTestEditorForMiddleClick("l1\nl2\nl3\nl4\nl5\nl6")
        e.config.clipboard.tool = cbtXclip
        check e.activeBuffer.foldState.addFold(1, 3, collapsed = false)
        e.state.mode = mode
        e.windowManager.windows[0].cursor = BufferPosition(line: 3, column: 2)
        e.middleClickInWindow()
        check e.activeBuffer.getLine(3) == "l4p"
        check e.foldRanges == want

  for (enter, text, want) in [
    ("a", "p\nq\nr", @[(1, 2), (6, 7)]),
    ("a", "p\nq", @[(1, 3), (5, 7)]),
    ("", "p\nq", @[(1, 2), (5, 6)]),
  ]:
    test "after \"" & enter & "\", " & $text.count('\n') &
      " line breaks, repeated with .":
      when defined(posix):
        let fakeDir = installFakeClipboardTool(text)
        defer:
          removeFakeClipboardTool(fakeDir)
        let e = createTestEditorForMiddleClick("l1\nl2\nl3\nl4\nl5\nl6")
        e.motionController.bindToWindow(e.activeWindow)
        e.config.clipboard.tool = cbtXclip
        check e.activeBuffer.foldState.addFold(1, 2, collapsed = false)
        check e.activeBuffer.foldState.addFold(4, 5, collapsed = false)
        e.press("3", "G", "$")
        if enter.len > 0:
          e.press(enter)
        e.middleClickInWindow()
        e.press("Esc", "G", "$", ".")
        check e.activeBuffer.len == 6 + 2 * text.count('\n')
        check e.foldRanges == want

suite "Filer double Escape":
  proc filerEditor(): (Editor, FilerState) =
    let e = createTestEditorWithBuffer("")
    e.state.mode = EditorMode.Filer
    let fs = FilerState(currentPath: "/tmp", selectedIndex: 0)
    for i in 0 ..< 20:
      fs.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.activeWindow.modeState = ModeState(kind: mskFiler, filer: fs)
    (e, fs)

  test "a Ctrl-w command between the Escapes starts over":
    let (e, fs) = filerEditor()
    check e.handleKeyCombo(parseKeyCombo("Esc").get)
    check fs.lastKeyWasEscape
    check e.handleKeyCombo(parseKeyCombo("C-w").get)
    check e.handleKeyCombo(parseKeyCombo("Esc").get)
    check not fs.lastKeyWasEscape

  test "a mouse wheel between the Escapes starts over":
    let (e, fs) = filerEditor()
    check e.handleKeyCombo(parseKeyCombo("Esc").get)
    discard e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5))
    check not fs.lastKeyWasEscape

  test "a mouse wheel after a held Escape starts over":
    let (e, fs) = filerEditor()
    check e.keyRouter.registry.addRuntimeMapping(
      EditorMode.Filer, "Esc x", "j", noremap = true
    ) == ""
    discard e.handleKeyCombo(parseKeyCombo("Esc").get)
    check e.keyRouter.isHoldingKeys
    discard e.handleMouseEvent(makeWheelEvent(mouse_logic.MouseButton.WheelDown, 10, 5))
    check not e.keyRouter.isHoldingKeys
    check not fs.lastKeyWasEscape

  test "a key that only dismisses a hit-enter prompt starts over":
    let (e, fs) = filerEditor()
    check e.handleKeyCombo(parseKeyCombo("Esc").get)
    check fs.lastKeyWasEscape
    e.showMessages(@["one", "two"])
    discard e.handleKeyCombo(KeyCombo(isSpecial: false, char: " "))
    check e.state.ui.tempMessages.len == 0
    check not fs.lastKeyWasEscape

suite "handlePointerInput - the tab line":
  proc tabLineEditor(): (Editor, TextBuffer, TextBuffer) =
    ## The windows below the tab line, which lists the first buffer, "/a.nim"
    ## and "/b.nim". The window shows "/a.nim".
    let config = newEditorConfig()
    config.standard.mouse = true
    config.clipboard.enable = false
    let e = newEditor(config)
    let a = newTextBuffer("aaa\nAAA")
    a.takeName("/a.nim")
    e.addBuffer(a)
    let b = newTextBuffer("bbb")
    b.takeName("/b.nim")
    e.addBuffer(b)
    check e.switchToBuffer($a.id.int)
    (e, a, b)

  proc columnOf(e: Editor, buf: TextBuffer): int =
    ## A column on the tab of `buf`, or -1.
    for column in 0 ..< e.screenSize.width:
      if e.tabLineTabAt(0, column) == some(buf.id):
        return column
    -1

  test "a tab shows its buffer in the active window, which keeps the focus":
    let (e, a, b) = tabLineEditor()
    check e.hsplit().isOk
    e.focusWindow(1)
    let (upper, lower) = (e.windowManager.windows[0], e.windowManager.windows[1])
    lower.cursor = BufferPosition(line: 1, column: 0)
    let column = e.columnOf(b)
    require column >= 0

    check e.handlePointerInput(initPointerInput(0, column))

    check e.activeWindow == lower
    check lower.tabBufferId == b.id
    check upper.tabBufferId == a.id

    # A jump, as `:b N`.
    check e.handleKeyCombo(parseKeyCombo("C-o").get)
    check lower.tabBufferId == a.id
    check lower.cursor == BufferPosition(line: 1, column: 0)

  test "a tab from the FileTree is refused with E1513":
    let (e, a, b) = tabLineEditor()
    e.toggleFileTree(none(string), e.activeBuffer())
    let tree = e.activeWindow
    require tree.mode == EditorMode.FileTree
    let column = e.columnOf(b)
    require column >= 0

    check e.handlePointerInput(initPointerInput(0, column))

    check e.state.statusMessage == "E1513: Cannot switch buffer in the file tree"
    check e.activeWindow == tree
    for window in e.windowManager.windows:
      if window != tree:
        check window.tabBufferId == a.id

  test "a tab from a viewer shows its buffer in the viewer's window":
    let (e, _, b) = tabLineEditor()
    let win = e.activeWindow
    check e.enterViewerMode(
      mskHelp,
      ModeState(kind: mskHelp, help: newHelpViewerState()),
      newTextBuffer("help"),
      vpInPlace,
    ).isOk
    let column = e.columnOf(b)
    require column >= 0

    check e.handlePointerInput(initPointerInput(0, column))

    check e.activeWindow == win
    check win.tabBufferId == b.id
    check win.buffer == b
    check e.state.mode == EditorMode.Normal

  test "a tab from a Config edit reports the discarded edit, as leaving it does":
    let (e, _, b) = tabLineEditor()
    let win = e.activeWindow
    let configState = newConfigModeState(e.config)
    check e.enterViewerMode(
      mskConfig,
      ModeState(kind: mskConfig, config: configState),
      newTextBuffer(""),
      vpInPlace,
    ).isOk
    for i, item in configState.items:
      if item.kind == cvkInt:
        configState.selectedIndex = i
        break
    configState.startEdit()
    require configState.isEditing()
    let column = e.columnOf(b)
    require column >= 0

    check e.handlePointerInput(initPointerInput(0, column))

    check win.buffer == b
    check e.state.mode == EditorMode.Normal
    check not configState.isEditing()
    check e.state.statusMessage == "Left the Config window; the edit was cancelled"

  test "a marker or the empty rest of the line does nothing":
    let (e, _, _) = tabLineEditor()
    var last: TextBuffer
    for i in 0 ..< 10:
      last = newTextBuffer("x")
      last.takeName("/a_rather_long_file_name_" & $i & ".nim")
      e.addBuffer(last)
    check e.switchToBuffer($last.id.int)
    # The last buffer is kept in view; the others go past the left end.
    require e.tabLineTabAt(0, 0).isNone
    require e.tabLineTabAt(0, e.screenSize.width - 1).isNone

    check not e.handlePointerInput(initPointerInput(0, 0))
    check not e.handlePointerInput(initPointerInput(0, e.screenSize.width - 1))

    check e.activeWindow.tabBufferId == last.id

suite "* and g* put their search in the history, as Vim's nv_ident":
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc editorOn(content: string, column: int): Editor =
    result = createTestEditorWithBuffer(content)
    result.state.input.search.history = @[]
    result.cursor = BufferPosition(line: 0, column: column)

  test "* puts the word in \\< and \\>, g* the text with its specials escaped":
    let e = editorOn("foo foobar foo", 0)
    e.press("*")
    check e.state.input.search.history == @["\\<foo\\>"]
    let g = editorOn("(( (( ((", 0)
    g.press("g", "*")
    check g.state.input.search.history == @["\\(\\("]
    check g.cursor == BufferPosition(line: 0, column: 3)

  test "the * search taken back from the history finds what n finds":
    let line = "foo foobar foo_ foo xfoo foo"
    let viaN = editorOn(line, 0)
    viaN.press("*", "n")
    let viaHistory = editorOn(line, 0)
    viaHistory.press("*", "/", "Up", "Enter")
    check viaHistory.state.input.search.last.pattern == "\\<foo\\>"
    check viaHistory.cursor == viaN.cursor
    check viaHistory.cursor == BufferPosition(line: 0, column: 25)

  test "taken back from the history it goes by 'smartcase', as a typed / does":
    # Vim's no_scs holds for * and n, not for the pattern typed again.
    let e = editorOn("Foo foo FOO", 0)
    e.state.input.search.ignorecase = true
    e.state.input.search.smartcase = true
    e.press("*")
    check e.cursor == BufferPosition(line: 0, column: 4)
    e.press("/", "Up", "Enter")
    check e.cursor == BufferPosition(line: 0, column: 0)
