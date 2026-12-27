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

import std/[unittest, strutils, options, deques, os, sequtils, random]

import pkg/results

import ../src/moepkg/buffer
import ../src/moepkg/highlight
import ../src/moepkg/buffer_backends/piece_table
import ../src/moepkg/syntax/tokenizer

suite "Buffer - Undo/Redo Basic Operations":
  test "undo insertText single character":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    check b.getLine(0) == "hello!"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "hello"

  test "undo insertText multiple characters":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " line")
    check b.getLine(0) == "test line"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "test"

  test "undo deleteChar":
    let b = newTextBuffer("hello")
    discard b.deleteChar(BufferPosition(line: 0, column: 4))
    check b.getLine(0) == "hell"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "hello"

  test "undo insert line":
    let b = newTextBuffer("line1\nline3")
    discard b.insert(1, "line2")
    check b.len == 3
    check b.getLine(1) == "line2"

    let r = b.undo()
    check r.isOk
    check b.len == 2
    check b.getLine(1) == "line3"

  test "undo delete line":
    let b = newTextBuffer("line1\nline2\nline3")
    discard b.deleteLine(1)
    check b.len == 2
    check b.getLine(1) == "line3"

    let r = b.undo()
    check r.isOk
    check b.len == 3
    check b.getLine(1) == "line2"

  test "undo deleteRange single line":
    let b = newTextBuffer("hello world")
    discard b.deleteRange(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 10)
    )
    check b.getLine(0) == "hello"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "hello world"

  test "undo of zero-width deleteRange on empty final line does not grow buffer":
    # v-d on the empty final line touches nothing; undo must not resurrect a
    # phantom empty line from a fabricated "\n" in the deleted-range text.
    let b = newTextBuffer("Line1")
    discard b.insert(1, "")
    check b.len == 2
    discard b.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 0)
    )
    check b.len == 2
    # The deletion records no step, so undo takes back the insert.
    let r = b.undo()
    check r.isOk
    check b.len == 1
    check b.getLine(0) == "Line1"

  test "undo deleteRange multi-line":
    let b = newTextBuffer("line1\nline2\nline3")
    # Delete from end of line1 (inclusive) to first char of line3 (inclusive)
    # This should delete: "\nline2\nl" and join "line1" with "ine3"
    discard b.deleteRange(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 2, column: 0)
    )
    # After delete, should be "line1ine3" on one line
    check b.len == 1
    check b.getLine(0) == "line1ine3"

    let r = b.undo()
    check r.isOk
    check b.len == 3
    check b.getLine(0) == "line1"
    check b.getLine(1) == "line2"
    check b.getLine(2) == "line3"

  test "undo with nothing to undo":
    let b = newTextBuffer("test")
    let r = b.undo()
    check r.isErr
    check r.error == "Nothing to undo"

suite "Buffer - Redo Operations":
  test "redo insertText":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    discard b.undo()
    check b.getLine(0) == "hello"

    let r = b.redo()
    check r.isOk
    check b.getLine(0) == "hello!"

  test "redo deleteChar":
    let b = newTextBuffer("hello")
    discard b.deleteChar(BufferPosition(line: 0, column: 4))
    discard b.undo()
    check b.getLine(0) == "hello"

    let r = b.redo()
    check r.isOk
    check b.getLine(0) == "hell"

  test "redo with nothing to redo":
    let b = newTextBuffer("test")
    let r = b.redo()
    check r.isErr
    check r.error == "Nothing to redo"

  test "redo stack cleared after new change":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "1")
    discard b.undo()
    discard b.insertText(BufferPosition(line: 0, column: 4), "2")

    let r = b.redo()
    check r.isErr
    check r.error == "Nothing to redo"

suite "Buffer - Multiple Undo/Redo":
  test "multiple undo":
    let b = newTextBuffer("a")
    discard b.insertText(BufferPosition(line: 0, column: 1), "b")
    discard b.insertText(BufferPosition(line: 0, column: 2), "c")
    discard b.insertText(BufferPosition(line: 0, column: 3), "d")
    check b.getLine(0) == "abcd"

    let r = b.undo(2)
    check r.isOk
    check b.getLine(0) == "ab"

  test "multiple redo":
    let b = newTextBuffer("a")
    discard b.insertText(BufferPosition(line: 0, column: 1), "b")
    discard b.insertText(BufferPosition(line: 0, column: 2), "c")
    discard b.undo(2)
    check b.getLine(0) == "a"

    let r = b.redo(2)
    check r.isOk
    check b.getLine(0) == "abc"

  test "undo after multi-count redo unwinds most recent change first":
    let b = newTextBuffer("a")
    discard b.insertText(BufferPosition(line: 0, column: 1), "b")
    discard b.insertText(BufferPosition(line: 0, column: 2), "c")
    discard b.insertText(BufferPosition(line: 0, column: 3), "d")
    check b.getLine(0) == "abcd"

    discard b.undo(3)
    check b.getLine(0) == "a"

    let r = b.redo(3)
    check r.isOk
    check b.getLine(0) == "abcd"

    discard b.undo()
    check b.getLine(0) == "abc"
    discard b.undo()
    check b.getLine(0) == "ab"
    discard b.undo()
    check b.getLine(0) == "a"

  test "undo/redo sequence":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " 1")
    discard b.insertText(BufferPosition(line: 0, column: 6), " 2")
    discard b.insertText(BufferPosition(line: 0, column: 8), " 3")
    check b.getLine(0) == "test 1 2 3"

    discard b.undo()
    check b.getLine(0) == "test 1 2"
    discard b.undo()
    check b.getLine(0) == "test 1"
    discard b.redo()
    check b.getLine(0) == "test 1 2"
    discard b.redo()
    check b.getLine(0) == "test 1 2 3"

suite "Buffer - Unicode Undo/Redo":
  test "undo insert unicode character":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "日本語")
    check b.getLine(0) == "hello日本語"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "hello"

  test "undo delete unicode character":
    let b = newTextBuffer("こんにちは")
    discard b.deleteChar(BufferPosition(line: 0, column: 0))
    check b.getLine(0) == "んにちは"

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "こんにちは"

  test "undo insert that completed a split character":
    # The pasted bytes give 0xF0 what it was waiting for, so the line collapses
    # to one column. Locating the inserted bytes by walking columns then lands
    # past them and the undo removes nothing.
    let b = newTextBuffer("\xF0")
    discard b.insertText(BufferPosition(line: 0, column: 1), "\x9F\x98\x81")
    check b.getLine(0) == "\xF0\x9F\x98\x81"
    check b.getLine(0).charLen == 1

    check b.undo().isOk
    check b.getLine(0) == "\xF0"

    check b.redo().isOk
    check b.getLine(0) == "\xF0\x9F\x98\x81"

  test "undo delete that completed a split character":
    # Removing the 'a' lets 0xF0 complete over the bytes that followed the
    # hole, collapsing five columns into one. Locating the hole by walking
    # columns then lands past it and the undo puts the byte back in the wrong
    # place.
    let b = newTextBuffer("\xF0a\x9F\x98\x81")
    check b.getLine(0).charLen == 5

    discard b.deleteChar(BufferPosition(line: 0, column: 1))
    check b.getLine(0) == "\xF0\x9F\x98\x81"
    check b.getLine(0).charLen == 1

    check b.undo().isOk
    check b.getLine(0) == "\xF0a\x9F\x98\x81"

    check b.redo().isOk
    check b.getLine(0) == "\xF0\x9F\x98\x81"

  test "undo deleteRange that completed a split character":
    # Same seam as the single-character case, on the range path: removing "ab"
    # lets 0xF0 complete over the bytes that followed the hole, so the merged
    # line no longer walks to it by column.
    let b = newTextBuffer("\xF0ab\x9F\x98\x81")
    check b.getLine(0).charLen == 6

    discard b.deleteRange(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 0, column: 2)
    )
    check b.getLine(0) == "\xF0\x9F\x98\x81"
    check b.getLine(0).charLen == 1

    check b.undo().isOk
    check b.getLine(0) == "\xF0ab\x9F\x98\x81"

    check b.redo().isOk
    check b.getLine(0) == "\xF0\x9F\x98\x81"

  test "undo a joining deleteRange that completed a split character":
    # The range takes the newline too, so undo goes through the multi-line
    # branch and has to split the merged line at the recorded byte rather than
    # at a column: the join let 0xF0 complete over the next line's first bytes.
    let b = newTextBuffer("\xF0a\n\x9F\x98\x81x")
    check b.getLine(0).charLen == 2
    check b.getLine(1).charLen == 4

    discard b.deleteRange(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 0, column: 2)
    )
    check b.len == 1
    check b.getLine(0) == "\xF0\x9F\x98\x81x"
    check b.getLine(0).charLen == 2

    check b.undo().isOk
    check b.len == 2
    check b.getLine(0) == "\xF0a"
    check b.getLine(1) == "\x9F\x98\x81x"

    check b.redo().isOk
    check b.len == 1
    check b.getLine(0) == "\xF0\x9F\x98\x81x"
    check b.getLine(0).charLen == 2

  test "undo deleteRange with unicode":
    let b = newTextBuffer("Hello世界World")
    discard b.deleteRange(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 6)
    )

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "Hello世界World"

suite "Buffer - Transaction Support":
  test "transaction commit creates single undo entry":
    let b = newTextBuffer("test")
    discard b.beginTransaction("multi-edit")
    discard b.insertText(BufferPosition(line: 0, column: 4), " 1")
    discard b.insertText(BufferPosition(line: 0, column: 6), " 2")
    discard b.insertText(BufferPosition(line: 0, column: 8), " 3")
    discard b.commitTransaction()
    check b.getLine(0) == "test 1 2 3"

    # Single undo should undo all changes in transaction
    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "test"

  test "transaction rollback reverts all changes":
    let b = newTextBuffer("test")
    discard b.beginTransaction("test-rollback")
    discard b.insertText(BufferPosition(line: 0, column: 4), " 1")
    discard b.insertText(BufferPosition(line: 0, column: 6), " 2")
    check b.getLine(0) == "test 1 2"

    let r = b.rollbackTransaction()
    check r.isOk
    check b.getLine(0) == "test"

    # No undo entry should be created
    let undoResult = b.undo()
    check undoResult.isErr

  test "nested transaction fails":
    let b = newTextBuffer("test")
    discard b.beginTransaction("outer")
    let r = b.beginTransaction("inner")
    check r.isErr
    check r.error.contains("Transaction already in progress")

  test "commit without transaction fails":
    let b = newTextBuffer("test")
    let r = b.commitTransaction()
    check r.isErr
    check r.error.contains("No transaction in progress")

  test "rollback without transaction fails":
    let b = newTextBuffer("test")
    let r = b.rollbackTransaction()
    check r.isErr
    check r.error.contains("No transaction in progress")

