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

import
  std/[
    unittest, options, tables, os, times, posix, sequtils, deques, monotimes, json,
    importutils,
  ]
from std/tempfiles import createTempDir
from std/strutils import
  align, contains, continuesWith, count, endsWith, escape, join, repeat, replace, split,
  startsWith, strip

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
    key_router, completion, signature_help, macro_recording, wanted_column, hover_popup,
    editor_window_layout, config_mode, viewer_mode, keybind_config,
  ]
import ../src/moepkg/handler {.all.}
from ../src/moepkg/types/background_process_types import BackgroundProcessCommand
from ../src/moepkg/command_completion import
  isActive, getSelectedCommand, CompletionMode
from ../src/moepkg/syntax/tokenizer import SourceLanguage
import ../src/moepkg/editor_build_jobs {.all.}
import ../src/moepkg/job_lanes
import ../src/moepkg/[child_process, posix_wait]
import ../src/moepkg/[lsp_integration, lsp_service]
import ../src/moepkg/lsp/worker
from ../src/moepkg/lsp/protocol/types import parseServerCapabilities
import ../src/moepkg/terminal_mode
import ../src/moepkg/terminal/[pty, ansi_parser]
import ../src/moepkg/command_handlers/result_processor
import ../src/moepkg/hit_enter
import ../src/moepkg/command_handlers/[handler_result, misc_ops, editor_ops]
from ../src/moepkg/help_viewer import newHelpViewerState
from ../src/moepkg/log_viewer import newLogViewerState
from ../src/moepkg/command_handlers/editor_ops import
  toggleFileTree, focusFileTreeWindow
from ../src/moepkg/app_info import generateVersionInfoMessage

isolateUserDirs()

proc showMessages(e: Editor, lines: seq[string]) =
  ## Put up temporary messages as a listing does, on the editor's screen.
  e.state.ui.showTempMessages(lines, tempMessageRows(e.screenSize.height))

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

proc createTestEditorWithBuffer(content: string): Editor =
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
    e.state.mode = EditorMode.Help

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
    check e.state.visualSelection.start == BufferPosition(line: 1, column: 0)
    check e.state.visualSelection.current == BufferPosition(line: 1, column: 0)

    check e.handlePointerInput(initPointerInput(2, 2, action = paDrag))
    check e.state.visualSelection.current == BufferPosition(line: 2, column: 0)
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
    check e.state.insertResume == irNone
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
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 5)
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
      mode: EditorMode.Help,
    )
    rightWindow.modeState = ModeState(kind: mskHelp, help: newHelpViewerState())
    e.windowManager.windows.add(rightWindow)

    let outcome = e.handleScrollInput(initScrollInput(5, 50, 3))

    check outcome.appliedRows == 3
    check rightWindow.viewport.topLine == 3
    check rightWindow.viewport.detachedFromCursor
    check rightWindow.cursor.line == 0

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
    check e.keyRouter.registry.addRuntimeMappingExpanded(EditorMode.Help, "Q", "<Nop>") ==
      ""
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
    check e.executeCommandOverlay(":log") == roContinue
    require e.activeWindow.mode == EditorMode.LogViewer
    let shown = e.activeBuffer.getLine(0)
    e.map(EditorMode.LogViewer, "Space w", "w " & path)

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
      (EditorMode.LogViewer, "Space t", @["Space", "t"]),
    ]:
      let (e, _) = createEditorForMapped("moe_test_mapped_terminal.txt")
      if mode == EditorMode.LogViewer:
        check e.executeCommandOverlay(":log") == roContinue
        require e.activeWindow.mode == EditorMode.LogViewer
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
    check e.executeCommandOverlay(":log") == roContinue
    require e.activeWindow.mode == EditorMode.LogViewer
    e.map(EditorMode.LogViewer, "Space c", "overlay_switch command")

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

template withFakePrimary(text: string, body: untyped) =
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

proc createTestEditorForMiddleClick(content: string): Editor =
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

proc middleClickInWindow(e: Editor, row = 2, col = 5) =
  ## Middle-click inside the active window's text area. The cell matters: the
  ## click picks the paste target, not the focused window.
  e.middleClickPaste(row, col)

proc makeMiddleClickEvent(x, y: int): Event =
  Event(
    kind: EventKind.Mouse,
    mouse: MouseEvent(
      kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Middle, x: x, y: y
    ),
  )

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
    term.text = win.buffer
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
      check e.state.insertResume == irNone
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
      check e.state.insertResume != irNone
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
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "xabc"

  test "a macro that fails stays in Normal mode, as in Vim":
    # Vim 9.2 with @a = jx on one line: the error flushes the Insert queued
    # after the register with the rest of it, so `i<C-o>@a~` toggles a case.
    let e = createEditorForCtrlO("abcdef")
    e.state.pendingInput.macroState.registers['a'] = @["'", "z", "x"]

    e.press("i", "C-o", "@", "a")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume == irNone

    e.press("~")
    check e.activeBuffer.getLine(0) == "Abcdef"

  test "@: resumes Insert after the repeated command":
    let e = createEditorForCtrlO("abc")
    e.press(":", "n", "o", "h", "Enter")

    e.press("i", "C-o", "@", ":")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone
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
    check e.state.insertResume == irNone
    check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "Escape in a mapping resumes Insert as when typed":
    let e = createEditorForCtrlO("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "i C-o d Esc Z"
    ).len == 0

    e.press("Q")

    check e.activeBuffer.getLine(0) == "Zabc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone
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
    check e.state.insertResume != irNone

    e.press("x", "Y")
    check e.activeBuffer.getLine(0) == "axYc"

  test "the keys of a mapping that starts in Visual mode stay commands, as in Vim":
    # Vim 9.2 with `xnoremap X dp`: `i<C-o>vlX` puts what d deleted.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "X", "d p").len == 0

    e.press("i", "C-o", "v", "l", "X")

    check e.activeBuffer.getLine(0) == "cabdef"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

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
    check e.state.insertResume != irNone

    e.press("l", "Z")
    check e.activeBuffer.getLine(0) == "cZdef"

  test "a mapping that starts in Visual mode and leaves the Insert it enters ends the wait, as in Vim":
    # Vim 9.2 with `xnoremap X cfoo<Esc>`: the x after `li<C-o>vlX` deletes.
    let e = createEditorForCtrlO("abcdef")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Visual, "X", "c f o o Esc").len ==
      0

    e.press("l", "i", "C-o", "v", "l", "X")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone

    e.press("k", "Z")
    check e.activeBuffer.getLine(0) == "foojkZabc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone

  test "Ctrl-o leaves Insert without the wait if the session cannot commit":
    let e = createEditorForCtrlO("abc")

    e.press("i")
    # The commit fails on a transaction flag left without its record.
    e.activeBuffer.currentTransaction = none(BufferTransaction)
    e.press("C-o")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume == irNone
    check e.state.statusMessage.contains("Failed to commit transaction")

  test "Ctrl-o that cannot commit past the end of the line leaves the cursor as Escape does":
    let e = createEditorForCtrlO("abc")

    e.press("A")
    e.activeBuffer.currentTransaction = none(BufferTransaction)
    e.press("C-o")

    check e.state.insertResume == irNone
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
    check e.state.insertResume == irNone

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
    check e.state.insertResume != irNone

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
    check e.state.insertResume == irNone
    check e.cursor == BufferPosition(line: 0, column: 2)

  test "a read-only buffer keeps the message of the command, as in Vim":
    # Vim 9.2 resumes Insert in a 'nomodifiable' buffer without a word; E21
    # comes only with the first character typed.
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o")
    e.activeBuffer.readOnly = true

    e.press("'", "z")

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume == irNone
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
      check e.state.insertResume == irNone
      check e.activeBuffer.inTransaction

  test "Visual mode entered after Ctrl-o resumes Insert when it ends, as in Vim":
    let e = createEditorForCtrlO("abc def")

    e.press("i", "C-o", "v")
    check e.state.mode == EditorMode.Visual
    check e.state.insertResume != irNone

    e.press("e", "d")
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

    e.press("x")
    check e.activeBuffer.getLine(0) == "x def"

  test "Escape in Visual mode entered after Ctrl-o resumes Insert":
    let e = createEditorForCtrlO("abc")

    e.press("i", "C-o", "V", "Esc")

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone
    check not e.state.isCommandOverlay

  test "Ctrl-C in a search resumes Insert":
    let e = createEditorForCtrlO("abc")
    e.press("i", "C-o", "/", "b")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone
    check not e.state.isSearchOverlay

  test "Ctrl-C stays in Normal mode, as in Vim":
    let e = createEditorForCtrlO("abc")
    e.press("A", "C-o")

    discard e.handleEvent(quitEvent)

    check e.state.mode == EditorMode.Normal
    check e.state.insertResume == irNone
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
    check e.state.insertResume == irNone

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
    check e.state.insertResume == irNone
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
    check e.state.insertResume == irNone
    check e.activeBuffer.inTransaction

    check e.handleKeyCombo(ctrlOKey)
    check e.handleKeyCombo(ctrlRKey)

    check $e.activeBuffer.getLine(0) == "abc"
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone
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
    check e.state.insertResume == irNone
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

proc enterRecentFileWith(e: Editor, paths: seq[string]) =
  ## Enter Recent File mode in a split window with a fixed entry list.
  check e.enterRecentFileMode().isOk
  check e.activeWindow.modeState.kind == mskRecentFile
  e.activeWindow.modeState.recentFile.items = @[]
  for p in paths:
    e.activeWindow.modeState.recentFile.items.add RecentFileEntry(path: p)
  e.activeWindow.modeState.recentFile.selectedIndex = 0
  e.state.mode = EditorMode.RecentFile
  e.activeWindow.mode = EditorMode.RecentFile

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

proc typeKeys(e: Editor, keys: string): bool =
  ## False when any key ended the editor.
  for ch in keys:
    if not e.handleKeyCombo(KeyCombo(isSpecial: false, char: $ch, modifiers: {})):
      return false
  true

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
    require e.state.mode == EditorMode.Help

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
    require e.state.mode == EditorMode.LogViewer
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
    require e.state.mode == EditorMode.LogViewer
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
      EditorMode.Help,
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
    check e.state.mode == EditorMode.LogViewer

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
    require e.state.mode == EditorMode.Help
    check e.processResult(HandlerResult(kind: hrVSplit), e.activeBuffer())
    require e.state.mode == EditorMode.Help
    require e.windowManager.windows.len == 3

    check e.typeCommand("x")

    check e.windowManager.windows.len == 2

  test ":q beside a window showing Help in place quits, as Vim skips any help window":
    let e = createTestEditorWithBuffer("hello")
    let fileWin = e.activeWindow
    require e.vsplit().isOk
    require e.enterViewerMode(
      EditorMode.Help,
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
      EditorMode.Help,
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
      EditorMode.Help,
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
      EditorMode.LogViewer,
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
      EditorMode.LogViewer,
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
      EditorMode.LogViewer,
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
      EditorMode.LogViewer,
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
      EditorMode.Help,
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
    check e.state.mode == EditorMode.Help

suite "Ctrl-C in Terminal mode":
  proc fakeTerminalState(): TerminalState =
    TerminalState(
      pty: PtyHandle(masterFd: -1, childPid: Pid(0), closed: true),
      grid: newTerminalGrid(80, 24),
      exitCode: none(int),
      waitingForCtrlN: false,
      needsBufferRefresh: false,
    )

  proc createTerminalEditor(subMode: TerminalSubMode): Editor =
    result = createTestEditorWithBuffer("")
    let termState = fakeTerminalState()
    result.terminalStates[result.activeWindow.buffer.id] = termState
    termState.text = result.activeWindow.buffer
    termState.text.isUtilityBuffer = true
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
    check e.state.insertResume != irNone
    check not e.activeBuffer.inTransaction
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 4)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 8)

    check e.handleKeyCombo(charKey("d"))

    check e.activeBuffer.getLine(0) == "say "
    check e.state.mode == EditorMode.Insert
    check e.state.insertResume == irNone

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
      check e.state.mode == EditorMode.LogViewer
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
    e.state.previousMode = EditorMode.LogViewer

    discard e.processResult(
      HandlerResult(kind: hrHandled, modeTransition: some(EditorMode.VisualLine)),
      e.activeBuffer(),
    )
    check e.state.mode == EditorMode.VisualLine
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 0)

    check e.handleInterrupt()

    check e.state.mode == EditorMode.LogViewer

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
      needsBufferRefresh: false,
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
        needsBufferRefresh: false,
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

suite "handleKeyCombo - the column vertical moves want":
  # Vim 9.2 keeps it across vertical moves, scrolls and commands that leave the
  # cursor and text alone, and takes it from the cursor again after any other
  # move, an edit, an operator, entering Insert or Replace, or leaving Visual
  # (curswant).
  proc createEditorForColumn(content: string): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal

  for (name, content, keys, typed) in [
    (
      "Insert keeps it across vertical moves",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "Down", "Down"],
      "abcdefghZij",
    ),
    (
      "Insert takes it again on entry",
      "abcdefgh\nabc\nabcdefgh",
      @["7", "l", "j", "i", "Down"],
      "abZcdefgh",
    ),
    (
      "Insert takes it again after typing",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "Down", "X", "Down"],
      "abcZdefghij",
    ),
    (
      "Replace takes it again on entry",
      "abcdefgh\nabc\nabcdefgh",
      @["7", "l", "j", "R", "Down"],
      "abZdefgh",
    ),
    (
      "Replace takes it again after typing",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "R", "Down", "X", "Down"],
      "abcZefghij",
    ),
    (
      "a search takes it again",
      "abcdefgh\nxyz\nabcdefgh",
      @["$", "j", "?", "y", "Enter", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "an edit takes it again",
      "abcdefgh\nabc\nabcdefgh",
      @["$", "j", "x", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "an edit that keeps the cursor takes it again",
      "abcdefgh\nabc\nabcdefgh",
      @["$", "j", "r", "X", "j", "i"],
      "abZcdefgh",
    ),
    (
      "a scroll that moves the cursor keeps it",
      "ab\nabcdefgh\n".repeat(15),
      @["j", "$", "k", "C-e", "j", "j", "i"],
      "abcdefgZh",
    ),
    (
      "a scroll that pushes the cursor puts it on the column",
      "ab\nabcdefgh\n".repeat(15),
      @["j", "$", "k", "C-e", "i"],
      "abcdefgZh",
    ),
    (
      "a scroll that pushes the cursor keeps the column it had",
      "abcdefgh\nab\nabcdefgh\n" & "x\n".repeat(30),
      @["7", "l", "C-e", "C-e", "i"],
      "abcdefgZh",
    ),
    (
      "a vertical move after a scroll that pushed the cursor keeps it",
      "abcdefgh\nab\nabcdefgh\n" & "x\n".repeat(30),
      @["7", "l", "C-e", "j", "i"],
      "abcdefgZh",
    ),
    (
      "leaving Insert takes it again",
      "abcdefghij\n\nabcdefghij",
      @["8", "l", "i", "Down", "Escape", "j", "i"],
      "Zabcdefghij",
    ),
    (
      "leaving Replace takes it again",
      "abcdefgh\nabcde\nabcdefgh",
      @["7", "l", "R", "Down", "Escape", "j", "i"],
      "abcdZefgh",
    ),
    (
      "going back to Insert after a <C-o> command keeps it",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "C-o", "j", "Down"],
      "abcdefghZij",
    ),
    (
      "entering Insert with a <C-o> command takes it again",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "C-o", "j", "C-o", "i", "Down"],
      "aZbcdefghij",
    ),
    (
      "going back to Insert from a cancelled <C-o> command line keeps it",
      "abcdefghij\nab\nabcdefghij",
      @["8", "l", "i", "Down", "C-o", ":", "Escape", "Down"],
      "abcdefghZij",
    ),
    # The preview moves the cursor as Vim's incsearch does.
    (
      "a cancelled :s whose preview moved the cursor takes it again",
      "abcdefghij\nab\nabcdefghij",
      @["7", "l", "j", ":", "s", "/", "a", "/", "b", "Escape", "j", "i"],
      "aZbcdefghij",
    ),
    (
      "a cancelled search whose preview moved the cursor takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "/", "c", "Escape", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "a yank of lines takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "y", "y", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "a yank that leaves the cursor takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "y", "l", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "leaving Visual takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "v", "Escape", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "leaving Visual Line takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "V", "Escape", "j", "i"],
      "aZbcdefgh",
    ),
    (
      "0 in place takes it again",
      "abcdefgh\n\nabcdefgh",
      @["7", "l", "j", "0", "j", "i"],
      "Zabcdefgh",
    ),
    (
      "a command that leaves the cursor and text alone keeps it",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "z", "z", "m", "a", "j", "i"],
      "abcdefgZh",
    ),
    (
      "a move that fails in place keeps it",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "l", "f", "z", "j", "i"],
      "abcdefgZh",
    ),
    (
      "an operator whose motion fails keeps it",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "d", "f", "z", "j", "i"],
      "abcdefgZh",
    ),
    (
      "a cancelled operator keeps it",
      "abcdefgh\nab\nabcdefgh",
      @["7", "l", "j", "d", "Escape", "j", "i"],
      "abcdefgZh",
    ),
    (
      "a macro that moves after its vertical move takes it again",
      "abcdefgh\nab\nabcdefgh\nabcdefgh",
      @[
        "7", "l", "q", "a", "j", "/", "c", "Enter", "q", "g", "g", "7", "l", "@", "a",
        "j", "i",
      ],
      "abZcdefgh",
    ),
    (
      "a macro keeps the column its last vertical move kept",
      "abcdefghij\nab\nabcdefghij",
      @["q", "a", "l", "j", "q", "k", "4", "l", "@", "a", "j", "i"],
      "abcdefZghij",
    ),
    # The column is a screen cell from the line start (tabstop 2 here).
    (
      "a tab on the way keeps the screen column",
      "\tbcdef\nabcdefgh",
      @["l", "j", "i"],
      "abZcdefgh",
    ),
    (
      "the cursor on a tab aims for its last cell",
      "\tbcdef\nabcdefgh",
      @["j", "i"],
      "aZbcdefgh",
    ),
    (
      "a wide character on the way keeps the screen column",
      "日本語x\nabcdefgh",
      @["l", "j", "i"],
      "abZcdefgh",
    ),
    (
      "a vertical move into a wide character lands on it",
      "abcdefgh\n日本語x\nabcdefgh",
      @["3", "l", "j", "i"],
      "日Z本語x",
    ),
    (
      "Insert aims for a tab's first cell",
      "\tbcdef\nabcdefgh",
      @["i", "Down"],
      "Zabcdefgh",
    ),
    (
      "a scroll that pushes the cursor off a tab aims for its last cell",
      "\tb\nabcdefgh\n" & "x\n".repeat(30),
      @["C-e", "i"],
      "aZbcdefgh",
    ),
    (
      "$ makes vertical moves stick to line ends",
      "abc\nab\nabcdefgh",
      @["$", "j", "j", "a"],
      "abcdefghZ",
    ),
    (
      "$ sticks to line ends even with a count past the last line",
      "abcdefgh\nab\nab",
      @["G", "9", "$", "k", "k", "a"],
      "abcdefghZ",
    ),
    (
      "$ on an empty line sticks to line ends",
      "abcdefgh\n\nabcdefgh",
      @["j", "$", "j", "a"],
      "abcdefghZ",
    ),
    (
      "Insert <End> makes vertical moves stick to line ends",
      "abc\nab\nabcdefgh",
      @["i", "End", "Down", "Down"],
      "abcdefghZ",
    ),
    (
      "a scroll that pushes the cursor after $ keeps it on line ends",
      "abcdefgh\nab\nabcdefghij\n" & "x\n".repeat(30),
      @["$", "C-e", "C-e", "a"],
      "abcdefghijZ",
    ),
    (
      "g_ takes it again",
      "abcdefgh\nab\nabcdefgh",
      @["$", "j", "g", "_", "k", "a"],
      "abZcdefgh",
    ),
    (
      "g_ sticks to line ends when its count goes past the last line",
      "abcdefgh\nab\nab",
      @["G", "9", "g", "_", "k", "k", "a"],
      "abcdefghZ",
    ),
    (
      "g_ goes count - 1 lines down",
      "abc  \nab  \nabcdefgh",
      @["2", "g", "_", "a"],
      "abZ  ",
    ),
    (
      "going back to Insert after <C-o>$ goes past the end",
      "abcdef\nab",
      @["i", "C-o", "$"],
      "abcdefZ",
    ),
    (
      "a <C-o> command aims for the cell Insert showed",
      "abcdefgh\n日\tx",
      @["j", "l", "i", "C-o", "k"],
      "abZcdefgh",
    ),
    (
      "going back to Insert compares the column with the cell Insert shows",
      "abcdef\n\t",
      @["l", "i", "C-o", "j"],
      "\tZ",
    ),
    (
      "x on an empty line takes it again",
      "abcdefgh\n\nabcdefgh",
      @["7", "l", "j", "x", "j", "i"],
      "Zabcdefgh",
    ),
    (
      "yl on an empty line takes it again",
      "abcdefgh\n\nabcdefgh",
      @["7", "l", "j", "y", "l", "j", "i"],
      "Zabcdefgh",
    ),
  ]:
    test name & ", as in Vim":
      let e = createEditorForColumn(content)

      for key in keys & @["Z"]:
        check e.handleKeyCombo(parseKeyCombo(key).get)

      check e.activeBuffer.getLine(e.cursor.line) == typed

  for (name, content, keys, lines) in [
    (
      "v$ makes vertical moves stick to line ends",
      "abc\nabcdefgh\nab",
      @["v", "$", "j", "d"],
      @["ab"],
    ),
    (
      "Visual keeps the line end $ made",
      "abcdef\nab\nabcdefghij",
      @["$", "v", "j", "j", "d"],
      @["abcde"],
    ),
    (
      "Visual started on a tab aims for its last cell, as Normal showed it",
      "a\t\tb\nabcdefghijkl",
      @["2", "l", "v", "j", "d"],
      @["a\tefghijkl"],
    ),
    (
      "Visual back on its start aims for a tab's first cell",
      "a\t\tb\nabcdefghijkl",
      @["2", "l", "v", "l", "h", "j", "d"],
      @["a\tdefghijkl"],
    ),
    (
      "Visual back on its start from past the end aims for a tab's first cell",
      "a\t\t\nabcdefghijkl",
      @["2", "l", "v", "$", "h", "j", "d"],
      @["a\tdefghijkl"],
    ),
  ]:
    test name & ", as in Vim":
      let e = createEditorForColumn(content)

      for key in keys:
        check e.handleKeyCombo(parseKeyCombo(key).get)

      var got: seq[string]
      for i in 0 ..< e.activeBuffer.len:
        got.add e.activeBuffer.getLine(i)
      check got == lines

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc settle(e: Editor) =
    ## Let a smooth scroll run to its end.
    let frame = newBuffer(80, 24)
    var frames = 0
    while e.state.windowDisplay.scrollAnimation.active and frames < 10_000:
      discard e.updateForFrame(frame)
      inc frames
    check not e.state.windowDisplay.scrollAnimation.active

  for smooth in [false, true]:
    test "a page scroll drops it and goes to the indent (smooth: " & $smooth & ")":
      # Vim's 'startofline'.
      let e = createEditorForColumn("ab\n" & "  abcdefgh\n".repeat(60))
      e.config.smoothScroll.enable = smooth
      e.press("j", "$", "k", "C-d")
      e.settle()
      check e.cursor.line > 1
      check e.cursor.column == 2
      e.press("j", "i", "Z")

      check e.activeBuffer.getLine(e.cursor.line) == "  Zabcdefgh"

  test "a new split window takes it from the cursor when the window split has none":
    let e = createEditorForColumn("abcdefgh\nabcdefgh")
    e.press("3", "l")
    check e.hsplit().isOk
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(1) == "abcZdefgh"

  test "a new split window takes it from the window split, as in Vim":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("7", "l", "j")
    check e.hsplit().isOk
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "abcdefgZh"

  test "a split by a command keeps it in the new window":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    let origin = e.activeWindow
    e.press("7", "l", "j", ":", "s", "p", "Enter")
    check e.activeWindow != origin
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "abcdefgZh"

  test "a command that splits and jumps takes it again in the new window":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("7", "l", "j")
    e.asCommand:
      check e.hsplit().isOk
      e.activeWindow.cursor = BufferPosition(line: 1, column: 0)
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "Zabcdefgh"

  test "an edit from another window keeps it, as in Vim":
    # Vim drops curswant only for the window's own commands.
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j")
    check e.hsplit().isOk
    e.press("k", "x")
    e.press("C-w", "w")
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(0) == "abcdefg"
    check e.activeBuffer.getLine(2) == "abcdefgZh"

  test "the window's own edit before it is left takes it again":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j", "r", "X")
    check e.hsplit().isOk
    e.press("C-w", "w")
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "aZbcdefgh"

  test "a command that puts another buffer in the window takes it again":
    let e = createEditorForColumn("abcdefgh\nab")
    e.press("7", "l", "j")
    let win = e.activeWindow
    let at = win.cursor
    require win.preferredColumn == 7
    let other = newTextBuffer("ab\nab")
    require other.contentVersion == win.buffer.contentVersion

    e.asCommand:
      win.setTab(other)
      win.cursor = at

    check win.preferredColumn == -1

  test "a move away and a jump back take it again, as in Vim":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j")
    let at = e.cursor
    e.press("/", "b", "Enter")
    check e.cursor != at
    e.press("C-o")
    check e.cursor == at
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "aZbcdefgh"

  test "a click that moves the cursor takes it again":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false
    e.press("$", "j")
    check e.handlePointerInput(initPointerInput(1, 0))
    check e.cursor == BufferPosition(line: 1, column: 0)
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "Zabcdefgh"

  test "a middle-click paste in Insert takes it again":
    when defined(posix):
      let fakeDir = installFakeClipboardTool("XY")
      defer:
        removeFakeClipboardTool(fakeDir)
      let e = createEditorForColumn("abcdefghij\nab\nabcdefghij")
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      e.press("8", "l", "i", "Down")
      check e.handleEvent(makeMiddleClickEvent(5, 2))
      check e.activeBuffer.getLine(1) == "abXY"
      e.press("Down", "Z")

      check e.activeBuffer.getLine(2) == "abcdZefghij"

  test "a macro's edit from another window keeps it where the macro began, as in Vim":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh\nxyz")
    e.press("7", "l", "j")
    check e.hsplit().isOk
    e.press("G", "C-w", "w")
    e.press("q", "a", "C-w", "w", "x", "C-w", "w", "q")
    e.press("@", "a")
    check e.activeBuffer.getLine(3) == "z"
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "abcdefgZh"

  test "an edit after a command run inside it changed windows keeps it in the window left, as in Vim":
    # As `:execute "normal! \<C-w>w" | s/x/X/` edits only the window entered.
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh\nxyz")
    e.press("7", "l", "j")
    check e.hsplit().isOk
    e.press("G", "C-w", "w")
    e.asCommand:
      e.press("C-w", "w")
      let buf = e.activeBuffer
      check buf.beginTransaction("test").isOk
      check buf.insertTextEnd(BufferPosition(line: 3, column: 0), "X").isOk
      check buf.commitTransaction().isOk
    e.press("C-w", "w", "j", "i", "Z")

    check e.activeBuffer.getLine(2) == "abcdefgZh"

  test "a command that keeps it and then moves takes it again":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j")
    let win = e.activeWindow
    e.asCommand:
      e.state.scrollCursor(BufferPosition(line: 2, column: 7))
      win.cursor = BufferPosition(line: 2, column: 2)

    check win.preferredColumn == -1

  test "a move before a command run inside another takes it again, as in Vim":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j")
    e.asCommand:
      e.activeWindow.cursor = BufferPosition(line: 0, column: 2)
      e.press("j")
    e.press("j", "i", "Z")

    check e.activeBuffer.getLine(2) == "abZcdefgh"

  test "a command that raises takes it again":
    let e = createEditorForColumn("abcdefgh\nab\nabcdefgh")
    e.press("$", "j")
    let win = e.activeWindow
    expect ValueError:
      e.asCommand:
        win.cursor = BufferPosition(line: 0, column: 0)
        raise newException(ValueError, "failed")

    check win.preferredColumn == -1

  for smooth in [false, true]:
    test "a half-page scroll onto a closed fold lands on its start and drops it (smooth: " &
      $smooth & ")":
      let e = createEditorForColumn("ab\n" & "abcdefgh\n".repeat(60))
      e.config.smoothScroll.enable = smooth
      e.press("j", "$", "k")
      # Where the scroll lands without folds, so a fold there takes its start.
      let target = block:
        let probe = createEditorForColumn("ab\n" & "abcdefgh\n".repeat(60))
        probe.config.smoothScroll.enable = smooth
        probe.press("C-d")
        probe.cursor.line
      require target > 1
      check e.activeBuffer.foldState.addFold(target, target + 3)
      e.press("C-d")
      e.settle()

      check e.cursor == BufferPosition(line: target, column: 0)
      e.press("j", "i", "Z")

      check e.cursor.line == target + 4
      check e.activeBuffer.getLine(target + 4) == "Zabcdefgh"

