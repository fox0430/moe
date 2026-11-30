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

## 'foldmethod' indent: the folds made from the indent of the lines, kept
## open or closed across edits, as in Vim.

import std/[options, os, random, sequtils, strutils, unittest]

import pkg/celina

import ../src/moepkg/[buffer, config, editor, editor_buffers, editor_frame, registers]
import ../src/moepkg/handler {.all.}
import vim_like_test_helper

proc press(e: Editor, spec: string) =
  let frameBuffer = newBuffer(80, 24)
  for key in keysOf(spec):
    check e.handleKeyCombo(key)
    discard e.updateForFrame(frameBuffer)

proc foldClosed(e: Editor): seq[int] =
  ## Vim's foldclosed() of every line, 0-based: the first line of the closed
  ## fold drawn there, or -1.
  for line in 0 ..< e.activeBuffer.len:
    let fold = e.activeBuffer.foldState.getCollapsedFoldAt(line)
    result.add(if fold.isSome: fold.get.startLine else: -1)

proc ranges(b: TextBuffer): seq[(int, int)] =
  for f in b.foldState.folds:
    result.add (f.startLine, f.endLine)

proc levels(lines: openArray[string], shiftWidth = 2, tabStop = 8): seq[int] =
  result = lines.mapIt(indentFoldLevel(it, shiftWidth, tabStop))
  result.resolveIndentFoldLevels

suite "Indent fold levels, as Vim's foldlevel()":
  # Measured in Vim 9.2 (`vim -u NONE`, sw=2 ts=8, fdm=indent).
  test "a blank line takes the lower of the lines around it, 0 past an end":
    check levels(["", "a", "  b", "", "  c", "", "d", "", "  e", ""]) ==
      @[0, 0, 1, 1, 1, 0, 0, 0, 1, 0]
    check levels(["", "  a", "  b", ""]) == @[0, 1, 1, 0]
    check levels(["  a", "", "  b"]) == @[1, 1, 1]

  test "a line starting with # is taken from the lines around it":
    check levels(["a", "  b", "# x", "  c", "d", "  #y", "  e", "#z", "", "f"]) ==
      @[0, 1, 1, 1, 0, 0, 1, 0, 0, 0]
    check levels(["a", "    b", "", "#x", "    c"]) == @[0, 2, 2, 2, 2]

  test "a tab goes to the next tab stop and the level rounds down":
    check levels(["a", " b", "\tc", "   d", "  \t e"]) == @[0, 0, 4, 1, 4]

  test "shiftwidth 3 and tabstop 4":
    check levels(["\t x", "      y", " \tz"], 3, 4) == @[1, 2, 1]

  test "the level stops at 'foldnestmax'":
    check levels([repeat(' ', 100) & "x"], 2) == @[FoldNestMax]

suite "Folds made from the levels":
  test "a run at level n or deeper makes a fold of depth n, outer first":
    check foldsFromLevels([0, 1, 2, 2, 1, 0]) ==
      @[
        IndentFold(startLine: 1, endLine: 4, depth: 1),
        IndentFold(startLine: 2, endLine: 3, depth: 2),
      ]

  test "a heading line stays out of its fold":
    check indentFolds(["def foo():", "  a", "  b", "x"], 2, 8) ==
      @[IndentFold(startLine: 1, endLine: 2, depth: 1)]

  test "a one-line run makes a fold too, as in Vim":
    check foldsFromLevels([0, 1, 2, 1, 0, 1]) ==
      @[
        IndentFold(startLine: 1, endLine: 3, depth: 1),
        IndentFold(startLine: 2, endLine: 2, depth: 2),
        IndentFold(startLine: 5, endLine: 5, depth: 1),
      ]

  test "the lines may start past the first":
    check foldsFromLevels([1, 1, 0], 10) ==
      @[IndentFold(startLine: 10, endLine: 11, depth: 1)]

  test "a run deeper by more than one makes a fold at each depth":
    check foldsFromLevels([0, 2, 2]) ==
      @[
        IndentFold(startLine: 1, endLine: 2, depth: 1),
        IndentFold(startLine: 1, endLine: 2, depth: 2),
      ]

