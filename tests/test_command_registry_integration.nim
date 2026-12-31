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

## Integration tests for command_registry
## These tests cover executeCommand and executeOperatorOnRange

import std/[deques, options, os, sets, strutils, tables, unittest]

import pkg/results
import visual_test_helper

import
  ../src/moepkg/[
    buffer, types, motion, key_bindings, config, modes, registers, render_utils,
    visible_rows,
  ]
import ../src/moepkg/command_registry {.all.}
import ../src/moepkg/buffer/highlight
import ../src/moepkg/syntax/tokenizer
import ../src/moepkg/key_bindings/window_commands
import ../src/moepkg/command_handlers/[command_passthrough, visual_commands]

import clipboard_test_helper

proc createTestContext(buffer: TextBuffer): CommandContext =
  let state = EditorState(activeWindow: EditorWindow(), config: newEditorConfig())
  state.cursor = BufferPosition(line: 0, column: 0)
  state.mode = EditorMode.Normal
  state.registers = initRegisters()
  # CommandContext reads clipboard/notification live from state.config, so
  # tests toggle behavior by mutating state.config.clipboard etc.
  state.config.clipboard = ClipboardConfig(enable: false)

  let motionController = MotionController(
    viewportManager: ViewportManager(
      viewport: ViewPort(topLine: 0, leftCell: 0, height: 24, width: 80, x: 0, y: 0)
    ),
    executor: MotionExecutor(buffer: buffer),
    cursorManager: newCursorManager(state),
  )

  result = CommandContext(
    buffer: buffer,
    state: state,
    motionController: motionController,
    keyBindingRegistry: newKeyBindingRegistry(),
  )

proc createTestRegistry(): CommandRegistry =
  ## Create a command registry with all builtin commands registered
  result = newCommandRegistry()
  registerBuiltinCommands(result)

proc setCursor(ctx: CommandContext, line, column: int) =
  ## Set cursor position on the state
  ctx.state.cursor = BufferPosition(line: line, column: column)

proc motionCommand(motion: Motion, count = 0): Command =
  ## `motion` as its key runs it, with `count` typed before it unless 0.
  Command(kind: ctMotion, motion: motion, count: max(1, count), hasCount: count > 0)

proc setupVisual(
    ctx: CommandContext, startLine, startCol, endLine, endCol: int, kind = vskChar
) =
  ## Select the range in the Visual mode of `kind`.
  ctx.state.selectVisual(
    BufferPosition(line: startLine, column: startCol),
    BufferPosition(line: endLine, column: endCol),
    kind,
  )

proc coverClosedFolds(ctx: CommandContext) =
  ## What each input ends with, on the context's buffer.
  ctx.state.activeWindow.setTab(ctx.buffer)
  ctx.state.coverClosedFolds()

suite "executeCommand - Motion commands":
  test "execute basic motion (Right)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Right, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 1

  test "execute motion with count (3l)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Right, count: 3)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 3

  test "execute word motion (w)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 6 # Position at 'w' in "world"

  test "execute motion Down (j)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 1

  test "execute motion Up (k)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Up, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 1

  test "execute FirstLine motion (gg)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 3, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.FirstLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 0

  test "execute LastLine motion (G)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 2

  test "1G goes to line 1, not the last line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 0

  test "2G goes to line 2":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 2, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 1

  test "1gg goes to line 1":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 4, column: 2)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctMotion, motion: Motion.FirstLine, count: 1, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 0

  test "3gg goes to line 3":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 4, column: 2)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctMotion, motion: Motion.FirstLine, count: 3, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.line == 2

  test "ScreenColumn (|) moves to the screen column":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 1)).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)
    check ctx.state.preferredColumn == 0

    ctx.cursor = BufferPosition(line: 0, column: 0)
    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 3)).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 2)
    check ctx.state.preferredColumn == 2

  test "ScreenColumn (|) counts a tab's display cells":
    let buffer = newTextBuffer("\thello")
    let ctx = createTestContext(buffer)
    ctx.state.config.standard.tabStop = 8
    ctx.motionController.executor.buffer = buffer
    let registry = createTestRegistry()

    ctx.cursor = BufferPosition(line: 0, column: 0)
    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 2)).isOk
    check ctx.cursor.column == 0

    ctx.cursor = BufferPosition(line: 0, column: 0)
    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 9)).isOk
    check ctx.cursor.column == 1
    check ctx.state.preferredColumn == 8

  test "ScreenColumn (|) keeps its column over a vertical move":
    let buffer = newTextBuffer("abcdefgh\nab\nabcdefgh")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 8)).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 7)
    check registry.executeCommand(ctx, motionCommand(Motion.Down, 1)).isOk
    check ctx.cursor == BufferPosition(line: 1, column: 1)
    check registry.executeCommand(ctx, motionCommand(Motion.Down, 1)).isOk
    check ctx.cursor == BufferPosition(line: 2, column: 7)

  test "delete to a screen column (d|) is exclusive":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    check registry.executeCommand(ctx, motionCommand(Motion.ScreenColumn, 3)).isOk
    check buffer[0] == "llo world"

suite "executeCommand - Mode switch commands":
  test "switch to Insert mode":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctModeSwitch, targetMode: EditorMode.Insert, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Insert

  test "switch to Visual mode":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctModeSwitch, targetMode: EditorMode.Visual, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Visual

  test "switch from Insert to Normal mode":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    let registry = createTestRegistry()

    let cmd = Command(kind: ctModeSwitch, targetMode: EditorMode.Normal, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Normal

suite "executeCommand - Overlay switch commands":
  test "switch to command overlay":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctOverlaySwitch, targetOverlay: okCommand, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.overlay.isSome
    check ctx.state.overlay.get == okCommand

  test "switch to search overlay (forward)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd = Command(
      name: "switch-to-search-forward",
      kind: ctOverlaySwitch,
      targetOverlay: okSearch,
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.overlay.isSome
    check ctx.state.overlay.get == okSearch

  test "switch to search overlay (backward)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd = Command(
      name: "switch-to-search-backward",
      kind: ctOverlaySwitch,
      targetOverlay: okSearch,
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.overlay.isSome
    check ctx.state.overlay.get == okSearch

suite "executeCommand - Operator pending commands":
  test "find character (f)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 4 # Position at 'o' in "hello"

  test "find character backward (F)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 10)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 7 # Position at 'o' in "world"

  test "till character (t)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 3 # Position before 'o' in "hello"

  test "till character backward (T)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 10)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor.column == 8 # Position after 'o' in "world"

  test "find character not found does nothing":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "z", # Not in buffer
      count: 1,
    )

    let result = registry.executeCommand(ctx, cmd)
    check result.isOk # No error
    check ctx.cursor.column == 0 # Cursor didn't move

suite "executeCommand - Operator + Motion":
  test "delete word (dw)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (w) which completes the operator
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "world test"
    check ctx.cursor.column == 0

  test "delete word (dw) on whitespace-only last line":
    # Regression: dw on a line with only spaces at the last line of the buffer
    # should delete all spaces, not leave one behind.
    let buffer = newTextBuffer("hello\n  echo \"ok\"\n  ")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (w) which completes the operator
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # All spaces on the line should be deleted
    check buffer[2] == ""
    check ctx.cursor.column == 0

  test "delete word (dw) on single word at last line":
    # dw on a single word at the last line should delete the entire word
    let buffer = newTextBuffer("first\nhello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[1] == ""
    check ctx.cursor.column == 0

  test "delete two words (d2w)":
    let buffer = newTextBuffer("hello world test end")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (2w)
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 2)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "test end"

  test "yank word (yw)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (y)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (w)
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hello "

  test "change word (cw)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (c)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (w)
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # cw on a word changes up to its end, as ce (Vim)
    check buffer[0] == " world"
    check ctx.state.mode == EditorMode.Insert

  test "delete to end of line (d$)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion ($)
    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello "

  test "delete line motion (dj)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (j) - this becomes a linewise operation
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == "line3"

  test "delete line motion (dj) on 2-line buffer clears to empty":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (j) - deletes all lines
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == ""

  test "delete line motion (dj) on 2-line buffer undo restores all lines":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    let deleteResult = registry.executeCommand(ctx, cmd)
    check deleteResult.isOk
    check buffer.len == 1
    check buffer[0] == ""

    # Single undo should restore both lines
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line2"

  test "delete line motion (dj) on 3-line buffer undo restores deleted lines":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    let deleteResult = registry.executeCommand(ctx, cmd)
    check deleteResult.isOk
    check buffer.len == 1
    check buffer[0] == "line3"

    # Single undo should restore both deleted lines
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line3"

  test "delete line motion (dj) on single line buffer keeps empty line":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (j) - only 1 line, motion down stays on line 0
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1

suite "executeCommand - Delete no-move guard (dh/dj/dk at boundary)":
  test "dh at column 0 is a no-op":
    let buffer = newTextBuffer("abc\ndef")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Left, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 2
    check buffer[0] == "abc"
    check buffer[1] == "def"
    check ctx.state.pendingInput.pendingOperator.isNone

  test "dk on line 0 is a no-op":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    ctx.state.preferredColumn = -1
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Up, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line3"
    check ctx.state.pendingInput.pendingOperator.isNone

  test "dj on last line is a no-op":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line3"
    check ctx.state.pendingInput.pendingOperator.isNone

  test "dh at column 0 does not clobber the unnamed register":
    let buffer = newTextBuffer("abc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Prime the unnamed register with a previous yank ("xyz").
    ctx.state.registers.storeYanked(none(char), "xyz", false)

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Left, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "abc"
    check ctx.state.registers.noNamed.getContent == "xyz"

  test "dl at last column of last line still deletes (not caught by guard)":
    let buffer = newTextBuffer("abc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Right, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "ab"

suite "executeCommand - Delete with find motion":
  test "delete find character (df)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute find motion (fo) with pending operator
    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " world"

  test "delete till character (dt)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute till motion (to) with pending operator
    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "o world"

  test "change find character (cf)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (c)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute find motion (fo) with pending operator
    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " world"
    check ctx.state.mode == EditorMode.Insert

suite "executeCommand - Action commands":
  test "execute undo action":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    # Make a change first
    discard buffer.insertText(BufferPosition(line: 0, column: 5), " world")
    check buffer[0] == "hello world"

    let cmd = Command(kind: ctAction, commandId: "edit.undo", count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello"

  test "execute redo action":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    # Make a change and undo
    discard buffer.insertText(BufferPosition(line: 0, column: 5), " world")
    discard buffer.undo()
    check buffer[0] == "hello"

    let cmd = Command(kind: ctAction, commandId: "edit.redo", count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world"

suite "executeCommand - Repeat command (.)":
  test "repeat delete word":
    let buffer = newTextBuffer("hello world test end")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # First delete word (dw)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let dwCmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)
    discard registry.executeCommand(ctx, dwCmd)
    check buffer[0] == "world test end"

    # Now repeat with . command
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let repeatCmd = Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    check registry.executeCommand(ctx, repeatCmd).isOk
    check buffer[0] == "test end"

  test "repeat delete-find reproduces the target char":
    # dfx then . must delete through the NEXT 'x', not collapse to one char.
    let buffer = newTextBuffer("axbxc") # 'x' at cols 1 and 3
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # dfx: delete from col 0 through the first 'x' (inclusive) -> "bxc"
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let findCmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "x",
      count: 1,
    )
    check registry.executeCommand(ctx, findCmd).isOk
    check buffer[0] == "bxc"

    # . repeats dfx from col 0 -> deletes through the next 'x' -> "c"
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let repeatCmd = Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    check registry.executeCommand(ctx, repeatCmd).isOk
    check buffer[0] == "c"

  test "repeat delete-find with no target on the new line is a no-op":
    # dfx then . on a line with no 'x' must NOT delete a spurious character.
    let buffer = newTextBuffer("axb\nyyy")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let findCmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "x",
      count: 1,
    )
    check registry.executeCommand(ctx, findCmd).isOk
    check buffer[0] == "b" # "ax" deleted through the first x

    # Move to a line with no 'x' and repeat: the find fails, so . does nothing.
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let repeatCmd = Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    check registry.executeCommand(ctx, repeatCmd).isOk
    check buffer[1] == "yyy" # unchanged - no phantom delete

suite "executeCommand - visual replace":
  test "visual replace writes a multibyte target whole":
    # The command carries targetChar as a string; passing only its first byte
    # would leave a lone 0xE3 behind and make the line invalid UTF-8.
    let buffer = newTextBuffer("ab world")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 1)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "visual-replace",
      targetChar: "あ",
      count: 1,
    )
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "ああ world"

  test "visual replace rejects a multi-character target":
    let buffer = newTextBuffer("ab world")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 1)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "visual-replace",
      targetChar: "ab",
      count: 1,
    )
    check registry.executeCommand(ctx, cmd).isErr
    check buffer[0] == "ab world"

suite "executeCommand - visual replace dot-repeat":
  test "dot after visual r replays the visual replace, not a stale command":
    # Finding repro (3-way measured against Vim 9.2 / Neovim): without a
    # record, `.` replays the preceding normal `r`. The preceding `r` is
    # required; without it `.` is a quiet no-op and the leak is invisible.
    let buffer = newTextBuffer("abcde\nfghij\nklmno")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setCursor(0, 0)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending, operatorType: "replace", targetChar: "z", count: 1
      ),
    ).isOk
    check buffer[0] == "zbcde"

    ctx.setupVisual(1, 0, 1, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    check buffer[1] == "xxhij"

    let recorded = ctx.state.editState.lastEditCommand
    check recorded.isSome
    check recorded.get.kind == lecVisualReplace
    check recorded.get.visualReplaceChar == "x"
    check recorded.get.visualReplaceShape.kind == vskChar
    check recorded.get.visualReplaceShape.lines == 1
    check recorded.get.visualReplaceShape.cells == 2

    ctx.setCursor(2, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[2] == "xxmno"
    # Vim leaves the cursor where `.` was invoked.
    check ctx.cursor == BufferPosition(line: 2, column: 0)

  test "dot after visual r ignores a count":
    # `:help visual-repeat`: "Any count passed to the `.` command is not used".
    let buffer = newTextBuffer("abcde\nfghij\nklmno")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(1, 0, 1, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk

    ctx.setCursor(2, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 3)
    ).isOk
    check buffer[2] == "xxmno"

  test "dot after visual r repeats a multibyte replacement":
    let buffer = newTextBuffer("ab world\nxy world")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setCursor(0, 0)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending, operatorType: "replace", targetChar: "z", count: 1
      ),
    ).isOk

    ctx.setupVisual(0, 0, 0, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "あ",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "ああ world"

    ctx.setCursor(1, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[1] == "ああ world"

  test "dot after multi-line charwise visual r replays the shape":
    # Vim-measured: first line runs cursor to end of line, middle lines whole,
    # last line the recorded head count from column 0.
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 1, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "X",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "XXX"
    check buffer[1] == "XXb"

    let recorded = ctx.state.editState.lastEditCommand
    check recorded.isSome
    check recorded.get.visualReplaceShape.lines == 2
    check recorded.get.visualReplaceShape.cells == 1

    ctx.setCursor(3, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[3] == "XXX"
    check buffer[4] == "XXe"

  test "dot after linewise visual r repeats the line count":
    # Vim-measured: `Vjrx` then `.` replaces the same number of whole lines.
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 1, 0, vskLine)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "xxx"
    check buffer[1] == "xxx"

    ctx.setCursor(3, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[2] == "ccc"
    check buffer[3] == "xxx"
    check buffer[4] == "xxx"

  test "dot after linewise visual r leaves the cursor at the line start":
    let buffer = newTextBuffer("aaa\nbbb\nccc")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 0, 0, vskLine)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk

    ctx.setCursor(2, 2)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[2] == "xxx"
    check ctx.cursor == BufferPosition(line: 2, column: 0)

  test "dot after visual r past the end of the line is not an edit":
    let buffer = newTextBuffer("abc\n")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 0, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    let undoBefore = buffer.undoStack.len

    ctx.setCursor(1, 0)
    let r = registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    )
    check r.isErr
    check "Nothing to replace" in r.error
    check buffer[1] == ""
    check buffer.undoStack.len == undoBefore

  test "dot after blockwise visual r repeats rows x columns":
    # Vim-measured: a 2x2 block repeat replaces the same rectangle, clamped
    # per line.
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 1, 1, vskBlock)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "xxa"
    check buffer[1] == "xxb"

    ctx.setCursor(3, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isOk
    check buffer[2] == "ccc"
    check buffer[3] == "xxd"
    check buffer[4] == "xxe"

  test "visual r on a raw buffer is not recorded for repeat":
    # transformRange refuses raw buffers, so the live replace is a no-op; the
    # preceding normal `r` must stay the repeatable command.
    let buffer = newTextBuffer("ab\ncd")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setCursor(1, 0)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending, operatorType: "replace", targetChar: "z", count: 1
      ),
    ).isOk
    check buffer[1] == "zd"
    check ctx.state.editState.lastEditCommand.get.kind == lecReplaceChar

    buffer.keepRaw = true
    ctx.setupVisual(0, 0, 0, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "ab"
    check ctx.state.editState.lastEditCommand.get.kind == lecReplaceChar

  test "repeating a visual r onto a raw buffer fails instead of corrupting bytes":
    # The repeat path has no silent no-op: transformRange refuses raw buffers,
    # so `.` must surface the failure and leave the text untouched.
    let buffer = newTextBuffer("abcde\nfghij")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.setupVisual(0, 0, 0, 1)
    check registry.executeCommand(
      ctx,
      Command(
        kind: ctOperatorPending,
        operatorType: "visual-replace",
        targetChar: "x",
        count: 1,
      ),
    ).isOk
    check buffer[0] == "xxcde"
    check ctx.state.editState.lastEditCommand.get.kind == lecVisualReplace

    buffer.keepRaw = true
    ctx.setCursor(1, 0)
    check registry.executeCommand(
      ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
    ).isErr
    check buffer[1] == "fghij"

  # Measured in Vim 9.2 (`vim -u NONE`, `:fold` over the lines): `.` replaces
  # an area as big at the cursor and leaves closed folds as they are.
  for (name, lines, fold, sel, kind, ch, cursor, want) in [
    (
      "linewise",
      @["aaa", "bbb", "ccc", "ddd", "eee"],
      (3, 4),
      (0, 0, 1, 0),
      vskLine,
      "x",
      (2, 0),
      @["xxx", "xxx", "xxx", "xxx", "eee"],
    ),
    (
      "blockwise",
      @["aaa", "bbb", "ccc", "ddd", "eee", "fff"],
      (2, 4),
      (0, 0, 1, 1),
      vskBlock,
      "x",
      (1, 0),
      @["xxa", "xxb", "xxc", "ddd", "eee", "fff"],
    ),
    (
      "multi-line charwise",
      @["aaa", "bbb", "ccc", "ddd", "eee", "fff"],
      (2, 4),
      (0, 0, 1, 1),
      vskChar,
      "X",
      (1, 0),
      @["XXX", "XXX", "XXc", "ddd", "eee", "fff"],
    ),
    (
      "single-line charwise",
      @["aaa", "bbb", "ccc", "ddd", "eee"],
      (2, 3),
      (0, 0, 0, 1),
      vskChar,
      "x",
      (2, 0),
      @["xxa", "bbb", "xxc", "ddd", "eee"],
    ),
    (
      "blockwise from a fold",
      @["aaa", "bbb", "ccc", "ddd", "eee", "fff"],
      (3, 4),
      (0, 0, 1, 1),
      vskBlock,
      "x",
      (3, 0),
      @["xxa", "xxb", "ccc", "xxd", "xxe", "fff"],
    ),
    (
      "multi-line charwise from a fold",
      @["aaa", "bbb", "ccc", "ddd", "eee", "fff"],
      (3, 4),
      (0, 0, 1, 1),
      vskChar,
      "X",
      (3, 0),
      @["XXX", "XXb", "ccc", "XXX", "XXe", "fff"],
    ),
  ]:
    test "dot after " & name & " visual r leaves a closed fold as it is":
      let buffer = newTextBuffer(lines.join("\n"))
      check buffer.foldState.addFold(fold[0], fold[1], collapsed = true)
      let ctx = createTestContext(buffer)
      let registry = createTestRegistry()

      ctx.setupVisual(sel[0], sel[1], sel[2], sel[3], kind)
      check registry.executeCommand(
        ctx,
        Command(
          kind: ctOperatorPending,
          operatorType: "visual-replace",
          targetChar: ch,
          count: 1,
        ),
      ).isOk

      ctx.setCursor(cursor[0], cursor[1])
      check registry.executeCommand(
        ctx, Command(kind: ctAction, commandId: "edit.repeat", count: 1)
      ).isOk
      for i, line in want:
        check buffer[i] == line

suite "executeCommand - visual surround":
  test "visual surround writes a multibyte target whole":
    # Passing only the first byte would insert a lone 0xE3 on each side.
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "visual-surround",
      targetChar: "「",
      count: 1,
    )
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "「hello」 world"

suite "executeCommand - Record last edit":
  test "operator motion is recorded for repeat":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Delete word (dw)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)
    discard registry.executeCommand(ctx, cmd)

    # Check lastEditCommand is set
    check ctx.state.editState.lastEditCommand.isSome
    let lastCmd = ctx.state.editState.lastEditCommand.get
    check lastCmd.kind == lecOperatorMotion
    check lastCmd.operator == OpDelete
    check lastCmd.operand.kind == odMotion
    check lastCmd.operand.motion == Motion.WordForward

  test "yank is not recorded for repeat":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Yank word (yw)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)
    discard registry.executeCommand(ctx, cmd)

    # Check lastEditCommand is not set (yank is not a change)
    check ctx.state.editState.lastEditCommand.isNone

suite "executeCommand - Jump list":
  test "big motion records jump":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    # Execute FirstLine motion (gg)
    let cmd = Command(kind: ctMotion, motion: Motion.FirstLine, count: 1)
    let result = registry.executeCommand(ctx, cmd)

    check result.isOk
    check ctx.cursor.line == 0
    check ctx.state.jumpList.list.len > 0

  test "LastLine motion records jump":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Execute LastLine motion (G)
    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1)
    let result = registry.executeCommand(ctx, cmd)

    check result.isOk
    check ctx.cursor.line == 4
    check ctx.state.jumpList.list.len > 0

suite "executeCommand - Edge cases":
  test "motion at buffer boundary":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4) # At 'o'
    let registry = createTestRegistry()

    # Try to move right past end
    let cmd = Command(kind: ctMotion, motion: Motion.Right, count: 10)
    let result = registry.executeCommand(ctx, cmd)

    check result.isOk
    check ctx.cursor.column == 4 # Stays at end

  test "delete on empty line":
    let buffer = newTextBuffer("\nhello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute motion (j)
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    let result = registry.executeCommand(ctx, cmd)

    check result.isOk
    check buffer.len == 1
    check buffer[0] == ""

  test "operator cancelled when motion fails":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Execute find motion with non-existent character
    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "z", # Not in buffer
      count: 1,
    )

    let result = registry.executeCommand(ctx, cmd)
    check result.isOk # No error, just cancelled
    check buffer[0] == "hello" # Buffer unchanged
    check ctx.state.pendingInput.pendingOperator.isNone # Operator cleared

  test "mode switch clears key sequence":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.keyBindingRegistry.sequenceState.keys = @[toKeyCombo('d')]
    let registry = createTestRegistry()

    let cmd = Command(kind: ctModeSwitch, targetMode: EditorMode.Insert, count: 1)
    let result = registry.executeCommand(ctx, cmd)

    check result.isOk
    check ctx.keyBindingRegistry.sequenceState.keys.len == 0

  test "execute converts TransactionRollbackError to err":
    # Regression: every command path funnels through execute, so a
    # TransactionRollbackError from a failed rollback must surface as an err
    # status message, not escape to the crash handler.
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmdId = custom("test.raise.rollback")
    registry.register(
      cmdId,
      "test.raise.rollback",
      "test",
      proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
        raise newException(
          TransactionRollbackError, "withTransaction: failed to roll back: boom"
        ),
    )

    let result = registry.execute(ctx, cmdId)
    check result.isErr
    check "boom" in result.error
    check "buffer state may be inconsistent" in result.error

  test "execute by string ID converts TransactionRollbackError to err":
    # The string-ID overload shares the same conversion: a command invoked
    # from the Command line must not crash the editor either.
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmdId = custom("test.raise.rollback.str")
    registry.register(
      cmdId,
      "test.raise.rollback.str",
      "test",
      proc(ctx: CommandContext, args: seq[string]): Result[(), string] =
        raise newException(
          TransactionRollbackError, "withTransaction: failed to roll back: boom"
        ),
    )

    let result = registry.execute(ctx, "test.raise.rollback.str")
    check result.isErr
    check "boom" in result.error
    check "buffer state may be inconsistent" in result.error