suite "Buffer - withTransaction scope guard":
  test "normal completion commits and creates a single undo entry":
    let b = newTextBuffer("test")
    let r = withTransaction(b, "scoped commit"):
      discard b.insertText(BufferPosition(line: 0, column: 4), " 1")
      discard b.insertText(BufferPosition(line: 0, column: 6), " 2")
    check r.isOk
    check not b.inTransaction
    check b.getLine(0) == "test 1 2"

    let u = b.undo()
    check u.isOk
    check b.getLine(0) == "test"

  test "exception in body triggers rollback":
    let b = newTextBuffer("test")
    var raised = false
    try:
      discard withTransaction(b, "scoped rollback"):
        discard b.insertText(BufferPosition(line: 0, column: 4), " x")
        raise newException(ValueError, "boom")
    except ValueError:
      raised = true
    check raised
    check not b.inTransaction
    check b.getLine(0) == "test"
    check b.undo().isErr

  test "begin failure returns beginTransaction error, does not run body":
    let b = newTextBuffer("test")
    discard b.beginTransaction("outer")

    var bodyRan = false
    let r = withTransaction(b, "inner"):
      bodyRan = true
      discard b.insertText(BufferPosition(line: 0, column: 4), " y")
    check r.isErr
    check r.error.contains("Transaction already in progress")
    check not bodyRan
    check b.inTransaction

    discard b.rollbackTransaction()

  test "early return via helper proc rolls back":
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      let r = withTransaction(b, "early return"):
        discard b.insertText(BufferPosition(line: 0, column: 4), " z")
        return err("early")
      r

    let outcome = runIt(b)
    check outcome.isErr
    check outcome.error == "early"
    check not b.inTransaction
    check b.getLine(0) == "test"
    check b.undo().isErr

  test "cursorPos overload records the anchor for undo":
    let b = newTextBuffer("hello")
    let anchor = BufferPosition(line: 0, column: 2)
    let r = withTransaction(b, "with anchor", some(anchor)):
      discard b.insertText(BufferPosition(line: 0, column: 5), "!!")
    check r.isOk
    check b.getLine(0) == "hello!!"

    let u = b.undo()
    check u.isOk
    check u.value == anchor

  test "partial edit before a failed edit is rolled back (no partial commit)":
    # Class B regression: a successful deleteRange followed by a failed
    # insertText must not commit the partial state. The early return from the
    # enclosing proc triggers a rollback of every change made so far.
    let b = newTextBuffer("abc")

    proc runIt(b: TextBuffer): Result[(), string] =
      let r = withTransaction(b, "partial"):
        let delResult = b.deleteRange(
          BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 2)
        )
        if delResult.isErr:
          return err(delResult.error)
        # Line 5 does not exist, so this insert fails after the delete landed.
        let insResult = b.insertText(BufferPosition(line: 5, column: 0), "x")
        if insResult.isErr:
          return err(insResult.error)
      r

    let outcome = runIt(b)
    check outcome.isErr
    check not b.inTransaction
    check b.getLine(0) == "abc"
    check b.undo().isErr

  test "readOnly flip mid-transaction rolls back landed edits":
    # A buffer that becomes read-only after a landed edit rejects the next one;
    # the early return must roll the landed edit back as well.
    let b = newTextBuffer("abc")

    proc runIt(b: TextBuffer): Result[(), string] =
      let r = withTransaction(b, "flip"):
        let insResult = b.insertText(BufferPosition(line: 0, column: 3), "d")
        if insResult.isErr:
          return err(insResult.error)
        b.readOnly = true
        let delResult = b.deleteChar(BufferPosition(line: 0, column: 0))
        if delResult.isErr:
          return err(delResult.error)
      r

    let outcome = runIt(b)
    check outcome.isErr
    check not b.inTransaction
    check b.getLine(0) == "abc"
    # Clear readOnly so the undo check is not satisfied by the readOnly guard:
    # the rollback must have left nothing to undo.
    b.readOnly = false
    check b.undo().isErr

  test "rollback failure raises instead of being silently logged":
    # Regression: a failed rollback must surface as an exception (the buffer
    # can no longer be trusted) — not a log line the caller never sees. The
    # dedicated type lets blanket CatchableError handlers exclude it.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.insertText(BufferPosition(line: 0, column: 4), " x")
        discard b.rollbackTransaction()
        return err("boom")

    var caught = ""
    try:
      discard runIt(b)
    except TransactionRollbackError as e:
      caught = e.msg
    check "failed to roll back" in caught
    check not b.inTransaction
    check b.getLine(0) == "test"
    check b.undo().isErr

  test "rollback failure raise preserves the original exception message":
    # Regression: when a raise propagates through the failed rollback, the
    # replacement raise must keep the original cause so the log and status
    # message show why the edit failed, not only that the rollback failed.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.rollbackTransaction()
        raise newException(ValueError, "original boom")

    var caught = ""
    try:
      discard runIt(b)
    except TransactionRollbackError as e:
      caught = e.msg
    check "failed to roll back" in caught
    check "original boom" in caught
    check not b.inTransaction

  test "rollback failure raise is a ValueError (catches as its base type)":
    # The dedicated type must stay catchable as its documented base class so
    # existing handlers that already excluded ValueError keep working.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.rollbackTransaction()
        return err("boom")

    var caught = ""
    try:
      discard runIt(b)
    except ValueError as e:
      caught = e.msg
    check "failed to roll back" in caught

  test "rollback failure keeps an in-flight Defect fatal":
    # Regression: when a Defect is in flight and the rollback fails, the
    # finally must re-raise the Defect unchanged: demoting it to a catchable
    # TransactionRollbackError would let blanket handlers swallow a fatal
    # signal.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.rollbackTransaction()
        raise newException(IndexDefect, "boom")

    var caught: ref Defect = nil
    try:
      discard runIt(b)
    except IndexDefect as e:
      caught = e
    check caught != nil
    check caught.msg == "boom"
    check not b.inTransaction
    check b.getLine(0) == "test"

  test "rollback failure keeps an in-flight Defect fatal via withTransaction":
    # Same as above but routed through a catch-all handler that would swallow
    # a CatchableError: the Defect must still escape it.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.rollbackTransaction()
        raise newException(IndexDefect, "boom")

    var caught: ref Defect = nil
    try:
      try:
        discard runIt(b)
      except TransactionRollbackError:
        discard # must not be reached
      except CatchableError:
        discard # must not be reached
    except Defect as e:
      caught = e
    check caught != nil
    check caught.msg == "boom"
    check not b.inTransaction

  test "rollback failure on partial undo failure raises (real failure mode)":
    # Unlike the tests above (which break the rollback by ending the
    # transaction in the body), this exercises the real failure mode: an
    # inner undoChange fails partway through the rollback, leaving the
    # buffer partially reverted and raising TransactionRollbackError.
    let b = newTextBuffer("test")

    proc runIt(b: TextBuffer): Result[(), string] =
      withTransaction(b, "broken rollback"):
        discard b.insertText(BufferPosition(line: 0, column: 4), " x")
        # Hand-craft a change undoChange cannot apply (out-of-range line) and
        # clear the pending snapshot to force the per-change undo path.
        b.currentTransaction.get.changes.add(
          BufferChange(
            startSeq: b.changeSeq,
            endSeq: b.changeSeq + 1,
            kind: ckInsertLine,
            insertLineIdx: 999,
            insertLineText: "x",
          )
        )
        b.pendingSnapshot = none(PieceTableSnapshot)
        return err("boom")

    var caught = ""
    try:
      discard runIt(b)
    except TransactionRollbackError as e:
      caught = e.msg
    check "failed to roll back" in caught
    check "Failed to undo change" in caught
    check not b.inTransaction

suite "Buffer - what the highlight parses again":
  # `settled` is how far the parse stands, two rows above the topmost write,
  # and `reuse` the rows it may meet again, from the last write on.
  for backend in [GapBuffer, SqrtDecomp, Rope, PieceTable]:
    proc parsed(lines: int): TextBuffer =
      result = newTextBuffer(newSeqWith(lines, "int a;").join("\n"), backend = backend)
      result.setSyntaxLanguage(SourceLanguage.langC)
      result.highlightNeedsUpdate = true
      result.updateHighlight()
      doAssert result.incrementalHighlight.settled == lines

    template left(b: TextBuffer): untyped =
      (b.incrementalHighlight.settled, b.incrementalHighlight.reuse)

    proc write(b: TextBuffer, line: int) =
      doAssert b.insertText(BufferPosition(line: line, column: 0), "x").isOk

    test $backend & ": from the topmost to the last of the edits":
      let b = parsed(20)
      b.write(12)
      check b.highlightNeedsUpdate
      check b.left == (10, 12 .. 19)
      b.write(5)
      b.write(15)
      check b.left == (3, 15 .. 19)

    test $backend & ": an edit after an update is on its own":
      let b = parsed(20)
      b.write(5)
      b.updateHighlight()
      check not b.highlightLeft
      b.write(12)
      check b.left == (10, 12 .. 19)

    test $backend & ": a transaction counts each of its edits":
      let b = parsed(20)
      discard b.beginTransaction("edits")
      b.write(12)
      b.write(5)
      discard b.commitTransaction()
      check b.left == (3, 12 .. 19)

    test $backend & ": an empty transaction writes nothing":
      let b = parsed(20)
      discard b.beginTransaction("empty")
      discard b.commitTransaction()
      check not b.highlightNeedsUpdate
      check not b.highlightLeft

    test $backend & ": undo, redo and rollback reach the rows they change":
      let b = parsed(20)
      discard b.beginTransaction("edits")
      b.write(12)
      b.write(5)
      discard b.commitTransaction()
      b.updateHighlight()
      check b.undo().isOk
      check b.highlightNeedsUpdate
      check b.left == (3, 12 .. 19)
      b.updateHighlight()
      check b.redo().isOk
      check b.left == (3, 12 .. 19)
      b.updateHighlight()
      discard b.beginTransaction("edits")
      b.write(9)
      discard b.rollbackTransaction()
      check b.left == (7, 9 .. 19)

    test $backend & ": rows that moved are met where they went":
      let b = parsed(1000)
      var parsed = 0
      template catchUp(): int =
        check not b.updateHighlight(0, parsed)
        check b.incrementalHighlight.lineStates.len == b.len
        parsed

      check b.insertText(BufferPosition(line: 5, column: 0), "x\ny\n").isOk
      check catchUp() == 100
      check b.deleteLine(5).isOk
      check catchUp() == 100
      check b.deleteRange(
        BufferPosition(line: 5, column: 0), BufferPosition(line: 25, column: 2)
      ).isOk
      check catchUp() == 100
      check b.replaceLines(5, 3, newSeqWith(9, "int b;")).isOk
      check catchUp() == 100
      check b.replaceLines(5, 9, ["int c;"]).isOk
      check catchUp() == 100
      check b.undo(5).isOk
      check catchUp() == 100
      check b.len == 1000
      check b.redo(5).isOk
      check catchUp() == 100

    test $backend & ": many lines added or removed cost no others":
      let b = parsed(2000)
      var parsed = 0
      template catchUp(): int =
        check not b.updateHighlight(0, parsed)
        check b.incrementalHighlight.settled == b.len
        check b.incrementalHighlight.lineStates.len == b.len
        parsed

      # The lines added, from two rows above them on, in chunks of 100.
      check b.replaceLines(10, 0, newSeqWith(500, "int b;")).isOk
      check catchUp() == 600
      check b.undo().isOk
      check catchUp() == 100
      check b.redo().isOk
      check catchUp() == 600
      check b.deleteRange(
        BufferPosition(line: 10, column: 0), BufferPosition(line: 509, column: 6)
      ).isOk
      check catchUp() == 100
      check b.replaceLines(0, 300, []).isOk
      check catchUp() == 100
      check b.deleteLine(0).isOk
      check catchUp() == 100

    test $backend & ": what moved counts from each of the edits":
      let b = parsed(20)
      check b.insertText(BufferPosition(line: 5, column: 0), "x\n").isOk
      check b.deleteLine(15).isOk
      check b.len == 20
      var parsed = 0
      check not b.updateHighlight(1, parsed)
      check b.deleteLine(19).isOk
      check not b.updateHighlight(0, parsed)
      check b.incrementalHighlight.lineStates.len == 19

    test $backend & ": any edits leave the states a parse of the text makes":
      const
        Lines = ["int a;", "/* x", "*/ int b;", "/* c */", "", "s = \"x\\"]
        Budgets = [1, 60, 150, 0]
      for seed in 1 .. 60:
        var rng = initRand(seed)
        proc some(count: int): seq[string] =
          newSeqWith(
            count,
            Lines[
              if rng.rand(5) > 0:
                0
              else:
                rng.rand(Lines.high)
            ],
          )

        let b = newTextBuffer(some(rng.rand(400) + 1).join("\n"), backend = backend)
        b.setSyntaxLanguage(SourceLanguage.langC)

        proc edit() =
          let
            line = rng.rand(b.len - 1)
            last = min(b.len - 1, line + rng.rand(if rng.rand(3) == 0: 150 else: 3))
            start = BufferPosition(line: line, column: 0)
          case rng.rand(6)
          of 0, 1:
            discard b.insertText(start, some(1 + rng.rand(4)).join("\n"))
          of 2:
            discard b.deleteLine(line)
          of 3:
            discard b.deleteRange(start, BufferPosition(line: last, column: 1))
          of 4:
            discard b.replaceLines(line, last - line, some(rng.rand(5)))
          of 5:
            discard b.deleteLines(line, last)
          else:
            discard b.joinLines(line)

        for step in 0 ..< 12:
          case rng.rand(5)
          of 0:
            discard b.undo(1 + rng.rand(2))
          of 1:
            discard b.redo(1 + rng.rand(2))
          of 2:
            discard b.beginTransaction("edits")
            for _ in 0 .. rng.rand(3):
              edit()
            if rng.rand(1) == 0:
              discard b.rollbackTransaction()
            else:
              discard b.commitTransaction()
          else:
            edit()

          var parsed = 0
          discard b.advanceHighlight(Budgets[rng.rand(Budgets.high)])
          if step mod 4 == 3:
            while b.highlightNeedsUpdate or b.highlightLeft:
              discard b.updateHighlight(0, parsed)
              discard b.continueHighlight(0, parsed)
          let
            cache = b.incrementalHighlight
            text = toSeq(0 ..< b.len).mapIt(b.getLine(it))
            want = initHighlightIncremental(
              text, 0, text.high, TokenizerState(), @[], SourceLanguage.langC
            ).lineStates
          if step mod 4 == 3:
            check cache.settled == b.len
            check cache.lineStates.len == b.len
          for row in 0 ..< cache.settled:
            # A longer read knows only past a token what it left open, and an
            # end of input between tokens says nothing.
            let
              have = cache.lineStates[row]
              between = {gtEof, gtNone}
              same =
                have.lang == want[row].lang and (
                  have.state == want[row].state or
                  (have.state in between and want[row].state in between)
                )
            if not want[row].inexact and not have.inexact and not same:
              checkpoint "seed " & $seed & ", step " & $step & ", row " & $row
              fail()
              break