const
  T1 = @["a", "  b", "  c", "d", "  e", "  f", "g"]
  T2 = @["a", "  b", "  c", "  d", "e"]
  T3 = @["a", "  b", "  c", "d", "e", "f", "g"]
  T4 = @["a", "  b", "    c", "    d", "  e", "f"]
  T5 = @["a", "  b", "  c", "  d", "  e", "f"]

suite "Indent folds open or closed across edits, as in Vim":
  # Typed in Vim 9.2 (`vim -u NONE`, sw=2, `:set fdm=indent` on line 1);
  # foldclosed() of every line, 0-based, and 'foldlevel'.
  for (lines, keys, closed, level) in [
    (T1, "", @[-1, 1, 1, -1, 4, 4, -1], 0),
    (T1, "2Gzo", @[-1, -1, -1, -1, 4, 4, -1], 0),
    (T2, "2Gzo3G>j", @[-1, -1, -1, -1, -1], 0),
    (T2, "zR3G>j", @[-1, -1, -1, -1, -1], 1),
    (T3, "5G>j", @[-1, 1, 1, -1, -1, -1, -1], 0),
    (T3, "2Gzo5G>j", @[-1, -1, -1, -1, -1, -1, -1], 0),
    (T3, "Go  x<Esc>o  y<Esc>", @[-1, 1, 1, -1, -1, -1, -1, -1, -1], 0),
    (T3, "2GzoGo  x<Esc>o  y<Esc>", @[-1, -1, -1, -1, -1, -1, -1, -1, -1], 0),
    (T1, "2Gzo4Gdd", @[-1, -1, -1, -1, -1, -1], 0),
    (T1, "5Gzo4Gdd", @[-1, 1, 1, 1, 1, -1], 0),
    (T1, "2Gzo4Gddu", @[-1, -1, -1, -1, -1, -1, -1], 0),
    (T4, "zRzm", @[-1, -1, 2, 2, -1, -1], 1),
    (T4, "zRzmzm", @[-1, 1, 1, 1, 1, -1], 0),
    (T4, "zRzmzr", @[-1, -1, -1, -1, -1, -1], 2),
    (T4, "3GzozRzM", @[-1, 1, 1, 1, 1, -1], 0),
    (T4, "2Gzo", @[-1, -1, 2, 2, -1, -1], 0),
    (T4, "2GzO", @[-1, -1, -1, -1, -1, -1], 0),
    (T4, "3Gzozc", @[-1, 1, 1, 1, 1, -1], 0),
    (T1, "2GzoGyyP>>", @[-1, -1, -1, -1, -1, -1, -1, -1], 0),
    (T1, "2Gzo5G<<", @[-1, -1, -1, -1, -1, -1, -1], 0),
    (T1, "4GJ", @[-1, 1, 1, -1, -1, -1], 0),
    (T1, "2GzoVj<", @[-1, -1, -1, -1, 4, 4, -1], 0),
    (T3, ":5,6s/^/  /<Enter>", @[-1, 1, 1, -1, 4, 4, -1], 0),
    (T3, "2Gzo:5,6s/^/  /<Enter>", @[-1, -1, -1, -1, -1, -1, -1], 0),
    (T5, "2Gzo:3,4s/^/  /<Enter>", @[-1, -1, -1, -1, -1, -1], 0),
    (T5, "zR:3,4s/^/  /<Enter>", @[-1, -1, 2, 2, -1, -1], 1),
    (T5, "zR2Gzc2Gzo:3,4s/^/  /<Enter>", @[-1, -1, -1, -1, -1, -1], 1),
    (T1, ":4d<Enter>", @[-1, 1, 1, 1, 1, -1], 0),
    (T1, "2Gzo:7s/^/  /<Enter>:3s/^/  /<Enter>", @[-1, -1, -1, -1, 4, 4, 4], 0),
    # A fold opened or closed by hand puts the folds in it back on 'foldlevel',
    # as Vim's setManualFoldWin.
    (T4, "zR3Gzczm2Gzo", @[-1, -1, 2, 2, -1, -1], 1),
    (T4, "zR3GzczM2Gzo", @[-1, -1, 2, 2, -1, -1], 0),
    (T4, "zR3Gzczm2Gzo5Go    z<Esc>", @[-1, -1, 2, 2, -1, -1, -1], 1),
    (T4, "zR3GzczM2Gzo5Go    z<Esc>", @[-1, -1, 2, 2, -1, -1, -1], 0),
    (T4, "2Gzo3Gzo3Gzc2Gzc2Gzo", @[-1, -1, 2, 2, -1, -1], 0),
    (
      T4,
      "zM2GzoGo  x<Esc>o    y<Esc>o    w<Esc>",
      @[-1, -1, 2, 2, -1, -1, -1, -1, -1],
      0,
    ),
  ]:
    test lines.join("|") & ": " & keys:
      let e = newVimLikeEditor(lines, 0, 0, shiftWidth = 2)
      e.press(":set fdm=indent<Enter>" & keys)
      check e.foldClosed == closed
      check e.activeBuffer.foldLevel == level

