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

## What undo and redo of an entry do, read from the entry alone: the text put
## back by `textOnly`, the rows they move and note, the fields kept when an
## entry is remade.

import std/[unittest, deques, options, sets, strutils]

import pkg/results

import ../src/moepkg/buffer
import ../src/moepkg/buffer/[span_edit, cow_seq, seq_delta, fold]
import ../src/moepkg/buffer/undo {.all.}
import undo_history_fuzz

const
  Backends = [GapBuffer, SqrtDecomp, Rope, PieceTable]
  Seeds = 150
  Steps = 40

proc textOnlyCopy(b: TextBuffer): TextBuffer =
  ## A buffer holding `b`'s text and one of each thing that follows edits,
  ## with no history.
  # The backends drop one trailing newline.
  result =
    newTextBuffer(b.lines.join("\n") & "\n", backend = b.backendKind, detached = true)
  let last = result.len - 1
  result.bookmarks = @[last]
  result.namedMarks['a'] = some(BufferPosition(line: last))
  result.lastVisual = some(VisualArea(cursor: BufferPosition(line: last)))
  discard result.foldState.addFold(0, last)
  result.setDiagnostics(
    dsrcLsp, @[BufferDiagnostic(startLine: last, endLine: last, severity: bdsError)]
  )

proc movesOf(spans: seq[RowSpan], undone: bool): seq[string] =
  if undone:
    for i in countdown(spans.high, 0):
      let r = spans[i]
      result.add $restoreMove(RowSpan(start: r.start, before: r.after, after: r.before))
  else:
    for r in spans:
      result.add $restoreMove(r)

suite "Buffer - undo entries replayed":
  for backend in Backends:
    test $backend & ": textOnly undo and redo give the text real ones do":
      for seed in 0 ..< Seeds:
        let b = randomHistory(backend, seed, Steps)
        let
          r = b.textOnlyCopy
          modified = r.modifiedLines
          markers = r.lineMarkers
          bookmarks = r.bookmarks
          marks = r.namedMarks
          visual = r.lastVisual
          folds = r.foldState
          diagnostics = r.diagnostics
        while b.undoStack.len > 0:
          require r.undoChange(b.undoStack.peekLast, textOnly = true).isOk
          require b.undo().isOk
          check r.lines == b.lines
        while b.redoStack.len > 0:
          require r.redoChange(b.redoStack.peekLast, textOnly = true).isOk
          require b.redo().isOk
          check r.lines == b.lines
        # Nothing but the text.
        check r.modifiedLines == modified
        check r.lineMarkers.sharesStorage(markers)
        check r.bookmarks == bookmarks
        check r.namedMarks == marks
        check r.lastVisual == visual
        check r.foldState == folds
        check r.diagnostics == diagnostics
        check r.changeList.len == 0

  for backend in Backends:
    test $backend & ": savedRowSpans are the rows undo and redo move":
      for seed in 0 ..< Seeds:
        let b = randomHistory(backend, seed, Steps)
        var moves: seq[string]
        proc onMove(_: TextBuffer, move: RowMove) {.closure, raises: [].} =
          moves.add $move

        proc onSave(_: TextBuffer): BufferRowsRestore {.closure, raises: [].} =
          nil

        b.setRowsMovedHook(onMove, onSave)
        while b.undoStack.len > 0:
          let spans = b.undoStack.peekLast.savedRowSpans
          moves.setLen(0)
          require b.undo().isOk
          check moves == spans.movesOf(undone = true)
        while b.redoStack.len > 0:
          let spans = b.redoStack.peekLast.savedRowSpans
          moves.setLen(0)
          require b.redo().isOk
          check moves == spans.movesOf(undone = false)

  test "a transaction that saved its rows moves them once":
    let b = newTextBuffer("a\nb\nc\nd", backend = GapBuffer)
    check b.deleteLines(1, 2).isOk
    check b.undoStack.peekLast.savedRowSpans == @[RowSpan(start: 1, before: 2)]
    check b.undoStack.peekLast.notedRows == @[1]

