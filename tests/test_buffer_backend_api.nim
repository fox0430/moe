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

## The line/column API every buffer backend shares, run against each backend
## type directly (not through TextBuffer). Behaviour tied to one backend's
## internals stays in that backend's own test file.
## Text passed to the line API never holds '\n' (see the backend modules).

import std/[unittest, strutils]

import ../src/moepkg/buffer_backends/[gap_buffer, sqrt_decomp, rope, piece_table]

proc newBackend(T: typedesc[GapBuffer]): GapBuffer =
  newGapBuffer()

proc newBackend(T: typedesc[GapBuffer], text: string): GapBuffer =
  newGapBuffer(text)

proc newBackend(T: typedesc[SqrtDecomp]): SqrtDecomp =
  newSqrtDecomp()

proc newBackend(T: typedesc[SqrtDecomp], text: string): SqrtDecomp =
  newSqrtDecomp(text)

proc newBackend(T: typedesc[Rope]): Rope =
  newRope()

proc newBackend(T: typedesc[Rope], text: string): Rope =
  newRope(text)

proc newBackend(T: typedesc[PieceTable]): PieceTable =
  newPieceTable()

proc newBackend(T: typedesc[PieceTable], text: string): PieceTable =
  newPieceTable(text)

proc collectChars[T](b: T): string =
  for ch in b.chars:
    result.add ch

proc collectLines[T](b: T): seq[string] =
  for line in b.lines:
    result.add line

