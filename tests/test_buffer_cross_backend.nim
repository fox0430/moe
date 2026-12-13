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

## Cross-backend tests: verify TextBuffer behaves identically across
## all BufferBackend variants. Tests iterate over backends with fixed
## expected values so adding a new backend automatically gets coverage.

import std/[unittest, os, options, random, sequtils, strutils, deques]

import pkg/results

import ../src/moepkg/buffer {.all.}
import ../src/moepkg/buffer/core {.all.}
import ../src/moepkg/buffer/internal_mutations
import search_test_helper

proc buf(
    content: string = "",
    backend: BufferBackend,
    filePath: Option[string] = none(string),
): TextBuffer =
  ## Helper: create TextBuffer with explicit backend
  newTextBuffer(content, filePath, backend)

suite "CrossBackend - Basic Operations":
  for be in BufferBackend:
    test "empty buffer [" & $be & "]":
      let b = buf("", be)
      check b.len == 1
      check b[0] == ""

    test "buffer with content [" & $be & "]":
      let b = buf("Hello\nWorld", be)
      check b.len == 2
      check b[0] == "Hello"
      check b[1] == "World"

    test "getLine [" & $be & "]":
      let b = buf("Line1\nLine2\nLine3", be)
      check b.getLine(0) == "Line1"
      check b.getLine(1) == "Line2"
      check b.getLine(2) == "Line3"

    test "getLineLen [" & $be & "]":
      let b = buf("Hello\nあいう", be)
      check b.getLineLen(0) == 5
      check b.getLineLen(1) == 3

    test "lines iterator matches getLine [" & $be & "]":
      for content in [
        "", "single", "Line1\nLine2\nLine3", "Hello\nあいう\n日本語",
        "trailing\n\n\n", "\n\nleading",
      ]:
        let b = buf(content, be)
        var collected = newSeq[string]()
        for line in b.lines:
          collected.add(line)
        check collected.len == b.len
        for i in 0 ..< b.len:
          check collected[i] == b.getLine(i)

    test "lines iterator matches getLine after edits [" & $be & "]":
      # Edits fragment tree/block backends into multiple pieces, exercising
      # the iterator's multi-segment traversal rather than the fresh-buffer path.
      let b = buf("Line1\nLine2\nLine3", be)
      discard b.insertText(BufferPosition(line: 1, column: 5), "あ\ninserted")
      discard b.deleteLine(0)
      discard b.insertText(BufferPosition(line: 0, column: 0), "head ")
      var collected = newSeq[string]()
      for line in b.lines:
        collected.add(line)
      check collected.len == b.len
      for i in 0 ..< b.len:
        check collected[i] == b.getLine(i)

    test "getTextString [" & $be & "]":
      let b = buf("Hello\nWorld", be)
      check b.len == 2
      check b[0] == "Hello"
      check b[1] == "World"
      let text = b.getTextString()
      check text.contains("Hello")
      check text.contains("World")

suite "CrossBackend - Editing Operations":
  for be in BufferBackend:
    test "insertText single character [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "!")
      check b[0] == "Hello!"

    test "insertText in middle [" & $be & "]":
      let b = buf("Hllo", be)
      discard b.insertText(BufferPosition(line: 0, column: 1), "e")
      check b[0] == "Hello"

    test "insertText with newline [" & $be & "]":
      let b = buf("HelloWorld", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "\n")
      check b.len == 2
      check b[0] == "Hello"
      check b[1] == "World"

    test "insertText multi-line [" & $be & "]":
      let b = buf("Start End", be)
      discard b.insertText(BufferPosition(line: 0, column: 6), "A\nB\n")
      check b.len == 3
      check b[0] == "Start A"
      check b[1] == "B"
      check b[2] == "End"

    test "deleteChar single character [" & $be & "]":
      let b = buf("Hello", be)
      discard b.deleteChar(BufferPosition(line: 0, column: 0))
      check b[0] == "ello"

    test "deleteChar in middle [" & $be & "]":
      let b = buf("Hello", be)
      discard b.deleteChar(BufferPosition(line: 0, column: 2))
      check b[0] == "Helo"

    test "insert new line [" & $be & "]":
      let b = buf("Line1\nLine3", be)
      discard b.insert(1, "Line2")
      check b.len == 3
      check b[0] == "Line1"
      check b[1] == "Line2"
      check b[2] == "Line3"

    test "deleteLine [" & $be & "]":
      let b = buf("Line1\nLine2\nLine3", be)
      discard b.deleteLine(1)
      check b.len == 2
      check b[0] == "Line1"
      check b[1] == "Line3"

    test "deleteRange single line [" & $be & "]":
      let b = buf("Hello World", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 10)
      )
      check b[0] == "Hello"

    test "deleteRange join line from end [" & $be & "]":
      let b = buf("foo\nbar", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 3), BufferPosition(line: 0, column: 3)
      )
      check b.len == 1
      check b[0] == "foobar"

    test "deleteRange at end of last line [" & $be & "]":
      let b = buf("foo", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 3), BufferPosition(line: 0, column: 3)
      )
      check b.len == 1
      check b[0] == "foo"

    test "deleteRange multi line [" & $be & "]":
      let b = buf("Line1\nLine2\nLine3", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 3), BufferPosition(line: 1, column: 2)
      )
      check b.len == 2
      check b[0] == "Line2"
      check b[1] == "Line3"

    test "splitLine [" & $be & "]":
      let b = buf("HelloWorld", be)
      discard b.splitLine(BufferPosition(line: 0, column: 5))
      check b.len == 2
      check b[0] == "Hello"
      check b[1] == "World"

    test "joinLines [" & $be & "]":
      let b = buf("Hello\nWorld", be)
      discard b.joinLines(0)
      check b.len == 1
      check b[0] == "Hello World"

    test "joinLines multiple [" & $be & "]":
      let b = buf("A\nB\nC\nD", be)
      discard b.joinLines(0, 3)
      check b.len == 2
      check b[0] == "A B C"
      check b[1] == "D"

