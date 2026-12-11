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

import std/[unittest, strutils, unicode]

import pkg/results
from pkg/celina import
  StyleModifier, Style, ColorValue, ColorKind, `==`, newBuffer, rect, cell, `[]`, `[]=`,
  clearDirty, isDirty, getDirtyRegionSize

import ../src/moepkg/render_utils {.all.}
import ../src/moepkg/[types, color, config, primitives, unicode_utils, wanted_column]
import ../src/moepkg/buffer/[core, edit]

suite "clearBuffer":
  setup:
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.default] = ColorPair(
      foreground: ThemeColor(rgb: Rgb(red: 1, green: 2, blue: 3)),
      background: ThemeColor(rgb: Rgb(red: 4, green: 5, blue: 6)),
    )
    setThemeColors(colors)

  teardown:
    setThemeColors(saved)

  test "Every cell becomes a blank in the normal style":
    # The theme's style must differ from celina's default, or the style check
    # could not tell the two apart.
    check normalStyle() != cell(" ").style

    var buffer = newBuffer(rect(0, 0, 5, 2))
    buffer[0, 0] = cell("あ")
    buffer[3, 0] = cell("x", hyperlink = "https://example.com")
    buffer[4, 1] = cell("y")

    clearBuffer(buffer)

    for y in 0 ..< 2:
      for x in 0 ..< 5:
        let c = buffer[x, y]
        check c.symbol == " "
        check c.style == normalStyle()
        check c.hyperlink == ""

  test "Every cell is marked dirty, also when the area is offset":
    for area in [rect(0, 0, 5, 2), rect(3, 4, 5, 2)]:
      var buffer = newBuffer(area)
      buffer.clearDirty()
      check not buffer.isDirty

      clearBuffer(buffer)

      check buffer.isDirty
      check buffer.getDirtyRegionSize() == area.width * area.height

suite "separatorStyle":
  test "Stays upright when line numbers are italic":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.lineNum].italic = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    check Italic in lineNumStyle().modifiers
    check Italic notin separatorStyle().modifiers
    check separatorStyle().fg == lineNumStyle().fg

  test "Takes the line numbers' bold":
    let saved = themeColors
    var colors = saved
    colors[EditorColorPairIndex.lineNum].italic = true
    colors[EditorColorPairIndex.lineNum].bold = true
    setThemeColors(colors)
    defer:
      setThemeColors(saved)

    check separatorStyle().modifiers == {Bold}

