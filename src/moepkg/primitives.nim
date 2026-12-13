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

## Primitive types shared across modules
## This module has no dependencies to avoid circular imports

type
  BufferPosition* = object
    line*: int
    column*: int

  VisualSelectionKind* = enum
    ## Type of visual selection
    vskChar # Character-wise selection (v)
    vskBlock # Block (column) selection (Ctrl-V)
    vskLine # Line-wise selection (V)

  ColumnRange* = object
    ## A half-open column range [startCol, endCol) used for pre-computed
    ## per-line match caching (search highlights, current-word highlights).
    startCol*: int # inclusive
    endCol*: int # exclusive

  ReplacedText* = object
    ## Text a `:s` replacement wrote: columns `cols` of line `line`.
    line*: int
    cols*: ColumnRange

  SearchDirection* = enum
    Forward # Search forward (/)
    Backward # Search backward (?)

proc `<`*(a, b: BufferPosition): bool {.inline.} =
  ## Document order: an earlier line, or the same line and an earlier column.
  a.line < b.line or (a.line == b.line and a.column < b.column)

proc `<=`*(a, b: BufferPosition): bool {.inline.} =
  not (b < a)

func coveredEnd*(match: ColumnRange): int =
  ## The column past the last one a search match is over. As Vim's hlsearch
  ## and gn take it, an empty one is over the character after it, the line
  ## break at the end of a line.
  max(match.endCol, match.startCol + 1)

proc covers*(match: ColumnRange, col: int): bool =
  ## Whether a search match is over column `col`.
  col >= match.startCol and col < match.coveredEnd

func repeatDirection*(last: SearchDirection, reverse: bool): SearchDirection =
  ## The way n goes after a search that went `last`, or N when `reverse`.
  if not reverse:
    last
  elif last == Forward:
    Backward
  else:
    Forward
