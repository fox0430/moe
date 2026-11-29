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

## The levels and folds of 'foldmethod' indent, from the lines alone.

const
  FoldIgnore* = {'#'} ## Vim's default 'foldignore'
  FoldNestMax* = 20 ## Vim's default 'foldnestmax'

type IndentFold* = object
  startLine*, endLine*: int
  depth*: int ## 1 for a fold in no other

func indentFoldLevel*(line: string, shiftWidth, tabStop: int): int =
  ## The fold level of `line` as Vim's foldlevelIndent: its indent divided by
  ## `shiftWidth`, or -1, taken from the lines around, when it is blank or
  ## starts with a 'foldignore' character.
  let tabStop = max(tabStop, 1)
  var width = 0
  for c in line:
    case c
    of ' ':
      inc width
    of '\t':
      width += tabStop - width mod tabStop
    elif c in FoldIgnore:
      return -1
    else:
      return min(width div max(shiftWidth, 1), FoldNestMax)
  -1

func resolveIndentFoldLevels*(levels: var seq[int]) =
  ## Give each -1 the lower of the levels of the nearest lines above and below
  ## with one, 0 past either end, as Vim does.
  var i = 0
  while i < levels.len:
    if levels[i] >= 0:
      inc i
      continue
    var j = i
    while j < levels.len and levels[j] < 0:
      inc j
    let
      up =
        if i > 0:
          levels[i - 1]
        else:
          0
      down =
        if j < levels.len:
          levels[j]
        else:
          0
    for k in i ..< j:
      levels[k] = min(up, down)
    i = j

func foldsFromLevels*(levels: openArray[int], offset = 0): seq[IndentFold] =
  ## A fold of depth n for each run of lines at level n or deeper, ordered by
  ## start line, outer first; the lines start at `offset`. A one-line run
  ## makes a fold too, as in Vim, which only never draws it closed.
  var open: seq[int] # open[n - 1]: the index in `result` of the run of depth n
  for i in 0 .. levels.len:
    let level =
      if i < levels.len:
        levels[i]
      else:
        0
    while open.len > level:
      result[open.pop].endLine = offset + i - 1
    while open.len < level:
      open.add result.len
      result.add IndentFold(startLine: offset + i, depth: open.len)

func indentFolds*(lines: openArray[string], shiftWidth, tabStop: int): seq[IndentFold] =
  var levels = newSeq[int](lines.len)
  for i, line in lines:
    levels[i] = indentFoldLevel(line, shiftWidth, tabStop)
  levels.resolveIndentFoldLevels
  foldsFromLevels(levels)