suite "withDefaultColors":
  let base = Style(
    fg: ColorValue(kind: Indexed256, indexed256: 7'u8),
    bg: ColorValue(kind: Indexed256, indexed256: 0'u8),
    modifiers: {Bold},
  )

  test "The default colors come from the base":
    let style = Style(modifiers: {Underline}).withDefaultColors(base)
    check style.fg == base.fg
    check style.bg == base.bg

  test "The modifiers stay the program's":
    check Style(modifiers: {Underline}).withDefaultColors(base).modifiers == {Underline}
    check Style(modifiers: {Reversed}).withDefaultColors(base).modifiers == {Reversed}

  test "A color the program set stays its own":
    let red = ColorValue(kind: Indexed256, indexed256: 1'u8)
    let style = Style(fg: red).withDefaultColors(base)
    check style.fg == red
    check style.bg == base.bg

suite "formatLineNumber":
  # formatLineNumber uses: align($(lineIndex + 1), width - 1) & " "
  # So width 3 means: align to 2 chars + trailing space
  test "single digit line number":
    # Line index 0 should display as "1"
    check formatLineNumber(0, 3) == " 1 " # align("1", 2) = " 1", then add " "
    check formatLineNumber(4, 3) == " 5 "

  test "multi digit line number":
    check formatLineNumber(9, 4) == " 10 " # align("10", 3) = " 10"
    check formatLineNumber(99, 5) == " 100 " # align("100", 4) = " 100"
    check formatLineNumber(999, 6) == " 1000 " # align("1000", 5) = " 1000"

  test "alignment with larger width":
    # Width 5 means align to 4 chars + 1 space
    check formatLineNumber(0, 5) == "   1 "
    check formatLineNumber(9, 5) == "  10 "
    check formatLineNumber(99, 5) == " 100 "

  test "edge case - zero index":
    check formatLineNumber(0, 2) == "1 " # align("1", 1) = "1", then add " "

suite "formatRelativeLineNumber":
  test "current line shows absolute number":
    # Cursor on line index 5 (displayed as 6), width 3
    check formatRelativeLineNumber(5, 5, 3) == " 6 "

  test "lines above cursor show relative distance":
    # Cursor on line 10, checking line 7 -> distance 3
    check formatRelativeLineNumber(7, 10, 3) == " 3 "

  test "lines below cursor show relative distance":
    # Cursor on line 5, checking line 8 -> distance 3
    check formatRelativeLineNumber(8, 5, 3) == " 3 "

  test "adjacent lines show 1":
    check formatRelativeLineNumber(4, 5, 3) == " 1 "
    check formatRelativeLineNumber(6, 5, 3) == " 1 "

  test "larger width alignment":
    # Cursor on line 50, checking line 45 -> distance 5, width 5
    check formatRelativeLineNumber(45, 50, 5) == "   5 "
    # Current line shows absolute: 51
    check formatRelativeLineNumber(50, 50, 5) == "  51 "

  test "first line with cursor far away":
    # Cursor on line 99, checking line 0 -> distance 99
    check formatRelativeLineNumber(0, 99, 5) == "  99 "

suite "tabAdvance":
  test "advances to next tab stop from various columns":
    check tabAdvance(0, 4) == 4
    check tabAdvance(1, 4) == 3
    check tabAdvance(2, 4) == 2
    check tabAdvance(3, 4) == 1

  test "wraps a full tabStop at exact multiples":
    check tabAdvance(4, 4) == 4
    check tabAdvance(8, 4) == 4
    check tabAdvance(80, 8) == 8

  test "coerces non-positive tabStop to 1":
    check tabAdvance(0, 0) == 1
    check tabAdvance(0, -3) == 1
    # With tabStop coerced to 1, every column is a tab stop → advance 1.
    check tabAdvance(5, 0) == 1
    check tabAdvance(7, -1) == 1

suite "calculateWrapCount":
  test "empty line":
    check calculateWrapCount("", 80, 4) == 1

  test "line shorter than max width":
    check calculateWrapCount("a".repeat(40), 80, 4) == 1
    check calculateWrapCount("a".repeat(79), 80, 4) == 1

  test "line exactly at max width":
    check calculateWrapCount("a".repeat(80), 80, 4) == 1

  test "line longer than max width":
    check calculateWrapCount("a".repeat(81), 80, 4) == 2
    check calculateWrapCount("a".repeat(160), 80, 4) == 2
    check calculateWrapCount("a".repeat(161), 80, 4) == 3

  test "very long line":
    check calculateWrapCount("a".repeat(320), 80, 4) == 4
    check calculateWrapCount("a".repeat(400), 80, 4) == 5

  test "small max width":
    check calculateWrapCount("a".repeat(10), 5, 4) == 2
    check calculateWrapCount("a".repeat(15), 5, 4) == 3

  test "line with tabs":
    # Tab at start of 10-col line: tab takes 4 cols, leaves 6 cols for text
    # "\thello" = 4 + 5 = 9 cols, fits in 10
    check calculateWrapCount("\thello", 10, 4) == 1
    # "\thelloworld" = 4 + 10 = 14 cols, wraps at 10
    check calculateWrapCount("\thelloworld", 10, 4) == 2

  test "line with wide characters":
    # Each CJK character is 2 display columns
    # 5 CJK chars = 10 cols, fits in 10
    check calculateWrapCount("あいうえお", 10, 4) == 1
    # 6 CJK chars = 12 cols, wraps at 10
    check calculateWrapCount("あいうえおか", 10, 4) == 2

suite "skipWrapRows":
  test "a long ASCII run is skipped a row at a time":
    let text = repeat('a', 23) & "\tb"
    check text.skipWrapRows(0, 2, 5, 4) == (10, 10, 2)
    check text.skipWrapRows(3, 1, 5, 4) == (8, 5, 1)
    # The tab and b fill the fifth row, the last one.
    check text.skipWrapRows(0, 4, 5, 4) == (20, 20, 4)
    check text.skipWrapRows(0, 9, 5, 4) == (text.len, 25, 5)
    check text.calculateWrapCount(5, 4) == 5
    check (repeat('a', 23) & "\t\tb").calculateWrapCount(5, 4) == 6

suite "displayWidthSubstrWithTabs":
  test "ASCII only - fits in maxWidth":
    let (chars, width) = displayWidthSubstrWithTabs("hello", 0, 10, 4)
    check chars == 5
    check width == 5

  test "ASCII only - exceeds maxWidth":
    let (chars, width) = displayWidthSubstrWithTabs("hello world", 0, 5, 4)
    check chars == 5
    check width == 5

  test "startChar offset":
    # "world" starting from char 6
    let (chars, width) = displayWidthSubstrWithTabs("hello world", 6, 10, 4)
    check chars == 5 # "world"
    check width == 5

  test "tab at segment start":
    # Tab at position 0 expands to 4 columns (tabStop=4)
    let (chars, width) = displayWidthSubstrWithTabs("\thello", 0, 10, 4)
    check chars == 6 # tab + "hello" = 4+5=9 cols, fits in 10
    check width == 9

  test "tab at segment start - tight fit":
    let (chars, width) = displayWidthSubstrWithTabs("\thello", 0, 4, 4)
    check chars == 1 # only the tab fits (4 cols == maxWidth)
    check width == 4

  test "tab expansion relative to segment start":
    # When starting mid-line, tab expansion is relative to segment start
    # "ab\tcd" starting from char 2 (the tab): tab at col 0 of segment = 4 cols
    let (chars, width) = displayWidthSubstrWithTabs("ab\tcd", 2, 10, 4)
    check chars == 3 # tab + "cd" = 4+2=6 cols
    check width == 6

  test "wide characters":
    # Each CJK char is 2 cols; maxWidth=5 fits 2 chars (4 cols), not 3 (6 cols)
    let (chars, width) = displayWidthSubstrWithTabs("あいう", 0, 5, 4)
    check chars == 2
    check width == 4

  test "wide character at boundary":
    # maxWidth=5, "aaaa" = 4 cols, next is "あ" (2 cols) => 6 > 5, won't fit
    let (chars, width) = displayWidthSubstrWithTabs("aaaaあ", 0, 5, 4)
    check chars == 4
    check width == 4

  test "empty string":
    let (chars, width) = displayWidthSubstrWithTabs("", 0, 10, 4)
    check chars == 0
    check width == 0

  test "maxWidth zero or one":
    # Single ASCII char fits in width 1
    let (chars, width) = displayWidthSubstrWithTabs("a", 0, 1, 4)
    check chars == 1
    check width == 1

  test "tab with tabStop 8":
    let (chars, width) = displayWidthSubstrWithTabs("\thello", 0, 10, 8)
    check chars == 3 # tab(8) + "he" = 10
    check width == 10

suite "screenXToCharIndex":
  test "ASCII at position 0":
    check screenXToCharIndex("hello", 0, 0, 4) == 0

  test "ASCII at position 3":
    check screenXToCharIndex("hello", 0, 3, 4) == 3

  test "past end of string":
    check screenXToCharIndex("hi", 0, 10, 4) == 2

  test "with startChar offset":
    # "world" starting from char 6; displayX=2 => 2 chars into "world"
    check screenXToCharIndex("hello world", 6, 2, 4) == 2

  test "tab character":
    # "\thello": tab expands to 4 cols. displayX=3 is within the tab
    check screenXToCharIndex("\thello", 0, 3, 4) == 0
    # displayX=4 is right after tab, on 'h'
    check screenXToCharIndex("\thello", 0, 4, 4) == 1

  test "wide characters":
    # "あいう": あ=cols 0-1, い=cols 2-3, う=cols 4-5
    check screenXToCharIndex("あいう", 0, 0, 4) == 0
    check screenXToCharIndex("あいう", 0, 1, 4) == 0
    check screenXToCharIndex("あいう", 0, 2, 4) == 1
    check screenXToCharIndex("あいう", 0, 4, 4) == 2

  test "empty string":
    check screenXToCharIndex("", 0, 5, 4) == 0

suite "cursorWrapPosition":
  test "no wrap - cursor in first segment":
    let (wrapLine, col) = cursorWrapPosition("hello", 3, 10, 4)
    check wrapLine == 0
    check col == 3

  test "wrap - cursor in second segment":
    # "abcdefghij" (10 chars), maxWidth=5
    # Segment 0: "abcde" (chars 0-4, 5 cols)
    # Segment 1: "fghij" (chars 5-9, 5 cols)
    let (wrapLine, col) = cursorWrapPosition("abcdefghij", 7, 5, 4)
    check wrapLine == 1
    check col == 2 # 'h' is 2 cols into second segment

  test "cursor at segment boundary":
    # "abcdefghij", maxWidth=5
    # Cursor at char 5 ('f') should be at start of segment 1
    let (wrapLine, col) = cursorWrapPosition("abcdefghij", 5, 5, 4)
    check wrapLine == 1
    check col == 0

  test "cursor at last char of first segment":
    let (wrapLine, col) = cursorWrapPosition("abcdefghij", 4, 5, 4)
    check wrapLine == 0
    check col == 4

  test "wide char at wrap boundary":
    # maxWidth=5: "aaaa" = 4 cols, "あ" (2 cols) doesn't fit => seg0 = "aaaa" (4 cols)
    # seg1 starts at char 4 = "あbc"
    let (wrapLine, col) = cursorWrapPosition("aaaaあbc", 4, 5, 4)
    check wrapLine == 1
    check col == 0 # "あ" is at the start of segment 1

  test "wide char at wrap boundary - col in second segment":
    # seg1 = "あbc": cursor at char 5 ('b') = displayCol 2
    let (wrapLine, col) = cursorWrapPosition("aaaaあbc", 5, 5, 4)
    check wrapLine == 1
    check col == 2

  test "tab causes early wrap":
    # maxWidth=6, "\tabcdefg": tab=4 cols, then "ab"=2 cols fills 6.
    # seg0 = "\tab" (3 chars, 6 cols), seg1 = "cdefg"
    let (wrapLine0, col0) = cursorWrapPosition("\tabcdefg", 1, 6, 4) # 'a' in seg0
    check wrapLine0 == 0
    check col0 == 4 # after tab (4 cols)

    let (wrapLine1, col1) = cursorWrapPosition("\tabcdefg", 3, 6, 4) # 'c' in seg1
    check wrapLine1 == 1
    check col1 == 0

  test "empty string":
    let (wrapLine, col) = cursorWrapPosition("", 0, 10, 4)
    check wrapLine == 0
    check col == 0

  test "single character":
    let (wrapLine, col) = cursorWrapPosition("a", 0, 10, 4)
    check wrapLine == 0
    check col == 0

  test "three segments":
    # 15 chars, maxWidth=5 => 3 segments
    let (wrapLine, col) = cursorWrapPosition("abcdefghijklmno", 12, 5, 4)
    check wrapLine == 2
    check col == 2 # 'm' is at col 2 of segment 2

suite "displayWidthWithTabs":
  test "empty string":
    check displayWidthWithTabs("", 4) == 0

  test "simple text without tabs":
    check displayWidthWithTabs("hello", 4) == 5
    check displayWidthWithTabs("abc", 8) == 3

  test "tab at beginning":
    check displayWidthWithTabs("\t", 4) == 4
    check displayWidthWithTabs("\t", 8) == 8

  test "tab in middle":
    check displayWidthWithTabs("ab\t", 4) == 4 # "ab" = 2, tab fills to 4
    check displayWidthWithTabs("abc\t", 4) == 4 # "abc" = 3, tab fills to 4
    check displayWidthWithTabs("abcd\t", 4) == 8 # "abcd" = 4, tab fills to 8

  test "multiple tabs":
    check displayWidthWithTabs("\t\t", 4) == 8
    check displayWidthWithTabs("a\tb\t", 4) == 8 # "a" = 1, tab to 4, "b" = 5, tab to 8

  test "unicode characters":
    # Full-width characters take 2 columns
    check displayWidthWithTabs("日本", 4) == 4

  test "unicode with tabs":
    check displayWidthWithTabs("日\t", 4) == 4 # "日" = 2, tab fills to 4

  test "tab stop edge cases":
    # When tabStop is 0 or negative, should default to 1
    check displayWidthWithTabs("\t", 0) == 1
    check displayWidthWithTabs("\t", -1) == 1

suite "displayWidthUpToWithTabs":
  test "empty string":
    check displayWidthUpToWithTabs("", 0, 4) == 0

  test "simple text":
    check displayWidthUpToWithTabs("hello", 3, 4) == 3 # "hel"
    check displayWidthUpToWithTabs("hello", 5, 4) == 5

  test "with tab at beginning":
    check displayWidthUpToWithTabs("\thello", 1, 4) == 4 # Just the tab
    check displayWidthUpToWithTabs("\thello", 2, 4) == 5 # Tab + "h"

  test "tab in middle":
    check displayWidthUpToWithTabs("ab\tc", 2, 4) == 2 # "ab"
    check displayWidthUpToWithTabs("ab\tc", 3, 4) == 4 # "ab" + tab
    check displayWidthUpToWithTabs("ab\tc", 4, 4) == 5 # "ab" + tab + "c"

  test "charPos exceeds string length":
    check displayWidthUpToWithTabs("abc", 10, 4) == 3

  test "negative charPos":
    check displayWidthUpToWithTabs("abc", -1, 4) == 0

  test "unicode characters":
    check displayWidthUpToWithTabs("日本語", 2, 4) == 4 # "日本" = 4 columns

  test "tab stop edge cases":
    check displayWidthUpToWithTabs("\t", 1, 0) == 1
    check displayWidthUpToWithTabs("\t", 1, -1) == 1

  test "an undecodable byte takes the four cells it is drawn in":
    # The renderer draws it as `<e3>`; a measurement that still counted it as
    # one cell would put the cursor block and the selection edge four columns
    # off the glyph for every character after it on the line.
    check displayWidthUpToWithTabs("\xE3ab", 1, 4) == 4
    check displayWidthUpToWithTabs("\xE3ab", 2, 4) == 5
    check displayWidthUpToWithTabs("\xE3ab", 3, 4) == 6

  test "display columns accumulate exactly the widths the line is drawn with":
    # Pins the invariant the whole model rests on: the column-to-cell walk and
    # the per-character widths the renderer uses must never drift apart.
    for text in ["hello", "日本語abc", "\xE3ab", "a\xF0\x9F\x98b", "\xFF\xFF"]:
      var expected = 0
      var col = 0
      for (rune, _) in text.chars:
        check displayWidthUpToWithTabs(text, col, 4) == expected
        expected += rune.charWidth
        col += 1
      check displayWidthUpToWithTabs(text, col, 4) == expected
      check expected == text.charDisplayWidth

suite "cellSpotOf":
  test "a character's cells":
    check "ab\tc".cellSpotOf(1, false, 80, 4) == CellSpot(first: 1, last: 1)
    check "ab\tc".cellSpotOf(2, false, 80, 4) == CellSpot(first: 2, last: 3, tab: true)
    check "a日b".cellSpotOf(1, false, 80, 4) == CellSpot(first: 1, last: 2)

  test "a combining mark is drawn over the cell after its base":
    check "e\u0301x".cellSpotOf(1, false, 80, 4) == CellSpot(first: 1, last: 1)
    check "e\u0301x".cellSpotOf(2, false, 80, 4) == CellSpot(first: 1, last: 1)

  test "a combining mark past a full wrapped row covers the one cell after it":
    check "abcde\u0301".cellSpotOf(5, true, 5, 4) == CellSpot(first: 5, last: 5)

  test "a negative column is the line start, as cursorWrapPosition has it":
    check "\tab".cellSpotOf(-1, true, 80, 4) == CellSpot()
    check "\tab".cellSpotOf(-1, false, 80, 4) == CellSpot()

  test "past the end, the one cell after the text":
    check "ab".cellSpotOf(2, false, 80, 4) == CellSpot(first: 2, last: 2)
    check "".cellSpotOf(0, false, 80, 4) == CellSpot()
    check "abcdefg".cellSpotOf(7, true, 5, 4) == CellSpot(row: 1, first: 2, last: 2)

  test "a wrapped row counts its cells from its own start":
    check "abcdefghij".cellSpotOf(7, true, 5, 4) == CellSpot(row: 1, first: 2, last: 2)
    check "aaaaあbc".cellSpotOf(4, true, 5, 4) == CellSpot(row: 1, first: 0, last: 1)

  test "a long ASCII run wraps row by row up to the column":
    let text = repeat('a', 23) & "\tb"
    check text.cellSpotOf(22, true, 5, 4) == CellSpot(row: 4, first: 2, last: 2)
    # The tab at cell 3 reaches the stop at 4, leaving the last cell for b.
    check text.cellSpotOf(23, true, 5, 4) ==
      CellSpot(row: 4, first: 3, last: 3, tab: true)
    check text.cellSpotOf(24, true, 5, 4) == CellSpot(row: 4, first: 4, last: 4)
    check text.cellSpotOf(23, false, 5, 4) == CellSpot(first: 23, last: 23, tab: true)
    check text.cellSpotOf(24, true, 0, 4) == CellSpot(row: 24, first: 0, last: 0)

  test "a tab in a wrapped row ends at its right edge":
    check "\t".cellSpotOf(0, true, 3, 8) == CellSpot(first: 0, last: 2, tab: true)
    check "\t".cellSpotOf(0, false, 3, 8) == CellSpot(first: 0, last: 7, tab: true)

  test "agrees with cursorWrapPosition and the cell a cursor starts at":
    let texts = [
      "", "hello", "abcdefghij", "aaaaあbc", "\tabcdefg", "a\tb\tc",
      "日本語のテキスト", "e\u0301x\t日", "\xFF\xFEab",
    ]
    for text in texts:
      for width in [1, 3, 5, 8]:
        for column in 0 .. text.charLen + 1:
          let
            wrapped = text.cellSpotOf(column, true, width, 4)
            flat = text.cellSpotOf(column, false, width, 4)
          check (wrapped.row, wrapped.first) ==
            cursorWrapPosition(text, column, width, 4)
          check wrapped.tab == flat.tab
          check wrapped.last >= wrapped.first
          check flat.last >= flat.first
          if wrapped.tab:
            check wrapped.last ==
              min(wrapped.first + tabAdvance(wrapped.first, 4), width) - 1
          for onTabEnd in [false, true]:
            check (if onTabEnd and flat.tab: flat.last else: flat.first) ==
              text.cursorCell(column, 4, onTabEnd)

suite "findTrailingSpaceStart":
  template findTrailingSpaceStart(text: string): int =
    render_utils.findTrailingSpaceStart(text, text.charLen)

  test "empty string":
    check findTrailingSpaceStart("") == 0

  test "no trailing spaces":
    check findTrailingSpaceStart("hello") == 5
    check findTrailingSpaceStart("abc") == 3

  test "trailing regular spaces":
    check findTrailingSpaceStart("hello   ") == 5
    check findTrailingSpaceStart("a ") == 1

  test "trailing tabs":
    check findTrailingSpaceStart("hello\t") == 5
    check findTrailingSpaceStart("hello\t\t") == 5

  test "trailing full-width spaces":
    check findTrailingSpaceStart("hello\u3000") == 5
    check findTrailingSpaceStart("hello\u3000\u3000") == 5

  test "mixed trailing whitespace":
    check findTrailingSpaceStart("hello \t\u3000") == 5

  test "all whitespace":
    check findTrailingSpaceStart("   ") == 0
    check findTrailingSpaceStart("\t\t") == 0
    check findTrailingSpaceStart("\u3000") == 0

  test "internal spaces preserved":
    check findTrailingSpaceStart("hello world") == 11
    check findTrailingSpaceStart("hello world  ") == 11

  test "unicode text":
    check findTrailingSpaceStart("日本語") == 3
    check findTrailingSpaceStart("日本語  ") == 3

  test "a broken byte before the spaces counts as a character":
    check findTrailingSpaceStart("a\xE3  ") == 2
    check findTrailingSpaceStart("\xE3\x80\x80\x80 ") == 2

  test "a stray continuation byte after U+3000 is not a space":
    check findTrailingSpaceStart("\xE3\x80\x80\x80") == 2

proc makeBufferWithLines(count: int): TextBuffer =
  ## Helper to create a buffer with multiple lines
  var content = ""
  for i in 0 ..< count:
    if i > 0:
      content.add("\n")
    content.add("line " & $i)
  newTextBuffer(content)

suite "calculateLineNumOffset":
  test "empty buffer with line numbers":
    # Even empty buffer has 1 line (empty line), so len = 1
    # 1 digit + 1 spacer = 2
    let buf = newTextBuffer()
    check calculateLineNumOffset(buf, true) == 2

  test "empty buffer without line numbers":
    let buf = newTextBuffer()
    check calculateLineNumOffset(buf, false) == 0

  test "buffer with lines - line numbers shown":
    let buf = makeBufferWithLines(10)
    # 10 lines = 2 digits + 1 spacer = 3
    check calculateLineNumOffset(buf, true) == 3

  test "buffer with lines - line numbers hidden":
    let buf = makeBufferWithLines(10)
    check calculateLineNumOffset(buf, false) == 0

  test "buffer with many lines":
    let buf = makeBufferWithLines(100)
    # 100 lines = 3 digits + 1 spacer = 4
    check calculateLineNumOffset(buf, true) == 4

  test "buffer with 1000+ lines":
    let buf = makeBufferWithLines(1000)
    # 1000 lines = 4 digits + 1 spacer = 5
    check calculateLineNumOffset(buf, true) == 5

suite "findMaxBottomY":
  test "empty windows list":
    let windows: seq[EditorWindow] = @[]
    check findMaxBottomY(windows) == 0

  test "single window":
    var buf = newTextBuffer()
    let win = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 0, height: 20)
    )
    check findMaxBottomY(@[win]) == 20

  test "multiple windows - find max":
    var buf = newTextBuffer()
    let win1 = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 0, height: 10)
    )
    let win2 = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 10, height: 15)
    )
    let win3 = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 0, height: 20)
    )
    check findMaxBottomY(@[win1, win2, win3]) == 25 # win2: 10 + 15 = 25

  test "windows at same position":
    var buf = newTextBuffer()
    let win1 = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 5, height: 10)
    )
    let win2 = EditorWindow(
      viewBuffer: buf, tabBufferId: buf.id, viewport: ViewPort(y: 5, height: 12)
    )
    check findMaxBottomY(@[win1, win2]) == 17 # 5 + 12 = 17