suite "Buffer - Modified Flag":
  test "isModified returns false for new buffer":
    let b = newTextBuffer("test")
    check not b.isModified

  test "isModified returns true after change":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    check b.isModified

  test "isModified returns false after undo to saved state":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    discard b.undo()
    check not b.isModified

  test "isModified with transaction":
    let b = newTextBuffer("test")
    discard b.beginTransaction("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    discard b.commitTransaction()
    check b.isModified

  test "isModified during transaction":
    let b = newTextBuffer("test")
    check not b.isModified

    discard b.beginTransaction("test")
    check not b.isModified # Still not modified before any changes

    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    check b.isModified # Should be modified immediately

    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    check b.isModified # Still modified

    discard b.commitTransaction()
    check b.isModified # Still modified after commit

  test "isModified after transaction rollback":
    let b = newTextBuffer("test")
    check not b.isModified

    discard b.beginTransaction("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    check b.isModified # Modified during transaction

    discard b.rollbackTransaction()
    check not b.isModified # Should be unmodified after rollback
    check b.getLine(0) == "test" # Content should be restored

  test "isModified with nested edits and rollback":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " 1")
    check b.isModified
    let seq1 = b.changeSeq

    discard b.beginTransaction("test")
    discard b.insertText(BufferPosition(line: 0, column: 6), " 2")
    discard b.insertText(BufferPosition(line: 0, column: 8), " 3")
    check b.changeSeq == seq1 + 2 # Two changes in transaction

    discard b.rollbackTransaction()
    check b.changeSeq == seq1 # Should be restored to seq1
    check b.isModified # Still modified (original " 1" is still there)
    check b.getLine(0) == "test 1" # Only original change remains

  test "isModified false after undo of multi-change transaction":
    # Regression: changeSeq is inc'd per inner change in pushUndoChange but
    # undo() used to dec only once, leaving isModified true after a single undo
    # of a multi-change transaction. Now BufferChange.startSeq is restored.
    let b = newTextBuffer("test")
    check not b.isModified

    discard b.beginTransaction("multi")
    discard b.insertText(BufferPosition(line: 0, column: 4), "a")
    discard b.insertText(BufferPosition(line: 0, column: 5), "b")
    discard b.insertText(BufferPosition(line: 0, column: 6), "c")
    discard b.insertText(BufferPosition(line: 0, column: 7), "d")
    discard b.insertText(BufferPosition(line: 0, column: 8), "e")
    discard b.commitTransaction()
    check b.getLine(0) == "testabcde"
    check b.isModified

    let r = b.undo()
    check r.isOk
    check b.getLine(0) == "test"
    check b.changeSeq == 0
    check not b.isModified

  test "isModified true after redo of multi-change transaction":
    let b = newTextBuffer("test")
    discard b.beginTransaction("multi")
    discard b.insertText(BufferPosition(line: 0, column: 4), "a")
    discard b.insertText(BufferPosition(line: 0, column: 5), "b")
    discard b.commitTransaction()
    discard b.undo()
    check not b.isModified

    let r = b.redo()
    check r.isOk
    check b.getLine(0) == "testab"
    check b.isModified

  test "changeSeq restored exactly across undo/redo cycle":
    let b = newTextBuffer("test")
    discard b.beginTransaction("multi")
    discard b.insertText(BufferPosition(line: 0, column: 4), "a")
    discard b.insertText(BufferPosition(line: 0, column: 5), "b")
    discard b.insertText(BufferPosition(line: 0, column: 6), "c")
    discard b.commitTransaction()
    let postCommitSeq = b.changeSeq

    discard b.undo()
    check b.changeSeq == 0
    discard b.redo()
    check b.changeSeq == postCommitSeq

  test "isModified false after undo of multi-change transaction (PieceTable)":
    setConfiguredBackend(PieceTable)
    defer:
      setConfiguredBackend(GapBuffer)
    let b = newTextBuffer("test")
    discard b.beginTransaction("multi")
    discard b.insertText(BufferPosition(line: 0, column: 4), "a")
    discard b.insertText(BufferPosition(line: 0, column: 5), "b")
    discard b.insertText(BufferPosition(line: 0, column: 6), "c")
    discard b.commitTransaction()
    check b.isModified

    discard b.undo()
    check b.getLine(0) == "test"
    check b.changeSeq == 0
    check not b.isModified

  test "isModified after save -> undo -> different edit (changeSeq collision)":
    # Regression: undo restores changeSeq, so a subsequent different edit can
    # re-hit the saved value and mask a dirty buffer (silent loss on :q).
    let b = newTextBuffer("")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    discard b.insertText(BufferPosition(line: 0, column: 2), "C")
    check b.getLine(0) == "ABC"
    b.markSaved()
    check not b.isModified

    discard b.undo()
    check b.getLine(0) == "AB"
    check b.isModified

    discard b.insertText(BufferPosition(line: 0, column: 2), "D")
    check b.getLine(0) == "ABD"
    check b.isModified

  test "isModified restored to false after undo/redo lands on saved state":
    let b = newTextBuffer("")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    b.markSaved()
    check not b.isModified

    discard b.undo()
    check b.isModified

    discard b.redo()
    check b.getLine(0) == "AB"
    check not b.isModified

  test "isModified after save -> undo -> different edit (PieceTable)":
    setConfiguredBackend(PieceTable)
    defer:
      setConfiguredBackend(GapBuffer)
    let b = newTextBuffer("")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    discard b.insertText(BufferPosition(line: 0, column: 2), "C")
    b.markSaved()
    check not b.isModified

    discard b.undo()
    check b.isModified

    discard b.insertText(BufferPosition(line: 0, column: 2), "D")
    check b.getLine(0) == "ABD"
    check b.isModified

suite "Buffer - Cursor Position Suggestion":
  test "undo returns suggested cursor position":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " line")

    let r = b.undo()
    check r.isOk
    check r.value.line == 0
    check r.value.column == 4

  test "redo returns suggested cursor position":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), "!")
    discard b.undo()

    let r = b.redo()
    check r.isOk
    check r.value.line == 0
    check r.value.column == 4

suite "Buffer - Redo with Newlines and Highlighting":
  test "redo insertText with newline updates buffer length":
    # Regression test for bug where redo did not handle newlines correctly
    let b = newTextBuffer("line1\nline2\nline3")
    check b.len == 3

    # Insert text with newline at line 1, column 0
    discard b.insertText(BufferPosition(line: 1, column: 0), "new\n")
    check b.len == 4
    check b.getLine(0) == "line1"
    check b.getLine(1) == "new"
    check b.getLine(2) == "line2"
    check b.getLine(3) == "line3"

    # Undo the insertion
    discard b.undo()
    check b.len == 3
    check b.getLine(0) == "line1"
    check b.getLine(1) == "line2"
    check b.getLine(2) == "line3"

    # Redo should correctly handle the newline and restore buffer to 4 lines
    let r = b.redo()
    check r.isOk
    check b.len == 4
    check b.getLine(0) == "line1"
    check b.getLine(1) == "new"
    check b.getLine(2) == "line2"
    check b.getLine(3) == "line3"

  test "redo insertText with multiple newlines":
    let b = newTextBuffer("first\nlast")
    check b.len == 2

    # Insert multiple lines at the end of first line
    discard b.insertText(BufferPosition(line: 0, column: 5), "\nmiddle1\nmiddle2")
    check b.len == 4
    check b.getLine(0) == "first"
    check b.getLine(1) == "middle1"
    check b.getLine(2) == "middle2"
    check b.getLine(3) == "last"

    # Undo
    discard b.undo()
    check b.len == 2
    check b.getLine(0) == "first"
    check b.getLine(1) == "last"

    # Redo should restore all 4 lines
    let r = b.redo()
    check r.isOk
    check b.len == 4
    check b.getLine(0) == "first"
    check b.getLine(1) == "middle1"
    check b.getLine(2) == "middle2"
    check b.getLine(3) == "last"

  test "redo with highlighting maintains consistency":
    # Regression test: ensure buffer length and highlight segments stay in sync
    let b = newTextBuffer("func test() {")
    b.language = SourceLanguage.langNim
    check b.len == 1

    # Insert newline to create second line
    discard b.insertText(BufferPosition(line: 0, column: 13), "\n  return")
    check b.len == 2
    check b.getLine(0) == "func test() {"
    check b.getLine(1) == "  return"

    # Update highlighting to ensure it's initialized
    b.updateHighlight()

    # Undo the insertion
    discard b.undo()
    check b.len == 1
    check b.getLine(0) == "func test() {"

    # Update highlighting after undo
    b.updateHighlight()

    # Redo should maintain buffer and highlight consistency
    let r = b.redo()
    check r.isOk
    check b.len == 2
    check b.getLine(0) == "func test() {"
    check b.getLine(1) == "  return"

    # Update highlighting after redo - should not crash
    b.updateHighlight()

  test "multiple redo with newlines":
    let b = newTextBuffer("start")

    # Make multiple insertions with newlines
    discard b.insertText(BufferPosition(line: 0, column: 5), "\nline1")
    discard b.insertText(BufferPosition(line: 1, column: 5), "\nline2")
    discard b.insertText(BufferPosition(line: 2, column: 5), "\nline3")
    check b.len == 4

    # Undo all
    discard b.undo(3)
    check b.len == 1
    check b.getLine(0) == "start"

    # Redo all
    let r = b.redo(3)
    check r.isOk
    check b.len == 4
    check b.getLine(0) == "start"
    check b.getLine(1) == "line1"
    check b.getLine(2) == "line2"
    check b.getLine(3) == "line3"