suite "handleKeyCombo - page scrolls":
  # Vim's pagescroll: the window scrolls and the cursor goes along, to the
  # indent of the line it lands on. A smooth scroll ends in the same place,
  # and a key during it runs there.
  proc createEditorForPages(
      smooth = false, replaced: openArray[(int, string)] = []
  ): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    var lines: seq[string]
    for i in 1 .. 200:
      lines.add "  line " & $i
    for (line, text) in replaced:
      lines[line] = text
    let buf = newTextBuffer(lines.join("\n"))
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.config.smoothScroll.enable = smooth
    # The first frame lays the window out on the screen.
    discard result.updateForFrame(newBuffer(80, 24))

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc settle(e: Editor) =
    let frame = newBuffer(80, 24)
    var frames = 0
    while e.state.windowDisplay.scrollAnimation.active and frames < 10_000:
      discard e.updateForFrame(frame)
      inc frames
    check not e.state.windowDisplay.scrollAnimation.active

  proc top(e: Editor): int =
    e.activeWindow.viewport.topLine

  proc halfWindow(): int =
    let e = createEditorForPages()
    e.press("C-d")
    e.top

  test "Ctrl-D scrolls the window and takes the cursor as many lines":
    let half = halfWindow()
    check half > 1
    let e = createEditorForPages()
    e.press("3", "j", "C-d")

    check e.top == half
    check e.cursor == BufferPosition(line: half + 3, column: 2)

  test "a count to Ctrl-D is how far Ctrl-D and Ctrl-U scroll from then on":
    let e = createEditorForPages()
    e.press("3", "C-d")
    check e.top == 3
    e.press("C-d")
    check e.top == 6
    e.press("C-u")
    check e.top == 3

  test "until the window's height changes, even back again":
    let
      e = createEditorForPages()
      plain = createEditorForPages()
    proc resize(height: int) =
      for x in [e, plain]:
        discard x.updateForFrame(newBuffer(80, height))

    proc bothDown(): tuple[e, plain: int] =
      ## How far a Ctrl-D in each scrolls.
      let before = (e.top, plain.top)
      e.press("C-d")
      plain.press("C-d")
      (e.top - before[0], plain.top - before[1])

    let height = e.activeWindow.viewport.height
    e.press("3", "C-d")
    check e.top == 3
    resize(20)
    let shorter = bothDown()
    check shorter.e == shorter.plain
    check shorter.plain > 3
    e.press("3", "C-d")
    resize(24)
    resize(20)
    check e.activeWindow.viewport.height < height
    let back = bothDown()
    check back.e == back.plain

  test "Ctrl-F and Ctrl-B scroll a page":
    let e = createEditorForPages()
    e.press("C-f")
    let page = e.top
    check page > 1
    check e.cursor == BufferPosition(line: page, column: 2)
    e.press("C-b")
    check e.top == 0
    check e.cursor.line > page

  test "a page scroll is no jump":
    let e = createEditorForPages()
    e.press("G", "g", "g")
    let jumps = e.state.jumpList.list.len
    e.press("C-d", "C-f", "C-u", "C-b")

    check e.state.jumpList.list.len == jumps

  test "Visual takes the selection along":
    let half = halfWindow()
    let e = createEditorForPages()
    e.press("v", "C-d")

    check e.state.mode == EditorMode.Visual
    check e.top == half
    check e.cursor.line == half

  for visual in ["v", "V", "C-v"]:
    for z in ["t", "z", ".", "b"]:
      test "z" & z & " in " & visual & " scrolls as in Normal and keeps the selection":
        # A line the window does not already show where z puts it.
        let line =
          case z
          of "t": 10
          of "b": 100
          else: 30
        let plain = createEditorForPages()
        plain.press(($(line + 1)).mapIt($it) & @["G"])
        let before = plain.top
        plain.press("z", z)
        let e = createEditorForPages()
        e.press(($line).mapIt($it) & @["G", visual, "j", "z", z])
        let mode = e.state.mode
        e.press("Esc")

        check mode != EditorMode.Normal
        check plain.top != before
        check e.top == plain.top
        check e.activeBuffer.lastVisual.get.start.line == line - 1
        check e.activeBuffer.lastVisual.get.cursor.line == line

  # Each z command, the one that keeps the column, and whether it moves to the
  # first non-blank.
  const ZScrolls = [
    ("t", "t", false),
    ("z", "z", false),
    ("b", "b", false),
    ("Enter", "t", true),
    (".", "z", true),
    ("-", "b", true),
    ("C-j", "t", true),
  ]

  for (z, plainZ, toFirstNonBlank) in ZScrolls:
    test "z" & z & " scrolls as z" & plainZ & " and puts the cursor on its column":
      let plain = createEditorForPages()
      plain.press("3", "0", "G", "z", plainZ)
      let e = createEditorForPages()
      e.press("3", "0", "G", "l", "l", "l", "z", z)

      check e.top == plain.top
      check e.cursor.line == 29
      check e.cursor.column == (if toFirstNonBlank: 2 else: 5)

    test "a count moves z" & z & " to that line, a jump away":
      let plain = createEditorForPages()
      plain.press("5", "0", "G", "z", plainZ)
      let e = createEditorForPages()
      e.press("1", "0", "G", "l", "l", "l")
      let jumps = e.state.jumpList.list.len
      e.press("5", "0", "z", z)

      check e.top == plain.top
      check e.cursor.line == 49
      check e.cursor.column == (if toFirstNonBlank: 2 else: 5)
      check e.state.jumpList.list.len == jumps + 1

    test "a count in Visual takes the selection to the line with z" & z:
      let e = createEditorForPages()
      e.press("1", "0", "G", "l", "l", "l", "v", "5", "0", "z", z)
      let mode = e.state.mode
      e.press("Esc")

      check mode == EditorMode.Visual
      check e.activeBuffer.lastVisual.get.start == BufferPosition(line: 9, column: 5)
      check e.activeBuffer.lastVisual.get.cursor ==
        BufferPosition(line: 49, column: (if toFirstNonBlank: 2 else: 5))

  # Vim counts a closed fold as one line and leaves the cursor in it, on the
  # count's line and its first non-blank, not the fold's.
  for (z, top, toFirstNonBlank) in [
    ("t", 39, false),
    ("z", 29, false),
    ("b", 19, false),
    ("Enter", 39, true),
    (".", 29, true),
    ("-", 19, true),
  ]:
    test "a count in a closed fold scrolls z" & z & " as Vim":
      let e = createEditorForPages(replaced = [(39, "        line 40")])
      check e.activeBuffer.foldState.addFold(39, 59)
      e.press("1", "0", "G", "l", "l", "l", "5", "0", "z", z)

      check e.top == top
      check e.cursor == BufferPosition(
        line: 49, column: (if toFirstNonBlank: 2 else: 5)
      )

  test "a count past the last line goes to the last line":
    let e = createEditorForPages()
    e.press("5", "0", "0", "z", "t")
    check e.cursor.line == 199

  test "a count on the cursor's line is no jump":
    let e = createEditorForPages()
    e.press("1", "0", "G")
    let jumps = e.state.jumpList.list.len
    e.press("1", "0", "z", "z")
    check e.cursor.line == 9
    check e.state.jumpList.list.len == jumps

  test "a count keeps the column where it can and the one vertical moves want":
    # Vim keeps curswant: after `$`, `j` goes on to the line's end.
    let e = createEditorForPages()
    e.press("5", "0", "G", "d", "$", "1", "0", "G", "$", "5", "0", "z", "t")
    check e.cursor == BufferPosition(line: 49, column: 1)
    e.press("j")
    check e.cursor == BufferPosition(line: 50, column: 8)

  test "a count leaves no column for vertical moves when none was wanted":
    # Vim works curswant out again from the new line, not the cell left.
    let e = createEditorForPages(
      replaced = [(9, "\tfoo"), (49, "abcdefgh"), (50, "abcdefgh")]
    )
    e.press("1", "0", "G", "0", "l", "l", "5", "0", "z", "t")
    check e.cursor == BufferPosition(line: 49, column: 2)
    e.press("j")
    check e.cursor == BufferPosition(line: 50, column: 2)

  test "a count past the end from the last line is a jump":
    let e = createEditorForPages()
    e.press("G")
    let jumps = e.state.jumpList.list.len
    e.press("5", "0", "0", "z", "t")
    check e.cursor.line == 199
    check e.state.jumpList.list.len == jumps + 1

  test "a count keeps the byte column, as Vim":
    let e = createEditorForPages(replaced = [(9, "日本語xyz"), (49, "abcdefghijkl")])
    e.press("1", "0", "G", "0", "l", "l", "l", "5", "0", "z", "t")
    check e.cursor == BufferPosition(line: 49, column: 9)

  test "a count lands on the character holding the byte column":
    let e = createEditorForPages(replaced = [(9, "abcdefgh"), (49, "日本語xyz")])
    e.press("1", "0", "G", "0", "l", "l", "l", "l", "5", "0", "z", "t")
    check e.cursor == BufferPosition(line: 49, column: 1)

  test "a count in Visual goes past the end of a shorter line, as Vim":
    let e = createEditorForPages(replaced = [(49, "ab")])
    e.press("4", "8", "G", "5", "|", "v", "5", "0", "z", "t")
    check e.cursor == BufferPosition(line: 49, column: 2)
    e.press("y")
    check e.state.registers.getRegister('"').lines == @["ne 48\n  line 49\nab\n"]

  test "a count after Ctrl-o goes past the end of a shorter line, as Vim":
    # Vim's check_cursor_col lets the cursor rest there while Insert waits to
    # resume (restart_edit).
    let e = createEditorForPages(replaced = [(9, "abcdef"), (49, "xyz")])
    e.press("1", "0", "G", "A", "C-o", "5", "0", "z", "t", "Z")
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(49) == "xyzZ"

  test "z puts a cursor left past the last line on that line's last character":
    let e = createEditorForPages()
    e.activeWindow.cursor = BufferPosition(line: 250, column: 40)
    e.press("z", "t")
    check e.cursor == BufferPosition(line: 199, column: 9)

  for visual in ["v", "V", "C-v"]:
    test "Ctrl-E and Ctrl-Y in " & visual & " scroll and take the selection along":
      let e = createEditorForPages()
      e.press(visual, "j", "C-e", "C-e")
      check e.state.mode != EditorMode.Normal
      check e.top == 2
      check e.cursor.line == 2
      e.press("C-y")
      check e.state.mode != EditorMode.Normal
      check e.top == 1
      check e.cursor.line == 2
      e.press("Esc")
      check e.activeBuffer.lastVisual.get.start.line == 0
      check e.activeBuffer.lastVisual.get.cursor.line == 2

  test "PageDown in Insert scrolls a page and stays in Insert":
    let e = createEditorForPages()
    e.press("C-f")
    let page = e.top
    let plain = e.cursor
    let i = createEditorForPages()
    i.press("i", "PageDown")

    check i.state.mode == EditorMode.Insert
    check i.top == page
    check i.cursor == plain

  proc rows(e: Editor): int =
    ## Rows of text the window shows.
    e.activeWindow.viewport.height - e.state.motionReservedLines()

  for (keys, down) in [
    (@["C-d"], true),
    (@["C-f"], true),
    (@["2", "C-f"], true),
    (@["C-f", "C-b"], false),
    (@["G", "C-u"], false),
  ]:
    test "a smooth scroll leaves the window where the plain one does and the cursor on its edge: " &
      keys.join(" "):
      let plain = createEditorForPages()
      plain.press(keys)
      let e = createEditorForPages(smooth = true)
      e.press(keys)
      check e.state.windowDisplay.scrollAnimation.active
      e.settle()

      check e.top == plain.top
      check e.cursor ==
        BufferPosition(
          line:
            if down:
              e.top + e.rows - 1
            else:
              e.top,
          column: 2,
        )
      check not e.activeWindow.viewport.detachedFromCursor

  test "a smooth scroll stops once the last line reaches the bottom row":
    let plain = createEditorForPages()
    plain.press("1", "0", "0", "C-f")
    check plain.top == 199
    let e = createEditorForPages(smooth = true)
    e.press("1", "0", "0", "C-f")
    e.settle()

    check e.top == 200 - e.rows
    check e.cursor == BufferPosition(line: 199, column: 2)

  test "a smooth Ctrl-D moves the cursor to the bottom row, then scrolls with it there":
    let plain = createEditorForPages()
    plain.press("3", "j", "C-d")
    let e = createEditorForPages(smooth = true)
    e.press("3", "j", "C-d")
    let bottom = e.rows - 1
    # The command puts it where the scroll ends, for what comes after it.
    check e.cursor.line == plain.top + bottom

    var
      moved = false
      scrolled = false
      frames = 0
    while e.state.windowDisplay.scrollAnimation.active and frames < 1000:
      discard e.updateForFrame(newBuffer(80, 24))
      inc frames
      if e.top == 0 and e.cursor.line in 4 ..< bottom:
        moved = true
      elif e.top in 1 ..< plain.top:
        check e.cursor.line - e.top == bottom
        scrolled = true
    check moved
    check scrolled
    check e.top == plain.top
    check e.cursor.line == plain.top + bottom

  test "a key during a smooth scroll runs where it ends":
    let settled = createEditorForPages(smooth = true)
    settled.press("C-f")
    settled.settle()
    settled.press("j")
    let e = createEditorForPages(smooth = true)
    e.press("C-f")
    check e.state.windowDisplay.scrollAnimation.active
    e.press("j")

    check not e.state.windowDisplay.scrollAnimation.active
    check e.top == settled.top
    check e.cursor == settled.cursor

  test "a typed Ctrl-C stops a smooth scroll where it shows, which a key finishes":
    let e = createEditorForPages(smooth = true)
    e.press("C-f")
    discard e.updateForFrame(newBuffer(80, 24))
    check e.state.windowDisplay.scrollAnimation.active
    let shown = e.top

    check e.handleInterrupt()

    check not e.state.windowDisplay.scrollAnimation.active
    check e.top == shown

  test "a key replayed during a smooth scroll runs where it ends":
    let typed = createEditorForPages(smooth = true)
    typed.press("C-d", "C-d", "j")
    typed.settle()
    let e = createEditorForPages(smooth = true)
    e.press("q", "a", "C-d", "C-d", "j", "q", "g", "g")
    e.settle()
    e.press("@", "a")
    e.settle()

    check e.top == typed.top
    check e.cursor == typed.cursor

  test "a cursor something else moves during a smooth scroll takes the window":
    let e = createEditorForPages(smooth = true)
    e.press("C-f")
    discard e.updateForFrame(newBuffer(80, 24))
    # As a jump an LSP reply makes between frames.
    e.activeWindow.cursor = BufferPosition(line: 120, column: 0)
    e.settle()
    discard e.updateForFrame(newBuffer(80, 24))

    check not e.activeWindow.viewport.detachedFromCursor
    check e.cursor == BufferPosition(line: 120, column: 0)
    check e.top in 120 - e.rows + 1 .. 120

  for keys in [@["C-d"], @["C-f"], @["1", "0", "0", "C-f"]]:
    test "a smooth scroll nothing slows down is the plain one: " & keys.join(" "):
      let plain = createEditorForPages()
      plain.press(keys)
      let e = createEditorForPages(smooth = true)
      e.config.smoothScroll.friction = 0
      e.config.smoothScroll.airDrag = 0
      e.press(keys)

      check not e.state.windowDisplay.scrollAnimation.active
      check e.top == plain.top
      check e.cursor == plain.cursor

suite "handleKeyCombo - the cell a cursor on a tab shows on":
  # Vim 9.2's getvcol puts it on a tab's last cell in Normal mode, and in
  # Visual when the cursor is after the anchor. Until the cursor moves, a mode
  # change keeps the cell it showed on before (w_virtcol), but entering or
  # leaving Insert, a scroll, a resize and entering the window work it out
  # again. Vertical moves still aim for the cell taken once after the column
  # they want was dropped (curswant).
  proc pressOn(content: string, keys: openArray[string]): Editor =
    var config = newEditorConfig()
    config.standard.tabStop = 8
    result = newEditor(config)
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    for key in keys:
      check result.handleKeyCombo(parseKeyCombo(key).get)

  for (name, content, keys, onTabEnd) in [
    ("Normal mode", "\tab", @["l", "h"], true),
    ("Insert mode", "\tab", @["i"], false),
    ("Replace mode", "\tab", @["R"], false),
    ("Visual after the anchor", "a\t\tb", @["l", "v", "l"], true),
    ("Visual before the anchor", "\t\tb", @["l", "v", "h"], false),
    ("Visual just entered", "\tab", @["v"], true),
    ("Visual line just entered", "\tab", @["V"], true),
    ("Visual block just entered", "\tab", @["C-v"], true),
    ("Visual swapping ends that are one", "\tab", @["v", "o"], true),
    ("Visual moved back to the anchor", "\t\tb", @["v", "l", "h"], false),
    ("Visual moved back by lines", "\tab\n\tcd", @["v", "j", "k"], false),
    ("Visual entered after leaving Insert", "\tab", @["i", "Escape", "v"], true),
    ("Visual turned linewise", "\t\tb", @["l", "v", "V"], true),
    (
      "Normal after Visual before the anchor",
      "\t\tb",
      @["l", "v", "h", "Escape"],
      false,
    ),
    ("Normal after yanking that Visual", "\t\tb", @["l", "v", "h", "y"], false),
    ("Visual entered again from there", "\t\tb", @["l", "v", "h", "Escape", "v"], false),
    (
      "Normal after Insert from there",
      "\t\tb",
      @["l", "v", "h", "Escape", "i", "Escape"],
      true,
    ),
  ]:
    test name:
      check pressOn(content, keys).activeWindow.cursorOnTabEnd == onTabEnd

  test "a vertical move aims for the cell the cursor shows on":
    let e = pressOn("\t\tb\nabcdefghijklmnopq", ["l", "v", "h", "Escape", "j"])
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "a Visual repeat counts its cells from the one the cursor shows on":
    # The cursor shows on the first tab's first cell, so the 3 cells of `vlld`
    # take that tab only, as Vim's redo_VIsual.
    let e = pressOn(
      "\t\tb\nabcdefghijklmnopq\n\t\tb",
      ["j", "v", "l", "l", "d", "j", "l", "v", "h", "Escape", "."],
    )
    check e.activeBuffer.getLine(2) == "\tb"

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "entering the window again works the cell out again":
    # Vim's win_enter: after `l v h <Esc>`, `<C-w>w <C-w>w` shows the last cell.
    let e = pressOn("\t\tb", [])
    check e.hsplit().isOk
    e.press("l", "v", "h", "Escape")
    check not e.activeWindow.cursorOnTabEnd

    e.press("C-w", "w", "C-w", "w")

    check e.activeWindow.cursorOnTabEnd

  test "a window switch that stays in the window keeps the cell":
    let e = pressOn("\t\tb", ["l", "v", "h", "Escape", "C-w", "w"])
    check not e.activeWindow.cursorOnTabEnd

  test "resizing the window works the cell out again":
    let e = pressOn("\t\tb", [])
    check e.hsplit().isOk
    e.press("l", "v", "h", "Escape", "C-w", "-")
    check e.activeWindow.cursorOnTabEnd

  test "scrolling the window works the cell out again":
    let e = pressOn("a\nb\nc\nd\n\t\tb", ["4", "j", "l", "v", "h", "Escape", "z", "t"])
    check e.activeWindow.viewport.topLine == 4
    check e.activeWindow.cursorOnTabEnd

  test "a vertical move after entering the window again aims for the earlier cell":
    # Vim's curswant is taken once, after `h`: entering the window keeps it.
    let e = pressOn("\t\tb\nabcdefghijklmnopq", [])
    check e.hsplit().isOk
    e.press("l", "v", "h", "Escape", "C-w", "w", "C-w", "w", "j")
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "a vertical move after an edit from another window aims for the earlier cell":
    # Vim keeps curswant over edits made in other windows.
    let e = pressOn("\t\tb\nabcdefghijklmnopq\nxxx", [])
    check e.hsplit().isOk
    e.press("l", "v", "h", "Escape", "C-w", "w", "G", "d", "d", "C-w", "w", "j")
    check e.activeBuffer.len == 2
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "a window split off aims for the same cell":
    let e = pressOn("\t\tb\nabcdefghijklmnopq", ["l", "v", "h", "Escape"])
    check e.hsplit().isOk
    check e.activeWindow.cursorOnTabEnd
    e.press("j")
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "Ctrl-e pushes the cursor onto the cell it showed on as it began":
    var content = "\t\tb"
    for i in 1 .. 40:
      content.add "\nabcdefghijklmnopq"
    let e = pressOn(content, ["l", "v", "h", "Escape", "C-e"])
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "a window put in Insert without setMode shows on the first cell":
    let e = pressOn("\tab", ["l", "h"])
    e.activeWindow.mode = EditorMode.Insert
    check not e.activeWindow.cursorOnTabEnd

suite "handleKeyCombo - scrolling sideways to the cursor":
  # As Vim 9.2's curs_columns with 'sidescroll' 1: a cursor half the window or
  # more off comes to the middle, on the cell it shows on.
  proc pressOn(content: string, keys: openArray[string]): Editor =
    var config = newEditorConfig()
    config.standard.tabStop = 8
    config.standard.lineWrap = false
    result = newEditor(config)
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 40, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    for key in keys:
      check result.handleKeyCombo(parseKeyCombo(key).get)

  proc middle(e: Editor): int =
    wrapWidthFor(40, viewportOffsetFor(e.activeBuffer, e.state)) div 2

  # The tab (column 56) takes cells 56-63, the last 'y' cell 123.
  let line = "x".repeat(56) & "\t" & "y".repeat(60)

  test "a jump to the line's end centers the cursor":
    let e = pressOn(line, ["$"])
    check e.activeWindow.viewport.leftCell == 123 - e.middle

  test "Normal centers a tab on its last cell":
    let e = pressOn(line, ["$", "5", "7", "|"])
    check e.cursor.column == 56
    check e.activeWindow.viewport.leftCell == 63 - e.middle

  test "Visual before the anchor centers a tab on its first cell":
    let e = pressOn(line, ["$", "v", "5", "7", "|"])
    check e.cursor.column == 56
    check e.activeWindow.viewport.leftCell == 56 - e.middle

suite "handleKeyCombo - which keys a mapping takes, as in Vim":
  proc createEditorForMappings(content: string): Editor =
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

  proc map(e: Editor, mode: EditorMode, lhs, rhs: string, noremap = true) =
    check e.keyBindingRegistry.addRuntimeMapping(mode, lhs, rhs, noremap).len == 0

  test "the keys after a held one that breaks a mapping are mapped again":
    # Vim 9.2 with `nmap ,a …` and `nmap xy …`: `,xy` runs the xy mapping.
    let e = createEditorForMappings("abc\ndef")
    e.map(EditorMode.Normal, "l a", "G")
    e.map(EditorMode.Normal, "x y", "d d")

    e.press("l", "x", "y")

    check e.activeBuffer.len == 1
    check e.activeBuffer.getLine(0) == "def"

  test "a mapping the held keys complete runs when a later key breaks a longer one":
    # Vim 9.2 with `nmap a …` and `nmap ab …`: `ax` runs the a mapping, then x.
    let e = createEditorForMappings("abc\ndef\nghi")
    e.map(EditorMode.Normal, "a", "G")
    e.map(EditorMode.Normal, "a b", "g g")

    e.press("a", "x")

    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(2) == "hi"

  test "the timeout runs the mapping the held keys complete, then the rest":
    let e = createEditorForMappings("abc\ndef\nghi")
    e.map(EditorMode.Normal, "a", "G")
    e.map(EditorMode.Normal, "a b c", "g g")

    e.press("a", "b")
    check e.keyRouter.isHoldingKeys

    check e.handleKeyMappingTimeout()

    check not e.keyRouter.isHoldingKeys
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "an Insert mapping can start on the second of two held keys":
    # Vim 9.2 with `inoremap jk <Esc>`: `ijjk` types one j and leaves Insert.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Insert, "j k", "Esc")

    e.press("i", "j", "j", "k")

    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0) == "jabc"

  test "a register a noremap mapping runs is mapped as when typed":
    # Vim 9.2 with `nmap Z …`, @a = Z and `nnoremap ,q @a`: `,q` runs Z's mapping.
    let e = createEditorForMappings("abc\ndef")
    e.state.pendingInput.macroState.registers['a'] = @["Z"]
    e.map(EditorMode.Normal, "Z", "d d")
    e.map(EditorMode.Normal, "Q", "@ a")

    e.press("Q")

    check e.activeBuffer.len == 1
    check e.activeBuffer.getLine(0) == "def"

  test "a register run after a held key is mapped as when typed":
    # Vim 9.2 with `nmap @x …`, `nmap Z …` and @a = Z: `@a` runs Z's mapping.
    let e = createEditorForMappings("abc\ndef")
    e.state.pendingInput.macroState.registers['a'] = @["Z"]
    e.map(EditorMode.Normal, "@ x", "G")
    e.map(EditorMode.Normal, "Z", "d d")

    e.press("@", "a")

    check e.activeBuffer.len == 1
    check e.activeBuffer.getLine(0) == "def"

  test "the keys after an Enter in a command-line mapping reach Normal mode":
    # Vim 9.2 with `cnoremap ,, call …<CR>x`: the x deletes a character.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Command, "Q", "n o h Enter x")

    e.press(":", "Q")

    check not e.state.hasOverlay
    check e.activeBuffer.getLine(0) == "bc"

  test "a :cmap right-hand side is mapped again, a :cnoremap one is not":
    # Vim 9.2 with `cmap W …`: `cmap Q W` runs W's mapping, `cnoremap Q W` types W.
    let mapped = createEditorForMappings("abc")
    mapped.map(EditorMode.Command, "Q", "W", noremap = false)
    mapped.map(EditorMode.Command, "W", "n o h")
    mapped.press(":", "Q")
    check mapped.state.input.line.text == "noh"

    let typed = createEditorForMappings("abc")
    typed.map(EditorMode.Command, "Q", "W")
    typed.map(EditorMode.Command, "W", "n o h")
    typed.press(":", "Q")
    check typed.state.input.line.text == "W"

  test "a recursive :cmap stops the keys after it":
    # Vim 9.2 with `cmap a bx` and `cmap b a`: `:a` gives E223 and types no x.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Command, "a", "b x", noremap = false)
    e.map(EditorMode.Command, "b", "a", noremap = false)

    e.press(":", "a")

    check "recursive mapping" in e.state.statusMessage
    check e.state.isCommandOverlay
    check e.state.input.line.text == ""
    check e.keyRouter.mapExpandDepth == 0

  test "a command line that fails in a mapping stops the keys after it":
    # Vim 9.2 with `nmap Q :badcmd<CR>x` or `cmap Q badcmd<CR>x`: E492, no x.
    let normal = createEditorForMappings("abc")
    normal.map(EditorMode.Normal, "Q", ": b a d Enter x")
    normal.press("Q")
    check "Not an editor command" in normal.state.statusMessage
    check normal.activeBuffer.getLine(0) == "abc"

    let command = createEditorForMappings("abc")
    command.map(EditorMode.Command, "Q", "b a d Enter x")
    command.press(":", "Q")
    check "Not an editor command" in command.state.statusMessage
    check command.activeBuffer.getLine(0) == "abc"

  test "a command line @: repeats that fails stops the keys after it":
    # Vim 9.2 with `nmap X @:j` after `:badcmd`: E492, no j.
    let e = createEditorForMappings("one\ntwo")
    e.map(EditorMode.Normal, "X", "@ : j")
    e.press(":", "b", "a", "d", "Enter")

    e.press("X")

    check "Not an editor command" in e.state.statusMessage
    check e.cursor.line == 0

  test "the character after f is not mapped":
    # Vim 9.2 with `nnoremap l …`: `fl` finds the l.
    let e = createEditorForMappings("hello")
    e.map(EditorMode.Normal, "l", "d d")

    e.press("f", "l")

    check e.cursor == BufferPosition(line: 0, column: 2)
    check e.activeBuffer.getLine(0) == "hello"

  test "the register after q is not mapped":
    # Vim 9.2 with `nnoremap a …`: `qaxq` records x into a.
    let e = createEditorForMappings("hello")
    e.map(EditorMode.Normal, "a", "j j")

    e.press("q", "a", "x", "q")

    check e.state.pendingInput.macroState.registers.getOrDefault('a') == @["x"]
    check 'j' notin e.state.pendingInput.macroState.registers

  test "the register after @ is not mapped":
    # Vim 9.2 with `nnoremap a …` and @a = x: `@a` deletes a character.
    let e = createEditorForMappings("hello")
    e.state.pendingInput.macroState.registers['a'] = @["x"]
    e.map(EditorMode.Normal, "a", "d d")

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "ello"

  test "a held key that begins a built-in sequence takes the next key at once":
    # Vim 9.2 with `nmap gx …`: `gg` goes to the first line.
    let e = createEditorForMappings("abc\ndef\nghi")
    e.map(EditorMode.Normal, "g x", "d d")

    e.press("G", "g", "g")

    check not e.keyRouter.isHoldingKeys
    check e.cursor.line == 0
    check e.activeBuffer.len == 3

  test "the second key of a built-in sequence is not mapped":
    # Vim 9.2 with `nnoremap _ dd`: `g_` goes to the last non-blank.
    let e = createEditorForMappings("abc  ")
    e.map(EditorMode.Normal, "_", "d d")

    e.press("g", "_")

    check e.cursor == BufferPosition(line: 0, column: 2)
    check e.activeBuffer.getLine(0) == "abc  "

  test "the key after Ctrl-w is not mapped":
    # Vim 9.2 with `nnoremap j dd`: `<C-w>j` goes to the window below.
    let e = createEditorForMappings("abc\ndef")
    e.map(EditorMode.Normal, "j", "d d")
    check e.hsplit().isOk
    e.press("C-w", "k")
    let upper = e.windowManager.activeWindowIndex

    e.press("C-w", "j")

    check e.windowManager.activeWindowIndex != upper
    check e.activeBuffer.len == 2

  test "the character of a text object is not mapped":
    # Vim 9.2 with `nnoremap w b`: `diw` deletes the word.
    let e = createEditorForMappings("abc def")
    e.map(EditorMode.Normal, "w", "b")

    e.press("d", "i", "w")

    check e.activeBuffer.getLine(0) == " def"

  test "the first key of a right-hand side that starts with its left-hand side is not mapped again":
    # Vim 9.2 with `nmap a ab`: `a` appends a b.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Normal, "a", "a b", noremap = false)

    e.press("a")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "abbc"

  test "held keys a mapping starting with its left-hand side holds again go on":
    # Vim 9.2 with `nmap a ab` and `nmap abc G`: `ax` types bx after the a.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Normal, "a", "a b", noremap = false)
    e.map(EditorMode.Normal, "a b c", "G")

    e.press("a", "x")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "abxbc"

  test "held keys that keep breaking the mapping they start again end as recursive":
    # Vim 9.2 with `nmap a Qb`, `nmap Q a` and `nmap abc G`: `ax` gives E223,
    # then x deletes the a.
    let e = createEditorForMappings("abc")
    e.map(EditorMode.Normal, "a", "Q b", noremap = false)
    e.map(EditorMode.Normal, "Q", "a", noremap = false)
    e.map(EditorMode.Normal, "a b c", "G")

    e.press("a", "x")

    check "recursive mapping" in e.state.statusMessage
    check e.activeBuffer.getLine(0) == "bc"
    check e.keyRouter.mapExpandDepth == 0
    check not e.keyRouter.isHoldingKeys

  test "a typed key held with one that fails still runs":
    # Vim 9.2 with `nmap na G`: `njx` gives E35, then j and x run.
    let e = createEditorForMappings("abc\ndef\nghi")
    e.map(EditorMode.Normal, "n a", "G")

    e.press("n", "j", "x")

    check e.cursor.line == 1
    check e.activeBuffer.getLine(1) == "ef"

  test "a typed key held after a mapping that fails still runs":
    # Vim 9.2 with `nmap a n` and `nmap ab G`: `ajx` gives E35, then j and x run.
    let e = createEditorForMappings("abc\ndef\nghi")
    e.map(EditorMode.Normal, "a", "n")
    e.map(EditorMode.Normal, "a b", "G")

    e.press("a", "j", "x")

    check e.cursor.line == 1
    check e.activeBuffer.getLine(1) == "ef"

  test "a leading command mapping that cannot run here lets its key go unmapped":
    # As when it matches at once: a motion cannot run in a viewer.
    let e = createEditorForMappings("")
    e.state.mode = EditorMode.Filer
    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 0, showHidden: false)
    for i in 0 ..< 3:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)
    e.map(EditorMode.Filer, "j", "move-down")
    e.map(EditorMode.Filer, "j k", "window-prev")

    e.press("j", "j")

    check e.activeWindow.modeState.filer.selectedIndex == 1

  proc enterFiler(e: Editor) =
    e.state.mode = EditorMode.Filer
    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 0, showHidden: false)
    for i in 0 ..< 3:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)

  test "the keys of a command mapping that cannot run here go on unmapped":
    # As when held keys are let go, the key after the first can start the
    # mapping again. The first was lost before.
    let e = createEditorForMappings("")
    e.enterFiler()
    e.map(EditorMode.Filer, "j j", "move-down")

    e.press("j", "j")

    check e.activeWindow.modeState.filer.selectedIndex == 1
    check e.keyRouter.isHoldingKeys

    check e.handleKeyMappingTimeout()

    check e.activeWindow.modeState.filer.selectedIndex == 2

  test "the timeout lets the keys of a command mapping that cannot run go":
    let e = createEditorForMappings("")
    e.enterFiler()
    e.map(EditorMode.Filer, "j", "move-down")
    e.map(EditorMode.Filer, "j k", "window-prev")

    e.press("j")
    check e.handleKeyMappingTimeout()

    check not e.keyRouter.isHoldingKeys
    check e.activeWindow.modeState.filer.selectedIndex == 1

  test "the keys of a command mapping that cannot run stay in the recording":
    let e = createEditorForMappings("")
    e.press("q", "a")
    e.enterFiler()
    e.map(EditorMode.Filer, "j j", "move-down")

    e.press("j", "j")
    check e.handleKeyMappingTimeout()

    check e.state.pendingInput.macroState.recording.get.keys == @["j", "j"]

  test "a noremap key after a key a register left held lets it go first":
    # Vim 9.2 with `nmap ja dd`, @q = j and `nnoremap Z @qa`: Z runs j, then a.
    let e = createEditorForMappings("one\ntwo\nthree")
    e.state.pendingInput.macroState.registers['q'] = @["j"]
    e.map(EditorMode.Normal, "j a", "d d")
    e.map(EditorMode.Normal, "Z", "@ q a")

    e.press("Z")

    check not e.keyRouter.isHoldingKeys
    check e.state.mode == EditorMode.Insert
    check e.cursor == BufferPosition(line: 1, column: 1)
    check e.activeBuffer.len == 3

  test "keys the timeout lets go can be held again and wait anew":
    # Vim 9.2 with `nmap jkx G` and `nmap kd dd`: after `jk` the j runs at the
    # timeout, and the k one timeout later.
    let e = createEditorForMappings("one\ntwo\nthree")
    e.map(EditorMode.Normal, "j k x", "G")
    e.map(EditorMode.Normal, "k d", "d d")

    e.press("j", "k")
    check e.handleKeyMappingTimeout()

    check e.cursor.line == 1
    check e.keyRouter.isHoldingKeys
    check e.keyMappingTimeoutMs() > 0

    check e.handleKeyMappingTimeout()

    check e.cursor.line == 0
    check not e.keyRouter.isHoldingKeys
    check e.activeBuffer.len == 3

  test "the keys after an unbound one run at the timeout":
    let e = createEditorForMappings("one\ntwo\nthree")
    e.map(EditorMode.Visual, "Space j x", "g g")

    e.press("v", "Space")
    check e.keyMappingTimeoutMs() == 0
    e.press("j")
    check e.keyMappingTimeoutMs() > 0
    check e.handleKeyMappingTimeout()

    check e.state.mode == EditorMode.Visual
    check e.cursor.line == 1

  test "the U that doubles gU times out":
    let e = createEditorForMappings("one")
    e.map(EditorMode.Normal, "U x", "C-r")

    e.press("U")
    check e.keyMappingTimeoutMs() == 0
    check e.handleKeyMappingTimeout()

    e.press("g", "U", "U")
    check e.keyMappingTimeoutMs() > 0
    check e.handleKeyMappingTimeout()

    check e.activeBuffer.getLine(0) == "ONE"

  test "an unbound key times out to end a waiting operator or Ctrl-o":
    let e = createEditorForMappings("one")
    e.map(EditorMode.Normal, "Q q", "g g")

    e.press("d", "Q")
    check e.keyMappingTimeoutMs() > 0
    check e.handleKeyMappingTimeout()
    check e.state.pendingInput.pendingOperator.isNone

    e.press("i", "C-o", "Q")
    check e.keyMappingTimeoutMs() > 0
    check e.handleKeyMappingTimeout()
    check e.state.mode == EditorMode.Insert

  test "Visual's A over a terminal job times out":
    let e = createEditorForMappings("one")
    e.windowManager.windows[0].modeState = ModeState(
      kind: mskTerminal,
      terminal: TerminalState(inTerminalNormal: true, exitCode: none(int)),
    )
    e.map(EditorMode.Visual, "A x", "g g")

    e.press("v", "A")
    check e.keyMappingTimeoutMs() > 0
    check e.handleKeyMappingTimeout()

    check e.state.mode == EditorMode.Terminal

