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

import
  std/[unittest, os, sequtils, strutils, tables, times, options, unicode, importutils]

import pkg/[results, celina]

import ../src/moepkg/[buffer, color, encoding, highlight, unicode_utils]
import ../src/moepkg/buffer/core {.all.}
import ../src/moepkg/buffer/highlight as buffer_highlight {.all.}
import highlight_test_helper
import search_test_helper

suite "Buffer - Trailing Empty Lines":
  test "Insert text with trailing empty lines preserves them":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello\n\n")

    check buf.len == 3
    check buf[0] == "Hello"
    check buf[1] == ""
    check buf[2] == ""

    let text = buf.getTextString()
    check text == "Hello\n\n\n" # Last empty line outputs as newline

  test "Manual line splits create empty lines":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello")
    discard buf.splitLine(BufferPosition(line: 0, column: 5)) # Enter after Hello
    discard buf.splitLine(BufferPosition(line: 1, column: 0)) # Enter on empty line

    check buf.len == 3
    check buf[0] == "Hello"
    check buf[1] == ""
    check buf[2] == ""

  test "Save and load preserves trailing empty lines":
    let testFile = getTempDir() / "moe_test_trailing.txt"

    # Create buffer with trailing empty lines
    let buf1 = newTextBuffer()
    discard buf1.insertText(BufferPosition(line: 0, column: 0), "Hello\n\n")

    # Save
    let saveResult = buf1.saveFile(testFile)
    check saveResult.get() == ()

    # Check file content
    let savedContent = readFile(testFile)
    check savedContent == "Hello\n\n\n" # Trailing empty lines preserved + endOfLine

    # Load back
    let buf2 = newTextBuffer()
    let loadResult = buf2.loadFile(testFile)
    check loadResult.get() == ()

    # Verify empty lines are preserved
    check buf2.len == 3
    check buf2[0] == "Hello"
    check buf2[1] == ""
    check buf2[2] == ""

    removeFile(testFile)

  test "endOfLine flag controls trailing newline on save":
    let testFile = getTempDir() / "moe_test_endofline.txt"

    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "Hello\n\n")

    # With endOfLine=true (default)
    check buf.endOfLine == true
    discard buf.saveFile(testFile)
    var content = readFile(testFile)
    check content.endsWith("\n")

    # With endOfLine=false - removes ONE trailing newline
    buf.endOfLine = false
    discard buf.saveFile(testFile)
    content = readFile(testFile)
    # getTextString() gives "Hello\n\n\n", removing one \n gives "Hello\n\n"
    # which still ends with \n (from the second empty line)
    check content == "Hello\n\n"
    check content.endsWith("\n") # Still ends with \n from empty line

    removeFile(testFile)

suite "Buffer - Basic Operations":
  test "newTextBuffer creates empty buffer":
    let buf = newTextBuffer()
    check buf.len == 1
    check buf[0] == ""

  test "newTextBuffer with content":
    let buf = newTextBuffer("Hello\nWorld")
    check buf.len == 2
    check buf[0] == "Hello"
    check buf[1] == "World"

  test "getLine and [] operator":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    check buf.getLine(0) == "Line1"
    check buf[1] == "Line2"
    check buf[2] == "Line3"

  test "getLineLen returns character count":
    let buf = newTextBuffer("Hello\nあいう")
    check buf.getLineLen(0) == 5
    check buf.getLineLen(1) == 3 # 3 Unicode characters

  test "charLen returns character count":
    check charLen("Hello") == 5
    check charLen("あいう") == 3
    check charLen("") == 0

  test "[][] operator for character access":
    let buf = newTextBuffer("ABC")
    check buf[0][0] == 'A'
    check buf[0][1] == 'B'
    check buf[0][2] == 'C'

suite "Buffer - Editing Operations":
  test "a multi-line insert at a line's end leaves the line as it was":
    for backend in [GapBuffer, SqrtDecomp, Rope, PieceTable]:
      let buf = newTextBuffer("abcdef", backend = backend)
      check buf.insertText(BufferPosition(line: 0, column: 6), "\nxyz").isOk
      check buf.len == 2
      check buf[0] == "abcdef"
      check buf[1] == "xyz"

  test "a multi-line insert inside a line keeps the line's halves apart":
    for backend in [GapBuffer, SqrtDecomp, Rope, PieceTable]:
      let buf = newTextBuffer("abcdef\nlast", backend = backend)
      check buf.insertText(BufferPosition(line: 0, column: 2), "12\nmid\n34").isOk
      check buf.len == 4
      check buf[0] == "ab12"
      check buf[1] == "mid"
      check buf[2] == "34cdef"
      check buf[3] == "last"

  test "a multi-line insert reports a cursor byte on a middle line":
    let buf = newTextBuffer("ab")
    let outcome = buf.insertTextEnd(
      BufferPosition(line: 0, column: 1), "x\nyéz\nw", cursorByte = 5
    )
    check outcome.isOk
    check outcome.get.cursor == BufferPosition(line: 1, column: 2)
    check outcome.get.insertEnd == BufferPosition(line: 2, column: 1)
    check buf[0] == "ax"
    check buf[2] == "wb"

  test "insertText error on invalid position":
    let buf = newTextBuffer("Hello")
    let result = buf.insertText(BufferPosition(line: 5, column: 0), "X")
    check result.isErr

  test "insertText normalizes CRLF to LF":
    let buf = newTextBuffer("")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\r\nb\r\nc")
    check buf.len == 3
    check buf[0] == "a"
    check buf[1] == "b"
    check buf[2] == "c"

  test "insertText normalizes lone CR to LF":
    let buf = newTextBuffer("")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\rb\rc")
    check buf.len == 3
    check buf[0] == "a"
    check buf[1] == "b"
    check buf[2] == "c"

  test "insertText keeps no raw CR in line content":
    let buf = newTextBuffer("")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "x\r\ny")
    check '\r' notin buf[0]
    check '\r' notin buf[1]

  test "insertText undo/redo never reintroduces CR":
    let buf = newTextBuffer("")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\r\nb")
    discard buf.undo()
    discard buf.redo()
    check buf.len == 2
    check '\r' notin buf[0]
    check '\r' notin buf[1]

  test "normalizeNewlines leaves CR-free text untouched":
    check normalizeNewlines("plain text\nwith lf") == "plain text\nwith lf"
    check normalizeNewlines("") == ""

  test "preparePastedText normalizes for a decoded buffer":
    let buf = newTextBuffer("hello")
    check buf.preparePastedText("a\r\nb\rc") == "a\nb\nc"
    check buf.preparePastedText("ok\xffbad") == "ok\uFFFDbad"

  test "preparePastedText leaves a raw buffer's bytes alone":
    # CR is a payload byte here (the low half of a UTF-16 code unit, say), and
    # so is anything invalid UTF-8: rewriting either would corrupt a file the
    # buffer has to save back verbatim.
    let buf = newTextBuffer("hello")
    buf.keepRaw = true
    check buf.preparePastedText("a\r\nb\rc") == "a\r\nb\rc"
    check buf.preparePastedText("ok\xffbad") == "ok\xffbad"

  test "deleteChar error on invalid position":
    let buf = newTextBuffer("Hello")
    let result = buf.deleteChar(BufferPosition(line: 0, column: 10))
    check result.isErr

  test "insert line at beginning":
    let buf = newTextBuffer("Line2")
    discard buf.insert(0, "Line1")
    check buf.len == 2
    check buf[0] == "Line1"
    check buf[1] == "Line2"

  test "insert line at end":
    let buf = newTextBuffer("Line1")
    discard buf.insert(1, "Line2")
    check buf.len == 2
    check buf[0] == "Line1"
    check buf[1] == "Line2"

  test "insert strips stray CR from line content":
    let buf = newTextBuffer("Line1")
    discard buf.insert(1, "Line2\r")
    check buf.len == 2
    check buf[1] == "Line2"
    check '\r' notin buf[1]

  test "replaceLine strips stray CR from line content":
    let buf = newTextBuffer("Line1\nLine2")
    discard buf.replaceLine(0, "New\rLine")
    check buf[0] == "NewLine"
    check '\r' notin buf[0]

  test "deleteLine error on invalid index":
    let buf = newTextBuffer("Line1")
    let result = buf.deleteLine(5)
    check result.isErr

  test "getTextInRange single line":
    let buf = newTextBuffer("Hello World")
    let text = buf.getTextInRange(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 4)
    )
    check text == "Hello"

  test "getTextInRange multi line":
    let buf = newTextBuffer("Hello\nWorld\nTest")
    let text = buf.getTextInRange(
      BufferPosition(line: 0, column: 3), BufferPosition(line: 2, column: 2)
    )
    check text == "lo\nWorld\nTes"

  test "getTextInRange empty final line does not fabricate a newline":
    # v-d-u on the empty final line used to duplicate the empty line because
    # getTextInRange returned "\n" for a range with no next line, and undo
    # then inserted the phantom byte.
    let buf = newTextBuffer("Line1")
    discard buf.insert(1, "")
    check buf.len == 2
    check buf[1] == ""
    let text = buf.getTextInRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 0)
    )
    check text == ""

  test "getTextInRange non-empty final line past end does not add newline":
    let buf = newTextBuffer("Line1\nLast")
    let text = buf.getTextInRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 1, column: 10)
    )
    check text == "Last"

  test "getTextInRange multi-line reaching final line does not fabricate a newline":
    let buf = newTextBuffer("Line1\nLine2\nLast")
    let text = buf.getTextInRange(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 10)
    )
    check text == "Line1\nLine2\nLast"

  test "undo of multi-line deleteRange to final line does not add phantom line":
    let buf = newTextBuffer("Line1\nLine2\nLast")
    let before = buf.len
    discard buf.deleteRange(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 10)
    )
    let u = buf.undo()
    check u.isOk
    check buf.len == before
    check buf[0] == "Line1"
    check buf[1] == "Line2"
    check buf[2] == "Last"

  test "joinLines skips separator space before ')'":
    let buf = newTextBuffer("foo(\n)")
    discard buf.joinLines(0)
    check buf.len == 1
    check buf[0] == "foo()"

  test "joinLines skips separator space before ')' with leading whitespace":
    let buf = newTextBuffer("foo(\n   )bar")
    discard buf.joinLines(0)
    check buf.len == 1
    check buf[0] == "foo()bar"

suite "Buffer - Undo/Redo":
  test "undo nothing to undo":
    let buf = newTextBuffer("Hello")
    let result = buf.undo()
    check result.isErr

  test "redo nothing to redo":
    let buf = newTextBuffer("Hello")
    let result = buf.redo()
    check result.isErr

  test "redo cleared after new change":
    let buf = newTextBuffer("Hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "!")
    discard buf.undo()

    # Make a new change
    discard buf.insertText(BufferPosition(line: 0, column: 5), "?")

    # Redo should fail
    let result = buf.redo()
    check result.isErr

suite "Buffer - Transaction":
  test "transaction groups changes for undo":
    let buf = newTextBuffer("Hello")

    discard buf.beginTransaction("test transaction")
    discard buf.insertText(BufferPosition(line: 0, column: 5), " ")
    discard buf.insertText(BufferPosition(line: 0, column: 6), "World")
    discard buf.commitTransaction()

    check buf[0] == "Hello World"

    # Single undo should revert the entire transaction
    discard buf.undo()
    check buf[0] == "Hello"

  test "rollback transaction":
    let buf = newTextBuffer("Hello")

    discard buf.beginTransaction("test")
    discard buf.insertText(BufferPosition(line: 0, column: 5), " World")
    check buf[0] == "Hello World"

    discard buf.rollbackTransaction()
    check buf[0] == "Hello"

  test "nested transaction error":
    let buf = newTextBuffer("Hello")
    discard buf.beginTransaction("outer")
    let result = buf.beginTransaction("inner")
    check result.isErr
    discard buf.commitTransaction()

suite "Buffer - isModified":
  test "new buffer is not modified":
    let buf = newTextBuffer("Hello")
    check buf.isModified == false

  test "buffer modified after edit":
    let buf = newTextBuffer("Hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "!")
    check buf.isModified == true

  test "buffer not modified after undo":
    let buf = newTextBuffer("Hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "!")
    discard buf.undo()
    check buf.isModified == false

  test "buffer modified after redo":
    let buf = newTextBuffer("Hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "!")
    discard buf.undo()
    discard buf.redo()
    check buf.isModified == true

suite "Buffer - Search":
  test "findNext wraps around":
    let buf = newTextBuffer("Hello World")
    let pos = buf.findNext("Hello", BufferPosition(line: 0, column: 5))
    check pos.isSome
    check pos.get.line == 0
    check pos.get.column == 0

  test "findNext case insensitive":
    let buf = newTextBuffer("Hello World")
    let pos =
      buf.findNext("hello", BufferPosition(line: 0, column: -1), ignorecase = true)
    check pos.isSome
    check pos.get.column == 0

  test "findPrev wraps around":
    let buf = newTextBuffer("Hello World")
    let pos = buf.findPrev("World", BufferPosition(line: 0, column: 0))
    check pos.isSome
    check pos.get.column == 6

suite "Buffer - Word Detection":
  test "isWordChar - ASCII alphanumeric and underscore":
    check 'a'.Rune.isWordChar
    check 'Z'.Rune.isWordChar
    check '0'.Rune.isWordChar
    check '9'.Rune.isWordChar
    check '_'.Rune.isWordChar

  test "isWordChar - non-word ASCII":
    check not ' '.Rune.isWordChar
    check not '\t'.Rune.isWordChar
    check not '.'.Rune.isWordChar
    check not ','.Rune.isWordChar
    check not '-'.Rune.isWordChar
    check not '('.Rune.isWordChar

  test "isWordChar - every ASCII char agrees with the Unicode rule":
    for c in 0 .. 0x7F:
      let r = Rune(c)
      check r.isWordChar == (r.isAlpha or c.char in {'0' .. '9', '_'})

  test "isWordChar - Unicode letters are word chars":
    # CJK ideographs
    check "日".runeAt(0).isWordChar
    check "本".runeAt(0).isWordChar
    check "語".runeAt(0).isWordChar
    # Hiragana / Katakana
    check "あ".runeAt(0).isWordChar
    check "ア".runeAt(0).isWordChar
    # Accented Latin
    check "é".runeAt(0).isWordChar
    check "ü".runeAt(0).isWordChar
    # Cyrillic / Greek
    check "Я".runeAt(0).isWordChar
    check "λ".runeAt(0).isWordChar

  test "isWordChar - non-ASCII digits stay non-word":
    # Digits are intentionally ASCII-only to match source-code conventions.
    # Arabic-Indic digit ٥ (U+0665) and Devanagari digit ५ (U+096B) are
    # Unicode digits but not Unicode letters, so they should NOT be word
    # characters under the current contract.
    check not "٥".runeAt(0).isWordChar
    check not "५".runeAt(0).isWordChar

  test "getWordAtPosition counts columns past multibyte characters":
    let buf = newTextBuffer("ä 日本語abc,\xFFx")
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 0)) == "ä"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 2)) == "日本語abc"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 7)) == "日本語abc"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 8)) == ""
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 10)) == "x"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 11)) == ""
    check buf.isPositionInWord(BufferPosition(line: 0, column: 4), "日本語abc")
    check not buf.isPositionInWord(BufferPosition(line: 0, column: 4), "日本語ab")

  test "getWordAtPosition on a line the caller holds":
    let line = "ä 日本語abc-x"
    check line.getWordAtPosition(0) == "ä"
    check line.getWordAtPosition(4) == "日本語abc"
    check line.getWordAtPosition(8) == ""
    check line.getWordAtPosition(9) == "x"
    check line.getWordAtPosition(10) == ""
    check line.getWordAtPosition(-1) == ""

  test "getWordAtPosition on non-word character":
    let buf = newTextBuffer("Hello World")
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 5)) == ""

  test "isPositionInWord":
    let buf = newTextBuffer("Hello World Hello")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 6), "World") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 12), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "World") == false

  test "isPositionInWord - empty word":
    let buf = newTextBuffer("Hello")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "") == false

  test "isPositionInWord - empty line":
    let buf = newTextBuffer("")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "Hello") == false

  test "isPositionInWord - invalid line":
    let buf = newTextBuffer("Hello")
    check buf.isPositionInWord(BufferPosition(line: -1, column: 0), "Hello") == false
    check buf.isPositionInWord(BufferPosition(line: 1, column: 0), "Hello") == false

  test "isPositionInWord - invalid column":
    let buf = newTextBuffer("Hello")
    check buf.isPositionInWord(BufferPosition(line: 0, column: -1), "Hello") == false
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "Hello") == false

  test "isPositionInWord - position on non-word character":
    let buf = newTextBuffer("Hello World")
    # Space between words
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "Hello") == false

  test "isPositionInWord - punctuation as separator":
    let buf = newTextBuffer("foo.bar(baz)")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "foo") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 2), "foo") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 3), "foo") == false # '.'
    check buf.isPositionInWord(BufferPosition(line: 0, column: 4), "bar") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 7), "bar") == false # '('
    check buf.isPositionInWord(BufferPosition(line: 0, column: 8), "baz") == true

  test "isPositionInWord - underscore in word":
    let buf = newTextBuffer("foo_bar baz")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "foo_bar") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 3), "foo_bar") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 6), "foo_bar") == true
    # Partial match should fail
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "foo") == false

  test "isPositionInWord - digits in word":
    let buf = newTextBuffer("var123 test")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "var123") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "var123") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "var") == false

  test "isPositionInWord - word at line boundaries":
    let buf = newTextBuffer("Hello")
    # First character
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "Hello") == true
    # Last character
    check buf.isPositionInWord(BufferPosition(line: 0, column: 4), "Hello") == true

  test "isPositionInWord - middle of word":
    let buf = newTextBuffer("Hello World")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 1), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 3), "Hello") == true

  test "isPositionInWord - multiline buffer":
    let buf = newTextBuffer("Hello\nWorld\nHello")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 1, column: 0), "World") == true
    check buf.isPositionInWord(BufferPosition(line: 2, column: 0), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 1, column: 0), "Hello") == false

  test "isPositionInWord - single character word":
    let buf = newTextBuffer("a b c")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "a") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 2), "b") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "b") == false

  test "isPositionInWord - Unicode (CJK are word chars)":
    let buf = newTextBuffer("hello世界world")
    # CJK characters are word characters via Unicode-aware isAlpha,
    # so the entire "hello世界world" is treated as a single word.
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "hello") == false
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "hello") == false
      # '世'
    check buf.isPositionInWord(BufferPosition(line: 0, column: 7), "world") == false
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "hello世界world") ==
      true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "hello世界world") ==
      true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 9), "hello世界world") ==
      true

  test "isPositionInWord - tabs and special whitespace":
    let buf = newTextBuffer("hello\tworld")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 5), "hello") == false
      # tab
    check buf.isPositionInWord(BufferPosition(line: 0, column: 6), "world") == true

  test "isPositionInWord - case sensitive":
    let buf = newTextBuffer("Hello hello")
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "Hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 0), "hello") == false
    check buf.isPositionInWord(BufferPosition(line: 0, column: 6), "hello") == true
    check buf.isPositionInWord(BufferPosition(line: 0, column: 6), "Hello") == false

suite "Buffer - Matching Paren":
  test "findMatchingParenPosition backward":
    let buf = newTextBuffer("(hello)")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 6))
    check pos.isSome
    check pos.get.column == 0

  test "findMatchingParenPosition nested":
    let buf = newTextBuffer("((inner))")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check pos.isSome
    check pos.get.column == 8

  test "findMatchingParenPosition brackets":
    let buf = newTextBuffer("[a, b, c]")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check pos.isSome
    check pos.get.column == 8

  test "findMatchingParenPosition spans a truncated lead byte":
    # 0xF0 advertises four bytes and has two, so it is one column; a walk by
    # the advertised length would run off the line and never reach the ")".
    let buf = newTextBuffer("(\xF0a)")
    check buf.getLine(0).charLen == 4
    let close = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check close.isSome
    check close.get.column == 3
    let open = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 3))
    check open.isSome
    check open.get.column == 0

  test "findMatchingParenPosition counts columns past multibyte characters":
    # Columns are characters while the scan goes by bytes: a hit after wide
    # characters must come back as a character column, on either side.
    let buf = newTextBuffer("日本(語\xFFa)x\n(\n  ä)")
    let close = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 2))
    check close == some(BufferPosition(line: 0, column: 6))
    let open = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 6))
    check open == some(BufferPosition(line: 0, column: 2))
    let below = buf.findMatchingParenPosition(BufferPosition(line: 1, column: 0))
    check below == some(BufferPosition(line: 2, column: 3))
    let above = buf.findMatchingParenPosition(BufferPosition(line: 2, column: 3))
    check above == some(BufferPosition(line: 1, column: 0))

  test "findMatchingParenPosition with the cursor past the line end":
    let buf = newTextBuffer("(a)")
    check buf.findMatchingParenPosition(BufferPosition(line: 0, column: 3)).isNone
    check buf.findMatchingParenPosition(BufferPosition(line: 0, column: -1)).isNone

  test "findMatchingParenPosition with the cursor line the caller holds":
    let buf = newTextBuffer("a(日\n)(\nx)")
    let below =
      buf.findMatchingParenPosition(BufferPosition(line: 0, column: 1), buf.getLine(0))
    check below == some(BufferPosition(line: 1, column: 0))
    let above =
      buf.findMatchingParenPosition(BufferPosition(line: 1, column: 0), buf.getLine(1))
    check above == some(BufferPosition(line: 0, column: 1))
    let same =
      buf.findMatchingParenPosition(BufferPosition(line: 2, column: 1), buf.getLine(2))
    check same == some(BufferPosition(line: 1, column: 1))
    check buf.findMatchingParenPosition(
      BufferPosition(line: 0, column: 0), buf.getLine(0)
    ).isNone

  test "findMatchingParenPosition braces":
    let buf = newTextBuffer("{key: value}")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check pos.isSome
    check pos.get.column == 11

  test "findMatchingParenPosition not on bracket":
    let buf = newTextBuffer("hello")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check pos.isNone

  test "findMatchingParenPosition unmatched":
    let buf = newTextBuffer("(hello")
    let pos = buf.findMatchingParenPosition(BufferPosition(line: 0, column: 0))
    check pos.isNone

  test "findMatchingParenPair looks before the cursor only when asked":
    let buf = newTextBuffer("(ab)x")
    let at = BufferPosition(line: 0, column: 4)
    check buf.findMatchingParenPair(at, buf.getLine(0)).isNone
    check buf.findMatchingParenPair(at, buf.getLine(0), lookBefore = true) ==
      some(
        ParenPair(
          origin: BufferPosition(line: 0, column: 3),
          match: BufferPosition(line: 0, column: 0),
        )
      )

  test "findMatchingParenPair prefers the bracket under the cursor":
    let buf = newTextBuffer("(a)(b)")
    let pair = buf.findMatchingParenPair(
      BufferPosition(line: 0, column: 3), buf.getLine(0), lookBefore = true
    )
    check pair ==
      some(
        ParenPair(
          origin: BufferPosition(line: 0, column: 3),
          match: BufferPosition(line: 0, column: 5),
        )
      )

  test "findMatchingParenPair before the cursor at the line end and start":
    let buf = newTextBuffer("日(\n)")
    # Past a multibyte character, and with the cursor past the line end.
    for column in [2, 5]:
      check buf.findMatchingParenPair(
        BufferPosition(line: 0, column: column), buf.getLine(0), lookBefore = true
      ) ==
        some(
          ParenPair(
            origin: BufferPosition(line: 0, column: 1),
            match: BufferPosition(line: 1, column: 0),
          )
        )
    check buf.findMatchingParenPair(
      BufferPosition(line: 0, column: 0), buf.getLine(0), lookBefore = true
    ).isNone
    check buf.findMatchingParenPair(
      BufferPosition(line: 1, column: 1), buf.getLine(1), lookBefore = true
    ) ==
      some(
        ParenPair(
          origin: BufferPosition(line: 1, column: 0),
          match: BufferPosition(line: 0, column: 1),
        )
      )

  test "findMatchingParenPair leaves angle brackets out when looking before":
    let buf = newTextBuffer("a < b; p->")
    let line = buf.getLine(0)
    check buf.findMatchingParenPair(
      BufferPosition(line: 0, column: 10), line, lookBefore = true
    ).isNone
    check buf.findMatchingParenPair(
      BufferPosition(line: 0, column: 2), line, lookBefore = true
    ).isNone
    # Normal still pairs them under the cursor.
    check buf.findMatchingParenPair(BufferPosition(line: 0, column: 9), line) ==
      some(
        ParenPair(
          origin: BufferPosition(line: 0, column: 9),
          match: BufferPosition(line: 0, column: 2),
        )
      )

