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

## The rules of the jump list, as Vim's mark.c keeps them.
import std/[unittest, sequtils]

import ../src/moepkg/jump_list
import ../src/moepkg/buffer/core

proc at(id, line: int, column = 0): JumpPosition =
  JumpPosition(bufferId: BufferId(id), line: line, column: column)

proc fullList(): JumpListState =
  initJumpList(toSeq(0 ..< MaxJumpListLen).mapIt(at(1, it)))

suite "jump_list - addJump":
  test "A jump while walking keeps what Ctrl-o went past, as Vim's setpcmark":
    var jumps = initJumpList(@[at(1, 0), at(1, 5), at(1, 9)], index = 0)
    jumps.addJump(at(1, 3))
    check jumps.list == @[at(1, 0), at(1, 5), at(1, 9), at(1, 3)]
    check jumps.index == -1

  test "A jump to a line already in the list replaces the older one":
    var jumps = initJumpList(@[at(1, 4, 2), at(2, 4)])
    jumps.addJump(at(1, 4, 7))
    check jumps.list == @[at(2, 4), at(1, 4, 7)]

  test "The oldest jump goes past MaxJumpListLen":
    var jumps = fullList()
    jumps.addJump(at(1, MaxJumpListLen))
    check jumps.len == MaxJumpListLen
    check jumps.list[0] == at(1, 1)
    check jumps.list[^1] == at(1, MaxJumpListLen)

suite "jump_list - walk":
  test "The first Ctrl-o on a full list stays within MaxJumpListLen":
    var jumps = fullList()
    check jumps.walkBack(at(2, 0)) == jwMoved
    check jumps.len == MaxJumpListLen
    check jumps.list[^1] == at(2, 0)
    check jumps.walked == at(1, MaxJumpListLen - 1)

  test "Each end reports why it did not move":
    var jumps = initJumpList()
    check jumps.walkBack(at(1, 0)) == jwEmpty
    check jumps.walkForward() == jwNotWalking
    jumps = initJumpList(@[at(1, 0)])
    check jumps.walkBack(at(1, 5)) == jwMoved
    check jumps.walkBack(at(1, 5)) == jwAtOldest
    check jumps.walkForward() == jwMoved
    check jumps.walked == at(1, 5)
    check jumps.walkForward() == jwAtNewest

  test "A count steps that many, and one past either end moves nothing":
    var jumps = initJumpList(@[at(1, 0), at(1, 3), at(1, 6)])
    check jumps.walkBack(at(1, 9), count = 4) == jwAtOldest
    check jumps.list == @[at(1, 0), at(1, 3), at(1, 6)]
    check jumps.index == -1
    check jumps.walkBack(at(1, 9), count = 3) == jwMoved
    check jumps.walked == at(1, 0)
    check jumps.walkForward(count = 4) == jwAtNewest
    check jumps.walked == at(1, 0)
    check jumps.walkForward(count = 3) == jwMoved
    check jumps.walked == at(1, 9)

  test "A count past the oldest of a full list moves nothing":
    var jumps = fullList()
    let before = jumps
    check jumps.walkBack(at(2, 0), count = MaxJumpListLen + 1) == jwAtOldest
    check jumps == before
    check jumps.walkBack(at(2, 0), count = MaxJumpListLen - 1) == jwMoved
    check jumps.walked == at(1, 1)

  test "A count the dropped oldest falls short of still adds where it started, as Vim's movemark":
    # Vim checks the count, adds the position (dropping the oldest of a full
    # list), and only then finds the step falls short.
    var jumps = fullList()
    check jumps.walkBack(at(2, 0), count = MaxJumpListLen) == jwAtOldest
    check jumps.len == MaxJumpListLen
    check jumps.list[0] == at(1, 1)
    check jumps.walked == at(2, 0)
    check jumps.walkForward() == jwAtNewest
    check jumps.walkBack(at(3, 0), count = MaxJumpListLen - 1) == jwMoved
    check jumps.walked == at(1, 1)

suite "jump_list - rows":
  test "Not walking, each jump is numbered by the Ctrl-o count that reaches it":
    var jumps = initJumpList(@[at(1, 0), at(1, 3), at(1, 6)])
    check toSeq(jumps.rows) ==
      @[(false, 3, at(1, 0)), (false, 2, at(1, 3)), (false, 1, at(1, 6))]

  test "Walking, the numbers count from the jump the walk stands on":
    var jumps = initJumpList(@[at(1, 0), at(1, 3), at(1, 6), at(1, 9)], index = 1)
    check toSeq(jumps.rows) ==
      @[
        (false, 1, at(1, 0)),
        (true, 0, at(1, 3)),
        (false, 1, at(1, 6)),
        (false, 2, at(1, 9)),
      ]

  test "Duplicates go first, as Ctrl-o would drop them":
    var jumps = initJumpList(@[at(1, 3), at(1, 0), at(1, 3, 5)])
    check toSeq(jumps.rows) == @[(false, 2, at(1, 0)), (false, 1, at(1, 3, 5))]

suite "jump_list - retargetJumps":
  test "Jumps follow the buffer that took another's place, one per line":
    var jumps = initJumpList(@[at(1, 0), at(2, 0), at(3, 4)])
    jumps.retargetJumps(BufferId(1), BufferId(2))
    check jumps.list == @[at(2, 0), at(3, 4)]

suite "jump_list - clampJumps":
  test "Jumps clamped onto one line keep one jump per line":
    var jumps = initJumpList(@[at(1, 7, 2), at(2, 7), at(1, 9, 4)])
    jumps.clampJumps(
      BufferId(1),
      proc(line, column: int): tuple[line, column: int] =
        (min(line, 3), min(column, 1)),
    )
    check jumps.list == @[at(2, 7), at(1, 3, 1)]

suite "jump_list - dropJumpsTo":
  test "The jumps into a gone listing are forgotten":
    var jumps = initJumpList(@[at(1, 0), at(9, 3), at(9, 5)])
    jumps.dropJumpsTo(BufferId(9))
    check jumps.list == @[at(1, 0)]

  test "The walk stays on its jump when others go":
    var jumps = initJumpList(@[at(9, 3), at(1, 0), at(1, 7)], index = 1)
    jumps.dropJumpsTo(BufferId(9))
    check jumps.list == @[at(1, 0), at(1, 7)]
    check jumps.walked == at(1, 0)

  test "Losing the jump being walked ends the walk":
    var jumps = initJumpList(@[at(1, 0), at(9, 3), at(1, 7)], index = 1)
    jumps.dropJumpsTo(BufferId(9))
    check jumps.list == @[at(1, 0), at(1, 7)]
    check jumps.index == -1

  test "Jumps into other buffers stay as they are":
    var jumps = initJumpList(@[at(1, 0), at(2, 3)], index = 1)
    jumps.dropJumpsTo(BufferId(9))
    check jumps.list == @[at(1, 0), at(2, 3)]
    check jumps.index == 1