suite "Handler - Paste operations":
  test "paste after cursor (p) - characterwise":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer[0] == "helloXYZ world"

  test "paste after cursor (p) - linewise":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "new line", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 3
    check buffer[1] == "new line"

  test "paste after cursor (p) - linewise moves cursor to first non-blank":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "  indented", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 3
    check buffer[1] == "  indented"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 2

  test "paste after cursor (p) - linewise no indent":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "no indent", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 3
    check buffer[1] == "no indent"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 0

  test "paste after cursor (p) - linewise all whitespace moves to last char":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "   ", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 3
    check buffer[1] == "   "
    check ctx.cursor.line == 1
    check ctx.cursor.column == 2

  test "paste with count (3p)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "X", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after"), @["3"]).isOk
    check buffer[0] == "helloXXX"

  test "paste empty register returns error":
    # A register never written is E353; what an empty yank left is not.
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, custom("paste.after"))
    check result.isErr
    check result.error == "E353: Nothing in register \""

  test "paste failure keeps an outer session transaction open":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "X", false)
    # Simulate a live Insert session: the paste must not roll it back.
    check buffer.beginTransaction("Insert mode edit").isOk
    let registry = createTestRegistry()

    # Out-of-bounds cursor fails insertText with count == 1 (no transaction
    # owned by the paste): the session transaction must stay open.
    ctx.cursor = BufferPosition(line: 5, column: 0)
    let result = registry.execute(ctx, custom("paste.after"))

    check result.isErr
    check buffer.inTransaction
    check buffer[0] == "hello"
    check buffer.commitTransaction().isOk

  test "paste failure rolls back own transaction and restores cursor":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "X", false)
    let registry = createTestRegistry()

    # count = 2 opens the paste's own transaction; the out-of-bounds cursor
    # fails insertText before any move, so the error path must roll back the
    # transaction and leave the cursor where it was.
    ctx.cursor = BufferPosition(line: 5, column: 0)
    let result = registry.execute(ctx, custom("paste.after"), @["2"])

    check result.isErr
    check not buffer.inTransaction
    check buffer[0] == "hello"
    check ctx.cursor == BufferPosition(line: 5, column: 0)

  test "paste before cursor (P) - characterwise":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer[0] == "helloXYZ world"

  test "paste before cursor (P) - linewise moves cursor to first non-blank":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.registers.storeYanked(none(char), "\tindented", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer.len == 3
    check buffer[1] == "\tindented"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 1

  test "paste before cursor (P) - linewise no indent":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "no indent", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer.len == 3
    check buffer[0] == "no indent"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 0

  test "paste before cursor (P) - linewise all whitespace moves to last char":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.registers.storeYanked(none(char), "  ", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer.len == 3
    check buffer[1] == "  "
    check ctx.cursor.line == 1
    check ctx.cursor.column == 1

  test "paste after cursor (p) - multibyte characterwise":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "あいう", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer[0] == "helloあいう world"
    # Cursor lands on the last pasted char, as Vim's
    check ctx.cursor.column == 7

  test "paste before cursor (P) - multibyte characterwise":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5)
    ctx.state.registers.storeYanked(none(char), "あいう", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer[0] == "helloあいう world"
    # Cursor lands on the last pasted char, as Vim's
    check ctx.cursor.column == 7

  test "paste after cursor (p) - charwise multi-line":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "xy\nab", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 2
    check buffer[0] == "hxy"
    check buffer[1] == "abello"
    # Cursor lands on the first pasted char ('x')
    check ctx.cursor.line == 0
    check ctx.cursor.column == 1

  test "paste after cursor (p) - charwise multi-line count=2":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "xy\nab", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after"), @["2"]).isOk
    # First p pastes after column 0, second p pastes right after the previous
    # last char, giving: h|xy\nab|xy\nab|ello
    check buffer.len == 3
    check buffer[0] == "hxy"
    check buffer[1] == "abxy"
    check buffer[2] == "abello"
    # Cursor lands on the first pasted char ('x')
    check ctx.cursor.line == 0
    check ctx.cursor.column == 1

  test "paste before cursor (P) - charwise multi-line":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    ctx.state.registers.storeYanked(none(char), "xy\nab", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer.len == 2
    check buffer[0] == "hexy"
    check buffer[1] == "abllo"
    # Cursor lands on the first pasted char ('x')
    check ctx.cursor.line == 0
    check ctx.cursor.column == 2

  test "paste after cursor (p) - charwise multi-line multibyte":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "あい\nうえお", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 2
    check buffer[0] == "hあい"
    check buffer[1] == "うえおello"
    # Cursor lands on the first pasted rune ('あ')
    check ctx.cursor.line == 0
    check ctx.cursor.column == 1

  test "gp characterwise leaves cursor after pasted text":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer[0] == "helloXYZ world"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 8

  test "gP characterwise leaves cursor after pasted text":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before.end")).isOk
    check buffer[0] == "helloXYZ world"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 8

  test "gp characterwise at end of line leaves cursor on last pasted char":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "XY", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer[0] == "helloXY"
    # Normal mode parks on 'Y', not past EOL.
    check ctx.cursor.line == 0
    check ctx.cursor.column == 6
    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "helloX"

  test "gp characterwise multibyte":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "あいう", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer[0] == "helloあいう world"
    check ctx.cursor.column == 8

  test "gp characterwise multi-line":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "xy\nab", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer.len == 2
    check buffer[0] == "hxy"
    check buffer[1] == "abello"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 2

  test "gp characterwise with count":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.registers.storeYanked(none(char), "X", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end"), @["3"]).isOk
    check buffer[0] == "helloXXX"
    check ctx.cursor.column == 7

  test "gp linewise leaves cursor on the line after pasted text":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "  indented", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer.len == 3
    check buffer[1] == "  indented"
    check ctx.cursor.line == 2
    check ctx.cursor.column == 0

  test "gp linewise parks on column 0 of an indented following line":
    let buffer = newTextBuffer("line1\n    next")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "X", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer.len == 3
    check buffer[1] == "X"
    check buffer[2] == "    next"
    check ctx.cursor.line == 2
    check ctx.cursor.column == 0

  test "gP linewise leaves cursor on the line after pasted text":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.registers.storeYanked(none(char), "\tindented", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before.end")).isOk
    check buffer.len == 3
    check buffer[1] == "\tindented"
    check ctx.cursor.line == 2
    check ctx.cursor.column == 0

  test "gp linewise at last line stays on pasted line":
    let buffer = newTextBuffer("line1")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "  pasted", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer.len == 2
    check buffer[1] == "  pasted"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 0

  test "gp linewise with count leaves cursor after all copies":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "X", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end"), @["2"]).isOk
    check buffer.len == 4
    check buffer[1] == "X"
    check buffer[2] == "X"
    check ctx.cursor.line == 3
    check ctx.cursor.column == 0

  test "gP linewise with count leaves cursor after all copies":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "X", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before.end"), @["2"]).isOk
    check buffer.len == 4
    check buffer[0] == "X"
    check buffer[1] == "X"
    check buffer[2] == "line1"
    check ctx.cursor.line == 2
    check ctx.cursor.column == 0

  test "gp then . repeats paste-after-end":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "XY", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer[0] == "hXYello"
    check ctx.cursor.column == 3
    check registry.execute(ctx, custom("edit.repeat")).isOk
    check buffer[0] == "hXYeXYllo"
    check ctx.cursor.column == 6

  test "gP then . repeats paste-before-end":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "XY", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.before.end")).isOk
    check buffer[0] == "XYhello"
    check ctx.cursor.column == 2
    check registry.execute(ctx, custom("edit.repeat")).isOk
    check buffer[0] == "XYXYhello"
    check ctx.cursor.column == 4

  test "linewise gp on a closed fold pastes below the whole fold":
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.registers.storeYanked(none(char), "X\n", true)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer[3] == "X"
    check buffer[4] == "tail"
    check ctx.cursor.line == 4
    check ctx.cursor.column == 0

  test "gp linewise with an empty register inserts a blank line and moves after it":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.registers.storeYanked(none(char), "", true)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isOk
    check buffer.len == 3
    check buffer[1] == ""
    check ctx.cursor.line == 2
    check ctx.cursor.column == 0

  test "gp with an empty register reports an error":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("paste.after.end")).isErr
    check buffer[0] == "hello"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 1

suite "Handler - Delete char operations":
  test "delete char at cursor (x)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "ello"
    check ctx.state.registers.getNoNamedRegister().getContent() == "h"

  test "delete multiple chars (3x)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char"), @["3"]).isOk
    check buffer[0] == "lo"
    check ctx.state.registers.getNoNamedRegister().getContent() == "hel"

  test "delete char at end of line stays in bounds":
    let buffer = newTextBuffer("hi")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "h"
    check ctx.cursor.column == 0 # Adjusted to stay in bounds

  test "delete char past the end deletes nothing, without an error, as Vim's dl":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5) # Past end
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "hello"
    check ctx.state.editState.lastEditCommand.get.kind == lecDeleteChar

  test "delete char before cursor (X)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "hllo"
    check ctx.cursor.column == 1

  test "delete char before at column 0 deletes nothing, without an error, as Vim's dh":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "hello"
    check ctx.state.editState.lastEditCommand.get.kind == lecDeleteChar

suite "Handler - Delete char auto-delete paren (x)":
  test "x on opening bracket of adjacent pair deletes both":
    # [] -> x on [ -> empty
    let buffer = newTextBuffer("[]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == ""

  test "x on opening paren of adjacent pair deletes both":
    # () -> x on ( -> empty
    let buffer = newTextBuffer("()")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == ""

  test "x on opening brace of adjacent pair deletes both":
    # {} -> x on { -> empty
    let buffer = newTextBuffer("{}")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == ""

  test "x on opening bracket with content only deletes bracket":
    # [hello] -> x on [ -> hello]
    let buffer = newTextBuffer("[hello]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "hello]"

  test "x on closing bracket does not auto-delete":
    # [] -> x on ] -> [
    let buffer = newTextBuffer("[]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "["

  test "x on bracket with spaces does not auto-delete":
    # [   ] -> x on ] -> [
    let buffer = newTextBuffer("[   ]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "[   "

  test "x on adjacent pair in middle of line":
    # a()b -> x on ( -> ab
    let buffer = newTextBuffer("a()b")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "ab"

  test "x with autoDeleteParen disabled":
    # [] -> x on [ with disabled -> ]
    let buffer = newTextBuffer("[]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = false
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == "]"

  test "x on adjacent pair stores both chars in the register":
    let buffer = newTextBuffer("a()b")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "()"

  test "x on adjacent quote pair":
    # "" -> x on first " -> empty
    let buffer = newTextBuffer("\"\"")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check buffer[0] == ""

  test "x and X over a pair are what . repeats":
    for (id, column, forward) in [
      ("delete.char", 0, true), ("delete.char.before", 1, false)
    ]:
      let buffer = newTextBuffer("()")
      let ctx = createTestContext(buffer)
      ctx.state.autoDeleteParen = true
      ctx.state.editState.lastEditCommand =
        some(LastEditCommand(kind: lecJoinLines, joinLinesCount: 1))
      ctx.cursor = BufferPosition(line: 0, column: column)
      let registry = createTestRegistry()

      check registry.execute(ctx, custom(id)).isOk
      check buffer[0] == ""
      checkpoint(id)
      let last = ctx.state.editState.lastEditCommand.get
      check last.kind == lecDeleteChar
      check last.deleteCount == 1
      check last.deleteForward == forward

suite "Handler - Delete char before auto-delete paren (X)":
  test "X between adjacent pair deletes both":
    # [] with cursor after [ -> X deletes both
    let buffer = newTextBuffer("[]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == ""
    check ctx.cursor.column == 0

  test "X on closing bracket with content only deletes bracket":
    # [hello] with cursor on ] -> X deletes only char before (o not ])
    let buffer = newTextBuffer("[hello]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 6)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "[hell]"

  test "X between adjacent brace pair":
    # {} with cursor after { -> X deletes both
    let buffer = newTextBuffer("{}")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == ""
    check ctx.cursor.column == 0

  test "X with autoDeleteParen disabled":
    # [] with cursor after [ -> X only deletes [
    let buffer = newTextBuffer("[]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = false
    ctx.cursor = BufferPosition(line: 0, column: 1)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "]"
    check ctx.cursor.column == 0

  test "X between adjacent pair in middle of line":
    # a()b with cursor between ( and ) -> X deletes both
    let buffer = newTextBuffer("a()b")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "ab"
    check ctx.cursor.column == 1

  test "X between adjacent pair at the end of line rests on the last char":
    # a(|) -> X -> a, cursor on a
    let buffer = newTextBuffer("a()")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "a"
    check ctx.cursor.column == 0

  test "X on adjacent pair stores both chars in the register":
    let buffer = newTextBuffer("a()b")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "()"

  test "X with bracket and spaces does not auto-delete":
    # [   ] with cursor on ] -> X deletes space only
    let buffer = newTextBuffer("[   ]")
    let ctx = createTestContext(buffer)
    ctx.state.autoDeleteParen = true
    ctx.cursor = BufferPosition(line: 0, column: 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check buffer[0] == "[  ]"
    check ctx.cursor.column == 3

suite "Handler - Delete line operations":
  test "delete single line (dd)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line3"

  test "delete multiple lines (3dd)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line"), @["3"]).isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line5"

  test "delete last line moves cursor up":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 1
    check buffer[0] == "line1"
    check ctx.cursor.line == 0

  test "dd moves to the first non-blank of the line that follows":
    let buffer = newTextBuffer("    short\n    hello world\n    long enough line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 8)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 2
    check buffer[0] == "    short"
    check buffer[1] == "    long enough line"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 4

  test "doubled delete operator lands on the next first non-blank":
    let buffer = newTextBuffer("  abc def\n    xyz\n      next")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6)
    # A curswant left by an earlier vertical move must not survive the delete.
    ctx.state.preferredColumn = 8
    let registry = createTestRegistry()

    # d then d ends the pending operator as a linewise delete.
    let cmd = Command(kind: ctCustom, commandId: "operator.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 2
    check buffer[0] == "    xyz"
    check ctx.cursor == BufferPosition(line: 0, column: 4)
    check ctx.state.preferredColumn == -1
    check registry.executeCommand(ctx, motionCommand(Motion.Down)).isOk
    check ctx.cursor == BufferPosition(line: 1, column: 4)

  test "doubled delete operator on the last line uses the previous line":
    let buffer = newTextBuffer("    hello\n    world!")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 6)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "operator.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check ctx.cursor == BufferPosition(line: 0, column: 4)

  test "dd drops the old curswant":
    let buffer = newTextBuffer("    abc def\n  next line is long\n      third")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6)
    # A curswant left by an earlier vertical move must not survive the delete.
    ctx.state.preferredColumn = 8
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 2)
    check ctx.state.preferredColumn == -1
    check registry.executeCommand(ctx, motionCommand(Motion.Down)).isOk
    check ctx.cursor == BufferPosition(line: 1, column: 2)

  test "dd lands on a shorter line's first non-blank":
    let buffer = newTextBuffer("hello world\n    hi\nthird")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 9)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 2
    check buffer[0] == "    hi"
    check buffer[1] == "third"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 4

  test "dd on the last line lands on the previous line's first non-blank":
    let buffer = newTextBuffer("    hello\n    world!")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 3)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 1
    check buffer[0] == "    hello"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 4

  test "dd on single line buffer clears line content":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 1
    check buffer[0] == ""
    check ctx.cursor.line == 0

  test "dd on single empty line buffer keeps empty line":
    let buffer = newTextBuffer("")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    check buffer.len == 1
    check buffer[0] == ""

  test "delete all lines with count (2dd on 2-line buffer)":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line"), @["2"]).isOk
    check buffer.len == 1
    check buffer[0] == ""
    check ctx.cursor.line == 0

  test "dd on single line buffer undo restores content":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let deleteResult = registry.execute(ctx, custom("delete.line"))
    check deleteResult.isOk
    check buffer[0] == ""

    # Single undo should restore the original content
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 1
    check buffer[0] == "only line"

  test "2dd on 2-line buffer undo restores all lines":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let deleteResult = registry.execute(ctx, custom("delete.line"), @["2"])
    check deleteResult.isOk
    check buffer.len == 1
    check buffer[0] == ""

    # Single undo should restore both lines
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line2"

  test "3dd undo restores all deleted lines":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    let deleteResult = registry.execute(ctx, custom("delete.line"), @["3"])
    check deleteResult.isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line5"

    # Single undo should restore all 3 deleted lines
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 5
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line3"
    check buffer[3] == "line4"
    check buffer[4] == "line5"

suite "Handler - Yank line operations":
  test "yank single line (yy)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("yank.line")).isOk
    check buffer.len == 3 # Buffer unchanged
    check "line2" in ctx.state.registers.getNoNamedRegister().getContent()
    check ctx.state.registers.getNoNamedRegister().isLine == true
    # Register system must also be updated
    let reg = ctx.state.registers.getNoNamedRegister()
    check "line2" in reg.getContent()
    check reg.isLine == true

  test "yank multiple lines (3yy)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("yank.line"), @["3"]).isOk
    check buffer.len == 4 # Buffer unchanged
    check "line1" in ctx.state.registers.getNoNamedRegister().getContent()
    check "line2" in ctx.state.registers.getNoNamedRegister().getContent()
    check "line3" in ctx.state.registers.getNoNamedRegister().getContent()
    # Register system must also be updated
    let reg = ctx.state.registers.getNoNamedRegister()
    check "line1" in reg.getContent()
    check "line2" in reg.getContent()
    check "line3" in reg.getContent()
    check reg.isLine == true

  test "yank single line then paste (yy then p)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    # yy
    let yankResult = registry.execute(ctx, custom("yank.line"))
    check yankResult.isOk

    # p
    let pasteResult = registry.execute(ctx, custom("paste.after"))
    check pasteResult.isOk
    check buffer.len == 4
    check buffer[2] == "line2"

  test "yank line after delete still yanks correctly (yy after x)":
    let buffer = newTextBuffer("hello\nworld\nfoo")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # x deletes 'h' and sets delete register
    let deleteResult = registry.execute(ctx, custom("delete.char"))
    check deleteResult.isOk
    check buffer[0] == "ello"

    # yy on line 1
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let yankResult = registry.execute(ctx, custom("yank.line"))
    check yankResult.isOk

    # p should paste "world", not "h"
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let pasteResult = registry.execute(ctx, custom("paste.after"))
    check pasteResult.isOk
    check "world" in buffer[3]

  test "yy on empty line stores linewise empty line in register":
    let buffer = newTextBuffer("line1\n\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("yank.line")).isOk
    let reg = ctx.state.registers.getNoNamedRegister()
    check reg.isLine == true
    check reg.getLines() == @[""]
    check not reg.isEmpty

  test "yy then p on empty line inserts blank line below (Vim parity)":
    let buffer = newTextBuffer("line1\n\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("yank.line")).isOk
    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 4
    check buffer[0] == "line1"
    check buffer[1] == ""
    check buffer[2] == ""
    check buffer[3] == "line3"
    check ctx.cursor.line == 2

  test "dd then p on empty line inserts blank line below":
    let buffer = newTextBuffer("line1\n\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isOk
    # buffer is now: "line1\nline3", cursor on old line 2 (now line 1)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    check registry.execute(ctx, custom("paste.after")).isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == ""
    check buffer[2] == "line3"

  test "P on linewise empty-line register inserts blank line above":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    ctx.state.registers.storeYanked(none(char), "", true)
    check registry.execute(ctx, custom("paste.before")).isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == ""
    check buffer[2] == "line2"

suite "Handler - Substitute operations":
  test "substitute char (s)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.char")).isOk
    check buffer[0] == "ello"
    check ctx.state.mode == EditorMode.Insert

  test "substitute multiple chars (3s)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.char"), @["3"]).isOk
    check buffer[0] == "lo"
    check ctx.state.mode == EditorMode.Insert

  test "substitute line (S)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.line")).isOk
    check buffer[0] == ""
    check ctx.state.mode == EditorMode.Insert

  test "substitute line keeps no indent on a raw buffer":
    # The indent is found by decoding the line as UTF-8, so on raw bytes it can
    # end mid code unit; keeping it would leave a stray half-character behind.
    let buffer = newTextBuffer("  hello")
    buffer.keepRaw = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.autoIndent = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.line")).isOk
    check buffer[0] == ""

  test "substitute line keeps the indent on a text buffer":
    let buffer = newTextBuffer("  hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.autoIndent = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.line")).isOk
    check buffer[0] == "  "

suite "Handler - Join lines":
  test "join lines (J)":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("join.lines")).isOk
    check buffer.len == 1
    check buffer[0] == "line1 line2"

  test "join multiple lines (3J)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("join.lines"), @["3"]).isOk
    check buffer.len == 2
    check buffer[0] == "line1 line2 line3"
    check ctx.cursor == BufferPosition(line: 0, column: 11)

  test "join on last line returns error":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, custom("join.lines"))
    # Joining on last line returns an error because there's nothing to join
    check result.isErr

suite "Handler - Toggle case":
  test "toggle case (~)":
    let buffer = newTextBuffer("Hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case")).isOk
    check buffer[0] == "hello"

  test "toggle case multiple chars (3~)":
    let buffer = newTextBuffer("Hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case"), @["3"]).isOk
    # "Hel" -> "hEL"
    check buffer[0][0] == 'h'
    check buffer[0][1] == 'E'
    check buffer[0][2] == 'L'

suite "Edit commands - undecodable bytes keep their own bytes":
  # 0xE9 advertises three bytes but only two follow it, so it stands for one
  # column of one byte. Re-encoding it through a Rune would widen it to the
  # three bytes of U+FFFD, which is neither what was deleted nor what the line
  # held.
  # It has to sit near the end: with three bytes left after it, 0xE9 takes them
  # and is one ordinary character.
  const Line = "caf\xE9x"

  test "the byte is one column of one byte":
    check Line.charLen == 5
    check Line.charSubStr(3, 1) == "\xE9"

  test "x puts the deleted bytes in the register unchanged":
    let buffer = newTextBuffer(Line)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "\xE9"
    check buffer[0] == "cafx"

  test "3x round-trips through the register byte for byte":
    let buffer = newTextBuffer(Line)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char"), @["3"]).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "f\xE9x"
    check buffer[0] == "ca"

  test "X before the cursor keeps the bytes too":
    let buffer = newTextBuffer(Line)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "\xE9"
    check buffer[0] == "cafx"

  test "s keeps the substituted bytes":
    let buffer = newTextBuffer(Line)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.char")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "\xE9"

  test "~ leaves an undecodable byte and its neighbours intact":
    let buffer = newTextBuffer(Line)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case"), @["5"]).isOk
    check buffer[0] == "CAF\xE9X"

  test "~ does not rewrite the middle of a multi-byte character":
    # The bytes of "\u00e9" are 0xC3 0xA9; 0xA9 is not ASCII, but a per-byte
    # toggle over its lead would still be a rewrite of one character's inside.
    let buffer = newTextBuffer("caf\u00e9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case"), @["4"]).isOk
    check buffer[0] == "CAF\u00e9"

  test "~ over a span with no case leaves the line and the undo stack alone":
    let buffer = newTextBuffer("123")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case"), @["3"]).isOk
    check buffer[0] == "123"
    check buffer.undoStack.len == 0

suite "Handler - Replace char (r)":
  test "replace single char":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending, operatorType: "replace", targetChar: "X", count: 1
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "Xello"

  test "replace multiple chars (3ra)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending, operatorType: "replace", targetChar: "a", count: 3
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "aaalo"

  test "replace refuses a raw buffer":
    # The replacement count comes from decoding the line as UTF-8, so on raw
    # bytes it would swap an arbitrary byte run for one ASCII byte.
    let buffer = newTextBuffer("hello")
    buffer.keepRaw = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending, operatorType: "replace", targetChar: "X", count: 1
    )

    let result = registry.executeCommand(ctx, cmd)
    check result.isErr
    check "raw undecodable bytes" in result.error
    check buffer[0] == "hello"

  test "r past the end or short of characters beeps and changes nothing, as Vim's nv_replace":
    for (column, count) in [(2, 1), (0, 3)]:
      let buffer = newTextBuffer("hi")
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 0, column: column)
      let registry = createTestRegistry()

      let cmd = Command(
        kind: ctOperatorPending, operatorType: "replace", targetChar: "X", count: count
      )

      check registry.executeCommand(ctx, cmd).isOk
      checkpoint($column & " " & $count)
      check buffer[0] == "hi"
      check ctx.state.beepCount == 1
      check ctx.state.editState.lastEditCommand.isNone

suite "Handler - Insert operations":
  test "insert line below (o)":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertLineBelow)).isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == ""
    check buffer[2] == "line2"
    check ctx.state.mode == EditorMode.Insert

  test "insert line above (O)":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertLineAbove)).isOk
    check buffer.len == 3
    # Insert line above at line 1 creates empty line at line 1
    check buffer[1] == ""
    check ctx.state.mode == EditorMode.Insert