suite "handleKeyCombo - temporary messages, as at Vim's hit-enter prompt":
  proc createEditorWithMessages(content: string): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.showMessages(@["message"])

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "Enter, Space and Ctrl-J only dismiss them":
    for key in ["Enter", "Space", "C-j"]:
      let e = createEditorWithMessages("abc\ndef")

      e.press(key)

      check e.state.ui.tempMessages.len == 0
      check e.cursor == BufferPosition(line: 0, column: 0)

  test "q only dismisses them":
    # Vim 9.2: `:echo "a\nb"<CR>qa` types into Insert mode, not recording.
    let e = createEditorWithMessages("abc")

    e.press("q", "a")

    check e.state.ui.tempMessages.len == 0
    check e.state.mode == EditorMode.Insert
    check not e.state.pendingInput.macroState.isRecording

  test "Esc only dismisses them at the more-prompt":
    # Vim 9.2: Esc ends a listing at -- More --, but at the hit-enter prompt
    # it is put back and leaves Insert mode after `i<C-o>:echo "a\nb"<CR>`.
    let more = createEditorWithMessages("abc")
    more.screenSize.height = 5
    more.state.ui.clearTempMessages()
    more.press("i")
    more.showMessages(@["1", "2", "3", "4", "5"])

    more.press("Esc")

    check more.state.ui.tempMessages.len == 0
    check more.state.mode == EditorMode.Insert

    let hitEnter = createEditorWithMessages("abc")
    hitEnter.state.ui.clearTempMessages()
    hitEnter.press("i")
    hitEnter.showMessages(@["message"])

    hitEnter.press("Esc")

    check hitEnter.state.ui.tempMessages.len == 0
    check hitEnter.state.mode == EditorMode.Normal

  test "Ctrl-C only dismisses them":
    let e = createEditorWithMessages("abc")
    check e.handleInterrupt()

    check e.state.ui.tempMessages.len == 0
    check e.state.statusMessage == ""

  test "another key dismisses them and runs":
    let e = createEditorWithMessages("abc\ndef")

    e.press("j")

    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "a key that only dismisses them is left out of the recording":
    # Vim 9.2: `qa:echo "a\nb"<CR><CR>q` records the command and its Enter
    # only, as the prompt reads with the recording off. A key it puts back is
    # recorded once it runs.
    let e = createEditorWithMessages("abc")
    e.state.ui.clearTempMessages()
    e.press("q", "a")
    e.showMessages(@["message"])
    e.press("Enter")
    e.showMessages(@["message"])
    e.press("x", "q")

    check e.state.pendingInput.macroState.registers['a'] == @["x"]
    check e.activeBuffer.getLine(0) == "bc"

  test "`:` goes on to run as any other key":
    # Vim 9.2: `i<C-o>:echo "a\nb"<CR>:x` types `:x`.
    let e = createEditorWithMessages("")
    e.press(":")
    check e.state.isCommandOverlay

    let i = createEditorWithMessages("")
    i.state.ui.clearTempMessages()
    i.press("i")
    i.showMessages(@["message"])
    i.press(":")

    check i.state.ui.tempMessages.len == 0
    check i.state.mode == EditorMode.Insert
    check not i.state.isCommandOverlay
    check i.activeBuffer.getLine(0) == ":"

  test "messages taller than the screen scroll on the more-prompt keys":
    # 18 rows for the messages on a 20-row screen.
    let e = createEditorWithMessages("abc\ndef")
    e.screenSize.height = 20
    e.showMessages(toSeq(1 .. 30).mapIt($it))

    e.press("j", "j")
    check e.state.ui.tempMessagesTop == 2
    e.press("k")
    check e.state.ui.tempMessagesTop == 1
    e.press("G")
    check e.state.ui.tempMessagesTop == 12
    e.press("j", "Down", "f")
    check e.state.ui.tempMessagesTop == 12
    # d and u go half the screen, as Vim's.
    e.press("u")
    check e.state.ui.tempMessagesTop == 2
    e.press("b")
    check e.state.ui.tempMessagesTop == 0
    e.press("d")
    check e.state.ui.tempMessagesTop == 10
    e.press("g")
    check e.state.ui.tempMessagesTop == 0

    check e.state.ui.tempMessages.len == 30
    check e.cursor == BufferPosition(line: 0, column: 0)

    e.press(":")
    check e.state.ui.tempMessages.len == 0
    check e.state.isCommandOverlay

  test "the more-prompt ignores keys other than its own":
    # Vim 9.2: `x` at -- More -- leaves the listing up and the buffer alone.
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 5
    e.showMessages(@["1", "2", "3", "4", "5"])

    e.press("x", "i", "Tab")

    check e.state.ui.tempMessages.len == 5
    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0) == "abc"
    # Vim 9.2 lists the keys it takes, until one scrolls.
    check e.state.ui.tempMessagePrompt == MorePromptKeys
    e.press("j")
    check e.state.ui.tempMessagePrompt == "-- More --"

    e.press("G", "x")

    check e.state.ui.tempMessages.len == 0
    check e.activeBuffer.getLine(0) == "bc"

  test "the more-prompt scrolls on Enter, Space, Backspace and Ctrl keys":
    # :h more-prompt: <CR> and <NL> go a line down, <Space> and CTRL-F a
    # screen, <BS> a line back and CTRL-B a screen back.
    let e = createEditorWithMessages("abc\ndef")
    e.screenSize.height = 20
    e.showMessages(toSeq(1 .. 60).mapIt($it))

    e.press("Enter", "C-j", "C-m")
    check e.state.ui.tempMessagesTop == 3
    e.press("Backspace", "C-h", "k")
    check e.state.ui.tempMessagesTop == 0
    e.press("Space")
    check e.state.ui.tempMessagesTop == 18
    e.press("C-f")
    check e.state.ui.tempMessagesTop == 36
    e.press("C-b")
    check e.state.ui.tempMessagesTop == 18
    check e.state.ui.tempMessages.len == 60

    # At their end the hit-enter prompt is up, which Enter ends.
    e.press("Space", "Space")
    check e.state.ui.tempMessagesTop == 42
    e.press("Enter")
    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "a mapping's Enter waits behind the more-prompt it does not scroll":
    let e = createEditorWithMessages("abc\ndef\nghi")
    e.state.ui.clearTempMessages()
    e.press("G", "g", "g")
    e.screenSize.height = 4
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", ": j u m p Enter Enter", true
    ).len == 0

    e.press("Q")
    check e.state.ui.tempMessagesTop == 0
    check e.showsMorePrompt

    e.press("q")
    check e.state.ui.tempMessages.len == 0
    check e.cursor.line == 1

  test "once scrolled to their end, Backspace runs":
    # Vim's hit-enter prompt scrolls back on b, k, u, g, <Up> and <PageUp>
    # only.
    let e = createEditorWithMessages("abc")
    e.activeWindow.cursor = BufferPosition(line: 0, column: 2)
    e.screenSize.height = 5
    e.showMessages(@["1", "2", "3", "4", "5"])

    e.press("G", "Backspace")

    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 0, column: 1)

  test "the keys that scroll back are ignored when at most a line scrolled":
    # Vim 9.2: `:echo "a\nb"` stays up on them. On 8 rows, 8 lines scrolled
    # to their end ignore k, 9 scroll back.
    for key in ["k", "u", "b", "g", "Up", "PageUp"]:
      let fits = createEditorWithMessages("abc\ndef")
      fits.activeWindow.cursor = BufferPosition(line: 1, column: 0)
      fits.press(key)
      check fits.state.ui.tempMessages == @["message"]
      check fits.cursor == BufferPosition(line: 1, column: 0)

      let e = createEditorWithMessages("abc")
      e.screenSize.height = 5
      e.showMessages(@["1", "2", "3", "4"])
      e.press("G", key)
      check e.state.ui.tempMessages.len == 4
      check e.state.ui.tempMessagesTop == 1

      e.showMessages(@["1", "2", "3", "4", "5"])
      e.press("G", key)
      check e.state.ui.tempMessagesTop < 2
      check e.showsMorePrompt

  test "a screen with no row for them brings up no more-prompt":
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 2
    e.showMessages(@["1", "2", "3"])
    e.press("k")
    check not e.showsMorePrompt
    e.press("Enter")
    check e.state.ui.tempMessages.len == 0

  test "the keys that scroll down are ignored when they fill the screen":
    # Vim 9.2 on 8 rows: 7 lines over the prompt ignore j, 6 let it run.
    for key in ["j", "d", "f", "Down", "PageDown"]:
      let e = createEditorWithMessages("abc\ndef")
      e.screenSize.height = 5
      e.showMessages(@["1", "2", "3"])
      e.press(key)
      check e.state.ui.tempMessages.len == 3
      check e.cursor == BufferPosition(line: 0, column: 0)

    let e = createEditorWithMessages("abc\ndef")
    e.screenSize.height = 5
    e.showMessages(@["1", "2"])
    e.press("j")
    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "Shift-Space answers both prompts as Space":
    # Vim 9.2, sent as CSI 32;2u.
    let shiftSpace = KeyCombo(isSpecial: false, char: " ", modifiers: {kmShift})
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 5
    e.showMessages(toSeq(1 .. 6).mapIt($it))

    check e.handleKeyCombo(shiftSpace)
    check e.state.ui.tempMessagesTop == 3
    check e.handleKeyCombo(shiftSpace)
    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "Enter and Backspace answer the prompts with Shift or Ctrl too":
    # Vim 9.2, sent as CSI 13;2u and the like. Alt-Enter and Shift-Esc only
    # list the more-prompt's keys.
    template special(key, mods: untyped): KeyCombo =
      KeyCombo(isSpecial: true, special: key, modifiers: mods)

    for (enter, backspace) in [
      (special(skEnter, {kmShift}), special(skBackspace, {kmShift})),
      (special(skEnter, {kmCtrl}), special(skBackspace, {kmCtrl})),
      (special(skEnter, {kmShift, kmCtrl}), special(skBackspace, {kmShift, kmCtrl})),
    ]:
      let e = createEditorWithMessages("abc\ndef")
      e.screenSize.height = 5
      e.showMessages(toSeq(1 .. 6).mapIt($it))

      check e.handleKeyCombo(enter)
      check e.state.ui.tempMessagesTop == 1
      check e.handleKeyCombo(backspace)
      check e.state.ui.tempMessagesTop == 0
      check e.state.ui.tempMessagePrompt == "-- More --"

      e.press("G")
      check e.handleKeyCombo(enter)
      check e.state.ui.tempMessages.len == 0
      check e.cursor == BufferPosition(line: 0, column: 0)

    for key in [special(skEnter, {kmAlt}), special(skEscape, {kmShift})]:
      let e = createEditorWithMessages("abc")
      e.screenSize.height = 5
      e.showMessages(toSeq(1 .. 6).mapIt($it))
      check e.handleKeyCombo(key)
      check e.state.ui.tempMessagesTop == 0
      check e.state.ui.tempMessagePrompt == MorePromptKeys

  test "on a screen grown to fit them, the more-prompt ends going down only":
    # Vim 9.2 on 8 rows grown to 40: k and b leave -- More --, G and Space go
    # to the hit-enter prompt.
    for key in ["k", "b", "g", "Backspace"]:
      let e = createEditorWithMessages("abc")
      e.screenSize.height = 5
      e.showMessages(@["1", "2", "3", "4", "5"])
      e.screenSize.height = 24
      e.press(key)
      check e.showsMorePrompt

    for key in ["G", "Space"]:
      let e = createEditorWithMessages("abc")
      e.screenSize.height = 5
      e.showMessages(@["1", "2", "3", "4", "5"])
      e.screenSize.height = 24
      e.press(key)
      check e.state.ui.tempMessages.len == 5
      check not e.showsMorePrompt

  test "G runs once they are scrolled to their end":
    # Vim 9.2: a second G at "Press ENTER" ends the listing and goes to the
    # buffer's last line.
    let e = createEditorWithMessages("abc\ndef")
    e.screenSize.height = 5
    e.showMessages(@["1", "2", "3", "4", "5"])

    e.press("G")
    check e.state.ui.tempMessages.len == 5
    check e.cursor == BufferPosition(line: 0, column: 0)

    e.press("G")
    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "Home and End do not scroll them":
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 5
    e.showMessages(@["1", "2", "3", "4", "5"])

    e.press("End")

    check e.state.ui.tempMessagesTop == 0
    check e.state.ui.tempMessages.len == 5

  test "a fresh listing shows from its top":
    # Jumps from four lines: one per line is kept, as Vim's :jumps lists.
    let e = createEditorWithMessages("a\nb\nc\nd\ne")
    e.screenSize.height = 5
    e.state.ui.clearTempMessages()
    e.press("2", "G", "3", "G", "4", "G", "5", "G")
    e.press(":", "j", "u", "m", "p", "Enter")
    check e.state.ui.tempMessages.len > 3
    e.press("j")
    check e.state.ui.tempMessagesTop == 1
    e.press("q")
    e.press(":", "j", "u", "m", "p", "Enter")
    check e.state.ui.tempMessagesTop == 0

  test ":registers taller than the screen scrolls from its top":
    let e = createEditorWithMessages("abc\ndef")
    e.state.config.clipboard.enable = false
    e.screenSize.height = 5
    e.state.ui.clearTempMessages()
    e.press("\"", "a", "y", "y", "\"", "b", "y", "y", "\"", "c", "y", "y")
    e.press(":", "r", "e", "g", "i", "s", "t", "e", "r", "s", "Enter")
    check e.state.ui.tempMessages.len > 3
    e.press("j")
    check e.state.ui.tempMessagesTop == 1
    e.press("q")
    e.press(":", "r", "e", "g", "i", "s", "t", "e", "r", "s", "Enter")
    check e.state.ui.tempMessagesTop == 0

  test "dismissing them forgets where they were scrolled to":
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 5
    e.showMessages(@["1", "2", "3", "4", "5"])

    e.press("G", "Enter")

    check e.state.ui.tempMessages.len == 0
    check e.state.ui.tempMessagesTop == 0

  test "on a screen grown since they scrolled, k scrolls from what it shows":
    # 30 lines from 12 on a 20-row screen, then 24 rows show them from 6.
    let e = createEditorWithMessages("abc")
    e.screenSize.height = 20
    e.showMessages(toSeq(1 .. 30).mapIt($it))
    e.press("G")
    e.screenSize.height = 26

    e.press("k")

    check e.state.ui.tempMessagesTop == 5

  test "the keys after a mapping's command that shows them run when they fit":
    # Vim 9.2 with `nnoremap Q :echo "a\nb"<CR>j`: the j runs after hit-enter.
    let e = createEditorWithMessages("abc\ndef\nghi")
    e.state.ui.clearTempMessages()
    e.press("G", "g", "g")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", ": j u m p Enter j", true
    ).len == 0

    e.press("Q")

    check e.state.ui.tempMessages.len == 0
    check e.cursor == BufferPosition(line: 1, column: 0)

  proc heldInputs(e: Editor): int =
    ## The inputs waiting in the typeahead, each repeat of `@:` one.
    for queued in e.keyRouter.typeahead:
      result += (if queued.kind == qkExecLine: queued.lineTimes else: 1)

  proc createEditorWithMapping(rhs: string, height = 24): Editor =
    result = createEditorWithMessages("abc\ndef\nghi")
    result.state.ui.clearTempMessages()
    result.press("G", "g", "g")
    result.screenSize.height = height
    check result.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", rhs, true).len ==
      0

  test "a mapping's Enter, q and k run at the hit-enter prompt":
    # Vim 9.2 with `nnoremap Q :echo "a\nb"<CR>` and then <CR>, q or k: the
    # key runs as a command, the listing gone.
    let enter = createEditorWithMapping(": j u m p Enter Enter")
    enter.press("Q")
    check enter.state.ui.tempMessages.len == 0
    check enter.cursor.line == 1

    let q = createEditorWithMapping(": j u m p Enter q")
    q.press("Q", "a")
    check q.state.ui.tempMessages.len == 0
    check q.state.pendingInput.macroState.isRecording

    let k = createEditorWithMapping(": j u m p Enter k")
    k.state.cursor = BufferPosition(line: 2, column: 0)
    k.press("Q")
    check k.state.ui.tempMessages.len == 0
    check k.cursor.line == 1

  test "the more-prompt holds a mapping's rest until a typed key ends it":
    # Vim 9.2 with `nnoremap Q :for ... echo i ... endfor<CR>jjx` on 8 rows:
    # -- More -- stays up over the jj, and a typed q runs them after.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)

    e.press("Q")

    check e.state.ui.tempMessages.len > 0
    check e.cursor == BufferPosition(line: 0, column: 0)
    check e.heldInputs == 2

    e.press("q")

    check e.state.ui.tempMessages.len == 0
    check e.heldInputs == 0
    check e.cursor.line == 1
    check e.activeBuffer.getLine(1) == "ef"

  test "the more-prompt's held keys run on whatever typed key ends it":
    # Vim 9.2: Esc, Ctrl-C and G scrolling to the end all run the rest, and
    # the hit-enter prompt G leaves takes none of it.
    for key in ["Escape", "C-c", "G"]:
      let e = createEditorWithMapping(": j u m p Enter j x", height = 4)

      e.press("Q", key)

      check e.state.ui.tempMessages.len == 0
      check e.cursor.line == 1
      check e.activeBuffer.getLine(1) == "ef"

  test "a typed Ctrl-C ends the more-prompt with no interrupt":
    # Vim 9.2 with `nnoremap Q :for ... endfor<CR>3ifoo<Esc>` on 8 rows: Ctrl-C
    # at -- More -- ends it as q does, and the count types foo again.
    let e = createEditorWithMapping(": j u m p Enter 3 i f o o Esc", height = 4)

    e.press("Q", "C-c")

    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0) == "foofoofooabc"

  test "a Ctrl-C typed at the more-prompt is not recorded":
    # Vim 9.2: qa:for ... endfor<CR>, then Ctrl-C at -- More --, x and q leave
    # @a as ":for ... endfor\rx".
    let e = createEditorWithMapping("x", height = 4)

    e.press("q", "a", ":", "j", "u", "m", "p", "Enter")
    check e.state.ui.tempMessages.len > 0
    e.press("C-c", "x", "q")

    check e.state.pendingInput.macroState.registers['a'] ==
      @[":", "j", "u", "m", "p", "<Enter>", "x"]
    check e.activeBuffer.getLine(0) == "bc"

  test "a typed : at the more-prompt takes the held keys on its command line":
    # Vim 9.2: `:` at -- More -- opens a command line the jjx are typed into.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)

    e.press("Q", ":")

    check e.state.isCommandOverlay
    check e.state.input.line.text == "jx"
    check e.activeBuffer.getLine(1) == "def"

  test "no mapping takes the : the more-prompt puts back, as in Vim":
    # Vim 9.2 with `nnoremap Q :for ... endfor<CR>j` and `nnoremap : x`: `:`
    # at -- More -- opens a command line the j is typed into.
    let e = createEditorWithMapping(": j u m p Enter j", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, ":", "x", asKeys = true
    ).len == 0

    e.press("Q", ":")

    check e.state.isCommandOverlay
    check e.state.input.line.text == "j"
    check e.activeBuffer.getLine(0) == "abc"

  test "the more-prompt keeps the held keys while it scrolls":
    let e = createEditorWithMapping(": j u m p Enter j x", height = 3)

    e.press("Q")
    let held = e.heldInputs
    e.press("j")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == held
    check e.activeBuffer.getLine(1) == "def"

  test "the more-prompt holds a register's rest until a typed key ends it":
    # Vim 9.2 with `:let @a = ":for ... endfor\rjjx"`: as for a mapping.
    let e = createEditorWithMapping("x", height = 4)
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "j", "u", "m", "p", "<Enter>", "j", "x"]

    e.press("@", "a")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 2
    check e.activeBuffer.getLine(1) == "def"

    e.press("q")

    check e.heldInputs == 0
    check e.cursor.line == 1
    check e.activeBuffer.getLine(1) == "ef"

  test "the more-prompt stays up over held keys as the screen grows":
    # Vim 9.2 on 8 rows grown to 40: -- More -- stays and the jjx wait for a
    # typed key it ends on.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)

    e.press("Q")
    e.screenSize.height = 24
    e.press("x")

    check e.state.ui.tempMessages.len > 0
    check e.activeBuffer.getLine(0) == "abc"

    e.press("q")

    check e.activeBuffer.getLine(0) == "abc"
    check e.activeBuffer.getLine(1) == "ef"

  test "a paste at the more-prompt is gone, the held keys run after it":
    # Vim 9.2 on 8 rows: a bracketed paste at -- More -- only shows its help,
    # and the keys held behind it run after a typed q, with no paste.
    let e = createEditorWithMapping("x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Insert, "Q", "C-o : j u m p Enter y z", true
    ).len == 0

    e.press("i", "Q")
    discard e.handlePaste("foo")

    check e.activeBuffer.getLine(0) == "abc"
    check e.heldInputs == 2

    e.press("q")

    check e.activeBuffer.getLine(0) == "yzabc"

  proc showMorePrompt(e: Editor) =
    e.screenSize.height = 5
    e.showMessages(toSeq(1 .. 30).mapIt($it))

  test "the more-prompt drops a paste with nothing held behind it":
    # Vim 9.2 on 8 rows: a bracketed paste at the -- More -- of a typed
    # :for ... endfor pastes nothing and leaves the prompt up.
    let e = createEditorWithMessages("abc")
    e.state.ui.clearTempMessages()
    e.press("i")
    e.showMorePrompt()

    check e.handlePaste("foo")

    check e.state.ui.tempMessages.len == 30
    check e.state.ui.tempMessagePrompt == MorePromptKeys
    check e.activeBuffer.getLine(0) == "abc"

    e.press("q")
    check e.handlePaste("foo")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "fooabc"

  test "the more-prompt drops a wheel with nothing held behind it":
    # Vim 9.2: the wheel at -- More -- does nothing.
    var lines: seq[string]
    for i in 1 .. 60:
      lines.add $i
    let e = createEditorWithMessages(lines.join("\n"))
    e.config.standard.mouse = true
    e.showMorePrompt()

    discard e.handleScrollInput(initScrollInput(2, 2, 3))

    check e.state.ui.tempMessagesTop == 0
    check e.state.ui.tempMessagePrompt == "-- More --"
    check e.activeWindow.viewport.topLine == 0

    e.press("q")
    discard e.handleScrollInput(initScrollInput(2, 2, 3))

    check e.activeWindow.viewport.topLine == 3

  test "the more-prompt drops a middle click with nothing held behind it":
    # Vim 9.2: a middle click at -- More -- pastes nothing.
    withFakePrimary("PP"):
      let e = createTestEditorForMiddleClick("abc")
      e.state.ui.clearTempMessages()
      e.press("i")
      e.showMorePrompt()

      e.middleClickInWindow(0, 1)

      check e.state.ui.tempMessages.len == 30
      check e.activeBuffer.getLine(0) == "abc"

  test "a left click pages the more-prompt on as f does":
    # Vim 9.2: a left click at -- More -- goes a page on and does not reach
    # the window under it.
    let e = createEditorWithMessages("abc\ndef")
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.showMorePrompt()

    check e.handlePointerInput(initPointerInput(1, 2))

    check e.state.ui.tempMessagesTop == 3
    check e.cursor == BufferPosition(line: 0, column: 0)

    for button in [pbMiddle, pbSecondary]:
      check not e.handlePointerInput(initPointerInput(1, 2, button = button))
    check e.state.ui.tempMessagesTop == 3

  test "a left click that pages past the more-prompt runs the held keys":
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)
    e.config.standard.mouse = true
    e.state.showTabLine = false

    e.press("Q")
    for _ in 1 .. 10:
      if not e.showsMorePrompt:
        break
      check e.heldInputs == 2
      discard e.handlePointerInput(initPointerInput(1, 2))

    check e.heldInputs == 0
    check e.state.ui.tempMessages.len == 0
    check e.cursor.line == 1
    check e.activeBuffer.getLine(1) == "ef"

  test "Ctrl-o's register resumes Insert after the keys the more-prompt held":
    # Vim puts the Insert back after the register's keys
    # (put_reedit_in_typebuf), so they run as Normal commands.
    let e = createEditorWithMapping("x", height = 4)
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "j", "u", "m", "p", "<Enter>", "j", "x"]

    e.press("i", "C-o", "@", "a")

    check e.heldInputs > 0

    e.press("q")

    check e.heldInputs == 0
    check e.activeBuffer.getLine(1) == "ef"
    check e.state.mode == EditorMode.Insert

  test "the more-prompt holds the typed keys a mapping it broke lets go":
    # Vim's prompt reads the terminal, so the typed x left in its typeahead
    # runs after the mapping's jx.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0

    e.press("Q", "x")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 3

    e.press("q")

    check e.activeBuffer.getLine(1) == "f"

  test "a paste that lets keys go waits behind the more-prompt they bring up":
    # Vim had the paste in its typeahead after the mapping's keys.
    let e = createEditorWithMapping(": j u m p Enter j i", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0

    e.press("Q")
    discard e.handlePaste("foo")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 3
    check e.activeBuffer.getLine(1) == "def"

    e.press("q")

    check e.heldInputs == 0
    check e.activeBuffer.getLine(1) == "foodef"

  test "a click that lets keys go is gone behind the more-prompt they bring up":
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0
    e.config.standard.mouse = true
    e.state.showTabLine = false

    e.press("Q")
    discard e.handlePointerInput(initPointerInput(2, 8))

    check e.heldInputs == 2

    e.press("q")

    check e.heldInputs == 0
    check e.activeBuffer.getLine(1) == "ef"
    check e.activeBuffer.getLine(2) == "ghi"

  test "the typed keys held behind the more-prompt run after an error":
    # The mapping's j beeps on the last line, which drops its x but not the
    # typed x, as Vim keeps typed keys when it flushes its typeahead.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0
    e.state.cursor = BufferPosition(line: 2, column: 0)

    e.press("Q", "x", "q")

    check e.heldInputs == 0
    check e.activeBuffer.getLine(2) == "hi"

  test "a typed key's mapping runs after the error of keys let go before it":
    # Q's j beeps on the last line and drops its x, but not the typed Y, whose
    # dd then runs, as Vim reads it after flushing its typeahead.
    let e = createEditorWithMapping("j x")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "y", true, asKeys = true
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Y", "d d", true, asKeys = true
    ).len == 0
    e.state.cursor = BufferPosition(line: 2, column: 0)

    e.press("Q", "Y")

    check e.heldInputs == 0
    check e.activeBuffer.len == 2
    check e.activeBuffer.getLine(1) == "def"

  test "a key that ends the more-prompt and errs drops the keys it held":
    # The typed : ends the prompt and runs, mapped to an h that beeps at the
    # start of the line, which flushes the mapping's j x as Vim's
    # flush_buffers does.
    let e = createEditorWithMapping(": j u m p Enter j x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, ":", "h", true, asKeys = true
    ).len == 0

    e.press("Q")

    check e.heldInputs == 2

    e.press(":")

    check e.heldInputs == 0
    check e.cursor.line == 0
    check e.activeBuffer.getLine(1) == "def"

  test "the keys after an error that runs before the more-prompt still run":
    # The typed Y runs after Q's j beeps on the last line, and its keys bring
    # up the prompt; the x behind it is not dropped for that error.
    let e = createEditorWithMapping("j x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "y", true, asKeys = true
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Y", ": j u m p Enter x", true, asKeys = true
    ).len == 0
    e.state.cursor = BufferPosition(line: 2, column: 0)

    e.press("Q", "Y")

    check e.heldInputs == 1

    e.press("q")

    check e.heldInputs == 0
    check e.activeBuffer.getLine(2) == "hi"

  test "a paste waits behind the more-prompt keys let go bring up with none left":
    let e = createEditorWithMapping(": j u m p Enter", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0

    e.press("Q")
    discard e.handlePaste("foo")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 1
    check e.activeBuffer.getLine(0) == "abc"

  test "a click is gone behind the more-prompt keys let go bring up with none left":
    let e = createEditorWithMapping(": j u m p Enter", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0
    e.config.standard.mouse = true
    e.state.showTabLine = false

    e.press("Q")
    discard e.handlePointerInput(initPointerInput(2, 8))

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 0
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "Ctrl-o's register resumes Insert behind the more-prompt it brings up":
    # Vim queues the Insert after the register's keys, so the prompt is up
    # over Normal, and a typed : there opens a command line.
    let e = createEditorWithMapping("x", height = 4)
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "j", "u", "m", "p", "<Enter>"]

    e.press("i", "C-o", "@", "a")

    check e.state.ui.tempMessages.len > 0
    check e.state.mode != EditorMode.Insert

    e.press(":")

    check e.state.isCommandOverlay
    check e.activeBuffer.getLine(0) == "abc"

  test "the more-prompt holds the command lines @: repeats after it":
    # Vim stuffs the line count times, the rest behind the first's prompt.
    let e = createEditorWithMapping("x", height = 4)
    e.press(":", "j", "u", "m", "p", "Enter", "q")

    e.press("3", "@", ":")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 2

    e.press("q")

    check e.state.ui.tempMessages.len > 0
    check e.heldInputs == 1

  test "a mapping's keys held from a register run in the register":
    # The held q is ignored as in a running register (Vim's reg_executing),
    # so the a after it appends.
    let e = createEditorWithMapping(": j u m p Enter q", height = 4)
    e.state.pendingInput.macroState.registers['a'] = @["Q"]

    e.press("@", "a", "q")

    check e.heldInputs == 0
    check not e.state.pendingInput.macroState.isRecording

    e.press("a")

    check e.state.mode == EditorMode.Insert

  test "a Visual mapping's keys behind the more-prompt run before Insert resumes":
    # Vim keeps restart_edit until a mapping begun in Visual mode is read
    # (old_mapped_len), so the jx run as Normal commands after q.
    let e = createEditorWithMapping("x", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Visual, "Q", "Escape : j u m p Enter j x", true
    ).len == 0

    e.press("i", "C-o", "v", "Q")

    check e.state.ui.tempMessages.len > 0
    check e.state.mode != EditorMode.Insert

    e.press("q")

    check e.activeBuffer.getLine(1) == "ef"
    check e.state.mode == EditorMode.Insert

  test "Ctrl-o's @: resumes Insert after the lines the more-prompt held":
    # Vim stuffs the lines before the Insert it puts back
    # (put_reedit_in_typebuf), so each runs from Normal mode.
    let e = createEditorWithMapping("x", height = 4)
    e.press(":", "j", "u", "m", "p", "Enter", "q")

    e.press("i", "C-o", "3", "@", ":")

    check e.state.ui.tempMessages.len > 0
    check e.state.mode != EditorMode.Insert

    e.press("q")
    e.press("q")

    check e.state.ui.tempMessages.len > 0
    check e.state.mode != EditorMode.Insert

    e.press("q")

    check e.state.ui.tempMessages.len == 0
    check e.state.mode == EditorMode.Insert

  test "a q that stops the recording behind the more-prompt is not recorded":
    let e = createEditorWithMapping(": j u m p Enter", height = 4)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q z", "x", true, asKeys = true
    ).len == 0

    e.press("q", "a", "Q", "q")

    check e.state.pendingInput.macroState.isRecording
    check e.heldInputs == 1

    e.press("q")

    check not e.state.pendingInput.macroState.isRecording
    check e.state.pendingInput.macroState.registers['a'] == @["Q"]

  test "a count's repeats leave the replay depths as they found them":
    let e = createEditorWithMessages("")
    e.state.ui.clearTempMessages()

    e.press("3", "i", "x", "y", "Escape")

    check e.activeBuffer.getLine(0) == "xyxyxy"
    check e.state.mode == EditorMode.Normal
    check e.state.pendingInput.macroState.playbackDepth == 0
    check not e.state.editState.typing.repeating
    check e.heldInputs == 0

