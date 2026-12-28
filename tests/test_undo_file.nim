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

## The undo history kept apart from the backends: built from a buffer's
## entries, written, read back and replayed, every state on the way.

import std/[unittest, deques, options, random, sequtils, strutils]

import pkg/results

import ../src/moepkg/[buffer, undo_file_format]
import ../src/moepkg/buffer/[undo_file, span_edit]
import undo_history_fuzz

const
  Backends = [GapBuffer, SqrtDecomp, Rope, PieceTable]
  Seeds = 120
  Steps = 40
  Roomy = UndoFileLimits(entries: 100_000, bytes: 1 shl 30)

proc statesOf(b: TextBuffer): (seq[seq[string]], int) =
  ## Every state the history holds, the oldest first, and which is now.
  var states: seq[seq[string]]
  var undone = 0
  states.add b.lines
  while b.undoStack.len > 0:
    doAssert b.undo().isOk
    states.insert(b.lines, 0)
    inc undone
  var redone = 0
  while b.redoStack.len > 0:
    doAssert b.redo().isOk
    inc redone
    if redone > undone:
      states.add b.lines
  # Back where it was.
  let now = undone
  for _ in 0 ..< states.len - 1 - now:
    doAssert b.undo().isOk
  (states, now)

proc historyEndingUndone(backend: BufferBackend, seed: int): TextBuffer =
  ## A random history with a few entries left undone, for a redo side.
  result = randomHistory(backend, seed, Steps)
  var rng = initRand(seed + 7)
  for _ in 0 ..< rng.rand(6):
    discard result.undo()

proc checkAllStates(r: TextBuffer, states: seq[seq[string]], now: int) =
  ## Walk `r` from `now` to either end and back, matching `states`.
  for k in countdown(now - 1, 0):
    doAssert r.undo().isOk
    doAssert r.lines == states[k], "undo to " & $k
  for k in 1 ..< states.len:
    doAssert r.redo().isOk
    doAssert r.lines == states[k], "redo to " & $k
  for k in countdown(states.len - 2, now):
    doAssert r.undo().isOk
    doAssert r.lines == states[k], "back to " & $k

proc reread(b: TextBuffer, h: UndoFileHistory): TextBuffer =
  ## A fresh buffer of `b`'s text with `h` written and read back.
  var header = b.textDigest
  header.path = "/x"
  let decoded = decodeUndoFile(encodeUndoFile(header, h))
  doAssert decoded.isOk, decoded.error.msg
  doAssert decoded.get[1] == h
  result =
    newTextBuffer(b.lines.join("\n") & "\n", backend = b.backendKind, detached = true)
  doAssert result.textDigest.sameText(decoded.get[0])
  result.restoreUndoFileHistory(decoded.get[1])