suite "Buffer - Folding":
  test "addFold and getFoldAt":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    check buf.foldState.addFold(1, 3) == true

    let fold = buf.foldState.getFoldAt(2)
    check fold.isSome
    check fold.get.startLine == 1
    check fold.get.endLine == 3
    check fold.get.flag == ffClosed

  test "addFold overlapping fails":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    check buf.foldState.addFold(1, 3) == true
    check buf.foldState.addFold(2, 4) == false # Overlaps

  test "openFold and closeFold":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    discard buf.foldState.addFold(0, 2)

    check buf.foldState.isClosed(0) == true
    # closeFold on an already-collapsed fold is a no-op and returns false
    # (symmetric with openFold on an already-open fold).
    check buf.foldState.closeFold(1) == false
    check buf.foldState.openFold(1) == true
    check buf.foldState.isClosed(0) == false
    check buf.foldState.openFold(1) == false
    check buf.foldState.closeFold(1) == true
    check buf.foldState.isClosed(0) == true
    check buf.foldState.closeFold(1) == false

  test "deleteFold":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    discard buf.foldState.addFold(0, 2)

    check buf.foldState.folds.len == 1
    check buf.foldState.deleteFold(1) == true
    check buf.foldState.folds.len == 0

  test "isLineInCollapsedFold":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    discard buf.foldState.addFold(1, 2)

    check buf.foldState.isLineInCollapsedFold(0) == false
    check buf.foldState.isLineInCollapsedFold(1) == false # Start line
    check buf.foldState.isLineInCollapsedFold(2) == true # Inside fold
    check buf.foldState.isLineInCollapsedFold(3) == false

  test "openFoldsInRange opens every collapsed fold overlapping the range":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5\n6\n7\n8\n9")
    discard buf.foldState.addFold(0, 2, collapsed = true) # A
    discard buf.foldState.addFold(4, 6, collapsed = true) # B
    discard buf.foldState.addFold(8, 9, collapsed = true) # C
    # Range [5, 8] overlaps B (4-6) and C (8-9) but not A (0-2).
    check buf.foldState.openFoldsInRange(5, 8) == true
    check buf.foldState.isClosed(buf.foldState.foldIndexAt(0).get) == true # A untouched
    check buf.foldState.isClosed(buf.foldState.foldIndexAt(4).get) == false # B opened
    check buf.foldState.isClosed(buf.foldState.foldIndexAt(8).get) == false # C opened
    # A range overlapping no collapsed fold is a no-op.
    check buf.foldState.openFoldsInRange(3, 3) == false
    check buf.foldState.isClosed(buf.foldState.foldIndexAt(0).get) == true

  test "deleteAllFolds":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    discard buf.foldState.addFold(0, 1)
    discard buf.foldState.addFold(3, 4)

    check buf.foldState.folds.len == 2
    buf.foldState.deleteAllFolds()
    check buf.foldState.folds.len == 0

  test "formatFoldText":
    let buf = newTextBuffer("func foo() {\n  body\n}")
    discard buf.foldState.addFold(0, 2)
    let text = buf.formatFoldText(buf.foldState.folds[0])
    check text.contains("3 lines")
    check text.contains("func foo()")

  test "addFold allows nested folds":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    check buf.foldState.addFold(0, 5) == true # outer
    check buf.foldState.addFold(1, 3) == true # inner, contained
    check buf.foldState.addFold(4, 5) == true # contained, disjoint from inner
    check buf.foldState.folds.len == 3

  test "addFold rejects crossing folds":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    check buf.foldState.addFold(2, 4) == true
    check buf.foldState.addFold(1, 3) == false # crosses (2, 4)
    check buf.foldState.addFold(3, 5) == false # crosses (2, 4)

  test "addFold rejects an LSP fold that repeats an LSP fold":
    let buf = newTextBuffer("0\n1\n2\n3")
    check buf.foldState.addFold(0, 2, source = fsLsp) == true
    check buf.foldState.addFold(0, 2, source = fsLsp) == false

  test "addFold nests an LSP fold under a manual fold over the same range":
    let buf = newTextBuffer("0\n1\n2\n3")
    check buf.foldState.addFold(0, 2) == true
    check buf.foldState.addFold(0, 2, source = fsLsp) == true
    check buf.foldState.folds.len == 2

  test "addFold nests a manual fold over the same range, as Vim's zf does":
    let buf = newTextBuffer("0\n1\n2\n3")
    check buf.foldState.addFold(0, 2) == true
    check buf.foldState.addFold(0, 2) == true
    check buf.foldState.folds.len == 2

  test "addFold keeps outer fold first on tie":
    let buf = newTextBuffer("0\n1\n2\n3")
    check buf.foldState.addFold(0, 1) == true # inner added first
    check buf.foldState.addFold(0, 3) == true # outer, same startLine
    # Outer (larger endLine) must come first so lookups return it first.
    check buf.foldState.folds[0].endLine == 3
    check buf.foldState.folds[1].endLine == 1

  test "addFold tags source (manual default, lsp explicit)":
    let buf = newTextBuffer("0\n1\n2\n3")
    check buf.foldState.addFold(0, 1) == true
    check buf.foldState.folds[0].source == fsManual
    check buf.foldState.addFold(2, 3, source = fsLsp) == true
    check buf.foldState.getFoldAt(2).get.source == fsLsp

  test "foldIndexAtInnermost returns the tightest fold":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5) # outer
    discard buf.foldState.addFold(1, 3) # inner
    let idx = buf.foldState.foldIndexAtInnermost(2)
    check idx.isSome
    check buf.foldState.folds[idx.get].startLine == 1
    check buf.foldState.folds[idx.get].endLine == 3
    # A line only covered by the outer fold returns the outer fold.
    let outerIdx = buf.foldState.foldIndexAtInnermost(5)
    check outerIdx.isSome
    check buf.foldState.folds[outerIdx.get].endLine == 5

  test "openFold opens the collapsed fold drawn, the outermost":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5) # outer at idx 0
    discard buf.foldState.addFold(1, 3) # inner at idx 1
    # The outer fold hides the inner one, so it is the one opened.
    check buf.foldState.openFold(2) == true
    check buf.foldState.isClosed(0) == false
    check buf.foldState.isClosed(1) == true
    # The inner fold is drawn now and opens next.
    check buf.foldState.openFold(2) == true
    check buf.foldState.isClosed(1) == false
    check buf.foldState.openFold(2) == false

  test "closeFold closes the innermost open fold":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5, collapsed = false)
    discard buf.foldState.addFold(1, 3, collapsed = false)
    check buf.foldState.closeFold(2) == true
    check buf.foldState.isClosed(1) == true
    check buf.foldState.isClosed(0) == false
    # The inner fold is closed already, so the outer one closes next.
    check buf.foldState.closeFold(2) == true
    check buf.foldState.isClosed(0) == true
    check buf.foldState.closeFold(2) == false

  test "closeFold leaves a fold hidden in a collapsed one alone":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5, collapsed = true)
    discard buf.foldState.addFold(1, 3, collapsed = false)
    check buf.foldState.closeFold(2) == false
    check buf.foldState.isClosed(1) == false

  test "deleteFold removes the collapsed fold drawn, else the innermost":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5)
    discard buf.foldState.addFold(1, 3)
    check buf.foldState.deleteFold(2) == true
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 1 # inner remains
    discard buf.foldState.addFold(0, 5, collapsed = false)
    check buf.foldState.deleteFold(2) == true
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 0 # outer remains
    check buf.foldState.folds[0].endLine == 5

  test "zo reaches a fold made over another with the same range":
    # `Vzf` on a closed fold nests a second one with its range, as in Vim,
    # where two `zo` open both.
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5\n6")
    discard buf.foldState.addFold(2, 5)
    check buf.foldState.addFold(2, 5) == true
    check buf.foldState.openFold(2) == true
    check buf.foldState.isLineInCollapsedFold(3)
    check buf.foldState.openFold(2) == true
    check not buf.foldState.isLineInCollapsedFold(3)

  test "foldIndexAt returns the outermost fold, unlike foldIndexAtInnermost":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5) # outer
    discard buf.foldState.addFold(1, 3) # inner
    let idx = buf.foldState.foldIndexAt(2)
    check idx.isSome
    check buf.foldState.folds[idx.get].endLine == 5
    check buf.foldState.foldIndexAt(6).isNone

  test "foldIndexAtStartLine / getFoldAtStartLine only match the start line":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5) # outer
    discard buf.foldState.addFold(1, 3) # inner
    check buf.foldState.getFoldAtStartLine(0).get.endLine == 5
    check buf.foldState.getFoldAtStartLine(1).get.endLine == 3
    # A line covered by both folds but starting neither has no match.
    check buf.foldState.foldIndexAtStartLine(2).isNone
    check buf.foldState.getFoldAtStartLine(2).isNone

  test "getCollapsedFoldAt picks the collapsed fold, not merely the outermost":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5, collapsed = false) # outer, open
    discard buf.foldState.addFold(1, 3, collapsed = true) # inner, collapsed
    # The open outer fold must not shadow the collapsed inner one.
    check buf.foldState.getCollapsedFoldAt(2).get.endLine == 3
    # A line inside the open outer fold only has no collapsed fold to render.
    check buf.foldState.getCollapsedFoldAt(4).isNone
    # Collapsing the outer fold makes it win: it is hit first and covers the line.
    check buf.foldState.closeFold(0) == true
    check buf.foldState.getCollapsedFoldAt(2).get.endLine == 5

  test "getNextVisibleLine skips a collapsed fold and clamps to maxLine":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    let maxLine = buf.len - 1
    discard buf.foldState.addFold(1, 3, collapsed = true)
    check buf.foldState.getNextVisibleLine(2, maxLine) == 4
    check buf.foldState.getNextVisibleLine(1, maxLine) == 4 # start line too
    check buf.foldState.getNextVisibleLine(0, maxLine) == 0 # outside the fold
    # An open fold hides nothing, so the line is already visible.
    check buf.foldState.openFold(2) == true
    check buf.foldState.getNextVisibleLine(2, maxLine) == 2

  test "getNextVisibleLine clamps a fold reaching the last line":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    let maxLine = buf.len - 1
    discard buf.foldState.addFold(3, maxLine, collapsed = true)
    # endLine + 1 is past the buffer; the result must stay in range.
    check buf.foldState.getNextVisibleLine(4, maxLine) == maxLine

  test "applyFoldLevel closes the folds nested deeper than the level":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 5, collapsed = true)
    discard buf.foldState.addFold(1, 3, collapsed = false)
    discard buf.foldState.addFold(4, 5, collapsed = false)
    check buf.foldState.deepestNesting == 2
    buf.foldState.applyFoldLevel(1)
    check buf.foldState.closedFlags == @[false, true, true]
    buf.foldState.applyFoldLevel(2)
    check buf.foldState.closedFlags == @[false, false, false]
    buf.foldState.applyFoldLevel(0)
    check buf.foldState.closedFlags == @[true, true, true]

  test "fold lookups stay correct after an insert shifts the folds":
    # Every line-keyed lookup breaks out as soon as a fold starts past the
    # requested line, so the shift adjusters must keep folds start-line sorted.
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 1, collapsed = true)
    discard buf.foldState.addFold(3, 4, collapsed = true)

    # Insert two lines above everything: both folds shift down by 2.
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\n")
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[1].startLine == 5

    check buf.foldState.foldIndexAt(3).get == 0
    check buf.foldState.foldIndexAt(6).get == 1
    check buf.foldState.foldIndexAtStartLine(5).get == 1
    check buf.foldState.getCollapsedFoldAt(6).get.startLine == 5
    check buf.foldState.getNextVisibleLine(6, buf.len - 1) == 7
    # The gap between the two folds is still fold-free.
    check buf.foldState.foldIndexAt(4).isNone

  # Typed in Vim 9.2 (`vim -u NONE`, manual folds 1,7 and 3,6 in 12 lines,
  # then `:{range}d`), 0-based. A fold the deleted lines run past the end of
  # ends just before them, so the inner fold stays inside the outer one.
  for (first, last, want) in [
    (4, 8, @[(0, 3), (2, 3)]),
    (2, 8, @[(0, 1)]),
    (6, 8, @[(0, 5), (2, 5)]),
    (3, 4, @[(0, 4), (2, 3)]),
    (1, 2, @[(0, 4), (1, 3)]),
    (0, 1, @[(0, 4), (0, 3)]),
    (5, 5, @[(0, 5), (2, 4)]),
    (6, 6, @[(0, 5), (2, 5)]),
    (2, 5, @[(0, 2)]),
    (1, 11, @[(0, 0)]),
  ]:
    test "deleting lines " & $first & ".." & $last & " moves the folds as Vim does":
      let buf = newTextBuffer(toSeq(1 .. 12).mapIt($it).join("\n"))
      check buf.foldState.addFold(0, 6)
      check buf.foldState.addFold(2, 5)
      check buf.replaceLines(first, last - first + 1, []).isOk
      check buf.foldState.folds.mapIt((it.startLine, it.endLine)) == want

  test "fold lookups stay correct after a delete shifts the folds":
    let buf = newTextBuffer("0\n1\n2\n3\n4\n5")
    discard buf.foldState.addFold(0, 1, collapsed = true)
    discard buf.foldState.addFold(3, 4, collapsed = true)

    # Drop line 2, the gap between the folds: only the later fold moves up.
    check buf.deleteLine(2).isOk
    check buf.foldState.folds[0].startLine == 0
    check buf.foldState.folds[1].startLine == 2

    check buf.foldState.foldIndexAt(1).get == 0
    check buf.foldState.foldIndexAt(3).get == 1
    check buf.foldState.foldIndexAtStartLine(2).get == 1
    check buf.foldState.getCollapsedFoldAt(3).get.startLine == 2
    check buf.foldState.getNextVisibleLine(2, buf.len - 1) == 4

  test "appending at the end of a fold's last line adds a line below the fold":
    # The inserted line goes after the row the cursor sits on, so a fold ending
    # on that row must not stretch over it.
    let buf = newTextBuffer("0\n1\n2\n3")
    discard buf.foldState.addFold(0, 1, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 1), "\nnew").isOk
    check buf[2] == "new"
    check buf.foldState.folds[0].startLine == 0
    check buf.foldState.folds[0].endLine == 1

  test "inserting at column 0 pushes the whole fold down":
    # Nothing of the row stays put, so the fold moves with its content.
    let buf = newTextBuffer("0\n1\n2\n3")
    discard buf.foldState.addFold(1, 2, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 0), "new\n").isOk
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

  test "appending to an empty last line adds a line below the fold":
    # The insert is at column 0, but the empty line has nothing to push down, so
    # the row keeps its identity and the fold must not stretch over the new line.
    let buf = newTextBuffer("0\n\n2\n3")
    discard buf.foldState.addFold(0, 1, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 0), "\nnew").isOk
    check buf[1] == ""
    check buf[2] == "new"
    check buf.foldState.folds[0].startLine == 0
    check buf.foldState.folds[0].endLine == 1

  test "undoing a split of the last line puts the fold back":
    # The row the insert splits is the last one, so re-reading it after the
    # insert walks off the end of the buffer.
    let buf = newTextBuffer("abc\ndef")
    discard buf.foldState.addFold(1, 1, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 0), "\n").isOk
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 2

    check buf.undo().isOk
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 1
    check buf.foldState.folds[0].endLine == 1

  test "undoing a multi-line insert puts the fold back where it was":
    # The shift is replayed in reverse against the already-restored backend, so
    # the event must not re-read the line it splits.
    let buf = newTextBuffer("0\n1\n2\n3")
    discard buf.foldState.addFold(1, 2, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 0), "new\n").isOk
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

    check buf.undo().isOk
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 1
    check buf.foldState.folds[0].endLine == 2

  test "undoing an append at a fold's last line shortens it, as in Vim":
    # Vim 9.2: fold 1,2, then a charwise "\nnew" put at the end of line 2
    # leaves the fold, and u leaves 1,1.
    let buf = newTextBuffer("0\n1\n2\n3")
    discard buf.foldState.addFold(0, 1, collapsed = true)

    check buf.insertText(BufferPosition(line: 1, column: 1), "\nnew").isOk
    check buf.foldState.folds[0].endLine == 1

    check buf.undo().isOk
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 0
    check buf.foldState.folds[0].endLine == 0

suite "Buffer - Sidebar Markers":
  test "setLineMarker and getLineMarker":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.setLineMarker(1, LineMarkerKind.GitAdded)

    check buf.getLineMarker(0).isNone
    check buf.getLineMarker(1).isSome
    check buf.getLineMarker(1).get == LineMarkerKind.GitAdded
    check buf.getLineMarker(2).isNone

  test "clearLineMarker":
    let buf = newTextBuffer("Line1\nLine2")
    buf.setLineMarker(0, LineMarkerKind.GitChanged)
    buf.clearLineMarker(0)
    check buf.getLineMarker(0).isNone

  test "clearAllMarkers":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChanged)
    buf.setLineMarker(2, LineMarkerKind.GitDeleted)

    buf.clearAllMarkers()
    check buf.getLineMarker(0).isNone
    check buf.getLineMarker(1).isNone
    check buf.getLineMarker(2).isNone

  test "marker out of bounds":
    let buf = newTextBuffer("Line1")
    check buf.getLineMarker(10).isNone

  test "deleteRange multi-line preserves startLine marker (merged row)":
    # startLine's marker survives; endLine's must not slide into its slot.
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(2, LineMarkerKind.GitChanged)
    buf.setLineMarker(3, LineMarkerKind.GitDeleted)

    # Delete (1, 3)..(2, 2): merges tail of Line2 with head of Line3.
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )

    check buf.len == 3
    check buf.getLineMarker(0).get == LineMarkerKind.GitAdded
    # The marker on the surviving merged row (was line 1) must be kept.
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    # GitDeleted (was on line 3, now line 2) shifts up.
    check buf.getLineMarker(2).get == LineMarkerKind.GitDeleted

  test "deleteRange multi-line with join preserves startLine marker":
    # Multi-line-plus-join: startLine's marker survives too.
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(4, LineMarkerKind.GitAdded)

    # Delete (1, 0)..(2, endOfLine): joins Line4 up into row 1.
    let line2Len = buf[2].len
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: line2Len)
    )

    # Line2 and Line3 fully consumed, Line4 moves up into row 1 — 3 lines total.
    # Marker on startLine survives; markers below shift up by 2.
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(2).get == LineMarkerKind.GitAdded

  test "undo of multi-line deleteRange restores markers":
    # Reverse dispatch must reinsert marker slots to match savedLineMarkers.
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(2, LineMarkerKind.GitChanged)
    buf.setLineMarker(3, LineMarkerKind.GitDeleted)

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    discard buf.undo()

    check buf.len == 4
    check buf.getLineMarker(0).get == LineMarkerKind.GitAdded
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(2).get == LineMarkerKind.GitChanged
    check buf.getLineMarker(3).get == LineMarkerKind.GitDeleted

  test "redo of multi-line deleteRange re-applies marker shifts":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(3, LineMarkerKind.GitDeleted)

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    discard buf.undo()
    discard buf.redo()

    check buf.len == 3
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(2).get == LineMarkerKind.GitDeleted

  test "undo of single-line-join deleteRange restores markers":
    # Single-line-join reverse must reinsert one marker slot at startLine+1.
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(2, LineMarkerKind.GitDeleted)

    # Zero-width delete at end of Line1: endPos.column >= lineLen triggers
    # a join with the next line as a side effect.
    let line1Len = buf[0].len
    discard buf.deleteRange(
      BufferPosition(line: 0, column: line1Len),
      BufferPosition(line: 0, column: line1Len),
    )
    discard buf.undo()

    check buf.len == 3
    check buf.getLineMarker(0).get == LineMarkerKind.GitAdded
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(2).get == LineMarkerKind.GitDeleted

  test "undo of insertText with newlines restores markers":
    # Reverse must delete the slots inserted at firstAffectedRow+1..
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(2, LineMarkerKind.GitDeleted)

    # Insert "\nX\nY" at (0, 3): line 0 stays, two new lines appear at 1..2,
    # existing lines 1..2 shift down to 3..4.
    discard buf.insertText(BufferPosition(line: 0, column: 3), "\nX\nY")
    check buf.len == 5
    check buf.getLineMarker(0).get == LineMarkerKind.GitAdded
    check buf.getLineMarker(3).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(4).get == LineMarkerKind.GitDeleted

    discard buf.undo()

    check buf.len == 3
    check buf.getLineMarker(0).get == LineMarkerKind.GitAdded
    check buf.getLineMarker(1).get == LineMarkerKind.GitChangedAndDeleted
    check buf.getLineMarker(2).get == LineMarkerKind.GitDeleted

  test "clearGitMarkers drops only the git-diff kinds":
    # Called on every git diff refresh: a conflict marker it wiped would be
    # lost until the next conflict scan.
    let buf = newTextBuffer("L0\nL1\nL2\nL3\nL4")
    buf.setLineMarker(0, LineMarkerKind.GitAdded)
    buf.setLineMarker(1, LineMarkerKind.GitChanged)
    buf.setLineMarker(2, LineMarkerKind.GitDeleted)
    buf.setLineMarker(3, LineMarkerKind.GitChangedAndDeleted)
    buf.setLineMarker(4, LineMarkerKind.GitConflict)

    buf.clearGitMarkers()

    for line in 0 .. 3:
      check buf.getLineMarker(line).isNone
    # GitConflict is not a diff kind: it marks conflict blocks in the file.
    check buf.getLineMarker(4).get == LineMarkerKind.GitConflict

  test "isGitChangeMarker covers the diff kinds only":
    for kind in [GitAdded, GitChanged, GitDeleted, GitChangedAndDeleted]:
      check kind.isGitChangeMarker
    for kind in [
      GitConflict, SyntaxError, SyntaxWarning, SessionModified, SessionInserted,
      Bookmark,
    ]:
      check not kind.isGitChangeMarker

suite "Buffer - snapRangeToFolds":
  # Widening a line range over the closed folds it touches is what keeps every
  # edit path off hidden lines, so it is tested on the fold state directly.
  proc stateWith(folds: seq[(int, int, bool)]): FoldState =
    var st = initFoldState()
    for (s, e, collapsed) in folds:
      check st.addFold(s, e, collapsed = collapsed)
    st

  test "a range touching no fold is returned unchanged":
    let st = stateWith(@[(5, 8, true)])
    check st.snapRangeToFolds(0, 2) == (0, 2)

  test "an open fold does not widen the range":
    let st = stateWith(@[(1, 5, false)])
    check st.snapRangeToFolds(2, 2) == (2, 2)

  test "a range starting inside a closed fold widens to its bounds":
    let st = stateWith(@[(1, 5, true)])
    check st.snapRangeToFolds(3, 3) == (1, 5)

  test "widening covers an enclosing fold, not just the innermost one":
    # The innermost fold is found first; widening to it then reaches the outer
    # fold, which must widen the range again.
    let st = stateWith(@[(0, 10, true), (2, 4, true)])
    check st.snapRangeToFolds(3, 3) == (0, 10)

  test "an open outer fold does not widen past a closed inner one":
    let st = stateWith(@[(0, 10, false), (2, 4, true)])
    check st.snapRangeToFolds(3, 3) == (2, 4)

  test "a range spanning two closed folds widens over both":
    let st = stateWith(@[(1, 3, true), (6, 9, true)])
    check st.snapRangeToFolds(2, 7) == (1, 9)

  test "widening keeps going while the range keeps growing":
    # Widening to the inner fold reaches the outer one, whose bounds then pull in
    # the second inner fold as well.
    let st = stateWith(@[(0, 10, true), (2, 4, true), (7, 9, true)])
    check st.snapRangeToFolds(3, 3) == (0, 10)

  test "a reversed range is normalized before widening":
    let st = stateWith(@[(1, 5, true)])
    check st.snapRangeToFolds(4, 2) == (1, 5)

  test "an empty fold state leaves every range alone":
    let st = initFoldState()
    check st.snapRangeToFolds(3, 7) == (3, 7)

  test "endsInCollapsedFold reports an end on a fold's boundary line":
    # snapRangeToFolds returns such a range unchanged, so "the range widened" is
    # not a usable test for "a closed fold is in play".
    let st = stateWith(@[(2, 5, true)])
    check st.snapRangeToFolds(2, 6) == (2, 6)
    check st.endsInCollapsedFold(2, 6)
    check st.endsInCollapsedFold(1, 5)

  test "endsInCollapsedFold ignores a fold the range only contains":
    let st = stateWith(@[(2, 5, true)])
    check not st.endsInCollapsedFold(1, 6)

  test "endsInCollapsedFold ignores open folds and untouched ones":
    let st = stateWith(@[(1, 5, false), (8, 9, true)])
    check not st.endsInCollapsedFold(0, 6)
    check st.endsInCollapsedFold(6, 8)

  test "endsInCollapsedFold normalizes a reversed range":
    let st = stateWith(@[(1, 5, true)])
    check st.endsInCollapsedFold(6, 2)

suite "Buffer - Row-ref subscribers dispatch (folds/bookmarks)":
  # Guards the refactor's promise that folds, bookmarks, lineMarkers, and
  # modifiedLines all follow the same edits through `followChange`. The marker
  # suite above covers the per-line-array half; these cover the row-reference
  # half.

  test "an insert that merged a character leaves what is on the row in place":
    # The pasted bytes complete a lead byte left waiting on the line, so a
    # column before the insertion point changes and the row no longer maps by
    # a column shift. Taking one would move every diagnostic on the row three
    # columns right, and undo would take three columns back off coordinates
    # that never moved.
    let buf = newTextBuffer("\xF0ab")
    buf.setDiagnostics(dsrcLsp, @[BufferDiagnostic(startCol: 2, endCol: 3)])
    template columns(): untyped =
      buf.diagnostics[dsrcLsp].items.mapIt((it.startCol, it.endCol))

    discard buf.insertText(BufferPosition(line: 0, column: 1), "\x9F\x98\x81")
    check buf.getLine(0).charLen == 3
    check columns() == @[(2, 3)]

    discard buf.undo()
    check buf.getLine(0) == "\xF0ab"
    check columns() == @[(2, 3)]

  test "an insert within a line leaves the named marks in place, as Vim does":
    let buf = newTextBuffer("AB")
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 1))

    discard buf.insertText(BufferPosition(line: 0, column: 1), "xy")
    check buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 1))

  test "a delete that merged a character leaves what is on the row in place":
    # Mirror of the insert case: removing the byte lets 0xF0 complete over what
    # followed the hole, so a column before the deletion point changes and the
    # row no longer maps by a column shift. Re-deriving the shift from the
    # deleted text would take one column where the row actually lost four.
    let buf = newTextBuffer("\xF0a\x9F\x98\x81b")
    check buf.getLine(0).charLen == 6
    buf.setDiagnostics(dsrcLsp, @[BufferDiagnostic(startCol: 5, endCol: 6)])
    template columns(): untyped =
      buf.diagnostics[dsrcLsp].items.mapIt((it.startCol, it.endCol))

    discard buf.deleteChar(BufferPosition(line: 0, column: 1))
    check buf.getLine(0).charLen == 2
    check columns() == @[(5, 6)]

    discard buf.undo()
    check buf.getLine(0) == "\xF0a\x9F\x98\x81b"
    check columns() == @[(5, 6)]

  test "a delete within a line leaves the named marks in place, as Vim does":
    let buf = newTextBuffer("ABCD")
    buf.namedMarks['a'] = some(BufferPosition(line: 0, column: 3))

    discard buf.deleteChar(BufferPosition(line: 0, column: 1))
    check buf.namedMarks['a'] == some(BufferPosition(line: 0, column: 3))

  test "fold shifts down after ckInsertText with newlines":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    check buf.foldState.addFold(2, 3) == true

    # Insert two newlines before the fold; fold rows must slide down by 2.
    discard buf.insertText(BufferPosition(line: 0, column: 3), "\nX\nY")
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 4
    check buf.foldState.folds[0].endLine == 5

  test "fold shifts up after multi-line deleteRange (non-join)":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    check buf.foldState.addFold(3, 4) == true

    # Delete (1, 3)..(2, 2): drops one physical row, fold at 3..4 → 2..3.
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

  test "fold shifts up by two after multi-line deleteRange with join":
    # Regression guard for the undercount-by-one bug the refactor fixed:
    # the join case drops (endLine - startLine + 1) rows, not (endLine - startLine).
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5\nLine6")
    check buf.foldState.addFold(4, 5) == true

    let line2Len = buf[2].len
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: line2Len)
    )
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

  test "undo of multi-line deleteRange restores fold position":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    check buf.foldState.addFold(3, 4) == true

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    discard buf.undo()
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 3
    check buf.foldState.folds[0].endLine == 4

  test "redo of multi-line deleteRange re-applies fold shift":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    check buf.foldState.addFold(3, 4) == true

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    discard buf.undo()
    discard buf.redo()
    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

  test "fold shifts on top-level insert(lineIndex)":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    check buf.foldState.addFold(1, 2) == true

    discard buf.insert(0, "New")
    check buf.foldState.folds[0].startLine == 2
    check buf.foldState.folds[0].endLine == 3

  test "fold shifts on top-level deleteLine":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    check buf.foldState.addFold(2, 3) == true

    discard buf.deleteLine(0)
    check buf.foldState.folds[0].startLine == 1
    check buf.foldState.folds[0].endLine == 2

  test "joining onto an empty line keeps it, and undo keeps it too":
    # The empty line stays and the next one leaves, as in Vim, though the text
    # alone would allow either; undo has to put back the one that left, not
    # push the empty line down.
    let buf = newTextBuffer("\nabc\ndef")
    buf.toggleBookmark(0)
    buf.toggleBookmark(2)

    check buf.deleteRange(
      BufferPosition(line: 0, column: 0), BufferPosition(line: 0, column: 0)
    ).isOk
    check buf.getLine(0) == "abc"
    check buf.bookmarks == @[0, 1]

    check buf.undo().isOk
    check buf.bookmarks == @[0, 2]

  test "a split at the start of a line pushes it down, and undo brings it up":
    let buf = newTextBuffer("abc\ndef")
    buf.toggleBookmark(1)

    check buf.insertText(BufferPosition(line: 1, column: 0), "x\n").isOk
    check buf.getLine(2) == "def"
    check buf.bookmarks == @[2]

    check buf.undo().isOk
    check buf.bookmarks == @[1]

  test "bookmark shifts down after ckInsertText with newlines":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.toggleBookmark(2)

    discard buf.insertText(BufferPosition(line: 0, column: 3), "\nX\nY")
    check buf.bookmarks == @[4]

  test "bookmark shifts up after multi-line deleteRange (non-join)":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.toggleBookmark(3)

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    check buf.bookmarks == @[2]

  test "bookmark shifts up by two after multi-line deleteRange with join":
    # Regression guard for the undercount-by-one bug (bookmark twin of the fold test).
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4\nLine5")
    buf.toggleBookmark(4)

    let line2Len = buf[2].len
    discard buf.deleteRange(
      BufferPosition(line: 1, column: 0), BufferPosition(line: 2, column: line2Len)
    )
    check buf.bookmarks == @[2]

  test "undo of multi-line deleteRange restores bookmark position":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.toggleBookmark(3)

    discard buf.deleteRange(
      BufferPosition(line: 1, column: 3), BufferPosition(line: 2, column: 2)
    )
    discard buf.undo()
    check buf.bookmarks == @[3]

  test "bookmark shifts on top-level insert(lineIndex)":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.toggleBookmark(1)

    discard buf.insert(0, "New")
    check buf.bookmarks == @[2]

  test "bookmark shifts on top-level deleteLine":
    let buf = newTextBuffer("Line1\nLine2\nLine3\nLine4")
    buf.toggleBookmark(2)

    discard buf.deleteLine(0)
    check buf.bookmarks == @[1]