suite "handleKeyCombo - the mappings come before the layers that run a key":
  proc createEditorForLayers(content: string): Editor =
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

  proc map(e: Editor, mode: EditorMode, lhs, rhs: string) =
    check e.keyBindingRegistry.addRuntimeMapping(mode, lhs, rhs, true).len == 0

  test "a command-line mapping applies on the search line":
    # Vim 9.2 maps `/` with cmap as it maps `:`.
    let e = createEditorForLayers("abc foo")
    e.map(EditorMode.Command, ",", "f o o")

    e.press("/", ",")

    check e.state.isSearchOverlay
    check e.state.input.line.text == "foo"

  test "the timeout on the search line runs the command-line mapping":
    let e = createEditorForLayers("abc")
    e.map(EditorMode.Command, "j", "a b")
    e.map(EditorMode.Command, "j k", "y z")

    e.press("/", "j")
    check e.keyRouter.isHoldingKeys
    check e.handleKeyMappingTimeout()

    check e.state.input.line.text == "ab"

  test "a command-line mapping applies on the rename line":
    # As Vim maps input() with cmap.
    let e = createEditorForLayers("abc")
    e.state.enterRenameOverlay("abc", 0, 0)
    e.map(EditorMode.Command, ",", "x y")

    e.press(",")

    check e.state.isRenameOverlay
    check e.state.input.line.text == "abcxy"

  test "the Recent File mode's mappings apply":
    let e = createEditorForLayers("")
    e.enterRecentFileWith(@["/a", "/b", "/c"])
    e.map(EditorMode.RecentFile, "x", "j")

    e.press("x")

    check e.activeWindow.modeState.recentFile.selectedIndex == 1

  test "a viewer's mapping can start with Ctrl-W":
    let e = createEditorForLayers("")
    e.state.mode = EditorMode.Filer
    var filerState =
      FilerState(currentPath: "/tmp", entries: @[], selectedIndex: 0, showHidden: false)
    for i in 0 ..< 3:
      filerState.entries.add(FileEntry(name: "file" & $i, kind: fekFile))
    e.windowManager.windows[0].modeState = ModeState(kind: mskFiler, filer: filerState)
    e.map(EditorMode.Filer, "C-w x", "j")

    e.press("C-w", "x")

    check e.state.pendingInput.pendingCommand == PendingNone
    check e.activeWindow.modeState.filer.selectedIndex == 1

  test "a key held for a mapping is let go before a prompt reads the next":
    # The held key meets the temporary messages first, as Vim's hit-enter
    # prompt reads the typeahead in order, and the Enter then runs.
    let e = createEditorForLayers("abc\ndef")
    e.map(EditorMode.Normal, ", x", "d d")

    e.press(",")
    check e.keyRouter.isHoldingKeys
    e.showMessages(@["message"])

    e.press("Enter")

    check not e.keyRouter.isHoldingKeys
    check e.state.ui.tempMessages.len == 0
    check e.cursor.line == 1

  test "Ctrl-C drops the keys held for a mapping":
    # Vim flushes the typeahead on an interrupt, so a key held on the search
    # line does not run later in Normal mode.
    let e = createEditorForLayers("abc\ndef")
    e.map(EditorMode.Command, "j k", "Escape")

    e.press("/", "j")
    check e.keyRouter.isHoldingKeys

    check e.handleInterrupt()
    check not e.keyRouter.isHoldingKeys
    check not e.state.isSearchOverlay

    check e.handleKeyMappingTimeout()
    check e.cursor.line == 0

  test "a paste goes after the keys held for a mapping":
    # Vim 9.2 with `inoremap jk <Esc>`: j then a paste of foo types jfoo.
    let e = createEditorForLayers("")
    e.map(EditorMode.Insert, "j k", "Escape")

    e.press("i", "j")
    check e.keyRouter.isHoldingKeys
    check e.handlePaste("foo")

    check not e.keyRouter.isHoldingKeys
    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "jfoo"

  test "a paste on the search line goes after the keys held for a mapping":
    let e = createEditorForLayers("abc")
    e.map(EditorMode.Command, "j k", "Escape")

    e.press("/", "j")
    check e.handlePaste("foo")

    check e.state.input.line.text == "jfoo"

  test "a paste lets go of every key held for a mapping first":
    # A key let go can be held again as the start of another mapping. Vim
    # with `inoremap abc Z` and `inoremap bd W`: a, b, then a paste of foo
    # types abfoo.
    let e = createEditorForLayers("")
    e.map(EditorMode.Insert, "a b c", "Z")
    e.map(EditorMode.Insert, "b d", "W")

    e.press("i", "a", "b")
    check e.handlePaste("foo")

    check not e.keyRouter.isHoldingKeys
    check e.activeBuffer.getLine(0) == "abfoo"

  proc plainLayout(e: Editor) =
    e.config.standard.mouse = true
    e.state.showTabLine = false
    e.state.showLineNumbers = false
    e.state.showSidebar = false

  test "a click lets go of the keys held for a mapping first":
    let e = createEditorForLayers("abc\ndef")
    e.plainLayout()
    e.map(EditorMode.Insert, "j k", "Escape")

    e.press("i", "j")
    check e.handlePointerInput(initPointerInput(1, 0))

    check not e.keyRouter.isHoldingKeys
    check e.activeBuffer.getLine(0) == "jabc"
    check e.cursor.line == 1

  test "a scroll lets go of the keys held for a mapping first":
    let e = createEditorForLayers("abc\ndef")
    e.plainLayout()
    e.map(EditorMode.Insert, "j k", "Escape")

    e.press("i", "j")
    discard e.handleScrollInput(initScrollInput(0, 0, 1))

    check not e.keyRouter.isHoldingKeys
    check e.activeBuffer.getLine(0) == "jabc"

  test "a middle-click paste lets go of the keys held for a mapping first":
    when defined(posix):
      let fakeDir = installFakeClipboardTool("XY")
      defer:
        removeFakeClipboardTool(fakeDir)
      let e = createEditorForLayers("abc\ndef")
      e.plainLayout()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      e.map(EditorMode.Insert, "j k", "Escape")

      e.press("i", "j")
      check e.handleEvent(makeMiddleClickEvent(0, 1))

      # Insert mode pastes at the cursor, after the j let go.
      check not e.keyRouter.isHoldingKeys
      check e.activeBuffer.getLine(0) == "jXYabc"

suite "handleKeyCombo - the register named for a command, as Vim's regname":
  # Vim drops the register after a command that neither starts nor finishes an
  # operator (normal_cmd). Expectations are Vim 9.2's.
  proc createEditorForRegisters(content: string): Editor =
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

  proc register(e: Editor, name: char): string =
    e.state.registers.getRegisterContent(name)

  test "a motion drops it":
    let e = createEditorForRegisters("abc\ndef")

    e.press("\"", "a", "j", "x")

    check e.register('a') == ""
    check e.register('"') == "d"

  test "a text object that fails drops it":
    let e = createEditorForRegisters("abc def")

    e.press("\"", "b", "c", "i", "q", "x")

    check e.register('b') == ""
    check e.register('"') == "a"
    check e.activeBuffer.getLine(0) == "bc def"

  test "a special key that ends a text object is used up and drops it":
    let e = createEditorForRegisters("abc def")
    e.press("l", "l", "l")

    e.press("\"", "b", "d", "i", "Left", "x")

    check e.register('b') == ""
    check e.register('"') == " "
    check e.activeBuffer.getLine(0) == "abcdef"

  test "stopping a recording drops it":
    let e = createEditorForRegisters("abcdef")

    e.press("q", "a", "x", "\"", "a", "q", "x")

    check e.state.pendingInput.macroState.registers['a'] == @["x", "\"", "a"]
    check e.register('a') == ""
    check e.register('"') == "b"

  test "entering Visual drops it":
    let e = createEditorForRegisters("abc")

    e.press("\"", "a", "v", "l", "y")

    check e.register('a') == ""
    check e.register('"') == "ab"

  test "Visual mode names a register as Normal mode does":
    let e = createEditorForRegisters("abc")

    e.press("v", "l", "\"", "a", "y")

    check e.register('a') == "ab"

  test "naming it again keeps it":
    let e = createEditorForRegisters("abc")

    e.press("\"", "a", "\"", "a", "x")

    check e.register('a') == "a"

  test "a count keeps it":
    let e = createEditorForRegisters("abcd")

    e.press("\"", "a", "3", "x")

    check e.register('a') == "abc"

  test "a macro the command runs meets no register":
    let e = createEditorForRegisters("abc")
    e.state.pendingInput.macroState.registers['q'] = @["x"]

    e.press("\"", "a", "@", "q")

    check e.register('a') == ""
    check e.register('"') == "a"

  test "Insert resumes after a Ctrl-o command that drops it":
    let e = createEditorForRegisters("abc\nxyz")

    e.press("i", "C-o", "\"", "a", "j", "x")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(1) == "xxyz"
    check e.register('a') == ""

  test "a special key that ends a Visual text object is used up":
    let e = createEditorForRegisters("abc def")
    e.press("l", "l", "l")

    e.press("v", "i", "Left")

    check e.state.mode == EditorMode.Visual
    check e.cursor.column == 3

  test "a count before it carries over to the command":
    let e = createEditorForRegisters("abcdef")

    e.press("3", "\"", "a", "x")

    check e.register('a') == "abc"
    check e.activeBuffer.getLine(0) == "def"

  test "a count before it multiplies the count after it":
    let e = createEditorForRegisters("abcdefghij")

    e.press("3", "\"", "a", "2", "x")

    check e.register('a') == "abcdef"

  test "naming another register keeps the counts":
    let e = createEditorForRegisters("abcdefghij")

    e.press("\"", "a", "2", "\"", "b", "3", "x")

    check e.register('a') == ""
    check e.register('b') == "abcdef"

  test "a count before it reaches the operator":
    let e = createEditorForRegisters("a b c d e f g h")

    e.press("3", "\"", "a", "d", "2", "w")

    check e.register('a') == "a b c d e f "
    check e.activeBuffer.getLine(0) == "g h"

  test "a special key as the name drops the one named before":
    let e = createEditorForRegisters("abcdef")
    e.press("l", "l")

    e.press("\"", "a", "\"", "Left")
    check e.cursor.column == 2

    e.press("x")
    check e.register('a') == ""
    check e.register('"') == "c"

  test "an invalid name drops the one named before":
    let e = createEditorForRegisters("abcdef")

    e.press("\"", "a", "\"", "!")
    check e.state.statusMessage == "Invalid register"

    e.press("x")
    check e.register('a') == ""
    check e.register('"') == "a"

  test "a key with no binding drops it and the count":
    let e = createEditorForRegisters("abcdef")

    e.press("\"", "a", "F5", "x")
    check e.register('a') == ""
    check e.register('"') == "a"

    e.press("3", "F5", "x")
    check e.activeBuffer.getLine(0) == "cdef"

  test "a key with no binding in Visual drops it and the count":
    let e = createEditorForRegisters("abcdef")

    e.press("v", "l", "\"", "a", "F5", "y")
    check e.register('a') == ""
    check e.register('"') == "ab"

    e.press("v", "l", "3", "F5", "l")
    check e.cursor.column == 2

  test "a Visual binding that VisualLine falls back to runs with it":
    let e = createEditorForRegisters("abc\ndef")
    e.keyBindingRegistry.bindKey(EditorMode.Visual, "Z", "visual-yank")

    e.press("V", "\"", "a", "Z")

    check e.state.registers.isRegisterLinewise('a')
    check e.state.registers.getRegister('a').lines[0] == "abc"

  test "a special key as an operand cancels the operator":
    let e = createEditorForRegisters("abc def")

    e.press("d", "f", "Left", "w")

    check e.activeBuffer.getLine(0) == "abc def"
    check e.cursor.column == 4

  test "naming one while an operator waits cancels the operator":
    let e = createEditorForRegisters("abc def")

    e.press("d", "\"", "a", "w")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "awbc def"
    check e.register('a') == ""

  test "Escape or Ctrl-c after it or a count leaves Visual":
    for key in ["Escape", "C-c"]:
      for prefix in [@["\"", "a"], @["3"]]:
        let e = createEditorForRegisters("abc")

        e.press("v")
        e.press(prefix)
        e.press(key)
        check e.state.mode == EditorMode.Normal

        e.press("y", "l")
        check e.register('a') == ""
        check e.register('"') == "a"

  test "Escape that ends a register name or a sequence stays in Visual":
    for keys in [@["\""], @["\"", "a", "\""], @["g"]]:
      let e = createEditorForRegisters("abc")

      e.press("v")
      e.press(keys)
      e.press("Escape")

      check e.state.mode == EditorMode.Visual

  test "Escape and Ctrl-c that end a Visual text object stay in Visual":
    for key in ["Escape", "C-c"]:
      let e = createEditorForRegisters("abc def")
      e.press("l")

      e.press("v", "i", key)

      check e.state.mode == EditorMode.Visual

  test "a mapping after it runs with it":
    let e = createEditorForRegisters("abc\ndef")
    let error = e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "X", "d d")
    check error.len == 0

    e.press("\"", "a", "X")

    check e.state.registers.isRegisterLinewise('a')
    check e.state.registers.getRegister('a').lines[0] == "abc"
    check e.activeBuffer.getLine(0) == "def"

  test "Insert waits for the command after it from Ctrl-o":
    let e = createEditorForRegisters("abcdef")
    check e.state.registers.setRegister('a', "XY", false).isOk
    e.state.registers.storeYanked(none(char), "Q", false)

    e.press("i", "C-o", "\"", "a", "p")

    check e.state.mode == EditorMode.Insert
    check e.activeBuffer.getLine(0) == "aXYbcdef"

  test "a command a mapping names takes it":
    let e = createEditorForRegisters("abc\ndef\nghi")
    let error =
      e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "F2", "move-down")
    check error.len == 0

    e.press("\"", "a", "F2", "d", "d")

    check e.register('a') == ""
    check e.state.registers.getRegister('"').lines[0] == "def"

  test "gn yanks the match into the yank register":
    let e = createEditorForRegisters("foo bar foo")
    e.state.input.search.last.pattern = "bar"

    e.press("y", "g", "n")

    check e.register('0') == "bar"
    check e.register('"') == "bar"
    check e.register('-') == ""

  test "gn takes the register named for the operator":
    for op in ["y", "d"]:
      let e = createEditorForRegisters("foo bar foo")
      e.state.input.search.last.pattern = "bar"

      e.press("\"", "a", op, "g", "n")

      check e.register('a') == "bar"
      check e.register('-') == ""
      check e.register('0') == ""

  test "the black hole register keeps nothing":
    for keys in [
      @["\"", "_", "d", "d"],
      @["\"", "_", "x"],
      @["\"", "_", "y", "y"],
      @["\"", "_", "c", "w", "Escape"],
      @["v", "\"", "_", "d"],
      @["v", "\"", "_", "y"],
    ]:
      let e = createEditorForRegisters("abc def\nghi")
      e.state.registers.storeYanked(none(char), "Q", false)

      e.press(keys)

      check e.register('"') == "Q"
      check e.register('0') == "Q"
      check e.register('1') == ""
      check e.register('-') == ""

  test "putting the black hole register puts nothing":
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        for (keys, line) in [
          (@["\"", "_", "p"], "abc"),
          (@["\"", "_", "P"], "abc"),
          (@["v", "\"", "_", "p"], "bc"),
        ]:
          let e = createEditorForRegisters("abc")
          # An empty register falls back to the system clipboard; this one
          # reads nothing.
          e.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
          e.state.registers.setClipboardTool(cbtXclip)

          e.press(keys)

          check e.activeBuffer.getLine(0) == line
      finally:
        removeFakeClipboardTool(fakeDir)

  test "putting nothing over a selection still deletes it":
    # The black hole register puts an empty string, a blank line over whole
    # lines; an empty register puts nothing and says so.
    for (keys, lines, message) in [
      (@["v", "i", "w", "\"", "_", "p"], @[" def", "ghi"], ""),
      (@["V", "\"", "_", "p"], @["", "ghi"], ""),
      (
        @["v", "i", "w", "\"", "b", "p"],
        @[" def", "ghi"],
        "E353: Nothing in register b",
      ),
      (@["V", "\"", "b", "p"], @["ghi"], "E353: Nothing in register b"),
    ]:
      let e = createEditorForRegisters("abc def\nghi")
      e.state.config.clipboard = ClipboardConfig(enable: false, tool: cbtXclip)

      e.press(keys)

      check e.activeBuffer.len == lines.len
      for i, line in lines:
        check e.activeBuffer.getLine(i) == line
      check e.register('"') == (if keys[0] == "V": "abc def\n" else: "abc")
      check e.state.registers.isRegisterLinewise('"') == (keys[0] == "V")
      check e.state.statusMessage.contains(message)
      check e.state.mode == EditorMode.Normal

  test "`.` puts the change in the register it used again":
    for (keys, name, content) in [
      (@["\"", "a", "d", "d", "."], 'a', "four five six\n"),
      (@["\"", "a", "d", "d", "\"", "b", "."], 'a', "four five six\n"),
      (@["\"", "a", "x", "."], 'a', "n"),
      (@["\"", "A", "x", "."], 'a', "on"),
      (@["\"", "a", "d", "w", "."], 'a', "two "),
      (@["d", "d", "\"", "b", "."], 'b', "four five six\n"),
    ]:
      let e = createEditorForRegisters("one two three\nfour five six\nseven")

      e.press(keys)

      check e.register(name) == content
      if name == 'a':
        check e.register('b') == ""

  test "`.` after the black hole register keeps nothing again":
    for (keys, line) in [
      (@["\"", "_", "d", "d", "."], "seven"), (@["\"", "_", "x", "."], "e two three")
    ]:
      let e = createEditorForRegisters("one two three\nfour five six\nseven")
      e.state.registers.storeYanked(none(char), "Q", false)

      e.press(keys)

      check e.activeBuffer.getLine(0) == line
      check e.register('"') == "Q"
      check e.register('0') == "Q"
      check e.register('1') == ""
      check e.register('-') == ""

  test "`.` puts from the register the put used, a numbered one counting up":
    let e = createEditorForRegisters("one two three\nfour")
    for (name, content) in [('1', "R1\n"), ('2', "R2\n"), ('3', "R3\n")]:
      check e.state.registers.setRegister(name, content, true).isOk
    check e.state.registers.setRegister('a', "A", false).isOk
    check e.state.registers.setRegister('b', "B", false).isOk

    e.press("\"", "1", "p", ".", ".")

    check e.activeBuffer.getLine(1) == "R1"
    check e.activeBuffer.getLine(2) == "R2"
    check e.activeBuffer.getLine(3) == "R3"

    e.press("g", "g", "0", "\"", "a", "p", "\"", "b", ".")

    check e.activeBuffer.getLine(0) == "oAAne two three"

suite "handleKeyCombo - a command an operator cannot act over cancels it, as Vim's checkclearop":
  # Expectations are Vim 9.2's.
  proc createEditorForOperators(content: string): Editor =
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

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  test "a command that is no motion does not run, and the motion after it moves":
    for keys in [@["x"], @["J"], @["~"], @["p"], @["C-a"], @["z", "z"]]:
      let e = createEditorForOperators("abc def\nghi")
      e.state.registers.storeYanked(none(char), "Q", false)

      e.press("d")
      e.press(keys)
      e.press("w")

      check e.activeBuffer.getLine(0) == "abc def"
      check e.activeBuffer.getLine(1) == "ghi"
      check e.cursor.column == 4
      check e.state.pendingInput.pendingOperator.isNone

  test "a command that enters another mode does not run":
    for key in ["I", "A", "o", "R"]:
      let e = createEditorForOperators("abc def")

      e.press("d", key)
      check e.state.mode == EditorMode.Normal

      e.press("w")
      check e.activeBuffer.getLine(0) == "abc def"
      check e.cursor.column == 4

  test "v and V cancel it too":
    # Vim forces the motion's kind with them (`dVw`); moe has no forced
    # motion, so they cancel the operator as other commands do.
    for key in ["v", "V"]:
      let e = createEditorForOperators("abc def")

      e.press("d", key)
      check e.state.mode == EditorMode.Normal
      check e.state.pendingInput.pendingOperator.isNone

  test "the register named after it goes to the next command":
    let e = createEditorForOperators("abc def")
    check e.state.registers.setRegister('a', "XY", false).isOk

    e.press("d", "I", "\"", "a", "p")

    check e.activeBuffer.getLine(0) == "aXYbc def"

  test "a command that waits for a key takes none":
    for key in ["r", "m", "@", "q"]:
      let e = createEditorForOperators("abc def")

      e.press("d", key, "x")

      check e.activeBuffer.getLine(0) == "bc def"
      check e.state.pendingInput.macroState.isRecording == false

  test "the command line opens without it":
    let e = createEditorForOperators("abc def ghi")

    e.press("d", ":", "Escape", "x")

    check e.activeBuffer.getLine(0) == "bc def ghi"
    check e.state.pendingInput.pendingOperator.isNone

  test "a motion, a text object, a mark and the operator again end it":
    for (keys, line) in [
      (@["d", "w"], "def ghi"),
      (@["d", "f", "e"], "f ghi"),
      (@["d", "i", "w"], " def ghi"),
      (@["d", "`", "a"], "def ghi"),
      (@["d", "d"], ""),
    ]:
      let e = createEditorForOperators("abc def ghi")
      e.activeBuffer.namedMarks['a'] = some(BufferPosition(line: 0, column: 4))

      e.press(keys)

      check e.activeBuffer.getLine(0) == line

  test "an operator of another kind cancels it, and the motion after it moves":
    for keys in [
      @["d", "y"], @["y", "d"], @["d", ">"], @["c", "d"], @["g", "u", "g", "U"]
    ]:
      let e = createEditorForOperators("abc def\nghi")
      e.state.registers.storeYanked(none(char), "Q", false)

      e.press(keys)
      check e.state.pendingInput.pendingOperator.isNone
      e.press("w")

      check e.activeBuffer.getLine(0) == "abc def"
      check e.cursor.column == 4
      check e.state.registers.getRegisterContent('"') == "Q"

  test "the register named for an operator another cancels goes with it":
    let e = createEditorForOperators("abc def")

    e.press("\"", "a", "d", "y", "x")

    check e.state.registers.getRegisterContent('a') == ""
    check e.state.registers.getRegisterContent('"') == "a"
    check e.activeBuffer.getLine(0) == "bc def"

  test "a scroll does not run under it":
    var text = ""
    for i in 1 .. 100:
      if i > 1:
        text.add '\n'
      text.add "line " & $i
    for key in ["C-d", "C-f", "C-u", "C-b", "PageDown", "PageUp"]:
      let e = createEditorForOperators(text)
      e.press("5", "0", "G")

      e.press("d", key)

      check e.activeBuffer.len == 100
      check e.cursor.line == 49
      check e.state.pendingInput.pendingOperator.isNone

  test "a search acts as a motion that stops short of the match":
    # Exclusive: one that ends at a line start stops at the end of the line
    # before, and takes whole lines when it starts in the indent.
    for (pattern, start, keys, lines, deleted) in [
      (
        "five",
        (0, 0),
        @["d", "n"],
        @["five six", "seven", "eight", "nine"],
        "one two three\nfour ",
      ),
      (
        "two",
        (2, 0),
        @["d", "N"],
        @["one ", "seven", "eight", "nine"],
        "two three\nfour five six",
      ),
      (
        "e",
        (0, 0),
        @["2", "d", "n"],
        @["ee", "four five six", "seven", "eight", "nine"],
        "one two thr",
      ),
      (
        "^seven",
        (1, 0),
        @["d", "n"],
        @["one two three", "seven", "eight", "nine"],
        "four five six\n",
      ),
      (
        "one",
        (1, 0),
        @["d", "n"],
        @["four five six", "seven", "eight", "nine"],
        "one two three\n",
      ),
    ]:
      let e =
        createEditorForOperators("one two three\nfour five six\nseven\neight\nnine")
      e.state.input.search.last.pattern = pattern
      e.activeWindow.cursor = BufferPosition(line: start[0], column: start[1])

      e.press(keys)

      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == deleted
      check e.state.pendingInput.pendingOperator.isNone

  test "yanking or changing up to a search":
    let e = createEditorForOperators("one two three\nfour five six")
    e.state.input.search.last.pattern = "five"

    e.press("y", "n")

    check e.state.registers.getRegisterContent('0') == "one two three\nfour "
    check e.lines == @["one two three", "four five six"]
    check e.cursor == BufferPosition(line: 0, column: 0)

    e.press("c", "n", "X", "Escape")

    check e.lines == @["Xfive six"]

  test "searching for the word under the cursor acts as a motion":
    for (start, key) in [((0, 0), "*"), ((1, 4), "#")]:
      let e = createEditorForOperators("foo bar\nbaz foo qux")
      e.activeWindow.cursor = BufferPosition(line: start[0], column: start[1])

      e.press("d", key)

      check e.lines == @["foo qux"]
      check e.cursor == BufferPosition(line: 0, column: 0)

  test "a counted search for the word under the cursor may wrap back to it":
    # Vim 9.2: `2d*` on `foo bar foo` stops at the word under the cursor again
    for (start, key, lines) in [
      (0, "*", @["foo bar foo"]), (1, "*", @["oo bar foo"]), (8, "#", @["foo bar foo"])
    ]:
      let e = createEditorForOperators("foo bar foo")
      e.activeWindow.cursor = BufferPosition(line: 0, column: start)

      e.press("2", "d", key)

      check e.lines == lines
      check e.state.pendingInput.pendingOperator.isNone

  test "a counted search for the word under the cursor passes matches":
    let e = createEditorForOperators("foo bar foo baz foo")

    e.press("2", "d", "*")

    check e.lines == @["foo"]

  test "a search that finds no other match ends it with no change":
    for (pattern, start) in [("zzz", (0, 0)), ("five", (1, 5))]:
      let e = createEditorForOperators("one two three\nfour five six")
      e.state.input.search.last.pattern = pattern
      e.activeWindow.cursor = BufferPosition(line: start[0], column: start[1])

      e.press("d", "n")

      check e.lines == @["one two three", "four five six"]
      check e.state.pendingInput.pendingOperator.isNone

  test "`.` searches again from where it is":
    let e = createEditorForOperators("one two three\nfour")
    e.state.input.search.last.pattern = "e"

    e.press("d", "n", ".")

    check e.lines == @["ee", "four"]

