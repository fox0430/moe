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

## `replaceLines` swaps a span of lines for another as a single change, where
## the same edit used to be one insert or delete per line, so the tests here pin
## both the shape of the recorded change and its per-line reference sequence.

import std/[deques, options, random, sequtils, strutils, unittest]

import pkg/results

import ../src/moepkg/buffer
import ../src/moepkg/buffer/fold

proc bufferOf(lines: varargs[string]): TextBuffer =
  newTextBuffer(lines.toSeq.join("\n"))

proc bufferOf(backend: BufferBackend, lines: seq[string]): TextBuffer =
  newTextBuffer(lines.join("\n"), backend = backend)

proc contents(b: TextBuffer): seq[string] =
  for i in 0 ..< b.len:
    result.add b[i]

proc markers(b: TextBuffer): seq[(Option[LineMarkerKind], Option[LineMarkerKind])] =
  for i in 0 ..< b.len:
    result.add (b.getLineMarker(i), b.diagnosticMarker(i))

proc markError(b: TextBuffer, line: int) =
  b.setDiagnostics(
    dsrcSyntaxCheck,
    @[BufferDiagnostic(startLine: line, endLine: line, severity: bdsError)],
  )

proc bookmarkLines(b: TextBuffer): seq[int] =
  for i in 0 ..< b.len:
    if b.hasBookmark(i):
      result.add i

proc state(b: TextBuffer): auto =
  ## Everything a caller can observe of a buffer after an edit.
  (
    contents: b.contents,
    markers: b.markers,
    bookmarks: b.bookmarkLines,
    folds: b.foldState.folds,
    modified: b.modifiedLines,
  )

proc unfolded(state: auto): auto =
  ## All but the folds, which follow the rows both ways rather than come back.
  (
    contents: state.contents,
    markers: state.markers,
    bookmarks: state.bookmarks,
    modified: state.modified,
  )

proc undoable(state: auto): auto =
  ## What undo puts back: all but the diagnostics, which wait for the next
  ## report, and the folds, which only follow the rows.
  (
    contents: state.contents,
    markers: state.markers.mapIt(it[0]),
    bookmarks: state.bookmarks,
    modified: state.modified,
  )

proc decorate(b: TextBuffer, rng: var Rand) =
  var diagnostics: seq[BufferDiagnostic]
  for i in 0 ..< b.len:
    case rng.rand(5)
    of 0:
      b.setLineMarker(i, LineMarkerKind.GitChanged)
    of 1:
      b.toggleBookmark(i)
    of 2:
      if i + 1 < b.len:
        discard b.foldState.addFold(i, i + 1)
    of 3:
      diagnostics.add BufferDiagnostic(startLine: i, endLine: i, severity: bdsError)
    else:
      discard
  b.setDiagnostics(dsrcSyntaxCheck, diagnostics)

template checkFoldsOutside(before, after: seq[Fold], start, old, new: int) =
  ## Across rows `start ..< start + old` turned into `new` rows, the folds wholly
  ## above them stay and the ones starting below the row after them shift; the
  ## others move as Vim's mark_adjust takes them, which the tests on Vim's
  ## results pin (an undo putting rows back takes the row after them too).
  for f in before:
    if f.endLine < start:
      check f in after
    elif f.startLine > start + old:
      var moved = f
      moved.startLine += new - old
      moved.endLine += new - old
      check moved in after
  for i, f in after:
    check f.startLine <= f.endLine
    if i > 0:
      check after[i - 1].startLine <= f.startLine