suite "Undo file - round trip":
  for backend in Backends:
    test $backend & ": every state comes back, undone and redone":
      for seed in 0 ..< Seeds:
        let b = historyEndingUndone(backend, seed)
        let (states, now) = b.statesOf
        let built = buildUndoFileHistory(b, Roomy)
        check built.isOk
        if built.isErr:
          echo "seed ", seed, ": ", built.error
          continue
        check not built.get.cutShort
        check built.get.dropped.len == 0
        check built.get.history.entries.len == states.len - 1
        check built.get.history.current == now

        let r = b.reread(built.get.history)
        check not r.isModified
        for k in countdown(now - 1, 0):
          check r.undo().isOk
          check r.lines == states[k]
        check r.isModified or states[0] == states[now]
        for k in 1 ..< states.len:
          check r.redo().isOk
          check r.lines == states[k]
        for k in countdown(states.len - 2, now):
          check r.undo().isOk
          check r.lines == states[k]
        check not r.isModified

    test $backend & ": read, partly applied and edited, it is written again":
      for seed in 0 ..< 60:
        let b = historyEndingUndone(backend, seed)
        let built = buildUndoFileHistory(b, Roomy)
        check built.isOk
        let r = b.reread(built.get.history)
        # Partly applied, some read entries are replayed and some not.
        var rng = initRand(seed)
        for _ in 0 ..< rng.rand(4):
          discard r.undo()
        for _ in 0 ..< rng.rand(3):
          discard r.redo()
        if rng.rand(1) == 0:
          for _ in 0 ..< 1 + rng.rand(3):
            r.randomStep(rng, undoRedo = false)
        let (states, now) = r.statesOf
        let again = buildUndoFileHistory(r, Roomy)
        check again.isOk
        if again.isErr:
          echo "seed ", seed, ": ", again.error
          continue
        check not again.get.cutShort
        check again.get.dropped.len == 0
        check again.get.history.entries.len == states.len - 1
        check again.get.history.current == now
        r.reread(again.get.history).checkAllStates(states, now)
        # The buffer read from still walks its own history.
        r.checkAllStates(states, now)

    test $backend & ": the named marks move as in the session":
      for seed in 0 ..< Seeds:
        let b = historyEndingUndone(backend, seed)
        let built = buildUndoFileHistory(b, Roomy)
        check built.isOk
        if built.isErr:
          echo "seed ", seed, ": ", built.error
          continue
        let r = b.reread(built.get.history)
        r.namedMarks = b.namedMarks
        let now = b.undoStack.len
        template step(op: untyped) =
          check b.op().isOk
          check r.op().isOk
          check r.namedMarks == b.namedMarks

        for _ in 0 ..< now:
          step(undo)
        for _ in 0 ..< b.redoStack.len:
          step(redo)
        for _ in now ..< b.undoStack.len:
          step(undo)

    test $backend & ": an open transaction's typing keeps its rows and marks":
      let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
      b.namedMarks['a'] = some(BufferPosition(line: 0))
      b.namedMarks['c'] = some(BufferPosition(line: 2))
      check b.beginTransaction("Insert").isOk
      b.beginTyping()
      check b.insertText(BufferPosition(line: 1), "x\ny\n").isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      let r = b.reread(built.get.history)
      r.namedMarks = b.namedMarks
      check b.commitTransaction().isOk
      # Writing took nothing from the transaction.
      let marks = b.namedMarks
      for buffer in [b, r]:
        check buffer.undo().isOk
        check buffer.lines == @["a", "b", "c"]
        check buffer.namedMarks['a'] == some(BufferPosition(line: 0))
        check buffer.namedMarks['c'] == some(BufferPosition(line: 2))
        check buffer.redo().isOk
        check buffer.namedMarks == marks

    test $backend & ": a :s over many rows apart keeps its rows exact":
      var text: seq[string]
      for i in 0 ..< 500:
        text.add "l" & $i
      let b = newTextBuffer(text.join("\n"), backend = backend, detached = true)
      var edits: seq[LineEdit]
      for i in 0 ..< 100:
        edits.add LineEdit(start: i * 5, delete: 1, insert: @["x", "y"])
      check b.beginTransaction("substitute").isOk
      check b.replaceLineSpans(edits).isOk
      check b.commitTransaction().isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      check built.get.history.entries[0].hunks.len == 100
      let r = b.reread(built.get.history)
      r.setLineMarker(482, GitChanged) # Row 401 before, 81 splits above it
      check r.undo().isOk
      check r.lines == text
      check r.lineMarkers[401] == some(GitChanged)

    test $backend & ": a mark past the lines does not cost the history":
      let b = newTextBuffer("a\nb", backend = backend, detached = true)
      b.namedMarks['a'] = some(BufferPosition(line: 99))
      b.namedMarks['b'] = some(BufferPosition(line: 1))
      check b.insert(0, "x").isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      check built.get.dropped == @["a mark"]
      check built.get.history.entries[0].namedMarks ==
        @[(name: 'b', pos: BufferPosition(line: 1))]

    test $backend & ": the history stops where a write was not recorded":
      for undone in [false, true]:
        let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
        check b.insertText(BufferPosition(line: 1), "zz").isOk
        # As long as the line was, so the lines and bytes add up.
        check b.replaceLineSpansNoUndo(
          [LineEdit(start: 1, delete: 1, insert: @["QQQ"])]
        ).isSome
        b.markUnrecordedChange()
        check b.insert(0, "new").isOk
        if undone:
          check b.undo().isOk
        let built = buildUndoFileHistory(b, Roomy)
        check built.isOk
        check built.get.cutShort
        check built.get.history.entries.len == 1
        check built.get.history.current == (if undone: 0 else: 1)
        let r = b.reread(built.get.history)
        if undone:
          check r.redo().isOk
          check r.lines == @["new", "a", "QQQ", "c"]
        else:
          check r.undo().isOk
          check r.lines == @["a", "QQQ", "c"]

    test $backend & ": a transaction in many places keeps its rows exact":
      let b = newTextBuffer(
        (0 ..< 500).mapIt("l" & $it).join("\n"), backend = backend, detached = true
      )
      check b.beginTransaction("delete").isOk
      for i in countdown(99, 0):
        check b.deleteLine(i * 5).isOk
      check b.commitTransaction().isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      let hunks = built.get.history.entries[0].hunks
      check hunks.len == 100
      check hunks.allIt(it.oldText.len == 1 and it.newText.len == 0)

    test $backend & ": a write not recorded in a transaction gives no wrong text":
      let b = newTextBuffer("a\nb\nc\nd", backend = backend, detached = true)
      check b.beginTransaction("Insert").isOk
      check b.insertText(BufferPosition(line: 0), "x").isOk
      # As long as the line was, so the lines and bytes add up.
      check b.replaceLineSpansNoUndo([LineEdit(start: 2, delete: 1, insert: @["Q"])]).isSome
      b.markUnrecordedChange()
      check b.insertText(BufferPosition(line: 0), "y").isOk
      check b.commitTransaction().isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      if backend == PieceTable:
        # It keeps the text before whole.
        let r = b.reread(built.get.history)
        check r.undo().isOk
        check r.lines == @["a", "b", "c", "d"]
      else:
        check built.get.cutShort
        check built.get.history.entries.len == 0

    test $backend & ": with writes not recorded among them, no wrong text":
      for seed in 0 ..< Seeds:
        var rng = initRand(seed)
        let b = newTextBuffer(rng.randomContent, backend = backend, detached = true)
        for _ in 0 ..< Steps:
          if b.len == 0:
            break
          if rng.rand(7) == 0:
            let line =
              LineEdit(start: rng.rand(b.len - 1), delete: 1, insert: @[rng.randomLine])
            if b.replaceLineSpansNoUndo([line]).isSome:
              b.markUnrecordedChange()
          else:
            b.randomStep(rng)
        if b.len == 0:
          # Undo in the session took bytes that were no longer its own.
          continue
        let built = buildUndoFileHistory(b, Roomy)
        check built.isOk
        if built.isErr:
          echo "seed ", seed, ": ", built.error
          continue
        let
          h = built.get.history
          r = b.reread(h)
        template step(op: untyped) =
          check b.op().isOk
          check r.op().isOk
          check r.lines == b.lines

        for _ in 0 ..< h.current:
          step(undo)
        for _ in 0 ..< h.entries.len:
          step(redo)

    test $backend & ": a text changed outside the history costs none of it":
      let b = newTextBuffer("a\nb", backend = backend, detached = true)
      check b.replaceLine(1, "x").isOk
      check b.replaceLine(1, "y").isOk
      check b.undo().isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      let r = b.reread(built.get.history)
      check r.replaceLineSpansNoUndo([LineEdit(start: 1, delete: 1, insert: @["q"])]).isSome
      r.markUnrecordedChange()
      check r.undo().error == DriftedText
      check r.redo().error == DriftedText
      check r.lines == @["a", "q"]
      check r.undoStack.len == 1
      check r.redoStack.len == 1
      check r.historyDrifted

  test "an entry counts as many bytes as it is written in":
    for seed in 0 ..< 40:
      let b = historyEndingUndone(GapBuffer, seed)
      let h = buildUndoFileHistory(b, Roomy).get.history
      var header = b.textDigest
      header.path = "/tmp/a"
      check encodeUndoFile(header, h).len ==
        header.headerBytes + h.entries.mapIt(it.encodedBytes).foldl(a + b, 0)

  test "the limits keep the entries nearest the text":
    let b = newTextBuffer("a", backend = GapBuffer, detached = true)
    for i in 0 ..< 10:
      check b.insert(b.len, "line " & $i).isOk
    for _ in 0 ..< 3:
      check b.undo().isOk
    let built = buildUndoFileHistory(b, UndoFileLimits(entries: 5, bytes: 1 shl 20))
    check built.isOk
    check built.get.history.entries.len == 5
    check built.get.history.current == 3
    let r = b.reread(built.get.history)
    check r.undo(3).isOk
    check r.lines.len == 5

  test "an entry larger than what is left stops that side":
    let b = newTextBuffer("a", backend = GapBuffer, detached = true)
    check b.insert(1, repeat('x', 4000)).isOk
    check b.insert(2, "small").isOk
    let built = buildUndoFileHistory(b, UndoFileLimits(entries: 10, bytes: 1000))
    check built.isOk
    check built.get.history.entries.len == 1
    check not built.get.cutShort

  test "the byte limit is kept to the byte":
    for backend in Backends:
      for (name, edit) in {
        "runs": @[
          LineEdit(start: 1, delete: 3, insert: @["B", "l2", "long D"]),
          LineEdit(start: 6, delete: 1, insert: @["F"]),
        ],
        "rows added": @[LineEdit(start: 1, delete: 2, insert: @["l1", "n", "m", "l2"])],
        "rows deleted": @[LineEdit(start: 2, delete: 4, insert: @["l5"])],
      }:
        checkpoint $backend & " " & name
        let b = newTextBuffer(
          (0 ..< 8).mapIt("l" & $it).join("\n"), backend = backend, detached = true
        )
        check b.beginTransaction("edit").isOk
        for i in countdown(edit.high, 0):
          for _ in 0 ..< edit[i].delete:
            check b.deleteLine(edit[i].start).isOk
          for j, line in edit[i].insert:
            check b.insert(edit[i].start + j, line).isOk
        check b.commitTransaction().isOk
        for undone in [false, true]:
          if undone:
            check b.undo().isOk
          let size = buildUndoFileHistory(b, Roomy).get.history.entries[0].encodedBytes
          let whole = buildUndoFileHistory(b, UndoFileLimits(entries: 9, bytes: size))
          check whole.get.history.entries.len == 1
          check not whole.get.overBytes
          let short =
            buildUndoFileHistory(b, UndoFileLimits(entries: 9, bytes: size - 1))
          check short.get.history.entries.len == 0
          check short.get.overBytes
          check not short.get.cutShort
          # Read back, an entry has its hunks already.
          let r = b.reread(buildUndoFileHistory(b, Roomy).get.history)
          for (bytes, count) in [(size, 1), (size - 1, 0)]:
            let again =
              buildUndoFileHistory(r, UndoFileLimits(entries: 9, bytes: bytes))
            check again.get.history.entries.len == count
            check again.get.overBytes == (count == 0)

  test "what lies past the entry limit is not looked at":
    for backend in Backends:
      let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
      check b.insertText(BufferPosition(line: 1), "zz").isOk
      check b.replaceLineSpansNoUndo([LineEdit(start: 1, delete: 1, insert: @["QQQ"])]).isSome
      b.markUnrecordedChange()
      check b.insert(0, "new").isOk
      let built = buildUndoFileHistory(b, UndoFileLimits(entries: 1, bytes: 1 shl 20))
      check built.isOk
      check built.get.history.entries.len == 1
      check not built.get.cutShort

  test "each side keeps its nearest entries, and what one leaves goes to the other":
    for backend in Backends:
      let b = newTextBuffer("a", backend = backend, detached = true)
      for i in 0 ..< 10:
        check b.insert(b.len, "line " & $i).isOk
      for (undone, entries, undo, redo) in [
        (0, 1, 1, 0),
        (5, 1, 1, 0),
        (5, 2, 1, 1),
        (5, 5, 3, 2),
        (2, 7, 5, 2),
        (8, 7, 2, 5),
        (10, 3, 0, 3),
        (5, 0, 0, 0),
      ]:
        checkpoint $backend & " " & $(undone, entries)
        for _ in 0 ..< undone:
          check b.undo().isOk
        let built =
          buildUndoFileHistory(b, UndoFileLimits(entries: entries, bytes: 1 shl 20))
        check built.isOk
        check built.get.history.current == undo
        check built.get.history.entries.len - undo == redo
        for _ in 0 ..< undone:
          check b.redo().isOk