suite "'foldmethod'":
  test "`:set fdm?` shows it and `:set fdm=` takes only its names":
    let e = newVimLikeEditor(T1, 0, 0, shiftWidth = 2)
    e.press(":set fdm?<Enter>")
    check e.state.statusMessage == "  foldmethod=manual"
    e.press(":set fdm=foo<Enter>")
    check "E474: Invalid argument: fdm=foo" in e.state.statusMessage
    check e.activeBuffer.foldMethod == fmManual
    e.press(":set foldmethod=indent<Enter>:set fdm?<Enter>")
    check e.state.statusMessage == "  foldmethod=indent"

  test "going back to manual keeps the folds, open or closed, as manual ones":
    let e = newVimLikeEditor(T4, 0, 0, shiftWidth = 2)
    e.press(":set fdm=indent<Enter>2Gzo:set fdm=manual<Enter>")
    check e.activeBuffer.ranges == @[(1, 4), (2, 3)]
    check e.activeBuffer.foldState.folds.allIt(it.source == fsManual)
    check e.foldClosed == @[-1, -1, 2, 2, -1, -1]
    e.press("ggOx<Esc>")
    check e.activeBuffer.ranges == @[(2, 5), (3, 4)]

  test "going to indent keeps a manual fold's state on the fold it overlaps":
    # Vim: 2,5fold, zo, 3,4fold, then `:set fdm=indent`.
    let e = newVimLikeEditor(T4, 0, 0, shiftWidth = 2)
    check e.activeBuffer.foldState.addFold(1, 4, collapsed = false)
    check e.activeBuffer.foldState.addFold(2, 3, collapsed = true)
    e.press(":set fdm=indent<Enter>")
    check e.foldClosed == @[-1, -1, 2, 2, -1, -1]
    check e.activeBuffer.foldState.folds.allIt(it.source == fsIndent)

  test "'shiftwidth' remakes the folds":
    let e = newVimLikeEditor(T4, 0, 0, shiftWidth = 2)
    e.press(":set fdm=indent<Enter>:set sw=4<Enter>")
    check e.activeBuffer.ranges == @[(2, 3)]
    check e.foldClosed == @[-1, -1, 2, 2, -1, -1]

  test "zf, zd and zD are refused, as Vim's E350, E351 and E352":
    let e = newVimLikeEditor(T1, 0, 0, shiftWidth = 2)
    e.press(":set fdm=indent<Enter>Vjzf")
    check e.state.statusMessage == "E350: Cannot create fold with current 'foldmethod'"
    check e.state.mode == EditorMode.Normal
    e.press("2Gzd")
    check e.state.statusMessage == "E351: Cannot delete fold with current 'foldmethod'"
    e.press("zD")
    check e.state.statusMessage == "E352: Cannot erase folds with current 'foldmethod'"
    check e.activeBuffer.ranges == @[(1, 2), (4, 5)]

  test "Insert opens the fold it types into":
    let e = newVimLikeEditor(T3, 0, 0, shiftWidth = 2)
    e.press(":set fdm=indent<Enter>4Go  x<Enter>  y")
    check e.activeBuffer.ranges == @[(1, 2), (4, 5)]
    check e.foldClosed == @[-1, 1, 1, -1, -1, -1, -1, -1, -1]

  test "a buffer's .editorconfig 'shiftwidth' makes its folds":
    let e = newVimLikeEditor(T4, 0, 0, shiftWidth = 2)
    e.activeBuffer.editorConfig = some(BufferEditorConfig(shiftWidth: some(4)))
    e.press(":set fdm=indent<Enter>")
    check e.activeBuffer.ranges == @[(2, 3)]