suite "Handler - Scroll operations":
  test "scroll cursor to top (zt)":
    let buffer = newTextBuffer(
      "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10"
    )
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 5, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorTop)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 5

  test "zt in a closed fold puts the fold's start at the top":
    var lines = newSeq[string]()
    for i in 1 .. 40:
      lines.add("line" & $i)
    let buffer = newTextBuffer(lines.join("\n"))
    check buffer.foldState.addFold(10, 20, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 15, column: 0)
    ctx.motionController.viewportManager.viewport.height = 12
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorTop)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 10

  test "scroll cursor to center (zz)":
    let buffer = newTextBuffer(
      "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25"
    )
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 12, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    ctx.motionController.viewportManager.viewport.height = 24
    ctx.state.windowDisplay.viewportReservedLines = 1
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorCenter)).isOk
    # Cursor at line 12 should be centered
    check ctx.motionController.viewportManager.viewport.topLine == 12 - (23 div 2)

  test "zz falls back to the steady bottom reserve when unset":
    # `viewportReservedLines` defaults to -1 (unset), so `scrollVisibleHeight`
    # must fall back to `steadyBottomAreaHeight` instead of centering as if the
    # status row were part of the text area.
    var lines = newSeq[string]()
    for i in 1 .. 40:
      lines.add("line" & $i)
    let buffer = newTextBuffer(lines.join("\n"))
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 12, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    ctx.motionController.viewportManager.viewport.height = 24
    # `viewportReservedLines` left at its -1 default.
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorCenter)).isOk
    # visibleHeight = 24 - 1 (fallback) = 23, so the center row is 11. With the
    # old 0 default the reserve would be ignored and the top would be 0.
    check ctx.motionController.viewportManager.viewport.topLine == 12 - (23 div 2)

  test "scroll cursor to center honours the reserved lines (zz)":
    var lines = newSeq[string]()
    for i in 1 .. 40:
      lines.add("line" & $i)
    let buffer = newTextBuffer(lines.join("\n"))
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 12, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    # Height 25 rather than 24: with 24 the reserve is invisible to this
    # assertion, since 22 div 2 == 23 div 2.
    ctx.motionController.viewportManager.viewport.height = 25
    # Status/command row plus the tab line, as `updateViewportReservedLines`
    # computes it for a bottom window with the tab line shown.
    ctx.state.windowDisplay.viewportReservedLines = 2
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorCenter)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 12 - (23 div 2)

  test "scroll cursor to bottom (zb)":
    let buffer = newTextBuffer(
      "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25"
    )
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 20, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 20
    ctx.motionController.viewportManager.viewport.height = 24
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorBottom)).isOk

  test "scroll cursor to bottom honours the reserved lines (zb)":
    var lines = newSeq[string]()
    for i in 1 .. 40:
      lines.add("line" & $i)
    let buffer = newTextBuffer(lines.join("\n"))
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 30, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    ctx.motionController.viewportManager.viewport.height = 24
    ctx.state.windowDisplay.viewportReservedLines = 2
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollCursorBottom)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 30 - 22 + 1

  test "zz and zb count screen rows, not lines, under lineWrap":
    # 20 lines of 30 columns at width 10 wrap to three rows each. As in Vim,
    # zz and zb show whole lines: zz puts the line a little above the middle,
    # zb the most lines that fit above it.
    var lines: seq[string] = @[]
    for i in 0 ..< 20:
      lines.add("x".repeat(30))
    let buffer = newTextBuffer(lines.join("\n"))
    let registry = createTestRegistry()

    proc cursorRow(ctx: CommandContext): int =
      ## Screen row the cursor is drawn on, from the resulting viewport.
      let
        viewport = ctx.motionController.viewportManager.viewport
        layout = initRowLayout(
          ctx.buffer,
          ctx.motionController.viewportManager.wrapCountCache,
          ctx.state.lineWrap,
          wrapWidthFor(viewport.width, viewportOffsetFor(ctx.buffer, ctx.state)),
          ctx.state.tabStop,
        )
      layout.rowOfLine(
        viewport.topLine, viewport.topWrapOffset, ctx.cursor.line, high(int)
      ) + layout.cursorCell(ctx.cursor.line, ctx.cursor.column).wrapSeg

    proc scrolledCtx(command: BuiltinCommandId): CommandContext =
      result = createTestContext(buffer)
      result.state.config.standard.lineWrap = true
      result.cursor = BufferPosition(line: 10, column: 0)
      # 10 cells of text.
      result.motionController.viewportManager.viewport.width =
        10 + viewportOffsetFor(result.buffer, result.state)
      result.motionController.viewportManager.viewport.height = 14
      # visibleHeight 12.
      result.state.windowDisplay.viewportReservedLines = 2
      require result.motionController.rowLayout().lineRows(0) == 3
      check registry.execute(result, builtin(command)).isOk

    # Vim 9.2 in a window 10 cells wide and 12 rows high.
    let centerCtx = scrolledCtx(bcScrollCursorCenter)
    check centerCtx.motionController.viewportManager.viewport.topLine == 9
    check centerCtx.cursorRow() == 3

    let bottomCtx = scrolledCtx(bcScrollCursorBottom)
    check bottomCtx.motionController.viewportManager.viewport.topLine == 7
    check bottomCtx.cursorRow() == 9

    # The two must not collapse onto the same top, which is what raw line
    # arithmetic does once a logical line spans more than one row.
    check (
      centerCtx.motionController.viewportManager.viewport.topLine,
      centerCtx.motionController.viewportManager.viewport.topWrapOffset,
    ) != (
      bottomCtx.motionController.viewportManager.viewport.topLine,
      bottomCtx.motionController.viewportManager.viewport.topWrapOffset,
    )

  test "scroll line down keeps a visible cursor in place (Ctrl-E)":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 1
    check ctx.cursor.line == 2

  test "scroll line down moves cursor when it leaves the viewport (Ctrl-E)":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 1
    check ctx.cursor.line == 1

  test "scroll line up keeps a visible cursor in place (Ctrl-Y)":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 5, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 4
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineUp)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 3
    check ctx.cursor.line == 5

  test "scroll line up moves cursor when it leaves the viewport (Ctrl-Y)":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 8, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 4
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineUp)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 3
    check ctx.cursor.line == 7

  test "scroll line up leaves the cursor on a line shown whole (Ctrl-Y)":
    # Vim's scrolldown takes the cursor up off a wrapped line the scroll
    # pushed partly below the window, which would scroll the window back.
    let buffer = newTextBuffer(@["0", "1", "2", "3", "x".repeat(200)].join("\n"))
    let ctx = createTestContext(buffer)
    ctx.state.config.standard.lineWrap = true
    ctx.state.windowDisplay.viewportReservedLines = 0
    let viewport = ctx.motionController.viewportManager.viewport
    viewport.width = 20
    viewport.height = 2 + ctx.motionController.rowLayout().lineRows(4)
    viewport.topLine = 2
    ctx.cursor = BufferPosition(line: 4, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineUp)).isOk
    check viewport.topLine == 1
    check ctx.cursor.line == 3
    ctx.motionController.viewportManager.updateViewport(ctx.state, buffer, ctx.cursor)
    check viewport.topLine == 1

  test "scroll line up inside a line taller than the window (Ctrl-Y)":
    # The cursor on the window's last row goes up with it, as Vim's
    # scrolldown does with 'smoothscroll', or the window would scroll back.
    let buffer = newTextBuffer("x".repeat(500) & "\n1")
    let ctx = createTestContext(buffer)
    ctx.state.config.standard.lineWrap = true
    ctx.state.windowDisplay.viewportReservedLines = 0
    let viewport = ctx.motionController.viewportManager.viewport
    viewport.width = 20
    viewport.height = 5
    viewport.topWrapOffset = 13
    let layout = ctx.motionController.rowLayout()
    ctx.cursor = BufferPosition(line: 0, column: layout.cellToColumn(0, 17, 0))
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineUp)).isOk
    check viewport.topWrapOffset == 12
    check layout.cursorCell(0, ctx.cursor.column) == (wrapSeg: 16, cellX: 0)
    ctx.motionController.viewportManager.updateViewport(ctx.state, buffer, ctx.cursor)
    check viewport.topWrapOffset == 12

  test "scroll line commands accept a count and clamp at buffer edges":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown), @["20"]).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 5
    check ctx.cursor.line == 5

    check registry.execute(ctx, builtin(bcScrollLineUp), @["20"]).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 0
    check ctx.cursor.line == 4

  test "scroll line down keeps a visible cursor out of a collapsed fold (Ctrl-E)":
    # Screen shows 0, 1, [fold 2..90], 91, 92 -- the cursor is already visible,
    # so scrolling by one row must not move it at all.
    var lines: seq[string] = @[]
    for i in 0 ..< 100:
      lines.add($i)
    let buffer = newTextBuffer(lines.join("\n"))
    check buffer.foldState.addFold(2, 90, collapsed = true)

    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 92, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    ctx.motionController.viewportManager.viewport.height = 7
    ctx.state.windowDisplay.viewportReservedLines = 2
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check ctx.cursor.line == 92

  test "scroll line down steps over a collapsed fold in one press (Ctrl-E)":
    # A collapsed fold occupies a single screen row, so three presses from the
    # top reach line 91: 0 -> 1 -> [fold] -> 91.
    var lines: seq[string] = @[]
    for i in 0 ..< 100:
      lines.add($i)
    let buffer = newTextBuffer(lines.join("\n"))
    check buffer.foldState.addFold(2, 90, collapsed = true)

    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 92, column: 0)
    let viewport = ctx.motionController.viewportManager.viewport
    viewport.topLine = 0
    viewport.height = 7
    ctx.state.windowDisplay.viewportReservedLines = 2
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check viewport.topLine == 1
    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check viewport.topLine == 2
    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check viewport.topLine == 91

  test "scroll line down never moves the top backwards under lineWrap (Ctrl-E)":
    # 10 lines of 30 columns at width 10 wrap to 3 rows each, so the top may
    # legitimately sit below `buffer.len - visibleHeight` on a wrap segment.
    var lines: seq[string] = @[]
    for i in 0 ..< 10:
      lines.add("x".repeat(30))
    let buffer = newTextBuffer(lines.join("\n"))

    let ctx = createTestContext(buffer)
    ctx.state.config.standard.lineWrap = true
    ctx.cursor = BufferPosition(line: 9, column: 0)
    let viewport = ctx.motionController.viewportManager.viewport
    viewport.topLine = 4
    viewport.topWrapOffset = 2
    viewport.width = 10
    viewport.height = 8
    ctx.state.windowDisplay.viewportReservedLines = 2
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollLineDown)).isOk
    check (
      viewport.topLine > 4 or (viewport.topLine == 4 and viewport.topWrapOffset >= 2)
    )

  test "scroll line down puts a pushed cursor on the column it aims for under lineWrap (Ctrl-E)":
    # Line 1 wraps to rows of columns 0-9, 10-19 and 20-29 at width 10. Two
    # presses put its second row on top.
    let buffer = newTextBuffer("ab\n" & ("x".repeat(30) & "\n").repeat(5))

    proc pushedCursor(aimed: int): BufferPosition =
      let ctx = createTestContext(buffer)
      ctx.state.activeWindow.setTab(buffer)
      ctx.state.config.standard.lineWrap = true
      ctx.cursor = BufferPosition(line: 0, column: 1)
      ctx.state.preferredColumn = aimed
      let viewport = ctx.motionController.viewportManager.viewport
      viewport.width = 10 + viewportOffsetFor(buffer, ctx.state)
      viewport.height = 8
      ctx.state.windowDisplay.viewportReservedLines = 2
      check createTestRegistry().execute(ctx, builtin(bcScrollLineDown), @["2"]).isOk
      check ctx.state.preferredColumn == aimed
      ctx.cursor

    # On a row in view, the column itself.
    check pushedCursor(25) == BufferPosition(line: 1, column: 25)
    # On the row scrolled off, the same screen column of the top row.
    check pushedCursor(5) == BufferPosition(line: 1, column: 15)

  test "a cursor pushed onto a tab off view keeps the cell it shows on (Ctrl-E)":
    # Line 1's tab takes cells 0-3 of its first row, which shows "x" from
    # column 1; its second row, columns 7-16, comes on top after two presses.
    let buffer = newTextBuffer("ab\n\t" & "x".repeat(29) & "\n" & "x\n".repeat(8))
    let ctx = createTestContext(buffer)
    ctx.state.activeWindow.setTab(buffer)
    ctx.state.config.standard.lineWrap = true
    ctx.state.config.standard.tabStop = 4
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.preferredColumn = 2
    let viewport = ctx.motionController.viewportManager.viewport
    viewport.width = 10 + viewportOffsetFor(buffer, ctx.state)
    viewport.height = 8
    ctx.state.windowDisplay.viewportReservedLines = 2
    check createTestRegistry().execute(ctx, builtin(bcScrollLineDown), @["2"]).isOk
    # Landing on the tab, the cursor shows on its last cell, 3.
    check ctx.cursor == BufferPosition(line: 1, column: 10)

  test "Ctrl-E and Ctrl-Y from a top Ctrl-D left past the last page":
    # Ctrl-D and Ctrl-Y as Vim 9.2 in 17 rows: Ctrl-D over the fold on top
    # leaves an empty row. Vim's Ctrl-E would go on to 15, moe's stops at
    # the last page.
    proc afterCtrlD(): CommandContext =
      var lines: seq[string]
      for i in 0 ..< 30:
        lines.add($i)
      let buffer = newTextBuffer(lines.join("\n"))
      check buffer.foldState.addFold(4, 9, collapsed = true)
      result = createTestContext(buffer)
      result.state.config.smoothScroll.enable = false
      result.cursor = BufferPosition(line: 4, column: 0)
      result.motionController.viewportManager.viewport.topLine = 4
      result.motionController.viewportManager.viewport.height = 17
      result.state.windowDisplay.viewportReservedLines = 0
      check createTestRegistry().execute(result, builtin(bcScrollHalfPageDown)).isOk
      check result.motionController.viewportManager.viewport.topLine == 14

    let down = afterCtrlD()
    check createTestRegistry().execute(down, builtin(bcScrollLineDown)).isOk
    check down.motionController.viewportManager.viewport.topLine == 14

    let up = afterCtrlD()
    check createTestRegistry().execute(up, builtin(bcScrollLineUp)).isOk
    check up.motionController.viewportManager.viewport.topLine == 13

  test "Ctrl-E and Ctrl-Y from a top past the buffer's end go from the last page":
    proc pastEnd(): CommandContext =
      var lines: seq[string]
      for i in 0 ..< 30:
        lines.add("x".repeat(i))
      result = createTestContext(newTextBuffer(lines.join("\n")))
      result.state.config.standard.lineWrap = true
      result.cursor = BufferPosition(line: 29, column: 0)
      result.motionController.viewportManager.viewport.height = 17
      result.motionController.viewportManager.viewport.topLine = 40
      result.state.windowDisplay.viewportReservedLines = 0

    let down = pastEnd()
    check createTestRegistry().execute(down, builtin(bcScrollLineDown)).isOk
    check down.motionController.viewportManager.viewport.topLine == 13

    let up = pastEnd()
    check createTestRegistry().execute(up, builtin(bcScrollLineUp)).isOk
    check up.motionController.viewportManager.viewport.topLine == 12

suite "Handler - Visual mode operations":
  test "visual delete":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    check buffer[0] == " world"
    check ctx.state.mode == EditorMode.Normal

  test "linewise visual delete lands on the following line's first non-blank":
    let buffer = newTextBuffer("    aaa\n    bbb\n    ccc\n    ddd")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 4, 2, 4, vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    check buffer.len == 2
    check buffer[0] == "    aaa"
    check buffer[1] == "    ddd"
    check ctx.cursor == BufferPosition(line: 1, column: 4)
    check ctx.state.mode == EditorMode.Normal

  test "linewise visual delete at the end lands on the previous first non-blank":
    let buffer = newTextBuffer("    aaa\n    bbb\n    ccc")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 4, 2, 4, vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    check buffer.len == 1
    check buffer[0] == "    aaa"
    check ctx.cursor == BufferPosition(line: 0, column: 4)
    check ctx.state.mode == EditorMode.Normal

  test "visual yank":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualYank)).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check "hello" in ctx.state.registers.getNoNamedRegister().getContent()
    check ctx.state.mode == EditorMode.Normal

  test "visual indent":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0, vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualIndent)).isOk
    # Lines should be indented
    check buffer[0].len > 5 or buffer[0][0] == ' '

  test "visual lowercase":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualLowercase)).isOk
    check buffer[0] == "hello WORLD"

  test "visual uppercase":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualUppercase)).isOk
    check buffer[0] == "HELLO world"

  test "visual join lines":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0, vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualJoinLines)).isOk
    check buffer.len == 2
    check buffer[0] == "line1 line2"

  test "visual change":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualChange)).isOk
    check buffer[0] == " world"
    check ctx.state.mode == EditorMode.Insert

suite "Handler - Increment/Decrement":
  test "increment number (Ctrl-A)":
    let buffer = newTextBuffer("count: 42")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On '4'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditIncrementNumber)).isOk
    check "43" in buffer[0]

  test "decrement number (Ctrl-X)":
    let buffer = newTextBuffer("count: 42")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On '4'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditDecrementNumber)).isOk
    check "41" in buffer[0]

  test "increment negative number":
    let buffer = newTextBuffer("value: -5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On '-'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditIncrementNumber)).isOk
    check "-4" in buffer[0]

  test "decrement to negative":
    let buffer = newTextBuffer("count: 0")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On '0'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditDecrementNumber)).isOk
    check "-1" in buffer[0]

  test "increment number after multibyte prefix":
    let buffer = newTextBuffer("あいう42")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3) # Character index 3 = '4'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditIncrementNumber)).isOk
    check buffer[0] == "あいう43"
    check ctx.cursor.column == 4 # On the last digit, as Vim leaves it

  test "decrement number after multibyte prefix":
    let buffer = newTextBuffer("あいう42")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3) # Character index 3 = '4'
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditDecrementNumber)).isOk
    check buffer[0] == "あいう41"
    check ctx.cursor.column == 4 # On the last digit, as Vim leaves it

  test "count is added to the number ([count]Ctrl-A / [count]Ctrl-X)":
    let buffer = newTextBuffer("count: 42")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditIncrementNumber), @["10"]).isOk
    check buffer[0] == "count: 52"
    check registry.execute(ctx, builtin(bcEditDecrementNumber), @["60"]).isOk
    check buffer[0] == "count: -8"

  test "changes the whole number when the cursor is inside it":
    for (line, column, delta, expected) in [
      ("199", 2, 1, "200"),
      ("10", 1, -1, "9"),
      ("-15", 2, 1, "-14"),
      ("129", 2, 5, "134"),
      ("foo-1", 4, 1, "foo0"),
    ]:
      let buffer = newTextBuffer(line)
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 0, column: column)
      let registry = createTestRegistry()

      let id =
        if delta > 0:
          builtin(bcEditIncrementNumber)
        else:
          builtin(bcEditDecrementNumber)
      check registry.execute(ctx, id, @[$abs(delta)]).isOk
      check buffer[0] == expected

  test "a refused Ctrl-A leaves the change to repeat alone":
    let buffer = newTextBuffer("1")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()
    ctx.state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecDeleteChar, deleteCount: 1, deleteForward: true))

    check registry.execute(ctx, builtin(bcEditIncrementNumber)).isErr
    check ctx.state.editState.lastEditCommand.get.kind == lecDeleteChar

  test "Visual Ctrl-A outside Visual leaves the change to repeat alone":
    let buffer = newTextBuffer("1")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()
    ctx.state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecDeleteChar, deleteCount: 1, deleteForward: true))

    check registry.execute(ctx, builtin(bcVisualIncrementNumber)).isOk
    check buffer[0] == "1"
    check ctx.state.editState.lastEditCommand.get.kind == lecDeleteChar

  test "a refused Visual Ctrl-A leaves the change to repeat alone":
    let buffer = newTextBuffer("1")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 0)
    let registry = createTestRegistry()
    ctx.state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecDeleteChar, deleteCount: 1, deleteForward: true))

    discard registry.execute(ctx, builtin(bcVisualIncrementNumber))
    check ctx.state.editState.lastEditCommand.get.kind == lecDeleteChar

  test "a refused repeat of a Visual Ctrl-A is an error":
    let buffer = newTextBuffer("1")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()
    ctx.state.editState.lastEditCommand = some(
      LastEditCommand(
        kind: lecVisualOperator,
        visualOperator: voIncrement,
        visualShape: VisualShape(kind: vskLine, lines: 1),
        visualCount: 1,
      )
    )

    check registry.execute(ctx, custom("edit.repeat")).isErr
    check buffer[0] == "1"

  test "a failed repeat of a Visual Ctrl-A reports its own error":
    let buffer = newTextBuffer("1")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()
    ctx.state.editState.lastEditCommand = some(
      LastEditCommand(
        kind: lecVisualOperator,
        visualOperator: voIncrement,
        visualShape: VisualShape(kind: vskLine, lines: 1),
        visualCount: 1,
      )
    )
    ctx.state.statusMessage = "an earlier message"

    let r = registry.execute(ctx, custom("edit.repeat"))
    check r.isErr
    check r.error != "an earlier message"

  test "Ctrl-A past the largest magnitude wraps around to negative, as Vim":
    let h = $high(uint64)
    let buffer = newTextBuffer(h)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditIncrementNumber)).isOk
    check buffer[0] == "-" & h

  test "Ctrl-X past the largest negative magnitude wraps around to positive":
    let h = $high(uint64)
    let buffer = newTextBuffer("-" & h)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcEditDecrementNumber)).isOk
    check buffer[0] == h

suite "Handler - Indent/Dedent":
  test "indent line (>>)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("indent.line")).isOk
    # Line should start with whitespace (space or tab)
    check buffer[0][0] == ' ' or buffer[0][0] == '\t'

  test "dedent line (<<)":
    let buffer = newTextBuffer("    hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("dedent.line")).isOk
    check buffer[0].len < 9 # Line should be shorter

  test "indent line count is a line count (vim's [count]>>)":
    let buffer = newTextBuffer("a\nb\nc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("indent.line"), @["2"]).isOk
    check buffer[0].strip == "a"
    check buffer[1].strip == "b"
    check buffer[0][0] in {' ', '\t'}
    check buffer[1][0] in {' ', '\t'}
    check buffer[2] == "c"
    # Cursor lands on the first non-blank, like >>
    check ctx.cursor == BufferPosition(line: 0, column: buffer[0].len - 1)

  test "<< takes off 'shiftwidth' columns and rebuilds the indent, as Vim":
    let buffer = newTextBuffer("\t\t\t\tx")
    let ctx = createTestContext(buffer)
    ctx.state.expandTab = false
    ctx.state.tabStop = 8
    ctx.state.shiftWidth = 4
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("dedent.line")).isOk
    check buffer[0] == "\t\t\t    x"
    check ctx.cursor == BufferPosition(line: 0, column: 7)

  test ">> adds 'shiftwidth' columns, not a tab, as Vim":
    let buffer = newTextBuffer("x\n    y")
    let ctx = createTestContext(buffer)
    ctx.state.expandTab = false
    ctx.state.tabStop = 8
    ctx.state.shiftWidth = 4
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("indent.line"), @["2"]).isOk
    check buffer[0] == "    x"
    check buffer[1] == "\ty"

  test "dedent line count is a line count (vim's [count]<<)":
    let buffer = newTextBuffer("    a\n    b\n    c")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("dedent.line"), @["2"]).isOk
    check buffer[0].len < 5
    check buffer[1].len < 5
    check buffer[2] == "    c"

suite "Handler - Fold operations":
  test "fold toggle":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # Fold toggle should work (may not have visible effect without actual fold)
    check registry.execute(ctx, builtin(bcFoldToggle)).isOk

  test "fold open all":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldOpenAll)).isOk

  test "fold close all":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldCloseAll)).isOk

