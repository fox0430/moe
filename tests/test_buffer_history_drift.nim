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

## The text leaving the state the undo history describes: injected backend
## failures give it a text id no entry leads to, so the buffer stays modified
## until it is saved or a way back known to be exact reaches the saved text;
## edits refused before writing change nothing.

import std/[unittest, deques, os]

import pkg/results

import ../src/moepkg/buffer
import ../src/moepkg/buffer/internal_mutations

const
  Backends = [GapBuffer, SqrtDecomp, Rope, PieceTable]
  # PieceTable undoes by swapping the tree's root, which edits no backend.
  EditingUndoBackends = [GapBuffer, SqrtDecomp, Rope]

proc pos(line, column: int): BufferPosition =
  BufferPosition(line: line, column: column)

proc twoEditsSavedAfterFirst(backend: BufferBackend): TextBuffer =
  ## "ab" -> "xab" (saved) -> "xyab".
  result = newTextBuffer("ab", backend = backend)
  check result.insertText(pos(0, 0), "x").isOk
  result.markSaved()
  check result.insertText(pos(0, 1), "y").isOk

suite "Buffer - history drift":
  teardown:
    failBackendEditAt(0)

  for backend in EditingUndoBackends:
    test $backend & ": a failed undo keeps the buffer modified":
      let b = twoEditsSavedAfterFirst(backend)
      failBackendEditAt(1)
      check b.undo().isErr
      failBackendEditAt(0)
      check b.historyDrifted
      check b.isModified

      # Landing on the saved entry does not make the drifted text clean.
      while b.getLine(0) != "xab" and b.undoStack.len > 1:
        check b.undo().isOk
      check b.isModified

      b.markSaved()
      check not b.isModified
      check b.historyDrifted

      # The history no longer tells which text was saved.
      check b.undo().isOk
      check b.isModified
      check b.redo().isOk
      check b.isModified

    test $backend & ": a failed redo keeps the buffer modified":
      let b = twoEditsSavedAfterFirst(backend)
      check b.undo().isOk
      check not b.isModified
      failBackendEditAt(1)
      check b.redo().isErr
      failBackendEditAt(0)
      check b.historyDrifted
      check b.isModified

  for backend in Backends:
    test $backend & ": a failed edit keeps the buffer modified":
      let b = newTextBuffer("ab", backend = backend)
      failBackendEditAt(1)
      check b.insertText(pos(0, 0), "x").isErr
      failBackendEditAt(0)
      check b.historyDrifted
      check b.isModified

    test $backend & ": edits refused before writing raise no flag":
      let b = newTextBuffer("ab\ncd", backend = backend)
      b.markSaved()
      let version = b.contentVersion
      expect IndexDefect:
        b.backendInsertIntoLine(0, 3, "x")
      expect IndexDefect:
        b.backendInsertIntoLine(2, 0, "x")
      expect IndexDefect:
        b.backendInsertLine(3, "x")
      expect IndexDefect:
        b.backendReplaceLine(2, "x")
      expect IndexDefect:
        b.backendDeleteLine(-1)
      expect IndexDefect:
        b.backendReplaceLines(1, 2, ["x"])
      expect IndexDefect:
        b.backendDeleteAtLineCol(1, 3, 1)
      check b.getTextString == "ab\ncd"
      check b.contentVersion == version
      check not b.historyDrifted
      check not b.isModified

    test $backend & ": spans put back after a failure lower the flag again":
      # The second span fails and the first is written back.
      let b = newTextBuffer("a\nb\nc", backend = backend)
      b.markSaved()
      failBackendEditAt(2)
      check b.replaceLineSpans(
        [
          LineEdit(start: 0, delete: 1, insert: @["A"]),
          LineEdit(start: 2, delete: 1, insert: @["C"]),
        ]
      ).isErr
      failBackendEditAt(0)
      check b.getTextString == "a\nb\nc"
      check not b.historyDrifted
      check not b.isModified

    test $backend & ": spans put back keep an earlier flag":
      let b = newTextBuffer("a\nb\nc", backend = backend)
      b.markUnrecordedChange()
      failBackendEditAt(2)
      check b.replaceLineSpans(
        [
          LineEdit(start: 0, delete: 1, insert: @["A"]),
          LineEdit(start: 2, delete: 1, insert: @["C"]),
        ]
      ).isErr
      failBackendEditAt(0)
      check b.historyDrifted

    test $backend & ": an undo and redo back to a save after a drift stay modified":
      let b = newTextBuffer("ab", backend = backend)
      check b.insertText(pos(0, 0), "x").isOk
      failBackendEditAt(1)
      check b.insertText(pos(0, 1), "y").isErr
      failBackendEditAt(0)
      b.markSaved()
      check not b.isModified

      check b.undo().isOk
      check b.isModified
      check b.redo().isOk
      # A snapshot redo gives back the very text the undo left, the saved one;
      # replaying the edit cannot tell what the failure wrote.
      check b.isModified == (backend != PieceTable)

    test $backend & ": a load after a drift makes the text clean":
      let path = getTempDir() / ("moe_test_history_drift_load_" & $backend & ".txt")
      writeFile(path, "ab\n")
      defer:
        removeFile(path)
      let b = newTextBuffer("ab", backend = backend)
      b.markUnrecordedChange()
      check b.isModified
      check b.loadFile(path).isOk
      check not b.historyDrifted
      check not b.isModified

    test $backend & ": a failed rollback keeps the buffer modified":
      let b = newTextBuffer("ab", backend = backend)
      check b.beginTransaction("t").isOk
      check b.insertText(pos(0, 0), "x").isOk
      failBackendEditAt(1)
      let r = b.rollbackTransaction()
      failBackendEditAt(0)
      # PieceTable swaps the root back and never edits the backend.
      if backend == PieceTable:
        check r.isOk
        check not b.historyDrifted
      else:
        check r.isErr
        check b.historyDrifted
        check b.isModified

  for backend in Backends:
    test $backend & ": an unrecorded change survives an undo back to the saved state":
      let b = newTextBuffer("ab", backend = backend)
      check b.insertText(pos(0, 0), "x").isOk
      b.markSaved()
      check b.insertText(pos(0, 0), "y").isOk
      b.markUnrecordedChange()
      check b.undo().isOk
      # A snapshot undo puts the saved text back whole.
      check b.isModified == (backend != PieceTable)
      check b.historyDrifted == (backend != PieceTable)

    test $backend & ": after a drift and a save, an edit undone is saved again":
      let b = newTextBuffer("ab", backend = backend)
      b.markUnrecordedChange()
      b.markSaved()
      check b.insertText(pos(0, 0), "x").isOk
      check b.isModified
      check b.undo().isOk
      check not b.isModified
      check b.redo().isOk
      check b.isModified

  test "a successful edit raises nothing":
    let b = newTextBuffer("ab")
    check b.insertText(pos(0, 0), "x").isOk
    check b.undo().isOk
    check b.redo().isOk
    check not b.historyDrifted

  test "dropping the history lowers the drift flag":
    let b = newTextBuffer("ab")
    b.markUnrecordedChange()
    b.clearUndoRedoState()
    check not b.historyDrifted
    # Only a save or a load makes the text clean.
    check b.isModified

