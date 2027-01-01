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

## Insert and Replace go on where a move of the focus or of the window's buffer
## lands, as Vim's mode outlives a move. Keys reach such a move from Insert by
## a click in another window, or by forced Insert's Ctrl-o command line; an
## LSP response that jumps reaches it with no key. The move ends what was
## typed as a cursor move in Insert does, and the next key starts typing where
## the cursor then is. Each result is Vim 9.2's.

import std/[unittest, os, options, strutils, monotimes, times]

import pkg/results
import pkg/celina
from pkg/celina/core/mouse_logic import nil
from std/tempfiles import createTempDir

import ../src/moepkg/[buffer, types, registers, editor, config, handler, editor_open]
from ../src/moepkg/editor_buffers import TargetPosition
from ../src/moepkg/command_handlers/editor_ops import toggleFileTree
from ../src/moepkg/editor_window_layout import gutterWidth
from ../src/moepkg/frontend_input import initPointerInput, PointerAction
from ../src/moepkg/insert_record import keepTypingOver
import vim_like_test_helper, clipboard_test_helper

template press(e: Editor, spec: string) =
  # A template, so a key that fails fails the test it is in.
  for key in keysOf(spec):
    check e.handleKeyCombo(key)

proc lineOf(buffer: TextBuffer, line: int): string =
  buffer.getLine(line)

proc newTestEditor(forceInsert = false): Editor =
  let config = newEditorConfig()
  config.standard.forceInsertMode = forceInsert
  config.standard.mouse = true
  result = newEditor(config)
  # newEditor's registers reach the system clipboard.
  result.state.registers = initRegisters()

proc openFile(e: Editor, dir, name, text: string): TextBuffer =
  writeFile(dir / name, text)
  require e.editFile(dir / name).isOk
  e.activeBuffer

proc pointerAt(e: Editor, win: EditorWindow, row, cell: int): tuple[y, x: int] =
  ## The screen position of the text cell `cell` of the window's screen row
  ## `row`.
  (win.viewport.y + row, win.viewport.x + e.gutterWidth(win) + cell)

template click(e: Editor, win: EditorWindow, row = 0, cell = 0) =
  ## A click on the text cell `cell` of the window's screen row `row`. A
  ## template, so a click that fails fails the test it is in.
  let at = e.pointerAt(win, row, cell)
  check e.handlePointerInput(initPointerInput(at.y, at.x))
  discard e.handlePointerInput(initPointerInput(at.y, at.x, action = paRelease))

proc otherWindow(e: Editor): EditorWindow =
  e.windowManager.windows[1 - e.windowManager.activeWindowIndex]

proc middleClickAt(y, x: int): Event =
  Event(
    kind: EventKind.Mouse,
    mouse: MouseEvent(
      kind: MouseEventKind.Press, button: mouse_logic.MouseButton.Middle, x: x, y: y
    ),
  )

proc ex(e: Editor, command: string) =
  ## Forced Insert's Ctrl-o opens the command line straight away.
  e.press("<C-o>" & command & "<Enter>")

proc autoSaveNow(e: Editor) =
  ## An auto save that is due.
  e.state.timing.lastAutoSave = getMonoTime() - initDuration(hours = 1)
  e.autoSave()

proc newTrimEditor(dir: string, forceInsert = false): Editor =
  ## Auto save is on, and files in `dir` are trimmed when saved.
  writeFile(
    dir / ".editorconfig", "root = true\n[*]\ntrim_trailing_whitespace = true\n"
  )
  result = newTestEditor(forceInsert)
  result.config.autoSave.enable = true
  result.config.autoSave.interval = 1