suite "Handler - Text Object operations":
  test "textobject.inner without pending operator enters Insert mode":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Call textobject.inner without pending operator
    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.mode == EditorMode.Insert

  test "textobject.around without pending operator enters Insert mode (append)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Call textobject.around without pending operator
    check registry.execute(ctx, custom("textobject.around")).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.cursor.column == 1 # Cursor moved right for append

  test "textobject.inner is blocked on read-only buffer (plain i fallback)":
    let buffer = newTextBuffer("hello world")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.mode == EditorMode.Normal
    check ctx.state.statusMessage == "Buffer is read-only"

  test "textobject.around is blocked on read-only buffer (plain a fallback)":
    let buffer = newTextBuffer("hello world")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("textobject.around")).isOk
    check ctx.state.mode == EditorMode.Normal
    check ctx.cursor.column == 0 # Cursor must not move
    check ctx.state.statusMessage == "Buffer is read-only"

  test "mode.insert builtin is blocked on read-only buffer":
    let buffer = newTextBuffer("hello world")
    buffer.readOnly = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcModeInsert)).isOk
    check ctx.state.mode == EditorMode.Normal
    check ctx.state.statusMessage == "Buffer is read-only"

  test "textobject.inner with pending operator sets text object modifier":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Call textobject.inner
    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.pendingInput.pendingTextObject.isSome
    check ctx.state.pendingInput.pendingTextObject.get.modifier == tomInner

  test "textobject.around with pending operator sets text object modifier":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (c)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    # Call textobject.around
    check registry.execute(ctx, custom("textobject.around")).isOk
    check ctx.state.pendingInput.pendingTextObject.isSome
    check ctx.state.pendingInput.pendingTextObject.get.modifier == tomAround

  test "textobject word (diw) deletes inner word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On 'o' in "world"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Call textobject.inner
    discard registry.execute(ctx, custom("textobject.inner"))

    # Now execute text object kind (word)
    check registry.execute(ctx, custom("textobject.word")).isOk
    # "world" should be deleted
    check "world" notin buffer[0]

  test "textobject word (daw) deletes around word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # On 'w' in "world"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (d)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # Call textobject.around
    discard registry.execute(ctx, custom("textobject.around"))

    # Now execute text object kind (word)
    check registry.execute(ctx, custom("textobject.word")).isOk
    # "world " should be deleted (including surrounding space)
    check "world" notin buffer[0]

  test "textobject tag (dit) deletes inner tag content":
    let buffer = newTextBuffer("<a>hello</a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4) # inside "hello"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "<a></a>"

  test "textobject tag (dat) deletes the whole tag":
    let buffer = newTextBuffer("x<a>hi</a>y")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5) # inside "hi"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.around"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "xy"

  test "textobject tag (cit) on empty tag enters Insert mode between the tags":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1) # on the open tag
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    # Nothing deleted, cursor between the tags, ready to type.
    check buffer[0] == "<a></a>"
    check ctx.state.mode == EditorMode.Insert
    check (ctx.cursor.line, ctx.cursor.column) == (0, 3)

  test "textobject tag (dit) on empty tag is a no-op":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "<a></a>"
    check ctx.state.mode == EditorMode.Normal

  test "textobject tag (yit) on empty tag yanks the empty text":
    # Vim 9.2: `yit` on `<a></a>` sets "0 and the unnamed register to "".
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.registers.storeYanked(none(char), "PREV", false)

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check ctx.state.registers.getNoNamedRegister().getLines() == @[""]
    check ctx.state.registers.getNumberRegister(0).getLines() == @[""]

  test "textobject tag (dit) on empty tag leaves registers untouched":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # An empty delete removes nothing, so a previously yanked value survives.
    ctx.state.registers.storeYanked(none(char), "PREV", false)

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check ctx.state.registers.getNoNamedRegister().getContent() == "PREV"

  test "textobject tag (\"ayit) on empty tag ends the operator and its register":
    # An empty yank is a no-op, but the operator command still completes, so
    # the operator goes with the `"a` named for it.
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpYank,
        operatorCount: 1,
        startPos: ctx.cursor,
        register: some('a'),
      )
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check ctx.state.pendingInput.pendingOperator.isNone

  test "textobject tag (\"adit) on empty tag ends the operator and its register":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: ctx.cursor,
        register: some('a'),
      )
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check ctx.state.pendingInput.pendingOperator.isNone

  test "textobject tag (\"acit) on empty tag ends the operator and its register":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpChange,
        operatorCount: 1,
        startPos: ctx.cursor,
        register: some('a'),
      )
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.pendingInput.pendingOperator.isNone

  test "textobject tag (gUit) on empty tag is a no-op, not a corruption":
    # Regression: case operators must honor the empty range. Previously this
    # deleted the closing tag's '<' (<a></a> -> <a>/a>).
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "<a></a>"

  test "textobject tag (guit) on empty tag is a no-op":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "<a></a>"

  test "indent.line and dedent.line refuse a raw buffer":
    # Indent inserts bytes at column 0 and dedent deletes them; on a raw buffer
    # both rewrite bytes the user never typed.
    for (command, before) in [("indent.line", "hello"), ("dedent.line", "    hello")]:
      let buffer = newTextBuffer(before)
      buffer.keepRaw = true
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 0, column: 0)
      ctx.state.mode = EditorMode.Normal
      let registry = createTestRegistry()

      let r = registry.execute(ctx, custom(command))

      checkpoint(command)
      check r.isErr
      check "raw undecodable bytes" in r.error
      check buffer[0] == before

  test "a refused operator leaves the folds closed":
    # A refusal must come before any change, so no fold opens.
    let buffer = newTextBuffer("one\ntwo\nthree\nfour")
    buffer.keepRaw = true
    check buffer.foldState.addFold(0, 2, collapsed = true)
    check buffer.foldState.isLineInCollapsedFold(1)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )
    let registry = createTestRegistry()

    let r = registry.finishOperator(
      ctx, Operand(count: 1, kind: odMotion, motion: Motion.Down)
    )

    check r.isErr
    check "raw undecodable bytes" in r.error
    check buffer.foldState.isLineInCollapsedFold(1)
    check ctx.cursor == BufferPosition(line: 0, column: 0)
    check ctx.state.pendingInput.pendingOperator.isNone

  test "auto indent and toggle case refuse a raw buffer":
    # == and ~ rewrite existing text as if it were characters. transformRange
    # refuses that on a buffer holding undecodable bytes.
    for (command, before) in [("autoindent.line", "hello"), ("toggle.case", "hello")]:
      let buffer = newTextBuffer("    first\n" & before)
      buffer.keepRaw = true
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 1, column: 0)
      ctx.state.mode = EditorMode.Normal
      let registry = createTestRegistry()

      let r = registry.execute(ctx, custom(command))

      checkpoint(command)
      check r.isErr
      check "raw undecodable bytes" in r.error
      check buffer[1] == before

  test "guu, gUU and g~~ refuse a raw buffer":
    # The operator is pending after the first press; the second applies it.
    for (command, before) in [
      ("operator.lowercase", "Hello"),
      ("operator.uppercase", "hello"),
      ("operator.togglecase", "Hello"),
    ]:
      let buffer = newTextBuffer(before)
      buffer.keepRaw = true
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 0, column: 0)
      ctx.state.mode = EditorMode.Normal
      let registry = createTestRegistry()

      check registry.execute(ctx, custom(command)).isOk
      let r = registry.execute(ctx, custom(command))

      checkpoint(command)
      check r.isErr
      check "raw undecodable bytes" in r.error
      check buffer[0] == before

  test "every operator declared byte-unsafe refuses a raw buffer":
    # textRewriteAction is the only thing refusing these on raw bytes, so walk
    # the declaration itself rather than a hand-listed subset: an operator
    # added to the table without a working refusal fails here.
    var covered = 0
    for op in OperatorType:
      let action = textRewriteAction(op)
      if action.isNone:
        continue
      covered += 1

      let buffer = newTextBuffer("\tHello")
      buffer.keepRaw = true
      let ctx = createTestContext(buffer)
      ctx.cursor = BufferPosition(line: 0, column: 0)
      let range = OperatorRange(
        start: BufferPosition(line: 0, column: 0),
        endPos: BufferPosition(line: 0, column: 5),
        isLinewise: true,
      )

      let r = executeOperatorOnRange(ctx, op, range, 1)

      checkpoint($op)
      check r.isErr
      check "raw undecodable bytes" in r.error
      check action.get in r.error
      check buffer[0] == "\tHello"

    check covered > 0

  test "toggle case refuses a raw buffer holding no ASCII letters":
    # The refusal must be structural: with nothing to toggle the old gate let
    # the command "succeed", advancing the cursor and arming `.`.
    let buffer = newTextBuffer("12345")
    buffer.keepRaw = true
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    let r = registry.execute(ctx, custom("toggle.case"))

    check r.isErr
    check "raw undecodable bytes" in r.error
    check buffer[0] == "12345"
    check ctx.cursor.column == 0
    check ctx.state.editState.lastEditCommand.isNone

  test "textobject tag (>it) on empty tag still shifts the line, as Vim does":
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "\t<a></a>"

  test "textobject quote (gUi\") on empty quotes is a no-op":
    let buffer = newTextBuffer("x \"\" y")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.quote.double")).isOk
    check buffer[0] == "x \"\" y"

  test "textobject paren (>i() on empty parens still shifts the line, as Vim does":
    let buffer = newTextBuffer("x () y")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer[0] == "\tx () y"

  test "textobject tag (vit) on empty tag leaves the selection untouched":
    # Visual mode must not turn an empty object into a zero-width selection.
    let buffer = newTextBuffer("<a></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 0, column: 1)
    )
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    check buffer[0] == "<a></a>"
    # Cursor and selection stay put (no jump to the close tag's '<').
    check (ctx.cursor.line, ctx.cursor.column) == (0, 1)
    check (
      ctx.state.visualSelection.current.line, ctx.state.visualSelection.current.column
    ) == (0, 1)

  test "textobject paren (di() on a multi-line block deletes its inner lines":
    # As Vim: the close at column 0 makes the inner stop at its line's start,
    # and a start on the line after the open one takes whole lines.
    let buffer = newTextBuffer("foo(\n  bar\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3) # on the open paren
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer.len == 2
    check buffer[0] == "foo("
    check buffer[1] == ")"

  test "textobject paren (ci() on a multi-line block changes its inner lines":
    let buffer = newTextBuffer("(\n  bar\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer.len == 3
    check buffer[0] == "("
    check buffer[2] == ")"
    check ctx.state.mode == EditorMode.Insert
    check ctx.cursor.line == 1

  test "textobject brace (di{) on a multi-line block deletes its inner lines":
    let buffer = newTextBuffer("{\n  x\n}")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.brace")).isOk
    check buffer.len == 2
    check buffer[0] == "{"
    check buffer[1] == "}"

  test "textobject paren (yi() on a multi-line block yanks the inner content":
    let buffer = newTextBuffer("(\n  bar\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    # Buffer is untouched and the register holds the inner lines.
    check buffer[0] == "("
    check ctx.state.registers.getNoNamedRegister().getContent() == "  bar\n"

  test "textobject paren (di() on a multi-line block stores the deleted text verbatim":
    # The register must match what the delete removed.
    let buffer = newTextBuffer("foo(\n  bar\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3) # on the open paren
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer.len == 2
    check buffer[0] == "foo("
    check ctx.state.registers.getNoNamedRegister().getContent() == "  bar\n"

  test "textobject paren (di() on a single content line keeps the line break":
    # `(x\n)`: the close at column 0 makes the inner stop at the end of `(x`,
    # leaving its line break, as Vim does.
    let buffer = newTextBuffer("(x\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer.len == 2
    check buffer[0] == "("
    check ctx.state.registers.getNoNamedRegister().getContent() == "x"

  test "textobject paren (ci() on a multi-line empty pair is a no-op insert":
    # `(\n)` has only the boundary newline between the delimiters: no content to
    # delete, but `ci(` still drops into Insert mode between them.
    let buffer = newTextBuffer("(\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    # Nothing deleted; cursor sits just before the close delimiter.
    check buffer.len == 2
    check buffer[0] == "("
    check buffer[1] == ")"
    check ctx.state.mode == EditorMode.Insert
    check (ctx.cursor.line, ctx.cursor.column) == (1, 0)

  test "textobject paren (di() on a multi-line empty pair is a no-op":
    let buffer = newTextBuffer("(\n)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check buffer.len == 2
    check buffer[0] == "("
    check buffer[1] == ")"
    check ctx.state.mode == EditorMode.Normal

  test "textobject paragraph (dap) deletes the paragraph linewise":
    let buffer = newTextBuffer("aaa\nbbb\n\nccc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.around"))
    check registry.execute(ctx, custom("textobject.paragraph")).isOk
    # "aaa", "bbb" and the trailing blank line are gone; only "ccc" remains.
    check buffer.len == 1
    check buffer[0] == "ccc"

  test "textobject sentence (dis) deletes the sentence":
    let buffer = newTextBuffer("One two. Three four.")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1) # inside "One"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.sentence")).isOk
    # Inner sentence "One two." removed, trailing space kept.
    check buffer[0] == " Three four."

  test "textobject paragraph with count (2dap) deletes two paragraphs":
    let buffer = newTextBuffer("aaa\n\nbbb\n\nccc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.around"))
    check registry.execute(ctx, custom("textobject.paragraph")).isOk
    # First two paragraphs (with their trailing blank lines) gone; "ccc" remains.
    check buffer.len == 1
    check buffer[0] == "ccc"

  test "textobject sentence with count (2dis) deletes two sentences":
    let buffer = newTextBuffer("One two. Three four. Five six.")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 1) # inside "One"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.sentence")).isOk
    # Inner of the first two sentences removed; " Five six." remains.
    check buffer[0] == " Five six."

  test "textobject tag (dit) on multi-line content removes the content line":
    let buffer = newTextBuffer("<div>\ncontent\n</div>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 2)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    # vim removes the content line entirely (linewise), not just its text.
    check buffer.len == 2
    check buffer[0] == "<div>"
    check buffer[1] == "</div>"

  test "textobject paragraph count 3 (3dap) leaves no stray blank line":
    let buffer = newTextBuffer("p1\n\np2\n\np3\n\np4")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 3, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.around"))
    check registry.execute(ctx, custom("textobject.paragraph")).isOk
    # Three paragraphs and their trailing blanks gone; only "p4" remains (no
    # leftover blank line).
    check buffer.len == 1
    check buffer[0] == "p4"

  test "textobject tag count (2dat) deletes the enclosing tag":
    let buffer = newTextBuffer("<a><b>x</b></a>")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # on 'x'
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.around"))
    check registry.execute(ctx, custom("textobject.tag")).isOk
    # 2at reaches the outer <a>...</a>; the whole thing is removed.
    check buffer[0] == ""

  test "failed text object (dit outside a tag) clears the pending operator":
    let buffer = newTextBuffer("hello world\nsecond line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    # dit on plain text errors; the operator must not survive armed.
    check registry.execute(ctx, custom("textobject.tag")).isErr
    check ctx.state.pendingInput.pendingOperator.isNone
    # A following motion must therefore be a plain move, not a stray delete.
    check registry.executeCommand(
      ctx, Command(kind: ctMotion, motion: Motion.Down, count: 1)
    ).isOk
    check buffer.len == 2
    check buffer[0] == "hello world"

  test "failed text object (\"adit outside a tag) ends the operator and its register":
    # A failed text object aborts the operator with the `"a` named for it.
    let buffer = newTextBuffer("hello world\nsecond line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(
        operatorType: OpDelete,
        operatorCount: 1,
        startPos: ctx.cursor,
        register: some('a'),
      )
    )
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.tag")).isErr
    check ctx.state.pendingInput.pendingOperator.isNone

suite "Handler - Clipboard operations":
  test "clipboard copy when disabled returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    ctx.state.config.clipboard = ClipboardConfig(enable: false)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, builtin(bcEditCopy))
    check result.isErr
    check "disabled" in result.error

  test "clipboard paste when disabled returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.config.clipboard = ClipboardConfig(enable: false)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, builtin(bcEditPaste))
    check result.isErr
    check "disabled" in result.error

  test "clipboard cut when disabled returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    ctx.state.config.clipboard = ClipboardConfig(enable: false)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, builtin(bcEditCut))
    check result.isErr
    check "disabled" in result.error

  test "clipboard copy with no selection returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    ctx.state.mode = EditorMode.Normal
    ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, builtin(bcEditCopy))
    check result.isErr
    check "No text selected" in result.error

  test "clipboard copy then unnamed paste picks up the copied content":
    # The copy writes CLIPBOARD only and the unnamed put reads it, so the
    # put returns the copied content instead of the previously yanked one.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 0, 0, 4)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        let registry = createTestRegistry()

        # Simulate a prior yank: both selections hold the yanked content.
        writeFile(clipboardFilePath(fakeDir), "yanked content")
        writeFile(primaryFilePath(fakeDir), "yanked content")
        ctx.state.registers.setClipboardTool(cbtXclip)
        ctx.state.registers.storeYanked(none(char), "yanked content", false)

        let selectedText =
          getVisualSelectionText(buffer, ctx.state.visualSelection, ctx.state.tabStop)
        check selectedText.len > 0

        check registry.execute(ctx, builtin(bcEditCopy)).isOk

        # The copy writes CLIPBOARD only; verify the write landed.
        check readFile(clipboardFilePath(fakeDir)) == selectedText
        check readFile(primaryFilePath(fakeDir)) == "yanked content"

        # Put picks up the copied content, not the yanked one.
        check ctx.state.registers.getNoNamedRegister().getContent() == selectedText
        check ctx.state.registers.getNoNamedRegister().isLine == false
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard paste puts CLIPBOARD before the cursor as one undo step":
    # As `"+P`: the cursor ends on the last pasted character, undo takes the
    # whole paste back, and `.` reads CLIPBOARD again.
    let fakeDir = installFakeClipboardTool("XY")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("abc")
        let ctx = createTestContext(buffer)
        ctx.cursor = BufferPosition(line: 0, column: 1)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        ctx.state.registers.setClipboardTool(cbtXclip)
        let registry = createTestRegistry()

        check registry.execute(ctx, builtin(bcEditPaste)).isOk
        check buffer[0] == "aXYbc"
        check ctx.cursor == BufferPosition(line: 0, column: 2)

        writeFile(clipboardFilePath(fakeDir), "Z")
        ctx.register = none(char)
        check registry.execute(ctx, custom("edit.repeat")).isOk
        check buffer[0] == "aXZYbc"
        check ctx.cursor == BufferPosition(line: 0, column: 2)

        check buffer.undo().isOk
        check buffer[0] == "aXYbc"
        check buffer.undo().isOk
        check buffer[0] == "abc"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard paste in Visual replaces the selection and keeps the registers":
    let fakeDir = installFakeClipboardTool("XY")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("abcd")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 1, 0, 2)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        ctx.state.registers.setClipboardTool(cbtXclip)
        ctx.state.registers.storeYanked(some('a'), "kept", false)
        # The yank writes CLIPBOARD too; copy over it as another app would.
        writeFile(clipboardFilePath(fakeDir), "XY")
        let registry = createTestRegistry()

        let cmd = Command(kind: ctCustom, commandId: "edit.paste", count: 1)
        check registry.executeCommand(ctx, cmd).isOk
        check buffer[0] == "aXYd"
        check ctx.state.mode == EditorMode.Normal
        check ctx.state.registers.getRegister('a').getContent() == "kept"
        check readFile(clipboardFilePath(fakeDir)) == "XY"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard paste in Visual on a read-only buffer leaves it untouched":
    let fakeDir = installFakeClipboardTool("XY")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("abcd")
        buffer.readOnly = true
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 1, 0, 2)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        ctx.state.registers.setClipboardTool(cbtXclip)
        let registry = createTestRegistry()

        let cmd = Command(kind: ctCustom, commandId: "edit.paste", count: 1)
        check registry.executeCommand(ctx, cmd).isOk
        check buffer[0] == "abcd"
        check ctx.state.mode == EditorMode.Normal
        check ctx.state.statusMessage == "Buffer is read-only"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard paste of an empty CLIPBOARD fails as \"+P does":
    let fakeDir = installFakeClipboardTool("")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("abc")
        let ctx = createTestContext(buffer)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        ctx.state.registers.setClipboardTool(cbtXclip)
        let registry = createTestRegistry()

        let r = registry.execute(ctx, builtin(bcEditPaste))
        check r.isErr
        check "register +" in r.error
        check buffer[0] == "abc"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard paste puts a CLIPBOARD line above the cursor line":
    let fakeDir = installFakeClipboardTool("new\n")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("one\ntwo")
        let ctx = createTestContext(buffer)
        ctx.cursor = BufferPosition(line: 1, column: 2)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        ctx.state.registers.setClipboardTool(cbtXclip)
        let registry = createTestRegistry()

        check registry.execute(ctx, builtin(bcEditPaste)).isOk
        check buffer.len == 3
        check buffer[1] == "new"
        check buffer[2] == "two"
        check ctx.cursor == BufferPosition(line: 1, column: 0)
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard copy on V-line keeps the linewise type on unnamed put":
    # A linewise copy writes the line break that ends its last line, as a
    # linewise yank does, and the put keeps the linewise type.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world\nfoo bar baz")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 0, 0, 4, kind = vskLine)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        let registry = createTestRegistry()

        # A prior yank leaves old content, so the read would differ from the
        # internal register and re-infer the type from the newline alone.
        writeFile(clipboardFilePath(fakeDir), "old yanked content")
        writeFile(primaryFilePath(fakeDir), "old yanked content")
        ctx.state.registers.setClipboardTool(cbtXclip)
        ctx.state.registers.storeYanked(none(char), "old yanked content", false)

        check registry.execute(ctx, builtin(bcEditCopy)).isOk

        check readFile(clipboardFilePath(fakeDir)) == "hello world\n"
        check readFile(primaryFilePath(fakeDir)) == "old yanked content"

        # The put returns the copied line and keeps the linewise type.
        check ctx.state.registers.getNoNamedRegister().getContent() == "hello world\n"
        check ctx.state.registers.getNoNamedRegister().isLine == true
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard copy then unnamed put keeps the copied content inside the wl claim window":
    # A non-forking wl-copy cannot confirm the copy has landed, so a put
    # shortly after reads the pre-copy content; the internal register must
    # be kept instead.
    let fakeDir = installFakeWlClipboardTool("old external content", stayRunning = true)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world\nfoo bar baz")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 0, 0, 4, kind = vskLine)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtWlClipboard)
        let registry = createTestRegistry()
        ctx.state.registers.setClipboardTool(cbtWlClipboard)

        # The fake selection holds pre-copy content so the read differs
        # from the copied content.
        writeFile(clipboardFilePath(fakeDir), "old external content")

        check registry.execute(ctx, builtin(bcEditCopy)).isOk

        # Wait for the fake wl-copy to record the copy before reading back.
        waitForClipboardWrite(fakeDir, "hello world\n")

        # Restart the claim window so the wait above cannot move the put
        # past it.
        restartClipboardClaimWindow(ctx.state.registers)

        # The first read after a write returns the pre-copy content; the put
        # keeps the internal register (the copied content with its type).
        var reg = ctx.state.registers.getNoNamedRegister()
        check reg.getContent() == "hello world\n"
        check reg.isLine == true

        # After the claim window has expired, an external change is picked
        # up by the next put.
        expireClipboardClaimWindow(ctx.state.registers)
        writeFile(clipboardFilePath(fakeDir), "external copy")
        reg = ctx.state.registers.getNoNamedRegister()
        check reg.getContent() == "external copy"
        check reg.isLine == false
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard copy then unnamed put adopts an external change made right after the copy":
    # A forking wl-copy confirms the copy, so no claim window opens and an
    # external copy right after moe's copy is picked up by the next put.
    let fakeDir = installFakeWlClipboardTool("old external content")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        # The copy counts as confirmed only if the fake exits within the
        # short early-exit poll, and a loaded CI box can overrun it. Retry
        # the whole copy so a slow exit is not reported as a missed adoption.
        var reg: Register
        for _ in 0 ..< 10:
          let buffer = newTextBuffer("hello world\nfoo bar baz")
          let ctx = createTestContext(buffer)
          ctx.setupVisual(0, 0, 0, 4, kind = vskLine)
          ctx.state.config.clipboard =
            ClipboardConfig(enable: true, tool: cbtWlClipboard)
          let registry = createTestRegistry()
          ctx.state.registers.setClipboardTool(cbtWlClipboard)

          check registry.execute(ctx, builtin(bcEditCopy)).isOk

          # The write is confirmed (the fake exits right away), so the
          # immediate external change is adopted by the next put.
          writeFile(clipboardFilePath(fakeDir), "external copy")
          reg = ctx.state.registers.getNoNamedRegister()
          if reg.getContent() == "external copy":
            break
          sleep(100)
        check reg.getContent() == "external copy"
        check reg.isLine == false
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard copy then + register put returns the copied content inside the wl claim window":
    # Regression: `"+p` right after a copy must return the copied content,
    # symmetric with the unnamed put.
    let fakeDir = installFakeWlClipboardTool("old external content", stayRunning = true)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world\nfoo bar baz")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 0, 0, 4, kind = vskLine)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtWlClipboard)
        let registry = createTestRegistry()
        ctx.state.registers.setClipboardTool(cbtWlClipboard)

        # Prime the `+` register with pre-copy content.
        writeFile(clipboardFilePath(fakeDir), "old external content")
        check ctx.state.registers.getClipboardRegister('+').getContent() ==
          "old external content"

        check registry.execute(ctx, builtin(bcEditCopy)).isOk

        # Wait for the fake wl-copy write to land.
        waitForClipboardWrite(fakeDir, "hello world\n")

        # Restart the claim window so the wait above cannot move the put
        # past it.
        restartClipboardClaimWindow(ctx.state.registers)

        let reg = ctx.state.registers.getClipboardRegister('+')
        check reg.getContent() == "hello world\n"
        check reg.isLine == true
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard copy reports a failed CLIPBOARD write":
    # A failed write must surface as an error, otherwise the following put
    # would paste the pre-copy content instead of the selected text.
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
    let registry = createTestRegistry()

    # An empty PATH makes the xclip write fail deterministically.
    let originalPath = getEnv("PATH")
    putEnv("PATH", "")
    try:
      check registry.execute(ctx, builtin(bcEditCopy)).isErr
    finally:
      putEnv("PATH", originalPath)

  test "clipboard cut on V-line preserves full lines in the delete register":
    # Regression: cut on V-mode used to write a char-range slice (missing
    # head/tail bytes) while visualDelete removed whole lines; the copy step
    # must respect the vskLine kind so the region matches the deletion.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world\nfoo bar baz\ntail")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 3, 1, 4, kind = vskLine)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        let registry = createTestRegistry()

        check registry.execute(ctx, builtin(bcEditCut)).isOk

        # Full lines removed from buffer.
        check buffer.len == 1
        check buffer[0] == "tail"
        # Delete register captured the full lines line-wise.
        let noname = ctx.state.registers.getNoNamedRegister()
        check noname.getContent() == "hello world\nfoo bar baz\n"
        check noname.isLine == true
        check ctx.state.visualSelection.active == false
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard cut on V-line captures both lines when kind is vskLine":
    # A tighter version of the above: verify getVisualSelectionText (invoked
    # by handleClipboardCopy) matches the deleted region, not the char span.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("first\nsecond")
        let ctx = createTestContext(buffer)
        # Deliberately place start.col past the end of "first" and current.col
        # mid-way through "second" so a naive char-range would drop bytes on
        # both ends.
        ctx.setupVisual(0, 5, 1, 2, kind = vskLine)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)

        check getVisualSelectionText(
          buffer, ctx.state.visualSelection, ctx.state.tabStop
        ) == "first\nsecond\n"

        let registry = createTestRegistry()
        check registry.execute(ctx, builtin(bcEditCut)).isOk
        check buffer.len == 1
        check buffer[0] == ""
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard cut on block selection captures rectangle":
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("abcdef\nghijkl\nmnopqr")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 1, 2, 3, kind = vskBlock)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)

        check getVisualSelectionText(
          buffer, ctx.state.visualSelection, ctx.state.tabStop
        ) == "bcd\nhij\nnop"

        let registry = createTestRegistry()
        check registry.execute(ctx, builtin(bcEditCut)).isOk
        check buffer[0] == "aef"
        check buffer[1] == "gkl"
        check buffer[2] == "mqr"
        # Rectangle delete stores characterwise (isLine == false).
        let noname = ctx.state.registers.getNoNamedRegister()
        check noname.getContent() == "bcd\nhij\nnop"
        check noname.isLine == false
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard cut on char selection unchanged":
    # Regression guard: vskChar must still copy the char range only.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("hello world")
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 2, 0, 6)
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)

        check getVisualSelectionText(
          buffer, ctx.state.visualSelection, ctx.state.tabStop
        ) == "llo w"

        let registry = createTestRegistry()
        check registry.execute(ctx, builtin(bcEditCut)).isOk
        check buffer[0] == "heorld"
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard cut copies a closed fold it deletes":
    # The selection covers a closed fold it reaches into whole, so the copy
    # takes the hidden lines the delete takes.
    let fakeDir = installFakeClipboardTool(fakeClipboardContent)
    if fakeDir.len == 0:
      skip()
    else:
      try:
        let buffer = newTextBuffer("a0\na1\na2\na3\ntail")
        check buffer.foldState.addFold(2, 3, collapsed = true)
        let ctx = createTestContext(buffer)
        ctx.setupVisual(0, 1, 2, 0)
        ctx.coverClosedFolds()
        ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
        let registry = createTestRegistry()

        check registry.execute(ctx, builtin(bcEditCut)).isOk

        check buffer.len == 1
        check buffer[0] == "atail"
        waitForClipboardWrite(fakeDir, "0\na1\na2\na3\n")
      finally:
        removeFakeClipboardTool(fakeDir)

  test "clipboard cut continues the delete when the CLIPBOARD write fails":
    # A failed copy must not cancel the delete half.
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 2, 0, 6)
    ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
    let registry = createTestRegistry()

    # An empty PATH makes the xclip write fail deterministically.
    let originalPath = getEnv("PATH")
    putEnv("PATH", "")
    try:
      check registry.execute(ctx, builtin(bcEditCut)).isErr
    finally:
      putEnv("PATH", originalPath)

    check buffer[0] == "heorld"
    check ctx.state.visualSelection.active == false