suite "Buffer - Undo/Redo Edge Cases":
  test "undo/redo with empty buffer":
    let b = newTextBuffer("")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    check b.getLine(0) == "A"

    discard b.undo()
    check b.getLine(0) == ""

    discard b.redo()
    check b.getLine(0) == "A"

  test "insert at invalid line returns error":
    let b = newTextBuffer("Line1")
    let r = b.insertText(BufferPosition(line: 10, column: 0), "Text")
    check r.isErr
    # No undo entry should be recorded for failed operation
    check b.undo().isErr

  test "delete at invalid position":
    let b = newTextBuffer("Test")
    discard b.deleteChar(BufferPosition(line: 10, column: 0))
    # No change was made, so undo should fail
    check b.undo().isErr

  test "undo/redo with very long text":
    let b = newTextBuffer("Start")
    var longText = ""
    for i in 0 ..< 1000:
      longText.add('X')

    discard b.insertText(BufferPosition(line: 0, column: 5), longText)
    check b.getLine(0).len == 1005

    discard b.undo()
    check b.getLine(0) == "Start"

    discard b.redo()
    check b.getLine(0).len == 1005

  test "undo/redo with complex emoji sequence":
    let b = newTextBuffer("Test")
    # Family emoji with ZWJ (zero-width joiner)
    discard
      b.insertText(BufferPosition(line: 0, column: 4), "👨‍👩‍👧‍👦")

    discard b.undo()
    check b.getLine(0) == "Test"

    discard b.redo()
    check b.getLine(0) == "Test👨‍👩‍👧‍👦"

  test "undo count of 0 does nothing":
    let b = newTextBuffer("Hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), " World")
    check b.getLine(0) == "Hello World"

    let r = b.undo(0)
    check r.isOk
    check b.getLine(0) == "Hello World"

  test "undo count larger than stack size":
    let b = newTextBuffer("A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    discard b.insertText(BufferPosition(line: 0, column: 2), "C")
    check b.getLine(0) == "ABC"

    # Try to undo 10 times (only 2 changes exist)
    let r = b.undo(10)
    check r.isOk
    check b.getLine(0) == "A"

  test "redo count larger than stack size":
    let b = newTextBuffer("A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    discard b.undo()
    check b.getLine(0) == "A"

    # Try to redo 10 times (only 1 change in redo stack)
    let r = b.redo(10)
    check r.isOk
    check b.getLine(0) == "AB"

  test "interleaved undo/redo clears redo stack on new change":
    let b = newTextBuffer("A")
    discard b.insertText(BufferPosition(line: 0, column: 1), "B")
    check b.getLine(0) == "AB"

    discard b.undo()
    check b.getLine(0) == "A"

    # Make a new change - this clears the redo stack
    discard b.insertText(BufferPosition(line: 0, column: 1), "C")
    check b.getLine(0) == "AC"

    # Redo should now fail
    check b.redo().isErr

suite "Buffer - Cursor Position Details":
  test "undo multiple changes returns last undo position":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " one")
    discard b.insertText(BufferPosition(line: 0, column: 8), " two")
    discard b.insertText(BufferPosition(line: 0, column: 12), " three")
    check b.getLine(0) == "test one two three"

    # Undo 2 changes - should return position of last (2nd) undo
    let r = b.undo(2)
    check r.isOk
    check r.value.line == 0
    check r.value.column == 8 # Position of " two" insertion

  test "redo multiple changes returns last redo position":
    let b = newTextBuffer("test")
    discard b.insertText(BufferPosition(line: 0, column: 4), " one")
    discard b.insertText(BufferPosition(line: 0, column: 8), " two")
    discard b.undo(2)
    check b.getLine(0) == "test"

    # Redo 2 changes - should return position of last (2nd) redo
    let r = b.redo(2)
    check r.isOk
    check r.value.line == 0
    check r.value.column == 8 # Position of " two" insertion

  test "undo delete returns deletion position":
    let b = newTextBuffer("hello world")
    discard b.deleteRange(
      BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 10)
    )
    check b.getLine(0) == "hello"

    let r = b.undo()
    check r.isOk
    check r.value.line == 0
    check r.value.column == 5 # Start of deleted range

  test "undo line deletion returns line position":
    let b = newTextBuffer("line1\nline2\nline3")
    discard b.deleteLine(1)
    check b.len == 2

    let r = b.undo()
    check r.isOk
    check r.value.line == 1
    check r.value.column == 0

  test "undo transaction returns first change position":
    let b = newTextBuffer("test")
    discard b.beginTransaction("multi")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 5), "B")
    discard b.commitTransaction()

    let r = b.undo()
    check r.isOk
    # Returns position of first change in transaction
    check r.value.line == 0
    check r.value.column == 0

  test "undo transaction with cursorPos returns saved cursor position":
    let b = newTextBuffer("hello world")
    let savedCursor = BufferPosition(line: 0, column: 3)
    discard b.beginTransaction("with cursor", cursorPos = some(savedCursor))
    # Insert at end of line (simulating 'o' command behavior)
    discard b.insertText(BufferPosition(line: 0, column: 11), "\n")
    discard b.commitTransaction()

    check b.len == 2

    let r = b.undo()
    check r.isOk
    check b.len == 1
    # Should return saved cursor position, not the insertion point (end of line)
    check r.value.line == 0
    check r.value.column == 3

  test "undo transaction without cursorPos falls back to first change":
    let b = newTextBuffer("hello")
    discard b.beginTransaction("no cursor")
    discard b.insertText(BufferPosition(line: 0, column: 2), "X")
    discard b.commitTransaction()

    let r = b.undo()
    check r.isOk
    # Falls back to first change position
    check r.value.line == 0
    check r.value.column == 2

  test "redo transaction with cursorPos returns saved cursor position":
    let b = newTextBuffer("hello world")
    let savedCursor = BufferPosition(line: 0, column: 5)
    discard b.beginTransaction("with cursor", cursorPos = some(savedCursor))
    discard b.insertText(BufferPosition(line: 0, column: 11), "!")
    discard b.commitTransaction()

    discard b.undo()
    let r = b.redo()
    check r.isOk
    # Redo should also use the saved cursor position
    check r.value.line == 0
    check r.value.column == 5

  test "undo transaction with cursorPos clamps to valid range after line deletion":
    let b = newTextBuffer("line1\nline2\nline3")
    # Save cursor on line 2, but the undo will remove lines
    let savedCursor = BufferPosition(line: 2, column: 3)
    discard b.beginTransaction("delete lines", cursorPos = some(savedCursor))
    discard b.deleteLine(2)
    discard b.deleteLine(1)
    discard b.commitTransaction()
    check b.len == 1

    # Undo restores lines
    let r = b.undo()
    check r.isOk
    check b.len == 3
    # cursorPos is returned as-is (clamping is done by the handler)
    check r.value.line == 2
    check r.value.column == 3

  test "undo multiple transactions returns each transaction cursorPos":
    let b = newTextBuffer("hello")
    # First transaction with cursorPos
    discard
      b.beginTransaction("tx1", cursorPos = some(BufferPosition(line: 0, column: 1)))
    discard b.insertText(BufferPosition(line: 0, column: 5), " world")
    discard b.commitTransaction()
    # Second transaction with cursorPos
    discard
      b.beginTransaction("tx2", cursorPos = some(BufferPosition(line: 0, column: 3)))
    discard b.insertText(BufferPosition(line: 0, column: 11), "!")
    discard b.commitTransaction()

    # Undo second transaction
    let r1 = b.undo()
    check r1.isOk
    check r1.value.column == 3

    # Undo first transaction
    let r2 = b.undo()
    check r2.isOk
    check r2.value.column == 1

  test "empty transaction with cursorPos does not push to undo stack":
    let b = newTextBuffer("hello")
    discard
      b.beginTransaction("empty", cursorPos = some(BufferPosition(line: 0, column: 2)))
    # No changes made
    discard b.commitTransaction()

    let r = b.undo()
    check r.isErr # Nothing to undo

  test "changeList records change position not cursorPos for transaction":
    let b = newTextBuffer("hello world")
    let savedCursor = BufferPosition(line: 0, column: 2)
    discard b.beginTransaction("with cursor", cursorPos = some(savedCursor))
    discard b.insertText(BufferPosition(line: 0, column: 11), "!")
    discard b.commitTransaction()

    # changeList should record the actual change position, not the saved cursor
    check b.changeList.len == 1
    check b.changeList[0].column == 11 # insert position, not savedCursor.column

suite "Buffer - joinLines Undo/Redo":
  test "undo joinLines":
    let b = newTextBuffer("line1\nline2\nline3")
    check b.len == 3

    discard b.joinLines(0)
    check b.len == 2
    check b.getLine(0) == "line1 line2"

    let r = b.undo()
    check r.isOk
    check b.len == 3
    check b.getLine(0) == "line1"
    check b.getLine(1) == "line2"

  test "redo joinLines":
    let b = newTextBuffer("line1\nline2")
    discard b.joinLines(0)
    discard b.undo()
    check b.len == 2

    let r = b.redo()
    check r.isOk
    check b.len == 1
    check b.getLine(0) == "line1 line2"

  test "joinLines at last line does nothing":
    let b = newTextBuffer("only line")
    let r = b.joinLines(0)
    check r.isErr
    # No undo entry should be created
    check b.undo().isErr