suite "getWrapCount":
  test "matches direct calculateWrapCount":
    let buf = newTextBuffer("aaaaaaaaaabbbbbbbbbbcccccccccc")
    let cache = WrapCountCache()
    let expected = calculateWrapCount(buf.getLine(0), 10, 4)
    check getWrapCount(cache, buf, 0, 10, 4) == expected

  test "populates cache on first call":
    let buf = newTextBuffer("hello world")
    let cache = WrapCountCache()
    check cache.gens.len == 0
    discard getWrapCount(cache, buf, 0, 5, 4)
    check cache.gens.len >= 1
    check cache.gens[0] == cache.currentGen
    check cache.bufferId == buf.id
    check cache.bufferContentVersion == buf.contentVersion
    check cache.viewportWidth == 5
    check cache.tabStop == 4
    check cache.currentGen >= 1

  test "second call returns cached value (key unchanged)":
    let buf = newTextBuffer("the quick brown fox")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 7, 4)
    cache.counts[0] = 999 # poison
    check getWrapCount(cache, buf, 0, 7, 4) == 999

  test "invalidates on buffer contentVersion change":
    var buf = newTextBuffer("aaa bbb ccc")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 4)
    cache.counts[0] = 999
    let r = buf.insertText(BufferPosition(line: 0, column: 0), "X")
    check r.isOk
    check getWrapCount(cache, buf, 0, 5, 4) != 999
    check cache.bufferContentVersion == buf.contentVersion

  test "invalidates after a NoUndo swap of a line (changeSeq unchanged)":
    var buf = newTextBuffer("aaa bbb ccc")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 4)
    cache.counts[0] = 999
    discard buf.replaceLinesNoUndo(0, 1, ["X Y"])
    check getWrapCount(cache, buf, 0, 5, 4) != 999

  test "invalidates after a NoUndo swap that adds a line (changeSeq unchanged)":
    var buf = newTextBuffer("aaa bbb ccc")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 4)
    cache.counts[0] = 999
    discard buf.replaceLinesNoUndo(0, 0, ["X Y"])
    check getWrapCount(cache, buf, 0, 5, 4) != 999

  test "invalidates after a NoUndo swap that drops a line (changeSeq unchanged)":
    var buf = newTextBuffer("aaa bbb ccc\nXXX")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 4)
    cache.counts[0] = 999
    discard buf.replaceLinesNoUndo(0, 1, [])
    check getWrapCount(cache, buf, 0, 5, 4) != 999

  test "invalidates on viewportWidth change":
    let buf = newTextBuffer("aaaaaaaaaabbbbbbbbbb")
    let cache = WrapCountCache()
    let narrow = getWrapCount(cache, buf, 0, 5, 4)
    let wide = getWrapCount(cache, buf, 0, 50, 4)
    check narrow > wide
    check cache.viewportWidth == 50

  test "invalidates on tabStop change":
    let buf = newTextBuffer("\taaaa")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 2)
    discard getWrapCount(cache, buf, 0, 5, 8)
    check cache.tabStop == 8

  test "invalidates when buffer is swapped (different BufferId)":
    let bufA = newTextBuffer("AAAAAAAAAA")
    let bufB = newTextBuffer("BB")
    let cache = WrapCountCache()
    discard getWrapCount(cache, bufA, 0, 5, 4)
    cache.counts[0] = 999
    let r = getWrapCount(cache, bufB, 0, 5, 4)
    check r != 999
    check cache.bufferId == bufB.id

  test "shrinks counts on buffer swap to bound memory":
    # Open a "large" buffer, then swap to a smaller one. The cache must
    # release entries past the new buffer's line count rather than carry
    # them forever.
    var bufLarge = newTextBuffer("a")
    for _ in 1 .. 50:
      let r = bufLarge.insert(bufLarge.len, "x")
      check r.isOk
    let cache = WrapCountCache()
    for i in 0 ..< bufLarge.len:
      discard getWrapCount(cache, bufLarge, i, 5, 4)
    check cache.counts.len == bufLarge.len

    let bufSmall = newTextBuffer("y")
    discard getWrapCount(cache, bufSmall, 0, 5, 4)
    check cache.counts.len <= bufSmall.len + 1

  test "extends gens/counts seqs when buffer grows":
    var buf = newTextBuffer("line0")
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 80, 4)
    check cache.gens.len >= 1
    let r = buf.insert(1, "line1")
    check r.isOk
    discard getWrapCount(cache, buf, 1, 80, 4)
    check cache.gens.len >= 2
    check cache.gens[1] == cache.currentGen

  test "invalidation is O(1) — currentGen bump only, no seq realloc":
    # Regression guard against an eager-fill implementation that would
    # `setLen(buffer.len)` on every key change. Querying only line 0 must
    # leave gens.len at 1 no matter how many invalidations fire.
    var buf = newTextBuffer("line0\nline1\nline2\nline3\nline4")
    check buf.len >= 5
    let cache = WrapCountCache()
    discard getWrapCount(cache, buf, 0, 5, 4)
    check cache.gens.len == 1
    let genAfterFirst = cache.currentGen
    for i in 0 .. 100:
      discard getWrapCount(cache, buf, 0, 5, if i mod 2 == 0: 4 else: 8)
    check cache.gens.len == 1
    check cache.currentGen > genAfterFirst