suite "Buffer - a save in an open transaction":
  for backend in Backends:
    test $backend & ": the save is the text, open transaction or not":
      let b = newTextBuffer("ab", backend = backend)
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "x").isOk
      b.markSaved()
      check not b.isModified
      check b.commitTransaction().isOk
      check not b.isModified
      check b.undo().isOk
      check b.isModified
      check b.redo().isOk
      check not b.isModified

    test $backend & ": a change after the save keeps it modified":
      let b = newTextBuffer("ab", backend = backend)
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "x").isOk
      b.markSaved()
      check b.insertText(pos(0, 1), "y").isOk
      check b.isModified
      check b.commitTransaction().isOk
      check b.isModified

    test $backend & ": an undo and as many other changes keep it modified":
      let b = newTextBuffer("ab", backend = backend)
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "x").isOk
      b.markSaved()
      check b.insertText(pos(0, 1), "y").isOk
      check b.commitTransaction().isOk
      check b.undo().isOk
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "p").isOk
      check b.commitTransaction().isOk
      check b.getLine(0) == "pab"
      check b.isModified

    test $backend & ": a rollback leaves the saved text":
      let b = newTextBuffer("ab", backend = backend)
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "x").isOk
      b.markSaved()
      check b.rollbackTransaction().isOk
      check b.getLine(0) == "ab"
      check b.isModified
      check b.beginTransaction("insert").isOk
      check b.insertText(pos(0, 0), "x").isOk
      check b.commitTransaction().isOk
      # The same text as the save, but reached by new writes.
      check b.isModified

  test "a save while a failed edit is in the transaction stays modified after a rollback":
    let b = newTextBuffer("ab", backend = PieceTable)
    check b.beginTransaction("t").isOk
    failBackendEditAt(1)
    check b.insertText(pos(0, 0), "z").isErr
    failBackendEditAt(0)
    b.markSaved()
    check b.rollbackTransaction().isOk
    check b.getLine(0) == "ab"
    check b.isModified

