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

## A picker's ranks in their order, kept in blocks of a few hundred so one goes
## in at its place by moving only the rest of its block: each item is placed
## as it matches, with no batch to merge when a slice runs out of time.

import std/typetraits

import matcher

const BlockHalf = 128 ## Ranks a block keeps after it splits; it splits at twice that.

type RankBlocks* = object
  blocks: seq[seq[FuzzyRank]] ## None empty
  starts: seq[int] ## The row of each block's first rank, when `indexed`
  indexed: bool
  count: int

proc len*(r: RankBlocks): int =
  r.count

proc clear*(r: var RankBlocks) =
  r.blocks.setLen 0
  r.starts.setLen 0
  r.indexed = false
  r.count = 0

proc initRankBlocks*(sorted: openArray[FuzzyRank]): RankBlocks =
  ## Blocks of `sorted`, which is in the order already.
  var at = 0
  while at < sorted.len:
    let next = min(at + BlockHalf, sorted.len)
    result.blocks.add @(sorted.toOpenArray(at, next - 1))
    at = next
  result.count = sorted.len

iterator items*(r: RankBlocks): FuzzyRank =
  for b in r.blocks:
    for rank in b:
      yield rank

proc blockFor[C](r: RankBlocks, rank: FuzzyRank, cmp: C): int =
  ## The first block whose last rank is not before `rank`, or the last.
  var
    lo = 0
    hi = r.blocks.high
  while lo < hi:
    let mid = (lo + hi) div 2
    if cmp(r.blocks[mid][^1], rank) < 0:
      lo = mid + 1
    else:
      hi = mid
  lo

proc placeIn[C](b: seq[FuzzyRank], rank: FuzzyRank, cmp: C): int =
  ## The first place in `b` whose rank is not before `rank`.
  var
    lo = 0
    hi = b.len
  while lo < hi:
    let mid = (lo + hi) div 2
    if cmp(b[mid], rank) < 0:
      lo = mid + 1
    else:
      hi = mid
  lo

proc insertAt(b: var seq[FuzzyRank], rank: FuzzyRank, at: int) =
  ## `insert`, moving the tail at once: system's moves it a rank at a time.
  static:
    doAssert supportsCopyMem(FuzzyRank)
  b.setLen b.len + 1
  if at < b.high:
    moveMem(addr b[at + 1], addr b[at], (b.high - at) * sizeof(FuzzyRank))
  b[at] = rank

proc add*[C](r: var RankBlocks, rank: FuzzyRank, cmp: C) =
  ## Put `rank` at its place in the order `cmp` gives.
  inc r.count
  r.indexed = false
  if r.blocks.len == 0:
    r.blocks.add @[rank]
    return
  let at = r.blockFor(rank, cmp)
  r.blocks[at].insertAt(rank, r.blocks[at].placeIn(rank, cmp))
  if r.blocks[at].len >= BlockHalf * 2:
    let tail = r.blocks[at][BlockHalf .. ^1]
    r.blocks[at].setLen BlockHalf
    r.blocks.insert(tail, at + 1)

proc index(r: var RankBlocks) =
  if r.indexed:
    return
  r.starts.setLen r.blocks.len
  var row = 0
  for i, b in r.blocks:
    r.starts[i] = row
    row += b.len
  r.indexed = true

proc `[]`*(r: var RankBlocks, row: int): FuzzyRank =
  r.index()
  var
    lo = 0
    hi = r.blocks.high
  while lo < hi:
    let mid = (lo + hi + 1) div 2
    if r.starts[mid] <= row:
      lo = mid
    else:
      hi = mid - 1
  r.blocks[lo][row - r.starts[lo]]

proc rowOf*[C](r: var RankBlocks, rank: FuzzyRank, cmp: C): int =
  ## The row of `rank`, -1 when it is not among them.
  if r.blocks.len == 0:
    return -1
  let
    at = r.blockFor(rank, cmp)
    place = r.blocks[at].placeIn(rank, cmp)
  if place < r.blocks[at].len and r.blocks[at][place] == rank:
    r.index()
    r.starts[at] + place
  else:
    -1