suite "cachedCellSpot":
  template poisonedThen(cache: WrapCountCache, ask: CellSpot): int =
    ## `first` of the spot `ask` gives, 999 when it is the one kept.
    cache.spot.first = 999
    ask.first

  test "matches cellSpotOf":
    let
      buf = newTextBuffer("ab\tcd日本")
      cache = WrapCountCache()
    for column in 0 .. 8:
      for lineWrap in [false, true]:
        check cache.cachedCellSpot(buf, 0, column, lineWrap, 4, 4) ==
          buf.getLine(0).cellSpotOf(column, lineWrap, 4, 4)

  test "asked again for the same position, does not walk the line again":
    let
      buf = newTextBuffer("hello")
      cache = WrapCountCache()
    discard cache.cachedCellSpot(buf, 0, 3, true, 80, 4)
    check cache.poisonedThen(cache.cachedCellSpot(buf, 0, 3, true, 80, 4)) == 999

  test "walks the line again when anything it depends on changes":
    var buf = newTextBuffer("hello\nworld")
    let
      other = newTextBuffer("hello\nworld")
      cache = WrapCountCache()
    discard cache.cachedCellSpot(buf, 0, 3, true, 80, 4)
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 3, true, 80, 4)) != 999
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 4, true, 80, 4)) != 999
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 4, true, 3, 4)) != 999
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 4, true, 3, 8)) != 999
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 4, false, 3, 8)) != 999
    check cache.poisonedThen(cache.cachedCellSpot(other, 1, 4, false, 3, 8)) != 999

    discard cache.cachedCellSpot(buf, 1, 4, false, 3, 8)
    check buf.insertText(BufferPosition(line: 1, column: 0), "XY").isOk
    check cache.poisonedThen(cache.cachedCellSpot(buf, 1, 4, false, 3, 8)) == 4

  test "without wrap, keeps the spot when only the width changes":
    let
      buf = newTextBuffer("hello")
      cache = WrapCountCache()
    discard cache.cachedCellSpot(buf, 0, 3, false, 80, 4)
    check cache.poisonedThen(cache.cachedCellSpot(buf, 0, 3, false, 40, 4)) == 999

  test "walks the line again after a NoUndo swap (changeSeq unchanged)":
    var buf = newTextBuffer("hello")
    let cache = WrapCountCache()
    discard cache.cachedCellSpot(buf, 0, 3, false, 80, 4)
    discard buf.replaceLinesNoUndo(0, 1, ["\thello"])
    check cache.poisonedThen(cache.cachedCellSpot(buf, 0, 3, false, 80, 4)) == 6

