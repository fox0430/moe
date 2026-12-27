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

## Named marks set after a change or an Insert session, across its undo and
## redo: Vim moves them by the rows each command saved, so a mark on a row the
## command kept stays. Folds move by the same rows.

import std/[options, sequtils, strutils, unittest]

import pkg/results

import ../src/moepkg/[buffer, completion, editor, lsp_integration, types]
import ../src/moepkg/handler {.all.}
import ../src/moepkg/lsp/protocol/types as lspTypes
import vim_like_test_helper

const Lines = @["abc", "d", "e", "f", "g", "h"]

# Measured in Vim 9.2 (`vim -u NONE`, `set backspace=2`) on six lines, from
# line `line` counted from zero, `count` lines after `keys`. `undo` has where `u` takes a mark set on each
# line from the first on, one after the other, and `redo` where `<C-r>` takes
# one set on it after the `u`: lines counted from one, 0 when the mark goes.
const VimCases = [
  (line: 1, keys: "2ccX<Escape>", count: 5, undo: @[1, 2, 4, 5], redo: @[1, 2, 0, 3]),
  (line: 1, keys: "3SX<Escape>", count: 4, undo: @[1, 2, 5], redo: @[1, 2, 0]),
  (line: 1, keys: "VjcX<Escape>", count: 5, undo: @[1, 2, 4], redo: @[1, 2, 0]),
  (
    line: 1,
    keys: "A<Enter><Backspace>x<Escape>",
    count: 6,
    undo: @[1, 2, 3],
    redo: @[1, 2, 3],
  ),
  (
    line: 1,
    keys: "A<Enter>y<Enter><Backspace>x<Escape>",
    count: 7,
    undo: @[1, 0, 0, 3],
    redo: @[1, 0, 4, 5],
  ),
  (line: 1, keys: "I<Backspace>x<Escape>", count: 5, undo: @[0, 3, 4], redo: @[0, 0, 2]),
  (
    line: 1,
    keys: "I<Backspace><Enter>x<Escape>",
    count: 6,
    undo: @[1, 2, 3],
    redo: @[1, 2, 3],
  ),
  (line: 1, keys: "o<Backspace>x<Escape>", count: 6, undo: @[1, 0, 3], redo: @[1, 0, 3]),
  (
    line: 1,
    keys: "o<Enter><Backspace>x<Escape>",
    count: 7,
    undo: @[1, 2, 0, 3],
    redo: @[1, 2, 4, 5],
  ),
  (
    line: 1,
    keys: "o<Enter><Backspace><Backspace>x<Escape>",
    count: 6,
    undo: @[1, 0, 3],
    redo: @[1, 0, 3],
  ),
  (
    line: 1,
    keys: "O<Enter><Backspace>x<Escape>",
    count: 7,
    undo: @[1, 0, 2, 3],
    redo: @[1, 3, 4, 5],
  ),
  (
    line: 1,
    keys: "2cc<Enter><Backspace>x<Escape>",
    count: 5,
    undo: @[1, 2, 4],
    redo: @[1, 2, 0],
  ),
  (
    line: 1,
    keys: "2cc<Enter>x<Escape>",
    count: 6,
    undo: @[1, 0, 0, 4],
    redo: @[1, 0, 0, 4],
  ),
  (
    line: 1,
    keys: "R<Enter><Backspace>x<Escape>",
    count: 6,
    undo: @[1, 2, 3],
    redo: @[1, 2, 3],
  ),
  (
    line: 1,
    keys: "A<Enter>y<C-u><C-u>x<Escape>",
    count: 6,
    undo: @[1, 2, 3],
    redo: @[1, 2, 3],
  ),
  (
    line: 1,
    keys: "vjc<Enter>x<Escape>",
    count: 6,
    undo: @[1, 0, 0, 4],
    redo: @[1, 0, 0, 4],
  ),
  (
    line: 1,
    keys: "vjc<Enter><Backspace>x<Escape>",
    count: 5,
    undo: @[1, 0, 4, 5],
    redo: @[1, 0, 0, 3],
  ),
  (line: 1, keys: "2cc<Escape>", count: 5, undo: @[1, 2, 4, 5], redo: @[1, 2, 0, 3]),
  (
    line: 1,
    keys: "A<Enter><Enter><Backspace><Backspace>x<Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 1,
    keys: "A<Enter><Backspace><Enter>x<Escape>",
    count: 7,
    undo: @[1, 0, 0, 3],
    redo: @[1, 0, 4, 5],
  ),
  (
    line: 2,
    keys: "I<Backspace><Backspace><Enter>x<Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 1,
    keys: "A<Enter><Backspace><Delete>x<Escape>",
    count: 5,
    undo: @[1, 0, 4, 5],
    redo: @[1, 0, 0, 3],
  ),
  (line: 1, keys: "ccX<Escape>", count: 6, undo: @[1, 2, 3, 4], redo: @[1, 2, 3, 4]),
  (
    line: 1,
    keys: "2A<Enter><Escape>",
    count: 8,
    undo: @[1, 0, 0, 0],
    redo: @[1, 0, 5, 6],
  ),
  (
    line: 1,
    keys: "A<Enter><Enter>x<Escape>",
    count: 8,
    undo: @[1, 0, 0, 0],
    redo: @[1, 0, 5, 6],
  ),
  (
    line: 1,
    keys: "cjX<Enter><Backspace><Escape>",
    count: 5,
    undo: @[1, 2, 4, 5],
    redo: @[1, 2, 0, 3],
  ),
  (
    line: 1,
    keys: "A<Delete><Enter>x<Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 1,
    keys: "a<Delete><Delete><Enter><Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 1,
    keys: "A<Delete><Backspace><Enter>x<Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 1,
    keys: "A<Enter><Delete>x<Escape>",
    count: 6,
    undo: @[1, 0, 0, 4],
    redo: @[1, 0, 0, 4],
  ),
  (
    line: 1,
    keys: "A<Delete><Enter><Enter>x<Escape>",
    count: 7,
    undo: @[1, 0, 0, 0, 4],
    redo: @[1, 0, 0, 5, 6],
  ),
  (
    line: 1,
    keys: "o<Delete><Enter>x<Escape>",
    count: 7,
    undo: @[1, 2, 0, 3],
    redo: @[1, 2, 4, 5],
  ),
  (
    line: 1,
    keys: "A<Enter><Backspace><Delete><Enter>x<Escape>",
    count: 6,
    undo: @[1, 2, 3, 4],
    redo: @[1, 2, 3, 4],
  ),
  (
    line: 3,
    keys: "s<C-w><Enter><Delete><C-w><Escape>",
    count: 4,
    undo: @[1, 2, 3, 6],
    redo: @[1, 2, 3, 0],
  ),
  (
    line: 1,
    keys: "o<Backspace><Enter><Delete><Backspace><Escape>",
    count: 5,
    undo: @[1, 2, 4, 5],
    redo: @[1, 2, 0, 3],
  ),
  (
    line: 1,
    keys: "A<Enter><Delete><Backspace>x<Escape>",
    count: 5,
    undo: @[1, 0, 4, 5],
    redo: @[1, 0, 0, 3],
  ),
  (
    line: 1,
    keys: "2A<Enter><Delete><Backspace><Enter>y<Escape>",
    count: 7,
    undo: @[1, 0, 0, 3, 4],
    redo: @[1, 0, 4, 5, 6],
  ),
  (
    line: 1,
    keys: "C<Enter><Delete><Backspace><Enter>x<Enter><Escape>",
    count: 7,
    undo: @[1, 0, 0, 3, 4],
    redo: @[1, 0, 4, 5, 6],
  ),
]