suite "Undo file - read entries":
  for backend in Backends:
    test $backend & ": a read entry the text does not match fails and goes":
      let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
      check b.insert(1, "x").isOk
      check b.insert(2, "y").isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      # Another text of as many lines: the hunks name lines it lacks.
      let r = newTextBuffer("a\nX\nY\nb\nc", backend = backend, detached = true)
      r.restoreUndoFileHistory(built.get.history)
      check not r.isModified
      let lines = r.lines
      check r.undo().isErr
      check r.lines == lines
      check r.undoStack.len == 0
      check not r.isModified
      check not r.historyDrifted

    test $backend & ": a redo that does not match drops the newer side":
      let b = newTextBuffer("a\nb", backend = backend, detached = true)
      check b.replaceLine(1, "x").isOk
      check b.replaceLine(1, "y").isOk
      check b.undo(2).isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      check built.get.history.current == 0
      let r = newTextBuffer("a\nq", backend = backend, detached = true)
      r.restoreUndoFileHistory(built.get.history)
      check r.redo().isErr
      check r.redoStack.len == 0
      check r.lines == @["a", "q"]

    test $backend & ": an entry that does not match after others were undone stops there":
      # The older entry names a line the text never held.
      let h = UndoFileHistory(
        entries: @[
          UndoFileEntry(
            hunks: @[LineHunk(start: 0, oldText: @["p"], newText: @["wrong"])]
          ),
          UndoFileEntry(hunks: @[LineHunk(start: 1, oldText: @["b"], newText: @["B"])]),
        ],
        current: 2,
        lineCount: 2,
      )
      let r = newTextBuffer("a\nB", backend = backend, detached = true)
      r.restoreUndoFileHistory(h)
      check r.undo(2).isOk
      check r.lines == @["a", "b"]
      check r.undoStack.len == 1
      check r.redoStack.len == 1
      check r.isModified
      check not r.historyDrifted
      # The next one meets it first, and it goes.
      check r.undo().error == UnfitHistory
      check r.lines == @["a", "b"]
      check r.undoStack.len == 0
      check r.redoStack.len == 1
      check not r.historyDrifted
      check r.redo().isOk
      check r.lines == @["a", "B"]
      check not r.isModified
      check r.modifiedLines.allIt(it == lmkUnmodified)

    test $backend & ": a redo that stops at one that does not match keeps the rest":
      # The newer entry names a line the text never held.
      let h = UndoFileHistory(
        entries: @[
          UndoFileEntry(hunks: @[LineHunk(start: 1, oldText: @["b"], newText: @["B"])]),
          UndoFileEntry(
            hunks: @[LineHunk(start: 0, oldText: @["wrong"], newText: @["p"])]
          ),
        ],
        current: 0,
        lineCount: 2,
      )
      let r = newTextBuffer("a\nb", backend = backend, detached = true)
      r.restoreUndoFileHistory(h)
      check r.redo(2).isOk
      check r.lines == @["a", "B"]
      check r.redoStack.len == 1
      check r.redo().error == UnfitHistory
      check r.redoStack.len == 0
      check not r.historyDrifted
      check r.undo().isOk
      check r.lines == @["a", "b"]
      check not r.isModified

    test $backend & ": a save among read entries is where the buffer is unmodified":
      let b = newTextBuffer("a\nb", backend = backend, detached = true)
      check b.replaceLine(1, "x").isOk
      check b.replaceLine(1, "y").isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      let r = b.reread(built.get.history)
      check not r.historyDrifted
      check r.undo().isOk
      r.markSaved()
      check r.undo().isOk
      check r.isModified
      check not r.historyDrifted
      check r.redo().isOk
      check not r.isModified
      check r.redo().isOk
      check r.isModified
      check r.insert(0, "new").isOk
      check not r.historyDrifted
      check r.undo(2).isOk
      check not r.isModified

    test $backend &
      ": an unrecorded write under read entries is not taken for a saved text":
      let b = newTextBuffer("a\nb", backend = backend, detached = true)
      check b.replaceLine(1, "x").isOk
      let built = buildUndoFileHistory(b, Roomy)
      check built.isOk
      let r = b.reread(built.get.history)
      r.markUnrecordedChange()
      check r.historyDrifted
      check r.isModified
      check r.undo().isOk
      check r.isModified
      check r.redo().isOk
      check r.isModified

    test $backend & ": undo of a read entry marks its lines and saved state clears them":
      let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
      check b.replaceLine(1, "B").isOk
      let built = buildUndoFileHistory(b, Roomy)
      let r = b.reread(built.get.history)
      check r.undo().isOk
      check r.modifiedLines[1] == lmkModified
      check r.redo().isOk
      check r.modifiedLines[1] == lmkUnmodified
      check not r.isModified

  for backend in Backends:
    test $backend & ": the line arrays and bookmarks follow a read entry's rows":
      let b = newTextBuffer("a\nb\nc", backend = backend, detached = true)
      check b.replaceLines(1, 0, @["x", "y"]).isOk
      let built = buildUndoFileHistory(b, Roomy)
      let r = b.reread(built.get.history)
      check r.lines == @["a", "x", "y", "b", "c"]
      r.setLineMarker(4, GitChanged)
      r.bookmarks = @[3]
      check r.undo().isOk
      check r.lines == @["a", "b", "c"]
      check r.lineMarkers.len == 3
      check r.lineMarkers[2] == some(GitChanged)
      check r.modifiedLines.len == 3
      check r.bookmarks == @[1]
      check r.redo().isOk
      check r.lines == @["a", "x", "y", "b", "c"]
      check r.lineMarkers[4] == some(GitChanged)
      check r.modifiedLines.len == 5
      check r.bookmarks == @[3]
      check not r.isModified

  test "PieceTable: a read entry applied once turns into a snapshot":
    let b = newTextBuffer("a\nb", backend = PieceTable, detached = true)
    check b.insert(1, "x").isOk
    let built = buildUndoFileHistory(b, Roomy)
    let r = b.reread(built.get.history)
    check r.undoStack.peekLast.kind == ckReplaceLines
    check r.undo().isOk
    check r.redoStack.peekLast.kind == ckSnapshot
    check r.redo().isOk
    check r.undoStack.peekLast.kind == ckSnapshot
    check not r.isModified
    for _ in 0 ..< 3:
      check r.undo().isOk
      check r.redo().isOk
    check r.lines == @["a", "x", "b"]

  test "a read entry's cursor and marks come back":
    let b = newTextBuffer("a\nb\nc", backend = GapBuffer, detached = true)
    b.namedMarks['a'] = some(BufferPosition(line: 2, column: 0))
    check b.deleteLine(1).isOk
    let built = buildUndoFileHistory(b, Roomy)
    let r = b.reread(built.get.history)
    r.namedMarks['a'] = some(BufferPosition(line: 1, column: 0))
    let undone = r.undo()
    check undone.isOk
    check undone.get.line == 1
    check r.namedMarks['a'] == some(BufferPosition(line: 2, column: 0))