proc newTestState(showStatusLine: bool = true): EditorState =
  let cfg = newEditorConfig()
  cfg.standard.statusLine = showStatusLine
  EditorState(activeWindow: EditorWindow(), config: cfg)

suite "wrappedInputCursor":
  test "empty text":
    check wrappedInputCursor("", 0, 80) == (row: 0, col: 0)

  test "cursor mid-text on a single row":
    check wrappedInputCursor(":edit", 3, 80) == (row: 0, col: 3)

  test "cursor at exact right edge overflows to next row":
    # Text fills the row exactly; cursor after the last char sits at col == width
    check wrappedInputCursor(":aaa", 4, 4) == (row: 1, col: 0)

  test "cursor within a wrapped segment":
    # "0123456789" at width 4 wraps as "0123" / "4567" / "89"
    check wrappedInputCursor("0123456789", 5, 4) == (row: 1, col: 1)

  test "wide CJK characters straddle the wrap boundary":
    # "あい" fills 4 columns, "う" starts the next segment
    check wrappedInputCursor("あいう", 2, 4) == (row: 1, col: 0)
    check wrappedInputCursor("あいう", 3, 4) == (row: 1, col: 2)

suite "wrappedInputRowCount":
  test "empty text is one row":
    check wrappedInputRowCount("", 0, 80) == 1

  test "cursor at exact-width end adds a row":
    check wrappedInputRowCount(":aaa", 4, 4) == 2

  test "wrapped text counts all segments":
    check wrappedInputRowCount("0123456789", 0, 4) == 3

  test "width floor of 1 avoids division blowup":
    check wrappedInputRowCount("abc", 0, 0) == 3