suite "[Standard] foldEnable":
  template openWith(enable: bool, name: string): Editor =
    let path = getTempDir() / ("moe_test_fold_enable_" & name & ".txt")
    writeFile(path, T4.join("\n") & "\n")
    defer:
      removeFile(path)
    var config = newEditorConfig()
    config.persist.cursorPosition = false
    config.standard.foldMethod = fmIndent
    config.standard.foldEnable = enable
    let e = newEditor(config)
    e.state.registers = initRegisters()
    check e.editFile(path).isOk
    check e.activeBuffer.ranges == @[(1, 4), (2, 3)]
    e

  test "true opens a file with its indent folds closed, as Vim":
    let e = openWith(true, "on")
    check e.foldClosed == @[-1, 1, 1, 1, 1, -1]

  test "false opens it with every fold drawn open, and zN closes them":
    let e = openWith(false, "off")
    check not e.activeBuffer.foldEnable
    check e.foldClosed == @[-1, -1, -1, -1, -1, -1]
    e.press("zN")
    check e.foldClosed == @[-1, 1, 1, 1, 1, -1]

  test "a command's output takes false too, though not 'foldmethod'":
    var config = newEditorConfig()
    config.standard.foldMethod = fmIndent
    config.standard.foldEnable = false
    let e = newEditor(config)
    let output = newTextBuffer("a\n  b\n  c")
    output.readOnly = true
    e.addBuffer(output)
    check not output.foldEnable
    check output.foldMethod == fmManual

const C1 =
  @["class A:", "  def f(self):", "    return 1", "  def g(self):", "    return 2"]

suite "One-line indent folds, never drawn closed, as Vim's 'foldminlines' 1":
  # Measured in Vim 9.2 (`vim -u NONE`, sw=2, fdm=indent).
  for (keys, closed, level) in [
    ("zR", @[-1, -1, -1, -1, -1], 2),
    ("zR3Gzc", @[-1, -1, -1, -1, -1], 2),
    ("zR3Gzczc", @[-1, 1, 1, 1, 1], 2),
    ("zRzm", @[-1, -1, -1, -1, -1], 1),
    ("zRzmzm", @[-1, 1, 1, 1, 1], 0),
    ("zM", @[-1, 1, 1, 1, 1], 0),
  ]:
    test keys:
      let e = newVimLikeEditor(C1, 0, 0, shiftWidth = 2)
      e.press(":set fdm=indent<Enter>" & keys)
      check e.foldClosed == closed
      check e.activeBuffer.foldLevel == level

  for (keys, closed) in [
    ("2Gyyp", @[-1, 1, 1, -1]),
    ("2Gzoyyp", @[-1, -1, -1, -1]),
    ("2GzOyyp", @[-1, -1, -1, -1]),
  ]:
    test "zo opens one, which then grows open: " & keys:
      let e = newVimLikeEditor(@["def f():", "  x = 1", "y"], 0, 0, shiftWidth = 2)
      e.press(":set fdm=indent<Enter>" & keys)
      check e.foldClosed == closed

  test "j goes onto a closed one-line fold's line":
    let e = newVimLikeEditor(C1, 0, 0, shiftWidth = 2)
    e.press(":set fdm=indent<Enter>2Gzo")
    check e.activeBuffer.foldState.isClosed(1)
    e.press("j")
    check e.state.cursor.line == 2

proc indentRanges(b: TextBuffer): seq[(int, int)] =
  var lines: seq[string]
  for line in b.lines:
    lines.add line
  for f in indentFolds(lines, 2, 8):
    result.add (f.startLine, f.endLine)