suite "Buffer - replaceLines":
  test "A span is swapped for a longer one":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(1, 2, ["1", "2", "3"]).isOk
    check buf.contents == @["a", "1", "2", "3", "d"]

  test "A span is swapped for a shorter one":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(1, 3, ["1"]).isOk
    check buf.contents == @["a", "1"]

  test "A pure insertion deletes nothing":
    let buf = bufferOf("a", "b")
    check buf.replaceLines(1, 0, ["x", "y"]).isOk
    check buf.contents == @["a", "x", "y", "b"]

  test "A pure deletion inserts nothing":
    let buf = bufferOf("a", "b", "c")
    check buf.replaceLines(0, 2, []).isOk
    check buf.contents == @["c"]

  test "Replacing nothing with nothing is not an edit":
    let buf = bufferOf("a", "b")
    let seqBefore = buf.changeSeq
    check buf.replaceLines(1, 0, []).isOk
    check buf.changeSeq == seqBefore

  test "The whole span is one undo entry, whatever its length":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(0, 4, ["1", "2", "3", "4", "5"]).isOk
    check buf.undoStack.len == 1
    check buf.undoStack.peekLast.kind == ckReplaceLines
    check buf.undo().isOk
    check buf.contents == @["a", "b", "c", "d"]
    check buf.redo().isOk
    check buf.contents == @["1", "2", "3", "4", "5"]

  test "Every rewritten line is marked modified, not just the first":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(1, 2, ["1", "2"]).isOk
    check buf.modifiedLines[1] == lmkModified
    check buf.modifiedLines[2] == lmkModified
    check buf.modifiedLines[0] == lmkUnmodified
    check buf.modifiedLines[3] == lmkUnmodified

  test "A row given back its own text is not marked modified":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(0, 3, ["1", "b", "3"]).isOk
    check buf.modifiedLines[0] == lmkModified
    check buf.modifiedLines[1] == lmkUnmodified
    check buf.modifiedLines[2] == lmkModified

  test "rrKeep leaves what is attached to the shared rows where it is":
    let buf = bufferOf("a", "b", "c", "d")
    buf.setLineMarker(1, LineMarkerKind.GitChanged)
    buf.markError(1)
    buf.toggleBookmark(1)
    check buf.replaceLines(1, 2, ["B", "C"]).isOk
    check buf.getLineMarker(1) == some(LineMarkerKind.GitChanged)
    check buf.diagnosticMarker(1) == some(LineMarkerKind.SyntaxError)
    check buf.hasBookmark(1)

  test "Giving the rows up takes their attachments with them":
    let buf = bufferOf("a", "b", "c", "d")
    buf.setLineMarker(1, LineMarkerKind.GitChanged)
    buf.markError(1)
    buf.toggleBookmark(1)
    check buf.replaceLines(1, 2, ["B", "C"], rows = rrFilter).isOk
    check buf.contents == @["a", "B", "C", "d"]
    check buf.markers.allIt(it[0].isNone and it[1].isNone)
    check buf.bookmarkLines.len == 0

  test "A marker below the span moves with its line":
    let buf = bufferOf("a", "b", "c")
    buf.setLineMarker(2, LineMarkerKind.GitChanged)
    buf.markError(2)
    check buf.replaceLines(1, 1, ["1", "2"]).isOk
    check buf.getLineMarker(3) == some(LineMarkerKind.GitChanged)
    check buf.diagnosticMarker(3) == some(LineMarkerKind.SyntaxError)
    check buf.undo().isOk
    check buf.getLineMarker(2) == some(LineMarkerKind.GitChanged)
    check buf.diagnosticMarker(2) == some(LineMarkerKind.SyntaxError)

  test "A filter moves a fold as Vim's filter moves it":
    # Vim 9.2: fold 2,4, then `:3,4!printf '1\n2\n3\n'` and u keep it 2,4.
    let buf = bufferOf("a", "b", "c", "d", "e")
    check buf.foldState.addFold(1, 3)
    check buf.replaceLines(2, 2, ["1", "2", "3"], rows = rrFilter).isOk
    check buf.contents == @["a", "b", "1", "2", "3", "e"]
    check buf.foldState.folds[0] ==
      Fold(startLine: 1, endLine: 3, flag: ffClosed, source: fsManual)
    check buf.undo().isOk
    check buf.foldState.folds[0] ==
      Fold(startLine: 1, endLine: 3, flag: ffClosed, source: fsManual)

  test "A fold below the span moves with its lines":
    let buf = bufferOf("a", "b", "c", "d", "e")
    check buf.foldState.addFold(3, 4)
    check buf.replaceLines(0, 1, ["1", "2", "3"]).isOk
    check buf.foldState.folds[0].startLine == 5
    check buf.undo().isOk
    check buf.foldState.folds[0].startLine == 3

  test "A read-only buffer is refused":
    let buf = bufferOf("a", "b")
    buf.readOnly = true
    check buf.replaceLines(0, 1, ["x"]).isErr
    check buf.contents == @["a", "b"]

  test "A range the buffer does not hold is refused":
    let buf = bufferOf("a", "b")
    check buf.replaceLines(-1, 1, ["x"]).isErr
    check buf.replaceLines(3, 0, ["x"]).isErr
    check buf.replaceLines(1, 2, ["x"]).isErr
    check buf.replaceLines(0, -1, ["x"]).isErr
    check buf.contents == @["a", "b"]

  test "Emptying the buffer is refused":
    # A buffer always holds at least one line, so a caller that means to clear
    # one asks for a single empty line.
    let buf = bufferOf("a", "b")
    check buf.replaceLines(0, 2, []).isErr
    check buf.contents == @["a", "b"]
    check buf.replaceLines(0, 2, [""]).isOk
    check buf.contents == @[""]

  test "Undo brings back the bookmarks a rewritten span dropped, not its folds":
    # The rows the span gives up take their bookmarks with them, and the
    # reversed events can only put blank rows back, so undo restores them
    # wholesale. Folds only move, as in Vim 9.2: folds 2,3 and 4,5, then
    # `:1,5!printf '1\n2\n3\n'` leaves 2,3, and u none.
    let buf = bufferOf(GapBuffer, @["a", "b", "c", "d", "e"])
    buf.toggleBookmark(1)
    check buf.foldState.addFold(1, 2)
    check buf.foldState.addFold(3, 4)
    check buf.replaceLines(0, 5, @["1", "2", "3"], rows = rrFilter).isOk
    check buf.bookmarkLines.len == 0
    check buf.foldState.folds.mapIt((it.startLine, it.endLine)) == @[(1, 2)]
    check buf.undo().isOk
    check buf.contents == @["a", "b", "c", "d", "e"]
    check buf.bookmarkLines == @[1]
    check buf.foldState.folds.len == 0

  test "Undo brings back what a shrinking span dropped off its end":
    # Even with the shared rows kept, the surplus at the end of the span leaves
    # and takes its attachments with it.
    let buf = bufferOf(GapBuffer, @["a", "b", "c", "d"])
    buf.toggleBookmark(3)
    check buf.replaceLines(1, 3, @["B"]).isOk
    check buf.bookmarkLines.len == 0
    check buf.undo().isOk
    check buf.bookmarkLines == @[3]

  test "Undo keeps additions made after an in-place edit":
    # With the rows kept and nothing deleted, the reverse events alone restore
    # the pre-edit state, so the wholesale restore -- which would also wipe
    # folds and bookmarks added after the edit -- is skipped.
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(1, 2, ["B", "C"]).isOk
    buf.toggleBookmark(0)
    check buf.foldState.addFold(0, 1)
    check buf.undo().isOk
    check buf.contents == @["a", "b", "c", "d"]
    check buf.bookmarkLines == @[0]
    check buf.foldState.folds.len == 1

  test "Undo keeps additions made after a growing edit":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLines(1, 2, ["1", "2", "3"]).isOk
    buf.toggleBookmark(0)
    check buf.undo().isOk
    check buf.contents == @["a", "b", "c", "d"]
    check buf.bookmarkLines == @[0]

  test "A line separator in the replacement is refused":
    let buf = bufferOf("a", "b")
    check buf.replaceLines(0, 1, ["x\ny"]).isErr
    check buf.contents == @["a", "b"]

  test "CR is stripped on the way in":
    let buf = bufferOf("a", "b")
    check buf.replaceLines(0, 1, ["x\r"]).isOk
    check buf[0] == "x"

