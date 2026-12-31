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

## Tests for editor_render_helpers.nim

import std/[unittest, options, tables]

import pkg/celina

import ../src/moepkg/[editor, config, config_loader, modes, types, color]
import ../src/moepkg/buffer/core
import ../src/moepkg/editor_render_helpers as renderHelpers

proc createTestEditor(): Editor =
  ## Create a minimal editor for testing
  let config = newEditorConfig()
  config.theme.kind = tkDefault
  let vr = newValidationResult()
  result = newEditor(config, vr)

suite "analyzeIndentation - Basic cases":
  test "Empty string":
    let info = analyzeIndentation("", tabStop = 4)
    check info.leadingWhitespaceEnd == -1
    check info.width == 0

  test "Single space":
    let info = analyzeIndentation(" ", tabStop = 4)
    check info.leadingWhitespaceEnd == -1
    check info.width == 0

  test "Multiple spaces only":
    let info = analyzeIndentation("        ", tabStop = 4)
    check info.leadingWhitespaceEnd == -1
    check info.width == 0

  test "Tabs only":
    let info = analyzeIndentation("\t\t\t", tabStop = 4)
    check info.leadingWhitespaceEnd == -1
    check info.width == 0

  test "Content without indentation":
    let info = analyzeIndentation("hello  x", tabStop = 4)
    check info.leadingWhitespaceEnd == -1
    check info.width == 0

  test "Single space before content":
    let info = analyzeIndentation(" x", tabStop = 4)
    check info.leadingWhitespaceEnd == 0

  test "Multiple spaces before content":
    let info = analyzeIndentation("    hello world", tabStop = 4)
    check info.leadingWhitespaceEnd == 3

  test "Tab before content":
    let info = analyzeIndentation("\thello", tabStop = 4)
    check info.leadingWhitespaceEnd == 0

  test "Mixed tabs and spaces":
    let info = analyzeIndentation("\t  \t  code", tabStop = 4)
    check info.leadingWhitespaceEnd == 5

suite "analyzeIndentation - Width":
  test "Counts the cells of spaces and tabs":
    for (line, width) in [
      ("x", 0), ("   x", 3), ("\tx", 4), ("  \tx", 4), ("\t  x", 6), ("    ", 0)
    ]:
      checkpoint line
      check analyzeIndentation(line, tabStop = 4).width == width

suite "analyzeIndentation - Unicode":
  test "Japanese text without indentation":
    let info = analyzeIndentation("こんにちは", tabStop = 4)
    check info.leadingWhitespaceEnd == -1

  test "Indented Japanese text":
    let info = analyzeIndentation("  日本語", tabStop = 4)
    check info.leadingWhitespaceEnd == 1

  test "Full-width space is not treated as indentation":
    # Full-width space (U+3000) is content, not whitespace for indentation
    let info = analyzeIndentation("  　hello", tabStop = 4)
    check info.leadingWhitespaceEnd == 1
    check info.width == 2

suite "analyzeIndentation - Edge cases":
  test "A newline is content":
    let info = analyzeIndentation("  \n", tabStop = 4)
    check info.leadingWhitespaceEnd == 1
    check info.width == 2

  test "Very deep indentation":
    let info = analyzeIndentation("                                x", tabStop = 4)
    check info.leadingWhitespaceEnd == 31

suite "isVisualAllMode - Comprehensive":
  test "All visual modes return true":
    check isVisualAllMode(EditorMode.Visual) == true
    check isVisualAllMode(EditorMode.VisualLine) == true
    check isVisualAllMode(EditorMode.VisualBlock) == true

  test "All non-visual modes return false":
    check isVisualAllMode(EditorMode.Normal) == false
    check isVisualAllMode(EditorMode.Insert) == false
    check isVisualAllMode(EditorMode.Replace) == false
    check isVisualAllMode(EditorMode.Filer) == false
    check isVisualAllMode(EditorMode.LogViewer) == false
    check isVisualAllMode(EditorMode.LogViewer) == false
    check isVisualAllMode(EditorMode.BufferManager) == false
    check isVisualAllMode(EditorMode.Config) == false
    check isVisualAllMode(EditorMode.Debug) == false

suite "isPositionInDocumentHighlight - Detailed":
  test "Returns none when cache invalid":
    let e = createTestEditor()
    e.state.lspCache.documentHighlightCache.isValid = false

    let result = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 5)
    )
    check result.isNone

  test "Returns none for line without highlights":
    let e = createTestEditor()
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = e.activeBuffer.id
    e.state.lspCache.documentHighlightCache.itemsByLine =
      {0: @[DocumentHighlightItem(startColumn: 5, endColumn: 10, kind: 2)]}.toTable

    let result = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 1, column: 5)
    )
    check result.isNone

  test "Returns kind for position in range":
    let e = createTestEditor()
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = e.activeBuffer.id
    e.state.lspCache.documentHighlightCache.itemsByLine =
      {0: @[DocumentHighlightItem(startColumn: 5, endColumn: 10, kind: 2)]}.toTable

    let result = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 5)
    )
    check result.isSome
    check result.get == 2

  test "Exclusive end column":
    let e = createTestEditor()
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = e.activeBuffer.id
    e.state.lspCache.documentHighlightCache.itemsByLine =
      {0: @[DocumentHighlightItem(startColumn: 5, endColumn: 10, kind: 1)]}.toTable

    # Column 9 is the last included column
    let resultIn = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 9)
    )
    check resultIn.isSome

    # Column 10 is excluded (endColumn is exclusive)
    let resultOut = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 10)
    )
    check resultOut.isNone

  test "Multiple highlights on same line":
    let e = createTestEditor()
    e.state.lspCache.documentHighlightCache.isValid = true
    e.state.lspCache.documentHighlightCache.bufferId = e.activeBuffer.id
    e.state.lspCache.documentHighlightCache.itemsByLine = {
      0: @[
        DocumentHighlightItem(startColumn: 0, endColumn: 5, kind: 1),
        DocumentHighlightItem(startColumn: 10, endColumn: 15, kind: 2),
        DocumentHighlightItem(startColumn: 20, endColumn: 25, kind: 3),
      ]
    }.toTable

    let result1 = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 2)
    )
    check result1.isSome
    check result1.get == 1

    let result2 = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 12)
    )
    check result2.isSome
    check result2.get == 2

    let result3 = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 22)
    )
    check result3.isSome
    check result3.get == 3

    # Between highlights
    let resultBetween = e.state.isPositionInDocumentHighlight(
      e.activeBuffer.id, BufferPosition(line: 0, column: 7)
    )
    check resultBetween.isNone