suite "Undo file - checks":
  proc entry(hunks: seq[LineHunk]): UndoFileEntry =
    UndoFileEntry(hunks: hunks)

  proc history(entries: seq[UndoFileEntry], current, lines: int): UndoFileHistory =
    UndoFileHistory(entries: entries, current: current, lineCount: lines)

  proc unfit(h: UndoFileHistory): seq[string] =
    ## What `fit` drops of `h`, which it takes, leaving nothing unfit.
    var fitted = h
    let dropped = fitted.fit
    doAssert dropped.isOk, dropped.error
    doAssert fitted.fit.get.len == 0
    dropped.get

  proc refused(h: UndoFileHistory): bool =
    var fitted = h
    fitted.fit.isErr

  test "a sound history passes":
    let h = history(
      @[
        UndoFileEntry(
          hunks: @[LineHunk(start: 1, oldText: @[], newText: @["x"])],
          savedRows: @[RowSpan(start: 1, before: 0, after: 1)],
          notedRows: @[1],
        )
      ],
      1,
      3,
    )
    check h.unfit.len == 0

  test "hunks past the lines, out of order or empty fail":
    check history(@[entry(@[LineHunk(start: 5, newText: @["x"])])], 1, 3).refused
    check history(
      @[
        entry(
          @[
            LineHunk(start: 2, oldText: @["a"], newText: @["b"]),
            LineHunk(start: 1, oldText: @["a"], newText: @["b"]),
          ]
        )
      ],
      1,
      3,
    ).refused
    check history(@[entry(@[LineHunk(start: 0)])], 1, 3).refused
    check history(
      @[entry(@[LineHunk(start: 0, oldText: @["a\nb"], newText: @["c"])])], 1, 3
    ).refused

  test "a state of no line fails":
    check history(@[entry(@[LineHunk(start: 0, newText: @["a"])])], 1, 1).refused
    check history(@[entry(@[LineHunk(start: 0, oldText: @["a"])])], 0, 1).refused

  test "saved rows that do not add up to the hunks give way to the hunks'":
    # One line more, but the rows say five.
    var h = history(
      @[
        UndoFileEntry(
          hunks: @[
            LineHunk(start: 1, oldText: @["a"], newText: @["b"]),
            LineHunk(start: 3, newText: @["x"]),
          ],
          savedRows: @[RowSpan(start: 0, before: 0, after: 5)],
        )
      ],
      1,
      10,
    )
    check h.fit.get == @["saved rows"]
    check h.entries[0].savedRows == @[RowSpan(start: 3, before: 0, after: 1)]

  test "a noted row of a state on the way passes, one before the text goes":
    # Typing that added rows and took them back saved none.
    var e = UndoFileEntry(notedRows: @[3])
    check history(@[e], 1, 1).unfit.len == 0
    e.notedRows = @[-1]
    check history(@[e], 1, 1).unfit == @["a noted row"]

  test "a cursor just below the lines before passes, one further goes":
    var e = UndoFileEntry(cursor: BufferPosition(line: 1))
    check history(@[e], 1, 1).unfit.len == 0
    e.cursor.line = 2
    check history(@[e], 1, 1).unfit == @["the cursor"]

  test "a mark is held to the lines of the side its entry leads to":
    var e = UndoFileEntry(
      hunks: @[LineHunk(start: 1, newText: @["x"])],
      savedRows: @[RowSpan(start: 1, after: 1)],
      namedMarks: @[(name: 'a', pos: BufferPosition(line: 1))],
    )
    check history(@[e], 0, 1).unfit.len == 0
    check history(@[e], 1, 2).unfit == @["a mark"]

  test "a Visual area just past the lines passes, a mark there goes":
    var e = UndoFileEntry(
      hunks: @[LineHunk(start: 9, oldText: @["j"])],
      savedRows: @[RowSpan(start: 9, before: 1)],
      visual: some(
        VisualArea(start: BufferPosition(line: 9), cursor: BufferPosition(line: 9))
      ),
    )
    check history(@[e], 1, 9).unfit.len == 0
    e.namedMarks = @[(name: 'a', pos: BufferPosition(line: 10))]
    check history(@[e], 1, 9).unfit == @["a mark"]