suite "Buffer - marks across a filter, as Vim's":
  # Vim 9.2: '< on line 3, '> on 6, 'a on 4, 'b on 6 column 3 and 'c on 8,
  # then `:'<,'>!{command}`. The rows the output takes keep their marks; the
  # rest of the old rows lose theirs, and send '< and '> to the first row.
  proc pos(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  proc marked(backend: BufferBackend): TextBuffer =
    result =
      bufferOf(backend, @["l1", "l2", "b", "b", "a", "cccc", "l7", "l8", "l9", "l10"])
    result.lastVisual = some(VisualArea(start: pos(2, 0), cursor: pos(5, 0)))
    result.namedMarks['a'] = some(pos(3, 0))
    result.namedMarks['b'] = some(pos(5, 2))
    result.namedMarks['c'] = some(pos(7, 0))

  proc marks(
      b: TextBuffer
  ): (int, int, Option[BufferPosition], Option[BufferPosition], Option[BufferPosition]) =
    (
      b.lastVisual.get.start.line,
      b.lastVisual.get.cursor.line,
      b.namedMarks['a'],
      b.namedMarks['b'],
      b.namedMarks['c'],
    )

  let
    unset = none(BufferPosition)
    before = (2, 5, some(pos(3, 0)), some(pos(5, 2)), some(pos(7, 0)))
    filters = [
      ("sort", @["a", "b", "b", "cccc"], before),
      (
        "sed p",
        @["b", "b", "b", "b", "a", "a", "cccc", "cccc"],
        (2, 5, some(pos(3, 0)), some(pos(5, 2)), some(pos(11, 0))),
      ),
      ("sort -u", @["a", "b", "cccc"], (2, 2, some(pos(3, 0)), unset, some(pos(6, 0)))),
      ("tail -1", @["cccc"], (2, 2, unset, unset, some(pos(4, 0)))),
      ("true", newSeq[string](), (2, 2, unset, unset, some(pos(3, 0)))),
    ]

  for backend in BufferBackend:
    for (command, output, after) in filters:
      test command & " (" & $backend & ")":
        let b = marked(backend)
        check b.replaceLines(2, 4, output, rows = rrFilter).isOk
        check b.marks == after
        check b.undo().isOk
        check b.marks == before
        check b.redo().isOk
        check b.marks == after

suite "Buffer - marks set after a filter, across its undo and redo":
  # Vim 9.2: `:3,6!sort`, then `4mark b` and `u` drops 'b; then `4mark c` and
  # `<C-r>` drops 'c. Undo and redo move marks as u_undoredo, not as the filter.
  test "Undo and redo drop the marks on the rows they put back":
    for backend in BufferBackend:
      let b = bufferOf(backend, @["l1", "l2", "d", "c", "b", "a", "l7", "l8"])
      check b.replaceLines(2, 4, ["a", "b", "c", "d"], rows = rrFilter).isOk
      b.namedMarks['b'] = some(BufferPosition(line: 3))
      check b.undo().isOk
      check b.namedMarks['b'].isNone
      b.namedMarks['c'] = some(BufferPosition(line: 3))
      check b.redo().isOk
      check b.namedMarks['c'].isNone

suite "Buffer - marks set after an edit, across its undo and redo":
  test "They move with their row, and go when it does":
    # As Vim: `append(1, ["1", "2"])`, `1mark a`, `4mark b`, `3mark c`, then
    # `u` drops 'c and `<C-r>` takes 'b back down.
    for backend in BufferBackend:
      let b = bufferOf(backend, @["a", "b"])
      check b.replaceLines(1, 0, ["1", "2"]).isOk
      b.namedMarks['a'] = some(BufferPosition(line: 0))
      b.namedMarks['b'] = some(BufferPosition(line: 3))
      b.namedMarks['c'] = some(BufferPosition(line: 2))
      check b.undo().isOk
      check b.namedMarks['a'] == some(BufferPosition(line: 0))
      check b.namedMarks['b'] == some(BufferPosition(line: 1))
      check b.namedMarks['c'].isNone
      check b.redo().isOk
      check b.namedMarks['b'] == some(BufferPosition(line: 3))

  test "Edits within a line move no mark, nor do their undo and redo":
    # Vim: `ma` `dw` `u` and `$ma` `0` `dw` `u` leave 'a where it was.
    for backend in BufferBackend:
      for column in [0, 10]:
        let
          b = bufferOf(backend, @["hello world"])
          mark = some(BufferPosition(line: 0, column: column))
        b.namedMarks['a'] = mark
        check b.deleteRange(BufferPosition(), BufferPosition(column: 5)).isOk
        check b[0] == "world"
        check b.namedMarks['a'] == mark
        check b.undo().isOk
        check b.namedMarks['a'] == mark
        check b.redo().isOk
        check b.namedMarks['a'] == mark

  test "Undo and redo swap the marks for those set on the other side":
    # Vim: `1G4lma` `0x` `3G0ma` `u` `<C-r>`, and `4Gma` `1Gdd` `2G0ma` `u`
    # `<C-r>`, each then with `ma` between the `u` and the `<C-r>`.
    for backend in BufferBackend:
      for inTransaction in [false, true]:
        for wholeLine in [false, true]:
          let
            b = bufferOf(backend, @["hello world", "two", "three", "four", "five"])
            before =
              if wholeLine:
                some(BufferPosition(line: 3))
              else:
                some(BufferPosition(column: 4))
            after = some(BufferPosition(line: 1))
            later = some(BufferPosition(line: 2))
          b.namedMarks['a'] = before
          if inTransaction:
            check b.beginTransaction("edit").isOk
          if wholeLine:
            check b.deleteLine(0).isOk
          else:
            check b.deleteChar(BufferPosition()).isOk
          if inTransaction:
            check b.commitTransaction().isOk
          b.namedMarks['a'] = after
          check b.undo().isOk
          check b.namedMarks['a'] == before
          check b.redo().isOk
          check b.namedMarks['a'] == after
          check b.undo().isOk
          b.namedMarks['a'] = later
          check b.redo().isOk
          check b.namedMarks['a'] == after
          check b.undo().isOk
          check b.namedMarks['a'] == later

  test "Joined entries put back the marks set before the first":
    for backend in BufferBackend:
      let b = bufferOf(backend, @["one", "two", "three", "four"])
      b.namedMarks['a'] = some(BufferPosition(line: 3))
      let point = b.undoJoinPoint
      check b.deleteLine(0).isOk
      b.namedMarks['a'] = some(BufferPosition(line: 0))
      check b.deleteChar(BufferPosition()).isOk
      b.joinUndoSince(point)
      b.namedMarks['a'] = some(BufferPosition(line: 1))
      check b.undo().isOk
      check b.len == 4
      check b.namedMarks['a'] == some(BufferPosition(line: 3))
      check b.redo().isOk
      check b.namedMarks['a'] == some(BufferPosition(line: 1))

  test "A mark on a line broken in two stays, and goes when set after":
    # Vim: `0ma` `5li<CR>` `u` keeps 'a; with `ma` after the break, `u` drops it.
    for backend in BufferBackend:
      for inTransaction in [false, true]:
        let b = bufferOf(backend, @["hello world", "z"])
        b.namedMarks['a'] = some(BufferPosition())
        if inTransaction:
          check b.beginTransaction("insert").isOk
        check b.insertText(BufferPosition(column: 5), "\n").isOk
        check b.insertText(BufferPosition(line: 1), "foo").isOk
        if inTransaction:
          check b.commitTransaction().isOk
        b.namedMarks['b'] = some(BufferPosition())
        b.namedMarks['c'] = some(BufferPosition(line: 1, column: 8))
        b.namedMarks['d'] = some(BufferPosition(line: 2))
        check b.undo(2).isOk
        check b[0] == "hello world"
        check b.namedMarks['a'] == some(BufferPosition())
        check b.namedMarks['b'].isNone
        check b.namedMarks['c'].isNone
        check b.namedMarks['d'] == some(BufferPosition(line: 1))
        check b.redo(2).isOk
        check b.namedMarks['a'] == some(BufferPosition())
        check b.namedMarks['d'] == some(BufferPosition(line: 2))

  test "Rows saved at once keep the marks their edits left in place":
    for backend in BufferBackend:
      let b = bufferOf(backend, @["a", "b", "c", "d"])
      b.namedMarks['a'] = some(BufferPosition(line: 0))
      b.namedMarks['b'] = some(BufferPosition(line: 1))
      b.namedMarks['d'] = some(BufferPosition(line: 3))
      let before = b.namedMarks
      check b.beginTransaction("rows").isOk
      b.savingRows(RowSpan(start: 0, before: 3, after: 2)):
        check b.deleteLine(1).isOk
      check b.commitTransaction().isOk
      let after = b.namedMarks
      check after['a'] == before['a']
      check after['b'].isNone
      check after['d'] == some(BufferPosition(line: 2))
      check b.undo().isOk
      check b.namedMarks == before
      check b.redo().isOk
      check b.namedMarks == after

  test "A rolled back transaction puts the marks back":
    for backend in BufferBackend:
      let b = bufferOf(backend, @["a", "b", "c", "d"])
      for line, name in ['a', 'b', 'c', 'd']:
        b.namedMarks[name] = some(BufferPosition(line: line))
      let before = b.namedMarks
      check b.beginTransaction("rows").isOk
      b.savingRows(RowSpan(start: 0, before: 3, after: 2)):
        check b.deleteLine(1).isOk
      check b.rollbackTransaction().isOk
      check b.namedMarks == before

suite "Buffer - marks across a coarse rewrite":
  # Unrelated text in place of the old rows: the named marks on them go, the
  # Visual area keeps the rows both sides have, as Vim's commands move it.
  proc pos(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  test "The marks on the rows go, '< and '> stay on the rows kept":
    let b = bufferOf(@["l1", "l2", "a", "b", "c", "d", "l7", "l8"])
    b.lastVisual = some(VisualArea(start: pos(2, 0), cursor: pos(5, 1)))
    b.namedMarks['a'] = some(pos(2, 0))
    b.namedMarks['b'] = some(pos(3, 1))
    b.namedMarks['c'] = some(pos(6, 0))
    check b.replaceLines(2, 4, ["x", "y"], rows = rrRewrite).isOk
    check b.lastVisual.get.start.line == 2
    check b.lastVisual.get.cursor.line == 4
    check b.namedMarks['a'].isNone
    check b.namedMarks['b'].isNone
    check b.namedMarks['c'] == some(pos(4, 0))
    check b.undo().isOk
    check b.namedMarks['a'] == some(pos(2, 0))
    check b.namedMarks['b'] == some(pos(3, 1))
    check b.namedMarks['c'] == some(pos(6, 0))

  test "replaceAllLines rewrites a coarse hunk, not as a filter":
    let b = bufferOf(@["a", "b", "c"])
    check b.replaceAllLines(["x", "y"]).get.coarse
    check b.undoStack.peekLast.transactionChanges[0].replaceLinesRows == rrRewrite

suite "Buffer - a filter that answers with nothing":
  test "The changelist points at line 0":
    # Vim 9.2: `:%!true` on three lines, then `g;` goes to line 1.
    let b = bufferOf(@["a", "b", "c"])
    check b.deleteAllLines().isOk
    check b.contents == @[""]
    check b.changeList == @[BufferPosition(line: 0, column: 0)]

  test "Undo and redo put line 0 on the changelist":
    # Vim 9.2: `:%!true` on three lines, then `u` and `<C-r>`: line 1 both
    # times, where its saved rows start.
    for backend in BufferBackend:
      let b = bufferOf(backend, @["a", "b", "c"])
      check b.deleteAllLines().isOk
      check b.undo().isOk
      check b.changeList[^1] == BufferPosition(line: 0, column: 0)
      check b.redo().isOk
      check b.changeList[^1] == BufferPosition(line: 0, column: 0)

  test "Undo of deleted lines puts their first on the changelist":
    # Vim 9.2: `:2,4d` on five lines, then `u`: line 2.
    let b = bufferOf(@["a", "b", "c", "d", "e"])
    check b.deleteLines(1, 3).isOk
    check b.undo().isOk
    check b.changeList[^1] == BufferPosition(line: 1, column: 0)

  test "Undo puts the cursor on line 0 when a command deleted every line":
    # Vim 9.2: `:%d` on three lines, then `u` puts the cursor on line 1.
    let b = bufferOf(@["a", "b", "c"])
    let txr = withTransaction(b, "delete lines"):
      check b.deleteLines(0, 2).isOk
    check txr.isOk
    check b.undo().get == BufferPosition(line: 0, column: 0)

suite "Buffer - replaceLines against the per-line sequence":
  ## The bulk change has to land exactly where the insert/delete/replace loop it
  ## replaced did, or a marker, fold or bookmark quietly moves a line.
  proc applyPerLine(
      b: TextBuffer, start, delete: int, lines: seq[string], rows: ReplacedRows
  ) =
    if rows != rrKeep:
      # The old rows leave, then the replacement arrives in their place.
      for _ in 0 ..< delete:
        check b.deleteLine(start).isOk
      for j in 0 ..< lines.len:
        check b.insert(start + j, lines[j]).isOk
    else:
      let overlap = min(delete, lines.len)
      for j in 0 ..< overlap:
        check b.replaceLine(start + j, lines[j]).isOk
      for j in overlap ..< lines.len:
        check b.insert(start + j, lines[j]).isOk
      for _ in overlap ..< delete:
        check b.deleteLine(start + overlap).isOk

  test "The two agree on content and on every attachment":
    var rng = initRand(20260914)
    for iteration in 0 ..< 3000:
      let backend = [GapBuffer, SqrtDecomp, Rope, PieceTable][iteration mod 4]
      let
        oldLen = 1 + rng.rand(7)
        start = rng.rand(oldLen)
        delete = rng.rand(oldLen - start)
        rows = ReplacedRows(rng.rand(2))
      var lines: seq[string]
      for i in 0 ..< oldLen:
        lines.add "line " & $i
      var replacement: seq[string]
      for _ in 0 ..< rng.rand(4):
        replacement.add "new " & $rng.rand(100)
      # A buffer always holds at least one line; neither path may empty it.
      if delete == oldLen and replacement.len == 0:
        continue
      # A call that changes nothing records nothing, so there is no undo step
      # to compare.
      if delete == 0 and replacement.len == 0:
        continue
      # Giving the old rows up empties the buffer in the per-line reference
      # when the span is the whole buffer, which no edit API allows.
      if rows != rrKeep and delete == oldLen:
        continue

      let
        bulk = bufferOf(backend, lines)
        perLine = bufferOf(backend, lines)
      var decorateRng = initRand(iteration)
      var perLineRng = initRand(iteration)
      bulk.decorate(decorateRng)
      perLine.decorate(perLineRng)
      let before = bulk.state

      # Folds move as Vim moves them for the one change, which the per-line
      # sequence does not answer to, so they are checked around the span.
      check bulk.replaceLines(start, delete, replacement, rows = rows).isOk
      perLine.applyPerLine(start, delete, replacement, rows)
      check bulk.state.unfolded == perLine.state.unfolded
      checkFoldsOutside(
        before.folds, bulk.foldState.folds, start, delete, replacement.len
      )
      let afterEdit = bulk.state

      # The whole span comes back as one undo step where the per-line sequence
      # needs one per line, so `undo` is called until each buffer is back.
      check bulk.undo().isOk
      while perLine.undoStack.len > 0:
        check perLine.undo().isOk
      # Undo answers to the buffer as it stood, not to the per-line sequence:
      # a row that left the span took its bookmarks with it, and the per-line
      # deletes cannot bring those back.
      check bulk.state.undoable == before.undoable
      check (bulk.contents, bulk.markers, bulk.modifiedLines) ==
        (perLine.contents, perLine.markers, perLine.modifiedLines)
      checkFoldsOutside(
        afterEdit.folds, bulk.foldState.folds, start, replacement.len, delete
      )
      let undone = bulk.foldState.folds

      check bulk.redo().isOk
      while perLine.redoStack.len > 0:
        check perLine.redo().isOk
      # The per-line reference never got its bookmarks back, so redo is
      # measured against the edit's own result.
      check bulk.state.unfolded == afterEdit.unfolded
      check (bulk.contents, bulk.markers, bulk.modifiedLines) ==
        (perLine.contents, perLine.markers, perLine.modifiedLines)
      checkFoldsOutside(undone, bulk.foldState.folds, start, delete, replacement.len)

suite "Buffer - replaceAllLines records one change for all its hunks":
  ## The guard against the quadratic rewrite: the hunks used to cost one
  ## recorded change (and one side-array shift) each, and now cost one in all.
  test "A coarse whole-file rewrite is a single change":
    var lines = newSeq[string](2000)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    let buf = newTextBuffer(lines.join("\n"))
    var replacement = newSeq[string](lines.len)
    for i in 0 ..< lines.len:
      replacement[i] = (if i mod 2 == 0: lines[i] else: "other " & $i)
    let diff = buf.replaceAllLines(replacement, "filter")
    check diff.isOk
    check not diff.get.exact
    let entry = buf.undoStack.peekLast
    check entry.kind == ckTransaction
    check entry.transactionChanges.len == 1
    check entry.transactionChanges[0].kind == ckReplaceLines
    check entry.transactionChanges[0].replaceLinesHunks.len == diff.get.hunks.len

  test "Undo after a whole-file filter brings the bookmarks back, not the folds":
    # What `:%!filter` does: a rewrite far enough from the buffer to be coarse,
    # so every row is given up, then `u`.
    var lines = newSeq[string](200)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    let buf = newTextBuffer(lines.join("\n"))
    buf.toggleBookmark(10)
    check buf.foldState.addFold(20, 25)
    buf.setLineMarker(30, LineMarkerKind.GitChanged)
    buf.markError(30)

    var replacement = newSeq[string](lines.len)
    for i in 0 ..< lines.len:
      replacement[i] = "other " & $i
    let diff = buf.replaceAllLines(replacement, "filter")
    check diff.isOk
    check diff.get.coarse

    check buf.undo().isOk
    check buf.contents == lines
    check buf.bookmarkLines == @[10]
    # Vim 9.2: fold 21,26, then `:%!sed s/l/o/` keeps it and u deletes it.
    check buf.foldState.folds.len == 0
    check buf.getLineMarker(30) == some(LineMarkerKind.GitChanged)
    check buf.diagnosticMarker(30).isNone

  test "An exact script is one change holding every hunk":
    let buf = bufferOf("a", "b", "c", "d", "e")
    let diff = buf.replaceAllLines(["a", "B", "c", "D", "e"])
    check diff.get.exact
    let entry = buf.undoStack.peekLast
    check entry.transactionChanges.len == 1
    check entry.transactionChanges[0].replaceLinesHunks.len == diff.get.hunks.len

suite "Buffer - replaceLineSpans":
  proc span(start, delete: int, insert: varargs[string]): LineEdit =
    LineEdit(start: start, delete: delete, insert: insert.toSeq)

  test "Each span is swapped, indexed by the text before the change":
    let buf = bufferOf("a", "b", "c", "d", "e")
    check buf.replaceLineSpans([span(0, 1, "1", "2"), span(2, 2, "3"), span(5, 0, "4")]).isOk
    check buf.contents == @["1", "2", "b", "3", "e", "4"]

  test "All the spans are one undo entry":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLineSpans([span(0, 1, "x", "y"), span(2, 1, "z", "w")]).isOk
    check buf.undoStack.len == 1
    check buf.undo().isOk
    check buf.contents == @["a", "b", "c", "d"]
    check buf.redo().isOk
    check buf.contents == @["x", "y", "b", "z", "w", "d"]

  test "Spans out of order or overlapping are refused":
    let buf = bufferOf("a", "b", "c", "d")
    check buf.replaceLineSpans([span(2, 1, "x"), span(0, 1, "y")]).isErr
    check buf.replaceLineSpans([span(0, 2, "x"), span(1, 1, "y")]).isErr
    check buf.contents == @["a", "b", "c", "d"]
    check buf.undoStack.len == 0

  test "A line separator in any span is refused before anything is written":
    let buf = bufferOf("a", "b", "c")
    check buf.replaceLineSpans([span(0, 1, "x"), span(2, 1, "y\nz")]).isErr
    check buf.contents == @["a", "b", "c"]

  test "Spans swapped at once agree with one replaceLines each":
    var rng = initRand(20261110)
    for iteration in 0 ..< 2000:
      let backend = [GapBuffer, SqrtDecomp, Rope, PieceTable][iteration mod 4]
      let
        oldLen = 1 + rng.rand(12)
        rows = (if rng.rand(3) > 0: rrKeep
        else: ReplacedRows(1 + rng.rand(1)))
      var lines: seq[string]
      for i in 0 ..< oldLen:
        lines.add "line " & $i
      var
        spans: seq[LineEdit]
        at = 0
        newLen = oldLen
        emptiedOnTheWay = false
      while at <= oldLen and rng.rand(3) > 0:
        let start = at + rng.rand(min(2, oldLen - at))
        let delete = rng.rand(min(3, oldLen - start))
        var insert: seq[string]
        for _ in 0 ..< rng.rand(3):
          insert.add "new " & $rng.rand(100)
        spans.add LineEdit(start: start, delete: delete, insert: insert)
        newLen += insert.len - delete
        if newLen == 0:
          emptiedOnTheWay = true
        at = start + delete
        if delete == 0:
          # Two insertions at one row would read the same either way round.
          inc at
      var changes = 0
      for s in spans:
        if s.delete > 0 or s.insert.len > 0:
          inc changes
      # Neither path may empty the buffer, the reference not even on the way,
      # and nothing to change records nothing to compare.
      if changes == 0 or emptiedOnTheWay:
        continue
      # Giving the old rows up empties the buffer in the reference when a span
      # takes all of it.
      if rows != rrKeep and spans.anyIt(it.delete == oldLen):
        continue

      let
        bulk = bufferOf(backend, lines)
        each = bufferOf(backend, lines)
      var
        bulkRng = initRand(iteration)
        eachRng = initRand(iteration)
      bulk.decorate(bulkRng)
      each.decorate(eachRng)
      let before = bulk.state

      check bulk.replaceLineSpans(spans, rows).isOk
      var offset = 0
      for s in spans:
        check each.replaceLines(s.start + offset, s.delete, s.insert, rows).isOk
        offset += s.insert.len - s.delete
      check bulk.state == each.state
      check bulk.undoStack.len == 1
      let afterEdit = bulk.state

      check bulk.undo().isOk
      while each.undoStack.len > 0:
        check each.undo().isOk
      check bulk.state.undoable == before.undoable
      check each.state.undoable == before.undoable
      check bulk.foldState.folds == each.foldState.folds

      check bulk.redo().isOk
      while each.redoStack.len > 0:
        check each.redo().isOk
      check bulk.state.unfolded == afterEdit.unfolded
      check each.state.unfolded == afterEdit.unfolded
      check bulk.foldState.folds == each.foldState.folds

  proc markerArray(b: TextBuffer): seq[Option[LineMarkerKind]] =
    for i in 0 ..< b.lineMarkers.len:
      result.add b.lineMarkers[i]

  test "Following a change back takes all its spans back at once":
    # Undo restores the side arrays wholesale, but a caller moving them back
    # across a change itself must land where taking its spans back one by one
    # does.
    var rng = initRand(7)
    for iteration in 0 ..< 500:
      var lines: seq[string]
      for i in 0 ..< 16:
        lines.add "line " & $i
      var
        spans: seq[LineEdit]
        at = 0
      while at < 16 and rng.rand(3) > 0:
        let start = at + rng.rand(min(2, 16 - at))
        let delete = rng.rand(min(3, 16 - start))
        var insert: seq[string]
        for _ in 0 ..< rng.rand(3):
          insert.add "new " & $rng.rand(100)
        spans.add LineEdit(start: start, delete: delete, insert: insert)
        at = start + max(delete, 1)
      let
        bulk = bufferOf(GapBuffer, lines)
        each = bufferOf(GapBuffer, lines)
      for i in 0 ..< 16:
        if rng.rand(1) == 0:
          bulk.setLineMarker(i, LineMarkerKind.GitChanged)
          each.setLineMarker(i, LineMarkerKind.GitChanged)
      if bulk.replaceLineSpans(spans).isErr or bulk.undoStack.len == 0:
        continue
      var offset = 0
      for s in spans:
        check each.replaceLines(s.start + offset, s.delete, s.insert).isOk
        offset += s.insert.len - s.delete
      check bulk.markerArray == each.markerArray

      bulk.followChange(bulk.undoStack.peekLast, {efLineArrays}, undone = true)
      for i in countdown(each.undoStack.len - 1, 0):
        each.followChange(each.undoStack[i], {efLineArrays}, undone = true)
      check bulk.markerArray == each.markerArray
      check bulk.modifiedLines == each.modifiedLines