suite "Buffer - Unicode":
  test "insertText Unicode":
    let buf = newTextBuffer("こんにちは")
    discard buf.insertText(BufferPosition(line: 0, column: 5), "世界")
    check buf[0] == "こんにちは世界"

  test "deleteChar Unicode":
    let buf = newTextBuffer("あいうえお")
    discard buf.deleteChar(BufferPosition(line: 0, column: 2))
    check buf[0] == "あいえお"

  test "getWordAtPosition Unicode":
    let buf = newTextBuffer("hello世界test")
    # Japanese characters ARE word characters via Unicode-aware isAlpha,
    # so the whole "hello世界test" is a single word.
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 0)) == "hello世界test"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 5)) == "hello世界test"
    check buf.getWordAtPosition(BufferPosition(line: 0, column: 7)) == "hello世界test"

  test "findNext Unicode":
    let buf = newTextBuffer("日本語テスト日本語")
    # String: 日(0)本(1)語(2)テ(3)ス(4)ト(5)日(6)本(7)語(8)
    # findNext from column 0 finds second occurrence at column 6
    let pos = buf.findNext("日本語", BufferPosition(line: 0, column: 0))
    check pos.isSome
    check pos.get.column == 6

suite "Buffer - File Operations":
  test "loadFile non-existent creates empty buffer":
    let buf = newTextBuffer()
    let testFile = getTempDir() / "moe_test_nonexistent_" & $epochTime() & ".txt"
    let result = buf.loadFile(testFile)
    check result.isOk
    check buf.len == 1
    check buf[0] == ""

  test "isModified false after save":
    let testFile = getTempDir() / "moe_test_modified.txt"
    let buf = newTextBuffer("Hello")
    discard buf.insertText(BufferPosition(line: 0, column: 5), " World")
    check buf.isModified == true

    discard buf.saveFile(testFile)
    check buf.isModified == false

    removeFile(testFile)

suite "Buffer - isExternallyModified":
  test "Returns false when buffer has no file path":
    let buf = newTextBuffer("hello")
    check not buf.isExternallyModified()

  test "Returns false when file does not exist":
    let buf = newTextBuffer("hello", some(getTempDir() / "nonexistent_test_file_12345"))
    buf.applyFileStamp(presentStamp(getTime(), 0))
    check not buf.isExternallyModified()

  test "Returns false when the file was never looked at":
    let path = getTempDir() / "test_isExternallyModified_none.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer("hello", some(path))
    buf.applyFileStamp(FileStamp(observed: fileNeverObserved))
    check not buf.isExternallyModified()

  test "Returns false when file has not been modified":
    let path = getTempDir() / "test_isExternallyModified_unmodified.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check not buf.isExternallyModified()

  test "Returns true when file is modified externally":
    let path = getTempDir() / "test_isExternallyModified_modified.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)

    # Baseline against the past so any write will be newer
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "modified")

    check buf.isExternallyModified()

suite "Buffer - file entity stamps":
  test "Stamps of one file through two spellings compare equal":
    when defined(posix):
      let dir = getTempDir() / "moe_test_stamp_entity"
      createDir(dir)
      let path = dir / "real.txt"
      let link = dir / "link.txt"
      writeFile(path, "hello")
      createSymlink(path, link)
      defer:
        removeFile(link)
        removeFile(path)
        removeDir(dir)

      check captureFileStamp(path) == captureFileStamp(link)
    else:
      skip()

  test "Same stat halves on another inode compare as changed":
    let a = presentStamp(fromUnix(100), 8, 1, 11)
    check a == presentStamp(fromUnix(100), 8, 1, 11)
    check a != presentStamp(fromUnix(100), 8, 1, 12)
    check a != presentStamp(fromUnix(100), 8, 2, 11)

  test "A replacement reusing timestamp and size reads as changed":
    # Same size and mtime on another inode must still count as changed.
    let dir = getTempDir() / "moe_test_stamp_replacement"
    createDir(dir)
    let path = dir / "file.txt"
    let other = dir / "other.txt"
    writeFile(path, "AAAA")
    defer:
      removeFile(path)
      removeFile(other)
      removeDir(dir)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check not buf.isExternallyModified()

    writeFile(other, "BBBB")
    setLastModificationTime(other, buf.fileBaseline.modTime)
    moveFile(other, path)

    check buf.isExternallyModified()

suite "Buffer - a file that could not be looked at":
  test "The refusal says the file could not be checked, not that it was unread":
    # Bytes were read; an unverified file must not be reported as never read.
    let path = getTempDir() / "moe_test_unverified_file.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    buf.applyFileStamp(FileStamp(observed: fileNeverObserved))

    let refusal = buf.writeRefusal(path)
    check refusal == writeRefusedUnverifiedFile
    check refusal.message == UnverifiedFileErrorMsg

  test "It is allowed when there is nothing at the path to lose":
    let path = getTempDir() / "moe_test_unverified_file_absent.txt"
    removeFile(path)

    let buf = newTextBuffer("hello", some(path))
    buf.applyFileStamp(FileStamp(observed: fileNeverObserved))
    check buf.writeRefusal(path) == writeAllowed

suite "Buffer - write gate existence":
  test "Save-as to a directory is refused, not attempted":
    let dirPath = getTempDir() / "moe_test_gate_dir_exists"
    createDir(dirPath)
    defer:
      removeDir(dirPath)

    let src = getTempDir() / "moe_test_gate_dir_src.txt"
    writeFile(src, "hello")
    defer:
      removeFile(src)

    let buf = newTextBuffer()
    discard buf.loadFile(src)
    check buf.writeRefusal(dirPath) == writeRefusedTargetExists
    let gate = buf.writeGate(dirPath)
    check gate.refusal == writeRefusedTargetExists
    check not gate.expectAbsent

  test "Save-as to an absent path carries the absent premise":
    let target = getTempDir() / "moe_test_gate_absent_premise.txt"
    removeFile(target)

    let src = getTempDir() / "moe_test_gate_absent_src.txt"
    writeFile(src, "hello")
    defer:
      removeFile(src)

    let buf = newTextBuffer()
    discard buf.loadFile(src)
    let gate = buf.writeGate(target)
    check gate.refusal == writeAllowed
    check gate.expectAbsent

suite "Buffer - write gate own file vs save-as":
  test "Saving through a symlink alias is the buffer's own file":
    # Own vs save-as is the file, not the typed path.
    when defined(posix):
      let dir = getTempDir() / "moe_test_gate_own_alias"
      createDir(dir)
      defer:
        removeDir(dir)
      let real = dir / "real.txt"
      let link = dir / "link.txt"
      writeFile(real, "hello")
      createSymlink(real, link)

      let buf = newTextBuffer()
      discard buf.loadFile(link)
      let gate = buf.writeGate(real)
      check gate.refusal == writeAllowed
      check not gate.expectAbsent
      check buf.writeRefusal(real) == writeAllowed
    else:
      skip()

suite "Buffer - vanished file save":
  test ":w recreates a file that disappeared after load":
    let path = getTempDir() / "moe_test_vanished_recreate.txt"
    writeFile(path, "hello")
    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    removeFile(path)

    let gate = buf.writeGate(path)
    check gate.refusal == writeAllowed
    check gate.expectAbsent
    let res = buf.saveFile(path, checkExternalMod = true)
    check res.isOk
    check readFile(path) == buf.getFileContent
    removeFile(path)

  test "a file that appears after vanish is refused":
    # Baseline present, then gone, then a different file: diskChanged.
    let path = getTempDir() / "moe_test_vanished_then_appeared.txt"
    writeFile(path, "hello")
    let buf = newTextBuffer()
    discard buf.loadFile(path)
    removeFile(path)
    writeFile(path, "someone else's bytes")
    defer:
      removeFile(path)

    check buf.diskChangeSince == diskChanged
    check buf.writeRefusal(path) == writeRefusedChangedOnDisk
    let res = buf.saveFile(path, checkExternalMod = true)
    check res.isErr
    check readFile(path) == "someone else's bytes"

suite "Buffer - saveFile external modification guard":
  test "Refuses save when checkExternalMod and file changed externally":
    let path = getTempDir() / "moe_test_saveFile_toctou_refuse.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)

    # Simulate external modification after load.
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "external change")

    discard buf.insertText(BufferPosition(line: 0, column: 0), "mine ")
    let res = buf.saveFile(path, checkExternalMod = true)
    check res.isErr
    check res.error == ExternalModErrorMsg
    # On-disk content must be left untouched.
    check readFile(path) == "external change"

  test "Default save ignores external modification":
    let path = getTempDir() / "moe_test_saveFile_toctou_default.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "external change")

    # checkExternalMod defaults to false, so the write proceeds.
    let res = buf.saveFile(path)
    check res.isOk

  test "checkExternalMod does not block save-as to a different path":
    let original = getTempDir() / "moe_test_saveFile_toctou_orig.txt"
    let target = getTempDir() / "moe_test_saveFile_toctou_target.txt"
    writeFile(original, "hello")
    defer:
      removeFile(original)
      if fileExists(target):
        removeFile(target)

    let buf = newTextBuffer()
    discard buf.loadFile(original)
    # The original file changes externally...
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(original, "external change")

    # ...but we are saving to a different path, so it must not be blocked.
    let res = buf.saveFile(target, checkExternalMod = true)
    check res.isOk
    check fileExists(target)

  test "checkExternalMod guards a save-as that names the buffer's own file":
    # `:w ./a.txt` writes the file the buffer already holds, so it must be
    # refused like a bare `:w`. Compared as strings the two spellings differ
    # and the guard never fired.
    let name = "moe_test_saveFile_toctou_alias.txt"
    let path = getTempDir() / name
    # Built by hand rather than with `/`, which collapses `.` as it joins.
    let alias = getTempDir() & "." & $DirSep & name
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)

    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "external change")

    discard buf.insertText(BufferPosition(line: 0, column: 0), "mine ")
    let res = buf.saveFile(alias, checkExternalMod = true)
    check res.isErr
    check res.error == ExternalModErrorMsg
    check readFile(path) == "external change"

suite "Buffer - save-as drops the syntax check":
  proc seedCheck(buf: TextBuffer, line = 0) =
    buf.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: line, endLine: line, severity: bdsError)],
    )

  test "Saving under another path drops the check of the old one":
    let original = getTempDir() / "moe_test_saveas_diag_orig.nim"
    let target = getTempDir() / "moe_test_saveas_diag_target.txt"
    writeFile(original, "hello")
    defer:
      removeFile(original)
      if fileExists(target):
        removeFile(target)

    let buf = newTextBuffer()
    discard buf.loadFile(original)
    buf.seedCheck()

    check buf.saveFile(target).isOk
    check buf.diagnostics[dsrcSyntaxCheck].items.len == 0

  test "Saving under another path drops a check still running on the old one":
    let original = getTempDir() / "moe_test_saveas_check_orig.nim"
    let target = getTempDir() / "moe_test_saveas_check_target.txt"
    writeFile(original, "hello")
    defer:
      removeFile(original)
      if fileExists(target):
        removeFile(target)

    let buf = newTextBuffer()
    discard buf.loadFile(original)
    let awaited = buf.awaitReport(dsrcSyntaxCheck)

    check buf.saveFile(target).isOk
    check not buf.setDiagnostics(
      dsrcSyntaxCheck, @[BufferDiagnostic(startLine: 0, endLine: 0)], awaited
    )
    check buf.diagnostics[dsrcSyntaxCheck].items.len == 0

  test "Saving the same file under another spelling keeps the check":
    let name = "moe_test_saveas_diag_alias.nim"
    let path = getTempDir() / name
    # Built by hand rather than with `/`, which collapses `.` as it joins.
    let alias = getTempDir() & "." & $DirSep & name
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    buf.seedCheck()

    check buf.saveFile(alias).isOk
    check buf.diagnostics[dsrcSyntaxCheck].items.len == 1

  for backend in [GapBuffer, PieceTable]:
    test "Undo and redo do not bring the dropped check back [" & $backend & "]":
      let target = getTempDir() / "moe_test_saveas_diag_undo.txt"
      defer:
        if fileExists(target):
          removeFile(target)
      let buf = newTextBuffer(
        "a\nb\nc", some(getTempDir() / "moe_test_saveas_diag_undo.nim"), backend
      )
      buf.setLineMarker(2, LineMarkerKind.GitChanged)
      buf.seedCheck(2)
      check buf.insert(0, "new").isOk

      check buf.saveFile(target).isOk
      check buf.undo().isOk
      check buf.getLineMarker(2) == some(LineMarkerKind.GitChanged)
      check buf.diagnosticMarker(2).isNone
      check buf.redo().isOk
      check buf.getLineMarker(3) == some(LineMarkerKind.GitChanged)
      check buf.diagnosticMarker(3).isNone

suite "Buffer - diagnostics redraw":
  test "The same report again leaves the decorations and highlight alone":
    let buf = newTextBuffer("abc\n")
    let item = BufferDiagnostic(endCol: 1, severity: bdsError, message: "x")
    buf.setDiagnostics(dsrcLsp, @[item], owner = "nim")
    buf.highlightNeedsUpdate = false
    let drawn = buf.decorationVersion

    check buf.setDiagnostics(dsrcLsp, @[item], owner = "nim")
    check buf.decorationVersion == drawn
    check not buf.highlightNeedsUpdate

    buf.setDiagnostics(dsrcLsp, @[], owner = "nim")
    check buf.decorationVersion != drawn
    check buf.highlightNeedsUpdate

suite "Buffer - reloadFile":
  test "A load forgets the server of its diagnostics":
    let path = getTempDir() / "moe_test_load_diag_state.txt"
    writeFile(path, "a\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    buf.setDiagnostics(dsrcLsp, @[BufferDiagnostic()], owner = "nim")

    check buf.loadFile(path).isOk

    check buf.diagnostics[dsrcLsp].owner == ""

  test "Returns error when buffer has no file path":
    let buf = newTextBuffer("hello")
    let res = buf.reloadFile()
    check res.isErr

  test "Reloads file content from disk":
    let path = getTempDir() / "test_reloadFile.txt"
    writeFile(path, "original")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf[0] == "original"

    writeFile(path, "updated")
    let res = buf.reloadFile()
    check res.isOk
    check buf[0] == "updated"

  test "Updates the baseline after reload":
    let path = getTempDir() / "test_reloadFile_modtime.txt"
    writeFile(path, "v1")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)

    # Force old timestamp
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "v2")

    check buf.isExternallyModified()
    discard buf.reloadFile()
    check not buf.isExternallyModified()

suite "Buffer - externalModWarned":
  test "externalModWarned does not affect isExternallyModified":
    let path = getTempDir() / "test_externalModWarned_doesnt_mask.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)

    # Simulate external modification
    buf.applyFileStamp(presentStamp(getTime() - initDuration(seconds = 2), 0))
    writeFile(path, "modified")

    buf.externalModWarned = true
    # isExternallyModified should still return true even when warned
    check buf.isExternallyModified()

  test "loadFile resets externalModWarned":
    let path = getTempDir() / "test_externalModWarned_load.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    buf.externalModWarned = true
    discard buf.loadFile(path)
    check buf.externalModWarned == false

  test "saveFile resets externalModWarned":
    let path = getTempDir() / "test_externalModWarned_save.txt"
    defer:
      removeFile(path)

    let buf = newTextBuffer("hello")
    buf.externalModWarned = true
    discard buf.saveFile(path)
    check buf.externalModWarned == false

  test "loadFile resets externalDeleteWarned":
    let path = getTempDir() / "test_externalDeleteWarned_load.txt"
    writeFile(path, "hello")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    buf.externalDeleteWarned = true
    discard buf.loadFile(path)
    check buf.externalDeleteWarned == false

  test "saveFile resets externalDeleteWarned":
    let path = getTempDir() / "test_externalDeleteWarned_save.txt"
    defer:
      removeFile(path)

    let buf = newTextBuffer("hello")
    buf.externalDeleteWarned = true
    discard buf.saveFile(path)
    check buf.externalDeleteWarned == false

suite "Git Change Navigation - findNextGitChange":
  test "No markers at all":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1\nline2\nline3\n")
    check buf.findNextGitChange(0).isNone

  test "Find next change from unmarked line":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\n")
    buf.setLineMarker(2, GitAdded)
    buf.setLineMarker(3, GitAdded)
    let result = buf.findNextGitChange(0)
    check result.isSome
    check result.get == 2

  test "Skip current change block":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\nf\ng\n")
    buf.setLineMarker(1, GitChanged)
    buf.setLineMarker(2, GitChanged)
    buf.setLineMarker(5, GitAdded)
    let result = buf.findNextGitChange(1)
    check result.isSome
    check result.get == 5

  test "No more changes after current block":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.setLineMarker(1, GitAdded)
    buf.setLineMarker(2, GitAdded)
    check buf.findNextGitChange(1).isNone

  test "Mixed marker types":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\n")
    buf.setLineMarker(0, GitDeleted)
    buf.setLineMarker(3, GitChangedAndDeleted)
    let result = buf.findNextGitChange(0)
    check result.isSome
    check result.get == 3

  test "Conflict markers are ignored":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.setLineMarker(1, GitConflict)
    buf.setLineMarker(3, GitAdded)
    let result = buf.findNextGitChange(0)
    check result.isSome
    check result.get == 3

suite "Git Change Navigation - findPrevGitChange":
  test "No markers at all":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "line1\nline2\nline3\n")
    check buf.findPrevGitChange(2).isNone

  test "Find previous change block":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\n")
    buf.setLineMarker(1, GitAdded)
    buf.setLineMarker(2, GitAdded)
    let result = buf.findPrevGitChange(4)
    check result.isSome
    check result.get == 1

  test "Jump to start of previous block":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\nf\ng\n")
    buf.setLineMarker(1, GitChanged)
    buf.setLineMarker(2, GitChanged)
    buf.setLineMarker(3, GitChanged)
    buf.setLineMarker(5, GitAdded)
    let result = buf.findPrevGitChange(5)
    check result.isSome
    check result.get == 1

  test "No previous change":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.setLineMarker(2, GitAdded)
    check buf.findPrevGitChange(2).isNone

  test "Skip current block backwards":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\ne\nf\n")
    buf.setLineMarker(0, GitDeleted)
    buf.setLineMarker(3, GitChanged)
    buf.setLineMarker(4, GitChanged)
    let result = buf.findPrevGitChange(3)
    check result.isSome
    check result.get == 0

  test "From line 0 returns none":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\n")
    buf.setLineMarker(0, GitAdded)
    check buf.findPrevGitChange(0).isNone

suite "Buffer - Bookmarks - toggleBookmark":
  test "Toggle on empty buffer adds bookmark":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.toggleBookmark(1)
    check buf.bookmarks == @[1]

  test "Toggle same line twice removes bookmark":
    let buf = newTextBuffer("Line1\nLine2\nLine3")
    buf.toggleBookmark(1)
    buf.toggleBookmark(1)
    check buf.bookmarks.len == 0

  test "Multiple bookmarks are sorted":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(3)
    buf.toggleBookmark(0)
    buf.toggleBookmark(4)
    buf.toggleBookmark(1)
    check buf.bookmarks == @[0, 1, 3, 4]

  test "Toggle middle bookmark removes only that one":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(0)
    buf.toggleBookmark(2)
    buf.toggleBookmark(4)
    buf.toggleBookmark(2)
    check buf.bookmarks == @[0, 4]

suite "Buffer - Bookmarks - hasBookmark":
  test "hasBookmark returns true for bookmarked line":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    check buf.hasBookmark(1) == true

  test "hasBookmark returns false for non-bookmarked line":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    check buf.hasBookmark(0) == false
    check buf.hasBookmark(2) == false

  test "hasBookmark returns false on empty bookmarks":
    let buf = newTextBuffer("a\nb\nc")
    check buf.hasBookmark(0) == false

suite "Buffer - Bookmarks - clearBookmarks":
  test "clearBookmarks removes all bookmarks":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(0)
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    buf.clearBookmarks()
    check buf.bookmarks.len == 0

  test "clearBookmarks on empty is no-op":
    let buf = newTextBuffer("a\nb")
    buf.clearBookmarks()
    check buf.bookmarks.len == 0

suite "Buffer - Bookmarks - findNextBookmark":
  test "Find next bookmark after current line":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    check buf.findNextBookmark(0) == some(1)
    check buf.findNextBookmark(1) == some(3)
    check buf.findNextBookmark(2) == some(3)

  test "Wraps around to first bookmark":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    check buf.findNextBookmark(3) == some(1)
    check buf.findNextBookmark(4) == some(1)

  test "Single bookmark always returns it":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    check buf.findNextBookmark(0) == some(1)
    check buf.findNextBookmark(1) == some(1) # wraps to self
    check buf.findNextBookmark(2) == some(1)

  test "No bookmarks returns none":
    let buf = newTextBuffer("a\nb\nc")
    check buf.findNextBookmark(0).isNone

suite "Buffer - Bookmarks - findPrevBookmark":
  test "Find prev bookmark before current line":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    check buf.findPrevBookmark(4) == some(3)
    check buf.findPrevBookmark(3) == some(1)
    check buf.findPrevBookmark(2) == some(1)

  test "Wraps around to last bookmark":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    check buf.findPrevBookmark(1) == some(3)
    check buf.findPrevBookmark(0) == some(3)

  test "Single bookmark always returns it":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    check buf.findPrevBookmark(2) == some(1)
    check buf.findPrevBookmark(1) == some(1) # wraps to self
    check buf.findPrevBookmark(0) == some(1)

  test "No bookmarks returns none":
    let buf = newTextBuffer("a\nb\nc")
    check buf.findPrevBookmark(0).isNone

suite "Buffer - Bookmarks - adjustBookmarksForInsert":
  test "Insert before bookmarks shifts them":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    buf.adjustBookmarksForInsert(0)
    check buf.bookmarks == @[2, 4]

  test "Insert at bookmark line shifts it":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    buf.adjustBookmarksForInsert(1)
    check buf.bookmarks == @[2]

  test "Insert after bookmarks does not shift":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    buf.adjustBookmarksForInsert(3)
    check buf.bookmarks == @[0, 1]

  test "Insert multiple lines":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(2)
    buf.adjustBookmarksForInsert(1, 3)
    check buf.bookmarks == @[5]

suite "Buffer - Bookmarks - adjustBookmarksForDelete":
  test "Delete before bookmarks shifts them down":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    buf.adjustBookmarksForDelete(0)
    check buf.bookmarks == @[1, 2]

  test "Delete bookmarked line removes it":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    buf.adjustBookmarksForDelete(1)
    check buf.bookmarks == @[2]

  test "Delete after bookmarks does not shift":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    buf.adjustBookmarksForDelete(3)
    check buf.bookmarks == @[0, 1]

  test "Delete range removes bookmarks within range":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    buf.toggleBookmark(4)
    buf.adjustBookmarksForDelete(1, 3)
    check buf.bookmarks == @[0, 1] # 0 unchanged, 4 shifted to 1

  test "Delete all bookmarked lines clears bookmarks":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    buf.toggleBookmark(2)
    buf.adjustBookmarksForDelete(0, 3)
    check buf.bookmarks.len == 0

suite "Buffer - Bookmarks - line insert/delete integration":
  test "Inserting a line adjusts bookmarks":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    buf.toggleBookmark(2)
    discard buf.insert(0, "new")
    check buf.bookmarks == @[2, 3]

  test "Deleting a line adjusts bookmarks":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    discard buf.deleteLine(0)
    check buf.bookmarks == @[1, 2]

  test "Deleting a bookmarked line removes it":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)
    discard buf.deleteLine(1)
    check buf.bookmarks == @[2]

  test "Undo insert restores bookmarks":
    let buf = newTextBuffer("a\nb\nc")
    buf.toggleBookmark(1)
    buf.toggleBookmark(2)
    discard buf.insert(0, "new")
    check buf.bookmarks == @[2, 3]
    discard buf.undo()
    check buf.bookmarks == @[1, 2]

  test "Undo delete restores bookmarks":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.toggleBookmark(2)
    buf.toggleBookmark(3)
    discard buf.deleteLine(0)
    check buf.bookmarks == @[1, 2]
    discard buf.undo()
    check buf.bookmarks == @[2, 3]