suite "Buffer - Change List":
  test "changeList is empty on new buffer":
    let b = newTextBuffer("hello")
    check b.changeList.len == 0

  test "insertText records position in changeList":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    check b.changeList.len == 1
    check b.changeList[0].line == 0
    check b.changeList[0].column == 5

  test "changes on other lines grow changeList":
    let b = newTextBuffer("a\nb\nc")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 1, column: 0), "B")
    discard b.insertText(BufferPosition(line: 2, column: 0), "C")
    check b.changeList.len == 3
    check b.changeListPos == 3

  test "changes near each other on one line move one position, as Vim":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 3), "B")
    discard b.insertText(BufferPosition(line: 0, column: 6), "C")
    check b.changeList == @[BufferPosition(line: 0, column: 6)]
    check b.changeListPos == 1

  test "a change far along the newest position's line adds one, as Vim":
    let b = newTextBuffer("x".repeat(100))
    discard b.insertText(BufferPosition(line: 0, column: 0), "a")
    discard b.insertText(BufferPosition(line: 0, column: 90), "b")
    check b.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 90)]

  test "deleteLine records position in changeList":
    let b = newTextBuffer("a\nb\nc")
    discard b.insertText(BufferPosition(line: 0, column: 0), "x")
    let initialLen = b.changeList.len
    discard b.deleteLine(2)
    check b.changeList.len == initialLen + 1
    check b.changeList[^1].line == 2

  test "transaction records single entry in changeList":
    let b = newTextBuffer("hello world")
    discard b.beginTransaction("test")
    discard b.insertText(BufferPosition(line: 0, column: 0), "A")
    discard b.insertText(BufferPosition(line: 0, column: 2), "B")
    discard b.commitTransaction()
    # Transaction should add one entry (not one per sub-change)
    check b.changeList.len == 1
    check b.changeList[0].line == 0
    check b.changeList[0].column == 0

  test "undo moves the newest position to the undone change, as Vim":
    let b = newTextBuffer("hello\nworld")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    discard b.insertText(BufferPosition(line: 1, column: 2), "?")
    discard b.undo()
    check b.changeList ==
      @[BufferPosition(line: 0, column: 5), BufferPosition(line: 1, column: 0)]
    discard b.undo()
    check b.changeList ==
      @[BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 0)]
    check b.changeListPos == 2

  test "redo moves the newest position to the redone change, as Vim":
    let b = newTextBuffer("hello\nworld")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    discard b.insertText(BufferPosition(line: 1, column: 2), "?")
    discard b.undo()
    discard b.undo()
    discard b.redo()
    check b.changeList ==
      @[BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 0)]
    discard b.redo()
    check b.changeList ==
      @[BufferPosition(line: 0, column: 5), BufferPosition(line: 1, column: 0)]

  test "undo with a count moves the newest position to the oldest undone":
    let b = newTextBuffer("hello\nworld")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    discard b.insertText(BufferPosition(line: 1, column: 2), "?")
    discard b.undo(2)
    check b.changeList ==
      @[BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 0)]

  test "undo puts the first position on an empty changelist":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    b.changeList = @[]
    b.changeListPos = 0
    discard b.undo()
    check b.changeList == @[BufferPosition(line: 0, column: 0)]
    check b.changeListPos == 1

  test "a failed redo leaves the changelist alone":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    b.changeListPos = 0
    check b.redo().isErr
    check b.changeList == @[BufferPosition(line: 0, column: 5)]
    check b.changeListPos == 0

  test "changeList limited to 100 entries":
    let b = newTextBuffer(newSeq[string](111).join("\n"))
    for i in 0 ..< 110:
      discard b.insertText(BufferPosition(line: i, column: 0), "x")
    check b.changeList.len == 100
    check b.changeList[0] == BufferPosition(line: 10, column: 0)
    check b.changeListPos == 100

  test "change and undo on one line keep one position, as Vim":
    let b = newTextBuffer("hello")
    for _ in 0 ..< 4:
      discard b.insertText(BufferPosition(line: 0, column: 1), "x")
      discard b.undo()
    check b.changeList == @[BufferPosition(line: 0, column: 0)]

  test "a new edit after undo adds to what the undo left":
    let b = newTextBuffer("a\nb\nc\nd")
    discard b.insertText(BufferPosition(line: 0, column: 0), "a")
    discard b.insertText(BufferPosition(line: 1, column: 0), "b")
    discard b.insertText(BufferPosition(line: 2, column: 0), "c")
    discard b.undo()
    discard b.undo()
    check b.changeList.len == 3

    discard b.insertText(BufferPosition(line: 3, column: 0), "z")
    check b.changeList.len == 4
    check b.changeListPos == 4

suite "Buffer - Change List after undo and redo":
  # As Vim's u_undoredo: the row of the entry it meets last, column 0.
  for backend in [GapBuffer, PieceTable]:
    test $backend & ": undo takes the first edit's row, redo the last's":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc\nd\ne")
      check b.beginTransaction("s").isOk
      for line in [0, 2, 4]:
        check b.insertText(BufferPosition(line: line, column: 1), "X").isOk
      check b.commitTransaction().isOk
      check b.undo().isOk
      check b.changeList == @[BufferPosition(line: 0, column: 0)]
      check b.redo().isOk
      check b.changeList == @[BufferPosition(line: 4, column: 0)]

  test "undoing a change kept off the changelist adds its row, as Vim":
    # As Vim's b_new_change, which a `:keepjumps` change leaves set.
    let b = newTextBuffer("a\nb\nc\nd\ne")
    check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    b.withKeptChangeList:
      check b.insertText(BufferPosition(line: 4, column: 0), "y").isOk
    check b.undo().isOk
    check b.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 4, column: 0)]
    check b.changeListPos == 2
    # That undo added a position, so the next one moves it.
    check b.undo().isOk
    check b.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)]

  test "undoing a kept change on the newest position's line moves it":
    let b = newTextBuffer("abcdef")
    check b.insertText(BufferPosition(line: 0, column: 3), "x").isOk
    b.withKeptChangeList:
      check b.insertText(BufferPosition(line: 0, column: 0), "y").isOk
    check b.undo().isOk
    check b.changeList == @[BufferPosition(line: 0, column: 0)]

  test "undoing a kept change far along the newest position's line adds one":
    let b = newTextBuffer("x".repeat(100))
    check b.insertText(BufferPosition(line: 0, column: 90), "x").isOk
    b.withKeptChangeList:
      check b.insertText(BufferPosition(line: 0, column: 0), "y").isOk
    check b.undo().isOk
    check b.changeList ==
      @[BufferPosition(line: 0, column: 90), BufferPosition(line: 0, column: 0)]

  test "undoing two kept changes at once adds one position, the older's":
    let b = newTextBuffer("a\nb\nc\nd\ne")
    check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    b.withKeptChangeList:
      check b.insertText(BufferPosition(line: 2, column: 0), "y").isOk
      check b.insertText(BufferPosition(line: 4, column: 0), "z").isOk
    check b.undo(2).isOk
    check b.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]

  test "a kept change in a block that has its position leaves it the block's":
    let b = newTextBuffer("a\nb\nc")
    b.withChangeListBlock:
      check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
      b.withKeptChangeList:
        check b.insertText(BufferPosition(line: 2, column: 0), "y").isOk
    check not b.changeListNewChange

  for backend in [GapBuffer, PieceTable]:
    test $backend & ": undoing an opened line takes the new line's row, as Vim":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      check b.insertText(BufferPosition(line: 0, column: 1), "\nx", openLine = olBelow).isOk
      check b.undo().isOk
      check b.changeList == @[BufferPosition(line: 1, column: 0)]
      check b.redo().isOk
      check b.changeList == @[BufferPosition(line: 1, column: 0)]

  test "an undo kept off the changelist leaves it alone, as :keepjumps":
    let b = newTextBuffer("a\nb")
    check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    check b.insertText(BufferPosition(line: 1, column: 0), "y").isOk
    b.withKeptChangeList:
      check b.undo().isOk
    check b.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 1, column: 0)]

  test "an undo whose oldest entry edits nothing takes the row of the one before":
    let b = newTextBuffer("a\nb")
    check b.insertText(BufferPosition(line: 1, column: 1), "X").isOk
    b.undoStack.addFirst(BufferChange(kind: ckTransaction))
    check b.undo(2).isOk
    check b.changeList == @[BufferPosition(line: 1, column: 0)]

suite "Buffer - Pending Snapshot Cleanup":
  test "failed insertText does not leak pending modifiedLines snapshot":
    # If the snapshot is not discarded on failure, the next successful edit
    # attaches an outdated pre-mutation snapshot, and undo restores stale state.
    let b = newTextBuffer("hello")
    let badPos = BufferPosition(line: 99, column: 0)
    let bad = b.insertText(badPos, "x")
    check bad.isErr

    let good = b.insertText(BufferPosition(line: 0, column: 5), "!")
    check good.isOk
    check b.getLine(0) == "hello!"

    let u = b.undo()
    check u.isOk
    check b.getLine(0) == "hello"
    check not b.isModified

  test "replaceLine out-of-bounds returns err and keeps undo healthy":
    let b = newTextBuffer("hello")
    let bad = b.replaceLine(99, "world")
    check bad.isErr

    let good = b.replaceLine(0, "world")
    check good.isOk
    check b.getLine(0) == "world"

    discard b.undo()
    check b.getLine(0) == "hello"
    check not b.isModified

  test "a multi-change transaction restores markers and modified lines on undo":
    # Only the first recorded change carries the pre-transaction side arrays;
    # undo walks the inner changes back to it, so the later ones need none.
    let b = newTextBuffer("aaa\nbbb\nccc\nddd")
    b.setLineMarker(2, GitChanged)

    check b.beginTransaction("rewrite").isOk
    check b.replaceLine(0, "AAA").isOk
    check b.replaceLine(1, "BBB").isOk
    check b.replaceLine(3, "DDD").isOk
    check b.commitTransaction().isOk
    check b.getLineMarker(2) == some(GitChanged)

    discard b.undo()
    check b.getLine(0) == "aaa"
    check b.getLine(1) == "bbb"
    check b.getLine(3) == "ddd"
    check b.getLineMarker(2) == some(GitChanged)
    check not b.isModified

  test "undo of a multi-change transaction moves the diagnostics it left back":
    let b = newTextBuffer("aaa\nbbb\nccc\nddd")
    b.setDiagnostics(
      dsrcSyntaxCheck,
      @[
        BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsError),
        BufferDiagnostic(startLine: 3, endLine: 3, severity: bdsWarning),
      ],
    )

    check b.beginTransaction("rewrite").isOk
    check b.deleteLine(1).isOk
    check b.insert(0, "new").isOk
    check b.commitTransaction().isOk
    check b.diagnosticMarker(1).isNone
    check b.diagnosticMarker(2).isNone
    check b.diagnosticMarker(3) == some(SyntaxWarning)

    discard b.undo()
    check b.diagnosticMarker(1).isNone
    check b.diagnosticMarker(3) == some(SyntaxWarning)

    discard b.redo()
    check b.diagnosticMarker(1).isNone
    check b.diagnosticMarker(2).isNone
    check b.diagnosticMarker(3) == some(SyntaxWarning)

  test "PieceTable: failed edit does not leak pendingSnapshot":
    setConfiguredBackend(PieceTable)
    defer:
      setConfiguredBackend(GapBuffer)
    let b = newTextBuffer("hello")
    let bad = b.insertText(BufferPosition(line: 42, column: 0), "x")
    check bad.isErr

    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    discard b.undo()
    check b.getLine(0) == "hello"
    check not b.isModified

  test "PieceTable: zero-change transaction does not leak pendingSnapshot":
    # Regression: an empty transaction captured a pending snapshot that commit
    # never discarded, so a later edit reused that stale base and undo restored
    # the old fold/marker state.
    setConfiguredBackend(PieceTable)
    defer:
      setConfiguredBackend(GapBuffer)
    let b = newTextBuffer("aaa\nbbb\nccc\nddd")

    # Empty transaction: captures a pending snapshot, makes no change, commits.
    check b.beginTransaction("noop").isOk
    check b.commitTransaction().isOk

    # Fold and marker state established AFTER the (now-leaked) snapshot.
    check b.foldState.addFold(1, 2)
    b.setLineMarker(0, GitChanged)

    # A real edit must capture the current fold/marker state, not the stale one.
    discard b.insertText(BufferPosition(line: 0, column: 3), "X")
    check b.getLine(0) == "aaaX"

    # Undo restores the pre-edit text; folds and markers must come back intact.
    discard b.undo()
    check b.getLine(0) == "aaa"
    check b.foldState.folds.len == 1
    check b.foldState.folds[0].startLine == 1
    check b.foldState.folds[0].endLine == 2
    check b.getLineMarker(0) == some(GitChanged)