suite "handleKeyCombo - an operator acts over what a motion finds, as Vim's do_pending_operator":
  # Expectations are Vim 9.2's.
  proc createEditorForOperators(content: string, line = 0, column = 0): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  const SevenLines = "a\nb\nc\nd\ne\nf\ng"

  test "a count after the operator multiplies into lines of its own kind":
    for (keys, lines) in [
      (@["d", "3", "d"], @["d", "e", "f", "g"]),
      (@["2", "d", "3", "d"], @["g"]),
      (@["c", "2", "c", "X", "Escape"], @["X", "c", "d", "e", "f", "g"]),
      (@[">", "2", ">"], @["\ta", "\tb", "c", "d", "e", "f", "g"]),
    ]:
      let e = createEditorForOperators(SevenLines)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.pendingInput.pendingOperator.isNone

    let e = createEditorForOperators(SevenLines)
    e.press("y", "3", "y")
    check e.state.registers.getRegisterContent('0') == "a\nb\nc\n"

  test "a count after the operator reaches a text object, a search and gn":
    for (content, column, search, keys, lines) in [
      ("foo bar baz qux", 0, "", @["d", "2", "i", "w"], @["bar baz qux"]),
      ("foo bar baz qux", 0, "", @["2", "d", "i", "w"], @["bar baz qux"]),
      ("foo bar baz qux", 0, "", @["d", "2", "a", "w"], @["baz qux"]),
      ("x\nfoo\nx\nfoo\nx", 0, "foo", @["d", "2", "n"], @["foo", "x"]),
      ("foo x foo x foo", 2, "foo", @["d", "2", "g", "n"], @["foo x  x foo"]),
    ]:
      let e = createEditorForOperators(content, column = column)
      e.state.input.search.last.pattern = search

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "a count before the operator makes G a line number":
    for (line, keys, lines) in [
      (1, @["3", "d", "G"], @["a", "d", "e", "f", "g"]),
      (0, @["d", "3", "G"], @["d", "e", "f", "g"]),
      (5, @["d", "G"], @["a", "b", "c", "d", "e"]),
    ]:
      let e = createEditorForOperators(SevenLines, line = line)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "an exclusive motion that ends at a line start stops at the line before":
    # And takes whole lines when it starts in the indent (`:h exclusive`)
    for (content, line, column, keys, lines) in [
      ("a\nb\n\nc", 0, 0, @["d", "}"], @["", "c"]),
      ("abc\nd\n\ne", 0, 1, @["d", "}"], @["a", "", "e"]),
      ("a\n\nb\nc", 3, 0, @["d", "{"], @["a", "c"]),
      ("  a\nb\nc", 0, 0, @["d", "`", "a"], @["c"]),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)
      e.activeBuffer.namedMarks['a'] = some(BufferPosition(line: 2, column: 0))

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "each motion keeps its own kind":
    for (content, line, column, keys, lines) in [
      ("a1\nb2\nc3", 0, 1, @["d", "L"], @[""]),
      ("a1\nb2\nc3", 2, 1, @["d", "H"], @[""]),
      ("a\nb\nc", 0, 0, @["d", "H"], @["b", "c"]),
      ("axbxcx", 0, 4, @["d", "F", "x"], @["axbcx"]),
      ("axbxcx", 0, 4, @["d", "T", "x"], @["axbxcx"]),
      ("a\nb\nc", 0, 0, @["d", "g", "g"], @["b", "c"]),
      ("a\nb\nc", 2, 0, @["d", "G"], @["a", "b"]),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "a motion that cannot move does nothing, one that moves nowhere acts over nothing":
    for (content, line, column, keys, lines) in [
      ("a\nb\nc", 0, 0, @["d", "k"], @["a", "b", "c"]),
      ("a\nb\nc", 2, 0, @["d", "j"], @["a", "b", "c"]),
      ("abc", 0, 0, @["d", "0"], @["abc"]),
      ("abc", 0, 0, @["d", "b"], @["abc"]),
      ("\nb", 0, 0, @["d", "l"], @["", "b"]),
      ("abc", 0, 2, @["d", "l"], @["ab"]),
      ("abc", 0, 1, @["d", "3", "l"], @["a"]),
      # `c` over nothing still inserts
      ("abc", 0, 0, @["c", "0", "X", "Escape"], @["Xabc"]),
      ("abc", 0, 0, @["c", "h", "X", "Escape"], @["Xabc"]),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "w stops at the end of the line its last word is on":
    for (content, line, column, keys, lines) in [
      ("foo bar\nbaz qux", 0, 4, @["d", "w"], @["foo ", "baz qux"]),
      ("foo bar\nbaz qux", 0, 4, @["d", "2", "w"], @["foo qux"]),
      ("foo   \nbar", 0, 0, @["d", "w"], @["", "bar"]),
      ("  foo\nbar", 0, 2, @["d", "w"], @["  ", "bar"]),
      ("foo\n\nbar", 0, 0, @["d", "2", "w"], @["bar"]),
      ("foo bar\nbaz", 0, 4, @["d", "3", "w"], @["foo "]),
      ("foo\n  bar", 0, 0, @["d", "2", "w"], @[""]),
      ("foo bar", 0, 4, @["d", "w"], @["foo "]),
      ("a\n\nb", 1, 0, @["d", "w"], @["a", "b"]),
      # From the last character of a line, even after only blanks
      ("  x\nfoo", 0, 2, @["d", "w"], @["  ", "foo"]),
      ("x\nfoo", 0, 0, @["d", "w"], @["", "foo"]),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "cw on a word changes up to its end, as ce":
    for (content, line, column, keys, lines) in [
      ("foo bar baz", 0, 0, @["c", "w"], @["X bar baz"]),
      ("foo bar baz", 0, 2, @["c", "w"], @["foX bar baz"]),
      ("foo  bar baz", 0, 3, @["c", "w"], @["fooXbar baz"]),
      ("foo bar baz", 0, 0, @["c", "2", "w"], @["X baz"]),
      ("foo\nbar", 0, 0, @["c", "w"], @["X", "bar"]),
      ("a\n\nb", 1, 0, @["c", "w"], @["a", "X", "b"]),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)
      e.press("X", "Escape")

      checkpoint($keys)
      check e.lines == lines

  const Words = "foo.bar baz-qux\n  x,y\n\nend"

  test "W, B, E and gE step over blank-separated WORDs":
    for (line, column, keys, cursor) in [
      (0, 0, @["W"], (0, 8)),
      (0, 0, @["w"], (0, 3)),
      (0, 0, @["2", "W"], (1, 2)),
      # An empty line is a WORD of its own
      (0, 0, @["3", "W"], (2, 0)),
      (0, 0, @["E"], (0, 6)),
      (0, 6, @["E"], (0, 14)),
      (0, 8, @["B"], (0, 0)),
      (1, 2, @["B"], (0, 8)),
      (0, 14, @["g", "E"], (0, 6)),
      (1, 2, @["g", "E"], (0, 14)),
      (3, 0, @["B"], (2, 0)),
      (3, 0, @["g", "E"], (2, 0)),
      # At the end of the buffer they fail in place
      (3, 2, @["W"], (3, 2)),
      (3, 2, @["E"], (3, 2)),
      # Vim's aliases: Ctrl-Right/Left for W/B, Shift-Right/Left for w/b
      (0, 0, @["C-Right"], (0, 8)),
      (0, 0, @["2", "C-Right"], (1, 2)),
      (0, 0, @["S-Right"], (0, 3)),
      (0, 8, @["C-Left"], (0, 0)),
      (0, 8, @["S-Left"], (0, 4)),
    ]:
      let e = createEditorForOperators(Words, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "an operator or a Visual selection over a WORD motion":
    for (line, column, keys, first, register, cursor) in [
      (0, 0, @["d", "W"], "baz-qux", "foo.bar ", (0, 0)),
      # cW on a WORD changes up to its end, as cE; on a blank only the blanks
      (0, 0, @["c", "W", "X", "Escape"], "X baz-qux", "foo.bar", (0, 0)),
      (0, 7, @["c", "W", "X", "Escape"], "foo.barXbaz-qux", " ", (0, 7)),
      # The last WORD stops at the end of its line
      (0, 8, @["d", "W"], "foo.bar ", "baz-qux", (0, 7)),
      (0, 0, @["d", "2", "W"], "", "foo.bar baz-qux", (0, 0)),
      (0, 0, @["d", "W", "."], "", "baz-qux", (0, 0)),
      (0, 0, @["y", "E"], "foo.bar baz-qux", "foo.bar", (0, 0)),
      (0, 8, @["d", "B"], "baz-qux", "foo.bar ", (0, 0)),
      (0, 14, @["d", "g", "E"], "foo.ba", "r baz-qux", (0, 5)),
      # A B that fails leaves the operator nothing
      (0, 0, @["d", "B"], "foo.bar baz-qux", "", (0, 0)),
      (0, 0, @["v", "E", "d"], " baz-qux", "foo.bar", (0, 0)),
      (0, 8, @["v", "B", "d"], "az-qux", "foo.bar b", (0, 0)),
      (0, 4, @["v", "W", "d"], "foo.az-qux", "bar b", (0, 4)),
      (0, 0, @["d", "C-Right"], "baz-qux", "foo.bar ", (0, 0)),
      (0, 0, @["c", "S-Right", "X", "Escape"], "X.bar baz-qux", "foo", (0, 0)),
      (0, 0, @["v", "C-Right", "d"], "az-qux", "foo.bar b", (0, 0)),
      (0, 8, @["v", "S-Left", "d"], "foo.az-qux", "bar b", (0, 4)),
    ]:
      let e = createEditorForOperators(Words, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines[0] == first
      check e.lines[1 .. ^1] == @["  x,y", "", "end"]
      check e.state.registers.getRegisterContent('"') == register
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "an ideographic space is a blank to W, but cW on it changes as cE":
    for (column, keys, line, register) in [
      (0, @["d", "W"], "b c", "a　　"),
      (3, @["d", "B"], "b c", "a　　"),
      # Vim's nv_wordcmd asks VIM_ISWHITE, which a space or a tab only meets
      (1, @["c", "W", "X", "Escape"], "aX c", "　　b"),
      (1, @["c", "w", "X", "Escape"], "aX c", "　　b"),
    ]:
      let e = createEditorForOperators("a　　b c", line = 0, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == @[line]
      check e.state.registers.getRegisterContent('"') == register

  test "iw, aw, iW and aW take what Vim's current_word finds":
    for (content, line, column, keys, lines, register, cursor) in [
      # An empty line is an object of its own
      ("foo\n\n", 1, 0, @["d", "i", "w"], @["fo"], "o\n", (0, 1)),
      ("foo\n\nbar", 1, 0, @["d", "a", "w"], @["foo"], "\nbar\n", (0, 0)),
      (
        "foo\n\nbar",
        1,
        0,
        @["c", "i", "w", "X", "Escape"],
        @["foo", "X", "bar"],
        "",
        (1, 0),
      ),
      ("foo\n\nbar", 1, 0, @["y", "a", "W"], @["foo", "", "bar"], "\nbar", (1, 0)),
      # The blanks before the last word, but not an indent
      ("hello world", 0, 7, @["d", "a", "w"], @["hello"], " world", (0, 4)),
      ("  foo", 0, 3, @["d", "a", "w"], @["  "], "foo", (0, 1)),
      ("\tfoo", 0, 1, @["d", "a", "W"], @["\t"], "foo", (0, 0)),
      ("#  (abc) q", 0, 5, @["d", "2", "a", "W"], @["#"], "  (abc) q", (0, 0)),
      ("foo bar\n  baz", 0, 4, @["d", "2", "a", "w"], @["foo"], " bar\n  baz", (0, 2)),
      ("foo bar baz", 0, 4, @["d", "a", "w", "."], @["foo"], " baz", (0, 2)),
      # aw from blanks stops at an empty line
      (
        "hello   \n\nworld",
        0,
        6,
        @["d", "a", "w"],
        @["hello", "world"],
        "   \n",
        (0, 4),
      ),
      # Past an empty line the next line is excluded, which from an indent
      # leaves whole lines
      ("foo\n\nbar", 0, 0, @["d", "2", "i", "w"], @["bar"], "foo\n\n", (0, 0)),
      ("x foo\n\nbar", 0, 2, @["d", "2", "i", "w"], @["x ", "bar"], "foo\n", (0, 1)),
      # An ideographic space is a blank
      ("foo　bar", 0, 4, @["d", "a", "W"], @["foo"], "　bar", (0, 2)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint(content & " " & $keys)
      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == register
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "a word object that runs out of words leaves the text, the cursor as far as it went":
    for (content, column, keys, cursor) in [
      ("foo bar", 0, @["d", "3", "a", "w"], 6),
      ("foo bar", 0, @["d", "4", "i", "w"], 6),
      ("foo bar", 0, @["c", "3", "a", "w"], 6),
      ("foo   bar", 4, @["d", "2", "a", "w"], 8),
      ("foo   ", 4, @["d", "a", "w"], 5),
      ("word   ", 5, @["d", "a", "W"], 6),
      ("    ", 1, @["d", "a", "w"], 3),
    ]:
      let e = createEditorForOperators(content, column = column)

      e.press(keys)

      checkpoint(content & " " & $keys)
      check e.lines == @[content]
      check e.state.registers.getRegisterContent('"') == ""
      check e.cursor == BufferPosition(line: 0, column: cursor)
      check e.state.mode == EditorMode.Normal

  test "in Visual mode a word object grows a wider selection toward the cursor":
    const Mixed = "foo.bar baz-qux end"
    for (content, column, keys, lines, register, cursor) in [
      (Mixed, 1, @["v", "i", "w", "i", "w", "d"], @["bar baz-qux end"], "foo.", (0, 0)),
      (Mixed, 1, @["v", "i", "W", "i", "W", "d"], @["baz-qux end"], "foo.bar ", (0, 0)),
      (Mixed, 1, @["v", "a", "W", "a", "W", "d"], @["end"], "foo.bar baz-qux ", (0, 0)),
      (Mixed, 1, @["v", "e", "i", "w", "d"], @["fbar baz-qux end"], "oo.", (0, 1)),
      (Mixed, 1, @["v", "l", "a", "W", "d"], @["fbaz-qux end"], "oo.bar ", (0, 1)),
      (
        "foo bar\nbaz",
        4,
        @["v", "i", "w", "i", "w", "d"],
        @["foo "],
        "bar\nbaz",
        (0, 3),
      ),
      (
        "foo bar\nbaz",
        4,
        @["v", "a", "w", "a", "w", "d"],
        @["foo"],
        " bar\nbaz",
        (0, 2),
      ),
      # Before the anchor it grows backward
      (
        "foo bar\nbaz",
        4,
        @["v", "i", "w", "o", "i", "w", "d"],
        @["foo", "baz"],
        " bar",
        (0, 2),
      ),
      # Linewise Visual turns charwise
      ("foo bar\nbaz", 4, @["V", "i", "w", "d"], @["foo ", "baz"], "bar", (0, 3)),
      ("foo bar\nbaz", 4, @["V", "a", "w", "d"], @["foo", "baz"], " bar", (0, 2)),
    ]:
      let e = createEditorForOperators(content, column = column)

      e.press(keys)

      checkpoint(content & " " & $keys)
      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == register
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

    let line = createEditorForOperators("foo bar\nbaz", column = 4)
    line.press("V", "i", "w")
    check line.state.mode == EditorMode.Visual

    # When the words run out the selection keeps what was found
    let short = createEditorForOperators("foo bar\nbaz", column = 4)
    let beeps = short.state.beepCount
    short.press("v", "3", "a", "w")
    check short.state.mode == EditorMode.Visual
    check short.activeWindow.visualAnchor == BufferPosition(line: 0, column: 4)
    check short.cursor == BufferPosition(line: 1, column: 3)
    check short.state.beepCount == beeps + 1

  test "} in the last paragraph goes to its last character, which an operator takes":
    for (content, line, column, keys, lines, cursor) in [
      ("a\nb\nc", 0, 0, @["}"], @["a", "b", "c"], (2, 0)),
      ("ab\ncd", 0, 0, @["}"], @["ab", "cd"], (1, 1)),
      ("a\nb\nc", 0, 0, @["d", "}"], @[""], (0, 0)),
      ("foo bar", 0, 4, @["d", "}"], @["foo "], (0, 3)),
      ("ab\ncd", 1, 1, @["d", "}"], @["ab", "c"], (1, 0)),
      # With paragraphs still to go it fails in place
      ("a\n\nb\nc", 2, 0, @["5", "}"], @["a", "", "b", "c"], (2, 0)),
      ("a\n\nb\nc", 2, 0, @["d", "5", "}"], @["a", "", "b", "c"], (2, 0)),
      # An empty line ends a paragraph, a line of blanks does not
      ("a\n  \nb\n\nc", 0, 0, @["}"], @["a", "  ", "b", "", "c"], (3, 0)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "l with an operator takes nothing on an empty line, and c still inserts":
    let e = createEditorForOperators("a\n\nb", line = 1)

    e.press("c", "l", "X", "Escape")

    check e.lines == @["a", "X", "b"]

  test "an operator over an end on an empty line takes nothing there":
    for keys in [@["d", "$"], @["d", "g", "_"], @["y", "$"]]:
      let e = createEditorForOperators("a\n\nb", line = 1)

      e.press(keys)

      checkpoint($keys)
      check e.lines == @["a", "", "b"]
      check e.state.registers.getRegisterContent('"') == ""

  test "cw past the last word of the buffer stops at its last character":
    let e = createEditorForOperators("foo bar", column = 4)

    e.press("c", "2", "w", "X", "Escape")

    check e.lines == @["foo X"]
    check e.state.registers.getRegisterContent('"') == "bar"

  test "a delete over lines lands on the first non-blank of the line that follows":
    for (content, line, column, keys, lines, cursor) in [
      ("x\ny\n  z", 0, 0, @["d", "j"], @["  z"], (0, 2)),
      ("x\n\n  y\nz", 1, 0, @["d", "w"], @["x", "  y", "z"], (1, 2)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "a delete over lines that leaves only blanks around takes them whole":
    let e = createEditorForOperators("  x\ny  \nz", column = 2)

    e.press("d", "2", "w")

    check e.lines == @["z"]
    check e.state.registers.getRegisterContent('"') == "  x\ny  \n"

  test "a motion that fails part of the way does nothing but leaves the cursor moved":
    let e = createEditorForOperators("a.b \nx ab}()", column = 1)

    e.press("d", "3", "g", "e")

    check e.lines == @["a.b ", "x ab}()"]
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "a line motion with no line to go to fails":
    let e = createEditorForOperators("ab\ncd", line = 1, column = 1)

    e.press("y", "+")

    check e.state.registers.getRegisterContent('"') == ""
    check e.cursor == BufferPosition(line: 1, column: 1)

  test "; after t steps past the match it stands next to, unless counted":
    let e = createEditorForOperators("a.b.c.d")

    e.press("t", ".", ";")
    check e.cursor == BufferPosition(line: 0, column: 2)

    e.press("2", ";")
    check e.cursor == BufferPosition(line: 0, column: 4)

  test "w goes over lines of blanks to the next word":
    let e = createEditorForOperators("foo{ \n \n ", column = 4)

    e.press("w")

    check e.cursor == BufferPosition(line: 2, column: 0)

  test "a yank over a block ending past a line leaves the cursor on a character":
    let e = createEditorForOperators("fn() {\n  x\n}", line = 1, column = 2)

    e.press("y", "i", "{")

    check e.cursor.column < e.activeBuffer.getLine(e.cursor.line).charLen

  test "a block object takes the block around the cursor, as Vim's current_block":
    for (content, line, column, keys, lines, register) in [
      # A count goes out to the enclosing block; past the last one it fails
      ("f(a(b)c)", 0, 4, @["d", "2", "i", "("], @["f()"], "a(b)c"),
      ("f(a(b)c)", 0, 4, @["d", "3", "i", "("], @["f(a(b)c)"], ""),
      # Outside any block it takes the next one, even on a later line
      ("x (y) z", 0, 0, @["d", "i", "("], @["x () z"], "y"),
      ("x\n(y)", 0, 0, @["d", "i", "("], @["x", "()"], "y"),
      ("f(a)", 0, 0, @["d", "a", "("], @["f"], "(a)"),
      # An escaped bracket does not count
      ("(a \\( b)", 0, 5, @["d", "i", "("], @["()"], "a \\( b"),
      # The indent before a closing bracket that starts its line is left out
      ("fn() {\n  x\n  }", 1, 2, @["d", "i", "{"], @["fn() {", "  }"], "  x\n"),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == register

  test "> leaves empty lines unshifted":
    let e = createEditorForOperators("a\n\nb")

    e.press(">", "2", "j")

    check e.lines == @["\ta", "", "\tb"]

  test "guu and gUU leave a key f, t or a mark waits for to them":
    for (content, keys, lines) in [
      ("FOO BuR uX", @["g", "u", "f", "u"], @["foo buR uX"]),
      ("foo bar Ux", @["g", "U", "t", "U"], @["FOO BAR Ux"]),
      ("FOO\nBAR", @["g", "u", "u"], @["foo", "BAR"]),
      ("FOO\nBAR", @["g", "u", "g", "u"], @["foo", "BAR"]),
      ("FOO\nBAR\nBAZ", @["g", "u", "2", "u"], @["foo", "bar", "BAZ"]),
    ]:
      let e = createEditorForOperators(content)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.pendingInput.pendingOperator.isNone

  test "g~ toggles the case of what a motion, a text object or its doubled key takes":
    for (content, line, column, keys, lines, cursor) in [
      ("foo Bar baz", 0, 0, @["g", "~", "w"], @["FOO Bar baz"], (0, 0)),
      ("foo Bar baz", 0, 5, @["g", "~", "i", "w"], @["foo bAR baz"], (0, 4)),
      ("foo Bar", 0, 2, @["g", "~", "$"], @["foO bAR"], (0, 2)),
      ("Foo 日本 Ab", 0, 4, @["g", "~", "$"], @["Foo 日本 aB"], (0, 4)),
      ("Foo\nBar\nBaz", 0, 0, @["g", "~", "~"], @["fOO", "Bar", "Baz"], (0, 0)),
      ("Foo\nBar\nBaz", 0, 0, @["g", "~", "g", "~"], @["fOO", "Bar", "Baz"], (0, 0)),
      ("Foo\nBar\nBaz", 0, 0, @["2", "g", "~", "~"], @["fOO", "bAR", "Baz"], (0, 0)),
      ("Foo\nBar\nBaz", 0, 0, @["g", "~", "2", "~"], @["fOO", "bAR", "Baz"], (0, 0)),
      ("Foo\nBar\nBaz", 1, 1, @["g", "~", "k"], @["fOO", "bAR", "Baz"], (0, 1)),
      # Too few lines below: nothing changes, as Vim's nv_lineop
      ("Foo\nBar", 1, 0, @["2", "g", "~", "~"], @["Foo", "Bar"], (1, 0)),
      # `~` and `u` are no motions: they end the operator without running
      ("Foo", 0, 0, @["g", "u", "~"], @["Foo"], (0, 0)),
      ("Foo", 0, 0, @["g", "~", "u"], @["Foo"], (0, 0)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys & " on " & content)
      check e.lines == lines
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])
      check e.state.pendingInput.pendingOperator.isNone

  test "a doubled case operator leaves the cursor at the first non-blank or before it, as Vim's nv_lineop":
    # nv_lineop moves to the last line's first non-blank and the operator
    # starts at the nearer of that and the cursor; op_tilde leaves it there.
    for (content, column, keys, cursor) in [
      ("    Foo", 6, @["g", "~", "~"], (0, 4)),
      ("    Foo", 1, @["g", "~", "~"], (0, 1)),
      ("    Foo", 1, @["g", "u", "u"], (0, 1)),
      ("    Foo", 1, @["g", "U", "g", "U"], (0, 1)),
      ("   ", 0, @["g", "~", "~"], (0, 0)),
      ("    Foo\n  Bar", 6, @["2", "g", "~", "~"], (0, 6)),
      ("    Foo\n  Bar", 6, @["g", "U", "j"], (0, 6)),
    ]:
      let e = createEditorForOperators(content, column = column)

      e.press(keys)

      checkpoint($keys & " from " & $column)
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "an operator over 'a starts at the mark line's first non-blank, as Vim's nv_gomark":
    for (keys, line0) in [
      (@["m", "a", "j", "g", "U", "'", "a"], "  HELLO WORLD"),
      (@["m", "a", "g", "U", "'", "a"], "  HELLO WORLD"),
      (@["m", "a", "j", "y", "'", "a"], "  hello world"),
    ]:
      let e = createEditorForOperators("  hello world\n  foo bar", column = 9)

      e.press(keys)

      checkpoint($keys)
      check e.lines[0] == line0
      check e.cursor == BufferPosition(line: 0, column: 2)

  test "g~~ goes through the checks g~g~ does":
    # The f/t highlight goes, and a read-only buffer refuses with its message.
    let e = createEditorForOperators("foo bar")
    e.press("f", "o")
    check e.state.ui.findCharMatches.len > 0

    e.press("g", "~", "~")

    check e.lines == @["FOO BAR"]
    check e.state.ui.findCharMatches.len == 0

    let r = createEditorForOperators("foo bar")
    r.activeBuffer.readOnly = true

    r.press("g", "~", "~")

    check r.lines == @["foo bar"]
    check r.state.statusMessage == "Buffer is read-only"
    check r.state.pendingInput.pendingOperator.isNone

  test "`.` repeats g~ with its count, or the count typed before `.`":
    for (content, keys, lines) in [
      ("foo bar", @["g", "~", "w", "w", "."], @["FOO BAR"]),
      (
        "a\nb\nc\nd\ne",
        @["2", "g", "~", "~", "j", "j", "."],
        @["A", "B", "C", "D", "e"],
      ),
      ("a\nb\nc\nd", @["g", "~", "~", "j", "3", "."], @["A", "B", "C", "D"]),
    ]:
      let e = createEditorForOperators(content)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "an undo of a case operator puts the cursor back where the operator left it":
    for (content, line, column, keys, cursor) in [
      ("    Foo\nBar", 0, 6, @["g", "~", "~", "u"], (0, 4)),
      ("    Foo\nBar", 0, 1, @["g", "U", "U", "u"], (0, 1)),
      ("  ab\n  cd\n  ef", 0, 3, @["3", "g", "~", "~", "u"], (0, 3)),
      ("foo bar", 0, 5, @["g", "~", "i", "w", "u"], (0, 4)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == content.split('\n')
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "`.` repeats an operator over a text object or gn":
    let e = createEditorForOperators("foo bar baz")
    e.press("d", "i", "w", ".")
    check e.lines == @["bar baz"]

    let g = createEditorForOperators("foo x foo x foo")
    g.state.input.search.last.pattern = "foo"
    g.press("d", "g", "n", ".")
    check g.lines == @[" x  x foo"]

  test "gn takes any operator":
    let e = createEditorForOperators("x FOO x")
    e.state.input.search.last.pattern = "FOO"

    e.press("g", "u", "g", "n")

    check e.lines == @["x foo x"]

  test "a refused operator still puts the cursor where the text starts":
    # Vim puts the cursor there before the operator runs, so 'nomodifiable'
    # refusing the change leaves it there.
    for keys in [@["g", "U", "b"], @["g", "U", "i", "w"]]:
      let e = createEditorForOperators("foo bar bazz qux", column = 10)
      e.activeBuffer.keepRaw = true

      e.press(keys)

      checkpoint($keys)
      check e.lines == @["foo bar bazz qux"]
      check e.cursor == BufferPosition(line: 0, column: 8)

  test "a refused operator over gn still makes the match what gv selects":
    # Vim keeps the Visual area gn made before the operator runs.
    let e = createEditorForOperators("x foo x\nbar")
    e.activeBuffer.keepRaw = true
    e.state.input.search.last.pattern = "foo"
    e.press("j", "v", "l", "Esc", "k", "0")

    e.press("g", "U", "g", "n", "g", "v")

    check e.lines == @["x foo x", "bar"]
    check e.state.visualSelection.start == BufferPosition(line: 0, column: 2)
    check e.state.visualSelection.current == BufferPosition(line: 0, column: 4)

  test "gn on a zero-width match takes the character it stands at":
    # At the end of a line that is the line break, as Vim's gn selects it
    let e = createEditorForOperators("foo\nbar", column = 1)
    e.state.input.search.last.pattern = "$"

    e.press("d", "g", "n")

    check e.lines == @["foobar"]

  test "a count before gn in Visual mode selects that match":
    let e = createEditorForOperators("foo x foo x foo")
    e.state.input.search.last.pattern = "foo"

    e.press("2", "g", "n", "d")

    check e.lines == @["foo x  x foo"]

  test "a count past the matches goes round them, and one match is found again":
    for (content, search, keys, lines) in [
      ("foo x foo", "foo", @["d", "9", "9", "9", "9", "9", "9", "g", "n"], @[" x foo"]),
      ("x foo y", "foo", @["d", "9", "9", "9", "9", "9", "9", "n"], @["foo y"]),
      ("x foo y", "foo", @["d", "2", "n"], @["foo y"]),
    ]:
      let e = createEditorForOperators(content)
      e.state.input.search.last.pattern = search

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines

  test "a yank leaves the cursor where the yanked text starts":
    for (content, line, column, keys, cursor) in [
      ("abc def\nghi jkl", 0, 4, @["y", "j"], (0, 4)),
      ("abc def\nghi jkl", 1, 4, @["y", "k"], (0, 4)),
      ("abc def", 0, 5, @["y", "b"], (0, 4)),
      ("abc def", 0, 5, @["y", "i", "w"], (0, 4)),
      ("abc def", 0, 6, @["y", "F", "a"], (0, 0)),
      ("abc\ndef\nghi", 2, 1, @["y", "g", "g"], (0, 0)),
      ("abc def", 0, 1, @["y", "$"], (0, 1)),
    ]:
      let e = createEditorForOperators(content, line = line, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == BufferPosition(line: cursor[0], column: cursor[1])

    let g = createEditorForOperators("abc def")
    g.state.input.search.last.pattern = "def"
    g.press("y", "g", "n")
    check g.cursor == BufferPosition(line: 0, column: 4)
    check g.state.registers.getRegisterContent('0') == "def"

  proc search(e: Editor, prompt: string, pattern: string) =
    ## `prompt` (`/` or `?`), `pattern` a key a character, then Enter.
    e.press(prompt)
    for c in pattern:
      e.press($c)
    e.press("Enter")

  test "/ and ? stop short of the match they find, incsearch or not":
    # Exclusive: one that ends at a line start stops at the end of the line
    # before, and takes whole lines when it starts in the indent.
    for incsearch in [false, true]:
      for (content, line, column, keys, prompt, pattern, lines, deleted, cursor) in [
        ("abcdef", 0, 0, @["d"], "/", "c", @["cdef"], "ab", 0),
        ("abc\ndef", 0, 0, @["d"], "/", "e", @["ef"], "abc\nd", 0),
        ("abc\ndef", 0, 0, @["d"], "/", "d", @["def"], "abc\n", 0),
        ("abc\ndef", 0, 1, @["d"], "/", "d", @["a", "def"], "bc", 0),
        ("  abc\ndef", 0, 1, @["d"], "/", "d", @["def"], "  abc\n", 0),
        ("abcdef", 0, 4, @["d"], "?", "b", @["aef"], "bcd", 1),
        ("abc\ndef", 1, 1, @["d"], "?", "b", @["aef"], "bc\nd", 1),
        # From before the cursor, as the search wraps
        ("xa\nya", 1, 0, @["d"], "/", "x", @["ya"], "xa\n", 0),
        # The counts multiply, and wrap round the matches.
        ("xcxcxc", 0, 0, @["d", "2"], "/", "c", @["cxc"], "xcx", 0),
        ("xcxcxc", 0, 0, @["2", "d"], "/", "c", @["cxc"], "xcx", 0),
        ("xcxcxcxcxc", 0, 0, @["2", "d", "2"], "/", "c", @["cxc"], "xcxcxcx", 0),
        ("xcxc", 0, 0, @["d", "9"], "/", "c", @["cxc"], "x", 0),
      ]:
        let e = createEditorForOperators(content, line = line, column = column)
        e.state.input.search.incsearch = incsearch

        e.press(keys)
        e.search(prompt, pattern)

        checkpoint($incsearch & " " & content.escape & " " & $keys & prompt & pattern)
        check e.lines == lines
        check e.state.registers.getRegisterContent('"') == deleted
        check e.state.registers.getRegisterContent('1') == deleted
        check e.cursor == BufferPosition(line: 0, column: cursor)
        check e.state.pendingInput.pendingOperator.isNone
        check e.state.mode == EditorMode.Normal

  test "y/ and c/ act from where the search began":
    let y = createEditorForOperators("abc\ndef", column = 1)
    y.press("y")
    y.search("/", "e")
    check y.state.registers.getRegisterContent('0') == "bc\nd"
    check y.lines == @["abc", "def"]
    check y.cursor == BufferPosition(line: 0, column: 1)

    let c = createEditorForOperators("abcdef", column = 1)
    c.press("c")
    c.search("/", "d")
    c.press("X", "Y", "Escape")
    check c.lines == @["aXYdef"]
    check c.cursor == BufferPosition(line: 0, column: 2)

    let u = createEditorForOperators("abcdef")
    u.press("g", "U")
    u.search("/", "e")
    check u.lines == @["ABCDef"]

  test "/ with an operator is the last search, its way and a jump, as one without":
    let e = createEditorForOperators("1a2b3a4b5b", column = 9)

    e.press("d")
    e.search("?", "a")

    check e.lines == @["1a2b3b"]
    check e.state.input.search.last.pattern == "a"
    check e.state.input.search.last.direction == Backward
    check e.state.input.search.history[0] == "a"
    check e.state.jumpList.list.len == 1
    check e.state.jumpList.list[0].column == 9

    # The empty pattern repeats it, the way the prompt goes.
    let r = createEditorForOperators("xaxaxa", column = 5)
    r.search("/", "a")
    r.press("$", "d")
    r.search("?", "")
    check r.lines == @["xaxa"]
    check r.state.input.search.last.direction == Backward

  test "an operator a search finds nothing for, or that is left, ends with no change":
    for incsearch in [false, true]:
      for (keys, message) in [
        (@["d", "/", "z", "z", "z", "Enter"], "Pattern not found: zzz"),
        (@["d", "/", "c", "Escape"], ""),
        (@["d", "/", "Enter"], "E35: No previous regular expression"),
      ]:
        let e = createEditorForOperators("abcdef")
        e.state.input.search.incsearch = incsearch

        e.press(keys)

        checkpoint($incsearch & " " & $keys)
        check e.lines == @["abcdef"]
        check e.cursor == BufferPosition(line: 0, column: 0)
        check e.state.statusMessage == message
        check e.state.pendingInput.pendingOperator.isNone
        # The next key is a command of its own.
        e.press("x")
        check e.lines == @["bcdef"]

  test "`.` searches for the pattern typed again, not the last search":
    for (content, column, keys, lines) in [
      ("1a2b3a4b5b", 0, @["d", "/", "b", "Enter", "."], @["b5b"]),
      ("1a2b3a4b5b", 0, @["d", "/", "b", "Enter", "/", "a", "Enter", "."], @["b3b5b"]),
      ("1b2b3b4b5b", 0, @["d", "/", "b", "Enter", "2", "."], @["b4b5b"]),
      ("1a2b3a4b5b", 0, @["c", "/", "b", "Enter", "X", "Escape", "l", "."], @["XXb5b"]),
      ("1a2b3a4b5b", 9, @["d", "?", "a", "Enter", "."], @["1b"]),
    ]:
      let e = createEditorForOperators(content, column = column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.input.search.last.pattern == keys[2]

    # One that finds nothing is not the change `.` repeats.
    let x = createEditorForOperators("abcdef")
    x.press("x", "d", "/", "z", "Enter", ".")
    check x.lines == @["cdef"]

    # It keeps whether a count was typed, as the other motions do.
    for (keys, count, countGiven) in [
      (@["d", "/", "b", "Enter"], 1, false),
      (@["2", "d", "/", "b", "Enter"], 2, true),
      (@["d", "3", "/", "b", "Enter"], 3, true),
    ]:
      let e = createEditorForOperators("1b2b3b4b5b")

      e.press(keys)

      checkpoint($keys)
      let change = e.state.editState.lastEditCommand.get
      check change.kind == lecOperatorMotion
      check change.operand.count == count
      check change.operand.countGiven == countGiven

  test "Insert's Ctrl-o waits for the search and resumes after it":
    for (pattern, lines) in [("d", @["aXdef"]), ("zzz", @["aXbcdef"])]:
      let e = createEditorForOperators("abcdef", column = 1)

      e.press("i", "C-o", "d")
      e.search("/", pattern)
      e.press("X")

      checkpoint(pattern)
      check e.lines == lines
      check e.state.mode == EditorMode.Insert

suite "handleKeyCombo - the registers a yank or delete fills, as Vim's op_yank and op_delete":
  # Expectations are Vim 9.2's, with "1-"3 holding R1-R3 beforehand.
  proc createEditorForRegisters(content: string): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    result.state.autoIndent = false
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    for (name, text) in [('1', "R1"), ('2', "R2"), ('3', "R3")]:
      check result.state.registers.setRegister(name, text, false).isOk
    result.state.registers.noNamed = Register()

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor, name: char): seq[string] =
    e.state.registers.getRegister(name).getLines

  proc linewise(e: Editor, name: char): bool =
    e.state.registers.isRegisterLinewise(name)

  proc buffer(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  test "a yank into a numbered register or - leaves register 0":
    for (keys, name, lines, linewise) in [
      (@["\"", "3", "y", "y"], '3', @["two"], true),
      (@["\"", "9", "y", "y"], '9', @["two"], true),
      (@["\"", "-", "y", "w"], '-', @["two"], false),
      (@["\"", "-", "y", "y"], '-', @["two"], true),
    ]:
      let e = createEditorForRegisters("one\ntwo\nthree")
      e.press("j")

      e.press(keys)

      check e.lines(name) == lines
      check e.linewise(name) == linewise
      check e.lines('"') == lines
      check e.state.registers.getNumberRegister(0).isEmpty

  test "a yank or delete into the unnamed register writes register 0":
    for keys in [@["\"", "\"", "y", "w"], @["\"", "\"", "d", "w"]]:
      let e = createEditorForRegisters("one\ntwo")

      e.press(keys)

      check e.lines('0') == @["one"]
      check e.lines('"') == @["one"]
      check e.state.registers.getSmallDeleteRegister().isEmpty

  test "a delete over lines into a register shifts the numbered ones too":
    for (keys, regs) in [
      (@["\"", "a", "d", "d"], @[('a', "one"), ('1', "one"), ('2', "R1"), ('4', "R3")]),
      (@["\"", "3", "d", "d"], @[('1', "one"), ('2', "R1"), ('3', "R2"), ('4', "one")]),
      (@["\"", "1", "d", "d"], @[('1', "one"), ('2', "one"), ('3', "R2")]),
      (@["\"", "0", "d", "d"], @[('0', "one"), ('1', "one"), ('2', "R1")]),
    ]:
      let e = createEditorForRegisters("one\ntwo")

      e.press(keys)

      for (name, text) in regs:
        check e.lines(name) == @[text]
      check e.lines('"') == @["one"]

  test "a delete within a line into a register leaves 1 and -":
    let e = createEditorForRegisters("one two")

    e.press("\"", "a", "d", "w")

    check e.lines('a') == @["one "]
    check e.lines('1') == @["R1"]
    check e.state.registers.getSmallDeleteRegister().isEmpty

  test "a delete over %, }, `, n or * within a line goes to 1 and -":
    for (content, setup, keys, deleted) in [
      ("(a b) c", newSeq[string](), @["d", "%"], "(a b)"),
      ("a b c\nd", @["l"], @["d", "}"], " b c\nd"),
      ("foo bar", @["f", "b", "m", "a", "0"], @["d", "`", "a"], "foo "),
      ("x foo x foo", @["l", "l", "*", "0"], @["d", "n"], "x "),
      ("x foo x foo", @["l", "l"], @["d", "*"], "foo x "),
    ]:
      let e = createEditorForRegisters(content)
      e.press(setup)

      e.press(keys)

      check e.state.registers.getNumberRegister(1).getContent == deleted
      check e.lines('2') == @["R1"]
      if '\n' notin deleted:
        check e.state.registers.getSmallDeleteRegister().getContent == deleted

  test "a delete over % into a register goes to 1 but not -":
    let e = createEditorForRegisters("(a b) c")

    e.press("\"", "a", "d", "%")

    check e.lines('a') == @["(a b)"]
    check e.lines('1') == @["(a b)"]
    check e.state.registers.getSmallDeleteRegister().isEmpty

  test "gn is no reason to use register 1":
    let e = createEditorForRegisters("x foo x foo")
    e.press("l", "l", "*", "0")

    e.press("d", "g", "n")

    check e.lines('-') == @["foo"]
    check e.lines('1') == @["R1"]

  test "adding to a register leaves all of it unnamed":
    for (keys, a, unnamed, one) in [
      (
        @["\"", "a", "y", "y", "j", "\"", "A", "y", "y"],
        @["one", "two"],
        @["one", "two"],
        "R1",
      ),
      (
        @["\"", "a", "y", "y", "j", "\"", "A", "d", "d"],
        @["one", "two"],
        @["one", "two"],
        "two",
      ),
      (@["\"", "a", "y", "w", "j", "\"", "A", "y", "w"], @["onetwo"], @["onetwo"], "R1"),
      (
        @["\"", "a", "y", "y", "j", "\"", "A", "y", "w"],
        @["one", "two"],
        @["one", "two"],
        "R1",
      ),
      (
        @["\"", "a", "y", "w", "j", "\"", "A", "y", "y"],
        @["one", "two"],
        @["one", "two"],
        "R1",
      ),
    ]:
      let e = createEditorForRegisters("one\ntwo\nthree")

      e.press(keys)

      check e.lines('a') == a
      check e.lines('"') == unnamed
      check e.state.registers.getNumberRegister(1).getContent.strip == one

  test "linewise text keeps its empty last lines when put":
    for (keys, cursor, expected) in [
      (@["3", "y", "y", "G", "p"], 0, @["foo", "", "", "bar", "", "foo", "", ""]),
      (@["2", "y", "y", "G", "p"], 1, @["foo", "", "", "bar", "", "", ""]),
      (@["3", "d", "d", "p"], 0, @["bar", "foo", "", "", ""]),
      (@["V", "j", "j", "y", "G", "p"], 0, @["foo", "", "", "bar", "", "foo", "", ""]),
      (
        @["\"", "a", "y", "y", "j", "\"", "A", "y", "y", "\"", "a", "p"],
        0,
        @["foo", "", "foo", "", "", "bar", ""],
      ),
    ]:
      let e = createEditorForRegisters("foo\n\n\nbar\n\n")
      e.activeWindow.cursor.line = cursor

      e.press(keys)

      check e.buffer == expected

  test "putting over a selection fills the registers as a delete does":
    let e = createEditorForRegisters("one\ntwo\nthree")
    e.press("y", "w", "v", "j", "p")

    check e.state.registers.getRegisterContent('1') == "one\nt"
    check not e.linewise('1')
    check e.state.registers.getRegisterContent('"') == "one\nt"

  test "P over a selection leaves the registers, as Vim's v_P":
    let e = createEditorForRegisters("one\ntwo\nthree")
    e.press("y", "w", "V", "j", "P")

    check e.buffer == @["one", "three"]
    check e.lines('"') == @["one"]
    check e.lines('1') == @["R1"]

  test "gP over a selection fills the registers as p does":
    let e = createEditorForRegisters("one\ntwo")
    e.press("j", "y", "w", "v", "l", "g", "P")

    check e.buffer == @["one", "twoo"]
    check e.lines('"') == @["tw"]
    check e.lines('-') == @["tw"]

  test "putting an empty register is Vim's E353":
    let e = createEditorForRegisters("one")

    discard e.handleKeyCombo(parseKeyCombo("\"").get)
    discard e.handleKeyCombo(parseKeyCombo("b").get)
    discard e.handleKeyCombo(parseKeyCombo("p").get)

    check e.buffer == @["one"]
    check e.state.statusMessage.contains("E353: Nothing in register b")

  test "lines put over a block go below it, as in Vim":
    let e = createEditorForRegisters("one\nabcd")
    e.press("y", "y", "j", "l", "C-v", "l", "p")

    check e.buffer == @["one", "ad", "one"]
    check e.activeWindow.cursor == BufferPosition(line: 2, column: 0)

  test "the cursor goes to the first non-blank of lines put over a selection":
    for (keys, lines, cursor) in [
      (
        @["v", "l", "p"],
        @["    foo", "a", "    foo", "d"],
        BufferPosition(line: 2, column: 4),
      ),
      (@["V", "p"], @["    foo", "    foo"], BufferPosition(line: 1, column: 4)),
    ]:
      let e = createEditorForRegisters("    foo\nabcd")
      e.press("y", "y", "j", "0", "l")

      e.press(keys)

      check e.buffer == lines
      check e.activeWindow.cursor == cursor

  test "P and gP put lines above a block, or below its first line at the line end":
    # Vim 9.2: P keeps the registers, gP does not; both put lines above the
    # block unless the block reached the end of its first line.
    for (content, column, keys, lines, cursor) in [
      ("one\nabcd", 1, @["C-v", "l", "P"], @["one", "one", "ad"], (1, 0)),
      (
        "one\nabcd\nefgh",
        1,
        @["C-v", "j", "l", "P"],
        @["one", "one", "ad", "eh"],
        (1, 0),
      ),
      ("one\nabcd\nx", 1, @["C-v", "l", "g", "P"], @["one", "one", "ad", "x"], (2, 0)),
      ("one\nabcd", 2, @["C-v", "l", "P"], @["one", "ab", "one"], (2, 0)),
      (
        "one\nabcd\nefgh",
        2,
        @["C-v", "j", "l", "P"],
        @["one", "ab", "one", "ef"],
        (2, 0),
      ),
      ("one\nab\nef", 0, @["C-v", "j", "l", "P"], @["one", "one", "", ""], (1, 0)),
    ]:
      let e = createEditorForRegisters(content)
      e.press("y", "y", "j", "0")
      for _ in 1 .. column:
        e.press("l")

      e.press(keys)

      check e.buffer == lines
      check e.activeWindow.cursor == BufferPosition(line: cursor[0], column: cursor[1])

  test "p and v_p make the text fit for the buffer alike":
    # Text yanked from a raw buffer can hold bytes that are not UTF-8; a
    # decoded buffer gets U+FFFD for them.
    for keys in [@["\"", "a", "p"], @["v", "\"", "a", "p"]]:
      let e = createEditorForRegisters("xy")
      check e.state.registers.setRegister('a', "a\xFFb", false).isOk

      e.press(keys)

      check e.buffer[0].contains("a\xEF\xBF\xBDb")

  test "p puts lines over a block below the line the cursor ended on":
    # Vim 9.2 puts them below b_visual.vi_end, which `k` or `o` can make the
    # top line of the block.
    for (setup, keys) in [
      (@["j", "j"], @["C-v", "k", "l", "p"]), (@["j"], @["C-v", "j", "l", "o", "p"])
    ]:
      let e = createEditorForRegisters("one\nabcd\nefgh\nijkl")
      e.press("y", "y")
      e.press(setup)
      e.press("l")

      e.press(keys)

      check e.buffer == @["one", "ad", "one", "eh", "ijkl"]
      check e.activeWindow.cursor == BufferPosition(line: 2, column: 0)

  test "^ and a put of lines land on the same first non-blank, as Vim's beginline":
    # Vim 9.2 skips spaces and tabs only, and stops on the last blank of an
    # all-blank line.
    for (content, column) in [("x\n   ", 2), ("x\n　foo", 0), ("x\n\t\tfoo", 2)]:
      let e = createEditorForRegisters(content)
      e.press("j", "^")
      check e.activeWindow.cursor.column == column

      e.press("y", "y", "k", "p")
      check e.activeWindow.cursor == BufferPosition(line: 1, column: column)

suite "handleKeyCombo - a count and the shape of a motion, as in Vim":
  # Expectations are Vim 9.2's.
  proc createEditorForCounts(content: string, line = 0, column = 0): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  proc at(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  test "a count goes to the count-th match of n, N, * and #":
    for (content, column, search, keys, cursor) in [
      ("x foo x foo x foo", 0, "foo", @["3", "n"], at(0, 14)),
      ("x foo x foo x foo", 14, "foo", @["2", "N"], at(0, 2)),
      ("foo x foo x foo", 0, "", @["2", "*"], at(0, 12)),
      ("foo x foo x foo", 0, "", @["3", "#"], at(0, 0)),
    ]:
      let e = createEditorForCounts(content, column = column)
      e.state.input.search.last.pattern = search

      e.press(keys)

      checkpoint($keys)
      check e.activeWindow.cursor == cursor

  test "_ goes count-1 lines down and takes whole lines":
    for (content, line, column, keys, lines, cursor, register) in [
      ("a\n  b\n  c\nd", 0, 0, @["3", "_"], @["a", "  b", "  c", "d"], at(2, 2), ""),
      ("a\n  b\n  c\nd", 0, 0, @["d", "3", "_"], @["d"], at(0, 0), "a\n  b\n  c\n"),
      # A yank leaves the cursor where it is.
      ("  foo bar\nx", 0, 6, @["y", "_"], @["  foo bar", "x"], at(0, 6), "  foo bar\n"),
      ("  foo bar\nx", 0, 6, @["d", "_"], @["x"], at(0, 0), "  foo bar\n"),
      ("foo\nx", 0, 1, @["c", "_", "X", "Escape"], @["X", "x"], at(0, 0), "foo\n"),
      # There is no line to go to from the last one.
      ("a\nb", 1, 0, @["2", "_"], @["a", "b"], at(1, 0), ""),
      ("a\nb", 1, 0, @["d", "2", "_"], @["a", "b"], at(1, 0), ""),
    ]:
      let e = createEditorForCounts(content, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register

  test "a count takes $, D and C to the end of a later line":
    for (line, column, keys, lines, cursor, register) in [
      (0, 0, @["2", "$"], @["abc", "def", "ghi"], at(1, 2), ""),
      (0, 0, @["9", "$"], @["abc", "def", "ghi"], at(2, 2), ""),
      (0, 1, @["d", "2", "$"], @["a", "ghi"], at(0, 0), "bc\ndef"),
      (0, 1, @["2", "D"], @["a", "ghi"], at(0, 0), "bc\ndef"),
      (0, 1, @["D"], @["a", "def", "ghi"], at(0, 0), "bc"),
      (0, 1, @["2", "C", "X", "Escape"], @["aX", "ghi"], at(0, 1), "bc\ndef"),
      # There is no line to go to from the last one.
      (2, 0, @["2", "$"], @["abc", "def", "ghi"], at(2, 0), ""),
      (2, 0, @["d", "2", "$"], @["abc", "def", "ghi"], at(2, 0), ""),
    ]:
      let e = createEditorForCounts("abc\ndef\nghi", line, column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register

  test "Y yanks lines as yy does":
    for (line, keys, lines, cursor, register) in [
      (0, @["Y"], @["abc", "def", "ghi"], at(0, 1), "abc\n"),
      (0, @["2", "Y"], @["abc", "def", "ghi"], at(0, 1), "abc\ndef\n"),
      (1, @["9", "Y"], @["abc", "def", "ghi"], at(1, 1), "def\nghi\n"),
      # There is no line to go to from the last one.
      (2, @["2", "Y"], @["abc", "def", "ghi"], at(2, 1), ""),
      # Not an operand: the waiting operator is cancelled.
      (0, @["d", "Y"], @["abc", "def", "ghi"], at(0, 1), ""),
      (0, @["y", "Y"], @["abc", "def", "ghi"], at(0, 1), ""),
    ]:
      let e = createEditorForCounts("abc\ndef\nghi", line, 1)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register
      check e.state.pendingInput.pendingOperator.isNone

  test "Y yanks into the selected register":
    let e = createEditorForCounts("abc\ndef")

    e.press("\"", "a", "Y", "j", "\"", "a", "p")

    check e.lines == @["abc", "def", "abc"]

  test "Visual Y yanks whole lines, a block stays a block":
    for (line, column, keys, cursor, register) in [
      (0, 0, @["v", "Y"], at(0, 0), "abc def\n"),
      (0, 1, @["v", "j", "Y"], at(0, 0), "abc def\nghi jkl\n"),
      (0, 6, @["v", "h", "Y"], at(0, 0), "abc def\n"),
      (1, 2, @["v", "k", "Y"], at(0, 2), "abc def\nghi jkl\n"),
      (1, 6, @["v", "k", "Y"], at(0, 6), "abc def\nghi jkl\n"),
      (1, 1, @["v", "Y"], at(1, 0), "ghi jkl\n"),
      (0, 1, @["V", "j", "Y"], at(0, 0), "abc def\nghi jkl\n"),
      (1, 2, @["V", "k", "Y"], at(0, 2), "abc def\nghi jkl\n"),
      (0, 1, @["V", "j", "y"], at(0, 0), "abc def\nghi jkl\n"),
      (1, 2, @["V", "k", "y"], at(0, 2), "abc def\nghi jkl\n"),
      (1, 1, @["V", "y"], at(1, 0), "ghi jkl\n"),
      (0, 1, @["C-v", "j", "l", "Y"], at(0, 1), "bc\nhi"),
      (0, 1, @["C-v", "j", "$", "Y"], at(0, 1), "bc def\nhi jkl"),
    ]:
      let e = createEditorForCounts("abc def\nghi jkl\nmno pqr", line, column)

      e.press(keys)

      checkpoint($keys)
      check e.state.mode == EditorMode.Normal
      check e.lines == @["abc def", "ghi jkl", "mno pqr"]
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register

  test "Visual Y goes to the selected register, and ignores a count":
    let e = createEditorForCounts("abc\ndef\nghi")

    e.press("v", "\"", "a", "Y", "\"", "a", "p")
    check e.lines == @["abc", "abc", "def", "ghi"]

    e.press("v", "2", "Y")
    check e.state.registers.getRegisterContent('"') == "abc\n"

  test "Visual Y yanks on a read-only buffer":
    let e = createEditorForCounts("abc\ndef")
    e.activeBuffer.readOnly = true

    e.press("v", "Y")

    check e.state.mode == EditorMode.Normal
    check e.state.registers.getRegisterContent('"') == "abc\n"

  test "Visual Y takes the whole of a closed fold":
    let e = createEditorForCounts("a\nb\nc\nd", 1)
    check e.activeBuffer.foldState.addFold(1, 2, collapsed = true)

    e.press("v", "Y")

    check e.state.registers.getRegisterContent('"') == "b\nc\n"

  test "j after Visual Y goes down from the first column":
    let e = createEditorForCounts("abc def\nghi jkl\nmno pqr", 0, 1)

    e.press("v", "j", "Y", "j")

    check e.activeWindow.cursor == at(1, 0)

  test "gv after Visual Y selects what was selected, character-wise":
    let e = createEditorForCounts("abc def\nghi jkl\nmno pqr", 0, 1)

    e.press("v", "j", "Y", "g", "v", "y")

    check e.state.registers.getRegisterContent('"') == "bc def\ngh"

  const VisopText = "abc def\nghij klm\nno\npqrstu vw\n  ind x\nlast"
  const VisopRest = @["no", "pqrstu vw", "  ind x", "last"]

  test "Visual D, X, C and R act on whole lines, as Vim measured by typing":
    let lines2 = "abc def\nghij klm\n"
    for (line, column, keys, lines, cursor, register) in [
      (0, 1, @["v", "j", "D"], VisopRest, at(0, 0), lines2),
      (0, 1, @["v", "j", "X"], VisopRest, at(0, 0), lines2),
      (0, 1, @["V", "j", "D"], VisopRest, at(0, 0), lines2),
      (0, 1, @["V", "j", "X"], VisopRest, at(0, 0), lines2),
      (0, 1, @["v", "j", "3", "D"], VisopRest, at(0, 0), lines2),
      (
        0,
        1,
        @["v", "j", "C", "x", "y", "z", "Esc"],
        @["xyz"] & VisopRest,
        at(0, 2),
        lines2,
      ),
      (
        0,
        1,
        @["v", "j", "R", "x", "y", "z", "Esc"],
        @["xyz"] & VisopRest,
        at(0, 2),
        lines2,
      ),
      (
        0,
        1,
        @["V", "j", "C", "x", "y", "z", "Esc"],
        @["xyz"] & VisopRest,
        at(0, 2),
        lines2,
      ),
      (
        0,
        1,
        @["V", "j", "R", "x", "y", "z", "Esc"],
        @["xyz"] & VisopRest,
        at(0, 2),
        lines2,
      ),
      # R takes the lines of a block too.
      (
        0,
        1,
        @["C-v", "j", "l", "R", "x", "y", "z", "Esc"],
        @["xyz"] & VisopRest,
        at(0, 2),
        lines2,
      ),
    ]:
      let e = createEditorForCounts(VisopText, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.state.mode == EditorMode.Normal
      check e.lines == lines
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register

  test "Visual Block D and C go to each line's end, X keeps the block":
    let tail = @["no", "pqrstu vw", "  ind x", "last"]
    for (line, column, keys, lines, cursor, register) in [
      (0, 1, @["C-v", "j", "l", "D"], @["a", "g"] & tail, at(0, 0), "bc def\nhij klm"),
      (0, 1, @["C-v", "j", "$", "D"], @["a", "g"] & tail, at(0, 0), "bc def\nhij klm"),
      (0, 1, @["C-v", "j", "l", "X"], @["a def", "gj klm"] & tail, at(0, 1), "bc\nhi"),
      (
        0,
        1,
        @["C-v", "j", "l", "C", "x", "y", "z", "Esc"],
        @["axyz", "gxyz"] & tail,
        at(0, 3),
        "bc def\nhij klm",
      ),
      (
        0,
        1,
        @["C-v", "j", "$", "C", "x", "y", "z", "Esc"],
        @["axyz", "gxyz"] & tail,
        at(0, 3),
        "bc def\nhij klm",
      ),
      # A line that ends before the block keeps its text, and C adds to it.
      (
        1,
        4,
        @["C-v", "j", "D"],
        @["abc def", "gh", "no"] & tail[1 .. ^1],
        at(1, 1),
        "ij klm\n",
      ),
      (
        1,
        4,
        @["C-v", "j", "C", "x", "y", "z", "Esc"],
        @["abc def", "ghxyz", "noxyz"] & tail[1 .. ^1],
        at(1, 4),
        "ij klm\n",
      ),
      (
        1,
        4,
        @["C-v", "j", "X"],
        @["abc def", "ghklm", "no"] & tail[1 .. ^1],
        at(1, 2),
        "ij \n",
      ),
    ]:
      let e = createEditorForCounts(VisopText, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.state.mode == EditorMode.Normal
      check e.lines == lines
      check e.activeWindow.cursor == cursor
      check e.state.registers.getRegisterContent('"') == register

  test "Visual D, X and C repeat with .":
    for (keys, lines, cursor) in [
      (@["v", "j", "D", "j", "."], @["no", "last"], at(1, 0)),
      (@["v", "j", "X", "j", "."], @["no", "last"], at(1, 0)),
      (
        @["v", "j", "C", "x", "y", "z", "Esc", "j", "."],
        @["xyz", "xyz", "  ind x", "last"],
        at(1, 2),
      ),
      (
        @["C-v", "j", "l", "D", "j", "."],
        @["a", "", "", "pqrstu vw", "  ind x", "last"],
        at(1, 0),
      ),
      (
        @["C-v", "j", "l", "C", "x", "y", "z", "Esc", "j", "j", "."],
        @["axyz", "gxyz", "nxyz", "pxyz", "  ind x", "last"],
        at(2, 3),
      ),
    ]:
      let e = createEditorForCounts(VisopText, 0, 1)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.activeWindow.cursor == cursor

  test "u after Visual D or C puts the cursor back":
    for (keys, cursor) in [
      (@["v", "j", "D", "u"], at(0, 0)),
      (@["C-v", "j", "l", "C", "x", "y", "z", "Esc", "u"], at(0, 1)),
    ]:
      let e = createEditorForCounts(VisopText, 0, 1)

      e.press(keys)

      checkpoint($keys)
      check e.lines == VisopText.split('\n')
      check e.activeWindow.cursor == cursor

  test "gv after Visual D, X or R selects what was selected":
    for (keys, register) in [
      (@["v", "j", "X", "u", "g", "v", "y"], "bc def\ngh"),
      (@["C-v", "j", "l", "R", "x", "y", "z", "Esc", "u", "g", "v", "y"], "bc\nhi"),
      # D took the block to the line ends, and so does gv.
      (@["C-v", "j", "l", "D", "u", "g", "v", "y"], "bc def\nhij klm"),
    ]:
      let e = createEditorForCounts(VisopText, 0, 1)

      e.press(keys)

      checkpoint($keys)
      check e.state.registers.getRegisterContent('"') == register

  test "Visual D and C leave a read-only buffer as it is":
    for key in ["D", "X", "C", "R"]:
      let e = createEditorForCounts(VisopText)
      e.activeBuffer.readOnly = true

      e.press("v", key)

      checkpoint(key)
      check e.state.mode == EditorMode.Normal
      check e.lines == VisopText.split('\n')

  test "gN puts the cursor at the start of the match":
    let e = createEditorForCounts("foo bar foo baz", column = 14)
    e.state.input.search.last.pattern = "baz"

    e.press("g", "N")

    check e.state.mode == EditorMode.Visual
    check e.state.visualSelection.start == at(0, 14)
    check e.activeWindow.cursor == at(0, 12)

    e.press("y", "g", "v")

    check e.state.visualSelection.start == at(0, 14)
    check e.activeWindow.cursor == at(0, 12)

  test "a count reaches the Visual h, j, k, l and $":
    for (content, line, column, keys, lines, register) in [
      ("a\nb\nc\nd\ne", 0, 0, @["V", "2", "j", "d"], @["d", "e"], "a\nb\nc\n"),
      ("a\nb\nc\nd\ne", 4, 0, @["V", "2", "k", "d"], @["a", "b"], "c\nd\ne\n"),
      ("a\nb\nc\nd\ne", 0, 0, @["V", "9", "j", "d"], @[""], "a\nb\nc\nd\ne\n"),
      ("abcdef", 0, 0, @["v", "3", "l", "y"], @["abcdef"], "abcd"),
      ("abcdef", 0, 5, @["v", "3", "h", "y"], @["abcdef"], "cdef"),
      ("abc\ndef\nghi", 0, 0, @["v", "2", "$", "d"], @["ghi"], "abc\ndef\n"),
      # There is no line to go to from the last one.
      ("abc\ndef\nghi", 2, 0, @["v", "2", "$", "d"], @["abc", "def", "hi"], "g"),
    ]:
      let e = createEditorForCounts(content, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == register

  test "the Visual j and k keep the column they aim for over a shorter line":
    for keys in [@["v", "j", "j", "y"], @["v", "2", "j", "y"]]:
      let e = createEditorForCounts("abcdef\nx\nabcdef", column = 4)

      e.press(keys)

      checkpoint($keys)
      check e.state.registers.getRegisterContent('"') == "ef\nx\nabcde"

    # The shorter line puts the cursor on its line break.
    let e = createEditorForCounts("abcdef\nx\nabcdef", column = 4)
    e.press("v", "j", "y")
    check e.state.registers.getRegisterContent('"') == "ef\nx\n"

  test "a closed fold counts as one line for a count, as Vim's cursor_down":
    const TenLines = "l0\nl1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9"
    for (line, keys, cursor) in [
      (0, @["3", "j"], at(7, 0)),
      (0, @["4", "$"], at(7, 1)),
      (0, @["3", "+"], at(7, 0)),
      (7, @["3", "k"], at(0, 0)),
      (7, @["2", "-"], at(1, 0)),
      (0, @["v", "3", "j"], at(7, 0)),
    ]:
      let e = createEditorForCounts(TenLines, line)
      check e.activeBuffer.foldState.addFold(1, 5)

      e.press(keys)

      checkpoint($keys)
      check e.activeWindow.cursor == cursor

    let e = createEditorForCounts(TenLines)
    check e.activeBuffer.foldState.addFold(1, 5)
    e.press("d", "3", "_")
    check e.lines == @["l7", "l8", "l9"]

  test "_, + and - that find no line keep the column vertical moves want":
    for (content, line, keys) in [
      ("abcdefghijk\nab", 0, @["j", "2", "_", "k"]),
      ("abcdefghijk\nab", 0, @["j", "2", "+", "k"]),
      ("ab\nabcdefghijk", 1, @["k", "2", "-", "j"]),
    ]:
      let e = createEditorForCounts(content, line, 10)

      e.press(keys)

      checkpoint($keys)
      check e.activeWindow.cursor.column == 10

suite "handleKeyCombo - gj and gk go over the rows of wrapped lines, as Vim's nv_screengo":
  # Expectations are Vim 9.2's, in a window `width` cells wide.
  proc createEditorForRows(
      content: string, width: int, line = 0, column = 0, wrap = true
  ): Editor =
    var config = newEditorConfig()
    config.standard.lineWrap = wrap
    config.standard.tabStop = 8
    result = newEditor(config)
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.windowManager.windows[0].viewport.width =
      width + viewportOffsetFor(buf, result.state)
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  proc at(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  # Rows of 10: the first line takes three, the third two whole ones.
  const
    First = "abcdefghijklmnopqrstuvwxy"
    Rows = First & "\nshort\n0123456789ABCDEFGHIJ\n\n"

  test "gj and gk move a row, onto the next line's rows, keeping the cell":
    for (line, column, keys, cursor) in [
      (0, 3, @["g", "j"], at(0, 13)),
      (0, 3, @["g", "j", "g", "j"], at(0, 23)),
      (0, 3, @["3", "g", "j"], at(1, 3)),
      (0, 3, @["5", "g", "j"], at(2, 13)),
      (1, 3, @["g", "k"], at(0, 23)),
      (2, 13, @["g", "k", "g", "k"], at(1, 3)),
      # A row too short ends on its last character, and the cell is kept
      (0, 8, @["g", "j", "g", "j"], at(0, 24)),
      (0, 8, @["g", "j", "g", "j", "g", "j"], at(1, 4)),
      (0, 8, @["g", "j", "g", "j", "g", "j", "g", "j"], at(2, 8)),
      # At the first or last row they fail, as far as they went
      (0, 3, @["g", "k"], at(0, 3)),
      (3, 0, @["g", "j"], at(3, 0)),
      (0, 3, @["7", "g", "j"], at(3, 0)),
      # After `$`, the last cell of each row
      (0, 0, @["$", "g", "k"], at(0, 19)),
      (0, 0, @["$", "g", "k", "g", "k"], at(0, 9)),
      (0, 0, @["$", "g", "j", "g", "j"], at(2, 9)),
      # j and k aim for the cell gj and gk leave, as Vim's curswant
      (0, 3, @["g", "j", "j"], at(1, 4)),
      (0, 3, @["g", "j", "j", "j"], at(2, 13)),
      (0, 3, @["g", "Down"], at(0, 13)),
      (0, 13, @["g", "Up"], at(0, 3)),
    ]:
      let e = createEditorForRows(Rows, 10, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "an operator takes the text up to where gj or gk land, short of it":
    for (column, keys, first, register, cursor) in [
      (3, @["d", "g", "j"], "abcnopqrstuvwxy", "defghijklm", at(0, 3)),
      (13, @["d", "g", "k"], "abcnopqrstuvwxy", "defghijklm", at(0, 3)),
      (3, @["d", "2", "g", "j"], "abcxy", "defghijklmnopqrstuvw", at(0, 3)),
      (3, @["d", "g", "j", "."], "abcxy", "nopqrstuvw", at(0, 3)),
      (3, @["c", "g", "j", "X", "Escape"], "abcXnopqrstuvwxy", "defghijklm", at(0, 3)),
      (13, @["y", "g", "k"], First, "defghijklm", at(0, 3)),
      # After `$` it takes the last character too
      (0, @["$", "d", "g", "k"], "abcdefghijklmnopqrs", "tuvwxy", at(0, 18)),
      (3, @["v", "g", "j", "d"], "abcopqrstuvwxy", "defghijklmn", at(0, 3)),
      (3, @["v", "$", "g", "k", "y"], First, "defghijklmnopqrst", at(0, 3)),
      # A count past the last row leaves the operator nothing, and the cursor
      # as far as gj went, aiming for its cell
      (3, @["d", "9", "g", "j"], First, "", at(3, 0)),
      (3, @["d", "9", "g", "j", "g", "k"], First, "", at(2, 13)),
    ]:
      let e = createEditorForRows(Rows, 10, 0, column)

      e.press(keys)

      checkpoint($keys)
      check e.lines[0] == first
      check e.state.registers.getRegisterContent('"') == register
      check e.cursor == cursor

  test "a row a wide character leaves short ends on its last character":
    # Rows of 9: あいうえ take 8 cells, and お goes on to the next row.
    for (content, line, column, keys, cursor) in [
      (
        "あいうえおかきくけこ\nabcdefghijklmnopqrstuvwxyz",
        1,
        8,
        @["g", "k"],
        at(0, 9),
      ),
      (
        "あいうえおかきくけこ\nabcdefghijklmnopqrstuvwxyz",
        1,
        8,
        @["g", "k", "g", "k"],
        at(0, 7),
      ),
      (
        "あいうえおかきくけこ\nabcdefghijklmnopqrstuvwxyz",
        0,
        3,
        @["g", "j"],
        at(0, 7),
      ),
      (
        "あいうえおかきくけこ\nabcdefghijklmnopqrstuvwxyz",
        1,
        0,
        @["$", "g", "k"],
        at(1, 17),
      ),
      # The cell past the short row is kept for the rows after it
      ("xxxxxxxxx\nあいうえお\nyyyyyyyyy", 0, 8, @["g", "j"], at(1, 3)),
      ("xxxxxxxxx\nあいうえお\nyyyyyyyyy", 0, 8, @["g", "j", "g", "j"], at(1, 4)),
      (
        "xxxxxxxxx\nあいうえお\nyyyyyyyyy",
        0,
        8,
        @["g", "j", "g", "j", "g", "j"],
        at(2, 8),
      ),
      ("xxxxxxxxx\nあいうえお\nyyyyyyyyy", 0, 8, @["g", "j", "j"], at(2, 8)),
    ]:
      let e = createEditorForRows(content, 9, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "the screen cell is kept with the column, as Vim keeps curswant":
    # お and あ go on to the next row past a cell left empty, which gj from the
    # end of the first line aims for. j and k, gv and Insert's Ctrl-o keep it.
    const
      Wide =
        "xxxxxxxxx\nあいうえお\naaaaaaaaあいうえおかきくけこ\n" &
        "z".repeat(27)
      Last = "1234567890\nabcdefghiあx\n" & "q".repeat(20)
    for (content, width, column, keys, cursor) in [
      (Wide, 9, 8, @["g", "j", "j", "g", "j"], at(2, 11)),
      (Wide, 9, 8, @["g", "j", "j", "k", "g", "j"], at(1, 4)),
      (Wide, 9, 8, @["i", "C-o", "g", "j", "C-o", "g", "j", "Escape"], at(1, 4)),
      (
        Wide,
        9,
        8,
        @["i", "C-o", "g", "j", "C-o", "j", "C-o", "g", "j", "Escape"],
        at(2, 10),
      ),
      (Last, 10, 9, @["v", "g", "j", "Escape", "g", "v", "g", "j", "Escape"], at(1, 10)),
    ]:
      let e = createEditorForRows(content, width, 0, column)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "a tab in the right half of the row gives way to the character before it":
    let content = "y".repeat(39) & "\n" & "x".repeat(25) & "\tzzz"
    for (keys, cursor) in [(@["g", "j"], at(1, 24)), (@["j"], at(1, 25))]:
      let e = createEditorForRows(content, 40, 0, 28)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "a closed fold is one row":
    for (line, column, keys, cursor) in [
      (0, 23, @["g", "j"], at(1, 3)),
      (0, 23, @["2", "g", "j"], at(3, 3)),
      (3, 3, @["g", "k"], at(1, 3)),
      (3, 3, @["g", "k", "g", "k"], at(0, 23)),
    ]:
      let e = createEditorForRows(
        "abcdefghijklmnopqrstuvwxy\nfold1\nfold2\n0123456789ABCDEFGHIJ", 10, line,
        column,
      )
      check e.activeBuffer.foldState.addFold(1, 2)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "from a closed fold they aim for where the cursor showed, as j and k":
    # Vim takes curswant from w_virtcol once a command has dropped it, and in a
    # closed fold w_virtcol is the window's left. A fold closed over the
    # cursor after that leaves the cell of its text. A typed search or `w`
    # opens the fold it lands in ('foldopen').
    for (line, column, keys, cursor) in [
      (1, 12, @["z", "o", "l", "z", "c", "g", "j"], at(3, 13)),
      (1, 12, @["z", "o", "l", "z", "c", "j"], at(3, 13)),
      (1, 12, @["z", "o", "l", "z", "c", "g", "k"], at(0, 13)),
      (0, 3, @["/", "t", "w", "o", "Enter", "g", "j"], at(3, 10)),
      (0, 3, @["/", "t", "w", "o", "Enter", "j"], at(3, 10)),
      (0, 18, @["w", "k"], at(0, 4)),
    ]:
      let e = createEditorForRows(
        "0123456789abcdefghij\n    fold line one that is long\nfold line two\n" &
          "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
        40,
        line,
        column,
      )
      check e.activeBuffer.foldState.addFold(1, 2)

      e.press(keys)

      checkpoint($keys)
      check e.cursor == cursor

  test "an operator onto a closed fold takes it to its last line's end, charwise":
    # Going down the fold is taken in, and only so far; going up it is not, as
    # Vim's do_pending_operator.
    for (line, column, keys, lines, register, cursor) in [
      (
        0,
        23,
        @["d", "g", "j"],
        @["abcdefghijklmnopqrstuvw", "0123456789ABCDEFGHIJ"],
        "xy\nfold1\nfold2",
        at(0, 22),
      ),
      (
        0,
        23,
        @["y", "g", "j"],
        @["abcdefghijklmnopqrstuvwxy", "fold1", "fold2", "0123456789ABCDEFGHIJ"],
        "xy\nfold1\nfold2",
        at(0, 23),
      ),
      (
        3,
        3,
        @["d", "g", "k"],
        @["abcdefghijklmnopqrstuvwxy", "fol3456789ABCDEFGHIJ"],
        "d1\nfold2\n012",
        at(1, 3),
      ),
    ]:
      let e = createEditorForRows(
        "abcdefghijklmnopqrstuvwxy\nfold1\nfold2\n0123456789ABCDEFGHIJ", 10, line,
        column,
      )
      check e.activeBuffer.foldState.addFold(1, 2)

      e.press(keys)

      checkpoint($keys)
      check e.lines == lines
      check e.state.registers.getRegisterContent('"') == register
      check e.state.registers.getRegister('"').kind == rkChars
      check e.cursor == cursor

  test "without wrap they are j and k":
    for (line, column, keys, first, cursor) in [
      (0, 3, @["g", "j"], First, at(1, 3)),
      (0, 23, @["g", "j", "g", "j"], First, at(2, 19)),
      (0, 3, @["d", "g", "j"], "0123456789ABCDEFGHIJ", at(0, 0)),
      (1, 3, @["d", "g", "k"], "0123456789ABCDEFGHIJ", at(0, 0)),
    ]:
      let e = createEditorForRows(Rows, 10, line, column, wrap = false)

      e.press(keys)

      checkpoint($keys)
      check e.lines[0] == first
      check e.cursor == cursor

suite "handleKeyCombo - Visual mode moves by Normal's motions, as in Vim":
  # Expectations are Vim 9.2's.
  proc createEditorForVisual(content: string, line = 0, column = 0): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc at(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  const Text = "foo(bar) baz\n  qux end  \nlast a"

  test "the motions Normal mode has extend the selection":
    for (line, column, keys, register) in [
      (0, 0, @["v", "f", ")", "y"], "foo(bar)"),
      (0, 0, @["v", "t", ")", "y"], "foo(bar"),
      (0, 0, @["v", "2", "f", "a", "y"], "foo(bar) ba"),
      (0, 0, @["v", "f", "a", ";", "y"], "foo(bar) ba"),
      (0, 0, @["v", "f", "a", ";", ",", "y"], "foo(ba"),
      (0, 3, @["v", "F", "f", "y"], "foo("),
      (0, 3, @["v", "%", "y"], "(bar)"),
      (1, 4, @["v", "g", "_", "y"], "x end"),
      (0, 3, @["v", "+", "y"], "(bar) baz\n  q"),
      (1, 4, @["v", "-", "y"], "foo(bar) baz\n  qux"),
      (0, 3, @["v", "n", "y"], "(ba"),
      (1, 4, @["v", "2", "n", "y"], "x end  \nlast a"),
      (0, 3, @["V", "2", "_", "y"], "foo(bar) baz\n  qux end  \n"),
    ]:
      let e = createEditorForVisual(Text, line, column)
      e.state.input.search.last.pattern = "a"

      e.press(keys)

      checkpoint($keys)
      check e.state.registers.getRegisterContent('"') == register

  test "the cursor rests on the line break, which the selection takes":
    for (line, column, keys, cursor, register) in [
      (0, 3, @["v", "9", "l"], at(0, 12), "(bar) baz\n"),
      (0, 0, @["v", "$"], at(0, 12), "foo(bar) baz\n"),
      (0, 0, @["v", "j", "$"], at(1, 11), "foo(bar) baz\n  qux end  \n"),
      (2, 2, @["v", "w", "w"], at(2, 6), "st a"),
    ]:
      let e = createEditorForVisual(Text, line, column)

      e.press(keys)

      checkpoint($keys)
      check e.state.mode == EditorMode.Visual
      check e.activeWindow.cursor == cursor
      e.press("y")
      check e.state.registers.getRegisterContent('"') == register

  test "Esc leaves the line break for the last character":
    let e = createEditorForVisual(Text)

    e.press("v", "$", "Escape")

    check e.state.mode == EditorMode.Normal
    check e.activeWindow.cursor == at(0, 11)

  test "the earlier visual-move-* names still run the motion":
    let e = createEditorForVisual(Text)
    let registry = e.keyRouter.registry
    for name in ["visual-move-end", "visual-move-word", "visual-move-down"]:
      check registry.commandRegistry.hasKey(name)
      check registry.commandRegistry[name].kind == ctMotion

  test "/ and ? extend the selection to the match, incsearch or not":
    for incsearch in [false, true]:
      for (content, start, keys, lines) in [
        ("abcdef", at(0, 0), @["v", "/", "d", "Enter", "d"], @["ef"]),
        ("abcdef", at(0, 4), @["v", "?", "b", "Enter", "d"], @["af"]),
        ("abc\ndef", at(0, 1), @["v", "/", "e", "Enter", "d"], @["af"]),
        ("abc\ndef", at(0, 1), @["v", "j", "?", "a", "Enter", "d"], @["c", "def"]),
        ("a\nb\nc\nd", at(0, 0), @["V", "/", "c", "Enter", "d"], @["d"]),
        ("a\nb\nc\nd", at(3, 0), @["V", "?", "b", "Enter", "d"], @["a"]),
        (
          "abcd\nabcd\nabcd",
          at(0, 0),
          @["C-v", "/", "c", "Enter", "j", "d"],
          @["d", "d", "abcd"],
        ),
        ("xcxcxc", at(0, 0), @["v", "2", "/", "c", "Enter", "d"], @["xc"]),
        ("abcdef", at(0, 1), @["v", "/", "d", "Enter", "o", "d"], @["aef"]),
        # One that finds nothing, or that is left, keeps the selection.
        ("abcdef", at(0, 0), @["v", "/", "z", "Enter", "d"], @["bcdef"]),
        ("abcdef", at(0, 0), @["v", "/", "c", "Escape", "d"], @["bcdef"]),
      ]:
        let e = createEditorForVisual(content, start.line, start.column)
        e.state.input.search.incsearch = incsearch

        e.press(keys)

        checkpoint($incsearch & " " & content.escape & " " & $keys)
        check e.lines == lines
        check e.state.mode == EditorMode.Normal

  test "a search in Visual mode is the last search and a jump":
    let e = createEditorForVisual("abcdef")

    e.press("v", "/", "d", "Enter")

    check e.state.mode == EditorMode.Visual
    check e.activeWindow.cursor == at(0, 3)
    check e.state.input.search.last.pattern == "d"
    check e.state.jumpList.list.len == 1

suite "handleKeyCombo - the :s preview covers the lines :s runs on, as Vim's incsearch":
  proc createEditorForPreview(content: string, line: int): Editor =
    result = createTestEditorWithBuffer(content)
    result.cursor = BufferPosition(line: line, column: 0)

  proc typeKeys(e: Editor, text: string) =
    for c in text:
      check e.handleKeyCombo(parseKeyCombo($c).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  test "without a range only the cursor line is previewed":
    let e = createEditorForPreview("foo\nfoo\nfoo", 1)

    e.typeKeys(":s/foo/bar")

    check e.lines == @["foo", "bar", "foo"]
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "% previews every line":
    let e = createEditorForPreview("foo\nfoo\nfoo", 1)

    e.typeKeys(":%s/foo/bar")

    check e.lines == @["bar", "bar", "bar"]

  test "an address range previews only its lines":
    let e = createEditorForPreview("foo\nfoo\nfoo\nfoo", 0)

    e.typeKeys(":2,3s/foo/bar")

    check e.lines == @["foo", "bar", "bar", "foo"]
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "the cursor goes to the first match in the range, not above it":
    let e = createEditorForPreview("foo\nx\nfoo", 2)

    e.typeKeys(":s/foo")

    check e.cursor == BufferPosition(line: 2, column: 0)

  test "no match in the range leaves the cursor where it was":
    let e = createEditorForPreview("foo\nx", 1)

    e.typeKeys(":s/foo/bar")

    check e.lines == @["foo", "x"]
    check e.cursor == BufferPosition(line: 1, column: 0)

  test "the preview expands & in the replacement":
    let e = createEditorForPreview("foo", 0)

    e.typeKeys(":s/o/[&]")

    check e.lines == @["f[o]o"]

  test "a range :s would refuse previews nothing":
    let e = createEditorForPreview("foo\nfoo", 0)

    e.typeKeys(":9s/foo/bar")

    check e.lines == @["foo", "foo"]
    check e.cursor == BufferPosition(line: 0, column: 0)

  test "a relative range counts from the cursor before the preview moved it":
    let e = createEditorForPreview("foo\nx\nfoo\nfoo", 1)

    e.typeKeys(":.,+2s/foo/bar")

    check e.lines == @["foo", "x", "bar", "bar"]

  test "a flag typed after the replacement updates the preview":
    let e = createEditorForPreview("foo foo", 0)

    e.typeKeys(":s/foo/bar/")
    check e.lines == @["bar foo"]
    e.typeKeys("g")

    check e.lines == @["bar bar"]

  test "Enter substitutes what the preview showed":
    let e = createEditorForPreview("foo\nfoo\nfoo", 0)

    e.typeKeys(":2s/foo/bar")
    let previewed = e.lines
    check e.handleKeyCombo(parseKeyCombo("Enter").get)

    check e.lines == previewed
    check e.lines == @["foo", "bar", "foo"]

  test "Enter substitutes what a relative-range preview showed":
    let e = createEditorForPreview("foo\nx\nfoo\nfoo", 1)

    e.typeKeys(":.,+2s/foo/bar")
    let previewed = e.lines
    check previewed == @["foo", "x", "bar", "bar"]
    check e.handleKeyCombo(parseKeyCombo("Enter").get)

    check e.lines == previewed

suite "handleKeyCombo - a key that beeps or errs stops the register or mapping it came from, as Vim's beep_flush and emsg":
  # Expectations are Vim 9.2's, with the keys typed.
  proc createEditorForBeep(
      content: string, line = 0, column = 0, smooth = true, incsearch = true
  ): Editor =
    var config = newEditorConfig()
    config.standard.autoIndent = false
    config.standard.autoDeleteParen = false
    config.smoothScroll.enable = smooth
    config.standard.incrementalSearch = incsearch
    result = newEditor(config)
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc keys(s: string): seq[string] =
    ## One key per character, "\r" as Enter, "\e" as Escape and "\x0f" as
    ## Ctrl-o.
    for c in s:
      result.add(
        case c
        of '\r':
          "Enter"
        of '\e':
          "Escape"
        of '\x0f':
          "C-o"
        else:
          $c
      )

  proc setRegister(e: Editor, name: char, keys: openArray[string]) =
    var stored: seq[string]
    for key in keys:
      stored.add keyComboToString(parseKeyCombo(key).get)
    e.state.pendingInput.macroState.registers[name] = stored

  proc press(e: Editor, keys: openArray[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  proc at(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  const
    Abc = "a\nb\nc"
    Commas = "a,b\nc\nd,e"

  test "a motion that fails drops the rest of the register and its count":
    let mark = keys("A!") & "Escape"
    for (content, start, register, typed, expected, cursor) in [
      (Abc, at(0, 0), mark & "j", keys("10@a"), @["a!", "b!", "c!"], at(2, 1)),
      (Abc, at(2, 0), mark & "k", keys("10@a"), @["a!", "b!", "c!"], at(0, 1)),
      # The keys typed after it still run.
      (Abc, at(0, 0), mark & "j", keys("10@ax"), @["a!", "b!", "c"], at(2, 0)),
      (Abc, at(0, 0), keys("3jx"), keys("@a"), @["a", "b", ""], at(2, 0)),
      (Abc, at(0, 0), keys("xgj"), keys("5@a"), @["", "", ""], at(2, 0)),
      (Abc, at(2, 0), keys("2$x"), keys("@a"), @["a", "b", "c"], at(2, 0)),
      (Abc, at(0, 0), @["x", "Down"], keys("5@a"), @["", "", ""], at(2, 0)),
      (Commas, at(0, 0), keys("0f,r;j"), keys("5@a"), @["a;b", "c", "d,e"], at(1, 0)),
      (Commas, at(0, 0), keys("$T,r;j"), keys("5@a"), @["a,;", "c", "d,e"], at(1, 0)),
      ("a,b,c", at(0, 0), keys("3f,x"), keys("@a"), @["a,b,c"], at(0, 0)),
      ("abc", at(0, 0), keys(";x"), keys("@a"), @["abc"], at(0, 0)),
      ("foo bar", at(0, 0), keys("rXw"), keys("5@a"), @["Xoo XaX"], at(0, 6)),
      ("foo bar", at(0, 0), keys("3Ex"), keys("@a"), @["foo bar"], at(0, 6)),
      ("foo bar", at(0, 0), keys("3Wx"), keys("@a"), @["foo ba"], at(0, 5)),
      ("a\n\nb", at(0, 0), keys("}x"), keys("5@a"), @["a", "", ""], at(2, 0)),
      ("abc", at(0, 0), keys("%x"), keys("@a"), @["abc"], at(0, 0)),
      # h and l fail only where they cannot move at all.
      ("abc", at(0, 0), keys("lx"), keys("5@a"), @["ac"], at(0, 1)),
      ("abc", at(0, 2), keys("hx"), keys("5@a"), @["c"], at(0, 0)),
      ("abc", at(0, 1), keys("3lx"), keys("@a"), @["ab"], at(0, 1)),
      ("abc", at(0, 0), @["Left", "x"], keys("@a"), @["abc"], at(0, 0)),
      ("\na", at(0, 0), keys("lj"), keys("@a"), @["", "a"], at(0, 0)),
    ]:
      let e = createEditorForBeep(content, start.line, start.column)
      e.setRegister('a', register)

      e.press(typed)

      checkpoint(content & " " & $register & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "an operator whose motion fails stops it, one that acts over nothing does not":
    for (content, start, register, expected, cursor) in [
      (Abc, at(2, 0), keys("djx"), @["a", "b", "c"], at(2, 0)),
      (Abc, at(0, 0), keys("dkx"), @["a", "b", "c"], at(0, 0)),
      (Abc, at(2, 0), keys("2ddx"), @["a", "b", "c"], at(2, 0)),
      (Abc, at(2, 0), keys("dgjx"), @["a", "b", "c"], at(2, 0)),
      (Abc, at(2, 0), keys("yjx"), @["a", "b", "c"], at(2, 0)),
      ("abc", at(0, 0), keys("dfzx"), @["abc"], at(0, 0)),
      ("abc", at(0, 0), keys("d;x"), @["abc"], at(0, 0)),
      # As Vim's nv_left and nv_wordcmd, these do not fail with an operator.
      ("abc", at(0, 0), keys("dhx"), @["bc"], at(0, 0)),
      ("abc", at(0, 0), keys("chX") & "Escape", @["Xabc"], at(0, 0)),
      ("foo bar", at(0, 0), keys("d3Ex"), @[""], at(0, 0)),
      ("foo bar", at(0, 6), keys("dwiX") & "Escape", @["foo bXa"], at(0, 5)),
    ]:
      let e = createEditorForBeep(content, start.line, start.column)
      e.setRegister('a', register)

      e.press(keys("@a"))

      checkpoint(content & " " & $register)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "a word object that runs out of words stops it, in Visual mode too":
    for (content, start, register, expected, mode) in [
      ("foo bar", at(0, 0), keys("d3awx"), @["foo bar"], EditorMode.Normal),
      ("foo bar", at(0, 0), keys("c3awX"), @["foo bar"], EditorMode.Normal),
      ("foo   ", at(0, 4), keys("dawx"), @["foo   "], EditorMode.Normal),
      ("foo bar", at(0, 0), keys("v3awd"), @["foo bar"], EditorMode.Visual),
      # On the blanks iw finds them, so the rest runs
      ("foo   ", at(0, 4), keys("diwx"), @["fo"], EditorMode.Normal),
    ]:
      let e = createEditorForBeep(content, start.line, start.column)
      e.setRegister('a', register)

      e.press(keys("@a"))

      checkpoint(content & " " & $register)
      check e.lines == expected
      check e.state.mode == mode

  test "the registers it runs in stop with it, a recursive one included":
    let recursive = createEditorForBeep("ab\ncd\nef")
    recursive.setRegister('a', keys("xj@a"))
    recursive.press(keys("@a"))
    check recursive.lines == @["b", "d", "f"]
    check recursive.activeWindow.cursor == at(2, 0)

    let nested = createEditorForBeep(Abc)
    nested.setRegister('a', keys("j"))
    nested.setRegister('b', keys("x@ax"))
    nested.press(keys("3@b"))
    check nested.lines == @["", "", ""]
    check nested.activeWindow.cursor == at(2, 0)

  test "Visual mode stays, without the operator after the motion":
    for (start, register, mode) in [
      (at(2, 0), keys("vjd"), EditorMode.Visual),
      (at(0, 0), keys("Vkd"), EditorMode.VisualLine),
    ]:
      let e = createEditorForBeep(Abc, start.line, start.column)
      e.setRegister('a', register)

      e.press(keys("@a"))

      checkpoint($register)
      check e.lines == @["a", "b", "c"]
      check e.state.mode == mode

  test "Insert resumes after a Ctrl-o command that beeps, the rest dropped":
    let e = createEditorForBeep(Abc, 2, 0)
    e.setRegister('a', @["i", "C-o", "j", "X", "Escape", "x"])

    e.press(keys("@a"))

    check e.lines == @["a", "b", "c"]
    check e.state.mode == EditorMode.Insert

  test "a key that cannot move in Insert mode does not stop it":
    let e = createEditorForBeep(Abc)
    e.setRegister('a', @["i", "Up", "X", "Escape", "x"])

    e.press(keys("@a"))

    check e.lines == @["a", "b", "c"]
    check e.state.mode == EditorMode.Normal

  test "a mapping's right-hand side stops, the typed keys after it do not":
    let stops = createEditorForBeep(Abc, 2, 0)
    check stops.executeCommandOverlay(":nnoremap Q jxx") == roContinue
    stops.press(keys("Q"))
    check stops.lines == @["a", "b", "c"]

    let typed = createEditorForBeep(Abc)
    check typed.executeCommandOverlay(":nnoremap Q jx") == roContinue
    typed.press(keys("QQQQ"))
    check typed.lines == @["a", "", ""]
    check typed.activeWindow.cursor == at(2, 0)

  test "x with nothing to delete does not stop it, and . repeats it":
    for (content, start, typed, expected, cursor) in [
      ("\na", at(0, 0), keys("@a"), @["", "a"], at(1, 0)),
      ("abc\n\nabc", at(0, 0), keys("rXjxj."), @["Xbc", "", "bc"], at(2, 0)),
      ("abc\nabc", at(0, 0), keys("rZXj$."), @["Zbc", "ac"], at(1, 1)),
      ("\nabcdef", at(0, 0), keys("3xj."), @["", "def"], at(1, 0)),
      # The register keeps what was deleted before.
      ("ab\n\n", at(0, 0), keys("xjxP"), @["b", "a"], at(1, 0)),
    ]:
      let e = createEditorForBeep(content, start.line, start.column)
      e.setRegister('a', keys("xj"))

      e.press(typed)

      checkpoint(content & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "x and X short of characters: . repeats the typed count, as Vim's `5dl`":
    for (content, start, typed, expected, cursor) in [
      ("abc\nabcdefgh", at(0, 0), keys("5xj0."), @["", "fgh"], at(1, 0)),
      ("abc\nabcdefgh", at(0, 0), keys("$5Xj$."), @["c", "abh"], at(1, 2)),
    ]:
      let e = createEditorForBeep(content, start.line, start.column)

      e.press(typed)

      checkpoint(content & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "l onto the line break in Visual mode, as Vim's past_line, does not stop it":
    for (content, expected) in [("abc\ndef", @["abdef"]), ("abc", @["ab"])]:
      let e = createEditorForBeep(content, 0, 2)
      e.setRegister('a', keys("vld"))

      e.press(keys("@a"))

      checkpoint(content)
      check e.lines == expected
      check e.state.mode == EditorMode.Normal

  test "l after Ctrl-o at the line end stops it, Insert resuming at the end":
    let e = createEditorForBeep("abc")
    e.setRegister('a', @["A", "C-o", "l", "X", "Escape"])

    e.press(keys("@aY"))

    check e.lines == @["abcY"]
    check e.state.mode == EditorMode.Insert

  test "r short of characters stops it, changing nothing, as Vim's nv_replace":
    for (content, register, typed, expected, cursor) in [
      (
        "abc\nabcdef\nabcdef",
        keys("5rxj"),
        keys("3@a"),
        @["abc", "abcdef", "abcdef"],
        at(0, 0),
      ),
      ("\nabc", keys("rxjx"), keys("@a"), @["", "abc"], at(0, 0)),
      # `.` repeats `3rx`, which stops on a shorter line; `2.` fits it.
      ("abcd\nab\nabc", keys(".jx"), keys("3rxj0@a"), @["xxxd", "ab", "abc"], at(1, 0)),
      ("abcd\nab", keys(""), keys("3rxj02."), @["xxxd", "xx"], at(1, 1)),
    ]:
      let e = createEditorForBeep(content)
      e.setRegister('a', register)

      e.press(typed)

      checkpoint(content & " " & $register & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "a page scroll that moves neither the window nor the cursor stops it, as Vim's pagescroll":
    let mark = keys("A!") & "Escape"
    for smooth in [true, false]:
      for (start, register, typed, expected, cursor) in [
        (at(1, 0), @["C-b", "x"], keys("@a"), @["a", "b", "c"], at(1, 0)),
        (at(1, 0), @["PageUp", "x"], keys("@a"), @["a", "b", "c"], at(1, 0)),
        (at(0, 0), @["C-u", "x"], keys("@a"), @["a", "b", "c"], at(0, 0)),
        (at(2, 0), @["C-d", "x"], keys("@a"), @["a", "b", "c"], at(2, 0)),
        # The first one moves; a smooth one stops with the last line at the
        # bottom, and the next moves nothing either.
        (at(0, 0), @["C-f"] & mark, keys("5@a"), @["a", "b", "c!"], at(2, 1)),
        (at(0, 0), @["C-d"] & mark, keys("5@a"), @["a", "b", "c!"], at(2, 1)),
        (at(0, 0), @["C-f", "x"], keys("@a"), @["a", "b", ""], at(2, 0)),
        (at(0, 0), @["C-u", "x"], keys("@ax"), @["", "b", "c"], at(0, 0)),
        # From Insert and Replace mode too: Vim's pagescroll beeps for them.
        (
          at(1, 0),
          @["i", "PageUp", "X", "Escape", "x"],
          keys("@a"),
          @["a", "b", "c"],
          at(1, 0),
        ),
        (
          at(1, 0),
          @["R", "PageUp", "X", "Escape", "x"],
          keys("@a"),
          @["a", "b", "c"],
          at(1, 0),
        ),
      ]:
        let e = createEditorForBeep(Abc, start.line, start.column, smooth)
        e.setRegister('a', register)

        e.press(typed)

        checkpoint($smooth & " " & $register & " " & $typed)
        check e.lines == expected
        check e.activeWindow.cursor == cursor

  test "a key that runs nothing stops it, as Vim's clearopbeep, but not Escape or Ctrl-C":
    for (register, typed, expected) in [
      (@["F5", "x"], keys("@a"), @["a", "b", "c"]),
      (@["3", "F5", "x"], keys("@a"), @["a", "b", "c"]),
      (@["d", "F5", "x"], keys("@a"), @["a", "b", "c"]),
      (@["\"", "b", "F5", "x"], keys("@a"), @["a", "b", "c"]),
      (keys("gZx"), keys("@a"), @["a", "b", "c"]),
      (@["F5", "x"], keys("@ax"), @["", "b", "c"]),
      # Vim's nv_esc
      (@["Escape", "x"], keys("@a"), @["", "b", "c"]),
      (@["3", "Escape", "x"], keys("@a"), @["", "b", "c"]),
      (@["d", "Escape", "x"], keys("@a"), @["", "b", "c"]),
      (@["C-c", "x"], keys("@a"), @["", "b", "c"]),
    ]:
      let e = createEditorForBeep(Abc)
      e.setRegister('a', register)

      e.press(typed)

      checkpoint($register & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == at(0, 0)

  test "an operator over a command it cannot act over stops it, as Vim's checkclearop":
    for (content, register, typed, expected, cursor) in [
      ("abc", keys("dxiZ") & "Escape", keys("@a"), @["abc"], at(0, 0)),
      ("abc", keys("dIx"), keys("@a"), @["abc"], at(0, 0)),
      ("abc", keys("d\"ax"), keys("@a"), @["abc"], at(0, 0)),
      ("abc", keys("drxx"), keys("@a"), @["abc"], at(0, 0)),
      (Abc, keys("xjdx"), keys("3@a"), @["", "b", "c"], at(1, 0)),
      # Typed keys run on.
      ("abc", @[], keys("dxx"), @["bc"], at(0, 0)),
      ("abc", @[], keys("d\"aX") & "Escape", @["aXbc"], at(0, 1)),
    ]:
      let e = createEditorForBeep(content)
      e.setRegister('a', register)

      e.press(typed)

      checkpoint(content & " " & $register & " " & $typed)
      check e.lines == expected
      check e.activeWindow.cursor == cursor

  test "a mapping's right-hand side stops at a key that runs nothing, not at Escape":
    for (rhs, expected) in [
      ("F5 x", @["a", "b", "c"]),
      ("d x x", @["a", "b", "c"]),
      ("Escape x", @["", "b", "c"]),
    ]:
      let e = createEditorForBeep(Abc)
      check e.executeCommandOverlay(":nnoremap Q " & rhs) == roContinue

      e.press(keys("Q"))

      checkpoint(rhs)
      check e.lines == expected

  test "Ctrl-o past the oldest jump stops it, as Vim's movemark":
    let e = createEditorForBeep("abc\ndef")
    e.setRegister('a', @["C-o", "C-o", "x"])

    e.press(keys("G@a"))

    check e.lines == @["abc", "def"]
    check e.activeWindow.cursor == at(0, 0)

  test "a jump from the newest entry after Ctrl-o starts Ctrl-o over, as Vim's setpcmark":
    # gg starts from where the newest entry is, so it adds none, yet leaves
    # the list as any jump does.
    let e = createEditorForBeep("abc\ndef\nghi")
    e.setRegister('a', @["C-o", "x"])

    e.press(@["G", "C-o"] & keys("jjgg@a"))

    check e.lines == @["abc", "def", "hi"]
    check e.activeWindow.cursor == at(2, 0)

  # A search that finds nothing is an error, which Vim's emsg flushes as
  # beep_flush does.
  test "a search that finds nothing drops the rest of the register, incsearch or not":
    for incsearch in [false, true]:
      for (content, start, register, typed, expected, cursor) in [
        ("abc", at(0, 0), "/zzz\rx", "@a", @["abc"], at(0, 0)),
        ("abc", at(0, 2), "?zzz\rx", "@a", @["abc"], at(0, 2)),
        ("abc\nabc", at(0, 0), "/b\rx", "10@a", @["ac", "ac"], at(1, 1)),
        ("abc\nabc", at(1, 2), "?b\rx", "10@a", @["ac", "ac"], at(0, 1)),
        # The keys typed after it still run.
        ("abc", at(0, 0), "/zzz\rx", "@ax", @["bc"], at(0, 0)),
        # One that finds its match goes on.
        ("abc", at(0, 0), "/c\rx", "@a", @["ab"], at(0, 1)),
      ]:
        let e =
          createEditorForBeep(content, start.line, start.column, incsearch = incsearch)
        e.setRegister('a', keys(register))

        e.press(keys(typed))

        checkpoint(
          $incsearch & " " & content.escape & " " & register.escape & " " & typed
        )
        check e.lines == expected
        check e.activeWindow.cursor == cursor
        check e.state.mode == EditorMode.Normal

  test "an empty search stops it when the pattern it repeats finds nothing, or there is none":
    for (typed, register, message) in [
      ("@a", "/\rx", "E35: No previous regular expression"),
      ("@a", "?\rx", "E35: No previous regular expression"),
      ("/zzz\r@a", "/\rx", "Pattern not found: zzz"),
      ("/zzz\r@a", "?\rx", "Pattern not found: zzz"),
    ]:
      let e = createEditorForBeep("abc")
      e.setRegister('a', keys(register))

      e.press(keys(typed))

      checkpoint(typed.escape & " " & register.escape)
      check e.lines == @["abc"]
      check e.state.statusMessage == message

  test "the registers a search that finds nothing runs in stop with it":
    let e = createEditorForBeep("abc")
    e.setRegister('a', keys("@bx"))
    e.setRegister('b', keys("/zzz\r"))

    e.press(keys("@a"))

    check e.lines == @["abc"]

  test "Insert resumes after a Ctrl-o search that finds nothing, the rest dropped":
    let e = createEditorForBeep("abc")
    e.setRegister('a', keys("i\x0f/zzz\rx\e"))

    e.press(keys("@a"))

    check e.lines == @["abc"]
    check e.state.mode == EditorMode.Insert

  test "a search an operator or Visual mode waits for stops it when it finds nothing":
    for incsearch in [false, true]:
      for (register, lines, mode) in [
        ("d/zzz\rx", @["abc"], EditorMode.Normal),
        ("v/zzz\rd", @["abc"], EditorMode.Visual),
        ("i\x0fd/zzz\rx\e", @["abc"], EditorMode.Insert),
        # One that acts over nothing goes on.
        ("d/a\rx", @["bc"], EditorMode.Normal),
      ]:
        let e = createEditorForBeep("abc", incsearch = incsearch)
        e.setRegister('a', keys(register))

        e.press(keys("@a"))

        checkpoint($incsearch & " " & register.escape)
        check e.lines == lines
        check e.state.mode == mode

    let e = createEditorForBeep("ab\nab\nab")
    e.setRegister('a', keys("d/b\rj0"))
    e.press(keys("10@a"))
    check e.lines == @["b", "b", "b"]

  test "a mapping's right-hand side stops at a search that finds nothing, the typed keys after it do not":
    let e = createEditorForBeep("abc")
    check e.executeCommandOverlay(":nnoremap Q / z z z Enter x") == roContinue

    e.press(keys("Q"))
    check e.lines == @["abc"]

    e.press(keys("Qx"))
    check e.lines == @["bc"]

suite "The :map commands read a : command name on the right as keys, as Vim":
  proc createEditor(content: string, column = 0): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(content)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: 0, column: column)

  proc pressQ(e: Editor) =
    check e.handleKeyCombo(parseKeyCombo("Q").get)

  proc lines(e: Editor): seq[string] =
    for i in 0 ..< e.activeBuffer.len:
      result.add e.activeBuffer.getLine(i)

  test "w moves by a word":
    let e = createEditor("foo bar")
    check e.executeCommandOverlay(":nnoremap Q w") == roContinue

    e.pressQ()

    check e.activeWindow.cursor == BufferPosition(line: 0, column: 4)
    check e.lines == @["foo bar"]

  test "x deletes a character and does not quit":
    let e = createEditor("foo bar")
    check e.executeCommandOverlay(":nnoremap Q x") == roContinue

    e.pressQ()

    check e.lines == @["oo bar"]

  test "keys after a : command name are keys too":
    let e = createEditor("foo bar", 4)
    check e.executeCommandOverlay(":nnoremap Q bd w") == roContinue

    e.pressQ()

    check e.lines == @["bar"]

  test "typing the : command runs it":
    let e = createEditor("foo bar")
    check e.executeCommandOverlay(":nnoremap Q :s/a/b/ Enter") == roContinue

    e.pressQ()

    check e.lines == @["foo bbr"]
    check e.state.mode == EditorMode.Normal

suite "n and N go the way the last search went":
  # The way /, ?, *, # and their kin went, as Vim keeps it with the pattern
  # (spats[0].off.dir). Expected positions are measured in Vim 9.2.
  const Foos = "foo 0\nfoo 1\nfoo 2\nfoo 3\nfoo 4"

  proc createEditorForSearch(line, column: int): Editor =
    result = newEditor(newEditorConfig())
    result.state.registers = initRegisters()
    let buf = newTextBuffer(Foos)
    result.windowManager.windows[0].setTab(buf)
    result.windowManager.windows[0].viewport =
      ViewPort(x: 0, y: 0, width: 80, height: 24, topLine: 0, leftCell: 0)
    result.motionController.bindToWindow(result.activeWindow)
    result.state.mode = EditorMode.Normal
    result.activeWindow.cursor = BufferPosition(line: line, column: column)

  proc typeKeys(e: Editor, keys: string) =
    ## `keys` one by one, "\r" as Enter, "\e" as Escape and "\x0f" as Ctrl-o.
    for c in keys:
      let key =
        case c
        of '\r':
          "Enter"
        of '\e':
          "Escape"
        of '\x0f':
          "C-o"
        else:
          $c
      discard e.handleKeyCombo(parseKeyCombo(key).get)

  proc at(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  test "a count before / or ? goes to that match, incsearch or not":
    for incsearch in [false, true]:
      for (keys, expected) in [
        ("2/foo\r", at(2, 0)),
        ("3?foo\r", at(2, 0)),
        ("9/foo\r", at(4, 0)),
        ("/foo\r2/\r", at(3, 0)),
      ]:
        let e = createEditorForSearch(0, 0)
        e.state.input.search.incsearch = incsearch

        e.typeKeys(keys)

        checkpoint($incsearch & " " & keys.escape)
        check e.activeWindow.cursor == expected

  test "each step lands where Vim's does":
    for (start, steps, expected) in [
      (
        at(2, 2),
        @["?foo\r", "n", "N", "2n", "3N"],
        @[at(2, 0), at(1, 0), at(2, 0), at(0, 0), at(3, 0)],
      ),
      (at(2, 2), @["#", "n", "N", "2n"], @[at(1, 0), at(0, 0), at(1, 0), at(4, 0)]),
      (at(2, 2), @["g#", "n", "N"], @[at(1, 0), at(0, 0), at(1, 0)]),
      (at(0, 2), @["?foo\r", "n"], @[at(0, 0), at(4, 0)]),
      # * and / turn it forward again.
      (at(2, 2), @["?foo\r", "*", "n"], @[at(2, 0), at(3, 0), at(4, 0)]),
      (at(2, 2), @["#", "/\r", "n"], @[at(1, 0), at(2, 0), at(3, 0)]),
      # An empty ? turns the last search backward.
      (at(2, 2), @["/foo\r", "?\r", "n"], @[at(3, 0), at(2, 0), at(1, 0)]),
      # N goes the other way without turning it.
      (at(2, 2), @["?foo\r", "N", "?\r"], @[at(2, 0), at(3, 0), at(2, 0)]),
      # A cancelled search keeps the way the last one went.
      (at(2, 2), @["?foo\r", "/bar\e", "n"], @[at(2, 0), at(2, 0), at(1, 0)]),
      (at(2, 2), @["?foo\r", "A\x0fn\e"], @[at(2, 0), at(2, 0)]),
    ]:
      let e = createEditorForSearch(start.line, start.column)
      var landed: seq[BufferPosition]
      for step in steps:
        e.typeKeys(step)
        landed.add e.activeWindow.cursor
      checkpoint($steps)
      check landed == expected

  test "an operator or Visual takes up to the match the way n goes":
    block:
      let e = createEditorForSearch(2, 2)
      e.typeKeys("?foo\rlyn")
      check e.state.registers.getRegisterContent('"') == "f"
      check e.activeWindow.cursor == at(2, 0)
    block:
      let e = createEditorForSearch(2, 2)
      e.typeKeys("#ldn")
      check e.activeBuffer.getLine(1) == "oo 1"
    block:
      let e = createEditorForSearch(2, 2)
      e.typeKeys("?foo\rvny")
      check e.state.registers.getRegisterContent('"') == "foo 1\nf"
      check e.activeWindow.cursor == at(1, 0)

  test "a search that finds nothing still sets the way":
    let e = createEditorForSearch(2, 2)
    e.typeKeys("?foo\r/zzz\r")
    check e.state.input.search.last == SearchSpec(pattern: "zzz", direction: Forward)

  test "an n that finds nothing records no jump":
    let e = createEditorForSearch(2, 2)
    e.typeKeys("/zzz\rn")
    check e.state.jumpList.list.len == 0

  test "n and gn with no previous search report E35":
    for keys in ["n", "N", "gn", "dgn"]:
      let e = createEditorForSearch(2, 2)
      e.typeKeys(keys)
      checkpoint(keys)
      check e.state.statusMessage == "E35: No previous regular expression"

suite "handleKeyCombo - leaving a Config window ends its key input":
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  proc configBeside(): tuple[e: Editor, config: ConfigModeState] =
    ## Focus on a Config window, with a Normal window beside it.
    let e = createTestEditorWithBuffer("line0\nline1")
    let configState = newConfigModeState(e.config)
    require e.enterViewerMode(
      EditorMode.Config,
      ModeState(kind: mskConfig, config: configState),
      newTextBuffer(""),
      vpVSplit,
    ).isOk
    (e, configState)

  proc selectFirst(state: ConfigModeState, kind: ConfigValueKind) =
    for i, item in state.items:
      if item.kind == kind:
        state.selectedIndex = i
        return
    require false

  for second in ["w", "p", "l"]:
    test "Ctrl-w " & second & " discards an edit":
      let (e, configState) = configBeside()
      configState.selectFirst(cvkInt)
      e.press("Enter")
      require configState.isEditing()

      e.press("C-w", second)

      check e.state.mode != EditorMode.Config
      check not configState.isEditing()

    test "Ctrl-w " & second & " closes the enum popup":
      let (e, configState) = configBeside()
      configState.selectFirst(cvkEnum)
      e.press("Enter")
      require configState.isEnumPopupOpen()

      e.press("C-w", second)

      check e.state.mode != EditorMode.Config
      check not configState.isEnumPopupOpen()

  test "a g typed before leaving does not finish gg after coming back":
    let (e, configState) = configBeside()
    configState.selectedIndex = configState.items.high
    e.press("g", "C-w", "w", "C-w", "w")
    require e.state.mode == EditorMode.Config

    e.press("g")

    check configState.selectedIndex == configState.items.high

  for keys in [@["C-w", "="], @["C-w", "Esc"]]:
    test "a g before " & keys.join(" ") & " does not finish gg":
      let (e, configState) = configBeside()
      configState.selectedIndex = configState.items.high

      e.press("g")
      e.press(keys)
      e.press("g")

      check e.state.mode == EditorMode.Config
      check configState.selectedIndex == configState.items.high

    test "an Escape before " & keys.join(" ") & " is not the first of a double Escape":
      let (e, _) = configBeside()
      e.state.input.search.hlsearch = true
      e.state.input.search.hlsearchTempDisabled = false

      e.press("Esc")
      e.press(keys)
      e.press("Esc")

      check not e.state.input.search.hlsearchTempDisabled

  test "a Ctrl-w that stays in the window keeps the edit":
    let (e, configState) = configBeside()
    configState.selectFirst(cvkInt)
    e.press("Enter")

    e.press("C-w", "=")

    check configState.isEditing()

  test "leaving reports the discarded edit":
    let (e, configState) = configBeside()
    configState.selectFirst(cvkInt)
    e.press("Enter")

    e.press("C-w", "w")

    check e.state.statusMessage == "Left the Config window; the edit was cancelled"

  test "leaving without an edit reports nothing":
    let (e, _) = configBeside()
    e.state.statusMessage = ""

    e.press("C-w", "w")

    check e.state.statusMessage == ""

  test "an Escape before leaving is not the first of a double Escape":
    let (e, _) = configBeside()
    e.state.input.search.hlsearch = true
    e.press("Esc", "C-w", "w", "C-w", "w")
    require e.state.mode == EditorMode.Config
    e.state.input.search.hlsearchTempDisabled = false

    e.press("Esc")

    check not e.state.input.search.hlsearchTempDisabled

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
      EditorMode.Help,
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
      EditorMode.Config,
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

suite "Keys a terminal sends as the same bytes in mappings":
  proc run(maps: openArray[(string, string)], key: KeyCombo): string =
    let e = createTestEditorWithBuffer("one")
    for (lhs, rhs) in maps:
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Normal, lhs, rhs, noremap = false
      ).len == 0
    check e.handleKeyCombo(key)
    e.activeBuffer.getLine(0)

  test "a typed Tab runs the mapping of C-i":
    check run({"C-i": "i X Escape"}, KeyCombo(isSpecial: true, special: skTab)) == "Xone"

  test "a recursive mapping finds the mapping under either name":
    for (lhs, rhs) in {"C-i": "Tab", "Tab": "C-i", "C-m": "Enter", "C-w": "C-S-w"}:
      checkpoint lhs
      check run({lhs: "i X Escape", "Q": rhs}, parseKeyCombo("Q").get) == "Xone"

  test "a frontend's own form of the key finds it too":
    for key in [
      KeyCombo(isSpecial: false, char: "W", modifiers: {kmCtrl}),
      KeyCombo(isSpecial: false, char: "w", modifiers: {kmCtrl, kmShift}),
    ]:
      check run({"C-w": "i X Escape"}, key) == "Xone"

suite "A long replay looks for a typed Ctrl-C where it is":
  type Looks = ref object
    found: Breakcheck ## What the look `at` finds.
    at: int ## 0 for none.
    looks, finishes, draws: int
    finishedAt: int ## The looks there had been at the last finish.

  proc createLookingEditor(
      content: string, at: int, found = bcInterrupt, sliceMs = 0
  ): (Editor, Looks) =
    let e = createTestEditorWithBuffer(content)
    e.state.registers = initRegisters()
    e.keyRouter.breakcheckSliceMs = sliceMs
    let looks = Looks(found: found, at: at)

    proc render(): bool {.closure, gcsafe, raises: [].} =
      inc looks.draws
      true

    proc breakcheck(): Breakcheck {.closure, gcsafe, raises: [].} =
      inc looks.looks
      if looks.looks == looks.at: looks.found else: bcNone

    proc finish() {.closure, gcsafe, raises: [].} =
      inc looks.finishes
      looks.finishedAt = looks.looks

    e.blockingWait =
      BlockingWait(render: render, breakcheck: breakcheck, finish: finish)
    (e, looks)

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "a short replay looks for nothing":
    let (e, looks) = createLookingEditor("abcdef", 1, sliceMs = 3_600_000)
    e.state.pendingInput.macroState.registers['a'] = @["x", "x"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "cdef"
    check looks.looks == 0
    check looks.finishes == 0

  test "a Ctrl-C stops a replay that never ends":
    # Vim 9.2 with `@a = x@a`: it runs on the empty line until a Ctrl-C.
    let (e, looks) = createLookingEditor("abcdef", 100)
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 100
    # The input taken meanwhile goes back once the last look is over.
    check looks.finishedAt == looks.looks
    check e.activeBuffer.getLine(0) == ""
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.state.mode == EditorMode.Normal

  test "the Ctrl-C is no mapping's":
    # Vim 9.2 with `inoremap <C-c> <Esc>` or `<Nop>`: a Ctrl-C typed while
    # busy stops the replay all the same (:help map_CTRL-C).
    let (e, _) = createLookingEditor("abcdef", 1)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "C-c", "i", asKeys = true
    ).len == 0
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check e.state.mode == EditorMode.Normal

  test "nor is it a command a mapping binds":
    for (mode, keys) in {
      EditorMode.Normal: @["x", "@", "a"],
      EditorMode.Insert: @["i"] & "x".repeat(50).mapIt($it),
      EditorMode.Visual: @["v"] & "l".repeat(50).mapIt($it),
    }:
      let (e, _) = createLookingEditor("a".repeat(80) & "\nsecond", 5)
      check e.keyBindingRegistry.addRuntimeMapping(mode, "C-c", "delete-line").len == 0
      e.state.pendingInput.macroState.registers['a'] = keys

      e.press("@", "a")

      check e.keyRouter.typeahead.len == 0
      check e.state.mode == EditorMode.Normal
      check e.activeBuffer.len == 2

      # Typed while nothing runs, it is the mapping's again.
      if mode == EditorMode.Normal:
        e.press("C-c")
        check e.activeBuffer.len == 1

  test "a count's repeats record the Ctrl-C itself, whenever it comes":
    # They go through Vim's stuff buffer, so no mapping or register is left.
    for at in 1 .. 6:
      let (e, looks) = createLookingEditor("", 0)
      e.press("q", "b", "5", "0", "i", "x")
      looks.at = looks.looks + at

      e.press("Escape")

      check e.keyRouter.typeahead.len == 0
      check e.state.pendingInput.macroState.recording.get.keys ==
        @["5", "0", "i", "x", "<Escape>", "<C-c>"]

  test "a replay in Insert stops at an <Esc>":
    # Vim 9.2 with `@a = 'i' . repeat('x', 3000000)` and a Ctrl-C while it
    # runs: Insert ends with an ESC, which `@.` keeps.
    let (e, _) = createLookingEditor("", 5)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["i"] & "x".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check e.state.mode == EditorMode.Normal
    check e.activeBuffer.getLine(0).len in 1 .. 49
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  test "a replay on the command line leaves it at an <Esc>":
    # Vim 9.2 with `@a = ':let g:x = 1' . repeat(' ', 3000000)`: the line is
    # left, not run.
    let (e, _) = createLookingEditor("abc", 5)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "d"] & " ".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.keyRouter.typeahead.len == 0
    check not e.state.hasOverlay
    check e.activeBuffer.getLine(0) == "abc"
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  test "a replay on the rename line cancels it at the Ctrl-C itself":
    # Vim 9.2's input(): `^C` is recorded, where `:` gets an ESC. A replayed
    # ESC would run the rename.
    let (e, _) = createLookingEditor("abc", 5)
    e.press("q", "b")
    e.state.enterRenameOverlay("abc", 0, 0)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Command, "Q", "z".repeat(20).mapIt($it).join(" "), asKeys = true
    ).len == 0

    e.press("Q")

    check e.keyRouter.typeahead.len == 0
    check not e.state.hasOverlay
    check e.state.statusMessage == "Rename cancelled"
    check e.state.pendingInput.macroState.recording.get.keys == @["Q", "<C-c>"]

  test "a replay in Normal stops at the Ctrl-C itself":
    let (e, _) = createLookingEditor("abcdef", 3)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<C-c>"]

  test "with no finish to give the input back, nothing is looked for":
    let (e, looks) = createLookingEditor("abcdef", 1)
    e.blockingWait.finish = nil
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 0
    check e.keyRouter.typeahead.len == 0

  test "nothing is drawn meanwhile":
    # A frame moves viewports and list cursors, which keys read: drawn in the
    # middle, it would make a replay depend on how fast it runs.
    let (e, looks) = createLookingEditor("abcdef", 30)
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 30
    check looks.draws == 0

  test "a deadly signal ends the replay with no Ctrl-C":
    let (e, looks) = createLookingEditor("abcdef", 3, found = bcLeave)
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check looks.looks == 3
    check looks.finishedAt == 3
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a"]

  test "keys let go before a scroll stop at a Ctrl-C too":
    # `x` runs between the expansions, so no E223 ends them, and the last `a`
    # is held again each time. Letting go of it once takes no slice.
    let (e, looks) = createLookingEditor("", 2, sliceMs = 20)
    for (lhs, rhs) in {"a": "i b Escape a", "a b": "G"}:
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Normal, lhs, rhs, noremap = false
      ).len == 0
    e.press("a")
    check e.keyRouter.isHoldingKeys

    discard e.handleScrollInput(ScrollInput(deltaPhysicalRows: 1))

    check looks.looks == 2
    check e.keyRouter.typeahead.len == 0
    check not e.keyRouter.isHoldingKeys

  test "a scroll does nothing once the keys before it are stopped":
    for found in [Breakcheck.bcNone, bcInterrupt, bcLeave]:
      let (e, _) = createLookingEditor("x\n".repeat(200), 2, found)
      for (lhs, rhs) in {"a": "j j j j", "a z": "G"}:
        check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, lhs, rhs).len ==
          0
      e.press("a")
      check e.keyRouter.isHoldingKeys

      let outcome = e.handleScrollInput(ScrollInput(deltaPhysicalRows: 3))

      check outcome.handled == (found == Breakcheck.bcNone)
      check e.keyRouter.typeahead.len == 0

  test "the Ctrl-C drops the shell commands the replay queued":
    let (e, _) = createLookingEditor("abc", 40)
    e.state.pending.add PendingAsyncOp(kind: paoShellCommand, command: "before")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.mapIt(it.command) == @["before"]
    check e.state.statusMessage.startsWith("Interrupted: ")
    check e.state.statusMessage.endsWith(" not run")

  test "the Ctrl-C tells of one command not run, and of none otherwise":
    for (first, message) in {
      @[":", "!", "d", "<Enter>"]: "Interrupted: 1 queued command not run",
      @["l"]: "Type :qa and press <Enter> to exit",
    }:
      let (e, _) = createLookingEditor("a".repeat(80), 20)
      e.state.pendingInput.macroState.registers['a'] = first & newSeqWith(50, "l")

      e.press("@", "a")

      check e.state.pending.len == 0
      check e.state.statusMessage == message

  test "a Ctrl-C after any key leaves Visual, an operand wait too":
    for keys in [@["f", "a"], @["g", "e"], @["i", "w"]]:
      for at in 3 .. 8:
        # From the middle, so that no motion fails and ends the replay.
        let (e, looks) = createLookingEditor("a ".repeat(40), 0)
        e.press("4", "0", "l")
        looks.at = looks.looks + at
        e.state.pendingInput.macroState.registers['a'] = @["v"] & cycle(keys, 20)

        e.press("@", "a")

        check looks.looks == looks.at
        check e.state.mode == EditorMode.Normal
        check not e.state.pendingInput.isActive(e.keyRouter.registry)
        check e.keyRouter.typeahead.len == 0

  test "a Ctrl-C in an operand wait does not resume Insert":
    for at in 3 .. 8:
      let (e, looks) = createLookingEditor("c".repeat(80), at)
      e.state.pendingInput.macroState.registers['a'] =
        @["i", "<C-o>", "f"] & newSeqWith(20, "c")

      e.press("@", "a")

      check looks.looks == at
      check e.state.mode == EditorMode.Normal
      check e.state.insertResume == irNone
      check not e.state.pendingInput.isActive(e.keyRouter.registry)

  test "a Ctrl-C in the middle of an Insert mapping's keys leaves Insert":
    for at in 2 .. 7:
      let (e, looks) = createLookingEditor("", at)
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Insert, "z z", "delete-line"
      ).len == 0
      e.press("q", "b")
      e.state.pendingInput.macroState.registers['a'] = @["i"] & newSeqWith(21, "z")

      e.press("@", "a")

      check looks.looks == at
      check e.state.mode == EditorMode.Normal
      check e.keyRouter.typeahead.len == 0

  test "a deadly signal drops them too":
    let (e, _) = createLookingEditor("abc", 40, found = bcLeave)
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 0

  test "the Ctrl-C drops a queued run's work dir":
    let (e, _) = createLookingEditor("abc", 1)
    let workDir = createTempDir("moe-test-", "-run")
    defer:
      removeDir(workDir)
    let look = e.blockingWait.breakcheck
    e.blockingWait.breakcheck = proc(): Breakcheck {.closure, gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        e.state.pending.add PendingAsyncOp(
          kind: paoQuickRun, quickRun: (BackgroundProcessCommand(), "", workDir)
        )
        look()
    e.state.pendingInput.macroState.registers['a'] = @["x", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 0
    check not dirExists(workDir)

  test "the Ctrl-C closes a picker, from a wait for a key too":
    for keys in [@["f", "o"], @["C-r"], @["C-q"]]:
      let (e, looks) = createLookingEditor("abc", 0)
      e.press(":", "p", "i", "c", "k", "e", "r", " ", "b", "u", "f", "f", "e", "r", "s")
      e.press("Enter")
      check e.state.isPickerOverlay
      looks.at = looks.looks + keys.len + 1
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Command,
        "Q",
        (keys & "z".repeat(20).mapIt($it)).join(" "),
        asKeys = true,
      ).len == 0

      e.press("Q")

      check not e.state.hasOverlay
      check e.keyRouter.typeahead.len == 0

  test "the Ctrl-C leaves the lines that wait for a register":
    for prompt in [":", "/"]:
      # The register expands, the prompt opens, `<C-r>` waits.
      let (e, _) = createLookingEditor("abc", 4)
      e.state.pendingInput.macroState.registers['a'] =
        @[prompt, "<C-r>"] & "z".repeat(20).mapIt($it)

      e.press("@", "a")

      check not e.state.hasOverlay
      check e.keyRouter.typeahead.len == 0

  test "nor do the lines that wait for a literal key take it as one":
    # Vim 9.2 leaves the line too, but for a look right at the wait, which types
    # the `^[` it records there and leaves the line open.
    for prompt in [":", "/"]:
      let (e, _) = createLookingEditor("abc", 4)
      e.press("q", "b")
      e.state.pendingInput.macroState.registers['a'] =
        @[prompt, "<C-v>"] & "z".repeat(20).mapIt($it)

      e.press("@", "a")

      check not e.state.hasOverlay
      check e.state.input.line.wait == pwNone
      check e.keyRouter.typeahead.len == 0
      check e.state.pendingInput.macroState.recording.get.keys == @[
        "@", "a", "<Escape>"
      ]

  test "messages a replay in Insert left up do not use the Ctrl-C up":
    let (e, _) = createLookingEditor("", 0)
    let look = e.blockingWait.breakcheck
    var listed = false
    e.blockingWait.breakcheck = proc(): Breakcheck {.closure, gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        discard look()
        if e.state.mode == EditorMode.Insert and e.state.ui.tempMessages.len > 0:
          listed = true
          bcInterrupt
        else:
          bcNone
    e.press("q", "b")
    e.state.pendingInput.macroState.registers['a'] =
      @["i", "<C-o>", ":"] & "registers".mapIt($it) & @["<Enter>"] &
      "x".repeat(20).mapIt($it)

    e.press("@", "a")

    check listed
    check e.state.mode == EditorMode.Normal
    check e.state.ui.tempMessages.len == 0
    check e.activeBuffer.getLine(0) == ""
    check e.state.pendingInput.macroState.recording.get.keys == @["@", "a", "<Escape>"]

  when not defined(moe.embedded):
    proc withStuckTerminal(e: Editor, body: proc(term: TerminalState)) =
      ## Run `body` in a terminal window whose child reads nothing.
      var fds: array[2, cint]
      require pipe(fds) == 0
      discard fcntl(fds[1], F_SETFL, O_NONBLOCK)
      defer:
        discard close(fds[0])
        discard close(fds[1])
      var filler = "z".repeat(4096)
      while write(fds[1], addr filler[0], filler.len) > 0:
        discard
      while write(fds[1], addr filler[0], 1) > 0:
        discard

      let term = TerminalState(
        pty: PtyHandle(masterFd: fds[1], childPid: Pid(999999), closed: false),
        grid: newTerminalGrid(80, 24),
        exitCode: none(int),
        waitingForCtrlN: false,
        needsBufferRefresh: false,
      )
      e.terminalStates[e.activeWindow.buffer.id] = term
      term.text = e.activeWindow.buffer
      e.activeWindow.modeState = ModeState(kind: mskTerminal, terminal: term)
      e.activeWindow.mode = EditorMode.Terminal
      check e.keyBindingRegistry.addRuntimeMapping(
        EditorMode.Terminal, "g", "l s Enter g", noremap = false
      ).len == 0
      body(term)

    test "a Ctrl-C drops the keys a replay sent a terminal that has not read them":
      let (e, looks) = createLookingEditor("", 50)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          e.press("a", "g")

          check looks.looks == 50
          var left = ""
          for chunk in term.pty.writeQueue.items:
            left.add chunk.data
          # The typed `a` stays.
          check left == "a\x03"
      )

    test "a Ctrl-C between a replayed Ctrl-\\ and its Ctrl-N sends no Ctrl-\\":
      # Wherever in the round the Ctrl-C comes.
      for at in 20 .. 31:
        let (e, _) = createLookingEditor("", at)
        e.withStuckTerminal(
          proc(term: TerminalState) =
            check e.keyBindingRegistry.addRuntimeMapping(
              EditorMode.Terminal, "t", "l s C-\\ C-n i t", noremap = false
            ).len == 0
            e.press("t")

            check not term.waitingForCtrlN
            for chunk in term.pty.writeQueue.items:
              check '\x1c' notin chunk.data
        )

    test "a typed Ctrl-\\ reaches the terminal once, before what the next key runs":
      # `Q` is a mapping's, `x` the terminal's own.
      for (key, sent) in [("Q", "\x1cls"), ("x", "\x1cx")]:
        let (e, _) = createLookingEditor("", 0)
        e.withStuckTerminal(
          proc(term: TerminalState) =
            check e.keyBindingRegistry.addRuntimeMapping(
              EditorMode.Terminal, "Q", "l s", asKeys = true
            ).len == 0
            e.press("C-\\")
            check term.waitingForCtrlN
            e.press(key)

            check not term.waitingForCtrlN
            var left = ""
            for chunk in term.pty.writeQueue.items:
              left.add chunk.data
            check left == sent
        )

    test "a replay into a terminal that is gone says so":
      let (e, _) = createLookingEditor("", 0)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          term.pty.writeFailed = true

          e.press("g")

          check e.state.statusMessage == "Terminal is no longer reachable"
          check e.keyRouter.typeahead.len == 0
      )

    test "a replay stops once a terminal takes no more of its keys":
      let (e, looks) = createLookingEditor("", 0)
      e.withStuckTerminal(
        proc(term: TerminalState) =
          check term.pty.queueWrite("z".repeat(maxPtyReplayedBytes - 10), wcReplayed).isOk

          e.press("g")

          check looks.looks < 50
          check "not reading" in e.state.statusMessage
          check e.keyRouter.typeahead.len == 0
          check term.pty.replayedBytes == maxPtyReplayedBytes
          # A typed key still gets through.
          e.press("a")
          check term.pty.essentialBytes == 1
      )

  test "a replay in Replace stops in Normal":
    let (e, _) = createLookingEditor("abcdefghij", 5)
    e.state.pendingInput.macroState.registers['a'] = @["R"] & "x".repeat(50).mapIt($it)

    e.press("@", "a")

    check e.state.mode == EditorMode.Normal
    check e.keyRouter.typeahead.len == 0

suite "Replays have no depth limit but Vim's 'maxmapdepth'":
  proc createEditorForDepth(content: string, interruptible = true): Editor =
    result = createTestEditorWithBuffer(content)
    result.state.registers = initRegisters()
    if interruptible:
      # A Ctrl-C could stop them, though none comes.
      result.blockingWait.breakcheck = proc(): Breakcheck {.
          closure, gcsafe, raises: []
      .} =
        bcNone
      result.blockingWait.finish = proc() {.closure, gcsafe, raises: [].} =
        discard

  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      check e.handleKeyCombo(parseKeyCombo(key).get)

  test "work queued before a single mapping does not stop it":
    let e = createEditorForDepth("abc")
    e.state.pending =
      newSeqWith(UninterruptibleReplayDepth, PendingAsyncOp(kind: paoBackground))
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "d d").len == 0

    e.press("Q")

    check e.activeBuffer.getLine(0) == ""
    check "Replay queues" notin e.state.statusMessage

  test "work queued before a repeat does not stop it":
    let e = createEditorForDepth("abc")
    e.press("i", "x", "Escape")
    e.state.pending =
      newSeqWith(UninterruptibleReplayDepth, PendingAsyncOp(kind: paoBackground))

    e.press(".")

    check e.activeBuffer.getLine(0) == "xxabc"
    check "Replay queues" notin e.state.statusMessage

  test "only commands queued by the replay count toward the cap":
    let e = createEditorForDepth("abc")
    e.state.pending = newSeqWith(5, PendingAsyncOp(kind: paoBackground))
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 5 + UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a macro that runs itself goes on until a key fails":
    # Vim 9.2 with `@a = l@a` on a line of 300 characters: the cursor ends on
    # the last one.
    let e = createEditorForDepth("x".repeat(300))
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == 299
    check e.state.pendingInput.macroState.playbackDepth == 0
    check e.keyRouter.typeahead.len == 0

  test "a recursive macro reaches every line":
    # Vim 9.2 with `@a = Ax<Esc>j@a` on 150 lines: all 150 end in x.
    var lines: seq[string]
    for i in 1 .. 150:
      lines.add $i
    let e = createEditorForDepth(lines.join("\n"))
    e.state.pendingInput.macroState.registers['a'] =
      @["A", "x", "<Escape>", "j", "@", "a"]

    e.press("@", "a")

    for i in 0 ..< 150:
      check e.activeBuffer.getLine(i) == $(i + 1) & "x"

  test "a mapping that runs a key each time it expands goes on":
    # Vim 9.2 with `nmap g lg` on a line of 300 characters: `0g` ends on the
    # last one, as `l` runs before each expansion.
    let e = createEditorForDepth("x".repeat(300))
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l g", noremap = false
    ).len == 0

    e.press("g")

    check e.activeWindow.cursor.column == 299
    check "recursive" notin e.state.statusMessage
    check e.keyRouter.mapExpandDepth == 0

  test "mappings that expand with no key run end at 'maxmapdepth'":
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "Q", "W", noremap = false
    ).len == 0
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "W", "Q", noremap = false
    ).len == 0

    e.press("Q")

    check e.state.statusMessage == "recursive mapping (max " & $MaxMapDepth & ")"
    check e.keyRouter.mapExpandDepth == 0
    check e.keyRouter.typeahead.len == 0

  test "typed keys mapped to <Nop> add up to 'maxmapdepth' until a key runs":
    # Vim 9.2 with `nnoremap Q <Nop>`: the 1000th Q in a row gives E223, 600
    # of them, an `l` and 600 more do not.
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(EditorMode.Normal, "Q", "<Nop>").len ==
      0

    for _ in 1 ..< MaxMapDepth:
      e.press("Q")
    check "recursive" notin e.state.statusMessage
    e.press("l")
    check e.keyRouter.mapExpandDepth == 0

    for _ in 1 ..< MaxMapDepth:
      e.press("Q")
    check "recursive" notin e.state.statusMessage
    e.press("Q")
    check e.state.statusMessage == "recursive mapping (max " & $MaxMapDepth & ")"
    check e.keyRouter.mapExpandDepth == 0

  test "with no Ctrl-C to stop it, a macro stops 100 deep":
    let e = createEditorForDepth("x".repeat(300), interruptible = false)
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == UninterruptibleReplayDepth
    check e.state.statusMessage ==
      "Replay recursion limit exceeded (max " & $UninterruptibleReplayDepth & ")"
    check e.keyRouter.typeahead.len == 0
    check e.state.pendingInput.macroState.playbackDepth == 0

  test "a host that reads input only for waits keeps the depth limit":
    let e = createEditorForDepth("x".repeat(300), interruptible = false)
    e.blockingWait.interrupted = proc(): bool {.closure, gcsafe, raises: [].} =
      false
    e.state.pendingInput.macroState.registers['a'] = @["l", "@", "a"]

    e.press("@", "a")

    check e.activeWindow.cursor.column == UninterruptibleReplayDepth
    check e.keyRouter.typeahead.len == 0

  test "with no Ctrl-C to stop it, a mapping stops at 'maxmapdepth'":
    let e = createEditorForDepth("x".repeat(MaxMapDepth + 200), interruptible = false)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l g", noremap = false
    ).len == 0

    e.press("g")

    check e.activeWindow.cursor.column == MaxMapDepth
    check e.keyRouter.typeahead.len == 0

  test "with no Ctrl-C to stop it, a typed key the limit stops is recorded":
    # Vim records typed keys as it reads them, whatever comes of them.
    let e = createEditorForDepth("abc", interruptible = false)
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", "l", noremap = false
    ).len == 0
    e.press("q", "b")
    e.state.pendingInput.macroState.playbackDepth = MaxMapDepth

    e.press("g")

    check e.activeWindow.cursor.column == 0
    check e.state.pendingInput.macroState.recording.get.keys == @["g"]

  test "with no Ctrl-C to stop it, a repeat 100 deep types nothing":
    let e = createEditorForDepth("abc", interruptible = false)
    e.press("i", "x", "Escape")
    e.state.pendingInput.macroState.playbackDepth = UninterruptibleReplayDepth

    e.press(".")

    check e.activeBuffer.getLine(0) == "xabc"
    check e.state.mode == EditorMode.Normal
    check e.state.statusMessage ==
      "Replay recursion limit exceeded (max " & $UninterruptibleReplayDepth & ")"

  test "a count's repeats the limit stops still leave Insert":
    let e = createEditorForDepth("")
    e.state.pendingInput.macroState.registers['a'] =
      @["3", "i", "x", "<Escape>"] & @[":", "!", "d", "<Enter>"] &
      @[":", "!", "e", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.statusMessage == "Replay queues too many commands"
    check e.state.mode == EditorMode.Normal
    check e.keyRouter.typeahead.len == 0

  test "a macro that runs itself sends no more than 100 LSP requests":
    privateAccess(LspIntegration)
    privateAccess(LspService)
    let e = createEditorForDepth("")
    # `l` fails at the end of the line, which ends it if the limit does not.
    let line = "x".repeat(300)
    e.activeWindow.setTab(newTextBuffer(line, some(getTempDir() / "moe_replay.nim")))
    e.motionController.bindToWindow(e.activeWindow)
    e.lsp.enabled = true
    let worker = newLspWorker("nim").get
    worker.setStateForTest(lwsRunning)
    e.lsp.service.workers["nim"] = worker
    e.lsp.service.capabilities["nim"] =
      parseServerCapabilities(%*{"executeCommandProvider": {"commands": ["x"]}})
    e.state.pendingInput.macroState.registers['a'] =
      @[":"] & "lspexecommand".mapIt($it) & @["<Space>", "x", "<Enter>"] &
      @["l", "@", "a"]

    e.press("@", "a")

    check e.lsp.service.getPendingRequestCount == UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a mapping that queues a command each time it expands ends as a macro does":
    let e = createEditorForDepth("abc")
    check e.keyBindingRegistry.addRuntimeMapping(
      EditorMode.Normal, "g", ": ! d Enter g", noremap = false
    ).len == 0

    e.press("g")

    check e.state.pending.len == UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0

  test "a macro that leaves keys behind each time it runs itself ends":
    # `x` never runs, so they would pile up until memory runs out.
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] = @["@", "a", "x"]

    e.press("@", "a")

    check e.state.statusMessage == "Replay leaves too many keys to run"
    check e.activeBuffer.getLine(0) == "abc"
    check e.keyRouter.typeahead.len == 0

  test "a long register is no such macro":
    let e = createEditorForDepth("")
    e.state.pendingInput.macroState.registers['a'] =
      @["@", "b"] & newSeqWith(MaxQueuedInputs, "x")
    # `h` fails, which drops the rest.
    e.state.pendingInput.macroState.registers['b'] = @["i", "y", "<Escape>", "h"]

    e.press("@", "a")

    check e.activeBuffer.getLine(0) == "y"
    check "Replay" notin e.state.statusMessage

  test "a macro that runs itself queues no more than 100 shell commands":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == UninterruptibleReplayDepth
    check e.keyRouter.typeahead.len == 0

  test "a count of a macro that queues a command runs out":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] = @[":", "!", "d", "<Enter>"]
    e.state.pendingInput.macroState.registers['b'] = @["1", "5", "0", "@", "a"]

    e.press("1", "5", "0", "@", "a")
    check e.state.pending.len == 150
    e.press("@", "b")

    check e.state.pending.len == 300
    check "Replay" notin e.state.statusMessage

  test "a typed key read again after many queued commands still runs":
    # It ends the code Ctrl-V reads, so the prompt puts it back to run next.
    let e = createEditorForDepth("abc")
    let registry = e.keyBindingRegistry
    let rhs = ": ! d Enter ".repeat(UninterruptibleReplayDepth) & "/ C-v 6 5"
    check registry.addRuntimeMapping(EditorMode.Normal, "Q", rhs, asKeys = true).len == 0
    check registry.addRuntimeMapping(EditorMode.Normal, "Q z", "x", asKeys = true).len ==
      0

    e.press("Q")
    check e.keyRouter.isHoldingKeys
    e.press("Escape")

    check e.state.pending.len == UninterruptibleReplayDepth
    check not e.state.isSearchOverlay
    check "Replay" notin e.state.statusMessage

  test "a macro that queues several commands per round ends":
    let e = createEditorForDepth("abc")
    e.state.pendingInput.macroState.registers['a'] =
      @[":", "!", "d", "<Enter>", ":", "!", "d", "<Enter>", "@", "a"]

    e.press("@", "a")

    check e.state.pending.len == 2 * UninterruptibleReplayDepth
    check e.state.statusMessage == "Replay queues too many commands"
    check e.keyRouter.typeahead.len == 0