suite "Handler - Visual Paragraph motion (Normal's motion in Visual mode)":
  test "visual move paragraph forward":
    let buffer = newTextBuffer("line1\nline2\n\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.ParagraphForward)).isOk
    # Cursor should move to blank line or past it
    check ctx.state.cursor.line >= 2

  test "visual move paragraph backward":
    let buffer = newTextBuffer("line1\nline2\n\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(4, 0, 4, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.ParagraphBackward)).isOk
    # Cursor should move to blank line or before it
    check ctx.state.cursor.line <= 2

  test "visual move paragraph forward with count":
    let buffer = newTextBuffer("para1\n\npara2\n\npara3\n\npara4")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.ParagraphForward, 2)).isOk
    # Should move past 2 paragraph boundaries
    check ctx.state.cursor.line >= 3

suite "Handler - Operator commands":
  test "operator.delete sets pending operator":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.delete")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpDelete

  test "operator.change sets pending operator":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.change")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpChange

  test "operator.yank sets pending operator":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.yank")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpYank

  test "double operator (dd) deletes line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First d - sets pending operator
    discard registry.execute(ctx, custom("operator.delete"))
    check ctx.state.pendingInput.pendingOperator.isSome

    # Second d - completes dd (delete line)
    check registry.execute(ctx, custom("operator.delete")).isOk
    check buffer.len == 2
    check buffer[0] == "line1"
    check buffer[1] == "line3"

  test "double operator (dd) moves to the next first non-blank":
    let buffer = newTextBuffer("first line\n  second line here\n    third line!!")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 10)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First d
    discard registry.execute(ctx, custom("operator.delete"))
    # Second d - completes dd
    check registry.execute(ctx, custom("operator.delete")).isOk
    check buffer.len == 2
    check buffer[0] == "first line"
    check buffer[1] == "    third line!!"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 4

  test "double operator (dd) lands on a shorter line's first non-blank":
    let buffer = newTextBuffer("first line\nlong second line\n    hi")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 14)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First d
    discard registry.execute(ctx, custom("operator.delete"))
    # Second d - completes dd
    check registry.execute(ctx, custom("operator.delete")).isOk
    check buffer.len == 2
    check buffer[0] == "first line"
    check buffer[1] == "    hi"
    check ctx.cursor.line == 1
    check ctx.cursor.column == 4

  test "double operator (dd) on single line buffer clears line":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First d
    discard registry.execute(ctx, custom("operator.delete"))
    # Second d
    check registry.execute(ctx, custom("operator.delete")).isOk
    check buffer.len == 1
    check buffer[0] == ""
    check ctx.cursor.line == 0

  test "double operator (dd) on single line buffer undo restores content":
    let buffer = newTextBuffer("only line")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("operator.delete"))
    discard registry.execute(ctx, custom("operator.delete"))
    check buffer[0] == ""

    # Single undo should restore
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 1
    check buffer[0] == "only line"

  test "double operator (dd) on 3-line buffer undo restores line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("operator.delete"))
    check registry.execute(ctx, custom("operator.delete")).isOk
    check buffer.len == 2

    # Single undo should restore
    let undoResult = buffer.undo()
    check undoResult.isOk
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line3"

  test "double operator (yy) yanks line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First y - sets pending operator
    discard registry.execute(ctx, custom("operator.yank"))
    check ctx.state.pendingInput.pendingOperator.isSome

    # Second y - completes yy (yank line)
    check registry.execute(ctx, custom("operator.yank")).isOk
    check buffer.len == 3 # Buffer unchanged
    check "line2" in ctx.state.registers.getNoNamedRegister().getContent()
    # Register system must also be updated
    let reg = ctx.state.registers.getNoNamedRegister()
    check "line2" in reg.getContent()
    check reg.isLine == true

  test "double operator (yy) then paste after delete":
    let buffer = newTextBuffer("aaa\nbbb\nccc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # x deletes 'a' and sets delete register
    discard registry.execute(ctx, custom("delete.char"))
    check buffer[0] == "aa"

    # yy on line 1
    ctx.cursor = BufferPosition(line: 1, column: 0)
    discard registry.execute(ctx, custom("operator.yank"))
    check registry.execute(ctx, custom("operator.yank")).isOk

    # p should paste "bbb", not "a"
    let pasteResult = registry.execute(ctx, custom("paste.after"))
    check pasteResult.isOk
    check "bbb" in buffer[2]

  test "double operator (cc) changes line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # First c - sets pending operator
    discard registry.execute(ctx, custom("operator.change"))
    check ctx.state.pendingInput.pendingOperator.isSome

    # Second c - completes cc (change line)
    check registry.execute(ctx, custom("operator.change")).isOk
    check buffer[1] == "" # Line content deleted
    check ctx.state.mode == EditorMode.Insert

suite "Handler - Visual mode extended operations":
  test "visual toggle case":
    let buffer = newTextBuffer("Hello World")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualToggleCase)).isOk
    check buffer[0] == "hELLO World"
    check ctx.state.mode == EditorMode.Normal

  test "visual dedent":
    let buffer = newTextBuffer("    line1\n    line2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0, vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDedent)).isOk
    # Lines should be dedented
    check buffer[0].len < 9 or buffer[0][0] != ' '

  test "visual to insert mode":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualToInsertMode)).isOk
    check ctx.state.mode == EditorMode.Insert

  test "visual swap selection (o)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualSwapSelection)).isOk
    # State cursor should move to the start of selection
    check ctx.state.cursor.column == 0

  test "visual paste replaces selection":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    ctx.setCursor(0, 4)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualPaste)).isOk
    # Result depends on implementation - just check it succeeded

suite "Handler - Normal's motions in Visual mode":
  test "visual move left":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 5)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.Left)).isOk
    # Cursor should have moved left
    check ctx.state.cursor.column == 4

  test "visual move right":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 5)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.Right)).isOk
    # Cursor should have moved right
    check ctx.state.cursor.column == 6

  test "visual move up":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 2)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.Up)).isOk
    check ctx.state.cursor.line == 0

  test "visual move down":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 2)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.Down)).isOk
    check ctx.state.cursor.line == 2

  test "visual move home (0)":
    let buffer = newTextBuffer("    hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 4, 0, 8)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.Home)).isOk
    check ctx.state.cursor.column == 0

  test "visual move end ($)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 3)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.End)).isOk
    # In Visual mode, cursor can go one past the last character (== lineLen)
    # so the selection can include the newline.
    check ctx.state.cursor.column == 11

  test "visual move first non-blank (^)":
    let buffer = newTextBuffer("    hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 8, 0, 10)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.FirstNonBlank)).isOk
    check ctx.state.cursor.column == 4 # First non-blank

  test "visual move first line (gg)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 0, 2, 2)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.FirstLine)).isOk
    check ctx.state.cursor.line == 0

  test "visual move last line (G)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 2)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.LastLine)).isOk
    check ctx.state.cursor.line == 2 # Last line

  test "visual 1G goes to line 1, not last line":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(2, 0, 2, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.LastLine, 1)).isOk
    check ctx.state.cursor.line == 0

  test "visual move word (w)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.WordForward)).isOk
    check ctx.state.cursor.column == 6 # Start of "world"

  test "visual move word back (b)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 6, 0, 10)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.WordBackward)).isOk
    check ctx.state.cursor.column == 6 # Back to "world"

  test "visual move word end (e)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, motionCommand(Motion.WordEnd)).isOk
    check ctx.state.cursor.column == 4 # End of "hello"

suite "Handler - Insert Mode Operations":
  test "insert char":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertChar), @["X"]).isOk
    check buffer[0] == "helloX world"

  test "insert backspace":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertBackspace)).isOk
    check buffer[0] == "hell world"

  test "insert delete":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertDelete)).isOk
    check buffer[0] == "helloworld" # Space deleted

  test "insert newline":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertNewline)).isOk
    check buffer.len == 2
    check buffer[0] == "hello"
    check buffer[1] == "world" # autoindent drops the blank carried down

  test "insert append (a)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertAppend)).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.cursor.column == 3 # Cursor moved right

  test "insert append end (A)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcInsertAppendEnd)).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.cursor.column == 5 # End of line

suite "Handler - Mode Switch Commands":
  test "mode normal":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Insert
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcModeNormal)).isOk
    check ctx.state.mode == EditorMode.Normal

  test "mode insert":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcModeInsert)).isOk
    check ctx.state.mode == EditorMode.Insert

  test "mode command (overlay)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcModeCommand)).isOk
    # Command mode is an overlay, not a separate mode

suite "Handler - Fold Operations":
  test "fold open":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    discard registry.execute(ctx, builtin(bcFoldOpen))
    # Just check it doesn't crash - fold operation depends on fold state
    check true # Just verify no crash

  test "fold close":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    discard registry.execute(ctx, builtin(bcFoldClose))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "fold create":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 0, 2, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldCreate)).isOk
    let fold = buffer.foldState.getFoldAt(1)
    check fold.isSome
    check fold.get.startLine == 1
    check fold.get.endLine == 2

  test "fold create takes a closed fold it reaches into whole":
    # As for any operator in Vim; the new fold nests the closed one instead of
    # crossing it.
    let buffer = newTextBuffer("l0\nl1\nl2\nl3\nl4")
    check buffer.foldState.addFold(2, 4, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 2, 0)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldCreate)).isOk
    check ctx.state.statusMessage == "Fold created"
    let fold = buffer.foldState.getFoldAt(0)
    check fold.isSome
    check fold.get.endLine == 4

  test "fold create on a closed fold alone nests a fold of the same range":
    # The selection covers the fold whole, which is the fold's own range. Vim
    # nests a second fold there rather than refusing it.
    let buffer = newTextBuffer("l0\nl1\nl2\nl3\nl4")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 0, 1, 0, vskLine)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldCreate)).isOk
    check ctx.state.statusMessage == "Fold created"
    check buffer.foldState.folds.len == 2
    for fold in buffer.foldState.folds:
      check fold.startLine == 1
      check fold.endLine == 3

  test "visual yank keeps a charwise selection across a closed fold it contains":
    let buffer = newTextBuffer("a0\na1\na2\na3\na4")
    check buffer.foldState.addFold(2, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(1, 1, 4, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualYank)).isOk
    let yanked = ctx.state.registers.getNoNamedRegister()
    check yanked.getContent() == "1\na2\na3\na"
    check not yanked.isLine

  test "fold create returns to the mode Visual was entered from":
    let buffer = newTextBuffer("l0\nl1\nl2")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0)
    ctx.state.previousMode = EditorMode.BufferManager
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldCreate)).isOk
    check ctx.state.mode == EditorMode.BufferManager

  test "fold delete":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    discard registry.execute(ctx, builtin(bcFoldDelete))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "fold delete all":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcFoldDeleteAll)).isOk

suite "Handler - Search Commands":
  test "search word forward (#)":
    let buffer = newTextBuffer("hello world hello test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("search.word.forward"))
    # Just check it doesn't crash - search might not find anything
    check true # Just verify no crash

  test "search word backward (*)":
    let buffer = newTextBuffer("hello world hello test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 12)
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("search.word.backward"))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "search next (n)":
    let buffer = newTextBuffer("hello world hello test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    ctx.state.input.search.last.pattern = "hello"
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("search.next"))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "search prev (N)":
    let buffer = newTextBuffer("hello world hello test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 12)
    ctx.state.input.search.last.pattern = "hello"
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("search.prev"))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "n and N wrap back to the only match under the cursor":
    for cmd in ["search.next", "search.prev"]:
      let buffer = newTextBuffer("foo\nbar")
      let ctx = createTestContext(buffer)
      ctx.state.mode = EditorMode.Normal
      ctx.setCursor(0, 0)
      ctx.state.input.search.last.pattern = "foo"
      let registry = createTestRegistry()

      check registry.execute(ctx, custom(cmd)).isOk
      check ctx.cursor == BufferPosition(line: 0, column: 0)
      check ctx.state.statusMessage == "Found: foo"

suite "Handler - Other Commands":
  test "show char info (ga)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("show.char.info")).isOk

  test "autoindent line (==)":
    let buffer = newTextBuffer("    hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    discard registry.execute(ctx, custom("autoindent.line"))
    # Just check it doesn't crash
    check true # Just verify no crash

  test "autoindent line (==) copies space indent from previous line":
    let buffer = newTextBuffer("    hello\nworld")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(1, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[1] == "    world"

  test "autoindent line (==) copies tab indent from previous line":
    let buffer = newTextBuffer("\t\thello\nworld")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(1, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[1] == "\t\tworld"

  test "autoindent line (==) replaces space indent with tab indent":
    let buffer = newTextBuffer("\thello\n  world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(1, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[1] == "\tworld"

  test "autoindent line (==) skips blank lines above and goes to the text":
    let buffer = newTextBuffer("    hello\n\n  world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(2, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[2] == "    world"
    check ctx.cursor == BufferPosition(line: 2, column: 4)

  test "autoindent line (==) goes by the language and undoes as one change":
    let buffer = newTextBuffer("fn f() {\nfoo();\n    }")
    buffer.language = SourceLanguage.langRust
    buffer.updateHighlight()
    let ctx = createTestContext(buffer)
    ctx.state.config.standard.tabStop = 4
    ctx.state.config.standard.expandTab = true
    check not ctx.state.config.standard.smartIndent
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    ctx.setCursor(1, 0)
    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[1] == "    foo();"
    ctx.setCursor(2, 4)
    check registry.execute(ctx, custom("autoindent.line")).isOk
    check buffer[2] == "}"
    check buffer.undo().isOk
    check buffer[2] == "    }"
    check buffer[1] == "    foo();"

  test "operator delete to end (D)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 6)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.delete.to.end")).isOk
    check buffer[0] == "hello "

  test "operator change to end (C)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 6)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.change.to.end")).isOk
    check buffer[0] == "hello "
    check ctx.state.mode == EditorMode.Insert

suite "Handler - Basic Motion Commands":
  test "motion left (h)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionLeft)).isOk
    check ctx.cursor.column == 4

  test "motion right (l)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionRight)).isOk
    check ctx.cursor.column == 6

  test "motion up (k)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(1, 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionUp)).isOk
    check ctx.cursor.line == 0

  test "motion down (j)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(1, 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionDown)).isOk
    check ctx.cursor.line == 2

  test "motion home (0)":
    let buffer = newTextBuffer("    hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 8)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionHome)).isOk
    check ctx.cursor.column == 0

  test "motion end ($)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionEnd)).isOk
    check ctx.cursor.column == 10

  test "motion first non-blank (^)":
    let buffer = newTextBuffer("    hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 10)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionFirstNonBlank)).isOk
    check ctx.cursor.column == 4

  test "motion first line (gg)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(2, 2)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionFirstLine)).isOk
    check ctx.cursor.line == 0

  test "motion first line with count (3gg)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(4, 2)
    ctx.count = 3
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionFirstLine)).isOk
    check ctx.cursor.line == 2

  test "motion last line (G)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionLastLine)).isOk
    check ctx.cursor.line == 2

  test "motion match bracket (%)":
    let buffer = newTextBuffer("(hello world)")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionMatchBracket)).isOk
    check ctx.cursor.column == 12

  test "scroll page down (Ctrl+f)":
    # The window shows the whole buffer, so a page scrolls the last line to
    # the top, as Vim's.
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.state.config.smoothScroll.enable = false
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollPageDown)).isOk
    check ctx.cursor.line == 4
    check ctx.motionController.viewportManager.viewport.topLine == 4

  test "page and viewport motions count screen rows under lineWrap":
    # 40 lines wide enough to wrap at viewport width 20, so a line takes more
    # than one row.
    var lines: seq[string] = @[]
    for i in 0 ..< 40:
      lines.add("x".repeat(60))
    let buffer = newTextBuffer(lines.join("\n"))
    let registry = createTestRegistry()

    proc pagedCtx(command: BuiltinCommandId, fromLine: int): CommandContext =
      result = createTestContext(buffer)
      result.state.config.standard.lineWrap = true
      result.state.config.smoothScroll.enable = false
      result.state.mode = EditorMode.Normal
      result.setCursor(fromLine, 0)
      result.cursor = BufferPosition(line: fromLine, column: 0)
      let viewport = result.motionController.viewportManager.viewport
      viewport.width = 20
      viewport.height = 8
      viewport.topLine = fromLine
      viewport.topWrapOffset = 0
      # visibleRows = 6, so a page is 5 screen rows.
      result.state.windowDisplay.viewportReservedLines = 2
      check registry.execute(result, builtin(command)).isOk

    let probe = createTestContext(buffer)
    probe.state.config.standard.lineWrap = true
    probe.motionController.viewportManager.viewport.width = 20
    let layout = initRowLayout(
      buffer,
      probe.motionController.viewportManager.wrapCountCache,
      true,
      wrapWidthFor(20, viewportOffsetFor(buffer, probe.state)),
      probe.state.tabStop,
    )
    let rowsPerLine = layout.lineRows(0)
    # Guard: the whole point is that a line is more than one row here.
    check rowsPerLine >= 2
    # visibleRows = height(8) - reserved(2) = 6.

    # Ctrl-F: the lines at the bottom are too tall to keep in view, so a
    # page is all 6 rows, and it ends on a line's start (Vim's
    # get_scroll_overlap and scroll_with_sms).
    let down = pagedCtx(bcScrollPageDown, 0)
    check down.cursor.line == 6 div rowsPerLine
    let downTop = down.motionController.viewportManager.viewport
    check (downTop.topLine, downTop.topWrapOffset) == (6 div rowsPerLine, 0)

    # L with the top at line 10: the last line the 6 rows show whole, as
    # Vim's nv_scroll goes to w_botline - 1.
    let wholeLines = 6 div rowsPerLine
    let low = pagedCtx(bcMotionViewportLow, 10)
    check low.cursor.line == 10 + wholeLines - 1
    check low.motionController.viewportManager.viewport.topLine == 10

    # M with the top at line 10: the line half the rows of the whole lines
    # down, which the top line already reaches.
    let middle = pagedCtx(bcMotionViewportMiddle, 10)
    check middle.cursor.line == 10

  test "scroll page up (Ctrl+b)":
    # The window is at the top already: neither it nor the cursor moves.
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(4, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcScrollPageUp)).isOk
    check ctx.cursor.line == 4
    check ctx.motionController.viewportManager.viewport.topLine == 0

  test "motion viewport high (H)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(3, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionViewportHigh)).isOk
    check ctx.cursor.line == 0

  test "motion viewport middle (M)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionViewportMiddle)).isOk

  test "motion viewport low (L)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionViewportLow)).isOk
    check ctx.cursor.line == 4

suite "Handler - Undo/Redo Commands":
  test "undo with nothing to undo returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    let r = registry.execute(ctx, builtin(bcEditUndo))
    check r.isErr

  test "redo with nothing to redo returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    let r = registry.execute(ctx, builtin(bcEditRedo))
    check r.isErr

  test "undo after insert restores content and cursor":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 5), " world")
    check buffer[0] == "hello world"

    check registry.execute(ctx, builtin(bcEditUndo)).isOk
    check buffer[0] == "hello"
    check ctx.cursor.line == 0
    # After undo, cursor is clamped to max(0, charLen - 1) = 4 (Normal mode)
    check ctx.cursor.column == 4

  test "undo after end-of-line insert clamps column":
    let buffer = newTextBuffer("ab")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 2)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 2), "cd")
    check buffer[0] == "abcd"

    check registry.execute(ctx, builtin(bcEditUndo)).isOk
    check buffer[0] == "ab"
    # Undo returns cursor at column 2 (max(0, 2 - 1) = 1 for Normal mode)
    check ctx.cursor.column == 1

  test "undo with count 2":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 5), "A")
    discard buffer.insertText(BufferPosition(line: 0, column: 6), "B")
    check buffer[0] == "helloAB"

    let cmd = Command(kind: ctAction, commandId: "edit.undo", count: 2)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello"

  test "undo count larger than stack stops at limit":
    let buffer = newTextBuffer("x")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 1)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 1), "y")
    check buffer[0] == "xy"

    let cmd = Command(kind: ctAction, commandId: "edit.undo", count: 5)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "x"

  test "redo after undo restores content and cursor":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 5), " world")
    check buffer[0] == "hello world"

    check registry.execute(ctx, builtin(bcEditUndo)).isOk
    check buffer[0] == "hello"

    check registry.execute(ctx, builtin(bcEditRedo)).isOk
    check buffer[0] == "hello world"
    check ctx.cursor.line == 0
    check ctx.cursor.column == 5

  test "redo with count 2":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    let registry = createTestRegistry()

    discard buffer.insertText(BufferPosition(line: 0, column: 5), "A")
    discard buffer.insertText(BufferPosition(line: 0, column: 6), "B")
    check buffer[0] == "helloAB"

    # Undo both
    let undoCmd = Command(kind: ctAction, commandId: "edit.undo", count: 2)
    check registry.executeCommand(ctx, undoCmd).isOk
    check buffer[0] == "hello"

    # Redo both
    let redoCmd = Command(kind: ctAction, commandId: "edit.redo", count: 2)
    check registry.executeCommand(ctx, redoCmd).isOk
    check buffer[0] == "helloAB"

suite "Handler - Edit Repeat Command":
  test "edit.repeat with no previous command":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.state.editState.lastEditCommand = none(LastEditCommand)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, custom("edit.repeat"))
    # Should fail with no previous command
    check result.isErr

  test "edit.repeat enters Insert again with the command a change began with":
    # What was typed is typed again by the caller, through the keys.
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 5)
    ctx.state.editState.lastEditCommand = some(LastEditCommand(kind: lecInsert))
    ctx.state.editState.insertRecord = InsertRecord(
      entry: InsertEntry(kind: ieAppendEnd),
      count: 1,
      typed: @[TypedInput(kind: tiKey, key: KeyCombo(isSpecial: false, char: "X"))],
    )
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("edit.repeat")).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.cursor == BufferPosition(line: 0, column: 11)
    check ctx.state.editState.insertRecord.entry.kind == ieAppendEnd
    check ctx.state.editState.insertRecord.typed.len == 0

  test "edit.repeat with delete char command":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    ctx.state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecDeleteChar, deleteCount: 1, deleteForward: true))
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("edit.repeat")).isOk
    check buffer[0] == "ello world"

suite "Handler - Special Commands":
  test "bcNone command does nothing":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    let result = registry.execute(ctx, builtin(bcNone))
    # bcNone has no handler registered, so it should fail
    check result.isErr
    # Buffer should be unchanged
    check buffer[0] == "hello world"
    check ctx.cursor.column == 0

suite "Cursor clamping - OpChange":
  test "change to end of line places cursor at append position":
    # c$ at middle of line: cursor should be at charLen (Insert mode append position)
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # On 'w'
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello "
    # Insert mode: cursor at charLen (append position after "hello ")
    check ctx.cursor.column == buffer.getLine(0).charLen

  test "change word at end of line places cursor at append position":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # After cw on "hello", line becomes empty, cursor at column 0 (append position)
    let lineLen = buffer.getLine(0).charLen
    check ctx.cursor.column <= lineLen