suite "Typing goes on after a click in another window":
  test "Insert goes on in the window clicked":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let origin = e.activeWindow
    let b = e.activeBuffer
    let other = e.otherWindow
    require other.buffer == a

    e.press("ox")
    e.click(other, cell = 1)

    check e.activeWindow == other
    check e.state.mode == EditorMode.Insert
    # The window left keeps what it typed, as one change of its own.
    check origin.mode == EditorMode.Normal
    check not b.inTransaction
    check b.lineOf(1) == "x"
    e.press("Z<Escape>")
    check a.lineOf(0) == "fZoo"
    e.press("u")
    check a.lineOf(0) == "foo"
    check b.lineOf(1) == "x"

  test "Replace goes on as Replace":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let other = e.otherWindow

    e.press("Rx")
    e.click(other)
    e.press("Z")

    check e.state.mode == EditorMode.Replace
    check a.lineOf(0) == "Zoo"

  test "a click on a buffer that cannot change leaves typing for the way back":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    a.readOnly = true
    require e.vsplit(some(dir / "b.txt")).isOk
    let origin = e.activeWindow
    let b = e.activeBuffer
    let other = e.otherWindow

    e.press("ox")
    e.click(other)

    check e.activeWindow == other
    check e.state.mode == EditorMode.Normal
    check not a.inTransaction
    check not b.inTransaction
    # Typing waits in the editor, not in the window left.
    check origin.mode == EditorMode.Normal
    require e.state.parkedTyping.isSome
    check e.state.parkedTyping.get.mode == EditorMode.Insert
    e.click(origin, row = 1)
    check e.state.mode == EditorMode.Insert
    e.press("Z")
    check b.lineOf(1) == "Zx"

  test "typing waiting for a window goes on in another window that can take it":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    a.readOnly = true
    require e.vsplit(some(dir / "b.txt")).isOk
    let readOnly = e.otherWindow
    require e.vsplit(some(dir / "c.txt")).isOk
    let typed = e.activeWindow
    var third: EditorWindow
    for win in e.windowManager.windows:
      if win != readOnly and win != typed:
        third = win
    require third != nil

    e.press("ix")
    e.click(readOnly)
    check e.state.mode == EditorMode.Normal
    e.click(third)

    check e.activeWindow == third
    check e.state.mode == EditorMode.Insert
    check e.state.parkedTyping.isNone
    check typed.mode == EditorMode.Normal
    e.press("Q")
    check third.buffer.lineOf(0)[0] == 'Q'

  test "a key in a window that cannot take typing ends the typing waiting":
    # The window shows Normal mode, so the key is a Normal command, as one
    # typed after Vim's Escape: typing does not come back on a later move.
    for keys in ["<Escape>", "j", ":<Escape>"]:
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      let a = e.openFile(dir, "a.txt", "foo\nbar\n")
      a.readOnly = true
      require e.vsplit(some(dir / "b.txt")).isOk
      let typed = e.activeWindow
      let readOnly = e.otherWindow

      e.press("ix")
      e.click(readOnly)
      require e.state.parkedTyping.isSome
      require e.state.parkedTyping.get.mode == EditorMode.Insert
      e.press(keys)
      check e.state.parkedTyping.isNone
      e.click(typed)
      check e.activeWindow == typed
      check e.state.mode == EditorMode.Normal

  test "a window that comes to take typing does not start it while the focus stays":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    a.readOnly = true
    require e.vsplit(some(dir / "b.txt")).isOk
    let readOnly = e.otherWindow

    e.press("ix")
    e.click(readOnly)
    a.readOnly = false
    e.syncActiveWindow()

    check e.activeWindow == readOnly
    check e.state.mode == EditorMode.Normal

  test "a move in a Visual-block insert copies nothing":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    discard e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let b = e.activeBuffer
    let typed = e.activeWindow
    let other = e.otherWindow
    e.press("iaaa<Enter>bbb<Enter>ccc<Escape>gg0")

    e.press("<C-v>jjIX")
    e.click(other)

    check b.lineOf(0) == "Xaaa"
    check b.lineOf(1) == "bbb"
    check b.lineOf(2) == "ccc"
    # Where typing left it, not the block's top left.
    check typed.cursor == BufferPosition(line: 0, column: 1)
    check e.state.mode == EditorMode.Insert

  test "a window the focus left is not left typing on a buffer that cannot change":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    a.readOnly = true
    let b = e.openFile(dir, "b.txt", "bar\n")
    let origin = e.activeWindow

    e.press("ix")
    e.toggleFileTree(none(string), b)
    require e.activeWindow != origin
    # The window left goes onto the read-only buffer while the focus is away.
    e.press(":bd! " & dir / "b.txt" & "<Enter>")
    require origin.buffer == a
    check origin.mode == EditorMode.Normal
    # The keys typed in the FileTree ended the typing waiting there.
    check e.state.parkedTyping.isNone
    e.focusWindow(e.windowManager.windows.find(origin))

    check e.activeWindow == origin
    check e.state.mode == EditorMode.Normal

  test "Ctrl-U stops where typing started before the focus left and came back":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    a.readOnly = true
    require e.vsplit(some(dir / "b.txt")).isOk
    let b = e.activeBuffer
    let readOnly = e.otherWindow

    let typed = e.activeWindow
    e.press("iabc def")
    e.click(readOnly)
    # By a click: a key there would end the typing waiting.
    e.click(typed, cell = 5)
    require e.state.mode == EditorMode.Insert
    e.press("gh<C-u>")

    check b.lineOf(0) == "ef"

  # Typing starts in one window on `hello world foo`, and clicks move it.
  for (name, start, first, clicks, last, other, typed) in [
    (
      "typed, then clicked away",
      2,
      "iXY",
      @[(1, 9)],
      "gh<C-u>",
      "held foo",
      "heXYllo world foo",
    ),
    (
      "clicked away, then typed",
      2,
      "i",
      @[(1, 9)],
      "gh<C-u>",
      "hello world foo",
      "hello world foo",
    ),
    (
      "clicked away, nothing typed",
      2,
      "i",
      @[(1, 9)],
      "<C-u>",
      "held foo",
      "hello world foo",
    ),
    (
      "clicked twice",
      2,
      "iXY",
      @[(1, 6), (1, 9)],
      "gh<C-u>",
      "held foo",
      "heXYllo world foo",
    ),
    (
      "clicked left of the start",
      5,
      "iXY",
      @[(1, 2)],
      "gh<C-u>",
      "hello world foo",
      "helloXY world foo",
    ),
    (
      "back after typing",
      2,
      "iXY",
      @[(1, 6), (0, 9)],
      "gh<C-u>",
      "hello world foo",
      "heorld foo",
    ),
    (
      "back, nothing typed",
      2,
      "i",
      @[(1, 6), (0, 9)],
      "gh<C-u>",
      "hello world foo",
      "hello world foo",
    ),
  ]:
    test "where Ctrl-U stops comes along: " & name:
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      let a = e.openFile(dir, "a.txt", "hello world foo\n")
      writeFile(dir / "b.txt", "hello world foo\n")
      require e.vsplit(some(dir / "b.txt")).isOk
      let b = e.activeBuffer
      let windows = [e.activeWindow, e.otherWindow]
      # Where the other window's cursor was does not matter.
      windows[1].cursor = BufferPosition(line: 0, column: 4)
      e.activeWindow.cursor = BufferPosition(line: 0, column: start)

      e.press(first)
      for (window, cell) in clicks:
        e.click(windows[window], cell = cell)
      e.press(last)

      check a.lineOf(0) == other
      check b.lineOf(0) == typed

  test "a click on the auto-indented line it empties lands at the line's start":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "    foo\n")
    require e.vsplit().isOk
    let other = e.otherWindow
    require other.buffer == a

    e.press("A<Enter>")
    require a.lineOf(1) == "    "
    e.click(other, row = 1, cell = 3)

    check a.lineOf(1) == ""
    check e.cursor == BufferPosition(line: 1, column: 0)
    e.press("xy<Backspace>")
    check a.lineOf(1) == "x"

  test "an auto save after the move keeps the space just typed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    writeFile(
      dir / ".editorconfig", "root = true\n[*]\ntrim_trailing_whitespace = true\n"
    )
    let e = newTestEditor()
    e.config.autoSave.enable = true
    e.config.autoSave.interval = 1
    discard e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let b = e.activeBuffer
    let typed = e.activeWindow

    e.press("ifoo  ")
    e.focusWindow(e.windowManager.windows.find(e.otherWindow))
    e.focusWindow(e.windowManager.windows.find(typed))
    require e.cursor.column == 5
    e.autoSaveNow()

    check not b.isModified
    check readFile(dir / "b.txt") == "foo  "
    check e.state.mode == EditorMode.Insert
    check e.cursor == BufferPosition(line: 0, column: 5)
    e.press("bar")
    check b.lineOf(0) == "foo  bar"

  test "an auto save in forced Insert keeps the space just typed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\nend  \n")
    e.enforceModePolicy()
    e.press("<End>  ")
    require a.lineOf(0) == "foo  "
    e.autoSaveNow()

    check not a.isModified
    check readFile(dir / "a.txt") == "foo  \nend\n"
    check e.state.mode == EditorMode.Insert
    check e.cursor == BufferPosition(line: 0, column: 5)
    e.press("bar")
    check a.lineOf(0) == "foo  bar"

  test "an auto save in forced Insert trims a line once the cursor has left it":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\n")
    e.enforceModePolicy()
    e.press("<End> ")
    e.autoSaveNow()
    require readFile(dir / "a.txt") == "foo \n"

    e.press("<Enter>x")
    e.autoSaveNow()
    check a.lineOf(0) == "foo"
    check readFile(dir / "a.txt") == "foo\nx\n"

  test "Ctrl-W takes the whole word after an auto save trimmed where typing began":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo  \n")
    e.enforceModePolicy()
    e.press("<End><Enter>x")
    e.autoSaveNow()
    require a.lineOf(0) == "foo"
    e.press("<Backspace><Backspace>")
    require e.cursor == BufferPosition(line: 0, column: 3)
    e.press("barbaz<C-w>")
    check a.lineOf(0) == "foo"

  test "an auto save brings back the cursor of another window on a line it trims":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let a = e.openFile(dir, "a.txt", "foo\nend  \n")
    e.press("x:split<Enter>")
    require e.windowManager.windows.len == 2
    let other = e.otherWindow
    require other.buffer == a
    other.cursor = BufferPosition(line: 1, column: 4)
    e.autoSaveNow()
    require a.lineOf(1) == "end"
    check other.cursor == BufferPosition(line: 1, column: 2)

  test "an auto save during Ctrl-o keeps the space just typed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let a = e.openFile(dir, "a.txt", "foo\n")
    e.press("A <C-o>")
    require e.state.resumesInsert
    e.autoSaveNow()
    check not a.isModified
    check readFile(dir / "a.txt") == "foo \n"
    e.press(":noh<Enter>bar")
    check a.lineOf(0) == "foo bar"

  test "an auto save while Insert waits for a window keeps the space just typed":
    for forced in [false, true]:
      checkpoint "forceInsertMode: " & $forced
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTrimEditor(dir, forceInsert = forced)
      let a = e.openFile(dir, "a.txt", "foo\nend  \n")
      e.enforceModePolicy()
      e.press(if forced: "<End> " else: "A ")
      e.parkTyping()
      require e.state.parkedTyping.isSome
      e.autoSaveNow()
      check readFile(dir / "a.txt") == "foo \nend\n"
      e.landTyping()
      e.press("bar")
      check a.lineOf(0) == "foo bar"

  test "an auto save while Insert waits trims the cursor's line in other windows":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let b = e.openFile(dir, "b.txt", "foo\nend\n")
    e.press("A  <Esc>:split<Enter>")
    require e.windowManager.windows.len == 2
    discard e.openFile(dir, "a.txt", "foo\n")
    require e.otherWindow.buffer == b
    require e.otherWindow.cursor.line == 0
    e.press("A ")
    e.parkTyping()
    require e.state.parkedTyping.isSome
    e.autoSaveNow()
    check readFile(dir / "b.txt") == "foo\nend\n"
    check readFile(dir / "a.txt") == "foo \n"

  test "an auto save during Ctrl-o trims the other files":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let b = e.openFile(dir, "b.txt", "foo\nend  \n")
    e.press("x")
    let a = e.openFile(dir, "a.txt", "foo\nend  \n")
    e.press("A <C-o>")
    require e.state.resumesInsert
    require b.isModified
    e.autoSaveNow()
    check readFile(dir / "b.txt") == "oo\nend\n"
    # Only the line typed on is kept in the file typed in.
    check a.lineOf(0) == "foo "
    e.press(":noh<Enter>bar<Esc>")
    check a.lineOf(0) == "foo bar"

  test "an auto save writes no unmodified file to trim the space it kept":
    for forced in [false, true]:
      checkpoint "forceInsertMode: " & $forced
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTrimEditor(dir, forceInsert = forced)
      let a = e.openFile(dir, "a.txt", "foo\nend\n")
      e.enforceModePolicy()
      e.press(if forced: "<End> " else: "A ")
      e.autoSaveNow()
      require readFile(dir / "a.txt") == "foo \nend\n"
      e.press(if forced: "<Down>" else: "<Esc>j")
      removeFile(dir / "a.txt")
      e.autoSaveNow()
      check a.lineOf(0) == "foo "
      check not fileExists(dir / "a.txt")
      # An explicit write trims it, modified or not.
      if forced:
        e.ex("w")
      else:
        e.press(":w<Enter>")
      check readFile(dir / "a.txt") == "foo\nend\n"

  test "a trim rolled back is no outside change to the typing":
    let e = newTestEditor(forceInsert = true)
    e.config.standard.autoIndent = true
    let a = e.activeBuffer
    e.enforceModePolicy()
    e.press("    foo<Enter>")
    require a.lineOf(1) == "    "
    require e.commitForcedInsertBoundary().isOk
    let
      before = a.contentVersion
      text = a.textId
    require a.beginTransaction("trim").isOk
    require a.replaceLine(0, "foo").isOk
    check a.textId != text
    require a.rollbackTransaction().isOk
    # How auto save tells a clean rollback.
    require a.textId == text
    require a.contentVersion != before
    e.state.keepTypingOver(a, before)
    check e.state.editState.typing.lastVersion == a.contentVersion
    e.press("<Up>")
    check a.lineOf(1) == ""

  test "an auto save leaves alone an unmodified file with trailing spaces":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo  \nend\n")
    e.enforceModePolicy()
    e.press("<Down>")
    e.autoSaveNow()
    check a.lineOf(0) == "foo  "
    check readFile(dir / "a.txt") == "foo  \nend\n"

  test "an untouched auto-indent comes off after an auto save trims another line":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    e.config.standard.autoIndent = true
    let a = e.openFile(dir, "a.txt", "    foo\nend  \n")
    e.enforceModePolicy()
    e.press("<End><Enter>")
    require a.lineOf(1) == "    "
    e.autoSaveNow()
    require a.lineOf(1) == "    "
    require a.lineOf(2) == "end"

    e.press("<Down>")
    check a.lineOf(1) == ""

  test "an auto save in Normal mode trims the cursor's line too":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let a = e.openFile(dir, "a.txt", "foo\nend  \n")
    e.press("A  <Esc>")
    require e.cursor.column == 4
    e.autoSaveNow()
    check not a.isModified
    check readFile(dir / "a.txt") == "foo\nend\n"
    check e.cursor == BufferPosition(line: 0, column: 2)

  test "an auto save trims the cursor's line in a window not typed in":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    let b = e.openFile(dir, "b.txt", "foo\nend\n")
    e.press("A  <Esc>:split<Enter>")
    require e.windowManager.windows.len == 2
    let a = e.openFile(dir, "a.txt", "foo\n")
    e.press("A ")
    require e.state.mode == EditorMode.Insert
    require e.otherWindow.buffer == b
    require e.otherWindow.cursor.line == 0
    e.autoSaveNow()
    check readFile(dir / "b.txt") == "foo\nend\n"
    check readFile(dir / "a.txt") == "foo \n"
    e.press("x")
    check a.lineOf(0) == "foo x"

  test "an auto save during a search after Ctrl-o keeps the space just typed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir)
    e.config.standard.incrementalSearch = true
    let a = e.openFile(dir, "a.txt", "foo\nmid\nend\n")
    e.press("A <C-o>/end")
    require e.cursor.line == 2
    e.autoSaveNow()
    check a.lineOf(0) == "foo "
    e.press("<Esc>bar")
    check a.lineOf(0) == "foo bar"

  test "an auto save after a key in another view keeps the space typed in forced Insert":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTrimEditor(dir, forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\nend\n")
    e.enforceModePolicy()
    e.press("<End> ")
    e.parkTyping()
    e.state.endTypingWait()
    e.autoSaveNow()
    check a.lineOf(0) == "foo "
    e.landTyping()
    e.press("bar")
    check a.lineOf(0) == "foo bar"

  test "a paste after the click is one undo step with the typing after it":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let other = e.otherWindow

    e.press("ix")
    e.click(other)
    check e.handlePaste("P")
    e.press("Z<Escape>")
    check a.lineOf(0) == "PZfoo"
    e.press("u")

    check a.lineOf(0) == "foo"

  test "typing starts at the character clicked, wherever the window left typed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let other = e.otherWindow

    # Typing stands past the end of line 1, as it would on the line clicked.
    e.press("Aab")
    e.click(other, cell = 2)
    e.press("Z<Escape>")

    check a.lineOf(0) == "foZo"

  test "a click right of the text types on after its last character":
    for keys in ["ix", "Rx"]:
      for sameWindow in [false, true]:
        let dir = createTempDir("moe_typing_moves", "")
        defer:
          removeDir(dir)
        let e = newTestEditor()
        let a = e.openFile(dir, "a.txt", "foo\nbar\n")
        require e.vsplit(some(dir / "b.txt")).isOk
        if sameWindow:
          e.click(e.otherWindow)
        let target = if sameWindow: e.activeWindow else: e.otherWindow

        e.press(keys)
        e.click(target, row = 1, cell = 10)
        e.press("Z")

        check a.lineOf(1) == "barZ"

  test "a click right of the text in Normal is on its last character":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    discard e.openFile(dir, "a.txt", "foo\n")
    e.click(e.activeWindow, cell = 10)
    check e.cursor == BufferPosition(line: 0, column: 2)

  test "a drag in another window suspends Insert, as one in the same window does":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    discard e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let other = e.otherWindow
    let x = other.viewport.x + e.gutterWidth(other)

    e.press("ox")
    check e.handlePointerInput(initPointerInput(other.viewport.y, x))
    check e.handlePointerInput(
      initPointerInput(other.viewport.y, x + 2, action = paDrag)
    )
    discard e.handlePointerInput(
      initPointerInput(other.viewport.y, x + 2, action = paRelease)
    )

    check e.activeWindow == other
    check e.state.mode == EditorMode.Visual
    e.press("<Escape>")
    check e.activeWindow == other
    check e.state.mode == EditorMode.Insert

  test "a selection in a window that cannot take typing ends the typing waiting":
    for clicks in [1, 2]:
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      let a = e.openFile(dir, "a.txt", "hello world\n")
      a.readOnly = true
      require e.vsplit(some(dir / "b.txt")).isOk
      let typed = e.activeWindow
      let readOnly = e.otherWindow

      e.press("ix")
      e.click(readOnly, cell = 1)
      require e.state.parkedTyping.isSome
      require e.state.parkedTyping.get.mode == EditorMode.Insert
      let at = e.pointerAt(readOnly, 0, 1)
      check e.handlePointerInput(initPointerInput(at.y, at.x, clickCount = clicks))
      if clicks == 1:
        check e.handlePointerInput(initPointerInput(at.y, at.x + 3, action = paDrag))
      discard e.handlePointerInput(initPointerInput(at.y, at.x + 3, action = paRelease))
      check e.state.mode == EditorMode.Visual
      check e.state.parkedTyping.isNone

      e.click(typed)
      check e.activeWindow == typed
      check e.state.mode == EditorMode.Normal

  test "`.` repeats what was typed after the click, as the click ends the typing":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    let other = e.otherWindow

    e.press("ox")
    e.click(other)
    e.press("Z<Escape>.")

    check a.lineOf(0) == "ZZfoo"

suite "Typing goes on after a jump":
  test "undo puts the cursor where the jump landed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let b = e.openFile(dir, "b.txt", "one\ntwo\nthree\n")
    discard e.openFile(dir, "a.txt", "foo\n")

    e.press("ox")
    # As an LSP response, which no key runs.
    check e.jumpTo(
      JumpSubject(isBuffer: true, id: b.id),
      some(TargetPosition(line: 2, column: 0)),
      vpInPlace,
    ).isOk

    check e.activeBuffer == b
    check e.state.mode == EditorMode.Insert
    check not b.inTransaction
    e.press("Z<Escape>")
    check b.lineOf(2) == "Zthree"
    e.press("ggu")
    check b.lineOf(2) == "three"
    check e.activeWindow.cursor.line == 2

  test "undo puts the cursor where typing began after the keys that only moved it":
    for (enter, mode) in [("i", EditorMode.Insert), ("R", EditorMode.Replace)]:
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      let a = e.openFile(dir, "a.txt", "one\ntwo\nthree\nfour\n")
      require e.vsplit(some(dir / "b.txt")).isOk

      e.press(enter)
      e.click(e.otherWindow)
      e.press("<Down><Down><Right>x")
      check e.state.mode == mode
      check a.lineOf(2) == (if enter == "i": "txhree" else: "txree")
      e.press("<Escape>gg0u")

      check a.lineOf(2) == "three"
      check e.cursor == BufferPosition(line: 2, column: 1)

  test "undo puts the cursor where typing began after a move in plain Insert":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    discard e.openFile(dir, "a.txt", "one\ntwo\nthree\n")

    e.press("i<Down><Down>x<Escape>u")

    check e.cursor == BufferPosition(line: 2, column: 0)

  test "undo in forced Insert puts the cursor where the jump landed":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let b = e.openFile(dir, "b.txt", "one\ntwo\nthree\n")
    discard e.openFile(dir, "a.txt", "foo\n")

    e.press("x")
    check e.jumpTo(
      JumpSubject(isBuffer: true, id: b.id),
      some(TargetPosition(line: 2, column: 0)),
      vpInPlace,
    ).isOk

    check e.state.mode == EditorMode.Insert
    check not b.inTransaction
    e.press("Z")
    check b.lineOf(2) == "Zthree"
    e.ex("undo")
    check b.lineOf(2) == "three"
    check e.activeWindow.cursor.line == 2

  test "Replace may land past the end of the line":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor()
    let b = e.openFile(dir, "b.txt", "one\nabc\n")
    discard e.openFile(dir, "a.txt", "foo\n")

    e.press("Rx")
    check e.jumpTo(
      JumpSubject(isBuffer: true, id: b.id),
      some(TargetPosition(line: 1, column: 3)),
      vpInPlace,
    ).isOk

    check e.state.mode == EditorMode.Replace
    e.press("Z")
    check b.lineOf(1) == "abcZ"

when defined(posix):
  suite "A middle click in Replace types over the text":
    test "in the window clicked, one undo step with the typing after it":
      let fakeDir = installFakeClipboardTool("PあQ")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "foo\n")
      require e.vsplit(some(dir / "b.txt")).isOk
      let b = e.activeBuffer
      e.press("iabcdef<Escape>0")
      e.click(e.otherWindow)
      let target = e.otherWindow

      e.press("Rx")
      let at = e.pointerAt(target, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.lineOf(0) == "xoo"
      check e.activeWindow == target
      check e.state.mode == EditorMode.Replace
      check b.lineOf(0) == "PあQdef"
      e.press("Z")
      check b.lineOf(0) == "PあQZef"
      e.press("<Backspace><Backspace>")
      check b.lineOf(0) == "Pあcdef"
      e.press("<Escape>u")
      check b.lineOf(0) == "abcdef"

    test "in the window clicked after a selection made in Replace":
      let fakeDir = installFakeClipboardTool("PQ")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      for forced in [false, true]:
        checkpoint $forced
        let e = newTestEditor()
        e.config.clipboard.enable = true
        e.config.clipboard.tool = cbtXclip
        discard e.openFile(dir, "a" & $forced & ".txt", "foo bar\n")
        require e.vsplit(some(dir / "b" & $forced & ".txt")).isOk
        let b = e.activeBuffer
        e.press("iabcdef<Escape>0")
        e.click(e.otherWindow)
        let target = e.otherWindow

        e.press("R")
        e.config.standard.forceInsertMode = forced
        for (column, action) in [(1, paPress), (4, paDrag), (4, paRelease)]:
          let at = e.pointerAt(e.activeWindow, 0, column)
          check e.handlePointerInput(initPointerInput(at.y, at.x, action = action))
        check e.state.mode == EditorMode.Visual
        let at = e.pointerAt(target, 0, 0)
        discard e.handleEvent(middleClickAt(at.y, at.x))

        check e.activeWindow == target
        check e.state.mode == EditorMode.Replace
        check not e.state.resumesInsert
        e.press("Z")
        check b.lineOf(0) == "PQZdef"
        # Forced Insert would type the `u`.
        e.config.standard.forceInsertMode = false
        e.press("<Escape>u")
        check b.lineOf(0) == "abcdef"

    test "in the same window, and a line break splits the line":
      let fakeDir = installFakeClipboardTool("P\nQ")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "abcdef\n")

      e.press("Rx")
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.lineOf(0) == "xP"
      check a.lineOf(1) == "Qdef"
      check e.state.mode == EditorMode.Replace

    test "a paste longer than the line goes on past its end":
      let fakeDir = installFakeClipboardTool("PあQR\n\nS")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "aいc\nnext\n")

      e.press("R")
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.lineOf(0) == "PあQR"
      check a.lineOf(1) == ""
      check a.lineOf(2) == "S"
      check a.lineOf(3) == "next"
      check e.cursor == BufferPosition(line: 2, column: 1)
      # Each character typed over comes back by itself.
      e.press("<Backspace><Backspace><Backspace><Backspace><Backspace>")
      check a.lineOf(0) == "Pあc"
      check a.lineOf(1) == "next"
      e.press("<Backspace><Backspace>")
      check a.lineOf(0) == "aいc"
      e.press("<Escape>u")
      check a.lineOf(0) == "aいc"

    test "whole lines go above the line, which keeps its text":
      let fakeDir = installFakeClipboardTool("n1\nn2\n")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "abcdef\n")

      e.press("RXY")
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check (a.lineOf(0), a.lineOf(1), a.lineOf(2)) == ("n1", "n2", "XYcdef")
      check e.cursor == BufferPosition(line: 2, column: 0)
      check e.state.mode == EditorMode.Replace
      e.press("Z")
      check a.lineOf(2) == "ZYcdef"
      # Only what was typed since comes back.
      e.press("<Backspace>")
      check a.lineOf(2) == "XYcdef"
      e.press("<Backspace>")
      check (a.lineOf(1), a.lineOf(2)) == ("n2", "XYcdef")
      e.press("<Escape>u")
      check a.lineOf(0) == "abcdef"

    test "whole lines go into a raw buffer, as they replace nothing":
      let fakeDir = installFakeClipboardTool("new\n")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "abc\xff\n")
      require a.keepRaw

      e.press("R")
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check (a.lineOf(0), a.lineOf(1)) == ("new", "abc\xff")

    test "a long line is typed over in one edit":
      const Length = 200_000
      let fakeDir = installFakeClipboardTool('b'.repeat(Length))
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", 'a'.repeat(Length + 1) & "\n")

      e.press("R")
      let
        version = a.contentVersion
        at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.lineOf(0) == 'b'.repeat(Length) & "a"
      # The edits do not grow with the text.
      check a.contentVersion - version < 10

    test "a paste that would replace raw bytes fails without changing the text":
      let fakeDir = installFakeClipboardTool("\nX")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "abc\xff\n")
      require a.keepRaw

      e.press("R")
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.len == 1
      check a.lineOf(0) == "abc\xff"
      check e.state.mode == EditorMode.Replace
      check e.state.statusMessage ==
        "Paste failed: Cannot replace: buffer holds raw undecodable bytes"

    test "appending past the end of a raw buffer still works":
      let fakeDir = installFakeClipboardTool("Z")
      defer:
        removeFakeClipboardTool(fakeDir)
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor()
      e.config.clipboard.enable = true
      e.config.clipboard.tool = cbtXclip
      let a = e.openFile(dir, "a.txt", "abc\xff\n")
      require a.keepRaw

      e.press("R")
      e.cursor = BufferPosition(line: 0, column: a.getLineLen(0))
      let at = e.pointerAt(e.activeWindow, 0, 0)
      discard e.handleEvent(middleClickAt(at.y, at.x))

      check a.lineOf(0) == "abc\xffZ"
      check e.state.mode == EditorMode.Replace