suite "CrossBackend - Undo/Redo":
  for be in BufferBackend:
    test "undo insertText [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), " World")
      check b[0] == "Hello World"
      check b.undo().isOk
      check b[0] == "Hello"

    test "redo insertText [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), " World")
      discard b.undo()
      check b[0] == "Hello"
      check b.redo().isOk
      check b[0] == "Hello World"

    test "undo deleteChar [" & $be & "]":
      let b = buf("Hello", be)
      discard b.deleteChar(BufferPosition(line: 0, column: 4))
      check b[0] == "Hell"
      discard b.undo()
      check b[0] == "Hello"

    test "undo deleteLine [" & $be & "]":
      let b = buf("Line1\nLine2\nLine3", be)
      discard b.deleteLine(1)
      check b.len == 2
      discard b.undo()
      check b.len == 3
      check b[1] == "Line2"

    test "undo insertLine [" & $be & "]":
      let b = buf("Line1\nLine3", be)
      discard b.insert(1, "Line2")
      discard b.undo()
      check b.len == 2
      check b[0] == "Line1"
      check b[1] == "Line3"

    test "undo deleteRange [" & $be & "]":
      let b = buf("Hello World Test", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 5), BufferPosition(line: 0, column: 10)
      )
      discard b.undo()
      check b[0] == "Hello World Test"

    test "undo deleteRange multi line [" & $be & "]":
      let b = buf("Line1\nLine2\nLine3", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 3), BufferPosition(line: 1, column: 2)
      )
      discard b.undo()
      check b.len == 3
      check b[0] == "Line1"
      check b[1] == "Line2"
      check b[2] == "Line3"

    test "undo deleteRange join line from end [" & $be & "]":
      let b = buf("foo\nbar", be)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 3), BufferPosition(line: 0, column: 3)
      )
      discard b.undo()
      check b.len == 2
      check b[0] == "foo"
      check b[1] == "bar"

    test "multiple undo/redo [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), " World")
      discard b.insertText(BufferPosition(line: 0, column: 11), "!")

      discard b.undo()
      discard b.undo()
      check b[0] == "Hello"

      discard b.redo()
      discard b.redo()
      check b[0] == "Hello World!"

    test "undo deleteLine restores lineMarkers at correct positions [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      b.setLineMarker(2, GitChanged)
      check b.lineMarkers[2] == some(GitChanged)

      discard b.deleteLine(0)
      check b.lineMarkers.len == 2
      check b.lineMarkers[1] == some(GitChanged)

      discard b.undo()
      check b.len == 3
      check b[0] == "aaa"
      check b[1] == "bbb"
      check b[2] == "ccc"
      check b.lineMarkers[0].isNone
      check b.lineMarkers[1].isNone
      check b.lineMarkers[2] == some(GitChanged)

    test "undo of deleteLine moves the diagnostics below back, not the line's own [" &
      $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      b.setDiagnostics(
        dsrcSyntaxCheck,
        @[
          BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsError),
          BufferDiagnostic(startLine: 2, endLine: 2, severity: bdsWarning),
        ],
      )

      discard b.deleteLine(1)
      check b.diagnosticMarker(1) == some(SyntaxWarning)
      check b.diagnosticMarker(2).isNone

      discard b.undo()
      check b.diagnosticMarker(1).isNone
      check b.diagnosticMarker(2) == some(SyntaxWarning)

      discard b.redo()
      check b.diagnosticMarker(1) == some(SyntaxWarning)
      check b.diagnosticMarker(2).isNone

    test "undo moves a report that came after the edit back [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      check b.insert(1, "new").isOk
      # A report on the inserted line and one below it.
      b.setDiagnostics(
        dsrcLsp,
        @[
          BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsWarning),
          BufferDiagnostic(startLine: 2, endLine: 2, severity: bdsError),
        ],
      )

      discard b.undo()
      check b.diagnosticMarker(1) == some(SyntaxError)
      check b.diagnosticMarker(2).isNone

      discard b.redo()
      check b.diagnosticMarker(1).isNone
      check b.diagnosticMarker(2) == some(SyntaxError)

    test "undo does not bring back a report a clear dropped [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      b.setDiagnostics(
        dsrcLsp, @[BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsError)]
      )
      b.setDiagnostics(
        dsrcSyntaxCheck,
        @[BufferDiagnostic(startLine: 2, endLine: 2, severity: bdsWarning)],
      )
      discard b.deleteLine(1)
      b.clearDiagnostics({dsrcLsp})

      discard b.undo()
      check b.diagnosticMarker(1).isNone
      check b.diagnosticMarker(2) == some(SyntaxWarning)

    test "rollback moves the diagnostics back [" & $be & "]":
      let b = buf("line0\nline1", be)
      b.setDiagnostics(
        dsrcSyntaxCheck,
        @[
          BufferDiagnostic(startLine: 0, endLine: 0, severity: bdsError),
          BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsWarning),
        ],
      )

      discard b.beginTransaction("test")
      discard b.deleteLine(0)
      check b.diagnosticMarker(0) == some(SyntaxWarning)
      discard b.rollbackTransaction()

      check b[0] == "line0"
      check b.diagnosticMarker(0).isNone
      check b.diagnosticMarker(1) == some(SyntaxWarning)

    test "a report awaited before edits is moved across them [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      let awaited = b.awaitReport(dsrcSyntaxCheck)
      check b.insert(0, "new").isOk
      check b.insertText(BufferPosition(line: 2, column: 0), "xy").isOk
      discard b.undo()
      b.setDiagnostics(
        dsrcSyntaxCheck,
        @[
          BufferDiagnostic(startLine: 1, startCol: 1, endLine: 1, endCol: 2),
          BufferDiagnostic(startLine: 2, endLine: 2, endCol: 3),
        ],
        awaited,
      )
      check b.diagnostics[dsrcSyntaxCheck].items.len == 2
      check b.diagnostics[dsrcSyntaxCheck].items[0].span ==
        Span(
          first: BufferPosition(line: 2, column: 1),
          last: BufferPosition(line: 2, column: 2),
        )
      check b.diagnostics[dsrcSyntaxCheck].items[1].startLine == 3

    test "a report whose wait was replaced or dropped is dropped [" & $be & "]":
      let b = buf("aaa\nbbb", be)
      let first = b.awaitReport(dsrcSyntaxCheck)
      let second = b.awaitReport(dsrcSyntaxCheck)
      let report = @[BufferDiagnostic(startLine: 1, endLine: 1, endCol: 1)]
      b.setDiagnostics(dsrcSyntaxCheck, report, first)
      check b.diagnostics[dsrcSyntaxCheck].items.len == 0

      b.stopAwaiting(dsrcSyntaxCheck, first)
      b.setDiagnostics(dsrcSyntaxCheck, report, second)
      check b.diagnostics[dsrcSyntaxCheck].items.len == 1

      let third = b.awaitReport(dsrcSyntaxCheck)
      b.clearDiagnostics({dsrcSyntaxCheck})
      b.setDiagnostics(dsrcSyntaxCheck, report, third)
      check b.diagnostics[dsrcSyntaxCheck].items.len == 0

      let fourth = b.awaitReport(dsrcSyntaxCheck)
      b.stopAwaiting(dsrcSyntaxCheck, fourth)
      b.setDiagnostics(dsrcSyntaxCheck, report, fourth)
      check b.diagnostics[dsrcSyntaxCheck].items.len == 0

    test "undo deleteLine (variant) restores lineMarkers at correct positions [" & $be &
      "]":
      let b = buf("aaa\nbbb\nccc", be)
      b.setLineMarker(0, GitChanged)
      b.setLineMarker(2, GitDeleted)
      check b.lineMarkers[0] == some(GitChanged)
      check b.lineMarkers[2] == some(GitDeleted)

      discard b.deleteLine(1)
      check b.lineMarkers.len == 2
      check b.lineMarkers[0] == some(GitChanged)
      check b.lineMarkers[1] == some(GitDeleted)

      discard b.undo()
      check b.len == 3
      check b[0] == "aaa"
      check b[1] == "bbb"
      check b[2] == "ccc"
      check b.lineMarkers[0] == some(GitChanged)
      check b.lineMarkers[1].isNone
      check b.lineMarkers[2] == some(GitDeleted)

    test "undo insertLine restores lineMarkers at correct positions [" & $be & "]":
      let b = buf("aaa\nccc", be)
      b.setLineMarker(1, GitChanged)
      check b.lineMarkers[1] == some(GitChanged)

      discard b.insert(1, "bbb")
      check b.lineMarkers.len == 3
      check b.lineMarkers[2] == some(GitChanged)

      discard b.undo()
      check b.len == 2
      check b[0] == "aaa"
      check b[1] == "ccc"
      check b.lineMarkers[0].isNone
      check b.lineMarkers[1] == some(GitChanged)

    test "redo after undo restores lineMarkers to post-edit state [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      b.setLineMarker(2, GitDeleted)
      discard b.deleteLine(0)
      discard b.undo()
      check b.lineMarkers[2] == some(GitDeleted)
      discard b.redo()
      check b.len == 2
      check b[0] == "bbb"
      check b[1] == "ccc"
      check b.lineMarkers[0].isNone
      check b.lineMarkers[1] == some(GitDeleted)

  for be in BufferBackend:
    test "undo multi-line insertText shifts bookmarks back [" & $be & "]":
      let b = buf("l0\nl1\nl2\nl3\nl4", be)
      b.bookmarks = @[3]
      discard b.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
      check b.bookmarks == @[5]
      discard b.undo()
      check b.len == 5
      check b.bookmarks == @[3]

    test "undo/redo cycle does not drift bookmarks [" & $be & "]":
      let b = buf("l0\nl1\nl2\nl3\nl4", be)
      b.bookmarks = @[3]
      discard b.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
      for _ in 0 ..< 3:
        discard b.undo()
        check b.bookmarks == @[3]
        discard b.redo()
        check b.bookmarks == @[5]

    test "undo multi-line insertText shifts folds back [" & $be & "]":
      let b = buf("l0\nl1\nl2\nl3\nl4", be)
      discard b.foldState.addFold(3, 4, collapsed = false)
      discard b.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
      check b.foldState.folds[0].startLine == 5
      check b.foldState.folds[0].endLine == 6
      discard b.undo()
      check b.foldState.folds[0].startLine == 3
      check b.foldState.folds[0].endLine == 4

    test "undo insertLine restores bookmarks [" & $be & "]":
      let b = buf("l0\nl1\nl2", be)
      b.bookmarks = @[2]
      discard b.insert(0, "new")
      check b.bookmarks == @[3]
      discard b.undo()
      check b.len == 3
      check b.bookmarks == @[2]
      check b.hasBookmark(2)

    test "redo insertLine reshifts bookmarks [" & $be & "]":
      let b = buf("l0\nl1\nl2", be)
      b.bookmarks = @[2]
      discard b.insert(0, "new")
      discard b.undo()
      discard b.redo()
      check b.bookmarks == @[3]

    test "undo deleteLine restores bookmarks [" & $be & "]":
      let b = buf("l0\nl1\nl2", be)
      b.bookmarks = @[2]
      discard b.deleteLine(0)
      check b.bookmarks == @[1]
      discard b.undo()
      check b.bookmarks == @[2]

    test "transaction rollback restores bookmarks [" & $be & "]":
      let b = buf("l0\nl1\nl2", be)
      b.bookmarks = @[2]
      discard b.beginTransaction("test")
      discard b.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc")
      check b.bookmarks == @[4]
      discard b.rollbackTransaction()
      check b.len == 3
      check b.bookmarks == @[2]

  # deleteRange single-line branch that ends past line end joins with next line.
  # This still shrinks line count by 1 and must shift folds/bookmarks like the
  # multi-line branch.
  for be in BufferBackend:
    test "deleteRange single-line joined with next shifts bookmarks [" & $be & "]":
      let b = buf("abc\n\ndef", be)
      b.bookmarks = @[2]
      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 4)
      )
      check b.len == 2
      check b[0] == "ab"
      check b[1] == "def"
      check b.bookmarks == @[1]

    test "deleteRange single-line joined with next shifts folds [" & $be & "]":
      let b = buf("abc\n\ndef\nghi", be)
      discard b.foldState.addFold(2, 3, collapsed = false)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 4)
      )
      check b.len == 3
      check b.foldState.folds[0].startLine == 1
      check b.foldState.folds[0].endLine == 2

    test "deleteRange single-line joined with next drops bookmark on merged line [" & $be &
      "]":
      let b = buf("abc\nlost\nkeep", be)
      b.bookmarks = @[1, 2]
      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 4)
      )
      check b.len == 2
      check b[0] == "ablost"
      check b[1] == "keep"
      check b.bookmarks == @[1]

    test "deleteRange single-line joined undo/redo cycle does not drift bookmarks [" &
      $be & "]":
      let b = buf("abc\n\ndef", be)
      b.bookmarks = @[2]
      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 4)
      )
      check b.bookmarks == @[1]
      for _ in 0 ..< 3:
        discard b.undo()
        check b.bookmarks == @[2]
        discard b.redo()
        check b.bookmarks == @[1]

    test "deleteRange single-line joined undo/redo cycle does not drift folds [" & $be &
      "]":
      let b = buf("abc\n\ndef\nghi", be)
      discard b.foldState.addFold(2, 3, collapsed = false)
      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 0, column: 4)
      )
      check b.foldState.folds[0].startLine == 1
      check b.foldState.folds[0].endLine == 2
      for _ in 0 ..< 3:
        discard b.undo()
        check b.foldState.folds[0].startLine == 2
        check b.foldState.folds[0].endLine == 3
        discard b.redo()
        check b.foldState.folds[0].startLine == 1
        check b.foldState.folds[0].endLine == 2