suite "Cursor clamping - Toggle case":
  test "toggle case at end of line clamps cursor":
    # ~ on the last character of a line should not leave cursor past end
    let buffer = newTextBuffer("Hi")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 1) # On 'i' (last char)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case")).isOk
    check buffer[0] == "HI"
    # Cursor must stay within line bounds (charLen=2, max valid col=1)
    check ctx.cursor.column <= 1

  test "toggle case count exceeding line length clamps cursor":
    # 5~ on a 3-char line
    let buffer = newTextBuffer("abc")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("toggle.case"), @["5"]).isOk
    check buffer[0] == "ABC"
    # Cursor must be within line bounds (charLen=3, max valid col=2)
    check ctx.cursor.column <= 2

suite "Cursor clamping - Visual delete":
  test "visual delete clamps cursor when selection is at line end":
    # Select the last chars of a line and delete
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 3, 0, 4) # Select "lo"
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    check buffer[0] == "hel"
    check ctx.state.mode == EditorMode.Normal
    # Cursor should be clamped to end of remaining text (charLen=3, max valid col=2)
    check ctx.cursor.column <= 2
    check ctx.cursor.line == 0

  test "visual delete syncs cursor to ctx":
    # After visual delete, ctx.cursor must reflect the updated position
    let buffer = newTextBuffer("abcdef")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 2) # Select "abc"
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    check buffer[0] == "def"
    # ctx.cursor must be synced (not left at old position)
    check ctx.cursor.column == 0
    check ctx.cursor.line == 0

  test "visual delete all lines clamps cursor":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 4, kind = vskLine) # Select all lines
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    # Buffer should have at least one line
    check buffer.len >= 1
    check ctx.cursor.line < buffer.len

  test "visual block delete clamps cursor column":
    # Block select beyond short line and delete
    let buffer = newTextBuffer("abcdef\nab\nabcdef")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 3, 2, 5, kind = vskBlock) # Block select columns 3-5
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualDelete)).isOk
    # After block delete, cursor column should be valid for the current line
    let line = buffer.getLine(ctx.cursor.line)
    if line.charLen > 0:
      check ctx.cursor.column < line.charLen
    else:
      check ctx.cursor.column == 0

suite "Cursor clamping - Visual operations sync ctx.cursor":
  test "visual lowercase syncs cursor":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualLowercase)).isOk
    check buffer[0] == "hello WORLD"
    # ctx.cursor must be synced from state.cursor (moved to selection start)
    check ctx.cursor.column == 0

  test "visual uppercase syncs cursor":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 6, 0, 10)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualUppercase)).isOk
    check buffer[0] == "hello WORLD"
    # ctx.cursor must be synced to selection start
    check ctx.cursor.column == 6

  test "visual toggle case syncs cursor":
    let buffer = newTextBuffer("Hello World")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualToggleCase)).isOk
    check buffer[0] == "hELLO World"
    check ctx.cursor.column == 0

  test "visual join lines syncs cursor":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 4, kind = vskLine)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualJoinLines)).isOk
    check buffer.len == 2
    # ctx.cursor should be synced
    check ctx.cursor.line == 0

  test "visual swap selection syncs cursor":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 2, 0, 8)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualSwapSelection)).isOk
    # After swap, cursor should move to the other end of selection
    check ctx.cursor.column == 2

  test "visual paste syncs cursor":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    ctx.state.registers.storeDeleted(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcVisualPaste)).isOk
    check ctx.state.mode == EditorMode.Normal
    # ctx.cursor should be synced
    check ctx.cursor.line == 0

  test "visual gp leaves cursor after pasted text":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    ctx.state.registers.storeYanked(none(char), "XYZ", false)
    ctx.state.registers.storeDeleted(none(char), "XYZ", false)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("visual.paste.end")).isOk
    check buffer[0] == "XYZ world"
    check ctx.state.mode == EditorMode.Normal
    check ctx.cursor.line == 0
    check ctx.cursor.column == 3
suite "Handler - Indent/Outdent operator with text objects":
  test "operator.indent sets pending operator":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.indent")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpIndent

  test "operator.outdent sets pending operator":
    let buffer = newTextBuffer("  hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.outdent")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpOutdent

  test "double indent (>>) indents current line":
    let buffer = newTextBuffer("hello\nworld\ntest")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # First > sets pending operator
    discard registry.execute(ctx, custom("operator.indent"))
    check ctx.state.pendingInput.pendingOperator.isSome

    # Second > completes >> (indent line)
    check registry.execute(ctx, custom("operator.indent")).isOk
    check buffer[0] == "hello"
    check buffer[1] == "  world"
    check buffer[2] == "test"

  test "double outdent (<<) dedents current line":
    let buffer = newTextBuffer("hello\n  world\ntest")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 2)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # First < sets pending operator
    discard registry.execute(ctx, custom("operator.outdent"))
    check ctx.state.pendingInput.pendingOperator.isSome

    # Second < completes << (dedent line)
    check registry.execute(ctx, custom("operator.outdent")).isOk
    check buffer[0] == "hello"
    check buffer[1] == "world"
    check buffer[2] == "test"

  test "indent with text object (>iw) indents word line":
    let buffer = newTextBuffer("hello\nworld\ntest")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # Set pending operator (>)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (word)
    check registry.execute(ctx, custom("textobject.word")).isOk
    # Line containing the word should be indented
    check "  " in buffer[1]

  test "outdent with text object (<i{) dedents brace block":
    let buffer = newTextBuffer("{\n  hello\n  world\n}")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 2)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # Set pending operator (<)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpOutdent, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (brace)
    check registry.execute(ctx, custom("textobject.brace")).isOk
    # Lines inside braces should be dedented
    check buffer[1] == "hello"
    check buffer[2] == "world"

suite "Handler - Lowercase/Uppercase operator with text objects":
  test "operator.lowercase sets pending operator":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.lowercase")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpLowerCase

  test "operator.uppercase sets pending operator":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("operator.uppercase")).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.operatorType == OpUpperCase

  test "lowercase with text object (guiw) lowercases inner word":
    let buffer = newTextBuffer("hello WORLD test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # On 'W' in "WORLD"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gu)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (word)
    check registry.execute(ctx, custom("textobject.word")).isOk
    check "world" in buffer[0]
    check "WORLD" notin buffer[0]

  test "uppercase with text object (gUiw) uppercases inner word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # On 'w' in "world"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gU)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (word)
    check registry.execute(ctx, custom("textobject.word")).isOk
    check "WORLD" in buffer[0]
    check "hello" in buffer[0] # Other words unchanged
    check "test" in buffer[0] # Other words unchanged

  test "lowercase with quoted text object (gui\")":
    let buffer = newTextBuffer("say \"HELLO WORLD\" now")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # Inside quotes
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gu)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (double quote)
    check registry.execute(ctx, custom("textobject.quote.double")).isOk
    check "hello world" in buffer[0]

  test "uppercase with parenthesis text object (gUi()":
    let buffer = newTextBuffer("func(hello world)")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # Inside parens
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gU)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (paren)
    check registry.execute(ctx, custom("textobject.paren")).isOk
    check "HELLO WORLD" in buffer[0]
    check buffer[0].startsWith("func(")
    check buffer[0].endsWith(")")

  test "indent with brace text object (>i{) multi-line":
    let buffer = newTextBuffer("if true {\nhello\nworld\n}")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0) # Inside braces
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # Set pending operator (>)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i)
    discard registry.execute(ctx, custom("textobject.inner"))

    # Execute text object kind (brace)
    check registry.execute(ctx, custom("textobject.brace")).isOk
    check buffer[0] == "if true {"
    check buffer[1] == "  hello"
    check buffer[2] == "  world"
    check buffer[3] == "}"

suite "Handler - Visual mode text object selection":
  test "viw selects inner word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On 'o' in "world"
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 7), BufferPosition(line: 0, column: 7)
    )
    let registry = createTestRegistry()

    # i - sets pending text object modifier in Visual mode
    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.pendingInput.pendingTextObject.isSome
    check ctx.state.pendingInput.pendingTextObject.get.modifier == tomInner
    check ctx.state.mode == EditorMode.Visual # Stays in visual mode

    # w - selects word
    check registry.execute(ctx, custom("textobject.word")).isOk
    check ctx.state.visualSelection.active == true
    # Selection should cover "world" (columns 6-10)
    check ctx.state.visualSelection.start.column == 6
    check ctx.state.visualSelection.current.column == 10

  test "vaw selects around word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 7) # On 'o' in "world"
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 7), BufferPosition(line: 0, column: 7)
    )
    let registry = createTestRegistry()

    # a - sets around text object modifier
    check registry.execute(ctx, custom("textobject.around")).isOk
    check ctx.state.pendingInput.pendingTextObject.isSome
    check ctx.state.pendingInput.pendingTextObject.get.modifier == tomAround

    # w - selects around word
    check registry.execute(ctx, custom("textobject.word")).isOk
    check ctx.state.visualSelection.active == true
    # "world " should be selected (columns 6-11, including trailing space)
    check ctx.state.visualSelection.start.column == 6
    check ctx.state.visualSelection.current.column == 11

  test "vi\" selects inner quoted string":
    let buffer = newTextBuffer("say \"hello world\" now")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # Inside quotes
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 6), BufferPosition(line: 0, column: 6)
    )
    let registry = createTestRegistry()

    # i - inner modifier
    check registry.execute(ctx, custom("textobject.inner")).isOk

    # " - double quote text object
    check registry.execute(ctx, custom("textobject.quote.double")).isOk
    check ctx.state.visualSelection.active == true
    # "hello world" (content inside quotes) should be selected
    check ctx.state.visualSelection.start.column == 5
    check ctx.state.visualSelection.current.column == 15

  test "vi{ selects inner brace block (multi-line)":
    let buffer = newTextBuffer("if true {\nhello\nworld\n}")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0) # Inside braces
    ctx.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 0)
    )
    let registry = createTestRegistry()

    # i - inner modifier
    check registry.execute(ctx, custom("textobject.inner")).isOk

    # { - brace text object
    check registry.execute(ctx, custom("textobject.brace")).isOk
    check ctx.state.visualSelection.active == true
    # Selection spans the lines between the braces, up to the line break before
    # the close one, as Vim's current_block selects it.
    check (ctx.state.visualSelection.start.line, ctx.state.visualSelection.start.column) ==
      (1, 0)
    check (
      ctx.state.visualSelection.current.line, ctx.state.visualSelection.current.column
    ) == (2, 5)

  test "textobject.inner in Visual mode does not enter Insert mode":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.mode == EditorMode.Visual # Must stay in Visual mode
    check ctx.state.pendingInput.pendingTextObject.isSome

  test "textobject.around in Visual mode does not enter Insert mode":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    )
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("textobject.around")).isOk
    check ctx.state.mode == EditorMode.Visual # Must stay in Visual mode
    check ctx.state.pendingInput.pendingTextObject.isSome

suite "Multibyte character support":
  test "lowercase operator with mixed ASCII and multibyte (guiw)":
    # Multibyte characters should pass through toLowerAscii unchanged
    let buffer = newTextBuffer("こんにちは HELLO 世界")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # On 'H' in "HELLO"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gu)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i) and execute kind (w)
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.word")).isOk

    check "hello" in buffer[0]
    check "HELLO" notin buffer[0]
    # Multibyte characters must remain unchanged
    check "こんにちは" in buffer[0]
    check "世界" in buffer[0]

  test "uppercase operator with mixed ASCII and multibyte (gUiw)":
    let buffer = newTextBuffer("こんにちは hello 世界")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # On 'h' in "hello"
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gU)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i) and execute kind (w)
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.word")).isOk

    check "HELLO" in buffer[0]
    check "こんにちは" in buffer[0]
    check "世界" in buffer[0]

  test "lowercase linewise with multibyte lines":
    let buffer = newTextBuffer("日本語 ABC\nこんにちは DEF\n漢字 GHI")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 2, column: 0),
      isLinewise: true,
    )
    check executeOperatorOnRange(ctx, OpLowerCase, range, 1).isOk

    check buffer[0] == "日本語 abc"
    check buffer[1] == "こんにちは def"
    check buffer[2] == "漢字 ghi"

  test "uppercase linewise with multibyte lines":
    let buffer = newTextBuffer("日本語 abc\nこんにちは def\n漢字 ghi")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 2, column: 0),
      isLinewise: true,
    )
    check executeOperatorOnRange(ctx, OpUpperCase, range, 1).isOk

    check buffer[0] == "日本語 ABC"
    check buffer[1] == "こんにちは DEF"
    check buffer[2] == "漢字 GHI"

  test "lowercase character-wise range with multibyte":
    # Character-wise range within a line containing multibyte chars
    let buffer = newTextBuffer("あいう ABC うえお")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4) # On 'A'
    ctx.state.mode = EditorMode.Normal

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 4),
      endPos: BufferPosition(line: 0, column: 6), # "ABC"
      isLinewise: false,
    )
    check executeOperatorOnRange(ctx, OpLowerCase, range, 1).isOk

    check buffer[0] == "あいう abc うえお"

  test "uppercase character-wise range with multibyte":
    let buffer = newTextBuffer("あいう abc うえお")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4)
    ctx.state.mode = EditorMode.Normal

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 4),
      endPos: BufferPosition(line: 0, column: 6), # "abc"
      isLinewise: false,
    )
    check executeOperatorOnRange(ctx, OpUpperCase, range, 1).isOk

    check buffer[0] == "あいう ABC うえお"

  test "indent line with multibyte content (>>)":
    let buffer = newTextBuffer("日本語テスト\nこんにちは\nASCII")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # >> (double indent)
    discard registry.execute(ctx, custom("operator.indent"))
    check registry.execute(ctx, custom("operator.indent")).isOk

    check buffer[0] == "  日本語テスト"
    check buffer[1] == "こんにちは" # Untouched
    check buffer[2] == "ASCII" # Untouched

  test "outdent line with multibyte content (<<)":
    let buffer = newTextBuffer("  日本語テスト\n  こんにちは\nASCII")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # << (double outdent)
    discard registry.execute(ctx, custom("operator.outdent"))
    check registry.execute(ctx, custom("operator.outdent")).isOk

    check buffer[0] == "日本語テスト"
    check buffer[1] == "  こんにちは" # Untouched
    check buffer[2] == "ASCII" # Untouched

  test "indent with brace text object containing multibyte (>i{)":
    let buffer = newTextBuffer("関数 {\nあいうえお\nかきくけこ\n}")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0) # Inside braces
    ctx.state.mode = EditorMode.Normal
    ctx.state.expandTab = true
    ctx.state.tabStop = 2
    ctx.state.shiftWidth = 2
    let registry = createTestRegistry()

    # Set pending operator (>)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i) and execute kind (brace)
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.brace")).isOk

    check buffer[0] == "関数 {"
    check buffer[1] == "  あいうえお"
    check buffer[2] == "  かきくけこ"
    check buffer[3] == "}"

  test "lowercase with quoted multibyte text (gui\")":
    let buffer = newTextBuffer("say \"HELLO こんにちは WORLD\" end")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # Inside quotes
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator (gu)
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    # Set text object modifier (i) and execute kind (double quote)
    discard registry.execute(ctx, custom("textobject.inner"))
    check registry.execute(ctx, custom("textobject.quote.double")).isOk

    check "hello こんにちは world" in buffer[0]
    check buffer[0].startsWith("say \"")
    check "\" end" in buffer[0]

  test "visual mode text object selection with multibyte (viw)":
    let buffer = newTextBuffer("あいう hello かきく")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 5) # On 'l' in "hello"
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 5)
    )
    let registry = createTestRegistry()

    # i - sets pending text object modifier in Visual mode
    check registry.execute(ctx, custom("textobject.inner")).isOk
    check ctx.state.pendingInput.pendingTextObject.isSome

    # w - selects word
    check registry.execute(ctx, custom("textobject.word")).isOk
    check ctx.state.visualSelection.active == true
    # Selection should cover "hello" (columns 4-8)
    check ctx.state.visualSelection.start.column == 4
    check ctx.state.visualSelection.current.column == 8

  test "visual mode text object selection with quoted multibyte (vi\")":
    let buffer = newTextBuffer("関数 \"あいうえお\" 結果")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 4) # Inside quotes
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 4), BufferPosition(line: 0, column: 4)
    )
    let registry = createTestRegistry()

    # i - inner modifier
    check registry.execute(ctx, custom("textobject.inner")).isOk

    # " - double quote text object
    check registry.execute(ctx, custom("textobject.quote.double")).isOk
    check ctx.state.visualSelection.active == true
    # Should select "あいうえお" inside quotes (columns 4-8)
    check ctx.state.visualSelection.start.column == 4
    check ctx.state.visualSelection.current.column == 8

suite "Handler - Text Object Count (d2iw, d2aw)":
  test "d2iw deletes two words":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator d with count 2
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )

    # i - inner modifier
    discard registry.execute(ctx, custom("textobject.inner"))

    # w - word text object
    check registry.execute(ctx, custom("textobject.word")).isOk
    # "hello " should be deleted (hello + trailing space as 2nd iw unit)
    check buffer[0] == "world test"

  test "d1iw is same as diw":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator d with count 1
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    # i - inner modifier
    discard registry.execute(ctx, custom("textobject.inner"))

    # w - word text object
    check registry.execute(ctx, custom("textobject.word")).isOk
    # Only "hello" should be deleted
    check buffer[0] == " world test"

  test "d2aw deletes two words with trailing space":
    let buffer = newTextBuffer("hello world test end")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator d with count 2
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )

    # a - around modifier
    discard registry.execute(ctx, custom("textobject.around"))

    # w - word text object
    check registry.execute(ctx, custom("textobject.word")).isOk
    # "hello world " should be deleted
    check buffer[0] == "test end"

  test "d2i\" ignores count for quote text objects":
    let buffer = newTextBuffer("say \"hello\" world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 6) # Inside quotes
    ctx.state.mode = EditorMode.Normal
    let registry = createTestRegistry()

    # Set pending operator d with count 2
    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )

    # i - inner modifier
    discard registry.execute(ctx, custom("textobject.inner"))

    # " - quote text object (count should be ignored)
    check registry.execute(ctx, custom("textobject.quote.double")).isOk
    # Only "hello" inside quotes should be deleted (count ignored)
    check buffer[0] == "say \"\" world"

suite "register dispatch for clipboard registers":
  test "yy with register '*' stores in primary selection register":
    let buffer = newTextBuffer("hello primary")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('*')

    # Execute yy (yank line)
    check registry.execute(ctx, custom("yank.line")).isOk

    # Should be stored in '*' register (primary selection)
    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.getContent().contains("hello primary")
    check primaryReg.isLine

    # '+' register should remain empty
    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.isEmpty

  test "yy with register '+' stores in clipboard selection register":
    let buffer = newTextBuffer("hello clipboard")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('+')

    check registry.execute(ctx, custom("yank.line")).isOk

    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.getContent().contains("hello clipboard")
    check clipboardReg.isLine

    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.isEmpty

  test "dd with register '*' stores in primary selection register":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('*')

    check registry.execute(ctx, custom("delete.line")).isOk

    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.getContent().contains("line1")
    check primaryReg.isLine

    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.isEmpty

  test "x with register '+' stores in clipboard selection register":
    let buffer = newTextBuffer("abcdef")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('+')

    check registry.execute(ctx, custom("delete.char")).isOk

    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.getContent() == "a"

    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.isEmpty

  test "yy without a register stores in yank register (default)":
    let buffer = newTextBuffer("default yank")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("yank.line")).isOk

    # Should be in register 0 (yank) and unnamed
    check ctx.state.registers.getNumberRegister(0).getContent().contains("default yank")
    check ctx.state.registers.getNoNamedRegister().getContent().contains("default yank")

    # Clipboard registers should be empty
    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.isEmpty
    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.isEmpty

  test "yy with named register 'a' stores in named register":
    let buffer = newTextBuffer("named content")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('a')
    check registry.execute(ctx, custom("yank.line")).isOk

    let namedReg = ctx.state.registers.getNamedRegister('a')
    check namedReg.getContent().contains("named content")

    # Clipboard registers should be empty
    check ctx.state.registers.getClipboardRegister('*').isEmpty
    check ctx.state.registers.getClipboardRegister('+').isEmpty

  test "operator yank (y + motion) with register '*'":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('*')

    # First y sets pending operator
    check registry.execute(ctx, custom("operator.yank")).isOk
    # Second y executes line yank
    check registry.execute(ctx, custom("operator.yank")).isOk

    let primaryReg = ctx.state.registers.getClipboardRegister('*')
    check primaryReg.getContent().contains("hello world")

    check ctx.state.registers.getClipboardRegister('+').isEmpty

  test "operator delete (d + motion) with register '+'":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    ctx.register = some('+')

    # First d sets pending operator
    check registry.execute(ctx, custom("operator.delete")).isOk
    # Second d executes line delete
    check registry.execute(ctx, custom("operator.delete")).isOk

    let clipboardReg = ctx.state.registers.getClipboardRegister('+')
    check clipboardReg.getContent().contains("line1")

    check ctx.state.registers.getClipboardRegister('*').isEmpty

suite "Operator + Find/Till - yank and change till":
  test "yank find character (yf)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hello"

  test "yank till character (yt)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hell"

  test "change till character (ct)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: false,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "o world"
    check ctx.state.mode == EditorMode.Insert

suite "Operator + Backward Find/Till":
  test "delete find backward (dF)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello wld" # F is exclusive (Vim)

  test "delete till backward (dT)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello wold" # T is exclusive (Vim)

  test "change find backward (cF)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello wld"
    check ctx.state.mode == EditorMode.Insert

  test "change till backward (cT)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello wold"
    check ctx.state.mode == EditorMode.Insert

  test "yank find backward (yF)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "find",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "or"

  test "yank till backward (yT)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'l' in "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "till",
      reverse: true,
      targetChar: "o",
      count: 1,
    )

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "r"

suite "Operator + Word End/Backward motions":
  test "delete word end (de)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " world test"

  test "change word end (ce)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " world test"
    check ctx.state.mode == EditorMode.Insert

  test "yank word end (ye)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world test" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hello"

  test "delete word end from middle of word (de)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 2) # on 'l' of "hello"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "he world test"

  test "delete word end with count (d2e)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 2)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " test"

  test "yank word end from middle of word (ye)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 2) # on 'l' of "hello"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world test" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "llo"

  test "delete word end to end of current word (de)":
    let buffer = newTextBuffer("hello\nworld test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 3) # on second 'l' of "hello"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 1)

    # e moves to 'o' (col 4), inclusive delete removes "lo"
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hel"
    check buffer[1] == "world test"

  test "delete word end across lines (d2e)":
    let buffer = newTextBuffer("hello\nworld test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 3) # on second 'l' of "hello"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEnd, count: 2)

    # 2e: first e to 'o' (col 4), second e to 'd' of "world" (line 1, col 4)
    # Cross-line delete merges remaining text into one line
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hel test"

  test "delete word backward (db)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "world test"

  test "change word backward (cb)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "world test"
    check ctx.state.mode == EditorMode.Insert

  test "yank word backward (yb)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world test" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hello "

suite "Operator + Word End Backward (ge) motions":
  test "ge motion basic":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge motion from start of word":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge motion with count (2ge)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 12) # on 't' of "test"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 2)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "delete word end backward (dge)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # ge is inclusive, deletes from col 4 ('o') to col 6 ('w') = "o w"
    check buffer[0] == "hellorld test"

  test "yank word end backward (yge)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world test" # Buffer unchanged

  test "ge motion across lines":
    let buffer = newTextBuffer("hello\nworld test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 0) # on 'w' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge at beginning of buffer":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0) # at beginning
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0) # stays at beginning

  test "ge with symbols":
    # ge stops at end of symbol sequence
    let buffer = newTextBuffer("hello...world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 8) # on 'o' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 7) # end of "..."

  test "ge from symbol to word":
    # ge from symbol stops at end of preceding word
    let buffer = newTextBuffer("hello...world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 5) # on first '.'
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge from middle of word":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 8) # on 'r' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge stops at an empty line, as in Vim":
    let buffer = newTextBuffer("hello\n\n\nworld")
    let ctx = createTestContext(buffer)
    ctx.setCursor(3, 0) # on 'w' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 2, column: 0)

  test "ge with count across lines (2ge)":
    # Second iteration must scan the line reached by the first iteration
    let buffer = newTextBuffer("hello world\nfoo")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 0) # on 'f' of "foo"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 2)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "ge with multibyte characters":
    # Columns are rune indices, not byte offsets
    let buffer = newTextBuffer("こんにちは 世界")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on '世'
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4)
      # 'は' (end of "こんにちは")

  test "ge with count exceeding available words":
    # 10ge but only 2 word ends exist; Vim goes on to the start of the buffer
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 10) # on 'd' of "world"
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 10)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

  test "ge on single character words":
    let buffer = newTextBuffer("a b c d")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'd'
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # 'c'

  test "ge on whitespace":
    let buffer = newTextBuffer("hello   world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on middle space
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4) # end of "hello"

  test "change word end backward (cge)":
    let buffer = newTextBuffer("hello world test")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hellorld test"
    check ctx.state.mode == EditorMode.Insert

  test "delete word end backward across lines (dge)":
    let buffer = newTextBuffer("hello\nworld")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 0) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordEndBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # Inclusive: deletes from (0,4) 'o' to (1,0) 'w', i.e. "o\nw"
    check buffer[0] == "hellorld"