suite "Indent folds kept up to date by each change":
  # Each change makes the folds again only around the rows it changed; they
  # must come out as made from the whole text.
  const Pieces = ["", "x", "  x", "    x", "      x", "#c", "  #c", "\tx", "   x"]

  proc randomLines(r: var Rand, n: int): seq[string] =
    for _ in 0 ..< n:
      result.add Pieces[r.rand(Pieces.high)]

  for backend in BufferBackend:
    test $backend:
      var r = initRand(3)
      let b = newTextBuffer(randomLines(r, 30).join("\n"), backend = backend)
      b.foldMethod = fmIndent
      b.syncIndentFolds(2, 8)
      check b.ranges == b.indentRanges
      for step in 0 ..< 400:
        if b.len == 0:
          discard b.insert(0, "x")
        let
          n = b.len
          row = r.rand(n - 1)
        case r.rand(11)
        of 0:
          discard b.replaceLine(row, Pieces[r.rand(Pieces.high)])
        of 1:
          discard b.insert(row, Pieces[r.rand(Pieces.high)])
        of 2:
          if n > 1:
            discard b.deleteLine(row)
        of 3:
          let text = Pieces[r.rand(Pieces.high)] & "\n" & Pieces[r.rand(Pieces.high)]
          discard b.insertText(BufferPosition(line: row, column: 0), text)
        of 4:
          let last = min(n - 1, row + r.rand(4))
          if last > row:
            discard b.deleteRange(
              BufferPosition(line: row, column: 0),
              BufferPosition(line: last, column: 0),
            )
        of 5:
          let
            delete = min(n - row, r.rand(3))
            second = min(n, row + delete + r.rand(3))
            delete2 = min(n - second, r.rand(2))
          discard b.replaceLineSpans(
            [
              LineEdit(start: row, delete: delete, insert: randomLines(r, r.rand(3))),
              LineEdit(
                start: second, delete: delete2, insert: randomLines(r, r.rand(2))
              ),
            ]
          )
        of 6, 7:
          discard b.undo(1 + r.rand(1))
        of 8:
          discard b.redo()
        of 9:
          let folds = b.foldState
          let swap =
            b.replaceLinesNoUndo(row, min(n - row, 2), randomLines(r, r.rand(3)))
          if swap.isSome:
            if r.rand(1) == 0:
              # Taken back, the folds come back as they were before.
              check b.revertNoUndo(swap.get)
              check b.foldState == folds
            else:
              # A change under the preview makes them all again.
              discard b.replaceLine(r.rand(b.len - 1), Pieces[r.rand(Pieces.high)])
        of 10:
          check b.beginTransaction().isOk
          for _ in 0 .. r.rand(3):
            let row = r.rand(b.len - 1)
            if r.rand(1) == 0:
              discard b.replaceLine(row, Pieces[r.rand(Pieces.high)])
            else:
              discard b.insert(row, Pieces[r.rand(Pieces.high)])
          if r.rand(1) == 0:
            check b.commitTransaction().isOk
          else:
            check b.rollbackTransaction().isOk
        else:
          discard b.replaceAllLines(randomLines(r, 1 + r.rand(30)))
        if b.ranges != b.indentRanges:
          checkpoint "step " & $step
          check b.ranges == b.indentRanges
          break

proc gen(state: FoldState, name: static string): int =
  ## A private gen of `state`, which only fieldPairs reaches from here.
  for field, value in state.fieldPairs:
    when field == name:
      result = value

suite "Indent folds left as they were by a change":
  test "an edit not moving or opening a fold keeps the gens":
    let b = newTextBuffer("a\n  b\n  c\nd\n  e", backend = GapBuffer)
    b.foldMethod = fmIndent
    b.syncIndentFolds(2, 8)
    let
      shape = b.foldState.gen("shapeGen")
      flags = b.foldState.gen("flagGen")
    discard b.replaceLine(1, "  bb")
    check b.foldState.gen("shapeGen") == shape
    check b.foldState.gen("flagGen") == flags
    discard b.replaceLine(1, "    bb")
    check b.foldState.gen("shapeGen") != shape
    check b.ranges == b.indentRanges

suite "Indent folds across a transaction rollback":
  test "the folds come back with the indent options they were made with":
    let b = newTextBuffer("a\n  b\n  c\n    d\n    e\nf")
    b.setFoldMethod(fmIndent)
    b.syncIndentFolds(2, 8)
    let before = b.ranges
    check b.beginTransaction().isOk
    discard b.replaceLine(5, "g")
    # The indent options change while it is open.
    b.syncIndentFolds(4, 8)
    check b.ranges != before
    check b.rollbackTransaction().isOk
    check b.ranges == before
    check b.foldState.indentKey.shiftWidth == 2
    # So the next sync makes them for the options now.
    b.syncIndentFolds(4, 8)
    check b.ranges == @[(3, 4)]