suite "CrossBackend - replaceLine Undo/Redo":
  for be in BufferBackend:
    test "undo replaceLine [" & $be & "]":
      let b = buf("hello\nworld", be)
      discard b.replaceLine(0, "HELLO")
      check b[0] == "HELLO"
      discard b.undo()
      check b[0] == "hello"

    test "redo replaceLine [" & $be & "]":
      let b = buf("hello\nworld", be)
      discard b.replaceLine(0, "HELLO")
      discard b.undo()
      discard b.redo()
      check b[0] == "HELLO"

    test "replaceLine out of bounds [" & $be & "]":
      let b = buf("hello", be)
      check b.replaceLine(-1, "x").isErr
      check b.replaceLine(1, "x").isErr
      check b[0] == "hello"

    test "replaceLine isModified [" & $be & "]":
      let b = buf("hello", be)
      check b.isModified == false
      discard b.replaceLine(0, "HELLO")
      check b.isModified == true
      discard b.undo()
      check b.isModified == false

    test "transaction with replaceLine [" & $be & "]":
      let b = buf("aaa\nbbb\nccc", be)
      discard b.beginTransaction("test")
      discard b.replaceLine(0, "AAA")
      discard b.replaceLine(1, "BBB")
      discard b.commitTransaction()
      check b[0] == "AAA"
      check b[1] == "BBB"

      discard b.undo()
      check b[0] == "aaa"
      check b[1] == "bbb"

      discard b.redo()
      check b[0] == "AAA"
      check b[1] == "BBB"