suite "Buffer - Transaction Partial Failure Recovery":
  # These tests verify that the roll-forward / roll-back paths added in
  # undo.nim for ckTransaction actually restore the buffer to the pre-call
  # state when an inner undoChange/redoChange fails partway. We can't easily
  # trigger an inner failure through the public API, so we hand-craft a
  # ckTransaction undo entry whose inner changes are designed to make exactly
  # one undoChange/redoChange raise (out-of-range line index → backend
  # delete/insert raises → caught by the try/except in undoChange/redoChange).

  test "undo rolls forward inner changes when a partway undoChange fails":
    let b = newTextBuffer("Xabc")
    let baselineSeq = b.changeSeq
    let preLine = b.getLine(0)

    # undo() walks transactionChanges in reverse:
    #   inner[1] (valid)  → undoChange removes the leading "X" → succeeds
    #   inner[0] (bad)    → undoChange calls backendDeleteLine(999) → raises
    # Roll-forward path should redoChange inner[1] (re-insert "X").
    let txn = BufferChange(
      startSeq: baselineSeq,
      endSeq: baselineSeq + 2,
      kind: ckTransaction,
      transactionChanges: @[
        BufferChange(
          startSeq: baselineSeq,
          endSeq: baselineSeq + 1,
          kind: ckInsertLine,
          insertLineIdx: 999,
          insertLineText: "x",
        ),
        BufferChange(
          startSeq: baselineSeq + 1,
          endSeq: baselineSeq + 2,
          kind: ckInsertText,
          insertPos: BufferPosition(line: 0, column: 0),
          insertText: "X",
        ),
      ],
      transactionDescription: "test",
    )
    b.undoStack.addLast(txn)
    let stackLenBefore = b.undoStack.len

    let r = b.undo()
    check r.isErr
    # Roll-forward restored "X" — buffer content is back to pre-undo state.
    check b.getLine(0) == preLine
    # undo() restored the failed entry to the stack so future undo() works.
    check b.undoStack.len == stackLenBefore

  test "redo rolls back inner changes when a partway redoChange fails":
    let b = newTextBuffer("abc")
    let baselineSeq = b.changeSeq
    let preLine = b.getLine(0)

    # redo() walks transactionChanges forward:
    #   inner[0] (valid) → redoChange inserts "X" at (0,0) → succeeds
    #   inner[1] (bad)   → redoChange calls backendInsertLine at idx 999 → raises
    # Roll-back path should undoChange inner[0] (remove the "X" just added).
    let txn = BufferChange(
      startSeq: baselineSeq,
      endSeq: baselineSeq + 2,
      kind: ckTransaction,
      transactionChanges: @[
        BufferChange(
          startSeq: baselineSeq,
          endSeq: baselineSeq + 1,
          kind: ckInsertText,
          insertPos: BufferPosition(line: 0, column: 0),
          insertText: "X",
        ),
        BufferChange(
          startSeq: baselineSeq + 1,
          endSeq: baselineSeq + 2,
          kind: ckInsertLine,
          insertLineIdx: 999,
          insertLineText: "x",
        ),
      ],
      transactionDescription: "test",
    )
    b.redoStack.addLast(txn)
    let stackLenBefore = b.redoStack.len

    let r = b.redo()
    check r.isErr
    # Roll-back removed the "X" that inner[0] had inserted.
    check b.getLine(0) == preLine
    check b.redoStack.len == stackLenBefore

suite "Buffer - Batch Partial Failure Recovery (count>1)":
  # These tests exercise the roll-forward/roll-back path in undo(count)/redo(count)
  # itself (not the inner ckTransaction recovery). We hand-craft one "bad" stack
  # entry so exactly one iteration fails after some already succeeded, then
  # verify the buffer is back to the pre-call state and the stacks are intact.

  test "undo(count) rolls forward when a later iteration fails":
    let b = newTextBuffer("abc")
    # Legit change on top of the stack: insert " X" at end so undo removes it.
    discard b.insertText(BufferPosition(line: 0, column: 3), " X")
    check b.getLine(0) == "abc X"
    let seqBefore = b.changeSeq
    let listBefore = b.changeList
    let posBefore = b.changeListPos
    let preLine = b.getLine(0)
    let redoLenBefore = b.redoStack.len

    # Bad entry beneath it: undoChange calls backendDeleteLine(999) → raises.
    let bad = BufferChange(
      startSeq: b.changeSeq,
      endSeq: b.changeSeq,
      kind: ckInsertLine,
      insertLineIdx: 999,
      insertLineText: "x",
    )
    b.undoStack.addFirst(bad)
    let undoLenBefore = b.undoStack.len

    let r = b.undo(2)
    check r.isErr
    # Buffer content rolled forward to the pre-call state.
    check b.getLine(0) == preLine
    # Stacks unchanged; counters restored.
    check b.undoStack.len == undoLenBefore
    check b.redoStack.len == redoLenBefore
    check b.changeSeq == seqBefore
    check b.changeList == listBefore
    check b.changeListPos == posBefore
    # The retry actually retries: a plain undo() now succeeds and pops " X".
    let r2 = b.undo()
    check r2.isOk
    check b.getLine(0) == "abc"

  test "redo(count) rolls back when a later iteration fails":
    let b = newTextBuffer("abc")
    discard b.insertText(BufferPosition(line: 0, column: 3), " X")
    discard b.undo()
    check b.getLine(0) == "abc"
    check b.redoStack.len == 1
    let seqBefore = b.changeSeq
    let listBefore = b.changeList
    let posBefore = b.changeListPos
    let preLine = b.getLine(0)
    let undoLenBefore = b.undoStack.len

    # Bad entry beneath legit: popLast pops legit first (succeeds), then bad.
    let bad = BufferChange(
      startSeq: b.changeSeq,
      endSeq: b.changeSeq,
      kind: ckInsertLine,
      insertLineIdx: 999,
      insertLineText: "x",
    )
    b.redoStack.addFirst(bad)
    let redoLenBefore = b.redoStack.len

    let r = b.redo(2)
    check r.isErr
    check b.getLine(0) == preLine
    check b.redoStack.len == redoLenBefore
    check b.undoStack.len == undoLenBefore
    check b.changeSeq == seqBefore
    check b.changeList == listBefore
    check b.changeListPos == posBefore
    let r2 = b.redo()
    check r2.isOk
    check b.getLine(0) == "abc X"

  test "a failed undo(count) or redo(count) keeps the named marks":
    for backend in BufferBackend:
      let b = newTextBuffer("a\nb", backend = backend)
      let bad = BufferChange(kind: ckInsertLine, insertLineIdx: 999)
      check b.insertText(BufferPosition(line: 1), "x\n").isOk
      # Undo drops this one with its row; redo cannot tell where it was.
      b.namedMarks['c'] = some(BufferPosition(line: 1))
      b.undoStack.addFirst(bad)
      check b.undo(2).isErr
      check b.namedMarks['c'] == some(BufferPosition(line: 1))

      discard b.undoStack.popFirst()
      check b.undo().isOk
      check b.deleteLine(0).isOk
      check b.undo().isOk
      b.namedMarks['d'] = some(BufferPosition(line: 0))
      b.redoStack.addFirst(bad)
      check b.redo(2).isErr
      check b.namedMarks['d'] == some(BufferPosition(line: 0))

suite "Buffer - Transaction Cursor Cache Staleness":
  test "redo of a transaction does not reuse a stale char->byte cache":
    # Default backend is GapBuffer, so a committed transaction is stored as a
    # ckTransaction with inner edits replayed under a constant changeSeq. Mixing
    # a text edit (populates the cursor cache for line 0) with a whole-line
    # replace (changes line 0's bytes WITHOUT touching the cache) leaves a cache
    # whose (line, changeSeq) still matches but whose bytePos is stale. A later
    # forward text edit on the same line would then scan from a mid-rune / past
    # the end byte offset on the multibyte original. Normal editing bumps
    # changeSeq per edit so it self-heals; only undo/redo holds changeSeq fixed.
    let b = newTextBuffer("あいうえおかきくけこ")
    discard b.beginTransaction("stale-cache")
    discard b.deleteChar(BufferPosition(line: 0, column: 7)) # populate cache @ ku
    discard b.replaceLine(0, "ABCDEFGHIJKLMN") # rewrite bytes, cache untouched
    discard b.deleteChar(BufferPosition(line: 0, column: 9)) # delete 'J'
    discard b.commitTransaction()
    # Forward editing self-heals via changeSeq bumps, so the commit is correct.
    check b.getLine(0) == "ABCDEFGHIKLMN"

    let u = b.undo()
    check u.isOk
    check b.getLine(0) == "あいうえおかきくけこ"

    # Redo replays the inner edits with changeSeq held constant: without cache
    # invalidation the final deleteChar reads a stale byte offset and corrupts
    # the line (or fails and rolls the whole redo back).
    let r = b.redo()
    check r.isOk
    check b.getLine(0) == "ABCDEFGHIKLMN"

suite "Buffer - readOnly guard on undo/redo":
  # buffer/edit rejects mutations on readOnly buffers, but undo()/redo() used to
  # replay history without checking the flag — so a buffer set readOnly AFTER
  # edits were recorded could still be mutated through the history stacks. The
  # guards below complete "readOnly rejects on every mutation path".
  test "beginTransaction on a readOnly buffer returns err":
    let b = newTextBuffer("hello")
    b.readOnly = true

    let r = b.beginTransaction("insert")

    check r.isErr
    check r.error == "Buffer is read-only"
    check not b.inTransaction

  test "undo on a readOnly buffer returns err and leaves content unchanged":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    check b.getLine(0) == "hello!"
    let undoLenBefore = b.undoStack.len
    let redoLenBefore = b.redoStack.len

    b.readOnly = true
    let r = b.undo()
    check r.isErr
    check r.error == "Buffer is read-only"
    check b.getLine(0) == "hello!"
    check b.undoStack.len == undoLenBefore
    check b.redoStack.len == redoLenBefore

  test "redo on a readOnly buffer returns err and leaves content unchanged":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    let u = b.undo()
    check u.isOk
    check b.getLine(0) == "hello"
    let undoLenBefore = b.undoStack.len
    let redoLenBefore = b.redoStack.len

    b.readOnly = true
    let r = b.redo()
    check r.isErr
    check r.error == "Buffer is read-only"
    check b.getLine(0) == "hello"
    check b.undoStack.len == undoLenBefore
    check b.redoStack.len == redoLenBefore

  test "undo err on readOnly precedes the 'nothing to undo' err":
    # Guard ordering matters: readOnly must reject even before we look at the
    # stacks, so a fresh readOnly buffer reports the right reason (not
    # "Nothing to undo").
    let b = newTextBuffer("hello")
    b.readOnly = true
    let ru = b.undo()
    check ru.isErr
    check ru.error == "Buffer is read-only"
    let rr = b.redo()
    check rr.isErr
    check rr.error == "Buffer is read-only"