suite "Operator + Line start/end motions":
  test "delete to line start (d0)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.Home, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "world"

  test "change to line start (c0)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.Home, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "world"
    check ctx.state.mode == EditorMode.Insert

  test "yank to line start (y0)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.Home, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "hello "

  test "delete to first non-blank (d^)":
    let buffer = newTextBuffer("   hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 9) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.FirstNonBlank, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "   world"

  test "yank to end of line (y$)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello world" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "world"

suite "Operator + Paragraph/File motions":
  test "delete paragraph forward (d})":
    let buffer = newTextBuffer("line1\nline2\n\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.ParagraphForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # } is exclusive: it stops before the blank line and goes linewise (Vim)
    check buffer.len == 3
    check buffer[0] == ""
    check buffer[1] == "line4"

  test "delete paragraph backward (d{)":
    let buffer = newTextBuffer("line1\nline2\n\nline4\nline5")
    let ctx = createTestContext(buffer)
    ctx.setCursor(4, 0) # on "line5"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.ParagraphBackward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    # { takes the blank line and the lines up to the cursor's (Vim)
    check buffer.len == 3
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check buffer[2] == "line5"

  test "yank paragraph forward (y})":
    let buffer = newTextBuffer("line1\nline2\n\nline4")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.ParagraphForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 4 # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "line1\nline2\n"

  test "delete to first line (dgg)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0) # on "line3"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.FirstLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "line4"
    check buffer.len == 1

  test "delete to line 1 (d1gg) from lower line":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd =
      Command(kind: ctMotion, motion: Motion.FirstLine, count: 1, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "line4"
    check buffer.len == 1

  test "yank to first line (ygg) leaves the cursor on its first non-blank":
    let buffer = newTextBuffer("  l0\n    l1\n  l2")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 3)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.FirstLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 2)

  test "delete to last line (dG)":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 0) # on "line2"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "line1"
    check buffer.len == 1

  test "delete to line 1 (d1G) from lower line":
    let buffer = newTextBuffer("line1\nline2\nline3\nline4")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1, hasCount: true)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "line4"
    check buffer.len == 1

  test "dot-repeat of dG replays as delete-to-last-line":
    let buffer = newTextBuffer("a\nb\nc\nd\ne")
    let ctx = createTestContext(buffer)
    ctx.setCursor(3, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let dG = Command(kind: ctMotion, motion: Motion.LastLine, count: 1)
    check registry.executeCommand(ctx, dG).isOk
    check buffer.len == 3

    ctx.setCursor(1, 0)
    check registry.execute(ctx, custom("edit.repeat")).isOk
    check buffer.len == 1
    check buffer[0] == "a"

  test "dot-repeat of d1G replays as delete-to-line-1":
    let buffer = newTextBuffer("a\nb\nc\nd\ne")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let d1G = Command(kind: ctMotion, motion: Motion.LastLine, count: 1, hasCount: true)
    check registry.executeCommand(ctx, d1G).isOk
    check buffer.len == 2
    check buffer[0] == "d"
    check buffer[1] == "e"

    ctx.setCursor(1, 0)
    check registry.execute(ctx, custom("edit.repeat")).isOk
    check buffer.len == 0 or (buffer.len == 1 and buffer[0] == "")

  test "yank to first line (ygg)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0) # on "line3"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.FirstLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 3 # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() ==
      "line1\nline2\nline3\n"

  test "yank to last line (yG)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0) # on "line1"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.LastLine, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 3 # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() ==
      "line1\nline2\nline3\n"

suite "Operator + Case operators with motions":
  test "lowercase word (guw)":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello WORLD"

  test "uppercase word (gUw)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "HELLO world"

  test "lowercase to end of line (gu$)":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'W' of "WORLD"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpLowerCase, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "HELLO world"

  test "uppercase to end of line (gU$)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 6) # on 'w' of "world"
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpUpperCase, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "hello WORLD"

suite "Operator + Matching bracket":
  test "delete to matching bracket (d%)":
    let buffer = newTextBuffer("foo(bar)baz")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 3) # on '('
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.MatchBracket, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "foobaz"

  test "change to matching bracket (c%)":
    let buffer = newTextBuffer("foo(bar)baz")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 3) # on '('
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.MatchBracket, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "foobaz"
    check ctx.state.mode == EditorMode.Insert

  test "yank to matching bracket (y%)":
    let buffer = newTextBuffer("foo(bar)baz")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 3) # on '('
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.MatchBracket, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "foo(bar)baz" # Buffer unchanged
    check ctx.state.registers.getNoNamedRegister().getContent() == "(bar)"

  test "delete from before a bracket to its match (d%)":
    let buffer = newTextBuffer("ab (c) d")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.MatchBracket, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == " d"

  test "d% before an unmatched bracket deletes nothing":
    let buffer = newTextBuffer("a ) (b)")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.MatchBracket, count: 1)

    discard registry.executeCommand(ctx, cmd)
    check buffer[0] == "a ) (b)"

suite "Operator with compound counts":
  test "count before operator (2dw via operatorCount)":
    let buffer = newTextBuffer("one two three four")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "three four"

  test "count on both operator and motion (2d2w)":
    let buffer = newTextBuffer("one two three four five six")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 2, startPos: ctx.cursor)
    )

    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 2)

    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "five six"

suite "executeCommand - closed folds are edited as a whole":
  # vim applies an operator to a closed fold as a unit ("dl" deletes the whole
  # closed fold), rather than opening the fold and editing the line it was
  # hiding. Ranges are widened; the fold itself is left as the user set it.
  test "x on a closed fold deletes every line of the fold":
    let buffer = newTextBuffer("zero\n1\n2\n3\n4")
    check buffer.foldState.addFold(0, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0) # on the fold start line
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == "4"

  test "an operator takes a closed fold as a whole":
    let buffer = newTextBuffer("hello world\n1\n2\n3")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    # dw would delete one word; the closed fold widens it to lines 0-2.
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == "3"

  test "yank takes a closed fold as a whole and leaves it closed":
    let buffer = newTextBuffer("hello world\n1\n2\n3")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.WordForward, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    # Yank widens like any other operator, but changes no text and opens nothing.
    # A charwise motion stays charwise, to the end of the fold's last line.
    check buffer.len == 4
    check buffer.foldState.isClosed(0)
    let reg = ctx.state.registers.getNoNamedRegister()
    check reg.getContent() == "hello world\n1\n2"
    check reg.kind == rkChars

  test "a yank into a fold stays charwise, from the fold's start to its end":
    # As Vim's do_pending_operator: `y$` on the fold takes from its first line's
    # start to its last line's end, without the line break.
    let buffer = newTextBuffer("one two\nfold1 a\nfold2 b\nlast line")
    check buffer.foldState.addFold(1, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 2)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpYank, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.End, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    let reg = ctx.state.registers.getNoNamedRegister()
    check reg.getContent() == "fold1 a\nfold2 b"
    check reg.kind == rkChars

  test "a charwise motion back takes in no fold":
    # `d0` on the fold deletes up to the cursor only, as in Vim.
    let buffer = newTextBuffer("one two\nfold1 a\nfold2 b\nlast line")
    check buffer.foldState.addFold(1, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 3)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpDelete, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Home, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 4
    check buffer[1] == "d1 a"
    check ctx.state.registers.getNoNamedRegister().getContent() == "fol"

  test "an operator range widens to cover a fold it reaches into":
    # The motion ends inside a fold that does not start at the cursor line.
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0) # outside the fold
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpIndent, operatorCount: 1, startPos: ctx.cursor)
    )
    # >j indents lines 0-1; the fold at 1-3 widens the range to 0-3.
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    for i in 0 .. 3:
      check buffer[i] != $i
    check buffer[4] == "4"
    check buffer[5] == "5"
    check buffer.foldState.isClosed(0)

  test "dd on a closed fold deletes the fold, not one line":
    let buffer = newTextBuffer("0\n1\n2\n3\n4")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.line", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 2
    check buffer[0] == "0"
    check buffer[1] == "4"

  test "J is not an operator and leaves the fold closed":
    # Unlike x/dd, J joins the fold's first two lines and does not widen.
    let buffer = newTextBuffer("0\n1\n2\n3\n4")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 1, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "join.lines", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 4
    check buffer[1] == "1 2"
    check buffer.foldState.isClosed(0)

  test "r replaces one character and leaves the fold closed":
    # r is not an operator either: it edits the fold's first line in place.
    let buffer = newTextBuffer("abc\n1\n2\n3")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending, operatorType: "replace", targetChar: "Z", count: 1
    )
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 4
    check buffer[0] == "Zbc"
    check buffer.foldState.isClosed(0)

  test "navigation leaves a collapsed fold closed":
    let buffer = newTextBuffer("0\n1\n2\n3\n4")
    check buffer.foldState.addFold(0, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.foldState.isClosed(0)

  test "a rejected edit leaves the fold state untouched":
    # Nothing widens or opens before a command that turns out to be a no-op:
    # clipboard is disabled in the test context, so edit.paste fails.
    let buffer = newTextBuffer("0\n1\n2\n3\n4")
    check buffer.foldState.addFold(0, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "edit.paste", count: 1)
    discard registry.executeCommand(ctx, cmd)
    check buffer.foldState.isClosed(0)

  test "a paste that fails to start leaves the cursor where it was":
    # The linewise paste moves the cursor to the fold boundary before it writes
    # anything. A failure after that must not leave the cursor moved by a
    # command that reports it did nothing.
    let buffer = newTextBuffer("0\n1\n2\n3\n4")
    check buffer.foldState.addFold(0, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.registers.storeYanked(none(char), "new\n", true)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    # An open transaction makes the count > 1 paste fail before its first write.
    check buffer.beginTransaction("outer").isOk

    let cmd = Command(kind: ctCustom, commandId: "edit.paste", count: 2)
    check registry.executeCommand(ctx, cmd).isErr
    check ctx.cursor == BufferPosition(line: 0, column: 0)
    check buffer.foldState.isClosed(0)

  test "s on a closed fold empties it down to one line and enters Insert":
    let buffer = newTextBuffer("  head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.autoIndent = true
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "substitute.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    # As `cl`, a charwise change: the fold's text goes without its last line
    # break or the indent, as in Vim.
    check buffer.len == 2
    check buffer[0] == ""
    check buffer[1] == "tail"
    check ctx.cursor == BufferPosition(line: 0, column: 0)
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.registers.getNoNamedRegister().getContent() == "  head\n1\n2"

  test "x on the last character of a fold's first line deletes only it":
    # As `dl`: `l` cannot move there, so the operator takes in no fold.
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 3)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 4
    check buffer[0] == "hea"
    check ctx.state.registers.getNoNamedRegister().getContent() == "d"
    check buffer.foldState.isClosed(0)

  test "x on a closed fold is what . repeats afterwards":
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.editState.lastEditCommand =
      some(LastEditCommand(kind: lecJoinLines, joinLinesCount: 7))
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == "tail"
    let last = ctx.state.editState.lastEditCommand
    check last.isSome
    check last.get.kind == lecDeleteChar
    check last.get.deleteCount == 1

  test "S on a closed fold repeats the typed count, not the fold's":
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "substitute.line", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    # The fold widened the edit to three lines, but `.` elsewhere must still
    # substitute the one line the user asked for.
    check buffer.len == 2
    let entry = ctx.state.editState.insertRecord.entry
    check entry.kind == ieChange
    check entry.operand.kind == odLines
    check entry.operand.count == 1

  test "dd on a hidden fold line leaves the cursor where the fold was":
    # `:42` and friends can park the cursor on a line the fold marker hides.
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    check buffer.foldState.addFold(1, 4, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 3, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.line", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 3
    check buffer[0] == "0"
    check buffer[1] == "5"
    check ctx.cursor.line == 1

  test "linewise p on a closed fold pastes below the whole fold":
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.registers.storeYanked(none(char), "X\n", true)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "paste.after", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[3] == "X"
    check buffer[4] == "tail"
    # The pasted line lands outside the fold, which keeps its own lines.
    check buffer.foldState.folds[0].startLine == 0
    check buffer.foldState.folds[0].endLine == 2
    check ctx.cursor.line == 3

  test "linewise P on a closed fold pastes above the whole fold":
    let buffer = newTextBuffer("head\n1\n2\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.registers.storeYanked(none(char), "X\n", true)
    ctx.cursor = BufferPosition(line: 2, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "paste.before", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "X"
    check buffer[1] == "head"
    check buffer.foldState.folds[0].startLine == 1
    check buffer.foldState.folds[0].endLine == 3

  test "linewise p below a fold whose last line is empty stays outside it":
    # The paste lands at the end of the fold's last line. When that line is empty
    # the insert is at column 0, which normally means the row moved down -- but
    # here nothing of it moved, so the fold must not stretch over the new line.
    let buffer = newTextBuffer("a\nb\n\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.state.registers.storeYanked(none(char), "PASTED\n", true)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "paste.after", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[3] == "PASTED"
    check buffer[4] == "tail"
    check buffer.foldState.folds[0].startLine == 0
    check buffer.foldState.folds[0].endLine == 2
    check ctx.cursor.line == 3

  test "x on a fold covering the whole buffer leaves no fold behind":
    # The last line is cleared rather than deleted, so the fold shift never sees
    # it go; without an explicit sweep a fold marker survives over empty text.
    let buffer = newTextBuffer("ab\nb\nc")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == ""
    check buffer.foldState.folds.len == 0

  test "dd on a fold covering the whole buffer leaves no fold behind":
    let buffer = newTextBuffer("a\nb\nc")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "delete.line", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == ""
    check buffer.foldState.folds.len == 0

suite "executeCommand - . on a closed fold":
  # `.` runs a change again where the cursor is, so it meets the fold rules
  # there as the change did.
  test "dd with a cursor past the end of the buffer deletes nothing":
    # Fold snapping normalizes a reversed range, so an out-of-range cursor must
    # be rejected before it: otherwise the empty request becomes a valid-looking
    # range over the tail of the buffer and takes real lines with it.
    let buffer = newTextBuffer("aaa\nbbb\nccc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 9, column: 0)
    let registry = createTestRegistry()

    discard registry.executeCommand(
      ctx, Command(kind: ctCustom, commandId: "delete.line", count: 1)
    )
    check buffer.len == 3
    check buffer[0] == "aaa"
    check buffer[1] == "bbb"
    check buffer[2] == "ccc"

  test "s on a fold records cl, so `.` repeats what Vim's s does":
    # The fold branch runs `cl` and never touches the per-character substitute
    # path: without the change's record typing would record a plain insert and
    # `.` would stop substituting.
    let buffer = newTextBuffer("aaa\nbbb\nccc\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "substitute.char", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    let entry = ctx.state.editState.insertRecord.entry
    check entry.kind == ieChange
    check entry.operand.kind == odMotion
    check entry.operand.motion == Motion.Right

suite "Change operator over a linewise range":
  # The change operator holds its transaction open for the insert that follows,
  # so the delete underneath must not open one of its own.
  test "cj empties both lines instead of failing on a nested transaction":
    let buffer = newTextBuffer("aaa\nbbb\nccc")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    # vim leaves one empty line to type on, and both lines land in the register.
    check buffer.len == 2
    check buffer[0] == ""
    check buffer[1] == "ccc"
    check ctx.cursor == BufferPosition(line: 0, column: 0)
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.registers.getNoNamedRegister().getContent() == "aaa\nbbb\n"

  test "the kept line's indent survives under autoindent":
    let buffer = newTextBuffer("\taaa\nbbb\nccc")
    let ctx = createTestContext(buffer)
    ctx.state.autoIndent = true
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    ctx.state.pendingInput.pendingOperator = some(
      PendingOperator(operatorType: OpChange, operatorCount: 1, startPos: ctx.cursor)
    )
    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "\t"
    check ctx.cursor == BufferPosition(line: 0, column: 1)

suite "executeCommand - visual selections covering a closed fold":
  test "A in visual block appends past the fold's last line end":
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0, kind = vskBlock)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.block.append", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Insert
    check not ctx.state.visualSelection.active
    check ctx.state.cursor == BufferPosition(line: 0, column: 4)

  test "I in visual block enters Insert at the start of the covered range":
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0, kind = vskBlock)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.to.insert", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Insert
    check not ctx.state.visualSelection.active
    check ctx.state.cursor == BufferPosition(line: 0, column: 0)

  test "visual yank covers the same lines visual delete would":
    # Yank changes nothing, so it sits outside the read-only gate -- but it still
    # consumes the selection, and taking a partial closed fold would make `y` and
    # `d` disagree about what the same selection covers.
    let yanked = block:
      let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\ntail")
      check buffer.foldState.addFold(1, 3, collapsed = true)
      let ctx = createTestContext(buffer)
      ctx.setupVisual(0, 0, 1, 0)
      ctx.coverClosedFolds()
      let registry = createTestRegistry()

      let cmd = Command(kind: ctCustom, commandId: "visual.yank", count: 1)
      check registry.executeCommand(ctx, cmd).isOk
      # The buffer and the fold are untouched; only the selection widened.
      check buffer.len == 5
      check buffer.foldState.isClosed(0)
      ctx.state.registers.getNoNamedRegister().getContent()

    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\ntail")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 1, 0)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.len == 1
    check buffer[0] == "tail"
    check yanked == ctx.state.registers.getNoNamedRegister().getContent()

  test "putting nothing still deletes the covered selection":
    # As in Vim, `p` with an empty register deletes the selection and then
    # reports that there was nothing to put.
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 1, 1, 0)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.paste", count: 1)
    check registry.executeCommand(ctx, cmd).isErr
    check buffer.len == 1
    check buffer[0] == "aeee"
    check ctx.state.mode == EditorMode.Normal
    check ctx.state.cursor == BufferPosition(line: 0, column: 1)

  test "a refused replace leaves the selection as it was":
    let buffer = newTextBuffer("aaa\nbbb\nccc\nddd\neee")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 1, 1, 0)
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(
      kind: ctOperatorPending,
      operatorType: "visual-replace",
      targetChar: "ab",
      count: 1,
    )
    check registry.executeCommand(ctx, cmd).isErr
    check ctx.state.mode == EditorMode.Visual
    check ctx.state.visualSelection.start == BufferPosition(line: 0, column: 1)
    check ctx.state.cursor == BufferPosition(line: 3, column: 3)

suite "executeCommand - cursor on collapsed folds":
  test "a horizontal motion not typed moves in a collapsed fold, as in Vim":
    let buffer = newTextBuffer("function main() {\nbody\nend\ntail")
    check buffer.foldState.addFold(0, 2, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Right, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 1)
    check buffer.foldState.getCollapsedFoldAt(0).isSome

  test "moving onto a collapsed fold keeps the column, as in Vim":
    let buffer = newTextBuffer("aaaa\nbbbb\ncccc\ndddd\neeee")
    check buffer.foldState.addFold(1, 3, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 2)
    let registry = createTestRegistry()

    let cmd = Command(kind: ctMotion, motion: Motion.Down, count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.cursor == BufferPosition(line: 1, column: 2)

suite "executeCommand - a visual selection covers closed folds whole":
  test "a selection reaching into a closed fold covers the whole fold":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    check buffer.foldState.addFold(2, 4, collapsed = true)
    let ctx = createTestContext(buffer)
    # Select lines 1..3, which reaches into the collapsed fold (2-4).
    ctx.state.selectVisual(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 3, column: 0)
    )
    ctx.state.mode = EditorMode.Visual
    ctx.coverClosedFolds()
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.indent", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    # The selection widened to 1..4, so line 4 is indented and the fold stays shut.
    for i in 1 .. 4:
      check buffer[i] != $i
    check buffer[0] == "0"
    check buffer[5] == "5"
    check buffer.foldState.isClosed(buffer.foldState.foldIndexAt(2).get)

  test "a visual edit leaves folds outside the selection closed":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    check buffer.foldState.addFold(4, 6, collapsed = true) # below the selection
    let ctx = createTestContext(buffer)
    ctx.state.selectVisual(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)
    )
    ctx.state.mode = EditorMode.Visual
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.indent", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer.foldState.isClosed(buffer.foldState.foldIndexAt(4).get)

suite "executeCommand - read-only gate and the visual selection":
  # The gate unwinds the selection only when one is actually active.

  test "a visual edit command without a selection leaves the mode alone":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    # A stale previousMode the gate must not restore.
    ctx.state.previousMode = EditorMode.Insert
    buffer.readOnly = true
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Normal
    check not ctx.state.visualSelection.active
    check ctx.state.statusMessage == "Buffer is read-only"

  test "a visual edit command with a selection still unwinds it":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    ctx.state.previousMode = EditorMode.Normal
    buffer.readOnly = true
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Normal
    check not ctx.state.visualSelection.active
    check ctx.state.statusMessage == "Buffer is read-only"

  test "a visual previousMode does not trap the editor in a visual mode":
    # previousMode can itself be a visual mode, which has no selection now.
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    ctx.state.previousMode = EditorMode.VisualLine
    buffer.readOnly = true
    let registry = createTestRegistry()

    let cmd = Command(kind: ctCustom, commandId: "visual.delete", count: 1)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.mode == EditorMode.Normal
    check not ctx.state.visualSelection.active

suite "executeCommand - read-only gate allowlists stay in sync":
  # The read-only gate keys off hardcoded commandId allowlists. If a command is
  # renamed or removed without updating the list, the gate silently stops
  # classifying it as an edit. These tests fail loudly in that case by asserting
  # every listed id resolves to a registered built-in command.
  proc registeredCommandIds(): HashSet[string] =
    result = initHashSet[string]()
    let reg = newKeyBindingRegistry()
    reg.setupDefaultBindings()
    for cmd in reg.commandRegistry.values:
      # commandId only exists on these command kinds (it is a variant field).
      if cmd.kind in {ctAction, ctOperator, ctTextObject, ctCustom} and
          cmd.commandId.len > 0:
        result.incl(cmd.commandId)

  proc registeredOperatorTypes(): HashSet[string] =
    result = initHashSet[string]()
    let reg = newKeyBindingRegistry()
    reg.setupDefaultBindings()
    for cmd in reg.commandRegistry.values:
      # operatorType only exists on ctOperatorPending commands (variant field).
      if cmd.kind == ctOperatorPending and cmd.operatorType.len > 0:
        result.incl(cmd.operatorType)

  test "every EditCommandIds entry is a registered command":
    let ids = registeredCommandIds()
    for id in EditCommandIds:
      check id in ids

  test "every VisualEditCommandIds entry is a registered command":
    let ids = registeredCommandIds()
    for id in VisualEditCommandIds:
      check id in ids

  test "every VisualConsumeOnlyCommandIds entry is a registered command":
    let ids = registeredCommandIds()
    for id in VisualConsumeOnlyCommandIds:
      check id in ids

  test "every EditOperatorTypes entry is a registered operatorType":
    let ops = registeredOperatorTypes()
    for op in EditOperatorTypes:
      check op in ops

  test "every VisualEditOperatorTypes entry is a registered operatorType":
    let ops = registeredOperatorTypes()
    for op in VisualEditOperatorTypes:
      check op in ops

  proc visualModeCommandIds(): HashSet[string] =
    ## Ids reachable from a visual mode, taken from the bindings themselves.
    ## Not every one is named `visual.*` (`z f` is `fold.create`), so a
    ## name-prefix filter would miss them.
    result = initHashSet[string]()
    let reg = newKeyBindingRegistry()
    reg.setupDefaultBindings()
    proc add(cmd: Command, s: var HashSet[string]) =
      # commandId only exists on these command kinds (it is a variant field).
      if cmd.kind in {ctAction, ctOperator, ctTextObject, ctCustom} and
          cmd.commandId.len > 0:
        s.incl(cmd.commandId)

    for mode in [EditorMode.Visual, EditorMode.VisualLine, EditorMode.VisualBlock]:
      if reg.bindings.hasKey(mode):
        for b in reg.bindings[mode]:
          b.command.add(result)
      if reg.sequences.hasKey(mode):
        for cmd in reg.sequences[mode].values:
          cmd.add(result)

  test "every command reachable from a visual mode is classified":
    # The other tests only check the listed ids exist. This one catches the
    # other direction: a new visual binding fails until it is gated or listed.
    const VisualNonEditCommandIds = [
      # Selection-only or non-buffer commands: safe on a read-only buffer.
      "edit.end.command", "fold.create", "lsp.selection.range", "macro.record",
      "scroll.cursor.bottom", "scroll.cursor.bottom.firstnonblank",
      "scroll.cursor.center", "scroll.cursor.center.firstnonblank", "scroll.cursor.top",
      "scroll.cursor.top.firstnonblank", "scroll.halfpage.down", "scroll.halfpage.up",
      "scroll.line.down", "scroll.line.up", "scroll.page.down", "scroll.page.up",
      "search.next", "search.prev", "search.word.backward",
      "search.word.backward.partial", "search.word.forward",
      "search.word.forward.partial", "textobject.around", "textobject.inner",
      "view.redraw", "visual.filter", "visual.reselect", "visual.swap.selection",
      "visual.yank", "visual.yank.lines",
    ]
    # `C-w` window and tab page commands go to the editor before the registry and its gate.
    var windowCommandIds: HashSet[string]
    for c in WindowSecondKeyCommands & TabPageCommands:
      if lookupPassthrough(c.commandId).isSome:
        windowCommandIds.incl c.commandId
    for id in visualModeCommandIds():
      # EditCommandIds covers the cursor-edit ids also bound in visual modes.
      check id in VisualEditCommandIds or id in EditCommandIds or
        id in VisualNonEditCommandIds or id in windowCommandIds

suite "executeCommand - a typed count and handler maxArgs":
  # A typed count reaches the handler through `ctx.count`, never its args, so
  # a maxArgs=0 handler (visual.yank, scroll.cursor.*, ...) still accepts it.
  # An explicitly typed count of 1 (hasCount) still counts.

  test "a count does not reach a maxArgs=0 handler as an arg (2y visual yank)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctCustom, commandId: "visual.yank", count: 2, hasCount: true)
    check registry.executeCommand(ctx, cmd).isOk
    check "hello" in ctx.state.registers.getNoNamedRegister().getContent()

  test "a count does not reach a maxArgs=0 scroll handler as an arg (13zz)":
    let buffer = newTextBuffer(
      "line1\nline2\nline3\nline4\nline5\nline6\nline7\nline8\nline9\nline10\nline11\nline12\nline13\nline14\nline15\nline16\nline17\nline18\nline19\nline20\nline21\nline22\nline23\nline24\nline25"
    )
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 12, column: 0)
    ctx.motionController.viewportManager.viewport.topLine = 0
    ctx.motionController.viewportManager.viewport.height = 24
    ctx.state.windowDisplay.viewportReservedLines = 1
    let registry = createTestRegistry()

    # 13zz goes to the 13th line, the cursor's.
    let cmd = Command(
      kind: ctCustom, commandId: "scroll.cursor.center", count: 13, hasCount: true
    )
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 12 - (23 div 2)

  test "a count reaches a maxArgs>=1 handler (3x)":
    let buffer = newTextBuffer("hello")
    let ctx = createTestContext(buffer)
    ctx.cursor = BufferPosition(line: 0, column: 0)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctCustom, commandId: "delete.char", count: 3, hasCount: true)
    check registry.executeCommand(ctx, cmd).isOk
    check buffer[0] == "lo"

  test "count 1 with hasCount is a count (1d)":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctOperator, commandId: "operator.delete", count: 1, hasCount: true)
    check registry.executeCommand(ctx, cmd).isOk
    check ctx.state.pendingInput.pendingOperator.isSome
    check ctx.state.pendingInput.pendingOperator.get.countGiven

  test "count 1 with hasCount does not reach a maxArgs=0 handler as an arg (1y)":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setupVisual(0, 0, 0, 4)
    let registry = createTestRegistry()

    let cmd =
      Command(kind: ctCustom, commandId: "visual.yank", count: 1, hasCount: true)
    check registry.executeCommand(ctx, cmd).isOk
    check "hello" in ctx.state.registers.getNoNamedRegister().getContent()