suite "CrossBackend - Transaction":
  for be in BufferBackend:
    test "transaction undo [" & $be & "]":
      let b = buf("Hello", be)
      discard b.beginTransaction("test")
      discard b.insertText(BufferPosition(line: 0, column: 5), " ")
      discard b.insertText(BufferPosition(line: 0, column: 6), "World")
      discard b.commitTransaction()
      check b[0] == "Hello World"

      discard b.undo()
      check b[0] == "Hello"

    test "transaction rollback [" & $be & "]":
      let b = buf("Hello", be)
      discard b.beginTransaction("test")
      discard b.insertText(BufferPosition(line: 0, column: 5), " World")
      discard b.rollbackTransaction()
      check b[0] == "Hello"

suite "CrossBackend - isModified":
  for be in BufferBackend:
    test "new buffer not modified [" & $be & "]":
      let b = buf("Hello", be)
      check b.isModified == false

    test "modified after edit [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "!")
      check b.isModified == true

    test "not modified after undo [" & $be & "]":
      let b = buf("Hello", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "!")
      discard b.undo()
      check b.isModified == false

suite "CrossBackend - Search":
  for be in BufferBackend:
    test "findNext basic [" & $be & "]":
      let b = buf("Hello World Hello", be)
      let pos = b.findNext("Hello", BufferPosition(line: 0, column: -1))
      check pos.isSome
      check pos.get.line == 0
      check pos.get.column == 0

    test "findNext from position [" & $be & "]":
      let b = buf("Hello World Hello", be)
      let pos = b.findNext("Hello", BufferPosition(line: 0, column: 0))
      check pos.isSome
      check pos.get.line == 0
      check pos.get.column == 12

    test "findNext multiline [" & $be & "]":
      let b = buf("Line1\nHello\nLine3", be)
      let pos = b.findNext("Hello", BufferPosition(line: 0, column: 0))
      check pos.isSome
      check pos.get.line == 1
      check pos.get.column == 0

    test "findNext not found [" & $be & "]":
      let b = buf("Hello World", be)
      let pos = b.findNext("NotFound", BufferPosition(line: 0, column: 0))
      check pos.isNone

    test "findPrev basic [" & $be & "]":
      let b = buf("Hello World Hello", be)
      let pos = b.findPrev("Hello", BufferPosition(line: 0, column: 17))
      check pos.isSome
      check pos.get.column == 12

suite "CrossBackend - Unicode":
  for be in BufferBackend:
    test "insertText unicode [" & $be & "]":
      let b = buf("こんにちは", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "世界")
      check b[0] == "こんにちは世界"

    test "deleteChar unicode [" & $be & "]":
      let b = buf("あいうえお", be)
      discard b.deleteChar(BufferPosition(line: 0, column: 2))
      check b[0] == "あいえお"

    test "undo insertText unicode [" & $be & "]":
      let b = buf("こんにちは", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), "世界")
      discard b.undo()
      check b[0] == "こんにちは"

    test "deleteRange unicode multi line [" & $be & "]":
      let b = buf("あいう\nえおか", be)
      # Deletes from (0,1) to (1,1) inclusive: "いう\nえ" + "お" → "あ" + "か"
      discard b.deleteRange(
        BufferPosition(line: 0, column: 1), BufferPosition(line: 1, column: 1)
      )
      check b.len == 1
      check b[0] == "あか"

suite "CrossBackend - Trailing Empty Lines":
  for be in BufferBackend:
    test "insert text with trailing empty lines [" & $be & "]":
      let b = buf("", be)
      discard b.insertText(BufferPosition(line: 0, column: 0), "Hello\n\n")
      check b.len == 3
      check b[0] == "Hello"
      check b[1] == ""
      check b[2] == ""

    test "insert text with single trailing newline [" & $be & "]":
      let b = buf("", be)
      discard b.insertText(BufferPosition(line: 0, column: 0), "Hello\n")
      check b.len == 2
      check b[0] == "Hello"
      check b[1] == ""

    test "multiple insertions with trailing newlines [" & $be & "]":
      let b = buf("", be)
      discard b.insertText(BufferPosition(line: 0, column: 0), "Line1\n")
      discard b.insertText(BufferPosition(line: 1, column: 0), "Line2\n")
      check b.len == 3
      check b[0] == "Line1"
      check b[1] == "Line2"
      check b[2] == ""