suite "Buffer - diagnostics follow edits":
  proc spans(b: TextBuffer, source = dsrcLsp): seq[(int, int, int, int)] =
    ## (startLine, startCol, endLine, endCol) of each diagnostic.
    for d in b.diagnostics[source].items:
      result.add (d.startLine, d.startCol, d.endLine, d.endCol)

  proc diagnose(b: TextBuffer, spans: varargs[(int, int, int, int)]) =
    var items: seq[BufferDiagnostic]
    for (startLine, startCol, endLine, endCol) in spans:
      items.add BufferDiagnostic(
        startLine: startLine,
        startCol: startCol,
        endLine: endLine,
        endCol: endCol,
        severity: bdsError,
      )
    b.setDiagnostics(dsrcLsp, items)
    b.diagnosticsDirty = false

  test "An inserted line moves the diagnostics below it and stretches one across it":
    let buf = newTextBuffer("a\nb\nc\nd\ne")
    buf.diagnose((0, 0, 0, 1), (1, 0, 3, 1), (4, 0, 4, 1))

    check buf.insert(2, "new").isOk
    check buf.spans == @[(0, 0, 0, 1), (1, 0, 4, 1), (5, 0, 5, 1)]
    check buf.diagnosticsDirty

  test "A diagnostic on a deleted line goes, and one reaching into it is cut back":
    let buf = newTextBuffer("a\nbb\nccc\nd")
    buf.diagnose((0, 0, 1, 1), (1, 0, 1, 2), (3, 0, 3, 1))

    check buf.deleteLine(1).isOk
    check buf.spans == @[(0, 0, 1, 0), (2, 0, 2, 1)]

  test "Deleting the first line of a long diagnostic keeps the rest":
    let buf = newTextBuffer("a\nb\nc\nd")
    buf.diagnose((0, 0, 2, 1))

    check buf.deleteLine(0).isOk
    check buf.spans == @[(0, 0, 1, 1)]

  test "An edit on another line moves nothing":
    let buf = newTextBuffer("abc\ndef")
    buf.diagnose((1, 0, 1, 2))

    check buf.insertText(BufferPosition(line: 0, column: 1), "x").isOk
    check buf.spans == @[(1, 0, 1, 2)]
    check not buf.diagnosticsDirty

  test "Typing before a diagnostic on its line moves it along":
    let buf = newTextBuffer("let x = foo")
    buf.diagnose((0, 8, 0, 11))

    check buf.insertText(BufferPosition(line: 0, column: 4), "yy").isOk
    check buf.spans == @[(0, 10, 0, 13)]
    check buf.deleteChar(BufferPosition(line: 0, column: 0)).isOk
    check buf.spans == @[(0, 9, 0, 12)]
    check buf.diagnosticsDirty

  test "Typing inside a diagnostic stretches it, typing at its end does not":
    let buf = newTextBuffer("foo bar")
    buf.diagnose((0, 0, 0, 3))

    check buf.insertText(BufferPosition(line: 0, column: 1), "x").isOk
    check buf.spans == @[(0, 0, 0, 4)]
    check buf.insertText(BufferPosition(line: 0, column: 4), "y").isOk
    check buf.spans == @[(0, 0, 0, 4)]

  test "A diagnostic whose text is all deleted goes":
    let buf = newTextBuffer("foo bar baz")
    buf.diagnose((0, 4, 0, 7), (0, 8, 0, 11))

    check buf.deleteRange(
      BufferPosition(line: 0, column: 3), BufferPosition(line: 0, column: 7)
    ).isOk
    check buf.getLine(0) == "foobaz"
    check buf.spans == @[(0, 3, 0, 6)]

  test "Enter before a diagnostic takes it to the new line":
    let buf = newTextBuffer("let x = foo(bar)\nnext")
    buf.diagnose((0, 12, 0, 15), (1, 0, 1, 4))

    check buf.insertText(BufferPosition(line: 0, column: 8), "\n  ").isOk
    check buf.getLine(1) == "  foo(bar)"
    check buf.spans == @[(1, 6, 1, 9), (2, 0, 2, 4)]

  test "A line opened below leaves a diagnostic at the end of the line":
    let buf = newTextBuffer("foo\nbar")
    buf.diagnose((0, 3, 0, 3))

    check buf.insertText(BufferPosition(line: 0, column: 3), "\n").isOk
    check buf.spans == @[(0, 3, 0, 3)]

  test "Enter at the end of a line leaves a diagnostic over the line on it":
    # Ending at the start of the next line, as a server marks a whole line;
    # the new line goes after it, as it would opened with `o`.
    let buf = newTextBuffer("foo\nbar")
    buf.diagnose((0, 0, 1, 0), (1, 0, 1, 3))

    check buf.insertText(BufferPosition(line: 0, column: 3), "\n  ").isOk
    check buf.getLine(1) == "  "
    check buf.spans == @[(0, 0, 1, 0), (2, 0, 2, 3)]

    check buf.undo().isOk
    check buf.spans == @[(0, 0, 1, 0), (1, 0, 1, 3)]

  test "Text ending in a line break pasted at the end of a line leaves a diagnostic over the line on it":
    let buf = newTextBuffer("abc\nbar")
    buf.diagnose((0, 0, 1, 0), (1, 0, 1, 3))

    check buf.insertText(BufferPosition(line: 0, column: 3), "foo\n").isOk
    check buf.getLine(0) == "abcfoo"
    check buf.getLine(1) == ""
    check buf.spans == @[(0, 0, 1, 0), (2, 0, 2, 3)]

    check buf.undo().isOk
    check buf.spans == @[(0, 0, 1, 0), (1, 0, 1, 3)]

  test "Lines opened above an empty line take what is on it down with it":
    let buf = newTextBuffer("a\n\nc")
    buf.diagnose((1, 0, 1, 0))
    buf.namedMarks['a'] = some(BufferPosition(line: 1, column: 0))
    buf.toggleBookmark(1)

    check buf.insertText(BufferPosition(line: 1, column: 0), "x\n", openLine = olAbove).isOk
    check buf.getLine(1) == "x"
    check buf.spans == @[(2, 0, 2, 0)]
    check buf.namedMarks['a'] == some(BufferPosition(line: 2, column: 0))
    check buf.bookmarks == @[2]

  test "A line opened where the text breaks the line is taken as the break":
    let buf = newTextBuffer("abc\nd", backend = GapBuffer)
    check buf.insertText(BufferPosition(line: 0, column: 1), "\nx", openLine = olBelow).isOk
    check buf.undoStack.peekLast.insertOpenLine == olNone

  test "Deleting a line break brings the diagnostics after it up":
    let buf = newTextBuffer("foo\nbar baz\nqux")
    buf.diagnose((1, 4, 1, 7), (2, 0, 2, 3))

    check buf.joinWithNextLine(0).isOk
    check buf.getLine(0) == "foobar baz"
    check buf.spans == @[(0, 7, 0, 10), (1, 0, 1, 3)]

  test "A deletion across lines keeps what follows it on the merged line":
    let buf = newTextBuffer("abc\ndef\nghij\nk")
    buf.diagnose((0, 0, 0, 1), (1, 1, 1, 2), (2, 2, 2, 4), (3, 0, 3, 1))

    check buf.deleteRange(
      BufferPosition(line: 0, column: 2), BufferPosition(line: 2, column: 1)
    ).isOk
    check buf.getLine(0) == "abij"
    check buf.spans == @[(0, 0, 0, 1), (0, 2, 0, 4), (1, 0, 1, 1)]

  test "J brings the diagnostics on the joined line along":
    let buf = newTextBuffer("foo  \n   bar(x)\nnext")
    buf.diagnose((0, 0, 0, 3), (1, 3, 1, 6), (2, 0, 2, 4))
    buf.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 1, startCol: 7, endLine: 1, endCol: 7)],
    )

    check buf.joinLines(0).isOk
    check buf.getLine(0) == "foo bar(x)"
    check buf.spans == @[(0, 0, 0, 3), (0, 4, 0, 7), (1, 0, 1, 4)]
    check buf.spans(dsrcSyntaxCheck) == @[(0, 8, 0, 8)]

    check buf.undo().isOk
    check buf.spans == @[(0, 0, 0, 3), (1, 3, 1, 6), (2, 0, 2, 4)]
    check buf.spans(dsrcSyntaxCheck) == @[(1, 7, 1, 7)]

    check buf.redo().isOk
    check buf.spans == @[(0, 0, 0, 3), (0, 4, 0, 7), (1, 0, 1, 4)]
    check buf.spans(dsrcSyntaxCheck) == @[(0, 8, 0, 8)]

  test "A diagnostic over both joined lines ends where the second did":
    let buf = newTextBuffer("ab\ncd\nef")
    buf.diagnose((0, 1, 2, 0))

    check buf.joinLines(0).isOk
    check buf.getLine(0) == "ab cd"
    check buf.spans == @[(0, 1, 1, 0)]

  test "Undo brings back no diagnostic a deletion took or cut short":
    # The next report has them again.
    let buf = newTextBuffer("abc\ndef\nghi")
    buf.diagnose((0, 1, 1, 2), (1, 0, 1, 3), (2, 0, 2, 3))

    check buf.deleteLine(1).isOk
    check buf.spans == @[(0, 1, 1, 0), (1, 0, 1, 3)]

    check buf.undo().isOk
    check buf.spans == @[(0, 1, 1, 0), (2, 0, 2, 3)]
    check buf.redo().isOk
    check buf.spans == @[(0, 1, 1, 0), (1, 0, 1, 3)]

  test "J at the end of a line keeps an empty diagnostic there":
    let buf = newTextBuffer("foo(\n  bar)")
    buf.diagnose((0, 4, 0, 4), (1, 2, 1, 5))

    check buf.joinLines(0).isOk
    check buf.getLine(0) == "foo( bar)"
    check buf.spans == @[(0, 4, 0, 4), (0, 5, 0, 8)]

  test "An empty diagnostic goes with its line, not with its character":
    let buf = newTextBuffer("foo bar\nbaz")
    buf.diagnose((0, 4, 0, 4), (1, 0, 1, 0))

    check buf.deleteChar(BufferPosition(line: 0, column: 4)).isOk
    check buf.spans == @[(0, 4, 0, 4), (1, 0, 1, 0)]
    check buf.deleteLine(1).isOk
    check buf.spans == @[(0, 4, 0, 4)]

  test "A rewritten line moves the diagnostics after what changed":
    let buf = newTextBuffer("foo bar")
    buf.diagnose((0, 4, 0, 7))

    check buf.replaceLine(0, "    foo bar").isOk
    check buf.spans == @[(0, 8, 0, 11)]
    check buf.replaceLine(0, "    fooo bar").isOk
    check buf.spans == @[(0, 9, 0, 12)]
    check buf.replaceLine(0, "    fooo baz").isOk
    check buf.spans == @[(0, 9, 0, 12)]
    check buf.replaceLine(0, "    fooo qux").isOk
    check buf.spans == @[(0, 9, 0, 12)]

  test "A range deletion that completes a split character moves nothing on its line":
    let buf = newTextBuffer("\xF0ab\x9F\x98\x81z\nnext")
    buf.diagnose((0, 6, 0, 7), (1, 0, 1, 4))

    check buf.deleteRange(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 0, column: 2)
    ).isOk
    check buf.getLine(0) == "\xF0\x9F\x98\x81z"
    check buf.spans == @[(0, 6, 0, 7), (1, 0, 1, 4)]

  test "A line rewritten in two places keeps the diagnostic between them":
    let buf = newTextBuffer("x foo x\ny")
    buf.diagnose((0, 2, 0, 5), (1, 0, 1, 1))

    check buf.replaceLine(0, "yy foo yy").isOk
    check buf.spans == @[(0, 0, 0, 0), (1, 0, 1, 1)]

  test "A range ending before its start is taken as empty":
    let buf = newTextBuffer("foo bar")
    buf.diagnose((0, 4, 0, 1))

    check buf.spans == @[(0, 4, 0, 4)]
    check buf.insertText(BufferPosition(line: 0, column: 2), "x").isOk
    check buf.spans == @[(0, 5, 0, 5)]

  test "Undo moves a rewritten line's diagnostics back":
    let buf = newTextBuffer("x = é + bar")
    buf.diagnose((0, 8, 0, 11))

    check buf.replaceLine(0, "x = éé + bar").isOk
    check buf.spans == @[(0, 9, 0, 12)]
    check buf.undo().isOk
    check buf.spans == @[(0, 8, 0, 11)]

  test "Undo moves a report that came during the entry back across all of it":
    let buf = newTextBuffer("abc\ndef\nghi")
    check buf.beginTransaction("insert").isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "xy\n").isOk
    buf.diagnose((2, 1, 2, 2), (3, 0, 3, 3))
    check buf.deleteLine(2).isOk
    check buf.spans == @[(2, 0, 2, 3)]
    check buf.commitTransaction().isOk

    check buf.undo().isOk
    check buf.spans == @[(2, 0, 2, 3)]
    check buf.redo().isOk
    check buf.spans == @[(2, 0, 2, 3)]

  test "Undo of an edit moves a report that came after it back":
    let buf = newTextBuffer("abc\ndef")
    check buf.insertText(BufferPosition(line: 0, column: 0), "xy").isOk
    buf.diagnose((0, 4, 0, 5))

    check buf.undo().isOk
    check buf.spans == @[(0, 2, 0, 3)]

  test "The report keeps its start order through edits":
    let buf = newTextBuffer("one\ntwo\nthree")
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(startLine: 2, endLine: 2, endCol: 1, severity: bdsError),
        BufferDiagnostic(startLine: 0, endLine: 0, endCol: 1, severity: bdsError),
        BufferDiagnostic(startLine: 1, endLine: 1, endCol: 1, severity: bdsError),
      ],
    )
    check buf.spans == @[(0, 0, 0, 1), (1, 0, 1, 1), (2, 0, 2, 1)]

    check buf.deleteRange(
      BufferPosition(line: 0, column: 1), BufferPosition(line: 1, column: 1)
    ).isOk
    check buf.insert(0, "zero").isOk
    check buf.spans == @[(1, 0, 1, 1), (2, 0, 2, 1)]
    check buf.diagnosticMarker(1) == some(LineMarkerKind.SyntaxError)
    check buf.diagnosticMarkers(0, 3) ==
      @[
        none(LineMarkerKind),
        some(LineMarkerKind.SyntaxError),
        some(LineMarkerKind.SyntaxError),
      ]

  test "The underline follows its diagnostic down":
    let buf = newTextBuffer("hello\nworld")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[BufferDiagnostic(startLine: 1, endLine: 1, endCol: 5, severity: bdsError)],
    )
    buf.updateHighlight()
    check 1 in buf.highlight.diagnosticOverlay

    check buf.insert(0, "new").isOk
    buf.updateHighlight()
    check 1 notin buf.highlight.diagnosticOverlay
    check 2 in buf.highlight.diagnosticOverlay

  test "A range cut back to the start of a line underlines none of that line":
    let buf = newTextBuffer("hello\nworld\nagain")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0, startCol: 1, endLine: 1, endCol: 3, severity: bdsError
        )
      ],
    )

    check buf.deleteLine(1).isOk
    buf.updateHighlight()
    check 0 in buf.highlight.diagnosticOverlay
    check 1 notin buf.highlight.diagnosticOverlay

  test "A gone diagnostic has no underline":
    let buf = newTextBuffer("hello\nworld")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[BufferDiagnostic(startLine: 1, endLine: 1, endCol: 5, severity: bdsError)],
    )
    buf.updateHighlight()
    check 1 in buf.highlight.diagnosticOverlay

    check buf.deleteLine(1).isOk
    buf.updateHighlight()
    check buf.highlight.diagnosticOverlay.len == 0
    check buf.getDiagnosticsAt(0, 0).len == 0

suite "Buffer - Diagnostic Highlights":
  test "updateHighlight applies diagnostic underlines":
    let buf = newTextBuffer("hello world")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 5,
          severity: bdsError,
          message: "test error",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    # The diagnostic range should have Underline modifier
    check buf.highlight.getSegmentModifiers(0, 0) == {StyleModifier.Undercurl}
    check buf.highlight.getSegmentModifiers(0, 3) == {StyleModifier.Undercurl}

    # The color should be syntaxCheckErr
    check buf.highlight.getColorPair(0, 0) == EditorColorPairIndex.syntaxCheckErr

  test "updateHighlight with warning diagnostic":
    let buf = newTextBuffer("hello world")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 6,
          endLine: 0,
          endCol: 11,
          severity: bdsWarning,
          message: "test warning",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.highlight.getColorPair(0, 6) == EditorColorPairIndex.syntaxCheckWarn
    check buf.highlight.getSegmentModifiers(0, 6) == {StyleModifier.Undercurl}

    # Outside diagnostic range should have no underline
    check buf.highlight.getSegmentModifiers(0, 0) == {}

  test "updateHighlight with no diagnostics does not add underlines":
    let buf = newTextBuffer("hello world")
    buf.language = SourceLanguage.langNone
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.highlight.getSegmentModifiers(0, 0) == {}

  test "updateHighlight applies multi-line diagnostic underlines":
    # Multi-line diagnostic (startLine=0, startCol=2) .. (endLine=2, endCol=3)
    # exclusive on endCol. Verifies coverage on start row tail, mid row, and
    # end row up to endCol-1 — the read boundary any overlay refactor must
    # preserve.
    let buf = newTextBuffer("line0\nline1\nline2\nline3")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 2,
          endLine: 2,
          endCol: 3,
          severity: bdsError,
          message: "multi-line err",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.highlight.getSegmentModifiers(0, 1) == {}

    check buf.highlight.getColorPair(0, 2) == EditorColorPairIndex.syntaxCheckErr
    check buf.highlight.getSegmentModifiers(0, 2) == {StyleModifier.Undercurl}
    check buf.highlight.getColorPair(0, 4) == EditorColorPairIndex.syntaxCheckErr

    check buf.highlight.getColorPair(1, 0) == EditorColorPairIndex.syntaxCheckErr
    check buf.highlight.getColorPair(1, 4) == EditorColorPairIndex.syntaxCheckErr

    check buf.highlight.getColorPair(2, 0) == EditorColorPairIndex.syntaxCheckErr
    check buf.highlight.getColorPair(2, 2) == EditorColorPairIndex.syntaxCheckErr

    check buf.highlight.getSegmentModifiers(2, 3) == {}

  test "overlapping diagnostics: later diagnostic wins in overlap region":
    # Pins current bake behavior: applyDiagnosticHighlights iterates overlays
    # in the original seq order when ranges overlap, so the later diagnostic
    # overwrites the earlier one at overlapping cells. If a future refactor
    # changes this to severity-based priority, this test must be rewritten
    # deliberately, not silently.
    let buf = newTextBuffer("abcdefghij")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 5,
          severity: bdsError,
          message: "err first",
        ),
        BufferDiagnostic(
          startLine: 0,
          startCol: 2,
          endLine: 0,
          endCol: 8,
          severity: bdsWarning,
          message: "warn second",
        ),
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.highlight.getColorPair(0, 0) == EditorColorPairIndex.syntaxCheckErr
    check buf.highlight.getColorPair(0, 1) == EditorColorPairIndex.syntaxCheckErr

    check buf.highlight.getColorPair(0, 2) == EditorColorPairIndex.syntaxCheckWarn
    check buf.highlight.getColorPair(0, 4) == EditorColorPairIndex.syntaxCheckWarn

    check buf.highlight.getColorPair(0, 7) == EditorColorPairIndex.syntaxCheckWarn

    check buf.highlight.getSegmentModifiers(0, 8) == {}

  test "clearing diagnostics removes render-side underlines and colors":
    # After buf.setDiagnostics(dsrcLsp, @[]) + updateHighlight, previously highlighted
    # cells must return to no-underline / non-syntaxCheck* color. Existing
    # tests only checked marker (sidebar) clearing; this pins the render path.
    let buf = newTextBuffer("hello world")
    buf.language = SourceLanguage.langNone
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 5,
          severity: bdsError,
          message: "boom",
        )
      ],
    )
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.highlight.getSegmentModifiers(0, 0) == {StyleModifier.Undercurl}
    check buf.highlight.getColorPair(0, 0) == EditorColorPairIndex.syntaxCheckErr

    buf.setDiagnostics(dsrcLsp, @[])
    buf.diagnosticsDirty = true
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check buf.highlight.getSegmentModifiers(0, 0) == {}
    check buf.highlight.getColorPair(0, 0) notin {
      EditorColorPairIndex.syntaxCheckErr, EditorColorPairIndex.syntaxCheckWarn,
      EditorColorPairIndex.syntaxCheckInfo, EditorColorPairIndex.syntaxCheckHint,
    }

