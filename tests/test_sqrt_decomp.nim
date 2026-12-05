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

import std/[unittest, random, math]

import ../src/moepkg/buffer_backends/sqrt_decomp {.all.}

suite "SqrtDecomp - Block Rebalancing":
  test "split on large insert":
    let sd = newSqrtDecomp()
    # Insert more than MAX_BLOCK_SIZE lines to trigger splits
    for i in 0 ..< 2000:
      sd.insertLine(i, "line " & $i)
    # Delete the initial empty line
    sd.deleteLine(sd.len - 1)

    check sd.len == 2000
    let info = sd.getBlockInfo()
    check info.blockCount > 1

    # Verify content integrity
    for i in 0 ..< 2000:
      check sd[i] == "line " & $i

  test "merge on large delete":
    # Create buffer with many lines
    var text = ""
    for i in 0 ..< 500:
      text.add("line " & $i & "\n")
    text.add("last")
    let sd = newSqrtDecomp(text)
    check sd.len == 501

    # Delete most lines
    for i in countdown(499, 1):
      sd.deleteLine(i)

    check sd.len == 2
    check sd[0] == "line 0"
    check sd[1] == "last"

  test "block structure stays Theta(sqrt n) under mixed insert/delete stress":
    # Locks in the "true sqrt-decomposition" guarantee: across a long run of
    # mixed edits the block COUNT (and hence block size) stays at Theta(sqrt n),
    # rather than drifting toward O(n) blocks. The delete branch uses cross-block
    # multi-line deletes, which exercise the under-full merge at BOTH ends of a
    # splice; without that the block count would creep above the band between
    # rebalances.
    var r = initRand(20240604)
    let sd = newSqrtDecomp()
    for i in 0 ..< 2000:
      sd.insertLine(sd.lineCount, "line" & $i)

    for step in 0 ..< 1500:
      let n = sd.lineCount
      case r.rand(0 .. 3)
      of 0, 1:
        if n > 64:
          # Cross-block multi-line delete (spans block boundaries for large
          # counts via deleteAtLineCol's newline-spanning semantics).
          let startLine = r.rand(0 ..< n - 1)
          sd.deleteAtLineCol(startLine, 0, r.rand(1 .. 40))
        else:
          sd.insertLine(n, "refill" & $step)
      else:
        # Multi-line insert to add lines back and keep n in a healthy range.
        # Reproduces the old `insert(idx, "a\nbb\nccc")` line layout: the suffix
        # of the target line is carried onto the final inserted segment.
        let line = r.rand(0 .. sd.lineCount - 1)
        let col = r.rand(0 .. sd[line].len)
        let suffix = sd[line][col .. ^1]
        sd[line] = sd[line][0 ..< col] & "a"
        sd.insertLine(line + 1, "bb")
        sd.insertLine(line + 2, "ccc" & suffix)

      let info = sd.getBlockInfo()
      check info.totalLines == sd.lineCount
      # Theta(sqrt n) band, checked only where the asymptotics are clean. The
      # bounds are deliberately loose (observed ratio ~0.4..1.4) so they never
      # flake, but still catch an O(n)-blocks regression or a broken split/merge.
      if sd.lineCount >= 256:
        let s = sqrt(sd.lineCount.float)
        check info.blockCount.float <= 3.0 * s + 8.0 # not too many blocks
        check info.blockCount.float >= s / 8.0 # not too few (split is working)
