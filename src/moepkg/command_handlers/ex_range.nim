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

## The lines an Ex range names in a buffer.

import std/options

import pkg/results

import ../command_line
import ../buffer/[core, fold]

proc markLine(buffer: TextBuffer, mark: string): Result[int, string] =
  ## The 0-based line of `mark`. `<` and `>` are the top and bottom line of the
  ## last Visual area, whichever way it was selected.
  let line =
    case mark
    of "<":
      buffer.lastVisual.map(
        proc(area: VisualArea): int =
          min(area.start.line, area.cursor.line)
      )
    of ">":
      buffer.lastVisual.map(
        proc(area: VisualArea): int =
          max(area.start.line, area.cursor.line)
      )
    else:
      if mark.len != 1 or mark[0] notin {'a' .. 'z'}:
        return err("E78: Unknown mark: " & mark)
      buffer.namedMarks[mark[0]].map(
        proc(pos: BufferPosition): int =
          pos.line
      )
  if line.isNone or line.get >= buffer.len:
    return err("Mark not set: " & mark)
  ok line.get

proc addressLine*(
    a: ExAddress, buffer: TextBuffer, currentLine: int
): Result[int, string] =
  ## The 0-based line `a` names, which may be one the buffer does not have: -1
  ## is line 0, the gap above the first line. Only a mark can fail.
  case a.base
  of eabCurrent:
    ok satAdd(currentLine, a.offset)
  of eabLine:
    ok a.numberedLine
  of eabLast:
    ok satAdd(buffer.len - 1, a.offset)
  of eabMark:
    ok satAdd(?buffer.markLine(a.mark), a.offset)

proc resolveAddress(
    a: ExAddress, buffer: TextBuffer, currentLine: int
): Result[int, string] =
  ## The 0-based line an address names, -1 for line 0, or why the buffer has
  ## none.
  ##
  ## The only place an address is judged: the parser cannot tell that `:0` and
  ## `:1-1` name the same line.
  let line = ?a.addressLine(buffer, currentLine)
  # Line 0 is the gap above the first line and addresses it: `:0,5d` and
  # `:1-1,5d` both start at line 1. Anything further up is refused.
  if line < -1 or line >= buffer.len:
    return err("Line out of range")
  ok line

proc resolveExLines*(
    buffer: TextBuffer, range: ExLineRange, currentLine: int
): Result[tuple[first, last: int], string] =
  ## The 0-based lines `range` names, folds aside, or why it names none. `%`
  ## clamps to the buffer; a typed address is refused rather than moved.
  var first, last: int
  case range.kind
  of erkAll:
    first = 0
    last = buffer.len - 1
  of erkAddresses:
    first = ?resolveAddress(range.first, buffer, currentLine)
    last = ?resolveAddress(range.last, buffer, currentLine)
    # Judged before line 0 becomes line 1, as Vim does (E493): `1,$-1` in a
    # one-line buffer is backwards, not line 1.
    if first > last:
      return err("Invalid range: start line > end line")
    first = max(first, 0)
    last = max(last, 0)
  of erkCurrent:
    if currentLine < 0 or currentLine >= buffer.len:
      return err("Line out of range")
    first = currentLine
    last = currentLine

  ok (first, last)

proc resolveExRange*(
    buffer: TextBuffer, range: ExLineRange, currentLine: int
): Result[tuple[first, last: int], string] =
  ## Turn the range an Ex command was given into the 0-based span of lines it
  ## covers, or say why it covers none: the lines it names, widened over the
  ## closed folds it reaches into.
  let (first, last) = ?buffer.resolveExLines(range, currentLine)
  # A range reaching into a closed fold covers all of its lines.
  let snapped = buffer.foldState.snapRangeToFolds(first, last)
  # Re-clamp: a stale fold can name lines past the end of the buffer.
  ok (max(0, snapped.startLine), min(snapped.endLine, buffer.len - 1))

proc substituteSearchLines*(
    buffer: TextBuffer, range: ExLineRange, currentLine: int
): Option[Slice[int]] =
  ## The lines 'incsearch' looks for the pattern of a `:s` in: its range, a
  ## backwards one turned around as Vim does; none for one that names no line.
  var resolved = buffer.resolveExRange(range, currentLine)
  if resolved.isErr and range.kind == erkAddresses:
    resolved = buffer.resolveExRange(exAddresses(range.last, range.first), currentLine)
  if resolved.isOk:
    some(resolved.get.first .. resolved.get.last)
  else:
    none(Slice[int])
