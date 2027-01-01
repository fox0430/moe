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

## Tests for handler.nim: what the keys do in Normal and Visual mode, and how
## mappings and messages take part.

import std/[unittest, options, tables, posix, sequtils, deques, json]
from std/strutils import contains, count, escape, join, repeat, split, strip

import pkg/chronos
import ../src/moepkg/celina_backend
import visual_test_helper, clipboard_test_helper, isolation_test_helper
import
  ../src/moepkg/[
    buffer, types, modes, registers, editor, config, filer, key_bindings, render_utils,
    frontend_input, key_router, macro_recording, wanted_column, config_mode, viewer_mode,
  ]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/terminal_mode
import ../src/moepkg/command_handlers/[handler_result, result_processor]
import ../src/moepkg/hit_enter

import handler_test_helper

isolateUserDirs()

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

suite "handleKeyCombo - the f and t highlight":
  proc press(e: Editor, keys: varargs[string]) =
    for key in keys:
      discard e.handleKeyCombo(parseKeyCombo(key).get)

  test "a command the registry does not run ends it":
    for keys in [@["f", "a"], @["v", "f", "a"]]:
      checkpoint $keys
      let e = newEditor(newEditorConfig())
      let buf = newTextBuffer("banana")
      e.windowManager.windows[0].setTab(buf)
      e.windowManager.windows[0].viewport = ViewPort(width: 80, height: 24)
      e.motionController.bindToWindow(e.activeWindow)
      check e.hsplit().isOk
      for key in keys:
        e.press(key)
      check e.state.ui.findCharMatches == @[1, 3, 5]
      e.press("C-w", "w")
      check e.state.ui.findCharMatches.len == 0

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

  test "the Debug mode's mappings apply":
    let e = createEditorForLayers("")
    discard e.processResult(HandlerResult(kind: hrDebug), e.activeBuffer)
    require e.state.mode == EditorMode.Debug
    e.map(EditorMode.Debug, "x", "j")

    e.press("x")

    check e.activeWindow.modeState.debug.selectedIndex == 1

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
      mskConfig,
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