suite "CrossBackend - backendDeleteAtLineCol range":
  # The backends disagree about a range the buffer does not hold, so the
  # dispatch rejects it before any backend sees it.
  proc lines(b: TextBuffer): seq[string] =
    for i in 0 ..< b.len:
      result.add b[i]

  for be in BufferBackend:
    test "a column past the line end is rejected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      expect IndexDefect:
        b.backendDeleteAtLineCol(1, 4, 1)
      check b.lines == @["abc", "def", "ghi"]

    test "a negative column is rejected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      expect IndexDefect:
        b.backendDeleteAtLineCol(1, -1, 1)
      check b.lines == @["abc", "def", "ghi"]

    test "a count reaching past the buffer end is rejected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      # "ef\nghi" is the six bytes that remain after (1, 1).
      expect IndexDefect:
        b.backendDeleteAtLineCol(1, 1, 7)
      check b.lines == @["abc", "def", "ghi"]

    test "a line out of bounds is rejected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      expect IndexDefect:
        b.backendDeleteAtLineCol(3, 0, 1)
      expect IndexDefect:
        b.backendDeleteAtLineCol(-1, 0, 1)
      check b.lines == @["abc", "def", "ghi"]

    test "a non-positive count is rejected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      expect IndexDefect:
        b.backendDeleteAtLineCol(1, 0, 0)
      check b.lines == @["abc", "def", "ghi"]

    test "the column at the line end deletes the newline [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      b.backendDeleteAtLineCol(1, 3, 1)
      check b.lines == @["abc", "defghi"]

    test "a count reaching exactly the buffer end is accepted [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      b.backendDeleteAtLineCol(1, 1, 6)
      check b.lines == @["abc", "d"]

    test "a deletion inside the line is unaffected [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)
      b.backendDeleteAtLineCol(1, 1, 1)
      check b.lines == @["abc", "df", "ghi"]

suite "CrossBackend - lineByteLen":
  for be in BufferBackend:
    test "matches the line's byte length, 0 out of range [" & $be & "]":
      let b = buf("abc\n\naé日\n\xF0x\n", be)
      for i in 0 ..< b.len:
        check b.lineByteLen(i) == b.getLine(i).len
      check b.lineByteLen(-1) == 0
      check b.lineByteLen(b.len) == 0

suite "CrossBackend - lineBytes":
  proc slicesMatch(b: TextBuffer, i: int): bool =
    ## Every `first`/`last` pair, in range or past either end, gives the bytes
    ## of the line between them clamped to it.
    let line = b.getLine(i)
    result = true
    for first in -2 .. line.len + 2:
      for last in -2 .. line.len + 2:
        let
          lo = clamp(first, 0, line.len)
          hi = clamp(last, 0, line.len)
          want =
            if lo < hi:
              line[lo ..< hi]
            else:
              ""
        if b.lineBytes(i, first, last) != want:
          checkpoint "line " & $i & " bytes " & $first & " ..< " & $last
          return false

  for be in BufferBackend:
    test "the line's bytes between first and last, clamped to it [" & $be & "]":
      let b = buf("abc\n\naé日\n\xF0x\n", be)
      for i in 0 ..< b.len:
        check b.slicesMatch(i)

    test "a row out of range is empty [" & $be & "]":
      let b = buf("abc\n", be)
      check b.lineBytes(-1, 0, 3) == ""
      check b.lineBytes(b.len, 0, 3) == ""

    test "a line edited in the middle, without its newline [" & $be & "]":
      let b = buf("hello world\nnext\n", be)
      discard b.insertText(BufferPosition(line: 0, column: 5), ", big")
      discard b.insertText(BufferPosition(line: 0, column: 0), "say ")
      check b.getLine(0) == "say hello, big world"
      for i in 0 ..< b.len:
        check b.slicesMatch(i)

suite "CrossBackend - getLineShorterThan":
  for be in BufferBackend:
    test "copies a line shorter than the limit, as getLine [" & $be & "]":
      let b = buf("abc\n\naé日\n\xF0x\n", be)
      for i in 0 ..< b.len:
        var line = "old"
        check b.getLineShorterThan(i, 64, line)
        check line == b.getLine(i)

    test "leaves a line at or past the limit [" & $be & "]":
      let b = buf("abcd\nabc\n", be)
      var line = "old"
      check not b.getLineShorterThan(0, 4, line)
      check line == "old"
      check b.getLineShorterThan(1, 4, line)
      check line == "abc"

    test "an out of range line is empty [" & $be & "]":
      let b = buf("abc\n", be)
      var line = "old"
      check b.getLineShorterThan(-1, 1, line)
      check line == ""
      line = "old"
      check b.getLineShorterThan(b.len, 1, line)
      check line == ""
      check not b.getLineShorterThan(b.len, 0, line)

suite "CrossBackend - NoUndo Procs":
  for be in BufferBackend:
    test "replaceLinesNoUndo swaps a line [" & $be & "]":
      let b = buf("hello\nworld", be)
      discard b.replaceLinesNoUndo(0, 1, ["replaced"])
      check b[0] == "replaced"
      check b[1] == "world"

    test "replaceLinesNoUndo drops a line [" & $be & "]":
      let b = buf("line1\nline2\nline3", be)
      discard b.replaceLinesNoUndo(1, 1, [])
      check b.len == 2
      check b[0] == "line1"
      check b[1] == "line3"

    test "replaceLinesNoUndo adds a line [" & $be & "]":
      let b = buf("line1\nline3", be)
      discard b.replaceLinesNoUndo(1, 0, ["line2"])
      check b.len == 3
      check b[0] == "line1"
      check b[1] == "line2"
      check b[2] == "line3"

suite "CrossBackend - Word Detection":
  for be in BufferBackend:
    test "getWordAtPosition [" & $be & "]":
      let b = buf("Hello World", be)
      check b.getWordAtPosition(BufferPosition(line: 0, column: 0)) == "Hello"
      check b.getWordAtPosition(BufferPosition(line: 0, column: 2)) == "Hello"
      check b.getWordAtPosition(BufferPosition(line: 0, column: 6)) == "World"

suite "CrossBackend - Matching Paren":
  for be in BufferBackend:
    test "findMatchingParenPosition forward [" & $be & "]":
      let b = buf("(hello)", be)
      let pos = b.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
      check pos.isSome
      check pos.get.column == 6

    test "findMatchingParenPosition multiline [" & $be & "]":
      let b = buf("(\n  content\n)", be)
      let pos = b.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
      check pos.isSome
      check pos.get.line == 2
      check pos.get.column == 0