# As above, for `:s`, which saves the pieces it breaks off as rows added above
# what is left of the line.
const SubstituteCases = [
  (
    lines: @["abc", "d", "  ee b", "f", "g", "h"],
    count: 7,
    command: "3s/b/\\r/",
    undo: @[1, 2, 0, 3, 4, 5],
    redo: @[1, 2, 4, 5, 6, 7],
  ),
  (
    lines: @["a b", "c d", "e f", "g h", "i", "j"],
    count: 10,
    command: "%s/ /\\r/",
    undo: @[0, 1, 0, 2, 0, 3, 0, 4],
    redo: @[2, 4, 6, 8, 9, 10],
  ),
  (
    lines: @["a b c", "d", "e"],
    count: 5,
    command: "1s/ /\\r/g",
    undo: @[0, 0, 1, 2, 3],
    redo: @[3, 4, 5],
  ),
]

# As above, for a put over every line, which Vim saves apart from the delete:
# only one line over one line keeps its row.
const PutOverAllCases = [
  (lines: @["ab a"], keys: "yyVp", undo: @[1], redo: @[1]),
  (lines: @["ab a"], keys: "ylVp", undo: @[1], redo: @[1]),
  (lines: @["ab a"], keys: "yyVP", undo: @[1], redo: @[1]),
  (lines: @["ab a"], keys: "yyV2p", undo: @[0, 0], redo: @[0]),
  (lines: @["a", "b"], keys: "yyVGp", undo: @[0], redo: @[0]),
  (lines: @["a", "b", "c"], keys: "yGVGp", undo: @[0, 0, 0], redo: @[0, 0, 0]),
]