suite "Typing goes on after forced Insert's Ctrl-o command":
  test ":vsplit types on where typing stood, as Vim's Ctrl-o :vsplit":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\n")
    let origin = e.activeWindow
    require e.state.mode == EditorMode.Insert

    e.press("<End>x")
    e.ex("vs")

    check e.windowManager.windows.len == 2
    check e.activeWindow != origin
    check e.state.mode == EditorMode.Insert
    # The window left holds no session of its own.
    check origin.mode == EditorMode.Normal
    e.press("Z")
    check a.lineOf(0) == "fooxZ"
    check a.inTransaction

  test ":vsplit on an untouched auto-indent types on at the line's start":
    # Vim's Ctrl-o takes the indent off before `:vsplit` copies the cursor.
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "    foo\n")
    require e.state.mode == EditorMode.Insert

    e.press("<End><Enter>")
    require a.lineOf(1) == "    "
    e.ex("vs")

    check e.windowManager.windows.len == 2
    check e.state.mode == EditorMode.Insert
    check a.lineOf(1) == ""
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 0)
    e.press("Z")
    check a.lineOf(1) == "Z"
    check e.activeWindow.cursor == BufferPosition(line: 1, column: 1)

  test "going back to the window left types on where typing stood":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\n")
    let origin = e.activeWindow

    e.press("<End>x")
    e.ex("vs")
    e.ex("q")

    check e.activeWindow == origin
    check e.state.mode == EditorMode.Insert
    e.press("Z")
    check a.lineOf(0) == "fooxZ"

  test "the column Up and Down aim for outlives a visit to a split":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "0123456789abcdef\nabc\n0123456789abcdef\n")

    for _ in 1 .. 10:
      e.press("<Right>")
    e.press("<Down>")
    e.ex("vs")
    e.ex("q")
    e.press("<Down>Z")

    check a.lineOf(2) == "0123456789Zabcdef"

  test ":q on a split types on in the window the focus goes to":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\nbar\n")
    require e.vsplit().isOk
    let other = e.otherWindow

    e.press("<Down>x")
    e.ex("q")

    check e.windowManager.windows.len == 1
    check e.activeWindow == other
    check e.state.mode == EditorMode.Insert
    e.press("Z")
    check a.lineOf(0) == "Zfoo"
    check a.lineOf(1) == "xbar"

  test ":bd types on in the buffer shown next, as Vim's Ctrl-o :bdelete":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let b = e.openFile(dir, "b.txt", "orig\n")
    let a = e.openFile(dir, "a.txt", "foo\n")

    e.ex("bd")

    check e.bufferIndexById(a.id) < 0
    check e.activeBuffer == b
    check e.state.mode == EditorMode.Insert
    e.press("Z")
    check b.lineOf(0) == "Zorig"

  test ":q! on the last window types on in the hidden change it goes to":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let b = e.openFile(dir, "b.txt", "orig\n")
    check b.insertText(BufferPosition(line: 0, column: 0), "B:").isOk
    let a = e.openFile(dir, "a.txt", "foo\n")

    e.press("x")
    e.ex("q!")

    check e.activeBuffer == b
    check e.state.mode == EditorMode.Insert
    check not a.isModified
    e.press("Z")
    check b.lineOf(0) == "ZB:orig"