suite "Buffer - a failed edit in a transaction":
  teardown:
    failBackendEditAt(0)

  for backend in Backends:
    test $backend & ": an edit refused part way keeps the transaction's base":
      let b = newTextBuffer("ab\ncd", backend = backend)
      check b.beginTransaction("t").isOk
      check b.insertText(pos(0, 0), "x").isOk
      check b.deleteChar(pos(1, 9)).isErr
      check b.insertText(pos(1, 0), "y").isOk
      check b.commitTransaction().isOk
      check b.undo().isOk
      check b.getLine(0) == "ab"
      check b.getLine(1) == "cd"

    test $backend & ": a backend failure keeps the transaction's base":
      let b = newTextBuffer("ab\ncd", backend = backend)
      check b.beginTransaction("t").isOk
      check b.insertText(pos(0, 0), "x").isOk
      failBackendEditAt(1)
      check b.insertText(pos(1, 0), "z").isErr
      failBackendEditAt(0)
      check b.insertText(pos(1, 0), "y").isOk
      check b.commitTransaction().isOk
      check b.undo().isOk
      check b.getLine(0) == "ab"
      check b.getLine(1) == "cd"

  test "PieceTable: a rollback to the base snapshot puts the drift flag back":
    let b = newTextBuffer("ab\ncd", backend = PieceTable)
    b.markSaved()
    check b.beginTransaction("t").isOk
    check b.insertText(pos(0, 0), "x").isOk
    failBackendEditAt(1)
    check b.insertText(pos(1, 0), "z").isErr
    failBackendEditAt(0)
    check b.historyDrifted
    check b.rollbackTransaction().isOk
    check not b.historyDrifted
    check not b.isModified
    check b.getLine(0) == "ab"
    check b.getLine(1) == "cd"

  test "PieceTable: a rollback keeps a drift from before the transaction":
    let b = newTextBuffer("ab\ncd", backend = PieceTable)
    b.markUnrecordedChange()
    check b.beginTransaction("t").isOk
    check b.insertText(pos(0, 0), "x").isOk
    check b.rollbackTransaction().isOk
    check b.historyDrifted
    check b.isModified

  for backend in EditingUndoBackends:
    test $backend & ": a rollback by undoing the changes keeps the drift":
      # The failed edit is not among the changes undone, so what it wrote stays.
      let b = newTextBuffer("ab\ncd", backend = backend)
      b.markSaved()
      check b.beginTransaction("t").isOk
      check b.insertText(pos(0, 0), "x").isOk
      failBackendEditAt(1)
      check b.insertText(pos(1, 0), "z").isErr
      failBackendEditAt(0)
      check b.rollbackTransaction().isOk
      check b.historyDrifted
      check b.isModified

  test "PieceTable: a failure just before the commit still commits a snapshot":
    let b = newTextBuffer("ab\ncd", backend = PieceTable)
    check b.beginTransaction("t").isOk
    check b.insertText(pos(0, 0), "x").isOk
    failBackendEditAt(1)
    check b.insertText(pos(1, 0), "z").isErr
    failBackendEditAt(0)
    check b.commitTransaction().isOk
    check b.undoStack.peekLast.kind == ckSnapshot
    check b.undo().isOk
    check b.getLine(0) == "ab"