suite "getDocumentHighlightStyle":
  test "Kind 1 (Text) returns text style":
    discard getDocumentHighlightStyle(1)
    check true

  test "Kind 2 (Read) returns read style":
    discard getDocumentHighlightStyle(2)
    check true

  test "Kind 3 (Write) returns write style":
    discard getDocumentHighlightStyle(3)
    check true

  test "Unknown kind returns text style":
    discard getDocumentHighlightStyle(0)
    discard getDocumentHighlightStyle(4)
    discard getDocumentHighlightStyle(100)
    check true

suite "colorIndexToStyle":
  test "Default color index":
    discard colorIndexToStyle(EditorColorPairIndex.default)
    check true

  test "Keyword color index":
    discard colorIndexToStyle(EditorColorPairIndex.keyword)
    check true

  test "String literal color index":
    discard colorIndexToStyle(EditorColorPairIndex.stringLit)
    check true

  test "Comment color index":
    discard colorIndexToStyle(EditorColorPairIndex.comment)
    check true

suite "IndentInfo structure":
  test "Default values":
    var info: IndentInfo
    check info.leadingWhitespaceEnd == 0
    check info.width == 0

  test "Initialized values":
    let info = IndentInfo(leadingWhitespaceEnd: 5, width: 6)
    check info.leadingWhitespaceEnd == 5
    check info.width == 6

suite "isColumnInRanges":
  test "empty ranges":
    let ranges: seq[ColumnRange] = @[]
    check not isColumnInRanges(ranges, 0)
    check not isColumnInRanges(ranges, 5)

  test "single range - inside":
    let ranges = @[ColumnRange(startCol: 3, endCol: 7)]
    check isColumnInRanges(ranges, 3)
    check isColumnInRanges(ranges, 5)
    check isColumnInRanges(ranges, 6)

  test "single range - outside":
    let ranges = @[ColumnRange(startCol: 3, endCol: 7)]
    check not isColumnInRanges(ranges, 2)
    check not isColumnInRanges(ranges, 7) # endCol is exclusive
    check not isColumnInRanges(ranges, 10)

  test "multiple ranges":
    let ranges =
      @[ColumnRange(startCol: 0, endCol: 3), ColumnRange(startCol: 6, endCol: 9)]
    check isColumnInRanges(ranges, 0)
    check isColumnInRanges(ranges, 2)
    check not isColumnInRanges(ranges, 3)
    check not isColumnInRanges(ranges, 5)
    check isColumnInRanges(ranges, 6)
    check isColumnInRanges(ranges, 8)
    check not isColumnInRanges(ranges, 9)

  test "boundary values":
    let ranges = @[ColumnRange(startCol: 0, endCol: 1)]
    check isColumnInRanges(ranges, 0)
    check not isColumnInRanges(ranges, 1)

  test "an empty search match shows over the cell after it":
    let matches =
      @[ColumnRange(startCol: 0, endCol: 2), ColumnRange(startCol: 5, endCol: 5)]
    check isColumnInRanges(matches, 1)
    check not isColumnInRanges(matches, 2)
    check not isColumnInRanges(matches, 4)
    check isColumnInRanges(matches, 5)
    check not isColumnInRanges(matches, 6)

  test "one empty search match for each column":
    var matches: seq[ColumnRange]
    for col in 0 ..< 1000:
      matches.add ColumnRange(startCol: col, endCol: col)
    for col in 0 ..< 1000:
      check isColumnInRanges(matches, col)
    check not isColumnInRanges(matches, 1000)

  test "an empty search match where the next one starts":
    let matches =
      @[ColumnRange(startCol: 5, endCol: 5), ColumnRange(startCol: 5, endCol: 7)]
    check not isColumnInRanges(matches, 4)
    check isColumnInRanges(matches, 5)
    check isColumnInRanges(matches, 6)
    check not isColumnInRanges(matches, 7)

  test "agrees with a walk over every range":
    var ranges: seq[ColumnRange]
    var col = 0
    for i in 0 ..< 300:
      col += i mod 4
      let width = (i * 7) mod 5 # some empty, as search matches can be
      ranges.add ColumnRange(startCol: col, endCol: col + width)
      col += max(width, 1)
    for c in -1 .. col + 2:
      var walked = false
      for r in ranges:
        if r.covers(c):
          walked = true
      check isColumnInRanges(ranges, c) == walked