suite "Undo file - format":
  proc sample(): (UndoFileHeader, UndoFileHistory) =
    let b = newTextBuffer("a\nb", backend = GapBuffer, detached = true)
    check b.insert(1, "x").isOk
    check b.replaceLine(0, "日本").isOk
    var header = b.textDigest
    header.path = "/tmp/a"
    (header, buildUndoFileHistory(b, Roomy).get.history)

  test "what is written reads back":
    let (header, h) = sample()
    let decoded = decodeUndoFile(encodeUndoFile(header, h))
    check decoded.isOk
    check decoded.get[0] == header
    check decoded.get[1] == h

  test "a flipped or missing byte is an error, not a raise":
    let (header, h) = sample()
    let data = encodeUndoFile(header, h)
    var rng = initRand(1)
    for _ in 0 ..< 2000:
      var bad = data
      case rng.rand(2)
      of 0:
        let i = rng.rand(bad.high)
        bad[i] = char(ord(bad[i]) xor (1 + rng.rand(254)))
      of 1:
        bad.setLen(rng.rand(bad.high))
      else:
        bad.insert($char(rng.rand(255)), rng.rand(bad.len))
      check decodeUndoFile(bad).isErr

  test "a Visual area that aims for the line's end reads back":
    var (header, h) = sample()
    h.entries[0].visual =
      some(VisualArea(wanted: WantedColumn(cell: high(int), screenCell: -1)))
    let decoded = decodeUndoFile(encodeUndoFile(header, h))
    check decoded.isOk
    check decoded.get[1] == h

  test "a number no text reaches is an error, not a raise":
    let (header, h) = sample()
    for far in [high(int), low(int), 1 shl 41]:
      var bad = h
      bad.entries[0].hunks[0].start = far
      check decodeUndoFile(encodeUndoFile(header, bad)).isErr
      bad = h
      bad.entries[0].savedRows = @[RowSpan(start: 0, before: 0, after: far)]
      check decodeUndoFile(encodeUndoFile(header, bad)).isErr
      var badHeader = header
      badHeader.lineCount = far
      check decodeUndoFile(encodeUndoFile(badHeader, h)).isErr

  test "random bytes are an error, not a raise":
    var rng = initRand(2)
    for _ in 0 ..< 2000:
      var junk = UndoFileMagic
      for _ in 0 ..< rng.rand(200):
        junk.add char(rng.rand(255))
      discard decodeUndoFile(junk)

  test "another version is told apart":
    let (header, h) = sample()
    var data = encodeUndoFile(header, h)
    data[UndoFileMagic.len] = char(9)
    let decoded = decodeUndoFile(data)
    check decoded.isErr
    check decoded.error.kind == ufeVersion

  test "lines holding NUL hash apart":
    let a = newTextBuffer("a\0\nb", backend = GapBuffer, detached = true)
    let b = newTextBuffer("a\n\0b", backend = GapBuffer, detached = true)
    check not a.textDigest.sameText(b.textDigest)

  test "the size without hashing matches the hash's":
    for backend in Backends:
      let b = newTextBuffer("ab\n\nc\n", backend = backend, detached = true)
      check b.textDigest.sameSize(b.textSize)