suite "CrossBackend - File Operations":
  for be in BufferBackend:
    test "saveFile and loadFile roundtrip [" & $be & "]":
      let testFile = getTempDir() / "moe_test_cross_" & $be & "_roundtrip.txt"
      defer:
        removeFile(testFile)

      let b1 = buf("", be)
      discard b1.insertText(
        BufferPosition(line: 0, column: 0), "Test content\nWith multiple lines"
      )
      discard b1.saveFile(testFile)

      let b2 = buf("", be)
      discard b2.loadFile(testFile)
      check b2.len == 2
      check b2[0] == "Test content"
      check b2[1] == "With multiple lines"

    test "loadFile [" & $be & "]":
      let testFile = getTempDir() / "moe_test_cross_" & $be & "_load.txt"
      defer:
        removeFile(testFile)
      writeFile(testFile, "Hello\nWorld\nTest\n")

      let b = buf("", be)
      discard b.loadFile(testFile)
      check b.len == 3
      check b[0] == "Hello"
      check b[1] == "World"
      check b[2] == "Test"

suite "CrossBackend - Performance Stats":
  for be in BufferBackend:
    test "estimateMemoryUsage [" & $be & "]":
      let b = buf("Hello World", be)
      check b.estimateMemoryUsage() > 0

    test "getPerformanceStats [" & $be & "]":
      let b = buf("Line1\nLine2", be)
      let stats = b.getPerformanceStats()
      check stats.backend == $be
      check stats.memoryUsage > 0
      check stats.length == 2

suite "CrossBackend - Complex Operation Sequences":
  for be in BufferBackend:
    test "edit-undo-edit-redo sequence [" & $be & "]":
      let b = buf("abc\ndef\nghi", be)

      discard b.insertText(BufferPosition(line: 0, column: 3), "X")
      check b[0] == "abcX"

      discard b.undo()
      check b[0] == "abc"

      discard b.insertText(BufferPosition(line: 1, column: 0), "Y")
      check b[1] == "Ydef"

      check b.redo().isErr

    test "insert-delete-insert across lines [" & $be & "]":
      let b = buf("start", be)

      discard b.insertText(BufferPosition(line: 0, column: 5), "\nmiddle\nend")
      check b.len == 3
      check b[0] == "start"
      check b[1] == "middle"
      check b[2] == "end"

      discard b.deleteLine(1)
      check b.len == 2
      check b[0] == "start"
      check b[1] == "end"

      discard b.insert(1, "new middle")
      check b.len == 3
      check b[1] == "new middle"

    test "deleteRange then undo [" & $be & "]":
      let b = buf("AAAA\nBBBB\nCCCC\nDDDD", be)

      discard b.deleteRange(
        BufferPosition(line: 0, column: 2), BufferPosition(line: 2, column: 1)
      )
      check b.len == 2

      discard b.undo()
      check b.len == 4
      check b[0] == "AAAA"
      check b[1] == "BBBB"
      check b[2] == "CCCC"
      check b[3] == "DDDD"

    test "many operations with undo/redo [" & $be & "]":
      let b = buf("hello", be)

      discard b.insertText(BufferPosition(line: 0, column: 5), " world")
      discard b.insertText(BufferPosition(line: 0, column: 11), "\nsecond line")
      discard b.deleteChar(BufferPosition(line: 0, column: 0))

      # Undo all
      discard b.undo()
      discard b.undo()
      discard b.undo()
      check b.len == 1
      check b[0] == "hello"

      # Redo all
      discard b.redo()
      discard b.redo()
      discard b.redo()
      check b.len == 2
      check b[0] == "ello world"
      check b[1] == "second line"

suite "setConfiguredBackend":
  # Runs before anything in this file configures a backend.
  test "default backend is GapBuffer":
    let b = newTextBuffer("hello")
    check b.backendKind == GapBuffer
    check b.getPerformanceStats().backend == "GapBuffer"

  test "setConfiguredBackend to SqrtDecomp":
    setConfiguredBackend(SqrtDecomp)
    let b = newTextBuffer("hello")
    check b.backendKind == SqrtDecomp
    # Reset to default
    setConfiguredBackend(GapBuffer)

  test "setConfiguredBackend affects subsequent newTextBuffer calls":
    setConfiguredBackend(SqrtDecomp)
    let b1 = newTextBuffer("first")
    check b1.backendKind == SqrtDecomp

    setConfiguredBackend(GapBuffer)
    let b2 = newTextBuffer("second")
    check b2.backendKind == GapBuffer

  test "explicit backend parameter overrides configuredBackend":
    setConfiguredBackend(GapBuffer)
    let b = newTextBuffer("hello", backend = SqrtDecomp)
    check b.backendKind == SqrtDecomp
    # Reset
    setConfiguredBackend(GapBuffer)

