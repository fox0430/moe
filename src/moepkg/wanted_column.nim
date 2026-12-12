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

## The column vertical moves aim for (Vim's curswant). It is a screen cell
## counted from the line start, so a tab or a wide character on the way does
## not shift where `j` and `k` land.

import std/[options, unicode]

import types, modes, render_utils, unicode_utils
import buffer/core

iterator cellsOf*(
    text: string, tabStop: int
): tuple[column: int, rune: Rune, cell, width, byte: int] =
  ## Each character of `text` with the cell it starts at, how many it takes
  ## and the byte it starts at.
  var
    column = 0
    cell = 0
    byte = 0
  for (rune, size) in text.chars:
    let width = rune.runeCells(cell, tabStop)
    yield (column, rune, cell, width, byte)
    cell += width
    column.inc
    byte += size

iterator glyphsOf*(
    text: string, tabStop: int
): tuple[column, next: int, rune: Rune, cell, width, byte: int] =
  ## Each character of `text` with the zero-width marks after it, which go
  ## with it as Vim's composing characters do: its column and the one after
  ## its marks, the cell it starts at, how many it takes and the byte it
  ## starts at. A mark that starts the text stands as a character.
  var
    glyph: tuple[column, next: int, rune: Rune, cell, width, byte: int]
    started = false
  for (column, rune, cell, width, byte) in text.cellsOf(tabStop):
    if width == 0 and started:
      glyph.next = column + 1
      continue
    if started:
      yield glyph
    glyph = (column, column + 1, rune, cell, width, byte)
    started = true
  if started:
    yield glyph

proc cellSpan*(text: string, column, tabStop: int): tuple[first, last: int] =
  ## The cells character `column` of `text` takes, as Vim's getvvcol: a
  ## combining mark's are those of the character it follows. Past the end, the
  ## one cell after the text.
  for g in text.glyphsOf(tabStop):
    if column < g.next:
      return (g.cell, g.cell + max(g.width, 1) - 1)
    result = (g.cell + g.width, g.cell + g.width)

proc shownFrom*(
    text: string, leftCell, width, tabStop: int
): tuple[column, cell, startByte, endByte: int] =
  ## The characters of `text`, with the marks after them, that a row `width`
  ## cells wide shows from `leftCell` on: the first one's column and the cell
  ## it starts at, and the bytes from it through the last one starting inside
  ## the row. Past the text, a column per cell after its end, starting at
  ## `leftCell`, and no bytes.
  result = (-1, leftCell, text.len, text.len)
  var columns, cells = 0
  for g in text.glyphsOf(tabStop):
    if result.column < 0:
      if g.cell + max(g.width, 1) > leftCell:
        result = (g.column, g.cell, g.byte, text.len)
    elif g.cell >= leftCell + width:
      result.endByte = g.byte
      return
    columns = g.next
    cells = g.cell + g.width
  if result.column < 0:
    result.column = columns + max(0, leftCell - cells)

proc columnStartingAt*(text: string, cell, tabStop: int): int =
  ## The character of `text` that starts at `cell`, or its end when the text
  ## ends there, else -1, as Vim's getvpos succeeds or fails. A combining mark
  ## starts nowhere, as it goes with the character it follows.
  var width = 0
  for g in text.glyphsOf(tabStop):
    if g.cell >= cell:
      return if g.cell == cell: g.column else: -1
    width = g.cell + g.width
  if width == cell: text.charLen else: -1

proc cursorCell*(text: string, column, tabStop: int, onTabEnd: bool): int =
  ## The cell character `column` of `text` starts at, or with `onTabEnd` its
  ## last cell when it is a tab. Past the end, the width of `text`.
  var at, pos = 0
  while pos < text.len:
    if at < column and text[pos].isPlainAscii:
      # Plain ASCII before the column, one cell a byte, a run at a time.
      let n = text.plainAsciiRun(pos, pos + min(column - at, text.len - pos))
      at += n
      pos += n
      result += n
      continue
    let (rune, size) = text.charAtByte(pos)
    let width = rune.runeCells(result, tabStop)
    if at == column:
      return
        if onTabEnd and rune == TAB_CHAR:
          result + width - 1
        else:
          result
    result += width
    at.inc
    pos += size