suite "Forced Insert keeps the cursor past the end of the line":
  test "closing a viewer goes back past the end":
    # `:ls` covers the window, `:help` opens a split.
    for command in ["ls", "help"]:
      let dir = createTempDir("moe_typing_moves", "")
      defer:
        removeDir(dir)
      let e = newTestEditor(forceInsert = true)
      let a = e.openFile(dir, "a.txt", "foo\n")

      e.press("<End>")
      e.ex(command)
      require e.activeWindow.viewerEntry.isSome
      e.press("q")

      check e.activeBuffer == a
      check e.state.mode == EditorMode.Insert
      e.press("x")
      check a.lineOf(0) == "foox"

  test ":q of a read-only window goes back past the end":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    let a = e.openFile(dir, "a.txt", "foo\n")
    require e.vsplit(some(dir / "b.txt")).isOk
    e.activeBuffer.readOnly = true
    let readOnly = e.activeWindow

    e.click(e.otherWindow)
    e.press("<End>")
    e.click(readOnly)
    e.press(":q<Enter>")

    check e.activeBuffer == a
    check e.state.mode == EditorMode.Insert
    e.press("x")
    check a.lineOf(0) == "foox"

  test "closing a viewer whose tab :bd moved under it resumes Insert":
    let dir = createTempDir("moe_typing_moves", "")
    defer:
      removeDir(dir)
    let e = newTestEditor(forceInsert = true)
    discard e.openFile(dir, "a.txt", "foo\n")
    let b = e.openFile(dir, "b.txt", "bar\n")
    e.ex("ls")
    require e.activeWindow.viewerEntry.isSome
    require e.deleteBufferById(b.id).isOk
    require e.activeWindow.tabBufferId != b.id
    e.press("q")

    check e.state.mode == EditorMode.Insert
    check e.state.parkedTyping.isNone
