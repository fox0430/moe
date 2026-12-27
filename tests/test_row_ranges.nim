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

import std/[unittest, random, sequtils]

import ../src/moepkg/buffer/row_ranges

proc randomRanges(rng: var Rand, rows: int): (seq[RowRange], int) =
  ## Ranges that fit `rows` rows, and how many rows they leave.
  var ranges: seq[RowRange]
  var row, d = 0
  while true:
    row += 1 + rng.rand(6)
    let before = rng.rand(3)
    if row + before > rows:
      break
    let r = RowRange(start: row + d, before: before, after: rng.rand(3))
    if r.before + r.after > 0:
      ranges.add r
      d += r.rowDelta
    row += before
  (ranges, rows + d)

proc apply(text: seq[int], ranges: seq[RowRange], fresh: var int): seq[int] =
  ## `text` with rows never seen before put in `ranges`.
  result = text
  for r in ranges:
    var rows: seq[int]
    for _ in 0 ..< r.after:
      dec fresh
      rows.add fresh
    result = result[0 ..< r.start] & rows & result[r.start + r.before .. ^1]

suite "Row ranges":
  test "composed in pairs, they hold every row rewritten and no gap":
    var rng = initRand(1)
    for _ in 0 ..< 500:
      let first = (0 ..< 60).toSeq
      var
        text = first
        fresh = 0
        parts: seq[seq[RowRange]]
      for _ in 0 ..< rng.rand(9):
        let (ranges, _) = randomRanges(rng, text.len)
        text = text.apply(ranges, fresh)
        parts.add ranges
      let all = composeAll(parts)
      # Outside the ranges the rows are the first text's, in both states.
      var at, d = 0
      for r in all:
        check text[at ..< r.start] == first[at - d ..< r.start - d]
        check r.start > at or at == 0 # Apart: those that met are one.
        at = r.start + r.after
        d += r.rowDelta
      check text[at .. ^1] == first[at - d .. ^1]
      check first.len + d == text.len

  test "changes far apart stay apart, however many":
    var parts: seq[seq[RowRange]]
    for i in 0 ..< 1000:
      parts.add @[RowRange(start: i * 3, before: 1, after: 2)]
    let all = composeAll(parts)
    check all.len == 1000
    check all.allIt(it.before == 1 and it.after == 2)