suite "PieceTable - Snapshot Undo/Redo Integration":
  test "undo stack contains ckSnapshot entries":
    let b = buf("Hello", PieceTable)
    discard b.insertText(BufferPosition(line: 0, column: 5), " World")
    check b.undoStack.len == 1
    check b.undoStack.peekLast.kind == ckSnapshot

  test "redo stack contains ckSnapshot entries after undo":
    let b = buf("Hello", PieceTable)
    discard b.insertText(BufferPosition(line: 0, column: 5), " World")
    discard b.undo()
    check b[0] == "Hello"
    check b.redoStack.len == 1
    check b.redoStack.peekLast.kind == ckSnapshot

  test "undo stack restored after redo":
    let b = buf("Hello", PieceTable)
    discard b.insertText(BufferPosition(line: 0, column: 5), " World")
    discard b.undo()
    discard b.redo()
    check b[0] == "Hello World"
    check b.undoStack.len == 1
    check b.undoStack.peekLast.kind == ckSnapshot

  test "multiple edits each create separate ckSnapshot entries":
    let b = buf("abc", PieceTable)
    discard b.insertText(BufferPosition(line: 0, column: 3), "1")
    discard b.insertText(BufferPosition(line: 0, column: 4), "2")
    discard b.deleteChar(BufferPosition(line: 0, column: 0))
    check b.undoStack.len == 3
    for i in 0 ..< b.undoStack.len:
      check b.undoStack[i].kind == ckSnapshot

  test "non-PieceTable backends still use operation-based undo":
    let b = buf("Hello", GapBuffer)
    discard b.insertText(BufferPosition(line: 0, column: 5), " World")
    check b.undoStack.len == 1
    check b.undoStack.peekLast.kind == ckInsertText

  test "lineMarkers preserved across undo/redo":
    let b = buf("line0\nline1\nline2", PieceTable)
    b.setLineMarker(1, GitChanged)
    check b.lineMarkers[1] == some(GitChanged)

    # Edit and record snapshot (captures markers with GitChanged on line 1)
    discard b.replaceLine(0, "CHANGED")
    check b[0] == "CHANGED"

    # Clear marker after edit
    b.clearLineMarker(1)
    check b.lineMarkers[1].isNone

    # Undo should restore the snapshot (which had GitChanged on line 1)
    discard b.undo()
    check b[0] == "line0"
    check b.lineMarkers[1] == some(GitChanged)

  test "a fold deleted after an edit stays deleted across its undo":
    # Folds follow the edits back rather than come back from the snapshot, so
    # an undo leaves what zd did since, as in Vim.
    let b = buf("line0\nline1\nline2\nline3", PieceTable)
    check b.foldState.addFold(0, 2)
    discard b.replaceLine(0, "CHANGED")
    b.foldState.clearFolds()
    discard b.undo()
    check b[0] == "line0"
    check b.foldState.folds.len == 0

  test "transaction creates single ckSnapshot entry":
    let b = buf("aaa\nbbb\nccc", PieceTable)
    discard b.beginTransaction("test")
    discard b.replaceLine(0, "AAA")
    discard b.replaceLine(1, "BBB")
    discard b.replaceLine(2, "CCC")
    discard b.commitTransaction()

    # Should be a single snapshot entry, not a ckTransaction
    check b.undoStack.len == 1
    check b.undoStack.peekLast.kind == ckSnapshot

    # Undo restores all three lines at once
    discard b.undo()
    check b[0] == "aaa"
    check b[1] == "bbb"
    check b[2] == "ccc"

  test "transaction redo after undo":
    let b = buf("aaa\nbbb", PieceTable)
    discard b.beginTransaction("test")
    discard b.replaceLine(0, "AAA")
    discard b.replaceLine(1, "BBB")
    discard b.commitTransaction()

    discard b.undo()
    check b[0] == "aaa"
    check b[1] == "bbb"

    discard b.redo()
    check b[0] == "AAA"
    check b[1] == "BBB"

  test "rollback uses O(1) snapshot restore":
    let b = buf("Hello\nWorld", PieceTable)
    discard b.beginTransaction("test")
    discard b.replaceLine(0, "HELLO")
    discard b.replaceLine(1, "WORLD")
    discard b.rollbackTransaction()

    check b[0] == "Hello"
    check b[1] == "World"
    # Rollback should not push anything to undo stack
    check b.undoStack.len == 0

  test "rollback preserves lineMarkers":
    let b = buf("line0\nline1", PieceTable)
    b.setLineMarker(0, GitAdded)

    discard b.beginTransaction("test")
    discard b.replaceLine(0, "CHANGED")
    b.setLineMarker(0, GitChanged)
    discard b.rollbackTransaction()

    check b[0] == "line0"
    check b.lineMarkers[0] == some(GitAdded)

  test "snapshot cursorPos tracks change position":
    let b = buf("Hello\nWorld", PieceTable)
    discard b.insertText(BufferPosition(line: 1, column: 5), "!")
    let entry = b.undoStack.peekLast
    check entry.kind == ckSnapshot
    check entry.snapshotCursorPos == BufferPosition(line: 1, column: 5)

  test "undo/redo cycle preserves content across multiple rounds":
    let b = buf("original", PieceTable)
    discard b.replaceLine(0, "modified")
    check b[0] == "modified"

    # Round 1
    discard b.undo()
    check b[0] == "original"
    discard b.redo()
    check b[0] == "modified"

    # Round 2
    discard b.undo()
    check b[0] == "original"
    discard b.redo()
    check b[0] == "modified"

    # Round 3
    discard b.undo()
    check b[0] == "original"

  test "new edit after undo clears redo stack":
    let b = buf("abc", PieceTable)
    discard b.insertText(BufferPosition(line: 0, column: 3), "1")
    discard b.undo()
    check b.redoStack.len == 1

    discard b.insertText(BufferPosition(line: 0, column: 3), "2")
    check b.redoStack.len == 0
    check b[0] == "abc2"

  test "pendingSnapshot cleared on error":
    let b = buf("Hello", PieceTable)
    # Attempt invalid operation
    let r = b.deleteChar(BufferPosition(line: 0, column: 99))
    check r.isErr
    check b.pendingSnapshot.isNone
    # Buffer should be unchanged
    check b[0] == "Hello"
    check b.undoStack.len == 0