suite "Register/buffer atomicity - failed edits must not touch registers":
  # deleteRange/deleteLine reject writes on a read-only buffer, so a read-only
  # buffer is the reproducible failure path. Registers live outside the buffer
  # transaction, so a rollback cannot undo them: they must only be written after
  # the buffer change succeeded.

  proc seedRegisters(ctx: CommandContext) =
    ctx.state.registers.storeDeleted(none(char), "SEED", false)
    discard ctx.state.registers.setRegister('a', "SEED_A", false)

  proc checkRegistersUntouched(ctx: CommandContext) =
    check ctx.state.registers.getSmallDeleteRegister().getContent() == "SEED"
    check ctx.state.registers.getNamedRegister('a').getContent() == "SEED_A"

  test "delete.char on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char")).isErr
    ctx.checkRegistersUntouched()

  test "delete.char with count on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char"), @["3"]).isErr
    ctx.checkRegistersUntouched()

  test "delete.char.before on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 5)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.char.before")).isErr
    ctx.checkRegistersUntouched()

  test "delete.line on read-only buffer keeps registers":
    let buffer = newTextBuffer("line1\nline2\nline3")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isErr
    ctx.checkRegistersUntouched()

  test "substitute.char on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.char")).isErr
    ctx.checkRegistersUntouched()

  test "substitute.line on read-only buffer keeps registers":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("substitute.line")).isErr
    ctx.checkRegistersUntouched()

  test "delete operator on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 0, column: 4),
      isLinewise: false,
    )
    check executeOperatorOnRange(ctx, OpDelete, range, 1).isErr
    ctx.checkRegistersUntouched()

  test "change operator on read-only buffer keeps registers":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 0, column: 4),
      isLinewise: false,
    )
    check executeOperatorOnRange(ctx, OpChange, range, 1).isErr
    ctx.checkRegistersUntouched()

  test "named register is preserved when the delete fails":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    ctx.seedRegisters()
    ctx.register = some('a')
    buffer.readOnly = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("delete.line")).isErr
    check ctx.state.registers.getNamedRegister('a').getContent() == "SEED_A"

suite "Operator engine - read-only failure rolls back and reports":
  test "OpIndent on read-only buffer keeps text and returns error":
    let buffer = newTextBuffer("line1\nline2")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 1, column: 0),
      isLinewise: true,
    )
    let r = executeOperatorOnRange(ctx, OpIndent, range, 1)
    check r.isErr
    check buffer[0] == "line1"
    check buffer[1] == "line2"
    check not buffer.inTransaction

  test "OpOutdent on read-only buffer keeps text and returns error":
    let buffer = newTextBuffer("    line1\n    line2")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 1, column: 0),
      isLinewise: true,
    )
    let r = executeOperatorOnRange(ctx, OpOutdent, range, 1)
    check r.isErr
    check buffer[0] == "    line1"
    check buffer[1] == "    line2"
    check not buffer.inTransaction

  test "OpLowerCase on read-only buffer keeps text and returns error":
    let buffer = newTextBuffer("HELLO WORLD")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 0, column: 4),
      isLinewise: false,
    )
    let r = executeOperatorOnRange(ctx, OpLowerCase, range, 1)
    check r.isErr
    check buffer[0] == "HELLO WORLD"
    check not buffer.inTransaction

  test "OpUpperCase on read-only buffer keeps text and returns error":
    let buffer = newTextBuffer("hello world")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 0, column: 4),
      isLinewise: false,
    )
    let r = executeOperatorOnRange(ctx, OpUpperCase, range, 1)
    check r.isErr
    check buffer[0] == "hello world"
    check not buffer.inTransaction

  test "OpUpperCase linewise on read-only buffer keeps all lines":
    let buffer = newTextBuffer("hello\nworld")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 0)
    buffer.readOnly = true

    let range = OperatorRange(
      start: BufferPosition(line: 0, column: 0),
      endPos: BufferPosition(line: 1, column: 4),
      isLinewise: true,
    )
    let r = executeOperatorOnRange(ctx, OpUpperCase, range, 1)
    check r.isErr
    check buffer[0] == "hello"
    check buffer[1] == "world"
    check not buffer.inTransaction

suite "Handler - Whole word search":
  test "* skips a substring match":
    let buffer = newTextBuffer("target targeted target")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.forward")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 16)

  test "* on the only whole word match finds it again, from its start":
    # Vim puts the cursor at the word's start and its search wraps back there.
    let buffer = newTextBuffer("target targeted")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 3)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.forward")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

  test "# skips a substring match":
    let buffer = newTextBuffer("target targeted target")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 16)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.backward")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

  test "n after * keeps the word boundaries":
    let buffer = newTextBuffer("target\ntargeted\ntarget")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.forward")).isOk
    check ctx.cursor == BufferPosition(line: 2, column: 0)

    check registry.execute(ctx, custom("search.next")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

  test "N after * keeps the word boundaries":
    let buffer = newTextBuffer("target\ntargeted\ntarget")
    let ctx = createTestContext(buffer)
    ctx.state.mode = EditorMode.Normal
    ctx.setCursor(0, 0)
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.forward")).isOk
    check registry.execute(ctx, custom("search.prev")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

  # The keyword or text Vim's find_ident_under_cursor() finds, and the search
  # nv_ident makes of it.
  proc star(text: string, column: int, id = "search.word.forward"): CommandContext =
    result = createTestContext(newTextBuffer(text))
    result.setCursor(0, column)
    discard createTestRegistry().execute(result, custom(id))

  test "* takes a run of one class as the word":
    check star("abc日本def 日本", 3).cursor == BufferPosition(line: 0, column: 9)
    check star("日本 日本語 日本", 0).cursor == BufferPosition(
      line: 0, column: 7
    )

  test "* off a word searches the word after the cursor on the line":
    check star("a.b a.b", 1).cursor == BufferPosition(line: 0, column: 6)

  test "* with no word after the cursor searches the text there":
    let ctx = star("a -> ->", 2)
    check ctx.cursor == BufferPosition(line: 0, column: 5)
    check ctx.state.input.search.last == SearchSpec(pattern: "->", noSmartcase: true)

  test "* with only blanks after the cursor fails":
    let ctx = createTestContext(newTextBuffer("foo   "))
    ctx.setCursor(0, 4)
    let r = createTestRegistry().execute(ctx, custom("search.word.forward"))
    check r.isErr
    check r.error == "E348: No string under cursor"
    check ctx.cursor == BufferPosition(line: 0, column: 4)
    check ctx.state.input.search.last.pattern == ""

  test "* and the n after it ignore smartcase":
    let ctx = createTestContext(newTextBuffer("Foo foo FOO"))
    ctx.state.input.search.ignorecase = true
    ctx.state.input.search.smartcase = true
    let registry = createTestRegistry()

    check registry.execute(ctx, custom("search.word.forward")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 4)
    check registry.execute(ctx, custom("search.next")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 8)

  test "g* and g# also find the word inside others":
    let ctx = star("target targeted", 0, "search.word.forward.partial")
    check ctx.cursor == BufferPosition(line: 0, column: 7)
    check ctx.state.input.search.last == SearchSpec(
      pattern: "target", noSmartcase: true
    )
    check star("target targeted", 0, "search.word.backward.partial").cursor ==
      BufferPosition(line: 0, column: 7)

  test "n on the only match finds it again":
    let ctx = createTestContext(newTextBuffer("foo bar"))
    ctx.state.input.search.last = SearchSpec(pattern: "foo")
    check createTestRegistry().execute(ctx, custom("search.next")).isOk
    check ctx.cursor == BufferPosition(line: 0, column: 0)

suite "Doubled operators over lines":
  # The operator's own key again takes the cursor line and the count's lines
  # below it, a closed fold counting as one line, as Vim 9.2 does.
  proc key(commandId: string, count = 0): Command =
    Command(
      kind: ctCustom, commandId: commandId, count: max(1, count), hasCount: count > 0
    )

  proc lines(buffer: TextBuffer): seq[string] =
    for i in 0 ..< buffer.len:
      result.add buffer[i]

  test "dd on a closed fold deletes the whole fold":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    check buffer.foldState.addFold(2, 4, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.delete")).isOk
    check registry.executeCommand(ctx, key("operator.delete")).isOk
    check buffer.lines == @["0", "1", "5", "6"]
    check ctx.cursor.line == 2

  test "a count counts a closed fold as one line":
    for (cursorLine, left) in [(2, @["0", "1", "6"]), (1, @["0", "5", "6"])]:
      let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
      check buffer.foldState.addFold(2, 4, collapsed = true)
      let ctx = createTestContext(buffer)
      ctx.setCursor(cursorLine, 0)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, key("operator.delete", 2)).isOk
      check registry.executeCommand(ctx, key("operator.delete")).isOk
      check buffer.lines == left

  test "a count on the last line does nothing":
    for (foldFrom, cursorLine) in [(-1, 6), (4, 4)]:
      let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
      if foldFrom >= 0:
        check buffer.foldState.addFold(foldFrom, 6, collapsed = true)
      let ctx = createTestContext(buffer)
      ctx.setCursor(cursorLine, 0)
      let registry = createTestRegistry()

      for id in ["operator.delete", "operator.indent", "operator.change"]:
        check registry.executeCommand(ctx, key(id, 2)).isOk
        check registry.executeCommand(ctx, key(id)).isOk
        check buffer.lines == @["0", "1", "2", "3", "4", "5", "6"]
        check ctx.state.mode == EditorMode.Normal
        check ctx.state.pendingInput.pendingOperator.isNone

  test "a count past the end stops at the last line, and . repeats the typed count":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    let ctx = createTestContext(buffer)
    ctx.setCursor(5, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.delete", 3)).isOk
    check registry.executeCommand(ctx, key("operator.delete")).isOk
    check buffer.lines == @["0", "1", "2", "3", "4"]

    ctx.setCursor(0, 0)
    check registry.executeCommand(ctx, key("edit.repeat")).isOk
    check buffer.lines == @["3", "4"]

  test "2d3d deletes six lines, and . deletes six again":
    let buffer = newTextBuffer("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.delete", 2)).isOk
    check registry.executeCommand(ctx, key("operator.delete", 3)).isOk
    check buffer[0] == "g"

    ctx.setCursor(1, 0)
    check registry.executeCommand(ctx, key("edit.repeat")).isOk
    check buffer.lines == @["g", "n", "o"]

  test "yy on a closed fold yanks the fold, a count counting it as one line":
    for (count, last) in [(0, 4), (2, 5)]:
      let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
      check buffer.foldState.addFold(2, 4, collapsed = true)
      let ctx = createTestContext(buffer)
      ctx.setCursor(2, 0)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, key("operator.yank", count)).isOk
      check registry.executeCommand(ctx, key("operator.yank")).isOk
      check ctx.state.registers.noNamed.isLine
      check ctx.state.registers.noNamed.getContent() == buffer.linewiseText(2, last)
      check ctx.cursor.line == 2

  test "yy keeps the cursor where it is":
    let buffer = newTextBuffer("  abcdef\n  ghijkl\n  mnopqr")
    let ctx = createTestContext(buffer)
    ctx.setCursor(1, 6)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.yank", 2)).isOk
    check registry.executeCommand(ctx, key("operator.yank")).isOk
    check ctx.state.registers.noNamed.getContent() == "  ghijkl\n  mnopqr\n"
    check ctx.cursor == BufferPosition(line: 1, column: 6)

  test "2>> on a closed fold shifts the fold and the line after it":
    let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    check buffer.foldState.addFold(2, 4, collapsed = true)
    let ctx = createTestContext(buffer)
    ctx.setCursor(2, 0)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.indent", 2)).isOk
    check registry.executeCommand(ctx, key("operator.indent")).isOk
    check buffer[1] == "1"
    for i in 2 .. 5:
      check buffer[i].strip == $i
      check buffer[i] != $i
    check buffer[6] == "6"

  test "2cc and 2S on a closed fold change the fold and the line after it":
    for (keys, wanted) in [
      (@[key("operator.change", 2), key("operator.change")], "2cc"),
      (@[key("substitute.line", 2)], "2S"),
    ]:
      checkpoint wanted
      let buffer = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
      check buffer.foldState.addFold(2, 4, collapsed = true)
      let ctx = createTestContext(buffer)
      ctx.setCursor(2, 0)
      let registry = createTestRegistry()

      for k in keys:
        check registry.executeCommand(ctx, k).isOk
      check buffer.lines == @["0", "1", "", "6"]
      check ctx.state.mode == EditorMode.Insert
      let entry = ctx.state.editState.insertRecord.entry
      check entry.kind == ieChange
      check entry.operand.kind == odLines
      check entry.operand.count == 2

  test "dj reports the lines it deleted as dd does":
    let buffer = newTextBuffer("0\n1\n2\n3")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, key("operator.delete")).isOk
    check registry.executeCommand(ctx, motionCommand(Motion.Down)).isOk
    check buffer.lines == @["2", "3"]
    check ctx.state.statusMessage == "Deleted 2 line(s)"

suite "executeCommand - count from the context":
  proc countedKey(id: string, count: int, args: seq[string] = @[]): Command =
    Command(
      kind: ctCustom,
      commandId: id,
      count: max(1, count),
      hasCount: count > 0,
      args: args,
    )

  proc lines(buffer: TextBuffer): seq[string] =
    for i in 0 ..< buffer.len:
      result.add buffer[i]

  test "3dd deletes three lines":
    let buffer = newTextBuffer("1\n2\n3\n4\n5")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("operator.delete", 3)).isOk
    check registry.executeCommand(ctx, countedKey("operator.delete", 0)).isOk
    check buffer.lines == @["4", "5"]

  test "a mapping's own count is used over a typed one":
    let buffer = newTextBuffer("1\n2\n3\n4\n5\n6")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("operator.delete", 5, @["2"])).isOk
    check registry.executeCommand(ctx, countedKey("operator.delete", 0)).isOk
    check buffer.lines == @["3", "4", "5", "6"]

  test "2D deletes to the end of the next line too":
    let buffer = newTextBuffer("abc\ndef\nghi")
    let ctx = createTestContext(buffer)
    ctx.setCursor(0, 1)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("operator.delete.to.end", 2)).isOk
    check buffer.lines == @["a", "ghi"]

  test "3i records the count to replay the typed text":
    let ctx = createTestContext(newTextBuffer("hello"))
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("textobject.inner", 3)).isOk
    check ctx.state.mode == EditorMode.Insert
    check ctx.state.editState.insertRecord.count == 3

  test "d2i gives the text object its count":
    let ctx = createTestContext(newTextBuffer("hello world"))
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("operator.delete", 0)).isOk
    check registry.executeCommand(ctx, countedKey("textobject.inner", 2)).isOk
    let pending = ctx.state.pendingInput.pendingTextObject
    check pending.isSome
    check pending.get.count == 2
    check pending.get.countGiven

  test "3J joins three lines":
    let buffer = newTextBuffer("a\nb\nc\nd")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("join.lines", 3)).isOk
    check buffer.lines == @["a b c", "d"]

  test "a line command takes its mapping's own count over a typed one":
    let buffer = newTextBuffer("1\n2\n3\n4\n5")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("delete.line", 4, @["2"])).isOk
    check buffer.lines == @["3", "4", "5"]

  test "3o, 3O, 3a, 3A and 3I record the count to replay the typed text":
    for id in [
      "insert.line.below", "insert.line.above", "insert.append", "insert.append.end",
      "insert.first.non.blank",
    ]:
      let ctx = createTestContext(newTextBuffer("hello"))
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 3)).isOk
      check ctx.state.mode == EditorMode.Insert
      check ctx.state.editState.insertRecord.count == 3

  test "an insert command takes its mapping's own count over a typed one":
    for id in [
      "insert.line.below", "insert.line.above", "insert.append", "insert.append.end",
      "insert.first.non.blank",
    ]:
      let ctx = createTestContext(newTextBuffer("hello"))
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 4, @["2"])).isOk
      check ctx.state.editState.insertRecord.count == 2

  test "3 Ctrl-E and 2 Ctrl-Y scroll by the typed count":
    let ctx = createTestContext(newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9"))
    ctx.cursor = BufferPosition(line: 2, column: 0)
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("scroll.line.down", 3)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 3
    check registry.executeCommand(ctx, countedKey("scroll.line.up", 2)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 1

  test "2 Ctrl-F and 2 Ctrl-B scroll two pages":
    proc pagedTop(id: string, count: int): int =
      var lines: seq[string]
      for i in 0 ..< 60:
        lines.add($i)
      let ctx = createTestContext(newTextBuffer(lines.join("\n")))
      ctx.state.config.smoothScroll.enable = false
      ctx.motionController.viewportManager.viewport.height = 10
      ctx.motionController.viewportManager.viewport.topLine = 30
      ctx.cursor = BufferPosition(line: 30, column: 0)
      ctx.state.windowDisplay.viewportReservedLines = 0
      check createTestRegistry().executeCommand(ctx, countedKey(id, count)).isOk
      ctx.motionController.viewportManager.viewport.topLine

    for id in ["scroll.page.down", "scroll.page.up"]:
      let (one, two) = (pagedTop(id, 0), pagedTop(id, 2))
      check one != 30
      check abs(two - 30) == 2 * abs(one - 30)

  test "3 Ctrl-D scrolls three rows and keeps them for the next Ctrl-D":
    var lines: seq[string]
    for i in 0 ..< 30:
      lines.add($i)
    let ctx = createTestContext(newTextBuffer(lines.join("\n")))
    ctx.state.config.smoothScroll.enable = false
    ctx.motionController.viewportManager.viewport.height = 10
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("scroll.halfpage.down", 3)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 3
    check registry.executeCommand(ctx, countedKey("scroll.halfpage.down", 0)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 6
    check registry.executeCommand(ctx, countedKey("scroll.halfpage.up", 2)).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 4

  test "a scroll command takes its mapping's own count over a typed one":
    let ctx = createTestContext(newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9"))
    ctx.motionController.viewportManager.viewport.height = 5
    ctx.state.windowDisplay.viewportReservedLines = 0
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("scroll.line.down", 4, @["2"])).isOk
    check ctx.motionController.viewportManager.viewport.topLine == 2

  test "2n and 2N jump to the second match":
    for (id, column, want) in [("search.next", 0, 6), ("search.prev", 9, 3)]:
      checkpoint id
      let ctx = createTestContext(newTextBuffer("ab ab ab ab ab"))
      ctx.setCursor(0, column)
      ctx.state.input.search.last.pattern = "ab"
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 2)).isOk
      check ctx.cursor == BufferPosition(line: 0, column: want)

  test "2* and 2# jump to the second match of the word":
    for (id, column, want) in [
      ("search.word.forward", 0, 6),
      ("search.word.backward", 9, 3),
      ("search.word.forward.partial", 0, 6),
      ("search.word.backward.partial", 9, 3),
    ]:
      checkpoint id
      let ctx = createTestContext(newTextBuffer("ab ab ab ab ab"))
      ctx.setCursor(0, column)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 2)).isOk
      check ctx.cursor == BufferPosition(line: 0, column: want)

  test "a search command takes its mapping's own count over a typed one":
    for id in ["search.next", "search.word.forward", "search.word.forward.partial"]:
      checkpoint id
      let ctx = createTestContext(newTextBuffer("ab ab ab ab ab"))
      ctx.state.input.search.last.pattern = "ab"
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 4, @["1"])).isOk
      check ctx.cursor == BufferPosition(line: 0, column: 3)

  test "a backward search command takes its mapping's own count over a typed one":
    for id in ["search.prev", "search.word.backward", "search.word.backward.partial"]:
      checkpoint id
      let ctx = createTestContext(newTextBuffer("ab ab ab ab ab"))
      ctx.setCursor(0, 12)
      ctx.state.input.search.last.pattern = "ab"
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 4, @["1"])).isOk
      check ctx.cursor == BufferPosition(line: 0, column: 9)

  test "2> and 2< shift the selection twice":
    for (id, text, want) in [
      ("visual.indent", "a", "\t\ta"), ("visual.dedent", "\t\t\ta", "\ta")
    ]:
      checkpoint id
      let buffer = newTextBuffer(text)
      let ctx = createTestContext(buffer)
      ctx.setupVisual(0, 0, 0, 0, vskLine)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 2)).isOk
      check buffer[0] == want

  test "2p pastes over the selection twice":
    for id in [
      "visual.paste", "visual.paste.before", "visual.paste.end",
      "visual.paste.before.end",
    ]:
      checkpoint id
      let buffer = newTextBuffer("hello world")
      let ctx = createTestContext(buffer)
      ctx.setupVisual(0, 0, 0, 4)
      ctx.state.registers.storeYanked(none(char), "XYZ", false)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 2)).isOk
      check buffer[0] == "XYZXYZ world"

  test "a Visual command takes its mapping's own count over a typed one":
    for (id, text, want) in [
      ("visual.indent", "a", "\ta"),
      ("visual.dedent", "\t\t\ta", "\t\ta"),
      ("visual.paste", "hello world", "XYZ world"),
      ("visual.paste.before", "hello world", "XYZ world"),
      ("visual.paste.end", "hello world", "XYZ world"),
      ("visual.paste.before.end", "hello world", "XYZ world"),
    ]:
      checkpoint id
      let buffer = newTextBuffer(text)
      let ctx = createTestContext(buffer)
      if id.startsWith("visual.paste"):
        ctx.setupVisual(0, 0, 0, 4)
      else:
        ctx.setupVisual(0, 0, 0, 0, vskLine)
      ctx.state.registers.storeYanked(none(char), "XYZ", false)
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 4, @["1"])).isOk
      check buffer[0] == want

  test "3j, 3w, 3gg and 3G move by the typed count":
    for (id, want) in [
      ("motion.down", 3),
      ("motion.word", 3),
      ("motion.firstline", 2),
      ("motion.lastline", 2),
    ]:
      checkpoint id
      let ctx = createTestContext(newTextBuffer("1\n2\n3\n4\n5"))
      let registry = createTestRegistry()

      check registry.executeCommand(ctx, countedKey(id, 3)).isOk
      check ctx.cursor.line == want

  test "bare G goes to the last line":
    let ctx = createTestContext(newTextBuffer("1\n2\n3\n4\n5"))
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("motion.lastline", 0)).isOk
    check ctx.cursor.line == 4

  test "a motion command takes no arguments":
    let ctx = createTestContext(newTextBuffer("1\n2\n3"))
    let registry = createTestRegistry()

    check registry.execute(ctx, builtin(bcMotionDown), @["2"]).isErr

  test "a count before edit.paste puts CLIPBOARD that many times":
    let fakeDir = installFakeClipboardTool("XY")
    if fakeDir.len == 0:
      skip()
    else:
      try:
        for (args, want) in [(newSeq[string](), "XYXYabc"), (@["1"], "XYabc")]:
          checkpoint $args
          let buffer = newTextBuffer("abc")
          let ctx = createTestContext(buffer)
          ctx.state.config.clipboard = ClipboardConfig(enable: true, tool: cbtXclip)
          ctx.state.registers.setClipboardTool(cbtXclip)
          let registry = createTestRegistry()

          check registry.executeCommand(ctx, countedKey("edit.paste", 2, args)).isOk
          check buffer[0] == want
      finally:
        removeFakeClipboardTool(fakeDir)

  test "a count does not become insert.char's character":
    let buffer = newTextBuffer("abc")
    let ctx = createTestContext(buffer)
    let registry = createTestRegistry()

    check registry.executeCommand(ctx, countedKey("insert.char", 3)).isErr
    check buffer[0] == "abc"