# Measured in Neovim (`nvim_buf_set_text`) on the lines a to f: as above, for
# an edit from outside the commands, which saves the span it replaces once.
const SpanCases = [
  (
    first: (0, 0),
    last: (3, 0),
    text: "A\nB\nC\n",
    undo: @[1, 2, 3, 4, 5, 6],
    redo: @[1, 2, 3, 4, 5, 6],
  ),
  (first: (0, 0), last: (3, 0), text: "A\n", undo: @[0, 0, 5, 6], redo: @[0, 0, 0, 0]),
  (
    first: (0, 0),
    last: (2, 0),
    text: "A\nB\nC\n",
    undo: @[0, 0, 0, 0, 4, 5, 6],
    redo: @[0, 0, 0, 5, 6, 7],
  ),
  (
    first: (1, 0),
    last: (2, 1),
    text: "X\nY",
    undo: @[1, 2, 3, 4, 5, 6],
    redo: @[1, 2, 3, 4, 5, 6],
  ),
  (
    first: (1, 0),
    last: (1, 0),
    text: "N\n",
    undo: @[1, 0, 0, 3, 4, 5, 6],
    redo: @[1, 0, 4, 5, 6, 7],
  ),
  (first: (1, 0), last: (3, 0), text: "", undo: @[1, 0, 5, 6], redo: @[1, 0, 0, 0]),
  (
    first: (1, 0),
    last: (2, 1),
    text: "X",
    undo: @[1, 0, 4, 5, 6],
    redo: @[1, 0, 0, 3, 4],
  ),
]

proc press(e: Editor, spec: string) =
  for key in keysOf(spec):
    check e.handleKeyCombo(key)

proc editorOn(lines: seq[string], line: int, backend: BufferBackend): Editor =
  result = newVimLikeEditor(lines, line, 0)
  result.activeWindow.setTab(newTextBuffer(lines.join("\n") & "\n", backend = backend))
  result.motionController.bindToWindow(result.activeWindow)
  result.activeWindow.cursor = BufferPosition(line: line)

proc mark(e: Editor, name: char, line: int) =
  e.activeBuffer.namedMarks[name] = some(BufferPosition(line: line - 1))

proc markLine(e: Editor, name: char): int =
  ## Counted from one, 0 when the mark is gone.
  let mark = e.activeBuffer.namedMarks[name]
  if mark.isSome:
    result = mark.get.line + 1