suite "CrossBackend - diagnostics through random edits":
  proc spans(b: TextBuffer): seq[(Span, string)] =
    for source in DiagnosticSource:
      for d in b.diagnostics[source].items:
        result.add (d.span, d.message)

  proc inStartOrder(b: TextBuffer): bool =
    for source in DiagnosticSource:
      let items = b.diagnostics[source].items
      for i in 1 ..< items.len:
        if (items[i].startLine, items[i].startCol) <
            (items[i - 1].startLine, items[i - 1].startCol):
          return false
    true

  proc diagnose(b: TextBuffer, rng: var Rand) =
    for source in DiagnosticSource:
      var items: seq[BufferDiagnostic]
      for i in 0 .. rng.rand(5):
        let
          startLine = rng.rand(b.len - 1)
          endLine = startLine + rng.rand(min(2, b.len - 1 - startLine))
          startCol = rng.rand(b.getLineLen(startLine))
          endCol =
            if endLine == startLine:
              startCol + rng.rand(b.getLineLen(endLine) - startCol)
            else:
              rng.rand(b.getLineLen(endLine))
        items.add BufferDiagnostic(
          startLine: startLine,
          startCol: startCol,
          endLine: endLine,
          endCol: endCol,
          severity: bdsError,
          message: $source & $i,
        )
      b.setDiagnostics(source, items)

  proc edit(b: TextBuffer, rng: var Rand, nested = false) =
    let
      line = rng.rand(b.len - 1)
      pos = BufferPosition(line: line, column: rng.rand(b.getLineLen(line)))
    case rng.rand(if nested: 6 else: 7)
    of 0:
      discard b.insertText(pos, rng.sample(["x", "yz", "\n", "a\nb", "\n\n", " c\n"]))
    of 1:
      if pos.column < b.getLineLen(line):
        discard b.deleteChar(pos)
    of 2:
      let lastLine = line + rng.rand(min(2, b.len - 1 - line))
      let lastCol =
        if lastLine == line:
          pos.column + rng.rand(b.getLineLen(line) - pos.column)
        else:
          rng.rand(b.getLineLen(lastLine))
      discard b.deleteRange(pos, BufferPosition(line: lastLine, column: lastCol))
    of 3:
      if b.len > 1:
        discard b.deleteLine(line)
    of 4:
      discard b.insert(line, "new")
    of 5:
      if not nested and line + 1 < b.len:
        discard b.joinLines(line, rng.rand(1) + 2)
    of 6:
      let replacement = @["p", "  q"][0 ..< rng.rand(2)]
      discard b.replaceLines(
        line,
        rng.rand(min(2, b.len - line)),
        replacement,
        rows = ReplacedRows(rng.rand(2)),
      )
    else:
      if b.beginTransaction("two").isOk:
        b.edit(rng, nested = true)
        b.edit(rng, nested = true)
        discard b.commitTransaction()

  proc inBounds(b: TextBuffer): bool =
    ## An end may be the start of the line past the last, as an LSP range's is.
    for source in DiagnosticSource:
      for d in b.diagnostics[source].items:
        if d.startLine >= b.len or d.startCol > b.getLineLen(d.startLine) or
            (d.endLine, d.endCol) < (d.startLine, d.startCol) or
            (d.endLine, d.endCol) > (b.len, 0) or
            (d.endLine < b.len and d.endCol > b.getLineLen(d.endLine)):
          return false
    true

  proc shuffle(b: TextBuffer, rng: var Rand) =
    ## Random edits, undos and redos, and maybe a new report among them.
    for _ in 0 .. rng.rand(12):
      case rng.rand(5)
      of 0:
        discard b.undo()
      of 1:
        discard b.redo()
      of 2:
        if rng.rand(3) == 0:
          b.diagnose(rng)
      else:
        b.edit(rng)

  const text = "let x = foo(bar)\n  baz  \n\nqux(1, 2)\n   end"

  test "every backend moves the diagnostics alike":
    for seed in 0 ..< 300:
      var moved: seq[seq[(Span, string)]]
      for be in BufferBackend:
        var rng = initRand(seed)
        let b = buf(text, be)
        b.diagnose(rng)
        b.shuffle(rng)
        check b.inStartOrder
        check b.inBounds
        moved.add b.spans
      for spans in moved:
        check spans == moved[0]
      if moved.anyIt(it != moved[0]):
        checkpoint "seed " & $seed
        break

  for be in BufferBackend:
    test "an awaited report lands where the live one went [" & $be & "]":
      for seed in 0 ..< 300:
        var rng = initRand(seed)
        let b = buf(text, be)
        b.diagnose(rng)
        let report = b.diagnostics[dsrcLsp].items
        let awaited = b.awaitReport(dsrcSyntaxCheck)
        for _ in 0 .. rng.rand(12):
          case rng.rand(3)
          of 0:
            discard b.undo()
          of 1:
            discard b.redo()
          else:
            b.edit(rng)
        b.setDiagnostics(dsrcSyntaxCheck, report, awaited)
        check b.diagnostics[dsrcSyntaxCheck].items == b.diagnostics[dsrcLsp].items
        if b.diagnostics[dsrcSyntaxCheck].items != b.diagnostics[dsrcLsp].items:
          checkpoint "seed " & $seed
          break

    test "undoing insertions puts every diagnostic back [" & $be & "]":
      for seed in 0 ..< 300:
        var rng = initRand(seed)
        let b = buf(text, be)
        b.diagnose(rng)
        let original = b.spans
        for _ in 0 .. rng.rand(8):
          let
            line = rng.rand(b.len - 1)
            pos = BufferPosition(line: line, column: rng.rand(b.getLineLen(line)))
          if rng.rand(3) == 0:
            discard b.insert(line, "new")
          else:
            discard
              b.insertText(pos, rng.sample(["x", "yz", "\n", "a\nb", "\n\n", " c\n"]))
          check b.inStartOrder
        while b.undoStack.len > 0:
          check b.undo().isOk
        check b.spans == original
        if b.spans != original:
          checkpoint "seed " & $seed
          break

  test "a run of typing is one edit to move the diagnostics across":
    let b = buf("abc", PieceTable)
    check b.beginTransaction("insert").isOk
    for i, c in "he\nllo":
      let pos =
        if i < 3:
          BufferPosition(line: 0, column: 1 + i)
        else:
          BufferPosition(line: 1, column: i - 3)
      check b.insertText(pos, $c).isOk
    check b.commitTransaction().isOk
    check b[0] == "ahe"
    check b[1] == "llobc"
    check b.undoStack.peekLast.kind == ckSnapshot
    check b.undoStack.peekLast.snapshotEdits.len == 1

suite "CrossBackend - backend writes advance contentVersion":
  for be in BufferBackend:
    test "each write primitive advances it [" & $be & "]":
      let b = buf("ab\ncd\nef", be)
      var v = b.contentVersion
      template advanced(body: untyped) =
        body
        check b.contentVersion > v
        v = b.contentVersion

      advanced(b.backendInsertIntoLine(0, 1, "x"))
      advanced(b.backendDeleteAtLineCol(0, 0, 1))
      advanced(b.backendInsertLine(1, "new"))
      advanced(b.backendDeleteLine(1))
      advanced(b.backendReplaceLine(0, "AB"))
      advanced(b.backendReplaceLines(1, 1, ["CD", "GH"]))

    test "a replace of many rows advances it once [" & $be & "]":
      let b = buf("ab\ncd\nef", be)
      let v = b.contentVersion
      b.backendReplaceLines(0, 2, ["1", "2", "3", "4"])
      check b.contentVersion == v + 1
      b.backendReplaceLines(0, 4, ["x"])
      check b.contentVersion == v + 2

    test "a write that raises part way still advances it [" & $be & "]":
      let b = buf("ab\ncd", be)
      let v = b.contentVersion
      # Deleting line 1 fails after line 0 is already replaced.
      failBackendEditAt(2)
      expect IndexDefect:
        b.backendReplaceLines(0, 2, ["x"])
      failBackendEditAt(0)
      check b[0] == "x"
      check b.contentVersion > v
      check b.historyDrifted