suite "wrap walkers - shared grid":
  ## The reserved height (calculateWrapCount), the cursor cell
  ## (cursorWrapPosition) and the drawn segments (displayWidthSubstrFromByte)
  ## must agree on the same wrap grid (startsNewWrapSegment).

  proc segmentRows(text: string, width, tabStop: int): int =
    ## Count segments the way renderWrappedInput draws them
    if text.len == 0:
      return 1
    var bytePos = 0
    while bytePos < text.len:
      let (_, _, endByte) = displayWidthSubstrFromByte(text, bytePos, width, tabStop)
      bytePos = endByte
      result.inc

  test "drawn segments match calculateWrapCount":
    const Texts = [
      ":" & "a".repeat(100), # plain ASCII
      "/日本語のテキストです".repeat(8), # wide chars
      ":a\tb\tc".repeat(10), # tabs
      ":éaaa".repeat(20), # combining (zero-width) runes
      "x", # single char
      ":ab\xE0cd".repeat(9), # a lead byte the following bytes never complete
      "ab\xE0", # ... and one at the very end, where a lenient walk overruns
      "\xF0\x9F\x98".repeat(7), # a truncated emoji: three standalone bytes
    ]
    for text in Texts:
      for width in [1, 4, 10, 80]:
        check segmentRows(text, width, InputWrapTabStop) ==
          calculateWrapCount(text, width, InputWrapTabStop)

  test "cursor row never exceeds the drawn grid":
    # `charLen`, not `runeLen`: the cursor walks the same characters the grid
    # is drawn from, and the two disagree on a line holding a broken byte.
    let texts =
      ["/wide日本語and\ttábs".repeat(10), "/wide\xE0and\tt\xF0\x9Fbs".repeat(6)]
    for text in texts:
      for width in [4, 10, 80]:
        let rows = segmentRows(text, width, InputWrapTabStop)
        for cursorChar in 0 .. text.charLen:
          let (row, col) = cursorWrapPosition(text, cursorChar, width, InputWrapTabStop)
          check row < rows
          check col <= max(1, width)

  test "skipWrapRows lands where the drawn segments do":
    let texts = [
      "a".repeat(100),
      "日本語のテキストです".repeat(8),
      "a\tb\tc".repeat(10),
      "\tab\t\t".repeat(7),
      "éaaa".repeat(20),
      "e\u0301aa".repeat(20), # a combining mark, some at a row boundary
      "a\u200Db".repeat(20), # a zero-width joiner
      "ab\xE0cd".repeat(9),
      "\xF0\x9F\x98".repeat(7),
    ]
    for text in texts:
      for width in [1, 4, 10, 80]:
        let total = calculateWrapCount(text, width, InputWrapTabStop)
        for fromRow in 0 ..< total:
          # The row start and the characters before it, segment by segment.
          var startByte, startColumn = 0
          for _ in 0 ..< fromRow:
            let (count, _, endByte) =
              displayWidthSubstrFromByte(text, startByte, width, InputWrapTabStop)
            startByte = endByte
            startColumn += count
          var
            endByte = startByte
            columns = 0
          for rows in 1 .. total - fromRow + 1:
            if endByte < text.len:
              let (count, _, nextByte) =
                displayWidthSubstrFromByte(text, endByte, width, InputWrapTabStop)
              endByte = nextByte
              columns += count
            let skip = text.skipWrapRows(startByte, rows, width, InputWrapTabStop)
            check skip.endByte == endByte
            check skip.chars == columns
            check skip.skipped == min(rows, total - fromRow)
            check startColumn + skip.chars <= text.charLen

  test "ASCII other than a tab takes one cell":
    # `charCellsAt` takes this without asking `charWidth`; the walkers that
    # still ask must get the same.
    for b in 0 ..< 0x80:
      if b != 0x09:
        check charWidth(Rune(b)) == 1

  test "skipWrapRows over nothing":
    check "abc".skipWrapRows(0, 0, 4, 8) == (endByte: 0, chars: 0, skipped: 0)
    check "abc".skipWrapRows(3, 2, 4, 8) == (endByte: 3, chars: 0, skipped: 0)

  test "a segment never ends past the text":
    # `runeLenAt` reports the length the lead byte advertised, so a truncated
    # tail walked that way returns a byte offset past the end and the caller
    # slices out of bounds on the per-frame render path.
    for text in ["ab\xE0", "\xF0", "a\xE0\x80", "\xFF"]:
      for width in [1, 2, 4, 80]:
        let (charCount, _, endByte) =
          displayWidthSubstrFromByte(text, 0, width, InputWrapTabStop)
        check endByte <= text.len
        check charCount <= text.charLen