suite "Undo - marks and folds set after typing":
  for backend in BufferBackend:
    test "Vim's table, " & $backend:
      for c in VimCases:
        for i in 0 ..< c.undo.len:
          checkpoint c.keys & " with the mark on line " & $(i + 1)
          let
            e = newVimLikeEditor(Lines, c.line, 0)
            b = newTextBuffer(Lines.join("\n") & "\n", backend = backend)
          e.activeWindow.setTab(b)
          e.motionController.bindToWindow(e.activeWindow)
          e.activeWindow.cursor = BufferPosition(line: c.line)
          template lineOf(name: char): int =
            if b.namedMarks[name].isSome:
              b.namedMarks[name].get.line + 1
            else:
              0

          e.press c.keys
          check b.len == c.count
          b.namedMarks['a'] = some(BufferPosition(line: i))
          e.press "u"
          check e.lines == Lines
          check lineOf('a') == c.undo[i]
          b.namedMarks['b'] = some(BufferPosition(line: i))
          e.press "<C-r>"
          check lineOf('b') == c.redo[i]

    test "Lines broken at two places, " & $backend:
      # Vim, `u` twice, as it starts an undo step at the cursor move: where the
      # mark on each line goes, and the fold on `first` and the line below.
      for (line, keys, undone, first, folded) in [
        (
          4,
          "A<Enter>x<Up><Up><Up><End><Enter>y<Escape>",
          @[1, 2, 0, 0, 4, 0, 0, 6, 7, 8],
          5,
          @[(4, 4)],
        ),
        (
          1,
          "A<Enter>x<Down><Down><Down><End><Enter>y<Escape>",
          @[1, 0, 0, 3, 4, 0, 0, 6, 7, 8],
          4,
          @[(3, 4)],
        ),
      ]:
        checkpoint keys
        let
          before = (1 .. 8).mapIt("L" & $it)
          e = editorOn(before, line, backend)
        e.press keys
        check e.activeBuffer.len == undone.len
        for i in 0 ..< undone.len:
          e.mark(chr(ord('a') + i), i + 1)
        check e.activeBuffer.foldState.addFold(first - 1, first)
        e.press "u"
        check e.lines == before
        for i, at in undone:
          checkpoint "the mark on line " & $(i + 1)
          check e.markLine(chr(ord('a') + i)) == at
        check e.foldRanges.mapIt((it[0] + 1, it[1] + 1)) == folded

    test "A fold made after it, " & $backend:
      # Vim, `set foldminlines=0`: `keys`, a fold on `first` and the line
      # below, `u`, then `<C-r>`; the folds after each, lines from one.
      for (keys, first, undone, redone) in [
        ("2ccX<Escape>", 1, @[(1, 2)], @[(1, 2)]),
        ("2ccX<Escape>", 2, @[(2, 2)], @[(2, 2)]),
        ("2ccX<Escape>", 3, @[(3, 3)], @[]),
        ("A<Enter><Backspace>x<Escape>", 1, @[(1, 2)], @[(1, 2)]),
        ("A<Enter><Backspace>x<Escape>", 2, @[(2, 3)], @[(2, 3)]),
      ]:
        checkpoint keys & " with a fold from line " & $first
        let
          e = newVimLikeEditor(Lines, 1, 0)
          b = newTextBuffer(Lines.join("\n") & "\n", backend = backend)
        e.activeWindow.setTab(b)
        e.motionController.bindToWindow(e.activeWindow)
        e.activeWindow.cursor = BufferPosition(line: 1)
        template folds(): untyped =
          e.foldRanges.mapIt((it[0] + 1, it[1] + 1))

        e.press keys
        check b.foldState.addFold(first - 1, first)
        e.press "u"
        check folds() == undone
        e.press "<C-r>"
        check folds() == redone

    test "A `:s` that breaks lines, " & $backend:
      for c in SubstituteCases:
        for i in 1 .. c.undo.len:
          checkpoint c.command & " with the mark on line " & $i
          let e = editorOn(c.lines, 0, backend)
          e.press ":" & c.command & "<Enter>"
          check e.activeBuffer.len == c.count
          e.mark 'a', i
          e.press "u"
          check e.lines == c.lines
          check e.markLine('a') == c.undo[i - 1]
          if i <= c.redo.len:
            e.mark 'b', i
            e.press "<C-r>"
            check e.markLine('b') == c.redo[i - 1]

    test "A fold made after a `:s` that breaks a line in pieces, " & $backend:
      # Vim, `set foldminlines=0`: a fold on `first` to `last` after the
      # command, `u`, then `<C-r>`; the folds after each, lines from one.
      for (command, first, last, undone, redone) in [
        (r"2s/ /\r\r/", 4, 6, @[(2, 4)], @[(2, 2)]),
        (r"2s/ /\r\r/", 4, 7, @[(2, 5)], @[(2, 5)]),
        (r"2s/ /\r\r\r/", 5, 7, @[(2, 4)], @[(2, 2)]),
        (r"2s/ /\r\r\r/", 5, 8, @[(2, 5)], @[(2, 6)]),
        (r"%s/ /\r\r/", 4, 7, @[(2, 4)], @[(2, 2)]),
      ]:
        checkpoint command & " with a fold on " & $first & "-" & $last
        let e = editorOn(@["abc", "d e", "e", "f", "gh i", "h"], 0, backend)
        template folds(): untyped =
          e.foldRanges.mapIt((it[0] + 1, it[1] + 1))

        e.press ":" & command & "<Enter>"
        check e.activeBuffer.foldState.addFold(first - 1, last - 1)
        e.press "u"
        check folds() == undone
        e.press "<C-r>"
        check folds() == redone

    test "A put over every line, " & $backend:
      for c in PutOverAllCases:
        for i in 1 .. c.undo.len:
          checkpoint c.keys & " with the mark on line " & $i
          let e = editorOn(c.lines, 0, backend)
          e.press c.keys
          check e.activeBuffer.len == c.undo.len
          e.mark 'a', i
          e.press "u"
          check e.lines == c.lines
          check e.markLine('a') == c.undo[i - 1]
          if i <= c.redo.len:
            e.mark 'b', i
            e.press "<C-r>"
            check e.markLine('b') == c.redo[i - 1]

    test "An LSP edit, " & $backend:
      const Text = @["a", "b", "c", "d", "e", "f"]
      for c in SpanCases:
        for i in 1 .. c.undo.len:
          checkpoint $c.first & " to " & $c.last & " with the mark on line " & $i
          let e = editorOn(Text, 0, backend)
          check e.activeBuffer.applyTextEdits(
            @[
              TextEdit(
                range: Range(
                  start: lspTypes.Position(line: c.first[0], character: c.first[1]),
                  `end`: lspTypes.Position(line: c.last[0], character: c.last[1]),
                ),
                newText: c.text,
              )
            ]
          ).isOk
          check e.activeBuffer.len == c.undo.len
          e.mark 'a', i
          e.press "u"
          check e.lines == Text
          check e.markLine('a') == c.undo[i - 1]
          if i <= c.redo.len:
            e.mark 'b', i
            e.press "<C-r>"
            check e.markLine('b') == c.redo[i - 1]

    test "A paste taken back over its line break, " & $backend:
      # Vim, with the text from a register: `A<C-r>q<Backspace>y<Escape>`.
      for i in 1 .. Lines.len:
        let e = editorOn(Lines, 1, backend)
        e.press "A"
        check e.handlePaste("x\n")
        e.press "<Backspace>y<Escape>"
        check e.lines == @["abc", "dxy", "e", "f", "g", "h"]
        e.mark 'a', i
        e.press "u"
        check e.markLine('a') == i
        e.mark 'b', i
        e.press "<C-r>"
        check e.markLine('b') == i

    test "A paste typed again and taken back over its line break, " & $backend:
      for keys in [".", "\".p"]:
        for i in 1 .. Lines.len:
          checkpoint keys & " with the mark on line " & $i
          let e = editorOn(Lines, 1, backend)
          e.press "A"
          check e.handlePaste("x\n")
          e.press "<Backspace>y<Escape>u"
          e.activeWindow.cursor = BufferPosition(line: 1)
          e.press keys
          check e.activeBuffer.len == Lines.len
          e.mark 'a', i
          e.press "u"
          check e.lines == Lines
          check e.markLine('a') == i
          e.mark 'b', i
          e.press "<C-r>"
          check e.markLine('b') == i

    test "`2.` of a paste, " & $backend:
      for i, want in [1, 0, 0, 0, 3, 4, 5, 6]:
        let e = editorOn(Lines, 1, backend)
        e.press "A"
        check e.handlePaste("x\ny")
        e.press "<Escape>u"
        e.activeWindow.cursor = BufferPosition(line: 1)
        e.press "2."
        check e.activeBuffer.len == 8
        e.mark 'a', i + 1
        e.press "u"
        check e.lines == Lines
        check e.markLine('a') == want

    test "A completion taken back over its line break, " & $backend:
      for i in 1 .. Lines.len:
        let e = editorOn(Lines, 1, backend)
        e.press "A"
        let completion = e.handlerManager.insertHandler.completionManager
        completion.menu.entries = @[
          CompletionEntry(
            word: "d",
            matchScore: 100,
            source: csLsp,
            textEdit: some(
              TextEdit(
                range: Range(
                  start: lspTypes.Position(line: 1, character: 0),
                  `end`: lspTypes.Position(line: 1, character: 1),
                ),
                newText: "p\n",
              )
            ),
          )
        ]
        completion.menu.prefix = "d"
        completion.menu.selectedIndex = 0
        completion.menu.hasSelection = true
        completion.state = csActive
        e.press "<Enter>"
        check e.activeBuffer.len == Lines.len + 1
        e.press "<Backspace><Escape>"
        check e.lines == @["abc", "p", "e", "f", "g", "h"]
        e.mark 'a', i
        e.press "u"
        check e.lines == Lines
        check e.markLine('a') == i

    test "`g;` after a redone `2cc` from an empty line, " & $backend:
      let e = editorOn(@["abc", "", "e", "f", "g", "h"], 1, backend)
      e.press "2cc<Escape>u<C-r>ggg;"
      check e.activeWindow.cursor.line == 1

    test "A completion that imports, then Enter, " & $backend:
      let e = editorOn(@["a", "b", "c", "d"], 3, backend)
      check e.activeBuffer.foldState.addFold(1, 2)
      e.press "A"
      let completion = e.handlerManager.insertHandler.completionManager
      completion.menu.entries = @[
        CompletionEntry(
          word: "d",
          matchScore: 100,
          source: csLsp,
          textEdit: some(
            TextEdit(
              range: Range(
                start: lspTypes.Position(line: 3, character: 0),
                `end`: lspTypes.Position(line: 3, character: 1),
              ),
              newText: "dd",
            )
          ),
          additionalTextEdits: some(
            @[
              TextEdit(
                range: Range(
                  start: lspTypes.Position(line: 0, character: 0),
                  `end`: lspTypes.Position(line: 0, character: 0),
                ),
                newText: "import x\n",
              )
            ]
          ),
        )
      ]
      completion.menu.prefix = "d"
      completion.menu.selectedIndex = 0
      completion.menu.hasSelection = true
      completion.state = csActive
      e.press "<Enter><Enter>x<Escape>"
      check e.lines == @["import x", "a", "b", "c", "dd", "x"]
      check e.foldRanges == @[(2, 3)]
      e.mark 'a', 3
      e.mark 'b', 4
      e.press "u"
      check e.lines == @["a", "b", "c", "d"]
      check e.foldRanges == @[(1, 2)]
      check e.markLine('a') == 2
      check e.markLine('b') == 3
      e.press "<C-r>"
      check e.foldRanges == @[(2, 3)]

    test "More joined than the rows saved last hold, " & $backend:
      # Vim's undo fails here (E340).
      let e = editorOn(Lines, 0, backend)
      check e.activeBuffer.foldState.addFold(2, 3)
      e.press "A<Enter><Enter><Delete><Backspace><Backspace><Escape>"
      check e.lines == @["abcd", "e", "f", "g", "h"]
      check e.foldRanges == @[(1, 2)]
      e.mark 'a', 3
      e.press "u"
      check e.lines == Lines
      check e.foldRanges == @[(2, 3)]
      check e.markLine('a') == 4
      e.press "<C-r>"
      check e.foldRanges == @[(1, 2)]
      check e.markLine('a') == 3