suite "Buffer - transaction guard on undo/redo":
  test "undo rejects an open transaction without changing history or text":
    let b = newTextBuffer("abc")
    discard b.insertText(BufferPosition(line: 0, column: 3), "d")
    check b.beginTransaction("typing").isOk
    discard b.insertText(BufferPosition(line: 0, column: 4), "e")
    let undoLenBefore = b.undoStack.len
    let redoLenBefore = b.redoStack.len

    let r = b.undo()

    check r.isErr
    check r.error == "Cannot undo during a transaction"
    check b.getLine(0) == "abcde"
    check b.inTransaction
    check b.undoStack.len == undoLenBefore
    check b.redoStack.len == redoLenBefore

  test "redo rejects an open transaction without changing history or text":
    let b = newTextBuffer("abc")
    discard b.insertText(BufferPosition(line: 0, column: 3), "d")
    check b.undo().isOk
    check b.beginTransaction("typing").isOk
    discard b.insertText(BufferPosition(line: 0, column: 3), "e")
    let undoLenBefore = b.undoStack.len
    let redoLenBefore = b.redoStack.len

    let r = b.redo()

    check r.isErr
    check r.error == "Cannot redo during a transaction"
    check b.getLine(0) == "abce"
    check b.inTransaction
    check b.undoStack.len == undoLenBefore
    check b.redoStack.len == redoLenBefore

suite "Buffer - holdsChange":
  test "A change is held until it is undone, and again once redone":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    let id = b.currentChangeId
    check b.holdsChange(id)
    check b.undo().isOk
    check not b.holdsChange(id)
    check b.redo().isOk
    check b.holdsChange(id)

  test "Later edits keep an earlier change held":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    let id = b.currentChangeId
    discard b.insertText(BufferPosition(line: 0, column: 0), ">")
    discard b.insertText(BufferPosition(line: 0, column: 0), ">")
    check b.holdsChange(id)

  test "A change undone and then replaced by another edit is gone":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    let id = b.currentChangeId
    check b.undo().isOk
    discard b.insertText(BufferPosition(line: 0, column: 0), ">")
    check not b.holdsChange(id)

  test "Dropping the history does not hand an id to the next change":
    # A reload clears the stack; an id recorded before it must not name a
    # change made after it.
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    let id = b.currentChangeId
    b.clearUndoRedoState()
    discard b.insertText(BufferPosition(line: 0, column: 5), "?")
    check b.currentChangeId != id
    check not b.holdsChange(id)

  test "No change is held by an empty history":
    let b = newTextBuffer("hello")
    check not b.holdsChange(0)
    check not b.holdsChange(b.currentChangeId)

  test "An edit carrying a reload's changelist is not a reload":
    let b = newTextBuffer("hello")
    discard b.insertText(BufferPosition(line: 0, column: 5), "!")
    b.markLastEntryReloadChangeList(ReloadChangeList())
    check not b.reloadedSince(0)

  test "A load announces the read once the buffer is fully loaded":
    let path = getTempDir() / "moe_test_undo_file_read_hook.txt"
    writeFile(path, "on disk\n")
    defer:
      removeFile(path)
    let b = newTextBuffer("")
    discard b.insertText(BufferPosition(line: 0, column: 0), "edited")
    var seenModified = true
    var seenHistory = -1
    b.setFileReadHook(
      proc(buf: TextBuffer) =
        seenModified = buf.isModified
        seenHistory = buf.undoStack.len
    )
    check b.loadFile(path).isOk
    check not seenModified
    check seenHistory == 0

  test "A reload that finds the same bytes still announces the read":
    let path = getTempDir() / "moe_test_undo_file_read_same.txt"
    writeFile(path, "same\n")
    defer:
      removeFile(path)
    let b = newTextBuffer("")
    check b.loadFile(path).isOk
    var reads = 0
    b.setFileReadHook(
      proc(buf: TextBuffer) =
        inc reads
    )
    check not b.reloadFileIfContentChanged().get(true)
    check reads == 1

  test "A reload that lands as an edit stays one through undo and redo":
    let path = getTempDir() / "moe_test_undo_reloaded_since.txt"
    writeFile(path, "hello\n")
    defer:
      removeFile(path)
    let b = newTextBuffer("")
    check b.loadFile(path).isOk
    writeFile(path, "changed\n")
    check b.reloadFileIfContentChanged().get(false)
    check b.reloadedSince(0)
    check b.undo().isOk
    check not b.reloadedSince(0)
    check b.redo().isOk
    check b.reloadedSince(0)

suite "Buffer - rows moved hook":
  # A line held outside the buffer, as the editor's jump list holds one. The
  # expected lines are Vim 9.2's jump list across `:{range}d`, `u` and `<C-r>`.
  proc holdLine(b: TextBuffer, line: int): ref int =
    let held = new int
    held[] = line
    b.setRowsMovedHook(
      proc(b: TextBuffer, move: RowMove) =
        held[] = held[].moved(move),
      proc(b: TextBuffer): BufferRowsRestore =
        let saved = held[]
        proc() =
          held[] = saved,
    )
    held

  proc deleteLines(b: TextBuffer, first, last: int) =
    ## Delete `first .. last` in one undo step, as `:d` does.
    discard b.beginTransaction("delete lines")
    for i in countdown(last, first):
      check b.deleteLine(i).isOk
    check b.commitTransaction().isOk

  for backend in [GapBuffer, PieceTable]:
    test $backend & ": a line below deleted rows moves up, and back on undo":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(7)

      b.deleteLines(2, 3)
      check held[] == 5
      check b.undo().isOk
      check held[] == 7
      check b.redo().isOk
      check held[] == 5

    test $backend & ": a split at column 0 leaves it on the line split, as open_line":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5")
      let held = b.holdLine(3)

      check b.insertText(BufferPosition(line: 3, column: 0), "x\n").isOk
      check held[] == 3

    test $backend & ": a line opened above it moves it down":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5")
      let held = b.holdLine(3)

      check b.insertText(BufferPosition(line: 3, column: 0), "x\n", olAbove).isOk
      check held[] == 4

    test $backend & ": a rolled back transaction moves it back":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(7)

      discard b.beginTransaction("delete lines")
      check b.deleteLine(3).isOk
      check b.deleteLine(2).isOk
      check held[] == 5
      check b.rollbackTransaction().isOk
      check held[] == 7

    test $backend & ": a rolled back transaction puts back a line it deleted":
      # Undo would take it past the rows put back; a rollback leaves the text
      # as it found it, so it leaves the line there too.
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(3)

      discard b.beginTransaction("delete lines")
      for i in countdown(4, 2):
        check b.deleteLine(i).isOk
      check held[] == 2
      check b.rollbackTransaction().isOk
      check held[] == 3

    test $backend & ": a rollback after the hook is taken off puts nothing back":
      # As a buffer deleted from the editor: what was saved must not reach
      # back into it.
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(7)

      discard b.beginTransaction("delete lines")
      check b.deleteLine(3).isOk
      check held[] == 6
      b.setRowsMovedHook(nil, nil)
      check b.rollbackTransaction().isOk
      check held[] == 6

    test $backend & ": a rollback after the hook is replaced puts nothing back":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let old = b.holdLine(7)

      discard b.beginTransaction("delete lines")
      check b.deleteLine(3).isOk
      check old[] == 6
      let replacing = b.holdLine(2)
      check b.rollbackTransaction().isOk
      check old[] == 6
      check replacing[] == 2

    test $backend & ": a committed transaction keeps the moves":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(7)

      b.deleteLines(2, 3)
      check held[] == 5
      # Nothing saved for this transaction is put back by the next one's
      # rollback.
      discard b.beginTransaction("insert")
      check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
      check b.rollbackTransaction().isOk
      check held[] == 5

    test $backend & ": a deleted line goes to their start, and undo moves it past them":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      let held = b.holdLine(3)

      b.deleteLines(2, 4)
      check held[] == 2
      check b.undo().isOk
      check held[] == 5

    test $backend & ": undo moves it with a Visual area to restore":
      # A change made over a Visual area restores that area whole on undo, so
      # its rows are kept only for the held line.
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
      b.lastVisual = some(
        VisualArea(
          start: BufferPosition(line: 0, column: 0),
          cursor: BufferPosition(line: 1, column: 0),
          kind: vskLine,
        )
      )
      let held = b.holdLine(7)

      b.deleteLines(2, 3)
      check held[] == 5
      check b.undo().isOk
      check held[] == 7