template backendApiSuites(B: typedesc, name: string) =
  suite name & " API - Construction":
    test "empty constructor holds one empty line":
      let b = newBackend(B)
      check b.len == 1
      check b.lineCount == 1
      check b[0] == ""
      check $b == ""

    test "text splits on newlines":
      let b = newBackend(B, "hello\nworld")
      check b.len == 2
      check b[0] == "hello"
      check b[1] == "world"

    test "a trailing newline terminates the last line":
      let b = newBackend(B, "hello\nworld\n")
      check b.len == 2
      check b[0] == "hello"
      check b[1] == "world"

    test "len returns the line count":
      check newBackend(B, "line1\nline2\nline3").len == 3

    test "empty string holds one empty line":
      let b = newBackend(B, "")
      check b.len == 1
      check b[0] == ""

    test "newline-only text":
      for (text, count) in [("\n", 1), ("\n\n", 2), ("\n\n\n", 3)]:
        let b = newBackend(B, text)
        check b.len == count
        for i in 0 ..< count:
          check b[i] == ""

    test "multibyte text round-trips":
      for text in [
        "日本語とEnglishと🎌", "日本語\n中文\n한국어\nEmoji 🎉"
      ]:
        let b = newBackend(B, text)
        check $b == text
        check b.len == text.split('\n').len
      let b = newBackend(B, "あいう")
      check b[0].len == 9

    test "a very long line":
      let b = newBackend(B, "X".repeat(10000))
      check b.len == 1
      check b[0].len == 10000
      check ($b).len == 10000

  suite name & " API - Line Access":
    test "getLine and [] return each line":
      let b = newBackend(B, "hello\nworld\nfoo")
      check b.getLine(0) == "hello"
      check b.getLine(1) == "world"
      check b.getLine(2) == "foo"
      check b[1] == "world"

    test "getLine out of range returns empty":
      let b = newBackend(B, "hello")
      check b.getLine(-1) == ""
      check b.getLine(1) == ""
      check b.getLine(100) == ""

    test "an empty middle line":
      let b = newBackend(B, "a\n\nb")
      check b.len == 3
      check b.getLine(1) == ""
      check b[1] == ""
      check b.getLine(2) == "b"
      check b.charAtLineCol(2, 0) == 'b'

    test "an empty middle line made by an edit stays addressable":
      let b = newBackend(B, "first\nsecond")
      b.insertLine(1, "")
      check b.len == 3
      check b.getLine(1) == ""
      check b.getLine(2) == "second"
      check b.charAtLineCol(2, 0) == 's'
      b.deleteLine(1)
      check b.len == 2
      check b.getLine(1) == "second"

  suite name & " API - Character Access":
    test "charAtLineCol returns the byte":
      let b = newBackend(B, "hello\nworld")
      check b.charAtLineCol(0, 0) == 'h'
      check b.charAtLineCol(0, 4) == 'o'
      check b.charAtLineCol(1, 0) == 'w'

    test "charAtLineCol at the line end returns a newline":
      check newBackend(B, "hello\nworld").charAtLineCol(0, 5) == '\n'

    test "charAtLineCol is byte-addressed":
      let b = newBackend(B, "aあb")
      check b.charAtLineCol(0, 0) == 'a'
      check b.charAtLineCol(0, 1) == '\xe3'
      check b.charAtLineCol(0, 4) == 'b'

    test "charAtLineCol out of range raises":
      let b = newBackend(B, "hello")
      expect IndexDefect:
        discard b.charAtLineCol(-1, 0)
      expect IndexDefect:
        discard b.charAtLineCol(1, 0)
      expect IndexDefect:
        discard b.charAtLineCol(0, 10)

  suite name & " API - insertIntoLine":
    test "at the start, middle and end of a line":
      let b = newBackend(B, "wrd")
      b.insertIntoLine(0, 0, "a ")
      check b[0] == "a wrd"
      b.insertIntoLine(0, 3, "o")
      check b[0] == "a word"
      b.insertIntoLine(0, 6, "s")
      check b[0] == "a words"

    test "into another line leaves the rest alone":
      let b = newBackend(B, "AAAA\nBBBB\nCCCC")
      b.insertIntoLine(1, 2, "3")
      b.insertIntoLine(2, 2, "2")
      check $b == "AAAA\nBB3BB\nCC2CC"

    test "into an empty line":
      let b = newBackend(B, "")
      b.insertIntoLine(0, 0, "content")
      check b[0] == "content"

    test "an empty string changes nothing":
      let b = newBackend(B, "Test")
      b.insertIntoLine(0, 2, "")
      check $b == "Test"

    test "at multibyte boundaries":
      for (text, col, ins, expected) in [
        ("こんにちは", 0, "ABC", "ABCこんにちは"),
        ("こんにちは", 9, "XYZ", "こんにXYZちは"),
        ("日本語", 9, "です", "日本語です"),
        ("Hello 🎉 World", 6, "[", "Hello [🎉 World"),
        ("Hello 🎉 World", 10, "]", "Hello 🎉] World"),
        ("Hello世界🌍", 11, " ", "Hello世界 🌍"),
        ("abc日本語def", 3, "XYZ", "abcXYZ日本語def"),
      ]:
        let b = newBackend(B, text)
        b.insertIntoLine(0, col, ins)
        check b[0] == expected

    test "inside a multibyte character is not refused":
      let b = newBackend(B, "こんにちは")
      b.insertIntoLine(0, 1, "X")
      check b[0] == "\xe3X\x81\x93んにちは"

    test "many inserts at the same position":
      let b = newBackend(B, "start")
      for _ in 0 ..< 500:
        b.insertIntoLine(0, 2, "x")
      check b[0] == "st" & "x".repeat(500) & "art"

    test "out of range raises":
      let b = newBackend(B, "Test")
      expect IndexDefect:
        b.insertIntoLine(-1, 0, "X")
      expect IndexDefect:
        b.insertIntoLine(1, 0, "X")
      expect IndexDefect:
        b.insertIntoLine(0, -1, "X")
      expect IndexDefect:
        b.insertIntoLine(0, 100, "X")
      check $b == "Test"

  suite name & " API - insertLine":
    test "at the start, middle and end":
      let b = newBackend(B, "second")
      b.insertLine(0, "first")
      b.insertLine(2, "fourth")
      b.insertLine(2, "third")
      check b.len == 4
      check $b == "first\nsecond\nthird\nfourth"

    test "multibyte content":
      let b = newBackend(B, "あ\nう")
      b.insertLine(1, "い")
      b.insertLine(3, "Emoji 🎉 line")
      check $b == "あ\nい\nう\nEmoji 🎉 line"

    test "into a buffer with no lines":
      let b = newBackend(B, "hello")
      b.deleteLine(0)
      check b.len == 0
      b.insertLine(0, "line0")
      b.insertLine(0, "line-1")
      b.insertLine(2, "line1")
      b.insertLine(1, "line-0.5")
      check collectLines(b) == @["line-1", "line-0.5", "line0", "line1"]

    test "many lines keep random access":
      let b = newBackend(B)
      for i in 0 ..< 1000:
        b.insertLine(i, "line " & $i)
      check b.len == 1001
      for i in 0 ..< 1000:
        check b[i] == "line " & $i
      check b[1000] == ""

    test "many empty lines and a long line":
      let b = newBackend(B)
      for i in 0 ..< 1000:
        b.insertLine(i, "")
      b.insertLine(0, "x".repeat(10000))
      check b.len == 1002
      check b[0].len == 10000
      for i in 1 ..< 1002:
        check b[i] == ""

    test "out of range raises":
      let b = newBackend(B, "Test")
      expect IndexDefect:
        b.insertLine(-1, "bad")
      expect IndexDefect:
        b.insertLine(5, "bad")
      check $b == "Test"

  suite name & " API - deleteLine":
    test "first, middle and last":
      let b = newBackend(B, "a\nb\nc\nd")
      b.deleteLine(1)
      check $b == "a\nc\nd"
      b.deleteLine(0)
      check $b == "c\nd"
      b.deleteLine(1)
      check b.len == 1
      check b[0] == "c"

    test "the only line leaves no lines":
      let b = newBackend(B, "hello")
      b.deleteLine(0)
      check b.len == 0
      check $b == ""
      check collectChars(b) == ""
      check collectLines(b).len == 0

    test "multibyte content":
      let b = newBackend(B, "ASCII\n日本語\nEmoji🎌\nEnd")
      b.deleteLine(1)
      check $b == "ASCII\nEmoji🎌\nEnd"

    test "fill and empty repeatedly":
      let b = newBackend(B)
      for _ in 0 ..< 10:
        for i in 0 ..< 100:
          b.insertLine(i, "Line " & $i)
        check b.len == 101
        while b.len > 1:
          b.deleteLine(0)
        check b.len == 1

    test "append many lines then drain from the end":
      let b = newBackend(B, "line 0")
      for i in 1 ..< 1000:
        b.insertLine(b.len, "line " & $i)
      check b.len == 1000
      for i in countdown(999, 1):
        b.deleteLine(i)
        check b.len == i
        if i mod 100 == 0:
          for j in 0 ..< i:
            check b[j] == "line " & $j
      check collectLines(b) == @["line 0"]

    test "out of range raises":
      let b = newBackend(B, "hello")
      expect IndexDefect:
        b.deleteLine(-1)
      expect IndexDefect:
        b.deleteLine(1)
      check b.len == 1

  suite name & " API - deleteAtLineCol":
    test "within a line":
      for (text, col, count, expected) in [
        ("hello", 0, 1, "ello"),
        ("hello", 1, 1, "hllo"),
        ("hello", 0, 2, "llo"),
        ("hello world", 5, 6, "hello"),
        ("hello world", 6, 5, "hello "),
        ("abc", 2, 1, "ab"),
      ]:
        let b = newBackend(B, text)
        b.deleteAtLineCol(0, col, count)
        check b[0] == expected

    test "multibyte characters":
      for (text, col, count, expected) in [
        ("あいうえお", 3, 3, "あうえお"),
        ("Start 😀 End", 6, 4, "Start  End"),
        ("ABC日本語", 2, 4, "AB本語"),
        ("Test 日本語 🎌 End", 5, 9, "Test  🎌 End"),
      ]:
        let b = newBackend(B, text)
        b.deleteAtLineCol(0, col, count)
        check b[0] == expected

    test "the newline at the line end joins the lines":
      let b = newBackend(B, "hello\nworld")
      b.deleteAtLineCol(0, 5, 1)
      check b.len == 1
      check b[0] == "helloworld"

    test "across lines":
      for (text, line, col, count, expected) in [
        ("hello\nworld", 0, 3, 4, "helorld"),
        ("hello\nworld", 0, 3, 5, "helrld"),
        ("Hello\nWorld", 0, 4, 2, "HellWorld"),
        ("Line1\nLine2\nLine3", 0, 2, 5, "Liine2\nLine3"),
        ("aaa\nbbb\nccc\nddd", 0, 2, 11, "aadd"),
        ("AAA\nBBB\nCCC\nDDD", 0, 1, 8, "ACC\nDDD"),
        ("hello\nworld", 0, 0, 6, "world"),
        ("First\nSecond\nThird", 0, 0, 13, "Third"),
        ("a\n\n\nb", 0, 1, 2, "a\nb"),
        ("\n\nContent", 0, 0, 2, "Content"),
        ("a\nb\nc", 0, 1, 2, "a\nc"),
        ("あいう\nえおか", 0, 6, 7, "あいおか"),
        ("あいう\nえおか", 0, 0, 10, "えおか"),
        ("日本\n語文", 0, 3, 7, "日文"),
        ("A\nB\nC", 1, 0, 1, "A\n\nC"),
      ]:
        let b = newBackend(B, text)
        b.deleteAtLineCol(line, col, count)
        check $b == expected

    test "a count past the end stops at the end":
      for (text, line, col, expected) in [
        ("Line1\nLine2\nLine3", 0, 2, @["Li"]),
        ("aaa\nbbb\nccc", 1, 0, @["aaa", ""]),
        ("hello\nworld", 0, 0, @[""]),
      ]:
        let b = newBackend(B, text)
        b.deleteAtLineCol(line, col, 100)
        check collectLines(b) == expected

    test "from the only, empty line changes nothing":
      let b = newBackend(B, "")
      b.deleteAtLineCol(0, 0, 1)
      check b.len == 1
      check b[0] == ""

    test "the last byte empties the buffer":
      let b = newBackend(B, "A")
      b.deleteAtLineCol(0, 0, 1)
      check b.len == 1
      check $b == ""

    test "out of range or a count below 1 raises":
      let b = newBackend(B, "hello")
      expect IndexDefect:
        b.deleteAtLineCol(-1, 0, 1)
      expect IndexDefect:
        b.deleteAtLineCol(1, 0, 1)
      expect IndexDefect:
        b.deleteAtLineCol(0, 0, 0)
      expect IndexDefect:
        b.deleteAtLineCol(0, 0, -1)
      check $b == "hello"

  suite name & " API - Replace":
    test "replaceLine and []=":
      let b = newBackend(B, "hello\nworld\nfoo")
      b.replaceLine(0, "hi")
      b[1] = "こんにちは"
      b[2] = ""
      check collectLines(b) == @["hi", "こんにちは", ""]

    test "edit a copy of the line and assign it back":
      let b = newBackend(B, "ABC\nDEF")
      var line = b[0]
      line[1] = 'X'
      b[0] = line
      line = b[1]
      line[2] = 'Z'
      b[1] = line
      check $b == "AXC\nDEZ"

    test "modifyLineContent":
      let b = newBackend(B, "abcde\nworld")
      b.modifyLineContent(
        0,
        proc(s: var string) =
          s[0] = 'A'
          s[4] = 'E'
          s.add("!"),
      )
      check b[0] == "AbcdE!"
      check b[1] == "world"

    test "out of range raises":
      let b = newBackend(B, "hello")
      expect IndexDefect:
        b.replaceLine(-1, "bad")
      expect IndexDefect:
        b.replaceLine(1, "bad")
      expect IndexDefect:
        b[5] = "bad"
      expect IndexDefect:
        b.modifyLineContent(
          -1,
          proc(s: var string) =
            discard,
        )
      expect IndexDefect:
        b.modifyLineContent(
          1,
          proc(s: var string) =
            s = "bad",
        )
      check $b == "hello"

  suite name & " API - String Conversion":
    test "$ joins lines with no trailing newline":
      for (text, expected) in [
        ("hello", "hello"),
        ("line1\nline2\nline3", "line1\nline2\nline3"),
        ("Hello\nWorld\n!", "Hello\nWorld\n!"),
        ("hello\n", "hello"),
        ("A\nB\n", "A\nB"),
        ("", ""),
        ("Hello 世界 🌍", "Hello 世界 🌍"),
      ]:
        check $newBackend(B, text) == expected

    test "$ keeps a trailing empty line":
      check $newBackend(B, "hello\n\n") == "hello\n\n"
      check $newBackend(B, "\n\n") == "\n\n"

  suite name & " API - Clear":
    test "clear leaves one empty line and the buffer stays usable":
      let b = newBackend(B, "hello\nworld")
      for _ in 0 ..< 3:
        b.clear()
        check b.len == 1
        check b[0] == ""
        b.insertIntoLine(0, 0, "hello")
        b.insertLine(1, "world")
        check $b == "hello\nworld"

  suite name & " API - Iterators":
    test "chars agrees with $":
      for text in [
        "", "x", "ab\ncd", "hello\n\n", "A\nB\n", "\n\n", "日本\nEmoji🌍", "a\n\nb"
      ]:
        let b = newBackend(B, text)
        check collectChars(b) == $b
      check collectChars(newBackend(B)) == ""

    test "lines yields every line":
      for (text, expected) in [
        ("", @[""]),
        ("hello", @["hello"]),
        ("hello\nworld\nfoo", @["hello", "world", "foo"]),
        ("a\n\nb", @["a", "", "b"]),
        ("hello\n\n", @["hello", ""]),
        ("\n\n", @["", ""]),
      ]:
        check collectLines(newBackend(B, text)) == expected
      check collectLines(newBackend(B)) == @[""]

    test "iterators follow edits":
      let b = newBackend(B, "alpha\nbeta\ngamma")
      b.insertIntoLine(0, 5, "X")
      b.insertLine(1, "new")
      b.deleteLine(3)
      b.deleteAtLineCol(2, 0, 2)
      check collectChars(b) == $b
      check collectChars(b) == "alphaX\nnew\nta"
      let lines = collectLines(b)
      check lines.len == b.len
      for i in 0 ..< b.len:
        check lines[i] == b.getLine(i)

  suite name & " API - Mixed Edits":
    test "byte and line counts follow each edit":
      let b = newBackend(B, "abc\ndef\nghi")
      check ($b).len == 11
      b.insertIntoLine(0, 3, "XYZ")
      check ($b).len == 14
      b.deleteAtLineCol(0, 3, 3)
      check ($b).len == 11
      b.insertLine(1, "new")
      check ($b).len == 15
      check b.len == 4
      b.deleteLine(1)
      check ($b).len == 11
      check b.len == 3
      b.deleteAtLineCol(0, 3, 1)
      check b.len == 2
      check $b == "abcdef\nghi"

    test "line and character edits interleave":
      let b = newBackend(B, "aaa\nbbb\nccc")
      b.insertIntoLine(1, 1, "X")
      check b[1] == "bXbb"
      b.deleteLine(0)
      b.insertLine(0, "new")
      b.deleteAtLineCol(1, 1, 1)
      check $b == "new\nbbb\nccc"

    test "repeated inserts and deletes between fixed ends":
      let b = newBackend(B, "start\nend")
      for i in 0 ..< 100:
        b.insertLine(1, "mid " & $i)
      check b.len == 102
      check b[1] == "mid 99"
      check b[100] == "mid 0"
      for i in countdown(100, 1):
        b.deleteLine(i)
      check $b == "start\nend"

    test "an insert undone by a delete restores the text":
      let b = newBackend(B, "Base")
      for _ in 0 ..< 50:
        b.insertIntoLine(0, 2, "XYZ")
        b.deleteAtLineCol(0, 2, 3)
      check b.len == 1
      check $b == "Base"

  suite name & " API - Memory":
    test "estimateMemoryUsage grows with content and drops on clear":
      let b = newBackend(B, "hello\nworld")
      let small = b.estimateMemoryUsage()
      check small > 0
      for i in 0 ..< 100:
        b.insertLine(i, "x".repeat(100))
      let large = b.estimateMemoryUsage()
      check large > small
      b.clear()
      check b.estimateMemoryUsage() < large

backendApiSuites(GapBuffer, "GapBuffer")
backendApiSuites(SqrtDecomp, "SqrtDecomp")
backendApiSuites(Rope, "Rope")
backendApiSuites(PieceTable, "PieceTable")