suite "Buffer - entry fields kept":
  test "copyCommonFields copies every field all kinds have":
    # A field every kind has must be copied; add it to copyCommonFields.
    var common: HashSet[string]
    for name, _ in BufferChange(kind: ckInsertLine).fieldPairs:
      common.incl name
    var snapshot: HashSet[string]
    for name, _ in BufferChange(kind: ckSnapshot).fieldPairs:
      snapshot.incl name
    check common * snapshot ==
      toHashSet [
        "savedModifiedLines", "savedLineMarkers", "startSeq", "endSeq", "id",
        "textIdBefore", "textIdAfter", "marksAcross", "isReload", "reloadChangeList",
        "reloadChargeLines", "reloadChargeBytes", "visualAcross", "time", "kind",
      ]

    let reload = new ReloadChangeList
    reload.adds = 3
    let visual = new VisualArea
    visual.start = BufferPosition(line: 2)
    let src = BufferChange(
      kind: ckInsertLine,
      startSeq: 4,
      endSeq: 5,
      id: 6,
      textIdBefore: 9,
      textIdAfter: 10,
      marksAcross: @[(name: 'a', pos: BufferPosition(line: 1))],
      isReload: true,
      reloadChangeList: reload,
      reloadChargeLines: 7,
      reloadChargeBytes: 8,
      visualAcross: visual,
      time: 9,
      savedModifiedLines: @[lmkModified],
    )
    var dst = BufferChange(kind: ckSnapshot)
    dst.copyCommonFields(src)
    check dst.startSeq == 4
    check dst.endSeq == 5
    check dst.id == 6
    check dst.textIdBefore == 9
    check dst.textIdAfter == 10
    check dst.marksAcross.len == 1
    check dst.isReload
    check dst.reloadChangeList == reload
    check dst.reloadChargeLines == 7
    check dst.reloadChargeBytes == 8
    check dst.visualAcross == visual
    check dst.time == 9
    # The saved line arrays are for the kind they were saved for.
    check dst.savedModifiedLines.len == 0

  test "the inverse snapshot entry keeps every field but the state":
    let b = newTextBuffer("a\nb", backend = PieceTable, detached = true)
    require b.insert(1, "x").isOk
    b.bookmarks = @[1]
    let reload = new ReloadChangeList
    let visual = new VisualArea
    var entry = b.undoStack.peekLast
    entry.startSeq = 4
    entry.endSeq = 5
    entry.id = 6
    entry.textIdBefore = 9
    entry.textIdAfter = 10
    entry.marksAcross = @[(name: 'a', pos: BufferPosition(line: 1))]
    entry.isReload = true
    entry.reloadChangeList = reload
    entry.reloadChargeLines = 7
    entry.reloadChargeBytes = 8
    entry.visualAcross = visual
    entry.snapshotCursorPos = BufferPosition(line: 1, column: 2)
    entry.modifiedLinesDelta =
      computeDelta(@[lmkUnmodified], @[lmkModified, lmkInserted])
    entry.snapshotEdits = initCowSeq(@[SpanEdit(atLineEnd: true)])
    entry.snapshotRows = initCowSeq(@[RowSpan(start: 1, after: 1)])
    entry.snapshotNotedRows = initCowSeq(@[1])

    let inverse = b.makeInverseSnapshotEntry(entry)
    check inverse.startSeq == 4
    check inverse.endSeq == 5
    check inverse.id == 6
    check inverse.textIdBefore == 9
    check inverse.textIdAfter == 10
    check inverse.marksAcross == entry.marksAcross
    check inverse.isReload
    check inverse.reloadChangeList == reload
    check inverse.reloadChargeLines == 7
    check inverse.reloadChargeBytes == 8
    check inverse.visualAcross == visual
    check inverse.snapshotCursorPos == entry.snapshotCursorPos
    check inverse.modifiedLinesDelta == entry.modifiedLinesDelta
    check inverse.snapshotEdits.sharesStorage(entry.snapshotEdits)
    check inverse.snapshotRows.sharesStorage(entry.snapshotRows)
    check inverse.snapshotNotedRows.sharesStorage(entry.snapshotNotedRows)
    # The state is the buffer's own.
    check inverse.snapshotBookmarks == @[1]
    check inverse.snapshotLineMarkers.sharesStorage(b.lineMarkers)