suite "Buffer - joined undo entries":
  # As Vim makes one undo block of the changes after `:undojoin`.
  proc text(b: TextBuffer): string =
    for i in 0 ..< b.len:
      if i > 0:
        result.add '\n'
      result.add b.getLine(i)

  proc insertIn(b: TextBuffer, pos: BufferPosition, s: string): Result[(), string] =
    ## Insert `s` as one undo entry of its own.
    withTransaction(b, "insert"):
      let r = b.insertText(pos, s)
      if r.isErr:
        return err(r.error)

  for backend in [GapBuffer, PieceTable]:
    test $backend & ": joined entries undo and redo as one":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("abc\ndef")
      check b.insertIn(BufferPosition(line: 0, column: 3), "0").isOk
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 1, column: 0), "2").isOk
      check b.insertIn(BufferPosition(line: 1, column: 0), "3").isOk
      b.joinUndoSince(point)
      check b.undoStack.len == 2
      check b.text == "1abc0\n32def"
      check b.undo().isOk
      check b.text == "abc0\ndef"
      check b.redo().isOk
      check b.text == "1abc0\n32def"
      check b.undo().isOk
      check b.undo().isOk
      check b.text == "abc\ndef"
      check not b.isModified
      check b.undo().isErr
      check b.redo().isOk
      check b.text == "abc0\ndef"
      check b.redo().isOk
      check b.text == "1abc0\n32def"
      check b.redo().isErr
      # Round trips keep them joined.
      check b.undo().isOk
      check b.text == "abc0\ndef"

    test $backend & ": joined entries put named marks back and forth":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("0\n1\n2\n3\n4")
      b.namedMarks['a'] = some(BufferPosition(line: 4, column: 0))
      let point = b.undoJoinPoint()
      check b.deleteLine(0).isOk
      check b.insertIn(BufferPosition(line: 0, column: 0), "x").isOk
      check b.deleteLine(0).isOk
      b.joinUndoSince(point)
      check b.namedMarks['a'] == some(BufferPosition(line: 2, column: 0))
      check b.undo().isOk
      check b.namedMarks['a'] == some(BufferPosition(line: 4, column: 0))
      check b.redo().isOk
      check b.namedMarks['a'] == some(BufferPosition(line: 2, column: 0))

    test $backend & ": joined entries mark the lines they changed":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 2, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.modifiedLines == @[lmkModified, lmkUnmodified, lmkModified]
      check b.undo().isOk
      check b.modifiedLines == @[lmkUnmodified, lmkUnmodified, lmkUnmodified]
      check b.redo().isOk
      check b.modifiedLines == @[lmkModified, lmkUnmodified, lmkModified]

    test $backend & ": joined entries re-highlight from the topmost line":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc\nd\ne\nf\ng")
      b.setSyntaxLanguage(SourceLanguage.langC)
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 5, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 3, column: 0), "2").isOk
      b.joinUndoSince(point)
      b.updateHighlight()
      let undone = b.undo()
      check undone.isOk
      check b.highlightNeedsUpdate
      check b.incrementalHighlight.settled == 1
      check b.incrementalHighlight.reuse == 5 .. 6
      # The cursor goes to the first change, as in Vim.
      check undone.get.line == 5
      b.updateHighlight()
      check b.redo().isOk
      check b.highlightNeedsUpdate
      check b.incrementalHighlight.settled == 1
      check b.incrementalHighlight.reuse == 5 .. 6

    test $backend & ": a count counts joined entries once":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("abc")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 0, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.insertIn(BufferPosition(line: 0, column: 0), "3").isOk
      check b.undo(2).isOk
      check b.text == "0abc"
      check b.redo(2).isOk
      check b.text == "3210abc"

    test $backend & ": an edit after them is not joined":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("abc")
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 0, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.insertIn(BufferPosition(line: 0, column: 0), "3").isOk
      check b.undo().isOk
      check b.text == "21abc"
      check b.undo().isOk
      check b.text == "abc"

    test $backend & ": joined entries keep one changelist position, the last":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      check b.undo().isOk
      check b.changeList.len == 1
      let point = b.undoJoinPoint()
      b.withChangeListBlock:
        check b.insertIn(BufferPosition(line: 1, column: 0), "1").isOk
        check b.insertIn(BufferPosition(line: 2, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.changeList.len == 2
      check b.changeList[^1] == BufferPosition(line: 2, column: 0)
      check b.undo().isOk
      check b.changeList.len == 2
      check b.changeList[^1] == BufferPosition(line: 1, column: 0)
      check b.redo().isOk
      check b.changeList[^1] == BufferPosition(line: 2, column: 0)

    test $backend & ": entries kept off the changelist add no position":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      let point = b.undoJoinPoint()
      b.withChangeListBlock:
        b.withKeptChangeList:
          check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
        check b.changeList.len == 0
        check b.insertIn(BufferPosition(line: 1, column: 0), "1").isOk
        b.withKeptChangeList:
          check b.insertIn(BufferPosition(line: 2, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.changeList == @[BufferPosition(line: 1, column: 0)]
      check b.undo().isOk
      check b.text == "a\nb\nc"
      check b.changeList == @[BufferPosition(line: 0, column: 0)]
      check b.redo().isOk
      check b.text == "0a\n1b\n2c"
      check b.changeList == @[BufferPosition(line: 2, column: 0)]

    test $backend & ": joined entries all kept off the changelist add nothing":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb")
      check b.insertIn(BufferPosition(line: 1, column: 0), "u").isOk
      let point = b.undoJoinPoint()
      b.withKeptChangeList:
        check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
        check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      b.joinUndoSince(point)
      check b.changeList == @[BufferPosition(line: 1, column: 0)]
      # Nothing the undone entry did added a position, so its undo adds one.
      check b.undo().isOk
      check b.changeList ==
        @[BufferPosition(line: 1, column: 0), BufferPosition(line: 0, column: 0)]
      check b.undo().isOk
      check b.text == "a\nb"
      check b.changeList ==
        @[BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 0)]

    test $backend & ": a change kept off the changelist leaves what undo left":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      check b.insertIn(BufferPosition(line: 1, column: 0), "1").isOk
      check b.undo().isOk
      check b.changeList.len == 2
      b.withKeptChangeList:
        check b.insertIn(BufferPosition(line: 0, column: 0), "2").isOk
      check b.changeList ==
        @[BufferPosition(line: 0, column: 0), BufferPosition(line: 1, column: 0)]
      check b.changeListMode == clmEach

    test $backend & ": entries of a changelist block left apart each move it":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      b.withChangeListBlock:
        check b.insertIn(BufferPosition(line: 1, column: 0), "1").isOk
        check b.insertIn(BufferPosition(line: 2, column: 0), "2").isOk
      check b.changeList ==
        @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]
      check b.undo().isOk
      check b.changeList[^1] == BufferPosition(line: 2, column: 0)
      check b.undo().isOk
      check b.changeList[^1] == BufferPosition(line: 1, column: 0)
      check b.redo().isOk
      check b.redo().isOk
      check b.changeList ==
        @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]
      check b.changeListMode == clmEach

    test $backend & ": joined entries at the changelist cap keep the oldest":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer(newSeq[string](ChangeListMaxLen + 2).join("\n"))
      for i in 0 ..< ChangeListMaxLen:
        check b.insertIn(BufferPosition(line: i, column: 0), "z").isOk
      let before = b.changeList
      let point = b.undoJoinPoint()
      b.withChangeListBlock:
        check b.insertIn(BufferPosition(line: ChangeListMaxLen, column: 0), "1").isOk
        check b.insertIn(BufferPosition(line: ChangeListMaxLen, column: 1), "2").isOk
      b.joinUndoSince(point)
      check b.changeList ==
        before[1 .. ^1] & @[BufferPosition(line: ChangeListMaxLen, column: 1)]

    test $backend & ": joining more entries than the changelist holds":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      let before = b.changeList
      let point = b.undoJoinPoint()
      b.withChangeListBlock:
        for i in 0 .. ChangeListMaxLen:
          check b.insertIn(BufferPosition(line: 1, column: 0), "z").isOk
      b.joinUndoSince(point)
      check b.changeList == before & @[BufferPosition(line: 1, column: 0)]
      check b.undo().isOk
      check b.text == "0a\nb"

    test $backend & ": undo and redo of joined entries put the cursor alike":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("a\nb\nc")
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.insertIn(BufferPosition(line: 2, column: 0), "2").isOk
      b.joinUndoSince(point)
      let undone = b.undo()
      check undone.isOk
      let redone = b.redo()
      check redone.isOk
      check undone.get.line == 0
      check redone.get.line == 0

    test $backend & ": one entry or none is left alone":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("abc")
      check b.insertIn(BufferPosition(line: 0, column: 0), "0").isOk
      var point = b.undoJoinPoint()
      b.joinUndoSince(point)
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      b.joinUndoSince(point)
      check b.changeList.len == 1
      check b.undo().isOk
      check b.text == "0abc"

    test $backend & ": entries a rolled back change left out stay joined":
      setConfiguredBackend(backend)
      defer:
        setConfiguredBackend(GapBuffer)
      let b = newTextBuffer("abc")
      let point = b.undoJoinPoint()
      check b.insertIn(BufferPosition(line: 0, column: 0), "1").isOk
      check b.beginTransaction("failed").isOk
      check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
      check b.rollbackTransaction().isOk
      check b.insertIn(BufferPosition(line: 0, column: 0), "2").isOk
      b.joinUndoSince(point)
      check b.text == "21abc"
      check b.undo().isOk
      check b.text == "abc"
      check not b.isModified
      check b.undo().isErr

suite "Buffer - deleteRange cuts the bytes in place":
  proc text(b: TextBuffer): string =
    for i in 0 ..< b.len:
      if i > 0:
        result.add('\n')
      result.add(b.getLine(i))

  proc pos(line, column: int): BufferPosition =
    BufferPosition(line: line, column: column)

  template checkDelete(
      content: string,
      startPos, endPos: BufferPosition,
      expected: string,
      expectedDelta: int,
  ) =
    var rangeEntries = 0
    for backend in BufferBackend:
      let b = newTextBuffer(content, backend = backend)
      check b.deleteRange(startPos, endPos).isOk
      check b.text == expected
      # Some backends take a snapshot instead, which records no delta.
      let entry = b.undoStack.peekLast
      if entry.kind == ckDeleteRange:
        inc rangeEntries
        check entry.deleteRangeColDelta == expectedDelta
      check b.undo().isOk
      check b.text == content
      check b.redo().isOk
      check b.text == expected
    check rangeEntries > 0

  test "Inside a line with wide characters":
    checkDelete("aéb\nc", pos(0, 1), pos(0, 1), "ab\nc", -1)
    checkDelete("aé日b", pos(0, 1), pos(0, 2), "ab", -2)

  test "Through the line end joins the next line":
    checkDelete("aé\nc", pos(0, 1), pos(0, 2), "ac", 0)

  test "Through the end of the last line":
    checkDelete("x\naéb", pos(1, 1), pos(1, 5), "x\na", -2)

  test "Across lines":
    checkDelete("aé1\nmid\nzéq", pos(0, 1), pos(2, 1), "aq", 0)
    checkDelete("ab\ncd\nef", pos(0, 1), pos(1, 5), "aef", 0)
    checkDelete("ab\ncd", pos(0, 1), pos(1, 5), "a", 0)

  test "A lead byte completed over the hole is measured on the new line":
    checkDelete("\xF0ab\x9F\x98\x81", pos(0, 1), pos(0, 2), "\xF0\x9F\x98\x81", -5)

  test "Across lines to an empty end line joins only a line after it":
    checkDelete("ab\n\nc", pos(0, 1), pos(1, 0), "ac", 0)
    for backend in BufferBackend:
      # Lines "ab" and "", then "ab", "" and "c": the trailing newline of the
      # content ends the last line rather than starting one.
      for (content, joined) in [("ab\n\n", false), ("ab\n\nc", true)]:
        let b = newTextBuffer(content, backend = backend)
        let before = b.text
        check b.deleteRange(pos(0, 1), pos(1, 0)).isOk
        check b.text == (if joined: "ac" else: "a")
        let entry = b.undoStack.peekLast
        if entry.kind == ckDeleteRange:
          check entry.deleteJoinedNextLine == joined
        check b.undo().isOk
        check b.text == before
        check b.redo().isOk
        check b.text == (if joined: "ac" else: "a")

  test "A range ending on a line before its start is refused":
    for backend in BufferBackend:
      let b = newTextBuffer("a\nb\nc\nd\ne", backend = backend)
      check b.deleteRange(pos(2, 0), pos(0, 0)).isErr
      check b.text == "a\nb\nc\nd\ne"
      check b.undo().isErr

  test "A range that holds no text deletes nothing and records no undo step":
    for backend in BufferBackend:
      for (content, startPos, endPos) in [
        ("abcdef", pos(0, 3), pos(0, 2)),
        ("abcdef", pos(0, 3), pos(0, 0)),
        ("x\nab", pos(1, 2), pos(1, 2)),
      ]:
        let b = newTextBuffer(content, backend = backend)
        check b.deleteRange(startPos, endPos).isOk
        check b.text == content
        check not b.isModified
        check b.undo().isErr

  test "getTextInRange is empty for a range ending on an earlier line":
    for backend in BufferBackend:
      let b = newTextBuffer("a\nb\ncd", backend = backend)
      check b.getTextInRange(pos(2, 1), pos(0, 0)) == ""

  test "Redo refuses a recorded range the buffer no longer holds":
    var rangeEntries = 0
    for backend in BufferBackend:
      let b = newTextBuffer("ab\ncd", backend = backend)
      check b.deleteRange(pos(0, 1), pos(1, 0)).isOk
      check b.undo().isOk
      # Some backends take a snapshot instead.
      if b.redoStack.peekLast.kind != ckDeleteRange:
        continue
      inc rangeEntries
      # More bytes than are left from the recorded byte: a backend would clamp.
      b.redoStack[^1].deletedRangeText = "b\ncd--"
      check b.redo().isErr
      check b.text == "ab\ncd"
    check rangeEntries > 0