suite "Buffer - CRLF Line Ending Handling":
  test "loadFile CRLF: line ending detected":
    let path = getTempDir() / "moe_test_crlf_detect.txt"
    writeFile(path, "line1\r\nline2\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF

  test "loadFile CRLF: \\r stripped from line content":
    let path = getTempDir() / "moe_test_crlf_strip.txt"
    writeFile(path, "hello\r\nworld\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.len == 2
    check buf[0] == "hello"
    check buf[1] == "world"

  test "loadFile CRLF: single line":
    let path = getTempDir() / "moe_test_crlf_single.txt"
    writeFile(path, "const = 'a';\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.len == 1
    check buf[0] == "const = 'a';"
    check buf.lineEnding == CRLF

  test "loadFile CR-only: line ending detected and normalized":
    let path = getTempDir() / "moe_test_cr.txt"
    writeFile(path, "line1\rline2\r")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CR
    check buf.len == 2
    check buf[0] == "line1"
    check buf[1] == "line2"

  test "loadFile LF: no modification":
    let path = getTempDir() / "moe_test_lf.txt"
    writeFile(path, "line1\nline2\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == LF
    check buf.len == 2
    check buf[0] == "line1"
    check buf[1] == "line2"

  test "saveFile CRLF: roundtrip preserves line endings":
    let path = getTempDir() / "moe_test_crlf_roundtrip.txt"
    let original = "hello\r\nworld\r\n"
    writeFile(path, original)
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF
    check buf[0] == "hello"
    check buf[1] == "world"

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == original

  test "saveFile CR: roundtrip preserves line endings":
    let path = getTempDir() / "moe_test_cr_roundtrip.txt"
    let original = "hello\rworld\r"
    writeFile(path, original)
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CR

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == original

  test "saveFile LF: roundtrip preserves line endings":
    let path = getTempDir() / "moe_test_lf_roundtrip.txt"
    let original = "hello\nworld\n"
    writeFile(path, original)
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == LF

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == original

  test "CRLF file with empty lines":
    let path = getTempDir() / "moe_test_crlf_empty.txt"
    writeFile(path, "line1\r\n\r\nline3\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.len == 3
    check buf[0] == "line1"
    check buf[1] == ""
    check buf[2] == "line3"

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "line1\r\n\r\nline3\r\n"

  test "CRLF endOfLine detection":
    let path = getTempDir() / "moe_test_crlf_eol.txt"
    # File without trailing newline
    writeFile(path, "hello\r\nworld")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF
    check buf.endOfLine == false
    check buf[0] == "hello"
    check buf[1] == "world"

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "hello\r\nworld"

  test "CRLF roundtrip after inserting a line":
    let path = getTempDir() / "moe_test_crlf_insert.txt"
    writeFile(path, "aaa\r\nbbb\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    discard buf.insert(1, "ccc")
    check buf.len == 3

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "aaa\r\nccc\r\nbbb\r\n"

  test "CRLF roundtrip after deleting a line":
    let path = getTempDir() / "moe_test_crlf_delete.txt"
    writeFile(path, "aaa\r\nbbb\r\nccc\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    discard buf.deleteLine(1)
    check buf.len == 2

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "aaa\r\nccc\r\n"

  test "CRLF roundtrip after replacing a line":
    let path = getTempDir() / "moe_test_crlf_replace.txt"
    writeFile(path, "aaa\r\nbbb\r\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    discard buf.replaceLine(0, "zzz")

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "zzz\r\nbbb\r\n"

  test "CR roundtrip after editing":
    let path = getTempDir() / "moe_test_cr_edit.txt"
    writeFile(path, "aaa\rbbb\r")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    discard buf.insert(1, "new")

    discard buf.saveFile(path)
    let saved = readFile(path)
    check saved == "aaa\rnew\rbbb\r"

  test "mixed CRLF + standalone CR: standalone CR becomes a line break":
    # CRLF-first file with an isolated CR in the middle: the CR must produce
    # its own line break instead of being silently stripped.
    let path = getTempDir() / "moe_test_mixed_crlf_first.txt"
    writeFile(path, "a\r\nb\rc")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF
    check buf.len == 3
    check buf[0] == "a"
    check buf[1] == "b"
    check buf[2] == "c"

  test "mixed CR + embedded CRLF: CRLF stays a single line break":
    # CR-first file with an embedded CRLF: the CRLF pair must not double
    # into two line breaks.
    let path = getTempDir() / "moe_test_mixed_cr_first.txt"
    writeFile(path, "a\rb\r\nc")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF
    check buf.len == 3
    check buf[0] == "a"
    check buf[1] == "b"
    check buf[2] == "c"

  test "mixed line endings: consecutive CRLF-CR-CRLF produces three breaks":
    let path = getTempDir() / "moe_test_mixed_triple.txt"
    writeFile(path, "a\r\nb\rc\r\nd")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CRLF
    check buf.len == 4
    check buf[0] == "a"
    check buf[1] == "b"
    check buf[2] == "c"
    check buf[3] == "d"

  test "consecutive standalone CRs produce consecutive line breaks":
    let path = getTempDir() / "moe_test_double_cr.txt"
    writeFile(path, "a\r\rb")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CR
    check buf.len == 3
    check buf[0] == "a"
    check buf[1] == ""
    check buf[2] == "b"

  test "trailing CR at end of buffer is treated as a line break":
    let path = getTempDir() / "moe_test_trailing_cr.txt"
    writeFile(path, "a\r")
    defer:
      removeFile(path)

    let buf = newTextBuffer()
    discard buf.loadFile(path)
    check buf.lineEnding == CR
    check buf.endOfLine
    check buf.len == 1
    check buf[0] == "a"

suite "Buffer - NoUndo swaps":
  proc textOf(b: TextBuffer): seq[string] =
    for line in b.lines:
      result.add line

  proc splitTwo(b: TextBuffer): NoUndoSwap =
    ## Break "a,b" and "d,e" of "a,b\nc\nd,e" at once, as a preview does.
    b.replaceLineSpansNoUndo(
      [
        LineEdit(start: 0, delete: 1, insert: @["a", "b"]),
        LineEdit(start: 2, delete: 1, insert: @["d", "e"]),
      ]
    ).get

  test "revertNoUndo takes all the spans of a swap back":
    let b = newTextBuffer("a,b\nc\nd,e")
    let changeSeq = b.changeSeq
    let swap = b.splitTwo
    check b.textOf == @["a", "b", "c", "d", "e"]
    check b.revertNoUndo(swap)
    check b.textOf == @["a,b", "c", "d,e"]
    check b.changeSeq == changeSeq

  test "swaps taken back leave no text behind in a PieceTable":
    let b = newTextBuffer("a,b\nc\nd,e", backend = PieceTable)
    check b.replaceLine(1, "C").isOk
    let
      textId = b.textId
      used = b.estimateMemoryUsage
    for _ in 0 ..< 3:
      let swap = b.splitTwo
      check b.textOf == @["a", "b", "C", "d", "e"]
      check b.revertNoUndo(swap)
      check b.textOf == @["a,b", "C", "d,e"]
      check b.textId == textId
      check b.estimateMemoryUsage <= used

  test "swaps taken back leave no capacity behind after a long edit":
    let b = newTextBuffer("a,b\nc", backend = PieceTable)
    let longLine = "a," & "x".repeat(1000)
    check b.replaceLine(0, longLine).isOk
    let used = b.estimateMemoryUsage
    let swap = b.replaceLineSpansNoUndo(
      @[LineEdit(start: 0, delete: 1, insert: @["a", longLine[2 .. ^1]])]
    ).get
    check b.estimateMemoryUsage > used
    check b.revertNoUndo(swap)
    check b.textOf == @[longLine, "c"]
    check b.estimateMemoryUsage <= used

  test "undo and redo work across a swap taken back in a PieceTable":
    let b = newTextBuffer("a,b\nc\nd,e", backend = PieceTable)
    check b.replaceLine(1, "C").isOk
    check b.replaceLine(1, "CC").isOk
    check b.undo().isOk
    let swap = b.splitTwo
    check b.revertNoUndo(swap)
    check b.redo().isOk
    check b.textOf == @["a,b", "CC", "d,e"]
    check b.undo().isOk
    check b.undo().isOk
    check b.textOf == @["a,b", "c", "d,e"]

  test "lineBefore reads the text as it was before the swaps":
    let b = newTextBuffer("a,b\nc\nd,e")
    let swap = b.splitTwo
    var lines: seq[string]
    for i in -1 .. 3:
      lines.add b.lineBefore(swap, i)
    check lines == @["", "a,b", "c", "d,e", ""]

  test "textBefore is the text revertNoUndo puts back, without touching it":
    # Grown and shrunk hunks, at the edges and with an empty last line.
    for (text, spans) in [
      ("a,b\nc\nd,e", @[LineEdit(start: 0, delete: 1, insert: @["a", "b"])]),
      (
        "a\nb\nc\nd",
        @[
          LineEdit(start: 0, delete: 2, insert: @["x"]),
          LineEdit(start: 3, delete: 1, insert: @["y", "z"]),
        ],
      ),
      ("a\nb\n", @[LineEdit(start: 1, delete: 1, insert: @["b", "c"])]),
      ("a\nb", @[LineEdit(start: 0, delete: 2, insert: @["", ""])]),
      ("x", @[LineEdit(start: 0, delete: 1, insert: @["y", ""])]),
    ]:
      let b = newTextBuffer(text)
      let swap = b.replaceLineSpansNoUndo(spans).get
      let swapped = b.getTextString
      let before = b.textBefore(swap)
      check b.getTextString == swapped
      check b.revertNoUndo(swap)
      check before == some(b.getTextString)

  test "textBefore is none once something else changed the buffer":
    let b = newTextBuffer("a,b\nc")
    let swap = b.replaceLinesNoUndo(0, 1, ["a", "b"]).get
    discard b.replaceLinesNoUndo(2, 1, ["z"])
    check b.textBefore(swap).isNone

  test "revertNoUndo writes nothing once something else changed the buffer":
    let b = newTextBuffer("a,b\nc")
    let swap = b.replaceLinesNoUndo(0, 1, ["a", "b"]).get
    discard b.replaceLinesNoUndo(2, 1, ["z"])
    check not b.revertNoUndo(swap)
    check b.textOf == @["a", "b", "z"]

  test "a swap is not latest on another buffer":
    let
      a = newTextBuffer("a,b\nc", backend = PieceTable)
      b = newTextBuffer("a,b\nc", backend = PieceTable)
      swap = a.replaceLinesNoUndo(0, 1, ["a", "b"]).get
    # The same swap on `b`, so only the buffer id tells the two apart.
    check b.replaceLinesNoUndo(0, 1, ["a", "b"]).isSome
    check a.contentVersion == b.contentVersion
    check a.isLatest(swap)
    check not b.isLatest(swap)
    check not b.revertNoUndo(swap)
    check b.textOf == @["a", "b", "c"]

  test "storage checkpoints belong to one PieceTable buffer":
    let
      a = newTextBuffer("a,b\nc", backend = PieceTable)
      b = newTextBuffer("a,b\nc", backend = PieceTable)
      g = newTextBuffer("a,b\nc", backend = GapBuffer)
    check g.takeStorageCheckpoint().isNone
    var checkpoint = a.takeStorageCheckpoint().get
    check not a.restoreStorageCheckpoint(checkpoint)
    let swap =
      a.replaceLineSpansNoUndo(@[LineEdit(start: 0, delete: 1, insert: @["x"])]).get
    checkpoint = a.sealStorageCheckpoint(checkpoint)
    check a.textOf == @["x", "c"]
    # The same write on `b`, so only the buffer id tells the two apart.
    check b.replaceLineSpansNoUndo(@[LineEdit(start: 0, delete: 1, insert: @["x"])]).isSome
    check a.contentVersion == b.contentVersion
    check a.changeSeq == b.changeSeq
    check not b.restoreStorageCheckpoint(checkpoint)
    check b.textOf == @["x", "c"]
    check a.restoreStorageCheckpoint(checkpoint)
    check a.textOf == @["a,b", "c"]
    check not a.restoreStorageCheckpoint(checkpoint)
    discard swap

  test "a storage checkpoint is refused after the buffer changed":
    let b = newTextBuffer("a,b\nc", backend = PieceTable)
    var checkpoint = b.takeStorageCheckpoint().get
    let swap =
      b.replaceLineSpansNoUndo(@[LineEdit(start: 0, delete: 1, insert: @["x"])]).get
    checkpoint = b.sealStorageCheckpoint(checkpoint)
    discard b.replaceLine(0, "y")
    check not b.restoreStorageCheckpoint(checkpoint)
    check b.textOf == @["y", "c"]
    discard swap

  test "a storage checkpoint is refused after the storage is replaced":
    let a = newTextBuffer("a,b\nc", backend = PieceTable)
    var checkpoint = a.takeStorageCheckpoint().get
    let swap =
      a.replaceLineSpansNoUndo(@[LineEdit(start: 0, delete: 1, insert: @["x"])]).get
    checkpoint = a.sealStorageCheckpoint(checkpoint)
    a.replaceStorage(newBufferStorage(PieceTable, "new\nfile"))
    check not a.restoreStorageCheckpoint(checkpoint)
    check a.textOf == @["new", "file"]
    discard swap

  test "a storage checkpoint is not sealed once the storage is replaced":
    let a = newTextBuffer("a,b\nc", backend = PieceTable)
    var checkpoint = a.takeStorageCheckpoint().get
    a.replaceStorage(newBufferStorage(PieceTable, "new\nfile"))
    checkpoint = a.sealStorageCheckpoint(checkpoint)
    check not a.restoreStorageCheckpoint(checkpoint)
    check a.textOf == @["new", "file"]

  test "taking a swap back puts the text ids back":
    for backend in [GapBuffer, PieceTable]:
      let b = newTextBuffer("a,b\nc", backend = backend)
      let
        textId = b.textId
        savedTextId = b.savedTextId
      let swap = b.replaceLineSpansNoUndo(
        @[LineEdit(start: 0, delete: 1, insert: @["a", "b"])]
      ).get
      check b.textId != textId
      check b.revertNoUndo(swap)
      check b.textOf == @["a,b", "c"]
      check b.textId == textId
      check b.savedTextId == savedTextId
      check not b.isModified

  test "a save while a swap is applied leaves the restored text modified":
    for backend in [GapBuffer, PieceTable]:
      let b = newTextBuffer("a,b\nc", backend = backend)
      let swap = b.replaceLineSpansNoUndo(
        @[LineEdit(start: 0, delete: 1, insert: @["a", "b"])]
      ).get
      b.markSaved()
      check b.revertNoUndo(swap)
      check b.textOf == @["a,b", "c"]
      check b.isModified
      check b.modifiedLines[0] == lmkModified

  test "a save while a swap is applied marks the rows put back as an edit would":
    let b = newTextBuffer("a,b\nc\nd\ne\nf\ng", backend = PieceTable)
    let swap = b.replaceLineSpansNoUndo(
      @[
        LineEdit(start: 0, delete: 1, insert: @["a", "b"]),
        LineEdit(start: 2, delete: 2, insert: @["de"]),
        LineEdit(start: 5, delete: 1, insert: @["G"]),
      ]
    ).get
    check b.textOf == @["a", "b", "c", "de", "f", "G"]
    b.markSaved()
    check b.revertNoUndo(swap)
    let edited = newTextBuffer("a\nb\nc\nde\nf\nG", backend = PieceTable)
    check edited.replaceLineSpans(
      @[
        LineEdit(start: 0, delete: 2, insert: @["a,b"]),
        LineEdit(start: 3, delete: 1, insert: @["d", "e"]),
        LineEdit(start: 5, delete: 1, insert: @["g"]),
      ]
    ).isOk
    check b.textOf == @["a,b", "c", "d", "e", "f", "g"]
    check b.textOf == edited.textOf
    check b.modifiedLines == edited.modifiedLines
    check b.modifiedLines[4] == lmkUnmodified
    for row in [0, 2, 3, 5]:
      check b.modifiedLines[row] != lmkUnmodified

  test "taking a swap back without a save marks no row":
    let b = newTextBuffer("a,b\nc", backend = PieceTable)
    let swap = b.replaceLinesNoUndo(0, 1, ["a", "b"]).get
    check b.revertNoUndo(swap)
    check b.modifiedLines == @[lmkUnmodified, lmkUnmodified]

  test "a NoUndo swap leaves the marks and the last Visual area where they are":
    let b = newTextBuffer("a,b\nc")
    b.namedMarks['k'] = some(BufferPosition(line: 1, column: 0))
    discard b.replaceLinesNoUndo(0, 1, ["a", "b"])
    check b.namedMarks['k'] == some(BufferPosition(line: 1, column: 0))

  test "markAcross takes a position down with its row":
    let b = newTextBuffer("aaaa,bbbb\nc")
    let swap = b.replaceLinesNoUndo(0, 1, ["aaaa", "bbbb"]).get
    # A rewritten line keeps its marks' columns, as Vim's :s does.
    check BufferPosition(line: 0, column: 7).markAcross(swap) ==
      some(BufferPosition(line: 0, column: 7))
    check BufferPosition(line: 1, column: 0).markAcross(swap) ==
      some(BufferPosition(line: 2, column: 0))

  test "rowAcross takes a line to the last row its hunk or a hunk above left":
    let b = newTextBuffer("a\nb\nc\nd\ne")
    let swap = b.replaceLineSpansNoUndo(
      [
        LineEdit(start: 1, delete: 1, insert: @["b1", "b2"]),
        LineEdit(start: 3, delete: 1, insert: @["d1", "d2", "d3"]),
      ]
    ).get
    check b.textOf == @["a", "b1", "b2", "c", "d1", "d2", "d3", "e"]
    check (0 .. 4).toSeq.mapIt(swap.rowAcross(it)) == @[0, 2, 3, 6, 7]

  test "rowAcross keeps every line of a shrunk hunk on its new lines":
    let b = newTextBuffer("a\nb\nc\nd\ne")
    let swap =
      b.replaceLineSpansNoUndo([LineEdit(start: 1, delete: 3, insert: @["x"])]).get
    check b.textOf == @["a", "x", "e"]
    check (0 .. 4).toSeq.mapIt(swap.rowAcross(it)) == @[0, 1, 1, 1, 2]

  test "markAcross moves a mark across a filter as Vim's do_filter":
    let b = newTextBuffer("a\nb\nc\nd\ne", backend = GapBuffer)
    check b.replaceLines(1, 3, ["x", "y"], rows = rrFilter).isOk
    let swap = b.undoStack[^1]
    check swap.kind == ckReplaceLines
    # The marks on the old rows move onto the output; the surplus go.
    check BufferPosition(line: 1, column: 0).markAcross(swap) ==
      some(BufferPosition(line: 1, column: 0))
    check BufferPosition(line: 2, column: 0).markAcross(swap) ==
      some(BufferPosition(line: 2, column: 0))
    check BufferPosition(line: 3, column: 0).markAcross(swap).isNone
    check BufferPosition(line: 4, column: 0).markAcross(swap) ==
      some(BufferPosition(line: 3, column: 0))

  test "revertNoUndo puts back the semantic overlay of a swapped row":
    let b = newTextBuffer("aa,bb\ncc")
    if b.highlight.isNil:
      b.highlight = Highlight(colorSegments: @[])
    b.highlight.semantic[0] = SemanticOverlayLine(
      tokens: @[
        SemanticOverlayToken(firstColumn: 0, length: 2),
        SemanticOverlayToken(firstColumn: 3, length: 2),
      ]
    )
    b.highlight.semantic[1] =
      SemanticOverlayLine(tokens: @[SemanticOverlayToken(firstColumn: 0, length: 2)])
    let before = b.highlight.semantic
    let swap = b.replaceLinesNoUndo(0, 1, ["aa", "bb"]).get
    check b.revertNoUndo(swap)
    check b.highlight.semantic == before

suite "Buffer - contentVersion monotonicity":
  # contentVersion is the completion cache's invalidation key. Unlike changeSeq
  # (restored by undo, reset to 0 by reload) it must only ever increase, so a
  # reverted or reloaded buffer is never mistaken for an older cached state.

  test "NoUndo line mutators advance contentVersion":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha\nbeta\n")
    var v = buf.contentVersion

    discard buf.replaceLinesNoUndo(0, 1, ["gamma"])
    check buf.contentVersion > v
    v = buf.contentVersion

    discard buf.replaceLinesNoUndo(1, 0, ["delta"])
    check buf.contentVersion > v
    v = buf.contentVersion

    discard buf.replaceLinesNoUndo(1, 1, [])
    check buf.contentVersion > v

  test "Undo and redo never roll contentVersion back":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "alpha\n")
    let vEdit = buf.contentVersion

    check buf.undo().isOk
    check buf.changeSeq == 0 # changeSeq restored to the saved value
    check buf.contentVersion > vEdit # contentVersion kept climbing
    let vUndo = buf.contentVersion

    check buf.redo().isOk
    check buf.contentVersion > vUndo

  test "Reload across a backend swap keeps contentVersion monotonic":
    # Pin the backend choice so the swap branch is taken regardless of any
    # global config left over from other tests, and restore it afterwards.
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)

    let path = getTempDir() / "moe_test_contentversion_swap.txt"
    writeFile(path, "alpha beta\n") # small file -> GapBuffer
    defer:
      removeFile(path)

    # Start on PieceTable so the reload swaps the backend to GapBuffer; the swap
    # must still keep contentVersion monotonic rather than reset it.
    let buf = newTextBuffer(backend = PieceTable)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "aaa\n")
    discard buf.insertText(BufferPosition(line: 0, column: 0), "bbb\n")
    let vBefore = buf.contentVersion

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened
    check buf.changeSeq == 0 # reload resets changeSeq
    check buf.contentVersion > vBefore # but contentVersion only advances

  test "NoUndo mutators leave changeSeq unchanged":
    # Regression guard for LSP format/rename stale-guard: NoUndo operations
    # (used by substitute preview etc.) change the buffer content and advance
    # contentVersion but skip changeSeq. A stale-guard keyed on changeSeq would
    # miss the content change and accept a stale LSP response.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello\nworld\n")
    let cs = buf.changeSeq
    let cv = buf.contentVersion

    discard buf.replaceLinesNoUndo(0, 1, ["salut"])
    check buf.changeSeq == cs
    check buf.contentVersion > cv

    discard buf.replaceLinesNoUndo(1, 0, ["monde"])
    check buf.changeSeq == cs
    check buf.contentVersion > cv

    discard buf.replaceLinesNoUndo(2, 1, [])
    check buf.changeSeq == cs
    check buf.contentVersion > cv

  test "a NoUndo swap that adds a line shifts bookmarks":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)

    discard buf.replaceLinesNoUndo(1, 0, ["inserted"])

    check buf.hasBookmark(2)
    check buf.hasBookmark(4)
    check not buf.hasBookmark(1)
    check not buf.hasBookmark(3)

  test "a NoUndo swap that drops a line shifts bookmarks":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.toggleBookmark(1)
    buf.toggleBookmark(3)

    discard buf.replaceLinesNoUndo(1, 1, [])

    check not buf.hasBookmark(1)
    check buf.hasBookmark(2)
    check not buf.hasBookmark(3)

  test "NoUndo mutators do NOT touch modifiedLines side array":
    # substitute preview intent: previewed lines must not appear as "modified"
    # in the sidebar. lineMarkers/modifiedLines are skipped via
    # includeSideArrays=false.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\n")
    for i in 0 ..< buf.modifiedLines.len:
      buf.modifiedLines[i] = lmkUnmodified

    discard buf.replaceLinesNoUndo(0, 1, ["X"])
    discard buf.replaceLinesNoUndo(1, 0, ["Y"])
    discard buf.replaceLinesNoUndo(2, 1, [])

    for kind in buf.modifiedLines:
      check kind == lmkUnmodified

  test "Reload then edit makes changeSeq re-ascend but contentVersion monotonic":
    # Regression guard for LSP format/rename stale-guard: reload resets
    # changeSeq to 0, then subsequent edits can bring it back to a value
    # that matches a pre-reload snapshot, letting a stale guard pass.
    # contentVersion never resets, so it always catches the change.
    let path = getTempDir() / "moe_test_changeseq_aba.txt"
    writeFile(path, "fresh\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "abc\n")
    let cvPre = buf.contentVersion

    # Reload resets changeSeq to 0 but contentVersion only advances.
    check buf.loadFile(path).isOk
    check buf.changeSeq == 0
    check buf.contentVersion > cvPre

    # A subsequent edit pushes changeSeq back up. It can (by ABA) land
    # on csPre again; contentVersion, being monotonic, cannot repeat.
    discard buf.insertText(BufferPosition(line: 0, column: 5), " edited\n")
    check buf.contentVersion > cvPre

suite "Buffer - reload preserves identity across a backend swap":
  # A reload that changes the backend reassigns only TextBuffer.storage, leaving
  # every sibling field in place. Identity and detected state must survive the
  # swap; only content-keyed state (undo stacks, etc.) is reset, on both paths.

  setup:
    # Pin the backend choice so a PieceTable buffer reliably swaps to GapBuffer.
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  teardown:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  test "id, bookmarks, displayName and readOnly survive the swap":
    let path = getTempDir() / "moe_test_identity_swap.txt"
    writeFile(path, "one\ntwo\nthree\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "x\ny\nz\n")
    buf.toggleBookmark(1)
    buf.toggleBookmark(2)
    buf.displayName = some("scratch")
    buf.readOnly = true
    let idBefore = buf.id

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.id == idBefore # was reset to a fresh genBufferId() before the fix
    check buf.bookmarks == @[1, 2]
    check buf.displayName == some("scratch")
    check buf.readOnly

  test "detected CRLF line ending survives the swap":
    let path = getTempDir() / "moe_test_crlf_swap.txt"
    writeFile(path, "aaa\r\nbbb\r\n") # CRLF file
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    # The swap must not clobber the freshly detected CRLF back to LF: a save
    # round-trips CRLF rather than silently converting the whole file to LF.
    discard buf.saveFile(path)
    check readFile(path) == "aaa\r\nbbb\r\n"

  test "reservedWords survive the swap":
    # reservedWords is config-derived (TODO/NOTE highlighting). A same-backend
    # reload keeps it; the swap path must not silently empty it, or TODO/NOTE
    # highlighting would stop until the next full config reload.
    let path = getTempDir() / "moe_test_reservedwords_swap.txt"
    writeFile(path, "code\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    buf.setReservedWords(
      @[ReservedWord(word: "TODO", color: EditorColorPairIndex.default)]
    )

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.reservedWords.len == 1
    check buf.reservedWords[0].word == "TODO"

  test "manual folds survive the swap":
    let path = getTempDir() / "moe_test_folds_swap.txt"
    writeFile(path, "a\nb\nc\nd\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "1\n2\n3\n4\n")
    check buf.foldState.addFold(0, 2)

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 0
    check buf.foldState.folds[0].endLine == 2

  test "diagnostics are cleared on reload (not part of identity)":
    # Diagnostics are NOT identity: their line positions go stale when the content
    # is replaced, and a reload sends no didChange for the server to re-publish.
    # loadFile clears them on both paths; without that, updateHighlight would
    # re-apply stale undercurls at the old positions after the next edit.
    let path = getTempDir() / "moe_test_diagnostics_swap.txt"
    writeFile(path, "x\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 1,
          severity: bdsError,
          message: "boom",
        )
      ],
    )

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.diagnostics[dsrcLsp].items.len == 0

  test "conflictBlocks are cleared on reload (not part of identity)":
    # conflictBlocks holds line ranges into the OLD content, so a reload makes them
    # stale; like diagnostics they are cleared on both paths and the caller
    # re-scans. Without the clear, a same-backend reload would keep stale ranges
    # while the swap path wiped them — a backend-dependent result.
    let path = getTempDir() / "moe_test_conflicts_swap.txt"
    writeFile(path, "clean\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    buf.conflictBlocks = @[
      ConflictBlock(
        startLine: 0,
        baseMarkerLine: none(int),
        separatorLine: 1,
        endLine: 2,
        oursLabel: "HEAD",
        theirsLabel: "branch",
      )
    ]

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.conflictBlocks.len == 0

  test "changelist is cleared on reload (not part of identity)":
    # The changelist holds positions into the OLD content, and undo (which it
    # parallels) is dropped on reload, so it is cleared on both paths — matching
    # vim, which resets the changelist on :e!.
    let path = getTempDir() / "moe_test_changelist_swap.txt"
    writeFile(path, "y\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    buf.changeList = @[BufferPosition(line: 1, column: 2)]

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.changeList.len == 0

  test "editorConfig and isUtilityBuffer survive the swap":
    let path = getTempDir() / "moe_test_editorconfig_swap.txt"
    writeFile(path, "z\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    buf.editorConfig = some(BufferEditorConfig(tabStop: some(8)))
    buf.isUtilityBuffer = true

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    check buf.editorConfig.isSome
    check buf.editorConfig.get.tabStop == some(8)
    check buf.isUtilityBuffer

  test "detected missing trailing newline survives the swap":
    let path = getTempDir() / "moe_test_eol_swap.txt"
    writeFile(path, "abc") # no trailing newline
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = PieceTable)
    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # the swap happened

    # endOfLine was detected as false; the swap must not reset it to the default,
    # or saving would append a spurious trailing newline.
    check not buf.endOfLine
    discard buf.saveFile(path)
    check readFile(path) == "abc"

suite "Buffer - reload resets stale content-keyed state":
  # A reload replaces the content wholesale. State keyed on the OLD content
  # (undo/redo history) is stale and is reset on loadFile's single reload path,
  # so a reload's result never depends on whether the file size happened to
  # cross the backend-swap threshold.

  setup:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  teardown:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  test "edit after same-backend reload maps char to byte against new content":
    # A reload changes the byte layout at a given char column (multibyte moves).
    # The next edit must consult the reloaded content, not any residual state
    # from before the reload.
    let path = getTempDir() / "moe_test_reload_edit.txt"
    writeFile(path, "world héllo\n") # multibyte (é) before column 7
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    check buf.loadFile(path).isOk
    discard buf.deleteChar(BufferPosition(line: 0, column: 7))

    # Reload a DIFFERENT content where char 7 sits at another byte offset.
    writeFile(path, "héllo world\n") # é now before column 7, 'o' at char 7
    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap

    discard buf.deleteChar(BufferPosition(line: 0, column: 7))
    check buf.getLine(0) == "héllo wrld" # char 7 ('o') removed cleanly

  test "reload clears undo and redo history":
    # Undo entries store positions into the OLD content, so a reload invalidates
    # them. loadFile clears them on its single reload path (clearUndoRedoState),
    # or `u` after a reload replays a change against mismatched content.
    let path = getTempDir() / "moe_test_undo_reload.txt"
    writeFile(path, "ground truth\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "scratch\n")
    discard buf.deleteChar(BufferPosition(line: 0, column: 0))
    check buf.undo().isOk # there is undo history before the reload

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap
    check buf.getLine(0) == "ground truth"

    # Undo/redo must be no-ops now: the history was discarded with the old content.
    check buf.undo().isErr
    check buf.redo().isErr

  test "same-backend reload clears stale diagnostics":
    # The same-backend path previously kept diagnostics (loadFile never reset
    # them), so updateHighlight would re-apply them at stale line positions after
    # the next edit. loadFile now clears them on this path too.
    let path = getTempDir() / "moe_test_diagnostics_sameback.txt"
    writeFile(path, "code\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0,
          startCol: 0,
          endLine: 0,
          endCol: 1,
          severity: bdsError,
          message: "stale",
        )
      ],
    )

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap
    check buf.diagnostics[dsrcLsp].items.len == 0

  test "same-backend reload keeps contentVersion monotonic":
    # loadFile advances contentVersion once on its single reload path; a reload
    # must keep it strictly increasing even though changeSeq resets to 0.
    let path = getTempDir() / "moe_test_contentversion_sameback.txt"
    writeFile(path, "fresh\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "edit\n")
    let vBefore = buf.contentVersion

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # no swap
    check buf.changeSeq == 0 # reload resets changeSeq
    check buf.contentVersion > vBefore # but contentVersion only advances

  test "same-backend reload clears stale conflictBlocks":
    # conflictBlocks holds line ranges into the OLD content; loadFile clears them
    # on its single reload path, or g]/[ conflict navigation would point into
    # content that no longer exists.
    let path = getTempDir() / "moe_test_conflicts_sameback.txt"
    writeFile(path, "clean\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    buf.conflictBlocks = @[
      ConflictBlock(
        startLine: 0,
        baseMarkerLine: none(int),
        separatorLine: 1,
        endLine: 2,
        oursLabel: "HEAD",
        theirsLabel: "branch",
      )
    ]

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap
    check buf.conflictBlocks.len == 0

  test "same-backend reload parses the new text from its top":
    let path = getTempDir() / "moe_test_lastchanged_sameback.nim"
    writeFile(path, "let a = 1\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\nd\n")
    buf.setSyntaxLanguage(SourceLanguage.langNim)
    buf.updateHighlight()
    discard buf.insertText(BufferPosition(line: 3, column: 0), "X")

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap
    check not buf.highlightLeft
    check buf.getColorPair(0, 0) == EditorColorPairIndex.keyword

  test "same-backend reload clears the changelist":
    # The changelist parallels undo (cleared on reload) and holds positions into
    # the old content, so the same-backend path drops it too — g;/g, start fresh.
    let path = getTempDir() / "moe_test_changelist_sameback.txt"
    writeFile(path, "fresh\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    discard buf.insertText(BufferPosition(line: 0, column: 0), "a\nb\nc\n")
    check buf.changeList.len > 0 # edits recorded changelist entries
    buf.withKeptChangeList:
      discard buf.insertText(BufferPosition(line: 0, column: 0), "x")
    check buf.changeListNewChange

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap
    check buf.changeList.len == 0
    check buf.changeListAdds == 0
    check not buf.changeListNewChange

  test "shrinking reload clamps stale folds and bookmarks":
    # Folds and bookmarks survive a reload (identity), but a reload that shrinks
    # the buffer must not leave them referencing lines that no longer exist: a
    # fold extending past the new end is clamped, one starting past it is dropped,
    # and out-of-range bookmarks are removed.
    let path = getTempDir() / "moe_test_clamp_reload.txt"
    writeFile(path, "a\nb\nc\nd\ne\n") # 5 lines
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    check buf.loadFile(path).isOk
    check buf.foldState.addFold(1, 3) # partial: clamped after the shrink
    check buf.foldState.addFold(4, 4) # fully past the new end: dropped
    buf.toggleBookmark(0)
    buf.toggleBookmark(1)
    buf.toggleBookmark(4)

    # Reload a 2-line version (lines 0,1 only); same-backend path.
    writeFile(path, "x\ny\n")
    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # no swap

    check buf.foldState.folds.len == 1
    check buf.foldState.folds[0].startLine == 1
    check buf.foldState.folds[0].endLine == 1 # clamped from 3 to len-1
    check buf.bookmarks == @[0, 1] # 4 dropped, 0 and 1 kept

  test "same-backend reload preserves identity fields":
    # The swap suite covers identity survival across a backend swap; this is the
    # positive coverage for the common same-backend path, where loadFile must
    # leave these untouched (it neither captures/restores nor resets them).
    let path = getTempDir() / "moe_test_identity_sameback.txt"
    writeFile(path, "one\ntwo\nthree\n")
    defer:
      removeFile(path)

    let buf = newTextBuffer(backend = GapBuffer)
    check buf.loadFile(path).isOk
    let idBefore = buf.id
    buf.toggleBookmark(1)
    buf.displayName = some("scratch")
    buf.readOnly = true
    buf.setReservedWords(
      @[ReservedWord(word: "TODO", color: EditorColorPairIndex.default)]
    )
    buf.editorConfig = some(BufferEditorConfig(tabStop: some(4)))
    buf.isUtilityBuffer = true

    check buf.loadFile(path).isOk
    check buf.backendKind == GapBuffer # same-backend path, no swap

    check buf.id == idBefore
    check buf.bookmarks == @[1]
    check buf.displayName == some("scratch")
    check buf.readOnly
    check buf.reservedWords.len == 1
    check buf.editorConfig.isSome
    check buf.editorConfig.get.tabStop == some(4)
    check buf.isUtilityBuffer

suite "Buffer - an external reload lands as an edit":
  test "What the write did not touch stays, and undo reaches the old text":
    let path = getTempDir() / "moe_test_reload_as_edit.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    buf.toggleBookmark(2)
    buf.setLineMarker(2, LineMarkerKind.GitChanged)

    writeFile(path, "alpha\nBETA\ngamma\n")
    let reloaded = buf.reloadFileIfContentChanged()
    check reloaded.isOk
    check reloaded.get

    check buf.getLine(1) == "BETA"
    check buf.hasBookmark(2)
    check buf.getLineMarker(2) == some(LineMarkerKind.GitChanged)
    # The buffer holds what is on disk, so nothing is owed a save.
    check not buf.isModified

    check buf.undo().isOk
    check buf.getLine(1) == "beta"

  test "A reload takes the shape the file was written in":
    let path = getTempDir() / "moe_test_reload_shape.txt"
    writeFile(path, "alpha\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.lineEnding == LF

    writeFile(path, "alpha\r\nbeta\r\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.lineEnding == CRLF
    check buf.getLine(1) == "beta"

  test "Undo brings the lines back, not the shape the file was written in":
    # The shape is a buffer option, like vim's fileformat and fileencoding:
    # undo restores text, and a save after it writes that text the way the
    # buffer is now set to write it.
    let path = getTempDir() / "moe_test_reload_undo_shape.txt"
    writeFile(path, "alpha\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "alpha\r\nbeta\r\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undo().isOk
    check buf.len == 1
    check buf.lineEnding == CRLF

  test "A write too long to keep the new lines for reloads wholesale":
    let path = getTempDir() / "moe_test_reload_grew.txt"
    defer:
      removeFile(path)
    writeFile(path, "one\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    var lines = newSeq[string](UndoableReloadMaxLines + 1)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    writeFile(path, lines.join("\n") & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.len == UndoableReloadMaxLines + 1
    # The short side says nothing about what the entry would have to hold.
    check buf.undoStack.len == 0

  test "A buffer too long to keep the replaced lines for reloads wholesale":
    let path = getTempDir() / "moe_test_reload_long.txt"
    defer:
      removeFile(path)
    var lines = newSeq[string](UndoableReloadMaxLines + 1)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    writeFile(path, lines.join("\n") & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    lines[0] = "changed"
    writeFile(path, lines.join("\n") & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.getLine(0) == "changed"
    # The old lines are not worth keeping at this length, so the history goes.
    check buf.undoStack.len == 0

  test "Bytes a replacement would sanitize reload the way they always did":
    let path = getTempDir() / "moe_test_reload_raw.txt"
    writeFile(path, "alpha\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    let raw = "\xFF\xFE" & "odd"
    writeFile(path, raw)
    check buf.reloadFileIfContentChanged().isOk
    # A wholesale load, which is the only way in that keeps the bytes.
    check buf.keepRaw
    check buf.getTextString == raw
    check buf.undoStack.len == 0

  test "Invalid UTF-8 is not quietly rewritten on the way in":
    let path = getTempDir() / "moe_test_reload_latin1.txt"
    writeFile(path, "alpha\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "caf\xE9\n")
    check buf.reloadFileIfContentChanged().isOk
    # Raw: the bytes go in verbatim and no transform may rewrite them after.
    # A wholesale load, which is the only way in that keeps the bytes.
    check buf.keepRaw
    check buf.getLine(0) == "caf\xE9"
    check buf.endOfLine
    check buf.undoStack.len == 0

  test "UTF-32 surrogates reload raw instead of being rewritten to U+FFFD":
    let path = getTempDir() / "moe_test_reload_utf32_surrogate.txt"
    writeFile(path, "alpha\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    # U+D800 in UTF-32LE. Decoding it would leave invalid UTF-8 for the
    # reload's edit path to sanitize into U+FFFD.
    let raw = "\xFF\xFE\x00\x00" & "\x00\xD8\x00\x00"
    writeFile(path, raw)
    check buf.reloadFileIfContentChanged().isOk
    check buf.keepRaw
    check not buf.allowsTextTransforms
    check buf.getTextString == raw
    check buf.getFileContent == raw

  test "A fixed file brings a raw buffer back to text":
    let path = getTempDir() / "moe_test_reload_raw_back_to_text.txt"
    writeFile(path, "caf\xE9\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.keepRaw
    check not buf.allowsTextTransforms

    # `keepRaw` is volatile: valid UTF-8 must lift it again.
    writeFile(path, "cafe\n")
    check buf.reloadFileIfContentChanged().isOk
    check not buf.keepRaw
    check buf.allowsTextTransforms
    check buf.encoding == CharacterEncoding.utf8
    check buf.getLine(0) == "cafe"
    check buf.getFileContent == "cafe\n"

    # A plain load over the same buffer re-derives it both ways.
    writeFile(path, "caf\xE9\n")
    check buf.loadFile(path).isOk
    check buf.keepRaw
    check not buf.allowsTextTransforms

    writeFile(path, "alpha\n")
    check buf.loadFile(path).isOk
    check not buf.keepRaw
    check buf.allowsTextTransforms
    check buf.encoding == CharacterEncoding.utf8
    check buf.getLine(0) == "alpha"

  test "Diagnostics move with the reload's edit and come back on its undo":
    let path = getTempDir() / "moe_test_reload_diagnostics.txt"
    writeFile(path, "alpha\nbeta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    buf.setDiagnostics(
      dsrcLsp,
      @[
        BufferDiagnostic(
          startLine: 0, endLine: 0, endCol: 5, severity: bdsError, message: "lsp"
        )
      ],
    )
    buf.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 1, endLine: 1, severity: bdsWarning)],
    )
    buf.diagnosticsDirty = false

    writeFile(path, "INSERTED\nalpha\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.diagnostics[dsrcLsp].items[0].startLine == 1
    check buf.diagnostics[dsrcSyntaxCheck].items[0].startLine == 2
    check buf.diagnosticMarker(1) == some(LineMarkerKind.SyntaxError)
    check buf.diagnosticMarker(2) == some(LineMarkerKind.SyntaxWarning)
    check buf.diagnosticsDirty

    check buf.undo().isOk
    check buf.diagnostics[dsrcLsp].items[0].startLine == 0
    check buf.diagnostics[dsrcSyntaxCheck].items[0].startLine == 1

  test "Reloads that have spent their share of the undo stack go wholesale":
    let path = getTempDir() / "moe_test_reload_budget.txt"
    defer:
      removeFile(path)
    const LineCount = UndoableReloadMaxLines
    var lines = newSeq[string](LineCount)
    for i in 0 ..< LineCount:
      lines[i] = "line " & $i
    writeFile(path, lines.join("\n") & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    # Each reload is small enough to land as an edit on its own, and each one
    # rewrites every line, so the budget runs out after a few.
    var landedAsEdit = 0
    for round in 0 ..< 10:
      for i in 0 ..< LineCount:
        lines[i] = "round " & $round & " line " & $i
      writeFile(path, lines.join("\n") & "\n")
      check buf.reloadFileIfContentChanged().isOk
      if buf.undoStack.len > 0:
        inc landedAsEdit
      else:
        break
    check landedAsEdit == UndoableReloadBudgetLines div (LineCount * 2)
    # The overrun reloaded wholesale, which drops the history and with it the
    # budget those reloads had spent.
    check buf.undoStack.len == 0
    check buf.reloadUndoLines == 0

    # So the next write is an edit again: the bound is on the history, not a
    # one-way switch that leaves the buffer reloading wholesale for good.
    lines[0] = "after"
    writeFile(path, lines.join("\n") & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == 1

  test "A reload is charged the entry it leaves, not the size of the buffer":
    let path = getTempDir() / "moe_test_reload_budget_charge.txt"
    defer:
      removeFile(path)
    const LineCount = 500
    var lines = newSeq[string](LineCount)
    for i in 0 ..< LineCount:
      lines[i] = "line " & $i
    writeFile(path, lines.join("\n") & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    lines[0] = "changed"
    writeFile(path, lines.join("\n") & "\n")
    check buf.reloadFileIfContentChanged().isOk
    # One line replaced by one line: charging the whole buffer on both sides
    # would exhaust the budget in a handful of one-line writes from a build.
    check buf.reloadUndoLines == 2

  test "An external write is not one of the user's changes":
    let path = getTempDir() / "moe_test_reload_changelist.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "mine ").isOk
    let mine = buf.changeList

    writeFile(path, "ALPHA\nbeta\nmine gamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == 2
    # `g;` goes back to where the user typed, not to the line a build touched.
    check buf.changeList == mine

  test "A reload over an undo keeps the entries the undo left":
    let path = getTempDir() / "moe_test_reload_changelist_future.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "one ").isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "two ").isOk
    check buf.changeList.len == 2
    check buf.undo().isOk
    check buf.changeList.len == 2

    writeFile(path, "one alpha\nBETA\ngamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.redoStack.len == 0
    check buf.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]
    check buf.changeListPos == 2

  test "A write that changes no line leaves the changelist alone":
    # Dropping the trailing newline changes the bytes but no line, so the
    # replacement pushes no undo entry and clears no redo stack. Truncating
    # the changelist here would strand entries the redo stack still backs.
    let path = getTempDir() / "moe_test_reload_changelist_no_hunk.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "one ").isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "two ").isOk
    check buf.undo().isOk
    check buf.changeList.len == 2
    check buf.redoStack.len == 1

    writeFile(path, "one alpha\nbeta\ngamma")
    check buf.reloadFileIfContentChanged().isOk
    check not buf.endOfLine
    check buf.redoStack.len == 1
    check buf.changeList.len == 2

  test "The changelist follows the lines a reload moved":
    let path = getTempDir() / "moe_test_reload_changelist_remap.txt"
    writeFile(path, "a\nb\nc\nd\ne\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 4, column: 0), "x ").isOk
    check buf.changeList == @[BufferPosition(line: 4, column: 0)]

    # The two lines above the edited one go away, so it is line 2 now.
    writeFile(path, "a\nd\nx e\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.changeList == @[BufferPosition(line: 2, column: 0)]

  test "A changelist position on a line a reload rewrote comes back with undo":
    let path = getTempDir() / "moe_test_reload_changelist_rewrite.txt"
    writeFile(path, "alpha\nbeta\ngamma\ndelta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 2, column: 3), "!").isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "x").isOk

    # A formatter rewrites the two middle lines as one span.
    writeFile(path, "xalpha\nBETA\nGAM!MA\ndelta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.changeList ==
      @[BufferPosition(line: 2, column: 3), BufferPosition(line: 0, column: 0)]

    check buf.undo().isOk
    check buf.getLine(2) == "gam!ma"
    check buf.changeList ==
      @[
        BufferPosition(line: 2, column: 3),
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.redo().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 2, column: 3),
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 1, column: 0),
      ]

  test "Undoing a reload gives back the exact positions it moved":
    let path = getTempDir() / "moe_test_reload_changelist_exact.txt"
    writeFile(path, "alpha\na long line of text\ngamma\ndelta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 1, column: 15), "!").isOk
    check buf.insertText(BufferPosition(line: 3, column: 1), "!").isOk
    check buf.insertText(BufferPosition(line: 2, column: 2), "?").isOk
    let mine = buf.changeList

    # The long line is cut short and the last one goes, so two positions lose
    # their place.
    writeFile(path, "beta\na long\nga?mma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 1, column: 6),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 2, column: 2),
      ]

    check buf.undo().isOk
    check buf.changeList[0 .. 2] == mine
    check buf.redo().isOk
    let afterRedo = buf.changeList
    check afterRedo[0 .. 2] ==
      @[
        BufferPosition(line: 1, column: 6),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 2, column: 2),
      ]
    check buf.undo().isOk
    check buf.changeList[0 .. 2] == mine
    check buf.redo().isOk
    check buf.changeList == afterRedo

  test "Undoing a reload puts the changelist back on the lines it names":
    let path = getTempDir() / "moe_test_reload_changelist_undo_remap.txt"
    writeFile(path, "a\nb\nc\nd\ne\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 4, column: 0), "x ").isOk
    check buf.insertText(BufferPosition(line: 3, column: 1), "!").isOk

    writeFile(path, "a\nd!\nx e\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.changeList ==
      @[BufferPosition(line: 2, column: 0), BufferPosition(line: 1, column: 1)]

    # The undo brings the lines the reload took back, so the positions that
    # named the edited lines have to come back with them. The reload added no
    # position, so its undo adds one, as in Vim.
    check buf.undo().isOk
    check buf.len == 5
    check buf.changeList ==
      @[
        BufferPosition(line: 4, column: 0),
        BufferPosition(line: 3, column: 1),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.getLine(4) == "x e"

    check buf.redo().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 1),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.getLine(2) == "x e"

  test "A changelist position on a line a reload took lands in the buffer":
    let path = getTempDir() / "moe_test_reload_changelist_clamp.txt"
    writeFile(path, "a\nb\nc\nd\ne\nf\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 5, column: 1), "!").isOk
    check buf.changeList == @[BufferPosition(line: 5, column: 1)]

    writeFile(path, "a\nb\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.len == 2
    # `:changes` and `g;` read the entry, so it has to name a line that is
    # there; the text it named went with the write. As Vim's mark_adjust, it
    # goes to the line above the ones that went.
    check buf.changeList == @[BufferPosition(line: 1, column: 0)]
    check buf.changeList[0].line < buf.len
    check buf.changeList[0].column <= buf.getLineLen(buf.changeList[0].line)

  test "Undoing a reload adds its row to the changelist, as Vim":
    let path = getTempDir() / "moe_test_reload_changelist_undo_index.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "one ").isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "two ").isOk
    writeFile(path, "one alpha\nBETA\ntwo gamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]

    check buf.undo().isOk
    check buf.getLine(1) == "beta"
    check buf.changeList ==
      @[
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.redo().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.changeListPos == 3

  test "A reload keeps where g; stood":
    let path = getTempDir() / "moe_test_reload_changelist_pos.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.insertText(BufferPosition(line: 0, column: 0), "one ").isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "two ").isOk
    buf.changeListPos = 0

    writeFile(path, "one alpha\nBETA\ntwo gamma\n")
    check buf.reloadFileIfContentChanged().isOk

    check buf.changeListPos == 0

    # An undo is a change, so `g;` starts from the end again, as in Vim.
    check buf.undo().isOk
    check buf.getLine(1) == "beta"
    check buf.changeListPos == buf.changeList.len

  test "Undoing a reload past the changelist cap keeps the user's positions":
    let path = getTempDir() / "moe_test_reload_changelist_evicted.txt"
    defer:
      removeFile(path)
    var lines = newSeq[string](ChangeListMaxLen + 10)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    writeFile(path, lines.join("\n") & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    # Fill the changelist to its cap, so the next position recorded evicts the
    # oldest one.
    for i in 0 ..< ChangeListMaxLen:
      check buf.insertText(BufferPosition(line: i, column: 0), "x").isOk
      lines[i] = "x" & lines[i]
    check buf.changeList.len == ChangeListMaxLen

    lines[^1] = "touched"
    writeFile(path, lines.join("\n") & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == ChangeListMaxLen + 1
    # One more edit of the user's evicts the oldest position.
    check buf.insertText(BufferPosition(line: ChangeListMaxLen, column: 0), "y").isOk

    check buf.undo().isOk
    check buf.undo().isOk
    check buf.changeList.len == ChangeListMaxLen
    check buf.changeList[0] == BufferPosition(line: 1, column: 0)
    check buf.changeList[^2] == BufferPosition(line: ChangeListMaxLen - 1, column: 0)
    check buf.changeList[^1] == BufferPosition(line: lines.len - 1, column: 0)

  test "A reload dropped from the history gives its budget back":
    let path = getTempDir() / "moe_test_reload_budget_refund.txt"
    defer:
      removeFile(path)
    writeFile(path, "alpha\nbeta\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "ALPHA\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.reloadUndoLines == 2
    check buf.reloadUndoBytes > 0

    # Undone past and then edited over: the reload entry went with the redo
    # stack the edit cleared, so nothing holds what it was charged any more.
    check buf.undo().isOk
    check buf.insertText(BufferPosition(line: 1, column: 0), "mine ").isOk
    check buf.reloadUndoLines == 0
    check buf.reloadUndoBytes == 0

  test "A reload that changes no line leaves the charge on the entry holding it":
    # A formatter that only drops the trailing newline writes different bytes
    # and the same lines. The reload before it is the one still holding a
    # charge, and billing the empty one would wipe it off that entry while the
    # budget stays charged -- a leak that pushes later reloads wholesale.
    let path = getTempDir() / "moe_test_reload_empty_diff_charge.txt"
    defer:
      removeFile(path)
    writeFile(path, "alpha\nbeta\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "ALPHA\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.reloadUndoLines == 2
    let chargedBytes = buf.reloadUndoBytes
    check chargedBytes > 0
    check buf.undoStack[^1].reloadChargeLines == 2

    writeFile(path, "ALPHA\nbeta")
    check buf.reloadFileIfContentChanged().isOk
    # No line moved, so no entry was pushed and the one before it still holds
    # everything the budget is owed.
    check buf.undoStack.len == 1
    check buf.undoStack[^1].reloadChargeLines == 2
    check buf.reloadUndoLines == 2
    check buf.reloadUndoBytes == chargedBytes

    # And the refund still happens once that entry leaves the history.
    check buf.undo().isOk
    check buf.insertText(BufferPosition(line: 1, column: 0), "mine ").isOk
    check buf.reloadUndoLines == 0
    check buf.reloadUndoBytes == 0

  test "A write too large to keep the new bytes for reloads wholesale":
    # The line limits say nothing about a file written as one very long line,
    # which is what a build that rewrites a bundle in a loop produces.
    let path = getTempDir() / "moe_test_reload_long_line.txt"
    defer:
      removeFile(path)
    writeFile(path, "short\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "x".repeat(UndoableReloadMaxBytes + 1) & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.len == 1
    check buf.getLine(0).len == UndoableReloadMaxBytes + 1
    # One line either side, and still too much for an entry to hold.
    check buf.undoStack.len == 0

  test "A buffer too large to keep the replaced bytes for reloads wholesale":
    let path = getTempDir() / "moe_test_reload_long_line_old.txt"
    defer:
      removeFile(path)
    writeFile(path, "x".repeat(UndoableReloadMaxBytes + 1) & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    writeFile(path, "short\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.getLine(0) == "short"
    check buf.undoStack.len == 0

  test "Reloads that have spent their share of the bytes go wholesale":
    let path = getTempDir() / "moe_test_reload_byte_budget.txt"
    defer:
      removeFile(path)
    # One line just under the per-reload limit: every reload is small enough by
    # both line counts and by bytes, so only the byte budget ever says no.
    const LineLen = 900_000
    writeFile(path, "a".repeat(LineLen) & "\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk

    var landedAsEdit = 0
    for round in 0 ..< 20:
      writeFile(path, $chr(ord('b') + round) & "a".repeat(LineLen - 1) & "\n")
      check buf.reloadFileIfContentChanged().isOk
      if buf.undoStack.len > 0:
        inc landedAsEdit
      else:
        break
    # Each entry holds the replaced line and the new one, both LineLen + 1
    # bytes, and the head-room asked for beforehand is the same plus one.
    check landedAsEdit == (UndoableReloadBudgetBytes - 1) div (2 * (LineLen + 1))
    check buf.undoStack.len == 0
    check buf.reloadUndoBytes == 0
    # The line budget never came close, which is the point of the byte one.
    check buf.reloadUndoLines == 0

    # The bound is on the history, so the next write is an edit again.
    writeFile(path, "z".repeat(LineLen) & "\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == 1

  test "Conflict markers found before a reload do not outlive it":
    let path = getTempDir() / "moe_test_buffer_reload_conflicts.txt"
    writeFile(path, "alpha\nbeta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    buf.conflictBlocks = @[ConflictBlock(startLine: 0, separatorLine: 0, endLine: 1)]

    writeFile(path, "alpha\nbeta\ngamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == 1
    check buf.conflictBlocks.len == 0

  test "A write that turns the file binary reloads wholesale":
    let path = getTempDir() / "moe_test_reload_binary.txt"
    writeFile(path, "alpha\nbeta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.unusualContentKind == ucOrdinary

    writeFile(path, "alpha\x00X\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.unusualContentKind == ucBinary
    # What the content *is* is a fact about the whole file that no undo entry
    # carries, so a reload that changes it is not allowed to be undoable.
    check buf.undoStack.len == 0

  test "A write that turns the file back into text reloads wholesale":
    let path = getTempDir() / "moe_test_reload_unbinary.txt"
    writeFile(path, "alpha\x00X\nbeta\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.unusualContentKind == ucBinary

    writeFile(path, "alpha\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.unusualContentKind == ucOrdinary
    check buf.undoStack.len == 0

  test "Undoing a reload puts the changelist back on the lines it names (PieceTable)":
    # Pinned, as auto picks PieceTable only from 1 MiB, about where the byte cap
    # stops a reload from landing as an edit.
    setAutoBackendMode(false)
    setConfiguredBackend(PieceTable)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)
    let path = getTempDir() / "moe_test_reload_changelist_undo_remap_pt.txt"
    writeFile(path, "a\nb\nc\nd\ne\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.backendKind == PieceTable
    check buf.insertText(BufferPosition(line: 4, column: 0), "x ").isOk
    check buf.insertText(BufferPosition(line: 3, column: 1), "!").isOk

    writeFile(path, "a\nd!\nx e\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack[^1].kind == ckSnapshot
    check buf.changeList ==
      @[BufferPosition(line: 2, column: 0), BufferPosition(line: 1, column: 1)]

    check buf.undo().isOk
    check buf.len == 5
    check buf.changeList ==
      @[
        BufferPosition(line: 4, column: 0),
        BufferPosition(line: 3, column: 1),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.getLine(4) == "x e"

    check buf.redo().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 1),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.getLine(2) == "x e"

  test "Undoing a reload adds its row to the changelist, as Vim (PieceTable)":
    setAutoBackendMode(false)
    setConfiguredBackend(PieceTable)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)
    let path = getTempDir() / "moe_test_reload_changelist_undo_index_pt.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.backendKind == PieceTable
    check buf.insertText(BufferPosition(line: 0, column: 0), "one ").isOk
    check buf.insertText(BufferPosition(line: 2, column: 0), "two ").isOk
    writeFile(path, "one alpha\nBETA\ntwo gamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack[^1].kind == ckSnapshot
    check buf.changeList ==
      @[BufferPosition(line: 0, column: 0), BufferPosition(line: 2, column: 0)]

    check buf.undo().isOk
    check buf.getLine(1) == "beta"
    check buf.changeList ==
      @[
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.redo().isOk
    check buf.changeList ==
      @[
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 2, column: 0),
        BufferPosition(line: 1, column: 0),
      ]
    check buf.changeListPos == 3

  test "A reload dropped from the history gives its budget back (PieceTable)":
    # Charges live on the entry. Snapshot undo builds a new object for redo,
    # so the inverse has to copy them or the refund when the redo stack is
    # cleared gives nothing back.
    setAutoBackendMode(false)
    setConfiguredBackend(PieceTable)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)
    let path = getTempDir() / "moe_test_reload_budget_refund_pt.txt"
    defer:
      removeFile(path)
    writeFile(path, "alpha\nbeta\n")
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check buf.backendKind == PieceTable

    writeFile(path, "ALPHA\nbeta\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack[^1].kind == ckSnapshot
    check buf.reloadUndoLines == 2
    check buf.reloadUndoBytes > 0

    check buf.undo().isOk
    check buf.insertText(BufferPosition(line: 1, column: 0), "mine ").isOk
    check buf.reloadUndoLines == 0
    check buf.reloadUndoBytes == 0

  test "A reload that moved a line announces itself":
    # Positions held outside the buffer (the jump list, a visual selection)
    # subscribe only through this hook. The landing path has to fire it; the
    # buffer's own lines and changelist do not.
    let path = getTempDir() / "moe_test_reload_announce.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    var announced = 0
    buf.setContentReplacedHook(
      proc(_: TextBuffer) =
        inc announced
    )

    writeFile(path, "alpha\nBETA\ngamma\n")
    check buf.reloadFileIfContentChanged().isOk
    check buf.undoStack.len == 1
    check announced == 1

  test "A write that changes no line does not announce a replacement":
    # Dropping the trailing newline rewrites bytes and no line. Positions
    # still name what they named, so announcing would clamp them for nothing.
    let path = getTempDir() / "moe_test_reload_no_announce.txt"
    writeFile(path, "alpha\nbeta\ngamma\n")
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    var announced = 0
    buf.setContentReplacedHook(
      proc(_: TextBuffer) =
        inc announced
    )

    writeFile(path, "alpha\nbeta\ngamma")
    check buf.reloadFileIfContentChanged().isOk
    check not buf.endOfLine
    check announced == 0

suite "Buffer - reload path convergence":
  # Path-independence guard: a backend-swap reload and a same-backend reload must
  # leave the buffer in the SAME state field-by-field. Since the backend variant
  # now lives in the embedded `storage` field, loadFile reassigns only that field
  # and runs one reset/recompute tail unconditionally, so the two paths are
  # structurally identical. fieldPairs walks every TextBuffer field, so a new
  # persistent field is covered automatically — re-introduce a swap-only split and
  # this fails. It checks convergence, not the correctness of each field's chosen
  # behavior; keep the targeted per-field tests above for that.

  setup:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  teardown:
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  test "swap and same-backend reload converge field-by-field":
    let path = getTempDir() / "moe_test_reload_converge.txt"
    writeFile(path, "alpha\nbeta\n")
    defer:
      removeFile(path)

    proc populate(b: TextBuffer) =
      discard b.insertText(BufferPosition(line: 0, column: 0), "x\ny\nz\n")
      b.toggleBookmark(0)
      discard b.foldState.addFold(0, 1)
      b.displayName = some("n")
      b.readOnly = true

    let same = newTextBuffer(backend = GapBuffer)
    same.populate()
    let swap = newTextBuffer(backend = PieceTable)
    swap.populate()

    check same.loadFile(path).isOk # same-backend path (GapBuffer -> GapBuffer)
    check swap.loadFile(path).isOk # swap path (PieceTable -> GapBuffer)
    check same.backendKind == swap.backendKind

    # CowSeq's default `==` compares the underlying node by reference, so two
    # logically-equal markers arrays never compare equal; compare by content.
    proc sameContent(a, b: CowSeq[Option[LineMarkerKind]]): bool =
      if a.len != b.len:
        return false
      for i in 0 ..< a.len:
        if a[i] != b[i]:
          return false
      true

    check sameContent(same.lineMarkers, swap.lineMarkers)
    check sameContent(same.pendingSnapshotMarkers, swap.pendingSnapshotMarkers)

    # Deque[BufferChange] and Option[BufferTransaction] have no usable structural
    # `==`, so the generic walk below cannot compare them. A reload clears all
    # three via clearUndoRedoState, so assert convergence on their emptiness — the
    # realistic regression is one path forgetting to clear them.
    check same.undoStack.len == swap.undoStack.len
    check same.redoStack.len == swap.redoStack.len
    check same.currentTransaction.isSome == swap.currentTransaction.isSome

    # Fields deliberately not compared by the generic `==` walk below. Each is
    # excluded for a stated reason; the walk additionally fails (via `uncomparable`)
    # on any NON-excluded field whose `==` does not compile, so a silent gap can't
    # reopen:
    #   - id: a fresh genBufferId() per buffer, so it legitimately differs;
    #   - storage: holds the backend (refs/by-ref `==`), covered by the per-backend
    #     tests above;
    #   - highlight / incrementalHighlight: content-derived (one a ref);
    #   - lineMarkers / pendingSnapshotMarkers: CowSeq has a by-reference `==`, so
    #     they are compared by content via `sameContent` above instead;
    #   - undoStack / redoStack / currentTransaction: no usable `==`, compared by
    #     emptiness above.
    const Excluded = [
      "id", "storage", "highlight", "incrementalHighlight", "lineMarkers",
      "pendingSnapshotMarkers", "undoStack", "redoStack", "currentTransaction",
    ]
    # Walk every TextBuffer field. A non-excluded field whose type has no usable
    # `==` would otherwise be skipped silently by `when compiles`, leaving a hole
    # in the guard; collect those in `uncomparable` and fail, forcing a new field
    # to be either compared here or added to `Excluded` with a reason.
    var diverged, uncomparable: seq[string]
    for name, va, vb in fieldPairs(same[], swap[]):
      # `fields` loops forbid `continue`, so gate on the exclusion instead.
      if name notin Excluded:
        when compiles(va == vb):
          if va != vb:
            diverged.add(name)
        else:
          uncomparable.add(name)
    if diverged.len > 0:
      checkpoint("diverged fields: " & $diverged)
    if uncomparable.len > 0:
      checkpoint(
        "uncomparable, uncovered fields (compare by content or exclude): " &
          $uncomparable
      )
    check diverged.len == 0
    check uncomparable.len == 0

suite "Buffer - UTF-16/32 file transcoding":
  test "UTF-16LE BOM file with CRLF survives load/save round-trip":
    # "ab\r\ncd\r\n" in UTF-16 LE with BOM. Before transcoding, the \r byte
    # of each CRLF (`0D 00 0A 00`) was classified as a lone \r on the raw
    # bytes and the file was corrupted by a plain open + save.
    let original = "\xFF\xFE" & "a\x00b\x00\x0D\x00\x0A\x00c\x00d\x00\x0D\x00\x0A\x00"
    let testFile = getTempDir() / "moe_test_utf16le_crlf.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf16Le
    check buf.hasBom
    check buf.lineEnding == CRLF
    check buf.endOfLine
    check buf.len == 2
    check buf[0] == "ab"
    check buf[1] == "cd"
    check buf.getFileContent == original

  test "UTF-16BE BOM file survives load/save round-trip":
    # "あ\ni\n" in UTF-16 BE with BOM
    let original = "\xFE\xFF" & "\x30\x42\x00\x0A\x00\x69\x00\x0A"
    let testFile = getTempDir() / "moe_test_utf16be.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf16Be
    check buf.lineEnding == LF
    check buf[0] == "あ"
    check buf[1] == "i"
    check buf.getFileContent == original

  test "UTF-32LE BOM file survives load/save round-trip":
    # "a\r\nb\r\n" in UTF-32 LE with BOM
    let original =
      "\xFF\xFE\x00\x00" & "\x61\x00\x00\x00\x0D\x00\x00\x00\x0A\x00\x00\x00" &
      "\x62\x00\x00\x00\x0D\x00\x00\x00\x0A\x00\x00\x00"
    let testFile = getTempDir() / "moe_test_utf32le.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf32Le
    check buf.hasBom
    check buf.lineEnding == CRLF
    check buf[0] == "a"
    check buf[1] == "b"
    check buf.getFileContent == original

  test "BOM-less UTF-16LE detected via validation decodes and round-trips":
    # "Ø\nØ" in UTF-16 LE without BOM: invalid as UTF-8 and as UTF-16 BE
    # (D800 would be an unpaired surrogate), so detection resolves utf16Le.
    let original = "\xD8\x00\x0A\x00\xD8\x00"
    let testFile = getTempDir() / "moe_test_utf16le_nobom.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf16Le
    check not buf.hasBom
    check buf[0] == "Ø"
    check buf[1] == "Ø"
    check buf.getFileContent == original

  test "Editing a UTF-16LE buffer saves valid UTF-16LE bytes":
    let original = "\xFF\xFE" & "a\x00\x0D\x00\x0A\x00"
    let testFile = getTempDir() / "moe_test_utf16le_edit.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    discard buf.insertText(BufferPosition(line: 0, column: 1), "😀")
    check buf.saveFile(testFile).isOk
    # "a😀\r\n" in UTF-16 LE with BOM (😀 = D83D DE00)
    check readFile(testFile) == "\xFF\xFE" & "a\x00\x3D\xD8\x00\xDE\x0D\x00\x0A\x00"

  test "Undecodable UTF-16 BOM file falls back to raw bytes":
    # BOM claims UTF-16 LE but the payload has an odd byte count
    let original = "\xFF\xFE\x41"
    let testFile = getTempDir() / "moe_test_utf16_invalid.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.unknown
    check not buf.hasBom
    check buf.getFileContent == original

  test "Raw buffer writes back the exact bytes it read":
    # One case per shape the save path could rewrite: a trailing newline
    # (endOfLine), no trailing newline, mixed line endings, an even-length
    # payload that fails on content rather than length, and UTF-32.
    const cases = [
      ("trailing newline", "\xFF\xFE\x41\x00\x0A"),
      ("no trailing newline", "\xFF\xFE\x41\x00\x42"),
      ("mixed CRLF and LF", "\xFF\xFE\x41\x00\x0D\x00\x0A\x00\x42\x00\x0A"),
      ("lone high surrogate", "\xFF\xFE\x00\xD8\x41\x00"),
      ("UTF-32", "\xFF\xFE\x00\x00\x41\x00\x00\x00\x0A"),
    ]
    for (name, original) in cases:
      let testFile = getTempDir() / "moe_test_raw_roundtrip.bin"
      writeFile(testFile, original)
      defer:
        removeFile(testFile)

      let buf = newTextBuffer()
      check buf.loadFile(testFile).isOk
      checkpoint(name)
      check buf.keepRaw
      check not buf.allowsTextTransforms
      check buf.getFileContent == original
      check buf.saveFile(testFile).isOk
      check readFile(testFile) == original

  test "Raw buffer refuses to join lines":
    # Join strips both ends and inserts a separator space: byte edits the user
    # never typed.
    let original = "\xFF\xFE\x41\x00\x0A\x42\x00\x0A\x43"
    let testFile = getTempDir() / "moe_test_raw_join.bin"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.keepRaw
    check buf.len == 3

    let r = buf.joinLines(0)

    check r.isErr
    check "raw undecodable bytes" in r.error
    check buf.getFileContent == original
    # One line joins nothing, so there is nothing to refuse.
    check buf.joinLines(2, 1).isOk

  test "UTF-8 BOM file: BOM stripped from buffer, re-emitted on save":
    let original = "\xEF\xBB\xBF" & "ab\ncd\n"
    let testFile = getTempDir() / "moe_test_utf8_bom.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf8
    check buf.hasBom
    check buf.lineEnding == LF
    check buf.endOfLine
    check buf.len == 2
    check buf[0] == "ab"
    check buf[1] == "cd"
    check buf.getFileContent == original

  test "BOM-less UTF-8 file stays BOM-less on save":
    let original = "ab\ncd\n"
    let testFile = getTempDir() / "moe_test_utf8_nobom.txt"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf8
    check not buf.hasBom
    check buf.getFileContent == original

  test "Empty file roundtrips without spurious newline":
    let testFile = getTempDir() / "moe_test_empty.txt"
    writeFile(testFile, "")
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf8
    check not buf.hasBom
    check not buf.endOfLine
    check buf.len == 1
    check buf[0] == ""
    check buf.getFileContent == ""
    check buf.saveFile(testFile).isOk
    check readFile(testFile) == ""

  test "BOM-only files roundtrip as empty content with BOM preserved":
    const cases = [
      ("\xEF\xBB\xBF", CharacterEncoding.utf8, "UTF-8 BOM only"),
      ("\xFF\xFE", CharacterEncoding.utf16Le, "UTF-16LE BOM only"),
      ("\xFE\xFF", CharacterEncoding.utf16Be, "UTF-16BE BOM only"),
      ("\xFF\xFE\x00\x00", CharacterEncoding.utf32Le, "UTF-32LE BOM only"),
      ("\x00\x00\xFE\xFF", CharacterEncoding.utf32Be, "UTF-32BE BOM only"),
    ]
    for (original, expectedEnc, name) in cases:
      let testFile = getTempDir() / "moe_test_bom_only.bin"
      writeFile(testFile, original)
      defer:
        removeFile(testFile)

      let buf = newTextBuffer()
      check buf.loadFile(testFile).isOk
      checkpoint(name)
      check buf.encoding == expectedEnc
      check buf.hasBom
      check not buf.keepRaw
      check buf.allowsTextTransforms
      check not buf.endOfLine
      check buf.len == 1
      check buf[0] == ""
      check buf.getFileContent == original
      check buf.saveFile(testFile).isOk
      check readFile(testFile) == original

  test "Short 3-byte BOM files fall back to raw bytes":
    const raws = [
      ("\xFF\xFE\x41", "UTF-16LE BOM + 1 byte"),
      ("\xFF\xFE\x00", "UTF-16LE BOM + NUL"),
      ("\xFE\xFF\x41", "UTF-16BE BOM + 1 byte"),
    ]
    for (original, name) in raws:
      let testFile = getTempDir() / "moe_test_short_bom_raw.bin"
      writeFile(testFile, original)
      defer:
        removeFile(testFile)

      let buf = newTextBuffer()
      check buf.loadFile(testFile).isOk
      checkpoint(name)
      check buf.encoding == CharacterEncoding.unknown
      check not buf.hasBom
      check buf.keepRaw
      check not buf.allowsTextTransforms
      check buf.getFileContent == original
      check buf.saveFile(testFile).isOk
      check readFile(testFile) == original

  test "UTF-32 BOM precedence preserved for FF FE 00 00 prefix":
    let original = "\xFF\xFE\x00\x00"
    let testFile = getTempDir() / "moe_test_utf32_bom_precedence.bin"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf32Le
    check buf.hasBom
    check not buf.keepRaw
    check buf.len == 1
    check buf.getFileContent == original
    # 4-byte non-BOM with same prefix must be UTF-16, not UTF-32
    let nonBom = "\xFF\xFE\x41\x00"
    writeFile(testFile, nonBom)
    check buf.loadFile(testFile).isOk
    check buf.encoding == CharacterEncoding.utf16Le
    check buf.hasBom
    check not buf.keepRaw
    check buf[0] == "A"
    check buf.getFileContent == nonBom
    check buf.saveFile(testFile).isOk
    check readFile(testFile) == "\xFF\xFE\x41\x00"

suite "Buffer - raw buffers keep every byte":
  test "replaceLine strips CR for text buffers":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")

    check buf.replaceLine(0, "a\rb").isOk

    check buf.getLine(0) == "ab"

  test "replaceLine keeps CR in a raw buffer":
    # 0x0D is ordinary payload in UTF-16/32 bytes (the low half of a code unit,
    # say); dropping it would rewrite parts of the line nobody touched.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.keepRaw = true

    check buf.replaceLine(0, "a\rb").isOk

    check buf.getLine(0) == "a\rb"

  test "insert keeps CR in a raw buffer":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.keepRaw = true

    check buf.insert(1, "a\rb").isOk

    check buf.getLine(1) == "a\rb"

  test "insertText splits on CR for text buffers":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")

    check buf.insertText(BufferPosition(line: 0, column: 5), "a\rb").isOk

    check buf.len == 2
    check buf.getLine(0) == "helloa"
    check buf.getLine(1) == "b"

  test "insertText keeps CR in a raw buffer":
    # Yanking a byte run out of a raw buffer and pasting it back must not turn
    # its 0x0D bytes into line breaks.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")
    buf.keepRaw = true

    check buf.insertText(BufferPosition(line: 0, column: 5), "a\rb").isOk

    check buf.len == 1
    check buf.getLine(0) == "helloa\rb"

  test "Raw buffer round-trips a yanked byte run through paste":
    # A lone high surrogate makes the decode fail, and the 0x0D byte in the
    # next code unit must survive being yanked and pasted back.
    let original = "\xFF\xFE\x00\xD8\x41\x0D\x0A\x00"
    let testFile = getTempDir() / "moe_test_raw_paste_roundtrip.bin"
    writeFile(testFile, original)
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.keepRaw
    let lineCountBefore = buf.len

    let yanked = buf.getLine(0)
    check buf.insertText(
      BufferPosition(line: 0, column: buf.getLine(0).charLen), yanked
    ).isOk

    check buf.len == lineCountBefore
    check buf.getLine(0) == yanked & yanked

  test "transformRange refuses to run outside a transaction":
    # Its delete and insert must undo as one; committing the delete on its own
    # would lose the range if the insert then failed.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")

    let r = buf.transformRange(
      BufferPosition(line: 0, column: 0),
      BufferPosition(line: 0, column: 4),
      "uppercase",
      toUpperAscii,
    )

    check r.isErr
    check "not inside a transaction" in r.error
    check buf.getLine(0) == "hello"

  test "transformRange rewrites the range inside a transaction":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "hello")

    var inner = Result[(), string].err("not run")
    let txr = withTransaction(buf, "uppercase"):
      inner = buf.transformRange(
        BufferPosition(line: 0, column: 0),
        BufferPosition(line: 0, column: 4),
        "uppercase",
        toUpperAscii,
      )
    check txr.isOk
    check inner.isOk

    check buf.getLine(0) == "HELLO"

suite "Buffer - Markdown fenced code block detection":
  test "isCodeBlockLine spans the opening fence, interior, and closing fence":
    let buf = newTextBuffer("intro\n```nim\nlet x = 1\n\necho x\n```\nafter\n")
    buf.language = SourceLanguage.langMarkdown
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    check not buf.isCodeBlockLine(0) # "intro"
    check buf.isCodeBlockLine(1) # ```nim  (opening fence)
    check buf.isCodeBlockLine(2) # let x = 1
    check buf.isCodeBlockLine(3) # blank interior line
    check buf.isCodeBlockLine(4) # echo x
    check buf.isCodeBlockLine(5) # ```    (closing fence)
    check not buf.isCodeBlockLine(6) # "after"

  test "isCodeBlockLine returns false when language is not Markdown":
    # A ```-fenced snippet in a non-Markdown buffer is just text as far as the
    # tokenizer is concerned; the helper must not flag those lines.
    let buf = newTextBuffer("```nim\nlet x = 1\n```\n")
    buf.language = SourceLanguage.langNone
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()

    for i in 0 ..< buf.len:
      check not buf.isCodeBlockLine(i)

suite "Buffer - :set syntax= picks the highlight language":
  const JavaText = "class A {\n  int x = 1; // c\n}\n"

  template loaded(name: string): TextBuffer =
    ## A buffer read from a file named `name` holding `JavaText`.
    let path = getTempDir() / name
    writeFile(path, JavaText)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    removeFile(path)
    buf

  test "A .txt file highlights as Java, keeping its own language":
    let java = loaded("moe_test_syntax_ref.java")
    let buf = loaded("moe_test_syntax_override.txt")
    check buf.language == langNone
    check buf.drawnCells != java.drawnCells

    buf.setSyntaxLanguage(langJava)
    check buf.language == langNone
    check buf.syntaxLanguage == langJava
    check buf.highlightNeedsUpdate
    check buf.incrementalHighlight.isNil

    buf.updateHighlight()
    check buf.drawnCells == java.drawnCells

  test "A reload keeps the language picked, as Vim's :e! does":
    let java = loaded("moe_test_syntax_reload_ref.java")
    let path = getTempDir() / "moe_test_syntax_reload.txt"
    writeFile(path, JavaText)
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    buf.setSyntaxLanguage(langJava)
    buf.updateHighlight()

    check buf.loadFile(path).isOk
    check buf.language == langNone
    check buf.syntaxLanguage == langJava
    check buf.drawnCells == java.drawnCells

  test "Picking the language already in use keeps the caches":
    let buf = loaded("moe_test_syntax_same.java")
    buf.updateHighlight()
    let cache = buf.incrementalHighlight
    check cache != nil

    buf.setSyntaxLanguage(langJava)
    check buf.syntaxLanguage == langJava
    check buf.incrementalHighlight == cache
    check not buf.highlightNeedsUpdate

  test "none highlights nothing, and the file's language drops the pick":
    let buf = loaded("moe_test_syntax_none.java")
    let plain = loaded("moe_test_syntax_none_ref.txt")
    buf.updateHighlight()

    buf.setSyntaxLanguage(langNone)
    check buf.syntaxLanguage == langNone
    check buf.language == langJava
    buf.updateHighlight()
    check buf.drawnCells == plain.drawnCells

    buf.setSyntaxLanguage(langJava)
    check buf.syntaxOverride.isNone
    check buf.syntaxLanguage == langJava

  test "A raw buffer stays unhighlighted, reloads included":
    let path = getTempDir() / "moe_test_syntax_raw.c"
    let raw = "int x = 1; \xC3\x28\n"
    writeFile(path, raw)
    defer:
      removeFile(path)
    let buf = newTextBuffer()
    check buf.loadFile(path).isOk
    check not buf.allowsTextTransforms
    let cells = buf.drawnCells

    buf.syntaxOverride = some(langC)
    check buf.syntaxLanguage == langNone
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.drawnCells == cells

    check buf.loadFile(path).isOk
    check buf.syntaxLanguage == langNone
    check buf.drawnCells == cells

  test "Markdown code blocks follow the language picked":
    let buf = newTextBuffer("intro\n```nim\nlet x = 1\n```\nafter\n")
    buf.setSyntaxLanguage(langMarkdown)
    buf.updateHighlight()

    check not buf.isCodeBlockLine(0)
    check buf.isCodeBlockLine(2)
    check not buf.isCodeBlockLine(4)

suite "Buffer - colors are made as their rows are drawn":
  privateAccess(KeptColors)

  proc load(name, text: string): TextBuffer =
    ## A buffer read from a file named `name`, only its first chunk parsed.
    let path = getTempDir() / name
    writeFile(path, text)
    defer:
      removeFile(path)
    result = newTextBuffer()
    check result.loadFile(path).isOk

  proc loadAll(name, text: string): TextBuffer =
    result = load(name, text)
    while result.continueHighlight(1000):
      discard

  proc numberedC(count: int): string =
    for i in 0 ..< count:
      result.add "int x" & $i & " = 1; // c\n"

  proc fresh(buf: TextBuffer): seq[seq[DrawnCell]] =
    ## What a parse of the whole text of `buf` colors.
    loadAll("moe_test_drawn_fresh.c", buf.lines.toSeq.join("\n")).drawnCells

  proc endFrame() =
    ## A frame that reads nothing.
    beginColorFrame()
    endColorFrame()

  setup:
    endFrame()

  test "the parse keeps line states and no colors":
    let buf = loadAll("moe_test_drawn_none.c", numberedC(3000))
    check buf.highlight.colorSegments.len == 0
    check buf.incrementalHighlight.lineStates.len == buf.len
    check buf.insertText(BufferPosition(line: 5, column: 0), "/* a\n b */\n").isOk
    buf.updateHighlight()
    check buf.highlight.colorSegments.len == 0
    check buf.getColorPair(5, 0) == EditorColorPairIndex.longComment
    check buf.getColorPair(7, 0) == EditorColorPairIndex.keyword
    check buf.drawnCells == buf.fresh

  test "a row the load has not reached has no colors yet":
    let buf = load("moe_test_drawn_load.c", numberedC(3000))
    check buf.isColored(999)
    check not buf.isColored(1500)
    check buf.continueHighlight(1000)
    check buf.isColored(1500)

  test "a row past a re-parse's frontier has no colors until it is reached":
    let buf = loadAll("moe_test_drawn_flight.c", numberedC(3000))
    check buf.insertText(BufferPosition(line: 100, column: 0), "/*\n").isOk
    check buf.updateHighlight(100)
    let frontier = buf.incrementalHighlight.settled - 1
    check buf.getColorPair(0, 0) == EditorColorPairIndex.keyword
    check buf.getColorPair(frontier, 0) == EditorColorPairIndex.longComment
    endFrame()
    check not buf.isColored(frontier + 1)
    while buf.continueHighlight(1000):
      discard
    check buf.getColorPair(frontier + 1, 0) == EditorColorPairIndex.longComment

  test "an edit during the load colors the rows parsed past it":
    let buf = load("moe_test_drawn_flight_load.c", numberedC(5000))
    check buf.insertText(BufferPosition(line: 10, column: 0), "int y;\n").isOk
    check buf.updateHighlight(2000)
    check buf.incrementalHighlight.settled in 2008 ..< buf.len
    check buf.isColored(1500)

  test "an edit the load has not reached colors nothing there":
    let buf = load("moe_test_drawn_band.c", "/*\n" & numberedC(5000))
    check buf.insertText(BufferPosition(line: 3000, column: 0), "int y;").isOk
    discard buf.updateHighlight(100)
    check not buf.isColored(3000)

  test "what the colors are made from changing shows at once":
    let buf = loadAll("moe_test_drawn_stale.c", "int a; // NOTE long enough\n")
    buf.setReservedWords(@[])
    check buf.getColorPair(0, 10) == EditorColorPairIndex.comment

    buf.setReservedWords(toReservedWords(@["NOTE"]))
    check buf.getColorPair(0, 10) == EditorColorPairIndex.reservedWord

    buf.setMaxHighlightLineLength(8)
    buf.updateHighlight()
    check buf.getColorPair(0, 10) == EditorColorPairIndex.default

    buf.setSyntaxLanguage(langPython)
    buf.updateHighlight()
    check buf.getColorPair(0, 0) != EditorColorPairIndex.keyword
    buf.setSyntaxLanguage(langC)
    buf.updateHighlight()
    check buf.getColorPair(0, 0) == EditorColorPairIndex.keyword

    # The same length, so only the version tells the texts apart.
    check buf.replaceLine(0, "abc a; // NOTE long enough").isOk
    buf.updateHighlight()
    check buf.getColorPair(0, 0) != EditorColorPairIndex.keyword

  test "reserved words set after the load show on every row":
    # Opening a file sets them then, and a re-parse would stop at the first
    # row whose state it knows.
    let buf = loadAll("moe_test_drawn_words.c", "int a; // NOTE\n".repeat(1500))
    buf.setReservedWords(toReservedWords(@["NOTE"]))
    buf.updateHighlight()
    for row in [0, 500, 1400]:
      check buf.getColorPair(row, 10) == EditorColorPairIndex.reservedWord

  test "a code block's background follows the theme and the color mode":
    let
      colors = themeColors
      mode = globalColorMode
    defer:
      setThemeColors(colors)
      globalColorMode = mode

    proc blockBg(buf: TextBuffer): ColorValue =
      var walk = SegmentWalk()
      let row = buf.rowColors(1)
      row.getSegmentBg(row.segmentIndex(walk, 0)).get(ColorValue(kind: Default))

    globalColorMode = cmk24bit
    let buf = loadAll("moe_test_drawn_theme.md", "```nim\nlet x = 1\n```\n")
    var picked = colors
    picked[EditorColorPairIndex.markdownCodeBlock].background.rgb = color.rgb("#123456")
    setThemeColors(picked)
    let first = buf.blockBg
    check first == getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    picked[EditorColorPairIndex.markdownCodeBlock].background.rgb = color.rgb("#654321")
    setThemeColors(picked)
    check buf.blockBg == getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg
    check buf.blockBg != first
    globalColorMode = cmk256color
    check buf.blockBg == getThemeStyle(EditorColorPairIndex.markdownCodeBlock).bg

  test "two buffers keep their own colors":
    let
      a = loadAll("moe_test_drawn_a.c", "int a;\n")
      b = loadAll("moe_test_drawn_b.c", "// b;\n")
    check a.getColorPair(0, 0) == EditorColorPairIndex.keyword
    check b.getColorPair(0, 0) == EditorColorPairIndex.comment
    check a.getColorPair(0, 0) == EditorColorPairIndex.keyword

  test "a frame lets go of the colors it does not read":
    let buf = loadAll("moe_test_drawn_frame.c", numberedC(500))
    proc frame(rows: Slice[int]) =
      beginColorFrame()
      for row in rows:
        discard buf.rowColors(row)
      endColorFrame()

    frame(100 .. 139)
    check keptColors.len == 1
    check keptColors[0].run.firstRow == 100
    # Scrolling up a line at a time makes runs that overlap: one is enough.
    for top in countdown(99, 60):
      frame(top .. top + 39)
      check keptColors.len == 1
    # Down, the rows past the run are another one.
    frame(80 .. 119)
    check keptColors.len == 2
    endFrame()
    check keptColors.len == 0

  test "a frame that draws the same rows makes no colors again":
    let buf = loadAll("moe_test_drawn_again.c", numberedC(500))
    discard buf.rowColors(100)
    let colors = keptColors[^1].run.colors
    for _ in 0 ..< 3:
      beginColorFrame()
      for row in 100 .. 130:
        discard buf.rowColors(row)
      endColorFrame()
    check keptColors.len == 1
    check keptColors[0].run.colors == colors

  test "edits outside a frame do not pile colors up":
    let buf = loadAll("moe_test_drawn_pile.c", numberedC(500))
    for i in 0 ..< 20:
      check buf.insertText(BufferPosition(line: 3, column: 0), "/**/").isOk
      buf.updateHighlight()
      discard buf.rowColors(3)
    check keptColors.len == 1

  test "long lines make fewer rows at a time":
    let buf = loadAll("moe_test_drawn_long.c", "int a; // ".repeat(250) & "\n")
    check buf.insertText(
      BufferPosition(line: 0, column: 0), ("int a; ".repeat(400) & "\n").repeat(100)
    ).isOk
    buf.updateHighlight()
    discard buf.rowColors(10)
    let run = keptColors[^1].run
    check run.firstRow == 10
    check run.lastRow in 11 .. 30

  test "a row inside a long comment colors from the comment's start":
    var text = "/*\n"
    for i in 0 ..< 2000:
      text.add "int x" & $i & ";\n"
    let buf = loadAll("moe_test_drawn_comment.c", text & "*/\nint y;\n")
    check buf.getColorPair(1500, 0) == EditorColorPairIndex.longComment
    let run = keptColors[^1].run
    check run.firstRow == 1500
    # The rows above it are not kept.
    check run.colors.colorSegments[0].firstRow == 1500
    check buf.getColorPair(2002, 0) == EditorColorPairIndex.keyword

  test "drawing leaves the kept long line where it is":
    let buf = loadAll("moe_test_drawn_shared.c", "int a;\n" & 'x'.repeat(70_000) & "\n")
    let held = cast[pointer](buf.sharedLine(1))
    discard buf.rowColors(0)
    check cast[pointer](buf.sharedLine(1)) == held

  test "The parsed rows shrink with the buffer":
    let buf = loadAll("moe_test_drawn_shrink.c", numberedC(5000))
    check buf.deleteLines(4000, 4999).isOk
    buf.updateHighlight()
    check not buf.highlightLeft

  test "Colors the buffer's owner made stay":
    let buf = newTextBuffer("--- a\n+++ b\n-x\n+y\n")
    buf.language = langDiff
    let segments = @[
      ColorSegment(
        firstRow: 2,
        lastRow: 2,
        lastColumn: 1,
        color: EditorColorPairIndex.diffViewerDeletedLine,
      )
    ]
    buf.highlight = Highlight(colorSegments: segments, ownColors: true)

    buf.setReservedWords(toReservedWords(@["NOTE"]))
    buf.highlightNeedsUpdate = true
    buf.updateHighlight()
    check buf.highlight.colorSegments == segments
    check buf.getColorPair(2, 0) == EditorColorPairIndex.diffViewerDeletedLine

suite "Buffer - Backend selection":
  teardown:
    # These are process-wide, so restore the stock defaults for later suites.
    setAutoBackendMode(false)
    setConfiguredBackend(GapBuffer)

  test "configured backend wins at any size while auto mode is off":
    setAutoBackendMode(false)
    setConfiguredBackend(Rope)
    check chooseBackendForFile(0) == Rope
    check chooseBackendForFile(AutoBackendLargeFileThreshold * 2) == Rope
    check chooseBackend() == Rope

  test "auto mode switches to PieceTable at the large-file threshold":
    setAutoBackendMode(true)
    setConfiguredBackend(Rope) # ignored while auto mode is on
    check chooseBackendForFile(AutoBackendLargeFileThreshold - 1) == GapBuffer
    check chooseBackendForFile(AutoBackendLargeFileThreshold) == PieceTable
    check chooseBackendForFile(AutoBackendLargeFileThreshold + 1) == PieceTable
    # Without size context, assume a small buffer.
    check chooseBackend() == GapBuffer

suite "Buffer - binary content detection":
  test "a NUL near the start marks the buffer as binary":
    let testFile = getTempDir() / "moe_test_binary_" & $epochTime() & ".bin"
    writeFile(testFile, "\x89PNG\x0D\x0A\x1A\x0A\x00\x00\x00rest")
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check buf.hasBinaryContent

  test "plain text is not marked as binary":
    let testFile = getTempDir() / "moe_test_text_" & $epochTime() & ".txt"
    writeFile(testFile, "hello\nworld\n")
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check not buf.hasBinaryContent

  test "an undecodable byte alone is raw, not binary":
    # Bytes that no decoding reads are kept verbatim; only a NUL says the file
    # is not text at all.
    let testFile = getTempDir() / "moe_test_badbyte_" & $epochTime() & ".txt"
    writeFile(testFile, "caf\xE9 latte\n")
    defer:
      removeFile(testFile)

    let buf = newTextBuffer()
    check buf.loadFile(testFile).isOk
    check not buf.hasBinaryContent
    check buf.keepRaw
    check not buf.allowsTextTransforms
    check buf[0] == "caf\xE9 latte"
    check buf.getFileContent == "caf\xE9 latte\n"

suite "Buffer - loadFileWithContent equivalence":
  test "loadFileWithContent matches loadFile for plain UTF-8":
    let path = getTempDir() / "moe_test_lfwc_plain.txt"
    let content = "hello\nworld\n"
    writeFile(path, content)
    defer:
      removeFile(path)
    let buf1 = newTextBuffer()
    check buf1.loadFile(path).isOk
    let raw = readFile(path)
    let fileSize = getFileSize(path)
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, raw, fileSize).isOk
    check buf1.getTextString == buf2.getTextString
    check buf1.encoding == buf2.encoding
    check buf1.hasBom == buf2.hasBom
    check buf1.lineEnding == buf2.lineEnding
    check buf1.backendKind == buf2.backendKind

  test "loadFileWithContent preserves empty file without spurious newline":
    let path = getTempDir() / "moe_test_lfwc_empty.txt"
    writeFile(path, "")
    defer:
      removeFile(path)
    let buf1 = newTextBuffer()
    check buf1.loadFile(path).isOk
    let raw = readFile(path)
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, raw).isOk
    check buf1.len == 1
    check buf1[0] == ""
    check buf2.len == buf1.len
    check buf2.getTextString == buf1.getTextString
    check buf2.encoding == buf1.encoding
    # Empty files must not gain a trailing newline
    check buf1.endOfLine == false
    check buf2.endOfLine == false
    check buf1.getFileContent == ""
    check buf2.getFileContent == ""
    let savePath = getTempDir() / "moe_test_lfwc_empty_save.txt"
    check buf1.saveFile(savePath).isOk
    check readFile(savePath) == ""
    removeFile(savePath)
    # Direct empty content without file on disk
    let buf3 = newTextBuffer()
    check buf3.loadFileWithContent(path & "_nonexist", "", -1).isOk
    check buf3.len == 1
    check buf3[0] == ""
    check buf3.endOfLine == false
    check buf3.getFileContent == ""

  test "loadFileWithContent handles UTF-8 BOM correctly":
    let path = getTempDir() / "moe_test_lfwc_utf8bom.txt"
    let original = "\xEF\xBB\xBF" & "ab\ncd\n"
    writeFile(path, original)
    defer:
      removeFile(path)
    let buf1 = newTextBuffer()
    check buf1.loadFile(path).isOk
    let raw = readFile(path)
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, raw, raw.len.int64).isOk
    check buf1.encoding == CharacterEncoding.utf8
    check buf1.hasBom
    check buf2.encoding == buf1.encoding
    check buf2.hasBom == buf1.hasBom
    check buf2.getTextString == buf1.getTextString
    check buf2.getFileContent == original

  test "loadFileWithContent handles UTF-16LE BOM correctly":
    let path = getTempDir() / "moe_test_lfwc_utf16le.txt"
    # "a\nb\n" encoded as UTF-16LE with BOM (internal getTextString is "a\nb")
    let original = "\xFF\xFE" & "a\x00\x0A\x00\x62\x00\x0A\x00"
    writeFile(path, original)
    defer:
      removeFile(path)
    let buf1 = newTextBuffer()
    check buf1.loadFile(path).isOk
    let raw = readFile(path)
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, raw).isOk
    check buf1.encoding == CharacterEncoding.utf16Le
    check buf1.hasBom
    check buf2.encoding == buf1.encoding
    check buf2.hasBom == buf1.hasBom
    check buf2.getTextString == buf1.getTextString
    check buf2.getTextString == "a\nb"
    check buf2.getFileContent == original

  test "loadFileWithContent handles UTF-16BE BOM correctly":
    let path = getTempDir() / "moe_test_lfwc_utf16be.txt"
    let original = "\xFE\xFF" & "\x00\x61\x00\x0A\x00\x62\x00\x0A"
    writeFile(path, original)
    defer:
      removeFile(path)
    let buf1 = newTextBuffer()
    check buf1.loadFile(path).isOk
    let raw = readFile(path)
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, raw).isOk
    check buf1.encoding == CharacterEncoding.utf16Be
    check buf2.encoding == buf1.encoding
    check buf2.getTextString == buf1.getTextString
    check buf2.getTextString == "a\nb"
    check buf2.getFileContent == original

  test "loadFileWithContent backend selection respects explicit fileSize vs inferred len":
    setAutoBackendMode(true)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)
    let path = getTempDir() / "moe_test_lfwc_backend.txt"
    let smallContent = "hi"
    # Inferred len (2) -> GapBuffer
    let buf1 = newTextBuffer()
    check buf1.loadFileWithContent(path, smallContent).isOk
    check buf1.backendKind == GapBuffer
    # Explicit large fileSize forces PieceTable even with small content
    let buf2 = newTextBuffer()
    check buf2.loadFileWithContent(path, smallContent, AutoBackendLargeFileThreshold).isOk
    check buf2.backendKind == PieceTable
    # Explicit small fileSize keeps GapBuffer
    let buf3 = newTextBuffer()
    check buf3.loadFileWithContent(
      path, smallContent, AutoBackendLargeFileThreshold - 1
    ).isOk
    check buf3.backendKind == GapBuffer

suite "Buffer - replaceAllLines":
  proc bufferOf(lines: varargs[string]): TextBuffer =
    result = newTextBuffer()
    check result.replaceLine(0, lines[0]).isOk
    for i in 1 ..< lines.len:
      check result.insert(i, lines[i]).isOk

  test "Identical content is not an edit":
    let buf = bufferOf("a", "b", "c")
    let seqBefore = buf.changeSeq
    let changed = buf.replaceAllLines(["a", "b", "c"])
    check changed.isOk
    check changed.get.hunks.len == 0
    check buf.changeSeq == seqBefore

  test "Only the lines that differ are touched":
    let buf = bufferOf("keep", "old", "tail")
    check buf.replaceAllLines(["keep", "new", "tail"]).get.hunks.len > 0
    check buf.len == 3
    check buf[1] == "new"
    # One undo entry covers it, however many lines moved.
    check buf.undo().isOk
    check buf[1] == "old"

  test "The replacement may be longer or shorter than what it replaces":
    let grown = bufferOf("a", "x", "z")
    check grown.replaceAllLines(["a", "1", "2", "3", "z"]).get.hunks.len > 0
    check grown.len == 5
    check grown[2] == "2"

    let shrunk = bufferOf("a", "x", "y", "z")
    check shrunk.replaceAllLines(["a", "z"]).get.hunks.len > 0
    check shrunk.len == 2
    check shrunk[1] == "z"

  test "Replacing every line works and stays one undo entry":
    let buf = bufferOf("a", "b")
    check buf.replaceAllLines(["x", "y", "z"]).get.hunks.len > 0
    check buf.len == 3
    check buf[0] == "x"
    check buf.undo().isOk
    check buf.len == 2
    check buf[0] == "a"

  test "A line between two changes keeps its marker":
    # Scattered changes: everything in between comes through untouched.
    let buf = bufferOf("head", "x", "middle", "y", "tail")
    buf.setLineMarker(2, GitChanged)
    check buf.replaceAllLines(["head", "X", "middle", "Y", "tail"]).get.hunks.len == 2
    check buf[2] == "middle"
    check buf.getLineMarker(2) == some(GitChanged)

  test "A marker below an inserted line moves down with it":
    let buf = bufferOf("a", "b", "c")
    buf.setLineMarker(2, GitChanged)
    check buf.replaceAllLines(["a", "b", "new", "c"]).get.hunks.len == 1
    check buf[3] == "c"
    check buf.getLineMarker(3) == some(GitChanged)

  test "Scattered changes are applied as separate hunks":
    let buf = bufferOf("a", "b", "c", "d", "e")
    let hunks = buf.replaceAllLines(["a", "B", "c", "D", "e"])
    check hunks.get.hunks.len == 2
    check buf[0] == "a"
    check buf[1] == "B"
    check buf[2] == "c"
    check buf[3] == "D"
    check buf[4] == "e"
    # Still one undo entry, however many hunks it took.
    check buf.undo().isOk
    check buf[1] == "b"
    check buf[3] == "d"

  test "An empty replacement leaves the empty buffer, which is one empty line":
    let buf = bufferOf("a", "b")
    check buf.replaceAllLines([]).isOk
    check buf.len == 1
    check buf[0] == ""
    check buf.undo().isOk
    check buf.len == 2
    check buf[1] == "b"

  test "A read-only buffer is refused":
    let buf = bufferOf("a")
    buf.readOnly = true
    check buf.replaceAllLines(["b"]).isErr

  test "Lines are sanitized before they are diffed, so CR is not a change":
    # The buffer strips CR on the way in, so the diff has to see the stripped
    # lines or it calls every line changed.
    let buf = bufferOf("a", "b")
    let seqBefore = buf.changeSeq
    let diff = buf.replaceAllLines(["a\r", "b\r"])
    check diff.isOk
    check diff.get.hunks.len == 0
    check buf.changeSeq == seqBefore
    check buf[0] == "a"

  test "A line separator in the replacement is refused":
    let buf = bufferOf("a", "b")
    check buf.replaceAllLines(["a", "b\nc"]).isErr
    check buf.len == 2
    check buf[1] == "b"

  test "A raw buffer is refused":
    let buf = bufferOf("a")
    buf.keepRaw = true
    check buf.replaceAllLines(["b"]).isErr
    check buf[0] == "a"

  test "The undo entry is described by the caller":
    let buf = bufferOf("a", "b")
    check buf.replaceAllLines(["a", "B"], "sort").isOk
    let entry = buf.undoStack.peekLast
    check entry.kind == ckTransaction
    check entry.transactionDescription == "sort"

  test "Scattered changes are reported as the minimal script":
    let buf = bufferOf("a", "b", "c", "d", "e")
    check buf.replaceAllLines(["a", "B", "c", "D", "e"]).get.exact

  test "Undo and the changelist name the first changed line, not the last":
    let buf = bufferOf("a", "b", "c", "d", "e", "f", "g", "h")
    check buf.replaceAllLines(["A", "b", "c", "d", "e", "f", "G", "h"]).isOk
    check buf.changeList[^1] == BufferPosition(line: 0, column: 0)
    let undone = buf.undo()
    check undone.isOk
    check undone.get == BufferPosition(line: 0, column: 0)

  test "requireExact refuses a coarse script instead of applying it":
    var lines = newSeq[string](2000)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    let buf = newTextBuffer(lines.join("\n"))
    var replacement = newSeq[string](lines.len)
    for i in 0 ..< lines.len:
      # Half the lines survive, so a script exists, but it is far longer than
      # the distance the diff will search.
      replacement[i] = (if i mod 2 == 0: lines[i] else: "other " & $i)
    let seqBefore = buf.changeSeq
    let refused = buf.replaceAllLines(replacement, "filter", requireExact = true)
    check refused.isErr
    check buf.changeSeq == seqBefore
    check buf[1] == "line 1"
    # The same replacement goes in when the caller accepts a coarse script.
    check buf.replaceAllLines(replacement, "filter").isOk
    check buf[1] == "other 1"

  test "A coarse script takes the attachments in the span with it":
    # The rewritten lines hold unrelated text afterwards, so a marker or a
    # bookmark left on them would point at something that never had it.
    var lines = newSeq[string](2000)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    let buf = newTextBuffer(lines.join("\n"))
    buf.setLineMarker(701, LineMarkerKind.GitChanged)
    buf.setDiagnostics(
      dsrcSyntaxCheck,
      @[BufferDiagnostic(startLine: 701, endLine: 701, severity: bdsError)],
    )
    buf.toggleBookmark(701)
    var replacement = newSeq[string](lines.len)
    for i in 0 ..< lines.len:
      replacement[i] = (if i mod 2 == 0: lines[i] else: "other " & $i)
    let diff = buf.replaceAllLines(replacement, "filter")
    check diff.isOk
    check not diff.get.exact
    check buf[701] == "other 701"
    check buf.getLineMarker(701).isNone
    check buf.diagnosticMarker(701).isNone
    check not buf.hasBookmark(701)
    # Undo puts the text and its git marker back; the diagnostic waits for the
    # next check. A bookmark on a deleted line does not survive undo anywhere
    # in the buffer, so it is not checked here.
    check buf.undo().isOk
    check buf[701] == "line 701"
    check buf.getLineMarker(701) == some(LineMarkerKind.GitChanged)
    check buf.diagnosticMarker(701).isNone

  test "A replacement sharing no line takes the attachments with it":
    # The script is minimal -- deleting everything and inserting everything is
    # all there is -- but every row still holds unrelated text afterwards, so
    # nothing may stay behind on it.
    var lines = newSeq[string](300)
    for i in 0 ..< lines.len:
      lines[i] = "line " & $i
    let buf = newTextBuffer(lines.join("\n"))
    buf.setLineMarker(150, LineMarkerKind.GitChanged)
    buf.toggleBookmark(150)
    var replacement = newSeq[string](lines.len)
    for i in 0 ..< lines.len:
      replacement[i] = "new " & $i
    # Refused outright for a caller that cannot afford to lose them.
    let seqBefore = buf.changeSeq
    check buf.replaceAllLines(replacement, "filter", requireExact = true).isErr
    check buf.changeSeq == seqBefore
    let diff = buf.replaceAllLines(replacement, "filter")
    check diff.isOk
    check diff.get.coarse
    check buf[150] == "new 150"
    check buf.getLineMarker(150).isNone
    check not buf.hasBookmark(150)

  test "An exact script keeps the attachments on the lines it does not touch":
    let buf = bufferOf("a", "b", "c", "d", "e")
    buf.setLineMarker(2, LineMarkerKind.GitChanged)
    buf.toggleBookmark(2)
    let diff = buf.replaceAllLines(["a", "B", "c", "D", "e"])
    check diff.get.exact
    check not diff.get.coarse
    check buf.getLineMarker(2) == some(LineMarkerKind.GitChanged)
    check buf.hasBookmark(2)

suite "Buffer - decodeForBuffer":
  test "Lines come back the way a load reads them":
    let decoded = decodeForBuffer("alpha\nbeta\n")
    check decoded.lines == @["alpha", "beta"]
    check decoded.shape.encoding == CharacterEncoding.utf8
    check decoded.shape.lineEnding == LF
    check decoded.shape.endOfLine
    check not decoded.decodeFailed

  test "A trailing newline terminates the last line, it does not start one":
    check decodeForBuffer("alpha\n").lines == @["alpha"]
    check decodeForBuffer("alpha").lines == @["alpha"]
    check not decodeForBuffer("alpha").shape.endOfLine

  test "An empty file is one empty line":
    let decoded = decodeForBuffer("")
    check decoded.lines == @[""]
    check not decoded.shape.endOfLine

  test "Every line ending style normalizes and is reported":
    let crlf = decodeForBuffer("a\r\nb\r\n")
    check crlf.lines == @["a", "b"]
    check crlf.shape.lineEnding == CRLF

    let cr = decodeForBuffer("a\rb\r")
    check cr.lines == @["a", "b"]
    check cr.shape.lineEnding == CR

  test "A BOM is stripped and remembered":
    let decoded = decodeForBuffer("\xEF\xBB\xBFalpha\n")
    check decoded.lines == @["alpha"]
    check decoded.shape.hasBom
    check decoded.shape.encoding == CharacterEncoding.utf8

  test "UTF-16 is decoded to UTF-8":
    let decoded = decodeForBuffer("\xFF\xFE" & "h\x00i\x00\n\x00")
    check decoded.lines == @["hi"]
    check decoded.shape.hasBom
    check decoded.shape.encoding == CharacterEncoding.utf16Le
    check not decoded.decodeFailed

  test "A load holds what the reader read":
    let path = getTempDir() / "moe_test_decode_for_buffer.txt"
    # Backend selection is process-wide; pin it and restore the defaults.
    setAutoBackendMode(false)
    defer:
      setAutoBackendMode(false)
      setConfiguredBackend(GapBuffer)
      removeFile(path)
    # Every backend splits the text itself, so check `lines` against all of
    # them, not only the default a small file would pick.
    for backend in BufferBackend:
      setConfiguredBackend(backend)
      for content in [
        "alpha\nbeta\n",
        "alpha",
        "",
        "a\r\nb\r\n",
        "a\rb\r",
        "a\n\n",
        "\xEF\xBB\xBFalpha\n",
        "\xFF\xFE" & "h\x00i\x00\n\x00",
        "alpha\x00beta\n",
        "\xFF\xFE" & "odd",
      ]:
        writeFile(path, content)
        let loaded = newTextBuffer()
        check loaded.loadFile(path).isOk
        check loaded.backendKind == backend

        let decoded = decodeForBuffer(content)
        var loadedLines: seq[string]
        for line in loaded.lines:
          loadedLines.add line
        check loadedLines == decoded.lines
        check loaded.encoding == decoded.shape.encoding
        check loaded.hasBom == decoded.shape.hasBom
        check loaded.lineEnding == decoded.shape.lineEnding
        check loaded.endOfLine == decoded.shape.endOfLine
        check loaded.hasBinaryContent == decoded.hasBinaryContent
        check loaded.keepRaw == decoded.decodeFailed

  test "Bytes nothing decodes are kept verbatim":
    let raw = "\xFF\xFE" & "odd"
    let decoded = decodeForBuffer(raw)
    check decoded.decodeFailed
    check decoded.lines.join("\n") == raw

  test "Invalid UTF-8 is kept verbatim instead of passing as text":
    let raw = "caf\xE9 latte\n"
    let decoded = decodeForBuffer(raw)
    check decoded.decodeFailed
    check decoded.lines == @["caf\xE9 latte"]
    check decoded.shape.endOfLine
    check decoded.shape.encoding == CharacterEncoding.unknown
    check not decoded.shape.hasBom
    check decoded.attemptedEncoding == some(CharacterEncoding.utf8)

  test "Invalid UTF-8 past the detection sample is still caught":
    # Detection reads only the first sample; the decode reads the rest.
    let raw = repeat("A", EncodingDetectionSampleSize) & "caf\xE9\n"
    let decoded = decodeForBuffer(raw)
    check decoded.decodeFailed
    check decoded.text == raw

  test "A BOM does not survive the text it failed to mark valid":
    # The BOM is part of the bytes a raw buffer has to write back.
    let raw = "\xEF\xBB\xBFcaf\xE9\n"
    let decoded = decodeForBuffer(raw)
    check decoded.decodeFailed
    check decoded.text == raw
    check not decoded.shape.hasBom

  test "UTF-32 surrogates fail the decode instead of entering as text":
    # A surrogate is not a scalar value; taking it as text would put invalid
    # UTF-8 in the buffer for a transform to rewrite as U+FFFD.
    let raw = "\xFF\xFE\x00\x00" & "\x00\xD8\x00\x00"
    let decoded = decodeForBuffer(raw)
    check decoded.decodeFailed
    check decoded.text == raw
    check decoded.shape.encoding == CharacterEncoding.unknown
    check not decoded.shape.hasBom
    check decoded.attemptedEncoding == some(CharacterEncoding.utf32Le)

  test "A buffer with no attributes of its own takes the ones the text came with":
    let buf = newTextBuffer()
    let decoded = decodeForBuffer("\xEF\xBB\xBFalpha\r\n")
    let replaced = buf.replaceWithDecodedText(decoded, "restore", adoptShape = true)
    check replaced.isOk
    check buf.encoding == CharacterEncoding.utf8
    check buf.hasBom
    check buf.lineEnding == CRLF
    check buf.endOfLine

  test "A buffer that has attributes of its own keeps them":
    let buf = newTextBuffer()
    buf.lineEnding = CR
    buf.hasBom = true
    let decoded = decodeForBuffer("alpha\n")
    let replaced = buf.replaceWithDecodedText(decoded, "replace")
    check replaced.isOk
    check buf.getLine(0) == "alpha"
    check buf.lineEnding == CR
    check buf.hasBom

  test "Binary content is reported the way a load reports it":
    let buf = newTextBuffer()
    let decoded = decodeForBuffer("alpha\x00beta\n")
    check decoded.hasBinaryContent
    let replaced = buf.replaceWithDecodedText(decoded, "restore", adoptShape = true)
    check replaced.isOk
    check buf.unusualContentKind == ucBinary
    let notices = buf.takeNotices()
    check notices.len == 1
    check notices[0].kind == bnContent

  test "Bytes no reading accepts are refused, not rewritten":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "keep me")
    # Not valid UTF-8 and not UTF-16/32 either, so the bytes are raw.
    let decoded = decodeForBuffer("caf\xE9\n")
    check decoded.decodeFailed
    let replaced = buf.replaceWithDecodedText(decoded, "restore preserved work")
    check replaced.isErr
    check replaced.error ==
      "Cannot restore preserved work: " &
      "the replacement text holds bytes no decoding read"
    check buf.getLine(0) == "keep me"

  test "The line count answers what the lines would":
    for content in [
      "alpha\nbeta\n",
      "alpha",
      "",
      "a\r\nb\r\n",
      "a\rb\r",
      "a\n\n",
      "\xEF\xBB\xBFalpha\n",
      "\xFF\xFE" & "odd",
    ]:
      let decoded = decodeForBuffer(content)
      check decoded.lineCount == decoded.lines.len

  test "A load and a replacement read the same bytes the same way":
    let path = getTempDir() / "moe_test_decode_for_buffer.txt"
    defer:
      removeFile(path)
    for content in [
      "alpha\nbeta\n",
      "alpha",
      "",
      "a\r\nb\r\n",
      "a\rb\r",
      "\xEF\xBB\xBFalpha\n",
      "\xFF\xFE" & "h\x00i\x00\n\x00",
      "alpha\x00beta\n",
    ]:
      writeFile(path, content)
      let loaded = newTextBuffer()
      check loaded.loadFile(path).isOk

      let replaced = newTextBuffer()
      let decoded = decodeForBuffer(content)
      check replaced.replaceWithDecodedText(decoded, "replace", adoptShape = true).isOk

      check loaded.getTextString == replaced.getTextString
      check loaded.encoding == replaced.encoding
      check loaded.hasBom == replaced.hasBom
      check loaded.lineEnding == replaced.lineEnding
      check loaded.endOfLine == replaced.endOfLine
      check loaded.hasBinaryContent == replaced.hasBinaryContent

  test "What the content turned out to be is recorded whatever the shape does":
    # A buffer that has a file of its own keeps its shape, but the bytes it now
    # holds are still the bytes it now holds.
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "ordinary")
    check buf.unusualContentKind == ucOrdinary

    let binary = decodeForBuffer("alpha\x00beta\n")
    check buf.replaceWithDecodedText(binary, "filter").isOk
    check buf.hasBinaryContent
    check buf.unusualContentKind == ucBinary
    let notices = buf.takeNotices()
    check notices.len == 1
    check notices[0].kind == bnContent

    # And stops being true when clean text replaces it.
    check buf.replaceWithDecodedText(decodeForBuffer("alpha\n"), "filter").isOk
    check not buf.hasBinaryContent
    check buf.unusualContentKind == ucOrdinary

  test "Undecodable bytes are refused, not sanitized in":
    let buf = newTextBuffer()
    discard buf.insertText(BufferPosition(line: 0, column: 0), "keep me")
    let decoded = decodeForBuffer("\xFF\xFE" & "odd")
    check decoded.decodeFailed
    let replaced = buf.replaceWithDecodedText(decoded, "restore preserved work")
    check replaced.isErr
    check buf.getLine(0) == "keep me"
    check not buf.keepRaw

suite "Buffer - sharedLine":
  # Not empty under `-d:SharedLineMinBytes=0`: a test indexes it.
  let long = repeat("a", max(SharedLineMinBytes, 1))
  privateAccess(SharedLine)
  privateAccess(SharedLongLine)

  # In a proc of its own, so no temporary holds the line.
  proc read(b: TextBuffer, line = 0) =
    discard b.sharedLine(line)

  proc keptOf(ids: varargs[BufferId]): seq[SharedLongLine] =
    # Only the given buffers' lines, so a line an earlier test still holds
    # does not count.
    for k in keptLongs:
      if k.buffer in ids:
        result.add k

  test "a long line is read once while the text stays":
    for backend in BufferBackend:
      let b = newTextBuffer(long & "\nb", backend = backend)
      let first = b.sharedLine(0)
      check first.text == long
      check b.sharedLine(0) == first

  test "a short line is copied each time":
    if SharedLineMinBytes <= "abc".len:
      skip()
    else:
      let b = newTextBuffer("abc")
      check b.sharedLine(0).text == "abc"
      check b.sharedLine(0) != b.sharedLine(0)

  test "an edit reads the line again and leaves the old copy as it was":
    for backend in BufferBackend:
      let b = newTextBuffer(long, backend = backend)
      let first = b.sharedLine(0)
      check b.insertText(BufferPosition(line: 0, column: 0), "b").isOk
      let after = b.sharedLine(0)
      check after != first
      check after.text == "b" & long
      check first.text == long

  test "another long line takes its place":
    let b = newTextBuffer(long & "\n" & long)
    b.read 0
    b.read 1
    check keptOf(b.id).len == 1
    check keptOf(b.id)[0].index == 1

  test "a long line someone holds stays beside another":
    let b = newTextBuffer(long & "\n" & long)
    let first = b.sharedLine(0)
    check b.sharedLine(1) != first
    check b.sharedLine(0) == first

  test "searchable replaces undecodable bytes":
    let line = newSharedLine("a\xffb")
    check line.searchable == "a�b"
    check line.text == "a\xffb"
    check newSharedLine("abc").searchable == "abc"

  test "getLine takes the kept line when no one else holds it":
    proc keptText(b: TextBuffer): pointer =
      # In a proc of its own: the line it reads is let go when it returns.
      b.sharedLine(0).text[0].unsafeAddr

    let b = newTextBuffer(long)
    let kept = b.keptText
    var taken = b.getLine(0)
    check taken == long
    check taken[0].addr == kept
    check b.getLine(0) == long

  test "getLine copies the kept line while someone holds it":
    let b = newTextBuffer(long)
    let held = b.sharedLine(0)
    check b.getLine(0) == long
    check held.text == long
    check b.sharedLine(0) == held

  test "a long line of another buffer takes its place":
    let
      a = newTextBuffer(long)
      b = newTextBuffer(long)
    a.read
    b.read
    check keptOf(a.id, b.id).len == 1
    check keptOf(a.id, b.id)[0].buffer == b.id

  test "an edit of another buffer leaves the kept line":
    let
      a = newTextBuffer(long)
      b = newTextBuffer("b")
      first = a.sharedLine(0)
    check b.insertText(BufferPosition(line: 0, column: 0), "x").isOk
    check a.sharedLine(0) == first

  test "a frame that does not read the long line lets it go":
    let b = newTextBuffer(long)
    b.read
    beginSharedLineFrame()
    endSharedLineFrame()
    check keptOf(b.id).len == 0

  test "a frame that does not read a long line someone holds keeps it":
    let b = newTextBuffer(long)
    let held = b.sharedLine(0)
    beginSharedLineFrame()
    endSharedLineFrame()
    check b.sharedLine(0) == held

  test "a frame that reads the long line keeps it":
    let b = newTextBuffer(long)
    beginSharedLineFrame()
    let first = b.sharedLine(0)
    endSharedLineFrame()
    beginSharedLineFrame()
    check b.sharedLine(0) == first
    endSharedLineFrame()
    check b.sharedLine(0) == first

  test "a frame that does not search the long line lets its valid copy go":
    # Each read in a proc of its own, so no temporary holds the line.
    proc search(b: TextBuffer) =
      discard b.sharedLine(0).searchable

    proc read(b: TextBuffer) =
      discard b.sharedLine(0)

    proc hasValid(b: TextBuffer): bool =
      b.sharedLine(0).valid.len > 0

    let b = newTextBuffer(long & "\xff")
    beginSharedLineFrame()
    b.search
    endSharedLineFrame()
    check b.hasValid
    beginSharedLineFrame()
    b.read
    endSharedLineFrame()
    check not b.hasValid
    check b.sharedLine(0).searchable == long & "\uFFFD"

  test "the valid copy stays while someone else holds the line":
    let b = newTextBuffer(long & "\xff")
    let held = b.sharedLine(0)
    discard held.searchable
    beginSharedLineFrame()
    check b.sharedLine(0) == held
    endSharedLineFrame()
    check held.valid.len > 0

  test "a snapshot put back is read again":
    # The same length on both sides, so only the version tells them apart.
    let b = newTextBuffer(long & "é", backend = PieceTable)
    let before = b.takeStorageSnapshot()
    check b.sharedLine(0).text == long & "é"
    check b.replaceLine(0, long & "ab").isOk
    check b.sharedLine(0).text == long & "ab"
    b.restoreStorageSnapshot(before)
    check b.getLineLen(0) == long.len + 1
    check b.sharedLine(0).text == long & "é"