suite "overlayInput":
  test "command overlay includes the ':' prefix":
    let state = newTestState()
    state.enterCommandOverlay()
    state.input.line.text = "edit file"
    state.input.line.cursor = 4
    check state.overlayInput() == (text: ":edit file", cursorChar: 5)

  test "search overlay uses '/' or '?' prompt":
    let state = newTestState()
    state.enterSearchOverlay(Forward)
    state.input.line.text = "foo"
    state.input.line.cursor = 2
    check state.overlayInput() == (text: "/foo", cursorChar: 3)

    state.input.search.direction = Backward
    check state.overlayInput() == (text: "?foo", cursorChar: 3)

  test "rename overlay pins the cursor at the end":
    let state = newTestState()
    state.enterRenameOverlay("oldName", 0, 0)
    check state.overlayInput() == (text: "Rename: oldName", cursorChar: 15)

suite "commandLineAreaHeight":
  test "steady state floor is one row":
    let state = newTestState()
    check state.commandLineAreaHeight(80) == 1

  test "non-positive width falls back to the steady floor":
    let state = newTestState()
    state.enterCommandOverlay()
    state.input.line.text = "a".repeat(200)
    check state.commandLineAreaHeight(0) == 1
    check state.commandLineAreaHeight(-1) == 1

  test "long command input wraps and grows the area":
    let state = newTestState()
    state.enterCommandOverlay()
    # ":"  + 9 chars = 10 columns -> 3 rows at width 4
    state.input.line.text = "a".repeat(9)
    state.input.line.cursor = 0
    check state.commandLineAreaHeight(4) == 3

  test "overlay growth is capped at MaxStatusMessageLines":
    let state = newTestState()
    state.enterCommandOverlay()
    state.input.line.text = "a".repeat(80 * (MaxStatusMessageLines + 5))
    state.input.line.cursor = 0
    check state.commandLineAreaHeight(80) == MaxStatusMessageLines

  test "multi-line status message grows the area":
    let state = newTestState()
    state.setStatusQuiet("a\nb\nc")
    check state.commandLineAreaHeight(80) == 3

  test "status message line count is capped":
    let state = newTestState()
    state.setStatusQuiet("x\n".repeat(MaxStatusMessageLines + 5) & "x")
    check state.commandLineAreaHeight(80) == MaxStatusMessageLines

suite "bottomAreaHeight":
  test "steady state: the command row and the status line above it":
    check newTestState().bottomAreaHeight(80) == 2
    check newTestState(showStatusLine = false).bottomAreaHeight(80) == 1

  test "grown area keeps the status line right above it":
    let state = newTestState()
    state.setStatusQuiet("a\nb\nc")
    check state.bottomAreaHeight(80) == 4

  test "no extra row without a status line":
    let state = newTestState(showStatusLine = false)
    state.setStatusQuiet("a\nb\nc")
    check state.bottomAreaHeight(80) == 3
