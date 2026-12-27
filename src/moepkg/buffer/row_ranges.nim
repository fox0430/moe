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

## The rows an undo entry rewrote, as a list in LineHunk's coordinates, and
## how two lists, one after the other, make one.

type RowRange* = object
  ## `before` rows became `after` rows at `start`, the row after the ranges
  ## above are applied: in the later state the range is `start ..< start +
  ## after`, in the earlier one it starts `start - d`, `d` the rows the ranges
  ## above added.
  start*, before*, after*: int

func rowDelta*(r: RowRange): int =
  r.after - r.before

func compose*(a, b: openArray[RowRange]): seq[RowRange] =
  ## The rows `a` (S0 to S1) then `b` (S1 to S2) rewrote, S0 to S2. Ranges that
  ## meet or overlap in S1 become one.
  type Item = object
    lo, hi, dA, dB: int ## An interval in S1 and the rows each side added there

  var
    groups = newSeqOfCap[Item](a.len + b.len)
    i, j = 0
    d = 0 ## The rows `b` added so far
  while i < a.len or j < b.len:
    let bLo =
      if j < b.len:
        b[j].start - d
      else:
        int.high
    var it: Item
    if i < a.len and
        (a[i].start, a[i].after) <= (bLo, (if j < b.len: b[j].before else: 0)):
      it = Item(lo: a[i].start, hi: a[i].start + a[i].after, dA: a[i].rowDelta)
      inc i
    else:
      it = Item(lo: bLo, hi: bLo + b[j].before, dB: b[j].rowDelta)
      d += b[j].rowDelta
      inc j
    if groups.len > 0 and it.lo <= groups[^1].hi:
      groups[^1].hi = max(groups[^1].hi, it.hi)
      groups[^1].dA += it.dA
      groups[^1].dB += it.dB
    else:
      groups.add it
  var dB = 0
  for g in groups:
    let
      width = g.hi - g.lo
      before = width - g.dA
      after = width + g.dB
    # Rows added and deleted again leave nothing, but still shift the rest.
    if before != 0 or after != 0:
      result.add RowRange(start: g.lo + dB, before: before, after: after)
    dB += g.dB

func composeAll*(parts: sink seq[seq[RowRange]]): seq[RowRange] =
  ## `parts`, one after the other, as one list. Composed in pairs, so many
  ## changes in many places cost n log n, not n squared.
  if parts.len == 0:
    return
  var count = parts.len
  while count > 1:
    let pairs = count div 2
    for i in 0 ..< pairs:
      parts[i] = compose(parts[2 * i], parts[2 * i + 1])
    if count mod 2 == 1:
      parts[pairs] = move parts[count - 1]
    count = pairs + count mod 2
  move parts[0]