proc columnAtCell*(text: string, cell, tabStop: int, mode: EditorMode): int =
  ## The character of `text` that covers `cell`, as Vim's coladvance: on a
  ## shorter line the last character, or past it when the mode rests past it.
  let last = maxCursorColumn(text.charLen, mode)
  if cell == LineEnd:
    return last
  min(screenXToCharIndex(text, 0, cell, tabStop), last)

proc cursorCell(win: EditorWindow, tabStop: int): int =
  if win.buffer.isNil or win.cursor.line notin 0 ..< win.buffer.len:
    return win.cursor.column
  let inFold = win.aimInFold
  if inFold.isSome:
    return inFold.get
  win.buffer.sharedLine(win.cursor.line).text.cursorCell(
    win.cursor.column, tabStop, win.aimsAtTabEnd
  )

proc cursorCell*(s: EditorState): int =
  ## The cell vertical moves take from the cursor (`aimsAtTabEnd` on a tab,
  ## `aimInFold` in a closed fold), as Vim's w_virtcol.
  s.activeWindow.cursorCell(s.tabStop)

proc keepAim*(win: EditorWindow, tabStop: int) =
  ## Keep the column vertical moves from `win` aim for as it is left, as Vim's
  ## update_curswant takes it after each command in the window: edits from
  ## other windows that move its cursor or change its line keep it.
  if win.preferredColumn < 0:
    win.preferredColumn = win.cursorCell(tabStop)

proc aim*(win: EditorWindow, tabStop: int): WantedColumn =
  ## The column vertical moves and scrolls in `win` aim for, with the screen
  ## cell gj and gk aim for: the one kept, else the cursor's cell, as Vim's
  ## update_curswant. Keep it again after moving the cursor.
  result = win.wanted
  if result.cell < 0:
    result.cell = win.cursorCell(tabStop)

proc aim*(s: EditorState): WantedColumn =
  ## The active window's `aim`.
  s.activeWindow.aim(s.tabStop)

proc aimedColumn*(s: EditorState): int =
  ## The cell vertical moves and scrolls aim for (`aim`).
  s.aim.cell

proc columnAtCell(win: EditorWindow, line, cell, tabStop: int): int =
  if win.buffer.isNil or line notin 0 ..< win.buffer.len:
    return 0
  win.buffer.getLine(line).columnAtCell(cell, tabStop, win.mode)

proc columnAtCell*(s: EditorState, line, cell: int): int =
  ## The column on `line` of the active buffer a vertical move aiming for
  ## `cell` lands on.
  s.activeWindow.columnAtCell(line, cell, s.tabStop)

proc scrollCursor*(win: EditorWindow, tabStop: int, to: BufferPosition) =
  ## Move `win`'s cursor as a scroll does, which keeps the column it aimed for
  ## as the one vertical moves want, as Vim keeps curswant.
  if to == win.cursor:
    return
  let aimed = win.aim(tabStop)
  win.cursor = to
  win.wanted = aimed

proc scrollCursor*(win: EditorWindow, tabStop: int, line: int) =
  ## Move `win`'s cursor to `line` as a scroll does: onto the column it aims
  ## for, as Vim's coladvance(curswant).
  win.scrollCursor(
    tabStop,
    BufferPosition(
      line: line, column: win.columnAtCell(line, win.aim(tabStop).cell, tabStop)
    ),
  )

proc scrollCursor*(s: EditorState, to: BufferPosition) =
  ## The active window's `scrollCursor`.
  s.activeWindow.scrollCursor(s.tabStop, to)

proc scrollCursor*(s: EditorState, line: int) =
  ## The active window's `scrollCursor`.
  s.activeWindow.scrollCursor(s.tabStop, line)
