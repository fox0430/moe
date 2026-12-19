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

## What a draw shows, for tests of the highlight to compare: the parse keeps
## only states, and wrong ones show as wrong colors.

import std/sequtils

import ../src/moepkg/[buffer, color, highlight]
import ../src/moepkg/syntax/tokenizer
from ../src/moepkg/celina_backend import Style

proc parsedCache*(states: openArray[TokenizerState]): IncrementalHighlight =
  ## The cache after a parse of every line.
  initIncrementalHighlight(hbBuiltin, TokenizerState(), states, states.len)

proc parsedCache*(lines: seq[string], language: SourceLanguage): IncrementalHighlight =
  ## The cache after a parse of `lines`, as the editor makes it.
  parsedCache(
    parseLineStates(
      proc(i: int): string =
        lines[i],
      0,
      lines.high,
      TokenizerState(),
      language,
      0,
    ).states
  )

proc parseOn*(
    incr: IncrementalHighlight,
    lineCount: int,
    getLine: proc(i: int): string,
    language: SourceLanguage,
    maxLineLen = 0,
    budgetLines = 0,
): bool {.discardable.} =
  ## `advanceParse` without the parsed-line reporting.
  var parsed: int
  incr.advanceParse(lineCount, getLine, language, maxLineLen, budgetLines, parsed)

proc filled*(segments: openArray[ColorSegment]): seq[ColorSegment] =
  ## `segments` without the empty ones, which show nothing: a parse from the
  ## top and one from a line differ in them.
  segments.filterIt((it.firstRow, it.firstColumn) <= (it.lastRow, it.lastColumn))

proc drawnSegments*(
    incr: IncrementalHighlight,
    lineCount: int,
    getLine: proc(i: int): string,
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
    maxLineLen = 0,
): seq[ColorSegment] =
  ## What a draw of every settled row shows, one `colorRun` after another.
  let settled = min(incr.settled, lineCount)
  var row = 0
  while row < settled:
    let run = incr.colorRun(
      row,
      lineCount,
      settled,
      proc(text: var CappedText, i: int) =
        text.addLine(getLine(i), maxLineLen),
      reservedWords,
      language,
    )
    doAssert run.firstRow == row and run.lastRow >= row
    result.add run.colors.colorSegments.filled.filterIt(it.firstRow < settled)
    row = run.lastRow + 1

proc reuseNothingFrom*(incr: IncrementalHighlight, row: int) =
  ## Leave the next parse no row to meet, so that it goes on to the last line
  ## and through every chunk boundary below `row`.
  incr.noteWrite(row .. high(int), incr.lineCount)

var drawnEdit {.threadvar.}:
  tuple[incr: IncrementalHighlight, row, lineCount, version: int, ongoing: bool]
  ## The edit the last `reparseAndDraw` followed.

proc reparseAndDraw*(
    lineCount: int,
    getLine: proc(i: int): string,
    incr: var IncrementalHighlight,
    segments: var seq[ColorSegment],
    editedRow: int,
    reservedWords: seq[ReservedWord],
    language: SourceLanguage,
    maxLineLen = 0,
    budgetLines = 0,
    version = 0,
): bool {.discardable.} =
  ## Parse on after an edit of `editedRow`, then what a draw shows in
  ## `segments`. Called again for the same edit while lines are left, it goes
  ## on; another `version` is another edit of the row.
  if not drawnEdit.ongoing or
      (drawnEdit.incr, drawnEdit.row, drawnEdit.lineCount, drawnEdit.version) !=
      (incr, editedRow, lineCount, version):
    incr.noteWrite(editedRow .. editedRow, incr.lineCount)
  result = incr.parseOn(lineCount, getLine, language, maxLineLen, budgetLines)
  drawnEdit = (incr, editedRow, lineCount, version, result)
  segments = incr.drawnSegments(lineCount, getLine, reservedWords, language, maxLineLen)

proc getColorPair*(b: TextBuffer, line, col: int): EditorColorPairIndex =
  ## The color a draw gives the character at (`line`, `col`).
  var walk = SegmentWalk()
  let colors = b.rowColors(line)
  b.highlight.getColorPair(colors, col, colors.segmentIndex(walk, col))

type DrawnCell* = tuple[color: EditorColorPairIndex, style: Style]

proc drawnCells*(b: TextBuffer): seq[seq[DrawnCell]] =
  ## The syntax color of every character of `b`, without the overlays.
  let bare = Highlight()
  for line in 0 ..< b.len:
    let colors = b.rowColors(line)
    var
      walk = SegmentWalk()
      cells: seq[DrawnCell]
    for col in 0 ..< b.getLineLen(line):
      let seg = colors.segmentIndex(walk, col)
      cells.add (bare.getColorPair(colors, col, seg), colors.literalStyleAt(seg))
    result.add cells

proc isColored*(b: TextBuffer, line: int): bool =
  ## Whether a draw of `line` finds colors.
  var walk = SegmentWalk()
  b.rowColors(line).segmentIndex(walk, 0) >= 0

proc drawnSegments*(b: TextBuffer): seq[ColorSegment] =
  ## `drawnSegments` of the parse cache of `b`.
  if b.incrementalHighlight != nil:
    result = b.incrementalHighlight.drawnSegments(
      b.len,
      proc(i: int): string =
        b.getLine(i),
      b.reservedWords,
      b.syntaxLanguage,
      b.maxHighlightLineLength,
    )
