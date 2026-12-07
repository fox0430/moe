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

import std/[algorithm, random, sequtils, unittest]

import ../src/moepkg/picker/[matcher, rank_blocks]

proc order(a, b: FuzzyRank): int =
  cmpFuzzyRank(a, b)

proc shuffledRanks(count: int, seed: int64): seq[FuzzyRank] =
  ## Ranks of `count` items, many tied in score, in no order.
  var rng = initRand(seed)
  for i in 0 ..< count:
    result.add FuzzyRank(index: i, score: rng.rand(5), exact: rng.rand(1) == 0)
  rng.shuffle(result)

suite "picker: ranks in blocks":
  test "Ranks put in no order come out in theirs":
    let ranks = shuffledRanks(2000, 1)
    var r: RankBlocks
    for rank in ranks:
      r.add(rank, order)
    check r.len == ranks.len
    check toSeq(r.items) == ranks.sorted(order)

  test "A row reads the rank at it, and a rank finds its row":
    let ranks = shuffledRanks(1000, 2)
    var r: RankBlocks
    for rank in ranks:
      r.add(rank, order)
    let sorted = ranks.sorted(order)
    for row, rank in sorted:
      check r[row] == rank
      check r.rowOf(rank, order) == row

  test "A rank not among them has no row":
    var r: RankBlocks
    check r.rowOf(FuzzyRank(index: 0), order) == -1
    for rank in shuffledRanks(600, 3):
      if rank.index != 7:
        r.add(rank, order)
    check r.rowOf(FuzzyRank(index: 7), order) == -1
    check r.rowOf(FuzzyRank(index: 7, score: 2), order) == -1

  test "Ranks in their order already take more in their places":
    let ranks = shuffledRanks(1500, 4)
    var r = initRankBlocks(ranks[0 ..< 700].sorted(order))
    for rank in ranks[700 .. ^1]:
      r.add(rank, order)
    check r.len == ranks.len
    check toSeq(r.items) == ranks.sorted(order)
    check r[r.len - 1] == ranks.sorted(order)[^1]

  test "Cleared, none is left":
    var r = initRankBlocks(shuffledRanks(300, 5).sorted(order))
    r.clear()
    check r.len == 0
    check toSeq(r.items).len == 0
    r.add(FuzzyRank(index: 1), order)
    check r[0] == FuzzyRank(index: 1)
